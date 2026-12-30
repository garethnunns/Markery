import Foundation
import MarkeryEngineCore
import Testing

@testable import MarkeryEngine
@testable import MarkeryModel

/// A clock that has been told of frames at some speed, each a little late.
private func clock(_ speed: Double, from start: Timecode, for seconds: Double) -> IncomingClock {
    var clock = IncomingClock()
    let frame = Double(start.rate.ticksPerFrame) / Double(Ticks.perSecond)
    for count in 0..<Int(seconds * speed / frame) {
        let late = Double(count * 7 % 5) * 0.0004
        clock.add(
            .init(
                code: Timecode(frame: start.frame + Int64(count), rate: start.rate),
                host: 100 + Double(count) * frame / speed + late))
    }
    return clock
}

@Test(arguments: [1.0, 1.06, 0.5]) func incomingTimecodeHasASpeed(_ speed: Double) throws {
    let start = Timecode("01:00:00:00", rate: .fps2997Drop)!
    let clock = clock(speed, from: start, for: 2)
    guard case .running(let seconds, let found, .fps2997Drop) = clock.state(at: 102) else {
        Issue.record("\(clock.state(at: 102))")
        return
    }
    #expect(abs(found - speed) < 0.01 && abs(seconds - start.time.seconds - 2 * speed) < 0.004)
    guard case .stopped(let last) = clock.state(at: 103) else {
        Issue.record("\(clock.state(at: 103))")
        return
    }
    #expect(abs(last.time.seconds - start.time.seconds - 2 * speed) < 0.1)
}

@Test func incomingTimecodeStopsAndJumps() {
    let start = Timecode("01:00:00:00", rate: .fps25)!
    #expect(IncomingClock().state(at: 0) == .nothing)
    var clock = clock(1, from: start, for: 1)
    let next = Timecode("02:00:00:00", rate: .fps25)!
    clock.add(.init(code: next, host: 101))
    #expect(clock.state(at: 101) == .starting(next), "a jump's speed isn't known yet")
    // the same one again and again is a stop
    for count in 1...5 { clock.add(.init(code: next, host: 101 + Double(count) * 0.04)) }
    #expect(clock.state(at: 101.2) == .stopped(next))
    clock.add(.init(code: start, host: 102, isStill: true))
    #expect(clock.state(at: 102) == .stopped(start))
}

@Test(arguments: TimecodeRate.allCases) func whatIsSentCanBeRead(rate: TimecodeRate) {
    let start = Timecode("09:59:58:00", rate: rate)!
    #expect(Timecode(artNet: start.artNet) == start && Timecode(fullFrame: start.fullFrame) == start)
    #expect(Timecode(artNet: start.artNet.dropLast()) == nil && Timecode(fullFrame: [0x7F, 0x7F, 1, 1]) == nil)
    var stream = TimecodeStream()
    stream.start = start
    var quarters = QuarterFrames()
    var found: [IncomingClock.Frame] = []
    var now = 0.0
    while now < 3 {
        stream.clock.add(.init(seconds: now, host: now, isPlaying: true))
        for message in stream.messages(at: now) {
            if case .quarter(let byte) = message, let frame = quarters.add(byte, at: now) { found.append(frame) }
        }
        now += 0.001
    }
    #expect(found.count > 30)
    #expect(found.allSatisfy { abs($0.code.time.seconds - start.time.seconds - $0.host) < 0.0025 }, "\(found[0])")
}

@Test func artNetIsFollowed() async throws {
    let receiver = TimecodeReceiver()
    let port = UInt16.random(in: 20_000...40_000)
    receiver.listen(to: .artNet(port: port))
    #expect(receiver.problem == nil)
    let socket = socket(AF_INET, SOCK_DGRAM, 0)
    defer { close(socket) }
    var to = sockaddr_in()
    to.sin_family = sa_family_t(AF_INET)
    to.sin_port = port.bigEndian
    to.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
    let start = Timecode("01:00:00:00", rate: .fps25)!
    let began = HostClock.now
    for count in 0..<20 {
        let packet = Timecode(frame: start.frame + Int64(count), rate: .fps25).artNet
        withUnsafePointer(to: &to) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = sendto(socket, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        let next = began + Double(count + 1) * 0.04 - HostClock.now
        if next > 0 { try await Task.sleep(for: .seconds(next)) }
    }
    // a busy computer can be a while reading them
    let last = IncomingClock.State.stopped(Timecode(frame: start.frame + 19, rate: .fps25))
    for _ in 0..<250 where receiver.clock.state(at: HostClock.now) != last {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(receiver.clock.state(at: HostClock.now) == last)
    receiver.listen(to: nil)
    #expect(receiver.clock.state(at: HostClock.now) == .nothing)
}

extension ThisMacsMIDI {
    /// Through the Mac's own MIDI, if it has it.
    @Test func mtcIsFollowed() async throws {
        let receiver = TimecodeReceiver()
        receiver.listen(to: .mtc)
        defer { receiver.listen(to: nil) }
        guard receiver.problem == nil else { return }
        let url = try makeStem(seconds: 5)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = try Player(stems: [url], sampleRate: 48_000, outputs: 2)
        defer { player.close() }
        let sender = TimecodeSender()
        let start = Timecode("07:00:00:00", rate: .fps25)!
        sender.follow(player, start: start)
        var settings = TimecodeSender.Settings()
        settings.sendsMTC = true
        settings.ports = ["Markery"]
        sender.use(settings)
        defer {
            sender.use(.init())
            sender.follow(nil, start: start)
        }
        for _ in 0..<100 where receiver.clock.state(at: HostClock.now) == .nothing {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(receiver.clock.state(at: HostClock.now) == .stopped(start))
    }
}

/// LTC as the engine makes it, a buffer at a time as an input gives it.
@Test func ltcIsReadAsItArrives() {
    let bench = Bench()
    mk_set_ltc(bench.engine, 0, 1, 90_000, 0.5)
    mk_set_playing(bench.engine, true)
    var reader = LTCReader(rate: 48_000)
    var clock = IncomingClock()
    var last: LTCReader.Frame?
    for block in 0..<100 {
        bench.feed(at: Int64(block) * 512)
        bench.render(512)[0].withUnsafeBufferPointer { reader.read($0) }
        for frame in reader.take() {
            if let last, frame.follows(last) { clock.add(.init(code: frame.code, host: frame.start)) }
            last = frame
        }
    }
    #expect(abs(reader.seconds - 51_200.0 / 48_000) < 1e-9)
    guard case .running(let seconds, let speed, .fps25) = clock.state(at: reader.seconds) else {
        Issue.record("\(clock.state(at: reader.seconds))")
        return
    }
    #expect(abs(speed - 1) < 0.002 && abs(seconds - 3600 - reader.seconds) < 0.001, "\(seconds) \(speed)")
}
