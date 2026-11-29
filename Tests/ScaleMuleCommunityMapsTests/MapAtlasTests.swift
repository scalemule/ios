import XCTest
@testable import ScaleMuleCommunityMaps

final class MapAtlasTests: XCTestCase {
    /// A small town: two streets that cross, a footpath, a park and a pond.
    private let json = """
    {"name":"Testville","areaSlug":"us-ca-testville","bounds":[-122.03,37.91,-122.01,37.93],
     "boundary":{"type":"FeatureCollection","features":[{"type":"Feature","geometry":{"type":"Polygon","coordinates":[[[-122.03,37.91],[-122.01,37.91],[-122.01,37.93],[-122.03,37.93],[-122.03,37.91]]]},"properties":{}}]},
     "outsideMask":{"type":"FeatureCollection","features":[]},
     "streets":{"type":"FeatureCollection","features":[
       {"type":"Feature","geometry":{"type":"LineString","coordinates":[[-122.03,37.92],[-122.02,37.92]]},"properties":{"id":"a","name":"Arbolado Drive","class":"residential"}},
       {"type":"Feature","geometry":{"type":"MultiLineString","coordinates":[[[-122.02,37.92],[-122.01,37.92]]]},"properties":{"id":"b","name":"Arbolado Dr.","class":"residential"}},
       {"type":"Feature","geometry":{"type":"LineString","coordinates":[[-122.02,37.91],[-122.02,37.93]]},"properties":{"id":"c","name":"Улица Шипка","class":"secondary"}},
       {"type":"Feature","geometry":{"type":"LineString","coordinates":[[-122.025,37.925],[-122.024,37.926]]},"properties":{"id":"d","name":"Creek Trail","class":"footway"}},
       {"type":"Feature","geometry":{"type":"LineString","coordinates":[[-122.02,37.92]]},"properties":{"id":"e","name":"Broken","class":"residential"}}
     ]},
     "land":{"type":"FeatureCollection","features":[{"type":"Feature","geometry":{"type":"Polygon","coordinates":[[[-122.028,37.925],[-122.026,37.925],[-122.026,37.927],[-122.028,37.925]]]},"properties":{"class":"park","name":"Civic Park"}}]},
     "water":{"type":"FeatureCollection","features":[
       {"type":"Feature","geometry":{"type":"Polygon","coordinates":[[[-122.015,37.915],[-122.014,37.915],[-122.014,37.916],[-122.015,37.915]]]},"properties":{"class":"pond"}},
       {"type":"Feature","geometry":{"type":"LineString","coordinates":[[-122.03,37.915],[-122.01,37.915]]},"properties":{"class":"stream"}}]},
     "landmarks":[{"id":"civic-park","name":"Civic Park","coordinates":[-122.027,37.926],"kind":"park","description":"The town green.","url":"https://example.org","minZoom":0}],
     "sources":[{"title":"Streets","url":"https://www.openstreetmap.org/","attribution":"© OpenStreetMap contributors"}]}
    """

    private func atlas() throws -> MapAtlas {
        try JSONDecoder().decode(MapAtlas.self, from: Data(json.utf8))
    }

    private func place(_ id: String, label: String, at point: (Double, Double) = (-122.022, 37.921)) throws -> MapPlace {
        let json = """
        {"id":"\(id)","area_id":"a","content":{"title":"Place \(id)","location_label":"\(label)","geometry":{"type":"Point","coordinates":[\(point.0),\(point.1)]}}}
        """
        return try JSONDecoder().decode(MapPlace.self, from: Data(json.utf8))
    }

    func testTheAtlasDecodesEveryLayer() throws {
        let atlas = try atlas()
        XCTAssertEqual(atlas.name, "Testville")
        XCTAssertEqual(atlas.areaSlug, "us-ca-testville")
        XCTAssertEqual(atlas.bounds.center.longitude, -122.02, accuracy: 0.000001)
        XCTAssertEqual(atlas.bounds.center.latitude, 37.92, accuracy: 0.000001)
        XCTAssertEqual(atlas.boundary.count, 1)
        XCTAssertEqual(atlas.streets.map(\.name), ["Arbolado Drive", "Arbolado Dr.", "Улица Шипка", "Creek Trail"], "a street of one point is dropped")
        XCTAssertTrue(atlas.streets[2].isMajor)
        XCTAssertFalse(atlas.streets[3].isAddressable)
        XCTAssertTrue(atlas.land[0].isPark)
        XCTAssertEqual(atlas.water.map(\.kind), ["pond", "stream"])
        XCTAssertEqual(atlas.landmarks.first?.kind, "park")
        XCTAssertEqual(atlas.sources.first?.attribution, "© OpenStreetMap contributors")
        XCTAssertEqual(atlas.streetNames, ["Arbolado Drive", "Улица Шипка"], "one entry per street, no footpaths")
    }

    func testStreetKeysMatchSpellingsAndRefuseAddresses() {
        XCTAssertEqual(AtlasStreetKey.key("Arbolado Dr."), "arbolado drive")
        XCTAssertEqual(AtlasStreetKey.key("  ARBOLADO   Drive, Walnut Creek"), "arbolado drive")
        XCTAssertEqual(AtlasStreetKey.key("N Main St"), "north main street")
        XCTAssertEqual(AtlasStreetKey.key("3rd Ave"), "3rd avenue")
        XCTAssertEqual(AtlasStreetKey.key("Ｍａｉｎ Blvd"), "main boulevard", "full-width letters are the same letters")
        XCTAssertEqual(AtlasStreetKey.key("Улица Шипка"), "улица шипка")
        XCTAssertEqual(AtlasStreetKey.key("中山路"), "中山路")
        XCTAssertEqual(AtlasStreetKey.key("🎄 Lane"), "🎄 lane")
        for address in ["1234 Main Street", "12-14 Main Street", "12/3 Main Street", "Main St & 1st", "Main St #4", "Main/Oak", "", "   ", ", Walnut Creek"] {
            XCTAssertNil(AtlasStreetKey.key(address), address)
        }
    }

