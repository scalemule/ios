import Foundation
import CoreLocation
import ScaleMuleCore

// MARK: - Geometry

/// A position on the map. GeoJSON order on the wire: `[longitude, latitude]`.
public struct MapCoordinate: Hashable, Sendable, Codable {
    public var longitude: Double
    public var latitude: Double

    public init(longitude: Double, latitude: Double) {
        self.longitude = longitude
        self.latitude = latitude
    }

    public init(_ coordinate: CLLocationCoordinate2D) {
        self.init(longitude: coordinate.longitude, latitude: coordinate.latitude)
    }

    public var location: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    public init(from decoder: Decoder) throws {
        var pair = try decoder.unkeyedContainer()
        longitude = try pair.decode(Double.self)
        latitude = try pair.decode(Double.self)
        // GeoJSON allows a third value (altitude); it is not used.
    }

    public func encode(to encoder: Encoder) throws {
        var pair = encoder.unkeyedContainer()
        try pair.encode(longitude)
        try pair.encode(latitude)
    }
}

/// The GeoJSON shapes the map service and the atlas files use.
public enum MapGeometry: Hashable, Sendable, Codable {
    case point(MapCoordinate)
    case line([MapCoordinate])
    case lines([[MapCoordinate]])
    case polygon([[MapCoordinate]])
    case polygons([[[MapCoordinate]]])

    private enum Keys: String, CodingKey { case type, coordinates }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        switch try box.decode(String.self, forKey: .type) {
        case "Point": self = .point(try box.decode(MapCoordinate.self, forKey: .coordinates))
        case "LineString": self = .line(try box.decode([MapCoordinate].self, forKey: .coordinates))
        case "MultiLineString": self = .lines(try box.decode([[MapCoordinate]].self, forKey: .coordinates))
        case "Polygon": self = .polygon(try box.decode([[MapCoordinate]].self, forKey: .coordinates))
        case "MultiPolygon": self = .polygons(try box.decode([[[MapCoordinate]]].self, forKey: .coordinates))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .type, in: box, debugDescription: "Unsupported geometry \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: Keys.self)
        switch self {
        case .point(let value):
            try box.encode("Point", forKey: .type)
            try box.encode(value, forKey: .coordinates)
        case .line(let value):
            try box.encode("LineString", forKey: .type)
            try box.encode(value, forKey: .coordinates)
        case .lines(let value):
            try box.encode("MultiLineString", forKey: .type)
            try box.encode(value, forKey: .coordinates)
        case .polygon(let value):
            try box.encode("Polygon", forKey: .type)
            try box.encode(value, forKey: .coordinates)
        case .polygons(let value):
            try box.encode("MultiPolygon", forKey: .type)
            try box.encode(value, forKey: .coordinates)
        }
    }

    /// Every position of the shape, in order.
    public var coordinates: [MapCoordinate] {
        switch self {
        case .point(let value): return [value]
        case .line(let value): return value
        case .lines(let value): return value.flatMap { $0 }
        case .polygon(let value): return value.flatMap { $0 }
        case .polygons(let value): return value.flatMap { $0.flatMap { $0 } }
        }
    }

    /// The middle of the shape's bounding box: where a pin for it goes.
    public var center: MapCoordinate? {
        let all = coordinates
        guard let first = all.first else { return nil }
        var west = first.longitude, east = first.longitude, south = first.latitude, north = first.latitude
        for c in all {
            west = min(west, c.longitude); east = max(east, c.longitude)
            south = min(south, c.latitude); north = max(north, c.latitude)
        }
        return MapCoordinate(longitude: (west + east) / 2, latitude: (south + north) / 2)
    }
}

// MARK: - The guide

/// A town, community or neighborhood the guide covers.
public struct MapArea: Identifiable, Hashable, Sendable, Decodable {
    public let id: String
    public let slug: String
    public let name: String
    /// `CITY`, `TOWN`, `COMMUNITY`, `NEIGHBORHOOD`, `REGION`.
    public let kind: String
    public let center: MapCoordinate?

    private enum Keys: String, CodingKey { case id, slug, name, kind, geometry }

