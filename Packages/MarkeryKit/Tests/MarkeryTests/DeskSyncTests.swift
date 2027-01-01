import Foundation
import MarkeryModel
import SwiftUI
import Testing

@testable import Markery
@testable import MarkeryFormats

/// Syncs a track both ways, as the sheet does, then takes it away.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MASON"] != nil))
func theSheetSyncsWithGrandMA3() async throws {
    try await withDocument { document, _ in
        let desk = try GrandMA3(address: ProcessInfo.processInfo.environment["MASON"]!)
        document.addTrack()
        document.addLane()
        for place in 0..<3 { document.addMarker(at: Double(place) * 2, in: document.lanes[0].id) }
        let name = "Markery test sheet \(Int(Date().timeIntervalSince1970))"
        let choices = Document.DeskChoices(styles: [document.lanes[0].name: .cues])
        @MainActor func sheet() -> TrackSheet {
            var sheet = document.sheet!
            sheet.desk = Desk(name: name)
            return sheet
        }
        var failure: (any Error)?
        var others: [Int] = []
        do {
            let first = try await document.plan(for: desk, sheet(), choices)
            #expect(first.differences.count == 3)
            let (after, isDone) = try await document.sync(with: desk, sheet(), choices, as: first, [:])
            #expect(isDone && after.differences.isEmpty && document.track?[.deskName] == name)

            let number = try #require(after.tracks.first?.number)
            let _: GrandMA3.Ignored = try await desk.send("PATCH", "sequences/\(number)/cues/2", ["inFade": 1.5])
            let stale = try await document.sync(with: desk, sheet(), choices, as: after, [:])
            #expect(!stale.isDone && document.markers[1].item[.fadeIn] == nil, "it's shown before it's done")
            let done = try await document.sync(with: desk, sheet(), choices, as: stale.0, [:])
            #expect(done.isDone && done.0.differences.isEmpty)
            #expect(document.markers[1].item[.fadeIn] == .time(Ticks(seconds: 1.5)))

            // somebody adds one of their own to the timecode
            struct Made: Decodable { var no: Int }
            struct Key: Decodable { var key: String }
            struct New: Encodable {
                struct Cue: Encodable { var number = 1.0 }
                var name: String
                var cues = [Cue()]
            }
            let strobe: Made = try await desk.send("POST", "sequences", New(name: "\(name) Strobe_Big"))
            others.append(strobe.no)
            let path = "timecodes/\(done.0.number!)/tracks"
            let key: Key = try await desk.send("POST", path, ["sequence": strobe.no])
            for time in [1.0, 3] {
                let _: GrandMA3.Ignored = try await desk.send(
                    "POST", "\(path)/\(key.key)/events", ["timeSeconds": time, "cue": 1])
            }
            let offered = try await document.plan(for: desk, sheet(), choices)
            #expect(offered.differences.map(\.what) == [.lane])
            let had = try await document.sync(with: desk, sheet(), choices, as: offered, [:])
            #expect(had.isDone && had.0.differences.isEmpty, "\(had.0.differences)")
            #expect(document.lanes.last?.name == "Strobe_Big" && document.markers.count == 5)
            var all = choices
            let id = document.lanes.last!.id
            all.styles["Strobe_Big"] = GrandMA3.Synced(text: document.track?[.deskSynced])?.style(of: id)
            #expect(all.styles["Strobe_Big"] == .hits)
            let same = try await document.plan(for: desk, sheet(), all)
            #expect(same.differences.isEmpty && same.tracks.last?.number == strobe.no, "\(same.differences)")
            document.undo()

            // one step, which undoes what's known of grandMA3 with it
            document.undo()
            #expect(document.markers[1].item[.fadeIn] == nil)
            let again = try await document.plan(for: desk, sheet(), choices)
            #expect(again.differences.map(\.from) == [.there, .there])
        } catch { failure = error }
        let left = try await document.plan(for: desk, sheet(), choices)
        let sequences = (others + left.tracks.compactMap(\.number)).sorted(by: >).map { "Sequences/\($0)" }
        for path in [left.number.map { "Timecodes/\($0)" }, left.page.map { "Pages/\($0.number)" }].compactMap(\.self)
            + sequences
        {
            let _: GrandMA3.Ignored = try await desk.send(
                "DELETE", "show/DataPools/1/\(path)", GrandMA3.Nothing?.none)
        }
        if let failure { throw failure }
    }
}

@MainActor @Test func differencesAreGathered() {
    func one(
        _ id: String, _ what: Difference.What, _ kind: Difference.Kind, _ here: String?,
        _ there: String?, from: Difference.From = .markery, follows: String? = nil
    ) -> Difference {
        var one = Difference(
            id: id, source: "kick", lane: "Kick", what: what, kind: kind, from: from, title: "Hit", markery: here,
            there: there)
        one.follows = follows
        return one
    }
    let all = [
        one("a", .event, .new, "0:01.00", nil), one("b", .event, .new, "0:02.00", nil),
        one("c", .event, .new, "0:02.50", nil, follows: "b"), one("d", .time, .changed, "0:03.00", "0:04.00"),
        one("e", .event, .deleted, nil, "0:05.00"), one("f", .inFade(1), .changed, "1 s", "2 s", from: .both),
    ]
    let list = DifferenceSections(program: "grandMA3", differences: all, ways: .constant([:]))
    let batches = DifferenceSections.batches(all, from: .markery)
    #expect(batches.map(\.title) == ["Kick: 2 new", "Kick: 1 moved", "Kick: 1 deleted"])
    #expect(list.values(all[3]) == "0:04.00 → 0:03.00")
    #expect(DifferenceSections.batches(all, from: .both).map(\.title) == ["Kick: 1 fade changed"])
    #expect(list.values(all[5]) == "1 s here, 2 s in grandMA3")
}
