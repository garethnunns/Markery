import Foundation
import MarkeryModel
import Testing

@testable import MarkeryFormats

private func seconds(_ value: Double) -> Ticks { Ticks(seconds: value) }

/// A track with some of everything, and names that are hard to quote.
func sample() -> TrackSheet {
    var sheet = TrackSheet(name: "Paper Lanterns")
    sheet.start = seconds(3_600)
    sheet.rate = .fps25
    sheet.length = seconds(60)
    sheet.tempo = [
        Tempo(id: "a", time: seconds(3), bpm: 120, signature: .init(4, 4)),
        Tempo(id: "b", time: seconds(11), bpm: 120, ramps: true),
        Tempo(id: "c", time: seconds(20.5), bpm: 134, signature: .init(6, 8)),
    ]
    sheet.sections = [
        .init(name: "Intro", colour: "#F76B15", time: seconds(0), end: seconds(11)),
        .init(name: "Verse 1", colour: "#3E8BFF", time: seconds(11), end: seconds(60)),
    ]
    sheet.lanes = [
        .init(
            name: "Lighting", colour: "#E93D82",
            markers: [
                .init(number: "1", name: "House out", time: seconds(0.5)),
                .init(number: "2", name: #"Say "go""#, colour: "#30A46C", time: seconds(3)),
                .init(number: "3", name: #"It's `all` "three""#, time: seconds(11)),
            ]),
        .init(
            name: "Video", colour: "#30A46C",
            markers: [.init(name: "Lanterns, rising", time: seconds(5), length: seconds(6))]),
    ]
    return sheet
}

@Test func tables() {
    #expect(CSV.rows("a,b\r\n\"c, d\",\"e \"\"f\"\"\"\r\n\r\n") == [["a", "b"], ["c, d", "e \"f\""]])
    #expect(CSV.rows("\u{FEFF}a;b,c;d\n1;2;3") == [["a", "b,c", "d"], ["1", "2", "3"]])
    #expect(CSV.rows("a\t\"b\nc\"\rd\te") == [["a", "b\nc"], ["d", "e"]])
    #expect(CSV.text([["a, b", "c"], ["\"", ""]]) == "\"a, b\",c\r\n\"\"\"\",\r\n")
    let odd = [["x", "a \"b\", c\nd", "é"], ["", "y", "\t"]]
    #expect(CSV.rows(CSV.text(odd)) == odd && CSV.rows(CSV.text(odd, separator: "\t")) == odd)
}

@Test(arguments: TimeStyle.allCases) func aTableComesBack(_ style: TimeStyle) throws {
    var sheet = sample()
    sheet.sections[1].fadeIn = seconds(2)
    sheet.lanes[0].fades = Fades(fadeOut: seconds(1))
    sheet.lanes[0].markers[1].fades = Fades(fadeIn: seconds(0.4), fadeOut: seconds(0))
    let back = try TrackSheet(csv: sheet.csv(style), name: "Paper Lanterns", rate: .fps25)
    #expect(back.sections.map(\.name) == ["Intro", "Verse 1"] && back.sections[1].end == seconds(60))
    #expect(back.lanes.map(\.name) == ["Lighting", "Video"])
    #expect(back.lanes[0].markers.map(\.number) == ["1", "2", "3"])
    #expect(back.lanes[0].markers.map(\.name) == sheet.lanes[0].markers.map(\.name))
    #expect(
        back.lanes[1].markers == [
            .init(name: "Lanterns, rising", colour: "#30A46C", time: seconds(5), length: seconds(6))
        ])
    #expect(back.sections.map(\.fadeIn) == [nil, seconds(2)])
    #expect(back.lanes[0].markers.map(\.fades.fadeIn) == [nil, seconds(0.4), nil])
    #expect(back.lanes[0].markers.map(\.fades.fadeOut) == [seconds(1), seconds(0), seconds(1)])
    #expect(back.lanes[0].markers[0].time.seconds == (style == .timecode ? 0.52 : 0.5), "0.5 s isn't on a frame")
    #expect(back.start == (style == .timecode ? seconds(3_600) : nil) && back.notices.isEmpty)
}

@Test func tablesFromOtherPrograms() throws {
    // Reaper's own, with its ruler in minutes and seconds
    let reaper = "#,Name,Start,End,Length\r\nM1,Hit,0:12.500,,\r\nR1,Chorus,1:00.000,1:30.000,0:30.000\r\n"
    let one = try TrackSheet(csv: reaper, name: "One", rate: .fps25)
    #expect(one.lanes[0].markers == [.init(name: "Hit", time: seconds(12.5))])
    #expect(one.sections == [.init(name: "Chorus", time: seconds(60), end: seconds(90))])
    // no titles, and a row that isn't one
    let two = try TrackSheet(csv: "1.5;Go\nwhat;is this\n3;Stop", name: "Two", rate: .fps25)
    #expect(two.lanes[0].markers.map(\.name) == ["Go", "Stop"] && two.notices.count == 1)
    // in bars, which only a grid can place
    let bars = "#,Name,Start\nM1,Hit,2.3.50"
    #expect(throws: FormatError.self) { try TrackSheet(csv: bars, name: "Three", rate: .fps25) }
    let grid = TempoMap([Tempo(id: "a", time: Ticks(0), bpm: 120, signature: .init(4, 4))])
    #expect(
        try TrackSheet(csv: bars, name: "Three", rate: .fps25, grid: grid).lanes[0].markers[0].time == seconds(3.25))
    #expect(throws: FormatError.self) { try TrackSheet(csv: "", name: "", rate: .fps25) }
    #expect(throws: FormatError.self) { try TrackSheet(csv: "Name,Lane\nx,y", name: "", rate: .fps25) }
}

