import Accelerate
import CoreML
import Foundation
import NativeBolabolCore

/// The formatted v4 and multilingual graphs return logits and consume the last emitted
/// token. A blank advances time without advancing the predictor's recurrent state.
struct GigaAMFormattedDecoder {
    let variant: GigaAMVariant
    let encoder: MLModel
    let predictor: MLModel
    let joint: MLModel

    private var dimension: Int { variant == .russian ? 768 : 1024 }
    private var blank: Int { variant == .russian ? 1024 : 4026 }

    static func vocabulary(_ url: URL, variant: GigaAMVariant) throws -> [Int: String] {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1_000_000,
            let pieces = try? JSONDecoder().decode([String].self, from: Data(contentsOf: url)),
            pieces.count == (variant == .russian ? 1024 : 4026), pieces.first == "<unk>"
        else { throw GigaAMTranscriptionError.invalidModelConfig }
        return Dictionary(uniqueKeysWithValues: pieces.enumerated().map { ($0.offset, $0.element) })
    }

    static func languageVector(_ code: String) throws -> MLMultiArray {
        guard let index = GigaAMVariant.languageSlots.firstIndex(of: code) else {
            throw GigaAMTranscriptionError.unsupportedLanguage(code)
        }
        var values = [Float](repeating: 0, count: 32)
        values[index] = 1
        return try makeFloatArray(shape: [1, 32], values: values)
    }

    func decode(features: MLMultiArray, frames: Int, language: String) throws -> [Int] {
        var inputs = [
            "features": features,
            "length": try makeIntArray(shape: [1], values: [frames])
        ]
        if variant == .multilingual {
            inputs["language_vector"] = try Self.languageVector(language)
        }
        let result = try encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: inputs))
        guard let encoded = result.featureValue(for: "encoded")?.multiArrayValue,
            encoded.shape.map(\.intValue) == [1, dimension, 750],
            let length = result.featureValue(for: "encoded_len")?.multiArrayValue,
            length.count == 1, length[0].intValue == (frames + 3) / 4
        else { throw GigaAMTranscriptionError.encoderFailed }

        let frame = try MLMultiArray(shape: [1, NSNumber(value: dimension)], dataType: .float32)
        let vector = frame.dataPointer.assumingMemoryBound(to: Float.self)
        let strides = encoded.strides.map(\.intValue)
        let zeros = try makeFloatArray(shape: [1, 1, 320], values: Array(repeating: 0, count: 320))
        var state = try advance(token: blank, hidden: zeros, cell: zeros)
        var tokens: [Int] = []
        for time in 0..<length[0].intValue {
            try Task.checkCancellation()
            for index in 0..<dimension {
                vector[index] = floatValue(from: encoded, at: index * strides[1] + time * strides[2])
            }
            for _ in 0..<3 {
                let token = try decision(frame: frame, decoder: state.output)
                if token == blank { break }
                tokens.append(token)
                state = try advance(token: token, hidden: state.hidden, cell: state.cell)
            }
        }
        return tokens
    }

    private struct Step {
        let output: MLMultiArray
        let hidden: MLMultiArray
        let cell: MLMultiArray
    }

    private func advance(token: Int, hidden: MLMultiArray, cell: MLMultiArray) throws -> Step {
        let inputs = [
            "token": try makeIntArray(shape: [1, 1], values: [token]),
            "h_in": hidden,
            "c_in": cell
        ]
        let step = try predictor.prediction(from: MLDictionaryFeatureProvider(dictionary: inputs))
        guard let output = step.featureValue(for: "dec_out")?.multiArrayValue,
            let nextHidden = step.featureValue(for: "h_out")?.multiArrayValue,
            let nextCell = step.featureValue(for: "c_out")?.multiArrayValue
        else { throw GigaAMTranscriptionError.invalidModelConfig }
        return Step(output: output, hidden: nextHidden, cell: nextCell)
    }

    private func decision(frame: MLMultiArray, decoder: MLMultiArray) throws -> Int {
        let input = try MLDictionaryFeatureProvider(dictionary: ["enc_t": frame, "dec_t": decoder])
        let result = try joint.prediction(from: input)
        guard let logits = result.featureValue(for: "logits")?.multiArrayValue,
            logits.dataType == .float32, logits.shape.map(\.intValue) == [1, blank + 1]
        else { throw GigaAMTranscriptionError.invalidModelConfig }
        var maximum: Float = 0
        var index: vDSP_Length = 0
        let stride = logits.strides[1].intValue
        guard stride == 1 else { throw GigaAMTranscriptionError.invalidModelConfig }
        let values = logits.dataPointer.assumingMemoryBound(to: Float.self)
        vDSP_maxvi(values, stride, &maximum, &index, vDSP_Length(logits.count))
        guard maximum.isFinite else { throw GigaAMTranscriptionError.invalidModelConfig }
        return Int(index)
    }
}
