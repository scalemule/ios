#if os(iOS)
import SwiftUI
import ScaleMuleSocial

/// Mount once per authenticated user, after onboarding. The app remains
/// usable if Social is unavailable or the announcement is disabled.
@available(iOS 17, *)
public struct SocialWelcomeCard: View {
    private let social: SocialService
    private let mode: SocialWelcome.Mode
    private let defaultFollowViewerID: String?
    private let onAccept: (SocialWelcome) -> Void
    @State private var invitation: SocialWelcome?
    @State private var saving = false
    @State private var failed = false
    @State private var loaded = false

    public init(social: SocialService, mode: SocialWelcome.Mode = .follow,
                defaultFollowViewerID: String? = nil,
                onAccept: @escaping (SocialWelcome) -> Void) {
        self.social = social
        self.mode = mode
        self.defaultFollowViewerID = defaultFollowViewerID
        self.onAccept = onAccept
    }

    public var body: some View {
        VStack {
            if let invitation {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Founder", systemImage: "person.crop.circle.fill")
                            .font(.caption.bold()).foregroundStyle(.secondary)
                        Spacer()
                        if saving { ProgressView().controlSize(.small) }
                    }
                    Text(verbatim: invitation.displayName).font(.headline)
                    Text(verbatim: invitation.greeting).font(.subheadline)
                    if invitation.mode == .defaultFollow {
                        Text("You’re following \(invitation.displayName) by default. You can unfollow now or anytime from Following.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text(mode == .circle
                             ? "Choose who to invite. Nobody joins automatically."
                             : "See their posts in Following. You can unfollow anytime.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if failed {
                        Text("Couldn’t save your choice. Try again.").font(.footnote).foregroundStyle(.red)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) { buttons(invitation) }
                        VStack(alignment: .leading) { buttons(invitation) }
                    }
                    .disabled(saving)
                }
                .padding(18)
                .frame(maxWidth: 460, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
                .padding(12)
                .accessibilityIdentifier("socialWelcome")
            }
        }
        .task {
            guard !loaded else { return }
            if case .success(let result) = await social.welcome(), !Task.isCancelled {
                if let offer = result.offer, offer.mode == .defaultFollow {
                    guard mode == .follow, let viewer = defaultFollowViewerID,
                          case .success(let receipt) = await social.startDefaultFollow(offer, viewerID: viewer),
                          !Task.isCancelled else { return }
                    if let notice = receipt.offer, notice.mode == .defaultFollow,
                       notice.revision == offer.revision, notice.founderID == offer.founderID {
                        invitation = notice
                        onAccept(notice)
                    }
                } else if result.offer?.mode == mode {
                    invitation = result.offer
                }
                loaded = true
            }
        }
    }

    @ViewBuilder private func buttons(_ offer: SocialWelcome) -> some View {
        let automatic = offer.mode == .defaultFollow
        let primary = mode == .circle ? "Create my circle" : "Follow \(offer.displayName)"
        Button(automatic ? "Got it" : primary) { submit(offer, true) }
            .buttonStyle(.borderedProminent).accessibilityIdentifier("acceptWelcome")
        Button(automatic ? "Unfollow" : "Skip") { submit(offer, false) }
            .buttonStyle(.bordered).accessibilityIdentifier("skipWelcome")
    }

    private func submit(_ offer: SocialWelcome, _ accept: Bool) {
        guard !saving else { return }
        saving = true
        failed = false
        Task { @MainActor in
            defer { saving = false }
            guard case .success(let result) = await social.respond(to: offer, accept: accept),
                  let accepted = result.accepted else {
                if accept || offer.mode == .defaultFollow { failed = true } else { invitation = nil }
                return
            }
            if offer.mode == .defaultFollow && !accept && accepted {
                failed = true
                return
            }
            invitation = nil
            if offer.mode == .defaultFollow || (accept && accepted) { onAccept(offer) }
        }
    }
}
#endif
