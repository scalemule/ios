import Foundation
import ScaleMuleCore

/// Community Maps (`/v1/knowledge/community-maps`): a guide's towns and
/// places, and sharing a place with photos or video from the phone.
///
/// Reading needs no sign-in: the map and its places open for everyone.
/// Sharing, giving a star, reporting and taking a contribution back are the
/// signed-in person's.
///
/// Sharing a place is three calls:
/// 1. `send(_:policy:)` the words and the street,
/// 2. `attach(...)` each photo or video,
/// 3. `finish(_:)`.
/// A guide that publishes without an editor puts the place on the map as soon
/// as its attachments pass the safety check; otherwise an editor reviews it.
public final class CommunityMapsService: @unchecked Sendable {
    public let client: HTTPClient
    /// The guide's address name, such as `holiday-lights-2026`.
    public let collection: String

    /// The largest file `attach` takes.
    public static let maxAttachmentBytes = 25 * 1024 * 1024
    /// Attachments on one contribution.
    public static let maxAttachments = 10

    public init(client: HTTPClient, collection: String) {
        self.client = client
        self.collection = collection
    }

    public convenience init(app: ScaleMuleApp, collection: String) {
        self.init(client: app.client, collection: collection)
    }

    private var base: String { "/v1/knowledge/community-maps/collections/\(collection)" }

    // MARK: - Reading

    /// The guide: its towns, what can be shared and the sharing permissions.
    public func load() async -> ApiResponse<CommunityMap> {
        await client.request(RequestOptions(method: .get, path: base, credential: .accessToken))
    }

    /// One page of places, oldest first. `area` is a town's id.
    public func places(area: String? = nil, after: String? = nil, limit: Int = 200) async -> ApiResponse<MapPlacePage> {
        var query = ["limit": String(min(max(limit, 1), 200))]
        if let area { query["area_id"] = area }
        if let after { query["after"] = after }
        return await client.request(RequestOptions(method: .get, path: "\(base)/features", query: query, credential: .accessToken))
    }

    /// Every place of a town (or of the whole guide), up to `most`.
    public func allPlaces(area: String? = nil, most: Int = 2000) async -> ApiResponse<[MapPlace]> {
        var all: [MapPlace] = []
        var cursor: String?
        repeat {
            switch await places(area: area, after: cursor) {
            case .success(let page):
                all.append(contentsOf: page.items)
                cursor = page.items.isEmpty ? nil : page.nextCursor
            case .failure(let error):
                // A later page failing still leaves the places already read.
                return all.isEmpty ? .failure(error) : .success(all)
            }
        } while cursor != nil && all.count < most
        return .success(all)
    }

    public func place(_ id: String) async -> ApiResponse<MapPlace> {
        await client.request(RequestOptions(method: .get, path: "\(base)/features/\(id)", credential: .accessToken))
    }

    /// The bytes of a public photo, video or sound.
    public func media(_ id: String) async -> ApiResponse<Data> {
        await client.requestData(RequestOptions(method: .get, path: "\(base)/media/\(id)", credential: .accessToken, accept: "*/*"))
    }

    // MARK: - Sharing

    /// Sends the words and the street. Repeating it with the same draft (same
    /// `key`) returns the same contribution.
    public func send(_ draft: MapContributionDraft, policy: MapSharingPolicy) async -> ApiResponse<MapContributionReceipt> {
        var proposal: [String: Any] = [
            "title": draft.title,
            "description": draft.details,
            "location_text": draft.locationNote,
            "contact_email": NSNull(),
            "contact_name": NSNull(),
            "contributor_claim": draft.relation,
            "category": draft.category,
            "exact_geometry": draft.exactPosition.map { ["type": "Point", "coordinates": [$0.longitude, $0.latitude]] as [String: Any] } ?? NSNull(),
        ]
        if let hours = draft.hours, !hours.isEmpty { proposal["hours"] = hours }
        var body: [String: Any] = [
            "area_id": draft.areaId,
            "idempotency_key": draft.key.uuidString.lowercased(),
            "proposal": proposal,
            "consent": ["version": policy.version, "accepted": true],
        ]
        if let street = draft.street, let position = draft.streetPosition, let version = policy.publicStreetVersion {
            body["public_place"] = [
                "street_name": street,
                "point": [position.longitude, position.latitude],
                "version": version,
                "accepted": true,
            ] as [String: Any]
        }
        return await client.request(RequestOptions(
            method: .post, path: "\(base)/submissions", body: body, credential: .accessToken, retryable: true
        ))
    }

