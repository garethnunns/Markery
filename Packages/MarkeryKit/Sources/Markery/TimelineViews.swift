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

    func x(of event: NSEvent) -> Double { convert(event.locationInWindow, from: nil).x }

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
        if isSideways == nil, across != 0 || down != 0 { isSideways = abs(across) > abs(down) }
        guard isSideways == true else { return super.scrollWheel(with: event) }
        view.scroll(-across * (event.hasPreciseScrollingDeltas ? 1 : 10))
    }

    // MARK: Keys

    @objc func delete(_ sender: Any?) { document.removeMarkers() }
    override func selectAll(_ sender: Any?) { document.chooseAllMarkers() }

    override func keyDown(with event: NSEvent) {
        let far: Int64 = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.specialKey {
        case .leftArrow? where !document.chosenMarkers.isEmpty: document.nudgeMarkers(frames: -far)
        case .rightArrow? where !document.chosenMarkers.isEmpty: document.nudgeMarkers(frames: far)
        case .delete?, .deleteForward?, .backspace?: document.removeMarkers()
        default:
            if event.keyCode == 53 { document.chosenMarkers = [] } else { super.keyDown(with: event) }
        }
    }
}

/// Moves the playhead to where it's pressed or dragged.
class SeekingView: TimelinePart {
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        mouseDragged(with: event)
    }

    override func mouseDragged(with event: NSEvent) { document.transport.scrub = place(event) }

    override func mouseUp(with event: NSEvent) {
        document.transport.scrub = nil
        document.transport.seek(to: place(event))
    }

    private func place(_ event: NSEvent) -> Double { min(max(0, view.seconds(x(of: event))), document.length) }
}

final class RulerView: SeekingView {
    private static let steps = [0.01, 0.05, 0.1, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]

    override func draw(_ dirty: NSRect) {
        guard view.length > 0 else { return }
        let step = Self.steps.first { $0 / view.perPoint > 70 } ?? 7200
        let first = Int((view.start / step).rounded(.down))
        let last = Int(((view.start + view.span) / step).rounded(.up))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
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

    func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var used = 0
        defer { for layer in tiles[used...] { layer.isHidden = true } }
        guard let peaks, let media, let scale = window?.backingScaleFactor, bounds.height > 0, bounds.width > 1,
            view.length > 0
        else { return }

        func key(_ zoom: Int, _ index: Int) -> TileKey {
            TileKey(media: media, colour: colour, height: bounds.height, scale: scale, zoom: zoom, index: index)
        }
        func across(_ zoom: Int) -> Range<Int> {
            let seconds = key(zoom, 0).seconds
            let end = min(view.start + view.span, peaks.length)
            let first = Int(view.start / seconds)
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
            for index in max(0, seen.lowerBound - 1)..<max(1, min(end, seen.upperBound + 1)) {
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

// MARK: In SwiftUI

/// Reading the view's place here, rather than in what's round it, means only
/// these are worked out again as it scrolls.
struct Ruler: View {
    let document: Document

    var body: some View {
        let view = document.view
        Part(place: [view.start, view.perPoint, view.length]) {
            RulerView(document)
        } update: {
            $0.needsDisplay = true
        }
    }
}

struct Waveform: View {
    let document: Document
    let media: String
    let colour: String?

    var body: some View {
        let view = document.view
        let peaks = document.peaks[media]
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
