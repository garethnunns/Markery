import AppKit
import MarkeryEngine
import MarkeryModel
import MarkeryRemote

/// What a program asked for, and the project it's about.
@MainActor struct RemoteCall {
    let host: RemoteHost
    var arguments: [String: Value]
    /// What whoever's asking may do.
    var allowed = RemoteLevel.off
    var isFromHere = true

    func get<T: FieldValue>(_ name: String, as type: T.Type = T.self) throws -> T? {
        guard let value = arguments[name], value != .null else { return nil }
        if let found = T(field: value) { return found }
        // what's in an address is always text
        if case .string(let text) = value {
            if T.self == Double.self, let number = Double(text) { return number as? T }
            if T.self == Bool.self, let bool = Bool(text) { return bool as? T }
        }
        throw WebProblem(400, "\(name) isn't what it should be.")
    }

    func need<T: FieldValue>(_ name: String, as type: T.Type = T.self) throws -> T {
        guard let value: T = try get(name) else { throw WebProblem(400, "It needs \(name).") }
        return value
    }

    func objects(_ name: String) throws -> [[String: Value]] {
        guard case .array(let list) = arguments[name] else { throw WebProblem(400, "It needs \(name), a list.") }
        return try list.map {
            guard case .object(let object) = $0 else { throw WebProblem(400, "Each of \(name) is an object.") }
            return object
        }
    }

    func strings(_ name: String) throws -> [String] {
        guard case .array(let list) = arguments[name] else { throw WebProblem(400, "It needs \(name), a list.") }
        return try list.map {
            guard case .string(let text) = $0 else { throw WebProblem(400, "Each of \(name) is text.") }
            return text
        }
    }

    /// The one that's named, or the one in front.
    var document: Document {
        get throws {
            guard let wanted: String = try get("project") else {
                guard let front = host.front() else { throw WebProblem(409, "No project is open.") }
                return front
            }
            let all = host.documents()
            guard let found = all.first(where: { $0.remoteID == wanted }) ?? all.first(where: { $0.name == wanted })
            else { throw WebProblem(404, "There's no project open called \(wanted).") }
            return found
        }
    }

    /// The one that's named, by its id or its name, or the one on screen.
    func track(in document: Document) throws -> Item {
        guard let wanted: String = try get("track") else {
            guard let track = document.track else { throw WebProblem(409, "No track is chosen.") }
            return track
        }
        if let track = document.track(of: wanted), track.kind == .track { return track }
        let named = document.project.all(.track).filter { $0[.name] == wanted }
        guard let track = named.first else { throw WebProblem(404, "There's no track called \(wanted).") }
        guard named.count == 1 else {
            throw WebProblem(409, "There are \(named.count) tracks called \(wanted): use an id.")
        }
        return track
    }

    func stem(in document: Document) throws -> (stem: Document.Stem, track: Item) {
        let id: String = try need("id")
        guard let item = document.project[id], item.kind == .stem, !item.isRemoved,
            let track = item[.track].flatMap({ document.project[$0] }),
            let stem = document.stems(of: track).first(where: { $0.id == id })
        else { throw WebProblem(404, "There's no stem \(id).") }
        return (stem, track)
    }
}

/// What the commands need of the app.
@MainActor struct RemoteHost {
    var documents: () -> [Document]
    var front: () -> Document?
    var window: (Document) -> NSWindow?
    var open: (URL) -> Document?
    var menu: () -> NSMenu?
}

/// One thing that can be asked for, over HTTP or by an AI assistant.
struct RemoteCommand: Sendable {
    enum Shape: Sendable {
        case text, number, bool
        case choice([String])
        case texts
        case objects([Parameter])

        var schema: Value {
            switch self {
            case .text: ["type": "string"]
            case .number: ["type": "number"]
            case .bool: ["type": "boolean"]
            case .choice(let all): ["type": "string", "enum": .array(all.map(Value.string))]
            case .texts: ["type": "array", "items": ["type": "string"]]
            case .objects(let parameters): ["type": "array", "items": Parameter.schema(parameters)]
            }
        }
    }

    struct Parameter: Sendable {
        let name: String
        let shape: Shape
        let about: String
        var isNeeded = false

        init(_ name: String, _ shape: Shape, _ about: String, isNeeded: Bool = false) {
            (self.name, self.shape, self.about, self.isNeeded) = (name, shape, about, isNeeded)
        }

        static func schema(_ all: [Parameter]) -> Value {
            var properties: [String: Value] = [:]
            for one in all {
                guard case .object(var schema) = one.shape.schema else { continue }
                schema["description"] = .string(one.about)
                properties[one.name] = .object(schema)
            }
            return [
                "type": "object", "properties": .object(properties), "additionalProperties": false,
                "required": .array(all.filter(\.isNeeded).map { .string($0.name) }),
            ]
        }
    }

    enum Answer: Sendable {
        case value(Value)
        case picture(Data)
    }

    let name: String
    let method: String
    /// Under /api/v1. A part in braces is a parameter.
    let path: String
    let level: RemoteLevel
    let about: String
    let parameters: [Parameter]
    /// It takes files that are on this Mac, so nobody else can ask for it.
    var isOnlyFromHere: Bool { ["open_project", "import_files"].contains(name) }
    let run: @MainActor @Sendable (RemoteCall) async throws -> Answer

    init(
        _ name: String, _ method: String, _ path: String, _ level: RemoteLevel, _ about: String,
        _ parameters: [Parameter] = [], hasProject: Bool = true,
        _ run: @escaping @MainActor @Sendable (RemoteCall) async throws -> Answer
    ) {
        (self.name, self.method, self.path, self.level, self.about, self.run) = (name, method, path, level, about, run)
        self.parameters =
            parameters
            + (hasProject
                ? [Parameter("project", .text, "An open project's id or name. The one in front if left out.")] : [])
    }

    /// What the parts in braces are, if this is the path for it.
    func match(_ path: String) -> [String: Value]? {
        let (mine, theirs) = (self.path.split(separator: "/"), path.split(separator: "/"))
        guard mine.count == theirs.count else { return nil }
        var found: [String: Value] = [:]
        for (part, given) in zip(mine, theirs) {
            if part.hasPrefix("{") {
                found[String(part.dropFirst().dropLast())] = .string(String(given))
            } else if part != given {
                return nil
            }
        }
        return found
    }

    @MainActor func answer(_ call: RemoteCall, allowed: RemoteLevel) async throws -> Answer {
        guard level <= allowed else {
            throw WebProblem(403, "Markery's settings don't let other programs do that.")
        }
        guard call.isFromHere || !isOnlyFromHere else {
            throw WebProblem(403, "Only a program on Markery's own Mac can do that, as the files are there.")
        }
        var call = call
        call.allowed = allowed
        try Self.check(call.arguments, parameters)
        if level == .change, name != "set_show_mode", let document = try? call.document {
            guard !document.isLocked else { throw WebProblem(409, "It's in show mode, so nothing can be changed.") }
            guard document.canEdit else {
                throw WebProblem(
                    409,
                    document.looking == nil
                        ? Document.say(ProjectError.readOnly) : "Markery is showing this project as it was.")
            }
            guard !document.isImporting else { throw WebProblem(409, "It's busy importing. Try again shortly.") }
        }
        return try await run(call)
    }

    private static func check(_ given: [String: Value], _ parameters: [Parameter]) throws {
        for (name, value) in given {
            guard let parameter = parameters.first(where: { $0.name == name }) else {
                throw WebProblem(
                    400, "It doesn't take \(name), only \(parameters.map(\.name).formatted(.list(type: .and))).")
            }
            if case .choice(let all) = parameter.shape, case .string(let text) = value, !all.contains(text) {
                throw WebProblem(400, "\(name) is \(all.formatted(.list(type: .or))).")
            }
            if case .objects(let inside) = parameter.shape, case .array(let list) = value {
                for case .object(let object) in list { try check(object, inside) }
            }
        }
        if let missing = parameters.first(where: { $0.isNeeded && given[$0.name] == nil }) {
            throw WebProblem(400, "It needs \(missing.name).")
        }
    }
}

// MARK: What there is

