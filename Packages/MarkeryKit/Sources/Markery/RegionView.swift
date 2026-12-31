import AppKit
import MarkeryModel
import SwiftUI

/// The block a stem's waveform sits in, as long as its audio, with its name
/// along the top.
final class RegionView: SeekingView {
    static let titleHeight = 16.0

    private let body = CALayer()
    private let title = CALayer()
    private let name = CATextLayer()
    private var text = ""
    private var colour = Colours.plain
    private var range = 0.0..<0.0
    /// Only a tint over the window, for a waveform with colours of its own. A
    /// darker shade of a grey stem is as good as black.
    private var isTinted = false

    override init(_ document: Document) {
        super.init(document)
        body.cornerRadius = 4
        body.borderWidth = 1
        body.masksToBounds = true
        name.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        name.fontSize = 11
        name.truncationMode = .end
        body.addSublayer(title)
        body.addSublayer(name)
        layer?.addSublayer(body)
    }

    func show(_ text: String, colour: String, range: Range<Double>, isTinted: Bool) {
        (self.text, self.colour, self.range, self.isTinted) = (text, colour, range, isTinted)
        refresh()
    }

    override func layout() {
        super.layout()
        refresh()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    private func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // Its ends are kept just out of sight, so a track that's zoomed in on
        // isn't a layer a mile long.
        let start = max(view.x(range.lowerBound), -20)
        let end = min(view.x(range.upperBound), bounds.width + 20)
        body.isHidden = range.isEmpty || end <= start
        guard !body.isHidden else { return }
        body.frame = CGRect(x: start, y: 1, width: max(2, end - start), height: bounds.height - 2)
        let isLight = isLight
        body.backgroundColor =
            isTinted
            ? CGColor.hex(colour).copy(alpha: 0.14)
            : .hex(isLight ? Colours.pale(colour, 0.18) : Colours.shade(colour, 0.32))
        body.borderColor = CGColor.hex(colour).copy(alpha: isLight ? 0.55 : 0.8)
        let hasTitle = !text.isEmpty
        title.isHidden = !hasTitle
        name.isHidden = !hasTitle
        title.frame = CGRect(x: 0, y: 0, width: body.bounds.width, height: Self.titleHeight)
        title.backgroundColor = .hex(isLight ? Colours.pale(colour, 0.42) : Colours.shade(colour, 0.6))
        name.foregroundColor = .hex(isLight ? Colours.regionNameLight : Colours.regionName)
        // The name stays in sight while any of it is.
        let left = max(start, 0) - start + 7
        name.string = text
        name.contentsScale = window?.backingScaleFactor ?? 2
        name.frame = CGRect(x: left, y: 1, width: max(0, min(end, bounds.width) - start - left - 4), height: 14)
    }

    // The stem's name is beside it already.
    override func isAccessibilityElement() -> Bool { false }
}

struct Region: View {
    let document: Document
    let name: String
    let colour: String
    let range: Range<Double>

    var body: some View {
        let view = document.view
        let isTinted = document.isColoured
        Part(place: [view.start, view.perPoint, view.length]) {
            RegionView(document)
        } update: {
            $0.show(name, colour: colour, range: range, isTinted: isTinted)
        }
    }
}
