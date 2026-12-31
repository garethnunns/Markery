import Foundation
import MarkeryModel

/// A stretch of LTC in a file that counts up without a break or a jump.
public struct TimecodeRun: Equatable, Sendable {
    /// Where in the file its first whole frame starts and its last one ends, in
    /// seconds.
    public let start: Double
    public let end: Double
    /// The first frame's number.
    public let first: Timecode
    /// Frames in a second of the file. 23.976 is counted as 24 is, so the
    /// timecode's own rate doesn't say.
    public let fps: Double

    /// The timecode at the start of the file, if it had been running then, in
    /// frames. It's below zero when the timecode starts from nothing later on.
    public var offset: Int64 { first.frame - Int64((start * fps).rounded()) }

    public var offsetText: String {
        (offset < 0 ? "-" : "") + Timecode(frame: abs(offset), rate: first.rate).description
    }

    /// Where in the file it gets to a moment of timecode, whether or not it
    /// ever does.
    public func seconds(at timecode: Timecode) -> Double {
        start + Double(timecode.frame - first.frame) / fps
    }

    /// The runs in a track's part of a file, by where they are in the track.
    public static func runs(_ runs: [TimecodeRun], in part: MediaPart) -> [TimecodeRun] {
        let offset = part.offset.seconds
        let until = part.length.map { ($0 + part.time).seconds } ?? .infinity
        return runs.compactMap { run in
            // from the first whole frame
            let cut = max(0, ((part.start.seconds - run.start) * run.fps - 1e-6).rounded(.up))
            let made = TimecodeRun(
                start: run.start + cut / run.fps - offset, end: min(run.end - offset, until),
                first: Timecode(frame: run.first.frame + Int64(cut), rate: run.first.rate), fps: run.fps)
            return made.end > made.start ? made : nil
        }
    }

    /// Reads all the timecode in a file. Away from the main thread, and stops
    /// if the task it's in is cancelled.
    public static func read(_ url: URL, channels: [Int]? = nil) async throws -> [TimecodeRun] {
        let rate = Int(try AudioFile.about(url).rate)
        let file = try AudioFile(MediaPart(url, channels: channels), sampleRate: rate)
        let size = 65_536
        var left = [Float](repeating: 0, count: size)
        var right = left
        // It can be on either side, with something else on the other.
        var sides = [LTCReader(rate: Double(rate)), LTCReader(rate: Double(rate))]
        var position: Int64 = 0
        while position < file.length {
            try Task.checkCancellation()
            let frames = Int(min(Int64(size), file.length - position))
            try left.withUnsafeMutableBufferPointer { left in
                try right.withUnsafeMutableBufferPointer { right in
                    try file.read(at: position, frames: frames, left: left.baseAddress!, right: right.baseAddress!)
                    sides[0].read(UnsafeBufferPointer(rebasing: left[..<frames]))
                    if !file.mono { sides[1].read(UnsafeBufferPointer(rebasing: right[..<frames])) }
                }
            }
            position += Int64(frames)
        }
        return runs(of: sides[1].frames.count > sides[0].frames.count ? sides[1].frames : sides[0].frames)
    }

    /// Which of a file's channels have timecode on, counted from 1, going by a
    /// few seconds of it here and there. Recorders and OBS put it beside the
    /// sound.
    public static func channels(in url: URL) -> [Int] {
        guard let about = try? AudioFile.about(url), about.frames > 0 else { return [] }
        let rate = Int(about.rate)
        let size = rate
        // a show has gaps between its tracks
        let parts = Double(about.frames) / about.rate > 1_200 ? 12 : 3
        let places = Set((0..<parts).map { about.frames * Int64(2 * $0 + 1) / Int64(2 * parts) / Int64(size) }).sorted()
        var left = [Float](repeating: 0, count: size)
        var right = left
        return (1...max(1, min(about.channels, 16))).filter { channel in
            guard let file = try? AudioFile(MediaPart(url, channels: [channel]), sampleRate: rate) else { return false }
            return places.contains { place in
                var reader = LTCReader(rate: Double(rate))
                left.withUnsafeMutableBufferPointer { left in
                    right.withUnsafeMutableBufferPointer { right in
                        let read: Void? = try? file.read(
                            at: place * Int64(size), frames: size, left: left.baseAddress!, right: right.baseAddress!)
                        if read != nil { reader.read(UnsafeBufferPointer(left)) }
                    }
                }
                // this much of it can't be by chance
                return runs(of: reader.frames).contains { $0.end - $0.start > 0.3 }
            }
        }
    }

    static func runs(of frames: [LTCReader.Frame]) -> [TimecodeRun] {
        // LTC has nothing to check a frame by, so one that doesn't follow on
        // from its neighbours either side is a misread.
        let sure = frames.indices.filter { i in
            (i > 0 && frames[i].follows(frames[i - 1])) || (i + 1 < frames.count && frames[i + 1].follows(frames[i]))
        }.map { frames[$0] }
        var runs: [TimecodeRun] = []
        var from = 0
        for i in sure.indices where i + 1 == sure.count || !sure[i + 1].follows(sure[i]) {
            let (first, last) = (sure[from], sure[i])
            from = i + 1
            let counted = Double(last.code.frame - first.code.frame)
            // too short to say how fast it's counting
            guard counted > 0 else { continue }
            let measured = counted / (last.start - first.start)
            let known = [24_000.0 / 1001, 24, 25, 30_000.0 / 1001, 30]
            let nearest = known.min { abs($0 - measured) < abs($1 - measured) }!
            runs.append(
                TimecodeRun(
                    start: first.start, end: last.end, first: first.code,
                    // one that has been sped up or slowed down is as it's found
                    fps: abs(nearest / measured - 1) < 0.002 ? nearest : measured))
        }
        return runs
    }
}