@Test func reaperWords() {
    #expect(
        ReaperChunk.words(#"MARKER 1 "a b" 'c "d"' `e'f"g` "" h"#) == [
            "MARKER", "1", "a b", "c \"d\"", "e'f\"g", "", "h",
        ])
    for text in ["a", "a b", #"say "x""#, "it's", #"it's "x""#, "", "two\nlines"] {
        let there = ReaperChunk.words(Substring(ReaperChunk.quoted(text)))
        #expect(there == [text.replacing("\n", with: " ")])
    }
}

@Test func aReaperProjectComesBack() throws {
    var sheet = sample()
    var stem = TrackSheet.Stem(name: "Kick \"in\"", url: URL(filePath: "/tmp/Kick in.wav"))
    (stem.gain, stem.isMuted, stem.length) = (0.5, true, seconds(60))
    sheet.stems = [stem]
    let text = sheet.reaper()
    let back = try TrackSheet(reaper: text, at: URL(filePath: "/tmp/Paper Lanterns.rpp")) { _ in true }
    #expect(back.name == "Paper Lanterns" && back.start == seconds(3_600) && back.rate == .fps25)
    #expect(back.tempo.map(\.time) == sheet.tempo.map(\.time) && back.tempo.map(\.bpm) == [120, 120, 134])
    #expect(back.tempo.map(\.ramps) == [false, true, false])
    #expect(back.tempo.map(\.signature) == sheet.tempo.map(\.signature))
    #expect(back.sections == sheet.sections)
    #expect(back.lanes.map(\.name) == ["Lighting", "Video"] && back.lanes.map(\.colour) == ["#E93D82", "#30A46C"])
    #expect(back.lanes[0].markers.map(\.number) == ["1", "2", "3"])
    #expect(back.lanes[0].markers.map(\.time) == sheet.lanes[0].markers.map(\.time))
    #expect(back.lanes[0].markers.map(\.name)[1] == #"Say "go""#)
    #expect(back.lanes[1].markers.map(\.length) == [seconds(6)])
    #expect(back.stems.map(\.name) == ["Kick \"in\""] && back.stems[0].gain == 0.5 && back.stems[0].isMuted)
    #expect(back.stems[0].url.path == "/tmp/Kick in.wav" && back.notices.isEmpty)
}

@Test func olderReaperProjects() throws {
    let text = """
        <REAPER_PROJECT 0.1 "6.80/win64" 1
          PROJOFFS 0 0
          TEMPO 98.5 3 4
          MARKER 9 40 Late 0 0 1
          MARKER 1 12 "Verse 1" 1 20876287 1
          MARKER 1 30 "" 1
          MARKER 4 14 Early 0 0 1
          MARKER 5 2 "Count in" 0 0 1
          <TRACK
            NAME Bass
            <ITEM
              POSITION 10
              LENGTH 60
              <SOURCE WAVE
                FILE "Audio\\Bass.wav"
              >
            >
          >
          <TRACK
            NAME Keys
            <ITEM
              POSITION 10
              <SOURCE WAVE
                FILE "Audio/gone.wav"
              >
            >
          >
          <TRACK
            NAME Bits
            <ITEM
              POSITION 10
              <SOURCE WAVE
                FILE a.wav
              >
            >
            <ITEM
              POSITION 20
              <SOURCE WAVE
                FILE a.wav
              >
            >
          >
        >
        """
    let sheet = try TrackSheet(reaper: text, at: URL(filePath: "/Shows/Old.RPP")) { !$0.path.contains("gone") }
    // the track starts where its audio does
    #expect(sheet.start == seconds(10) && sheet.stems.map(\.url.path) == ["/Shows/Audio/Bass.wav"])
    #expect(sheet.sections == [.init(name: "Verse 1", colour: "#3E8BFF", time: seconds(2), end: seconds(20))])
    #expect(sheet.lanes.map(\.name) == ["Markers"] && sheet.lanes[0].markers.map(\.name) == ["Early", "Late"])
    #expect(sheet.lanes[0].markers.map(\.number) == ["", ""], "they're numbered out of order")
    #expect(sheet.tempo.map(\.bpm) == [98.5] && sheet.tempo[0].signature == .init(3, 4))
    #expect(sheet.notices.count == 3)
    #expect(throws: FormatError.self) { try TrackSheet(reaper: "RIFF....", at: URL(filePath: "/a.rpp")) }
    #expect(throws: FormatError.self) {
        try TrackSheet(reaper: "<REAPER_PROJECT 0.1\n  <TRACK", at: URL(filePath: "/a.rpp"))
    }
}

