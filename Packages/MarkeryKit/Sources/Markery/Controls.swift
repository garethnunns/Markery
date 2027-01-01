import MarkeryEngine
import MarkeryFormats
import MarkeryModel
import SwiftUI

/// What a MIDI button, an OSC message or a channel from a lighting console can
/// do. The last two have no password, so none of these removes anything, and all
/// they add can be undone.
enum ControlAction: Hashable, CaseIterable {
    case toggle, play, pause, start, loop
    case nextTrack, previousTrack, nextSection, previousSection, nextMarker, previousMarker
    case addMarker, addSection
    case lane(Int)
    case muteMain, louder, quieter
    case previousBeat, nextBeat, previousBar, nextBar, zoomIn, zoomOut, zoomToFit

    static let lanes = 9
    /// Consoles have these patched in this order, so new ones go at the end.
    static let allCases: [ControlAction] =
        [
            .toggle, .play, .pause, .start, .loop, .nextTrack, .previousTrack, .nextSection, .previousSection,
            .nextMarker, .previousMarker, .addMarker, .addSection,
        ] + (1...lanes).map(ControlAction.lane) + [
            .muteMain, .louder, .quieter, .previousBeat, .nextBeat, .previousBar, .nextBar, .zoomIn, .zoomOut,
            .zoomToFit,
        ]

    /// What it's saved as, and its OSC address after /markery/.
    var path: String {
        switch self {
        case .toggle: "toggle"
        case .play: "play"
        case .pause: "pause"
        case .start: "start"
        case .loop: "loop"
        case .nextTrack: "track/next"
        case .previousTrack: "track/previous"
        case .nextSection: "section/next"
        case .previousSection: "section/previous"
        case .nextMarker: "marker/next"
        case .previousMarker: "marker/previous"
        case .addMarker: "marker/add"
        case .addSection: "section/add"
        case .lane(let place): "lane/\(place)"
        case .muteMain: "volume/mute"
        case .louder: "volume/up"
        case .quieter: "volume/down"
        case .previousBeat: "beat/previous"
        case .nextBeat: "beat/next"
        case .previousBar: "bar/previous"
        case .nextBar: "bar/next"
        case .zoomIn: "zoom/in"
        case .zoomOut: "zoom/out"
        case .zoomToFit: "zoom/fit"
        }
    }

    var name: String {
        switch self {
        case .toggle: "Play or Pause"
        case .play: "Play"
        case .pause: "Pause"
        case .start: "Go to Start"
        case .loop: "Loop"
        case .nextTrack: "Next Track"
        case .previousTrack: "Previous Track"
        case .nextSection: "Next Section"
        case .previousSection: "Previous Section"
        case .nextMarker: "Next Marker"
        case .previousMarker: "Previous Marker"
        case .addMarker: "Add Marker"
        case .addSection: "Add Section"
        case .lane(let place): "Add to Lane \(place)"
        case .muteMain: "Mute or Unmute Main"
        case .louder: "Main Up 1 dB"
        case .quieter: "Main Down 1 dB"
        case .previousBeat: "Previous Beat"
        case .nextBeat: "Next Beat"
        case .previousBar: "Previous Bar"
        case .nextBar: "Next Bar"
        case .zoomIn: "Zoom In"
        case .zoomOut: "Zoom Out"
        case .zoomToFit: "Zoom to Fit"
        }
    }
}

extension Document {
    /// `late` is how long ago it was asked for, in seconds: a marker goes where
    /// the track was then.
    func perform(_ action: ControlAction, late: Double = 0) {
        switch action {
        case .muteMain: return Routes.shared.isMuted.toggle()
        case .louder: return Routes.shared.turn(by: 1)
        case .quieter: return Routes.shared.turn(by: -1)
        default: break
        }
        guard track != nil else { return }
        let at = max(0, transport.position - (transport.isPlaying ? min(max(0, late), 1) : 0))
        switch action {
        case .toggle: transport.toggle()
        case .play: if !transport.isPlaying { transport.play(countsIn: true) }
        case .pause: transport.pause()
        case .start: transport.seek(to: 0)
        case .loop: toggleLoop()
        case .nextTrack: goToTrack(1)
        case .previousTrack: goToTrack(-1)
        case .nextSection: goToSection(1)
        case .previousSection: goToSection(-1)
        case .nextMarker: goToMarker(1)
        case .previousMarker: goToMarker(-1)
        case .addMarker: if canEdit { addMarker(at: at) }
        case .addSection: if canEdit { addSection(at: at) }
        case .lane(let place): if canEdit { addMarker(inLane: place - 1, at: at) }
        case .previousBeat: goToLine(-1, .beats(1))
        case .nextBeat: goToLine(1, .beats(1))
        case .previousBar: goToLine(-1, .bars(1))
        case .nextBar: goToLine(1, .bars(1))
        // less than the menu's, as an encoder asks over and over
        case .zoomIn: view.zoom(1.2)
        case .zoomOut: view.zoom(1 / 1.2)
        case .zoomToFit: view.fit()
        case .muteMain, .louder, .quieter: break
        }
    }

