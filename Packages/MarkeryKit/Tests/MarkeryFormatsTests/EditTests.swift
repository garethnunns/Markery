import Foundation
import JavaScriptCore
import Testing

@testable import MarkeryFormats
@testable import MarkeryModel

private func track() -> TrackSheet {
    var track = TrackSheet(name: "Où & <Why>")
    (track.rate, track.start, track.length) = (.fps25, Ticks(seconds: 3600), Ticks(seconds: 60))
    track.sections = [
        .init(number: "1", name: "Intro", colour: "#F76B15", time: Ticks(0), end: Ticks(seconds: 10)),
        .init(number: "2", name: "Verse", time: Ticks(seconds: 10), end: Ticks(seconds: 60)),
    ]
    track.lanes = [
        .init(
            name: "Kick", colour: "#3E8BFF",
            markers: [
                .init(number: "4", name: "Hit", note: "\"Big\"", time: Ticks(seconds: 2), length: Ticks(seconds: 1)),
                .init(name: "", time: Ticks(seconds: 2.01)), .init(name: "Off", time: Ticks(seconds: 3)),
            ])
    ]
    var kick = TrackSheet.Stem(name: "Kick", url: URL(filePath: "/Music/Kick drum 100%.wav"))
    (kick.length, kick.gain) = (Ticks(seconds: 60), 0.5)
    var film = TrackSheet.Stem(name: "Film", url: URL(filePath: "/Music/Film.mov"))
    (film.length, film.isVideo, film.channels, film.isMuted) = (Ticks(seconds: 50), true, 1, true)
    track.stems = [kick, film]
    return track
}

@Test func aSequenceForPremiere() throws {
    var settings = EditSettings { $0.url }
    (settings.width, settings.height) = (1280, 720)
    settings.clear = URL(filePath: "/Music/Clear.png")
    let document = try XMLDocument(xmlString: track().premiere(settings))
    func values(_ path: String) throws -> [String] { try document.nodes(forXPath: path).map { $0.stringValue ?? "" } }
    #expect(try values("/xmeml/sequence/name") == ["Où & <Why>"])
    #expect(try values("/xmeml/sequence/duration") == ["1500"])
    #expect(try values("/xmeml/sequence/timecode/string") == ["01:00:00:00"])
    #expect(try values("/xmeml/sequence/timecode/frame") == ["90000"])
    #expect(try values("/xmeml/sequence/marker/name") == ["1 Intro", "2 Verse"])
    #expect(try values("/xmeml/sequence/marker/in") == ["0", "250"])
    #expect(try values("/xmeml/sequence/marker/out") == ["250", "1500"])
    // the lane's are on its own clip, one to a frame
    let lane = "//video/track[2]/clipitem"
    #expect(try values(lane + "/marker/name") == ["4 Hit", "Off"])
    #expect(try values(lane + "/marker/in") == ["50", "75"] && values(lane + "/marker/out") == ["75", "-1"])
    #expect(try values(lane + "/marker[1]/comment") == ["\"Big\""])
    #expect(try values(lane + "/labels/label2") == ["Blue"])
    // blue, green and red, after solid
    #expect(try values(lane + "/marker[1]/pproColor") == ["4294741314"])
    #expect(try values(lane + "//keyframe/when") == ["0", "49", "50", "75", "76"])
    #expect(try values(lane + "//keyframe/value") == ["0.00", "0.00", "100.00", "100.00", "0.00"])
    #expect(try values("//video/track/clipitem/name") == ["Film", "Kick"])
    #expect(try values("//audio/track/clipitem/name") == ["Kick", "Kick", "Film"])
    // by another name, Premiere leaves the audio out
    #expect(try values("//audio/track/@currentExplodedTrackIndex") == ["0", "1", "0"])
    #expect(try values("//audio/track/enabled") == ["TRUE", "TRUE", "FALSE"])
    // each file is told once
    let paths = try values("//file/pathurl")
    #expect(
        Set(paths) == [
            "file://localhost/Music/Kick%20drum%20100%25.wav", "file://localhost/Music/Film.mov",
            "file://localhost/Music/Clear.png",
        ])
    #expect(paths.count == 3)
    #expect(try values("//file").count == 5)
    #expect(try values("//file[media/video]/media/video/samplecharacteristics/width") == ["1280", "1280"])
    let ids = try values("//clipitem/@id")
    let links = try values("//linkclipref")
    #expect(Set(ids).count == ids.count && Set(links).isSubset(of: ids))
    #expect(try values("//sequence/media/audio/track//parameter/value") == ["0.5", "0.5"])

    settings.path = { _ in nil }
    settings.clear = nil
    var plain = track()
    plain.sections = []
    let bare = try XMLDocument(xmlString: plain.premiere(settings))
    #expect(try bare.nodes(forXPath: "//clipitem").isEmpty)
    #expect(try bare.nodes(forXPath: "//marker").isEmpty)
}

