import Foundation
import Testing

@testable import MarkeryModel

/// Two projects in a folder of their own, deleted after the test.
private final class Bench {
    let folder = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func create(_ name: String, in place: String = "") throws -> ProjectFile {
        let there = folder.appending(path: place)
        try FileManager.default.createDirectory(at: there, withIntermediateDirectories: true)
        return try .create(
            at: there.appending(path: "\(name).markery"), name: name, person: "ann",
            memory: folder.appending(path: "memory"))
    }
    func audio(_ name: String, _ text: String) throws -> URL {
        let file = folder.appending(path: name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }
}

/// A track with two versions, a copied stem and a linked one, and one of each
/// of everything else.
private func fill(_ file: ProjectFile, _ bench: Bench) throws {
    let copied = try file.copyMedia(try bench.audio("kick.wav", "kick")).setting(.length, Ticks(seconds: 60))
    let linked = try file.linkMedia(try bench.audio("Stems/riser.wav", "riser"))
    let gone = try bench.audio("Stems/gone.wav", "gone")
    let missing = try file.linkMedia(gone)
    try FileManager.default.removeItem(at: gone)
    var changes = [
        copied, linked, missing,
        Change(file.id).setting(.frameRate, .fps30),
        Change(new: .list, id: "set").setting(.name, "Set").setting(.order, "1"),
        Change(new: .item, id: "row").setting(.list, "set").setting(.track, "track").setting(.order, "1"),
        Change(new: .stemType, id: "kick").setting(.name, "Kick"),
        Change(new: .stemType, id: "own-type").setting(.name, "Riser"),
        Change(new: .lane, id: "lane-kick").setting(.name, "Kick").setting(.stemType, "kick").setting(.order, "1")
            .setting(.fadeOut, .beats(0.5)),
        Change(new: .lane, id: "lane-lx").setting(.name, "Lighting").setting(.order, "2").setting(.below, "own-type"),
        Change(new: .lane, id: "lane-spare").setting(.name, "Spare").setting(.order, "3"),
        Change(new: .track, id: "track").setting(.name, "Paper Lanterns").setting(.startTimecode, "01:00:00:15")
            .setting(.version, "v2"),
        Change(new: .version, id: "v1").setting(.track, "track").setting(.name, "1").setting(.order, "1"),
        Change(new: .version, id: "v2").setting(.track, "track").setting(.name, "2").setting(.order, "2"),
        Change(new: .stem, id: "t1").setting(.track, "track").setting(.name, "Kick").setting(.stemType, "kick")
            .setting(.order, "1"),
        Change(new: .stem, id: "t2").setting(.track, "track").setting(.name, "Riser").setting(.stemType, "own-type")
            .setting(.order, "2"),
        Change(new: .stem, id: "t3").setting(.track, "track").setting(.name, "Gone").setting(.order, "3"),
        Change(new: .marker, id: "m1").setting(.track, "track").setting(.lane, "lane-kick").setting(.time, Ticks(100)),
        Change(new: .marker, id: "m2").setting(.track, "track").setting(.lane, "lane-lx").setting(.time, Ticks(200))
            .setting(.name, "Blackout"),
        Change(new: .section, id: "s1").setting(.track, "track").setting(.time, Ticks(0)).setting(.name, "Intro"),
        Change(new: .tempo, id: "b1").setting(.track, "track").setting(.time, Ticks(0)).setting(.bpm, 128),
        Change(new: .lyric, id: "l1").setting(.track, "track").setting(.time, Ticks(300)).setting(.text, "La la"),
        Change(new: .note, id: "n1").setting(.track, "track").setting(.text, "Check the end"),
    ]
    for (place, clip) in [("v1", copied), ("v2", copied), ("v2", linked), ("v2", missing)].enumerated() {
        let stem = [copied.id: "t1", linked.id: "t2", missing.id: "t3"][clip.1.id]!
        changes.append(
            Change(new: .clip, id: "c\(place)").setting(.version, clip.0).setting(.stem, stem)
                .setting(.media, clip.1.id).setting(.time, Ticks(0)))
    }
    // something from a newer version
    changes[changes.firstIndex { $0.id == "m2" }!].fields["sparkle"] = .string("lots")
    try file.perform("Fill", changes)
}

private let allLanes: Set = ["lane-kick", "lane-lx"]

@Test func aTrackComesWithAllItHas() throws {
    let bench = try Bench()
    let other = try bench.create("Old show")
    try fill(other, bench)
    let file = try bench.create("New show", in: "Elsewhere")
    try file.perform("Lane", [Change(new: .lane, id: "mine").setting(.name, "kick").setting(.order, "1")])
    let before = other.edits.count
    var steps: [Int] = []
    let edit = try file.perform(Taking(tracks: [.init("track")], lanes: allLanes), from: other) { steps.append($0) }
    #expect(edit?.label == "Import Paper Lanterns from Old show" && steps == [0, 1, 2, 3])
    #expect(other.edits.count == before)

    let project = file.project
    let track = try #require(project.all(.track).first)
    #expect(track.id != "track" && track[.startTimecode] == "01:00:00:15")
    #expect(project.all(.project)[0][.frameRate] == .fps30, "as it had none")
    let versions = project.versions(of: track.id)
    #expect(versions.map { $0[.name] } == ["1", "2"] && track[.version] == versions[1].id)
    #expect(versions.map { project.all(.clip, of: .version, $0.id).count } == [1, 3])

    let stems = project.all(.stem, of: .track, track.id).sorted(by: .order)
    #expect(stems.map { $0[.name] } == ["Kick", "Riser", "Gone"])
    #expect(project.all(.stemType).count == 2 && stems[0][.stemType] == "kick")
    let found = stems.map { stem in
        file.find(project[project.all(.clip, of: .stem, stem.id)[0][.media]!]!)
    }
    guard case .found(let kick) = found[0], case .found(let riser) = found[1] else {
        Issue.record("they're both there")
        return
    }
    #expect(kick.path.hasPrefix(file.url.path) && !riser.path.contains(".markery"))
    #expect(
        kick.path.contains("/media/Audio/Paper Lanterns/Paper Lanterns - kick "), "named after the track it came with")
    #expect(found[2] == .missing, "still missing, and not left out")
    let link = project.all(.media).first { $0[.name] == "gone.wav" }?[.path]
    #expect(link == "../Stems/gone.wav", "from where this project is")

