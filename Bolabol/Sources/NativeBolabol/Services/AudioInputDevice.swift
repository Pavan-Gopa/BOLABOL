import AVFoundation
import CoreAudio

struct AudioInputDevice: Equatable, Identifiable {
    let id: String  // Core Audio UID survives a change of the numeric device ID.
    let deviceID: AudioDeviceID
    var name: String
    let channelCount: Int

    func configure(_ node: AVAudioInputNode, channel: Int?) throws -> AVAudioFormat {
        let unit = node.auAudioUnit
        try unit.setDeviceID(deviceID)
        // Query the format only after binding. A USB mixer may have many more
        // channels (or a different sample rate) than the system microphone.
        let hardware = node.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, Int(hardware.channelCount) == channelCount else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioDeviceUnsupportedFormatError))
        }
        // The HAL input element can retain the previous device's stereo client format.
        if !node.outputFormat(forBus: 0).isEqual(hardware), unit.outputBusses.count > 1 {
            try unit.outputBusses[1].setFormat(hardware)
        }
        let format = node.outputFormat(forBus: 0)
        guard unit.deviceID == deviceID,
            Self.stringProperty(deviceID, kAudioDevicePropertyDeviceUID) == id,
            format.sampleRate == hardware.sampleRate, format.channelCount == hardware.channelCount,
            format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
            channel.map({ (1...Int(format.channelCount)).contains($0) }) ?? true
        else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioDeviceUnsupportedFormatError))
        }
        return format
    }

    static func discover() -> AudioInputInventory {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let defaultID = numberProperty(system, kAudioHardwarePropertyDefaultInputDevice)
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else {
            return AudioInputInventory()
        }
        let stride = MemoryLayout<AudioDeviceID>.stride
        guard Int(size).isMultiple(of: stride) else { return AudioInputInventory() }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / stride)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else {
            return AudioInputInventory()
        }
        let devices = ids.compactMap { deviceID -> AudioInputDevice? in
            guard deviceID != kAudioObjectUnknown,
                numberProperty(deviceID, kAudioDevicePropertyDeviceIsAlive) == 1,
                numberProperty(deviceID, kAudioDevicePropertyIsHidden) != 1,
                let uid = stringProperty(deviceID, kAudioDevicePropertyDeviceUID),
                let name = stringProperty(deviceID, kAudioObjectPropertyName)
            else { return nil }
            let channels = inputChannels(deviceID)
            guard channels > 0 else { return nil }
            return AudioInputDevice(id: uid, deviceID: deviceID, name: name, channelCount: channels)
        }
        return AudioInputInventory(devices: devices, defaultID: defaultID)
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func numberProperty(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func stringProperty(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
            let string = value?.takeRetainedValue() as String?, !string.isEmpty
        else { return nil }
        return string
    }

    private static func inputChannels(_ id: AudioDeviceID) -> Int {
        var address = address(kAudioDevicePropertyStreamConfiguration)
        address.mScope = kAudioDevicePropertyScopeInput
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr,
            size >= MemoryLayout<AudioBufferList>.size
        else { return 0 }
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { storage.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, storage) == noErr else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

struct AudioInputInventory: Equatable {
    let devices: [AudioInputDevice]
    let defaultID: AudioDeviceID?

    init(devices: [AudioInputDevice] = [], defaultID: AudioDeviceID? = nil) {
        self.defaultID = defaultID
        // AVAudioEngine creates a temporary, process-local aggregate for its
        // default route. It reports IsHidden == 0 but is not a reusable input.
        let sorted = devices.filter { !$0.id.hasPrefix("CADefaultDeviceAggregate-") }
            .sorted { $0.name == $1.name ? $0.id < $1.id : $0.name < $1.name }
        // Disambiguate matching names in UID order, independent of discovery order.
        let counts = Dictionary(grouping: sorted, by: \.name)
        var indices = [String: Int]()
        self.devices = sorted.map { device in
            guard let matches = counts[device.name], matches.count > 1 else { return device }
            indices[device.name, default: 0] += 1
            var result = device
            result.name += " #\(indices[device.name, default: 0])"
            return result
        }
    }

    func contains(_ active: AudioInputDevice) -> Bool {
        devices.contains {
            $0.id == active.id && $0.deviceID == active.deviceID && $0.channelCount == active.channelCount
        }
    }

    var systemDefault: AudioInputDevice? {
        devices.first { $0.deviceID == defaultID }
    }
}
