import AVFoundation
import Foundation
import MarkeryModel
import Testing

@testable import MarkeryEngine

@Test func aScanFindsWhatCanBePlayed() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder.appending(path: "Song/Stems"), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: makeStem(seconds: 1.5), to: folder.appending(path: "Song/Stems/Kick.wav"))
    try FileManager.default.moveItem(
        at: makeStem(seconds: 2, rate: 44_100, channels: 1), to: folder.appending(path: "Song/Stems/Bass.wav"))
    try Data("not sound".utf8).write(to: folder.appending(path: "Song/Broken.wav"))
    try Data("not a video".utf8).write(to: folder.appending(path: "Song/Broken.mov"))
    try Data("notes".utf8).write(to: folder.appending(path: "Song/Notes.txt"))
    try Data("hidden".utf8).write(to: folder.appending(path: "Song/._Kick.wav"))

    let scan = await MediaScan([folder.appending(path: "Song")])
    #expect(scan.files.map(\.url.lastPathComponent) == ["Bass.wav", "Kick.wav"])
    #expect(scan.files.map(\.length) == [Ticks(seconds: 2), Ticks(seconds: 1.5)])
    #expect(scan.files.map(\.sampleRate) == [44_100, 48_000])
    #expect(scan.files.map(\.channels) == [1, 2])
    #expect(scan.unreadable.map(\.lastPathComponent) == ["Broken.mov", "Broken.wav"])

    let plan = ImportPlan(files: scan.files)
    #expect(plan.tracks.map(\.name) == ["Song"])
    #expect(plan.tracks[0].stems.map(\.stemType) == ["bass", "kick"])
}

@Test func aRecordersTimeIsRead() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    func number(_ value: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(value >> ($0 * 8) & 0xFF) }) }
    func write(_ samples: Int) throws {
        let bext = Data(count: 338) + number(samples, 8) + Data(count: 256)
        let format = number(1, 2) + number(1, 2) + number(48_000, 4) + number(96_000, 4) + number(2, 2) + number(16, 2)
        let chunks: [(String, Data)] = [("bext", bext), ("fmt ", format), ("data", Data(count: 96))]
        let body = chunks.reduce(Data("WAVE".utf8)) { $0 + Data($1.0.utf8) + number($1.1.count, 4) + $1.1 }
        try (Data("RIFF".utf8) + number(body.count, 4) + body).write(to: url)
    }
    try write(48_000 * 7_200)
    #expect(StartFinder.broadcast(url) == Ticks(seconds: 7_200))
    try write(48_000 * 12)
    #expect(StartFinder.broadcast(url) == nil)
    try Data("RIFF".utf8).write(to: url)
    #expect(StartFinder.broadcast(url) == nil)
}

@Test func peaksFollowTheFile() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = try makeStem(seconds: 2.001, rate: 44_100)
    let saved = folder.appending(path: "waveforms/a.peaks")
    let peaks = try await Peaks.read(url, saved: saved, saves: true)
    #expect(peaks.values.count == 1379 && peaks.low.count == 345 && abs(peaks.length - 2.001) < 0.0001)
    let expected = stemValue(64 * 41 - 1)
    #expect(peaks.loudest(from: 0, to: 64.0 * 41 / 44_100) >= expected)
    #expect(peaks.loudest(from: 0, to: 64.0 * 41 / 44_100) <= expected + 1 / 255)
    #expect(peaks.loudest(from: 3, to: 4) == 0)

    // the second time there's no need of the file
    try FileManager.default.removeItem(at: url)
    let again = try await Peaks.read(nil, saved: saved, saves: false)
    #expect(again.data == peaks.data && again.length == peaks.length)
    // one that's cut short isn't used, nor is a folder made for a project that isn't there
    #expect(Peaks(peaks.data.dropLast()) == nil && Peaks(Data("MKPEAKS2".utf8)) == nil)
    await #expect(throws: CocoaError.self) { try await Peaks.read(nil, saved: nil, saves: false) }
}

@Test func peaksKnowMonoInStereo() async throws {
    for (right, isMono) in [(Float(0.5), true), (0.4, false)] {
        let url = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
        buffer.frameLength = 4_800
        for i in 0..<4_800 {
            buffer.floatChannelData![0][i] = sin(Float(i) / 10) * 0.5
            buffer.floatChannelData![1][i] = sin(Float(i) / 10) * right
        }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        let peaks = try Peaks(url)
        #expect(peaks.isMono == isMono && Peaks(peaks.data)?.isMono == isMono)
    }
}

@Test func peaksKnowLowFromHigh() async throws {
    for (frequency, band) in [(60.0, 0), (700, 1), (8_000, 2)] {
        let url = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
        buffer.frameLength = 48_000
        for i in 0..<48_000 {
            buffer.floatChannelData![0][i] = Float(sin(2 * Double.pi * frequency * Double(i) / 48_000)) / 2
        }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        let bands = try Peaks(url).bands(from: 0.5, to: 0.9)
        let found = [bands.low, bands.middle, bands.high]
        #expect(found.firstIndex(of: found.max()!) == band)
        #expect(found[band] > 0.35)
    }
}
