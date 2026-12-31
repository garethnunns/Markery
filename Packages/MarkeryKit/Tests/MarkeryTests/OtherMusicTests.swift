import Foundation
import Synchronization
import Testing

@testable import Markery

/// A made-up music app.
private final class Radio: Sendable {
    let volume = Mutex<Int?>(80)
    let isPlaying = Mutex(true)
    var plays: Bool { isPlaying.withLock { $0 } }
    var now: Int? { volume.withLock { $0 } }
    var player: OtherMusic.Player {
        .init(
            name: "Radio", volume: { self.now }, set: { new in self.volume.withLock { $0 = new } },
            isPlaying: { self.plays }, play: { new in self.isPlaying.withLock { $0 = new } })
    }
}

@MainActor @Test func otherMusicIsTurnedDown() async throws {
    let name = "markery-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let radio = Radio()
    let music = OtherMusic(defaults, [radio.player], pause: .milliseconds(1))
    let (one, two) = (NSObject(), NSObject())

    // not unless it's asked for
    music.set(one, isPlaying: true)
    await music.work?.value
    #expect(radio.now == 80)

    music.isOn = true
    music.level = 0.25
    await music.work?.value
    #expect(radio.now == 20 || radio.now == 16)
    // it's down until the last of them stops
    music.set(two, isPlaying: true)
    music.set(one, isPlaying: false)
    await music.work?.value
    #expect(radio.now != 80)
    music.set(two, isPlaying: false)
    await music.work?.value
    #expect(radio.now == 80)

    // starting again on the way up still goes back to where it was
    music.set(one, isPlaying: true)
    await music.work?.value
    #expect(radio.now == 20)
    music.set(one, isPlaying: false)
    music.set(one, isPlaying: true)
    await music.work?.value
    #expect(radio.now == 20)
    music.set(one, isPlaying: false)
    await music.work?.value
    #expect(radio.now == 80)

    // one that somebody has changed is left
    music.set(one, isPlaying: true)
    await music.work?.value
    radio.volume.withLock { $0 = 50 }
    music.set(one, isPlaying: false)
    await music.work?.value
    #expect(radio.now == 50)

    // and quitting doesn't leave it down
    music.set(one, isPlaying: true)
    await music.work?.value
    #expect(radio.now == 13)
    music.putBack()
    #expect(radio.now == 50)

    // one that isn't open is no trouble
    radio.volume.withLock { $0 = nil }
    music.set(one, isPlaying: false)
    music.set(one, isPlaying: true)
    await music.work?.value
    #expect(radio.now == nil && music.problem == nil)
}

@MainActor @Test func allTheWayDownPauses() async throws {
    let name = "markery-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let radio = Radio()
    let music = OtherMusic(defaults, [radio.player], pause: .milliseconds(1))
    let track = NSObject()
    func plays(_ isPlaying: Bool) async {
        music.set(track, isPlaying: isPlaying)
        await music.work?.value
    }
    music.isOn = true
    music.level = 0.2
    await plays(true)
    #expect(radio.plays && radio.now == 16)
    await plays(false)

    music.level = 0
    await plays(true)
    #expect(!radio.plays && radio.now == 0)
    // starting again straight away leaves it paused, and it still comes back
    music.set(track, isPlaying: false)
    await plays(true)
    #expect(!radio.plays && radio.now == 0)
    await plays(false)
    #expect(radio.plays && radio.now == 80)

    // quitting plays it again too
    await plays(true)
    #expect(!radio.plays)
    music.putBack()
    #expect(radio.plays && radio.now == 80)
    await plays(false)

    // one that was paused already stays paused
    radio.isPlaying.withLock { $0 = false }
    await plays(true)
    await plays(false)
    #expect(!radio.plays && radio.now == 80)
}
