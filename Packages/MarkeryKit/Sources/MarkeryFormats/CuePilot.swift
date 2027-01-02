import Foundation
import MarkeryModel

/// Reads the project that's open in CuePilot, from the server it runs for its
/// CueApp. It's asked the two things CueApp asks to take a project offline, and
/// nothing that changes anything. None of it is documented: see
/// `.claude/LEARNINGS.md`.
public struct CuePilot: Sendable {
    public struct Failure: LocalizedError, Equatable {
        public var errorDescription: String?
        /// It has to be given a PIN, or another one.
        public var wantsPIN = false
        /// Nothing is there, or its server is off.
        public var isUnreachable = false
    }

    /// The project, with each rundown's tracks.
    public struct Show: Equatable, Sendable {
        public var name: String
        public var rundowns: [Rundown]

        public init(name: String, rundowns: [Rundown]) { (self.name, self.rundowns) = (name, rundowns) }
    }
    public struct Rundown: Identifiable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var tracks: [TrackSheet]

        public init(id: String, name: String, tracks: [TrackSheet]) {
            (self.id, self.name, self.tracks) = (id, name, tracks)
        }
    }

    private let address: URL
    private let pin: String
    private let session: URLSession

    /// An address, with a port if it isn't CuePilot's usual 3000. What's typed
    /// into a browser for CueApp will do too.
    public init(address: String, pin: String = "") throws {
        let typed = address.trimmingCharacters(in: .whitespaces)
        let url = URL(string: typed.contains("://") ? typed : "http://\(typed)")
        guard !typed.isEmpty, let host = url?.host(), !host.isEmpty,
            let whole = URL(
                string: "\(url?.scheme ?? "http")://\(host.contains(":") ? "[\(host)]" : host):\(url?.port ?? 3000)")
        else { throw Failure(errorDescription: "\(typed.isEmpty ? "That" : typed) isn't an address.") }
        self.address = whole.appending(path: "editor/ajaxMessage.php")
        self.pin = pin
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 15
        session = URLSession(configuration: settings)
    }

    // MARK: Reading

    /// All of it. `progress` is told how many of its tracks have been read.
    public func read(progress: @Sendable (Int, Int) async -> Void = { _, _ in }) async throws -> Show {
        let nothing = Place(id: nil, edittime: 0)
        let state: State = try await ask(
            Question(
                mtype: "getState", cueAppPassword: pin, isPing: true,
                state: ["project": nothing, "rundown": nothing, "item": nothing], isOnair: true,
                nameDevice: "Markery", server: -1))
        guard let id = state.state.project.id else {
            throw Failure(errorDescription: "There's no project open in CuePilot.")
        }
        func entry<Child: Decodable>(_ one: String, _ children: String) async throws -> Entry<Child> {
            try await ask(
                Question(
                    mtype: "loadEntry", cueAppPassword: pin, idProject: id, id: one, childcategory: children))
        }
        let project: Entry<Listed> = try await entry(id, "rundown")
        guard let about = project.entry?.content else {
            throw Failure(errorDescription: "CuePilot's project couldn't be read.")
        }
        var rundowns: [(Listed, [Listed])] = []
        for rundown in project.inOrder {
            try Task.checkCancellation()
            let inside: Entry<Listed> = try await entry(rundown.id, "item")
            rundowns.append((rundown, inside.inOrder))
        }
        let total = rundowns.reduce(0) { $0 + $1.1.count }
        await progress(0, total)
        var show = Show(name: Self.plain(about.name), rundowns: [])
        var done = 0
        // one at a time, as CuePilot may be running a show
        for (rundown, items) in rundowns {
            let list = TrackSheet.List(source: "cuepilot:\(rundown.id)", name: Self.plain(rundown.content.name))
            var made = Rundown(id: rundown.id, name: list.name, tracks: [])
            for item in items {
                try Task.checkCancellation()
                let inside: Entry<Device> = try await entry(item.id, "track")
                var sheet = Self.sheet(item, inside.arrEntryChildren ?? [], about)
                sheet.list = list
                made.tracks.append(sheet)
                done += 1
                await progress(done, total)
            }
            show.rundowns.append(made)
        }
        return show
    }

    private func ask<Answer: Decodable>(_ question: Question) async throws -> Answer {
        var request = URLRequest(url: address)
        request.httpMethod = "POST"
        // as CueApp says it is, though it's JSON
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(question)
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch {
            if Task.isCancelled { throw CancellationError() }
            throw Failure(
                errorDescription:
                    "Nothing answers at \(address.host() ?? ""):\(address.port ?? 0).", isUnreachable: true)
        }
        if (try? JSONDecoder().decode(Refusal.self, from: data))?.isPasswordIncorrect == true {
            throw Failure(
                errorDescription: pin.isEmpty ? "CuePilot wants a PIN." : "That isn't CuePilot's PIN.", wantsPIN: true)
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
            let answer = try? JSONDecoder().decode(Answer.self, from: data)
        else {
            throw Failure(
                errorDescription: "What's at that address isn't CuePilot, or it's a version Markery doesn't know.")
        }
        return answer
    }

    // MARK: What's sent and answered

    private struct Place: Encodable {
        var id: String?
        var edittime: Int
        private enum Key: CodingKey { case id, edittime }
        /// It has to be there, even with nothing in it.
        func encode(to encoder: Encoder) throws {
            var all = encoder.container(keyedBy: Key.self)
            try all.encode(id, forKey: .id)
            try all.encode(edittime, forKey: .edittime)
        }
    }
    // swift-format-ignore: AlwaysUseLowerCamelCase
    private struct Question: Encodable {
        var mtype: String
        var mclient = "cueapp"
        var cueAppPassword: String
        var version = ""
        var isLogging = false
        var arrDebug: [String] = []
        var UUIDX = ""
        var isPing: Bool?
        var state: [String: Place]?
        var isOnair: Bool?
        var nameDevice: String?
        var server: Int?
        var idProject: String?
        var id: String?
        var childcategory: String?
    }
    private struct Refusal: Decodable { var isPasswordIncorrect: Bool? }
    private struct State: Decodable {
        struct One: Decodable { var id: String? }
        struct All: Decodable { var project: One }
        var state: All
    }

    /// Something, and what's in it.
    struct Entry<Child: Decodable>: Decodable {
        struct About: Decodable { var content: Content }
        var entry: About?
        var arrEntryChildren: [Child]?
    }
    struct Listed: Decodable {
        var id: String
        var content: Content
    }
    /// The names are CuePilot's own, here and below.
    // swift-format-ignore: AlwaysUseLowerCamelCase
    struct Camera: Decodable {
        var Label: String?
        var Color: String?
    }
    struct Part: Decodable {
        var name: String?
        var color: String?
    }
    /// Of a project, a rundown or one of its items.
    // swift-format-ignore: AlwaysUseLowerCamelCase
    struct Content: Decodable {
        var name: String { Name ?? "" }
        var Name: String?
        var arrChildOrder: [String]?
        // a project
        var idxFPS: Int?
        var arrCamera: [Camera]?
        var arrArrangementPart: [Part]?
        // an item, in milliseconds
        var Number: String?
        var Start: Double?
        var Stop: Double?
        var TCOffset: Double?
    }
    /// One of an item's tracks: a mix, the lyrics, the bars.
    // swift-format-ignore: AlwaysUseLowerCamelCase
    struct Device: Decodable {
        struct Content: Decodable {
            var device: String
            var Name: String?
            var label: String?
            var archived: Int?
            var enabled: Int?
            var tracknumber: Int?
            var autoduration: Bool?
            /// Where a recording is, on the computer that added it.
            var urlFileLocal: String?
            var cues: [Cue]?
        }
        var content: Content
    }
    /// Times are in milliseconds from the start of the item.
    // swift-format-ignore: AlwaysUseLowerCamelCase
    struct Cue: Decodable {
        var id: String
        var enabled: Int?
        var Start: Double?
        var Duration: Double?
        var durationtype: Int?
        var Text: String?
        var color: String?
        // a mix
        var Camera: Int?
        var Command: Int?
        var Dur: Double?
        var ShotNo: String?
        var Comment: String?
        var DirectorNote: String?
        var OperatorNote: String?
        var OperatorNote2: String?
        var OperatorNote3: String?
        // the bars
        var idxSignature: Int?
        var idxPart: Int?
        /// What a bar's called, besides its part.
        var text: String?
        // a recording
        var playbackOffset: Double?
    }
}

