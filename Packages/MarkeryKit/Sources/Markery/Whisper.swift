import AVFoundation
import CryptoKit
import MarkeryModel
import SwiftUI
import Synchronization

/// What finds lyrics on this Mac: macOS, or Whisper once its model has been
/// fetched. It's too big to come with the app.
@MainActor @Observable final class LyricFinders {
    enum Finder: String, CaseIterable {
        case macOS, whisper
        var name: String { self == .macOS ? "macOS" : "Whisper" }
    }
    /// A file to fetch, and how to know it's the right one.
    struct Model {
        var source: URL
        var sha256: String
        var folder: URL
        var file: URL { folder.appending(path: source.lastPathComponent) }
    }

    static let shared = LyricFinders(.standard)
    static let model = Model(
        source: URL(
            string:
                "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin"
        )!,
        sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2",
        folder: URL.applicationSupportDirectory.appending(path: "Markery/Whisper"))
    /// In the app, or where `MARKERY_WHISPER` says when it's run without one.
    nonisolated static let whisperTool: URL? = {
        let folder =
            ProcessInfo.processInfo.environment["MARKERY_WHISPER"].map { URL(filePath: $0) }
            ?? Bundle.main.bundleURL.appending(path: "Contents/Helpers")
        let tool = folder.appending(path: "whisper-cli")
        return FileManager.default.isExecutableFile(atPath: tool.path) ? tool : nil
    }()

    var finder: Finder { didSet { defaults.set(finder.rawValue, forKey: "lyricFinder") } }
    private(set) var hasModel: Bool
    /// How much of the model has arrived, while it's being fetched.
    private(set) var fetched: Double?
    private(set) var problem: String?
    let choices: [Finder]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let model: Model
    @ObservationIgnored private let tool: URL?
    @ObservationIgnored private var fetching: Task<Void, Never>?

    init(_ defaults: UserDefaults, model: Model = LyricFinders.model, tool: URL? = LyricFinders.whisperTool) {
        (self.defaults, self.model, self.tool) = (defaults, model, tool)
        choices = (Transcriber.apple == nil ? [] : [.macOS]) + (tool == nil ? [] : [.whisper])
        let last = defaults.string(forKey: "lyricFinder").flatMap(Finder.init)
        finder = last.flatMap { [choices] in choices.contains($0) ? $0 : nil } ?? choices.first ?? .macOS
        hasModel = FileManager.default.fileExists(atPath: model.file.path)
    }

    /// Nil if there's none, or it's Whisper and its model isn't here.
    var transcriber: Transcriber? {
        switch finder {
        case .macOS: Transcriber.apple
        case .whisper: hasModel ? tool.map { Transcriber.whisper($0, model: model.file) } : nil
        }
    }

    func fetch() {
        guard fetching == nil, !hasModel else { return }
        (fetched, problem) = (0, nil)
        fetching = Task {
            defer { (fetched, fetching) = (nil, nil) }
            do {
                let progress = Progress { done in Task { @MainActor in if self.fetched != nil { self.fetched = done } }
                }
                let (file, response) = try await URLSession.shared.download(from: model.source, delegate: progress)
                defer { try? FileManager.default.removeItem(at: file) }
                if let response = response as? HTTPURLResponse, response.statusCode != 200 {
                    throw URLError(.badServerResponse)
                }
                let model = model
                try await Task.detached { try Self.keep(file, as: model) }.value
                hasModel = true
            } catch {
                if Task.isCancelled { return }
                problem =
                    switch error {
                    case is Damaged: "What arrived isn't right, so it wasn't kept. Try again."
                    case let error as URLError where error.code == .notConnectedToInternet: "This Mac isn't online."
                    default: "It couldn't be downloaded: \(error.localizedDescription)"
                    }
            }
        }
    }

    func cancelFetching() { fetching?.cancel() }

    /// It can be fetched again.
    func removeModel() {
        try? FileManager.default.removeItem(at: model.file)
        hasModel = FileManager.default.fileExists(atPath: model.file.path)
    }

    private struct Damaged: Error {}

    private nonisolated static func keep(_ file: URL, as model: Model) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let piece = try handle.read(upToCount: 1 << 22), !piece.isEmpty { hash.update(data: piece) }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == model.sha256 else { throw Damaged() }
        try FileManager.default.createDirectory(at: model.folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: model.file)
        try FileManager.default.moveItem(at: file, to: model.file)
    }

    private final class Progress: NSObject, URLSessionTaskDelegate, Sendable {
        private let watching = Mutex<NSKeyValueObservation?>(nil)
        private let tell: @Sendable (Double) -> Void
        init(_ tell: @escaping @Sendable (Double) -> Void) { self.tell = tell }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            let watch = task.progress.observe(\.fractionCompleted) { [tell] progress, _ in
                tell(progress.fractionCompleted)
            }
            watching.withLock { $0 = watch }
        }
    }
}

