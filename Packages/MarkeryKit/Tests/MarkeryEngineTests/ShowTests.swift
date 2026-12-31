import AVFAudio
import Foundation
import MarkeryModel
import Testing

@testable import MarkeryEngine

private func temporary() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "shows-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

/// A file with a value for each channel and place.
private func write(
    _ url: URL, channels: Int, seconds: Double, rate: Double = 48_000, _ value: (Int, Int) -> Float
) throws {
    let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))!
    let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: layout)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * rate))!
    buffer.frameLength = buffer.frameCapacity
    for channel in 0..<channels {
        for place in 0..<Int(buffer.frameLength) { buffer.floatChannelData![channel][place] = value(channel, place) }
    }
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
}

private func read(_ part: MediaPart, _ position: Int64, _ frames: Int) throws -> (left: [Float], right: [Float]) {
    let file = try AudioFile(part, sampleRate: 48_000)
    var (left, right) = ([Float](repeating: 9, count: frames), [Float](repeating: 9, count: frames))
    try left.withUnsafeMutableBufferPointer { left in
        try right.withUnsafeMutableBufferPointer { right in
            try file.read(at: position, frames: frames, left: left.baseAddress!, right: right.baseAddress!)
        }
    }
    return (left, right)
}

@Test func aPartOfAFileIsRead() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "ramp.wav")
    // each sample says where it is and which channel it's on
    try write(url, channels: 3, seconds: 1) { Float($1) / 48_000 / 4 + Float($0) / 4 }
    func ramp(_ place: Int, _ channel: Int) -> Float { Float(place) / 48_000 / 4 + Float(channel) / 4 }

    let quarter = Ticks(seconds: 0.25)
    var part = MediaPart(url, start: Ticks(seconds: 0.5), length: quarter, time: Ticks(seconds: 0.1), channels: [3])
    #expect(try AudioFile(part, sampleRate: 48_000).length == Int64(0.35 * 48_000))
    #expect(
        part.end(of: Ticks(seconds: 1)) == Ticks(seconds: 0.35)
            && part.end(of: Ticks(seconds: 0.6)) == Ticks(seconds: 0.2))
    // across its start, and across its end
    let start = try read(part, 4_790, 20)
    #expect(start.left[9] == 0 && abs(start.left[10] - ramp(24_000, 2)) < 1e-4 && start.left == start.right)
    let end = try read(part, 16_790, 20)
    #expect(abs(end.left[9] - ramp(35_999, 2)) < 1e-4 && end.left[10] == 0 && end.right[19] == 0)

    // the first two, half of each on both sides
    let mixed = try read(MediaPart(url, isMono: true), 100, 4)
    #expect(abs(mixed.left[0] - (ramp(100, 0) + ramp(100, 1)) / 2) < 1e-4 && mixed.left == mixed.right)

    part = MediaPart(url, channels: [2, 1])
    let swapped = try read(part, 100, 4)
    #expect(abs(swapped.left[0] - ramp(100, 1)) < 1e-4 && abs(swapped.right[0] - ramp(100, 0)) < 1e-4)
    part.side = .right
    #expect(try read(part, 100, 4).left == [0, 0, 0, 0])

    let peaks = try Peaks(url, channels: [1])
    let own = peaks.of(MediaPart(url, start: Ticks(seconds: 0.5), length: quarter, time: Ticks(seconds: 0.1)))
    #expect(abs(own.length - 0.35) < 0.001 && own.loudest(from: 0, to: 0.09) == 0)
    #expect(abs(own.loudest(from: 0.1, to: 0.2) - 0.15) < 0.01 && own.loudest(from: 0.36, to: 0.5) == 0)

    let copy = folder.appending(path: "copy.wav")
    try MediaPart(url, start: Ticks(seconds: 0.5), channels: [1]).write(to: copy)
    #expect(try AudioFile.about(copy).frames == 24_000 && abs(read(MediaPart(copy), 0, 1).left[0] - 0.125) < 1e-4)
}

private func run(_ start: Double, _ end: Double, _ first: String) -> TimecodeRun {
    TimecodeRun(start: start, end: end, first: Timecode(first, rate: .fps25)!, fps: 25)
}

@Test func timecodeIsInTheTracksTime() {
    let runs = [run(10, 50, "01:00:00:00"), run(60, 90, "02:00:00:00")]
    let url = URL(filePath: "/")
    let own = TimecodeRun.runs(runs, in: MediaPart(url, start: Ticks(seconds: 20), length: Ticks(seconds: 45)))
    #expect(own.count == 2 && own[0].start == 0 && own[0].first.description == "01:00:10:00" && own[0].end == 30)
    #expect(own[1].start == 40 && own[1].end == 45)
    let late = TimecodeRun.runs(runs, in: MediaPart(url, time: Ticks(seconds: 5)))
    #expect(late[0].start == 15 && late[0].offset == runs[0].offset - 125)
}

