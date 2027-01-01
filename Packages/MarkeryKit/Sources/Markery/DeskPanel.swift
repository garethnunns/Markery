import MarkeryFormats
import MarkeryModel
import SwiftUI

/// What each lane becomes in grandMA3, by its id. It's for this Mac.
@MainActor @Observable final class DeskStyles {
    static let shared = DeskStyles(.standard)
    @ObservationIgnored private let defaults: UserDefaults
    private var chosen: [String: String]

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        chosen = defaults.dictionary(forKey: "grandMA3Lanes") as? [String: String] ?? [:]
    }

    /// Apart for each kind, as it may have been another when it was chosen.
    private static func key(_ lane: Lane) -> String {
        lane.id + (lane.isCurve ? " curve" : lane.isStack ? " stack" : "")
    }

    /// A `GrandMA3.Style`, or `none`.
    func style(of lane: Lane, _ synced: GrandMA3.Synced?) -> String {
        if let own = chosen[Self.key(lane)] { return own }
        if lane.isCurve { return "fader" }
        if lane.isStack { return "stack" }
        return synced?.style(of: lane.id)?.rawValue
            ?? (StemType.kit.contains(lane.item[.stemType] ?? "") ? "hits" : "cues")
    }

    func set(_ style: String, for lane: Lane) {
        chosen[Self.key(lane)] = style
        defaults.set(chosen, forKey: "grandMA3Lanes")
    }

    /// By the lanes' `styleKey`s, without those that are left out.
    func all(of lanes: [Lane], _ synced: GrandMA3.Synced?) -> [String: GrandMA3.Style] {
        Dictionary(
            lanes.compactMap { lane in
                GrandMA3.Style(rawValue: style(of: lane, synced)).map {
                    (lane.isCurve ? lane.name + " (curve)" : lane.name, $0)
                }
            }
        ) { $1 }
    }

    /// What a lane can be.
    struct Choices: View {
        let lane: Lane
        /// By all tracks, as this one has no short name.
        let isShared: Bool

        var body: some View {
            if lane.isCurve {
                Text(isShared ? "A Temp fader, for all tracks" : "A Temp fader").tag("fader")
            } else {
                if lane.isStack { Text("Hits and offs").tag("stack") }
                Text("A cue for each marker").tag("cues")
                Text(isShared ? "One cue, for all tracks" : "One cue").tag("hits")
            }
        }
    }
}

extension Document {
    /// What the track is called in grandMA3, and where it goes there.
    var desk: Desk { track.flatMap { Desk.all(in: project)[$0.id] } ?? Desk() }

    /// The track as it goes to grandMA3, with its names there.
    var deskSheet: TrackSheet? {
        var sheet = sheet
        sheet?.desk = desk
        return sheet
    }

    /// Those with something in for this track.
    var deskLanes: [Lane] {
        let used = Set(markers.map(\.lane))
        return lanes.filter { used.contains($0.id) || !curves[$0.id, default: []].isEmpty }
    }

    /// Puts one of the track's sequences on an executor, or on none with 0. What
    /// was there goes where it came from. The rest are kept where they are.
    func seat(_ source: String, on executor: Int, among seats: [String: Int]) {
        guard canEdit, let track, let from = seats[source], from != executor, executor >= 0 else { return }
        var seats = seats
        if executor > 0, let other = seats.first(where: { $0.value == executor })?.key { seats[other] = from }
        seats[source] = executor
        keep(seats, of: track, executor == 0 ? "Take off grandMA3 page" : "Move on grandMA3 page")
    }

    /// The sections on 201, lyrics on 202, curves from 301, and the rest from 101.
    func seatAll(_ tracks: [GrandMA3.Track], around taken: Set<Int>) {
        guard canEdit, let track else { return }
        keep(Desk.seats(tracks.map(\.seated), kept: [:], around: taken), of: track, "Assign executors")
    }

