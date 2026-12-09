import Foundation
import Combine
import ScaleMuleCore
import ScaleMuleRealtime
import ScaleMuleSafety

/// One direct conversation, for a chat screen: its messages (oldest first),
/// sending with the message shown at once, the other person's typing and
/// "seen", older pages, delete and report. Messages arrive live over
/// `RealtimeClient`; after a dropped connection the model fetches what it
/// missed.
///
/// Make one per screen with the other person's id; `start()` when the screen
/// appears, `stop()` when it goes.
@MainActor
public final class ChatThreadModel: ObservableObject {
    /// Oldest first.
    @Published public private(set) var messages: [ChatMessage] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var hasLoaded = false
    @Published public private(set) var hasOlder = false
    @Published public private(set) var isLoadingOlder = false
    @Published public private(set) var otherIsTyping = false
    /// When the other person last read the conversation.
    @Published public private(set) var otherLastRead: Date?
    /// The server refused the last send because one of the two blocked the other.
    @Published public private(set) var cannotMessage = false
    /// The app lets only connected people message, and these two are not
    /// connected (Chat answered `CONNECTION_REQUIRED`). Offer "Connect"
    /// (`ScaleMuleConnections`), then call `connectionChanged()`.
    @Published public private(set) var needsConnection = false
    @Published public var errorMessage: String?

    public let peerUserId: String
    public let myUserId: String
    public private(set) var conversation: ChatConversation?
    /// The longest message `send` accepts.
    public var maxLength = 2000

    private let chat: ChatService
    private let realtime: RealtimeClient?
    private weak var inbox: ChatInboxModel?
    private let now: () -> Date

    private struct ReactionKey: Hashable {
        let message: String
        let emoji: String
        let user: String
    }
    private struct ReactionChange {
        let key: ReactionKey
        let added: Bool
    }
    private var pendingReactions = Set<ReactionKey>()
    private var eventDates = [ReactionKey: Date]()
    private var loadingReactionPages = [UUID: [ReactionChange]]()
    private var isCatchingUp = false
    private var roomEventsDuringLoad: [RealtimeEvent]?
    private var channel: RealtimeSubscription?
    private var events: RealtimeSubscription?
    private var reconnects: AnyCancellable?
    private var isOnScreen = false
    private var visibilityGeneration = 0
    /// The oldest and newest message ids the server has given, deleted ones
    /// included: paging continues from these.
    private var oldestId: String?
    private var newestId: String?
    private var typingOff: Task<Void, Never>?
    private var lastTypingSent: Date?
    private var sentTyping = false

    public init(
        peerUserId: String,
        myUserId: String,
        chat: ChatService,
        realtime: RealtimeClient?,
        inbox: ChatInboxModel? = nil,
        conversation: ChatConversation? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.peerUserId = peerUserId
        self.myUserId = myUserId
        self.chat = chat
        self.realtime = realtime
        self.inbox = inbox
        self.conversation = conversation ?? inbox?.conversation(with: peerUserId)
        self.now = now
    }

    /// Bind directly to a curated room after membership has been verified.
    public convenience init(room: CommunityRoom, myUserId: String, chat: ChatService, realtime: RealtimeClient?) {
        self.init(peerUserId: "", myUserId: myUserId, chat: chat, realtime: realtime,
                  conversation: ChatConversation(id: room.conversationId, conversationType: "channel", name: room.title))
    }

    // MARK: - On and off screen

