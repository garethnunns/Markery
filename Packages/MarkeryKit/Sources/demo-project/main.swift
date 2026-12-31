// Makes a project to try Markery with. All of it is made up here, the music
// included, so it can be given to anybody.
//   scripts/swift run -c release demo-project ~/Documents/"Markery Demo.markery"
// With --show after it, there's a recording of a show in it too.
import AVFAudio
import Foundation
import MarkeryEngine
import MarkeryEngineCore
import MarkeryModel

let hasShow = CommandLine.arguments.last == "--show"
guard CommandLine.arguments.count == (hasShow ? 3 : 2) else {
    print("Say where to put it: demo-project \"Markery Demo.markery\" [--show]")
    exit(2)
}
let place = URL(filePath: CommandLine.arguments[1])
guard !FileManager.default.fileExists(atPath: place.path) else {
    print("There's already something at \(place.path).")
    exit(2)
}
let folder = FileManager.default.temporaryDirectory.appending(path: "demo-project-\(getpid())")
defer { try? FileManager.default.removeItem(at: folder) }
let rate = 48_000

// MARK: Sound

struct Voice {
    var start: Double
    var length: Double
    var level = 1.0
    /// What it sounds like, from how far into it a sample is.
    var sound: (Double) -> Double
}

func sine(_ cycles: Double) -> Double { sin(cycles * 2 * .pi) }
func saw(_ cycles: Double, _ parts: Int) -> Double {
    (1...parts).reduce(0) { $0 + sine(cycles * Double($1)) / Double($1) } * 0.6
}
func pitch(_ note: Int) -> Double { 440 * pow(2, Double(note - 69) / 12) }
/// The same noise each time it's made.
func noise(_ time: Double) -> Double {
    var x = UInt64(time * Double(rate)) &* 0x9E37_79B9_7F4A_7C15
    x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
    return Double((x ^ (x >> 27)) >> 32) / Double(UInt32.max) * 2 - 1
}

func write(_ samples: [Float], _ name: String) throws {
    let url = folder.appending(path: "\(name).wav")
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
    buffer.frameLength = buffer.frameCapacity
    samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
    let file = try AVAudioFile(
        forWriting: url,
        settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Double(rate), AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false,
        ])
    try file.write(from: buffer)
}

/// The stems of each track, for the show record.
nonisolated(unsafe) var made: [String: [String: [Float]]] = [:]

func write(_ voices: [Voice], seconds: Double, _ name: String) throws {
    var samples = [Float](repeating: 0, count: Int(seconds * Double(rate)))
    for voice in voices {
        let first = Int(voice.start * Double(rate))
        for i in 0..<Int(voice.length * Double(rate)) where samples.indices.contains(first + i) {
            let time = Double(i) / Double(rate)
            // no clicks at either end
            let edge = min(1, time / 0.003, (voice.length - time) / 0.01)
            samples[first + i] += Float(voice.sound(time) * voice.level * edge)
        }
    }
    let sound = samples.map { tanh($0) * 0.8 }
    // "01 Paper Lanterns/Paper Lanterns - Kick"
    let words = name.components(separatedBy: "/")[1].components(separatedBy: " - ")
    made[words[0], default: [:]][words[1]] = sound
    try write(sound, name)
}

/// LTC as Markery's own engine makes it.
func timecode(_ text: String, seconds: Double) -> [Float] {
    let engine = mk_create(Int32(rate), 1, 1, 4)!
    defer { mk_destroy(engine) }
    let start = Timecode(text, rate: .fps25)!
    mk_set_ltc(engine, 0, Int32(start.rate.rawValue), Int32(start.frame), 0.4)
    mk_set_playing(engine, true)
    var signal = [Float](repeating: 0, count: Int(seconds * Double(rate)) / 512 * 512)
    signal.withUnsafeMutableBufferPointer { signal in
        for at in stride(from: 0, to: signal.count, by: 512) {
            if let block = mk_begin_block(engine) {
                block.update(repeating: 0, count: 1024)
                mk_commit_block(engine, Int64(at), 512, 0, false)
            }
            var output = signal.baseAddress! + at
            mk_render(engine, &output, 512, 0)
        }
    }
    return signal
}

// MARK: Tracks

struct Track {
    let name: String
    let start: String
    var map: TempoMap
    let bars: Int
    var sections: [(bar: Int, beat: Double, name: String)]
    /// The lane, bar, beat, name and how many beats long.
    var cues: [(lane: String, bar: Int, beat: Int, name: String, length: Double)]
    var notes: [(bar: Int?, text: String)]

