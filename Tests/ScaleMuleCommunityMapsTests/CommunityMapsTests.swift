import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMuleCommunityMaps

final class CommunityMapsTests: XCTestCase {
    private let area = "019b0000-0000-7000-8000-0000000000a1"
    private let placeId = "01a22000-0000-7000-8000-0000000000f1"
    private let contribution = "01a22000-0000-7000-8000-0000000000c1"

    private var seen: [(call: String, request: URLRequest)] = []
    /// Answers by "METHOD path" (path after the collection).
    private var answers: [String: (HTTPURLResponse, Data)] = [:]

    private func service() -> CommunityMapsService {
        let (app, _) = createTestClient()
        MockURLProtocol.requestHandler = { [unowned self] request in
            let path = (request.url?.path ?? "").replacingOccurrences(of: "/v1/knowledge/community-maps/collections/holiday-lights-2026", with: "")
            let call = "\(request.httpMethod ?? "") \(path)"
            self.seen.append((call, request))
            return self.answers[call] ?? TestFixtures.envelopedResponse(json: "null")
        }
        return CommunityMapsService(app: app, collection: "holiday-lights-2026")
    }

    private func ok(_ json: String) -> (HTTPURLResponse, Data) { TestFixtures.envelopedResponse(json: json) }

    private let policy = MapSharingPolicy(
        version: "community-contribution-2026-10-12", text: "I took this.", guidelines: "",
        publicStreetVersion: "community-public-street-2026-11-28", publicStreetText: "Show this street name."
    )

    private func placeJSON(_ id: String, title: String, label: String, street: String? = nil, point: String = "[-122.022,37.921]") -> String {
        let metadata = street.map { "{\"street_name\":\"\($0)\"}" } ?? "{}"
        return """
        {"id":"\(id)","slug":"candy-cane-lane","area_id":"\(area)","category":"decorated-street","revision":1,"featured":false,"verified":false,
         "content":{"title":"\(title)","description":"Lights on every house — Коледа 🎄","location_label":"\(label)","precision":"STREET","residential":true,
                    "geometry":{"type":"Point","coordinates":\(point)},"external_url":null,"hours":" ","sources":[],"related_story_urls":[],"metadata":\(metadata)},
         "media":[{"id":"01a22000-0000-7000-8000-0000000000e1","caption":"At dusk","attribution":"A neighbor","content_type":"image/png"}],
         "reactions":{"star":3}}
        """
    }

    // MARK: - Reading

    func testGuideDecodesTownsCategoriesAndPermissions() async {
        let maps = service()
        answers["GET "] = ok("""
        {"id":"01a12ec7-1587-76a0-876c-513b4a2882c3","slug":"holiday-lights-2026","revision":6,
         "config":{"title":"Holiday Lights","description":"Where to see the lights","kind":"guide","submissions_open":true,"ends_at":"2099-01-07T08:00:00Z",
                   "categories":[{"key":"decorated-street","label":"Decorated street"}],
                   "reactions":[{"key":"star","label":"Give a Star","icon":"⭐"}]},
         "areas":[{"id":"\(area)","slug":"us-ca-walnut-creek","name":"Walnut Creek","kind":"CITY","country_code":"US","geometry":null},
                  {"id":"019b0000-0000-7000-8000-0000000000a2","slug":"us-ca-alamo","name":"Alamo","kind":"COMMUNITY","geometry":{"type":"Point","coordinates":[-122.03,37.85]}}],
         "submission_policy":{"version":"community-contribution-2026-10-12","text":"I took this.","guidelines":"Be kind.",
                              "public_place":{"version":"community-public-street-2026-11-28","text":"Show this street name."}}}
        """)
        guard let guide = assertApiSuccess(await maps.load()) else { return }
        XCTAssertEqual(guide.title, "Holiday Lights")
        XCTAssertTrue(guide.sharingOpen)
        XCTAssertEqual(guide.areas.map(\.name), ["Walnut Creek", "Alamo"])
        XCTAssertNil(guide.areas[0].center)
        XCTAssertEqual(guide.areas[1].center?.latitude, 37.85)
        XCTAssertEqual(guide.categories.first?.label, "Decorated street")
        XCTAssertEqual(guide.reactions.first?.key, "star")
        XCTAssertEqual(guide.policy.publicStreetVersion, "community-public-street-2026-11-28")
    }

    func testAGuideThatReviewsFirstHasNoPublicStreetPermission() throws {
        let json = #"{"id":"a","slug":"s","config":{"title":"T","submissions_open":true,"ends_at":"2020-01-01T00:00:00Z"},"submission_policy":{"version":"v","text":"t"}}"#
        let guide = try JSONDecoder().decode(CommunityMap.self, from: Data(json.utf8))
        XCTAssertNil(guide.policy.publicStreetVersion)
        XCTAssertFalse(guide.sharingOpen, "the guide ended")
        XCTAssertTrue(guide.areas.isEmpty)
    }