extension RemoteCommand {
    private static let track = Parameter("track", .text, "A track's id or name. The one on screen if left out.")
    private static let id = Parameter("id", .text, "Its id.", isNeeded: true)
    private static let ids = Parameter("ids", .texts, "The ids of those to remove.", isNeeded: true)
    private static let place = [
        Parameter("time", .number, "Seconds from the start of the track."),
        Parameter("timecode", .text, "The timecode it's at, such as 01:00:10:12, instead of time."),
    ]
    private static let sends = Parameter(
        "sends", .text,
        "The MIDI or OSC it sends in place of its lane's or the sections', such as note 1 60 127 or osc /cue/{number}/go."
    )
    private static let markerFields =
        place + [
            Parameter("lane", .text, "A lane's id or name. One is made if there's none of that name."),
            Parameter("name", .text, "Its name."), Parameter("number", .text, "Its cue number."),
            Parameter("note", .text, "A note about it."), Parameter("length", .number, "How long it is, in seconds."),
            Parameter("colour", .text, "Its colour, as #RRGGBB. Its lane's if left out."),
            Parameter("fadeIn", .number, "How long it takes to fade in, in seconds. Its lane's if left out."),
            Parameter("fadeInBeats", .number, "The same in beats, to go with the tempo."),
            Parameter("fadeOut", .number, "How long it takes to fade out, in seconds. Its lane's if left out."),
            Parameter("fadeOutBeats", .number, "The same in beats."),
            Parameter(
                "linear", .bool, "Whether it fades at one speed, rather than eased. As its lane does if left out."),
            sends,
        ]
    private static let pointFields =
        place + [
            Parameter("value", .number, "How far up it is, from 0 to 100.", isNeeded: true),
            Parameter("inTime", .number, "How many seconds before it its handle in is."),
            Parameter("inValue", .number, "How far above it that is, or below if it's less than 0."),
            Parameter("outTime", .number, "How many seconds after it its handle out is."),
            Parameter("outValue", .number, "How far above it that is, or below if it's less than 0."),
        ]
    private static let patternFields =
        place + [
            Parameter("lane", .text, "A lane's id or name. It's made a cue stack if it isn't one."),
            Parameter("length", .number, "How long one time round is, in seconds. The markers in it are what repeats."),
            Parameter("end", .number, "Where it stops, in seconds from the start of the track."),
            Parameter("plays", .text, "The id of a pattern to play again from here, instead of a length."),
        ]
    private static let sectionFields =
        place + [
            Parameter("name", .text, "Its name, such as Verse."),
            Parameter("number", .text, "Its cue number. The next one if left out."),
            Parameter("colour", .text, "Its colour, as #RRGGBB."),
            Parameter("fadeIn", .number, "How long it takes to fade in, in seconds."),
            Parameter("fadeInBeats", .number, "The same in beats, to go with the tempo."), sends,
        ]
    private static let noteFields =
        place + [
            Parameter("text", .text, "What it says."), Parameter("done", .bool, "Whether it's been ticked."),
        ]
    private static func added(_ fields: [Parameter], needs: String...) -> [Parameter] {
        fields.map { Parameter($0.name, $0.shape, $0.about, isNeeded: needs.contains($0.name)) }
    }

