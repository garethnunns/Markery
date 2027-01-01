import AppKit
import MarkeryEngine
import MarkeryModel
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let markeryProject = UTType(exportedAs: "app.markery.project", conformingTo: .package)
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var windows: [ProjectWindow] = []
    private var welcome: NSWindow?
    private var settings: NSWindow?
    private var demo: NSWindow?
    private var report: NSWindow?
    private var reopening: Pipe?

    /// Outside any project: which writer this Mac was in each.
    private static let memory = URL.applicationSupportDirectory.appending(path: "Markery/writers")

    /// Who makes the edits here, the same in all projects.
    private static let person: String = {
        if let known = UserDefaults.standard.string(forKey: "person") { return known }
        let new = UUID().uuidString.lowercased()
        UserDefaults.standard.set(new, forKey: "person")
        return new
    }()

    // MARK: The app

    func applicationWillFinishLaunching(_ notification: Notification) {
        MIDISetup.start()
        Looks.shared.use()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if windows.isEmpty { showWelcome() }
        NSApp.activate()
        RemoteControl.shared.host = RemoteHost(
            documents: { [unowned self] in windows.map(\.project) },
            front: { [unowned self] in
                let front = NSApp.orderedWindows.lazy.compactMap {
                    $0.windowController as? ProjectWindow ?? ($0 as? PanelWindow)?.project
                }.first
                return (front ?? windows.last)?.project
            }, window: { [unowned self] document in windows.first { $0.project === document }?.window },
            open: { [unowned self] url in
                open(url)
                return windows.first { $0.project.url.standardizedFileURL == url.standardizedFileURL }?.project
            }, menu: { NSApp.mainMenu })
        TimecodeIn.shared.front = RemoteControl.shared.host?.front ?? { nil }
        TimecodeIn.shared.changed = { TimecodeOut.shared.start() }
        TimecodeIn.shared.start()
        Controls.shared.front = TimecodeIn.shared.front
        NDIOutput.shared.start(TimecodeIn.shared.front)
        Updates.shared.isBusy = { [unowned self] in
            windows.contains { $0.project.isLocked || $0.project.transport.isPlaying }
        }
        Updates.shared.start()
        // a crash is only offered by the app itself, not a build being tried
        if Bundle.main.bundleIdentifier == "app.markery.Markery" {
            if ReleaseNotes.areNew(ReleaseNotes.version, .standard) { openNotes(nil) }
            Task {
                // macOS can still be writing about it
                try? await Task.sleep(for: .seconds(3))
                if !Updates.shared.isBusy() { offerCrash() }
            }
            Task {
                // one that crashes as it opens isn't opened again and again
                try? await Task.sleep(for: .seconds(90))
                reopening = try? Reopening.watch(then: ["/usr/bin/open", Bundle.main.bundlePath])
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showWelcome() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        for window in windows { window.project.close() }
        OtherMusic.shared.putBack()
    }

    /// Projects are opened. Anything else is imported into the project in
    /// front.
    func application(_ application: NSApplication, open urls: [URL]) {
        let projects = urls.filter { $0.pathExtension.lowercased() == "markery" }
        for url in projects { open(url) }
        let files = urls.filter { !projects.contains($0) }
        guard !files.isEmpty else { return }
        if let window = NSApp.mainWindow?.windowController as? ProjectWindow ?? windows.last {
            window.project.offer(files)
        } else {
            Self.show("Open or make a project first, then drop them in.", title: "There's no project to import into")
        }
    }

    // MARK: Projects

    @objc func newProject(_ sender: Any?) {
        let panel = NSSavePanel()
        panel.title = "New Project"
        panel.prompt = "Create"
        panel.nameFieldStringValue = "Untitled"
        panel.allowedContentTypes = [.markeryProject]
        // the lanes to start with, once some have been saved
        let templates = LaneTemplates.shared
        let choice = NSPopUpButton()
        choice.addItems(withTitles: ["None"] + templates.all.map(\.name))
        if let last = templates.last { choice.selectItem(withTitle: last) }
        if !templates.all.isEmpty {
            let row = NSStackView(views: [NSTextField(labelWithString: "Lanes:"), choice])
            row.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
            panel.accessoryView = row
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard isFree(url) else { return }
        do {
            let file = try ProjectFile.create(
                at: url, name: url.deletingPathExtension().lastPathComponent, person: Self.person,
                memory: Self.memory)
            try file.start(as: NSFullUserName())
            let chosen = choice.indexOfSelectedItem > 0 ? templates.all[choice.indexOfSelectedItem - 1] : nil
            if !templates.all.isEmpty { templates.last = chosen?.name }
            show(file, lanes: chosen)
        } catch { Self.show(Document.say(error), title: "The project couldn't be made") }
    }

    /// Whatever the panel said about replacing it.
    private func isFree(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        Self.show(
            "Choose another name, or move the old one to the Bin first.",
            title: "\(url.lastPathComponent) is already there")
        return false
    }

    /// Fetches the demo project, and opens it.
    @objc func openDemo(_ sender: Any?) {
        if let demo { return demo.makeKeyAndOrderFront(nil) }
        let panel = NSSavePanel()
        panel.title = "Demo Project"
        panel.message = "Where to keep the demo project. It's a 57 MB download."
        panel.prompt = "Download"
        panel.nameFieldStringValue = "Markery Demo"
        panel.allowedContentTypes = [.markeryProject]
        guard panel.runModal() == .OK, let url = panel.url, isFree(url) else { return }
        let project = DemoProject()
        let fetching = Task {
            defer {
                demo?.close()
                demo = nil
            }
            do {
                try await project.put(at: url)
                open(url)
            } catch {
                if !Task.isCancelled { Self.show(Fetch.say(error), title: "There's no demo project") }
            }
        }
        let host = NSHostingController(rootView: DemoProjectView(demo: project) { fetching.cancel() })
        let window = NSWindow(contentViewController: host)
        window.title = "Demo Project"
        window.styleMask = [.titled]
        window.isReleasedWhenClosed = false
        window.setContentSize(host.view.fittingSize)
        window.center()
        demo = window
        window.makeKeyAndOrderFront(nil)
    }

    @objc func openProject(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.markeryProject]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { for url in panel.urls { open(url) } }
    }

    func open(_ url: URL) {
        let url = url.standardizedFileURL
        if let window = windows.first(where: { $0.project.url.standardizedFileURL == url }) {
            window.showWindow(nil)
            return
        }
        do { show(try ProjectFile(opening: url, person: Self.person, memory: Self.memory)) } catch {
            Self.show(Document.say(error), title: "\(url.lastPathComponent) couldn't be opened")
        }
    }

    private func show(_ file: ProjectFile, lanes: LaneTemplate? = nil) {
        let document = Document(file)
        if let lanes { document.addLanes(lanes) }
        let window = ProjectWindow(document) { [weak self] closed in self?.windows.removeAll { $0 === closed } }
        windows.append(window)
        window.showWindow(nil)
        welcome?.close()
        NSDocumentController.shared.noteNewRecentDocumentURL(file.url)
    }

    @objc func showSettings(_ sender: Any?) {
        if settings == nil {
            let window = NSWindow(contentViewController: settingsPages())
            window.toolbarStyle = .preference
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settings = window
        }
        settings?.makeKeyAndOrderFront(nil)
    }

    // MARK: Reports

    @objc func reportBug(_ sender: Any?) { show(Report()) }
    @objc func suggestFeature(_ sender: Any?) { show(Report(kind: .idea)) }

    private func offerCrash() {
        guard let crash = CrashReport.new()?.summary else { return }
        show(Report(kind: .crash, title: crash.title, crash: crash.text))
    }

    private func show(_ report: Report) {
        self.report?.close()
        let view = ReportView(report: report) { [weak self] in self?.report?.close() }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = report.kind == .idea ? "Suggest a Feature" : "Report a Bug"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        self.report = window
        window.makeKeyAndOrderFront(nil)
    }

    /// Without the build's number in brackets, which is always 1.
    @objc func openAbout(_ sender: Any?) { NSApp.orderFrontStandardAboutPanel(options: [.version: ""]) }

    /// Not `showHelp`, which NSApplication has too and is asked first.
    @objc func openHelp(_ sender: Any?) { HelpWindow.shared.makeKeyAndOrderFront(nil) }

    @objc func openNotes(_ sender: Any?) { HelpWindow.notes?.makeKeyAndOrderFront(nil) }

    static func show(_ text: String, title: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    private func showWelcome() {
        if welcome == nil {
            let view = WelcomeView(
                recent: NSDocumentController.shared.recentDocumentURLs, new: { [weak self] in self?.newProject(nil) },
                open: { [weak self] url in if let url { self?.open(url) } else { self?.openProject(nil) } },
                demo: { [weak self] in self?.openDemo(nil) })
            let host = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: host)
            window.title = "Markery"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.setContentSize(host.view.fittingSize)
            window.center()
            welcome = window
            NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.welcome = nil } }
        }
        welcome?.makeKeyAndOrderFront(nil)
    }

    // MARK: Open Recent

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items = NSDocumentController.shared.recentDocumentURLs.map { url in
            let item = NSMenuItem(
                title: url.deletingPathExtension().lastPathComponent, action: #selector(openRecent(_:)),
                keyEquivalent: "")
            item.representedObject = url
            item.toolTip = url.path
            return item
        }
    }

    @objc private func openRecent(_ sender: NSMenuItem) { if let url = sender.representedObject as? URL { open(url) } }
}

private struct WelcomeView: View {
    let recent: [URL]
    let new: () -> Void
    let open: (URL?) -> Void
    let demo: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
                .accessibilityHidden(true)
            Text("Markery").font(.largeTitle.bold())
            HStack {
                Button("Open…") { open(nil) }
                Button("New Project…", action: new).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            Button("Try the demo project", action: demo).buttonStyle(.link)
            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent").font(.headline)
                    ForEach(recent.prefix(5), id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) { open(url) }
                            .buttonStyle(.link).help(url.path)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(32).frame(width: 380)
    }
}
