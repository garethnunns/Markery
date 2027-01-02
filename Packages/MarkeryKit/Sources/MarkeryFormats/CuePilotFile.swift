import Foundation
import MarkeryModel

/// CuePilot's own `.cue` files: JSON, with what its server answers in them as
/// text. None of it is documented: see `.claude/LEARNINGS.md`.
extension CuePilot {
    private struct File: Decodable {
        // swift-format-ignore: AlwaysUseLowerCamelCase
        var Entries: [Saved]
    }
    private struct Saved: Decodable {
        var id: String
        var category: String
        var deleted: Int?
        var content: String

        func read<Content: Decodable>() throws -> Content {
            try JSONDecoder().decode(Content.self, from: Data(content.utf8))
        }
        /// An id has those of all it's in before its own: /project/rundown/item/.
        var parent: String {
            id.split(separator: "/").dropLast().map { "/\($0)" }.joined() + "/"
        }
    }

    /// Reads a file that CuePilot exported. Its audio comes too, if `isThere`
    /// says it's on this Mac.
    public static func read(
        _ file: Data, isThere: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) throws -> Show {
        let refusal = FormatError.unreadable("It isn't a file that CuePilot exported.")
        guard let file = try? JSONDecoder().decode(File.self, from: file) else { throw refusal }
        let entries = file.Entries.filter { $0.deleted ?? 0 == 0 }
        do {
            guard let project = entries.first(where: { $0.category == "project" }) else { throw refusal }
            let about: Content = try project.read()
            func inside(_ id: String, _ category: String, _ order: [String]?) throws -> [Listed] {
                let all = try entries.filter { $0.category == category && $0.parent == id }
                    .map { Listed(id: $0.id, content: try $0.read()) }
                return Entry(entry: .init(content: .init(arrChildOrder: order)), arrEntryChildren: all).inOrder
            }
            var show = Show(name: plain(about.name), rundowns: [])
            for rundown in try inside(project.id, "rundown", about.arrChildOrder) {
                let list = TrackSheet.List(source: "cuepilot:\(rundown.id)", name: plain(rundown.content.name))
                let tracks = try inside(rundown.id, "item", rundown.content.arrChildOrder).map { item in
                    let devices = try entries.filter { $0.category == "track" && $0.parent == item.id }
                        .map { Device(content: try $0.read()) }
                    var sheet = sheet(item, devices, about)
                    sheet.list = list
                    sheet.stems = stems(devices, isThere)
                    return sheet
                }
                show.rundowns.append(Rundown(id: rundown.id, name: list.name, tracks: tracks))
            }
            guard show.rundowns.contains(where: { !$0.tracks.isEmpty }) else {
                throw FormatError.unreadable("There are no tracks in it.")
            }
            return show
        } catch is DecodingError { throw refusal }
    }

    private static func stems(_ devices: [Device], _ isThere: (URL) -> Bool) -> [TrackSheet.Stem] {
        devices.filter { $0.content.device == "media" && $0.content.archived != 1 }.flatMap { device in
            let path = plain(device.content.urlFileLocal)
            let url = URL(filePath: path)
            guard !path.isEmpty, isThere(url) else { return [TrackSheet.Stem]() }
            let name = plain(device.content.label)
            return (device.content.cues ?? []).filter { $0.enabled != 0 }.map { cue in
                var stem = TrackSheet.Stem(
                    name: name.isEmpty ? url.deletingPathExtension().lastPathComponent : name, url: url)
                stem.time = Ticks(seconds: (cue.Start ?? 0) / 1000)
                stem.mediaStart = Ticks(seconds: (cue.playbackOffset ?? 0) / 1000)
                stem.length = Ticks(seconds: (cue.Duration ?? 0) / 1000)
                stem.isMuted = device.content.enabled == 0
                return stem
            }
        }
    }

    // MARK: Writing

