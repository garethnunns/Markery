import AVFoundation
import MarkeryModel
import UniformTypeIdentifiers

/// The sound and video in some files and folders.
public struct MediaScan: Sendable {
    public var files: [MediaFile] = []
    /// Sound and video that couldn't be read. Anything else is passed over.
    public var unreadable: [URL] = []

    /// Looks in folders, and the folders in them. Opens each file, so it's not
    /// for the main thread.
    public init(_ urls: [URL]) async {
        for url in urls.flatMap(Self.files(in:)) {
            guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .audiovisualContent) else {
                continue
            }
            if let file = await Self.read(url, mayHavePicture: !type.conforms(to: .audio)) {
                files.append(file)
            } else {
                unreadable.append(url)
            }
        }
    }

    private static func files(in url: URL) -> [URL] {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return [url] }
        let inside = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        return (inside?.compactMap { $0 as? URL } ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.path < $1.path }
    }

    private static func read(_ url: URL, mayHavePicture: Bool) async -> MediaFile? {
        // The engine's own reader first: what it says is what will be played.
        if let about = try? AudioFile.about(url), about.frames > 0, !mayHavePicture {
            let timecode = TimecodeRun.channels(in: url)
            let isLong = Double(about.frames) / about.rate >= 1_200
            return MediaFile(
                url: url, isVideo: false, length: Ticks(frames: about.frames, rate: about.rate),
                sampleRate: Int(about.rate), channels: about.channels, timecode: timecode,
                start: isLong ? nil : await StartFinder.start(of: url, timecode: timecode, picture: nil))
        }
        let asset = AVURLAsset(url: url)
        guard let length = try? await asset.load(.duration), length.isNumeric, length > .zero else { return nil }
        let pictures = try? await asset.loadTracks(withMediaType: .video)
        let sound = try? await asset.loadTracks(withMediaType: .audio).first?.load(.formatDescriptions).first
        let format = sound?.audioStreamBasicDescription
        guard pictures?.isEmpty == false || format != nil else { return nil }
        let timecode = TimecodeRun.channels(in: url)
        return MediaFile(
            url: url, isVideo: pictures?.isEmpty == false, length: Ticks(seconds: length.seconds),
            sampleRate: Int(format?.mSampleRate ?? 0), channels: Int(format?.mChannelsPerFrame ?? 0),
            timecode: timecode,
            // a whole show starts and stops, and has all its tracks' own
            start: length.seconds >= 1_200
                ? nil : await StartFinder.start(of: url, timecode: timecode, picture: asset))
    }
}

extension Ticks {
    /// The nearest tick, for a rate that doesn't divide a second's.
    init(frames: Int64, rate: Double) {
        let whole = Int64(rate)
        if Double(whole) == rate, whole > 0, Self.perSecond % whole == 0 {
            self.init(samples: frames, rate: Int(whole))
        } else {
            self.init(seconds: Double(frames) / rate)
        }
    }
}
