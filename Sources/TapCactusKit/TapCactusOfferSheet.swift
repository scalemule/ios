#if os(iOS)
import SwiftUI

/// Present only in response to an explicit action. The publisher owns the
/// sheet binding. It can route Later to its own preferences without scheduling
/// notifications or granting tracking permission.
@MainActor public struct TapCactusOfferSheet: View {
    let item: TapCactusPresentation
    let onLater: () -> Void
    let onHide: () -> Void
    let onReportFailure: (TapCactus.Complaint) -> Void
    let onPreviewAction: () -> Void
    @Environment(\.dismiss) private var dismiss

    public init(_ item: TapCactusPresentation, onLater: @escaping () -> Void, onHide: @escaping () -> Void,
                onReportFailure: @escaping (TapCactus.Complaint) -> Void, onPreviewAction: @escaping () -> Void) {
        self.item = item
        self.onLater = onLater
        self.onHide = onHide
        self.onReportFailure = onReportFailure
        self.onPreviewAction = onPreviewAction
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    TapCactusPlacementView(item, onHide: closePermanently, onReportFailure: onReportFailure, onPreviewAction: onPreviewAction)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 18) { options.fixedSize(horizontal: true, vertical: false) }
                        VStack { options }
                    }
                    .buttonStyle(.bordered).font(.subheadline)
                }.frame(maxWidth: 500).padding(16).frame(maxWidth: .infinity)
            }
            .navigationTitle("Sponsored offer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.frame(minWidth: 44, minHeight: 44)
                }
            }
        }.presentationDragIndicator(.visible)
    }

    @ViewBuilder private var options: some View {
        Button { onLater(); dismiss() } label: { Text("Maybe later").frame(minHeight: 32) }
        Button(action: closePermanently) { Text("Hide for today").frame(minHeight: 32) }
    }

    private func closePermanently() { onHide(); dismiss() }
}
#endif
