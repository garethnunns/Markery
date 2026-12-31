import Foundation
import MarkeryEngine
import MarkeryModel
import Observation

/// A line of the track's lyrics.
struct Lyric: Identifiable {
    let id: String
    let text: String
    let time: Ticks
    let end: Ticks
    /// After `time`, if they're known.
    private let starts: [Ticks]?
    /// Each word with when it starts, or none if that isn't known.
    var words: [(text: Substring, time: Double)] {
        let parts = text.split(separator: " ")
        guard let starts, starts.count == parts.count else { return [] }
        return zip(parts, starts).map { ($0, (time + $1).seconds) }
    }

    init?(_ item: Item) {
        guard let time = item[.time], let text = item[.text], !text.isEmpty else { return nil }
        (id, self.text, self.time, starts) = (item.id, text, time, item[.words])
        end = time + (item[.length] ?? Ticks(0))
    }

    /// One that's been heard, but isn't in the project yet.
    init(_ line: LyricLine, place: Int) {
        (id, text, time) = ("heard \(place)", line.text, Ticks(seconds: line.start))
        (end, starts) = (Ticks(seconds: line.end), line.words.map { Ticks(seconds: $0) })
    }
}

extension Lyric {
    /// What of a line can be dragged.
    enum Part: Equatable {
        case line, start, end
        case word(Int)
    }

    /// When a line is sung, and each word of it if that's known, in seconds.
    struct Place: Equatable {
        var start: Double
        var end: Double
        var words: [Double]
    }

    var place: Place { Place(start: time.seconds, end: end.seconds, words: words.map(\.time)) }

    /// Where it is with a part of it moved. The rest is still sung when it was,
    /// in the same order, and between the lines on either side.
    func place(moving part: Part, to seconds: Double, between room: ClosedRange<Double>) -> Place {
        var place = place
        let least = 0.02
        func held(_ low: Double, _ high: Double) -> Double { max(low, min(seconds, high)) }
        switch part {
        case .line:
            let by = max(0, seconds) - place.start
            place = Place(start: place.start + by, end: place.end + by, words: place.words.map { $0 + by })
        case .start:
            let last = place.words.count > 1 ? place.words[1] : place.end
            let isWithWord = place.words.first.map { abs($0 - place.start) < least } ?? false
            place.start = held(min(room.lowerBound, place.start), last - least)
            if let first = place.words.first { place.words[0] = isWithWord ? place.start : max(first, place.start) }
        case .end:
            place.end = held((place.words.last ?? place.start) + least, max(room.upperBound, place.end))
        case .word(let index):
            guard place.words.indices.contains(index) else { break }
            let before = index == 0 ? place.start : place.words[index - 1] + least
            let after = (index + 1 < place.words.count ? place.words[index + 1] : place.end) - least
            place.words[index] = held(before, after)
        }
        return place
    }

    /// When each word of a line is sung once it's been changed: the ones that
    /// are still there as they were, and new ones spread between them.
    static func spread(_ text: String, over place: Place, was: [(text: Substring, time: Double)]) -> [Double] {
        let words = text.split(separator: " ")
        if words.count == was.count { return was.map(\.time) }
        var times = [Double?](repeating: nil, count: words.count)
        let change = words.map { $0.lowercased() }.difference(from: was.map { $0.text.lowercased() })
        let removed = Set(change.removals.map { if case .remove(let at, _, _) = $0 { at } else { -1 } })
        let added = Set(change.insertions.map { if case .insert(let at, _, _) = $0 { at } else { -1 } })
        let kept = was.indices.filter { !removed.contains($0) }
        for (now, before) in zip(words.indices.filter { !added.contains($0) }, kept) { times[now] = was[before].time }
        var at = 0
        while at < times.count {
            guard times[at] == nil else {
                at += 1
                continue
            }
            let next = times[at...].firstIndex { $0 != nil } ?? times.count
            let to = next < times.count ? times[next]! : place.end
            let count = Double(next - at)
            for word in at..<next {
                let along = Double(word - at)
                times[word] =
                    at == 0
                    ? place.start + (to - place.start) * along / count
                    : times[at - 1]! + (to - times[at - 1]!) * (along + 1) / (count + 1)
            }
            at = next
        }
        return times.map { $0! }
    }
}

/// A track whose words are being written down. It carries on if another track is
/// chosen.
@MainActor @Observable final class Transcribing {
    let track: String
    let name: String
    /// Asked for with an import.
    let isAutomatic: Bool
    /// Nil while something it needs is being fetched.
    fileprivate(set) var progress: Double? = 0
    fileprivate(set) var problem: String?
    /// The lines there are so far, to look at while it goes on.
    fileprivate(set) var lines: [LyricLine] = []
    @ObservationIgnored fileprivate var heard = 0
    @ObservationIgnored fileprivate var work: Task<Void, Never>?

