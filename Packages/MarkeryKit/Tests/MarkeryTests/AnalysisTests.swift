import AVFoundation
import AppKit
import MarkeryModel
import Testing

@testable import Markery

/// Thumps at a steady 120, each with a note, from half a second in.
func thumps(_ url: URL, seconds: Double = 24) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    let count = Int(seconds * 44_100)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
    buffer.frameLength = AVAudioFrameCount(count)
    let samples = buffer.floatChannelData![0]
    for place in 0..<count { samples[place] = 0 }
    for beat in 0..<Int((seconds - 1) * 2) {
        let first = 22_050 * (beat + 1)
        for place in 0..<9_000 {
            let time = Double(place) / 44_100
            // louder at the start of each bar
            let level = beat % 4 == 0 ? 0.8 : 0.5
            samples[first + place] = Float(level * exp(-time * 20) * sin(2 * .pi * 55 * time))
        }
    }
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
}

@MainActor @Test func theTempoAndTransientsAreFound() async throws {
    _ = NSApplication.shared
    try await withDocument { document, tracks in
        #expect(!document.canFind)
        try thumps(tracks.appending(path: "One/Kick.wav"))
        document.offer([tracks.appending(path: "One")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }

        document.findTempo()
        try await wait { document.finding?.isLooking == true }
        let finding = try #require(document.finding)
        #expect(finding.tempo?.changes.map(\.bpm) == [120] && finding.problem == nil)
        // it's only shown until it's used
        #expect(document.tempo.isEmpty && document.shownTempo.points.count == 1)
        finding.tempo = finding.tempo?.faster(by: 0.5)
        finding.key = Key("Am")
        document.useFinding()
        #expect(document.finding == nil && document.tempo.points.map(\.bpm) == [60] && document.key == Key("Am"))
        #expect(document.undoLabel == "Find tempo")
        document.undo()
        #expect(document.tempo.isEmpty && document.key == nil, "one step")

        let kick = try #require(document.stems.first { $0.name == "Kick" })
        document.findTransients(in: [kick], name: kick.name, type: kick.type?.id)
        try await wait { document.finding?.isLooking == true }
        #expect(document.finding?.times.count == 46 && document.markers.isEmpty)
        document.useFinding()
        #expect(document.lanes.map(\.name) == ["Kick"] && document.markers.count == 46)
        #expect(document.chosenMarkers.count == 46 && document.undoLabel == "Add 46 markers")
        #expect(zip(document.markers, 1...).allSatisfy { abs($0.time.seconds - Double($1) * 0.5) < 0.004 })
        // again adds none twice
        document.findTransients(in: [kick], name: kick.name, type: kick.type?.id)
        try await wait { document.finding?.isLooking == true }
        #expect(document.finding?.lane == document.lanes[0].id)
        document.useFinding()
        #expect(document.markers.count == 46 && document.lanes.count == 1)

        document.findTransients(in: [kick], name: kick.name, type: kick.type?.id)
        document.cancelFinding()
        #expect(document.finding == nil)

        // with fades, for the lane or for each
        let saved = UserDefaults.standard.string(forKey: "findsFades")
        defer { UserDefaults.standard.set(saved, forKey: "findsFades") }
        for fading in [Finding.Fading.same, .each] {
            document.findTransients(in: [kick], name: kick.name, type: kick.type?.id)
            try await wait { document.finding?.isLooking == true }
            document.finding?.lane = nil
            document.finding?.fading = fading
            document.useFinding()
            let lane = try #require(document.lanes.last)
            let made = document.markers.filter { $0.lane == lane.id }
            #expect(made.count == 46 && OwnFades(lane.item).at(nil).isNone == (fading == .each))
            #expect(made.allSatisfy { (OwnFades($0.item).fadeOut == nil) == (fading == .same) })
            // it's down to a tenth after 0.115 seconds
            #expect(made.allSatisfy { abs(document.fades(of: $0).fadeOut!.seconds - 0.115) < 0.025 })
            #expect(made.allSatisfy { document.fades(of: $0).fadeIn == Ticks(0) })
        }
    }
}

/// Bursts of noise, and a click half way between each.
private func bursts(_ url: URL, at times: [Double], clicks: [Double] = [], seconds: Double = 42) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    let count = AVAudioFrameCount(seconds * 44_100)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
    buffer.frameLength = count
    let samples = buffer.floatChannelData![0]
    samples.update(repeating: 0, count: Int(count))
    var noise = SystemRandomNumberGenerator()
    for time in times {
        for place in 0..<6_000 {
            samples[Int(time * 44_100) + place] =
                0.5 * exp(-Float(place) / 1_800) * Float.random(in: -1...1, using: &noise)
        }
    }
    for time in clicks {
        for place in 0..<4_000 {
            samples[Int(time * 44_100) + place] = 0.4 * exp(-Float(place) / 900) * sin(Float(place) * 0.06)
        }
    }
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
}

