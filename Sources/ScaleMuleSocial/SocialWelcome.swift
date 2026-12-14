import ScaleMuleCore

/// An app-selected introduction. A circle offer only opens the host's
/// own creation flow. It never makes either person a member.
public struct SocialWelcome: Sendable, Decodable, Equatable {
    public enum Mode: String, Sendable, Decodable { case follow, circle }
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
    /// The original choice on replay. This is not current follow status.
    public let accepted: Bool?
}

extension SocialService {
    public func welcome() async -> ApiResponse<SocialWelcomeResponse> {
        await client.request(RequestOptions(method: .get, path: "/v1/social/welcome", credential: .accessToken))
    }

    public func respond(to welcome: SocialWelcome, accept: Bool) async -> ApiResponse<SocialWelcomeResponse> {
        await client.request(RequestOptions(
            method: .post, path: "/v1/social/welcome",
            body: ["revision": welcome.revision, "accept": accept],
            credential: .accessToken, retryable: false
        ))
    }
}
