import Foundation
import Testing

@testable import MarkeryFormats
@testable import MarkeryModel

private func track(_ source: String, _ number: Int?, _ style: GrandMA3.Style = .cues, isMain: Bool = false)
    -> GrandMA3.Track
{
    var track = GrandMA3.Track(lane: source, sequence: "S_\(source)")
    (track.source, track.number, track.style, track.isMain) = (source, number, style, isMain)
    return track
}

/// A page with some sequences on, by their numbers.
private func page(_ on: [Int: Int], isNew: Bool = false) -> GrandMA3.Page {
    var page = GrandMA3.Page(number: 5, name: "Song", isNew: isNew)
    page.on = on.mapValues { .init(name: "Sequence \($0)", sequence: $0, key: "Flash", fader: "Master") }
    return page
}

private func plan(_ tracks: [GrandMA3.Track], _ page: GrandMA3.Page, kept: [String: Int], was: [String: Int]? = nil)
    -> GrandMA3.Plan
{
    var plan = GrandMA3.Plan(show: nil, timecode: "Song", number: 1)
    (plan.tracks, plan.page) = (tracks, page)
    var synced = GrandMA3.Synced(at: 0, show: nil, timecode: 1, name: "Song")
    synced.page = 5
    synced.tracks = (was ?? [:]).map { source, executor in
        var track = GrandMA3.Synced.Track(source: source, sequence: "")
        track.executor = executor
        return track
    }
    GrandMA3.seat(&plan, kept: kept, since: was == nil ? nil : synced)
    return plan
}

private let numbers = ["sections": 1, "kick": 2, "snare": 3]
private let three = [track("sections", 1, isMain: true), track("kick", 2, .hits), track("snare", 3)]

@Test func aNewPageIsFilledWithoutAsking() {
    let new = plan(three, page([:], isNew: true), kept: [:])
    #expect(new.tracks.map(\.executor) == [201, 101, 102] && new.differences.isEmpty)
    let (puts, clears) = GrandMA3.moves(new, numbers, moving: [])
    #expect(puts.map(\.executor) == [201, 101, 102] && clears.isEmpty)
    #expect(GrandMA3.does(three[1], on: 101, of: new.page!) == ["Key": "Top"])
    // the page has gone since, which isn't the same as them being taken off it
    let again = plan(three, page([:], isNew: true), kept: ["kick": 105], was: ["kick": 105])
    #expect(again.differences.isEmpty && again.tracks[1].executor == 105)
    // one whose sequence isn't made isn't put anywhere
    #expect(GrandMA3.moves(new, ["kick": 2], moving: []).puts.map(\.executor) == [101])
}

@Test func whatIsOnAPageAlreadyStaysThere() {
    let there = plan(three, page([101: 99, 103: 3, 201: 1]), kept: [:])
    #expect(there.tracks.map(\.executor) == [201, 102, 103] && there.differences.isEmpty)
    // somebody else's is never replaced, even when it's asked for
    let asked = plan(three, page([101: 99, 103: 3, 201: 1]), kept: ["kick": 101])
    #expect(asked.tracks[1].executor == 101 && GrandMA3.moves(asked, numbers, moving: []).puts.isEmpty)
    let moved = plan(three, page([101: 99, 102: 2, 103: 3, 201: 1]), kept: ["kick": 101])
    #expect(moved.differences.map(\.ways) == [[.bring, .leave]] && moved.differences[0].way == .leave)
    #expect(GrandMA3.moves(moved, numbers, moving: ["kick"]).puts.isEmpty)
}

@Test func movesOnAPageGoBothWays() {
    let on = page([101: 2, 102: 3, 201: 1])
    let was = ["sections": 201, "kick": 101, "snare": 102]
    // swapped here
    let swapped = plan(three, on, kept: ["sections": 201, "kick": 102, "snare": 101], was: was)
    #expect(
        swapped.differences.map(\.from) == [.markery, .markery] && swapped.differences.allSatisfy { $0.way == .send })
    #expect(swapped.differences[0].there == "101" && swapped.differences[0].markery == "102")
    let both = GrandMA3.moves(swapped, numbers, moving: ["kick", "snare"])
    #expect(both.puts.map(\.executor) == [102, 101] && both.clears.isEmpty)
    #expect(GrandMA3.does(swapped.tracks[1], on: 102, of: on)["Key"] == "Flash", "its key goes with it")
    // only one of them, which would put the other off the page
    #expect(GrandMA3.moves(swapped, numbers, moving: ["kick"]).puts.isEmpty)

    // moved there, and taken off there
    let theirs = plan(three, page([101: 2, 110: 3]), kept: was, was: was)
    #expect(theirs.differences.map(\.from) == [.there, .there] && theirs.differences.allSatisfy { $0.way == .bring })
    #expect(GrandMA3.seats(theirs, [:]) == ["sections": 0, "kick": 101, "snare": 110])
    #expect(GrandMA3.seats(theirs, ["snare executor": .leave])["snare"] == 102)
    #expect(GrandMA3.moves(theirs, numbers, moving: []).puts.isEmpty)
    let back = GrandMA3.moves(theirs, numbers, moving: ["sections", "snare"])
    #expect(back.puts.map(\.executor) == [201, 102] && back.clears == [110])

    // taken off here, and moved in both
    let off = plan(
        three, on, kept: ["sections": 201, "kick": 0, "snare": 105], was: was.merging(["snare": 103]) { $1 })
    #expect(off.differences.map(\.from) == [.markery, .both])
    let gone = GrandMA3.moves(off, numbers, moving: ["kick"])
    #expect(gone.puts.isEmpty && gone.clears == [101])
}