    static let all: [RemoteCommand] = [
        // Looking
        RemoteCommand(
            "get_app", "GET", "/", .read, "What Markery this is, and what other programs may do.", hasProject: false
        ) { call in
            .value([
                "name": "Markery", "version": .string(RemoteControl.version),
                "allowed": .string(call.allowed.rawValue),
                "projects": .array(call.host.documents().map(\.remoteSummary)),
            ])
        },
        RemoteCommand(
            "get_project", "GET", "/project", .read, "A project's lists, tracks and marker lanes.",
            [Parameter("project", .text, "An open project's id or name. The one in front if left out.")],
            hasProject: false
        ) { .value(try $0.document.remoteValue) },
        RemoteCommand(
            "get_track", "GET", "/track", .read,
            "A track's stems, sections, tempo, key, notes and lyrics. Its markers are asked for separately.", [track]
        ) { call in
            let document = try call.document
            return .value(document.remoteValue(of: try call.track(in: document)))
        },
        RemoteCommand(
            "get_markers", "GET", "/markers", .read, "A track's markers, in order of time.",
            [
                track, Parameter("lane", .text, "Only those in this lane, by its id or name."),
                Parameter("from", .number, "Only those from here on, in seconds."),
                Parameter("to", .number, "Only those before here, in seconds."),
            ]
        ) { call in
            let document = try call.document
            let track = try call.track(in: document)
            let lane = try call.get("lane", as: String.self).map { wanted in
                guard let lane = document.lane(called: wanted) else {
                    throw WebProblem(404, "There's no lane called \(wanted).")
                }
                return lane.id
            }
            let from: Double = try call.get("from") ?? 0
            let to: Double = try call.get("to") ?? .infinity
            let found = document.project.all(.marker, of: .track, track.id).filter { marker in
                guard let time = marker[.time]?.seconds else { return false }
                return time >= from && time < to && (lane == nil || marker[.lane] == lane)
            }
            return .value(["markers": .array(found.sorted(by: .time).map { document.remoteValue(of: $0, in: track) })])
        },
        RemoteCommand("get_picture", "GET", "/picture", .read, "A picture of the project's window, as a PNG.") { call in
            guard let window = call.host.window(try call.document),
                let view = (window.attachedSheet ?? window).contentView.map({ $0.superview ?? $0 }),
                let map = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else { throw WebProblem(409, "It has no window to take a picture of.") }
            view.cacheDisplay(in: view.bounds, to: map)
            guard let data = map.representation(using: .png, properties: [:]) else {
                throw WebProblem(500, "The picture couldn't be made.")
            }
            return .picture(data)
        },

        // Playing
        RemoteCommand("get_playback", "GET", "/playback", .read, "Whether it's playing, where it is, and the loop.") {
            .value(try $0.document.remotePlayback)
        },
        RemoteCommand(
            "set_playback", "POST", "/playback", .control,
            "Plays, pauses, goes somewhere, or loops part of the track. They can be done together.",
            [
                Parameter("track", .text, "A track to change to first, by its id or name."),
                Parameter("playing", .bool, "True to play, false to pause."),
                Parameter("time", .number, "Goes here, in seconds."),
                Parameter("timecode", .text, "Goes to this timecode, instead of time."),
                Parameter("loopStart", .number, "Loops from here, in seconds, to loopEnd."),
                Parameter("loopEnd", .number, "The end of the loop, in seconds."),
                Parameter("loop", .bool, "False turns the loop off."),
            ]
        ) { call in
            let document = try call.document
            if call.arguments["track"] != nil { document.choose(track: try call.track(in: document)) }
            guard let track = document.track else { throw WebProblem(409, "No track is chosen.") }
            for _ in 0..<500 where document.transport.isLoading { try await Task.sleep(for: .milliseconds(20)) }
            if try call.get("loop") == false { document.transport.loop = nil }
            if let start: Double = try call.get("loopStart") {
                let end: Double = try call.need("loopEnd")
                guard start >= 0, end - start >= 0.05 else { throw WebProblem(400, "That loop is too short.") }
                document.loop(start..<end)
            }
            if let time = try document.time(in: call.arguments, of: track) { document.transport.seek(to: time.seconds) }
            if let isPlaying: Bool = try call.get("playing") {
                if isPlaying { document.transport.play(countsIn: true) } else { document.transport.pause() }
            }
            return .value(document.remotePlayback)
        },
        RemoteCommand(
            "get_outputs", "GET", "/outputs", .read,
            "Main's level, where other stems go, and how each pair of outputs is set up."
        ) { .value(try $0.document.transport.remoteOutputs) },
        RemoteCommand(
            "set_volume", "POST", "/volume", .control, "Sets Main's level, or mutes it, whatever it's playing on.",
            [
                Parameter("gain", .number, "1 is as mixed, 0.5 is half, and 0 to 2 is all there is."),
                Parameter("db", .number, "The same in dB, up to 6, instead of gain."),
                Parameter("muted", .bool, "Whether it's silent."),
            ]
        ) { call in
            let routes = Routes.shared
            let transport = try call.document.transport
            let most = Fader.gain(at: 1)
            var level: Double?
            if let gain: Double = try call.get("gain") {
                guard (0...2).contains(gain) else { throw WebProblem(400, "gain is from 0 to 2.") }
                level = min(gain, most)
            }
            if let db: Double = try call.get("db") {
                guard level == nil else { throw WebProblem(400, "Say gain or db, not both.") }
                guard db <= 6 else { throw WebProblem(400, "db is 6 at most.") }
                level = min(pow(10, db / 20), most)
            }
            let isMuted: Bool? = try call.get("muted")
            if let level { routes.level = level }
            if let isMuted { routes.isMuted = isMuted }
            return .value(transport.remoteOutputs)
        },
        RemoteCommand(
            "get_commands", "GET", "/commands", .read,
            "What's in the Markers, View and Playback menus, for run_command."
        ) { call in
            .value([
                "commands": .array(
                    call.host.commands(for: try call.document).map {
                        ["name": .string($0.name), "enabled": .bool($0.isEnabled), "on": .bool($0.item.state == .on)]
                    })
            ])
        },
        RemoteCommand(
            "run_command", "POST", "/commands", .change, "Does what a menu item does, in the project's window.",
            [Parameter("name", .text, "Its name from get_commands, such as View > Zoom In.", isNeeded: true)]
        ) { call in
            let name: String = try call.need("name")
            let document = try call.document
            guard let command = call.host.commands(for: document).first(where: { $0.name == name }) else {
                throw WebProblem(404, "There's no command called \(name).")
            }
            guard command.isEnabled else { throw WebProblem(409, "\(name) can't be done now.") }
            command.run()
            try document.throwError()
            return .value(["done": .string(name)])
        },

        // Changing
        RemoteCommand(
            "set_show_mode", "POST", "/show-mode", .change,
            "Turns show mode on or off. While it's on nothing in the project can be changed, and it still plays.",
            [Parameter("on", .bool, "Whether it's on.", isNeeded: true)]
        ) { call in
            let document = try call.document
            let isOn: Bool = try call.need("on")
            guard document.canLock else { throw WebProblem(409, "It's busy, or can't be changed anyway.") }
            document.lock(isOn)
            return .value(["showMode": .bool(document.isLocked)])
        },
        RemoteCommand(
            "set_route", "POST", "/routes", .change,
            "Sends a type of stem, such as Timecode, to its own outputs instead of Main's. It's for this Mac, and all projects.",
            [
                Parameter(
                    "stem", .text, "The type of stem, by its id or name. Main is where Main itself plays.",
                    isNeeded: true),
                Parameter("device", .text, "The name of a device. Without it, it's the one Main plays on."),
                Parameter("output", .number, "The first of its pair, counted from 1: 1, 3, 5."),
                Parameter("gain", .number, "Its level: 1 is as mixed, 0.5 is half."),
                Parameter("muted", .bool, "Whether it's silent."),
                Parameter("remove", .bool, "True to send it to Main again."),
            ]
        ) { call in
            let document = try call.document
            try document.setRoute(from: call)
            return .value(document.transport.remoteOutputs)
        },
        RemoteCommand(
            "set_output", "POST", "/outputs", .change,
            "Sets up a pair of outputs, on this Mac. What's left out stays as it is.",
            [
                Parameter("output", .number, "The first of the pair, counted from 1: 1, 3, 5.", isNeeded: true),
                Parameter("device", .text, "The name of its device. Without it, it's the one Main plays on."),
                Parameter("name", .text, "What it's called, such as PA."),
                Parameter("gain", .number, "Its level: 1 is as mixed, 0.5 is half."),
                Parameter("muted", .bool, "Whether it's silent."),
                Parameter("delay", .number, "In milliseconds, up to 1000."),
                Parameter("alsoPlays", .number, "The first of another pair, to play what's on that too. 0 for none."),
                Parameter(
                    "eq",
                    .objects([
                        Parameter("frequency", .number, "In Hz, from 20 to 20000.", isNeeded: true),
                        Parameter("gain", .number, "In dB, from -18 to 18.", isNeeded: true),
                        Parameter("q", .number, "How narrow it is, from 0.3 to 10. The shelves are best left at 0.7."),
                        Parameter("bell", .bool, "Makes the first or last a bell rather than a shelf."),
                    ]), "All four bands: a low shelf, two bells and a high shelf."),
            ]
        ) { call in
            let transport = try call.document.transport
            try transport.setOutput(from: call)
            return .value(transport.remoteOutputs)
        },
        RemoteCommand(
            "open_project", "POST", "/projects", .change, "Opens a project.",
            [Parameter("path", .text, "The full path of its .markery file.", isNeeded: true)], hasProject: false
        ) { call in
            let path: String = try call.need("path")
            guard path.hasPrefix("/"), path.hasSuffix(".markery"), FileManager.default.fileExists(atPath: path) else {
                throw WebProblem(404, "There's no project there.")
            }
            guard let document = call.host.open(URL(filePath: path)) else {
                throw WebProblem(409, "It couldn't be opened.")
            }
            return .value(document.remoteSummary)
        },
        RemoteCommand(
            "add_markers", "POST", "/markers", .change, "Adds markers to a track, as one step to undo.",
            [track, Parameter("markers", .objects(markerFields), "The markers to add.", isNeeded: true)]
        ) { try $0.add(.marker, "markers") },
        RemoteCommand(
            "change_markers", "PATCH", "/markers", .change, "Changes markers. What's left out stays as it is.",
            [Parameter("markers", .objects([id] + markerFields), "What to change, each with its id.", isNeeded: true)]
        ) { try $0.change(.marker, "markers") },
        RemoteCommand("remove_markers", "DELETE", "/markers", .change, "Removes markers.", [ids]) {
            try $0.remove(.marker)
        },
        RemoteCommand(
            "get_curves", "GET", "/curves", .read,
            "A track's curves: how far up something is all through it, as points it goes through.",
            [track, Parameter("lane", .text, "Only the one in this lane, by its id or name.")]
        ) { call in
            let document = try call.document
            let track = try call.track(in: document)
            let only = try call.get("lane", as: String.self).map { try document.curveLane(called: $0) }
            let found = document.lanes.filter { $0.isCurve && (only == nil || $0.id == only?.id) }
            return .value(["curves": .array(found.map { document.remoteCurve($0, in: track) })])
        },
        RemoteCommand(
            "set_curve", "PUT", "/curves", .change,
            "Sets the whole of a curve in a track, as one step to undo. With no points it's cleared.",
            [
                track,
                Parameter("lane", .text, "A curve lane's id or name. One is made if there's none.", isNeeded: true),
                Parameter("points", .objects(pointFields), "The points it goes through.", isNeeded: true),
                Parameter(
                    "smooth", .bool, "Whether it curves through points with no handles. It goes straight if left out."),
            ]
        ) { try $0.setCurve() },
        RemoteCommand(
            "follow_stem", "POST", "/stems/{id}/curve", .change,
            "Makes a curve that follows how loud a stem is and how high its notes are.",
            [
                id, Parameter("pitch", .number, "From 0, to follow only how loud it is, to 100, only how high."),
                Parameter("detail", .number, "From 0 for smooth to 100 for close. 50 if left out."),
                Parameter("lane", .text, "A curve lane's id or name, to replace what's in it. A new one if left out."),
            ]
        ) { try await $0.followStem() },
        RemoteCommand(
            "get_patterns", "GET", "/patterns", .read,
            "A track's patterns: the stretches of its cue stacks that repeat, in order of time.", [track]
        ) { call in
            let document = try call.document
            let track = try call.track(in: document)
            let found = document.project.all(.pattern, of: .track, track.id).sorted(by: .time)
            return .value(["patterns": .array(found.map { document.remoteValue(of: $0, in: track) })])
        },
        RemoteCommand(
            "add_patterns", "POST", "/patterns", .change,
            "Repeats the markers in a stretch of a lane, as far as end. Changing them changes the repeats.",
            [
                track,
                Parameter(
                    "patterns", .objects(added(patternFields, needs: "lane", "end")), "The patterns to add.",
                    isNeeded: true),
            ]
        ) { try $0.add(.pattern, "patterns") },
        RemoteCommand(
            "change_patterns", "PATCH", "/patterns", .change, "Changes patterns. What's left out stays as it is.",
            [Parameter("patterns", .objects([id] + patternFields), "What to change, each with its id.", isNeeded: true)]
        ) { try $0.change(.pattern, "patterns") },
        RemoteCommand(
            "remove_patterns", "DELETE", "/patterns", .change,
            "Removes patterns, and any that play them again. Their markers stay.", [ids]
        ) { try $0.remove(.pattern) },
        RemoteCommand(
            "add_sections", "POST", "/sections", .change, "Adds sections to a track. Each lasts until the next.",
            [track, Parameter("sections", .objects(sectionFields), "The sections to add.", isNeeded: true)]
        ) { try $0.add(.section, "sections") },
        RemoteCommand(
            "change_sections", "PATCH", "/sections", .change, "Changes sections. What's left out stays as it is.",
            [Parameter("sections", .objects([id] + sectionFields), "What to change, each with its id.", isNeeded: true)]
        ) { try $0.change(.section, "sections") },
        RemoteCommand("remove_sections", "DELETE", "/sections", .change, "Removes sections.", [ids]) {
            try $0.remove(.section)
        },
        RemoteCommand(
            "add_notes", "POST", "/notes", .change,
            "Adds notes to a track. One with no time or timecode is about all of it.",
            [
                track,
                Parameter("notes", .objects(added(noteFields, needs: "text")), "The notes to add.", isNeeded: true),
            ]
        ) { try $0.add(.note, "notes") },
        RemoteCommand(
            "change_notes", "PATCH", "/notes", .change, "Changes notes. What's left out stays as it is.",
            [Parameter("notes", .objects([id] + noteFields), "What to change, each with its id.", isNeeded: true)]
        ) { try $0.change(.note, "notes") },
        RemoteCommand("remove_notes", "DELETE", "/notes", .change, "Removes notes.", [ids]) { try $0.remove(.note) },
        RemoteCommand(
            "set_tempo", "PUT", "/tempo", .change,
            "Replaces a track's beat grid. The first point is the start of bar 1.",
            [
                track,
                Parameter(
                    "points",
                    .objects([
                        Parameter("time", .number, "Seconds from the start of the track.", isNeeded: true),
                        Parameter("bpm", .number, "Quarter notes a minute, from 10 to 999.", isNeeded: true),
                        Parameter("beats", .number, "Beats in a bar, if the time signature changes here."),
                        Parameter("unit", .number, "What a beat is: 4 for quarter notes, 8 for eighths."),
                        Parameter("ramp", .bool, "Moves steadily to the next point's tempo."),
                    ]), "Where the tempo or time signature changes, or none for no grid.", isNeeded: true),
            ]
        ) { try $0.setTempo() },
        RemoteCommand(
            "change_track", "PATCH", "/track", .change, "Changes a track's name, key or the timecode it starts at.",
            [
                track, Parameter("name", .text, "Its name."), Parameter("key", .text, "Its key, such as C or F#m."),
                Parameter("startTimecode", .text, "The timecode it starts at, such as 01:00:00:00."),
            ]
        ) { try $0.changeTrack() },
        RemoteCommand(
            "change_stem", "PATCH", "/stems/{id}", .change, "Changes a stem's name, level, trim, mute or solo.",
            [
                id, Parameter("name", .text, "Its name."),
                Parameter("gain", .number, "Its level: 1 is as recorded, 0.5 is half."),
                Parameter("trim", .number, "How much louder its file is made first, in dB."),
                Parameter("muted", .bool, "Whether it's muted."), Parameter("solo", .bool, "Whether it's soloed."),
            ]
        ) { call in
            let document = try call.document
            let (stem, track) = try call.stem(in: document)
            var change = Change(stem.id)
            if let name: String = try call.get("name") { change = change.setting(.name, name) }
            if let gain: Double = try call.get("gain") {
                guard (0...2).contains(gain) else { throw WebProblem(400, "gain is from 0 to 2.") }
                change = change.setting(.gain, gain == 1 ? nil : gain)
            }
            if let muted: Bool = try call.get("muted") { change = change.setting(.muted, muted ? true : nil) }
            if let solo: Bool = try call.get("solo") { change = change.setting(.solo, solo ? true : nil) }
            var changes = [change]
            if let trim: Double = try call.get("trim") {
                guard Document.trims.contains(trim) else { throw WebProblem(400, "trim is from -60 to 40 dB.") }
                guard let clip = document.stems(of: track).first(where: { $0.id == stem.id })?.clip else {
                    throw WebProblem(409, "\(stem.name) has no file in this version.")
                }
                changes.append(Change(clip.id).setting(.trim, trim == 0 ? nil : pow(10, trim / 20)))
            }
            try document.remoteEdit("Change \(stem.name)", changes.filter { !$0.fields.isEmpty })
            return .value(document.remoteValue(of: track))
        },
        RemoteCommand(
            "duplicate_stem", "POST", "/stems/{id}/duplicate", .change,
            "Adds another stem just like this one, after it. Its markers stay with the first.", [id]
        ) { call in
            let document = try call.document
            let (stem, track) = try call.stem(in: document)
            guard !stem.isTimecode, let made = document.project.duplicating(stem: stem.id) else {
                throw WebProblem(409, "\(stem.name) can't be duplicated.")
            }
            try document.remoteEdit("Duplicate \(stem.name)", made.changes)
            return .value(document.remoteValue(of: track))
        },
        RemoteCommand(
            "split_stem", "POST", "/stems/{id}/split", .change,
            "Starts splitting a stem into the ones inside it. They're added, muted, when it's done: ask for the track to see how it's getting on.",
            [id]
        ) { call in
            let document = try call.document
            let (stem, _) = try call.stem(in: document)
            guard document.splitter != nil else { throw WebProblem(409, "This copy of Markery can't split stems.") }
            guard stem.url != nil, !stem.isTimecode else { throw WebProblem(409, "\(stem.name) can't be split.") }
            if document.splitting?.stem.id != stem.id, !document.splitQueue.contains(stem.id) {
                document.splitQueue.append(stem.id)
                document.splitNext()
            }
            return .value(["splitting": .string(stem.name)])
        },
        RemoteCommand(
            "transcribe_lyrics", "POST", "/lyrics", .change,
            "Starts writing down what's sung, in place of any lyrics the track has. With text, those words are only timed. Ask for the track to see how it's getting on.",
            [
                Parameter("track", .text, "A track's id or name. The one on screen if left out."),
                Parameter("text", .text, "The lyrics, a line at a time, if they're known."),
                Parameter("language", .text, "What they're in, such as en-GB. The last one used if left out."),
                Parameter(
                    "stems", .texts,
                    "The stems to listen to, by their ids. The vocals if left out, or the whole track if it has none."),
            ]
        ) { call in
            let document = try call.document
            let track = try call.track(in: document)
            guard document.transcriber != nil else {
                throw WebProblem(409, "Whisper has to be downloaded first, in Markery's settings.")
            }
            guard !document.voices(in: track).isEmpty else {
                throw WebProblem(409, "The track has nothing to listen to.")
            }
            guard document.transcribing == nil else {
                throw WebProblem(409, "It's busy with the lyrics of another track.")
            }
            if let language: String = try call.get("language") {
                Document.lyricLanguage = Locale(identifier: language)
            }
            var stems: [Document.Stem]?
            if call.arguments["stems"] != nil {
                let all = document.audible(in: track)
                stems = try call.strings("stems").map { id in
                    guard let stem = all.first(where: { $0.id == id }) else {
                        throw WebProblem(404, "The track has no stem \(id) to listen to.")
                    }
                    return stem
                }
                if stems?.isEmpty == true { throw WebProblem(400, "stems has none in it.") }
            }
            document.transcribe(track, try call.get("text"), from: stems, isAutomatic: false)
            return .value(["transcribing": .string(track[.name] ?? "")])
        },
        RemoteCommand(
            "add_list", "POST", "/lists", .change, "Adds a list to a project, with tracks in it if they're given.",
            [
                Parameter("name", .text, "Its name.", isNeeded: true),
                Parameter("tracks", .texts, "The tracks to put in it, in order, by their ids or names."),
            ]
        ) { call in
            let document = try call.document
            let tracks = call.arguments["tracks"] == nil ? [] : try call.strings("tracks")
            let items = try tracks.map { wanted in
                try RemoteCall(host: call.host, arguments: ["track": .string(wanted)]).track(in: document)
            }
            document.addList(try call.need("name"), with: items)
            try document.throwError()
            return .value(document.remoteValue)
        },
        RemoteCommand(
            "import_files", "POST", "/import", .change,
            "Imports audio, or folders of it. Files named after instruments in one folder are one track's stems.",
            [
                Parameter("paths", .texts, "The full paths of files and folders.", isNeeded: true),
                Parameter("track", .text, "A track to add them to as stems, by its id or name."),
                Parameter("split", .bool, "Whether to split whole tracks into stems once they're in."),
                Parameter("lyrics", .bool, "Whether to write down their lyrics too."),
                Parameter("normalise", .bool, "Whether to trim each track so its loudest moment is at 0 dB."),
            ]
        ) { try await $0.importFiles() },
        RemoteCommand("undo", "POST", "/undo", .change, "Undoes the last change made on this Mac.") { call in
            let document = try call.document
            guard let label = document.undoLabel else { throw WebProblem(409, "There's nothing to undo.") }
            document.undo()
            try document.throwError()
            return .value(["undone": .string(label)])
        },
        RemoteCommand("redo", "POST", "/redo", .change, "Does what was undone again.") { call in
            let document = try call.document
            guard let label = document.redoLabel else { throw WebProblem(409, "There's nothing to redo.") }
            document.redo()
            try document.throwError()
            return .value(["redone": .string(label)])
        },
    ]
}

