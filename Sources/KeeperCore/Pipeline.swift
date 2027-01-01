// Adapted from Yogurt (https://github.com/FrigadeHQ/yogurt), Copyright (c) 2026 Frigade, MIT License: licenses/Yogurt-MIT.txt
// Its app/src/main/asr/pipeline.ts, for one track with no echo to hold lines back for.
import Foundation

/// One session's live transcription: audio in, live words and finished lines out, in order.
/// Everything runs on `queue`; the model reads on its own thread, one request at a time, finished chunks first.
public final class Pipeline {
  /// Audio waiting for the model. Past this the oldest chunks are dropped (and marked), so a stuck model can't grow memory without end.
  public static let maxQueuedMs = 3 * 60_000.0
  /// a quick reading slower than this means the machine is loaded: the next one is skipped
  static let slowPartialMs = 800.0
  /// at most one quick reading per this much audio
  static let partialGapMs = 1600.0

  public struct Delay { public var partial: Bool, ms: Double }

  public var onLine: (Line) -> Void = { _ in }
  /// what has been heard and is not in a line yet
  public var onLive: (String) -> Void = { _ in }
  public var onTrouble: (Error) -> Void = { _ in }
  /// how long after it was said each reading showed
  public private(set) var delays: [Delay] = []

  private let queue: DispatchQueue
  private let modelQueue = DispatchQueue(label: "keeperlive.model", qos: .userInitiated)
  private let reader: Reader
  private let maxQueued: Double
  private var cutter: Chunker!
  private var waiting: [Chunk] = []
  private var running = false, closed = false
  /// the end of the audio last read: a short chunk goes to the model after it
  private var tail: [Float] = []
  private var live: [LiveWord] = []
  /// the finals given out lately: a reading that starts before them must not bring their words back
  private var recent: [(endMs: Double, text: String)] = []
  private var shown = ""
  private var lastPartialMs = 0.0, lastPartialEnd = -Double.infinity
  /// the clock when session time was 0, from the newest audio
  private var zero = 0.0
  private var whenIdle: (() -> Void)?
  /// a line whose sentence isn't over: kept a moment for its other half
  private var held: Line?
  private var heldTimer: DispatchWorkItem?
  /// how long to wait for the other half once nobody is talking
  var holdMs = 2500
  /// a pause longer than this is a new thought
  static let joinGapMs = 6000.0
  static let maxHeldMs = 25_000.0

  public init(model: SpeechModel, queue: DispatchQueue, maxQueuedMs: Double = Pipeline.maxQueuedMs) {
    reader = Reader(model: model); self.queue = queue; maxQueued = maxQueuedMs
    cutter = Chunker(onChunk: { [unowned self] in self.enqueue($0) }, onPartial: { [unowned self] in self.partial($0) })
  }

  private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

  /// ms is the session time of samples[0]. Call on `queue`.
  public func push(ms: Double, _ samples: [Float]) {
    if closed { return }
    zero = Self.now() - (ms + Double(samples.count) / 16)
    cutter.push(ms: ms, samples)
  }

  /// The session is over: what is left is read, then `done`. Call on `queue`.
  public func finish(_ done: @escaping () -> Void) {
    if closed { done(); return }
    cutter.flush()
    closed = true
    whenIdle = { [unowned self] in self.live = []; self.release(); self.tell(); done() }
    pump()
  }

  /// The mic was paused: what was said up to now is read without waiting for more. Call on `queue`.
  public func pause() { if !closed { cutter.flush() } }

  private func tell() {
    let text = [held?.text ?? "", LiveWords.join(live)].filter { !$0.isEmpty }.joined(separator: " ")
    if text != shown { shown = text; onLive(text) }
  }
  private func timing(_ partial: Bool, _ endMs: Double) { delays.append(Delay(partial: partial, ms: Self.now() - (zero + endMs))) }

