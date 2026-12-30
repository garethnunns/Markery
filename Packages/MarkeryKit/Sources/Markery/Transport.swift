import Foundation
import MarkeryEngine
import MarkeryModel
import Observation

/// Plays the song that's chosen.
@MainActor @Observable final class Transport {
    private struct Source: Equatable {
        var song: String?
        var parts: [MediaPart]
        var silence = 0.0
        var device: AudioDevice?
    }

    private(set) var isPlaying = false
    /// The song's files are being opened.
    private(set) var isLoading = false
    /// Why it stopped, or can't start.
    private(set) var problem: String?
    /// In seconds.
    private(set) var length = 0.0
    private(set) var devices: [AudioDevice] = []
    private(set) var system: AudioDevice?
    /// The name of the output that was chosen, or nil to follow the Mac's.
    var chosen: String? = UserDefaults.standard.string(forKey: "output") {
        didSet {
            UserDefaults.standard.set(chosen, forKey: "output")
            reload()
        }
    }
    /// Told where it is after a jump.
    @ObservationIgnored var moved: (Double) -> Void = { _ in }
    /// The part that goes round, in seconds. It isn't saved.
    var loop: Range<Double>? { didSet { if loop != oldValue { setLoop(after: oldValue) } } }
    /// Where the playhead is being dragged to.
    var scrub: Double?

    /// Where it is while it isn't playing.
    private var resting = 0.0
    /// Where it was the last time somebody asked while it was playing. Not
    /// watched, or the window would be laid out again each time.
    @ObservationIgnored private var seen = 0.0
    @ObservationIgnored private var player: Player?
    @ObservationIgnored private var source = Source(song: nil, parts: [], device: nil)
    @ObservationIgnored private var stems: [Document.Stem] = []
    @ObservationIgnored private var silence = 0.0
    /// The stems being played, in the player's order.
    @ObservationIgnored private var tracks: [String] = []
    @ObservationIgnored private var hasOutput = false
    /// Counts up, so a player that took too long to make isn't used.
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var playsWhenLoaded = false
    @ObservationIgnored private var stopped = 0
    @ObservationIgnored private var timer: Timer?

    /// The timecode at the start of the song.
    @ObservationIgnored var start = Timecode(frame: 0, rate: .fps25) {
        didSet { if start != oldValue { sendTimecode() } }
    }
    /// What to send as it plays, in order of time.
    @ObservationIgnored var cues: [TimedCue] = [] { didSet { if cues != oldValue { sendTimecode() } } }
    private let out: TimecodeOut
    private let outputs: Outputs

    init(out: TimecodeOut = .shared, outputs: Outputs = .shared) {
        (self.out, self.outputs) = (out, outputs)
        out.add(self)
        outputs.add(self)
        refreshDevices()
    }

    var device: AudioDevice? { chosen.map { name in devices.first { $0.name == name } } ?? system }

    func close() {
        loads += 1
        letGo()
    }

    // MARK: Loading

    /// `silence` is how long a track with nothing in it is, in seconds.
    func load(_ stems: [Document.Stem], song: String?, silence: Double = 0) {
        self.stems = stems
        self.silence = stems.isEmpty && song != nil ? silence : 0
        reload(song: song)
    }

    func refreshDevices() {
        let found = AudioDevice.all()
        if found != devices { devices = found }
        let system = AudioDevice.system()
        if system != self.system { self.system = system }
        let lost = isPlaying ? source.device.flatMap { was in found.contains { $0.id == was.id } ? nil : was } : nil
        if lost != nil { pause() }
        reload()
        if let lost { problem = "\(lost.name) was disconnected." }
    }

