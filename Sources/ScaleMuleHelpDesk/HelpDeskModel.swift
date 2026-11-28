import Foundation
import ScaleMuleCore

/// What the help desk screen shows and does. It holds no network code: the
/// app hands it two calls (usually `SupportDeskService.messages` and
/// `.send`), so a test or a preview can hand it anything else.
@MainActor
public final class HelpDeskModel: ObservableObject {
    public typealias Load = () async -> ApiResponse<[SupportDeskMessage]>
    public typealias Send = (String) async -> ApiResponse<SupportDeskMessage>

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

    /// False when nobody is signed in: the screen then shows no message box.
    public let signedIn: Bool
    private let load: Load
    private let sendMessage: Send
    private let pollNanoseconds: UInt64

    public init(signedIn: Bool = true, pollSeconds: Double = 15, load: @escaping Load, send: @escaping Send) {
        self.signedIn = signedIn
        self.load = load
        self.sendMessage = send
        self.pollNanoseconds = UInt64(max(1, pollSeconds) * 1_000_000_000)
    }

    public var canSend: Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return signedIn && !isSending && !text.isEmpty && text.count <= Self.maxLength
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
        let result = await sendMessage(text)
        isSending = false
        switch result {
        case .success(let message):
            draft = ""
            if !thread.contains(where: { $0.id == message.id }) { thread.append(message) }
        case .failure(let error):
            problem = error.userFacingMessage
        }
    }
}