extension Transcriber {
    /// Whisper's times are this much after the voice, on split vocals.
    private static let lag = 0.17
    private struct Failed: Error {}

    static func whisper(_ tool: URL, model: URL) -> Transcriber {
        Transcriber(
            languages: { codes.map(Locale.init(identifier:)) },
            work: { sound, language, progress, soFar in
                guard let known = code(for: language) else { throw Problem.language }
                let folder = FileManager.default.temporaryDirectory.appending(path: "Markery \(UUID().uuidString)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                // Given it all at once, it takes a phrase that's repeated for one
                // it has written already, and skips to where that ends.
                let pieces = Lyrics.pieces(of: sound, rate: rate)
                guard !pieces.isEmpty else { return [] }
                let files = pieces.indices.map { folder.appending(path: "\($0)") }
                for (piece, file) in zip(pieces, files) {
                    try write(Array(sound[piece]), to: file.appendingPathExtension("wav"))
                }
                let heard = Mutex((pieces: 0, words: [HeardWord]()))
                // a line for each word, timed by which sounds the model was looking at
                try await run(
                    tool,
                    [
                        "-m", model.path, "-l", known, "-ml", "1", "-sow", "-dtw", "large.v3.turbo", "-nfa", "-ojf",
                    ] + files.flatMap { ["-f", $0.appendingPathExtension("wav").path, "-of", $0.path] },
                ) { count in
                    progress(min(1, Double(count) / Double(pieces.count)))
                    // it says so before it writes one, so the last may not be there yet
                    let words = heard.withLock { heard in
                        while heard.pieces < min(count, pieces.count) - 1,
                            let more = try? words(of: pieces[heard.pieces], in: files[heard.pieces])
                        {
                            heard.words += more
                            heard.pieces += 1
                        }
                        return heard.words
                    }
                    if !words.isEmpty { soFar(words) }
                }
                return try zip(pieces, files).flatMap { try words(of: $0, in: $1) }
            })
    }

    /// Where they are in the song.
    private static func words(of piece: Range<Int>, in file: URL) throws -> [HeardWord] {
        let from = Double(piece.lowerBound) / Double(rate)
        let to = Double(piece.upperBound) / Double(rate)
        return try words(in: Data(contentsOf: file.appendingPathExtension("json"))).map {
            HeardWord($0.text, min(to, max(from, from + $0.start)), min(to, max(from, from + $0.end)))
        }
    }

    /// What Whisper calls a language. Two have changed names since.
    static func code(for language: Locale) -> String? {
        guard let code = language.language.languageCode?.identifier else { return nil }
        let known = ["nb": "no", "jv": "jw", "fil": "tl", "iw": "he"][code] ?? code
        return codes.contains(known) ? known : nil
    }

    /// From what it writes. A letter that isn't in English can be split across
    /// two of its tokens, so not all of it is text.
    static func words(in data: Data) throws -> [HeardWord] {
        struct Output: Decodable {
            struct Segment: Decodable {
                struct Token: Decodable {
                    var heard: Int
                    enum CodingKeys: String, CodingKey { case heard = "t_dtw" }
                }
                struct Offsets: Decodable { var from: Int }
                var text: String
                var offsets: Offsets
                var tokens: [Token]
            }
            var transcription: [Segment]
        }
        let output = try JSONDecoder().decode(Output.self, from: Data(String(decoding: data, as: UTF8.self).utf8))
        var words: [HeardWord] = []
        var isAside = false
        for segment in output.transcription {
            let text = segment.text.trimmingCharacters(in: .whitespaces)
            // [Music] isn't sung
            if text.hasPrefix("[") { isAside = true }
            defer { if text.hasSuffix("]") { isAside = false } }
            guard !text.isEmpty, !isAside, text.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            let heard = segment.tokens.first { $0.heard >= 0 }.map { Double($0.heard) / 100 - lag }
            let start = max(words.last?.start ?? 0, heard ?? Double(segment.offsets.from) / 1000)
            if let last = words.indices.last { words[last].end = min(words[last].end, max(start, words[last].start)) }
            words.append(HeardWord(text, start, start + 1.5))
        }
        return words
    }

    private static func write(_ sound: [Float], to file: URL) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, sound.count))),
            let to = buffer.floatChannelData?[0]
        else { throw Failed() }
        sound.withUnsafeBufferPointer { if let from = $0.baseAddress { to.update(from: from, count: sound.count) } }
        buffer.frameLength = AVAudioFrameCount(sound.count)
        try AVAudioFile(
            forWriting: file,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Double(rate), AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            ]
        ).write(from: buffer)
    }

    private static func run(
        _ tool: URL, _ arguments: [String], _ reached: @escaping @Sendable (_ pieces: Int) -> Void
    ) async throws {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let said = Pipe()
        process.standardError = said
        let heard = Mutex("")
        // once it has stopped, and all it said has been read
        let over = DispatchGroup()
        over.enter()
        over.enter()
        said.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return over.leave()
            }
            let done = heard.withLock { heard in
                heard += String(decoding: data, as: UTF8.self)
                let count = heard.matches(of: /saving output to/).count
                return count
            }
            if done > 0 { reached(done) }
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in over.leave() }
                do { try process.run() } catch {
                    process.terminationHandler = nil
                    said.fileHandleForReading.readabilityHandler = nil
                    over.leave()
                    over.leave()
                    return done.resume(throwing: error)
                }
                over.notify(queue: .global()) {
                    if process.terminationStatus == 0 { done.resume() } else { done.resume(throwing: Failed()) }
                }
                if Task.isCancelled { process.terminate() }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
    }

    static let codes = """
        en zh de es ru ko fr ja pt tr pl ca nl ar sv it id hi fi vi he uk el ms cs ro da hu ta no th ur hr bg lt la mi ml \
        cy sk te fa lv bn sr az sl kn et mk br eu is hy ne mn bs kk sq sw gl mr pa si km sn yo so af oc ka be tg sd gu am \
        yi lo uz fo ht ps tk nn mt sa lb my bo tl mg as tt haw ln ha ba jw su yue
        """.split(whereSeparator: \.isWhitespace).map(String.init)
}

