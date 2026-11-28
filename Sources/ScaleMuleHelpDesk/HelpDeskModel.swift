import Foundation
import ScaleMuleCore

/// What the help desk screen shows and does. It holds no network code: the
/// app hands it two calls (usually `SupportDeskService.messages` and
/// `.send`), so a test or a preview can hand it anything else.
@MainActor
public final class HelpDeskModel: ObservableObject {
    public typealias Load = () async -> ApiResponse<[SupportDeskMessage]>
    public typealias Send = (String) async -> ApiResponse<SupportDeskMessage>
    /// Sends a message from someone who is not signed in: the text, then the
    /// address they want the answer sent to.
    public typealias GuestSend = (String, String) async -> ApiResponse<SupportDeskMessage>

    /// The longest message the screen will send.
    public static let maxLength = 4000

    /// The conversation, oldest first.
    @Published public private(set) var thread: [SupportDeskMessage] = []
    /// What the person is typing.
    @Published public var draft = ""
    /// True until the first read of the conversation has answered.
    @Published public private(set) var isLoading = true
    @Published public private(set) var isSending = false
    /// A plain sentence for the person when reading or sending failed.
    @Published public private(set) var problem: String?
    /// The address a person who is not signed in wants the answer sent to.
    @Published public var replyEmail = ""
    /// Said under the form after a message went out.
    @Published public private(set) var confirmation: String?

    /// False when nobody is signed in. The person can still write when the
    /// app gave a guest call: they type the address to answer.
    public let signedIn: Bool
    private let load: Load
    private let sendMessage: Send
    private let sendGuestMessage: GuestSend?
    private let pollNanoseconds: UInt64

    public init(
        signedIn: Bool = true,
        pollSeconds: Double = 15,
        load: @escaping Load,
        send: @escaping Send,
        sendAsGuest: GuestSend? = nil
    ) {
        self.signedIn = signedIn
        self.load = load
        self.sendMessage = send
        self.sendGuestMessage = sendAsGuest
        self.pollNanoseconds = UInt64(max(1, pollSeconds) * 1_000_000_000)
    }

    /// True when the screen shows the form: signed in, or a guest call exists.
    public var canWrite: Bool { signedIn || sendGuestMessage != nil }
    /// True when the form asks for the address to answer.
    public var asksForEmail: Bool { !signedIn && sendGuestMessage != nil }

    /// The typed address, trimmed, when it looks like one.
    public var validReplyEmail: String? {
        let email = replyEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.count <= 254, !email.contains(where: \.isWhitespace) else { return nil }
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
              !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else { return nil }
        return email
    }

    public var canSend: Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canWrite, !isSending, !text.isEmpty, text.count <= Self.maxLength else { return false }
        return signedIn || validReplyEmail != nil
    }

    /// Read the conversation once. A failure here is shown to the person.
    public func start() async {
        guard signedIn else {
            isLoading = false
            return
        }
        await refresh(showProblem: true)
        isLoading = false
    }

    /// Read the conversation, then look for an answer on a timer until the
    /// task is cancelled (the screen closes). Failures of the timed reads are
    /// not shown: the person did not ask for them.
    public func watch() async {
        await start()
        guard signedIn else { return }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: pollNanoseconds)
            if Task.isCancelled { break }
            if !isSending { await refresh(showProblem: false) }
        }
    }

    public func refresh(showProblem: Bool) async {
        switch await load() {
        case .success(let messages):
            // Never drop what is on screen for an older, shorter answer.
            if messages.count >= thread.count || thread.isEmpty { thread = messages }
        case .failure(let error):
            if showProblem { problem = error.userFacingMessage }
        }
    }

    /// Send what the person typed. The text stays in the box when it could
    /// not be sent.
    public func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        isSending = true
        problem = nil
        confirmation = nil
        let guestEmail = signedIn ? nil : validReplyEmail
        let result: ApiResponse<SupportDeskMessage>
        if let guestEmail, let sendGuestMessage {
            result = await sendGuestMessage(text, guestEmail)
        } else {
            result = await sendMessage(text)
        }
        isSending = false
        switch result {
        case .success(let message):
            draft = ""
            if !thread.contains(where: { $0.id == message.id }) { thread.append(message) }
            confirmation = guestEmail.map { "Sent. We'll answer at \($0)." } ?? "Sent. We answer here."
        case .failure(let error):
            problem = error.userFacingMessage
        }
    }
}
