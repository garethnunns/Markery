import MarkeryEngine
import MarkeryModel
import SwiftUI

/// All of a project's window.
struct ProjectView: View {
    @Bindable var document: Document
    let chooseFiles: () -> Void
    var chooseVersion: () -> Void = {}
    var savePages: (Data, String) -> Void = { _, _ in }
    var export: (Editor, @escaping (URL) async throws -> Void) -> Void = { _, _ in }
    @State private var showsTimecode = false
    @State private var showsOutputs = false

    var body: some View {
        VStack(spacing: 0) {
            notices
            Docks(document: document) {
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    // onto a track, they're its stems
                    .dropDestination(for: URL.self) { urls, _ in
                        document.offer(urls, to: document.track)
                        return true
                    }
            }
        }
        .navigationTitle(document.track?[.name] ?? document.name)
        .navigationSubtitle(document.track == nil ? "" : document.name)
        .toolbar { toolbar }
        .onChange(of: document.asksForVersion) { chooseVersion() }
        .sheet(isPresented: Binding(get: { document.plan != nil }, set: { if !$0 { document.cancelImport() } })) {
            ImportSheet(document: document)
        }
        .sheet(item: $document.typeAsked) { TypeSheet(document: document, draft: $0) }
        .sheet(item: $document.splitAsked) { SplitSheet(document: document, stem: $0) }
        .sheet(isPresented: $document.splitsShow) { ShowSheet(document: document) }
        .sheet(isPresented: $document.asksForLyrics) { LyricsSheet(document: document) }
        .sheet(isPresented: $document.prints) { PrintSheet(document: document, save: savePages) }
        .sheet(isPresented: $document.savesLanes) { SaveLanesSheet(document: document) }
        .sheet(isPresented: $document.savesLayout) { SaveLayoutSheet(document: document) }
        .sheet(item: $document.exchange) {
            switch $0 {
            case .reaper: ReaperSyncSheet(document: document)
            case .grandMA3: GrandMA3Sheet(document: document)
            case .grandMA3Macros: GrandMA3MacrosSheet(document: document)
            case .fromGrandMA3: FromGrandMA3Sheet(document: document)
            case .fromCuePilot: FromCuePilotSheet(document: document)
            case .project: if let other = document.other { ProjectImportSheet(document: document, other: other) }
            case .cues: CueSheet(document: document)
            case .premiere: EditSheet(document: document, editor: .premiere) { export(.premiere, $0) }
            case .afterEffects: EditSheet(document: document, editor: .afterEffects) { export(.afterEffects, $0) }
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
        if let track = document.track {
            // Kept from track to track: a new one each time takes far longer.
            TrackView(document: document, track: track)
        } else if document.project.all(.track).isEmpty {
            ContentUnavailableView {
                Label("Drop Tracks or Stems Here", systemImage: "waveform.badge.plus")
            } description: {
                Text("A folder of stems is one track.")
            } actions: {
                Button("Choose Files…", action: chooseFiles).disabled(!document.canEdit)
                Button("New Track") { document.addTrack() }.disabled(!document.canEdit)
            }
        } else {
            ContentUnavailableView("No Track Chosen", systemImage: "music.note")
        }
    }

    @ViewBuilder private var notices: some View {
        if let edit = document.looking {
            PastBar(document: document, edit: edit)
        } else if document.isLocked {
            HStack {
                Label("Show mode: nothing can be changed.", systemImage: "lock.fill")
                Spacer()
                Button("Turn Off") { document.lock(false) }.controlSize(.small)
            }
            .padding(.horizontal, 10).padding(.vertical, 5).background(.quaternary)
        } else if !document.canEdit {
            Notice(text: Document.say(ProjectError.readOnly))
        }
        if !document.problems.isEmpty { Notice(text: problems) }
        if let problem = document.transport.problem { Notice(text: problem) }
        if let problem = TimecodeOut.shared.problem { Notice(text: problem) }
        if let problem = TimecodeOut.shared.cueProblem { Notice(text: problem) }
        if let problem = document.transport.ltcProblem { Notice(text: problem) }
        ForEach(document.transport.lost, id: \.stem) { lost in
            Notice(text: "\(lost.stem) goes to \(lost.device), which isn't connected or hasn't got those outputs.")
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
            Toggle("Tracks", systemImage: Panel.tracks.icon, isOn: shows(.tracks)).help(
                "The tracks and lists", as: #selector(ProjectWindow.toggleTracks(_:)))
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
            .disabled(document.track == nil)
        }
        ToolbarItem(placement: .principal) {
            Clock(document: document).frame(width: ClockView.size.width, height: ClockView.size.height)
                .padding(.horizontal, 6)
        }
        ToolbarItem(placement: .primaryAction) {
            Button("Timecode", systemImage: "clock.badge") { showsTimecode.toggle() }
                .symbolVariant(TimecodeOut.shared.sendsAnything || TimecodeIn.shared.kind != .off ? .fill : .none)
                .help(
                    TimecodeIn.shared.kind != .off
                        ? "Following \(TimecodeIn.shared.kind.name)"
                        : TimecodeOut.shared.sendsAnything ? "Sending timecode" : "Send or follow LTC, MTC or Art-Net"
                )
                .popover(isPresented: $showsTimecode, arrowEdge: .bottom) {
                    TimecodePanel(document: document, out: .shared)
                }
        }
        ToolbarItem(placement: .primaryAction) { MainLevel() }
        ToolbarItem(placement: .primaryAction) {
            Button(transport.device?.name ?? transport.chosen ?? "Output", systemImage: "hifispeaker.fill") {
                showsOutputs.toggle()
            }
            .popover(isPresented: $showsOutputs, arrowEdge: .bottom) {
                OutputPanel(transport: transport, types: document.stemTypes)
            }
            .help("Where the sound goes, with its delay and EQ")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(
                "Show Mode", systemImage: document.isLocked ? "lock.fill" : "lock.open",
                isOn: Binding(get: { document.isLocked }, set: { document.lock($0) })
            )
            .disabled(!document.canLock)
            .help("Stop anything being changed during a show", as: #selector(ProjectWindow.toggleShowMode(_:)))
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
                "This track's notes", as: #selector(ProjectWindow.toggleNotes(_:)))
            Toggle("Lyrics", systemImage: Panel.lyrics.icon, isOn: shows(.lyrics)).help(
                "This track's lyrics", as: #selector(ProjectWindow.toggleLyrics(_:)))
            Toggle("Details", systemImage: "slider.horizontal.3", isOn: shows(.stem))
                .help(
                    "The track's start and key, or the stems you've chosen", as: #selector(ProjectWindow.toggleStem(_:))
                )
            Menu {
                ForEach([Panel.show, .waterfall, .desk, .video, .versions, .history], id: \.self) { panel in
                    Toggle(panel.name, systemImage: panel.icon, isOn: shows(panel))
                }
            } label: {
                Label("More Panels", systemImage: "ellipsis.rectangle")
            }
            .menuIndicator(.hidden).help("Show view, waterfall, grandMA3 page, video, versions and history")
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
            if document.isScanning || document.isLiningUp {
                ProgressView().controlSize(.small)
                    .help(document.isLiningUp ? "Lining up the recordings" : "Looking through the files")
            } else {
                Button("Import", systemImage: "plus", action: chooseFiles).help(
                    "Add tracks or stems", as: #selector(ProjectWindow.importFiles(_:))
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