    /// The parts a new project has for its bars, and their colours.
    fileprivate static let parts = [
        ("", "#333333"), ("Intro", "#87bc45"), ("Verse", "#27aeef"), ("Pre Chorus", "#b33dc6"), ("Chorus", "#ea5545"),
        ("Bridge", "#ef9b20"), ("Middle", "#bdcf32"), ("Solo", "#f46a9b"), ("Ad Lib", "#edbf33"),
        ("Turn Around", "#87a443"), ("Refrain", "#00d4ce"), ("Tag", "#7d31a9"), ("Hook", "#dd3b66"),
        ("Chorus Breakdown", "#df4a2d"), ("Vamp", "#b7a43b"), ("Instrumental", "#e856b0"), ("Outro", "#74bcba"),
        ("Other", "#333333"),
    ]
    fileprivate static let cameras = [
        "#323232", "#0024ff", "#02e402", "#e2b80c", "#00e2e2", "#d80000", "#c700ff", "#007800", "#ff4900", "#007873",
        "#89002f", "#7b5e00",
    ]

    /// Which of CuePilot's parts a section is, so Verse 2 is a Verse.
    static func part(_ name: String) -> Int {
        func plain(_ text: String) -> String { text.lowercased().filter(\.isLetter) }
        let name = plain(name)
        return parts.firstIndex { plain($0.0) == name } ?? parts.count - 1
    }

    /// What a section is called after its part, as CuePilot shows the two together:
    /// 2 for Verse 2.
    static func rest(of name: String, _ part: Int) -> String {
        var rest = name[...]
        // whatever's between the words, as Pre-Chorus is Pre Chorus
        for letter in parts[part].0.lowercased() where letter.isLetter {
            guard let at = rest.firstIndex(where: \.isLetter), rest[at].lowercased() == String(letter) else {
                return name
            }
            rest = rest[rest.index(after: at)...]
        }
        return rest.trimmingCharacters(in: .whitespaces)
    }

    /// The camera that a marker's name starts with, and the rest of it: CAM05 -
    /// Wide. A lane where they all do is a mix, and any other a notify track.
    static func shot(_ name: String) -> (camera: Int, rest: String)? {
        guard let match = name.wholeMatch(of: /(?i)cam(?:era)? ?0*(\d{1,2})(?:(?: - |: | )(.*))?/),
            let camera = Int(match.1), camera <= 48
        else { return nil }
        return (camera, match.2.map(String.init) ?? "")
    }

    /// As encodeURIComponent has it.
    fileprivate static func escaped(_ text: String) -> String {
        let plain = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
        return text.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
    }
}

extension TrackSheet {
    /// A `.cue` file with this as its one item. The audio isn't in it.
    public func cuePilot(at now: Date = .now) throws -> Data {
        try CuePilot.write([.init(id: "", name: list?.name ?? "", tracks: [self])], called: "Markery", at: now)
    }

