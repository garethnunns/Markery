import AppKit
import MarkeryEngine
import MarkeryModel
import Observation
import UniformTypeIdentifiers

/// One open project: what its window shows, and all the changes it can make.
@MainActor @Observable final class Document {
    struct Row: Identifiable {
        /// The list item's, as a track can be in a list twice, or the track's own.
        let id: String
        let track: Item
    }

    struct Stem: Identifiable {
        let item: Item
        let type: Item?
        let media: Item?
        let clip: Item?
        let state: ProjectFile.MediaState

        var id: String { item.id }
        var name: String { item[.name] ?? "Untitled" }
        var icon: String { type?[.icon] ?? "waveform" }
        /// Its type's, which is the same in all tracks, or its own with no type.
        var colour: String { type?[.colour] ?? item[.colour] ?? Colours.plain }
        var url: URL? { if case .found(let url) = state { url } else { nil } }
        /// What it plays of its file.
        var part: MediaPart? { url.map { MediaPart($0, clip: clip, side: item[.side]) } }
        /// Which of the file's channels, or nil for the usual ones.
        var channels: [Int]? { clip?[.fileChannels] }
        var isMono: Bool { clip?[.mono] == true }
        /// Its two sides aren't the same.
        var isStereo: Bool {
            (media?[.channels] ?? 1) > 1 && (channels?.count ?? 2) > 1 && !isMono && item[.side] == nil
        }
        /// What a waveform or timecode that's been read is kept under.
        var source: String {
            (media?.id ?? "") + (channels.map { " " + $0.map(String.init).joined(separator: "-") } ?? "")
        }
        var start: Double { max(0, clip?[.time]?.seconds ?? 0) }
        /// Where in the track it ends, in seconds, if the file's length is known.
        var end: Double {
            guard let length = media?[.length] else { return 0 }
            return MediaPart(URL(filePath: "/"), clip: clip).end(of: length).seconds
        }
        /// It's a part of a longer file, or doesn't start when the track does.
        var isPart: Bool { clip?[.mediaStart] != nil || clip?[.length] != nil || (clip?[.time]?.value ?? 0) > 0 }
        var isVideo: Bool { media?.isVideo == true && !isTimecode }
        /// It has a row of its own, above the music.
        var isTimecode: Bool { type?.id == StemType.timecode.id }
        /// It's all of the music, rather than a part of it.
        var isMain: Bool { type?.id == StemType.main.id }
        /// Soloing it unmutes it, for as long as it's soloed.
        var isMuted: Bool { item[.muted] == true && (isTimecode || !isSolo) }
        var isSolo: Bool { item[.solo] == true }
        var gain: Double { item[.gain] ?? 1 }
        /// How much louder its file is made first, to match others.
        var trim: Double { clip?[.trim] ?? 1 }
        /// The first of its own pair of outputs, from 0, on what Main plays on.
        /// Nil goes where its type does.
        var output: Int? { item[.output].flatMap(Int.init).map { max(0, $0 - 1) } }
    }

    let url: URL
    private(set) var project: Project
    /// All the edits, the oldest first.
    private(set) var history: [Edit] = []
    /// The one whose project is being shown, rather than how it is now.
    private(set) var looking: Edit?
    private(set) var problems: Set<ProjectProblem>
    private(set) var stems: [Stem] = []
    /// The stem types this project has added to Markery's.
    private(set) var ownTypes: [StemType] = []
    var stemTypes: [StemType] { StemType.all + ownTypes }
    /// Asking about a stem type, new or not.
    var typeAsked: TypeDraft?
    /// By the id of the media they're of.
    private(set) var peaks: [String: Peaks] = [:]
    /// What timecode there is in the timecode stems, the same way.
    private(set) var timecodeRuns: [String: [TimecodeRun]] = [:]
    let transport: Transport

    /// The part of the track that's on screen.
    let view = Viewport()
    /// The lanes, which all tracks share, and this track's markers in order of
    /// time.
    private(set) var lanes: [Lane] = []
    private(set) var markers: [Marker] = []
    /// The points of each curve lane, in order of time.
    private(set) var curves: [String: [CurveDot]] = [:]
    @ObservationIgnored var curveCues: [String: CurveCues] = [:]
    /// Those that are chosen.
    var chosenPoints: Set<String> = [] {
        didSet { if !chosenPoints.isEmpty { (chosenMarkers, chosenSection, chosenTempo) = ([], nil, nil) } }
    }
    private(set) var patterns = Patterns([], TempoMap())
    /// The other times round of the markers in patterns.
    private(set) var repeats: [Marker] = []
    /// What each hit in a cue stack is numbered, by the marker's id.
    private(set) var stackCues: [String: StackCue] = [:]
    @ObservationIgnored var dragged: Dragged? { didSet { workOutRepeats() } }
    var chosenMarkers: Set<String> = [] {
        didSet { if !chosenMarkers.isEmpty { (chosenSection, chosenTempo, chosenPoints) = (nil, nil, []) } }
    }
    /// The stems whose details are shown.
    var chosenStems: Set<String> = []
    /// The last one chosen, for a shift-click to go from.
    @ObservationIgnored private var lastStem: String?
    /// What was soloed before only one was, to go back to.
    @ObservationIgnored private var soloedBefore: Set<String> = []
    private(set) var tempo = TempoMap()
    var chosenTempo: String? {
        didSet { if chosenTempo != nil { (chosenMarkers, chosenPoints, chosenSection) = ([], [], nil) } }
    }
    /// One that has just been added, for its details to be shown.
    var tempoAsked: String?
    var taps = Taps()
    @ObservationIgnored var tapping: Task<Void, Never>?
    /// It's for this Mac, not the project.
    var snaps = UserDefaults.standard.object(forKey: "snapsToBeats") as? Bool ?? true {
        didSet { UserDefaults.standard.set(snaps, forKey: "snapsToBeats") }
    }
    /// What there is to snap to, besides the playhead.
    enum SnapTarget: String, CaseIterable {
        case beats, markers, sections
        var name: String { rawValue.capitalized }
    }
    /// The ones that are off, so that any added later start on. It's for this
    /// Mac too.
    private(set) var snapsNotTo = Set(
        (UserDefaults.standard.stringArray(forKey: "snapsNotTo") ?? []).compactMap(SnapTarget.init))
    {
        didSet { UserDefaults.standard.set(snapsNotTo.map(\.rawValue).sorted(), forKey: "snapsNotTo") }
    }

