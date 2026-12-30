import AVFoundation
import MarkeryModel

/// Finds the timecode a file starts at: from LTC in its sound, a video's own
/// timecode, or the time a recorder or a DAW writes in a WAV.
enum StartFinder {
    static func start(of url: URL, timecode: [Int], picture: AVURLAsset?) async -> MediaFile.Start? {
        if let channel = timecode.first, let run = try? await TimecodeRun.read(url, channels: [channel]).first,
            run.offset >= 0
        {
            return .init(
                time: Timecode(frame: run.offset, rate: run.first.rate).time, rate: run.first.rate, source: .ltc)
        }
        if let picture { return await video(picture) }
        return broadcast(url).map { .init(time: $0, rate: nil, source: .file) }
    }

    /// The first frame of a video's timecode track. One that starts at zero has
    /// been given that for want of anything better.
    static func video(_ asset: AVURLAsset) async -> MediaFile.Start? {
        guard let track = try? await asset.loadTracks(withMediaType: .timecode).first,
            let format = try? await track.load(.formatDescriptions).first,
            CMFormatDescriptionGetMediaSubType(format) == kCMTimeCodeFormatType_TimeCode32,
            let reader = try? AVAssetReader(asset: asset)
        else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        defer { reader.cancelReading() }
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample), CMBlockBufferGetDataLength(block) >= 4 else {
                continue
            }
            var number: UInt32 = 0
            guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: 4, destination: &number) == noErr else {
                return nil
            }
            let frame = Int64(UInt32(bigEndian: number))
            let isDrop = CMTimeCodeFormatDescriptionGetTimeCodeFlags(format) & kCMTimeCodeFlag_DropFrame != 0
            let nominal = Int64(CMTimeCodeFormatDescriptionGetFrameQuanta(format))
            // 50 and 60 are counted in halves of 25 and 30
            let (count, half) = nominal > 30 ? (nominal / 2, frame / 2) : (nominal, frame)
            guard frame > 0,
                let rate = isDrop
                    ? .fps2997Drop : TimecodeRate.allCases.first(where: { !$0.isDrop && $0.nominal == count })
            else { return nil }
            return .init(time: Timecode(frame: half, rate: rate).time, rate: rate, source: .video)
        }
        return nil
    }

    /// The time in a broadcast WAV, counted in samples from midnight. Less than
    /// a minute is more likely to be from the start of somebody's session.
    static func broadcast(_ url: URL) -> Ticks? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        func read(_ count: Int) -> [UInt8]? {
            guard let data = try? file.read(upToCount: count), data.count == count else { return nil }
            return [UInt8](data)
        }
        func number(_ bytes: ArraySlice<UInt8>) -> UInt64 { bytes.reversed().reduce(0) { $0 << 8 | UInt64($1) } }
        guard let top = read(12), ["RIFF", "RF64", "BW64"].contains(String(decoding: top[..<4], as: UTF8.self)),
            String(decoding: top[8...], as: UTF8.self) == "WAVE"
        else { return nil }
        var (samples, rate): (UInt64?, UInt64?) = (nil, nil)
        // these come before the sound, or straight after it
        for _ in 0..<64 {
            guard samples == nil || rate == nil, let head = read(8), let from = try? file.offset() else { break }
            let size = number(head[4...])
            switch String(decoding: head[..<4], as: UTF8.self) {
            case "bext": samples = size >= 346 ? read(346).map { number($0[338...]) } : 0
            case "fmt ": rate = read(8).map { number($0[4...]) }
            // too long for its size to say so
            case "data" where size == 0xFFFF_FFFF: return nil
            default: break
            }
            guard (try? file.seek(toOffset: from + size + size % 2)) != nil else { break }
        }
        guard let samples, let rate, rate > 0, samples >= rate * 60, samples < rate * 86_400 else { return nil }
        return Ticks(frames: Int64(samples), rate: Double(rate))
    }
}
