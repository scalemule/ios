import Foundation
import ScaleMuleCore
import ScaleMuleStorage

/// Contests: recurring public votes that people enter themselves, such as a
/// "Pet of the Month".
///
/// An app runs a contest in rounds (a month or a week; for everyone, or one
/// per area). A signed-in person enters something they look after with one
/// photo and gets a link to share. Signed-in people vote, a set number of
/// times a day. Reading needs no account; entering and voting do.
///
/// ```swift
/// let contests = ContestsService(app: app)
/// guard case .success(let page) = await contests.current("pet-of-the-month") else { return }
/// page.entries                    // ranked, most votes first
/// page.voter.votesLeftToday       // 0 when no one is signed in
///
/// // Enter: upload the photo, then name it in the entry.
/// guard case .success(let fileId) = await contests.uploadEntryPhoto(jpeg, filename: "biscuit.jpg") else { return }
/// let draft = ContestEntryDraft(entityId: pet.id, name: pet.name, caption: "Loves the windowsill", photoFileId: fileId)
/// let entered = await contests.enter("pet-of-the-month", draft, acceptingRulesVersion: page.contest.rulesVersion)
///
/// // Vote
/// switch await contests.vote(entryId: entry.id) {
/// case .success(let voted): show(voted.entry.votes, voted.voter.votesLeftToday)
/// case .failure(let error):
///     if case .dailyVoteUsed(let message) = ContestError(error) { show(message) }
/// }
/// ```
///
/// A refusal carries a stable `rawCode` (see `ContestError`) and a `message`
/// that can be shown as is.
public final class ContestsService: ServiceModule {
    public let client: HTTPClient
    private let storage: StorageService

    /// The `rawCode` of the error this module makes itself when a call that
    /// needs an account is made with no one signed in.
    public static let notSignedInCode = "CONTEST_NOT_SIGNED_IN"

    public required convenience init(client: HTTPClient) {
        self.init(client: client, storage: StorageService(client: client))
    }

    public convenience init(app: ScaleMuleApp) {
        self.init(client: app.client)
    }

    init(client: HTTPClient, storage: StorageService) {
        self.client = client
        self.storage = storage
    }

    // MARK: - Read

    /// The round now, ranked. For a contest by area pass the person's area;
    /// `areaName` is shown until the round has an entry of its own.
    ///
    /// Needs no account. When someone is signed in the page also has their
    /// own entries (`mine`) and the votes they have left today.
    ///
    /// A page holds 100 entries at most (50 when `limit` is nil). For the
    /// next page of a long round pass `offset`: ranks carry on from it.
    public func current(
        _ slug: String,
        areaKey: String? = nil,
        areaName: String? = nil,
        limit: Int? = nil,
        offset: Int? = nil
    ) async -> ApiResponse<ContestRoundPage> {
        var query: [String: String] = [:]
        if let areaKey, !areaKey.isEmpty { query["area_key"] = areaKey }
        if let areaName, !areaName.isEmpty { query["area_name"] = areaName }
        if let limit { query["limit"] = String(limit) }
        if let offset, offset > 0 { query["offset"] = String(offset) }
        return await read("/v1/contests/public/\(Self.segment(slug))/current", query: query)
    }

    /// The last finished round with its winner, or nil when none has finished.
    public func latestResult(_ slug: String, areaKey: String? = nil) async -> ApiResponse<ContestResult?> {
        var query: [String: String] = [:]
        if let areaKey, !areaKey.isEmpty { query["area_key"] = areaKey }
        let answer: ApiResponse<LatestResult> = await read(
            "/v1/contests/public/\(Self.segment(slug))/results/latest",
            query: query
        )
        switch answer {
        case .success(let latest): return .success(latest.result)
        case .failure(let error): return .failure(error)
        }
    }

    /// One entry by the code in its link (see `shareCode(from:)`).
    public func entry(code: String) async -> ApiResponse<ContestEntryPage> {
        await read("/v1/contests/public/entries/\(Self.segment(code.lowercased()))", query: [:])
    }

    // MARK: - Enter

