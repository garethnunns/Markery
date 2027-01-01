import Foundation
import Testing

@testable import MarkeryModel

private func file(_ path: String, video: Bool = false) -> MediaFile {
    MediaFile(url: URL(filePath: path), isVideo: video, length: Ticks(seconds: 200), sampleRate: 48_000, channels: 2)
}

@Test(
    arguments: [
        ("Kick", "kick"), ("01_KICK_IN", "kick"), ("Bass Drum", "kick"), ("Snare Top", "snare"), ("SnrBtm", "snare"),
        ("Claps", "clap"),
        ("HiHat", "hihat"), ("Hi-Hat 2", "hihat"), ("hats", "hihat"), ("Floor Tom", "toms"), ("OH L", "crash"),
        ("Perc 1", "percussion"),
        ("Drum Bus", "drums"), ("Sub 808", "bass"), ("Bass Guitar", "bass"), ("Synth Bass", "synth"),
        ("EGtr-R", "guitar"),
        ("Piano", "keys"), ("LeadVox-L", "vocals"), ("Backing Vocals", "backing-vocals"), ("BVs", "backing-vocals"),
        ("Heavy Bass Song - Kick", "kick"), ("LTC 25fps", "timecode"), ("SMPTE", "timecode"), ("TC", "timecode"),
        ("Full Mix", nil), ("Strings", nil), ("Basset", nil), ("", nil),
    ] as [(String, String?)])
func stemTypesFromNames(name: String, type: String?) {
    #expect(StemType.guess(from: name)?.id == type)
}

@Test func thereIsAlwaysRoomBetween() {
    var places: [String] = []
    for _ in 0..<500 { places.append(Order.between(places.last, nil)) }
    #expect(places == places.sorted() && Set(places).count == 500)
    #expect(places.last!.count < 20)
    // over and over at the front, and in the same gap
    for _ in 0..<200 {
        places.insert(Order.between(nil, places[0]), at: 0)
        places.insert(Order.between(places[250], places[251]), at: 251)
    }
    for _ in 0..<2000 {
        let place = Int.random(in: 1..<places.count)
        places.insert(Order.between(places[place - 1], places[place]), at: place)
    }
    #expect(places == places.sorted() && Set(places).count == places.count)
    #expect(Order.between("5", "5") > "5")
}

@Test func stemsInAFolderAreOneTrack() {
    let plan = ImportPlan(
        files: ["Bass", "Kick", "LTC", "Lead Vox", "Mix"].map {
            file("/Show/02 Paper Lanterns/Stems/Paper Lanterns_\($0).wav")
        })
    #expect(plan.tracks.map(\.name) == ["Paper Lanterns"])
    #expect(plan.tracks[0].stems.map(\.name) == ["Bass", "Kick", "Lead Vox", "LTC", "Mix"])
    #expect(plan.tracks[0].stems.map(\.stemType) == ["bass", "kick", "vocals", "timecode", "main"])
}

@Test func anInstrumentalIsAStem() {
    func plan(_ names: [String]) -> ImportPlan { ImportPlan(files: names.map { file("/Lanterns/\($0).wav") }) }
    let one = plan(["Main", "Vocals", "Instrumental Mix"])
    #expect(one.tracks.map(\.name) == ["Lanterns"])
    #expect(one.tracks[0].stems.map(\.stemType) == [nil, "main", "vocals"])
    // an album with both of each
    #expect(plan(["Amber", "Amber (Instrumental)", "Birch", "Birch (Instrumental)"]).tracks.count == 4)
}

@Test func aFolderOfTracksIsATrackEach() {
    let names = ["10 Bass Culture.mp3", "2. Harbour Lights.wav", "01_Paper_Lanterns.wav", "1979.wav", "24 Hours.mov"]
    let plan = ImportPlan(files: names.map { file("/Set list/\($0)", video: $0.hasSuffix("mov")) })
    #expect(plan.tracks.map(\.name) == ["Paper Lanterns", "Harbour Lights", "10 Bass Culture", "24 Hours", "1979"])
    #expect(plan.tracks.map { $0.stems[0].copies } == [true, true, true, false, true])
}

