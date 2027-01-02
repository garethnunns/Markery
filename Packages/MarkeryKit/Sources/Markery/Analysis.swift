import AppKit
import MarkeryAnalysis
import MarkeryEngine
import MarkeryModel
import SwiftUI

/// Something that's been heard in the track, shown on the timeline to change
/// before it's used.
@MainActor @Observable final class Finding {
    enum Kind {
        case tempo
        /// In these stems, which go by this name and are of this type.
        case transients([Document.Stem], name: String, type: String?)
        /// How loud and how high this one is, as a curve.
        case curve(Document.Stem)
        case sections
    }

    let kind: Kind
    var problem: String?
    fileprivate(set) var isLooking = true
    @ObservationIgnored fileprivate var looking: Task<Void, Never>?

    /// The tempo, and the grid it makes.
    var tempo: FoundTempo? { didSet { map = tempo.map { TempoMap($0.tempos { "found \($0)" }) } } }
    private(set) var map: TempoMap?
    fileprivate(set) var keys: [Keys.Match] = []
    var key: Key?

    fileprivate var heard: [Transients.Part: Transients] = [:]
    /// What a curve follows, and how closely.
    fileprivate var contour: Contour? { didSet { follow() } }
    /// From 0, only how loud it is, to 1, only how high.
    var mix = UserDefaults.standard.object(forKey: "curveMix") as? Double ?? 0.5 {
        didSet {
            UserDefaults.standard.set(mix, forKey: "curveMix")
            follow()
        }
    }
    var detail = UserDefaults.standard.object(forKey: "curveDetail") as? Double ?? 0.5 {
        didSet {
            UserDefaults.standard.set(detail, forKey: "curveDetail")
            follow()
        }
    }
    private(set) var curve = Curve()
    private func follow() { curve = contour?.curve(mix: mix, detail: detail) ?? Curve() }

    fileprivate var song: SongParts? { didSet { cut() } }
    /// How many sections there are, from a few to a lot.
    var sectionDetail = 0.5 { didSet { cut() } }
    private(set) var sections: [SongParts.Part] = []
    private func cut() { sections = song?.parts(detail: sectionDetail) ?? [] }
    /// The same for all the verses, and for all the choruses.
    func colour(of section: SongParts.Part) -> String {
        var kinds: [String] = []
        for section in sections where !kinds.contains(section.kind) { kinds.append(section.kind) }
        return Colours.lanes[(kinds.firstIndex(of: section.kind) ?? 0) % Colours.lanes.count].1
    }

    var part = Transients.Part.all { didSet { choose() } }
    static let usualSensitivity = 0.35
    var sensitivity = usualSensitivity { didSet { choose() } }
    /// Where hits like the stem's own are in the other stems, once they've been
    /// listened to, and whether those are wanted too.
    fileprivate(set) var missed: MissedHits? { didSet { choose() } }
    var findsMissed = false { didSet { choose() } }
    fileprivate(set) var isLookingForMissed = false
    /// The ones of `times` that came from there.
    private(set) var missing: Set<Double> = []
    /// The lane they'll go in, or nil for a new one.
    var lane: String?
    private(set) var times: [Double] = [] { didSet { pace() } }
    /// How each of them comes up and dies away.
    private(set) var shapes: [Double: HitShape] = [:]
    enum Fading: String, CaseIterable, Identifiable {
        case none, same, each
        var id: String { rawValue }
        var name: String {
            switch self {
            case .none: "None"
            case .same: "Same for All"
            case .each: "One for Each"
            }
        }
    }
    /// Whether their fades are worked out from the sound.
    var fading = Fading(rawValue: UserDefaults.standard.string(forKey: "findsFades") ?? "") ?? .none {
        didSet { UserDefaults.standard.set(fading.rawValue, forKey: "findsFades") }
    }

    /// What some of them will have, or nil for no fades.
    func shapes(of times: [Double]) -> [HitShape]? {
        let own = times.map { shapes[$0] ?? HitShape(rise: 0, hold: 0, fall: 0) }
        switch fading {
        case .none: return nil
        case .same: return HitShape.middle(of: own).map { Array(repeating: $0, count: own.count) }
        case .each: return own
        }
    }

    /// A lane for each pace they come at, rather than one for them all.
    var splitsByPace = false
    private(set) var paces: [(pace: Pace, times: [Double])] = []
    fileprivate var grid = TempoMap()

