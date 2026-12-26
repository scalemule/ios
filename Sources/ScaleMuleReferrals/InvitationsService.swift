import Foundation
import ScaleMuleCore

/// Invitations between an app's own people: a person's link, and the code a new account came by.
///
/// When an invitation counts is decided by the platform, from what it saw the new account do.
/// The app is never asked, and is told only how many of the person's friends joined.
///
/// ```swift
/// let invitations = InvitationsService(app: app)
/// if case .success(let mine) = await invitations.mine() { share(mine.link) }
/// // in the app of who was invited, once, soon after they made their account:
/// await invitations.claim(code: code)
/// ```
public final class InvitationsService: ServiceModule {
    public let client: HTTPClient

    public static let notSignedInCode = "INVITATIONS_NOT_SIGNED_IN"
    /// The app has not switched invitations on.
    public static let offCode = "INVITATIONS_OFF"
    /// These refuse a claim for good: do not send it again.
    public static let finalCodes: Set<String> = ["ACCOUNT_NOT_NEW", "ALREADY_INVITED", "OWN_INVITATION", "INVITATION_NOT_FOUND", "PEOPLE_ONLY"]

    public required init(client: HTTPClient) {
        self.client = client
    }

    public convenience init(app: ScaleMuleApp) {
        self.init(client: app.client)
    }

    /// The person's code and link, made when first asked for, and how many joined by it.
    public func mine() async -> ApiResponse<Invitation> { await send(.get, "mine") }

    /// Say which invitation this new account came by. It can be said once.
    public func claim(code: String) async -> ApiResponse<Void> {
        let answer: ApiResponse<Claimed> = await send(.post, "claim", body: ["code": code])
        return answer.map { _ in () }
    }

    private struct Claimed: Sendable, Decodable { let claimed: Bool }

    private func send<T: Decodable & Sendable>(_ method: HTTPMethod, _ path: String, body: [String: any Sendable]? = nil) async -> ApiResponse<T> {
        let session = await client.sessionManager.sessionToken
        let access = await client.sessionManager.accessToken
        guard session != nil || access != nil else {
            return .failure(ApiError(code: .unauthorized, message: "Sign in to invite a friend.", statusCode: 401, rawCode: Self.notSignedInCode))
        }
        return await client.request(RequestOptions(method: method, path: "/v1/referrals/invitations/\(path)", body: body, credential: .accessToken))
    }
}

public struct Invitation: Sendable, Decodable, Equatable {
    public let code: String
    /// The address to send; nil when the app has not set one.
    public let link: URL?
    public let joined: Int

    private enum CodingKeys: String, CodingKey { case code, link, joined }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(String.self, forKey: .code)
        link = try c.decodeIfPresent(String.self, forKey: .link).flatMap { URL(string: $0) }
        joined = try c.decodeIfPresent(Int.self, forKey: .joined) ?? 0
    }
}

private extension ApiResponse {
    func map<U>(_ transform: (T) -> U) -> ApiResponse<U> {
        switch self {
        case .success(let value): return .success(transform(value))
        case .failure(let error): return .failure(error)
        }
    }
}
