import AppKit
import MarkeryModel
import MarkeryRemote
import Testing

@testable import Markery

private func request(_ text: String) throws -> WebRequest? {
    try WebRequest(Data(text.replacing("\n", with: "\r\n").utf8))
}

@Test func requestsAreRead() throws {
    let whole = "PATCH /api/v1/track?track=A%20B HTTP/1.1\nHost: localhost:8642\nContent-Length: 4\nX: a:b\n\n{}  "
    let read = try #require(try request(whole))
    #expect(read.method == "PATCH" && read.path == "/api/v1/track" && read.query == ["track": "A B"])
    #expect(read.body == Data("{}  ".utf8) && read.headers["x"] == "a:b")
    // it can arrive in bits
    for count in 0..<whole.count { #expect(try request(String(whole.prefix(count))) == nil) }
    #expect(throws: WebProblem.self) { try request("nonsense\n\n") }
    #expect(throws: WebProblem.self) { try request("GET / HTTP/1.1\nContent-Length: -1\n\n") }
    #expect(throws: WebProblem.self) { try request("GET / HTTP/1.1\nContent-Length: 999999999\n\n") }
}

@Test func webPagesAndOtherComputersAreNotAnswered() throws {
    func status(_ headers: String, _ body: String = "") throws -> Int? {
        var read = try #require(try request("POST / HTTP/1.1\n\(headers)\nContent-Length: \(body.count)\n\n\(body)"))
        read.isFromHere = true
        do { try read.check() } catch { return error.status }
        return nil
    }
    #expect(try status("Host: localhost:8642") == nil)
    #expect(try status("Host: 127.0.0.1") == nil)
    // a page can make its own address lead here
    #expect(try status("Host: example.com:8642") == 403)
    #expect(try status("Host: localhost.example.com") == 403)
    #expect(try status("X: y") == 403)
    #expect(try status("Host: localhost\nOrigin: https://example.com") == 403)
    #expect(try status("Host: localhost\nSec-Fetch-Site: cross-site") == 403)
    // which a page can send without asking first
    #expect(try status("Host: localhost\nContent-Type: text/plain", "{}") == 415)
    #expect(try status("Host: localhost\nContent-Type: application/json", "{}") == nil)
}

@MainActor struct Remote {
    let host: RemoteHost

    init(_ document: Markery.Document) {
        host = RemoteHost(
            documents: { [document] }, front: { document }, window: { _ in nil }, open: { _ in nil }, menu: { nil })
    }

    func callAsFunction(_ name: String, _ arguments: [String: Value] = [:], as level: RemoteLevel = .change)
        async throws -> Value
    {
        let command = try #require(RemoteCommand.all.first { $0.name == name })
        guard
            case .value(let value) = try await command.answer(
                RemoteCall(host: host, arguments: arguments), allowed: level)
        else { throw WebProblem(0, "a picture") }
        return value
    }

    func status(_ name: String, _ arguments: [String: Value] = [:], as level: RemoteLevel = .change) async -> Int? {
        do { _ = try await self(name, arguments, as: level) } catch { return (error as? WebProblem)?.status ?? -1 }
        return nil
    }
}

extension Value {
    subscript(_ name: String) -> Value {
        if case .object(let fields) = self { fields[name] ?? .null } else { .null }
    }
    fileprivate var list: [Value] { if case .array(let list) = self { list } else { [] } }
    fileprivate var text: String { if case .string(let text) = self { text } else { "" } }
}

@MainActor @Test func aTrackIsMarkedUpFromOutside() async throws {
    try await withDocument { document, tracks in
        let remote = Remote(document)
        #expect(await remote.status("get_track") == 409, "there's no song yet")
        let imported = try await remote(
            "import_files", ["paths": [.string(tracks.appending(path: "One").path)]])
        #expect(imported["tracks"].list.first?["stems"].list.count == 2)
        _ = try await remote("change_track", ["startTimecode": "01:00:00:00", "key": "F#m"])

        // a lane is made for each name that isn't there, once
        let added = try await remote(
            "add_markers",
            [
                "track": "One",
                "markers": [
                    ["time": 0.1, "lane": "Snare", "name": "Hit"], ["timecode": "01:00:00:05", "lane": "snare"],
                    ["time": 0.3, "lane": "Cues", "number": "2", "length": 0.1, "colour": "#ff0000"],
                ],
            ])["markers"].list
        #expect(document.markers.count == 3 && document.lanes.map(\.name).sorted() == ["Cues", "Snare"])
        #expect(added[1]["time"] == .double(0.2) && added[1]["timecode"] == "01:00:00:05")
        #expect(added[2]["colour"] == "#FF0000")
        #expect(document.undoLabel == "Add 3 markers")
        let snares = try await remote("get_markers", ["lane": "Snare", "from": 0.15])["markers"].list
        #expect(snares.map { $0["id"] } == [added[1]["id"]])

        _ = try await remote("change_markers", ["markers": [["id": added[0]["id"], "time": 0.05, "name": ""]]])
        #expect(document.markers.first?.time == Ticks(seconds: 0.05) && document.markers.first?.name == "")
        _ = try await remote("remove_markers", ["ids": [added[0]["id"]]])
        #expect(document.markers.count == 2)
        #expect(try await remote("undo")["undone"] == "Delete marker")
        #expect(document.markers.count == 3)

        // sections keep their numbers when one's put between them
        _ = try await remote(
            "add_sections", ["sections": [["time": 0, "name": "Intro"], ["time": 0.4, "name": "Drop"]]])
        _ = try await remote("add_sections", ["sections": [["time": 0.2]]])
        #expect(document.sections.map(\.number) == ["1", "1.5", "2"])
        _ = try await remote("set_tempo", ["points": [["time": 0, "bpm": 120, "beats": 3]]])
        #expect(document.tempo.points.count == 1)
        _ = try await remote("add_notes", ["notes": [["text": "Check the ending"]]])
        #expect(document.notes.first?.time == nil)
        let track = try await remote("get_track")
        #expect(track["key"] == "F#m" && track["sections"].list.count == 3 && track["markerCount"] == .int(3))
        let kick = try #require(track["stems"].list.first { $0["name"] == "Kick" })
        _ = try await remote("change_stem", ["id": kick["id"], "solo": true, "gain": 0.5])
        #expect(document.stems.first { $0.name == "Kick" }?.isSolo == true)
        let doubled = try await remote("duplicate_stem", ["id": kick["id"]])
        #expect(doubled["stems"].list.contains { $0["name"] == "Kick 2" })
        document.undo()

        let playback = try await remote("set_playback", ["time": 0.25])
        #expect(playback["time"] == .double(0.25) && playback["timecode"] == "01:00:00:06")
        #expect(playback["playing"] == false)

        let lists = try await remote("add_list", ["name": "B List", "tracks": ["One"]])["lists"].list
        #expect(lists.map { $0["name"] } == ["Set List", "B List"] && lists[1]["tracks"].list.count == 1)

        // what's wrong is said, and nothing's half done
        let count = document.markers.count
        #expect(
            await remote.status("add_markers", ["markers": [["time": 0.2, "lane": "New"], ["lane": "New"]]]) == 400)
        #expect(await remote.status("add_markers", ["markers": [["time": -1, "lane": "New"]]]) == 400)
        #expect(await remote.status("add_markers", ["markers": [["time": 1, "colour": "red"]]]) == 400)
        #expect(await remote.status("add_markers", ["marks": []]) == 400)
        #expect(await remote.status("change_markers", ["markers": [["id": "none"]]]) == 404)
        #expect(await remote.status("get_track", ["track": "None"]) == 404)
        #expect(await remote.status("get_track", ["project": "None"]) == 404)
        #expect(await remote.status("set_tempo", ["points": [["time": 0, "bpm": 5]]]) == 400)
        #expect(document.markers.count == count && document.lanes.count == 2 && document.error == nil)
        // and only what's allowed is done
        #expect(await remote.status("undo", as: .control) == 403)
        #expect(await remote.status("set_playback", ["playing": false], as: .read) == 403)
        #expect(await remote.status("get_track", as: .read) == nil)
        #expect(await remote.status("get_track", as: .off) == 403)
    }
}

