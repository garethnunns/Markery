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
    public static let warning = "#F2555A"
    /// What a waveform is made of, when it's coloured by that.
    public static let low = "#FF453A"
    public static let middle = "#34D27B"
    public static let high = "#4D8DFF"
    /// Letters on a button that's lit.
    public static let onLit = "#000000"

    /// What new lanes are given in turn, and can be changed to.
    public static let lanes = [
        ("Orange", "#F76B15"), ("Blue", "#3E8BFF"), ("Pink", "#E93D82"), ("Green", "#30A46C"), ("Yellow", "#F5D90A"),
        ("Purple", "#8E4EC6"), ("Teal", "#12A594"), ("Red", "#E5484D"),
    ]

    /// What new stem types start as. A project keeps its own, to change.
    static let stems = [
        "drums": "#E5484D", "kick": "#F2555A", "snare": "#F76B15", "toms": "#FFA057", "hihat": "#FFC53D",
        "crash": "#F5E147", "bass": "#8E4EC6", "guitar": "#30A46C", "keys": "#12A594", "synth": "#00A2C7",
        "vocals": "#E93D82", "backing-vocals": "#D6409F", "timecode": "#8B8D98",
    ]

    /// A stem type's, for one the project hasn't used yet.
    public static func stem(_ type: String) -> String? { stems[type] }
}
