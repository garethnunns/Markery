import Foundation

/// The stem types a project starts with. One is added to the project when it's
/// first used, and it can add others.
public struct StemType: Hashable, Sendable {
    /// The same in all projects, so two people adding Kick add the same one.
    public let id: String
    public let name: String
    /// An SF Symbol, or `snare`, which Markery draws itself.
    public let icon: String
    /// How it's written in file names, in lower case, the words apart.
    let words: [String]

    private init(_ id: String, _ name: String, _ icon: String, _ words: [String]) {
        self.id = id
        self.name = name
        self.icon = icon
        self.words = words
    }

    /// One a project added. Files with its name in theirs are taken to be it.
    public init?(_ item: Item) {
        guard item.kind == .stemType, !item.isRemoved, let name = item[.name] else { return nil }
        self.init(item.id, name, item[.icon] ?? "waveform", [Self.words(in: name).joined(separator: " ")])
    }

    public static let timecode = StemType(
        "timecode", "TC", "clock", ["tc", "ltc", "smpte", "timecode", "time code"])

    /// All of the music in one file. It's never guessed from a name alone, as
    /// "Main Vox" isn't one: see `isMain`.
    public static let main = StemType("main", "Main", "waveform.circle", [])

    public static let all = [
        main,
        StemType(
            "drums", "Drums", "square.grid.2x2",
            ["drums", "drum", "drm", "drms", "kit", "beat", "beats"]),
        StemType("kick", "Kick", "circle.circle", ["kick", "kicks", "kik", "kck", "bd", "bass drum"]),
        StemType("snare", "Snare", "snare", ["snare", "snares", "snr", "sd"]),
        StemType("clap", "Clap", "hands.clap", ["clap", "claps", "clp"]),
        StemType("toms", "Toms", "circle.grid.2x1", ["toms", "tom", "floor tom", "rack tom"]),
        StemType(
            "hihat", "Hihat", "circle.bottomhalf.filled", ["hihat", "hihats", "hi hat", "hi hats", "hat", "hats", "hh"]),
        StemType(
            "crash", "Crash", "sparkle",
            ["crash", "crashes", "cymbal", "cymbals", "overheads", "overhead", "oh", "ride"]),
        StemType(
            "percussion", "Percussion", "circle.hexagongrid",
            ["percussion", "perc", "shaker", "shakers", "tambourine", "tamb", "conga", "congas", "bongo", "bongos"]),
        StemType("bass", "Bass", "waveform.path", ["bass", "sub", "sub bass", "808", "bs", "bass guitar"]),
        StemType(
            "guitar", "Guitar", "guitars", ["guitar", "guitars", "gtr", "gtrs", "gt", "egtr", "agtr", "acoustic"]),
        StemType("keys", "Keys", "pianokeys", ["keys", "key", "piano", "pno", "rhodes", "organ", "wurli"]),
        StemType(
            "synth", "Synth", "waveform",
            ["synth", "synths", "syn", "pad", "pads", "arp", "lead synth", "synth lead", "synth bass"]),
        StemType(
            "vocals", "Vocals", "music.mic",
            ["vocals", "vocal", "vox", "vx", "lead vocal", "lead vocals", "lead vox", "ld vox", "lv", "acapella"]),
        StemType(
            "backing-vocals", "Backing Vocals", "person.2.wave.2",
            [
                "backing vocals", "backing vocal", "backing vox", "background vocals", "bg vox", "bgv", "bgvs", "bv",
                "bvs", "bvox", "choir", "harmonies", "harmony",
            ]),
        timecode,
    ]

    /// The parts of a drum kit, in the order they're shown.
    public static let kit = ["drums", "kick", "snare", "clap", "toms", "hihat", "crash", "percussion"]

    /// The change that adds it to a project.
    public var change: Change {
        let place = Self.all.firstIndex(of: self)!
        return Change(new: .stemType, id: id).setting(.name, name).setting(.icon, icon)
            .setting(.colour, Colours.stems[id]).setting(.order, Order.start(place))
    }

    /// What a file is, from its name. The longest match wins, then the last,
    /// as names mostly end with the instrument: "Bass Track - Kick 01.wav".
    /// A project's `own` come before Markery's.
    public static func guess(from name: String, own: [StemType] = []) -> StemType? {
        let words = Self.words(in: name)
        var best: (type: StemType, length: Int, end: Int)?
        for type in own + all {
            for wanted in type.words.map({ $0.split(separator: " ").map(String.init) })
            where wanted.count <= words.count {
                for start in 0...(words.count - wanted.count)
                where Array(words[start..<(start + wanted.count)]) == wanted {
                    let end = start + wanted.count
                    if best == nil || (wanted.count, end) > (best!.length, best!.end) {
                        best = (type, wanted.count, end)
                    }
                }
            }
        }
        return best?.type
    }

    /// Whether a file that's no instrument is called what a whole mix is.
    static func isMain(_ name: String) -> Bool {
        !isInstrumental(name)
            && !Set(words(in: name)).isDisjoint(with: [
                "main", "mix", "mixdown", "master", "mastered", "premaster", "lr",
            ])
    }

    /// The music without the voice: a stem beside a vocal or the whole mix.
    public static func isInstrumental(_ name: String) -> Bool {
        !Set(words(in: name)).isDisjoint(with: ["instrumental", "inst", "instr"])
    }

    /// Whether it's one part of the music, as a drum or a voice is.
    static func isInstrument(_ type: String?) -> Bool { type != nil && type != main.id && type != timecode.id }

    /// "03_LeadVox-L" is 03, lead, vox, l.
    static func words(in name: String) -> [String] {
        var words = [""]
        var last: Character = " "
        for character in name {
            let joins = character.isLetter || character.isNumber
            // a new word at a capital, and between letters and numbers
            if !joins || (character.isUppercase && last.isLowercase)
                || (character.isNumber != last.isNumber && last != " ")
            {
                words.append("")
            }
            if joins { words[words.count - 1] += character.lowercased() }
            last = joins ? character : " "
        }
        return words.filter { !$0.isEmpty }
    }
}
