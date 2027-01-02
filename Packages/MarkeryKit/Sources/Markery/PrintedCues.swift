import AppKit
import MarkeryModel
import PDFKit
import SwiftUI

/// A track's sections, cues and notes, laid out on paper.
struct PrintedCues {
    struct Row: Equatable {
        enum Kind { case section, cue, note }
        var kind: Kind
        var timecode: String
        var bar = ""
        var number = ""
        var name: String
        var lane = ""
        var colour: String?
        var note = ""
    }

    struct Track {
        var name: String
        /// Its timecode, length and tempo.
        var about: String
        var rows: [Row]
    }

    /// The project's name, along the bottom.
    var project: String
    var tracks: [Track]
    var date = Date()

    private static let margin = 36.0
    private static let size = 9.0
    /// Where each column starts, from the margin. The last two share what's left.
    private static let columns = (timecode: 0.0, bar: 74.0, number: 112.0, name: 160.0)

    /// It's in black on white, whatever the Mac is set to. Each track starts a
    /// new page.
    @MainActor func pdf(on paper: CGSize) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: paper)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return Data() }
        // how many there are is only known once they've been laid out
        let pages = tracks.flatMap { track in Self.pages(track, on: paper).map { (track, $0) } }
        for (place, page) in pages.enumerated() {
            context.beginPDFPage(nil)
            context.translateBy(x: 0, y: paper.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            let isFirst = place == 0 || pages[place - 1].0.name != page.0.name || page.1.isFirst
            draw(page.0, page.1.rows, isFirst: isFirst, on: paper)
            let foot = CGRect(
                x: Self.margin, y: paper.height - Self.margin + 8, width: paper.width - 2 * Self.margin, height: 12)
            Self.write(
                "\(project), \(date.formatted(date: .abbreviated, time: .shortened))", in: foot, size: 7.5, grey: 0.45)
            Self.write("\(place + 1) of \(pages.count)", in: foot, size: 7.5, grey: 0.45, align: .right)
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    // MARK: Laying it out

    private struct Places {
        let name: CGRect
        let lane: CGRect
        let note: CGRect
    }

    private static func places(_ paper: CGSize) -> Places {
        let width = paper.width - 2 * margin - columns.name
        let (name, lane) = ((width * 0.4).rounded(), 74.0)
        let x = margin + columns.name
        return Places(
            name: CGRect(x: x, y: 0, width: name - 8, height: 0),
            lane: CGRect(x: x + name, y: 0, width: lane - 8, height: 0),
            note: CGRect(x: x + name + lane, y: 0, width: width - name - lane, height: 0))
    }

    @MainActor private static func height(_ row: Row, _ paper: CGSize) -> Double {
        let places = places(paper)
        let isBold = row.kind == .section
        let name = tall(
            row.name, width: row.kind == .note ? places.note.maxX - places.name.minX : places.name.width, isBold: isBold
        )
        return max(name, tall(row.note, width: places.note.width), 11) + (isBold ? 7 : 5)
    }

    private static let head = 52.0
    private static let titles = 16.0

    @MainActor private static func pages(_ track: Track, on paper: CGSize) -> [(rows: [Row], isFirst: Bool)] {
        let room = paper.height - 2 * margin - titles
        var pages: [[Row]] = [[]]
        var used = head
        for (place, row) in track.rows.enumerated() {
            let height = height(row, paper)
            // a section isn't left at the bottom on its own
            let next =
                row.kind == .section && place + 1 < track.rows.count ? self.height(track.rows[place + 1], paper) : 0
            if used + height + next > room, !pages[pages.count - 1].isEmpty {
                pages.append([])
                used = 20
            }
            pages[pages.count - 1].append(row)
            used += height
        }
        return pages.enumerated().map { ($1, $0 == 0) }
    }

    @MainActor private func draw(_ track: Track, _ rows: [Row], isFirst: Bool, on paper: CGSize) {
        let (left, width) = (Self.margin, paper.width - 2 * Self.margin)
        var y = Self.margin
        if isFirst {
            Self.write(track.name, in: CGRect(x: left, y: y, width: width, height: 24), size: 18, isBold: true)
            Self.write(track.about, in: CGRect(x: left, y: y + 26, width: width, height: 14), size: 9, grey: 0.35)
            y += Self.head
        } else {
            Self.write(
                "\(track.name), continued", in: CGRect(x: left, y: y, width: width, height: 14), size: 9, grey: 0.35)
            y += 20
        }
        let places = Self.places(paper)
        for (title, x) in [
            ("Timecode", left), ("Bar", left + Self.columns.bar), ("No.", left + Self.columns.number),
            ("Cue", places.name.minX), ("Lane", places.lane.minX), ("Note", places.note.minX),
        ] {
            Self.write(title, in: CGRect(x: x, y: y, width: 80, height: 12), size: 7.5, grey: 0.45)
        }
        y += Self.titles - 2
        for row in rows {
            let height = Self.height(row, paper)
            let isSection = row.kind == .section
            if isSection {
                NSColor(cgColor: .hex(Colours.pale(row.colour ?? Colours.plain, 0.3)))?.setFill()
                CGRect(x: left - 4, y: y, width: width + 8, height: height - 1).fill()
            } else {
                NSColor(white: 0.85, alpha: 1).setFill()
                CGRect(x: left - 4, y: y + height - 0.5, width: width + 8, height: 0.5).fill()
            }
            let top = y + (isSection ? 3 : 2)
            func put(_ text: String, _ x: Double, _ width: Double, isBold: Bool = false, grey: Double = 0) {
                Self.write(
                    text, in: CGRect(x: x, y: top, width: width, height: height), isBold: isBold || isSection,
                    grey: grey)
            }
            put(row.timecode, left, Self.columns.bar - 4)
            put(row.bar, left + Self.columns.bar, Self.columns.number - Self.columns.bar - 4, grey: 0.35)
            put(row.number, left + Self.columns.number, Self.columns.name - Self.columns.number - 4)
            if row.kind == .note {
                put(row.name, places.name.minX, places.note.maxX - places.name.minX, grey: 0.35)
            } else {
                put(row.name, places.name.minX, places.name.width)
                if !row.lane.isEmpty {
                    NSColor(cgColor: .hex(row.colour ?? Colours.plain))?.setFill()
                    NSBezierPath(ovalIn: CGRect(x: places.lane.minX, y: top + 3, width: 6, height: 6)).fill()
                    put(row.lane, places.lane.minX + 10, places.lane.width - 10, grey: 0.35)
                }
                put(row.note, places.note.minX, places.note.width)
            }
            y += height
        }
        if rows.isEmpty {
            Self.write("Nothing to show.", in: CGRect(x: left, y: y + 4, width: width, height: 14), grey: 0.45)
        }
    }

    private static func style(
        _ size: Double, _ isBold: Bool, _ grey: Double, _ align: NSTextAlignment = .left
    ) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.alignment = align
        return [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: isBold ? .bold : .regular),
            .foregroundColor: NSColor(white: grey, alpha: 1), .paragraphStyle: style,
        ]
    }

    private static func tall(_ text: String, width: Double, isBold: Bool = false) -> Double {
        guard !text.isEmpty else { return 0 }
        return (text as NSString).boundingRect(
            with: CGSize(width: width, height: 2_000), options: .usesLineFragmentOrigin,
            attributes: style(size, isBold, 0)
        ).height.rounded(.up)
    }

    private static func write(
        _ text: String, in place: CGRect, size: Double = size, isBold: Bool = false, grey: Double = 0,
        align: NSTextAlignment = .left
    ) {
        (text as NSString).draw(
            with: place, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: style(size, isBold, grey, align))
    }
}

