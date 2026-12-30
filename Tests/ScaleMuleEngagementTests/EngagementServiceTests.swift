import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMuleEngagement

final class EngagementServiceTests: XCTestCase {
    private static func stampJSON(key: String = "welcome", kind: String = "user", subject: String = "user-1",
                                  title: String = "Добро пожаловать 欢迎 🐾", earned: Bool = false, isNew: Bool = false,
                                  have: Int = 1, need: Int = 2) -> String {
        let award = earned ? "\"award-\(key)\"" : "null"
        let earnedAt = earned ? "\"2026-12-19T20:00:00Z\"" : "null"
        return """
        {"key": "\(key)", "subject_kind": "\(kind)", "subject_id": "\(subject)", "title": "\(title)",
         "description": "You took your first steps.", "hint": "Do any two.", "icon": "paw", "category": "community",
         "earned": \(earned), "earned_at": \(earnedAt), "award_id": \(award), "is_new": \(isNew),
         "have": \(have), "need": \(need),
         "steps": [{"activity_key": "collection.saved", "title": "Save a rescue or a place", "done": true},
                   {"activity_key": "quiz.finished", "title": "Finish a quiz", "done": false}]}
        """
    }

    private static let streakJSON = """
    {"rule_key": "weekly", "title": "Weekly streak", "current": 3, "longest": 5, "this_week_done": false,
     "week_start": "2026-12-14", "protected_left": 1, "protected_per_month": 1,
     "weeks": [{"week_start": "2026-11-09", "state": "before"}, {"week_start": "2026-11-16", "state": "done"},
               {"week_start": "2026-11-23", "state": "protected"}, {"week_start": "2026-11-30", "state": "done"},
               {"week_start": "2026-12-07", "state": "done"}, {"week_start": "2026-12-14", "state": "open"}],
     "keeps": [{"activity_key": "contest.vote", "title": "Vote in Pet of the Month"}]}
    """

    private static func picksJSON(done: Int = 1) -> String {
        """
        {"week_start": "2026-12-14", "week_end": "2026-12-20", "done_count": \(done), "picks": [
          {"id": "pick-1", "slot": "discover", "kind": "place", "ref_id": "heather-farm", "title": "Heather Farm",
           "body": "A fenced dog park.", "minutes": 1, "action_label": "See it", "done": \(done > 0)},
          {"id": "pick-2", "slot": "learn", "kind": "quiz", "ref_id": "quiz-1", "title": "Trail manners",
           "body": "Three questions.", "minutes": 2, "action_label": "Start", "done": \(done > 1)}]}
        """
    }

    private static let switchesJSON = """
    {"awards": true, "streaks": true, "picks": true, "quizzes": true, "collections": true, "sharing": false, "reminders": false}
    """

    private func service(signedIn: Bool) async -> EngagementService {
        let (app, _) = createTestClient()
        if signedIn {
            let creds = CredentialSet(sessionToken: "sess_123", sessionExpiresAt: Date().addingTimeInterval(3600))
            try? await app.sessionManager.setCredentials(creds)
        }
        return EngagementService(client: app.client)
    }

    private func refusal(_ status: Int, _ code: String, _ message: String) -> (HTTPURLResponse, Data) {
        TestFixtures.mockResponse(statusCode: status, json: """
        {"success": false, "error": {"code": "\(code)", "message": "\(message)"}}
        """)
    }

    // MARK: - Summary

