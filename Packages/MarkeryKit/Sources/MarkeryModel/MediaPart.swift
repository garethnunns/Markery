import Foundation

/// What a clip plays: a file, or the part of a longer one that's this track's.
public struct MediaPart: Hashable, Sendable {
    /// One of the two sides something can be played on.
    public enum Side: String, Sendable { case left, right }

    public var url: URL
    /// Where in the file it starts.
    public var start = Ticks(0)
    /// How much of it there is, or nil for the rest of the file.
    public var length: Ticks?
    /// Where in the track it starts.
    public var time = Ticks(0)
    /// Nil for both.
    public var side: Side?
    /// Which of the file's channels to play, counted from 1: one, or a left and
    /// a right. Nil for the first two, or the only one.
    public var channels: [Int]?
    /// Whether the two are mixed, and played the same on both sides.
    public var isMono = false

    public init(
        _ url: URL, start: Ticks = Ticks(0), length: Ticks? = nil, time: Ticks = Ticks(0), side: Side? = nil,
        channels: [Int]? = nil, isMono: Bool = false
    ) {
        (self.url, self.start, self.length, self.time) = (url, start, length, time)
        (self.side, self.channels, self.isMono) = (side, channels, isMono)
    }

    public init(_ url: URL, clip: Item?, side: Side? = nil) {
        self.init(
            url, start: max(Ticks(0), clip?[.mediaStart] ?? Ticks(0)), length: clip?[.length],
            time: max(Ticks(0), clip?[.time] ?? Ticks(0)), side: side, channels: clip?[.fileChannels],
            isMono: clip?[.mono] == true)
    }

    /// Where in the file the track starts. It's below zero for one that comes in
    /// later than the track does.
    public var offset: Ticks { start - time }

    /// Where in the track it ends, for a file of this length.
    public func end(of file: Ticks) -> Ticks {
        let left = max(Ticks(0), file - start)
        return time + min(left, length ?? left)
    }
}

extension MediaPart.Side: FieldValue {
    public init?(field: Value) { if let text = String(field: field) { self.init(rawValue: text) } else { return nil } }
    public var field: Value { rawValue.field }
}

extension Field where T == MediaPart.Side {
    /// For a file that's only one side of a pair.
    public static var side: Self { .init("side") }
}

extension Field where T == Bool {
    /// A clip whose two channels are mixed to one.
    public static var mono: Self { .init("mono") }
}

extension Field where T == [Int] {
    public static var fileChannels: Self { .init("fileChannels") }
}

extension Project {
    /// Where in its track a clip ends. Nil if its file's length isn't known.
    public func end(of clip: Item) -> Ticks? {
        guard let length = clip[.media].flatMap({ self[$0] })?[.length] else { return nil }
        return MediaPart(URL(filePath: "/"), clip: clip).end(of: length)
    }
}
