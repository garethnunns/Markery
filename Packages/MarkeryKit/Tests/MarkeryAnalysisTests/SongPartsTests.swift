import Testing

@testable import MarkeryAnalysis

/// Intro, verse, chorus, verse, chorus and outro at 120, in bars from 0.
private let form = [0, 4, 12, 20, 28, 36, 40]
private let edges = (0...40).map { Double($0) * 2 }

/// Its drums, its chords and its singing.
private func song() -> (drums: Band, chords: Band, voice: Band) {
    var (drums, chords, voice) = (Band(length: 80), Band(length: 80), Band(length: 80))
    let verse = [[57, 60, 64], [53, 57, 60]]
    let chorus = [[60, 64, 67], [55, 59, 62]]
    for bar in 0..<40 {
        let start = Double(bar) * 2
        let part = form.lastIndex { $0 <= bar }!
        let isChorus = part == 2 || part == 4
        for note in (isChorus ? chorus : verse)[bar % 2] {
            chords.note(note, at: start, for: 2, isChorus ? 0.12 : 0.06)
        }
        if part == 0 || part == 5 { continue }
        for beat in 0..<4 {
            drums.kick(start + Double(beat) / 2, isChorus ? 0.8 : 0.4)
            voice.note(isChorus ? 76 : 69, at: start + Double(beat) / 2, for: 0.45)
        }
    }
    return (drums, chords, voice)
}

private func mixed(_ parts: [Band]) -> Sound {
    Sound(parts.dropFirst().reduce(parts[0].samples) { zip($0, $1.samples).map(+) }, rate: Band.rate)
}

@Test func thePartsOfASong() throws {
    let (drums, chords, voice) = song()
    var bars = Bars(edges: edges)
    bars.add(Bars.level(of: drums.sound, in: edges), isVoice: false)
    bars.add(Bars.level(of: chords.sound, in: edges), isVoice: false)
    bars.add(Bars.level(of: voice.sound, in: edges), isVoice: true)
    // nothing's in it, so it says nothing
    bars.add(Bars.level(of: Band(length: 80).sound, in: edges), isVoice: false)
    #expect(bars.levels.count == 3)
    try bars.hear(mixed([drums, chords, voice]), notes: chords.sound)

    let names = ["Intro", "Verse 1", "Chorus 1", "Verse 2", "Chorus 2", "Outro"]
    let heard = try SongParts(bars, words: []).parts(detail: 0.5)
    #expect(heard.map(\.time) == form.dropLast().map { Double($0) * 2 } && heard.map(\.name) == names)
    #expect(heard[1].kind == heard[3].kind && heard[2].kind == "Chorus")

    // the words say which is the chorus
    func sing(_ line: String, _ bar: Int) -> [SongParts.Word] {
        line.split(separator: " ").enumerated().map { .init(String($1), at: Double(bar) * 2 + Double($0) - 0.1) }
    }
    let words =
        sing("one two three four five six seven eight nine ten eleven", 4)
        + sing("Sing it all together now and sing it again.", 12)
        + sing("red orange yellow green blue indigo violet black white pink grey", 20)
        + sing("sing it all together now, and sing it again", 28)
    let sung = try SongParts(bars, words: words).parts(detail: 0.5)
    #expect(sung.map(\.name) == names && sung.map(\.time) == heard.map(\.time))
}

@Test func thePartsOfAMix() throws {
    let (drums, chords, voice) = song()
    let mix = mixed([drums, chords, voice])
    var bars = Bars(edges: edges)
    try bars.hear(mix, notes: mix)
    let parts = try SongParts(bars, words: [])
    // with no singing to go by they're only told apart
    let found = parts.parts(detail: 0.5)
    let choruses = found.filter { [24, 56].contains($0.time) }
    #expect(choruses.count == 2 && choruses[0].kind == choruses[1].kind, "\(found)")
    #expect(found.contains { $0.time == 40 && $0.kind != choruses[0].kind })
    #expect(parts.parts(detail: 1).count >= found.count && parts.parts(detail: 0).count <= found.count)
}

@Test func nothingHasNoParts() throws {
    for edges in [[], [0], [0, 2], edges] {
        var bars = Bars(edges: edges)
        let quiet = Band(length: 80).sound
        try bars.hear(quiet, notes: quiet)
        #expect(try SongParts(bars, words: [.init("la", at: 1)]).parts(detail: 1).isEmpty)
    }
}
