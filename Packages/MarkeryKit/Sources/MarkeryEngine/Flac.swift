import AVFoundation
import Accelerate

/// Makes a FLAC of a sound, at 24 bits.
public enum Flac {
    /// Answers how much louder it has to be played to sound like the original:
    /// 1, unless its peaks had to come down to fit.
    public static func write(_ source: URL, to place: URL) throws -> Double {
        var peak: Float = 0
        try read(source) { channel, count in
            var here: Float = 0
            vDSP_maxmgv(channel, 1, &here, vDSP_Length(count))
            peak = max(peak, here)
        } then: { _ in
        }
        // a hair under, as whole numbers stop just short of 1
        var scale: Float = peak > 0.9999 ? 0.9999 / peak : 1
        let format = try AVAudioFile(forReading: source).processingFormat
        let made = try AVAudioFile(
            forWriting: place,
            settings: [
                AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: format.channelCount, AVEncoderBitDepthHintKey: 24,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
        try read(source) { channel, count in
            if scale < 1 { vDSP_vsmul(channel, 1, &scale, channel, 1, vDSP_Length(count)) }
        } then: {
            try made.write(from: $0)
        }
        return Double(1 / scale)
    }

    /// Goes through a file a piece at a time, a channel at a time.
    private static func read(
        _ source: URL, _ each: (UnsafeMutablePointer<Float>, Int) -> Void, then: (AVAudioPCMBuffer) throws -> Void
    ) throws {
        let file = try AVAudioFile(forReading: source)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else { return }
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { return }
            for channel in 0..<Int(buffer.format.channelCount) { each(channels[channel], Int(buffer.frameLength)) }
            try then(buffer)
        }
    }
}
