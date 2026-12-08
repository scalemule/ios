#if os(iOS)
import SwiftUI


import CoreImage
import ScaleMuleMediaEditing
import UIKit

public enum PhotoCropAspect: String, CaseIterable, Identifiable, Sendable {
    case original, square, portrait, photoPortrait, landscape, wide, tall
    public var id: Self { self }
    public var title: String {
        switch self {
        case .original: return "Original"
        case .square: return "1:1"
        case .portrait: return "4:5"
        case .photoPortrait: return "3:4"
        case .landscape: return "4:3"
        case .wide: return "16:9"
        case .tall: return "9:16"
        }
    }
    public func ratio(for size: CGSize) -> CGFloat {
        switch self {
        case .original: return size.width / max(1, size.height)
        case .square: return 1
        case .portrait: return 4 / 5
        case .photoPortrait: return 3 / 4
        case .landscape: return 4 / 3
        case .wide: return 16 / 9
        case .tall: return 9 / 16
        }
    }
}

/// Coordinates in the upright original, measured from the top left. Keeping
/// this edit separate from the pixels makes Cancel, Reset and re-edit lossless.
public struct PhotoCrop: Equatable, Sendable {
    public var rect = CGRect(x: 0, y: 0, width: 1, height: 1)
    public var aspect: PhotoCropAspect = .original

    public init(rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), aspect: PhotoCropAspect = .original) {
        self.rect = rect
        self.aspect = aspect
    }

    public static func centeredSquare(in size: CGSize) -> PhotoCrop {
        guard size.width > 0, size.height > 0 else { return PhotoCrop(aspect: .square) }
        let side = min(size.width, size.height)
        return PhotoCrop(rect: CGRect(x: (1 - side / size.width) / 2, y: (1 - side / size.height) / 2,
                                      width: side / size.width, height: side / size.height), aspect: .square)
    }
    public nonisolated var isIdentity: Bool {
        abs(rect.minX) < 0.00001 && abs(rect.minY) < 0.00001 &&
        abs(rect.width - 1) < 0.00001 && abs(rect.height - 1) < 0.00001
    }

    public nonisolated func pixelRect(in size: CGSize) -> CGRect? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              [rect.minX, rect.minY, rect.width, rect.height].allSatisfy({ $0.isFinite }),
              rect.width > 0, rect.height > 0 else { return nil }
        let bounds = CGRect(origin: .zero, size: size)
        let pixels = CGRect(x: rect.minX * size.width, y: rect.minY * size.height,
                            width: rect.width * size.width, height: rect.height * size.height)
            .intersection(bounds)
        guard !pixels.isNull, pixels.width >= 1, pixels.height >= 1 else { return nil }
        // Round to pixel boundaries without resampling or stretching.
        return pixels.integral.intersection(bounds)
    }
}

/// Export work stays off the main actor. The common upright path is a CGImage
/// subimage; rotated/mirrored originals render only the selected Core Image area.
public actor PhotoCropRenderer {
    public static let shared = PhotoCropRenderer()

    public func render(_ image: UIImage, crop: PhotoCrop) -> UIImage? {
        if crop.isIdentity { return image }
        guard let cg = image.cgImage else { return nil }
        if image.imageOrientation == .up {
            guard let rect = crop.pixelRect(in: CGSize(width: cg.width, height: cg.height)),
                  let output = cg.cropping(to: rect) else { return nil }
            return UIImage(cgImage: output)
        }
        let upright = CIImage(cgImage: cg).oriented(CGImagePropertyOrientation(image.imageOrientation))
        guard let rect = crop.pixelRect(in: upright.extent.size) else { return nil }
        let ciRect = CGRect(x: upright.extent.minX + rect.minX, y: upright.extent.maxY - rect.maxY,
                            width: rect.width, height: rect.height)
        guard let output = PhotoLookEngine.render(upright.cropped(to: ciRect)) else { return nil }
        return UIImage(cgImage: output)
    }
}
#endif
