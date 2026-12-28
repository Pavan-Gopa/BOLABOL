import AVFoundation
import Combine
import Foundation
import NativeBolabolCore

@MainActor
final class AudioRecorder: ObservableObject {
    enum PermissionState: Equatable {
        case unknown
        case granted
        case denied
    }

    struct InputDeviceStatus: Equatable {
        let deviceName: String?
        let message: String?
        var isAvailable: Bool { message == nil }
    }

    @Published private(set) var isRecording = false
    @Published private(set) var elapsedTime: TimeInterval = 0
    @Published private(set) var inputLevel: Float = 0
    @Published private(set) var frequencyBands: [Float] = Array(repeating: 0.08, count: 40)
    @Published private(set) var permissionState: PermissionState = .unknown
    @Published private(set) var inputs: AudioInputState
    private let inputStore: AudioInputStore
    private var inputSubscription: AnyCancellable?
    private var isStarting = false
    @Published private var inputFailed = false
    @Published private(set) var errorMessage: String?

    /// Recreated on every `start()`: a long-lived engine keeps the input device and
    /// hardware format it saw first, so after the default input changes (dock, USB,
    /// AirPods) `installTap` gets a stale format and AVFAudio raises an ObjC
    /// exception that Swift cannot catch.
    private var engine = AVAudioEngine()
    private var textProvider: (AppTextKey) -> String
    private let fileManager: FileManager
    private let recordingsDirectory: URL
    private var currentFileURL: URL?
    private var currentFormat: AVAudioFormat?
    private var startedAt: Date?
    private var elapsedTimer: Timer?
    private var smoothedFrequencyBands = Array(repeating: Float(0.08), count: 40)
    private var didInstallInputTap = false

    init(
        textProvider: @escaping (AppTextKey) -> String = {
            AppText.localized($0, language: .english)
        },
        fileManager: FileManager = .default,
        inputStore: AudioInputStore = .shared
    ) {
        self.textProvider = textProvider
        self.fileManager = fileManager
        self.recordingsDirectory = Self.defaultRecordingsDirectory(fileManager: fileManager)
        self.inputStore = inputStore
        self.inputs = inputStore.state
        inputSubscription = inputStore.$state.dropFirst().sink { [weak self] state in
            guard let self else { return }
            if isRecording {
                // Keep the original route until Stop. Preserve the partial file if
                // hardware disappears so the usual Stop action can still save it.
                if let active = inputs.device, !state.inventory.contains(active) {
                    engine.pause()
                    inputFailed = true
                    errorMessage = inputDeviceStatus.message
                }
                return
            }
            let clearError = inputFailed || !inputs.isAvailable
            inputs = state
            inputFailed = false
            if clearError { errorMessage = nil }
        }
    }

    func setTextProvider(_ provider: @escaping (AppTextKey) -> String) {
        textProvider = provider
    }

    var inputDeviceStatus: InputDeviceStatus {
        var name = inputs.device?.name ?? inputs.selection?.name
        if let channel = inputs.selection?.channel, let deviceName = name {
            let channelName = String(format: textProvider(.audioInputChannel), channel)
            name = "\(deviceName) · \(channelName)"
        }
        if inputs.isAvailable && !inputFailed {
            return InputDeviceStatus(deviceName: name, message: nil)
        }
        let message = name.map { String(format: textProvider(.audioInputUnavailable), $0) }
            ?? textProvider(.audioInputNoDevice)
        return InputDeviceStatus(deviceName: name, message: message)
    }

    @discardableResult
    func refreshInputDeviceStatus() -> InputDeviceStatus {
        if inputFailed, !isRecording {
            inputFailed = false
            errorMessage = nil
        }
        inputStore.refresh()
        return inputDeviceStatus
    }

    func selectInput(_ device: AudioInputDevice?, channel: Int? = nil) {
        guard !isRecording, !isStarting else { return }
        inputStore.select(device, channel: channel)
    }

