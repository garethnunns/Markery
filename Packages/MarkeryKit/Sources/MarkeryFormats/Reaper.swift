import Foundation
import MarkeryModel

/// A Reaper project's text: lines of words, some with more lines inside them.
struct ReaperChunk {
    var words: [String]
    var inside: [ReaperChunk] = []

    var kind: String { words.first ?? "" }
    func word(_ place: Int) -> String { place < words.count ? words[place] : "" }
    func number(_ place: Int) -> Double { Double(word(place)) ?? 0 }
    func first(_ kind: String) -> ReaperChunk? { inside.first { $0.kind == kind } }
    func all(_ kind: String) -> [ReaperChunk] { inside.filter { $0.kind == kind } }

    init(_ words: [String]) { self.words = words }

    init(reading text: String) throws {
        var open: [ReaperChunk] = []
        var whole: ReaperChunk?
        text.enumerateLines { line, stop in
            let line = line.drop { $0 == " " || $0 == "\t" }
            if line.first == "<" {
                open.append(ReaperChunk(Self.words(line.dropFirst())))
            } else if line == ">" {
                guard let done = open.popLast() else { return }
                if open.isEmpty {
                    whole = done
                    stop = true
                } else {
                    open[open.count - 1].inside.append(done)
                }
            } else if !open.isEmpty {
                // text that's kept as it is
                let words = line.first == "|" ? ["|", String(line.dropFirst())] : Self.words(line)
                open[open.count - 1].inside.append(ReaperChunk(words))
            }
        }
        guard let whole, whole.kind == "REAPER_PROJECT" else {
            throw FormatError.unreadable("This isn't a whole Reaper project.")
        }
        self = whole
    }

    /// Words with spaces are in whichever quote isn't in them.
    static func words(_ line: Substring) -> [String] {
        var words: [String] = []
        var rest = line
        while true {
            rest = rest.drop { $0 == " " || $0 == "\t" }
            guard let first = rest.first else { return words }
            if first == "\"" || first == "'" || first == "`" {
                rest = rest.dropFirst()
                let end = rest.firstIndex(of: first) ?? rest.endIndex
                words.append(String(rest[..<end]))
                rest = end < rest.endIndex ? rest[rest.index(after: end)...] : ""
            } else {
                let word = rest.prefix { $0 != " " && $0 != "\t" }
                words.append(String(word))
                rest = rest[word.endIndex...]
            }
        }
    }

    static func quoted(_ text: String) -> String {
        let text = String(text.map { $0.isNewline ? " " : $0 })
        if !text.contains("\"") { return "\"\(text)\"" }
        if !text.contains("'") { return "'\(text)'" }
        return "`\(text.replacing("`", with: "'"))`"
    }
}

/// Reaper projects. `.claude/LEARNINGS.md` has what each line means.
extension TrackSheet {
    /// Reads a project saved in Reaper. Files its tracks play are looked for
    /// beside `file`, and only told of if they're whole: one item on a track,
    /// from the start of the track.
    public init(
        reaper text: String, at file: URL, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    )
        throws
    {
        self.init(name: file.deletingPathExtension().lastPathComponent)
        let project = try ReaperChunk(reading: text)

        if let mode = project.first("TIMEMODE") {
            rate =
                switch mode.number(4) {
                case 24: .fps24
                case 25: .fps25
                case 30: mode.number(5) == 1 ? .fps2997Drop : .fps30
                default: nil
                }
        }
        let offset = project.first("PROJOFFS")
        if let offset, offset.number(1) > 0 { start = Ticks(seconds: offset.number(1)) }

        readReaperMarkers(project)
        readReaperTempo(project, firstBar: Int(offset?.number(2) ?? 0))
        let begins = readReaperTracks(project, beside: file, exists)
        if begins > 0 { move(back: Ticks(seconds: begins)) }
    }

