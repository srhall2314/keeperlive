import AppKit
import AVFoundation
@preconcurrency import KeeperCore

/// The window's state, and the one listening session at a time behind it.
@MainActor final class Session: ObservableObject {
  static let shared = Session()

  enum Phase: Equatable { case needsModel, downloading(Double), loading, ready, listening, finishing }
  enum Kind { case speech, note, ai }
  struct Paragraph: Identifiable, Equatable { let id: Int; let startMs: Double; var endMs: Double; var text: String; var kind = Kind.speech; var asked = false
    /// the event with its last words: once the AI has been given that one, it has all of this
    var seq = Int.max }
  /// a passage highlighted for the AI
  struct Mark: Equatable { let entry: Int; let range: NSRange }

  @Published private(set) var phase: Phase = .needsModel
  @Published private(set) var paragraphs: [Paragraph] = []
  @Published private(set) var marks: [Mark] = []
  /// what is selected in the transcript now
  @Published var selection: [Mark] = []
  @Published private(set) var paused = false
  @Published private(set) var live = ""
  /// the words being written now are said to the AI
  @Published private(set) var liveAsked = false
  @Published private(set) var started: Date?
  @Published private(set) var ended: Date?
  @Published private(set) var mic: String?
  @Published private(set) var level: Double = 0
  /// the mic is on but sends pure silence: muted in its own switch, or in the Mac's settings
  @Published private(set) var micSilent = false
  @Published var problem: String?
  @Published var micRefused = false
  /// the first time, before anything is heard
  @Published var askConsent = false
  /// why Claude Code can't connect, if it can't
  @Published private(set) var connectionProblem: String?

  /// shared with the AI
  let meeting = Meeting(old: ModelStore.folder.appending(path: "Actions.json"))
  private var server: LocalServer?

  var whenFinished: (() -> Void)?

  private let queue = DispatchQueue(label: "keeperlive.audio", qos: .userInitiated)
  private var model: CohereModel?
  private var pipeline: Pipeline?
  private var recorder: MicRecorder?
  private var feed: DispatchSourceTimer?
  private var awake: NSObjectProtocol?
  private var download: Task<Void, Never>?
  private var run = 0
  /// this session's lines as they were finished, for the JSON
  private var lines: [Line] = []
  private var nextID = 0
  /// for the test file, which has no mic to turn off. Used on `queue`.
  private final class Gate: @unchecked Sendable { var closed = false }
  private let gate = Gate()

  /// For testing without a mic: `--audio-file PATH` is heard in its place, from launch.
  private let testFile: URL? = {
    let a = CommandLine.arguments
    return a.firstIndex(of: "--audio-file").flatMap { a.indices.contains($0 + 1) ? URL(filePath: a[$0 + 1]) : nil }
  }()
  var isTest: Bool { testFile != nil }

  private init() {
    if ModelStore.isInstalled { load() }
    meeting.onSaveProblem = { [weak self] in self?.problem = "The meeting couldn't be saved. \($0.localizedDescription)" }
    meeting.onReply = { [weak self] in self?.show($0, .ai) }
    meeting.onOpened = { [weak self] in self?.opened() }
    opened()
    serve()
  }

  private func serve() {
    let mcp = MCPServer(meeting: meeting)
    do {
      let s = LocalServer(key: try LocalServer.prepareConfig()) { await mcp.handle($0) }
      s.start { _ in Task { @MainActor in self.connectionProblem = "Claude Code can't connect: port \(LocalServer.port) is in use. Quit any other copy of KeeperLive, then reopen this one." } }
      server = s
    } catch { connectionProblem = "Claude Code can't connect. \(error.localizedDescription)" }
  }

  /// Typed by the person: to their AI, and in the transcript on screen. Never in the saved file, which may be shared.
  func note(_ text: String) {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.isEmpty { return }
    meeting.note(t)
    show(t, .note)
  }
  /// when words last came, on the clock of `ProcessInfo.systemUptime`
  private(set) var heardAt = 0.0
  private var elapsedMs: Double { Date().timeIntervalSince(started ?? .now) * 1000 }
  private func show(_ text: String, _ kind: Kind) {
    let ms = phase == .listening ? elapsedMs : paragraphs.last?.endMs ?? 0
    paragraphs.append(Paragraph(id: newID(), startMs: ms, endMs: ms, text: text, kind: kind, seq: kind == .note ? meeting.seq : .max))
  }
  private func newID() -> Int { nextID += 1; return nextID }