    func start() async {
        guard !isRecording, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        errorMessage = nil

        let inputStatus = refreshInputDeviceStatus()
        guard inputStatus.isAvailable else {
            errorMessage = inputStatus.message ?? textProvider(.audioInputNoDevice)
            return
        }

        guard await requestMicrophonePermission() else {
            errorMessage = textProvider(.microphoneAccessDisabled)
            return
        }

        do {
            let refreshedInputStatus = refreshInputDeviceStatus()
            guard refreshedInputStatus.isAvailable, let device = inputs.device else {
                errorMessage = refreshedInputStatus.message ?? textProvider(.audioInputNoDevice)
                return
            }

            try fileManager.createDirectory(
                at: recordingsDirectory,
                withIntermediateDirectories: true
            )

            removeInputTapIfNeeded()
            engine.stop()
            engine = AVAudioEngine()
            let inputNode = engine.inputNode
            let channel = inputs.selection?.channel
            let format: AVAudioFormat
            do {
                format = try device.configure(inputNode, channel: channel)
            } catch {
                inputFailed = true
                throw error
            }

            let monoFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: format.sampleRate,
                channels: 1,
                interleaved: false
            ) ?? format

            let monoSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: monoFormat.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false
            ]

            let fileURL = Self.makeRecordingURL(in: recordingsDirectory)
            let audioFile = try AVAudioFile(forWriting: fileURL, settings: monoSettings)
            let startDate = Date()

            currentFileURL = fileURL
            currentFormat = monoFormat
            startedAt = startDate
            elapsedTime = 0
            inputLevel = 0
            frequencyBands = Array(repeating: 0.08, count: 40)
            smoothedFrequencyBands = Array(repeating: 0.08, count: 40)

            inputNode.installTap(
                onBus: 0,
                bufferSize: 4096,
                format: nil,
                block: makeAudioRecorderTap(
                    audioFile: audioFile, monoFormat: monoFormat, channel: channel, recorder: self
                )
            )
            didInstallInputTap = true

