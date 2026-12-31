/// The colours Markery uses, all of them here.
public enum Colours {
    /// Markery's green, as in its icon.
    public static let markery = "#1FC98B"
    /// A stem with no type.
    public static let plain = "#8B8D98"
    public static let playhead = "#FF5A4F"
    public static let mute = "#F76B15"
    public static let solo = "#E2B203"

    public static let loop = "#3E8BFF"
    public static let note = "#FFD60A"
    public static let tempo = "#12A594"
    /// What's been found in a stem, before it's a marker.
    public static let found = "#1FC98B"
    /// A name along the top of a stem's block.
    public static let regionName = "#FFFFFF"
    /// The same in a light window.
    public static let regionNameLight = "#1D1D1F"
    public static let warning = "#F2555A"
    /// What a waveform is made of, when it's coloured by that, as on a DJ
    /// player. All three together are nearly white.
    public static let low = "#FF5A1E"
    public static let middle = "#E070D8"
    public static let high = "#2FCBFF"
    /// Letters on a button that's lit.
    public static let onLit = "#000000"

    /// What new lanes are given in turn, and can be changed to.
    public static let lanes = [
        ("Orange", "#F76B15"), ("Blue", "#3E8BFF"), ("Pink", "#E93D82"), ("Green", "#30A46C"), ("Yellow", "#F5D90A"),
        ("Purple", "#8E4EC6"), ("Teal", "#12A594"), ("Red", "#E5484D"),
    ]

    /// What new stem types start as. A project keeps its own, to change.
    static let stems = [
        "main": "#3E8BFF",
        "drums": "#E5484D", "kick": "#F2555A", "snare": "#F76B15", "clap": "#FF8B3E", "toms": "#FFA057",
        "hihat": "#FFC53D",
        "crash": "#F5E147", "percussion": "#BFA94A", "bass": "#8E4EC6", "guitar": "#30A46C", "keys": "#12A594",
        "synth": "#00A2C7",
        "vocals": "#E93D82", "backing-vocals": "#D6409F", "timecode": "#8B8D98",
    ]

    /// A colour made darker, for what's behind a waveform. 1 leaves it as it is.
    public static func shade(_ hex: String, _ amount: Double) -> String { mix(hex, amount, with: 0) }
    /// A colour made paler, for a waveform on its own dark shade.
    public static func tint(_ hex: String) -> String { mix(hex, 0.35, with: 255) }

    /// The same two the other way round, for a light window: darker for the
    /// waveform, and paler for what's behind it.
    public static func deep(_ hex: String) -> String { mix(hex, 0.68, with: 0) }
    public static func pale(_ hex: String, _ amount: Double) -> String { mix(hex, amount, with: 255) }

    /// A stem's colour for one of the lanes that go with it, from 0: the same,
    /// then a little lighter, a little darker, and lighter still.
    public static func lane(_ stem: String, _ place: Int) -> String {
        switch place % 4 {
        case 0: stem
        case 1: mix(stem, 0.7, with: 255)
        case 2: mix(stem, 0.72, with: 0)
        default: mix(stem, 0.48, with: 255)
        }
    }

    /// Whether dark letters are easier to read on it than light ones.
    public static func isPale(_ hex: String) -> Bool {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0x808080
        let (red, green, blue) = (value >> 16 & 0xFF, value >> 8 & 0xFF, value & 0xFF)
        return Double(red) * 0.299 + Double(green) * 0.587 + Double(blue) * 0.114 > 140
    }

    private static func mix(_ hex: String, _ amount: Double, with other: Double) -> String {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0x808080
        return [16, 8, 0].reduce("#") { text, shift in
            let part = Int((Double(value >> shift & 0xFF) * amount + other * (1 - amount)).rounded())
            let digits = String(part, radix: 16, uppercase: true)
            return text + (digits.count == 1 ? "0" : "") + digits
        }
    }

    /// A stem type's, for one the project hasn't used yet.
    public static func stem(_ type: String) -> String? { stems[type] }
}
