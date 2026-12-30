import Darwin
import Foundation
import Synchronization

/// Levels for one universe, as they arrive in a packet.
struct DMXPacket: Equatable {
    var source: String
    /// Of 200. The highest is the one to follow.
    var priority = 100
    var sequence: UInt8
    var universe: Int
    /// From address 1.
    var levels: [UInt8]
    /// The last there'll be from here.
    var isOver = false

    /// ArtDmx. It doesn't say who it's from, so that comes from the network.
    init?(artNet packet: [UInt8], from source: String) {
        guard packet.count >= 18, packet.starts(with: Array("Art-Net\0".utf8)), packet[8] == 0, packet[9] == 0x50
        else { return nil }
        self.source = source
        sequence = packet[12]
        universe = Int(packet[15] & 0x7F) << 8 | Int(packet[14])
        let count = min(Int(packet[16]) << 8 | Int(packet[17]), 512, packet.count - 18)
        levels = Array(packet[18..<18 + count])
    }

    /// E1.31's data packet. What's only for a visualiser is left out.
    init?(sACN packet: [UInt8]) {
        func word(_ at: Int) -> Int { Int(packet[at]) << 8 | Int(packet[at + 1]) }
        guard packet.count >= 126, word(0) == 0x10, packet[4..<16].elementsEqual(Array("ASC-E1.17\0\0\0".utf8)),
            word(18) == 0, word(20) == 4, word(40) == 0, word(42) == 2, packet[117] == 2, packet[118] == 0xA1
        else { return nil }
        let options = packet[112]
        // the first of the values is the start code: other than 0 they aren't levels
        guard options & 0x80 == 0, packet[125] == 0 else { return nil }
        source = packet[22..<38].map { String($0, radix: 16) }.joined(separator: " ")
        priority = Int(packet[108])
        sequence = packet[111]
        universe = word(113)
        isOver = options & 0x40 != 0
        let count = min(max(0, word(123) - 1), 512, packet.count - 126)
        levels = Array(packet[126..<126 + count])
    }
}

/// Which channels are up, so each press is said once, whoever sends it.
struct DMXPresses {
    private struct Source {
        var priority: Int
        var sequence: UInt8
        var levels: [UInt8]
        var heard: Double
    }

    /// How long a source that's gone quiet is still counted. Art-Net can say
    /// nothing for four seconds while nothing changes.
    static let patience = 10.0
    private var sources: [String: Source] = [:]
    /// The priority that was followed last.
    private var top: Int?
    private var isUp: [Bool]
    private let address: Int

    /// `address` is of the first channel, from 1.
    init(address: Int, count: Int) {
        self.address = address
        isUp = Array(repeating: false, count: count)
    }

    /// The channels that have just come up, from 0. One that's up already when
    /// a source first appears, or takes over, isn't somebody pressing it.
    mutating func press(_ packet: DMXPacket, at now: Double) -> [Int] {
        sources = sources.filter { now - $0.value.heard < Self.patience }
        if sources.isEmpty { top = nil }
        if packet.isOver {
            sources[packet.source] = nil
            return []
        }
        if let last = sources[packet.source], packet.sequence != 0 {
            // one that was overtaken on the way
            let ahead = Int8(bitPattern: packet.sequence &- last.sequence)
            if ahead <= 0, ahead > -20 { return [] }
        }
        sources[packet.source] = Source(
            priority: packet.priority, sequence: packet.sequence, levels: packet.levels, heard: now)
        let highest = sources.values.map(\.priority).max()
        let isNew = highest != top
        top = highest
        let followed = sources.values.filter { $0.priority == top }
        return isUp.indices.filter { place in
            let at = address - 1 + place
            let level = followed.map { $0.levels.indices.contains(at) ? $0.levels[at] : 0 }.max() ?? 0
            let was = isUp[place]
            isUp[place] = level >= 128
            return isUp[place] && !was && !isNew
        }
    }
}

/// Listens to one universe for channels coming up.
final class DMXInput: Sendable {
    private let close: @Sendable () -> Void

    init(
        _ kind: ControlReceiver.Settings.DMX, universe: Int, address: Int, count: Int,
        artNetPort: UInt16 = 6454, _ pressed: @escaping @Sendable (Int, Double) -> Void
    ) throws {
        let presses = Mutex(DMXPresses(address: address, count: count))
        let hear: @Sendable (DMXPacket?) -> Void = { packet in
            guard let packet, packet.universe == universe else { return }
            let now = HostClock.now
            for channel in presses.withLock({ $0.press(packet, at: now) }) { pressed(channel, now) }
        }
        if kind == .sACN {
            let group = UInt32(239) << 24 | UInt32(255) << 16 | UInt32(universe & 0xFFFF)
            let input = try UDPInput("sACN", port: 5568, isShared: true, group: group) { packet, _ in
                hear(DMXPacket(sACN: packet))
            }
            close = { input.close() }
        } else {
            let input = try ArtNetPort(artNetPort) { packet, from in hear(DMXPacket(artNet: packet, from: from)) }
            close = { input.close() }
        }
    }

    deinit { close() }
}

/// Art-Net as it arrives. Two sockets on one port don't both get what's sent
/// to this Mac alone, so timecode and control share one.
final class ArtNetPort: Sendable {
    typealias Heard = @Sendable (_ packet: [UInt8], _ from: String) -> Void

    private struct Open {
        var input: UDPInput
        var hearing: [UUID: Heard]
    }

    private static let open = Mutex<[UInt16: Open]>([:])
    private let id = UUID()
    private let port: UInt16

    init(_ port: UInt16, _ heard: @escaping Heard) throws {
        self.port = port
        let id = id
        try Self.open.withLock { open in
            if open[port] == nil {
                // onPC and others on this Mac listen on the same port
                let input = try UDPInput("Art-Net", port: port, isShared: true) { packet, from in
                    let all = Self.open.withLock { $0[port].map { Array($0.hearing.values) } ?? [] }
                    for heard in all { heard(packet, from) }
                }
                open[port] = Open(input: input, hearing: [:])
            }
            open[port]?.hearing[id] = heard
        }
    }

    func close() {
        Self.open.withLock { open in
            open[port]?.hearing[id] = nil
            if open[port]?.hearing.isEmpty == true {
                open[port]?.input.close()
                open[port] = nil
            }
        }
    }
}