    func testPlacesPageUntilTheServerHasNoMore() async {
        let maps = service()
        let second = "01a22000-0000-7000-8000-0000000000f2"
        answers["GET /features"] = ok("{\"items\":[\(placeJSON(placeId, title: "Candy Cane Lane", label: "Arbolado Drive, Walnut Creek"))],\"next_cursor\":\"\(placeId)\"}")
        var calls = 0
        MockURLProtocol.requestHandler = { [unowned self] request in
            calls += 1
            let query = request.url?.query ?? ""
            XCTAssertTrue(query.contains("area_id=\(self.area)"))
            if query.contains("after=\(self.placeId)") {
                return self.ok("{\"items\":[\(self.placeJSON(second, title: "Plaza tree", label: "Civic Park, Walnut Creek"))],\"next_cursor\":null}")
            }
            return self.answers["GET /features"]!
        }
        guard let places = assertApiSuccess(await maps.allPlaces(area: area)) else { return }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(places.map(\.title), ["Candy Cane Lane", "Plaza tree"])
        let place = places[0]
        XCTAssertEqual(place.streetName, "Arbolado Drive")
        XCTAssertEqual(place.coordinate, MapCoordinate(longitude: -122.022, latitude: 37.921))
        XCTAssertEqual(place.count(of: "star"), 3)
        XCTAssertNil(place.hours, "blank hours are no hours")
        XCTAssertEqual(place.media.first?.credit, "A neighbor")
        XCTAssertTrue(place.media[0].isImage)
        XCTAssertEqual(place.addedAt.map { Int($0.timeIntervalSince1970) }, 0x01a2_2000_0000 / 1000)
    }

    func testAnEditorsStreetNameWinsOverTheLabel() throws {
        let json = placeJSON(placeId, title: "Corner display", label: "Near the school, Walnut Creek", street: "Arbolado Dr.")
        let place = try JSONDecoder().decode(MapPlace.self, from: Data(json.utf8))
        XCTAssertEqual(place.streetName, "Arbolado Dr.")
    }

    // MARK: - Sharing

    func testSendingCarriesThePrivatePartsAndThePublicStreetSeparately() async {
        let maps = service()
        answers["POST /submissions"] = ok("{\"id\":\"\(contribution)\",\"received\":true,\"auto_publish\":true}")
        let draft = MapContributionDraft(
            areaId: area, category: "decorated-street", title: "Candy Cane Lane — Коледа 🎄", details: "Every house",
            locationNote: "Arbolado Drive, Walnut Creek",
            exactPosition: MapCoordinate(longitude: -122.021537, latitude: 37.920549),
            street: "Arbolado Drive", streetPosition: MapCoordinate(longitude: -122.0221, latitude: 37.9209),
            relation: "visitor"
        )
        guard let receipt = assertApiSuccess(await maps.send(draft, policy: policy)) else { return }
        XCTAssertEqual(receipt.id, contribution)
        XCTAssertTrue(receipt.publishesAtOnce)
        let body = bodyJSON(seen.last!.request) ?? [:]
        XCTAssertEqual(body["area_id"] as? String, area)
        XCTAssertEqual(body["idempotency_key"] as? String, draft.key.uuidString.lowercased())
        let proposal = body["proposal"] as? [String: Any] ?? [:]
        XCTAssertEqual(proposal["title"] as? String, "Candy Cane Lane — Коледа 🎄")
        XCTAssertEqual(proposal["contributor_claim"] as? String, "visitor")
        XCTAssertEqual((proposal["exact_geometry"] as? [String: Any])?["coordinates"] as? [Double], [-122.021537, 37.920549])
        XCTAssertTrue(proposal["contact_email"] is NSNull)
        XCTAssertNil(proposal["hours"])
        let place = body["public_place"] as? [String: Any] ?? [:]
        XCTAssertEqual(place["street_name"] as? String, "Arbolado Drive")
        XCTAssertEqual(place["point"] as? [Double], [-122.0221, 37.9209])
        XCTAssertEqual(place["version"] as? String, "community-public-street-2026-11-28")
        XCTAssertEqual(place["accepted"] as? Bool, true)
        XCTAssertEqual((body["consent"] as? [String: Any])?["version"] as? String, "community-contribution-2026-10-12")
        XCTAssertNotNil(seen.last!.request.value(forHTTPHeaderField: "x-api-key"))
    }