// MARK: Doing it

extension RemoteCall {
    fileprivate func add(_ kind: Kind, _ name: String) throws -> RemoteCommand.Answer {
        let document = try document
        let track = try track(in: document)
        let given = try objects(name)
        guard !given.isEmpty else { throw WebProblem(400, "There are no \(name) there.") }
        var lanes: [String: Change] = [:]
        var changes: [Change] = []
        let there = document.project.all(.section, of: .track, track.id).sorted(by: .time)
        for (place, fields) in given.enumerated() {
            var change = Change(new: kind).setting(.track, track.id)
            change = try document.fill(change, kind, fields, track, &lanes)
            if kind != .note, change.fields["time"] == nil { throw WebProblem(400, "Each needs a time or a timecode.") }
            if kind == .marker, change.fields["lane"] == nil {
                guard let lane = document.chosenLane, !document.isCurve(lane) else {
                    throw WebProblem(400, "Each needs a lane.")
                }
                change = change.setting(.lane, lane)
            }
            if kind == .section {
                let number = there.count + place
                if fields["name"] == nil { change = change.setting(.name, "Section \(number + 1)") }
                if fields["colour"] == nil {
                    change = change.setting(.colour, Colours.lanes[number % Colours.lanes.count].1)
                }
            }
            if kind == .pattern { change = try document.checked(change, &lanes) }
            changes.append(change)
        }
        let numbers = kind == .section ? TrackSheet.keepNumbers(of: there) : []
        let what = given.count == 1 ? kind.rawValue : "\(given.count) \(name)"
        try document.remoteEdit("Add \(what)", lanes.values.sorted { $0.id < $1.id } + numbers + changes)
        return .value([name: .array(changes.compactMap { document.remoteValue($0.id, in: track) })])
    }

