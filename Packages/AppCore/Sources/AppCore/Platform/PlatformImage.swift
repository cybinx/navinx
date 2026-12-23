import CoreGraphics
#if os(iOS)
import UIKit

/// The platform's image (M2): `UIImage` on the iPhone, `NSImage` on the Mac; what `ArtworkCache` hands out
/// and what the system's Now Playing takes (`SystemMediaBridge`).
public typealias PlatformImage = UIImage

extension UIImage {
    /// A decoded picture at its pixel size (scale 1), as `UIImage(cgImage:)` gives it.
    public nonisolated convenience init(decoded image: CGImage) {
        self.init(cgImage: image)
    }
}
#elseif os(macOS)
import AppKit

public typealias PlatformImage = NSImage

extension NSImage {
    /// A decoded picture at its pixel size, as the iPhone's `UIImage(cgImage:)` at scale 1.
    public nonisolated convenience init(decoded image: CGImage) {
        self.init(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    /// Points per pixel: 1, as the decoded pictures are sized in pixels (`ArtworkCache`'s memory cost).
    public nonisolated var scale: CGFloat { 1 }

    /// The picture as JPEG data, as the iPhone's `UIImage.jpegData(compressionQuality:)`.
    public nonisolated func jpegData(compressionQuality: CGFloat) -> Data? {
        guard let image = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
    }
}
#endif
