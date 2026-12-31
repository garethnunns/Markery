import AppKit
import MarkeryModel
import SwiftUI

/// The details of the stems that are chosen, or of the track if none are, to
/// look at and change.
struct StemPanel: View {
    let document: Document

    var body: some View {
        let stems = document.stems.filter { document.chosenStems.contains($0.id) }
        if document.track == nil {
            ContentUnavailableView("No Track", systemImage: "slider.horizontal.3")
        } else if stems.isEmpty {
            Form { track }.formStyle(.grouped)
        } else {
            Form {
                Section(stems.count == 1 ? "Stem" : "\(stems.count) Stems") {
                    if stems.count == 1 { NameField(document: document, stem: stems[0]).id(stems[0].id) }
                    type(of: stems)
                    HStack {
                        Spacer()
                        TypeButtons(document: document, stems: stems)
                    }
                    .controlSize(.small)
                    colour(of: stems)
                    Level(document: document, stems: stems)
                    if stems.contains(where: { !$0.isTimecode && $0.clip != nil }) {
                        Trim(document: document, stems: stems.filter { !$0.isTimecode && $0.clip != nil })
                    }
                    outputs(of: stems)
                    side(of: stems)
                }
                .disabled(!document.canEdit)
                if stems.count == 1 {
                    if !stems[0].isTimecode {
                        Section {
                            Button("Split into Stems…") { document.splitAsked = stems[0] }
                                .disabled(!document.canSplit(stems[0]))
                        }
                    }
                    Section("In the Track") { StemPlace(document: document, stem: stems[0]).id(stems[0].id) }
                        .disabled(!document.canEdit)
                    file(of: stems[0])
                }
                track
            }
            .formStyle(.grouped)
        }
    }

    @ViewBuilder private var track: some View {
        if let track = document.track {
            Section("Track") {
                TrackText(name: "Name", saved: track[.name] ?? "") { document.rename(track, to: $0) }
                TrackText(name: "Artist", saved: track[.artist] ?? "") { document.setArtist($0, of: track) }
                StartTimecode(document: document, track: track.id)
                if document.tempo.points.count > 1 {
                    LabeledContent("BPM", value: "Changes, \(document.tempo.points.count) tempos")
                } else {
                    TrackText(name: "BPM", saved: document.tempo.points.first.map { $0.bpm.formatted() } ?? "") {
                        if let bpm = TempoDetails.tempo($0) { document.setOnlyTempo(bpm) }
                    }
                }
                LabeledContent("Key") { KeyMenu(document: document) }
                LabeledContent("Length", value: clock(document.transport.length, places: 1))
            }
            .id(track.id)
            .disabled(!document.canEdit)
        }
    }

    /// What they all have, or nil if they differ.
    private func shared<T: Equatable>(_ values: [T]) -> T? {
        values.dropFirst().allSatisfy { $0 == values[0] } ? values.first : nil
    }

