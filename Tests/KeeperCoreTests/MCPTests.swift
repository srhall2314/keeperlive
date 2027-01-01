import Testing
import Foundation
@testable import KeeperCore

@MainActor @Suite struct MCPTests {
  let meeting = Meeting(root: nil)
  func server() -> MCPServer { let s = MCPServer(meeting: meeting); s.hold = .milliseconds(300); return s }
  func call(_ s: MCPServer, _ tool: String, _ args: [String: Any] = [:]) async -> [String: Any] {
    let body = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": args]])
    let o = try! JSONSerialization.jsonObject(with: await s.handle(body)!) as! [String: Any]
    let text = ((o["result"] as! [String: Any])["content"] as! [[String: Any]])[0]["text"] as! String
    return try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
  }
  func events(_ r: [String: Any]) -> [[String: Any]] { r["events"] as! [[String: Any]] }
  func line(_ t: String, _ ms: Double = 1000) -> Line { Line(startMs: ms, endMs: ms + 500, text: t) }

  /// Codex ends a tool call after 60 seconds
  @Test @MainActor func quietWaitEndsBeforeAgentsGiveUp() { #expect(MCPServer(meeting: Meeting(root: nil)).hold <= .seconds(55)) }

  @Test func firstCallGivesTheMeetingSoFarAndActions() async {
    meeting.addItem(.prep, "Ask about the budget"); meeting.start(); meeting.said(line("Hello.", 62_000))
    let r = await call(server(), "wait_for_updates")
    #expect(events(r).last?["text"] as? String == "Hello."); #expect(events(r).last?["at"] as? String == "00:01:02")
    #expect((r["actions"] as! [[String: Any]]).count == 1); #expect(r["listening"] as? Bool == true)
  }
  @Test func waitsAndAnswersTheMomentSomethingIsSaid() async {
    let s = server(); s.hold = .seconds(20)
    let c = await call(s, "wait_for_updates")["cursor"] as! String
    let t0 = ContinuousClock.now
    meeting.setPublic(true, atMs: 0)
    Task { try? await Task.sleep(for: .milliseconds(200)); meeting.said(line("Kyle, add that as an action.")) }
    let r = await call(s, "wait_for_updates", ["cursor": c])
    #expect(ContinuousClock.now - t0 < .seconds(2))
    #expect(events(r)[0]["kyle"] as? Bool == true)
    #expect(meeting.aiWaiting == 0)
  }
  @Test func aQuietWaitEndsEmptyWithTheSameCursor() async {
    let s = server(), c = await call(s, "wait_for_updates")["cursor"] as! String
    let r = await call(s, "wait_for_updates", ["cursor": c])
    #expect(events(r).isEmpty); #expect(r["cursor"] as? String == c)
  }
  @Test func aCursorFromAnEarlierRunStartsOver() async {
    meeting.said(line("Hi."))
    let r = await call(server(), "wait_for_updates", ["cursor": "OLD-99"])
    #expect(events(r).count == 1); #expect(r["actions"] != nil)
  }
  @Test func aLongMeetingComesInPartsWithNothingLost() async {
    for i in 0..<50 { meeting.said(line("Sentence \(i).")) }
    let s = server(); s.maxChars = 1000
    var r = await call(s, "wait_for_updates"), got = events(r).count, parts = 1
    while r["more"] as? Bool == true { r = await call(s, "wait_for_updates", ["cursor": r["cursor"]!]); got += events(r).count; parts += 1 }
    #expect(got == 50); #expect(parts > 2)
  }
  @Test func aNewMeetingDropsTheOldTranscriptAndKeepsThePrep() async {
    meeting.start(); meeting.said(line("Old.")); meeting.stop()
    meeting.note("Prep for the next one"); meeting.addItem(.prep, "Budget"); meeting.start(); meeting.said(line("New."))
    let r = await call(server(), "wait_for_updates")
    #expect(events(r).compactMap { $0["text"] as? String } == ["Prep for the next one", "New."])
    #expect(meeting.items.count == 1)
  }
  @Test func theAIWritesAndItsOwnWritesDontComeBack() async {
    let s = server(), c = await call(s, "wait_for_updates")["cursor"] as! String
    let w = (await call(s, "write_actions", ["add": [["section": "actions", "text": "Send the proposal"]]]))["written"] as! [[String: Any]]
    #expect(meeting.items.map(\.text) == ["Send the proposal"]); #expect(meeting.items[0].byAI)
    #expect(events(await call(s, "wait_for_updates", ["cursor": c])).isEmpty)
    _ = await call(s, "write_actions", ["update": [["id": w[0]["id"]!, "done": true]]])
    #expect(meeting.items[0].done)
    _ = await call(s, "write_actions", ["remove": [w[0]["id"]!]])
    #expect(meeting.items.isEmpty)
  }
  @Test func theAINeverWritesOverAnEditItHasNotSeen() async {
    let s = server()
    let c = await call(s, "wait_for_updates")["cursor"] as! String
    _ = await call(s, "write_actions", ["add": [["section": "actions", "text": "Send it"]]])
    let id = meeting.items[0].id
    meeting.edit(id, text: "Send it Friday")
    #expect((await call(s, "write_actions", ["update": [["id": id, "text": "Send it Monday"]]]))["problems"] != nil)
    #expect(meeting.items[0].text == "Send it Friday")
    s.hold = .seconds(10)
    #expect(events(await call(s, "wait_for_updates", ["cursor": c]))[0]["type"] as? String == "item_changed")
    #expect((await call(s, "write_actions", ["update": [["id": id, "text": "Send it Friday at 3"]]]))["problems"] == nil)
    #expect((await call(s, "write_actions", ["remove": [id]]))["problems"] != nil)
    #expect(meeting.items.count == 1)
  }
  @Test func aReplyShowsAndIsNoNewsToTheAI() async {
    let s = server(), c = await call(s, "wait_for_updates")["cursor"] as! String
    var shown: [String] = []; meeting.onReply = { shown.append($0) }
    _ = await call(s, "reply", ["text": "On it."])
    #expect(shown == ["On it."])
    #expect(events(await call(s, "wait_for_updates", ["cursor": c])).isEmpty)
    #expect(events(await call(s, "wait_for_updates")).map { $0["type"] as? String } == ["your_reply"])
  }
  @Test func payAttentionCoversWhatWasSaidWhileItWasOn() async {
    meeting.start()
    meeting.said(line("Before.", 0))
    meeting.setAttentive(true, atMs: 1000); meeting.setAttentive(false, atMs: 5000)
    // read after the button was off again
    meeting.said(line("During.", 4800)); meeting.said(line("After.", 5200))
    let r = events(await call(server(), "wait_for_updates")).filter { $0["asked"] as? Bool == true }
    #expect(r.map { $0["text"] as? String } == ["During."])
  }
  @Test func aMarkedPassageReachesTheAI() async {
    meeting.mark("follow up on the proposal")
    #expect(events(await call(server(), "wait_for_updates"))[0]["type"] as? String == "marked")
  }
  func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: "kl-\(UUID().uuidString)") }

  @Test func eachMeetingIsAFileAndOpeningAnotherLosesNothing() async throws {
    let dir = folder(); defer { try? FileManager.default.removeItem(at: dir) }
    let meeting = Meeting(root: dir), s = MCPServer(meeting: meeting); s.hold = .milliseconds(300)
    #expect(meeting.file == nil); #expect(meeting.all.isEmpty)
    let c = await call(s, "wait_for_updates")["cursor"] as! String
    let id = meeting.addItem(.prep, "Budget")
    #expect(meeting.unnamed); try meeting.rename("Acme: Q1/Q2"); #expect(meeting.name == "Acme. Q1-Q2")
    meeting.setPublic(true, atMs: 0); meeting.edit(id, text: "Budget, still typing")
    let first = meeting.file!
    try meeting.open(nil)
    #expect(meeting.items.isEmpty); #expect(!meeting.isPublic); #expect(meeting.name == nil)
    // work left from the first can't land in the second, unless it is meant for it
    let late: [String: Any] = ["add": [["section": "actions", "text": "Late"]]]
    #expect((await call(s, "write_actions", late))["problems"] != nil); #expect(meeting.items.isEmpty)
    #expect((await call(s, "reply", ["text": "Late"]))["problem"] != nil)
    let firstID = meeting.all[0].id
    #expect((await call(s, "write_actions", late.merging(["meeting": firstID]) { a, _ in a }))["problems"] == nil); #expect(meeting.items.isEmpty)
    let r = await call(s, "wait_for_updates", ["cursor": c])
    #expect(events(r).map { $0["type"] as? String } == ["meeting_opened"]); #expect((r["actions"] as! [Any]).isEmpty)
    #expect((await call(s, "write_actions", late))["problems"] == nil)
    // the same name never takes another's place
    try meeting.rename("Acme. Q1-Q2"); #expect(meeting.name == "Acme. Q1-Q2 (2)")
    try meeting.open(first); #expect(meeting.items.map(\.text) == ["Budget, still typing", "Late"]); #expect(meeting.id == firstID)
    // going from one with a transcript to another leaves the other as it was
    let had = try Data(contentsOf: first.appending(path: "meeting.json"))
    try meeting.open(nil); meeting.addItem(.prep, "x"); meeting.transcript = "Call.txt"; let third = meeting.file!
    try meeting.open(first); #expect(meeting.id == firstID && meeting.items.count == 2); #expect(try Data(contentsOf: first.appending(path: "meeting.json")) == had)
    #expect(meeting.transcript == nil); try FileManager.default.removeItem(at: third)
    // the app opens where it was
    let again = Meeting(root: dir); #expect(again.id == firstID); #expect(again.all.count == 2)
    again.start(); #expect(throws: Meeting.Refusal.self) { try again.open(nil) }; #expect(throws: Meeting.Refusal.self) { try again.rename("No") }
  }
  @Test func theAIPrepsSeveralWithoutTouchingTheOpenOne() async throws {
    let dir = folder(); defer { try? FileManager.default.removeItem(at: dir) }
    let meeting = Meeting(root: dir), s = MCPServer(meeting: meeting); s.hold = .milliseconds(300)
    _ = await call(s, "wait_for_updates"); meeting.start()
    var ids: [String] = []
    for (n, t) in [("Late one", "2027-01-05T16:00"), ("Early one", "2027-01-05T09:30")] {
      let r = await call(s, "save_meeting", ["name": n, "starts": t]); ids.append(r["id"] as! String); #expect(r["open"] as? Bool == false)
      #expect((await call(s, "write_actions", ["meeting": r["id"]!, "add": [["section": "prep", "text": "For \(n)"]]]))["problems"] == nil)
      #expect((await call(s, "write_slides", ["meeting": r["id"]!, "add": [["title": "T", "html": "<h1>\(n)</h1>"]]]))["problems"] == nil)
    }
    #expect((await call(s, "write_slides", ["meeting": ids[0], "show": "none"]))["problems"] != nil)
    #expect(meeting.items.isEmpty && meeting.deck.slides.isEmpty && meeting.listening)
    #expect(((await call(s, "list_meetings"))["meetings"] as! [[String: Any]]).map { $0["name"] as? String } == ["Early one", "Late one"])
    #expect((await call(s, "save_meeting", ["meeting": ids[1], "open": true]))["problems"] != nil)
    #expect((await call(s, "save_meeting", ["name": "x", "starts": "soon"]))["problems"] != nil)
    #expect((await call(s, "read_meeting", ["meeting": "nope"]))["problems"] != nil)
    let r = await call(s, "read_meeting", ["meeting": ids[1], "slides": ["all"]])
    #expect((r["actions"] as! [[String: Any]])[0]["text"] as? String == "For Early one"); #expect((r["html"] as! [String: String]).values.first!.contains("<h1>Early one</h1>"))
    meeting.stop(); #expect((await call(s, "save_meeting", ["meeting": ids[1], "open": true]))["open"] as? Bool == true)
    #expect(meeting.name == "Early one" && meeting.items.count == 1 && meeting.deck.slides.count == 1); #expect(meeting.deck.shown == nil)
  }
  @Test func aMeetingThatCantBeSavedSaysSo() throws {
    let blocked = folder(); try Data().write(to: blocked); defer { try? FileManager.default.removeItem(at: blocked) }
    let meeting = Meeting(root: blocked); var said = 0; meeting.onSaveProblem = { _ in said += 1 }
    meeting.addItem(.actions, "Keep me"); #expect(said > 0); #expect(meeting.items.count == 1)
  }
  @Test func whatWasOpenBeforeMeetingFilesComesAlong() throws {
    let dir = folder(); defer { try? FileManager.default.removeItem(at: dir) }
    let old = dir.appending(path: "Actions.json"), t = dir.appending(path: "Transcripts")
    try FileManager.default.createDirectory(at: t, withIntermediateDirectories: true)
    try Data("[00:01:02] Hello there.\n".utf8).write(to: t.appending(path: "Call.txt"))
    try Data(#"{"items":[{"id":"a","section":"prep","text":"Old","done":false,"byAI":false}],"transcript":"Call.txt","deck":{"slides":[{"id":"s1","title":"Hi","html":"<div class=\"slide center\"><h1>Hi</h1></div>"}],"current":"s1"}}"#.utf8).write(to: old)
    let root = dir.appending(path: "Meetings"), m = Meeting(root: root, old: old)
    #expect(m.name == "Call" && m.unnamed && m.items.map(\.text) == ["Old"]); #expect(m.lines().map(\.text) == ["Hello there."]); #expect(m.lines()[0].startMs == 62_000)
    #expect(m.deck.slides.map(\.title) == ["Hi"]); #expect(m.deck.slides[0].html.hasSuffix(" class=\"center\"><h1>Hi</h1></section>")); #expect(m.deck.shown == nil)
    #expect(FileManager.default.fileExists(atPath: old.path) && FileManager.default.fileExists(atPath: t.appending(path: "Call.txt").path))
    m.addItem(.prep, "New"); #expect(Meeting(root: root, old: old).items.count == 2)
  }
  @Test func theKeywordCountsOnlyInPublic() async throws {
    let meeting = Meeting(root: nil), s = MCPServer(meeting: meeting); s.hold = .milliseconds(300)
    meeting.start(); meeting.said(line("Kyle, one.", 0))
    meeting.setPublic(true, atMs: 1000)
    // said before the switch, written after it
    meeting.said(line("Kyle, two.", 900)); meeting.said(line("Kyle, three.", 1100))
    meeting.setPublic(false, atMs: 3000)
    meeting.said(line("Kyle, four.", 2900)); meeting.said(line("Kyle, five.", 3100))
    var r = await call(s, "wait_for_updates")
    #expect(events(r).dropFirst().map { $0["kyle"] as? Bool == true } == [false, false, true, true, false]); #expect(r["mode"] as? String == "private")
    // chosen before Start, it holds for the call; a new call is private again
    meeting.stop(); meeting.setPublic(true, atMs: 0); meeting.start(); meeting.said(line("Kyle, six.", 10))
    r = await call(s, "wait_for_updates")
    #expect(events(r).last?["kyle"] as? Bool == true); #expect(r["mode"] as? String == "public")
    meeting.stop(); try meeting.open(nil); #expect(!meeting.isPublic)
  }
  @Test func slidesAreShownOnlyWhenToldAndFreezeHolds() async throws {
    let dir = folder(); defer { try? FileManager.default.removeItem(at: dir) }
    let meeting = Meeting(root: dir), s = MCPServer(meeting: meeting); s.hold = .milliseconds(300)
    let d = meeting.deck
    var r = await call(s, "write_slides", ["add": [["title": "One", "html": "<h1>One</h1>"], ["title": "Skipped", "html": "<section id=\"skip\" hidden><h1>No</h1></section>"], ["title": "Two", "html": "<h1>Two</h1>"]]])
    #expect(r["showing"] as? String == "none"); #expect(d.shown == nil); #expect(r["window_open"] as? Bool == false)
    let ids = (r["slides"] as! [[String: Any]]).map { $0["id"] as! String }; #expect(ids[1] == "skip")
    d.step(1); #expect(d.shown?.title == "One"); d.step(-1); #expect(d.shown?.title == "One"); d.step(1); #expect(d.shown?.title == "Two"); #expect(!d.canStep(1)); d.step(-1)
    d.freeze(true)
    let before = d.page
    r = await call(s, "write_slides", ["add": [["title": "Mid", "html": "<h1>Mid</h1>", "after": ids[0]]], "update": [["id": ids[0], "html": "<h1>New</h1>"]], "css": "h1 { color: red }", "show": "new"])
    #expect(r["frozen"] as? Bool == true); #expect(d.page == before && before.contains("<h1>One</h1>")); #expect(d.slides.map(\.title) == ["One", "Mid", "Skipped", "Two"])
    d.freeze(false); #expect(d.shown?.title == "Mid"); #expect(d.page.contains("color: red"))
    // removing the one that is up leaves an empty screen, never the next one
    d.remove(d.current!); #expect(d.shown == nil); #expect(!d.page.contains("<section id"))
    #expect((await call(s, "write_slides", ["show": "nope"]))["problems"] != nil)
    #expect((await call(s, "write_slides", ["css": "</style><h1>"]))["problems"] != nil)
    d.show(ids[2])
    let again = Meeting(root: dir)
    #expect(again.deck.slides == d.slides); #expect(again.deck.css == "h1 { color: red }"); #expect(again.deck.shown == nil)
    try meeting.open(nil); #expect(d.slides.isEmpty && d.shown == nil && !d.page.contains("<section id"))
  }
  @Test func theDeckOnDiskIsLaidOutAsClaudeSlidesAndPicturesGoInThePage() async throws {
    let dir = folder(); defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let pic = dir.appending(path: "My logo.svg"); try Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8).write(to: pic)
    let secret = dir.appending(path: "secret.png"); try Data("not a picture".utf8).write(to: secret)
    let meeting = Meeting(root: dir), s = MCPServer(meeting: meeting), d = meeting.deck
    // a look written before there is a slide is kept
    let early = await call(s, "save_meeting", ["name": "Early"])["id"] as! String
    _ = await call(s, "write_slides", ["meeting": early, "css": "h1 { color: teal }"]); #expect((await call(s, "read_meeting", ["meeting": early, "slides": ["all"]]))["css"] as? String == "h1 { color: teal }")
    var r = await call(s, "write_slides", ["files": [["path": pic.path]]])
    #expect((r["files"] as! [[String: Any]])[0]["src"] as? String == "images/My-logo.svg")
    r = await call(s, "write_slides", ["files": [["path": secret.path], ["path": "/etc/passwd"], ["path": "/nope.png"]]]); #expect((r["problems"] as! [Any]).count == 3)
    r = await call(s, "write_slides", ["add": [["title": "Plan", "html": "<section class=\"center\" id=\"plan\">\n<h1>Plan</h1><img src=\"images/My-logo.svg\" alt=\"Logo\"><img src=\"images/../../x.png\"><aside>Say <b>hi</b> &amp; smile</aside>\n</section>"], ["title": "Same id", "html": "<section id=\"plan\"><h1>2</h1></section>"]], "show": "plan"])
    #expect(d.page.contains("src=\"data:image/svg+xml;base64,") && !d.page.contains("images/My-logo")); #expect(d.slides[0].notes == "Say hi & smile")
    let p = meeting.file!.appending(path: "project"), o = try JSONSerialization.jsonObject(with: Data(contentsOf: p.appending(path: "deck.json"))) as! [String: Any]
    #expect(o["v"] as? Int == 5 && o["lists"] as? String == "css"); #expect((o["order"] as! [String]).first == "plan" && Set(o["order"] as! [String]).count == 2)
    #expect(try String(contentsOf: p.appending(path: "slides/plan.html"), encoding: .utf8).hasPrefix("<section id=\"plan\" class=\"center\">"))
    d.remove("plan"); #expect(!FileManager.default.fileExists(atPath: p.appending(path: "slides/plan.html").path))
  }
  @Test func aFinishedCallIsAJSONFileWithTheSummaryAndNothingPrivate() async throws {
    let dir = folder(); defer { try? FileManager.default.removeItem(at: dir) }
    let meeting = Meeting(root: dir), s = MCPServer(meeting: meeting); s.hold = .milliseconds(300)
    try meeting.rename("Proposal")
    meeting.start(); meeting.said(line("We send it Thursday.", 2000)); meeting.transcript = "Call.txt"
    meeting.note("Secret note"); meeting.addItem(.actions, "Secret item")
    #expect((await call(s, "write_summary", ["text": "Too soon"]))["problem"] != nil)
    meeting.finish([line("We send it Thursday.", 2000)], started: Date(timeIntervalSince1970: 1_767_000_000)); meeting.stop()
    #expect((await call(s, "write_summary", ["text": "It goes Thursday."]))["saved"] as? Bool == true)
    let text = try String(contentsOf: meeting.file!.appending(path: "Call.json"), encoding: .utf8)
    #expect(!text.contains("Secret"))
    let o = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
    #expect(o["title"] as? String == "Proposal"); #expect(o["summary"] as? String == "It goes Thursday."); #expect(o["start"] as? String == "2025-12-29T09:20:00Z")
    #expect(((o["segments"] as! [[String: Any]])[0]["end"]) as? Int == 2500)
    // it is still there after the app was closed, and the person's own words stand
    let again = Meeting(root: dir)
    #expect(again.call == meeting.call); #expect(again.lines().count == 1); again.editSummary("Mine")
    #expect(throws: Meeting.Refusal.self) { try again.aiSummary("Theirs") }
    #expect(again.call?.summary == "Mine")
  }
  @Test func kyleIsAWord() {
    for t in ["Kyle, add that.", "ask kyle's team", "Hey KYLE"] { #expect(MCPServer.saysKyle(t)) }
    #expect(!MCPServer.saysKyle("Kylemore Abbey"))
  }
}

