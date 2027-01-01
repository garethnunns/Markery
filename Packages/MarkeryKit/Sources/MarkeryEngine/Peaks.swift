import Accelerate
import Foundation
import MarkeryModel

/// How loud a file is all the way through, and how much of that is low, middle
/// and high, to draw it with.
public struct Peaks: Sendable {
    static let samples = 64
    /// The loudest sample, of either side, in each 64: 255 is full scale.
    let values: [UInt8]
    /// The same for the lows, middles and highs, in each 256: that's plenty for
    /// a colour.
    let low: [UInt8]
    let middle: [UInt8]
    let high: [UInt8]
    /// Its two sides are the same, whether or not the file has two.
    public let isMono: Bool
    static let coarse = 4
    private static let lowest = 200.0
    private static let highest = 2_500.0
    /// In seconds.
    public private(set) var length: Double
    private let perSecond: Double
    /// Where in the file the track starts, and what's played of it, in seconds.
    private var offset = 0.0
    private var played = 0..<Double.infinity

    /// Of a track's part of the file.
    public func of(_ part: MediaPart) -> Peaks {
        var peaks = self
        peaks.offset = part.offset.seconds
        peaks.length = part.end(of: Ticks(seconds: length)).seconds
        peaks.played = part.start.seconds..<max(part.start.seconds, peaks.length + peaks.offset)
        return peaks
    }

    /// Whether the engine can play a file, without reading it all.
    public static func canPlay(_ url: URL) -> Bool { (try? AudioFile.about(url)) != nil }

    /// Reads what was saved in `saved` or, if there's nothing, all of the file,
    /// and then saves it if it may. Away from the main thread, and stops if the
    /// task it's in is cancelled.
    public static func read(_ url: URL?, channels: [Int]? = nil, saved: URL?, saves: Bool) async throws -> Peaks {
        if let saved, let data = try? Data(contentsOf: saved), let peaks = Peaks(data) { return peaks }
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        let peaks = try Peaks(url, channels: channels)
        if let saved, saves {
            // It can be made again, so it doesn't matter if this fails. Only the
            // last folder is made, or a drive that has gone away would be made
            // again as an empty one.
            try? FileManager.default.createDirectory(
                at: saved.deletingLastPathComponent(), withIntermediateDirectories: false)
            try? peaks.data.write(to: saved, options: .atomic)
        }
        return peaks
    }

    init(_ url: URL, channels: [Int]? = nil) throws {
        let rate = Int(try AudioFile.about(url).rate)
        let file = try AudioFile(MediaPart(url, channels: channels), sampleRate: rate)
        length = Double(file.length) / Double(rate)
        perSecond = Double(rate) / Double(Self.samples)
        let size = 1024 * Self.samples
        var left = [Float](repeating: 0, count: size)
        var right = left
        var bands: [[UInt8]] = Array(repeating: [], count: 4)
        for band in bands.indices { bands[band].reserveCapacity(Int(file.length) / Self.samples + 1) }
        var lows = Self.filter(at: Self.lowest, rate: Double(rate), isHigh: false)
        var highs = Self.filter(at: Self.highest, rate: Double(rate), isHigh: true)
        var (loudest, apart): (Float, Float) = (0, 0)
        var position: Int64 = 0
        while position < file.length {
            try Task.checkCancellation()
            let frames = Int(min(Int64(size), file.length - position))
            try left.withUnsafeMutableBufferPointer { left in
                try right.withUnsafeMutableBufferPointer { right in
                    try file.read(
                        at: position, frames: frames, left: left.baseAddress!, right: right.baseAddress!)
                }
            }
            let both = vDSP.multiply(0.5, vDSP.add(left[..<frames], right[..<frames]))
            apart = max(apart, vDSP.maximumMagnitude(vDSP.subtract(left[..<frames], right[..<frames])))
            loudest = max(loudest, vDSP.maximumMagnitude(left[..<frames]), vDSP.maximumMagnitude(right[..<frames]))
            let low = lows.apply(input: both)
            let high = highs.apply(input: both)
            let middle = vDSP.subtract(vDSP.subtract(both, low), high)
            func add(_ value: Float, to band: Int) {
                bands[band].append(UInt8((min(max(value, 0), 1) * 255).rounded(.up)))
            }
            for start in stride(from: 0, to: frames, by: Self.samples) {
                let part = start..<min(start + Self.samples, frames)
                add(max(vDSP.maximumMagnitude(left[part]), vDSP.maximumMagnitude(right[part])), to: 0)
            }
            for start in stride(from: 0, to: frames, by: Self.samples * Self.coarse) {
                let part = start..<min(start + Self.samples * Self.coarse, frames)
                add(vDSP.maximumMagnitude(low[part]), to: 1)
                add(vDSP.maximumMagnitude(middle[part]), to: 2)
                add(vDSP.maximumMagnitude(high[part]), to: 3)
            }
            position += Int64(frames)
        }
        // 60 dB under the loudest, which nobody would hear
        isMono = apart <= loudest * 0.001
        (values, low, middle, high) = (bands[0], bands[1], bands[2], bands[3])
    }

