import AppKit
import Foundation
import Speech
import Testing

@testable import Markery
@testable import MarkeryModel

/// Hears the same thing in all tracks, the first word of it until `finish` has something in it.
private func pretend(_ words: [HeardWord], finish: AsyncStream<Void>? = nil) -> Transcriber {
    Transcriber(
        languages: { [Locale(identifier: "en_GB")] },
        work: { _, _, progress, soFar in
            progress(0.5)
            soFar(Array(words.prefix(1)))
            if let finish { for await _ in finish { break } }
            return words
        })
}
private let heard = [HeardWord("Hold", 0.02, 0.1), HeardWord("the", 0.1, 0.2), HeardWord("light", 0.2, 0.3)]

@MainActor @Test func lyricsAreFoundAndChanged() async throws {
    try await withTrack { document in
        document.transcriber = nil
        #expect(!document.canTranscribe)
        let (finish, finishing) = AsyncStream.makeStream(of: Void.self)
        document.transcriber = pretend(heard, finish: finish)
        #expect(document.canTranscribe && document.lyrics.isEmpty)
        document.askForLyrics(from: document.stems[0])
        #expect(document.asksForLyrics && document.stemToTranscribe == document.stems[0].id)
        document.asksForLyrics = false
        #expect(document.stemToTranscribe == nil, "the menu's asks about all of them")
        document.transcribe()
        #expect(!document.canTranscribe, "one at a time")
        // what's been heard so far is there to look at, and isn't in the project
        try await wait { document.lyrics.isEmpty && document.transcribing != nil }
        #expect(document.lyrics.map(\.text) == ["Hold"] && document.isHearingLyrics && !document.canEditLyrics)
        document.removeLyrics()
        document.addLyric()
        #expect(document.undoLabel != "Add line of lyrics" && document.sheet?.lyrics.isEmpty == true)
        finishing.finish()
        try await wait { document.transcribing != nil }
        #expect(document.lyrics.map(\.text) == ["Hold the light"] && document.undoLabel == "Add lyrics")
        let line = document.lyrics[0]
        #expect(line.words.map { String($0.text) } == ["Hold", "the", "light"])
        #expect(line.words.map { ($0.time * 100).rounded() } == [2, 10, 20])
        #expect(document.lyric(at: 0.25)?.id == line.id && document.lyric(at: 0) == nil)

        // with as many words they keep their times, and otherwise the ones that are still there do
        document.change(line, text: " Hold  this light ")
        #expect(document.lyrics[0].text == "Hold this light" && document.lyrics[0].words.count == 3)
        document.change(document.lyrics[0], text: "Hold it")
        #expect(document.lyrics[0].words.map { ($0.time * 100).rounded() } == [2, 16])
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

@Test func newWordsGoBetweenTheOnesThere() {
    let place = Lyric.Place(start: 10, end: 14, words: [])
    let was: [(text: Substring, time: Double)] = [("Hold", 10), ("the", 11), ("light", 13)]
    #expect(Lyric.spread("one two three four", over: place, was: []) == [10, 11, 12, 13])
    #expect(Lyric.spread("hold the bright light", over: place, was: was) == [10, 11, 12, 13])
    #expect(Lyric.spread("the light", over: place, was: was) == [11, 13])
    #expect(
        Lyric.spread("oh yes hold the light", over: place, was: [("hold", 12), ("the", 13), ("light", 13.5)]) == [
            10, 11, 12, 13, 13.5,
        ])
}

@MainActor @Test func linesAndWordsAreDragged() async throws {
    try await withTrack { document in
        document.transport.seek(to: 0.1)
        document.addLyric()
        let id = try #require(document.lyrics.first?.id)
        #expect(document.lyricToEdit == id && document.lyrics[0].text == "New line")
        document.setLyrics([], of: document.track!.id)
        document.setLyrics(
            [
                LyricLine([HeardWord("Hold", 0.1, 0.15), HeardWord("on", 0.2, 0.3)]),
                LyricLine([HeardWord("now", 0.4, 0.45)]),
            ],
            of: document.track!.id)
        let strip = LyricsView(document)
        strip.frame = NSRect(x: 0, y: 0, width: 1_000, height: LyricsView.height)
        document.view.resize(1_000)
        let window = NSWindow(contentRect: strip.frame, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = strip
        defer { window.contentView = nil }
        /// With Command, so nothing snaps.
        @MainActor func drag(_ from: Double, _ to: Double, _ flags: NSEvent.ModifierFlags = []) {
            for (type, at) in [(NSEvent.EventType.leftMouseDown, from), (.leftMouseDragged, to), (.leftMouseUp, to)] {
                let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: at, y: 10), modifierFlags: flags.union(.command), timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                switch type {
                case .leftMouseDown: strip.mouseDown(with: event)
                case .leftMouseDragged: strip.mouseDragged(with: event)
                default: strip.mouseUp(with: event)
                }
            }
        }
        @MainActor func now() -> [Double] {
            let place = document.lyrics[0].place
            return ([place.start, place.end] + place.words).map { ($0 * 100).rounded() / 100 }
        }
        let x = document.view.x
        drag(x(0.3) - 2, x(0.35) - 2)
        #expect(now() == [0.1, 0.35, 0.1, 0.2] && document.undoLabel == "Change length of lyrics")
        drag(x(0.35) - 2, x(0.45))
        #expect(now() == [0.1, 0.4, 0.1, 0.2], "up to the next line")
        drag(x(0.1) + 2, x(0.05) + 2)
        #expect(now() == [0.05, 0.4, 0.05, 0.2], "its first word goes with it")
        drag(x(0.2) + 4, x(0.3) + 4, .option)
        #expect(now() == [0.05, 0.4, 0.05, 0.3] && document.undoLabel == "Move a word")
        drag(x(0.15), x(0.16))
        #expect(now() == [0.06, 0.41, 0.06, 0.31] && document.undoLabel == "Move lyrics")
        document.undo()
        document.undo()
        #expect(now() == [0.05, 0.4, 0.05, 0.2])
    }
}

@MainActor @Test func tracksAreTranscribedOnceTheyAreImported() async throws {
    try await withDocument { document, tracks in
        document.transcriber = pretend(heard)
        document.offer([tracks])
        try await wait { document.isScanning }
        document.plan?.tracks[0].transcribes = true
        document.plan?.tracks[2].transcribes = true
        document.performImport()
        try await wait { document.isImporting }
        try await wait { document.transcribing != nil }
        let found = document.project.all(.track).sorted(by: .name).map {
            document.project.all(.lyric, of: .track, $0.id).count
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
    let words = try await apple.work(sound, Locale(identifier: "en_GB")) { _ in
    } _: { _ in
    }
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
