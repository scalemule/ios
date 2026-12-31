#if os(iOS)
import SwiftUI
import UIKit

/// A single, publisher-initiated opportunity. Only use a separately registered
/// full-screen space. The server cannot turn an inline space into an overlay.
@MainActor public final class TapCactusFullScreen {
    public enum Kind: String, Sendable {
        case interstitial
        case appOpen = "app_open"
    }

    public enum Opportunity: Sendable {
        case betweenActivities
        /// An existing loading screen on a return visit, before content is visible.
        case returningToLoadingScreen
    }

    private let kind: Kind
    private let placement: TapCactusPlacement
    private let client: TapCactus

    public init(client: TapCactus, kind: Kind, screen: String) {
        self.kind = kind
        self.client = client
        placement = TapCactusPlacement(client: client, space: kind.rawValue, screen: screen)
    }

    /// Prepare during the host's own transition. Never wait for the response.
    public func load(video: Bool = false, budget: Duration = .milliseconds(600)) {
        guard client.permitted() else { cancel(); return }
        placement.prepare(video ? .video : .feed, budget: budget)
    }

    public func cancel() { placement.cancel() }

    static func accepts(_ kind: Kind, during opportunity: Opportunity) -> Bool {
        switch (kind, opportunity) {
        case (.interstitial, .betweenActivities), (.appOpen, .returningToLoadingScreen): return true
        default: return false
        }
    }

    /// Call synchronously just before leaving the transition screen. On false
    /// continue normally. A late response never presents on its own.
    @discardableResult
    public func show(from host: UIViewController, during opportunity: Opportunity,
                     onReportFailure: @escaping (TapCactus.Complaint) -> Void,
                     onDismiss: @escaping () -> Void) -> Bool {
        defer { cancel() }
        guard Self.accepts(kind, during: opportunity), client.permitted(),
              let window = host.viewIfLoaded?.window, window.isKeyWindow,
              window.windowScene?.activationState == .foregroundActive,
              !host.isBeingPresented, !host.isBeingDismissed,
              host.presentedViewController == nil, host.transitionCoordinator == nil,
              let item = placement.take() else { return false }
        let controller = SponsorController(rootView: AnyView(EmptyView()))
        controller.modalPresentationStyle = .fullScreen
        controller.isModalInPresentation = true
        controller.finished = onDismiss
        controller.rootView = AnyView(SponsorCover(item: item, failed: onReportFailure) { [weak controller] in
            controller?.finish()
        })
        host.present(controller, animated: true)
        return true
    }
}

@MainActor private final class SponsorController: UIHostingController<AnyView> {
    var finished: (() -> Void)?
    private var closing = false

    func finish() {
        guard !closing, presentingViewController != nil else { return }
        closing = true
        presentingViewController?.dismiss(animated: true) { [self] in complete() }
    }

    private func complete() {
        let callback = finished
        finished = nil
        callback?()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // A StoreKit sheet or report dialog must not advance the host.
        if !closing && (isBeingDismissed || presentingViewController == nil) {
            complete()
        }
    }
}

@MainActor private struct SponsorCover: View {
    let item: TapCactusPresentation
    let failed: (TapCactus.Complaint) -> Void
    let close: () -> Void
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Advertisement").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").font(.body.bold())
                        .frame(width: 44, height: 44)
                        .background(Color.secondary.opacity(0.12), in: Circle())
                }
                .accessibilityLabel("Close ad")
                .accessibilityIdentifier("tc-dismiss")
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            GeometryReader { bounds in
                ScrollView {
                    TapCactusPlacementView(item, onHide: close, onReportFailure: failed, onPreviewAction: close)
                        .frame(maxWidth: 480)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity, minHeight: bounds.size.height)
                }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .accessibilityAction(.escape, close)
        .onChange(of: phase) { next in
            if next == .background { close() }
        }
        .task {
            while !Task.isCancelled {
                guard item.delivery?.0.permitted() == true else { close(); return }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
    }
}
#endif
