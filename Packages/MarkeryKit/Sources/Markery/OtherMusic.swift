import AppKit
import SwiftUI

/// Turns Spotify and Music down while Markery plays, and back up afterwards. All
/// the way down pauses them.
@MainActor @Observable final class OtherMusic {
    /// Another app that plays music, and its own volume from 0 to 100.
    struct Player: Sendable {
        var name: String
        /// Nil if it isn't open.
        var volume: @Sendable () throws -> Int?
        var set: @Sendable (Int) throws -> Void
        var isPlaying: @Sendable () throws -> Bool
        /// Plays, or pauses.
        var play: @Sendable (Bool) throws -> Void
        /// Whether macOS lets Markery, having asked if it hasn't yet. It waits
        /// for the answer.
        var isAllowed: @Sendable () -> Bool = { true }
    }

    static let shared = OtherMusic(
        .standard,
        [.app("Spotify", "com.spotify.client", suite: "spfy"), .app("Music", "com.apple.Music", suite: "hook")])

    var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            defaults.set(isOn, forKey: "turnsMusicDown")
            problem = nil
            // so that macOS asks now, and not as a show starts
            if isOn { ask() }
            follow()
        }
    }
    /// How far down, from 0 for paused to 1 for as loud as it was.
    var level: Double { didSet { defaults.set(level, forKey: "turnsMusicDownTo") } }
    private(set) var problem: String?

    private let defaults: UserDefaults
    private let players: [Player]
    private let pause: Duration
    /// The windows that are playing.
    @ObservationIgnored private var playing: Set<ObjectIdentifier> = []
    @ObservationIgnored private var isDown = false
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    /// What each was at before, what it was last set to, and whether it's been
    /// paused, by name.
    @ObservationIgnored private var turned: [String: (was: Int, now: Int, isPaused: Bool)] = [:]

    /// `pause` is how long each of the ten steps of a fade is.
    init(_ defaults: UserDefaults, _ players: [Player], pause: Duration = .milliseconds(40)) {
        (self.defaults, self.players, self.pause) = (defaults, players, pause)
        isOn = defaults.bool(forKey: "turnsMusicDown")
        level = defaults.object(forKey: "turnsMusicDownTo") as? Double ?? 0.2
    }

    func set(_ who: AnyObject, isPlaying: Bool) {
        if isPlaying { playing.insert(ObjectIdentifier(who)) } else { playing.remove(ObjectIdentifier(who)) }
        follow()
    }

    private func follow() {
        let goesDown = isOn && !playing.isEmpty
        guard goesDown != isDown else { return }
        isDown = goesDown
        let last = work
        last?.cancel()
        work = Task {
            await last?.value
            // going to another place in the track isn't stopping
            if !goesDown { try? await Task.sleep(for: pause * 12) }
            for player in players where !Task.isCancelled { await fade(player, down: goesDown) }
        }
    }

    private func fade(_ player: Player, down: Bool) async {
        do {
            guard let from = try await Self.away(player.volume) else {
                turned[player.name] = nil
                return
            }
            let to: Int
            if down {
                let was = turned[player.name]?.was ?? from
                turned[player.name] = (was, from, turned[player.name]?.isPaused ?? false)
                to = Int((Double(was) * level).rounded())
            } else {
                // Somebody has changed it since, so it's theirs. Spotify can be
                // one out from what it was set to.
                guard let there = turned[player.name], abs(there.now - from) <= 2 else {
                    turned[player.name] = nil
                    return
                }
                to = there.was
                if there.isPaused {
                    try await Self.away { try player.play(true) }
                    turned[player.name]?.isPaused = false
                }
            }
            for step in 1...10 where from != to {
                if Task.isCancelled { return }
                let next = from + (to - from) * step / 10
                try await Self.away { try player.set(next) }
                turned[player.name]?.now = next
                try? await Task.sleep(for: pause)
            }
            if !down {
                turned[player.name] = nil
            } else if level == 0, try await Self.away(player.isPlaying) {
                // One that wasn't playing isn't played afterwards.
                turned[player.name]?.isPaused = true
                try await Self.away { try player.play(false) }
            }
        } catch {
            problem =
                (error as NSError).code == Int(errAEEventNotPermitted)
                ? Self.refused(player) : "\(player.name) couldn't be turned down."
        }
    }

    private static func refused(_ player: Player) -> String {
        "To let Markery turn \(player.name) down, open System Settings, then Privacy & Security, then Automation."
    }

    /// Straight back to where they were, as Markery is quitting.
    func putBack() {
        work?.cancel()
        for player in players {
            guard let there = turned[player.name], let now = try? player.volume(), abs(there.now - now) <= 2 else {
                continue
            }
            try? player.set(there.was)
            if there.isPaused { try? player.play(true) }
        }
        turned = [:]
    }

    private func ask() {
        Task {
            for player in players {
                if (try? await Self.away(player.isAllowed)) == false { problem = Self.refused(player) }
            }
        }
    }

    /// The other app can take a while to answer.
    private nonisolated static func away<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached { try work() }.value
    }
}

