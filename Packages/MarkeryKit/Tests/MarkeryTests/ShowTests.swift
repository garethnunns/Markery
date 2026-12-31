import AVFAudio
import Foundation
import MarkeryEngineCore
import Testing

@testable import Markery
@testable import MarkeryEngine
@testable import MarkeryModel

private let rate = 48_000.0

private func write(_ url: URL, _ channels: [[Float]]) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels.count))!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(channels[0].count))!
    buffer.frameLength = buffer.frameCapacity
    for (place, channel) in channels.enumerated() {
        let to = buffer.floatChannelData![place]
        for (at, sample) in channel.enumerated() { to[at] = sample }
    }
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
}

private func ltc(_ start: Timecode, seconds: Double) -> [Float] {
    let engine = mk_create(Int32(rate), 1, 1, 4)!
    defer { mk_destroy(engine) }
    mk_set_ltc(engine, 0, Int32(start.rate.rawValue), Int32(start.frame), 0.4)
    mk_set_playing(engine, true)
    var signal: [Float] = []
    var output = [Float](repeating: 0, count: 512)
    var at: Int64 = 0
    while signal.count < Int(seconds * rate) {
        while let block = mk_begin_block(engine) {
            for i in 0..<(2 * Int(MK_BLOCK_FRAMES)) { block[i] = 0 }
            mk_commit_block(engine, at, Int32(MK_BLOCK_FRAMES), 0, false)
            at += Int64(MK_BLOCK_FRAMES)
        }
        output.withUnsafeMutableBufferPointer { output in
            var to = output.baseAddress!
            mk_render(engine, &to, 512, 0)
        }
        signal += output
    }
    return Array(signal.prefix(Int(seconds * rate)))
}

/// Hits at no regular time, so there's only one way they line up.
private func hits(_ seconds: Double) -> [Float] {
    var sound = [Float](repeating: 0, count: Int(seconds * rate))
    var place = 4_000
    while place < sound.count - 9_600 {
        for tail in 0..<4_800 { sound[place + tail] = 0.6 * exp(-Float(tail) / 900) * sin(Float(tail) * 0.06) }
        place += Int.random(in: 6_000...30_000)
    }
    return sound
}

/// Away from the main thread, which macOS needs to say what MIDI is plugged in
/// to the tests that run beside these.
private func record(in folder: URL) throws {
    let sound = hits(40)
    for name in ["First", "Second"] { try write(folder.appending(path: "In/\(name).wav"), [hits(12)]) }
    var code = [Float](repeating: 0, count: Int(40 * rate))
    for (at, start) in [(3, "02:00:00:00"), (18, "01:00:00:00")] {
        code.replaceSubrange(
            at * 48_000..<(at + 13) * 48_000, with: ltc(Timecode(start, rate: .fps25)!, seconds: 13))
    }
    let show = folder.appending(path: "Night One")
    try write(show.appending(path: "60-LTC-0101.wav"), [code])
    try write(show.appending(path: "61-Mix L-0101.wav"), [sound])
    try write(show.appending(path: "62-Mix R-0101.wav"), [sound])
    try write(
        show.appending(path: "Camera.wav"),
        [sound[96_000..<(36 * 48_000)].map { $0 * 0.4 + Float.random(in: -0.02...0.02) }])
}

