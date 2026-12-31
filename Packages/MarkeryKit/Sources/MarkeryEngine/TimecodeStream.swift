import Foundation
import MarkeryModel

/// Where playback is, from what the engine says about each of its renders.
/// They're a little ahead of what's being heard, so a loop has gone round for
/// the engine before it has for anybody listening.
struct PlayClock {
    struct Moment: Equatable {
        /// In the track.
        var seconds: Double
        /// When that's heard, in seconds of the Mac's own clock.
        var host: Double
        var isPlaying: Bool
        /// How many seconds of track go by in one.
        var speed = 1.0
    }

    /// Each with a number that changes when it hasn't simply carried on.
    private var moments: [(moment: Moment, run: Int)] = []

    mutating func add(_ moment: Moment) {
        guard let last = moments.last else {
            moments = [(moment, 0)]
            return
        }
        guard moment != last.moment else { return }
        let since = last.moment.isPlaying ? (moment.host - last.moment.host) * last.moment.speed : 0
        let carriesOn =
            moment.isPlaying == last.moment.isPlaying && moment.speed == last.moment.speed
            && abs(moment.seconds - last.moment.seconds - since) < 0.005
        moments.append((moment, carriesOn ? last.run : last.run + 1))
        if moments.count > 32 { moments.removeFirst(16) }
    }

    /// The last that has been heard by a time.
    func latest(at host: Double) -> (moment: Moment, run: Int)? {
        moments.last { $0.moment.host <= host } ?? moments.first
    }

    /// Where it last started or jumped to, or as far back as it remembers.
    func start(of run: Int) -> Moment? { moments.first { $0.run == run }?.moment }

    /// When it next starts, stops or jumps, if the engine has said.
    func next(after host: Double) -> Double? {
        guard let now = latest(at: host) else { return nil }
        return moments.first { $0.moment.host > host && $0.run != now.run }?.moment.host
    }
}

/// What to send while a track plays, and when. It's worked out from where the
/// track is each time, so it can't drift.
struct TimecodeStream {
    enum Message: Equatable {
        /// A quarter of a frame, as MTC sends while it runs: the byte after F1.
        case quarter(UInt8)
        /// All of a timecode at once, for MTC to say it has jumped.
        case full(Timecode)
        /// For Art-Net, once a frame.
        case frame(Timecode)
    }

    var clock = PlayClock()
    /// The timecode at the start of the track.
    var start = Timecode(frame: 0, rate: .fps25) { didSet { if start != oldValue { run = nil } } }
    private var run: Int?
    private var quarter: Int64?
    private var frame: Int64?

    private var framesPerSecond: Double { Double(Ticks.perSecond) / Double(start.rate.ticksPerFrame) }

    /// Which frame it is at a time, with how far through.
    private func place(_ now: PlayClock.Moment, _ host: Double) -> Double {
        let seconds = now.seconds + (now.isPlaying ? (host - now.host) * now.speed : 0)
        return Double(start.frame) + max(0, seconds) * framesPerSecond
    }

    mutating func messages(at host: Double) -> [Message] {
        guard let (now, run) = clock.latest(at: host) else { return [] }
        let place = place(now, host)
        let whole = Int64((place + 1e-6).rounded(.down))
        var messages: [Message] = []
        // Eight quarters make up a timecode, over two frames, and start on an
        // even one. A thread is never woken quite on time, so just after will do.
        let next = Int64((place / 2 - 0.05).rounded(.up)) * 8
        if run != self.run {
            self.run = run
            messages.append(.full(Timecode(frame: whole, rate: start.rate)))
            quarter = next
            frame = nil
        }
        guard now.isPlaying, now.speed > 0 else { return messages }
        if frame != whole {
            frame = whole
            messages.append(.frame(Timecode(frame: whole, rate: start.rate)))
        }
        // Held up for longer than it can catch up from.
        if let quarter, place * 4 - Double(quarter) > 8 { self.quarter = next }
        while let quarter, Double(quarter) <= place * 4 + 1e-6 {
            messages.append(.quarter(Self.quarter(quarter, rate: start.rate)))
            self.quarter = quarter + 1
        }
        return messages
    }

    /// When there'll next be something, if it carries on as it is.
    func next(after host: Double) -> Double? {
        let change = clock.next(after: host)
        guard let (now, _) = clock.latest(at: host), now.isPlaying, now.speed > 0 else { return change }
        let quarter = quarter.map { Double($0) / 4 } ?? .infinity
        let place = min(quarter, frame.map { Double($0 + 1) } ?? .infinity)
        guard place.isFinite else { return change }
        let due = now.host + ((place - Double(start.frame)) / framesPerSecond - now.seconds) / now.speed
        return min(due, change ?? due)
    }

    private static func quarter(_ count: Int64, rate: TimecodeRate) -> UInt8 {
        let piece = Int(count % 8)
        let (h, m, s, f) = Timecode(frame: count / 8 * 2, rate: rate).fields
        let values = [f & 15, f >> 4, s & 15, s >> 4, m & 15, m >> 4, h & 15, h >> 4 | rate.rawValue << 1]
        return UInt8(piece << 4 | values[piece])
    }
}

extension Timecode {
    /// An ArtTimeCode packet, for Art-Net's port, 6454.
    var artNet: [UInt8] {
        let (h, m, s, f) = fields
        return Array("Art-Net\0".utf8) + [0x00, 0x97, 0, 14, 0, 0] + [f, s, m, h, rate.rawValue].map(UInt8.init)
    }

    /// What goes between F0 and F7 for an MTC full frame.
    var fullFrame: [UInt8] {
        let (h, m, s, f) = fields
        return [0x7F, 0x7F, 0x01, 0x01] + [rate.rawValue << 5 | h, m, s, f].map(UInt8.init)
    }
}
