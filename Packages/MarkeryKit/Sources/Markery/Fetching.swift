import Foundation
import MarkeryModel
import Synchronization

/// A file to fetch, and how to know it's the right one.
struct Fetch {
    var source: URL
    var sha256: String

    struct Damaged: Error {}

    /// Puts it at `place`, in place of what's there, if it's the right one.
    /// `progress` is told how much of it has arrived, from 0 to 1.
    func keep(at place: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let (file, response) = try await URLSession.shared.download(from: source, delegate: Progress(progress))
        defer { try? FileManager.default.removeItem(at: file) }
        if let response = response as? HTTPURLResponse, response.statusCode != 200 {
            throw URLError(.badServerResponse)
        }
        let sha256 = sha256
        try await Task.detached {
            guard try ProjectFile.fingerprint(of: file) == sha256 else { throw Damaged() }
            try FileManager.default.createDirectory(
                at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: place)
            try FileManager.default.moveItem(at: file, to: place)
        }.value
    }

    static func say(_ error: any Error) -> String {
        switch error {
        case is Damaged: "What arrived isn't right, so it wasn't kept. Try again."
        case let error as URLError where error.code == .notConnectedToInternet: "This Mac isn't online."
        default: "It couldn't be downloaded: \(error.localizedDescription)"
        }
    }

    private final class Progress: NSObject, URLSessionTaskDelegate, Sendable {
        private let watching = Mutex<NSKeyValueObservation?>(nil)
        private let tell: @Sendable (Double) -> Void
        init(_ tell: @escaping @Sendable (Double) -> Void) { self.tell = tell }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            let watch = task.progress.observe(\.fractionCompleted) { [tell] progress, _ in
                tell(progress.fractionCompleted)
            }
            watching.withLock { $0 = watch }
        }
    }
}
