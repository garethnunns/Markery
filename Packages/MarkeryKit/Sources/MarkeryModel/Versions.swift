import Foundation

extension ImportPlan {
    /// The audio's to be a new version of a song that's there.
    public struct Version: Hashable, Sendable {
        public var name: String
        /// The stems it has none of its own for are the ones there are now.
        public var keepsOthers = true
        public init(name: String) { self.name = name }
    }
}

extension ImportPlan.Song {
    /// The stems that'll have a track of their own.
    public var added: [ImportPlan.Stem] { stems.filter { version == nil || $0.replaces == nil } }

    /// Works out which of the song's tracks each stem is a new version of: the
    /// one of its name, or its type if there's only one.
    public mutating func match(in project: Project) {
        for place in stems.indices { stems[place].replaces = nil }
        guard let existing else { return nameMain(isAlone: true) }
        var left = project.all(.track, of: .song, existing).sorted(by: .order)
        let clips = project.versions(of: existing).flatMap { project.all(.clip, of: .version, $0.id) }
        let videos = Set(
            clips.filter { $0[.media].flatMap { project[$0] }?.isVideo == true }.compactMap { $0[.track] })
        func take(_ place: Int, _ isIt: (Item) -> Bool) {
            guard stems[place].replaces == nil else { return }
            // a mix isn't a new version of the video
            let found = left.filter { videos.contains($0.id) == stems[place].file.isVideo && isIt($0) }
            guard found.count == 1 else { return }
            stems[place].replaces = found[0].id
            left.removeAll { $0.id == found[0].id }
        }
        let names = stems.map(\.name)
        for place in stems.indices {
            take(place) { ($0[.name] ?? "").localizedCaseInsensitiveCompare(names[place]) == .orderedSame }
        }
        for place in stems.indices {
            guard let type = stems[place].stemType, stems.count(where: { $0.stemType == type }) == 1 else { continue }
            take(place) { $0[.stemType] == type }
        }
        // a whole mix is named after the song, and whatever's been done to it
        for isVideo in [false, true] {
            let plain = stems.indices.filter {
                StemType.isWhole(stems[$0].stemType) && stems[$0].replaces == nil && stems[$0].file.isVideo == isVideo
            }
            if plain.count == 1 { take(plain[0]) { StemType.isWhole($0[.stemType]) } }
        }
        nameMain(isAlone: left.allSatisfy { $0[.stemType] == StemType.timecode.id || videos.contains($0.id) })
    }

    /// Whether it looks like a new version, rather than more stems: the song
    /// has all of them already.
    public var looksLikeVersion: Bool { !stems.isEmpty && stems.allSatisfy { $0.replaces != nil } }
}

extension Project {
    public func versions(of song: String) -> [Item] { all(.version, of: .song, song).sorted(by: .order) }

    /// The number after the last that's a number.
    public func nextVersion(of song: String) -> String {
        let versions = versions(of: song)
        return "\((versions.compactMap { $0[.name].flatMap(Int.init) }.max() ?? versions.count) + 1)"
    }

    /// What takes a version away, with the stems that are only in it. Nil for
    /// the last one, or the one in use.
    public func removing(version: Item) -> [Change]? {
        guard let song = version[.song], self[song]?[.version] != version.id, versions(of: song).count > 1 else {
            return nil
        }
        let others = Set(versions(of: song).map(\.id)).subtracting([version.id])
        let clips = all(.clip, of: .version, version.id)
        let kept = Set(others.flatMap { all(.clip, of: .version, $0) }.compactMap { $0[.track] })
        let tracks = Set(clips.compactMap { $0[.track] }).subtracting(kept)
        return [.remove(version.id)] + clips.map { .remove($0.id) } + tracks.sorted().map { .remove($0) }
    }
}
