import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// What a copied file is for, to name its folder after.
public struct MediaTrack: Sendable {
    let name: String
    let isShow: Bool

    public init(name: String, isShow: Bool) { (self.name, self.isShow) = (name, isShow) }

    public init(_ track: Item) { self.init(name: track[.name] ?? "", isShow: track[.show] == true) }
}

extension Project {
    /// Where there are copies of the same file, removed ones too.
    fileprivate func copies(of sha256: String) -> [String] {
        items.values.filter { $0[.sha256] == sha256 }.compactMap { $0[.file] }.sorted()
    }

    /// The track that plays a file: the show record, if one does.
    fileprivate func track(playing media: String) -> MediaTrack? {
        let tracks = all(.clip, of: .media, media).compactMap { clip in
            clip[.stem].flatMap { self[$0]?[.track] }.flatMap { self[$0] }
        }.filter { !$0.isRemoved }.sorted(by: .name)
        return (tracks.first { $0[.show] == true } ?? tracks.first).map { MediaTrack($0) }
    }
}

/// Where a project's media is: copied into it, or linked where it was.
extension ProjectFile {
    public enum MediaState: Equatable {
        case found(URL)
        /// Not where it was, or on a drive that isn't there.
        case missing
        /// There's a file there, but not the one that was added.
        case changed(URL)
    }

