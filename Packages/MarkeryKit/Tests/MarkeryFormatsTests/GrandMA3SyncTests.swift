import Foundation
import Testing

@testable import MarkeryFormats
@testable import MarkeryModel

/// A project with a track, and a pretend grandMA3 it's synced with.
private struct Pretend {
    var project = Project()
    var desk: [String: GrandMA3.Theirs] = [:]
    var synced: GrandMA3.Synced?
    var styles: [String: GrandMA3.Style] = ["Lighting": .cues, "Kick": .hits, "Bass": .stack]
    private var next = 1

    init() {
        add([
            Change(new: .track, id: "song").setting(.name, "Song"),
            Change(new: .lane, id: "lighting").setting(.name, "Lighting").setting(.order, "a"),
            Change(new: .lane, id: "kick").setting(.name, "Kick").setting(.order, "b"),
            Change(new: .lane, id: "bass").setting(.name, "Bass").setting(.order, "c").setting(.holds, .hits),
        ])
        for (place, name) in ["Blackout", "", "Verse"].enumerated() {
            mark("l\(place + 1)", "lighting", Double(place * 10), name)
        }
        for place in 0..<20 { mark("k\(place)", "kick", Double(place) * 0.5) }
        mark("b1", "bass", 1, length: 0.5)
        mark("b2", "bass", 2, "High", length: 0.5)
        mark("b3", "bass", 3, length: 0.5)
        add([
            Change(new: .section, id: "s1").setting(.track, "song").setting(.time, Ticks(0)).setting(.name, "Intro"),
            Change(new: .section, id: "s2").setting(.track, "song").setting(.time, Ticks(seconds: 8))
                .setting(.name, "Verse"),
        ])
    }

    mutating func add(_ changes: [Change]) {
        next += 1
        let at = Stamp(milliseconds: Int64(next), counter: 0, writer: "")
        project.apply(Edit(n: 1, at: at, by: "", label: "", undoes: nil, set: changes))
    }
    mutating func mark(_ id: String, _ lane: String, _ time: Double, _ name: String = "", length: Double? = nil) {
        add([
            Change(new: .marker, id: id).setting(.track, "song").setting(.lane, lane)
                .setting(.time, Ticks(seconds: time)).setting(.name, name.isEmpty ? nil : name)
                .setting(.length, length.map { Ticks(seconds: $0) })
        ])
    }
    mutating func set(_ id: String, _ change: (Change) -> Change) { add([change(Change(id))]) }

    func plan() -> GrandMA3.Plan {
        let sheet = TrackSheet(project["song"]!, in: project, length: Ticks(seconds: 60)) { _ in nil }
        var plan = GrandMA3.Plan(show: "Show", timecode: "Song", number: desk.isEmpty ? nil : 1)
        for var track in GrandMA3.tracks(sheet, sections: true, styles: styles, since: synced) {
            if let there = desk[track.source] {
                (track.there, track.number, track.key) = (there, 1, "1.1")
            }
            plan.differences += GrandMA3.differences(track, track.there, since: synced?.track(track.source))
            plan.tracks.append(track)
        }
        return plan
    }

    /// As the sheet does it: what's brought first, then what's sent.
    mutating func sync(_ ways: [String: Difference.Way] = [:]) {
        let plan = plan()
        add(GrandMA3.bring(plan, ways, into: "song", in: project))
        let second = self.plan()
        send(second, Difference.ways(for: second.differences, after: plan.differences, ways))
        synced = GrandMA3.synced(self.plan(), since: synced, at: Date(timeIntervalSince1970: 1))
        // it's kept as text
        synced = GrandMA3.Synced(text: synced?.text)
    }

    /// What MAson would do.
    private mutating func send(_ plan: GrandMA3.Plan, _ ways: [String: Difference.Way]) {
        for track in plan.tracks {
            var there = track.there
            var gone: [String] = []
            for one in plan.differences
            where one.source == track.source && one.way(in: ways) == .send {
                let own = one.ours.map { track.events[$0] }
                let place = one.theirs.flatMap { other in
                    there.events.firstIndex { $0.id == track.there.events[other].id }
                }
                func cue(_ number: Double, _ change: (inout GrandMA3.Track.Cue, GrandMA3.Track.Cue) -> Void) {
                    let new = track.cues.first { $0.number == number }!
                    if let at = there.cues.firstIndex(where: { $0.number == number }) { change(&there.cues[at], new) }
                }
                switch one.what {
                case .event where own != nil:
                    next += 1
                    there.events.append(.init(id: "1.1.\(next)", time: own!.time, cue: own!.cue))
                case .event: gone.append(there.events[place!].id)
                case .time: there.events[place!].time = own!.time
                case .cue: there.events[place!].cue = own!.cue
                case .name(let number): cue(number) { $0.name = $1.name }
                case .inFade(let number): cue(number) { $0.inFade = $1.inFade }
                case .outFade(let number): cue(number) { $0.outFade = $1.outFade }
                default: break
                }
            }
            there.events.removeAll { gone.contains($0.id) }
            let fired = Set(there.events.compactMap(\.cue))
            there.cues += track.newCues.filter { fired.contains($0.number) }
            desk[track.source] = there
        }
    }
}

