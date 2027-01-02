import Foundation
import Testing

@testable import MarkeryModel

/// A folder of its own for a test, deleted after it.
private final class Bench {
    let folder = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString)")
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    var show: URL { folder.appending(path: "Show.markery") }

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func create() throws -> ProjectFile {
        try .create(at: show, name: "Show", person: "ann", memory: memory("ann")) { [unowned self] in clock }
    }
    func open(_ person: String = "ann", at url: URL? = nil) throws -> ProjectFile {
        try ProjectFile(opening: url ?? show, person: person, memory: memory(person)) { [unowned self] in clock }
    }
    func memory(_ person: String) -> URL { folder.appending(path: "computer-\(person)") }
    func histories(at url: URL? = nil) throws -> [URL] {
        try FileManager.default.subpathsOfDirectory(atPath: (url ?? show).path).filter { $0.hasSuffix(".jsonl") }
            .sorted().map { (url ?? show).appending(path: $0) }
    }
    func write(_ text: String, _ name: String) throws -> URL {
        let file = folder.appending(path: name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }
}

private func contents(_ project: Project) -> [String: [String: Value]] {
    var found: [String: [String: Value]] = [:]
    for kind in [Kind.project, .track, .marker, .lane, .media] {
        for item in project.all(kind) { found[item.id] = item.fields.mapValues(\.value).filter { $0.value != .null } }
    }
    return found
}

private func marker(_ id: String, _ time: Int64) -> Change {
    Change(new: .marker, id: id).setting(.time, Ticks(time)).setting(.name, "Hit").setting(.track, "track")
}

@Test func aProjectOpensAsItWasLeft() throws {
    let bench = try Bench()
    let file = try bench.create()
    try file.perform("Add marker", [marker("m", 705_600_001)])
    try file.perform("Set tempo", [Change(new: .tempo, id: "t").setting(.bpm, 120).setting(.ramp, true)])
    try file.perform("Frame rate", [Change(file.id).setting(.frameRate, .fps2997Drop)])
    let again = try bench.open()
    #expect(contents(again.project) == contents(file.project))
    #expect(again.project["m"]?[.time] == Ticks(705_600_001))
    #expect(again.project["t"]?[.bpm] == 120)
    #expect(again.project["t"]?[.ramp] == true)
    #expect(again.project[file.id]?[.frameRate] == .fps2997Drop)
    #expect(again.problems.isEmpty)
    #expect(throws: (any Error).self) { try bench.create() }
}

@Test func historiesMergeTheSameInAnyOrder() throws {
    var edits: [Edit] = []
    for n in 1...300 {
        let writer = ["a", "b", "c"][n % 3]
        // the same few moments, so that writers often tie
        edits.append(
            Edit(
                n: n, at: Stamp(milliseconds: Int64(n / 10), counter: Int64(n % 10 / 3), writer: writer), by: writer,
                label: "",
                set: [
                    Change(
                        "\(n % 7)",
                        ["kind": .string("marker"), "name": .int(Int64(n)), "removed": .bool(n % 11 == 0)])
                ]))
    }
    var first = Project()
    for edit in edits { first.apply(edit) }
    for _ in 0..<20 {
        var other = Project()
        for edit in edits.shuffled() + edits.prefix(50) { other.apply(edit) }
        #expect(contents(other) == contents(first))
    }
}

@Test func twoPeopleChangeDifferentFieldsOfAMarker() throws {
    let bench = try Bench()
    let ann = try bench.create()
    try ann.perform("Add", [marker("m", 1)])
    let ben = try bench.open("ben")
    try ann.perform("Rename", [Change("m").setting(.name, "Drop")])
    try ben.perform("Move", [Change("m").setting(.time, Ticks(2))])
    let changes = (ann.refresh(), ben.refresh(), ann.refresh())
    #expect(changes == (true, true, false))
    for file in [ann, ben] {
        #expect(file.project["m"]?[.name] == "Drop")
        #expect(file.project["m"]?[.time] == Ticks(2))
    }
    #expect(try bench.histories().count == 2)
}