    private func pace() { paces = Pace.split(times, on: grid) }

    fileprivate init(_ kind: Kind) { self.kind = kind }

    fileprivate func choose() {
        let chosen = heard[part]?.chosen(sensitivity: sensitivity, gap: 0.05).map(\.time) ?? []
        let own = heard[part]?.shapes(of: chosen) ?? []
        shapes = Dictionary(zip(chosen, own)) { $1 }
        guard findsMissed, let missed else {
            (missing, times) = ([], chosen)
            return
        }
        // the stem's own are surer
        let new = missed.all(sensitivity: sensitivity).map(\.time).filter { time in
            !chosen.contains { abs($0 - time) < Self.same }
        }
        // the stem is quiet there, so says nothing of how they die away
        if let middle = HitShape.middle(of: own) { for time in new { shapes[time] = middle } }
        (missing, times) = (Set(new), (chosen + new).sorted())
    }
    /// Closer than this, it's the same hit.
    static let same = 0.05

    var isTempo: Bool { if case .tempo = kind { true } else { false } }
    func isOf(_ stem: Document.Stem) -> Bool {
        switch kind {
        case .transients(let stems, _, _): stems.contains { $0.id == stem.id }
        case .curve(let own): own.id == stem.id
        case .tempo, .sections: false
        }
    }
    var isSections: Bool { if case .sections = kind { true } else { false } }
    var isCurve: Bool { if case .curve = kind { true } else { false } }

    /// The one it's listening to, if that's all.
    var stem: Document.Stem? {
        switch kind {
        case .transients(let stems, _, _): stems.count == 1 ? stems[0] : nil
        case .curve(let stem): stem
        case .tempo, .sections: nil
        }
    }
    var canBeUsed: Bool {
        guard !isLooking else { return false }
        return switch kind {
        case .tempo: tempo != nil || key != nil
        case .transients: !times.isEmpty
        case .curve: !curve.isEmpty
        case .sections: !sections.isEmpty
        }
    }
}

extension Document {
    private nonisolated static let analysisRate = 44_100

    /// The grid that's drawn: what's been found, until it's used or not.
    var shownTempo: TempoMap { finding?.map ?? tempo }

    var key: Key? { track?[.key].flatMap(Key.init) }

    func setKey(_ key: Key?) {
        guard let track, key != self.key else { return }
        edit(key == nil ? "Remove key" : "Set key", [Change(track.id).setting(.key, key?.code)])
    }

    private var heard: [Stem] { stems.filter { !$0.isTimecode && $0.url != nil } }
    var canFind: Bool { canEdit && !isImporting && !heard.isEmpty }

    /// Works out the tempo, the bars and the key from the track's stems.
    func findTempo() {
        guard canFind else { return }
        let isDrum = { (stem: Stem) in stem.type.map { StemType.kit.contains($0.id) } ?? false }
        let all = heard.compactMap(\.part)
        let drums = heard.filter(isDrum).compactMap(\.part)
        let notes = heard.filter { !isDrum($0) }.compactMap(\.part)
        look(.tempo) { finding in
            let work = Task.detached(priority: .userInitiated) {
                () -> Result<(FoundTempo?, [Keys.Match]), Error> in
                do {
                    async let mix = Self.sound(all)
                    async let kit = drums.isEmpty ? nil : Self.sound(drums)
                    async let keys = Self.keys(notes.isEmpty ? all : notes)
                    // The drums say it plainest, if they play for long enough.
                    let whole = try await mix
                    let beats = try await kit
                    var best = try beats.flatMap { try BeatFinder(rhythm: $0, notes: whole).find() }
                    if best?.changes.count != 1 {
                        let other = try BeatFinder(rhythm: whole, notes: whole).find()
                        let isBetter = other?.changes.count == 1 || (other?.fit ?? 0) > (best?.fit ?? 0) + 0.15
                        if isBetter { best = other }
                    }
                    return .success((best, try await keys))
                } catch { return .failure(error) }
            }
            switch await work.cancellable() {
            case .success(let (tempo, keys)):
                finding.tempo = tempo
                finding.keys = keys
                finding.key = keys.first.flatMap { $0.likeness > 0.5 ? $0.key : nil } ?? self.key
                if tempo == nil { finding.problem = "There's no steady beat to find." }
            case .failure: finding.problem = "The track couldn't be read."
            }
        }
    }

