/// Where a curve is going as it leaves a point, or came from as it arrives:
/// how far away the end of its handle is.
public struct CurveHandle: Hashable, Sendable, FieldValue {
    /// Below zero for one before its point.
    public var time: Ticks
    public var value: Double

    public init(time: Ticks, value: Double) { (self.time, self.value) = (time, value) }

    public init?(field: Value) {
        guard case .object(let parts) = field, let time = parts["time"].flatMap(Ticks.init(field:)),
            let value = parts["value"].flatMap(Double.init(field:)), value.isFinite
        else { return nil }
        self.init(time: time, value: value)
    }
    public var field: Value { .object(["time": time.field, "value": value.field]) }
}

/// A place that a curve goes through.
public struct CurvePoint: Hashable, Sendable {
    public var time: Ticks
    /// From 0, for nothing, to 1.
    public var value: Double
    /// Without them it goes straight.
    public var handleIn: CurveHandle?
    public var handleOut: CurveHandle?

    public init(time: Ticks, value: Double, handleIn: CurveHandle? = nil, handleOut: CurveHandle? = nil) {
        (self.time, self.value, self.handleIn, self.handleOut) = (time, value, handleIn, handleOut)
    }

    public init?(_ item: Item) {
        guard let time = item[.time], let value = item[.value], value.isFinite else { return nil }
        self.init(
            time: time, value: min(1, max(0, value)), handleIn: item[.handleIn], handleOut: item[.handleOut])
    }

    public func setting(_ change: Change) -> Change {
        change.setting(.time, time).setting(.value, value).setting(.handleIn, handleIn)
            .setting(.handleOut, handleOut)
    }
}

/// How far up something is all through a track: a fader, or the size of a
/// picture. It's drawn through its points as a bezier.
public struct Curve: Hashable, Sendable {
    /// In order of time.
    public private(set) var points: [CurvePoint]

    public init(_ points: [CurvePoint] = []) { self.points = points.sorted { $0.time < $1.time } }

    public var isEmpty: Bool { points.isEmpty }

    /// From one point to the next, with its handles where they can't take it
    /// back in time.
    public struct Piece: Hashable, Sendable {
        /// Seconds across, and up.
        public var x: (Double, Double, Double, Double)
        public var y: (Double, Double, Double, Double)

        public init(_ a: CurvePoint, _ b: CurvePoint) {
            let (from, to) = (a.time.seconds, b.time.seconds)
            /// A handle that goes too far is brought back along its own line.
            func end(_ handle: CurveHandle?, _ point: CurvePoint, _ way: Double) -> (Double, Double) {
                guard let handle, handle.time.seconds * way > 0 else { return (point.time.seconds, point.value) }
                let long = abs(handle.time.seconds)
                let fits = min(1, (to - from) / long)
                return (point.time.seconds + way * long * fits, min(1, max(0, point.value + handle.value * fits)))
            }
            let (out, into) = (end(a.handleOut, a, 1), end(b.handleIn, b, -1))
            x = (from, out.0, into.0, to)
            y = (a.value, out.1, into.1, b.value)
        }

        private static func at(_ u: Double, _ p: (Double, Double, Double, Double)) -> Double {
            let v = 1 - u
            return v * v * v * p.0 + 3 * v * v * u * p.1 + 3 * v * u * u * p.2 + u * u * u * p.3
        }

        /// How far along it is by then, from 0 to 1.
        func part(at seconds: Double) -> Double {
            // it only goes forwards, so this always closes in on it
            var (low, high) = (0.0, 1.0)
            for _ in 0..<40 where high - low > 1e-7 {
                let middle = (low + high) / 2
                if Self.at(middle, x) < seconds { low = middle } else { high = middle }
            }
            return (low + high) / 2
        }

        public func value(at seconds: Double) -> Double {
            x.3 > x.0 ? Self.at(part(at: seconds), y) : y.3
        }

        public static func == (a: Piece, b: Piece) -> Bool { a.x == b.x && a.y == b.y }
        public func hash(into hasher: inout Hasher) {
            for number in [x.0, x.1, x.2, x.3, y.0, y.1, y.2, y.3] { hasher.combine(number) }
        }
    }

    public var pieces: [Piece] { zip(points, points.dropFirst()).map { Piece($0, $1) } }

    /// It stays where its first point is until there, and where its last is
    /// after that. Nil if it has none.
    public func value(at seconds: Double) -> Double? {
        guard let first = points.first, let last = points.last else { return nil }
        if seconds <= first.time.seconds { return first.value }
        if seconds >= last.time.seconds { return last.value }
        var (low, high) = (0, points.count - 1)
        while high - low > 1 {
            let middle = (low + high) / 2
            if points[middle].time.seconds <= seconds { low = middle } else { high = middle }
        }
        return Piece(points[low], points[high]).value(at: seconds)
    }

