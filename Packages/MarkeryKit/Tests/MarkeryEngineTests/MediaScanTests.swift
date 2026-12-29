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
    #expect(plan.songs.map(\.name) == ["Song"])
    #expect(plan.songs[0].stems.map(\.stemType) == ["bass", "kick"])
}

@Test func peaksFollowTheFile() async throws {
    let url = try makeStem(seconds: 2.001, rate: 44_100)
    defer { try? FileManager.default.removeItem(at: url) }
    let peaks = try await Peaks.read(url)
    #expect(peaks.values.count == 345 && abs(peaks.length - 2.001) < 0.0001)
    #expect(peaks.values[10] == stemValue(256 * 11 - 1))
    #expect(peaks.loudest(from: 0, to: 256.0 / 44_100) == stemValue(255))
    #expect(peaks.loudest(from: 3, to: 4) == 0)
}