    fileprivate func change(_ kind: Kind, _ name: String) throws -> RemoteCommand.Answer {
        let document = try document
        let given = try objects(name)
        guard !given.isEmpty else { throw WebProblem(400, "There are no \(name) there.") }
        var lanes: [String: Change] = [:]
        var changes: [(Change, Item)] = []
        for fields in given {
            guard case .string(let id)? = fields["id"] else { throw WebProblem(400, "Each needs its id.") }
            let item = try document.item(id, kind)
            guard let track = item[.track].flatMap({ document.project[$0] }) else {
                throw WebProblem(404, "Its track has gone.")
            }
            changes.append((try document.fill(Change(id), kind, fields, track, &lanes), track))
        }
        let what = given.count == 1 ? kind.rawValue : "\(given.count) \(name)"
        try document.remoteEdit("Change \(what)", lanes.values.sorted { $0.id < $1.id } + changes.map(\.0))
        return .value([name: .array(changes.compactMap { document.remoteValue($0.0.id, in: $0.1) })])
    }

    fileprivate func remove(_ kind: Kind) throws -> RemoteCommand.Answer {
        let document = try document
        let ids = try strings("ids")
        let items = try ids.map { try document.item($0, kind) }
        guard !items.isEmpty else { throw WebProblem(400, "There are no ids there.") }
        var numbers: [Change] = []
        if kind == .section {
            for track in Set(items.compactMap { $0[.track] }).sorted() {
                numbers += TrackSheet.keepNumbers(
                    of: document.project.all(.section, of: .track, track).sorted(by: .time))
            }
            numbers.removeAll { ids.contains($0.id) }
        }
        if kind == .pattern {
            numbers = document.project.all(.pattern).filter {
                $0[.pattern].map(ids.contains) == true && !ids.contains($0.id)
            }.map { .remove($0.id) }
        }
        let what = ids.count == 1 ? kind.rawValue : "\(ids.count) \(kind.rawValue)s"
        try document.remoteEdit("Delete \(what)", numbers + ids.map { .remove($0) })
        return .value(["removed": .array(ids.map(Value.string))])
    }

    fileprivate func setCurve() throws -> RemoteCommand.Answer {
        let document = try document
        let track = try track(in: document)
        var points: [CurvePoint] = []
        for fields in try objects("points") {
            let given = RemoteCall(host: host, arguments: fields)
            guard let time = try document.time(in: fields, of: track) else {
                throw WebProblem(400, "Each needs a time or a timecode.")
            }
            let value: Double = try given.need("value")
            guard (0...100).contains(value) else { throw WebProblem(400, "value is from 0 to 100.") }
            func handle(_ name: String, _ way: Double) throws -> CurveHandle? {
                guard let time: Double = try given.get(name + "Time"), time > 0, time < 86_400 else { return nil }
                let up: Double = try given.get(name + "Value") ?? 0
                guard abs(up) <= 100 else { throw WebProblem(400, "\(name)Value is from -100 to 100.") }
                return CurveHandle(time: Ticks(seconds: time * way), value: up / 100)
            }
            points.append(
                CurvePoint(
                    time: time, value: value / 100, handleIn: try handle("in", -1), handleOut: try handle("out", 1)))
        }
        points = Curve(points).points
        if try get("smooth") == true {
            points = points.indices.map { at in
                let point = points[at]
                guard point.handleIn == nil, point.handleOut == nil else { return point }
                return Curve.smooth(
                    point, from: at > 0 ? points[at - 1] : nil, to: at + 1 < points.count ? points[at + 1] : nil)
            }
        }
        let name: String = try need("lane")
        let there = document.lane(called: name)
        if there != nil { _ = try document.curveLane(called: name) }
        let (lane, changes) = document.changes(
            for: Curve(points), in: there, orNew: document.newLane(name: name), track)
        try document.remoteEdit("Change \(name)", changes)
        return .value(try document.remoteCurve(document.curveLane(called: lane), in: track))
    }

    fileprivate func followStem() async throws -> RemoteCommand.Answer {
        let document = try document
        let (stem, track) = try stem(in: document)
        let (pitch, detail): (Double, Double) = (try get("pitch") ?? 50, try get("detail") ?? 50)
        guard (0...100).contains(pitch), (0...100).contains(detail) else {
            throw WebProblem(400, "pitch and detail are from 0 to 100.")
        }
        let there = try get("lane", as: String.self).map { try document.curveLane(called: $0) }
        guard let part = stem.part, !stem.isTimecode, let contour = try? await Document.contour(of: part) else {
            throw WebProblem(409, "\(stem.name) couldn't be read.")
        }
        guard contour.level.contains(where: { $0 > 0 }) else {
            throw WebProblem(409, "There's nothing to hear in \(stem.name).")
        }
        let (lane, changes) = document.changes(
            for: contour.curve(mix: pitch / 100, detail: detail / 100), in: there,
            orNew: document.newLane(with: stem, name: document.curveName(for: stem)), track)
        try document.remoteEdit("Follow \(stem.name)", changes)
        return .value(try document.remoteCurve(document.curveLane(called: lane), in: track))
    }

