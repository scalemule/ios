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
    private struct Frame { let image: UIImage; let expires: ContinuousClock.Instant }
    @Published private var frames = [FeedPhotoReference: Frame]()
    private var work = [FeedPhotoReference: Task<Void, Never>]()
    private let deferred = DeferredFeedRenewal<FeedPhotoReference>()
    private var photoLimit = 3
    private var upcoming = [FeedPhotoReference]()
    private var current: FeedPhotoReference?
    private var suspended = false
    private var discardSuspended: Task<Void, Never>?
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
        prepare(upcoming, limit: photoLimit, authorize: authorize, load: load)
    }

    public func activate(_ ref: FeedPhotoReference?) { current = ref }
    public func image(for ref: FeedPhotoReference) -> UIImage? {
        guard !suspended, let frame = frames[ref], now() < frame.expires else { return nil }
        return frame.image
    }

    public func prepare(_ next: [FeedPhotoReference], authorize: @escaping Authorize, load: @escaping Load) {
        prepare(next, limit: 3, authorize: authorize, load: load)
    }

    func prepare(_ next: [FeedPhotoReference], limit: Int, authorize: @escaping Authorize, load: @escaping Load) {
        suspended = false
        discardSuspended?.cancel()
        discardSuspended = nil
        var seen = Set<String>()
        photoLimit = min(6, max(1, limit))
        upcoming = Array(next.filter { seen.insert($0.postID).inserted }.prefix(photoLimit))
        deferred.promote(upcoming.prefix(renewalCount))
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
                guard let image = await bytes, !Task.isCancelled, now() < expires else { return }
                await maintain(image, for: ref, until: expires, authorize: authorize)
            }
        }
    }

    // Keep the immediate swipe targets authorized while the viewer reads the current post.
    // Expiry runs independently so a stalled or denied check cannot extend a grant.
    private func maintain(_ image: UIImage, for ref: FeedPhotoReference,
                          until firstExpiry: ContinuousClock.Instant, authorize: @escaping Authorize) async {
        var expires = firstExpiry
        while !Task.isCancelled {
            frames[ref] = Frame(image: image, expires: expires)
            let deadline = expires
            let expiry = Task { [weak self, sleepUntil] in
                await sleepUntil(deadline)
                guard !Task.isCancelled, self?.frames[ref]?.expires == deadline else { return }
                self?.frames[ref] = nil
            }
            defer { expiry.cancel() }
            await sleepUntil(expires - lifetime / 3)
            if !upcoming.prefix(renewalCount).contains(ref) {
                await deferred.wait(for: ref, until: expires, sleepUntil: sleepUntil)
            }
            guard !Task.isCancelled else { return }
            guard upcoming.prefix(renewalCount).contains(ref), await authorize(ref) == ref.photoID else {
                if !Task.isCancelled { frames[ref] = nil }
                return
            }
            expires = now().advanced(by: lifetime)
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
        guard let deadline = frames.values.map(\.expires).max() else { return }
        discardSuspended = Task { [weak self, sleepUntil] in
            await sleepUntil(deadline)
            guard !Task.isCancelled else { return }
            self?.frames.removeAll()
        }
    }

    public func cancel() {
        stopWork()
        suspended = false
        frames.removeAll()
    }

    private func stopWork() {
        discardSuspended?.cancel()
        discardSuspended = nil
        for task in work.values { task.cancel() }
        work.removeAll()
        upcoming.removeAll()
        current = nil
    }
}
#endif
