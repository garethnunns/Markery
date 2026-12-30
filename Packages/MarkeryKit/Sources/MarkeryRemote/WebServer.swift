import Foundation
import Network

public struct WebRequest: Sendable {
    public var method: String
    /// Without what's after the ?.
    public var path: String
    public var query: [String: String]
    /// By their names in lower case.
    public var headers: [String: String]
    public var body: Data
    /// It's from a program on this Mac.
    public var isFromHere = false

    static let most = 8 << 20

    /// Nil until all of it has arrived.
    public init?(_ data: Data) throws(WebProblem) {
        guard let end = data.firstRange(of: Data("\r\n\r\n".utf8)) else {
            if data.count > 64 << 10 { throw WebProblem(431, "The headers are too long.") }
            return nil
        }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1."),
            let parts = URLComponents(string: String(first[1])), parts.path.hasPrefix("/")
        else { throw WebProblem(400, "That isn't a request.") }
        (method, path) = (String(first[0]), parts.path)
        query = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { _, last in last }
        headers = Dictionary(
            lines.dropFirst().compactMap { line in
                guard let colon = line.firstIndex(of: ":") else { return nil }
                return (
                    line[..<colon].lowercased(),
                    line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                )
            }
        ) { first, _ in first }
        guard headers["transfer-encoding"] == nil else { throw WebProblem(411, "Say how long it is.") }
        let length = headers["content-length"].map { Int($0) ?? -1 } ?? 0
        guard length >= 0 else { throw WebProblem(400, "That isn't a length.") }
        guard length <= Self.most else { throw WebProblem(413, "That's too much at once.") }
        let rest = data[end.upperBound...]
        guard rest.count >= length else { return nil }
        body = Data(rest.prefix(length))
    }

    /// A web page is never answered: one open in a browser could otherwise send
    /// things here without being asked. It can have its own address lead here
    /// too, so a name that anybody could own isn't answered either.
    public func check() throws(WebProblem) {
        var host = (headers["host"] ?? "").lowercased()
        if let port = host.range(of: #":\d+$"#, options: .regularExpression) { host.removeSubrange(port) }
        if isFromHere {
            guard ["localhost", "127.0.0.1"].contains(host) else {
                throw WebProblem(403, "From this Mac, use localhost.")
            }
        } else {
            let isAddress = IPv4Address(host) != nil || (host.hasPrefix("[") && host.hasSuffix("]"))
            guard isAddress || host.hasSuffix(".local") || (!host.isEmpty && !host.contains(".")) else {
                throw WebProblem(403, "Use this Mac's address, or its name ending in .local.")
            }
        }
        guard headers["origin"] == nil, headers["sec-fetch-site"].map({ $0 == "none" }) ?? true else {
            throw WebProblem(403, "Web pages aren't answered.")
        }
        if !body.isEmpty, headers["content-type"]?.lowercased().hasPrefix("application/json") != true {
            throw WebProblem(415, "Send JSON, with a Content-Type of application/json.")
        }
    }
}

public struct WebProblem: Error, Equatable {
    public let status: Int
    public let message: String
    public init(_ status: Int, _ message: String) { (self.status, self.message) = (status, message) }
}

public struct WebResponse: Sendable {
    public var status: Int
    public var type: String
    public var body: Data

    public init(status: Int = 200, type: String = "application/json", body: Data) {
        (self.status, self.type, self.body) = (status, type, body)
    }

    public init(_ problem: WebProblem) {
        let body = try? JSONSerialization.data(
            withJSONObject: ["error": problem.message], options: .withoutEscapingSlashes)
        self.init(status: problem.status, body: body ?? Data())
    }

    var data: Data {
        let reason = HTTPURLResponse.localizedString(forStatusCode: status)
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if !body.isEmpty { head += "Content-Type: \(type)\r\n" }
        if status == 401 { head += "WWW-Authenticate: Basic realm=\"Markery\"\r\n" }
        return Data((head + "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n\r\n").utf8) + body
    }
}

/// Answers HTTP, one request to a connection.
public final class WebServer: Sendable {
    public typealias Answer = @Sendable (WebRequest) async -> WebResponse
    private let listener: NWListener
    private let queue = DispatchQueue(label: "app.markery.web")

    /// `changed` is given the port once it's listening, or why it isn't. With
    /// port 0, the Mac picks one. Only this Mac can reach it, unless it's
    /// `isOpen` to others.
    public init(
        port: UInt16, isOpen: Bool = false, changed: @escaping @Sendable (Result<UInt16, Error>) -> Void,
        answer: @escaping Answer
    ) throws {
        let settings = NWParameters.tcp
        let place = NWEndpoint.Port(rawValue: port) ?? .any
        settings.allowLocalEndpointReuse = true
        if isOpen {
            listener = try NWListener(using: settings, on: place)
        } else {
            settings.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: place)
            listener = try NWListener(using: settings)
        }
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready: changed(.success(listener?.port?.rawValue ?? port))
            case .failed(let error), .waiting(let error): changed(.failure(error))
            default: break
            }
        }
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            // one that says nothing isn't kept waiting for
            queue.asyncAfter(deadline: .now() + 120) { connection.cancel() }
            Self.read(connection, Data(), answer)
        }
        listener.start(queue: queue)
    }

    deinit { listener.cancel() }

    public func stop() { listener.cancel() }

    private static func read(_ connection: NWConnection, _ data: Data, _ answer: @escaping Answer) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { new, _, isLast, error in
            let data = data + (new ?? Data())
            do {
                guard var request = try WebRequest(data) else {
                    if isLast || error != nil { return connection.cancel() }
                    return read(connection, data, answer)
                }
                request.isFromHere = isHere(connection.endpoint)
                try request.check()
                Task { [request] in send(await answer(request), on: connection) }
            } catch let problem as WebProblem { send(WebResponse(problem), on: connection) } catch {
                connection.cancel()
            }
        }
    }

    private static func isHere(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        return switch host {
        case .ipv4(let address): address.isLoopback
        case .ipv6(let address): address.isLoopback || address.asIPv4?.isLoopback == true
        default: false
        }
    }

    private static func send(_ response: WebResponse, on connection: NWConnection) {
        connection.send(
            content: response.data, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }
}