@Test func undoAndRedo() throws {
    let bench = try Bench()
    let file = try bench.create()
    #expect(file.undoLabel == nil)
    try file.perform("Add", [marker("m", 1)])
    try file.perform("Move", [Change("m").setting(.time, Ticks(2))])
    try file.perform("Move again", [Change("m").setting(.time, Ticks(3)).setting(.note, "late")])
    #expect(try file.perform("Nothing", [Change("m").setting(.time, Ticks(3))]) == nil)
    #expect(file.undoLabel == "Move again")
    let undone = try file.undo()
    #expect(undone?.undoes?.n == 4)
    #expect(file.project["m"]?[.note] == nil)
    try file.undo()
    #expect(file.project["m"]?[.time] == Ticks(1))
    try file.undo()
    #expect(file.project.all(.marker).isEmpty)
    #expect(try file.undo() == nil)
    #expect(file.redoLabel == "Add")
    for _ in 0..<3 { try file.redo() }
    #expect(file.project.all(.marker).first?[.time] == Ticks(3))
    #expect(file.project["m"]?[.note] == "late")
    #expect(try file.redo() == nil)
    try file.undo()
    try file.perform("Colour", [Change("m").setting(.colour, "#FF0000")])
    #expect(file.redoLabel == nil)
    #expect(contents(try bench.open().project) == contents(file.project))
}

@Test func undoLeavesWhatSomebodyElseHasChanged() throws {
    let bench = try Bench()
    let ann = try bench.create()
    try ann.perform("Add", [marker("m", 1)])
    try ann.perform("Change", [Change("m").setting(.time, Ticks(2)).setting(.name, "Ann's")])
    let ben = try bench.open("ben")
    try ben.perform("Rename", [Change("m").setting(.name, "Ben's")])
    ann.refresh()
    try ann.undo()
    #expect(ann.project["m"]?[.time] == Ticks(1))
    #expect(ann.project["m"]?[.name] == "Ben's")
}

@Test func anEditIsNeverEarlierThanOneSeen() throws {
    let bench = try Bench()
    let ann = try bench.create()
    bench.clock += 3600
    try ann.perform("Add", [marker("m", 1)])
    bench.clock -= 7200  // Ben's clock is slow
    let ben = try bench.open("ben")
    try ben.perform("Move", [Change("m").setting(.time, Ticks(2))])
    ann.refresh()
    #expect(ann.project["m"]?[.time] == Ticks(2))
}

@Test func aHistoryCutShortStillOpensAndCatchesUp() throws {
    let bench = try Bench()
    let file = try bench.create()
    try file.perform("One", [marker("a", 1)])
    try file.perform("Two", [marker("b", 2)])
    let history = try #require(bench.histories().first)
    let whole = try Data(contentsOf: history)
    // all the places it could be cut
    for length in stride(from: 0, to: whole.count, by: 7) {
        try whole.prefix(length).write(to: history)
        let ben = try bench.open("ben")
        let isWhole = length == 0 || whole[length - 1] == UInt8(ascii: "\n")
        #expect(ben.problems.isEmpty == isWhole)
        try whole.write(to: history)
        ben.refresh()
        #expect(contents(ben.project) == contents(file.project))
        #expect(ben.problems.isEmpty)
    }
}

@Test func whatsMissingIsShownAndNothingIsRemoved() throws {
    let bench = try Bench()
    let file = try bench.create()
    for n in 1...4 { try file.perform("Add", [marker("\(n)", Int64(n))]) }
    let history = try #require(bench.histories().first)
    var lines = try String(contentsOf: history, encoding: .utf8).split(
        separator: "\n", omittingEmptySubsequences: false)
    lines[2] = "{\"n\": oops"
    try Data(lines.joined(separator: "\n").utf8).write(to: history)
    let ben = try bench.open("ben")
    #expect(ben.project.all(.marker).count == 3)
    let writer = history.deletingLastPathComponent().lastPathComponent
    #expect(
        ben.problems == [
            .missingEdits(writer: writer, count: 1), .unreadableLine(file: "\(writer)/0001.jsonl", line: 3),
        ])
}

