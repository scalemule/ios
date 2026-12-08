#if os(iOS)
import SwiftUI
import UIKit
import CryptoKit
import ScaleMuleProfiles
import ScaleMulePhotos

/// A person's round profile photo (`AuthUser.avatarURL`,
/// `PublicProfile.avatarURL`). The first letter of `name` on `background`
/// shows while it loads, when there is none, and when it cannot be loaded.
/// HTTP freshness governs reuse. Avatars are decoded at their display size.
public struct ProfileAvatarView: View {
    /// The profile photo link (ScaleMule's public CDN), if the person has one.
    public let url: URL?
    /// Its first letter is shown when there is no photo.
    public let name: String
    public let size: CGFloat
    private let background: Color
    private let foreground: Color
    private let font: Font?
    private let cache: PhotoImageCache

    @Environment(\.displayScale) private var scale
    @Environment(\.profileAvatarShape) private var shape

    /// - Parameters:
    ///   - background: the circle behind the initial (the app's accent).
    ///   - foreground: the initial's colour.
    ///   - font: the initial's font; default bold system at 42% of `size`.
    public init(
        url: URL?,
        name: String,
        size: CGFloat = 40,
        background: Color = Color(white: 0.85),
        foreground: Color = Color(white: 0.25),
        font: Font? = nil,
        cache: PhotoImageCache? = nil
    ) {
        self.url = url
        self.name = name
        self.size = size
        self.background = background
        self.foreground = foreground
        self.font = font
        self.cache = cache ?? Self.cache
    }

    /// Profile photos in memory (16 MB) and on disk (300 files).
    @MainActor public static let cache = PhotoImageCache(folderName: "scalemule-avatars", memoryBytes: 16 * 1024 * 1024, filesKept: 300)

    /// Stable file-safe identity for this exact avatar, including origin, tenant and version.
    public static func cacheKey(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The letter shown without a photo.
    public static func initial(of name: String) -> String {
        String(name.prefix(1)).uppercased()
    }

    public var body: some View {
        let pixels = max(1, Int((size * scale).rounded(.up)))
        let radius = shape == .circle ? size / 2 : shape == .square ? 0 : size * ProfilePhotoEditorStyle.Shape.cornerFraction
        ZStack {
            background
            Text(Self.initial(of: name))
                .font(font ?? .system(size: size * 0.42, weight: .bold))
                .foregroundColor(foreground)
            if let url {
                AvatarImage(url: url, pixels: pixels, cache: cache)
                    .id(AvatarRequest(url: url, pixels: pixels, cache: ObjectIdentifier(cache)))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

private struct AvatarRequest: Hashable {
    let url: URL
    let pixels: Int
    let cache: ObjectIdentifier
}

private struct AvatarImage: View {
    let url: URL
    let pixels: Int
    let cache: PhotoImageCache
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let ready = image ?? cache.avatars.cached(url, longestSide: pixels) {
                Image(uiImage: ready).resizable().scaledToFill()
            } else {
                Color.clear
            }
        }
        .task {
            let loaded = await cache.avatars.image(url, longestSide: pixels)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}
#endif
