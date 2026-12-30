import AppKit
import Observation

/// Whether windows are light or dark. It's for this Mac, not the project.
enum Look: String, CaseIterable {
    case system, light, dark

    var name: String { rawValue.capitalized }
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

@MainActor @Observable final class Looks {
    static let shared = Looks()
    var chosen = UserDefaults.standard.string(forKey: "appearance").flatMap(Look.init) ?? .system {
        didSet {
            UserDefaults.standard.set(chosen.rawValue, forKey: "appearance")
            use()
        }
    }
    func use() { NSApp?.appearance = chosen.appearance }
}