@Test func lyricsAreSubtitles() throws {
    var sheet = track()
    sheet.lyrics = [
        .init("Où?", time: Ticks(seconds: 1.5), end: Ticks(seconds: 3)),
        .init("Over it", time: Ticks(seconds: 2.5), end: Ticks(seconds: 4)),
        .init("Later", time: Ticks(seconds: 3_661.25), end: Ticks(seconds: 3_661.25)),
    ]
    #expect(
        sheet.subtitles == """
            1
            00:00:01,500 --> 00:00:02,500
            Où?

            2
            00:00:02,500 --> 00:00:04,000
            Over it

            3
            01:01:01,250 --> 01:01:01,450
            Later

            """)
    let script = try sheet.afterEffects(EditSettings { _ in nil })
    #expect(
        script.contains(
            "\"lyrics\":[{\"text\":\"\",\"time\":0},{\"text\":\"O\\u00f9?\",\"time\":1.52},{\"text\":\"Over it\",\"time\":2.52},{\"text\":\"\",\"time\":4}]"
        ))
}

@Test func coloursAreTheOnesTheyLookLike() {
    let colours = TrackSheet.premiereColours
    func nearest(_ hex: String) -> String? { TrackSheet.nearest(hex, in: colours).map { colours[$0] } }
    #expect(nearest("#F2555A") == "#D22C36" && nearest("#F76B15") == "#E96F24")
    #expect(nearest("#30A46C") == "#718637" && nearest("#3E8BFF") == "#428DFC")
    #expect(nearest("red") == nil)
}

@Test func aDropFrameCompForAfterEffects() throws {
    var track = track()
    (track.rate, track.length) = (.fps2997Drop, Ticks(seconds: 60))
    let script = try track.afterEffects(EditSettings { _ in nil })
    #expect(script.contains("\"isDrop\":true"))
    // a minute is 1798.2 frames
    let length = try #require(script.firstMatch(of: /"length":([0-9.]+),"lyrics":\[\],"name":"O/)?.output.1)
    #expect(abs(try #require(Double(length)) * 30_000 / 1001 - 1799) < 0.001)
}

