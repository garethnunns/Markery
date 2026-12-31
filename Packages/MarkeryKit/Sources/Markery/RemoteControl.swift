import AppKit
import MarkeryModel
import MarkeryRemote
import SwiftUI
import SystemConfiguration

/// How much other programs may do here. Each allows what's before it.
enum RemoteLevel: String, CaseIterable, Comparable, Sendable {
    case off, read, control, change

    static func < (a: RemoteLevel, b: RemoteLevel) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }

    var name: String {
        switch self {
        case .off: "Off"
        case .read: "Read only"
        case .control: "Read and control"
        case .change: "Read, control and make changes"
        }
    }
}

/// Lets other programs work Markery, over HTTP, or MCP for AI assistants. Both
/// have the same commands. What it allows is for this Mac, not the project.
@MainActor @Observable final class RemoteControl {
    static let shared = RemoteControl(.standard)
    nonisolated static let port: UInt16 = 8642
    nonisolated static let version =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"

    /// What programs on this Mac may do.
    var level: RemoteLevel { didSet { keep(level, "remoteControl") } }
    /// What other computers may do, with the password if there is one.
    var network: RemoteLevel { didSet { keep(network, "remoteNetwork") } }
    /// What they may do without it.
    var open: RemoteLevel { didSet { keep(open, "remoteOpen") } }
    private(set) var password: Password?
    private(set) var problem: String?
    @ObservationIgnored var host: RemoteHost? { didSet { start() } }
    @ObservationIgnored private var check: PasswordCheck?
    @ObservationIgnored private var server: WebServer?
    /// Whether the server that's there can be reached from other computers.
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let port: UInt16

    init(_ defaults: UserDefaults, port: UInt16 = RemoteControl.port) {
        (self.defaults, self.port) = (defaults, port)
        // what they were called before
        let old = ["look": "read", "play": "control"]
        let saved = { (key: String) in
            defaults.string(forKey: key).flatMap { RemoteLevel(rawValue: old[$0] ?? $0) }
        }
        level = saved("remoteControl") ?? .off
        network = saved("remoteNetwork") ?? .off
        open = saved("remoteOpen") ?? .control
        password = defaults.data(forKey: "remotePassword").flatMap {
            try? JSONDecoder().decode(Password.self, from: $0)
        }
        check = password.map(PasswordCheck.init)
        // one that can't be read isn't the same as none
        if password == nil, defaults.data(forKey: "remotePassword") != nil { network = .off }
    }

    private func keep(_ level: RemoteLevel, _ key: String) {
        defaults.set(level.rawValue, forKey: key)
        let isWanted = self.level != .off || network != .off
        if isWanted != (server != nil) || isOpen != (network != .off) { start() }
    }

    /// Nil, or nothing, takes it away.
    func setPassword(_ text: String?) {
        password = text.flatMap { $0.isEmpty ? nil : Password($0) }
        check = password.map(PasswordCheck.init)
        defaults.set(password.flatMap { try? JSONEncoder().encode($0) }, forKey: "remotePassword")
    }

    private func start() {
        server?.stop()
        (server, problem) = (nil, nil)
        isOpen = network != .off
        guard level != .off || isOpen, host != nil else { return }
        do {
            server = try WebServer(port: port, isOpen: isOpen) { result in
                guard case .failure = result else { return }
                Task { @MainActor in
                    self.problem = "Port \(self.port) is being used by something else."
                    self.server = nil
                }
            } answer: { request in
                await self.answer(request)
            }
        } catch { problem = error.localizedDescription }
    }

    /// What whoever sent this may do, and whether they'd be allowed more with
    /// the password.
    private func allowed(_ request: WebRequest) async throws(WebProblem) -> (level: RemoteLevel, more: RemoteLevel) {
        if request.isFromHere { return (level, level) }
        guard let check else { return (network, network) }
        if let given = request.password {
            guard try await check.matches(given) else { throw WebProblem(401, "That isn't the password.") }
            return (network, network)
        }
        return (min(open, network), network)
    }

    // MARK: Answering

