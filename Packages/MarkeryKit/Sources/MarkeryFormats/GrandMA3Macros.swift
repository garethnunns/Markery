import Foundation
import MarkeryModel

/// Macros in grandMA3 that work Markery by OSC, also added through MAson.
extension GrandMA3 {
    public struct Macro: Equatable, Sendable {
        public var name: String
        /// What it sends: /markery/play.
        public var address: String

        public init(name: String, address: String) { (self.name, self.address) = (name, address) }

        /// By the line's name, as its number can be another tomorrow. grandMA3
        /// sends nothing at all without a value.
        var command: String { "SendOSC \"\(GrandMA3.lineName)\" \"\(address),i,1\"" }
    }

    /// Where the OSC goes.
    public struct Destination: Equatable, Sendable {
        public var host: String
        public var port: Int

        public init(host: String, port: Int) { (self.host, self.port) = (host, port) }
    }

    /// What adding them would do, looked up before it's done.
    public struct MacroPlan: Equatable, Sendable {
        public enum Line: Equatable, Sendable {
            case leave, add
            case change(Int)
            case isThere
        }

        public var show: String?
        public var start: Int
        public var new: [Int: Macro] = [:]
        /// Markery's own that aren't as they should be.
        public var old: [Int: Macro] = [:]
        /// Numbers with somebody else's macros at them. Nothing's done if
        /// there are any.
        public var taken: [Int: String] = [:]
        public var line = Line.leave
        public var destination: Destination?
        public var turnsOnOutput = false
        /// grandMA3 sends no OSC while its own network has no link.
        public var hasNoNetwork = false
        public var page: ControlPage?
        /// Where each macro is, or will be.
        public var numbers: [String: Int] = [:]

        public var isDone: Bool {
            new.isEmpty && old.isEmpty && !turnsOnOutput && (line == .leave || line == .isThere)
                && page?.new.isEmpty != false
        }
    }

    /// A macro that's there already.
    struct Existing: Equatable {
        var name: String
        var commands: [String]

        /// One of Markery's, whatever it has been renamed.
        var isOurs: Bool { commands.count == 1 && commands[0].contains("\"/markery/") }
    }

    static let lineName = "Markery"

    /// `there` is all of the pool. With no start it's where Markery's already
    /// are, or the first gap they all fit in.
    static func plan(_ macros: [Macro], from start: Int?, there: [Int: Existing]) -> MacroPlan {
        let first = macros.first.flatMap { macro in
            there.filter { $0.value.commands == [macro.command] }.keys.min()
        }
        func fits(_ start: Int) -> Bool {
            !macros.indices.contains { there[start + $0].map { !$0.isOurs } ?? false }
        }
        var gap = 1
        while !macros.indices.allSatisfy({ there[gap + $0] == nil }) { gap += 1 }
        var plan = MacroPlan(start: start ?? first.flatMap { fits($0) ? $0 : nil } ?? gap)
        for (place, macro) in macros.enumerated() {
            let no = plan.start + place
            plan.numbers[macro.name] = no
            guard let old = there[no] else {
                plan.new[no] = macro
                continue
            }
            if !old.isOurs {
                plan.taken[no] = old.name
            } else if old.commands != [macro.command] {
                plan.old[no] = macro
            }
        }
        return plan
    }

    /// With no destination, the OSC line is left to whoever's at the console.
    /// `controls` go on a page, if there are any.
    public func plan(
        _ macros: [Macro], from start: Int?, to destination: Destination?, controls: [Control] = [],
        page number: Int? = nil
    ) async throws -> MacroPlan {
        async let info = about()
        let pool: MacroPool = try await get("macros")
        var there: [Int: Existing] = [:]
        for macro in pool.macros {
            // Only one with a single line can be Markery's.
            var commands: [String] = []
            if macro.lineCount == 1 {
                let whole: OneMacro = try await get("macros/\(macro.no)")
                commands = whole.lines.map { $0.command ?? "" }
            }
            there[macro.no] = Existing(name: macro.name ?? "", commands: commands)
        }
        var plan = Self.plan(macros, from: start, there: there)
        plan.show = try await info.show
        if !controls.isEmpty { plan.page = try await page(controls, at: number) }
        if let destination {
            plan.destination = destination
            let osc: OSCSettings = try await get("inout/osc")
            plan.turnsOnOutput = osc.enableOutput == false
            if let line = osc.lines.first(where: { $0.name == Self.lineName }) {
                let isRight =
                    line.destinationIp == destination.host && line.port == destination.port
                    && line.sendCommand == true && (controls.isEmpty || line.send == true)
                plan.line = isRight ? .isThere : .change(line.no)
            } else {
                plan.line = .add
            }
        }
        let network: Network? = try? await get("network")
        plan.hasNoNetwork = network?.ip == "No Cable"
        return plan
    }

