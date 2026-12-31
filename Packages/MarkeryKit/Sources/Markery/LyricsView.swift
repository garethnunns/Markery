import AppKit
import MarkeryModel
import SwiftUI

/// The track's lyrics along the timeline, each word where it's sung once there's
/// room.
final class LyricsView: TimelinePart {
    static let height = 22.0
    private struct Move {
        var lyric: Lyric
        var part: Lyric.Part
        /// Where the mouse went down.
        var from: Double
        /// Where that part was, and where it's going, in seconds.
        var start: Double
        var to: Double
        var hasMoved = false
    }
    private var moving: Move?

    private func place(of lyric: Lyric) -> Lyric.Place {
        guard let moving, moving.lyric.id == lyric.id, moving.hasMoved else { return lyric.place }
        return lyric.place(moving: moving.part, to: moving.to, between: document.room(for: lyric))
    }

    private func x(of lyric: Lyric) -> (start: Double, end: Double) {
        let place = place(of: lyric)
        return (view.x(place.start), view.x(place.end))
    }

    func refresh() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        guard document.canEditLyrics else { return }
        for lyric in document.lyrics {
            let (start, end) = x(of: lyric)
            guard end > 0, start < bounds.width, end - start > Self.wide else { continue }
            for edge in [start, end - Self.edge] {
                addCursorRect(NSRect(x: edge, y: 0, width: Self.edge, height: bounds.height), cursor: .resizeLeftRight)
            }
        }
    }

    /// How much of each end changes a line's length, if it's wide enough to be
    /// moved as well.
    private static let edge = 5.0
    private static let wide = 24.0

    private func part(of lyric: Lyric, at x: Double, isWord: Bool) -> Lyric.Part {
        if isWord { return lyric.words.lastIndex(where: { view.x($0.time) <= x + 3 }).map(Lyric.Part.word) ?? .line }
        let (start, end) = self.x(of: lyric)
        guard end - start > Self.wide else { return .line }
        return x < start + Self.edge ? .start : x >= end - Self.edge ? .end : .line
    }

    override func draw(_ dirty: NSRect) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11), .paragraphStyle: style,
            // paler while there may be more to come
            .foregroundColor: document.isHearingLyrics ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ]
        for (place, lyric) in document.lyrics.enumerated() {
            let (start, end) = x(of: lyric)
            guard end > 0, start < bounds.width else { continue }
            let isChosen = lyric.id == document.chosenLyric
            (isChosen ? NSColor.tertiaryLabelColor : NSColor.quaternaryLabelColor).setFill()
            NSBezierPath(
                roundedRect: NSRect(x: start, y: 2, width: max(2, end - start - 1), height: bounds.height - 4),
                xRadius: 3, yRadius: 3
            ).fill()
            let words = lyric.words
            let left: [Double] = self.place(of: lyric).words.map(view.x)
            let widths: [Double] = words.map { (String($0.text) as NSString).size(withAttributes: attributes).width }
            let next = place + 1 < document.lyrics.count ? x(of: document.lyrics[place + 1]).start : .infinity
            let ends = Array(left.dropFirst()) + [next]
            let fits = !words.isEmpty && words.indices.allSatisfy { left[$0] + widths[$0] + 3 < ends[$0] }
            if fits {
                for (word, x) in zip(words, left) where x < bounds.width {
                    (String(word.text) as NSString).draw(at: NSPoint(x: x + 3, y: 4), withAttributes: attributes)
                }
            } else {
                // It can run on into a gap, and stays in sight while any of it is.
                let from = max(start, 0) + 3
                guard next - from > 14 else { continue }
                (lyric.text as NSString).draw(
                    in: NSRect(x: from, y: 4, width: min(next, bounds.width) - from - 3, height: 15),
                    withAttributes: attributes)
            }
        }
    }

    private func lyric(at x: Double) -> Lyric? {
        document.lyrics.last {
            let (start, end) = self.x(of: $0)
            return start <= x && x < max(end, start + 6)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let x = x(of: event)
        guard let lyric = lyric(at: x) else {
            document.chosenLyric = nil
            return document.transport.seek(to: view.seconds(x))
        }
        document.chosenLyric = lyric.id
        if event.clickCount == 2 {
            document.layout.show(.lyrics)
            document.lyricToEdit = lyric.id
            return
        }
        let part = part(of: lyric, at: x, isWord: event.modifierFlags.contains(.option))
        let place = lyric.place
        let start =
            switch part {
            case .line, .start: place.start
            case .end: place.end
            case .word(let index): place.words[index]
            }
        moving = Move(lyric: lyric, part: part, from: x, start: start, to: start)
        refresh()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let now = moving, document.canEditLyrics else { return }
        let x = x(of: event)
        // a click that slips isn't a drag
        if !now.hasMoved, abs(x - now.from) < 3 { return }
        var time = Ticks(seconds: max(0, now.start + (x - now.from) * view.perPoint))
        if !event.modifierFlags.contains(.command) { time = document.snap(time, within: 6 * view.perPoint) }
        moving?.to = time.seconds
        moving?.hasMoved = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let done = moving
        moving = nil
        if let done {
            if done.hasMoved, done.to != done.start {
                document.move(done.part, of: done.lyric, to: done.to)
            } else {
                document.goTo(done.lyric)
            }
        }
        refresh()
    }

    override func removeChosen() {
        guard document.canEditLyrics, let lyric = document.lyrics.first(where: { $0.id == document.chosenLyric }) else {
            return
        }
        document.remove(lyric)
    }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        document.lyrics.compactMap { lyric in
            let (start, end) = x(of: lyric)
            guard end > 0, start < bounds.width else { return nil }
            return element(
                "\(lyric.text), \(text(lyric.time))",
                NSRect(x: max(0, start), y: 0, width: min(end, bounds.width) - max(0, start), height: bounds.height))
        }
    }
}

