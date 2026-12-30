import Foundation
import MarkeryModel

/// What's to go to a video editor, beside the song itself.
public struct EditSettings {
    /// Of the video, or what most people use.
    public var width = 1920
    public var height = 1080
    public var hasSections = true
    /// Where each stem's file is for the other program, or nil to leave it out.
    public var path: (SongSheet.Stem) -> URL?

    public init(path: @escaping (SongSheet.Stem) -> URL?) { self.path = path }
}

extension SongSheet {
    /// The nearest of some colours that a program has.
    static func nearest(_ hex: String?, in colours: [String]) -> Int? {
        func parts(_ hex: String) -> [Int]? {
            guard hex.count == 7, let value = Int(hex.dropFirst(), radix: 16) else { return nil }
            return [value >> 16 & 255, value >> 8 & 255, value & 255]
        }
        guard let wanted = hex.flatMap(parts) else { return nil }
        func apart(_ other: String) -> Int {
            zip(wanted, parts(other)!).reduce(0) { sum, pair in
                let gap = pair.0 - pair.1
                return sum + gap * gap
            }
        }
        return colours.indices.min { apart(colours[$0]) < apart(colours[$1]) }
    }
}

// MARK: Premiere

extension SongSheet {
    /// Premiere's own marker colours.
    static let premiereColours = [
        "#718637", "#D22C36", "#AF8BB1", "#E96F24", "#D0A12B", "#FFFFFF", "#428DFC", "#19F4D6",
    ]

    /// A sequence, in the XML that Premiere and others import from Final Cut
    /// Pro 7: the song's stems on tracks of their own, and the markers on the
    /// sequence.
    public func premiere(_ settings: EditSettings) -> String {
        let rate = rate ?? .fps25
        let rates = XML("rate", [XML("timebase", "\(rate.nominal)"), XML("ntsc", rate.isDrop ? "TRUE" : "FALSE")])
        let half = Ticks(rate.ticksPerFrame / 2)
        func frame(_ time: Ticks) -> Int64 { Timecode(at: time + half, rate: rate).frame }
        let there = stems.compactMap { stem in settings.path(stem).map { (stem: stem, url: $0) } }
        let longest = max(length, there.map(\.stem.length).max() ?? length)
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
                media.append(XML("audio", [sound, XML("channelcount", "\(min(2, stem.channels))")]))
            }
            let path = "file://localhost" + url.absoluteURL.path(percentEncoded: true)
            return XML(
                "file",
                [
                    XML("name", url.lastPathComponent), XML("pathurl", path), rates,
                    XML("duration", "\(frame(stem.length))"), XML("media", media),
                ], id)
        }
        func clip(_ place: Int, _ id: String, _ rest: [XML], _ kind: [String: String] = [:]) -> XML {
            let stem = there[place].stem
            let length = "\(max(1, frame(stem.length)))"
            let parts = [
                XML("name", stem.name), XML("enabled", "TRUE"), XML("duration", length), rates, XML("start", "0"),
                XML("end", length), XML("in", "0"), XML("out", length), file(place),
            ]
            return XML("clipitem", parts + rest, kind.merging(["id": id]) { $1 })
        }

        let pictures = there.indices.filter { there[$0].stem.isVideo }.map { place in
            XML("track", [clip(place, "video-\(place + 1)", [])])
        }
        var sounds: [XML] = []
        for (place, (stem, _)) in there.enumerated() where stem.channels > 0 {
            let isStereo = stem.channels > 1
            // each side has a track, which Premiere puts together as one
            for side in 1...(isStereo ? 2 : 1) {
                var rest = stem.gain == 1 ? [] : [Self.level(stem.gain)]
                rest.append(XML("sourcetrack", [XML("mediatype", "audio"), XML("trackindex", "\(side)")]))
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
                            "currentExplodedIndex": "\(side - 1)", "totalExplodedTrackCount": isStereo ? "2" : "1",
                            "premiereTrackType": isStereo ? "Stereo" : "Mono",
                        ]))
            }
        }

        func marker(_ name: String, _ note: String, _ colour: String?, _ time: Ticks, _ length: Ticks?) -> XML {
            let end = length.flatMap { $0 > Ticks(0) ? "\(frame(time + $0))" : nil } ?? "-1"
            let parts = [XML("comment", note), XML("name", name), XML("in", "\(frame(time))"), XML("out", end)]
            return XML("marker", parts + (Self.premiereColour(colour).map { [XML("pproColor", "\($0)")] } ?? []))
        }
        var markers: [(time: Ticks, xml: XML)] = []
        for section in sections where settings.hasSections {
            let length = section.end - section.time
            markers.append((section.time, marker(section.label, "", section.colour, section.time, length)))
        }
        for lane in lanes {
            for one in lane.markers {
                let name = one.label.isEmpty ? lane.name : "\(lane.name): \(one.label)"
                markers.append((one.time, marker(name, one.note, one.colour ?? lane.colour, one.time, one.length)))
            }
        }
        markers.sort { $0.time < $1.time }

        let begin = Timecode(at: (start ?? Ticks(0)) + half, rate: rate)
        let timecode = XML(
            "timecode",
            [
                rates, XML("string", begin.description), XML("frame", "\(begin.frame)"),
                XML("displayformat", rate.isDrop ? "DF" : "NDF"),
            ])
        let audio = [XML("numOutputChannels", "2"), XML("format", [sound])] + sounds
        let media = XML("media", [XML("video", [XML("format", [picture])] + pictures), XML("audio", audio)])
        let about = [XML("name", name), XML("duration", "\(max(1, frame(longest)))"), rates, timecode, media]
        let sequence = XML("sequence", about + markers.map(\.xml), ["id": "sequence-1"])
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE xmeml>\n"
            + XML("xmeml", [sequence], ["version": "4"]).text()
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

