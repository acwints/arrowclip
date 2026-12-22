import AVFoundation

enum MovieImport {
    enum Failure: LocalizedError {
        case noVideo
        var errorDescription: String? { "This file has no video." }
    }

    /// Copies the picture unchanged and mixes every sound into one track. Most apps play only the first,
    /// so a screen recording would otherwise lose either the voice or the app sound.
    static func normalize(_ source: URL, to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let picture = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noVideo }
        var sounds: [AVAssetTrack] = []
        for track in try await asset.loadTracks(withMediaType: .audio) where try await track.load(.timeRange).duration.seconds > 0 {
            sounds.append(track)
        }
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        let frames = AVAssetReaderTrackOutput(track: picture, outputSettings: nil)
        reader.add(frames)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: nil,
                                       sourceFormatHint: try await picture.load(.formatDescriptions).first)
        video.transform = try await picture.load(.preferredTransform)
        writer.add(video)
        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = [(frames, video)]
        if !sounds.isEmpty {
            let mix = AVAssetReaderAudioMixOutput(audioTracks: sounds, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            ])
            reader.add(mix)
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000,
            ])
            writer.add(audio)
            pairs.append((mix, audio))
        }
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        await withTaskGroup(of: Void.self) { group in
            for (index, pair) in pairs.enumerated() {
                let pump = Pump(output: pair.0, input: pair.1, queue: DispatchQueue(label: "import.\(index)"))
                group.addTask { await pump.run() }
            }
        }
        guard reader.status == .completed else {
            writer.cancelWriting()
            throw reader.error ?? CocoaError(.fileReadCorruptFile)
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private struct Pump: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        let queue: DispatchQueue

        func run() async {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                var finished = false
                input.requestMediaDataWhenReady(on: queue) {
                    while !finished, input.isReadyForMoreMediaData {
                        if let sample = output.copyNextSampleBuffer(), input.append(sample) { continue }
                        finished = true
                        input.markAsFinished()
                        done.resume()
                    }
                }
            }
        }
    }
}
