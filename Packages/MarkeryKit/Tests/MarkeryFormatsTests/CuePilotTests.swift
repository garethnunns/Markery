import Foundation
import MarkeryModel
import Testing

@testable import MarkeryFormats

private func seconds(_ value: Double) -> Ticks { Ticks(seconds: value) }

/// What CuePilot answers with, made up.
private let about = """
    {"Name": "A%20Show", "idxFPS": 3, "arrChildOrder": [],
     "arrCamera": [{"Label": "", "Color": "#323232"}, {"Label": "", "Color": "#e5484d"}, {"Label": "Jib", "Color": "red"}],
     "arrArrangementPart": [{"name": "", "color": "#333333"}, {"name": "Verse", "color": "#8e4ec6"},
                            {"name": "Pre%20Chorus", "color": "#46a758"}]}
    """
private let item = """
    {"id": "song", "content": {"Name": "Paper%20Lanterns", "Number": "1", "Start": 0, "Stop": 12000, "TCOffset": 3900500}}
    """
private let devices = """
    [{"content": {"device": "notify", "Name": "Notify", "label": "", "tracknumber": 1, "cues": [
       {"id": "n2", "Start": 6000, "Duration": 2000, "durationtype": 1, "Text": "Steadi%20on", "color": "#46a758"},
       {"id": "n1", "Start": 1000, "Duration": 500, "durationtype": 1, "Text": "Go", "color": "nothing"}]}},
     {"content": {"device": "vision", "Name": "Vision", "label": "ME2", "tracknumber": 2, "autoduration": true, "cues": []}},
     {"content": {"device": "vision", "Name": "Vision", "label": "ME1", "tracknumber": 1, "autoduration": true, "cues": [
       {"id": "v1", "Start": 0, "Duration": 1, "Camera": 1, "Command": 0, "Dur": 1000, "Text": "Wide%20%26%20slow", "Comment": "Wait%20for%20her"},
       {"id": "v2", "Start": 1967, "Duration": 1, "Camera": 2, "Command": 1, "Dur": 333, "Text": "", "OperatorNote": "Low"},
       {"id": "v3", "Start": 3000, "Duration": 1, "Camera": 1, "enabled": 0, "Text": "Off"}]}},
     {"content": {"device": "vision", "Name": "Vision", "label": "Old", "archived": 1, "cues": [{"id": "x", "Start": 0}]}},
     {"content": {"device": "lyrics", "Name": "Lyrics", "cues": [
       {"id": "l1", "Start": 4000, "Duration": 1500, "Text": "Hang%20them%20high"}, {"id": "l2", "Start": 6000, "Text": "%20"}]}},
     {"content": {"device": "media", "Name": "Media", "cues": [{"id": "m", "Start": 0, "Duration": null}]}},
     {"content": {"device": "bars", "Name": "Bars", "cues": [
       {"id": "b1", "Start": 0, "Duration": 2000, "idxSignature": 3, "idxPart": 0},
       {"id": "b2", "Start": 2000, "Duration": 2000, "idxSignature": 3, "idxPart": 1},
       {"id": "b3", "Start": 4000, "Duration": 2000, "idxSignature": 3, "idxPart": 1},
       {"id": "b4", "Start": 6000, "Duration": 1500, "idxSignature": 2, "idxPart": 2},
       {"id": "b5", "Start": 7500, "Duration": 2000, "idxSignature": 3, "idxPart": 0}]}}]
    """

private func read<T: Decodable>(_ text: String) throws -> T { try JSONDecoder().decode(T.self, from: Data(text.utf8)) }
private func sheet(_ devices: String = devices) throws -> TrackSheet {
    CuePilot.sheet(try read(item), try read(devices), try read(about))
}