            engine.prepare()
            do {
                try engine.start()
                guard inputNode.auAudioUnit.deviceID == device.deviceID else {
                    throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioHardwareBadDeviceError))
                }
            } catch {
                inputFailed = true
                throw error
            }
            isRecording = true
            startElapsedTimer(from: startDate)
        } catch {
            let failedURL = currentFileURL
            resetCaptureState()
            if let failedURL { try? fileManager.removeItem(at: failedURL) }
            let reason = inputDeviceStatus.message ?? error.localizedDescription
            errorMessage = String(format: textProvider(.couldNotStartRecording), reason)
        }
    }

    @discardableResult
    func stop() -> AudioRecording? {
        guard isRecording else { return nil }

        let endDate = Date()
        removeInputTapIfNeeded()
        engine.stop()
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        isRecording = false
        inputLevel = 0
        frequencyBands = Array(repeating: 0.08, count: 40)
        smoothedFrequencyBands = Array(repeating: 0.08, count: 40)

        guard let fileURL = currentFileURL else {
            resetCaptureState()
            return nil
        }

        let startDate = startedAt ?? endDate
        let format = currentFormat
        let fileSize = fileSize(at: fileURL)
        let recording = AudioRecording(
            fileURL: fileURL,
            createdAt: startDate,
            duration: max(0, endDate.timeIntervalSince(startDate)),
            sampleRate: format?.sampleRate ?? 0,
            channelCount: Int(format?.channelCount ?? 0),
            fileSizeBytes: fileSize,
            suggestedTitle: Self.suggestedTitle(for: startDate, textProvider: textProvider),
            source: .microphone
        )

        resetCaptureState(keepError: true)
        return recording
    }

    fileprivate func stopAfterWriteFailure(message: String) {
        errorMessage = String(format: textProvider(.recordingStopped), message)
        _ = stop()
    }

    fileprivate func updateInputLevel(_ level: Float) {
        inputLevel = level
    }

    fileprivate func updateSpectrumBands(_ bands: [Float]) {
        guard smoothedFrequencyBands.count == bands.count else {
            smoothedFrequencyBands = bands
            frequencyBands = bands
            return
        }

        smoothedFrequencyBands = zip(smoothedFrequencyBands, bands).map { previous, next in
            let factor: Float = next > previous ? 0.72 : 0.38
            return previous * (1 - factor) + next * factor
        }
        frequencyBands = smoothedFrequencyBands
    }

    private func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            permissionState = .granted
            return true
        case .notDetermined:
            let granted = await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
            permissionState = granted ? .granted : .denied
            return granted
        case .denied, .restricted:
            permissionState = .denied
            return false
        @unknown default:
            permissionState = .denied
            return false
        }
    }

    private func startElapsedTimer(from startDate: Date) {
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.elapsedTime = Date().timeIntervalSince(startDate)
            }
        }
    }

    private func fileSize(at url: URL) -> Int64? {
        guard
            let size = try? fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber
        else {
            return nil
        }
        return size.int64Value
    }

    private func resetCaptureState(keepError: Bool = false) {
        removeInputTapIfNeeded()
        engine.stop()
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        currentFileURL = nil
        currentFormat = nil
        startedAt = nil
        elapsedTime = 0
        inputLevel = 0
        frequencyBands = Array(repeating: 0.08, count: 40)
        smoothedFrequencyBands = Array(repeating: 0.08, count: 40)
        isRecording = false
        inputs = inputStore.state

        if !keepError {
            errorMessage = nil
        }
    }

    private func removeInputTapIfNeeded() {
        guard didInstallInputTap else { return }
        engine.inputNode.removeTap(onBus: 0)
        didInstallInputTap = false
    }

    private static func defaultRecordingsDirectory(fileManager: FileManager) -> URL {
        let baseURL = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? fileManager.temporaryDirectory

        return baseURL
            .appendingPathComponent("NativeBolabol", isDirectory: true)
            .appendingPathComponent("Recordings", isDirectory: true)
    }

    private static func makeRecordingURL(in directory: URL) -> URL {
        let timestamp = ISO8601DateFormatter()
            .string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        return directory.appendingPathComponent("recording-\(timestamp)-\(UUID().uuidString).caf")
    }

    private static func suggestedTitle(
        for date: Date,
        textProvider: (AppTextKey) -> String
    ) -> String {
        "\(textProvider(.voiceNote)) \(date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))"
    }

}

private func makeAudioRecorderTap(
    audioFile: AVAudioFile,
    monoFormat: AVAudioFormat,
    channel: Int?,
    recorder: AudioRecorder
) -> AVAudioNodeTapBlock {
    { [weak recorder, audioFile, monoFormat] buffer, _ in
        guard let monoBuffer = downmixToMono(buffer: buffer, targetFormat: monoFormat, channel: channel) else {
            return
        }
        do {
            try audioFile.write(from: monoBuffer)
        } catch {
            let message = error.localizedDescription
            Task { @MainActor [weak recorder] in
                recorder?.stopAfterWriteFailure(message: message)
            }
            return
        }

        let level = inputLevel(for: monoBuffer)
        let bands = frequencyBands(for: monoBuffer)
        Task { @MainActor [weak recorder] in
            recorder?.updateInputLevel(level)
            recorder?.updateSpectrumBands(bands)
        }
    }
}