private func said(_ plan: GrandMA3.Plan) -> [String] {
    plan.differences.filter { $0.follows == nil }.map {
        "\($0.lane): \($0.kind) in \($0.from), \($0.title), \($0.markery ?? "-"), \($0.there ?? "-")"
    }
}

@Test func theFirstSyncSendsItAll() {
    var pretend = Pretend()
    let first = pretend.plan()
    #expect(first.differences.allSatisfy { $0.from == .markery && $0.kind == .new && $0.way == .send })
    #expect(!first.differences.contains { $0.ways.contains(.bring) }, "there's nothing to bring")
    pretend.sync()
    #expect(said(pretend.plan()).isEmpty)
    #expect(pretend.desk["lighting"]?.cues.map(\.name) == ["Blackout", "Cue 2", "Verse"])
    #expect(pretend.desk["bass"]?.events.count == 6)
}

@Test func eachSidesChangesGoTheOtherWay() {
    var pretend = Pretend()
    pretend.sync()
    // here: one moved, one gone, one new
    pretend.set("l2") { $0.setting(.time, Ticks(seconds: 11)) }
    pretend.set("k3") { $0.setting(.removed, true) }
    pretend.mark("l4", "lighting", 15, "Chorus")
    // and there: a fade and a name changed, one hit moved, one gone and one new
    pretend.desk["lighting"]!.cues[2].inFade = 3
    pretend.desk["lighting"]!.cues[0].name = "Dark"
    pretend.desk["kick"]!.events[5].time = 2.6
    pretend.desk["kick"]!.events.remove(at: 7)
    pretend.desk["kick"]!.events.append(.init(id: "1.1.99", time: 30, cue: 1))
    pretend.desk["sections"]!.events[1].time = 8.25

    #expect(
        Set(said(pretend.plan())) == [
            "Sections: changed in there, Cue 2, Verse, 0:08.00, 0:08.25",
            "Lighting: changed in markery, Cue 2, 0:11.00, 0:10.00",
            "Lighting: new in markery, Cue 2.5, Chorus, 0:15.00, -",
            "Lighting: changed in there, Cue 1 name, Blackout, Dark",
            "Lighting: changed in there, Cue 3, Verse fade in, 0 s, 3 s",
            "Kick: deleted in markery, Hit, -, 0:01.50",
            "Kick: changed in there, Hit, 0:02.50, 0:02.60",
            "Kick: deleted in there, Hit, 0:03.50, -",
            "Kick: new in there, Hit, -, 0:30.00",
        ])
    pretend.sync()
    #expect(said(pretend.plan()).isEmpty)
    let (project, desk) = (pretend.project, pretend.desk)
    #expect(project["l1"]?[.name] == "Dark" && project["l3"]?[.fadeIn] == .time(Ticks(seconds: 3)))
    #expect(project["s2"]?[.time] == Ticks(seconds: 8.25))
    #expect(project["k5"]?[.time] == Ticks(seconds: 2.6) && project["k7"]?.isRemoved == true)
    #expect(project.all(.marker).filter { $0[.lane] == "kick" }.count == 19)
    #expect(desk["lighting"]?.events.map(\.time).sorted() == [0, 11, 15, 20])
    #expect(desk["lighting"]?.cues.map(\.number) == [1, 2, 3, 2.5], "none of the others have moved along")
    #expect(desk["kick"]?.events.count == 19)
}

