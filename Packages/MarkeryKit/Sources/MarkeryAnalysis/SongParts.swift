import Foundation

/// The parts of a track: its verses, choruses and so on. It goes by what comes
/// in and drops out, where the drums fill, where the same chords come round
/// again, and where the same words do.
public struct SongParts: Sendable {
    public struct Part: Equatable, Sendable {
        /// Where it starts, in seconds.
        public let time: Double
        /// What sort it is, such as Verse, or a letter if there's no singing
        /// to tell by.
        public let kind: String
        /// That, numbered if there's more than one: Verse 2.
        public let name: String
    }
    public struct Word: Sendable {
        public let text: String
        public let time: Double
        public init(_ text: String, at time: Double) { (self.text, self.time) = (text, time) }
    }

    private let bars: Bars
    private let words: [Word]
    /// Whether each word is in a line that's also sung somewhere else.
    private let isRepeated: [Bool]
    /// Up to the last bar with anything in it.
    private let count: Int
    /// How alike the chords of any two bars are, a row for each.
    private let alike: [Float]
    /// How much like the start of a part each bar is.
    private let scores: [Double]

    public init(_ bars: Bars, words: [Word]) throws {
        self.bars = bars
        self.words = words
        let count = (bars.whole.lastIndex { $0 > 0.05 } ?? -1) + 1
        self.count = count
        let runs = Self.runs(words)
        let isRepeated = runs.indices.map { runs[max(0, $0 - 3)...$0].contains(true) }
        self.isRepeated = isRepeated
        alike = Self.likeness(bars.notes.prefix(count))
        guard count > 1 else {
            scores = []
            return
        }
        let levels = Self.evened((0..<count).map { Self.change(in: bars.levels, at: $0, of: count) })
        let chords = Self.evened(try Self.turns(alike, count))
        let sung = Self.starts(words, runs, isRepeated, bars.edges)
        scores = (0..<count).map { bar in
            guard bar > 0 else { return 0 }
            return min(1.6, levels[bar]) + min(1.6, chords[bar]) + 0.6 * Self.fill(in: bars.levels, before: bar)
                + 0.9 * sung[bar, default: 0]
        }
    }

    // MARK: Where they start

    /// How much the average of four bars changes.
    private static func change(in levels: [[Float]], at bar: Int, of count: Int) -> Double {
        let size = min(4, bar, count - bar)
        guard size > 0, !levels.isEmpty else { return 0 }
        let sum = levels.reduce(Float(0)) { sum, level in
            let after = level[bar..<bar + size].reduce(0, +)
            let before = level[bar - size..<bar].reduce(0, +)
            return sum + abs(after - before) / Float(size)
        }
        return Double(sum) / Double(levels.count)
    }

    /// How far one part jumps up for the bar before, as toms and snares do.
    private static func fill(in levels: [[Float]], before bar: Int) -> Double {
        guard bar > 1 else { return 0 }
        let most = levels.map { $0[bar - 1] - ($0[max(0, bar - 4)..<bar - 1].max() ?? 0) }.max() ?? 0
        return Double(min(0.6, max(0, most)) / 0.6)
    }

    /// Against the usual and the most there is, leaving out what's usual.
    private static func evened(_ values: [Double]) -> [Double] {
        let order = values.sorted()
        let usual = order[order.count / 2]
        let most = order[min(order.count - 1, order.count * 95 / 100)]
        guard most - usual > 1e-3 else { return values.map { _ in 0 } }
        return values.map { max(0, ($0 - usual) / (most - usual)) }
    }

