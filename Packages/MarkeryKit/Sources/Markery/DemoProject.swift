import AppKit
import SwiftUI

/// The demo project, which is too big to come with the app or with its updates.
@MainActor @Observable final class DemoProject {
    /// One for each format of the project file. `theDemoIsMade` makes it.
    static let published = Fetch(
        source: URL(string: "https://github.com/garethnunns/markery/releases/download/demo-2/Markery.Demo.zip")!,
        sha256: "c22348ddc242508bd9e95897501eddcd6926ee32300b56b1e06068a5093d0069")

    /// How much of it has arrived.
    private(set) var fetched = 0.0

    private struct Failed: Error {}

    /// Puts a new copy of it at `place`, where there's nothing yet.
    func put(at place: URL, from fetch: Fetch = published) async throws {
        let files = FileManager.default
        // on the same disk, so that it's there all at once or not at all
        let folder = try files.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: place, create: true)
        defer { try? files.removeItem(at: folder) }
        let zip = folder.appending(path: "demo.zip")
        try await fetch.keep(at: zip) { done in Task { @MainActor in self.fetched = done } }
        try Task.checkCancellation()
        let out = folder.appending(path: "out")
        try await Task.detached {
            let ditto = Process()
            ditto.executableURL = URL(filePath: "/usr/bin/ditto")
            ditto.arguments = ["-x", "-k", zip.path, out.path]
            try ditto.run()
            ditto.waitUntilExit()
            guard ditto.terminationStatus == 0 else { throw Failed() }
        }.value
        guard
            let project = try files.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "markery" })
        else { throw Failed() }
        try files.moveItem(at: project, to: place)
    }
}

/// While it arrives.
struct DemoProjectView: View {
    let demo: DemoProject
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProgressView(value: demo.fetched) { Text("Downloading the demo project") }
            Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20).frame(width: 340)
    }
}
