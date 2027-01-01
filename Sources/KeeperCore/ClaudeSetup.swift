import CryptoKit
import Foundation

/// Puts the app's Claude plugin, a skill and the connection to this app, in the folder Claude Code reads its skills from.
/// Claude loads it in the next session. Nothing else in Claude's settings is touched.
public struct ClaudeSetup {
  public enum State: Equatable { case noClaude, notSetUp, setUp, taken }
  /// the plugin inside the app, Claude's own folder, and what this app starts for Claude
  let source: URL, claude: URL, helper: URL
  public init(source: URL, claude: URL = URL(filePath: NSHomeDirectory()).appending(path: ".claude"), helper: URL) {
    self.source = source; self.claude = claude; self.helper = helper
  }

  public var folder: URL { claude.appending(path: "skills/keeperlive") }
  private static let files = [".claude-plugin/plugin.json", "skills/live-meeting/SKILL.md", ".mcp.json"]
  private static let mark = ".installed-by-keeperlive"

  public var state: State {
    let fm = FileManager.default
    if fm.fileExists(atPath: folder.path) { return fm.fileExists(atPath: folder.appending(path: Self.mark).path) ? .setUp : .taken }
    return fm.fileExists(atPath: claude.path) ? .notSetUp : .noClaude
  }

  /// What goes in each file. The connection names the helper of the app that is running, wherever it is.
  private func contents() throws -> [String: Data] {
    var all: [String: Data] = [:]
    for f in Self.files.dropLast() { all[f] = try Data(contentsOf: source.appending(path: f)) }
    let servers = ["mcpServers": ["keeperlive": ["type": "stdio", "command": helper.path, "args": [String]()] as [String: Any]]]
    all[".mcp.json"] = try JSONSerialization.data(withJSONObject: servers, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    return all
  }
  private static func hash(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

  public func install() throws {
    guard state == .notSetUp else { return }
    try write(contents(), over: [:])
  }

  /// After an app update: brings the plugin up to date. A file the user has changed stays as they have it.
  public func refresh() throws {
    guard state == .setUp else { return }
    let old = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: folder.appending(path: Self.mark)))) ?? [:]
    try write(contents(), over: old)
  }

  private func write(_ new: [String: Data], over old: [String: String]) throws {
    let fm = FileManager.default
    var hashes = old
    for (name, data) in new {
      let to = folder.appending(path: name), h = Self.hash(data)
      if let now = try? Data(contentsOf: to) {
        if Self.hash(now) == h { hashes[name] = h; continue }
        guard old[name] == Self.hash(now) else { continue }
      } else if old[name] != nil { continue }  // the user took it out
      try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: to, options: .atomic)
      hashes[name] = h
    }
    let m = JSONEncoder(); m.outputFormatting = [.sortedKeys, .prettyPrinted]
    let made = try m.encode(hashes), to = folder.appending(path: Self.mark)
    if (try? Data(contentsOf: to)) != made { try made.write(to: to, options: .atomic) }
  }

  /// To the Trash, so a changed skill can be brought back.
  public func remove() throws {
    guard state == .setUp else { return }
    try FileManager.default.trashItem(at: folder, resultingItemURL: nil)
  }
}
