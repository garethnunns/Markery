import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Space plays and pauses whatever was clicked last: a list or a button would
/// otherwise keep the key for itself.
class PlayingWindow: NSWindow {
    var playOrPause: () -> Void = {}
    /// The project's main window, which may be this one's controller.
    weak var project: ProjectWindow?

    /// AppKit's windows have an undo of their own, which the menu finds before
    /// the project's. It's only wanted for what's being typed.
    @objc func undo(_ sender: Any?) {
        if let typing { typing.undo() } else { project?.undo(sender) }
    }

    @objc func redo(_ sender: Any?) {
        if let typing { typing.redo() } else { project?.redo(sender) }
    }

    /// The menus work the project from any of its windows.
    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if let project, project.responds(to: action) { return project }
        return super.supplementalTarget(forAction: action, sender: sender)
    }

    private var typing: UndoManager? { firstResponder is NSText ? firstResponder?.undoManager : nil }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            guard let typing else { return project?.validateMenuItem(item) ?? false }
            item.title = typing.undoMenuItemTitle
            return typing.canUndo
        case #selector(redo(_:)):
            guard let typing else { return project?.validateMenuItem(item) ?? false }
            item.title = typing.redoMenuItemTitle
            return typing.canRedo
        default: return super.validateMenuItem(item)
        }
    }

    /// A click away from what's being typed finishes it. Most of what can be
    /// clicked here has no use for the keys, so it would never lose them.
    func finishTyping(clickedAt place: NSPoint) {
        guard let text = firstResponder as? NSText else { return }
        // what's typed in is laid over the field it's for
        let field = text.delegate as? NSView ?? text
        if !field.bounds.contains(field.convert(place, from: nil)) { makeFirstResponder(nil) }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            finishTyping(clickedAt: event.locationInWindow)
        }
        let isPlain = event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
        guard event.type == .keyDown, event.charactersIgnoringModifiers == " ", isPlain, attachedSheet == nil,
            !(firstResponder is NSText)
        else { return super.sendEvent(event) }
        // held down, it's still pressed once
        if !event.isARepeat { playOrPause() }
    }
}

