import AppKit
import SwiftUI

/// A stem type's picture. macOS has none of drums, so some are drawn here.
enum StemIcon {
    static func image(_ name: String) -> Image {
        drawn[name].map { Image(nsImage: $0) } ?? Image(systemName: name)
    }

    private static let drawn = ["snare": template(snare), "hihat": template(hihat)]

    private static func template(_ draw: @escaping @Sendable () -> Void) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: true) { _ in
            NSColor.black.set()
            draw()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func line(_ points: [(Double, Double)], _ width: Double = 1.3) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: points[0].0, y: points[0].1))
        for point in points.dropFirst() { path.line(to: NSPoint(x: point.0, y: point.1)) }
        (path.lineWidth, path.lineCapStyle, path.lineJoinStyle) = (width, .round, .round)
        path.stroke()
    }

    /// A shallow drum from the side, with a pair of sticks on it.
    private static func snare() {
        let head = NSBezierPath(ovalIn: NSRect(x: 1.5, y: 5.5, width: 15, height: 4.5))
        head.lineWidth = 1.3
        head.stroke()
        let shell = NSBezierPath()
        shell.move(to: NSPoint(x: 1.5, y: 7.75))
        shell.line(to: NSPoint(x: 1.5, y: 12))
        shell.curve(
            to: NSPoint(x: 16.5, y: 12), controlPoint1: NSPoint(x: 1.5, y: 15.2),
            controlPoint2: NSPoint(x: 16.5, y: 15.2))
        shell.line(to: NSPoint(x: 16.5, y: 7.75))
        shell.lineWidth = 1.3
        shell.stroke()
        for (x, y) in [(5.5, 9.8), (9, 10), (12.5, 9.8)] { line([(x, y), (x, y + 4)], 1) }
        line([(2.5, 1), (9, 7.2)])
        line([(15.5, 1), (10.5, 6.2)])
    }

    /// Two cymbals, a little apart, on a stand with its legs out.
    private static func hihat() {
        line([(9, 0.8), (9, 11.5)])
        line([(4.5, 15.2), (9, 11.5), (13.5, 15.2)])
        for (edge, middle) in [(5.2, 2.0), (6.8, 10.0)] {
            let cymbal = NSBezierPath()
            cymbal.move(to: NSPoint(x: 1, y: edge))
            cymbal.curve(
                to: NSPoint(x: 17, y: edge), controlPoint1: NSPoint(x: 7, y: middle),
                controlPoint2: NSPoint(x: 11, y: middle))
            cymbal.close()
            cymbal.fill()
        }
    }
}

extension Label where Title == Text, Icon == Image {
    init(_ title: String, stem icon: String) {
        self.init {
            Text(title)
        } icon: {
            StemIcon.image(icon)
        }
    }
}

extension Button where Label == SwiftUI.Label<Text, Image> {
    init(_ title: String, stem icon: String, action: @escaping @MainActor () -> Void) {
        self.init(action: action) { SwiftUI.Label(title, stem: icon) }
    }
}
