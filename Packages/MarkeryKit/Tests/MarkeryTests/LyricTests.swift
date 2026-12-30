import AppKit
import Foundation
import MarkeryModel
import Speech
import Testing

@testable import Markery

/// Hears the same thing in all songs.
private func pretend(_ words: [HeardWord]) -> Transcriber {
    Transcriber(
        languages: { [Locale(identifier: "en_GB")] },
        work: { _, _, progress in
            progress(0.5)
            return words
        })
}
private let heard = [HeardWord("Hold", 0.02, 0.1), HeardWord("the", 0.1, 0.2), HeardWord("light", 0.2, 0.3)]

@MainActor @Test func lyricsAreFoundAndChanged() async throws {
    try await withSong { document in
        document.transcriber = nil
        #expect(!document.canTranscribe)
        document.transcriber = pretend(heard)
        #expect(document.canTranscribe && document.lyrics.isEmpty)
        document.transcribe()
        #expect(!document.canTranscribe, "one at a time")
        try await wait { document.transcribing != nil }
        #expect(document.lyrics.map(\.text) == ["Hold the light"] && document.undoLabel == "Add lyrics")
        let line = document.lyrics[0]
        #expect(line.words.map { String($0.text) } == ["Hold", "the", "light"])
        #expect(line.words.map { ($0.time * 100).rounded() } == [2, 10, 20])
        #expect(document.lyric(at: 0.25)?.id == line.id && document.lyric(at: 0) == nil)

        // with as many words they keep their times, and otherwise they've none
        document.change(line, text: " Hold  this light ")
        #expect(document.lyrics[0].text == "Hold this light" && document.lyrics[0].words.count == 3)
        document.change(document.lyrics[0], text: "Hold it")
        #expect(document.lyrics[0].words.isEmpty)
        document.move(document.lyrics[0], to: Ticks(seconds: 0.1))
        #expect(document.lyrics[0].time == Ticks(seconds: 0.1))
        document.change(document.lyrics[0], text: "")
        #expect(document.lyrics.isEmpty)
        document.undo()
        #expect(document.lyrics.count == 1)

        // somebody's own, in place of the ones there
        document.transcribe("Hold\nThe light!")
        try await wait { document.transcribing != nil }
        #expect(document.lyrics.map(\.text) == ["Hold", "The light!"] && document.undoLabel == "Replace lyrics")
        document.transcribe("Nothing of the sort")
        try await wait { document.transcribing.map { $0.problem == nil } ?? false }
        #expect(document.transcribing?.problem?.hasPrefix("Those words aren't") == true && document.lyrics.count == 2)
        document.cancelTranscribing()
        #expect(document.transcribing == nil)

        document.transcriber = pretend([])
        document.transcribe()
        try await wait { document.transcribing.map { $0.problem == nil } ?? false }
        #expect(document.transcribing?.problem?.hasPrefix("No words") == true && document.lyrics.count == 2)
        document.cancelTranscribing()
    }
}

@MainActor @Test func songsAreTranscribedOnceTheyAreImported() async throws {
    try await withDocument { document, songs in
        document.transcriber = pretend(heard)
        document.offer([songs])
        try await wait { document.isScanning }
        document.plan?.songs[0].transcribes = true
        document.plan?.songs[2].transcribes = true
        document.performImport()
        try await wait { document.isImporting }
        try await wait { document.transcribing != nil }
        let found = document.project.all(.song).sorted(by: .name).map {
            document.project.all(.lyric, of: .song, $0.id).count
        }
        #expect(found.reduce(0, +) == 2 && document.lyricQueue.isEmpty)
    }
}

/// macOS's own, if this Mac has its English already: it isn't fetched here.
@Test func applesTranscriberWritesDownWhatIsSaid() async throws {
    guard let apple = Transcriber.apple else { return }
    let file = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: file) }
    guard await hasEnglish() else { return }
    let say = Process()
    say.executableURL = URL(filePath: "/usr/bin/say")
    say.arguments = [
        "-o", file.path, "--data-format=LEI16@16000", "The river runs down to the sea. [[slnc 1500]] Hold the light.",
    ]
    try say.run()
    say.waitUntilExit()
    let data = try Data(contentsOf: file).dropFirst(4096)
    let sound = data.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32_768 } }
    let words = try await apple.work(sound, Locale(identifier: "en_GB")) { _ in }
    let text = words.map { $0.text.lowercased() }.joined(separator: " ")
    #expect(text.contains("river runs down") && text.contains("light"), "\(text)")
    let lines = Lyrics.lines(Lyrics.settle(words, in: sound, rate: Transcriber.rate))
    #expect(lines.count == 2)
    #expect(zip(words, words.dropFirst()).allSatisfy { $0.start <= $1.start })
}

private func hasEnglish() async -> Bool {
    guard #available(macOS 26, *) else { return false }
    return await SpeechTranscriber.installedLocales.contains { $0.language.languageCode == .english }
}
