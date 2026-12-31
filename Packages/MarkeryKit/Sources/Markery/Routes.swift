import MarkeryEngine
import MarkeryModel
import SwiftUI

/// Where each type of stem goes. They all go to Main, apart from those sent
/// somewhere else. It belongs to this Mac and what's plugged into it, so it
/// isn't saved in any project.
@MainActor @Observable final class Routes {
    static let shared = Routes(.standard)

    struct Route: Codable, Equatable {
        /// The name of a device, or nil for the one Main plays on.
        var device: String?
        /// From 0, for its first two outputs.
        var pair = 0
        var level = 1.0
        var isMuted = false

        var gain: Double { isMuted ? 0 : level }
    }

    /// The clicks from the beat grid.
    struct Metronome: Codable, Equatable {
        /// Whether it's heard along with the track.
        var isOn = false
        /// How many bars are counted before it plays, or 0 for none.
        var bars = 0
        var level = 0.7
        /// The name of a device, or nil for the one Main plays on.
        var device: String?
        /// Nil goes where Main does.
        var pair: Int?

        var isUsed: Bool { isOn || bars > 0 }
    }

    private struct Saved: Codable {
        var level = 1.0
        var isMuted = false
        /// Main's pair of outputs on each device it has played on.
        var pairs: [String: Int] = [:]
        var stems: [String: Route] = [:]
        /// Nil in what was saved before there was one.
        var metronome: Metronome?
    }

    private var saved: Saved {
        didSet {
            if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: "routes") }
            for transport in transports.allObjects { transport.routesChanged() }
        }
    }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let transports = NSHashTable<Transport>.weakObjects()

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        saved = defaults.data(forKey: "routes").flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    func add(_ transport: Transport) { transports.add(transport) }

    /// Main's level, whatever it's playing on.
    var level: Double {
        get { saved.level }
        set { if newValue != saved.level { saved.level = newValue } }
    }
    var isMuted: Bool {
        get { saved.isMuted }
        set { if newValue != saved.isMuted { saved.isMuted = newValue } }
    }
    /// By so many dB, as far as the fader goes.
    func turn(by step: Double) {
        let now = 20 * log10(max(level, 0.001))
        level = min(pow(10, (now + step) / 20), Fader.gain(at: 1))
    }

    func pair(on device: String) -> Int { saved.pairs[device] ?? 0 }
    func setPair(_ pair: Int, on device: String) {
        if pair != self.pair(on: device) { saved.pairs[device] = pair == 0 ? nil : pair }
    }

    /// Those that don't go to Main, by the id of their type.
    var stems: [String: Route] {
        get { saved.stems }
        set { if newValue != saved.stems { saved.stems = newValue } }
    }

    var metronome: Metronome {
        get { saved.metronome ?? .init() }
        set { if newValue != metronome { saved.metronome = newValue } }
    }

    /// A drum goes with the drums, unless it's sent somewhere of its own.
    func route(for type: String?) -> Route? {
        guard let type else { return nil }
        return saved.stems[type] ?? (StemType.kit.contains(type) ? saved.stems["drums"] : nil)
    }
}

/// The devices that are played on together, and which of all their outputs is
/// which.
struct Rig: Equatable {
    /// What Main plays on. The others keep time with it.
    let main: AudioDevice
    let devices: [AudioDevice]

    init(main: AudioDevice, others: [AudioDevice]) {
        self.main = main
        // A pair has to start on an even one, so those with an odd number of
        // outputs go last.
        let all = [main] + others.filter { $0.id != main.id }
        devices = all.filter { $0.outputs % 2 == 0 } + all.filter { $0.outputs % 2 != 0 }
    }

    var outputs: Int { devices.reduce(0) { $0 + $1.outputs } }

    /// Where a device's own first output is, or nil if it isn't there.
    func base(of name: String?) -> Int? {
        var base = 0
        for device in devices {
            if name == nil ? device == main : device.name == name { return base }
            base += device.outputs
        }
        return nil
    }

    /// One of a device's outputs, from 0, as one of them all. Nil if it hasn't
    /// got it.
    func output(_ output: Int, of name: String?) -> Int? {
        guard let base = base(of: name), let device = devices.first(where: { $0.name == name ?? main.name }) else {
            return nil
        }
        return output < device.outputs ? base + output : nil
    }
}

/// Main's level, always there whatever is playing and wherever it goes.
struct MainLevel: View {
    @Bindable var routes = Routes.shared
    var width = 90.0

