#if canImport(UIKit)
import AVFoundation
import CoreImage
import Metal
import UIKit

/// One small decoded backing frame per playing queue item. AVFoundation can make
/// that layer transparent for one display refresh between queue replicas even
/// while isReadyForDisplay remains true. Keep the image until the viewing
/// session ends; never replace it with an empty output at a loop boundary.
@MainActor
final class VideoFrameHold {
    var onFrame: ((UIImage) -> Void)?
    var isVisible = false { didSet { updateFrame() } }
    private weak var player: AVPlayer?
    private var observations = [NSKeyValueObservation]()
    private weak var capturedItem: AVPlayerItem?
    private var rendering: Task<Void, Never>?
    private static let context: CIContext = {
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        }
        // Virtual displays can deliver decoded buffers without a Metal device.
        return CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    }()

    func attach(_ player: AVPlayer?) {
        observations.removeAll()
        rendering?.cancel()
        rendering = nil
        capturedItem = nil
        self.player = player
        guard #available(iOS 18.0, *), let player, player.videoOutput != nil else { return }
        observations = [
            player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateFrame() }
            },
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateFrame() }
            }
        ]
        updateFrame()
    }

    // This layer is visible only during a gap between queue replicas. Keep a
    // frame from the beginning of each replica, where the next loop will start.
    // Never run a display link or convert frames throughout normal playback.
    private func updateFrame() {
        guard isVisible, let player, player.timeControlStatus == .playing,
              let item = player.currentItem, item !== capturedItem else {
            rendering?.cancel()
            rendering = nil
            return
        }
        guard #available(iOS 18.0, *), player.videoOutput != nil, rendering == nil else { return }
        rendering = Task { [weak self] in
            defer {
                if !Task.isCancelled {
                    self?.rendering = nil
                    if player.currentItem !== item { self?.updateFrame() }
                }
            }
            // Playing can precede the first drawable buffer. Retry only during
            // startup, bounded even for streams that never supply video.
            for delay in [0, 50, 100, 200, 400] {
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                guard !Task.isCancelled, player.currentItem === item, player.timeControlStatus == .playing else { return }
                guard let image = await Self.image(from: player) else { continue }
                guard !Task.isCancelled, let self, self.player === player, player.currentItem === item else { return }
                self.capturedItem = item
                self.onFrame?(image)
                return
            }
        }
    }

    /// Also used after preroll while the next player is still paused. This
    /// reuses its decoded output instead of opening another asset/decoder.
    static func image(from player: AVPlayer, hostTime: CFTimeInterval = CACurrentMediaTime()) async -> UIImage? {
        guard #available(iOS 18.0, *),
              let sample = player.videoOutput?.taggedBuffers(forHostTime: CMTime(seconds: hostTime, preferredTimescale: 1_000_000_000)),
              let tagged = sample.taggedBufferGroup.first,
              case .pixelBuffer(let buffer) = tagged.buffer else { return nil }
        let transform = sample.activeConfiguration.preferredTransform
        let context = Self.context
        return await Task.detached(priority: .utility) { () -> UIImage? in
            let source = CIImage(cvPixelBuffer: buffer).transformed(by: transform)
            let side = max(source.extent.width, source.extent.height)
            let scale = min(1, 960 / max(side, 1))
            let small = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let cg = context.createCGImage(small, from: small.extent) else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }

    deinit {
        rendering?.cancel()
    }
}
#endif
