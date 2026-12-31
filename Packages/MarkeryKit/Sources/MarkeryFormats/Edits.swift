import Foundation
import MarkeryModel

/// What's to go to a video editor, beside the track itself.
public struct EditSettings {
    /// Of the video, or what most people use.
    public var width = 1920
    public var height = 1080
    public var hasSections = true
    /// Where each stem's file is for the other program, or nil to leave it out.
    public var path: (TrackSheet.Stem) -> URL?
    /// A clear picture, for Premiere to show the lanes with.
    public var clear: URL?

    public init(path: @escaping (TrackSheet.Stem) -> URL?) { self.path = path }
}

/// A lane as a video editor has it: on whole frames, with one marker in each.
struct EditLane {
    struct Mark {
        var frame: Int64
        /// How many frames it lasts.
        var length: Int64
        var names: [String]
        var notes: [String]
        var colour: String?
    }
    struct Key {
        var frame: Int64
        var level: Double
        var curve: Levels.Curve
    }
    var lane: TrackSheet.Lane
    var marks: [Mark] = []
    var keys: [Key] = []

    /// `last` is where the track ends, as nothing can be after that.
    init(_ lane: TrackSheet.Lane, rate: TimecodeRate, last: Int64) {
        self.lane = lane
        if !lane.curve.isEmpty {
            // straight from one frame to another, as near as can be seen
            for (time, value) in lane.curve.lines(within: 0.005) {
                let frame = Int64((time * Double(Ticks.perSecond) / Double(rate.ticksPerFrame)).rounded())
                if keys.last?.frame == frame { keys.removeLast() }
                keys.append(.init(frame: frame, level: value, curve: .linear))
            }
            return
        }
        let half = Ticks(rate.ticksPerFrame / 2)
        func frame(_ time: Ticks) -> Int64 { Timecode(at: time + half, rate: rate).frame }
        func time(_ frame: Int64) -> Ticks { Ticks(frame * rate.ticksPerFrame) }
        var fades: [(time: Ticks, length: Ticks, fades: Fades)] = []
        for marker in lane.markers.sorted(by: { $0.time < $1.time }) where frame(marker.time) < last {
            let start = frame(marker.time)
            var (long, own) = (marker.length ?? Ticks(0), marker.fades.over(lane.fades))
            if lane.isStack { (long, own) = own.inside(long) }
            let length = max(0, min(frame(marker.time + long), last) - start)
            own.fadeIn = own.fadeIn.map { time(frame($0)) }
            own.fadeOut = own.fadeOut.map { time(frame($0)) }
            let (names, notes) = ([marker.label].filter { !$0.isEmpty }, [marker.note].filter { !$0.isEmpty })
            if let end = marks.indices.last, marks[end].frame == start {
                marks[end].length = max(marks[end].length, length)
                marks[end].names += names
                marks[end].notes += notes
                // the longest of each, as they're all there at once
                let there = fades[end].fades
                own.fadeIn = max(there.fadeIn ?? Ticks(0), own.fadeIn ?? Ticks(0))
                own.fadeOut = max(there.fadeOut ?? Ticks(0), own.fadeOut ?? Ticks(0))
                fades[end] = (time(start), time(marks[end].length), own)
            } else {
                marks.append(
                    .init(
                        frame: start, length: length, names: names, notes: notes,
                        colour: marker.colour ?? lane.colour))
                fades.append((time(start), time(length), own))
            }
        }
        keys = Levels(fades, least: time(1)).keys.map { .init(frame: frame($0.time), level: $0.level, curve: $0.curve) }
    }
}

