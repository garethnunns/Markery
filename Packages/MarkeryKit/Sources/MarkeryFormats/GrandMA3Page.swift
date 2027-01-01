import Foundation
import MarkeryModel

/// A page of executors in grandMA3 that works Markery: its keys and encoders
/// send OSC, and its faders are those of sequences that do nothing else.
extension GrandMA3 {
    public struct Control: Equatable, Sendable {
        public var executor: Int
        /// The macro that gives it its name, or the sequence if it's a fader.
        public var name: String
        /// What its key sends, and its encoder each way.
        public var press: String
        public var left: String?
        public var right: String?
        public var isFader: Bool

        public init(
            _ executor: Int, _ name: String, press: String, left: String? = nil, right: String? = nil,
            isFader: Bool = false
        ) {
            (self.executor, self.name, self.press) = (executor, name, press)
            (self.left, self.right, self.isFader) = (left, right, isFader)
        }
    }

    /// What making the page would do.
    public struct ControlPage: Equatable, Sendable {
        public static let name = "Markery"
        public var number: Int
        public var isNew: Bool
        /// Those that aren't there yet.
        public var new: [Control] = []
        /// What's on it that isn't Markery's. Nothing's done if there's any.
        public var taken: [Int: String] = [:]
    }

    /// The page with `number`, or Markery's if there is one, or else the first
    /// free one after all the others.
    func page(_ controls: [Control], at number: Int?) async throws -> ControlPage {
        let pages: Pages = try await get("pages")
        let own = pages.pages.first { $0.name == ControlPage.name }?.no
        let no = number ?? own ?? (pages.pages.map(\.no).max() ?? 0) + 1
        guard pages.pages.contains(where: { $0.no == no }) else {
            return ControlPage(number: no, isNew: true, new: controls)
        }
        let there: Executors = try await get("pages/\(no)")
        return Self.page(controls, at: no, among: there.executors)
    }

    static func page(_ controls: [Control], at no: Int, among there: [Executors.Executor]) -> ControlPage {
        let names = Dictionary(there.map { ($0.no, $0.object?.name ?? "") }) { first, _ in first }
        var page = ControlPage(number: no, isNew: false)
        page.taken = names.filter { !$0.value.isEmpty && !$0.value.hasPrefix("Markery ") }
        page.new = controls.filter { names[$0.executor] != $0.name }
        return page
    }

    /// `macros` are their numbers, by name. Answers with the sequence of each
    /// fader, by its executor.
    func make(_ page: ControlPage, of controls: [Control], macros: [String: Int]) async throws -> [Int: Int] {
        struct Pool: Decodable {
            struct Sequence: Decodable {
                var no: Int
                var name: String?
            }
            var sequences: [Sequence]
        }
        struct Made: Decodable { var no: Int }
        struct New: Encodable {
            struct Cue: Encodable {
                var number = 1.0
                var name = "Markery"
            }
            var name: String
            var cues = [Cue()]
        }
        if page.isNew { try await run("Store Page \(page.number) \"\(ControlPage.name)\" /NoConfirm") }
        let pool: Pool = try await get("sequences")
        var faders: [Int: Int] = [:]
        for control in controls where control.isFader {
            if let there = pool.sequences.first(where: { $0.name == control.name }) {
                faders[control.executor] = there.no
            } else {
                let made: Made = try await send("POST", "sequences", New(name: control.name))
                faders[control.executor] = made.no
            }
        }
        // grandMA3 can say OK to these and leave some out, until it's asked again
        var left = page.new
        for attempt in 0..<8 where !left.isEmpty {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(500)) }
            for control in left {
                let object =
                    control.isFader
                    ? faders[control.executor].map { "Sequence \($0)" } : macros[control.name].map { "Macro \($0)" }
                guard let object else { continue }
                try await run("Assign \(object) At Page \(page.number).\(control.executor)")
            }
            let there: Executors = try await get("pages/\(page.number)")
            left = Self.page(controls, at: page.number, among: there.executors).new
        }
        guard left.isEmpty else {
            let which = left.map { "\(page.number).\($0.executor)" }.formatted(.list(type: .and))
            throw Failure(errorDescription: "grandMA3 wouldn't put anything on \(which). Try again.")
        }
        for control in page.new {
            var does = Self.own("Key", control.press)
            if let left = control.left { does.merge(Self.own("EncoderLeft", left)) { $1 } }
            if let right = control.right { does.merge(Self.own("EncoderRight", right)) { $1 } }
            let _: Ignored = try await send(
                "PATCH", "show/DataPools/1/Pages/\(page.number)/\(control.executor)", ["properties": does])
        }
        return faders
    }

    /// An executor's key or encoder sends this, rather than working what's on it.
    private static func own(_ part: String, _ address: String) -> [String: String] {
        [
            "\(part)UseCustomCommand": "Yes", "\(part)AddExecutor": "No",
            "\(part)Command": Macro(name: "", address: address).command,
        ]
    }

    /// Which sequence's fader has moved, and to where from 0 to 1, in what a
    /// line that sends says: `/14.14.1.6.2144 FaderMaster 1 45.0`.
    public static func fader(in message: OSC.Message) -> (sequence: Int, travel: Double)? {
        let place = message.address.dropFirst().split(separator: ".")
        guard place.count == 5, place[3] == "6", let sequence = Int(place[4]), message.arguments.count == 3,
            message.arguments[0] == .text("FaderMaster")
        else { return nil }
        switch message.arguments[2] {
        case .float(let value) where value.isFinite: return (sequence, min(1, max(0, Double(value) / 100)))
        case .int(let value): return (sequence, min(1, max(0, Double(value) / 100)))
        default: return nil
        }
    }
}