struct LyricsStrip: View {
    let document: Document

    var body: some View {
        let view = document.view
        let _ = (document.lyrics.count, document.chosenLyric, document.isHearingLyrics)
        Part(place: [view.start, view.perPoint, view.length]) {
            LyricsView(document)
        } update: {
            $0.refresh()
        }
    }
}

/// All the lines, with the one being sung marked as it plays.
struct LyricsPanel: View {
    let document: Document
    @State private var sung: String?

    var body: some View {
        VStack(spacing: 0) {
            if document.lyrics.isEmpty {
                ContentUnavailableView {
                    Label("No Lyrics", systemImage: Panel.lyrics.icon)
                } description: {
                    Text(
                        "They can be written down from the track, or timed if you have them.")
                } actions: {
                    Button("Transcribe Lyrics…") { document.asksForLyrics = true }.disabled(!document.canAskForLyrics)
                    Button("Add Line") { document.addLyric() }.disabled(
                        !document.canEditLyrics || document.track == nil)
                }
            } else {
                ScrollViewReader { list in
                    List {
                        ForEach(document.lyrics) { lyric in
                            LyricRow(document: document, lyric: lyric, isSung: lyric.id == sung).id(lyric.id)
                                .listRowBackground(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(
                                            lyric.id == (sung ?? document.chosenLyric)
                                                ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear)))
                        }
                    }
                    .onChange(of: sung) { if let sung { withAnimation { list.scrollTo(sung, anchor: .center) } } }
                    .onChange(of: document.chosenLyric, initial: true) {
                        if sung == nil { withAnimation { list.scrollTo(document.chosenLyric) } }
                    }
                }
                Divider()
                HStack {
                    Button("Transcribe Again…") { document.asksForLyrics = true }.disabled(!document.canAskForLyrics)
                    Button("Add Line") { document.addLyric() }.disabled(!document.canEditLyrics)
                        .help("Add a line at the playhead")
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(
                            document.lyrics.map(\.text).joined(separator: "\n"), forType: .string)
                    }
                    .help("Copy all the lines as text")
                    Button("Delete All", role: .destructive) { document.removeLyrics() }.disabled(
                        !document.canEditLyrics)
                }
                .controlSize(.small).padding(10)
            }
        }
        .task(id: document.transport.isPlaying) {
            while document.transport.isPlaying, !Task.isCancelled {
                let now = document.lyric(at: document.transport.position)?.id
                if now != sung { sung = now }
                try? await Task.sleep(for: .milliseconds(80))
            }
            sung = nil
        }
    }
}

private struct LyricRow: View {
    let document: Document
    let lyric: Lyric
    let isSung: Bool
    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(clock(lyric.time.seconds, places: 1)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 46, alignment: .trailing)
            if isEditing {
                TextField("Line", text: $draft).focused($isFocused)
                    .onAppear { draft = lyric.text }
                    // as for a `Name`
                    .task {
                        try? await Task.sleep(for: .milliseconds(50))
                        isFocused = true
                    }
                    .onSubmit(finish)
                    .onExitCommand { isEditing = false }
                    .onChange(of: isFocused) { if !isFocused { finish() } }
            } else {
                Text(lyric.text).fontWeight(isSung ? .semibold : .regular)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .contentShape(Rectangle())
        // Both, or one click would wait to see if it's two.
        .simultaneousGesture(TapGesture().onEnded { if !isEditing { document.goTo(lyric) } })
        .simultaneousGesture(TapGesture(count: 2).onEnded { isEditing = document.canEditLyrics })
        .accessibilityAddTraits(.isButton)
        .contextMenu {
            Button("Edit") { isEditing = true }
            Button("Move to the Playhead") {
                document.move(lyric, to: Ticks(seconds: document.transport.position))
            }
            Button("Delete", role: .destructive) { document.remove(lyric) }
        }
        .onChange(of: document.lyricToEdit, initial: true) {
            guard document.lyricToEdit == lyric.id else { return }
            document.lyricToEdit = nil
            isEditing = document.canEditLyrics
        }
    }