    /// Does what a plan says. Answers with the sequence of each of the page's
    /// faders, by its executor.
    @discardableResult public func send(_ plan: MacroPlan, controls: [Control] = []) async throws -> [Int: Int] {
        guard plan.taken.isEmpty, plan.page?.taken.isEmpty != false else { return [:] }
        for (no, macro) in plan.new.sorted(by: { $0.key < $1.key }) {
            let _: Ignored = try await send(
                "POST", "macros", NewMacro(no: no, name: macro.name, lines: [.init(command: macro.command)]))
        }
        for (no, macro) in plan.old.sorted(by: { $0.key < $1.key }) {
            // changed rather than made again, so it keeps how it looks
            let path = "show/DataPools/1/Macros/\(no)"
            let _: Ignored = try await send("PATCH", path, ["properties": ["Name": macro.name]])
            let _: Ignored = try await send("PATCH", "\(path)/1", ["properties": ["Command": macro.command]])
        }
        if let to = plan.destination {
            // Commands only, unless there's a page: with `send` on, all of the
            // console's faders go too.
            let line = OSCLine(
                name: Self.lineName, destinationIp: to.host, port: to.port, sendCommand: true,
                send: plan.page == nil ? nil : true)
            switch plan.line {
            case .add: let _: Ignored = try await send("POST", "inout/osc", line)
            case .change(let no): let _: Ignored = try await send("PATCH", "inout/osc/\(no)", line)
            case .leave, .isThere: break
            }
        }
        if plan.turnsOnOutput {
            let _: Ignored = try await send("PATCH", "inout/osc", ["enableOutput": true])
        }
        guard let page = plan.page else { return [:] }
        return try await make(page, of: controls, macros: plan.numbers)
    }

    /// This Mac's address as what's at another one sees it, or nil if there's
    /// no way there. Nothing is sent to find out.
    public static func ownAddress(towards address: String) -> String? {
        let host = String(address.trimmingCharacters(in: .whitespaces).prefix { $0 != ":" })
        var hints = addrinfo()
        (hints.ai_family, hints.ai_socktype) = (AF_INET, SOCK_DGRAM)
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "9", &hints, &found) == 0, let to = found?.pointee else { return nil }
        defer { freeaddrinfo(found) }
        let socket = socket(AF_INET, SOCK_DGRAM, 0)
        guard socket >= 0 else { return nil }
        defer { close(socket) }
        guard connect(socket, to.ai_addr, to.ai_addrlen) == 0 else { return nil }
        var own = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isKnown = withUnsafeMutablePointer(to: &own) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket, $0, &size) == 0 }
        }
        guard isKnown else { return nil }
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &own.sin_addr, &text, socklen_t(text.count)) != nil else { return nil }
        return String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    private struct MacroPool: Decodable {
        struct Macro: Decodable {
            var no: Int
            var name: String?
            var lineCount: Int?
        }
        var macros: [Macro]
    }
    private struct OneMacro: Decodable {
        struct Line: Decodable { var command: String? }
        var lines: [Line]
    }
    private struct NewMacro: Encodable {
        struct Line: Encodable { var command: String }
        var no: Int
        var name: String
        var lines: [Line]
    }
    private struct OSCSettings: Decodable {
        struct Line: Decodable {
            var no: Int
            var name: String?
            var destinationIp: String?
            var port: Int?
            var sendCommand: Bool?
            var send: Bool?
        }
        var enableOutput: Bool?
        var lines: [Line]
    }
    private struct OSCLine: Encodable {
        var name: String
        var destinationIp: String
        var port: Int
        var sendCommand: Bool
        var send: Bool?
    }
    private struct Network: Decodable { var ip: String? }
}
