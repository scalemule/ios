import Foundation
import ScaleMuleCore

/// A public text submission is independent of an Accounts card and its media.
public struct PetPageCommunity: Decodable, Sendable {
    public struct Config: Decodable, Sendable {
        public let owner_consent_profiles: Bool?
        public let submissions_open: Bool?
    }
    public struct Permission: Decodable, Sendable {
        public let version, text: String
    }
    public struct Area: Decodable, Sendable, Identifiable {
        public let id, name: String
    }
    public struct PagePermissions: Decodable, Sendable {
        // Never substitute general newspaper distribution permission.
        public let owner_page: Permission
    }
    public let submission_policy: PagePermissions
    public let config: Config
    public let areas: [Area]
}

public struct PetPageSummary: Decodable, Sendable, Identifiable {
    public struct Content: Decodable, Sendable {
        public let name: String
        public let species, story: String?
    }
    public let id, area_id, kind: String
    public let content: Content
    public let revision: Int
    public let status, visibility: String?
}
public struct PetPageList: Decodable, Sendable {
    public let items: [PetPageSummary]
    public let next_cursor: String?
}
public struct PetPageReceipt: Decodable, Sendable {
    public let id: String
}
public struct PetPageBinding: Decodable, Equatable, Sendable {
    public let page_id, content_sha256, purpose, audience: String
    public let revision: Int
    public var isPublicProfile: Bool {
        purpose == "pet_profile" && audience == "public" && revision > 0 &&
            UUID(uuidString: page_id) != nil && content_sha256.count == 64 &&
            content_sha256.allSatisfy { $0.isHexDigit }
    }
    var fields: [String: Any] {
        ["page_id": page_id, "revision": revision, "content_sha256": content_sha256,
         "purpose": purpose, "audience": audience]
    }
}
public struct PetPageReview: Decodable, Sendable {
    public let preview: PetPageSummary
    public let binding: PetPageBinding
    public let linked: Bool
    public var matchesPreview: Bool {
        binding.isPublicProfile && preview.id == binding.page_id &&
            preview.revision == binding.revision && preview.kind == "profile"
    }
}
public struct PetPageConsent: Decodable, Sendable {
    public let version: Int
    public let reference: String?
    public let binding: PetPageBinding?
    public let approved_by_me, allowed: Bool
}
public enum PetPageChoice: Sendable {
    case status
    case propose(PetPageBinding, expectedVersion: Int)
    case approve(PetPageBinding, reference: String)
    case withdraw(reference: String)
    var fields: [String: Any] {
        switch self {
        case .status: ["action": "status"]
        case let .propose(binding, version):
            ["action": "propose", "binding": binding.fields, "expected_version": version]
        case let .approve(binding, reference):
            ["action": "approve", "reference": reference, "binding": binding.fields]
        case let .withdraw(reference): ["action": "withdraw", "reference": reference]
        }
    }
}
public final class PetPageService: ServiceModule {
    public let client: HTTPClient
    public required init(client: HTTPClient) { self.client = client }

    private func root(_ collection: String) -> String {
        "/v1/knowledge/community-maps/collections/" +
            (collection.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? "")
    }
    public func community(_ collection: String) async -> ApiResponse<PetPageCommunity> {
        await client.request(RequestOptions(method: .get, path: root(collection), credential: .none))
    }
    public func mine(_ collection: String, after: String? = nil) async -> ApiResponse<PetPageList> {
        var query = [String: String]()
        query["after"] = after
        return await client.request(RequestOptions(method: .get, path: root(collection) + "/pets/mine",
                                                   query: query, credential: .accessToken))
    }
    public func submit(_ collection: String, area: String, name: String, species: String, story: String,
                       acceptedPolicy: String, key: UUID) async -> ApiResponse<PetPageReceipt> {
        let body: [String: Any] = [
            "kind": "profile", "area_id": area, "visibility": "owner_consent", "submit": true,
            "consent": ["accepted": true, "version": acceptedPolicy], "idempotency_key": key.uuidString,
            "content": ["name": name, "species": species, "story": story]
        ]
        return await client.request(RequestOptions(method: .post, path: root(collection) + "/pets",
                                                   body: body, credential: .accessToken))
    }
    /// With reference, confirm current household access and bind this exact projection.
    public func review(_ collection: String, page: UUID, revision: Int, reference: String? = nil) async -> ApiResponse<PetPageReview> {
        var body: [String: Any] = ["expected_revision": revision]
        body["reference"] = reference
        return await client.request(RequestOptions(method: .post,
            path: root(collection) + "/pets/mine/" + page.uuidString + "/owner-consent",
            body: body, credential: .accessToken))
    }
    public func choose(pet: UUID, _ choice: PetPageChoice) async -> ApiResponse<PetPageConsent> {
        await client.request(RequestOptions(method: .post, path: "/v1/accounts/entities/" + pet.uuidString + "/page-consent",
                                            body: choice.fields, credential: .accessToken))
    }
    public func published(_ collection: String, page: UUID) async -> ApiResponse<PetPageSummary> {
        await client.request(RequestOptions(method: .get, path: root(collection) + "/pets/" + page.uuidString, credential: .none))
    }
}
