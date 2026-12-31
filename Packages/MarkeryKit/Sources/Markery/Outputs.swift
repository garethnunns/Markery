import MarkeryEngine
import MarkeryModel
import SwiftUI

/// How each pair of outputs is set up, by the name of its device. It belongs to
/// this Mac and the room it's in, so it isn't saved in any project.
@MainActor @Observable final class Outputs {
    static let shared = Outputs(.standard)

    private var devices: [String: [Int: OutputSetup]]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let transports = NSHashTable<Transport>.weakObjects()

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        let saved = defaults.data(forKey: "outputs")
        devices = saved.flatMap { try? JSONDecoder().decode([String: [Int: OutputSetup]].self, from: $0) } ?? [:]
    }

    /// `pair` is from 0, for the first two outputs.
    subscript(device: String, pair: Int) -> OutputSetup {
        get { devices[device]?[pair] ?? OutputSetup() }
        set {
            guard newValue != self[device, pair] else { return }
            devices[device, default: [:]][pair] = newValue == OutputSetup() ? nil : newValue
            if let data = try? JSONEncoder().encode(devices) { defaults.set(data, forKey: "outputs") }
            for transport in transports.allObjects { transport.setUpOutputs() }
        }
    }

    func add(_ transport: Transport) { transports.add(transport) }

    /// Such as "1-2", or "PA (1-2)" once it has a name.
    func title(_ pair: Int, of device: AudioDevice?) -> String {
        let numbers = Self.numbers(pair, of: device)
        let name = device.map { self[$0.name, pair].name } ?? ""
        return name.isEmpty ? numbers : "\(name) (\(numbers))"
    }

    /// The last is on its own if there's an odd number of them.
    private static func numbers(_ pair: Int, of device: AudioDevice?) -> String {
        let first = pair * 2 + 1
        return device?.outputs == first ? "\(first)" : "\(first)-\(first + 1)"
    }
}

extension AudioDevice {
    var pairs: Range<Int> { 0..<(outputs + 1) / 2 }
}

/// Where the sound goes, and what's done to it on the way out.
struct OutputPanel: View {
    let transport: Transport
    let types: [StemType]
    @Bindable var outputs = Outputs.shared
    @Bindable var routes = Routes.shared
    /// The one being set up, or nil for Main's.
    @State private var device: String?
    @State private var pair: Int?
    @State private var showsEQ = false

    private var shownDevice: AudioDevice? {
        device.flatMap { name in transport.devices.first { $0.name == name } } ?? transport.device
    }

    var body: some View {
        Form {
            Section("Main") {
                Picker("Play on", selection: Bindable(transport).chosen) {
                    Text("Mac's Output (\(transport.system?.name ?? "none"))").tag(String?.none)
                    Divider()
                    ForEach(transport.devices) { Text($0.name).tag(String?.some($0.name)) }
                    if let chosen = transport.chosen, !transport.devices.contains(where: { $0.name == chosen }) {
                        Text("\(chosen) (not connected)").tag(String?.some(chosen))
                    }
                }
                if let device = transport.device, device.pairs.count > 1 {
                    Picker(
                        "Outputs",
                        selection: Binding(
                            get: { routes.pair(on: device.name) }, set: { routes.setPair($0, on: device.name) })
                    ) {
                        ForEach(device.pairs, id: \.self) { Text(outputs.title($0, of: device)).tag($0) }
                    }
                }
                LabeledContent("Level") {
                    MainLevel(width: 200)
                    Text("\(Fader.text(routes.level)) dB").monospacedDigit().frame(width: 60, alignment: .trailing)
                }
            }
            MetronomeSection(transport: transport)
            RoutesSection(transport: transport, types: types)
            if let device = shownDevice { setup(of: device) }
        }
        .formStyle(.grouped).frame(width: 540).fixedSize(horizontal: false, vertical: true)
        .onChange(of: transport.device) { (device, pair) = (nil, nil) }
    }

