import MarkeryFormats
import MarkeryModel
import SwiftUI

/// Reads the project that's open in CuePilot, without changing anything in it.
struct FromCuePilotSheet: View {
    let document: Document
    @AppStorage("cuePilotAddress") private var address = "127.0.0.1"
    @State private var pin = ""
    @State var show: CuePilot.Show?
    @State private var problem: CuePilot.Failure?
    @State private var progress: (done: Int, total: Int)?
    @State var choice = Choice()

    /// What's been picked, apart from the sheet so it can be tested.
    struct Choice {
        /// By their sources.
        var tracks: Set<String> = []
        /// Lanes to leave out, by name.
        var without: Set<String> = []

        /// The mixes and notify tracks there are in those, and how many cues.
        func lanes(in show: CuePilot.Show) -> [(name: String, count: Int)] {
            var counts: [String: Int] = [:]
            var order: [String] = []
            for lane in picked(from: show).flatMap(\.lanes) where !lane.isEmpty {
                if counts[lane.name] == nil { order.append(lane.name) }
                counts[lane.name, default: 0] += lane.markers.count
            }
            return order.map { ($0, counts[$0]!) }
        }

        func sheets(from show: CuePilot.Show) -> [TrackSheet] {
            picked(from: show).map { sheet in
                var sheet = sheet
                sheet.lanes.removeAll { without.contains($0.name) }
                return sheet
            }
        }

        private func picked(from show: CuePilot.Show) -> [TrackSheet] {
            show.rundowns.flatMap(\.tracks).filter { tracks.contains($0.source) }
        }
    }

    private struct Asking: Hashable {
        var address: String
        var pin: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import from CuePilot").font(.title2.bold())
            Text(
                "Each rundown is a list of tracks, and each mix and notify track a lane. CuePilot has to be running with the project open, and nothing in it changes."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Address", text: $address, prompt: Text("127.0.0.1"))
                if problem?.wantsPIN == true || !pin.isEmpty { SecureField("PIN", text: $pin).frame(width: 110) }
            }
            Group {
                if let problem {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(problem.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                        if problem.isUnreachable { Self.connecting }
                    }
                } else if let show {
                    if show.rundowns.allSatisfy(\.tracks.isEmpty) {
                        Text("There's nothing in this project yet.").foregroundStyle(.secondary)
                    } else {
                        HStack(alignment: .top, spacing: 14) {
                            tracks(show)
                            lanes(show).frame(width: 210)
                        }
                    }
                } else if let progress, progress.total > 0 {
                    ProgressView(value: Double(progress.done), total: Double(progress.total)) {
                        Text("Reading \(progress.done) of \(progress.total) tracks").monospacedDigit()
                    }
                    .frame(width: 260)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { document.exchange = nil }.keyboardShortcut(.cancelAction)
                Button("Import", action: take).keyboardShortcut(.defaultAction)
                    .disabled(show == nil || choice.tracks.isEmpty)
            }
        }
        .padding(20)
        .task(id: Asking(address: address, pin: pin)) { await read() }
    }

    /// What to do in CuePilot when it doesn't answer.
    private static var connecting: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("In CuePilot's **Settings**:")
            Text("1. Turn on **CueApp Server**. It needs a MINI, PRO or MAX project.")
            Text("2. Click **QR Code for CueApp**, and type the **Server IP** above.")
            Text(
                "With a SOLO project, export it from CuePilot as a `.cue` file, and import that from **Files**."
            )
            .padding(.top, 6)
        }
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    private func tracks(_ show: CuePilot.Show) -> some View {
        List {
            ForEach(show.rundowns) { rundown in
                Section {
                    ForEach(rundown.tracks, id: \.source) { track in
                        Toggle(isOn: isIn(\.tracks, track.source)) {
                            HStack {
                                Text(track.name).lineLimit(1)
                                Spacer()
                                Text(track.markerCount == 1 ? "1 cue" : "\(track.markerCount) cues")
                                    .monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text(rundown.name)
                        Spacer()
                        let all = Set(rundown.tracks.map(\.source))
                        let isAll = choice.tracks.isSuperset(of: all)
                        Button(isAll ? "None" : "All") {
                            if isAll { choice.tracks.subtract(all) } else { choice.tracks.formUnion(all) }
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .listStyle(.bordered)
    }

    private func lanes(_ show: CuePilot.Show) -> some View {
        let lanes = choice.lanes(in: show)
        return List {
            Section("Lanes") {
                ForEach(lanes, id: \.name) { lane in
                    Toggle(
                        isOn: Binding(
                            get: { !choice.without.contains(lane.name) },
                            set: {
                                if $0 { choice.without.remove(lane.name) } else { choice.without.insert(lane.name) }
                            }
                        )
                    ) {
                        HStack {
                            Text(lane.name).lineLimit(1)
                            Spacer()
                            Text("\(lane.count)").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                if lanes.isEmpty {
                    Text(choice.tracks.isEmpty ? "Choose some tracks" : "No cues in these").foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.bordered)
    }

    private func isIn(_ set: WritableKeyPath<Choice, Set<String>>, _ one: String) -> Binding<Bool> {
        Binding(
            get: { choice[keyPath: set].contains(one) },
            set: { if $0 { choice[keyPath: set].insert(one) } else { choice[keyPath: set].remove(one) } })
    }

    private func read() async {
        // it's being typed
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled else { return }
        (show, problem, progress) = (nil, nil, nil)
        choice = Choice()
        do {
            let found = try await CuePilot(address: address, pin: pin).read { done, total in
                await MainActor.run { if !Task.isCancelled { progress = (done, total) } }
            }
            guard !Task.isCancelled else { return }
            show = found
            // with only one there's nothing to choose
            if found.rundowns.count == 1 { choice.tracks = Set(found.rundowns[0].tracks.map(\.source)) }
        } catch let failure as CuePilot.Failure { if !Task.isCancelled { problem = failure } } catch {}
    }

    private func take() {
        guard let show else { return }
        let sheets = choice.sheets(from: show)
        document.exchange = nil
        // one sheet has to go before the next can come
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            document.offer(sheets, to: nil)
        }
    }
}