extension TrackSheet {
    /// The nearest of some colours that a program has, by how they look (in
    /// Oklab) and more by hue than by how light they are: by their red, green
    /// and blue, a light red is nearer to orange.
    static func nearest(_ hex: String?, in colours: [String]) -> Int? {
        func look(_ hex: String) -> [Double]? {
            guard hex.count == 7, let value = Int(hex.dropFirst(), radix: 16) else { return nil }
            let (r, g, b) = (light(value >> 16 & 255), light(value >> 8 & 255), light(value & 255))
            let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
            let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
            let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
            return [
                (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s) / 2,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
            ]
        }
        func light(_ part: Int) -> Double {
            let part = Double(part) / 255
            return part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4)
        }
        guard let wanted = hex.flatMap(look) else { return nil }
        func apart(_ other: String) -> Double {
            zip(wanted, look(other)!).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }
        }
        return colours.indices.min { apart(colours[$0]) < apart(colours[$1]) }
    }
}

// MARK: Lyrics

extension TrackSheet {
    /// As subtitles, which are counted from the start of the track. A line goes
    /// when the next one comes.
    public var subtitles: String {
        func text(_ time: Ticks) -> String {
            let all = Int((time.seconds * 1000).rounded())
            return String(
                format: "%02d:%02d:%02d,%03d", all / 3_600_000, all / 60_000 % 60, all / 1000 % 60, all % 1000)
        }
        return shownLyrics.enumerated().map { "\($0 + 1)\n\(text($1.time)) --> \(text($1.end))\n\($1.text)\n" }
            .joined(separator: "\n")
    }
}

// MARK: Premiere

extension TrackSheet {
    /// Premiere's own marker colours.
    static let premiereColours = [
        "#718637", "#D22C36", "#AF8BB1", "#E96F24", "#D0A12B", "#FFFFFF", "#428DFC", "#19F4D6",
    ]

