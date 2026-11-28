import XCTest
@testable import ScaleMuleHelpDesk
import ScaleMuleCore

@MainActor
final class HelpDeskModelTests: XCTestCase {
    private func message(_ id: String, _ text: String, _ from: SupportDeskMessage.Author = .you) -> SupportDeskMessage {
        SupportDeskMessage(id: id, text: text, from: from, sentAt: nil)
    }

    private let refused = ApiError(code: .internalError, message: "", statusCode: 503)

    func testOpeningReadsTheConversation() async {
        let model = HelpDeskModel(load: { .success([self.message("1", "Привет 🐶"), self.message("2", "你好", .team)]) }, send: { _ in .failure(self.refused) })
        XCTAssertTrue(model.isLoading)
        await model.start()
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.thread.map(\.text), ["Привет 🐶", "你好"])
        XCTAssertNil(model.problem)
    }

    func testAFailedFirstReadSaysSoInPlainWords() async {
        let model = HelpDeskModel(load: { .failure(self.refused) }, send: { _ in .failure(self.refused) })
        await model.start()
        XCTAssertEqual(model.thread, [])
        let problem = try? XCTUnwrap(model.problem)
        XCTAssertFalse((problem ?? "").localizedCaseInsensitiveContains("internal"), problem ?? "")
        XCTAssertTrue((problem ?? "").contains("try again"), problem ?? "")
    }

    func testATimedReadThatFailsShowsNothing() async {
        let model = HelpDeskModel(load: { .failure(self.refused) }, send: { _ in .failure(self.refused) })
        await model.refresh(showProblem: false)
        XCTAssertNil(model.problem)
    }

    func testSendingAddsTheMessageAndEmptiesTheBox() async {
        var sent: [String] = []
        let model = HelpDeskModel(load: { .success([]) }, send: { text in
            sent.append(text)
            return .success(self.message("m1", text))
        })
        await model.start()
        XCTAssertFalse(model.canSend, "nothing typed yet")
        model.draft = "  I can't add a photo 🐾  "
        XCTAssertTrue(model.canSend)
        await model.send()
        XCTAssertEqual(sent, ["I can't add a photo 🐾"], "sent trimmed, once")
        XCTAssertEqual(model.thread.map(\.id), ["m1"])
        XCTAssertEqual(model.draft, "")
        XCTAssertNil(model.problem)
    }

    func testAMessageThatCannotBeSentStaysInTheBox() async {
        let model = HelpDeskModel(load: { .success([]) }, send: { _ in .failure(self.refused) })
        await model.start()
        model.draft = "Не могу войти"
        await model.send()
        XCTAssertEqual(model.draft, "Не могу войти")
        XCTAssertEqual(model.thread, [])
        XCTAssertNotNil(model.problem)
        XCTAssertFalse(model.isSending)
    }

    func testTheSameMessageIsNeverShownTwice() async {
        let model = HelpDeskModel(load: { .success([self.message("m1", "Hello")]) }, send: { text in .success(self.message("m1", text)) })
        await model.start()
        model.draft = "Hello"
        await model.send()
        XCTAssertEqual(model.thread.count, 1)
    }

    func testAShorterAnswerNeverRemovesWhatIsOnScreen() async {
        var answers: [[SupportDeskMessage]] = [[message("1", "a"), message("2", "b", .team)], [message("1", "a")]]
        let model = HelpDeskModel(load: { .success(answers.removeFirst()) }, send: { _ in .failure(self.refused) })
        await model.start()
        await model.refresh(showProblem: false)
        XCTAssertEqual(model.thread.count, 2)
    }

    func testTooLongOrEmptyTextCannotBeSent() async {
        var calls = 0
        let model = HelpDeskModel(load: { .success([]) }, send: { text in
            calls += 1
            return .success(self.message("x", text))
        })
        model.draft = "   \n "
        XCTAssertFalse(model.canSend)
        await model.send()
        model.draft = String(repeating: "я", count: HelpDeskModel.maxLength + 1)
        XCTAssertFalse(model.canSend)
        await model.send()
        model.draft = String(repeating: "🐶", count: HelpDeskModel.maxLength)
        XCTAssertTrue(model.canSend, "the limit counts characters, not bytes")
        XCTAssertEqual(calls, 0)
    }

    func testSignedOutNeverReadsOrSends() async {
        var calls = 0
        let model = HelpDeskModel(signedIn: false, load: {
            calls += 1
            return .success([])
        }, send: { text in
            calls += 1
            return .success(self.message("x", text))
        })
        await model.watch()
        model.draft = "Hello"
        model.replyEmail = "sam@example.com"
        XCTAssertFalse(model.canSend)
        await model.send()
        XCTAssertEqual(calls, 0)
        XCTAssertFalse(model.isLoading)
    }

    func testSignedOutWithNoGuestCallShowsNoForm() {
        let model = HelpDeskModel(signedIn: false, load: { .success([]) }, send: { _ in .failure(self.refused) })
        XCTAssertFalse(model.canWrite)
        XCTAssertFalse(model.asksForEmail)
    }

    func testAGuestWritesWithTheAddressToAnswer() async {
        var loads = 0
        var sent: [(String, String)] = []
        let model = HelpDeskModel(signedIn: false, load: {
            loads += 1
            return .success([])
        }, send: { _ in
            XCTFail("a guest never uses the signed-in call")
            return .failure(self.refused)
        }, sendAsGuest: { text, email in
            sent.append((text, email))
            return .success(self.message("g1", text))
        })
        await model.start()
        XCTAssertEqual(loads, 0, "a guest has no conversation to read")
        XCTAssertTrue(model.canWrite)
        XCTAssertTrue(model.asksForEmail)

        model.draft = "Не могу войти 🐶"
        XCTAssertFalse(model.canSend, "no address to answer yet")
        for wrong in ["sam", "sam@", "@example.com", "sam@example", "sam @example.com", "sam@.com", "sam@example."] {
            model.replyEmail = wrong
            XCTAssertFalse(model.canSend, wrong)
        }
        model.replyEmail = "  sam.rivera+paw@example.co.uk "
        XCTAssertTrue(model.canSend)
        await model.send()

        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.0, "Не могу войти 🐶")
        XCTAssertEqual(sent.first?.1, "sam.rivera+paw@example.co.uk", "trimmed")
        XCTAssertEqual(model.thread.map(\.id), ["g1"], "what was sent stays on screen")
        XCTAssertEqual(model.draft, "")
        XCTAssertEqual(model.confirmation, "Sent. We'll answer at sam.rivera+paw@example.co.uk.")
        XCTAssertNil(model.problem)
    }

    func testAGuestMessageThatCannotBeSentKeepsTheTextAndTheAddress() async {
        let model = HelpDeskModel(signedIn: false, load: { .success([]) }, send: { _ in .failure(self.refused) },
                                  sendAsGuest: { _, _ in .failure(ApiError(code: .rateLimited, message: "Too many messages. Wait a while, then try again.", statusCode: 429)) })
        await model.start()
        model.draft = "Hello"
        model.replyEmail = "sam@example.com"
        await model.send()
        XCTAssertEqual(model.draft, "Hello")
        XCTAssertEqual(model.replyEmail, "sam@example.com")
        XCTAssertNil(model.confirmation)
        XCTAssertNotNil(model.problem)
    }

    func testASignedInSendSaysItWasSentAndWhereTheAnswerComes() async {
        let model = HelpDeskModel(load: { .success([]) }, send: { text in .success(self.message("m1", text)) })
        await model.start()
        XCTAssertNil(model.confirmation)
        model.draft = "Hello"
        await model.send()
        XCTAssertEqual(model.confirmation, "Sent. We answer here.")
        XCTAssertFalse(model.asksForEmail)
    }

    func testTheCoralMeetMarkShipsWithTheModule() throws {
        let url = try XCTUnwrap(CoralMeetMark.fileURL, "coralmeet-mark.png is missing from the module's resources")
        XCTAssertGreaterThan(try Data(contentsOf: url).count, 1_000)
        XCTAssertNotNil(CoralMeetMark.image)
    }

    func testTheAttributionLinkSaysWhichAppAndScreenItCameFrom() throws {
        let link = PoweredByCoralMeet.link(app: "firehosy_ios", surface: "help_desk")
        let items = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(link.host, "www.coralmeet.com")
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }),
                       ["utm_source": "powered_by", "utm_medium": "ios_app", "utm_campaign": "firehosy_ios", "utm_content": "help_desk"])
    }
}