@Test func anImportIsOneEdit() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    var files: [MediaFile] = []
    for (name, video) in [("One/Kick.wav", false), ("One/TC.wav", false), ("Two.wav", false), ("Show.mov", true)] {
        let url = folder.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(name.utf8).write(to: url)
        files.append(MediaFile(url: url, isVideo: video, length: Ticks(seconds: 5), sampleRate: 48_000, channels: 1))
    }
    let show = try ProjectFile.create(
        at: folder.appending(path: "Show.markery"), name: "Show", person: "ann",
        memory: folder.appending(path: "memory"))
    let list = Change(new: .list).setting(.name, "Set list")
    try show.perform("Add list", [list])

    // stopped half way: nothing is added
    let plan = ImportPlan(files: files)
    #expect(throws: CancellationError.self) {
        try show.perform(plan, into: list.id) { if $0 == 2 { throw CancellationError() } }
    }
    #expect(show.project.all(.track).isEmpty && show.undoLabel == "Add list")

    let edit = try #require(try show.perform(plan, into: list.id))
    #expect(edit.label == "Import 3 tracks")
    let tracks = show.project.all(.item, of: .list, list.id).sorted(by: .order).map { show.project[$0[.track]!]! }
    #expect(tracks.map { $0[.name] } == ["One", "Show", "Two"])
    let stems = show.project.all(.stem, of: .track, tracks[0].id).sorted(by: .order)
    #expect(stems.map { $0[.name] } == ["Kick", "TC"])
    #expect(stems.map { $0[.muted] } == [nil, nil])
    #expect(show.project.all(.stemType).sorted(by: .order).map { $0[.name] } == ["Main", "Kick", "TC"])
    let clip = try #require(show.project.all(.clip, of: .stem, stems[0].id).first)
    #expect(clip[.version] == tracks[0][.version])
    let kick = try #require(show.project[clip[.media]!])
    #expect(kick[.length] == Ticks(seconds: 5) && kick[.path] == nil)
    #expect(try show.check(kick) != .missing)
    let video = try #require(show.project.all(.media).first { $0[.name] == "Show.mov" })
    #expect(video[.path] == "Show.mov" && video[.sha256] == nil)

    // the same files again, into a track that's there: their media isn't added twice
    var again = plan
    again.tracks = [plan.tracks[0]]
    again.tracks[0].existing = tracks[1].id
    #expect(try show.perform(again)?.label == "Add 2 stems")
    #expect(show.project.all(.media).count == 4)
    #expect(
        show.project.all(.stem, of: .track, tracks[1].id).sorted(by: .order).map { $0[.name] } == [
            "Show", "Kick", "TC",
        ])
    again.tracks[0].existing = "nothing"
    #expect(throws: ProjectError.noSuchTrack) { try show.perform(again) }

    try show.undo()
    try show.undo()
    #expect(show.project.all(.track).isEmpty && show.project.all(.media).isEmpty)
    try show.redo()
    #expect(show.project.all(.track).count == 3)
}

