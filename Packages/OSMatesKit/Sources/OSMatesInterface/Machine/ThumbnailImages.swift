import Foundation
import ImageIO
import OSMatesDomain

// Decoded thumbnails by machine and picture, so that a view decodes its picture once.
@MainActor
final class ThumbnailImages {
    static let shared = ThumbnailImages()

    private let cache = NSCache<NSString, CGImage>()

    func image(of machine: VirtualMachineID, _ thumbnail: MachineThumbnail) -> CGImage? {
        let key = "\(machine)-\(thumbnail.takenAt.timeIntervalSinceReferenceDate)" as NSString
        if let image = cache.object(forKey: key) { return image }
        guard let image = thumbnail.decoded() else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

extension MachineThumbnail {
    public func decoded() -> CGImage? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: Self.maximumPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary)
    }
}