@Test func cuePilotItemsAreTracks() throws {
    let sheet = try sheet()
    #expect(sheet.name == "Paper Lanterns")
    #expect(sheet.source == "cuepilot:song")
    #expect(sheet.length == seconds(12))
    #expect(Timecode(at: sheet.start!, rate: .fps30).description == "01:05:00:15")
    #expect(sheet.lanes.map(\.name) == ["ME1", "ME2", "Notify"])

    let shots = sheet.lanes[0].markers
    #expect(shots.map(\.name) == ["CAM01 - Wide & slow", "Jib"])
    #expect(shots.map(\.note) == ["Wait for her", "Low"])
    #expect(shots.map(\.colour) == ["#E5484D", nil])
    // 59 frames, which is 1,966.67 ms
    #expect(shots.map(\.time) == [Ticks(0), Ticks(59 * TimecodeRate.fps30.ticksPerFrame)])
    // on until the next, and the last until the end
    #expect(shots.map { $0.time + $0.length! } == [shots[1].time, seconds(12)])
    #expect(shots.map(\.fades.fadeIn) == [nil, seconds(0.333)])

    let notes = sheet.lanes[2].markers
    #expect(notes.map(\.name) == ["Go", "Steadi on"])
    #expect(notes.map(\.length) == [nil, seconds(2)])
    #expect(notes.map(\.colour) == [nil, "#46A758"])
    #expect(sheet.lyrics.map(\.text) == ["Hang them high"])
    #expect(sheet.lyrics.map(\.end) == [seconds(5.5)])
}

@Test func cuePilotPartsAreSections() throws {
    let sections = try sheet().sections
    #expect(sections.map(\.name) == ["Verse", "Pre Chorus", ""])
    #expect(sections.map(\.time) == [seconds(2), seconds(6), seconds(7.5)])
    #expect(sections.map(\.end) == [seconds(6), seconds(7.5), seconds(12)])
}

@Test func cuePilotBarsAreTempos() throws {
    let tempo = try sheet().tempo
    #expect(tempo.map(\.bpm) == [120, 120, 120])
    #expect(tempo.map(\.signature) == [.init(4, 4), .init(3, 4), .init(4, 4)])
    #expect(tempo.map(\.time) == [Ticks(0), seconds(6), seconds(7.5)])
}

/// Bars that are rounded to frames are one tempo, and a real change is another.
@Test func cuePilotTempoIgnoresRounding() {
    func rounded(_ time: Double) -> Double { (time * 30).rounded() / 30 }
    let (slow, fast) = (240 / 111.0, 240 / 128.0)
    let starts = (0..<40).map { 1.5 + Double($0) * slow } + (0..<40).map { 1.5 + 40 * slow + Double($0) * fast }
    let end = rounded(1.5 + 40 * slow + 40 * fast)
    let tempo = CuePilot.tempo(starts.map { (rounded($0), 4) }, until: end, frame: 1 / 30.0)
    #expect(tempo.map { $0.bpm.rounded() } == [111, 128])
    let grid = TempoMap(tempo)
    for (bar, start) in starts.enumerated() {
        #expect(abs(grid.seconds(bar: bar + 1, beat: 1)! - start) < 0.05)
    }
    #expect(CuePilot.tempo([], until: 4, frame: 1 / 30.0).isEmpty)
    // one with no length has no tempo
    #expect(CuePilot.tempo([(0, 4), (0, 4), (2, 4)], until: 4, frame: 1 / 30.0).map(\.bpm) == [120])
}

