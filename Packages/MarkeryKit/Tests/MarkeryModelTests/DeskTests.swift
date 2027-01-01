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

@Test func executorsAreGivenOut() {
    let all: [Desk.Seated] = [
        .init(source: "sections", isMain: true, isFader: false), .init(source: "kick", isMain: false, isFader: false),
        .init(source: "snare", isMain: false, isFader: false), .init(source: "swell", isMain: false, isFader: true),
    ]
    #expect(Desk.seats(all, kept: [:], around: []) == ["sections": 201, "kick": 101, "snare": 102, "swell": 202])
    // what's kept stays, whatever else is there, and the rest go round it
    #expect(
        Desk.seats(all, kept: ["snare": 101, "sections": 0], around: [102, 202])
            == ["sections": 0, "kick": 103, "snare": 101, "swell": 203])
    // two in one place, from two people moving them at once
    #expect(Desk.seats(all, kept: ["kick": 105, "snare": 105], around: [])["snare"] == 101)
    let many = (0..<50).map { Desk.Seated(source: "\($0)", isMain: false, isFader: false) }
    let seats = Desk.seats(many, kept: [:], around: [])
    #expect(seats["15"] == 401 && seats["30"] == 301 && seats["45"] == 116 && Set(seats.values).count == 50)
}

@Test func executorsAreKeptAsText() {
    let executors = ["sections": 201, "a lane": 0, "kick": 101]
    #expect(Desk.written(executors) == ["0 a lane", "101 kick", "201 sections"] && Desk.written([:]) == nil)
    var project = Project()
    let change = Change(new: .track, id: "a").setting(.deskExecutors, Desk.written(executors)! + ["nonsense", "-4 x"])
    project.apply(
        Edit(
            n: 1, at: Stamp(milliseconds: 1, counter: 0, writer: "w"), by: "p", label: "Add", undoes: nil,
            set: [change]))
    #expect(Desk.all(in: project)["a"]?.executors == executors)
}