    public func start() async {
        isOnScreen = true
        guard !isLoading else { return }
        guard !hasLoaded else {
            listen()
            await catchUp()
            return
        }
        let generation = visibilityGeneration
        isLoading = true
        defer { if generation == visibilityGeneration { isLoading = false } }
        guard await findConversation(), generation == visibilityGeneration, isOnScreen,
              let id = conversation?.id else { return }
        if conversation?.conversationType == "channel" { roomEventsDuringLoad = [] }
        listen()
        let reactions = beginReactionPage()
        let initial = await chat.messages(conversationId: id)
        guard generation == visibilityGeneration, isOnScreen else {
            loadingReactionPages.removeValue(forKey: reactions)
            return
        }
        switch initial {
        case .success(let page):
            merge(page.messages.reversed())
            oldestId = page.messages.last?.id
            newestId = page.messages.first?.id
            hasOlder = page.hasMore
            finishReactionPage(reactions)
            let buffered = roomEventsDuringLoad ?? []
            roomEventsDuringLoad = nil
            for event in buffered { handle(event) }
            hasLoaded = true
            errorMessage = nil
        case .failure(let error):
            loadingReactionPages.removeValue(forKey: reactions)
            roomEventsDuringLoad = nil
            errorMessage = error.userFacingMessage
            return
        }
        if conversation?.isDirect == true, case .success(let statuses) = await chat.readStatus(conversationId: id) {
            noteRead(statuses.first { !ChatID.same($0.userId, myUserId) }?.lastReadDate)
        }
        await markRead()
    }

    public func stop() {
        visibilityGeneration += 1
        isOnScreen = false
        isLoading = false
        if inbox?.openConversationId == conversation?.id { inbox?.openConversationId = nil }
        channel?.cancel()
        channel = nil
        events?.cancel()
        events = nil
        reconnects = nil
        typingOff?.cancel()
        otherIsTyping = false
        stopTyping()
        if conversation?.conversationType == "channel" {
            // A moderator may take down or edit a post while the room is closed.
            roomEventsDuringLoad = nil
            hasLoaded = false
            messages.removeAll { $0.delivery == .sent }
            oldestId = nil
            newestId = nil
            hasOlder = false
        }
    }

    private func findConversation() async -> Bool {
        if conversation != nil { return true }
        if let known = inbox?.conversation(with: peerUserId) {
            conversation = known
            return true
        }
        switch await chat.directConversation(with: peerUserId) {
        case .success(let found):
            conversation = found
            return true
        case .failure(let error):
            if Self.needsConnection(error) {
                needsConnection = true
                errorMessage = nil
                // Chat opens nothing for two people who are not connected,
                // but what they said before is still theirs to read.
                if case .success(let list) = await chat.conversations(perPage: 100, type: "direct"),
                   let earlier = list.first(where: { ChatID.same($0.counterpartyUserId, peerUserId) }) {
                    conversation = earlier
                    return true
                }
            } else {
                errorMessage = error.userFacingMessage
            }
            return false
        }
    }

    /// Chat's refusal for two people who are not connected.
    static func needsConnection(_ error: ApiError) -> Bool {
        error.rawCode == "CONNECTION_REQUIRED"
    }

    /// The two became connected (or stopped being): try again.
    public func connectionChanged() async {
        needsConnection = false
        cannotMessage = false
        errorMessage = nil
        if hasLoaded {
            await catchUp()
        } else if isOnScreen {
            await start()
        }
    }

    private func listen() {
        guard isOnScreen, let id = conversation?.id else { return }
        inbox?.openConversationId = id
        guard let realtime, events == nil else { return }
        channel = realtime.subscribe("conversation:\(id)")
        events = realtime.onEvent { [weak self] event in self?.handle(event) }
        reconnects = realtime.$connectionCount
            .dropFirst()
            .filter { $0 > 1 }
            .sink { [weak self] _ in Task { await self?.catchUp() } }
    }

    /// Chat counts every message after my last read as unread, my own too,
    /// so this follows each message that arrives and each one I send.
    private func markRead() async {
        guard isOnScreen, let id = conversation?.id else { return }
        inbox?.noteRead(conversationId: id)
        guard !messages.isEmpty else { return }
        _ = await chat.markRead(conversationId: id)
    }

    // MARK: - Reading

    public func isMine(_ message: ChatMessage) -> Bool {
        ChatID.same(message.senderId, myUserId)
    }

