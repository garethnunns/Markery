import CoreAudio
import CoreMIDI
import Foundation
import MarkeryModel
import Synchronization

/// Where timecode that's coming in has got to, and how fast it's going, from
/// each frame that arrives. A second of it is never assumed to take a second.
public struct IncomingClock: Sendable {
    public struct Frame: Equatable, Sendable {
        public var code: Timecode
        /// When it started, in seconds of the Mac's own clock.
        public var host: Double
        /// Somebody has moved to it, without playing.
        public var isStill = false

        var seconds: Double { code.time.seconds }
    }

    public enum State: Equatable, Sendable {
        case nothing
        /// It has only just started or jumped, so its speed isn't known yet.
        case starting(Timecode)
        case stopped(Timecode)
        /// `seconds` of timecode since midnight, at the time that was asked for.
        case running(seconds: Double, speed: Double, rate: TimecodeRate)
    }

    private var frames: [Frame] = []

    public init() {}

    public mutating func add(_ frame: Frame) {
        if let last = frames.last {
            guard frame.host >= last.host else { return }
            let on = frame.code.frame - last.code.frame
            // Some things send the frame they've stopped on over and over.
            if on == 0, frame.code.rate == last.code.rate {
                if frame.host - last.host > 0.1 { frames = [Frame(code: last.code, host: last.host, isStill: true)] }
                return
            }
            let carriesOn =
                !frame.isStill && !last.isStill && frame.code.rate == last.code.rate && (1...12).contains(on)
                && frame.host - last.host < 0.3
            if !carriesOn { frames = [] }
        }
        frames.append(frame)
        // Long enough to even out when they arrive, and short enough to follow
        // a change of speed.
        frames.removeAll { $0.host < frame.host - 0.6 }
    }

    public func state(at host: Double) -> State {
        guard let last = frames.last else { return .nothing }
        if last.isStill || host - last.host > 0.3 { return .stopped(last.code) }
        guard let first = frames.first, last.host - first.host >= 0.15, frames.count > 2 else {
            return .starting(last.code)
        }
        // The line through them all.
        let count = Double(frames.count)
        let middle = frames.reduce(0) { $0 + $1.host - last.host } / count
        let mean = frames.reduce(0) { $0 + $1.seconds } / count
        var (xx, xy) = (0.0, 0.0)
        for frame in frames {
            let x = frame.host - last.host - middle
            xx += x * x
            xy += x * (frame.seconds - mean)
        }
        let speed = xy / xx
        return .running(seconds: mean + speed * (host - last.host - middle), speed: speed, rate: last.code.rate)
    }
}

/// Puts MTC's quarter frames together, eight to a timecode.
struct QuarterFrames {
    private var values = [Int](repeating: 0, count: 8)
    private var next = 0
    private var began = 0.0

    /// The timecode is of when the first of the eight was sent.
    mutating func add(_ byte: UInt8, at host: Double) -> IncomingClock.Frame? {
        let piece = Int(byte >> 4)
        if piece == 0 { (next, began) = (0, host) }
        guard piece == next, piece < 8 else {
            next = 8
            return nil
        }
        values[piece] = Int(byte & 15)
        next += 1
        guard next == 8, let rate = TimecodeRate(rawValue: values[7] >> 1 & 3) else { return nil }
        let code = Timecode(
            fields: values[6] | (values[7] & 1) << 4, values[4] | values[5] << 4, values[2] | values[3] << 4,
            values[0] | values[1] << 4, rate: rate)
        return code.map { IncomingClock.Frame(code: $0, host: began) }
    }
}

extension Timecode {
    /// Nil if there's no such time.
    init?(fields h: Int, _ m: Int, _ s: Int, _ f: Int, rate: TimecodeRate) {
        self.init("\(h):\(m):\(s):\(f)", rate: rate)
    }

