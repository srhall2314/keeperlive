import Foundation

/// The transcript on disk, one "[hh:mm:ss] words" line for each sentence. Each is written as it is finished, so a crash
/// loses nothing already shown. Made with the first line: a session where nobody spoke leaves no file.
public final class TranscriptFile {
  public static let folder = ModelStore.folder.appending(path: "Transcripts")
  public private(set) var url: URL?
  private let folder: URL, started: Date
  private var handle: FileHandle?

  public init(started: Date, folder: URL = TranscriptFile.folder) { self.started = started; self.folder = folder }

  public static func stamp(_ ms: Double) -> String {
    let s = Int(max(0, ms) / 1000)
    return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
  }

  public func add(_ line: Line) throws {
    if handle == nil { try open() }
    try handle!.write(contentsOf: Data("[\(Self.stamp(line.startMs))] \(line.text)\n".utf8))
  }

  static func name(_ started: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm"
    return "KeeperLive \(f.string(from: started))"
  }

  private func open() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = Self.name(started)
    for n in 1...99 {
      let u = folder.appending(path: n == 1 ? "\(name).txt" : "\(name) (\(n)).txt")
      // never over an earlier transcript
      guard (try? Data().write(to: u, options: .withoutOverwriting)) != nil else { continue }
      handle = try FileHandle(forWritingTo: u); url = u
      return
    }
    throw CocoaError(.fileWriteUnknown)
  }

  public func close() { try? handle?.close(); handle = nil }
}
