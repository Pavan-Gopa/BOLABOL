import Foundation
import NativeBolabolCore

enum HyMTAssets {
    static let providerID = "local-hy-mt2-1.8b-4bit"
    static let name = "Hy-MT2 1.8B · MLX"
    static let directory = SharedModelsRoot.resolve()
        .appendingPathComponent("translation/Hy-MT2-1.8B-4bit", isDirectory: true)

    static let package = PinnedModelPackage(
        repo: "mlx-community/Hy-MT2-1.8B-4bit",
        revision: "e5c6fe56c7b3bc77fae5ae92db31f2178f1e6912",
        checksums: [
            "LICENSE.txt": "1af3c6dc0c697277cbb6b68720787c1caa43a79c5626bf9f19cd8c00de9c8cd4",
            "chat_template.jinja": "b7491ec0e9c869dfce20f2176758099bf248d979dd05530ede99deb21698acee",
            "config.json": "63180daf56cf2ca15223b358eae0bcb5252b7fd4bfa2b2882b36e82f4c410da8",
            "generation_config.json": "0e28667f1cb4c7b880b9223b2d87978f88e79ed7ae037de1021f826c18d4ed6f",
            "model.safetensors": "a9cecbc77050b86b2fa3df3a8941d34ed3585cdbcce07bd64b3da289d50537c6",
            "model.safetensors.index.json": "6026955be1656bf6cf7b9ffd56aac91c88287ba13fbab8b9f140655464b9de4b",
            "tokenizer.json": "b475bbef1b0b2fd57dcb865332b546475bd1ede2deb3bb91bafd0c047a8a530a",
            "tokenizer_config.json": "9c8fad86305966b62964ad3f4b56d00fb3234141028a31710ca312ba3e417cd9"
        ],
        bytes: 1_017_375_343
    )

    static func isInstalled(at root: URL) -> Bool {
        var bytes = 0
        for path in package.checksums.keys {
            let url = root.appendingPathComponent(path)
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                values.isRegularFile == true, let size = values.fileSize, size > 0
            else { return false }
            bytes += size
        }
        return bytes == package.bytes
    }
}