@MainActor @Test func assistantsHaveTheSameCommands() async throws {
    try await withDocument { document, _ in
        func ask(_ method: String, _ parameters: Value = [:], as level: RemoteLevel = .read) async throws -> Value {
            let body: Value = ["jsonrpc": "2.0", "id": "a", "method": .string(method), "params": parameters]
            let data = try body.data()
            var asked = try #require(try request("POST /mcp HTTP/1.1\nHost: localhost\n\n"))
            asked.body = data
            let answer = try await Assistant(host: Remote(document).host, allowed: level).answer(asked)
            return try #require(Value(data: answer.body))
        }
        #expect(
            try await ask("initialize", ["protocolVersion": "2025-06-18"])["result"]["protocolVersion"] == "2025-06-18")
        #expect(try await ask("initialize", ["protocolVersion": "1"])["result"]["protocolVersion"] == "2025-11-25")
        let some = try await ask("tools/list")["result"]["tools"].list
        #expect(!some.isEmpty && some.allSatisfy { $0["annotations"]["readOnlyHint"] == true })
        #expect(try await ask("tools/list", as: .change)["result"]["tools"].list.count == RemoteCommand.all.count)
        let project = try await ask("tools/call", ["name": "get_project"])["result"]["content"].list
        #expect(project.first?["text"].text.contains("\"name\":\"Show\"") == true)
        #expect(try await ask("tools/call", ["name": "undo"])["result"]["isError"] == true)
        #expect(try await ask("nonsense")["error"]["code"] == .int(-32601))
    }
}

