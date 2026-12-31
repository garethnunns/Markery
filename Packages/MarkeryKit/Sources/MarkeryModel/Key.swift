/// The key a track is in.
public struct Key: Hashable, Sendable {
    /// From 0 for C, up to 11 for B.
    public let note: Int
    public let isMinor: Bool

    public init(_ note: Int, isMinor: Bool) { (self.note, self.isMinor) = (note, isMinor) }

    public static let all = [false, true].flatMap { isMinor in (0..<12).map { Key($0, isMinor: isMinor) } }

    // As they're mostly written: E flat major, but D sharp or E flat minor.
    private static let major = ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
    private static let minor = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "G#", "A", "Bb", "B"]

    /// As it's saved: `F#m`.
    public var code: String { isMinor ? Self.minor[note] + "m" : Self.major[note] }
    public var name: String {
        let note = (isMinor ? Self.minor : Self.major)[note]
        return note.replacing("#", with: "♯").replacing("b", with: "♭") + (isMinor ? " minor" : " major")
    }

    /// Any way of writing the same note: `A#m` is `Bbm`.
    public init?(_ code: String) {
        var rest = Substring(code)
        guard let letter = rest.popFirst(), let place = "C D EF G A B".firstIndex(of: letter), letter != " " else {
            return nil
        }
        var note = "C D EF G A B".distance(from: "C D EF G A B".startIndex, to: place)
        if rest.first == "#" { note += 1 } else if rest.first == "b" { note -= 1 }
        if rest.first == "#" || rest.first == "b" { rest.removeFirst() }
        guard rest.isEmpty || rest == "m" else { return nil }
        self.init((note + 12) % 12, isMinor: rest == "m")
    }
}