/// Run against a stand-in for After Effects, as that isn't on most computers.
@Test func aScriptForAfterEffects() throws {
    let settings = EditSettings { $0.url }
    let script = try track().afterEffects(settings)
    #expect(script.utf8.allSatisfy { $0 < 128 })
    let context = try #require(JSContext())
    nonisolated(unsafe) var problem: String?
    context.exceptionHandler = { _, error in problem = error?.toString() }
    context.evaluateScript(
        """
        var made = { layers: [], marks: [], files: [], said: [], groups: 0 };
        function MarkerValue(text) {
            this.text = text;
            this.setParameters = function (all) { this.all = all; };
            this.getParameters = function () { return this.all || {}; };
        }
        function CompItem() {}
        function KeyframeEase() {}
        var KeyframeInterpolationType = { HOLD: "hold", LINEAR: "linear", BEZIER: "bezier" };
        function File(path) { this.path = decodeURI(path); this.exists = path.indexOf("Film") < 0; }
        function ImportOptions(file) { this.file = file; }
        function alert(text) { made.said.push(text); }
        function property(owner) {
            return { numKeys: 0, setValueAtTime: function (time, value) {
                made.marks.push([owner, time, value.duration, value.text, value.label]);
            } };
        }
        function layer(name) {
            var levels = { setValue: function (value) { made.level = value; } };
            var slider = {
                numKeys: 0, setValue: function () {}, setTemporalEaseAtKey: function () {},
                setValuesAtTimes: function (times, levels) {
                    this.numKeys = times.length;
                    made.keys = times.map(function (time, place) { return [time, levels[place]]; });
                    made.curves = [];
                },
                setInterpolationTypeAtKey: function (key, before, after) { made.curves.push(after); }
            };
            return { name: name, hasAudio: true, startTime: 0, property: function (wanted) {
                if (wanted === "Marker") { return property(this.name); }
                if (wanted === "ADBE Effect Parade") {
                    return { numProperties: 0, addProperty: function () {
                        return { property: function () { return slider; } };
                    } };
                }
                return { property: function () { return levels; } };
            } };
        }
        function add(name) { var one = layer(name); made.layers.unshift(one); return one; }
        var app = {
            project: {
                numItems: 0,
                items: {
                    addFolder: function (name) { return { name: name }; },
                    addComp: function (name, width, height, aspect, length, rate) {
                        made.comp = {
                            name: name, size: [width, height], length: length, rate: rate,
                            layers: { add: function () { return add("file"); }, addNull: function () { return add("null"); } },
                            markerProperty: property("comp"), openInViewer: function () { made.isOpen = true; }
                        };
                        return made.comp;
                    }
                },
                importFile: function (options) { made.files.push(options.file.path); return {}; }
            },
            beginUndoGroup: function () { made.groups++; }, endUndoGroup: function () { made.groups--; }
        };
        """)
    context.evaluateScript(script)
    #expect(problem == nil)
    func value(_ path: String) -> String { context.evaluateScript("JSON.stringify(\(path))")?.toString() ?? "" }
    #expect(
        value("[made.comp.name, made.comp.size, made.comp.length, made.comp.rate]")
            == "[\"Où & <Why>\",[1920,1080],60,25]")
    #expect(value("[made.comp.displayStartTime, made.isOpen, made.groups]") == "[3600,true,0]")
    #expect(value("made.files") == "[\"/Music/Kick drum 100%.wav\"]")
    #expect(value("made.said") == "[\"These couldn't be imported: Film\"]")
    #expect(value("made.layers.map(function (one) { return one.name; })") == "[\"Kick\",\"Kick\"]")
    #expect(value("Math.round(made.level[0])") == "-6")
    #expect(
        value("made.marks.map(function (one) { return one.slice(0, 4); })")
            == "[[\"Kick\",2,1,\"4 Hit\\n\\\"Big\\\"\"],[\"Kick\",3,0,\"Off\"],[\"comp\",0,10,\"1 Intro\"],[\"comp\",10,50,\"2 Verse\"]]"
    )
    #expect(value("made.keys") == "[[0,0],[2,100],[3,100],[3.04,0]]")
    #expect(value("made.curves") == "[\"hold\",\"hold\",\"hold\",\"hold\"]")

    var faded = track()
    faded.lanes[0].fades = Fades(fadeOut: Ticks(seconds: 0.4))
    faded.lanes[0].markers[2].fades = Fades(fadeIn: Ticks(seconds: 0.2), isLinear: true)
    context.evaluateScript(try faded.afterEffects(settings))
    #expect(problem == nil)
    #expect(value("made.keys") == "[[0,0],[2,100],[3,100],[3.2,100],[3.6,0]]")
    #expect(value("made.curves") == "[\"hold\",\"hold\",\"linear\",\"linear\",\"hold\"]")
}

/// A track's part of a show, five seconds after a camera was started.
private func part() -> TrackSheet {
    var part = track()
    for place in part.stems.indices {
        part.stems[place].fileLength = Ticks(seconds: 5000)
        part.stems[place].mediaStart = Ticks(seconds: 100)
    }
    part.stems[0].fileChannels = [3]
    part.stems[1].mediaStart = Ticks(0)
    part.stems[1].time = Ticks(seconds: 5)
    return part
}

@Test func partsOfFilesGoToVideoEditors() throws {
    let document = try XMLDocument(xmlString: part().premiere(EditSettings { $0.url }))
    func values(_ path: String) throws -> [String] { try document.nodes(forXPath: path).map { $0.stringValue ?? "" } }
    let picture = "//video/track[1]/clipitem"
    #expect(
        try ["start", "end", "in", "out"].flatMap { try values("\(picture)/\($0)") } == ["125", "1375", "0", "1250"])
    let sound = "//audio/track[1]/clipitem"
    #expect(
        try ["start", "end", "in", "out"].flatMap { try values("\(sound)/\($0)") } == ["0", "1500", "2500", "4000"])
    #expect(try values(sound + "/sourcetrack/trackindex") == ["3"] && values("//audio/track").count == 2)
    #expect(try values("//file/duration") == ["125000", "125000"])

    let script = try part().afterEffects(EditSettings { $0.url })
    #expect(script.contains("\"from\":100,") && script.contains("\"time\":5"))
}