    func time(_ bar: Int, _ beat: Double = 0) -> Double {
        let lines = map.lines(from: 0, to: 600, .bars(1)).filter { $0.bar == bar }
        let start = lines[0].seconds
        guard beat > 0 else { return start }
        let next = map.lines(from: start + 0.01, to: start + 30, .beats(1))
        let whole = Int(beat)
        let from = whole == 0 ? start : next.filter(\.isBeat)[whole - 1].seconds
        let to = next.filter(\.isBeat)[whole].seconds
        return from + (to - from) * (beat - Double(whole))
    }
    var length: Double { time(bars + 1) + 1.5 }
}

func tempo(_ time: Double, _ bpm: Double, ramps: Bool = false, _ beats: Int? = nil, _ unit: Int = 4) -> Tempo {
    Tempo(
        id: UUID().uuidString.lowercased(), time: Ticks(seconds: time), bpm: bpm, ramps: ramps,
        signature: beats.map { .init($0, unit) })
}

// 124 for 24 bars, climbing to 134 over eight more.
let climb = 1 + 24 * 4 * 60 / 124.0
let drop = climb + 8 * 4 * 60 * 2 / (124 + 134.0)
let lanterns = Track(
    name: "Paper Lanterns", start: "01:00:00:00",
    map: TempoMap([tempo(1, 124, 4), tempo(climb, 124, ramps: true), tempo(drop, 134)]), bars: 48,
    sections: [
        (1, 0, "Intro"), (5, 0, "Beat In"), (9, 0, "Verse"), (17, 0, "Chorus"), (21, 0, "Chorus Lift"),
        (25, 0, "Build"), (32, 3, "Blackout"), (33, 0, "Drop"), (41, 0, "Drop 2"), (45, 0, "Outro"),
    ],
    cues: [
        ("Vocals", 9, 0, "Vocal in", 0), ("Vocals", 17, 0, "Hook", 0), ("Vocals", 33, 0, "Hook, up an octave", 0),
        ("Video", 1, 0, "Night sky", 0), ("Video", 17, 0, "Lanterns rise", 16), ("Video", 25, 0, "Countdown", 32),
        ("Video", 33, 0, "Fireworks", 16), ("Video", 45, 0, "Fade to stars", 16),
    ],
    notes: [
        (nil, "The tempo climbs from 124 to 134 through the build."), (32, "Everything out for the last beat"),
        (33, "Timecode jumps to 01:10 here, after a gap"),
    ])
let harbour = Track(
    name: "Harbour Lights", start: "02:00:00:00", map: TempoMap([tempo(0.5, 84, 6, 8)]), bars: 24,
    sections: [(1, 0, "Intro"), (5, 0, "Verse"), (13, 0, "Chorus"), (21, 0, "Outro")],
    cues: [
        ("Video", 5, 0, "Harbour", 0)
    ],
    notes: [(nil, "In 6/8, so there are six beats to a bar.")])