    private mutating func readReaperMarkers(_ project: ReaperChunk) {
        var names: [Int: (name: String, colour: String?)] = [:]
        // Newer ones have lanes in the ruler. New regions go in the one marked
        // with a 4, and new markers in the one with an 8.
        var usual: Set<Int> = [0]
        for lane in project.all("RULERLANE") {
            let place = Int(lane.number(1))
            names[place] = (lane.word(3), Self.colour(fromReaper: lane.word(4)))
            if Int(lane.number(2)) & 4 != 0 { usual.insert(place) }
        }
        struct Found {
            var number: Int
            var name: String
            var time: Double
            var end: Double?
            var colour: String?
            var lane: Int
        }
        var found: [Found] = []
        /// Regions whose ends haven't come yet, by their number.
        var open: [Int: Int] = [:]
        for line in project.inside {
            if line.kind == "MARKER_TEXT", !found.isEmpty {
                found[found.count - 1].name = line.inside.map { $0.word(1) }.joined(separator: "\n")
            }
            guard line.kind == "MARKER" else { continue }
            let number = Int(line.number(1))
            let isRegion = Int(line.number(4)) & 1 != 0
            if isRegion, let place = open.removeValue(forKey: number) {
                found[place].end = line.number(2)
                continue
            }
            if isRegion { open[number] = found.count }
            found.append(
                Found(
                    number: number, name: line.word(3), time: line.number(2), end: nil,
                    colour: Self.colour(fromReaper: line.word(5)), lane: Int(line.number(10))))
        }
        // Reaper numbers them as they're made. Only in order do they mean
        // something.
        let numbers = found.filter { $0.end == nil }.sorted { $0.time < $1.time }.map(\.number)
        let isInOrder = zip(numbers, numbers.dropFirst()).allSatisfy { $0 < $1 }

        var ids: [(time: Ticks, id: Int)] = []
        for lane in Set(found.map(\.lane)).sorted() {
            let here = found.filter { $0.lane == lane }.sorted { $0.time < $1.time }
            let name = names[lane]?.name ?? ""
            let isSections = name.isEmpty || usual.contains(lane) || name.lowercased().hasPrefix("section")
            var markers: [Marker] = []
            for item in here {
                let time = Ticks(seconds: item.time)
                let end = item.end.map { Ticks(seconds: $0) }
                if let end, isSections {
                    sections.append(Section(name: item.name, colour: item.colour, time: time, end: end))
                    ids.append((time, item.number))
                } else {
                    markers.append(
                        Marker(
                            number: end == nil && isInOrder ? String(item.number) : "", name: item.name,
                            colour: item.colour, time: time, length: end.map { $0 - time }))
                }
            }
            if !markers.isEmpty {
                lanes.append(Lane(name: name.isEmpty ? "Markers" : name, colour: names[lane]?.colour, markers: markers))
            }
        }
        sections.sort { $0.time < $1.time }
        numberSections(ids.sorted { $0.time < $1.time }.map(\.id))
        sortByName()
    }

    /// Regions' numbers are cue numbers if they go up, and say more than what
    /// order they're in. Where one can't be, their names all start with them.
    mutating func numberSections(_ ids: [Int]) {
        let named = sections.compactMap { section in
            section.name.wholeMatch(of: /(\d+(?:\.\d{1,3})?) +(.+)/).flatMap { match in
                CueNumber.read(String(match.1)).map { ($0, String(match.2)) }
            }
        }
        if !named.isEmpty, named.count == sections.count, zip(named, named.dropFirst()).allSatisfy({ $0.0 < $1.0 }) {
            for (place, (number, name)) in named.enumerated() {
                (sections[place].number, sections[place].name) = (CueNumber.text(number), name)
            }
        } else if ids != Array(1...max(1, ids.count)), zip(ids, ids.dropFirst()).allSatisfy(<),
            ids.allSatisfy({ $0 > 0 })
        {
            for (place, id) in ids.enumerated() { sections[place].number = String(id) }
        }
    }

    // MARK: Making sense of names

