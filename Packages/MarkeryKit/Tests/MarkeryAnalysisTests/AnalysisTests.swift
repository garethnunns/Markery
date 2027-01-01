import Foundation
import MarkeryModel
import Testing

@testable import MarkeryAnalysis

/// Made-up music: drums, a bass and chords, where the beats are asked to be.
struct Band {
    static let rate = 44_100.0
    var samples: [Float]
    /// The first of all the random numbers, so it's the same each time.
    private var seed: UInt64 = 7

    init(length: Double) { samples = [Float](repeating: 0, count: Int(length * Self.rate)) }

    var sound: Sound { Sound(samples, rate: Self.rate) }

    private mutating func random() -> Double {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(seed >> 33) / Double(1 << 30) - 1
    }

    private mutating func add(at time: Double, for length: Double, _ wave: (Double, Double) -> Double) {
        let first = Int((time * Self.rate).rounded())
        for place in 0..<Int(length * Self.rate) where samples.indices.contains(first + place) {
            samples[first + place] += Float(wave(Double(place) / Self.rate, random()))
        }
    }

    mutating func kick(_ time: Double, _ level: Double = 0.8) {
        add(at: time, for: 0.25) { t, _ in level * exp(-t * 18) * sin(2 * .pi * (50 * t + 2.5 * (1 - exp(-t * 45)))) }
    }
    mutating func snare(_ time: Double, _ level: Double = 0.4) {
        add(at: time, for: 0.2) { t, noise in level * exp(-t * 25) * (noise + 0.5 * sin(2 * .pi * 190 * t)) }
    }
    mutating func hat(_ time: Double, _ level: Double = 0.12) {
        add(at: time, for: 0.05) { t, noise in level * exp(-t * 90) * noise }
    }
    /// With a few harmonics, and a soft start.
    mutating func note(_ note: Int, at time: Double, for length: Double, _ level: Double = 0.06) {
        let pitch = 440 * pow(2, Double(note - 69) / 12)
        add(at: time, for: length) { t, _ in
            let shape = min(1, t / 0.02) * min(1, (length - t) / 0.03)
            return level * shape * (1...4).reduce(0) { $0 + sin(2 * .pi * pitch * Double($1) * t) / Double($1) }
        }
    }

    /// A track: a kick on the first beat, a snare on the backbeat, hats on the
    /// halves, and a chord to each bar.
    mutating func play(_ beats: [Double], to bar: Int = 4, first: Int = 0, chords: [[Int]]) {
        for (number, beat) in beats.enumerated() {
            let next = number + 1 < beats.count ? beats[number + 1] : 2 * beat - beats[number - 1]
            let place = ((number - first) % bar + bar) % bar
            if place == 0 || (bar == 4 && place == 2) { kick(beat) }
            if bar == 4 ? place % 2 == 1 : place > 0 { snare(beat) }
            hat(beat)
            hat((beat + next) / 2)
            let chord = chords[((number - first + bar * 100) / bar) % chords.count]
            for note in chord { self.note(note, at: beat, for: next - beat) }
            note(chord[0] - 24, at: beat, for: next - beat, 0.12)
        }
    }
}

private let minor = [[57, 60, 64], [53, 57, 60], [60, 64, 67], [55, 59, 62]]

private func beats(_ bpm: Double, from start: Double, to end: Double) -> [Double] {
    Array(stride(from: start, to: end, by: 60 / bpm))
}

private func find(_ band: Band) throws -> FoundTempo? {
    try BeatFinder(rhythm: band.sound, notes: band.sound).find()
}

@Test(arguments: [(128.0, 0.0), (92.5, 0.731), (174, 1.2), (101.37, 0.4)])
func steadyTempos(_ bpm: Double, _ start: Double) throws {
    var band = Band(length: 90)
    band.play(beats(bpm, from: start, to: 89), chords: minor)
    let found = try #require(try find(band))
    #expect(found.changes.count == 1 && found.beats == 4 && found.fit > 0.8)
    let right = [bpm, bpm / 2].contains { abs(found.changes[0].bpm / $0 - 1) < 0.0002 }
    #expect(right, "\(found.changes) for \(bpm)")
    #expect(abs(found.changes[0].time - start) < 0.004, "\(found.changes) for \(start)")
}

