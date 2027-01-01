import Foundation
import MarkeryEngine
import Testing

@testable import Markery
@testable import MarkeryFormats
@testable import MarkeryModel

private let address = ProcessInfo.processInfo.environment["MASON"]

/// Makes the page in grandMA3, works it, hears it, and takes it away again.
@Test(.enabled(if: address != nil)) func theConsolePageWorksInGrandMA3() async throws {
    let desk = try GrandMA3(address: address!)
    struct Lines: Decodable {
        struct Line: Decodable {
            var no: Int
            var name: String?
        }
        var lines: [Line]
    }
    struct Pool: Decodable {
        struct Sequence: Decodable {
            var no: Int
            var name: String?
        }
        var sequences: [Sequence]
    }
    func ours() async throws -> [Int] {
        let pool: Pool = try await desk.get("sequences")
        return pool.sequences.filter { $0.name?.hasPrefix("Markery ") == true }.map(\.no)
    }
    let (page, first) = (9_343, 9_300)
    let pages: GrandMA3.Pages = try await desk.get("pages")
    let before: Lines = try await desk.get("inout/osc")
    try #require(
        try await ours().isEmpty && !pages.pages.contains { $0.no == page || $0.name == "Markery" }
            && !before.lines.contains { $0.name == "Markery" }, "there's a real one here")

    let heard = Heard()
    let receiver = ControlReceiver { message, _ in heard.add(message) }
    var settings = ControlReceiver.Settings()
    (settings.osc, settings.port) = (.thisMac, 18_645)
    receiver.use(settings)
    try #require(receiver.problem == nil)

    let macros = DeskPage.macros
    let to = GrandMA3.Destination(host: "127.0.0.1", port: 18_645)
    func plan() async throws -> GrandMA3.MacroPlan {
        try await desk.plan(macros, from: first, to: to, controls: DeskPage.controls, page: page)
    }
    var failure: (any Error)?
    do {
        let made = try await plan()
        #expect(made.page?.isNew == true && made.taken.isEmpty)
        let faders = try await desk.send(made, controls: DeskPage.controls)
        #expect(faders.keys.sorted() == Array(201...215))
        let again = try await plan()
        #expect(again.isDone, "and again does nothing")
        for executor in [102, 201, 301] {
            let _: GrandMA3.Ignored = try await desk.send(
                "POST", "pages/\(page)/executors/\(executor)/press", GrandMA3.Nothing?.none)
        }
        let _: GrandMA3.Ignored = try await desk.send(
            "POST", "sequences/\(faders[203]!)/fader", ["value": 40])
        try await Task.sleep(for: .seconds(1.5))
        let messages = heard.all
        #expect(messages.filter { $0.address == "/markery/toggle" }.count == 2)
        #expect(messages.contains { $0.address == "/markery/volume/mute" })
        let moved = messages.compactMap(GrandMA3.fader)
        #expect(moved.contains { $0.sequence == faders[203] && abs($0.travel - 0.4) < 0.001 })
    } catch { failure = error }

    func delete(_ path: String) async {
        let _: GrandMA3.Ignored? = try? await desk.send("DELETE", path, GrandMA3.Nothing?.none)
    }
    await delete("show/DataPools/1/Pages/\(page)")
    for no in try await ours().sorted(by: >) { await delete("show/DataPools/1/Sequences/\(no)") }
    for no in macros.indices.reversed() { await delete("show/DataPools/1/Macros/\(first + no)") }
    let after: Lines = try await desk.get("inout/osc")
    for line in after.lines where line.name == "Markery" { await delete("inout/osc/\(line.no)") }
    if let failure { throw failure }
}

private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [OSC.Message] = []
    var all: [OSC.Message] { lock.withLock { messages } }
    func add(_ message: ControlReceiver.Message) {
        if case .osc(let message) = message { lock.withLock { messages.append(message) } }
    }
}