    func testTheSummaryCarriesStreakStampsPicksAndWhatIsOn() async {
        let engagement = await service(signedIn: true)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/v1/engagement/me")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sess_123")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            // Asked once for each pet, ten at most.
            XCTAssertEqual(query.first { $0.name == "entities" }?.value, "pet-1,pet-2")
            return TestFixtures.envelopedResponse(json: """
            {"switches": \(Self.switchesJSON), "streak": \(Self.streakJSON),
             "stamps": [\(Self.stampJSON()), \(Self.stampJSON(key: "collector", title: "Collector", have: 0, need: 10))],
             "new_stamps": [\(Self.stampJSON(key: "first-portrait", kind: "entity", subject: "pet-1", title: "First portrait", earned: true, isNew: true, have: 1, need: 1))],
             "picks": \(Self.picksJSON()), "saved_count": 4}
            """)
        }
        let home = assertApiSuccess(await engagement.summary(entityIds: ["pet-1", "pet-2", "pet-1", ""]))
        XCTAssertEqual(home?.switches.picks, true)
        XCTAssertEqual(home?.switches.sharing, false)
        XCTAssertEqual(home?.switches.anyOn, true)
        XCTAssertEqual(home?.streak?.current, 3)
        XCTAssertEqual(home?.streak?.thisWeekDone, false)
        XCTAssertEqual(home?.streak?.weeks.map(\.state), [.before, .done, .protected, .done, .done, .open])
        XCTAssertEqual(home?.streak?.keeps.first?.title, "Vote in Pet of the Month")
        let welcome = home?.stamp("welcome")
        XCTAssertEqual(welcome?.title, "Добро пожаловать 欢迎 🐾")
        XCTAssertEqual(welcome?.detail, "You took your first steps.")
        XCTAssertEqual(welcome?.progress, 0.5)
        XCTAssertEqual(welcome?.steps.map(\.done), [true, false])
        XCTAssertNil(welcome?.awardId)
        XCTAssertEqual(home?.newStamps.first?.isForEntity, true)
        XCTAssertEqual(home?.newStamps.first?.id, "entity:pet-1:first-portrait")
        XCTAssertEqual(home?.newStamps.first?.earnedAt, DateFormatting.parseISO8601("2026-12-19T20:00:00Z"))
        XCTAssertEqual(home?.picks?.picks.map(\.slot), ["discover", "learn"])
        XCTAssertEqual(home?.picks?.allDone, false)
        XCTAssertEqual(home?.savedCount, 4)
    }

    func testAnAppWithNothingSwitchedOnDecodes() async {
        let engagement = await service(signedIn: true)
        MockURLProtocol.requestHandler = { request in
            XCTAssertNil(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems)
            return TestFixtures.envelopedResponse(json: """
            {"switches": {"awards": false, "streaks": false, "picks": false, "quizzes": false, "collections": false,
                          "sharing": false, "reminders": false},
             "streak": null, "stamps": [], "new_stamps": [], "picks": null, "saved_count": 0}
            """)
        }
        let home = assertApiSuccess(await engagement.summary())
        XCTAssertEqual(home?.switches.anyOn, false)
        XCTAssertNil(home?.streak)
        XCTAssertNil(home?.picks)
        XCTAssertEqual(home?.stamps.count, 0)
    }

    func testWhatNeedsAnAccountIsNotSentWithoutOne() async {
        let engagement = await service(signedIn: false)
        MockURLProtocol.requestHandler = { request in
            XCTFail("nothing should be sent: \(request.url?.path ?? "")")
            return TestFixtures.envelopedResponse(json: "{}")
        }
        for error in [
            await engagement.summary().error,
            await engagement.stamps().error,
            await engagement.stamps(entityId: "pet-1").error,
            await engagement.streak().error,
            await engagement.quiz(id: "quiz-1").error,
            await engagement.answer(quizId: "quiz-1", position: 1, choice: 0).error,
            await engagement.collection().error,
            await engagement.save(kind: "place", refId: "a").error,
            await engagement.remove(kind: "place", refId: "a").error,
            await engagement.markSeen(awardIds: ["award-1"]).error,
        ] {
            XCTAssertEqual(error?.rawCode, EngagementService.notSignedInCode)
            XCTAssertEqual(error.map(EngagementError.init), .notSignedIn)
        }
    }

    // MARK: - Stamps

    func testAPetsShelfAndMarkingStampsSeen() async {
        let engagement = await service(signedIn: true)
        var paths: [String] = []
        MockURLProtocol.requestHandler = { request in
            paths.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            if request.url?.path == "/v1/engagement/stamps/seen" {
                XCTAssertEqual(self.bodyJSON(request)?["award_ids"] as? [String], ["award-first-portrait"])
                return TestFixtures.envelopedResponse(json: "{\"marked\": 1}")
            }
            return TestFixtures.envelopedResponse(json: """
            {"stamps": [\(Self.stampJSON(key: "first-portrait", kind: "entity", subject: "pet-1", title: "First portrait", earned: true, isNew: true, have: 1, need: 1)),
                        \(Self.stampJSON(key: "first-share", kind: "entity", subject: "pet-1", title: "First share", have: 0, need: 1))]}
            """)
        }
        let shelf = assertApiSuccess(await engagement.stamps(entityId: "pet-1"))
        XCTAssertEqual(shelf?.map(\.earned), [true, false])
        // Only earned stamps have an award to mark.
        let marked = assertApiSuccess(await engagement.markSeen(shelf ?? []))
        XCTAssertEqual(marked, 1)
        XCTAssertEqual(paths, ["GET /v1/engagement/entities/pet-1/stamps", "POST /v1/engagement/stamps/seen"])
        // Nothing to mark: nothing is sent.
        let none = assertApiSuccess(await engagement.markSeen(awardIds: []))
        XCTAssertEqual(none, 0)
        XCTAssertEqual(paths.count, 2)
    }

    func testAPetThatIsNotThePersonsAndAPartThatIsOff() async {
        let engagement = await service(signedIn: true)
        MockURLProtocol.requestHandler = { request in
            if request.url?.path.hasPrefix("/v1/engagement/entities/") == true {
                return self.refusal(503, "ENTITY_ACCESS_NOT_READY", "This could not be checked just now. Try again.")
            }
            return self.refusal(404, "FEATURE_OFF", "Stamps are not available here.")
        }
        let pet = await engagement.stamps(entityId: "pet-9")
        XCTAssertEqual(pet.error.map(EngagementError.init), .tryAgain("This could not be checked just now. Try again."))
        let mine = await engagement.stamps()
        XCTAssertEqual(mine.error.map(EngagementError.init), .featureOff)
    }

    // MARK: - Streak and picks

    func testTheStreakAloneAndNoStreak() async {
        let engagement = await service(signedIn: true)
        var body = "{\"streak\": \(Self.streakJSON)}"
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/v1/engagement/me/streak")
            return TestFixtures.envelopedResponse(json: body)
        }
        let streak = assertApiSuccess(await engagement.streak())
        XCTAssertEqual(streak??.longest, 5)
        XCTAssertEqual(streak??.protectedLeft, 1)
        body = "{\"streak\": null}"
        let none = assertApiSuccess(await engagement.streak())
        XCTAssertNotNil(none)
        XCTAssertNil(none ?? nil)
    }

    func testWhatIsOnIsReadWithoutAnAccountEvenWhenSomeoneIsSignedIn() async {
        for signedIn in [false, true] {
            let engagement = await service(signedIn: signedIn)
            MockURLProtocol.requestHandler = { request in
                XCTAssertEqual(request.url?.path, "/v1/engagement/switches")
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return TestFixtures.envelopedResponse(json: "{\"switches\": \(Self.switchesJSON)}")
            }
            let on = assertApiSuccess(await engagement.switches())
            XCTAssertEqual(on?.collections, true)
            XCTAssertEqual(on?.sharing, false)
            XCTAssertEqual(on?.anyOn, true)
        }
    }

    func testManyNewStampsAreMarkedFiftyAtATime() async {
        let engagement = await service(signedIn: true)
        var sizes: [Int] = []
        MockURLProtocol.requestHandler = { request in
            let count = (self.bodyJSON(request)?["award_ids"] as? [String])?.count ?? -1
            sizes.append(count)
            return TestFixtures.envelopedResponse(json: "{\"marked\": \(count)}")
        }
        let marked = assertApiSuccess(await engagement.markSeen(awardIds: (1...120).map { "award-\($0)" }))
        XCTAssertEqual(marked, 120)
        XCTAssertEqual(sizes, [50, 50, 20])
    }

    func testWhatIsNoLongerThereIsNamed() async {
        let engagement = await service(signedIn: true)
        MockURLProtocol.requestHandler = { _ in self.refusal(404, "NOT_FOUND", "No such quiz.") }
        let gone = await engagement.quiz(id: "0195d0c2-0000-7000-8000-000000000001")
        XCTAssertEqual(gone.error.map(EngagementError.init), .notFound("No such quiz."))
    }

    func testADeletedAccountIsNamed() async {
        let engagement = await service(signedIn: true)
        MockURLProtocol.requestHandler = { _ in self.refusal(410, "ACCOUNT_DELETED", "This account was deleted.") }
        let refused = await engagement.save(kind: "place", refId: "heather-farm")
        XCTAssertEqual(refused.error.map(EngagementError.init), .accountDeleted)
    }

    func testDailyPickDoesNotForwardTheMemberSession() async {
        let engagement = await service(signedIn: true)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/v1/engagement/picks/daily")
            XCTAssertEqual(request.url?.query, "locale=en-US")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return TestFixtures.envelopedResponse(json: #"{"can_save":true,"day":"2026-12-30","listing_id":null,"picks_enabled":true}"#)
        }
        let result = assertApiSuccess(await engagement.dailyPick(locale: "en-US"))
        XCTAssertTrue(result?.picksEnabled == true)
        XCTAssertTrue(result?.canSave == true)
        XCTAssertNil(result?.listingID)
    }

    func testPicksAreReadWithoutAnAccountAndAgainWhenTheSessionHasEnded() async {
        let anonymous = await service(signedIn: false)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/v1/engagement/picks/current")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return TestFixtures.envelopedResponse(json: "{\"picks\": \(Self.picksJSON(done: 0))}")
        }
        let open = assertApiSuccess(await anonymous.picks())
        XCTAssertEqual(open??.doneCount, 0)
        XCTAssertEqual(open??.weekEnd, "2026-12-20")

        let signedIn = await service(signedIn: true)
        var asked: [String?] = []
        MockURLProtocol.requestHandler = { request in
            if request.url?.path.hasPrefix("/v1/auth/") == true {
                return self.refusal(401, "UNAUTHORIZED", "Session ended")
            }
            asked.append(request.value(forHTTPHeaderField: "Authorization"))
            if request.value(forHTTPHeaderField: "Authorization") != nil {
                return self.refusal(401, "UNAUTHORIZED", "Session ended")
            }
            return TestFixtures.envelopedResponse(json: "{\"picks\": null}")
        }
        let afterSession = assertApiSuccess(await signedIn.picks())
        XCTAssertNil(afterSession ?? nil)
        XCTAssertEqual(asked.last ?? "x", nil)
    }

    // MARK: - Quizzes

    func testAQuizHidesTheAnswerUntilItIsGiven() async {
        let engagement = await service(signedIn: true)
        MockURLProtocol.requestHandler = { request in
            if request.httpMethod == "GET" {
                XCTAssertEqual(request.url?.path, "/v1/engagement/quizzes/quiz-1")
                return TestFixtures.envelopedResponse(json: """
                {"id": "quiz-1", "slug": "trail", "title": "Правила 🐕 规则", "intro": "Two quick ones.", "question_count": 2,
                 "answered": 1, "correct_count": 0, "completed": false, "questions": [
                   {"position": 1, "prompt": "Leash?", "choices": ["Off", "Six feet"], "chosen": 1, "correct_index": 0, "explanation": "Voice control."},
                   {"position": 2, "prompt": "Bags?", "choices": ["Optional", "Required"], "chosen": null, "correct_index": null, "explanation": null}]}
                """)
            }
            XCTAssertEqual(request.url?.path, "/v1/engagement/quizzes/quiz-1/answers")
            let body = self.bodyJSON(request)
            XCTAssertEqual(body?["position"] as? Int, 2)
            XCTAssertEqual(body?["choice"] as? Int, 1)
            return TestFixtures.envelopedResponse(json: """
            {"position": 2, "chosen": 1, "correct": true, "correct_index": 1, "explanation": "Always.", "answered": 2,
             "correct_count": 1, "question_count": 2, "completed": true,
             "new_stamps": [\(Self.stampJSON(earned: true, isNew: true, have: 2, need: 2))]}
            """)
        }
        let quiz = assertApiSuccess(await engagement.quiz(id: "quiz-1"))
        XCTAssertEqual(quiz?.title, "Правила 🐕 规则")
        XCTAssertEqual(quiz?.questions.first?.correctIndex, 0)
        XCTAssertEqual(quiz?.next?.position, 2)
        XCTAssertNil(quiz?.next?.correctIndex)
        let answer = assertApiSuccess(await engagement.answer(quizId: "quiz-1", position: 2, choice: 1))
        XCTAssertEqual(answer?.correct, true)
        XCTAssertEqual(answer?.completed, true)
        XCTAssertEqual(answer?.newStamps.first?.key, "welcome")
        XCTAssertEqual(answer?.newStamps.first?.awardId, "award-welcome")
    }

    func testAnAnswerOutOfOrderIsNamed() async {
        let engagement = await service(signedIn: true)
        MockURLProtocol.requestHandler = { _ in
            self.refusal(409, "ANSWER_IN_ORDER", "Answer the questions in order.")
        }
        let answer = await engagement.answer(quizId: "quiz-1", position: 3, choice: 0)
        XCTAssertEqual(answer.error.map(EngagementError.init), .answerInOrder)
    }

    // MARK: - Collection

    func testSavingAndRemovingAndTheList() async {
        let engagement = await service(signedIn: true)
        var calls: [String] = []
        MockURLProtocol.requestHandler = { request in
            calls.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            switch request.httpMethod {
            case "PUT":
                return TestFixtures.envelopedResponse(json: """
                {"kind": "place", "ref_id": "heather-farm", "saved": true,
                 "new_stamps": [\(Self.stampJSON(key: "collector", title: "Collector", earned: true, isNew: true, have: 10, need: 10))]}
                """)
            case "DELETE":
                return TestFixtures.envelopedResponse(json: """
                {"kind": "place", "ref_id": "heather-farm", "saved": false, "new_stamps": []}
                """)
            default:
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(query.first { $0.name == "kind" }?.value, "place")
                return TestFixtures.envelopedResponse(json: """
                {"items": [{"kind": "place", "ref_id": "heather-farm", "saved_at": "2026-12-19T20:00:00Z"}],
                 "counts": {"place": 1, "rescue": 2}}
                """)
            }
        }
        let saved = assertApiSuccess(await engagement.save(kind: "place", refId: "heather-farm"))
        XCTAssertEqual(saved?.saved, true)
        XCTAssertEqual(saved?.newStamps.first?.key, "collector")
        let list = assertApiSuccess(await engagement.collection(kind: "place"))
        XCTAssertEqual(list?.contains(kind: "place", refId: "heather-farm"), true)
        XCTAssertEqual(list?.counts["rescue"], 2)
        XCTAssertEqual(list?.items.first?.id, "place:heather-farm")
        let removed = assertApiSuccess(await engagement.remove(kind: "place", refId: "heather-farm"))
        XCTAssertEqual(removed?.saved, false)
        XCTAssertEqual(calls, [
            "PUT /v1/engagement/me/collection/place/heather-farm",
            "GET /v1/engagement/me/collection",
            "DELETE /v1/engagement/me/collection/place/heather-farm",
        ])
    }

    func testAReferenceTravelsAsOnePartOfThePathInAnyScript() async {
        let engagement = await service(signedIn: true)
        var sent: [String] = []
        MockURLProtocol.requestHandler = { request in
            // The address as sent, before any decoding.
            sent.append(request.url?.absoluteString.components(separatedBy: "/collection/").last ?? "")
            return TestFixtures.envelopedResponse(json: "{\"kind\": \"place\", \"ref_id\": \"x\", \"saved\": true, \"new_stamps\": []}")
        }
        _ = assertApiSuccess(await engagement.save(kind: "place", refId: "парк-ларки"))
        _ = assertApiSuccess(await engagement.save(kind: "place", refId: "公园🐾"))
        _ = assertApiSuccess(await engagement.save(kind: "place", refId: "a:b+c"))
        // Encoded once: the service decodes once and stores the reference as it was given.
        XCTAssertEqual(sent.count, 3)
        XCTAssertEqual(sent[0], "place/%D0%BF%D0%B0%D1%80%D0%BA-%D0%BB%D0%B0%D1%80%D0%BA%D0%B8")
        XCTAssertEqual(sent[0].removingPercentEncoding, "place/парк-ларки")
        XCTAssertEqual(sent[1].removingPercentEncoding, "place/公园🐾")
        XCTAssertEqual(sent[2].removingPercentEncoding, "place/a:b+c")
        for part in sent {
            XCTAssertEqual(part.components(separatedBy: "/").count, 2)
            XCTAssertFalse(part.contains("%25"), "encoded twice: \(part)")
        }
        // What cannot be one part of a path is refused here, and nothing is sent.
        // Sixty-five flags are 130 characters as the service counts them.
        let flags = String(repeating: "🇧🇬", count: 65)
        for bad in ["", "two words", "a/b", "a?b", "a#b", "50%", "..", String(repeating: "я", count: 129), flags] {
            let refused = await engagement.save(kind: "place", refId: bad)
            XCTAssertEqual(refused.error?.rawCode, "INVALID_FORMAT", bad)
        }
        let badKind = await engagement.save(kind: "Place", refId: "a")
        XCTAssertEqual(badKind.error?.rawCode, "INVALID_FORMAT")
        let dots = await engagement.save(kind: "..", refId: "a")
        XCTAssertEqual(dots.error?.rawCode, "INVALID_FORMAT")
        XCTAssertEqual(sent.count, 3)
        XCTAssertTrue(EngagementService.isReference(String(repeating: "я", count: 128)))
        XCTAssertTrue(EngagementService.isReference(String(repeating: "🐾", count: 128)))
    }

    func testAFullCollectionIsNamed() async {
        let engagement = await service(signedIn: true)
        MockURLProtocol.requestHandler = { _ in
            self.refusal(409, "COLLECTION_FULL", "Your collection is full. Remove something to save more.")
        }
        let saved = await engagement.save(kind: "place", refId: "a")
        XCTAssertEqual(saved.error.map(EngagementError.init), .collectionFull("Your collection is full. Remove something to save more."))
    }
}