@Test func tracksAreFoundByTheirTimecode() {
    let known = ["01", "02", "03", "05"].map {
        ShowTrack.Known(id: $0, name: "Song \($0)", start: Timecode("\($0):00:00:00", rate: .fps25), length: 100)
    }
    let runs = [
        // a false start, then all of it
        run(5, 20, "02:00:00:00"), run(30, 135, "02:00:00:00"),
        // from part way in
        run(140, 230, "01:00:10:00"),
        // one the project hasn't got, and one only just started
        run(240, 300, "09:00:00:00"), run(310, 315, "05:00:00:00"),
    ]
    let found = ShowTrack.find(in: runs, of: known, length: 400)
    #expect(found.map(\.existing) == ["02", "01", nil] && found.map(\.isOn) == [true, true, false])
    #expect(found.map(\.start.seconds) == [30, 130, 240])
    #expect(found.map(\.end.seconds) == [130, 230, 300] && found[2].timecode?.description == "09:00:00:00")
    // a clock that ran all the way through
    #expect(ShowTrack.find(in: [run(0, 400, "19:30:00:00")], of: known, length: 400).isEmpty)
}

@Test func recordingsAreLinedUp() throws {
    #expect(LineUp.shift(of: [run(10, 50, "01:00:30:00")], against: [run(0, 100, "01:00:00:00")]) == 20)
    #expect(LineUp.shift(of: [run(10, 50, "02:00:30:00")], against: [run(0, 100, "01:00:00:00")]) == nil)

    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    var random = SystemRandomNumberGenerator()
    var hits: [Int] = []
    while (hits.last ?? 0) < 40 * 8_000 {
        hits.append((hits.last ?? 0) + Int.random(in: 1_200...6_000, using: &random))
    }
    func sound(_ url: URL, from: Double, seconds: Double, noise: Float, level: Float) throws {
        var samples = [Float](repeating: 0, count: Int(seconds * 8_000))
        for hit in hits {
            for tail in 0..<800 {
                let place = hit + tail - Int(from * 8_000)
                if samples.indices.contains(place) {
                    samples[place] += level * exp(-Float(tail) / 200) * (tail % 8 < 4 ? 1 : -1)
                }
            }
        }
        for place in samples.indices { samples[place] += Float.random(in: -noise...noise, using: &random) }
        try write(url, channels: 1, seconds: seconds, rate: 8_000) { samples[$1] }
    }
    let (desk, camera) = (folder.appending(path: "desk.wav"), folder.appending(path: "camera.wav"))
    try sound(desk, from: 0, seconds: 40, noise: 0.001, level: 0.7)
    // it started later, further away, in a noisy room
    try sound(camera, from: 7.31, seconds: 25, noise: 0.05, level: 0.3)
    let (a, b) = (try Peaks(desk), try Peaks(camera))
    let shift = try #require(LineUp.shift(of: [b], against: [a]))
    #expect(abs(shift - 7.31) < 0.01, "\(shift)")
    let back = try #require(LineUp.shift(of: [a], against: [b]))
    #expect(abs(back + 7.31) < 0.01, "\(back)")
    let other = folder.appending(path: "other.wav")
    try write(other, channels: 1, seconds: 25, rate: 8_000) { _, _ in Float.random(in: -0.1...0.1) }
    #expect(LineUp.shift(of: [try Peaks(other)], against: [a]) == nil)
}

@Test func timecodeThatStartsLateIsFound() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let signal = ltc(Timecode("01:00:00:00", rate: .fps25)!, seconds: 5)
    let bounce = folder.appending(path: "bounce.wav")
    // five seconds of it, near the end of a minute
    try write(bounce, channels: 2, seconds: 60) { channel, place in
        channel == 0
            ? stemValue(Int64(place)) : (45 * 48_000..<50 * 48_000).contains(place) ? signal[place - 45 * 48_000] : 0
    }
    #expect(TimecodeRun.channels(in: bounce) == [2])
}

@Test func timecodeIsFoundBesideTheSound() async throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let signal = ltc(Timecode("03:00:00:00", rate: .fps25)!, seconds: 4)
    // as a HyperDeck records it, and as OBS can
    let deck = folder.appending(path: "deck.wav")
    try write(deck, channels: 4, seconds: 4) { $0 == 2 ? signal[$1] : $0 < 2 ? stemValue(Int64($1)) : 0 }
    let obs = folder.appending(path: "obs.wav")
    try write(obs, channels: 2, seconds: 4) { $0 == 0 ? signal[$1] : stemValue(Int64($1)) }
    #expect(TimecodeRun.channels(in: deck) == [3] && TimecodeRun.channels(in: obs) == [1])
    #expect(try await TimecodeRun.read(deck, channels: [3]).map(\.offsetText) == ["03:00:00:00"])
    let scan = await MediaScan([obs])
    let start = try #require(scan.files.first?.start)
    #expect(start.source == .ltc && Timecode(at: start.time, rate: .fps25).description == "03:00:00:00")
    let stems = ImportPlan(files: scan.files).tracks.flatMap(\.stems)
    #expect(stems.map(\.channels) == [[2], [1]] && stems.map(\.stemType) == ["main", StemType.timecode.id])
}
