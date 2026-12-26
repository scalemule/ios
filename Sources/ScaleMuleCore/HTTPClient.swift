import Foundation

public actor HTTPClient {
    private let config: Configuration
    private let session: URLSession
    public let sessionManager: SessionManager
    private let workspaceContext: WorkspaceContext
    private let logger: SMLogger
    /// Called after a 401 ended the SDK's own session, so the app's auth
    /// state can follow. `ScaleMuleApp` wires it at init.
    private let onSessionRejected: (@Sendable () async -> Void)?

    private var rateLimitedUntil: Date = .distantPast

    private static let sdkVersion = "0.0.1"

    /// The configuration this client sends requests with.
    public nonisolated var configuration: Configuration { config }

    public init(
        config: Configuration,
        sessionManager: SessionManager,
        workspaceContext: WorkspaceContext
    ) {
        self.init(config: config, sessionManager: sessionManager, workspaceContext: workspaceContext,
                  urlSession: nil, onSessionRejected: nil)
    }

    /// For testing: inject a custom URLSession.
    public init(
        config: Configuration,
        sessionManager: SessionManager,
        workspaceContext: WorkspaceContext,
        urlSession: URLSession
    ) {
        self.init(config: config, sessionManager: sessionManager, workspaceContext: workspaceContext,
                  urlSession: urlSession, onSessionRejected: nil)
    }

    /// `urlSession` nil uses a default session with the configured timeout.
    init(
        config: Configuration,
        sessionManager: SessionManager,
        workspaceContext: WorkspaceContext,
        urlSession: URLSession?,
        onSessionRejected: (@Sendable () async -> Void)?
    ) {
        self.config = config
        if let urlSession {
            self.session = urlSession
        } else {
            let urlConfig = URLSessionConfiguration.default
            urlConfig.timeoutIntervalForRequest = config.timeoutInterval
            self.session = URLSession(configuration: urlConfig)
        }
        self.sessionManager = sessionManager
        self.workspaceContext = workspaceContext
        self.logger = SMLogger(category: "HTTPClient", debug: config.debug)
        self.onSessionRejected = onSessionRejected
    }

    // MARK: - Public API

    public func request<T: Decodable & Sendable>(
        _ options: RequestOptions,
        as type: T.Type = T.self
    ) async -> ApiResponse<T> {
        await executeWithRetry(options, as: type)
    }

    public func requestVoid(_ options: RequestOptions) async -> ApiResponse<EmptyResponse> {
        await executeWithRetry(options, as: EmptyResponse.self)
    }

    /// Returns the raw response body (for example image bytes) on success.
    /// Errors are parsed from the JSON error envelope as usual.
    public func requestData(_ options: RequestOptions) async -> ApiResponse<Data> {
        await executeWithRetry(options, as: Data.self)
    }

    // MARK: - Request Execution

    private func executeWithRetry<T: Decodable & Sendable>(
        _ options: RequestOptions,
        as type: T.Type
    ) async -> ApiResponse<T> {
        var lastError: ApiError?
        // A lost first response must replay the original command, including after refresh.
        let suppliedKeys = options.headers.filter { $0.key.lowercased() == "x-idempotency-key" }
        guard suppliedKeys.count <= 1 else {
            return .failure(ApiError(code: .internalError, message: "Duplicate command key"))
        }
        let idempotencyKey = suppliedKeys.first?.value ?? (options.method == .post ? UUID().uuidString : nil)

        let maxRetries = options.retryable ? config.maxRetries : 0
        var didRefresh = false
        var attempt = 0
        while attempt <= max(maxRetries, 0) {
            defer { attempt += 1 }
            // Rate limit check
            if Date() < rateLimitedUntil {
                let waitTime = rateLimitedUntil.timeIntervalSinceNow
                if waitTime > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(waitTime * 1_000_000_000))
                }
            }

            // Build request
            let urlRequest: URLRequest
            let sentSessionToken: String?
            do {
                (urlRequest, sentSessionToken) = try await buildRequest(options, idempotencyKey: idempotencyKey)
            } catch {
                return .failure(ApiError(code: .internalError, message: "Failed to build request: \(error.localizedDescription)"))
            }

            logger.debug("\(options.method.rawValue) (attempt \(attempt + 1))")

            // Execute
            let data: Data
            let httpResponse: HTTPURLResponse
            do {
                let (responseData, response) = try await session.data(for: urlRequest)
                guard let resp = response as? HTTPURLResponse else {
                    return .failure(ApiError.network("Invalid response"))
                }
                data = responseData
                httpResponse = resp
            } catch let urlError as URLError {
                if urlError.code == .timedOut {
                    lastError = .timeout()
                } else {
                    lastError = .network(urlError.localizedDescription)
                }
                if attempt < maxRetries {
                    await backoff(attempt: attempt)
                    continue
                }
                return .failure(lastError!)
            } catch {
                return .failure(.network(error.localizedDescription))
            }

            let statusCode = httpResponse.statusCode

            // 202 MFA_REQUIRED — backend returns error envelope with challenge JSON in error.message
            // Wire format: { "success": false, "error": { "code": "MFA_REQUIRED", "message": "{json}" } }
            if statusCode == 202 {
                if let mfaError = parseMfaChallenge(data: data) {
                    return .failure(mfaError)
                }
            }

            // 2xx success
            if (200..<300).contains(statusCode) {
                if type == Data.self {
                    return .success(data as! T)
                }
                // 204 No Content
                if statusCode == 204 || data.isEmpty {
                    if type == EmptyResponse.self {
                        return .success(EmptyResponse() as! T)
                    }
                    let emptyData = "{}".data(using: .utf8)!
                    do {
                        let decoded = try Self.decoder.decode(T.self, from: emptyData)
                        return .success(decoded)
                    } catch {
                        return .failure(ApiError(code: .internalError, message: "Unexpected empty response"))
                    }
                }

                do {
                    // Try envelope-wrapped response first: { "success": true, "data": T }
                    if let envelope = try? Self.decoder.decode(BackendEnvelope<T>.self, from: data),
                       envelope.success, let payload = envelope.data {
                        return .success(payload)
                    }
                    // Fallback: try decoding T directly (for non-enveloped endpoints)
                    let decoded = try Self.decoder.decode(T.self, from: data)
                    return .success(decoded)
                } catch {
                    // DecodingError can contain a record value or a private identifier.
                    logger.error("Unable to decode the response")
                    return .failure(ApiError(code: .internalError, message: "Failed to decode response"))
                }
            }

            // 401 Unauthorized — attempt token refresh if possible
            if statusCode == 401 && attempt == 0 && !didRefresh {
                let refreshed = await attemptTokenRefresh(options: options)
                if refreshed {
                    didRefresh = true
                    attempt -= 1
                    continue
                }
                // The SDK's own session is dead: clear it and tell the app. A
                // 401 for anything else (another account's token, a caller's
                // own Authorization header, no credential) says nothing about
                // the person on screen, and neither does one for a session
                // that was replaced while this request was in flight.
                if let sentSessionToken, await sessionManager.clear(ifHolding: sentSessionToken) {
                    await onSessionRejected?()
                }
                return .failure(parseError(data: data, statusCode: statusCode))
            }

            // 403 MFA_SETUP_REQUIRED — backend returns error envelope with plain message
            // Wire format: { "success": false, "error": { "code": "MFA_SETUP_REQUIRED", "message": "..." } }
            if statusCode == 403 {
                if let envelope = try? Self.decoder.decode(BackendEnvelope<AnyCodable>.self, from: data),
                   let errDetail = envelope.error, errDetail.code == "MFA_SETUP_REQUIRED" {
                    return .failure(ApiError(
                        code: .mfaSetupRequired,
                        message: errDetail.message ?? "MFA setup required",
                        statusCode: 403,
                        details: errDetail.details,
                        rawCode: "MFA_SETUP_REQUIRED"
                    ))
                }
            }

            // 429 Rate Limited
            if statusCode == 429 {
                if let retryAfter = httpResponse.value(forHTTPHeaderField: "Retry-After"),
                   let seconds = Double(retryAfter) {
                    rateLimitedUntil = Date().addingTimeInterval(seconds)
                }
                lastError = ApiError(code: .rateLimited, message: "Rate limited", statusCode: 429)
                if attempt < maxRetries {
                    await backoff(attempt: attempt)
                    continue
                }
                return .failure(lastError!)
            }

            // Retryable server errors
            if [408, 500, 502, 503, 504].contains(statusCode) {
                lastError = parseError(data: data, statusCode: statusCode)
                if attempt < maxRetries {
                    await backoff(attempt: attempt)
                    continue
                }
                return .failure(lastError!)
            }

            // Non-retryable 4xx
            return .failure(parseError(data: data, statusCode: statusCode))
        }

        return .failure(lastError ?? ApiError(code: .internalError, message: "Request failed"))
    }

    // MARK: - Token Refresh

    private func attemptTokenRefresh(options: RequestOptions) async -> Bool {
        // Only attempt refresh for accessToken-credentialed requests in refreshToken mode
        guard options.credential == .accessToken else { return false }

        let mode = await sessionManager.authMode
        guard mode == .refreshToken else { return false }

        guard let refreshToken = await sessionManager.refreshToken else { return false }

        let refreshOptions = RequestOptions(
            method: .post,
            path: "/v1/auth/token/refresh",
            body: ["refresh_token": refreshToken],
            credential: .none
        )

        let urlRequest: URLRequest
        do {
            urlRequest = try await buildRequest(refreshOptions, idempotencyKey: nil).request
        } catch {
            return false
        }

        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200 else {
                return false
            }

            // Try envelope first, then raw
            let result: RefreshAccessTokenResponse
            if let envelope = try? Self.decoder.decode(BackendEnvelope<RefreshAccessTokenResponse>.self, from: data),
               let payload = envelope.data {
                result = payload
            } else {
                result = try Self.decoder.decode(RefreshAccessTokenResponse.self, from: data)
            }
            let expiresAt = Date().addingTimeInterval(TimeInterval(result.expiresIn))
            try await sessionManager.updateAccessToken(result.accessToken, expiresAt: expiresAt)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Request Building

    /// Also returns the SDK session token that authorizes the request: nil
    /// for `.none`, when no session is stored, or when the caller supplied
    /// its own Authorization header.
    private func buildRequest(
        _ options: RequestOptions,
        idempotencyKey: String?
    ) async throws -> (request: URLRequest, sessionToken: String?) {
        var components = URLComponents(url: config.baseURL.appendingPathComponent(options.path), resolvingAgainstBaseURL: true)!

        if let query = options.query {
            components.queryItems = QueryString.build(query)
            // URLComponents permits literal + in a query. Form-style server
            // decoders read it as a space, corrupting UTC offsets and addresses.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }

        guard let url = components.url else {
            throw ApiError(code: .internalError, message: "Invalid URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = options.method.rawValue
        request.setValue(config.apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("ScaleMule-SDK-Swift/\(Self.sdkVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue(options.accept ?? "application/json", forHTTPHeaderField: "Accept")

        for (name, value) in options.headers {
            request.setValue(value, forHTTPHeaderField: name)
        }

        // Workspace header
        if let workspaceId = await workspaceContext.workspaceId {
            request.setValue(workspaceId, forHTTPHeaderField: "x-sm-workspace-id")
        }

        // Idempotency key
        if let key = idempotencyKey {
            request.setValue(key, forHTTPHeaderField: "x-idempotency-key")
        }

        // Credential strategy
        let callerAuthorizes = options.headers.keys.contains {
            $0.caseInsensitiveCompare("Authorization") == .orderedSame
        }
        var sessionToken: String?
        switch options.credential {
        case .accessToken:
            let accessTok = await sessionManager.accessToken
            let sessionTok = await sessionManager.sessionToken
            if let token = accessTok ?? sessionTok {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                sessionToken = token
            }
        case .sessionToken:
            if let token = await sessionManager.sessionToken {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                sessionToken = token
            }
        case .sessionBody:
            if let token = await sessionManager.sessionToken {
                var body = options.body ?? [:]
                body["session_token"] = token
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                return (request, callerAuthorizes ? nil : token)
            }
        case .none:
            break
        }
        if callerAuthorizes { sessionToken = nil }

        // Body
        if let rawBody = options.rawBody {
            request.setValue(options.contentType ?? "application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.httpBody = rawBody
        } else if let body = options.body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        return (request, sessionToken)
    }

    // MARK: - Error Parsing

    private struct BareError: Decodable { let error: BackendErrorDetail }

    private func parseError(data: Data, statusCode: Int) -> ApiError {
        // Try envelope-wrapped error: { "success": false, "error": { "code", "message" } }
        if let envelope = try? Self.decoder.decode(BackendEnvelope<AnyCodable>.self, from: data),
           !envelope.success, let errDetail = envelope.error {
            let code = errDetail.code.flatMap { ErrorCode(rawValue: $0) } ?? errorCodeFromStatus(statusCode)
            let message = errDetail.message ?? "Request failed"
            // Extra fields arrive in the envelope's `data` object or in the
            // error's own `details`.
            let details = (envelope.data?.value as? [String: Any])?.mapValues { AnyCodable($0) } ?? errDetail.details
            return ApiError(
                code: code,
                message: message,
                statusCode: statusCode,
                details: details,
                rawCode: errDetail.code,
                field: errDetail.field
            )
        }
        // Some services answer { "error": { "code", "message" } } with nothing around it.
        if let bare = try? Self.decoder.decode(BareError.self, from: data) {
            let code = bare.error.code.flatMap { ErrorCode(rawValue: $0) } ?? errorCodeFromStatus(statusCode)
            return ApiError(
                code: code, message: bare.error.message ?? "Request failed", statusCode: statusCode,
                details: bare.error.details, rawCode: bare.error.code, field: bare.error.field
            )
        }
        // Try flat error response
        if let errResponse = try? Self.decoder.decode(ErrorResponse.self, from: data) {
            let code = errResponse.code.flatMap { ErrorCode(rawValue: $0) } ?? errorCodeFromStatus(statusCode)
            let message = errResponse.message ?? errResponse.error ?? "Request failed"
            return ApiError(code: code, message: message, statusCode: statusCode, details: errResponse.details, rawCode: errResponse.code)
        }
        return ApiError(code: errorCodeFromStatus(statusCode), message: "Request failed with status \(statusCode)", statusCode: statusCode)
    }

    /// Parse MFA challenge from error envelope. Backend puts challenge JSON inside error.message as a string.
    private func parseMfaChallenge(data: Data) -> ApiError? {
        guard let envelope = try? Self.decoder.decode(BackendEnvelope<AnyCodable>.self, from: data),
              let errDetail = envelope.error, errDetail.code == "MFA_REQUIRED",
              let messageStr = errDetail.message,
              let messageData = messageStr.data(using: .utf8),
              let challenge = try? Self.decoder.decode(MFAChallenge.self, from: messageData) else {
            return nil
        }
        return ApiError(
            code: .mfaRequired,
            message: "MFA verification required",
            statusCode: 202,
            details: [
                "pending_token": AnyCodable(challenge.pendingToken),
                "mfa_method": AnyCodable(challenge.mfaMethod),
                "expires_in": AnyCodable(challenge.expiresIn),
                "allowed_methods": AnyCodable(challenge.allowedMethods),
            ]
        )
    }

    private func errorCodeFromStatus(_ statusCode: Int) -> ErrorCode {
        switch statusCode {
        case 401: return .unauthorized
        case 403: return .forbidden
        case 404: return .notFound
        case 409: return .conflict
        case 422: return .validationError
        case 429: return .rateLimited
        default: return .internalError
        }
    }

    // MARK: - Backoff

    private func backoff(attempt: Int) async {
        let baseMs: Double = 300
        let maxMs: Double = 30_000
        let delay = min(baseMs * pow(2, Double(attempt)), maxMs)
        let jitter = delay * Double.random(in: 0.7...1.3)
        try? await Task.sleep(nanoseconds: UInt64(jitter * 1_000_000))
    }

    // MARK: - Decoder

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        return decoder
    }()
}

public struct EmptyResponse: Decodable, Sendable {}

private struct RefreshAccessTokenResponse: Decodable {
    let accessToken: String
    let tokenType: String
    let expiresIn: Int

    private enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
    }
}

