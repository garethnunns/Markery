import MarkeryEngine
import MarkeryModel
import SwiftUI

/// The song's timecode, and where it's sent.
struct TimecodePanel: View {
    let document: Document
    @Bindable var out: TimecodeOut
    @Bindable var incoming = TimecodeIn.shared
    @State private var start = ""
    @State private var address = ""
    @State private var ports: [String] = []
    @FocusState private var isTyping: Bool

    var body: some View {
        Form {
            Section(document.song?[.name] ?? "Song") {
                TextField("Starts at", text: $start).font(.body.monospacedDigit()).focused($isTyping)
                    .foregroundStyle(canUse ? Color.primary : Color(hex: Colours.warning))
                    .onSubmit(finish).onChange(of: isTyping) { if !isTyping { finish() } }
                if let ltc = document.ltcStart, ltc != document.startTimecode {
                    if ltc.rate == document.frameRate {
                        Button("Use \(ltc.description) from Its LTC") {
                            document.setStartTimecode(ltc.description)
                            start = document.startTimecode.description
                        }
                    } else {
                        Text("Its LTC starts at \(ltc.description), at \(ltc.rate.name) fps.").foregroundStyle(
                            .secondary)
                    }
                }
                Picker(
                    "Frame rate, for all songs",
                    selection: Binding(get: { document.frameRate }, set: { document.setFrameRate($0) })
                ) {
                    ForEach(TimecodeRate.allCases, id: \.self) { Text($0.name).tag($0) }
                }
            }
            .disabled(!document.canEdit || document.song == nil)

            Section("Follow") {
                Picker("Timecode from", selection: $incoming.kind) {
                    ForEach(TimecodeIn.Kind.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                if incoming.kind == .ltc { inputs }
                if let problem = incoming.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                } else if incoming.kind != .off {
                    LabeledContent("Coming in", value: incoming.heard ?? "Nothing yet").monospacedDigit()
                    Text("It plays the song that has that time.").font(.callout).foregroundStyle(.secondary)
                }
            }

            Section("Send from this Mac") {
                Picker("LTC", selection: $out.ltcOutput) {
                    Text("Off").tag(Int?.none)
                    ForEach(0..<max(outputs, (out.ltcOutput ?? -1) + 1), id: \.self) { output in
                        Text(output < outputs ? "Output \(output + 1)" : "Output \(output + 1) (not there)")
                            .tag(Int?.some(output))
                    }
                }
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
                    ForEach(Set(ports).union(out.settings.ports).sorted(), id: \.self) { port in
                        Toggle(
                            ports.contains(port) ? port : "\(port) (not connected)",
                            isOn: Binding(
                                get: { out.settings.ports.contains(port) },
                                set: { isOn in
                                    if isOn { out.settings.ports.insert(port) } else { out.settings.ports.remove(port) }
                                }))
                    }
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
        .formStyle(.grouped).frame(width: 380).fixedSize(horizontal: false, vertical: true)
        .onAppear {
            start = document.startTimecode.description
            address = out.settings.address
        }
        .onDisappear {
            finish()
            out.settings.address = address.trimmingCharacters(in: .whitespaces)
        }
        .onChange(of: document.startTimecode) { start = document.startTimecode.description }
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

    private var outputs: Int { document.transport.device?.outputs ?? 0 }
    private var canUse: Bool { Timecode(start.trimmingCharacters(in: .whitespaces), rate: document.frameRate) != nil }
    private func pair(_ output: Int) -> String { "\(output / 2 * 2 + 1)-\(output / 2 * 2 + 2)" }

    private func finish() {
        guard document.canEdit, start != document.startTimecode.description else { return }
        if !document.setStartTimecode(start) { start = document.startTimecode.description }
    }
}