@Test func aSyncServicesSecondCopyCountsOnce() throws {
    let bench = try Bench()
    let file = try bench.create()
    try file.perform("One", [marker("a", 1)])
    let history = try #require(bench.histories().first)
    let copy = history.deletingLastPathComponent().appending(path: "0001 (Ann's conflicted copy).jsonl")
    try FileManager.default.copyItem(at: history, to: copy)
    try file.perform("Two", [marker("b", 2)])
    let ben = try bench.open("ben")
    #expect(contents(ben.project) == contents(file.project))
    #expect(ben.problems.isEmpty)
}

@Test func aWriterCarriesOnOnlyItsOwnHistory() throws {
    let bench = try Bench()
    let first = try bench.create()
    try first.perform("One", [marker("a", 1)])
    let backup = bench.folder.appending(path: "Backup.markery")
    try FileManager.default.copyItem(at: bench.show, to: backup)
    first.close()

    let second = try bench.open()
    try second.perform("Two", [marker("b", 2)])
    #expect(try bench.histories().count == 1)
    // open twice at once: the note is taken, so it's somebody new
    let third = try bench.open()
    try third.perform("Three", [marker("c", 3)])
    #expect(try bench.histories().count == 2)
    second.refresh()
    second.close()

    // the backup ends earlier than we left it
    let restored = try bench.open(at: backup)
    try restored.perform("Other", [marker("d", 4)])
    #expect(try bench.histories(at: backup).count == 2)
    #expect(restored.problems.isEmpty)
}

@Test func aWriteThatFailsChangesNothing() throws {
    let bench = try Bench()
    let file = try bench.create()
    try file.perform("One", [marker("a", 1)])
    let before = contents(file.project)
    // somebody else has written in our file
    let history = try #require(bench.histories().first)
    try (Data(contentsOf: history) + Data("half a li".utf8)).write(to: history)
    #expect(throws: (any Error).self) { try file.perform("Two", [marker("b", 2)]) }
    #expect(contents(file.project) == before)
    #expect(file.undoLabel == "One")
    // and it carries on, as another writer
    try file.perform("Two", [marker("b", 2)])
    #expect(contents(try bench.open("ben").project) == contents(file.project))

    // a drive that's gone isn't made again
    let away = bench.folder.appending(path: "Away.markery")
    try FileManager.default.moveItem(at: bench.show, to: away)
    #expect(throws: (any Error).self) { try file.perform("Three", [marker("c", 3)]) }
    #expect(!FileManager.default.fileExists(atPath: bench.show.path))
    #expect(throws: (any Error).self) { try file.perform("Too big", [Change("a").setting(.gain, .infinity)]) }
}

@Test func aNewerFormatOpensToLookAt() throws {
    let bench = try Bench()
    let file = try bench.create()
    try Data("{\"format\": 99, \"id\": \"\(file.id)\"}".utf8).write(to: bench.show.appending(path: "project.json"))
    let newer = try bench.open()
    #expect(newer.project.all(.project).count == 1)
    #expect(throws: ProjectError.readOnly) { try newer.perform("One", [marker("a", 1)]) }
    #expect(throws: ProjectError.notAProject) { try bench.open(at: bench.folder) }
}

