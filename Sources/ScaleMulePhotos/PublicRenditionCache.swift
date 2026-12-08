#if os(iOS)
import Foundation
import ImageIO
import UIKit

/// Anonymous public images from an app's authorized rendition endpoint. Cached
/// images are keyed by their complete URL and decode size. Never send a session.
@MainActor
public final class PublicRenditionCache {
    private final class Cached: @unchecked Sendable {
        let image: UIImage
        let until: Date
        init(_ image: UIImage, until: Date) { self.image = image; self.until = until }
    }

    private struct Transfer {
        let id: UUID
        let task: Task<Cached?, Never>
        var callers: Set<UUID>
    }

    private let decoded = NSCache<NSString, Cached>()
    private let allowsTransientImages: Bool
    private let session: URLSession
    private var transfers = [String: Transfer]()

    /// Use transient display for public-facing avatars from origins that do not opt into caching.
    /// Such responses are never saved by this cache.
    public init(configuration: URLSessionConfiguration = .default, allowsTransientImages: Bool = false) {
        self.allowsTransientImages = allowsTransientImages
        decoded.totalCostLimit = 96 * 1024 * 1024
        let config = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        config.httpAdditionalHeaders = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 12
        config.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 140 << 20, diskPath: "scalemule-public-renditions")
        session = URLSession(configuration: config, delegate: PublicCacheDelegate(), delegateQueue: nil)
    }

    public func clearMemory() { decoded.removeAllObjects() }

    public func cached(_ url: URL, longestSide: Int) -> UIImage? {
        let key = cacheKey(url, longestSide) as NSString
        guard let entry = decoded.object(forKey: key), entry.until > Date() else { return nil }
        return entry.image
    }

    private func cacheKey(_ url: URL, _ longestSide: Int) -> String { "\(longestSide):\(url.absoluteString)" }

    public func image(_ url: URL, longestSide: Int) async -> UIImage? {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              longestSide > 0, !Task.isCancelled else { return nil }
        if let ready = cached(url, longestSide: longestSide) { return ready }
        let key = cacheKey(url, longestSide)
        let caller = UUID()
        let transfer: Transfer
        if var active = transfers[key] {
            active.callers.insert(caller)
            transfers[key] = active
            transfer = active
        } else {
            let session = session, allowsTransientImages = allowsTransientImages
            let task = Task.detached(priority: Task.currentPriority) { () -> Cached? in
                do {
                    let (bytes, response) = try await session.data(from: url)
                    guard !Task.isCancelled, let http = response as? HTTPURLResponse, http.statusCode == 200,
                          allowsTransientImages || PublicCacheDelegate.lifetime(http) != nil,
                          let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
                    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceThumbnailMaxPixelSize: longestSide]
                    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { Cached(UIImage(cgImage: $0), until: Date().addingTimeInterval(PublicCacheDelegate.lifetime(http) ?? 0)) }
                } catch { return nil }
            }
            transfer = Transfer(id: UUID(), task: task, callers: [caller])
            transfers[key] = transfer
        }
        return await withTaskCancellationHandler {
            let result = await transfer.task.value
            if transfers[key]?.id == transfer.id {
                if let result, result.until > Date(), let cg = result.image.cgImage {
                    decoded.setObject(result, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
                }
                transfers[key] = nil
            }
            return Task.isCancelled ? nil : result?.image
        } onCancel: {
            Task { @MainActor in
                guard var active = self.transfers[key], active.id == transfer.id else { return }
                active.callers.remove(caller)
                if active.callers.isEmpty { active.task.cancel(); self.transfers[key] = nil }
                else { self.transfers[key] = active }
            }
        }
    }
}

private final class PublicCacheDelegate: NSObject, URLSessionDataDelegate {
    // The origin controls freshness. Bound the decoded in-memory copy as well.
    static func lifetime(_ response: HTTPURLResponse) -> TimeInterval? {
        let directives = (response.value(forHTTPHeaderField: "Cache-Control") ?? "")
            .lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let names = Set(directives.map { $0.components(separatedBy: "=")[0] })
        guard names.contains("public"), names.isDisjoint(with: ["no-store", "private", "no-cache"]) else { return nil }
        let age = max(0, Double(response.value(forHTTPHeaderField: "Age") ?? "") ?? 0)
        let maxAge = directives.first { $0.hasPrefix("max-age=") }.flatMap { Double($0.dropFirst(8)) } ?? 0
        return min(60, max(0, maxAge - age))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, willCacheResponse response: CachedURLResponse,
                    completionHandler: @escaping (CachedURLResponse?) -> Void) {
        guard let http = response.response as? HTTPURLResponse, http.statusCode == 200, Self.lifetime(http) != nil else {
            completionHandler(nil)
            return
        }
        completionHandler(response)
    }
}
#endif
