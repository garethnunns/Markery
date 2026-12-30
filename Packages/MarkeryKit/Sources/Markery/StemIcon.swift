import AppKit
import SwiftUI

/// A stem type's picture. macOS has none of a snare, so that's drawn here.
enum StemIcon {
    static func image(_ name: String) -> Image {
        name == "snare" ? Image(nsImage: snare) : Image(systemName: name)
    }

    /// A shallow drum, in a line as heavy as the others'.
    private static let snare: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 14), flipped: true) { _ in
            NSColor.black.set()
            let drum = NSBezierPath(ovalIn: NSRect(x: 1.7, y: 2.6, width: 14.6, height: 4.6))
            drum.move(to: NSPoint(x: 1.7, y: 4.9))
            drum.line(to: NSPoint(x: 1.7, y: 9.5))
            drum.curve(
                to: NSPoint(x: 16.3, y: 9.5), controlPoint1: NSPoint(x: 1.7, y: 12.6),
                controlPoint2: NSPoint(x: 16.3, y: 12.6))
            drum.line(to: NSPoint(x: 16.3, y: 4.9))
            drum.lineWidth = 1.25
            drum.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()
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