/// Which one finds them, and Whisper's model to fetch.
struct LyricFinderRows: View {
    @Bindable var finders = LyricFinders.shared

    var body: some View {
        if finders.choices.count > 1 {
            Picker("Transcribed by", selection: $finders.finder) {
                ForEach(finders.choices, id: \.self) { Text($0.name).tag($0) }
            }
        }
        if finders.finder == .whisper, finders.choices.contains(.whisper) {
            HStack {
                if let fetched = finders.fetched {
                    ProgressView(value: fetched) { Text("Downloading Whisper") }
                    Button("Cancel") { finders.cancelFetching() }
                } else if finders.hasModel {
                    Text("Whisper is on this Mac, and works offline.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Delete") { finders.removeModel() }.help("Frees 574 MB. You can download it again.")
                } else {
                    Text("Whisper has to be downloaded once.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Download 574 MB") { finders.fetch() }
                }
            }
            .controlSize(.small)
            if let problem = finders.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
            }
        }
    }
}

/// What lyrics are in, and whether it's ready to use offline.
struct LyricLanguageRows: View {
    @Binding var language: String
    let transcriber: Transcriber?
    @State private var languages: [(id: String, name: String)] = []
    @State private var isReady = true
    @State private var isFetching = false
    @State private var hasFailed = false

    var body: some View {
        Picker("Language", selection: $language) {
            if !languages.contains(where: { $0.id == language }) { Text(Self.name(language)).tag(language) }
            ForEach(languages, id: \.id) { Text($0.name).tag($0.id) }
        }
        // again once Whisper's model has arrived
        .task(id: [LyricFinders.shared.finder.rawValue, transcriber == nil ? "" : "ready"]) {
            let all = await transcriber?.languages() ?? []
            languages = all.map { ($0.identifier, Self.name($0.identifier)) }
                .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
            language = Self.closest(to: language, in: all) ?? language
        }
        .task(id: language) {
            hasFailed = false
            isReady = await transcriber?.isReady(Locale(identifier: language)) ?? true
        }
        if !isReady {
            HStack {
                Text(hasFailed ? "It couldn't be downloaded. Is this Mac online?" : "It has to be downloaded once.")
                    .foregroundStyle(.secondary)
                Spacer()
                if isFetching { ProgressView().controlSize(.small) }
                Button("Download") {
                    isFetching = true
                    let chosen = Locale(identifier: language)
                    Task {
                        do { try await transcriber?.fetch(chosen) } catch { hasFailed = true }
                        isReady = await transcriber?.isReady(chosen) ?? true
                        isFetching = false
                    }
                }
                .disabled(isFetching)
            }
            .controlSize(.small)
        }
    }

    /// The same one, or one of the same language: each has its own list.
    nonisolated static func closest(to id: String, in all: [Locale]) -> String? {
        let wanted = Locale(identifier: id)
        let same = all.filter { $0.language.languageCode == wanted.language.languageCode }
        return (same.first { $0.region == wanted.region } ?? same.first)?.identifier
    }

    private static func name(_ id: String) -> String { Locale.current.localizedString(forIdentifier: id) ?? id }
}