    private func reload(song: String? = nil) {
        let song = song ?? source.song
        let new = Source(
            song: stems.isEmpty && silence == 0 ? nil : song, parts: stems.compactMap(\.part), silence: silence,
            device: device)
        guard new != source else { return setMix() }
        // The Mac's output changing doesn't interrupt what's playing.
        if isPlaying, new.song == source.song, new.parts == source.parts, new.silence == source.silence, chosen == nil {
            return setMix()
        }
        // another song starts from its beginning, wherever the last one was
        let at = new.song != source.song ? 0 : isPlaying ? position : resting
        // Another version of what's playing: this one carries on until it's
        // ready, so they can be compared.
        let isSwap =
            isPlaying && player != nil && new.song == source.song && new.device == source.device
            && !(new.parts.isEmpty && silence == 0)
        source = new
        if !isSwap {
            letGo()
            resting = at
            length = 0
        }
        problem = nil
        loads += 1
        let load = loads
        isLoading = false
        guard !new.parts.isEmpty || silence > 0 else { return }
        guard let device = new.device else {
            problem = "\(chosen ?? "An output") isn't connected."
            return
        }
        let wanted = stems.compactMap { stem in stem.part.map { (id: stem.id, part: $0) } }
        // a video can go on after the music, or have no sound at all
        let least = stems.filter { $0.isVideo && $0.url != nil }.map(\.end).max() ?? silence
        isLoading = true
        Task {
            let result = await Task.detached { () -> Result<(Player?, [String]), Error> in
                Result {
                    let playable = wanted.filter { Peaks.canPlay($0.part.url) }
                    if playable.isEmpty, least == 0 { return (nil, []) }
                    let player = try Player(
                        stems: playable.map(\.part), sampleRate: device.sampleRate, outputs: device.outputs,
                        least: least)
                    return (player, playable.map(\.id))
                }
            }.value
            guard load == loads else {
                if case .success((let player?, _)) = result { Self.close(player) }
                return
            }
            isLoading = false
            let resumes = isSwap && isPlaying
            if isSwap {
                let now = position
                letGo()
                resting = now
            }
            switch result {
            case .failure(let error): problem = "This track can't be played: \(error)"
            case .success((let player, let tracks)):
                self.player = player
                self.tracks = tracks
                length = player.map { Double($0.length) / Double($0.sampleRate) } ?? 0
                if player == nil { problem = "None of this track's files can be played." }
                setUpOutputs()
                setMix()
                sendTimecode()
                setLoop(after: nil)
                let isPast = resting >= length
                seek(to: resting)
                if playsWhenLoaded || (resumes && !isPast) { play() }
            }
            playsWhenLoaded = false
        }
    }

    private func letGo() {
        timer?.invalidate()
        isPlaying = false
        playsWhenLoaded = false
        hasOutput = false
        tracks = []
        scrub = nil
        if let player {
            out.letGo(of: player)
            Self.close(player)
        }
        player = nil
    }

    /// Waits for the thread that's reading, so not on the main one.
    private static func close(_ player: Player) { DispatchQueue.global().async { player.close() } }

    // MARK: Mixing

    private func setMix() { for stem in stems { setGain(stem.gain, of: stem) } }

    /// Straight to the engine, for while a fader is moving. `gain` is before
    /// the stem's trim.
    func setGain(_ gain: Double, of stem: Document.Stem) {
        guard let track = tracks.firstIndex(of: stem.id), let player else { return }
        // Timecode carries on whatever is soloed.
        let isAlone = stems.contains { $0.isSolo && !$0.isTimecode }
        let isHeard = !stem.isMuted && (stem.isTimecode || stem.isSolo || !isAlone)
        player.setGain(isHeard ? Float(gain * stem.trim) : 0, track: track)
        // Not played at all if the device hasn't got the output, rather than
        // turning up somewhere it wasn't sent.
        player.setOutput(stem.output < source.device?.outputs ?? 0 ? stem.output : nil, track: track)
    }

    /// Their level, delay and EQ.
    func setUpOutputs() {
        guard let player, let device = source.device else { return }
        for pair in device.pairs { player.setUp(pair: pair, as: outputs[device.name, pair]) }
    }

    // MARK: Timecode

