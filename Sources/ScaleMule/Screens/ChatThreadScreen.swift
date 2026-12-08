#if os(iOS)
import SwiftUI
import ScaleMuleChat

@available(iOS 17, *)
public struct ChatThreadScreen<ConnectionPrompt: View>: View {
    @Environment(\.socialScreenStyle) private var style
    private let connectionPrompt: () -> ConnectionPrompt

    public init(model: ChatThreadModel, name: String, notice: Binding<String?>,
                @ViewBuilder connectionPrompt: @escaping () -> ConnectionPrompt = { Text("Connect to send messages.") }) {
        self.model = model
        self.name = name
        self._notice = notice
        self.connectionPrompt = connectionPrompt
    }

    @ObservedObject var model: ChatThreadModel
    let name: String
    @Binding var notice: String?

    @State private var draft = ""
    @State private var reporting: ChatMessage?
    @FocusState private var writing: Bool
    private let bottom = "chat-bottom"

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if model.hasOlder {
                        Button {
                            let first = model.messages.first?.id
                            Task {
                                await model.loadOlder()
                                if let first { proxy.scrollTo(first, anchor: .top) }
                            }
                        } label: {
                            if model.isLoadingOlder {
                                ProgressView().tint(.white)
                            } else {
                                Text("Earlier messages").font(.footnote.weight(.semibold)).foregroundColor(style.accent)
                            }
                        }
                        .padding(.vertical, 12)
                        .accessibilityIdentifier("earlierMessages")
                    }
                    if model.messages.isEmpty { intro }
                    ForEach(Array(model.messages.enumerated()), id: \.element.id) { index, message in
                        if ConversationLayout.startsDay(index, in: model.messages) {
                            Text(ConversationLayout.day(message.createdDate))
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.white.opacity(0.45))
                                .padding(.top, 14)
                                .padding(.bottom, 6)
                        }
                        bubble(message, endsRun: ConversationLayout.endsRun(index, in: model.messages))
                            .id(message.id)
                    }
                    if model.otherIsTyping { typing }
                    Color.clear.frame(height: 8).id(bottom)
                }
                .padding(.horizontal, 12)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.messages.last?.id) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(bottom, anchor: .bottom) }
            }
            .onChange(of: model.otherIsTyping) { _, typing in
                if typing { withAnimation { proxy.scrollTo(bottom, anchor: .bottom) } }
            }
            .onChange(of: writing) { _, focused in
                if focused { withAnimation { proxy.scrollTo(bottom, anchor: .bottom) } }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .onChange(of: model.errorMessage) { _, message in
            // A refusal to send stays on screen in place of the text box.
            if let message, !model.cannotMessage { notice = message }
        }
        .confirmationDialog("Report this message?", isPresented: Binding(get: { reporting != nil }, set: { if !$0 { reporting = nil } }), titleVisibility: .visible) {
            ForEach(ChatReportReason.allCases, id: \.self) { reason in
                Button(ConversationLayout.title(reason)) { report(reason) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Send this message to moderation for review.")
        }
    }

    private var intro: some View {
        VStack(spacing: 8) {
            if model.needsConnection, !model.hasLoaded {
                Image(systemName: "person.2")
                    .font(.system(size: 34))
                    .foregroundColor(.white.opacity(0.35))
                Text("You and \(name) aren't connected yet")
                    .font(.headline)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
            } else if !model.hasLoaded, model.errorMessage == nil {
                ProgressView().tint(.white)
            } else if let error = model.errorMessage, !model.hasLoaded {
                Text(error).foregroundColor(.white.opacity(0.7)).multilineTextAlignment(.center)
                Button("Try again") { Task { await model.start() } }.tint(style.link)
            } else {
                Image(systemName: "hand.wave")
                    .font(.system(size: 34))
                    .foregroundColor(.white.opacity(0.35))
                Text("Say hello to \(name)")
                    .font(.headline)
                    .foregroundColor(.white)
                Text("Your messages here go only to \(name).")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
        .padding(.horizontal, 32)
        .accessibilityIdentifier("chatIntro")
    }

    private func bubble(_ message: ChatMessage, endsRun: Bool) -> some View {
        let mine = model.isMine(message)
        return VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
            Text(ConversationLayout.text(message))
                .font(.body)
                .foregroundColor(mine ? style.onAccent : .white)
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(mine ? style.accent : Color.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
                .opacity(message.delivery == .sending ? 0.6 : 1)
                .contextMenu {
                    if message.delivery == .sent && !model.cannotMessage && !model.needsConnection {
                        ForEach(style.reactions, id: \.self) { emoji in
                            Button(emoji) { Task { await model.toggleReaction(emoji, on: message.id) } }
                        }
                    }
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.content }
                    if mine {
                        Button("Delete", systemImage: "trash", role: .destructive) { Task { await model.delete(message) } }
                    } else {
                        Button("Report", systemImage: "flag", role: .destructive) { reporting = message }
                    }
                }
                .accessibilityIdentifier(mine ? "myMessage" : "theirMessage")
            if !message.reactions.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack { reactionButtons(message) }
                    VStack(alignment: mine ? .trailing : .leading) { reactionButtons(message) }
                }
            }
            if message.delivery == .failed {
                Button { Task { await model.retry(message) } } label: {
                    Label("Not sent. Tap to try again", systemImage: "exclamationmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.red)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("retryMessage")
            } else if message.id == model.seenMessageId {
                Text("Seen").font(.caption2).foregroundColor(.white.opacity(0.5))
            } else if endsRun, let date = message.createdDate, message.delivery == .sent {
                Text(date, style: .time).font(.caption2).foregroundColor(.white.opacity(0.35))
            }
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .padding(mine ? .leading : .trailing, 56)
        .padding(.bottom, endsRun ? 8 : 0)
    }

    private func reactionButtons(_ message: ChatMessage) -> some View {
        ForEach(message.reactions, id: \.emoji) { reaction in
            Button {
                Task { await model.toggleReaction(reaction.emoji, on: message.id) }
            } label: {
                Text("\(reaction.emoji) \(reaction.count)").font(.caption.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.secondary.opacity(0.18), in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(model.hasMyReaction(reaction) ? style.link : Color.white)
            .disabled(model.cannotMessage || model.needsConnection)
            .accessibilityLabel("\(reaction.emoji), \(reaction.count) reactions")
            .accessibilityAddTraits(model.hasMyReaction(reaction) ? .isSelected : [])
        }
    }

    private var typing: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini).tint(.white.opacity(0.6))
            Text("\(name) is typing…")
                .font(.footnote)
                .foregroundColor(.white.opacity(0.6))
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.08), in: Capsule())
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("typingIndicator")
    }

    @ViewBuilder
    private var composer: some View {
        if model.needsConnection {
            connectionPrompt()
        } else if model.cannotMessage {
            Text("You can't send messages to this person.")
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.6))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Color.black)
                .accessibilityIdentifier("cannotMessage")
        } else {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($writing)
                    .foregroundColor(.white)
                    .tint(style.accent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityIdentifier("messageField")
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 34))
                        .foregroundColor(canSend ? style.accent : .white.opacity(0.25))
                }
                .disabled(!canSend)
                .accessibilityLabel("Send")
                .accessibilityIdentifier("sendMessage")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.black)
            .onChange(of: draft) { _, text in
                model.typingChanged(hasText: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var canSend: Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text.count <= model.maxLength
    }

    private func send() {
        let text = draft
        draft = ""
        Task { await model.send(text) }
    }

    private func report(_ reason: ChatReportReason) {
        guard let message = reporting else { return }
        reporting = nil
        Task {
            if await model.report(message, reason: reason) {
                notice = "Thanks. We'll review this message."
            }
        }
    }
}

