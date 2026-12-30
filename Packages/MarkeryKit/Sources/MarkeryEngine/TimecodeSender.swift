import CoreMIDI
import Foundation
import MarkeryModel
import Synchronization

/// Sends MTC and Art-Net in time with a player, on a thread of its own so that
/// nothing the window does holds it up.
public final class TimecodeSender: Sendable {
    public struct Settings: Equatable, Sendable {
        /// Sent as a MIDI source other apps can listen to, and to `ports`.
        public var sendsMTC = false
        /// The names of MIDI outputs.
        public var ports: Set<String> = []
        public var sendsArtNet = false
        /// An IP address, or empty for all the networks this Mac is on.
        public var address = ""
        public var artNetPort: UInt16 = 6454

        public init() {}
        var sendsAnything: Bool { sendsMTC || sendsArtNet }
    }

    private struct State {
        var settings = Settings()
        var player: Player?
        var stream = TimecodeStream()
        var isRunning = false
        var midi: MIDIOutput?
        var network: ArtNetOutput?
        var problem: String?
    }

    private let state = Mutex(State())

    public init() {}

    /// Why Art-Net or MTC isn't going out, if it isn't.
    public var problem: String? { state.withLock { $0.problem } }

    public func use(_ settings: Settings) {
        let starts = state.withLock { s in
            guard settings != s.settings else { return false }
            s.problem = nil
            if settings.sendsMTC != s.settings.sendsMTC || settings.ports != s.settings.ports {
                s.midi = nil
                if settings.sendsMTC {
                    s.midi = MIDIOutput(ports: settings.ports)
                    if s.midi == nil { s.problem = "This Mac's MIDI isn't working, so there's no MTC." }
                }
            }
            if settings.sendsArtNet != s.settings.sendsArtNet || settings.address != s.settings.address
                || settings.artNetPort != s.settings.artNetPort
            {
                s.network = nil
                if settings.sendsArtNet {
                    s.network = ArtNetOutput(address: settings.address, port: settings.artNetPort)
                    if s.network == nil { s.problem = "\(settings.address) isn't an IP address." }
                }
            }
            s.settings = settings
            // so that whatever has just been turned on is told where it is
            s.stream = Self.fresh(s.stream)
            defer { s.isRunning = s.isRunning || settings.sendsAnything }
            return settings.sendsAnything && !s.isRunning
        }
        guard starts else { return }
        let thread = Thread { [self] in run() }
        thread.name = "Markery timecode"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Sends the timecode of this player from now on, or nobody's. Once it
    /// returns, the last one isn't used any more and can be closed.
    public func follow(_ player: Player?, start: Timecode) {
        state.withLock { s in
            if player !== s.player { s.stream = TimecodeStream() }
            s.player = player
            s.stream.start = start
        }
    }

    public func isFollowing(_ player: Player) -> Bool { state.withLock { $0.player === player } }

    private static func fresh(_ stream: TimecodeStream) -> TimecodeStream {
        var new = TimecodeStream()
        new.start = stream.start
        return new
    }

    private func run() {
        HostClock.makeThisThreadPunctual()
        while true {
            let now = HostClock.now
            let next: Double? = state.withLock { s in
                guard s.settings.sendsAnything else {
                    s.isRunning = false
                    return nil
                }
                guard let player = s.player else { return now + 0.01 }
                s.stream.clock.add(player.moment)
                for message in s.stream.messages(at: now) { send(message, &s) }
                // The engine says where it is each time it renders, which can be
                // under three milliseconds apart.
                guard let next = s.stream.next(after: now) else { return now + 0.01 }
                return min(max(next, now), now + (player.place.isPlaying ? 0.002 : 0.01))
            }
            guard let next else { return }
            HostClock.wait(until: next)
        }
    }

    private func send(_ message: TimecodeStream.Message, _ s: inout State) {
        switch message {
        case .quarter(let byte): s.midi?.send(quarter: byte)
        case .full(let code): s.midi?.send(sysEx: code.fullFrame)
        case .frame(let code):
            guard let network = s.network else { return }
            s.problem = network.send(code.artNet)
        }
    }
}

/// The Mac's clock, in seconds.
public enum HostClock {
    static let secondsPerTick: Double = {
        var base = mach_timebase_info()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1e9
    }()
    public static var now: Double { Double(mach_absolute_time()) * secondsPerTick }
    /// Has this thread woken when it asked to be, as an audio thread is. A
    /// thread that's only important can be milliseconds late.
    public static func makeThisThreadPunctual() {
        let ticks = { (seconds: Double) in UInt32(seconds / secondsPerTick) }
        var policy = thread_time_constraint_policy_data_t(
            period: ticks(0.002), computation: ticks(0.0002), constraint: ticks(0.001), preemptible: 1)
        let count = MemoryLayout.size(ofValue: policy) / MemoryLayout<integer_t>.size
        withUnsafeMutablePointer(to: &policy) {
            $0.withMemoryRebound(to: integer_t.self, capacity: count) {
                _ = thread_policy_set(
                    pthread_mach_thread_np(pthread_self()), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0,
                    mach_msg_type_number_t(count))
            }
        }
    }
    static func wait(until seconds: Double) { mach_wait_until(UInt64(max(0, seconds) / secondsPerTick)) }
}

extension Player {
    var moment: PlayClock.Moment {
        let (position, hostTime, isPlaying) = place
        return PlayClock.Moment(
            seconds: Double(position) / Double(sampleRate), host: Double(hostTime) * HostClock.secondsPerTick,
            isPlaying: isPlaying)
    }
}

/// MIDI outputs, and a source of our own that other apps see as Markery.
private final class MIDIOutput {
    private var client = MIDIClientRef()
    private var source = MIDIEndpointRef()
    private var port = MIDIPortRef()
    private let destinations: [MIDIEndpointRef]

