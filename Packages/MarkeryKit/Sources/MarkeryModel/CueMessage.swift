import Foundation

/// What a lane, a marker or a section sends when the playhead reaches it, as
/// it's written in a project: `note 1 60 127`, `osc /cue/{number}/start`.
/// docs/format.md has them all.
public struct CueMessage: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case note, control, program, osc
        /// What a new one starts as.
        public var example: String {
            switch self {
            case .note: "note 1 60 127"
            case .control: "control 1 1 127"
            case .program: "program 1 {number}"
            case .osc: "osc /cue/{number}/start"
            }
        }
        /// What a curve's starts as.
        public var curveExample: String { self == .osc ? "osc /fader/1 {value}" : "control 1 1 {value}" }
    }

    /// Ready to send.
    public enum Ready: Equatable, Sendable {
        /// The channel is from 0 here.
        case note(channel: UInt8, note: UInt8, velocity: UInt8)
        case control(channel: UInt8, controller: UInt8, value: UInt8)
        case program(channel: UInt8, program: UInt8)
        /// A whole OSC packet.
        case osc([UInt8])
    }

    private struct Word: Equatable {
        var text: String
        var isQuoted = false
    }

    public let kind: Kind
    private let words: [Word]

    /// Nil if it isn't one, or never could be sent.
    public init?(_ text: String) {
        guard var words = Self.words(text),
            let kind = words.first.flatMap({ $0.isQuoted ? nil : Kind(rawValue: $0.text) })
        else { return nil }
        words.removeFirst()
        self.kind = kind
        self.words = words
        switch kind {
        case .osc: guard words.first.map({ $0.text.hasPrefix("/") && !$0.isQuoted }) == true else { return nil }
        case .note, .control, .program:
            guard words.count == (kind == .program ? 2 : 3), Int(words[0].text).map((1...16).contains) == true else {
                return nil
            }
        }
        guard ready(number: "1", name: "", value: usesValue ? 1 : nil) != nil else { return nil }
    }

    /// Whether it needs a cue number.
    public var usesNumber: Bool { words.contains { $0.text.contains("{number}") } }

    /// Whether it follows a curve, so it's for a curve lane and no other.
    public var usesValue: Bool { words.contains { $0.text.contains("{value}") } }

    /// Whether a curve can send it.
    public var follows: Bool { ready(number: nil, name: "", value: 1) != nil }

    /// How many steps its `{value}` has, as there's no use sending the same one
    /// again.
    public var steps: Int { kind == .osc ? 1000 : 127 }

    /// Nil if it uses the cue number and there isn't one, or it can't go in it.
    /// `value` is how far up a curve is, from 0 to 1. OSC has it out of 100, and
    /// MIDI out of 127.
    public func ready(number: String?, name: String, value: Double? = nil) -> Ready? {
        if usesNumber, number?.isEmpty != false { return nil }
        // a curve can't be notes, or it would be one after another
        guard usesValue == (value != nil), value == nil || kind == .osc || kind == .control else { return nil }
        let level = value.map { (min(1, max(0, $0)) * Double(steps)).rounded() }
        let shown = level.map { kind == .osc ? "\($0 / 10)" : "\(Int($0))" } ?? ""
        let fill = { (text: String) in
            text.replacingOccurrences(of: "{number}", with: number ?? "").replacingOccurrences(of: "{name}", with: name)
                .replacingOccurrences(of: "{value}", with: shown)
        }
        if kind == .osc {
            // a name can have things in it that an address can't
            let address = words[0].text.split(separator: "/", omittingEmptySubsequences: false).map {
                String(fill(String($0)).map { $0.isASCII && !" #*,/?[]{}".contains($0) ? $0 : "_" })
            }
            return .osc(
                OSC.packet(
                    address.joined(separator: "/"),
                    words.dropFirst().map { word in
                        word.isQuoted || word.text == "{name}" ? .text(fill(word.text)) : OSC.Argument(fill(word.text))
                    }))
        }
        let values = words.map { Int(fill($0.text)) }
        guard let channel = values[0].map({ UInt8($0 - 1) }), !values.contains(nil),
            values.dropFirst().allSatisfy({ (0...127).contains($0!) })
        else { return nil }
        let data = values.dropFirst().map { UInt8($0!) }
        return switch kind {
        case .note: .note(channel: channel, note: data[0], velocity: data[1])
        case .control: .control(channel: channel, controller: data[0], value: data[1])
        case .program: .program(channel: channel, program: data[0])
        case .osc: nil
        }
    }

    /// Split at spaces that aren't in quotes. Nil if a quote isn't closed.
    private static func words(_ text: String) -> [Word]? {
        var words: [Word] = []
        var word: Word?
        var isInside = false
        var isEscaped = false
        for letter in text {
            if isInside {
                if isEscaped || (letter != "\"" && letter != "\\") {
                    word?.text.append(letter)
                    isEscaped = false
                } else if letter == "\\" {
                    isEscaped = true
                } else {
                    isInside = false
                }
            } else if letter == " " {
                if let word { words.append(word) }
                word = nil
            } else if letter == "\"", word == nil {
                word = Word(text: "", isQuoted: true)
                isInside = true
            } else if letter == "\"" || word?.isQuoted == true {
                return nil
            } else {
                word = Word(text: (word?.text ?? "") + String(letter))
            }
        }
        if let word { words.append(word) }
        return isInside ? nil : words
    }
}