final class ProjectWindow: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let project: Document
    private let closed: (ProjectWindow) -> Void
    private var timer: Timer?
    private(set) var panels: PanelWindows?
    private var media: PlayingWindow?

    /// `showsPanels` is for tests, which put nothing on the screen.
    init(_ project: Document, showsPanels: Bool = true, closed: @escaping (ProjectWindow) -> Void) {
        self.project = project
        self.closed = closed
        let window = PlayingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        super.init(window: window)
        window.project = self
        let host = NSHostingController(
            rootView: ProjectView(
                document: project, chooseFiles: { [weak self] in await self?.choose(project: $0) ?? [] },
                chooseVersion: { [weak self] in self?.addVersion(nil) },
                savePages: { [weak self] data, name in self?.save(pages: data, as: name) },
                exportPlace: { [weak self] in await self?.place(for: $0, named: $1) }))
        host.sceneBridgingOptions = [.toolbars, .title]
        // Its smallest size is set here: worked out from what's inside, the
        // whole window is measured again at each change.
        host.sizingOptions = []
        window.contentViewController = host
        window.contentMinSize = NSSize(width: 820, height: 420)
        window.playOrPause = { [weak project] in project?.playOrPauseTrack() }
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 1200, height: 720))
        window.center()
        window.setFrameAutosaveName(project.url.path)
        window.representedURL = project.url
        window.isReleasedWhenClosed = false
        window.delegate = self
        panels = PanelWindows(self, shows: showsPanels)
        // What other people have changed arrives as files, whenever they sync.
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.project.refresh() }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func windowDidBecomeKey(_ notification: Notification) { project.refresh() }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        panels?.close()
        media?.close()
        project.close()
        closed(self)
    }

    // MARK: Menus

    @objc func undo(_ sender: Any?) { project.undo() }
    @objc func redo(_ sender: Any?) { project.redo() }
    @objc func playOrPause(_ sender: Any?) { project.transport.toggle() }
    @objc func goToStart(_ sender: Any?) { project.transport.seek(to: 0) }

    @objc func addMarker(_ sender: Any?) { project.addMarker(at: project.transport.position) }
    @objc func addToLane(_ sender: NSMenuItem) { project.addMarker(inLane: sender.tag) }
    @objc func nextMarker(_ sender: Any?) { project.goToMarker(1) }
    @objc func previousMarker(_ sender: Any?) { project.goToMarker(-1) }
    @objc func addSection(_ sender: Any?) { project.addSection(at: project.transport.position) }
    @objc func nextSection(_ sender: Any?) { project.goToSection(1) }
    @objc func previousSection(_ sender: Any?) { project.goToSection(-1) }
    @objc func addNote(_ sender: Any?) { project.askForNote() }
    @objc func toggleTracks(_ sender: Any?) { project.layout.toggle(.tracks) }
    @objc func toggleMarkers(_ sender: Any?) { project.layout.toggle(.markers) }
    @objc func showMedia(_ sender: Any?) {
        if media == nil {
            // so that what an empty list says is in the middle of a stripe
            let size = NSSize(width: 760, height: 454)
            let window = PlayingWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            let host = NSHostingController(rootView: MediaList(document: project))
            host.sizingOptions = []
            window.contentViewController = host
            window.setContentSize(size)
            window.contentMinSize = NSSize(width: 520, height: 240)
            window.title = "Media Manager - \(project.name)"
            window.isReleasedWhenClosed = false
            window.project = self
            window.playOrPause = { [weak project] in project?.playOrPauseTrack() }
            window.center()
            media = window
        }
        media?.makeKeyAndOrderFront(nil)
    }
    @objc func toggleLyrics(_ sender: Any?) { project.layout.toggle(.lyrics) }
    @objc func findLyrics(_ sender: Any?) { project.asksForLyrics = true }
    @objc func toggleNotes(_ sender: Any?) { project.layout.toggle(.notes) }
    @objc func toggleStem(_ sender: Any?) { project.layout.toggle(.stem) }
    @objc func toggleShowView(_ sender: Any?) { project.layout.toggle(.show) }
    @objc func toggleWaterfall(_ sender: Any?) { project.layout.toggle(.waterfall) }
    @objc func toggleDesk(_ sender: Any?) { project.layout.toggle(.desk) }
    @objc func toggleVideo(_ sender: Any?) { project.layout.toggle(.video) }
    @objc func toggleVersions(_ sender: Any?) { project.layout.toggle(.versions) }
    @objc func switchVersion(_ sender: Any?) { project.switchVersion() }
    @objc func addVersion(_ sender: Any?) {
        guard let track = project.track else { return }
        Task { project.offer(await choose("Add"), to: track, asVersion: true) }
    }
    @objc func splitShow(_ sender: Any?) { project.splitsShow = true }
    @objc func lineUp(_ sender: Any?) { project.lineUp() }
    @objc func goBetween(_ sender: Any?) { project.goBetweenShowAndTrack() }
    @objc func toggleHistory(_ sender: Any?) { project.layout.toggle(.history) }
    @objc func useLayout(_ item: NSMenuItem) {
        if let named = Layouts.shared.all.first(where: { $0.name == item.title }) { project.layout = named.layout }
    }
    @objc func saveLayout(_ sender: Any?) { project.savesLayout = true }
    @objc func followPlayhead(_ sender: Any?) { project.followsPlayhead.toggle() }
    @objc func toggleEmptyLanes(_ sender: Any?) { project.showsEmptyLanes.toggle() }
    @objc func toggleMetronome(_ sender: Any?) { Routes.shared.metronome.isOn.toggle() }
    @objc func toggleCountIn(_ sender: Any?) {
        Routes.shared.metronome.bars = Routes.shared.metronome.bars > 0 ? 0 : 1
    }
    @objc func toggleShowMode(_ sender: Any?) { project.lock(!project.isLocked) }
    @objc func toggleLoop(_ sender: Any?) { project.toggleLoop() }
    @objc func tapTempo(_ sender: Any?) { project.tap() }
    @objc func splitStem(_ sender: Any?) { project.splitAsked = project.stemToSplit }
    @objc func findTempo(_ sender: Any?) { project.findTempo() }
    @objc func findSections(_ sender: Any?) { project.findSections() }
    @objc func addTempo(_ sender: Any?) { project.addTempo(at: project.transport.position) }
    @objc func snapMarkers(_ sender: Any?) { project.snapMarkersToGrid() }
    @objc func snapMarkersToBeats(_ sender: Any?) { project.snapMarkersToGrid(.beats(1)) }
    @objc func snapMarkersToHalves(_ sender: Any?) { project.snapMarkersToGrid(.beats(2)) }
    @objc func toggleSnapping(_ sender: Any?) { project.snaps.toggle() }
    @objc func toggleSnapTarget(_ item: NSMenuItem) {
        let target = Document.SnapTarget.allCases[item.tag]
        project.setSnaps(!project.snapsTo(target), to: target)
    }
    @objc func showCues(_ sender: Any?) { project.exchange = .cues }
    @objc func newLane(_ sender: Any?) { project.addLane() }
    @objc func newStack(_ sender: Any?) { project.addStack() }
    @objc func addLanes(_ item: NSMenuItem) {
        if let template = LaneTemplates.shared[item.title] { project.addLanes(template) }
    }
    @objc func saveLanes(_ sender: Any?) { project.savesLanes = true }
    @objc func repeatMarkers(_ sender: Any?) { project.repeatChosen() }
    @objc func zoomIn(_ sender: Any?) { project.view.zoom(2) }
    @objc func zoomOut(_ sender: Any?) { project.view.zoom(0.5) }
    @objc func zoomToFit(_ sender: Any?) { project.view.fit() }
    @objc func expandSoloed(_ sender: Any?) { project.expandsSoloed.toggle() }
    @objc func colourWaveforms(_ sender: Any?) { project.isColoured.toggle() }

    @objc func newTrack(_ sender: Any?) { project.addTrack() }
    @objc func importTracks(_ sender: Any?) { project.exchange = .importing }

    /// Asks for files, or for another project, over the sheet that it's asked
    /// from.
    private func choose(project: Bool = false, _ prompt: String = "Choose") async -> [URL] {
        guard let window = window?.attachedSheet ?? window else { return [] }
        let panel = NSOpenPanel()
        if project {
            panel.allowedContentTypes = [UTType(filenameExtension: "markery") ?? .package]
            panel.message = "Choose the project to import from. It won't be changed."
        } else {
            panel.allowedContentTypes =
                [.audiovisualContent, .folder] + Document.sheetTypes.compactMap { UTType(filenameExtension: $0) }
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = true
        }
        panel.prompt = prompt
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : []
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            item.title = project.undoLabel.map { "Undo \($0)" } ?? "Undo"
            return project.undoLabel != nil
        case #selector(redo(_:)):
            item.title = project.redoLabel.map { "Redo \($0)" } ?? "Redo"
            return project.redoLabel != nil
        case #selector(playOrPause(_:)):
            item.title = project.transport.isPlaying ? "Pause" : "Play"
            return project.track != nil
        case #selector(goToStart(_:)), #selector(nextMarker(_:)), #selector(previousMarker(_:)),
            #selector(nextSection(_:)), #selector(previousSection(_:)),
            #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(zoomToFit(_:)):
            return project.track != nil
        case #selector(addMarker(_:)), #selector(addSection(_:)), #selector(addNote(_:)),
            #selector(tapTempo(_:)), #selector(addTempo(_:)):
            return project.track != nil && project.canEdit
        case #selector(snapMarkers(_:)), #selector(snapMarkersToBeats(_:)), #selector(snapMarkersToHalves(_:)):
            return project.canEdit && !project.tempo.isEmpty && !project.chosenMarkers.isEmpty
        case #selector(toggleSnapping(_:)):
            item.state = project.snaps ? .on : .off
            return true
        case #selector(toggleSnapTarget(_:)):
            item.state = project.snapsTo(Document.SnapTarget.allCases[item.tag]) ? .on : .off
            return project.snaps
        case #selector(splitStem(_:)): return project.stemToSplit != nil
        case #selector(findTempo(_:)), #selector(findSections(_:)): return project.canFind
        case #selector(newLane(_:)), #selector(newStack(_:)), #selector(addLanes(_:)): return project.canEdit
        case #selector(saveLanes(_:)): return !project.lanes.isEmpty
        case #selector(repeatMarkers(_:)): return project.canRepeat
        case #selector(addToLane(_:)):
            let lane = project.lanes.indices.contains(item.tag) ? project.lanes[item.tag] : nil
            item.title = lane?.name ?? "Lane \(item.tag + 1)"
            return lane != nil && project.track != nil && project.canEdit
        case #selector(toggleLoop(_:)):
            item.state = project.transport.loop == nil ? .off : .on
            return project.track != nil
        case #selector(toggleMetronome(_:)):
            item.state = Routes.shared.metronome.isOn ? .on : .off
            return true
        case #selector(toggleCountIn(_:)):
            item.state = Routes.shared.metronome.bars > 0 ? .on : .off
            return true
        case #selector(toggleShowMode(_:)):
            item.state = project.isLocked ? .on : .off
            return project.canLock
        case #selector(toggleNotes(_:)):
            item.title = project.layout.shows(.notes) ? "Hide Notes" : "Show Notes"
            return project.track != nil
        case #selector(toggleLyrics(_:)):
            item.title = project.layout.shows(.lyrics) ? "Hide Lyrics" : "Show Lyrics"
            return project.track != nil
        case #selector(findLyrics(_:)): return project.canAskForLyrics
        case #selector(toggleStem(_:)):
            item.title = project.layout.shows(.stem) ? "Hide Details" : "Show Details"
            return project.track != nil
        case #selector(toggleMarkers(_:)):
            item.title = project.layout.shows(.markers) ? "Hide Marker List" : "Show Marker List"
            return project.track != nil
        case #selector(toggleTracks(_:)):
            item.title = project.layout.shows(.tracks) ? "Hide Tracks" : "Show Tracks"
            return true
        case #selector(toggleVideo(_:)):
            item.title = project.layout.shows(.video) ? "Hide Video" : "Show Video"
            return project.track != nil
        case #selector(toggleShowView(_:)):
            item.title = project.layout.shows(.show) ? "Hide Show View" : "Open Show View"
            return project.track != nil
        case #selector(toggleWaterfall(_:)):
            item.title = project.layout.shows(.waterfall) ? "Hide Waterfall" : "Show Waterfall"
            return project.track != nil
        case #selector(toggleDesk(_:)):
            item.title = project.layout.shows(.desk) ? "Hide grandMA3 Page" : "Show grandMA3 Page"
            return project.track != nil
        case #selector(toggleVersions(_:)):
            item.title = project.layout.shows(.versions) ? "Hide Versions" : "Show Versions"
            return project.track != nil
        case #selector(splitShow(_:)): return project.isShow && project.canEdit && !project.isImporting
        case #selector(lineUp(_:)): return project.canLineUp
        case #selector(goBetween(_:)):
            let name = project.otherSide
            item.title = name.map { "Go to \($0)" } ?? "Go Between Show Record and Track"
            return name != nil
        case #selector(switchVersion(_:)): return project.versions.count > 1
        case #selector(addVersion(_:)):
            return project.track != nil && project.canEdit && !project.isImporting && project.plan == nil
        case #selector(toggleHistory(_:)):
            item.title = project.layout.shows(.history) ? "Hide History" : "Show History"
            return true
        case #selector(useLayout(_:)):
            let named = Layouts.shared.all.first { $0.name == item.title }
            item.state = named?.layout == project.layout ? .on : .off
            return named != nil
        case #selector(toggleEmptyLanes(_:)):
            item.title = project.showsEmptyLanes ? "Hide Empty Lanes" : "Show Empty Lanes"
            return project.track != nil
        case #selector(followPlayhead(_:)):
            item.state = project.followsPlayhead ? .on : .off
            return true
        case #selector(expandSoloed(_:)):
            item.state = project.expandsSoloed ? .on : .off
            return true
        case #selector(colourWaveforms(_:)):
            item.state = project.isColoured ? .on : .off
            return true
        case #selector(printCues(_:)), #selector(syncWithReaper(_:)):
            return project.track != nil
        case #selector(export(_:)): return !project.project.all(.track).isEmpty
        case #selector(syncWithGrandMA3(_:)):
            return !project.markers.isEmpty || !project.sections.isEmpty || !project.lyrics.isEmpty
        case #selector(newTrack(_:)), #selector(importTracks(_:)):
            return project.canEdit && !project.isImporting && project.plan == nil
        default: return true
        }
    }
}
