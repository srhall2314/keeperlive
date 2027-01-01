import CryptoKit
import Foundation

/// The speech model's file: where it is kept, and its one download.
public enum ModelStore {
  public static let bytes: Int64 = 527_797_280
  static let sha256 = "2afb16bce03e75f2c25aefc3dbc0eaba8734a98a6ddb3bba50147d6b6fcbcd89"
  static let source = URL(string: "https://huggingface.co/handy-computer/cohere-transcribe-2.0-nano-gguf/resolve/e964315c3683c5c767418452ccce0819f455ac11/cohere-transcribe-2.0-nano-Q8_0.gguf")!

  /// `KEEPERLIVE_FOLDER`: for a test copy beside the real one
  public static let folder = ProcessInfo.processInfo.environment["KEEPERLIVE_FOLDER"].map { URL(filePath: $0) } ?? URL.applicationSupportDirectory.appending(path: "KeeperLive")
  public static let file = folder.appending(path: "Models/cohere-transcribe-2.0-nano-Q8_0.gguf")

  /// The file is only ever put in place after its checksum matched, so its size is enough to know it here.
  public static var isInstalled: Bool { size(file) == bytes }
  static func size(_ url: URL) -> Int64? { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value }

  struct Problem: LocalizedError { var errorDescription: String? }

  /// Downloads the model and puts it in place. Broken connections are picked up where they stopped, a few times.
  public static func install(progress: @escaping @Sendable (Double) -> Void) async throws {
    if isInstalled { return }
    let fm = FileManager.default
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free < bytes * 2 {
      throw Problem(errorDescription: "There isn't enough free disk space for the speech model. It needs about 1 GB while it downloads.")
    }
    var resume: Data?, tries = 0
    while true {
      do {
        let got = try await Download(progress: progress).run(from: source, resume: resume, into: file.deletingLastPathComponent())
        defer { try? fm.removeItem(at: got) }
        guard size(got) == bytes, try hash(got) == sha256 else { throw Problem(errorDescription: "The speech model didn't download correctly. Try again.") }
        try? fm.removeItem(at: file)
        try fm.moveItem(at: got, to: file)
        return
      } catch let e as URLError where e.code != .cancelled && tries < 4 {
        tries += 1
        resume = e.downloadTaskResumeData
        try await Task.sleep(for: .seconds(tries * 2))
      }
    }
  }

  static func hash(_ url: URL) throws -> String {
    let h = try FileHandle(forReadingFrom: url)
    defer { try? h.close() }
    var sha = SHA256()
    while let d = try autoreleasepool(invoking: { try h.read(upToCount: 4 << 20) }), !d.isEmpty { sha.update(data: d) }
    return sha.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private final class Download: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let progress: @Sendable (Double) -> Void
    var into: URL!, done: CheckedContinuation<URL, Error>?, saved: Result<URL, Error>?
    init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

    func run(from url: URL, resume: Data?, into: URL) async throws -> URL {
      self.into = into
      let config = URLSessionConfiguration.ephemeral
      config.timeoutIntervalForRequest = 60
      let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
      defer { session.finishTasksAndInvalidate() }
      let task = resume.map(session.downloadTask(withResumeData:)) ?? session.downloadTask(with: url)
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { done = $0; task.resume() }
      } onCancel: { task.cancel() }
    }
    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten n: Int64, totalBytesExpectedToWrite _: Int64) {
      progress(min(1, Double(n) / Double(ModelStore.bytes)))
    }
    func urlSession(_: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo at: URL) {
      saved = Result {
        if let code = (t.response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(code) { throw Problem(errorDescription: "The speech model couldn't be downloaded (error \(code)). Try again later.") }
        let to = into.appending(path: "download-\(UUID().uuidString).part")
        try FileManager.default.moveItem(at: at, to: to)
        return to
      }
    }
    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
      done?.resume(with: e.map { .failure($0) } ?? saved ?? .failure(URLError(.unknown)))
      done = nil
    }
  }
}