    var body: some View {
        HStack(spacing: 5) {
            Button(routes.isMuted ? "Unmute Main" : "Mute Main", systemImage: icon) { routes.isMuted.toggle() }
                .labelStyle(.iconOnly).buttonStyle(.borderless).frame(width: 20)
                .foregroundStyle(routes.isMuted ? Color(hex: Colours.mute) : .secondary)
                .help(routes.isMuted ? "Unmute" : "Mute")
            Slider(
                value: Binding(
                    get: { Fader.travel(for: routes.level) }, set: { routes.level = Fader.gain(at: $0) }), in: 0...1
            )
            .controlSize(.small).frame(width: width).accessibilityLabel("Main level")
            .help("Main: \(Fader.text(routes.level)) dB")
        }
    }

    private var icon: String { routes.isMuted || routes.level < 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill" }
}

/// The types of stem that go somewhere other than Main.
struct RoutesSection: View {
    let transport: Transport
    let types: [StemType]
    @Bindable var routes = Routes.shared

    var body: some View {
        Section {
            ForEach(types.filter { routes.stems[$0.id] != nil }, id: \.id) { row($0) }
            Menu("Send a Stem Elsewhere") {
                ForEach(types.filter { routes.stems[$0.id] == nil && $0 != .main }, id: \.id) { type in
                    Button(type.name, stem: type.icon) { routes.stems[type.id] = start }
                }
            }
            .fixedSize()
        } header: {
            Text("Other Stems")
        } footer: {
            Text("These aren't changed by Main's level. A stem of timecode only plays if it's sent somewhere.")
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Somewhere Main isn't, if there is anywhere.
    private var start: Routes.Route {
        guard let device = transport.device else { return .init() }
        let main = routes.pair(on: device.name)
        return .init(device: nil, pair: device.pairs.first { $0 != main } ?? main)
    }

    private func row(_ type: StemType) -> some View {
        let route = Binding(
            get: { routes.stems[type.id] ?? .init() },
            set: { if routes.stems[type.id] != nil { routes.stems[type.id] = $0 } })
        let now = route.wrappedValue
        let device = transport.device(for: now)
        return HStack(spacing: 8) {
            StemIcon.image(type.icon).frame(width: 18)
            Text(type.name).lineLimit(1).frame(width: 78, alignment: .leading)
            PairMenu(transport: transport, device: now.device, pair: now.pair) {
                (route.wrappedValue.device, route.wrappedValue.pair) = ($0, $1)
            }
            Spacer(minLength: 0)
            if device == nil {
                Label("Not connected", systemImage: "exclamationmark.triangle.fill").labelStyle(.iconOnly)
                    .symbolRenderingMode(.multicolor).help("It isn't connected")
            }
            Slider(
                value: Binding(
                    get: { Fader.travel(for: now.level) }, set: { route.wrappedValue.level = Fader.gain(at: $0) }),
                in: 0...1
            )
            .labelsHidden().controlSize(.small).frame(width: 80).accessibilityLabel("Level of \(type.name)")
            Text(Fader.text(now.level)).font(.callout.monospacedDigit()).frame(width: 38, alignment: .trailing)
            Toggle("Mute", isOn: route.isMuted).toggleStyle(.button).controlSize(.small)
            Button("Send \(type.name) to Main", systemImage: "xmark.circle.fill") { routes.stems[type.id] = nil }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                .help(type == .timecode ? "Stop sending it" : "Send it to Main again")
        }
    }
}

/// Chooses a pair of outputs on any of the devices.
struct PairMenu: View {
    let transport: Transport
    let device: String?
    let pair: Int
    let choose: (String?, Int) -> Void

    var body: some View {
        Menu(title) {
            if let main = transport.device {
                Section("\(main.name), with Main") { pairs(of: main, as: nil) }
            }
            ForEach(transport.devices.filter { $0.name != transport.device?.name }) { device in
                Section(device.name) { pairs(of: device, as: device.name) }
            }
        }
        .frame(maxWidth: 170).lineLimit(1)
    }

    private func pairs(of device: AudioDevice, as name: String?) -> some View {
        ForEach(device.pairs, id: \.self) { pair in
            Button(Outputs.shared.title(pair, of: device)) { choose(name, pair) }
        }
    }

    private var title: String {
        let there = device.map { name in transport.devices.first { $0.name == name } } ?? transport.device
        let numbers = there.map { Outputs.shared.title(pair, of: $0) } ?? "\(pair * 2 + 1)-\(pair * 2 + 2)"
        return device.map { "\($0) \(numbers)" } ?? numbers
    }
}
