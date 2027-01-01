import Foundation
import Testing

@testable import MarkeryFormats
@testable import MarkeryModel

/// A track here and a project in Reaper, made up, that are synced with each
/// other. Reaper's side does what the lines of the script say.
private struct Pair {
    var project = Project()
    var open = Reaper.Open(
        path: "/Show.rpp", start: 0, length: 600, lanes: [.init(name: "", usual: 1), .init(name: "", usual: 2)],
        marks: [])
    var synced: Reaper.Synced?
    var place = 100.0
    var leaving: Set<String> = []
    private var count = 0
    private var edits = 0

    init() {
        edit([
            Change(new: .project, id: "about"), Change(new: .track, id: "track").setting(.name, "Made Up"),
            Change(new: .lane, id: "kick").setting(.name, "Kick").setting(.order, "a").setting(.colour, "#FF0000"),
            Change(new: .lane, id: "cues").setting(.name, "Cues").setting(.order, "b").setting(.colour, "#00FF00"),
            section("intro", 0, "Intro"), section("verse", 10, "Verse"),
            marker("k1", "kick", 1), marker("k2", "kick", 2), marker("c1", "cues", 2, "Blackout"),
        ])
    }

    mutating func edit(_ changes: [Change]) {
        edits += 1
        let at = Stamp(milliseconds: Int64(edits), counter: 0, writer: "")
        project.apply(Edit(n: edits, at: at, by: "", label: "", undoes: nil, set: changes))
    }

    var sheet: TrackSheet {
        TrackSheet(project["track"]!, in: project, length: Ticks(seconds: 30)) { _ in nil }
    }
    var plan: Reaper.Plan { Reaper.plan(sheet, leaving: leaving, in: open, at: place, since: synced) }
    var said: [String] {
        plan.differences.map {
            "\($0.lane): \($0.title) \($0.what) \($0.kind) in \($0.from), \($0.markery ?? "-"), \($0.there ?? "-")"
        }
    }

    mutating func sync(_ ways: [String: Difference.Way] = [:]) throws {
        let now = plan
        edit(Reaper.bring(now, ways, into: "track", in: project))
        let left = plan
        for line in Reaper.lines(left, Difference.ways(for: left.differences, after: now.differences, ways)) {
            try run(line)
        }
        synced = Reaper.synced(plan, since: synced, at: .now)
        // it's kept as text
        #expect(Reaper.Synced(text: synced?.text) == synced)
    }

