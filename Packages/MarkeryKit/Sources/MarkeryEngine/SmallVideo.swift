import AVFoundation
import MarkeryModel

/// Makes a smaller copy of a video to watch, in HEVC. It's the same picture at
/// the same times, and the same sound.
public enum SmallVideo {
    public static func write(
        _ url: URL, to new: URL, size: VideoSize, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let length = try await asset.load(.duration).seconds
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: new, fileType: .mov)
        var pumps: [Pump] = []
        func add(_ track: AVAssetTrack, reading: [String: Any]?, writing: [String: Any]?, _ hint: CMFormatDescription?)
            async throws
        {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: reading)
            output.alwaysCopiesSampleData = false
            let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: writing, sourceFormatHint: hint)
            input.expectsMediaDataInRealTime = false
            guard reader.canAdd(output), writer.canAdd(input) else { throw CocoaError(.fileReadCorruptFile) }
            if track.mediaType == .video {
                (input.transform, input.mediaTimeScale) = try await track.load(.preferredTransform, .naturalTimeScale)
            }
            reader.add(output)
            writer.add(input)
            pumps.append(Pump(output: output, input: input))
        }
        guard let picture = try await asset.loadTracks(withMediaType: .video).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let (natural, rate) = try await picture.load(.naturalSize, .nominalFrameRate)
        try await add(
            picture,
            reading: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange],
            writing: settings(natural, rate: Double(rate), size), nil)
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let format = try await track.load(.formatDescriptions).first
            let about = format?.audioStreamBasicDescription
            // Anything lossy would spoil timecode on one of its channels. More
            // than two are left as they are, as nothing says which is which.
            let isPlain =
                about.map {
                    $0.mFormatID == kAudioFormatLinearPCM && $0.mFormatFlags & kAudioFormatFlagIsFloat == 0
                        && $0.mChannelsPerFrame <= 2
                } ?? false
            try await add(
                track, reading: isPlain ? [AVFormatIDKey: kAudioFormatLinearPCM] : nil,
                writing: isPlain ? lossless(about!) : nil, isPlain ? nil : format)
        }
        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? CocoaError(.fileReadCorruptFile)
        }
        writer.startSession(atSourceTime: .zero)
        nonisolated(unsafe) let stopping = reader
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                for (place, pump) in pumps.enumerated() {
                    group.addTask { await pump.run { if place == 0, length > 0 { progress(min(1, $0 / length)) } } }
                }
            }
        } onCancel: {
            stopping.cancelReading()
        }
        if Task.isCancelled || reader.status != .completed {
            writer.cancelWriting()
            try Task.checkCancellation()
            throw reader.error ?? CocoaError(.fileReadCorruptFile)
        }
        await writer.finishWriting()
        if let error = writer.error { throw error }
    }

    private static func settings(_ natural: CGSize, rate: Double, _ size: VideoSize) -> [String: Any] {
        let scale = min(1, Double(size.rawValue) / min(natural.width, natural.height))
        func even(_ side: Double) -> Int { max(2, Int((side * scale / 2).rounded()) * 2) }
        // As good as it was asked to be, so a plain picture takes less than a
        // busy one. A whole picture each second makes it quick to jump about in.
        let compression: [String: Any] = [
            AVVideoQualityKey: 0.5, AVVideoExpectedSourceFrameRateKey: rate > 0 ? rate : 25,
            AVVideoMaxKeyFrameIntervalDurationKey: 1,
        ]
        return [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: even(natural.width),
            AVVideoHeightKey: even(natural.height), AVVideoCompressionPropertiesKey: compression,
        ]
    }

    private static func lossless(_ a: AudioStreamBasicDescription) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: a.mSampleRate,
            AVNumberOfChannelsKey: a.mChannelsPerFrame, AVEncoderBitDepthHintKey: a.mBitsPerChannel > 16 ? 24 : 16,
        ]
    }
}

private struct Pump: @unchecked Sendable {
    let output: AVAssetReaderTrackOutput
    let input: AVAssetWriterInput
    func run(_ reached: @escaping @Sendable (Double) -> Void) async {
        await withCheckedContinuation { done in
            nonisolated(unsafe) var over = false
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "small video")) {
                while !over, input.isReadyForMoreMediaData {
                    guard let sample = output.copyNextSampleBuffer(), input.append(sample) else {
                        over = true
                        input.markAsFinished()
                        return done.resume()
                    }
                    reached(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
                }
            }
        }
    }
}
