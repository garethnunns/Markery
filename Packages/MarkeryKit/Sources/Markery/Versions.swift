import MarkeryEngine
import MarkeryModel
import SwiftUI

extension Document {
    var versions: [Item] { track.map { project.versions(of: $0.id) } ?? [] }

    /// The one that's playing: the track's own, unless another's being listened
    /// to.
    func version(of track: Item) -> String {
        guard track.id == self.track?.id, let heard = versionHeard, let item = project[heard], item[.track] == track.id,
            !item.isRemoved
        else { return track[.version] ?? "" }
        return heard
    }

    /// Plays another version, from the same place. Nobody else's changes.
    func hear(_ version: Item) {
        guard let track, version[.track] == track.id else { return }
        let now = self.version(of: track)
        guard now != version.id else { return }
        versionBefore = now
        versionHeard = version.id == track[.version] ? nil : version.id
        reloadTrack()
    }

    /// Back to the one heard before this one, or the one that came before it.
    func switchVersion() {
        guard let track else { return }
        let (all, now) = (versions, version(of: track))
        guard let place = all.firstIndex(where: { $0.id == now }), all.count > 1 else { return }
        hear(all.first { $0.id == versionBefore && $0.id != now } ?? all[place > 0 ? place - 1 : 1])
    }

    /// Makes one the track's own, for everybody.
    func use(_ version: Item) {
        guard let track else { return }
        edit("Use version \(version[.name] ?? "")", [Change(track.id).setting(.version, version.id)])
        if versionHeard == version.id { versionHeard = nil }
    }

    func remove(version: Item) {
        guard let changes = project.removing(version: version) else { return }
        edit("Remove version \(version[.name] ?? "")", changes)
    }

    // MARK: Comparing

    /// The clips of a version, by their stems.
    private func clips(in version: String) -> [String: Item] {
        Dictionary(
            project.all(.clip, of: .version, version).compactMap { clip in
                guard let stem = clip[.stem], project[stem]?.isRemoved == false,
                    clip[.media].flatMap({ project[$0] }) != nil
                else { return nil }
                return (stem, clip)
            }
        ) { first, _ in first }
    }

    /// Whether two clips play the same part of the same file.
    private func isSame(_ a: Item, _ b: Item) -> Bool {
        a[.media] == b[.media] && a[.mediaStart] == b[.mediaStart] && a[.time] ?? Ticks(0) == b[.time] ?? Ticks(0)
            && a[.length] == b[.length] && a[.fileChannels] == b[.fileChannels]
            && a[.mono] == b[.mono]
    }

    /// Lists what's different, then listens for where.
    func compare(_ new: Item, with old: Item) {
        let (before, after) = (clips(in: old.id), clips(in: new.id))
        let comparing = Comparing(old: old.id, new: new.id)
        for stem in Set(before.keys).union(after.keys).compactMap({ project[$0] }).sorted(by: .order) {
            let name = stem[.name] ?? "Untitled"
            switch (before[stem.id], after[stem.id]) {
            case (nil, _): comparing.stems.append("\(name) is new")
            case (_, nil): comparing.stems.append("\(name) isn't in it")
            case (let a?, let b?) where !isSame(a, b): comparing.stems.append("\(name) has changed")
            default: break
            }
        }
        self.comparing?.work?.cancel()
        self.comparing = comparing
        guard !comparing.stems.isEmpty else { return }
        let isMusic = { (stem: String) in self.project[stem]?[.stemType] != StemType.timecode.id }
        let wanted = [before, after].map { clips in
            clips.filter { isMusic($0.key) }.values.compactMap { clip in
                clip[.media].flatMap { project[$0] }.map { media in
                    let part = MediaPart(url(of: media) ?? URL(filePath: "/"), clip: clip)
                    return (url: url(of: media), part: part, saved: waveform(of: media, channels: part.channels))
                }
            }
        }
        let saves = canKeep
        comparing.isWorking = true
        comparing.work = Task {
            let work = Task.detached(priority: .userInitiated) { () -> VersionComparison? in
                var peaks: [[Peaks]] = []
                for files in wanted {
                    var read: [Peaks] = []
                    for file in files {
                        let one = try? await Peaks.read(
                            file.url, channels: file.part.channels, saved: file.saved, saves: saves)
                        if let one { read.append(one.of(file.part)) }
                        if Task.isCancelled { return nil }
                    }
                    peaks.append(read)
                }
                return peaks.contains { $0.isEmpty } ? nil : VersionComparison(old: peaks[0], new: peaks[1])
            }
            comparing.found = await work.cancellable()
            comparing.isWorking = false
        }
    }

    /// Takes all that's on the timeline to where the same audio is in the new
    /// version.
    func moveMarkup(by found: VersionComparison) {
        guard let track else { return }
        var changes: [Change] = []
        for kind in [Kind.marker, .section, .tempo, .note, .lyric, .point] {
            for item in project.all(kind, of: .track, track.id) {
                guard let time = item[.time] else { continue }
                let new = Ticks(seconds: found.moved(time.seconds))
                if abs((new - time).seconds) >= 0.002 { changes.append(Change(item.id).setting(.time, new)) }
            }
        }
        for pattern in project.all(.pattern, of: .track, track.id).compactMap(Pattern.init) {
            let new = pattern.moved { Ticks(seconds: found.moved($0.seconds)) }
            if new != pattern { changes.append(new.setting(Change(pattern.id))) }
        }
        guard !changes.isEmpty else { return }
        edit("Move markers to match", changes)
        comparing?.isDone = true
    }
}