    /// A sequence, in the XML that Premiere and others import from Final Cut
    /// Pro 7: the track's stems on tracks of their own, and the markers on the
    /// sequence.
    public func premiere(_ settings: EditSettings) -> String {
        let rate = rate ?? .fps25
        let rates = XML("rate", [XML("timebase", "\(rate.nominal)"), XML("ntsc", rate.isDrop ? "TRUE" : "FALSE")])
        let half = Ticks(rate.ticksPerFrame / 2)
        func frame(_ time: Ticks) -> Int64 { Timecode(at: time + half, rate: rate).frame }
        let there = stems.compactMap { stem in settings.path(stem).map { (stem: stem, url: $0) } }
        let longest = max(length, there.map(\.stem.end).max() ?? length)
        let size = [XML("width", "\(settings.width)"), XML("height", "\(settings.height)")]
        let picture = XML("samplecharacteristics", [rates] + size + [XML("pixelaspectratio", "square")])
        let sound = XML("samplecharacteristics", [XML("depth", "16"), XML("samplerate", "48000")])

        var described: Set<Int> = []
        func file(_ place: Int) -> XML {
            let (stem, url) = there[place]
            let id = ["id": "file-\(place + 1)"]
            // told once, and after that by its id
            guard described.insert(place).inserted else { return XML("file", [], id) }
            var media: [XML] = []
            if stem.isVideo { media.append(XML("video", [picture])) }
            if stem.channels > 0 {
                media.append(
                    XML("audio", [sound, XML("channelcount", "\(max(min(2, stem.channels), stem.picked.max() ?? 0))")]))
            }
            let path = "file://localhost" + url.absoluteURL.path(percentEncoded: true)
            return XML(
                "file",
                [
                    XML("name", url.lastPathComponent), XML("pathurl", path), rates,
                    XML("duration", "\(frame(stem.fileLength ?? stem.length))"), XML("media", media),
                ], id)
        }
        func clip(_ place: Int, _ id: String, _ rest: [XML], _ kind: [String: String] = [:]) -> XML {
            let stem = there[place].stem
            let length = max(1, frame(stem.length))
            let (start, from) = (frame(stem.time), frame(stem.mediaStart))
            let parts = [
                XML("name", stem.name), XML("enabled", "TRUE"),
                XML("duration", "\(max(length, frame(stem.fileLength ?? stem.length)))"), rates,
                XML("start", "\(start)"), XML("end", "\(start + length)"), XML("in", "\(from)"),
                XML("out", "\(from + length)"), file(place),
            ]
            return XML("clipitem", parts + rest, kind.merging(["id": id]) { $1 })
        }

        let pictures = there.indices.filter { there[$0].stem.isVideo }.map { place in
            XML("track", [clip(place, "video-\(place + 1)", [])])
        }
        var sounds: [XML] = []
        for (place, (stem, _)) in there.enumerated() where stem.channels > 0 {
            let picked = stem.picked
            let isStereo = picked.count > 1
            // each side has a track, which Premiere puts together as one
            for side in 1...(isStereo ? 2 : 1) {
                var rest = stem.gain == 1 ? [] : [Self.level(stem.gain)]
                rest.append(XML("sourcetrack", [XML("mediatype", "audio"), XML("trackindex", "\(picked[side - 1])")]))
                if isStereo {
                    for other in 1...2 {
                        let id = XML("linkclipref", "audio-\(place + 1)-\(other)")
                        rest.append(XML("link", [id, XML("mediatype", "audio")]))
                    }
                }
                let kind = ["premiereChannelType": isStereo ? "stereo" : "mono"]
                sounds.append(
                    XML(
                        "track",
                        [
                            clip(place, "audio-\(place + 1)-\(side)", rest, kind),
                            XML("enabled", stem.isMuted ? "FALSE" : "TRUE"), XML("locked", "FALSE"),
                            XML("outputchannelindex", "\(side)"),
                        ],
                        [
                            "currentExplodedTrackIndex": "\(side - 1)", "totalExplodedTrackCount": isStereo ? "2" : "1",
                            "premiereTrackType": isStereo ? "Stereo" : "Mono",
                        ]))
            }
        }

        func marker(_ name: String, _ note: String, _ colour: String?, _ frame: Int64, _ length: Int64) -> XML {
            let end = length > 0 ? "\(frame + length)" : "-1"
            let parts = [XML("comment", note), XML("name", name), XML("in", "\(frame)"), XML("out", end)]
            return XML("marker", parts + (Self.premiereColour(colour).map { [XML("pproColor", "\($0)")] } ?? []))
        }
        let marks = (settings.hasSections ? sections : []).map { one in
            marker(one.label, "", one.colour, frame(one.time), max(0, frame(one.end) - frame(one.time)))
        }
        // Each lane is a clear still on a track of its own, with the lane's
        // markers, whose opacity follows the fades. The first is at the top.
        let end = max(1, frame(longest))
        var lanes: [XML] = []
        for (place, lane) in self.lanes.enumerated().reversed() where !lane.isEmpty {
            guard let clear = settings.clear else { break }
            let lane = EditLane(lane, rate: rate, last: end)
            let path = "file://localhost" + clear.absoluteURL.path(percentEncoded: true)
            let file = XML(
                "file",
                [
                    XML("name", clear.lastPathComponent), XML("pathurl", path), rates,
                    XML("media", [XML("video", [picture])]),
                ], ["id": "file-lane-\(place + 1)"])
            let markers = lane.marks.map { mark in
                let name = mark.names.isEmpty ? lane.lane.name : mark.names.joined(separator: ", ")
                return marker(name, mark.notes.joined(separator: "\n"), mark.colour, mark.frame, mark.length)
            }
            let about = [
                // so that each is an item of its own, with its own markers
                XML("masterclipid", "lane-\(place + 1)"), XML("name", lane.lane.name), XML("enabled", "TRUE"),
                XML("duration", "\(end)"), rates, XML("start", "0"), XML("end", "\(end)"), XML("in", "0"),
                XML("out", "\(end)"), XML("stillframe", "TRUE"), XML("alphatype", "straight"), file,
                Self.opacity(lane.keys, last: end),
            ]
            let label = Self.nearest(lane.lane.colour, in: Self.premiereLabels.map(\.colour))
            let labels = label.map { [XML("labels", [XML("label2", Self.premiereLabels[$0].name)])] } ?? []
            lanes.append(XML("track", [XML("clipitem", about + markers + labels, ["id": "lane-\(place + 1)"])]))
        }

        let begin = Timecode(at: (start ?? Ticks(0)) + half, rate: rate)
        let timecode = XML(
            "timecode",
            [
                rates, XML("string", begin.description), XML("frame", "\(begin.frame)"),
                XML("displayformat", rate.isDrop ? "DF" : "NDF"),
            ])
        let audio = [XML("numOutputChannels", "2"), XML("format", [sound])] + sounds
        let media = XML("media", [XML("video", [XML("format", [picture])] + pictures + lanes), XML("audio", audio)])
        let about = [XML("name", name), XML("duration", "\(max(1, frame(longest)))"), rates, timecode, media]
        let sequence = XML("sequence", about + marks, ["id": "sequence-1"])
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE xmeml>\n"
            + XML("xmeml", [sequence], ["version": "4"]).text()
    }

