import AppKit
import MarkeryAnalysis
import MarkeryModel
import Testing

@testable import Markery

/// Makes the demo project again, such as after a change to the file format. It
/// needs its stems, which aren't in git: `DEMO=<folder>` has one for each track,
/// and lyrics.json. The project is made beside them.
///   DEMO=<folder> scripts/swift test --filter theDemoIsMade
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DEMO"] != nil))
func theDemoIsMade() async throws {
    _ = NSApplication.shared
    let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["DEMO"]))
    let memory = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: memory) }
    let file = try ProjectFile.create(
        at: folder.appending(path: "Markery Demo.markery"), name: "Markery Demo", person: "markery", memory: memory)
    try file.start(as: "Markery")
    let document = Document(file)
    defer { document.close() }
    let demo = Demo(document: document, folder: folder)
    try await demo.twenty()
    try await demo.together()
    try await demo.curse()
    demo.finish()
    #expect(document.problems.isEmpty)
    for track in document.project.all(.track) {
        document.choose(track: track)
        try await wait { document.transport.isLoading }
        let lanes = document.lanes.map { lane in "\(lane.name) \(document.markers.count { $0.lane == lane.id })" }
        print(track[.name] ?? "", lanes, "lyrics \(document.project.all(.lyric, of: .track, track.id).count)")
        print(document.stems.map { "\($0.name) \(($0.trim * 100).rounded() / 100)" })
    }
    for list in document.lists { print(list[.name] ?? "", document.rows(in: list).map { $0.track[.name] ?? "" }) }
    document.choose(track: document.rows(in: document.lists[0])[0].track)
}

@MainActor private struct Demo {
    typealias Document = Markery.Document
    let document: Document
    let folder: URL

    struct Part {
        var bar: Int
        var name: String
        var colour: Int
    }

    /// Imports a folder of stems as a track, with its beat grid and sections.
    /// Its mix is what's heard, as it is after Markery splits one. `short` is a
    /// bar with only that many beats.
    private func track(
        _ name: String, by artist: String, at code: String, bpm: Double, first: Double, beats: Int = 4, key: String,
        from files: String? = nil, short: (bar: Int, beats: Int)? = nil,
        types: [String: String] = [:], _ parts: [Part]
    ) async throws {
        document.offer([folder.appending(path: files ?? name)])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        let track = try #require(document.track?.id)
        for (stem, type) in types {
            document.setType(document.stemTypes.first { $0.id == type }, of: document.stems.filter { $0.name == stem })
        }
        document.edit(
            "Set up \(name)",
            [
                Change(track).setting(.name, name).setting(.artist, artist).setting(.startTimecode, code).setting(
                    .key, key),
                Change(new: .tempo).setting(.track, track).setting(.time, Ticks(seconds: first)).setting(.bpm, bpm)
                    .setting(.beats, beats).setting(.unit, 4),
            ])
        if let short {
            let tempo = document.tempo
            let start = try #require(tempo.seconds(bar: short.bar, beat: 1))
            let ends = [(start, short.beats), (start + Double(short.beats) * 60 / bpm, beats)]
            document.edit(
                "Shorten a bar",
                ends.map { time, beats in
                    Change(new: .tempo).setting(.track, track).setting(.time, Ticks(seconds: time)).setting(.bpm, bpm)
                        .setting(.beats, beats).setting(.unit, 4)
                })
        }
        let (mix, stems) = (document.stems.filter(\.isMain), document.stems.filter { !$0.isMain })
        #expect(mix.count == 1)
        document.edit("Mute the stems", stems.map { Change($0.id).setting(.muted, true) })
        // each as loud as it can be, as they're heard one at a time
        document.normalise(document.stems)
        try await wait { document.isNormalising }
        document.edit(
            "Add sections",
            parts.map { part in
                Change(new: .section).setting(.track, track).setting(.time, time(part.bar)).setting(.name, part.name)
                    .setting(.colour, Colours.lanes[part.colour % Colours.lanes.count].1)
            })
        let all = try JSONDecoder().decode(
            [String: [[Lyric]]].self, from: Data(contentsOf: folder.appending(path: "lyrics.json")))
        let found = try #require(all[files ?? name] ?? (name == "Curse of the Sun" ? [] : nil), "no lyrics")
        let lines = found.map { line in
            Change(new: .lyric).setting(.track, track).setting(.time, Ticks(seconds: line[0].number))
                .setting(.text, line[1].text).setting(.length, Ticks(seconds: line[2].number))
                .setting(.words, line[3].numbers.map { Ticks(seconds: $0) })
        }
        if !lines.isEmpty { document.edit("Add lyrics", lines) }
    }

