import Foundation
import Sparkle
import Testing

@testable import Markery

@MainActor @Test func aShowIsntInterruptedByAnUpdate() throws {
    let updates = Updates.shared
    defer { updates.isBusy = { false } }
    // a test isn't the app, so it has nowhere to look
    updates.start()
    #expect(updates.updater == nil)
    #expect(updates.canLook(isAsked: false, isBusy: false) && !updates.canLook(isAsked: false, isBusy: true))
    #expect(updates.canLook(isAsked: true, isBusy: true), "it's what was asked for")
}
