import Foundation
import MLX
import MLXLMCommon
import NativeBolabolCore
import Tokenizers

/// Each request gets a fresh KV cache. Only weights and the tokenizer survive between translations.
actor HyMTTranslator {
    static let shared = HyMTTranslator(directory: HyMTAssets.directory)
    private let directory: URL
    private var loaded: (HyMTModel, any Tokenizers.Tokenizer)?
    private var eviction: Task<Void, Never>?

    init(directory: URL) {
        self.directory = directory
    }

    enum Failure: LocalizedError {
        case missing, invalidInput, tooLong, incomplete

        var errorDescription: String? {
            switch self {
            case .missing: "Download Hy-MT2 in Settings → Local Models."
            case .invalidInput: "Check the translation language and source text."
            case .tooLong: "This text is too long for one local translation. Select a shorter passage."
            case .incomplete: "Hy-MT2 did not finish this translation. Try a shorter passage."
            }
        }
    }

    static func prompt(text: String, target: String) throws -> String {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let language = TranscriptionLanguageOption.displayName(for: target)
        guard !source.isEmpty, !source.contains("<｜hy_"),
            TranscriptionLanguageOption.builtIn.contains(where: { $0.displayName == language })
        else { throw Failure.invalidInput }
        guard source.utf8.count <= 65_536 else { throw Failure.tooLong }
        return "Translate the following text into \(language). Note that you should only output the translated result "
            + "without any additional explanation:\n\n" + source
    }

    func translate(text: String, target: String) async throws -> PolishingResult {
        let prompt = try Self.prompt(text: text, target: target)
        try Task.checkCancellation()
        let start = Date()
        let (model, tokenizer) = try await load()
        eviction?.cancel()
        defer {
            eviction = Task { [weak self] in
                try? await Task.sleep(for: .seconds(180))
                guard !Task.isCancelled else { return }
                await self?.releaseWeights()
            }
        }
        // Model-specific BOS, user and assistant markers from chat_template.jinja.
        let ids = [120_000, 120_006] + tokenizer.encode(text: prompt, addSpecialTokens: false) + [120_007]
        guard ids.count <= 4096 else { throw Failure.tooLong }
        try Task.checkCancellation()
        let ready = Date()
        let iterator = try TokenIterator(
            input: LMInput(tokens: MLXArray(ids)), model: model,
            parameters: GenerateParameters(maxTokens: min(8192, ids.count * 4 + 128), temperature: 0)
        )
        var tokens: [Int] = []
        for token in iterator {
            try Task.checkCancellation()
            if token == 120_020 {
                let output = tokenizer.decode(tokens: tokens, skipSpecialTokens: true)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !output.isEmpty else { throw Failure.incomplete }
                let diagnostics = EngineDiagnostics(
                    backendName: HyMTAssets.name,
                    loadTimeMilliseconds: Int(ready.timeIntervalSince(start) * 1000),
                    tokensPerSecond: Double(tokens.count) / max(0.001, Date().timeIntervalSince(ready)),
                    promptTokens: ids.count, completionTokens: tokens.count
                )
                return PolishingResult(text: output, diagnostics: diagnostics)
            }
            tokens.append(token)
        }
        throw Failure.incomplete
    }

    private func load() async throws -> (HyMTModel, any Tokenizers.Tokenizer) {
        if let loaded { return loaded }
        guard HyMTAssets.isInstalled(at: directory) else { throw Failure.missing }
        // A malformed or different checkpoint must not reach the fixed-shape MLX graph.
        for (path, expected) in HyMTAssets.package.checksums {
            _ = try PinnedModelPackage.verify(directory.appendingPathComponent(path), checksum: expected)
        }
        let tokenizer = try await AutoTokenizer.from(modelFolder: directory)
        try Task.checkCancellation()
        if let loaded { return loaded }
        let model = HyMTModel()
        try await loadWeights(modelDirectory: directory, model: model, quantization: .init(groupSize: 64, bits: 4))
        loaded = (model, tokenizer)
        return (model, tokenizer)
    }

    func evict() {
        eviction?.cancel()
        eviction = nil
        releaseWeights()
    }

    private func releaseWeights() {
        loaded = nil
        Memory.clearCache()
    }
}