    func testWithoutAStreetNothingPublicIsSent() async {
        let maps = service()
        answers["POST /submissions"] = ok("{\"id\":\"\(contribution)\",\"received\":true}")
        let draft = MapContributionDraft(areaId: area, category: "community-display", title: "Tree", locationNote: "Civic Park")
        guard let receipt = assertApiSuccess(await maps.send(draft, policy: policy)) else { return }
        XCTAssertFalse(receipt.publishesAtOnce, "an older server says nothing: an editor reviews it")
        XCTAssertNil(bodyJSON(seen.last!.request)?["public_place"])
    }

    func testAttachingSendsTheFileWithItsPermission() async {
        let maps = service()
        answers["POST /submissions/\(contribution)/media"] = ok("{\"id\":\"01a22000-0000-7000-8000-0000000000e1\"}")
        let key = UUID()
        let result = await maps.attach(
            to: contribution, file: Data([0xFF, 0xD8, 0xFF]), filename: "photo.jpg", mimeType: "image/jpeg",
            caption: "At dusk 🎄", credit: "A neighbor", policy: policy, key: key
        )
        XCTAssertEqual(assertApiSuccess(result)?.id, "01a22000-0000-7000-8000-0000000000e1")
        let request = seen.last!.request
        XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") ?? false)
        let sent = String(decoding: body(of: request), as: UTF8.self)
        for part in [
            "name=\"idempotency_key\"\r\n\r\n\(key.uuidString.lowercased())",
            "name=\"caption\"\r\n\r\nAt dusk 🎄",
            "name=\"attribution\"\r\n\r\nA neighbor",
            "name=\"rights_confirmed\"\r\n\r\ntrue",
            "name=\"consent_version\"\r\n\r\ncommunity-contribution-2026-10-12",
            "name=\"file\"; filename=\"photo.jpg\"\r\nContent-Type: image/jpeg",
        ] {
            XCTAssertTrue(sent.contains(part), part)
        }
    }

    func testFinishingSaysWhereTheContributionStands() async {
        let maps = service()
        for (answer, state, place) in [
            ("{\"id\":\"c\",\"publication\":\"published\",\"feature_id\":\"\(placeId)\"}", MapPublication.State.published, Optional(placeId)),
            ("{\"id\":\"c\",\"publication\":\"pending\",\"feature_id\":null}", .pending, nil),
            ("{\"id\":\"c\",\"publication\":\"review\",\"feature_id\":null}", .review, nil),
            ("{\"id\":\"c\",\"publication\":\"something-new\"}", .review, nil),
        ] {
            answers["POST /submissions/\(contribution)/complete"] = ok(answer)
            let result = assertApiSuccess(await maps.finish(contribution))
            XCTAssertEqual(result?.state, state)
            XCTAssertEqual(result?.placeId, place)
        }
    }

    func testMyContributionsAndTakingOneBack() async {
        let maps = service()
        answers["GET /submissions"] = ok("""
        {"items":[{"id":"\(contribution)","area_id":"\(area)","status":"PUBLISHED","revision":2,"proposal":{"title":"Candy Cane Lane"},"feature_id":"\(placeId)","media":[]},
                  {"id":"01a22000-0000-7000-8000-0000000000c2","area_id":"\(area)","status":"SUBMITTED","proposal":{"title":"Waiting"},"feature_id":null}]}
        """)
        guard let mine = assertApiSuccess(await maps.mine()) else { return }
        XCTAssertEqual(mine.map(\.title), ["Candy Cane Lane", "Waiting"])
        XCTAssertEqual(mine.map(\.isLive), [true, false])
        answers["POST /submissions/\(contribution)/withdraw"] = ok("{\"id\":\"\(contribution)\",\"status\":\"REMOVED\",\"feature_removed\":true}")
        _ = assertApiSuccess(await maps.withdraw(contribution))
        answers["POST /submissions/\(contribution)/withdraw"] = TestFixtures.mockResponse(
            statusCode: 409, json: #"{"success":false,"error":{"code":"CONFLICT","message":"An editor has published or closed this contribution."}}"#
        )
        let refused = await maps.withdraw(contribution)
        XCTAssertEqual(assertApiFailure(refused)?.statusCode, 409)
    }

    func testStarsAndReports() async {
        let maps = service()
        _ = await maps.react(to: placeId, with: "star")
        XCTAssertEqual(seen.last?.call, "POST /features/\(placeId)/reactions")
        XCTAssertEqual(bodyJSON(seen.last!.request)?["active"] as? Bool, true)
        _ = await maps.report(placeId, reason: .privacy, details: "That is my house")
        XCTAssertEqual(seen.last?.call, "POST /features/\(placeId)/reports")
        let body = bodyJSON(seen.last!.request) ?? [:]
        XCTAssertEqual(body["reason"] as? String, "privacy-removal")
        XCTAssertEqual(body["details"] as? String, "That is my house")
        XCTAssertNotNil(body["idempotency_key"] as? String)
    }

    private func body(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}
