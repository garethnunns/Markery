import Foundation

/// The numbers of cues, as consoles have them: up to three decimal places.
public enum CueNumber {
    /// Nil if it isn't one a console could use.
    public static func read(_ text: String) -> Double? {
        guard let number = Double(text), (0.001...9999.999).contains(number) else { return nil }
        return (number * 1000).rounded() / 1000
    }

    /// 5, or 5.25: a number as it's written.
    public static func text(_ number: Double) -> String { String(format: "%.7g", (number * 1000).rounded() / 1000) }

    /// Numbers for cues in order of time. Those that have their own keep them.
    /// The rest are the whole numbers that follow, or if there isn't one before
    /// the next, somewhere between: 3.5.
    public static func fill(_ own: [String]) -> [String] {
        var numbers = own
        let known = own.map(read)
        var taken = Set(known.compactMap(\.self))
        var last = 0.0
        var place = 0
        while place < own.count {
            guard own[place].isEmpty else {
                last = known[place] ?? last
                place += 1
                continue
            }
            let end = own[place...].firstIndex { !$0.isEmpty } ?? own.count
            let next = known[end...].compactMap(\.self).first.flatMap { $0 > last ? $0 : nil }
            for number in between(last, next, count: end - place, avoiding: taken) {
                numbers[place] = text(number)
                taken.insert(number)
                last = number
                place += 1
            }
        }
        return numbers
    }

    private static func between(_ last: Double, _ next: Double?, count: Int, avoiding taken: Set<Double>) -> [Double] {
        if let next {
            for step in [1, 10, 100, 1000.0] {
                let first = Int((last * step + 1e-6).rounded(.down)) + 1
                let end = Int((next * step - 1e-6).rounded(.up))
                let room = end - first
                guard room >= count else { continue }
                return (0..<count).map { place in
                    // whole ones follow on, and others are spread out to leave room
                    let along = step == 1 ? place : (place + 1) * (room + 1) / (count + 1) - 1
                    return Double(first + along) / step
                }
            }
        }
        var number = last.rounded(.down)
        return (0..<count).map { _ in
            repeat { number += 1 } while taken.contains(number)
            return number
        }
    }
}