    init?(ports: Set<String>) {
        destinations = MIDIPorts.all().filter { ports.contains($0.name) }.map(\.endpoint)
        guard MIDIClientCreateWithBlock("Markery" as CFString, &client, nil) == noErr else { return nil }
        guard MIDISourceCreateWithProtocol(client, "Markery Timecode" as CFString, ._1_0, &source) == noErr,
            MIDIOutputPortCreate(client, "Markery" as CFString, &port) == noErr
        else {
            MIDIClientDispose(client)
            return nil
        }
    }

    deinit { MIDIClientDispose(client) }

    func send(quarter: UInt8) { send([0x10F1_0000 | UInt32(quarter) << 8]) }

    /// In packets of up to six bytes, each marked as the start, middle or end.
    func send(sysEx bytes: [UInt8]) {
        var words: [UInt32] = []
        for at in stride(from: 0, to: bytes.count, by: 6) {
            let part = Array(bytes[at..<min(at + 6, bytes.count)])
            let isLast = at + 6 >= bytes.count
            let kind: UInt32 = at == 0 ? (isLast ? 0 : 1) : (isLast ? 3 : 2)
            let six = part.map(UInt32.init) + Array(repeating: 0, count: 6 - part.count)
            words.append(0x3000_0000 | kind << 20 | UInt32(part.count) << 16 | six[0] << 8 | six[1])
            words.append(six[2] << 24 | six[3] << 16 | six[4] << 8 | six[5])
        }
        send(words)
    }

    private func send(_ words: [UInt32]) {
        var list = MIDIEventList()
        let packet = MIDIEventListInit(&list, ._1_0)
        _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, words.count, words)
        MIDIReceivedEventList(source, &list)
        for destination in destinations { MIDISendEventList(port, destination, &list) }
    }
}

/// The MIDI outputs there are to choose from.
public enum MIDIPorts {
    static func all() -> [(name: String, endpoint: MIDIEndpointRef)] {
        (0..<MIDIGetNumberOfDestinations()).compactMap { index in
            let endpoint = MIDIGetDestination(index)
            var name: Unmanaged<CFString>?
            guard MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name) == noErr, let name else {
                return nil
            }
            return (name.takeRetainedValue() as String, endpoint)
        }
    }

    public static var names: [String] { all().map(\.name) }
}

private final class ArtNetOutput {
    private let socket: Int32
    private let port: UInt16
    /// One address, or nil for all the networks there are at the time.
    private let only: in_addr?
    private var networks: [in_addr] = []
    private var looked = -Double.infinity

    init?(address: String, port: UInt16) {
        self.port = port
        if address.isEmpty {
            only = nil
        } else {
            var parsed = in_addr()
            guard inet_pton(AF_INET, address, &parsed) == 1 else { return nil }
            only = parsed
        }
        socket = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard socket >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        // a network that's stuck mustn't hold the MTC up
        _ = fcntl(socket, F_SETFL, O_NONBLOCK)
    }

    deinit { close(socket) }

    /// What went wrong, if it didn't reach any network.
    func send(_ packet: [UInt8]) -> String? {
        if only == nil, HostClock.now - looked > 5 {
            // cables are plugged in part way through
            networks = Self.broadcasts()
            looked = HostClock.now
        }
        let targets = only.map { [$0] } ?? networks
        guard !targets.isEmpty else { return "There's no network to send Art-Net on." }
        var failure: Int32 = 0
        var isSent = false
        for target in targets {
            var to = sockaddr_in()
            to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            to.sin_family = sa_family_t(AF_INET)
            to.sin_port = port.bigEndian
            to.sin_addr = target
            let count = withUnsafePointer(to: &to) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(socket, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if count == packet.count { isSent = true } else { failure = errno }
        }
        if isSent { return nil }
        // what macOS says until somebody has allowed it
        if failure == EHOSTUNREACH {
            return
                "Art-Net can't get out. Check Markery is allowed in System Settings > Privacy & Security > Local Network."
        }
        return "Art-Net can't get out: \(String(cString: strerror(failure)))."
    }

    /// The broadcast address of each network this Mac is on.
    private static func broadcasts() -> [in_addr] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var found: [in_addr] = []
        var next = first
        while let here = next?.pointee {
            next = here.ifa_next
            let flags = Int32(here.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_BROADCAST != 0, let address = here.ifa_dstaddr,
                address.pointee.sa_family == sa_family_t(AF_INET)
            else { continue }
            let broadcast = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            if !found.contains(where: { $0.s_addr == broadcast.s_addr }) { found.append(broadcast) }
        }
        return found
    }
}
