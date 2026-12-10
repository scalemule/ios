import Combine
import Foundation
import ScaleMuleCore
import StoreKit

public struct AppleSubscriptionReceipt: Decodable, Sendable {
    public let id: UUID
    public let originalTransactionID: String
    public let currentTransactionID: String
    public let productID: String
    public let benefitKey: String
    public let billingMode: String
    public let providerStatus: Int
    public let autoRenews: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case originalTransactionID = "original_transaction_id"
        case currentTransactionID = "current_transaction_id"
        case productID = "product_id"
        case benefitKey = "benefit_key"
        case billingMode = "billing_mode"
        case providerStatus = "provider_status"
        case autoRenews = "auto_renews"
    }
}

struct AppleSubscriptionContext: Decodable, Sendable {
    let environment: CommerceEnvironment
    let bundleID: String
    let appAccountToken: UUID
    let products: [String]

    enum CodingKeys: String, CodingKey {
        case environment, products
        case bundleID = "bundle_id"
        case appAccountToken = "app_account_token"
    }
}

public extension CommerceService {
    func confirmAppleSubscription(signedTransaction: String) async -> ApiResponse<AppleSubscriptionReceipt> {
        await client.request(RequestOptions(method: .post, path: "/v1/money/billing/app-store/subscriptions/transactions",
            body: ["signed_transaction": signedTransaction], idempotent: true))
    }

    internal func appleSubscriptionContext(benefit: String, environment: CommerceEnvironment) async -> ApiResponse<AppleSubscriptionContext> {
        let client = client
        return await Self.withReadDeadline {
            await client.request(RequestOptions(method: .get, path: "/v1/money/billing/app-store/subscriptions/offers",
                query: ["environment": environment.rawValue, "benefit_key": benefit], retryable: false))
        }
    }
}

/// Start for the signed-in app account and stop before changing accounts. Loading
/// offers is explicit and does not run on feed, profile, or application startup.
@MainActor
public final class AppleSubscriptionStore: ObservableObject {
    @Published public private(set) var offers: [Product] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var isPurchasing = false
    @Published public private(set) var message: String?
    @Published public private(set) var lastReceipt: AppleSubscriptionReceipt?

    private let commerce: CommerceService
    private var token: UUID?
    private var checkoutEnvironment: CommerceEnvironment?
    private var generation = UUID()
    private var offerGeneration = UUID()
    private var listener: Task<Void, Never>?
    private var recovery: Task<Void, Never>?
    private var processing = Set<UInt64>()
    private let bundleID: String?

    public init(commerce: CommerceService, bundleID: String? = Bundle.main.bundleIdentifier) {
        self.commerce = commerce
        self.bundleID = bundleID
    }

    deinit { listener?.cancel(); recovery?.cancel() }

    public func start() {
        guard listener == nil else { return }
        let run = generation
        listener = Task { [weak self] in
            for await result in StoreKit.Transaction.updates {
                guard !Task.isCancelled, let self, self.generation == run else { break }
                _ = await self.fulfill(result, generation: run)
            }
        }
        recovery = Task { [weak self] in await self?.retryUnfinished() }
    }

    public func stop() {
        listener?.cancel()
        recovery?.cancel()
        listener = nil
        recovery = nil
        generation = UUID()
        offerGeneration = UUID()
        offers = []
        token = nil
        checkoutEnvironment = nil
        isLoading = false
        isPurchasing = false
        message = nil
        lastReceipt = nil
        processing.removeAll()
    }

    public func loadOffers(benefit: String, environment: CommerceEnvironment) async {
        guard listener != nil, !isPurchasing else { return }
        offerGeneration = UUID()
        let read = offerGeneration
        offers = []
        token = nil
        checkoutEnvironment = nil
        message = nil
        isLoading = true
        defer { if offerGeneration == read { isLoading = false } }

        let context = await commerce.appleSubscriptionContext(benefit: benefit, environment: environment)
        guard offerGeneration == read, !Task.isCancelled else { return }
        guard case .success(let value) = context, value.environment == environment, value.bundleID == bundleID else {
            message = "Couldn’t load subscription options. Try again."
            return
        }
        do {
            let products = try await Product.products(for: value.products)
            guard offerGeneration == read, !Task.isCancelled else { return }
            token = value.appAccountToken
            checkoutEnvironment = value.environment
            offers = products.filter { $0.type == .autoRenewable && value.products.contains($0.id) }
                .sorted { $0.price < $1.price }
        } catch {
            guard offerGeneration == read, !Task.isCancelled else { return }
            message = "Couldn’t load subscription prices from the App Store. Try again."
        }
    }

