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
        for _ in 0..<100 where heard.sync(execute: { words.isEmpty }) {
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
        // it's told of new ones a moment later
        for _ in 0..<100 where heard.all.withLock({ $0.isEmpty }) {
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
        let all = heard.all.withLock { $0 }
        #expect(all.contains(.midi("note 1 60")) && all.contains(.midi("program 2 5")))
        #expect(!all.contains(.midi("note 1 1")), "Markery's own cues aren't buttons")
    }
}
