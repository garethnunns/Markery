import CoreMIDI
import Foundation
import MarkeryEngineCore
import Synchronization
import Testing

@testable import MarkeryEngine
@testable import MarkeryModel

private func control(_ value: UInt8) -> CueMessage.Ready { .control(channel: 0, controller: 1, value: value) }

/// Runs cues through a made-up playback, with a render each 512 samples that's
/// heard 20 ms after it's worked out. No position means it isn't playing.
private func play(
    _ stream: inout CueStream, for seconds: Double, speed: Double = 1, position: (Double) -> Double?
) -> [(host: Double, message: CueStream.Message)] {
    var clock = PlayClock()
    var sent: [(Double, CueStream.Message)] = []
    var (render, now, stopped) = (0.0, 0.0, 0.0)
    while now < seconds {
        while render < now + 0.02 {
            let place = position(render)
            stopped = place ?? stopped
            clock.add(.init(seconds: stopped, host: render, isPlaying: place != nil, speed: speed))
            render += 512.0 / 48_000
        }
        for message in stream.messages(at: now, clock) { sent.append((now, message)) }
        let next = stream.next(after: now, clock) ?? now + 0.01
        #expect(next > now - 1e-9)
        now = min(max(next, now) + 1e-7, now + 0.002)
    }
    return sent
}

@Test func cuesGoWhenThePlayheadReachesThem() {
    var stream = CueStream()
    stream.cues = [0, 0.5, 0.5, 1.2345].enumerated().map { TimedCue(seconds: $1, message: control(UInt8($0))) }
    let sent = play(&stream, for: 2) { $0 }
    #expect(sent.map(\.message) == (0..<4).map { .start(control($0)) })
    #expect(zip(sent, stream.cues).allSatisfy { $0.host - $1.seconds >= 0 && $0.host - $1.seconds < 1e-5 })
    // twice as fast
    _ = stream.finish()
    let fast = play(&stream, for: 1, speed: 2) { $0 * 2 }
    #expect(fast.count == 4 && abs(fast[3].host - 1.2345 / 2) < 1e-5)
}

@Test func cuesThatAreJumpedOverAreNot() {
    var stream = CueStream()
    stream.cues = (0..<10).map { TimedCue(seconds: Double($0) / 2, message: control(UInt8($0))) }
    let values = { (sent: [(host: Double, message: CueStream.Message)]) in
        sent.compactMap { if case .start(.control(_, _, let value)) = $0.message { value } else { nil } }
    }
    // starts on one, a hair late, then jumps over some to land on another
    #expect(values(play(&stream, for: 1.2) { $0 < 0.605 ? $0 + 1.0002 : $0 - 0.608 + 4.0002 }) == [2, 3, 8, 9])
    _ = stream.finish()
    #expect(values(play(&stream, for: 1) { _ in nil }).isEmpty)
    // Following timecode, it's put right by a little either way, with a stop.
    let nudged = play(&stream, for: 2) {
        $0 > 0.51 && $0 < 0.53 ? nil : $0 < 0.52 ? $0 : $0 < 0.95 ? $0 - 0.05 : $0 + 0.06
    }
    #expect(values(nudged) == [0, 1, 2, 3, 4])
}

@Test func cuesGoAgainEachTimeRoundALoop() {
    var stream = CueStream()
    stream.cues = [0.4, 0.5, 0.75, 0.9999, 1].enumerated().map { TimedCue(seconds: $1, message: control(UInt8($0))) }
    stream.loop = 0.5..<1
    let sent = play(&stream, for: 1.9) { $0 < 1 ? $0 : 0.5 + ($0 - 0.5).truncatingRemainder(dividingBy: 0.5) }
    #expect(sent.map(\.message) == [0, 1, 2, 3, 1, 2, 3, 1, 2].map { .start(control($0)) })
    let due = [0.4, 0.5, 0.75, 0.9999, 1, 1.25, 1.4999, 1.5, 1.75]
    #expect(zip(sent, due).allSatisfy { abs($0.host - $1) < 1e-4 }, "\(sent.map(\.host))")
}

