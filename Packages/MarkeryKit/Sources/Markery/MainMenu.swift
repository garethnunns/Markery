import AppKit

/// The menu bar. Space and Return are the text's while a name is being typed:
/// turning their items off isn't enough, as a menu takes the key all the same.
private final class MenuBar: NSMenu {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let isPlain = event.modifierFlags.isDisjoint(with: [.command, .control, .option])
        if isPlain, event.window?.firstResponder is NSText { return false }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor enum MainMenu {
    static func make() -> NSMenu {
        let main = MenuBar()
        add(
            "Markery", to: main,
            [
                item("About Markery", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
                .separator(),
                item("Hide Markery", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
                .separator(),
                item("Quit Markery", #selector(NSApplication.terminate(_:)), "q"),
            ])
        let recent = item("Open Recent", nil)
        recent.submenu = NSMenu(title: "Open Recent")
        recent.submenu?.delegate = NSApp.delegate as? NSMenuDelegate
        add(
            "File", to: main,
            [
                item("New Project…", #selector(AppDelegate.newProject(_:)), "n"),
                item("Open…", #selector(AppDelegate.openProject(_:)), "o"),
                recent,
                .separator(),
                item("Import…", #selector(ProjectWindow.importFiles(_:)), "i"),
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
        add(
            "Playback", to: main,
            [
                item("Play", #selector(ProjectWindow.playOrPause(_:)), " ", []),
                item("Go to Start", #selector(ProjectWindow.goToStart(_:)), "\r", []),
            ])
        NSApp.windowsMenu = add(
            "Window", to: main,
            [
                item("Minimise", #selector(NSWindow.performMiniaturize(_:)), "m"),
                item("Zoom", #selector(NSWindow.performZoom(_:))),
                item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
                .separator(),
                item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
            ])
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

    private static func item(
        _ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
