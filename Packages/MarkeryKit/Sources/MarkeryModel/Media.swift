import CryptoKit
import Foundation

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
    public func copyMedia(_ file: URL) throws -> Change {
        guard canEdit else { throw ProjectError.readOnly }
        let folder = url.appending(path: "media")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: ".\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: copy) }
        try FileManager.default.copyItem(at: file, to: copy)
        // The copy's, in case the original is still being written.
        let sha256 = try Self.fingerprint(of: copy)
        let change = try media(file, contents: copy).setting(.sha256, sha256)
        let place = stored(sha256, file.pathExtension)
        if !FileManager.default.fileExists(atPath: place.path) { try FileManager.default.moveItem(at: copy, to: place) }
        return change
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
        return Change(media.id, try copyMedia(file).fields.filter { $0.key == "sha256" })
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
        if let sha256 = media[.sha256] {
            let copy = stored(sha256, media[.fileExtension] ?? "")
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

    private func stored(_ sha256: String, _ type: String) -> URL {
        url.appending(path: "media/\(sha256)" + (type.isEmpty ? "" : ".\(type.lowercased())"))
    }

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
