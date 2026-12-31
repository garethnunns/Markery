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
        .formStyle(.grouped).frame(width: 540).scrollsPastScreen()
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
            EQEditor(bands: setup.bands, sampleRate: device.sampleRate).id("\(device.name) \(shown)")
        } header: {
            Text("EQ")
        } footer: {
            Text("Kept on this Mac, for \(device.name). Timecode isn't changed by any of it.")
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// At 20°C.
    private func distance(_ delay: Double) -> String { String(format: "%.1f m", delay * 0.343) }
}

/// A pair's EQ, as four points to drag about on its curve.
struct EQEditor: View {
    @Binding var bands: [OutputSetup.Band]
    let sampleRate: Int
    @State private var chosen = 0

    private static let names = ["Low", "Low mid", "High mid", "High"]
    private static let height = 170.0
    private static let space = "eq"
    private var canBeShelf: Bool { chosen == 0 || chosen == bands.count - 1 }
    private var isShelf: Bool { canBeShelf && !bands[chosen].isBell }

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { area in
                ZStack {
                    EQCurve(bands: bands, sampleRate: sampleRate)
                    ForEach(Array(bands.indices), id: \.self) { point($0, in: area.size) }
                }
                .coordinateSpace(name: Self.space)
            }
            .frame(height: Self.height)
            HStack {
                Picker("Point", selection: $chosen) {
                    ForEach(Array(bands.indices), id: \.self) { Text(Self.names[$0]).tag($0) }
                }
                .pickerStyle(.segmented).fixedSize()
                Spacer()
                Button("Reset EQ") { bands = OutputSetup.flat }.disabled(bands == OutputSetup.flat)
            }
            HStack(spacing: 6) {
                number("Frequency", $bands[chosen].frequency, in: OutputSetup.frequencies, places: 0, unit: "Hz")
                number("Gain", $bands[chosen].gain, in: OutputSetup.gains, places: 1, unit: "dB")
                Spacer()
                if canBeShelf {
                    Picker("Shape", selection: shape(chosen)) {
                        Text("Shelf").tag(false)
                        Text("Bell").tag(true)
                    }
                    .pickerStyle(.segmented).fixedSize()
                }
                Slider(value: width, in: 0...1).frame(width: 90)
                    .accessibilityLabel("Narrowness").help("Further right is narrower")
                    .opacity(isShelf ? 0 : 1).disabled(isShelf)
            }
        }
        .labelsHidden().controlSize(.small)
    }

    private func point(_ index: Int, in size: CGSize) -> some View {
        Circle().fill(index == chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.background))
            .overlay { Circle().strokeBorder(.tint, lineWidth: 2) }
            .overlay {
                Text("\(index + 1)").font(.caption2.weight(.semibold))
                    .foregroundStyle(index == chosen ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            }
            .frame(width: 18, height: 18)
            // easier to catch than it looks
            .padding(5).contentShape(Circle())
            .position(EQPlot.place(of: bands[index], in: size))
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)).onChanged {
                    chosen = index
                    // a click only chooses it
                    guard $0.translation != .zero else { return }
                    EQPlot.move(&bands[index], to: $0.location, in: size)
                }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { bands[index].gain = 0 })
            .help("Drag it, or double-click for 0 dB")
            .accessibilityHidden(true)
            .zIndex(index == chosen ? 1 : 0)
    }

    private func shape(_ index: Int) -> Binding<Bool> {
        Binding(
            get: { bands[index].isBell },
            set: { isBell in
                guard isBell != bands[index].isBell else { return }
                var band = bands[index]
                (band.isBell, band.q) = (isBell, isBell ? 1 : 0.7)
                bands[index] = band
            })
    }

    /// Even steps along the slider are even steps in width.
    private var width: Binding<Double> {
        let range = OutputSetup.widths
        let span = log(range.upperBound / range.lowerBound)
        return Binding(
            get: { log(bands[chosen].q / range.lowerBound) / span },
            set: { bands[chosen].q = range.lowerBound * exp($0 * span) })
    }

    private func number(
        _ name: String, _ value: Binding<Double>, in range: ClosedRange<Double>, places: Int, unit: String
    ) -> some View {
        HStack(spacing: 4) {
            TextField(
                name,
                value: Binding(
                    get: { value.wrappedValue },
                    set: { value.wrappedValue = min(max(range.lowerBound, $0), range.upperBound) }),
                format: .number.precision(.fractionLength(places)).grouping(.never)
            )
            .multilineTextAlignment(.trailing).monospacedDigit().frame(width: 58)
            Text(unit).foregroundStyle(.secondary)
        }
    }
}