    /// What there is of it in a file: the item, then its tracks.
    fileprivate func entries(in rundown: String, of file: CuePilot.Writing) throws -> [[String: Any]] {
        typealias Object = [String: Any]
        func plain(_ text: String) -> String { CuePilot.escaped(text) }
        func time(_ time: Ticks) -> Int { file.time(time) }
        // a track can be in two rundowns
        let whole = "\(rundown) \(self.id.isEmpty ? name : self.id)"
        let item = rundown + file.id(whole) + "/"
        let stop = time(length)

        var tracks: [(id: String, entry: Object)] = []
        func add(
            _ device: String, _ name: String, label: String = "", number: Int, auto: Bool, _ more: Object = [:],
            _ cues: (String) -> [Object]
        ) throws {
            let track = item + file.id("\(whole) \(device) \(number)") + "/"
            let cues = cues(track).map { cue in
                cue.merging(
                    ["enabled": 1, "idTrack": track, "edittime": file.stamp, "lastedituser": "Markery", "flag": 0]
                ) { first, _ in first }
            }
            let content: Object = [
                "Name": plain(name), "label": plain(label), "device": device, "archived": 0, "enabled": 1,
                "tracknumber": number, "idxOscoutput": 0, "idxCueScreen": 1, "idxEndpoint": 0, "msAdded": file.stamp,
                "msOffset": 0, "lockon": false, "lockedBy": "", "lastedituser": "Markery", "autoduration": auto,
                "defaultCueDurationType": auto ? 2 : 1, "cues": cues,
            ]
            let local: Object = [
                "playbackon": true, "timelineon": true, "minimizeon": false, "snapOnCues": device == "bars" ? 0 : 1,
                "countdown": 0, "trackon": false, "filestatus": 0, "volume": 100,
            ]
            tracks.append((track, try file.entry(track, "track", content.merging(more) { first, _ in first }, local)))
        }
        func cue(_ seed: String, _ start: Int, _ duration: Int, _ type: Int, _ more: Object) -> Object {
            more.merging(["id": file.id(seed), "Start": start, "Duration": duration, "durationtype": type]) {
                first, _ in
                first
            }
        }

        try add("control", "Control", number: 0, auto: false) { _ in [] }
        let grid = TempoMap(tempo)
        var bars: [(start: Int, beats: Int, middle: Double)] = []
        if !tempo.isEmpty {
            for bar in 1... {
                guard let start = grid.seconds(bar: bar, beat: 1), let next = grid.seconds(bar: bar + 1, beat: 1),
                    next > start, start < length.seconds - 0.001
                else { break }
                let beats = grid.signature(at: start + 0.001)?.beats ?? 4
                bars.append((time(Ticks(seconds: start)), beats, (start + min(next, length.seconds)) / 2))
            }
            let last = bars.last.flatMap { _ in grid.seconds(bar: bars.count + 1, beat: 1) }.map {
                time(Ticks(seconds: $0))
            }
            try add("bars", "Bars & Beats", number: 0, auto: true) { _ in
                var before: Ticks?
                return bars.enumerated().map { place, bar in
                    let section = sections.last { $0.time.seconds <= bar.middle && $0.end.seconds > bar.middle }
                    let part = section.map { $0.name.isEmpty ? 0 : CuePilot.part($0.name) } ?? 0
                    // what it's called here, where the part doesn't say it all
                    let name = section?.time == before || part == 0 ? "" : CuePilot.rest(of: section?.name ?? "", part)
                    before = section?.time
                    let end = place + 1 < bars.count ? bars[place + 1].start : last ?? stop
                    return cue(
                        "\(whole) bar \(place)", bar.start, end - bar.start, 2,
                        [
                            "msDurationOrig": end - bar.start, "idxSignature": bar.beats - 1, "idxPart": part,
                            "text": plain(name), "textCalc": "",
                            "barnumbering": 0, "barnumberoffset": 1, "numberBar": 0,
                        ])
                }
            }
        }

        var (mixes, notes) = (0, 0)
        var lanes = lanes
        if bars.isEmpty, !sections.isEmpty {
            // without bars there's nowhere else for them
            lanes.append(
                Lane(
                    name: "Sections",
                    markers: sections.map {
                        Marker(name: $0.name, colour: $0.colour, time: $0.time, length: $0.end - $0.time)
                    }))
        }
        for (place, lane) in lanes.enumerated() where !lane.markers.isEmpty {
            let markers = lane.markers.filter { $0.time < length }.sorted { $0.time < $1.time }
            let shots = markers.map { CuePilot.shot($0.name) }
            let isMix = shots.allSatisfy { $0 != nil }
            if isMix { mixes += 1 } else { notes += 1 }
            try add(
                isMix ? "vision" : "notify", isMix ? "Vision" : "Notify", label: lane.name,
                number: isMix ? mixes : notes, auto: isMix,
                isMix
                    ? [
                        "midichannel": 1, "effectaddress": 2, "kairosLayer": 0, "kairosOutput": "", "suiteId": 0,
                        "busMode": 0, "idxChannelShift": 0, "idxTrackCueNumbering": 0, "idxTrackCueNumberingMode": 0,
                        "trackCueNumberStart": 1, "trackCueNumberGroupCameras": 1, "trackCueNumberExcludeVideos": 1,
                        "trackCueNumberAffix": 0, "trackCueNumberAffixValue": "",
                    ] : ["idxSymbol": 0, "Output": 0, "idxCueScreenShotlist": 0, "idxTrackCueNumbering": 0]
            ) { _ in
                markers.enumerated().map { at, marker in
                    let start = time(marker.time)
                    let next = at + 1 < markers.count ? time(markers[at + 1].time) : stop
                    let seed = "\(whole) \(place) \(marker.id.isEmpty ? "\(at)" : marker.id)"
                    if let shot = shots[at], isMix {
                        let fade = marker.fades.fadeIn.map(time) ?? 0
                        return cue(
                            seed, start, max(0, next - start), 1,
                            [
                                "Text": plain(shot.rest), "Camera": shot.camera, "CameraPrev": 0, "CameraNext": 0,
                                "CameraNextNext": 0, "Command": fade > 0 ? 1 : 0, "Dur": fade > 0 ? fade : 1000,
                                "Pattern": 0, "MixType": 0, "ShotNo": plain(marker.number),
                                "Comment": plain(marker.note), "DirectorNote": "", "OperatorNote": "",
                                "OperatorNote2": "", "OperatorNote3": "", "OperatorNoteColor": "#86bde6",
                                "idPreset": "", "cuenumbering": 0,
                            ])
                    }
                    let long = marker.length.map { time(marker.time + $0) - start }
                    return cue(
                        seed, start, long ?? 500, long == nil ? 0 : 1,
                        [
                            "Text": plain(marker.label), "color": marker.colour ?? lane.colour ?? "#FFFFFF",
                            "idxSymbol": 0, "cuenumbering": 0, "cuenumberoffset": 1, "numberCue": 0,
                        ])
                }
            }
        }
        if !lyrics.isEmpty {
            try add("lyrics", "Lyrics", number: 1, auto: false, ["idxOscEndOfCue": 0]) { _ in
                lyrics.sorted { $0.time < $1.time }.enumerated().map { at, line in
                    cue(
                        "\(whole) lyric \(at)", time(line.time), max(0, time(line.end) - time(line.time)), 1,
                        ["Text": plain(line.text), "color": "#FFFFFF", "pxWidth": 100])
                }
            }
        }

        // none is a long way before midnight
        var offset = -10_101_010_101_010
        if let start {
            let code = Timecode(at: start + Ticks(file.rate.ticksPerFrame / 2), rate: file.rate).fields
            let seconds = (code.hours * 60 + code.minutes) * 60 + code.seconds
            offset = seconds * 1000 + Int((Double(code.frames) / Double(file.rate.nominal) * 1000).rounded())
        }
        return [
            try file.entry(
                item, "item",
                [
                    "Type": 0, "Number": "", "Name": plain(name), "Description": "", "Status": "#666666",
                    "Start": 0, "Stop": stop, "TCSource": 0, "TCOffset": offset, "Markers": [String](),
                    "LoadMode": 0, "Notes": "", "idxTimingShow": 0, "idxAutoLoadTC": 0,
                    "arrChildOrder": tracks.map(\.id), "lastedituser": "Markery",
                ], ["lengthNotes": 0, "idxSyncmode": 0, "lastSelectedTrack": "", "itemSubscribeTo": 1])
        ] + tracks.map(\.entry)
    }
}