    /// Its clip colours, as they come.
    static let premiereLabels: [(name: String, colour: String)] = [
        ("Violet", "#3E0AAE"), ("Iris", "#004B67"), ("Caribbean", "#2A5507"), ("Lavender", "#751187"),
        ("Cerulean", "#05555B"), ("Forest", "#3D4A00"), ("Rose", "#8C0235"), ("Mango", "#893A04"),
        ("Purple", "#6100B7"), ("Blue", "#122D9A"), ("Teal", "#014E45"), ("Magenta", "#840D58"),
        ("Tan", "#6F5A45"), ("Green", "#0D5D27"), ("Brown", "#5D3B06"), ("Yellow", "#6F6619"),
    ]

    /// Its keyframes come in straight, however they're written.
    private static func opacity(_ keys: [EditLane.Key], last: Int64) -> XML {
        var said: [(frame: Int64, level: Double)] = []
        for (place, key) in keys.enumerated() where key.frame <= last {
            said.append((key.frame, key.level))
            // one that holds and then jumps needs saying again just before
            let next = place + 1 < keys.count ? keys[place + 1] : nil
            if key.curve == .hold, let next, next.level != key.level, next.frame - 1 > key.frame, next.frame <= last {
                said.append((next.frame - 1, key.level))
            }
        }
        let parts = said.map {
            XML("keyframe", [XML("when", "\($0.frame)"), XML("value", String(format: "%.2f", $0.level * 100))])
        }
        let about = [
            XML("parameterid", "opacity"), XML("name", "opacity"), XML("valuemin", "0"), XML("valuemax", "100"),
            XML("value", "0"),
        ]
        let effect = [
            XML("name", "Opacity"), XML("effectid", "opacity"), XML("effectcategory", "motion"),
            XML("effecttype", "motion"), XML("mediatype", "video"), XML("parameter", about + parts),
        ]
        return XML("filter", [XML("effect", effect)])
    }

    private static func level(_ gain: Double) -> XML {
        let level = XML(
            "parameter",
            [
                XML("parameterid", "level"), XML("name", "Level"), XML("valuemin", "0"), XML("valuemax", "3.98107"),
                XML("value", "\(gain)"),
            ])
        let kinds = ["effectid", "effectcategory", "effecttype"].map { XML($0, "audiolevels") }
        let effect = [XML("name", "Audio Levels")] + kinds + [XML("mediatype", "audio"), level]
        return XML("filter", [XML("effect", effect)])
    }

    /// As it writes them: solid, then blue, green and red.
    static func premiereColour(_ colour: String?) -> Int64? {
        guard let place = nearest(colour, in: premiereColours),
            let hex = Int64(premiereColours[place].dropFirst(), radix: 16)
        else { return nil }
        let (red, green, blue) = (hex >> 16, hex >> 8 & 255, hex & 255)
        return 255 << 24 | blue << 16 | green << 8 | red
    }
}

/// A little of XML: enough to write it.
struct XML {
    var name: String
    var content: String?
    var inside: [XML] = []
    var attributes: [String: String] = [:]

    init(_ name: String, _ content: String) { (self.name, self.content) = (name, content) }
    init(_ name: String, _ inside: [XML], _ attributes: [String: String] = [:]) {
        (self.name, self.inside, self.attributes) = (name, inside, attributes)
    }

