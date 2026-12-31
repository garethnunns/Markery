import MarkeryModel

/// Something to send at a moment in a track.
public struct TimedCue: Equatable, Sendable {
    /// In the track.
    public var seconds: Double
    /// How long a note is held.
    public var length: Double
    public var message: CueMessage.Ready

    public init(seconds: Double, length: Double = 0, message: CueMessage.Ready) {
        self.seconds = seconds
        self.length = length
        self.message = message
    }
}

/// Which cues to send as a track plays. They go when the playhead gets to them,
/// and not when it's moved past them.
struct CueStream {
    enum Message: Equatable {
        case start(CueMessage.Ready)
        /// The end of a note.
        case end(channel: UInt8, note: UInt8)
    }
    private struct Held {
        var channel: UInt8
        var note: UInt8
        /// On the Mac's clock.
        var until: Double
    }

    /// Following timecode puts the playhead right by less than this. It's no
    /// jump: what was sent isn't sent again, and nothing is missed out.
    static let correction = 0.2
    /// For a marker with no length.
    static let shortest = 0.1

    /// In order of time.
    var cues: [TimedCue] = []
    /// What's going round, in seconds. The engine only says it has gone round
    /// at its next render, which would be late for a cue at the start.
    var loop: Range<Double>?
    private var run: Int?
    /// How far through the track it has sent.
    private var done: Double?
    /// When it was last playing.
    private var played = -Double.infinity
    private var held: [Held] = []

    mutating func messages(at host: Double, _ clock: PlayClock) -> [Message] {
        guard let (now, run) = clock.latest(at: host), now.isPlaying, now.speed > 0 else {
            return release { _ in true }
        }
        let (place, hasWrapped) = place(now, host)
        let isNew = run != self.run
        self.run = run
        // A jump is a stop and a start to the engine, for a moment.
        if host - played > 0.5 { done = nil }
        played = host
        var messages: [Message] = []
        let from: Double
        var takesFirst = false
        if let loop, let last = done, hasWrapped, place < last {
            messages += start(after: last, before: loop.upperBound, host, now.speed)
            // as if they'd been played to their ends
            messages += release { _ in true }
            from = loop.lowerBound - 0.0005
            takesFirst = true
        } else if let done, !isNew || abs(place - done) < Self.correction {
            // Held up for longer than it's any use to catch up from.
            from = max(done, place - 1)
        } else {
            messages += release { _ in true }
            // It starts at a whole sample, which can be just after the marker.
            from = (clock.start(of: run)?.seconds ?? now.seconds) - 0.0005
            takesFirst = true
        }
        messages += release { $0.until <= host }
        messages += start(after: takesFirst ? from.nextDown : from, before: place.nextUp, host, now.speed)
        done = max(from, place)
        return messages
    }

    /// Where it is, and whether that's round the loop since the engine last said.
    private func place(_ now: PlayClock.Moment, _ host: Double) -> (Double, hasWrapped: Bool) {
        let place = now.seconds + (host - now.host) * now.speed
        guard let loop, now.seconds < loop.upperBound, place >= loop.upperBound else { return (place, false) }
        let length = loop.upperBound - loop.lowerBound
        return (loop.lowerBound + (place - loop.lowerBound).truncatingRemainder(dividingBy: length), true)
    }

    private mutating func start(after: Double, before: Double, _ host: Double, _ speed: Double) -> [Message] {
        var messages: [Message] = []
        for cue in cues[first(from: after.nextUp)...].prefix(while: { $0.seconds < before }) {
            if case .note(let channel, let note, _) = cue.message {
                messages += release { $0.channel == channel && $0.note == note }
                held.append(
                    Held(channel: channel, note: note, until: host + max(Self.shortest, cue.length) / speed))
            }
            messages.append(.start(cue.message))
        }
        return messages
    }

    /// Ends the notes that are held, for when nothing will come after.
    mutating func finish() -> [Message] {
        (run, done) = (nil, nil)
        return release { _ in true }
    }

    /// When there'll next be something, if it carries on as it is.
    func next(after host: Double, _ clock: PlayClock) -> Double? {
        let change = clock.next(after: host)
        guard let (now, _) = clock.latest(at: host), now.isPlaying, now.speed > 0 else { return change }
        let place = place(now, host).0
        let end = held.map(\.until).min()
        let due = { (seconds: Double) in host + (seconds - place) / now.speed }
        let index = first(from: max(done ?? place, place).nextUp)
        let cue = index < cues.count ? due(cues[index].seconds) : nil
        let turn = loop.flatMap { place < $0.upperBound ? due($0.upperBound) : nil }
        return [change, end, cue, turn].compactMap(\.self).min()
    }

    private mutating func release(_ which: (Held) -> Bool) -> [Message] {
        guard !held.isEmpty else { return [] }
        let ending = held.filter(which)
        held.removeAll(where: which)
        return ending.map { .end(channel: $0.channel, note: $0.note) }
    }

    /// The first cue at or after a moment.
    private func first(from seconds: Double) -> Int {
        var (low, high) = (0, cues.count)
        while low < high {
            let middle = (low + high) / 2
            if cues[middle].seconds < seconds { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
