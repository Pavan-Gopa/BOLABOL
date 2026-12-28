import CryptoKit
import Foundation

/// Fetch only app-defined paths at one revision. Unverified data stays in a private staging folder.
struct PinnedModelPackage: Sendable {
    let repo: String
    let revision: String
    let checksums: [String: String]
    let bytes: Int64

    static func download(_ url: URL, using session: URLSession) async throws -> URL {
        let (file, response) = try await session.download(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
            http.url?.scheme == "https"
        else { throw URLError(.badServerResponse) }
        return file
    }

    func install(
        at destination: URL,
        progress: @Sendable (Double) -> Void,
        fetch: @Sendable (URL) async throws -> URL,
        prepare: @Sendable (URL) async throws -> Void = { _ in }
    ) async throws -> URL {
        let manager = FileManager.default
        let parent = destination.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: stage) }

        let base = URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/")!
        var received: Int64 = 0
        for (path, hash) in checksums.sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            guard ModelDownloadPathPolicy.isSafe(path) else { throw URLError(.badURL) }
            let local = stage.appendingPathComponent(path)
            try manager.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
            let file = try await fetch(base.appendingPathComponent(path))
            try manager.moveItem(at: file, to: local)
            received += try Self.verify(local, checksum: hash)
            progress(Double(received) / Double(bytes) * 0.96)
        }

        try await prepare(stage)
        try Task.checkCancellation()
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: stage)
        } else {
            try manager.moveItem(at: stage, to: destination)
        }
        progress(1)
        return destination
    }

    static func verify(_ url: URL, checksum: String) throws -> Int64 {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        var size: Int64 = 0
        while let data = try file.read(upToCount: 1 << 20), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
            size += Int64(data.count)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == checksum else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return size
    }
}