@Test func whatBothChangedIsAsked() throws {
    var pretend = Pretend()
    pretend.sync()
    pretend.set("l1") { $0.setting(.fadeIn, .time(Ticks(seconds: 1))).setting(.time, Ticks(seconds: 0.5)) }
    pretend.desk["lighting"]!.cues[0].inFade = 2
    let fade = try #require(pretend.plan().differences.first { $0.from == .both })
    #expect(fade.way == .leave && fade.markery == "1 s" && fade.there == "2 s")

    // left, it's still asked next time, and the move has gone
    pretend.sync()
    #expect(said(pretend.plan()) == ["Lighting: changed in both, Cue 1, Blackout fade in, 1 s, 2 s"])
    pretend.sync([fade.id: .bring])
    #expect(said(pretend.plan()).isEmpty && pretend.project["l1"]?[.fadeIn] == .time(Ticks(seconds: 2)))

    // the same change in both is nothing to do
    pretend.set("l1") { $0.setting(.name, "Dark") }
    pretend.desk["lighting"]!.cues[0].name = "Dark"
    #expect(said(pretend.plan()).isEmpty)
}

@Test func whatIsLeftIsNotForgotten() {
    var pretend = Pretend()
    pretend.sync()
    pretend.desk["kick"]!.events[5].time = 2.6
    pretend.set("l3") { $0.setting(.removed, true) }
    let before = said(pretend.plan())
    #expect(before.count == 2)
    pretend.sync(Dictionary(uniqueKeysWithValues: pretend.plan().differences.map { ($0.id, .leave) }))
    #expect(said(pretend.plan()) == before, "and who changed it is still known")
    // the other way round puts it back as it was
    pretend.sync(
        Dictionary(
            uniqueKeysWithValues: pretend.plan().differences.map { ($0.id, $0.from == .markery ? .bring : .send) }))
    #expect(said(pretend.plan()).isEmpty && pretend.desk["kick"]!.events[5].time == 2.5)
    #expect(pretend.project.all(.marker).count { $0[.lane] == "lighting" } == 3)
}

@Test func cueNumbersStayWithTheirMarkers() {
    var pretend = Pretend()
    pretend.sync()
    pretend.mark("new", "lighting", 5)
    pretend.mark("low", "bass", 1.7, length: 0.2)
    pretend.sync()
    #expect(said(pretend.plan()).isEmpty)
    let lighting = pretend.desk["lighting"]!
    #expect(lighting.events.sorted { $0.time < $1.time }.map(\.cue) == [1, 1.5, 2, 3])
    // the stack's hits keep theirs, and the new one goes after them
    let bass = pretend.desk["bass"]!
    #expect(bass.events.sorted { $0.time < $1.time }.map(\.cue) == [1, 2, 7, 8, 3, 4, 5, 6])
}

@Test func aHitIsBroughtWithItsEnd() throws {
    var pretend = Pretend()
    pretend.sync()
    // a longer one, a fade on both of a pair, and a new one
    pretend.desk["bass"]!.events[1].time += 0.25
    pretend.desk["bass"]!.cues[3].outFade = 0.1
    pretend.desk["bass"]!.events += [
        .init(id: "1.1.98", time: 10, cue: 1), .init(id: "1.1.99", time: 11, cue: 2),
    ]
    let plan = pretend.plan()
    #expect(said(plan).count == 3, "\(said(plan))")
    #expect(plan.differences.allSatisfy { $0.from == .there && $0.way == .bring })
    pretend.sync()
    #expect(said(pretend.plan()).isEmpty, "\(said(pretend.plan()))")
    #expect(pretend.project["b1"]?[.length] == Ticks(seconds: 0.75))
    let new = try #require(
        pretend.project.all(.marker).first { $0[.time] == Ticks(seconds: 10) && $0[.lane] != "lighting" })
    #expect(new[.length] == Ticks(seconds: 1) && new[.lane] == "bass" && new[.name] == nil)
    #expect(pretend.project["b2"]?[.fadeOut] == .time(Ticks(seconds: 0.1)))
}

