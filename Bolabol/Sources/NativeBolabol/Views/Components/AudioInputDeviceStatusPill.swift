import NativeBolabolCore
import SwiftUI

struct AudioInputDeviceStatusPill: View {
    @EnvironmentObject private var generalSettingsStore: GeneralSettingsStore
    @ObservedObject var audioRecorder: AudioRecorder
    var compact = false

    var body: some View {
        HStack(spacing: 8) {
            if audioRecorder.isRecording {
                inputLabel
            } else {
                Menu {
                    inputOptions
                } label: {
                    inputLabel
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize(horizontal: compact, vertical: true)
                .accessibilityLabel(generalSettingsStore.text(.chooseAudioInput))
                .accessibilityValue(title)
                .help("\(generalSettingsStore.text(.chooseAudioInput)) — \(title)")
            }

            if !compact && !audioRecorder.isRecording {
                Button {
                    audioRecorder.refreshInputDeviceStatus()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(generalSettingsStore.text(.refreshAudioInput))
                .help(generalSettingsStore.text(.refreshAudioInput))
            }
        }
        .bolabolFont(.caption, weight: .medium)
        .foregroundStyle(.primary)
        .padding(.horizontal, compact ? 8 : 10)
        .padding(.vertical, compact ? 5 : 7)
        .background(.thinMaterial, in: Capsule())
        .overlay(Capsule().stroke(tint.opacity(0.22), lineWidth: 0.75))
    }

    private var inputLabel: some View {
        HStack(spacing: compact ? 5 : 8) {
            Image(systemName: iconName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)

            if !compact {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            SoundActivityDot(
                isActive: audioRecorder.isRecording && audioRecorder.inputLevel > 0.025,
                level: audioRecorder.inputLevel,
                tint: tint
            )

            if !audioRecorder.isRecording {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var inputOptions: some View {
        let inputs = audioRecorder.inputs
        let system = generalSettingsStore.text(.audioInputSystemDefault)
        let defaultLabel = inputs.inventory.systemDefault.map { "\(system) · \($0.name)" } ?? system
        option(defaultLabel, selected: inputs.selection == nil) {
            audioRecorder.selectInput(nil)
        }
        Divider()
        if !inputs.isAvailable, inputs.selection != nil {
            Label(title, systemImage: "exclamationmark.triangle")
        }
        ForEach(inputs.inventory.devices) { device in
            option(device.name, selected: inputs.selection?.uid == device.id) {
                audioRecorder.selectInput(device)
            }
        }
        if let device = inputs.device, device.channelCount > 1 {
            Divider()
            let mix = generalSettingsStore.text(.audioInputMix)
            let channel = inputs.selection?.channel
            let count = generalSettingsStore.formattedText(.channelsCount, device.channelCount)
            Menu(channel.map(channelTitle) ?? count) {
                option(mix, selected: channel == nil) {
                    audioRecorder.selectInput(inputs.selection == nil ? nil : device)
                }
                Divider()
                ForEach(1...device.channelCount, id: \.self) { index in
                    option(channelTitle(index), selected: channel == index) {
                        audioRecorder.selectInput(device, channel: index)
                    }
                }
            }
        }
        if compact {
            Divider()
            Button(generalSettingsStore.text(.refreshAudioInput)) {
                audioRecorder.refreshInputDeviceStatus()
            }
        }
    }

    private func channelTitle(_ channel: Int) -> String {
        String(format: generalSettingsStore.text(.audioInputChannel), channel)
    }

    private func option(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
        }
    }

    private var status: AudioRecorder.InputDeviceStatus {
        audioRecorder.inputDeviceStatus
    }

    private var title: String {
        if let message = status.message { return message }
        return generalSettingsStore.formattedText(.audioInputReady, status.deviceName ?? "")
    }

    private var subtitle: String {
        if audioRecorder.isRecording {
            guard status.isAvailable else { return generalSettingsStore.text(.stopRecording) }
            return audioRecorder.inputLevel > 0.025
                ? generalSettingsStore.text(.audioSignalActive)
                : generalSettingsStore.text(.audioListening)
        }
        let choose = generalSettingsStore.text(.chooseAudioInput)
        if audioRecorder.inputs.selection == nil {
            return "\(generalSettingsStore.text(.audioInputSystemDefault)) · \(choose)"
        }
        return choose
    }

    private var iconName: String {
        status.isAvailable ? "mic.fill" : "mic.slash.fill"
    }

    private var tint: Color {
        guard status.isAvailable else { return compact ? .red : .orange }
        return audioRecorder.isRecording ? .red : .green
    }
}

private struct SoundActivityDot: View {
    let isActive: Bool
    let level: Float
    let tint: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(tint.opacity(isActive ? 0.22 : 0.08))
                .frame(width: 12, height: 12)
            Circle()
                .fill(tint.opacity(isActive ? 0.95 : 0.35))
                .frame(
                    width: max(4, CGFloat(level) * 12),
                    height: max(4, CGFloat(level) * 12)
                )
        }
        .animation(.easeOut(duration: 0.12), value: level)
    }
}
