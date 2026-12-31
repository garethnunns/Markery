import Foundation
import MarkeryModel
import Testing

@testable import Markery

@MainActor @Test func channelsAreSplit() async throws {
    try await withTrack { document in
        let stem = try #require(document.stems.first { !$0.isTimecode })
        let media = try #require(stem.media)
        let count = document.stems.count
        document.set(.output, "3", of: stem, "Change output of")
        @MainActor func split(_ timecode: [Int], of channels: Int = 2) {
            document.edit(
                "Split channels",
                document.project.splitting(
                    stem: stem.id, media: media.id, channels: channels, timecode: timecode))
        }

        // timecode on the right, which mustn't go where the music did
        split([2])
        #expect(document.stems.count == count + 1)
        let timecode = try #require(document.stems.first { $0.isTimecode })
        #expect(timecode.channels == [2] && timecode.output == nil && timecode.media?.id == media.id)
        #expect(document.stems.first { $0.id == stem.id }?.channels == [1])
        document.undo()
        #expect(document.stems.count == count && !document.stems.contains(where: \.isTimecode))

        // none, so one for each
        split([])
        let made = document.stems.filter { $0.media?.id == media.id }
        #expect(made.map(\.channels) == [[1], [2]] && made[1].name == stem.name + " 2")
        document.undo()

        split([3], of: 4)
        #expect(document.stems.first { $0.id == stem.id }?.channels == [1, 2], "the sound stays together")
        document.undo()
        split([1, 2])
        #expect(document.stems.count == count && document.stems.first { $0.id == stem.id }?.isTimecode == true)
        document.undo()

        let clip = try #require(document.stems.first { $0.id == stem.id }?.clip)
        document.edit("Mono", [Change(clip.id).setting(.mono, true)])
        let mono = try #require(document.stems.first { $0.id == stem.id })
        #expect(mono.isMono && !mono.isStereo && mono.part?.isMono == true)
    }
}
