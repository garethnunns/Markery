import AVFoundation
import AppKit
import MarkeryFormats
import MarkeryModel
import SwiftUI

/// A program that videos are edited in.
enum Editor: String {
    case premiere, afterEffects

    var name: String { self == .premiere ? "Premiere" : "After Effects" }
    var type: String { self == .premiere ? "xml" : "jsx" }
    var how: String {
        self == .premiere
            ? "Makes a file to import in Premiere, with the track as a sequence and the sections on it. Each lane has a video track, with its markers on a clear clip that fades as they do. Lyrics are in a subtitle file beside it, to import as captions."
            : "Makes a script to run in After Effects, with File > Scripts > Run Script File. It adds a comp, with a null for each lane that has its markers and a slider that follows its fades, and a text layer for the lyrics. Run a newer one and it changes what's there."
    }
}

extension Document {
    /// Writes the track for a video editor. Audio that's kept in this project
    /// goes in a folder beside it.
    func export(to url: URL, for editor: Editor, sections: Bool, lanes: Set<String>, lyrics: Bool, media: Bool)
        async throws
    {
        guard var sheet else { return }
        if !lyrics { sheet.lyrics = [] }
        // a sheet's lanes are in the same order, and names can be the same
        sheet.lanes = zip(self.lanes, sheet.lanes).filter { lanes.contains($0.0.id) }.map(\.1)
        let paths = media ? try copyAudio(of: sheet, beside: url) : [:]
        let folder = url.deletingLastPathComponent()
        var settings = EditSettings { stem in
            media ? paths[stem.url].map { folder.appending(path: $0) } ?? stem.url : nil
        }
        settings.hasSections = sections
        if let video = sheet.stems.first(where: \.isVideo)?.url, let size = await Self.size(of: video) {
            (settings.width, settings.height) = (Int(size.width), Int(size.height))
        }
        if editor == .premiere, sheet.lanes.contains(where: { !$0.markers.isEmpty }) {
            settings.clear = try Self.clear(settings.width, settings.height, beside: url)
        }
        let text = editor == .premiere ? sheet.premiere(settings) : try sheet.afterEffects(settings)
        try Data(text.utf8).write(to: url, options: .atomic)
        // a sequence can't have captions in it
        if editor == .premiere, !sheet.lyrics.isEmpty {
            let name = url.deletingPathExtension().lastPathComponent + " Lyrics.srt"
            try Data(sheet.subtitles.utf8).write(
                to: url.deletingLastPathComponent().appending(path: name), options: .atomic)
        }
    }

    /// A clear picture, in the folder that audio goes in.
    private static func clear(_ width: Int, _ height: Int, beside url: URL) throws -> URL {
        let folder = url.deletingPathExtension().lastPathComponent + " Audio"
        let there = url.deletingLastPathComponent().appending(path: folder)
        let file = there.appending(path: "Clear \(width)x\(height).png")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        guard
            let picture = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let data = picture.representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: there, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        return file
    }

    /// As it's shown: one filmed on its side is stored the other way.
    private nonisolated static func size(of video: URL) async -> CGSize? {
        guard let track = try? await AVURLAsset(url: video).loadTracks(withMediaType: .video).first,
            let (size, turn) = try? await track.load(.naturalSize, .preferredTransform)
        else { return nil }
        let shown = size.applying(turn)
        return abs(shown.width) >= 1 && abs(shown.height) >= 1
            ? CGSize(width: abs(shown.width).rounded(), height: abs(shown.height).rounded()) : nil
    }
}

/// What to put in a file for a video editor.
struct EditSheet: View {
    let document: Document
    let editor: Editor
    let save: (_ write: @escaping (URL) async throws -> Void) -> Void
    @AppStorage("editSections") private var hasSections = true
    @AppStorage("editLyrics") private var hasLyrics = true
    @AppStorage("editMedia") private var hasMedia = true
    /// The lanes to leave out. It's for this Mac.
    @State private var without = Set(UserDefaults.standard.stringArray(forKey: "editWithout") ?? [])

    private var lanes: [Lane] {
        let used = Set(document.markers.map(\.lane)).union(document.curves.keys)
        return document.lanes.filter { used.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Export for \(editor.name)").font(.title2.bold()).padding([.horizontal, .top], 20)
            Form {
                Section {
                    Toggle("Audio and video", isOn: $hasMedia)
                    if !document.sections.isEmpty { Toggle("Sections", isOn: $hasSections) }
                    if document.sheet?.lyrics.isEmpty == false { Toggle("Lyrics", isOn: $hasLyrics) }
                } footer: {
                    Text(editor.how).foregroundStyle(.secondary)
                }
                if !lanes.isEmpty {
                    Section("Markers") {
                        ForEach(lanes) { lane in
                            Toggle(
                                isOn: Binding(
                                    get: { !without.contains(lane.id) },
                                    set: { isOn in
                                        if isOn { without.remove(lane.id) } else { without.insert(lane.id) }
                                        UserDefaults.standard.set(without.sorted(), forKey: "editWithout")
                                    })
                            ) {
                                Label {
                                    Text(lane.name)
                                    Text("\(document.markers.count { $0.lane == lane.id })")
                                } icon: {
                                    Image(systemName: "circle.fill").foregroundStyle(Color(hex: lane.colour))
                                }
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { document.exchange = nil }.keyboardShortcut(.cancelAction)
                Button("Export…", action: export).keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 440, height: 460)
    }

    private func export() {
        let chosen = Set(lanes.map(\.id)).subtracting(without)
        let (sections, lyrics, media) = (hasSections, hasLyrics, hasMedia)
        let (editor, document) = (editor, document)
        document.exchange = nil
        Task {
            // one sheet has to go before the next can come
            try? await Task.sleep(for: .milliseconds(400))
            save {
                try await document.export(
                    to: $0, for: editor, sections: sections, lanes: chosen, lyrics: lyrics, media: media)
            }
        }
    }
}