@Test func theFirstBeatOfTheBar() throws {
    // three beats before the first whole bar
    var band = Band(length: 60)
    band.play(beats(120, from: 0.5, to: 59), first: 3, chords: minor)
    let found = try #require(try find(band))
    // the bar that the first sound is in
    #expect(abs(found.changes[0].time) < 0.004, "\(found.changes)")
    #expect(abs(found.shifted(by: 1).changes[0].time - 0.5) < 0.004)
    let same = [found.shifted(by: 4), found.shifted(by: -3).shifted(by: 3)]
    #expect(same.allSatisfy { abs($0.changes[0].time - found.changes[0].time) < 1e-6 })
    #expect(found.faster(by: 2).changes[0].bpm == 240 && found.faster(by: 2).faster(by: 0.5).changes[0].bpm == 120)
}

@Test func inThree() throws {
    var band = Band(length: 60)
    band.play(beats(140, from: 0.25, to: 59), to: 3, chords: minor)
    let found = try #require(try find(band))
    #expect(found.beats == 3 && abs(found.changes[0].time - 0.25) < 0.004 && found.changes[0].bpm == 140)
}

@Test func aTempoThatChanges() throws {
    var band = Band(length: 90)
    let first = beats(110, from: 0.3, to: 44)
    let second = beats(126, from: first.last! + 60 / 110, to: 89)
    band.play(first + second, chords: minor)
    let found = try #require(try find(band))
    #expect(found.changes.count == 2, "\(found.changes)")
    #expect(abs(found.changes[0].bpm - 110) < 0.1 && abs(found.changes.last!.bpm - 126) < 0.1)
    #expect(abs(found.changes.last!.time - second[0]) < 1.2, "\(found.changes)")
    // each beat is still on the grid
    let map = TempoMap(found.tempos { "\($0)" })
    let off = (first + second).map { beat in abs((map.nearest(to: beat, .beats(1))?.seconds ?? 9) - beat) }
    #expect(off.filter { $0 > 0.02 }.count < 6 && off.last! < 0.02, "\(off.max()!)")
}

@Test(arguments: [(124.0, 134.0, 32), (140, 120, 16), (100, 128, 64)])
func aTempoThatRamps(_ slow: Double, _ fast: Double, _ count: Int) throws {
    let start = 48 * 60 / slow
    let end = start + 120 * Double(count) / (slow + fast)
    let map = TempoMap([
        Tempo(id: "a", time: Ticks(0), bpm: slow, signature: .init(4, 4)),
        Tempo(id: "b", time: Ticks(seconds: start), bpm: slow, ramps: true),
        Tempo(id: "c", time: Ticks(seconds: end), bpm: fast),
    ])
    let real = map.lines(from: 0, to: end + 30, .beats(1)).filter(\.isBeat).map(\.seconds)
    var band = Band(length: end + 30)
    band.play(real, chords: [[48, 52, 55], [53, 57, 60]])
    let found = try #require(try find(band))
    #expect(found.changes.count == 3 && found.changes.map(\.ramps) == [false, true, false], "\(found.changes)")
    let made = TempoMap(found.tempos { "\($0)" })
    let off = real.map { time in abs((made.nearest(to: time, .beats(1))?.seconds ?? 99) - time) }.max()!
    #expect(off < 0.015, "\(off) \(found.changes)")
}

@Test func stepsThatAreMeant() throws {
    var times: [Double] = []
    var at = 0.0
    for bpm in [110.0, 118, 126] {
        times += beats(bpm, from: at, to: at + 32.5 * 60 / bpm).prefix(32)
        at += 32 * 60 / bpm
    }
    var band = Band(length: at)
    band.play(times, chords: minor)
    let found = try #require(try find(band))
    #expect(found.changes.count == 3 && !found.changes.contains(where: \.ramps), "\(found.changes)")
}

@Test func aDrummerWithNoClick() throws {
    var band = Band(length: 90)
    var times = [0.4]
    while times.last! < 88 { times.append(times.last! + 60 / (104 + 4 * sin(times.last! / 9))) }
    band.play(times, chords: minor)
    let found = try #require(try find(band))
    #expect(found.changes.count > 1)
    let map = TempoMap(found.tempos { "\($0)" })
    let off = times.map { beat in abs((map.nearest(to: beat, .beats(1))?.seconds ?? 9) - beat) }
    #expect(Double(off.filter { $0 < 0.03 }.count) > 0.93 * Double(off.count), "\(off.filter { $0 >= 0.03 }.count)")
}