    public init(id: String, slug: String, name: String, kind: String, center: MapCoordinate?) {
        self.id = id; self.slug = slug; self.name = name; self.kind = kind; self.center = center
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        id = try box.decode(String.self, forKey: .id)
        slug = try box.decode(String.self, forKey: .slug)
        name = try box.decode(String.self, forKey: .name)
        kind = try box.decodeIfPresent(String.self, forKey: .kind) ?? ""
        center = (try? box.decodeIfPresent(MapGeometry.self, forKey: .geometry))?.center
    }
}

/// A kind of place people can share ("Decorated street").
public struct MapCategory: Identifiable, Hashable, Sendable, Decodable {
    public let key: String
    public let label: String
    public var id: String { key }

    public init(key: String, label: String) { self.key = key; self.label = label }
}

/// What people can give a place ("Give a Star").
public struct MapReaction: Identifiable, Hashable, Sendable, Decodable {
    public let key: String
    public let label: String
    public let icon: String?
    public var id: String { key }
}

/// The permissions a person agrees to when sharing. Show `text` and
/// `guidelines` before the first share and `publicStreetText` next to the
/// street they chose; send the versions back with the contribution.
public struct MapSharingPolicy: Hashable, Sendable, Decodable {
    public let version: String
    public let text: String
    public let guidelines: String
    /// Nil on a server that publishes nothing without an editor.
    public let publicStreetVersion: String?
    public let publicStreetText: String?

    private enum Keys: String, CodingKey { case version, text, guidelines, publicPlace = "public_place" }
    private struct Street: Decodable { let version: String; let text: String }

    public init(version: String, text: String, guidelines: String, publicStreetVersion: String?, publicStreetText: String?) {
        self.version = version; self.text = text; self.guidelines = guidelines
        self.publicStreetVersion = publicStreetVersion; self.publicStreetText = publicStreetText
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        version = try box.decode(String.self, forKey: .version)
        text = try box.decode(String.self, forKey: .text)
        guidelines = try box.decodeIfPresent(String.self, forKey: .guidelines) ?? ""
        let street = try? box.decodeIfPresent(Street.self, forKey: .publicPlace)
        publicStreetVersion = street?.version
        publicStreetText = street?.text
    }
}

/// One guide (a "collection"): its name, the towns it covers, what can be
/// shared and whether sharing is open.
public struct CommunityMap: Sendable, Decodable {
    public let id: String
    public let slug: String
    public let title: String
    public let summary: String
    public let categories: [MapCategory]
    public let reactions: [MapReaction]
    public let areas: [MapArea]
    public let policy: MapSharingPolicy
    public let sharingOpen: Bool
    public let endsAt: Date?

    private enum Keys: String, CodingKey { case id, slug, config, areas, policy = "submission_policy" }
    private struct Config: Decodable {
        let title: String
        let description: String?
        let categories: [MapCategory]?
        let reactions: [MapReaction]?
        let submissions_open: Bool?
        let ends_at: String?
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        id = try box.decode(String.self, forKey: .id)
        slug = try box.decode(String.self, forKey: .slug)
        let config = try box.decode(Config.self, forKey: .config)
        title = config.title
        summary = config.description ?? ""
        categories = config.categories ?? []
        reactions = config.reactions ?? []
        areas = try box.decodeIfPresent([MapArea].self, forKey: .areas) ?? []
        policy = try box.decode(MapSharingPolicy.self, forKey: .policy)
        endsAt = config.ends_at.flatMap(DateFormatting.parseISO8601)
        sharingOpen = (config.submissions_open ?? false) && (endsAt.map { $0 > Date() } ?? true)
    }
}

// MARK: - Places

/// A photo, video or sound on a place. The bytes come from
/// `CommunityMapsService.media(_:)`.
public struct MapMedia: Identifiable, Hashable, Sendable, Decodable {
    public let id: String
    public let caption: String
    /// The credit the contributor chose.
    public let credit: String
    public let contentType: String

    public var isVideo: Bool { contentType.hasPrefix("video/") }
    public var isImage: Bool { contentType.hasPrefix("image/") }