    /// The latest message of mine the other person has read: "Seen" goes under it.
    public var seenMessageId: String? {
        guard let otherLastRead else { return nil }
        return messages.last { message in
            guard isMine(message), message.delivery == .sent, !message.isDeleted, let sent = message.createdDate else { return false }
            return sent <= otherLastRead
        }?.id
    }

    public func loadOlder() async {
        guard hasOlder, !isLoadingOlder, let id = conversation?.id, let oldest = oldestId else { return }
        let generation = visibilityGeneration
        isLoadingOlder = true
        let reactions = beginReactionPage()
        defer { finishReactionPage(reactions); isLoadingOlder = false }
        let page = await chat.messages(conversationId: id, before: oldest)
        guard generation == visibilityGeneration else { return }
        switch page {
        case .success(let page):
            let known = Set(messages.map(\.id))
            messages.insert(contentsOf: page.messages.reversed().filter { !known.contains($0.id) && !$0.isDeleted }, at: 0)
            if let last = page.messages.last?.id { oldestId = last }
            hasOlder = page.hasMore && !page.messages.isEmpty
        case .failure(let error):
            errorMessage = error.userFacingMessage
        }
    }

    /// What arrived while the connection was down.
    func catchUp() async {
        guard isOnScreen, hasLoaded, !isCatchingUp, let id = conversation?.id else { return }
        isCatchingUp = true
        defer { isCatchingUp = false }
        if conversation?.conversationType == "channel" {
            stop()
            await start()
            return
        }
        await refreshLoadedReactions(in: id)
        guard isOnScreen, hasLoaded else { return }
        guard var cursor = newestId else {
            let reactions = beginReactionPage()
            if case .success(let page) = await chat.messages(conversationId: id) {
                merge(page.messages.reversed())
                oldestId = oldestId ?? page.messages.last?.id
                newestId = page.messages.first?.id
            }
            finishReactionPage(reactions)
            await markRead()
            return
        }
        // `after` pages run oldest first; a long absence takes a few pages.
        for _ in 0..<5 {
            let reactions = beginReactionPage()
            defer { finishReactionPage(reactions) }
            guard case .success(let page) = await chat.messages(conversationId: id, limit: 100, after: cursor), let last = page.messages.last else { break }
            merge(page.messages)
            cursor = last.id
            newestId = last.id
            if !page.hasMore { break }
        }
        await markRead()
    }

    /// Add messages (oldest first) that are not here yet.
    private func merge<S: Sequence>(_ incoming: S) where S.Element == ChatMessage {
        for message in incoming { add(message) }
    }

    private func add(_ message: ChatMessage) {
        // Chat keeps a deleted message as a placeholder; here it is gone.
        if message.isDeleted {
            messages.removeAll { $0.id == message.id }
            return
        }
        if let index = messages.firstIndex(where: { $0.id == message.id }) {
            var kept = message
            kept.delivery = .sent
            if messages[index] != kept { messages[index] = kept }
            return
        }
        // My own message, announced before the send call answered.
        if isMine(message), let index = messages.firstIndex(where: { $0.delivery == .sending && $0.content == message.content }) {
            messages[index] = message
            return
        }
        // Keep what is still being sent below what has arrived.
        let firstUnsent = messages.firstIndex { $0.delivery != .sent } ?? messages.endIndex
        messages.insert(message, at: firstUnsent)
    }

    // MARK: - Reactions

    public func hasMyReaction(_ reaction: ChatReaction) -> Bool {
        reaction.userIds.contains { ChatID.same($0, myUserId) }
    }

