import Foundation
import ScaleMuleCore

/// Public metadata published by the room's owner. A room is always opened with
/// the current app's ChatService. The directory cannot supply credentials or a gateway.
public struct CommunityRoom: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let slug: String
    public let title: String

    public let webURL: URL?

    public init(id: UUID, slug: String, title: String, webURL: URL? = nil) {
        self.id = id
        self.slug = slug
        self.title = title
        self.webURL = webURL
    }

    var conversationId: String { id.uuidString.lowercased() }
}

/// External communities open on the owner's website without the current app's credentials.
public struct CommunityDestination: Decodable, Identifiable, Sendable {
    public let slug: String
    public let title: String
    public let url: URL
    public var id: String { slug }
}

public struct CommunityDirectory: Decodable, Sendable {
    public let rooms: [CommunityRoom]
    public let destinations: [CommunityDestination]

    private enum CodingKeys: String, CodingKey { case rooms, destinations }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rooms = try c.decode([CommunityRoom].self, forKey: .rooms)
        destinations = try c.decodeIfPresent([CommunityDestination].self, forKey: .destinations) ?? []
        let slugs = rooms.map(\.slug) + destinations.map(\.slug)
        guard Set(slugs).count == slugs.count, Set(rooms.map(\.id)).count == rooms.count,
              destinations.allSatisfy({ $0.url.scheme == "https" && $0.url.host != nil && $0.url.user == nil && $0.url.password == nil }) else {
            throw DecodingError.dataCorruptedError(forKey: .rooms, in: c, debugDescription: "Invalid community directory")
        }
    }

    private static let publicCache = URLCache(memoryCapacity: 256 * 1024, diskCapacity: 0, diskPath: nil)

    /// Call on entry to the community surface with an HTTPS URL owned by the app.
    /// Discovery is public and sends no app key, access token, or session cookies.
    public static func load(from url: URL, configuration: URLSessionConfiguration = .ephemeral) async throws -> Self {
        guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else {
            throw URLError(.badURL)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = configuration.protocolClasses
        config.httpAdditionalHeaders = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = publicCache
        config.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", http.url?.host == url.host else { throw URLError(.badServerResponse) }
        let directory = try JSONDecoder().decode(Self.self, from: data)
        for case let link? in directory.rooms.map(\.webURL) {
            guard link.scheme == "https", link.host == url.host, link.port == url.port, link.user == nil, link.password == nil else {
                throw URLError(.badServerResponse)
            }
        }
        return directory
    }
}

extension ChatService {
    /// Only an explicitly configured public named channel may be presented in the directory.
    /// Chat's discovery endpoint can also include private rooms already joined by the viewer.
    func communityMembership(_ room: CommunityRoom) async throws -> Bool {
        struct Listing: Decodable, Sendable {
            let id: UUID
            let visibility: String?
            let is_member: Bool
        }
        let response: ApiResponse<[Listing]> = await client.request(RequestOptions(
            method: .get, path: "/v1/chat/channels", query: ["search": room.slug], credential: .accessToken
        ))
        switch response {
        case .success(let rooms):
            guard let official = rooms.first(where: { $0.id == room.id && $0.visibility == "public" })
            else { throw ApiError(code: .validationError, message: "This room is unavailable.") }
            return official.is_member
        case .failure(let error): throw error
        }
    }

    func setCommunityMembership(_ member: Bool, in room: CommunityRoom) async throws {
        let action = member ? "join" : "leave"
        let result = await client.requestVoid(RequestOptions(method: .post,
            path: "/v1/chat/channels/\(room.conversationId)/\(action)", credential: .accessToken))
        if let error = result.error { throw error }
    }
}
