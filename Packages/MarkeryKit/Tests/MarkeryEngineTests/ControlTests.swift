import CoreMIDI
import Darwin
import Foundation
import Synchronization
import Testing

@testable import MarkeryEngine
@testable import MarkeryModel

private func bytes(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }

@Test func oscIsRead() {
    let arguments: [OSC.Argument] = [.int(-2), .float(1.5), .text("Où"), .bool(true), .bool(false), .text("")]
    let packet = OSC.packet("/markery/song", arguments)
    #expect(OSC.messages(in: packet) == [.init(address: "/markery/song", arguments: arguments)])
    #expect(OSC.messages(in: Array("/a\0\0".utf8)) == [.init(address: "/a", arguments: [])], "with no types")

    let head = Array("#bundle\0".utf8) + [UInt8](repeating: 0, count: 8)
    let inner = head + bytes(UInt32(packet.count)) + packet
    let play = OSC.packet("/markery/play", [])
    let bundle = head + bytes(UInt32(play.count)) + play + bytes(UInt32(inner.count)) + inner
    #expect(OSC.messages(in: bundle).map(\.address) == ["/markery/play", "/markery/song"])

    // anything can arrive from a network
    for count in 0..<bundle.count { _ = OSC.messages(in: Array(bundle.prefix(count))) }
    for count in 1..<packet.count where count != 16 { #expect(OSC.messages(in: Array(packet.prefix(count))).isEmpty) }
    #expect(OSC.messages(in: head + bytes(.max) + play).isEmpty)
    var deep = play
    for _ in 0..<200 { deep = head + bytes(UInt32(deep.count)) + deep }
    #expect(OSC.messages(in: deep).isEmpty)
    var numbers = SystemRandomNumberGenerator()
    for _ in 0..<5_000 {
        var broken = bundle
        for _ in 0..<3 { broken[Int.random(in: 0..<broken.count, using: &numbers)] = .random(in: 0...255) }
        _ = OSC.messages(in: broken)
    }
}

@Test func eachPressIsSaidOnce() {
    var presses = MIDIPresses()
    #expect(presses.press(0x90, 60, 100) == "note 1 60" && presses.press(0x90, 60, 0) == nil)
    #expect(presses.press(0x80, 60, 64) == nil && presses.press(0xCF, 5, 0) == "program 16 5")
    // a fader going up and down again
    #expect(
        [10, 70, 90, 127, 80, 20, 0, 64].map { presses.press(0xB1, 7, $0) != nil }
            == [false, true, false, false, false, false, false, true])
    #expect(presses.press(0xE0, 1, 1) == nil)
}

private final class Heard: Sendable {
    let all = Mutex<[ControlReceiver.Message]>([])
    func wait(for count: Int) async throws -> [ControlReceiver.Message] {
        for _ in 0..<250 where all.withLock({ $0.count }) < count { try await Task.sleep(for: .milliseconds(20)) }
        return all.withLock { $0 }
    }
}

