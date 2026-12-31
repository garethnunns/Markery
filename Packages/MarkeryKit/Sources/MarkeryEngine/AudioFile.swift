import Accelerate
import AudioToolbox
import Foundation
import MarkeryModel

public struct AudioError: Error, CustomStringConvertible {
    public let description: String
    init(_ what: String, _ status: OSStatus) { description = "\(what) (error \(status))" }
}

/// One stem, or its part of a longer file, read as stereo at the engine's sample rate whatever it is on disk.
final class AudioFile {
    private let file: ExtAudioFileRef
    private let fileRate: Double
    private let rate: Double
    let mono: Bool
    /// The channels to play, from 0, when they aren't just the first ones, and
    /// how many there are.
    private let picked: [Int]?
    private let channels: Int
    private var scratch: [Float] = []
    private let side: MediaPart.Side?
    private let isMixed: Bool
    /// Where in the file the track starts, and what's played of it, in samples
    /// at the engine's rate.
    private let offset: Int64
    private let played: Range<Int64>
    /// Of the track, up to where this ends.
    let length: Int64
    private var next: Int64 = 0

    convenience init(url: URL, sampleRate: Int) throws { try self.init(MediaPart(url), sampleRate: sampleRate) }

    init(_ part: MediaPart, sampleRate: Int) throws {
        let url = part.url
        var opened: ExtAudioFileRef?
        var status = ExtAudioFileOpenURL(url as CFURL, &opened)
        guard status == noErr, let opened else { throw AudioError("Couldn't open \(url.lastPathComponent)", status) }
        file = opened

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        status = ExtAudioFileGetProperty(opened, kExtAudioFileProperty_FileDataFormat, &size, &format)
        var frames: Int64 = 0
        size = UInt32(MemoryLayout.size(ofValue: frames))
        if status == noErr {
            status = ExtAudioFileGetProperty(opened, kExtAudioFileProperty_FileLengthFrames, &size, &frames)
        }
        fileRate = format.mSampleRate
        rate = Double(sampleRate)
        channels = Int(format.mChannelsPerFrame)
        let there = part.channels?.map { $0 - 1 }.filter { (0..<Int(format.mChannelsPerFrame)).contains($0) } ?? []
        picked = channels > 1 && !there.isEmpty && there != [0, 1] ? Array(there.prefix(2)) : nil
        mono = channels == 1 || picked?.count == 1
        let read = picked != nil ? UInt32(channels) : mono ? 1 : 2
        let all = fileRate > 0 ? Int64((Double(frames) * rate / fileRate).rounded()) : 0
        func samples(_ time: Ticks) -> Int64 { Int64((time.seconds * Double(sampleRate)).rounded()) }
        let start = min(all, max(0, samples(part.start)))
        offset = samples(part.start) - samples(part.time)
        played = start..<min(all, part.length.map { start + max(0, samples($0)) } ?? all)
        length = max(0, played.upperBound - offset)
        side = part.side
        isMixed = part.isMono && !mono

        var client = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: read, mBitsPerChannel: 32, mReserved: 0)
        if status == noErr {
            status = ExtAudioFileSetProperty(
                opened, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout.size(ofValue: client)), &client)
        }
        guard status == noErr else {
            ExtAudioFileDispose(opened)
            throw AudioError("Couldn't read \(url.lastPathComponent)", status)
        }
    }

    deinit { ExtAudioFileDispose(file) }

    /// What a file is, without setting it up to play.
    static func about(_ url: URL) throws -> (frames: Int64, rate: Double, channels: Int) {
        var opened: ExtAudioFileRef?
        var status = ExtAudioFileOpenURL(url as CFURL, &opened)
        guard status == noErr, let opened else { throw AudioError("Couldn't open \(url.lastPathComponent)", status) }
        defer { ExtAudioFileDispose(opened) }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        status = ExtAudioFileGetProperty(opened, kExtAudioFileProperty_FileDataFormat, &size, &format)
        var frames: Int64 = 0
        size = UInt32(MemoryLayout.size(ofValue: frames))
        if status == noErr {
            status = ExtAudioFileGetProperty(opened, kExtAudioFileProperty_FileLengthFrames, &size, &frames)
        }
        guard status == noErr, format.mSampleRate > 0 else {
            throw AudioError("Couldn't read \(url.lastPathComponent)", status)
        }
        return (frames, format.mSampleRate, Int(format.mChannelsPerFrame))
    }

    /// Fills `frames` of each side from `position` in the track, with silence
    /// before it starts and past its end.
    func read(at position: Int64, frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>)
        throws
    {
        let from = position + offset
        let before = Int(min(Int64(frames), max(0, played.lowerBound - from)))
        let count = Int(max(0, min(Int64(frames - before), played.upperBound - from - Int64(before))))
        for to in [left, right] {
            if before > 0 { to.update(repeating: 0, count: before) }
            if before + count < frames { (to + before + count).update(repeating: 0, count: frames - before - count) }
        }
        if count > 0 {
            try readFile(at: from + Int64(before), frames: count, left: left + before, right: right + before)
        }
        if isMixed {
            var half = Float(0.5)
            vDSP_vasm(left, 1, right, 1, &half, left, 1, vDSP_Length(frames))
            right.update(from: left, count: frames)
        }
        switch side {
        case .left: right.update(repeating: 0, count: frames)
        case .right: left.update(repeating: 0, count: frames)
        case nil: break
        }
    }

    private func readFile(
        at position: Int64, frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>
    ) throws {
        if position != next {
            let status = ExtAudioFileSeek(file, Int64((Double(position) * fileRate / rate).rounded()))
            guard status == noErr else { throw AudioError("Couldn't jump in a file", status) }
            next = position
        }
        if let picked {
            try read(picked, frames: frames, left: left, right: right)
            next = position + Int64(frames)
            return
        }
        var done = 0
        let list = AudioBufferList.allocate(maximumBuffers: mono ? 1 : 2)
        defer { free(list.unsafeMutablePointer) }
        while done < frames {
            let bytes = UInt32((frames - done) * 4)
            list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: left + done)
            if !mono { list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: right + done) }
            var count = UInt32(frames - done)
            let status = ExtAudioFileRead(file, &count, list.unsafeMutablePointer)
            guard status == noErr else { throw AudioError("Couldn't read a file", status) }
            if count == 0 { break }
            done += Int(count)
        }
        if done < frames {
            (left + done).update(repeating: 0, count: frames - done)
            if !mono { (right + done).update(repeating: 0, count: frames - done) }
        }
        if mono { right.update(from: left, count: frames) }
        next += Int64(frames)
    }

    /// Reads all the channels, and keeps the ones that are wanted.
    private func read(
        _ picked: [Int], frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>
    ) throws {
        if scratch.count < frames { scratch = [Float](repeating: 0, count: frames) }
        let list = AudioBufferList.allocate(maximumBuffers: channels)
        defer { free(list.unsafeMutablePointer) }
        try scratch.withUnsafeMutableBufferPointer { scratch in
            var done = 0
            while done < frames {
                for channel in 0..<channels {
                    let to =
                        channel == picked[0]
                        ? left : picked.count > 1 && channel == picked[1] ? right : scratch.baseAddress!
                    list[channel] = AudioBuffer(
                        mNumberChannels: 1, mDataByteSize: UInt32((frames - done) * 4), mData: to + done)
                }
                var count = UInt32(frames - done)
                let status = ExtAudioFileRead(file, &count, list.unsafeMutablePointer)
                guard status == noErr else { throw AudioError("Couldn't read a file", status) }
                if count == 0 { break }
                done += Int(count)
            }
            if done < frames {
                (left + done).update(repeating: 0, count: frames - done)
                (right + done).update(repeating: 0, count: frames - done)
            }
        }
        if picked.count == 1 || picked[0] == picked[1] { right.update(from: left, count: frames) }
    }
}

