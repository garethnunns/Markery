import AppKit
import Testing

@testable import Markery

private let docs = URL(filePath: #filePath).appending(path: "../../../../../docs/help.md").standardizedFileURL

@MainActor private func items(_ menu: NSMenu, in path: [String] = []) -> [(path: [String], keys: String?)] {
    menu.items.flatMap { item -> [(path: [String], keys: String?)] in
        let here = path + [item.title]
        return [(here, Shortcut.text(item))] + (item.submenu.map { items($0, in: here) } ?? [])
    }
}

/// The table of them is written again by running this with WRITE_DOCS=1.
@MainActor @Test func shortcutsAreDocumented() throws {
    let text = try String(contentsOf: docs, encoding: .utf8)
    let known = ["Markery", "Window", "Edit"]
    var seen: Set<String> = []
    let rows = items(MainMenu.make()).compactMap { path, keys -> String? in
        guard let keys, !known.contains(path[0]), seen.insert(path.last!).inserted, !path.contains("Layouts") else {
            return nil
        }
        // the nine of them are in the text
        if path.contains("Add to Lane") { return nil }
        return "| \(path[0]) | \(path.last!.replacing("…", with: "")) | **\(keys)** |"
    }
    let (start, end) = ("<!-- shortcuts -->\n", "\n<!-- end -->")
    let from = try #require(text.range(of: start)).upperBound
    let to = try #require(text.range(of: end)).lowerBound
    let whole = "\n| Menu | Item | Keys |\n| --- | --- | --- |\n" + rows.joined(separator: "\n")
    if ProcessInfo.processInfo.environment["WRITE_DOCS"] != nil {
        try text.replacingCharacters(in: from..<max(from, to), with: whole)
            .write(to: docs, atomically: true, encoding: .utf8)
    } else {
        #expect(text[from..<to] == whole, "docs/help.md isn't up to date")
    }
}

/// What it says is in a menu is there.
@MainActor @Test func helpNamesWhatIsThere() throws {
    let text = try String(contentsOf: docs, encoding: .utf8)
    let paths = Set(items(MainMenu.make()).map { $0.path.joined(separator: " > ") })
    let menus = Set(MainMenu.make().items.map(\.title))
    var count = 0
    for name in text.matches(of: /\*\*([^*]+ > [^*]+)\*\*/).map({ String($0.1) })
    where menus.contains(String(name.prefix { $0 != " " })) {
        count += 1
        #expect(paths.contains(name), "\(name)")
    }
    #expect(count > 10)
}

@Test func helpIsMadeIntoAPage() throws {
    let text = try String(contentsOf: docs, encoding: .utf8)
    let page = HelpPage.html(text, pictures: docs.deletingLastPathComponent())
    #expect(!page.contains("**") && !page.contains("](") && !page.contains("| "))
    for link in page.matches(of: /href="#([^"]+)"/) { #expect(page.contains("id=\"\(link.1)\"")) }
    let pictures = text.matches(of: /!\[/).count
    #expect(page.components(separatedBy: "<img ").count - 1 == pictures)
    let small = HelpPage.html(
        "## Send & go\n\nPress **S** <now>\nor `x`.\n\n1. One\n2. [Two](#send--go)\n", pictures: nil)
    #expect(small.contains("<h2 id=\"send--go\">Send &amp; go</h2>"))
    #expect(small.contains("<p>Press <b>S</b> &lt;now&gt; or <code>x</code>.</p>"))
    #expect(small.contains("<ol>\n<li>One</li>\n<li><a href=\"#send--go\">Two</a></li>\n</ol>"))
}

@Test func notesAreShownOnceAfterAnUpdate() throws {
    let name = "markery-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(!ReleaseNotes.areNew("0.3.0", defaults), "it's only just been put on this Mac")
    #expect(!ReleaseNotes.areNew("0.3.0", defaults) && ReleaseNotes.areNew("0.10.0", defaults))
    #expect(!ReleaseNotes.areNew("0.10.0", defaults) && !ReleaseNotes.areNew("0.9.0", defaults), "nor going back")
    // from before they said which they were
    defaults.removeObject(forKey: "lastVersion")
    defaults.set("somebody", forKey: "person")
    #expect(ReleaseNotes.areNew("0.3.0", defaults) && !ReleaseNotes.areNew("0.3.0", defaults))
}