extension Document {
    /// What's printed of some tracks: these lanes, and the notes if they're
    /// wanted.
    func printed(_ tracks: [Item], lanes chosen: LiveLanes, hasNotes: Bool) -> PrintedCues {
        let shown = Set(lanes.filter(chosen.has).map(\.id))
        let rate = frameRate
        return PrintedCues(
            project: name,
            tracks: tracks.map { track in
                let length = track.id == self.track?.id ? self.length : stems(of: track).map(\.end).max() ?? 0
                let sheet = TrackSheet(track, version: version(of: track), in: project, length: Ticks(seconds: length))
                {
                    _ in nil
                }
                let grid = TempoMap(sheet.tempo)
                let start = track[.startTimecode].flatMap { Timecode($0, rate: rate) } ?? Timecode(frame: 0, rate: rate)
                func code(_ time: Ticks) -> String {
                    Timecode(frame: start.frame + Timecode(at: time + Ticks(1), rate: rate).frame, rate: rate)
                        .description
                }
                func bar(_ time: Ticks) -> String {
                    grid.place(at: time.seconds + 1e-6).map { "\($0.bar).\($0.beat)" } ?? ""
                }
                var rows: [(time: Ticks, row: PrintedCues.Row)] = sheet.sections.map { section in
                    (
                        section.time,
                        .init(
                            kind: .section, timecode: code(section.time), bar: bar(section.time),
                            number: section.number,
                            name: section.name, colour: section.colour)
                    )
                }
                for lane in sheet.lanes where shown.contains(lane.id) {
                    rows += lane.markers.map { marker in
                        (
                            marker.time,
                            .init(
                                kind: .cue, timecode: code(marker.time), bar: bar(marker.time), number: marker.number,
                                name: marker.name.isEmpty ? lane.name : marker.name, lane: lane.name,
                                colour: marker.colour ?? lane.colour, note: marker.note)
                        )
                    }
                }
                if hasNotes {
                    rows += project.all(.note, of: .track, track.id).map(Note.init).filter { !$0.text.isEmpty }.map {
                        note in
                        (
                            note.time ?? Ticks(-1),
                            .init(
                                kind: .note, timecode: note.time.map(code) ?? "", bar: note.time.map(bar) ?? "",
                                name: note.text)
                        )
                    }
                }
                let tempo =
                    grid.isEmpty
                    ? nil : grid.bpm(at: 0).map { "\($0.formatted(.number.precision(.fractionLength(0...2)))) bpm" }
                return PrintedCues.Track(
                    name: track[.name] ?? "Untitled",
                    about: ["Starts at \(start)", length > 0 ? clock(length) : nil, tempo].compactMap { $0 }
                        .joined(separator: "   "),
                    // as they were for ones at the same time: a section, its cues, then notes
                    rows: rows.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
                        .map(\.element.row))
            })
    }
}

