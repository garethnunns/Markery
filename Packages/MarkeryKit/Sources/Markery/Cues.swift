import MarkeryEngine
import MarkeryModel
import SwiftUI

/// What's sent to other programs as a track plays.
extension Document {
    /// What the sections send, unless one has its own.
    var sectionsSend: String { project.all(.project).first?[.sends] ?? "" }

    /// The track's, in order of time. A section goes before a marker in the same
    /// place.
    var timedCues: [TimedCue] {
        let lanes = Dictionary(lanes.map { ($0.id, $0) }) { first, _ in first }
        // there are only ever a few that differ
        var read: [String: CueMessage?] = [:]
        func message(_ own: String?, _ shared: String?) -> CueMessage? {
            guard let text = own ?? shared, !text.isEmpty else { return nil }
            if let known = read[text] { return known }
            let message = CueMessage(text)
            read[text] = .some(message)
            return message
        }
        let shared = sectionsSend
        let cues =
            sections.compactMap { section in
                message(section.item[.sends], shared)?.ready(number: section.number, name: section.name)
                    .map { TimedCue(seconds: section.time.seconds, message: $0) }
            }
            + played.compactMap { marker in
                message(marker.item[.sends], lanes[marker.lane]?.item[.sends])?
                    .ready(number: marker.item[.number], name: marker.name)
                    .map { TimedCue(seconds: marker.time.seconds, length: marker.length, message: $0) }
            }
        return (cues + lanes.values.filter(\.isCurve).sorted { $0.id < $1.id }.flatMap(timedCurve)).enumerated().sorted
        { ($0.element.seconds, $0.offset) < ($1.element.seconds, $1.offset) }
        .map(\.element)
    }

    /// A curve a step at a time: when it has changed, but no more than 40 times
    /// a second, and 4 times a second while it hasn't, so that what follows it is
    /// soon right wherever it's played from.
    private func timedCurve(_ lane: Lane) -> [TimedCue] {
        guard let text = lane.item[.sends], let points = curves[lane.id]?.map(\.point), !points.isEmpty else {
            curveCues[lane.id] = nil
            return []
        }
        let key = CurveCues.Key(text: text, name: lane.name, points: points, length: length)
        if let known = curveCues[lane.id], known.key == key { return known.cues }
        var cues: [TimedCue] = []
        if let message = CueMessage(text) {
            let curve = Curve(points)
            var made: [Int: CueMessage.Ready] = [:]
            var (last, sent) = (-1, 0)
            for place in 0...Int(max(length, points.last!.time.seconds) * 40) {
                let seconds = Double(place) / 40
                let step = Int((curve.value(at: seconds)! * Double(message.steps)).rounded())
                guard step != last || place - sent >= 10 else { continue }
                guard
                    let ready = made[step]
                        ?? message.ready(number: nil, name: lane.name, value: Double(step) / Double(message.steps))
                else { break }
                made[step] = ready
                cues.append(TimedCue(seconds: seconds, message: ready))
                (last, sent) = (step, place)
            }
        }
        curveCues[lane.id] = CurveCues(key: key, cues: cues)
        return cues
    }

    /// Those in this track that need a cue number, or one that MIDI can send,
    /// and so aren't sent.
    func unsent(in lane: Lane, sending text: String) -> Int {
        markers.count { marker in
            guard marker.lane == lane.id, let message = CueMessage(marker.item[.sends] ?? text) else { return false }
            return message.ready(number: marker.item[.number], name: marker.name) == nil
        }
    }

    /// What the lanes send, by their ids, and the sections, all in one step.
    func setSends(_ sends: [String: String], sections: String) {
        let tidy = { (text: String) in text.isEmpty ? nil : text }
        var changes = lanes.compactMap { lane in
            sends[lane.id].flatMap { text in
                text == lane.item[.sends] ?? "" ? nil : Change(lane.id).setting(.sends, tidy(text))
            }
        }
        if sections != sectionsSend, let id = project.all(.project).first?.id {
            changes.append(Change(id).setting(.sends, tidy(sections)))
        }
        if !changes.isEmpty { edit("Change MIDI and OSC cues", changes) }
    }
}

