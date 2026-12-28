import CoreML
import Foundation
import NativeBolabolCore

/// Only pinned graph components, vocabulary and attribution are installed.
struct GigaAMPackage: Sendable {
    let variant: GigaAMVariant

    var prefix: String { variant == .russian ? "GigaAMv4" : "GigaAMMultilingual" }

    private var revision: String {
        switch variant {
        case .russian: "bf15fb5fa968c9ebcb02f443707ae8e4209868b6"
        case .multilingual: "8ee71e116efaeef497562c970d561d6ecaeb0a7c"
        }
    }

    private var components: [String] {
        ["Encoder", "DecoderStep", "JointStep"].map { prefix + $0 }
    }

    func isComplete(at root: URL) -> Bool {
        let files =
            ["tokens.json", "model_info.json", "LICENSE"]
            + components.flatMap { component in
                ["coremldata.bin", "model.mil", "weights/weight.bin"].map { "\(component).mlmodelc/\($0)" }
            }
        return files.allSatisfy { name in
            guard
                let values = try? root.appendingPathComponent(name).resourceValues(
                    forKeys: [.isRegularFileKey, .fileSizeKey]
                )
            else { return false }
            return values.isRegularFile == true && (values.fileSize ?? 0) > 0
        }
    }

    func install(
        at destination: URL,
        progress: @Sendable (Double) -> Void,
        fetch: @Sendable (URL) async throws -> URL
    ) async throws -> URL {
        let descriptor = variant.descriptor
        let package = PinnedModelPackage(
            repo: descriptor.modelRepositoryID, revision: revision,
            checksums: checksums, bytes: descriptor.capabilities.approxDownloadBytes
        )
        return try await package.install(at: destination, progress: progress, fetch: fetch) { stage in
            let manager = FileManager.default
            if variant == .russian {
                for name in components {
                    try Task.checkCancellation()
                    let source = stage.appendingPathComponent(name + ".mlpackage")
                    let compiled = try await MLModel.compileModel(at: source)
                    defer { try? manager.removeItem(at: compiled) }
                    try manager.moveItem(at: compiled, to: stage.appendingPathComponent(name + ".mlmodelc"))
                    try manager.removeItem(at: source)
                }
            }
            guard isComplete(at: stage) else { throw GigaAMTranscriptionError.invalidModelConfig }
        }
    }
}
