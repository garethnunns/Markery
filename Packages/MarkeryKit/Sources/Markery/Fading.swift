import MarkeryModel
import SwiftUI

extension Document {
    func fades(of marker: Marker) -> Fades {
        Fades(marker.item).over(lanes.first { $0.id == marker.lane }.map { Fades($0.item) } ?? Fades())
    }

    func setFades(_ fades: Fades, of lane: Lane) {
        guard fades != Fades(lane.item) else { return }
        edit("Change fades of \(lane.name)", [fades.setting(Change(lane.id))])
    }

    /// Those of the chosen markers.
    func setFades(_ fades: Fades) {
        let chosen = markers.filter { chosenMarkers.contains($0.id) && Fades($0.item) != fades }
        guard !chosen.isEmpty else { return }
        edit(
            chosen.count == 1 ? "Change fades" : "Change fades of \(chosen.count) markers",
            chosen.map { fades.setting(Change($0.id)) })
    }
}

/// How long a fade in and out take, and how they go.
struct FadeFields: View {
    @Binding var fades: Fades
    /// What a marker has if it doesn't say, or nil for a lane's own.
    var lane: Fades?
    /// How fast the song is there, to give a fade in beats.
    var bpm: Double?
    /// A section only comes in.
    var isSection = false

    var body: some View {
        FadeField(title: "Fade in", time: $fades.fadeIn, usual: lane?.fadeIn, bpm: bpm)
        if !isSection {
            FadeField(title: "Fade out", time: $fades.fadeOut, usual: lane?.fadeOut, bpm: bpm)
            Picker("Curve", selection: $fades.isLinear) {
                if let lane {
                    Text("Same as Lane (\(lane.isLinear == true ? "Linear" : "Eased"))").tag(Bool?.none)
                    Text("Eased").tag(Bool?.some(false))
                } else {
                    Text("Eased").tag(Bool?.none)
                }
                Text("Linear").tag(Bool?.some(true))
            }
        }
    }
}

private struct FadeField: View {
    let title: String
    @Binding var time: Ticks?
    let usual: Ticks?
    let bpm: Double?
    @State private var text: String

    init(title: String, time: Binding<Ticks?>, usual: Ticks?, bpm: Double?) {
        (self.title, self.usual, self.bpm) = (title, usual, bpm)
        _time = time
        _text = State(initialValue: time.wrappedValue.map(Self.text) ?? "")
    }

    static func text(_ time: Ticks) -> String {
        time.seconds.formatted(.number.precision(.fractionLength(0...3)).grouping(.never))
    }

    /// Seconds as they're typed. Nothing is nil, and what can't be read is too.
    static func read(_ text: String) -> Ticks? {
        let text = text.trimmingCharacters(in: .whitespaces).replacing(",", with: ".")
        guard let seconds = Double(text), (0...3600).contains(seconds) else { return nil }
        return Ticks(seconds: seconds)
    }

    private static let beats: [(name: String, count: Double)] = [
        ("¼ Beat", 0.25), ("½ Beat", 0.5), ("1 Beat", 1), ("2 Beats", 2), ("4 Beats", 4), ("8 Beats", 8),
    ]

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, text: $text, prompt: Text(usual.map(Self.text) ?? "0"))
                    .labelsHidden().frame(width: 64)
                    .foregroundStyle(
                        text.isEmpty || Self.read(text) != nil ? Color.primary : Color(hex: Colours.warning))
                Text("seconds").foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 0)
                if let bpm {
                    Menu("Beats") {
                        ForEach(Self.beats, id: \.count) { name, count in
                            Button(name) {
                                // exactly, rather than as it's written
                                let exact = Ticks(seconds: count * 60 / bpm)
                                text = Self.text(exact)
                                time = exact
                            }
                        }
                    }
                    .fixedSize()
                }
            }
        }
        .onChange(of: text) {
            if let time, Self.text(time) == text { return }
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                time = nil
            } else if let typed = Self.read(text) {
                time = typed
            }
        }
    }
}

/// The fades of a lane, or of some markers. They're kept when it closes.
struct FadesPopover: View {
    @State var fades: Fades
    var lane: Fades?
    var bpm: Double?
    let close: () -> Void
    let save: (Fades) -> Void
    @State private var isCancelled = false
    /// So that markers with different ones only change if these do.
    @State private var before: Fades?

    var body: some View {
        Form { FadeFields(fades: $fades, lane: lane, bpm: bpm) }
            .onSubmit(close)
            .onExitCommand {
                isCancelled = true
                close()
            }
            .padding().frame(width: 330)
            .onAppear { before = fades }
            .onDisappear { if !isCancelled, fades != before { save(fades) } }
    }
}