    private enum Keys: String, CodingKey { case id, caption, credit = "attribution", contentType = "content_type" }

    public init(id: String, caption: String = "", credit: String = "", contentType: String = "image/png") {
        self.id = id; self.caption = caption; self.credit = credit; self.contentType = contentType
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        id = try box.decode(String.self, forKey: .id)
        caption = try box.decodeIfPresent(String.self, forKey: .caption) ?? ""
        credit = try box.decodeIfPresent(String.self, forKey: .credit) ?? ""
        contentType = try box.decodeIfPresent(String.self, forKey: .contentType) ?? "image/png"
    }
}

/// A place on the public map.
public struct MapPlace: Identifiable, Hashable, Sendable, Decodable {
    public let id: String
    public let slug: String
    public let areaId: String
    public let category: String
    public let featured: Bool
    /// Checked by an editor.
    public let verified: Bool
    public let title: String
    public let details: String
    /// What to show as the address: "Arbolado Drive, Walnut Creek". Homes are
    /// shown by street, never by house number.
    public let locationLabel: String
    /// `STREET`, `NEIGHBORHOOD`, `CITY`, `INTERSECTION`, `GENERALIZED`, `EXACT_PUBLIC`.
    public let precision: String
    public let residential: Bool
    public let geometry: MapGeometry
    public let hours: String?
    public let link: URL?
    public let media: [MapMedia]
    /// Reaction key → how many people gave it.
    public let reactions: [String: Int]

    private enum Keys: String, CodingKey {
        case id, slug, areaId = "area_id", category, featured, verified, content, media, reactions
    }
    private struct Content: Decodable {
        let title: String
        let description: String?
        let location_label: String
        let precision: String?
        let residential: Bool?
        let geometry: MapGeometry
        let hours: String?
        let external_url: String?
        let metadata: [String: AnyCodable]?
    }
    private let namedStreet: String?

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        id = try box.decode(String.self, forKey: .id)
        slug = try box.decodeIfPresent(String.self, forKey: .slug) ?? ""
        areaId = try box.decode(String.self, forKey: .areaId)
        category = try box.decodeIfPresent(String.self, forKey: .category) ?? ""
        featured = try box.decodeIfPresent(Bool.self, forKey: .featured) ?? false
        verified = try box.decodeIfPresent(Bool.self, forKey: .verified) ?? false
        let content = try box.decode(Content.self, forKey: .content)
        title = content.title
        details = content.description ?? ""
        locationLabel = content.location_label
        precision = content.precision ?? ""
        residential = content.residential ?? false
        geometry = content.geometry
        hours = content.hours.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        link = content.external_url.flatMap(URL.init(string:))
        namedStreet = content.metadata?["street_name"]?.value as? String
        media = try box.decodeIfPresent([MapMedia].self, forKey: .media) ?? []
        reactions = try box.decodeIfPresent([String: Int].self, forKey: .reactions) ?? [:]
    }

    /// The street this place is on, as the guide matches streets: the editor's
    /// own street name when there is one, else the label up to its first comma.
    public var streetName: String {
        if let namedStreet, !namedStreet.isEmpty { return namedStreet }
        return locationLabel.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? locationLabel
    }

    /// Where a pin for this place goes (the middle of its shape).
    public var coordinate: MapCoordinate? { geometry.center }

    /// When the place was added (read from its id, which is time-ordered).
    public var addedAt: Date? { CommunityMapDates.date(ofUUIDv7: id) }

    public func count(of reaction: String) -> Int { reactions[reaction] ?? 0 }
}

public struct MapPlacePage: Sendable, Decodable {
    public let items: [MapPlace]
    public let nextCursor: String?
    private enum Keys: String, CodingKey { case items, nextCursor = "next_cursor" }
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        items = try box.decodeIfPresent([MapPlace].self, forKey: .items) ?? []
        nextCursor = try box.decodeIfPresent(String.self, forKey: .nextCursor)
    }
}

// MARK: - Sharing

