import Foundation
import ScaleMuleCore

/// Engagement: what a person or their pet has done in an app and what they
/// have earned for it.
///
/// An app's staff decide what counts: stamps and how each is earned, a weekly
/// streak, three picks a week, short quizzes, and a collection of saved
/// things. Each part is off until the app switches it on; `summary()` says
/// which are on.
///
/// Nothing here says "this happened". A quiz is finished by answering its
/// questions, a thing is saved by saving it, and what people do elsewhere in
/// the app (a vote, a shared photo) is reported by the service that did it.
///
/// ```swift
/// let engagement = EngagementService(app: app)
/// guard case .success(let home) = await engagement.summary(entityIds: pets.map(\.id)) else { return }
/// home.streak?.current                 // weeks in a row
/// home.stamp("welcome")?.steps         // first steps and which are done
/// home.picks?.picks                    // this week's three
/// if !home.newStamps.isEmpty {
///     celebrate(home.newStamps)
///     _ = await engagement.markSeen(home.newStamps)
/// }
///
/// // A quiz, one question at a time
/// guard case .success(let quiz) = await engagement.quiz(id: pick.refId) else { return }
/// if let question = quiz.next,
///    case .success(let answer) = await engagement.answer(quizId: quiz.id, position: question.position, choice: 1) {
///     show(answer.correct, answer.explanation, answer.newStamps)
///     // read the quiz again for the next question
/// }
///
/// // Save a place
/// _ = await engagement.save(kind: "place", refId: place.id)
/// ```
///
/// A refusal carries a stable `rawCode` (see `EngagementError`) and a
/// `message` that can be shown as is.
public final class EngagementService: ServiceModule {
    public let client: HTTPClient

    /// The `rawCode` of the error this module makes itself when a call that
    /// needs an account is made with no one signed in.
    public static let notSignedInCode = "ENGAGEMENT_NOT_SIGNED_IN"

    /// The most entities one summary may ask about.
    public static let maxEntitiesPerSummary = 10

    public required init(client: HTTPClient) {
        self.client = client
    }

    public convenience init(app: ScaleMuleApp) {
        self.init(client: app.client)
    }

    /// Reload on each account change. Native access is read-only.
    public func giftHistory() async -> ApiResponse<GiftHistory> {
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        return await client.request(RequestOptions(
            method: .post, path: "/v1/engagement/me/gifts",
            body: ["action": "history"], credential: .accessToken
        ))
    }

    // MARK: - Summary

    /// The person's streak, stamps, this week's picks and what is switched
    /// on, in one read. Pass the ids of the pets the person looks after to
    /// also get their stamps nobody has been shown yet (in `newStamps`); ids
    /// past the first ten are left out.
    public func summary(entityIds: [String] = []) async -> ApiResponse<EngagementSummary> {
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        var seen = Set<String>()
        let ids = entityIds.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(Self.maxEntitiesPerSummary)
        let query = ids.isEmpty ? nil : ["entities": ids.joined(separator: ",")]
        return await client.request(RequestOptions(
            method: .get, path: "/v1/engagement/me", query: query, credential: .accessToken
        ))
    }

    // MARK: - Stamps

    /// The person's own shelf: every stamp they can earn, and those they hold.
    public func stamps() async -> ApiResponse<[EngagementStamp]> {
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        let answer: ApiResponse<Shelf> = await client.request(RequestOptions(
            method: .get, path: "/v1/engagement/me/stamps", credential: .accessToken
        ))
        return answer.map(\.stamps)
    }

    /// The shelf of a pet (or other shared entity) the person looks after.
    public func stamps(entityId: String) async -> ApiResponse<[EngagementStamp]> {
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        let answer: ApiResponse<Shelf> = await client.request(RequestOptions(
            method: .get,
            path: "/v1/engagement/entities/\(Self.segment(entityId))/stamps",
            credential: .accessToken
        ))
        return answer.map(\.stamps)
    }

    /// Say that these stamps have been shown, so they are not announced again.
    /// Returns how many were marked. Stamps without an award are passed over.
    @discardableResult
    public func markSeen(_ stamps: [EngagementStamp]) async -> ApiResponse<Int> {
        await markSeen(awardIds: stamps.compactMap(\.awardId))
    }

    @discardableResult
    public func markSeen(awardIds: [String]) async -> ApiResponse<Int> {
        let ids = awardIds.filter { !$0.isEmpty }
        guard !ids.isEmpty else { return .success(0) }
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        // The service takes fifty at a time.
        var marked = 0
        var start = 0
        while start < ids.count {
            let part = Array(ids[start..<min(start + 50, ids.count)])
            let answer: ApiResponse<Marked> = await client.request(RequestOptions(
                method: .post,
                path: "/v1/engagement/stamps/seen",
                body: ["award_ids": part],
                credential: .accessToken
            ))
            switch answer {
            case .success(let done): marked += done.marked
            case .failure(let error): return .failure(error)
            }
            start += 50
        }
        return .success(marked)
    }

    // MARK: - Streak

    /// The person's weekly streak, or nil when the app has none.
    public func streak() async -> ApiResponse<EngagementStreak?> {
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        let answer: ApiResponse<StreakAnswer> = await client.request(RequestOptions(
            method: .get, path: "/v1/engagement/me/streak", credential: .accessToken
        ))
        return answer.map(\.streak)
    }

    // MARK: - What is switched on