/// Two versions being compared.
@MainActor @Observable final class Comparing {
    let old: String
    let new: String
    /// What's different, stem by stem.
    fileprivate(set) var stems: [String] = []
    fileprivate(set) var found: VersionComparison?
    fileprivate(set) var isWorking = false
    /// The markers have been moved.
    fileprivate(set) var isDone = false
    @ObservationIgnored var work: Task<Void, Never>?

    init(old: String, new: String) { (self.old, self.new) = (old, new) }

    /// Where the audio's different, in words.
    static func say(_ piece: VersionComparison.Piece, isFirst: Bool, isOnly: Bool) -> String {
        let from = clock(piece.range.lowerBound)
        guard let shift = piece.shift else {
            return isOnly
                ? "Different all the way through" : "Different from \(from) to \(clock(piece.range.upperBound))"
        }
        let start = isFirst ? "At the start" : "From \(from)"
        guard abs(shift) >= 0.002 else { return "\(start) it's at the same time" }
        let much = abs(shift).formatted(.number.precision(.fractionLength(2...3)))
        return "\(start) it's \(much) s \(shift > 0 ? "later" : "earlier")"
    }
}

/// A track's versions, to listen to and compare.
struct VersionsPanel: View {
    let document: Document
    let add: () -> Void
    @State private var renaming: String?

    var body: some View {
        let versions = document.versions
        let heard = document.track.map(document.version(of:)) ?? ""
        VStack(spacing: 0) {
            List {
                Section {
                    ForEach(versions.reversed()) { row($0, isHeard: $0.id == heard) }
                }
                if versions.count > 1, let new = versions.first(where: { $0.id == heard }) {
                    comparison(of: new, in: versions)
                }
            }
            Divider()
            HStack {
                Button("Add Version…", action: add).disabled(!document.canEdit || document.isImporting)
                Spacer()
                Button("Switch") { document.switchVersion() }.disabled(versions.count < 2)
                    .help("Play the one before, from the same place", as: #selector(ProjectWindow.switchVersion(_:)))
            }
            .controlSize(.small).padding(8)
        }
    }

    private func row(_ version: Item, isHeard: Bool) -> some View {
        let isUsed = document.track?[.version] == version.id
        return HStack {
            Button {
                document.hear(version)
            } label: {
                Image(systemName: isHeard ? "speaker.wave.2.fill" : "speaker")
                    .foregroundStyle(isHeard ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)).frame(width: 22)
            }
            .buttonStyle(.plain).help("Listen to this one").accessibilityLabel("Listen to \(version[.name] ?? "")")
            .accessibilityAddTraits(isHeard ? .isSelected : [])
            VStack(alignment: .leading, spacing: 2) {
                Name(
                    text: version[.name] ?? "Untitled",
                    isEditing: Binding(get: { renaming == version.id }, set: { renaming = $0 ? version.id : nil })
                ) { document.rename(version, to: $0) }
                .disabled(!document.canEdit)
                if let added = version.added {
                    Text(added.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let show = document.project.show(of: version.id)?.show {
                Button("Show in \(show[.name] ?? "Show")", systemImage: "film.stack") {
                    document.hear(version)
                    document.goBetweenShowAndTrack()
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Go to \(show[.name] ?? "the show")")
            }
            if isUsed {
                Text("In use").font(.caption).foregroundStyle(.secondary)
            } else {
                Button("Use") { document.use(version) }.controlSize(.small).disabled(!document.canEdit)
                    .help("Make this the track's audio, for everyone")
            }
        }
        .contextMenu {
            Button("Rename") { renaming = version.id }.disabled(!document.canEdit)
            Button("Remove Version", role: .destructive) { document.remove(version: version) }
                .disabled(!document.canEdit || isUsed)
        }
    }

    @ViewBuilder private func comparison(of new: Item, in versions: [Item]) -> some View {
        let others = versions.filter { $0.id != new.id }
        let place = versions.firstIndex { $0.id == new.id } ?? 0
        let comparing = document.comparing.flatMap { $0.new == new.id ? $0 : nil }
        // the one before it, until another's chosen
        let old = others.first { $0.id == comparing?.old } ?? (place > 0 ? versions[place - 1] : others[0])
        Section {
            Picker(
                "Compared with",
                selection: Binding(
                    get: { old.id },
                    set: { id in
                        if let other = others.first(where: { $0.id == id }) { document.compare(new, with: other) }
                    })
            ) { ForEach(others) { Text($0[.name] ?? "Untitled").tag($0.id) } }
            .task(id: "\(new.id) \(old.id)") { if comparing == nil { document.compare(new, with: old) } }
            if let comparing {
                if comparing.stems.isEmpty { Text("The same audio").foregroundStyle(.secondary) }
                ForEach(comparing.stems, id: \.self) { Text($0) }
                if comparing.isWorking {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Listening for where it's different…").foregroundStyle(.secondary)
                    }
                }
                if let found = comparing.found { differences(found, comparing) }
            }
        }
    }

    @ViewBuilder private func differences(_ found: VersionComparison, _ comparing: Comparing) -> some View {
        if found.isSame {
            Text("It's in the same place all the way through").foregroundStyle(.secondary)
        } else {
            // with nothing moved, only what's different is worth saying
            let told = found.pieces.enumerated().filter { found.isMoved || $0.element.shift == nil }
            ForEach(Array(told), id: \.offset) { place, piece in
                Button {
                    document.transport.seek(to: piece.range.lowerBound)
                } label: {
                    Text(Comparing.say(piece, isFirst: place == 0, isOnly: found.pieces.count == 1))
                }
                .buttonStyle(.link).help("Go there")
            }
            if found.isMoved {
                Button("Move Markers to Match") { document.moveMarkup(by: found) }
                    .disabled(!document.canEdit || comparing.isDone)
                    .help("Sections, tempos, notes and lyrics too")
            }
        }
    }
}
