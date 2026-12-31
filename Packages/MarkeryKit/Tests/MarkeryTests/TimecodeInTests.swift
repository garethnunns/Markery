import AVFAudio
import Foundation
import MarkeryEngine
import MarkeryModel
import Testing

@testable import Markery

@MainActor @Test func timecodeFindsItsTrack() async throws {
    try await withDocument { document, tracks in
        document.offer([tracks])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        let list = try #require(document.lists.first)
        let all = document.rows(in: list).map(\.track)
        #expect(all.map { $0[.name] } == ["One", "Three", "Two"])
        // only the one that's chosen can start at midnight without being told to
        #expect(document.track(at: 0.25)?.track.id == all[0].id && document.track(at: 0.75) == nil)
        document.choose(track: all[1])
        document.setStartTimecode("01:00:00:00")
        document.choose(track: all[2])
        // starts part way through the one before
        document.setStartTimecode("01:00:00:05")
        #expect(document.track(at: 3600.1)?.track.id == all[1].id)
        #expect(document.track(at: 3600.3)?.track.id == all[2].id)
        #expect(document.track(at: 3600.8) == nil && document.track(at: 0.25) == nil)

        // a stop moves the playhead there, once
        let follower = TimecodeFollower()
        let code = Timecode("01:00:00:03", rate: .fps25)!
        follower.follow(.stopped(code), in: document, at: 1)
        try await wait { document.transport.isLoading }
        follower.follow(.stopped(code), in: document, at: 1)
        #expect(document.track?.id == all[1].id && abs(document.transport.position - 0.12) < 1e-6)
        document.transport.seek(to: 0.3)
        follower.follow(.stopped(code), in: document, at: 2)
        #expect(document.transport.position == 0.3, "it can be moved away again")
        follower.follow(.starting(code), in: document, at: 2)
        #expect(document.transport.position == 0.3)
        // wound at twice the speed it goes along, without playing
        try await wait { document.transport.isLoading }
        follower.follow(.running(seconds: 3600.15, speed: 2, rate: .fps25), in: document, at: 3)
        #expect(abs(document.transport.position - 0.15) < 1e-6 && !document.transport.isPlaying)
    }
}
