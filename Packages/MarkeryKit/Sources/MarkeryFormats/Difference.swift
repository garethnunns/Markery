import Foundation

/// One thing that isn't the same here and in another program that a track is
/// synced with.
public struct Difference: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable { case new, changed, deleted }
    /// Which of them changed it.
    public enum From: Sendable { case markery, there, both }
    /// Makes the other as Markery is, or Markery as the other is, or neither.
    public enum Way: Sendable { case send, bring, leave }
    public enum What: Hashable, Sendable {
        case start, event, time, cue, curve, lane, markers
        /// Where it is on the track's page in grandMA3.
        case executor
        case name(Double)
        case inFade(Double)
        case outFade(Double)
        /// Of a marker or region in Reaper.
        case text, length, colour, home
    }
    public var id: String
    public var source: String
    /// The lane's name, or nothing for the track itself.
    public var lane: String
    public var what: What
    public var kind: Kind
    public var from: From
    /// What it's about: a cue, or a time.
    public var title: String
    public var markery: String?
    public var there: String?
    public var ways: [Way] = [.send, .bring, .leave]
    /// What's done if nobody says.
    public var way = Way.leave
    /// It goes with another, as the end of a new hit does.
    public var follows: String?
    /// Which events, by their places in both tracks.
    var ours: Int?
    var theirs: Int?

    /// What's being done about it, or the one it goes with.
    public func way(in ways: [String: Way]) -> Way { ways[follows ?? id] ?? way }

    /// What to do about what's left once some have been brought in. Something
    /// that wasn't there before has changed because of it, so it's sent.
    public static func ways(for left: [Self], after all: [Self], _ ways: [String: Way]) -> [String: Way] {
        let known = Dictionary(all.map { ($0.id, $0.way(in: ways)) }) { first, _ in first }
        return Dictionary(
            left.map { one in
                let way = known[one.id] ?? (one.from == .there ? .leave : .send)
                return (one.id, way == .bring ? .leave : way)
            }
        ) { first, _ in first }
    }

    /// 1:02.35
    static func clock(_ time: Double) -> String {
        let hundredths = Int((max(0, time) * 100).rounded())
        return String(format: "%d:%02d.%02d", hundredths / 6_000, hundredths / 100 % 60, hundredths % 100)
    }
}
