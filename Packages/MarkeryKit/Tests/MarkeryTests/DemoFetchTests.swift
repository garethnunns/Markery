import Foundation
import MarkeryModel
import Testing

@testable import Markery

@MainActor @Test func theDemoArrivesWholeOrNotAtAll() async throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appending(path: "markery-\(UUID().uuidString)")
    defer { try? files.removeItem(at: folder) }
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let made = folder.appending(path: "Made.markery")
    _ = try ProjectFile.create(at: made, name: "Made", person: "a", memory: folder.appending(path: "a"))
    let zip = folder.appending(path: "Made.zip")
    let ditto = try Process.run(
        URL(filePath: "/usr/bin/ditto"), arguments: ["-c", "-k", "--keepParent", made.path, zip.path])
    ditto.waitUntilExit()

    let place = folder.appending(path: "Shows/Demo.markery")
    try files.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
    let demo = DemoProject()
    await #expect(throws: Fetch.Damaged.self) {
        try await demo.put(at: place, from: Fetch(source: zip, sha256: "something else"))
    }
    #expect(!files.fileExists(atPath: place.path))

    let right = Fetch(source: zip, sha256: try ProjectFile.fingerprint(of: zip))
    try await demo.put(at: place, from: right)
    let opened = try ProjectFile(opening: place, person: "b", memory: folder.appending(path: "b"))
    #expect(opened.canEdit)
    // what's there already isn't replaced
    await #expect(throws: (any Error).self) { try await demo.put(at: place, from: right) }
    #expect(files.fileExists(atPath: place.path))
}
