import Foundation
import NativeBolabolCore

actor MLXSwiftPolishingEngine: PolishingEngine {
    nonisolated let id: String
    nonisolated let displayName: String
    nonisolated let preparationModelDirectory: URL

    private let model: PolishingModelDescriptor
    private let localModelDirectory: URL?
    private var snapshot: ModelPreparationSnapshot

    init(
        model: PolishingModelDescriptor,
        localModelDirectory: URL? = nil,
        preparationModelDirectory: URL = MLXSwiftPolishingEngine.defaultModelDirectory(fileManager: .default)
    ) {
        self.model = model
        self.id = "mlx-swift-\(model.id)"
        self.displayName = "MLX Swift \(model.displayName)"
        self.localModelDirectory = localModelDirectory
        self.preparationModelDirectory = preparationModelDirectory
        self.snapshot = .notReady(
            modelDirectory: localModelDirectory ?? preparationModelDirectory,
            message: String(
                format: AppText.localized(.modelDownloadedLoadsOnFirstUse, language: .english),
                model.displayName
            )
        )
    }

    func polish(_ request: PolishingRequest) async throws -> PolishingResult {
        guard let localModelDirectory else {
            throw MLXSwiftPolishingError.modelNotReady(
                String(
                    format: AppText.localized(.downloadModelBeforePolishing, language: .english),
                    model.displayName
                )
            )
        }

        let startedAt = Date()
        updateSnapshot(
            .loading(
                modelDirectory: localModelDirectory,
                message: String(
                    format: AppText.localized(.modelRunningInWorker, language: .english),
                    model.displayName
                )
            ),
            progress: { _ in }
        )

        let workerResponse = try await MLXWarmWorkerPool.shared.polish(
            workerURL: try workerExecutableURL(),
            request: MLXPolishWorkerRequest(
                model: model,
                localModelDirectoryPath: localModelDirectory.path,
                rawText: request.rawText,
                variant: request.variant,
                templateID: request.template.id,
                templateTitle: request.template.title,
                templateBody: request.template.body,
                humorLevel: request.humorLevel
            )
        )

        let elapsedMilliseconds = Int(Date().timeIntervalSince(startedAt) * 1000)
        updateSnapshot(
            .ready(
                modelDirectory: localModelDirectory,
                diagnostics: EngineDiagnostics(
                    backendName: displayName,
                    loadTimeMilliseconds: elapsedMilliseconds
                ),
                message: String(
                    format: AppText.localized(.modelCompletedInWorker, language: .english),
                    model.displayName
                )
            ),
            progress: { _ in }
        )

        return PolishingResult(
            text: workerResponse.text,
            diagnostics: EngineDiagnostics(
                backendName: workerResponse.backendName,
                loadTimeMilliseconds: workerResponse.loadTimeMilliseconds ?? elapsedMilliseconds
            )
        )
    }

    func preparationSnapshot() async -> ModelPreparationSnapshot {
        snapshot
    }

    func prepareModel(
        progress: @Sendable @escaping (ModelPreparationSnapshot) -> Void = { _ in }
    ) async -> ModelPreparationSnapshot {
        guard let localModelDirectory else {
            let failed = ModelPreparationSnapshot.failed(
                message: String(
                    format: AppText.localized(.downloadModelBeforeLoading, language: .english),
                    model.displayName
                ),
                modelDirectory: preparationModelDirectory
            )
            updateSnapshot(failed, progress: progress)
            return failed
        }

        let ready = ModelPreparationSnapshot.ready(
            modelDirectory: localModelDirectory,
            diagnostics: EngineDiagnostics(backendName: displayName),
            message: String(
                format: AppText.localized(.modelDownloadedLoadsOnFirstUse, language: .english),
                model.displayName
            )
        )
        updateSnapshot(ready, progress: progress)
        return ready
    }

    private func updateSnapshot(
        _ snapshot: ModelPreparationSnapshot,
        progress: @Sendable (ModelPreparationSnapshot) -> Void
    ) {
        self.snapshot = snapshot
        progress(snapshot)
    }

    private func workerExecutableURL() throws -> URL {
        guard let executableDirectory = Bundle.main.executableURL?.deletingLastPathComponent() else {
            throw MLXSwiftPolishingError.workerUnavailable("Could not locate app executable directory.")
        }

        let workerURL = executableDirectory.appendingPathComponent("NativeBolabolPolishWorker")
        guard FileManager.default.isExecutableFile(atPath: workerURL.path) else {
            throw MLXSwiftPolishingError.workerUnavailable(
                "MLX polish worker is missing from the app bundle."
            )
        }

        return workerURL
    }

    static func defaultModelDirectory(fileManager: FileManager) -> URL {
        let baseURL = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? fileManager.temporaryDirectory

        let legacyURL = baseURL
            .appendingPathComponent("NativeBolabol", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent("Polishing", isDirectory: true)
            .appendingPathComponent("HuggingFace", isDirectory: true)

        return (try? SharedModelsRoot.modelsDirectory(
            for: .mlx,
            legacyRoot: legacyURL,
            fileManager: fileManager
        )) ?? legacyURL
    }
}

extension MLXSwiftPolishingEngine: ModelPreparingPolishingEngine {}

struct MLXPolishWorkerRequest: Codable, Sendable {
    let model: PolishingModelDescriptor
    let localModelDirectoryPath: String
    let rawText: String
    let variant: ProcessingVariant
    let templateID: String
    let templateTitle: String
    let templateBody: String
    let humorLevel: Int?
}

struct MLXPolishWorkerResponse: Codable, Sendable {
    let text: String
    let backendName: String
    let loadTimeMilliseconds: Int?
}

private struct MLXPolishWorkerDaemonCommand: Codable, Sendable {
    enum Action: String, Codable, Sendable {
        case polish
        case unload
    }

    let action: Action
    let request: MLXPolishWorkerRequest?
}

private struct MLXPolishWorkerDaemonReply: Codable, Sendable {
    let ok: Bool
    let response: MLXPolishWorkerResponse?
    let error: String?
}

private final class WorkerStderrTail: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private let maxBytes = 4096

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.withLock {
            buffer.append(data)
            if buffer.count > maxBytes {
                buffer.removeFirst(buffer.count - maxBytes)
            }
        }
    }

    func text() -> String {
        lock.withLock {
            String(data: buffer, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
    }
}

private final class WorkerLineReader: @unchecked Sendable {
    private let handle: FileHandle
    private let queue = DispatchQueue(label: "com.bolabol.mlx-worker.stdout")
    private var buffer = Data()

    init(handle: FileHandle) {
        self.handle = handle
    }

    func readLine() async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                while true {
                    if let newlineIndex = buffer.firstIndex(of: 0x0A) {
                        let line = buffer.prefix(upTo: newlineIndex)
                        buffer.removeSubrange(...newlineIndex)
                        continuation.resume(returning: Data(line))
                        return
                    }
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        if !buffer.isEmpty {
                            let remaining = buffer
                            buffer.removeAll()
                            continuation.resume(returning: remaining)
                        } else {
                            continuation.resume(returning: nil)
                        }
                        return
                    }
                    buffer.append(chunk)
                }
            }
        }
    }
}