extension CuePilot.Entry where Child == CuePilot.Listed {
    /// Any that the order leaves out come last.
    var inOrder: [CuePilot.Listed] {
        let places = Dictionary((entry?.content.arrChildOrder ?? []).enumerated().map { ($1, $0) }) { first, _ in first
        }
        return (arrEntryChildren ?? []).enumerated().sorted {
            (places[$0.element.id] ?? .max, $0.offset) < (places[$1.element.id] ?? .max, $1.offset)
        }.map(\.element)
    }
}

// MARK: - To a track

extension CuePilot {
    /// Its text has anything but letters and numbers as %20 and so on.
    static func plain(_ text: String?) -> String {
        let text = text ?? ""
        return (text.removingPercentEncoding ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func colour(_ text: String?) -> String? {
        guard let text, text.wholeMatch(of: /#[0-9A-Fa-f]{6}/) != nil else { return nil }
        return text.uppercased()
    }

    /// What a camera's called: its own name, or CAM05 as CuePilot's lists have it.
    static func camera(_ number: Int, _ label: String = "") -> String {
        label.isEmpty ? "CAM" + (number < 10 ? "0" : "") + "\(number)" : label
    }

    /// The mixes and notify tracks are lanes, and the parts that the bars are in
    /// are sections.
    static func sheet(_ item: Listed, _ devices: [Device], _ project: Content) -> TrackSheet {
        let about = item.content
        var sheet = TrackSheet(name: plain(about.Name))
        if sheet.name.isEmpty { sheet.name = "Untitled" }
        sheet.source = "cuepilot:\(item.id)"
        let rate: TimecodeRate =
            switch project.idxFPS {
            case 0: .fps24
            case 1: .fps25
            case 2: .fps2997Drop
            default: .fps30
            }
        sheet.rate = rate
        let from = about.Start ?? 0
        let frames = rate == .fps24 ? 24.0 : rate == .fps25 ? 25 : 30

        /// They're whole milliseconds, so one that's on a frame is a little off it.
        func time(_ milliseconds: Double) -> Ticks {
            let frame = (milliseconds - from) / 1000 * frames
            guard rate != .fps2997Drop, abs(frame - frame.rounded()) < 0.02 else {
                return Ticks(seconds: (milliseconds - from) / 1000)
            }
            return Ticks(Int64(frame.rounded()) * rate.ticksPerFrame)
        }
        let stop = about.Stop ?? from
        sheet.length = time(stop)
        if let offset = about.TCOffset, offset > 0 {
            let whole = Int(offset / 1000)
            sheet.start =
                Timecode(
                    hours: whole / 3600 % 24, minutes: whole / 60 % 60, seconds: whole % 60,
                    frames: min(
                        Int((offset.truncatingRemainder(dividingBy: 1000) / 1000 * frames).rounded()), Int(frames) - 1),
                    rate: rate
                )
                .time
        }

        var names: [String: Int] = [:]
        func lane(_ device: Device, _ markers: [TrackSheet.Marker]) -> TrackSheet.Lane {
            let label = plain(device.content.label)
            var name = label.isEmpty ? plain(device.content.Name) : label
            names[name.lowercased(), default: 0] += 1
            if let count = names[name.lowercased()], count > 1 { name += " \(count)" }
            var lane = TrackSheet.Lane(name: name, markers: markers)
            lane.source = "cuepilot:lane:\(name.lowercased())"
            return lane
        }
        let order = ["bars", "vision", "notify", "lyrics"]
        let used = devices.filter { $0.content.archived != 1 && $0.content.enabled != 0 }.compactMap { device in
            order.firstIndex(of: device.content.device).map { ($0, device) }
        }.sorted { ($0.0, $0.1.content.tracknumber ?? 0) < ($1.0, $1.1.content.tracknumber ?? 0) }.map(\.1)
        for device in used {
            let cues = (device.content.cues ?? []).filter { $0.enabled != 0 && ($0.Start ?? -1) >= from }
                .sorted { $0.Start! < $1.Start! }
            func length(_ place: Int, untilNext: Bool) -> Ticks? {
                let start = cues[place].Start!
                let next = place + 1 < cues.count ? cues[place + 1].Start! : stop
                let end = untilNext ? next : start + (cues[place].Duration ?? 0)
                return end > start ? time(end) - time(start) : nil
            }
            switch device.content.device {
            case "bars":
                sheet.tempo = tempo(
                    cues.map { (time($0.Start!).seconds, ($0.idxSignature ?? 3) + 1) },
                    until: cues.last.map { time($0.Start! + ($0.Duration ?? 0)).seconds } ?? 0, frame: 1 / frames)
                sheet.sections = sections(cues, project.arrArrangementPart ?? [], time, until: sheet.length)
            case "vision":
                sheet.lanes.append(
                    lane(
                        device,
                        cues.enumerated().map { place, cue in
                            let number = cue.Camera ?? 0
                            let camera = project.arrCamera.flatMap { $0.indices.contains(number) ? $0[number] : nil }
                            let name = Self.camera(number, plain(camera?.Label))
                            let notes = [
                                cue.Comment, cue.DirectorNote, cue.OperatorNote, cue.OperatorNote2, cue.OperatorNote3,
                            ].map { plain($0) }.filter { !$0.isEmpty }
                            var marker = TrackSheet.Marker(
                                number: plain(cue.ShotNo),
                                name: [name, plain(cue.Text)].filter { !$0.isEmpty }.joined(separator: " - "),
                                note: notes.joined(separator: "\n"), colour: colour(camera?.Color),
                                time: time(cue.Start!),
                                length: length(place, untilNext: device.content.autoduration == true))
                            marker.source = "cuepilot:\(cue.id)"
                            // a mix or a wipe rather than a cut
                            if [1, 2].contains(cue.Command), let long = cue.Dur, long > 0 {
                                marker.fades.fadeIn = Ticks(seconds: long / 1000)
                            }
                            return marker
                        }))
            case "notify":
                sheet.lanes.append(
                    lane(
                        device,
                        cues.enumerated().map { place, cue in
                            // half a second is what one has until it's given a length
                            let isPlain = cue.durationtype == 0 || cue.durationtype != 2 && cue.Duration == 500
                            var marker = TrackSheet.Marker(
                                name: plain(cue.Text), colour: colour(cue.color), time: time(cue.Start!),
                                length: isPlain ? nil : length(place, untilNext: cue.durationtype == 2))
                            marker.source = "cuepilot:\(cue.id)"
                            return marker
                        }))
            default:
                sheet.lyrics += cues.enumerated().compactMap { place, cue in
                    let text = plain(cue.Text)
                    guard !text.isEmpty else { return nil }
                    let start = time(cue.Start!)
                    var line = TrackSheet.Lyric(
                        text, time: start,
                        end: start + (length(place, untilNext: device.content.autoduration == true) ?? Ticks(0)))
                    line.source = "cuepilot:\(cue.id)"
                    return line
                }
            }
        }
        return sheet
    }

    /// Bars that are in the same part, one after another, are one section.
    private static func sections(
        _ bars: [Cue], _ parts: [Part], _ time: (Double) -> Ticks, until end: Ticks
    ) -> [TrackSheet.Section] {
        var sections: [TrackSheet.Section] = []
        var last: Int?
        for bar in bars where bar.idxPart ?? 0 != last || !plain(bar.text).isEmpty {
            let part = bar.idxPart ?? 0
            last = part
            let about = parts.indices.contains(part) ? parts[part] : nil
            // as CuePilot shows them: Verse and 2 are Verse 2
            let kind = plain(about?.name)
            let own = plain(bar.text)
            let isWhole = own.isEmpty || kind == "Other" || own.lowercased().hasPrefix(kind.lowercased())
            let name = own.isEmpty ? kind : isWhole ? own : "\(kind) \(own)"
            // none until the first that's in a part
            if name.isEmpty, sections.isEmpty { continue }
            let start = time(bar.Start!)
            if !sections.isEmpty { sections[sections.count - 1].end = start }
            var section = TrackSheet.Section(name: name, colour: colour(about?.color), time: start, end: end)
            section.source = "cuepilot:\(bar.id)"
            sections.append(section)
        }
        return sections
    }

    /// The fewest tempos that go through bars that start at these times, each
    /// with so many beats. They've been rounded to frames, so each bar looks a
    /// little faster or slower than the last, and a tempo for each would be no
    /// use. One carries on for as long as it's within a frame of them all.
    static func tempo(_ bars: [(start: Double, beats: Int)], until end: Double, frame: Double) -> [Tempo] {
        guard let first = bars.first, end > first.start else { return [] }
        // where each bar starts, and the last ends, in beats and in seconds
        var places: [(beat: Double, time: Double)] = []
        var beat = 0.0
        for bar in bars {
            places.append((beat, bar.start))
            beat += Double(bar.beats)
        }
        places.append((beat, end))

        var tempos: [Tempo] = []
        var (at, start) = (0, first.start)
        var signature: Int?
        while at < bars.count {
            // the fastest and slowest that go through all of them so far
            var (least, most) = (60.0 / 999, 60.0 / 10)
            var last = at
            while last + 1 < places.count, bars[last].beats == bars[at].beats {
                let next = last + 1
                let beats = places[next].beat - places[at].beat
                let (low, high) = (
                    (places[next].time - frame - start) / beats, (places[next].time + frame - start) / beats
                )
                guard max(least, low) <= min(most, high) else { break }
                (least, most) = (max(least, low), min(most, high))
                last = next
            }
            if last == at {
                // no tempo anyone has: leave it to the next bar
                at += 1
                if at < bars.count { start = places[at].time }
                continue
            }
            let length = 60 / round(60 / most, 60 / least)
            let beats = bars[at].beats
            tempos.append(
                Tempo(
                    id: "", time: Ticks(seconds: start), bpm: 60 / length,
                    signature: beats == signature ? nil : .init(beats, 4)))
            signature = beats
            start += (places[last].beat - places[at].beat) * length
            at = last
        }
        return tempos
    }

    /// The plainest number between two: 120 rather than 120.07.
    private static func round(_ low: Double, _ high: Double) -> Double {
        let middle = (low + high) / 2
        for step in [1, 2, 10, 100, 1000.0] {
            let plain = (middle * step).rounded() / step
            if plain >= low, plain <= high { return plain }
        }
        return middle
    }
}

// MARK: - Its table of a mix

extension CuePilot {
    /// The CSV that CuePilot exports of the mix that's chosen, or nil if it's
    /// some other table. It says nothing of the frame rate, so it's the
    /// project's unless there are frames in it that hasn't got.
    static func sheet(shots rows: [[String]], name: String, rate: TimecodeRate) -> TrackSheet? {
        let titles = rows[0]
        guard titles.contains("ItemTime"), titles.contains("Source"), titles.contains("Shot") else { return nil }
        func cells(_ title: String) -> [String] {
            let place = titles.firstIndex(of: title)
            return rows.dropFirst().map { row in
                place.flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespaces) : nil } ?? ""
            }
        }
        let (starts, lengths, codes) = (cells("ItemTime"), cells("Duration"), cells("Timecode"))
        let frames = (starts + lengths + codes).compactMap { $0.split(separator: ":").last.flatMap { Int($0) } }
        let rate = Int64(frames.max() ?? 0) >= rate.nominal ? .fps30 : rate
        /// Hours are left out of some.
        func time(_ text: String) -> Ticks? {
            let parts = text.split(separator: ":").map(String.init)
            guard (2...4).contains(parts.count) else { return nil }
            let whole = Array(repeating: "00", count: 4 - parts.count) + parts
            return Timecode(whole.joined(separator: ":"), rate: rate)?.time
        }

        // the mix is in brackets at the end of the file's name
        let split = name.wholeMatch(of: /(.+?)\s*\(([^()]+)\)/)
        var sheet = TrackSheet(name: split.map { String($0.1) } ?? name)
        sheet.rate = rate
        var lane = TrackSheet.Lane(name: split.map { String($0.2) } ?? "Shots")
        let (cameras, shots) = (cells("Source"), cells("Shot"))
        let (numbers, comments) = (cells("ShotNo"), cells("Comment"))
        let (ways, fades) = (cells("Transition"), cells("TransitionDuration"))
        var skipped = 0
        for place in starts.indices {
            guard let start = time(starts[place]) else {
                skipped += 1
                continue
            }
            var marker = TrackSheet.Marker(
                number: numbers[place],
                name: [cameras[place], shots[place]].filter { !$0.isEmpty }.joined(separator: " - "),
                note: comments[place], time: start, length: time(lengths[place]))
            if ways[place] != "Cut", let fade = time(fades[place]), fade > Ticks(0) { marker.fades.fadeIn = fade }
            if sheet.start == nil, let code = time(codes[place]), code >= start { sheet.start = code - start }
            lane.markers.append(marker)
        }
        guard !lane.markers.isEmpty else { return nil }
        if skipped > 0 {
            sheet.notices.append(
                skipped == 1
                    ? "One shot has no time, so it's left out." : "\(skipped) shots have no time, so they're left out.")
        }
        sheet.lanes = [lane]
        return sheet
    }
}