@Test func partsOfFilesGoToReaperAndBack() throws {
    var sheet = part()
    sheet.stems[0].side = .left
    let back = try TrackSheet(reaper: sheet.reaper(), at: URL(filePath: "/a.rpp")) { _ in true }
    #expect(back.stems.map(\.mediaStart.seconds) == [100, 0] && back.stems.map(\.time.seconds) == [0, 5])
    #expect(back.stems.map(\.length.seconds) == [60, 50] && back.stems.map(\.fileChannels) == [[3], nil])
    #expect(back.stems.map(\.side) == [.left, nil] && back.notices.isEmpty)
    // only what's played of each
    let files = sheet.stems.map {
        MediaFile(url: $0.url, isVideo: false, length: Ticks(seconds: 5000), sampleRate: 48_000, channels: 3)
    }
    let plan = ImportPlan(sheet: back, files: files, into: nil)
    #expect(plan.tracks[0].isShow && plan.tracks[0].stems.map(\.length?.seconds) == [60, 50])
    #expect(plan.tracks[0].stems.allSatisfy { !$0.copies })
}

/// Up over two seconds from 1, and down again by 5, which is a straight line.
private func fader() -> TrackSheet {
    var track = track()
    var (a, b) = (
        CurvePoint(time: Ticks(seconds: 1), value: 0), CurvePoint(time: Ticks(seconds: 3), value: 1)
    )
    a.handleOut = CurveHandle(time: Ticks(seconds: 1), value: 0)
    b.handleIn = CurveHandle(time: Ticks(seconds: -0.5), value: -0.25)
    var lane = TrackSheet.Lane(name: "Synth Pitch")
    lane.curve = Curve([a, b, CurvePoint(time: Ticks(seconds: 5), value: 0.5)])
    track.lanes = [lane]
    return track
}

@Test func aCurveInPremiere() throws {
    var settings = EditSettings { $0.url }
    settings.clear = URL(filePath: "/Music/Clear.png")
    let document = try XMLDocument(xmlString: fader().premiere(settings))
    func values(_ path: String) throws -> [Double] {
        try document.nodes(forXPath: path).compactMap { Double($0.stringValue ?? "") }
    }
    let (when, levels) = (try values("//keyframe/when"), try values("//keyframe/value"))
    #expect(when.first == 25 && when.last == 125 && when.contains(75) && when.count > 5)
    #expect(levels.first == 0 && levels.max() == 100 && levels.last == 50)
    #expect(zip(when, when.dropFirst()).allSatisfy { $0 < $1 })
    #expect(try values("//clipitem[name='Synth Pitch']/marker").isEmpty)
}

@Test func aCurveInAfterEffects() throws {
    let script = try fader().afterEffects(EditSettings { $0.url })
    let line = try #require(script.split(separator: "\n").first { $0.contains("var track = ") })
    let text = line.drop { $0 != "{" }.dropLast()
    let track = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    let lane = try #require((track["lanes"] as? [[String: Any]])?.first)
    #expect(lane["times"] as? [Double] == [1, 3, 5] && lane["levels"] as? [Double] == [0, 100, 50])
    #expect(lane["curves"] as? [Int] == [2, 1, 1])
    // how fast, out of 100 a second, and for how much of the way
    let eases = try #require(lane["eases"] as? [[Double]])
    #expect(eases[0][2] == 0 && abs(eases[0][3] - 50) < 1e-6)
    #expect(abs(eases[1][0] - 50) < 1e-6 && abs(eases[1][1] - 25) < 1e-6)
}

@Test func aCurveInReaper() throws {
    let text = fader().reaper()
    let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    let start = try #require(lines.firstIndex(of: "<VOLENV2"))
    #expect(lines[..<start].last { $0.hasPrefix("NAME") } == "NAME \"Synth Pitch\"")
    let points = lines[start...].prefix { $0 != ">" }.filter { $0.hasPrefix("PT") }
    #expect(points.first == "PT 1.000000 0.000000 0" && points.last == "PT 5.000000 0.500000 0")
    // it isn't a ruler lane, as there are no markers
    #expect(!lines.contains { $0.hasPrefix("RULERLANE 2") })
}
