import CoreMIDI
import Foundation
import MarkeryModel
import Synchronization

/// Listens for buttons being pressed somewhere else, by MIDI, OSC,
/// Art-Net and sACN.
public final class ControlReceiver: Sendable {
    public struct Settings: Equatable, Sendable {
        public enum Reach: String, CaseIterable, Sendable { case off, thisMac, network }
        public var hearsMIDI = false
        public var osc = Reach.off
        public var port: UInt16 = 8643
        public enum DMX: String, CaseIterable, Sendable { case off, artNet, sACN }
        public var dmx = DMX.off
        /// Art-Net counts them from 0, and sACN from 1.
        public var universe = 1
        /// The first channel, from 1, and how many there are after it.
        public var address = 1
        public var channels = 0
        public init() {}
    }

    public enum Message: Equatable, Sendable {
        /// Such as "note 1 60", "control 1 20" or "program 1 5", with the
        /// channel from 1. It's said once, as it's pressed.
        case midi(String)
        /// A control change, such as "control 1 7", and how far up it is, from 0
        /// to 1. It's said as well as the press it may be.
        case fader(String, Double)
        case osc(OSC.Message)
        /// A channel that has come up past half, from 0 for the first.
        case dmx(Int)
    }

    private struct State {
        var settings = Settings()
        var midi: MIDIControlInput?
        var osc: UDPInput?
        var dmx: DMXInput?
        var midiProblem: String?
        var oscProblem: String?
        var dmxProblem: String?
    }

    private let state = Mutex(State())
    /// With when it arrived, in seconds of the Mac's own clock.
    private let heard: @Sendable (Message, Double) -> Void

    public init(_ heard: @escaping @Sendable (Message, Double) -> Void) { self.heard = heard }

    /// Why it can't listen.
    public var problem: String? { state.withLock { $0.midiProblem ?? $0.oscProblem ?? $0.dmxProblem } }

    public func use(_ settings: Settings) {
        state.withLock { [heard] s in
            if settings.hearsMIDI != s.settings.hearsMIDI {
                (s.midi, s.midiProblem) = (nil, nil)
                if settings.hearsMIDI {
                    s.midi = MIDIControlInput { heard($0, $1) }
                    if s.midi == nil { s.midiProblem = "This Mac's MIDI isn't working." }
                }
            }
            if settings.osc != s.settings.osc || settings.port != s.settings.port {
                s.osc?.close()
                (s.osc, s.oscProblem) = (nil, nil)
                if settings.osc != .off {
                    do {
                        s.osc = try UDPInput("OSC", port: settings.port, isLocal: settings.osc == .thisMac) {
                            packet, _ in
                            let now = HostClock.now
                            for message in OSC.messages(in: packet) { heard(.osc(message), now) }
                        }
                    } catch { s.oscProblem = "\(error)" }
                }
            }
            let (new, old) = (settings, s.settings)
            if new.dmx != old.dmx || new.universe != old.universe || new.address != old.address
                || new.channels != old.channels
            {
                (s.dmx, s.dmxProblem) = (nil, nil)
                if new.dmx != .off {
                    do {
                        s.dmx = try DMXInput(
                            new.dmx, universe: new.universe, address: new.address, count: new.channels
                        ) { heard(.dmx($0), $1) }
                    } catch { s.dmxProblem = "\(error)" }
                }
            }
            s.settings = settings
        }
    }
}

/// Which controllers are held down, so each press is said once.
struct MIDIPresses {
    private var down: Set<String> = []

    /// What's pressed by a message on a channel, if anything is.
    mutating func press(_ status: UInt8, _ first: UInt8, _ second: UInt8) -> String? {
        let channel = Int(status & 15) + 1
        switch status >> 4 {
        case 9 where second > 0: return "note \(channel) \(first)"
        case 12: return "program \(channel) \(first)"
        case 11:
            // a button sends 127 and then 0, and a fader all that's between
            let name = "control \(channel) \(first)"
            guard second >= 64 else {
                down.remove(name)
                return nil
            }
            return down.insert(name).inserted ? name : nil
        default: return nil
        }
    }
}

/// All the MIDI inputs there are, as they come and go, and a destination of
/// our own for other apps.
private final class MIDIControlInput: @unchecked Sendable {
    // only set as it's made
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var destination = MIDIEndpointRef()
    private var sources: MIDISources?

    /// Each place it comes from has its own buttons.
    private final class Hearing: Sendable {
        private let presses = Mutex<[UInt: MIDIPresses]>([:])

        /// Core MIDI's thread is running already. Letting go of the lock here,
        /// before it takes it, is what hands this over.
        init() { presses.withLock { $0 = [:] } }

        func press(_ word: UInt32, from: UInt) -> String? {
            presses.withLock {
                $0[from, default: MIDIPresses()].press(
                    UInt8(word >> 16 & 0xFF), UInt8(word >> 8 & 0x7F), UInt8(word & 0x7F))
            }
        }
    }

    init?(_ heard: @escaping @Sendable (ControlReceiver.Message, Double) -> Void) {
        let hearing = Hearing()
        let read: MIDIReceiveBlock = { list, from in
            let from = UInt(bitPattern: from)
            for packet in list.unsafeSequence() {
                let stamp = packet.pointee.timeStamp
                let host = stamp == 0 ? HostClock.now : Double(stamp) * HostClock.secondsPerTick
                for word in packet.words() where word >> 28 == 2 {
                    let pressed = hearing.press(word, from: from)
                    if let pressed { heard(.midi(pressed), host) }
                    if word >> 20 & 15 == 11 {
                        let name = "control \((word >> 16 & 15) + 1) \(word >> 8 & 0x7F)"
                        heard(.fader(name, Double(word & 0x7F) / 127), host)
                    }
                }
            }
        }
        guard MIDIClientCreateWithBlock("Markery Control" as CFString, &client, nil) == noErr else { return nil }
        guard MIDIInputPortCreateWithProtocol(client, "Markery Control" as CFString, ._1_0, &port, read) == noErr,
            MIDIDestinationCreateWithProtocol(client, "Markery Control" as CFString, ._1_0, &destination, read) == noErr
        else {
            MIDIClientDispose(client)
            return nil
        }
        // what Markery sends isn't somebody pressing a button
        sources = MIDISources(port, except: MIDIPorts.ours)
    }

    deinit { MIDIClientDispose(client) }
}
