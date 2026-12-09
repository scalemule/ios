import Foundation

/// Share a bounded window with one incoming post. Video players have a separate budget.
public struct FeedPreloadPlan {
    public let photos: [MediaPost]
    public let videos: [MediaPost]

    public init(upcoming: [MediaPost], incoming: MediaPost?, allowIncoming: Bool, photoLimit: Int = 4) {
        func choose(video: Bool, limit: Int) -> [MediaPost] {
            var seen = Set<String>()
            let next = upcoming.filter { $0.isVideo == video && seen.insert($0.mediaId).inserted }
            guard allowIncoming, let incoming, incoming.isVideo == video,
                  !next.prefix(limit - 1).contains(where: { $0.mediaId == incoming.mediaId }) else {
                return Array(next.prefix(limit))
            }
            return Array(next.prefix(limit - 1)) + [incoming]
        }
        photos = choose(video: false, limit: min(6, max(1, photoLimit)))
        videos = choose(video: true, limit: 4)
    }
}
