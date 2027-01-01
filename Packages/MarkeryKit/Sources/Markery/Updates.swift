import AppKit
import Sparkle
import SwiftUI

/// Finds and installs newer versions of Markery, with Sparkle. An update has to
/// be signed with Markery's own key, whose other half is in the app's
/// Info.plist, so it doesn't matter who it came by.
@MainActor final class Updates: NSObject, SPUUpdaterDelegate {
    static let shared = Updates()
    /// Whether anything's playing or in show mode, which it never interrupts.
    var isBusy: () -> Bool = { false }
    private var controller: SPUStandardUpdaterController?

    /// Only the app itself: a build run without its Info.plist has nowhere to
    /// look.
    var updater: SPUUpdater? { controller?.updater }

    /// Whether to look as Markery opens.
    var looksOnLaunch: Bool {
        get { defaults.object(forKey: "looksForUpdates") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "looksForUpdates") }
    }
    private let defaults = UserDefaults.standard

    func start() {
        guard controller == nil, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        controller = SPUStandardUpdaterController(updaterDelegate: self, userDriverDelegate: nil)
        // Sparkle's own way is by the day, and asks first.
        updater?.automaticallyChecksForUpdates = false
        if looksOnLaunch { updater?.checkForUpdatesInBackground() }
    }

    @objc func check(_ sender: Any?) { controller?.checkForUpdates(sender) }

    func canLook(isAsked: Bool, isBusy: Bool) -> Bool { isAsked || !isBusy }

    nonisolated func updater(_ updater: SPUUpdater, mayPerform check: SPUUpdateCheck) throws {
        let isAsked = check == .updates
        try MainActor.assumeIsolated {
            guard canLook(isAsked: isAsked, isBusy: isBusy()) else { throw CocoaError(.userCancelled) }
        }
    }
}

extension Updates: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool { updater?.canCheckForUpdates == true }
}

/// Says what's new the first time a newer version is opened.
enum ReleaseNotes {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    /// Whether this is newer than the one that was here last. A Mac that has
    /// only just had Markery put on it has nothing to compare it with. Asked
    /// before anything's opened, as that leaves a `person`.
    static func areNew(_ version: String, _ defaults: UserDefaults) -> Bool {
        let last = defaults.string(forKey: "lastVersion")
        defaults.set(version, forKey: "lastVersion")
        // 0.2.0 and before didn't say which they were
        guard let last else { return defaults.string(forKey: "person") != nil }
        return version.compare(last, options: .numeric) == .orderedDescending
    }
}

struct UpdateSettings: View {
    @State private var isOn = Updates.shared.looksOnLaunch

    var body: some View {
        if Updates.shared.updater != nil {
            Section {
                Toggle("Look for updates on launch", isOn: $isOn)
                    .onChange(of: isOn) { Updates.shared.looksOnLaunch = isOn }
            } footer: {
                Text("Nothing is installed until you say so.").settingsNote()
            }
        }
    }
}