    // the lane with that name is used, and the other comes
    #expect(Set(project.all(.lane).map(\.id)) == ["mine", "lane-lx"])
    #expect(project["lane-lx"]?[.below] == "own-type" && project["lane-lx"]![.order]! > "1")
    let markers = project.all(.marker, of: .track, track.id).sorted(by: .time)
    #expect(markers.map { $0[.lane] } == ["mine", "lane-lx"])
    #expect(markers[1].fields["sparkle"]?.value == .string("lots"))
    for kind in [Kind.section, .tempo, .lyric, .note] { #expect(project.all(kind, of: .track, track.id).count == 1) }

    try file.undo()
    #expect(file.project.all(.track).isEmpty && file.project.all(.lane).map(\.id) == ["mine"], "one step")
}

@Test func aTrackCanComeTwice() throws {
    let bench = try Bench()
    let other = try bench.create("Old")
    try fill(other, bench)
    let file = try bench.create("New")
    let wanted = Taking(tracks: [.init("track")], lanes: allLanes)
    try file.perform(wanted, from: other)
    try file.perform(wanted, from: other)
    let project = file.project
    #expect(project.all(.track).count == 2 && project.all(.marker).count == 4)
    // missing files can't be told apart from here, but the rest are used again
    #expect(project.all(.media).filter { $0[.name] != "gone.wav" }.count == 2 && project.all(.lane).count == 2)
}

@Test func partsGoInATrackThatsThere() throws {
    let bench = try Bench()
    let other = try bench.create("Old")
    try fill(other, bench)
    let file = try bench.create("New")
    let id = "here"
    try file.perform(
        "Song",
        [
            Change(file.id).setting(.frameRate, .fps25),
            Change(new: .lane, id: "k").setting(.name, "Kick").setting(.order, "1"),
            Change(new: .lane, id: "v").setting(.name, "Video").setting(.order, "2"),
            Change(new: .track, id: id).setting(.name, "Lanterns").setting(.startTimecode, "02:00:00:00"),
            Change(new: .marker, id: "own1").setting(.track, id).setting(.lane, "k").setting(.time, Ticks(100)),
            Change(new: .marker, id: "own2").setting(.track, id).setting(.lane, "k").setting(.time, .init(seconds: 9)),
            Change(new: .marker, id: "own3").setting(.track, id).setting(.lane, "v").setting(.time, .init(seconds: 9)),
            Change(new: .tempo, id: "old").setting(.track, id).setting(.time, Ticks(0)).setting(.bpm, 90),
        ])
    func markers() -> [String] { file.project.all(.marker, of: .track, id).map(\.id) }
    var wanted = Taking(tracks: [.init("track", into: id)], parts: [.stems, .markers, .tempo], lanes: ["lane-kick"])
    try file.perform(wanted, from: other)
    #expect(Set(markers()) == ["own1", "own2", "own3"], "the one there already isn't added again")
    #expect(file.project.all(.tempo, of: .track, id).map { $0[.bpm] } == [128], "a song has one grid")
    #expect(
        file.project.all(.section).isEmpty && file.project.all(.stem).isEmpty && file.project.all(.track).count == 1)
    #expect(file.project[id]?[.startTimecode] == "02:00:00:00")

