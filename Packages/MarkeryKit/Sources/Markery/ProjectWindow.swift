import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class ProjectWindow: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let project: Document
    private let closed: (ProjectWindow) -> Void
    private var timer: Timer?

    init(_ project: Document, closed: @escaping (ProjectWindow) -> Void) {
        self.project = project
        self.closed = closed
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        super.init(window: window)
        let host = NSHostingController(
            rootView: ProjectView(document: project) { [weak self] in self?.importFiles(nil) })
        host.sceneBridgingOptions = [.toolbars, .title]
        host.sizingOptions = .minSize
        window.contentViewController = host
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 1200, height: 720))
        window.center()
        window.setFrameAutosaveName(project.url.path)
        window.representedURL = project.url
        window.isReleasedWhenClosed = false
        window.delegate = self
        // What other people have changed arrives as files, whenever they sync.
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.project.refresh() }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func windowDidBecomeKey(_ notification: Notification) { project.refresh() }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        project.close()
        closed(self)
    }

    // MARK: Menus

    @objc func undo(_ sender: Any?) { project.undo() }
    @objc func redo(_ sender: Any?) { project.redo() }
    @objc func playOrPause(_ sender: Any?) { project.transport.toggle() }
    @objc func goToStart(_ sender: Any?) { project.transport.seek(to: 0) }

    @objc func importFiles(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audiovisualContent, .folder]
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Import"
        panel.beginSheetModal(for: window) { [project] answer in
            if answer == .OK { project.offer(panel.urls) }
        }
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
            return project.song != nil
        case #selector(goToStart(_:)): return project.song != nil
        case #selector(importFiles(_:)): return project.canEdit && !project.isImporting && project.plan == nil
        default: return true
        }
    }
}
