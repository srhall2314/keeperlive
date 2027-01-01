import Combine
import Foundation

/// One entry in Actions. The person and their AI both write these.
public struct ActionItem: Codable, Identifiable, Equatable {
  public enum Section: String, Codable, CaseIterable {
    case prep, actions, research
    public var title: String { switch self { case .prep: "Prep"; case .actions: "To do"; case .research: "Research" } }
  }
  public var id: String
  public var section: Section
  public var text: String
  public var done = false
  public var byAI = false
}

/// What the window and the AI share: the transcript, the person's typed notes, and Actions.
/// Everything new is an event with a number, so the AI can ask for what came after the last one it saw and miss nothing.
@MainActor public final class Meeting: ObservableObject {
  public enum Event: Equatable {
    case started, stopped
    /// asked: said while Pay attention was on. open: said in public mode, when the keyword counts
    case said(atMs: Double, String, asked: Bool, open: Bool)
    /// typed by the person, to the AI
    case note(String)
    /// highlighted by the person in the transcript, for the AI
    case marked(String)
    /// shown by the AI in the feed
    case reply(String)
    case itemChanged(ActionItem), itemRemoved(id: String)
    /// another meeting is open now, with its own Actions and slides
    case opened
  }
  public struct Entry { public let seq: Int; public let event: Event }
  public struct Refusal: Error { public let reason: String }

  /// the meeting's file; nil while there is nothing to keep
  @Published public private(set) var file: URL?
  public private(set) var id = Meeting.newMeetingID()
  /// it has only the name the app gave it, a date
  @Published public private(set) var unnamed = true
  @Published public private(set) var starts: Date?
  private var held: Date?
  public var name: String? { file.map(MeetingFile.name) }
  /// every meeting in the folder, for the list
  @Published public private(set) var all: [MeetingInfo] = []

  @Published public private(set) var items: [ActionItem] = []
  @Published public private(set) var listening = false
  /// the slides for the shared window
  public let deck = Deck()
  /// when the AI last asked for something, and whether it is waiting for news now
  @Published public private(set) var aiWaiting = 0
  @Published public private(set) var aiSeen: Date?

  public private(set) var entries: [Entry] = []
  /// Pay attention: what is said now is a request, without the keyword
  @Published public private(set) var attentive = false
  /// session times when Pay attention was on; a line arrives a while after it was said
  private var attention: [ClosedRange<Double>] = []
  private var attentiveFrom = 0.0
  /// Public: anyone heard can ask the AI for something with the keyword. Private: only the person can, by button, mark or note.
  /// The app opens in private and each new call goes back to it.
  @Published public private(set) var isPublic = false
  private var publicTimes: [ClosedRange<Double>] = []
  private var publicFrom = 0.0
  public var onReply: (String) -> Void = { _ in }

  /// tells this run of the app from an earlier one: a cursor from before starts over
  let epoch = String(UUID().uuidString.prefix(8))
  public private(set) var seq = 0
  private var lastStop = 0
  /// the newest event the AI has been given
  @Published public private(set) var delivered = 0
  /// items the person changed, and the event that said so; Int.max while they are still typing
  private var touched: [String: Int] = [:]
  private var typing: [String: Task<Void, Never>] = [:]
  private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
  private var waiterID = 0
  /// where meetings are kept; nil: only in memory
  let root: URL?
  /// the latest transcript's file name
  public var transcript: String? { didSet { if transcript != oldValue { save() } } }
  /// this call once it is over, as it goes to MeetKeeper
  @Published public private(set) var call: CallFile?
  public var onSaveProblem: (Error) -> Void = { _ in }
  public var onOpened: () -> Void = {}
  private var openedSeq = 0

  nonisolated static func newMeetingID() -> String { "m" + UUID().uuidString.prefix(6).lowercased() }

  /// One that isn't the open one, or a new one, for the AI to write in.
  init(root: URL?, file: URL?) {
    self.root = root; self.file = file
    deck.folder = { [unowned self] in self.file?.appending(path: "project") }
    load()
    deck.changed = { [unowned self] in save() }
  }
  /// The one the window shows: the one that was open last.
  public convenience init(root: URL? = MeetingFile.root, old: URL? = nil) {
    if let root, let old { MeetingFile.bringOver(old, transcripts: old.deletingLastPathComponent().appending(path: "Transcripts"), to: root) }
    self.init(root: root, file: root.flatMap(MeetingFile.last))
    refreshList()
  }

