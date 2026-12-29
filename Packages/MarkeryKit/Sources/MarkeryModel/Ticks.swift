/// A moment or a length of time, in 705,600,000ths of a second: a whole
/// number of them fits any sample rate and frame rate Markery uses, the
/// 1001 ones included, so nothing is ever rounded twice.
public struct Ticks: Hashable, Comparable, Codable, Sendable {
    public static let perSecond: Int64 = 705_600_000

    public var value: Int64

    public init(_ value: Int64) { self.value = value }

    /// The nearest tick: for other programs' formats, which count seconds.
    public init(seconds: Double) { value = Int64((seconds * Double(Self.perSecond)).rounded()) }

    /// Exact for any sample rate that divides a second's ticks, as 44.1, 48,
    /// 88.2, 96, 176.4 and 192 kHz all do.
    public init(samples: Int64, rate: Int) { value = samples * (Self.perSecond / Int64(rate)) }

    public var seconds: Double { Double(value) / Double(Self.perSecond) }

    /// The sample this falls in.
    public func samples(rate: Int) -> Int64 { value.floorDivided(by: Self.perSecond / Int64(rate)) }

    public init(from decoder: Decoder) throws { value = try decoder.singleValueContainer().decode(Int64.self) }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }

    public static func < (a: Ticks, b: Ticks) -> Bool { a.value < b.value }
    public static func + (a: Ticks, b: Ticks) -> Ticks { Ticks(a.value + b.value) }
    public static func - (a: Ticks, b: Ticks) -> Ticks { Ticks(a.value - b.value) }
}

extension Int64 {
    /// Division that rounds down below zero too, as times can be.
    func floorDivided(by divisor: Int64) -> Int64 {
        let (q, r) = quotientAndRemainder(dividingBy: divisor)
        return r < 0 ? q - 1 : q
    }
}
