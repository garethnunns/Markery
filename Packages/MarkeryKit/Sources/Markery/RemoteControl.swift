import AppKit
import MarkeryModel
import MarkeryRemote
import SwiftUI

/// How much other programs may do here. Each allows what's before it.
enum RemoteLevel: String, CaseIterable, Comparable, Sendable {
    case off, look, play, change

    static func < (a: RemoteLevel, b: RemoteLevel) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }

    var name: String {
        switch self {
        case .off: "Off"
        case .look: "Look only"
        case .play: "Look and play"
        case .change: "Look, play and make changes"
        }
    }
}

/// Lets other programs on this Mac work Markery, over HTTP, or MCP for AI
/// assistants. Both have the same commands.
@MainActor @Observable final class RemoteControl {
    static let shared = RemoteControl()
    nonisolated static let port: UInt16 = 8642
    nonisolated static let version =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"

    /// It's for this Mac, not the project.
    var level = UserDefaults.standard.string(forKey: "remoteControl").flatMap(RemoteLevel.init) ?? .off {
        didSet {
            UserDefaults.standard.set(level.rawValue, forKey: "remoteControl")
            if (level == .off) != (server == nil) { start() }
        }
    }
    private(set) var problem: String?
    @ObservationIgnored var host: RemoteHost? { didSet { start() } }
    @ObservationIgnored private var server: WebServer?

    private func start() {
        server?.stop()
        (server, problem) = (nil, nil)
        guard level != .off, host != nil else { return }
        do {
            server = try WebServer(port: Self.port) { result in
                guard case .failure = result else { return }
                Task { @MainActor in
                    self.problem = "Port \(Self.port) is being used by something else."
                    self.server = nil
                }
            } answer: { request in
                await self.answer(request)
            }
        } catch { problem = error.localizedDescription }
    }

    // MARK: Answering

    func answer(_ request: WebRequest) async -> WebResponse {
        do {
            guard let host else { throw WebProblem(503, "Markery isn't ready.") }
            if request.path == "/mcp" { return try await Assistant(host: host, allowed: level).answer(request) }
            let path = request.path == "/" ? "/api/v1" : request.path
            guard path == "/api/v1" || path.hasPrefix("/api/v1/") else {
                throw WebProblem(404, "Everything is under /api/v1.")
            }
            let rest = String(path.dropFirst("/api/v1".count))
            let there = RemoteCommand.all.compactMap { command in command.match(rest).map { (command, $0) } }
            guard !there.isEmpty else { throw WebProblem(404, "There's nothing at \(path).") }
            guard let (command, places) = there.first(where: { $0.0.method == request.method }) else {
                throw WebProblem(405, "\(path) takes \(there.map(\.0.method).formatted(.list(type: .or))).")
            }
            var arguments = request.query.mapValues(Value.string)
            if !request.body.isEmpty {
                guard case .object(let body)? = Value(data: request.body) else {
                    throw WebProblem(400, "That isn't a JSON object.")
                }
                arguments.merge(body) { _, body in body }
            }
            arguments.merge(places) { _, place in place }
            switch try await command.answer(RemoteCall(host: host, arguments: arguments), allowed: level) {
            case .value(let value): return WebResponse(body: try value.data())
            case .picture(let data): return WebResponse(type: "image/png", body: data)
            }
        } catch let problem as WebProblem { return WebResponse(problem) } catch {
            return WebResponse(WebProblem(500, Document.say(error)))
        }
    }
}

