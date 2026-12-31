import CryptoKit
import Foundation
import MarkeryModel
import Testing

@testable import Markery

/// As Whisper writes it, a word to a segment.
private func segment(_ text: String, _ from: Int, _ times: [Int]) -> String {
    let tokens = times.map { "{\"text\": \"\u{1}\", \"t_dtw\": \($0)}" }.joined(separator: ",")
    return "{\"offsets\": {\"from\": \(from), \"to\": 9}, \"text\": \"\(text)\", \"tokens\": [\(tokens)]}"
}

@Test func whispersWordsAreRead() throws {
    let segments = [
        segment("", 0, []), segment(" Où", 10, [117, 120]), segment(" est", 500, [167]), segment(" [Music", 900, [200]),
        segment(" playing]", 900, [210]), segment(" ♪", 900, [220]), segment(" là?", 5000, [-1]),
    ]
    // Half a letter, as some of its tokens are.
    let bytes = "{\"transcription\": [\(segments.joined(separator: ","))]}".utf8.map { $0 == 1 ? 0xC3 : $0 }
    let words = try Transcriber.words(in: Data(bytes))
    #expect(words.map(\.text) == ["Où", "est", "là?"])
    #expect(words.map { ($0.start * 100).rounded() } == [100, 150, 500])
    #expect(words[0].end == words[1].start && words[1].end == 3)
    #expect(throws: (any Error).self) { try Transcriber.words(in: Data("{}".utf8)) }
}

@Test func languagesAreMatched() {
    for code in Transcriber.codes { #expect(Transcriber.code(for: Locale(identifier: code)) == code) }
    #expect(Transcriber.code(for: Locale(identifier: "en_GB")) == "en")
    #expect(Transcriber.code(for: Locale(identifier: "nb_NO")) == "no")
    #expect(Transcriber.code(for: Locale(identifier: "tlh")) == nil)
    let all = ["en_US", "en_GB", "fr_FR"].map(Locale.init(identifier:))
    #expect(LyricLanguageRows.closest(to: "en-GB", in: all) == "en_GB")
    #expect(LyricLanguageRows.closest(to: "fr", in: all) == "fr_FR")
    #expect(LyricLanguageRows.closest(to: "de", in: all) == nil)
}

@MainActor @Test func whispersModelIsFetchedAndChecked() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let name = "markery-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let source = folder.appending(path: "model.bin")
    try Data("a model".utf8).write(to: source)
    let hash = SHA256.hash(data: Data("a model".utf8)).map { String(format: "%02x", $0) }.joined()
    var model = LyricFinders.Model(source: source, sha256: "0", folder: folder.appending(path: "Kept"))
    let tool = URL(filePath: "/usr/bin/true")

    let wrong = LyricFinders(defaults, model: model, tool: tool)
    wrong.finder = .whisper
    #expect(wrong.transcriber == nil)
    wrong.fetch()
    try await wait { wrong.fetched != nil }
    #expect(!wrong.hasModel && wrong.problem?.contains("isn't right") == true)
    #expect(!FileManager.default.fileExists(atPath: model.file.path))

    model.sha256 = hash
    let finders = LyricFinders(defaults, model: model, tool: tool)
    #expect(finders.finder == .whisper, "it's remembered")
    finders.fetch()
    try await wait { finders.fetched != nil }
    #expect(finders.hasModel && finders.problem == nil && finders.transcriber != nil)
    #expect(LyricFinders(defaults, model: model, tool: tool).hasModel)
    finders.removeModel()
    #expect(!finders.hasModel && finders.transcriber == nil)
    #expect(LyricFinders(defaults, model: model, tool: nil).finder != .whisper, "not without the tool")
}

@Test func whispersToolIsRun() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    /// One that writes this once it has said how far it has got.
    func tool(_ last: String) throws -> URL {
        let tool = folder.appending(path: "tool-\(UUID().uuidString)")
        let script = """
            #!/bin/sh
            while [ $# -gt 0 ]; do
                case $1 in
                    -l) language=$2 ;;
                    -f) in=$2 ;;
                    -of)
                        out=$2
                        [ "$(head -c 4 "$in")" = RIFF ] && [ "$language" = en ] || exit 3
                        \(last)
                        echo "output_json: saving output to" >&2
                        ;;
                esac
                shift
            done
            """
        try Data(script.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        return tool
    }
    // two phrases, too far apart to be one piece
    let phrase = [Float](repeating: 0.1, count: 32_000)
    let sound = phrase + [Float](repeating: 0, count: 80_000) + phrase
    let english = Locale(identifier: "en_GB")
    let model = URL(filePath: "/dev/null")

    let working = try tool(
        "echo '{\"transcription\": [\(segment(" Hello", 0, [117]))]}' | tr -d '\\001' > \"$out.json\"")
    let (soFar, early) = AsyncStream.makeStream(of: Int.self)
    let (progress, tell) = AsyncStream.makeStream(of: Double?.self)
    let words = try await Transcriber.whisper(working, model: model).work(sound, english) {
        tell.yield($0)
    } _: {
        early.yield($0.count)
    }
    tell.finish()
    early.finish()
    var first: Int?
    for await count in soFar where first == nil { first = count }
    #expect(first == 1, "what's in one piece, before the next")
    #expect(words.map(\.text) == ["Hello", "Hello"])
    #expect(words.map { ($0.start * 10).rounded() } == [10, 78], "where its piece is in the song")
    #expect(words.map { ($0.end * 10).rounded() } == [22, 90], "no later than its piece")
    var said: [Double?] = []
    for await one in progress { said.append(one) }
    #expect(said.last == 1)

    let broken = try Transcriber.whisper(tool("exit 1"), model: model)
    await #expect(throws: (any Error).self) {
        try await broken.work(sound, english) { _ in
        } _: { _ in
        }
    }
    await #expect(throws: Transcriber.Problem.language) {
        try await broken.work(sound, Locale(identifier: "tlh")) { _ in
        } _: { _ in
        }
    }
    // stopped when it's cancelled
    let slow = try Transcriber.whisper(tool("exec sleep 30"), model: model)
    let began = ContinuousClock.now
    let work = Task {
        try await slow.work(sound, english) { _ in
        } _: { _ in
        }
    }
    try await Task.sleep(for: .milliseconds(300))
    work.cancel()
    await #expect(throws: (any Error).self) { try await work.value }
    #expect(ContinuousClock.now - began < .seconds(10))
}
