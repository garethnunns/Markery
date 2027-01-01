import MarkeryFormats
import MarkeryModel
import SwiftUI

/// Makes the track's markers and sections the same here and in the project
/// that's open in Reaper, once it has said what that would change in each.
struct ReaperSyncSheet: View {
    let document: Document
    /// The Reaper that's open, but for tests.
    var run: Reaper.Run = { try await ReaperScripts.run($0) }
    /// The lanes that are left out, by their ids, with `sections` for those.
    /// It's for this Mac.
    @State private var leaving = Set(UserDefaults.standard.stringArray(forKey: "reaperLeaves") ?? [])
    @State private var open: Reaper.Open?
    /// Where in Reaper's project the track starts.
    @State private var place = 0.0
    @State private var placeText = ""
    @State private var ways: [String: Difference.Way] = [:]
    @State private var problem: String?
    @State private var isDone = false
    @State private var isSyncing = false
    @State private var looks = 0
    @FocusState private var isPlacing: Bool

    private var synced: Reaper.Synced? { Reaper.Synced(text: document.track?[.reaperSynced]) }
    private var rate: TimecodeRate { document.frameRate }
    private var lanes: [Lane] { document.lanes.filter { !$0.isCurve } }

    private var plan: Reaper.Plan? {
        guard let open, let sheet = document.sheet else { return nil }
        return Reaper.plan(sheet, leaving: leaving, in: open, at: place, since: synced)
    }

    var body: some View {
        let plan = plan
        VStack(alignment: .leading, spacing: 0) {
            Text("Sync with Reaper").font(.title2.bold()).padding([.horizontal, .top], 20)
            Form {
                if let plan, problem == nil {
                    Section {
                        LabeledContent("Project", value: plan.open.name)
                        TextField("Track starts at", text: $placeText).monospacedDigit().focused($isPlacing)
                            .onSubmit(move).onChange(of: isPlacing) { if !isPlacing { move() } }
                    } footer: {
                        Text("The timecode on Reaper's ruler where the track starts.").foregroundStyle(.secondary)
                    }
                    DifferenceSections(program: "Reaper", differences: plan.differences, ways: $ways)
                }
                Section {
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                        Button("Try Again") { looks += 1 }
                    } else if let plan {
                        if plan.isEmpty {
                            Text("There are no markers in either.")
                        } else if plan.differences.isEmpty {
                            Text("Nothing's different.")
                        } else {
                            Text(
                                "Changes here and in Reaper are each one step to undo, in the program they're made in.")
                        }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                } footer: {
                    if let synced {
                        Text("Last synced \(synced.date.formatted(date: .abbreviated, time: .shortened)).")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("What's synced") {
                    Toggle("Sections", isOn: isSynced(Reaper.sections))
                    ForEach(lanes) { lane in
                        Toggle(isOn: isSynced(lane.id)) {
                            Label {
                                Text(lane.name)
                            } icon: {
                                Image(systemName: "circle.fill").foregroundStyle(Color(hex: lane.colour))
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped).disabled(isSyncing)
            HStack {
                if isSyncing { ProgressView().controlSize(.small) }
                if isDone { Label("Synced", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary) }
                Spacer()
                Button(isDone ? "Done" : "Cancel", role: .cancel) { document.exchange = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Sync") { if let plan { sync(plan) } }.keyboardShortcut(.defaultAction)
                    .disabled(
                        plan == nil || problem != nil || isSyncing || plan?.isEmpty == true
                            || isDone && plan?.differences.contains { $0.way(in: ways) != .leave } != true)
            }
            .padding(20)
        }
        .frame(width: 560, height: 640)
        .task(id: looks) { await look() }
    }

    private func isSynced(_ id: String) -> Binding<Bool> {
        Binding(
            get: { !leaving.contains(id) },
            set: {
                if $0 { leaving.remove(id) } else { leaving.insert(id) }
                UserDefaults.standard.set(leaving.sorted(), forKey: "reaperLeaves")
                isDone = false
            })
    }

    private func show(_ place: Double) {
        self.place = place
        let time = Ticks(seconds: place + (open?.start ?? 0))
        placeText = Timecode(at: time + Ticks(rate.ticksPerFrame / 2), rate: rate).description
    }

    /// Goes by what's been typed, if it has changed: what's shown is only to the
    /// frame, and the track may start between two.
    private func move() {
        let was = place
        let typed = placeText
        show(was)
        guard typed != placeText, let time = Timecode(typed, rate: rate)?.time.seconds else { return }
        let now = time - (open?.start ?? 0)
        if now >= 0 { show(now) }
    }

    private func look() async {
        guard document.canEdit, let sheet = document.sheet else {
            problem = "The project can't be changed now, so it can't be synced."
            return
        }
        (problem, isDone) = (nil, false)
        do {
            let found = try await Reaper.read(run)
            guard !Task.isCancelled else { return }
            open = found
            show(Reaper.place(of: sheet, in: found, since: synced))
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func sync(_ shown: Reaper.Plan) {
        guard let sheet = document.sheet, !isSyncing else { return }
        (isSyncing, isDone) = (true, false)
        Task {
            defer { isSyncing = false }
            do {
                let (after, isDone) = try await document.syncWithReaper(sheet, leaving: leaving, as: shown, ways, run)
                (open, self.isDone) = (after.open, isDone)
                if isDone { ways = [:] }
            } catch { problem = error.localizedDescription }
        }
    }
}
