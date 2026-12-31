import MarkeryModel
import SwiftUI

/// Fades that are being typed, to see on the timeline before they're kept.
struct TriedFades {
    enum Whose {
        case lane(String)
        case markers(Set<String>)
    }
    var whose: Whose
    var fades: OwnFades

    func own(_ lane: Lane) -> OwnFades? { if case .lane(lane.id) = whose { fades } else { nil } }
    func own(_ marker: Marker) -> OwnFades? {
        if case .markers(let ids) = whose, ids.contains(marker.id) { fades } else { nil }
    }
}

extension Document {
    func fades(of marker: Marker) -> Fades {
        OwnFades(marker.item).over(ownFades(ofLane: marker.lane)).at(tempo.bpm(at: marker.time.seconds))
    }

    func ownFades(ofLane id: String) -> OwnFades { lanes.first { $0.id == id }.map { OwnFades($0.item) } ?? OwnFades() }

    /// A fade that has been dragged to be this long, in beats. It snaps to as
    /// small a part of one as can be told apart, `least` being that in seconds,
    /// or to none of them without it.
    func fadeLength(_ time: Ticks, at place: Ticks, least: Double?) -> FadeLength {
        let bpm = tempo.bpm(at: place.seconds)
        let count = FadeLength.time(time).beats(at: bpm)
        guard let least, snaps, snapsTo(.beats) else { return .beats((count * 1_000).rounded() / 1_000) }
        let room = FadeLength.time(Ticks(seconds: least)).beats(at: bpm)
        let step = [0.0625, 0.125, 0.25, 0.5, 1, 2].first { $0 >= room } ?? 4
        return .beats((count / step).rounded() * step)
    }

    func setFades(_ fades: OwnFades, of lane: Lane) {
        guard fades != OwnFades(lane.item) else { return }
        edit("Change fades of \(lane.name)", [fades.setting(Change(lane.id))])
    }

    /// One end's, for all the chosen markers. They keep the rest of their own.
    func setFade(_ length: FadeLength?, isIn: Bool) {
        let changed = markers.filter { chosenMarkers.contains($0.id) }.compactMap { marker -> Change? in
            let was = OwnFades(marker.item)
            let new = was.setting(length, isIn: isIn)
            return new == was ? nil : new.setting(Change(marker.id))
        }
        guard !changed.isEmpty else { return }
        edit(changed.count == 1 ? "Change fades" : "Change fades of \(changed.count) markers", changed)
    }

    /// Gives a lane one of its marker's fades, and the chosen ones go back to
    /// having the lane's.
    func useFadesForLane(_ marker: Marker) {
        guard let lane = lanes.first(where: { $0.id == marker.lane }) else { return }
        let fades = OwnFades(marker.item).over(OwnFades(lane.item))
        let own = markers.filter {
            $0.lane == lane.id && chosenMarkers.contains($0.id) && OwnFades($0.item) != OwnFades()
        }
        edit(
            "Change fades of \(lane.name)",
            [fades.setting(Change(lane.id))] + own.map { OwnFades().setting(Change($0.id)) })
    }

    /// Those of the chosen markers.
    func setFades(_ fades: OwnFades) {
        let chosen = markers.filter { chosenMarkers.contains($0.id) && OwnFades($0.item) != fades }
        guard !chosen.isEmpty else { return }
        edit(
            chosen.count == 1 ? "Change fades" : "Change fades of \(chosen.count) markers",
            chosen.map { fades.setting(Change($0.id)) })
    }
}

extension OwnFades {
    func setting(_ length: FadeLength?, isIn: Bool) -> OwnFades {
        var new = self
        if isIn { new.fadeIn = length } else { new.fadeOut = length }
        return new
    }
}

/// How long a fade in and out take, and how they go.
struct FadeFields: View {
    @Binding var fades: OwnFades
    /// What a marker has if it doesn't say, or nil for a lane's own.
    var lane: OwnFades?
    /// How fast the track is there, to give a fade in beats.
    var bpm: Double?
    /// A section only comes in.
    var isSection = false

