import AppKit
import MarkeryEngine
import MarkeryFormats
import MarkeryModel
import UniformTypeIdentifiers

/// Tracks to and from other programs' files.
extension Document {
    static let sheetTypes = ["rpp", "csv", "tsv", "txt"]
    static func isSheet(_ url: URL) -> Bool { sheetTypes.contains(url.pathExtension.lowercased()) }

    /// Reads Reaper projects and tables, then shows what they'd add.
    func offer(sheets urls: [URL], to track: Item?) {
        var sheets: [TrackSheet] = []
        for url in urls {
            do { sheets.append(try read(url)) } catch FormatError.unreadable(let why) {
                error = "\(url.lastPathComponent) couldn't be read. \(why)"
                return
            } catch {
                self.error = "\(url.lastPathComponent) couldn't be read. \(error.localizedDescription)"
                return
            }
        }
        offer(sheets, to: track ?? self.track)
    }

    /// Takes the whole of the project that's open in Reaper.
    func importFromReaper(_ run: Reaper.Run = { try await ReaperScripts.run($0) }) async {
        do {
            let sheet = try await Reaper.whole(run)
            guard !sheet.parts.isEmpty || !sheet.stems.isEmpty else {
                error = "There's nothing to import in the project that's open in Reaper."
                return
            }
            offer([sheet], to: track)
        } catch FormatError.unreadable(let why) {
            error = why
        } catch { self.error = error.localizedDescription }
    }

    private func read(_ url: URL) throws -> TrackSheet {
        let data = try Data(contentsOf: url)
        // Excel still writes them in the Mac's or Windows' old ways.
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else {
            throw FormatError.unreadable("It isn't text.")
        }
        if url.pathExtension.lowercased() == "rpp" { return try TrackSheet(reaper: text, at: url) }
        return try TrackSheet(
            csv: text, name: url.deletingPathExtension().lastPathComponent, rate: frameRate, grid: tempo)
    }

    /// The track that's chosen, to write, with the version that's playing.
    var sheet: TrackSheet? {
        track.map { track in
            TrackSheet(track, version: version(of: track), in: project, length: Ticks(seconds: length)) { media in
                stems.first { $0.media?.id == media.id }?.url
            }
        }
    }

    /// How the track goes to grandMA3, besides what's in the project.
    struct DeskChoices {
        var sections = true
        var lyrics = true
        var styles: [String: GrandMA3.Style] = [:]
        var slot = 1
    }

    /// What's different in grandMA3, and who changed it since the last time.
    func plan(
        for desk: GrandMA3, _ sheet: TrackSheet, _ choices: DeskChoices, since synced: GrandMA3.Synced? = nil
    ) async throws -> GrandMA3.Plan {
        try await desk.plan(
            sheet, sections: choices.sections, lyrics: choices.lyrics, styles: choices.styles, slot: choices.slot,
            since: synced ?? GrandMA3.Synced(text: project[sheet.id]?[.deskSynced]))
    }

    /// Does what was chosen of the differences that were shown, and answers with
    /// what's left. If they aren't the same now, as somebody has changed
    /// something since, it does nothing and answers with those.
    func sync(
        with desk: GrandMA3, _ sheet: TrackSheet, _ choices: DeskChoices, as shown: GrandMA3.Plan,
        _ ways: [String: Difference.Way], progress: @escaping @MainActor (Double) -> Void = { _ in }
    ) async throws -> (GrandMA3.Plan, isDone: Bool) {
        let now = try await plan(for: desk, sheet, choices)
        guard now == shown, let track = project[sheet.id] else { return (now, false) }
        // What's brought is tried on a copy, so that here it's one edit, made
        // once grandMA3 has the rest.
        let brought = GrandMA3.bring(now, ways, into: track.id, in: project)
        let copy = project.with(brought)
        var after = TrackSheet(copy[track.id] ?? track, version: version(of: track), in: copy, length: sheet.length) {
            _ in nil
        }
        after.desk = sheet.desk
        after.desk.executors.merge(GrandMA3.seats(now, ways)) { $1 }
        let since = GrandMA3.since(GrandMA3.Synced(text: track[.deskSynced]), now, ways, in: copy)
        // a lane that has just come goes back as what it was
        var choices = choices
        for lane in after.lanes where choices.styles[lane.styleKey] == nil {
            choices.styles[lane.styleKey] = since?.style(of: lane.id)
        }
        let left = brought.isEmpty ? now : try await plan(for: desk, after, choices, since: since)
        try await desk.send(left, Difference.ways(for: left.differences, after: now.differences, ways)) { done in
            await progress(done)
        }
        let last = try await plan(for: desk, after, choices, since: since)
        let synced = GrandMA3.synced(last, since: since, at: .now)
        edit(
            "Sync with grandMA3",
            brought + [
                after.desk.change(of: track.id).setting(.deskExecutors, Desk.written(after.desk.executors))
                    .setting(.deskSynced, synced?.text)
            ])
        return (last, true)
    }