/// Where frequencies and gains are on the curve.
enum EQPlot {
    /// Past what a point can be, so one at the end of its travel is all in sight.
    static let most = 21.0

    static func x(_ hertz: Double, in size: CGSize) -> Double { log(hertz / 20) / log(1_000) * size.width }
    static func y(_ gain: Double, in size: CGSize) -> Double { size.height * (0.5 - gain / most / 2) }
    static func hertz(_ x: Double, in size: CGSize) -> Double { 20 * pow(1_000, x / max(1, size.width)) }

    static func place(of band: OutputSetup.Band, in size: CGSize) -> CGPoint {
        CGPoint(x: x(band.frequency, in: size), y: y(band.gain, in: size))
    }

    /// Near 0 dB it's 0 dB.
    static func move(_ band: inout OutputSetup.Band, to place: CGPoint, in size: CGSize) {
        let (frequencies, gains) = (OutputSetup.frequencies, OutputSetup.gains)
        var moved = band
        moved.frequency = min(max(frequencies.lowerBound, hertz(place.x, in: size)), frequencies.upperBound)
        let gain = (0.5 - place.y / max(1, size.height)) * 2 * most
        moved.gain = abs(gain) < 0.4 ? 0 : min(max(gains.lowerBound, gain), gains.upperBound)
        band = moved
    }
}

/// What the EQ does to each frequency.
private struct EQCurve: View {
    let bands: [OutputSetup.Band]
    let sampleRate: Int

    var body: some View {
        Canvas { context, size in
            for hertz in [100.0, 1_000, 10_000] {
                let x = EQPlot.x(hertz, in: size)
                var line = Path()
                line.move(to: CGPoint(x: x, y: 0))
                line.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(line, with: .style(.quaternary))
                let name = hertz < 1_000 ? "\(Int(hertz)) Hz" : "\(Int(hertz / 1_000)) kHz"
                context.draw(
                    Text(name).font(.caption2).foregroundStyle(.secondary),
                    at: CGPoint(x: x + 3, y: size.height), anchor: .bottomLeading)
            }
            for gain in [-12.0, 0, 12] {
                let y = EQPlot.y(gain, in: size)
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: gain == 0 ? .style(.tertiary) : .style(.quaternary))
                guard gain != 0 else { continue }
                context.draw(
                    Text(gain > 0 ? "+12 dB" : "-12 dB").font(.caption2).foregroundStyle(.secondary),
                    at: CGPoint(x: 0, y: y - 1), anchor: .bottomLeading)
            }
            var curve = Path()
            for step in stride(from: 0.0, through: size.width, by: 2) {
                let hertz = EQPlot.hertz(step, in: size)
                let gain = bands.enumerated().reduce(0.0) {
                    $0 + $1.element.response(at: hertz, index: $1.offset, sampleRate: sampleRate)
                }
                let point = CGPoint(x: step, y: EQPlot.y(gain, in: size))
                if step == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
            }
            context.clip(to: Path(CGRect(origin: .zero, size: size)))
            context.stroke(curve, with: .style(.tint), lineWidth: 2)
        }
        .accessibilityHidden(true)
    }
}