@Test func reaperFoldersMuteWhatIsInThem() throws {
    let stems: [(name: String, mix: String, folder: String?)] = [
        ("Mix", "0 0 0", nil), ("Drums", "1 0 0", "1 1"), ("Kick", "0 0 0", nil), ("Tops", "0 2 0", "1 1"),
        ("Hats", "0 0 0", "2 -2"), ("Bass", "0 0 0", "0 0"), ("Keys", "1 0 0", "2 -1"), ("Vocals", "0 0 0", nil),
    ]
    let chunks = stems.map { name, mix, folder in
        """
          <TRACK
            NAME \(name)
            MUTESOLO \(mix)
            \(folder.map { "ISBUS \($0)" } ?? "")
            <ITEM
              POSITION 0
              <SOURCE WAVE
                FILE \(name).wav
              >
            >
          >
        """
    }
    let text = "<REAPER_PROJECT 0.1\n\(chunks.joined(separator: "\n"))\n>"
    let sheet = try TrackSheet(reaper: text, at: URL(filePath: "/a.rpp")) { _ in true }
    #expect(sheet.stems.map(\.name) == stems.map(\.name))
    #expect(sheet.stems.filter(\.isMuted).map(\.name) == ["Drums", "Kick", "Tops", "Hats", "Keys"])
    #expect(sheet.stems.filter(\.isSolo).map(\.name) == ["Tops", "Hats"])
}

@Test func reaperAnswers() throws {
    let text =
        "MARKER_LIST\nMARKER\tHouse out\t1\t1.5\t32992021\nMARKER\t\t2\t4\t0\nMARKER_LIST_END\nREGION_LIST\nREGION\tVerse\t1\t2\t8\t0\nREGION_LIST_END\nTRANSPORT\t0\t0\t0\t0\t1.1.00\n"
    let sheet = try ReaperWeb.sheet(from: text)
    #expect(
        sheet.lanes[0].markers.map(\.colour) == ["#F76B15", nil] && sheet.lanes[0].markers.map(\.number) == ["1", "2"])
    #expect(sheet.sections == [.init(name: "Verse", time: seconds(2), end: seconds(8))])
    #expect(throws: FormatError.self) { try ReaperWeb.sheet(from: "<html>") }
}

@Test func sectionsKeepTheirCueNumbers() throws {
    for numbers in [["5", "7"], ["1", "2.5"]] {
        var sheet = sample()
        for place in 0..<2 { sheet.sections[place].number = numbers[place] }
        let reaper = try TrackSheet(reaper: sheet.reaper(), at: URL(filePath: "/tmp/One.rpp"))
        #expect(reaper.sections == sheet.sections)
        // a region in another lane doesn't take one of theirs
        #expect(reaper.lanes.map(\.name) == ["Lighting", "Video"])
        let table = try TrackSheet(csv: sheet.csv(.seconds), name: "One", rate: .fps25)
        #expect(table.sections == sheet.sections)
    }
}

@Test func hitsComeBackWithoutNumbers() throws {
    var sheet = sample()
    sheet.lanes.append(.init(name: "Kick", markers: (1...3).map { .init(name: "", time: seconds(Double($0))) }))
    let back = try TrackSheet(reaper: sheet.reaper(), at: URL(filePath: "/tmp/One.rpp"))
    #expect(back.lanes.last?.name == "Kick" && back.lanes.last?.markers.map(\.number) == ["", "", ""])
}