    fileprivate func setTempo() throws -> RemoteCommand.Answer {
        let document = try document
        let track = try track(in: document)
        var changes = document.project.all(.tempo, of: .track, track.id).map { Change.remove($0.id) }
        for fields in try objects("points") {
            let point = RemoteCall(host: host, arguments: fields)
            let (time, bpm): (Double, Double) = (try point.need("time"), try point.need("bpm"))
            guard time >= 0, time < 86_400 else { throw WebProblem(400, "time is from 0.") }
            guard Tempo.range.contains(bpm) else { throw WebProblem(400, "bpm is from 10 to 999.") }
            var change = Change(new: .tempo).setting(.track, track.id).setting(.time, Ticks(seconds: time))
                .setting(.bpm, bpm)
            if let beats: Double = try point.get("beats") {
                let unit = try point.get("unit") ?? 4.0
                guard (1...64).contains(beats), beats == beats.rounded(), [1, 2, 4, 8, 16, 32].contains(unit) else {
                    throw WebProblem(400, "That isn't a time signature.")
                }
                change = change.setting(.beats, Int(beats)).setting(.unit, Int(unit))
            }
            if try point.get("ramp") == true { change = change.setting(.ramp, true) }
            changes.append(change)
        }
        try document.remoteEdit("Set tempo", changes)
        return .value(document.remoteValue(of: track))
    }

    fileprivate func changeTrack() throws -> RemoteCommand.Answer {
        let document = try document
        let track = try track(in: document)
        var change = Change(track.id)
        if let name: String = try get("name") {
            guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw WebProblem(400, "It needs a name.") }
            change = change.setting(.name, name)
        }
        if let code: String = try get("key") {
            guard let key = Key(code) else { throw WebProblem(400, "\(code) isn't a key. F#m is F sharp minor.") }
            change = change.setting(.key, key.code)
        }
        if let text: String = try get("startTimecode") {
            guard let start = Timecode(text, rate: document.frameRate) else {
                throw WebProblem(400, "\(text) isn't a timecode at this project's frame rate.")
            }
            change = change.setting(.startTimecode, start.description)
        }
        try document.remoteEdit("Change \(track[.name] ?? "track")", [change])
        return .value(document.remoteValue(of: document.project[track.id] ?? track))
    }

    fileprivate func importFiles() async throws -> RemoteCommand.Answer {
        let document = try document
        let paths = try strings("paths")
        for path in paths where !path.hasPrefix("/") || !FileManager.default.fileExists(atPath: path) {
            throw WebProblem(404, "There's nothing at \(path).")
        }
        guard document.plan == nil, !document.isScanning else {
            throw WebProblem(409, "An import is already being looked over in Markery.")
        }
        let into = arguments["track"] == nil ? nil : try track(in: document)
        let splits = try get("split") ?? false
        let transcribes = try get("lyrics") ?? false
        let edit = try await document.importNow(
            paths.map { URL(filePath: $0) }, to: into, splits: splits, transcribes: transcribes,
            normalises: try get("normalise") ?? false)
        let tracks =
            edit.set.filter { $0.fields["kind"] == .string(Kind.track.rawValue) }.map(\.id)
            + (into.map { [$0.id] } ?? [])
        return .value([
            "tracks": .array(tracks.compactMap { document.project[$0] }.map(document.remoteValue(of:)))
        ])
    }
}

extension Document {
    /// An open project's own id, or its name if it's lost it.
    var remoteID: String { project.all(.project).first?.id ?? name }