    /// Does what was chosen of the differences with the project that's open in
    /// Reaper, as one edit in each, and answers with what's left. If they aren't
    /// the same now, it does nothing and answers with those.
    func syncWithReaper(
        _ sheet: TrackSheet, leaving: Set<String>, as shown: Reaper.Plan, _ ways: [String: Difference.Way],
        _ run: Reaper.Run
    ) async throws -> (Reaper.Plan, isDone: Bool) {
        let open = try await Reaper.read(run)
        guard let track = project[sheet.id] else { return (shown, false) }
        let since = Reaper.Synced(text: track[.reaperSynced])
        func plan(_ sheet: TrackSheet, _ open: Reaper.Open) -> Reaper.Plan {
            Reaper.plan(sheet, leaving: leaving, in: open, at: shown.place, since: since)
        }
        let now = plan(sheet, open)
        guard now == shown else { return (now, false) }
        // What's brought is tried on a copy, so that here it's one edit, made
        // once Reaper has the rest.
        let brought = Reaper.bring(now, ways, into: track.id, in: project)
        let copy = project.with(brought)
        let after = TrackSheet(copy[track.id] ?? track, version: version(of: track), in: copy, length: sheet.length) {
            _ in nil
        }
        let left = plan(after, open)
        let sent = try await Reaper.send(
            left, Difference.ways(for: left.differences, after: now.differences, ways), run)
        let last = plan(after, sent)
        edit(
            "Sync with Reaper",
            brought + [Change(track.id).setting(.reaperSynced, Reaper.synced(last, since: since, at: .now).text)])
        return (last, true)
    }

    /// Writes a Reaper project. Audio that's kept in this project goes in a
    /// folder beside it, and the rest is used from where it is.
    func exportReaper(to url: URL) throws {
        guard let sheet else { return }
        let paths = try copyAudio(of: sheet, beside: url)
        try Data(sheet.reaper { paths[$0.url] ?? $0.url.path }.utf8).write(to: url, options: .atomic)
    }

    /// Copies the files that are kept in this project, where another program
    /// wouldn't find them, and answers where they are from the folder it's in.
    func copyAudio(of sheet: TrackSheet, beside url: URL) throws -> [URL: String] {
        let folder = url.deletingPathExtension().lastPathComponent + " Audio"
        let there = url.deletingLastPathComponent().appending(path: folder)
        var used: Set<String> = []
        var paths: [URL: String] = [:]
        for stem in sheet.stems where stem.isInProject && paths[stem.url] == nil {
            try FileManager.default.createDirectory(at: there, withIntermediateDirectories: true)
            let plain = Self.fileName(stem.name)
            var name = "\(plain).\(stem.url.pathExtension)"
            var count = 1
            // One that's there already may be this track's from the last time,
            // which will do, or somebody's own, which is left alone.
            func isTaken() -> Bool {
                let path = there.appending(path: name).path
                return !used.insert(name.lowercased()).inserted
                    || FileManager.default.fileExists(atPath: path)
                        && !FileManager.default.contentsEqual(atPath: stem.url.path, andPath: path)
            }
            while isTaken() {
                count += 1
                name = "\(plain) \(count).\(stem.url.pathExtension)"
            }
            let to = there.appending(path: name)
            if !FileManager.default.fileExists(atPath: to.path) {
                try FileManager.default.copyItem(at: stem.url, to: to)
            }
            paths[stem.url] = "\(folder)/\(name)"
        }
        return paths
    }

    /// Without what a file's name can't have in it.
    private static func fileName(_ name: String) -> String {
        name.map { "/:\\\"".contains($0) || $0.isNewline ? "-" : String($0) }.joined()
    }