    @ViewBuilder private func setup(of device: AudioDevice) -> some View {
        let shown = min(pair ?? routes.pair(on: device.name), max(0, device.pairs.count - 1))
        let setup = $outputs[device.name, shown]
        Section("Set Up Outputs") {
            if transport.devices.count > 1 {
                Picker(
                    "Device",
                    selection: Binding(
                        get: { device.name },
                        set: { (self.device, pair) = ($0, nil) })
                ) {
                    ForEach(transport.devices) { Text($0.name).tag($0.name) }
                }
            }
            if device.pairs.count > 1 {
                Picker("Outputs", selection: Binding(get: { shown }, set: { pair = $0 })) {
                    ForEach(device.pairs, id: \.self) { Text(outputs.title($0, of: device)).tag($0) }
                }
            }
            TextField("Name", text: setup.name, prompt: Text("Such as PA"))
            if device.pairs.count > 1 {
                Picker("Also play", selection: setup.source) {
                    Text("Nothing else").tag(Int?.none)
                    ForEach(device.pairs.filter { $0 != shown }, id: \.self) {
                        Text("What's on \(outputs.title($0, of: device))").tag(Int?.some($0))
                    }
                }
                .help("For more speakers with the same music")
            }
            LabeledContent("Level") {
                Slider(
                    value: Binding(
                        get: { Fader.travel(for: setup.wrappedValue.level) },
                        set: { setup.wrappedValue.level = Fader.gain(at: $0) }), in: 0...1
                )
                .accessibilityLabel("Level")
                Text("\(Fader.text(setup.wrappedValue.level)) dB").monospacedDigit()
                    .frame(width: 60, alignment: .trailing)
                Toggle("Mute", isOn: setup.isMuted).toggleStyle(.button).controlSize(.small)
            }
            LabeledContent("Delay") {
                TextField(
                    "Delay",
                    value: Binding(
                        get: { setup.wrappedValue.delay },
                        set: { setup.wrappedValue.delay = min(max(0, $0), OutputSetup.longestDelay) }),
                    format: .number.precision(.fractionLength(0...2))
                )
                .labelsHidden().multilineTextAlignment(.trailing).frame(width: 60)
                Text("ms")
                Text(distance(setup.wrappedValue.delay)).foregroundStyle(.secondary)
                    .frame(width: 60, alignment: .trailing)
            }
            .help("The distance is how far sound goes in that time")
        }
        Section {
            DisclosureGroup("EQ", isExpanded: $showsEQ) {
                EQCurve(bands: setup.wrappedValue.bands, sampleRate: device.sampleRate).frame(height: 96)
                ForEach(Array(setup.wrappedValue.bands.indices), id: \.self) { index in
                    EQBandRow(index: index, band: setup.bands[index])
                }
            }
        } footer: {
            HStack {
                Text("Kept on this Mac, for \(device.name). Timecode isn't changed by any of it.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Reset EQ") { setup.wrappedValue.bands = OutputSetup.flat }
                    .disabled(setup.wrappedValue.bands == OutputSetup.flat)
            }
        }
    }

    /// At 20°C.
    private func distance(_ delay: Double) -> String { String(format: "%.1f m", delay * 0.343) }
}

/// One band's frequency, gain and width.
private struct EQBandRow: View {
    let index: Int
    @Binding var band: OutputSetup.Band

    private static let names = ["Low", "Low mid", "High mid", "High"]
    private var isBell: Bool { index == 1 || index == 2 }

    var body: some View {
        HStack(spacing: 6) {
            Text(Self.names[index]).font(.body).frame(width: 62, alignment: .leading)
            Slider(value: exponent($band.frequency, in: OutputSetup.frequencies), in: 0...1)
                .accessibilityLabel("\(Self.names[index]) frequency")
            Text(EQCurve.text(band.frequency)).frame(width: 50, alignment: .trailing)
            Slider(value: $band.gain, in: OutputSetup.gains).accessibilityLabel("\(Self.names[index]) gain")
            Text(abs(band.gain) < 0.05 ? "0.0" : String(format: "%+.1f", band.gain))
                .frame(width: 36, alignment: .trailing)
            Slider(value: exponent($band.q, in: OutputSetup.widths), in: 0...1).frame(width: 50)
                .accessibilityLabel("\(Self.names[index]) narrowness")
                .help("Further right is narrower").opacity(isBell ? 1 : 0).disabled(!isBell)
        }
        .labelsHidden().controlSize(.mini).font(.callout.monospacedDigit())
    }

    /// Even steps along a slider are even steps in pitch.
    private func exponent(_ value: Binding<Double>, in range: ClosedRange<Double>) -> Binding<Double> {
        let span = log(range.upperBound / range.lowerBound)
        return Binding(
            get: { log(value.wrappedValue / range.lowerBound) / span },
            set: { value.wrappedValue = range.lowerBound * exp($0 * span) })
    }
}

/// What the EQ does to each frequency.
private struct EQCurve: View {
    let bands: [OutputSetup.Band]
    let sampleRate: Int

    var body: some View {
        Canvas { context, size in
            func x(_ hertz: Double) -> Double { log(hertz / 20) / log(1_000) * size.width }
            func y(_ gain: Double) -> Double { size.height * (0.5 - gain / 48) }
            for hertz in [100.0, 1_000, 10_000] {
                var line = Path()
                line.move(to: CGPoint(x: x(hertz), y: 0))
                line.addLine(to: CGPoint(x: x(hertz), y: size.height))
                context.stroke(line, with: .style(.quaternary))
                context.draw(
                    Text(Self.text(hertz)).font(.caption2).foregroundStyle(.secondary),
                    at: CGPoint(x: x(hertz) + 3, y: size.height), anchor: .bottomLeading)
            }
            var middle = Path()
            middle.move(to: CGPoint(x: 0, y: y(0)))
            middle.addLine(to: CGPoint(x: size.width, y: y(0)))
            context.stroke(middle, with: .style(.tertiary))
            var curve = Path()
            for step in stride(from: 0.0, through: size.width, by: 2) {
                let hertz = 20 * pow(1_000, step / max(1, size.width))
                let gain = bands.enumerated().reduce(0.0) {
                    $0 + $1.element.response(at: hertz, index: $1.offset, sampleRate: sampleRate)
                }
                let point = CGPoint(x: step, y: y(gain))
                if step == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
            }
            context.stroke(curve, with: .style(.tint), lineWidth: 2)
        }
        .accessibilityHidden(true)
    }

    static func text(_ hertz: Double) -> String {
        hertz < 1_000
            ? "\(Int(hertz.rounded())) Hz" : String(format: hertz < 9_950 ? "%.1f kHz" : "%.0f kHz", hertz / 1_000)
    }
}
