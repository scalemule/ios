#if os(iOS)
import SwiftUI
import ScaleMuleChat
import ScaleMuleProfiles
import ScaleMuleMediaPosts

@available(iOS 17, *)
public struct DirectConversationScreen: View {
    private let peer: PublicProfile
    @ObservedObject private var session: MessagingSession

    public init(peer: PublicProfile, session: MessagingSession) {
        self.peer = peer
        self.session = session
    }

    public var body: some View {
        if let owner = session.owner {
            Conversation(peer: peer, owner: owner, session: session).id([owner, peer.id])
        } else {
            Text("Sign in to open messages.")
        }
    }

    private struct Conversation: View {
        let peer: PublicProfile
        @StateObject var thread: ChatThreadModel
        @State private var notice: String?
        @Environment(\.scenePhase) var phase
        @Environment(\.socialScreenStyle) var style

        init(peer: PublicProfile, owner: String, session: MessagingSession) {
            self.peer = peer
            _thread = StateObject(wrappedValue: ChatThreadModel(peerUserId: peer.id, myUserId: owner,
                                    chat: session.chat, realtime: session.realtime, inbox: session.inbox))
        }

        var body: some View {
            let name = peer.firstName ?? peer.username ?? "Conversation"
            ChatThreadScreen(model: thread, name: name, notice: $notice)
                .background(Color.black)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        HStack {
                            ProfileAvatarView(url: peer.avatarURL, name: name, size: 30,
                                              background: style.accent, foreground: style.onAccent)
                            Text(name).font(.headline)
                        }
                    }
                }
                .task { await thread.start() }
                .onChange(of: phase) { _, newValue in
                    if newValue == .active { Task { await thread.start() } }
                }
                .onDisappear { thread.stop() }
                .alert("Conversation", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: { Text(notice ?? "") }
        }
    }
}
#endif