func downmixToMono(
    buffer: AVAudioPCMBuffer, targetFormat: AVAudioFormat, channel: Int?
) -> AVAudioPCMBuffer? {
    guard !buffer.format.isInterleaved, let floatChannelData = buffer.floatChannelData else { return nil }
    let frameCount = Int(buffer.frameLength)
    let channelCount = Int(buffer.format.channelCount)
    guard frameCount > 0, channelCount > 0 else { return nil }
    if let channel, !(1...channelCount).contains(channel) { return nil }

    if channelCount == 1 {
        return buffer
    }

    guard let monoBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: buffer.frameLength) else {
        return nil
    }
    monoBuffer.frameLength = AVAudioFrameCount(frameCount)

    guard let monoChannelData = monoBuffer.floatChannelData?[0] else { return nil }

    if let channel {
        monoChannelData.update(from: floatChannelData[channel - 1], count: frameCount)
        return monoBuffer
    }

    let scale = 1.0 / Float(channelCount)
    for frame in 0..<frameCount {
        var sum: Float = 0
        for channel in 0..<channelCount {
            sum += floatChannelData[channel][frame]
        }
        monoChannelData[frame] = sum * scale
    }

    return monoBuffer
}

private func inputLevel(for buffer: AVAudioPCMBuffer) -> Float {
    guard let channelData = buffer.floatChannelData else { return 0 }

    let frameCount = Int(buffer.frameLength)
    let channelCount = Int(buffer.format.channelCount)
    guard frameCount > 0, channelCount > 0 else { return 0 }

    var sum: Float = 0
    for channel in 0..<channelCount {
        let samples = channelData[channel]
        for frame in 0..<frameCount {
            sum += samples[frame] * samples[frame]
        }
    }

    return min(1, sqrt(sum / Float(frameCount * channelCount)))
}