    /// The next beat or bar, or a second or four in a track with no tempo.
    private func goToLine(_ direction: Double, _ step: TempoMap.Step) {
        let now = transport.position
        // while it plays, the one just passed isn't the one before
        let from = now + direction * (direction < 0 && transport.isPlaying ? 0.25 : 0.0005)
        let far = now + direction * 30
        let lines = tempo.lines(from: min(from, far), to: max(from, far), step)
        let usual = now + direction * (step == .bars(1) ? 4 : 1)
        let there = (direction > 0 ? lines.first : lines.last)?.seconds ?? usual
        transport.seek(to: min(max(0, there), length))
    }

    /// The stems a console counts: all but Main and the timecode, in the order
    /// they're shown.
    var numberedStems: [Stem] { stemRows.flatMap(\.stems).filter { !$0.isMain } }

    /// Those that say how much, or where to go: /markery/volume, /markery/track, /markery/section and
    /// /markery/time.
    func go(to place: String, _ argument: OSC.Argument) {
        switch (place, argument) {
        case ("track", .text(let name)):
            // the one in this list, if it's in others too
            let everywhere = lists.flatMap { rows(in: $0) } + loose
            if let row = (rowsAround + everywhere).first(where: { $0.track[.name] == name }) { selection = row.id }
        case ("track", .int), ("track", .float):
            let rows = rowsAround
            if let place = argument.number.flatMap({ Int(exactly: $0) }), rows.indices.contains(place - 1) {
                selection = rows[place - 1].id
            }
        case ("section", _):
            let wanted = argument.written
            let found = sections.first { $0.number == wanted } ?? sections.first { $0.name == wanted }
            guard let found else { return }
            transport.seek(to: found.time.seconds)
            chosenSection = found.id
        case ("volume", _):
            if let travel = argument.number { Routes.shared.level = Fader.gain(at: min(max(0, travel), 1)) }
        case ("volume/db", _):
            if let level = argument.number { Routes.shared.level = pow(10, min(max(-200, level), 6) / 20) }
        case ("time", _):
            if track != nil, let seconds = argument.number { transport.seek(to: seconds) }
        default: break
        }
    }
}

extension OSC.Argument {
    fileprivate var number: Double? {
        switch self {
        case .int(let value): Double(value)
        case .float(let value): value.isFinite ? Double(value) : nil
        case .text, .bool: nil
        }
    }

    /// As a cue number is: 2 whether it's sent as 2 or 2.0.
    fileprivate var written: String {
        switch self {
        case .int(let value): "\(value)"
        case .float(let value): value == value.rounded() && abs(value) < 1e6 ? "\(Int(value))" : "\(value)"
        case .text(let value): value
        case .bool: ""
        }
    }

    /// What a button sends as it's let go.
    fileprivate var isRelease: Bool { self == .bool(false) || number == 0 }
}

/// Buttons somewhere else that work Markery. They're this Mac's, whichever
/// project is open.
@MainActor @Observable final class Controls {
    static let shared = Controls(.standard)

