import Foundation
import MarkeryAnalysis
import MarkeryEngine
import MarkeryModel

/// What to do with hits that splitting a song left in the other stems.
enum MissedHitsUse {
    case none, markers
    /// Their sound is moved to the stem as well.
    case sound
}

extension Document {
    /// The drum it is, if it's one that has been split on its own.
    func drum(in finding: Finding) -> String? {
        finding.isCurve
            ? nil : finding.stem?.type.map(\.id).flatMap { ["kick", "snare", "clap"].contains($0) ? $0 : nil }
    }

    /// The other stems that hits missing from what's being found could be in, if
    /// it's a drum that splitting can lose some of.
    private func others(for finding: Finding) -> [Stem] {
        guard let stem = finding.stem, let type = drum(in: finding) else { return [] }
        // a voice never has them, and only a kick is lost in the lows
        let without = ["vocals", "backing-vocals"] + (type == "kick" ? [] : ["kick", "bass"])
        return heard.filter {
            $0.id != stem.id && !$0.isMain && !$0.isVideo && !StemType.isInstrumental($0.name)
                && !without.contains($0.type?.id ?? "")
        }
    }
    func canFindMissed(_ finding: Finding) -> Bool { !listened(for: finding).isEmpty }

    /// All of those together and its own, or Main if that's all there is.
    private func listened(for finding: Finding) -> [MediaPart] {
        guard let stem = finding.stem, drum(in: finding) != nil else { return [] }
        let others = others(for: finding)
        return (others.isEmpty ? heard.filter(\.isMain) : others + [stem]).compactMap(\.part)
    }

    /// Only what's in a stem with both its sides can be taken out of it.
    func canMoveSound(of finding: Finding) -> Bool {
        let others = others(for: finding)
        return !others.isEmpty && (others + [finding.stem].compactMap(\.self)).allSatisfy { $0.item[.side] == nil }
    }

    /// Looks for hits in the other stems that sound like the ones in this one.
    func findMissed(_ finding: Finding, _ use: MissedHitsUse) {
        finding.missedHits = use
        guard use != .none, finding.missed == nil, !finding.isLookingForMissed else { return }
        let parts = listened(for: finding)
        let hits = own(of: finding)
        finding.isLookingForMissed = true
        finding.looking = Task {
            let work = Task.detached(priority: .userInitiated) { () -> Result<MissedHits, Error> in
                do { return .success(try MissedHits(in: try await Self.sound(parts), like: hits)) } catch {
                    return .failure(error)
                }
            }
            switch await work.cancellable() {
            case .success(let missed): finding.missed = missed
            case .failure: finding.problem = "The other stems couldn't be read."
            }
            finding.isLookingForMissed = false
        }
    }

    /// The hits that the stem does have.
    private func own(of finding: Finding) -> [Double] {
        finding.heard[.all]?.chosen(sensitivity: Finding.usualSensitivity, gap: Finding.same).map(\.time) ?? []
    }