    /// Between two moments, in seconds, from 0 to 1 and 0 past the end: the
    /// loudest, then the loudest of the lows, middles and highs.
    public func loudest(from: Double, to: Double) -> Float { Float(most(values, perSecond, from, to)) / 255 }
    public func bands(from: Double, to: Double) -> (low: Float, middle: Float, high: Float) {
        let rate = perSecond / Double(Self.coarse)
        return (
            Float(most(low, rate, from, to)) / 255, Float(most(middle, rate, from, to)) / 255,
            Float(most(high, rate, from, to)) / 255
        )
    }

    private func most(_ band: [UInt8], _ perSecond: Double, _ from: Double, _ to: Double) -> UInt8 {
        let (from, to) = (from + offset, to + offset)
        guard to > played.lowerBound, from < played.upperBound else { return 0 }
        let first = max(0, Int(max(from, played.lowerBound) * perSecond))
        let last = min(band.count, max(first + 1, Int(min(to, played.upperBound) * perSecond)))
        guard first < last else { return 0 }
        return band.withUnsafeBufferPointer { band in
            var most: UInt8 = 0
            for place in first..<last { most = max(most, band[place]) }
            return most
        }
    }

    /// A gentle filter, 12 dB an octave.
    private static func filter(at frequency: Double, rate: Double, isHigh: Bool) -> vDSP.Biquad<Float> {
        let turn = 2 * Double.pi * min(frequency / rate, 0.45)
        let alpha = sin(turn) / 2.squareRoot()
        let scale = 1 + alpha
        let edge = (isHigh ? 1 + cos(turn) : 1 - cos(turn)) / scale
        return vDSP.Biquad(
            coefficients: [edge / 2, isHigh ? -edge : edge, edge / 2, -2 * cos(turn) / scale, (1 - alpha) / scale],
            channelCount: 1, sectionCount: 1, ofType: Float.self)!
    }

    // MARK: Saving

    /// The layout is in docs/format.md. Changed whenever what's saved does, so old ones are read again.
    private static let mark = Data("MKPEAKS2".utf8)

    var data: Data {
        var data = Self.mark
        for number in [length, perSecond] {
            withUnsafeBytes(of: number.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(isMono ? 1 : 0)
        for band in [values, low, middle, high] { data.append(contentsOf: band) }
        return data
    }

    init?(_ data: Data) {
        let start = Self.mark.count + 17
        guard data.count >= start, data.prefix(Self.mark.count) == Self.mark else {
            return nil
        }
        let numbers = [0, 8].map { offset in
            data.withUnsafeBytes {
                Double(
                    bitPattern: UInt64(
                        littleEndian: $0.loadUnaligned(fromByteOffset: Self.mark.count + offset, as: UInt64.self)))
            }
        }
        (length, perSecond) = (numbers[0], numbers[1])
        guard perSecond > 0, length >= 0, length * perSecond < Double(data.count) else { return nil }
        isMono = data[data.startIndex + start - 1] == 1
        let bytes = [UInt8](data.dropFirst(start))
        let count = Int((length * perSecond - 1e-6).rounded(.up))
        let few = (count + Self.coarse - 1) / Self.coarse
        guard bytes.count == count + 3 * few else { return nil }
        values = Array(bytes[..<count])
        low = Array(bytes[count..<(count + few)])
        middle = Array(bytes[(count + few)..<(count + 2 * few)])
        high = Array(bytes[(count + 2 * few)...])
    }
}