    /// Adds a photo (JPEG, PNG or HEIC), a video (MP4 or MOV) or a sound to a
    /// contribution. The server removes location and camera details from the
    /// file before anyone sees it. Repeating it with the same `key` returns
    /// the same attachment.
    public func attach(
        to contribution: String,
        file: Data,
        filename: String,
        mimeType: String,
        caption: String = "",
        credit: String = "",
        policy: MapSharingPolicy,
        key: UUID = UUID()
    ) async -> ApiResponse<MapAttachmentReceipt> {
        var form = MultipartFormData()
        form.addField(name: "idempotency_key", value: key.uuidString.lowercased())
        form.addField(name: "caption", value: caption)
        form.addField(name: "attribution", value: credit)
        form.addField(name: "rights_confirmed", value: "true")
        form.addField(name: "consent_version", value: policy.version)
        form.addFile(name: "file", filename: filename, mimeType: mimeType, data: file)
        return await client.request(RequestOptions(
            method: .post, path: "\(base)/submissions/\(contribution)/media", credential: .accessToken,
            rawBody: form.encoded(), contentType: form.contentType, retryable: true
        ))
    }

    /// Says the attachments are all sent. Safe to repeat; ask again while the
    /// answer is `.pending`.
    public func finish(_ contribution: String) async -> ApiResponse<MapPublication> {
        await client.request(RequestOptions(
            method: .post, path: "\(base)/submissions/\(contribution)/complete", body: [:], credential: .accessToken
        ))
    }

    /// The signed-in person's own contributions, newest first.
    public func mine() async -> ApiResponse<[MapContribution]> {
        let result: ApiResponse<MapContributionList> = await client.request(RequestOptions(
            method: .get, path: "\(base)/submissions", credential: .accessToken
        ))
        switch result {
        case .success(let list): return .success(list.items)
        case .failure(let error): return .failure(error)
        }
    }

    /// Takes a contribution back. A place that went on the map without an
    /// editor leaves the map with it; one an editor published stays theirs
    /// (the answer is a 409 the screen should explain).
    public func withdraw(_ contribution: String) async -> ApiResponse<EmptyResponse> {
        await client.requestVoid(RequestOptions(
            method: .post, path: "\(base)/submissions/\(contribution)/withdraw", body: [:], credential: .accessToken
        ))
    }

    // MARK: - Reacting

    /// Gives (or takes back) a reaction such as `star`.
    public func react(to place: String, with reaction: String, active: Bool = true) async -> ApiResponse<EmptyResponse> {
        await client.requestVoid(RequestOptions(
            method: .post, path: "\(base)/features/\(place)/reactions",
            body: ["reaction": reaction, "active": active], credential: .accessToken
        ))
    }

    public enum ReportReason: String, CaseIterable, Sendable {
        case privacy = "privacy-removal"
        case safety
        case media = "inappropriate-media"
        case gone = "no-longer-exists"
        case wrongPlace = "incorrect-location"
        case wrongDetails = "incorrect-information"
        case duplicate
        case other

        public var label: String {
            switch self {
            case .privacy: return "It shows my home or my private details"
            case .safety: return "It is unsafe"
            case .media: return "The photo or video is not appropriate"
            case .gone: return "It is not there any more"
            case .wrongPlace: return "It is in the wrong place"
            case .wrongDetails: return "The details are wrong"
            case .duplicate: return "It is here twice"
            case .other: return "Something else"
            }
        }
    }

    /// Tells the editors about a problem with a place.
    public func report(_ place: String, reason: ReportReason, details: String = "", key: UUID = UUID()) async -> ApiResponse<EmptyResponse> {
        await client.requestVoid(RequestOptions(
            method: .post, path: "\(base)/features/\(place)/reports",
            body: ["reason": reason.rawValue, "details": details, "contact_email": NSNull(), "idempotency_key": key.uuidString.lowercased()],
            credential: .accessToken
        ))
    }
}
