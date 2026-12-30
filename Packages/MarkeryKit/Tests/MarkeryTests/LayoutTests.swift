import AppKit
import Testing

@testable import Markery

@Test func panelsGoWhereTheyArePut() {
    var layout = Layout()
    #expect(layout.left.panels == [.songs] && layout.right.panels.isEmpty)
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
    layout.move(.songs, to: .left, at: 2)
    #expect(layout.left.panels == [.notes, .songs] && layout.left.shares.count == 2)
    layout.move(.songs, to: .left, at: 1)
    #expect(layout.left.panels == [.notes, .songs], "it's there already")
    layout.move(.songs, to: .left, at: 0)
    #expect(layout.left.panels == [.songs, .notes])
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
