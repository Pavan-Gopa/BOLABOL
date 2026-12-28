import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXNN

/// HunYuan Dense v1 for the pinned Hy-MT2 1.8B checkpoint. Each token attends
/// through 16 query heads sharing 4 key/value heads. Q/K normalization follows RoPE.
final class HyMTModel: Module, LLMModel, KVCacheDimensionProvider {
    let vocabularySize = 120_818
    let kvHeads = Array(repeating: 4, count: 32)
    var loraLayers: [Module] { model.layers }
    private let model = Transformer()

    func callAsFunction(_ inputs: MLXArray, cache: [KVCache]?) -> MLXArray {
        var hidden = model.embedding(inputs)
        let mask = createAttentionMask(h: hidden, cache: cache?.first)
        for (index, layer) in model.layers.enumerated() {
            let residual = hidden + layer.attention(layer.inputNorm(hidden), mask: mask, cache: cache?[index])
            hidden = residual + layer.mlp(layer.postNorm(residual))
        }
        return model.embedding.asLinear(model.norm(hidden))
    }

    private final class Transformer: Module {
        @ModuleInfo(key: "embed_tokens") var embedding = Embedding(embeddingCount: 120_818, dimensions: 2048)
        let layers = (0..<32).map { _ in Block() }
        let norm = RMSNorm(dimensions: 2048, eps: 1e-5)
    }

    private final class Block: Module {
        @ModuleInfo(key: "input_layernorm") var inputNorm = RMSNorm(dimensions: 2048, eps: 1e-5)
        @ModuleInfo(key: "self_attn") var attention = Attention()
        @ModuleInfo(key: "post_attention_layernorm") var postNorm = RMSNorm(dimensions: 2048, eps: 1e-5)
        let mlp = FeedForward()
    }

    private final class FeedForward: Module {
        @ModuleInfo(key: "gate_proj") var gate = Linear(2048, 6144, bias: false)
        @ModuleInfo(key: "up_proj") var expand = Linear(2048, 6144, bias: false)
        @ModuleInfo(key: "down_proj") var down = Linear(6144, 2048, bias: false)

        func callAsFunction(_ input: MLXArray) -> MLXArray {
            down(silu(gate(input)) * expand(input))
        }
    }

    private final class Attention: Module {
        @ModuleInfo(key: "q_proj") var query = Linear(2048, 2048, bias: false)
        @ModuleInfo(key: "k_proj") var key = Linear(2048, 512, bias: false)
        @ModuleInfo(key: "v_proj") var value = Linear(2048, 512, bias: false)
        @ModuleInfo(key: "o_proj") var output = Linear(2048, 2048, bias: false)
        @ModuleInfo(key: "query_layernorm") var queryNorm = RMSNorm(dimensions: 128, eps: 1e-5)
        @ModuleInfo(key: "key_layernorm") var keyNorm = RMSNorm(dimensions: 128, eps: 1e-5)
        // Dynamic NTK scaling uses alpha^(headDim / (headDim - 2)).
        let rope = RoPE(dimensions: 128, base: 10_000 * pow(Float(1000), 128.0 / 126.0))

        func callAsFunction(
            _ input: MLXArray, mask: MLXFast.ScaledDotProductAttentionMaskMode, cache: KVCache?
        ) -> MLXArray {
            let batch = input.dim(0)
            let count = input.dim(1)
            func split(_ projection: Linear) -> MLXArray {
                projection(input).reshaped(batch, count, -1, 128).transposed(0, 2, 1, 3)
            }
            let attention = attentionWithCacheUpdate(
                queries: queryNorm(applyRotaryPosition(rope, to: split(query), cache: cache)),
                keys: keyNorm(applyRotaryPosition(rope, to: split(key), cache: cache)),
                values: split(value), cache: cache, scale: 1 / sqrt(Float(128)), mask: mask
            )
            return output(attention.transposed(0, 2, 1, 3).reshaped(batch, count, 2048))
        }
    }
}