  // MARK: pointing the AI at something

  func togglePublic() { meeting.setPublic(!meeting.isPublic, atMs: phase == .listening ? elapsedMs : 0) }

  func toggleAttention() {
    guard phase == .listening else { return }
    meeting.setAttentive(!meeting.attentive, atMs: elapsedMs)
    // words begun while it was on keep their color until they are final
    if meeting.attentive { liveAsked = true } else if live.isEmpty { liveAsked = false }
  }

  func markSelection() {
    let texts = selection.compactMap { m -> String? in
      guard let p = paragraphs.first(where: { $0.id == m.entry }), NSMaxRange(m.range) <= (p.text as NSString).length else { return nil }
      return (p.text as NSString).substring(with: m.range).trimmingCharacters(in: .whitespaces)
    }.filter { !$0.isEmpty }
    if texts.isEmpty { return }
    marks += selection; selection = []
    meeting.mark(texts.joined(separator: " "))
  }

  // MARK: pausing

  /// The microphone is off while paused. What was said before is still read.
  func togglePause() {
    guard phase == .listening, let p = pipeline else { return }
    paused.toggle(); level = 0; micSilent = false
    let pause = paused, r = recorder, ms = elapsedMs
    if pause { meeting.setAttentive(false, atMs: ms) }
    queue.async { [gate] in gate.closed = pause; if pause { r?.stop(); p.pause() } else { r?.start(fromMs: ms) } }
  }

  // MARK: the model

  func install() {
    problem = nil; phase = .downloading(0)
    download = Task {
      do {
        try await ModelStore.install { p in Task { @MainActor in if case .downloading = self.phase { self.phase = .downloading(p) } } }
        load()
      } catch {
        phase = .needsModel
        if !Task.isCancelled { problem = error.localizedDescription }
      }
    }
  }
  func cancelInstall() { download?.cancel() }

  private func load() {
    phase = .loading
    Task {
      let r = await Task.detached(priority: .userInitiated) { Result { let m = try CohereModel(path: ModelStore.file); m.warmUp(); return m } }.value
      switch r {
      case .success(let m): model = m; phase = .ready; if isTest { start() }
      case .failure(let e): phase = .needsModel; problem = "The speech model couldn't be opened. \(e.localizedDescription)"
      }
    }
  }

  // MARK: one meeting and another

  /// Everything is saved as it changes, so another meeting can be opened whenever no call is being heard or finished.
  var canSwitch: Bool { phase != .listening && phase != .finishing }
  func open(_ f: URL?) { attempt { try meeting.open(f) } }
  func rename(_ name: String) { attempt { try meeting.rename(name) } }
  private func attempt(_ f: () throws -> Void) { do { try f() } catch { problem = (error as? Meeting.Refusal)?.reason ?? error.localizedDescription } }
  /// the window shows the meeting that is open now, with its last transcript
  private func opened() {
    paragraphs = []; marks = []; selection = []; live = ""; started = nil; ended = nil; problem = nil
    for l in meeting.lines() { append(l, asked: false, seq: .max) }
  }

  // MARK: listening

  func start() {
    guard phase == .ready else { return }
    problem = nil; micRefused = false
    if isTest { begin(); return }
    Task {
      guard await AVCaptureDevice.requestAccess(for: .audio) else { micRefused = true; return }
      if phase == .ready { begin() }
    }
  }

  /// From the offer. The meeting that is open gets the call, unless it has had one: then a new meeting does.
  func startCall() {
    guard phase == .ready else { return }
    if meeting.transcript != nil { open(nil) }
    start()
  }

