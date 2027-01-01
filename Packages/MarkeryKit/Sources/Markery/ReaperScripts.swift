import AppKit
import MarkeryFormats

/// Has Reaper run a script, by opening it as a document would be.
enum ReaperScripts {
    /// The Reaper that's open, or the one that's asked for.
    static func run(in app: URL? = nil, _ script: (String) -> String) async throws -> Data {
        let app =
            app ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.cockos.reaper").first?.bundleURL
        guard let app else {
            throw Reaper.Failure("Reaper isn't open. Open the project you want to sync with, then try again.")
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "Markery \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (file, answer) = (folder.appending(path: "Sync with Markery.lua"), folder.appending(path: "answer.json"))
        try Data(script(answer.path).utf8).write(to: file)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: configuration)
        for _ in 0..<200 {
            if let data = try? Data(contentsOf: answer) { return data }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Reaper.Failure("Reaper hasn't answered. If it's asking something in a window, answer that and try again.")
    }
}