    /// The live echo and the HTTP acknowledgement may arrive in either order.
    /// Only confirmed membership changes affect counts.
    public func toggleReaction(_ rawEmoji: String, on messageId: String) async {
        let trimmed = rawEmoji.trimmingCharacters(in: .whitespacesAndNewlines)
        let emoji = trimmed.hasPrefix(":") && trimmed.hasSuffix(":") ? trimmed.lowercased() : trimmed
        guard !emoji.isEmpty, !cannotMessage, !needsConnection,
              let message = messages.first(where: { $0.id == messageId && $0.delivery == .sent }) else { return }
        let key = ReactionKey(message: messageId, emoji: emoji, user: ChatID.key(myUserId))
        guard pendingReactions.insert(key).inserted else { return }
        defer { pendingReactions.remove(key) }
        let added = !message.reactions.contains { $0.emoji == emoji && hasMyReaction($0) }
        let previousEvent = eventDates[key]
        let result = added ? await chat.react(messageId: messageId, emoji: emoji)
                           : await chat.removeReaction(messageId: messageId, emoji: emoji)
        switch result {
        case .success:
            if eventDates[key] == previousEvent { applyReaction(ReactionChange(key: key, added: added)) }
        case .failure(let error):
            errorMessage = error.userFacingMessage
        }
    }

    /// Each outstanding page retains live updates until its server snapshot has been installed.
    private func beginReactionPage() -> UUID {
        let token = UUID()
        loadingReactionPages[token] = []
        return token
    }

    private func finishReactionPage(_ token: UUID) {
        for change in loadingReactionPages.removeValue(forKey: token) ?? [] { updateMessageReaction(change) }
    }

    private func applyReaction(_ change: ReactionChange) {
        for token in loadingReactionPages.keys { loadingReactionPages[token]?.append(change) }
        updateMessageReaction(change)
    }

    private func updateMessageReaction(_ change: ReactionChange) {
        let key = change.key
        guard let index = messages.firstIndex(where: { $0.id == key.message }) else { return }
        var reactions = messages[index].reactions
        if let i = reactions.firstIndex(where: { $0.emoji == key.emoji }) {
            let present = reactions[i].userIds.contains { ChatID.same($0, key.user) }
            guard present != change.added else { return }
            if change.added {
                reactions[i].userIds.append(key.user)
                reactions[i].count += 1
            } else {
                reactions[i].userIds.removeAll { ChatID.same($0, key.user) }
                reactions[i].count -= 1
                if reactions[i].count <= 0 { reactions.remove(at: i) }
            }
        } else if change.added {
            reactions.append(ChatReaction(emoji: key.emoji, count: 1, userIds: [key.user]))
        } else { return }
        messages[index].reactions = reactions
    }

    /// Catch reactions on older, already displayed messages without replaying the whole conversation.
    private func refreshLoadedReactions(in conversation: String) async {
        let loaded = messages.filter { $0.delivery == .sent }.map(\.id)
        for start in stride(from: 0, to: loaded.count, by: 99) {
            guard isOnScreen, !Task.isCancelled else { return }
            let end = min(start + 99, loaded.count)
            let anchor = loaded[(start + end) / 2]
            let reactions = beginReactionPage()
            defer { finishReactionPage(reactions) }
            let result = await chat.messages(around: anchor, in: conversation, limit: (end - start + 1) / 2)
            guard isOnScreen else { return }
            if case .failure(let error) = result, error.statusCode == 401 || error.statusCode == 403 {
                // Membership changed while the app was offline.
                messages = []
                oldestId = nil
                newestId = nil
                hasOlder = false
                hasLoaded = false
                cannotMessage = true
                errorMessage = error.userFacingMessage
                return
            }
            guard case .success(let page) = result else { return }
            let fresh = Dictionary(page.messages.map { ($0.id, $0.reactions) }, uniquingKeysWith: { _, last in last })
            for i in messages.indices {
                if let reactions = fresh[messages[i].id], reactions != messages[i].reactions {
                    messages[i].reactions = reactions
                }
            }
        }
    }

    // MARK: - Writing

