import Foundation
import CoreLocation

/// One town drawn as an illustrated map: its outline, streets, green spaces,
/// water and landmarks. The same file the guide's website draws from
/// (`<town>-atlas.json`), so the app and the site show the same town.
public struct MapAtlas: Sendable, Decodable {
    public struct Bounds: Hashable, Sendable {
        public let west: Double, south: Double, east: Double, north: Double

        public var center: MapCoordinate {
            MapCoordinate(longitude: (west + east) / 2, latitude: (south + north) / 2)
        }

        public func contains(_ c: MapCoordinate) -> Bool {
            c.longitude >= west && c.longitude <= east && c.latitude >= south && c.latitude <= north
        }
    }

    public struct Street: Sendable {
        public let name: String
        /// `residential`, `tertiary`, `secondary`, `primary`, `trunk`,
        /// `motorway`, `unclassified`, `path`, `footway`, `cycleway`.
        public let kind: String
        public let lines: [[MapCoordinate]]

        /// A through road, drawn wider and named first.
        public var isMajor: Bool { ["primary", "secondary", "trunk", "motorway"].contains(kind) }
        /// A street people live on or drive along: one a place can be on.
        public var isAddressable: Bool { !["path", "footway", "cycleway", "motorway"].contains(kind) }
    }

    public struct Area: Sendable {
        /// `grass`, `park`, `wood`, `forest`, `nature_reserve`, `farmland`, …
        public let kind: String
        public let name: String?
        /// Each polygon is its rings: the outer one first, then holes.
        public let polygons: [[[MapCoordinate]]]

        public var isWooded: Bool { ["wood", "forest"].contains(kind) }
        public var isPark: Bool { kind == "park" || kind.localizedCaseInsensitiveContains("park") }
    }

    public struct Water: Sendable {
        public let kind: String
        public let polygons: [[[MapCoordinate]]]
        public let lines: [[MapCoordinate]]
    }

    public struct Landmark: Identifiable, Hashable, Sendable, Decodable {
        public let id: String
        public let name: String
        public let coordinates: MapCoordinate
        /// What to draw: `owl`, `train`, `town`, `park`, `ranch`, `oak`, `hills`, …
        public let kind: String
        public let description: String?
    }

    public struct Source: Hashable, Sendable, Decodable {
        public let title: String
        public let attribution: String
    }

    public let name: String
    /// The town's address name, the same as its `MapArea.slug`.
    public let areaSlug: String
    public let bounds: Bounds
    /// The town's outline: each polygon's rings.
    public let boundary: [[[MapCoordinate]]]
    public let streets: [Street]
    public let land: [Area]
    public let water: [Water]
    public let landmarks: [Landmark]
    /// Who the map data comes from. Show these wherever the map is shown.
    public let sources: [Source]

    private enum Keys: String, CodingKey { case name, areaSlug, bounds, boundary, streets, land, water, landmarks, sources }
    private struct Features: Decodable { let features: [Feature] }
    private struct Feature: Decodable {
        let geometry: MapGeometry?
        let properties: Properties?
    }
    private struct Properties: Decodable {
        let name: String?
        let kind: String?
        private enum CodingKeys: String, CodingKey { case name, kind = "class" }
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        name = try box.decode(String.self, forKey: .name)
        areaSlug = try box.decodeIfPresent(String.self, forKey: .areaSlug) ?? ""
        let b = try box.decode([Double].self, forKey: .bounds)
        guard b.count == 4 else {
            throw DecodingError.dataCorruptedError(forKey: .bounds, in: box, debugDescription: "bounds needs west, south, east, north")
        }
        bounds = Bounds(west: b[0], south: b[1], east: b[2], north: b[3])
        let features = { (key: Keys) -> [Feature] in
            (try? box.decodeIfPresent(Features.self, forKey: key))?.features ?? []
        }
        boundary = features(.boundary).flatMap { Self.polygons($0.geometry) }
        streets = features(.streets).compactMap { feature in
            guard let name = feature.properties?.name, !name.isEmpty else { return nil }
            let lines = Self.lines(feature.geometry)
            return lines.isEmpty ? nil : Street(name: name, kind: feature.properties?.kind ?? "", lines: lines)
        }
        land = features(.land).compactMap { feature in
            let polygons = Self.polygons(feature.geometry)
            return polygons.isEmpty ? nil : Area(kind: feature.properties?.kind ?? "", name: feature.properties?.name, polygons: polygons)
        }
        water = features(.water).compactMap { feature in
            let polygons = Self.polygons(feature.geometry), lines = Self.lines(feature.geometry)
            return polygons.isEmpty && lines.isEmpty ? nil : Water(kind: feature.properties?.kind ?? "", polygons: polygons, lines: lines)
        }
        landmarks = (try? box.decodeIfPresent([Landmark].self, forKey: .landmarks)) ?? []
        sources = (try? box.decodeIfPresent([Source].self, forKey: .sources)) ?? []
    }