    /// Writes a file for each stem's sound, in a new folder in this one. They
    /// all start where the track does, so they line up in any other program.
    func exportStems(in place: URL) async throws -> URL {
        let plain = Self.fileName((track?[.name] ?? "Track") + " Stems")
        let names = [plain] + (2...999).map { "\(plain) \($0)" }
        let folder = names.lazy.map { place.appending(path: $0) }
            .first { !FileManager.default.fileExists(atPath: $0.path) }!
        var used: Set<String> = []
        var files: [(part: MediaPart, to: URL)] = []
        var missing: [String] = []
        for stem in stems where !stem.isVideo {
            guard let part = stem.part else {
                missing.append(stem.name)
                continue
            }
            let plain = Self.fileName(stem.name)
            let name = ([plain] + (2...999).map { "\(plain) \($0)" }).first { !used.contains($0.lowercased()) }!
            used.insert(name.lowercased())
            files.append((part, folder.appending(path: "\(name).wav")))
        }
        guard !files.isEmpty else { throw FormatError.unreadable("This track has no audio to export.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for (place, file) in files.enumerated() {
                    if place >= 4 { try await group.next() }
                    group.addTask { try file.part.write(to: file.to) }
                }
                try await group.waitForAll()
            }
        } catch {
            // it was made here, and half of them would look like all of them
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        if !missing.isEmpty {
            self.error = "The rest were exported, but these couldn't be found: \(missing.formatted(.list(type: .and)))."
        }
        return folder
    }

    func exportTable(to url: URL, _ style: TimeStyle) throws {
        guard let sheet else { return }
        let isTabbed = url.pathExtension.lowercased() == "tsv"
        // Excel takes it for something older than UTF-8 without the mark.
        try Data("\u{FEFF}\(sheet.csv(style, separator: isTabbed ? "\t" : ","))".utf8).write(to: url, options: .atomic)
    }
}

/// The panels that ask where a file goes.
extension ProjectWindow {
    private func save(
        _ type: String, _ accessory: NSView? = nil, named name: String? = nil,
        _ write: @escaping (URL) async throws -> Void
    ) {
        guard let window, let track = project.track else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(name ?? track[.name] ?? "Track").\(type)"
        panel.allowedContentTypes = [UTType(filenameExtension: type) ?? .data]
        panel.prompt = "Export"
        panel.accessoryView = accessory
        panel.beginSheetModal(for: window) { [project] answer in
            guard answer == .OK, let url = panel.url else { return }
            Task {
                do { try await write(url) } catch {
                    project.error = "It couldn't be exported. \(error.localizedDescription)"
                }
            }
        }
    }

    @objc func printCues(_ sender: Any?) { project.prints = true }
    func save(pages: Data, as name: String) { save("pdf", named: name) { try pages.write(to: $0, options: .atomic) } }

    @objc func exportReaper(_ sender: Any?) { save("rpp") { [project] in try project.exportReaper(to: $0) } }

    @objc func exportStems(_ sender: Any?) {
        guard let window, project.track != nil else { return }
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories, panel.canCreateDirectories) = (false, true, true)
        panel.message = "Choose where to put the folder of stems."
        panel.prompt = "Export"
        panel.beginSheetModal(for: window) { [project] answer in
            guard answer == .OK, let url = panel.url else { return }
            Task {
                do {
                    NSWorkspace.shared.activateFileViewerSelecting([try await project.exportStems(in: url)])
                } catch FormatError.unreadable(let why) {
                    project.error = why
                } catch {
                    project.error = "They couldn't be exported. \(error.localizedDescription)"
                }
            }
        }
    }

    @objc func exportTable(_ sender: Any?) {
        let styles: [(String, TimeStyle)] = [
            ("Hours, minutes and seconds", .clock), ("Timecode", .timecode), ("Seconds", .seconds),
        ]
        let menu = NSPopUpButton()
        menu.addItems(withTitles: styles.map(\.0))
        menu.selectItem(at: UserDefaults.standard.integer(forKey: "tableTimes"))
        let row = NSStackView(views: [NSTextField(labelWithString: "Times:"), menu])
        row.edgeInsets = NSEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
        save("csv", row) { [project] url in
            UserDefaults.standard.set(menu.indexOfSelectedItem, forKey: "tableTimes")
            try project.exportTable(to: url, styles[max(0, menu.indexOfSelectedItem)].1)
        }
    }

    @objc func exportPremiere(_ sender: Any?) { project.exchange = .premiere }
    @objc func exportAfterEffects(_ sender: Any?) { project.exchange = .afterEffects }
    func save(for editor: Editor, _ write: @escaping (URL) async throws -> Void) { save(editor.type, nil, write) }

    @objc func importFromReaper(_ sender: Any?) { Task { await project.importFromReaper() } }
    @objc func syncWithReaper(_ sender: Any?) { project.exchange = .reaper }
    @objc func importFromGrandMA3(_ sender: Any?) { project.exchange = .fromGrandMA3 }
    @objc func importFromCuePilot(_ sender: Any?) { project.exchange = .fromCuePilot }
    @objc func syncWithGrandMA3(_ sender: Any?) { project.exchange = .grandMA3 }
    @objc func addGrandMA3Macros(_ sender: Any?) { project.exchange = .grandMA3Macros }
}
