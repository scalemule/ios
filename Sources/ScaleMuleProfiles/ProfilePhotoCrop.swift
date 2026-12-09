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
        let bounds = CGRect(origin: .zero, size: CGSize(width: size.width.rounded(.down), height: size.height.rounded(.down)))
        // Each edge goes to its nearest pixel. Rounding outward instead
        // would add a row or a column to a square that falls between pixels.
        let left = (rect.minX * size.width).rounded(), top = (rect.minY * size.height).rounded()
        let right = (rect.maxX * size.width).rounded(), bottom = (rect.maxY * size.height).rounded()
        let pixels = CGRect(x: left, y: top, width: right - left, height: bottom - top).intersection(bounds)
        guard !pixels.isNull, pixels.width >= 1, pixels.height >= 1 else { return nil }
        return pixels
    }

    /// `pixelRect` made exactly square: the shorter side, about the same
    /// middle. A square chosen on a small preview can come out a pixel
    /// longer one way on the full picture.
    public func squarePixelRect(in size: CGSize) -> CGRect? {
        guard let pixels = pixelRect(in: size) else { return nil }
        let side = min(pixels.width, pixels.height)
        return CGRect(
            x: pixels.minX + ((pixels.width - side) / 2).rounded(.down),
            y: pixels.minY + ((pixels.height - side) / 2).rounded(.down),
            width: side, height: side
        )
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

    /// A 2× source for the 1024-pixel uploaded photo keeps cropping sharp
    /// without rendering a full-resolution camera image before editing opens.
    public static let editingSide = 2048

    /// The chosen square of `image`, upright, at most `maxSide` pixels a
    /// side. Nil when it cannot be read.
    public func cut(_ image: UIImage, to crop: ProfilePhotoCrop, maxSide: CGFloat = .greatestFiniteMagnitude) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let square: CGImage
        if image.imageOrientation == .up {
            guard let rect = crop.squarePixelRect(in: CGSize(width: cg.width, height: cg.height)),
                  let output = cg.cropping(to: rect) else { return nil }
            square = output
        } else {
            let upright = CIImage(cgImage: cg).oriented(CGImagePropertyOrientation(image.imageOrientation))
            guard let rect = crop.squarePixelRect(in: upright.extent.size) else { return nil }
            let part = CGRect(
                x: upright.extent.minX + rect.minX, y: upright.extent.maxY - rect.maxY,
                width: rect.width, height: rect.height
            )
            guard let output = PhotoLookEngine.render(upright.cropped(to: part)) else { return nil }
            square = output
        }
        guard maxSide >= 1, CGFloat(square.width) > maxSide else { return UIImage(cgImage: square) }
        let side = maxSide.rounded(.down)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let smaller = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            UIImage(cgImage: square).draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return smaller
    }

    /// A picture with see-through parts, on white: what is saved is on white
    /// too, and the editor's black background would hide a dark logo.
    private func onWhite(_ cg: CGImage) -> CGImage {
        switch cg.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return cg
        default: break
        }
        let size = CGSize(width: cg.width, height: cg.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let flat = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIImage(cgImage: cg).draw(in: CGRect(origin: .zero, size: size))
        }
        return flat.cgImage ?? cg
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
        return UIImage(cgImage: onWhite(cg))
    }

    /// The same for a picture already in memory (one just taken).
    public func open(_ image: UIImage) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        if image.imageOrientation == .up, max(cg.width, cg.height) <= Self.editingSide { return UIImage(cgImage: onWhite(cg)) }
        let upright = CIImage(cgImage: cg).oriented(CGImagePropertyOrientation(image.imageOrientation))
        let scale = min(1, CGFloat(Self.editingSide) / max(upright.extent.width, upright.extent.height))
        guard let output = PhotoLookEngine.render(upright.transformed(by: CGAffineTransform(scaleX: scale, y: scale))) else { return nil }
        return UIImage(cgImage: onWhite(output))
    }
}
#endif