    /// Projects marked up by hand tend to have a lane called Master, which is
    /// the sections, and to put the same name on each hit of a drum:
    /// `AB_Snare`, and `AB_Snare-Build` for others in the same lane. Those are
    /// lanes of their own here, with nothing for a name.
    mutating func sortByName() {
        let names = lanes.flatMap(\.markers).map(\.name)
        let first = Dictionary(grouping: names.filter { $0.contains("_") }) { $0.prefix { $0 != "_" } }
        // What the track's called for short, if most of them start with it.
        let track = first.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }
            .flatMap { Set($0.value).count > 1 && $0.value.count * 2 > names.count ? $0.key + "_" : nil }
        func short(_ name: String) -> String {
            track.map { name.hasPrefix($0) ? String(name.dropFirst($0.count)) : name } ?? name
        }

        if sections.isEmpty,
            let place = lanes.firstIndex(where: { ["master", "sections"].contains($0.name.lowercased()) })
        {
            let markers = lanes.remove(at: place).markers
            sections = markers.enumerated().map { place, marker in
                let next = place + 1 < markers.count ? markers[place + 1].time : marker.time + Ticks(seconds: 1)
                return Section(name: short(marker.name), colour: marker.colour, time: marker.time, end: next)
            }
        }

        // Reaper numbers everything. Where nothing in a lane has a name, they're
        // hits, and that's only how many came before.
        for lane in lanes.indices where lanes[lane].markers.allSatisfy(\.name.isEmpty) {
            for place in lanes[lane].markers.indices { lanes[lane].markers[place].number = "" }
        }

