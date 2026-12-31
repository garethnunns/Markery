import Foundation
import MarkeryEngine
import MarkeryModel
import Observation

/// Plays the track that's chosen.
@MainActor @Observable final class Transport {
    private struct Source: Equatable {
        var track: String?
        var parts: [MediaPart]
        var silence = 0.0
        var rig: Rig?
    }

    private(set) var isPlaying = false {
        didSet { if isPlaying != oldValue { OtherMusic.shared.set(self, isPlaying: isPlaying) } }
    }
    /// The track's files are being opened.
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
    @ObservationIgnored private var source = Source(track: nil, parts: [], rig: nil)
    @ObservationIgnored private var stems: [Document.Stem] = []
    @ObservationIgnored private var silence = 0.0
    /// The stems being played, in the player's order.
    @ObservationIgnored private var loaded: [String] = []
    @ObservationIgnored private var hasOutput = false
    /// What it plays on, if that's more than one device.
    @ObservationIgnored private var joined: JoinedDevice?
    /// Counts up, so a player that took too long to make isn't used.
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var playsWhenLoaded = false
    @ObservationIgnored private var stopped = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let meters = Meters()

    /// The timecode at the start of the track.
    @ObservationIgnored var start = Timecode(frame: 0, rate: .fps25) {
        didSet { if start != oldValue { sendTimecode() } }
    }
    /// The beats the metronome clicks on.
    @ObservationIgnored var tempo = TempoMap() { didSet { if tempo != oldValue { setClicks() } } }
    /// It was last started with a count-in, so that what's left of it isn't
    /// heard the next time.
    @ObservationIgnored private var hasCounted = false
    /// What to send as it plays, in order of time.
    @ObservationIgnored var cues: [TimedCue] = [] { didSet { if cues != oldValue { sendTimecode() } } }
    private let out: TimecodeOut
    private let outputs: Outputs
    private let routes: Routes

    init(out: TimecodeOut = .shared, outputs: Outputs = .shared, routes: Routes = .shared) {
        (self.out, self.outputs, self.routes) = (out, outputs, routes)
        out.add(self)
        outputs.add(self)
        routes.add(self)
        refreshDevices()
    }

    /// What Main plays on.
    var device: AudioDevice? { chosen.map { name in devices.first { $0.name == name } } ?? system }

    /// The others that something is sent to, connected or not.
    private var others: Set<String> {
        var names = Set(routes.stems.values.compactMap(\.device))
        if routes.metronome.isUsed, let device = routes.metronome.device { names.insert(device) }
        if out.ltcOutput != nil, let device = out.ltcDevice { names.insert(device) }
        return names.subtracting([device?.name].compactMap(\.self))
    }

    private var rig: Rig? {
        let others = others
        return device.map { main in
            Rig(main: main, others: others.sorted().compactMap { name in devices.first { $0.name == name } })
        }
    }

    /// Where a route goes, if that's connected and has those outputs.
    func device(for route: Routes.Route) -> AudioDevice? {
        let device = route.device.map { name in devices.first { $0.name == name } } ?? self.device
        return device.flatMap { route.pair < $0.pairs.count ? $0 : nil }
    }

    /// Types of stem in this track that are sent to something that isn't there.
    var lost: [(stem: String, device: String)] {
        var seen: Set<String> = []
        let click = routes.metronome
        let isClickLost =
            click.isUsed && click.pair.map { device(for: .init(device: click.device, pair: $0)) == nil } ?? false
        let clicks = isClickLost ? [("The metronome", click.device ?? device?.name ?? "its output")] : []
        return clicks
            + stems.compactMap { stem in
                guard stem.output == nil, let route = routes.route(for: stem.type?.id), device(for: route) == nil,
                    seen.insert(stem.type?.id ?? "").inserted
                else { return nil }
                return (stem.type?[.name] ?? stem.name, route.device ?? device?.name ?? "Its output")
            }
    }

    func routesChanged() {
        reload()
        sendLTC()
    }

    func close() {
        loads += 1
        letGo()
    }

    // MARK: Loading

    /// `silence` is how long a track with nothing in it is, in seconds.
    func load(_ stems: [Document.Stem], track: String?, silence: Double = 0) {
        self.stems = stems
        self.silence = stems.isEmpty && track != nil ? silence : 0
        reload(track: track)
    }

