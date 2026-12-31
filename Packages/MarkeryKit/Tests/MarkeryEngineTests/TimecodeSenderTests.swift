import CoreMIDI
import Foundation
import MarkeryEngineCore
import Synchronization
import Testing

@testable import MarkeryEngine
@testable import MarkeryModel

/// Puts quarter frames back together, as a console does.
private func decode(_ quarters: [UInt8]) -> [Timecode] {
    var codes: [Timecode] = []
    var parts = [Int](repeating: 0, count: 8)
    var expected = 0
    for byte in quarters {
        let piece = Int(byte >> 4)
        guard piece == expected else {
            expected = 0
            continue
        }
        parts[piece] = Int(byte & 15)
        expected = (expected + 1) % 8
        guard piece == 7 else { continue }
        let rate = TimecodeRate(rawValue: parts[7] >> 1 & 3)!
        codes.append(
            Timecode(
                hours: parts[6] | (parts[7] & 1) << 4, minutes: parts[4] | parts[5] << 4,
                seconds: parts[2] | parts[3] << 4, frames: parts[0] | parts[1] << 4, rate: rate))
    }
    return codes
}

/// Runs a stream through a made-up playback, with a render each 512 samples
/// that's heard 20 ms after it's worked out.
private func play(
    _ stream: inout TimecodeStream, for seconds: Double, speed: Double = 1, position: (Double) -> Double
) -> [(host: Double, message: TimecodeStream.Message)] {
    var sent: [(Double, TimecodeStream.Message)] = []
    var render = 0.0
    var now = 0.0
    while now < seconds {
        while render < now + 0.02 {
            stream.clock.add(.init(seconds: position(render), host: render, isPlaying: true, speed: speed))
            render += 512.0 / 48_000
        }
        for message in stream.messages(at: now) { sent.append((now, message)) }
        now = min(max(stream.next(after: now) ?? now, now) + 1e-7, now + 0.002)
    }
    return sent
}

@Test(arguments: TimecodeRate.allCases) func mtcAndArtNetFollowTheTrack(rate: TimecodeRate) {
    var stream = TimecodeStream()
    // over a minute, where drop frame drops
    stream.start = Timecode(hours: 23, minutes: 59, seconds: 57, frames: 0, rate: rate)
    let sent = play(&stream, for: 5) { $0 }
    #expect(sent[0].message == .full(stream.start))
    let frame = Double(rate.ticksPerFrame) / Double(Ticks.perSecond)

    let frames = sent.compactMap { sent in
        if case .frame(let code) = sent.message { (sent.host, code.frame - stream.start.frame) } else { nil }
    }
    #expect(frames.map(\.1) == Array(0..<Int64(frames.count)) && Double(frames.count) >= 5 / frame - 1)
    #expect(frames.allSatisfy { abs($0.0 - Double($0.1) * frame) < 1e-5 })

    let quarters = sent.compactMap { if case .quarter(let byte) = $0.message { ($0.host, byte) } else { nil } }
    #expect(zip(quarters.dropFirst(), quarters).allSatisfy { abs($0.0 - $1.0 - frame / 4) < 1e-5 })
    let codes = decode(quarters.map(\.1))
    #expect(
        codes.count > 50
            && codes[0].description
                == Timecode(frame: stream.start.frame + stream.start.frame % 2, rate: rate).description
    )
    #expect(
        zip(codes.dropFirst(), codes).allSatisfy {
            $0.description == Timecode(frame: $1.frame + 2, rate: rate).description
        })
}

@Test func timecodeJumpsWhenTheLoopIsHeardToGoRound() {
    var stream = TimecodeStream()
    stream.start = Timecode("01:00:00:00", rate: .fps25)!
    let sent = play(&stream, for: 2.5) { $0.truncatingRemainder(dividingBy: 1) }
    let jumps = sent.compactMap { if case .full(let code) = $0.message { ($0.host, code) } else { nil } }
    #expect(jumps.map(\.1.description) == Array(repeating: "01:00:00:00", count: 3))
    #expect(zip(jumps.map(\.0), [0, 1, 2]).allSatisfy { $0 - $1 >= 0 && $0 - $1 < 0.013 }, "not when it's rendered")
    #expect(
        decode(sent.compactMap { if case .quarter(let byte) = $0.message { byte } else { nil } }).allSatisfy {
            $0.frame - stream.start.frame < 26
        })
}

@Test func timecodeGoesAtTheSpeedOfTheTrack() {
    var stream = TimecodeStream()
    let sent = play(&stream, for: 4, speed: 1.06) { $0 * 1.06 }
    let frames = sent.compactMap { if case .frame(let code) = $0.message { code.frame } else { nil } }
    #expect(frames == Array(0..<106))
    #expect(sent.filter { if case .full = $0.message { true } else { false } }.count == 1)
}

@Test func timecodeSaysWhereItStopped() {
    var stream = TimecodeStream()
    stream.clock.add(.init(seconds: 0, host: 0, isPlaying: false))
    #expect(stream.messages(at: 0) == [.full(Timecode(frame: 0, rate: .fps25))] && stream.messages(at: 1).isEmpty)
    #expect(stream.next(after: 1) == nil)
    // somebody moves the playhead
    stream.clock.add(.init(seconds: 10, host: 2, isPlaying: false))
    #expect(stream.messages(at: 2) == [.full(Timecode("00:00:10:00", rate: .fps25)!)])
    // and a render that's only later isn't a jump
    stream.clock.add(.init(seconds: 10, host: 3, isPlaying: false))
    #expect(stream.messages(at: 3).isEmpty)
}