    var settings: ControlReceiver.Settings {
        didSet {
            guard settings != oldValue else { return }
            defaults.set(settings.hearsMIDI, forKey: "hearsMIDI")
            defaults.set(settings.osc.rawValue, forKey: "hearsOSC")
            defaults.set(Int(settings.port), forKey: "oscPort")
            defaults.set(settings.dmx.rawValue, forKey: "hearsDMX")
            defaults.set(settings.universe, forKey: "dmxUniverse")
            defaults.set(settings.address, forKey: "dmxAddress")
            if !settings.hearsMIDI { (learning, learnsFader) = (nil, false) }
            listen()
        }
    }
    /// The MIDI that does each thing, as "note 1 60".
    private(set) var buttons: [ControlAction: String]
    /// Waiting for a button to be pressed, to do this from now on.
    var learning: ControlAction? {
        didSet {
            waiting?.cancel()
            guard learning != nil else { return }
            learnsFader = false
            // or one pressed much later would be taken for it
            waiting = Task {
                try? await Task.sleep(for: .seconds(20))
                if !Task.isCancelled { learning = nil }
            }
        }
    }
    /// The MIDI fader that has Main's level, as "control 1 7".
    private(set) var fader: String?
    /// Waiting for that one to be moved.
    var learnsFader = false { didSet { if learnsFader { learning = nil } } }
    private(set) var problem: String?
    /// The last thing that came in, to see that something does.
    private(set) var last: String?
    /// The sequences in grandMA3 whose faders are levels here: Main's, then the
    /// stems'.
    private(set) var deskFaders: [Int]
    @ObservationIgnored private var caught: [Int: CaughtFader] = [:]
    /// Stems' levels that are moving, by their ids, until they've settled.
    @ObservationIgnored private var turning: [String: (gain: Double, settling: Task<Void, Never>)] = [:]
    /// The project in front. Nothing's listened to until there's somewhere to
    /// look for it.
    @ObservationIgnored var front: () -> Document? = { nil } { didSet { listen() } }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var receiver: ControlReceiver?
    @ObservationIgnored private var waiting: Task<Void, Never>?

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        var settings = ControlReceiver.Settings()
        settings.hearsMIDI = defaults.bool(forKey: "hearsMIDI")
        settings.osc = defaults.string(forKey: "hearsOSC").flatMap(ControlReceiver.Settings.Reach.init) ?? .off
        settings.port = UInt16(exactly: defaults.integer(forKey: "oscPort")).flatMap { $0 > 0 ? $0 : nil } ?? 8643
        settings.dmx = defaults.string(forKey: "hearsDMX").flatMap(ControlReceiver.Settings.DMX.init) ?? .off
        settings.universe = (defaults.object(forKey: "dmxUniverse") as? Int).flatMap(Self.universe) ?? 1
        settings.address = (defaults.object(forKey: "dmxAddress") as? Int).flatMap(Self.address) ?? 1
        settings.channels = ControlAction.allCases.count
        self.settings = settings
        fader = defaults.string(forKey: "midiFader")
        deskFaders = defaults.array(forKey: "grandMA3Faders") as? [Int] ?? []
        let saved = defaults.dictionary(forKey: "midiButtons") as? [String: String] ?? [:]
        buttons = Dictionary(
            uniqueKeysWithValues: ControlAction.allCases.compactMap { action in
                saved[action.path].map { (action, $0) }
            })
    }

    static func universe(_ number: Int) -> Int? { (0...32_767).contains(number) ? number : nil }
    /// One that leaves room for them all.
    static func address(_ number: Int) -> Int? {
        (1...(513 - ControlAction.allCases.count)).contains(number) ? number : nil
    }

    private func listen() {
        if receiver == nil {
            receiver = ControlReceiver { [weak self] message, host in
                Task { @MainActor in self?.hear(message, late: HostClock.now - host) }
            }
        }
        receiver?.use(settings)
        problem = receiver?.problem
    }

    /// One button does one thing. Nil forgets it.
    func set(_ button: String?, for action: ControlAction) {
        if let button { buttons = buttons.filter { $0.value != button } }
        buttons[action] = button
        defaults.set(
            Dictionary(uniqueKeysWithValues: buttons.map { ($0.key.path, $0.value) }), forKey: "midiButtons")
    }

    func setFader(_ name: String?) {
        fader = name
        defaults.set(name, forKey: "midiFader")
    }

    func setDeskFaders(_ sequences: [Int]) {
        (deskFaders, caught) = (sequences, [:])
        defaults.set(sequences, forKey: "grandMA3Faders")
    }

    private func moveFader(_ place: Int, to travel: Double) {
        var fader = caught[place] ?? CaughtFader()
        defer { caught[place] = fader }
        if place == 0 {
            if fader.moves(to: travel, from: Fader.travel(for: Routes.shared.level)) {
                Routes.shared.level = Fader.gain(at: travel)
            }
        } else if let document = front(), let stem = document.numberedStems[safe: place - 1], document.canEdit,
            fader.moves(to: travel, from: Fader.travel(for: turning[stem.id]?.gain ?? stem.gain))
        {
            turn(stem, to: Fader.gain(at: travel), in: document)
        }
    }

    /// Heard as it moves, and one edit once it has stopped.
    private func turn(_ stem: Document.Stem, to gain: Double, in document: Document) {
        turning[stem.id]?.settling.cancel()
        document.transport.setGain(gain, of: stem)
        let settling = Task { [weak self, weak document] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.turning[stem.id] = nil
            document?.set(.gain, gain, of: stem, "Change level of")
        }
        turning[stem.id] = (gain, settling)
    }

    /// `stem/3/mute`, with the stem's place from 1.
    private func stem(_ path: String, _ argument: OSC.Argument?) {
        let words = path.split(separator: "/")
        guard words.count == 3, let place = Int(words[1]), let document = front(), document.canEdit,
            let stem = document.numberedStems[safe: place - 1]
        else { return }
        if words[2] == "volume" {
            guard let travel = argument?.number else { return }
            return turn(stem, to: Fader.gain(at: min(max(0, travel), 1)), in: document)
        }
        guard argument?.isRelease != true else { return }
        let now = 20 * log10(max(turning[stem.id]?.gain ?? stem.gain, 0.001))
        switch words[2] {
        case "mute": document.toggle(.muted, of: [stem], as: stem.name, "Mute", "Unmute")
        case "solo": document.toggle(.solo, of: [stem], as: stem.name, "Solo", "Unsolo")
        case "up": turn(stem, to: pow(10, min(now + 1, 6) / 20), in: document)
        case "down": turn(stem, to: now <= -59 ? 0 : pow(10, (now - 1) / 20), in: document)
        default: break
        }
    }

    func hear(_ message: ControlReceiver.Message, late: Double = 0) {
        switch message {
        case .midi(let button):
            last = Self.name(of: button)
            if let action = learning {
                set(button, for: action)
                learning = nil
            } else if let action = buttons.first(where: { $0.value == button })?.key {
                front()?.perform(action, late: late)
            }
        case .fader(let name, let travel):
            if learnsFader {
                setFader(name)
                learnsFader = false
            }
            guard name == fader else { return }
            last = Self.name(of: name)
            Routes.shared.level = Fader.gain(at: travel)
        case .osc(let message):
            last = message.address
            if let moved = GrandMA3.fader(in: message) {
                if let place = deskFaders.firstIndex(of: moved.sequence) { moveFader(place, to: moved.travel) }
                return
            }
            guard message.address.hasPrefix("/markery/") else { return }
            let path = String(message.address.dropFirst("/markery/".count))
            if let action = ControlAction.allCases.first(where: { $0.path == path }) {
                if message.arguments.first?.isRelease != true { front()?.perform(action, late: late) }
            } else if path.hasPrefix("stem/") {
                stem(path, message.arguments.first)
            } else if let argument = message.arguments.first {
                front()?.go(to: path, argument)
            }
        case .dmx(let channel):
            last = "Channel \(settings.address + channel)"
            guard ControlAction.allCases.indices.contains(channel) else { return }
            front()?.perform(ControlAction.allCases[channel], late: late)
        }
    }

    /// "note 1 60" as "Note 60, channel 1".
    static func name(of button: String) -> String {
        let words = button.split(separator: " ")
        guard words.count == 3 else { return button }
        let kind = ["note": "Note", "control": "Control", "program": "Program"][words[0]] ?? String(words[0])
        return "\(kind) \(words[2]), channel \(words[1])"
    }
}