extension CuePilot {
    /// A file as it's made.
    fileprivate final class Writing {
        typealias Object = [String: Any]
        let rate: TimecodeRate
        let stamp: Int
        private var used: Set<String> = []
        private(set) var project = ""

        init(_ rate: TimecodeRate, at now: Date) {
            self.rate = rate
            stamp = Int(now.timeIntervalSince1970 * 1000)
            project = "/\(id("project"))/"
        }

        static func text(_ object: Any) throws -> String {
            String(
                decoding: try JSONSerialization.data(
                    withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
        }

        /// Whole milliseconds, of the nearest frame.
        func time(_ time: Ticks) -> Int {
            let frame = (Double(time.value) / Double(rate.ticksPerFrame)).rounded()
            return Int((frame * Double(rate.ticksPerFrame) / Double(Ticks.perSecond) * 1000).rounded())
        }

        /// Five letters and numbers, the same each time it's exported.
        func id(_ seed: String) -> String {
            let letters = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")
            for turn in 0... {
                var hash: UInt64 = 0xcbf2_9ce4_8422_2325
                for byte in "\(seed) \(turn)".utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
                let id = String(
                    (0..<5).map { _ in
                        defer { hash /= 36 }
                        return letters[Int(hash % 36)]
                    })
                if used.insert(id).inserted { return id }
            }
            return ""
        }

        func entry(_ id: String, _ category: String, _ content: Object, _ local: Object = [:]) throws -> Object {
            [
                "deleted": 0, "idProject": project, "id": id, "category": category, "syncstatus": 0, "synctime": 0,
                "edittime": stamp, "content": try Self.text(content), "localcontent": try Self.text(local),
            ]
        }
    }

    /// A `.cue` file with all of these in it, for CuePilot to import. The audio
    /// isn't in it. It has one frame rate, so it's the one most of them have.
    public static func write(_ rundowns: [Rundown], called name: String, at now: Date = .now) throws -> Data {
        typealias Object = [String: Any]
        let rates = rundowns.flatMap(\.tracks).map { $0.rate ?? .fps25 }
        let rate = rates.max { one, other in rates.count { $0 == one } < rates.count { $0 == other } } ?? .fps25
        let file = Writing(rate, at: now)
        var (ids, inside): ([String], [Object]) = ([], [])
        // what was exported: a track, a rundown or the lot
        var whole = file.project
        for (place, rundown) in rundowns.enumerated() {
            let id = file.project + file.id("rundown \(rundown.id.isEmpty ? "\(place)" : rundown.id)") + "/"
            let items = try rundown.tracks.map { try $0.entries(in: id, of: file) }
            let order = items.compactMap { $0[0]["id"] as? String }
            ids.append(id)
            inside.append(
                try file.entry(
                    id, "rundown",
                    [
                        "Name": escaped(rundown.name.isEmpty ? "Markery" : rundown.name), "Description": "",
                        "arrChildOrder": order, "lastedituser": "Markery",
                    ], ["idxAutoLoadTC": 0]))
            inside += items.flatMap(\.self)
            if rundowns.count == 1 { whole = order.count == 1 ? order[0] : id }
        }
        let speed =
            switch file.rate {
            case .fps24: 0
            case .fps25: 1
            case .fps2997Drop: 2
            default: 3
            }
        let about: Object = [
            "Name": escaped(name), "Description": "", "idxFPS": speed, "isLocked": 0, "userAccessQR": 0,
            "arrChildOrder": ids, "CameraCount": 10, "arrPresenter": [String](),
            "arrCamera": cameras.enumerated().map { number, colour -> Object in
                [
                    "id": "cam\(number)", "Channel": number, "Router": number == 0 ? -1 : number, "Color": colour,
                    "Label": "", "Default": "", "Mode": 0, "Control": 0, "DefaultPreset": 0, "arrPreset": [String](),
                    "IP": "0.0.0.0", "IPController": "0.0.0.0", "PresetOffset": 0,
                    "RouterIn": number == 0 ? -1 : number, "Group": number == 0 ? 0 : number < 11 ? 1 : 2,
                ]
            },
            "arrArrangementPart": parts.map { ["name": escaped($0.0), "color": $0.1] },
            "arrPreset": [String](), "arrOscschema_custom": [String](), "arrApiSchemaCustom": [String](),
            "arrApiendpoint": [String](), "arrOscoutput": [String](), "idxCAShotDescription": 1, "idxCAComments": 1,
            "idxCAOperatorNotes": 1, "lastedituser": "Markery",
        ]
        var first = try file.entry(file.project, "project", about)
        first["contentname"] = escaped(name)
        first["synctime"] = nil
        first["levelProject"] = 0
        (first["pcode"], first["userLevel"]) = ("", 3)
        first["userAccess"] = try Writing.text(
            [
                "adminusers": 1, "project": 1, "rundown": 1, "item": 1,
                "track": Dictionary(
                    uniqueKeysWithValues: [
                        "control", "bars", "vision", "visionfx", "osc", "evs", "gpi", "midi", "lyrics", "cues",
                        "notify", "feedback", "playback", "api", "scoresync", "speech", "media",
                    ].map { ($0, 1) }),
            ] as Object)
        first["admincontent"] = ["levelProject": 0, "textNotes": ""] as Object
        (first["timeCreated"], first["timeLastEdit"]) = (file.stamp, file.stamp)
        (first["timeExpires"], first["isExpired"]) = (32_503_680_000_000, false)
        let entries = [first] + inside
        let written = now.formatted(
            .verbatim(
                "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
                timeZone: .current, calendar: .init(identifier: .gregorian)))
        return try JSONSerialization.data(
            withJSONObject: [
                "Timestamp": written, "User": "Markery", "Email": "", "EditorVersion": "8.5.2.33", "EntryId": whole,
                "EntryCount": entries.count, "Entries": entries,
            ] as Object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}
