import AppKit
import MarkeryModel
import SwiftUI

/// The lanes somebody usually starts with. They're for this Mac, not the
/// project.
@MainActor @Observable final class LaneTemplates {
    static let shared = LaneTemplates(.standard)

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var all: [LaneTemplate] {
        didSet {
            if let data = try? Value.array(all.map(\.value)).data() { defaults.set(data, forKey: "laneTemplates") }
        }
    }
    /// The one the last new project had, or nil for none.
    var last: String? {
        get { defaults.string(forKey: "laneTemplate").flatMap { has($0) ? $0 : nil } }
        set { defaults.set(newValue, forKey: "laneTemplate") }
    }

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        all = []
        if case .array(let list)? = defaults.data(forKey: "laneTemplates").flatMap(Value.init(data:)) {
            all = list.compactMap(LaneTemplate.init)
        }
    }

    subscript(_ name: String) -> LaneTemplate? {
        all.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }
    func has(_ name: String) -> Bool { self[name] != nil }

    /// In place of one of that name, if there is one.
    func save(_ template: LaneTemplate) {
        if let place = all.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(template.name) == .orderedSame })
        {
            all[place] = template
        } else {
            all.append(template)
        }
    }

    func remove(_ name: String) { all.removeAll { $0.name == name } }
}

extension Document {
    func addLanes(_ template: LaneTemplate) {
        let changes = template.changes(in: project)
        guard canEdit, !changes.isEmpty else { return }
        for lane in changes { keep(lane.id) }
        edit("Add lanes of \(template.name)", changes)
    }

    func saveLanes(as name: String, in templates: LaneTemplates = .shared) {
        let name = name.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty, !lanes.isEmpty { templates.save(LaneTemplate(name, from: project)) }
    }
}

/// Asks what to call a template.
struct SaveLanesSheet: View {
    let document: Document
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save Lanes as a Template").font(.title2.bold())
            TextField("Name", text: $name).onSubmit(save)
            Text(
                LaneTemplates.shared.has(name.trimmingCharacters(in: .whitespaces))
                    ? "This replaces the one you have of that name."
                    : "This project's \(document.lanes.count) lanes, with their colours, fades, stems and cues, to add to another. Markers aren't in it."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 360)
    }

    private func save() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        document.saveLanes(as: name)
        dismiss()
    }
}

/// The templates there are now, and what to do with them.
@MainActor final class LaneTemplateMenu: NSObject, NSMenuDelegate {
    static let shared = LaneTemplateMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        let templates = LaneTemplates.shared
        let named = templates.all.map { MainMenu.item($0.name, #selector(ProjectWindow.addLanes(_:)), "") }
        let remove = MainMenu.item("Remove", nil)
        remove.submenu = NSMenu(title: "Remove")
        remove.submenu?.items = templates.all.map { one in ActionItem(one.name) { templates.remove(one.name) } }
        menu.items =
            named + (named.isEmpty ? [] : [.separator()])
            + [MainMenu.item("Save Lanes as a Template…", #selector(ProjectWindow.saveLanes(_:)))]
            + (named.isEmpty ? [] : [remove])
    }
}