  private func begin() {
    guard let model else { return }
    run += 1
    let run = run, now = Date(), out = TranscriptFile(started: now, folder: meeting.place(now))
    // notes typed since the last transcript are prep for this one
    paragraphs = Array(paragraphs.suffix(while: { $0.kind == .note })); marks = []; selection = []; paused = false
    meeting.start(); lines = []; liveAsked = false
    live = ""; mic = nil; micSilent = false; heardAt = ProcessInfo.processInfo.systemUptime; started = now; ended = nil; phase = .listening
    awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Transcribing")

    let p = Pipeline(model: model, queue: queue)
    /// to the window, unless another session has begun since
    func show(_ f: @escaping @MainActor (Session) -> Void) { DispatchQueue.main.async { if self.run == run { f(self) } } }
    p.onLine = { line in
      do { try out.add(line) } catch { show { $0.problem = "The transcript couldn't be saved. \(error.localizedDescription)" } }
      let name = out.url?.lastPathComponent
      show { $0.add(line); $0.meeting.transcript = name }
    }
    p.onLive = { text in show { $0.live = text; if !text.isEmpty { $0.heardAt = ProcessInfo.processInfo.systemUptime } } }
    p.onTrouble = { _ in show { $0.problem = "Part of the audio couldn't be transcribed. It's marked in the transcript." } }
    pipeline = p

    var quietMs = 0.0, wasQuiet = false
    let hear: (Double, [Float]) -> Void = { ms, samples in
      p.push(ms: ms, samples)
      let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
      quietMs = peak == 0 ? quietMs + Double(samples.count) / 16 : 0
      let quiet = quietMs >= 5000, db = 20 * log10(Double(max(peak, 1e-5)))
      show { $0.level = max(0, min(1, (db + 60) / 60)) }
      if quiet != wasQuiet { wasQuiet = quiet; show { $0.micSilent = quiet } }
    }

    if let testFile {
      guard let audio = try? AudioFile.read(testFile) else { problem = "That audio file couldn't be read."; stop(); return }
      mic = "Test file"
      let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
      var i = 0
      t.schedule(deadline: .now() + 0.1, repeating: 0.1)
      t.setEventHandler { [gate] in
        if i >= audio.count { t.cancel(); show { $0.stop() }; return }
        if !gate.closed { hear(Double(i) / 16, Array(audio[i..<min(audio.count, i + 1600)])) }
        i += 1600
      }
      feed = t; t.resume()
      return
    }
    let r = MicRecorder(queue: queue)
    r.onAudio = hear
    r.onMic = { name in show { $0.mic = name; if name == nil { $0.level = 0 } } }
    recorder = r
    queue.async { r.start() }
  }

  func stop() {
    guard phase == .listening, let p = pipeline else { return }
    meeting.setAttentive(false, atMs: elapsedMs)
    phase = .finishing; paused = false; ended = Date(); level = 0; micSilent = false
    let r = recorder
    feed?.cancel(); feed = nil; recorder = nil
    queue.async { [gate] in gate.closed = false; r?.stop(); p.finish { DispatchQueue.main.async { self.finished() } } }
  }

  private func finished() {
    meeting.finish(lines, started: started ?? .now); meeting.stop()
    pipeline = nil; live = ""; phase = .ready
    if let awake { ProcessInfo.processInfo.endActivity(awake) }
    awake = nil
    whenFinished?(); whenFinished = nil
  }

  /// Sentences close together read as one paragraph; the file keeps a line for each.
  private func add(_ line: Line) {
    lines.append(line); heardAt = ProcessInfo.processInfo.systemUptime
    let asked = meeting.said(line)
    liveAsked = meeting.attentive
    append(line, asked: asked, seq: meeting.seq)
  }
  private func append(_ line: Line, asked: Bool, seq: Int) {
    if let last = paragraphs.last, last.kind == .speech, last.asked == asked, line.startMs - last.endMs < 1500, line.startMs - last.startMs < 30_000 {
      // the model ended a sentence at a pause, and the speaker went on
      if last.text.hasSuffix("."), line.text.first?.isLowercase == true { paragraphs[paragraphs.count - 1].text.removeLast() }
      paragraphs[paragraphs.count - 1].text += " " + line.text
      paragraphs[paragraphs.count - 1].endMs = line.endMs; paragraphs[paragraphs.count - 1].seq = seq
    } else { paragraphs.append(Paragraph(id: newID(), startMs: line.startMs, endMs: line.endMs, text: line.text, asked: asked, seq: seq)) }
  }

  func copy() {
    let text = paragraphs.filter { $0.kind == .speech }.map { "[\(TranscriptFile.stamp($0.startMs))] \($0.text)" }.joined(separator: "\n")
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
  func export() {
    guard let call = meeting.call else { return }
    let p = NSSavePanel(); p.allowedContentTypes = [.json]; p.nameFieldStringValue = (meeting.name ?? "Transcript") + ".json"
    if p.runModal() == .OK, let u = p.url { attempt { try call.encoded().write(to: u, options: .atomic) } }
  }
  func reveal() { if let file = meeting.file { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
  func openMicSettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!) }
}

private extension Array {
  func suffix(while ok: (Element) -> Bool) -> ArraySlice<Element> { self[((lastIndex { !ok($0) } ?? -1) + 1)...] }
}
