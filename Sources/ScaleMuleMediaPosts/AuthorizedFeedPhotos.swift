#if os(iOS)
import SwiftUI

/// An app-owned post and the public rendition it proposes to show.
public struct FeedPhotoReference: Hashable, Sendable {
    public let postID: String
    public let photoID: String
    public init(postID: String, photoID: String) { self.postID = postID; self.photoID = photoID }
}

/// Create one per viewer and feed. Only pass a loader for anonymous public
/// renditions. The server authorizes the exact post and photo for this viewer
/// without consuming a view. Private/purchased media stays on its normal path.
@MainActor
public final class AuthorizedFeedPhotos: ObservableObject {
    public typealias Authorize = @MainActor (FeedPhotoReference) async -> String?
    public typealias Load = @MainActor (String) async -> UIImage?
    // Only a change to the displayed image should invalidate the pager. Keep
    // the independent expiry deadline mutable without republishing the dictionary.
    private final class Frame {
        let image: UIImage
        var expires: ContinuousClock.Instant
        init(image: UIImage, expires: ContinuousClock.Instant) {
            self.image = image
            self.expires = expires
        }
    }
    @Published private var frames = [FeedPhotoReference: Frame]()
    private var work = [FeedPhotoReference: Task<Void, Never>]()
    private let deferred = DeferredFeedRenewal<FeedPhotoReference>()
    private var photoLimit = 3
    private var upcoming = [FeedPhotoReference]()
    private var renewing = Set<FeedPhotoReference>()
    private var current: FeedPhotoReference?
    private var suspended = false
    private var suspendedExpiries = [Task<Void, Never>]()
    private var authorizationAvailable: Bool
    private let renewalCount: Int
    private let lifetime: Duration

    private let now: @MainActor () -> ContinuousClock.Instant
    private let sleepUntil: @MainActor (ContinuousClock.Instant) async -> Void

    public convenience init(authorizationAvailable: Bool = true, lifetime: Duration = .seconds(15), renewalCount: Int = 1) {
        self.init(authorizationAvailable: authorizationAvailable, lifetime: lifetime, renewalCount: renewalCount, now: { .now })
    }

    init(authorizationAvailable: Bool, lifetime: Duration, renewalCount: Int = 1,
         now: @escaping @MainActor () -> ContinuousClock.Instant,
         sleepUntil: @escaping @MainActor (ContinuousClock.Instant) async -> Void = { deadline in
             try? await Task.sleep(until: deadline, clock: .continuous)
         }) {
        self.sleepUntil = sleepUntil
        self.now = now
        self.authorizationAvailable = authorizationAvailable
        self.lifetime = lifetime
        self.renewalCount = min(3, max(1, renewalCount))
    }

    public func enableAuthorization(authorize: @escaping Authorize, load: @escaping Load) {
        guard !authorizationAvailable else { return }
        authorizationAvailable = true
        for task in work.values { task.cancel() }
        work.removeAll()
        prepare(upcoming, limit: photoLimit, neighbors: renewing, authorize: authorize, load: load)
    }

    public func activate(_ ref: FeedPhotoReference?) { current = ref }
    public func image(for ref: FeedPhotoReference) -> UIImage? {
        guard !suspended, let frame = frames[ref], now() < frame.expires else { return nil }
        return frame.image
    }

    public func prepare(_ next: [FeedPhotoReference], authorize: @escaping Authorize, load: @escaping Load) {
        prepare(next, limit: 3, authorize: authorize, load: load)
    }