        let old = lanes
        lanes = []
        func add(_ markers: [Marker], to name: String, _ colour: String?) {
            guard !markers.isEmpty else { return }
            if let there = lanes.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
                lanes[there].markers = (lanes[there].markers + markers).sorted { $0.time < $1.time }
            } else {
                lanes.append(Lane(name: name, colour: colour, markers: markers))
            }
        }
        for lane in old {
            let counts = Dictionary(grouping: lane.markers, by: \.name).mapValues(\.count)
            let homes = counts.reduce(into: [String: String]()) { homes, name in
                homes[name.key] = Self.lane(of: name.key, short(name.key), in: lane.name, count: name.value)
            }
            add(lane.markers.filter { homes[$0.name] == nil }, to: lane.name, lane.colour)
            var order: [String] = []
            for marker in lane.markers {
                if let home = homes[marker.name], !order.contains(home) { order.append(home) }
            }
            // the lane's own first
            for home in order.filter({ $0 == lane.name }) + order.filter({ $0 != lane.name }) {
                var hits = lane.markers.filter { homes[$0.name] == home }
                let colours = Set(hits.map(\.colour))
                let colour = colours.count == 1 ? colours.first! : nil
                for place in hits.indices {
                    (hits[place].name, hits[place].number) = ("", "")
                    if colour != nil { hits[place].colour = nil }
                }
                add(hits, to: home, colour ?? lane.colour)
            }
        }
    }

    /// The lane for markers that only say what they are, or nil if a name is
    /// worth keeping.
    private static func lane(of name: String, _ short: String, in lane: String, count: Int) -> String? {
        func words(_ text: String) -> [String] {
            text.split { "_- ".contains($0) }.map(String.init)
        }
        func plain(_ word: String) -> String {
            let word = word.lowercased()
            return word.hasSuffix("s") ? String(word.dropLast()) : word
        }
        let own = words(lane)
        for start in [name, short].map(words) where !own.isEmpty && start.count >= own.count {
            guard zip(start, own).allSatisfy({ plain($0) == plain($1) }) else { continue }
            let rest = start.dropFirst(own.count)
            if rest.isEmpty { return lane }
            // "Vocal 2" is one in particular
            return count > 1 && !rest.allSatisfy { Double($0) != nil } ? ([lane] + rest).joined(separator: " ") : nil
        }
        guard count > 3, StemType.guess(from: short) != nil else { return nil }
        return words(short).joined(separator: " ")
    }

    private mutating func readReaperTempo(_ project: ReaperChunk, firstBar: Int) {
        func signature(_ beats: Double, _ unit: Double) -> Tempo.Signature? {
            let made = Tempo.Signature(Int(beats), Int(unit))
            return (1...99).contains(made.beats) && Tempo.Signature.units.contains(made.unit) ? made : nil
        }
        func bpm(_ wanted: Double) -> Double { min(max(wanted, Tempo.range.lowerBound), Tempo.range.upperBound) }
        var hasCurves = false
        var points: [Tempo] = (project.first("TEMPOENVEX")?.all("PT") ?? []).enumerated().map { place, point in
            let packed = Int(point.number(4))
            // Whether it sets the time signature. Older ones don't say.
            let sets = point.words.count < 7 || Int(point.number(6)) & 1 != 0
            if point.number(3) > 1 { hasCurves = true }
            return Tempo(
                id: "tempo \(place)", time: Ticks(seconds: point.number(1)), bpm: bpm(point.number(2)),
                ramps: point.number(3) != 1,
                signature: packed > 0 && sets ? signature(Double(packed & 0xFFFF), Double(packed >> 16)) : nil)
        }
        if points.isEmpty, let tempo = project.first("TEMPO") {
            points = [
                Tempo(
                    id: "tempo", time: Ticks(0), bpm: bpm(tempo.number(1)),
                    signature: signature(tempo.number(2), tempo.number(3)))
            ]
        }
        guard !points.isEmpty else { return }
        for place in points.indices {
            let next = place + 1 < points.count ? points[place + 1].bpm : points[place].bpm
            if points[place].bpm == next { points[place].ramps = false }
        }
        if points[0].signature == nil { points[0].signature = .init(4, 4) }
        if hasCurves { notices.append("Some tempo changes are curved, and have been made straight ramps.") }

        // Reaper's bars can count from before 1. Ours start at bar 1 and go
        // backwards from there, so a run up at the same speed isn't needed.
        let map = TempoMap(points)
        if firstBar < 0, let one = map.seconds(bar: 1 - firstBar, beat: 1) {
            let before = points.filter { $0.time.seconds < one - 1e-6 }
            if before.allSatisfy({ $0.bpm == points[0].bpm && !$0.ramps }) {
                let later = points.filter { $0.time.seconds >= one - 1e-6 }
                if later.first.map({ $0.time.seconds - one < 1e-6 && $0.signature != nil }) == true {
                    points = later
                } else {
                    let first = Tempo(
                        id: "bar 1", time: Ticks(seconds: one), bpm: points[0].bpm,
                        signature: map.signature(at: one) ?? .init(4, 4))
                    points = [first] + later
                }
            } else {
                notices.append("The bars are numbered from 1, not from \(firstBar + 1) as in Reaper.")
            }
        } else if firstBar > 0 {
            notices.append("The bars are numbered from 1, not from \(firstBar + 1) as in Reaper.")
        }
        tempo = points
    }

    /// Gives back where the track starts in Reaper's time, going by its audio.
    private mutating func readReaperTracks(_ project: ReaperChunk, beside file: URL, _ exists: (URL) -> Bool) -> Double
    {
        let folder = file.deletingLastPathComponent()
        var found: [(stem: Stem, position: Double)] = []
        var leftOut = 0
        var missing = 0
        // The folders this track is in, innermost last.
        var folders: [(isMuted: Bool, isSolo: Bool)] = []
        for track in project.all("TRACK") {
            let items = track.all("ITEM")
            let mix = track.first("MUTESOLO")
            let isMuted = (mix?.number(1) ?? 0) != 0
            let isSolo = (mix?.number(2) ?? 0) != 0
            let around = folders
            // How many folders deeper, or shallower, the next track is.
            let step = Int(track.first("ISBUS")?.number(2) ?? 0)
            if step > 0 { folders.append((isMuted, isSolo)) } else { folders.removeLast(min(-step, folders.count)) }
            guard !items.isEmpty else { continue }
            if track.first("NAME")?.word(1) == Self.lyricsName, items.allSatisfy({ $0.first("SOURCE") == nil }) {
                lyrics += items.compactMap { item in
                    let text = (item.first("NOTES")?.inside ?? []).map { $0.word(1) }.joined(separator: " ")
                        .trimmingCharacters(in: .whitespaces)
                    let time = Ticks(seconds: item.first("POSITION")?.number(1) ?? 0)
                    let length = Ticks(seconds: max(0, item.first("LENGTH")?.number(1) ?? 0))
                    return text.isEmpty ? nil : Lyric(text, time: time, end: time + length)
                }
                lyrics.sort { $0.time < $1.time }
                continue
            }
            let sources = items.compactMap { $0.first("SOURCE") }
            guard items.count == 1, let path = sources.first?.first("FILE")?.word(1), !path.isEmpty,
                items[0].first("PLAYRATE").map({ $0.number(1) == 1 }) ?? true
            else {
                // MIDI and empty items aren't anybody's stems
                if sources.contains(where: { $0.first("FILE") != nil }) { leftOut += 1 }
                continue
            }
            let url =
                path.hasPrefix("/") ? URL(filePath: path) : folder.appending(path: path.replacing("\\", with: "/"))
            guard exists(url) else {
                missing += 1
                continue
            }
            var stem = Stem(
                name: track.first("NAME").map { $0.word(1) }.flatMap { $0.isEmpty ? nil : $0 }
                    ?? url.deletingPathExtension().lastPathComponent, url: url.standardizedFileURL)
            stem.gain = track.first("VOLPAN")?.number(1) ?? 1
            // Hard to one side is one of a pair. Anything between isn't kept.
            let pan = track.first("VOLPAN")?.number(2) ?? 0
            stem.side = pan <= -0.99 ? .left : pan >= 0.99 ? .right : nil
            stem.mediaStart = Ticks(seconds: max(0, items[0].first("SOFFS")?.number(1) ?? 0))
            stem.length = Ticks(seconds: max(0, items[0].first("LENGTH")?.number(1) ?? 0))
            switch Int(items[0].first("CHANMODE")?.number(1) ?? 0) {
            case 1: stem.fileChannels = [2, 1]
            case 2: stem.isMono = true
            case let mode where (3...66).contains(mode): stem.fileChannels = [mode - 2]
            case let mode where (67...130).contains(mode): stem.fileChannels = [mode - 66, mode - 65]
            default: break
            }
            // Muting or soloing a folder does it to what's in it.
            stem.isMuted = isMuted || around.contains(where: \.isMuted)
            stem.isSolo = isSolo || around.contains(where: \.isSolo)
            found.append((stem, items[0].first("POSITION")?.number(1) ?? 0))
        }
        // Where most of them start is the start of the track.
        let starts = Dictionary(grouping: found) { ($0.position * 1000).rounded() }
        let begins = starts.max { ($0.value.count, -$0.key) < ($1.value.count, -$1.key) }
        let origin = begins?.value.first?.position ?? 0
        stems = found.compactMap { stem, position in
            var stem = stem
            let time = Ticks(seconds: position - origin)
            if time >= Ticks(0) {
                stem.time = time.seconds < 0.001 ? Ticks(0) : time
            } else {
                // what's before the start of the track isn't in it
                stem.mediaStart = stem.mediaStart - time
                stem.length = stem.length + time
                if stem.length <= Ticks(0) { return nil }
            }
            return stem
        }
        leftOut += found.count - stems.count
        if leftOut > 0 {
            notices.append(
                "\(leftOut) Reaper track\(leftOut == 1 ? " is" : "s are") left out, as \(leftOut == 1 ? "it isn't" : "they aren't") one file played once. Render \(leftOut == 1 ? "it" : "them") as stems to bring \(leftOut == 1 ? "it" : "them") in."
            )
        }
        if missing > 0 {
            notices.append("\(missing) Reaper track\(missing == 1 ? "'s file" : "s' files") can't be found.")
        }
        return origin
    }

    /// For a track that starts part way along.
    private mutating func move(back by: Ticks) {
        guard by > Ticks(0) else { return }
        start = (start ?? Ticks(0)) + by
        var lost = 0
        for lane in lanes.indices {
            let before = lanes[lane].markers.count
            lanes[lane].markers.removeAll { $0.time < by }
            lost += before - lanes[lane].markers.count
            for place in lanes[lane].markers.indices {
                lanes[lane].markers[place].time = lanes[lane].markers[place].time - by
            }
        }
        lanes.removeAll(where: \.markers.isEmpty)
        sections.removeAll { $0.end <= by }
        for place in sections.indices {
            sections[place].time = max(Ticks(0), sections[place].time - by)
            sections[place].end = sections[place].end - by
        }
        for place in tempo.indices { tempo[place].time = tempo[place].time - by }
        lyrics.removeAll { $0.end <= by }
        for place in lyrics.indices {
            lyrics[place].time = max(Ticks(0), lyrics[place].time - by)
            lyrics[place].end = lyrics[place].end - by
        }
        if lost > 0 {
            notices.append("\(lost) marker\(lost == 1 ? " is" : "s are") before the start of the audio, so left out.")
        }
    }

    // MARK: Writing

    /// The whole of a Reaper project. `path` says what to call each stem's file
    /// in it.
    public func reaper(path: (Stem) -> String = { $0.url.path }) -> String {
        let rate = rate ?? .fps25
        var lines = [#"<REAPER_PROJECT 0.1 "7.0/Markery" 0"#]
        func add(_ line: String) { lines.append("  \(line)") }
        func number(_ value: Double) -> String { String(format: "%.12g", value) }
        // to a twelfth of a millionth of a second, whatever the size of it
        func seconds(_ time: Ticks) -> String { String(format: "%.12f", time.seconds) }

        // How many bars, whole or not, there are before our bar 1.
        let map = TempoMap(tempo)
        let runUp = map.isEmpty ? 0 : -(map.place(at: 0)!.bar - 1)
        let isLate = (tempo.first?.time ?? Ticks(0)) > Ticks(0)
        add("PROJOFFS \(seconds(start ?? Ticks(0))) \(isLate ? -runUp : 0) 0")
        let (frames, drop) =
            switch rate {
            case .fps24: (24, 0)
            case .fps25: (25, 0)
            case .fps2997Drop: (30, 1)
            case .fps30: (30, 0)
            }
        add("TIMEMODE 1 5 -1 \(frames) \(drop) 0 -1 0")
        if let first = tempo.first {
            let signature = first.signature ?? .init(4, 4)
            add("TEMPO \(number(first.bpm)) \(signature.beats) \(signature.unit)")
            lines.append("  <TEMPOENVEX")
            add("  ACT 1 -1")
            add("  VIS 1 0 1")
            func point(_ time: Ticks, _ point: Tempo, _ signature: Tempo.Signature?) {
                let packed = signature.map { " \($0.unit << 16 | $0.beats) 0 5" } ?? ""
                add("  PT \(seconds(time)) \(number(point.bpm)) \(point.ramps ? 0 : 1)\(packed)")
            }
            if isLate {
                // Reaper's grid starts at 0 whatever happens
                point(Ticks(0), Tempo(id: "", time: Ticks(0), bpm: first.bpm), signature)
            }
            for (place, tempo) in tempo.enumerated() {
                point(tempo.time, tempo, place == 0 ? signature : tempo.signature)
            }
            lines.append("  >")
        }

        add(#"RULERLANE 1 4 "Sections" 0 -1 0"#)
        let used = lanes.filter { !$0.markers.isEmpty }
        for (place, lane) in used.enumerated() {
            add(
                "RULERLANE \(place + 2) \(place == 0 ? 8 : 0) \(ReaperChunk.quoted(lane.name)) \(Self.reaper(lane.colour)) -1 0"
            )
        }
        func line(_ id: Int, _ time: Ticks, _ name: String, isRegion: Bool, _ colour: String?, lane: Int) {
            add(
                #"MARKER \#(id) \#(seconds(time)) \#(ReaperChunk.quoted(name)) \#(isRegion ? 1 : 0) \#(Self.reaper(colour)) 1 B "" 0 \#(lane)"#
            )
        }
        var regions = 0
        func region(_ time: Ticks, _ end: Ticks, _ name: String, _ colour: String?, lane: Int) {
            regions += 1
            line(regions, time, name, isRegion: true, colour, lane: lane)
            add(#"MARKER \#(regions) \#(seconds(end)) "" 1"#)
        }
        // Theirs are the cue numbers, or go in front of the names if they can't be.
        let cues = CueNumber.fill(sections.map(\.number))
        let whole = cues.compactMap { Int($0) }.filter { $0 > 0 }
        let areWhole = whole.count == cues.count && zip(whole, whole.dropFirst()).allSatisfy(<)
        for (section, cue) in zip(sections, cues) {
            if areWhole { regions = Int(cue)! - 1 }
            region(
                section.time, section.end, areWhole ? section.name : "\(cue) \(section.name)", section.colour, lane: 1)
        }

        // Its own number where it has one that can be used. The name has it too
        // where it can't.
        let all = used.enumerated().flatMap { place, lane in lane.markers.map { (place + 2, lane, $0) } }
            .sorted { $0.2.time < $1.2.time }
        var taken = Set(all.compactMap { Int($0.2.number) })
        var given: Set<Int> = []
        var free = 1
        for (place, lane, marker) in all {
            if let length = marker.length, length > Ticks(0) {
                region(marker.time, marker.time + length, marker.label, marker.colour ?? lane.colour, lane: place)
            } else if let own = Int(marker.number), own > 0, given.insert(own).inserted {
                line(own, marker.time, marker.name, isRegion: false, marker.colour ?? lane.colour, lane: place)
            } else {
                while taken.contains(free) { free += 1 }
                taken.insert(free)
                line(free, marker.time, marker.label, isRegion: false, marker.colour ?? lane.colour, lane: place)
            }
        }

        if !lyrics.isEmpty {
            // items with nothing in them show their notes
            lines.append("  <TRACK")
            add("  NAME \(Self.lyricsName)")
            for line in shownLyrics {
                lines.append("    <ITEM")
                add("    POSITION \(seconds(line.time))")
                add("    LENGTH \(seconds(line.end - line.time))")
                add("    LOOP 0")
                lines.append("      <NOTES")
                add("      |\(String(line.text.map { $0.isNewline ? " " : $0 }))")
                lines += ["      >", "    >"]
            }
            lines.append("  >")
        }

        // A curve is the volume of a track with nothing on it.
        for lane in lanes where !lane.curve.isEmpty {
            lines.append("  <TRACK")
            add("  NAME \(ReaperChunk.quoted(lane.name))")
            add("  PEAKCOL \(Self.reaper(lane.colour, isTrack: true))")
            lines.append("    <VOLENV2")
            for line in ["ACT 1 -1", "VIS 1 1 1", "LANEHEIGHT 0 0", "ARM 0", "DEFSHAPE 0 -1 -1"] { add("    \(line)") }
            for (time, value) in lane.curve.lines(within: 0.005) {
                add("    PT \(String(format: "%.6f", time)) \(String(format: "%.6f", value)) 0")
            }
            lines += ["    >", "  >"]
        }

        for stem in stems {
            lines.append("  <TRACK")
            add("  NAME \(ReaperChunk.quoted(stem.name))")
            add("  PEAKCOL \(Self.reaper(stem.colour, isTrack: true))")
            add("  VOLPAN \(number(stem.gain)) \(stem.side == .left ? -1 : stem.side == .right ? 1 : 0) -1 -1 1")
            add("  MUTESOLO \(stem.isMuted ? 1 : 0) \(stem.isSolo ? 2 : 0) 0")
            lines.append("    <ITEM")
            add("    POSITION \(seconds(stem.time))")
            add("    LENGTH \(seconds(stem.length))")
            add("    LOOP 0")
            add("    NAME \(ReaperChunk.quoted(stem.name))")
            add("    SOFFS \(seconds(stem.mediaStart))")
            if stem.isMono {
                add("    CHANMODE 2")
            } else if stem.fileChannels == [2, 1] {
                add("    CHANMODE 1")
            } else if let picked = stem.fileChannels, let first = picked.first {
                add("    CHANMODE \(picked.count > 1 ? 66 + first : 2 + first)")
            }
            let kind =
                switch stem.url.pathExtension.lowercased() {
                case "mp3": "MP3"
                case "flac": "FLAC"
                case "wav", "aif", "aiff", "aifc", "w64", "bwf": "WAVE"
                default: "VIDEO"
                }
            lines.append("      <SOURCE \(kind)")
            add("      FILE \(ReaperChunk.quoted(path(stem)))")
            lines += ["      >", "    >", "  >"]
        }
        lines.append(">")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Reaper's number for a colour is `1RRGGBB` for markers, or `1BBGGRR` for
    /// tracks, and anything without the 1 is none.
    static func colour(fromReaper text: String) -> String? {
        guard let value = Int(text), value & 0x100_0000 != 0 else { return nil }
        return String(format: "#%06X", value & 0xFF_FFFF)
    }

    private static func reaper(_ colour: String?, isTrack: Bool = false) -> Int {
        guard let colour, let value = Int(colour.dropFirst(), radix: 16) else { return 0 }
        let swapped = (value & 0xFF) << 16 | value & 0xFF00 | value >> 16
        return 0x100_0000 | (isTrack ? swapped : value)
    }
}

/// The project that's open in Reaper, through its own web interface
/// (Preferences > Control/OSC/Web). Only its markers and regions can be read.
public enum ReaperWeb {
    public static func read(host: String, port: Int) async throws -> TrackSheet {
        guard let url = URL(string: "http://\(host):\(port)/_/MARKER;REGION;TRANSPORT") else {
            throw FormatError.unreadable("\(host) isn't an address.")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, _) = try await URLSession.shared.data(for: request)
        return try sheet(from: String(decoding: data, as: UTF8.self))
    }

    static func sheet(from text: String) throws -> TrackSheet {
        guard text.contains("MARKER_LIST") else {
            throw FormatError.unreadable("What's at that address isn't Reaper's web interface.")
        }
        var sheet = TrackSheet(name: "Reaper")
        var markers: [(id: Int, marker: TrackSheet.Marker)] = []
        var regions: [(time: Ticks, id: Int)] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            func colour(_ place: Int) -> String? {
                place < words.count ? TrackSheet.colour(fromReaper: words[place]) : nil
            }
            if words[0] == "MARKER", words.count >= 4, let time = Double(words[3]) {
                markers.append(
                    (Int(words[2]) ?? 0, .init(name: words[1], colour: colour(4), time: Ticks(seconds: time))))
            } else if words[0] == "REGION", words.count >= 5, let time = Double(words[3]), let end = Double(words[4]) {
                sheet.sections.append(
                    .init(name: words[1], colour: colour(5), time: Ticks(seconds: time), end: Ticks(seconds: end)))
                regions.append((Ticks(seconds: time), Int(words[2]) ?? 0))
            }
        }
        markers.sort { $0.marker.time < $1.marker.time }
        let isInOrder = zip(markers, markers.dropFirst()).allSatisfy { $0.id < $1.id }
        if !markers.isEmpty {
            sheet.lanes = [
                .init(
                    name: "Markers",
                    markers: markers.map { id, marker in
                        var marker = marker
                        marker.number = isInOrder && id > 0 ? String(id) : ""
                        return marker
                    })
            ]
        }
        sheet.sections.sort { $0.time < $1.time }
        sheet.numberSections(regions.sorted { $0.time < $1.time }.map(\.id))
        sheet.sortByName()
        return sheet
    }
}