    func lane(called name: String) -> Lane? {
        lanes.first { $0.id == name } ?? lanes.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    fileprivate func item(_ id: String, _ kind: Kind) throws -> Item {
        guard let item = project[id], item.kind == kind, !item.isRemoved else {
            throw WebProblem(404, "There's no \(kind.rawValue) \(id).")
        }
        return item
    }

    func choose(track: Item) {
        guard self.track?.id != track.id else { return }
        let rows: [Row] = lists.flatMap { self.rows(in: $0) } + loose
        if let row = rows.first(where: { $0.track.id == track.id }) { selection = row.id }
    }

    /// Something that goes wrong is said to whoever asked, not on screen.
    fileprivate func throwError() throws {
        guard let error else { return }
        self.error = nil
        throw WebProblem(500, error)
    }

    fileprivate func remoteEdit(_ label: String, _ changes: [Change]) throws {
        edit(label, changes)
        try throwError()
    }

    fileprivate func startTimecode(of track: Item) -> Timecode {
        Timecode(saved: track[.startTimecode] ?? "", rate: frameRate)
    }

    fileprivate func time(in fields: [String: Value], of track: Item) throws -> Ticks? {
        if case .string(let text)? = fields["timecode"] {
            guard let timecode = Timecode(text, rate: frameRate) else {
                throw WebProblem(400, "\(text) isn't a timecode at this project's frame rate.")
            }
            let time = timecode.time - startTimecode(of: track).time
            guard time >= Ticks(0) else { throw WebProblem(400, "\(text) is before the track starts.") }
            return time
        }
        guard let value = fields["time"], value != .null else { return nil }
        guard let seconds = Double(field: value), (0..<86_400).contains(seconds) else {
            throw WebProblem(400, "time is seconds, from 0.")
        }
        return Ticks(seconds: seconds)
    }

    fileprivate func curveLane(called name: String) throws -> Lane {
        guard let lane = lane(called: name) else { throw WebProblem(404, "There's no lane called \(name).") }
        guard lane.isCurve else { throw WebProblem(409, "\(lane.name) holds markers, not a curve.") }
        return lane
    }

    fileprivate func remoteCurve(_ lane: Lane, in track: Item) -> Value {
        let points = project.curve(of: lane.id, in: track.id).points.map { point -> Value in
            .having([
                "time": .double(point.time.seconds), "value": .double(point.value * 100),
                "inTime": point.handleIn.map { .double(-$0.time.seconds) },
                "inValue": point.handleIn.map { .double($0.value * 100) },
                "outTime": point.handleOut.map { .double($0.time.seconds) },
                "outValue": point.handleOut.map { .double($0.value * 100) },
            ])
        }
        return ["lane": .string(lane.id), "name": .string(lane.name), "points": .array(points)]
    }

    /// A pattern that can be one, in a lane that's a cue stack by the end.
    fileprivate func checked(_ change: Change, _ made: inout [String: Change]) throws -> Change {
        let text = { (name: String) in change.fields[name].flatMap { String(field: $0) } }
        let time = { (name: String) in change.fields[name].flatMap { Ticks(field: $0) } ?? Ticks(0) }
        guard let lane = text("lane") else { throw WebProblem(400, "Each needs a lane.") }
        if text("pattern") == nil, time("length") < Pattern.shortest {
            throw WebProblem(400, "Each needs a length, or another to play.")
        }
        guard time("end") > time("time") else { throw WebProblem(400, "end is after the time it starts.") }
        if let new = made.first(where: { $0.value.id == lane }) {
            made[new.key] = new.value.setting(.holds, .hits)
        } else if lanes.first(where: { $0.id == lane })?.isStack == false {
            made[lane] = Change(lane).setting(.holds, .hits)
        }
        return change
    }

    /// Puts what was sent into a change. Lanes that aren't there are made, one
    /// for each name.
    fileprivate func fill(
        _ change: Change, _ kind: Kind, _ fields: [String: Value], _ track: Item, _ made: inout [String: Change]
    ) throws -> Change {
        var change = change
        if let time = try time(in: fields, of: track) { change = change.setting(.time, time) }
        for (name, value) in fields where !["id", "time", "timecode"].contains(name) {
            switch (name, value) {
            case ("lane", .string(let wanted)):
                if let lane = lane(called: wanted) {
                    guard !lane.isCurve else { throw WebProblem(409, "\(lane.name) holds a curve, not markers.") }
                    change = change.setting(.lane, lane.id)
                } else if let lane = made[wanted.lowercased()] {
                    change = change.setting(.lane, lane.id)
                } else {
                    let type = stemTypes.first { $0.name.lowercased() == wanted.lowercased() }
                    let last = made.values.compactMap { $0.fields["order"] }.compactMap { String(field: $0) }.max()
                    let lane = newLane(following: type, name: wanted).1[0]
                        .setting(.order, Order.between(last ?? lanes.last?.item[.order], nil))
                    made[wanted.lowercased()] = lane
                    change = change.setting(.lane, lane.id)
                }
            case ("length", _):
                guard let seconds = Double(field: value), (0..<86_400).contains(seconds) else {
                    throw WebProblem(400, "length is seconds, from 0.")
                }
                change = change.setting(.length, seconds == 0 ? nil : Ticks(seconds: seconds))
            case ("fadeIn", _) where value != .null, ("fadeOut", _) where value != .null:
                guard let seconds = Double(field: value), (0...3600).contains(seconds) else {
                    throw WebProblem(400, "\(name) is seconds, from 0 to 3600.")
                }
                change = change.setting(name == "fadeIn" ? .fadeIn : .fadeOut, .time(Ticks(seconds: seconds)))
            case ("fadeInBeats", _) where value != .null, ("fadeOutBeats", _) where value != .null:
                guard let count = Double(field: value), (0...3600).contains(count) else {
                    throw WebProblem(400, "\(name) is a number of beats, from 0 to 3600.")
                }
                change = change.setting(name == "fadeInBeats" ? .fadeIn : .fadeOut, .beats(count))
            case ("end", _):
                guard let seconds = Double(field: value), (0..<86_400).contains(seconds) else {
                    throw WebProblem(400, "end is seconds from the start of the track.")
                }
                change = change.setting(.end, Ticks(seconds: seconds))
            case ("plays", .string(let id)):
                guard try item(id, .pattern)[.pattern] == nil else {
                    throw WebProblem(400, "\(id) plays another itself. Give the id of that one.")
                }
                change = change.setting(.pattern, id)
            case ("linear", .bool(let isLinear)): change = change.setting(.linear, isLinear)
            case ("colour", .string(let colour)):
                guard colour.wholeMatch(of: /#[0-9A-Fa-f]{6}/) != nil else {
                    throw WebProblem(400, "colour is written as #RRGGBB.")
                }
                change = change.setting(.colour, colour.uppercased())
            case ("sends", .string(let message)) where !message.isEmpty:
                guard CueMessage(message) != nil else {
                    throw WebProblem(400, "sends is written as note 1 60 127, or osc /cue/{number}/go.")
                }
                change = change.setting(.sends, message)
            case ("done", .bool(let isDone)): change = change.setting(.done, isDone ? true : nil)
            case ("name", .string), ("number", .string), ("note", .string), ("text", .string), ("sends", .string),
                (_, .null):
                change.fields[name] = value == .string("") ? .null : value
            default: throw WebProblem(400, "\(name) isn't what it should be.")
            }
        }
        return change
    }

    /// Imports as the sheet would if nothing in it was changed.
    fileprivate func importNow(
        _ urls: [URL], to track: Item?, splits: Bool, transcribes: Bool, normalises: Bool
    ) async throws -> Edit {
        offer(urls, to: track)
        while isScanning { try await Task.sleep(for: .milliseconds(20)) }
        try throwError()
        guard plan != nil else { throw WebProblem(409, "There's nothing there to import.") }
        if splits { for place in plan!.tracks.indices { plan!.tracks[place].splits = true } }
        if transcribes { for place in plan!.tracks.indices { plan!.tracks[place].transcribes = true } }
        plan!.normalises = normalises
        let edit = await withCheckedContinuation { done in performImport(isRemote: true) { done.resume(returning: $0) }
        }
        try throwError()
        guard let edit else { throw WebProblem(409, "Nothing was imported.") }
        return edit
    }

    // MARK: What's said of things

    fileprivate var remoteSummary: Value {
        ["id": .string(remoteID), "name": .string(name), "path": .string(url.path)]
    }

    fileprivate var remoteValue: Value {
        let about = { (track: Item) -> Value in ["id": .string(track.id), "name": .string(track[.name] ?? "")] }
        return [
            "id": .string(remoteID), "name": .string(name), "frameRate": frameRate.field, "canEdit": .bool(canEdit),
            "showMode": .bool(isLocked),
            "lists": .array(
                lists.map { list in
                    [
                        "id": .string(list.id), "name": .string(list[.name] ?? ""),
                        "tracks": .array(rows(in: list).map { about($0.track) }),
                    ]
                }), "tracksInNoList": .array(loose.map { about($0.track) }),
            "lanes": .array(
                lanes.map {
                    .having([
                        "id": .string($0.id), "name": .string($0.name), "colour": .string($0.colour),
                        "stemType": $0.item[.stemType]?.field, "isCueStack": .bool($0.isStack),
                        "isCurve": .bool($0.isCurve),
                        "sends": $0.item[.sends]?.field,
                        "fadeIn": $0.item.fade(.fadeIn, inBeats: false),
                        "fadeInBeats": $0.item.fade(.fadeIn, inBeats: true),
                        "fadeOut": $0.item.fade(.fadeOut, inBeats: false),
                        "fadeOutBeats": $0.item.fade(.fadeOut, inBeats: true), "linear": $0.item[.linear]?.field,
                    ])
                }), "track": track.map(about) ?? .null,
        ]
    }

    fileprivate func remoteValue(of track: Item) -> Value {
        let sections = project.all(.section, of: .track, track.id).sorted(by: .time)
        let numbers = CueNumber.fill(sections.map { $0[.number] ?? "" })
        let stems = stems(of: track)
        let length = stems.map(\.end).max() ?? 0
        // one at a time: all together takes the compiler too long
        let stemValues: [Value] = stems.map { stem in
            .having([
                "id": .string(stem.id), "name": .string(stem.name), "type": stem.type.map { .string($0.id) },
                "gain": .double(stem.gain), "trim": .double(20 * log10(stem.trim)), "muted": .bool(stem.isMuted),
                "solo": .bool(stem.isSolo),
                "file": stem.media?[.name]?.field, "isMissing": .bool(stem.url == nil),
            ])
        }
        let sectionValues: [Value] = zip(sections, numbers).map { section, number in
            guard case .object(var value) = remoteValue(of: section, in: track) else { return .null }
            value["number"] = .string(number)
            return .object(value)
        }
        let tempoValues: [Value] = project.all(.tempo, of: .track, track.id).sorted(by: .time).map { change in
            .having([
                "time": change[.time].map { .seconds($0.seconds) }, "bpm": change[.bpm]?.field,
                "beats": change[.beats]?.field, "unit": change[.unit]?.field, "ramp": change[.ramp]?.field,
            ])
        }
        func values(_ kind: Kind) -> Value {
            .array(project.all(kind, of: .track, track.id).sorted(by: .time).map { remoteValue(of: $0, in: track) })
        }
        var finding: Value?
        if let transcribing, transcribing.track == track.id {
            finding = .having([
                "progress": transcribing.progress.map { .seconds($0) }, "problem": transcribing.problem?.field,
            ])
        }
        var split: Value?
        if let splitting, splitting.track == track.id {
            split = .having([
                "stem": .string(splitting.stem.name), "progress": .seconds(splitting.progress),
                "problem": splitting.problem?.field,
            ])
        }
        return .having([
            "id": .string(track.id), "name": .string(track[.name] ?? ""), "length": .seconds(length),
            "startTimecode": .string(startTimecode(of: track).description), "key": track[.key]?.field,
            "stems": .array(stemValues), "sections": .array(sectionValues), "tempo": .array(tempoValues),
            "notes": values(.note), "lyrics": values(.lyric), "transcribingLyrics": finding,
            "markerCount": project.all(.marker, of: .track, track.id).count.field, "splitting": split,
        ])
    }

    fileprivate func remoteValue(_ id: String, in track: Item) -> Value? {
        project[id].map { remoteValue(of: $0, in: track) }
    }

    /// A marker, a pattern, a section or a note.
    fileprivate func remoteValue(of item: Item, in track: Item) -> Value {
        // half a frame on, or one just short of a frame is said to be the one before
        let half = Ticks(frameRate.ticksPerFrame / 2)
        let timecode = item[.time].map { Timecode(at: startTimecode(of: track).time + $0 + half, rate: frameRate) }
        return .having([
            "id": .string(item.id), "time": item[.time].map { .seconds($0.seconds) },
            "timecode": timecode.map { .string($0.description) }, "lane": item[.lane]?.field,
            "name": item[.name]?.field, "number": item[.number]?.field, "note": item[.note]?.field,
            "length": item[.length].map { .seconds($0.seconds) }, "end": item[.end].map { .seconds($0.seconds) },
            "plays": item[.pattern]?.field, "colour": item[.colour]?.field,
            "sends": item[.sends]?.field, "text": item[.text]?.field,
            "fadeIn": item.fade(.fadeIn, inBeats: false), "fadeInBeats": item.fade(.fadeIn, inBeats: true),
            "fadeOut": item.fade(.fadeOut, inBeats: false), "fadeOutBeats": item.fade(.fadeOut, inBeats: true),
            "linear": item[.linear]?.field,
            "done": item.kind == .note ? .bool(item[.done] == true) : nil,
        ])
    }

    fileprivate var remotePlayback: Value {
        let at = Ticks(seconds: transport.position)
        return .having([
            "track": track.map { ["id": .string($0.id), "name": .string($0[.name] ?? "")] },
            "playing": .bool(transport.isPlaying), "time": .seconds(transport.position), "length": .seconds(length),
            "timecode": .string(Timecode(at: startTimecode.time + at, rate: frameRate).description),
            "loop": transport.loop.map { ["start": .seconds($0.lowerBound), "end": .seconds($0.upperBound)] },
            "problem": transport.problem?.field,
        ])
    }
}

extension Value {
    /// An object without what there isn't any of.
    fileprivate static func having(_ fields: [String: Value?]) -> Value { .object(fields.compactMapValues { $0 }) }
    /// To a millionth, which is all anybody can want to read.
    fileprivate static func seconds(_ seconds: Double) -> Value { .double((seconds * 1e6).rounded() / 1e6) }
}

extension RemoteHost {
    struct MenuCommand {
        let name: String
        let item: NSMenuItem
        let target: ProjectWindow
        @MainActor var isEnabled: Bool { target.validateMenuItem(item) }
        @MainActor func run() { _ = target.perform(item.action, with: item) }
    }