    func snapsTo(_ target: SnapTarget) -> Bool { !snapsNotTo.contains(target) }
    func setSnaps(_ isOn: Bool, to target: SnapTarget) {
        if isOn { snapsNotTo.remove(target) } else { snapsNotTo.insert(target) }
    }
    private(set) var sections: [TrackSection] = []
    var chosenSection: String? {
        didSet { if chosenSection != nil { (chosenMarkers, chosenPoints, chosenTempo) = ([], [], nil) } }
    }
    /// The one the playhead is in.
    private(set) var sectionHere: String?
    func showPlace(_ seconds: Double) {
        // a jump to its start can land a sample before it
        let here = sections.last { $0.time.seconds <= seconds + 0.001 }?.id
        if here != sectionHere { sectionHere = here }
    }
    /// The whole track's first, then in order of time.
    private(set) var notes: [Note] = []
    var chosenNote: String?
    /// The lyrics, in order of time.
    var lyrics: [Lyric] = []
    var chosenLyric: String?
    /// One whose words are to be typed, in the panel.
    var lyricToEdit: String?
    /// Asking how to find them.
    var asksForLyrics = false { didSet { if !asksForLyrics { stemToTranscribe = nil } } }
    /// The one stem to listen to, if it was asked for from that.
    private(set) var stemToTranscribe: String?
    func askForLyrics(from stem: Stem) {
        stemToTranscribe = stem.id
        asksForLyrics = true
    }
    /// Nil if this Mac has no way to find them.
    var transcriber: Transcriber? {
        get { ownTranscriber ?? LyricFinders.shared.transcriber }
        set { ownTranscriber = .some(newValue) }
    }
    @ObservationIgnored private var ownTranscriber: Transcriber??
    var transcribing: Transcribing?
    /// The tracks to find them for next, by their ids.
    var lyricQueue: [String] = []
    /// The panels round the timeline. It's for this Mac, not the project.
    var layout = Layouts.shared.last { didSet { if layout != oldValue { Layouts.shared.last = layout } } }
    /// Show mode: it plays, and nothing in it can be changed. It's for this Mac,
    /// and stays on if the project's opened again.
    private(set) var isLocked = false
    /// Asking what to call a layout.
    var savesLayout = false
    /// The same for a template of the lanes.
    var savesLanes = false
    /// Asking what to print.
    var prints = false
    /// Counts up to ask for the files of a new version.
    var asksForVersion = 0
    /// The same goes for this.
    var followsPlayhead = UserDefaults.standard.object(forKey: "followsPlayhead") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(followsPlayhead, forKey: "followsPlayhead")
            view.follows = followsPlayhead
        }
    }
    /// Counts up to ask for the cursor to go in the new note.
    var noteAsked = 0
    /// Where the next note goes, once it has been asked for.
    var noteTime: Double?
    /// The last loop here. It's shown in grey while it's off, to turn on again.
    var lastLoop: Range<Double>?
    /// The lane new markers go in.
    var chosenLane: String?
    /// Lanes that have had something in since this track was opened, or that were
    /// made or shown, so that one doesn't go as its last marker does.
    private var keptLanes: Set<String> = []
    /// Whether lanes with nothing in for this track are shown.
    var showsEmptyLanes = UserDefaults.standard.bool(forKey: "showsEmptyLanes") {
        didSet {
            UserDefaults.standard.set(showsEmptyLanes, forKey: "showsEmptyLanes")
            if !showsEmptyLanes { keptLanes = Set(markers.map(\.lane)).union(curves.keys) }
            chooseShownLane()
        }
    }
    /// A lane that has just been made, for its name to be typed.
    var laneToName: String?

    var selection: String? { didSet { if selection != oldValue { trackChanged() } } }
    var error: String?

    /// Looking through files that were dropped, before the plan is shown.
    private(set) var isScanning = false
    var plan: ImportPlan?
    private(set) var unreadable: [URL] = []
    private(set) var isNormalising = false
    /// How many files are done, while an import is happening.
    private(set) var imported: Int?

    /// Only touched on the main thread, apart from an import, and then nothing
    /// here touches it until that's finished.
    @ObservationIgnored private nonisolated(unsafe) let file: ProjectFile
    /// What's being sent or read, to another program.
    enum Exchange: String, Identifiable {
        case reaper, grandMA3, grandMA3Macros, cues, importing, export
        var id: String { rawValue }
    }
    var exchange: Exchange?
    /// The project that's being taken from.
    var other: ProjectFile?
    /// What's been heard in the track, before it's used.
    var finding: Finding?
    /// A stem that's being split, whichever track is chosen.
    var splitting: Splitting?
    /// The one the sheet that asks what to split it into is for.
    var splitAsked: Stem?
    /// The tracks to split next, one after another.
    var splitQueue: [String] = []
    var shrinking: Shrinking?
    var shrinkQueue: [(media: String, size: VideoSize)] = []
    /// Nil if there are no models to do it with.
    @ObservationIgnored var splitter = Document.modelSplitter
    @ObservationIgnored private var shown: String?
    @ObservationIgnored private var importing: Task<Void, Never>?

    init(_ file: ProjectFile, transport: Transport = Transport()) {
        self.file = file
        self.transport = transport
        url = file.url
        project = file.project
        history = file.edits
        problems = file.problems
        isLocked = Self.locked.contains(url.standardizedFileURL.path)
        selection = lists.lazy.flatMap { self.rows(in: $0) }.first?.id ?? loose.first?.id
        trackChanged()
        view.follows = followsPlayhead
        transport.moved = { [view] in view.reveal($0) }
    }

    var name: String { url.deletingPathExtension().lastPathComponent }
    /// Not while it's being shown as it was.
    var canEdit: Bool { file.canEdit && looking == nil && !isLocked }
    /// Waveforms and the like, which show mode doesn't stop as they change
    /// nothing anyone made.
    var canKeep: Bool { file.canEdit && looking == nil }
    var isImporting: Bool { imported != nil }

    private static var locked: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "showMode") ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: "showMode") }
    }

    /// Not while something's being worked out that ends with a change.
    var canLock: Bool {
        isLocked
            || (canEdit && !isImporting && !isScanning && plan == nil && !isLiningUp && !isNormalising
                && splitting == nil && splitQueue.isEmpty && shrinking == nil && transcribing == nil
                && lyricQueue.isEmpty)
    }

    func lock(_ isOn: Bool) {
        guard isOn != isLocked, canLock else { return }
        if isOn { finishTapping(isPlaying: transport.isPlaying) }
        isLocked = isOn
        let path = url.standardizedFileURL.path
        if isOn { Self.locked.insert(path) } else { Self.locked.remove(path) }
    }

    func close() {
        (splitQueue, lyricQueue) = ([], [])
        cancelShrinking()
        cancelSplitting()
        cancelTranscribing()
        transport.close()
        // An import that's still going has the file to itself. Without the
        // note close leaves, the next edits are by a new writer: no harm done.
        if isImporting { importing?.cancel() } else { file.close() }
    }

    func playOrPauseTrack() { if track != nil { transport.toggle() } }

    // MARK: Tracks

    var lists: [Item] { project.all(.list).sorted(by: .order) }

    func rows(in list: Item) -> [Row] {
        project.all(.item, of: .list, list.id).sorted(by: .order).compactMap { item in
            guard let track = item[.track].flatMap({ project[$0] }), track.kind == .track, !track.isRemoved else {
                return nil
            }
            return Row(id: item.id, track: track)
        }
    }

    /// Tracks in no list.
    var loose: [Row] {
        let listed = Set(lists.flatMap { rows(in: $0) }.map(\.track.id))
        return project.all(.track).filter { !listed.contains($0.id) }.sorted(by: .name).map {
            Row(id: $0.id, track: $0)
        }
    }

    /// The track that's chosen.
    var track: Item? { selection.flatMap(track(of:)) }

    func track(of row: String) -> Item? {
        let item = project[row]
        let track = item?.kind == .item ? item?[.track].flatMap { project[$0] } : item
        return track?.isRemoved == false && item?.isRemoved == false ? track : nil
    }

    /// Nothing at all takes it off.
    func setArtist(_ artist: String, of track: Item) {
        let artist = artist.trimmingCharacters(in: .whitespaces)
        guard artist != track[.artist] ?? "" else { return }
        edit("Change artist", [Change(track.id).setting(.artist, artist.isEmpty ? nil : artist)])
    }

    func rename(_ item: Item, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        var changes = [Change(item.id).setting(.name, name)]
        // Lanes that go with a stem of that name stay with it, unless another
        // track still has one.
        let old = item[.name] ?? ""
        let isOld = { (name: String?) in name?.localizedCaseInsensitiveCompare(old) == .orderedSame }
        if item.kind == .stem, !project.all(.stem).contains(where: { $0.id != item.id && isOld($0[.name]) }) {
            changes += lanes.filter { isOld($0.item[.below].flatMap(Self.stemName)) }
                .map { Change($0.id).setting(.below, "stem:" + name) }
        }
        edit("Rename \(old)", changes)
    }

    func remove(_ item: Item) { edit("Remove \(item[.name] ?? "")", [.remove(item.id)]) }

    func duplicate(_ stem: Stem) {
        guard canEdit, let made = project.duplicating(stem: stem.id) else { return }
        edit("Duplicate \(stem.name)", made.changes)
        if let new = stems.first(where: { $0.id == made.id }) { choose(new) }
    }

    /// Whether a stem plays more than one of its file's channels.
    func canSplitChannels(_ stem: Stem) -> Bool {
        canEdit && stem.isStereo && !stem.isTimecode && stem.channels == nil && stem.url != nil
    }

    /// Gives a file's channels a stem each, or its timecode one and its sound
    /// another.
    func splitChannels(of stem: Stem) async {
        guard canSplitChannels(stem), let url = stem.url, let media = stem.media, let count = media[.channels] else {
            return
        }
        let timecode = await Task.detached { TimecodeRun.channels(in: url) }.value
        guard canEdit else { return }
        let changes = project.splitting(stem: stem.id, media: media.id, channels: count, timecode: timecode)
        if !changes.isEmpty { edit("Split channels of \(stem.name)", changes) }
    }

    func move(_ from: IndexSet, to place: Int, in list: Item) {
        var rows = rows(in: list)
        let moved = Set(from.map { rows[$0].id })
        rows.move(fromOffsets: from, toOffset: place)
        guard let first = rows.firstIndex(where: { moved.contains($0.id) }) else { return }
        let order = { (row: Row) in self.project[row.id]?[.order] }
        var last = first > 0 ? order(rows[first - 1]) : nil
        let next = first + moved.count < rows.count ? order(rows[first + moved.count]) : nil
        var changes: [Change] = []
        for row in rows[first..<(first + moved.count)] {
            last = Order.between(last, next)
            changes.append(Change(row.id).setting(.order, last))
        }
        edit(moved.count == 1 ? "Move \(rows[first].track[.name] ?? "")" : "Move \(moved.count) tracks", changes)
    }

    // MARK: Stems

    /// How long the track is, in seconds, going by what's been read of it.
    var length: Double {
        max(transport.length, stems.map(\.end).max() ?? silence(in: track))
    }

    func set<T: FieldValue>(_ field: Field<T>, _ value: T?, of stem: Stem, _ label: String) {
        set(field, value, of: [stem], label)
    }

    func set<T: FieldValue>(_ field: Field<T>, _ value: T?, of stems: [Stem], _ label: String) {
        edit("\(label) \(Self.name(stems))", stems.map { Change($0.id).setting(field, value) })
    }

    /// Where a stem goes if it hasn't outputs of its own.
    func usualOutput(of stem: Stem) -> String {
        guard let route = Routes.shared.route(for: stem.type?.id) else { return stem.isTimecode ? "Not sent" : "Main" }
        let device = transport.device(for: route)
        let numbers =
            device.map { Outputs.shared.title(route.pair, of: $0) } ?? "\(route.pair * 2 + 1)-\(route.pair * 2 + 2)"
        return route.device.map { "\($0) \(numbers)" } ?? numbers
    }

    nonisolated static let trims = -60.0...40.0

    /// `trims` are by stem, in the order they're in.
    func setTrim(_ trims: [Double], of stems: [Stem], _ label: String = "Change trim of") {
        let changes = zip(stems, trims).compactMap { stem, trim in
            stem.clip.map { Change($0.id).setting(.trim, abs(trim - 1) < 0.0005 ? nil : trim) }
        }
        guard !changes.isEmpty, zip(stems, trims).contains(where: { abs($0.trim - $1) >= 0.0005 }) else { return }
        edit("\(label) \(Self.name(stems))", changes)
    }

    func canNormalise(_ stems: [Stem]) -> Bool {
        canEdit && !isNormalising && stems.contains { $0.url != nil && !$0.isTimecode }
    }

    /// Trims each so that its loudest moment is as loud as a file can hold.
    func normalise(_ stems: [Stem]) {
        guard canNormalise(stems) else { return }
        isNormalising = true
        let parts = stems.compactMap { stem in stem.isTimecode ? nil : stem.part.map { (stem.id, $0) } }
        Task {
            let peaks = await Task.detached(priority: .userInitiated) {
                parts.map { (id: $0.0, peak: try? $0.1.peak()) }
            }.value
            isNormalising = false
            // as they are now: one may have been removed, or be another version
            let now = peaks.compactMap { found in
                self.stems.first { $0.id == found.id }.flatMap { stem in
                    found.peak.flatMap { $0 > 0.0001 ? (stem, 1 / Double($0)) : nil }
                }
            }
            guard !now.isEmpty else {
                error = "There's nothing to hear in \(Self.name(stems)), so it can't be normalised."
                return
            }
            setTrim(now.map(\.1), of: now.map(\.0), "Normalise")
        }
    }

    private static func name(_ stems: [Stem]) -> String {
        stems.count == 1 ? stems[0].name : "\(stems.count) stems"
    }

    /// A click chooses a stem, with Command it's added or taken away, and with
    /// Shift so are the ones between.
    func choose(_ stem: Stem, _ keys: NSEvent.ModifierFlags = []) {
        let shown = timecode + stemRows.flatMap { $0.stems }
        if keys.contains(.shift), let from = shown.firstIndex(where: { $0.id == lastStem }),
            let to = shown.firstIndex(where: { $0.id == stem.id })
        {
            chosenStems.formUnion(shown[min(from, to)...max(from, to)].map(\.id))
            return
        }
        if keys.contains(.command) { chosenStems.formSymmetricDifference([stem.id]) } else { chosenStems = [stem.id] }
        lastStem = stem.id
        if chosenStems == [stem.id], let lane = lane(under: stem) { chosenLane = lane.id }
    }

    /// A type's colour is the same in all tracks, and its lanes go with it.
    func setColour(_ colour: String, of stems: [Stem]) {
        let types = Set(stems.compactMap { $0.type?.id })
        let ids = types.sorted() + stems.filter { $0.type == nil }.map(\.id)
        edit("Change colour of \(Self.name(stems))", ids.map { Change($0).setting(.colour, colour) })
    }

    /// Solos these and nothing else. Done again, what was soloed before is.
    func soloOnly(_ stems: [Stem], as name: String) {
        let wanted = Set(stems.map(\.id))
        let now = Set(self.stems.filter(\.isSolo).map(\.id))
        let isBack = now == wanted
        let next = isBack ? soloedBefore.subtracting(wanted) : wanted
        soloedBefore = isBack ? [] : now
        edit(
            isBack ? "Unsolo \(name)" : "Solo only \(name)",
            now.symmetricDifference(next).sorted().map { Change($0).setting(.solo, next.contains($0) ? true : nil) })
    }

    /// Whether the drums are folded into one row. It's for this Mac, not the
    /// project.
    var foldsDrums = UserDefaults.standard.bool(forKey: "foldsDrums") {
        didSet { UserDefaults.standard.set(foldsDrums, forKey: "foldsDrums") }
    }

    /// A row in the list of stems: one, or all the drums where the first of
    /// them is.
    enum StemGroup: Identifiable {
        case stem(Stem)
        case drums([Stem])
        var id: String {
            switch self {
            case .stem(let stem): stem.id
            case .drums: "drums"
            }
        }
        var isMain: Bool { if case .stem(let stem) = self { stem.isMain } else { false } }
        var stems: [Stem] {
            switch self {
            case .stem(let stem): [stem]
            case .drums(let stems): stems
            }
        }
    }

    /// The stems that take up one line. It's for this Mac, not the project.
    private(set) var collapsedStems = Set(UserDefaults.standard.stringArray(forKey: "collapsedStems") ?? []) {
        didSet { UserDefaults.standard.set(collapsedStems.sorted(), forKey: "collapsedStems") }
    }

    /// Collapses a stem, or opens it out again, and all the others with it if
    /// they're wanted too.
    func collapse(_ stem: Stem, all: Bool = false) {
        let ids = all ? Set(stems.filter { !$0.isTimecode }.map(\.id)) : [stem.id]
        if collapsedStems.contains(stem.id) { collapsedStems.subtract(ids) } else { collapsedStems.formUnion(ids) }
        openedBySolo.subtract(ids)
    }

    /// Whether soloing a collapsed stem opens it out until it's unsoloed. It's
    /// for this Mac, not the project.
    var expandsSoloed = UserDefaults.standard.object(forKey: "expandsSoloed") as? Bool ?? true {
        didSet { UserDefaults.standard.set(expandsSoloed, forKey: "expandsSoloed") }
    }
    /// The ones to collapse again. One opened or collapsed by hand since is
    /// left as it is.
    @ObservationIgnored private var openedBySolo: Set<String> = []

    private func expandSoloed(from before: Set<String>, to now: Set<String>) {
        let done = openedBySolo.intersection(before.subtracting(now))
        if !done.isEmpty {
            openedBySolo.subtract(done)
            collapsedStems.formUnion(done)
        }
        guard expandsSoloed else { return }
        let opening = collapsedStems.intersection(now.subtracting(before))
        if !opening.isEmpty {
            openedBySolo.formUnion(opening)
            collapsedStems.subtract(opening)
        }
    }

    var triedFades: TriedFades?
    /// How tall the stems are, from 0 to 1 with the usual height half way.
    var stemSize = UserDefaults.standard.object(forKey: "stemSize") as? Double ?? 0.5 {
        didSet { UserDefaults.standard.set(stemSize, forKey: "stemSize") }
    }
    /// As tall as one that's collapsed at the least, and three times the usual
    /// at the most.
    var stemHeight: Double {
        let (least, usual) = (30.0, 76.0)
        let far = stemSize * 2 - 1
        return (usual * pow(far < 0 ? usual / least : 3, far)).rounded()
    }
    /// Too short for a fader, so they're laid out as collapsed ones are.
    var areStemsShort: Bool { stemHeight < 58 }

    func isSmall(_ place: LanePlace) -> Bool { areStemsShort || isCollapsed(place) }

    func isCollapsed(_ place: LanePlace) -> Bool {
        if case .stem(let id) = place { collapsedStems.contains(id) } else { false }
    }

    var timecode: [Stem] { stems.filter(\.isTimecode) }

    /// All but the timecode, with Main first as it stays put above the rest.
    var stemRows: [StemGroup] {
        let stems = stems.filter(\.isMain) + stems.filter { !$0.isTimecode && !$0.isMain }
        let place = { (stem: Stem) in stem.type.flatMap { StemType.kit.firstIndex(of: $0.id) } }
        let kit = stems.enumerated().filter { place($0.element) != nil }
            .sorted { (place($0.element)!, $0.offset) < (place($1.element)!, $1.offset) }.map(\.element)
        // in the order of a kit, until they're put in another
        let isOwn = track?[.ordersDrums] == true
        guard kit.count > 1 else { return stems.map(StemGroup.stem) }
        var hasKit = false
        return stems.compactMap { stem in
            guard place(stem) != nil else { return .stem(stem) }
            defer { hasKit = true }
            return hasKit ? nil : .drums(isOwn ? stems.filter { place($0) != nil } : kit)
        }
    }

    /// Where a lane is shown.
    enum LanePlace: Hashable {
        case top
        /// Under a stem.
        case stem(String)
        /// Under all the drums.
        case drums
    }

    /// A lane is under the first stem of the type it's linked to. A drum the
    /// track has no stem for is under the drums. With neither it's at the top.
    /// One that's been put somewhere else is there.
    func place(of lane: Lane) -> LanePlace { place(of: lane, below: lane.item[.below]) }

    func place(of lane: Lane, below: String?) -> LanePlace {
        let named = below.flatMap(Self.stemName)
        if let named, let stem = stem(called: named) {
            let isFolded =
                foldsDrums && stemRows.contains { $0.id == "drums" && $0.stems.contains { $0.id == stem.id } }
            return isFolded ? .drums : .stem(stem.id)
        }
        // in a track with no stem of that name, it's with its type
        guard let type = (named == nil ? below : nil) ?? lane.item[.stemType], type != "top" else { return .top }
        let isDrum = StemType.kit.contains(type)
        let isGrouped = stemRows.contains { if case .drums = $0 { true } else { false } }
        let there = { (type: String) in self.stems.first { !$0.isTimecode && $0.type?.id == type } }
        if isDrum, isGrouped, foldsDrums { return .drums }
        if let stem = there(type) ?? (isDrum ? there("drums") : nil) { return .stem(stem.id) }
        return isDrum && isGrouped ? .drums : .top
    }

    /// A stem's name, from what a lane that's with it has as its `below`.
    static func stemName(_ below: String) -> String? {
        below.hasPrefix("stem:") ? String(below.dropFirst("stem:".count)) : nil
    }

    func stem(called name: String) -> Stem? {
        stems.first { !$0.isTimecode && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    /// The curves are after the rest.
    func lanes(at place: LanePlace) -> [Lane] {
        let here = lanes.filter { !hiddenLanes.contains($0.id) && self.place(of: $0) == place }
        return here.filter { !$0.isCurve } + here.filter(\.isCurve)
    }

    /// Those with nothing in for this track, unless they've been asked for.
    var hiddenLanes: Set<String> { showsEmptyLanes ? [] : Set(lanes.map(\.id)).subtracting(keptLanes) }

    /// With none to be seen it stays as it was, for a new track's first marker.
    private func chooseShownLane() {
        let hidden = hiddenLanes
        if let chosen = chosenLane, !hidden.contains(chosen), lanes.contains(where: { $0.id == chosen }) { return }
        if let shown = lanes.first(where: { !hidden.contains($0.id) }) {
            chosenLane = shown.id
        } else if !lanes.contains(where: { $0.id == chosenLane }) {
            chosenLane = lanes.first?.id
        }
    }

    /// Its lane is shown from now on, until another track is.
    func keep(_ lane: String) { keptLanes.insert(lane) }

    func show(_ lane: Lane) {
        keep(lane.id)
        chosenLane = lane.id
    }

    @ObservationIgnored let arranger = Arranger()

    /// The parts of the timeline that have lanes in, as a drag can go from one
    /// to another.
    @ObservationIgnored let laneViews = NSHashTable<LanesView>.weakObjects()
    /// Their lines over the waveforms, which follow a drag.
    @ObservationIgnored let lineViews = NSHashTable<LaneLinesView>.weakObjects()
    /// What flashes as the playhead passes a marker: these are `Flashing`.
    @ObservationIgnored let flashing = NSHashTable<AnyObject>.weakObjects()

    /// The stem the lyrics go under, if there's one of only the vocals.
    var sung: Stem? { stems.first { $0.type?.id == "vocals" && !$0.isVideo } }

    func unsolo() {
        let soloed = stems.filter(\.isSolo)
        guard !soloed.isEmpty else { return }
        edit("Unsolo \(Self.name(soloed))", soloed.map { Change($0.id).setting(.solo, nil) })
    }

    /// Mutes or solos some stems together, or undoes that if they all are.
    func toggle(_ field: Field<Bool>, of stems: [Stem], as name: String, _ on: String, _ off: String) {
        let isMute = field == .muted
        let isOn = stems.allSatisfy { isMute ? $0.isMuted : $0.item[field] == true }
        edit(
            "\(isOn ? off : on) \(name)",
            stems.map { stem in
                let change = Change(stem.id).setting(field, isOn ? nil : true)
                // muting one that's soloed has to be heard
                return isMute && !isOn && stem.isSolo ? change.setting(.solo, nil) : change
            })
    }

    func setType(_ type: StemType?, of stems: [Stem]) {
        var changes = stems.map { Change($0.id).setting(.stemType, type?.id) }
        if let type, project[type.id] == nil { changes.append(type.change) }
        edit("Change stem of \(Self.name(stems))", changes)
    }

    /// Whether waveforms are coloured by what's low, middle and high, rather
    /// than by stem. It's for this Mac, not the project.
    var isColoured = UserDefaults.standard.bool(forKey: "colouredWaveforms") {
        didSet { UserDefaults.standard.set(isColoured, forKey: "colouredWaveforms") }
    }

    /// Reads a stem's waveform, if it hasn't been. The project keeps it, so
    /// it's only made once.
    func readPeaks(of stem: Stem) async {
        guard let media = stem.media, peaks[stem.source] == nil else { return }
        let saved = file.waveform(of: media, channels: stem.channels)
        let read = try? await Peaks.read(stem.url, channels: stem.channels, saved: saved, saves: canKeep)
        if let read { peaks[stem.source] = read }
    }

    /// A stem's own part of its file's waveform, if that's been read.
    func peaks(of stem: Stem) -> Peaks? {
        peaks[stem.source].map { $0.of(MediaPart(URL(filePath: "/"), clip: stem.clip)) }
    }

    /// The timecode in a stem, by where it is in the track.
    func timecodeRuns(of stem: Stem) -> [TimecodeRun]? {
        timecodeRuns[stem.source].map { TimecodeRun.runs($0, in: MediaPart(URL(filePath: "/"), clip: stem.clip)) }
    }

    /// Reads the timecode in a stem, if it hasn't been.
    func readTimecode(of stem: Stem) async {
        guard let url = stem.url, timecodeRuns[stem.source] == nil else { return }
        guard let runs = try? await TimecodeRun.read(url, channels: stem.channels) else { return }
        timecodeRuns[stem.source] = runs
    }

    /// A version being listened to, rather than the track's own.
    @ObservationIgnored var versionHeard: String?
    /// The one that was heard before it.
    @ObservationIgnored var versionBefore: String?
    var comparing: Comparing?
    /// Asking which tracks are where in a show.
    var splitsShow = false
    var isLiningUp = false
    func reloadTrack() { trackChanged() }
    func state(of media: Item) -> ProjectFile.MediaState { file.find(media) }
    func linked(_ media: Item) -> URL? { file.linked(media) }
    func relinked(_ media: Item, to url: URL) throws -> Change? { try file.relink(media, to: url) }
    func url(of media: Item) -> URL? { if case .found(let url) = file.find(media) { url } else { nil } }
    func waveform(of media: Item, channels: [Int]?) -> URL? { file.waveform(of: media, channels: channels) }

    func stems(of track: Item) -> [Stem] {
        let version = version(of: track)
        let clips = Dictionary(
            project.all(.clip, of: .version, version).map { ($0[.stem], $0) }
        ) { first, _ in first }
        // A stem with nothing in this version isn't missing if it's in another.
        let others = project.versions(of: track.id).filter { $0.id != version }
        let elsewhere = Set(others.flatMap { project.all(.clip, of: .version, $0.id) }.compactMap { $0[.stem] })
        return project.all(.stem, of: .track, track.id).sorted(by: .order).compactMap { stem in
            if clips[stem.id] == nil, elsewhere.contains(stem.id) { return nil }
            let media = clips[stem.id]?[.media].flatMap { project[$0] }
            return Stem(
                item: stem, type: stem[.stemType].flatMap { project[$0] }, media: media, clip: clips[stem.id],
                state: media.map(file.find) ?? .missing)
        }
    }

    private func trackChanged() {
        let track = track
        let given = Set(StemType.all.map(\.id))
        ownTypes = project.all(.stemType).filter { !given.contains($0.id) }.sorted(by: .order).compactMap(StemType.init)
        let isAnother = track?.id != shown
        if isAnother {
            shown = track?.id
            (chosenMarkers, chosenPoints) = ([], [])
            keptLanes = []
            chosenStems = []
            soloedBefore = []
            (versionHeard, versionBefore) = (nil, nil)
            comparing?.work?.cancel()
            comparing = nil
            chosenSection = nil
            chosenTempo = nil
            tempoAsked = nil
            taps = Taps()
            chosenNote = nil
            chosenLyric = nil
            lyricToEdit = nil
            noteTime = nil
            lastLoop = nil
            cancelFinding()
            transport.loop = nil
            view.fit()
        }
        let soloed = Set(stems.filter(\.isSolo).map(\.id))
        stems = track.map(stems(of:)) ?? []
        if !isAnother { expandSoloed(from: soloed, to: Set(stems.filter(\.isSolo).map(\.id))) }
        let gone = chosenStems.subtracting(stems.map(\.id))
        if !gone.isEmpty { chosenStems.subtract(gone) }
        // first, or the timeline is as long as the last track
        transport.start = startTimecode
        transport.load(stems, track: track?.id, silence: silence(in: track))
        readMarkers(of: track)
    }

    /// How long a track with no audio is: room for all that's in it, in whole
    /// minutes so that it seldom changes.
    func silence(in track: Item?) -> Double {
        guard let track else { return 0 }
        let last =
            [Kind.marker, .section, .note, .tempo, .lyric, .pattern, .point].flatMap {
                project.all($0, of: .track, track.id)
            }
            .map { max(($0[.time]?.seconds ?? 0) + ($0[.length]?.seconds ?? 0), $0[.end]?.seconds ?? 0) }.max() ?? 0
        return max(300, ((last + 30) / 60).rounded(.up) * 60)
    }

    private func readSections(of track: Item?) {
        guard let track else {
            (sections, notes, lyrics) = ([], [], [])
            return
        }
        let starts = project.all(.section, of: .track, track.id).compactMap { item in item[.time].map { (item, $0) } }
            .sorted { ($0.1, $0.0.id) < ($1.1, $1.0.id) }
        let numbers = CueNumber.fill(starts.map { $0.0[.number] ?? "" })
        sections = starts.enumerated().map { place, start in
            let next = place + 1 < starts.count ? starts[place + 1].1 : Ticks(seconds: length)
            return TrackSection(item: start.0, number: numbers[place], time: start.1, end: max(start.1, next))
        }
        notes = project.all(.note, of: .track, track.id).map(Note.init).sorted {
            ($0.time ?? Ticks(-1), $0.id) < ($1.time ?? Ticks(-1), $1.id)
        }
        readLyrics()
        if let chosen = chosenSection, !sections.contains(where: { $0.id == chosen }) { chosenSection = nil }
    }

    private func workOutRepeats() {
        let found = track.map { project.all(.pattern, of: .track, $0.id).compactMap(Pattern.init) } ?? []
        if found.isEmpty, patterns.all.isEmpty, dragged?.pattern == nil { return }
        let known = Set(lanes.map(\.id))
        patterns = Patterns(
            found.filter { known.contains($0.lane) }.map { dragged?.pattern?.id == $0.id ? dragged!.pattern! : $0 }
                // one that's only being made
                + [dragged?.pattern].compactMap { $0 }.filter { $0.id.isEmpty },
            tempo)
        let originals = Dictionary(markers.map { ($0.id, $0) }) { first, _ in first }
        repeats = patterns.repeats(
            of: markers.map { marker in
                let isDragged = dragged?.markers.contains(marker.id) == true
                let length = isDragged ? dragged?.length : nil
                return (
                    marker.id, marker.lane, isDragged ? marker.time + dragged!.by : marker.time,
                    length ?? Ticks(seconds: marker.length)
                )
            }
        ).compactMap { hit in
            originals[hit.marker].map {
                var marker = Marker($0.item, lane: $0.lane, time: hit.time, length: hit.length)
                marker.isRepeat = true
                return marker
            }
        }
    }

    /// The same numbers as grandMA3 is sent.
    private func countStacks() {
        var new: [String: StackCue] = [:]
        let played = lanes.contains(where: \.isStack) ? played : []
        for lane in lanes where lane.isStack {
            let hits = played.filter { $0.lane == lane.id }
            var sheet = TrackSheet.Lane(name: lane.name)
            sheet.markers = hits.map { hit in
                var marker = TrackSheet.Marker(
                    number: hit.item[.number] ?? "", name: hit.name, time: hit.time,
                    length: Ticks(seconds: hit.length))
                (marker.fades, marker.hit) = (fades(of: hit), hit.id)
                return marker
            }
            for (hit, cue) in zip(hits, sheet.stackCues) where new[hit.id] == nil { new[hit.id] = cue }
        }
        if new != stackCues { stackCues = new }
    }

    private func readCurves(of track: Item?, in lanes: Set<String>) {
        var new: [String: [CurveDot]] = [:]
        for item in track.map({ project.all(.point, of: .track, $0.id) }) ?? [] {
            guard let point = CurvePoint(item), let lane = item[.lane], lanes.contains(lane) else { continue }
            new[lane, default: []].append(CurveDot(id: item.id, point: point))
        }
        for lane in new.keys { new[lane]!.sort { ($0.point.time, $0.id) < ($1.point.time, $1.id) } }
        if new != curves { curves = new }
        let there = Set(new.values.joined().map(\.id))
        if !chosenPoints.isSubset(of: there) { chosenPoints.formIntersection(there) }
    }

    private func readMarkers(of track: Item?) {
        let map = TempoMap(track.map { project.all(.tempo, of: .track, $0.id).compactMap(Tempo.init) } ?? [])
        if map != tempo { tempo = map }
        transport.tempo = map
        let colours = project.laneColours
        lanes = project.all(.lane).sorted(by: .order).map { Lane(item: $0, colour: colours[$0.id] ?? Colours.plain) }
        let known = Set(lanes.map(\.id))
        markers =
            track.map { track in
                project.all(.marker, of: .track, track.id).compactMap { item in
                    // One whose lane hasn't synced yet waits for it, and one
                    // whose lane was removed went with it.
                    guard let time = item[.time], let lane = item[.lane], known.contains(lane) else { return nil }
                    return Marker(item, lane: lane, time: time, length: project.length(of: item, at: time, map))
                }.sorted { ($0.time, $0.id) < ($1.time, $1.id) }
            } ?? []
        chosenMarkers.formIntersection(markers.map(\.id))
        readCurves(of: track, in: known)
        let used = Set(markers.map(\.lane)).union(curves.keys)
        if !used.isSubset(of: keptLanes) { keptLanes.formUnion(used) }
        chooseShownLane()
        workOutRepeats()
        countStacks()
        if let chosen = chosenTempo, !tempo.points.contains(where: { $0.id == chosen }) { chosenTempo = nil }
        readSections(of: track)
        transport.cues = timedCues
        // Room to see one that's past the end of the audio.
        let last = max(played.last?.time.seconds ?? 0, sections.last?.time.seconds ?? 0)
        view.length = last > length ? last + 1 : length
    }

    // MARK: Changes

    var undoLabel: String? { isImporting || looking != nil || isLocked ? nil : file.undoLabel }
    var redoLabel: String? { isImporting || looking != nil || isLocked ? nil : file.redoLabel }

    func undo() { change { _ = try file.undo() } }
    func redo() { change { _ = try file.redo() } }

    func edit(_ label: String, _ changes: [Change]) {
        change {
            try file.introduce(as: NSFullUserName())
            _ = try file.perform(label, changes)
        }
    }

    private func change(_ body: () throws -> Void) {
        guard !isImporting else { return }
        // most of what changes things is greyed out, and nothing pops up in a show
        guard !isLocked else { return NSSound.beep() }
        guard looking == nil else {
            error = "This is the project as it was. Go back to it, or return to now, to make changes."
            return
        }
        do { try body() } catch { self.error = Self.say(error) }
        update()
    }

    /// The history's own, which it makes from what it was.
    func changeHistory(_ body: (ProjectFile) throws -> Edit?) { change { _ = try body(file) } }

    func show(past edit: Edit?) {
        guard edit != looking else { return }
        looking = edit
        update()
    }

    func details(of edit: Edit) -> EditDetails {
        let before = file.project(before: edit)
        return EditDetails(edit, before: { before[$0] }, after: file.project(after: edit))
    }

    @ObservationIgnored private var summaries = EditSummaries()
    func summary(of edit: Edit) -> String? {
        summaries.read(history)
        return summaries[edit]
    }

    /// Reads what others have added, and looks again for media that was
    /// missing.
    func refresh() {
        guard !isImporting else { return }
        let isNew = file.refresh()
        transport.refreshDevices()
        // Audio can turn up, or go, without the project changing.
        let isMoved = stems.contains { ($0.media.map(file.find) ?? .missing) != $0.state }
        if isNew || isMoved || file.problems != problems { update() }
    }

    private func update() {
        project = looking.map(file.project(after:)) ?? file.project
        history = file.edits
        problems = file.problems
        trackChanged()
    }

    static func say(_ error: Error) -> String {
        switch error as? ProjectError {
        case .tooOld: "This was made by an older Markery, which saved projects another way."
        case .notAProject: "This isn't a Markery project, or part of it is missing."
        case .readOnly: "This project was made with a newer Markery, so it can't be changed here."
        case .cannotBeWritten: "The change couldn't be saved."
        case .mediaIsMissing: "The file couldn't be found."
        case .noSuchTrack: "The track has been removed."
        case nil: error.localizedDescription
        }
    }

    // MARK: Importing

    /// Looks through files and folders, then shows what they'd add. With a
    /// track, they're taken to be its stems.
    func offer(_ urls: [URL], to track: Item? = nil, asVersion: Bool = false) {
        guard !isScanning, !isImporting, plan == nil, !urls.isEmpty else { return }
        guard canEdit else {
            if isLocked { NSSound.beep() } else if looking == nil { error = Self.say(ProjectError.readOnly) }
            return
        }
        if let other = urls.first(where: Self.isProject) { return offer(project: other) }
        let sheets = urls.filter { Self.isSheet($0) }
        guard sheets.isEmpty else { return offer(sheets: sheets, to: track) }
        isScanning = true
        Task {
            let scan = await MediaScan(urls)
            isScanning = false
            guard !scan.files.isEmpty else {
                error = "There's no audio or video in \(urls.count == 1 ? urls[0].lastPathComponent : "those files")."
                return
            }
            var plan = ImportPlan(files: scan.files, own: ownTypes)
            if let track {
                plan.join()
                plan.tracks[0].existing = track.id
                match(&plan.tracks[0], asVersion: asVersion)
            }
            unreadable = scan.unreadable
            plan.fillStarts(in: project)
            plan.normalises = Self.normalisesImports
            self.plan = plan
        }
    }

    /// As it was the last time.
    private static var normalisesImports: Bool {
        get { UserDefaults.standard.bool(forKey: "normalisesImports") }
        set { UserDefaults.standard.set(newValue, forKey: "normalisesImports") }
    }

    /// Gives all of a track's stems the one trim, so they keep their balance.
    nonisolated private static func normalised(_ plan: ImportPlan) async throws -> ImportPlan {
        var plan = plan
        try await withThrowingTaskGroup(of: (Int, Float).self) { group in
            for (place, track) in plan.tracks.enumerated() {
                group.addTask {
                    let peaks = try track.heard.map { stems -> Float in
                        do {
                            return try MediaPart.peak(of: stems.map { ($0.part, Float($0.gain * ($0.trim ?? 1))) })
                        } catch is AudioError {
                            return 0  // the import says so, if it matters there
                        }
                    }
                    return (place, peaks.max() ?? 0)
                }
            }
            for try await (place, peak) in group where peak > 0.0001 {
                let trim = min(1 / Double(peak), pow(10, trims.upperBound / 20))
                for stem in plan.tracks[place].stems.indices
                where plan.tracks[place].stems[stem].stemType != StemType.timecode.id {
                    let now = (plan.tracks[place].stems[stem].trim ?? 1) * trim
                    plan.tracks[place].stems[stem].trim = abs(now - 1) < 0.0005 ? nil : now
                }
            }
        }
        return plan
    }

    /// Finds what each stem is a new version of, and whether they all are.
    func match(_ planned: inout ImportPlan.Track, asVersion: Bool = false) {
        planned.match(in: project)
        planned.into = planned.existing.flatMap { project[$0] }.map(version(of:))
        let isVersion = asVersion || planned.looksLikeVersion
        planned.version = planned.existing.flatMap { track in
            isVersion && planned.sheet == nil ? .init(name: project.nextVersion(of: track)) : nil
        }
    }

    /// The same, when another track is chosen for it in the sheet.
    func rematch(_ planned: inout ImportPlan.Track) {
        match(&planned)
        planned.start = plan?.start(of: planned, own: planned.existing.flatMap { project[$0] }) ?? ""
    }

    /// Looks for the audio of what's been read from another program, then shows
    /// it all.
    func offer(_ sheets: [TrackSheet], to track: Item?) {
        guard !isScanning, !isImporting, plan == nil, !sheets.isEmpty else { return }
        isScanning = true
        Task {
            var plan = ImportPlan(tracks: [])
            unreadable = []
            var taken: Set<String> = []
            let (plain, timed) = (plainTracks, Set(project.all(.tempo).compactMap { $0[.track] }))
            for sheet in sheets {
                // With audio of its own it's a track of its own, unless it says
                // which it is. One of several goes with the track of its name.
                let own: Item? =
                    !sheet.source.isEmpty
                    ? Self.track(for: sheet, of: plain.filter { !taken.contains($0.id) })
                    : !sheet.stems.isEmpty ? nil : sheets.count == 1 ? track : self.track(named: sheet.name)
                // and then it has its audio already
                let scan = await MediaScan(own == nil || sheet.source.isEmpty ? sheet.stems.map(\.url) : [])
                unreadable += scan.unreadable
                var tracks = ImportPlan(sheet: sheet, files: scan.files, into: own, own: ownTypes).tracks
                if let own, !sheet.source.isEmpty {
                    taken.insert(own.id)
                    // it may be here for its audio alone so far
                    if own[.startTimecode] == nil, sheet.start != nil { tracks[0].parts.insert(.start) }
                    if !sheet.tempo.isEmpty, !timed.contains(own.id) {
                        tracks[0].parts.insert(.tempo)
                    }
                }
                plan.tracks += tracks
            }
            isScanning = false
            plan.fillStarts(in: project)
            self.plan = plan
        }
    }

    /// `then` is given what it added, or nil if it couldn't.
    /// What's asked for from outside isn't remembered for the next.
    func performImport(isRemote: Bool = false, then: @escaping @MainActor (Edit?) -> Void = { _ in }) {
        guard let plan, !isImporting else { return then(nil) }
        let before = Set(project.all(.track).map(\.id))
        if !isRemote { Self.normalisesImports = plan.normalises }
        perform(plan) { [self] edit in
            self.plan = nil
            defer { then(edit) }
            guard let edit else { return }
            let rows: [Row] = lists.flatMap { self.rows(in: $0) } + loose
            let added =
                rows.first { !before.contains($0.track.id) }
                ?? rows.first { $0.track.id == plan.tracks.first?.existing }
            if let added { selection = added.id }
            if plan.tracks.count == 1, plan.tracks[0].version != nil {
                // the new one, with the one before to go back to
                (versionBefore, versionHeard) = (plan.tracks[0].into, nil)
                layout.show(.versions)
            }
            if plan.tracks.contains(where: { $0.stems.contains(where: \.file.isVideo) }) { layout.show(.video) }
            // They were added in the order they're in the plan.
            let stems = edit.set.filter { $0.fields["kind"] == .string(Kind.stem.rawValue) }.map(\.id)
            let wholes = plan.tracks.flatMap { track in track.added.map { track.splits && $0.id == track.whole?.id } }
            splitQueue += zip(stems, wholes).filter(\.1).map(\.0)
            let sung = plan.tracks.flatMap { track in track.added.map { _ in track.transcribes } }
            for track in zip(stems, sung).filter(\.1).compactMap({ project[$0.0]?[.track] })
            where !lyricQueue.contains(track) { lyricQueue.append(track) }
            splitNext()
            transcribeNext()
            for stem in plan.tracks.flatMap(\.stems) {
                let media = project.all(.media).filter { linked($0) == stem.file.url.standardizedFileURL }
                if let size = stem.smaller { shrink(media, to: size) }
            }
            // a camera and a desk weren't started together
            if track?[.show] == true, plan.tracks.count == 1, plan.tracks[0].sheet == nil { lineUp() }
        }
    }

    /// Does an import, then says what it added, or nil if it couldn't.
    func perform(_ plan: ImportPlan, then: @escaping @MainActor (Edit?) -> Void) {
        importing(
            { file, list, progress in
                let ready = plan.normalises ? try await Self.normalised(plan) : plan
                return try file.perform(ready, into: list, progress: progress)
            }, then: then)
    }

    /// Has something added away from the main thread, with the project to
    /// itself. `work` is given the list new tracks go in, and says how many
    /// files are done.
    func importing(
        _ work: @escaping @Sendable (ProjectFile, String?, @Sendable (Int) throws -> Void) async throws -> Edit?,
        then: @escaping @MainActor (Edit?) -> Void
    ) {
        guard !isImporting, !isLocked else { return }
        imported = 0
        let list = currentList?.id
        let person = NSFullUserName()
        importing = Task {
            nonisolated(unsafe) let file = file
            let finished = { @MainActor @Sendable (done: Int) in if self.imported != nil { self.imported = done } }
            let work = Task.detached { () -> Result<Edit?, Error> in
                do {
                    try file.introduce(as: person)
                    let edit = try await work(file, list) { done in
                        try Task.checkCancellation()
                        Task { await finished(done) }
                    }
                    return .success(edit)
                } catch { return .failure(error) }
            }
            let result = await work.cancellable()
            imported = nil
            importing = nil
            update()
            switch result {
            case .success(let edit): then(edit)
            case .failure(let error):
                if !(error is CancellationError) { self.error = Self.say(error) }
                then(nil)
            }
        }
    }

    func cancelImport() { if isImporting { importing?.cancel() } else { plan = nil } }
}

extension Task where Failure == Never {
    /// The value, cancelling this when the task waiting for it is cancelled.
    func cancellable() async -> Success {
        await withTaskCancellationHandler {
            await value
        } onCancel: {
            cancel()
        }
    }
}
