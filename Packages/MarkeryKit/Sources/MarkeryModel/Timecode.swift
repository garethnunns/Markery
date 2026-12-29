/// The rates LTC, MTC and Art-Net can all describe.
public enum TimecodeRate: Int, CaseIterable, Codable, Sendable {
    // The raw values are MTC's and Art-Net's own, and the engine's.
    case fps24 = 0
    case fps25 = 1
    case fps2997Drop = 2
    case fps30 = 3

    /// Frames counted in a second of timecode.
    public var name: String {
        switch self {
        case .fps24: "24"
        case .fps25: "25"
        case .fps2997Drop: "29.97 drop"
        case .fps30: "30"
        }
    }

    public var nominal: Int64 {
        switch self {
        case .fps24: 24
        case .fps25: 25
        case .fps2997Drop, .fps30: 30
        }
    }

    public var isDrop: Bool { self == .fps2997Drop }

    public var ticksPerFrame: Int64 {
        isDrop ? Ticks.perSecond * 1001 / 30_000 : Ticks.perSecond / nominal
    }

    public var framesPerDay: Int64 { isDrop ? 2_589_408 : nominal * 86_400 }
}

/// A frame of timecode, counted from 00:00:00:00.
public struct Timecode: Hashable, Sendable {
    public var frame: Int64
    public var rate: TimecodeRate

    public init(frame: Int64, rate: TimecodeRate) {
        self.frame = frame
        self.rate = rate
    }

    /// The frame a moment falls in.
    public init(at time: Ticks, rate: TimecodeRate) {
        self.init(frame: time.value.floorDivided(by: rate.ticksPerFrame), rate: rate)
    }

    public init(hours: Int, minutes: Int, seconds: Int, frames: Int, rate: TimecodeRate) {
        var frame = Int64(hours * 3600 + minutes * 60 + seconds) * rate.nominal + Int64(frames)
        if rate.isDrop {
            let total = Int64(hours * 60 + minutes)
            frame -= 2 * (total - total / 10)
        }
        self.init(frame: frame, rate: rate)
    }

    /// Reads `01:00:10:12`, or with a `;` before the frames. Nil for anything
    /// that isn't a real frame at this rate, the dropped ones included.
    public init?(_ text: String, rate: TimecodeRate) {
        let parts = text.split(omittingEmptySubsequences: false) { $0 == ":" || $0 == ";" }.map { Int($0) }
        guard parts.count == 4, let h = parts[0], let m = parts[1], let s = parts[2], let f = parts[3],
            (0..<24).contains(h), (0..<60).contains(m), (0..<60).contains(s), (0..<Int(rate.nominal)).contains(f),
            !(rate.isDrop && s == 0 && f < 2 && m % 10 != 0)
        else { return nil }
        self.init(hours: h, minutes: m, seconds: s, frames: f, rate: rate)
    }

    /// One from a project. If the frame rate has changed since, and there's no
    /// such frame any more, it's the first of its second. Nothing is midnight.
    public init(saved text: String, rate: TimecodeRate) {
        let parts = text.split { $0 == ":" || $0 == ";" }
        let second = parts.prefix(3).joined(separator: ":")
        self =
            [text, second + ":00", second + ":02"].lazy.compactMap { Timecode($0, rate: rate) }.first
            ?? Timecode(frame: 0, rate: rate)
    }

    public var time: Ticks { Ticks(frame * rate.ticksPerFrame) }

    /// What a clock shows, which goes back to zero at midnight.
    public var fields: (hours: Int, minutes: Int, seconds: Int, frames: Int) {
        let day = rate.framesPerDay
        var n = ((frame % day) + day) % day
        if rate.isDrop {
            // 17,982 frames in ten minutes, 1,798 in each but the first
            let (tens, rest) = n.quotientAndRemainder(dividingBy: 17_982)
            n += 18 * tens + (rest >= 2 ? 2 * ((rest - 2) / 1_798) : 0)
        }
        let seconds = n / rate.nominal
        return (Int(seconds / 3600), Int(seconds / 60 % 60), Int(seconds % 60), Int(n % rate.nominal))
    }
}

extension Timecode: CustomStringConvertible {
    public var description: String {
        let (h, m, s, f) = fields
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        return "\(two(h)):\(two(m)):\(two(s))\(rate.isDrop ? ";" : ":")\(two(f))"
    }
}