/// The Model Context Protocol, over HTTP with nothing kept between requests.
@MainActor struct Assistant {
    let host: RemoteHost
    let allowed: RemoteLevel
    private static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    func answer(_ request: WebRequest) async throws -> WebResponse {
        guard request.method == "POST" else { throw WebProblem(405, "/mcp takes POST.") }
        guard case .object(let message)? = Value(data: request.body), case .string(let method)? = message["method"]
        else {
            return try reply(nil, error: -32600, "That isn't a request.")
        }
        // one with no id only tells us something
        guard let id = message["id"], id != .null else { return WebResponse(status: 202, body: Data()) }
        var given: [String: Value] = [:]
        if case .object(let parameters)? = message["params"] { given = parameters }
        switch method {
        case "initialize":
            var version = Self.versions[0]
            if case .string(let wanted)? = given["protocolVersion"], Self.versions.contains(wanted) { version = wanted }
            return try reply(
                id,
                [
                    "protocolVersion": .string(version), "capabilities": ["tools": [:]],
                    "serverInfo": ["name": "Markery", "version": .string(RemoteControl.version)],
                    "instructions":
                        "Markery marks up songs for live shows. Times are in seconds from the start of a song. Markers go in lanes, which all the songs share. Each call that changes something is one step to undo.",
                ])
        case "ping": return try reply(id, [:])
        case "tools/list":
            // only what's allowed, so nothing's offered that would be refused
            let tools = RemoteCommand.all.filter { $0.level <= allowed }.map { command -> Value in
                [
                    "name": .string(command.name), "description": .string(command.about),
                    "inputSchema": RemoteCommand.Parameter.schema(command.parameters),
                    "annotations": [
                        "readOnlyHint": .bool(command.level == .look),
                        "destructiveHint": .bool(command.method == "DELETE"), "openWorldHint": false,
                    ],
                ]
            }
            return try reply(id, ["tools": .array(tools)])
        case "tools/call":
            guard case .string(let name)? = given["name"],
                let command = RemoteCommand.all.first(where: { $0.name == name })
            else { return try reply(id, error: -32602, "There's no tool of that name.") }
            var arguments: [String: Value] = [:]
            if case .object(let sent)? = given["arguments"] { arguments = sent }
            do {
                let answer = try await command.answer(RemoteCall(host: host, arguments: arguments), allowed: allowed)
                let content: Value =
                    switch answer {
                    case .value(let value):
                        ["type": "text", "text": .string(String(decoding: try value.data(), as: UTF8.self))]
                    case .picture(let data):
                        ["type": "image", "data": .string(data.base64EncodedString()), "mimeType": "image/png"]
                    }
                return try reply(id, ["content": [content]])
            } catch {
                let problem = (error as? WebProblem)?.message ?? Document.say(error)
                return try reply(id, ["content": [["type": "text", "text": .string(problem)]], "isError": true])
            }
        default: return try reply(id, error: -32601, "Markery doesn't do \(method).")
        }
    }

    private func reply(_ id: Value, _ result: Value) throws -> WebResponse {
        WebResponse(body: try Value.object(["jsonrpc": "2.0", "id": id, "result": result]).data())
    }

    private func reply(_ id: Value?, error code: Int, _ message: String) throws -> WebResponse {
        let error: Value = ["code": code.field, "message": .string(message)]
        return WebResponse(
            status: id == nil ? 400 : 200,
            body: try Value.object(["jsonrpc": "2.0", "id": id ?? .null, "error": error]).data())
    }
}

/// Remote control, and how lyrics are found.
struct GeneralSettings: View {
    @Bindable var remote = RemoteControl.shared
    @State private var hasCopied = false
    @State private var language = Document.lyricLanguage.identifier
    private let command = "claude mcp add --transport http markery http://localhost:\(RemoteControl.port)/mcp"

    var body: some View {
        Form {
            Section {
                Picker("Other programs can", selection: $remote.level) {
                    ForEach(RemoteLevel.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                if let problem = remote.problem { Label(problem, systemImage: "exclamationmark.triangle") }
                if remote.level != .off {
                    LabeledContent("Address") {
                        Text(verbatim: "http://localhost:\(RemoteControl.port)/api/v1").textSelection(.enabled)
                    }
                    LabeledContent("For Claude Code") {
                        Button(hasCopied ? "Copied" : "Copy Command") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(command, forType: .string)
                            hasCopied = true
                        }
                        .help(command)
                    }
                }
            } header: {
                Text("Remote Control")
            } footer: {
                Text(
                    "Programs on this Mac can use Markery over HTTP, and AI assistants over MCP. Other computers can't."
                )
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            if !LyricFinders.shared.choices.isEmpty {
                Section {
                    LyricFinderRows()
                    LyricLanguageRows(language: $language, transcriber: LyricFinders.shared.transcriber)
                        .onChange(of: language) { Document.lyricLanguage = Locale(identifier: language) }
                } header: {
                    Text("Lyrics")
                } footer: {
                    Text("Fetch what you need before you're somewhere without internet.")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .formStyle(.grouped).frame(width: 480).fixedSize(horizontal: false, vertical: true)
    }
}