@Test func cuePilotAgainUpdatesWhatItBrought() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = try ProjectFile.create(
        at: folder.appending(path: "A.markery"), name: "A", person: "ann", memory: folder.appending(path: "memory"))
    var first = try sheet()
    first.list = .init(source: "cuepilot:day1", name: "Day 1")
    try file.perform(ImportPlan(sheet: first, files: [], into: nil))
    var project: Project { file.project }
    let track = try #require(project.all(.track).first)
    #expect(track[.source] == "cuepilot:song")
    #expect(project.all(.list).map { $0[.name] } == ["Day 1"])
    #expect(project.all(.item).count == 1)
    #expect(Set(project.all(.lane).map { $0[.name] }) == ["ME1", "Notify"])
    func marker(_ source: String) -> Item? { project.all(.marker).first { $0[.source] == "cuepilot:\(source)" } }

    // numbered and given a note here, a lane renamed, and a marker of its own
    let (wide, jib) = (try #require(marker("v1")), try #require(marker("v2")))
    let lane = try #require(wide[.lane])
    try file.perform(
        "Edit",
        [
            Change(wide.id).setting(.number, "7"), Change(lane).setting(.name, "Cameras"),
            Change(new: .marker).setting(.track, track.id).setting(.lane, lane).setting(.time, seconds(9))
                .setting(.name, "Mine"),
        ])
    // there, one has moved, one has gone and one's new
    var text = devices.replacing("\"Start\": 0, \"Duration\": 1, \"Camera\": 1", with: "\"Start\": 1000, \"Camera\": 1")
    text = text.replacing("\"id\": \"v2\"", with: "\"id\": \"v9\"")
    var second = try sheet(text)
    second.list = first.list
    try file.perform(ImportPlan(sheet: second, files: [], into: track))

    #expect(project.all(.track).count == 1 && project.all(.list).count == 1 && project.all(.item).count == 1)
    #expect(project.all(.lane).count == 2)
    #expect(marker("v1")?.id == wide.id && marker("v1")?[.time] == seconds(1) && marker("v1")?[.number] == "7")
    #expect(project[jib.id]?.isRemoved == true && marker("v9")?[.lane] == lane)
    #expect(project.all(.marker).contains { $0[.name] == "Mine" })
    #expect(project.all(.section).count == 3 && project.all(.lyric).count == 1)
    // and a third time there's nothing to change
    var lanes: [String: String] = [:]
    let more = second.changes(
        for: track.id, in: project, taking: [.markers, .sections, .lyrics], replacing: false, lanes: &lanes)
    #expect(more.isEmpty)
}

@Test func cuePilotTablesAreAMix() throws {
    let text = """
        Number,ItemTime,Timecode,Duration,Source,Transition,TransitionDuration,ShotNo,Shot,Comment
        "1","00:00:00","01:05:00:00","00:00:51:29","CAM05","Cut","00:00:00:00","","Wide, slow","Wait"
        "2","00:51:29","01:05:51:29","00:00:07:23","CAM22","Mix","00:00:00:10","4","",""
        "3","","","","CAM01","Cut","","","",""
        """
    let sheet = try TrackSheet(csv: text, name: "Paper Lanterns (ME2)", rate: .fps25)
    #expect(sheet.name == "Paper Lanterns" && sheet.rate == .fps30)
    #expect(sheet.lanes.map(\.name) == ["ME2"])
    #expect(sheet.start == seconds(3900) && !sheet.countsTimecode)
    let shots = sheet.lanes[0].markers
    #expect(shots.map(\.name) == ["CAM05 - Wide, slow", "CAM22"])
    #expect(shots.map(\.time) == [Ticks(0), Ticks(1559 * TimecodeRate.fps30.ticksPerFrame)])
    #expect(shots.map(\.number) == ["", "4"] && shots[0].note == "Wait")
    #expect(shots[1].fades.fadeIn == Ticks(10 * TimecodeRate.fps30.ticksPerFrame))
    #expect(sheet.notices.count == 1)
}

