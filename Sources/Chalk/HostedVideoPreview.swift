import AVFoundation
import ImageIO
import UniformTypeIdentifiers

struct HostedVideoPreview {
    let duration: Double?
    let poster: Data?

    static func read(_ url: URL) async -> Self {
        let asset = AVURLAsset(url: url)
        guard let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 else {
            return Self(duration: nil, poster: nil)
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        let time = CMTime(seconds: min(1, seconds / 2), preferredTimescale: 600)
        guard let frame = try? await generator.image(at: time).image else {
            return Self(duration: seconds, poster: nil)
        }
        for quality in [0.8, 0.55] {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
            else { break }
            CGImageDestinationAddImage(destination, frame, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(destination), data.length <= 512 * 1024 {
                return Self(duration: seconds, poster: data as Data)
            }
        }
        return Self(duration: seconds, poster: nil)
    }
}
