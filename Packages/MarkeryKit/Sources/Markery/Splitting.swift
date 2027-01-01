import MarkeryEngine
import MarkeryModel
import MarkeryStems
import SwiftUI

typealias SplitPart = MarkeryStems.Stem

extension SplitPart {
    static let drumParts: [SplitPart] = [.drums, .kick, .snare, .hats, .toms, .percussion]
    /// What was chosen last time, or the usual ones.
    static var last: Set<SplitPart> {
        let last = UserDefaults.standard.stringArray(forKey: "splitInto") ?? []
        return last.isEmpty ? usual : Set(last.compactMap(SplitPart.init))
    }
    static let voices: [SplitPart] = [.vocals, .leadVocal, .backingVocal]
    /// All but the ones that are part of another, or made up of others.
    static let usual = Set(allCases).subtracting([.drums, .piano, .leadVocal, .backingVocal])

    var name: String {
        switch self {
        case .drums: "Drums"
        case .kick: "Kick"
        case .snare: "Snare"
        case .hats: "Hihat"
        case .toms: "Toms"
        case .percussion: "Percussion"
        case .bass: "Bass"
        case .guitar: "Guitar"
        case .piano: "Piano"
        case .keys: "Keys"
        case .synth: "Synth"
        case .vocals: "Vocals"
        case .leadVocal: "Lead Vocal"
        case .backingVocal: "Backing Vocals"
        case .other: "Other"
        }
    }

    /// The id of the stem type it goes in as, if there's one.
    var type: String? {
        switch self {
        case .hats: "hihat"
        case .piano, .keys: "keys"
        case .vocals, .leadVocal: "vocals"
        case .backingVocal: "backing-vocals"
        case .other: nil
        default: rawValue
        }
    }
}

/// A stem being split into the ones inside it, then what came of it until
/// that's added or left. It carries on if another track is chosen.
@MainActor @Observable final class Splitting {
    struct Part: Identifiable {
        let part: SplitPart
        let file: MediaFile
        /// Makes up for its peaks having been brought down.
        let gain: Double
        /// The track hasn't really got one.
        let isEmpty: Bool
        var id: String { part.rawValue }
    }

    let track: String
    let stem: Document.Stem
    fileprivate(set) var progress = 0.0
    fileprivate(set) var parts: [Part]?
    var chosen: Set<String> = []
    /// Whether the new ones are heard and the one they came from muted, or the
    /// other way round.
    var playsNew = false
    /// Asked for with an import, so what's found is added without asking.
    let isAutomatic: Bool
    fileprivate(set) var problem: String?
    fileprivate let folder: URL
    @ObservationIgnored fileprivate var work: Task<Void, Never>?

    fileprivate init(_ stem: Document.Stem, of track: String, isAutomatic: Bool) {
        (self.stem, self.track, self.isAutomatic) = (stem, track, isAutomatic)
        folder = FileManager.default.temporaryDirectory.appending(path: "Markery stems \(UUID().uuidString)")
    }
}

extension Document {
    /// Writes a file for each part of a track into a folder.
    typealias Splitter =
        @Sendable (URL, [SplitPart], URL, @escaping @Sendable (Double) -> Void) async throws
        -> [SplitStem]

    /// The models that do it: in the app, or where `MARKERY_STEMS` says when
    /// it's run without one.
    nonisolated static let splitModels: URL? = {
        let named = ProcessInfo.processInfo.environment["MARKERY_STEMS"].map { URL(filePath: $0) }
        guard let folder = named ?? Bundle.main.resourceURL?.appending(path: "Stems") else { return nil }
        let trunk = folder.appending(path: "Trunk.mlmodelc").path
        return FileManager.default.fileExists(atPath: trunk) ? folder : nil
    }()

    nonisolated static let modelSplitter: Splitter? = {
        guard let models = splitModels else { return nil }
        return { track, parts, folder, progress in
            let splitter = try await MarkeryStems.Splitter(models: models, stems: parts)
            return try await splitter.split(track, into: folder, progress: progress)
        }
    }()

    func canSplit(_ stem: Stem) -> Bool {
        splitter != nil && canEdit && !isImporting && splitting == nil && stem.url != nil && !stem.isTimecode
    }

