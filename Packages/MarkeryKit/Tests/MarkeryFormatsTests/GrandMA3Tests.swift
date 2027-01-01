import Foundation
import Testing

@testable import MarkeryFormats
@testable import MarkeryModel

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

@Test func aShortNameGoesBeforeTheLanes() {
    var sheet = sample()
    sheet.lanes.append(.init(name: "Kick Main", markers: [.init(name: "", time: Ticks(seconds: 1))]))
    sheet.lyrics = [.init("La", time: Ticks(seconds: 1), end: Ticks(seconds: 2))]
    sheet.desk = Desk(name: "Paper_Lanterns", short: "PL")
    var tracks = GrandMA3.tracks(sheet, sections: true, lyrics: true, styles: ["Lighting": .cues, "Kick Main": .hits])
    #expect(tracks.map(\.sequence) == ["Paper_Lanterns", "PL_Lighting", "PL_Kick_Main", "PL_Lyrics"])
    #expect(tracks[2].events.allSatisfy(\.isTop) && !tracks[1].events.contains(where: \.isTop))

    // the cue list first, and the lanes 11 later
    GrandMA3.number(&tracks, from: 1001, around: [1013])
    #expect(tracks.map(\.newNumber) == [1001, 1012, 1014, 1015])
    tracks[1].number = 1012
    GrandMA3.place(
        &tracks,
        among: [
            .init(no: 101, object: .init(class: "Sequence", no: 5)),
            .init(no: 103, object: .init(class: "Sequence", no: 1012)),
        ])
    #expect(tracks.map(\.executor) == [201, nil, 102, 104], "one's there, and nothing is moved")
}

@Test func shortNamesAreFound() {
    #expect(GrandMA3.short(of: ["HO_Kick", "HO_Shake_It"]) == "HO")
    #expect(GrandMA3.short(of: ["Kick_In", "Kick_Out"]).isEmpty)
    #expect(GrandMA3.short(of: ["HO_Kick", "Snare"]).isEmpty && GrandMA3.short(of: []).isEmpty)
}

/// Two hits, going round, with a gap after the first.
private func stacked() -> TrackSheet {
    var sheet = TrackSheet(name: "Song")
    sheet.length = Ticks(seconds: 20)
    func hit(_ name: String, _ time: Double, _ length: Double, fade: Double = 0.2) -> TrackSheet.Marker {
        var hit = TrackSheet.Marker(name: name, time: Ticks(seconds: time), length: Ticks(seconds: length))
        hit.fades.fadeOut = Ticks(seconds: fade)
        return hit
    }
    var lane = TrackSheet.Lane(
        name: "Bass",
        markers: [
            hit("", 1, 0.5), hit("High", 2, 1, fade: 0), hit("", 3, 0.5, fade: 0.21), hit("High", 4, 0.5, fade: 0),
        ])
    lane.isStack = true
    sheet.lanes = [lane]
    return sheet
}

