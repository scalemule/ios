import Foundation
import ImageIO
import UniformTypeIdentifiers
import ScaleMuleCore
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

/// A photo or video made ready to attach to a contribution.
public struct MapAttachment: Sendable {
    public let data: Data
    public let filename: String
    public let mimeType: String

    public init(data: Data, filename: String, mimeType: String) {
        self.data = data; self.filename = filename; self.mimeType = mimeType
    }
}

public enum MapAttachmentError: Error, Equatable {
    case unreadable
    /// Still over the size limit after being made as small as it can be.
    case tooLarge
}

/// Makes photos and videos fit what the guide accepts (25 MB a file).
public enum MapAttachmentPreparer {
    /// A photo scaled so its long side is at most `maxPixel`, as JPEG. The
    /// guide shows pictures at their full stored size, so a smaller picture
    /// here is a faster map and feed for everyone.
    public static func photo(_ data: Data, maxPixel: Int = 1600, quality: Double = 0.82) throws -> MapAttachment {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixel,
              ] as CFDictionary)
        else { throw MapAttachmentError.unreadable }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MapAttachmentError.unreadable
        }
        // A new file from pixels only: no location, camera or date details.
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MapAttachmentError.unreadable }
        return MapAttachment(data: output as Data, filename: "photo.jpg", mimeType: "image/jpeg")
    }

    #if canImport(AVFoundation)
    /// A video as MP4 small enough to send, and a still picture from its
    /// start to show where a video cannot play at once.
    public static func video(at url: URL, limit: Int = CommunityMapsService.maxAttachmentBytes) async throws -> (video: MapAttachment, poster: MapAttachment?) {
        let asset = AVURLAsset(url: url)
        var poster: MapAttachment?
        let frames = AVAssetImageGenerator(asset: asset)
        frames.appliesPreferredTrackTransform = true
        frames.maximumSize = CGSize(width: 1600, height: 1600)
        if let frame = try? frames.copyCGImage(at: CMTime(seconds: 0.3, preferredTimescale: 600), actualTime: nil) {
            let output = NSMutableData()
            if let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, frame, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
                if CGImageDestinationFinalize(destination) {
                    poster = MapAttachment(data: output as Data, filename: "video-still.jpg", mimeType: "image/jpeg")
                }
            }
        }
        for preset in [AVAssetExportPreset1280x720, AVAssetExportPresetMediumQuality, AVAssetExportPresetLowQuality] {
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            let target = FileManager.default.temporaryDirectory.appendingPathComponent("map-\(UUID().uuidString).mp4")
            session.outputURL = target
            session.outputFileType = .mp4
            session.shouldOptimizeForNetworkUse = true
            // No location or device details travel with the file.
            session.metadataItemFilter = .forSharing()
            await session.export()
            defer { try? FileManager.default.removeItem(at: target) }
            guard session.status == .completed, let data = try? Data(contentsOf: target) else { continue }
            if data.count <= limit {
                return (MapAttachment(data: data, filename: "video.mp4", mimeType: "video/mp4"), poster)
            }
        }
        throw MapAttachmentError.tooLarge
    }
    #endif
}

