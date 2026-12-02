#if canImport(UIKit)
import SwiftUI
import UIKit
import ScaleMuleLeaderboard
import ScaleMulePhotos

public enum LeaderboardPhoto {
    public static func shown(_ url: URL?) -> URL? {
        ProfilePhotoService.photoId(fromAvatarURL: url) == nil ? nil : url
    }
}

/// A round profile photo, or a stable symbol from 100 default variants.
/// Pictures are kept in memory and on disk, so the board scrolls without
/// loading them again.
@MainActor
public struct LeaderboardAvatarView: View {
    let url: URL?
    let name: String
    var size: CGFloat = 34
    let playerId: String

    public init(url: URL?, name: String = "", size: CGFloat = 34, playerId: String) {
        self.url = LeaderboardPhoto.shown(url)
        self.name = name
        self.size = size
        self.playerId = playerId
    }

    @State private var image: UIImage?

    public static let cache = PhotoImageCache(folderName: "scalemule-board-avatars", memoryBytes: 12 * 1024 * 1024, filesKept: 400)

    /// One picture per link: a new profile photo is a new link.
    nonisolated public static func cacheKey(for url: URL) -> String {
        url.pathComponents.suffix(2).joined(separator: "-")
    }

    public static func initial(of name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "·"
    }

    public var body: some View {
        ZStack {
            let variant = LeaderboardIdentity.avatar(for: playerId)
            let colors: [Color] = [Color(red: 0.24, green: 0.46, blue: 0.36), Color(red: 0.24, green: 0.40, blue: 0.64), Color(red: 0.55, green: 0.34, blue: 0.55), Color(red: 0.65, green: 0.40, blue: 0.20), Color(red: 0.32, green: 0.46, blue: 0.52)]
            let color = colors[variant / 20]
            Circle().fill(color.opacity(0.16))
            Image(systemName: LeaderboardIdentity.symbols[variant % 20])
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(color)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .overlay(Circle().stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
        .accessibilityHidden(true)
        .task(id: url) { await load() }
    }

    private func load() async {
        guard let url else {
            image = nil
            return
        }
        let key = Self.cacheKey(for: url)
        if let cached = Self.cache.image(for: key) {
            image = cached
            return
        }
        image = nil
        if let saved = await Self.cache.saved(for: key) {
            image = saved
            return
        }
        // A public, unsigned picture that never changes: a plain download.
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let loaded = UIImage(data: data)?.preparingForDisplay(),
              !Task.isCancelled else { return }
        Self.cache.store(loaded, data: data, for: key)
        withAnimation(.easeOut(duration: 0.2)) { image = loaded }
    }
}


#endif
