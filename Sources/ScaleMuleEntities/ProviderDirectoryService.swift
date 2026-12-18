import Foundation
import ScaleMuleCore

public struct CareRate: Codable, Sendable, Identifiable {
  public let service: String
  public let cents: Int
  public let active: Bool
  public var id: String { service }
  public init(service: String, cents: Int, active: Bool) {
    self.service = service
    self.cents = cents
    self.active = active
  }
}
public struct CareProfile: Codable, Sendable {
  public var kind = "individual"
  public var experience = 0
  public var qualifications = ""
  public var environment = ""
  public var rates: [CareRate] = []
  public var direct = false
  public var photo_id: String?
  public init() {}
}
public struct CareCalendar: Decodable, Sendable {
  public struct Slot: Decodable, Sendable, Identifiable {
    public let id, service: String
    public let starts, ends, capacity: Int
  }
  public struct Review: Decodable, Sendable {
    public let service, highlight: String
    public let stars: Int
  }
  public let slots: [Slot]
  public let reviews: [Review]
}
public struct CareInbox: Decodable, Sendable {
  public struct Note: Decodable, Sendable {
    public let from_provider: Bool
    public let body: String
    public let sent: Int
  }
  public struct Item: Decodable, Sendable, Identifiable {
    public let id, page, service, kind, state: String
    public let pets, cents: Int
    public let provider, reviewed, blocked: Bool
    public let starts, ends, hold_until: Int?
    public let messages: [Note]
  }
  public let items: [Item]
}
public struct CareResult: Decodable, Sendable {
  public let id: String
  public let url: URL?
}
public struct CarePortrait: Decodable, Sendable {
  public let data: Data
}
public struct CareChange: Encodable, Sendable {
  public var action: String
  public var id, service, message, highlight: String?
  public var starts, ends, capacity, pets, cents, stars: Int?
  public var independent: Bool?
  public init(_ action: String, id: String? = nil) {
    self.action = action
    self.id = id
  }
}

public struct ProviderDirectory: Decodable, Sendable {
  public struct Policy: Decodable, Sendable {
    public let revision: Int
    public let direct: Bool?
    public let published, accepting, rover, wag: Bool
  }
  public let policy: Policy
  public let pages: [ProviderCard]
  public let next: String?
}

public struct ProviderCard: Identifiable, Decodable, Sendable {
  public let id, displayName, town, service, introduction: String
  public let revision, cents: Int
  public let profile: CareProfile?
  public let acceptsNew, rover, wag: Bool
  enum CodingKeys: String, CodingKey {
    case id, town, service, introduction, revision, cents, rover, wag
    case profile
    case displayName = "display_name"
    case acceptsNew = "accepts_new"
  }
}

public struct ProviderOffer: Codable, Sendable {
  public var displayName = ""
  public var town = ""
  public var service = "boarding"
  public var introduction = ""
  public var cents = 0
  public var profile: CareProfile?
  public var acceptsNew = true
  public var rover: String?
  public var wag: String?
  public init() {}
  enum CodingKeys: String, CodingKey {
    case town, service, introduction, cents, rover, wag
    case profile
    case displayName = "display_name"
    case acceptsNew = "accepts_new"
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
  case save(ProviderCard)
  case unsave(ProviderCard)
  case report(ProviderCard, ProviderReport)
  case pause(MyProviderPage.Page)
  case close(MyProviderPage.Page)
  case submit(ProviderOffer, replacing: MyProviderPage.Page?, publicationConsent: Bool)
}

public final class ProviderDirectoryService: ServiceModule {
  public let client: HTTPClient
  private let root = "/v1/providers/directory"
  public required init(client: HTTPClient) { self.client = client }

  public func calendar(page: String, revision: Int) async -> ApiResponse<CareCalendar> {
    await client.request(
      RequestOptions(
        method: .get, path: root + "/calendar",
        query: ["id": page, "revision": String(revision)], credential: .none))
  }
  public func portrait(_ card: ProviderCard) async -> ApiResponse<CarePortrait> {
    await client.request(
      RequestOptions(
        method: .get, path: root + "/portrait",
        query: ["id": card.id, "revision": String(card.revision)], credential: .none))
  }
  public func uploadPortrait(_ data: Data) async -> ApiResponse<CareResult> {
    await client.request(
      RequestOptions(
        method: .post, path: root + "/portrait",
        body: ["data": data.base64EncodedString()], credential: .accessToken))
  }
  public func inbox() async -> ApiResponse<CareInbox> {
    await client.request(
      RequestOptions(method: .get, path: root + "/inbox", credential: .accessToken))
  }
  public func appointment(_ change: CareChange, page: String, revision: Int? = nil, key: UUID) async
    -> ApiResponse<CareResult>
  {
    guard let data = try? JSONEncoder().encode(change),
      var command = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      return .failure(ApiError(code: .validationError, message: "Check the request."))
    }
    command["key"] = key.uuidString
    var body: [String: Any] = ["page": page, "command": command]
    body["revision"] = revision
    return await client.request(
      RequestOptions(
        method: .post, path: root + "/appointments",
        body: body, credential: .accessToken))
  }

  public struct Payouts: Decodable, Sendable {
    public let state: String
    public let url: URL?
  }
  public func payouts(enroll: Bool = false, email: String? = nil) async -> ApiResponse<Payouts> {
    var body: [String: Any] = ["enroll": enroll]
    body["email"] = email
    return await client.request(
      RequestOptions(
        method: .post, path: "/v1/money/billing/care/payouts",
        body: body, credential: .accessToken))
  }

  public func policy() async -> ApiResponse<ProviderDirectory.Policy> {
    await client.request(RequestOptions(method: .get, path: root + "/policy", credential: .none))
  }

  public func search(
    town: String? = nil, service: String? = nil, newClients: Bool = false,
    id: String? = nil, after: String? = nil, saved: Bool = false
  ) async -> ApiResponse<ProviderDirectory> {
    var query = [String: String]()
    query["town"] = town
    query["service"] = service
    query["id"] = id
    query["after"] = after
    if newClients { query["new_clients"] = "true" }
    return await client.request(
      RequestOptions(
        method: .get, path: root + (saved ? "/saved" : ""),
        query: query, credential: saved ? .accessToken : .none))
  }

  public func mine() async -> ApiResponse<MyProviderPage> {
    await client.request(
      RequestOptions(method: .get, path: root + "/mine", credential: .accessToken))
  }

  public func resolve(_ card: ProviderCard, on channel: ProviderChannel) async -> ApiResponse<
    CareDestination
  > {
    await client.request(
      RequestOptions(
        method: .get, path: root + "/resolve",
        query: ["id": card.id, "revision": String(card.revision), "channel": channel.rawValue],
        credential: .none))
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
      var fields: [String: Any] = [
        "display_name": offer.displayName, "town": offer.town,
        "service": offer.service, "cents": offer.cents, "accepts_new": offer.acceptsNew,
        "introduction": offer.introduction,
      ]
      fields["rover"] = offer.rover
      fields["wag"] = offer.wag
      if let profile = offer.profile {
        guard let encoded = try? JSONEncoder().encode(profile),
          let decoded = try? JSONSerialization.jsonObject(with: encoded)
        else {
          return .failure(ApiError(code: .validationError, message: "Check your service menu."))
        }
        fields["profile"] = decoded
      }
      body["offer"] = fields
    }
    return await client.request(
      RequestOptions(method: .post, path: root + "/actions", body: body, credential: .accessToken))
  }
}
