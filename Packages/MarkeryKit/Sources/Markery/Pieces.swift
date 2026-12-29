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

/// "3:07", or "3:07.4".
func clock(_ seconds: Double, tenths: Bool = false) -> String {
    let total = Int((max(0, seconds) * 10).rounded(.down))
    let (minutes, rest) = (total / 600, total % 600)
    let text = "\(minutes):" + (rest < 100 ? "0" : "") + "\(rest / 10)"
    return tenths ? text + ".\(rest % 10)" : text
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

/// A name that's changed by double-clicking it, or from a menu.
struct Name: View {
    let text: String
    @Binding var isEditing: Bool
    let rename: (String) -> Void
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        if isEditing {
            TextField("Name", text: $draft)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onAppear {
                    draft = text
                    isFocused = true
                }
                .onSubmit(finish)
                .onExitCommand { isEditing = false }
                .onChange(of: isFocused) { if !isFocused { finish() } }
        } else {
            Text(text).lineLimit(1).truncationMode(.middle)
                .onTapGesture(count: 2) { isEditing = true }
        }
    }

    private func finish() {
        guard isEditing else { return }
        isEditing = false
        if draft != text { rename(draft) }
    }
}

struct Waveform: View {
    let peaks: Peaks?
    let colour: Color
    /// The whole width, in seconds.
    let length: Double

    var body: some View {
        Canvas { context, size in
            guard let peaks, length > 0, size.width > 0 else { return }
            let perPoint = length / size.width
            var path = Path()
            for x in stride(from: 0, to: size.width, by: 1) {
                let start = x * perPoint
                if start >= peaks.length { break }
                let tall = max(1, min(1, Double(peaks.loudest(from: start, to: start + perPoint))) * size.height)
                path.addRect(CGRect(x: x, y: (size.height - tall) / 2, width: 1, height: tall))
            }
            context.fill(path, with: .color(colour))
        }
    }
}
