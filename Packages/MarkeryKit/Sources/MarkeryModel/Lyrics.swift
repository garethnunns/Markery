import Foundation

/// A word that was heard, and when, in seconds.
public struct HeardWord: Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(_ text: String, _ start: Double, _ end: Double) {
        (self.text, self.start, self.end) = (text, start, end)
    }
}

/// A line of a track's lyrics. Its words are split at spaces.
public struct LyricLine: Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    /// When each word starts, in seconds after the line does.
    public var words: [Double]

    init(_ words: [HeardWord]) {
        text = words.map(\.text).joined(separator: " ")
        start = words[0].start
        end = max(words[words.count - 1].end, start)
        self.words = words.map { [start] in max(0, $0.start - start) }
    }
}

public enum Lyrics {
    /// How long a word nobody heard is taken to be.
    private static let guess = 0.3

    /// Those of a time when nobody was singing: one letter over and over is
    /// what an instrument sounds like.
    public static func tidy(_ words: [HeardWord]) -> [HeardWord] {
        var kept: [HeardWord] = []
        var from = 0
        while from < words.count {
            let word = plain(words[from].text)
            var end = from + 1
            while end < words.count, plain(words[end].text) == word { end += 1 }
            if !word.isEmpty, word.count > 1 || end - from < 4 { kept += words[from..<end] }
            from = end
        }
        return kept
    }

    /// Moves words that start in silence to where the voice does, and ends them
    /// where it stops. In a whole mix it's never quiet, so nothing moves.
    public static func settle(_ words: [HeardWord], in sound: [Float], rate: Int) -> [HeardWord] {
        let step = max(1, rate / 100)
        let levels = levels(of: sound, each: step)
        guard !levels.isEmpty else { return words }
        let quiet = quiet(in: levels)
        let isLoud = { (place: Int) in levels.indices.contains(place) && levels[place] > quiet }
        return words.map { word in
            let places = Int(word.start * 100)...max(Int(word.start * 100), Int(word.end * 100))
            guard let first = places.first(where: isLoud), let last = places.last(where: isLoud) else { return word }
            return HeardWord(
                word.text, max(word.start, Double(first) / 100), max(min(word.end, Double(last + 1) / 100), word.start))
        }
    }

    private static func levels(of sound: [Float], each step: Int) -> [Float] {
        stride(from: 0, to: sound.count, by: step).map { at in
            sound[at..<min(at + step, sound.count)].reduce(Float(0)) { max($0, abs($1)) }
        }
    }
    /// 26 dB under the loud parts.
    private static func quiet(in levels: [Float]) -> Float { levels.sorted()[levels.count * 95 / 100] / 20 }

    /// Cuts what's sung into pieces of about `most` seconds, between phrases if
    /// it can and where it's quietest if not. Silence is left out. They're in
    /// samples, in order, and never overlap.
    public static func pieces(of sound: [Float], rate: Int, most: Double = 8) -> [Range<Int>] {
        let step = max(1, rate / 50)
        let levels = levels(of: sound, each: step)
        guard !levels.isEmpty else { return [] }
        let quiet = quiet(in: levels)
        let longest = max(4, Int(most * 50))
        var pieces: [Range<Int>] = []
        for (place, level) in levels.enumerated() where level > quiet {
            guard let last = pieces.last else {
                pieces.append(place..<place + 1)
                continue
            }
            // within a word, or a phrase there's still room for
            let gap = place - last.upperBound
            if gap <= 6 || gap < 100 && place - last.lowerBound < longest {
                pieces[pieces.count - 1] = last.lowerBound..<place + 1
            } else {
                pieces.append(place..<place + 1)
            }
        }
        let cut = pieces.flatMap { piece -> [Range<Int>] in
            var (cut, from) = ([Range<Int>](), piece.lowerBound)
            while piece.upperBound - from > longest {
                let places = from + longest / 2..<from + longest
                let at = places.min { a, b in
                    let around = { (place: Int) in levels[max(0, place - 2)..<min(levels.count, place + 3)].max() ?? 0 }
                    return around(a) < around(b)
                }!
                cut.append(from..<at)
                from = at
            }
            return cut + [from..<piece.upperBound]
        }.filter { $0.count >= 8 }  // a click, or a breath
        // with a little of the quiet on either side
        return cut.indices.map { index in
            let before = index == 0 ? cut[0].lowerBound : (cut[index].lowerBound - cut[index - 1].upperBound) / 2
            let after =
                index + 1 == cut.count
                ? levels.count - cut[index].upperBound : (cut[index + 1].lowerBound - cut[index].upperBound) / 2
            return (cut[index].lowerBound - min(10, before))
                * step..<min(
                    sound.count, (cut[index].upperBound + min(10, after)) * step)
        }
    }