  private func load() {
    // clearing the last one must not be saved into this one's file
    loading = true; defer { loading = false }
    items = []; transcript = nil; call = nil; starts = nil; held = nil; unnamed = true; id = Self.newMeetingID()
    if let file, let c = try? MeetingFile.read(file) {
      id = c.id; items = c.items; starts = c.starts; held = c.held; unnamed = c.unnamed ?? false
      transcript = c.transcript
    }
    deck.load(); loadCall()
  }
  private var loading = false
  public var isEmpty: Bool { items.allSatisfy { $0.text.trimmingCharacters(in: .whitespaces).isEmpty } && transcript == nil && deck.slides.isEmpty && deck.css == SlidePage.starter }
  public func refreshList() { if let root { let l = MeetingFile.list(root); if l != all { all = l } } }

  private func add(_ e: Event) {
    seq += 1
    entries.append(Entry(seq: seq, event: e))
    // the AI's own words are no news to it
    if case .reply = e { return }
    let w = waiters; waiters = [:]
    w.values.forEach { $0.resume() }
  }
  /// Nothing is written for a meeting with nothing in it, unless it was named.
  private func save(always: Bool = false) {
    if loading || root == nil || (file == nil && isEmpty && !always) { return }
    do {
      let f = place(), new = !FileManager.default.fileExists(atPath: f.path)
      try MeetingFile.write(.init(id: id, unnamed: unnamed ? true : nil, starts: starts, held: held, items: items, transcript: transcript), to: f)
      try deck.save(title: MeetingFile.name(f))
      if new { refreshList() }
    } catch { onSaveProblem(error) }
  }
  /// the meeting's file, which gets a dated name if it had none
  @discardableResult public func place(_ now: Date = Date()) -> URL {
    if let file { return file }
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm"
    let u = MeetingFile.free("Meeting \(f.string(from: now))", in: root ?? FileManager.default.temporaryDirectory)
    file = u
    if let root, isOpen { MeetingFile.remember(u, in: root) }
    return u
  }
  /// the one the window shows, not one the AI writes in beside it
  var isOpen = true

  // MARK: one meeting and another

  /// nil: a new one. Everything is saved as it changes, so the one that was open is only put down.
  public func open(_ f: URL?) throws {
    if listening { throw Refusal(reason: "The call is still being transcribed. Stop it first.") }
    if let f, f.standardizedFileURL.path == file?.standardizedFileURL.path { return }
    if let f { do { _ = try MeetingFile.read(f) } catch { throw Refusal(reason: "That meeting couldn't be opened.") } }
    if !typing.isEmpty { typing.values.forEach { $0.cancel() }; save() }
    typing = [:]; touched = [:]; entries = []; isPublic = false; attention = []; publicTimes = []
    file = f; load()
    if let root { MeetingFile.remember(f, in: root) }
    refreshList(); add(.opened); openedSeq = seq
    onOpened()
  }
  public func rename(_ name: String) throws {
    guard let n = MeetingFile.clean(name) else { throw Refusal(reason: "A meeting needs a name.") }
    // the transcript being written is inside
    if listening { throw Refusal(reason: "The call is still being transcribed. Name it after Stop.") }
    let had = self.name, now = MeetingFile.free(n, in: file?.deletingLastPathComponent() ?? root ?? FileManager.default.temporaryDirectory, besides: file)
    if let file, file.path != now.path, FileManager.default.fileExists(atPath: file.path) {
      do { try FileManager.default.moveItem(at: file, to: now) } catch { throw Refusal(reason: "It couldn't be renamed. \(error.localizedDescription)") }
    }
    file = now; unnamed = false
    if let root, isOpen { MeetingFile.remember(now, in: root) }
    // the title goes along, unless the person gave another
    if call != nil, call!.sent == nil, call!.title == nil || call!.title == had { call!.title = n; saveCall() }
    save(always: true); refreshList()
  }
  public func plan(_ d: Date?) { starts = d; save(always: true); refreshList() }