@Test func nothingToFind() throws {
    #expect(try find(Band(length: 20)) == nil)
    #expect(try find(Band(length: 0)) == nil)
    #expect(try Keys(Band(length: 5).sound).best == nil)
    #expect(try Transients(Band(length: 5).sound).all.isEmpty)
}

@Test func startsOfSounds() throws {
    var band = Band(length: 20)
    let kicks = stride(from: 0.5, to: 19, by: 0.61).map { $0 }
    for (place, time) in kicks.enumerated() { band.kick(time, place % 4 == 3 ? 0.25 : 0.8) }
    let found = try Transients(band.sound)
    let chosen = found.chosen(sensitivity: 0.5, gap: 0.05)
    #expect(chosen.count == kicks.count, "\(chosen.count) of \(kicks.count)")
    let off = zip(chosen, kicks).map { abs($0.time - $1) }
    #expect(off.max()! < 0.003, "\(off.max()!)")
    #expect(found.chosen(sensitivity: 0.5, gap: 1).count < kicks.count)
    #expect(found.chosen(sensitivity: 0, gap: 0).count <= found.chosen(sensitivity: 1, gap: 0).count)
}

/// A stem that's been split has others heard faintly in it.
@Test func whatIsFaintIsLeftOut() throws {
    var band = Band(length: 20)
    let kicks = stride(from: 0.5, to: 19, by: 0.8).map { $0 }
    for time in kicks {
        band.kick(time, 0.8)
        band.kick(time + 0.4, 0.008)
    }
    let chosen = try Transients(band.sound).chosen(sensitivity: 0.5, gap: 0.05)
    #expect(chosen.count == kicks.count, "\(chosen.count) of \(kicks.count)")
}

@Test func howHitsDieAway() throws {
    var band = Band(length: 20)
    band.kick(1)
    band.note(57, at: 3, for: 1.5, 0.3)
    band.note(57, at: 6, for: 2, 0.3)
    band.note(60, at: 8, for: 1, 0.3)
    let found = try Transients(band.sound)
    let shapes = found.shapes(of: [1, 3, 6, 8])
    // a kick goes at once, and is down to a tenth in ln(10) / 18 seconds
    #expect(shapes[0].rise == 0 && shapes[0].hold == 0 && abs(shapes[0].fall - 0.128) < 0.03, "\(shapes[0])")
    // a note holds, then stops
    #expect(abs(shapes[1].hold - 1.48) < 0.05 && shapes[1].fall < 0.06, "\(shapes[1])")
    // right up to the next, if there's no gap
    #expect(abs(shapes[2].hold + shapes[2].fall - 2) < 0.05, "\(shapes[2])")

    // one that swells
    var swell = Band(length: 6)
    for place in 0..<Int(4 * Band.rate) {
        let t = Double(place) / Band.rate
        swell.samples[place + 44_100] = Float(0.5 * min(1, t) * min(1, (4 - t) / 2) * sin(2 * .pi * 220 * t))
    }
    let slow = try Transients(swell.sound).shapes(of: [1])[0]
    #expect(abs(slow.rise - 0.85) < 0.05 && abs(slow.hold - 1.75) < 0.1 && abs(slow.fall - 1.2) < 0.1, "\(slow)")
    #expect(try Transients(Band(length: 0).sound).shapes(of: [1]) == [HitShape(rise: 0, hold: 0, fall: 0)])
    #expect(HitShape.middle(of: []) == nil)
}

@Test func keys() throws {
    #expect(Key("F#m")?.name == "F♯ minor" && Key("Bb")?.name == "B♭ major" && Key("A#m") == Key("Bbm"))
    #expect(Key("Cb")?.code == "B" && Key("H") == nil && Key("") == nil && Key("Am7") == nil)
    #expect(Key.all.allSatisfy { Key($0.code) == $0 })
    // the four chords of each, up and down the keyboard
    for up in [0, 3, 8] {
        var band = Band(length: 24)
        let chords = [[57, 60, 64], [50, 57, 62, 65], [52, 56, 59, 64], [57, 60, 64]].map { $0.map { $0 + up } }
        band.play(beats(120, from: 0, to: 23), chords: chords)
        #expect(try Keys(band.sound).best == Key((9 + up) % 12, isMinor: true))
        band = Band(length: 24)
        let bright = [[60, 64, 67], [53, 57, 60], [55, 59, 62], [60, 64, 67]].map { $0.map { $0 + up } }
        band.play(beats(120, from: 0, to: 23), chords: bright)
        #expect(try Keys(band.sound).best == Key(up, isMinor: false))
    }
}

