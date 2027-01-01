import MarkeryEngine
import MarkeryModel
import SwiftUI

extension Color {
    /// `#RRGGBB`, as in a project.
    init(hex: String) {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0x808080
        self.init(
            .sRGB, red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255)
    }
}

/// "3:07", or "3:07.4" with places.
func clock(_ seconds: Double, places: Int = 0) -> String {
    let parts = places == 0 ? 1 : places == 1 ? 10 : 100
    // a hair more, as 0.29 is a little less than that when it's multiplied
    let total = Int((max(0, seconds) * Double(parts) + 1e-6).rounded(.down))
    let text = String(format: "%d:%02d", total / parts / 60, total / parts % 60)
    return places == 0 ? text : text + String(format: ".%0\(places)d", total % parts)
}

/// A fader's travel, from 0 to 1, and the gain it stands for: 6 dB at the top,
/// and silence at the bottom rather than -60.
enum Fader {
    static func gain(at travel: Double) -> Double { travel <= 0 ? 0 : pow(10, (travel * 66 - 60) / 20) }
    static func travel(for gain: Double) -> Double {
        gain <= 0 ? 0 : min(max(0, (20 * log10(gain) + 60) / 66), 1)
    }
    static func text(_ gain: Double) -> String {
        guard gain > 0.001 else { return "-∞" }
        let db = 20 * log10(gain)
        return abs(db) < 0.05 ? "0.0" : String(format: "%+.1f", db)
    }
}

/// A slider for a gain. Double-clicking it puts it at 0 dB.
struct LevelSlider: NSViewRepresentable {
    let name: String
    @Binding var gain: Double
    var size = NSControl.ControlSize.regular

    final class Slider: NSSlider {
        var moved: (Double) -> Void = { _ in }

        override func mouseDown(with event: NSEvent) {
            guard event.clickCount == 2, isEnabled else { return super.mouseDown(with: event) }
            doubleValue = Fader.travel(for: 1)
            moved(1)
        }
        @objc func slid() { moved(Fader.gain(at: doubleValue)) }
    }

    func makeNSView(context: Context) -> Slider {
        let slider = Slider(value: 0, minValue: 0, maxValue: 1, target: nil, action: #selector(Slider.slid))
        slider.target = slider
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return slider
    }

    func updateNSView(_ slider: Slider, context: Context) {
        slider.moved = { gain = $0 }
        slider.controlSize = size
        slider.isEnabled = context.environment.isEnabled
        slider.doubleValue = Fader.travel(for: gain)
        slider.setAccessibilityLabel(name)
    }
}

/// A name that's changed by double-clicking it, or from a menu.
struct Name: View {
    let text: String
    @Binding var isEditing: Bool
    /// Not where rows are dragged: waiting for a second click would keep the
    /// press from the list.
    var takesClicks = true
    let rename: (String) -> Void
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        if isEditing {
            TextField("Name", text: $draft)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onAppear { draft = text }
                // A list keeps the keys if it's asked for them as the field appears.
                .task {
                    try? await Task.sleep(for: .milliseconds(50))
                    isFocused = true
                }
                .onSubmit(finish)
                .onExitCommand { isEditing = false }
                .onChange(of: isFocused) { if !isFocused { finish() } }
        } else {
            let shown = Text(text).lineLimit(1).truncationMode(.middle)
            if takesClicks { shown.onTapGesture(count: 2) { isEditing = true } } else { shown }
        }
    }

    private func finish() {
        guard isEditing else { return }
        isEditing = false
        if draft != text { rename(draft) }
    }
}

extension View {
    /// A tooltip with the shortcut its menu item has, so that the two can't
    /// differ.
    func help(_ text: String, as action: Selector) -> some View {
        let keys = NSApp?.mainMenu.flatMap { Shortcut.of(action, in: $0) }
        return help(keys.map { "\(text) (\($0))" } ?? text)
    }
}

@MainActor enum Shortcut {
    static func of(_ action: Selector, in menu: NSMenu) -> String? {
        for item in menu.items {
            if let inside = item.submenu {
                if let found = of(action, in: inside) { return found }
            } else if item.action == action, let keys = text(item) {
                return keys
            }
        }
        return nil
    }

    static func text(_ item: NSMenuItem) -> String? {
        guard !item.keyEquivalent.isEmpty else { return nil }
        let marks: [(NSEvent.ModifierFlags, String)] = [
            (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
        ]
        let held = marks.filter { item.keyEquivalentModifierMask.contains($0.0) }.map(\.1).joined()
        let names = [
            " ": "Space", "\r": "Return", "\u{F700}": "↑", "\u{F701}": "↓", "\u{F702}": "←", "\u{F703}": "→",
            "\u{F729}": "Home",
        ]
        return held + (names[item.keyEquivalent] ?? item.keyEquivalent.uppercased())
    }
}