    private static func likeness(_ notes: ArraySlice<[Float]>) -> [Float] {
        guard let size = notes.first?.count else { return [] }
        let middle = (0..<size).map { note in notes.reduce(0) { $0 + $1[note] } / Float(notes.count) }
        let own = notes.map { bar -> [Float] in
            let moved = zip(bar, middle).map { $0 - $1 }
            let length = moved.reduce(0) { $0 + $1 * $1 }.squareRoot()
            return length > 1e-6 ? moved.map { $0 / length } : moved
        }
        return own.flatMap { a in own.map { b in zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } } }
    }

    /// Where the chords stop matching one other place in the track, or start
    /// matching another.
    private static func turns(_ alike: [Float], _ count: Int) throws -> [Double] {
        // the same four bars, or what there is of them
        func match(_ a: Int, _ b: Int, _ steps: Range<Int>) -> Float {
            var (sum, there) = (Float(0), 0)
            for step in steps where (0..<count).contains(a + step) && (0..<count).contains(b + step) {
                sum += alike[(a + step) * count + b + step]
                there += 1
            }
            return there > 0 ? max(0, sum / Float(there)) : 0
        }
        return try (0..<count).map { bar in
            try Task.checkCancellation()
            guard bar > 0 else { return 0 }
            var (sum, there) = (Float(0), 0)
            for other in stride(from: 4, through: count - 4, by: 1) where abs(other - bar) >= 4 {
                let (after, before) = (match(bar, other, 0..<4), match(bar, other, -4..<0))
                let change = after * after - before * before
                sum += change * change
                there += 1
            }
            return there > 0 ? Double(sum / Float(there)).squareRoot() : 0
        }
    }

    /// Whether each word starts a run of four that's sung again at least ten
    /// seconds away.
    private static func runs(_ words: [Word]) -> [Bool] {
        let plain = words.map { String($0.text.lowercased().filter { $0.isLetter || $0.isNumber }) }
        var places: [[String]: [Int]] = [:]
        for first in plain.indices.dropLast(3) { places[Array(plain[first..<first + 4]), default: []].append(first) }
        var runs = plain.map { _ in false }
        for same in places.values {
            for first in same {
                runs[first] = same.contains { abs(words[$0].time - words[first].time) > 10 }
            }
        }
        return runs
    }

    /// The bars where words that come round again start, or stop, and how much
    /// that says.
    private static func starts(
        _ words: [Word], _ runs: [Bool], _ isRepeated: [Bool], _ edges: [Double]
    ) -> [Int: Double] {
        var starts: [Int: Double] = [:]
        let long = edges[1] - edges[0]
        func add(_ weight: Double, at place: Int) {
            // Singing starts a little before the bar, or in it.
            guard let bar = edges.firstIndex(where: { $0 >= words[place].time - 0.35 * long }) else { return }
            starts[bar] = max(starts[bar] ?? 0, weight)
        }
        func isAfterGap(_ place: Int) -> Bool { words[place].time - words[place - 1].time > 2 * long }
        var place = 0
        while place < words.count {
            guard isRepeated[place] else {
                place += 1
                continue
            }
            var end = place + 1
            while end < words.count, isRepeated[end], !isAfterGap(end), !runs[end] || runs[end - 1] { end += 1 }
            // A few words alone could be in any two lines.
            let weight = min(1, Double(end - place) / 8)
            add(weight, at: place)
            if end < words.count, !isRepeated[end] { add(0.6 * weight, at: end) }
            place = end
        }
        return starts
    }

    /// Where each part starts, and the end. Parts are mostly eight bars, or
    /// some multiple of four.
    private func cuts(_ detail: Double) -> [Int] {
        guard count > 0 else { return [] }
        let each = 1.4 - 1.2 * detail
        func odd(_ from: Int, _ to: Int) -> Double {
            let size = to - from
            let long = size > 16 ? 0.05 * Double(size - 16) : 0
            // An intro can be any length, and so can what's left at the end.
            if from == 0 { return size < 4 ? 0.3 : long }
            if to == count { return size < 4 ? 1 : long }
            let uneven = size % 8 == 0 ? 0 : size % 4 == 0 ? 0.1 : size % 2 == 0 ? 0.3 : 0.45
            return uneven + (size < 4 ? 2.5 : size < 8 ? 0.25 : long)
        }
        var best = [0.0]
        var from = [0]
        for end in 1...count {
            let score = end < count ? scores[end] : 0
            // none is anything like as long as 64 bars
            let options = (max(0, end - 64)..<end).map { ($0, best[$0] + score - each - odd($0, end)) }
            let (start, most) = options.max { $0.1 < $1.1 }!
            best.append(most)
            from.append(start)
        }
        var cuts = [count]
        while let last = cuts.last, last > 0 { cuts.append(from[last]) }
        return cuts.reversed()
    }

    // MARK: What they are

    /// The parts, from few of them at 0 to many at 1.
    public func parts(detail: Double) -> [Part] {
        let cuts = cuts(detail)
        let spans = zip(cuts, cuts.dropFirst()).map { $0..<$1 }
        guard !spans.isEmpty else { return [] }
        let groups = groups(spans)
        let kinds = kinds(spans, groups)
        var seen: [String: Int] = [:]
        return zip(spans, kinds).map { span, kind in
            seen[kind, default: 0] += 1
            let isOnly = kinds.count { $0 == kind } == 1
            return Part(time: bars.edges[span.lowerBound], kind: kind, name: isOnly ? kind : "\(kind) \(seen[kind]!)")
        }
    }

    /// Which of them have the same chords, by number.
    private func groups(_ spans: [Range<Int>]) -> [Int] {
        var groups: [Int] = []
        for (place, span) in spans.enumerated() {
            let like = (0..<place).map { other -> (group: Int, much: Float) in
                let there = spans[other]
                // one can start a bar or two into the other's chords
                let most = (-2...2).map { shift -> Float in
                    let size = min(16, span.count, there.count)
                    var (sum, bars) = (Float(0), 0)
                    for step in 0..<size {
                        let bar = there.lowerBound + step + shift
                        guard (0..<count).contains(bar) else { continue }
                        sum += alike[(span.lowerBound + step) * count + bar]
                        bars += 1
                    }
                    return bars * 2 > size ? sum / Float(bars) : 0
                }.max()!
                return (groups[other], most)
            }.max { $0.much < $1.much }
            groups.append(like.flatMap { $0.much > 0.4 ? $0.group : nil } ?? (groups.max() ?? -1) + 1)
        }
        return groups
    }

    private func kinds(_ spans: [Range<Int>], _ groups: [Int]) -> [String] {
        guard bars.voice != nil || !words.isEmpty else {
            return groups.map { group in
                let letter = String(UnicodeScalar(UInt8(65 + group % 26)))
                return group < 26 ? letter : letter + "\(group / 26 + 1)"
            }
        }
        let own = spans.map { span in
            let (from, to) = (bars.edges[span.lowerBound], bars.edges[span.upperBound])
            let early = 0.35 * (bars.edges[1] - bars.edges[0])
            return words.indices.filter { (from - early..<to - early).contains(words[$0].time) }
        }
        let isSung = zip(spans, own).map { span, words in
            guard self.words.isEmpty, let voice = bars.voice else { return words.count > span.count }
            return voice[span].count { $0 > 0.4 } * 4 >= span.count
        }
        let isChorus: [Bool]
        if words.isEmpty {
            // The loudest that's sung more than once.
            let sung = Set(groups.indices.filter { isSung[$0] }.map { groups[$0] })
            let loudness = { (group: Int) -> Float in
                let all = groups.indices.filter { groups[$0] == group && isSung[$0] }.flatMap { bars.whole[spans[$0]] }
                return all.reduce(0, +) / Float(max(1, all.count))
            }
            let again = sung.filter { group in groups.indices.count { groups[$0] == group && isSung[$0] } > 1 }
            let most = again.count > 1 ? again.max { loudness($0) < loudness($1) } : nil
            isChorus = groups.map { $0 == most }
        } else {
            isChorus = own.map { words in words.count > 3 && words.count { isRepeated[$0] } * 2 >= words.count }
        }
        var hasBridge = false
        return spans.indices.map { place in
            if !isSung[place] {
                return isSung[..<place].contains(true)
                    ? isSung[place...].contains(true) ? "Instrumental" : "Outro" : "Intro"
            }
            if isChorus[place] { return "Chorus" }
            let before = (0..<place).filter { groups[$0] == groups[place] && isSung[$0] }
            if isChorus[place...].contains(true) {
                // The first that's new once there have been two choruses.
                let isNew = before.allSatisfy { isChorus[$0] }
                guard isNew, !hasBridge, isChorus[..<place].count(where: { $0 }) > 1 else { return "Verse" }
            } else {
                // After the last, it's more of the chorus or a few bars to end.
                if !before.isEmpty, before.allSatisfy({ isChorus[$0] }) { return "Chorus" }
                return place > 0 && place == spans.count - 1 && spans[place].count < 8 ? "Outro" : "Verse"
            }
            hasBridge = true
            return "Bridge"
        }
    }
}