    /// Works out where the sections start and what they are, from the bars, the
    /// stems and any lyrics.
    func findSections() {
        guard canFind else { return }
        let tempo = tempo
        let length = length
        let all = heard.compactMap { stem in stem.part.map { (stem, $0) } }
        let stems = all.filter { !$0.0.isMain }
        let whole = all.filter { $0.0.isMain }.isEmpty ? all : all.filter { $0.0.isMain }
        let tuned = stems.filter { !StemType.kit.contains($0.0.type?.id ?? "") }
        let parts = stems.map { (part: $0.1, isVoice: ["vocals", "backing-vocals"].contains($0.0.type?.id)) }
        let (mix, notes) = (whole.map(\.1), (tuned.isEmpty ? whole : tuned).map(\.1))
        let words = lyrics.flatMap { line -> [SongParts.Word] in
            line.words.isEmpty
                ? line.text.split(separator: " ").map { .init(String($0), at: line.time.seconds) }
                : line.words.map { .init(String($0.text), at: $0.time) }
        }
        look(.sections) { finding in
            guard !tempo.isEmpty else {
                finding.problem = "Find or set the tempo first, as sections start on a bar."
                return
            }
            let work = Task.detached(priority: .userInitiated) { () -> Result<SongParts, Error> in
                do {
                    var edges: [Double] = []
                    while let next = tempo.seconds(bar: edges.count + 1, beat: 1), next < length { edges.append(next) }
                    var bars = Bars(edges: edges)
                    // one at a time, as a long track's stems are big
                    for (part, isVoice) in parts {
                        bars.add(Bars.level(of: try await Self.sound([part]), in: edges), isVoice: isVoice)
                    }
                    try bars.hear(try await Self.sound(mix), notes: try await Self.sound(notes))
                    return .success(try SongParts(bars, words: words))
                } catch { return .failure(error) }
            }
            switch await work.cancellable() {
            case .success(let song):
                finding.song = song
                if finding.sections.isEmpty { finding.problem = "There's nothing to hear in the track." }
            case .failure: finding.problem = "The track couldn't be read."
            }
        }
    }

    /// Finds where sounds start in some stems, to make markers of.
    func findTransients(in stems: [Stem], name: String, type: String?) {
        let parts = stems.compactMap(\.part)
        guard canFind, !parts.isEmpty else { return }
        if stems.contains(where: { StemType.kit.contains($0.type?.id ?? "") }) { foldsDrums = false }
        look(.transients(stems, name: name, type: type)) { [self] finding in
            finding.lane = lane(for: type, name)?.id
            let work = Task.detached(priority: .userInitiated) {
                () -> Result<[Transients.Part: Transients], Error> in
                do {
                    let sound = try await Self.sound(parts)
                    async let all = Transients(sound, .all)
                    async let low = Transients(sound, .low)
                    return .success([.all: try await all, .low: try await low])
                } catch { return .failure(error) }
            }
            switch await work.cancellable() {
            case .success(let heard):
                finding.heard = heard
                finding.choose()
                if heard[.all]?.all.isEmpty != false { finding.problem = "There's nothing to hear in \(name)." }
            case .failure: finding.problem = "\(name) couldn't be read."
            }
        }
    }

    /// Follows how loud a stem is and how high its notes are, to make a curve
    /// of.
    func findCurve(in stem: Stem) {
        guard canFind, let part = stem.part else { return }
        look(.curve(stem)) { [self] finding in
            finding.lane = lanes.first { $0.isCurve && place(of: $0) == .stem(stem.id) }?.id
            let work = Task.detached(priority: .userInitiated) { () -> Result<Contour, Error> in
                do { return .success(try await Self.contour(of: part)) } catch { return .failure(error) }
            }
            switch await work.cancellable() {
            case .success(let contour):
                if contour.level.contains(where: { $0 > 0 }) {
                    finding.contour = contour
                } else {
                    finding.problem = "There's nothing to hear in \(stem.name)."
                }
            case .failure: finding.problem = "\(stem.name) couldn't be read."
            }
        }
    }

