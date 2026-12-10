import Foundation
import SwiftUI

public struct EarningsWithdrawalView: View {
    private let service: EarningsService
    private let summary: EarningsSummary

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var bank: EarningsWithdrawalMethod?
    @State private var currentSummary: EarningsSummary?
    private var availableMinor: Int64 { currentSummary?.availableMinor ?? summary.availableMinor }
    @State private var history: [EarningsWithdrawal] = []
    @State private var amountText = ""
    @State private var operationID = UUID()
    @State private var quote: EarningsWithdrawal?
    @State private var problem: String?
    @State private var loading = true
    @State private var working = false
    @State private var openingBankSetup = false

    public init(service: EarningsService, summary: EarningsSummary) {
        self.service = service
        self.summary = summary
    }

    public var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Available", value: currency(availableMinor))
                    if loading {
                        ProgressView()
                    } else if let quote {
                        quoteRows(quote)
                    } else {
                        amountRows
                    }
                    if let problem {
                        Text(problem).font(.footnote).foregroundStyle(.red)
                    }
                }
                if !history.isEmpty {
                    Section("Withdrawals") {
                        ForEach(history) { withdrawal in
                            LabeledContent(currency(withdrawal.amountMinor), value: status(withdrawal))
                        }
                    }
                }
            }
            .navigationTitle("Bank withdrawal")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await load() }
            .onChange(of: scenePhase) { phase in
                if phase == .active && openingBankSetup {
                    openingBankSetup = false
                    Task { await load() }
                }
            }
            .refreshable { await load() }
        }
    }

    @ViewBuilder
    private var amountRows: some View {
        switch bank?.state {
        case "ready" where currentSummary?.canWithdrawToBank == true:
            TextField("Amount in USD", text: Binding(
                get: { amountText },
                set: { amountText = $0; operationID = UUID() }
            ))
                .disabled(working)
            Button("Review withdrawal") { Task { await prepare() } }
                .disabled(working || withdrawalMinor == nil)
        case "setup_required" where currentSummary?.canWithdrawToBank == true:
            if bank?.onboardingAvailable == true {
                Text("Continue on Stripe to verify your payout details.").foregroundStyle(.secondary)
                Button("Set up bank withdrawals") { Task { await startBankSetup() } }
                    .disabled(working)
            } else {
                Text("A verified Stripe bank account is required.").foregroundStyle(.secondary)
            }
        case "below_minimum", "ready", "setup_required":
            Text("You need \(currency(currentSummary?.withdrawalMinimumMinor ?? summary.withdrawalMinimumMinor)) in available earnings.")
                .foregroundStyle(.secondary)
        default:
            Text("Bank withdrawals are unavailable.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func quoteRows(_ quote: EarningsWithdrawal) -> some View {
        LabeledContent("Withdrawal", value: currency(quote.amountMinor))
        LabeledContent("Fee", value: currency(quote.feeMinor))
        LabeledContent("Bank receives", value: currency(quote.netMinor))
        Button("Confirm withdrawal") { Task { await confirm(quote) } }
            .disabled(working)
        Button("Change amount") {
            self.quote = nil
            operationID = UUID()
            problem = nil
        }
        .disabled(working)
    }

    private var withdrawalMinor: Int64? {
        let text = amountText.trimmingCharacters(in: .whitespaces)
        let parts = text.split(separator: Character(Locale.current.decimalSeparator ?? "."), omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let units = parts.first, !units.isEmpty,
              parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              parts.count == 1 || (1...2).contains(parts[1].count),
              let dollars = Decimal(string: text, locale: .current) else { return nil }
        let cents = dollars * 100
        guard let currentSummary, currentSummary.canWithdrawToBank,
              cents >= Decimal(currentSummary.withdrawalMinimumMinor),
              cents <= Decimal(availableMinor), cents <= 99_999_999 else { return nil }
        return NSDecimalNumber(decimal: cents).int64Value
    }

    private func load() async {
        loading = true
        currentSummary = nil
        async let methods = service.withdrawalMethods()
        async let withdrawals = service.withdrawals()
        async let updatedSummary = service.summary()
        let (methodResult, withdrawalResult, summaryResult) = await (methods, withdrawals, updatedSummary)
        guard !Task.isCancelled else { return }
        loading = false
        bank = methodResult.data?.first { $0.method == "bank" }
        if case .success(let entries) = withdrawalResult { history = entries }
        if let updated = summaryResult.data, updated.billingMode == summary.billingMode,
           updated.currencyCode == summary.currencyCode { currentSummary = updated }
        if currentSummary?.canWithdrawToBank != true { quote = nil }
        problem = methodResult.error == nil && withdrawalResult.error == nil && summaryResult.error == nil ? nil
            : "Couldn’t refresh withdrawals. Pull down to try again."
    }

    private func prepare() async {
        guard let amount = withdrawalMinor, !working else { return }
        working = true
        defer { working = false }
        let result = await service.quoteWithdrawal(amountMinor: amount, operationID: operationID)
        guard !Task.isCancelled else { return }
        if let receipt = result.data, receipt.state == "quoted" {
            quote = receipt
            problem = nil
        } else {
            problem = "Couldn’t prepare this withdrawal. Check your available balance and try again."
        }
    }

    private func startBankSetup() async {
        guard !working, currentSummary?.canWithdrawToBank == true,
              bank?.state == "setup_required", bank?.onboardingAvailable == true else { return }
        working = true
        defer { working = false }
        let result = await service.startBankOnboarding()
        guard !Task.isCancelled else { return }
        if result.data?.state == "ready" {
            await load()
        } else if let url = result.data?.url, url.scheme == "https", url.host == "connect.stripe.com" {
            openingBankSetup = true
            openURL(url)
        } else {
            problem = "Couldn’t open Stripe bank setup. Try again from Earnings."
        }
    }

    private func confirm(_ quote: EarningsWithdrawal) async {
        guard !working else { return }
        working = true
        defer { working = false }
        let result = await service.confirmWithdrawal(id: quote.id)
        guard !Task.isCancelled else { return }
        if let receipt = result.data {
            self.quote = nil
            history.removeAll { $0.id == receipt.id }
            history.insert(receipt, at: 0)
            amountText = ""
            operationID = UUID()
            problem = nil
            await load()
        } else if result.error?.statusCode == 410 {
            self.quote = nil
            operationID = UUID()
            problem = "This quote expired. Review a new withdrawal."
        } else {
            problem = "Couldn’t confirm the withdrawal. Try confirming this same quote again."
        }
    }

    private func status(_ withdrawal: EarningsWithdrawal) -> String {
        if withdrawal.needsAttention { return "Needs review" }
        switch withdrawal.state {
        case "paid": return "Paid"
        case "released": return "Released"
        case "funded", "payout_pending": return "Bank payout pending"
        default: return "Processing"
        }
    }

    private func currency(_ minor: Int64) -> String {
        (Decimal(minor) / 100).formatted(.currency(code: summary.currencyCode))
    }
}
