// Adapted from Yogurt (https://github.com/FrigadeHQ/yogurt), Copyright (c) 2026 Frigade, MIT License: licenses/Yogurt-MIT.txt
// Its app/src/main/asr/chunker.ts, for one track.
import Foundation

/// A piece of speech for the model.
public struct Chunk {
  /// time in the session of the first sample
  public var startMs: Double
  /// 16 kHz mono
  public var samples: [Float]
  /// how much of it is clearly speech (well over the room's noise): under 300 ms is a faint sound, not someone talking
  public var clearMs: Int
  public var endMs: Double { startMs + Double(samples.count) / 16 }
  public init(startMs: Double, samples: [Float], clearMs: Int) { self.startMs = startMs; self.samples = samples; self.clearMs = clearMs }
}

/// Cuts the mic's audio into pieces of speech.
/// A chunk ends at 1 s of silence, or at 15 s, cut at the quietest 100 ms in its last 2 s.
/// While someone keeps talking, the open chunk so far goes out as a partial every 0.8 s (shown at once, never saved).
public final class Chunker {
  static let rate = 16000
  static let win = rate / 10 // 100 ms
  static let silenceWins = 10
  /// a little quiet at the end so the last word isn't clipped
  static let keepSilenceWins = 2
  static let maxWins = 150
  static let searchWins = 20
  static let minVoicedWins = 3
  // The noise floor is the quietest tenth of the last minute. Speech is a window louder than 1.5x that, kept between
  // -56 dB and -34 dB, so a quiet headset and a noisy room both work: a ratio, not a level. Voices across a table, or
  // from the speakers, sit only a little over the room.
  static let floorShare = 0.1
  static let speechFactor: Float = 1.5
  // Clearly speech: 3x a level of 3x the noise floor (that level kept within the same limits).
  static let loudFactor: Float = 3
  static let clearFactor: Float = 3
  static let minThreshold: Float = 0.0015
  static let maxThreshold: Float = 0.02
  static let startThreshold: Float = 0.004
  static let historyWins = 600
  static let warmupWins = 20
  /// a jump in time bigger than this is a restart, not the next frame
  static let gapMs = 200.0
  static let partialEveryWins = 8
  static let partialMinVoicedWins = 8

  private struct Win { var samples: ArraySlice<Float>; var rms: Float; var voiced: Bool; var clear: Bool }

  private let onChunk: (Chunk) -> Void
  private let onPartial: ((Chunk) -> Void)?
  /// time where the next frame should start, or nil before the first
  private var next: Double?
  /// samples not yet a whole window
  private var rest: [Float] = []
  /// the chunk being collected: its start and its windows
  private var open: (startMs: Double, wins: [Win])?
  /// time of the window being filled
  private var winStart = 0.0
  /// loudness of the last minute of windows
  private var history: [Float] = []

  public init(onChunk: @escaping (Chunk) -> Void, onPartial: ((Chunk) -> Void)? = nil) { self.onChunk = onChunk; self.onPartial = onPartial }

  static func rms(_ xs: ArraySlice<Float>) -> Float {
    var s: Double = 0
    for x in xs { s += Double(x) * Double(x) }
    return Float((s / Double(max(1, xs.count))).squareRoot())
  }

  /// how loud speech may be (voiced) and clearly is (clear), judged against what the room sounds like when nobody talks
  private func thresholds(_ rms: Float) -> (voiced: Float, clear: Float) {
    history.append(rms)
    if history.count > Self.historyWins { history.removeFirst() }
    if history.count < Self.warmupWins { return (Self.startThreshold, Self.startThreshold * Self.clearFactor) }
    let floor = history.sorted()[Int(Double(history.count) * Self.floorShare)]
    func level(_ factor: Float) -> Float { min(Self.maxThreshold, max(Self.minThreshold, floor * factor)) }
    return (level(Self.speechFactor), level(Self.loudFactor) * Self.clearFactor)
  }

  private func chunk(_ startMs: Double, _ wins: ArraySlice<Win>) -> Chunk {
    var samples: [Float] = []
    samples.reserveCapacity(wins.count * Self.win)
    for w in wins { samples.append(contentsOf: w.samples) }
    return Chunk(startMs: startMs, samples: samples, clearMs: wins.lazy.filter(\.clear).count * 100)
  }

  private func emit(_ startMs: Double, _ wins: ArraySlice<Win>) {
    if wins.lazy.filter(\.voiced).count < Self.minVoicedWins { return }
    onChunk(chunk(startMs, wins))
  }

  /// a chunk ended: trailing quiet beyond a little is cut off
  private func close() {
    guard let o = open else { return }
    open = nil
    let end = (o.wins.lastIndex(where: \.voiced) ?? -1) + 1
    emit(o.startMs, o.wins[0..<min(o.wins.count, end + Self.keepSilenceWins)])
  }

  private func add(_ w: Win) {
    defer { winStart += 100 }
    guard open != nil else {
      if w.voiced { open = (winStart, [w]) }
      return
    }
    open!.wins.append(w)
    let n = open!.wins.count
    let quiet = n - 1 - (open!.wins.lastIndex(where: \.voiced) ?? -1)
    if quiet >= Self.silenceWins { return close() }
    if let onPartial, w.voiced, n % Self.partialEveryWins == 0, open!.wins.lazy.filter(\.voiced).count >= Self.partialMinVoicedWins {
      onPartial(chunk(open!.startMs, open!.wins[...]))
    }
    if n >= Self.maxWins {
      // the quietest of the last 2 s; the first of equals, so a flat run cuts as early as it may
      let wins = open!.wins, startMs = open!.startMs
      var cut = n - Self.searchWins
      for i in cut..<n where wins[i].rms < wins[cut].rms { cut = i }
      let tail = Array(wins[(cut + 1)...])
      open = tail.isEmpty ? nil : (startMs + Double(cut + 1) * 100, tail)
      emit(startMs, wins[...cut])
    }
  }

  /// ms is the session time of samples[0]; frames may be any size
  public func push(ms: Double, _ samples: [Float]) {
    guard !samples.isEmpty else { return }
    if let next, abs(ms - next) > Self.gapMs { flush() }
    if next == nil { winStart = ms; rest = [] }
    next = ms + Double(samples.count) / 16
    let buf = rest.isEmpty ? samples : rest + samples
    var i = 0
    while i + Self.win <= buf.count {
      let w = buf[i..<(i + Self.win)], rms = Self.rms(w), t = thresholds(rms)
      add(Win(samples: w, rms: rms, voiced: rms >= t.voiced, clear: rms >= t.clear))
      i += Self.win
    }
    rest = Array(buf[i...])
  }

  /// the session ended, or its audio jumped: whatever is being collected goes out
  public func flush() { close(); rest = []; next = nil }

  /// someone is mid-sentence: a chunk is being collected
  public var isOpen: Bool { open != nil }
}