@Test func mediaIsCopiedOrLinked() throws {
    let bench = try Bench()
    let file = try bench.create()
    let kick = try bench.write("kick", "Stems/Kick.WAV")
    let bass = try bench.write("bass", "Stems/Bass.wav")
    let copied = try file.copyMedia(kick, for: MediaTrack(name: "20/20", isShow: false))
    let linked = try file.linkMedia(bass)
    try file.perform("Add stems", [copied, linked])
    let media = { (change: Change) in file.project[change.id]! }
    #expect(media(copied)[.name] == "Kick.WAV")
    #expect(media(linked)[.path] == "Stems/Bass.wav")
    let place = "Audio/20-20/20-20 - Kick \(media(copied)[.sha256]!.prefix(8)).wav"
    #expect(media(copied)[.file] == place)
    #expect(try file.copyMedia(kick).fields["file"] == copied.fields["file"], "it's only stored once")

    try FileManager.default.removeItem(at: kick)
    #expect(try file.check(media(copied)) == .found(bench.show.appending(path: "media/\(place)")))
    #expect(try file.check(media(linked)) == .found(bass.standardizedFileURL))
    try Data("bash".utf8).write(to: bass)  // as long as it was
    #expect(try file.check(media(linked)) == .changed(bass.standardizedFileURL))
    try Data("longer".utf8).write(to: bass)
    #expect(file.find(media(linked)) == .changed(bass.standardizedFileURL))
    #expect(throws: ProjectError.mediaIsMissing) { try file.collect(media(linked)) }
    try FileManager.default.removeItem(at: bass)
    #expect(file.find(media(linked)) == .missing)
    _ = try bench.write("bass", "Stems/Bass.wav")
    try file.perform("Collect", [file.collect(media(linked))])
    try FileManager.default.removeItem(at: bass)
    #expect(try file.check(media(linked)) == .found(bench.show.appending(path: "media/\(media(linked)[.file]!)")))
}

@Test func copiesAreNamedForPeople() {
    let (path, hash) = (ProjectFile.path, "1eca9f2352604394")
    #expect(
        path("Kick.WAV", hash, MediaTrack(name: "Paper Lanterns", isShow: false))
            == "Audio/Paper Lanterns/Paper Lanterns - Kick 1eca9f23.wav")
    #expect(
        path("paper lanterns (Snare).flac", hash, MediaTrack(name: "Paper Lanterns", isShow: false))
            == "Audio/Paper Lanterns/paper lanterns (Snare) 1eca9f23.flac", "it says already")
    #expect(
        path("Film.mov", hash, MediaTrack(name: "...", isShow: false)) == "Video/Untitled/Untitled - Film 1eca9f23.mov")
    #expect(
        path("Desk: L/R?", hash, MediaTrack(name: "Night One", isShow: true))
            == "Show Records/Night One/Night One - Desk- L-R- 1eca9f23")
    #expect(path("Kick.wav", hash, nil) == "Audio/Kick 1eca9f23.wav")
    let long = path(String(repeating: "é", count: 300) + ".wav", hash, nil)
    #expect(long.utf8.count < 200 && long.hasSuffix(" 1eca9f23.wav"))
}

@Test func aRecordingOfAWholeShowIsLinkedAtOnce() throws {
    let bench = try Bench()
    let file = try bench.create()
    // 300 GB, nearly all of it a hole that takes no room on the disk
    let show = try bench.write("start", "Show.mov")
    let handle = try FileHandle(forWritingTo: show)
    try handle.truncate(atOffset: 300_000_000_000)
    var linked: Change?
    let taken = try ContinuousClock().measure { linked = try file.linkMedia(show) }
    #expect(taken < .seconds(2))
    let recording = try #require(linked)
    // two tracks, each a part of it
    try file.perform(
        "Add recording",
        [recording]
            + [("a", 60), ("b", 3600)].map { id, seconds in
                Change(new: .clip, id: id).setting(.media, recording.id).setting(.time, Ticks(0))
                    .setting(.mediaStart, Ticks(seconds: Double(seconds))).setting(.length, Ticks(seconds: 240))
            })
    #expect(file.project.all(.clip, of: .media, recording.id).count == 2)
    let media = try #require(file.project[recording.id])
    #expect(try file.check(media) == .found(show.standardizedFileURL))
    try handle.seek(toOffset: 299_999_999_990)
    try handle.write(contentsOf: Data("end".utf8))
    try handle.close()
    #expect(try file.check(media) == .changed(show.standardizedFileURL))
}