@Test func stacksAreHitsAndOffs() throws {
    let track = try #require(GrandMA3.tracks(stacked(), sections: false, styles: ["Bass": .stack]).first)
    #expect(track.sequence == "Song Bass")
    // counted as they're fired, and the two called High are the same
    #expect(track.newCues.map(\.number) == [1, 2, 3, 4, 5, 6])
    #expect(track.newCues.map(\.name) == ["Bass", "Off", "High", "Off", "Bass", "Off"])
    #expect(track.newCues.allSatisfy { $0.releases == true })
    // released over the off cue's own out fade
    #expect(track.newCues[1].outFade == 0.2 && track.newCues[1].inFade == nil)
    // the second lasts until the third, which takes over
    #expect(track.events.map(\.cue) == [1, 2, 3, 5, 6, 3, 4])
    // and those that fade go off early enough to be gone by their ends
    let times = track.events.map { ($0.time * 100).rounded() / 100 }
    #expect(times == [1, 1.3, 2, 3, 3.29, 4, 4.5])

    // one that fades out does, even with another straight after
    var fading = stacked()
    fading.lanes[0].markers[1].fades.fadeOut = Ticks(seconds: 0.2)
    fading.lanes[0].markers[3].fades.fadeOut = Ticks(seconds: 0.2)
    let faded = try #require(GrandMA3.tracks(fading, sections: false, styles: ["Bass": .stack]).first)
    #expect(faded.events.map(\.cue) == [1, 2, 3, 4, 5, 6, 3, 4])
    #expect(abs(faded.events[3].time - 2.8) < 0.001)

    var one = stacked()
    one.lanes[0].markers.removeAll { !$0.name.isEmpty }
    let kick = try #require(GrandMA3.tracks(one, sections: false, styles: ["Bass": .stack]).first)
    #expect(kick.newCues.map(\.number) == [1, 2, 3, 4] && kick.newCues.allSatisfy { $0.releases == true })
    // a repeat is the same cue again
    for place in one.lanes[0].markers.indices { one.lanes[0].markers[place].hit = "kick" }
    let round = try #require(GrandMA3.tracks(one, sections: false, styles: ["Bass": .stack]).first)
    #expect(round.newCues.map(\.releases) == [nil, true] && round.events.map(\.cue) == [1, 2, 1, 2])
    // and with no gap between them there's nothing to release
    one.lanes[0].markers[0].hit = ""
    one.lanes[0].markers[0].length = Ticks(seconds: 2.5)
    let close = try #require(GrandMA3.tracks(one, sections: false, styles: ["Bass": .stack]).first)
    #expect(close.events.map(\.cue) == [1, 2, 3])

    // numbers of their own, close together
    var numbered = stacked()
    numbered.lanes[0].markers[0].number = "7"
    numbered.lanes[0].markers[1].number = "7.2"
    let own = try #require(GrandMA3.tracks(numbered, sections: false, styles: ["Bass": .stack]).first)
    // the second is taken over from, so it has nothing to release
    #expect(own.newCues.map(\.number) == [7, 7.1, 7.2, 8, 9, 10, 11])
    #expect(Set(own.newCues.map(\.number)).count == own.newCues.count)
}

private func curved() -> TrackSheet {
    var sheet = TrackSheet(name: "Song")
    sheet.length = Ticks(seconds: 20)
    var lane = TrackSheet.Lane(name: "Lead")
    lane.curve = Curve([
        .init(time: Ticks(seconds: 1), value: 0), .init(time: Ticks(seconds: 3), value: 0.7555),
        .init(
            time: Ticks(seconds: 6), value: 0, handleIn: .init(time: Ticks(seconds: -1.5), value: 0)),
    ])
    sheet.lanes = [lane]
    return sheet
}

@Test func curvesMoveFaders() throws {
    var sheet = curved()
    let styles: [String: GrandMA3.Style] = ["Lead (curve)": .fader]
    let track = try #require(GrandMA3.tracks(sheet, sections: false, styles: styles).first)
    #expect(track.sequence == "Lead" && track.newCues == [.init(number: 1, name: "Lead")])
    // it's where the curve starts until then
    #expect(
        track.events.prefix(3) == [
            .init(time: 0, level: 0), .init(time: 1, level: 0), .init(time: 3, level: 75.55),
        ])
    #expect(track.events.last == .init(time: 6, level: 0) && track.events.count > 5)
    for (a, b) in zip(track.events, track.events.dropFirst()) where b.time > a.time {
        let middle = sheet.lanes[0].curve.value(at: (a.time + b.time) / 2)! * 100
        #expect(abs(middle - (a.level! + b.level!) / 2) < 0.6)
    }
    // with markers of the same name, it's apart from them
    sheet.lanes.append(.init(name: "Lead", markers: [.init(name: "", time: Ticks(0))]))
    let both = GrandMA3.tracks(sheet, sections: false, styles: styles.merging(["Lead": .hits]) { $1 })
    #expect(both.map(\.sequence) == ["Lead Fader", "Lead"])
}

