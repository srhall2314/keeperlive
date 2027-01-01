import Foundation
import Testing
@testable import KeeperCore

@Suite struct ClaudeSetupTests {
  let root = URL.temporaryDirectory.appending(path: "keeperlive-\(UUID())")
  var skill: URL { root.appending(path: ".claude/skills/keeperlive/skills/live-meeting/SKILL.md") }
  func make(_ text: String = "one", helper: String = "/A/keeperlive-mcp", claude: Bool = true) throws -> ClaudeSetup {
    let from = root.appending(path: "app"), fm = FileManager.default
    for d in [".claude-plugin", "skills/live-meeting"] { try fm.createDirectory(at: from.appending(path: d), withIntermediateDirectories: true) }
    try "{\"name\":\"keeperlive\"}".write(to: from.appending(path: ".claude-plugin/plugin.json"), atomically: true, encoding: .utf8)
    try text.write(to: from.appending(path: "skills/live-meeting/SKILL.md"), atomically: true, encoding: .utf8)
    if claude { try fm.createDirectory(at: root.appending(path: ".claude"), withIntermediateDirectories: true) }
    return ClaudeSetup(source: from, claude: root.appending(path: ".claude"), helper: URL(filePath: helper))
  }
  func command() throws -> String? {
    let d = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: ".claude/skills/keeperlive/.mcp.json"))) as? [String: [String: [String: Any]]]
    return d?["mcpServers"]?["keeperlive"]?["command"] as? String
  }

  @Test func setsUpAndFollowsTheApp() throws {
    let a = try make(); #expect(a.state == .notSetUp)
    try a.refresh(); #expect(a.state == .notSetUp)  // never by itself
    try a.install(); #expect(a.state == .setUp); #expect(try command() == "/A/keeperlive-mcp")
    let b = try make("two", helper: "/B/keeperlive-mcp"); try b.refresh()
    #expect(try String(contentsOf: skill, encoding: .utf8) == "two"); #expect(try command() == "/B/keeperlive-mcp")
  }
  @Test func keepsWhatTheUserChanged() throws {
    try make().install()
    try "mine".write(to: skill, atomically: true, encoding: .utf8)
    for t in ["two", "three"] { try make(t, helper: "/B/keeperlive-mcp").refresh(); #expect(try String(contentsOf: skill, encoding: .utf8) == "mine") }
    #expect(try command() == "/B/keeperlive-mcp")
  }
  @Test func leavesAFolderItDidNotMake() throws {
    let a = try make(); try FileManager.default.createDirectory(at: a.folder, withIntermediateDirectories: true)
    #expect(a.state == .taken); try a.install(); try a.refresh(); try a.remove()
    #expect(try FileManager.default.contentsOfDirectory(atPath: a.folder.path).isEmpty)
  }
  @Test func saysWhenClaudeIsNotHere() throws {
    let a = try make(claude: false); #expect(a.state == .noClaude); try a.install()
    #expect(!FileManager.default.fileExists(atPath: a.folder.path))
  }
}