    wanted.replaces = true
    try file.perform(wanted, from: other)
    #expect(markers().count == 2 && markers().contains("own3"), "only what's in the lanes that were chosen goes")
}

@Test func onlyWhatsAskedForComes() throws {
    let bench = try Bench()
    let other = try bench.create("Old")
    try fill(other, bench)
    let file = try bench.create("New")
    try file.perform("Rate", [Change(file.id).setting(.frameRate, .fps25)])
    // lanes alone
    try file.perform(Taking(tracks: [], lanes: ["lane-lx", "lane-spare"]), from: other)
    #expect(file.project.all(.lane).sorted(by: .order).map { $0[.name] } == ["Lighting", "Spare"])
    #expect(file.project.all(.track).isEmpty && file.undoLabel == "Import lanes from Old")

    // a track with no stems still has a version to put some in
    try file.perform(Taking(tracks: [.init("track")], parts: [.sections]), from: other)
    let track = file.project.all(.track)[0]
    #expect(file.project.versions(of: track.id).map(\.id) == [track[.version]])
    #expect(
        file.project.all(.media).isEmpty && file.project.all(.marker).isEmpty && file.project.all(.section).count == 1)
    #expect(track[.startTimecode] == "01:00:00:13", "the same moment, to the nearest frame, at this project's rate")
    #expect(throws: ProjectError.noSuchTrack) { try file.perform(Taking(tracks: [.init("nope")]), from: other) }
}

@Test func aShowKeepsItsTracks() throws {
    let bench = try Bench()
    let other = try bench.create("Old")
    try fill(other, bench)
    try other.perform(
        "Show",
        [
            Change(new: .track, id: "show").setting(.name, "Friday").setting(.show, true).setting(.version, "sv"),
            Change(new: .version, id: "sv").setting(.track, "show").setting(.name, "1"),
            Change(new: .section, id: "part").setting(.track, "show").setting(.time, Ticks(5)).setting(.plays, "track")
                .setting(.version, "v1"),
        ])
    let file = try bench.create("New")
    // before the track it plays
    try file.perform(Taking(tracks: [.init("show"), .init("track")]), from: other)
    let track = try #require(file.project.all(.track).first { $0[.name] == "Paper Lanterns" })
    let part = try #require(file.project.all(.section).first { $0[.plays] != nil })
    #expect(part[.plays] == track.id && part[.version] == file.project.versions(of: track.id)[0].id)

    let alone = try bench.create("Alone")
    try alone.perform(Taking(tracks: [.init("show")]), from: other)
    #expect(alone.project.all(.section).map { $0[.plays] } == [nil] && alone.project.all(.section)[0][.version] == nil)
}

@Test func patternsComeWithTheirMarkers() throws {
    let bench = try Bench()
    let (theirs, ours) = (try bench.create("Theirs"), try bench.create("Ours"))
    try fill(theirs, bench)
    let second = Ticks(seconds: 1)
    let first = Pattern(id: "p1", lane: "lane-kick", time: Ticks(0), length: second, end: Ticks(seconds: 3))
    // before the one it plays, so it's not only by luck that it's known
    let again = Pattern(
        id: "p2", lane: "lane-kick", time: Ticks(seconds: 5), length: second, end: Ticks(seconds: 6), plays: "p1")
    try theirs.perform(
        "Repeat",
        [again, first].map { $0.setting(Change(new: .pattern, id: $0.id).setting(.track, "track")) }
            + [Change("lane-kick").setting(.holds, .hits)])
    // a marker lane here, until patterns are put in it
    try ours.perform("Lane", [Change(new: .lane, id: "mine").setting(.name, "kick").setting(.order, "1")])
    let wanted = Taking(tracks: [.init("track")], lanes: allLanes)
    for time in 1...2 {
        try ours.perform(wanted, from: theirs)
        let tracks = ours.project.all(.track)
        #expect(tracks.count == time)
        for track in tracks {
            let patterns = Patterns(of: track.id, in: ours.project, TempoMap())
            #expect(patterns.all.count == 2 && patterns.all[1].plays == patterns.all[0].id)
            #expect(ours.project.played(in: track.id).count == 5, "two and three repeats")
        }
    }
    #expect(ours.project["mine"]?[.holds] == .hits)
}