    fileprivate init(_ track: Item, isAutomatic: Bool) {
        (self.track, name, self.isAutomatic) = (track.id, track[.name] ?? "this track", isAutomatic)
    }
}

extension Document {
    /// What to listen to: the vocals if there are any, or else all of it.
    func voices(in track: Item) -> [Stem] {
        let stems = stems(of: track).filter { !$0.isTimecode && $0.url != nil }
        let voices = stems.filter { ["vocals", "backing-vocals"].contains($0.type?.id) }
        if !voices.isEmpty { return voices }
        // The track itself rather than what was split from it.
        let whole = stems.filter(\.isMain)
        return whole.isEmpty ? stems : whole
    }

    /// All that could be listened to.
    func audible(in track: Item) -> [Stem] {
        stems(of: track).filter { !$0.isTimecode && !$0.isVideo && $0.url != nil }
    }

    var canTranscribe: Bool { transcriber != nil && canAskForLyrics }

    /// Whisper can be fetched from the sheet that asks.
    var canAskForLyrics: Bool {
        !(transcriber == nil && LyricFinders.shared.choices.isEmpty) && canEdit && !isImporting && transcribing == nil
            && track.map { !voices(in: $0).isEmpty } == true
    }

    /// What's sung is in this, on this Mac.
    static var lyricLanguage: Locale {
        get { UserDefaults.standard.string(forKey: "lyricLanguage").map(Locale.init(identifier:)) ?? .current }
        set { UserDefaults.standard.set(newValue.identifier, forKey: "lyricLanguage") }
    }

    /// With the words somebody has already, it only works out when they're
    /// sung. Takes the place of any lyrics the track has.
    func transcribe(_ text: String? = nil, from stems: [Stem]? = nil) {
        if let track, canTranscribe { transcribe(track, text, from: stems, isAutomatic: false) }
    }

    /// Starts on the next that's waiting. One that's being split waits for its
    /// vocals.
    func transcribeNext() {
        guard transcribing == nil, !isImporting, transcriber != nil else { return }
        let splitting = Set(splitQueue.compactMap { project[$0]?[.track] } + [self.splitting?.track].compactMap(\.self))
        guard let place = lyricQueue.firstIndex(where: { !splitting.contains($0) }) else { return }
        let track = project[lyricQueue.remove(at: place)]
        if let track, !track.isRemoved, !voices(in: track).isEmpty {
            transcribe(track, nil, isAutomatic: true)
        } else {
            transcribeNext()
        }
    }

