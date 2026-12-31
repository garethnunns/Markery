import Foundation
import MarkeryRemote
import Testing

@testable import Markery

/// This Mac's own address on a network, which what comes from isn't taken for
/// this Mac. Nil if it's on none.
private func ownAddress() -> String? {
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0 else { return nil }
    defer { freeifaddrs(first) }
    for here in sequence(first: first, next: { $0?.pointee.ifa_next }) {
        guard let one = here?.pointee, let address = one.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
            Int32(one.ifa_flags) & IFF_LOOPBACK == 0, Int32(one.ifa_flags) & IFF_UP != 0
        else { continue }
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let size = socklen_t(address.pointee.sa_len)
        if getnameinfo(address, size, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
            return name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        }
    }
    return nil
}

private func request(_ headers: String = "", _ method: String = "GET", _ path: String = "/api/v1") throws -> WebRequest
{
    let text = "\(method) \(path) HTTP/1.1\nHost: 192.168.1.5:8642\n\(headers)\n".replacing("\n", with: "\r\n")
    return try #require(try WebRequest(Data(text.utf8)))
}

@Test func onlyAddressesNobodyElseCouldOwnAreAnswered() throws {
    func status(_ host: String, here: Bool = false) throws -> Int? {
        var read = try #require(try WebRequest(Data("GET / HTTP/1.1\r\nHost: \(host)\r\n\r\n".utf8)))
        read.isFromHere = here
        do { try read.check() } catch { return error.status }
        return nil
    }
    for host in ["192.168.1.5:8642", "stage.local", "stage.local:8642", "stage", "[fe80::1]:8642"] {
        #expect(try status(host) == nil, "\(host)")
    }
    for host in ["example.com", "192.168.1.5.example.com", "local.example.com:8642", ""] {
        #expect(try status(host) == 403, "\(host)")
    }
    #expect(try status("localhost", here: true) == nil)
    #expect(try status("stage.local", here: true) == 403)
}

@Test func passwordsAreReadAndChecked() async throws {
    #expect(try request().password == nil)
    #expect(try request("Authorization: Bearer opening night\n").password == "opening night")
    let basic = Data("anyone:a:b".utf8).base64EncodedString()
    #expect(try request("Authorization: Basic \(basic)\n").password == "a:b")
    #expect(try request("Authorization: Basic !!\n").password == nil)

    let password = Password("Où")
    #expect(password.matches("Où") && password.matches("Ou\u{300}") && !password.matches("Ou") && !password.matches(""))
    #expect(password != Password("Où"), "the same one isn't kept the same way twice")
    let kept = try JSONEncoder().encode(password)
    #expect(try JSONDecoder().decode(Password.self, from: kept) == password)

    let check = PasswordCheck(password)
    let began = ContinuousClock.now
    #expect(try await !check.matches("a"))
    #expect(try await check.matches("Où"))
    #expect(ContinuousClock.now - began > .seconds(0.9), "guesses are a second apart")
    let known = ContinuousClock.now
    for _ in 0..<50 { #expect(try await check.matches("Où")) }
    #expect(ContinuousClock.now - known < .seconds(0.5), "the right one isn't kept waiting")
    // and any number at once don't pile up
    let refused = await withTaskGroup(of: Bool.self) { group in
        for guess in 0..<20 {
            group.addTask { do { return try await check.matches("\(guess)") } catch { return true } }
        }
        return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
    }
    #expect(refused >= 13)
}

@MainActor @Test func otherComputersDoWhatTheyAreAllowed() async throws {
    let name = "markery-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    try await withDocument { document, _ in
        let remote = RemoteControl(defaults, port: .random(in: 20_000...40_000))
        remote.host = RemoteHost(
            documents: { [document] }, front: { document }, window: { _ in nil }, open: { _ in nil }, menu: { nil })
        @MainActor func status(
            _ method: String, _ path: String, _ password: String? = nil, here: Bool = false
        ) async -> Int {
            var asked = try! request(password.map { "Authorization: Bearer \($0)\n" } ?? "", method, "/api/v1\(path)")
            asked.isFromHere = here
            return await remote.answer(asked).status
        }
        // 409 and 400 are from somebody who's allowed: there's no track, and nothing was sent
        remote.level = .change
        #expect(await status("GET", "/") == 403, "off for others to start with")
        #expect(await status("GET", "/", here: true) == 200)

        remote.network = .control
        #expect(await status("GET", "/") == 200)
        #expect(await status("POST", "/playback") == 409)
        #expect(await status("POST", "/undo") == 403)

        // playing is open, and changes need the password
        remote.network = .change
        remote.setPassword("opening night")
        #expect(await status("POST", "/playback") == 409)
        #expect(await status("POST", "/undo") == 401)
        #expect(await status("POST", "/undo", "opening night") == 409)
        #expect(await status("GET", "/", "wrong") == 401, "a wrong one isn't the same as none")
        #expect(await status("POST", "/undo", here: true) == 409, "not on this Mac")
        #expect(await status("POST", "/import", "opening night") == 403, "files are only this Mac's")
        #expect(await status("POST", "/import", here: true) == 400)
        remote.open = .off
        #expect(await status("GET", "/") == 401)

        // all of it is remembered, but not what the password is
        let again = RemoteControl(defaults)
        #expect(again.network == .change && again.open == .off && again.password == remote.password)
        let kept = defaults.persistentDomain(forName: name).map { "\($0)" } ?? ""
        #expect(!kept.isEmpty && !kept.contains("opening night"))
        defaults.set(Data([1]), forKey: "remotePassword")
        #expect(RemoteControl(defaults).network == .off, "one that can't be read lets nobody in")
        remote.setPassword("")
        #expect(remote.password == nil && defaults.data(forKey: "remotePassword") == nil)
        remote.network = .off
        #expect(await status("GET", "/") == 403)
        remote.level = .off
    }
}

/// Over a real connection, there and back through this Mac's own address.
@MainActor @Test func itIsReachedFromTheNetworkOnlyWhenOpen() async throws {
    guard let address = ownAddress() else { return }
    for isOpen in [false, true] {
        let (ports, port) = AsyncStream<UInt16>.makeStream()
        let server = try WebServer(port: 0, isOpen: isOpen) {
            if case .success(let found) = $0 { port.yield(found) }
        } answer: {
            WebResponse(status: $0.isFromHere ? 200 : 401, body: Data("{}".utf8))
        }
        defer { server.stop() }
        var found: UInt16 = 0
        for await port in ports {
            found = port
            break
        }
        @MainActor func ask(_ host: String) async throws -> HTTPURLResponse? {
            var asked = URLRequest(url: try #require(URL(string: "http://\(host):\(found)/")))
            asked.timeoutInterval = 5
            return try await URLSession.shared.data(for: asked).1 as? HTTPURLResponse
        }
        #expect(try await ask("127.0.0.1")?.statusCode == 200)
        if isOpen {
            let answer = try await ask(address)
            #expect(answer?.statusCode == 401, "it isn't taken for this Mac")
            #expect(answer?.value(forHTTPHeaderField: "WWW-Authenticate") == "Basic realm=\"Markery\"")
        } else {
            await #expect(throws: URLError.self) { try await ask(address) }
        }
    }
}
