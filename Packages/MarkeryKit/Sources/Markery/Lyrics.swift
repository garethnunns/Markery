import Foundation
import MarkeryEngine
import MarkeryModel
import Observation

/// A line of the song's lyrics.
struct Lyric: Identifiable {
    let item: Item
    let time: Ticks
    var id: String { item.id }
    var text: String { item[.text] ?? "" }
    var end: Ticks { time + (item[.length] ?? Ticks(0)) }
    /// Each word with when it starts, or none if that isn't known.
    var words: [(text: Substring, time: Double)] {
        let parts = text.split(separator: " ")
        guard let starts = item[.words], starts.count == parts.count else { return [] }
        return zip(parts, starts).map { ($0, (time + $1).seconds) }
    }

    init?(_ item: Item) {
        guard let time = item[.time], item[.text]?.isEmpty == false else { return nil }
        (self.item, self.time) = (item, time)
    }
}

/// A song whose words are being written down. It carries on if another song is
/// chosen.
@MainActor @Observable final class Transcribing {
    let song: String
    let name: String
    /// Asked for with an import.
    let isAutomatic: Bool
    /// Nil while something it needs is being fetched.
    fileprivate(set) var progress: Double? = 0
    fileprivate(set) var problem: String?
    @ObservationIgnored fileprivate var work: Task<Void, Never>?

    fileprivate init(_ song: Item, isAutomatic: Bool) {
        (self.song, name, self.isAutomatic) = (song.id, song[.name] ?? "this track", isAutomatic)
    }
}

extension Document {
    /// What to listen to: the vocals if there are any, or else all of it.
    func voices(in song: Item) -> [Stem] {
        let stems = stems(of: song).filter { !$0.isTimecode && $0.url != nil }
        let voices = stems.filter { ["vocals", "backing-vocals"].contains($0.type?.id) }
        if !voices.isEmpty { return voices }
        // The song itself rather than what was split from it.
        let whole = stems.filter(\.isWhole)
        return whole.isEmpty ? stems : whole
    }

    /// All that could be listened to.
    func audible(in song: Item) -> [Stem] { stems(of: song).filter { !$0.isTimecode && !$0.isVideo && $0.url != nil } }

    var canTranscribe: Bool { transcriber != nil && canAskForLyrics }

    /// Whisper can be fetched from the sheet that asks.
    var canAskForLyrics: Bool {
        !(transcriber == nil && LyricFinders.shared.choices.isEmpty) && canEdit && !isImporting && transcribing == nil
            && song.map { !voices(in: $0).isEmpty } == true
    }

    /// What's sung is in this, on this Mac.
    static var lyricLanguage: Locale {
        get { UserDefaults.standard.string(forKey: "lyricLanguage").map(Locale.init(identifier:)) ?? .current }
        set { UserDefaults.standard.set(newValue.identifier, forKey: "lyricLanguage") }
    }

    /// With the words somebody has already, it only works out when they're
    /// sung. Takes the place of any lyrics the song has.
    func transcribe(_ text: String? = nil, from stems: [Stem]? = nil) {
        if let song, canTranscribe { transcribe(song, text, from: stems, isAutomatic: false) }
    }

    /// Starts on the next that's waiting. One that's being split waits for its
    /// vocals.
    func transcribeNext() {
        guard transcribing == nil, !isImporting, transcriber != nil else { return }
        let splitting = Set(splitQueue.compactMap { project[$0]?[.song] } + [self.splitting?.song].compactMap(\.self))
        guard let place = lyricQueue.firstIndex(where: { !splitting.contains($0) }) else { return }
        let song = project[lyricQueue.remove(at: place)]
        if let song, !song.isRemoved, !voices(in: song).isEmpty {
            transcribe(song, nil, isAutomatic: true)
        } else {
            transcribeNext()
        }
    }

