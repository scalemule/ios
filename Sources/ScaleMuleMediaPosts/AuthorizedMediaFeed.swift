#if os(iOS)
import Combine
import SwiftUI
import ScaleMuleVideos

/// A hint from the feed's listing. It does not grant access to a post.
public enum FeedMediaReference: Equatable, Sendable {
    case photo(FeedPhotoReference)
    case video(postID: String)

    var photo: FeedPhotoReference? {
        if case .photo(let ref) = self { return ref }
        return nil
    }

    var videoPost: String? {
        if case .video(let postID) = self { return postID }
        return nil
    }
}

/// One read-only decision from the app's server. Missing or ambiguous IDs deny preparation.
public struct FeedMediaGrant: Decodable, Sendable {
    public let photoId: String?
    public let videoId: String?

    public init(photoId: String? = nil, videoId: String? = nil) {
        self.photoId = photoId
        self.videoId = videoId
    }
}

/// The loader may request only anonymous public renditions. Viewing a post or spending
/// an entitlement belongs to the selected cell, never to these callbacks.
public struct FeedPreparationSource {
    public let authorize: @MainActor (String) async -> FeedMediaGrant?
    public let loadPublicPhoto: AuthorizedFeedPhotos.Load
    public let videos: VideosService

    public init(videos: VideosService, authorize: @escaping @MainActor (String) async -> FeedMediaGrant?,
                loadPublicPhoto: @escaping AuthorizedFeedPhotos.Load) {
        self.videos = videos
        self.authorize = authorize
        self.loadPublicPhoto = loadPublicPhoto
    }
}

/// One window per viewer and screen. Pass it to MediaFeedPager so selection, lookahead,
/// backgrounding and decoder handoff all share the same lifetime.
@MainActor
public final class AuthorizedMediaFeed: ObservableObject {
    @Published public var isVisible = false
    private let photos: AuthorizedFeedPhotos
    private let players: VideoPreloader
    private var photoChanges: AnyCancellable?
    private final class VideoGrant {
        let id: String
        var expires: ContinuousClock.Instant
        init(id: String, expires: ContinuousClock.Instant) {
            self.id = id
            self.expires = expires
        }
    }
    @Published private var grants = [String: VideoGrant]()
    private var checks = [String: Task<Void, Never>]()
    private let deferred = DeferredFeedRenewal<String>()
    private var upcoming = [String]()
    private var renewing = Set<String>()
    private let now: @MainActor () -> ContinuousClock.Instant
    private let sleepUntil: @MainActor (ContinuousClock.Instant) async -> Void
    private var lookahead = FeedPhotoLookahead<FeedMediaReference>()
    private var current: String?

    public convenience init(preloader: VideoPreloader? = nil) {
        self.init(preloader: preloader, now: { .now }, sleepUntil: { deadline in
            try? await Task.sleep(until: deadline, clock: .continuous)
        })
    }