@Test func hitsArePairedByTime() {
    func at(_ times: [Double]) -> [(time: Double, cue: Double?)] { times.map { ($0, 1) } }
    #expect(GrandMA3.pairs(at([1, 2, 3]), at([3, 1, 2])) == [0: 1, 1: 2, 2: 0])
    #expect(GrandMA3.pairs(at([1, 2, 3]), at([1, 2.4, 3])) == [0: 0, 1: 1, 2: 2])
    #expect(GrandMA3.pairs(at([1, 2, 3]), at([1, 3.1])) == [0: 0, 2: 1], "the nearest, and one's gone")
    #expect(GrandMA3.pairs(at([1]), at([1.5]), isExact: true).isEmpty)
    let many = at((0..<4_000).map { Double($0) * 0.05 })
    let took = ContinuousClock().measure { #expect(GrandMA3.pairs(many, many).count == 4_000) }
    #expect(took < .seconds(3))
}

/// The same with grandMA3 itself. It takes away what it made.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MASON"] != nil)) func aTrackIsSyncedWithGrandMA3() async throws
{
    let desk = try GrandMA3(address: ProcessInfo.processInfo.environment["MASON"]!)
    let stamp = "Markery test sync \(Int(Date().timeIntervalSince1970))"
    var pretend = Pretend()
    pretend.set("song") { $0.setting(.name, stamp).setting(.deskShort, "").setting(.startTimecode, "01:00:00:00") }
    pretend.set("kick") { $0.setting(.name, "\(stamp) Kick") }
    pretend.styles["\(stamp) Kick"] = .hits
    var synced: GrandMA3.Synced?
    var made: GrandMA3.Plan?

    func plan(_ project: Project) async throws -> GrandMA3.Plan {
        let sheet = TrackSheet(project["song"]!, in: project, length: Ticks(seconds: 60)) { _ in nil }
        made = try await desk.plan(sheet, sections: true, styles: pretend.styles, slot: 1, since: synced)
        return made!
    }
    func sync() async throws {
        let now = try await plan(pretend.project)
        pretend.add(GrandMA3.bring(now, [:], into: "song", in: pretend.project))
        let left = try await plan(pretend.project)
        try await desk.send(left, Difference.ways(for: left.differences, after: now.differences, [:]))
        let last = try await plan(pretend.project)
        #expect(said(last).isEmpty, "\(said(last))")
        synced = GrandMA3.Synced(text: GrandMA3.synced(last, since: synced, at: .now)?.text)
    }
    func change(_ method: String, _ path: String, _ body: [String: Double]?) async throws {
        let _: GrandMA3.Ignored = try await desk.send(method, path, body)
    }

    var failure: (any Error)?
    do {
        try await sync()
        let timecode = try #require(synced?.timecode)
        func track(_ source: String) -> GrandMA3.Track { made!.tracks.first { $0.source == source }! }
        let (lighting, kick, bass) = (track("lighting"), track("kick"), track("bass"))
        func event(_ track: GrandMA3.Track, _ place: Int) -> String {
            let inOrder = track.there.events.sorted { $0.time < $1.time }
            return "timecodes/\(timecode)/tracks/\(track.key!)/events/\(inOrder[place].id)"
        }
        try await change("PATCH", "timecodes/\(timecode)", ["offsetSeconds": 7_200])
        try await change("PATCH", "sequences/\(lighting.number!)/cues/3", ["inFade": 3])
        try await change("PATCH", event(kick, 5), ["timeSeconds": 2.6])
        try await change("DELETE", event(kick, 7), nil)
        try await change("PATCH", event(bass, 1), ["timeSeconds": 1.75])
        // moved a long way past the others, and some gone from the middle
        pretend.set("l1") { $0.setting(.time, Ticks(seconds: 30)) }
        for gone in ["k2", "k3", "k12"] { pretend.set(gone) { $0.setting(.removed, true) } }
        pretend.set("k1") { $0.setting(.time, Ticks(seconds: 40)) }
        pretend.mark("new", "lighting", 15, "Chorus")
        let found = said(try await plan(pretend.project))
        #expect(found.count == 11, "\(found)")
        try await sync()

        let project = pretend.project
        #expect(project["song"]?[.startTimecode] == "02:00:00:00")
        #expect(project["l3"]?[.fadeIn] == .time(Ticks(seconds: 3)) && project["k7"]?.isRemoved == true)
        #expect(abs((project["k5"]?[.time]?.seconds ?? 0) - 2.6) < 0.001)
        #expect(abs((project["b1"]?[.length]?.seconds ?? 0) - 0.75) < 0.001)
        let times = track("kick").there.events.map { ($0.time * 10).rounded() / 10 }.sorted()
        #expect(times == [0, 2, 2.6, 3, 4, 4.5, 5, 5.5, 6.5, 7, 7.5, 8, 8.5, 9, 9.5, 40])
        #expect(track("lighting").there.cues.map(\.number) == [1, 2, 2.5, 3])
    } catch { failure = error }
    let sequences = (made?.tracks ?? []).compactMap(\.number).sorted(by: >).map { "Sequences/\($0)" }
    for path in [made?.number.map { "Timecodes/\($0)" }, made?.pagePath].compactMap(\.self) + sequences {
        let _: GrandMA3.Ignored = try await desk.send("DELETE", "show/DataPools/1/\(path)", GrandMA3.Nothing?.none)
    }
    if let failure { throw failure }
}
