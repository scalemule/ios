import Foundation
import ScaleMuleCore

/// A signed-in creator's USD earnings from the application's managed book.
public struct EarningsSummary: Decodable, Sendable {
    public let currencyCode: String
    public let billingMode: String
    public let pendingMinor: Int64
    public let availableMinor: Int64
    public let withdrawalMinimumMinor: Int64
    public let amountToMinimumMinor: Int64
    public let heldMinor: Int64?
    public let bankWithdrawalsEnabled: Bool?

    public var canWithdrawToBank: Bool {
        bankWithdrawalsEnabled == true && withdrawalMinimumMinor > 0
            && availableMinor >= withdrawalMinimumMinor && amountToMinimumMinor == 0
    }

    private enum CodingKeys: String, CodingKey {
        case currencyCode = "currency_code"
        case billingMode = "billing_mode"
        case pendingMinor = "pending_minor"
        case availableMinor = "available_minor"
        case withdrawalMinimumMinor = "withdrawal_minimum_minor"
        case amountToMinimumMinor = "amount_to_minimum_minor"
        case heldMinor = "held_minor"
        case bankWithdrawalsEnabled = "bank_withdrawals_enabled"
    }
}

public struct EarningsWithdrawalMethod: Decodable, Sendable {
    public let method: String
    public let state: String
    public let onboardingAvailable: Bool?

    private enum CodingKeys: String, CodingKey {
        case method, state
        case onboardingAvailable = "onboarding_available"
    }
}

public struct EarningsBankOnboarding: Decodable, Sendable {
    public let state: String
    public let url: URL?
}

public struct EarningsWithdrawal: Decodable, Sendable, Identifiable {
    public let id: UUID
    public let currencyCode: String
    public let amountMinor: Int64
    public let feeMinor: Int64
    public let netMinor: Int64
    public let state: String
    public let needsAttention: Bool

    private enum CodingKeys: String, CodingKey {
        case id, state
        case currencyCode = "currency_code"
        case amountMinor = "amount_minor"
        case feeMinor = "fee_minor"
        case netMinor = "net_minor"
        case needsAttention = "needs_attention"
    }
}

public final class EarningsService: ServiceModule, @unchecked Sendable {
    public let client: HTTPClient

    public required init(client: HTTPClient) { self.client = client }
    public convenience init(app: ScaleMuleApp) { self.init(client: app.client) }

    private let base = "/v1/money/billing/me/earnings"

    public func summary() async -> ApiResponse<EarningsSummary> {
        await read(base)
    }

    public func withdrawalMethods() async -> ApiResponse<[EarningsWithdrawalMethod]> {
        await read(base + "/withdrawal-methods")
    }

    public func startBankOnboarding() async -> ApiResponse<EarningsBankOnboarding> {
        await client.request(RequestOptions(method: .post,
            path: base + "/withdrawal-methods/bank/onboarding",
            body: ["resume_only": false], retryable: false))
    }

    public func withdrawals() async -> ApiResponse<[EarningsWithdrawal]> {
        await read(base + "/withdrawals")
    }

    public func quoteWithdrawal(amountMinor: Int64, operationID: UUID) async -> ApiResponse<EarningsWithdrawal> {
        await client.request(RequestOptions(method: .post, path: base + "/withdrawals",
            body: ["amount_minor": amountMinor, "operation_id": operationID.uuidString],
            idempotent: true))
    }

    public func confirmWithdrawal(id: UUID) async -> ApiResponse<EarningsWithdrawal> {
        await client.request(RequestOptions(method: .post,
            path: base + "/withdrawals/" + id.uuidString + "/confirm", idempotent: true))
    }

    private func read<T: Decodable & Sendable>(_ path: String) async -> ApiResponse<T> {
        let client = client
        return await CommerceService.withReadDeadline {
            await client.request(RequestOptions(method: .get, path: path, retryable: false))
        }
    }
}
