import Testing

@testable import MarkeryModel

/// Words sung one after another, a third of a second each, from a time.
private func sing(_ text: String, at start: Double) -> [HeardWord] {
    text.split(separator: " ").enumerated().map { place, word in
        HeardWord(String(word), start + Double(place) / 3, start + Double(place + 1) / 3)
    }
}
private func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }

@Test func wordsAreMadeIntoLines() {
    let words = sing("Lanterns on the water.", at: 1) + sing("Drifting out of sight", at: 2.4) + sing("Oh oh", at: 6)
    let lines = Lyrics.lines(words)
    #expect(lines.map(\.text) == ["Lanterns on the water.", "Drifting out of sight", "Oh oh"])
    #expect(near(lines[1].start, 2.4) && near(lines[1].end, 2.4 + 4 / 3.0) && lines[1].words.count == 4)
    #expect(near(lines[1].words[0], 0) && near(lines[1].words[3], 1))
    let long = Lyrics.lines(sing(Array(repeating: "lantern", count: 30).joined(separator: " "), at: 0))
    #expect(long.count == 5 && long.allSatisfy { $0.text.count <= 48 })
    let commas = Lyrics.lines(sing("over the rooftops and under the bridges, down to the harbour lights", at: 0))
    #expect(commas.map(\.text) == ["over the rooftops and under the bridges,", "down to the harbour lights"])
    #expect(Lyrics.lines([]).isEmpty)
}

@Test func whatIsntSingingIsLeftOut() {
    let words = sing("d d d d d d hello hello hello hello hello d I I", at: 0)
    #expect(Lyrics.tidy(words).map(\.text).joined(separator: " ") == "hello hello hello hello hello d I I")
}

@Test func wordsStartWhenTheVoiceDoes() {
    // quiet but for half a second to one and a half
    let sound = (0..<3000).map { (500..<1500).contains($0) ? Float($0 % 2) - 0.5 : 0.001 }
    let words = Lyrics.settle(
        [HeardWord("one", 0.2, 1), HeardWord("two", 1, 2.5), HeardWord("three", 2.6, 2.9)], in: sound, rate: 1000)
    #expect(words == [HeardWord("one", 0.5, 1), HeardWord("two", 1, 1.5), HeardWord("three", 2.6, 2.9)])
}

@Test func lyricsSomebodyHasAreTimed() throws {
    let heard = sing("Lantern on a water drift out of site", at: 10) + sing("Hold the light", at: 20)
    let text = """
        [Verse 1]
        Lanterns on the water,
        drifting out of sight

        Nobody heard this one

        [Chorus]
        And hold the light tonight
        """
    let lines = try #require(Lyrics.time(text, by: heard))
    #expect(
        lines.map(\.text) == [
            "Lanterns on the water,", "drifting out of sight", "Nobody heard this one", "And hold the light tonight",
        ])
    #expect(near(lines[0].start, 10) && near(lines[0].words[3], 1))
    // the word it didn't get is between those either side
    #expect(near(lines[0].words[2], 2 / 3.0))
    #expect(near(lines[1].start, 10 + 4 / 3.0))
    #expect(lines[2].start > lines[1].start + 1 && lines[2].end <= lines[3].start + 1e-6)
    // the ones either side of what was heard are up against it
    #expect(near(lines[3].start, 19.7) && near(lines[3].words[1], 0.3) && near(lines[3].end, 21.3))
    for line in lines { #expect(line.words == line.words.sorted() && line.start >= 0 && line.end >= line.start) }
    #expect(zip(lines, lines.dropFirst()).allSatisfy { $0.start <= $1.start })

    #expect(Lyrics.time("Something else entirely, of another song", by: heard) == nil)
    #expect(Lyrics.time("[Intro]\n\n", by: heard) == [])
    #expect(Lyrics.time("Hold the light", by: []) == nil)
}

@Test func aChorusGoesWhereItIsSung() throws {
    let heard = sing("hold the light", at: 5) + sing("the river runs", at: 10) + sing("hold the light", at: 15)
    // Starts with the verse, as the first chorus was left out of what's pasted.
    let lines = try #require(Lyrics.time("The river runs\nHold the light", by: heard))
    #expect(near(lines[0].start, 10) && near(lines[1].start, 15))
}

@Test func aLongTrackIsTimedQuickly() throws {
    let text = (0..<1500).map { "word\($0 % 97)" }.joined(separator: " ")
    let clock = ContinuousClock()
    var lines: [LyricLine]?
    let time = clock.measure { lines = Lyrics.time(text, by: sing(text, at: 0)) }
    #expect(lines?.first?.words.count == 1500 && time < .seconds(20))
    print("1,500 words timed in \(time)")
}

@Test func singingIsCutBetweenPhrases() {
    let rate = 1_000
    /// Seconds of sound and silence in turn, starting with sound.
    func sound(_ lengths: Double...) -> [Float] {
        lengths.enumerated().flatMap { place, length in
            [Float](repeating: place % 2 == 0 ? 0.5 : 0, count: Int(length * Double(rate)))
        }
    }
    func pieces(_ sound: [Float]) -> [[Double]] {
        Lyrics.pieces(of: sound, rate: rate, most: 8).map {
            [Double($0.lowerBound), Double($0.upperBound)].map { $0 / 1_000 }
        }
    }
    #expect(pieces([]).isEmpty && pieces([Float](repeating: 0, count: 5_000)).isEmpty)
    let phrases = pieces(sound(3, 0.4, 3, 0.4, 3))
    #expect(phrases.count == 2 && phrases[0][0] == 0 && phrases[1][1] == 9.8, "together while there's room")
    #expect((6.4...6.8).contains(phrases[0][1]) && phrases[1][0] == phrases[0][1], "\(phrases)")
    #expect(pieces(sound(2, 5, 2)) == [[0, 2.2], [6.8, 9]], "not the silence")
    // nowhere to breathe: cut, with nothing lost or heard twice
    let long = pieces(sound(30))
    #expect(long.count > 3 && long.first?[0] == 0 && long.last?[1] == 30)
    #expect(zip(long, long.dropFirst()).allSatisfy { $0[1] == $1[0] } && long.allSatisfy { $0[1] - $0[0] <= 8 })
}