@Test func anOlderFormatIsntOpened() throws {
    let bench = try Bench()
    _ = try bench.create()
    let about = bench.show.appending(path: "project.json")
    let now = try String(contentsOf: about, encoding: .utf8)
    try Data(now.replacing("\"format\":\(ProjectFile.format)", with: "\"format\":1").utf8).write(to: about)
    #expect(throws: ProjectError.tooOld) { try bench.open() }
}

@Test func aProjectFromTheDocsOpens() throws {
    // Made by hand, from docs/format.md. Opened from a copy, as a fixture never changes.
    let fixture = URL(filePath: #filePath).appending(path: "../../../../../fixtures/format-3/Show.markery")
        .standardizedFileURL
    let bench = try Bench()
    try FileManager.default.copyItem(at: fixture, to: bench.show)
    let file = try bench.open()
    #expect(file.problems.isEmpty)
    let track = try #require(file.project.all(.track).first { $0[.show] != true })
    #expect(track[.name] == "Paper Lanterns")
    #expect(track[.startTimecode] == "01:00:00:00")
    #expect(file.project.all(.project).first?[.frameRate] == .fps25)
    let markers = file.project.all(.marker, of: .track, track.id).sorted(by: .time)
    #expect(markers.map { $0[.name] } == ["Intro", "Drop"])
    #expect(markers.map { $0[.time] } == [Ticks(0), Ticks(7_408_800_000)])
    #expect(file.project.all(.lane).sorted(by: .order).first?[.sends] == "osc /cue/{number}/start")
    #expect(markers.map { $0[.sends] } == ["note 1 60 127", nil])
    let fades = OwnFades(try #require(file.project.all(.lane).sorted(by: .order).first))
    #expect(fades.at(nil) == Fades(fadeIn: Ticks(seconds: 0.1), fadeOut: Ticks(seconds: 0.5), isLinear: true))
    #expect(
        OwnFades(markers[0]).over(fades).at(nil)
            == Fades(fadeIn: Ticks(seconds: 0.1), fadeOut: Ticks(0), isLinear: false))
    #expect(OwnFades(markers[1]) == OwnFades(fadeOut: .beats(0.5)))
    let lyric = file.project.all(.lyric, of: .track, track.id).first
    #expect(lyric?[.text] == "Paper lanterns" && lyric?[.words] == [Ticks(0), Ticks(seconds: 1)])
    // a newer Markery's field and kind are kept
    #expect(markers.first?.fields["shimmer"]?.value == .array([.int(1), .double(2.5), .null]))
    #expect(file.project["00000000-0000-4000-8000-000000000009"]?.kind == nil)
    #expect(file.project["00000000-0000-4000-8000-000000000009"]?[.name] == "Unknown")
    #expect(file.project.all(.media).first { $0[.sha256] != nil }.map(file.find) == .missing)
    let faders = file.project.all(.lane).filter { $0[.holds] == .curve }
    #expect(faders.map { $0[.name] } == ["Kick Curve"] && faders[0][.sends] == "osc /fader/1 {value}")
    let curve = file.project.curve(of: faders[0].id, in: track.id)
    #expect(curve.points.map(\.value) == [0.25, 1, 0.5])
    // (0.25 + 3 * 0.75 + 3 * 1 + 1) / 8, then straight to the last
    #expect(abs(curve.value(at: 0.5)! - 0.8125) < 1e-6 && abs(curve.value(at: 1.5)! - 0.75) < 1e-6)
    let version = try #require(file.project.versions(of: track.id).last)
    let (show, section) = try #require(file.project.show(of: version.id))
    #expect(show[.name] == "Night One" && section[.plays] == track.id)
    // a hundred seconds into the file, which starts ten into the show
    #expect(
        file.project.shift(from: version.id, to: show) == Ticks(seconds: 110) && section[.time] == Ticks(seconds: 110))
    let clip = try #require(file.project.all(.clip, of: .version, version.id).first)
    #expect(clip[.fileChannels] == [3] && clip[.trim] == 0.5 && file.project.end(of: clip) == Ticks(seconds: 200))
    try file.perform("Move", [Change(markers[1].id).setting(.time, Ticks(1))])
    #expect(contents(try bench.open("ben").project) == contents(file.project))
}

