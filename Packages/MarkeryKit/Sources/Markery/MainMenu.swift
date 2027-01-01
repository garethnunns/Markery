import AppKit

/// The menu bar. Space, Return, ⌥S (ß) and the like are the text's while a name is being typed:
/// turning their items off isn't enough, as a menu takes the key all the same.
private final class MenuBar: NSMenu {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let isPlain = event.modifierFlags.isDisjoint(with: [.command, .control])
        if isPlain, event.window?.firstResponder is NSText { return false }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor enum MainMenu {
    private static func updates() -> NSMenuItem {
        let updates = item("Check for Updates…", #selector(Updates.check(_:)))
        updates.target = Updates.shared
        return updates
    }

    static func make() -> NSMenu {
        let main = MenuBar()
        add(
            "Markery", to: main,
            [
                item("About Markery", #selector(AppDelegate.openAbout(_:))),
                updates(),
                .separator(),
                item("Settings…", #selector(AppDelegate.showSettings(_:)), ","),
                .separator(),
                item("Hide Markery", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
                .separator(),
                item("Quit Markery", #selector(NSApplication.terminate(_:)), "q"),
            ])
        let recent = item("Open Recent", nil)
        recent.submenu = NSMenu(title: "Open Recent")
        recent.submenu?.delegate = NSApp?.delegate as? NSMenuDelegate
        let export = item("Export", nil)
        export.submenu = NSMenu(title: "Export")
        export.submenu?.items = [
            item("Reaper Project…", #selector(ProjectWindow.exportReaper(_:)), "e", [.command, .shift]),
            item("Stems…", #selector(ProjectWindow.exportStems(_:))),
            item("For Premiere…", #selector(ProjectWindow.exportPremiere(_:))),
            item("For After Effects…", #selector(ProjectWindow.exportAfterEffects(_:))),
            item("Markers as a Table…", #selector(ProjectWindow.exportTable(_:))),
        ]
        add(
            "File", to: main,
            [
                item("New Project…", #selector(AppDelegate.newProject(_:)), "n"),
                item("New Track", #selector(ProjectWindow.newTrack(_:)), "n", [.command, .shift]),
                item("Open…", #selector(AppDelegate.openProject(_:)), "o"),
                recent,
                .separator(),
                item("Import…", #selector(ProjectWindow.importFiles(_:)), "i"),
                item("Add Version…", #selector(ProjectWindow.addVersion(_:))),
                item("Import from Reaper", #selector(ProjectWindow.importFromReaper(_:))),
                item("Import from Another Project…", #selector(ProjectWindow.importFromProject(_:))),
                item("Import from grandMA3…", #selector(ProjectWindow.importFromGrandMA3(_:))),
                item("Import from CuePilot…", #selector(ProjectWindow.importFromCuePilot(_:))),
                item("Split into Stems…", #selector(ProjectWindow.splitStem(_:))),
                item("Split Show Record into Tracks…", #selector(ProjectWindow.splitShow(_:))),
                item("Line Up Recordings", #selector(ProjectWindow.lineUp(_:))),
                .separator(),
                export,
                item("Sync with Reaper…", #selector(ProjectWindow.syncWithReaper(_:)), "r", [.command, .shift]),
                item("Sync with grandMA3…", #selector(ProjectWindow.syncWithGrandMA3(_:)), "g", [.command, .shift]),
                item("Add Macros to grandMA3…", #selector(ProjectWindow.addGrandMA3Macros(_:))),
                .separator(),
                item("Print Cue Sheet…", #selector(ProjectWindow.printCues(_:)), "p"),
                .separator(),
                item("Close", #selector(NSWindow.performClose(_:)), "w"),
            ])
        add(
            "Edit", to: main,
            [
                item("Undo", Selector(("undo:")), "z"),
                item("Redo", Selector(("redo:")), "z", [.command, .shift]),
                .separator(),
                item("Cut", #selector(NSText.cut(_:)), "x"),
                item("Copy", #selector(NSText.copy(_:)), "c"),
                item("Paste", #selector(NSText.paste(_:)), "v"),
                item("Delete", #selector(NSText.delete(_:))),
                item("Select All", #selector(NSText.selectAll(_:)), "a"),
            ])
        let into = item("Add to Lane", nil)
        into.submenu = NSMenu(title: "Add to Lane")
        into.submenu?.items = (1...9).map { place in
            let item = item("Lane \(place)", #selector(ProjectWindow.addToLane(_:)), "\(place)", [])
            item.tag = place - 1
            return item
        }
        let templates = item("Lane Templates", nil)
        templates.submenu = NSMenu(title: "Lane Templates")
        templates.submenu?.delegate = LaneTemplateMenu.shared
        LaneTemplateMenu.shared.menuNeedsUpdate(templates.submenu!)
        add(
            "Markers", to: main,
            [
                item("Add Marker", #selector(ProjectWindow.addMarker(_:)), "m", []),
                into,
                item("Edit Marker…", #selector(LanesView.editMarker(_:)), "e"),
                .separator(),
                item("Next Marker", #selector(ProjectWindow.nextMarker(_:)), "k", []),
                item("Previous Marker", #selector(ProjectWindow.previousMarker(_:)), "j", []),
                .separator(),
                item("Add Section", #selector(ProjectWindow.addSection(_:)), "s", []),
                item("Next Section", #selector(ProjectWindow.nextSection(_:)), "k", .shift),
                item("Previous Section", #selector(ProjectWindow.previousSection(_:)), "j", .shift),
                .separator(),
                item("Add Note", #selector(ProjectWindow.addNote(_:)), "n", []),
                .separator(),
                item("Find Tempo and Key", #selector(ProjectWindow.findTempo(_:))),
                item("Find Sections", #selector(ProjectWindow.findSections(_:))),
                item("Transcribe Lyrics…", #selector(ProjectWindow.findLyrics(_:))),
                item("Tap Tempo", #selector(ProjectWindow.tapTempo(_:)), "t", []),
                item("Set Tempo…", #selector(ProjectWindow.addTempo(_:)), "b", []),
                item("Snap Markers to Grid", #selector(ProjectWindow.snapMarkers(_:)), "q", []),
                item("Snap Markers to Beats", #selector(ProjectWindow.snapMarkersToBeats(_:)), "q", .shift),
                item("Snap Markers to Half Beats", #selector(ProjectWindow.snapMarkersToHalves(_:)), "q", .option),
                .separator(),
                item("Repeat as a Pattern", #selector(ProjectWindow.repeatMarkers(_:)), "r", []),
                item("New Lane", #selector(ProjectWindow.newLane(_:)), "l", [.command, .shift]),
                item("New Cue Stack", #selector(ProjectWindow.newStack(_:))),
                templates,
                item("MIDI and OSC Cues…", #selector(ProjectWindow.showCues(_:))),
            ])
        let snapTo = item("Snap To", nil)
        snapTo.submenu = NSMenu(title: "Snap To")
        snapTo.submenu?.items = Document.SnapTarget.allCases.enumerated().map { place, target in
            let item = item(target.name, #selector(ProjectWindow.toggleSnapTarget(_:)))
            item.tag = place
            return item
        }
        let layouts = item("Layouts", nil)
        layouts.submenu = NSMenu(title: "Layouts")
        layouts.submenu?.delegate = LayoutMenu.shared
        LayoutMenu.shared.menuNeedsUpdate(layouts.submenu!)
        // ⌘= too, as + is Shift and = on most keyboards
        let zoomIn = item("Zoom In", #selector(ProjectWindow.zoomIn(_:)), "=")
        zoomIn.isHidden = true
        zoomIn.allowsKeyEquivalentWhenHidden = true
        add(
            "View", to: main,
            [
                item("Zoom In", #selector(ProjectWindow.zoomIn(_:)), "+"),
                zoomIn,
                item("Zoom Out", #selector(ProjectWindow.zoomOut(_:)), "-"),
                item("Zoom to Fit", #selector(ProjectWindow.zoomToFit(_:)), "0"),
                .separator(),
                item("Snapping", #selector(ProjectWindow.toggleSnapping(_:)), "s", .option),
                snapTo,
                item("Follow Playhead", #selector(ProjectWindow.followPlayhead(_:)), "f", []),
                item("Show Empty Lanes", #selector(ProjectWindow.toggleEmptyLanes(_:))),
                .separator(),
                layouts,
                item("Show Tracks", #selector(ProjectWindow.toggleTracks(_:)), "s", [.command, .control]),
                item("Show Marker List", #selector(ProjectWindow.toggleMarkers(_:)), "m", [.command, .option]),
                item("Show Notes", #selector(ProjectWindow.toggleNotes(_:)), "n", [.command, .option]),
                item("Show Lyrics", #selector(ProjectWindow.toggleLyrics(_:)), "l", [.command, .option]),
                item("Show Details", #selector(ProjectWindow.toggleStem(_:)), "i", [.command, .option]),
                item("Show Video", #selector(ProjectWindow.toggleVideo(_:)), "v", [.command, .option]),
                item("Open Show View", #selector(ProjectWindow.toggleShowView(_:)), "p", [.command, .option]),
                item("Show Waterfall", #selector(ProjectWindow.toggleWaterfall(_:)), "w", [.command, .control]),
                item("Show grandMA3 Page", #selector(ProjectWindow.toggleDesk(_:)), "g", [.command, .option]),
                item("Show Versions", #selector(ProjectWindow.toggleVersions(_:)), "v", [.command, .control]),
                item("Show History", #selector(ProjectWindow.toggleHistory(_:)), "h", [.command, .control]),
                .separator(),
                item("Expand Stems When Soloed", #selector(ProjectWindow.expandSoloed(_:))),
                item("Colour Waveforms by Frequency", #selector(ProjectWindow.colourWaveforms(_:))),
            ])
        add(
            "Playback", to: main,
            [
                item("Play", #selector(ProjectWindow.playOrPause(_:)), " ", []),
                item("Go to Start", #selector(ProjectWindow.goToStart(_:)), "\r", []),
                item("Loop", #selector(ProjectWindow.toggleLoop(_:)), "l", []),
                item("Metronome", #selector(ProjectWindow.toggleMetronome(_:)), "c", []),
                item("Count In", #selector(ProjectWindow.toggleCountIn(_:)), "c", .shift),
                item("Show Mode", #selector(ProjectWindow.toggleShowMode(_:)), "l", [.command, .control]),
                .separator(),
                item("Switch Version", #selector(ProjectWindow.switchVersion(_:)), "v", []),
                item("Go Between Show Record and Track", #selector(ProjectWindow.goBetween(_:)), "g", []),
            ])
        let windows = add(
            "Window", to: main,
            [
                item("Minimise", #selector(NSWindow.performMiniaturize(_:)), "m"),
                item("Zoom", #selector(NSWindow.performZoom(_:))),
                item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
                item("Media", #selector(ProjectWindow.showMedia(_:)), "m", [.command, .shift]),
                .separator(),
                item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
            ])
        let help = add(
            "Help", to: main,
            [
                item("Markery Help", #selector(AppDelegate.openHelp(_:)), "?"),
                item("What's New in Markery", #selector(AppDelegate.openNotes(_:))),
                .separator(),
                item("Report a Bug…", #selector(AppDelegate.reportBug(_:))),
                item("Suggest a Feature…", #selector(AppDelegate.suggestFeature(_:))),
            ])
        // There's no app in the tests.
        NSApp?.windowsMenu = windows
        NSApp?.helpMenu = help
        return main
    }

    @discardableResult private static func add(_ title: String, to main: NSMenu, _ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.items = items
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        main.addItem(item)
        return menu
    }

    static func item(
        _ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}

/// The layouts there are now, and what to do with them.
@MainActor private final class LayoutMenu: NSObject, NSMenuDelegate {
    static let shared = LayoutMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        let layouts = Layouts.shared
        let named = layouts.all.enumerated().map { place, named in
            let key = place < 9 ? "\(place + 1)" : ""
            return MainMenu.item(named.name, #selector(ProjectWindow.useLayout(_:)), key, [.command, .option])
        }
        let remove = MainMenu.item("Remove", nil)
        remove.submenu = NSMenu(title: "Remove")
        remove.submenu?.items = layouts.saved.map { named in ActionItem(named.name) { layouts.remove(named.name) } }
        menu.items =
            named + [.separator(), MainMenu.item("Save Layout…", #selector(ProjectWindow.saveLayout(_:)))]
            + (layouts.saved.isEmpty ? [] : [remove])
    }
}
