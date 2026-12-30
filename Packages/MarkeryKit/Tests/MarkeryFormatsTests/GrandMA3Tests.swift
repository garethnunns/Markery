import Foundation
import MarkeryModel
import Testing

@testable import MarkeryFormats

@Test func cueNumbers() {
    #expect(GrandMA3.numbers(for: ["", "", ""]) == [1, 2, 3])
    #expect(GrandMA3.numbers(for: ["1", "", "2", "2.5", ""]) == [1, 3, 2, 2.5, 4])
    #expect(GrandMA3.numbers(for: ["5", "x", "0", "5"]) == [5, 6, 7, 5])
    #expect([1, 2.5, 10, 9999.999, 0.001].map(GrandMA3.key) == ["1", "2.5", "10", "9999.999", "0.001"])
}

@Test func lanesBecomeTracks() {
    var sheet = sample()
    sheet.lanes.append(
        .init(
            name: "Kick", markers: [.init(name: "", time: Ticks(seconds: 1)), .init(name: "", time: Ticks(seconds: 2))])
    )
    let tracks = GrandMA3.tracks(sheet, sections: true, styles: ["Lighting": .cues, "Kick": .hits])
    #expect(tracks.map(\.sequence) == ["Paper Lanterns", "Paper Lanterns Lighting", "Kick"])
    #expect(tracks[0].newCues == [.init(number: 1, name: "Intro"), .init(number: 2, name: "Verse 1")])
    #expect(tracks[0].events == [.init(time: 0, cue: 1), .init(time: 11, cue: 2)])
    #expect(tracks[1].newCues.map(\.name) == ["House out", "Say 'go'", "It's `all` 'three'"])
    #expect(tracks[1].events.map(\.time) == [0.5, 3, 11] && tracks[2].events.map(\.cue) == [1, 1])
    #expect(tracks[2].newCues == [.init(number: 1, name: "Kick")])
}

@Test func cuesHaveFades() {
    var sheet = sample()
    sheet.sections[1].fadeIn = Ticks(seconds: 2)
    sheet.lanes[0].fades = Fades(fadeIn: Ticks(seconds: 0.123), fadeOut: Ticks(seconds: 1))
    sheet.lanes[0].markers[1].fades = Fades(fadeOut: Ticks(0))
    let tracks = GrandMA3.tracks(sheet, sections: true, styles: ["Lighting": .cues])
    #expect(tracks[0].newCues.map(\.inFade) == [nil, 2] && tracks[0].newCues.map(\.outFade) == [nil, nil])
    #expect(tracks[1].newCues.map(\.inFade) == [0.12, 0.12, 0.12] && tracks[1].newCues.map(\.outFade) == [1, 0, 1])
    let hits = GrandMA3.tracks(sheet, sections: false, styles: ["Lighting": .hits])
    #expect(hits[0].newCues == [.init(number: 1, name: "Lighting", inFade: 0.12, outFade: 1)])
}

@Test func addresses() {
    #expect(throws: GrandMA3.Failure.self) { try GrandMA3(address: "") }
    #expect(throws: GrandMA3.Failure.self) { try GrandMA3(address: "not an address") }
    #expect(throws: Never.self) { try GrandMA3(address: "192.168.0.4") }
}

/// Against a grandMA3 that's only for testing: it adds things, and takes them
/// away again.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MASON"] != nil)) func aSongGoesToGrandMA3() async throws {
    let address = ProcessInfo.processInfo.environment["MASON"]!
    let desk = try GrandMA3(address: address)
    let mark = "Markery test \(Int(Date().timeIntervalSince1970))"
    var sheet = sample()
    sheet.name = mark
    sheet.lanes[0].fades = Fades(fadeIn: Ticks(seconds: 0.5), fadeOut: Ticks(seconds: 1.5))
    let hits = "\(mark) Kick"
    sheet.lanes.append(
        .init(name: hits, markers: (0..<1_200).map { .init(name: "", time: Ticks(seconds: Double($0) * 0.05)) }))
    let styles: [String: GrandMA3.Style] = ["Lighting": .cues, hits: .hits]

    func call(_ method: String, _ path: String) async throws -> [String: Any] {
        var request = URLRequest(
            url: URL(string: "http://\(address.contains(":") ? address : address + ":8089")/api/v1/\(path)")!)
        request.httpMethod = method
        let (data, _) = try await URLSession.shared.data(for: request)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    let first = try await desk.plan(sheet, sections: true, styles: styles, slot: 1)
    #expect(first.number == nil && first.tracks.allSatisfy { $0.number == nil && $0.key == nil })
    let clock = ContinuousClock()
    print("sent in \(try await clock.measure { try await desk.send(first) })")

    // again, with one renamed, one added and one gone
    sheet.lanes[0].markers[0].name = "Blackout"
    sheet.lanes[0].markers[2].number = "4"
    sheet.lanes[0].markers[1].fades.fadeIn = Ticks(seconds: 2)
    let second = try await desk.plan(sheet, sections: true, styles: styles, slot: 1)
    let number = try #require(second.number)
    let sequences = second.tracks.compactMap(\.number)
    print("timecode \(number), sequences \(sequences)")
    #expect(second.oldEvents == 1_205 && sequences.count == 3 && second.tracks.allSatisfy { $0.key != nil })
    #expect(second.tracks[1].changed.map(\.number) == [1, 2] && second.tracks[1].changed.map(\.inFade) == [0.5, 2])
    #expect(second.tracks[1].newCues.map(\.number) == [4])
    print("sent again in \(try await clock.measure { try await desk.send(second) })")

    let timecode = try await call("GET", "timecodes/\(number)")
    #expect(timecode["offsetSeconds"] as? Double == 3_600 && timecode["name"] as? String == mark)
    let events =
        try await call("GET", "timecodes/\(number)/tracks/\(second.tracks[1].key!)/events")["events"]
        as? [[String: Any]]
    #expect(events?.compactMap { $0["timeSeconds"] as? Double }.map { ($0 * 100).rounded() } == [50, 300, 1_100])
    #expect(events?.compactMap { ($0["cue"] as? [String: Any])?["name"] as? String }.first == "Blackout")
    let third = try await desk.plan(sheet, sections: true, styles: styles, slot: 1)
    #expect(third.oldEvents == 1_205 && third.tracks.allSatisfy { $0.newCues.isEmpty && $0.changed.isEmpty })
    let cues = try await call("GET", "sequences/\(second.tracks[1].number!)")["cues"] as? [[String: Any]]
    #expect(cues?.compactMap { $0["inFade"] as? Double }.prefix(2) == [0.5, 2])
    #expect(cues?.compactMap { $0["outFade"] as? Double }.prefix(2) == [1.5, 1.5])
    let markers = try await call("GET", "timecodes/\(number)/tracks/1.1/events")["events"] as? [[String: Any]]
    #expect(markers?.compactMap { $0["name"] as? String } == ["Intro", "Verse 1"])
    #expect(markers?.compactMap { $0["durationSeconds"] as? Double } == [11, 49])

    for path in ["Timecodes/\(number)"] + sequences.sorted(by: >).map({ "Sequences/\($0)" }) {
        let there = try await call("GET", "show/DataPools/1/\(path)")
        guard (there["name"] as? String)?.hasPrefix(mark) == true else {
            Issue.record("\(path) isn't what this made")
            continue
        }
        _ = try await call("DELETE", "show/DataPools/1/\(path)")
    }
    #expect(try await desk.plan(sheet, sections: true, styles: styles, slot: 1).number == nil)
}
