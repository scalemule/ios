import ScaleMuleCore

/// An app-selected introduction. A circle offer only opens the host's
/// own creation flow. It never makes either person a member.
public struct SocialWelcome: Sendable, Decodable, Equatable {
    public enum Mode: String, Sendable, Decodable {
        case follow, circle
        case defaultFollow = "default_follow"
    }
    public let revision: String
    public let founderID: String
    public let displayName: String
    public let greeting: String
    public let mode: Mode

    private enum CodingKeys: String, CodingKey {
        case revision, greeting, mode
        case founderID = "founder_id"
        case displayName = "display_name"
    }
}

public struct SocialWelcomeResponse: Sendable, Decodable {
    public let offer: SocialWelcome?
    /// A saved decision. Read follow status to get the current relationship.
    public let accepted: Bool?
}

extension SocialService {
    public func welcome() async -> ApiResponse<SocialWelcomeResponse> {
        await client.request(RequestOptions(method: .get, path: "/v1/social/welcome", credential: .accessToken))
    }

    /// For a disclosed default follow, the server returns an offer only while
    /// the exact relationship it created still needs an undo notice.
    public func startDefaultFollow(_ welcome: SocialWelcome, viewerID: String) async -> ApiResponse<SocialWelcomeResponse> {
        await client.request(RequestOptions(
            method: .post, path: "/v1/social/welcome/start",
            body: ["revision": welcome.revision, "viewer_id": viewerID],
            credential: .accessToken, retryable: false
        ))
    }

    public func respond(to welcome: SocialWelcome, accept: Bool) async -> ApiResponse<SocialWelcomeResponse> {
        await client.request(RequestOptions(
            method: .post, path: "/v1/social/welcome",
            body: ["revision": welcome.revision, "accept": accept],
            credential: .accessToken, retryable: false
        ))
    }
}