@Test func aLongHistoryOpensQuickly() throws {
    let bench = try Bench()
    let file = try bench.create()
    let clock = ContinuousClock()
    let write = try clock.measure {
        for n in 0..<20_000 { try file.perform("Move marker", [marker("\(n % 4000)", Int64(n))]) }
    }
    var again: ProjectFile?
    let open = try clock.measure { again = try bench.open("ben") }
    #expect(again?.project.all(.marker).count == 4000)
    #expect(try bench.histories().count > 1)
    #expect(open < .seconds(20))  // generous, for a debug build under a sanitiser
    print("20,000 edits: written in \(write), opened in \(open)")
}

@Test func aProjectCanGoBack() throws {
    let bench = try Bench()
    let file = try bench.create()
    try file.perform(
        "Add song", [Change(new: .track, id: "track").setting(.name, "One"), Change(new: .lane, id: "lane")])
    let first = try #require(try file.perform("Add marker", [marker("a", 1).setting(.lane, "lane")]))
    let moved = try #require(try file.perform("Move", [Change("a").setting(.time, Ticks(2)).setting(.name, "Big")]))
    try file.perform("Add marker", [marker("b", 3), Change(new: .media, id: "f"), Change(new: .person, id: "bob")])
    try file.perform("Rename", [Change("a").setting(.name, "Bigger")])
    try file.perform("Tidy", [.remove("lane"), Change("track").setting(.name, "Two")])
    let last = contents(file.project)
    #expect(
        file.edits.map(\.label) == ["New project", "Add song", "Add marker", "Move", "Add marker", "Rename", "Tidy"])
    #expect(file.project(before: moved)["a"]?[.time] == Ticks(1) && file.project(after: moved)["b"] == nil)

    // only what nobody has changed since is undone
    #expect(file.canUndo(moved))
    try file.undo(moved)
    #expect(file.project["a"]?[.time] == Ticks(1) && file.project["a"]?[.name] == "Bigger")
    #expect(!file.canUndo(moved))
    // the same as any other undo: it can be redone, and what's left is next
    #expect(file.redoLabel == "Move" && file.undoLabel == "Tidy")
    let undone = try #require(file.edits.last)
    #expect(undone.undoes == moved.reference && undone.label == "Move")
    try file.undo(undone)
    #expect(contents(file.project) == last && file.undoLabel == "Move" && file.redoLabel == nil)

    // one track, with the lane its markers were in
    try file.goBack(to: first, track: "track")
    #expect(file.project["a"]?[.name] == "Hit" && file.project["b"]?.isRemoved == true)
    #expect(file.project["lane"]?.isRemoved == false && file.project["track"]?[.name] == "One")
    try file.undo()
    #expect(contents(file.project) == last)

    try file.goBack(to: file.edits[0])
    #expect(file.project.all(.track).isEmpty && file.project.all(.marker).isEmpty)
    #expect(file.project.all(.media).count == 1 && file.project.all(.person).count == 1, "nobody's file is lost")
    let count = file.edits.count
    #expect(try file.goBack(to: file.edits[0]) == nil && file.edits.count == count)
    try file.undo()
    #expect(contents(file.project) == last)
    #expect(try bench.open().edits == file.edits)
}