    /// Upload the photo for an entry. Returns the id to put in the draft.
    ///
    /// The photo is public: it is checked for unsafe content and shown only
    /// once the check has passed. Send a JPEG, PNG or WebP of the photo as
    /// the person chose it; the sizes people see are made by Photos.
    public func uploadEntryPhoto(
        _ data: Data,
        filename: String,
        mimeType: String = "image/jpeg",
        onProgress: (@Sendable (UploadProgress) -> Void)? = nil
    ) async -> ApiResponse<String> {
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        let options = UploadOptions(
            filename: filename,
            contentType: mimeType,
            visibility: .anonymousVisible,
            compression: .off,
            resume: false,
            onProgress: onProgress
        )
        switch await storage.upload(data, options: options) {
        case .failure(let error):
            return .failure(error)
        case .success(let file):
            if let visibility = file.visibility, visibility != .anonymousVisible {
                return .failure(ApiError(
                    code: .internalError,
                    message: "Storage returned visibility \(visibility.rawValue) for a public upload.",
                    rawCode: "visibility_violation"
                ))
            }
            return .success(file.id)
        }
    }

    /// Enter the round now. `acceptingRulesVersion` is the `rulesVersion` of
    /// the rules the person was shown and accepted; the entry is refused when
    /// the contest's rules have changed since (show the new ones and ask again).
    ///
    /// The answer is the round with the new entry in `mine`. Its photo may
    /// still be `pending` for a few seconds; it joins `entries` when Photos
    /// has finished. Entering again with another photo replaces a refused one.
    public func enter(
        _ slug: String,
        _ draft: ContestEntryDraft,
        acceptingRulesVersion: String
    ) async -> ApiResponse<ContestRoundPage> {
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        var body: [String: Any] = [
            "entity_id": draft.entityId,
            "name": draft.name,
            "photo_file_id": draft.photoFileId,
            "rules_accepted": true,
            "rules_version": acceptingRulesVersion,
        ]
        if let detail = draft.detail, !detail.isEmpty { body["detail"] = detail }
        if let caption = draft.caption, !caption.isEmpty { body["caption"] = caption }
        if let areaKey = draft.areaKey, !areaKey.isEmpty { body["area_key"] = areaKey }
        if let areaName = draft.areaName, !areaName.isEmpty { body["area_name"] = areaName }
        return await client.request(RequestOptions(
            method: .post,
            path: "/v1/contests/public/\(Self.segment(slug))/entries",
            body: body,
            credential: .accessToken
        ))
    }

    /// Take one of the person's own entries out of the round. Entering the
    /// same one again later brings it back with the votes it had.
    public func withdraw(entryId: String) async -> ApiResponse<EmptyResponse> {
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        return await client.requestVoid(RequestOptions(
            method: .post,
            path: "/v1/contests/public/entries/\(Self.segment(entryId))/withdraw",
            body: [:],
            credential: .accessToken
        ))
    }

    // MARK: - Vote

    /// Vote for an entry. The answer has the entry's new count and place and
    /// what the person has left today.
    public func vote(entryId: String) async -> ApiResponse<ContestEntryPage> {
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        return await client.request(RequestOptions(
            method: .post,
            path: "/v1/contests/public/entries/\(Self.segment(entryId))/votes",
            body: ["channel": "app"],
            credential: .accessToken,
            // A vote that reached the server must not be sent a second time.
            retryable: false
        ))
    }

    // MARK: - Links

    private static let codeAlphabet = Set("abcdefghjkmnpqrstuvwxyz23456789")

    /// The entry code in a shared link (`https://example.com/pet-of-the-month/k7m2pq9xwz`):
    /// its last path part, when that is a code. Nil for any other link.
    public static func shareCode(from url: URL) -> String? {
        let last = url.pathComponents.last?.lowercased() ?? ""
        return isShareCode(last) ? last : nil
    }

    public static func isShareCode(_ text: String) -> Bool {
        text.count == 10 && text.allSatisfy { codeAlphabet.contains($0) }
    }

    // MARK: - Internals

    private struct LatestResult: Decodable, Sendable {
        let result: ContestResult?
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

    /// A read anyone may make. The session is sent when there is one, so the
    /// answer can say what is the person's own; when the session has ended
    /// the read is made again without it rather than failing.
    private func read<T: Decodable & Sendable>(_ path: String, query: [String: String]) async -> ApiResponse<T> {
        let asked = query.isEmpty ? nil : query
        let first: ApiResponse<T> = await client.request(RequestOptions(
            method: .get, path: path, query: asked, credential: .accessToken
        ))
        if case .failure(let error) = first, error.statusCode == 401 {
            return await client.request(RequestOptions(method: .get, path: path, query: asked, credential: .none))
        }
        return first
    }

    private static let segmentAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))

    static func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? ""
    }
}
