import CryptoKit
import Foundation
import ScaleMuleCore
#if os(iOS)
import AdSupport
import AppTrackingTransparency
import StoreKit
import UIKit
#endif

/// Optional and separate from ScaleMuleCore. An app supplies its existing
/// first-open decision. Installing a new SDK must never count as an install.
@MainActor
public final class InstallMeasurement {
    public enum Distribution: String, Sendable {
        case appStore = "app_store"
        case sandbox
    }

    struct Pending: Codable, Equatable {
        let date: Date
        let build: String
        var attempts = 0
        var next: Date?

        func valid(at now: Date, build current: String) -> Bool {
            build == current && (0..<86400).contains(now.timeIntervalSince(date)) && attempts < 5
        }

        mutating func reserve(at now: Date) -> Bool {
            guard attempts < 5, next.map({ $0 <= now }) ?? true else { return false }
            next = now.addingTimeInterval(30 * pow(3, Double(attempts)))
            attempts += 1
            return true
        }
    }

    /// These are outcomes at ScaleMule ingress only. They do not describe a network's decision.
    public enum Ingress: String, Sendable {
        case recorded, rejected, unconfirmed
    }

    private struct Receipt: Decodable {
        struct Data: Decodable { let recorded: Bool }
        let success: Bool
        let data: Data
    }

    // The privacy manifest declares only the install host. Blocking tracking
    // must never block ordinary use of the app or its ScaleMule API calls.
    static func request(fields: [String: Any], apiKey: String) throws -> URLRequest {
        guard let url = URL(string: "https://measure.scalemule.com/v1/attribution/ios/installs") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("ScaleMuleApp/1.0 iOS", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: fields)
        return request
    }

    static func outcome(status: Int, response: Data) -> Ingress {
        if [400, 401, 403, 404, 422].contains(status) { return .rejected }
        guard (200..<300).contains(status),
              let receipt = try? JSONDecoder().decode(Receipt.self, from: response) else { return .unconfirmed }
        return receipt.success && receipt.data.recorded ? .recorded : .unconfirmed
    }

    static func finished(status: Int, response: Data) -> Bool {
        outcome(status: status, response: response) != .unconfirmed
    }
    public var onIngress: (@MainActor (Ingress) -> Void)?
    private let client: HTTPClient
    private let distribution: Distribution
    private let defaults: UserDefaults
    private let key: String
    private var running = false

    public init(client: HTTPClient, distribution: Distribution, defaults: UserDefaults = .standard) {
        self.client = client
        self.distribution = distribution
        self.defaults = defaults
        let scope = client.configuration.apiKey + "|" + distribution.rawValue
        let digest = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        key = "scalemule.install." + digest
    }

    // Keep only the first-open clock and retry state. Never persist the IDFA.
    private var pending: Pending? {
        get { defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Pending.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
    }

    static func eligibleStorePurchase(originalBuild: String, currentBuild: String,
                                      purchased: Date, opened: Date) -> Bool {
        originalBuild == currentBuild && (-300..<86400).contains(opened.timeIntervalSince(purchased))
    }

    private static func hasValue(_ id: UUID) -> Bool {
        withUnsafeBytes(of: id.uuid) { bytes in bytes.contains { $0 != 0 } }
    }

    static func body(anonymousID: String, advertisingID: UUID, bundleID: String, version: String,
                     build: String, os: String, distribution: Distribution, date: Date) -> [String: Any]? {
        guard let anonymous = UUID(uuidString: anonymousID), anonymous != advertisingID,
              hasValue(advertisingID), hasValue(anonymous) else { return nil }
        return ["anonymous_id": anonymous.uuidString.lowercased(),
                "advertising_id": advertisingID.uuidString.lowercased(),
                "bundle_id": bundleID, "app_version": version, "app_build": build,
                "os_version": os, "distribution": distribution.rawValue,
                "first_open": ISO8601DateFormatter().string(from: date),
                "application_tracking_enabled": true, "advertiser_tracking_enabled": true]
    }

    #if os(iOS)
    /// Call for each foreground activation. Pass true for firstOpen only once,
    /// using the same marker as app_first_viewed. The host controls consent UI.
    /// A false application opt-in also removes outstanding local retries.
    @available(iOSApplicationExtension, unavailable)
    public func activated(firstOpen: Bool, applicationOptIn: Bool, requestPermissionIfNeeded: Bool = false) async {
        guard applicationOptIn else { pending = nil; return }
        #if !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        let bundle = Bundle.main
        guard !running, client.configuration.environment == .production,
              let bundleID = bundle.bundleIdentifier,
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let purpose = bundle.object(forInfoDictionaryKey: "NSUserTrackingUsageDescription") as? String,
              !purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        #if DEBUG
        guard distribution == .sandbox else { return }
        #endif

        let now = Date()
        if firstOpen && pending == nil { pending = Pending(date: now, build: build) }
        guard var item = pending, item.valid(at: now, build: build) else { pending = nil; return }
        guard item.next.map({ $0 <= now }) ?? true, UIApplication.shared.applicationState == .active else { return }
        running = true
        defer { running = false }

        // A local receipt check separates App Store installs from upgrades,
        // previews, TestFlight and Xcode. Never prompt for an App Store refresh.
        guard let transaction = try? await AppTransaction.shared,
              case .verified(let app) = transaction, app.bundleID == bundleID else { return }
        switch distribution {
        case .appStore:
            guard app.environment == .production,
                  Self.eligibleStorePurchase(originalBuild: app.originalAppVersion, currentBuild: build,
                                             purchased: app.originalPurchaseDate, opened: item.date)
            else { pending = nil; return }
        case .sandbox:
            guard app.environment == .sandbox else { pending = nil; return }
        }
        guard pending == item, UIApplication.shared.applicationState == .active else { return }
        if requestPermissionIfNeeded, ATTrackingManager.trackingAuthorizationStatus == .notDetermined {
            await ATTrackingManager.requestTrackingAuthorization()
        }
        let identity = await AnalyticsEvents.shared(client: client).identity()
        guard pending == item, !Task.isCancelled else { return }
        if ATTrackingManager.trackingAuthorizationStatus == .notDetermined { return }
        guard ATTrackingManager.trackingAuthorizationStatus == .authorized else { pending = nil; return }
        let id = ASIdentifierManager.shared().advertisingIdentifier
        guard let fields = Self.body(anonymousID: identity.anonymousId, advertisingID: id,
                                     bundleID: bundleID, version: version, build: build, os: UIDevice.current.systemVersion,
                                     distribution: distribution, date: item.date),
              item.reserve(at: Date()) else { return }
        pending = item
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            let request = try Self.request(fields: fields, apiKey: client.configuration.apiKey)
            let (body, response) = try await session.data(for: request, delegate: NoRedirect())
            guard pending == item else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let outcome = Self.outcome(status: status, response: body)
            if outcome != .unconfirmed { pending = nil }
            onIngress?(outcome)
        } catch {
            // Retain only the bounded retry state. Never log request data.
            if pending == item { onIngress?(.unconfirmed) }
        }
        #endif
    }
    #endif
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
