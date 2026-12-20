import Foundation
import ScaleMuleCore

/// Bookings made for a group, such as a community dog walk: see what is coming, join with one's
/// pets, and as the host say who came.
///
/// The app may have been opened to the groups of another one (a newspaper's walks in a pet app).
/// The person is always the one signed in here; nobody else is ever looked up. Everything is
/// off until the app's staff switch it on: then a list is empty and a group is not there.
///
/// ```swift
/// let walks = GroupBookingsService(app: app)
/// guard case .success(let coming) = await walks.upcoming(areas: ["us-ca-walnut-creek"]), let walk = coming.first else { return }
/// let joined = await walks.join(id: walk.id, entityIds: [petId], isAdult: true)
/// if case .failure(let error) = joined, error.rawCode == GroupBookingsService.phoneRequiredCode { /* verify a phone first */ }
/// ```
public final class GroupBookingsService: ServiceModule {
    public let client: HTTPClient

    public static let notSignedInCode = "BOOKINGS_NOT_SIGNED_IN"
    /// The person has no verified phone yet, which meeting strangers asks for.
    public static let phoneRequiredCode = "PHONE_REQUIRED"
    public static let fullCode = "GROUP_FULL"
    /// It has begun, or was cancelled.
    public static let closedCode = "GROUP_CLOSED"
    public static let cancelledCode = "GROUP_CANCELLED"
    /// The host took the person off this group.
    public static let removedCode = "GROUP_REMOVED"

    public required init(client: HTTPClient) {
        self.client = client
    }

    public convenience init(app: ScaleMuleApp) {
        self.init(client: app.client)
    }

    /// What is coming, soonest first. It names nobody, so no account is needed. No areas: anywhere.
    public func upcoming(kind: String = "walk", areas: [String] = []) async -> ApiResponse<[GroupBooking]> {
        var query = ["kind": kind]
        if !areas.isEmpty { query["area"] = areas.joined(separator: ",") }
        let first: ApiResponse<List> = await client.request(RequestOptions(method: .get, path: Self.root, query: query, credential: .accessToken))
        guard case .failure(let error) = first, error.statusCode == 401 else { return first.map(\.groups) }
        let open: ApiResponse<List> = await client.request(RequestOptions(method: .get, path: Self.root, query: query, credential: .none))
        return open.map(\.groups)
    }

    /// The person's own, to come and of the last 90 days. It also brings along what they joined
    /// in the other app with the same verified sign-in.
    public func mine() async -> ApiResponse<[GroupBooking]> {
        let answer: ApiResponse<List> = await send(.get, "/mine")
        return answer.map(\.groups)
    }

    /// Join, or change which pets come. `isAdult` is the person's own word that they are 18 or older.
    public func join(id: String, entityIds: [String], isAdult: Bool) async -> ApiResponse<GroupBooking> {
        await send(.post, "/\(Self.segment(id))/join", body: ["entity_ids": entityIds, "adult": isAdult])
    }

    /// Leave. After the group met, this takes back that the person came.
    public func leave(id: String) async -> ApiResponse<Void> {
        let answer: ApiResponse<Empty> = await send(.delete, "/\(Self.segment(id))/join")
        return answer.map { _ in () }
    }

    // MARK: - For the host

    /// Who is coming: first names and the pets they bring. For the host alone.
    public func people(id: String) async -> ApiResponse<[GroupPerson]> {
        let answer: ApiResponse<People> = await send(.get, "/\(Self.segment(id))/people")
        return answer.map(\.people)
    }

    /// Say who came and with which pets, from the start and for two weeks. Sent again, it corrects.
    /// People left out stay as they were.
    public func confirm(id: String, attendance: [GroupAttendance]) async -> ApiResponse<[GroupPerson]> {
        let people: [[String: any Sendable]] = attendance.map { ["id": $0.personId, "came": $0.came, "entity_ids": $0.came ? $0.entityIds : []] }
        let answer: ApiResponse<People> = await send(.put, "/\(Self.segment(id))/attendance", body: ["people": people])
        return answer.map(\.people)
    }

    /// Take someone off the group, for good.
    public func remove(personId: String, from id: String) async -> ApiResponse<Void> {
        let answer: ApiResponse<Empty> = await send(.delete, "/\(Self.segment(id))/people/\(Self.segment(personId))")
        return answer.map { _ in () }
    }

    // MARK: -

    private static let root = "/v1/bookings/groups"
    private static let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    private static func segment(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }

    private func send<T: Decodable & Sendable>(_ method: HTTPMethod, _ path: String, body: [String: any Sendable]? = nil) async -> ApiResponse<T> {
        let session = await client.sessionManager.sessionToken
        let access = await client.sessionManager.accessToken
        guard session != nil || access != nil else {
            return .failure(ApiError(code: .unauthorized, message: "Sign in to join.", statusCode: 401, rawCode: Self.notSignedInCode))
        }
        return await client.request(RequestOptions(method: method, path: Self.root + path, body: body, credential: .accessToken))
    }

