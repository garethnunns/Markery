import AppKit
import MarkeryModel
import SwiftUI

/// Bar numbers, and the tempo where it's set and changes.
final class TempoView: SeekingView, NSMenuItemValidation {
    static let height = 22.0

    private enum Drag {
        case moving(Tempo, from: Double, to: Ticks)
        /// A beat, and the tempo that has it where it has been dragged to.
        case fitting(Tempo, beat: Double, bpm: Double)
    }

    private var drag: Drag?
    /// Where Add Tempo Change was asked for.
    private var asked = 0.0

    private var chosen: Tempo? { document.tempo.points.first { $0.id == document.chosenTempo } }

    /// The grid, as it would be if what's being dragged were let go.
    private var map: TempoMap {
        switch drag {
        case .moving(var point, _, let time):
            point.time = time
            return document.tempo.changing(point, keepsBeats: false)
        case .fitting(var point, _, let bpm):
            point.bpm = bpm
            return document.tempo.changing(point, keepsBeats: false)
        case nil: return document.shownTempo
        }
    }

    func refresh() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        if let id = document.tempoAsked, let point = document.tempo.points.first(where: { $0.id == id }), window != nil
        {
            // Not while SwiftUI is still working out what has changed.
            DispatchQueue.main.async { [weak self] in
                guard let self, document.tempoAsked == id else { return }
                document.tempoAsked = nil
                edit(point)
            }
        }
    }

    // MARK: Drawing

    private static let numbers: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
        .foregroundColor: NSColor.secondaryLabelColor,
    ]
    private static let tempos: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.labelColor,
    ]

    private func flags(of map: TempoMap) -> [(point: Tempo, place: NSRect)] {
        map.points.map { point in
            let size = (Self.text(point) as NSString).size(withAttributes: Self.tempos)
            let x = view.x(point.time.seconds)
            return (point, NSRect(x: x, y: 3, width: size.width.rounded(.up) + 10, height: bounds.height - 6))
        }
    }

    static func text(_ point: Tempo) -> String {
        let bpm = point.bpm.formatted(.number.precision(.fractionLength(0...3)).grouping(.never))
        return bpm + (point.signature.map { "  \($0.beats)/\($0.unit)" } ?? "") + (point.ramps ? " ↗︎" : "")
    }

    override func draw(_ dirty: NSRect) {
        let map = map
        guard !map.isEmpty else {
            ("Tap T along to the beat, or press B where bar 1 starts." as NSString)
                .draw(at: NSPoint(x: 6, y: 4), withAttributes: Self.numbers)
            return
        }
        let flags = flags(of: map)
        let step = map.step(atLeast: 12 * view.perPoint)
        for line in map.lines(from: view.start, to: min(view.start + view.span, view.length), step) {
            let height = line.isBar ? bounds.height - 6 : line.isBeat ? 5.0 : 3
            NSColor.tertiaryLabelColor.setFill()
            NSRect(x: view.x(line.seconds), y: bounds.height - height, width: 1, height: height).fill()
        }
        // Numbers need more room than lines do.
        let bars = map.step(atLeast: 34 * view.perPoint)
        let wide: TempoMap.Step = if case .bars = bars { bars } else { .bars(1) }
        for line in map.lines(from: view.start - 40 * view.perPoint, to: view.start + view.span, wide)
        where line.seconds <= view.length {
            let place = NSRect(x: view.x(line.seconds) + 4, y: 4, width: 26, height: 13)
            if flags.contains(where: { $0.place.intersects(place) }) { continue }
            ("\(line.bar)" as NSString).draw(at: place.origin, withAttributes: Self.numbers)
        }
        for (point, place) in flags where place.maxX > 0 && place.minX < bounds.width {
            let colour = NSColor(cgColor: .hex(Colours.tempo))!
            NSColor.windowBackgroundColor.setFill()
            place.fill()
            colour.withAlphaComponent(point.id == document.chosenTempo ? 0.65 : 0.3).setFill()
            place.fill()
            colour.setFill()
            NSRect(x: place.minX, y: 0, width: 2, height: bounds.height).fill()
            (Self.text(point) as NSString).draw(
                at: NSPoint(x: place.minX + 6, y: 4), withAttributes: Self.tempos)
        }
    }

    // MARK: The mouse

    private func point(at x: Double) -> Tempo? {
        flags(of: document.tempo).last { $0.place.insetBy(dx: -2, dy: 0).minX <= x && x <= $0.place.maxX }?.point
    }

    override func mouseDown(with event: NSEvent) {
        let x = x(of: event)
        // What's been found isn't there to change until it's used.
        if document.finding?.map != nil { return super.mouseDown(with: event) }
        if event.modifierFlags.contains(.option), document.canEdit,
            let line = document.tempo.nearest(to: view.seconds(x), document.step),
            let point = document.tempo.point(at: line.seconds),
            document.tempo.bpm(moving: line.seconds, to: line.seconds) != nil
        {
            window?.makeFirstResponder(self)
            drag = .fitting(point, beat: line.seconds, bpm: point.bpm)
            return
        }
        guard let point = point(at: x) else {
            document.chosenTempo = nil
            if event.clickCount == 2, document.canEdit { return document.addTempo(at: view.seconds(x)) }
            return super.mouseDown(with: event)
        }
        window?.makeFirstResponder(self)
        document.chosenTempo = point.id
        if document.canEdit {
            if event.clickCount == 2 {
                edit(point)
            } else {
                drag = .moving(point, from: view.seconds(x), to: point.time)
            }
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let seconds = max(0, view.seconds(x(of: event)))
        let isFree = event.modifierFlags.contains(.command)
        switch drag {
        case .moving(let point, let from, let to):
            // A click that slips a little isn't a move.
            if to == point.time, abs(seconds - from) < 3 * view.perPoint { return }
            // The grid would only snap to itself.
            let time = max(Ticks(0), point.time + Ticks(seconds: seconds - from))
            let near = isFree ? time : document.snap(time, within: 6 * view.perPoint, toGrid: false)
            drag = .moving(point, from: from, to: document.limit(near, of: point))
        case .fitting(let point, let beat, let bpm):
            let to =
                isFree
                ? seconds : document.snap(Ticks(seconds: seconds), within: 6 * view.perPoint, toGrid: false).seconds
            drag = .fitting(point, beat: beat, bpm: document.tempo.bpm(moving: beat, to: to) ?? bpm)
        case nil: return super.mouseDragged(with: event)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else {
            // a double click that added one isn't somewhere to go to
            if event.clickCount < 2 || document.transport.scrub != nil { super.mouseUp(with: event) }
            return
        }
        self.drag = nil
        switch drag {
        case .moving(var point, _, let time):
            point.time = time
            document.change(point)
        case .fitting(var point, _, let bpm):
            point.bpm = bpm
            document.change(point)
        }
        refresh()
    }

    private func edit(_ point: Tempo) {
        let isLast = document.tempo.points.last?.id == point.id
        let isFirst = document.tempo.points.first?.id == point.id
        let x = view.x(point.time.seconds)
        showDetails(at: NSRect(x: x, y: 2, width: 30, height: bounds.height - 4)) { [document] close in
            TempoDetails(
                point: point, isFirst: isFirst, isLast: isLast, canKeep: document.hasTimesOnGrid, close: close
            ) { new, keepsBeats in
                var new = new
                if new.time != point.time { new.time = document.limit(new.time, of: point) }
                document.change(new, keepsBeats: keepsBeats)
            }
        }
    }

    // MARK: Its menu

    override func menu(for event: NSEvent) -> NSMenu? {
        guard document.finding?.map == nil else { return nil }
        let x = x(of: event)
        asked = view.seconds(x)
        let menu = NSMenu()
        if let point = point(at: x) {
            document.chosenTempo = point.id
            needsDisplay = true
            menu.addItem(withTitle: "Edit…", action: #selector(editTempo(_:)), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Delete", action: #selector(delete(_:)), keyEquivalent: "")
        } else {
            let title = document.tempo.isEmpty ? "Start Bar 1 Here…" : "Add Tempo Change…"
            menu.addItem(withTitle: title, action: #selector(addHere(_:)), keyEquivalent: "")
        }
        for item in menu.items { item.target = self }
        return menu
    }

    @objc private func editTempo(_ sender: Any?) { if let chosen { edit(chosen) } }
    @objc private func addHere(_ sender: Any?) { document.addTempo(at: asked) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(selectAll(_:)): !document.markers.isEmpty
        case #selector(delete(_:)):
            document.canEdit
                && (chosen != nil || document.chosenSection != nil || !document.chosenMarkers.isEmpty)
        default: document.canEdit
        }
    }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        flags(of: document.tempo).filter { $0.place.maxX > 0 && $0.place.minX < bounds.width }
            .map { element("\(Self.text($0.point)), \(Markery.text($0.point.time))", $0.place) }
    }
}

/// Faint lines on the beats, over the lanes and stems.
final class GridView: TimelinePart {
    private let bars = CAShapeLayer()
    private let beats = CAShapeLayer()

    override init(_ document: Document) {
        super.init(document)
        layer?.addSublayer(beats)
        layer?.addSublayer(bars)
    }

    /// Only to look at: the mouse goes to what's under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func layout() {
        super.layout()
        refresh()
    }

    override func viewDidChangeEffectiveAppearance() { refresh() }

    func refresh() {
        let (strong, faint) = (CGMutablePath(), CGMutablePath())
        let tempo = document.shownTempo
        let lines = tempo.lines(
            from: view.start, to: min(view.start + view.span, view.length),
            tempo.step(atLeast: 12 * view.perPoint))
        let scale = window?.backingScaleFactor ?? 2
        for line in lines {
            let x = (view.x(line.seconds) * scale).rounded() / scale
            (line.isBar ? strong : faint).addRect(CGRect(x: x, y: 0, width: 1, height: bounds.height))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bars.fillColor = NSColor.labelColor.withAlphaComponent(isLight ? 0.11 : 0.16).cgColor
            beats.fillColor = NSColor.labelColor.withAlphaComponent(isLight ? 0.05 : 0.07).cgColor
        }
        (bars.path, beats.path) = (strong, faint)
        CATransaction.commit()
    }
}