@Test func notesEnd() {
    var stream = CueStream()
    let note = { (note: UInt8) in CueMessage.Ready.note(channel: 2, note: note, velocity: 100) }
    let end = { (note: UInt8) in CueStream.Message.end(channel: 2, note: note) }
    stream.cues = [
        TimedCue(seconds: 0.1, message: note(1)), TimedCue(seconds: 0.5, length: 5, message: note(2)),
        TimedCue(seconds: 1, message: note(2)), TimedCue(seconds: 1.05, length: 5, message: note(3)),
    ]
    let sent = play(&stream, for: 2) { $0 < 1.5 ? $0 : nil }
    #expect(
        sent.map(\.message) == [
            .start(note(1)), end(1), .start(note(2)), end(2), .start(note(2)), .start(note(3)), end(2), end(3),
        ])
    #expect(abs(sent[1].host - 0.2) < 1e-5 && abs(sent[7].host - 1.5) < 0.012, "all of them when it stops")
}

/// Out of the sender and back in through the Mac's own network and MIDI.
extension ThisMacsMIDI {
    @Test func cuesArrive() async throws {
        let socket = socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port = try withUnsafeMutablePointer(to: &address) {
            try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                try #require(bind(socket, address, size) == 0 && getsockname(socket, address, &size) == 0)
            }
            return UInt16(bigEndian: $0.pointee.sin_port)
        }
        _ = fcntl(socket, F_SETFL, O_NONBLOCK)

        let sender = TimecodeSender()
        var settings = TimecodeSender.Settings()
        settings.sendsOSC = true
        settings.oscAddresses = "127.0.0.1"
        sender.use(settings)
        #expect(sender.cueProblem?.contains("port") == true && sender.problem == nil)
        settings.oscAddresses = "127.0.0.1:\(port), 127.0.0.1:\(port)"
        sender.use(settings)
        #expect(sender.cueProblem == nil)
        defer { sender.use(.init()) }

        let sources = Set((0..<MIDIGetNumberOfSources()).map(MIDIGetSource))
        settings.sendsMIDICues = true
        sender.use(settings)
        nonisolated(unsafe) var heard: [UInt32] = []
        let hearing = DispatchQueue(label: "heard")
        hearing.sync { heard.reserveCapacity(100) }
        var client = MIDIClientRef()
        var input = MIDIPortRef()
        let source = (0..<MIDIGetNumberOfSources()).map(MIDIGetSource).first { !sources.contains($0) }
        if let source {
            MIDIClientCreateWithBlock("Markery test" as CFString, &client, nil)
            MIDIInputPortCreateWithProtocol(client, "in" as CFString, ._1_0, &input) { list, _ in
                for packet in list.unsafeSequence() {
                    for word in packet.words() { hearing.sync { heard.append(word) } }
                }
            }
            MIDIPortConnectSource(input, source, nil)
        }
        defer { if source != nil { MIDIClientDispose(client) } }

        let osc = CueMessage("osc /cue/1/start")!.ready(number: nil, name: "")!
        let url = try makeStem(seconds: 3)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = try Player(stems: [url], sampleRate: 48_000, outputs: 2)
        defer { player.close() }
        sender.follow(
            player, start: Timecode(frame: 0, rate: .fps25),
            cues: [
                TimedCue(seconds: 0.1, message: osc),
                TimedCue(seconds: 0.2, message: .note(channel: 1, note: 60, velocity: 99)),
                TimedCue(seconds: 0.25, message: .program(channel: 0, program: 5)),
            ])
        player.play()
        let planes = (0..<2).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: 480) }
        defer { for plane in planes { plane.deallocate() } }
        let began = mach_absolute_time()
        for i in 0..<60 {
            let when = began + UInt64(Double(i) * 0.01 / HostClock.secondsPerTick)
            while mach_absolute_time() < when { try await Task.sleep(for: .milliseconds(1)) }
            mk_render(player.engine, planes, 480, when + UInt64(0.05 / HostClock.secondsPerTick))
        }
        sender.follow(nil, start: Timecode(frame: 0, rate: .fps25))
        guard case .osc(let packet) = osc else { return }
        var bytes = [UInt8](repeating: 0, count: 256)
        var count = 0
        while case let size = recv(socket, &bytes, 256, 0), size > 0 {
            #expect(Array(bytes[..<size]) == packet)
            count += 1
        }
        #expect(count == 2, "once to each address")
        #expect(sender.cueProblem == nil)
        if source != nil {
            for _ in 0..<100 where hearing.sync(execute: { heard.count }) < 3 {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(hearing.sync { heard } == [0x2091_3C63, 0x20C0_0500, 0x2081_3C00])
        }
    }
}
