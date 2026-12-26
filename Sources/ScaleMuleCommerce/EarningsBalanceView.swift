import Foundation
import SwiftUI

public struct EarningsBalanceView: View {
    private let summary: EarningsSummary

    public init(summary: EarningsSummary) {
        self.summary = summary
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if summary.billingMode == "test" {
                Label("Sandbox earnings", systemImage: "testtube.2")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            LabeledContent("Available", value: amount(summary.availableMinor))
                .font(.headline)
                .accessibilityIdentifier("earningsAvailable")
            LabeledContent("Pending", value: amount(summary.pendingMinor))
                .accessibilityIdentifier("earningsPending")
            if let held = summary.heldMinor, held > 0 {
                LabeledContent("Reserved for withdrawal", value: amount(held))
            }
            if summary.pendingMinor > 0 {
                Text("Pending earnings become available after the payment settles.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if summary.amountToMinimumMinor > 0 {
                Text("\(amount(summary.amountToMinimumMinor)) more to reach the \(amount(summary.withdrawalMinimumMinor)) withdrawal minimum.")
                    .font(.subheadline)
                    .accessibilityIdentifier("earningsAmountToMinimum")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func amount(_ minor: Int64) -> String {
        (Decimal(minor) / 100).formatted(.currency(code: summary.currencyCode))
    }
}