@Test func cuePilotAddresses() throws {
    for good in ["10.0.0.5", "10.0.0.5:3000", "http://10.0.0.5:3000/cueapp/index.html", "desk.local"] {
        #expect(throws: Never.self) { try CuePilot(address: good) }
    }
    for bad in ["", "  ", "http://"] { #expect(throws: CuePilot.Failure.self) { try CuePilot(address: bad) } }
}

// MARK: - Its own files

@Test func cuePilotFilesAreReadAsTheServerIs() throws {
    func entry(_ id: String, _ category: String, _ content: String, deleted: Int = 0) throws -> [String: Any] {
        ["id": id, "category": category, "content": content, "deleted": deleted, "localcontent": "{}"]
    }
    let all = try #require(try JSONSerialization.jsonObject(with: Data(devices.utf8)) as? [[String: Any]])
    let song = """
        {"Name": "Paper%20Lanterns", "Number": "1", "Start": 0, "Stop": 12000, "TCOffset": 3900500}
        """
    let media = """
        {"device": "media", "Name": "x", "label": "Main", "urlFileLocal": "%2FMusic%2FMain.wav", "cues": [
          {"id": "m", "Start": 1000, "Duration": 5000, "playbackOffset": 250}]}
        """
    var entries = [
        try entry("/P/", "project", about.replacing("\"arrChildOrder\": []", with: "\"arrChildOrder\": [\"/P/R/\"]")),
        try entry("/P/R/", "rundown", "{\"Name\": \"Day%201\", \"arrChildOrder\": [\"/P/R/I/\"]}"),
        try entry("/P/R/I/", "item", song), try entry("/P/R/J/", "item", song, deleted: 1),
        try entry("/P/R/I/M/", "track", media),
    ]
    for (place, one) in all.enumerated() {
        let content = try JSONSerialization.data(withJSONObject: try #require(one["content"]))
        entries.append(try entry("/P/R/I/\(place)/", "track", String(decoding: content, as: UTF8.self)))
    }
    let file = try JSONSerialization.data(withJSONObject: ["Entries": entries])
    let show = try CuePilot.read(file) { $0.path == "/Music/Main.wav" }
    #expect(show.name == "A Show" && show.rundowns.map(\.name) == ["Day 1"])
    var made = try #require(show.rundowns.first?.tracks.first)
    #expect(show.rundowns[0].tracks.count == 1 && made.source == "cuepilot:/P/R/I/")
    let stem = try #require(made.stems.first)
    #expect(stem.name == "Main" && stem.time == seconds(1) && stem.mediaStart == seconds(0.25))
    (made.stems, made.list, made.source) = ([], nil, "cuepilot:song")
    #expect(made == (try sheet()))
    #expect(try CuePilot.read(file) { _ in false }.rundowns[0].tracks[0].stems.isEmpty)

    for other in ["FILE \"a.wav\" WAVE", "{}", "{\"Entries\": []}"] {
        #expect(throws: FormatError.self) { try CuePilot.read(Data(other.utf8)) }
    }
}

@Test func tracksGoToCuePilotAndBack() throws {
    var sheet = TrackSheet(name: "Où & why")
    (sheet.id, sheet.rate, sheet.length) = ("one", .fps25, seconds(20))
    sheet.start = Timecode("01:02:03:04", rate: .fps25)?.time
    sheet.tempo = [
        Tempo(id: "a", time: seconds(1), bpm: 120), Tempo(id: "b", time: seconds(9), bpm: 90, signature: .init(3, 4)),
    ]
    sheet.sections = [
        .init(name: "Verse 1", time: seconds(1), end: seconds(5)),
        .init(name: "Verse 2", time: seconds(5), end: seconds(9)),
        .init(name: "Chorus", time: seconds(9), end: seconds(20)),
    ]
    var wide = TrackSheet.Marker(number: "1", name: "CAM 3 - Wide", note: "Wait", time: seconds(1))
    wide.fades.fadeIn = seconds(0.4)
    sheet.lanes = [
        .init(name: "Cameras", markers: [wide, .init(name: "CAM12", time: seconds(4))]),
        .init(
            name: "Lighting",
            markers: [
                .init(number: "5", name: "Go", colour: "#46A758", time: seconds(2)),
                .init(name: "Hold", time: seconds(3), length: seconds(2)),
            ]),
        .init(name: "Empty"),
    ]
    sheet.lyrics = [.init("Hang them high", time: seconds(2), end: seconds(4))]
    let file = try sheet.cuePilot()
    let show = try CuePilot.read(file)
    let back = try #require(show.rundowns.first?.tracks.first)
    #expect(back.name == sheet.name && back.start == sheet.start && back.length == sheet.length && back.rate == .fps25)
    #expect(back.tempo.map { $0.bpm.rounded() } == [120, 90] && back.tempo.map { $0.signature?.beats } == [4, 3])
    #expect(back.sections.map(\.name) == ["Verse 1", "Verse 2", "Chorus"])
    #expect(back.sections.map(\.time) == sheet.sections.map(\.time))
    #expect(back.lanes.map(\.name) == ["Cameras", "Lighting"])
    let shots = back.lanes[0].markers
    #expect(shots.map(\.name) == ["CAM03 - Wide", "CAM12"] && shots.map(\.time) == [seconds(1), seconds(4)])
    #expect(shots[0].number == "1" && shots[0].note == "Wait" && shots[0].fades.fadeIn == seconds(0.4))
    #expect(back.lanes[1].markers.map(\.name) == ["5 Go", "Hold"])
    #expect(back.lanes[1].markers.map(\.length) == [nil, seconds(2)])
    #expect(back.lyrics.map(\.text) == ["Hang them high"] && back.lyrics.map(\.end) == [seconds(4)])

    // the same things have the same ids each time, and no two share one
    func ids(_ file: Data) throws -> [String] {
        let text = String(decoding: file, as: UTF8.self)
        return text.matches(of: /\\"id\\":\\"([0-9A-Z]{5})\\"/).map { String($0.1) }
    }
    let all = try ids(file)
    #expect(all.count > 8 && Set(all).count == all.count)
    #expect(try ids(sheet.cuePilot(at: .distantPast)) == all)
}

@Test func rundownsGoToCuePilotInOneFile() throws {
    func track(_ id: String, _ rate: TimecodeRate) -> TrackSheet {
        var sheet = TrackSheet(name: "Song \(id)")
        (sheet.id, sheet.rate, sheet.length) = (id, rate, seconds(10))
        sheet.lanes = [.init(name: "Lighting", markers: [.init(name: "Go", time: seconds(2))])]
        return sheet
    }
    let (one, two, three) = (track("1", .fps30), track("2", .fps30), track("3", .fps25))
    // the second is in both
    let file = try CuePilot.write(
        [.init(id: "a", name: "Day 1", tracks: [two, one]), .init(id: "b", name: "Day 2", tracks: [two, three])],
        called: "A Show")
    let show = try CuePilot.read(file)
    #expect(show.name == "A Show" && show.rundowns.map(\.name) == ["Day 1", "Day 2"])
    #expect(show.rundowns.map { $0.tracks.map(\.name) } == [["Song 2", "Song 1"], ["Song 2", "Song 3"]])
    let tracks = show.rundowns.flatMap(\.tracks)
    #expect(Set(tracks.map(\.source)).count == 4 && tracks.allSatisfy { $0.rate == .fps30 && $0.markerCount == 1 })

    // it says what it's all of: the project, a rundown or a track
    func whole(_ rundowns: [[TrackSheet]]) throws -> Int {
        let file = try CuePilot.write(
            rundowns.enumerated().map { .init(id: "\($0)", name: "", tracks: $1) }, called: "")
        let json = try #require(try JSONSerialization.jsonObject(with: file) as? [String: Any])
        return try #require(json["EntryId"] as? String).split(separator: "/").count
    }
    #expect(try [whole([[one], [two]]), whole([[one, two]]), whole([[one]])] == [1, 2, 3])
}

@Test func withoutBarsSectionsAreCues() throws {
    var sheet = TrackSheet(name: "Plain")
    (sheet.length, sheet.sections) = (seconds(10), [.init(name: "Intro", time: seconds(0), end: seconds(4))])
    let back = try #require(try CuePilot.read(try sheet.cuePilot()).rundowns.first?.tracks.first)
    #expect(back.start == nil && back.tempo.isEmpty && back.sections.isEmpty)
    #expect(back.lanes.map(\.name) == ["Sections"] && back.lanes[0].markers.map(\.length) == [seconds(4)])
    #expect(CuePilot.rest(of: "Verse 2", 2) == "2" && CuePilot.rest(of: "Pre-Chorus 2", 3) == "2")
    #expect(CuePilot.rest(of: "Chorus", 4).isEmpty && CuePilot.rest(of: "Drum break", 17) == "Drum break")
    #expect(CuePilot.part("Pre-Chorus 2") == 3 && CuePilot.part("Drum break") == 17)
    #expect(CuePilot.shot("Camera 4")?.camera == 4 && CuePilot.shot("Cameo") == nil && CuePilot.shot("CAM 99") == nil)
}
