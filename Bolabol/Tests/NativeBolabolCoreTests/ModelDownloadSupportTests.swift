import CryptoKit
import Foundation
import Testing

@testable import NativeBolabolCore

@Suite("ModelDownloadSupport")
struct ModelDownloadSupportTests {

  @Test("DownloadByteProgressFormatter formats GB, MB, and clamps bounds")
  func byteProgressFormatting() {
    #expect(
      DownloadByteProgressFormatter.format(downloadedBytes: 4_400_000_000, totalBytes: 5_100_000_000)
        == "4.4 / 5.1 GB · 86%"
    )
    #expect(
      DownloadByteProgressFormatter.format(downloadedBytes: 0, totalBytes: 5_100_000_000)
        == "0.0 / 5.1 GB · 0%"
    )
    #expect(
      DownloadByteProgressFormatter.format(downloadedBytes: 9_000_000_000, totalBytes: 5_100_000_000)
        == "5.1 / 5.1 GB · 100%"
    )
    #expect(
      DownloadByteProgressFormatter.format(downloadedBytes: -100, totalBytes: 500_000_000)
        == "0.0 / 500.0 MB · 0%"
    )
    #expect(
      DownloadByteProgressFormatter.format(downloadedBytes: 250_000_000, totalBytes: 500_000_000)
        == "250.0 / 500.0 MB · 50%"
    )
  }

  @Test("DownloadFileLock prevents concurrent lock acquisition and cleans up lock file")
  func fileLockExclusivity() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("bolabol-lock-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    let targetFile = tempDir.appendingPathComponent("model.safetensors.download")
    let firstLock = try DownloadFileLock.acquire(for: targetFile)
    #expect(FileManager.default.fileExists(atPath: firstLock.lockURL.path))

    #expect(throws: DownloadFileLockError.alreadyLocked(targetFile)) {
      _ = try DownloadFileLock.acquire(for: targetFile)
    }

    firstLock.release()
    #expect(!FileManager.default.fileExists(atPath: firstLock.lockURL.path))

    let secondLock = try DownloadFileLock.acquire(for: targetFile)
    secondLock.release()
    #expect(!FileManager.default.fileExists(atPath: secondLock.lockURL.path))
  }

  @Test("SHA256FileVerifier matches case-insensitively and rejects tampered content")
  func sha256Verification() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("bolabol-sha-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    let fileURL = tempDir.appendingPathComponent("weights.bin")
    let payload = Data("bolabol-model-integrity-check".utf8)
    try payload.write(to: fileURL)

    let expected = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    #expect(try SHA256FileVerifier.verify(fileURL: fileURL, expectedHex: expected))
    #expect(try SHA256FileVerifier.verify(fileURL: fileURL, expectedHex: expected.uppercased()))

    try Data("bolabol-model-integrity-tampered".utf8).write(to: fileURL)
    #expect(try !SHA256FileVerifier.verify(fileURL: fileURL, expectedHex: expected))
  }

  @Test("ActiveDownloadProcessRegistry terminates matching tagged processes and all processes")
  func processRegistryTermination() throws {
    let registry = ActiveDownloadProcessRegistry()

    let procA = Process()
    procA.executableURL = URL(fileURLWithPath: "/bin/sleep")
    procA.arguments = ["30"]
    try procA.run()

    let procB = Process()
    procB.executableURL = URL(fileURLWithPath: "/bin/sleep")
    procB.arguments = ["30"]
    try procB.run()

    registry.register(procA, tag: "model-a")
    registry.register(procB, tag: "model-b")

    registry.terminate(tag: "model-a")
    procA.waitUntilExit()
    #expect(!procA.isRunning)
    #expect(procB.isRunning)

    registry.terminateAll()
    procB.waitUntilExit()
    #expect(!procB.isRunning)

    registry.unregister(procA)
    registry.unregister(procB)
  }
}
