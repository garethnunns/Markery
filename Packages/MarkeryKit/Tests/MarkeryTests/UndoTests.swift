import AppKit
import MarkeryModel
import Testing

@testable import Markery

/// Sent as the menu sends them, from what was clicked last up the responder
/// chain: the window itself has an undo that isn't the project's.
@MainActor @Test func theMenuUndoesWhatWasDone() async throws {
    _ = NSApplication.shared
    try await withTrack { document in
        document.addMarker(at: 0.1)
        let project = ProjectWindow(document, showsPanels: false) { _ in }
        let window = try #require(project.window as? PlayingWindow)
        defer { window.close() }
        @MainActor func timeline(in view: NSView?) -> LanesView? {
            if let lanes = view as? LanesView { return lanes }
            for child in view?.subviews ?? [] { if let lanes = timeline(in: child) { return lanes } }
            return nil
        }
        for _ in 0..<500 where timeline(in: window.contentView) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let lanes = try #require(timeline(in: window.contentView))
        #expect(window.makeFirstResponder(lanes))

        let undo = NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        @MainActor func time() -> Ticks? { document.sheet?.lanes.flatMap(\.markers).first?.time }
        let before = time()
        document.moveMarkers(by: Ticks(seconds: 0.1))
        let after = time()
        #expect(before != nil && after != before)

        #expect(window.validateMenuItem(undo) && undo.title == document.undoLabel.map { "Undo \($0)" })
        #expect(lanes.tryToPerform(Selector(("undo:")), with: undo))
        #expect(time() == before)
        #expect(window.validateMenuItem(redo) && redo.title == document.redoLabel.map { "Redo \($0)" })
        #expect(lanes.tryToPerform(Selector(("redo:")), with: redo))
        #expect(time() == after)

        // while something's being typed, it's the typing that's undone
        let field = NSTextField(frame: NSRect(x: 300, y: 300, width: 100, height: 20))
        window.contentView?.addSubview(field)
        #expect(window.makeFirstResponder(field))
        let text = try #require(window.firstResponder as? NSTextView)
        #expect(!window.validateMenuItem(undo))
        text.insertText("Intro", replacementRange: NSRange(location: 0, length: 0))
        #expect(window.validateMenuItem(undo))
        #expect(text.tryToPerform(Selector(("undo:")), with: undo))
        #expect(text.string.isEmpty && time() == after)
    }
}
