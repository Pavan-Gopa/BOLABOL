import Darwin
import Foundation
import HuggingFace
import MLX
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import NativeBolabolCore
import Tokenizers

extension ChatSession: @unchecked @retroactive Sendable {}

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

struct MLXPolishWorkerDaemonCommand: Codable, Sendable {
    enum Action: String, Codable, Sendable {
        case polish
        case unload
    }

    let action: Action
    let request: MLXPolishWorkerRequest?
}

struct MLXPolishWorkerDaemonReply: Codable, Sendable {
    let ok: Bool
    let response: MLXPolishWorkerResponse?
    let error: String?
}

private final class WorkerModelCache {
    var cacheKey: String?
    var container: ModelContainer?

    func clear() {
        cacheKey = nil
        container = nil
        MLX.Memory.clearCache()
    }
}

@main
struct NativeBolabolPolishWorker {
    static func main() async {
        // Register custom model types in MLXLLM registry before loading the model
        await LLMTypeRegistry.shared.registerModelType("gemma4_unified") { @Sendable (data: Data) throws -> any LanguageModel in
            let configuration = try JSONDecoder.json5().decode(Gemma4Configuration.self, from: data)
            return Gemma4Model(configuration)
        }
        await LLMTypeRegistry.shared.registerModelType("gemma4_unified_text") { @Sendable (data: Data) throws -> any LanguageModel in
            let configuration = try JSONDecoder.json5().decode(Gemma4TextConfiguration.self, from: data)
            return Gemma4TextModel(configuration)
        }

        if CommandLine.arguments.contains("--daemon") {
            await runDaemon()
            exit(EXIT_SUCCESS)
        }

        do {
            let input = FileHandle.standardInput.readDataToEndOfFile()
            let request = try JSONDecoder().decode(MLXPolishWorkerRequest.self, from: input)
            let response = try await run(request, cache: nil)
            let output = try JSONEncoder().encode(response)
            FileHandle.standardOutput.write(output)
            exit(EXIT_SUCCESS)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            FileHandle.standardError.write(Data((message + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func runDaemon() async {
        let cache = WorkerModelCache()
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        func writeReply(_ reply: MLXPolishWorkerDaemonReply) {
            guard var data = try? encoder.encode(reply) else { return }
            data.append(0x0A)
            FileHandle.standardOutput.write(data)
        }

        while let line = Swift.readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard let data = trimmed.data(using: .utf8) else {
                writeReply(MLXPolishWorkerDaemonReply(ok: false, response: nil, error: "Invalid UTF-8 command."))
                continue
            }

            do {
                let command = try decoder.decode(MLXPolishWorkerDaemonCommand.self, from: data)
                switch command.action {
                case .unload:
                    cache.clear()
                    writeReply(MLXPolishWorkerDaemonReply(ok: true, response: nil, error: nil))
                case .polish:
                    guard let request = command.request else {
                        writeReply(MLXPolishWorkerDaemonReply(ok: false, response: nil, error: "Missing polish request payload."))
                        continue
                    }
                    let response = try await run(request, cache: cache)
                    writeReply(MLXPolishWorkerDaemonReply(ok: true, response: response, error: nil))
                }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                writeReply(MLXPolishWorkerDaemonReply(ok: false, response: nil, error: message))
            }
        }

        cache.clear()
    }

    /// Suffix appended to every prompt to prevent reasoning models from
    /// dumping their chain-of-thought into the output.
    private static let noThinkingSuffix = """

    IMPORTANT: Do NOT include your thinking process, reasoning steps, or analysis in your response. Output ONLY the final text. Do NOT start with phrases like "The user wants me to…", "Let me analyze…", or "First, I need to…". Respond with nothing but the cleaned/rewritten text. Preserve the input language unless the user prompt explicitly asks for translation.
    """

    /// Finds the actual model directory within the given base directory
    private static func findModelDirectory(_ baseDirectory: URL) -> URL {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: baseDirectory,
                includingPropertiesForKeys: [.isDirectoryKey]
            )
        } catch {
            FileHandle.standardError.write(Data("Worker findModelDirectory error for \(baseDirectory.path): \(error.localizedDescription)\n".utf8))
            files = []
        }
        FileHandle.standardError.write(Data("Worker found files: \(files.map { $0.lastPathComponent })\n".utf8))

        // Look for snapshots folder (HuggingFace cache structure)
        if files.contains(where: { $0.lastPathComponent == "snapshots" }) {
            let snapshotsDir = baseDirectory.appendingPathComponent("snapshots", isDirectory: true)
            if let subdirs = try? FileManager.default.contentsOfDirectory(
                at: snapshotsDir,
                includingPropertiesForKeys: [.isDirectoryKey]
            ) {
                // Find the main snapshot folder
                for subdir in subdirs {
                    if subdir.lastPathComponent != "refs" {
                        return snapshotsDir.appendingPathComponent(subdir.lastPathComponent, isDirectory: true)
                    }
                }
            }
        }

        // Look for any subdirectory that might contain the model
        for file in files where file.lastPathComponent != "snapshots" {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: file.path, isDirectory: &isDir) && isDir.boolValue {
                return file
            }
        }

        // Fall back to the original directory
        return baseDirectory
    }

    private static func prepareModelDirectory(at baseDirectory: URL) -> URL {
        let configURL = baseDirectory.appendingPathComponent("config.json")
        guard FileManager.default.fileExists(atPath: configURL.path),
              let data = try? Data(contentsOf: configURL),
              var json = (try? JSONSerialization.jsonObject(with: data, options: [.mutableContainers])) as? [String: Any]
        else {
            return baseDirectory
        }

        guard let modelType = json["model_type"] as? String, modelType == "nemotron_h" else {
            return baseDirectory
        }

        let requiredFields: [String: Any] = [
            "moe_intermediate_size": 0,
            "moe_shared_expert_intermediate_size": 0,
            "n_routed_experts": 0,
            "num_experts_per_tok": 0
        ]

        var needsPatch = false
        for (key, _) in requiredFields {
            if json[key] == nil {
                needsPatch = true
                break
            }
        }

        guard needsPatch else {
            return baseDirectory
        }

        for (key, defaultValue) in requiredFields {
            if json[key] == nil {
                json[key] = defaultValue
            }
        }

        guard let outputData = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted]) else {
            return baseDirectory
        }