    /// The SHA-256 of a file, which is how media is known.
    public static func fingerprint(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let data = try handle.read(upToCount: 1 << 20), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) {}
        return text(hash.finalize())
    }

    /// The SHA-256 of a megabyte from the start, middle and end of a file, or
    /// of all of one up to three. A recording of a whole show can be hundreds
    /// of gigabytes, which is too long to wait for just to link to it.
    public static func sample(of file: URL) throws -> String {
        let size = try size(of: file)
        let piece = 1 << 20
        if size <= 3 * piece { return try fingerprint(of: file) }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        for start in [0, size / 2, size - piece] {
            try handle.seek(toOffset: UInt64(start))
            hash.update(data: try handle.read(upToCount: piece) ?? Data())
        }
        return text(hash.finalize())
    }

    private static func text(_ hash: SHA256.Digest) -> String {
        hash.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }

    /// Copies a file into the project, and answers the change that adds it.
    /// On the same disk the copy takes no more room, as the Mac shares it.
    /// It's named so that somebody watching it sync can tell what it is.
    public func copyMedia(_ file: URL, named name: String? = nil, for track: MediaTrack? = nil) throws -> Change {
        guard canEdit else { throw ProjectError.readOnly }
        let folder = url.appending(path: "media")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: ".\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: copy) }
        try FileManager.default.copyItem(at: file, to: copy)
        // The copy's, in case the original is still being written.
        let sha256 = try Self.fingerprint(of: copy)
        let change = try media(file, contents: copy).setting(.name, name ?? file.lastPathComponent)
            .setting(.sha256, sha256)
        if let known = project.copies(of: sha256).first(where: {
            FileManager.default.fileExists(atPath: stored($0).path)
        }) {
            return change.setting(.file, known)
        }
        let path = Self.path(name ?? file.lastPathComponent, sha256, for: track)
        let place = stored(path)
        if !FileManager.default.fileExists(atPath: place.path) {
            try FileManager.default.createDirectory(
                at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: copy, to: place)
        }
        return change.setting(.file, path)
    }

    /// `Audio/Paper Lanterns/Paper Lanterns - Kick 1eca9f23.wav`. The track is in
    /// both, as sync services often only show the file's own name. The start of its
    /// fingerprint keeps it apart from another Kick, added here or on another computer.
    static func path(_ name: String, _ sha256: String, for track: MediaTrack?) -> String {
        let (name, type) = ((name as NSString).deletingPathExtension, (name as NSString).pathExtension.lowercased())
        let isVideo = UTType(filenameExtension: type)?.conforms(to: .movie) ?? false
        let kind = track?.isShow == true ? "Show Records" : isVideo ? "Video" : "Audio"
        let (folder, own) = (track.map { tidy($0.name) }, tidy(name))
        let isNamed = folder.map { own.localizedCaseInsensitiveContains($0) } ?? true
        let file = "\(isNamed ? own : "\(folder!) - \(own)") \(sha256.prefix(8))" + (type.isEmpty ? "" : ".\(type)")
        return ([kind] + (folder.map { [$0] } ?? []) + [file]).joined(separator: "/")
    }

    /// A name that the Mac, Windows and sync services can all have for a file.
    private static func tidy(_ name: String) -> String {
        var name = name.precomposedStringWithCanonicalMapping
            .map { "/\\:*?\"<>|".contains($0) || $0.isNewline ? "-" : String($0) }.joined()
        while name.utf8.count > 120 { name.removeLast() }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespaces))
        return name.isEmpty ? "Untitled" : name
    }

    /// Links to a file where it is, and answers the change that adds it. Quick,
    /// however long the file.
    public func linkMedia(_ file: URL) throws -> Change {
        try media(file, contents: file).setting(.path, path(to: file))
    }

    /// Copies linked media into the project, to share it or take it away, and
    /// answers the change that says so.
    public func collect(_ media: Item) throws -> Change {
        guard case .found(let file) = try check(media) else { throw ProjectError.mediaIsMissing }
        let copy = try copyMedia(file, named: media[.name], for: project.track(playing: media.id))
        return Change(media.id, copy.fields.filter { ["sha256", "file"].contains($0.key) })
    }

    /// Has media play a smaller copy of its file, kept in the project, and
    /// answers the change that says so. The file it was linked to is left alone.
    public func swap(_ media: Item, for smaller: URL) throws -> Change {
        let name = ((media[.name] ?? "Video") as NSString).deletingPathExtension + ".\(smaller.pathExtension)"
        var change = Change(
            media.id, try copyMedia(smaller, named: name, for: project.track(playing: media.id)).fields)
        change.fields["kind"] = nil
        return change.setting(.path, nil)
    }

    /// Links media to where its file has gone, if that's the same file: the
    /// change that says so, or nil if it isn't.
    public func relink(_ media: Item, to file: URL) throws -> Change? {
        guard try Self.size(of: file) == media[.size], try Self.sample(of: file) == media[.sample] else { return nil }
        return Change(media.id).setting(.path, path(to: file))
    }

    /// Finds media at once, going by its size. A copy in the project comes
    /// before a link.
    public func find(_ media: Item) -> MediaState {
        if let path = media[.file] {
            let copy = stored(path)
            if FileManager.default.fileExists(atPath: copy.path) { return .found(copy) }
        }
        guard let file = linked(media) else { return .missing }
        guard let size = try? Self.size(of: file) else { return .missing }
        return size == media[.size] ? .found(file) : .changed(file)
    }

    /// Where a link goes, whether or not there's anything there.
    public func linked(_ media: Item) -> URL? {
        media[.path].map { URL(filePath: $0, relativeTo: folder).standardizedFileURL }
    }

    /// Where a file's waveform is kept, for everyone who opens the project, even
    /// without the file. It may not have been made yet.
    public func waveform(of media: Item, channels: [Int]? = nil) -> URL? {
        let which = channels.map { "-" + $0.map(String.init).joined(separator: "-") } ?? ""
        return media[.sample].map { url.appending(path: "waveforms/\($0)\(which).peaks") }
    }

    /// Whether media is still what was added: to the last byte if it's been
    /// copied, or going by its sample if it's only linked.
    public func check(_ media: Item) throws -> MediaState {
        guard case .found(let file) = find(media) else { return find(media) }
        let same =
            if let sha256 = media[.sha256] { try Self.fingerprint(of: file) == sha256 } else {
                try Self.sample(of: file) == media[.sample]
            }
        return same ? .found(file) : .changed(file)
    }

    private func media(_ file: URL, contents: URL) throws -> Change {
        Change(new: .media).setting(.fileExtension, file.pathExtension.lowercased())
            .setting(.name, file.lastPathComponent).setting(.size, try Self.size(of: contents))
            .setting(.sample, try Self.sample(of: contents))
    }

    static func size(of file: URL) throws -> Int {
        try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int ?? 0
    }

    private func stored(_ path: String) -> URL { url.appending(path: "media/\(path)") }

    /// The folder the project is in, which links are from.
    private var folder: URL { url.standardizedFileURL.deletingLastPathComponent() }

    /// From the project's folder, so both can be moved together, or the whole
    /// path for a file on another drive.
    func path(to file: URL) -> String {
        let file = file.standardizedFileURL
        let volume = { (url: URL) in
            // one that's missing is on the drive its folder is on
            var there = url
            while there.pathComponents.count > 1, !FileManager.default.fileExists(atPath: there.path) {
                there.deleteLastPathComponent()
            }
            return try? there.resourceValues(forKeys: [.volumeURLKey]).volume
        }
        guard volume(file) == volume(folder) else { return file.path }
        let from = folder.pathComponents
        let to = file.pathComponents
        let shared = zip(from, to).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: from.count - shared) + to[shared...]).joined(separator: "/")
    }
}