    func text(_ indent: String = "") -> String {
        let more = attributes.sorted { $0.key < $1.key }.map { " \($0.key)=\"\(Self.safe($0.value))\"" }.joined()
        if let content { return "\(indent)<\(name)\(more)>\(Self.safe(content))</\(name)>\n" }
        if inside.isEmpty { return "\(indent)<\(name)\(more)/>\n" }
        let parts = inside.map { $0.text(indent + "  ") }.joined()
        return "\(indent)<\(name)\(more)>\n\(parts)\(indent)</\(name)>\n"
    }

    static func safe(_ text: String) -> String {
        var safe = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": safe += "&amp;".unicodeScalars
            case "<": safe += "&lt;".unicodeScalars
            case ">": safe += "&gt;".unicodeScalars
            case "\"": safe += "&quot;".unicodeScalars
            case "\n", "\t": safe.append(scalar)
            default:
                // there's no way to write the rest of these in XML
                if scalar.value >= 32, scalar.value != 0xFFFE, scalar.value != 0xFFFF { safe.append(scalar) }
            }
        }
        return String(safe)
    }
}

// MARK: After Effects

extension TrackSheet {
    /// Its labels as they come, in order from 1.
    static let afterEffectsLabels = [
        "#B53838", "#E4D84C", "#A9CBC7", "#E5BCC9", "#A9A9CA", "#E7C19E", "#B3C7B3", "#677DE0", "#4AA44C", "#8E2C9A",
        "#E8920D", "#7F452A", "#F46DD6", "#3DA2A5", "#A89677", "#1E401E",
    ]

    private struct Mark: Encodable {
        var time: Double
        var length: Double
        var text: String
        var label: Int
    }
    private struct Layer: Encodable {
        var id: String
        var name: String
        var label: Int
        var marks: [Mark]
        /// When, how far up out of 100, and how it goes to the next.
        var times: [Double]
        var levels: [Double]
        /// 0 holds, 1 is linear and 2 is eased.
        var curves: [Int]
        /// How fast it's going into and out of each, a second, and how much of
        /// the way there or from there that lasts, out of 100. Only for a curve.
        var eases: [[Double]]?
    }
    private struct Footage: Encodable {
        var id: String
        var name: String
        /// Escaped, as After Effects takes a path to be.
        var path: String
        var isMuted: Bool
        /// In decibels.
        var level: Double
        /// Where in the track it starts, where in the file, and for how long, in
        /// seconds.
        var time: Double
        var from: Double
        var length: Double
    }
    /// The words that are shown from a time: none, once a line's over.
    private struct Words: Encodable {
        var time: Double
        var text: String
    }
    private struct Comp: Encodable {
        var lyrics: [Words]
        var id: String
        var name: String
        var width: Int
        var height: Int
        var rate: Double
        var isDrop: Bool
        var start: Double
        var length: Double
        var sections: [Mark]
        var lanes: [Layer]
        var files: [Footage]
    }

