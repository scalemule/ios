#if os(iOS)
import SwiftUI
import ScaleMuleCore
import ScaleMuleRealtime

/// A public text room. Present inside a NavigationStack and key the view by
/// signed-in user and room. The host supplies its public display-name policy.
@MainActor
public struct CommunityRoomView: View {
    private let room: CommunityRoom
    private let chat: ChatService
    private let name: (String) -> String
    private let hidesAuthor: (String) -> Bool
    @StateObject private var live: RealtimeClient
    @StateObject private var thread: ChatThreadModel
    @Environment(\.scenePhase) private var scene
    @State private var member: Bool?
    @State private var working = false
    @State private var onScreen = false
    @State private var generation = 0
    @State private var blocked: [String] = []
    @State private var reported = Set<String>()
    @State private var reporting: ChatMessage?
    @State private var managing = false
    @State private var leaveConfirmation = false
    @State private var notice: String?
    @State private var draft = ""

    public init(room: CommunityRoom, app: ScaleMuleApp, userId: String,
                displayName: @escaping (String) -> String, hidesAuthor: @escaping (String) -> Bool = { _ in false }) {
        self.room = room
        let service = ChatService(app: app)
        chat = service
        name = displayName
        self.hidesAuthor = hidesAuthor
        let realtime = RealtimeClient(app: app)
        _live = StateObject(wrappedValue: realtime)
        _thread = StateObject(wrappedValue: ChatThreadModel(room: room, myUserId: userId, chat: service, realtime: realtime))
    }

    public var body: some View {
        VStack(spacing: 12) {
            if let notice = notice ?? thread.errorMessage {
                Text(notice).font(.callout).accessibilityLabel("Room update. " + notice)
            }
            switch member {
            case nil:
                if notice == nil { ProgressView("Opening room") }
                else { Button("Try again") { Task { await open() } } }
            case false:
                Image(systemName: "bubble.left.and.bubble.right").font(.largeTitle)
                Text("Join the conversation").font(.title2.bold())
                Text("Members can read what you post. Keep it friendly and leave personal information out. You can report messages, block a member, or leave at any time.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Join room") { Task { await setMember(true) } }.buttonStyle(.borderedProminent).disabled(working)
            case true:
                timeline
                Divider()
                HStack {
                    TextField("Message the room", text: $draft, axis: .vertical)
                        .lineLimit(1...4).textFieldStyle(.roundedBorder)
                    Button("Send") {
                        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard CommunityTextFilter.permits(text) else { notice = "Please rephrase this message before posting."; return }
                        notice = nil
                        draft = ""
                        Task { await thread.send(text) }
                    }
                    .disabled(!thread.hasLoaded || thread.cannotMessage || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.count > thread.maxLength)
                }
                if draft.count > thread.maxLength { Text("Keep your message under \(thread.maxLength + 1) characters.").font(.caption) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal)
        .navigationTitle(room.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if member == true {
                Menu {
                    Button("Blocked members") { managing = true }
                    Button("Leave room", role: .destructive) { leaveConfirmation = true }
                } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Room options") }
            }
        }
        .confirmationDialog("Leave this room?", isPresented: $leaveConfirmation, titleVisibility: .visible) {
            Button("Leave room", role: .destructive) { Task { await setMember(false) } }
        }
        .confirmationDialog("Report this message", isPresented: Binding(get: { reporting != nil }, set: { if !$0 { reporting = nil } }),
                            titleVisibility: .visible, presenting: reporting) { message in
            ForEach(ChatReportReason.allCases, id: \.self) { reason in
                Button(reason.rawValue.capitalized) { Task {
                    if await thread.report(message, reason: reason) { reported.insert(message.id); notice = "Report sent." }
                } }
            }
        }
        .sheet(isPresented: $managing) {
            NavigationStack {
                List {
                    if blocked.isEmpty { Text("You haven’t blocked anyone in chat.").foregroundStyle(.secondary) }
                    ForEach(blocked, id: \.self) { user in
                        HStack {
                            Text(name(user)); Spacer()
                            Button("Unblock") { Task { await changeBlock(user, block: false) } }
                        }
                    }
                }
                .navigationTitle("Blocked members")
                .toolbar { Button("Done") { managing = false } }
            }
        }
        .onAppear { onScreen = true }
        .task(id: scene) {
            if scene == .active { await open() } else { pause() }
        }
        .onDisappear { onScreen = false; pause() }
    }

    private var visible: [ChatMessage] {
        let excluded = Set(blocked.map(ChatID.key))
        return thread.messages.filter {
            $0.messageType == "text" && CommunityTextFilter.permits($0.content) && !$0.isDeleted && !reported.contains($0.id)
                && !excluded.contains(ChatID.key($0.senderId)) && !hidesAuthor($0.senderId)
        }
    }

    private var timeline: some View {
        let messages = visible
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if thread.hasOlder { Button("Earlier messages") { Task { await thread.loadOlder() } }.disabled(thread.isLoadingOlder) }
                    if thread.isLoading { ProgressView() }
                    else if !thread.hasLoaded {
                        Button("Reload messages") { Task { await thread.start() } }
                    } else if messages.isEmpty { Text("Start the conversation.").foregroundStyle(.secondary) }
                    ForEach(messages) { message in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(thread.isMine(message) ? "You" : name(message.senderId)).font(.caption.bold()).foregroundStyle(.secondary)
                                Text(verbatim: message.content)
                                if message.delivery == .failed {
                                    Button("Retry sending") { Task { await thread.retry(message) } }
                                } else if message.delivery == .sending { Text("Sending…").font(.caption) }
                            }
                            Spacer()
                            Menu {
                                if thread.isMine(message) {
                                    Button("Remove message", role: .destructive) { Task { await thread.delete(message) } }
                                } else {
                                    Button("Report message") { reporting = message }
                                    Button("Block member", role: .destructive) { Task { await changeBlock(message.senderId, block: true) } }
                                }
                            } label: { Image(systemName: "ellipsis").padding(8).accessibilityLabel("Message options") }
                            .disabled(message.delivery == .sending)
                        }.id(message.id)
                    }
                }.padding(.vertical, 8)
            }
            .onChange(of: messages.last?.id) { last in
                if let last { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    private func pause() {
        generation += 1
        thread.stop()
        live.disconnect()
        member = nil
    }

    private func open() async {
        guard onScreen, scene == .active else { return }
        generation += 1
        let request = generation
        member = nil
        notice = nil
        do {
            let joined = try await chat.communityMembership(room)
            try Task.checkCancellation()
            if joined {
                switch await chat.blockedUserIds() {
                case .success(let list): blocked = list
                case .failure(let error): throw error
                }
            }
            try Task.checkCancellation()
            guard generation == request else { return }
            member = joined
            if joined { live.connect(); await thread.start() }
        } catch {
            if !Task.isCancelled && request == generation { notice = (error as? ApiError)?.userFacingMessage ?? "The room couldn’t load." }
        }
    }

    private func setMember(_ value: Bool) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            try await chat.setCommunityMembership(value, in: room)
            if !value { pause(); draft = "" }
            await open()
        } catch { notice = (error as? ApiError)?.userFacingMessage ?? "Your membership couldn’t be updated." }
    }

    private func changeBlock(_ user: String, block: Bool) async {
        let result = block ? await chat.block(userId: user) : await chat.unblock(userId: user)
        if let error = result.error { notice = error.userFacingMessage; return }
        blocked.removeAll { ChatID.same($0, user) }
        if block { blocked.append(user) }
    }
}
#endif
