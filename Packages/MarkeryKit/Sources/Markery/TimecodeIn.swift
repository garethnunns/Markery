import AVFoundation
import Foundation
import MarkeryEngine
import MarkeryModel
import Observation

/// Timecode that comes into this Mac, and has the project in front go along
/// with it. What it listens to is this Mac's, and isn't saved in a project.
@MainActor @Observable final class TimecodeIn {
    static let shared = TimecodeIn(.standard)

    enum Kind: String, CaseIterable {
        case off, ltc, mtc, artNet
        var name: String {
            switch self {
            case .off: "Off"
            case .ltc: "LTC"
            case .mtc: "MTC"
            case .artNet: "Art-Net"
            }
        }
    }

    var kind: Kind {
        didSet {
            guard kind != oldValue else { return }
            defaults.set(kind.rawValue, forKey: "followsTimecode")
            listen()
        }
    }
    /// The audio device LTC comes into, by its name, and which of its inputs.
    var device: String? {
        didSet {
            guard device != oldValue else { return }
            defaults.set(device, forKey: "ltcInDevice")
            listen()
        }
    }
    var input: Int {
        didSet {
            guard input != oldValue else { return }
            defaults.set(input, forKey: "ltcInInput")
            listen()
        }
    }
    /// The last that came in, to show.
    private(set) var heard: String?
    private(set) var problem: String?
    private(set) var devices: [AudioDevice] = []

    /// The project to take along.
    @ObservationIgnored var front: () -> Document? = { nil }
    /// Told when what's followed changes, as that isn't sent too.
    @ObservationIgnored var changed: () -> Void = {}
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let receiver = TimecodeReceiver()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var follower = TimecodeFollower()

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        kind = defaults.string(forKey: "followsTimecode").flatMap(Kind.init) ?? .off
        device = defaults.string(forKey: "ltcInDevice")
        input = defaults.integer(forKey: "ltcInInput")
    }

    func start() { if kind != .off { listen() } }

    func refreshDevices() {
        let found = AudioDevice.withInputs()
        if found != devices { devices = found }
    }

    private func listen() {
        timer?.invalidate()
        receiver.listen(to: nil)
        follower.letGo()
        (heard, problem) = (nil, nil)
        changed()
        switch kind {
        case .off: return
        case .mtc: receiver.listen(to: .mtc)
        case .artNet: receiver.listen(to: .artNet())
        case .ltc:
            refreshDevices()
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: break
            case .notDetermined:
                Task {
                    _ = await AVCaptureDevice.requestAccess(for: .audio)
                    if kind == .ltc { listen() }
                }
                return
            default:
                problem = "Allow Markery in System Settings > Privacy & Security > Microphone to hear LTC."
                return
            }
            if let found = devices.first(where: { $0.name == device }) {
                receiver.listen(to: .ltc(device: found, input: min(input, found.inputs - 1)))
            } else {
                problem = device.map { "\($0) isn't connected." } ?? "Choose the input it comes in on."
            }
        }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        // while a menu's open too
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func check() {
        // an interface that has just been plugged in, or pulled out
        if kind == .ltc, let device {
            refreshDevices()
            if devices.contains(where: { $0.name == device }) != (problem == nil) { return listen() }
        }
        if let problem = receiver.problem, problem != self.problem { self.problem = problem }
        let now = HostClock.now
        let state = receiver.state(at: now)
        let text: String? =
            switch state {
            case .nothing: nil
            case .starting(let code), .stopped(let code): code.description
            case .running(let seconds, _, let rate): Timecode(at: Ticks(seconds: seconds), rate: rate).description
            }
        // Only the second, as changing it lays the panel out again.
        let shown = text.map { String($0.prefix(8)) }
        if shown != heard { heard = shown }
        follower.follow(state, in: front(), at: now)
    }
}

/// Takes a project to where the timecode is: finds the track, plays it from
/// there, and puts it right if it gets out of step.
@MainActor final class TimecodeFollower {
    private weak var document: Document?
    /// It started this playing, so it can stop it.
    private var isTaking = false
    /// The last timecode it stopped at. The playhead is only moved to it once,
    /// so it can be moved away again.
    private var stopped: Timecode?
    /// Nothing to check until then: it's about to start, or has only just.
    private var settled = 0.0
    /// How long before it's to be heard it has to be told to play.
    private var lead = 0.03
    private var turn = 0

