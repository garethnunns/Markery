import Foundation
import Testing

@testable import Markery

private func folder() throws -> URL {
    let folder = URL.temporaryDirectory.appending(path: "reports-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

/// Made up, laid out as macOS's are.
private let crash = """
    {"app_name":"Markery","app_version":"0.3.0","name":"Markery"}
    {"procPath":"/Users/someone/Markery.app","exception":{"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},
    "termination":{"indicator":"Trace/BPT trap: 5"},"asi":{"libswiftCore.dylib":["/Users/someone/A Show.markery"]},
    "faultingThread":1,"threads":[{"frames":[]},{"queue":"com.apple.main-thread","frames":[
    {"imageOffset":1200,"imageIndex":0,"symbol":"Document.edit(_:_:)"},{"imageOffset":8,"imageIndex":1}]}],
    "usedImages":[{"name":"Markery","uuid":"abc","path":"/Users/someone/Markery.app"},{"name":"AppKit"}]}
    """

@MainActor @Test func aCrashIsNoticedOnce() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let defaults = try #require(UserDefaults(suiteName: "crash-\(UUID())"))
    try crash.write(to: folder.appending(path: "Markery-2026-01-01-120000.ips"), atomically: true, encoding: .utf8)
    #expect(CrashReport.new(in: folder, defaults) == nil, "not from before it first ran")
    defaults.set(Date.now.addingTimeInterval(-60), forKey: "crashesSeen")
    let new = try #require(CrashReport.new(in: folder, defaults))
    #expect(CrashReport.new(in: folder, defaults) == nil)

    let summary = try #require(new.summary)
    #expect(summary.title == "Closed unexpectedly (EXC_BREAKPOINT)")
    #expect(
        summary.text == """
            Markery 0.3.0
            EXC_BREAKPOINT, SIGTRAP, Trace/BPT trap: 5
            Build abc
            Thread 1 com.apple.main-thread
            0 Markery +1200 Document.edit(_:_:)
            1 AppKit +8 
            """)
    #expect(!summary.text.contains("someone") && !summary.text.contains("Show"))
    #expect(LogFile.text(crashes: folder).contains("# Markery-2026-01-01-120000.ips"))

    try "half".write(to: new.file, atomically: true, encoding: .utf8)
    #expect(new.summary == nil)
}

@Test func reportsSayWhatTheyreAbout() throws {
    var report = Report()
    #expect(!report.canSend && report.system.hasPrefix("macOS "))
    report.title = "It stopped"
    #expect(report.canSend)
    let sent = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: String])
    #expect(sent.keys.sorted() == ["crash", "details", "kind", "name", "system", "title", "version"])
    #expect(sent["kind"] == "bug")
}

@Test(arguments: [true, false]) func aCrashOpensItAgain(crashes: Bool) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let opened = folder.appending(path: "opened").path
    let pipe = try Reopening.watch(folder, then: ["/usr/bin/touch", opened])
    if crashes { try Data().write(to: folder.appending(path: "Markery-1.ips")) }
    try await Task.sleep(for: .seconds(1))
    #expect(!FileManager.default.fileExists(atPath: opened), "not while it's still open")
    try pipe.fileHandleForWriting.close()
    for _ in 0..<(crashes ? 100 : 20) where !FileManager.default.fileExists(atPath: opened) {
        try await Task.sleep(for: .milliseconds(100))
    }
    #expect(FileManager.default.fileExists(atPath: opened) == crashes)
}
