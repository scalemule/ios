#if os(iOS)
import StoreKit
#endif
import XCTest
@testable import TapCactusKit

final class Wire: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answer: (URLRequest, [String: Any]) -> (Int, String) = { _, _ in (500, "") }
    nonisolated(unsafe) static var sent: [(String, [String: Any])] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var data = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let read = stream.read(&buffer, maxLength: buffer.count), read > 0 { data.append(contentsOf: buffer.prefix(read)) }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        Self.sent.append((request.url!.path, body))
        let (status, text) = Self.answer(request, body)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class TapCactusTests: XCTestCase {
    private let app = "01A2B500-0000-7000-8000-000000000001"
    private let delivery = "01a2b500-0000-7000-8000-0000000000aa"

    private func kit(_ id: String? = nil, testing: String? = nil, seen: SeenToday = SeenToday(file: nil)) -> TapCactus {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        Wire.sent = []
        return TapCactus(app: id ?? app, testing: testing, base: URL(string: "https://ads.example.test")!, session: URLSession(configuration: config), retries: [0, 0.01, 0.01], seen: seen)
    }

    private func item(link: String = "https://ads.example.test/api/v1/app/go/x?app=1", headline: String = "Зима 🌵", picture: String = "https://cdn.example.test/a.jpg") -> String {
        """
        {"id":"\(delivery)","label":"Advertisement","advertiser":"Bay Area Paw","headline":"\(headline)","text":null,"button":"See pets","about":"Made by the owner of this app.","link":"\(link)",
         "picture":{"url":"\(picture)","width":1200,"height":630,"description":"A dog"},"later":{"field":1}}
        """
    }

    #if os(iOS)
    @MainActor func testWithdrawalKeepsLocalVisibilityButStopsReportingAndNavigation() async throws {
        @MainActor final class Grant { var current = true }
        let grant = Grant()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        Wire.sent = []
        let client = TapCactus(app: app, testing: nil, base: URL(string: "https://ads.example.test")!,
                               session: URLSession(configuration: config), seen: SeenToday(file: nil),
                               permitted: { grant.current })
        let raw = item(picture: "http://invalid.example/banner.jpg")
        Wire.answer = { _, _ in (200, #"{"ads":{"feed_card":\#(raw)}}"#) }
        let card = await TapCactusPresentation.prepare(.compact, ads: client, space: "feed_card", screen: "today")
        let display = try XCTUnwrap(card)
        let session = TapCactusSession()
        display.localDisplay = .init(session)
        grant.current = false
        for _ in 0..<2 {
            display.report(.shown)
            display.report(.viewed)
            display.visit(place: Place()) { _ in XCTFail("Navigation after withdrawal") }
        }
        XCTAssertEqual(session.counts.shown, 1)
        XCTAssertEqual(session.counts.viewable, 1)
        XCTAssertEqual(session.counts.tapped, 1)
        XCTAssertEqual(Wire.sent.map(\.0), ["/api/v1/app/ads"])
    }
    #endif

    func testCountingDoesNotTransmitHistoryOrTopicsAndRequiresMatchingServerPolicy() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        Wire.sent = []
        let seen = SeenToday(file: nil)
        seen.shown(.init(ad: UUID().uuidString, aDay: 1))
        let client = TapCactus(app: app, testing: nil, base: URL(string: "https://ads.example.test")!,
            session: URLSession(configuration: config), seen: seen, accounting: true, topics: [.pets],
            onRevenue: { _ in XCTFail("Basic counts must not request a revenue estimate") })
        let link = "https://ads.example.test/api/v1/app/go/" + delivery + "?app=" + app.lowercased()
        let raw = item(link: link)
        let capped = raw.replacingOccurrences(of: #""later":"#, with: #""app_accounting":true,"limit":{"ad":"\#(UUID())","a_day":1},"later":"#)
        for bad in [raw, capped.replacingOccurrences(of: link, with: link + "&extra=x")] {
            Wire.answer = { _, _ in (200, #"{"ads":{"playable":\#(bad)}}"#) }
            let invalid = await client.ads(for: ["playable"], screen: "result")
            XCTAssertTrue(invalid.isEmpty)
        }
        Wire.answer = { _, _ in (200, #"{"ads":{"playable":\#(capped)}}"#) }
        let items = await client.ads(for: ["playable"], screen: "result")
        let ad = try XCTUnwrap(items["playable"])
        let showing = UUID()
        for event: TapCactus.Event in [.shown, .viewed, .playableStart, .playableComplete, .videoStart] {
            await client.report(event, of: ad, showing: showing)
        }
        XCTAssertEqual(Set(Wire.sent[0].1.keys), ["app", "spaces", "screen", "system", "app_accounting"])
        XCTAssertEqual(Wire.sent.compactMap { $0.1["event"] as? String }, ["shown","viewed","playable_start","playable_complete"])
        XCTAssertEqual(Set(Wire.sent.compactMap { $0.1["showing"] as? String }), [showing.uuidString.lowercased()])
        XCTAssertFalse(Wire.sent.contains { $0.1["estimate"] != nil })
        let again = await client.ads(for: ["playable"], screen: "result")
        XCTAssertTrue(again.isEmpty)
    }

    func testBasicFeedRefreshUsesExtendedServerLimitWithoutResettingCounts() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        Wire.sent = []
        let client = TapCactus(app: app, testing: nil, base: URL(string: "https://ads.example.test")!,
            session: URLSession(configuration: config), seen: SeenToday(file: nil), contextual: nil,
            accounting: true, topics: [.pets])
        let link = "https://ads.example.test/api/v1/app/go/" + delivery + "?app=" + app.lowercased()
        let flight = UUID()
        for daily in [10, 20] {
            let card = item(link: link).replacingOccurrences(of: #""later":"#,
                with: #""app_accounting":true,"limit":{"ad":"\#(flight)","a_day":\#(daily)},"later":"#)
            Wire.answer = { _, _ in (200, #"{"ads":{"feed_card":\#(card)}}"#) }
            let result = await client.ads(for: ["feed_card"], screen: "today")
            let ad = try XCTUnwrap(result["feed_card"])
            let request = try XCTUnwrap(Wire.sent.last).1
            XCTAssertEqual(Set(request.keys), ["app", "spaces", "screen", "system", "app_accounting", "house_feed_v2"])
            XCTAssertEqual(request["app_accounting"] as? Bool, true)
            XCTAssertEqual(request["house_feed_v2"] as? Bool, true)
            for _ in 0..<10 {
                XCTAssertFalse(client.isEnough(of: ad))
                await client.report(.shown, of: ad, showing: UUID())
            }
            XCTAssertTrue(client.isEnough(of: ad))
            let exhausted = await client.ads(for: ["feed_card"], screen: "today")
            XCTAssertTrue(exhausted.isEmpty)
        }
    }

    func testServerPoolOnlyOpensTheApprovedStoreForTheSelectedFlight() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        Wire.sent = []
        let a = UUID(), b = UUID()
        let routes: [TapCactus.ContextualHouse.Route] = [
            .init(flight: a, advertiser: "First", storeID: 456),
            .init(flight: b, advertiser: "Bay Area Paw", storeID: 123)
        ]
        XCTAssertNil(TapCactus.ContextualHouse(space: "feed_card", routes: []))
        XCTAssertNil(TapCactus.ContextualHouse(space: "feed_card", routes: routes + routes))
        let pool = try XCTUnwrap(TapCactus.ContextualHouse(space: "feed_card", routes: routes))
        let seen = SeenToday(file: nil)
        let client = TapCactus(app: app, testing: nil, base: URL(string: "https://ads.example.test")!,
                               session: URLSession(configuration: config), seen: seen, contextual: pool,
                               accounting: true, topics: [.pets], observer: { _ in XCTFail("Unexpected telemetry") })
        let limited = item().replacingOccurrences(of: #""later":"#, with: #""limit":{"ad":"\#(b)","a_day":1},"later":"#)
        let text = #"{"ads":{"feed_card":\#(limited)}}"#
        let mismatch = text.replacingOccurrences(of: b.uuidString, with: a.uuidString)
        Wire.answer = { _, _ in (200, mismatch) }
        let unexpected = await client.ads(for: ["feed_card"], screen: "today")
        XCTAssertTrue(unexpected.isEmpty)
        Wire.answer = { _, _ in (200, text) }
        let result = await client.ads(for: ["feed_card"], screen: "today")
        let ad = try XCTUnwrap(result["feed_card"])
        let showing = UUID()
        XCTAssertFalse(client.accounting)
        XCTAssertEqual(client.address(of: ad, showing: showing).absoluteString, "https://apps.apple.com/app/id123")
        await client.report(.shown, of: ad, showing: showing)
        await client.report(.viewed, of: ad, showing: showing)
        await client.tapped(ad.link)
        XCTAssertTrue(client.isEnough(of: ad))
        XCTAssertEqual(seen.enough(), ["feed:123"])
        XCTAssertEqual(Wire.sent.map(\.0), ["/api/v1/app/ads", "/api/v1/app/ads"])
        XCTAssertEqual(Set(try XCTUnwrap(Wire.sent.last).1.keys), ["app","spaces","screen","system","house_feed_v2"])

        // A fresh plan may increase the local limit. Never discard the first render.
        let raised = text.replacingOccurrences(of: #""a_day":1"#, with: #""a_day":2"#)
        Wire.answer = { _, _ in (200, raised) }
        let refreshed = await client.ads(for: ["feed_card"], screen: "today")
        let second = try XCTUnwrap(refreshed["feed_card"])
        XCTAssertFalse(client.isEnough(of: second))
        XCTAssertTrue(ad.continues(second))
        XCTAssertTrue(second.continues(second))
        await client.report(.shown, of: second, showing: UUID())
        XCTAssertTrue(client.isEnough(of: second))
        XCTAssertTrue(client.isEnough(of: ad))
        XCTAssertEqual(Set(try XCTUnwrap(Wire.sent.last).1.keys), ["app","spaces","screen","system","house_feed_v2"])
        XCTAssertEqual(Wire.sent.last?.1["house_feed_v2"] as? Bool, true)
        let oldCap = text.replacingOccurrences(of: #""a_day":1"#, with: #""a_day":10"#)
        Wire.answer = { _, _ in (200, oldCap) }
        let legacy = await client.ads(for: ["feed_card"], screen: "today")
        let ten = try XCTUnwrap(legacy["feed_card"])
        for _ in 2..<10 {
            XCTAssertFalse(client.isEnough(of: ten))
            await client.report(.shown, of: ten, showing: UUID())
        }
        XCTAssertTrue(client.isEnough(of: ten))
        let extended = text.replacingOccurrences(of: #""a_day":1"#, with: #""a_day":20"#)
        Wire.answer = { _, _ in (200, extended) }
        let more = await client.ads(for: ["feed_card"], screen: "today")
        let twenty = try XCTUnwrap(more["feed_card"])
        for _ in 10..<20 {
            XCTAssertFalse(client.isEnough(of: twenty))
            await client.report(.shown, of: twenty, showing: UUID())
        }
        XCTAssertTrue(client.isEnough(of: twenty))
        XCTAssertTrue(client.isEnough(of: second))
        for value in [0, 256] {
            let invalid = text.replacingOccurrences(of: #""a_day":1"#, with: #""a_day":\#(value)"#)
            Wire.answer = { _, _ in (200, invalid) }
            let result = await client.ads(for: ["feed_card"], screen: "today")
            XCTAssertTrue(result.isEmpty)
        }
    }

    func testContextualHouseDeliveryIsLocalOnlyAfterSelection() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        Wire.sent = []
        let house = TapCactus.ContextualHouse(space: "interstitial", flight: UUID(), advertiser: "Bay Area Paw", storeID: 123)
        let seen = SeenToday(file: nil)
        seen.shown(.init(ad: UUID().uuidString, aDay: 1))
        let client = TapCactus(app: app, testing: nil, base: URL(string: "https://ads.example.test")!,
                               session: URLSession(configuration: config), seen: seen, contextual: house,
                               topics: [.pets], observer: { _ in XCTFail("Unexpected telemetry") })
        let limited = item().replacingOccurrences(of: #""later":"#, with: #""limit":{"ad":"\#(house.flight)","a_day":1},"later":"#)
        let text = #"{"ads":{"interstitial":\#(limited)}}"#
        Wire.answer = { _, _ in (200, text) }
        let result = await client.ads(for: [house.space], screen: "result")
        let ad = try XCTUnwrap(result[house.space])
        XCTAssertFalse(client.isEnough(of: ad))
        let showing = UUID()
        for event: TapCactus.Event in [.shown, .viewed, .videoStart, .video25, .video50, .video75, .videoComplete, .videoError] {
            await client.report(event, of: ad, showing: showing)
        }
        XCTAssertEqual(client.address(of: ad, showing: showing).absoluteString, "https://apps.apple.com/app/id123")
        await client.tapped(ad.link)
        XCTAssertTrue(client.isEnough(of: ad))
        let capped = await client.ads(for: [house.space], screen: "result")
        XCTAssertTrue(capped.isEmpty)
        XCTAssertEqual(Wire.sent.map(\.0), ["/api/v1/app/ads"])
        XCTAssertEqual(Set(try XCTUnwrap(Wire.sent.first).1.keys), ["app", "spaces", "screen", "system"])
    }

    func testContextualHouseDeliveryRejectsDifferentOrUncappedFlights() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        Wire.sent = []
        let house = TapCactus.ContextualHouse(space: "playable", flight: UUID(), advertiser: "Bay Area Paw", storeID: 123)
        let client = TapCactus(app: app, testing: nil, base: URL(string: "https://ads.example.test")!,
                               session: URLSession(configuration: config), seen: SeenToday(file: nil), contextual: house)
        let wrong = await client.ads(for: ["feed_card"], screen: "result")
        XCTAssertTrue(wrong.isEmpty)
        XCTAssertTrue(Wire.sent.isEmpty)
        let limited = item().replacingOccurrences(of: #""later":"#, with: #""limit":{"ad":"\#(house.flight)","a_day":1},"later":"#)
        for bad in [item(), limited.replacingOccurrences(of: house.flight.uuidString, with: UUID().uuidString),
                    limited.replacingOccurrences(of: "Bay Area Paw", with: "Someone else"),
                    limited.replacingOccurrences(of: #""a_day":1"#, with: #""a_day":3"#)] {
            Wire.answer = { _, _ in (200, #"{"ads":{"playable":\#(bad)}}"#) }
            let result = await client.ads(for: [house.space], screen: "result")
            XCTAssertTrue(result.isEmpty)
        }
    }

    func testAsksOnceForAScreenAndSaysNothingAboutThePhone() async {
        let ads = kit()
        let text = "{\"ads\":{\"feed_card\":\(item(link: "https://ads.example.test/api/v1/app/go/x?app=1", headline: "Зима 🌵", picture: "https://cdn.example.test/a.jpg"))}}"
        Wire.answer = { _, _ in (200, text) }
        let found = await ads.ads(for: ["feed_card", "detail", "feed_card"], screen: "feed")
        XCTAssertEqual(found.keys.sorted(), ["feed_card"])
        XCTAssertEqual(found["feed_card"]?.headline, "Зима 🌵")
        XCTAssertEqual(found["feed_card"]?.text, "")
        XCTAssertEqual(found["feed_card"]?.about, "Made by the owner of this app.")
        XCTAssertEqual(found["feed_card"]?.isTest, false)
        XCTAssertEqual(found["feed_card"]?.context.screen, "feed")
        XCTAssertEqual(found["feed_card"]?.context.spaces, ["detail", "feed_card"])
        XCTAssertEqual(found["feed_card"]?.context.excludedAds, 0)
        XCTAssertEqual(found["feed_card"]?.context.system, Wire.sent.first?.1["system"] as? String)
        XCTAssertEqual(Wire.sent.map(\.0), ["/api/v1/app/ads"])
        XCTAssertEqual(Set(Wire.sent[0].1.keys), ["app", "spaces", "screen", "system"])
        XCTAssertEqual(Wire.sent[0].1["spaces"] as? [String], ["detail", "feed_card"])
        XCTAssertEqual(Wire.sent[0].1["app"] as? String, app.lowercased())
        XCTAssertTrue(["iphone", "ipad", "other"].contains(Wire.sent[0].1["system"] as? String))
    }

    func testSelectionDetailsStayWithTheOriginalCard() async throws {
        let ads = kit()
        let response = "{\"ads\":{\"feed_card\":\(item())}}"
        Wire.answer = { _, _ in (200, response) }
        let first = await ads.ads(for: ["feed_card"], screen: "results")
        let second = await ads.ads(for: ["feed_card"], screen: "home")
        XCTAssertEqual(first["feed_card"]?.context.screen, "results")
        XCTAssertEqual(second["feed_card"]?.context.screen, "home")
        XCTAssertEqual(Wire.sent.map(\.0), ["/api/v1/app/ads", "/api/v1/app/ads"])
    }

    func testAnAdForAnotherAppCarriesWhatApplesSheetTakes() async throws {
        let ads = kit()
        let nonce = "01a2b500-0000-4000-8000-0000000000cc"
        let store = "\"store\":{\"version\":\"4.0\",\"network\":\"tapcactus1.skadnetwork\",\"source\":1042,\"item\":6839501145,\"from\":525463029,\"nonce\":\"\(nonce)\",\"at\":1766760000000,\"signature\":\"MEUC\"},\"later\":"
        let text = "{\"ads\":{\"feed_card\":\(item().replacingOccurrences(of: "\"later\":", with: store)),\"detail\":\(item())}}"
        Wire.answer = { _, _ in (200, text) }
        let found = await ads.ads(for: ["feed_card", "detail"], screen: "feed")
        XCTAssertNil(found["detail"]?.store)
        let sent = try XCTUnwrap(found["feed_card"]?.store)
        XCTAssertEqual([sent.item, sent.from, Int64(sent.source), sent.at], [6839501145, 525463029, 1042, 1766760000000])
        #if os(iOS)
        guard #available(iOS 16.1, *) else { return }
        let parameters = sent.parameters
        XCTAssertEqual(parameters.count, 8)
        XCTAssertEqual(parameters[SKStoreProductParameterITunesItemIdentifier] as? NSNumber, 6839501145)
        XCTAssertEqual(parameters[SKStoreProductParameterAdNetworkSourceIdentifier] as? NSNumber, 1042)
        XCTAssertEqual((parameters[SKStoreProductParameterAdNetworkNonce] as? NSUUID)?.uuidString.lowercased(), nonce)
        XCTAssertEqual(parameters[SKStoreProductParameterAdNetworkAttributionSignature] as? String, "MEUC")
        #endif
    }

    func testATapThatOpensTheSheetIsSaidAsABrowserWouldAndSaidAgainWhenItDidNotArrive() async throws {
        let ads = kit()
        let address = try XCTUnwrap(URL(string: "https://ads.example.test/api/v1/app/go/x?app=1&v=2"))
        nonisolated(unsafe) var heads: [[String: String]] = []
        Wire.answer = { request, _ in
            heads.append(request.allHTTPHeaderFields ?? [:])
            return (heads.count == 1 ? 503 : 200, "")
        }
        await ads.tapped(address)
        XCTAssertEqual(Wire.sent.map(\.0), ["/api/v1/app/go/x", "/api/v1/app/go/x"])
        XCTAssertEqual(["Mode", "Dest", "Site", "User"].map { heads[1]["Sec-Fetch-" + $0] }, ["navigate", "document", "none", "?1"])
    }

    func testAnAdWithALimitIsLeftOutOnceThePersonHasSeenItEnoughToday() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tapcactus-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        var day = "2026-12-26"
        let seen = SeenToday(file: file) { day }
        let ads = kit(seen: seen)
        let name = "01a2b500-0000-7000-8000-0000000000ff"
        let limited = item().replacingOccurrences(of: "\"later\":", with: "\"limit\":{\"ad\":\"\(name.uppercased())\",\"a_day\":2},\"later\":")
        Wire.answer = { request, _ in request.url!.path.hasSuffix("ads") ? (200, "{\"ads\":{\"feed_card\":\(limited)}}") : (204, "") }
        for turn in 1...2 {
            let found = await ads.ads(for: ["feed_card"], screen: "feed")
            let ad = try XCTUnwrap(found["feed_card"])
            XCTAssertNil(Wire.sent.last?.1["seen_enough"], "before showing \(turn)")
            XCTAssertFalse(ads.isEnough(of: ad))
            let showing = UUID()
            await ads.report(.shown, of: ad, showing: showing)
            await ads.report(.viewed, of: ad, showing: showing)
            // An ad another screen got earlier is not drawn any more either.
            XCTAssertEqual(ads.isEnough(of: ad), turn == 2)
        }
        let afterLimit = await ads.ads(for: ["feed_card"], screen: "feed")
        XCTAssertEqual(afterLimit["feed_card"]?.context.excludedAds, 1)
        XCTAssertEqual(Wire.sent.last?.1["seen_enough"] as? [String], [name])
        // Another `TapCactus` of the same app, or the app opened again, knows it too. The next day it starts over.
        XCTAssertEqual(SeenToday(file: file) { day }.enough(), [name])
        day = "2026-12-27"
        XCTAssertEqual(seen.enough(), [])
        // An ad with no limit is not counted at all.
        Wire.answer = { [self] _, _ in (200, "{\"ads\":{\"feed_card\":\(item())}}") }
        let others = await ads.ads(for: ["feed_card"], screen: "feed")
        XCTAssertNil(try XCTUnwrap(others["feed_card"]).limit)
    }

    func testAVideoComesWithItsSizeOrNotAtAll() async throws {
        let ads = kit()
        for (video, there) in [("{\"url\":\"https://api.example.test/v1/videos/1/playlist.m3u8\",\"seconds\":12.5,\"width\":1080,\"height\":1920}", true),
                               ("{\"url\":\"http://api.example.test/a.m3u8\",\"seconds\":12,\"width\":1080,\"height\":1920}", false),
                               ("{\"url\":\"https://api.example.test/a.m3u8\",\"seconds\":0,\"width\":1080,\"height\":1920}", false), ("null", false)] {
            let text = "{\"ads\":{\"feed_card\":\(item().replacingOccurrences(of: "\"later\":", with: "\"video\":\(video),\"later\":"))}}"
            Wire.answer = { _, _ in (200, text) }
            let found = await ads.ads(for: ["feed_card"], screen: "feed")
            let ad = try XCTUnwrap(found["feed_card"], "the ad itself is shown either way")
            XCTAssertEqual(ad.video?.height, there ? 1920 : nil, video)
            XCTAssertNotNil(ad.picture)
        }
    }

    func testNothingIsShownWhenSomethingIsWrong() async {
        let ads = kit()
        for (status, text) in [(500, "{}"), (200, "not json"), (200, "{\"ads\":{}}"),
                               (200, "{\"ads\":{\"feed_card\":\(item(link: "https://elsewhere.test/x"))}}"),
                               (200, "{\"ads\":{\"feed_card\":\(item(link: "javascript:alert(1)"))}}"),
                               (200, "{\"ads\":{\"feed_card\":\(item(headline: ""))}}"),
                               (200, "{\"ads\":{\"other\":\(item())}}")] {
            Wire.answer = { _, _ in (status, text) }
            let found = await ads.ads(for: ["feed_card"], screen: "feed")
            XCTAssertTrue(found.isEmpty, text)
        }
        let wrong = kit("not an id")
        let none = await wrong.ads(for: ["feed_card"], screen: "feed")
        XCTAssertTrue(none.isEmpty)
        XCTAssertTrue(Wire.sent.isEmpty)
    }

    func testAPictureThatIsNotSecureIsLeftOutAndTheAdStays() async {
        let ads = kit()
        let text = "{\"ads\":{\"feed_card\":\(item(link: "https://ads.example.test/go", headline: "Hello", picture: "http://cdn.example.test/a.jpg"))}}"
        Wire.answer = { _, _ in (200, text) }
        let found = await ads.ads(for: ["feed_card"], screen: "feed")
        XCTAssertNotNil(found["feed_card"])
        XCTAssertNil(found["feed_card"]?.picture)
    }

    func testAShowingIsReportedAndNamedInTheLinkOnce() async throws {
        let ads = kit()
        let text = "{\"ads\":{\"feed_card\":\(item(link: "https://ads.example.test/api/v1/app/go/x?app=1&v=old", headline: "Hello", picture: "https://cdn.example.test/a.jpg"))}}"
        Wire.answer = { _, _ in (200, text) }
        let found = await ads.ads(for: ["feed_card"], screen: "feed")
        let ad = try XCTUnwrap(found["feed_card"])
        let showing = UUID()
        await ads.report(.viewed, of: ad, showing: showing)
        XCTAssertEqual(Wire.sent.last?.0, "/api/v1/app/seen")
        XCTAssertEqual(Wire.sent.last?.1 as? [String: String], ["app": app.lowercased(), "ad": delivery, "space": "feed_card", "event": "viewed", "showing": showing.uuidString.lowercased()])
        XCTAssertEqual(ads.address(of: ad, showing: showing).absoluteString, "https://ads.example.test/api/v1/app/go/x?app=1&v=" + showing.uuidString.lowercased())
    }

    func testAReportThatDidNotArriveIsSentAgainAndARefusedOneIsNot() async throws {
        let ads = kit()
        let text = "{\"ads\":{\"feed_card\":\(item())}}"
        Wire.answer = { _, _ in (200, text) }
        let found = await ads.ads(for: ["feed_card"], screen: "feed")
        let ad = try XCTUnwrap(found["feed_card"])
        for (answers, tries) in [([503, 429, 204], 3), ([503, 503, 503], 3), ([400, 204], 1), ([204], 1)] {
            Wire.sent = []
            Wire.answer = { _, _ in (answers[Wire.sent.count - 1], "") }
            await ads.report(.shown, of: ad, showing: UUID())
            XCTAssertEqual(Wire.sent.count, tries)
        }
        Wire.answer = { _, _ in (503, "") }
        let thanked = await ads.complain(about: ad, because: .misleading)
        XCTAssertFalse(thanked)
    }

    func testRetriedMilestoneKeepsTheShowingAndNeverBecomesAClick() async throws {
        let ads = kit()
        let text = "{\"ads\":{\"playable\":\(item())}}"
        Wire.answer = { _, _ in (200, text) }
        let found = await ads.ads(for: ["playable"], screen: "result")
        let ad = try XCTUnwrap(found["playable"])
        Wire.sent = []
        let showing = UUID()
        Wire.answer = { _, _ in (Wire.sent.count == 1 ? 503 : 204, "") }
        await ads.report(.playableStart, of: ad, showing: showing)
        XCTAssertEqual(Wire.sent.count, 2)
        for (path, fields) in Wire.sent {
            XCTAssertEqual(path, "/api/v1/app/seen")
            XCTAssertEqual(fields["event"] as? String, "playable_start")
            XCTAssertEqual(fields["showing"] as? String, showing.uuidString.lowercased())
        }
    }

    func testTestCodeRejectsLiveInventory() async {
        let ads = kit(testing: "code")
        let answer = "{\"ads\":{\"feed_card\":\(item())}}"
        Wire.answer = { _, _ in (200, answer) }
        let found = await ads.ads(for: ["feed_card"], screen: "feed")
        XCTAssertTrue(found.isEmpty)
    }

    func testATestAdIsAskedForWithTheCodeAndNeverReported() async throws {
        let ads = kit(testing: "code")
        let text = "{\"test\":true,\"ads\":{\"feed_card\":\(item(link: "https://ads.example.test/go", headline: "Hello", picture: "https://cdn.example.test/a.jpg"))}}"
        Wire.answer = { _, _ in (200, text) }
        let found = await ads.ads(for: ["feed_card"], screen: "feed")
        let ad = try XCTUnwrap(found["feed_card"])
        XCTAssertTrue(ad.isTest)
        XCTAssertEqual(Wire.sent.last?.1["test"] as? String, "code")
        await ads.report(.shown, of: ad, showing: UUID())
        let thanked = await ads.complain(about: ad, because: .broken)
        XCTAssertTrue(thanked)
        XCTAssertEqual(Wire.sent.count, 1)
    }

    func testSeenIsHalfForAWholeSecondWithoutABreak() {
        var clock = ViewClock()
        var at = 0.0
        func look(_ share: Double, _ times: Int) -> Bool {
            var seen = false
            for _ in 0..<times { at += 0.2; seen = clock.look(share: share, at: at) || seen }
            return seen
        }
        XCTAssertFalse(look(0.49, 20))
        XCTAssertFalse(look(0.5, 5))
        XCTAssertFalse(look(0.2, 1))
        XCTAssertFalse(look(1, 5), "it starts again after a break")
        at += 3
        XCTAssertFalse(look(1, 5), "time nobody watched does not count")
        XCTAssertTrue(look(1, 2))
        XCTAssertFalse(look(1, 20), "once")
    }

    func testTheShareIsWhatEveryEdgeLeaves() {
        let window = CGRect(x: 0, y: 0, width: 100, height: 200)
        let card = CGRect(x: 0, y: 150, width: 100, height: 100)
        XCTAssertEqual(visibleShare(of: card, through: [window]), 0.5, accuracy: 0.001)
        XCTAssertEqual(visibleShare(of: card, through: [window, CGRect(x: 0, y: 0, width: 50, height: 200)]), 0.25, accuracy: 0.001)
        XCTAssertEqual(visibleShare(of: card, through: [CGRect(x: 0, y: 0, width: 100, height: 100)]), 0)
        XCTAssertEqual(visibleShare(of: .zero, through: [window]), 0)
    }
}
