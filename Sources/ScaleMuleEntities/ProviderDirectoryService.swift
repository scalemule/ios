import Foundation
import ScaleMuleCore

public struct ProviderDirectory: Decodable, Sendable {
    public struct Policy: Decodable, Sendable {
        public let revision: Int
        public let published, accepting, rover, wag: Bool
    }
    public let policy: Policy
    public let pages: [ProviderCard]
    public let next: String?
}

public struct ProviderCard: Identifiable, Decodable, Sendable {
    public let id, displayName, town, service, introduction: String
    public let revision, cents: Int
    public let acceptsNew, rover, wag: Bool
    enum CodingKeys: String, CodingKey {
        case id, town, service, introduction, revision, cents, rover, wag
        case displayName = "display_name", acceptsNew = "accepts_new"
    }
}

public struct ProviderOffer: Codable, Sendable {
    public var displayName = ""
    public var town = ""
    public var service = "boarding"
    public var introduction = ""
    public var cents = 0
    public var acceptsNew = true
    public var rover: String?
    public var wag: String?
    public init() {}
    enum CodingKeys: String, CodingKey {
        case town, service, introduction, cents, rover, wag
        case displayName = "display_name", acceptsNew = "accepts_new"
    }
}

public struct MyProviderPage: Decodable, Sendable {
    public struct Page: Decodable, Sendable {
        public let id, state: String
        public let revision: Int
        public let offer: ProviderOffer
    }
    public let page: Page?
}

public struct ProviderReceipt: Decodable, Sendable {
    public let id: String
    public let revision: Int
}

public struct CareDestination: Decodable, Sendable {
    public let url: URL
}

public enum ProviderChannel: String, Sendable { case rover, wag }
public enum ProviderReport: String, Sendable { case identity, unsafe, incorrect, link }
public enum ProviderAction: Sendable {
    case save(ProviderCard), unsave(ProviderCard), report(ProviderCard, ProviderReport)
    case pause(MyProviderPage.Page), close(MyProviderPage.Page)
    case submit(ProviderOffer, replacing: MyProviderPage.Page?, publicationConsent: Bool)
}

public final class ProviderDirectoryService: ServiceModule {
    public let client: HTTPClient
    private let root = "/v1/providers/directory"
    public required init(client: HTTPClient) { self.client = client }

    public func policy() async -> ApiResponse<ProviderDirectory.Policy> {
        await client.request(RequestOptions(method: .get, path: root + "/policy", credential: .none))
    }

    public func search(town: String? = nil, service: String? = nil, newClients: Bool = false,
                       id: String? = nil, after: String? = nil, saved: Bool = false) async -> ApiResponse<ProviderDirectory> {
        var query = [String: String]()
        query["town"] = town
        query["service"] = service
        query["id"] = id
        query["after"] = after
        if newClients { query["new_clients"] = "true" }
        return await client.request(RequestOptions(method: .get, path: root + (saved ? "/saved" : ""),
            query: query, credential: saved ? .accessToken : .none))
    }

    public func mine() async -> ApiResponse<MyProviderPage> {
        await client.request(RequestOptions(method: .get, path: root + "/mine", credential: .accessToken))
    }

    public func resolve(_ card: ProviderCard, on channel: ProviderChannel) async -> ApiResponse<CareDestination> {
        await client.request(RequestOptions(method: .get, path: root + "/resolve",
            query: ["id": card.id, "revision": String(card.revision), "channel": channel.rawValue], credential: .none))
    }

    /// Keep key stable for retries, including after a lost response.
    public func act(_ action: ProviderAction, key: UUID) async -> ApiResponse<ProviderReceipt> {
        var body: [String: Any] = ["key": key.uuidString]
        func target(_ name: String, _ id: String?, _ revision: Int) {
            body["action"] = name
            body["id"] = id
            body["revision"] = revision
        }
        switch action {
        case .save(let card): target("save", card.id, card.revision)
        case .unsave(let card): target("unsave", card.id, card.revision)
        case .report(let card, let reason):
            target("report", card.id, card.revision)
            body["reason"] = reason.rawValue
        case .pause(let page): target("pause", page.id, page.revision)
        case .close(let page): target("close", page.id, page.revision)
        case .submit(let offer, let page, let consent):
            body["publication_consent"] = consent
            target("submit", page?.id, page?.revision ?? 0)
            var fields: [String: Any] = ["display_name": offer.displayName, "town": offer.town,
                "service": offer.service, "cents": offer.cents, "accepts_new": offer.acceptsNew,
                "introduction": offer.introduction]
            fields["rover"] = offer.rover
            fields["wag"] = offer.wag
            body["offer"] = fields
        }
        return await client.request(RequestOptions(method: .post, path: root + "/actions", body: body, credential: .accessToken))
    }
}