    init(preloader: VideoPreloader?, now: @escaping @MainActor () -> ContinuousClock.Instant,
         sleepUntil: @escaping @MainActor (ContinuousClock.Instant) async -> Void) {
        self.now = now
        self.sleepUntil = sleepUntil
        photos = AuthorizedFeedPhotos(authorizationAvailable: true, lifetime: .seconds(15),
                                      renewalCount: 2, now: now, sleepUntil: sleepUntil)
        players = preloader ?? VideoPreloader()
        photoChanges = photos.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    public func activate(_ reference: FeedMediaReference?) {
        lookahead.activate(reference)
        photos.activate(reference?.photo)
        current = reference?.videoPost
        players.activate(current.flatMap { posterID(for: $0) })
    }

    public func prepare(_ references: [FeedMediaReference], using source: FeedPreparationSource) {
        preparePage(references, using: source)
    }

    // Keep nil slots in the pager. Skipping an unpreparable item must not turn
    // a distant video into an adjacent one or expand the shared travel window.
    func preparePage(_ references: [FeedMediaReference?], using source: FeedPreparationSource,
                     budget override: FeedPreparationBudget? = nil) {
        let budget = override ?? lookahead.budget()
        let page = references.prefix(budget.distance)
        let neighbors = page.prefix(budget.renewals)
        photos.prepare(page.compactMap { $0?.photo }, limit: budget.distance,
                       neighbors: Set(neighbors.compactMap { $0?.photo }), authorize: { ref in
            guard let grant = await source.authorize(ref.postID), grant.videoId == nil else { return nil }
            return grant.photoId
        }, load: source.loadPublicPhoto)
        var seen = Set<String>()
        let videoPosts = page.compactMap { $0?.videoPost }
        let capacity = max(0, min(players.capacity, budget.videos))
        upcoming = Array(videoPosts.filter { seen.insert($0).inserted }.prefix(capacity))
        renewing = Set(neighbors.compactMap { $0?.videoPost }).intersection(upcoming)
        deferred.promote(renewing)
        var retained = Set(upcoming)
        if let current { retained.insert(current) }
        for code in checks.keys.filter({ !retained.contains($0) }) {
            checks.removeValue(forKey: code)?.cancel()
            if grants[code] != nil { grants.removeValue(forKey: code) }
        }
        updatePlayers(source.videos)
        for code in upcoming where checks[code] == nil {
            checks[code] = Task(priority: .utility) { [weak self, now, sleepUntil] in
                var expiry: Task<Void, Never>?
                defer {
                    expiry?.cancel()
                    if !Task.isCancelled {
                        self?.checks[code] = nil
                        self?.removeGrant(code, videos: source.videos)
                    }
                }
                var previous: VideoGrant?
                while !Task.isCancelled {
                    guard let grant = await source.authorize(code), !Task.isCancelled, grant.photoId == nil,
                          let id = grant.videoId, UUID(uuidString: id) != nil else { return }
                    let received = now()
                    let expires = received.advanced(by: .seconds(15))
                    if let previous {
                        // Unchanged grants update the clock only. A late or changed
                        // decision cannot revive an expired player or poster.
                        guard previous.id == id, received < previous.expires,
                              self?.grants[code] === previous else { return }
                        previous.expires = expires
                    } else {
                        previous = VideoGrant(id: id, expires: expires)
                        self?.grants[code] = previous
                        self?.updatePlayers(source.videos)
                    }
                    expiry?.cancel()
                    expiry = Task { [weak self] in
                        await sleepUntil(expires)
                        guard !Task.isCancelled, self?.grants[code]?.expires == expires else { return }
                        self?.checks.removeValue(forKey: code)?.cancel()
                        self?.removeGrant(code, videos: source.videos)
                    }
                    await sleepUntil(expires - .seconds(5))
                    if self?.renewing.contains(code) != true {
                        await self?.deferred.wait(for: code, until: expires, sleepUntil: sleepUntil)
                    }
                    guard !Task.isCancelled, self?.renewing.contains(code) == true, now() < expires else { return }
                }
            }
        }
    }

    private func removeGrant(_ code: String, videos: VideosService) {
        guard grants[code] != nil else { return }
        grants.removeValue(forKey: code)
        updatePlayers(videos)
    }

    private func updatePlayers(_ videos: VideosService) {
        players.activate(current.flatMap { posterID(for: $0) })
        players.preload(upcoming.compactMap { posterID(for: $0) }, videos: videos)
    }

    public func photo(for ref: FeedPhotoReference) -> UIImage? { photos.image(for: ref) }

    public func posterID(for postID: String) -> String? {
        guard let grant = grants[postID], now() < grant.expires else { return nil }
        return grant.id
    }

    /// Only call after the visible post has independently authorized this exact video ID.
    public func player(for videoID: String) async -> LoopingPlayer? { await players.acquire(videoID) }

    public func suspend() {
        photos.suspend()
        clearVideos()
    }

    public func cancel() {
        photos.cancel()
        clearVideos()
    }

    private func clearVideos() {
        lookahead = FeedPhotoLookahead()
        for task in checks.values { task.cancel() }
        checks.removeAll()
        if !grants.isEmpty { grants.removeAll() }
        renewing.removeAll()
        current = nil
        upcoming.removeAll()
        players.clear()
    }
}

public extension MediaFeedPager {
    init(items: [Item], activeID: Binding<Item.ID?>, isVisible: Bool = true,
         preparationRevision: String? = nil, maximumZoom: CGFloat = 4,
         preparation: AuthorizedMediaFeed, source: FeedPreparationSource,
         reference: @escaping (Item) -> FeedMediaReference?,
         onNearEnd: @escaping () -> Void = {}, onRefresh: (() async -> Void)? = nil,
         onZoom: @escaping (Item) -> Void = { _ in },
         @ViewBuilder content: @escaping (Item, Bool) -> Content) {
        self.init(items: items, activeID: activeID, isVisible: isVisible, preparationRevision: preparationRevision,
                  maximumZoom: maximumZoom, lookaheadPolicy: .directionOfTravel, activate: { preparation.activate($0.flatMap(reference)) },
                  prepare: { preparation.preparePage($0.map(reference), using: source) }, cancel: preparation.cancel,
                  suspend: preparation.suspend,
                  onNearEnd: onNearEnd, onRefresh: onRefresh, onZoom: onZoom, content: content)
    }
}
#endif