    /// The ones that act on a project's window at once. Those that end in an
    /// ellipsis ask for more, and would leave whoever asked waiting.
    func commands(for document: Document) -> [MenuCommand] {
        guard let target = window(document)?.windowController as? ProjectWindow, let menu = menu() else { return [] }
        let menus = menu.items.filter { ["Markers", "View", "Playback"].contains($0.submenu?.title) }
        func inside(_ menu: NSMenu, _ path: String) -> [MenuCommand] {
            // some are only filled in as they open
            menu.delegate?.menuNeedsUpdate?(menu)
            return menu.items.flatMap { item -> [MenuCommand] in
                if let submenu = item.submenu { return inside(submenu, "\(path)\(item.title) > ") }
                guard let action = item.action, target.responds(to: action), !item.isHidden, !item.title.hasSuffix("…")
                else { return [] }
                return [MenuCommand(name: path + item.title, item: item, target: target)]
            }
        }
        return menus.flatMap { inside($0.submenu!, "\($0.submenu!.title) > ") }
    }
}

extension Transport {
    fileprivate var remoteOutputs: Value {
        let routes = Routes.shared
        let stems: [Value] = routes.stems.sorted { $0.key < $1.key }.map { stem, route in
            [
                "stem": .string(stem), "device": .string(route.device ?? device?.name ?? ""),
                "output": (route.pair * 2 + 1).field, "gain": .double(route.level), "muted": .bool(route.isMuted),
                "isConnected": .bool(self.device(for: route) != nil),
            ]
        }
        let main: Value = [
            "output": ((device.map { routes.pair(on: $0.name) } ?? 0) * 2 + 1).field, "gain": .double(routes.level),
            "db": .double(20 * log10(max(routes.level, 1e-6))), "muted": .bool(routes.isMuted),
        ]
        var all: [String: Value] = [
            "main": main, "routes": .array(stems), "devices": .array(devices.map { .string($0.name) }),
            "outputs": .array(device.map(remotePairs) ?? []),
        ]
        if let device { all["device"] = .string(device.name) }
        return .object(all)
    }

    private func remotePairs(of device: AudioDevice) -> [Value] {
        device.pairs.map { pair in
            let setup = Outputs.shared[device.name, pair]
            let bands: [Value] = setup.bands.map {
                [
                    "frequency": .double($0.frequency), "gain": .double($0.gain), "q": .double($0.q),
                    "bell": .bool($0.isBell),
                ]
            }
            return [
                "output": (pair * 2 + 1).field, "name": .string(setup.name), "gain": .double(setup.level),
                "muted": .bool(setup.isMuted), "delay": .double(setup.delay),
                "alsoPlays": (setup.source.map { $0 * 2 + 1 } ?? 0).field, "eq": .array(bands),
            ]
        }
    }

    /// The one that's asked for, or Main's.
    fileprivate func remoteDevice(_ call: RemoteCall) throws -> AudioDevice {
        if let name: String = try call.get("device") {
            guard let device = devices.first(where: { $0.name == name }) else {
                throw WebProblem(404, "There's no device called \(name).")
            }
            return device
        }
        guard let device else { throw WebProblem(409, "There's nothing to play on.") }
        return device
    }

    fileprivate func setOutput(from call: RemoteCall) throws {
        let device = try remoteDevice(call)
        func pair(_ output: Double) throws -> Int {
            guard let pair = device.pairs.first(where: { Double($0 * 2 + 1) == output }) else {
                throw WebProblem(400, "\(device.name) has no pair of outputs starting at \(output.formatted()).")
            }
            return pair
        }
        func inside(_ name: String, _ value: Double, _ range: ClosedRange<Double>) throws -> Double {
            guard range.contains(value) else {
                throw WebProblem(400, "\(name) is from \(range.lowerBound) to \(range.upperBound).")
            }
            return value
        }
        let mine = try pair(call.need("output"))
        var setup = Outputs.shared[device.name, mine]
        if let name: String = try call.get("name") { setup.name = name }
        if let gain: Double = try call.get("gain") { setup.level = try inside("gain", gain, 0...2) }
        if let isMuted: Bool = try call.get("muted") { setup.isMuted = isMuted }
        if let delay: Double = try call.get("delay") {
            setup.delay = try inside("delay", delay, 0...OutputSetup.longestDelay)
        }
        if let other: Double = try call.get("alsoPlays") {
            setup.source = other == 0 ? nil : try pair(other)
            guard setup.source != mine else { throw WebProblem(400, "A pair can't also play itself.") }
        }
        if call.arguments["eq"] != nil {
            let bands = try call.objects("eq").enumerated().map { index, object in
                let band = RemoteCall(host: call.host, arguments: object)
                return OutputSetup.Band(
                    frequency: try inside("frequency", band.need("frequency"), OutputSetup.frequencies),
                    gain: try inside("gain", band.need("gain"), OutputSetup.gains),
                    q: try inside("q", band.get("q") ?? 0.7, OutputSetup.widths),
                    isBell: (1...2).contains(index) ? false : try band.get("bell") ?? false)
            }
            guard bands.count == OutputSetup.flat.count else { throw WebProblem(400, "eq is all four bands.") }
            setup.bands = bands
        }
        Outputs.shared[device.name, mine] = setup
    }
}

extension Document {
    fileprivate func setRoute(from call: RemoteCall) throws {
        let routes = Routes.shared
        let wanted: String = try call.need("stem")
        guard
            let type = stemTypes.first(where: {
                $0.id == wanted || $0.name.localizedCaseInsensitiveCompare(wanted) == .orderedSame
            })
        else { throw WebProblem(404, "There's no type of stem called \(wanted).") }
        if try call.get("remove") == true {
            routes.stems[type.id] = nil
            return
        }
        let device = try transport.remoteDevice(call)
        let pair = try call.get("output", as: Double.self).map { output in
            guard let pair = device.pairs.first(where: { Double($0 * 2 + 1) == output }) else {
                throw WebProblem(400, "\(device.name) has no pair of outputs starting at \(output.formatted()).")
            }
            return pair
        }
        let gain: Double? = try call.get("gain")
        if let gain, !(0...2).contains(gain) { throw WebProblem(400, "gain is from 0 to 2.") }
        let isMuted: Bool? = try call.get("muted")
        if type == .main {
            guard device == transport.device else {
                throw WebProblem(400, "Which device Main plays on is chosen in Markery.")
            }
            if let pair { routes.setPair(pair, on: device.name) }
            if let gain { routes.level = min(gain, Fader.gain(at: 1)) }
            if let isMuted { routes.isMuted = isMuted }
            return
        }
        var route = routes.stems[type.id] ?? .init()
        if call.arguments["device"] != nil { route.device = device == transport.device ? nil : device.name }
        if let pair { route.pair = pair }
        if let gain { route.level = gain }
        if let isMuted { route.isMuted = isMuted }
        routes.stems[type.id] = route
    }
}

extension Item {
    /// Whichever of the two it's kept in, as a fade in beats is a different time
    /// in each track.
    fileprivate func fade(_ field: Field<FadeLength>, inBeats: Bool) -> Value? {
        switch self[field] {
        case .beats(let count)? where inBeats: .double(count)
        case .time(let time)? where !inBeats: .seconds(time.seconds)
        default: nil
        }
    }
}
