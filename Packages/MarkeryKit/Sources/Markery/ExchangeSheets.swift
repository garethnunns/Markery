import MarkeryFormats
import MarkeryModel
import SwiftUI

/// Reads the markers of the project that's open in Reaper.
struct ReaperSheet: View {
    let document: Document
    @AppStorage("reaperAddress") private var address = "localhost:8080"
    @State private var problem: String?
    @State private var reading: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import from Reaper").font(.title2.bold())
            Text(
                "Brings in the markers and regions of the project that's open. In Reaper, turn on a web browser interface in Settings > Control/OSC/Web first."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Address", text: $address, prompt: Text("localhost:8080")).onSubmit(read)
            if let problem { Label(problem, systemImage: "exclamationmark.triangle") }
            HStack {
                if reading != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { document.exchange = nil }.keyboardShortcut(.cancelAction)
                Button("Import", action: read).keyboardShortcut(.defaultAction).disabled(reading != nil)
            }
        }
        .padding(20).frame(width: 440)
        .onDisappear { reading?.cancel() }
    }

    private func read() {
        guard reading == nil else { return }
        problem = nil
        reading = Task {
            defer { reading = nil }
            let parts = address.split(separator: ":")
            do {
                var sheet = try await ReaperWeb.read(
                    host: parts.first.map(String.init) ?? "localhost", port: parts.last.flatMap { Int($0) } ?? 8080)
                guard !Task.isCancelled else { return }
                guard !sheet.parts.isEmpty else {
                    problem = "The project that's open in Reaper has no markers."
                    return
                }
                sheet.name = "From Reaper"
                document.exchange = nil
                // one sheet has to go before the next can come
                try? await Task.sleep(for: .milliseconds(400))
                document.offer([sheet], to: document.track)
            } catch FormatError.unreadable(let why) {
                problem = why
            } catch {
                problem = "Reaper doesn't answer at \(address)."
            }
        }
    }
}

/// Reads timecodes from grandMA3 as tracks, without changing anything in it.
struct FromGrandMA3Sheet: View {
    let document: Document
    @AppStorage("grandMA3Address") private var address = "127.0.0.1"
    @State private var all: [GrandMA3.Listed]?
    @State private var chosen: Set<Int> = []
    @State private var search = ""
    @State private var problem: String?
    @State private var progress: Double?
    @State private var reading: Task<Void, Never>?

