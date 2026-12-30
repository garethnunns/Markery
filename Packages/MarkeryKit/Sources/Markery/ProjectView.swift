import MarkeryEngine
import MarkeryModel
import SwiftUI

/// All of a project's window.
struct ProjectView: View {
    @Bindable var document: Document
    let chooseFiles: () -> Void
    @State private var showsTimecode = false

    var body: some View {
        VStack(spacing: 0) {
            notices
            Docks(document: document) {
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
        .sheet(item: $document.splitAsked) { SplitSheet(document: document, stem: $0) }
        .sheet(isPresented: $document.savesLayout) { SaveLayoutSheet(document: document) }
        .sheet(item: $document.exchange) {
            switch $0 {
            case .reaper: ReaperSheet(document: document)
            case .grandMA3: GrandMA3Sheet(document: document)
            }
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { document.error != nil }, set: { if !$0 { document.error = nil } })
        ) {
        } message: {
            Text(document.error ?? "")
        }
    }

    @ViewBuilder private var detail: some View {
        if let song = document.song {
            // Kept from song to song: a new one each time takes far longer.
            SongView(document: document, song: song)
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
        if let problem = TimecodeOut.shared.problem { Notice(text: problem) }
        if let output = TimecodeOut.shared.ltcOutput, let device = document.transport.device, output >= device.outputs {
            Notice(text: "\(device.name) has no output \(output + 1), so there's no LTC.")
        }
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

    private func shows(_ panel: Panel) -> Binding<Bool> {
        Binding(
            get: { document.layout.shows(panel) },
            set: { isOn in if isOn { document.layout.show(panel) } else { document.layout.hide(panel) } })
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        let transport = document.transport
        ToolbarItem(placement: .navigation) {
            Toggle("Songs", systemImage: Panel.songs.icon, isOn: shows(.songs)).help(
                "The songs and lists", as: #selector(ProjectWindow.toggleSongs(_:)))
        }
        ToolbarItemGroup(placement: .principal) {
            Button("Go to Start", systemImage: "backward.end.fill") { transport.seek(to: 0) }.help(
                "Go to the start", as: #selector(ProjectWindow.goToStart(_:)))
            Button("Go to Start of Section", systemImage: "backward.fill") { document.goToSection(-1) }
                .help(
                    "Go to the start of the section. Again for the one before.",
                    as: #selector(ProjectWindow.previousSection(_:))
                ).disabled(document.sections.isEmpty)
            Button(
                transport.isPlaying ? "Pause" : "Play", systemImage: transport.isPlaying ? "pause.fill" : "play.fill"
            ) { transport.toggle() }
            .help(transport.isPlaying ? "Pause" : "Play", as: #selector(ProjectWindow.playOrPause(_:)))
            Toggle(
                "Loop", systemImage: "repeat",
                isOn: Binding(get: { transport.loop != nil }, set: { _ in document.toggleLoop() })
            )
            .help("Go round the section or markers you've chosen", as: #selector(ProjectWindow.toggleLoop(_:)))
            .disabled(document.song == nil)
        }
        ToolbarItem(placement: .principal) {
            Clock(document: document).frame(width: ClockView.size.width, height: ClockView.size.height)
                .padding(.horizontal, 6)
        }
        ToolbarItem(placement: .primaryAction) {
            Button("Timecode", systemImage: "clock.badge") { showsTimecode.toggle() }
                .symbolVariant(TimecodeOut.shared.sendsAnything ? .fill : .none)
                .help(TimecodeOut.shared.sendsAnything ? "Sending timecode" : "Send LTC, MTC or Art-Net")
                .popover(isPresented: $showsTimecode, arrowEdge: .bottom) {
                    TimecodePanel(document: document, out: .shared)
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
            Toggle("Follow Playhead", systemImage: "arrow.right.to.line", isOn: $document.followsPlayhead)
                .help("Scroll along with the playhead", as: #selector(ProjectWindow.followPlayhead(_:)))
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle("Snapping", systemImage: "arrow.right.and.line.vertical.and.arrow.left", isOn: $document.snaps)
                .help(
                    "Snapping. Hold Command as you drag to go without.", as: #selector(ProjectWindow.toggleSnapping(_:))
                )
            Menu {
                ForEach(Document.SnapTarget.allCases, id: \.self) { target in
                    Toggle(
                        target.name,
                        isOn: Binding(
                            get: { document.snapsTo(target) }, set: { document.setSnaps($0, to: target) }))
                }
            } label: {
                Label("Snap To", systemImage: "chevron.down").imageScale(.small)
            }
            .menuIndicator(.hidden).disabled(!document.snaps).help("What to snap to")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle("Markers", systemImage: "list.bullet", isOn: shows(.markers)).help(
                "All the markers and sections", as: #selector(ProjectWindow.toggleMarkers(_:)))
            Toggle("Notes", systemImage: "note.text", isOn: shows(.notes)).help(
                "This song's notes", as: #selector(ProjectWindow.toggleNotes(_:)))
            Toggle("Stem Details", systemImage: "slider.horizontal.3", isOn: shows(.stem))
                .help("Type, colour and file of the stems you've chosen", as: #selector(ProjectWindow.toggleStem(_:)))
            Menu {
                ForEach(Layouts.shared.all, id: \.name) { named in
                    Toggle(
                        named.name,
                        isOn: Binding(
                            get: { document.layout == named.layout }, set: { _ in document.layout = named.layout }))
                }
                Divider()
                Button("Save Layout…") { document.savesLayout = true }
            } label: {
                Label("Layouts", systemImage: "rectangle.3.group")
            }
            .menuIndicator(.hidden).help("Choose which panels are open and where")
        }
        ToolbarItem(placement: .primaryAction) {
            if document.isScanning {
                ProgressView().controlSize(.small)
            } else {
                Button("Import", systemImage: "plus", action: chooseFiles).help(
                    "Add songs or stems", as: #selector(ProjectWindow.importFiles(_:))
                )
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

struct SongList: View {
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
        .listStyle(.sidebar)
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