extension MediaPart {
    /// How loud its loudest moment is: 1 is as loud as a file of whole numbers
    /// can hold.
    public func peak() throws -> Float { try Self.peak(of: [(self, 1)]) }

    /// The same for several played together, each at its own level.
    public static func peak(of parts: [(part: MediaPart, gain: Float)]) throws -> Float {
        let rate = try parts.map { try AudioFile.about($0.part.url).rate }.max() ?? 0
        let files = try parts.map { (file: try AudioFile($0.part, sampleRate: Int(rate)), gain: $0.gain) }
        let end = files.map(\.file.length).max() ?? 0
        let size = 65_536
        let silence = [Float](repeating: 0, count: size)
        var (left, right) = (silence, silence)
        var (peak, position) = (Float(0), Int64(0))
        while position < end {
            try Task.checkCancellation()
            let frames = Int(min(Int64(size), end - position))
            var (allLeft, allRight) = (silence, silence)
            for (file, gain) in files where position < file.length {
                try left.withUnsafeMutableBufferPointer { left in
                    try right.withUnsafeMutableBufferPointer { right in
                        try file.read(at: position, frames: frames, left: left.baseAddress!, right: right.baseAddress!)
                    }
                }
                vDSP.add(multiplication: (left, gain), allLeft, result: &allLeft)
                vDSP.add(multiplication: (right, gain), allRight, result: &allRight)
            }
            peak = max(peak, vDSP.maximumMagnitude(allLeft[..<frames]), vDSP.maximumMagnitude(allRight[..<frames]))
            position += Int64(frames)
        }
        return peak
    }
}
