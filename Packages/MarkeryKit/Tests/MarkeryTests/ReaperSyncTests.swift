import Foundation
import MarkeryModel
import Testing

@testable import Markery
@testable import MarkeryFormats

/// Syncs a track with a real Reaper, whose app `REAPER` is, and that has a
/// made-up project open: whatever markers it has are removed.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["REAPER"] != nil))
func theSheetSyncsWithReaper() async throws {
    let app = URL(filePath: ProcessInfo.processInfo.environment["REAPER"]!)
    let run: Reaper.Run = { try await ReaperScripts.run(in: app, $0) }
    /// Does something in Reaper as somebody would.
    @MainActor func reaper(_ lines: String) async throws {
        _ = try await run { path in
            "local r = reaper\n\(lines)\nlocal f = io.open(\(Reaper.quoted(path)), \"w\") f:write(\"ok\") f:close()"
        }
    }
    try await reaper(
        "for i = r.GetNumRegionsOrMarkers(0) - 1, 0, -1 do r.DeleteProjectMarkerByIndex(0, i) end r.GetSetProjectInfo(0, \"RULER_LANE_COUNT\", 2, true)"
    )
    try await withDocument { document, _ in
        document.addTrack()
        document.addLane()
        let lane = document.lanes[0]
        for place in 0..<3 { document.addMarker(at: Double(place) * 2 + 1, in: lane.id) }
        document.edit(
            "Names",
            [
                Change(document.markers[0].id).setting(.name, "Say \"café\" \\ 1"),
                Change(new: .section).setting(.track, document.track!.id).setting(.time, Ticks(0))
                    .setting(.name, "Intro").setting(.colour, "#3E8BFF"),
                Change(new: .section).setting(.track, document.track!.id).setting(.time, Ticks(seconds: 4))
                    .setting(.name, "Verse").setting(.colour, "#F25555"),
            ])
        @MainActor func plan() async throws -> Reaper.Plan {
            Reaper.plan(
                document.sheet!, in: try await Reaper.read(run), at: 10,
                since: Reaper.Synced(text: document.track?[.reaperSynced]))
        }
        @MainActor func sync(_ ways: [String: Difference.Way] = [:]) async throws {
            let shown = try await plan()
            let (after, isDone) = try await document.syncWithReaper(
                document.sheet!, leaving: [], as: shown, ways, run)
            #expect(isDone && after.differences.isEmpty, "\(after.differences)")
            let next = try await plan()
            #expect(next.differences.isEmpty, "\(next.differences)")
        }
        try await sync()
        var open = try await Reaper.read(run)
        #expect(open.marks.count == 5 && open.lanes.map(\.name) == ["", "", lane.name])
        let first = try #require(open.marks.first { $0.name == "Say \"café\" \\ 1" })
        #expect(abs(first.time - 11) < 1e-6 && first.lane == 2 && first.end == nil)
        let intro = try #require(open.marks.first { $0.name == "Intro" })
        #expect(abs(intro.time - 10) < 1e-6 && abs(intro.end! - 14) < 1e-6 && intro.colour == "#3E8BFF")
        #expect(intro.lane == 0)

        // somebody moves one, deletes one and adds one there, as one's renamed here
        try await reaper(
            """
            r.SetRegionOrMarkerInfo_Value(0, r.GetRegionOrMarker(0, -1, "\(first.id)"), "D_STARTPOS", 11.5)
            local m = r.GetRegionOrMarker(0, -1, "\(open.marks.first { abs($0.time - 13) < 0.01 }!.id)")
            r.DeleteProjectMarkerByIndex(0, math.floor(r.GetRegionOrMarkerInfo_Value(0, m, "I_INDEX")))
            r.AddRegionOrMarker(0, false, 12, 12, "Haze", -1, 0)
            """)
        let last = document.markers.last!.id
        document.edit("Rename", [Change(last).setting(.name, "Out").setting(.time, Ticks(seconds: 6))])
        try await sync()
        #expect(document.markers.map { $0.item[.name] } == ["Say \"café\" \\ 1", "Haze", "Out"])
        #expect(document.markers[0].item[.time] == Ticks(seconds: 1.5))
        #expect(document.lanes.map(\.name) == [lane.name, "Markers"])
        open = try await Reaper.read(run)
        #expect(open.marks.contains { $0.name == "Out" && abs($0.time - 16) < 1e-6 })

        // it's one step to undo in each
        try await reaper("r.Undo_DoUndo2(0)")
        open = try await Reaper.read(run)
        #expect(!open.marks.contains { $0.name == "Out" } && open.marks.contains { $0.name == "Haze" })
        document.undo()
        #expect(document.markers.count == 3 && document.markers[0].item[.time] == Ticks(seconds: 1))
    }
}
