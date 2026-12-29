import Accelerate
import Foundation

/// How loud a file is all the way through, to draw it with.
public struct Peaks: Sendable {
    static let samples = 256
    /// The loudest sample, of either side, in each 256.
    public let values: [Float]
    /// In seconds.
    public let length: Double
    private let perSecond: Double

    /// Whether the engine can play a file, without reading it all.
    public static func canPlay(_ url: URL) -> Bool { (try? AudioFile.about(url)) != nil }

    /// Reads the whole file, so it runs away from the main thread. Stops if
    /// the task it's in is cancelled.
    public static func read(_ url: URL) async throws -> Peaks { try Peaks(url) }

    init(_ url: URL) throws {
        let rate = Int(try AudioFile.about(url).rate)
        let file = try AudioFile(url: url, sampleRate: rate)
        length = Double(file.length) / Double(rate)
        perSecond = Double(rate) / Double(Self.samples)
        let size = 256 * Self.samples
        var left = [Float](repeating: 0, count: size)
        var right = left
        var values: [Float] = []
        values.reserveCapacity(Int(file.length) / Self.samples + 1)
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
            for start in stride(from: 0, to: frames, by: Self.samples) {
                let part = start..<min(start + Self.samples, frames)
                values.append(max(vDSP.maximumMagnitude(left[part]), vDSP.maximumMagnitude(right[part])))
            }
            position += Int64(frames)
        }
        self.values = values
    }

    /// The loudest between two moments, in seconds: 0 past the end.
    public func loudest(from: Double, to: Double) -> Float {
        let first = max(0, Int(from * perSecond))
        let last = min(values.count, max(first + 1, Int(to * perSecond)))
        return first < last ? vDSP.maximum(values[first..<last]) : 0
    }
}