    func answer(_ request: WebRequest) async -> WebResponse {
        do {
            guard let host else { throw WebProblem(503, "Markery isn't ready.") }
            let (level, more) = try await allowed(request)
            if level == .off, more > .off { throw WebProblem(401, "It needs the password.") }
            if request.path == "/mcp" {
                return try await Assistant(host: host, allowed: level, isFromHere: request.isFromHere).answer(request)
            }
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
            if command.level > level, command.level <= more { throw WebProblem(401, "That needs the password.") }
            let call = RemoteCall(host: host, arguments: arguments, isFromHere: request.isFromHere)
            switch try await command.answer(call, allowed: level) {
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
    var isFromHere = true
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
                        "Markery marks up tracks for live shows. Times are in seconds from the start of a track. Markers go in lanes, which all the tracks share. Each call that changes something is one step to undo.",
                ])
        case "ping": return try reply(id, [:])
        case "tools/list":
            // only what's allowed, so nothing's offered that would be refused
            let tools = RemoteCommand.all.filter { $0.level <= allowed && (isFromHere || !$0.isOnlyFromHere) }.map {
                command -> Value in
                [
                    "name": .string(command.name), "description": .string(command.about),
                    "inputSchema": RemoteCommand.Parameter.schema(command.parameters),
                    "annotations": [
                        "readOnlyHint": .bool(command.level == .read),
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
                let answer = try await command.answer(
                    RemoteCall(host: host, arguments: arguments, isFromHere: isFromHere), allowed: allowed)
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

/// What other computers may do, and their password.
struct NetworkSettings: View {
    @Bindable var remote = RemoteControl.shared
    @State private var typed = ""

    var body: some View {
        Section {
            Picker("Other computers can", selection: $remote.network) {
                ForEach(RemoteLevel.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            if remote.network != .off {
                LabeledContent("Address") {
                    Text(verbatim: "http://\(Self.name):\(RemoteControl.port)/api/v1").textSelection(.enabled)
                }
                if remote.password == nil {
                    HStack {
                        SecureField("Password", text: $typed, prompt: Text("Optional")).onSubmit(set)
                        Button("Set", action: set).disabled(typed.isEmpty)
                    }
                } else {
                    LabeledContent("Password") {
                        Text("Set")
                        Button("Remove") { remote.setPassword(nil) }
                    }
                    Picker("Without it they can", selection: open) {
                        Text("Do nothing").tag(RemoteLevel.off)
                        ForEach([RemoteLevel.read, .control].filter { $0 <= remote.network }, id: \.self) {
                            Text($0.name).tag($0)
                        }
                    }
                }
            }
        } footer: {
            if remote.network != .off {
                Text(
                    remote.password == nil
                        ? "Anyone on the same network can do this."
                        : "The password isn't hidden from others on the network, so don't use one you use elsewhere."
                )
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// What's chosen, or as much of it as they could do with the password.
    private var open: Binding<RemoteLevel> {
        Binding(get: { min(remote.open, remote.network, .control) }, set: { remote.open = $0 })
    }

    private func set() {
        if !typed.isEmpty { remote.setPassword(typed) }
        typed = ""
    }

    /// What this Mac is called on its network.
    private static var name: String {
        (SCDynamicStoreCopyLocalHostName(nil) as String?).map { "\($0).local" } ?? "localhost"
    }
}

/// Light or dark, remote control, and how lyrics are found.
struct GeneralSettings: View {
    @Bindable var remote = RemoteControl.shared
    @Bindable var looks = Looks.shared
    @State private var hasCopied = false
    @State private var language = Document.lyricLanguage.identifier
    private let command = "claude mcp add --transport http markery http://localhost:\(RemoteControl.port)/mcp"

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $looks.chosen) {
                    ForEach(Look.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            OtherMusicSettings()
            UpdateSettings()
            Section {
                Picker("Programs on this Mac can", selection: $remote.level) {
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
                    "For programs on this Mac over HTTP, and AI assistants over MCP."
                )
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            NetworkSettings()
            if !LyricFinders.shared.choices.isEmpty {
                Section {
                    LyricFinderRows()
                    LyricLanguageRows(language: $language, transcriber: LyricFinders.shared.transcriber)
                        .onChange(of: language) { Document.lyricLanguage = Locale(identifier: language) }
                } header: {
                    Text("Lyrics")
                } footer: {
                    Text("Download what you need before you're somewhere without internet.")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .formStyle(.grouped).frame(width: 480).fixedSize(horizontal: false, vertical: true)
    }
}