/// Finds frames of LTC in a signal, from its edges alone: each bit starts with
/// one, and a 1 has another half way through.
struct LTCReader {
    struct Frame {
        let start: Double
        let end: Double
        let code: Timecode

        /// Whether this is where the timecode would have got to since another,
        /// with no more than a moment lost between them.
        func follows(_ other: Frame) -> Bool {
            let length = (end - start + other.end - other.start) / 2
            return code.rate == other.code.rate && start - other.end < 0.5
                && abs(Double(code.frame - other.code.frame) - (start - other.start) / length) < 0.75
        }
    }

    private(set) var frames: [Frame] = []
    private let rate: Double
    /// Samples in half a bit. It's followed as it changes, within what can be
    /// timecode.
    private var half: Double
    private let halves: ClosedRange<Double>
    private let decay: Float

    private var position = 0.0
    private var last: Float = 0
    private var peak: Float = 0
    /// 1 or -1, or 0 while there's no signal.
    private var side: Float = 0
    /// Where the signal last went through zero.
    private var crossing = 0.0
    private var edge = 0.0
    /// Where a 1 started, once half of it has been seen.
    private var started: Double?

    /// The last 80 bits, the newest at the top: the frame, then its sync word.
    private var bits: UInt64 = 0
    private var sync: UInt16 = 0
    private var count = 0
    private var starts = [Double](repeating: 0, count: 80)

    init(rate: Double) {
        self.rate = rate
        half = rate / (27 * 160)
        halves = rate / (40 * 160)...rate / (18 * 160)
        decay = Float(exp(-1 / (rate * 0.05)))
    }

    /// How much it has read.
    var seconds: Double { position / rate }

    /// The frames found since the last time this was asked.
    mutating func take() -> [Frame] {
        defer { frames.removeAll(keepingCapacity: true) }
        return frames
    }

    mutating func read(_ samples: UnsafeBufferPointer<Float>) {
        for sample in samples {
            if (sample < 0) != (last < 0) { crossing = position - 1 + Double(last / (last - sample)) }
            peak = max(abs(sample), peak * decay)
            // Far enough from zero that noise near it isn't taken for an edge.
            let least = max(peak * 0.2, 0.002)
            if side != 0, position - edge > half * 6 { side = 0 }
            if abs(sample) > least, side != (sample < 0 ? -1 : 1) {
                let wasSilent = side == 0
                side = sample < 0 ? -1 : 1
                if wasSilent {
                    lose()
                    // the last time through zero could be long before
                    edge = max(crossing, position - half)
                } else {
                    found(crossing)
                }
            }
            last = sample
            position += 1
        }
    }

    private mutating func lose() {
        started = nil
        count = 0
    }

    private mutating func found(_ next: Double) {
        let length = next - edge
        let from = edge
        edge = next
        if length > half * 3 || length < half * 0.4 { return lose() }
        let isLong = length > half * 1.5
        half = min(max(half + 0.1 * (length / (isLong ? 2 : 1) - half), halves.lowerBound), halves.upperBound)
        if isLong {
            // Half a 1 can't be followed by a 0: they were being paired wrongly.
            if started != nil { lose() }
            add(false, from: from, to: next)
        } else if let start = started {
            started = nil
            add(true, from: start, to: next)
        } else {
            started = from
        }
    }

    private mutating func add(_ bit: Bool, from start: Double, to end: Double) {
        starts.withUnsafeMutableBufferPointer { $0[count % 80] = start }
        count += 1
        bits = bits >> 1 | UInt64(sync & 1) << 63
        sync = sync >> 1 | (bit ? 0x8000 : 0)
        guard sync == 0xBFFC, count >= 80 else { return }
        // the oldest of the 80 is where the next will go
        let start = starts[count % 80]
        guard let code = code(perSecond: rate / (end - start)) else { return }
        frames.append(Frame(start: start / rate, end: end / rate, code: code))
    }

    private func code(perSecond: Double) -> Timecode? {
        func number(_ place: Int, _ size: Int) -> Int { Int(bits >> UInt64(place)) & (1 << size - 1) }
        func two(_ units: Int, _ tens: Int, _ size: Int) -> Int? {
            let unit = number(units, 4)
            return unit < 10 ? unit + 10 * number(tens, size) : nil
        }
        guard let h = two(48, 56, 2), let m = two(32, 40, 3), let s = two(16, 24, 3), let f = two(0, 8, 2) else {
            return nil
        }
        let rate: TimecodeRate =
            perSecond < 24.5 ? .fps24 : perSecond < 27.5 ? .fps25 : number(10, 1) == 1 ? .fps2997Drop : .fps30
        // through text, as that's what turns away a time that can't be
        return Timecode("\(h):\(m):\(s):\(f)", rate: rate)
    }
}