    /// Adds the markers, and new audio for the stem and those its hits were in.
    /// What they played before stays in the project, to undo to.
    func moveSound(of finding: Finding, for track: Item) {
        guard let stem = finding.stem, canMoveSound(of: finding), !isImporting else { return }
        returnToNow()
        let (place, lanes, new) = markers(for: finding, in: track)
        let stems = ([stem] + others(for: finding)).compactMap { stem -> Moving? in
            guard let part = stem.part, let clip = stem.clip else { return nil }
            let name = ((stem.media?[.name] ?? stem.name) as NSString).deletingPathExtension
            return Moving(name: Self.fileName(name), part: part, clip: clip.id, trim: stem.trim)
        }
        let (own, missing) = (own(of: finding), finding.missing.sorted())
        let label = new.isEmpty ? "Move hits to \(stem.name)" : "\(Self.adding(new.count)) and their sound"
        finding.isMoving = true
        let home = MediaTrack(track)
        importing { file, _, _ in
            let folder = FileManager.default.temporaryDirectory.appending(path: "Markery hits \(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var changes = lanes + new
            for (stem, flac, gain) in try await Self.move(missing, like: own, among: stems, in: folder) {
                let media = try file.copyMedia(flac, for: home)
                // it starts where the track does, whatever the one before did
                changes += [
                    media,
                    Change(stem.clip).setting(.media, media.id).setting(.time, Ticks(0)).setting(
                        .trim, stem.trim * gain
                    )
                    .setting(.mediaStart, nil).setting(.length, nil).setting(.fileChannels, nil).setting(.mono, nil),
                ]
            }
            return try file.perform(label, changes)
        } then: { [self] edit in
            finding.isMoving = false
            // left there to try again if it couldn't be done
            guard edit != nil else { return }
            if self.finding === finding { self.finding = nil }
            if !new.isEmpty { choose(new, in: place) }
        }
    }

    struct Moving: Sendable {
        var name: String
        var part: MediaPart
        var clip: String
        var trim: Double
    }

    /// Moves hits into the first of some stems from the rest, and answers the
    /// new file for each that's changed, with how much louder it has to be played.
    nonisolated static func move(
        _ hits: [Double], like own: [Double], among stems: [Moving], in folder: URL
    ) async throws -> [(stem: Moving, file: URL, gain: Double)] {
        let rate = try StemSound.rate(of: stems[0].part.url)
        // Each as it plays, in a file where any sample can be gone to.
        let plain = try await each(stems) { place, stem in
            let file = folder.appending(path: "\(place).wav")
            try stem.part.write(to: file, rate: rate)
            return MediaPart(file)
        }
        let sounds = try plain.map { try StemSound($0, rate: rate) }
        let readers = sounds.map { sound in { try sound.read($0, $1) } }
        let lost = try LostSound(of: readers[0], like: own, rate: Double(rate))
        var taken = [[LostSound.Piece]](repeating: [], count: stems.count - 1)
        for (place, hit) in hits.enumerated() {
            try Task.checkCancellation()
            let next = place + 1 < hits.count ? hits[place + 1] : nil
            for (from, piece) in try lost.pieces(at: hit, until: next, from: Array(readers.dropFirst())).enumerated() {
                taken[from].append(piece)
            }
        }
        // one with next to nothing of them isn't worth a new file
        let sizes = taken.map { $0.reduce(Float(0)) { $0 + $1.size } }
        let all = sizes.reduce(0, +)
        let kept = sizes.indices.filter { sizes[$0] > all / 200 }
        guard !kept.isEmpty else { return [] }
        var extras: [(place: Int, pieces: [MediaPart.Extra])] = [(0, [])]
        for from in kept {
            // trims make up for files that aren't as loud as each other
            let level = Float(stems[from + 1].trim / max(stems[0].trim, 1e-6))
            extras[0].pieces += taken[from].map { ($0.start, $0.times(level)) }
            extras.append((from + 1, taken[from].map { ($0.start, $0.times(-1)) }))
        }
        return try await each(extras) { _, extra in
            let stem = stems[extra.place]
            let whole = folder.appending(path: "\(extra.place) new.wav")
            try plain[extra.place].write(to: whole, adding: extra.pieces)
            let inside = folder.appending(path: "\(extra.place)")
            try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
            let flac = inside.appending(path: "\(stem.name).flac")
            let gain = try Flac.write(whole, to: flac)
            try FileManager.default.removeItem(at: whole)
            return (stem, flac, gain)
        }
    }

    /// Does something with each, a few at once, and answers them in order.
    private nonisolated static func each<One: Sendable, Made: Sendable>(
        _ all: [One], _ work: @escaping @Sendable (Int, One) throws -> Made
    ) async throws -> [Made] {
        try await withThrowingTaskGroup(of: (Int, Made).self) { group in
            var made: [(Int, Made)] = []
            for (place, one) in all.enumerated() {
                if place >= 4, let next = try await group.next() { made.append(next) }
                group.addTask { (place, try work(place, one)) }
            }
            for try await next in group { made.append(next) }
            return made.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
}