    init?(artNet packet: some Collection<UInt8>) {
        let bytes = Array(packet)
        guard bytes.count >= 19, bytes.starts(with: Array("Art-Net\0".utf8) + [0x00, 0x97]),
            let rate = TimecodeRate(rawValue: Int(bytes[18]))
        else { return nil }
        self.init(fields: Int(bytes[17]), Int(bytes[16]), Int(bytes[15]), Int(bytes[14]), rate: rate)
    }

    /// What's between F0 and F7.
    init?(fullFrame bytes: [UInt8]) {
        guard bytes.count == 8, bytes[0] == 0x7F, bytes[2] == 1, bytes[3] == 1,
            let rate = TimecodeRate(rawValue: Int(bytes[4] >> 5 & 3))
        else { return nil }
        self.init(fields: Int(bytes[4] & 31), Int(bytes[5]), Int(bytes[6]), Int(bytes[7]), rate: rate)
    }
}

/// Listens for timecode from one place at a time.
public final class TimecodeReceiver: Sendable {
    public enum Source: Equatable, Sendable {
        /// All the MIDI inputs there are, and other apps on this Mac.
        case mtc
        case artNet(port: UInt16 = 6454)
        /// An input of an audio device, counted from 0.
        case ltc(device: AudioDevice, input: Int)
    }

    private struct State {
        var source: Source?
        var clock = IncomingClock()
        var input: (any TimecodeInput)?
        var problem: String?
        /// Counts up, so nothing from the one before is taken for this one.
        var turn = 0
    }

    private let state = Mutex(State())

    public init() {}

    /// Why it can't listen.
    public var problem: String? { state.withLock { $0.problem } }

    public func listen(to source: Source?) {
        let old = state.withLock { s -> ((any TimecodeInput)?, Int)? in
            guard source != s.source else { return nil }
            defer { (s.source, s.clock, s.input, s.problem, s.turn) = (source, IncomingClock(), nil, nil, s.turn + 1) }
            return (s.input, s.turn + 1)
        }
        guard let (last, turn) = old else { return }
        // closed before the next is opened, which may want the same port
        last?.close()
        guard let source else { return }
        let heard: @Sendable (IncomingClock.Frame) -> Void = { [weak self] frame in
            self?.state.withLock { s in if s.turn == turn { s.clock.add(frame) } }
        }
        do {
            let input: any TimecodeInput =
                switch source {
                case .mtc: try MTCInput(heard)
                case .artNet(let port): try ArtNetInput(port: port, heard)
                case .ltc(let device, let input): try LTCInput(device, input: input, heard)
                }
            state.withLock { $0.input = input }
        } catch {
            state.withLock { $0.problem = "\(error)" }
        }
    }

    /// Where it has got to by then, worked out before anything else can arrive.
    public func state(at host: Double) -> IncomingClock.State { state.withLock { $0.clock.state(at: host) } }
}

private protocol TimecodeInput: Sendable { func close() }

struct TimecodeProblem: Error, CustomStringConvertible {
    let description: String
}

/// What it holds is only set as it's made, and closed once.
private final class MTCInput: TimecodeInput, @unchecked Sendable {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var destination = MIDIEndpointRef()
    private var sources: MIDISources?

    /// What has come in so far. Each place it comes from is on its own, so two
    /// that send at once don't mix their quarters up.
    private final class Hearing: Sendable {
        private let state = Mutex<[UInt: (quarters: QuarterFrames, sysEx: [UInt8])]>([:])

