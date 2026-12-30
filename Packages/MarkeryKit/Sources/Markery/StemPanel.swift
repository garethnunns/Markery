import AppKit
import MarkeryModel
import SwiftUI

/// The details of the stems that are chosen, to look at and change.
struct StemPanel: View {
    let document: Document

    var body: some View {
        let stems = document.stems.filter { document.chosenStems.contains($0.id) }
        if stems.isEmpty {
            ContentUnavailableView(
                "No Stem Chosen", systemImage: "slider.horizontal.3",
                description: Text("Click a stem's name to see its details."))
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
                    outputs(of: stems)
                }
                .disabled(!document.canEdit)
                if stems.count == 1 {
                    if !stems[0].isTimecode {
                        Section {
                            Button("Split into Stems…") { document.splitAsked = stems[0] }
                                .disabled(!document.canSplit(stems[0]))
                        }
                    }
                    file(of: stems[0])
                }
            }
            .formStyle(.grouped)
        }
    }

    /// What they all have, or nil if they differ.
    private func shared<T: Equatable>(_ values: [T]) -> T? {
        values.dropFirst().allSatisfy { $0 == values[0] } ? values.first : nil
    }

    private func type(of stems: [Document.Stem]) -> some View {
        let now: String? = shared(stems.map { $0.type?.id ?? "" })
        return Picker(
            "Type",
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
                Text("For \(types.formatted(.list(type: .and))) in all songs").font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func outputs(of stems: [Document.Stem]) -> some View {
        let there = max(2, document.transport.device?.outputs ?? 2)
        let now: Int? = shared(stems.map(\.output))
        return Picker(
            "Output",
            selection: Binding<Int?>(
                get: { now },
                set: { first in
                    guard let first else { return }
                    document.set(.output, first == 0 ? nil : String(first + 1), of: stems, "Change output of")
                })
        ) {
            if now == nil { Text("Mixed").tag(Int?.none) }
            ForEach(Array(stride(from: 0, to: there, by: 2)), id: \.self) { first in
                Text(Outputs.shared.title(first / 2, of: document.transport.device)).tag(Int?.some(first))
            }
            if let now, now >= there || now % 2 != 0 {
                Text("\(now + 1)-\(now + 2)\(now >= there ? " (not connected)" : "")").tag(Int?.some(now))
            }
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
        if draft != stem.name { document.rename(stem.track, to: draft) }
        // one that's empty isn't used
        if draft.trimmingCharacters(in: .whitespaces).isEmpty { draft = stem.name }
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