/// A show of two tracks that are in the project: One is played second. A desk
/// has it on two files with the timecode on a third, and somebody's camera was
/// started two seconds later.
@MainActor func withShow(_ body: @MainActor (Document, URL) async throws -> Void) async throws {
    let layout = Layouts.shared.last
    defer { Layouts.shared.last = layout }
    try await withDocument { document, tracks in
        let folder = tracks.deletingLastPathComponent()
        try await Task.detached { try record(in: folder) }.value
        document.offer([folder.appending(path: "In/First.wav"), folder.appending(path: "In/Second.wav")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        for (place, track) in document.plainTracks.enumerated() {
            document.edit("Start", [Change(track.id).setting(.startTimecode, "0\(place + 1):00:00:00")])
        }

        let show = folder.appending(path: "Night One")
        document.offer([show])
        try await wait { document.isScanning }
        document.plan?.join()
        document.plan?.tracks[0].isShow = true
        document.plan?.tracks[0].name = "Night One"
        let stems = try #require(document.plan?.tracks[0].stems)
        #expect(stems.map(\.side) == [nil, .left, .right, nil] && stems[0].stemType == StemType.timecode.id)
        document.performImport()
        try await wait { document.isImporting || document.isLiningUp || document.transport.isLoading }
        #expect(document.error == nil && document.isShow && document.track?[.name] == "Night One")
        try await body(document, folder)
    }
}

@MainActor @Test func aShowIsLinedUpAndSplit() async throws {
    try await withShow { document, folder in
        let show = try #require(document.track)
        let camera = try #require(document.stems.first { $0.name == "Camera" })
        #expect(abs(camera.start - 2) < 0.01 && camera.part?.start == Ticks(0), "\(camera.start)")
        #expect(document.stems.filter { $0.name != "Camera" }.allSatisfy { $0.start == 0 && !$0.isPart })

        document.addLane()
        document.addMarker(at: 5)
        document.addMarker(at: 25)
        let tracks = await document.findTracks(by: .timecode)
        #expect(tracks.map(\.name) == ["Second", "First"])
        #expect(tracks.map { ($0.start.seconds * 100).rounded() / 100 } == [3, 18])
        #expect(abs(tracks[0].end.seconds - 16) < 0.1, "until its timecode stops, as there's nothing till the next")

        document.splitShow(into: tracks, named: "Night One", runsOn: 5, takesMarkers: true)
        #expect(document.undoLabel == "Split Night One into tracks" && document.error == nil)
        #expect(document.sections.map(\.name) == ["Second", "First"] && document.track?.id == show.id)

        // into the second track, at the same moment
        document.transport.seek(to: 20)
        #expect(document.otherSide == "First")
        document.goBetweenShowAndTrack()
        try await wait { document.transport.isLoading }
        let first = try #require(document.track)
        #expect(first[.name] == "First" && abs(document.transport.position - 2) < 0.01)
        #expect(document.versions.count == 2 && first[.version] != document.version(of: first), "it's only listened to")
        #expect(
            Set(document.stems.map(\.name)) == ["LTC-0101", "Mix L-0101", "Mix R-0101", "Camera"],
            "\(document.stems.map(\.name))")
        // it goes on into what came next
        #expect(document.stems.map(\.name) == ["LTC-0101", "Mix L-0101", "Mix R-0101", "Camera"], "as in the show")
        #expect(document.sheet?.stems.count == 4, "what's playing is what's exported")
        #expect(document.stems.allSatisfy { abs($0.end - 18) < 0.15 }, "\(document.stems.map(\.end))")
        #expect(document.markers.map { ($0.time.seconds * 10).rounded() / 10 } == [7])
        for stem in document.timecode { await document.readTimecode(of: stem) }
        #expect(document.ltcStart?.description == "01:00:00:00")
        #expect(document.track(at: 3_605)?.track.id == first.id, "timecode is for the song, not the show")

        // and back
        document.goBetweenShowAndTrack()
        try await wait { document.transport.isLoading }
        #expect(document.track?.id == show.id && abs(document.transport.position - 20) < 0.01)

        // again, once it's been moved: they're put right, not added
        let versions = document.project.all(.version).count
        let again = await document.findTracks(by: .sections)
        #expect(again.map(\.existing) == tracks.map(\.existing))
        document.splitShow(into: again, named: "Night One", runsOn: 0, takesMarkers: true)
        #expect(document.project.all(.version).count == versions && document.sections.count == 2)
        // and by timecode, which doesn't say which section it was
        document.splitShow(into: tracks, named: "Night One", runsOn: 5, takesMarkers: true)
        #expect(document.project.all(.version).count == versions && document.sections.count == 2)
        for _ in 0..<3 { document.undo() }
        #expect(document.sections.isEmpty && document.project.all(.version).count == versions - 2)
    }
}

@MainActor @Test func aStemIsMovedAlong() async throws {
    try await withShow { document, _ in
        let stem = { try #require(document.stems.first { $0.name == "Camera" }) }
        document.place(try stem(), at: 1.5)
        #expect(try stem().start == 1.5 && abs(stem().end - 35.5) < 0.001)
        document.place(try stem(), at: -3)
        #expect(try stem().start == 0 && abs(stem().end - 31) < 0.001 && stem().clip?[.mediaStart]?.seconds == 3)
        document.place(try stem(), at: 0)
        #expect(try stem().isPart == false)

        // tracks the project hasn't got
        document.addSection(at: 0)
        document.addSection(at: 20)
        var found = await document.findTracks(by: .sections)
        #expect(found.map(\.existing) == [nil, nil] && found.map(\.name) == ["Section 1", "Section 2"])
        found[1].name = "Encore"
        found[0].isOn = false
        document.splitShow(into: found, named: "Night One", runsOn: 30, takesMarkers: false)
        let encore = try #require(document.plainTracks.first { $0[.name] == "Encore" })
        document.choose(track: encore)
        #expect(document.stems.count == 4 && document.versions.count == 1 && abs(document.length - 20) < 0.01)
        #expect(document.stems.first { $0.name == "Mix L-0101" }?.item[.side] == .left)
    }
}