    var body: some View {
        FadeField(title: "Fade in", length: $fades.fadeIn, usual: lane?.fadeIn, bpm: bpm)
        if !isSection {
            FadeField(title: "Fade out", length: $fades.fadeOut, usual: lane?.fadeOut, bpm: bpm)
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

/// In beats, so that it goes with the tempo, or in seconds if that's chosen.
private struct FadeField: View {
    let title: String
    @Binding var length: FadeLength?
    let usual: FadeLength?
    let bpm: Double?
    @State private var text: String
    @State private var isBeats: Bool

    init(title: String, length: Binding<FadeLength?>, usual: FadeLength?, bpm: Double?) {
        (self.title, self.usual, self.bpm) = (title, usual, bpm)
        _length = length
        let isBeats = (length.wrappedValue ?? usual)?.isBeats ?? true
        _isBeats = State(initialValue: isBeats)
        _text = State(initialValue: length.wrappedValue.map { Self.text($0, isBeats, bpm) } ?? "")
    }

    private static func text(_ length: FadeLength, _ isBeats: Bool, _ bpm: Double?) -> String {
        (isBeats ? length.beats(at: bpm) : length.time(at: bpm).seconds)
            .formatted(.number.precision(.fractionLength(0...3)).grouping(.never))
    }

    /// As it's typed. Nothing is nil, and what can't be read is too.
    private func read(_ text: String) -> FadeLength? {
        let text = text.trimmingCharacters(in: .whitespaces).replacing(",", with: ".")
        guard let count = Double(text), (0...3600).contains(count) else { return nil }
        return isBeats ? .beats(count) : .time(Ticks(seconds: count))
    }

    private static let beats: [(name: String, count: Double)] = [
        ("¼ Beat", 0.25), ("½ Beat", 0.5), ("1 Beat", 1), ("2 Beats", 2), ("4 Beats", 4), ("8 Beats", 8),
    ]

    private func use(_ new: FadeLength?, inBeats: Bool) {
        isBeats = inBeats
        length = new
        text = new.map { Self.text($0, inBeats, bpm) } ?? ""
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, text: $text, prompt: Text(usual.map { Self.text($0, isBeats, bpm) } ?? "0"))
                    .labelsHidden().frame(width: 56)
                    .foregroundStyle(text.isEmpty || read(text) != nil ? Color.primary : Color(hex: Colours.warning))
                Menu(isBeats ? "beats" : "seconds") {
                    ForEach(Self.beats, id: \.count) { name, count in
                        Button(name) { use(.beats(count), inBeats: true) }
                    }
                    Divider()
                    Picker("Unit", selection: Binding(get: { isBeats }, set: { change(toBeats: $0) })) {
                        Text("Beats").tag(true)
                        Text("Seconds").tag(false)
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
                .fixedSize()
                if isBeats, let length = length ?? usual {
                    Text("\(Self.text(length, false, bpm)) s").font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary).fixedSize()
                }
            }
        }
        .onChange(of: text) {
            if let length, Self.text(length, isBeats, bpm) == text { return }
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                length = nil
            } else if let typed = read(text) {
                length = typed
            }
        }
    }

    /// It takes as long as it did, but keeps to the other.
    private func change(toBeats: Bool) {
        guard toBeats != isBeats else { return }
        let new = length.map { length -> FadeLength in
            toBeats
                ? .beats((length.beats(at: bpm) * 1_000).rounded() / 1_000) : .time(length.time(at: bpm))
        }
        use(new, inBeats: toBeats)
    }
}

/// The fades of a lane, or of some markers. They're kept when it closes.
struct FadesPopover: View {
    @State var fades: OwnFades
    var lane: OwnFades?
    var bpm: Double?
    let close: () -> Void
    /// Shows them on the timeline as they're typed.
    let attempt: (OwnFades?) -> Void
    let save: (OwnFades) -> Void
    @State private var isCancelled = false
    /// So that markers with different ones only change if these do.
    @State private var before: OwnFades?

    var body: some View {
        Form { FadeFields(fades: $fades, lane: lane, bpm: bpm) }
            .onSubmit(close)
            .onExitCommand {
                isCancelled = true
                close()
            }
            .padding().frame(width: 290)
            .onChange(of: fades) { attempt(fades == before ? nil : fades) }
            .onAppear { before = fades }
            .onDisappear {
                if !isCancelled, fades != before { save(fades) }
                attempt(nil)
            }
    }
}