@Test func oscIsHeard() async throws {
    let heard = Heard()
    let receiver = ControlReceiver { message, _ in heard.all.withLock { $0.append(message) } }
    var settings = ControlReceiver.Settings()
    (settings.osc, settings.port) = (.thisMac, .random(in: 20_000...40_000))
    receiver.use(settings)
    #expect(receiver.problem == nil)
    let second = ControlReceiver { _, _ in }
    second.use(settings)
    #expect(second.problem?.contains("\(settings.port)") == true, "two can't share it, or each would miss some")

    let socket = socket(AF_INET, SOCK_DGRAM, 0)
    defer { close(socket) }
    var to = sockaddr_in()
    to.sin_family = sa_family_t(AF_INET)
    to.sin_port = settings.port.bigEndian
    to.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
    for packet in [[], [1, 2, 3], OSC.packet("/markery/section", [.int(2)])] {
        withUnsafePointer(to: &to) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = sendto(socket, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
    let wanted = ControlReceiver.Message.osc(.init(address: "/markery/section", arguments: [.int(2)]))
    #expect(try await heard.wait(for: 1) == [wanted])

    // the port is free again once it's turned off
    receiver.use(.init())
    for _ in 0..<50 where second.problem != nil {
        second.use(.init())
        second.use(settings)
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(second.problem == nil)
    second.use(.init())
}

extension ThisMacsMIDI {
    @Test func aDevicePluggedInLaterIsSentTo() async throws {
        var client = MIDIClientRef()
        guard MIDIClientCreateWithBlock("Markery test" as CFString, &client, nil) == noErr else { return }
        defer { MIDIClientDispose(client) }
        let name = "Test Synth \(UInt32.random(in: 0...9_999))"
        let sender = TimecodeSender()
        var settings = TimecodeSender.Settings()
        (settings.sendsMIDICues, settings.cuePorts) = (true, [name])
        sender.use(settings)
        defer { sender.use(.init()) }
        let heard = DispatchQueue(label: "heard")
        nonisolated(unsafe) var words: [UInt32] = []
        heard.sync { words.reserveCapacity(100) }
        var synth = MIDIEndpointRef()
        MIDIDestinationCreateWithProtocol(client, name as CFString, ._1_0, &synth) { list, _ in
            for packet in list.unsafeSequence() {
                for word in packet.words() { heard.sync { words.append(word) } }
            }
        }
        for _ in 0..<600 where heard.sync(execute: { words.isEmpty }) {
            sender.test(.program(channel: 0, program: 9))
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(heard.sync { words.first } == 0x20C0_0900)
    }

    /// Through the Mac's own MIDI, if it has it, from a controller that's
    /// plugged in after Markery started listening.
    @Test func midiButtonsAreHeard() async throws {
        let heard = Heard()
        let receiver = ControlReceiver { message, _ in heard.all.withLock { $0.append(message) } }
        var settings = ControlReceiver.Settings()
        settings.hearsMIDI = true
        receiver.use(settings)
        defer { receiver.use(.init()) }
        guard receiver.problem == nil else { return }
        var client = MIDIClientRef()
        guard MIDIClientCreateWithBlock("Markery test" as CFString, &client, nil) == noErr else { return }
        defer { MIDIClientDispose(client) }
        var (controller, own, port) = (MIDIEndpointRef(), MIDIEndpointRef(), MIDIPortRef())
        MIDISourceCreateWithProtocol(client, "Test Buttons" as CFString, ._1_0, &controller)
        MIDISourceCreateWithProtocol(client, "Markery Cues" as CFString, ._1_0, &own)
        MIDIOutputPortCreate(client, "out" as CFString, &port)
        func list(_ word: UInt32) -> MIDIEventList {
            var list = MIDIEventList()
            let packet = MIDIEventListInit(&list, ._1_0)
            _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, 1, [word])
            return list
        }
        // it's told of new ones a moment later, or once the main thread's free
        for _ in 0..<600 where heard.all.withLock({ $0.isEmpty }) {
            var (cue, press) = (list(0x2090_0101), list(0x2090_3C64))
            MIDIReceivedEventList(own, &cue)
            MIDIReceivedEventList(controller, &press)
            try await Task.sleep(for: .milliseconds(50))
        }
        let destination = MIDIPorts.all().first { $0.name == "Markery Control" }
        var program = list(0x20C1_0500)
        MIDISendEventList(port, try #require(destination).endpoint, &program)
        for _ in 0..<100 where !heard.all.withLock({ $0.contains(.midi("program 2 5")) }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        var fader = list(0x20B1_0740)
        MIDISendEventList(port, try #require(destination).endpoint, &fader)
        for _ in 0..<100 where !heard.all.withLock({ $0.contains(.fader("control 2 7", 64.0 / 127)) }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let all = heard.all.withLock { $0 }
        #expect(all.contains(.fader("control 2 7", 64.0 / 127)) && all.contains(.midi("control 2 7")))
        #expect(all.contains(.midi("note 1 60")) && all.contains(.midi("program 2 5")))
        #expect(!all.contains(.midi("note 1 1")), "Markery's own cues aren't buttons")
    }
}

private func artDmx(_ levels: [UInt8], universe: Int = 1, sequence: UInt8 = 0) -> [UInt8] {
    Array("Art-Net\0".utf8) + [0, 0x50, 0, 14, sequence, 0, UInt8(universe & 0xFF), UInt8(universe >> 8)]
        + [UInt8(levels.count >> 8), UInt8(levels.count & 0xFF)] + levels
}

private func sACN(
    _ levels: [UInt8], universe: Int = 1, priority: UInt8 = 100, sequence: UInt8 = 0, options: UInt8 = 0,
    source: UInt8 = 7
) -> [UInt8] {
    func word(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
    func long(_ count: Int) -> [UInt8] { word(0x7000 | count) }
    let count = levels.count
    let root: [UInt8] = [0, 0x10, 0, 0] + Array("ASC-E1.17\0\0\0".utf8) + long(110 + count) + [0, 0, 0, 4]
    let framing: [UInt8] = long(88 + count) + [0, 0, 0, 2] + [UInt8](repeating: 0, count: 64)
    let rest: [UInt8] = [priority, 0, 0, sequence, options] + word(universe)
    let data: [UInt8] = long(11 + count) + [2, 0xA1, 0, 0, 0, 1] + word(count + 1) + [0]
    return root + [UInt8](repeating: source, count: 16) + framing + rest + data + levels
}

@Test func levelsAreRead() throws {
    let art = try #require(DMXPacket(artNet: artDmx([1, 2, 3, 4], universe: 0x1203, sequence: 9), from: "a"))
    #expect(art.levels == [1, 2, 3, 4] && art.universe == 0x1203 && art.sequence == 9 && art.source == "a")
    let packet = sACN([5, 6], universe: 300, priority: 150, sequence: 4)
    let read = try #require(DMXPacket(sACN: packet))
    #expect(read.levels == [5, 6] && read.universe == 300 && read.priority == 150 && read.sequence == 4)
    #expect(!read.isOver && DMXPacket(sACN: sACN([], options: 0x40))?.isOver == true)
    #expect(DMXPacket(sACN: sACN([5], options: 0x80)) == nil, "only for a visualiser")
    for count in 0..<126 { #expect(DMXPacket(sACN: Array(packet.prefix(count))) == nil) }
    for count in 0..<18 { #expect(DMXPacket(artNet: Array(artDmx([1]).prefix(count)), from: "") == nil) }
    // one that says it's longer than it is
    #expect(DMXPacket(artNet: artDmx([1, 2, 3, 4]).dropLast(2), from: "")?.levels == [1, 2])
    #expect(DMXPacket(sACN: packet.dropLast())?.levels == [5])
}

@Test func eachChannelIsPressedOnce() throws {
    var presses = DMXPresses(address: 3, count: 2)
    var now = 0.0
    func hear(_ levels: [UInt8], _ sequence: UInt8, priority: UInt8 = 100, source: UInt8 = 1, options: UInt8 = 0)
        throws -> [Int]
    {
        now += 0.1
        let bytes = sACN(levels, priority: priority, sequence: sequence, options: options, source: source)
        return presses.press(try #require(DMXPacket(sACN: bytes)), at: now)
    }
    #expect(try hear([255, 255, 255, 0], 1) == [], "it was up when it was first heard")
    #expect(try hear([0, 0, 0, 0], 2) == [])
    #expect(try hear([255, 255, 127, 128], 3) == [1])
    #expect(try hear([0, 0, 255, 255], 4) == [0], "held ones aren't said again")
    #expect(try hear([0, 0, 0, 0], 3) == [], "overtaken")
    #expect(try hear([0, 0, 255, 255], 5) == [])
    #expect(try hear([0, 0, 0, 0], 6) == [])
    // a second console, with the same levels and then in charge
    #expect(try hear([0, 0, 255, 0], 1, source: 2) == [0])
    #expect(try hear([0, 0, 255, 0], 7) == [])
    #expect(try hear([0, 0, 0, 0], 1, priority: 200, source: 3) == [])
    #expect(try hear([0, 0, 0, 255], 8) == [], "the other's in charge")
    #expect(try hear([], 2, priority: 200, source: 3, options: 0x40) == [])
    #expect(try hear([0], 9) == [], "source 2 still has one up, and has just taken over")
    // back after a while, with one up
    now += 60
    #expect(try hear([0, 0, 0, 255], 1) == [])
    #expect(try hear([0, 0, 255, 255], 2) == [0])
}

private func send(_ packet: [UInt8], to port: UInt16, at address: UInt32) {
    let socket = socket(AF_INET, SOCK_DGRAM, 0)
    defer { close(socket) }
    var own = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
    setsockopt(socket, IPPROTO_IP, IP_MULTICAST_IF, &own, socklen_t(MemoryLayout<in_addr>.size))
    var to = sockaddr_in()
    to.sin_family = sa_family_t(AF_INET)
    to.sin_port = port.bigEndian
    to.sin_addr.s_addr = address.bigEndian
    withUnsafePointer(to: &to) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            _ = sendto(socket, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
}

/// Timecode and control both hear what's sent to this Mac alone.
@Test func artNetIsShared() async throws {
    let port = UInt16.random(in: 20_000...40_000)
    let pressed = Mutex<[Int]>([])
    let other = Mutex(0)
    let input = try DMXInput(.artNet, universe: 1, address: 1, count: 4, artNetPort: port) { channel, _ in
        pressed.withLock { $0.append(channel) }
    }
    let second = try ArtNetPort(port) { _, _ in other.withLock { $0 += 1 } }
    send(artDmx([0, 0, 0, 0]), to: port, at: INADDR_LOOPBACK)
    send(artDmx([0, 0, 255, 0]), to: port, at: INADDR_LOOPBACK)
    send(artDmx([255, 0, 255, 0], universe: 2), to: port, at: INADDR_LOOPBACK)
    for _ in 0..<250 where other.withLock({ $0 }) < 3 { try await Task.sleep(for: .milliseconds(20)) }
    #expect(pressed.withLock { $0 } == [2] && other.withLock { $0 } == 3)
    second.close()
    withExtendedLifetime(input) {}
}

@Test func sACNIsHeard() async throws {
    let pressed = Mutex<[Int]>([])
    let universe = Int.random(in: 20_000...30_000)
    let input = try DMXInput(.sACN, universe: universe, address: 1, count: 2) { channel, _ in
        pressed.withLock { $0.append(channel) }
    }
    let group = UInt32(239) << 24 | UInt32(255) << 16 | UInt32(universe)
    for sequence in 1...100 where pressed.withLock({ $0.isEmpty }) {
        send(
            sACN([0, sequence % 2 == 0 ? 255 : 0], universe: universe, sequence: UInt8(sequence)), to: 5568, at: group)
        try await Task.sleep(for: .milliseconds(30))
    }
    #expect(pressed.withLock { $0.first } == 1)
    withExtendedLifetime(input) {}
}