    private func type(of stems: [Document.Stem]) -> some View {
        let now: String? = shared(stems.map { $0.type?.id ?? "" })
        return Picker(
            "Stem",
            selection: Binding<String?>(
                get: { now },
                set: { chosen in document.setType(document.stemTypes.first { $0.id == chosen }, of: stems) })
        ) {
            if now == nil { Text("Mixed").tag(String?.none) }
            Text("None").tag(String?.some(""))
            ForEach(document.stemTypes, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
        }
    }

    private func colour(of stems: [Document.Stem]) -> some View {
        let now: String? = shared(stems.map(\.colour))
        let types = Set(stems.compactMap { $0.type?[.name] }).sorted()
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Colour")
                Spacer()
                ForEach(Colours.lanes, id: \.1) { name, colour in
                    Button {
                        document.setColour(colour, of: stems)
                    } label: {
                        Circle().fill(Color(hex: colour)).frame(width: 16, height: 16)
                            .overlay { if now == colour { Circle().stroke(.primary, lineWidth: 2).padding(-2) } }
                    }
                    .buttonStyle(.plain).help(name).accessibilityLabel(name)
                    .accessibilityAddTraits(now == colour ? .isSelected : [])
                }
            }
            if !types.isEmpty {
                Text("For \(types.formatted(.list(type: .and))) in all tracks").font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func outputs(of stems: [Document.Stem]) -> some View {
        let there = max(2, document.transport.device?.outputs ?? 2)
        // -1 is wherever its type goes
        let now: Int? = shared(stems.map { $0.output ?? -1 })
        let usual = Set(stems.map(document.usualOutput))
        return Picker(
            "Output",
            selection: Binding<Int?>(
                get: { now },
                set: { first in
                    guard let first else { return }
                    document.set(.output, first < 0 ? nil : String(first + 1), of: stems, "Change output of")
                })
        ) {
            if now == nil { Text("Mixed").tag(Int?.none) }
            Text(usual.count == 1 ? usual.first! : "Where they usually go").tag(Int?.some(-1))
            Divider()
            ForEach(Array(stride(from: 0, to: there, by: 2)), id: \.self) { first in
                Text(Outputs.shared.title(first / 2, of: document.transport.device)).tag(Int?.some(first))
            }
            if let now, now >= 0, now >= there || now % 2 != 0 {
                Text("\(now + 1)-\(now + 2)\(now >= there ? " (not connected)" : "")").tag(Int?.some(now))
            }
        }
    }

    /// For the two halves of a mix, recorded to a file each.
    private func side(of stems: [Document.Stem]) -> some View {
        let now: String? = shared(stems.map { $0.item[.side]?.rawValue ?? "" })
        return Picker(
            "Side",
            selection: Binding<String?>(
                get: { now },
                set: { document.set(.side, $0.flatMap(MediaPart.Side.init), of: stems, "Change side of") })
        ) {
            if now == nil { Text("Mixed").tag(String?.none) }
            Text("Both").tag(String?.some(""))
            Text("Left Only").tag(String?.some("left"))
            Text("Right Only").tag(String?.some("right"))
        }
    }

    @ViewBuilder private func file(of stem: Document.Stem) -> some View {
        Section("File") {
            if let media = stem.media {
                LabeledContent("Name", value: media[.name] ?? "Unknown")
                if let length = media[.length] { LabeledContent("Length", value: clock(length.seconds, places: 1)) }
                if let rate = media[.sampleRate] {
                    LabeledContent("Sample rate", value: "\((Double(rate) / 1000).formatted()) kHz")
                }
                if let channels = media[.channels] {
                    LabeledContent(
                        "Channels", value: channels == 1 ? "Mono" : channels == 2 ? "Stereo" : String(channels))
                }
                if let size = media[.size] {
                    LabeledContent("Size", value: Int64(size).formatted(.byteCount(style: .file)))
                }
                LabeledContent("Kept", value: media[.sha256] == nil ? "Linked, where it is" : "In the project")
            }
            switch stem.state {
            case .found(let url):
                if stem.media?[.sha256] == nil {
                    LabeledContent("Folder") {
                        Text(url.deletingLastPathComponent().path).lineLimit(3).truncationMode(.head)
                            .textSelection(.enabled)
                    }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            case .missing: Label("The file is missing", systemImage: "exclamationmark.triangle")
            case .changed:
                Label("The file has changed since it was added", systemImage: "exclamationmark.triangle")
            }
        }
    }
}

/// Where a stem's file starts in its track, and which of its channels it plays.
private struct StemPlace: View {
    let document: Document
    let stem: Document.Stem
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    private var place: Double { stem.start - (stem.clip?[.mediaStart]?.seconds ?? 0) }
    private static func text(_ seconds: Double) -> String {
        (seconds < 0 ? "-" : "") + Markery.text(Ticks(seconds: abs(seconds)))
    }

    var body: some View {
        TextField("Starts at", text: $draft).focused($isFocused)
            .help("Where its file starts. Put a minus for before the track does.")
            .onSubmit { isFocused = false }
            .onChange(of: isFocused) { if !isFocused { finish() } }
            .onChange(of: place, initial: true) { draft = Self.text(place) }
        if let count = stem.media?[.channels], count > 1 {
            Picker(
                "Channels",
                selection: Binding<Choice>(
                    get: { Choice(channels: stem.channels ?? [], isMono: stem.isMono) },
                    set: { chosen in
                        guard let clip = stem.clip else { return }
                        document.edit(
                            "Change channels of \(stem.name)",
                            [
                                Change(clip.id)
                                    .setting(.fileChannels, chosen.channels.isEmpty ? nil : chosen.channels)
                                    .setting(.mono, chosen.isMono ? true : nil)
                            ])
                    })
            ) {
                ForEach(choices(of: count), id: \.choice) { Text($0.name).tag($0.choice) }
            }
            if document.canSplitChannels(stem) {
                Button("Split Channels") { Task { await document.splitChannels(of: stem) } }
                    .help("A stem for each, or for the timecode and the sound")
            }
        }
    }

    private struct Choice: Hashable {
        var channels: [Int]
        var isMono = false
    }

    private func choices(of count: Int) -> [(name: String, choice: Choice)] {
        var all: [(name: String, choice: Choice)] = [
            (count == 2 ? "Stereo" : "1 and 2", Choice(channels: [])),
            (count == 2 ? "Stereo, swapped" : "2 and 1", Choice(channels: [2, 1])),
            (count == 2 ? "Mono, both mixed" : "1 and 2, mixed", Choice(channels: [], isMono: true)),
        ]
        all += stride(from: 3, to: count, by: 2).map { ("\($0) and \($0 + 1)", Choice(channels: [$0, $0 + 1])) }
        all += (1...count).map {
            (count > 2 ? "Only \($0)" : $0 == 1 ? "Only 1, the left" : "Only 2, the right", Choice(channels: [$0]))
        }
        // one that's come from another program or an import
        let now = Choice(channels: stem.channels ?? [], isMono: stem.isMono)
        if !all.contains(where: { $0.choice == now }) {
            let name = now.channels.map(String.init).joined(separator: " and ")
            all.append((now.isMono ? name + ", mixed" : name, now))
        }
        return all
    }

    private func finish() {
        let isBefore = draft.hasPrefix("-")
        if draft != Self.text(place), let typed = moment(isBefore ? String(draft.dropFirst()) : draft) {
            document.place(stem, at: isBefore ? -typed.seconds : typed.seconds)
        }
        draft = Self.text(place)
    }
}

/// Something that's typed about the track, kept once it's finished.
private struct TrackText: View {
    let name: String
    let saved: String
    let save: (String) -> Void
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(name, text: $draft).focused($isFocused)
            .onSubmit { isFocused = false }
            .onChange(of: isFocused) {
                guard !isFocused else { return }
                if draft != saved { save(draft) }
                draft = saved
            }
            .onChange(of: saved, initial: true) { draft = saved }
    }
}

private struct NameField: View {
    let document: Document
    let stem: Document.Stem
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("Name", text: $draft).focused($isFocused)
            .onSubmit { isFocused = false }
            .onChange(of: isFocused) { if !isFocused { finish() } }
            .onChange(of: stem.name, initial: true) { draft = stem.name }
    }

    private func finish() {
        if draft != stem.name { document.rename(stem.item, to: draft) }
        // one that's empty isn't used
        if draft.trimmingCharacters(in: .whitespaces).isEmpty { draft = stem.name }
    }
}

/// How much louder the files are made, before their levels.
private struct Trim: View {
    let document: Document
    let stems: [Document.Stem]
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    private var now: String {
        let trims = Set(stems.map { Fader.text($0.trim) })
        return trims.count == 1 ? trims.first! : ""
    }