    private func use(_ curve: Curve, of stem: Stem, in lane: String?, for track: Item) {
        let (place, changes) = changes(
            for: curve, in: lanes.first { $0.id == lane && $0.isCurve },
            orNew: newLane(with: stem, name: curveName(for: stem)), track)
        edit("Follow \(stem.name)", changes)
        work(in: place)
    }

    /// To put a curve in a lane, in place of what's in it, or in a new one.
    func changes(
        for curve: Curve, in lane: Lane?, orNew new: @autoclosure () -> (String, [Change]), _ track: Item
    ) -> (lane: String, [Change]) {
        var changes: [Change]
        let place: String
        if let lane {
            place = lane.id
            changes = project.all(.point, of: .track, track.id).filter { $0[.lane] == place }.map { .remove($0.id) }
        } else {
            let (id, new) = new()
            (place, changes) = (id, [new[0].setting(.holds, .curve)])
        }
        changes += curve.points.map {
            $0.setting(Change(new: .point).setting(.track, track.id).setting(.lane, place))
        }
        return (place, changes)
    }

    nonisolated static func contour(of part: MediaPart) async throws -> Contour {
        try Contour(try await sound([part]))
    }

    func curveName(for stem: Stem) -> String { unused("\(stem.name) Curve") }

    private func look(_ kind: Finding.Kind, _ work: @escaping @MainActor (Finding) async -> Void) {
        cancelFinding()
        let finding = Finding(kind)
        finding.grid = tempo
        self.finding = finding
        finding.looking = Task {
            await work(finding)
            finding.isLooking = false
        }
    }

    /// What to listen to for hits that are missing from what's being found, if
    /// it's a drum that splitting can lose some of.
    private func others(for finding: Finding) -> [MediaPart] {
        guard let stem = finding.stem, !finding.isCurve, let own = stem.part, let type = stem.type?.id,
            ["kick", "snare", "clap"].contains(type)
        else { return [] }
        // a voice never has them, and only a kick is lost in the lows
        let without = ["vocals", "backing-vocals"] + (type == "kick" ? [] : ["kick", "bass"])
        let others = heard.filter { $0.id != stem.id }
        let parts = others.filter { !$0.isMain && !without.contains($0.type?.id ?? "") }.compactMap(\.part)
        return parts.isEmpty ? others.filter(\.isMain).compactMap(\.part) : parts + [own]
    }
    func canFindMissed(_ finding: Finding) -> Bool { !others(for: finding).isEmpty }

    /// Looks for hits in the other stems that sound like the ones in this one.
    func findMissed(_ finding: Finding) {
        finding.findsMissed = true
        guard finding.missed == nil, !finding.isLookingForMissed else { return }
        let parts = others(for: finding)
        let hits = finding.heard[.all]?.chosen(sensitivity: Finding.usualSensitivity, gap: Finding.same).map(\.time)
        finding.isLookingForMissed = true
        finding.looking = Task {
            let work = Task.detached(priority: .userInitiated) { () -> Result<MissedHits, Error> in
                do { return .success(try MissedHits(in: try await Self.sound(parts), like: hits ?? [])) } catch {
                    return .failure(error)
                }
            }
            switch await work.cancellable() {
            case .success(let missed): finding.missed = missed
            case .failure: finding.problem = "The other stems couldn't be read."
            }
            finding.isLookingForMissed = false
        }
    }

    private nonisolated static func sound(_ parts: [MediaPart]) async throws -> Sound {
        Sound(try await Mixdown.read(parts.map { ($0, 1) }, rate: analysisRate), rate: Double(analysisRate))
    }

    private nonisolated static func keys(_ parts: [MediaPart]) async throws -> [Keys.Match] {
        try Keys(try await sound(parts)).matches
    }

