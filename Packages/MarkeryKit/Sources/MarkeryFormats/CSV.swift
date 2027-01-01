import Foundation
import MarkeryModel

/// Tables as text: quoted fields, doubled quotes, any line ending, and commas,
/// semicolons or tabs between.
public enum CSV {
    public static func rows(_ text: String) -> [[String]] {
        // Swift takes a return and a new line together to be one character.
        let text = text.replacing("\r\n", with: "\n").replacing("\r", with: "\n").drop { $0 == "\u{FEFF}" }
        let separator = separator(in: text)
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var isQuoted = false
        var characters = text.makeIterator()
        var next = characters.next()
        while let c = next {
            next = characters.next()
            if isQuoted {
                if c != "\"" {
                    field.append(c)
                } else if next == "\"" {
                    field.append(c)
                    next = characters.next()
                } else {
                    isQuoted = false
                }
            } else if c == "\"" {
                isQuoted = true
            } else if c == separator || c == "\n" {
                row.append(field)
                field = ""
                if c == "\n" {
                    rows.append(row)
                    row = []
                }
            } else {
                field.append(c)
            }
        }
        rows.append(row + [field])
        return rows.filter { !$0.allSatisfy { $0.allSatisfy(\.isWhitespace) } }
    }

    /// What there's most of in the first line, outside quotes.
    private static func separator(in text: Substring) -> Character {
        var counts: [Character: Int] = [:]
        var isQuoted = false
        for c in text {
            if c == "\"" { isQuoted.toggle() }
            if isQuoted { continue }
            if c == "\n" { break }
            counts[c, default: 0] += 1
        }
        return [",", "\t", ";"].max { counts[$0, default: 0] < counts[$1, default: 0] }!
    }

    public static func text(_ rows: [[String]], separator: String = ",") -> String {
        rows.map { row in
            row.map { field in
                let isPlain = !field.contains { $0 == "\"" || $0.isNewline || String($0) == separator }
                return isPlain ? field : "\"\(field.replacing("\"", with: "\"\""))\""
            }.joined(separator: separator) + "\r\n"
        }.joined()
    }
}

/// How times are written in a table.
public enum TimeStyle: String, CaseIterable, Sendable { case clock, timecode, seconds }

public enum FormatError: Error, Equatable {
    /// With what's wrong, as a sentence.
    case unreadable(String)
}

extension TrackSheet {
    private enum Column: CaseIterable {
        case id, time, end, length, name, number, note, colour, lane, fadeIn, fadeOut

        var names: Set<String> {
            switch self {
            case .id: ["#", "id", "index", "marker#"]
            case .time: ["time", "start", "in", "position", "pos", "starttime", "timecode", "tc", "markertime"]
            case .end: ["end", "out", "endtime", "outpoint"]
            case .length: ["duration", "length", "len", "dur"]
            case .name: ["name", "comment", "marker", "markername", "title", "text", "description", "label"]
            case .number: ["number", "no", "cue", "cueno", "cuenumber"]
            case .note: ["note", "notes"]
            case .colour: ["color", "colour"]
            case .lane: ["lane", "track", "group", "type", "rulerlane"]
            case .fadeIn: ["fadein", "infade"]
            case .fadeOut: ["fadeout", "outfade"]
            }
        }
    }

    /// Reads a table with a column of times, as Reaper's marker manager exports
    /// or anything like it. With no row of titles, it's times and then names.
    /// `grid` is for times in bars and beats.
    public init(csv text: String, name: String, rate: TimecodeRate, grid: TempoMap = TempoMap()) throws {
        self.init(name: name)
        let rows = CSV.rows(text)
        guard let first = rows.first else { throw FormatError.unreadable("The file is empty.") }
        if let shots = CuePilot.sheet(shots: rows, name: name, rate: rate) {
            self = shots
            return
        }
        var columns: [Column: Int] = [:]
        for (place, title) in first.enumerated() {
            let title = title.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "#" }
            if let column = Column.allCases.first(where: { $0.names.contains(title) }), columns[column] == nil {
                columns[column] = place
            }
        }
        let hasTitles = columns[.time] != nil
        if !hasTitles { columns = [.time: 0, .name: 1] }

