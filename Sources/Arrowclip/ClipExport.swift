import AVFoundation
import Darwin
import ArrowclipCore
import Foundation

enum ClipExport {
    private enum Failure: LocalizedError {
        case originalDestination, destinationChanged, invalidTrim, unavailable

        var errorDescription: String? {
            switch self {
            case .originalDestination: return "Choose a different location to keep the original recording."
            case .destinationChanged: return "The destination changed during export. Choose a location and try again."
            case .invalidTrim: return "Choose a trim range within the recording."
            case .unavailable: return "This recording could not be exported as an MP4."
            }
        }
    }

    /// Export into a sibling folder so a failed export leaves any existing destination intact.
    static func export(source: URL, to destination: URL, trim: ClosedRange<Double>?, creator: CreatorEdit? = nil,
                       bitRate: Int? = nil) async throws {
        let original = try identity(of: source)
        guard let original else { throw CocoaError(.fileNoSuchFile) }
        let previousDestination = try identity(of: destination)
        guard original != previousDestination else { throw Failure.originalDestination }
        try Task.checkCancellation()

        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".arrowclip-export-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let output = staging.appendingPathComponent("clip.mp4")

        if trim != nil || creator?.needsRender == true {
            let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let duration = try await asset.load(.duration)
            guard duration.isNumeric, duration.seconds > 0 else { throw Failure.unavailable }
            let trim = trim ?? 0...duration.seconds
            guard trim.lowerBound.isFinite, trim.upperBound.isFinite,
                  trim.lowerBound >= 0, trim.upperBound <= duration.seconds,
                  trim.lowerBound < trim.upperBound else { throw Failure.invalidTrim }
            let timescale = max(600, duration.timescale)
            let start = CMTime(seconds: trim.lowerBound, preferredTimescale: timescale)
            let end = min(duration, CMTime(seconds: trim.upperBound, preferredTimescale: timescale))
            guard start < end else { throw Failure.invalidTrim }
            guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality),
                  session.supportedFileTypes.contains(.mp4) else { throw Failure.unavailable }
            session.videoComposition = try await CreatorComposition.make(asset: asset, edit: creator)
            session.timeRange = CMTimeRange(start: start, end: end)
            session.shouldOptimizeForNetworkUse = true
            if let bitRate { session.fileLengthLimit = Int64((end - start).seconds * Double(bitRate + 64_000) / 8) + 100_000 }
            try await session.export(to: output, as: .mp4)
        } else {
            try fm.copyItem(at: source.resolvingSymlinksInPath(), to: output)
        }

        try Task.checkCancellation()
        guard try identity(of: destination) == previousDestination else { throw Failure.destinationChanged }
        // Rename within the destination volume and require a new name if there was no file to replace.
        let flags: UInt32 = previousDestination == nil ? UInt32(RENAME_EXCL) : 0
        guard renamex_np(output.path, destination.path, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    private static func identity(of url: URL) throws -> FileIdentity? {
        var information = stat()
        guard stat(url.path, &information) == 0 else {
            let reason = errno
            if reason == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: reason) ?? .EIO)
        }
        return FileIdentity(device: information.st_dev, inode: information.st_ino)
    }
}