/// Markery > Settings: a page for each, chosen from the top of the window.
@MainActor func settingsPages() -> NSTabViewController {
    let tabs = NSTabViewController()
    tabs.tabStyle = .toolbar
    func add(_ name: String, _ icon: String, _ page: some View) {
        let host = NSHostingController(rootView: page)
        host.sizingOptions = .preferredContentSize
        host.title = name
        let item = NSTabViewItem(viewController: host)
        (item.label, item.image) = (name, NSImage(systemSymbolName: icon, accessibilityDescription: nil))
        tabs.addTabViewItem(item)
    }
    add("General", "gearshape", GeneralSettings())
    add("Remote Control", "network", RemoteSettings())
    add("Control", "slider.horizontal.3", ControlSettings())
    add("NDI", "tv", NDISettings())
    return tabs
}

extension View {
    /// Small print under some settings.
    func settingsNote(_ colour: Color = .secondary) -> some View {
        font(.callout).foregroundStyle(colour).multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ControlSettings: View {
    @Bindable var controls = Controls.shared
    @State private var port = ""
    @State private var universe = ""
    @State private var address = ""

    var body: some View {
        Form {
            Section {
                Toggle("MIDI", isOn: $controls.settings.hearsMIDI)
                Picker("OSC", selection: $controls.settings.osc) {
                    Text("Off").tag(ControlReceiver.Settings.Reach.off)
                    Text("From this Mac").tag(ControlReceiver.Settings.Reach.thisMac)
                    Text("From this Mac and the network").tag(ControlReceiver.Settings.Reach.network)
                }
                if controls.settings.osc != .off {
                    TextField("Port", text: $port).onSubmit(usePort)
                        .foregroundStyle(colour(UInt16(port) ?? 0 > 0))
                }
                Picker("sACN or Art-Net", selection: $controls.settings.dmx) {
                    Text("Off").tag(ControlReceiver.Settings.DMX.off)
                    Text("sACN").tag(ControlReceiver.Settings.DMX.sACN)
                    Text("Art-Net").tag(ControlReceiver.Settings.DMX.artNet)
                }
                if controls.settings.dmx != .off {
                    TextField("Universe", text: $universe).onSubmit(useAddress)
                        .foregroundStyle(colour(Int(universe).flatMap(Controls.universe) != nil))
                    TextField("First channel", text: $address).onSubmit(useAddress)
                        .foregroundStyle(colour(Int(address).flatMap(Controls.address) != nil))
                }
                if let problem = controls.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                } else if controls.settings.hearsMIDI || controls.settings.osc != .off || controls.settings.dmx != .off
                {
                    LabeledContent("Last heard", value: controls.last ?? "Nothing yet")
                }
            } footer: {
                Text(
                    "Buttons elsewhere can play, move around and add markers in the project in front. OSC, Art-Net and sACN have no password, so only use them on a network where you trust who's on it."
                )
                .settingsNote()
            }
            Section {
                mainLevel
                ForEach(ControlAction.allCases, id: \.self, content: row)
            } header: {
                HStack {
                    Text("What each does")
                    Spacer()
                    if controls.settings.hearsMIDI { Text("MIDI").foregroundStyle(.secondary) }
                }
            }
        }
        .formStyle(.grouped).frame(width: 520, height: 520)
        .onAppear {
            port = String(controls.settings.port)
            universe = String(controls.settings.universe)
            address = String(controls.settings.address)
        }
        .onDisappear {
            usePort()
            useAddress()
            controls.learning = nil
            controls.learnsFader = false
        }
    }

    @ViewBuilder private var mainLevel: some View {
        if controls.settings.hearsMIDI || controls.settings.osc != .off {
            LabeledContent {
                if controls.settings.hearsMIDI {
                    if let fader = controls.fader, !controls.learnsFader {
                        Text(Controls.name(of: fader))
                        Button("Forget", systemImage: "xmark.circle.fill") { controls.setFader(nil) }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Forget it")
                    }
                    Button(controls.learnsFader ? "Move a Fader…" : "Learn") { controls.learnsFader.toggle() }
                        .controlSize(.small).accessibilityLabel("Learn Main's level")
                }
            } label: {
                Text("Main's Level")
                if controls.settings.osc != .off {
                    Text(verbatim: "/markery/volume").font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
    }

    private func row(_ action: ControlAction) -> some View {
        LabeledContent {
            if controls.settings.hearsMIDI {
                let button = controls.buttons[action]
                let isLearning = controls.learning == action
                if let button, !isLearning {
                    Text(Controls.name(of: button))
                    Button("Forget", systemImage: "xmark.circle.fill") { controls.set(nil, for: action) }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Forget it")
                }
                Button(isLearning ? "Press a Button…" : "Learn") { controls.learning = isLearning ? nil : action }
                    .controlSize(.small).accessibilityLabel("Learn \(action.name)")
            }
        } label: {
            Text(action.name)
            if controls.settings.dmx != .off, let place = ControlAction.allCases.firstIndex(of: action) {
                Text(verbatim: "Channel \(controls.settings.address + place)").font(.caption)
            }
            if controls.settings.osc != .off {
                Text(verbatim: "/markery/\(action.path)").font(.caption.monospaced()).textSelection(.enabled)
            }
        }
    }

    private func colour(_ isRight: Bool) -> Color { isRight ? .primary : Color(hex: Colours.warning) }

    private func useAddress() {
        if let new = Int(universe).flatMap(Controls.universe) { controls.settings.universe = new }
        if let new = Int(address).flatMap(Controls.address) { controls.settings.address = new }
        universe = String(controls.settings.universe)
        address = String(controls.settings.address)
    }

    private func usePort() {
        if let new = UInt16(port.trimmingCharacters(in: .whitespaces)), new > 0 { controls.settings.port = new }
        port = String(controls.settings.port)
    }
}

/// As tall as what's in it, up to a limit. A form past that scrolls.
struct AtMost: SwiftUI.Layout {
    let height: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: size.width, height: min(size.height, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

extension View {
    /// For a form that drops down from the toolbar: no taller than there's room
    /// for under it, or the bottom couldn't be reached.
    func scrollsPastScreen() -> some View {
        var room = 600.0
        if let window = NSApp?.mainWindow, let screen = window.screen {
            let toolbar = window.convertToScreen(window.contentLayoutRect).maxY
            room = max(300, toolbar - screen.visibleFrame.minY - 30)
        }
        return AtMost(height: room) { self }
    }
}