@Suite struct LocalServerTests {
  @Test func parsesRequestsThatComeInPieces() {
    let whole = Data("POST /mcp HTTP/1.1\r\nHost: a\r\nContent-Length: 4\r\n\r\nbodyGET".utf8)
    for n in 0..<(whole.count - 3) { if case .needMore = LocalServer.parse(whole.prefix(n)) {} else { Issue.record("at \(n)") } }
    guard case .request(let r, let rest) = LocalServer.parse(whole) else { Issue.record("no request"); return }
    #expect(r.method == "POST" && r.path == "/mcp" && r.headers["host"] == "a"); #expect(r.body == Data("body".utf8)); #expect(rest == Data("GET".utf8))
    if case .bad = LocalServer.parse(Data("POST / HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n".utf8)) {} else { Issue.record("too big") }
  }
  @Test func onlyThisMacWithTheKeyGetsAnAnswer() async throws {
    let s = LocalServer(port: 47899, key: "secret") { _ in Data("{}".utf8) }
    s.start { Issue.record($0) }
    defer { s.stop() }
    try await Task.sleep(for: .milliseconds(300))
    func status(_ h: [String: String], method: String = "POST", path: String = "/mcp") async throws -> Int {
      var r = URLRequest(url: URL(string: "http://127.0.0.1:47899\(path)")!)
      r.httpMethod = method; if method == "POST" { r.httpBody = Data("{}".utf8) }
      for (k, v) in h { r.setValue(v, forHTTPHeaderField: k) }
      return (try await URLSession(configuration: .ephemeral).data(for: r).1 as! HTTPURLResponse).statusCode
    }
    let ok = ["Authorization": "Bearer secret"]
    #expect(try await status(ok) == 200)
    #expect(try await status([:]) == 401)
    #expect(try await status(["Authorization": "Bearer wrong!"]) == 401)
    #expect(try await status(ok.merging(["Origin": "https://example.com"]) { $1 }) == 403)
    #expect(try await status(ok, method: "GET") == 405)
    #expect(try await status(ok, path: "/") == 404)
  }
}