@MainActor @Test func missedHitsComeFromTheOtherStems() async throws {
    _ = NSApplication.shared
    try await withDocument { document, tracks in
        let beats = (1...40).map(Double.init)
        try bursts(tracks.appending(path: "One/Snare.wav"), at: beats.filter { $0 < 20 || $0 > 29 })
        try bursts(
            tracks.appending(path: "One/Keys.wav"), at: beats.filter { (20...29).contains($0) },
            clicks: beats.map { $0 + 0.5 })
        document.offer([tracks.appending(path: "One")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }

        let keys = try #require(document.stems.first { $0.name == "Keys" })
        document.findTransients(in: [keys], name: keys.name, type: keys.type?.id)
        try await wait { document.finding?.isLooking == true }
        #expect(!document.canFindMissed(try #require(document.finding)), "only drums")

        let snare = try #require(document.stems.first { $0.name == "Snare" })
        document.findTransients(in: [snare], name: snare.name, type: snare.type?.id)
        try await wait { document.finding?.isLooking == true }
        let finding = try #require(document.finding)
        #expect(finding.times.count == 30 && finding.missing.isEmpty && document.canFindMissed(finding))
        document.findMissed(finding)
        try await wait { finding.isLookingForMissed }
        #expect(finding.times.count == 40 && finding.missing.count == 10 && finding.times == finding.times.sorted())
        #expect(finding.missing.allSatisfy { (19.9...29.1).contains($0) })
        finding.findsMissed = false
        #expect(finding.times.count == 30)
        document.useFinding()
        #expect(document.markers.count == 30)

        // only the new ones are added to what's there
        document.findTransients(in: [snare], name: snare.name, type: snare.type?.id)
        try await wait { document.finding?.isLooking == true }
        document.findMissed(try #require(document.finding))
        try await wait { document.finding?.isLookingForMissed == true }
        document.useFinding()
        #expect(document.markers.count == 40 && document.undoLabel == "Add 10 markers")
    }
}

@MainActor @Test func theSectionsAreFound() async throws {
    _ = NSApplication.shared
    try await withDocument { document, tracks in
        try thumps(tracks.appending(path: "One/Kick.wav"))
        document.offer([tracks.appending(path: "One")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        document.addSection(at: 3)

        // they start on bars, so there have to be some
        document.findSections()
        try await wait { document.finding?.isLooking == true }
        #expect(document.finding?.problem != nil && document.finding?.canBeUsed == false)

        let track = try #require(document.track)
        document.edit(
            "Set tempo",
            [
                Tempo(id: "", time: Ticks(seconds: 0.5), bpm: 120, signature: .init(4, 4)).setting(
                    Change(new: .tempo).setting(.track, track.id))
            ])
        document.findSections()
        try await wait { document.finding?.isLooking == true }
        let found = try #require(document.finding?.sections)
        #expect(!found.isEmpty && document.finding?.problem == nil && document.sections.map(\.name) == ["Section 1"])
        document.useFinding()
        #expect(document.finding == nil && document.sections.map(\.name) == found.map(\.name))
        #expect(document.sections.first?.time == Ticks(seconds: 0.5) && document.undoLabel == "Find sections")
        document.undo()
        #expect(document.sections.map(\.name) == ["Section 1"], "one step")
    }
}
