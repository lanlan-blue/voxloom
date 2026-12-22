import CoreAudio
import Foundation

/// A snapshot. Save the UID between launches, since Core Audio can reuse numerical IDs.
public struct SoundDevice: Identifiable, Hashable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let hasInput: Bool
    public let hasOutput: Bool
    public let isVirtual: Bool
    public let sampleRate: Double
}

extension LiveAudio {
    public static var defaultInputID: AudioDeviceID {
        Hardware.number(system, kAudioHardwarePropertyDefaultInputDevice) ?? 0
    }

    public static var defaultOutputID: AudioDeviceID {
        Hardware.number(system, kAudioHardwarePropertyDefaultOutputDevice) ?? 0
    }

    private static var system: AudioObjectID { AudioObjectID(kAudioObjectSystemObject) }

    public static func devices() -> [SoundDevice] {
        var property = Hardware.address(kAudioHardwarePropertyDevices)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &bytes) == noErr,
              bytes > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(bytes) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &bytes, &ids) == noErr else {
            return []
        }
        return ids.compactMap { id in
            guard id != 0, Hardware.number(id, kAudioDevicePropertyDeviceIsAlive) != 0,
                  let uid = Hardware.text(id, kAudioDevicePropertyDeviceUID),
                  let name = Hardware.text(id, kAudioObjectPropertyName),
                  let rate = Hardware.rate(id) else { return nil }
            let transport = Hardware.number(id, kAudioDevicePropertyTransportType)
            let virtual = transport == kAudioDeviceTransportTypeVirtual ||
                transport == kAudioDeviceTransportTypeAggregate ||
                ["BlackHole", "Soundflower", "VoxLoom", "VB-Cable", "VB-CABLE"].contains {
                    name.localizedCaseInsensitiveContains($0)
                }
            let input = Hardware.hasChannels(id, scope: kAudioObjectPropertyScopeInput)
            let output = Hardware.hasChannels(id, scope: kAudioObjectPropertyScopeOutput)
            guard input || output else { return nil }
            return SoundDevice(id: id, uid: uid, name: name, hasInput: input,
                               hasOutput: output, isVirtual: virtual, sampleRate: rate)
        }
    }
}

private enum Hardware {
    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func number(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var property = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    static func rate(_ id: AudioObjectID) -> Double? {
        var property = address(kAudioDevicePropertyNominalSampleRate)
        var value: Double = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr,
              value.isFinite, value > 0 else { return nil }
        return value
    }

    static func text(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var property = address(selector)
        var result: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: result))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &result) == noErr,
              let result else { return nil }
        return result.takeRetainedValue() as String
    }

    static func hasChannels(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Bool {
        var property = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &property, 0, nil, &bytes) == noErr,
              bytes >= MemoryLayout<AudioBufferList>.size else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(bytes),
                                                  alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &bytes, raw) == noErr else {
            return false
        }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.contains { $0.mNumberChannels > 0 }
    }
}