    private static func lines(_ geometry: MapGeometry?) -> [[MapCoordinate]] {
        switch geometry {
        case .line(let line): return line.count > 1 ? [line] : []
        case .lines(let lines): return lines.filter { $0.count > 1 }
        default: return []
        }
    }

    private static func polygons(_ geometry: MapGeometry?) -> [[[MapCoordinate]]] {
        switch geometry {
        case .polygon(let rings): return rings.isEmpty ? [] : [rings]
        case .polygons(let polygons): return polygons.filter { !$0.isEmpty }
        default: return []
        }
    }
}

// MARK: - Streets

/// How the guide tells that two spellings name one street: "Arbolado Dr." and
/// "arbolado drive" are the same; a label with a house number or an
/// intersection names no street. The same rule the website and the server use.
public enum AtlasStreetKey {
    private static let words: [String: String] = [
        "st": "street", "rd": "road", "dr": "drive", "ave": "avenue", "blvd": "boulevard",
        "ct": "court", "ln": "lane", "pkwy": "parkway", "n": "north", "s": "south", "e": "east", "w": "west",
    ]

    public static func key(_ label: String) -> String? {
        let street = (label.split(separator: ",", omittingEmptySubsequences: false).first.map(String.init) ?? "")
            .precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !street.isEmpty, !street.contains(where: { "&#/".contains($0) }) else { return nil }
        // "1234 Main Street" and "12-14 Main Street" start with a house number.
        var rest = Substring(street)
        let digits = rest.prefix(while: \.isNumber)
        if !digits.isEmpty {
            rest = rest.dropFirst(digits.count)
            if rest.first == "-" || rest.first == "/" {
                let second = rest.dropFirst().prefix(while: \.isNumber)
                if !second.isEmpty { rest = rest.dropFirst(1 + second.count) }
            }
            if rest.first?.isWhitespace == true { return nil }
        }
        return street.lowercased(with: Locale(identifier: "en_US"))
            .replacingOccurrences(of: ".", with: "")
            .split(whereSeparator: \.isWhitespace)
            .map { words[String($0)] ?? String($0) }
            .joined(separator: " ")
    }
}

public struct AtlasStreetMatch: Identifiable, Hashable, Sendable {
    public let name: String
    /// Metres from the asked position to the street.
    public let distance: Double
    /// The nearest position on the street.
    public let position: MapCoordinate
    public var id: String { name }
}

/// The places on one street: what a glowing street on the map stands for.
public struct AtlasStreetActivity: Identifiable, Sendable {
    public let key: String
    public let name: String
    public let places: [MapPlace]
    public let lines: [[MapCoordinate]]
    /// Where the street's badge goes.
    public let anchor: MapCoordinate
    public var id: String { key }
    public var count: Int { places.count }
}

public extension MapAtlas {
    /// The streets nearest to a position, nearest first, one entry per street
    /// name: what to offer when someone shares from where they stand.
    func nearestStreets(to position: MapCoordinate, limit: Int = 5, within metres: Double = 250) -> [AtlasStreetMatch] {
        var best: [String: AtlasStreetMatch] = [:]
        for street in streets where street.isAddressable {
            guard let key = AtlasStreetKey.key(street.name) else { continue }
            for line in street.lines {
                guard let hit = Self.nearest(on: line, to: position), hit.distance <= metres else { continue }
                if best[key].map({ hit.distance < $0.distance }) ?? true {
                    best[key] = AtlasStreetMatch(name: street.name, distance: hit.distance, position: hit.position)
                }
            }
        }
        return Array(best.values.sorted { $0.distance < $1.distance }.prefix(limit))
    }