/// What a curve sends, kept so that it's only worked out again once it changes.
struct CurveCues {
    struct Key: Equatable {
        var text: String
        var name: String
        var points: [CurvePoint]
        var length: Double
    }
    var key: Key
    var cues: [TimedCue]
}

extension CueMessage.Kind {
    var name: String {
        switch self {
        case .note: "MIDI Note"
        case .control: "MIDI Control Change"
        case .program: "MIDI Program Change"
        case .osc: "OSC"
        }
    }
    /// What each of its numbers is.
    fileprivate var parts: [String] {
        switch self {
        case .note: ["Channel", "Note", "Velocity"]
        case .control: ["Channel", "Controller", "Value"]
        case .program: ["Channel", "Program"]
        case .osc: []
        }
    }
}

/// Changes a message as it's written in the project. While it's half typed it
/// isn't one yet.
struct CueEditor: View {
    let title: String
    let none: String
    var isCurve = false
    @Binding var text: String
    var test: (canSend: Bool, send: () -> Void)?

    private var kind: CueMessage.Kind? {
        CueMessage.Kind(rawValue: String(text.prefix { $0 != " " }))
    }

    var body: some View {
        Picker(
            title,
            selection: Binding(
                get: { kind }, set: { if $0 != kind { text = $0.map { isCurve ? $0.curveExample : $0.example } ?? "" } }
            )
        ) {
            Text(none).tag(CueMessage.Kind?.none)
            ForEach(isCurve ? [.control, .osc] : CueMessage.Kind.allCases, id: \.self) {
                Text($0.name).tag(CueMessage.Kind?.some($0))
            }
        }
        if let kind {
            HStack(spacing: 6) {
                if kind == .osc {
                    TextField(
                        "Message", text: part(nil),
                        prompt: Text(verbatim: isCurve ? "/fader/1 {value}" : "/cue/{number}/start"))
                } else {
                    ForEach(Array(kind.parts.enumerated()), id: \.offset) { place, name in
                        Text(name).font(.callout).foregroundStyle(.secondary).fixedSize()
                        TextField(name, text: part(place)).frame(minWidth: 34, maxWidth: 70)
                    }
                }
                if let test {
                    Spacer(minLength: 0)
                    Button("Send Now", action: test.send).controlSize(.small).disabled(!test.canSend)
                        .help("Try it, as the first one in this track")
                }
            }
            .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.leading)
            .foregroundStyle(CueMessage(text) == nil ? Color(hex: Colours.warning) : Color.primary)
        }
    }

    /// One of its numbers, or all that's after its kind.
    private func part(_ place: Int?) -> Binding<String> {
        Binding {
            let words = text.components(separatedBy: " ").dropFirst()
            guard let place else { return words.joined(separator: " ") }
            return place < words.count ? words[words.startIndex + place] : ""
        } set: { typed in
            guard let kind else { return }
            guard let place else {
                text = "\(kind.rawValue) \(typed)"
                return
            }
            var words = Array(text.components(separatedBy: " ").dropFirst())
            while words.count < kind.parts.count { words.append("") }
            words[place] = typed.replacing(" ", with: "")
            text = ([kind.rawValue] + words).joined(separator: " ")
        }
    }
}

/// What each lane sends, and where this Mac sends it.
struct CueSheet: View {
    let document: Document
    @Bindable var out = TimecodeOut.shared
    @State private var lanes: [String: String] = [:]
    @State private var sections = ""
    @State private var addresses = ""
    @State private var ports: [String] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("MIDI and OSC Cues").font(.title2.bold()).padding([.horizontal, .top], 20)
            Form {
                Section("Send from this Mac") {
                    Toggle("MIDI", isOn: $out.settings.sendsMIDICues)
                    if out.settings.sendsMIDICues {
                        Text("Other apps on this Mac can listen to Markery Cues.").font(.callout)
                            .foregroundStyle(.secondary)
                        MIDIPortToggles(ports: ports, chosen: $out.settings.cuePorts)
                    }
                    Toggle("OSC", isOn: $out.settings.sendsOSC)
                    if out.settings.sendsOSC {
                        TextField("Send to", text: $addresses, prompt: Text(verbatim: "192.168.1.20:53000"))
                            .onSubmit(useAddresses)
                            .help("Put commas between addresses")
                    }
                    if let problem = out.cueProblem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                    }
                }

