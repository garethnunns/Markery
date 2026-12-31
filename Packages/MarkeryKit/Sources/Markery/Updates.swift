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

    func start() {
        guard controller == nil, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        controller = SPUStandardUpdaterController(updaterDelegate: self, userDriverDelegate: nil)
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

struct UpdateSettings: View {
    @State private var isOn = Updates.shared.updater?.automaticallyChecksForUpdates ?? false

    var body: some View {
        if let updater = Updates.shared.updater {
            Section {
                Toggle("Look for updates once a day", isOn: $isOn)
                    .onChange(of: isOn) { updater.automaticallyChecksForUpdates = isOn }
            } footer: {
                Text("Not while a track is playing, or in show mode. Nothing is installed until you say so.")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
