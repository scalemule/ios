import Foundation
import CoreGraphics

/// The square part of a picture a person chose for a profile photo or a logo.
///
/// `rect` is in the upright picture, measured from the top left, as fractions
/// of its width and height. Keeping the choice apart from the pixels makes
/// Cancel and Reset lossless and lets a small preview stand in for the
/// full-size picture while the person moves it.
public struct ProfilePhotoCrop: Equatable, Sendable {
    public var rect: CGRect

    public init(rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) {
        self.rect = rect
    }

    /// The largest square in the middle of a picture of `size`.
    public static func centeredSquare(in size: CGSize) -> ProfilePhotoCrop {
        guard size.width > 0, size.height > 0 else { return ProfilePhotoCrop() }
        let side = min(size.width, size.height)
        return ProfilePhotoCrop(rect: CGRect(
            x: (1 - side / size.width) / 2,
            y: (1 - side / size.height) / 2,
            width: side / size.width,
            height: side / size.height
        ))
    }

    /// The whole picture.
    public var isIdentity: Bool {
        abs(rect.minX) < 0.00001 && abs(rect.minY) < 0.00001 &&
            abs(rect.width - 1) < 0.00001 && abs(rect.height - 1) < 0.00001
    }

    /// The chosen part in pixels of a picture of `size`, on whole pixels and
    /// inside the picture. Nil when there is nothing to cut.
    public func pixelRect(in size: CGSize) -> CGRect? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              [rect.minX, rect.minY, rect.width, rect.height].allSatisfy({ $0.isFinite }),
              rect.width > 0, rect.height > 0 else { return nil }
        let bounds = CGRect(origin: .zero, size: size)
        let pixels = CGRect(
            x: rect.minX * size.width, y: rect.minY * size.height,
            width: rect.width * size.width, height: rect.height * size.height
        ).intersection(bounds)
        guard !pixels.isNull, pixels.width >= 1, pixels.height >= 1 else { return nil }
        return pixels.integral.intersection(bounds)
    }
}

#if canImport(UIKit)
import CoreImage
import ImageIO
import UIKit
import ScaleMuleMediaEditing

/// Cutting and decoding happen here, off the main thread.
public actor ProfilePhotoWorkshop {
    public static let shared = ProfilePhotoWorkshop()

    /// Longest side of a picture opened for editing: enough for a close crop,
    /// with a fixed ceiling on memory. What is sent stays far smaller.
    public static let editingSide = 4096

    /// The chosen part of `image`, upright. Nil when it cannot be read.
    public func cut(_ image: UIImage, to crop: ProfilePhotoCrop) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        if image.imageOrientation == .up {
            if crop.isIdentity { return image }
            guard let rect = crop.pixelRect(in: CGSize(width: cg.width, height: cg.height)),
                  let output = cg.cropping(to: rect) else { return nil }
            return UIImage(cgImage: output)
        }
        let upright = CIImage(cgImage: cg).oriented(CGImagePropertyOrientation(image.imageOrientation))
        guard let rect = crop.pixelRect(in: upright.extent.size) else { return nil }
        let part = CGRect(
            x: upright.extent.minX + rect.minX, y: upright.extent.maxY - rect.maxY,
            width: rect.width, height: rect.height
        )
        guard let output = PhotoLookEngine.render(upright.cropped(to: part)) else { return nil }
        return UIImage(cgImage: output)
    }

    /// A picture from the library (JPEG, HEIC, PNG...) ready for editing:
    /// upright and at most `editingSide` on its longest side.
    public func open(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: Self.editingSide,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// The same for a picture already in memory (one just taken).
    public func open(_ image: UIImage) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        if image.imageOrientation == .up, max(cg.width, cg.height) <= Self.editingSide { return UIImage(cgImage: cg) }
        let upright = CIImage(cgImage: cg).oriented(CGImagePropertyOrientation(image.imageOrientation))
        let scale = min(1, CGFloat(Self.editingSide) / max(upright.extent.width, upright.extent.height))
        guard let output = PhotoLookEngine.render(upright.transformed(by: CGAffineTransform(scaleX: scale, y: scale))) else { return nil }
        return UIImage(cgImage: output)
    }
}
#endif