  /// lines (or none: nothing heard) up to endMs take the live words they stand for with them
  private func settle(_ endMs: Double, _ lines: [Line]) {
    let text = lines.map(\.text).joined(separator: " ")
    recent = (recent + [(endMs, text)]).suffix(8)
    live = LiveWords.after(live, finalUpTo: endMs, text: text)
    lines.forEach(join)
    if !lines.isEmpty { timing(false, endMs) }
    tell()
  }

  /// People pause in the middle of a sentence, and a chunk ends there. A line that doesn't end a sentence waits for the
  /// next one and goes out with it, so the file and the AI get whole sentences. On screen it shows as live words meanwhile.
  private func join(_ new: Line) {
    let whole = Reader.endsSentence(new.text) || new.text == Reader.unreadText
    guard let h = held else {
      if whole { onLine(new) } else { hold(new) }
      return
    }
    if new.text == Reader.unreadText || new.startMs - h.endMs > Self.joinGapMs || new.endMs - h.startMs > Self.maxHeldMs {
      release(); join(new); return
    }
    let both = Line(startMs: h.startMs, endMs: new.endMs, text: h.text + " " + new.text, words: h.words + new.words)
    if whole { drop(); onLine(both) } else { hold(both) }
  }
  private func hold(_ l: Line) { drop(); held = l; later() }
  private func drop() { heldTimer?.cancel(); heldTimer = nil; held = nil }
  private func release() { if let h = held { drop(); onLine(h) } }
  private func later() {
    let item = DispatchWorkItem { [weak self] in
      guard let self, self.held != nil else { return }
      // someone is talking, or their words are being read: this may be the other half
      if self.cutter.isOpen || self.running || !self.waiting.isEmpty { self.later() } else { self.release(); self.tell() }
    }
    heldTimer = item
    queue.asyncAfter(deadline: .now() + .milliseconds(holdMs), execute: item)
  }

  private func enqueue(_ c: Chunk) {
    waiting.append(c)
    while waiting.count > 1, waiting.reduce(0, { $0 + $1.endMs - $1.startMs }) > maxQueued {
      let old = waiting.removeFirst()
      settle(old.endMs, [Reader.unread(old)])
    }
    pump()
  }

  private func pump() {
    if running { return }
    guard !waiting.isEmpty else { let f = whenIdle; whenIdle = nil; f?(); return }
    let c = waiting.removeFirst(), before = tail, reader = reader
    tail = Array(c.samples.suffix(Reader.minSamples))
    running = true
    modelQueue.async {
      // a failure can be a passing one (the graphics card was busy): tried twice
      let r = Result { try reader.finalLines(c, before: before) }.flatMapError { _ in Result { try reader.finalLines(c, before: before) } }
      self.queue.async {
        self.running = false
        switch r {
        case .success(let lines): self.settle(c.endMs, lines)
        case .failure(let e): self.settle(c.endMs, [Reader.unread(c)]); self.onTrouble(e)
        }
        self.pump()
      }
    }
  }

  /// A chunk still being spoken: read it quickly, but never in the way of a finished one, and not right after a slow
  /// reading. Its words replace those of the same stretch read before.
  private func partial(_ c: Chunk) {
    if closed || running || !waiting.isEmpty { return }
    if lastPartialMs > Self.slowPartialMs { lastPartialMs = 0; return }
    if c.endMs > lastPartialEnd, c.endMs - lastPartialEnd < Self.partialGapMs { return }
    lastPartialEnd = c.endMs
    running = true
    let before = tail, reader = reader, t0 = Self.now()
    modelQueue.async {
      let lines = (try? reader.lines(c, before: before)) ?? nil
      self.queue.async {
        self.running = false
        self.lastPartialMs = Self.now() - t0
        if let lines, !self.closed {
          let words = self.recent.reduce(lines.flatMap(LiveWords.of)) { LiveWords.after($0, finalUpTo: $1.endMs, text: $1.text) }
          self.live = LiveWords.replace(self.live, with: words) { $0.mid >= c.startMs }
          self.tell()
          if !lines.isEmpty { self.timing(true, c.endMs) }
        }
        self.pump()
      }
    }
  }
}
