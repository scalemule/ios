import Combine
import CoreLocation
import Foundation
import os.log
import ScaleMuleCore
import ScaleMulePhotos
import ScaleMuleSocial
import ScaleMuleVideos
#if os(iOS)
import ScaleMuleLocation
#endif

/// A ready-made model for a photo and video feed of `MediaPost`s: everyone's
/// posts (the app's Social feed), the person's own, or what is nearby
/// (`NearbyFeed`: around where they are, or at one venue).
///
/// - Opens on the first page saved last time (per person, on disk) while
///   the network answers.
/// - Pages on demand; a load replaced by a newer one (another filter) never
///   overwrites it.
/// - Polls for new posts while on screen and offers them as `newItems`, so
///   the page under the person's thumb does not jump.
/// - Likes come from the server (`likedByMe`); a tap shows at once and is
///   undone if the server refuses (409 means it was already liked).
/// - Reported posts and blocked people disappear at once.
///
/// Use the shared SocialFeedScreen, or MediaPostFeedPager for a custom layout.
@MainActor
public final class SocialFeedModel: ObservableObject {
    public enum Filter: String, CaseIterable, Sendable {
        /// Everyone's posts: the app's Social feed.
        case everyone = "all"
        /// Only posts by people the person follows.
        case following
        /// Around where the person is (iOS).
        case nearby
        /// The person's own posts.
        case mine
    }

