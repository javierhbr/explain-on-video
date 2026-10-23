import CoreGraphics
import Foundation

/// Output resolution. Each preset is a maximum height; the source aspect ratio is kept
/// and a source smaller than the preset is never upscaled.
enum VideoResolution: String, CaseIterable, Identifiable {
    case native = "Native"
    case p2160 = "4K (2160p)"
    case p1440 = "1440p"
    case p1080 = "1080p"
    case p720 = "720p"

    var id: Self { self }

    var maxHeight: CGFloat? {
        switch self {
        case .native: return nil
        case .p2160: return 2160
        case .p1440: return 1440
        case .p1080: return 1080
        case .p720: return 720
        }
    }

    static let frameRate = 30
    static let audioBitrate = 128_000
    /// Practical H.264 limit for the longest side.
    private static let maxSide: CGFloat = 3840

    /// Encoded size for a source of `sourcePixels`, rounded to even numbers for H.264.
    func outputSize(for sourcePixels: CGSize) -> CGSize {
        var width = sourcePixels.width
        var height = sourcePixels.height
        if let maxHeight, height > maxHeight {
            width *= maxHeight / height
            height = maxHeight
        }
        if max(width, height) > Self.maxSide {
            let factor = Self.maxSide / max(width, height)
            width *= factor
            height *= factor
        }
        return CGSize(width: max(2, floor(width / 2) * 2), height: max(2, floor(height / 2) * 2))
    }

    /// Target average video bitrate: about 0.08 bits per pixel per frame at 30 fps.
    static func videoBitrate(for size: CGSize) -> Int {
        max(2_500_000, Int(size.width * size.height * Double(frameRate) * 0.08))
    }

    /// Upper estimate in megabytes per minute. Screen content with little motion is usually smaller.
    static func megabytesPerMinute(for size: CGSize, withAudio: Bool) -> Double {
        let bitsPerSecond = Double(videoBitrate(for: size) + (withAudio ? audioBitrate : 0))
        return bitsPerSecond * 60 / 8 / 1_000_000
    }
}
