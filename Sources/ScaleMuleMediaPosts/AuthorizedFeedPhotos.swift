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
    private var upcoming = [FeedPhotoReference]()
    private var current: FeedPhotoReference?
    private var authorizationAvailable: Bool
    private let lifetime: Duration

    private let now: @MainActor () -> ContinuousClock.Instant

    public convenience init(authorizationAvailable: Bool = true, lifetime: Duration = .seconds(15)) {
        self.init(authorizationAvailable: authorizationAvailable, lifetime: lifetime, now: { .now })
    }

    init(authorizationAvailable: Bool, lifetime: Duration, now: @escaping @MainActor () -> ContinuousClock.Instant) {
        self.now = now
        self.authorizationAvailable = authorizationAvailable
        self.lifetime = lifetime
    }

    public func enableAuthorization(authorize: @escaping Authorize, load: @escaping Load) {
        guard !authorizationAvailable else { return }
        authorizationAvailable = true
        for task in work.values { task.cancel() }
        work.removeAll()
        prepare(upcoming, authorize: authorize, load: load)
    }

    public func activate(_ ref: FeedPhotoReference?) { current = ref }
    public func image(for ref: FeedPhotoReference) -> UIImage? {
        guard let frame = frames[ref], now() < frame.expires else { return nil }
        return frame.image
    }

    public func prepare(_ next: [FeedPhotoReference], authorize: @escaping Authorize, load: @escaping Load) {
        var seen = Set<String>()
        upcoming = Array(next.filter { seen.insert($0.postID).inserted }.prefix(3))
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
                guard await authorize(ref) == ref.photoID, !Task.isCancelled else { return }
                let expires = now().advanced(by: lifetime)
                guard let image = await bytes, !Task.isCancelled, now() < expires else { return }
                frames[ref] = Frame(image: image, expires: expires)
                try? await Task.sleep(until: expires, clock: .continuous)
                if !Task.isCancelled { frames[ref] = nil }
            }
        }
    }

    public func cancel() {
        for task in work.values { task.cancel() }
        work.removeAll()
        upcoming.removeAll()
        current = nil
        frames.removeAll()
    }
}
#endif