/// Woken this late as a track starts, it either sends the first timecode or
/// waits for the next, two frames on: it never sends one that's out of date.
@Test(arguments: [(0.0, 0), (0.003, 0), (0.005, 2), (0.03, 2)])
func aLateStartGoesFromTheNextTimecode(late: Double, first: Int64) {
    var stream = TimecodeStream()
    stream.clock.add(.init(seconds: 0, host: 1, isPlaying: true))
    var quarters: [UInt8] = []
    var now = 1 + late
    while now < 1.5 {
        for case .quarter(let byte) in stream.messages(at: now) { quarters.append(byte) }
        now = max(now + 0.0001, stream.next(after: now) ?? 2)
    }
    #expect(decode(quarters).first?.frame == first)
}

@Test func packetsAreAsTheStandardsSay() {
    let code = Timecode("10:51:36:07", rate: .fps30)!
    #expect(code.artNet == [0x41, 0x72, 0x74, 0x2D, 0x4E, 0x65, 0x74, 0, 0, 0x97, 0, 14, 0, 0, 7, 36, 51, 10, 3])
    #expect(code.fullFrame == [0x7F, 0x7F, 1, 1, 0x6A, 51, 36, 7])
}

@Test func ltcHasItsOutputToItself() {
    for (ltc, music) in [(1, 0), (0, 1)] {
        let bench = Bench()
        let only = Bench()
        for bench in [bench, only] {
            mk_set_ltc(bench.engine, Int32(ltc), 1, 90_000, 0.5)
            mk_set_playing(bench.engine, true)
        }
        // left and right are opposites here, so the two together are silent
        bench.feed(at: 0) { _, _ in 0.25 }
        only.feed(at: 0)
        let (mixed, clean) = (bench.render(512), only.render(512))
        #expect(mixed[ltc] == clean[ltc] && mixed[music].allSatisfy { $0 == 0 })
        #expect(clean[ltc].contains { $0 != 0 })
    }
    let bench = Bench(outputs: 4)
    mk_set_ltc(bench.engine, 3, 1, 0, 0.5)
    mk_set_playing(bench.engine, true)
    bench.feed(at: 0) { _, _ in 0.25 }
    let out = bench.render(512)
    #expect(out[0][500] == 0.25 && out[1][500] == -0.25, "music on other outputs is as it was")
}

/// One at a time, as they all hear each other.
@Suite(.serialized) struct ThisMacsMIDI {
    init() async { await MIDISetup.start() }

    /// Both, out of the sender and back in through the Mac's own network and MIDI.
    @Test func timecodeArrives() async throws {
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

        let url = try makeStem(seconds: 3)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = try Player(stems: [url], sampleRate: 48_000, outputs: 2)
        defer { player.close() }
        let sender = TimecodeSender()
        var settings = TimecodeSender.Settings()
        settings.sendsArtNet = true
        settings.address = "127.0.0.1"
        settings.artNetPort = port
        settings.sendsMTC = true
        sender.use(settings)
        // no MIDI on a computer without the Mac's MIDI server, as some that run
        // tests are
        nonisolated(unsafe) var heard: [UInt8] = []
        // A queue, not a lock: the thread sanitiser can't see that CoreMIDI's thread
        // starts after this is made.
        let hearing = DispatchQueue(label: "heard")
        hearing.sync { heard.reserveCapacity(1_000) }
        var client = MIDIClientRef()
        var input = MIDIPortRef()
        let source = sender.midiSource
        if let source {
            MIDIClientCreateWithBlock("Markery test" as CFString, &client, nil)
            MIDIInputPortCreateWithProtocol(client, "in" as CFString, ._1_0, &input) { list, _ in
                for packet in list.unsafeSequence() {
                    for word in packet.words() where word >> 16 == 0x10F1 {
                        hearing.sync { heard.append(UInt8(word >> 8 & 0x7F)) }
                    }
                }
            }
            MIDIPortConnectSource(input, source, nil)
        }
        defer { if source != nil { MIDIClientDispose(client) } }
        sender.follow(player, start: Timecode("01:00:00:00", rate: .fps25)!)
        player.play()

        // Rendered by hand, in time with the Mac's clock.
        // As a device does, it asks for sound a little before it's heard.
        let began = mach_absolute_time()
        let ahead = UInt64(0.05 / HostClock.secondsPerTick)
        let block = 480
        let planes = (0..<2).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: block) }
        defer { for plane in planes { plane.deallocate() } }
        var got: [String] = []
        var bytes = [UInt8](repeating: 0, count: 64)
        for i in 0..<100 {
            let when = began + UInt64(Double(i) * 0.01 / HostClock.secondsPerTick)
            while mach_absolute_time() < when { try await Task.sleep(for: .milliseconds(1)) }
            mk_render(player.engine, planes, Int32(block), when + ahead)
            while recv(socket, &bytes, 64, 0) == 19 {
                got.append(bytes[14..<18].reversed().map { "\($0)" }.joined(separator: ":"))
            }
        }
        sender.follow(nil, start: Timecode(frame: 0, rate: .fps25))
        settings.sendsArtNet = false
        settings.sendsMTC = false
        sender.use(settings)
        #expect(got.count > 15)
        if source != nil {
            #expect(sender.problem == nil)
            let codes = decode(hearing.sync { heard })
            let first = Timecode("01:00:00:00", rate: .fps25)!.frame
            // a slow computer can wake it too late for the first
            #expect(codes.count > 6 && codes.first.map { [0, 2].contains($0.frame - first) } == true, "\(codes)")
            #expect(zip(codes, codes.dropFirst()).allSatisfy { $0.frame < $1.frame }, "\(codes)")
        }
        #expect(got.first == "1:0:0:0" && Set(got).count == got.count)
    }
}
