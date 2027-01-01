import AppKit
import WebKit

/// docs/help.md, made into a page. It's only as much of Markdown as that uses.
enum HelpPage {
    /// Pictures come from `folder`, and are put in the page itself.
    static func html(_ markdown: String, pictures folder: URL?) -> String {
        var body = ""
        var contents = ""
        var list: String?
        var isTable = false
        var paragraph: [String] = []

        func finish() {
            if !paragraph.isEmpty { body += "<p>\(inline(paragraph.joined(separator: " ")))</p>\n" }
            if let list { body += "</\(list)>\n" }
            if isTable { body += "</table>\n" }
            (paragraph, list, isTable) = ([], nil, false)
        }

        for line in markdown.components(separatedBy: .newlines) {
            let level = line.prefix { $0 == "#" }.count
            if level > 0 {
                finish()
                let title = String(line.dropFirst(level + 1))
                let place = anchor(title)
                body += "<h\(level) id=\"\(place)\">\(inline(title))</h\(level)>\n"
                if level == 2 { contents += "<a href=\"#\(place)\">\(inline(title))</a>\n" }
            } else if line.isEmpty || line.hasPrefix("<!--") {
                finish()
            } else if let picture = line.wholeMatch(of: /!\[(.*)\]\((.*)\)/) {
                finish()
                if let data = folder.flatMap({ try? Data(contentsOf: $0.appending(path: String(picture.2))) }) {
                    body += "<img alt=\"\(plain(String(picture.1)))\""
                    body += " src=\"data:image/png;base64,\(data.base64EncodedString())\">\n"
                }
            } else if line.hasPrefix("| ---") {
                continue
            } else if line.hasPrefix("| ") {
                let cell = isTable ? "td" : "th"
                if !isTable {
                    finish()
                    body += "<table>\n"
                    isTable = true
                }
                let cells = line.dropFirst(2).dropLast(2).components(separatedBy: " | ")
                body += "<tr>" + cells.map { "<\(cell)>\(inline($0))</\(cell)>" }.joined() + "</tr>\n"
            } else if let item = line.wholeMatch(of: /(-|\d+\.) (.*)/) {
                let kind = item.1 == "-" ? "ul" : "ol"
                if list != kind {
                    finish()
                    body += "<\(kind)>\n"
                    list = kind
                }
                body += "<li>\(inline(String(item.2)))</li>\n"
            } else {
                if list != nil || isTable { finish() }
                paragraph.append(line)
            }
        }
        finish()
        return """
            <!DOCTYPE html><html lang="en-GB"><head><meta charset="utf-8"><style>\(style)</style></head>
            <body><nav>\(contents)</nav><main>\(body)</main></body></html>
            """
    }