/// Keeps one `--daemon` `NativeBolabolPolishWorker` process warm across requests
/// so model weights stay loaded in Metal memory. Evicts after 5 minutes of idle
/// time or immediately via `evict()`.
actor MLXWarmWorkerPool {
    static let shared = MLXWarmWorkerPool()

    private let idleEvictionSeconds: Duration = .seconds(300)
    private let requestTimeoutNanoseconds: UInt64 = 300 * 1_000_000_000

    private var process: Process?
    private var workerURL: URL?
    private var stdinHandle: FileHandle?
    private var lineReader: WorkerLineReader?
    private var stderrTail: WorkerStderrTail?
    private var evictionTask: Task<Void, Never>?

    func polish(
        workerURL: URL,
        request: MLXPolishWorkerRequest
    ) async throws -> MLXPolishWorkerResponse {
        evictionTask?.cancel()
        evictionTask = nil
        defer { scheduleEviction() }

        let command = MLXPolishWorkerDaemonCommand(action: .polish, request: request)
        var payload = try JSONEncoder().encode(command)
        payload.append(0x0A)

        // Retry once only if a stale idle daemon exited before accepting the write.
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let (reader, tail, stdin, proc) = try ensureDaemon(workerURL: workerURL)
                try writeAll(payload, to: stdin)
                let lineData = try await waitForLine(reader: reader, process: proc)
                guard let lineData else {
                    let stderrText = tail.text()
                    let status = proc.isRunning ? Int32(-1) : proc.terminationStatus
                    resetProcess()
                    throw MLXSwiftPolishingError.workerFailed(
                        readableWorkerError(
                            stderrText.isEmpty ? nil : stderrText,
                            terminationStatus: status
                        )
                    )
                }
                let reply = try JSONDecoder().decode(MLXPolishWorkerDaemonReply.self, from: lineData)
                if reply.ok, let response = reply.response {
                    return response
                }
                let message = reply.error ?? "MLX worker returned an empty error."
                throw MLXSwiftPolishingError.workerFailed(readableWorkerError(message, terminationStatus: 1))
            } catch let error as MLXSwiftPolishingError {
                throw error
            } catch is CancellationError {
                resetProcess()
                throw CancellationError()
            } catch {
                resetProcess()
                lastError = error
                if attempt == 1 { break }
            }
        }
        throw lastError ?? MLXSwiftPolishingError.workerFailed("MLX worker failed unexpectedly.")
    }

    func evict() {
        evictionTask?.cancel()
        evictionTask = nil
        resetProcess()
    }

    private func scheduleEviction() {
        evictionTask?.cancel()
        evictionTask = Task { [weak self, idleEvictionSeconds] in
            try? await Task.sleep(for: idleEvictionSeconds)
            guard !Task.isCancelled else { return }
            await self?.evict()
        }
    }

    private func ensureDaemon(
        workerURL: URL
    ) throws -> (WorkerLineReader, WorkerStderrTail, FileHandle, Process) {
        if let proc = process,
           proc.isRunning,
           self.workerURL == workerURL,
           let reader = lineReader,
           let tail = stderrTail,
           let stdin = stdinHandle {
            return (reader, tail, stdin, proc)
        }

        resetProcess()

        let proc = Process()
        proc.executableURL = workerURL
        proc.arguments = ["--daemon"]

        let standardInput = Pipe()
        let standardOutput = Pipe()
        let standardError = Pipe()
        proc.standardInput = standardInput
        proc.standardOutput = standardOutput
        proc.standardError = standardError

        let tail = WorkerStderrTail()
        standardError.fileHandleForReading.readabilityHandler = { handle in
            tail.append(handle.availableData)
        }

        try proc.run()
        let reader = WorkerLineReader(handle: standardOutput.fileHandleForReading)

        self.process = proc
        self.workerURL = workerURL
        self.stdinHandle = standardInput.fileHandleForWriting
        self.lineReader = reader
        self.stderrTail = tail

        return (reader, tail, standardInput.fileHandleForWriting, proc)
    }

    private func resetProcess() {
        if let handle = stdinHandle {
            try? handle.close()
        }
        if let proc = process {
            if let stderrPipe = proc.standardError as? Pipe {
                stderrPipe.fileHandleForReading.readabilityHandler = nil
            }
            if proc.isRunning {
                proc.terminate()
            }
        }
        process = nil
        workerURL = nil
        stdinHandle = nil
        lineReader = nil
        stderrTail = nil
    }

    private func writeAll(_ data: Data, to handle: FileHandle) throws {
        try handle.write(contentsOf: data)
    }

    private func waitForLine(
        reader: WorkerLineReader,
        process: Process
    ) async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Data?.self) { group in
                group.addTask {
                    await reader.readLine()
                }
                group.addTask { [requestTimeoutNanoseconds] in
                    try await Task.sleep(nanoseconds: requestTimeoutNanoseconds)
                    if process.isRunning {
                        process.terminate()
                    }
                    throw MLXSwiftPolishingError.workerFailed(
                        "MLX worker timed out after 300 seconds."
                    )
                }

                let first = try await group.next() ?? nil
                group.cancelAll()
                return first
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }
    }

    private func readableWorkerError(
        _ message: String?,
        terminationStatus: Int32
    ) -> String {
        guard let message, !message.isEmpty else {
            return "MLX worker exited with status \(terminationStatus)."
        }

        if message.contains("NSRangeException"),
           message.contains("load_device") || message.contains("default_gpu") {
            return "MLX could not open a Metal GPU device in the worker process."
        }

        if message.count > 600 {
            return String(message.prefix(600)) + "..."
        }

        return message
    }
}

private enum MLXSwiftPolishingError: LocalizedError {
    case modelNotReady(String)
    case workerUnavailable(String)
    case workerFailed(String)

    var errorDescription: String? {
        switch self {
        case .modelNotReady(let message),
             .workerUnavailable(let message),
             .workerFailed(let message):
            message
        }
    }
}