/// Gives when each hit of the drums is, by its lane.
func makeLanterns() throws -> [(lane: String, time: Double)] {
    let track = lanterns
    var hits: [(lane: String, time: Double)] = []
    let chords = [[57, 60, 64, 67], [53, 57, 60, 64], [48, 55, 60, 64], [55, 59, 62, 67]]
    var (kick, snare, hats, bass, keys, lead): ([Voice], [Voice], [Voice], [Voice], [Voice], [Voice]) =
        ([], [], [], [], [], [])
    for bar in 1...track.bars {
        let chord = chords[(bar - 1) % 4]
        let isBig = (17...24).contains(bar) || (33...44).contains(bar)
        let isLast = bar == 32
        for beat in 0..<4 where !(isLast && beat == 3) {
            let at = track.time(bar, Double(beat))
            if (5...24).contains(bar) || (33...44).contains(bar) {
                hits.append(("Kick", at))
                kick.append(
                    Voice(start: at, length: 0.35) { sine(48 * $0 + 7 * (1 - exp(-$0 * 32))) * exp(-$0 * 9) * 1.2 })
            }
            if beat % 2 == 1, (9...24).contains(bar) || (33...44).contains(bar) {
                hits.append(("Snare", at))
                snare.append(
                    Voice(start: at, length: 0.3) {
                        noise($0) * exp(-$0 * 17) * 0.6 + sine(190 * $0) * exp(-$0 * 25) * 0.5
                    })
            }
            // a roll that gets closer together through the build
            if (25...32).contains(bar) {
                let each = bar < 29 ? 1 : bar < 31 ? 2 : 4
                for hit in 0..<each {
                    let time = track.time(bar, Double(beat) + Double(hit) / Double(each))
                    hits.append(("Snare Build", time))
                    snare.append(
                        Voice(
                            start: time, length: 0.14,
                            level: 0.25 + Double(bar - 25) * 0.08
                        ) { noise($0) * exp(-$0 * 26) })
                }
            }
            if (5...44).contains(bar) {
                for half in [0.5, 0.75] where half == 0.5 || isBig {
                    hats.append(
                        Voice(
                            start: track.time(bar, Double(beat) + half), length: 0.09, level: half == 0.5 ? 0.45 : 0.2
                        ) {
                            (noise($0) - noise($0 + 1.0 / Double(rate))) * exp(-$0 * 55)
                        })
                }
            }
            if (9...24).contains(bar) || (33...44).contains(bar) {
                let note = pitch(chord[0] - (chord[0] > 54 ? 24 : 12))
                for part in [0.5, 0.75] {
                    bass.append(
                        Voice(start: track.time(bar, Double(beat) + part), length: 0.2, level: 0.7) {
                            saw(note * $0, 5) * exp(-$0 * 4)
                        })
                }
            }
        }
        let start = track.time(bar)
        let long = (isLast ? track.time(bar, 3) : track.time(bar + 1)) - start
        let rise = (25...32).contains(bar) ? Double(bar - 24) / 8 : 0
        for note in chord {
            let tone = pitch(note)
            keys.append(
                Voice(start: start, length: long, level: isBig ? 0.16 : 0.1 + rise * 0.08) { time in
                    let bright = 2 + Int(rise * 8) + (isBig ? 5 : 0)
                    return (saw(tone * time, bright) + saw(tone * 1.004 * time, bright))
                        * (0.55 + 0.45 * exp(-time * 3))
                })
        }
        guard (9...24).contains(bar) || (33...44).contains(bar) else { continue }
        let tune: [(Double, Double, Int)] =
            isBig
            ? [(0, 1.4, 3), (1.5, 0.9, 2), (2.5, 1.4, 1)] : bar % 2 == 1 ? [(0.5, 1.4, 1), (2, 1.8, 2)] : [(1, 2.4, 0)]
        for (beat, beats, step) in tune {
            let tone = pitch(chord[step] + (bar >= 33 ? 24 : 12))
            let at = track.time(bar, beat)
            lead.append(
                Voice(start: at, length: beats * 60 / 128, level: 0.4) { time in
                    let sway = tone * time + 0.006 * tone * sin(time * 34) / 34 * min(1, time * 3)
                    // a rough "ah"
                    return
                        (sine(sway) + 0.5 * sine(sway * 2) + 0.35 * sine(sway * 3) + 0.1 * noise(time) * exp(-time * 30))
                        * min(1, time * 14) * 0.6
                })
        }
    }
    let stems = [("Kick", kick), ("Snare", snare), ("Hihat", hats), ("Bass", bass), ("Keys", keys), ("Lead Vox", lead)]
    for (name, voices) in stems {
        try write(voices, seconds: track.length, "01 \(track.name)/\(track.name) - \(name)")
    }
    let gap = [Float](
        repeating: 0, count: Int(track.time(33) * Double(rate)) - Int((track.time(33) - 2) * Double(rate)))
    let before = timecode(track.start, seconds: track.time(33) - 2)
    let short = [Float](repeating: 0, count: Int((track.time(33) - 2) * Double(rate)) - before.count)
    try write(
        before + short + gap + timecode("01:10:00:00", seconds: track.length - track.time(33)),
        "01 \(track.name)/\(track.name) - LTC")
    return hits
}

