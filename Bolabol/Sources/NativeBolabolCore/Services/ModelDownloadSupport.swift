import CryptoKit
import Darwin
import Foundation

/// Tracks active child download processes (for example `/usr/bin/curl`) so
/// cancellation and app termination never leave orphaned writers running.
public final class ActiveDownloadProcessRegistry: @unchecked Sendable {
  public static let shared = ActiveDownloadProcessRegistry()

  private struct Entry {
    weak var process: Process?
    let tag: String
  }

  private let lock = NSLock()
  private var entries: [ObjectIdentifier: Entry] = [:]

  public init() {}

  public func register(_ process: Process, tag: String) {
    let key = ObjectIdentifier(process)
    lock.withLock {
      pruneLocked()
      entries[key] = Entry(process: process, tag: tag)
    }
  }

  public func unregister(_ process: Process) {
    let key = ObjectIdentifier(process)
    lock.withLock {
      entries.removeValue(forKey: key)
      pruneLocked()
    }
  }

  public func terminate(tag: String) {
    let targets: [Process] = lock.withLock {
      pruneLocked()
      return entries.values.compactMap { entry in
        entry.tag == tag ? entry.process : nil
      }
    }
    for process in targets where process.isRunning {
      process.terminate()
    }
  }

  public func terminateAll() {
    let targets: [Process] = lock.withLock {
      pruneLocked()
      return entries.values.compactMap(\.process)
    }
    for process in targets where process.isRunning {
      process.terminate()
    }
  }

  private func pruneLocked() {
    entries = entries.filter { $0.value.process != nil }
  }
}

public enum DownloadFileLockError: LocalizedError, Equatable {
  case alreadyLocked(URL)
  case openFailed(URL, errnoCode: Int32)

  public var errorDescription: String? {
    switch self {
    case .alreadyLocked(let url):
      "Another download is already writing to \(url.lastPathComponent)."
    case .openFailed(let url, let errnoCode):
      "Failed to lock \(url.lastPathComponent) (errno \(errnoCode))."
    }
  }
}

/// Advisory exclusive file lock (`flock`) protecting a `.download` file from
/// concurrent writers across tasks or separate app instances.
public final class DownloadFileLock: @unchecked Sendable {
  public let lockURL: URL

  private let lock = NSLock()
  private var fd: Int32

  private init(lockURL: URL, fd: Int32) {
    self.lockURL = lockURL
    self.fd = fd
  }

  deinit {
    release()
  }

  public static func acquire(for fileURL: URL) throws -> DownloadFileLock {
    let lockURL = fileURL.appendingPathExtension("lock")
    let parent = lockURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

    let descriptor = lockURL.path.withCString { pathPointer in
      Darwin.open(pathPointer, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK, mode_t(0o644))
    }
    guard descriptor >= 0 else {
      let code = errno
      if code == EWOULDBLOCK || code == EAGAIN {
        throw DownloadFileLockError.alreadyLocked(fileURL)
      }
      throw DownloadFileLockError.openFailed(fileURL, errnoCode: code)
    }

    return DownloadFileLock(lockURL: lockURL, fd: descriptor)
  }

  public func release() {
    let descriptorToClose: Int32? = lock.withLock {
      guard fd >= 0 else { return nil }
      let current = fd
      fd = -1
      return current
    }
    guard let descriptorToClose else { return }
    try? FileManager.default.removeItem(at: lockURL)
    _ = Darwin.close(descriptorToClose)
  }
}

public enum SHA256FileVerifier {
  private static let chunkSize = 4 * 1024 * 1024

  public static func sha256Hex(of fileURL: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }

    var hasher = SHA256()
    while true {
      let chunk = try autoreleasepool {
        try handle.read(upToCount: chunkSize)
      }
      guard let chunk, !chunk.isEmpty else { break }
      hasher.update(data: chunk)
    }
    let digest = hasher.finalize()
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  public static func verify(fileURL: URL, expectedHex: String) throws -> Bool {
    let normalizedExpected = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !normalizedExpected.isEmpty else { return true }
    let actual = try sha256Hex(of: fileURL)
    return actual == normalizedExpected
  }
}

public enum DownloadByteProgressFormatter {
  private static let gigabyteThreshold: Double = 1_000_000_000
  private static let megabyteDivisor: Double = 1_000_000

  public static func format(downloadedBytes: Int64, totalBytes: Int64) -> String {
    guard totalBytes > 0 else {
      let mb = max(0, Double(downloadedBytes)) / megabyteDivisor
      return String(format: "%.1f MB", mb)
    }

    let clampedDownloaded = min(max(downloadedBytes, 0), totalBytes)
    let percent = Int((Double(clampedDownloaded) / Double(totalBytes)) * 100.0)
    let clampedPercent = min(max(percent, 0), 100)

    if Double(totalBytes) >= gigabyteThreshold {
      let dlGB = Double(clampedDownloaded) / gigabyteThreshold
      let totalGB = Double(totalBytes) / gigabyteThreshold
      return String(format: "%.1f / %.1f GB · %d%%", dlGB, totalGB, clampedPercent)
    } else {
      let dlMB = Double(clampedDownloaded) / megabyteDivisor
      let totalMB = Double(totalBytes) / megabyteDivisor
      return String(format: "%.1f / %.1f MB · %d%%", dlMB, totalMB, clampedPercent)
    }
  }
}