                Section {
                    row(
                        "Sections", $sections, number: document.sections.first?.number,
                        name: document.sections.first?.name)
                    ForEach(document.lanes) { lane in
                        let first = document.markers.first { $0.lane == lane.id }
                        let sends = Binding(get: { lanes[lane.id] ?? "" }, set: { lanes[lane.id] = $0 })
                        row(lane.name, sends, number: first?.item[.number], name: first?.name, curve: lane)
                        let unsent = document.unsent(in: lane, sending: sends.wrappedValue)
                        if lane.isCurve {
                            if let message = CueMessage(sends.wrappedValue), !message.follows {
                                Label(
                                    "Put {value} where the curve goes, with no cue number, or it isn't sent.",
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .symbolRenderingMode(.multicolor).font(.callout)
                            }
                        } else if unsent > 0 {
                            Label(
                                unsent == 1
                                    ? "1 marker has no cue number it can use, so it isn't sent."
                                    : "\(unsent) markers have no cue number they can use, so they aren't sent.",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .symbolRenderingMode(.multicolor).font(.callout)
                        }
                    }
                } header: {
                    Text("What's sent, in all tracks")
                } footer: {
                    Text(
                        "Sent as the playhead reaches each one. {number} is its cue number, and {name} its name. A curve is sent as it changes, and {value} is how far up it is: 0 to 100 in OSC, 0 to 127 in MIDI. Edit a marker or section to have it send something else."
                    )
                    .font(.callout).foregroundStyle(.secondary)
                }
                .disabled(!document.canEdit)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    useAddresses()
                    document.setSends(lanes, sections: sections)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(!canSave)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 500, height: 560)
        .onAppear {
            lanes = Dictionary(document.lanes.map { ($0.id, $0.item[.sends] ?? "") }) { first, _ in first }
            sections = document.sectionsSend
            addresses = out.settings.oscAddresses
        }
        .task {
            while !Task.isCancelled {
                ports = MIDIPorts.names
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var canSave: Bool {
        document.canEdit && ([sections] + lanes.values).allSatisfy { $0.isEmpty || CueMessage($0) != nil }
    }

    private func row(_ title: String, _ text: Binding<String>, number: String?, name: String?, curve: Lane? = nil)
        -> some View
    {
        // As the first of them would be, or cue 1 if there are none. A curve's is
        // as it is at the playhead.
        let isCurve = curve?.isCurve == true
        let points = curve.flatMap { document.curves[$0.id] }?.map(\.point) ?? []
        let value = isCurve ? Curve(points).value(at: document.transport.position) ?? 1 : nil
        let message = CueMessage(text.wrappedValue)
        let ready = message?.ready(number: isCurve ? nil : number ?? "1", name: name ?? title, value: value)
        return CueEditor(
            title: title, none: "Nothing", isCurve: isCurve, text: text,
            test: (
                ready != nil && isOn(ready),
                {
                    useAddresses()
                    if let ready { out.test(ready) }
                }
            ))
    }

    private func isOn(_ message: CueMessage.Ready?) -> Bool {
        if case .osc = message { out.settings.sendsOSC } else { out.settings.sendsMIDICues }
    }

    private func useAddresses() { out.settings.oscAddresses = addresses.trimmingCharacters(in: .whitespaces) }
}

/// Which MIDI devices something goes to, with any that are chosen and not
/// there.
struct MIDIPortToggles: View {
    let ports: [String]
    @Binding var chosen: Set<String>

    var body: some View {
        ForEach(Set(ports).union(chosen).sorted(), id: \.self) { port in
            Toggle(
                ports.contains(port) ? port : "\(port) (not connected)",
                isOn: Binding(
                    get: { chosen.contains(port) },
                    set: { isOn in if isOn { chosen.insert(port) } else { chosen.remove(port) } }))
        }
    }
}