    /// One venue's posts (tap a post's place).
    public struct Place: Equatable, Sendable {
        public let id: String
        public let name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    /// A problem to show the person (`localizedDescription` is the text).
    public struct FeedError: LocalizedError, Equatable {
        public let message: String
        public init(message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    @Published public private(set) var items: [MediaPost] = []
    @Published public private(set) var isLoading = false
    /// The server has answered once (until then an empty list means "still
    /// loading", not "no posts").
    @Published public private(set) var hasLoaded = false
    @Published public private(set) var isLoadingMore = false
    @Published public private(set) var error: Error?
    @Published public private(set) var paginationError: Error?
    @Published public private(set) var hasMore = true
    /// Posts newer than the top of the list, waiting for `showNewItems()`.
    @Published public private(set) var newItems: [MediaPost] = []
    /// Changing it loads the new filter.
    @Published public var filter: Filter = .everyone {
        didSet { if oldValue != filter { Task { await loadFeed() } } }
    }
    /// The radius "Nearby" searched (Social widens it until it finds enough).
    @Published public private(set) var nearbyRadiusKm: Double?
    /// A distance the person picked; nil lets Social widen by itself.
    @Published public var nearbyRadiusChoiceKm: Double? {
        didSet { if oldValue != nearbyRadiusChoiceKm && filter == .nearby { Task { await loadFeed() } } }
    }
    /// Showing one venue's posts instead of everything nearby.
    @Published public private(set) var place: Place?
    /// Posts the person likes: what Social said at load (`likedByMe`), then their taps.
    @Published public private(set) var likedIds: Set<String> = []
    /// Comment counts that changed since the post was loaded (a comment
    /// written or deleted here), by post id.
    @Published public private(set) var commentCounts: [String: Int] = [:]
    /// Learns from every page which authors the person follows.
    public var follows: FollowStore?

    public let pageSize: Int
    /// Seconds between looks for new posts while polling.
    public var pollInterval: TimeInterval
    /// Saved first pages go here (default: Caches).
    public var cacheDirectory: URL?
    /// The saved first page's file name: "<savedPageName>-<user id>.json".
    public var savedPageName: String
    /// What each "Nearby" problem says.
    public var nearbyProblemMessage: (NearbyProblem) -> String = SocialFeedModel.defaultNearbyMessage

    private let logger = Logger(subsystem: "com.scalemule.ios", category: "SocialFeedModel")
    private var social: SocialService?
    private var currentUserId: String?
    private var hiddenPostIds: Set<String> = []
    private var blockedAuthorIds: Set<String> = []
    private var nextPage = 1
    private var nextCursor: String?
    private var newestCursor: String?
    private var syncAsOf: Int64?
    private var pendingNextCursor: String?
    private var pendingResetsHistory = false
    private var checkingNew = false
    private var loadingFirstPage = false
    private var pollGeneration = 0
    private var pollFailures = 0
    /// Only metadata is retained here; media preparation has a separate small budget.
    public let maximumPendingItems = 60
    /// The latest load; an earlier one still running (another filter) is dropped.
    private var loadGeneration = 0
    private var pollTask: Task<Void, Never>?
    /// Product analytics (post views and actions), set by `attach`.
    public private(set) var analytics: AnalyticsEvents?
    /// A post counts as seen after this long on screen (TikTok/Instagram use about 1 s).
    public var viewThreshold: TimeInterval = 1
    private var activePost: (post: MediaPost, since: Date, position: Int)?
    private var viewedPostIds: Set<String> = []
    private var viewTask: Task<Void, Never>?
    /// Fixed content (previews, UI tests): nothing is loaded.
    private var isFixed = false
    #if os(iOS)
    private var nearby: NearbyFeed?
    private let location: LocationAccess
    #endif

    #if os(iOS)
    public init(
        pageSize: Int = 20,
        pollInterval: TimeInterval = 15,
        savedPageName: String = "feed",
        cacheDirectory: URL? = nil,
        location: LocationAccess = .shared
    ) {
        self.pageSize = min(max(pageSize, 1), 100)
        self.pollInterval = pollInterval
        self.savedPageName = savedPageName
        self.cacheDirectory = cacheDirectory
        self.location = location
    }
    #else
    public init(pageSize: Int = 20, pollInterval: TimeInterval = 15, savedPageName: String = "feed", cacheDirectory: URL? = nil) {
        self.pageSize = min(max(pageSize, 1), 100)
        self.pollInterval = pollInterval
        self.savedPageName = savedPageName
        self.cacheDirectory = cacheDirectory
    }
    #endif

    /// Connect to the signed-in person's services. Shows the saved first
    /// page at once when the list is still empty. `photos` and `videos` are
    /// not used any more (the feed deleted a post's media with them before
    /// Social did it); they stay so existing calls keep compiling.
    public func attach(social: SocialService, photos: PhotosService, videos: VideosService? = nil, currentUserId: String?) {
        self.social = social
        self.currentUserId = currentUserId
        if analytics == nil { analytics = AnalyticsEvents(client: social.client) }
        #if os(iOS)
        nearby = NearbyFeed(social: social, access: location, pageSize: pageSize)
        #endif
        guard !isFixed else { return }
        if items.isEmpty, filter == .everyone { items = visible(fromServer(savedPage())) }
    }

    /// Show these posts and load nothing (previews, UI tests, sample feeds).
    public func showFixed(_ items: [MediaPost], newItems: [MediaPost] = []) {
        isFixed = true
        self.items = items
        self.newItems = newItems
        hasMore = false
        hasLoaded = true
        isLoading = false
    }

    /// Show exactly these posts and load nothing more: a person's posts
    /// opened from their page, or one post opened from the inbox. Likes,
    /// comments counts, reports and blocks work as in a loaded feed (call
    /// `attach` first).
    public func showPosts(_ posts: [MediaPost]) {
        isFixed = true
        items = visible(fromServer(posts))
        newItems = []
        hasMore = false
        hasLoaded = true
        isLoading = false
        error = nil
    }

    // MARK: - Saved first page

    private var savedPageURL: URL? {
        guard let currentUserId else { return nil }
        let name = currentUserId.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let folder = cacheDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return folder.appendingPathComponent("\(savedPageName)-\(name).json")
    }

    /// The first page of everyone's feed as last seen by this person.
    public func savedPage() -> [MediaPost] {
        guard let url = savedPageURL, let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([MediaPost].self, from: data)) ?? []
    }