/// Asks what to print, and shows how it'll look.
struct PrintSheet: View {
    let document: Document
    /// Given the pages, and a name for them.
    let save: (Data, String) -> Void
    @State private var lanes = LiveLanes("printedLanes", hasHits: false)
    @AppStorage("printsNotes") private var hasNotes = true
    @State private var printsList = false
    @State private var pages = Data()

    private var list: Item? { document.currentList }
    private var tracks: [Item] {
        if printsList, let list { return document.rows(in: list).map(\.track) }
        return document.track.map { [$0] } ?? []
    }

    var body: some View {
        HStack(spacing: 0) {
            Pages(data: pages).frame(width: 430)
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                Text("Print Cue Sheet").font(.title2.bold())
                if let list, document.rows(in: list).count > 1 {
                    Picker("Tracks", selection: $printsList) {
                        Text("This track").tag(false)
                        Text("All of \(list[.name] ?? "the list")").tag(true)
                    }
                    .pickerStyle(.radioGroup)
                }
                Toggle("Notes", isOn: $hasNotes)
                if !document.markerLanes.isEmpty {
                    Text("Lanes").foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(document.markerLanes) { lane in
                                Toggle(
                                    isOn: Binding(get: { lanes.has(lane) }, set: { lanes.set($0, lane) })
                                ) {
                                    HStack(spacing: 6) {
                                        Circle().fill(Color(hex: lane.colour)).frame(width: 8, height: 8)
                                        Text(lane.name).lineLimit(1)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Spacer(minLength: 0)
                HStack {
                    Button("Cancel", role: .cancel) { document.prints = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Save PDF…") {
                        document.prints = false
                        save(pages, name)
                    }
                    Button("Print…", action: printPages).keyboardShortcut(.defaultAction)
                }
            }
            .padding(20).frame(width: 330)
        }
        .frame(height: 560)
        .onChange(of: lanes, initial: true) { layOut() }
        .onChange(of: hasNotes) { layOut() }
        .onChange(of: printsList) { layOut() }
    }

    private var name: String {
        ((printsList ? list?[.name] : document.track?[.name]) ?? document.name) + " Cues"
    }

    private func layOut() {
        pages = document.printed(tracks, lanes: lanes, hasNotes: hasNotes).pdf(on: NSPrintInfo.shared.paperSize)
    }

    private func printPages() {
        document.prints = false
        let info = NSPrintInfo.shared
        (info.topMargin, info.bottomMargin, info.leftMargin, info.rightMargin) = (0, 0, 0, 0)
        let operation = PDFDocument(data: pages)?.printOperation(
            for: info, scalingMode: .pageScaleToFit, autoRotate: false)
        operation?.jobTitle = name
        // the sheet has to go before the Mac's own can come
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { operation?.run() }
    }
}

/// The pages as they'll be printed. Drawn here and not by a `PDFView`, which
/// goes black for a moment whenever it's given new ones.
private struct Pages: NSViewRepresentable {
    let data: Data

    func makeNSView(context: Context) -> NSScrollView {
        let view = NSScrollView()
        view.hasVerticalScroller = true
        view.backgroundColor = .underPageBackgroundColor
        let pages = PagesView()
        pages.autoresizingMask = .width
        view.documentView = pages
        return view
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        (view.documentView as? PagesView)?.data = data
    }
}

final class PagesView: NSView {
    var data = Data() {
        didSet {
            guard data != oldValue else { return }
            document = PDFDocument(data: data)
            fit()
            needsDisplay = true
        }
    }
    private var document: PDFDocument?
    private static let gap = 8.0

    override var isFlipped: Bool { true }

    /// Each as wide as the view, one under another.
    private var places: [(page: PDFPage, place: CGRect)] {
        var top = 0.0
        return (0..<(document?.pageCount ?? 0)).compactMap { document?.page(at: $0) }.map { page in
            let size = page.bounds(for: .mediaBox).size
            let place = CGRect(x: 0, y: top, width: bounds.width, height: bounds.width * size.height / size.width)
            top = place.maxY + Self.gap
            return (page, place)
        }
    }

    private func fit() {
        let height = max(1, places.last?.place.maxY ?? 1)
        if height != frame.height { super.setFrameSize(NSSize(width: frame.width, height: height)) }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
    }

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for (page, place) in places where place.intersects(dirty) {
            context.saveGState()
            context.setFillColor(.white)
            context.fill(place)
            let scale = place.width / page.bounds(for: .mediaBox).width
            context.translateBy(x: 0, y: place.maxY)
            context.scaleBy(x: scale, y: -scale)
            page.draw(with: .mediaBox, to: context)
            context.restoreGState()
        }
    }
}