    /// Send `text`. The message shows at once as `.sending`; a failure leaves
    /// it as `.failed` for `retry` or `discard`.
    @discardableResult
    public func send(_ text: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard trimmed.count <= maxLength else {
            errorMessage = "That message is too long. Keep it under \(maxLength) characters."
            return false
        }
        let local = ChatMessage(id: "local-\(UUID().uuidString)", content: trimmed, senderId: myUserId, createdAt: ChatDate.text(now()), delivery: .sending)
        messages.append(local)
        sentTyping = false
        lastTypingSent = nil
        return await deliver(localId: local.id, text: trimmed)
    }

    /// Try a failed message again.
    @discardableResult
    public func retry(_ message: ChatMessage) async -> Bool {
        guard let index = messages.firstIndex(where: { $0.id == message.id && $0.delivery == .failed }) else { return false }
        messages[index].delivery = .sending
        return await deliver(localId: message.id, text: message.content)
    }

    /// Drop a message that failed to send.
    public func discard(_ message: ChatMessage) {
        messages.removeAll { $0.id == message.id && $0.delivery == .failed }
    }

    private func deliver(localId: String, text: String) async -> Bool {
        guard await findConversation(), let conversation else {
            fail(localId)
            return false
        }
        listen()
        switch await chat.send(conversationId: conversation.id, text: text) {
        case .success(let sent):
            if messages.contains(where: { $0.id == sent.id }) {
                // The live event got here first and took the local one's place.
                messages.removeAll { $0.id == localId }
            } else if let index = messages.firstIndex(where: { $0.id == localId }) {
                messages[index] = sent
            } else {
                add(sent)
            }
            hasLoaded = true
            cannotMessage = false
            needsConnection = false
            errorMessage = nil
            newestId = sent.id
            if oldestId == nil { oldestId = sent.id }
            inbox?.noteSent(sent, in: conversation)
            await markRead()
            return true
        case .failure(let error):
            fail(localId)
            if conversation.isDirect && Self.needsConnection(error) {
                // The connection ended: what was said stays readable.
                needsConnection = true
                errorMessage = nil
            } else if error.statusCode == 403 {
                cannotMessage = true
                errorMessage = conversation.isDirect ? "You can't send messages to this person." : "You can't post in this room."
            } else {
                errorMessage = error.userFacingMessage
            }
            return false
        }
    }

    private func fail(_ localId: String) {
        guard let index = messages.firstIndex(where: { $0.id == localId }) else { return }
        messages[index].delivery = .failed
    }

    /// Delete one of my messages for both people.
    @discardableResult
    public func delete(_ message: ChatMessage) async -> Bool {
        guard isMine(message), message.delivery == .sent else {
            discard(message)
            return true
        }
        switch await chat.deleteMessage(id: message.id) {
        case .success:
            messages.removeAll { $0.id == message.id }
            return true
        case .failure(let error):
            errorMessage = error.userFacingMessage
            return false
        }
    }

    @discardableResult
    public func report(_ message: ChatMessage, reason: ChatReportReason, description: String? = nil) async -> Bool {
        if conversation?.conversationType == "channel" {
            let category: ReportCategory
            switch reason {
            case .spam: category = .spam
            case .harassment: category = .harassment
            case .hate: category = .hateSpeech
            case .violence: category = .violence
            case .other: category = .other
            }
            let result = await ReportService(client: chat.client).report(.message, id: message.id, category: category,
                                                                         reporterId: myUserId, description: description)
            if let error = result.error { errorMessage = error.userFacingMessage }
            return result.isSuccess
        }
        switch await chat.report(messageId: message.id, reason: reason, description: description) {
        case .success:
            return true
        case .failure(let error):
            errorMessage = error.userFacingMessage
            return false
        }
    }