        var lanes: [String: Lane] = [:]
        var order: [String] = []
        var skipped: [Int] = []
        var isBars = false
        var isTimecode = false
        for (place, row) in rows.enumerated().dropFirst(hasTitles ? 1 : 0) {
            func cell(_ column: Column) -> String {
                columns[column].flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespaces) : nil } ?? ""
            }
            guard let time = Self.time(cell(.time), rate: rate, grid: grid) else {
                isBars = isBars || cell(.time).wholeMatch(of: /-?\d+\.\d+\.\d+/) != nil
                skipped.append(place + 1)
                continue
            }
            isTimecode = isTimecode || cell(.time).contains(/^\d+([:;]\d+){3}$/)
            var length = Self.time(cell(.length), rate: rate, grid: TempoMap())
            if let end = Self.time(cell(.end), rate: rate, grid: grid), end > time { length = end - time }
            let colour = Self.colour(cell(.colour))
            let fades = Fades(
                fadeIn: Self.time(cell(.fadeIn), rate: rate, grid: TempoMap()),
                fadeOut: Self.time(cell(.fadeOut), rate: rate, grid: TempoMap()))
            // Reaper's regions are R1 and its markers M1.
            let isRegion = cell(.id).first == "R" || cell(.lane).lowercased() == "section"
            if isRegion, cell(.lane).isEmpty || cell(.lane).lowercased().hasPrefix("section") {
                var section = Section(
                    number: cell(.number), name: cell(.name), colour: colour, time: time,
                    end: time + (length ?? Ticks(0)))
                section.fadeIn = fades.fadeIn
                sections.append(section)
                continue
            }
            // somebody's lane can be called that too, so it goes by the number
            if cell(.id).first == "L", cell(.lane) == Self.lyricsName {
                lyrics.append(Lyric(cell(.name), time: time, end: time + (length ?? Ticks(0))))
                continue
            }
            let lane = cell(.lane).isEmpty ? "Markers" : cell(.lane)
            if lanes[lane] == nil { order.append(lane) }
            var marker = Marker(
                number: cell(.number), name: cell(.name), note: cell(.note), colour: colour, time: time,
                length: length.flatMap { $0 > Ticks(0) ? $0 : nil })
            marker.fades = fades
            lanes[lane, default: Lane(name: lane)].markers.append(marker)
        }
        self.lanes = order.compactMap { lanes[$0] }
        if markerCount + sections.count + lyrics.count == 0 {
            throw FormatError.unreadable(
                isBars
                    ? "The times are in bars and beats, which needs a track with a beat grid. In Reaper, set the ruler to minutes and seconds before exporting."
                    : "There are no times in the file that can be read.")
        }
        if !skipped.isEmpty {
            notices.append(
                skipped.count == 1
                    ? "Row \(skipped[0]) has no time, so it's left out."
                    : "\(skipped.count) rows have no time, so they're left out.")
        }
        if isTimecode { startAtTheHour() }
        for place in self.lanes.indices { self.lanes[place].markers.sort { $0.time < $1.time } }
        sections.sort { $0.time < $1.time }
        lyrics.sort { $0.time < $1.time }
    }

    /// Times that are timecode are taken to be for a track that starts on the
    /// hour before the first of them.
    private mutating func startAtTheHour() {
        let times = lanes.flatMap { $0.markers.map(\.time) } + sections.map(\.time) + lyrics.map(\.time)
        guard let first = times.min() else { return }
        let start = Ticks(seconds: (first.seconds / 3600 + 1e-6).rounded(.down) * 3600)
        self.start = start
        countsTimecode = true
        for lane in lanes.indices {
            for place in lanes[lane].markers.indices {
                lanes[lane].markers[place].time = lanes[lane].markers[place].time - start
            }
        }
        for place in sections.indices {
            sections[place].time = sections[place].time - start
            sections[place].end = sections[place].end - start
        }
        for place in lyrics.indices {
            lyrics[place].time = lyrics[place].time - start
            lyrics[place].end = lyrics[place].end - start
        }
    }

    /// "1:02.345", seconds, timecode, or bars and beats if there's a grid.
    static func time(_ text: String, rate: TimecodeRate, grid: TempoMap) -> Ticks? {
        if text.contains(/^\d+([:;]\d+){3}$/) { return Timecode(text, rate: rate)?.time }
        if let bars = text.wholeMatch(of: /(-?\d+)\.(\d+)\.(\d+)/) {
            guard let bar = Int(bars.1), let beat = Int(bars.2), let part = Double("0.\(bars.3)") else { return nil }
            return grid.seconds(bar: bar, beat: Double(beat) + part).map { Ticks(seconds: $0) }
        }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
        guard (1...3).contains(parts.count), parts.allSatisfy({ $0.map { $0.isFinite && $0 >= 0 } ?? false }) else {
            return nil
        }
        let seconds = parts.reduce(0) { $0 * 60 + $1! }
        return seconds < 86_400 ? Ticks(seconds: seconds) : nil
    }

    static func colour(_ text: String) -> String? {
        let digits = text.drop { $0 == "#" }
        guard digits.count == 6, let value = Int(digits, radix: 16), value > 0 else { return nil }
        return "#\(digits.uppercased())"
    }

    /// As Reaper's marker manager writes it, with columns of our own after.
    public func csv(_ style: TimeStyle, separator: String = ",") -> String {
        let rate = rate ?? .fps25
        let start = start ?? Ticks(0)
        func text(_ time: Ticks, isLength: Bool = false) -> String {
            switch style {
            case .seconds: return String(format: "%.6f", time.seconds)
            case .timecode:
                // to the nearest frame, as a moment that was put on one can be a hair before
                let half = Ticks(rate.ticksPerFrame / 2)
                return Timecode(at: time + half + (isLength ? Ticks(0) : start), rate: rate).description
            case .clock:
                let thousandths = Int((time.seconds * 1000).rounded())
                return String(
                    format: "%d:%02d:%02d.%03d", thousandths / 3_600_000, thousandths / 60_000 % 60,
                    thousandths / 1000 % 60, thousandths % 1000)
            }
        }
        var rows = [["#", "Name", "Start", "End", "Length", "Color", "Lane", "Number", "Notes", "Fade In", "Fade Out"]]
        var lines: [(time: Ticks, row: [String])] = sections.enumerated().map { place, section in
            (
                section.time,
                [
                    "R\(place + 1)", section.name, text(section.time), text(section.end),
                    text(section.end - section.time, isLength: true), Self.plain(section.colour), "Section",
                    section.number, "", section.fadeIn.map { text($0, isLength: true) } ?? "", "",
                ]
            )
        }
        var regions = sections.count
        var points = 0
        let markers = lanes.flatMap { lane in lane.markers.map { (lane, $0) } }.sorted { $0.1.time < $1.1.time }
        for (lane, marker) in markers {
            let id: String
            if marker.length != nil {
                regions += 1
                id = "R\(regions)"
            } else {
                points += 1
                id = "M\(points)"
            }
            let whole = marker.fades.over(lane.fades)
            let fades = [whole.fadeIn, whole.fadeOut].map { $0.map { text($0, isLength: true) } ?? "" }
            lines.append(
                (
                    marker.time,
                    [
                        id, marker.name, text(marker.time), marker.length.map { text(marker.time + $0) } ?? "",
                        marker.length.map { text($0, isLength: true) } ?? "",
                        Self.plain(marker.colour ?? lane.colour), lane.name, marker.number, marker.note,
                    ] + fades
                ))
        }
        for (place, line) in shownLyrics.enumerated() {
            lines.append(
                (
                    line.time,
                    [
                        "L\(place + 1)", line.text, text(line.time), text(line.end),
                        text(line.end - line.time, isLength: true), "", Self.lyricsName, "", "", "", "",
                    ]
                ))
        }
        rows += lines.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
            .map(\.element.row)
        return CSV.text(rows, separator: separator)
    }

    static let lyricsName = "Lyrics"

    private static func plain(_ colour: String?) -> String { String(colour?.drop { $0 == "#" } ?? "") }
}