    /// With those of lanes that are left out for now.
    private func keep(_ seats: [String: Int], of track: Item, _ label: String) {
        let all = desk.executors.merging(seats) { $1 }
        guard all != desk.executors else { return }
        edit(label, [Change(track.id).setting(.deskExecutors, Desk.written(all))])
    }
}

/// Where the executors are drawn: rows of 15 as they are on a console, with the
/// keys at the bottom.
struct DeskGrid {
    static let rows = [401, 301, 201, 101]
    static let columns = 15
    static let (gap, height, least) = (4.0, 64.0, 62.0)
    /// How many come before the first column: 15 for the second wing.
    var first = 0
    var width: Double

    init(first: Int = 0, room: Double) {
        self.first = first
        width = max(Self.least, (room - Self.gap * Double(Self.columns - 1)) / Double(Self.columns))
    }

    var size: CGSize {
        CGSize(
            width: (width + Self.gap) * Double(Self.columns) - Self.gap,
            height: (Self.height + Self.gap) * Double(Self.rows.count) - Self.gap)
    }

    func frame(of executor: Int) -> CGRect? {
        guard let row = Self.rows.firstIndex(where: { ($0..<$0 + 90).contains(executor) }) else { return nil }
        let column = executor - Self.rows[row] - first
        guard (0..<Self.columns).contains(column) else { return nil }
        return CGRect(
            x: Double(column) * (width + Self.gap), y: Double(row) * (Self.height + Self.gap), width: width,
            height: Self.height)
    }
}

/// The track's page in grandMA3: what's going on which executor, to move about.
struct DeskPanel: View {
    let document: Document
    @AppStorage("grandMA3Address") private var address = "127.0.0.1"
    @AppStorage("grandMA3Sections") private var sendsSections = true
    @AppStorage("grandMA3Lyrics") private var sendsLyrics = true
    private let styles = DeskStyles.shared
    /// What grandMA3 has, if it can be reached.
    @State private var page: GrandMA3.Page?
    @State private var isLooking = true
    @State private var looks = 0
    @State private var wing = 0
    @State private var opened: String?

    private var synced: GrandMA3.Synced? { GrandMA3.Synced(text: document.track?[.deskSynced]) }

    private var tracks: [GrandMA3.Track] {
        guard let sheet = document.deskSheet else { return [] }
        let synced = synced
        return GrandMA3.tracks(
            sheet, sections: sendsSections, lyrics: sendsLyrics, styles: styles.all(of: document.deskLanes, synced),
            since: synced)
    }

