import AppKit
import MarkeryEngine
import MarkeryModel
import SwiftUI

/// What the ruler, lanes and waveforms share: scrolling, zooming, and the keys
/// that work on markers.
class TimelinePart: NSView {
    let document: Document
    var view: Viewport { document.view }
    /// Which way the fingers went first. The rest of the gesture goes that way.
    private var isSideways: Bool?
    private var lastScroll = 0.0

    init(_ document: Document) {
        self.document = document
        super.init(frame: .zero)
        wantsLayer = true
        // or what's off the left edge shows over the names
        clipsToBounds = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var isLight: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua }
    var scale: Double { Double(window?.backingScaleFactor ?? 2) }

    func x(of event: NSEvent) -> Double { convert(event.locationInWindow, from: nil).x }

    // MARK: For all of them

    private var popover: NSPopover?

    /// The details of something, pointing at where it is.
    func showDetails(at place: NSRect, _ details: (_ close: @escaping () -> Void) -> some View) {
        popover?.close()
        view.lookAround()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: details { [weak popover] in popover?.close() })
        var place = place
        place.origin.x = min(max(0, place.minX), bounds.width - place.width)
        popover.show(relativeTo: place, of: self, preferredEdge: .maxY)
        self.popover = popover
    }

    /// What VoiceOver says is somewhere.
    func element(_ label: String, _ place: NSRect) -> NSAccessibilityElement {
        let element = NSAccessibilityElement()
        element.setAccessibilityRole(.staticText)
        element.setAccessibilityLabel(label)
        element.setAccessibilityParent(self)
        element.setAccessibilityFrameInParentSpace(place)
        return element
    }

    // MARK: Two fingers

    override func magnify(with event: NSEvent) { view.zoom(1 + event.magnification, at: x(of: event)) }

    override func smartMagnify(with event: NSEvent) {
        if view.isZoomed { view.fit() } else { view.zoom(8, at: x(of: event)) }
    }

    override func scrollWheel(with event: NSEvent) {
        let (across, down) = (event.scrollingDeltaX, event.scrollingDeltaY)
        if !event.modifierFlags.isDisjoint(with: [.command, .option]) {
            let amount = abs(down) > abs(across) ? down : across
            return view.zoom(exp(amount * (event.hasPreciseScrollingDeltas ? 0.01 : 0.15)), at: x(of: event))
        }
        // A mouse's wheel has no beginning or end: each turn is on its own.
        if event.phase == .began || event.phase == .mayBegin || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            isSideways = nil
        }
        if isSideways == nil, across != 0 || down != 0 {
            isSideways = abs(across) > abs(down)
            if isSideways == true { view.grab() }
        }
        guard isSideways == true else { return super.scrollWheel(with: event) }
        if !event.momentumPhase.isEmpty {
            view.coast(-across, over: event.timestamp - lastScroll)
        } else if event.phase.isEmpty {
            view.scroll(-across * (event.hasPreciseScrollingDeltas ? 1 : 10))
        } else {
            view.drag(-across)
            if !event.phase.isDisjoint(with: [.ended, .cancelled]) { view.release() }
        }
        lastScroll = event.timestamp
    }

    // MARK: Keys

    @objc func delete(_ sender: Any?) { removeChosen() }
    func removeChosen() {
        if document.chosenTempo != nil {
            document.removeTempo()
        } else if document.chosenSection != nil {
            document.removeSection()
        } else if !document.chosenPoints.isEmpty {
            document.removePoints()
        } else {
            document.removeMarkers()
        }
    }
    override func selectAll(_ sender: Any?) { document.chooseAllMarkers() }

    override func keyDown(with event: NSEvent) {
        let far: Int64 = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.specialKey {
        case .leftArrow? where !document.chosenMarkers.isEmpty: document.nudgeMarkers(frames: -far)
        case .rightArrow? where !document.chosenMarkers.isEmpty: document.nudgeMarkers(frames: far)
        case .delete?, .deleteForward?, .backspace?: removeChosen()
        default:
            if event.keyCode == 53 {
                (document.chosenMarkers, document.chosenPoints) = ([], [])
                document.chosenSection = nil
                document.chosenTempo = nil
            } else {
                super.keyDown(with: event)
            }
        }
    }
}

/// Moves the playhead to where it's pressed or dragged. With Shift it makes a
/// loop.
class SeekingView: TimelinePart {
    /// The end of the loop that stays put while the other is dragged.
    private var anchor: Double?

