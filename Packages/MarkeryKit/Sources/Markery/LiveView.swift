import AppKit
import MarkeryModel
import SwiftUI

/// Something drawn from where the playhead is, again for each frame while it
/// plays. AppKit's: as text in SwiftUI, each change would lay out the window.
class LiveView: NSView {
    let document: Document
    private var link: CADisplayLink?
    /// How often it's drawn, which costs what it's worth.
    var rate: Float { 30 }

    init(_ document: Document) {
        self.document = document
        super.init(frame: .zero)
        clipsToBounds = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// The link keeps hold of this, so it goes when the window does.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        link = displayLink(target: self, selector: #selector(tick))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
        link?.add(to: .main, forMode: .common)
        refresh()
    }

    func refresh() {
        link?.isPaused = !document.transport.isPlaying
        needsDisplay = true
    }

    @objc private func tick() { needsDisplay = true }

    override func draw(_ dirty: NSRect) { draw(at: document.transport.position) }

    func draw(at position: Double) {}

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    /// One line of text, made smaller if it's too wide, then cut short. It's
    /// never less than `least` of its size, and answers how wide it came out.
    @discardableResult static func write(
        _ text: String, in place: CGRect, size: Double, weight: NSFont.Weight = .regular,
        colour: NSColor = .labelColor, align: NSTextAlignment = .left,
        least: Double = 0.5
    ) -> Double {
        guard !text.isEmpty, place.width > 4, size >= 4 else { return 0 }
        let style = NSMutableParagraphStyle()
        (style.alignment, style.lineBreakMode) = (align, .byTruncatingTail)
        func with(_ size: Double) -> [NSAttributedString.Key: Any] {
            [
                .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: colour,
                .paragraphStyle: style,
            ]
        }
        let text = text as NSString
        var fonts = with(size)
        var wide = text.size(withAttributes: fonts).width
        if wide > place.width {
            fonts = with(max(size * least, size * place.width / wide * 0.98))
            wide = text.size(withAttributes: fonts).width
        }
        let height = text.size(withAttributes: fonts).height
        text.draw(
            in: CGRect(x: place.minX, y: place.midY - height / 2, width: place.width, height: height),
            withAttributes: fonts)
        return min(wide, place.width)
    }
}

/// The lanes a live view goes by. What's chosen is kept on this Mac, by the
/// lanes' ids, which no two projects share.
struct LiveLanes: Equatable {
    let key: String
    /// Whether it has cue stacks and drums unless they're turned off. Their
    /// hits come too quickly to count down to.
    let hasHits: Bool
    private var chosen: [String: Bool]

    init(_ key: String, hasHits: Bool, defaults: UserDefaults = .standard) {
        (self.key, self.hasHits) = (key, hasHits)
        chosen = defaults.dictionary(forKey: key) as? [String: Bool] ?? [:]
    }

    func has(_ lane: Lane) -> Bool {
        let isHits = lane.isStack || StemType.kit.contains(lane.item[.stemType] ?? "")
        return chosen[lane.id] ?? (hasHits || !isHits)
    }

    mutating func set(_ isOn: Bool, _ lane: Lane, defaults: UserDefaults = .standard) {
        chosen[lane.id] = isOn
        defaults.set(chosen, forKey: key)
    }
}

/// Which lanes, in the corner of a live view.
struct LiveLanesMenu: View {
    let document: Document
    @Binding var lanes: LiveLanes

    var body: some View {
        Menu {
            ForEach(document.markerLanes) { lane in
                Toggle(lane.name, isOn: Binding(get: { lanes.has(lane) }, set: { lanes.set($0, lane) }))
            }
        } label: {
            Label("Lanes", systemImage: "line.3.horizontal.decrease")
        }
        .menuStyle(.button).menuIndicator(.hidden).labelStyle(.iconOnly).buttonStyle(.borderless).fixedSize()
        .help("Which lanes to show").padding(8).disabled(document.markerLanes.isEmpty)
    }
}
