import MarkeryEngine
import MarkeryModel
import SwiftUI

/// The track's timecode, and where it's sent.
struct TimecodePanel: View {
    let document: Document
    @Bindable var out: TimecodeOut
    @Bindable var incoming = TimecodeIn.shared
    @State private var address = ""
    @State private var ports: [String] = []

    var body: some View {
        Form {
            Section(document.track?[.name] ?? "Track") {
                StartTimecode(document: document, track: document.track?.id).id(document.track?.id)
                Picker(
                    "Frame rate, for all tracks",
                    selection: Binding(get: { document.frameRate }, set: { document.setFrameRate($0) })
                ) {
                    ForEach(TimecodeRate.allCases, id: \.self) { Text($0.name).tag($0) }
                }
            }
            .disabled(!document.canEdit || document.track == nil)

            Section("Follow") {
                Picker("Timecode from", selection: $incoming.kind) {
                    ForEach(TimecodeIn.Kind.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                if incoming.kind == .ltc { inputs }
                if let problem = incoming.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                } else if incoming.kind != .off {
                    LabeledContent("Coming in", value: incoming.heard ?? "Nothing yet").monospacedDigit()
                    Text("It plays the track that has that time.").font(.callout).foregroundStyle(.secondary)
                }
            }

            Section("Send from this Mac") {
                LTCPicker(transport: document.transport, out: out)
                if let output = out.ltcOutput {
                    LabeledContent("Level") {
                        Slider(
                            value: Binding(
                                get: { Fader.travel(for: out.ltcLevel) },
                                // full scale and no more, or it clips
                                set: { out.ltcLevel = min(1, Fader.gain(at: $0)) }), in: 0...Fader.travel(for: 1))
                        Text("\(Fader.text(out.ltcLevel)) dB").monospacedDigit().frame(width: 60, alignment: .trailing)
                    }
                    Text(
                        "Nothing else plays on output \(output + 1). Stems on \(pair(output)) play in mono on the other one."
                    )
                    .font(.callout).foregroundStyle(.secondary)
                }
                Toggle("MTC", isOn: $out.settings.sendsMTC).disabled(incoming.kind == .mtc)
                if out.settings.sendsMTC {
                    Text("Other apps on this Mac can listen to Markery Timecode.").font(.callout)
                        .foregroundStyle(.secondary)
                    MIDIPortToggles(ports: ports, chosen: $out.settings.ports)
                }
                Toggle("Art-Net", isOn: $out.settings.sendsArtNet).disabled(incoming.kind == .artNet)
                if out.settings.sendsArtNet {
                    TextField("Send to", text: $address, prompt: Text("All networks"))
                        .onSubmit { out.settings.address = address.trimmingCharacters(in: .whitespaces) }
                }
                if let problem = out.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                }
            }
        }
        .formStyle(.grouped).frame(width: 380).scrollsPastScreen()
        .onAppear {
            address = out.settings.address
        }
        .onDisappear {
            out.settings.address = address.trimmingCharacters(in: .whitespaces)
        }
        .task {
            // things are plugged in while it's open
            while !Task.isCancelled {
                ports = MIDIPorts.names
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    @ViewBuilder private var inputs: some View {
        Picker("Device", selection: $incoming.device) {
            Text("None").tag(String?.none)
            ForEach(incoming.devices) { Text($0.name).tag(String?.some($0.name)) }
            if let device = incoming.device, !incoming.devices.contains(where: { $0.name == device }) {
                Text("\(device) (not connected)").tag(String?.some(device))
            }
        }
        if let device = incoming.devices.first(where: { $0.name == incoming.device }), device.inputs > 1 {
            Picker("Input", selection: $incoming.input) {
                ForEach(0..<device.inputs, id: \.self) { Text("\($0 + 1)").tag($0) }
            }
        }
    }

    private func pair(_ output: Int) -> String { "\(output / 2 * 2 + 1)-\(output / 2 * 2 + 2)" }
}

/// The timecode the track starts at. It's in the inspector as well.
struct StartTimecode: View {
    let document: Document
    /// The track it was made for.
    let track: String?
    @State private var start = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        TextField("Starts at", text: $start).font(.body.monospacedDigit()).focused($isTyping)
            .foregroundStyle(canUse ? Color.primary : Color(hex: Colours.warning))
            .onSubmit(finish).onChange(of: isTyping) { if !isTyping { finish() } }
            .onChange(of: document.startTimecode, initial: true) { start = document.startTimecode.description }
            .onDisappear(perform: finish)
        if let ltc = document.ltcStart, ltc != document.startTimecode {
            if ltc.rate == document.frameRate {
                Button("Use \(ltc.description) from Its LTC") { document.setStartTimecode(ltc.description) }
            } else {
                Text("Its LTC starts at \(ltc.description), at \(ltc.rate.name) fps.").foregroundStyle(.secondary)
            }
        }
    }

    private var canUse: Bool { Timecode(start.trimmingCharacters(in: .whitespaces), rate: document.frameRate) != nil }

    private func finish() {
        // by now another track may be on screen
        guard document.track?.id == track, document.canEdit, start != document.startTimecode.description else { return }
        if !document.setStartTimecode(start) { start = document.startTimecode.description }
    }
}

/// Which output LTC is on, of any device.
private struct LTCPicker: View {
    let transport: Transport
    let out: TimecodeOut

    private struct Place: Hashable {
        var device: String?
        var output: Int
    }

    var body: some View {
        let now = out.ltcOutput.map { Place(device: out.ltcDevice, output: $0) }
        let main = transport.device
        let others = transport.devices.filter { $0.name != main?.name }
        let isThere = now.map { now in
            (now.device.map { name in transport.devices.first { $0.name == name } } ?? main)
                .map { now.output < $0.outputs } ?? false
        }
        Picker(
            "LTC",
            selection: Binding(
                get: { now },
                set: { place in
                    if out.ltcDevice != place?.device { out.ltcDevice = place?.device }
                    out.ltcOutput = place?.output
                })
        ) {
            Text("Off").tag(Place?.none)
            if let main { outputs(of: main, as: nil) }
            ForEach(others) { device in outputs(of: device, as: device.name) }
            // the main one by its own name, or one that's gone
            if let now, isThere == false || now.device == main?.name {
                Text("\(now.device.map { "\($0) " } ?? "")\(now.output + 1)\(isThere == false ? " (not there)" : "")")
                    .tag(Place?.some(now))
            }
        }
    }

    private func outputs(of device: AudioDevice, as name: String?) -> some View {
        Section(device.name) {
            ForEach(0..<device.outputs, id: \.self) { output in
                Text(name == nil ? "Output \(output + 1)" : "\(device.name) \(output + 1)")
                    .tag(Place?.some(Place(device: name, output: output)))
            }
        }
    }
}
