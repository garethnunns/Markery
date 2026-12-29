import AudioToolbox
import Foundation

public struct AudioError: Error, CustomStringConvertible {
    public let description: String
    init(_ what: String, _ status: OSStatus) { description = "\(what) (error \(status))" }
}

/// One stem, read as stereo at the engine's sample rate whatever it is on disk.
final class AudioFile {
    private let file: ExtAudioFileRef
    private let fileRate: Double
    private let rate: Double
    private let mono: Bool
    /// In samples at the engine's rate.
    let length: Int64
    private var next: Int64 = 0

    init(url: URL, sampleRate: Int) throws {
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
        mono = format.mChannelsPerFrame == 1
        length = fileRate > 0 ? Int64((Double(frames) * rate / fileRate).rounded()) : 0

        var client = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: mono ? 1 : 2, mBitsPerChannel: 32, mReserved: 0)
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

    /// Fills `frames` of each side from `position`, with silence past the end.
    func read(at position: Int64, frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>)
        throws
    {
        if position != next {
            let status = ExtAudioFileSeek(file, Int64((Double(min(position, length)) * fileRate / rate).rounded()))
            guard status == noErr else { throw AudioError("Couldn't jump in a file", status) }
            next = position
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
}
