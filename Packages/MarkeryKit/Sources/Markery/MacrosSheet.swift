import MarkeryEngine
import MarkeryFormats
import SwiftUI

/// Adds macros to grandMA3 that work Markery.
struct GrandMA3MacrosSheet: View {
    let document: Document
    @AppStorage("grandMA3Address") private var address = "127.0.0.1"
    /// Nothing is wherever there's room.
    @State private var start = ""
    @State private var addsLine = true
    @State private var addsPage = true
    /// Nothing is the one that's there, or a new one.
    @State private var page = ""
    @State private var plan: GrandMA3.MacroPlan?
    @State private var problem: String?
    @State private var isDone = false
    @State private var sending: Task<Void, Never>?
    private let controls = Controls.shared

    /// Without the lanes, which are different in the next project.
    static let macros = ControlAction.allCases.compactMap { action in
        if case .lane = action { return GrandMA3.Macro?.none }
        return .init(name: "Markery \(action.name)", address: "/markery/\(action.path)")
    }

    /// With those the page needs after them, so these stay where they were.
    private var wanted: [GrandMA3.Macro] {
        addsPage
            ? Self.macros + DeskPage.macros.filter { macro in !Self.macros.contains { $0.name == macro.name } }
            : Self.macros
    }

    private func number(_ text: String) -> Int? {
        Int(text.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
    }
    private func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Add Macros to grandMA3").font(.title2.bold()).padding([.horizontal, .top], 20)
            Form {
                Section {
                    TextField("Address", text: $address, prompt: Text("127.0.0.1"))
                    TextField(
                        "Start at macro", text: $start, prompt: Text(plan.map { String($0.start) } ?? ""))
                    Toggle("Set up the OSC they use", isOn: $addsLine)
                    Toggle("Lay them out on a page", isOn: $addsPage)
                    if addsPage {
                        TextField("Page", text: $page, prompt: Text(plan?.page.map { String($0.number) } ?? ""))
                    }
                } footer: {
                    Text(
                        "There's a macro to play, pause, change track, move between sections and markers, add them, and turn Main up and down. Needs the [MAson](https://github.com/garethnunns/MAson) plugin running in grandMA3."
                    )
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                Section("What it will do") {
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                    } else if let plan {
                        ForEach(Self.lines(plan, turnsOn: reach(for: plan)), id: \.self) { Text($0) }
                        if plan.hasNoNetwork {
                            Label(
                                "grandMA3 sends no OSC until its network is connected. Choose an interface with a link in its Network menu.",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .symbolRenderingMode(.multicolor)
                        }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .formStyle(.grouped).disabled(sending != nil)
            HStack {
                if sending != nil { ProgressView().controlSize(.small) }
                if isDone { Label("Added", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary) }
                Spacer()
                Button(isDone ? "Done" : "Cancel", role: .cancel) { document.exchange = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Add", action: send).keyboardShortcut(.defaultAction)
                    .disabled(problem != nil || sending != nil || plan.map(hasNothingToDo) ?? true)
            }
            .padding(20)
        }
        .frame(width: 520, height: 600)
        .task(id: "\(address) \(start) \(addsLine) \(addsPage) \(page) \(controls.settings.port)") {
            plan = nil
            try? await Task.sleep(for: .milliseconds(400))
            await look()
        }
        .onDisappear { sending?.cancel() }
    }

    private func hasNothingToDo(_ plan: GrandMA3.MacroPlan) -> Bool {
        !plan.taken.isEmpty || plan.page?.taken.isEmpty == false || plan.isDone && reach(for: plan) == nil
    }

    /// What Markery has to start listening to, if it isn't already.
    private func reach(for plan: GrandMA3.MacroPlan) -> ControlReceiver.Settings.Reach? {
        guard let host = plan.destination?.host else { return nil }
        return Self.reach(for: host, now: controls.settings.osc)
    }

    static func reach(
        for host: String, now: ControlReceiver.Settings.Reach
    ) -> ControlReceiver.Settings.Reach? {
        switch (host.hasPrefix("127."), now) {
        case (true, .off): .thisMac
        case (false, .off), (false, .thisMac): .network
        default: nil
        }
    }

    private func makePlan() async throws -> GrandMA3.MacroPlan {
        guard isBlank(start) || number(start) != nil, !addsPage || isBlank(page) || number(page) != nil else {
            throw GrandMA3.Failure(errorDescription: "Start at a whole number, from 1.")
        }
        let desk = try GrandMA3(address: address)
        let about = try await desk.about()
        guard ["create", "update"].allSatisfy(about.allows) else {
            throw GrandMA3.Failure(errorDescription: "Turn on Create and Update in MAson's window in grandMA3.")
        }
        var to: GrandMA3.Destination?
        if addsLine {
            guard let own = GrandMA3.ownAddress(towards: address) else {
                throw GrandMA3.Failure(errorDescription: "This Mac isn't on the same network as that address.")
            }
            to = .init(host: own, port: Int(controls.settings.port))
        }
        return try await desk.plan(
            wanted, from: number(start), to: to, controls: addsPage ? DeskPage.controls : [], page: number(page))
    }

    private func look() async {
        guard !Task.isCancelled else { return }
        (problem, isDone) = (nil, false)
        do {
            let made = try await makePlan()
            if !Task.isCancelled { plan = made }
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func send() {
        guard let shown = plan, sending == nil else { return }
        sending = Task {
            defer { sending = nil }
            do {
                // Somebody may have changed something since it was looked up.
                let now = try await makePlan()
                guard now == shown else {
                    plan = now
                    problem = nil
                    return
                }
                let faders = try await GrandMA3(address: address).send(now, controls: addsPage ? DeskPage.controls : [])
                if addsPage { controls.setDeskFaders(faders.sorted { $0.key < $1.key }.map(\.value)) }
                if let reach = reach(for: now) { controls.settings.osc = reach }
                if isBlank(start) { start = String(now.start) }
                plan = try await makePlan()
                isDone = true
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    static func lines(_ plan: GrandMA3.MacroPlan, turnsOn: ControlReceiver.Settings.Reach?) -> [String] {
        guard plan.taken.isEmpty else {
            let some = plan.taken.sorted { $0.key < $1.key }.prefix(3).map { "\($0.key), \($0.value)" }
            let more = plan.taken.count > 3 ? ", and \(plan.taken.count - 3) more" : ""
            let what = plan.taken.count == 1 ? "There's a macro in the way" : "There are macros in the way"
            return ["\(what): \(some.joined(separator: "; "))\(more). Start somewhere else."]
        }
        if let page = plan.page, let first = page.taken.min(by: { $0.key < $1.key }) {
            return ["Page \(page.number) has \(first.value) on it. Choose another."]
        }
        func range(_ macros: [Int: GrandMA3.Macro]) -> String {
            let (first, last) = (macros.keys.min()!, macros.keys.max()!)
            let count = macros.count == 1 ? "a macro" : "\(macros.count) macros"
            if first == last { return "\(count) at \(first)" }
            let isRow = last - first + 1 == macros.count
            return isRow ? "\(count), from \(first) to \(last)" : "\(count), between \(first) and \(last)"
        }
        var lines: [String] = []
        if !plan.new.isEmpty { lines.append("Add \(range(plan.new)).") }
        if !plan.old.isEmpty { lines.append("Change \(range(plan.old)).") }
        if let to = plan.destination {
            switch plan.line {
            case .add: lines.append("Add a line to grandMA3's OSC settings, to \(to.host):\(to.port).")
            case .change(let no): lines.append("Point line \(no) of its OSC settings to \(to.host):\(to.port).")
            case .leave, .isThere: break
            }
        }
        if let page = plan.page, !page.new.isEmpty {
            lines.append(
                page.isNew
                    ? "Add page \(page.number), with faders, keys and encoders on it."
                    : "Put \(page.new.count) controls on page \(page.number).")
        }
        if plan.turnsOnOutput { lines.append("Turn on OSC output in grandMA3.") }
        switch turnsOn {
        case .thisMac: lines.append("Have Markery listen to OSC from this Mac.")
        case .network:
            lines.append("Have Markery listen to OSC from the network. It has no password.")
        case .off, nil: break
        }
        return lines.isEmpty ? ["They're all there, from \(plan.start)."] : lines
    }
}