#if canImport(UIKit)
/// Loads and keeps the guide's public pictures and videos.
///
/// The guide serves each picture at its full stored size, so a picture is
/// fetched once, scaled for the screen and kept on disk; the next time it
/// shows at once. One store per guide, shared by the map, the feed and the
/// place screens.
public actor MapMediaStore {
    private let service: CommunityMapsService
    private let folder: URL
    private let memory = Memory()
    private var loading: [String: Task<UIImage?, Never>] = [:]
    private var fetching: [String: Task<URL?, Never>] = [:]
    private var upcoming: [(id: String, maxPixel: Int)] = []
    private var warming = false

    public init(service: CommunityMapsService) {
        self.service = service
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let name = service.collection.replacingOccurrences(of: "/", with: "-")
        folder = caches.appendingPathComponent("ScaleMuleCommunityMaps", isDirectory: true).appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        memory.cache.countLimit = 120
        memory.cache.totalCostLimit = 96 << 20
    }

    /// A picture already in memory (no waiting), for the first frame.
    public nonisolated func ready(_ id: String, maxPixel: Int) -> UIImage? {
        memory.cache.object(forKey: "\(id)-\(maxPixel)" as NSString)
    }

    /// Submit the next place covers in display order. A newer window replaces
    /// the queue. At most three covers are requested, one speculative load at
    /// a time. Visible cards join the same load. An empty window stops lookahead.
    public func prepareImages(_ ids: [String], maxPixel: Int = 1200) async {
        let device = ProcessInfo.processInfo
        var seen = Set<String>()
        upcoming.removeAll(keepingCapacity: true)
        if !device.isLowPowerModeEnabled, device.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue {
            for id in ids where seen.insert(id).inserted && ready(id, maxPixel: maxPixel) == nil {
                upcoming.append((id, maxPixel))
                if upcoming.count == 3 { break }
            }
        }
        guard !warming else { return }
        warming = true
        defer { warming = false }
        while !upcoming.isEmpty {
            let next = upcoming.removeFirst()
            _ = await image(next.id, maxPixel: next.maxPixel)
        }
    }

    /// The picture, scaled so its long side is at most `maxPixel`. Nil when
    /// it could not be loaded.
    public func image(_ id: String, maxPixel: Int = 1200) async -> UIImage? {
        let key = "\(id)-\(maxPixel)"
        if let image = memory.cache.object(forKey: key as NSString) { return image }
        if let task = loading[key] { return await task.value }
        let file = folder.appendingPathComponent("\(Self.safe(id))-\(maxPixel).jpg")
        let service = service
        let task = Task<UIImage?, Never>.detached(priority: .userInitiated) {
            if let data = try? Data(contentsOf: file), let image = Self.scaled(data, maxPixel: maxPixel) { return image }
            guard case .success(let data) = await service.media(id), let image = Self.scaled(data, maxPixel: maxPixel) else { return nil }
            if let jpeg = image.jpegData(compressionQuality: 0.85) { try? jpeg.write(to: file, options: .atomic) }
            return image
        }
        loading[key] = task
        let image = await task.value
        loading[key] = nil
        if let image, let pixels = image.cgImage {
            memory.cache.setObject(image, forKey: key as NSString, cost: pixels.bytesPerRow * pixels.height)
        }
        return image
    }

    /// A video (or sound) as a local file a player can open. Fetched once.
    public func file(_ media: MapMedia) async -> URL? {
        if let task = fetching[media.id] { return await task.value }
        let type = UTType(mimeType: media.contentType)?.preferredFilenameExtension ?? "mp4"
        let file = folder.appendingPathComponent("\(Self.safe(media.id)).\(type)")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        let service = service
        let task = Task<URL?, Never>.detached(priority: .userInitiated) {
            guard case .success(let data) = await service.media(media.id), !data.isEmpty else { return nil }
            do { try data.write(to: file, options: .atomic) } catch { return nil }
            return file
        }
        fetching[media.id] = task
        let url = await task.value
        fetching[media.id] = nil
        return url
    }

    private static func safe(_ id: String) -> String {
        String(id.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" })
    }

    private static func scaled(_ data: Data, maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixel,
              ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }
}

/// `NSCache` is safe to use from any thread.
private final class Memory: @unchecked Sendable {
    let cache = NSCache<NSString, UIImage>()
}

/// One of the guide's pictures, filling its frame. Shows a quiet placeholder
/// while it loads and "Tap to try again" if it fails.
public struct MapMediaImage: View {
    private let store: MapMediaStore
    private let id: String
    private let maxPixel: Int
    private let placeholder: Color

    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    public init(store: MapMediaStore, id: String, maxPixel: Int = 1200, placeholder: Color = Color(white: 0.9)) {
        self.store = store; self.id = id; self.maxPixel = maxPixel; self.placeholder = placeholder
        _image = State(initialValue: store.ready(id, maxPixel: maxPixel))
    }

    public var body: some View {
        ZStack {
            placeholder
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if failed {
                Button {
                    failed = false
                    attempt += 1
                } label: {
                    Label("Tap to try again", systemImage: "arrow.clockwise")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            } else {
                ProgressView()
            }
        }
        .clipped()
        .task(id: "\(id)-\(attempt)") {
            guard image == nil else { return }
            if let loaded = await store.image(id, maxPixel: maxPixel) {
                image = loaded
            } else if !Task.isCancelled {
                failed = true
            }
        }
    }
}
#endif
