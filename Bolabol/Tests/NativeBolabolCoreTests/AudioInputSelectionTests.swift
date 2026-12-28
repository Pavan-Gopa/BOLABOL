import AVFoundation
import Foundation
import Testing

@testable import NativeBolabol

@MainActor
@Suite("Audio input selection")
struct AudioInputSelectionTests {
    private let card = AudioInputDevice(id: "card", deviceID: 1, name: "Capture", channelCount: 2)
    private let mixer = AudioInputDevice(id: "mixer", deviceID: 2, name: "Mixer", channelCount: 24)

    @Test("Default follows macOS, explicit device and channel follow the UID across recorders and restarts")
    func sharedSelection() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var inventory = AudioInputInventory(devices: [card, mixer], defaultID: card.deviceID)
        let store = AudioInputStore(defaults: defaults) { inventory }
        let note = AudioRecorder(inputStore: store)
        let translation = AudioRecorder(inputStore: store)
        #expect(note.inputs.device == card)
        inventory = AudioInputInventory(devices: [card, mixer], defaultID: mixer.deviceID)
        store.refresh()
        #expect(note.inputs.device == mixer)
        note.selectInput(mixer, channel: 24)
        let reconnected = AudioInputDevice(id: mixer.id, deviceID: 7, name: "Mixer", channelCount: 24)
        inventory = AudioInputInventory(devices: [card, reconnected], defaultID: card.deviceID)
        store.refresh()
        #expect(translation.inputs.device == reconnected)
        #expect(translation.inputDeviceStatus.deviceName == "Mixer · Channel 24")
        let restored = AudioInputStore(defaults: defaults) { inventory }
        #expect(restored.state == translation.inputs)
        translation.selectInput(nil)
        #expect(note.inputs.device == card)
        #expect(AudioInputStore(defaults: defaults) { inventory }.state.selection == nil)
    }

    @Test("No silent fallback when the device is absent or the available channel count changes")
    func missingDevice() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var inventory = AudioInputInventory(devices: [mixer], defaultID: nil)
        let store = AudioInputStore(defaults: defaults) { inventory }
        let recorder = AudioRecorder(inputStore: store)
        #expect(!recorder.inputDeviceStatus.isAvailable)
        recorder.selectInput(mixer, channel: 12)
        #expect(recorder.inputDeviceStatus.isAvailable)
        inventory = AudioInputInventory(devices: [card], defaultID: card.deviceID)
        await recorder.start()
        #expect(!recorder.isRecording)
        #expect(recorder.permissionState == .unknown)
        #expect(recorder.inputs.device == nil)
        #expect(recorder.errorMessage == "Mixer · Channel 12 is unavailable")
        let reduced = AudioInputDevice(id: mixer.id, deviceID: 8, name: "Mixer", channelCount: 2)
        inventory = AudioInputInventory(devices: [reduced], defaultID: reduced.deviceID)
        store.refresh()
        #expect(!recorder.inputDeviceStatus.isAvailable)
        recorder.selectInput(mixer, channel: 24)
        #expect(recorder.inputs.selection?.channel == 12)
        inventory = AudioInputInventory(devices: [card, mixer], defaultID: card.deviceID)
        store.refresh()
        #expect(recorder.inputs.device == mixer)
        #expect(recorder.errorMessage == nil)
    }

    @Test("The temporary engine route is excluded while a user aggregate stays selectable")
    func aggregateInputs() {
        let temporary = AudioInputDevice(
            id: "CADefaultDeviceAggregate-123-0", deviceID: 9, name: "Default", channelCount: 2
        )
        let custom = AudioInputDevice(id: "user-aggregate", deviceID: 10, name: "Studio", channelCount: 8)
        let inputs = AudioInputInventory(devices: [temporary, custom], defaultID: custom.deviceID)
        #expect(inputs.devices == [custom])
        #expect(inputs.systemDefault == custom)
    }

    @Test("Identical names have distinct labels independent of discovery order")
    func duplicateNames() {
        let other = AudioInputDevice(id: "other", deviceID: 3, name: card.name, channelCount: 2)
        let inventory = AudioInputInventory(devices: [other, card], defaultID: other.deviceID)
        #expect(inventory.devices == AudioInputInventory(devices: [card, other]).devices)
        #expect(inventory.devices.map(\.name) == ["Capture #1", "Capture #2"])
        #expect(inventory.systemDefault?.id == other.id)
    }

    @Test("Mono is the selected channel or the average of all channels, including channel 24")
    func monoRouting() throws {
        let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 24))
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout
        )
        let mono = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 3))
        let data = try #require(buffer.floatChannelData)
        buffer.frameLength = 3
        for channel in 0..<24 {
            data[channel].update(repeating: 0, count: 3)
        }
        data[0][0] = -0.5
        data[23][0] = 0.5
        data[23][2] = 0.75
        let isolated = try #require(downmixToMono(buffer: buffer, targetFormat: mono, channel: 24))
        #expect(isolated.frameLength == 3)
        #expect(isolated.floatChannelData?[0][0] == 0.5)
        #expect(isolated.floatChannelData?[0][2] == 0.75)
        let mix = try #require(downmixToMono(buffer: buffer, targetFormat: mono, channel: nil))
        #expect(mix.floatChannelData?[0][0] == 0)
        #expect(mix.floatChannelData?[0][2] == 0.03125)
        #expect(downmixToMono(buffer: buffer, targetFormat: mono, channel: 0) == nil)
        #expect(downmixToMono(buffer: buffer, targetFormat: mono, channel: 25) == nil)
        #expect(downmixToMono(buffer: mix, targetFormat: mono, channel: 1) === mix)
    }
}
