import Foundation
import MarkeryEngineCore

/// What's done to a pair of outputs on the way out.
public struct OutputSetup: Codable, Equatable, Sendable {
    /// One part of its EQ. The first is a low shelf, the last a high one, and
    /// the two between are bells.
    public struct Band: Codable, Equatable, Sendable {
        /// In Hz.
        public var frequency: Double
        /// In dB.
        public var gain = 0.0
        /// How narrow it is.
        public var q = 0.7
        /// The first or last is a bell too, rather than a shelf.
        public var isBell = false

        public init(frequency: Double, gain: Double = 0, q: Double = 0.7, isBell: Bool = false) {
            (self.frequency, self.gain, self.q, self.isBell) = (frequency, gain, q, isBell)
        }

        /// Ones saved before a shelf could be a bell still open.
        public init(from decoder: any Decoder) throws {
            let saved = try decoder.container(keyedBy: CodingKeys.self)
            frequency = try saved.decode(Double.self, forKey: .frequency)
            gain = try saved.decode(Double.self, forKey: .gain)
            q = try saved.decode(Double.self, forKey: .q)
            isBell = try saved.decodeIfPresent(Bool.self, forKey: .isBell) ?? false
        }

        /// How much it changes a frequency, in dB. `index` is which band it is.
        public func response(at hertz: Double, index: Int, sampleRate: Int) -> Double {
            mk_band_response(Int32(sampleRate), isBell ? 1 : Int32(index), frequency, gain, q, hertz)
        }
    }

    public static let flat = [
        Band(frequency: 100), Band(frequency: 400, q: 1), Band(frequency: 2_500, q: 1), Band(frequency: 8_000),
    ]
    public static let longestDelay = 1_000.0
    public static let gains = -18.0...18.0
    public static let frequencies = 20.0...20_000.0
    public static let widths = 0.3...10.0

    public var name = ""
    /// 1 is as mixed, 0.5 is half.
    public var level = 1.0
    public var isMuted = false
    /// In milliseconds.
    public var delay = 0.0
    /// Also plays what the stems on this pair play, from 0.
    public var source: Int?
    public var bands = OutputSetup.flat

    public init() {}

    /// What's missing is as it starts out, so ones saved by another version
    /// still open.
    public init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        name = try saved.decodeIfPresent(String.self, forKey: .name) ?? name
        level = try saved.decodeIfPresent(Double.self, forKey: .level) ?? level
        isMuted = try saved.decodeIfPresent(Bool.self, forKey: .isMuted) ?? isMuted
        delay = try saved.decodeIfPresent(Double.self, forKey: .delay) ?? delay
        source = try saved.decodeIfPresent(Int.self, forKey: .source)
        let bands = try saved.decodeIfPresent([Band].self, forKey: .bands) ?? self.bands
        if bands.count == self.bands.count { self.bands = bands }
    }
}

extension Player {
    /// `pair` is from 0, for the first two outputs.
    public func setUp(pair: Int, as setup: OutputSetup) {
        let pair = Int32(pair)
        mk_set_output_level(engine, pair, setup.isMuted ? 0 : Float(setup.level))
        mk_set_output_delay(engine, pair, Int32((setup.delay / 1_000 * Double(sampleRate)).rounded()))
        mk_set_output_source(engine, pair, Int32(setup.source ?? -1))
        for (index, band) in setup.bands.prefix(Int(MK_BANDS)).enumerated() {
            mk_set_output_band(
                engine, pair, Int32(index), Float(band.frequency), Float(band.gain), Float(band.q))
            mk_set_output_band_bell(engine, pair, Int32(index), band.isBell)
        }
    }
}