/// What a person shares. `locationNote` and `exactPosition` are for the
/// editors only and are never shown; `street` and `streetPosition` are what
/// the map shows.
public struct MapContributionDraft: Sendable {
    public var areaId: String
    public var category: String
    public var title: String
    public var details: String
    /// Private: where exactly, in the person's words (an address is fine).
    public var locationNote: String
    /// Private: where the phone was.
    public var exactPosition: MapCoordinate?
    /// Public: the street name only, no house number.
    public var street: String?
    /// Public: any position on that street. The server keeps it to about 100 m.
    public var streetPosition: MapCoordinate?
    /// `resident`, `owner`, `visitor`, `organizer` or `other`.
    public var relation: String
    public var hours: String?
    /// Makes a repeated send (after a lost connection) the same contribution.
    public var key: UUID

    public init(
        areaId: String, category: String, title: String, details: String = "",
        locationNote: String, exactPosition: MapCoordinate? = nil,
        street: String? = nil, streetPosition: MapCoordinate? = nil,
        relation: String = "visitor", hours: String? = nil, key: UUID = UUID()
    ) {
        self.areaId = areaId; self.category = category; self.title = title; self.details = details
        self.locationNote = locationNote; self.exactPosition = exactPosition
        self.street = street; self.streetPosition = streetPosition
        self.relation = relation; self.hours = hours; self.key = key
    }
}

public struct MapContributionReceipt: Sendable, Decodable {
    public let id: String
    /// True when this guide puts the contribution on the map as soon as its
    /// photos pass the safety check; false when an editor reviews it first.
    public let publishesAtOnce: Bool

    private enum Keys: String, CodingKey { case id, publishesAtOnce = "auto_publish" }
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        id = try box.decode(String.self, forKey: .id)
        publishesAtOnce = try box.decodeIfPresent(Bool.self, forKey: .publishesAtOnce) ?? false
    }
}

public struct MapAttachmentReceipt: Sendable, Decodable {
    public let id: String
}

/// Where a contribution stands after `finish`.
public struct MapPublication: Sendable, Decodable {
    public enum State: String, Sendable {
        /// On the map now.
        case published
        /// Photos are still being checked; it appears within moments.
        case pending
        /// An editor will look at it first.
        case review
    }
    public let state: State
    public let placeId: String?

    private enum Keys: String, CodingKey { case state = "publication", placeId = "feature_id" }
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        state = State(rawValue: try box.decode(String.self, forKey: .state)) ?? .review
        placeId = try box.decodeIfPresent(String.self, forKey: .placeId)
    }
}

/// One of the signed-in person's own contributions.
public struct MapContribution: Identifiable, Hashable, Sendable, Decodable {
    public let id: String
    public let areaId: String
    /// `SUBMITTED`, `REVIEWING`, `NEEDS_INFO`, `APPROVED`, `PUBLISHED`, `REJECTED`, `ARCHIVED`.
    public let status: String
    public let title: String
    /// The public place, while it is on the map.
    public let placeId: String?
    public let media: [MapMedia]

    public var isLive: Bool { status == "PUBLISHED" && placeId != nil }
    public var sentAt: Date? { CommunityMapDates.date(ofUUIDv7: id) }

    private enum Keys: String, CodingKey { case id, areaId = "area_id", status, proposal, placeId = "feature_id", media }
    private struct Proposal: Decodable { let title: String? }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        id = try box.decode(String.self, forKey: .id)
        areaId = try box.decodeIfPresent(String.self, forKey: .areaId) ?? ""
        status = try box.decodeIfPresent(String.self, forKey: .status) ?? ""
        title = (try? box.decodeIfPresent(Proposal.self, forKey: .proposal))?.title ?? ""
        placeId = try box.decodeIfPresent(String.self, forKey: .placeId)
        media = try box.decodeIfPresent([MapMedia].self, forKey: .media) ?? []
    }
}

struct MapContributionList: Decodable {
    let items: [MapContribution]
}

public enum CommunityMapDates {
    /// The creation time carried in the first 48 bits of a UUIDv7.
    public static func date(ofUUIDv7 id: String) -> Date? {
        let hex = id.replacingOccurrences(of: "-", with: "")
        guard hex.count == 32, let milliseconds = UInt64(hex.prefix(12), radix: 16) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }
}