@Test func hitsGetLanesOfTheirOwn() throws {
    let names = [
        (1, 0.5, "AB_Verse 1", 2), (2, 1.0, "AB_Snare", 1), (3, 2.0, "AB_Snare", 1), (4, 3.0, "AB_Snare-Build", 1),
        (5, 3.5, "AB_Snare-Build", 1), (6, 4.0, "AB_Drop", 2), (7, 5.0, "AB_Clap", 1), (8, 6.0, "AB_Clap", 1),
        (9, 7.0, "AB_Clap", 1), (10, 8.0, "AB_Clap", 1), (11, 9.0, "Snare fill, watch out", 1), (12, 9.5, "Snare 2", 1),
    ]
    let markers = names.map { "  MARKER \($0.0) \($0.1) \"\($0.2)\" 0 0 1 B \"\" 0 \($0.3)" }
    let text = (["<REAPER_PROJECT 0.1", "  RULERLANE 1 0 Snare", "  RULERLANE 2 0 Master"] + markers + [">"])
        .joined(separator: "\n")
    let sheet = try TrackSheet(reaper: text, at: URL(filePath: "/tmp/AB.rpp"))
    #expect(sheet.sections.map(\.name) == ["Verse 1", "Drop"] && sheet.sections[0].end == seconds(4))
    #expect(sheet.lanes.map(\.name) == ["Snare", "Snare Build", "Clap"])
    #expect(sheet.lanes.map(\.markers.count) == [4, 2, 4])
    #expect(sheet.lanes[0].markers.map(\.name) == ["", "", "Snare fill, watch out", "Snare 2"])
}

@Test func barsAreFoundAgain() {
    let map = TempoMap(sample().tempo)
    for time in stride(from: 0.0, to: 40, by: 0.37) {
        guard let place = map.place(at: time), let bar = map.seconds(bar: place.bar, beat: Double(place.beat)),
            let next = map.seconds(bar: place.bar, beat: Double(place.beat) + 1)
        else { return #expect(Bool(false)) }
        #expect(bar <= time + 1e-6 && next > time - 1e-6)
    }
}

/// For trying in Reaper itself.
@Test(.enabled(if: ProcessInfo.processInfo.environment["REAPER_OUT"] != nil)) func writeOneForReaper() throws {
    var sheet = sample()
    let audio = URL(filePath: ProcessInfo.processInfo.environment["REAPER_AUDIO"] ?? "/tmp/a.wav")
    var stem = TrackSheet.Stem(name: "Kick", url: audio)
    (stem.length, stem.colour, stem.gain) = (seconds(60), "#F2555A", 0.5)
    sheet.lyrics = sung
    sheet.stems = [stem]
    try sheet.reaper().write(
        toFile: ProcessInfo.processInfo.environment["REAPER_OUT"]!, atomically: true, encoding: .utf8)
}

/// The second runs into the third, and the last has no length.
let sung: [TrackSheet.Lyric] = [
    .init("Paper \"lanterns\", rising", time: seconds(12), end: seconds(14)),
    .init("> |oh oh", time: seconds(15), end: seconds(17)),
    .init("Café, high", time: seconds(16.5), end: seconds(16.5)),
]

@Test(arguments: TimeStyle.allCases) func lyricsComeBackFromATable(_ style: TimeStyle) throws {
    var sheet = sample()
    sheet.lyrics = sung
    // somebody's own lane, which isn't them
    sheet.lanes[1].name = "Lyrics"
    let back = try TrackSheet(csv: sheet.csv(style), name: "Paper Lanterns", rate: .fps25)
    #expect(back.lyrics.map(\.text) == sung.map(\.text) && back.lyrics[0].time == seconds(12))
    #expect(back.lyrics[0].end == seconds(14) && back.lyrics[1].end == back.lyrics[2].time)
    #expect(back.lanes.map(\.name) == ["Lighting", "Lyrics"] && back.sections.count == 2)
    #expect(back.parts.contains(.lyrics))

    sheet.lanes = []
    sheet.sections = []
    #expect(try TrackSheet(csv: sheet.csv(style), name: "", rate: .fps25).lyrics.count == 3, "nothing else is needed")
}

@Test func lyricsComeBackFromReaper() throws {
    var sheet = sample()
    sheet.lyrics = sung
    var stem = TrackSheet.Stem(name: "Kick", url: URL(filePath: "/tmp/Kick.wav"))
    stem.length = seconds(60)
    sheet.stems = [stem]
    let text = sheet.reaper()
    let back = try TrackSheet(reaper: text, at: URL(filePath: "/tmp/One.rpp")) { _ in true }
    #expect(back.lyrics.map(\.text) == sung.map(\.text) && back.lyrics.map(\.time) == sung.map(\.time))
    #expect(back.lyrics.map(\.end) == [seconds(14), seconds(16.5), seconds(16.7)])
    #expect(back.stems.map(\.name) == ["Kick"] && back.notices.isEmpty && back.lanes.count == 2)
    // moved along to where the audio is
    let late = text.replacing("POSITION 0.000000000000", with: "POSITION 10.000000000000")
    #expect(try TrackSheet(reaper: late, at: URL(filePath: "/tmp/One.rpp")) { _ in true }.lyrics[0].time == seconds(2))
}