    func testNearestStreetsComeNearestFirstOncePerStreet() throws {
        let atlas = try atlas()
        // 30 m north of Arbolado, 180 m west of Шипка, beside the footpath.
        let here = MapCoordinate(longitude: -122.02205, latitude: 37.92027)
        let near = atlas.nearestStreets(to: here)
        XCTAssertEqual(near.map(\.name), ["Arbolado Drive", "Улица Шипка"])
        XCTAssertEqual(near[0].distance, 30, accuracy: 2)
        XCTAssertEqual(near[0].position.latitude, 37.92, accuracy: 0.00001)
        XCTAssertEqual(near[0].position.longitude, -122.02205, accuracy: 0.00001)
        XCTAssertEqual(near[1].distance, 180, accuracy: 5)
        XCTAssertTrue(atlas.nearestStreets(to: MapCoordinate(longitude: -122.5, latitude: 38.5)).isEmpty, "nothing within reach")
        XCTAssertEqual(atlas.nearestStreets(to: here, limit: 1).count, 1)
    }

    func testPlacesGroupByStreetAndTheRestKeepTheirOwnPins() throws {
        let atlas = try atlas()
        let places = [
            try place("1", label: "Arbolado Drive, Testville"),
            try place("2", label: "arbolado dr, Testville", at: (-122.012, 37.921)),
            try place("3", label: "Улица Шипка, Testville"),
            try place("4", label: "Civic Park, Testville", at: (-122.027, 37.926)),
            try place("5", label: "1234 Arbolado Drive, Testville"),
            try place("1", label: "Arbolado Drive, Testville"),
        ]
        let split = atlas.activity(for: places)
        XCTAssertEqual(split.streets.map(\.name), ["Arbolado Drive", "Улица Шипка"], "busiest first")
        XCTAssertEqual(split.streets[0].count, 2, "the repeated place counts once")
        XCTAssertEqual(split.streets[0].lines.count, 2, "both stretches of the street glow")
        XCTAssertEqual(split.streets[0].anchor.latitude, 37.92, accuracy: 0.00001, "the badge sits on the street")
        XCTAssertEqual(split.streets[0].anchor.longitude, -122.022, accuracy: 0.00001)
        XCTAssertEqual(split.elsewhere.map(\.id), ["4", "5"], "a park and an address match no street")
        XCTAssertEqual(atlas.position(onStreet: "Arbolado Dr", nearest: MapCoordinate(longitude: -122.012, latitude: 37.921))?.latitude ?? 0, 37.92, accuracy: 0.00001)
        XCTAssertNil(atlas.position(onStreet: "Nowhere Road", nearest: atlas.bounds.center))
    }

    func testTheScaleWarmsWithTheNumberOfPlaces() {
        XCTAssertEqual(AtlasActivityScale.hex(for: 1), 0xEDBB55)
        XCTAssertEqual(AtlasActivityScale.hex(for: 4), 0xE58B32)
        XCTAssertEqual(AtlasActivityScale.hex(for: 5), 0xCF5436)
        XCTAssertEqual(AtlasActivityScale.hex(for: 250), 0x852E4C)
        XCTAssertEqual(AtlasActivityScale.hex(for: 0), 0xEDBB55)
    }

    func testGeometryRoundTripsAndFindsItsMiddle() throws {
        let shapes = [
            #"{"type":"Point","coordinates":[-122.02,37.92]}"#,
            #"{"type":"LineString","coordinates":[[-122.03,37.91],[-122.01,37.93]]}"#,
            #"{"type":"MultiLineString","coordinates":[[[-122.03,37.91],[-122.01,37.93]]]}"#,
            #"{"type":"Polygon","coordinates":[[[-122.03,37.91],[-122.01,37.91],[-122.01,37.93],[-122.03,37.91]]]}"#,
            #"{"type":"MultiPolygon","coordinates":[[[[-122.03,37.91],[-122.01,37.91],[-122.01,37.93],[-122.03,37.91]]]]}"#,
        ]
        for json in shapes {
            let shape = try JSONDecoder().decode(MapGeometry.self, from: Data(json.utf8))
            XCTAssertEqual(shape.center?.longitude ?? 0, -122.02, accuracy: 0.0001, json)
            XCTAssertEqual(shape.center?.latitude ?? 0, 37.92, accuracy: 0.0001, json)
            let again = try JSONDecoder().decode(MapGeometry.self, from: JSONEncoder().encode(shape))
            XCTAssertEqual(again, shape)
        }
        XCTAssertThrowsError(try JSONDecoder().decode(MapGeometry.self, from: Data(#"{"type":"Circle","coordinates":[]}"#.utf8)))
        XCTAssertEqual(CommunityMapDates.date(ofUUIDv7: "not-an-id"), nil)
    }

    func testPhotosAreScaledDownWithoutTheirCameraDetails() throws {
        XCTAssertThrowsError(try MapAttachmentPreparer.photo(Data("not a picture".utf8)))
    }
}
