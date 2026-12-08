#if os(iOS)
import SwiftUI
import ScaleMuleChat
import ScaleMuleProfiles
import ScaleMuleConnections
import ScaleMuleMediaPosts

@available(iOS 17, *)
public struct ChatInboxScreen: View {
    @Environment(\.socialScreenStyle) private var style
    private let people: PublicProfiles
    private let onRequests: () -> Void
    private let onOpen: (String, String?) -> Void
    private let preview: (ChatConversation) -> String

    public init(messages: ChatInboxModel, requests: ConnectionRequestsModel, people: PublicProfiles,
                onRequests: @escaping () -> Void, onOpen: @escaping (String, String?) -> Void,
                preview: @escaping (ChatConversation) -> String = { $0.lastMessagePreview ?? "" }) {
        self.messages = messages
        self.requests = requests
        self.people = people
        self.onRequests = onRequests
        self.onOpen = onOpen
        self.preview = preview
    }
    @ObservedObject var messages: ChatInboxModel
    @ObservedObject var requests: ConnectionRequestsModel

    @State private var profiles: [String: PublicProfile] = [:]

    public var body: some View {
        VStack(spacing: 0) {
            if messages.conversations.isEmpty {
                if requests.count > 0 { requestsRow }
                Spacer(minLength: 0)
                emptyState
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if requests.count > 0 { requestsRow }
                        ForEach(messages.conversations) { conversation in
                            row(conversation)
                                .task(id: conversation.counterpartyUserId) {
                                    guard let id = conversation.counterpartyUserId, profiles[id] == nil else { return }
                                    let found = await people.profile(id)
                                    if !Task.isCancelled { profiles[id] = found }
                                }
                        }
                    }
                    .padding(.top, 6)
                    .padding(.bottom, 120)
                }
                .refreshable {
                    await messages.load()
                    await requests.load()
                }
            }
        }
        .task {
            await messages.load()
            await requests.load()
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !messages.hasLoaded, messages.errorMessage == nil {
            ProgressView().tint(.white)
        } else if let error = messages.errorMessage {
            VStack(spacing: 12) {
                Text(error).foregroundColor(.white.opacity(0.7)).multilineTextAlignment(.center)
                Button("Try again") { Task { await messages.load() } }.tint(style.link)
            }
            .padding(24)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 40))
                    .foregroundColor(.white.opacity(0.35))
                Text("No messages yet")
                    .font(.headline)
                    .foregroundColor(.white)
                Text("Open someone's profile to connect and say hello.")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 32)
            .accessibilityIdentifier("messagesEmpty")
        }
    }

    /// "Requests · 2": people asking to connect.
    private var requestsRow: some View {
        Button(action: onRequests) {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle.badge.plus")
                    .font(.system(size: 22))
                    .foregroundColor(style.onAccent)
                    .frame(width: 52, height: 52)
                    .background(style.accent, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("Requests")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                    Text(requests.count == 1 ? "1 person wants to connect" : "\(requests.count) people want to connect")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.75))
                }
                Spacer(minLength: 8)
                Text("\(requests.count)")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(style.onAccent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(style.accent, in: Capsule())
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.white.opacity(0.35))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("requestsRow")
    }

    private func row(_ conversation: ChatConversation) -> some View {
        let userId = conversation.counterpartyUserId ?? ""
        let profile = profiles[userId]
        let name = profile?.firstName ?? profile?.username ?? "Someone"
        let unread = conversation.unreadCount > 0
        return Button {
            onOpen(userId, profile?.firstName)
        } label: {
            HStack(spacing: 12) {
                ProfileAvatarView(url: profile?.avatarURL, name: name, size: 52, background: style.accent, foreground: style.onAccent)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(SocialDisplayTime.ago(conversation.lastMessageDate))
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.45))
                    }
                    HStack(spacing: 8) {
                        Text(preview(conversation))
                            .font(.subheadline)
                            .fontWeight(unread ? .semibold : .regular)
                            .foregroundColor(.white.opacity(unread ? 0.95 : 0.6))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if unread {
                            Text(conversation.unreadCount > 99 ? "99+" : "\(conversation.unreadCount)")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(style.onAccent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(style.accent, in: Capsule())
                                .accessibilityLabel("\(conversation.unreadCount) unread")
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(userId.isEmpty)
        .accessibilityIdentifier("conversationRow")
    }
}
#endif
