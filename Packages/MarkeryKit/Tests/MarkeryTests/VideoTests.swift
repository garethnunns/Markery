import AVFoundation
import AppKit
import MarkeryEngine
import SwiftUI
import Testing

@testable import Markery

/// A silent video that gets lighter.
func writeVideo(_ url: URL, frames: Int, rate: Int32 = 25, size: CGSize = CGSize(width: 64, height: 64)) async throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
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

@MainActor @Test(.enabled(if: AudioDevice.system() != nil)) func theVideoFollowsTheTrack() async throws {
    let layout = Layouts.shared.last
    defer { Layouts.shared.last = layout }
    try await withDocument { document, tracks in
        let video = tracks.appending(path: "Film.mov")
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
        document.offer([tracks.appending(path: "Two.wav")], to: document.track)
        try await wait { document.isScanning }
        #expect(document.plan?.tracks[0].stems[0].replaces == nil && document.plan?.tracks[0].version == nil)
        document.cancelImport()
    }
}

@MainActor @Test func severalVideosAreShownAtOnce() async throws {
    var shown = ShownVideos(try #require(UserDefaults(suiteName: "videos-\(UUID())")))
    let all = ["a", "b", "c"]
    #expect(shown.of(all) == all)
    shown.toggle("b", of: all)
    #expect(shown.of(all) == ["a", "c"] && shown.of(all + ["new"]) == ["a", "c", "new"])
    shown.focus("c", of: all)
    #expect(shown.of(all) == ["c"])
    // the last one stays, and there's one if none of them are chosen
    shown.toggle("c", of: all)
    #expect(shown.of(all) == ["c"] && shown.of(["a", "b"]) == ["a"])
    shown.focus("c", of: all)
    #expect(shown.of(all) == all && shown.of([]).isEmpty)

    // across a wide panel, down a tall one, and two by two in between
    #expect(ShownVideos.columns(2, in: CGSize(width: 1600, height: 450)) == 2)
    #expect(ShownVideos.columns(2, in: CGSize(width: 300, height: 600)) == 1)
    #expect(ShownVideos.columns(4, in: CGSize(width: 1600, height: 900)) == 2)
    #expect(ShownVideos.columns(1, in: .zero) == 1)

    let layout = Layouts.shared.last
    defer { Layouts.shared.last = layout }
    try await withTrack { document in
        let folder = document.url.deletingLastPathComponent()
        let videos = ["Content", "Previs"].map { folder.appending(path: "\($0).mov") }
        for video in videos { try await writeVideo(video, frames: 25) }
        document.offer(videos, to: document.track)
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting || document.transport.isLoading }
        #expect(document.stems.filter(\.isVideo).map(\.name) == ["Content", "Previs"])
        let window = NSWindow(
            contentRect: NSRect(x: -9000, y: 0, width: 800, height: 240), styleMask: [], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: VideoPanel(document: document))
        @MainActor func pictures(_ view: NSView?) -> [VideoView] {
            view.map { ($0 as? VideoView).map { [$0] } ?? $0.subviews.flatMap(pictures) } ?? []
        }
        let end = ContinuousClock.now + .seconds(10)
        try await wait {
            let views = pictures(window.contentView)
            return (views.count < 2 || !views.allSatisfy(\.picture.isReadyForDisplay)) && .now < end
        }
        let views = pictures(window.contentView)
        #expect(views.count == 2 && Set(views.compactMap(\.follower.url)).count == 2)
        #expect(views.allSatisfy { $0.bounds.width == 400 && $0.picture.isReadyForDisplay })
        if let folder = ProcessInfo.processInfo.environment["PICTURES"], let view = window.contentView {
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder + "/videos.png"))
        }
        window.contentView = nil
    }
}

@MainActor @Test func aVideoIsCopiedInSmaller() async throws {
    try await withDocument { document, tracks in
        let video = tracks.appending(path: "Film.mp4.mov")
        try await writeVideo(video, frames: 50, size: CGSize(width: 2560, height: 1440))
        let before = try Data(contentsOf: video)
        document.offer([video])
        try await wait { document.isScanning }
        document.plan?.tracks[0].stems[0].smaller = .small
        document.performImport()
        try await wait { document.isImporting || document.shrinking != nil }
        #expect(document.error == nil && document.undoLabel == "Copy Film.mp4.mov at 720p")
        let media = try #require(document.project.all(.media).first)
        #expect(media[.path] == nil && media[.file]?.hasPrefix("Video/") == true)
        #expect(try #require(media[.size]) < before.count && (try Data(contentsOf: video)) == before)
        let asset = AVURLAsset(url: try #require(document.url(of: media)))
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 1280, height: 720))
        #expect(abs(try await asset.load(.duration).seconds - 2) < 0.001)
        #expect(document.mediaRows().map(\.place) == [.copied])
        document.undo()
        #expect(document.mediaRows().map(\.place) == [.linked] && document.mediaRows()[0].name == "Film.mp4.mov")

        // from the media manager, and stopped
        document.shrink(document.project.all(.media), to: .large)
        #expect(document.shrinking != nil && !document.canLock)
        document.cancelShrinking()
        #expect(document.shrinking == nil && document.mediaRows().map(\.place) == [.linked])
    }
}
