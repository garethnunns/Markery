import Testing

@testable import MarkeryModel

@Test func tracksHaveNamesForGrandMA3() {
    #expect(Desk.name(for: "Don't Stop* (Live)") == "Dont_Stop_Live")
    #expect(Desk.name(for: "20/20 & More") == "20-20_More")
    #expect(Desk.short(for: "In My Arms", besides: []) == "IMA")
    #expect(Desk.short(for: "In My Arms", besides: ["ima"]) == "INMA")
    #expect(Desk.short(for: "Don't Stop", besides: []) == "DS")
    #expect(Desk.short(for: "20/20", besides: []) == "2020")
    #expect(Desk.short(for: "Go", besides: ["g", "go"]) == "GO2" && Desk.short(for: "?", besides: []) == "")
}

@Test func twoTracksDontShareAShortName() {
    var project = Project()
    let names = [("a", "Holding On"), ("b", "Hot Ones"), ("c", "Hold Out")]
    let changes =
        names.map { Change(new: .track, id: $0.0).setting(.name, $0.1) }
        + [Change("c").setting(.deskShort, "HO").setting(.deskPage, 3)]
    project.apply(
        Edit(
            n: 1, at: Stamp(milliseconds: 1, counter: 0, writer: "w"), by: "p", label: "Add", undoes: nil, set: changes)
    )
    let desks = Desk.all(in: project)
    #expect(desks["c"] == Desk(name: "Hold_Out", short: "HO", page: 3))
    #expect(desks["a"]?.short == "HOO" && desks["b"]?.short == "HOTO")
}