    private mutating func run(_ line: String) throws {
        let (what, rest) = (line.prefix { $0 != "(" }, line.drop { $0 != "(" }.dropFirst().dropLast())
        let plain = rest.replacing(/colour\((\d+), (\d+), (\d+)\)/) { match in
            String(format: "#%02X%02X%02X", Int(match.1)!, Int(match.2)!, Int(match.3)!)
        }
        let words = plain.components(separatedBy: ", ").map { $0.replacing("\"", with: "") }
        func place(_ id: String) throws -> Int { try #require(open.marks.firstIndex { $0.id == id }) }
        func colour(_ word: String) -> String? { word == "0" ? nil : word }
        switch what {
        case "lane":
            #expect(Int(words[0]) == open.lanes.count)
            open.lanes.append(.init(name: words[1], usual: 0))
        case "add":
            count += 1
            open.marks.append(
                .init(
                    id: "{\(count)}", name: words[3], time: Double(words[1])!,
                    end: words[0] == "true" ? Double(words[2]) : nil, colour: colour(words[5]), lane: Int(words[6])!))
        case "remove": open.marks.remove(at: try place(words[0]))
        case "move":
            let at = try place(words[0])
            open.marks[at].time = Double(words[1])!
            if open.marks[at].end != nil { open.marks[at].end = Double(words[2])! }
        case "name": open.marks[try place(words[0])].name = words[1]
        case "set" where words[1] == "I_CUSTOMCOLOR": open.marks[try place(words[0])].colour = colour(words[2])
        case "set": open.marks[try place(words[0])].lane = Int(words[2])!
        default: Issue.record("\(line)")
        }
    }

    func at(_ name: String) -> Int { open.marks.firstIndex { $0.name == name }! }
}

private func marker(_ id: String, _ lane: String, _ time: Double, _ name: String? = nil) -> Change {
    Change(new: .marker, id: id).setting(.track, "track").setting(.lane, lane).setting(.time, Ticks(seconds: time))
        .setting(.name, name)
}
private func section(_ id: String, _ time: Double, _ name: String) -> Change {
    Change(new: .section, id: id).setting(.track, "track").setting(.time, Ticks(seconds: time)).setting(.name, name)
        .setting(.colour, "#0000FF")
}

@Test func aTrackGoesToAnOpenReaperProject() throws {
    var pair = Pair()
    #expect(pair.plan.differences.count == 5 && pair.plan.differences.allSatisfy { $0.way == .send })
    try pair.sync()
    #expect(pair.plan.differences.isEmpty, "\(pair.said)")
    // regions go where Reaper puts new ones, and each lane has its own
    #expect(pair.open.lanes.map(\.name) == ["", "", "Kick", "Cues"])
    #expect(pair.open.marks.map(\.lane) == [0, 0, 2, 2, 3])
    #expect(pair.open.marks.map(\.time) == [100, 110, 101, 102, 102])
    #expect(pair.open.marks[0].end == 110 && pair.open.marks[1].end == 130 && pair.open.marks[2].end == nil)
    #expect(pair.open.marks[4].colour == "#00FF00")
}

@Test func eachSideOfReaperSendsWhatItChanged() throws {
    var pair = Pair()
    try pair.sync()
    pair.edit([
        Change("k1").setting(.time, Ticks(seconds: 1.5)), marker("k3", "kick", 3), .remove("k2"),
        Change("c1").setting(.name, "Lights out"),
    ])
    pair.open.marks[pair.at("Blackout")].time = 104
    pair.open.marks[pair.at("Verse")].name = "Verse 1"
    pair.open.marks.append(.init(id: "{new}", name: "Haze", time: 105, colour: "#123456", lane: 3))
    #expect(
        pair.said == [
            "Sections: Verse text changed in there, Verse, Verse 1",
            "Kick: Marker time changed in markery, 0:01.50, 0:01.00",
            "Kick: Marker event new in markery, 0:03.00, -",
            "Cues: Lights out time changed in there, 0:02.00, 0:04.00",
            "Cues: Lights out text changed in markery, Lights out, Blackout",
            "Kick: Marker event deleted in markery, -, 0:02.00",
            "Cues: Haze event new in there, -, 0:05.00",
        ])
    try pair.sync()
    #expect(pair.plan.differences.isEmpty, "\(pair.said)")
    #expect(pair.project["verse"]?[.name] == "Verse 1" && pair.project["c1"]?[.time] == Ticks(seconds: 4))
    let haze = pair.project.all(.marker).first { $0[.name] == "Haze" }
    #expect(haze?[.lane] == "cues" && haze?[.colour] == "#123456" && haze?[.time] == Ticks(seconds: 5))
    #expect(pair.open.marks.filter { $0.lane == 2 }.map(\.time).sorted() == [101.5, 103])
    #expect(pair.open.marks[pair.at("Lights out")].time == 104)
}

@Test func whatBothChangedWaitsToBeChosen() throws {
    var pair = Pair()
    try pair.sync()
    pair.edit([Change("c1").setting(.time, Ticks(seconds: 6))])
    pair.open.marks[pair.at("Blackout")].time = 107
    for _ in 0..<2 {
        #expect(pair.plan.differences.map(\.from) == [.both] && pair.plan.differences.first?.way == .leave)
        try pair.sync()
    }
    try pair.sync([pair.plan.differences[0].id: .bring])
    #expect(pair.plan.differences.isEmpty && pair.project["c1"]?[.time] == Ticks(seconds: 7))
}