    func prepare(_ next: [FeedPhotoReference], limit: Int, neighbors: Set<FeedPhotoReference>? = nil,
                 authorize: @escaping Authorize, load: @escaping Load) {
        suspended = false
        var seen = Set<String>()
        photoLimit = min(6, max(1, limit))
        upcoming = Array(next.filter { seen.insert($0.postID).inserted }.prefix(photoLimit))
        renewing = Set(upcoming.prefix(renewalCount))
        if let neighbors { renewing.formIntersection(neighbors) }
        deferred.promote(renewing)
        var wanted = Set(upcoming)
        if let current { wanted.insert(current) }
        for (ref, task) in work where !wanted.contains(ref) {
            task.cancel()
            work[ref] = nil
        }
        if frames.keys.contains(where: { !wanted.contains($0) }) {
            frames = frames.filter { wanted.contains($0.key) }
        }
        for ref in upcoming {
            // Scrolling can resume after expiry before the timer has run.
            if let frame = frames[ref], now() >= frame.expires {
                work.removeValue(forKey: ref)?.cancel()
                frames[ref] = nil
            }
            guard work[ref] == nil else { continue }
            let check = authorizationAvailable
            work[ref] = Task(priority: .utility) {
                defer { if !Task.isCancelled { work[ref] = nil } }
                async let bytes = load(ref.photoID)
                guard check else { _ = await bytes; return }
                let granted = await authorize(ref)
                guard !Task.isCancelled else { return }
                guard granted == ref.photoID else {
                    if frames[ref] != nil { frames[ref] = nil }
                    return
                }
                let expires = now().advanced(by: lifetime)
                guard let image = await bytes, !Task.isCancelled, now() < expires else {
                    if !Task.isCancelled, frames[ref] != nil { frames[ref] = nil }
                    return
                }
                await maintain(image, for: ref, until: expires, authorize: authorize)
            }
        }
    }

    private func expire(_ ref: FeedPhotoReference, at deadline: ContinuousClock.Instant, cancelRenewal: Bool = false) -> Task<Void, Never> {
        Task { [weak self, sleepUntil] in
            await sleepUntil(deadline)
            guard !Task.isCancelled, self?.frames[ref]?.expires == deadline else { return }
            if cancelRenewal { self?.work.removeValue(forKey: ref)?.cancel() }
            self?.frames[ref] = nil
        }
    }

    // Keep the immediate swipe targets authorized while the viewer reads the current post.
    // Expiry runs independently so a stalled or denied check cannot extend a grant.
    private func maintain(_ image: UIImage, for ref: FeedPhotoReference,
                          until firstExpiry: ContinuousClock.Instant, authorize: @escaping Authorize) async {
        let frame = Frame(image: image, expires: firstExpiry)
        frames[ref] = frame
        while !Task.isCancelled {
            let deadline = frame.expires
            let expiry = expire(ref, at: deadline, cancelRenewal: true)
            defer { expiry.cancel() }
            await sleepUntil(deadline - lifetime / 3)
            if !renewing.contains(ref) {
                await deferred.wait(for: ref, until: deadline, sleepUntil: sleepUntil)
            }
            guard !Task.isCancelled else { return }
            guard renewing.contains(ref), now() < deadline, await authorize(ref) == ref.photoID,
                  now() < deadline, frames[ref] === frame else {
                if !Task.isCancelled, frames[ref] === frame { frames[ref] = nil }
                return
            }
            guard !Task.isCancelled else { return }
            frame.expires = now().advanced(by: lifetime)
        }
    }

    /// A foreground tab was covered. Stop all work and keep only the still-authorized
    /// adjacent frames for a quick return. Their original deadlines do not change.
    public func suspend() {
        guard !suspended else { return }
        suspended = true
        var neighbors = Set(upcoming.prefix(2))
        if let current { neighbors.insert(current) }
        stopWork()
        frames = frames.filter { neighbors.contains($0.key) && now() < $0.value.expires }
        // Keep each original deadline even if the tab returns while the
        // active handoff or its replacement request is still pending.
        suspendedExpiries = frames.map { expire($0.key, at: $0.value.expires) }
    }

    public func cancel() {
        stopWork()
        suspended = false
        if !frames.isEmpty { frames.removeAll() }
    }

    private func stopWork() {
        for task in suspendedExpiries { task.cancel() }
        suspendedExpiries.removeAll()
        for task in work.values { task.cancel() }
        work.removeAll()
        upcoming.removeAll()
        renewing.removeAll()
        current = nil
    }
}
#endif