    var body: some View {
        let desk = document.desk
        let tracks = tracks
        let seats = GrandMA3.seats(tracks, kept: desk.executors, on: page)
        let others = page?.others(than: tracks) ?? [:]
        let lanes = Dictionary(document.lanes.map { ($0.id, $0) }) { first, _ in first }
        VStack(spacing: 0) {
            heading(desk, tracks, others)
            Divider()
            GeometryReader { space in
                let grid = DeskGrid(first: wing * DeskGrid.columns, room: space.size.width - 20)
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 12) {
                        ZStack(alignment: .topLeading) {
                            ForEach(DeskGrid.rows, id: \.self) { row in
                                ForEach(0..<DeskGrid.columns, id: \.self) { column in
                                    let executor = row + grid.first + column
                                    Slot(executor: executor, other: others[executor]) { source in
                                        guard others[executor] == nil else { return false }
                                        return drop(source, on: executor, seats)
                                    }
                                    .placed(grid.frame(of: executor))
                                }
                            }
                            Lights(document: document, tracks: tracks, seats: seats, grid: grid, lanes: lanes)
                                .frame(width: grid.size.width, height: grid.size.height).allowsHitTesting(false)
                            ForEach(tracks, id: \.source) { track in
                                if let frame = grid.frame(of: seats[track.source] ?? 0) {
                                    tile(track, lanes[track.source], seats, others).placed(frame)
                                }
                            }
                        }
                        .frame(width: grid.size.width, height: grid.size.height, alignment: .topLeading)
                        off(tracks.filter { seats[$0.source] == 0 }, lanes, seats, others, grid)
                    }
                    .padding(10)
                    .frame(minHeight: space.size.height, alignment: .top)
                }
            }
        }
        .task(id: "\(document.track?.id ?? "") \(address) \(desk.name) \(desk.page ?? 0) \(synced?.at ?? 0) \(looks)") {
            await look()
        }
    }

    private func heading(_ desk: Desk, _ tracks: [GrandMA3.Track], _ others: [Int: String]) -> some View {
        HStack(spacing: 10) {
            Text(page?.name ?? desk.name).font(.headline).lineLimit(1)
            Text(where: page, isLooking).foregroundStyle(.secondary).lineLimit(1)
            Button("Look Again", systemImage: "arrow.clockwise") { looks += 1 }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("See what's on the page in grandMA3 now")
            Spacer(minLength: 0)
            if !document.lyrics.isEmpty {
                Toggle("Lyrics", isOn: $sendsLyrics).toggleStyle(.checkbox)
                    .help("Send the lyrics to grandMA3, with a cue for each line")
            }
            Picker("Executors", selection: $wing) {
                ForEach(0..<6, id: \.self) { Text("\($0 * 15 + 1)-\($0 * 15 + 15)").tag($0) }
            }
            .labelsHidden().fixedSize().help("Which wing of executors to show")
            Button("Auto Assign") { document.seatAll(tracks, around: Set(others.keys)) }
                .help("Sections on 201, lyrics on 202, curves from 301, and the rest from 101")
                .disabled(!document.canEdit || tracks.isEmpty)
            Button("Sync…") { document.exchange = .grandMA3 }.disabled(!document.canEdit)
        }
        .controlSize(.small).padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func drop(_ source: String, on executor: Int, _ seats: [String: Int]) -> Bool {
        guard document.canEdit, seats[source] != nil else { return false }
        document.seat(source, on: executor, among: seats)
        return true
    }

    private func colour(_ lane: Lane?) -> Color { Color(hex: lane?.colour ?? Colours.plain) }

    private func tile(
        _ track: GrandMA3.Track, _ lane: Lane?, _ seats: [String: Int], _ others: [Int: String]
    ) -> some View {
        let executor = seats[track.source] ?? 0
        return Tile(
            track: track, executor: executor, number: number(of: track), colour: colour(lane), other: others[executor]
        )
        .onTapGesture { opened = track.source }
        .draggable(track.source) { Text(Tile.name(track)).padding(6) }
        .dropDestination(for: String.self) { sources, _ in
            guard let source = sources.first, others[executor] == nil else { return false }
            return drop(source, on: executor, seats)
        }
        .popover(isPresented: Binding(get: { opened == track.source }, set: { if !$0 { opened = nil } })) {
            DeskTileEditor(
                document: document, track: track, lane: lane, synced: synced, seats: seats, others: others)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityAction { opened = track.source }
    }

    /// Its number in grandMA3, if it's known.
    private func number(of track: GrandMA3.Track) -> Int? {
        synced?.number(of: track.source) ?? page?.on.values.first { $0.name == track.sequence }?.sequence
    }

    private func off(
        _ tracks: [GrandMA3.Track], _ lanes: [String: Lane], _ seats: [String: Int], _ others: [Int: String],
        _ grid: DeskGrid
    ) -> some View {
        HStack(spacing: DeskGrid.gap) {
            Text(tracks.isEmpty ? "Drag a lane here to leave it off the page" : "Not on the page")
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 6)
            ForEach(tracks, id: \.source) { track in
                tile(track, lanes[track.source], seats, others).frame(width: grid.width, height: DeskGrid.height)
            }
            Spacer(minLength: 0)
        }
        .padding(4).frame(width: grid.size.width, alignment: .leading).frame(minHeight: 34)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 6))
        .dropDestination(for: String.self) { sources, _ in sources.first.map { drop($0, on: 0, seats) } ?? false }
    }

    private func look() async {
        (isLooking, page) = (true, nil)
        // the name may still be being typed
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, let sheet = document.deskSheet else { return }
        let found = try? await GrandMA3(address: address).page(for: sheet, since: synced)
        if !Task.isCancelled { (page, isLooking) = (found, false) }
    }
}

