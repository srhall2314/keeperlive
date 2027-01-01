// Adapted from Yogurt (https://github.com/FrigadeHQ/yogurt), Copyright (c) 2026 Frigade, MIT License: licenses/Yogurt-MIT.txt
// Its app/src/main/asr/transcribe.ts (the Cohere reader and linesOf) and parakeet.ts (lines from words), for languages with spaces.
import Foundation

/// A finished line of the transcript, on session time.
public struct Line: Equatable {
  public struct Word: Equatable { public var text: String, startMs: Double, endMs: Double }
  public var startMs: Double, endMs: Double, text: String
  public var words: [Word] = []
}

/// What the model says about one piece of audio. Times are seconds into that audio.
public struct Reading {
  public struct Word { public var text: String, start: Double, end: Double; public init(text: String, start: Double, end: Double) { self.text = text; self.start = start; self.end = end } }
  public var text: String, words: [Word]
  /// it ran into its token cap, or began repeating itself: the model was looping
  public var looped: Bool
  public init(text: String, words: [Word] = [], looped: Bool = false) { self.text = text; self.words = words; self.looped = looped }
}

public protocol SpeechModel: AnyObject {
  /// samples: 16 kHz mono. Called from one thread at a time.
  func read(_ samples: [Float], maxTokens: Int) throws -> Reading
}

/// Sends chunks to the Cohere model the way it reads them best, and makes lines of its words.
struct Reader {
  /// Cohere misreads clips under 4 s: a shorter chunk is sent with the audio before it
  static let minSamples = 4 * 16000
  static let minClearMs = 300
  let model: SpeechModel

  /// Cohere has no repeat guard, so its tokens are capped by the audio's length (the 6 of its prompt, and 12 a second:
  /// fast speech is about 4 words a second). A reading that hits the cap is taken for a loop.
  static func maxTokens(seconds: Double) -> Int { min(512, 6 + Int((seconds * 12).rounded(.up))) }

  /// A chunk under 4 s with the end of the audio before it in front (silence where there is none), and how many seconds
  /// were put in front: the words there are not the chunk's.
  static func leadIn(_ samples: [Float], before: [Float]) -> (samples: [Float], leadS: Double) {
    if samples.count >= minSamples { return (samples, 0) }
    let lead = minSamples - samples.count, from = before.suffix(lead)
    return ([Float](repeating: 0, count: lead - from.count) + from + samples, Double(lead) / 16000)
  }

  /// Exact zeros as a faint hiss, about -70 dBFS: on digital silence Cohere makes up looping text, while on hiss it
  /// writes nothing. Seeded, so the same chunk reads the same.
  static func unzeroed(_ samples: [Float]) -> [Float] {
    var out = samples, seed = 1
    for i in out.indices where out[i] == 0 {
      seed = (seed * 16807) % 2147483647
      out[i] = (seed & 1 == 1 ? 1 : -1) * (0.00015 + Float(seed % 1000) * 0.0000003)
    }
    return out
  }

  private static let sentenceEnd = try! NSRegularExpression(pattern: #"[.?!…]["'”’)\]]*$"#)
  static func endsSentence(_ w: String) -> Bool { sentenceEnd.firstMatch(in: w, range: NSRange(w.startIndex..., in: w)) != nil }

  /// The chunk as lines, one per sentence, less what was never said. nil: the model looped.
  func lines(_ c: Chunk, before: [Float]) throws -> [Line]? {
    let (led, leadS) = Self.leadIn(c.samples, before: before)
    let samples = Self.unzeroed(led), seconds = Double(samples.count) / 16000
    let r = try model.read(samples, maxTokens: Self.maxTokens(seconds: seconds))
    if r.looped { return nil }
    let text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
    // no word times (their alignment failed): the whole text over the chunk
    let words = !r.words.isEmpty ? r.words : text.isEmpty ? [] : [.init(text: text, start: leadS, end: seconds)]
    func at(_ s: Double) -> Double { (c.startMs + max(0, s - leadS) * 1000).rounded() }
    var lines: [Line] = [], open = false
    for w in words where (w.start + w.end) / 2 >= leadS {
      let said = w.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      if said.isEmpty || (said.hasPrefix("<") && said.hasSuffix(">")) { continue }
      let word = Line.Word(text: said, startMs: at(w.start), endMs: at(w.end))
      if open {
        lines[lines.count - 1].text += " " + said
        lines[lines.count - 1].endMs = max(lines[lines.count - 1].endMs, word.endMs)
        lines[lines.count - 1].words.append(word)
      } else { lines.append(Line(startMs: word.startMs, endMs: word.endMs, text: said, words: [word])) }
      open = !Self.endsSentence(said)
    }
    let faint = c.clearMs < Self.minClearMs
    return lines.filter { !MadeUp.isNoiseTag($0.text) && !MadeUp.isSubtitleCredit($0.text) && !(faint && MadeUp.isSilenceGuess($0.text)) }
  }

  /// A finished chunk's lines. Yogurt gives a chunk the model looped on to its next model; there is only one here, so
  /// the chunk is read again as two halves, cut at the quietest moment near its middle. What still can't be read is
  /// marked, so the transcript never hides a hole.
  func finalLines(_ c: Chunk, before: [Float]) throws -> [Line] {
    if let ls = try lines(c, before: before) { return ls }
    let win = Chunker.win, n = c.samples.count / win
    guard n >= 20 else { return [Self.unread(c)] }
    let cut = ((n / 3)..<(2 * n / 3)).min { Chunker.rms(c.samples[($0 * win)..<(($0 + 1) * win)]) < Chunker.rms(c.samples[($1 * win)..<(($1 + 1) * win)]) }! * win
    let share = { (part: Int) in c.clearMs * part / c.samples.count }
    let a = Chunk(startMs: c.startMs, samples: Array(c.samples[..<cut]), clearMs: share(cut))
    let b = Chunk(startMs: c.startMs + Double(cut) / 16, samples: Array(c.samples[cut...]), clearMs: share(c.samples.count - cut))
    return try (lines(a, before: before) ?? [Self.unread(a)]) + (lines(b, before: a.samples) ?? [Self.unread(b)])
  }
  static func unread(_ c: Chunk) -> Line { Line(startMs: c.startMs, endMs: c.endMs, text: unreadText) }
  static let unreadText = "[not transcribed]"
}