    /// The output's own, from what's been chosen.
    func sendLTC() {
        let outputs = source.device?.outputs ?? 0
        player?.setLTC(
            output: out.ltcOutput.flatMap { $0 < outputs ? $0 : nil }, start: start, level: Float(out.ltcLevel))
    }

    var isSendingTimecode: Bool { player.map(out.isFollowing) ?? false }

    private func sendTimecode() {
        sendLTC()
        if let player { out.follow(player, of: self, start: start, cues: cues) }
    }

    // MARK: Looping

    private func setLoop(after old: Range<Double>?) {
        guard let player else { return }
        let rate = Double(player.sampleRate)
        player.setLoop(
            loop.map { loop in
                let end = min(Int64((loop.upperBound * rate).rounded()), player.length)
                return min(Int64((loop.lowerBound * rate).rounded()), end)..<end
            })
        // It reads about two seconds ahead, so what's been read may go past the
        // new end, or round the old one: read it again from here.
        let at = position
        let isNear = [old, loop].contains { $0.map { at < $0.upperBound && at + 2.5 > $0.upperBound } ?? false }
        if !isPlaying || isNear { player.seek(to: Int64((at * rate).rounded())) }
    }

    // MARK: Playing

    /// Where the playhead is, in seconds. Not watched while it's playing: ask
    /// again for each frame.
    var position: Double {
        if let scrub { return scrub }
        guard isPlaying, let player else { return resting }
        let status = player.status
        guard status.isPlaying else { return seen }
        let ahead = (Double(mach_absolute_time()) - Double(status.hostTime)) * Self.secondsPerTick
        let start = Double(status.position) / Double(player.sampleRate)
        var now = start + ahead
        // The engine's place is a little before or after what's being heard, so
        // only one of them may have gone round.
        if let loop {
            let (first, end) = (loop.lowerBound, loop.upperBound)
            if start < end, now >= end {
                now = first + (now - first).truncatingRemainder(dividingBy: end - first)
            } else if start >= first, start < end, now < first, seen > first {
                now = max(first, now + end - first)
            }
        }
        seen = min(max(0, now), length)
        return seen
    }

    private static let secondsPerTick: Double = {
        var base = mach_timebase_info()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1e9
    }()

    func toggle() { if isPlaying { pause() } else { play() } }

    func play() {
        guard let player, let device = source.device else {
            playsWhenLoaded = (!source.parts.isEmpty || silence > 0) && problem == nil
            return
        }
        if resting >= length { seek(to: loop?.lowerBound ?? 0) }
        if !hasOutput {
            do { try player.startOutput(on: device) } catch {
                problem = "\(error)"
                return
            }
            hasOutput = true
        }
        problem = nil
        seen = resting
        player.play()
        isPlaying = true
        out.follow(player, of: self, start: start, cues: cues)
        stopped = 0
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    func pause() { stop(nil) }

    private func stop(_ reason: String?) {
        resting = position
        player?.pause()
        isPlaying = false
        problem = reason
        timer?.invalidate()
    }

    func seek(to seconds: Double) {
        resting = min(max(0, seconds), length)
        seen = resting
        moved(resting)
        guard let player else { return }
        out.follow(player, of: self, start: start, cues: cues)
        player.seek(to: Int64((resting * Double(player.sampleRate)).rounded()))
    }

    /// The same for a song that may not have loaded yet.
    func begin(at seconds: Double, plays: Bool) {
        if isLoading {
            (resting, seen, playsWhenLoaded) = (seconds, seconds, plays)
            moved(seconds)
        } else {
            seek(to: seconds)
            if plays { play() }
        }
    }

    /// Notices the end of the song, or a file that has gone.
    private func check() {
        guard isPlaying, let player else { return }
        let status = player.status
        if let failure = status.failure { return stop(failure) }
        if status.isPlaying {
            _ = position
            stopped = 0
            return
        }
        // Just after a jump it hasn't started again yet, so it's asked twice.
        stopped += 1
        if stopped > 1, status.position >= player.length {
            stop(nil)
            resting = length
        }
    }
}