    /// Call as the text box changes: tells the other person I am typing, at
    /// most once every few seconds, and that I stopped when the box empties.
    public func typingChanged(hasText: Bool) {
        guard let id = conversation?.id, hasLoaded else { return }
        if hasText {
            if let lastTypingSent, now().timeIntervalSince(lastTypingSent) < 3 { return }
            lastTypingSent = now()
            sentTyping = true
            Task { _ = await chat.setTyping(conversationId: id, isTyping: true) }
        } else {
            stopTyping()
        }
    }

    private func stopTyping() {
        guard sentTyping, let id = conversation?.id else { return }
        sentTyping = false
        lastTypingSent = nil
        Task { _ = await chat.setTyping(conversationId: id, isTyping: false) }
    }

    // MARK: - Live events

    private struct Fields: Decodable {
        let conversationId: String?
        let userId: String?
        let messageId: String?
        let id: String?
        let lastReadAt: String?
        let content: String?
        let emoji: String?
        let action: String?
        let timestamp: String?
        let newContent: String?
        let plainText: String?
        let newPlainText: String?

        enum CodingKeys: String, CodingKey {
            case id, content, emoji, action, timestamp
            case conversationId = "conversation_id"
            case userId = "user_id"
            case messageId = "message_id"
            case lastReadAt = "last_read_at"
            case newContent = "new_content"
            case plainText = "plain_text"
            case newPlainText = "new_plain_text"
        }
    }

    func handle(_ event: RealtimeEvent) {
        guard let id = conversation?.id, let fields = event.decode(Fields.self) else { return }
        // The conversation's channel, or my own channel naming this conversation.
        let mine = event.channel == "conversation:\(id)" || (event.channel.hasPrefix("private:") && fields.conversationId == id)
        guard mine else { return }
        if roomEventsDuringLoad != nil {
            roomEventsDuringLoad?.append(event)
            return
        }
        switch event.name {
        case "new_message":
            guard let message = event.decode(ChatMessage.self) else { return }
            let isNew = !messages.contains { $0.id == message.id }
            add(message)
            newestId = message.id
            if isNew, !isMine(message) {
                setOtherTyping(false)
                Task { await markRead() }
            }
        case "reaction":
            guard let message = fields.messageId, let emoji = fields.emoji, let user = fields.userId,
                  let action = fields.action, ["added", "removed"].contains(action),
                  !loadingReactionPages.isEmpty || messages.contains(where: { $0.id == message }) else { return }
            let key = ReactionKey(message: message, emoji: emoji, user: ChatID.key(user))
            if let date = fields.timestamp.flatMap(ChatDate.parse) {
                if let previous = eventDates[key], previous > date { return }
                eventDates[key] = date
            }
            applyReaction(ReactionChange(key: key, added: action == "added"))
        case "message_deleted":
            guard let messageId = fields.messageId ?? fields.id else { return }
            messages.removeAll { $0.id == messageId }
        case "message_edited":
            guard let messageId = fields.messageId ?? fields.id,
                  let index = messages.firstIndex(where: { $0.id == messageId }),
                  let text = fields.newPlainText ?? fields.plainText ?? fields.newContent ?? fields.content else { return }
            messages[index].content = text
            messages[index].isEdited = true
        case "messages_read":
            guard !ChatID.same(fields.userId, myUserId) else { return }
            noteRead(fields.lastReadAt.flatMap(ChatDate.parse))
        case "user_typing":
            guard !ChatID.same(fields.userId, myUserId) else { return }
            setOtherTyping(true)
        case "user_stopped_typing":
            guard !ChatID.same(fields.userId, myUserId) else { return }
            setOtherTyping(false)
        default:
            break
        }
    }

    private func noteRead(_ date: Date?) {
        guard let date, date > (otherLastRead ?? .distantPast) else { return }
        otherLastRead = date
    }

    private func setOtherTyping(_ typing: Bool) {
        typingOff?.cancel()
        if otherIsTyping != typing { otherIsTyping = typing }
        guard typing else { return }
        // A phone that goes away never says it stopped.
        typingOff = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            self?.otherIsTyping = false
        }
    }
}
