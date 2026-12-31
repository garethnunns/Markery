import CoreAudio
import Foundation
import MarkeryEngineCore
import MarkeryModel
import Synchronization

/// Plays a set of stems in time with each other. Its own thread reads the
/// files ahead of the audio thread, so nothing the app does on the main
/// thread can hold playback up.
public final class Player: Sendable {
    public struct Status: Sendable {
        public let position: Int64
        /// When `position` is heard, in host time.
        public let hostTime: UInt64
        public let isPlaying: Bool
        public let underruns: Int
        public let overloads: Int
        public let skips: Int
        public let worstLoad: Float
        /// Why reading stopped, if it did.
        public let failure: String?
    }

    /// A beat for the metronome, in samples.
    public struct Click: Equatable, Sendable {
        public var position: Int64
        public var isBar: Bool

        public init(position: Int64, isBar: Bool) { (self.position, self.isBar) = (position, isBar) }
    }

    private struct State {
        /// In order. Those before a count-in ends are heard in it.
        var clicks: [Click] = []
        /// How much of a count-in there is before the next jump plays.
        var lead: Int64 = 0
        var generation: UInt32 = 0
        /// Where to read from next, once, after a jump.
        var jump: Int64? = 0
        var loop: Range<Int64>?
        var stopped = false
        var failure: String?
    }

    // The engine takes calls from any thread; Swift can't know that.
    nonisolated(unsafe) let engine: OpaquePointer
    private let output = Mutex<UInt?>(nil)
    private let state = Mutex(State())
    private let finished = DispatchSemaphore(value: 0)
    public let sampleRate: Int
    /// The metronome's two sounds, after the stems: along with them, and the
    /// count-in. Nil if there's no room.
    private let clickStem: Int?
    /// The longest stem, in samples.
    public let length: Int64

    /// `readAhead` is in seconds, and so is `least`: how long it plays for, if
    /// the stems are shorter.
    public init(stems: [MediaPart], sampleRate: Int, outputs: Int, readAhead: Double = 2, least: Double = 0) throws {
        let files = try stems.map { try AudioFile($0, sampleRate: sampleRate) }
        let blocks = max(4, Int(readAhead * Double(sampleRate)) / Int(MK_BLOCK_FRAMES))
        clickStem = stems.count + 2 <= Int(MK_MAX_STEMS) ? stems.count : nil
        guard
            let engine = mk_create(
                Int32(sampleRate), Int32(max(1, stems.count + (clickStem == nil ? 0 : 2))), Int32(outputs),
                Int32(blocks))
        else { throw AudioError("Couldn't make an engine for \(stems.count) stems and \(outputs) outputs", 0) }
        self.engine = engine
        self.sampleRate = sampleRate
        length = max(files.map(\.length).max() ?? 0, Int64((least * Double(sampleRate)).rounded()))

        for stem in stride(from: clickStem ?? 0, to: clickStem.map { $0 + 2 } ?? 0, by: 1) {
            mk_set_stem_gain(engine, Int32(stem), 0)
        }

        nonisolated(unsafe) let owned = files  // only the feeder's from here on
        let feeder = Thread { [self] in
            feed(owned)
            finished.signal()
        }
        feeder.name = "Markery feeder"
        feeder.qualityOfService = .userInteractive
        feeder.start()
    }

    /// All of some files, from the start.
    public convenience init(stems: [URL], sampleRate: Int, outputs: Int, readAhead: Double = 2) throws {
        try self.init(
            stems: stems.map { MediaPart($0) }, sampleRate: sampleRate, outputs: outputs, readAhead: readAhead)
    }

    /// Stops everything. A player can't be used after it.
    public func close() {
        stopOutput()
        let wasStopped = state.withLock { s in
            defer { s.stopped = true }
            return s.stopped
        }
        guard !wasStopped else { return }
        finished.wait()
        mk_destroy(engine)
    }

    // Output

    public func startOutput(on device: AudioDevice, muted: Bool = false) throws {
        stopOutput()
        var status: OSStatus = 0
        guard let opened = mk_output_open(engine, device.id, muted, &status) else {
            throw AudioError("Couldn't play on \(device.name)", status)
        }
        output.withLock { $0 = UInt(bitPattern: opened) }
    }

    public func stopOutput() {
        output.withLock { address in
            if let address, let opened = OpaquePointer(bitPattern: address) { mk_output_close(opened) }
            address = nil
        }
    }

    // Transport

    public func play() { mk_set_playing(engine, true) }
    public func pause() { mk_set_playing(engine, false) }

    /// `lead` is how much of a count-in is heard first, with the timeline
    /// waiting where it is.
    public func seek(to position: Int64, lead: Int64 = 0) {
        state.withLock { s in
            s.jump = max(0, position)
            s.lead = clickStem == nil ? 0 : max(0, lead)
            s.generation = mk_flush(engine)
        }
    }

    /// Goes round a range until it's set to nil. Carries on from where it is,
    /// apart from what has been read already.
    public func setLoop(_ range: Range<Int64>?) {
        state.withLock { $0.loop = range.flatMap { $0.isEmpty ? nil : $0 } }
    }

