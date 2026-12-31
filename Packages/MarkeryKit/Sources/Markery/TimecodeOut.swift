import Foundation
import MarkeryEngine
import MarkeryModel
import Observation

/// What timecode and cues go out of this Mac, and where. It's the same whichever
/// project is open, and isn't saved in any.
@MainActor @Observable final class TimecodeOut {
    static let shared = TimecodeOut(.standard)

    /// The output LTC is on, from 0.
    var ltcOutput: Int? {
        didSet {
            defaults.set(ltcOutput.map { $0 + 1 } ?? 0, forKey: "ltcOutput")
            tellTransports()
        }
    }
    /// The name of the device it's on, or nil for the one Main plays on.
    var ltcDevice: String? {
        didSet {
            defaults.set(ltcDevice, forKey: "ltcDevice")
            tellTransports()
        }
    }
    var ltcLevel: Double {
        didSet {
            defaults.set(ltcLevel, forKey: "ltcLevel")
            tellTransports()
        }
    }
    var settings: TimecodeSender.Settings { didSet { if settings != oldValue { useSettings() } } }
    /// Why MTC or Art-Net isn't going out.
    private(set) var problem: String?
    /// Why cues aren't.
    private(set) var cueProblem: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let sender = TimecodeSender()
    @ObservationIgnored private let transports = NSHashTable<Transport>.weakObjects()
    @ObservationIgnored private weak var last: Transport?
    @ObservationIgnored private var timer: Timer?

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        let output = defaults.integer(forKey: "ltcOutput")
        ltcOutput = output > 0 ? output - 1 : nil
        ltcDevice = defaults.string(forKey: "ltcDevice")
        ltcLevel = defaults.object(forKey: "ltcLevel") as? Double ?? 0.5
        var settings = TimecodeSender.Settings()
        settings.sendsMTC = defaults.bool(forKey: "sendsMTC")
        settings.ports = Set(defaults.stringArray(forKey: "mtcPorts") ?? [])
        settings.sendsArtNet = defaults.bool(forKey: "sendsArtNet")
        settings.address = defaults.string(forKey: "artNetAddress") ?? ""
        settings.sendsMIDICues = defaults.bool(forKey: "sendsMIDICues")
        settings.cuePorts = Set(defaults.stringArray(forKey: "cuePorts") ?? [])
        settings.sendsOSC = defaults.bool(forKey: "sendsOSC")
        settings.oscAddresses = defaults.string(forKey: "oscAddresses") ?? "127.0.0.1:53000"
        self.settings = settings
        if settings.sendsTimecode || settings.sendsCues { start() }
    }

    var sendsAnything: Bool { ltcOutput != nil || settings.sendsMTC || settings.sendsArtNet }

    /// Sends one now, to try it.
    func test(_ message: CueMessage.Ready) {
        sender.test(message)
        check()
    }

    private func useSettings() {
        defaults.set(settings.sendsMIDICues, forKey: "sendsMIDICues")
        defaults.set(settings.cuePorts.sorted(), forKey: "cuePorts")
        defaults.set(settings.sendsOSC, forKey: "sendsOSC")
        defaults.set(settings.oscAddresses, forKey: "oscAddresses")
        defaults.set(settings.sendsMTC, forKey: "sendsMTC")
        defaults.set(settings.ports.sorted(), forKey: "mtcPorts")
        defaults.set(settings.sendsArtNet, forKey: "sendsArtNet")
        defaults.set(settings.address, forKey: "artNetAddress")
        start()
    }

    func start() {
        // Sending back what's being followed would have it follow itself.
        var settings = settings
        switch TimecodeIn.shared.kind {
        case .mtc: settings.sendsMTC = false
        case .artNet: settings.sendsArtNet = false
        case .off, .ltc: break
        }
        sender.use(settings)
        check()
        timer?.invalidate()
        guard settings.sendsTimecode || settings.sendsCues else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    private func check() {
        if sender.problem != problem { problem = sender.problem }
        if sender.cueProblem != cueProblem { cueProblem = sender.cueProblem }
    }

    // MARK: Who it follows

    func add(_ transport: Transport) { transports.add(transport) }
    private func tellTransports() { for transport in transports.allObjects { transport.routesChanged() } }

    /// The last to play has the timecode, and sends its cues. One that only moves its playhead has
    /// it if no other is playing.
    func follow(_ player: Player, of transport: Transport, start: Timecode, cues: [TimedCue] = []) {
        if let last, last !== transport, last.isPlaying, !transport.isPlaying { return }
        last = transport
        sender.follow(player, start: start, cues: cues)
    }

    /// Before a player is closed.
    func letGo(of player: Player) {
        if sender.isFollowing(player) { sender.follow(nil, start: Timecode(frame: 0, rate: .fps25)) }
    }

    func isFollowing(_ player: Player) -> Bool { sender.isFollowing(player) }
}

/// A track's timecode.
extension Document {
    var frameRate: TimecodeRate { project.all(.project).first?[.frameRate] ?? .fps25 }

    /// The timecode at the start of the track.
    var startTimecode: Timecode { Timecode(saved: track?[.startTimecode] ?? "", rate: frameRate) }

    func timecode(at seconds: Double) -> Timecode {
        let start = startTimecode
        return Timecode(
            frame: start.frame + Timecode(at: Ticks(seconds: seconds + 1e-6), rate: start.rate).frame, rate: start.rate)
    }

    /// Minutes, seconds and frames from the start of the track, with as many
    /// digits as its timecode has.
    func readout(at seconds: Double, hasFrames: Bool = true) -> String {
        let rate = startTimecode.rate
        let place = Timecode(at: Ticks(seconds: seconds + 1e-6), rate: rate).fields
        let text = String(format: "%02d:%02d", place.hours * 60 + place.minutes, place.seconds)
        return hasFrames ? text + String(format: rate.isDrop ? ";%02d" : ":%02d", place.frames) : text
    }

    /// It's false if that isn't a timecode at this frame rate.
    @discardableResult func setStartTimecode(_ text: String) -> Bool {
        guard let track, let start = Timecode(text.trimmingCharacters(in: .whitespaces), rate: frameRate) else {
            return false
        }
        if start != startTimecode || track[.startTimecode] == nil {
            edit("Change start timecode", [Change(track.id).setting(.startTimecode, start.description)])
        }
        return true
    }

    func setFrameRate(_ rate: TimecodeRate) {
        guard rate != frameRate, let id = project.all(.project).first?.id else { return }
        edit("Change frame rate", [Change(id).setting(.frameRate, rate)])
    }

    /// What the track's own LTC starts at, going by the first there is of it.
    var ltcStart: Timecode? {
        let run = timecode.lazy.compactMap { self.timecodeRuns(of: $0)?.first }.first
        return run.flatMap { $0.offset >= 0 ? Timecode(frame: $0.offset, rate: $0.first.rate) : nil }
    }
}
