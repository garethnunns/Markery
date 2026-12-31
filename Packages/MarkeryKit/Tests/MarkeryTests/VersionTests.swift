import AVFoundation
import Foundation
import Testing

@testable import Markery
@testable import MarkeryEngine
@testable import MarkeryModel

/// A file of a note, so that no two are the same.
private func write(_ url: URL, pitch: Double, seconds: Double = 1) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 48_000))!
    buffer.frameLength = buffer.frameCapacity
    for place in 0..<Int(buffer.frameLength) {
        buffer.floatChannelData![0][place] = Float(0.2 * sin(Double(place) * pitch * 2 * .pi / 48_000))
    }
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
}

@MainActor private func bring(_ urls: [URL], to document: Document, asVersion: Bool = false) async throws {
    document.offer(urls, to: document.track, asVersion: asVersion)
    try await wait { document.isScanning }
}

@MainActor private func add(_ document: Document) async throws {
    document.performImport()
    try await wait { document.isImporting || document.transport.isLoading }
    #expect(document.error == nil)
}

@MainActor @Test func aTrackHasVersions() async throws {
    let layout = Layouts.shared.last
    defer { Layouts.shared.last = layout }
    try await withDocument { document, tracks in
        try await bring([tracks.appending(path: "One")], to: document)
        try await add(document)
        let first = try #require(document.versions.first)
        let kick = try #require(document.stems.first { $0.name == "Kick" })
        #expect(document.stems.count == 2)

        // a new kick and something it's never had
        let new = tracks.deletingLastPathComponent().appending(path: "New")
        try write(new.appending(path: "One - Kick v2.wav"), pitch: 60)
        try await bring([new.appending(path: "One - Kick v2.wav")], to: document)
        #expect(document.plan?.tracks[0].version?.name == "2", "it has a kick, so this is a new one")
        try write(new.appending(path: "One - Hihat.wav"), pitch: 900)
        document.cancelImport()
        try await bring([new], to: document)
        #expect(document.plan?.tracks[0].version == nil, "a hihat is only another stem")
        document.cancelImport()
        try await bring([new], to: document, asVersion: true)
        #expect(document.plan?.tracks[0].stems.map(\.replaces) == [nil, kick.id])
        try await add(document)
        #expect(document.undoLabel == "Add version 2" && document.versions.count == 2)
        #expect(Set(document.stems.map(\.name)) == ["Kick", "Bass", "Hihat"])
        #expect(document.stems.first { $0.id == kick.id }?.media?.id != kick.media?.id)

        // back to the first, without changing anything
        let count = document.history.count
        document.switchVersion()
        let track = try #require(document.track)
        #expect(document.version(of: track) == first.id && document.history.count == count)
        #expect(
            document.stems.map(\.name).sorted() == ["Bass", "Kick"], "the hihat isn't missing, it's not in this one")
        #expect(document.stems.first { $0.id == kick.id }?.media?.id == kick.media?.id)
        document.switchVersion()
        #expect(document.stems.count == 3)

        document.compare(document.versions[1], with: first)
        #expect(document.comparing?.stems == ["Kick has changed", "Hihat is new"])
        try await wait { document.comparing?.isWorking == true }
        #expect(document.comparing?.found != nil)

        // for everyone, and then without the other
        #expect(document.project.removing(version: document.versions[1]) == nil, "it's in use")
        document.use(first)
        #expect(document.track?[.version] == first.id && document.stems.count == 2)
        document.remove(version: document.versions[1])
        #expect(document.versions.count == 1 && document.stems.count == 2)
        #expect(document.project.all(.stem).count == 2)
        document.undo()
        #expect(document.versions.count == 2 && document.project.all(.stem).count == 3)
    }
}

/// Muted, so nothing's heard.
@MainActor @Test(.enabled(if: AudioDevice.system() != nil)) func switchingKeepsPlaying() async throws {
    let layout = Layouts.shared.last
    defer { Layouts.shared.last = layout }
    try await withDocument { document, tracks in
        let folder = tracks.deletingLastPathComponent()
        try write(folder.appending(path: "A/Song.wav"), pitch: 100, seconds: 30)
        try write(folder.appending(path: "B/Song.wav"), pitch: 200, seconds: 30)
        try await bring([folder.appending(path: "A/Song.wav")], to: document)
        try await add(document)
        document.toggle(.muted, of: document.stems, as: "Song", "Mute", "Unmute")
        try await bring([folder.appending(path: "B/Song.wav")], to: document)
        #expect(document.plan?.tracks[0].version != nil)
        try await add(document)
        let transport = document.transport
        transport.seek(to: 5)
        transport.play()
        try await wait { transport.position < 5.1 }
        document.switchVersion()
        #expect(transport.isPlaying && transport.isLoading, "the one before carries on until it's ready")
        try await wait { transport.isLoading }
        let place = transport.position
        #expect(transport.isPlaying && transport.problem == nil)
        // it's from when it's heard, so can be a little back from where it was
        #expect(place > 5.05 && place < 20)
        let end = ContinuousClock.now + .seconds(10)
        try await wait { transport.position <= place + 0.1 && .now < end }
        #expect(transport.position > place + 0.1)
        transport.pause()
    }
}

@MainActor @Test func markersMoveToMatch() async throws {
    try await withTrack { document in
        document.addLane()
        document.addMarker(at: 0.1)
        document.addMarker(at: 0.3)
        document.addSection(at: 0.3)
        document.moveMarkup(
            by: .init(pieces: [
                .init(range: 0..<0.2, shift: 0), .init(range: 0.2..<0.25, shift: nil),
                .init(range: 0.25..<0.6, shift: 0.05),
            ]))
        #expect(document.markers.map { ($0.time.seconds * 100).rounded() } == [10, 35])
        #expect(document.sections.last.map { ($0.time.seconds * 100).rounded() } == 35)
        document.undo()
        #expect(document.markers.map { ($0.time.seconds * 100).rounded() } == [10, 30])
    }
}
