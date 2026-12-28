import CoreML
import Foundation
import NativeBolabolCore
import Testing

@testable import NativeBolabol

@Suite("GigaAM formatted speech recognition")
struct GigaAMVariantTests {
    private func resolve(
        _ variant: GigaAMVariant, language: String? = nil, version: Int = 15
    ) -> TranscriptionSessionResolution {
        TranscriptionSessionResolver.resolve(
            activeModel: variant.descriptor,
            currentOSVersion: .init(majorVersion: version),
            primaryLanguageCode: "en", additionalLanguageCode: "ru",
            operation: .asr, sourceLanguageOverride: language
        )
    }

    @Test(arguments: GigaAMVariant.allCases)
    func catalogAndOS(_ variant: GigaAMVariant) throws {
        let model = try #require(TranscriptionModelCatalog.nativeWhisperKit.model(withID: variant.rawValue))
        #expect(model.relativeStorageSubpath == variant.folder)
        #expect(model.installSource == .huggingFace(repositoryID: "smkrv/" + variant.rawValue))
        #expect(!model.supportsNativeTranslationToEnglish)
        guard case .unavailable(.unsupportedOS) = resolve(variant, version: 14) else {
            Issue.record("The Core ML graph needs macOS 15")
            return
        }
        #expect(GigaAMPackage(variant: variant).checksums.keys.allSatisfy(ModelDownloadPathPolicy.isSafe))
    }

    @Test func russianOnly() {
        guard case .available(let plan) = resolve(.russian),
            case .unavailable(.unsupportedSourceLanguage) = resolve(.russian, language: "en")
        else {
            Issue.record("Expected only Russian on v4")
            return
        }
        #expect(plan.request.forcedLanguageCode == "ru")
        #expect(plan.languageMode == .fixed)
    }

    @Test func automaticAndForcedLanguages() throws {
        guard case .available(let plan) = resolve(.multilingual),
            case .available(let english) = TranscriptionSessionResolver.replacingGigaAMSource(in: plan, with: "en"),
            case .available(let automatic) = TranscriptionSessionResolver.replacingGigaAMSource(
                in: english, with: "auto"),
            case .unavailable(.unsupportedSourceLanguage) = resolve(.multilingual, language: "ja")
        else {
            Issue.record("Expected automatic and explicit language routing")
            return
        }
        #expect(plan == automatic)
        #expect(plan.request.forcedLanguageCode == nil)
        #expect(english.request.forcedLanguageCode == "en")
        #expect(english.engineIdentity == plan.engineIdentity)
        #expect(!english.request.translateToEnglish)
        #expect(english.sourceLanguageChoices.count == 22)
        let options = HUDLanguageMenuPolicy.options(
            backend: plan.backend, languages: .init(primaryLanguageCode: "ru", additionalLanguageCode: "en"),
            supportedSourceCodes: plan.sourceLanguageChoices, currentCode: "auto", isAutomatic: true,
            uiLanguage: .english
        )
        #expect(options.map(\.code) == GigaAMVariant.languageSlots)
        #expect(options.first?.isCurrent == true)
        #expect(options.allSatisfy { $0.isSelectable })
        for (slot, code) in GigaAMVariant.languageSlots.enumerated() {
            let vector = try GigaAMFormattedDecoder.languageVector(code)
            #expect(vector.shape == [1, 32])
            #expect((0..<32).filter { vector[$0].intValue == 1 } == [slot])
        }
        #expect(throws: GigaAMTranscriptionError.unsupportedLanguage("ja")) {
            _ = try GigaAMFormattedDecoder.languageVector("ja")
        }
    }

    @Test func failedInstallKeepsExistingDirectory() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let destination = root.appendingPathComponent("model")
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let marker = destination.appendingPathComponent("existing")
        try Data([1]).write(to: marker)
        let package = GigaAMPackage(variant: .multilingual)
        #expect(!package.isComplete(at: destination))
        await #expect(throws: CocoaError.self) {
            _ = try await package.install(
                at: destination, progress: { _ in },
                fetch: { _ in
                    let invalid = root.appendingPathComponent("bad")
                    try Data([1, 2, 3]).write(to: invalid)
                    return invalid
                })
        }
        #expect(try Data(contentsOf: marker) == Data([1]))
        #expect(try manager.contentsOfDirectory(atPath: root.path) == ["model"])
    }
}
