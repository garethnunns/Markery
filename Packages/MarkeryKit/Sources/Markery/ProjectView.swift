import MarkeryEngine
import MarkeryModel
import SwiftUI

/// All of a project's window.
struct ProjectView: View {
    @Bindable var document: Document
    let chooseFiles: () -> Void

    var body: some View {
        NavigationSplitView {
            SongList(document: document).navigationSplitViewColumnWidth(min: 180, ideal: 230, max: 400)
        } detail: {
            VStack(spacing: 0) {
                notices
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    // onto a song, they're its stems
                    .dropDestination(for: URL.self) { urls, _ in
                        document.offer(urls, to: document.song)
                        return true
                    }
            }
        }
        .navigationTitle(document.song?[.name] ?? document.name)
        .navigationSubtitle(document.song == nil ? "" : document.name)
        .toolbar { toolbar }
        .sheet(isPresented: Binding(get: { document.plan != nil }, set: { if !$0 { document.cancelImport() } })) {
            ImportSheet(document: document)
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { document.error != nil }, set: { if !$0 { document.error = nil } })
        ) {
        } message: {
            Text(document.error ?? "")
        }
        .frame(minWidth: 820, minHeight: 420)
    }

    @ViewBuilder private var detail: some View {
        if let song = document.song {
            SongView(document: document, song: song).id(song.id)
                .inspector(isPresented: $document.showsNotes) {
                    NotesPanel(document: document).inspectorColumnWidth(min: 200, ideal: 260, max: 420)
                }
        } else if document.project.all(.song).isEmpty {
            ContentUnavailableView {
                Label("Drop Songs or Stems Here", systemImage: "waveform.badge.plus")
            } description: {
                Text("A folder of stems is one song.")
            } actions: {
                Button("Choose Files…", action: chooseFiles).disabled(!document.canEdit)
            }
        } else {
            ContentUnavailableView("No Song Chosen", systemImage: "music.note")
        }
    }

    @ViewBuilder private var notices: some View {
        if !document.canEdit { Notice(text: Document.say(ProjectError.readOnly)) }
        if !document.problems.isEmpty { Notice(text: problems) }
        if let problem = document.transport.problem { Notice(text: problem) }
    }

    private var problems: String {
        let isWaiting = document.problems.allSatisfy {
            switch $0 {
            case .missingEdits, .unfinished: true
            case .unreadableFile, .unreadableLine: false
            }
        }
        return isWaiting
            ? "Some changes to this project haven't arrived yet." : "Part of this project's history can't be read."
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        let transport = document.transport
        ToolbarItemGroup(placement: .principal) {
            Button("Go to Start", systemImage: "backward.end.fill") { transport.seek(to: 0) }.help("Go to the start")
            Button(
                transport.isPlaying ? "Pause" : "Play", systemImage: transport.isPlaying ? "pause.fill" : "play.fill"
            ) { transport.toggle() }
            .help(transport.isPlaying ? "Pause" : "Play")
            Toggle(
                "Loop", systemImage: "repeat",
                isOn: Binding(get: { transport.loop != nil }, set: { _ in document.toggleLoop() })
            )
            .help("Go round the section or markers you've chosen").disabled(document.song == nil)
        }
        ToolbarItem(placement: .principal) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !transport.isPlaying)) { _ in
                HStack(spacing: 10) {
                    if let place = document.tempo.place(at: transport.position) {
                        Text("\(place.bar).\(place.beat)").frame(minWidth: 40, alignment: .trailing)
                            .help("Bar and beat")
                    }
                    Text("\(clock(transport.position, places: 1)) / \(clock(document.length))")
                }
                .font(.body.monospacedDigit()).padding(.horizontal, 10).frame(minWidth: 110)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Picker("Output", selection: Bindable(transport).chosen) {
                    Text("Mac's Output (\(transport.system?.name ?? "none"))").tag(String?.none)
                    Divider()
                    ForEach(transport.devices) { Text($0.name).tag(String?.some($0.name)) }
                    if let chosen = transport.chosen, !transport.devices.contains(where: { $0.name == chosen }) {
                        Text("\(chosen) (not connected)").tag(String?.some(chosen))
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label(transport.device?.name ?? transport.chosen ?? "Output", systemImage: "hifispeaker.fill")
            }
            .help("Where the sound goes")
        }
        ToolbarItem(placement: .primaryAction) {
            Toggle("Notes", systemImage: "note.text", isOn: $document.showsNotes).help("This song's notes")
        }
        ToolbarItem(placement: .primaryAction) {
            if document.isScanning {
                ProgressView().controlSize(.small)
            } else {
                Button("Import", systemImage: "plus", action: chooseFiles).help("Add songs or stems")
                    .disabled(!document.canEdit)
            }
        }
    }
}

private struct Notice: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .symbolRenderingMode(.multicolor)
            .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary)
    }
}

private struct SongList: View {
    @Bindable var document: Document
    @State private var renaming: String?

    var body: some View {
        List(selection: $document.selection) {
            ForEach(document.lists) { list in
                Section(list[.name] ?? "") {
                    ForEach(document.rows(in: list)) { row($0) }
                        .onMove { document.move($0, to: $1, in: list) }
                }
            }
            if !document.loose.isEmpty {
                Section(document.lists.isEmpty ? "Songs" : "Not in a List") { ForEach(document.loose) { row($0) } }
            }
        }
        .onDeleteCommand { if let song = document.song { document.remove(song) } }
        .dropDestination(for: URL.self) { urls, _ in
            document.offer(urls)
            return true
        }
    }

    private func row(_ row: Document.Row) -> some View {
        Name(
            text: row.song[.name] ?? "Untitled",
            isEditing: Binding(get: { renaming == row.id }, set: { renaming = $0 ? row.id : nil })
        ) { document.rename(row.song, to: $0) }
        .tag(row.id)
        .contextMenu {
            Button("Rename") { renaming = row.id }.disabled(!document.canEdit)
            Button("Remove Song", role: .destructive) { document.remove(row.song) }.disabled(!document.canEdit)
        }
    }
}