        // Try in-place write first
        do {
            try outputData.write(to: configURL)
            FileHandle.standardError.write(Data("Worker: successfully patched config.json in-place for nemotron_h model.\n".utf8))
            return baseDirectory
        } catch {
            FileHandle.standardError.write(Data("Worker: in-place patch failed (\(error.localizedDescription)). Creating symlinked temporary directory...\n".utf8))
        }

        // Fallback: create symlinked temp directory
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            
            // List files in the original directory
            let files = try FileManager.default.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil)
            for file in files {
                let filename = file.lastPathComponent
                if filename == "config.json" {
                    continue
                }
                let dest = tempDir.appendingPathComponent(filename)
                try FileManager.default.createSymbolicLink(at: dest, withDestinationURL: file)
            }
            
            // Write patched config
            try outputData.write(to: tempDir.appendingPathComponent("config.json"))
            FileHandle.standardError.write(Data("Worker: successfully created symlinked patched directory at \(tempDir.path)\n".utf8))
            return tempDir
        } catch {
            FileHandle.standardError.write(Data("Worker: failed to create symlinked patched directory: \(error.localizedDescription)\n".utf8))
            return baseDirectory
        }
    }

    private static func run(
        _ request: MLXPolishWorkerRequest,
        cache: WorkerModelCache?
    ) async throws -> MLXPolishWorkerResponse {
        let renderedPrompt = try PolishingPromptPolicy.prepare(
            template: PromptTemplate(
                id: request.templateID,
                title: request.templateTitle,
                body: request.templateBody
            ),
            transcription: request.rawText
        )

        let systemInstructions = modelPromptControlPrefix(for: request.model)
            + renderedPrompt.systemInstruction
            + "\n\n"
            + noThinkingSuffix
        var userPrompt = renderedPrompt.userContent

        // (B) Qwen3-family soft switch to suppress the <think> block. Harmless
        // for models that do not recognise it; for those whose chat template
        // hard-starts <think>, (C) below gives them enough token headroom to
        // finish thinking and still emit the final answer.
        if PolishingModelPromptControl.needsThinkingSuppression(request.model) {
            userPrompt += "\n\n/no_think"
        }

        let startedAt = Date()
        let modelDirectory = URL(fileURLWithPath: request.localModelDirectoryPath, isDirectory: true)

        // Find the actual model directory - look for snapshots folder or the first subfolder
        let actualModelDirectory = findModelDirectory(modelDirectory)
        guard FileManager.default.fileExists(atPath: actualModelDirectory.path) else {
            throw MLXSwiftPolishingError.workerFailed("Model directory not found at \(actualModelDirectory.path)")
        }

        let preparedModelDirectory = prepareModelDirectory(at: actualModelDirectory)
        let extraEOSTokens = request.model.extraEOSTokens.sorted()
        let cacheKey = "\(preparedModelDirectory.path)|\(extraEOSTokens.joined(separator: ","))"

        let container: ModelContainer
        if let cache, cache.cacheKey == cacheKey, let cachedContainer = cache.container {
            container = cachedContainer
        } else {
            cache?.clear()
            let configuration = ModelConfiguration(
                directory: preparedModelDirectory,
                extraEOSTokens: Set(request.model.extraEOSTokens)
            )
            let hubCache = HubCache(cacheDirectory: preparedModelDirectory.deletingLastPathComponent())
            let hubClient = HubClient(cache: hubCache)
            let loaded = try await MLXLMCommon.loadModelContainer(
                from: #hubDownloader(hubClient),
                using: #huggingFaceTokenizerLoader(),
                configuration: configuration
            )
            if let cache {
                cache.cacheKey = cacheKey
                cache.container = loaded
            }
            container = loaded
        }
        // (C) Reasoning models (Qwopus/Opus) emit a long <think> block before
        // the answer. With the default cap they get cut off mid-reasoning,
        // never close </think>, and never produce usable text. Give them far
        // more headroom. Sampling stays greedy (temperature 0) unless the
        // Variant 2 humor slider supplies a level; PolishingGenerationPolicy
        // then raises temperature while topP/minP guard coherence.
        let isReasoning = request.model.isReasoningModel
        let sampling = PolishingGenerationPolicy.localSamplingParameters(humorLevel: request.humorLevel)
        let session = ChatSession(
            container,
            instructions: systemInstructions,
            generateParameters: GenerateParameters(
                maxTokens: generationTokenLimit(for: request.rawText, isReasoningModel: isReasoning),
                temperature: sampling.temperature,
                topP: sampling.topP,
                minP: sampling.minP,
                repetitionPenalty: 1.08
            ),
            additionalContext: modelAdditionalContext(for: request.model)
        )
        let rawOutput = try await session.respond(to: userPrompt)
        let sanitized = ModelOutputSanitizer.sanitize(rawOutput)

        // If the sanitizer stripped everything, the model produced only
        // chain-of-thought and never reached a final answer (typical for
        // reasoning models such as Qwopus/Opus that spend their whole token
        // budget "thinking"). NEVER fall back to the raw output here: dumping
        // the raw reasoning into the note is the worst possible result.
        // Surface a clear, actionable error instead so the user can react
        // (switch to a non-reasoning instruct model, or raise the token limit).
        guard !sanitized.isEmpty else {
            throw MLXSwiftPolishingError.workerFailed(
                "The model returned only its reasoning and no final text. "
                + "This usually happens with reasoning models (e.g. Qwopus/Opus) "
                + "that spend the whole token budget thinking. Try a non-reasoning "
                + "instruct model for polishing, or increase the token limit."
            )
        }
        let response = sanitized

        return MLXPolishWorkerResponse(
            text: response,
            backendName: "MLX Swift \(request.model.displayName)",
            loadTimeMilliseconds: Int(Date().timeIntervalSince(startedAt) * 1000)
        )
    }

    private static func generationTokenLimit(
        for rawText: String,
        isReasoningModel: Bool
    ) -> Int {
        let base = rawText.count / 3 + 512
        if isReasoningModel {
            // Reasoning models spend most of their budget inside <think>; they
            // need enough room to finish reasoning AND emit the final answer,
            // otherwise the output is pure (truncated) chain-of-thought.
            return min(max(base + 2048, 4096), 8192)
        }
        // Non-reasoning instruct models answer directly — keep it tight.
        return min(max(base, 1024), 2048)
    }

    private static func modelPromptControlPrefix(
        for model: PolishingModelDescriptor
    ) -> String {
        guard PolishingModelPromptControl.needsThinkingSuppression(model) else { return "" }
        // Newer Qwen/Qwopus templates may intercept these tags and remove
        // them from context while switching the template to concise mode.
        return "<|think_off|>\n<|think_forget|>\n"
    }

    private static func modelAdditionalContext(
        for model: PolishingModelDescriptor
    ) -> [String: any Sendable] {
        var context: [String: any Sendable] = [
            "enable_thinking": false,
            "preserve_thinking": false
        ]

        if PolishingModelPromptControl.isQwenLike(model) {
            context["thinking"] = false
        }

        return context
    }
}

private enum MLXSwiftPolishingError: LocalizedError {
    case workerFailed(String)

    var errorDescription: String? {
        switch self {
        case .workerFailed(let message):
            return message
        }
    }
}
