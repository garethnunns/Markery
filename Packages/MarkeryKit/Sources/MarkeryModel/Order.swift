/// Text that sorts, for putting things in order: there's always room for
/// another between two, so moving one thing changes only that thing.
public enum Order {
    private static let digits = Array("0123456789abcdefghijklmnopqrstuvwxyz".utf8)

    /// After `low` and before `high`, either of which can be nil for the end.
    public static func between(_ low: String?, _ high: String?) -> String {
        let low = Array((low ?? "").utf8)
        // Two at the same place, as two people can add at once: go after both.
        let high = high.map { Array($0.utf8) }.flatMap { low.lexicographicallyPrecedes($0) ? $0 : nil }
        var result: [UInt8] = []
        var bounded = high != nil
        for place in 0... {
            let below = place < low.count ? value(low[place]) : 0
            let above = bounded ? (place < high!.count ? value(high![place]) : 0) : digits.count
            if above - below > 1 {
                // Near the low end when there's nothing above, so that adding
                // many to the end keeps them short.
                result.append(digits[bounded ? (below + above) / 2 : below + 1])
                break
            }
            result.append(digits[below])
            if above > below { bounded = false }
        }
        return String(decoding: result, as: UTF8.self)
    }

    /// The first few places, for a list that's written all at once.
    static func start(_ place: Int) -> String {
        (0..<place).reduce(between(nil, nil)) { last, _ in between(last, nil) }
    }

    private static func value(_ digit: UInt8) -> Int { digits.firstIndex(of: digit) ?? 0 }
}