    /// The same as GitHub's, so that links work in both.
    static func anchor(_ title: String) -> String {
        title.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }.replacing(" ", with: "-")
    }

    private static func plain(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
            .replacing("\"", with: "&quot;")
    }

    private static func inline(_ text: String) -> String {
        plain(text)
            .replacing(/`([^`]+)`/) { "<code>\($0.1)</code>" }
            .replacing(/\*\*([^*]+)\*\*/) { "<b>\($0.1)</b>" }
            .replacing(/\[([^\]]+)\]\(([^)]+)\)/) { "<a href=\"\($0.2)\">\($0.1)</a>" }
    }

    /// The Mac's own colours, which change with light and dark.
    private static let style = """
        :root { color-scheme: light dark; font: 14px/1.55 -apple-system; scroll-padding-top: 16px; }
        body { margin: 0; background: Canvas; color: CanvasText; }
        nav { position: fixed; inset: 0 auto 0 0; width: 170px; padding: 20px 12px; overflow: auto;
              box-sizing: border-box; border-right: 1px solid color-mix(in srgb, CanvasText 12%, transparent); }
        nav a { display: block; padding: 4px 8px; border-radius: 6px; color: inherit; }
        nav a:hover { background: color-mix(in srgb, CanvasText 8%, transparent); }
        main { margin-left: 170px; padding: 20px 36px 60px; max-width: 660px; }
        a { color: LinkText; text-decoration: none; }
        h1 { font-size: 26px; line-height: 1.2; margin: 0 0 12px; }
        h2 { font-size: 20px; margin: 40px 0 8px; }
        h3 { font-size: 15px; margin: 24px 0 4px; }
        p, ul, ol { margin: 8px 0; }
        ul, ol { padding-left: 22px; }
        li { margin: 4px 0; }
        img { max-width: 100%; border-radius: 8px; margin: 8px 0; }
        code { font: 12px ui-monospace; }
        table { border-collapse: collapse; margin: 10px 0; width: 100%; }
        th { text-align: left; font-weight: 600; }
        th, td { padding: 5px 12px 5px 0; vertical-align: top;
                 border-bottom: 1px solid color-mix(in srgb, CanvasText 12%, transparent); }
        """
}

/// Help > Markery Help, and What's New. They're in the app, as there may be no
/// connection.
final class HelpWindow: NSWindow, WKNavigationDelegate, NSToolbarDelegate, NSSearchFieldDelegate {
    static let shared = HelpWindow("Markery Help", page(named: "help", "help"), name: "Help")
    /// The notes of this version, unless it's a build that has none yet.
    static let notes: HelpWindow? = {
        let version = ReleaseNotes.version
        let file = page(named: "release-notes", "release-notes/\(version)")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return HelpWindow(
            "What's New in Markery", file, name: "Notes", heading: "# Markery \(version)\n\n", isPlain: true)
    }()

    private let page = WKWebView()

    /// In the app, or where it's kept in the repository when it's run from there.
    private static func page(named name: String, _ kept: String) -> URL {
        Bundle.main.url(forResource: name, withExtension: "md", subdirectory: "Help")
            ?? URL(filePath: #filePath).appending(path: "../../../../../docs/\(kept).md").standardizedFileURL
    }

    /// A plain one has only its close button, and no search.
    private init(_ title: String, _ file: URL, name: String, heading: String = "", isPlain: Bool = false) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 680),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
        self.title = title
        isReleasedWhenClosed = false
        contentMinSize = NSSize(width: 560, height: 300)
        contentView = page
        page.navigationDelegate = self
        if isPlain {
            for button in [ButtonType.miniaturizeButton, .zoomButton] { standardWindowButton(button)?.isHidden = true }
        } else {
            let bar = NSToolbar(identifier: "help")
            bar.delegate = self
            toolbar = bar
        }
        center()
        setFrameAutosaveName(name)
        let text = try? String(contentsOf: file, encoding: .utf8)
        page.loadHTMLString(
            HelpPage.html(
                text.map { heading + $0 } ?? "The help is missing. Install Markery again.",
                pictures: file.deletingLastPathComponent()),
            baseURL: nil)
    }

    /// Links to the web open in the browser.
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, url.scheme == "https" else { return .allow }
        NSWorkspace.shared.open(url)
        return .cancel
    }

    // MARK: Searching

    private static let search = NSToolbarItem.Identifier("search")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.search]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool
    ) -> NSToolbarItem? {
        guard id == Self.search else { return nil }
        let item = NSSearchToolbarItem(itemIdentifier: id)
        item.searchField.target = self
        item.searchField.action = #selector(find(_:))
        return item
    }

    /// Return goes to the next one.
    @objc private func find(_ field: NSSearchField) {
        guard !field.stringValue.isEmpty else { return }
        let how = WKFindConfiguration()
        how.wraps = true
        page.find(field.stringValue, configuration: how) { _ in }
    }

    /// ⌘F, wherever the keyboard is.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
            event.charactersIgnoringModifiers == "f",
            let item = toolbar?.items.first(where: { $0.itemIdentifier == Self.search }) as? NSSearchToolbarItem
        {
            item.beginSearchInteraction()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
