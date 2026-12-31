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
    try await demo.flames()
    try await demo.orbit()
    try await demo.curse()
    demo.finish()
    #expect(document.problems.isEmpty)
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
    private func track(
        _ name: String, by artist: String, at code: String, bpm: Double, first: Double, beats: Int = 4, key: String,
        types: [String: String] = [:], _ parts: [Part]
    ) async throws {
        document.offer([folder.appending(path: name)])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        let track = try #require(document.track?.id)
        #expect(document.track?[.name] == name)
        for (stem, type) in types {
            document.setType(document.stemTypes.first { $0.id == type }, of: document.stems.filter { $0.name == stem })
        }
        document.edit(
            "Set up \(name)",
            [
                Change(track).setting(.artist, artist).setting(.startTimecode, code).setting(.key, key),
                Change(new: .tempo).setting(.track, track).setting(.time, Ticks(seconds: first)).setting(.bpm, bpm)
                    .setting(.beats, beats).setting(.unit, 4),
            ])
        document.edit(
            "Add sections",
            parts.map { part in
                Change(new: .section).setting(.track, track).setting(.time, time(part.bar)).setting(.name, part.name)
                    .setting(.colour, Colours.lanes[part.colour % Colours.lanes.count].1)
            })
        let all = try JSONDecoder().decode(
            [String: [[Lyric]]].self, from: Data(contentsOf: folder.appending(path: "lyrics.json")))
        let lines = (all[name] ?? []).map { line in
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
        let point = document.tempo.points[0]
        let beats = Double((bar - 1) * (point.signature?.beats ?? 4)) + beat - 1
        return max(Ticks(0), point.time + Ticks(seconds: beats * 60 / point.bpm))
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
        var (_, changes) = document.changes(
            for: contour.curve(mix: pitch, detail: detail), in: nil, orNew: document.newLane(with: stem, name: called),
            try #require(document.track))
        changes[0] = changes[0].setting(.name, called)
        document.edit("Follow \(name)", changes)
    }

    /// What Markers from Transients does, for the lows of the drums.
    private func kicks(in name: String) async throws {
        let stem = try #require(document.stems.first { $0.name == name })
        document.findTransients(in: [stem], name: name, type: "drums")
        try await wait { document.finding?.isLooking == true }
        let finding = try #require(document.finding)
        finding.part = .low
        finding.lane = nil
        print("\(document.track?[.name] ?? ""): \(finding.times.count) kicks")
        document.useFinding()
        document.chosenMarkers = []
    }

    func flames() async throws {
        try await track(
            "After the Flames", by: "Josh Woodward", at: "01:00:00:00", bpm: 158, first: 0.0393, key: "G",
            [
                .init(bar: 1, name: "Verse 1", colour: 0), .init(bar: 15, name: "Chorus 1", colour: 1),
                .init(bar: 31, name: "Break", colour: 2), .init(bar: 37, name: "Verse 2", colour: 0),
                .init(bar: 51, name: "Chorus 2", colour: 1), .init(bar: 67, name: "Break 2", colour: 2),
                .init(bar: 73, name: "Bridge", colour: 3), .init(bar: 91, name: "Solo", colour: 4),
                .init(bar: 104, name: "Chorus 3", colour: 1), .init(bar: 120, name: "Outro", colour: 5),
            ])
        let cues = lane("Cues", colour: 5)
        mark(
            cues,
            [
                (1, 1, "House out", 0), (7, 1, "Band up", 0), (15, 1, "Chorus look", 0), (31, 1, "Colour change", 0),
                (37, 1, "Verse look", 0), (51, 1, "Chorus look", 0), (73, 1, "Blue wash", 0), (91, 1, "Solo spot", 0),
                (104, 1, "Everything", 0), (120, 1, "Slow fade", 0),
            ])
        try await kicks(in: "Drums")
        try await follow("Vocals", called: "Vocal Level", pitch: 0, detail: 0.35)
        note("Music: After the Flames by Josh Woodward, CC BY 4.0. Split into stems by Markery.")
        note("Guitar solo: who's on the followspot?", bar: 91)
    }

    func orbit() async throws {
        try await track(
            "Orbit", by: "Josh Woodward", at: "01:05:00:00", bpm: 94, first: 1.0731, key: "Eb",
            [
                .init(bar: 1, name: "Intro", colour: 5), .init(bar: 2, name: "Verse 1", colour: 0),
                .init(bar: 10, name: "Refrain 1", colour: 1), .init(bar: 18, name: "Break", colour: 2),
                .init(bar: 20, name: "Verse 2", colour: 0), .init(bar: 28, name: "Refrain 2", colour: 1),
                .init(bar: 37, name: "Verse 3", colour: 0), .init(bar: 45, name: "Refrain 3", colour: 1),
                .init(bar: 53, name: "Outro", colour: 5),
            ])
        mark(
            lane("Cues", colour: 5),
            [
                (1, 1, "One lamp", 0), (10, 1, "Warm up", 0), (20, 1, "Stars", 0), (28, 1, "Warm up", 0),
                (45, 1, "All the lamps", 0), (53, 1, "Back to one", 0),
            ])
        try await follow("Guitar", called: "Guitar Level", pitch: 0, detail: 0.3)
        note("Music: Orbit by Josh Woodward, CC BY 4.0. Split into stems by Markery.")
    }

    func curse() async throws {
        try await track(
            "Curse of the Sun", by: "WangleLine", at: "01:10:00:00", bpm: 190, first: 0, beats: 7, key: "Bb",
            types: ["Lead": "synth", "Blips": "synth", "Pads": "synth", "Riser": "synth", "Textures": "synth"],
            [
                .init(bar: 1, name: "Blips", colour: 5), .init(bar: 9, name: "Piano", colour: 0),
                .init(bar: 25, name: "Lead", colour: 1), .init(bar: 33, name: "Drums", colour: 2),
                .init(bar: 41, name: "Riser", colour: 3), .init(bar: 45, name: "Drop", colour: 4),
                .init(bar: 65, name: "Piano Alone", colour: 0), .init(bar: 93, name: "Outro", colour: 5),
            ])
        mark(
            lane("Cues", colour: 5),
            [
                (1, 1, "Pixels", 0), (9, 1, "Sunrise", 0), (25, 1, "Lasers", 0), (41, 1, "Strobe build", 0),
                (45, 1, "Drop", 0), (65, 1, "Blackout", 0), (93, 1, "Haze", 0),
            ])
        // seven beats as four and three, once, and then as far as the drop goes
        let floor = lane("Floor Lamps", colour: 7, holds: .hits, fades: OwnFades(fadeOut: .beats(0.5)))
        mark(floor, [(45, 1, "", 1), (45, 3, "", 1), (45, 5, "", 0.5), (45, 6, "", 0.5), (45, 7, "", 0.5)])
        if let track = document.track?.id {
            document.edit(
                "Repeat",
                [
                    Change(new: .pattern).setting(.track, track).setting(.lane, floor).setting(.time, time(45))
                        .setting(.length, time(46) - time(45)).setting(.end, time(61))
                ])
        }
        try await follow("Lead", called: "Lead Pitch", pitch: 1, detail: 0.6)
        try await follow("Bass", called: "Bass Level", pitch: 0, detail: 0.4)
        note("Music: Curse of the Sun by WangleLine, CC BY 4.0. Its stems are put together in fewer here.")
        note("7/4: count four and three", bar: 9)
    }

    /// Another list, and the first track in front.
    func finish() {
        let tracks = document.rows(in: document.lists[0]).map(\.track)
        document.addList("Acoustic Set", with: tracks.filter { $0[.name] == "Orbit" })
        document.choose(track: tracks[0])
    }
}