    /// Lines end at a pause or the end of a sentence, or once they're long.
    public static func lines(_ words: [HeardWord]) -> [LyricLine] {
        var lines: [[HeardWord]] = []
        var line: [HeardWord] = []
        for word in words {
            if let last = line.last {
                let length = line.reduce(0) { $0 + $1.text.count + 1 }
                let isEnd = last.text.last.map { ".?!".contains($0) } == true && !last.text.hasSuffix("..")
                // The last word before a break can be stretched right over it.
                let isPause =
                    word.start - last.end > (length > 24 ? 0.25 : 0.7) || word.start - last.start > 2.5
                if isEnd || isPause {
                    lines.append(line)
                    line = []
                } else if length + word.text.count > 48 {
                    let end = bestEnd(of: line + [word])
                    lines.append(Array(line[..<end]))
                    line.removeFirst(end)
                }
            }
            line.append(word)
        }
        if !line.isEmpty { lines.append(line) }
        return lines.map(LyricLine.init)
    }

    /// Where to break one that's too long: at its last comma, or its longest
    /// pause, but not near its start.
    private static func bestEnd(of line: [HeardWord]) -> Int {
        let places = max(1, line.count / 3)..<line.count
        if let comma = places.last(where: { line[$0 - 1].text.hasSuffix(",") }) { return comma }
        let pause = { (place: Int) in line[place].start - line[place - 1].end }
        let longest = places.max { pause($0) < pause($1) }!
        return pause(longest) > 0.05 ? longest : line.count - 1
    }

