import ScaleMuleCore

/// A signed-in creator's USD earnings from the application's managed book.
public struct EarningsSummary: Decodable, Sendable {
    public let currencyCode: String
    public let billingMode: String
    public let pendingMinor: Int64
    public let availableMinor: Int64
    public let withdrawalMinimumMinor: Int64
    public let amountToMinimumMinor: Int64

    private enum CodingKeys: String, CodingKey {
        case currencyCode = "currency_code"
        case billingMode = "billing_mode"
        case pendingMinor = "pending_minor"
        case availableMinor = "available_minor"
        case withdrawalMinimumMinor = "withdrawal_minimum_minor"
        case amountToMinimumMinor = "amount_to_minimum_minor"
    }
}

public final class EarningsService: ServiceModule, @unchecked Sendable {
    public let client: HTTPClient

    public required init(client: HTTPClient) { self.client = client }
    public convenience init(app: ScaleMuleApp) { self.init(client: app.client) }

    public func summary() async -> ApiResponse<EarningsSummary> {
        let client = client
        return await CommerceService.withReadDeadline {
            await client.request(RequestOptions(
                method: .get, path: "/v1/money/billing/me/earnings", retryable: false
            ))
        }
    }
}
