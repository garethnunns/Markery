import CoreAudio
import Foundation

/// Somewhere sound can go, or come from.
public struct AudioDevice: Identifiable, Hashable, Sendable {
    public let id: AudioDeviceID
    public let name: String
    /// The same when it's plugged in again.
    let uid: String
    public let outputs: Int
    public let inputs: Int
    public let sampleRate: Int

    /// All the devices with outputs.
    public static func all() -> [AudioDevice] { devices().filter { $0.outputs > 0 } }
    public static func withInputs() -> [AudioDevice] { devices().filter { $0.inputs > 0 } }

    private static func devices() -> [AudioDevice] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = Self.address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        // one of Markery's own is only for while it plays
        return ids.compactMap(AudioDevice.init(id:)).filter { !$0.uid.hasPrefix(JoinedDevice.prefix) }
    }

    /// The one chosen in System Settings.
    public static func system() -> AudioDevice? {
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout.size(ofValue: id))
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &id) == noErr else { return nil }
        return AudioDevice(id: id)
    }

    public init(id: AudioDeviceID, name: String, outputs: Int, inputs: Int = 0, sampleRate: Int = 48_000) {
        (self.id, self.name, uid) = (id, name, name)
        (self.outputs, self.inputs, self.sampleRate) = (outputs, inputs, sampleRate)
    }

    init?(id: AudioDeviceID) {
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: name))
        var address = Self.address(kAudioObjectPropertyName)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr, let name else { return nil }

        var rate = 0.0
        size = UInt32(MemoryLayout.size(ofValue: rate))
        address = Self.address(kAudioDevicePropertyNominalSampleRate)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate) == noErr else { return nil }

        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout.size(ofValue: uid))
        address = Self.address(kAudioDevicePropertyDeviceUID)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &uid) == noErr, let uid else { return nil }

        self.id = id
        self.name = name.takeRetainedValue() as String
        self.uid = uid.takeRetainedValue() as String
        outputs = Self.channels(of: id, kAudioObjectPropertyScopeOutput)
        inputs = Self.channels(of: id, kAudioObjectPropertyScopeInput)
        self.sampleRate = Int(rate)
    }

    private static func channels(of id: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Int {
        var address = Self.address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(Int(size), 16), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func address(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}