    func refreshDevices() {
        let found = AudioDevice.all()
        if found != devices { devices = found }
        let system = AudioDevice.system()
        if system != self.system { self.system = system }
        let lost =
            isPlaying
            ? source.rig.flatMap { rig in
                let was = rig.main
                return found.contains { $0.id == was.id } ? nil : was
            } : nil
        if lost != nil { pause() }
        reload()
        if let lost { problem = "\(lost.name) was disconnected." }
    }

    private func reload(track: String? = nil) {
        let track = track ?? source.track
        let new = Source(
            track: stems.isEmpty && silence == 0 ? nil : track, parts: stems.compactMap(\.part), silence: silence,
            rig: rig)
        guard new != source else { return setMix() }
        // The Mac's output changing doesn't interrupt what's playing.
        if isPlaying, new.track == source.track, new.parts == source.parts, new.silence == source.silence,
            chosen == nil,
            let was = source.rig, was.main != device, was.devices.allSatisfy(devices.contains)
        {
            return setMix()
        }
        // another track starts from its beginning, wherever the last one was
        let at = new.track != source.track ? 0 : isPlaying ? position : resting
        // Another version of what's playing: this one carries on until it's
        // ready, so they can be compared.
        let isSwap =
            isPlaying && player != nil && new.track == source.track && new.rig == source.rig
            && !(new.parts.isEmpty && silence == 0)
        // With another device to play on as well, or one fewer, it carries on
        // after a moment.
        let carriesOn = isPlaying && new.track == source.track && new.rig?.main == source.rig?.main
        source = new
        if !isSwap {
            letGo()
            playsWhenLoaded = carriesOn
            resting = at
            length = 0
        }
        problem = nil
        loads += 1
        let load = loads
        isLoading = false
        guard !new.parts.isEmpty || silence > 0 else { return }
        guard let rig = new.rig else {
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
                        stems: playable.map(\.part), sampleRate: rig.main.sampleRate, outputs: rig.outputs,
                        least: least)
                    return (player, playable.map(\.id))
                }
            }.value
            guard load == loads else {
                if case .success((let player?, _)) = result { Self.close(player, nil) }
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
            case .success((let player, let loaded)):
                self.player = player
                self.loaded = loaded
                length = player.map { Double($0.length) / Double($0.sampleRate) } ?? 0
                if player == nil { problem = "None of this track's files can be played." }
                setUpOutputs()
                setClicks()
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
        loaded = []
        scrub = nil
        if let player {
            out.letGo(of: player)
            Self.close(player, joined)
        }
        (player, joined) = (nil, nil)
    }

    /// Waits for the thread that's reading, so not on the main one.
    private static func close(_ player: Player, _ joined: JoinedDevice?) {
        // the device has to be there until nothing plays on it
        DispatchQueue.global().async { withExtendedLifetime(joined) { player.close() } }
    }

    // MARK: Mixing

    private func setMix() {
        for stem in stems { setGain(stem.gain, of: stem) }
        guard let player, let rig = source.rig else { return }
        let click = routes.metronome
        let pair = click.pair ?? routes.pair(on: rig.main.name)
        player.setMetronome(
            gain: click.isOn ? Float(click.level) : 0, lead: Float(click.level),
            output: rig.output(pair * 2, of: click.pair == nil ? nil : click.device))
    }

    /// From well before the start of the track, for a count-in.
    private func setClicks() {
        guard let player else { return }
        let lines = tempo.isEmpty ? [] : tempo.lines(from: -Self.longestCount, to: length, .beats(1))
        player.setClicks(
            lines.map { .init(position: Int64(($0.seconds * Double(player.sampleRate)).rounded()), isBar: $0.isBar) })
    }

    private static let longestCount = 60.0

    /// How long a count-in to somewhere is, in seconds: the beats of the bars
    /// just before it, so that the track comes in on the next one.
    func countIn(to seconds: Double) -> Double {
        let bars = routes.metronome.bars
        guard bars > 0, let signature = tempo.signature(at: seconds) else { return 0 }
        let before = tempo.lines(from: seconds - Self.longestCount, to: seconds - 0.001, .beats(1))
            .suffix(bars * signature.beats)
        // a moment first, as sound fades in
        return before.first.map { seconds - $0.seconds + 0.02 } ?? 0
    }

    /// Straight to the engine, for while a fader is moving. `gain` is before
    /// the stem's trim.
    func setGain(_ gain: Double, of stem: Document.Stem) {
        guard let channel = loaded.firstIndex(of: stem.id), let player else { return }
        let (output, level) = place(of: stem)
        player.setGain(Self.isHeard(stem, among: stems) ? Float(gain * stem.trim * level) : 0, stem: channel)
        // Not played at all if the device hasn't got the output, rather than
        // turning up somewhere it wasn't sent.
        player.setOutput(output, stem: channel)
    }

    /// Whether its mute and what's soloed let it through.
    static func isHeard(_ stem: Document.Stem, among stems: [Document.Stem]) -> Bool {
        // Timecode carries on whatever is soloed.
        let isAlone = stems.contains { $0.isSolo && !$0.isTimecode }
        return !stem.isMuted && (stem.isTimecode || stem.isSolo || !isAlone)
    }

    /// How loud a stem's two sides are now, before its trim and level.
    func levels(of stem: Document.Stem) -> SIMD2<Double> {
        meters.levels(of: stem.id) {
            guard let player else { return [:] }
            return loaded.enumerated().reduce(into: [:]) {
                $0[$1.element] = SIMD2<Double>(player.takePeaks(stem: $1.offset))
            }
        }
    }

    /// Which of the rig's outputs a stem plays on, and what its level is
    /// multiplied by there. Main's level isn't for ones with a place of their
    /// own.
    private func place(of stem: Document.Stem) -> (output: Int?, level: Double) {
        guard let rig = source.rig else { return (nil, 0) }
        if let own = stem.output { return (rig.output(own, of: nil), 1) }
        if let route = routes.route(for: stem.type?.id) {
            return (rig.output(route.pair * 2, of: route.device), route.gain)
        }
        if stem.isTimecode { return (nil, 0) }
        return (rig.output(routes.pair(on: rig.main.name) * 2, of: nil), routes.isMuted ? 0 : routes.level)
    }

    /// Their level, delay and EQ.
    func setUpOutputs() {
        guard let player, let rig = source.rig else { return }
        for device in rig.devices {
            // a second device with an odd number has no pairs to set up
            guard let base = rig.base(of: device.name), base % 2 == 0 else { continue }
            for pair in device.pairs {
                var setup = outputs[device.name, pair]
                setup.source = setup.source.map { $0 + base / 2 }
                player.setUp(pair: base / 2 + pair, as: setup)
            }
        }
    }

    // MARK: Timecode

    /// The output's own, from what's been chosen.
    func sendLTC() {
        let output = out.ltcOutput.flatMap { source.rig?.output($0, of: out.ltcDevice) }
        player?.setLTC(
            output: output, start: start, level: Float(out.ltcLevel))
    }

    /// Why there's no LTC, when there should be.
    var ltcProblem: String? {
        guard let output = out.ltcOutput, device != nil else { return nil }
        let place = out.ltcDevice.map { name in devices.first { $0.name == name } } ?? device
        guard let place else { return "\(out.ltcDevice ?? "An output") isn't connected, so there's no LTC." }
        return output < place.outputs ? nil : "\(place.name) has no output \(output + 1), so there's no LTC."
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
        // Until the first of it is heard, it's still where it started.
        if start >= resting { now = max(now, resting) }
        seen = min(max(0, now), length)
        return seen
    }

    private static let secondsPerTick: Double = {
        var base = mach_timebase_info()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1e9
    }()

    func toggle() { if isPlaying { pause() } else { play(countsIn: true) } }

    /// `countsIn` if somebody started it, rather than timecode.
    func play(countsIn: Bool = false) {
        guard let player, let rig = source.rig else {
            playsWhenLoaded = (!source.parts.isEmpty || silence > 0) && problem == nil
            return
        }
        if resting >= length { seek(to: loop?.lowerBound ?? 0) }
        if !hasOutput {
            do {
                joined = rig.devices.count > 1 ? try JoinedDevice(rig.devices, clock: rig.main) : nil
                try player.startOutput(on: joined?.device ?? rig.main)
            } catch {
                joined = nil
                problem = "\(error)"
                return
            }
            hasOutput = true
        }
        problem = nil
        seen = resting
        let count = countsIn ? countIn(to: resting) : 0
        if count > 0 || hasCounted {
            let rate = Double(player.sampleRate)
            player.seek(to: Int64((resting * rate).rounded()), lead: Int64((count * rate).rounded()))
            hasCounted = count > 0
        }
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

    /// The same for a track that may not have loaded yet.
    func begin(at seconds: Double, plays: Bool) {
        if isLoading {
            (resting, seen, playsWhenLoaded) = (seconds, seconds, plays)
            moved(seconds)
        } else {
            seek(to: seconds)
            if plays { play() }
        }
    }

    /// Notices the end of the track, or a file that has gone.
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
