// Adapted from Yogurt (https://github.com/FrigadeHQ/yogurt), Copyright (c) 2026 Frigade, MIT License: licenses/Yogurt-MIT.txt
// Its app/test/liveWords.test.ts, less Apple speech and muting.
import Testing
@testable import KeeperCore

private func timed(_ ws: [(String, Double, Double)]) -> [LiveWord] { ws.map { LiveWord(text: $0.0, startMs: $0.1, endMs: $0.2) } }
private func rough(_ a: Double, _ b: Double, _ text: String) -> [LiveWord] { LiveWords.of(Line(startMs: a, endMs: b, text: text)) }
private func said(_ ws: [LiveWord]) -> String { LiveWords.join(ws) }

@Suite struct LiveWordsTests {
  @Test func keepsTheReadingsOwnTimes() {
    let l = Line(startMs: 1000, endMs: 2200, text: "Okay, so", words: [.init(text: " Okay,", startMs: 1000, endMs: 1500), .init(text: " so", startMs: 1500, endMs: 1800)])
    let ws = LiveWords.of(l)
    #expect(said(ws) == "Okay, so"); #expect(ws.allSatisfy { !$0.rough }); #expect(ws[1].startMs == 1500)
  }
  @Test func spreadsWordsWithoutTimes() {
    let ws = rough(0, 1000, "aa bb")
    #expect(said(ws) == "aa bb"); #expect(ws.allSatisfy { $0.rough }); #expect(ws[0].endMs <= ws[1].startMs); #expect(ws[1].endMs == 1000)
    let run = LiveWords.of(Line(startMs: 0, endMs: 2000, text: "So I can", words: [.init(text: " So I can", startMs: 0, endMs: 2000)]))
    #expect(run.count == 3 && run.allSatisfy { $0.rough })
  }
  @Test func aNewReadingReplacesTheOldOneThere() {
    let before = timed([("first", 0, 500), ("chunk", 500, 1000), ("words", 1000, 1500)])
    var ws = LiveWords.replace(before, with: timed([("we", 3000, 3400), ("shud", 3400, 3900)])) { $0.startMs >= 3000 }
    #expect(said(ws) == "first chunk words we shud")
    ws = LiveWords.replace(ws, with: timed([("we", 3000, 3400), ("should", 3400, 3900), ("move", 3900, 4500)])) { $0.startMs >= 3000 }
    #expect(said(ws) == "first chunk words we should move")
  }
  @Test func aFinalTakesEveryTimedWordBeforeItsEndAndNoneAfter() {
    let ws = timed([("we", 0, 500), ("should", 500, 1000), ("move", 2500, 3000), ("it", 3000, 3500)])
    #expect(said(LiveWords.after(ws, finalUpTo: 1200, text: "We should")) == "move it")
  }
  @Test func roughWordsThatSayTheFinalsEndGoWithIt() {
    #expect(said(LiveWords.after(rough(0, 3000, "the launch plan for next week? Great"), finalUpTo: 1000, text: "Can we go over the launch plan for next week?")) == "Great")
    #expect(said(LiveWords.after(rough(0, 1000, "so I can take a little break and they will all be"), finalUpTo: 900, text: "So I can take little breaks")) == "and they will all be")
  }
  @Test func roughWordsThatNeverMatchGoByTime() {
    #expect(said(LiveWords.after(rough(0, 1800, "aa bb cc dd ee ff"), finalUpTo: 1500, text: "something else entirely")) == "dd ee ff")
  }
  @Test func aLongReadingHasItsWordsAtItsEnd() {
    let ws = rough(8700, 15_000, "She will send a draft by")
    #expect(ws[0].startMs > 12_000)
    #expect(said(LiveWords.after(ws, finalUpTo: 10_300, text: "and the email goes out on Wednesday morning.")) == "She will send a draft by")
  }
  @Test func aFinalWithNoWordsStillTakesWhatWasBeforeIt() {
    #expect(LiveWords.after(timed([("umm", 0, 500)]), finalUpTo: 1000, text: "").isEmpty)
  }
}
