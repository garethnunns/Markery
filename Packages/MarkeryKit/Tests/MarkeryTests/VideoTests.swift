import AVFoundation
import AppKit
import MarkeryEngine
import Testing

@testable import Markery

/// A silent video that gets lighter.
func writeVideo(_ url: URL, frames: Int, rate: Int32 = 25) async throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
        ])
    writer.add(input)
    try #require(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<frames {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &made)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        let shade = Int32(frame * 255 / max(1, frames - 1))
        memset(CVPixelBufferGetBaseAddress(buffer)!, shade, CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: rate))
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
}

@MainActor @Test(.enabled(if: AudioDevice.system() != nil)) func theVideoFollowsTheSong() async throws {
    let layout = Layouts.shared.last
    defer { Layouts.shared.last = layout }
    try await withDocument { document, songs in
        let video = songs.appending(path: "Film.mov")
        try await writeVideo(video, frames: 250)
        document.offer([video])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting || document.transport.isLoading }
        let transport = document.transport
        #expect(document.stems.first?.isVideo == true && document.layout.shows(.video))
        #expect(transport.problem == nil && abs(transport.length - 10) < 0.05, "it plays, with no sound of its own")

        let follower = VideoFollower(transport)
        follower.show(document.stems[0].part)
        @MainActor func off() -> Double { follower.player.currentTime().seconds - transport.position }
        @MainActor func settle(within most: Double, rate: Float = 0) async throws {
            // A busy computer can take seconds over one turn, so it's given
            // enough of them as well as long enough.
            let end = ContinuousClock.now + .seconds(10)
            var turns = 0
            repeat {
                turns += 1
                follower.follow()
                try await Task.sleep(for: .milliseconds(20))
            } while (follower.player.currentItem?.status != .readyToPlay || abs(off()) > most
                || follower.player.rate != rate) && (.now < end || turns < 200)
            #expect(abs(off()) <= most, "\(off())")
            #expect(follower.player.rate == rate)
        }
        transport.seek(to: 4)
        try await settle(within: 0.002)
        transport.scrub = 6.5
        try await settle(within: 0.002)
        transport.scrub = nil
        transport.play()
        try await wait { transport.position < 4.1 }
        try await settle(within: 0.04, rate: 1)
        // and back, as a loop does
        transport.seek(to: 1)
        try await settle(within: 0.04, rate: 1)
        #expect(transport.position < 5)
        transport.pause()
        try await settle(within: 0.002)
        follower.close()

        let view = VideoView(document) { #expect(!$0) }
        let window = NSWindow(
            contentRect: NSRect(x: -9000, y: 0, width: 200, height: 200), styleMask: [], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.show(document.stems[0].part)
        let end = ContinuousClock.now + .seconds(10)
        try await wait { !view.picture.isReadyForDisplay && .now < end }
        #expect(view.picture.isReadyForDisplay, "there's a frame to show")
        window.contentView = nil
        #expect(view.follower.url == nil, "and it's let go of")

        // a new mix isn't taken for a new video
        document.offer([songs.appending(path: "Two.wav")], to: document.song)
        try await wait { document.isScanning }
        #expect(document.plan?.songs[0].stems[0].replaces == nil && document.plan?.songs[0].version == nil)
        document.cancelImport()
    }
}