    /// Lyrics somebody already has, timed by what was heard. Nil if too little
    /// of them was. Lines in square brackets, such as [Chorus], are left out.
    public static func time(_ text: String, by heard: [HeardWord]) -> [LyricLine]? {
        let lines = text.components(separatedBy: .newlines).map { line in
            line.split(whereSeparator: \.isWhitespace).map(String.init)
        }.filter { !$0.isEmpty && !($0[0].hasPrefix("[") && $0[$0.count - 1].hasSuffix("]")) }
        let words = lines.flatMap(\.self)
        guard !words.isEmpty else { return [] }
        let places = match(words.map(plain), heard.map { plain($0.text) })
        // By their letters, as any track has "the" in it.
        let found = zip(words, places).reduce(0) { $0 + ($1.1 == nil ? 0 : $1.0.count) }
        guard found * 4 >= words.reduce(0, { $0 + $1.count }) else { return nil }

        var timed = places.map { $0.map { heard[$0] } }
        var ranges: [Range<Int>] = []
        for line in lines {
            ranges.append((ranges.last?.upperBound ?? 0)..<(ranges.last?.upperBound ?? 0) + line.count)
        }
        // First those in a line some of which was heard, up against the ones
        // that were.
        for range in ranges {
            let known = range.filter { timed[$0] != nil }
            guard let first = known.first, let last = known.last else { continue }
            for (from, to) in zip(known, known.dropFirst()) where to - from > 1 {
                spread(from + 1..<to, over: timed[from]!.end..<max(timed[from]!.end, timed[to]!.start))
            }
            let before = timed[..<first].last { $0 != nil }??.end ?? 0
            let start = timed[first]!.start
            spread(
                range.lowerBound..<first,
                over: max(min(before, start), start - guess * Double(first - range.lowerBound))..<start)
            let after = timed[(last + 1)...].first { $0 != nil }??.start ?? .infinity
            let end = timed[last]!.end
            spread(
                last + 1..<range.upperBound,
                over: end..<max(end, min(after, end + guess * Double(range.upperBound - last - 1))))
        }
        // Then lines nobody heard, across the time between.
        var from = 0
        while from < ranges.count {
            guard timed[ranges[from].lowerBound] == nil else {
                from += 1
                continue
            }
            var to = from
            while to < ranges.count, timed[ranges[to].lowerBound] == nil { to += 1 }
            let gap = ranges[from].lowerBound..<ranges[to - 1].upperBound
            let length = guess * Double(gap.count)
            let after = gap.upperBound < timed.count ? timed[gap.upperBound]!.start : nil
            let before = gap.lowerBound > 0 ? timed[gap.lowerBound - 1]!.end : max(0, (after ?? 0) - length)
            spread(gap, over: before..<max(before, after ?? before + length))
            from = to
        }
        return ranges.map { range in
            LyricLine(range.map { HeardWord(words[$0], timed[$0]!.start, timed[$0]!.end) })
        }

        func spread(_ places: Range<Int>, over time: Range<Double>) {
            let each = (time.upperBound - time.lowerBound) / Double(max(1, places.count))
            for (count, place) in places.enumerated() {
                let start = time.lowerBound + each * Double(count)
                timed[place] = HeardWord(words[place], start, start + each)
            }
        }
    }

    /// Which of the ones heard each word is, if any, in the same order.
    private static func match(_ words: [String], _ heard: [String]) -> [Int?] {
        // The best score for what's left from each place. A word that's nearly
        // right is better than none.
        let width = heard.count + 1
        var best = [Float](repeating: 0, count: (words.count + 1) * width)
        var known: [String: Float] = [:]
        func score(_ a: String, _ b: String) -> Float {
            if a == b { return a.count > 2 ? 1 : 0.6 }
            guard a.count > 2, b.count > 2 else { return 0 }
            let key = "\(a) \(b)"
            if let score = known[key] { return score }
            let likeness = 1 - Float(distance(Array(a), Array(b))) / Float(max(a.count, b.count))
            let score = likeness >= 0.6 ? likeness * 0.7 : 0
            known[key] = score
            return score
        }
        for i in words.indices.reversed() {
            for j in heard.indices.reversed() {
                let skip = max(best[(i + 1) * width + j], best[i * width + j + 1])
                let score = score(words[i], heard[j])
                // a little for following on, or a chorus can be matched to parts of two
                let next = i + 1 < words.count && j + 1 < heard.count && words[i + 1] == heard[j + 1]
                best[i * width + j] =
                    score > 0 ? max(skip, best[(i + 1) * width + j + 1] + score + (next ? 0.2 : 0)) : skip
            }
        }
        var places = [Int?](repeating: nil, count: words.count)
        var (i, j) = (0, 0)
        while i < words.count, j < heard.count {
            let here = best[i * width + j]
            if here == best[(i + 1) * width + j] {
                i += 1
            } else if here == best[i * width + j + 1] {
                j += 1
            } else {
                places[i] = j
                i += 1
                j += 1
            }
        }
        return places
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in a.indices {
            var corner = row[0]
            row[0] = i + 1
            for j in b.indices {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, corner + (a[i] == b[j] ? 0 : 1))
                corner = above
            }
        }
        return row[b.count]
    }

    /// Without its capitals, accents and punctuation.
    private static func plain(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter {
            $0.isLetter || $0.isNumber
        }
    }
}