    private func lane(for type: String?, _ name: String) -> Lane? {
        markerLanes.first { type != nil && $0.item[.stemType] == type }
            ?? markerLanes.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    /// What a new lane for what's been found would be.
    func newLane(for finding: Finding) -> (name: String, type: StemType?) {
        guard case .transients(_, let name, let type) = finding.kind else { return ("", nil) }
        // The lows of a whole kit are the kick.
        let id = type == "drums" && finding.part == .low ? "kick" : type
        let known = stemTypes.first { $0.id == id }
        return (unused(known?.name ?? name), known)
    }

    func cancelFinding() {
        finding?.looking?.cancel()
        finding = nil
    }

    func useFinding() {
        guard let finding, finding.canBeUsed, let track else { return }
        self.finding = nil
        if finding.isTempo { return use(finding, for: track) }
        if finding.isSections {
            let new = finding.sections.map {
                Change(new: .section).setting(.track, track.id).setting(.time, Ticks(seconds: $0.time))
                    .setting(.name, $0.name).setting(.colour, finding.colour(of: $0))
            }
            return edit("Find sections", sections.map { .remove($0.id) } + new)
        }
        if case .curve(let stem) = finding.kind {
            return use(finding.curve, of: stem, in: finding.lane, for: track)
        }
        var changes: [Change] = []
        let place: String
        if let lane = finding.lane, lanes.contains(where: { $0.id == lane }) {
            place = lane
        } else {
            let (name, type) = newLane(for: finding)
            let (id, new) = newLane(following: type, with: type == nil ? finding.stem : nil, name: name)
            (place, changes) = (id, new)
        }
        var groups = [(place, finding.times)]
        if finding.splitsByPace, let most = finding.paces.first {
            groups[0].1 = most.times
            let from = lanes.first { $0.id == place }
            let (made, own) = newLane(for: finding)
            let type = from.map { lane in stemTypes.first { $0.id == lane.item[.stemType] } } ?? own
            var order = lanes.last?.item[.order]
            if !changes.isEmpty { order = Order.between(order, nil) }
            for (pace, times) in finding.paces.dropFirst() {
                let (id, new) = newLane(
                    following: type, with: type == nil ? finding.stem : nil, name: "\(from?.name ?? made), \(pace.name)"
                )
                order = Order.between(order, nil)
                changes += [new[0].setting(.order, order)]
                groups.append((id, times))
            }
        }
        var new: [Change] = []
        for (place, times) in groups {
            // One that's there already isn't added again.
            let there = markers.filter { $0.lane == place }.map(\.time.seconds)
            let shapes = finding.shapes(of: times)
            // One for them all is a new lane's own, to change in one place.
            let isLanes = finding.fading == .same && changes.contains { $0.id == place }
            if isLanes, let shape = shapes?.first {
                let made = changes.firstIndex { $0.id == place }!
                changes[made] = fades(shape, at: times.first ?? 0).setting(changes[made])
            }
            for (at, time) in times.enumerated()
            where !there.contains(where: { abs($0 - time) < (finding.missing.contains(time) ? Finding.same : 0.01) }) {
                var marker = Change(new: .marker).setting(.track, track.id).setting(.lane, place)
                    .setting(.time, Ticks(seconds: time))
                if let shape = shapes?[at] {
                    if shape.hold > 0 { marker = marker.setting(.length, Self.tidy(shape.rise + shape.hold)) }
                    if !isLanes { marker = fades(shape, at: time).setting(marker) }
                }
                new.append(marker)
            }
        }
        guard !new.isEmpty else { return }
        edit(new.count == 1 ? "Add marker" : "Add \(new.count) markers", changes + new)
        chosenLane = place
        chosenMarkers = Set(new.map(\.id)).intersection(markers.map(\.id))
    }

    /// To a hundredth, as nobody would type any closer.
    private static func tidy(_ seconds: Double) -> Ticks { Ticks(seconds: (seconds * 100).rounded() / 100) }
    /// To a sixteenth of a beat.
    private func fades(_ shape: HitShape, at time: Double) -> OwnFades {
        func beats(_ seconds: Double) -> FadeLength {
            .beats((FadeLength.time(Ticks(seconds: seconds)).beats(at: tempo.bpm(at: time)) * 16).rounded() / 16)
        }
        return OwnFades(fadeIn: beats(shape.rise), fadeOut: beats(shape.fall))
    }

    private func use(_ finding: Finding, for track: Item) {
        var changes: [Change] = []
        if let found = finding.tempo {
            changes += project.all(.tempo, of: .track, track.id).map { .remove($0.id) }
            for point in found.tempos({ _ in "" }) {
                changes.append(point.setting(Change(new: .tempo).setting(.track, track.id)))
            }
        }
        if finding.key != key { changes.append(Change(track.id).setting(.key, finding.key?.code)) }
        edit(finding.tempo == nil ? "Set key" : "Find tempo", changes)
    }
}

// MARK: On screen

/// What's been found, to change, use or leave.
struct FindingBar: View {
    static let height = 40.0
    let document: Document
    @Bindable var finding: Finding