@Test func startsAreFilledIn() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let files = try ["One", "Two", "Three"].map { name in
        let url = folder.appending(path: "\(name).wav")
        try Data(name.utf8).write(to: url)
        let hour = Timecode("01:00:00:10", rate: .fps30)!.time
        return MediaFile(
            url: url, isVideo: false, length: Ticks(seconds: 5), sampleRate: 48_000, channels: 1,
            start: name == "One" ? .init(time: hour, rate: .fps30, source: .ltc) : nil)
    }
    let show = try ProjectFile.create(
        at: folder.appending(path: "Show.markery"), name: "Show", person: "ann",
        memory: folder.appending(path: "memory"))
    var plan = ImportPlan(files: files)
    plan.fillStarts(in: show.project)
    #expect(plan.tracks.map(\.name) == ["One", "Three", "Two"] && plan.tracks.map(\.start) == ["01:00:00:10", "", ""])
    #expect(plan.timecode("01:00") == nil)
    plan.tracks[1].start = " 03:00:00:29 "
    try show.perform(plan)
    let starts = show.project.all(.track).sorted(by: .name).map { $0[.startTimecode] }
    #expect(starts == ["01:00:00:10", "03:00:00:29", nil])
    #expect(show.project.all(.project).first?[.frameRate] == .fps30)
    #expect(Set(show.project.all(.stem).map { $0[.stemType] }) == ["main"])

    // a stem for a track that has a mix isn't another, and its start stays
    var more = ImportPlan(files: [files[2]])
    more.tracks[0].existing = show.project.all(.track).first { $0[.name] == "One" }?.id
    more.tracks[0].stems[0].name = "Strings"
    more.tracks[0].match(in: show.project)
    more.fillStarts(in: show.project)
    #expect(more.tracks[0].start == "01:00:00:10")
}

@Test func aPlanCanBeJoinedAndSplit() {
    var plan = ImportPlan(files: ["Lanterns Kick", "Lanterns Strings", "Lanterns Mix"].map { file("/Show/\($0).wav") })
    #expect(plan.tracks.count == 3)
    plan.tracks[0].stems[0].copies = false
    plan.join()
    #expect(plan.tracks.map(\.name) == ["Lanterns Kick"])
    #expect(plan.tracks[0].stems.map(\.name) == ["Kick", "Mix", "Strings"])
    #expect(plan.tracks[0].stems.map(\.stemType) == ["kick", "main", nil])
    #expect(plan.tracks[0].stems.map(\.copies) == [false, true, true])
    plan.split(plan.tracks[0].id)
    #expect(plan.tracks.map(\.name) == ["Lanterns Kick", "Lanterns Mix", "Lanterns Strings"])
    #expect(plan.tracks.map { $0.stems[0].copies } == [false, true, true])
}

@Test func cuesAreNumbered() {
    #expect(CueNumber.fill(["", "", ""]) == ["1", "2", "3"])
    #expect(CueNumber.fill(["1", "", "2", ""]) == ["1", "1.5", "2", "3"])
    #expect(CueNumber.fill(["1", "", "", "2"]) == ["1", "1.3", "1.6", "2"])
    #expect(CueNumber.fill(["1", "", "1.1", "", "9"]) == ["1", "1.05", "1.1", "2", "9"])
    #expect(CueNumber.fill(["", "10", "", "5", ""]) == ["1", "10", "11", "5", "6"])
    #expect(CueNumber.fill(["1A", ""]) == ["1A", "1"])
    #expect(CueNumber.fill(Array(repeating: "", count: 5) + ["0.001"]).last == "0.001")
}

@Test func timecodeIsLeftOutOfAName() {
    func name(_ file: String, _ timecode: [Int] = [2]) -> String {
        ImportPlan.name(
            of: MediaFile(
                url: URL(filePath: "/\(file).wav"), isVideo: false, length: Ticks(seconds: 200), sampleRate: 48_000,
                channels: 2, timecode: timecode))
    }
    #expect(name("Paper Lanterns L, LTC 25 01 R") == "Paper Lanterns")
    #expect(name("Paper Lanterns_v3 (LTC R)") == "Paper Lanterns_v3")
    #expect(name("Paper Lanterns - Left - TC 01.00.00.00") == "Paper Lanterns")
    #expect(name("LTC L Paper Lanterns R") == "LTC L Paper Lanterns R")
    #expect(name("Bass Drum R") == "Bass Drum R" && name("Paper Lanterns LTC", []) == "Paper Lanterns LTC")
}