extension Text {
    fileprivate init(where page: GrandMA3.Page?, _ isLooking: Bool) {
        if let page {
            self.init(page.isNew ? "Will be page \(page.number)" : "Page \(page.number)")
        } else {
            self.init(isLooking ? "" : "Not connected to grandMA3")
        }
    }
}

extension View {
    @ViewBuilder fileprivate func placed(_ frame: CGRect?) -> some View {
        if let frame {
            self.frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
        }
    }
}

/// An executor, with whatever it has that isn't this track's.
private struct Slot: View {
    let executor: Int
    let other: String?
    let drop: (String) -> Bool
    @State private var isOver = false

    var body: some View {
        RoundedRectangle(cornerRadius: 5).fill(.quaternary.opacity(other == nil ? 0.35 : 1))
            .overlay {
                if isOver, other == nil { RoundedRectangle(cornerRadius: 5).strokeBorder(.tint, lineWidth: 2) }
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "\(executor)").font(.caption2.monospacedDigit())
                    if let other { Text(other).font(.caption).lineLimit(2) }
                }
                .foregroundStyle(other == nil ? .tertiary : .secondary).padding(5)
            }
            .contentShape(.rect)
            .dropDestination(for: String.self) { sources, _ in
                sources.first.map(drop) ?? false
            } isTargeted: {
                isOver = $0
            }
            .accessibilityHidden(other == nil)
    }
}

/// One of the track's sequences on an executor. Its colour and what it's doing
/// are behind this, in `Lights`.
private struct Tile: View {
    let track: GrandMA3.Track
    let executor: Int
    let number: Int?
    let colour: Color
    /// Something else that's on its executor in grandMA3.
    let other: String?

    static func name(_ track: GrandMA3.Track) -> String { track.isMain ? track.sequence : track.lane }

    private var count: String {
        func many(_ count: Int, _ what: String) -> String { "\(count) \(what)\(count == 1 ? "" : "s")" }
        return switch track.style {
        case .cues: many(track.cues.count, "cue")
        case .hits: many(track.events.count, "hit")
        case .stack: many(track.events.count { !$0.isOff }, "hit")
        case .fader: "Fader"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 2) {
                if executor > 0 { Text(verbatim: "\(executor)") }
                Spacer(minLength: 0)
                if let number { Text(verbatim: "\(number)").foregroundStyle(.secondary) }
            }
            .font(.caption2.monospacedDigit())
            Text(Self.name(track)).font(.caption.weight(.semibold)).lineLimit(1)
            Spacer(minLength: 0)
            if let other {
                Label(other, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                    .font(.caption2).lineLimit(1).help("\(other) is on this executor in grandMA3")
            } else {
                Text(count).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 5).padding(.vertical, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            // the ones that aren't on the page have nothing behind them
            if executor == 0 { RoundedRectangle(cornerRadius: 5).fill(colour.opacity(0.3)) }
        }
        .contentShape(.rect)
    }
}

/// What one of them is, and where it goes.
struct DeskTileEditor: View {
    let document: Document
    let track: GrandMA3.Track
    let lane: Lane?
    let synced: GrandMA3.Synced?
    let seats: [String: Int]
    let others: [Int: String]
    @State private var executor: Int?
    private let styles = DeskStyles.shared

    private var problem: String? {
        guard let executor else { return nil }
        if let other = others[executor] { return "\(other) is on \(executor) in grandMA3." }
        let isThere = DeskGrid.rows.contains { ($0..<$0 + 90).contains(executor) }
        return isThere ? nil : "Executors are 101 to 190, and the same from 201, 301 and 401."
    }