extension SongSheet {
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
        var name: String
        var label: Int
        var marks: [Mark]
    }
    private struct Footage: Encodable {
        var name: String
        /// Escaped, as After Effects takes a path to be.
        var path: String
        var isMuted: Bool
        /// In decibels.
        var level: Double
    }
    private struct Comp: Encodable {
        var name: String
        var width: Int
        var height: Int
        var rate: Double
        var start: Double
        var length: Double
        var sections: [Mark]
        var lanes: [Layer]
        var files: [Footage]
    }

    /// A script that makes a comp: the sections are its markers, each lane is a
    /// null with markers of its own, and the stems are layers.
    public func afterEffects(_ settings: EditSettings) throws -> String {
        let rate = rate ?? .fps25
        func label(_ colour: String?) -> Int {
            Self.nearest(colour, in: Self.afterEffectsLabels).map { $0 + 1 } ?? 0
        }
        // A layer has one marker at a time, so those in the same frame are one.
        func joined(_ marks: [Mark]) -> [Mark] {
            var all: [Mark] = []
            for mark in marks.sorted(by: { $0.time < $1.time }) {
                if let last = all.last, mark.time - last.time < Ticks(rate.ticksPerFrame / 2).seconds {
                    all[all.count - 1].text = [last.text, mark.text].filter { !$0.isEmpty }.joined(separator: ", ")
                    all[all.count - 1].length = max(last.length, mark.length)
                } else {
                    all.append(mark)
                }
            }
            return all
        }
        let files = stems.compactMap { stem -> Footage? in
            guard let url = settings.path(stem) else { return nil }
            return Footage(
                name: stem.name, path: url.absoluteURL.path(percentEncoded: true), isMuted: stem.isMuted,
                level: stem.gain > 0 ? 20 * log10(stem.gain) : -192)
        }
        let parts = sections.map { section in
            Mark(
                time: section.time.seconds, length: (section.end - section.time).seconds, text: section.label,
                label: label(section.colour))
        }
        let layers = lanes.map { lane in
            let marks = lane.markers.map { one in
                Mark(
                    time: one.time.seconds, length: one.length?.seconds ?? 0,
                    text: [one.label, one.note].filter { !$0.isEmpty }.joined(separator: "\n"),
                    label: label(one.colour ?? lane.colour))
            }
            return Layer(name: lane.name, label: label(lane.colour), marks: joined(marks))
        }
        let longest = max(length, stems.map(\.length).max() ?? length)
        let comp = Comp(
            name: name, width: settings.width, height: settings.height,
            rate: rate.isDrop ? 30_000.0 / 1001 : Double(rate.nominal), start: start?.seconds ?? 0,
            // three hours is the longest a comp can be
            length: min(max(longest.seconds, 1), 10_800), sections: settings.hasSections ? joined(parts) : [],
            lanes: layers, files: files)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let song = String(decoding: try encoder.encode(comp), as: UTF8.self)
        // Nothing in it but plain characters, whatever encoding it's read as.
        let plain = song.utf16.map { $0 < 128 ? String(UnicodeScalar(UInt8($0))) : Self.escaped($0) }.joined()
        return Self.script.replacing("$SONG$", with: plain, maxReplacements: 1)
    }

    private static func escaped(_ unit: UInt16) -> String {
        let text = String(unit, radix: 16)
        return "\\u" + String(repeating: "0", count: 4 - text.count) + text
    }

    private static let script = """
        // Made by Markery. In After Effects, choose File > Scripts > Run Script File.
        (function () {
            var song = $SONG$;
            var missing = [];

            function mark(property, marks) {
                for (var i = 0; i < marks.length; i++) {
                    var value = new MarkerValue(marks[i].text);
                    value.duration = marks[i].length;
                    // not in older versions
                    try { value.label = marks[i].label; } catch (e) {}
                    property.setValueAtTime(marks[i].time, value);
                }
            }

            function nothing(comp, name, label) {
                var layer = comp.layers.addNull(song.length);
                layer.name = name;
                layer.label = label;
                layer.guideLayer = true;
                layer.enabled = false;
                return layer;
            }

            app.beginUndoGroup("Import " + song.name + " from Markery");
            try {
                if (!app.project) { app.newProject(); }
                var folder = app.project.items.addFolder(song.name);
                var comp = app.project.items.addComp(song.name, song.width, song.height, 1, song.length, song.rate);
                comp.parentFolder = folder;
                comp.displayStartTime = song.start;
                for (var f = song.files.length - 1; f >= 0; f--) {
                    var about = song.files[f];
                    var file = new File(about.path);
                    var item = null;
                    try { if (file.exists) { item = app.project.importFile(new ImportOptions(file)); } } catch (e) {}
                    if (!item) { missing.push(about.name); continue; }
                    item.parentFolder = folder;
                    var layer = comp.layers.add(item);
                    layer.name = about.name;
                    if (layer.hasAudio) {
                        layer.audioEnabled = !about.isMuted;
                        if (about.level !== 0) {
                            layer.property("Audio").property("Audio Levels").setValue([about.level, about.level]);
                        }
                    }
                }
                for (var l = song.lanes.length - 1; l >= 0; l--) {
                    var lane = nothing(comp, song.lanes[l].name, song.lanes[l].label);
                    mark(lane.property("Marker"), song.lanes[l].marks);
                }
                if (song.sections.length > 0) {
                    // a comp's own markers came later than layers'
                    mark(comp.markerProperty || nothing(comp, "Sections", 0).property("Marker"), song.sections);
                }
                comp.openInViewer();
            } finally {
                app.endUndoGroup();
            }
            if (missing.length > 0) { alert("These couldn't be imported: " + missing.join(", ")); }
        })();

        """
}
