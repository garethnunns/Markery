import AVFoundation
import AppKit
import MarkeryFormats
import MarkeryModel

extension Document {
    /// Writes a track for Premiere or After Effects, the size of its video.
    /// Audio that's kept in this project goes in a folder beside it.
    func write(_ sheet: TrackSheet, for editor: Destination, to url: URL, video: URL?) async throws {
        let paths = try copyAudio(of: sheet, beside: url)
        let folder = url.deletingLastPathComponent()
        var settings = EditSettings { stem in paths[stem.url].map { folder.appending(path: $0) } ?? stem.url }
        if let video, let size = await Self.size(of: video) {
            (settings.width, settings.height) = (Int(size.width), Int(size.height))
        }
        if editor == .premiere, sheet.lanes.contains(where: { !$0.markers.isEmpty }) {
            settings.clear = try Self.clear(settings.width, settings.height, beside: url)
        }
        let text = editor == .premiere ? sheet.premiere(settings) : try sheet.afterEffects(settings)
        try Data(text.utf8).write(to: url, options: .atomic)
        // a sequence can't have captions in it
        if editor == .premiere, !sheet.lyrics.isEmpty {
            let name = url.deletingPathExtension().lastPathComponent + " Lyrics.srt"
            try Data(sheet.subtitles.utf8).write(
                to: url.deletingLastPathComponent().appending(path: name), options: .atomic)
        }
    }

    /// A clear picture, in the folder that audio goes in.
    private static func clear(_ width: Int, _ height: Int, beside url: URL) throws -> URL {
        let folder = url.deletingPathExtension().lastPathComponent + " Audio"
        let there = url.deletingLastPathComponent().appending(path: folder)
        let file = there.appending(path: "Clear \(width)x\(height).png")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        guard
            let picture = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let data = picture.representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: there, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        return file
    }

    /// As it's shown: one filmed on its side is stored the other way.
    private nonisolated static func size(of video: URL) async -> CGSize? {
        guard let track = try? await AVURLAsset(url: video).loadTracks(withMediaType: .video).first,
            let (size, turn) = try? await track.load(.naturalSize, .preferredTransform)
        else { return nil }
        let shown = size.applying(turn)
        return abs(shown.width) >= 1 && abs(shown.height) >= 1
            ? CGSize(width: abs(shown.width).rounded(), height: abs(shown.height).rounded()) : nil
    }
}