/// OSC 1.0's packets.
public enum OSC {
    public enum Argument: Equatable, Sendable {
        case int(Int32)
        case float(Float)
        case text(String)
        case bool(Bool)

        /// A number if it looks like one.
        init(_ text: String) {
            if let whole = Int32(text) {
                self = .int(whole)
            } else if let number = Float(text), number.isFinite {
                self = .float(number)
            } else if text == "true" || text == "false" {
                self = .bool(text == "true")
            } else {
                self = .text(text)
            }
        }
    }

    static func packet(_ address: String, _ arguments: [Argument]) -> [UInt8] {
        var tags = ","
        var data: [UInt8] = []
        for argument in arguments {
            switch argument {
            case .int(let value):
                tags += "i"
                data += bigEndian(UInt32(bitPattern: value))
            case .float(let value):
                tags += "f"
                data += bigEndian(value.bitPattern)
            case .text(let value):
                tags += "s"
                data += padded(value)
            case .bool(let value): tags += value ? "T" : "F"
            }
        }
        return padded(address) + padded(tags) + data
    }

    public struct Message: Equatable, Sendable {
        public var address: String
        public var arguments: [Argument]
    }

    /// All the messages in a packet, or none if any of it isn't right. When a
    /// bundle says to do them isn't followed.
    public static func messages(in packet: [UInt8]) -> [Message] { messages(in: packet[...], depth: 0) ?? [] }

    private static func messages(in packet: ArraySlice<UInt8>, depth: Int) -> [Message]? {
        var rest = packet
        guard let address = text(&rest) else { return nil }
        guard address == "#bundle" else {
            guard address.hasPrefix("/") else { return nil }
            // some very old senders leave the types out
            guard let tags = rest.isEmpty ? "," : text(&rest), tags.hasPrefix(",") else { return nil }
            var arguments: [Argument] = []
            for tag in tags.dropFirst() {
                switch tag {
                case "i":
                    guard let value = number(&rest) else { return nil }
                    arguments.append(.int(Int32(bitPattern: value)))
                case "f":
                    guard let value = number(&rest) else { return nil }
                    arguments.append(.float(Float(bitPattern: value)))
                case "s", "S":
                    guard let value = text(&rest) else { return nil }
                    arguments.append(.text(value))
                case "d":
                    guard let high = number(&rest), let low = number(&rest) else { return nil }
                    arguments.append(.float(Float(Double(bitPattern: UInt64(high) << 32 | UInt64(low)))))
                case "T": arguments.append(.bool(true))
                case "F": arguments.append(.bool(false))
                case "N", "I": break
                default: return nil
                }
            }
            return [Message(address: address, arguments: arguments)]
        }
        guard depth < 4, rest.count >= 8 else { return nil }
        rest = rest.dropFirst(8)
        var found: [Message] = []
        while !rest.isEmpty {
            guard let size = number(&rest).flatMap({ Int(exactly: $0) }), size <= rest.count,
                let inside = messages(in: rest.prefix(size), depth: depth + 1)
            else { return nil }
            found += inside
            rest = rest.dropFirst(size)
        }
        return found
    }

    private static func number(_ rest: inout ArraySlice<UInt8>) -> UInt32? {
        guard rest.count >= 4 else { return nil }
        defer { rest = rest.dropFirst(4) }
        return rest.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func text(_ rest: inout ArraySlice<UInt8>) -> String? {
        guard let end = rest.firstIndex(of: 0) else { return nil }
        let bytes = rest[..<end]
        let size = (bytes.count / 4 + 1) * 4
        guard size <= rest.count else { return nil }
        rest = rest.dropFirst(size)
        return String(bytes: bytes, encoding: .utf8)
    }

    private static func bigEndian(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }

    /// Ended by a zero, and up to a multiple of four bytes with more.
    private static func padded(_ text: String) -> [UInt8] {
        let bytes = Array(text.utf8.filter { $0 != 0 })
        return bytes + Array(repeating: 0, count: 4 - bytes.count % 4)
    }
}