    private func finish() {
        guard isEditing else { return }
        isEditing = false
        document.change(lyric, text: draft)
    }
}

/// What language they're in, and whether somebody has them already.
struct LyricsSheet: View {
    let document: Document
    @State private var hasWords = false
    @State private var words = ""
    @State private var language = Document.lyricLanguage.identifier
    /// The stems to listen to, by their ids. Nil until it's shown.
    @State private var heard: Set<String>?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Transcribe Lyrics").font(.title2.bold())
            LyricFinderRows()
            LyricLanguageRows(language: $language, transcriber: document.transcriber)
            Picker("Lyrics", selection: $hasWords) {
                Text("Write down what's sung").tag(false)
                Text("I have the words, and only want them timed").tag(true)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            if hasWords {
                TextEditor(text: $words).font(.body).frame(height: 180)
                    .overlay { RoundedRectangle(cornerRadius: 4).stroke(.quaternary) }
                    .accessibilityLabel("Lyrics, a line at a time")
            }
            HStack(alignment: .top, spacing: 12) {
                Text("Listen to")
                ScrollViewReader { list in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(choices) { stem in
                                Toggle(isOn: hears(stem)) {
                                    HStack(spacing: 5) {
                                        StemIcon.image(stem.icon).foregroundStyle(Color(hex: stem.colour))
                                            .frame(width: 18)
                                        Text(stem.name)
                                    }
                                }
                                .frame(height: Self.row - 4)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    }
                    .scrollBounceBehavior(.basedOnSize).scrollIndicatorsFlash(onAppear: true)
                    // half a row at the bottom says there are more
                    .frame(height: min(Double(choices.count), 7.5) * Self.row + (choices.count > 7 ? 8 : 12))
                    .background(.quinary, in: .rect(cornerRadius: 6))
                    .clipShape(.rect(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).stroke(.quaternary) }
                    .onAppear { if let first = listened.first { list.scrollTo(first.id, anchor: .center) } }
                }
            }
            Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Transcribe") {
                    Document.lyricLanguage = Locale(identifier: language)
                    document.transcribe(hasWords ? words : nil, from: listened)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(
                    hasWords && words.allSatisfy(\.isWhitespace) || listened.isEmpty
                        || !document.canTranscribe)
            }
        }
        .padding(20).frame(width: 440)
    }

    private static let row = 23.0

    private var choices: [Document.Stem] { document.track.map(document.audible(in:)) ?? [] }
    private var usual: Set<String> {
        if let stem = document.stemToTranscribe { return [stem] }
        return Set((document.track.map(document.voices(in:)) ?? []).map(\.id))
    }
    private var listened: [Document.Stem] {
        let wanted = heard ?? usual
        return choices.filter { wanted.contains($0.id) }
    }

    private func hears(_ stem: Document.Stem) -> Binding<Bool> {
        Binding {
            (heard ?? usual).contains(stem.id)
        } set: { isOn in
            var now = heard ?? usual
            if isOn { now.insert(stem.id) } else { now.remove(stem.id) }
            heard = now
        }
    }

    private var note: String {
        let isVocal = choices.contains { ["vocals", "backing-vocals"].contains($0.type?.id) }
        return (isVocal ? "" : "Splitting out the vocals first can help. ")
            + "All lyrics are transcribed locally on this device."
            + (document.lyrics.isEmpty ? "" : " The lyrics that are there are replaced.")
    }
}

/// How finding them is getting on.
struct TranscribingBar: View {
    let document: Document
    let transcribing: Transcribing

    var body: some View {
        HStack(spacing: 12) {
            if let problem = transcribing.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
            } else if let progress = transcribing.progress {
                Text("Transcribing the lyrics of \(transcribing.name)\(waiting)").foregroundStyle(.secondary)
                ProgressView(value: progress).frame(maxWidth: 260)
            } else {
                Text("Downloading the language, just this once").foregroundStyle(.secondary)
                ProgressView().controlSize(.small)
            }
            Spacer(minLength: 8)
            Button(transcribing.problem == nil ? "Cancel" : "Close", role: .cancel) { document.cancelTranscribing() }
        }
        .controlSize(.small).lineLimit(1).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12).frame(height: FindingBar.height).background(.bar)
    }

    private var waiting: String {
        document.lyricQueue.isEmpty ? "" : ", then \(document.lyricQueue.count) more"
    }
}