    /// The end of the loop to leave where it is, if the other is under the
    /// pointer.
    func loopAnchor(at x: Double) -> Double? { nil }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        anchor = loopAnchor(at: x(of: event)) ?? (event.modifierFlags.contains(.shift) ? snapped(event) : nil)
        if anchor == nil { mouseDragged(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else {
            let place = place(event)
            if let last = document.transport.scrub, document.isSectionStart(between: last, and: place) {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            document.transport.scrub = place
            return
        }
        let place = snapped(event)
        // shorter than this isn't a loop, it's a noise
        if abs(place - anchor) >= 0.05 { document.loop(min(place, anchor)..<max(place, anchor), jumps: false) }
    }

    private func snapped(_ event: NSEvent) -> Double {
        let place = place(event)
        if event.modifierFlags.contains(.command) { return place }
        return document.snap(Ticks(seconds: place), within: 6 * view.perPoint).seconds
    }

    override func mouseUp(with event: NSEvent) {
        if anchor != nil {
            anchor = nil
            return document.jumpIntoLoop()
        }
        document.transport.scrub = nil
        document.transport.seek(to: place(event))
    }

    private func place(_ event: NSEvent) -> Double { min(max(0, view.seconds(x(of: event))), document.length) }
}

final class RulerView: SeekingView {
    /// The loop, or where it was if it's been turned off.
    private var loop: Range<Double>? { document.transport.loop ?? document.lastLoop }

    override func loopAnchor(at x: Double) -> Double? {
        guard let loop else { return nil }
        let (start, end) = (view.x(loop.lowerBound), view.x(loop.upperBound))
        if abs(x - end) <= 5, abs(x - end) <= abs(x - start) { return loop.lowerBound }
        return abs(x - start) <= 5 ? loop.upperBound : nil
    }

    private func note(at point: NSPoint) -> Note? {
        document.notes.last { $0.time.map { abs(view.x($0.seconds) - point.x) <= 6 && point.y > 10 } ?? false }
    }

    override func mouseDown(with event: NSEvent) {
        if let note = note(at: convert(event.locationInWindow, from: nil)) {
            pressedNote = true
            document.layout.show(.notes)
            return document.goTo(note)
        }
        super.mouseDown(with: event)
    }

    /// Pressing a note has already gone there, so nothing else moves it.
    private var pressedNote = false
    override func mouseDragged(with event: NSEvent) { if !pressedNote { super.mouseDragged(with: event) } }
    override func mouseUp(with event: NSEvent) {
        if !pressedNote { super.mouseUp(with: event) }
        pressedNote = false
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard loop != nil else { return nil }
        let menu = NSMenu()
        menu.items = [
            ActionItem("Loop", isOn: document.transport.loop != nil) { [document] in
                if document.transport.loop != nil {
                    document.transport.loop = nil
                } else if let last = document.lastLoop {
                    document.loop(last)
                }
            }, ActionItem("Clear Loop") { [document] in document.clearLoop() },
        ]
        return menu
    }

    override func resetCursorRects() {
        guard let loop else { return }
        for edge in [loop.lowerBound, loop.upperBound] {
            addCursorRect(NSRect(x: view.x(edge) - 5, y: 0, width: 10, height: bounds.height), cursor: .resizeLeftRight)
        }
    }

    func refresh() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private static let steps = [0.01, 0.05, 0.1, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]

    override func draw(_ dirty: NSRect) {
        guard view.length > 0 else { return }
        let step = Self.steps.first { $0 / view.perPoint > 70 } ?? 7200
        let first = max(0, Int((view.start / step).rounded(.down)))
        let last = Int(((view.start + view.span) / step).rounded(.up))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        if let loop {
            let isOn = document.transport.loop != nil
            let colour = NSColor(cgColor: .hex(isOn ? Colours.loop : Colours.plain))!
            let (start, end) = (view.x(loop.lowerBound), view.x(loop.upperBound))
            colour.withAlphaComponent(0.35).setFill()
            NSRect(x: start, y: 0, width: end - start, height: bounds.height).fill()
            colour.setFill()
            NSRect(x: start, y: 0, width: 3, height: bounds.height).fill()
            NSRect(x: end - 3, y: 0, width: 3, height: bounds.height).fill()
        }
        defer {
            for note in document.notes {
                guard let time = note.time else { continue }
                NSColor(cgColor: .hex(Colours.note))!.withAlphaComponent(note.isDone ? 0.35 : 1).setFill()
                NSBezierPath(ovalIn: NSRect(x: view.x(time.seconds) - 4, y: 14, width: 8, height: 8)).fill()
            }
        }
        NSColor.tertiaryLabelColor.setFill()
        for place in first...max(first, last) {
            let time = Double(place) * step
            guard time <= view.length else { break }
            let x = view.x(time)
            NSRect(x: x, y: 14, width: 1, height: 10).fill()
            let text = step < 0.1 ? clock(time, places: 2) : step < 1 ? clock(time, places: 1) : clock(time)
            (text as NSString).draw(at: NSPoint(x: x + 5, y: 4), withAttributes: attributes)
        }
    }
}

/// One stem's waveform, as tiles.
final class WaveView: SeekingView {
    private(set) var media: String?
    private var peaks: Peaks?
    private var colour: String?
    private var tiles: [CALayer] = []
    /// The zoom the tiles on screen were drawn at. It stays, stretched, until
    /// all of the next one's are ready.
    private var drawn: Int?

    override init(_ document: Document) {
        super.init(document)
        TileStore.shared.add(self)
    }

    /// With no colour, it's coloured by what's low, middle and high.
    func show(_ peaks: Peaks?, of media: String, colour: String?) {
        if media != self.media || colour != self.colour || (peaks == nil) != (self.peaks == nil) { drawn = nil }
        (self.peaks, self.media, self.colour) = (peaks, media, colour)
        refresh()
    }

    override func layout() {
        super.layout()
        refresh()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refresh()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        drawn = nil
        refresh()
    }

    func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var used = 0
        defer { for layer in tiles[used...] { layer.isHidden = true } }
        guard let peaks, let media, let scale = window?.backingScaleFactor, bounds.height > 0, bounds.width > 1,
            view.length > 0
        else { return }

        let isLight = isLight
        let colour = colour.map(isLight ? Colours.deep : Colours.tint)
        func key(_ zoom: Int, _ index: Int) -> TileKey {
            TileKey(
                media: media, colour: colour, isLight: isLight, height: bounds.height, scale: scale, zoom: zoom,
                index: index)
        }
        func across(_ zoom: Int) -> Range<Int> {
            let seconds = key(zoom, 0).seconds
            let end = min(view.start + view.span, peaks.length)
            let first = max(0, Int(view.start / seconds))
            return first..<max(first, Int((end / seconds).rounded(.up)))
        }
        let store = TileStore.shared
        let exact = log2(view.perPoint * 48_000)
        let wanted = Int(exact.rounded(.down))
        // The next zoom each way is drawn as it comes near, and one more tile
        // each side before it's needed.
        let part = exact - Double(wanted)
        let near = part > 0.6 ? wanted + 1 : part < 0.4 ? wanted - 1 : wanted
        for zoom in Set([wanted, near]) {
            let seen = across(zoom)
            let end = Int((peaks.length / key(zoom, 0).seconds).rounded(.up))
            // a stem can end before what's in view begins
            let from = max(0, seen.lowerBound - 1)
            for index in from..<max(from, min(end, seen.upperBound + 1)) {
                store.request(key(zoom, index), of: peaks, now: zoom == wanted && seen.contains(index))
            }
        }
        if drawn == nil || across(wanted).allSatisfy({ store.image(key(wanted, $0)) != nil }) { drawn = wanted }
        // Stretched a long way it would take a lot of tiles to cover the view.
        if abs(drawn! - wanted) > 3 { drawn = wanted }
        let zoom = drawn!
        for index in across(zoom) {
            let key = key(zoom, index)
            if used == tiles.count {
                let tile = CALayer()
                layer?.addSublayer(tile)
                tiles.append(tile)
            }
            let tile = tiles[used]
            let image = store.image(key)
            if tile.contents as AnyObject? !== image { tile.contents = image }
            tile.isHidden = false
            // on whole pixels, or there's a faint line between two
            let edge = { (index: Int) in (self.view.x(Double(index) * key.seconds) * scale).rounded() / scale }
            tile.frame = CGRect(x: edge(index), y: 0, width: edge(index + 1) - edge(index), height: bounds.height)
            used += 1
        }
    }
}

/// A menu item that does what it's given.
final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, isOn: Bool = false, colour: String? = nil, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(act), keyEquivalent: "")
        target = self
        state = isOn ? .on : .off
        if let colour {
            image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [NSColor(cgColor: .hex(colour))!]))
        }
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    @objc private func act() { run() }
}

