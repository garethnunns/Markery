import AVFoundation
import MarkeryModel
import Speech

/// Writes down what's sung, with when. It's given one channel of sound at
/// `Transcriber.rate`, and says how far it has got, or nil while it's fetching
/// something it needs first.
struct Transcriber: Sendable {
    typealias Work =
        @Sendable (
            _ sound: [Float], _ language: Locale, _ progress: @escaping @Sendable (Double?) -> Void,
            _ soFar: @escaping @Sendable ([HeardWord]) -> Void
        ) async throws -> [HeardWord]

    enum Problem: Error {
        case language
        /// It isn't on this Mac yet, and couldn't be fetched.
        case notFetched
    }

    static let rate = 16_000
    var languages: @Sendable () async -> [Locale]
    /// Whether it could do one offline.
    var isReady: @Sendable (Locale) async -> Bool = { _ in true }
    var fetch: @Sendable (Locale) async throws -> Void = { _ in }
    var work: Work

    /// macOS's own, which came with version 26.
    static let apple: Transcriber? = {
        guard #available(macOS 26, *), SpeechTranscriber.isAvailable else { return nil }
        var apple = Transcriber(languages: { await SpeechTranscriber.supportedLocales }) {
            sound, language, progress, soFar in
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: language) else {
                throw Problem.language
            }
            let transcriber = SpeechTranscriber(
                locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
            if await AssetInventory.status(forModules: [transcriber]) != .installed {
                progress(nil)
                do {
                    try await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall()
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    throw Problem.notFetched
                }
            }
            progress(0)
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                throw Problem.language
            }
            let length = Double(sound.count) / Double(rate)
            async let words = {
                var words: [HeardWord] = []
                for try await result in transcriber.results {
                    for run in result.text.runs {
                        guard let time = run.audioTimeRange else { continue }
                        // a run is nearly always one word
                        let parts = result.text[run.range].characters.split(whereSeparator: \.isWhitespace)
                        let each = time.duration.seconds / Double(max(1, parts.count))
                        for (place, part) in parts.enumerated() {
                            let start = time.start.seconds + each * Double(place)
                            words.append(HeardWord(String(part), start, start + each))
                        }
                    }
                    progress(min(1, result.range.end.seconds / max(length, 0.001)))
                    soFar(words)
                }
                return words
            }()
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            do {
                let pieces = try pieces(of: sound, as: format)
                if let last = try await analyzer.analyzeSequence(pieces) {
                    try await analyzer.finalizeAndFinish(through: last)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
            return try await words
        }
        let module = { @Sendable (language: Locale) async -> SpeechTranscriber? in
            await SpeechTranscriber.supportedLocale(equivalentTo: language)
                .map { SpeechTranscriber(locale: $0, preset: .transcription) }
        }
        apple.isReady = { language in
            guard let module = await module(language) else { return true }
            return await AssetInventory.status(forModules: [module]) == .installed
        }
        apple.fetch = { language in
            guard let module = await module(language) else { throw Problem.language }
            try await AssetInventory.assetInstallationRequest(supporting: [module])?.downloadAndInstall()
        }
        return apple
    }()

    /// In pieces of a second, in the format it wants.
    @available(macOS 26, *)
    private static func pieces(of sound: [Float], as format: AVAudioFormat) throws -> AsyncStream<AnalyzerInput> {
        guard let from = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1),
            let converter = AVAudioConverter(from: from, to: format)
        else { throw Problem.language }
        // so that no sound is held back from one piece to the next
        converter.primeMethod = .none
        let inputs = try stride(from: 0, to: sound.count, by: rate).map { place in
            let count = min(rate, sound.count - place)
            let room = AVAudioFrameCount((Double(count) * format.sampleRate / Double(rate)).rounded(.up))
            guard let piece = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(count)),
                let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room), let to = piece.floatChannelData?[0]
            else { throw Problem.language }
            sound.withUnsafeBufferPointer { to.update(from: $0.baseAddress! + place, count: count) }
            piece.frameLength = AVAudioFrameCount(count)
            nonisolated(unsafe) var given: AVAudioPCMBuffer? = piece
            var problem: NSError?
            converter.convert(to: out, error: &problem) { _, status in
                defer { given = nil }
                status.pointee = given == nil ? .noDataNow : .haveData
                return given
            }
            if let problem { throw problem }
            return AnalyzerInput(buffer: out)
        }
        return AsyncStream { stream in
            for input in inputs { stream.yield(input) }
            stream.finish()
        }
    }
}