    /// How far out it can be. A frame at 25 a second: less can't be seen, and
    /// putting it right makes a gap.
    static let most = 0.04
    private static let runUp = 0.3

    func letGo() {
        if isTaking { document?.transport.pause() }
        turn += 1
        (isTaking, stopped, settled) = (false, nil, 0)
    }

    func follow(_ state: IncomingClock.State, in document: Document?, at now: Double) {
        if document !== self.document {
            letGo()
            self.document = document
        }
        guard let document, !document.isImporting else { return }
        switch state {
        case .nothing, .starting: return
        case .stopped(let code):
            guard code != stopped else { return }
            let wasTaking = isTaking
            letGo()
            guard let (track, seconds) = document.track(at: code.time.seconds) else {
                stopped = code
                return
            }
            document.choose(track: track)
            // there's nowhere to go to in it yet
            guard !document.transport.isLoading else { return }
            stopped = code
            // Where it stopped is where it is, but for a moment.
            if !wasTaking || abs(document.transport.position - seconds) > 0.5 { document.transport.seek(to: seconds) }
        case .running(let seconds, let speed, _):
            stopped = nil
            run(document, at: seconds, speed, now)
        }
    }

    private func run(_ document: Document, at seconds: Double, _ speed: Double, _ now: Double) {
        let transport = document.transport
        guard let (track, place) = document.track(at: seconds) else {
            // between tracks
            if isTaking { letGo() }
            return
        }
        if document.track?.id != track.id {
            letGo()
            document.choose(track: track)
        }
        guard !transport.isLoading, transport.scrub == nil, now >= settled else { return }
        // Playing at other speeds comes with following DJ players. Until then
        // the playhead goes along, with no sound.
        guard abs(speed - 1) < 0.02 else {
            if transport.isPlaying { transport.pause() }
            isTaking = true
            return transport.seek(to: place)
        }
        if transport.isPlaying {
            let off = transport.position - place
            isTaking = true
            if abs(off) <= Self.most { return }
            // It's the same each time it starts, so it can be allowed for. Much
            // more than that is an output that was slow to open.
            if abs(off) < 0.15 { lead = min(max(lead - off, -0.1), 0.2) }
        }
        if transport.loop != nil { transport.loop = nil }
        cue(transport, at: place + Self.runUp)
        settled = now + Self.runUp + 0.4
    }

    /// Reads ahead from there, and starts it when that's due.
    private func cue(_ transport: Transport, at seconds: Double) {
        guard seconds < transport.length else { return }
        if transport.isPlaying { transport.pause() }
        transport.seek(to: seconds)
        isTaking = true
        turn += 1
        let mine = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.runUp - lead, qos: .userInteractive, flags: .enforceQoS) {
            [weak self, weak transport] in
            MainActor.assumeIsolated { if self?.turn == mine { transport?.play() } }
        }
    }
}

extension Document {
    /// The track that has a moment of timecode, in seconds since midnight, and
    /// where in it that is. Where two do, it's the one that started last. A track
    /// that hasn't been given a start only has it if it's the one chosen.
    func track(at seconds: Double) -> (track: Item, seconds: Double)? {
        func place(_ track: Item) -> (track: Item, seconds: Double)? {
            let at = seconds - Timecode(saved: track[.startTimecode] ?? "", rate: frameRate).time.seconds
            // a hair before the start is the start
            guard at > -0.001 else { return nil }
            return (track, max(0, at))
        }
        let near = project.all(.track).filter { $0[.startTimecode] != nil && $0[.show] != true }.compactMap(place)
            .sorted { ($0.seconds, $0.track.id == track?.id ? 0 : 1) < ($1.seconds, $1.track.id == track?.id ? 0 : 1) }
        let found = near.first { $0.seconds < length(of: $0.track) }
        if let found { return found }
        guard let track, track[.startTimecode] == nil, let own = place(track), own.seconds < length else { return nil }
        return own
    }

    func length(of track: Item) -> Double {
        if track.id == self.track?.id { return length }
        // Not through its stems, which are looked for on the disk.
        return project.all(.clip, of: .version, track[.version] ?? "")
            .compactMap { project.end(of: $0)?.seconds }.max() ?? 0
    }
}