    /// Street names for a search box, each once, in alphabetical order.
    var streetNames: [String] {
        var seen = Set<String>()
        return streets
            .filter { $0.isAddressable }
            .compactMap { street in
                guard let key = AtlasStreetKey.key(street.name), seen.insert(key).inserted else { return nil }
                return street.name
            }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Every stretch of the street with this name.
    func lines(ofStreet name: String) -> [[MapCoordinate]] {
        guard let key = AtlasStreetKey.key(name) else { return [] }
        return streets.filter { AtlasStreetKey.key($0.name) == key }.flatMap(\.lines)
    }

    /// The position on the named street nearest to `position` (a place's
    /// approximate point): where to draw it so it sits on its street.
    func position(onStreet name: String, nearest position: MapCoordinate) -> MapCoordinate? {
        lines(ofStreet: name)
            .compactMap { Self.nearest(on: $0, to: position) }
            .min { $0.distance < $1.distance }?
            .position
    }

    /// Groups places by the street they are on. Places whose street the atlas
    /// does not know (a park, a plaza, a street outside the town) come back in
    /// `elsewhere`, to be drawn as their own pins.
    func activity(for places: [MapPlace]) -> (streets: [AtlasStreetActivity], elsewhere: [MapPlace]) {
        var known: [String: (name: String, lines: [[MapCoordinate]])] = [:]
        for street in streets {
            guard let key = AtlasStreetKey.key(street.name) else { continue }
            known[key, default: (street.name, [])].lines.append(contentsOf: street.lines)
        }
        var grouped: [String: [MapPlace]] = [:]
        var order: [String] = []
        var elsewhere: [MapPlace] = []
        var seen = Set<String>()
        for place in places where seen.insert(place.id).inserted {
            if let key = AtlasStreetKey.key(place.streetName), known[key] != nil {
                if grouped[key] == nil { order.append(key) }
                grouped[key, default: []].append(place)
            } else {
                elsewhere.append(place)
            }
        }
        let active = order.compactMap { key -> AtlasStreetActivity? in
            guard let street = known[key], let places = grouped[key] else { return nil }
            let hint = places.compactMap(\.coordinate).first
            let anchor = hint.flatMap { hint in
                street.lines.compactMap { Self.nearest(on: $0, to: hint) }.min { $0.distance < $1.distance }?.position
            } ?? street.lines.first.flatMap { $0[safe: $0.count / 2] } ?? bounds.center
            return AtlasStreetActivity(key: key, name: street.name, places: places, lines: street.lines, anchor: anchor)
        }
        return (active.sorted { $0.count > $1.count }, elsewhere)
    }

    /// The nearest position on a line, with its distance in metres.
    internal static func nearest(on line: [MapCoordinate], to p: MapCoordinate) -> (position: MapCoordinate, distance: Double)? {
        guard line.count > 1 else { return nil }
        // Flat-earth metres around the asked position: exact enough within a town.
        let metresPerLatitude = 111_320.0
        let metresPerLongitude = 111_320.0 * cos(p.latitude * .pi / 180)
        func flat(_ c: MapCoordinate) -> (x: Double, y: Double) {
            ((c.longitude - p.longitude) * metresPerLongitude, (c.latitude - p.latitude) * metresPerLatitude)
        }
        var best: (position: MapCoordinate, distance: Double)?
        for index in 1..<line.count {
            let a = flat(line[index - 1]), b = flat(line[index])
            let dx = b.x - a.x, dy = b.y - a.y
            let length = dx * dx + dy * dy
            let t = length == 0 ? 0 : max(0, min(1, -(a.x * dx + a.y * dy) / length))
            let x = a.x + t * dx, y = a.y + t * dy
            let distance = (x * x + y * y).squareRoot()
            if best.map({ distance < $0.distance }) ?? true {
                best = (
                    MapCoordinate(longitude: p.longitude + x / metresPerLongitude, latitude: p.latitude + y / metresPerLatitude),
                    distance
                )
            }
        }
        return best
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// How many places a street has decides its colour, the same on every map of
/// the guide: one, a few, several, many.
public enum AtlasActivityScale {
    public static let steps: [(minimum: Int, label: String, hex: UInt32)] = [
        (1, "1", 0xEDBB55), (2, "2–4", 0xE58B32), (5, "5–9", 0xCF5436), (10, "10+", 0x852E4C),
    ]

    public static func hex(for count: Int) -> UInt32 {
        steps.last { count >= $0.minimum }?.hex ?? steps[0].hex
    }
}