    /// The music without the voice, for a track that has one beside all of it.
    func instrumental(for stem: Stem) -> Stem? {
        guard stem.isMain else { return nil }
        return stems.first {
            $0.id != stem.id && $0.url != nil && !$0.isTimecode
                && (StemType.isInstrumental($0.name) || StemType.isInstrumental($0.media?[.name] ?? ""))
        }
    }

    func canTakeVocals(from stem: Stem) -> Bool {
        canEdit && !isImporting && splitting == nil && stem.url != nil && instrumental(for: stem) != nil
    }

    /// Takes the instrumental away from all of it, and offers what's left as a
    /// split does.
    func takeVocals(from stem: Stem) {
        guard canTakeVocals(from: stem), let track, let song = stem.part, let music = instrumental(for: stem)?.part
        else { return }
        split(stem, into: [.vocals], of: track, isAutomatic: false) { _, _, folder, progress in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "vocal.wav")
            let loudest = try Vocal.write(song, without: music, to: file, progress: progress)
            return [SplitStem(stem: .vocals, file: file, loudest: loudest)]
        }
    }

    /// The one the menu means: the one that's chosen, or the only one that
    /// could be a whole track.
    var stemToSplit: Stem? {
        let chosen = stems.filter { chosenStems.contains($0.id) }
        let whole = stems.filter(\.isMain)
        let stem = chosen.isEmpty ? (whole.count == 1 ? whole[0] : stems.count == 1 ? stems[0] : nil) : chosen[0]
        return chosen.count < 2 ? stem.flatMap { canSplit($0) ? $0 : nil } : nil
    }

    /// Starts on the next that's waiting, if nothing else is being split.
    func splitNext() {
        guard splitting == nil, !isImporting else { return }
        while !splitQueue.isEmpty {
            let id = splitQueue.removeFirst()
            guard let track = project[id]?[.track].flatMap({ project[$0] }), !track.isRemoved,
                let stem = stems(of: track).first(where: { $0.id == id }), canSplit(stem), let splitter
            else { continue }
            return split(stem, into: SplitPart.last, of: track, isAutomatic: true, with: splitter)
        }
    }

    func split(_ stem: Stem, into parts: Set<SplitPart>) {
        guard canSplit(stem), let track, let splitter else { return }
        split(stem, into: parts, of: track, isAutomatic: false, with: splitter)
    }

    private func split(
        _ stem: Stem, into parts: Set<SplitPart>, of track: Item, isAutomatic: Bool, with splitter: @escaping Splitter
    ) {
        guard let source = stem.part, !parts.isEmpty else { return }
        let splitting = Splitting(stem, of: track.id, isAutomatic: isAutomatic)
        self.splitting = splitting
        let folder = splitting.folder
        let name = source.url.lastPathComponent
        let title = ((stem.media?[.name] ?? stem.name) as NSString).deletingPathExtension
            .replacing("/", with: "-").replacing(":", with: "-")
        let wanted = SplitPart.allCases.filter(parts.contains)
        let isWhole = !stem.isPart && stem.channels == nil && !source.isMono && source.side == nil
        let progress = { @MainActor @Sendable (done: Double) in splitting.progress = max(splitting.progress, done) }
        splitting.work = Task {
            let work = Task.detached(priority: .userInitiated) { () -> Result<[Splitting.Part], Error> in
                do {
                    // a part of a longer file is made a file of its own first
                    var whole = source.url
                    if !isWhole {
                        whole = folder.appending(path: "part.wav")
                        try source.write(to: whole)
                    }
                    // the last of it is for making the files, which takes a few seconds
                    let share = 0.95
                    let made = try await splitter(whole, wanted, folder) { done in
                        Task { await progress(done * share) }
                    }
                    if !isWhole { try? FileManager.default.removeItem(at: whole) }
                    let found = try await Self.finish(made, called: title, in: folder) { done in
                        Task { await progress(share + done * (1 - share)) }
                    }
                    return .success(found)
                } catch { return .failure(error) }
            }
            let result = await work.cancellable()
            guard self.splitting === splitting, !Task.isCancelled else {
                return Self.clear(folder)
            }
            switch result {
            case .success(let found):
                splitting.parts = found
                splitting.chosen = Set(found.filter { !$0.isEmpty }.map(\.id))
                guard splitting.isAutomatic else { return }
                if splitting.chosen.isEmpty { return cancelSplitting() }
                // an import has the project to itself until it's done
                while isImporting { try? await Task.sleep(for: .milliseconds(100)) }
                if self.splitting === splitting { addSplit() }
            case .failure(let error):
                Self.clear(folder)
                splitting.problem =
                    switch error {
                    case SplitError.noSound: "There's no sound in \(name)."
                    case is Vocal.DoesNotMatch: "The instrumental isn't of the same mix as \(name)."
                    default: "\(name) couldn't be split."
                    }
            }
        }
    }

    /// Makes each stem the file that's kept, a few at once.
    nonisolated static func finish(
        _ made: [SplitStem], called title: String, in folder: URL, progress: @Sendable (Double) -> Void
    ) async throws -> [Splitting.Part] {
        try await withThrowingTaskGroup(of: (Int, Splitting.Part).self) { group in
            var found: [(Int, Splitting.Part)] = []
            func next() async throws {
                guard let one = try await group.next() else { return }
                found.append(one)
                progress(Double(found.count) / Double(made.count))
            }
            for (place, stem) in made.enumerated() {
                if place >= 4 { try await next() }
                group.addTask {
                    let to = folder.appending(path: "\(title) - \(stem.stem.name).flac")
                    let gain = try Flac.write(stem.file, to: to)
                    try FileManager.default.removeItem(at: stem.file)
                    guard let file = await MediaScan([to]).files.first else { throw ProjectError.mediaIsMissing }
                    return (place, Splitting.Part(part: stem.stem, file: file, gain: gain, isEmpty: stem.isEmpty))
                }
            }
            while found.count < made.count { try await next() }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private nonisolated static func clear(_ folder: URL) { try? FileManager.default.removeItem(at: folder) }

    func cancelSplitting() {
        guard let splitting else { return }
        splitting.work?.cancel()
        // one that's still being written to clears up after itself
        if splitting.parts != nil { Self.clear(splitting.folder) }
        self.splitting = nil
        splitNext()
        transcribeNext()
    }

    /// This one and those waiting.
    func cancelAllSplitting() {
        splitQueue = []
        cancelSplitting()
    }

    /// Adds the ones that are chosen to the track they came from.
    func addSplit() {
        guard let splitting, let parts = splitting.parts, !isImporting else { return }
        returnToNow()
        let source = splitting.stem
        let chosen = parts.filter { splitting.chosen.contains($0.id) }
        guard !chosen.isEmpty else { return }
        // It's as it is now: its level could have been changed since.
        let was = project[source.id].flatMap { $0.isRemoved ? nil : $0 }
        let trim = project[splitting.track].flatMap { track in
            self.stems(of: track).first { $0.id == source.id }?.clip?[.trim]
        }
        let stems = chosen.map { part in
            var stem = ImportPlan.Stem(
                file: part.file, name: part.part.name, stemType: part.part.type, copies: true,
                gain: (was?[.gain] ?? 1) * part.gain, isMuted: !splitting.playsNew, output: was?[.output])
            stem.trim = trim
            return stem
        }
        var track = ImportPlan.Track(existing: splitting.track, stems: stems)
        track.into = project[splitting.track].map(version(of:))
        if splitting.playsNew, let was { track.mutes = [was.id] }
        perform(ImportPlan(tracks: [track], label: "Split \(source.name)")) { [self] edit in
            // left there to try again if it couldn't be added
            if edit != nil { cancelSplitting() }
        }
    }
}

// MARK: On screen

/// Which stems to split one into.
struct SplitSheet: View {
    let document: Document
    let stem: Document.Stem
    @Environment(\.dismiss) private var dismiss
    @State private var parts = SplitPart.last

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Split \(stem.name) into Stems").font(.title2.bold())
            HStack(alignment: .top, spacing: 28) {
                column("Drums", SplitPart.drumParts) { $0 == .drums ? "All together" : $0.name }
                column("Instruments", [.bass, .guitar, .keys, .piano, .synth], \.name)
                column("Vocals", SplitPart.voices) { $0 == .vocals ? "All together" : $0.name }
            }
            Toggle(isOn: isOn(.other)) {
                Text("Other")
                Text("What's left of the song without the ones you choose")
            }
            Text("It's done on this Mac, and you can carry on working while it is.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Reset") { parts = SplitPart.usual }.disabled(parts == SplitPart.usual)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Split") {
                    UserDefaults.standard.set(parts.map(\.rawValue).sorted(), forKey: "splitInto")
                    document.split(stem, into: parts)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(parts.subtracting([.other]).isEmpty)
            }
        }
        .padding(20).frame(width: 480)
    }

    private func column(
        _ title: String, _ all: [SplitPart], _ name: @escaping (SplitPart) -> String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ForEach(all, id: \.self) { part in
                Toggle(name(part), isOn: isOn(part))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func isOn(_ part: SplitPart) -> Binding<Bool> {
        Binding(
            get: { parts.contains(part) },
            set: { isOn in if isOn { parts.insert(part) } else { parts.remove(part) } })
    }
}

/// How a split is getting on, then what's been found, to add or leave.
struct SplittingBar: View {
    let document: Document
    @Bindable var splitting: Splitting
    @State private var showsParts = false

    var body: some View {
        HStack(spacing: 12) {
            if let problem = splitting.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
            } else if let parts = splitting.parts {
                found(parts)
            } else {
                // The models take a while to load, and can't say how long.
                if splitting.progress > 0 {
                    Text("Splitting \(splitting.stem.name)\(waiting)").foregroundStyle(.secondary)
                    ProgressView(value: splitting.progress).frame(maxWidth: 260)
                    Text(splitting.progress.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    Text("Getting ready to split \(splitting.stem.name)\(waiting)").foregroundStyle(.secondary)
                    ProgressView().progressViewStyle(.linear).frame(maxWidth: 260)
                }
            }
            Spacer(minLength: 8)
            // no key for it: Escape could lose what took a few minutes
            if splitting.problem == nil, !document.splitQueue.isEmpty {
                Button("Cancel All") { document.cancelAllSplitting() }.disabled(document.isImporting)
            }
            Button(splitting.problem == nil ? "Cancel" : "Close", role: .cancel) { document.cancelSplitting() }
                .disabled(document.isImporting)
            if splitting.parts != nil {
                Button("Add \(splitting.chosen.count)") { document.addSplit() }
                    .buttonStyle(.borderedProminent).monospacedDigit()
                    .disabled(splitting.chosen.isEmpty || document.isImporting)
            }
        }
        .controlSize(.small).lineLimit(1).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12).frame(height: FindingBar.height).background(.bar)
    }

    private var waiting: String { document.splitQueue.isEmpty ? "" : ", then \(document.splitQueue.count) more" }

    @ViewBuilder private func found(_ parts: [Splitting.Part]) -> some View {
        let empty = parts.filter(\.isEmpty)
        let inTrack =
            document.track?.id == splitting.track ? "" : " in \(document.project[splitting.track]?[.name] ?? "")"
        Text("\(splitting.stem.name)\(inTrack)").fontWeight(.semibold)
        Button(parts.count - empty.count == 1 ? "1 stem found" : "\(parts.count - empty.count) stems found") {
            showsParts = true
        }
        .popover(isPresented: $showsParts, arrowEdge: .top) { list(parts) }
        .help("Choose which to add")
        Picker("Play", selection: $splitting.playsNew) {
            Text(splitting.stem.name).tag(false)
            Text("The New Stems").tag(true)
        }
        .fixedSize().help("The others are added muted, or the original is")
        if !empty.isEmpty {
            Text("No \(empty.map(\.part.name).formatted(.list(type: .or)))").foregroundStyle(.secondary)
                .truncationMode(.tail)
        }
    }

    private func list(_ parts: [Splitting.Part]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(parts) { part in
                Toggle(
                    isOn: Binding<Bool>(
                        get: { splitting.chosen.contains(part.id) },
                        set: { isOn in
                            if isOn { splitting.chosen.insert(part.id) } else { splitting.chosen.remove(part.id) }
                        })
                ) {
                    Text(part.part.name) + Text(part.isEmpty ? "  nothing found" : "").foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
    }
}
