#if os(iOS)
import SwiftUI
import ScaleMulePhotos
import ScaleMuleVideos

/// A full-screen media cell with photo panning, video posters, captions, mute,
/// and active-only playback. Apps can overlay their own profile and actions.
public struct MediaPostSurface: View {
    public let post: MediaPost
    public let isActive: Bool
    public let photos: PhotosService
    public let videos: VideosService

    public init(post: MediaPost, isActive: Bool, photos: PhotosService, videos: VideosService) {
        self.post = post
        self.isActive = isActive
        self.photos = photos
        self.videos = videos
    }

    public var body: some View {
        GeometryReader { geometry in
            if post.isVideo {
                RemoteVideoView(post: post, size: geometry.size, isActive: isActive, videos: videos)
            } else {
                RemotePhotoView(photoId: post.mediaId, size: geometry.size, wide: post.isLandscape,
                                photos: photos, wideStyle: .pan(hint: nil, upright: true))
            }
        }
    }
}

extension MediaPostFeedPager where Content == MediaPostSurface {
    public init(items: [MediaPost], activeID: Binding<String?>, photos: PhotosService, videos: VideosService,
                incoming: MediaPost? = nil, isVisible: Bool = true, onNearEnd: @escaping () -> Void = {},
                onRefresh: (() async -> Void)? = nil) {
        self.init(items: items, activeID: activeID, photos: photos, videos: videos, incoming: incoming,
                  isVisible: isVisible, onNearEnd: onNearEnd, onRefresh: onRefresh) { post, active in
            MediaPostSurface(post: post, isActive: active, photos: photos, videos: videos)
        }
    }
}
#endif