    var body: some View {
        HStack(spacing: 12) {
            if finding.isLooking {
                ProgressView().controlSize(.small)
                Text("Listening…").foregroundStyle(.secondary)
            } else {
                if let problem = finding.problem { Label(problem, systemImage: "exclamationmark.triangle") }
                if finding.isTempo {
                    tempo
                } else if finding.isSections {
                    sections
                } else if finding.problem == nil {
                    transients
                    curve
                }
            }
            Spacer(minLength: 8)
            Button("Cancel", role: .cancel) { document.cancelFinding() }.keyboardShortcut(.cancelAction)
            Button(finding.isTempo || finding.isCurve || finding.isSections ? "Use" : "Add \(finding.times.count)") {
                document.useFinding()
            }
            .buttonStyle(.borderedProminent).monospacedDigit().disabled(!finding.canBeUsed)
        }
        .controlSize(.small).lineLimit(1).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12).frame(height: Self.height).background(.bar)
    }

    // MARK: Sections

    @ViewBuilder private var sections: some View {
        if finding.problem == nil {
            Text(finding.sections.count == 1 ? "1 section" : "\(finding.sections.count) sections")
                .fontWeight(.semibold).monospacedDigit().fixedSize()
            HStack(spacing: 6) {
                Text("Fewer").foregroundStyle(.secondary)
                Slider(value: $finding.sectionDetail, in: 0...1) { Text("How many sections") }
                    .labelsHidden().frame(minWidth: 110, maxWidth: 200)
                Text("More").foregroundStyle(.secondary)
            }
            let there = document.sections.count
            if there > 0 {
                Text("In place of the \(there == 1 ? "one" : "\(there)") there now").foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Tempo

    @ViewBuilder private var tempo: some View {
        if let found = finding.tempo {
            Text(Self.about(found)).fontWeight(.semibold).monospacedDigit().fixedSize()
                .help(found.fit < 0.4 ? "Not much of the track lands on this grid, so check it" : "")
            if found.fit < 0.4 {
                Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
                    .help("Not much of the track lands on this grid, so check it")
            }
            ControlGroup {
                Button("Half") { finding.tempo = found.faster(by: 0.5) }.disabled(!allows(found, 0.5))
                Button("Double") { finding.tempo = found.faster(by: 2) }.disabled(!allows(found, 2))
            }
            .fixedSize()
            HStack(spacing: 4) {
                Text("Bar 1").foregroundStyle(.secondary)
                Button("A beat earlier", systemImage: "chevron.left") { finding.tempo = found.shifted(by: -1) }
                    .help("Start the bars a beat earlier. Option-click for half a beat.")
                    .modifier(HalfBeat { finding.tempo = found.shifted(by: -0.5) })
                Button("A beat later", systemImage: "chevron.right") { finding.tempo = found.shifted(by: 1) }
                    .help("Start the bars a beat later. Option-click for half a beat.")
                    .modifier(HalfBeat { finding.tempo = found.shifted(by: 0.5) })
            }
            .labelStyle(.iconOnly).fixedSize()
            Picker(
                "Beats in a bar",
                selection: Binding(get: { found.beats }, set: { finding.tempo = found.with(beats: $0) })
            ) {
                ForEach(2...7, id: \.self) { Text("\($0)/4").tag($0) }
            }
            .labelsHidden().fixedSize()
        }
        if !finding.keys.isEmpty {
            Picker("Key", selection: $finding.key) {
                Text("No key").tag(Key?.none)
                Divider()
                ForEach(finding.keys.prefix(4), id: \.key) { Text($0.key.name).tag(Key?.some($0.key)) }
                Divider()
                ForEach(Key.all.filter { key in !finding.keys.prefix(4).contains { $0.key == key } }, id: \.self) {
                    Text($0.name).tag(Key?.some($0))
                }
            }
            .fixedSize().help("The likeliest are first")
        }
    }

    private func allows(_ found: FoundTempo, _ times: Double) -> Bool {
        found.changes.allSatisfy { Tempo.range.contains($0.bpm * times) }
    }

    static func about(_ found: FoundTempo) -> String {
        func text(_ bpm: Double, _ places: Int = 3) -> String {
            bpm.formatted(.number.precision(.fractionLength(0...places)).grouping(.never))
        }
        guard found.changes.count > 1 else { return "\(text(found.changes[0].bpm)) BPM" }
        let all = found.changes.map(\.bpm)
        let ramps = found.changes.count(where: \.ramps)
        let how = ramps == 0 ? "" : ramps == 1 ? ", with a ramp" : ", with \(ramps) ramps"
        return "\(all.count - ramps) tempos, \(text(all.min()!, 0))-\(text(all.max()!, 0)) BPM\(how)"
    }

    // MARK: Transients

    @ViewBuilder private var transients: some View {
        if case .transients(_, let name, _) = finding.kind {
            Text(name).fontWeight(.semibold)
            Picker("Listen to", selection: $finding.part) {
                Text("Everything").tag(Transients.Part.all)
                Text("Lows Only").tag(Transients.Part.low)
            }
            .labelsHidden().fixedSize().help("The lows find a kick in a mix")
            Slider(value: $finding.sensitivity, in: 0...0.95) {
                Text("Sensitivity")
            }
            .frame(minWidth: 150, maxWidth: 260).help("Further right finds quieter ones")
            Picker("Lane", selection: $finding.lane) {
                Text("New: \(document.newLane(for: finding).name)").tag(String?.none)
                if !document.markerLanes.isEmpty { Divider() }
                ForEach(document.markerLanes) { Text($0.name).tag(String?.some($0.id)) }
            }
            .fixedSize()
            Picker("Fades", selection: $finding.fading) {
                ForEach(Finding.Fading.allCases) { Text($0.name).tag($0) }
            }
            .fixedSize().help("Fades that follow how the sound comes up and dies away")
            if document.canFindMissed(finding) {
                Toggle(
                    finding.missing.isEmpty ? "Missed Hits" : "Missed Hits (\(finding.missing.count))",
                    isOn: Binding(
                        get: { finding.findsMissed },
                        set: { if $0 { document.findMissed(finding) } else { finding.findsMissed = false } })
                )
                .toggleStyle(.checkbox).monospacedDigit().fixedSize()
                .help("Hits that splitting left in the other stems")
                if finding.isLookingForMissed { ProgressView().controlSize(.mini) }
            }
            if finding.paces.count > 1 {
                Toggle("Split by Pace", isOn: $finding.splitsByPace).toggleStyle(.checkbox).fixedSize()
                    .help(
                        "A lane each for "
                            + finding.paces.map(\.pace.name).formatted(.list(type: .and)))
            }
        }
    }
}

extension FindingBar {
    // MARK: Curves

    @ViewBuilder fileprivate var curve: some View {
        if case .curve(let stem) = finding.kind {
            Text(stem.name).fontWeight(.semibold)
            HStack(spacing: 6) {
                Text("Volume").foregroundStyle(.secondary)
                Slider(value: Binding(get: { finding.mix }, set: { finding.mix = Self.caught($0) }), in: 0...1) {
                    Text("Volume or pitch")
                }
                .labelsHidden().frame(minWidth: 110, maxWidth: 200)
                Text("Pitch").foregroundStyle(.secondary)
            }
            .help("Whether it goes by how loud it is, how high the notes are, or some of each")
            HStack(spacing: 6) {
                Text("Smooth").foregroundStyle(.secondary)
                Slider(value: $finding.detail, in: 0...1) { Text("Detail") }
                    .labelsHidden().frame(minWidth: 110, maxWidth: 200)
                Text("Detailed").foregroundStyle(.secondary)
            }
            .help("How closely it follows. Smoother has fewer points")
            Picker("Lane", selection: $finding.lane) {
                Text("New: \(document.curveName(for: stem))").tag(String?.none)
                let there = document.lanes.filter(\.isCurve)
                if !there.isEmpty { Divider() }
                ForEach(there) { Text($0.name).tag(String?.some($0.id)) }
            }
            .fixedSize()
        }
    }

    /// It catches half way.
    private static func caught(_ mix: Double) -> Double { abs(mix - 0.5) < 0.03 ? 0.5 : mix }
}

/// Does something else when it's clicked with Option held.
private struct HalfBeat: ViewModifier {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    func body(content: Content) -> some View {
        content.highPriorityGesture(TapGesture().modifiers(.option).onEnded(action))
    }
}

/// Lines over a stem, where its sounds start.
final class FoundView: TimelinePart {
    private let lines = CAShapeLayer()
    /// Dashed, for what isn't in this stem.
    private let missed = CAShapeLayer()
    private let shapes = CAShapeLayer()
    private let curve = CAShapeLayer()

    override init(_ document: Document) {
        super.init(document)
        layer?.addSublayer(shapes)
        layer?.addSublayer(lines)
        layer?.addSublayer(missed)
        (missed.strokeColor, missed.lineWidth, missed.lineDashPattern) = (.hex(Colours.found), 1.5, [4, 3])
        lines.fillColor = .hex(Colours.found)
        shapes.fillColor = .hex(Colours.found)
        shapes.opacity = 0.3
        layer?.addSublayer(curve)
        (curve.fillColor, curve.strokeColor, curve.lineWidth) = (nil, .hex(Colours.found), 2)
        curve.lineJoin = .round
    }

    /// Only to look at: the mouse goes to what's under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func layout() {
        super.layout()
        refresh()
    }

    func refresh() {
        let path = CGMutablePath()
        let dashes = CGMutablePath()
        let missing = document.finding?.missing ?? []
        let outline = CGMutablePath()
        let times = document.finding?.times ?? []
        let found = document.finding?.shapes(of: times)
        let (top, bottom) = isFlipped ? (0, bounds.height) : (bounds.height, 0)
        let along = CGMutablePath()
        if let found = document.finding, found.isCurve {
            let up = { (value: Double) in bottom + (top - bottom) * (0.05 + 0.9 * value) }
            for piece in found.curve.pieces {
                let (from, to) = (view.x(piece.x.0), view.x(piece.x.3))
                guard to >= 0, from <= bounds.width else { continue }
                if along.isEmpty { along.move(to: CGPoint(x: from, y: up(piece.y.0))) }
                along.addCurve(
                    to: CGPoint(x: to, y: up(piece.y.3)),
                    control1: CGPoint(x: view.x(piece.x.1), y: up(piece.y.1)),
                    control2: CGPoint(x: view.x(piece.x.2), y: up(piece.y.2)))
            }
        }
        for (place, time) in times.enumerated() {
            let x = view.x(time)
            if let shape = found?[place] {
                let up = time + shape.rise
                let corners = [time, up, up + shape.hold, up + shape.hold + shape.fall].map { view.x($0) }
                if corners[3] >= 0, x <= bounds.width, corners[3] - x > 1 {
                    outline.move(to: CGPoint(x: x, y: bottom))
                    outline.addLine(to: CGPoint(x: corners[1], y: top))
                    outline.addLine(to: CGPoint(x: corners[2], y: top))
                    outline.addLine(to: CGPoint(x: corners[3], y: bottom))
                    outline.closeSubpath()
                }
            }
            guard x >= -2, x <= bounds.width + 2 else { continue }
            if missing.contains(time) {
                dashes.move(to: CGPoint(x: x, y: 0))
                dashes.addLine(to: CGPoint(x: x, y: bounds.height))
            } else {
                path.addRect(CGRect(x: x - 0.75, y: 0, width: 1.5, height: bounds.height))
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lines.path = path
        missed.path = dashes
        curve.path = along
        shapes.path = outline
        CATransaction.commit()
    }
}

struct Found: View {
    let document: Document

    var body: some View {
        let view = document.view
        let _ = (document.finding?.times, document.finding?.fading, document.finding?.curve)
        Part(place: [view.start, view.perPoint, view.length]) {
            FoundView(document)
        } update: {
            $0.refresh()
        }
        .allowsHitTesting(false)
    }
}

/// The track's key, to change.
struct KeyMenu: View {
    let document: Document

    var body: some View {
        Menu(document.key?.name ?? "Key") {
            Button("No Key") { document.setKey(nil) }
            ForEach([false, true], id: \.self) { isMinor in
                Divider()
                ForEach(Key.all.filter { $0.isMinor == isMinor }, id: \.self) { key in
                    Button(key.name) { document.setKey(key) }
                }
            }
        }
        .menuStyle(.button).buttonStyle(.borderless).controlSize(.small).fixedSize()
        .foregroundStyle(document.key == nil ? .tertiary : .secondary).accessibilityLabel("Key")
    }
}