        func hear(_ list: UnsafePointer<MIDIEventList>, from: UInt) -> [IncomingClock.Frame] {
            state.withLock { all in
                var now = all[from] ?? (QuarterFrames(), [])
                defer { all[from] = now }
                var frames: [IncomingClock.Frame] = []
                for packet in list.unsafeSequence() {
                    let stamp = packet.pointee.timeStamp
                    let host = stamp == 0 ? HostClock.now : Double(stamp) * HostClock.secondsPerTick
                    let words = packet.words().map { $0 }
                    var at = 0
                    while at < words.count {
                        let word = words[at]
                        switch word >> 28 {
                        case 1:
                            if word >> 16 & 0xFF == 0xF1,
                                let frame = now.quarters.add(UInt8(word >> 8 & 0x7F), at: host)
                            {
                                frames.append(frame)
                            }
                            at += 1
                        case 3 where at + 1 < words.count:
                            let kind = word >> 20 & 15
                            let six = [
                                word >> 8, word, words[at + 1] >> 24, words[at + 1] >> 16, words[at + 1] >> 8,
                                words[at + 1],
                            ]
                            if kind < 2 { now.sysEx = [] }
                            now.sysEx += six.prefix(Int(word >> 16 & 15)).map { UInt8($0 & 0xFF) }
                            if kind == 0 || kind == 3, let code = Timecode(fullFrame: now.sysEx) {
                                frames.append(.init(code: code, host: host, isStill: true))
                            }
                            // somebody's patches, perhaps
                            if now.sysEx.count > 64 { now.sysEx = [] }
                            at += 2
                        case 3, 4: at += 2
                        case 5: at += 4
                        default: at += 1
                        }
                    }
                }
                return frames
            }
        }
    }

    init(_ heard: @escaping @Sendable (IncomingClock.Frame) -> Void) throws {
        let hearing = Hearing()
        guard MIDIClientCreateWithBlock("Markery In" as CFString, &client, nil) == noErr else {
            throw TimecodeProblem(description: "This Mac's MIDI isn't working.")
        }
        let read: MIDIReceiveBlock = { list, from in
            for frame in hearing.hear(list, from: UInt(bitPattern: from)) { heard(frame) }
        }
        guard MIDIInputPortCreateWithProtocol(client, "Markery In" as CFString, ._1_0, &port, read) == noErr,
            MIDIDestinationCreateWithProtocol(client, "Markery" as CFString, ._1_0, &destination, read) == noErr
        else {
            MIDIClientDispose(client)
            throw TimecodeProblem(description: "This Mac's MIDI isn't working.")
        }
        sources = MIDISources(port)
    }

    func close() {
        sources = nil
        MIDIClientDispose(client)
    }
}

private final class ArtNetInput: TimecodeInput {
    private let input: ArtNetPort

    init(port: UInt16, _ heard: @escaping @Sendable (IncomingClock.Frame) -> Void) throws {
        input = try ArtNetPort(port) { packet, _ in
            if let code = Timecode(artNet: packet) { heard(.init(code: code, host: HostClock.now)) }
        }
    }

    func close() { input.close() }
}

/// Packets that arrive on a port.
final class UDPInput: Sendable {
    private let source: any DispatchSourceRead
    private let joining: (any DispatchSourceTimer)?