  /// The latest transcript, to show again.
  public func lines() -> [Line] {
    if let call { return call.segments.map { Line(startMs: Double($0.start), endMs: Double($0.end), text: $0.text) } }
    // the app ended before the call did
    guard let file, let transcript, let t = try? String(contentsOf: file.appending(path: transcript), encoding: .utf8) else { return [] }
    return t.split(separator: "\n").compactMap { l in
      let p = l.dropFirst().prefix(8).split(separator: ":").compactMap { Double($0) }
      guard l.first == "[", p.count == 3, l.count > 11 else { return nil }
      let ms = (p[0] * 3600 + p[1] * 60 + p[2]) * 1000
      return Line(startMs: ms, endMs: ms, text: String(l.dropFirst(11)))
    }
  }

  // MARK: the call

  /// A new transcript. What the last one said is dropped; notes typed since, and Actions, stay: they are the prep.
  public func start() { call = nil; held = Date(); entries.removeAll { $0.seq <= lastStop }; listening = true; attention = []; attentive = false; publicTimes = []; publicFrom = 0; add(.started) }
  /// Whether it was said to the AI, with Pay attention on.
  @discardableResult public func said(_ line: Line) -> Bool {
    let asked = attention.contains { $0.lowerBound < line.endMs && $0.upperBound > line.startMs } || (attentive && line.endMs > attentiveFrom)
    // begun in private, it stays private, whenever the text comes out
    let open = publicTimes.contains { $0.contains(line.startMs) } || (isPublic && line.startMs >= publicFrom)
    add(.said(atMs: line.startMs, line.text, asked: asked, open: open))
    return asked
  }
  public func setPublic(_ on: Bool, atMs: Double) {
    if on == isPublic { return }
    isPublic = on
    if on { publicFrom = atMs } else if atMs >= publicFrom { publicTimes.append(publicFrom...atMs) }
  }
  public func setAttentive(_ on: Bool, atMs: Double) {
    if on == attentive { return }
    attentive = on
    if on { attentiveFrom = atMs } else { attention.append(attentiveFrom...max(attentiveFrom, atMs)) }
  }
  public func stop() { guard listening else { return }; listening = false; attentive = false; add(.stopped); lastStop = seq }