    func transcribe(_ song: Item, _ text: String?, from stems: [Stem]? = nil, isAutomatic: Bool) {
        guard let transcriber else { return }
        let transcribing = Transcribing(song, isAutomatic: isAutomatic)
        self.transcribing = transcribing
        let files = (stems ?? voices(in: song)).compactMap(\.part).map { (part: $0, gain: 1.0) }
        let language = Self.lyricLanguage
        let progress = { @MainActor @Sendable (done: Double?) in transcribing.progress = done }
        transcribing.work = Task {
            let work = Task.detached(priority: .userInitiated) { () -> Result<[LyricLine]?, Error> in
                do {
                    let sound = try await Mixdown.read(files, rate: Transcriber.rate)
                    let heard = try await transcriber.work(sound, language) { done in Task { await progress(done) } }
                    try Task.checkCancellation()
                    let words = Lyrics.settle(Lyrics.tidy(heard), in: sound, rate: Transcriber.rate)
                    return .success(text.map { Lyrics.time($0, by: words) } ?? Lyrics.lines(words))
                } catch { return .failure(error) }
            }
            let result = await work.cancellable()
            // an import has the project to itself until it's done
            while isImporting, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            guard self.transcribing === transcribing, !Task.isCancelled else { return }
            switch result {
            case .success(let lines?) where !lines.isEmpty:
                setLyrics(lines, of: song.id)
                cancelTranscribing()
            case .success where isAutomatic: cancelTranscribing()  // plenty of songs have none
            case .success(nil): transcribing.problem = "Those words aren't what's sung in \(transcribing.name)."
            case .success: transcribing.problem = "No words were heard in \(transcribing.name)."
            case .failure(Transcriber.Problem.language):
                let name = Locale.current.localizedString(forIdentifier: language.identifier) ?? language.identifier
                transcribing.problem = "The lyrics in \(name) can't be transcribed."
            case .failure(Transcriber.Problem.notFetched):
                transcribing.problem = "This language has to be downloaded once, while this Mac is online."
            case .failure: transcribing.problem = "The lyrics of \(transcribing.name) couldn't be transcribed."
            }
        }
    }

    func cancelTranscribing() {
        transcribing?.work?.cancel()
        transcribing = nil
        transcribeNext()
    }

    // MARK: The lines

    func setLyrics(_ lines: [LyricLine], of song: String) {
        returnToNow()
        let old = project.all(.lyric, of: .song, song)
        edit(
            old.isEmpty ? "Add lyrics" : "Replace lyrics",
            old.map { .remove($0.id) }
                + lines.map { line in
                    Change(new: .lyric).setting(.song, song).setting(.text, line.text)
                        .setting(.time, Ticks(seconds: line.start))
                        .setting(.length, Ticks(seconds: line.end - line.start))
                        .setting(.words, line.words.map { Ticks(seconds: $0) })
                })
    }

    func lyric(at seconds: Double) -> Lyric? { lyrics.last { $0.time.seconds <= seconds + 0.0005 } }

    func goTo(_ lyric: Lyric) {
        chosenLyric = lyric.id
        transport.seek(to: lyric.time.seconds)
    }

    /// With as many words as it had, each is still sung when it was.
    func change(_ lyric: Lyric, text: String) {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard text != lyric.text else { return }
        guard !text.isEmpty else { return remove(lyric) }
        var change = Change(lyric.id).setting(.text, text)
        if let words = lyric.item[.words], words.count != text.split(separator: " ").count {
            change = change.setting(.words, [Ticks]?.none)
        }
        edit("Edit lyrics", [change])
    }

    func move(_ lyric: Lyric, to time: Ticks) {
        edit("Move lyrics", [Change(lyric.id).setting(.time, max(Ticks(0), time))])
    }

    func remove(_ lyric: Lyric) { edit("Delete line of lyrics", [.remove(lyric.id)]) }

    func removeLyrics() { edit("Delete lyrics", lyrics.map { .remove($0.id) }) }
}
