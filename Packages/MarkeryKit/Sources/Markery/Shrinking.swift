import MarkeryEngine
import MarkeryModel
import SwiftUI

/// A linked video having a smaller copy made, to use instead. It plays from
/// where it is until then.
@MainActor @Observable final class Shrinking {
    let media: String
    let name: String
    fileprivate(set) var progress = 0.0
    fileprivate(set) var problem: String?
    @ObservationIgnored fileprivate var work: Task<Void, Never>?

    fileprivate init(_ media: Item) { (self.media, name) = (media.id, media[.name] ?? "Untitled") }
}

extension Document {
    /// Has smaller copies made, one after another.
    func shrink(_ media: [Item], to size: VideoSize) {
        let waiting = Set(shrinkQueue.map(\.media) + [shrinking?.media].compactMap(\.self))
        shrinkQueue += media.filter { $0.isVideo && !waiting.contains($0.id) }.map { ($0.id, size) }
        shrinkNext()
    }

    private func shrinkNext() {
        guard canEdit, shrinking == nil else { return }
        while !shrinkQueue.isEmpty {
            let (id, size) = shrinkQueue.removeFirst()
            guard let media = project[id], media[.sha256] == nil, let url = url(of: media) else { continue }
            return shrink(media, at: url, to: size)
        }
    }

    private func shrink(_ media: Item, at url: URL, to size: VideoSize) {
        let shrinking = Shrinking(media)
        self.shrinking = shrinking
        let new = FileManager.default.temporaryDirectory.appending(path: "Markery video \(UUID().uuidString).mov")
        let progress = { @MainActor @Sendable (done: Double) in shrinking.progress = max(shrinking.progress, done) }
        shrinking.work = Task {
            defer { try? FileManager.default.removeItem(at: new) }
            let work = Task.detached(priority: .utility) { () -> Result<Bool, Error> in
                do {
                    try await SmallVideo.write(url, to: new, size: size) { done in Task { await progress(done) } }
                    let bytes = try [new, url].map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }
                    return .success(bytes[0] < bytes[1])
                } catch { return .failure(error) }
            }
            let result = await work.cancellable()
            guard self.shrinking === shrinking, !Task.isCancelled else { return }
            guard case .success(let isSmaller) = result else {
                shrinking.problem = "A smaller copy of \(shrinking.name) couldn't be made."
                return
            }
            // an import has the project to itself until it's done
            while isImporting { try? await Task.sleep(for: .milliseconds(100)) }
            guard self.shrinking === shrinking else { return }
            await withCheckedContinuation { done in
                importing(
                    { file, _, _ in
                        // it could have been copied in meanwhile, or changed by somebody else
                        guard let now = file.project[media.id], now[.sha256] == nil, now[.sample] == media[.sample]
                        else { return nil }
                        // one that was small already is taken as it is
                        let change = try isSmaller ? file.swap(now, for: new) : file.collect(now)
                        return try file.perform("Copy \(shrinking.name) at \(size.name)", [change])
                    }, then: { _ in done.resume() })
            }
            if self.shrinking === shrinking { self.shrinking = nil }
            shrinkNext()
        }
    }

    /// This one and those waiting.
    func cancelShrinking() {
        shrinkQueue = []
        shrinking?.work?.cancel()
        shrinking = nil
    }
}

/// How it's getting on.
struct ShrinkingProgress: View {
    let document: Document
    let shrinking: Shrinking

    var body: some View {
        HStack(spacing: 12) {
            if let problem = shrinking.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
            } else {
                let more = document.shrinkQueue.count
                Text("Making a smaller copy of \(shrinking.name)" + (more == 0 ? "" : ", then \(more) more"))
                    .foregroundStyle(.secondary).truncationMode(.middle)
                ProgressView(value: shrinking.progress).frame(maxWidth: 260)
                Text(shrinking.progress.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(shrinking.problem == nil ? "Cancel" : "Close", role: .cancel) { document.cancelShrinking() }
        }
        .lineLimit(1)
    }
}