  private var callURL: URL? { transcript.flatMap { t in file.map { CallFile.url(transcript: t, folder: $0) } } }
  public var callFileName: String? { callURL?.lastPathComponent }
  private func loadCall() { call = callURL.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(CallFile.self, from: $0) } }
  /// Before `stop`, so the call is there when the AI hears that it ended.
  public func finish(_ lines: [Line], started: Date) {
    if lines.isEmpty { loadCall(); return }
    call = CallFile(started: started, lines: lines); if !unnamed { call!.title = name }; saveCall(); refreshList()
  }
  private func saveCall() {
    guard let call, let u = callURL else { return }
    do { try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try call.encoded().write(to: u, options: .atomic) } catch { onSaveProblem(error) }
  }
  public func setTitle(_ t: String) { if call != nil, (call!.title ?? "") != t { call!.title = t.isEmpty ? nil : t; saveCall() } }
  public func editSummary(_ t: String) {
    // a text view also reports what it was given
    if call != nil, (call!.summary ?? "") != t { call!.summary = t.isEmpty ? nil : t; call!.summaryEdited = t.isEmpty ? nil : true; saveCall() }
  }
  public func markSent(_ url: URL, id: String) { if call?.id == id { call!.sent = url.absoluteString; saveCall() } }

  // MARK: the person

  public func note(_ text: String) {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if !t.isEmpty { add(.note(t)) }
  }
  public func mark(_ text: String) { add(.marked(text)) }
  @discardableResult public func addItem(_ section: ActionItem.Section, _ text: String = "") -> String {
    let i = ActionItem(id: newID(), section: section, text: text)
    items.append(i); save()
    if !text.isEmpty { touched[i.id] = seq + 1; add(.itemChanged(i)) }
    return i.id
  }
  /// each keystroke; the AI is told once they pause
  public func edit(_ id: String, text: String) {
    guard let n = items.firstIndex(where: { $0.id == id }), items[n].text != text else { return }
    items[n].text = text; touched[id] = .max
    typing[id]?.cancel()
    typing[id] = Task { try? await Task.sleep(for: .seconds(1.5)); if !Task.isCancelled { self.settle(id) } }
  }
  private func settle(_ id: String) {
    typing[id] = nil; save()
    guard let i = items.first(where: { $0.id == id }) else { return }
    touched[id] = seq + 1; add(.itemChanged(i))
  }
  public func setDone(_ id: String, _ done: Bool) {
    guard let n = items.firstIndex(where: { $0.id == id }) else { return }
    items[n].done = done; save(); touched[id] = seq + 1; add(.itemChanged(items[n]))
  }
  public func remove(_ id: String) {
    typing.removeValue(forKey: id)?.cancel()
    items.removeAll { $0.id == id }; save(); add(.itemRemoved(id: id))
  }

  // MARK: the AI

  private func newID() -> String {
    while true { let id = String(UUID().uuidString.prefix(4)).lowercased(); if !items.contains(where: { $0.id == id }) { return id } }
  }
  /// What the AI still had to write for the last call must not land in the next one.
  func sameCall() throws {
    if delivered < openedSeq { throw Refusal(reason: "Another meeting is open in KeeperLive now. Call wait_for_updates first, or name the meeting you mean with its id.") }
  }
  func aiAdd(_ section: ActionItem.Section, _ text: String, done: Bool) throws -> ActionItem {
    try sameCall()
    let i = ActionItem(id: newID(), section: section, text: text, done: done, byAI: true)
    items.append(i); save()
    return i
  }
  func aiSummary(_ text: String) throws {
    try sameCall()
    if listening { throw Refusal(reason: "The call is still going. Write the summary after the \"stopped\" event.") }
    guard call != nil else { throw Refusal(reason: "There is no finished call to summarize.") }
    if call!.summaryEdited == true { throw Refusal(reason: "The user has edited the summary. Leave it as it is, unless they ask you in chat to replace it: then ask them to clear it first.") }
    call!.summary = String(text.prefix(MeetKeeper.maxSummary)); saveCall()
  }
  func aiReply(_ text: String) { add(.reply(text)); onReply(text) }
  private func news(_ after: Int) -> [Entry] { entries.filter { if case .reply = $0.event { false } else { $0.seq > after } } }
  private func index(_ id: String) throws -> Int {
    guard let n = items.firstIndex(where: { $0.id == id }) else { throw Refusal(reason: "There is no item \(id). The user may have removed it.") }
    // never over what the person wrote and the AI hasn't read yet
    if let t = touched[id], t > delivered { throw Refusal(reason: "The user has just changed item \(id). Call wait_for_updates to see their version first.") }
    return n
  }
  func aiUpdate(_ id: String, text: String?, done: Bool?) throws -> ActionItem {
    let n = try index(id)
    if let text { items[n].text = text }
    if let done { items[n].done = done }
    save()
    return items[n]
  }
  func aiRemove(_ id: String) throws {
    let n = try index(id)
    guard items[n].byAI, touched[id] == nil else { throw Refusal(reason: "Item \(id) is the user's, or they have edited it. Mark it done, or ask them to remove it.") }
    items.remove(at: n); save()
  }

  /// Events after `after`, at once if there are any, or else as soon as one comes. Empty after `hold`.
  func wait(after: Int, hold: Duration) async -> [Entry] {
    aiWaiting += 1; aiSeen = Date()
    defer { aiWaiting -= 1; aiSeen = Date() }
    if news(after).isEmpty {
      waiterID += 1
      let id = waiterID
      let timer = Task { try? await Task.sleep(for: hold); if !Task.isCancelled { self.waiters.removeValue(forKey: id)?.resume() } }
      await withCheckedContinuation { waiters[id] = $0 }
      timer.cancel()
      // sentences of one breath come out together: a moment lets them go in one answer
      if !news(after).isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
    }
    return news(after)
  }
  func gave(_ upTo: Int) { if upTo > delivered { delivered = upTo } }
  func sawAI() { aiSeen = Date() }
}
