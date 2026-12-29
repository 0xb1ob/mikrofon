import CoreAudio
import Foundation
import IOKit
import IOKit.pwr_mgt

struct InputDevice: Equatable, Identifiable {
    let id: String  // Core Audio UID, stable when the device disconnects and reconnects.
    let name: String
    let transport: UInt32

    var builtIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }
    var bluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
    var wired: Bool {
        [kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt,
         kAudioDeviceTransportTypePCI, kAudioDeviceTransportTypeFireWire].contains(transport)
    }
}

/// A snapshot never opens an input stream and never changes the system route.
/// Re-evaluate on each recording so closing the lid or unplugging a device
/// cannot send the next turn to a Bluetooth mic unexpectedly.
struct InputDevices: Equatable {
    let devices: [InputDevice]
    let defaultUID: String?
    let lidClosed: Bool

    func select(_ preferredUID: String?) throws -> InputDevice {
        if let preferredUID {
            guard let selected = devices.first(where: { $0.id == preferredUID }) else {
                throw AppError.message("Selected microphone disconnected. Choose a microphone in General.")
            }
            guard !lidClosed || !selected.builtIn else {
                throw AppError.message("Open your MacBook or choose a different microphone in General.")
            }
            return selected
        }

        // Use a positive list to avoid Bluetooth, Continuity microphones and
        // virtual/aggregate devices that could route to a wireless headset.
        let eligible = devices.filter { ($0.builtIn && !lidClosed) || $0.wired }
        if let selected = eligible.first(where: { $0.id == defaultUID })
            ?? eligible.first(where: \.builtIn) ?? eligible.first {
            return selected
        }
        throw AppError.message("No local microphone available. Open the lid or choose a microphone in General.")
    }

    static func snapshot() -> InputDevices {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let primary = number(system, kAudioHardwarePropertyDefaultInputDevice)
        var defaultUID: String?
        let inputs = deviceIDs().compactMap { id -> InputDevice? in
            var streams = property(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == noErr, bytes > 0,
                  number(id, kAudioDevicePropertyDeviceIsAlive) != 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName) else { return nil }
            if id == primary { defaultUID = uid }
            return InputDevice(id: uid, name: name, transport: number(id, kAudioDevicePropertyTransportType))
        }
        return InputDevices(devices: inputs, defaultUID: defaultUID, lidClosed: isLidClosed())
    }

    private static func isLidClosed() -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, kAppleClamshellStateKey as CFString,
                                               kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
    }

    private static func property(_ selector: AudioObjectPropertySelector,
                                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func deviceIDs() -> [AudioDeviceID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = property(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { $0 != kAudioObjectUnknown }
    }

    private static func number(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var address = property(selector)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var result: UInt32 = 0
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &result) == noErr else { return 0 }
        return result
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = property(selector)
        var size = UInt32(MemoryLayout<CFString>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