    /// A script that makes a comp: the sections are its markers, each lane is a
    /// null with markers of its own and a slider that follows its fades, and the
    /// stems are layers. Run in a project that has the track from before, it
    /// changes what's there, so what's been tied to the nulls still is.
    public func afterEffects(_ settings: EditSettings) throws -> String {
        let rate = rate ?? .fps25
        let frames = rate.isDrop ? 30_000.0 / 1001 : Double(rate.nominal)
        let longest = max(length, stems.map(\.end).max() ?? length)
        // Whole frames, or it leaves the last part of one off; and three hours
        // is the longest a comp can be.
        let last = min((max(longest.seconds, 1) * frames - 0.001).rounded(.up), (10_800 * frames).rounded(.down))
        func label(_ colour: String?) -> Int {
            Self.nearest(colour, in: Self.afterEffectsLabels).map { $0 + 1 } ?? 0
        }
        func marks(_ lane: EditLane) -> [Mark] {
            lane.marks.map { mark in
                Mark(
                    time: Double(mark.frame) / frames, length: Double(mark.length) / frames,
                    text: ([mark.names.joined(separator: ", ")] + mark.notes).filter { !$0.isEmpty }
                        .joined(separator: "\n"),
                    label: label(mark.colour))
            }
        }
        let files = stems.compactMap { stem -> Footage? in
            guard let url = settings.path(stem) else { return nil }
            return Footage(
                id: stem.id, name: stem.name, path: url.absoluteURL.path(percentEncoded: true), isMuted: stem.isMuted,
                level: stem.gain > 0 ? 20 * log10(stem.gain) : -192, time: stem.time.seconds,
                from: stem.mediaStart.seconds, length: stem.length.seconds)
        }
        let parts = Lane(
            name: "Sections",
            markers: sections.map {
                Marker(name: $0.label, colour: $0.colour, time: $0.time, length: $0.end - $0.time)
            })
        let layers = lanes.map { lane in
            if !lane.curve.isEmpty { return Self.layer(lane, label: label(lane.colour)) }
            let edit = EditLane(lane, rate: rate, last: Int64(last))
            return Layer(
                id: lane.id, name: lane.name, label: label(lane.colour), marks: marks(edit),
                times: edit.keys.map { Double($0.frame) / frames }, levels: edit.keys.map { $0.level * 100 },
                curves: edit.keys.map { $0.curve == .hold ? 0 : $0.curve == .linear ? 1 : 2 })
        }
        var words: [Int64: String] = [:]
        for line in lyrics {
            func frame(_ time: Ticks) -> Int64 {
                Timecode(at: time + Ticks(rate.ticksPerFrame / 2), rate: rate).frame
            }
            let start = frame(line.time)
            guard start < Int64(last) else { continue }
            // the line before may run on to here
            for at in words.keys where at >= start { words[at] = nil }
            words[start] = line.text
            words[max(start + 1, frame(line.end))] = ""
        }
        // nothing's sung before the first
        if let first = words.keys.min(), first > 0 { words[0] = "" }
        let comp = Comp(
            lyrics: words.sorted { $0.key < $1.key }.map { Words(time: Double($0.key) / frames, text: $0.value) },
            id: id, name: name, width: settings.width, height: settings.height, rate: frames, isDrop: rate.isDrop,
            start: start?.seconds ?? 0, length: last / frames,
            sections: settings.hasSections ? marks(EditLane(parts, rate: rate, last: Int64(last))) : [],
            lanes: layers, files: files)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let track = String(decoding: try encoder.encode(comp), as: UTF8.self)
        // Nothing in it but plain characters, whatever encoding it's read as.
        let plain = track.utf16.map { $0 < 128 ? String(UnicodeScalar(UInt8($0))) : Self.escaped($0) }.joined()
        return Self.script.replacing("$TRACK$", with: plain, maxReplacements: 1)
    }

    /// A curve as it is, since After Effects has the same kind.
    private static func layer(_ lane: Lane, label: Int) -> Layer {
        let (points, pieces) = (lane.curve.points, lane.curve.pieces)
        /// One side of a piece: how steep its handle is, and how long.
        func ease(_ x: Double, _ y: Double, _ piece: Curve.Piece) -> [Double] {
            let whole = piece.x.3 - piece.x.0
            guard whole > 0 else { return [0, 100 / 6] }
            // none is as good as the shortest that it takes
            guard abs(x) > whole / 1000 else { return [(piece.y.3 - piece.y.0) / whole * 100, 0.1] }
            return [y / x * 100, min(100, abs(x) / whole * 100)]
        }
        func isLine(_ piece: Curve.Piece) -> Bool { piece.x.1 == piece.x.0 && piece.x.2 == piece.x.3 }
        var times: [Double] = []
        // two can't be in the same place
        for point in points { times.append(max(point.time.seconds, (times.last ?? -1) + 0.001)) }
        let still = [0, 100.0 / 6]
        let eases = points.indices.map { place in
            let before = place > 0 ? pieces[place - 1] : nil
            let after = place < pieces.count ? pieces[place] : nil
            return (before.map { ease($0.x.3 - $0.x.2, $0.y.3 - $0.y.2, $0) } ?? still)
                + (after.map { ease($0.x.1 - $0.x.0, $0.y.1 - $0.y.0, $0) } ?? still)
        }
        return Layer(
            id: lane.id, name: lane.name, label: label, marks: [], times: times, levels: points.map { $0.value * 100 },
            curves: points.indices.map { $0 < pieces.count && !isLine(pieces[$0]) ? 2 : 1 }, eases: eases)
    }