@MainActor @Test func itAnswersOverHTTP() async throws {
    let (ports, port) = AsyncStream<UInt16>.makeStream()
    let server = try WebServer(port: 0) {
        if case .success(let found) = $0 { port.yield(found) }
    } answer: {
        WebResponse(body: Data("[\"\($0.method)\",\($0.body.count)]".utf8))
    }
    defer { server.stop() }
    var found: UInt16 = 0
    for await port in ports {
        found = port
        break
    }
    var asked = URLRequest(url: URL(string: "http://127.0.0.1:\(found)/api/v1")!)
    #expect(try await URLSession.shared.data(for: asked).0 == Data("[\"GET\",0]".utf8))
    asked.httpMethod = "POST"
    asked.httpBody = Data(repeating: 32, count: 300_000)
    asked.setValue("application/json", forHTTPHeaderField: "Content-Type")
    #expect(try await URLSession.shared.data(for: asked).0 == Data("[\"POST\",300000]".utf8))
    asked.setValue("https://example.com", forHTTPHeaderField: "Origin")
    #expect((try await URLSession.shared.data(for: asked).1 as? HTTPURLResponse)?.statusCode == 403)
}

/// docs/api.md has them all, as they are. To write its table again, run this
/// with WRITE_DOCS=1.
@Test func commandsAreDocumented() throws {
    let docs = URL(filePath: #filePath).appending(path: "../../../../../docs/api.md").standardizedFileURL
    let text = try String(contentsOf: docs, encoding: .utf8)
    let table = RemoteCommand.all.map { command in
        let parameters = command.parameters.filter { $0.name != "project" || command.name == "get_project" }
            .map { "`\($0.name)`" }.joined(separator: ", ")
        return "| `\(command.method) \(command.path)` | `\(command.name)` | \(command.about) | \(parameters) |"
    }.joined(separator: "\n")
    let (start, end) = ("<!-- commands -->\n", "\n<!-- end -->")
    let from = try #require(text.range(of: start)).upperBound
    let to = try #require(text.range(of: end)).lowerBound
    let whole = "| HTTP | MCP tool | What it does | Takes |\n| --- | --- | --- | --- |\n" + table
    if ProcessInfo.processInfo.environment["WRITE_DOCS"] != nil {
        try text.replacingCharacters(in: from..<to, with: whole).write(to: docs, atomically: true, encoding: .utf8)
    } else {
        #expect(text[from..<to] == whole, "docs/api.md isn't up to date")
    }
}

@MainActor @Test func outputsAreSetUpFromOutside() async throws {
    try await withDocument { document, _ in
        guard let device = document.transport.device else { return }  // GitHub's Macs may have none
        let was = Outputs.shared[device.name, 0]
        defer { Outputs.shared[device.name, 0] = was }
        let remote = Remote(document)
        let bands: [Value] = [100, 400, 2_500, 8_000].map { ["frequency": .double($0), "gain": -3] }
        let set = try await remote(
            "set_output", ["output": 1, "name": "PA", "gain": 0.5, "delay": 12.5, "eq": .array(bands)])
        #expect(set["outputs"].list.first?["name"].text == "PA")
        let setup = Outputs.shared[device.name, 0]
        #expect(setup.level == 0.5 && setup.delay == 12.5 && setup.bands.allSatisfy { $0.gain == -3 && $0.q == 0.7 })
        // the rest is left as it is
        _ = try await remote("set_output", ["output": 1, "muted": true])
        #expect(Outputs.shared[device.name, 0].isMuted && Outputs.shared[device.name, 0].delay == 12.5)
        let wrong: [[String: Value]] = [
            ["output": 2], ["output": 999], ["output": 1, "delay": 1_001], ["output": 1, "alsoPlays": 1],
            ["output": 1, "eq": .array(Array(bands.prefix(2)))],
        ]
        for one in wrong { #expect(await remote.status("set_output", one) == 400) }
        #expect(await remote.status("set_output", ["output": 1], as: .control) == 403)
        #expect(Outputs.shared[device.name, 0].delay == 12.5)
    }
}
