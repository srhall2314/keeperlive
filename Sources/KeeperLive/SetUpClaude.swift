import AppKit
import KeeperCore
import SwiftUI

@MainActor enum SetUpClaude {
  static let setup = ClaudeSetup(source: Bundle.main.resourceURL!.appending(path: "claude/keeperlive"),
                                 helper: Bundle.main.bundleURL.appending(path: "Contents/Helpers/keeperlive-mcp"))

  /// A copy run from the download folder may be moved by macOS to a place that is gone tomorrow.
  private static var movedByMacOS: Bool { Bundle.main.bundlePath.contains("/AppTranslocation/") }
  static func refresh() { if !movedByMacOS { try? setup.refresh() } }

  /// For the hint in the window: neither set up here nor added to Claude's settings by hand
  static var needed: Bool {
    guard setup.state != .setUp else { return false }
    return !((try? String(contentsOf: URL(filePath: NSHomeDirectory()).appending(path: ".claude.json"), encoding: .utf8))?.contains("keeperlive-mcp") ?? false)
  }

  static func ask() {
    if movedByMacOS { tell("Move KeeperLive to Applications first", "Then open it from there, and set up Claude."); return }
    switch setup.state {
    case .noClaude: tell("Claude isn\u{2019}t on this Mac yet", "Install the Claude app, open its Code tab once, and come back here.")
    case .taken: tell("There is already a skill named keeperlive", "It wasn\u{2019}t added by this app, so it was left alone. It is in the .claude/skills folder in your home folder.")
    case .notSetUp:
      guard tell("Set up Claude for KeeperLive?", "This adds a skill to Claude on this Mac, so it can prep your meetings and follow them here. It works in the Code tab of the Claude app, and in Claude Code.\n\nClaude gets the transcript, your notes and Actions only when you ask it to prep or follow a meeting. They then go to Anthropic.", ok: "Set Up", other: "Cancel") else { return }
      run(setup.install) { tell("Claude is set up", "In the Claude app, start a new session in the Code tab and say:\n\n\u{201C}Prep for my next call in KeeperLive, then follow it.\u{201D}") }
    case .setUp:
      guard !tell("Claude is set up", "In the Claude app, start a new session in the Code tab and say:\n\n\u{201C}Prep for my next call in KeeperLive, then follow it.\u{201D}", ok: "OK", other: "Remove from Claude") else { return }
      run(setup.remove) { tell("KeeperLive was removed from Claude", "The skill is in the Trash.") }
    }
  }
  private static func run(_ work: () throws -> Void, then: () -> Void) {
    do { try work(); then() } catch { tell("That didn\u{2019}t work", error.localizedDescription) }
  }
  @discardableResult private static func tell(_ title: String, _ text: String, ok: String = "OK", other: String? = nil) -> Bool {
    let a = NSAlert(); a.messageText = title; a.informativeText = text; a.addButton(withTitle: ok)
    if let other { a.addButton(withTitle: other) }
    return a.runModal() == .alertFirstButtonReturn
  }
}
