import Foundation
#if os(iOS) && canImport(AdServices)
import AdServices
#endif

/// Network evidence is carried separately from link opens. The short-lived
/// token goes only to Apple. No token, click date or raw response is stored.
public struct AppleAdsMeasurement: Decodable, Sendable {
    let attribution: Bool
    let orgId: Int64?
    let campaignId: Int64?
    let conversionType: String?
    let claimType: String?

    public var fields: [String: String]? {
        guard attribution, let campaignId, campaignId > 0, campaignId != 1234567890,
              let orgId, orgId > 0, orgId != 1234567890,
              let conversionType, ["Download", "Redownload", "PreOrder"].contains(conversionType)
        else { return nil }
        var result = ["utm_source": "apple", "utm_medium": "apple_ads",
                      "utm_campaign": String(campaignId), "conversion_type": conversionType]
        if let claimType, ["Click", "Impression"].contains(claimType) { result["claim_type"] = claimType }
        return result
    }

    #if os(iOS) && canImport(AdServices)
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// A nil result means no usable response. A negative match remains unknown.
    public static func resolve() async throws -> AppleAdsMeasurement? {
        #if DEBUG || targetEnvironment(simulator)
        return nil
        #else
        guard let url = URL(string: "https://api-adservices.apple.com/api/v1/") else { return nil }
        let token = try AAAttribution.attributionToken()
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(token.utf8)
        for attempt in 1...3 {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            if http.statusCode == 200 {
                return try JSONDecoder().decode(AppleAdsMeasurement.self, from: data)
            }
            guard http.statusCode == 404 && attempt < 3 else { return nil }
            try await Task.sleep(for: .seconds(5))
        }
        return nil
        #endif
    }
    #endif
}