    private var shown: [GrandMA3.Listed] {
        (all ?? []).filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import from grandMA3").font(.title2.bold())
            Text(
                "Each timecode is a track, with a lane for each sequence it fires. Needs the [MAson](https://github.com/garethnunns/MAson) plugin running in grandMA3, and changes nothing there."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Address", text: $address, prompt: Text("127.0.0.1"))
                TextField("Search", text: $search, prompt: Text("Search")).frame(width: 150)
            }
            Group {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                } else if all == nil {
                    ProgressView().controlSize(.small)
                } else if all?.isEmpty == true {
                    Text("There are no timecodes in this show.").foregroundStyle(.secondary)
                } else {
                    List(shown) { timecode in
                        Toggle(isOn: isChosen(timecode.no)) {
                            HStack {
                                Text("\(timecode.no)").monospacedDigit().foregroundStyle(.secondary)
                                    .frame(width: 32, alignment: .trailing)
                                Text(timecode.name)
                                Spacer()
                                Text(timecode.events == 1 ? "1 event" : "\(timecode.events) events")
                                    .monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        .disabled(timecode.events == 0)
                    }
                    .listStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                if let progress { ProgressView(value: progress).frame(width: 160) }
                Spacer()
                Button("Cancel", role: .cancel) { document.exchange = nil }.keyboardShortcut(.cancelAction)
                Button("Import", action: read).keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty || reading != nil || problem != nil)
            }
        }
        .padding(20).frame(width: 520, height: 520).disabled(reading != nil && progress == nil)
        .task(id: address) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            (all, problem) = (nil, nil)
            chosen = []
            do {
                let found = try await GrandMA3(address: address).timecodes()
                if !Task.isCancelled { all = found }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
        .onDisappear { reading?.cancel() }
    }

    private func isChosen(_ no: Int) -> Binding<Bool> {
        Binding(get: { chosen.contains(no) }, set: { if $0 { chosen.insert(no) } else { chosen.remove(no) } })
    }

    private func read() {
        guard reading == nil else { return }
        progress = 0
        reading = Task {
            defer { (reading, progress) = (nil, nil) }
            do {
                let desk = try GrandMA3(address: address)
                var sheets: [TrackSheet] = []
                for no in (all ?? []).map(\.no) where chosen.contains(no) {
                    sheets.append(try await desk.read(no))
                    progress = Double(sheets.count) / Double(chosen.count)
                }
                guard !Task.isCancelled else { return }
                document.exchange = nil
                // one sheet has to go before the next can come
                try? await Task.sleep(for: .milliseconds(400))
                document.offer(sheets, to: document.track(named: sheets[0].name))
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}

/// Makes the track the same here and in grandMA3, once it has said what that
/// would change in each.
struct GrandMA3Sheet: View {
    let document: Document
    @AppStorage("grandMA3Address") private var address = "127.0.0.1"
    @AppStorage("grandMA3Slot") private var slot = 1
    @AppStorage("grandMA3Sections") private var sendsSections = true
    @AppStorage("grandMA3Lyrics") private var sendsLyrics = true
    /// How each lane goes, by its id. It's for this Mac.
    @State private var styles = UserDefaults.standard.dictionary(forKey: "grandMA3Lanes") as? [String: String] ?? [:]
    /// What the track is called there, kept in the project.
    @State private var desk: Desk
    /// As they were, or guesses at them.
    private let opened: Desk
    private let others: [(track: String, desk: Desk)]
    @State private var plan: GrandMA3.Plan?
    /// What's been chosen, for those where it isn't what it would be.
    @State private var ways: [String: Difference.Way] = [:]
    @State private var problem: String?
    @State private var progress: Double?
    @State private var isDone = false
    @State private var sending: Task<Void, Never>?

    init(document: Document) {
        self.document = document
        let all = Desk.all(in: document.project)
        let own = document.track.flatMap { all[$0.id] } ?? Desk()
        _desk = State(initialValue: own)
        opened = own
        others = all.compactMap { id, desk in
            id == document.track?.id ? nil : (document.project[id]?[.name] ?? "Untitled", desk)
        }.sorted { $0.0 < $1.0 }
    }

    /// The track as it's sent, with names that may still be being typed.
    private var sheet: TrackSheet? {
        var sheet = document.sheet
        sheet?.desk = desk
        return sheet
    }

    /// Guesses are kept once they've been sent, so they don't change with the
    /// track's name.
    private func keep() {
        guard document.canEdit, let track = document.track else { return }
        let isKept =
            track[.deskName] == desk.name && track[.deskShort] == desk.short && track[.deskPage] == desk.page
            && track[.deskSequence] == desk.sequence
        if !isKept { document.edit("Change grandMA3 names", [desk.change(of: track.id)]) }
    }

    /// When it was last synced, and with what.
    private var synced: GrandMA3.Synced? { GrandMA3.Synced(text: document.track?[.deskSynced]) }

    /// Names that are another track's too, which would send both to one place.
    private var clashes: [String] {
        func same(_ one: KeyPath<Desk, String>, _ what: String) -> String? {
            let own = desk[keyPath: one]
            guard !own.isEmpty,
                let other = others.first(where: {
                    $0.desk[keyPath: one].localizedCaseInsensitiveCompare(own) == .orderedSame
                })
            else { return nil }
            return "\(other.track) has the same \(what)."
        }
        return [same(\.name, "name"), same(\.short, "short name")].compactMap(\.self)
    }

    private var lanes: [Lane] {
        let used = Set(document.markers.map(\.lane))
        return document.lanes.filter { used.contains($0.id) || !document.curves[$0.id, default: []].isEmpty }
    }

    private func style(_ lane: Lane) -> String {
        if lane.isCurve { return styles[lane.id + " curve"] ?? "fader" }
        // apart, as it may have been a marker lane when it was chosen
        if lane.isStack { return styles[lane.id + " stack"] ?? "stack" }
        return styles[lane.id] ?? synced?.style(of: lane.id)?.rawValue
            ?? (StemType.kit.contains(lane.item[.stemType] ?? "") ? "hits" : "cues")
    }

    private var chosen: [String: GrandMA3.Style] {
        Dictionary(
            lanes.compactMap { lane in
                GrandMA3.Style(rawValue: style(lane)).map { (lane.isCurve ? lane.name + " (curve)" : lane.name, $0) }
            }
        ) { $1 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sync with grandMA3").font(.title2.bold()).padding([.horizontal, .top], 20)
            Form {
                Section {
                    TextField("Address", text: $address, prompt: Text("127.0.0.1"))
                    Picker("Follows timecode slot", selection: $slot) {
                        Text("Selected").tag(0)
                        ForEach(1...8, id: \.self) { Text("\($0)").tag($0) }
                    }
                } footer: {
                    Text("Needs the [MAson](https://github.com/garethnunns/MAson) plugin running in grandMA3.")
                        .foregroundStyle(.secondary)
                }
                if synced != nil { found }
                Section {
                    TextField("Name", text: $desk.name, prompt: Text(document.track?[.name] ?? ""))
                    TextField("Short name", text: $desk.short, prompt: Text("None"))
                    ForEach(clashes, id: \.self) {
                        Label($0, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                    }
                    TextField(
                        "First sequence", value: $desk.sequence, format: .number.grouping(.never),
                        prompt: Text("The next free"))
                    TextField("Page", value: $desk.page, format: .number.grouping(.never), prompt: Text("None"))
                } header: {
                    Text("This track")
                } footer: {
                    Text(
                        desk.short.isEmpty
                            ? "Without a short name, lanes that are one cue are shared by all tracks."
                            : "A lane called Kick is \(desk.short)_Kick."
                    )
                    .foregroundStyle(.secondary)
                }
                .disabled(!document.canEdit)
                if !document.sections.isEmpty {
                    Section("Sections") {
                        Toggle("Make them the track's cue list", isOn: $sendsSections)
                    }
                }
                if !document.lyrics.isEmpty {
                    Section("Lyrics") { Toggle("Make each line a cue, in a sequence of their own", isOn: $sendsLyrics) }
                }
                Section("Lanes") {
                    ForEach(lanes) { lane in
                        Picker(
                            selection: Binding(
                                get: { style(lane) },
                                set: {
                                    styles[lane.id + (lane.isCurve ? " curve" : lane.isStack ? " stack" : "")] = $0
                                    UserDefaults.standard.set(styles, forKey: "grandMA3Lanes")
                                })
                        ) {
                            if lane.isCurve {
                                Text(desk.short.isEmpty ? "A Temp fader, for all tracks" : "A Temp fader").tag("fader")
                            } else {
                                if lane.isStack { Text("Hits and offs").tag("stack") }
                                Text("A cue for each marker").tag("cues")
                                Text(desk.short.isEmpty ? "One cue, for all tracks" : "One cue").tag("hits")
                            }
                            Text("Leave out").tag("none")
                        } label: {
                            Label {
                                Text(lane.name)
                            } icon: {
                                Image(systemName: "circle.fill").foregroundStyle(Color(hex: lane.colour))
                            }
                        }
                    }
                    if lanes.isEmpty { Text("This track has no markers or curves.").foregroundStyle(.secondary) }
                }
                if synced == nil { found }
            }
            .formStyle(.grouped).disabled(progress != nil)
            HStack {
                if let progress { ProgressView(value: progress).frame(width: 160) }
                if isDone { Label("Synced", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary) }
                Spacer()
                Button(isDone ? "Done" : "Cancel", role: .cancel) {
                    sending?.cancel()
                    document.exchange = nil
                }
                .keyboardShortcut(.cancelAction)
                Button("Sync", action: sync).keyboardShortcut(.defaultAction)
                    .disabled(
                        plan == nil || problem != nil || progress != nil || isDone && !hasMore
                            || plan?.tracks.isEmpty == true && plan?.differences.isEmpty == true)
            }
            .padding(20)
        }
        .frame(width: 560, height: 720)
        .onDisappear { if desk != opened { keep() } }
        .task(id: "\(address) \(desk) \(slot) \(sendsSections) \(sendsLyrics) \(chosen.sorted { $0.key < $1.key })") {
            try? await Task.sleep(for: .milliseconds(400))
            await look()
        }
    }

    /// What's different and what it will do, at the top once it has been synced.
    @ViewBuilder private var found: some View {
        if let plan, problem == nil {
            DifferenceSections(program: "grandMA3", differences: plan.differences, ways: $ways)
        }
        Section {
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
            } else if let plan {
                ForEach(Self.lines(plan, ways), id: \.self) { Text($0) }
            } else {
                ProgressView().controlSize(.small)
            }
        } footer: {
            if let synced {
                Text(
                    "Last synced \(synced.date.formatted(date: .abbreviated, time: .shortened))\(synced.show.map { ", with \($0)" } ?? "")."
                )
                .foregroundStyle(.secondary)
            }
        }
    }

    private var hasMore: Bool {
        plan?.differences.contains { $0.way(in: ways) != .leave } ?? false
    }

    private var choices: Document.DeskChoices {
        .init(sections: sendsSections, lyrics: sendsLyrics, styles: chosen, slot: slot)
    }

    private func look() async {
        guard !Task.isCancelled, let sheet else { return }
        (problem, plan, isDone) = (nil, nil, false)
        guard document.canEdit else {
            problem = "The project can't be changed now, so it can't be synced."
            return
        }
        do {
            let desk = try GrandMA3(address: address)
            let about = try await desk.about()
            let needed = ["create", "update", "delete"].filter { !about.allows($0) }
            guard needed.isEmpty else {
                problem = "Turn on Create, Update and Delete in MAson's window in grandMA3."
                return
            }
            let made = try await document.plan(for: desk, sheet, choices)
            guard !Task.isCancelled else { return }
            (plan, ways) = (made, [:])
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func sync() {
        guard let sheet, let shown = plan, progress == nil else { return }
        (progress, isDone) = (0, false)
        sending = Task {
            defer { progress = nil }
            do {
                let desk = try GrandMA3(address: address)
                let (after, isDone) = try await document.sync(with: desk, sheet, choices, as: shown, ways) {
                    progress = $0
                }
                (plan, self.isDone) = (after, isDone)
                if isDone { ways = [:] }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    /// What it does besides the differences.
    static func lines(_ plan: GrandMA3.Plan, _ ways: [String: Difference.Way]) -> [String] {
        let sent = Set(plan.differences.filter { $0.way(in: ways) == .send }.map(\.source))
        var lines = [plan.number.map { "It's timecode \($0), \(plan.timecode)" } ?? "Adds a timecode, \(plan.timecode)"]
        for track in plan.tracks where track.number == nil && sent.contains(track.source) {
            lines.append("Adds \(track.newNumber.map { "sequence \($0)" } ?? "a sequence"), \(track.sequence)")
        }
        if let page = plan.page {
            let count = plan.tracks.count { $0.executor != nil && ($0.number != nil || sent.contains($0.source)) }
            if count > 0 {
                let there = "\(count) sequence\(count == 1 ? "" : "s") on "
                lines.append(
                    page.isNew
                        ? "Adds page \(page.number), \(page.name), and puts \(there)it"
                        : "Puts \(there)page \(page.number), \(page.name)")
            }
        }
        if plan.differences.isEmpty, plan.number != nil { lines.append("Nothing's different") }
        return lines.map { $0 + "." }
    }
}

/// What's different, by who changed it, with what to do about each.
struct DifferenceSections: View {
    /// The program that it's synced with.
    let program: String
    let differences: [Difference]
    @Binding var ways: [String: Difference.Way]

    /// Those of a lane that have changed in the same way, as there can be
    /// hundreds of hits.
    struct Batch: Identifiable {
        var id: String
        var title: String
        var all: [Difference]
    }

    static func batches(_ all: [Difference], from: Difference.From) -> [Batch] {
        var batches: [Batch] = []
        for one in all where one.from == from && one.follows == nil {
            let id = "\(one.source) \(one.kind) \(word(one, 2))"
            if let place = batches.firstIndex(where: { $0.id == id }) {
                batches[place].all.append(one)
            } else {
                batches.append(Batch(id: id, title: "", all: [one]))
            }
        }
        for place in batches.indices {
            let (first, count) = (batches[place].all[0], batches[place].all.count)
            batches[place].title = [first.lane, word(first, count)].filter { !$0.isEmpty }.joined(separator: ": ")
        }
        return batches
    }

    private static func word(_ one: Difference, _ count: Int) -> String {
        func many(_ what: String) -> String { "\(count) \(what)\(count == 1 ? "" : "s")" }
        switch one.what {
        case .event: return "\(count) \(one.kind == .new ? "new" : "deleted")"
        case .time: return "\(count) moved"
        case .cue: return "\(count) with another cue"
        case .name: return "\(many("name")) changed"
        case .inFade, .outFade: return "\(many("fade")) changed"
        case .lane: return one.kind == .new ? "new sequence" : "deleted"
        case .curve: return one.kind == .new ? "new curve" : "curve changed"
        case .start: return "Start time"
        case .markers: return "Sections in its marker track"
        case .text: return "\(many("name")) changed"
        case .length: return "\(many("length")) changed"
        case .colour: return "\(many("colour")) changed"
        case .home: return "\(count) in another lane"
        }
    }

    var body: some View {
        section("Changed in both", .both, "These won't be touched until you choose.")
        section("Changed in Markery", .markery)
        section("Changed in \(program)", .there)
    }

    @ViewBuilder private func section(_ title: String, _ from: Difference.From, _ footer: String = "") -> some View {
        let batches = Self.batches(differences, from: from)
        if !batches.isEmpty {
            Section {
                ForEach(batches) { batch in
                    if batch.all.count == 1 {
                        row(batch.title, batch.all, detail: detail(batch.all[0]))
                    } else {
                        DisclosureGroup {
                            ForEach(batch.all.prefix(100)) { one in row(one.title, [one], detail: values(one)) }
                            if batch.all.count > 100 {
                                Text("And \(batch.all.count - 100) more").foregroundStyle(.secondary)
                            }
                        } label: {
                            row(batch.title, batch.all)
                        }
                    }
                }
            } header: {
                Text(title)
            } footer: {
                if !footer.isEmpty { Text(footer).foregroundStyle(.secondary) }
            }
        }
    }

    private func detail(_ one: Difference) -> String {
        [.start, .lane, .markers, .curve].contains(one.what) ? values(one) : "\(one.title), \(values(one))"
    }

    /// What it was, then what it is.
    func values(_ one: Difference) -> String {
        guard let here = one.markery, let there = one.there else { return one.markery ?? one.there ?? "" }
        switch one.from {
        case .markery: return "\(there) → \(here)"
        case .there: return "\(here) → \(there)"
        case .both: return "\(here) here, \(there) in \(program)"
        }
    }

    private func row(_ title: String, _ all: [Difference], detail: String = "") -> some View {
        let now = Set(all.map { $0.way(in: ways) })
        return Picker(
            selection: Binding<Difference.Way?>(
                get: { now.count == 1 ? now.first : nil },
                set: { way in for one in all where way.map(one.ways.contains) == true { ways[one.id] = way } })
        ) {
            if now.count > 1 { Text("Mixed").tag(Difference.Way?.none) }
            if all.contains(where: { $0.ways.contains(.send) }) {
                Text("Send to \(program)").tag(Difference.Way?.some(.send))
            }
            if all.contains(where: { $0.ways.contains(.bring) }) {
                Text("Bring to Markery").tag(Difference.Way?.some(.bring))
            }
            Text("Leave").tag(Difference.Way?.some(.leave))
        } label: {
            Text(title)
            if !detail.isEmpty { Text(detail) }
        }
    }
}
