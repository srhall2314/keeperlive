import Foundation

/// A meeting as one file the person can name, open and move: a folder that Finder shows as a file.
/// Inside: meeting.json (Actions), project/ (the slides), and the transcripts.
public struct MeetingInfo: Identifiable, Equatable, Sendable {
  public var id: String, name: String, file: URL
  /// when it is planned for, and when it was held
  public var starts: Date?, held: Date?
}

public enum MeetingFile {
  public static let ext = "keeperlive"
  public static let root = ModelStore.folder.appending(path: "Meetings")

  struct Content: Codable {
    var id: String
    /// the name is only the date, given by the app
    var unnamed: Bool?
    var starts: Date?, held: Date?
    var items: [ActionItem] = []
    /// the latest transcript's file name
    var transcript: String?
  }
  private static var coder: (JSONEncoder, JSONDecoder) {
    let e = JSONEncoder(), d = JSONDecoder()
    e.dateEncodingStrategy = .iso8601; d.dateDecodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return (e, d)
  }
  static func read(_ f: URL) throws -> Content { try coder.1.decode(Content.self, from: Data(contentsOf: f.appending(path: "meeting.json"))) }
  static func write(_ c: Content, to f: URL) throws {
    try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
    try coder.0.encode(c).write(to: f.appending(path: "meeting.json"), options: .atomic)
  }
  static func name(_ f: URL) -> String { f.deletingPathExtension().lastPathComponent }
  /// as a file name; nil if nothing is left of it
  static func clean(_ name: String) -> String? {
    let n = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".").components(separatedBy: .controlCharacters).joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    return n.isEmpty ? nil : String(n.prefix(100))
  }
  /// a place for it where nothing is yet
  static func free(_ name: String, in root: URL, besides: URL? = nil) -> URL {
    var n = 1
    while true {
      let u = root.appending(path: (n == 1 ? name : "\(name) (\(n))") + "." + ext, directoryHint: .isDirectory)
      if u.path.lowercased() == besides?.path.lowercased() || !FileManager.default.fileExists(atPath: u.path) { return u }
      n += 1
    }
  }
  static func list(_ root: URL) -> [MeetingInfo] {
    ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == ext }.compactMap { f in
      (try? read(f)).map { MeetingInfo(id: $0.id, name: name(f), file: f, starts: $0.starts, held: $0.held) }
    }.sorted { a, b in
      switch (a.held, b.held) {
      // planned ones first, the soonest on top; then those held, the latest on top
      case (nil, nil): (a.starts ?? .distantFuture, a.name) < (b.starts ?? .distantFuture, b.name)
      case (nil, _): true
      case (_, nil): false
      case let (x?, y?): x > y
      }
    }
  }

  /// Before 0.9 there was one Actions.json, and a folder of transcripts. The open call becomes a meeting; the old files stay where they are.
  @MainActor static func bringOver(_ old: URL, transcripts: URL, to root: URL) {
    let fm = FileManager.default
    if fm.fileExists(atPath: root.path) { return }
    struct OldSlide: Decodable { var title: String, html: String }
    struct OldDeck: Decodable { var slides: [OldSlide] }
    struct Old: Decodable { var items: [ActionItem]; var transcript: String?; var deck: OldDeck? }
    guard let d = try? Data(contentsOf: old), let o = try? JSONDecoder().decode(Old.self, from: d), !(o.items.isEmpty && o.transcript == nil && o.deck == nil) else { return }
    let base = o.transcript.map { ($0 as NSString).deletingPathExtension }
    let f = free(base ?? "Meeting", in: root)
    var c = Content(id: Meeting.newMeetingID(), unnamed: true, items: o.items)
    do {
      try fm.createDirectory(at: f, withIntermediateDirectories: true)
      if let t = o.transcript, let base, fm.fileExists(atPath: transcripts.appending(path: t).path) {
        try fm.copyItem(at: transcripts.appending(path: t), to: f.appending(path: t))
        c.transcript = t; c.held = (try? fm.attributesOfItem(atPath: transcripts.appending(path: t).path)[.creationDate]) as? Date ?? Date()
        let j = transcripts.appending(path: base + ".json")
        if fm.fileExists(atPath: j.path) { try fm.copyItem(at: j, to: f.appending(path: base + ".json")) }
      }
      try write(c, to: f)
      let m = Meeting(root: root, file: f)
      for s in o.deck?.slides ?? [] { _ = try m.deck.aiAdd(title: s.title, html: s.html, after: nil) }
      remember(f, in: root)
    } catch { try? fm.removeItem(at: root) }
  }

  // MARK: the one that was open last

  static func remember(_ f: URL?, in root: URL) {
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try? Data((f?.path ?? "").utf8).write(to: root.appending(path: ".open"), options: .atomic)
  }
  static func last(in root: URL) -> URL? {
    guard let d = try? Data(contentsOf: root.appending(path: ".open")), !d.isEmpty else { return nil }
    let f = URL(filePath: String(decoding: d, as: UTF8.self), directoryHint: .isDirectory)
    return (try? read(f)) == nil ? nil : f
  }
}
