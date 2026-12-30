import AVFAudio
import Foundation
import MarkeryEngine
import MarkeryModel
import Testing

@testable import Markery

@MainActor @Test func timecodeFindsItsSong() async throws {
    try await withDocument { document, songs in
        document.offer([songs])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        let list = try #require(document.lists.first)
        let all = document.rows(in: list).map(\.song)
        #expect(all.map { $0[.name] } == ["One", "Three", "Two"])
        // only the one that's chosen can start at midnight without being told to
        #expect(document.song(at: 0.25)?.song.id == all[0].id && document.song(at: 0.75) == nil)
        document.choose(song: all[1])
        document.setStartTimecode("01:00:00:00")
        document.choose(song: all[2])
        // starts part way through the one before
        document.setStartTimecode("01:00:00:05")
        #expect(document.song(at: 3600.1)?.song.id == all[1].id)
        #expect(document.song(at: 3600.3)?.song.id == all[2].id)
        #expect(document.song(at: 3600.8) == nil && document.song(at: 0.25) == nil)

        // a stop moves the playhead there, once
        let follower = TimecodeFollower()
        let code = Timecode("01:00:00:03", rate: .fps25)!
        follower.follow(.stopped(code), in: document, at: 1)
        try await wait { document.transport.isLoading }
        follower.follow(.stopped(code), in: document, at: 1)
        #expect(document.song?.id == all[1].id && abs(document.transport.position - 0.12) < 1e-6)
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