    private func move() {
        guard let executor, problem == nil else { return }
        document.seat(track.source, on: executor, among: seats)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(track.sequence).font(.headline)
            Form {
                HStack {
                    TextField("Executor", value: $executor, format: .number.grouping(.never), prompt: Text("None"))
                        .frame(width: 130).onSubmit(move)
                    Button("Move", action: move)
                        .disabled(executor == nil || problem != nil || executor == seats[track.source])
                }
                if let lane {
                    Picker(
                        "Comes as",
                        selection: Binding(
                            get: { styles.style(of: lane, synced) }, set: { styles.set($0, for: lane) })
                    ) {
                        DeskStyles.Choices(lane: lane, isShared: document.desk.short.isEmpty)
                    }
                }
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.secondary) }
            Button("Take Off Page") { document.seat(track.source, on: 0, among: seats) }
                .disabled(seats[track.source] == 0)
        }
        .padding(14).frame(width: 320, alignment: .leading).disabled(!document.canEdit)
        .onAppear { executor = seats[track.source].flatMap { $0 > 0 ? $0 : nil } }
    }
}

/// The colours of the tiles, lit up as their cues are fired.
private struct Lights: View {
    let document: Document
    let tracks: [GrandMA3.Track]
    let seats: [String: Int]
    let grid: DeskGrid
    let lanes: [String: Lane]

    var body: some View {
        let transport = document.transport
        let _ = (transport.isPlaying, transport.position)
        Part(place: [grid.width, Double(grid.first)]) {
            DeskLights(document)
        } update: {
            $0.tiles = tracks.compactMap { track in
                grid.frame(of: seats[track.source] ?? 0).map {
                    .init(frame: $0, colour: lanes[track.source]?.colour ?? Colours.plain, track: track)
                }
            }
            $0.refresh()
        }
    }
}

final class DeskLights: LiveView {
    struct Tile {
        var frame: CGRect
        var colour: String
        var track: GrandMA3.Track
    }
    var tiles: [Tile] = []
    /// How long a hit is lit for, in seconds.
    static let fade = 0.35

    /// How lit it is from 0 to 1, how far up its fader is, and the cue that's on.
    static func state(of track: GrandMA3.Track, at position: Double) -> (light: Double, level: Double?, cue: String?) {
        // the last that has been fired, as there can be thousands
        var (low, high) = (0, track.events.count)
        while low < high {
            let middle = (low + high) / 2
            if track.events[middle].time <= position { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return (0, track.style == .fader ? 0 : nil, nil) }
        let last = track.events[low - 1]
        let light = max(0, 1 - (position - last.time) / fade)
        switch track.style {
        case .fader: return (0, (last.level ?? 0) / 100, nil)
        case .hits: return (light, nil, nil)
        case .stack: return (last.isOff ? 0 : 1, nil, nil)
        case .cues:
            guard let cue = track.cues.first(where: { $0.number == last.cue }) else { return (light, nil, nil) }
            let number = CueNumber.text(cue.number)
            // one with no name is called that already
            return (light, nil, cue.name == "Cue \(number)" ? cue.name : "\(number) \(cue.name)")
        }
    }

    override func draw(at position: Double) {
        for tile in tiles {
            let colour = NSColor(cgColor: .hex(tile.colour)) ?? .gray
            let (light, level, cue) = Self.state(of: tile.track, at: position)
            colour.withAlphaComponent(0.3 + 0.6 * light).setFill()
            NSBezierPath(roundedRect: tile.frame, xRadius: 5, yRadius: 5).fill()
            let line = CGRect(x: tile.frame.minX + 5, y: tile.frame.minY + 32, width: tile.frame.width - 10, height: 13)
            if let level {
                let bar = CGRect(x: line.minX, y: line.midY - 2, width: line.width, height: 4)
                NSColor.quaternaryLabelColor.setFill()
                NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
                colour.setFill()
                let part = CGRect(x: bar.minX, y: bar.minY, width: bar.width * level, height: bar.height)
                NSBezierPath(roundedRect: part, xRadius: 2, yRadius: 2).fill()
            } else if let cue {
                Self.write(cue, in: line, size: 10, least: 1)
            }
        }
    }

    override func isAccessibilityElement() -> Bool { false }
}