// MARK: In SwiftUI

struct TempoStrip: View {
    let document: Document

    var body: some View {
        let view = document.view
        let _ = (document.shownTempo, document.chosenTempo, document.tempoAsked)
        Part(place: [view.start, view.perPoint, view.length]) {
            TempoView(document)
        } update: {
            $0.refresh()
        }
    }
}

struct Grid: View {
    let document: Document

    var body: some View {
        let view = document.view
        let _ = document.shownTempo
        Part(place: [view.start, view.perPoint, view.length]) {
            GridView(document)
        } update: {
            $0.refresh()
        }
        .allowsHitTesting(false)
    }
}

/// What the tempo is, beside its strip, with a button to tap along on.
struct TempoHeader: View {
    let document: Document

    var body: some View {
        HStack(spacing: 6) {
            Text("Tempo").foregroundStyle(.secondary)
            Spacer()
            if document.taps.times.isEmpty {
                KeyMenu(document: document)
            } else {
                Text(document.taps.tempo.map { "\($0.bpm.formatted()) BPM" } ?? "Keep tapping")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            // on the way down, as letting go is late
            Text("Tap").font(.caption.bold()).padding(.horizontal, 8).frame(height: 18)
                .background(.quaternary, in: .rect(cornerRadius: 4)).contentShape(Rectangle())
                .overlay { PressArea { document.tap() } }
                .help("Click along to the beat", as: #selector(ProjectWindow.tapTempo(_:)))
                .accessibilityLabel("Tap tempo").accessibilityAddTraits(.isButton)
                .accessibilityAction { document.tap() }
            Button("Find Tempo and Key", systemImage: "wand.and.sparkles") { document.findTempo() }
                .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(!document.canFind)
                .help("Find the tempo, bars and key", as: #selector(ProjectWindow.findTempo(_:)))
            Button("Add Tempo Change", systemImage: "plus") { document.addTempo(at: document.transport.position) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help(
                    "Set the tempo at the playhead", as: #selector(ProjectWindow.addTempo(_:)))
        }
        .disabled(!document.canEdit)
    }
}

/// Does something the moment it's pressed.
private struct PressArea: NSViewRepresentable {
    let pressed: () -> Void

    final class Area: NSView {
        var pressed: () -> Void = {}
        override func mouseDown(with event: NSEvent) { pressed() }
    }

    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ view: Area, context: Context) { view.pressed = pressed }
}

/// A tempo, to change. It's kept when it closes.
struct TempoDetails: View {
    let point: Tempo
    let isFirst: Bool
    let isLast: Bool
    let canKeep: Bool
    let close: () -> Void
    let save: (Tempo, Bool) -> Void

    @State private var bpm: String
    @State private var time: String
    @State private var hasSignature: Bool
    @State private var beats: Int
    @State private var unit: Int
    @State private var ramps: Bool
    @State private var keepsBeats = false
    @State private var isCancelled = false
    @FocusState private var isFocused: Bool

    init(
        point: Tempo, isFirst: Bool, isLast: Bool, canKeep: Bool, close: @escaping () -> Void,
        save: @escaping (Tempo, Bool) -> Void
    ) {
        (self.point, self.isFirst, self.isLast, self.canKeep) = (point, isFirst, isLast, canKeep)
        (self.close, self.save) = (close, save)
        _bpm = State(initialValue: Self.text(point.bpm))
        _time = State(initialValue: Markery.text(point.time))
        _hasSignature = State(initialValue: point.signature != nil || isFirst)
        _beats = State(initialValue: point.signature?.beats ?? 4)
        _unit = State(initialValue: point.signature?.unit ?? 4)
        _ramps = State(initialValue: point.ramps)
    }

    private static func text(_ bpm: Double) -> String {
        bpm.formatted(.number.precision(.fractionLength(0...3)).grouping(.never))
    }

    static func tempo(_ text: String) -> Double? {
        let text = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        return Double(text).flatMap { Tempo.range.contains($0) ? $0 : nil }
    }

    var body: some View {
        Form {
            TextField("BPM", text: $bpm).focused($isFocused)
                .foregroundStyle(Self.tempo(bpm) == nil ? Color(hex: Colours.warning) : Color.primary)
            TextField("Time", text: $time)
                .foregroundStyle(moment(time) == nil ? Color(hex: Colours.warning) : Color.primary)
            if !isFirst { Toggle("Start a new bar", isOn: $hasSignature) }
            if hasSignature {
                LabeledContent("Time signature") {
                    HStack(spacing: 4) {
                        TextField("Beats", value: $beats, format: .number).labelsHidden().frame(width: 40)
                        Text("/")
                        Picker("Beat", selection: $unit) {
                            ForEach(Tempo.Signature.units, id: \.self) { Text("\($0)").tag($0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
            }
            if !isLast { Toggle("Ramp to the next tempo", isOn: $ramps) }
            if canKeep {
                Toggle("Move what's on the grid", isOn: $keepsBeats)
                    .help("Later tempos, and any markers, sections and notes on a beat, stay on it")
            }
        }
        .onSubmit(close)
        .onExitCommand {
            isCancelled = true
            close()
        }
        .padding().frame(width: 290)
        .onAppear { isFocused = true }
        .onDisappear { if !isCancelled { save(answer, keepsBeats) } }
    }

    private var answer: Tempo {
        var new = point
        // It's only written to the thousandth, so left alone it isn't set.
        if bpm != Self.text(point.bpm), let bpm = Self.tempo(bpm) { new.bpm = bpm }
        if time != Markery.text(point.time), let time = moment(time) { new.time = time }
        new.ramps = ramps
        new.signature = hasSignature ? .init(min(max(1, beats), 99), unit) : nil
        return new
    }
}
