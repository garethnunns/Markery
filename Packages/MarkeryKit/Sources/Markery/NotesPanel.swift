import MarkeryModel
import SwiftUI

/// The track's notes, to tick off, and a place to write another.
struct NotesPanel: View {
    let document: Document
    @State private var draft = ""
    @FocusState private var isWriting: Bool

    var body: some View {
        VStack(spacing: 0) {
            if document.notes.isEmpty {
                ContentUnavailableView(
                    "No Notes", systemImage: "note.text", description: Text("Press N to write one at the playhead."))
            } else {
                ScrollViewReader { list in
                    List {
                        ForEach(document.notes) { note in
                            NoteRow(document: document, note: note).id(note.id)
                                .listRowInsets(EdgeInsets(top: 7, leading: -5, bottom: 7, trailing: 2))
                                .listRowBackground(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(
                                            note.id == document.chosenNote
                                                ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear)))
                        }
                    }
                    .onChange(of: document.chosenNote) { withAnimation { list.scrollTo(document.chosenNote) } }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                TextField("New note", text: $draft, axis: .vertical).lineLimit(1...5).textFieldStyle(.roundedBorder)
                    .focused($isWriting).onSubmit(add)
                HStack {
                    Toggle(isOn: Binding(get: { document.noteTime != nil }, set: { setTimed($0) })) {
                        Text(document.noteTime.map { "At \(clock($0, places: 1))" } ?? "At the playhead")
                            .monospacedDigit()
                    }
                    .help("Otherwise it's for the whole track")
                    Spacer()
                    Button("Add", action: add).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .controlSize(.small)
            }
            .padding(10).disabled(!document.canEdit)
        }
        .onChange(of: document.noteAsked, initial: true) { if document.noteAsked > 0 { isWriting = true } }
    }

    private func setTimed(_ isTimed: Bool) { document.noteTime = isTimed ? document.transport.position : nil }

    private func add() {
        document.addNote(draft, at: document.noteTime)
        draft = ""
        // so that Space plays again
        isWriting = false
    }
}

private struct NoteRow: View {
    let document: Document
    let note: Note
    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle("Done", isOn: Binding(get: { note.isDone }, set: { document.setDone($0, note) }))
                .toggleStyle(Tick()).disabled(!document.canEdit)
            VStack(alignment: .leading, spacing: 2) {
                if isEditing {
                    TextField("Note", text: $draft, axis: .vertical).focused($isFocused)
                        .onAppear { draft = note.text }
                        // as for a `Name`
                        .task {
                            try? await Task.sleep(for: .milliseconds(50))
                            isFocused = true
                        }
                        .onSubmit(finish)
                        .onExitCommand { isEditing = false }
                        .onChange(of: isFocused) { if !isFocused { finish() } }
                } else {
                    Text(note.text).strikethrough(note.isDone)
                        .foregroundStyle(note.isDone ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        // Both, or one click would wait to see if it's two.
                        .simultaneousGesture(TapGesture().onEnded { document.goTo(note) })
                        .simultaneousGesture(TapGesture(count: 2).onEnded { isEditing = document.canEdit })
                        .accessibilityAddTraits(.isButton)
                }
                // under it, so that all the ticks are level with a note
                if let time = note.time {
                    Button(clock(time.seconds, places: 1)) {
                        document.goTo(note)
                    }
                    .buttonStyle(.link).font(.caption.monospacedDigit()).help("Go there")
                    .opacity(note.isDone ? 0.6 : 1)
                }
            }
        }
        .animation(.easeOut(duration: 0.25), value: note.isDone)
        .contextMenu {
            Button("Edit") { isEditing = true }
            Button("Delete", role: .destructive) { document.remove(note) }
        }
    }

    private func finish() {
        guard isEditing else { return }
        isEditing = false
        document.change(note, text: draft)
    }
}

/// A round tick that fills and is drawn in, level with the first line of what's
/// beside it.
struct Tick: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { Face(isOn: configuration.$isOn) }

    private struct Face: View {
        @Binding var isOn: Bool
        @State private var isOver = false
        @Environment(\.accessibilityReduceMotion) private var isStill

        var body: some View {
            Button {
                isOn.toggle()
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            } label: {
                ZStack {
                    Circle().strokeBorder(isOver ? .primary : .secondary, lineWidth: 1.5)
                    Circle().fill(.tint).scaleEffect(isOn || isStill ? 1 : 0.2).opacity(isOn ? 1 : 0)
                    Mark().trim(to: isOn || isStill || isOver ? 1 : 0)
                        .stroke(
                            isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.tertiary),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                        )
                        .opacity(isOn || isOver ? 1 : 0)
                }
                .frame(width: 18, height: 18).contentShape(Circle().inset(by: -4))
            }
            .buttonStyle(Press(isStill: isStill))
            .onHover { isOver = $0 }
            .animation(isStill ? nil : .spring(duration: 0.35, bounce: 0.45), value: isOn)
            .accessibilityLabel("Done").accessibilityAddTraits(.isToggle).accessibilityValue(isOn ? "On" : "Off")
            // half a capital's height above the line
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.6 }
        }
    }

    private struct Press: ButtonStyle {
        let isStill: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.scaleEffect(configuration.isPressed && !isStill ? 0.8 : 1)
                .animation(.spring(duration: 0.3, bounce: 0.6), value: configuration.isPressed)
        }
    }

    private struct Mark: Shape {
        func path(in box: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: box.width * 0.29, y: box.height * 0.53))
                path.addLine(to: CGPoint(x: box.width * 0.44, y: box.height * 0.68))
                path.addLine(to: CGPoint(x: box.width * 0.72, y: box.height * 0.35))
            }
        }
    }
}
