import MarkeryModel
import SwiftUI

/// A stem type of the project's own, as it's being made or changed.
struct TypeDraft: Identifiable {
    /// Nil for a new one.
    var type: String?
    var name = ""
    var icon = TypeDraft.icons[0]
    var colour = Colours.lanes[0].1
    /// What it's for, if it's new.
    var stems: [String] = []
    var id: String { type ?? "new" }

    static let icons = [
        "waveform", "music.note", "music.quarternote.3", "metronome", "bell", "speaker.wave.2", "music.mic",
        "person.3", "pianokeys", "guitars", "hands.clap", "dial.medium", "sparkle", "star", "bolt", "wind", "flame",
        "drop", "globe", "circle.grid.3x3",
    ]
}

extension Document {
    func isOwn(_ type: String?) -> Bool { ownTypes.contains { $0.id == type } }

    /// Asks for a new type for some stems, starting from what one's called.
    func askForType(for stems: [Stem]) {
        typeAsked = TypeDraft(
            name: stems.count == 1 && stems[0].type == nil ? stems[0].name : "",
            colour: Colours.lanes[ownTypes.count % Colours.lanes.count].1, stems: stems.map(\.id))
    }

    func askToChange(_ type: Item) {
        typeAsked = TypeDraft(
            type: type.id, name: type[.name] ?? "", icon: type[.icon] ?? TypeDraft.icons[0],
            colour: type[.colour] ?? Colours.plain)
    }

    /// Two of the same name couldn't be told apart.
    func canSave(_ draft: TypeDraft) -> Bool {
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        return !name.isEmpty
            && !stemTypes.contains {
                $0.id != draft.type && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
            }
    }

    func save(_ draft: TypeDraft) {
        guard canSave(draft) else { return }
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        var change = draft.type.map { Change($0) } ?? Change(new: .stemType)
        if draft.type == nil {
            let last = project.all(.stemType).compactMap { $0[.order] }.max()
            change = change.setting(.order, Order.between(last, nil))
        }
        change = change.setting(.name, name).setting(.icon, draft.icon).setting(.colour, draft.colour)
        edit(
            draft.type == nil ? "Add \(name)" : "Change \(name)",
            [change] + draft.stems.map { Change($0).setting(.stemType, change.id) })
    }

    /// Stems and lanes that had it are left with none, in the same colour.
    func removeType(_ id: String) {
        guard isOwn(id), let type = project[id] else { return }
        let had = project.all(.track, of: .stemType, id)
        let colours = project.laneColours
        let lanes = project.all(.lane, of: .stemType, id).map {
            Change($0.id).setting(.stemType, nil).setting(.colour, colours[$0.id])
        }
        edit(
            "Remove \(type[.name] ?? "type")",
            [.remove(id)] + had.map { Change($0.id).setting(.stemType, nil).setting(.colour, type[.colour]) } + lanes)
    }
}

/// To add a type, or change the one these stems have if it's the project's
/// own.
struct TypeButtons: View {
    let document: Document
    let stems: [Document.Stem]

    var body: some View {
        Button("New Stem Type…") { document.askForType(for: stems) }
        if let type = stems.first?.type, document.isOwn(type.id), stems.allSatisfy({ $0.type?.id == type.id }) {
            Button("Edit \(type[.name] ?? "Type")…") { document.askToChange(type) }
        }
    }
}

struct TypeSheet: View {
    let document: Document
    @State var draft: TypeDraft
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(draft.type == nil ? "New Stem Type" : "Edit Stem Type").font(.title2.bold())
            TextField("Name", text: $draft.name).onSubmit(save)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 6), count: 10), spacing: 6) {
                ForEach(TypeDraft.icons, id: \.self) { icon in
                    Button {
                        draft.icon = icon
                    } label: {
                        Image(systemName: icon).frame(width: 30, height: 26)
                            .foregroundStyle(
                                icon == draft.icon ? AnyShapeStyle(Color(hex: draft.colour)) : AnyShapeStyle(.secondary)
                            )
                            .background(
                                icon == draft.icon ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                                in: .rect(cornerRadius: 6)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(icon == draft.icon ? .isSelected : [])
                }
            }
            HStack(spacing: 8) {
                ForEach(Colours.lanes, id: \.1) { name, colour in
                    Button {
                        draft.colour = colour
                    } label: {
                        Circle().fill(Color(hex: colour)).frame(width: 18, height: 18)
                            .overlay {
                                if draft.colour == colour { Circle().stroke(.primary, lineWidth: 2).padding(-2) }
                            }
                    }
                    .buttonStyle(.plain).help(name).accessibilityLabel(name)
                    .accessibilityAddTraits(draft.colour == colour ? .isSelected : [])
                }
            }
            Text(
                "It's for all of this project's tracks. Files with its name in theirs are given it when they're imported."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if let type = draft.type {
                    Button("Remove", role: .destructive) {
                        document.removeType(type)
                        dismiss()
                    }
                    .help("Its files stay, as no stem")
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(draft.type == nil ? "Add" : "Save", action: save).keyboardShortcut(.defaultAction)
                    .disabled(!document.canSave(draft))
            }
        }
        .padding(20).frame(width: 400)
    }

    private func save() {
        guard document.canSave(draft) else { return }
        document.save(draft)
        dismiss()
    }
}