    var body: some View {
        LabeledContent("Trim") {
            TextField("Trim", text: $draft, prompt: Text("Mixed")).labelsHidden().focused($isFocused)
                .multilineTextAlignment(.trailing).monospacedDigit().frame(width: 60)
                .onSubmit { isFocused = false }
                .onChange(of: isFocused) { if !isFocused { finish() } }
                .onChange(of: now, initial: true) { draft = now }
            Text("dB")
            Button("Normalise") { document.normalise(stems) }.disabled(!document.canNormalise(stems))
                .help("Set the loudest moment to 0 dB")
        }
    }

    private func finish() {
        let text = draft.replacing("dB", with: "").trimmingCharacters(in: .whitespaces)
        if draft != now, let trim = try? Double(text, format: .number.locale(Locale(identifier: "en"))) {
            let range = Document.trims
            let gain = pow(10, min(max(trim, range.lowerBound), range.upperBound) / 20)
            document.setTrim(stems.map { _ in gain }, of: stems)
        }
        draft = now
    }
}

private struct Level: View {
    let document: Document
    let stems: [Document.Stem]
    @State private var moving: Double?

    var body: some View {
        LabeledContent("Level") {
            Slider(
                value: Binding(
                    get: { moving ?? Fader.travel(for: stems[0].gain) },
                    set: { place in
                        moving = place
                        for stem in stems { document.transport.setGain(Fader.gain(at: place), of: stem) }
                    }), in: 0...1
            ) { isMoving in
                guard !isMoving, let place = moving else { return }
                document.set(.gain, Fader.gain(at: place), of: stems, "Change level of")
                moving = nil
            }
            .labelsHidden().accessibilityLabel("Level")
            Text("\(Fader.text(moving.map(Fader.gain) ?? stems[0].gain)) dB").monospacedDigit()
                .frame(width: 64, alignment: .trailing)
        }
    }
}