    private func savePage(_ list: [MediaPost]) {
        guard let url = savedPageURL, let data = try? JSONEncoder().encode(Array(list.prefix(pageSize))) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - Loading

    /// The first page of the current filter.
    public func loadFeed() async {
        if isFixed { return }
        loadGeneration += 1
        let mine = loadGeneration
        loadingFirstPage = true
        defer { if mine == loadGeneration { loadingFirstPage = false } }
        isLoading = items.isEmpty
        error = nil
        paginationError = nil
        do {
            nextPage = 1
            nextCursor = nil
            newestCursor = nil
            syncAsOf = nil
            pendingResetsHistory = false
            pendingNextCursor = nil
            hasMore = true
            let page = try await fetchNext(generation: mine)
            guard mine == loadGeneration else { return }
            items = visible(fromServer(page))
            newItems = []
            if filter == .everyone { savePage(page) }
        } catch {
            guard mine == loadGeneration else { return }
            logger.error("Feed load failed: \(error.localizedDescription, privacy: .public)")
            self.error = error
            // Never show everyone's posts under "Nearby".
            if filter == .nearby { items = [] }
        }
        isLoading = false
        hasLoaded = true
    }

    public func refresh() async {
        await loadFeed()
    }

    /// The next page, appended (posts already shown are skipped).
    public func loadMore() async {
        guard !isFixed, !isLoadingMore, !isLoading, !loadingFirstPage, hasMore else { return }
        isLoadingMore = true
        paginationError = nil
        defer { isLoadingMore = false }
        let mine = loadGeneration
        do {
            let page = try await fetchNext(generation: mine)
            guard mine == loadGeneration else { return }
            let known = Set(items.map(\.id))
            items.append(contentsOf: visible(fromServer(page.filter { !known.contains($0.id) })))
        } catch {
            guard mine == loadGeneration, !Task.isCancelled else { return }
            paginationError = error
            logger.error("Load more failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Put the waiting new posts at the top.
    public func showNewItems() {
        guard !newItems.isEmpty, !loadingFirstPage else { return }
        // An explicit tap may replace history after a burst. Never join two
        // non-contiguous pages and silently skip everything in the gap.
        loadGeneration += 1
        let incoming = visible(fromServer(newItems))
        if pendingResetsHistory {
            items = incoming
            nextCursor = pendingNextCursor
            hasMore = nextCursor != nil
        } else {
            let known = Set(incoming.map(\.id))
            items = incoming + items.filter { !known.contains($0.id) }
        }
        pendingResetsHistory = false
        pendingNextCursor = nil
        newItems = []
        if filter == .everyone { savePage(items) }
    }

    /// Put a post the person just made at the top right away (under
    /// "Nearby", only when it is within the radius shown or at the venue shown).
    public func insertOwnPost(_ post: MediaPost) {
        if filter == .nearby {
            #if os(iOS)
            if let place {
                guard post.placeId == place.id else { return }
            } else {
                guard let here = location.current, let radius = nearbyRadiusKm,
                      let distance = post.distance(from: here), distance <= radius * 1000 else { return }
            }
            #else
            return
            #endif
        }
        items.removeAll { $0.id == post.id }
        newItems.removeAll { $0.id == post.id }
        items.insert(post, at: 0)
    }

    // MARK: - Likes

    public func isLiked(_ post: MediaPost) -> Bool { likedIds.contains(post.id) }

    /// The count to show next to the heart.
    public func likeCount(_ post: MediaPost) -> Int { post.likeCount(liked: isLiked(post)) }

    /// Like or unlike: shown at once, put back if the server refuses
    /// (a 409 means it was already in that state, so it stays).
    public func toggleLike(_ post: MediaPost) async {
        guard let social else { return }
        let wasLiked = likedIds.contains(post.id)
        if wasLiked { likedIds.remove(post.id) } else { likedIds.insert(post.id) }
        let result = wasLiked
            ? await social.unlike(.post, id: post.id)
            : await social.like(.post, id: post.id)
        if case .failure(let apiError) = result, apiError.code != .conflict {
            if wasLiked { likedIds.insert(post.id) } else { likedIds.remove(post.id) }
        }
    }

    // MARK: - Comments

    /// The count to show next to the comment button.
    public func commentCount(_ post: MediaPost) -> Int { commentCounts[post.id] ?? post.comments }

    /// A comment was written (+1) or deleted (-1) under a post.
    public func adjustComments(postId: String, by delta: Int) {
        let current = commentCounts[postId] ?? items.first { $0.id == postId }?.comments ?? 0
        commentCounts[postId] = max(0, current + delta)
    }

    // MARK: - Views and actions (analytics)

    /// Tell the model which post is on screen (call it from `FeedPager`'s
    /// active id). A post seen for `viewThreshold` counts one view in Social
    /// (total and unique viewers per post); leaving it records
    /// `feed.post_view` with how long it was on screen.
    public func setActivePost(_ postId: String?) {
        if let current = activePost {
            let dwell = Date().timeIntervalSince(current.since)
            if dwell >= 0.3 {
                analytics?.emit("feed.post_view", properties(current.post, extra: [
                    "dwell_ms": Int(dwell * 1000),
                    "position": current.position,
                    "counted": viewedPostIds.contains(current.post.id),
                ]))
            }
        }
        viewTask?.cancel()
        viewTask = nil
        guard let postId, let index = items.firstIndex(where: { $0.id == postId }) else {
            activePost = nil
            return
        }
        let post = items[index]
        activePost = (post, Date(), index)
        guard !viewedPostIds.contains(postId), !isFixed, let social else { return }
        let threshold = viewThreshold
        viewTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(threshold * 1_000_000_000))
            guard !Task.isCancelled, let self, self.activePost?.post.id == postId else { return }
            self.viewedPostIds.insert(postId)
            _ = await social.recordView(.post, id: postId)
        }
    }

    /// Record something the person did with a post: `open` (full screen),
    /// `share`, `save`, `like`, `report`... sent as `feed.post_<action>`.
    public func trackAction(_ action: String, _ post: MediaPost, extra: [String: Any?] = [:]) {
        analytics?.emit("feed.post_\(action)", properties(post, extra: extra))
    }

    /// Send waiting analytics now (for example when the app goes to the background).
    public func flushAnalytics() {
        setActivePost(nil)
        Task { await analytics?.flush() }
    }

    private func properties(_ post: MediaPost, extra: [String: Any?]) -> [String: Any?] {
        var values: [String: Any?] = [
            "post_id": post.id,
            "media_id": post.mediaId,
            "media_kind": post.kind.rawValue,
            "is_mine": post.isMine,
            "filter": place == nil ? filter.rawValue : "place",
            "has_location": post.location != nil,
        ]
        for (key, value) in extra { values[key] = value }
        return values
    }

    // MARK: - Hiding, blocking, deleting

    /// Hide a post the person reported.
    public func hideReported(_ post: MediaPost) {
        hiddenPostIds.insert(post.id)
        items = visible(items)
        newItems = visible(newItems)
    }

    /// Hide everything by these people (the person's block list).
    public func setBlockedAuthors(_ ids: Set<String>) {
        blockedAuthorIds = ids
        items = visible(items)
        newItems = visible(newItems)
    }

    /// Hide the author's posts at once, then `perform` the block (for
    /// example `BlockService.block`); if it fails the block is undone (their
    /// posts show again from the next load) and `error` says why.
    public func block(_ post: MediaPost, perform: () async -> ApiResponse<EmptyResponse>) async {
        let previous = blockedAuthorIds
        setBlockedAuthors(previous.union([post.authorId]))
        if case .failure(let apiError) = await perform() {
            setBlockedAuthors(previous)
            error = FeedError(message: apiError.userFacingMessage)
        }
    }

    /// Delete one of the person's own posts. It leaves the feed at once.
    ///
    /// Only the post is deleted here, never its photo or video: Social keeps
    /// the post with its media until `PostDeletion.restorableUntil` so it can
    /// be restored (`RecentlyDeletedModel`), then removes it for good and has
    /// the photo and video deleted in ScaleMule Photos and Video. An app
    /// that keeps deleted posts for 0 days gets the same from Social right
    /// away. A video's copies on this phone (the file kept after posting, a
    /// buffered player, the poster) are dropped now; a restored video is
    /// streamed again.
    ///
    /// Returns Social's answer, or nil when the post could not be deleted:
    /// it stays in the feed and `error` says why. Say "You can restore it
    /// for `daysToRestore()` days" only when that is not nil: where the app
    /// lets only its team restore (`restorableBy`), the post is gone for the
    /// person, so say before asking that a delete cannot be undone.
    @discardableResult
    public func deleteOwnPost(_ post: MediaPost) async -> PostDeletion? {
        guard post.isMine, let social else { return nil }
        switch await social.deletePost(id: post.id) {
        case .success(let deletion):
            removeDeleted(postId: post.id)
            if post.isVideo { VideosService.forgetLocalCopies(of: post.mediaId) }
            return deletion
        case .failure(let apiError):
            logger.error("Post delete failed: \(apiError.message, privacy: .public)")
            error = FeedError(message: apiError.userFacingMessage)
            return nil
        }
    }

    /// Hide one of the person's own posts (`SocialService.hidePost`): it is
    /// gone for everyone, this feed and the person's own page included,
    /// until they show it again (`unhideOwnPost` for an Undo, or
    /// `HiddenPostsModel` for the list). It leaves the feed at once.
    ///
    /// Returns Social's answer, or nil when the post could not be hidden: it
    /// stays in the feed and `error` says why (an app that does not offer
    /// hiding answers with a sentence that says so).
    @discardableResult
    public func hideOwnPost(_ post: MediaPost) async -> PostHiding? {
        guard post.isMine, let social else { return nil }
        switch await social.hidePost(id: post.id) {
        case .success(let hiding):
            removeDeleted(postId: post.id)
            return hiding
        case .failure(let apiError):
            logger.error("Post hide failed: \(apiError.message, privacy: .public)")
            error = FeedError(message: apiError.userFacingMessage)
            return nil
        }
    }

    /// Show a post the person just hid again (an Undo). It returns to its
    /// place in the feed. False when it could not be shown: `error` says
    /// why, and the post stays among the hidden posts.
    @discardableResult
    public func unhideOwnPost(_ post: MediaPost) async -> Bool {
        guard post.isMine, let social else { return false }
        switch await social.unhidePost(id: post.id) {
        case .success(let shown):
            showRestored(MediaPost(post: shown, currentUserId: currentUserId) ?? post)
            return true
        case .failure(let apiError):
            logger.error("Post unhide failed: \(apiError.message, privacy: .public)")
            error = FeedError(message: apiError.userFacingMessage)
            return false
        }
    }

    /// Change what one of the person's own posts shows about where, or take
    /// the place off (`location: nil`). The post is redrawn where it is.
    ///
    /// Returns the post as it now is, or nil when it could not be changed:
    /// `error` says why.
    @discardableResult
    public func setOwnPostLocation(_ post: MediaPost, to location: SharedLocation?) async -> MediaPost? {
        guard post.isMine, let social else { return nil }
        switch await social.setPostLocation(id: post.id, location: location) {
        case .success(let changed):
            guard let updated = MediaPost(post: changed, currentUserId: currentUserId) else { return nil }
            if let index = items.firstIndex(where: { $0.id == post.id }) { items[index] = updated }
            return updated
        case .failure(let apiError):
            logger.error("Post place change failed: \(apiError.message, privacy: .public)")
            error = FeedError(message: apiError.userFacingMessage)
            return nil
        }
    }

    /// A post was deleted or hidden somewhere else in the app (another
    /// screen's model): take it out of this feed. Unlike `hideReported`, a
    /// later `showRestored` or a reload can show it again.
    public func removeDeleted(postId: String) {
        items.removeAll { $0.id == postId }
        newItems.removeAll { $0.id == postId }
        commentCounts[postId] = nil
    }

    /// A hidden post is showing again (`HiddenPostsModel.onUnhidden`) or a
    /// deleted post was restored (`RecentlyDeletedModel.onRestored`): show
    /// it again where it belongs, newest first. Everyone's feed and "mine"
    /// take it when it falls inside what is loaded (or everything is
    /// loaded); an older one arrives with its page. "Following" and
    /// "Nearby" never held it or decide by place, so they are left alone.
    public func showRestored(_ post: MediaPost) {
        hiddenPostIds.remove(post.id)
        guard !isFixed, hasLoaded, post.isMine, filter == .everyone || filter == .mine,
              !items.contains(where: { $0.id == post.id }),
              !blockedAuthorIds.contains(post.authorId) else { return }
        newItems.removeAll { $0.id == post.id }
        let restored = fromServer([post])
        guard let created = post.createdAt else {
            items.insert(contentsOf: restored, at: 0)
            return
        }
        if let index = items.firstIndex(where: { ($0.createdAt ?? .distantPast) <= created }) {
            items.insert(contentsOf: restored, at: index)
        } else if !hasMore {
            items.append(contentsOf: restored)
        }
    }

    /// Hide posts by blocked people and posts the person reported; take the
    /// server's word on which ones the person liked.
    /// Hide posts the person reported and posts by people they blocked.
    private func visible(_ list: [MediaPost]) -> [MediaPost] {
        list.filter { !hiddenPostIds.contains($0.id) && !blockedAuthorIds.contains($0.authorId) }
    }

    /// Posts just read from Social: their liked state is Social's word.
    /// (Only here: re-filtering posts already shown must never undo a
    /// like tapped since they loaded.)
    private func fromServer(_ list: [MediaPost]) -> [MediaPost] {
        for post in list {
            if post.likedByMe { likedIds.insert(post.id) } else { likedIds.remove(post.id) }
            commentCounts[post.id] = nil
        }
        follows?.note(posts: list)
        return list
    }

    // MARK: - New posts

    /// Look for new posts every `pollInterval` seconds until `stopPolling()`.
    public func startPolling() {
        guard pollTask == nil, !isFixed else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.pollInterval, let failures = self?.pollFailures else { return }
                let delay = max(0.01, interval.isFinite ? interval : 15) * pow(2, Double(min(failures, 2))) * Double.random(in: 0.9...1.1)
                try? await Task.sleep(nanoseconds: UInt64(min(delay, 3600) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.checkForNewPosts()
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        pollGeneration += 1
    }

    /// Keep the current post anchored while collecting only newer metadata.
    /// Large bursts become a bounded first page, adopted only on the user's tap.
    public func checkForNewPosts() async {
        guard !isFixed, let social, filter == .everyone || filter == .following,
              !isLoading, !loadingFirstPage, !checkingNew, hasLoaded else { return }
        checkingNew = true
        defer { checkingNew = false }
        let asked = filter, generation = loadGeneration, polling = pollGeneration
        let scope: FeedScope = asked == .following ? .following : .everyone
        func current() -> Bool {
            !Task.isCancelled && asked == filter && generation == loadGeneration && polling == pollGeneration
        }
        let result = await social.feedPage(scope: scope, after: newestCursor, since: syncAsOf, perPage: min(pageSize, maximumPendingItems))
        guard current() else { return }
        var response: SocialFeedPage
        var reset = false
        switch result {
        case .success(let page): response = page
        case .failure(let error) where error.statusCode == 400 && newestCursor != nil:
            // A purged cursor cannot be looked up by Social. Re-anchor quietly;
            // adoption still waits for a tap so playback is not interrupted.
            let fresh = await social.feedPage(scope: scope, perPage: min(pageSize, maximumPendingItems))
            guard current() else { return }
            guard case .success(let page) = fresh else { pollFailures = min(pollFailures + 1, 2); return }
            response = page
            reset = true
        case .failure:
            pollFailures = min(pollFailures + 1, 2)
            return
        }
        // No cursor (an empty feed), a server gap, or a full pending buffer:
        // obtain an older-page cursor for the replacement, not the old history.
        if response.gap || response.posts.count + newItems.count > maximumPendingItems {
            let fresh = await social.feedPage(scope: scope, perPage: min(pageSize, maximumPendingItems))
            guard current() else { return }
            guard case .success(let page) = fresh else { pollFailures = min(pollFailures + 1, 2); return }
            response = page
            reset = true
        }
        pollFailures = 0
        let firstLoad = newestCursor == nil
        if let newest = response.posts.first?.id { newestCursor = newest }
        syncAsOf = response.asOf ?? syncAsOf
        if let removed = response.removed, !removed.isEmpty {
            let ids = Set(removed)
            items.removeAll { ids.contains($0.id) }
            newItems.removeAll { ids.contains($0.id) }
        }
        let mapped = visible(response.posts.compactMap { MediaPost(post: $0, currentUserId: currentUserId) })
        if items.isEmpty && newItems.isEmpty {
            if !mapped.isEmpty { items = fromServer(mapped) }
            if reset || firstLoad {
                nextCursor = response.nextCursor
                hasMore = nextCursor != nil
            }
            if asked == .everyone, !mapped.isEmpty { savePage(items) }
        } else if reset || firstLoad {
            newItems = Array(mapped.prefix(maximumPendingItems))
            pendingResetsHistory = true
            pendingNextCursor = response.nextCursor
        } else {
            let known = Set(items.map(\.id)).union(newItems.map(\.id))
            let fresh = mapped.filter { !known.contains($0.id) }
            if !fresh.isEmpty { newItems = Array((fresh + newItems).prefix(maximumPendingItems)) }
        }
    }

    // MARK: - Nearby

    /// Why "Nearby" shows nothing.
    public enum NearbyProblem: Equatable, Sendable {
        case locationOff
        case locationUnavailable
        case notHere
        case failed(String)
    }

    public nonisolated static func defaultNearbyMessage(_ problem: NearbyProblem) -> String {
        switch problem {
        case .locationOff: return "Turn on location to see photos near you."
        case .locationUnavailable: return "Couldn't find where you are. Try again in a moment."
        case .notHere: return "Nearby shows photos around where you are right now."
        case .failed(let message): return message
        }
    }

    #if os(iOS)
    /// "Nearby" is offered only when location is on (or not asked yet):
    /// location-filtered posts follow where the person really is.
    public var canUseNearby: Bool { location.isOn || location.canAsk }

    public func requestLocationPermission() { location.requestPermission() }

    /// Everything posted at one venue lately.
    public func showPlace(id: String, name: String) {
        location.requestPermission()
        place = Place(id: id, name: name)
        if filter == .nearby { Task { await loadFeed() } } else { filter = .nearby }
    }

    /// Back to everything nearby.
    public func clearPlace() {
        guard place != nil else { return }
        place = nil
        if filter == .nearby { Task { await loadFeed() } }
    }

    private static func problem(_ problem: NearbyFeed.Problem) -> NearbyProblem {
        switch problem {
        case .locationOff: return .locationOff
        case .locationUnavailable: return .locationUnavailable
        case .notHere: return .notHere
        case .failed(let message): return .failed(message)
        }
    }
    #endif

    // MARK: - Fetching

    /// Stops a load that a newer one replaced before it touches the paging state.
    private func stillCurrent(_ generation: Int) throws {
        if generation != loadGeneration { throw CancellationError() }
    }

    private func fetchNext(generation: Int) async throws -> [MediaPost] {
        guard let social else { throw FeedError(message: "Not signed in") }
        let userId = currentUserId
        switch filter {
        case .everyone, .following:
            let first = nextPage == 1
            let scope: FeedScope = filter == .following ? .following : .everyone
            let result = await social.feedPage(scope: scope, before: first ? nil : nextCursor, perPage: pageSize)
            try stillCurrent(generation)
            switch result {
            case .success(let page):
                nextCursor = page.nextCursor
                hasMore = nextCursor != nil
                nextPage += 1
                if first {
                    newestCursor = page.posts.first?.id
                    syncAsOf = page.asOf
                }
                return page.posts.compactMap { MediaPost(post: $0, currentUserId: userId) }
            case .failure(let apiError):
                throw FeedError(message: apiError.userFacingMessage)
            }

        case .mine:
            guard let userId else { throw FeedError(message: "Not signed in") }
            let result = await social.userPosts(userId: userId, page: nextPage, perPage: pageSize)
            try stillCurrent(generation)
            return try page(result).compactMap { MediaPost(post: $0, currentUserId: userId) }

        case .nearby:
            #if os(iOS)
            guard let nearby else { throw FeedError(message: "Not signed in") }
            if nextPage == 1 {
                nearby.fixedRadiusKm = nearbyRadiusChoiceKm
                await nearby.load(place.map { .place(id: $0.id, name: $0.name) } ?? .around)
            } else {
                await nearby.loadMore()
            }
            try stillCurrent(generation)
            nextPage += 1
            nearbyRadiusKm = place == nil ? nearby.radiusKm : nil
            if let problem = nearby.problem {
                hasMore = false
                throw FeedError(message: nearbyProblemMessage(Self.problem(problem)))
            }
            hasMore = nearby.hasMore
            return nearby.posts.compactMap { MediaPost(post: $0.post, currentUserId: userId) }
            #else
            hasMore = false
            throw FeedError(message: nearbyProblemMessage(.locationUnavailable))
            #endif
        }
    }

    /// Unwraps one page and advances the page counter.
    private func page(_ result: ApiResponse<[SocialPost]>) throws -> [SocialPost] {
        switch result {
        case .success(let posts):
            hasMore = !posts.isEmpty && posts.count >= pageSize
            nextPage += 1
            return posts
        case .failure(let apiError):
            throw FeedError(message: apiError.userFacingMessage)
        }
    }
}