func makeHarbour() throws {
    let track = harbour
    let chords = [[50, 57, 62, 65], [46, 53, 58, 62], [53, 57, 60, 65], [48, 55, 60, 64]]
    var (keys, bass, synth): ([Voice], [Voice], [Voice]) = ([], [], [])
    for bar in 1...track.bars {
        let chord = chords[(bar - 1) % 4]
        for (beat, step) in [0, 2, 3, 1, 3, 2].enumerated() {
            let tone = pitch(chord[step] + 12)
            keys.append(
                Voice(start: track.time(bar, Double(beat)), length: 1.6, level: beat == 0 ? 0.42 : 0.28) {
                    (sine(tone * $0) + 0.35 * sine(tone * 2 * $0) + 0.12 * sine(tone * 3 * $0)) * exp(-$0 * 2.6)
                })
        }
        let long = track.time(bar + 1) - track.time(bar)
        if (5...20).contains(bar) {
            let tone = pitch(chord[0] - 12)
            bass.append(
                Voice(start: track.time(bar), length: long * 0.95, level: 0.5) { saw(tone * $0, 3) * exp(-$0 * 0.9) })
        }
        if (13...22).contains(bar) {
            for note in chord.dropFirst() {
                let tone = pitch(note)
                synth.append(
                    Voice(start: track.time(bar), length: long, level: 0.14) {
                        (saw(tone * $0, 6) + saw(tone * 1.005 * $0, 6)) * min(1, $0 * 2)
                    })
            }
        }
    }
    for (name, voices) in [("Keys", keys), ("Bass", bass), ("Synth", synth)] {
        try write(voices, seconds: track.length, "02 \(track.name)/\(track.name) - \(name)")
    }
}

// MARK: The project

let hits = try makeLanterns()
try makeHarbour()

let file = try ProjectFile.create(
    at: place, name: place.deletingPathExtension().lastPathComponent, person: UUID().uuidString.lowercased(),
    memory: folder.appending(path: "memory"))
try file.start(as: "Markery")
var plan = ImportPlan(files: await MediaScan([folder]).files.filter { $0.url.pathExtension == "wav" })
for i in plan.tracks.indices {
    plan.tracks[i].name = i == 0 ? lanterns.name : harbour.name
    for stem in plan.tracks[i].stems.indices { plan.tracks[i].stems[stem].copies = true }
}
let list = file.project.all(.list).first?.id
_ = try file.perform(plan, into: list) { _ in }

let lanes = [
    ("Video", Colours.lanes[3].1, String?.none), ("Kick", nil, "kick"), ("Snare", nil, "snare"),
    ("Snare Build", nil, "snare"), ("Vocals", nil, "vocals"),
].map { name, colour, type in
    (name, Change(new: .lane).setting(.name, name).setting(.colour, colour).setting(.stemType, type))
}
var order: String?
var changes: [Change] = lanes.map { _, change in
    order = Order.between(order, nil)
    return change.setting(.order, order)
}
for track in [lanterns, harbour] {
    guard let item = file.project.all(.track).first(where: { $0[.name] == track.name }) else { continue }
    changes.append(Change(item.id).setting(.startTimecode, track.start))
    for point in track.map.points { changes.append(point.setting(Change(new: .tempo).setting(.track, item.id))) }
    for (i, section) in track.sections.enumerated() {
        changes.append(
            Change(new: .section).setting(.track, item.id).setting(
                .time, Ticks(seconds: track.time(section.bar, section.beat))
            )
            .setting(.name, section.name).setting(.number, "\(i + 1)").setting(
                .colour, Colours.lanes[i % Colours.lanes.count].1))
    }
    for cue in track.cues {
        let time = track.time(cue.bar, Double(cue.beat))
        let length =
            cue.length * 60 / (track.map.bpm(at: time) ?? 120) * 4
            / Double(track.map.signature(at: time)?.unit ?? 4)
        changes.append(
            Change(new: .marker).setting(.track, item.id).setting(.lane, lanes.first { $0.0 == cue.lane }!.1.id)
                .setting(.time, Ticks(seconds: time)).setting(.name, cue.name)
                .setting(.length, length > 0 ? Ticks(seconds: length) : nil))
    }
    for hit in track.name == lanterns.name ? hits : [] {
        changes.append(
            Change(new: .marker).setting(.track, item.id).setting(.lane, lanes.first { $0.0 == hit.lane }!.1.id)
                .setting(.time, Ticks(seconds: hit.time)))
    }
    for note in track.notes {
        changes.append(
            Change(new: .note).setting(.track, item.id).setting(.text, note.text)
                .setting(.time, note.bar.map { Ticks(seconds: track.time($0)) }))
    }
}
_ = try file.perform("Mark up the demo", changes)
if hasShow {
    let part = { (track: Track) in
        ShowRecord.Part(
            name: track.name, start: track.start, length: track.length,
            stems: made[track.name] ?? [:])
    }
    let show = ShowRecord([part(harbour), part(lanterns)])
    let recording = folder.appending(path: "Recording")
    try await show.write(to: recording)
    try await show.add(to: file, from: recording, list: list)
}
file.close()
print("\(place.path): \(file.project.all(.track).count) tracks, \(file.project.all(.marker).count) markers")
try? FileManager.default.removeItem(at: folder)