    /// Which parts the app has switched on. Needs no account, so an app can
    /// show the way in (a Save button, the week's picks) to someone who has
    /// not signed in yet. A signed-in caller gets the same in `summary()`.
    public func switches() async -> ApiResponse<EngagementSwitches> {
        let answer: ApiResponse<SwitchesAnswer> = await client.request(RequestOptions(
            method: .get, path: "/v1/engagement/switches", credential: .none
        ))
        return answer.map(\.switches)
    }

    // MARK: - Weekly picks

    /// This week's picks, or nil when the week has none. Needs no account;
    /// when someone is signed in, the ones they have done are marked.
    public func picks() async -> ApiResponse<EngagementPicks?> {
        let path = "/v1/engagement/picks/current"
        let first: ApiResponse<PicksAnswer> = await client.request(RequestOptions(
            method: .get, path: path, credential: .accessToken
        ))
        if case .failure(let error) = first, error.statusCode == 401 {
            // The session has ended: the picks themselves are for everyone.
            let again: ApiResponse<PicksAnswer> = await client.request(RequestOptions(
                method: .get, path: path, credential: .none
            ))
            return again.map(\.picks)
        }
        return first.map(\.picks)
    }

    // MARK: - Quizzes

    /// A quiz with what the person has answered so far. The right answer of a
    /// question is present only once they have answered it.
    public func quiz(id: String) async -> ApiResponse<EngagementQuiz> {
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        return await client.request(RequestOptions(
            method: .get, path: "/v1/engagement/quizzes/\(Self.segment(id))", credential: .accessToken
        ))
    }

    /// Answer a question (`position` from 1, `choice` from 0). Questions are
    /// answered in order and an answer is final: sending an answered question
    /// again returns what was stored for it.
    public func answer(quizId: String, position: Int, choice: Int) async -> ApiResponse<EngagementAnswer> {
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        return await client.request(RequestOptions(
            method: .post,
            path: "/v1/engagement/quizzes/\(Self.segment(quizId))/answers",
            body: ["position": position, "choice": choice],
            credential: .accessToken
        ))
    }

    // MARK: - Collection

    /// What the person has saved, newest first. `kind` narrows the list
    /// (`place`, `rescue`, `event`); the counts always cover every kind.
    public func collection(kind: String? = nil) async -> ApiResponse<EngagementCollection> {
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        let query = (kind?.isEmpty == false) ? ["kind": kind ?? ""] : nil
        return await client.request(RequestOptions(
            method: .get, path: "/v1/engagement/me/collection", query: query, credential: .accessToken
        ))
    }

    /// Save something. `kind` is lower-case letters, digits, `.`, `_` or `-`;
    /// `refId` is the thing's id where it lives: up to 128 characters without
    /// spaces or `/ \ ? # %`. Saving it again changes nothing.
    public func save(kind: String, refId: String) async -> ApiResponse<EngagementSaveResult> {
        await setSaved(kind: kind, refId: refId, method: .put)
    }

    /// Take something out of the collection. What saving it counted for is
    /// taken back too.
    public func remove(kind: String, refId: String) async -> ApiResponse<EngagementSaveResult> {
        await setSaved(kind: kind, refId: refId, method: .delete)
    }

    // MARK: - Internals

    private struct Shelf: Decodable, Sendable {
        let stamps: [EngagementStamp]
    }

    private struct Marked: Decodable, Sendable {
        let marked: Int
    }

    private struct StreakAnswer: Decodable, Sendable {
        let streak: EngagementStreak?
    }

    private struct SwitchesAnswer: Decodable, Sendable {
        let switches: EngagementSwitches
    }

    private struct PicksAnswer: Decodable, Sendable {
        let picks: EngagementPicks?
    }

    private func setSaved(kind: String, refId: String, method: HTTPMethod) async -> ApiResponse<EngagementSaveResult> {
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        guard Self.isKind(kind), Self.isReference(refId) else {
            return .failure(ApiError(
                code: .validationError,
                message: "This cannot be saved.",
                statusCode: 400,
                rawCode: "INVALID_FORMAT"
            ))
        }
        return await client.request(RequestOptions(
            method: method,
            // Both were checked just above and go in as they are: the client encodes a path
            // once, so encoding here as well would store a different reference.
            path: "/v1/engagement/me/collection/\(kind)/\(refId)",
            body: method == .put ? [:] : nil,
            credential: .accessToken
        ))
    }

    private static let notSignedIn = ApiError(
        code: .unauthorized,
        message: "Sign in to do this.",
        statusCode: 401,
        rawCode: notSignedInCode
    )

    private func isSignedIn() async -> Bool {
        let session = await client.sessionManager.sessionToken
        let access = await client.sessionManager.accessToken
        return session != nil || access != nil
    }

    private static let kindAllowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._-")

    static func isKind(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 32 && text != "." && text != ".." && text.allSatisfy { kindAllowed.contains($0) }
    }

    private static let notInReference = CharacterSet.whitespacesAndNewlines
        .union(.controlCharacters)
        .union(CharacterSet(charactersIn: "/\\?#%"))

    /// 1 to 128 characters (in any script, counted as the service counts them:
    /// Unicode scalars) with no white space, control characters or characters
    /// that mean something in an address (`/ \ ? # %`): the reference travels
    /// as one part of a path.
    static func isReference(_ text: String) -> Bool {
        guard !text.isEmpty, text.unicodeScalars.count <= 128, text != ".", text != ".." else { return false }
        return !text.unicodeScalars.contains { notInReference.contains($0) }
    }

    private static let segmentAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))

    /// One path part, percent-encoded.
    static func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? ""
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