@Test func whatIsDeletedInReaperGoes() throws {
    var pair = Pair()
    try pair.sync()
    pair.open.marks.remove(at: pair.at("Blackout"))
    #expect(pair.plan.differences.map(\.kind) == [.deleted] && pair.plan.differences[0].way == .bring)
    // left, it's asked again, and can be put back
    try pair.sync(["c1": .leave])
    #expect(pair.plan.differences.map(\.from) == [.there])
    try pair.sync(["c1": .send])
    #expect(pair.plan.differences.isEmpty && pair.open.marks.contains { $0.name == "Blackout" })
    pair.open.marks.remove(at: pair.at("Blackout"))
    try pair.sync()
    #expect(pair.project["c1"]?.isRemoved == true && pair.plan.differences.isEmpty)
}

@Test func aSectionThatMovesTakesTheEndOfTheLast() throws {
    var pair = Pair()
    try pair.sync()
    // only its start, as dragging its edge does
    pair.open.marks[pair.at("Verse")].time = 112
    try pair.sync()
    #expect(pair.project["verse"]?[.time] == Ticks(seconds: 12))
    #expect(pair.open.marks[pair.at("Intro")].end == 112 && pair.open.marks[pair.at("Verse")].end == 130)
    #expect(pair.plan.differences.isEmpty, "\(pair.said)")
    // a gap between them is Reaper's own business
    pair.open.marks[pair.at("Intro")].end = 108
    #expect(pair.plan.differences.isEmpty, "\(pair.said)")
}

@Test func theRestOfAProjectInReaperIsLeftAlone() throws {
    var pair = Pair()
    pair.open.marks = [
        .init(id: "{before}", name: "Another", time: 50, lane: 1),
        .init(id: "{after}", name: "Another", time: 200, lane: 1),
        .init(id: "{same}", name: "Blackout", time: 102, lane: 1),
    ]
    pair.leaving = ["kick"]
    // one in another lane with the same name and time is the same one
    #expect(pair.plan.differences.map(\.what) == [.event, .event, .home])
    try pair.sync(["c1 lane": .send])
    #expect(pair.open.marks[2].lane == 2 && pair.open.lanes.map(\.name) == ["", "", "Cues"])
    #expect(pair.plan.differences.isEmpty, "\(pair.said)")
    pair.leaving = []
    #expect(pair.plan.differences.map(\.kind) == [.new, .new])
    try pair.sync()
    // left out, they aren't forgotten
    pair.leaving = ["kick"]
    #expect(pair.plan.differences.isEmpty)
    try pair.sync()
    pair.leaving = []
    pair.edit([.remove("k1")])
    #expect(pair.plan.differences.map(\.from) == [.markery])
    // another project has never been synced
    pair.open = Reaper.Open(path: "/Other.rpp", start: 0, length: 0, lanes: [], marks: [])
    #expect(pair.plan.differences.allSatisfy { $0.kind == .new && $0.way == .send })
}

@Test func aNewLaneComesFromReaper() throws {
    var pair = Pair()
    try pair.sync()
    pair.open.lanes.append(.init(name: "Pyro", usual: 0))
    pair.open.marks.append(.init(id: "{a}", name: "Jet", time: 103, colour: "#ABCDEF", lane: 4))
    pair.open.marks.append(.init(id: "{b}", name: "Flame", time: 104, end: 106, colour: "#ABCDEF", lane: 4))
    pair.open.marks[pair.at("Blackout")].lane = 4
    try pair.sync()
    let pyro = try #require(pair.project.all(.lane).first { $0[.name] == "Pyro" })
    let made = pair.project.all(.marker).filter { $0[.lane] == pyro.id }
    #expect(Set(made.compactMap { $0[.name] }) == ["Jet", "Flame"])
    #expect(made.first { $0[.name] == "Flame" }?[.length] == Ticks(seconds: 2))
    // the lane was only made now, so it can go in it the next time
    #expect(pair.plan.differences.map(\.what) == [.home], "\(pair.said)")
    try pair.sync()
    #expect(pair.project["c1"]?[.lane] == pyro.id && pair.plan.differences.isEmpty, "\(pair.said)")
}

@Test func textIsSafeInAScript() {
    #expect(Reaper.quoted("a \"b\" \\ \n é") == "\"a \\\"b\\\" \\\\ \\010 é\"")
}
