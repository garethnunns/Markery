/// What a track is called in grandMA3, and where it goes there.
public struct Desk: Hashable, Sendable {
    /// Of its timecode, its page and the sequence of its sections.
    public var name = ""
    /// What its other sequences start with, as grandMA3 only has one of each
    /// name: `HO` makes `HO_Kick`. Empty, a kick is shared by all tracks.
    public var short = ""
    public var page: Int?
    /// The number of its first sequence.
    public var sequence: Int?

    public init(name: String = "", short: String = "", page: Int? = nil, sequence: Int? = nil) {
        (self.name, self.short, self.page, self.sequence) = (name, short, page, sequence)
    }

    /// All the tracks', by their ids. Those that haven't been named are given
    /// names of their own, going by what they're called.
    public static func all(in project: Project) -> [String: Desk] {
        let tracks = project.all(.track).sorted { $0.id < $1.id }
        var taken = Set(tracks.compactMap { $0[.deskShort]?.lowercased() })
        return Dictionary(
            uniqueKeysWithValues: tracks.map { track in
                let name = track[.name] ?? ""
                var desk = Desk(
                    name: track[.deskName] ?? Self.name(for: name), short: track[.deskShort] ?? "",
                    page: track[.deskPage], sequence: track[.deskSequence])
                if track[.deskShort] == nil {
                    desk.short = Self.short(for: name, besides: taken)
                    taken.insert(desk.short.lowercased())
                }
                return (track.id, desk)
            })
    }

    /// "Don't Stop (Live)" is `Dont_Stop_Live`.
    static func name(for track: String) -> String {
        track.replacing("/", with: "-").split { $0.isWhitespace || $0 == "_" }
            .map { $0.filter { $0.isLetter || $0.isNumber || $0 == "-" } }
            .filter { $0.contains { $0.isLetter || $0.isNumber } }.joined(separator: "_")
    }

    /// Its initials, with more of its first word if they're another's.
    static func short(for track: String, besides taken: Set<String>) -> String {
        let words = StemType.words(in: track.filter { $0 != "'" && $0 != "’" }).map { $0.uppercased() }
        guard let first = words.first else { return "" }
        let rest = words.dropFirst().map { $0.allSatisfy(\.isNumber) ? $0 : String($0.prefix(1)) }.joined()
        let whole = first.allSatisfy(\.isNumber)
        for count in (whole ? first.count : 1)...first.count {
            let short = first.prefix(count) + rest
            if !taken.contains(short.lowercased()) { return String(short) }
        }
        return (2...).lazy.map { "\(first)\(rest)\($0)" }.first { !taken.contains($0.lowercased()) }!
    }

    public func change(of track: String) -> Change {
        Change(track).setting(.deskName, name).setting(.deskShort, short)
            .setting(.deskPage, page).setting(.deskSequence, sequence)
    }
}

extension Field where T == String {
    public static var deskName: Self { .init("grandMA3Name") }
    public static var deskShort: Self { .init("grandMA3Short") }
    /// What was the same in both when they were last synced.
    public static var deskSynced: Self { .init("grandMA3Synced") }
    public static var reaperSynced: Self { .init("reaperSynced") }
}

extension Field where T == Int {
    public static var deskPage: Self { .init("grandMA3Page") }
    public static var deskSequence: Self { .init("grandMA3Sequence") }
}