    func transcribe(_ track: Item, _ text: String?, from stems: [Stem]? = nil, isAutomatic: Bool) {
        guard let transcriber else { return }
        let transcribing = Transcribing(track, isAutomatic: isAutomatic)
        self.transcribing = transcribing
        let files = (stems ?? voices(in: track)).compactMap(\.part).map { (part: $0, gain: 1.0) }
        let language = Self.lyricLanguage
        let progress = { @MainActor @Sendable (done: Double?) in transcribing.progress = done }
        let show = { @MainActor @Sendable (lines: [LyricLine], heard: Int) in
            // they can arrive out of order, or once it's over
            guard self.transcribing === transcribing, transcribing.problem == nil, heard > transcribing.heard else {
                return
            }
            (transcribing.lines, transcribing.heard) = (lines, heard)
            self.readLyrics()
        }
        transcribing.work = Task {
            let work = Task.detached(priority: .userInitiated) { () -> Result<[LyricLine]?, Error> in
                do {
                    let sound = try await Mixdown.read(files, rate: Transcriber.rate)
                    let heard = try await transcriber.work(sound, language) { done in
                        Task { await progress(done) }
                    } _: { words in
                        // somebody's own are only timed once it's all been heard
                        guard text == nil else { return }
                        let tidy = Lyrics.settle(Lyrics.tidy(words), in: sound, rate: Transcriber.rate)
                        let lines = Lyrics.lines(tidy)
                        Task { await show(lines, words.count) }
                    }
                    try Task.checkCancellation()
                    let words = Lyrics.settle(Lyrics.tidy(heard), in: sound, rate: Transcriber.rate)
                    return .success(text.map { Lyrics.time($0, by: words) } ?? Lyrics.lines(words))
                } catch { return .failure(error) }
            }
            let result = await work.cancellable()
            // an import has the project to itself until it's done
            while isImporting, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            guard self.transcribing === transcribing, !Task.isCancelled else { return }
            transcribing.lines = []
            defer { readLyrics() }
            switch result {
            case .success(let lines?) where !lines.isEmpty:
                setLyrics(lines, of: track.id)
                cancelTranscribing()
            case .success where isAutomatic: cancelTranscribing()  // plenty of tracks have none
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
        readLyrics()
        transcribeNext()
    }

    // MARK: The lines

    /// The track's, or those heard so far while it's being transcribed.
    func readLyrics() {
        guard let track else {
            lyrics = []
            return
        }
        if let transcribing, transcribing.track == track.id, !transcribing.lines.isEmpty {
            lyrics = transcribing.lines.enumerated().map { Lyric($1, place: $0) }
            return
        }
        lyrics = project.all(.lyric, of: .track, track.id).compactMap { Lyric($0) }.sorted {
            ($0.time, $0.id) < ($1.time, $1.id)
        }
    }

    /// Not while they're only what's been heard so far.
    var canEditLyrics: Bool { canEdit && !isHearingLyrics }
    var isHearingLyrics: Bool { transcribing.map { $0.track == track?.id && !$0.lines.isEmpty } ?? false }

    func setLyrics(_ lines: [LyricLine], of track: String) {
        returnToNow()
        let old = project.all(.lyric, of: .track, track)
        edit(
            old.isEmpty ? "Add lyrics" : "Replace lyrics",
            old.map { .remove($0.id) }
                + lines.map { line in
                    Change(new: .lyric).setting(.track, track).setting(.text, line.text)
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
        guard canEditLyrics, text != lyric.text else { return }
        guard !text.isEmpty else { return remove(lyric) }
        var change = Change(lyric.id).setting(.text, text)
        if !lyric.words.isEmpty {
            change = change.setting(
                .words, starts(Lyric.spread(text, over: lyric.place, was: lyric.words), from: lyric.time))
        }
        edit("Edit lyrics", [change])
    }

    private func starts(_ words: [Double], from start: Ticks) -> [Ticks] {
        words.map { max(Ticks(0), Ticks(seconds: $0) - start) }
    }

    /// Between the lines before and after, as far as they leave it any.
    func room(for lyric: Lyric) -> ClosedRange<Double> {
        let place = lyric.place
        let before = lyrics.map(\.end.seconds).filter { $0 <= place.start }.max() ?? 0
        let after = lyrics.map(\.time.seconds).filter { $0 >= place.end }.min() ?? max(length, place.end)
        return min(before, place.start)...max(after, place.end)
    }

    func move(_ part: Lyric.Part, of lyric: Lyric, to seconds: Double) {
        guard canEditLyrics else { return }
        guard part != .line else { return move(lyric, to: Ticks(seconds: seconds)) }
        let place = lyric.place(moving: part, to: seconds, between: room(for: lyric))
        guard place != lyric.place else { return }
        let start = Ticks(seconds: place.start)
        var change = Change(lyric.id).setting(.time, start).setting(.length, Ticks(seconds: place.end) - start)
        if !place.words.isEmpty { change = change.setting(.words, starts(place.words, from: start)) }
        let label =
            switch part {
            case .word: "Move a word"
            default: "Change length of lyrics"
            }
        edit(label, [change])
    }

    /// A line at the playhead, to type over.
    func addLyric() {
        guard canEditLyrics, let track else { return }
        returnToNow()
        let start = transport.position
        let next = lyrics.map(\.time.seconds).filter { $0 > start }.min() ?? max(length, start + 0.5)
        let place = Lyric.Place(start: start, end: max(start + 0.2, min(start + 2, next)), words: [])
        let text = "New line"
        let time = Ticks(seconds: start)
        let line = Change(new: .lyric).setting(.track, track.id).setting(.text, text).setting(.time, time)
            .setting(.length, Ticks(seconds: place.end) - time)
            .setting(.words, starts(Lyric.spread(text, over: place, was: []), from: time))
        edit("Add line of lyrics", [line])
        chosenLyric = line.id
        lyricToEdit = line.id
    }

    func move(_ lyric: Lyric, to time: Ticks) {
        guard canEditLyrics else { return }
        edit("Move lyrics", [Change(lyric.id).setting(.time, max(Ticks(0), time))])
    }

    func remove(_ lyric: Lyric) {
        if canEditLyrics { edit("Delete line of lyrics", [.remove(lyric.id)]) }
    }

    func removeLyrics() {
        if canEditLyrics { edit("Delete lyrics", lyrics.map { .remove($0.id) }) }
    }
}