    private static func escaped(_ unit: UInt16) -> String {
        let text = String(unit, radix: 16)
        return "\\u" + String(repeating: "0", count: 4 - text.count) + text
    }

    private static let script = """
        // Made by Markery. In After Effects, choose File > Scripts > Run Script File.
        // Run a newer one in the same project and it changes what this made. To follow
        // a lane, use thisComp.layer("Kick").effect("Level")("Slider") in an expression:
        // it's from 0 to 100.
        (function () {
            var track = $TRACK$;
            var missing = [];
            var GREEN = 9;

            // What this made before says so in its comment.
            function tag(id) { return id ? "Markery " + id : ""; }

            // Only Markery's own are replaced: anybody else's stay.
            function mark(property, marks, moved) {
                for (var k = property.numKeys; k > 0; k--) {
                    if (property.keyValue(k).getParameters().markery) { property.removeKey(k); }
                }
                for (var i = 0; i < marks.length; i++) {
                    var value = new MarkerValue(marks[i].text);
                    value.duration = marks[i].length;
                    value.setParameters({ markery: "1" });
                    // not in older versions
                    try { value.label = marks[i].label; } catch (e) {}
                    property.setValueAtTime(marks[i].time + moved, value);
                }
            }

            function nothing(comp, name, label) {
                var layer = comp.layers.addNull(comp.duration);
                layer.name = name;
                layer.label = label;
                layer.guideLayer = true;
                layer.enabled = false;
                return layer;
            }

            function follow(layer, lane, moved) {
                var effects = layer.property("ADBE Effect Parade");
                var effect = null;
                for (var e = 1; e <= effects.numProperties; e++) {
                    var one = effects.property(e);
                    if (one.matchName === "ADBE Slider Control" && one.name === "Level") { effect = one; }
                }
                if (!effect) {
                    effect = effects.addProperty("ADBE Slider Control");
                    effect.name = "Level";
                }
                var slider = effect.property(1);
                while (slider.numKeys > 0) { slider.removeKey(slider.numKeys); }
                if (lane.times.length === 0) { slider.setValue(0); return; }
                var times = [];
                for (var t = 0; t < lane.times.length; t++) { times.push(lane.times[t] + moved); }
                slider.setValuesAtTimes(times, lane.levels);
                var types = [KeyframeInterpolationType.HOLD, KeyframeInterpolationType.LINEAR, KeyframeInterpolationType.BEZIER];
                var ease = [new KeyframeEase(0, 100 / 3)];
                for (var k = 1; k <= slider.numKeys; k++) {
                    var after = lane.curves[k - 1];
                    var before = k > 1 ? lane.curves[k - 2] : after;
                    var own = lane.eases ? lane.eases[k - 1] : null;
                    if (own) {
                        slider.setTemporalEaseAtKey(k, [new KeyframeEase(own[0], own[1])], [new KeyframeEase(own[2], own[3])]);
                    } else if (before === 2 || after === 2) {
                        slider.setTemporalEaseAtKey(k, ease, ease);
                    }
                    // it can only hold on the way out
                    slider.setInterpolationTypeAtKey(k, types[before === 0 ? 1 : before], types[after]);
                }
            }

            // Its look is yours to change: a newer one only changes the words.
            function sing(comp, lines, layer) {
                var made = !layer;
                if (made) {
                    layer = comp.layers.addText("Lyrics");
                    layer.name = "Lyrics";
                }
                var source = layer.property("ADBE Text Properties").property("ADBE Text Document");
                var look = source.numKeys > 0 ? source.keyValue(1) : source.value;
                if (made) {
                    look.fontSize = Math.round(comp.height / 18);
                    look.justification = ParagraphJustification.CENTER_JUSTIFY;
                    // or it's whatever was used last
                    look.applyFill = true;
                    look.fillColor = [1, 1, 1];
                }
                while (source.numKeys > 0) { source.removeKey(source.numKeys); }
                for (var i = 0; i < lines.length; i++) {
                    look.text = lines[i].text;
                    source.setValueAtTime(lines[i].time + layer.startTime, look);
                }
                if (made) {
                    layer.property("ADBE Transform Group").property("ADBE Position")
                        .setValue([comp.width / 2, comp.height * 0.88]);
                }
                return layer;
            }

            app.beginUndoGroup("Import " + track.name + " from Markery");
            try {
                if (!app.project) { app.newProject(); }
                var comp = null;
                var was = {};
                for (var p = 1; p <= app.project.numItems; p++) {
                    var one = app.project.item(p);
                    if (track.id && one instanceof CompItem && one.comment === tag(track.id)) { comp = one; }
                }
                var folder;
                if (comp) {
                    folder = comp.parentFolder;
                    if (comp.duration < track.length) { comp.duration = track.length; }
                    for (var w = 1; w <= comp.numLayers; w++) {
                        var layer = comp.layer(w);
                        if (layer.comment.indexOf("Markery ") === 0) { was[layer.comment] = layer; }
                    }
                } else {
                    folder = app.project.items.addFolder(track.name);
                    comp = app.project.items.addComp(track.name, track.width, track.height, 1, track.length, track.rate);
                    comp.parentFolder = folder;
                    comp.comment = tag(track.id);
                }
                if (track.isDrop) { comp.dropFrame = true; }
                comp.displayStartTime = track.start;
                var imported = {};
                for (var f = track.files.length - 1; f >= 0; f--) {
                    var about = track.files[f];
                    if (about.id && was[tag(about.id)]) { continue; }
                    var item = imported[about.path];
                    if (!item) {
                        var file = new File(about.path);
                        try { if (file.exists) { item = app.project.importFile(new ImportOptions(file)); } } catch (e) {}
                        if (!item) { missing.push(about.name); continue; }
                        item.parentFolder = folder;
                        if (!item.hasVideo) { item.label = GREEN; }
                        imported[about.path] = item;
                    }
                    var sound = comp.layers.add(item);
                    sound.name = about.name;
                    sound.comment = tag(about.id);
                    if (!item.hasVideo) { sound.label = GREEN; }
                    if (about.from > 0 || about.time > 0 || about.length < item.duration - 0.05) {
                        sound.startTime = about.time - about.from;
                        sound.inPoint = about.time;
                        sound.outPoint = about.time + about.length;
                    }
                    if (sound.hasAudio) {
                        sound.audioEnabled = !about.isMuted;
                        if (about.level !== 0) {
                            sound.property("Audio").property("Audio Levels").setValue([about.level, about.level]);
                        }
                    }
                }
                for (var l = track.lanes.length - 1; l >= 0; l--) {
                    var lane = track.lanes[l];
                    var layer = lane.id ? was[tag(lane.id)] : null;
                    if (!layer) {
                        layer = nothing(comp, lane.name, lane.label);
                        layer.comment = tag(lane.id);
                    }
                    // one that's been moved along stays moved
                    mark(layer.property("Marker"), lane.marks, layer.startTime);
                    follow(layer, lane, layer.startTime);
                }
                if (track.lyrics.length > 0) {
                    var id = track.id ? track.id + " lyrics" : "";
                    sing(comp, track.lyrics, id ? was[tag(id)] : null).comment = tag(id);
                }
                if (track.sections.length > 0) {
                    // a comp's own markers came later than layers'
                    mark(comp.markerProperty || nothing(comp, "Sections", 0).property("Marker"), track.sections, 0);
                }
                comp.openInViewer();
            } finally {
                app.endUndoGroup();
            }
            if (missing.length > 0) { alert("These couldn't be imported: " + missing.join(", ")); }
        })();

        """
}