    private struct List: Sendable, Decodable { let groups: [GroupBooking] }
    private struct People: Sendable, Decodable { let people: [GroupPerson] }
    private struct Empty: Sendable, Decodable {}
}

public struct GroupBooking: Sendable, Decodable, Equatable, Identifiable {
    /// The person's own part in it.
    public struct Mine: Sendable, Decodable, Equatable {
        public let isHost: Bool
        public let entityIds: [String]
        /// Nil until the host said who came.
        public let came: Bool?
        public let cameEntityIds: [String]

        private enum CodingKeys: String, CodingKey {
            case came
            case isHost = "host"
            case entityIds = "entity_ids"
            case cameEntityIds = "came_entity_ids"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            isHost = try c.decodeIfPresent(Bool.self, forKey: .isHost) ?? false
            entityIds = try c.decodeIfPresent([String].self, forKey: .entityIds) ?? []
            came = try c.decodeIfPresent(Bool.self, forKey: .came)
            cameEntityIds = try c.decodeIfPresent([String].self, forKey: .cameEntityIds) ?? []
        }
    }

    public let id: String
    public let title: String
    public let location: String
    /// The town it is in, as the platform keys it: `us-ca-walnut-creek`.
    public let area: String
    public let startsAt: Date
    public let endsAt: Date
    public let isCancelled: Bool
    /// Takes people now.
    public let isOpen: Bool
    public let capacity: Int
    public let joined: Int
    public let remaining: Int
    /// The host's own words; empty when they gave none.
    public let leash: String
    public let accessibility: String
    public let sizeGuidance: String
    /// Nil in the public list, and when the person has not joined.
    public let mine: Mine?

    private enum CodingKeys: String, CodingKey {
        case id, title, location, area, capacity, joined, remaining, details
        case startsAt = "start_at"
        case endsAt = "end_at"
        case isCancelled = "cancelled"
        case isOpen = "open"
        case mine = "you"
    }

    private struct Details: Decodable {
        let leash: String?
        let accessibility: String?
        let size_guidance: String?
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func date(_ key: CodingKeys) throws -> Date {
            let text = try c.decode(String.self, forKey: key)
            guard let date = DateFormatting.parseISO8601(text) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "not a time")
            }
            return date
        }
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        location = try c.decodeIfPresent(String.self, forKey: .location) ?? ""
        area = try c.decodeIfPresent(String.self, forKey: .area) ?? ""
        startsAt = try date(.startsAt)
        endsAt = try date(.endsAt)
        isCancelled = try c.decodeIfPresent(Bool.self, forKey: .isCancelled) ?? false
        isOpen = try c.decodeIfPresent(Bool.self, forKey: .isOpen) ?? false
        capacity = try c.decodeIfPresent(Int.self, forKey: .capacity) ?? 0
        joined = try c.decodeIfPresent(Int.self, forKey: .joined) ?? 0
        remaining = try c.decodeIfPresent(Int.self, forKey: .remaining) ?? 0
        let details = try c.decodeIfPresent(Details.self, forKey: .details)
        leash = details?.leash ?? ""
        accessibility = details?.accessibility ?? ""
        sizeGuidance = details?.size_guidance ?? ""
        mine = try c.decodeIfPresent(Mine.self, forKey: .mine)
    }
}

/// Someone who joined, as the host sees them.
public struct GroupPerson: Sendable, Decodable, Equatable, Identifiable {
    public struct Pet: Sendable, Decodable, Equatable, Identifiable {
        public let id: String
        public let name: String
    }

    public let id: String
    public let firstName: String
    public let isHost: Bool
    public let pets: [Pet]
    /// Nil until the host said.
    public let came: Bool?
    public let cameEntityIds: [String]

    private enum CodingKeys: String, CodingKey {
        case id, pets, came
        case firstName = "first_name"
        case isHost = "host"
        case cameEntityIds = "came_entity_ids"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        firstName = try c.decodeIfPresent(String.self, forKey: .firstName) ?? ""
        isHost = try c.decodeIfPresent(Bool.self, forKey: .isHost) ?? false
        pets = try c.decodeIfPresent([Pet].self, forKey: .pets) ?? []
        came = try c.decodeIfPresent(Bool.self, forKey: .came)
        cameEntityIds = try c.decodeIfPresent([String].self, forKey: .cameEntityIds) ?? []
    }
}

/// What the host says of one person.
public struct GroupAttendance: Sendable, Equatable {
    public let personId: String
    public let came: Bool
    public let entityIds: [String]

    public init(personId: String, came: Bool, entityIds: [String]) {
        self.personId = personId
        self.came = came
        self.entityIds = entityIds
    }
}

private extension ApiResponse {
    func map<U>(_ transform: (T) -> U) -> ApiResponse<U> {
        switch self {
        case .success(let value): return .success(transform(value))
        case .failure(let error): return .failure(error)
        }
    }
}