    /// The loop, in seconds.
    var loop: Range<Double>? {
        state.withLock { $0.loop }.map {
            Double($0.lowerBound) / Double(sampleRate)..<Double($0.upperBound) / Double(sampleRate)
        }
    }

    // Mix

    public func setGain(_ gain: Float, stem: Int) { mk_set_stem_gain(engine, Int32(stem), gain) }

    /// The first of a pair of outputs, from 0, or nil for none.
    public func setOutput(_ output: Int?, stem: Int) {
        mk_set_stem_output(engine, Int32(stem), Int32(output ?? -1))
    }

    /// Where the metronome's beats are. A count-in before the start of the track
    /// has ones before 0.
    public func setClicks(_ clicks: [Click]) { state.withLock { $0.clicks = clicks } }

    /// `gain` is for the beats along with the track, and `lead` for the
    /// count-in's.
    public func setMetronome(gain: Float, lead: Float, output: Int?) {
        guard let clickStem else { return }
        for (stem, gain) in [(clickStem, gain), (clickStem + 1, lead)] {
            setGain(gain, stem: stem)
            setOutput(output, stem: stem)
        }
    }

    /// LTC on one output, with nothing else on it, counting from `start` at the track's beginning.
    public func setLTC(output: Int?, start: Timecode, level: Float = 0.5) {
        mk_set_ltc(engine, Int32(output ?? -1), Int32(start.rate.rawValue), Int32(start.frame), level)
    }

    public var status: Status {
        let s = mk_status(engine)
        let o = output.withLock { address in
            address.flatMap { OpaquePointer(bitPattern: $0) }.map { mk_output_status($0) }
        }
        return Status(
            position: s.position, hostTime: s.hostTime, isPlaying: s.playing, underruns: Int(s.underruns),
            overloads: Int(o?.overloads ?? 0), skips: Int(o?.skips ?? 0), worstLoad: o?.worstLoad ?? 0,
            failure: state.withLock { $0.failure })
    }

    /// Where it is, and when that's heard, without the rest of `status`.
    var place: (position: Int64, hostTime: UInt64, isPlaying: Bool) {
        let s = mk_status(engine)
        return (s.position, s.hostTime, s.playing)
    }

    /// The loudest sample since this was last asked, before muting.
    public func takePeak() -> Float { mk_take_peak(engine) }

    /// The same for one stem's left and right, before its gain.
    public func takePeaks(stem: Int) -> SIMD2<Float> {
        .init(mk_take_stem_peak(engine, Int32(stem), 0), mk_take_stem_peak(engine, Int32(stem), 1))
    }

    // The feeder's thread

    private func feed(_ files: [AudioFile]) {
        let sounds = ClickSounds(sampleRate: sampleRate)
        let side = Int(MK_BLOCK_FRAMES)
        var position: Int64 = 0
        var ended = false
        /// How much of the count-in is left, and of the fade into the track after it.
        var (lead, rise): (Int64, Int64) = (0, 0)
        let longestRise = Int64(sampleRate / 200)
        while true {
            let (generation, loop, jumped, stopped, clicks) = state.withLock { s in
                let jump = s.jump
                s.jump = nil
                if jump != nil { lead = s.lead }
                return (s.generation, s.loop, jump, s.stopped, s.clicks)
            }
            if stopped { return }
            if let jumped {
                position = jumped
                ended = false
                rise = lead > 0 ? longestRise : 0
            }
            guard !ended, let block = mk_begin_block(engine) else {
                Thread.sleep(forTimeInterval: 0.004)
                continue
            }

            if lead > 0, let clickStem {
                let frames = min(Int64(side), lead)
                memset(block, 0, (clickStem + 2) * 2 * side * MemoryLayout<Float>.size)
                sounds.write(
                    clicks, at: position - lead, frames: Int(frames), before: position,
                    to: block + (clickStem + 1) * 2 * side)
                mk_commit_wait(engine, position, Int32(frames), generation)
                lead -= frames
                continue
            }

            if let loop, position == loop.upperBound { position = loop.lowerBound }
            var frames = min(Int64(MK_BLOCK_FRAMES), max(0, length - position))
            if let loop, position < loop.upperBound { frames = min(frames, loop.upperBound - position) }
            do {
                for (index, file) in files.enumerated() {
                    let left = block + index * 2 * Int(MK_BLOCK_FRAMES)
                    try file.read(
                        at: position, frames: Int(frames), left: left, right: left + Int(MK_BLOCK_FRAMES))
                }
                if rise > 0 {
                    for index in 0..<(files.count * 2) {
                        for i in 0..<Int(min(rise, frames)) {
                            block[index * side + i] *= Float(longestRise - rise + Int64(i)) / Float(longestRise)
                        }
                    }
                    rise = max(0, rise - frames)
                }
                if let clickStem {
                    let place = block + clickStem * 2 * side
                    memset(place, 0, 4 * side * MemoryLayout<Float>.size)
                    sounds.write(clicks, at: position, frames: Int(frames), to: place)
                }
            } catch {
                state.withLock { $0.failure = "\(error)" }
                frames = 0
            }
            let loops = loop.map { position < $0.upperBound && $0.upperBound <= length } ?? false
            ended = frames == 0 || (position + frames >= length && !loops)
            mk_commit_block(engine, position, Int32(frames), generation, ended)
            position += frames
        }
    }
}