// MARK: In SwiftUI

/// Reading the view's place here, rather than in what's round it, means only
/// these are worked out again as it scrolls.
struct Ruler: View {
    let document: Document

    var body: some View {
        let view = document.view
        let _ = (document.transport.loop, document.lastLoop, document.notes.map(\.isDone))
        Part(place: [view.start, view.perPoint, view.length]) {
            RulerView(document)
        } update: {
            $0.refresh()
        }
    }
}

/// Somewhere with nothing in it that still moves the playhead.
struct Seeker: View {
    let document: Document

    var body: some View {
        Part(place: []) {
            SeekingView(document)
        } update: { _ in
        }
    }
}

struct Waveform: View {
    let document: Document
    let stem: Document.Stem
    let colour: String?

    var body: some View {
        let view = document.view
        let peaks = document.peaks(of: stem)
        // tiles are of the track's part, not of the file
        let media =
            stem.isPart
            ? "\(stem.source) \(stem.clip?.id ?? "") \(stem.start) \(stem.clip?[.mediaStart]?.value ?? 0) \(stem.end)"
            : stem.source
        Part(place: [view.start, view.perPoint, view.length]) {
            WaveView(document)
        } update: {
            $0.show(peaks, of: media, colour: colour)
        }
    }
}

struct Part<V: NSView>: NSViewRepresentable {
    /// Only so that SwiftUI sees it change.
    let place: [Double]
    let make: () -> V
    let update: (V) -> Void

    func makeNSView(context: Context) -> V { make() }
    func updateNSView(_ view: V, context: Context) { update(view) }
}