@Test func aQuietStartKeepsTheTempo() throws {
    // a chord a bar, then the drums, then faster
    var band = Band(length: 100)
    let slow = beats(124, from: 1, to: 50)
    let quick = beats(136, from: slow.last! + 60 / 124, to: 99)
    for bar in stride(from: 0, to: 16, by: 4) {
        for note in minor[bar / 4] { band.note(note, at: slow[bar], for: 1.8) }
    }
    band.play(Array(slow[16...]) + quick, chords: minor)
    let found = try #require(try find(band))
    #expect(found.changes.map { $0.bpm.rounded() } == [124, 136], "\(found.changes)")
    #expect(abs(found.changes[0].time - 1) < 0.005, "\(found.changes)")
}

/// A tone that goes up a scale, with each note louder than the last but the
/// fourth, which isn't there.
@Test func aCurveFollowsPitchAndVolume() throws {
    let rate = 44_100.0
    let notes = [60, 62, 64, 65, 67, 72]
    let levels: [Float] = [0.05, 0.1, 0.2, 0, 0.4, 0.8]
    var samples: [Float] = []
    var phase = 0.0
    for (note, level) in zip(notes, levels) {
        for _ in 0..<Int(rate / 2) {
            phase += 440 * pow(2, Double(note - 69) / 12) / rate
            samples.append(
                level * Float((1...6).reduce(0.0) { $0 + sin(2 * .pi * phase * Double($1)) / Double($1) }) / 2)
        }
    }
    let contour = try Contour(Sound(samples, rate: rate))
    for (place, note) in notes.enumerated() where place != 3 {
        let middle = contour.pitch[place * 50 + 25]
        #expect(middle.map { abs($0 - Float(note)) < 0.5 } == true, "\(note): \(String(describing: middle))")
    }
    #expect(contour.level[175] == 0, "silent")
    let volume = contour.curve(mix: 0, detail: 0.5)
    let heights = [0.25, 0.75, 1.25, 1.75, 2.25, 2.75].map { volume.value(at: $0)! }
    #expect(heights[0] < heights[1] && heights[1] < heights[2] && heights[3] < 0.1 && heights[4] < heights[5])
    #expect(heights[5] > 0.9)
    let pitch = contour.curve(mix: 1, detail: 0.5)
    let up = [0.25, 0.75, 1.25, 2.25, 2.75].map { pitch.value(at: $0)! }
    #expect(zip(up, up.dropFirst()).allSatisfy { $0 < $1 })
    #expect(pitch.points.allSatisfy { (0...1).contains($0.value) })
    // closer takes more points
    #expect(contour.curve(mix: 0.5, detail: 0).points.count < contour.curve(mix: 0.5, detail: 1).points.count)
    let silence = try Contour(Sound([Float](repeating: 0, count: 44_100), rate: rate))
    #expect(silence.level.allSatisfy { $0 == 0 })
    #expect(silence.curve(mix: 0.5, detail: 1).points.count == 2)
    // one that's quiet for a while and then isn't has nothing along the quiet
    let late = try Contour(
        Sound([Float](repeating: 0, count: 20 * 44_100) + samples[..<Int(rate)], rate: rate))
    let quiet = late.curve(mix: 0, detail: 0.5).points.filter { $0.time < Ticks(seconds: 19) }
    #expect(quiet.count == 1, "\(quiet)")
    // and what a split leaves of the other stems is nothing, not a little
    var random = SystemRandomNumberGenerator()
    let gap = (0..<Int(rate) * 3).map { _ in Float.random(in: -0.003...0.003, using: &random) }
    let sung = Array(samples[(Int(rate) * 2)...])
    let split = try Contour(Sound(sung + gap + sung, rate: rate))
    for (mix, detail) in [(0.0, 0.0), (0, 0.35), (0, 1), (0.5, 0.5), (1, 0.6)] {
        let curve = split.curve(mix: mix, detail: detail)
        for time in stride(from: 1.8, to: 3.2, by: 0.05) {
            #expect(curve.value(at: time) == 0, "\(mix) \(detail) at \(time)")
        }
    }
}
