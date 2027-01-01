// Adapted from Yogurt (https://github.com/FrigadeHQ/yogurt), Copyright (c) 2026 Frigade, MIT License: licenses/Yogurt-MIT.txt
// Its app/src/shared/liveWords.ts.
import Foundation

/// A word heard but not in a final line yet. Quick readings arrive over and over for the same stretch, and finals land
/// for stretches that don't line up with them. With every word on time, a new reading replaces exactly the words it
/// reads again, and a final takes away exactly the words it stands for: nothing shows twice, nothing heard vanishes.
public struct LiveWord: Equatable {
  var text: String, startMs: Double, endMs: Double
  /// its time is a guess, spread over a reading that gave no time per word
  var rough = false
  var mid: Double { (startMs + endMs) / 2 }
}

enum LiveWords {
  /// about how long a word takes to say (some 180 words a minute)
  static let wordMs = 330.0
  /// a guessed time can be this far off before a rough word is taken to be before the final
  static let roughSlackMs = 500.0

  private static func spread(_ text: String, _ from: Double, _ endMs: Double) -> [LiveWord] {
    let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
    let total = Double(max(1, parts.reduce(0) { $0 + $1.count }))
    let startMs = max(from, endMs - Double(parts.count) * wordMs)
    var at = startMs
    return parts.enumerated().map { i, p in
      let end = i == parts.count - 1 ? endMs : at + (endMs - startMs) * Double(p.count) / total
      defer { at = end }
      return LiveWord(text: p, startMs: at.rounded(), endMs: end.rounded(), rough: true)
    }
  }

  /// a line's words: its own times where it has them, else spread over the line
  static func of(_ line: Line) -> [LiveWord] {
    if line.words.isEmpty { return spread(line.text, line.startMs, line.endMs) }
    return line.words.flatMap { w -> [LiveWord] in
      let text = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
      if text.isEmpty { return [] }
      // one time for several words
      if text.contains(where: \.isWhitespace) { return spread(text, w.startMs, w.endMs) }
      return [LiveWord(text: text, startMs: w.startMs, endMs: w.endMs)]
    }
  }

  static func join(_ ws: [LiveWord]) -> String { ws.map(\.text).joined(separator: " ") }

  private static func inOrder(_ ws: [LiveWord]) -> [LiveWord] {
    ws.enumerated().sorted { ($0.element.startMs, $0.offset) < ($1.element.startMs, $1.offset) }.map(\.element)
  }

  /// the words `drop` says a new reading reads again go, its words come in; kept in time order
  static func replace(_ cur: [LiveWord], with incoming: [LiveWord], drop: (LiveWord) -> Bool) -> [LiveWord] { inOrder(cur.filter { !drop($0) } + incoming) }

  private static func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" } }
  private static func same(_ a: String, _ b: String) -> Bool { a == b || (min(a.count, b.count) >= 4 && (a.hasPrefix(b) || b.hasPrefix(a))) }

  /// How many of the first rough words say the end of the final's text (words may differ a little between two readings):
  /// a word-level edit distance where the final may start anywhere. The longest stretch that matches well wins.
  private static func covered(_ rough: [LiveWord], _ finalText: String) -> Int {
    let f = finalText.split(whereSeparator: \.isWhitespace).map { norm(String($0)) }.filter { !$0.isEmpty }.suffix(40).map { $0 }
    let r = rough.prefix(60).map { norm($0.text) }
    if f.isEmpty || r.isEmpty { return 0 }
    var prev = [Int](repeating: 0, count: f.count + 1), best = 0, bestScore = 0
    for i in 1...r.count {
      var row = [i]
      for j in 1...f.count { row.append(min(prev[j] + 1, row[j - 1] + 1, prev[j - 1] + (same(r[i - 1], f[j - 1]) ? 0 : 1))) }
      let dist = row[f.count], score = i - 2 * dist
      if dist <= i / 4, i >= 2 || f.count == 1, score > bestScore { best = i; bestScore = score }
      prev = row
    }
    return best
  }

  /// What is left once a final up to `endMs` is shown: every word said before it goes. Timed words go by time; rough
  /// words go as far as they say the final's last words, or by their guessed time when they say nothing like it.
  static func after(_ ws: [LiveWord], finalUpTo endMs: Double, text: String) -> [LiveWord] {
    let exact = ws.filter { !$0.rough && $0.mid >= endMs }, rough = ws.filter(\.rough)
    let byText = covered(rough, text)
    let byTime = rough.filter { $0.mid < endMs - roughSlackMs }.count
    return inOrder(exact + rough.dropFirst(byText > 0 ? byText : byTime))
  }
}
