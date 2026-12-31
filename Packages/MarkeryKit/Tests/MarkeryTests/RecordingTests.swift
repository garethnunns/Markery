import Foundation
import Testing

@testable import Markery
@testable import MarkeryEngine
@testable import MarkeryModel

/// A real recording, read where it is and never played. Only counts and times
/// are printed: `RECORDING=<folder> swift test --filter aRealShowIsLinedUp`.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["RECORDING"] != nil))
func aRealShowIsLinedUp() async throws {
    let folder = URL(filePath: ProcessInfo.processInfo.environment["RECORDING"]!)
    // what's still online stays there
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter {
        var info = stat()
        return stat($0.path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) == 0
            && ["wav", "mp4", "mov"].contains($0.pathExtension.lowercased())
    }
    let clock = ContinuousClock()
    var then = clock.now
    func say(_ what: String) {
        print(
            "RECORDING", what,
            "(\((clock.now - then).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))))")
        then = clock.now
    }
    try await withDocument { document, _ in
        document.offer(files)
        try await wait { document.isScanning }
        document.plan?.join()
        let count = document.plan?.tracks[0].stems.count ?? 0
        for index in 0..<count { document.plan?.tracks[0].stems[index].copies = false }
        document.plan?.tracks[0].isShow = true
        let stems = document.plan?.tracks[0].stems ?? []
        say(
            "scanned \(files.count) files: types \(stems.map { $0.stemType ?? "none" }), sides \(stems.map { $0.side?.rawValue ?? "-" }), start '\(document.plan?.tracks[0].start ?? "")'"
        )
        document.performImport()
        try await wait { document.isImporting }
        say("imported, error \(document.error != nil)")
        try await wait { document.isLiningUp || document.transport.isLoading }
        say("lined up, error \(document.error != nil)")
        for stem in document.stems {
            print(
                "RECORDING stem", stem.isTimecode ? "timecode" : "sound", stem.start, stem.end, "peaks",
                document.peaks[stem.source] != nil)
        }
        for stem in document.timecode { await document.readTimecode(of: stem) }
        let runs = document.timecode.compactMap(document.timecodeRuns(of:)).flatMap { $0 }
        say("\(runs.count) runs of timecode")
        for run in runs { print("RECORDING run", run.start.rounded(), (run.end - run.start).rounded(), run.first) }
        let found = await document.findTracks(by: .timecode)
        say("\(found.count) tracks found, \(found.count(where: \.isOn)) on")
        document.splitShow(into: found, named: "Night One", runsOn: 30, takesMarkers: true)
        say(
            "split into \(document.plainTracks.count), \(document.sections.count) sections, error \(document.error != nil)"
        )
    }
}
