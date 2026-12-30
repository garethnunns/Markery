import AppKit
import SwiftUI

/// A panel in a window of its own, for another screen. The menus and shortcuts
/// go on working its project, as if they were pressed in its main window.
final class PanelWindow: PlayingWindow {
    let panel: Panel
    private(set) weak var project: ProjectWindow?

    fileprivate init(_ panel: Panel, of project: ProjectWindow) {
        self.panel = panel
        self.project = project
        super.init(
            contentRect: NSRect(origin: .zero, size: Layout.windowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        contentMinSize = NSSize(width: 220, height: 140)
        collectionBehavior = [.fullScreenPrimary]
        let host = NSHostingController(rootView: PanelContent(document: project.project, panel: panel))
        host.sizingOptions = []
        contentViewController = host
        let more = NSTitlebarAccessoryViewController()
        more.layoutAttribute = .trailing
        let menu = NSHostingView(rootView: PanelMenu(document: project.project, panel: panel).padding(.trailing, 10))
        menu.frame.size = menu.fittingSize
        more.view = menu
        addTitlebarAccessoryViewController(more)
        playOrPause = { [weak document = project.project] in document?.playOrPauseSong() }
    }

    override var canBecomeMain: Bool { false }

    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if let project, project.responds(to: action) { return project }
        return super.supplementalTarget(forAction: action, sender: sender)
    }
}

/// Keeps a project's panel windows as its layout says.
@MainActor final class PanelWindows: NSObject, NSWindowDelegate {
    private unowned let project: ProjectWindow
    private(set) var windows: [Panel: PanelWindow] = [:]
    private var moved: [Panel: Task<Void, Never>] = [:]
    private var isClosed = false
    /// Off in tests, which don't put windows on the screen.
    private let shows: Bool

    init(_ project: ProjectWindow, shows: Bool = true) {
        self.project = project
        self.shows = shows
        super.init()
        watch()
    }

    private func watch() {
        guard !isClosed else { return }
        let document = project.project
        let wanted = withObservationTracking {
            document.layout.windows
        } onChange: { [weak self] in
            Task { @MainActor in self?.watch() }
        }
        use(wanted)
    }

    func use(_ wanted: [Layout.Own]) {
        for (panel, window) in windows where !wanted.contains(where: { $0.panel == panel }) {
            moved.removeValue(forKey: panel)?.cancel()
            windows[panel] = nil
            window.delegate = nil
            window.close()
        }
        let screens = NSScreen.screens.map(\.visibleFrame)
        for own in wanted {
            let isNew = windows[own.panel] == nil
            let window = windows[own.panel] ?? PanelWindow(own.panel, of: project)
            window.title = "\(own.panel.name) - \(project.project.name)"
            let frame = Layout.onScreen(own.frame, screens)
            if window.frame != frame, moved[own.panel] == nil, !window.styleMask.contains(.fullScreen) {
                window.delegate = nil
                window.setFrame(frame, display: true)
            }
            windows[own.panel] = window
            window.delegate = self
            if isNew, shows { window.orderFront(nil) }
        }
    }

    /// The project's closing, and its layout stays as it is.
    func close() {
        isClosed = true
        for own in project.project.layout.windows { keep(own.panel) }
        use([])
    }

    // MARK: Moved by hand

    func windowDidMove(_ notification: Notification) { moved(notification.object) }
    func windowDidResize(_ notification: Notification) { moved(notification.object) }

    private func moved(_ window: Any?) {
        guard let panel = (window as? PanelWindow)?.panel else { return }
        moved[panel]?.cancel()
        moved[panel] = Task { [weak self] in
            // it's told of each step along the way
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { self?.keep(panel) }
        }
    }

    private func keep(_ panel: Panel) {
        moved.removeValue(forKey: panel)?.cancel()
        guard let window = windows[panel], !window.styleMask.contains(.fullScreen) else { return }
        project.project.layout.place(panel, at: window.frame)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let panel = (sender as? PanelWindow)?.panel else { return true }
        keep(panel)
        project.project.layout.hide(panel)
        return false
    }
}
