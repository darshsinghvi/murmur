import AudioToolbox
import CoreAudio

/// Picks the microphone Murmur records from.
///
/// Opening a Bluetooth headset's mic switches it from A2DP to the HFP call profile,
/// which drops everything the user hears to phone quality while recording.
/// So when the default input is Bluetooth, record from the built-in mic instead.
enum AudioDevices {
    private static func get<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                               default value: T) -> T {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var v = value
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr ? v : value
    }

    private static func transport(_ id: AudioDeviceID) -> UInt32 {
        get(id, kAudioDevicePropertyTransportType, default: UInt32(0))
    }

    private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }

    private static func allDevices() -> [AudioDeviceID] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    /// The device to record from, or nil to leave the system default alone.
    static func preferredInput() -> AudioDeviceID? {
        let def: AudioDeviceID = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, default: 0)
        let t = transport(def)
        guard t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE else { return nil }
        return allDevices().first { transport($0) == kAudioDeviceTransportTypeBuiltIn && hasInput($0) }
    }

    /// Points the engine's input unit at `device`. Call while the engine is stopped.
    @discardableResult
    static func use(_ device: AudioDeviceID, on unit: AudioUnit) -> Bool {
        var id = device
        return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                    &id, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr
    }
}