/// How a conversation is laid out; separate so it can be tested.
public enum ConversationLayout {
    /// The first message of a new day gets the day above it.
    public static func startsDay(_ index: Int, in messages: [ChatMessage], calendar: Calendar = .current) -> Bool {
        guard let date = messages[index].createdDate else { return false }
        guard index > 0, let before = messages[index - 1].createdDate else { return true }
        return !calendar.isDate(date, inSameDayAs: before)
    }

    /// The last message before the other person writes, or before a pause of
    /// ten minutes, shows its time.
    public static func endsRun(_ index: Int, in messages: [ChatMessage]) -> Bool {
        guard index + 1 < messages.count else { return true }
        let next = messages[index + 1]
        if next.senderId.caseInsensitiveCompare(messages[index].senderId) != .orderedSame { return true }
        guard let date = messages[index].createdDate, let after = next.createdDate else { return false }
        return after.timeIntervalSince(date) > 600
    }

    public static func day(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date else { return "" }
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .medium
        return formatter.string(from: date)
    }

    /// A message's text; a picture or file sent from another app is named.
    public static func text(_ message: ChatMessage) -> String {
        if !message.content.isEmpty { return message.content }
        if message.attachments.contains(where: \.isImage) || message.messageType == "image" { return "Photo" }
        if !message.attachments.isEmpty || message.messageType == "file" { return "Attachment" }
        return " "
    }

    public static func title(_ reason: ChatReportReason) -> String {
        switch reason {
        case .spam: return "Spam"
        case .harassment: return "Harassment or bullying"
        case .hate: return "Hate"
        case .violence: return "Violence or threats"
        case .other: return "Something else"
        }
    }
}
#endif
