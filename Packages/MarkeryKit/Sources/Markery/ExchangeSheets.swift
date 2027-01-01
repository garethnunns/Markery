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

/// Sends the track to grandMA3, once it has said what that would change.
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
    @State private var about: GrandMA3.About?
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
        guard !isKept else { return }
        document.edit("Change grandMA3 names", [desk.change(of: track.id)])
    }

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
        return styles[lane.id] ?? (StemType.kit.contains(lane.item[.stemType] ?? "") ? "hits" : "cues")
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
            Text("Send to grandMA3").font(.title2.bold()).padding([.horizontal, .top], 20)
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
                Section("What it will do") {
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                    } else if let plan {
                        ForEach(Self.lines(plan), id: \.self) { Text($0) }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .formStyle(.grouped).disabled(progress != nil)
            HStack {
                if let progress { ProgressView(value: progress).frame(width: 160) }
                if isDone { Label("Sent", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary) }
                Spacer()
                Button(isDone ? "Done" : "Cancel", role: .cancel) {
                    sending?.cancel()
                    document.exchange = nil
                }
                .keyboardShortcut(.cancelAction)
                Button(isDone ? "Send Again" : "Send", action: send).keyboardShortcut(.defaultAction)
                    .disabled(plan == nil || problem != nil || progress != nil || plan?.tracks.isEmpty != false)
            }
            .padding(20)
        }
        .frame(width: 520, height: 680)
        .onDisappear { if desk != opened { keep() } }
        .task(id: "\(address) \(desk) \(slot) \(sendsSections) \(sendsLyrics) \(chosen.sorted { $0.key < $1.key })") {
            try? await Task.sleep(for: .milliseconds(400))
            await look()
        }
    }

    private func look() async {
        guard !Task.isCancelled, let sheet else { return }
        problem = nil
        plan = nil
        do {
            let desk = try GrandMA3(address: address)
            let about = try await desk.about()
            let needed = ["create", "update", "delete"].filter { !about.allows($0) }
            guard needed.isEmpty else {
                problem = "Turn on Create, Update and Delete in MAson's window in grandMA3."
                return
            }
            let made = try await desk.plan(
                sheet, sections: sendsSections, lyrics: sendsLyrics, styles: chosen, slot: slot)
            guard !Task.isCancelled else { return }
            plan = made
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func send() {
        guard let sheet, progress == nil else { return }
        keep()
        progress = 0
        isDone = false
        sending = Task {
            defer { progress = nil }
            do {
                let desk = try GrandMA3(address: address)
                // Somebody may have changed something since it was looked up.
                let now = try await desk.plan(
                    sheet, sections: sendsSections, lyrics: sendsLyrics, styles: chosen, slot: slot)
                try await desk.send(now) { done in await MainActor.run { progress = done } }
                isDone = true
                plan = try await desk.plan(
                    sheet, sections: sendsSections, lyrics: sendsLyrics, styles: chosen, slot: slot)
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    static func lines(_ plan: GrandMA3.Plan) -> [String] {
        func count(_ number: Int, _ what: String) -> String { "\(number) \(what)\(number == 1 ? "" : "s")" }
        var lines = [
            plan.number.map { "Change timecode \($0), \(plan.timecode)" } ?? "Add a timecode, \(plan.timecode)"
        ]
        if plan.oldEvents > 0 {
            lines.append("Replace the \(count(plan.oldEvents, "event")) that these lanes fire in it")
        }
        for track in plan.tracks {
            let events = count(track.events.count, track.events.contains { $0.level != nil } ? "fader move" : "event")
            if let number = track.number {
                var parts = [events]
                if !track.newCues.isEmpty { parts.append(count(track.newCues.count, "new cue")) }
                if !track.changed.isEmpty { parts.append(count(track.changed.count, "cue") + " changed") }
                lines.append("Sequence \(number), \(track.sequence): \(parts.formatted(.list(type: .and)))")
            } else {
                lines.append(
                    "Add \(track.newNumber.map { "sequence \($0)" } ?? "a sequence"), \(track.sequence): \(count(track.newCues.count, "cue")) and \(events)"
                )
            }
        }
        if let page = plan.page {
            let count = plan.tracks.count { $0.executor != nil }
            let there = count == 0 ? "" : "\(count) sequence\(count == 1 ? "" : "s") on "
            if page.isNew {
                lines.append("Add page \(page.number), \(page.name)" + (there.isEmpty ? "" : ", and put \(there)it"))
            } else if count > 0 {
                lines.append("Put \(there)page \(page.number), \(page.name)")
            }
        }
        if !plan.sections.isEmpty { lines.append("Put \(count(plan.sections.count, "section")) in its Marker track") }
        return lines.map { $0 + "." }
    }
}
