import CommonCrypto
import CryptoKit
import Foundation

/// A password as it's kept: enough to tell if one is right, and not what it is.
public struct Password: Codable, Equatable, Sendable {
    private let salt: Data
    private let hash: Data

    public init(_ text: String) {
        var numbers = SystemRandomNumberGenerator()
        salt = Data((0..<16).map { _ in UInt8.random(in: 0...255, using: &numbers) })
        hash = Self.hash(text, salt)
    }

    /// Slow on purpose, so not for the main thread.
    public func matches(_ text: String) -> Bool { Self.isSame(Self.hash(text, salt), hash) }

    /// Takes as long whichever part is wrong.
    static func isSame(_ a: Data, _ b: Data) -> Bool {
        a.count == b.count && zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func hash(_ text: String, _ salt: Data) -> Data {
        var key = [UInt8](repeating: 0, count: 32)
        let text = Array(text.precomposedStringWithCanonicalMapping.utf8CString)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), text, text.count - 1, Array(salt), salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 200_000, &key, key.count)
        precondition(status == kCCSuccess)
        return Data(key)
    }
}

/// Checks passwords, no faster than one a second until it's the right one.
public actor PasswordCheck {
    private let password: Password
    /// The right one, once it's been given: only a hash, and only in memory.
    private var known: Data?
    private var next = ContinuousClock.now

    public init(_ password: Password) { self.password = password }

    public func matches(_ text: String) async throws(WebProblem) -> Bool {
        let quick = Data(SHA256.hash(data: Data(text.utf8)))
        if let known, Password.isSame(quick, known) { return true }
        let now = ContinuousClock.now
        let turn = max(now, next)
        guard turn - now < .seconds(5) else { throw WebProblem(429, "Too many passwords have been tried. Wait a bit.") }
        next = turn + .seconds(1)
        try? await Task.sleep(until: turn)
        guard password.matches(text) else { return false }
        known = quick
        return true
    }
}

extension WebRequest {
    /// As curl's -u gives it, whatever the name, or on its own as a bearer
    /// token.
    public var password: String? {
        guard let words = headers["authorization"]?.split(separator: " ", maxSplits: 1), words.count == 2 else {
            return nil
        }
        switch words[0].lowercased() {
        case "bearer": return String(words[1])
        case "basic":
            guard let data = Data(base64Encoded: String(words[1])), let text = String(data: data, encoding: .utf8),
                let colon = text.firstIndex(of: ":")
            else { return nil }
            return String(text[text.index(after: colon)...])
        default: return nil
        }
    }
}