/// Makes a page, moves things about on it both ways, and takes it all away.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MASON"] != nil)) func aPageGoesToGrandMA3() async throws {
    let desk = try GrandMA3(address: ProcessInfo.processInfo.environment["MASON"]!)
    let stamp = Int(Date().timeIntervalSince1970)
    let (name, short) = ("Markery_test_page_\(stamp)", "T\(stamp)")
    func line(_ id: String, _ name: String) -> TrackSheet.Lane {
        var lane = TrackSheet.Lane(name: name, markers: [.init(name: "", time: Ticks(seconds: 1))])
        lane.id = id
        return lane
    }
    var sheet = TrackSheet(name: name)
    sheet.length = Ticks(seconds: 10)
    sheet.sections = [.init(name: "Intro", time: Ticks(0), end: Ticks(seconds: 4))]
    sheet.lanes = [line("kick", "Kick Main"), line("snare", "Snare"), line("far", "Far")]
    sheet.desk = Desk(name: name, short: short, executors: ["far": 215])
    let styles: [String: GrandMA3.Style] = ["Kick Main": .hits, "Snare": .cues, "Far": .cues]
    var synced: GrandMA3.Synced?
    func plan() async throws -> GrandMA3.Plan {
        try await desk.plan(sheet, sections: true, styles: styles, slot: 1, since: synced)
    }
    func sync() async throws -> GrandMA3.Page {
        let now = try await plan()
        sheet.desk.executors = GrandMA3.seats(now, [:])
        try await desk.send(now)
        let after = try await plan()
        #expect(after.differences.isEmpty, "\(after.differences)")
        synced = GrandMA3.synced(after, since: synced, at: .now)
        return try #require(after.page)
    }
    var failure: (any Error)?
    var number: Int?
    do {
        let first = try await sync()
        number = first.number
        #expect(first.name == name && first.on.keys.sorted() == [101, 102, 201, 215])
        #expect(first.on[101]?.name == "\(short)_Kick_Main" && first.on[101]?.key == "Top")

        // swapped and taken off here
        sheet.desk.executors.merge(["kick": 102, "snare": 101, "sections": 0]) { $1 }
        let second = try await sync()
        #expect(second.on.keys.sorted() == [101, 102, 215], "215 isn't moved along")
        #expect(second.on[102]?.key == "Top" && second.on[101]?.key == "Go+")

        // moved there, and called something else here
        let snare = try #require(second.on[101]?.sequence)
        try await desk.run("Assign Sequence \(snare) At Page \(first.number).110")
        try await desk.run("Delete Page \(first.number).101 /NoConfirm")
        sheet.desk.name = name + "b"
        let third = try await sync()
        #expect(sheet.desk.executors["snare"] == 110 && third.number == first.number && !third.isRenamed)
        #expect(third.name == name + "b" && third.on.keys.sorted() == [102, 110, 215])
    } catch { failure = error }
    let left = try? await plan()
    func delete(_ path: String) async {
        let _: GrandMA3.Ignored? = try? await desk.send("DELETE", "show/DataPools/1/\(path)", GrandMA3.Nothing?.none)
    }
    if let timecode = left?.number { await delete("Timecodes/\(timecode)") }
    if let number { await delete("Pages/\(number)") }
    for no in (left?.tracks ?? []).compactMap(\.number).sorted(by: >) { await delete("Sequences/\(no)") }
    if let failure { throw failure }
}

extension GrandMA3.Plan {
    /// Its page, if it has been made, to take away after a test.
    var pagePath: String? { page.flatMap { $0.isNew ? nil : "Pages/\($0.number)" } }
}
