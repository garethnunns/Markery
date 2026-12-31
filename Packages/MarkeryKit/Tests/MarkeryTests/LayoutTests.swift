import AppKit
import Testing

@testable import Markery

@Test func panelsGoWhereTheyArePut() {
    var layout = Layout()
    #expect(layout.left.panels == [.tracks] && layout.right.panels.isEmpty)
    layout.show(.markers)
    layout.show(.notes)
    #expect(layout.right.panels == [.markers, .notes] && layout.right.parts == [0..<0.5, 0.5..<1])
    layout.resize(.right, after: 0, from: layout.right, by: 0.25)
    #expect(layout.right.parts[0].upperBound == 0.75)
    layout.resize(.right, after: 0, from: layout.right, by: 5)
    #expect(layout.right.parts[1].lowerBound < 0.9, "the other is still there to get hold of")

    // it comes back where it was
    layout.move(.markers, to: .bottom)
    layout.toggle(.markers)
    #expect(!layout.shows(.markers))
    layout.toggle(.markers)
    #expect(layout.bottom.panels == [.markers] && layout.right.panels == [.notes])

    // places are counted as they are before it moves
    layout.move(.notes, to: .left)
    layout.move(.tracks, to: .left, at: 2)
    #expect(layout.left.panels == [.notes, .tracks] && layout.left.shares.count == 2)
    layout.move(.tracks, to: .left, at: 1)
    #expect(layout.left.panels == [.notes, .tracks], "it's there already")
    layout.move(.tracks, to: .left, at: 0)
    #expect(layout.left.panels == [.tracks, .notes])
}

@Test func theTimelineKeepsItsRoom() {
    var layout = Layout()
    layout.show(.markers)
    layout.move(.notes, to: .bottom)
    let wide = layout.frames(in: CGSize(width: 1400, height: 800))
    #expect(wide[.left]?.width == 230 && wide[.right]?.width == 380 && wide[.bottom]?.height == 240)
    #expect(wide[.bottom]?.minX == 230 && wide[.bottom]?.maxX == 1020)
    let small = layout.frames(in: CGSize(width: 820, height: 400))
    #expect(abs(small[.right]!.minX - small[.left]!.maxX - Layout.timeline.width) < 0.001)
    #expect(small[.bottom]?.minY == Layout.timeline.height)
}

@Test func aPanelIsDroppedWhereItIsHeld() {
    let window = CGSize(width: 1000, height: 600)
    var layout = Layout()
    func place(_ x: Double, _ y: Double) -> String {
        layout.place(at: CGPoint(x: x, y: y), in: window).map { "\($0.edge) \($0.place)" } ?? "nowhere"
    }
    #expect(place(100, 10) == "left 0" && place(100, 590) == "left 1")
    #expect(place(990, 100) == "right 0" && place(600, 590) == "bottom 0" && place(600, 100) == "nowhere")
    layout.show(.markers)
    layout.show(.notes)
    #expect([10, 300, 590].map { place(900, $0) } == ["right 0", "right 1", "right 2"])
    #expect(place(-5, 100) == "nowhere")
}

@MainActor @Test func layoutsAreSavedAndRemoved() throws {
    let name = "markery-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let layouts = Layouts(defaults)
    #expect(layouts.last == Layout() && layouts.saved.isEmpty)
    var mine = Layout()
    mine.move(.notes, to: .bottom)
    #expect(!layouts.canSave(as: " ") && !layouts.canSave(as: "standard"))
    layouts.save(mine, as: " Mine ")
    layouts.last = mine
    let again = Layouts(defaults)
    #expect(again.saved.map(\.name) == ["Mine"] && again.saved[0].layout == mine && again.last == mine)
    again.save(Layout(), as: "mine")
    #expect(again.saved.count == 1 && again.saved[0].layout == Layout())
    again.remove("mine")
    #expect(again.saved.isEmpty)
    #expect(Set(Layouts.given.map(\.name)).count == Layouts.given.count)
}

@Test func aPanelCanHaveItsOwnWindow() throws {
    var layout = Layout()
    let before = try JSONEncoder().encode(layout)
    let place = CGRect(x: 2000, y: 100, width: 400, height: 500)
    layout.move(.markers, toWindow: place)
    #expect(layout.shows(.markers) && layout.edge(of: .markers) == nil)
    let moved = place.offsetBy(dx: 10, dy: 0)
    layout.place(.markers, at: moved)
    layout.toggle(.markers)
    #expect(!layout.shows(.markers) && layout.windows.isEmpty)
    layout.toggle(.markers)
    #expect(layout.windows == [.init(panel: .markers, frame: moved)], "back where it was")
    #expect(try JSONDecoder().decode(Layout.self, from: JSONEncoder().encode(layout)) == layout)
    layout.move(.markers, to: .right)
    #expect(layout.windows.isEmpty && layout.right.panels == [.markers])
    layout.toggle(.markers)
    layout.toggle(.markers)
    #expect(layout.right.panels == [.markers])
    // as one saved before panels had windows
    #expect(!String(decoding: before, as: UTF8.self).contains("own"))

    let screens = [CGRect(x: 0, y: 0, width: 1500, height: 900), CGRect(x: 1500, y: 0, width: 1500, height: 900)]
    #expect(Layout.onScreen(place, screens) == place)
    #expect(Layout.onScreen(place, [screens[0]]) == CGRect(x: 550, y: 200, width: 400, height: 500))
    let huge = CGRect(x: 5000, y: 0, width: 9000, height: 9000)
    #expect(Layout.onScreen(huge, screens) == screens[0])
}

@MainActor @Test func panelWindowsFollowTheLayout() async throws {
    try await withDocument { document, _ in
        let before = Layouts.shared.last
        defer { Layouts.shared.last = before }
        document.layout = Layout()
        let window = ProjectWindow(document, showsPanels: false) { _ in }
        let panels = try #require(window.panels)
        let place = CGRect(x: 60, y: 60, width: 400, height: 400)
        document.layout.move(.notes, toWindow: place)
        for _ in 0..<100 where panels.windows.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let notes = try #require(panels.windows[.notes])
        #expect(notes.frame.size == place.size && !notes.canBecomeMain && notes.title.hasPrefix("Notes - "))
        // a menu's item works the project it belongs to
        #expect(
            notes.supplementalTarget(forAction: #selector(ProjectWindow.addMarker(_:)), sender: nil) as? ProjectWindow
                === window)
        #expect(!panels.windowShouldClose(notes) && !document.layout.shows(.notes))
        for _ in 0..<100 where !panels.windows.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(panels.windows.isEmpty)
        document.layout.show(.notes)
        #expect(document.layout.windows.first?.panel == .notes)
        window.windowWillClose(Notification(name: NSWindow.willCloseNotification))
    }
}