extension OtherMusic.Player {
    /// One that's scripted as Music is, with a volume for the app. `suite` is
    /// what its own commands start with.
    static func app(_ name: String, _ id: String, suite: String) -> Self {
        @Sendable func send(
            _ kind: String, in suite: String = "core", _ property: String? = nil, _ value: Int? = nil
        ) throws -> NSAppleEventDescriptor? {
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { return nil }
            let event = NSAppleEventDescriptor(
                eventClass: code(suite), eventID: code(kind), targetDescriptor: .init(bundleIdentifier: id),
                returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            if let property {
                let one = NSAppleEventDescriptor.record()
                one.setDescriptor(.init(typeCode: code("prop")), forKeyword: code("want"))
                one.setDescriptor(.null(), forKeyword: code("from"))
                one.setDescriptor(.init(enumCode: code("prop")), forKeyword: code("form"))
                one.setDescriptor(.init(typeCode: code(property)), forKeyword: code("seld"))
                event.setParam(one.coerce(toDescriptorType: code("obj "))!, forKeyword: code("----"))
            }
            if let value { event.setParam(.init(int32: Int32(value)), forKeyword: code("data")) }
            let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 5)
            if let error = reply.paramDescriptor(forKeyword: code("errn"))?.int32Value, error != 0 {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(error))
            }
            return reply.paramDescriptor(forKeyword: code("----"))
        }
        return .init(
            name: name, volume: { try send("getd", "pVol").map { Int($0.int32Value) } },
            set: { _ = try send("setd", "pVol", $0) },
            isPlaying: { try send("getd", "pPlS")?.enumCodeValue == code("kPSP") },
            play: { _ = try send($0 ? "Play" : "Paus", in: suite) },
            isAllowed: {
                let target = NSAppleEventDescriptor(bundleIdentifier: id)
                // It only asks about an app that's open.
                return AEDeterminePermissionToAutomateTarget(target.aeDesc, code("core"), code("setd"), true)
                    != OSStatus(errAEEventNotPermitted)
            })
    }
}

private func code(_ text: String) -> FourCharCode { text.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }

struct OtherMusicSettings: View {
    @Bindable var music = OtherMusic.shared

    var body: some View {
        Section {
            Toggle("Turn down Spotify and Music while Markery plays", isOn: $music.isOn)
            if music.isOn {
                LabeledContent("Down to") {
                    HStack {
                        Slider(value: $music.level, in: 0...0.8) { Text("Down to") }.labelsHidden()
                        Text(
                            music.level == 0 ? "Paused" : music.level.formatted(.percent.precision(.fractionLength(0)))
                        )
                        .monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                }
            }
        } footer: {
            Text(
                music.problem
                    ?? "They go back to where they were when it stops. macOS asks you to allow it the first time."
            )
            .settingsNote(music.problem == nil ? .secondary : .orange)
        }
    }
}