    /// The fewest straight lines that stay within `error` of it, for what has
    /// no curves of its own.
    public func lines(within error: Double) -> [(time: Double, value: Double)] {
        guard let first = points.first else { return [] }
        var all = [(time: first.time.seconds, value: first.value)]
        for piece in pieces {
            func add(from: Double, _ a: Double, to: Double, _ b: Double, _ depth: Int) {
                let tries = [0.25, 0.5, 0.75].map { part -> (Double, Double, Double) in
                    let time = from + (to - from) * part
                    let value = piece.value(at: time)
                    return (time, value, abs(value - (a + (b - a) * part)))
                }
                let worst = tries.max { $0.2 < $1.2 }!
                if worst.2 > error, depth < 12, to - from > 0.002 {
                    add(from: from, a, to: worst.0, worst.1, depth + 1)
                    add(from: worst.0, worst.1, to: to, b, depth + 1)
                } else {
                    all.append((to, b))
                }
            }
            add(from: piece.x.0, piece.y.0, to: piece.x.3, piece.y.3, 0)
        }
        return all
    }
}

extension Project {
    /// A track's curve in a lane.
    public func curve(of lane: String, in track: String) -> Curve {
        Curve(all(.point, of: .track, track).filter { $0[.lane] == lane }.compactMap(CurvePoint.init))
    }
}

// MARK: Changing one

extension CurvePoint {
    /// Moves the end of a handle. The other turns with it, so that the curve
    /// stays smooth, unless it's `alone`.
    public mutating func bend(_ handle: CurveHandle, isIn: Bool, alone: Bool) {
        let other = isIn ? handleOut : handleIn
        if isIn { handleIn = handle } else { handleOut = handle }
        guard !alone, let other, handle.time.value != 0 else { return }
        let slope = handle.value / handle.time.seconds
        let turned = CurveHandle(time: other.time, value: slope * other.time.seconds)
        if isIn { handleOut = turned } else { handleIn = turned }
    }
}

extension Curve {
    /// A point with handles that go the way the curve does between those either
    /// side, a third of the way to each. At a peak they're level.
    public static func smooth(_ point: CurvePoint, from: CurvePoint?, to: CurvePoint?) -> CurvePoint {
        var point = point
        var slope = 0.0
        if let from, let to, to.time > from.time, (to.value - point.value) * (point.value - from.value) > 0 {
            slope = (to.value - from.value) / (to.time - from.time).seconds
        }
        func handle(_ other: CurvePoint?) -> CurveHandle? {
            guard let other, other.time != point.time else { return nil }
            let long = Ticks((other.time - point.time).value / 3)
            // not past the top or bottom, which would bend it
            let up = min(1 - point.value, max(-point.value, slope * long.seconds))
            return CurveHandle(time: long, value: up)
        }
        (point.handleIn, point.handleOut) = (handle(from), handle(to))
        return point
    }

    /// What was the first or last point, now there's another beyond it: with a
    /// handle that way, along from the one it has. One between others that has
    /// none is meant to be straight.
    public static func meeting(_ other: CurvePoint, from point: CurvePoint, isEnd: Bool) -> CurvePoint {
        let isAfter = other.time > point.time
        let (there, back) = isAfter ? (point.handleOut, point.handleIn) : (point.handleIn, point.handleOut)
        guard there == nil, isEnd, other.time != point.time else { return point }
        let long = Ticks((other.time - point.time).value / 3)
        let slope = back.map { $0.time.value == 0 ? 0 : $0.value / $0.time.seconds } ?? 0
        let up = min(1 - point.value, max(-point.value, slope * long.seconds))
        var point = point
        if isAfter {
            point.handleOut = CurveHandle(time: long, value: up)
        } else {
            point.handleIn = CurveHandle(time: long, value: up)
        }
        return point
    }

    /// A point part way between two that leaves the curve as it is: what's the
    /// first one's handle out from then on, and the second's handle in.
    public static func split(
        _ a: CurvePoint, _ b: CurvePoint, at time: Ticks
    ) -> (before: CurveHandle?, point: CurvePoint, after: CurveHandle?)? {
        guard time > a.time, time < b.time else { return nil }
        let piece = Piece(a, b)
        let u = piece.part(at: time.seconds)
        func mix(_ p: Double, _ q: Double) -> Double { p + (q - p) * u }
        func cut(_ p: (Double, Double, Double, Double)) -> (Double, Double, Double, Double, Double) {
            let (one, two, three) = (mix(p.0, p.1), mix(p.1, p.2), mix(p.2, p.3))
            let (four, five) = (mix(one, two), mix(two, three))
            return (one, four, mix(four, five), five, three)
        }
        let (x, y) = (cut(piece.x), cut(piece.y))
        func handle(_ x: Double, _ y: Double, of point: CurvePoint) -> CurveHandle? {
            let time = Ticks(seconds: x) - point.time
            return time.value == 0 ? nil : CurveHandle(time: time, value: y - point.value)
        }
        var point = CurvePoint(time: time, value: y.2)
        (point.handleIn, point.handleOut) = (handle(x.1, y.1, of: point), handle(x.3, y.3, of: point))
        return (handle(x.0, y.0, of: a), point, handle(x.4, y.4, of: b))
    }
}
