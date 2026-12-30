import CoreAudio
import Foundation

/// Several devices played as one, their outputs after each other's in order.
/// macOS keeps them in time with the clock of one of them, and changes the
/// sample rate for any whose own is different. Only Markery sees it, and it goes
/// when this does.
public final class JoinedDevice: Sendable {
    public let device: AudioDevice
    static let prefix = "app.markery.joined."

    /// `clock` is the one the others follow.
    public init(_ devices: [AudioDevice], clock: AudioDevice) throws {
        let names = devices.map(\.name).formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
        let uid = Self.prefix + UUID().uuidString
        let parts: [[String: Any]] = devices.map {
            [
                kAudioSubDeviceUIDKey: $0.uid, kAudioSubDeviceDriftCompensationKey: $0.id == clock.id ? 0 : 1,
                kAudioSubDeviceInputChannelsKey: 0,
            ]
        }
        let about: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Markery (\(names))", kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceIsPrivateKey: 1, kAudioAggregateDeviceMainSubDeviceKey: clock.uid,
            kAudioAggregateDeviceSubDeviceListKey: parts,
        ]
        var id = AudioDeviceID(0)
        let status = AudioHardwareCreateAggregateDevice(about as CFDictionary, &id)
        // One that's made of others itself can be left out without a word.
        guard status == noErr, let made = AudioDevice(id: id),
            made.outputs == devices.reduce(0, { $0 + $1.outputs })
        else {
            if status == noErr { AudioHardwareDestroyAggregateDevice(id) }
            throw AudioError("\(names) can't be used together", status)
        }
        device = made
    }

    deinit { AudioHardwareDestroyAggregateDevice(device.id) }
}