    @discardableResult
    public func purchase(_ product: Product) async -> AppleSubscriptionReceipt? {
        guard listener != nil, !isPurchasing, !isLoading, let token, let checkoutEnvironment,
              let offer = offers.first(where: { $0.id == product.id }) else { return nil }
        let run = generation
        isPurchasing = true
        message = nil
        defer { if generation == run { isPurchasing = false } }
        do {
            let installation = try await AppTransaction.shared
            guard generation == run, !Task.isCancelled else { return nil }
            // A configured test plan must never open a production purchase sheet.
            guard case .verified(let app) = installation, app.bundleID == bundleID,
                  AppleGiftStore.commerceEnvironment(app.environment) == checkoutEnvironment else {
                message = "The App Store account doesn’t match this subscription environment."
                return nil
            }
            let purchase = try await offer.purchase(options: [.appAccountToken(token)])
            guard generation == run, !Task.isCancelled else { return nil }
            switch purchase {
            case .success(let result):
                return await fulfill(result, generation: run)
            case .pending:
                message = "Apple is waiting for purchase approval."
            case .userCancelled:
                break
            @unknown default:
                message = "Your purchase is still processing."
            }
        } catch {
            guard generation == run, !Task.isCancelled else { return nil }
            message = "Couldn’t complete the purchase. Check your subscriptions before trying again."
        }
        return nil
    }

    public func retryUnfinished() async {
        let run = generation
        for await result in StoreKit.Transaction.unfinished {
            guard generation == run, !Task.isCancelled else { return }
            _ = await fulfill(result, generation: run)
        }
    }

    /// Use from a visible user action. Apple may ask the customer to sign in.
    public func restore() async {
        guard listener != nil, !isPurchasing else { return }
        let run = generation
        isPurchasing = true
        message = nil
        defer { if generation == run { isPurchasing = false } }
        do {
            try await AppStore.sync()
            for await result in StoreKit.Transaction.currentEntitlements {
                guard generation == run, !Task.isCancelled else { return }
                _ = await fulfill(result, generation: run)
            }
        } catch {
            guard generation == run, !Task.isCancelled else { return }
            message = "Couldn’t restore your App Store subscriptions. Try again."
        }
    }

    private func fulfill(
        _ result: VerificationResult<StoreKit.Transaction>,
        generation run: UUID
    ) async -> AppleSubscriptionReceipt? {
        guard generation == run, !Task.isCancelled,
              case .verified(let transaction) = result, transaction.appBundleID == bundleID,
              transaction.productType == .autoRenewable, let ownerToken = transaction.appAccountToken,
              token == nil || token == ownerToken, !processing.contains(transaction.id) else { return nil }

        let mode: String
        if transaction.environment == .production { mode = "live" }
        else if transaction.environment == .sandbox { mode = "test" }
        else { return nil }

        processing.insert(transaction.id)
        defer { if generation == run { processing.remove(transaction.id) } }
        let reply = await commerce.confirmAppleSubscription(signedTransaction: result.jwsRepresentation)
        guard generation == run, !Task.isCancelled else { return nil }

        // A restore may refer to an earlier period. Billing verifies that period
        // and returns the latest state for the same original transaction chain.
        guard case .success(let receipt) = reply,
              receipt.originalTransactionID == String(transaction.originalID),
              receipt.billingMode == mode else {
            message = "Your subscription is still being confirmed. Try Restore Purchases before buying again."
            return nil
        }
        await transaction.finish()
        guard generation == run, !Task.isCancelled else { return nil }
        lastReceipt = receipt
        message = nil
        return receipt
    }
}