    /// A line is when, what, how long and when each word is.
    private struct Lyric: Decodable {
        var number = 0.0
        var text = ""
        var numbers: [Double] = []
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let number = try? value.decode(Double.self) {
                self.number = number
            } else if let text = try? value.decode(String.self) {
                self.text = text
            } else {
                numbers = try value.decode([Double].self)
            }
        }
    }

    private func time(_ bar: Int, _ beat: Double = 1) -> Ticks {
        Ticks(seconds: max(0, document.tempo.seconds(bar: bar, beat: beat) ?? 0))
    }

    private func lane(_ name: String, colour: Int, holds: LaneHolds? = nil, fades: OwnFades = .init()) -> String {
        if let there = document.lanes.first(where: { $0.name == name }) { return there.id }
        var (id, changes) = document.newLane(name: name)
        changes[0] = fades.setting(
            changes[0].setting(.colour, Colours.lanes[colour % Colours.lanes.count].1).setting(.holds, holds))
        document.edit("Add \(name)", changes)
        return id
    }

    private func mark(_ lane: String, _ marks: [(bar: Int, beat: Double, name: String, beats: Double)]) {
        guard let track = document.track?.id else { return }
        let beat = 60 / document.tempo.points[0].bpm
        document.edit(
            "Add markers",
            marks.map { mark in
                Change(new: .marker).setting(.track, track).setting(.lane, lane).setting(
                    .time, time(mark.bar, mark.beat)
                )
                .setting(.name, mark.name.isEmpty ? nil : mark.name)
                .setting(.length, mark.beats > 0 ? Ticks(seconds: mark.beats * beat) : nil)
            })
    }

    private func note(_ text: String, bar: Int? = nil) {
        guard let track = document.track?.id else { return }
        document.edit(
            "Add note",
            [Change(new: .note).setting(.track, track).setting(.text, text).setting(.time, bar.map { time($0) })])
    }

    /// What Curve from Volume and Pitch does.
    private func follow(_ name: String, called: String, pitch: Double, detail: Double) async throws {
        let stem = try #require(document.stems.first { $0.name == name })
        let contour = try await Document.contour(of: try #require(stem.part))
        let lane = document.lanes.first { $0.name == called }
        var (_, changes) = document.changes(
            for: contour.curve(mix: pitch, detail: detail), in: lane,
            orNew: document.newLane(with: stem, name: called), try #require(document.track))
        if lane == nil { changes[0] = changes[0].setting(.name, called) }
        document.edit("Follow \(name)", changes)
    }

    /// What Markers from Transients does, into the lane of the same name. With
    /// `fills`, only the second and fourth beats are kept outside those bars.
    private func hits(in name: String, sensitivity: Double = 0.35, fills: [Int]? = nil) async throws {
        let stem = try #require(document.stems.first { $0.name == name })
        document.findTransients(in: [stem], name: name, type: stem.type?.id)
        try await wait { document.finding?.isLooking == true }
        let finding = try #require(document.finding)
        finding.sensitivity = sensitivity
        finding.fading = .none
        finding.lane = document.lanes.first { $0.name == name }?.id
        document.useFinding()
        let new = document.markers.filter { document.chosenMarkers.contains($0.id) }
        document.chosenMarkers = []
        guard let fills else { return }
        var last = -1.0
        let ghosts = new.sorted { $0.time < $1.time }.filter { marker in
            let place = document.tempo.quarters(at: marker.time.seconds)
            let (bar, beat) = (Int(place / 4 + 0.05) + 1, place.truncatingRemainder(dividingBy: 4))
            if !fills.contains(bar), min(abs(beat - 1), abs(beat - 3)) > 0.2 { return true }
            // one drum heard twice
            if place - last < 0.2 { return true }
            last = place
            return false
        }
        document.edit("Leave out the ghost notes", ghosts.map { .remove($0.id) })
    }

    func twenty() async throws {
        try await track(
            "20/20", by: "Josh Woodward", at: "01:00:00:00", bpm: 80, first: 0.1791, key: "C#m", from: "20-20",
            [
                .init(bar: 1, name: "Intro", colour: 5), .init(bar: 2, name: "Verse 1", colour: 0),
                .init(bar: 18, name: "Chorus 1", colour: 1), .init(bar: 23, name: "Verse 2", colour: 0),
                .init(bar: 39, name: "Chorus 2", colour: 1), .init(bar: 43, name: "Instrumental", colour: 4),
                .init(bar: 50, name: "Verse 3", colour: 0), .init(bar: 58, name: "Chorus 3", colour: 1),
                .init(bar: 62, name: "Chorus 4", colour: 1), .init(bar: 68, name: "Outro", colour: 5),
            ])
        mark(
            lane("Creative", colour: 5),
            [
                (1, 1, "Straight in on the fill", 0), (2, 1, "Low and warm", 0), (18, 1, "Open out", 0),
                (23, 1, "Band up", 0), (39, 1, "Wide, with backing vocals", 0), (43, 1, "Colour chase", 0),
                (50, 1, "Down to the singer", 0), (58, 1, "Open out", 0), (62, 1, "Everything", 0),
                (68, 1, "Slow fade", 0),
            ])
        try await hits(in: "Kick")
        try await hits(in: "Snare", sensitivity: 0.5, fills: [1, 17, 22, 38, 49, 57, 61, 67])
        try await follow("Vocals", called: "Vocal Level", pitch: 0, detail: 0.35)
        note(
            "Music: 20/20 by Josh Woodward, CC BY 3.0. Split into stems with Markery's models and its instrumental version."
        )
        note("Toms lead into nearly all the sections: a bump on each?", bar: 17)
    }

    func together() async throws {
        try await track(
            "Together On Our Own", by: "Josh Woodward", at: "01:05:00:00", bpm: 84, first: 0.24, key: "G",
            short: (77, 2),
            [
                .init(bar: 1, name: "Verse 1", colour: 0), .init(bar: 20, name: "Chorus 1", colour: 1),
                .init(bar: 28, name: "Drums In", colour: 2), .init(bar: 30, name: "Verse 2", colour: 0),
                .init(bar: 49, name: "Chorus 2", colour: 1), .init(bar: 57, name: "Bridge", colour: 3),
                .init(bar: 65, name: "Verse 3", colour: 0), .init(bar: 78, name: "Build", colour: 4),
                .init(bar: 85, name: "Chorus 3", colour: 1), .init(bar: 93, name: "Chorus 4", colour: 1),
                .init(bar: 101, name: "Outro", colour: 5),
            ])
        mark(
            lane("Creative", colour: 5),
            [
                (1, 1, "One lamp", 0), (20, 1, "Stars", 0), (28, 1, "Band up", 0), (30, 1, "Amber wash", 0),
                (49, 1, "Stars, wider", 0), (57, 1, "Gold", 0), (65, 1, "Back to one lamp", 0),
                (78, 1, "Full band", 0), (85, 1, "Stars and band", 0), (93, 1, "Everything", 0),
                (101, 1, "Fade to black", 0),
            ])
        try await follow("Vocals", called: "Vocal Level", pitch: 0, detail: 0.35)
        note(
            "Music: Together On Our Own by Josh Woodward, CC BY 3.0. Its vocal is the song less its instrumental version."
        )
        note("A bar of two beats, then the band's back in", bar: 77)
    }

    func curse() async throws {
        try await track(
            "Curse of the Sun", by: "WangleLine", at: "01:10:00:00", bpm: 190, first: 0, beats: 7, key: "Bb",
            types: ["Lead": "synth", "Blips": "synth", "Pads": "synth", "Riser": "synth", "Textures": "synth"],
            [
                .init(bar: 1, name: "Blips", colour: 5), .init(bar: 9, name: "Piano", colour: 0),
                .init(bar: 25, name: "Lead", colour: 1), .init(bar: 33, name: "Drums", colour: 2),
                .init(bar: 41, name: "Riser", colour: 3), .init(bar: 45, name: "Drop", colour: 4),
                .init(bar: 65, name: "Piano Solo", colour: 0), .init(bar: 93, name: "Outro", colour: 5),
            ])
        mark(
            lane("Creative", colour: 5),
            [
                (1, 1, "Pixels", 0), (9, 1, "Sunrise", 0), (25, 1, "Lasers", 0), (41, 1, "Strobe build", 0),
                (45, 1, "Drop", 0), (65, 1, "Blackout", 0), (93, 1, "Haze", 0),
            ])
        // The low drum is on the one, then goes round in sixes over the sevens
        // of the drop. The high one is on the odd beats, then on all of them.
        func hit(_ place: Int, from bar: Int) -> (bar: Int, beat: Double, name: String, beats: Double) {
            (bar + place / 7, Double(place % 7 + 1), "", 0)
        }
        let kick = [0, 14, 28, 42, 49, 56].map { hit($0, from: 33) }
        mark(lane("Kick", colour: 7), kick + stride(from: 0, to: 98, by: 6).map { hit($0, from: 45) })
        let snare = (0..<56).filter { [2, 4, 6].contains($0 % 7) }.map { hit($0, from: 33) }
        mark(lane("Snare", colour: 0), snare + (0..<98).filter { $0 % 6 > 0 }.map { hit($0, from: 45) })
        // one bar of blips, a third of a beat late on the even ones, that goes
        // round until the drop ends
        let blips = lane("Blips", colour: 6, holds: .hits, fades: OwnFades(fadeOut: .beats(0.5)))
        let late = 1 / 3.0
        let beats: [Double] = [1, 2 + late, 3, 4 + late, 5, 6 + late, 7]
        mark(blips, beats.map { (bar: 1, beat: $0, name: "", beats: 0.5) })
        if let track = document.track?.id {
            document.edit(
                "Repeat",
                [
                    Change(new: .pattern).setting(.track, track).setting(.lane, blips).setting(.time, time(1))
                        .setting(.length, time(2) - time(1)).setting(.end, time(60, 5))
                ])
        }
        try await follow("Lead", called: "Lead Pitch", pitch: 1, detail: 0.6)
        try await follow("Bass", called: "Bass Level", pitch: 0, detail: 0.4)
        note("Music: Curse of the Sun by WangleLine, CC BY 4.0. Its stems are put together in fewer here.")
        note("7/4: count four and three", bar: 9)
    }

    /// A list for each artist, and the first track in front.
    func finish() {
        let (list, tracks) = (document.lists[0], document.rows(in: document.lists[0]).map(\.track))
        document.addList("WangleLine", with: tracks.filter { $0[.artist] == "WangleLine" })
        document.edit(
            "Name the lists",
            [Change(list.id).setting(.name, "Josh Woodward")]
                + document.rows(in: list).filter { $0.track[.artist] == "WangleLine" }.map { .remove($0.id) })
        document.choose(track: tracks[0])
    }
}
