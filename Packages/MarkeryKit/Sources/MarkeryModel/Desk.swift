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
    /// Which of the page's executors its sequences go on, by what they're from:
    /// a lane's id, or `sections` or `lyrics`. 0 is none of them, and those that
    /// aren't here get the next that's free.
    public var executors: [String: Int] = [:]

    public init(
        name: String = "", short: String = "", page: Int? = nil, sequence: Int? = nil, executors: [String: Int] = [:]
    ) {
        (self.name, self.short, self.page, self.sequence) = (name, short, page, sequence)
        self.executors = executors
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
                    page: track[.deskPage], sequence: track[.deskSequence],
                    executors: executors(of: track))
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

    // MARK: Executors

    /// Something that goes on an executor.
    public struct Seated {
        /// Which row it goes in.
        public enum Kind: Sendable { case sections, lyrics, curve, other }
        var source: String
        var kind: Kind

        public init(_ source: String, _ kind: Kind) { (self.source, self.kind) = (source, kind) }
    }

    /// The sections have a fader in the 200s, with the lyrics after them. Curves
    /// are in the row above, or they'd move a motorised fader all the way through.
    /// The rest go in the row of keys, then the top one, then the next wing along.
    private static let faders = Array(201...290)
    private static let curves = Array(301...390)
    private static let keys = [101...115, 401...415, 116...190].flatMap(Array.init)

    /// Where each goes: where it's kept, or else the sections on 201, lyrics on
    /// 202, curves from 301 and the rest from 101. 0 is nowhere.
    public static func seats(_ all: [Seated], kept: [String: Int], around taken: Set<Int>) -> [String: Int] {
        var seats: [String: Int] = [:]
        var used = taken
        for one in all {
            guard let own = kept[one.source], own == 0 || !seats.values.contains(own) else { continue }
            seats[one.source] = own
            used.insert(own)
        }
        for one in all where seats[one.source] == nil {
            let row =
                switch one.kind {
                case .sections: faders
                case .lyrics: Array(faders.dropFirst())
                case .curve: curves
                case .other: keys
                }
            let free = row.first { !used.contains($0) } ?? 0
            seats[one.source] = free
            used.insert(free)
        }
        return seats
    }

    private static func executors(of track: Item) -> [String: Int] {
        let pairs = (track[.deskExecutors] ?? []).compactMap { text -> (String, Int)? in
            let words = text.split(separator: " ", maxSplits: 1)
            guard words.count == 2, let number = Int(words[0]), number >= 0 else { return nil }
            return (String(words[1]), number)
        }
        return Dictionary(pairs) { first, _ in first }
    }

    /// As it's kept: `101 <lane>`.
    public static func written(_ executors: [String: Int]) -> [String]? {
        let all = executors.sorted { ($0.value, $0.key) < ($1.value, $1.key) }.map { "\($0.value) \($0.key)" }
        return all.isEmpty ? nil : all
    }

    /// All but its executors, which are changed apart from the rest.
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

extension Field where T == [String] {
    public static var deskExecutors: Self { .init("grandMA3Executors") }
}