@Test func anOldMAsonIsntSentFaders() throws {
    func about(_ version: String) throws -> GrandMA3.About {
        try JSONDecoder().decode(
            GrandMA3.About.self, from: Data(#"{"version": "\#(version)", "grandMA3": "2.4", "allowed": {}}"#.utf8))
    }
    #expect(try !about("0.9.0").isAtLeast("0.10.0") && about("0.10.0").isAtLeast("0.10.0"))
    #expect(try about("1.0.0").isAtLeast("0.10.0"))
}

@Test func lyricsHaveASequence() {
    var sheet = sample()
    sheet.lyrics = sung
    #expect(GrandMA3.tracks(sheet, sections: false, styles: [:]).isEmpty, "only if they're wanted")
    let track = GrandMA3.tracks(sheet, sections: false, lyrics: true, styles: [:])[0]
    #expect(track.sequence == "Paper Lanterns Lyrics" && track.events.map(\.time) == [12, 15, 16.5])
    #expect(track.newCues.map(\.name) == ["Paper 'lanterns' rising", "> oh oh", "Café high"])
    #expect(track.newCues.map(\.number) == [1, 2, 3])
    sheet.lanes[0].name = "Lyrics"
    let both = GrandMA3.tracks(sheet, sections: false, lyrics: true, styles: ["Lyrics": .cues])
    #expect(both.map(\.sequence) == ["Paper Lanterns Lyrics", "Paper Lanterns Lyrics Sung"])
}

@Test func namesAreAsGrandMA3KeepsThem() {
    #expect(GrandMA3.tidy("Me, You & \"us\"?\n(Live)") == "Me You  'us' (Live)" && GrandMA3.tidy(" ... ") == "")
    let lane = TrackSheet.Lane(
        name: "Q", markers: [.init(name: "?!", time: Ticks(0)), .init(name: "...", time: Ticks(9))])
    var sheet = TrackSheet(name: "One")
    sheet.lanes = [lane]
    #expect(GrandMA3.tracks(sheet, sections: false, styles: ["Q": .cues])[0].newCues.map(\.name) == ["!", "Cue 2"])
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

/// As MAson sends them.
@Test func aTimecodeIsRead() throws {
    func json<T: Decodable>(_ text: String) throws -> T { try JSONDecoder().decode(T.self, from: Data(text.utf8)) }
    let timecode: GrandMA3.ReadTimecode = try json(
        """
        {"no": 4, "name": "Paper Lanterns", "offsetSeconds": 3599.99999997, "durationSeconds": 8388424,
         "frameReadout": "25 fps", "tracks": [
          {"key": "1.1", "name": "Marker", "eventCount": 1},
          {"key": "1.2", "name": "x", "eventCount": 2, "target": {"class": "Sequence", "no": 1, "name": "Paper Lanterns"}},
          {"key": "1.3", "name": "x", "eventCount": 4, "target": {"class": "Sequence", "no": 2, "name": "Paper Lanterns Lighting"}},
          {"key": "1.4", "name": "x", "eventCount": 2, "target": {"class": "Sequence", "no": 3, "name": "Kick"}},
          {"key": "1.5", "name": "x", "eventCount": 1, "target": {"class": "Sound", "no": 3, "name": "Wave"}},
          {"key": "1.6", "name": "x", "eventCount": 0, "target": {"class": "Sequence", "no": 5, "name": "Empty"}}]}
        """)
    let events: [String: GrandMA3.ReadEvents] = try json(
        """
        {"1.1": {"events": [{"timeSeconds": 5, "name": "Mine", "durationSeconds": 2}]},
         "1.2": {"events": [{"timeSeconds": 11, "token": "Go+", "cue": {"number": 2, "name": "Verse 1"}},
                            {"timeSeconds": 0, "token": "Go+", "cue": {"number": 1, "name": "Intro"}}]},
         "1.3": {"events": [{"timeSeconds": 1, "token": "Go+", "cue": {"number": 1, "name": "House out"}},
                            {"timeSeconds": 2, "token": "Goto", "cue": {"number": 2.5, "name": "Cue 2.5"}},
                            {"timeSeconds": 4, "token": "Off"}, {"timeSeconds": 6, "token": "Off"}]},
         "1.4": {"events": [{"timeSeconds": 1, "token": "Go+", "cue": {"number": 1, "name": "Kick"}},
                            {"timeSeconds": 1.5, "token": "Go+"}]},
         "1.5": {"events": [{"timeSeconds": 0, "token": "Go+"}]}}
        """)
    let made: [String: GrandMA3.ReadSequence] = try json(
        """
        {"1": {"cues": [{"number": 1, "inFade": 0}, {"number": 2, "inFade": 3}]},
         "2": {"cues": [{"number": 1, "inFade": 0.5, "outFade": 1.5}, {"number": 2.5}]},
         "3": {"cues": [{"number": 1, "inFade": 0, "outFade": 0.4}]}}
        """)
    let sequences = Dictionary(uniqueKeysWithValues: made.map { (Int($0)!, $1) })
    let sheet = GrandMA3.sheet(timecode, events: events, sequences: sequences)
    #expect(sheet.name == "Paper Lanterns" && sheet.rate == .fps25 && sheet.length == Ticks(0))
    #expect(sheet.sections.map(\.name) == ["Intro", "Verse 1"] && sheet.sections.map(\.number) == ["1", "2"])
    #expect(sheet.sections[0].end.seconds == 11 && sheet.sections.map(\.fadeIn?.seconds) == [nil, 3])
    #expect(sheet.lanes.map(\.name) == ["Lighting", "Kick"] && sheet.notices.count == 1)
    let lighting = sheet.lanes[0].markers
    #expect(lighting.map(\.name) == ["House out", ""] && lighting.map(\.number) == ["1", "2.5"])
    #expect(lighting[0].fades == Fades(fadeIn: Ticks(seconds: 0.5), fadeOut: Ticks(seconds: 1.5)))
    #expect(lighting.map(\.length?.seconds) == [nil, 2], "until it's turned off")
    #expect(sheet.lanes[1].fades.fadeOut?.seconds == 0.4 && sheet.lanes[1].markers.map(\.time.seconds) == [1, 1.5])
    #expect(sheet.lanes[1].markers.allSatisfy { $0.name.isEmpty && $0.number.isEmpty && $0.fades.isNone })

    // a fader's moves are a curve, without the event that turned it on
    let moving: [String: GrandMA3.ReadEvents] = try json(
        """
        {"1.4": {"events": [{"timeSeconds": 0, "token": "Go+", "cue": {"number": 1, "name": "Kick"}},
                            {"timeSeconds": 0, "token": "FaderMaster", "fader": "master", "value": 0},
                            {"timeSeconds": 4, "token": "FaderMaster", "fader": "master", "value": 75.5}]}}
        """)
    let curve = GrandMA3.sheet(timecode, events: moving, sequences: sequences)
    #expect(curve.lanes.count == 1 && curve.lanes[0].name == "Kick" && curve.lanes[0].markers.isEmpty)
    #expect(curve.lanes[0].curve.points.map(\.value) == [0, 0.755])
    let project = Project()
    var lanes: [String: String] = [:]
    let track = Change(new: .track)
    let changes = curve.changes(for: track.id, in: project, taking: [.markers], replacing: false, lanes: &lanes)
    #expect(curve.parts.contains(.markers) && changes.count == 3, "a lane and two points")

    // with no cue list of its own, the marker track says
    let bare = GrandMA3.sheet(timecode, events: events.filter { $0.key == "1.1" }, sequences: [:])
    #expect(bare.sections.map(\.name) == ["Mine"] && bare.sections[0].end.seconds == 7 && bare.lanes.isEmpty)
}

/// Only looks, so it's safe against a real show. Says how many, and no names.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MASON"] != nil)) func timecodesAreRead() async throws {
    let desk = try GrandMA3(address: ProcessInfo.processInfo.environment["MASON"]!)
    let all = try await desk.timecodes()
    let took = try await ContinuousClock().measure {
        for (place, one) in all.enumerated() {
            let sheet = try await desk.read(one.no)
            let lengths = sheet.lanes.flatMap(\.markers).count { $0.length != nil }
            print(
                "\(place + 1): \(one.events) events, \(sheet.sections.count) sections, \(sheet.lanes.count) lanes, \(sheet.markerCount) markers, \(lengths) with lengths, \(sheet.lanes.count { !$0.fades.isNone }) lanes fade"
            )
        }
    }
    print("read \(all.count) in \(took)")
}

@Test func addresses() {
    #expect(throws: GrandMA3.Failure.self) { try GrandMA3(address: "") }
    #expect(throws: GrandMA3.Failure.self) { try GrandMA3(address: "not an address") }
    #expect(throws: Never.self) { try GrandMA3(address: "192.168.0.4") }
}

/// Against a grandMA3 that's only for testing: it adds things, and takes them
/// away again.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MASON"] != nil)) func aTrackGoesToGrandMA3() async throws {
    let address = ProcessInfo.processInfo.environment["MASON"]!
    let desk = try GrandMA3(address: address)
    let mark = "Markery, test \(Int(Date().timeIntervalSince1970))"
    let kept = GrandMA3.tidy(mark)
    var sheet = sample()
    sheet.name = mark
    sheet.lanes[0].fades = Fades(fadeIn: Ticks(seconds: 0.5), fadeOut: Ticks(seconds: 1.5))
    let hits = "\(mark) Kick"
    sheet.lanes.append(
        .init(name: hits, markers: (0..<1_200).map { .init(name: "", time: Ticks(seconds: Double($0) * 0.05)) }))
    let styles: [String: GrandMA3.Style] = ["Lighting": .cues, hits: .hits]
    sheet.lyrics = sung

    func call(_ method: String, _ path: String) async throws -> [String: Any] {
        var request = URLRequest(
            url: URL(string: "http://\(address.contains(":") ? address : address + ":8089")/api/v1/\(path)")!)
        request.httpMethod = method
        let (data, _) = try await URLSession.shared.data(for: request)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    let first = try await desk.plan(sheet, sections: true, lyrics: true, styles: styles, slot: 1)
    #expect(first.number == nil && first.tracks.allSatisfy { $0.number == nil && $0.key == nil })
    let clock = ContinuousClock()
    print("sent in \(try await clock.measure { try await desk.send(first) })")

    let sent = try await desk.plan(sheet, sections: true, lyrics: true, styles: styles, slot: 1)
    #expect(sent.differences.isEmpty, "\(sent.differences.prefix(5))")
    let synced = try #require(GrandMA3.synced(sent, since: nil, at: .now))

    // again, with one renamed, one added and one gone
    sheet.lanes[0].markers[0].name = "Blackout"
    sheet.lanes[0].markers[2].number = "4"
    sheet.lanes[0].markers[1].fades.fadeIn = Ticks(seconds: 2)
    let last = sheet.lanes.count - 1
    sheet.lanes[last].markers.remove(at: 600)
    sheet.lanes[last].markers[3].time = Ticks(seconds: 0.16)
    sheet.lanes[last].markers.append(.init(name: "", time: Ticks(seconds: 0.07)))
    let second = try await desk.plan(sheet, sections: true, lyrics: true, styles: styles, slot: 1, since: synced)
    let number = try #require(second.number)
    let sequences = second.tracks.compactMap(\.number)
    print("timecode \(number), sequences \(sequences)")
    #expect(sequences.count == 4 && second.tracks.allSatisfy { $0.key != nil })
    #expect(second.differences.allSatisfy { $0.from == .markery })
    let whats: [GrandMA3.Difference.What] = [.cue, .name(1), .inFade(2), .event, .time, .event]
    #expect(second.differences.map(\.what) == whats, "\(second.differences)")
    #expect(second.tracks[1].newCues.map(\.number) == [4])
    print("sent again in \(try await clock.measure { try await desk.send(second) })")

    let timecode = try await call("GET", "timecodes/\(number)")
    #expect(timecode["offsetSeconds"] as? Double == 3_600 && timecode["name"] as? String == kept)
    let events =
        try await call("GET", "timecodes/\(number)/tracks/\(second.tracks[1].key!)/events")["events"]
        as? [[String: Any]]
    #expect(events?.compactMap { $0["timeSeconds"] as? Double }.map { ($0 * 100).rounded() } == [50, 300, 1_100])
    #expect(events?.compactMap { ($0["cue"] as? [String: Any])?["name"] as? String }.first == "Blackout")
    let third = try await desk.plan(sheet, sections: true, lyrics: true, styles: styles, slot: 1)
    #expect(third.differences.isEmpty, "\(third.differences)")
    let cues = try await call("GET", "sequences/\(second.tracks[1].number!)")["cues"] as? [[String: Any]]
    #expect(cues?.compactMap { $0["inFade"] as? Double }.prefix(2) == [0.5, 2])
    #expect(cues?.compactMap { $0["outFade"] as? Double }.prefix(2) == [1.5, 1.5])
    let markers = try await call("GET", "timecodes/\(number)/tracks/1.1/events")["events"] as? [[String: Any]]
    #expect(markers?.compactMap { $0["name"] as? String } == ["Intro", "Verse 1"])
    #expect(markers?.compactMap { $0["durationSeconds"] as? Double } == [11, 49])

    // and back again
    #expect(try await desk.timecodes().contains { $0.no == number && $0.name == kept })
    let back = try await desk.read(number)
    #expect(back.start?.seconds == 3_600 && back.sections.map(\.name) == ["Intro", "Verse 1"])
    #expect(back.lanes.map(\.name) == ["Lighting", "Kick"] && back.lanes[1].markers.count == 1_200)
    #expect(back.lanes[0].markers.map(\.name).first == "Blackout")
    #expect(back.lyrics.map(\.text) == ["Paper 'lanterns' rising", "> oh oh", "Café high"])
    #expect(back.lyrics.map(\.time.seconds) == [12, 15, 16.5])
    #expect(back.lanes[0].markers.map(\.fades.fadeIn?.seconds) == [0.5, 2, 0.5])

    for path in ["Timecodes/\(number)"] + sequences.sorted(by: >).map({ "Sequences/\($0)" }) {
        let there = try await call("GET", "show/DataPools/1/\(path)")
        guard (there["name"] as? String)?.hasPrefix(kept) == true else {
            Issue.record("\(path) isn't what this made")
            continue
        }
        _ = try await call("DELETE", "show/DataPools/1/\(path)")
    }
    #expect(try await desk.plan(sheet, sections: true, lyrics: true, styles: styles, slot: 1).number == nil)
}

private let some = ["play", "pause", "track/next"].map {
    GrandMA3.Macro(name: "Markery \($0)", address: "/markery/\($0)")
}
private func existing(_ macro: GrandMA3.Macro) -> GrandMA3.Existing {
    .init(name: macro.name, commands: [macro.command])
}

@Test func macrosGoWhereTheresRoom() {
    let other = GrandMA3.Existing(name: "House lights", commands: ["Go+ Sequence 1"])
    #expect(some[0].command == "SendOSC \"Markery\" \"/markery/play,i,1\"")
    #expect(GrandMA3.plan(some, from: nil, there: [:]).new == [1: some[0], 2: some[1], 3: some[2]])
    // the gap at 2 and 3 is too small
    #expect(GrandMA3.plan(some, from: nil, there: [1: other, 4: other]).start == 5)

    let blocked = GrandMA3.plan(some, from: 3, there: [1: other, 4: other])
    #expect(blocked.taken == [4: "House lights"] && !blocked.isDone, "nobody's macro is replaced")
}

@Test func macrosAreAddedOnce() {
    var there = Dictionary(uniqueKeysWithValues: some.enumerated().map { ($0 + 20, existing($1)) })
    #expect(GrandMA3.plan(some, from: nil, there: there).isDone && GrandMA3.plan(some, from: 20, there: there).isDone)
    #expect(GrandMA3.plan(some, from: nil, there: there).start == 20)

    // renamed at the console is fine, and one that's gone comes back
    there[20]?.name = "GO"
    there[21] = nil
    let again = GrandMA3.plan(some, from: nil, there: there)
    #expect(again.start == 20 && again.new == [21: some[1]] && again.old.isEmpty && again.taken.isEmpty)

    // moved along one, two do something else now
    let moved = GrandMA3.plan(some, from: 22, there: there)
    #expect(moved.old == [22: some[0]] && moved.new == [23: some[1], 24: some[2]] && moved.taken.isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MASON"] != nil)) func aStackGoesToGrandMA3() async throws {
    let desk = try GrandMA3(address: ProcessInfo.processInfo.environment["MASON"]!)
    var sheet = stacked()
    sheet.name = "Markery test stack \(Int(Date().timeIntervalSince1970))"
    let styles: [String: GrandMA3.Style] = ["Bass": .stack]
    var failure: (any Error)?
    do {
        try await desk.send(desk.plan(sheet, sections: false, styles: styles, slot: 1))
        let again = try await desk.plan(sheet, sections: false, styles: styles, slot: 1)
        #expect(again.tracks[0].newCues.isEmpty && again.differences.isEmpty, "nothing has changed")
        let back = try await desk.read(try #require(again.number))
        #expect(back.lanes.map(\.name) == ["Bass"] && back.lanes[0].isStack)
        #expect(back.lanes[0].markers.map(\.name) == ["", "High", "", "High"])
        // the second was cut off by the third
        let lengths = back.lanes[0].markers.map { $0.length.map { ($0.seconds * 10).rounded() / 10 } }
        #expect(lengths == [0.5, nil, 0.5, 0.5])
    } catch { failure = error }
    let left = try? await desk.plan(sheet, sections: false, styles: styles, slot: 1)
    for path in [left?.number.map { "Timecodes/\($0)" }, left?.tracks.first?.number.map { "Sequences/\($0)" }] {
        guard let path else { continue }
        let _: GrandMA3.Ignored = try await desk.send(
            "DELETE", "show/DataPools/1/\(path)", GrandMA3.Nothing?.none)
    }
    if let failure { throw failure }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MASON"] != nil)) func aCurveGoesToGrandMA3() async throws {
    let desk = try GrandMA3(address: ProcessInfo.processInfo.environment["MASON"]!)
    var sheet = curved()
    let stamp = Int(Date().timeIntervalSince1970)
    sheet.name = "Markery test curve \(stamp)"
    sheet.lanes[0].name = "Markery test lead \(stamp)"
    let styles = [sheet.lanes[0].styleKey: GrandMA3.Style.fader]
    var failure: (any Error)?
    do {
        try await desk.send(desk.plan(sheet, sections: false, styles: styles, slot: 1))
        let again = try await desk.plan(sheet, sections: false, styles: styles, slot: 1)
        #expect(again.differences.isEmpty && again.tracks[0].newCues.isEmpty)
        var points = sheet.lanes[0].curve.points
        points[0].value = 0.3
        sheet.lanes[0].curve = Curve(points)
        let moved = try await desk.plan(sheet, sections: false, styles: styles, slot: 1)
        #expect(moved.differences.map(\.what) == [.curve] && moved.differences[0].from == .both)
        try await desk.send(moved, [moved.differences[0].id: .send])
        let back = try await desk.read(try #require(again.number))
        #expect(back.lanes.map(\.name) == [sheet.lanes[0].name] && back.lanes[0].markers.isEmpty)
        for time in stride(from: 0, through: 7, by: 0.1) {
            #expect(abs(back.lanes[0].curve.value(at: time)! - sheet.lanes[0].curve.value(at: time)!) < 0.007)
        }
    } catch { failure = error }
    let left = try? await desk.plan(sheet, sections: false, styles: styles, slot: 1)
    for path in [left?.number.map { "Timecodes/\($0)" }, left?.tracks.first?.number.map { "Sequences/\($0)" }] {
        guard let path else { continue }
        let _: GrandMA3.Ignored = try await desk.send(
            "DELETE", "show/DataPools/1/\(path)", GrandMA3.Nothing?.none)
    }
    if let failure { throw failure }
}

/// On a page of its own, with a short name. Run it by itself: the others' new
/// sequences go after the last, which is where this one's are.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MASON"] != nil)) func aPageGoesToGrandMA3() async throws {
    let desk = try GrandMA3(address: ProcessInfo.processInfo.environment["MASON"]!)
    struct Pages: Decodable {
        struct Page: Decodable {
            var no: Int
            var name: String?
        }
        var pages: [Page]
    }
    struct Page: Decodable {
        struct Executor: Decodable {
            struct Object: Decodable { var name: String? }
            var no: Int
            var key: String?
            var faderFunction: String?
            var object: Object?
        }
        var executors: [Executor]
    }
    let (page, short) = (9_341, "T\(Int(Date().timeIntervalSince1970))")
    let before: Pages = try await desk.get("pages")
    try #require(!before.pages.contains { $0.no == page }, "there's a real one here")
    var sheet = curved()
    sheet.name = "Markery test page \(short)"
    sheet.sections = [.init(name: "Intro", time: Ticks(0), end: Ticks(seconds: 4))]
    sheet.lanes.append(.init(name: "Kick Main", markers: [.init(name: "", time: Ticks(seconds: 1))]))
    sheet.desk = Desk(short: short, page: page, sequence: 9_001)
    let styles: [String: GrandMA3.Style] = [sheet.lanes[0].styleKey: .fader, "Kick Main": .hits]
    var failure: (any Error)?
    do {
        try await desk.send(desk.plan(sheet, sections: true, styles: styles, slot: 1))
        let made: Page = try await desk.get("pages/\(page)")
        #expect(made.executors.map(\.no) == [101, 201, 202])
        #expect(made.executors.first?.object?.name == "\(short)_Kick_Main" && made.executors.first?.key == "Top")
        #expect(made.executors.last?.faderFunction == "Temp")
        let again = try await desk.plan(sheet, sections: true, styles: styles, slot: 1)
        #expect(again.page?.isNew == false && again.tracks.allSatisfy { $0.executor == nil && $0.newCues.isEmpty })
        let back = try await desk.read(try #require(again.number))
        #expect(back.desk.short == short && back.lanes.contains { $0.name == "Kick Main" })
    } catch { failure = error }
    let left = try? await desk.plan(sheet, sections: true, styles: styles, slot: 1)
    let sequences = (left?.tracks ?? []).compactMap(\.number).sorted(by: >).map { "Sequences/\($0)" }
    let others = [left?.number.map { "Timecodes/\($0)" }, left?.page?.isNew == false ? "Pages/\(page)" : nil]
    for path in others.compactMap(\.self) + sequences {
        let _: GrandMA3.Ignored = try await desk.send(
            "DELETE", "show/DataPools/1/\(path)", GrandMA3.Nothing?.none)
    }
    if let failure { throw failure }
}

@Test func aPageIsOnlyPutWhereThereIsRoom() {
    let controls = [
        GrandMA3.Control(101, "Markery Play", press: "/markery/play"),
        GrandMA3.Control(201, "Markery Main Level", press: "/markery/volume/mute", isFader: true),
    ]
    func there(_ no: Int, _ name: String) -> GrandMA3.Executors.Executor {
        .init(no: no, object: .init(class: "Macro", no: 1, name: name))
    }
    var page = GrandMA3.page(controls, at: 4, among: [there(101, "Markery Play")])
    #expect(page.new.map(\.executor) == [201] && page.taken.isEmpty && !page.isNew)
    page = GrandMA3.page(controls, at: 4, among: [there(115, "House Lights")])
    #expect(page.taken == [115: "House Lights"])
}

@Test func fadersAreRead() {
    func message(_ address: String, _ name: String = "FaderMaster", _ value: Float = 45) -> OSC.Message {
        .init(address: address, arguments: [.text(name), .int(1), .float(value)])
    }
    let moved = GrandMA3.fader(in: message("/14.14.1.6.2144"))
    #expect(moved?.sequence == 2144 && moved?.travel == 0.45)
    #expect(GrandMA3.fader(in: message("/14.14.1.6.2144", "FaderTemp")) == nil)
    #expect(GrandMA3.fader(in: message("/14.14.1.12.3")) == nil && GrandMA3.fader(in: message("/markery/play")) == nil)
    #expect(GrandMA3.fader(in: message("/14.14.1.6.2144", "FaderMaster", .nan)) == nil)
}

@Test func ownAddressIsOnTheWay() {
    #expect(GrandMA3.ownAddress(towards: "127.0.0.1:8089") == "127.0.0.1")
}

/// Adds macros and a line, runs one, hears it, and takes them away again.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MASON"] != nil)) func macrosGoToGrandMA3() async throws {
    let desk = try GrandMA3(address: ProcessInfo.processInfo.environment["MASON"]!)
    struct Lines: Decodable {
        struct Line: Decodable {
            var no: Int
            var name: String?
        }
        var lines: [Line]
    }
    let before: Lines = try await desk.get("inout/osc")
    try #require(!before.lines.contains { $0.name == "Markery" }, "there's a real one here")

    let to = GrandMA3.Destination(host: "127.0.0.1", port: 18_643)
    let plan = try await desk.plan(some, from: 9_200, to: to)
    #expect(plan.new.count == 3 && plan.line == .add && plan.taken.isEmpty)
    let ear = socket(AF_INET, SOCK_DGRAM, 0)
    defer { close(ear) }
    var own = sockaddr_in()
    (own.sin_family, own.sin_port) = (sa_family_t(AF_INET), in_port_t(18_643).bigEndian)
    var wait = timeval(tv_sec: 3, tv_usec: 0)
    setsockopt(ear, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
    let isBound = withUnsafePointer(to: &own) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(ear, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
        }
    }
    #expect(isBound)

    var failure: (any Error)?
    do {
        try await desk.send(plan)
        #expect(try await desk.plan(some, from: nil, to: to).isDone, "and again does nothing")
        let _: GrandMA3.Ignored = try await desk.send("POST", "macros/9202/go", GrandMA3.Nothing?.none)
        var bytes = [UInt8](repeating: 0, count: 200)
        let count = recv(ear, &bytes, bytes.count, 0)
        #expect(
            count > 0 && String(decoding: bytes.prefix(max(0, count)), as: UTF8.self).hasPrefix("/markery/track/next"))
        // a change of port, and one that does something else
        let moved = try await desk.plan(some, from: 9_201, to: .init(host: "127.0.0.1", port: 18_644))
        #expect(moved.old.count == 2 && moved.new.count == 1)
        try await desk.send(moved)
        #expect(try await desk.plan(some, from: 9_201, to: moved.destination).isDone)
    } catch { failure = error }
    for no in 9_200...9_203 {
        let _: GrandMA3.Ignored? = try? await desk.send(
            "DELETE", "show/DataPools/1/Macros/\(no)", GrandMA3.Nothing?.none)
    }
    let after: Lines = try await desk.get("inout/osc")
    for line in after.lines where line.name == "Markery" {
        let _: GrandMA3.Ignored = try await desk.send("DELETE", "inout/osc/\(line.no)", GrandMA3.Nothing?.none)
    }
    if let failure { throw failure }
}
