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

@MainActor @Test func anOpenReaperProjectIsOffered() async throws {
    try await withDocument { document, folder in
        let project = """
            <REAPER_PROJECT 0.1 "7.73" 0
              TEMPO 124 4 4
              RULERLANE 1 4 "Sections" 0 -1 0
              RULERLANE 2 0 "Kick" 0 -1 0
              MARKER 1 1.5 "Hit" 0 0 1 B "" 0 2
              <TRACK
                NAME Bass
                <ITEM
                  POSITION 0
                  LENGTH 0.5
                  <SOURCE WAVE
                    FILE "One/Bass.wav"
                  >
                >
              >
            >
            """
        // its files are beside where it's saved, not beside the copy
        let path = folder.appending(path: "Made Up.rpp").path
        await document.importFromReaper { _ in Data("\(path)\n\(project)".utf8) }
        try await wait { document.plan == nil }
        let track = try #require(document.plan?.tracks.first)
        #expect(document.plan?.tracks.count == 1 && track.name == "Made Up" && track.stems.count == 1)
        document.cancelImport()
        await document.importFromReaper { _ in throw Reaper.Failure("Reaper isn't open.") }
        #expect(document.error == "Reaper isn't open.")
        document.error = nil
    }
}

/// Takes a copy of what's open in a real Reaper, as above, and leaves it as it
/// was: with changes that haven't been saved, in the same file.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["REAPER"] != nil))
func aRealReaperProjectIsTaken() async throws {
    let app = URL(filePath: ProcessInfo.processInfo.environment["REAPER"]!)
    let run: Reaper.Run = { try await ReaperScripts.run(in: app, $0) }
    try await withDocument { _, folder in
        let sound = folder.appending(path: "One/Bass.wav").path
        func state(_ before: String) async throws -> String {
            let data = try await run { path in
                """
                local r = reaper
                \(before)
                local _, name = r.EnumProjects(-1)
                local f = io.open(\(Reaper.quoted(path)), "w")
                f:write(name, " ", r.IsProjectDirty(0), " ", r.CountTracks(0)) f:close()
                """
            }
            return String(decoding: data, as: UTF8.self)
        }
        let before = try await state(
            """
            for i = r.CountTracks(0) - 1, 0, -1 do r.DeleteTrack(r.GetTrack(0, i)) end
            r.SetEditCurPos(0, false, false)
            r.InsertMedia(\(Reaper.quoted(sound)), 1)
            r.AddRegionOrMarker(0, false, 0.25, 0.25, "Taken", -1, 0)
            r.MarkProjectDirty(0)
            """)
        let sheet = try await Reaper.whole(run)
        #expect(sheet.stems.map { $0.url.lastPathComponent } == ["Bass.wav"])
        #expect(sheet.lanes.flatMap(\.markers).contains { $0.name == "Taken" } && !sheet.tempo.isEmpty)
        #expect(before.hasSuffix(" 1 1"), "\(before)")
        let after = try await state("")
        #expect(after == before)
        _ = try await state("r.DeleteTrack(r.GetTrack(0, 0))")
    }
}