/// Computes normalized, activity-gated frequency band magnitudes from an input audio buffer.
///
/// Visibility is module-internal to allow direct regression testing of spectrum invariants
/// across supported and atypical microphone sample rates without exposing public API.
///
/// Invariants:
/// - Returns deterministic safe fallbacks for degenerate parameters (`[]` when `bandCount <= 0`,
///   baseline repeated `0.08` for unusable buffers).
/// - Effective frequency analysis is bounded by the minimum frequency (60 Hz) and the minimum of
///   10 kHz, Nyquist (`sampleRate / 2`), and the highest frequency represented by the DFT bin
///   analysis cap (`Float(binCount) * binWidth`).
/// - Every magnitude slice is strictly bounded: `1 <= startBin < endBin <= magnitudes.count`.
/// - Output values are guaranteed finite and bounded in `[0.02, 1.0]`.
internal func frequencyBands(for buffer: AVAudioPCMBuffer, bandCount: Int = 40) -> [Float] {
    guard bandCount > 0 else {
        return []
    }

    guard let channelData = buffer.floatChannelData else {
        return Array(repeating: 0.08, count: bandCount)
    }

    let sampleRate = Float(buffer.format.sampleRate)
    guard sampleRate.isFinite, sampleRate > 0 else {
        return Array(repeating: 0.08, count: bandCount)
    }

    let channelCount = Int(buffer.format.channelCount)
    guard channelCount > 0 else {
        return Array(repeating: 0.08, count: bandCount)
    }

    let frameCount = min(Int(buffer.frameLength), 768)
    guard frameCount >= 64 else {
        return Array(repeating: 0.08, count: bandCount)
    }

    let binCount = min(frameCount / 2, 196)
    guard binCount >= 2 else {
        return Array(repeating: 0.08, count: bandCount)
    }

    let binWidth = sampleRate / Float(frameCount)
    guard binWidth.isFinite, binWidth > 0 else {
        return Array(repeating: 0.08, count: bandCount)
    }

    let nyquist = sampleRate / 2
    let minFrequency: Float = 60
    let maxRepresentableFrequency = Float(binCount) * binWidth
    let maxFrequency = min(10_000, min(nyquist, maxRepresentableFrequency))

    guard maxFrequency.isFinite, maxFrequency > minFrequency else {
        return Array(repeating: 0.08, count: bandCount)
    }

    let logMin = log10(minFrequency)
    let logMax = log10(maxFrequency)
    guard logMin.isFinite, logMax.isFinite, logMax > logMin else {
        return Array(repeating: 0.08, count: bandCount)
    }

    var monoSamples = Array(repeating: Float(0), count: frameCount)
    for index in 0..<frameCount {
        var averagedSample: Float = 0
        for channel in 0..<channelCount {
            averagedSample += channelData[channel][index]
        }
        monoSamples[index] = averagedSample / Float(max(1, channelCount))
    }

    // Remove the DC component before the transform. Built-in and USB
    // microphones often carry a tiny offset or low-frequency rumble which
    // otherwise keeps the left side of a relative spectrum permanently raised.
    let mean = monoSamples.reduce(0, +) / Float(frameCount)
    var squareSum: Float = 0
    var windowedSamples = Array(repeating: Float(0), count: frameCount)
    for index in 0..<frameCount {
        let centeredSample = monoSamples[index] - mean
        squareSum += centeredSample * centeredSample
        let phase = 2 * Float.pi * Float(index) / Float(max(1, frameCount - 1))
        let window = 0.5 - 0.5 * cos(phase)
        windowedSamples[index] = centeredSample * window
    }
    let rootMeanSquare = sqrt(squareSum / Float(frameCount))

    var magnitudes = Array(repeating: Float(0), count: binCount)
    for index in 0..<binCount {
        let omega = 2 * Float.pi * Float(index) / Float(frameCount)
        var real: Float = 0
        var imaginary: Float = 0

        for frame in 0..<frameCount {
            let sample = windowedSamples[frame]
            let phase = omega * Float(frame)
            real += sample * cos(phase)
            imaginary -= sample * sin(phase)
        }

        magnitudes[index] = sqrt(real * real + imaginary * imaginary) / Float(frameCount)
    }

    // Map logarithmic frequency intervals to half-open bin ranges `[startBin, endBin)`.
    // Invariants:
    // 1. `startBin` is clamped to `[1, binCount - 1]` to skip DC (bin 0) and leave room for `endBin`.
    // 2. `endBin` is clamped to `[startBin + 1, binCount]` to guarantee a non-empty slice within `magnitudes.indices`.
    let rawBands: [Float] = (0..<bandCount).map { band in
        let startPosition = Float(band) / Float(bandCount)
        let endPosition = Float(band + 1) / Float(bandCount)
        let startFrequency = pow(10, logMin + (logMax - logMin) * startPosition)
        let endFrequency = pow(10, logMin + (logMax - logMin) * endPosition)
        let startBin = max(1, min(binCount - 1, Int(startFrequency / binWidth)))
        let endBin = max(startBin + 1, min(binCount, Int(endFrequency / binWidth)))
        let slice = magnitudes[startBin..<endBin]
        let averageMagnitude = slice.reduce(0, +) / Float(max(1, slice.count))
        return averageMagnitude.isFinite ? averageMagnitude : 0
    }

    let activityInput = min(1, max(0, (rootMeanSquare - 0.0035) / 0.035))
    let activitySmooth = activityInput * activityInput * (3 - 2 * activityInput)
    let activityGate = pow(activitySmooth, 0.70)

    return rawBands.enumerated().map { index, magnitude in
        let progress = bandCount > 1 ? (Float(index) / Float(bandCount - 1)) : 0.0
        let highGain: Float = progress > 0.50 ? (1.0 + 1.35 * (progress - 0.50) / 0.50) : 1.0
        let absolute = min(1, log1p(magnitude * 150 * highGain) / log1p(18))
        
        let frequencyWeight: Float
        if progress < 0.25 {
            frequencyWeight = 0.85 + 0.15 * (progress / 0.25)
        } else if progress <= 0.55 {
            frequencyWeight = 1.0
        } else {
            let highProgress = (progress - 0.55) / 0.45
            frequencyWeight = 1.0 + 1.85 * highProgress
        }

        let emphasized = absolute * frequencyWeight * activityGate
        guard emphasized.isFinite else { return 0.02 }
        return max(0.02, min(1, emphasized))
    }
}
