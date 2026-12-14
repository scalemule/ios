#if os(iOS)
import SwiftUI
import ScaleMuleSocial

/// Mount once per authenticated user, after onboarding. The app remains
/// usable if Social is unavailable or the announcement is disabled.
@available(iOS 17, *)
public struct SocialWelcomeCard: View {
    private let social: SocialService
    private let mode: SocialWelcome.Mode
    private let onAccept: (SocialWelcome) -> Void
    @State private var invitation: SocialWelcome?
    @State private var saving = false
    @State private var failed = false
    @State private var loaded = false

    public init(social: SocialService, mode: SocialWelcome.Mode = .follow,
                onAccept: @escaping (SocialWelcome) -> Void) {
        self.social = social
        self.mode = mode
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
                    Text(mode == .circle
                         ? "Choose who to invite. Nobody joins automatically."
                         : "See their posts in Following. You can unfollow anytime.")
                        .font(.footnote).foregroundStyle(.secondary)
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
                loaded = true
                if result.offer?.mode == mode { invitation = result.offer }
            }
        }
    }

    @ViewBuilder private func buttons(_ offer: SocialWelcome) -> some View {
        Button(mode == .circle ? "Create my circle" : "Follow \(offer.displayName)") { submit(offer, true) }
            .buttonStyle(.borderedProminent).accessibilityIdentifier("acceptWelcome")
        Button("Skip") { submit(offer, false) }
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
                if accept { failed = true } else { invitation = nil }
                return
            }
            invitation = nil
            if accept && accepted { onAccept(offer) }
        }
    }
}
#endif
