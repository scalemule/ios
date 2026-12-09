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
    private let photos = AuthorizedFeedPhotos(renewalCount: 2)
    private let players: VideoPreloader
    private var photoChanges: AnyCancellable?
    private struct VideoGrant { let id: String; let expires: ContinuousClock.Instant }
    @Published private var grants = [String: VideoGrant]()
    private var checks = [String: Task<Void, Never>]()
    private var upcoming = [String]()
    private var selected: FeedMediaReference?
    private var lastSelection: ContinuousClock.Instant?
    private var rapidSwipes = false
    private var current: String?

    public init(preloader: VideoPreloader? = nil) {
        players = preloader ?? VideoPreloader()
        photoChanges = photos.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    public func activate(_ reference: FeedMediaReference?) {
        if selected != reference {
            let now = ContinuousClock.now
            rapidSwipes = lastSelection.map { now - $0 <= .seconds(1) } ?? false
            lastSelection = reference == nil ? nil : now
            selected = reference
        }
        photos.activate(reference?.photo)
        current = reference?.videoPost
        players.activate(current.flatMap { posterID(for: $0) })
    }

    public func prepare(_ references: [FeedMediaReference], using source: FeedPreparationSource) {
        let photoRefs = references.compactMap(\.photo)
        let device = ProcessInfo.processInfo
        let constrained = device.isLowPowerModeEnabled || device.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        // Cover the first quick swipes while there is still too little history to detect a burst.
        let photoLimit = constrained ? 3 : (rapidSwipes ? 6 : 4)
        photos.prepare(photoRefs, limit: photoLimit, authorize: { ref in
            guard let grant = await source.authorize(ref.postID), grant.videoId == nil else { return nil }
            return grant.photoId
        }, load: source.loadPublicPhoto)
        var seen = Set<String>()
        let videoPosts = references.compactMap(\.videoPost)
        upcoming = Array(videoPosts.filter { seen.insert($0).inserted }.prefix(max(0, players.capacity)))
        var retained = Set(upcoming)
        if let current { retained.insert(current) }
        for code in checks.keys.filter({ !retained.contains($0) }) {
            checks.removeValue(forKey: code)?.cancel()
            grants.removeValue(forKey: code)
        }
        updatePlayers(source.videos)
        for code in upcoming where checks[code] == nil {
            checks[code] = Task { [weak self] in
                defer { if !Task.isCancelled { self?.checks[code] = nil } }
                while !Task.isCancelled {
                    guard let grant = await source.authorize(code), !Task.isCancelled, grant.photoId == nil,
                          let id = grant.videoId, UUID(uuidString: id) != nil else { break }
                    let expires = ContinuousClock.now.advanced(by: .seconds(15))
                    self?.grants[code] = VideoGrant(id: id, expires: expires)
                    self?.updatePlayers(source.videos)
                    // Expire independently if renewing the nearest video stalls.
                    let expiry = Task { [weak self] in
                        try? await Task.sleep(until: expires, clock: .continuous)
                        guard !Task.isCancelled, self?.grants[code]?.expires == expires else { return }
                        self?.removeGrant(code, videos: source.videos)
                    }
                    try? await Task.sleep(until: expires - .seconds(5), clock: .continuous)
                    if self?.upcoming.prefix(2).contains(code) != true {
                        try? await Task.sleep(until: expires, clock: .continuous)
                    }
                    if Task.isCancelled { expiry.cancel(); return }
                    if self?.upcoming.prefix(2).contains(code) != true { expiry.cancel(); break }
                }
                if !Task.isCancelled { self?.removeGrant(code, videos: source.videos) }
            }
        }
    }

    private func removeGrant(_ code: String, videos: VideosService) {
        grants.removeValue(forKey: code)
        updatePlayers(videos)
    }

    private func updatePlayers(_ videos: VideosService) {
        players.activate(current.flatMap { posterID(for: $0) })
        players.preload(upcoming.compactMap { posterID(for: $0) }, videos: videos)
    }

    public func photo(for ref: FeedPhotoReference) -> UIImage? { photos.image(for: ref) }

    public func posterID(for postID: String) -> String? {
        guard let grant = grants[postID], .now < grant.expires else { return nil }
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
        selected = nil
        lastSelection = nil
        rapidSwipes = false
        for task in checks.values { task.cancel() }
        checks.removeAll()
        grants.removeAll()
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
                  prepare: { preparation.prepare($0.compactMap(reference), using: source) }, cancel: preparation.cancel,
                  suspend: preparation.suspend,
                  onNearEnd: onNearEnd, onRefresh: onRefresh, onZoom: onZoom, content: content)
    }
}
#endif
