#if os(iOS)
import CryptoKit
import SwiftUI
import ScaleMuleMediaPosts

/// A signed-in Social media timeline. Pass tab/sheet visibility when the screen stays mounted.
/// Customize overlays without replacing the shared media surface or its preload path.
@available(iOS 17.0, *)
@MainActor
public struct SocialFeedScreen<Overlay: View>: View {
    private let session: SocialAppSession
    private let viewerID: String
    private let isVisible: Bool
    private let overlay: (MediaPost, Bool) -> Overlay

    public init(session: SocialAppSession, viewerID: String, isVisible: Bool = true,
                @ViewBuilder overlay: @escaping (MediaPost, Bool) -> Overlay) {
        self.session = session
        self.viewerID = viewerID
        self.isVisible = isVisible
        self.overlay = overlay
    }

    public var body: some View {
        ViewerFeed(session: session, viewerID: viewerID, isVisible: isVisible, overlay: overlay)
            .id(viewerID)
            .id(ObjectIdentifier(session))
    }
}

@available(iOS 17.0, *)
public extension SocialFeedScreen where Overlay == EmptyView {
    init(session: SocialAppSession, viewerID: String, isVisible: Bool = true) {
        self.init(session: session, viewerID: viewerID, isVisible: isVisible) { _, _ in EmptyView() }
    }
}

@available(iOS 17.0, *)
@MainActor
private struct ViewerFeed<Overlay: View>: View {
    let session: SocialAppSession
    let isVisible: Bool
    let overlay: (MediaPost, Bool) -> Overlay
    @StateObject private var feed: SocialFeedModel
    @State private var selection: String?
    @Environment(\.scenePhase) private var scene

    init(session: SocialAppSession, viewerID: String, isVisible: Bool, overlay: @escaping (MediaPost, Bool) -> Overlay) {
        self.session = session
        self.isVisible = isVisible
        self.overlay = overlay
        _feed = StateObject(wrappedValue: Self.makeFeed(session, viewerID: viewerID))
    }

    private static func makeFeed(_ session: SocialAppSession, viewerID: String) -> SocialFeedModel {
        let config = session.app.config
        let scope = Data((config.baseURL.absoluteString + "|" + config.apiKey).utf8)
        let namespace = SHA256.hash(data: scope).map { String(format: "%02x", $0) }.joined()
        let feed = SocialFeedModel(savedPageName: "social-feed-" + namespace)
        feed.attach(social: session.social, photos: session.photos, videos: session.videos, currentUserId: viewerID)
        return feed
    }

    private var visible: Bool { isVisible && scene == .active }

    var body: some View {
        Group {
            if !feed.items.isEmpty {
                MediaPostFeedPager(items: feed.items, activeID: $selection, photos: session.photos,
                                   videos: session.videos, isVisible: visible,
                                   onNearEnd: loadMore, onRefresh: { await feed.refresh() }) { post, active in
                    MediaPostSurface(post: post, isActive: active, photos: session.photos, videos: session.videos)
                        .overlay { overlay(post, active) }
                }
                .overlay(alignment: .bottom) {
                    if feed.error != nil || feed.paginationError != nil {
                        Button("Retry loading posts", action: retry)
                            .buttonStyle(.borderedProminent)
                    }
                }
            } else if feed.isLoading || !feed.hasLoaded {
                ProgressView("Loading posts")
            } else if let error = feed.error ?? feed.paginationError {
                ContentUnavailableView {
                    Label("Feed couldn’t load", systemImage: "wifi.exclamationmark")
                } description: { Text(error.localizedDescription) } actions: {
                    Button("Try again", action: retry)
                }
            } else {
                ContentUnavailableView {
                    Label("No photos or videos yet", systemImage: "photo.on.rectangle")
                } actions: {
                    if feed.hasMore {
                        Button("Load more posts", action: loadMore).disabled(feed.isLoadingMore)
                    } else {
                        Button("Refresh") { Task { await feed.refresh() } }
                    }
                }
            }
        }
        .task(id: visible) {
            guard visible, !feed.hasLoaded || (feed.items.isEmpty && feed.error != nil) else { return }
            await feed.loadFeed()
        }
        .onChange(of: visible ? selection : nil) { _, id in feed.setActivePost(id) }
        .onDisappear { feed.setActivePost(nil) }
    }

    private func retry() {
        Task {
            if feed.paginationError != nil {
                await feed.loadMore()
            } else {
                await feed.refresh()
            }
        }
    }

    private func loadMore() {
        guard visible, feed.hasLoaded, feed.hasMore, !feed.isLoadingMore,
              feed.error == nil, feed.paginationError == nil else { return }
        Task { await feed.loadMore() }
    }
}
#endif