    /// `isLocal` hears only this Mac. `isShared` lets others have the port too.
    /// `group` is a multicast address to hear as well. What's heard comes with
    /// the address it's from.
    init(
        _ name: String, port: UInt16, isLocal: Bool = false, isShared: Bool = false,
        group: UInt32? = nil, _ heard: @escaping @Sendable ([UInt8], String) -> Void
    ) throws {
        let socket = socket(AF_INET, SOCK_DGRAM, 0)
        guard socket >= 0 else { throw TimecodeProblem(description: "The network can't be used.") }
        if isShared {
            var on: Int32 = 1
            for option in [SO_REUSEADDR, SO_REUSEPORT] {
                setsockopt(socket, SOL_SOCKET, option, &on, socklen_t(MemoryLayout<Int32>.size))
            }
        }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = (isLocal ? INADDR_LOOPBACK : INADDR_ANY).bigEndian
        let isBound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        guard isBound else {
            Darwin.close(socket)
            throw TimecodeProblem(
                description: isShared
                    ? "Another app has \(name) to itself. Close it and try again."
                    : "Another app is using port \(port) for \(name). Choose another.")
        }
        _ = fcntl(socket, F_SETFL, O_NONBLOCK)
        let queue = DispatchQueue(label: "\(name) in", qos: .userInteractive)
        source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
        if let group {
            // on each network, as lights are often on one of their own, and
            // again for one that's plugged in later
            Self.join(group, socket)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 5, repeating: 5, leeway: .seconds(1))
            timer.setEventHandler { Self.join(group, socket) }
            timer.activate()
            joining = timer
        } else {
            joining = nil
        }
        source.setEventHandler {
            var packet = [UInt8](repeating: 0, count: 65_535)
            while true {
                var from = sockaddr_in()
                var size = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(socket, &packet, packet.count, 0, $0, &size)
                    }
                }
                guard count >= 0 else { return }
                heard(Array(packet.prefix(count)), String(cString: inet_ntoa(from.sin_addr)))
            }
        }
        source.setCancelHandler { Darwin.close(socket) }
        source.activate()
    }

    func close() {
        // on the queue they share, so the socket isn't joined once it's closed
        joining?.cancel()
        source.cancel()
    }

    /// Joining where it has already does nothing.
    private static func join(_ group: UInt32, _ socket: Int32) {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return }
        defer { freeifaddrs(first) }
        for network in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let network = network?.pointee, let address = network.ifa_addr,
                address.pointee.sa_family == UInt8(AF_INET), network.ifa_flags & UInt32(IFF_UP) != 0
            else { continue }
            let own = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var wanted = ip_mreq(imr_multiaddr: in_addr(s_addr: group.bigEndian), imr_interface: own)
            setsockopt(socket, IPPROTO_IP, IP_ADD_MEMBERSHIP, &wanted, socklen_t(MemoryLayout<ip_mreq>.size))
        }
    }
}

/// Core Audio hands the sound to a queue here, not its own thread, so it can
/// be read as a file is.
private final class LTCInput: TimecodeInput, @unchecked Sendable {
    private let device: AudioDeviceID
    private var proc: AudioDeviceIOProcID?

    init(_ device: AudioDevice, input: Int, _ heard: @escaping @Sendable (IncomingClock.Frame) -> Void) throws {
        self.device = device.id
        let rate = Double(device.sampleRate)
        var reader = LTCReader(rate: rate)
        var last: LTCReader.Frame?
        var samples: [Float] = []
        let queue = DispatchQueue(label: "LTC in", qos: .userInteractive)
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, device.id, queue) { _, data, time, _, _ in
            var channel = input
            for buffer in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: data)) {
                let channels = Int(buffer.mNumberChannels)
                guard channel < channels else {
                    channel -= channels
                    continue
                }
                guard let all = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
                let count = Int(buffer.mDataByteSize) / 4 / channels
                samples.removeAll(keepingCapacity: true)
                for place in 0..<count { samples.append(all[place * channels + channel]) }
                break
            }
            guard !samples.isEmpty else { return }
            let began = Double(time.pointee.mHostTime) * HostClock.secondsPerTick - reader.seconds
            samples.withUnsafeBufferPointer { reader.read($0) }
            for frame in reader.take() {
                // a misread doesn't follow on
                if let last, frame.follows(last) { heard(.init(code: frame.code, host: began + frame.start)) }
                last = frame
            }
        }
        guard status == noErr, let proc else {
            throw TimecodeProblem(description: "\(device.name) can't be listened to.")
        }
        guard AudioDeviceStart(device.id, proc) == noErr else {
            AudioDeviceDestroyIOProcID(device.id, proc)
            throw TimecodeProblem(description: "\(device.name) can't be listened to.")
        }
    }

    func close() {
        guard let proc else { return }
        AudioDeviceStop(device, proc)
        AudioDeviceDestroyIOProcID(device, proc)
        self.proc = nil
    }
}
