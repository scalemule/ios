import Foundation
import ScaleMuleCore

/// The polls an app has published: read them, and take part.
///
/// Totals are public. An `account` poll takes one answer from each signed-in person, who may
/// change it while the poll is open. Polls are written by the app's staff on its server; that
/// needs the secret key and is not here.
///
/// ```swift
/// let polls = PollsService(app: app)
/// guard case .success(let list) = await polls.list(), let poll = list.first(where: \.votable) else { return }
/// let after = await polls.vote(slug: poll.slug, choiceId: poll.choices[0].id)
/// ```
public final class PollsService: ServiceModule {
    public let client: HTTPClient

    public static let notSignedInCode = "POLLS_NOT_SIGNED_IN"

    public required init(client: HTTPClient) {
        self.client = client
    }

    public convenience init(app: ScaleMuleApp) {
        self.init(client: app.client)
    }

    /// Published polls, open and closed, the last changed first. Needs no account; signed in,
    /// the person's own answers are marked.
    public func list(limit: Int = 20) async -> ApiResponse<[Poll]> {
        await read("/v1/polls/public", query: ["limit": String(min(50, max(1, limit)))])
    }

    public func poll(slug: String) async -> ApiResponse<Poll> { await read("/v1/polls/public/\(Self.segment(slug))") }

    /// Take part, or change the answer while the poll is open. Returns the poll with its new totals.
    public func vote(slug: String, choiceId: String) async -> ApiResponse<Poll> {
        let session = await client.sessionManager.sessionToken
        let access = await client.sessionManager.accessToken
        guard session != nil || access != nil else {
            return .failure(ApiError(code: .unauthorized, message: "Sign in to take part.", statusCode: 401, rawCode: Self.notSignedInCode))
        }
        return await client.request(RequestOptions(
            method: .post, path: "/v1/polls/public/\(Self.segment(slug))/votes", body: ["choice_id": choiceId], credential: .accessToken
        ))
    }

    /// Polls are for everyone: a session that has ended does not stand in the way of reading one.
    private func read<T: Decodable & Sendable>(_ path: String, query: [String: String]? = nil) async -> ApiResponse<T> {
        let first: ApiResponse<T> = await client.request(RequestOptions(method: .get, path: path, query: query, credential: .accessToken))
        guard case .failure(let error) = first, error.statusCode == 401 else { return first }
        return await client.request(RequestOptions(method: .get, path: path, query: query, credential: .none))
    }

    private static let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    private static func segment(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
}

public struct PollChoice: Sendable, Decodable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let votes: Int
}

public struct Poll: Sendable, Decodable, Equatable, Identifiable {
    public let id: String
    public let slug: String
    public let question: String
    public let description: String?
    public let choices: [PollChoice]
    public let totalVotes: Int
    /// Open now, and takes an answer.
    public let votable: Bool
    /// One answer for each signed-in person (otherwise one for each device).
    public let isForAccounts: Bool
    public let closesAt: Date?
    /// What the person answered.
    public let myChoiceId: String?

    public var hasAnswered: Bool { myChoiceId != nil }

    /// A choice's part of all answers, 0 to 1.
    public func share(of choice: PollChoice) -> Double { totalVotes > 0 ? Double(choice.votes) / Double(totalVotes) : 0 }

    private enum CodingKeys: String, CodingKey {
        case id, slug, question, description, choices, votable, ballot
        case totalVotes = "total_votes"
        case closesAt = "closes_at"
        case myChoiceId = "my_choice_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        slug = try c.decode(String.self, forKey: .slug)
        question = try c.decodeIfPresent(String.self, forKey: .question) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description)
        choices = try c.decodeIfPresent([PollChoice].self, forKey: .choices) ?? []
        totalVotes = try c.decodeIfPresent(Int.self, forKey: .totalVotes) ?? 0
        votable = try c.decodeIfPresent(Bool.self, forKey: .votable) ?? false
        isForAccounts = try c.decodeIfPresent(String.self, forKey: .ballot) == "account"
        closesAt = try c.decodeIfPresent(String.self, forKey: .closesAt).flatMap(DateFormatting.parseISO8601)
        myChoiceId = try c.decodeIfPresent(String.self, forKey: .myChoiceId)
    }
}
