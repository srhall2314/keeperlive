// Adapted from Yogurt (https://github.com/FrigadeHQ/yogurt), Copyright (c) 2026 Frigade, MIT License: licenses/Yogurt-MIT.txt
// The Cohere cases of its app/test/transcribeCohere.test.ts, with our own for one model alone and for the pipeline.
import Testing
import Foundation
@testable import KeeperCore

/// stands in for the model: remembers what it was given, answers what `reply` says
final class Stub: SpeechModel, @unchecked Sendable {
  var seen: [(samples: [Float], maxTokens: Int)] = []
  let reply: (Int, [Float]) throws -> Reading
  init(_ reply: @escaping (Int, [Float]) throws -> Reading) { self.reply = reply }
  func read(_ samples: [Float], maxTokens: Int) throws -> Reading { seen.append((samples, maxTokens)); return try reply(seen.count - 1, samples) }
}
/// a third of a second a word, from `at`
func says(_ text: String, at: Double = 0) -> Reading {
  Reading(text: text, words: text.split(separator: " ").enumerated().map { .init(text: String($1), start: at + Double($0) * 0.33, end: at + Double($0) * 0.33 + 0.3) })
}
func chunk(_ startMs: Double, _ sec: Double = 10, clearMs: Int = 5000) -> Chunk { Chunk(startMs: startMs, samples: [Float](repeating: 0.1, count: Int(sec * 16000)), clearMs: clearMs) }

@Suite struct ReaderTests {
  @Test func capsTokensByTheLengthOfTheAudio() throws {
    let m = Stub { _, _ in says("Hello everyone.") }
    let r = try Reader(model: m).lines(chunk(60_000), before: [])
    #expect(m.seen[0].maxTokens == Reader.maxTokens(seconds: 10))
    #expect(Reader.maxTokens(seconds: 10) == 126)
    #expect(Reader.maxTokens(seconds: 600) == 512)
    #expect(r?.map(\.text) == ["Hello everyone."]); #expect(r?[0].startMs == 60_000)
    #expect(r?[0].words.map(\.text) == ["Hello", "everyone."])
  }
  @Test func aLineEndsWhereASentenceDoes() throws {
    let r = try Reader(model: Stub { _, _ in says("Shall we? Yes, let's. Good") }).lines(chunk(0), before: [])
    #expect(r?.map(\.text) == ["Shall we?", "Yes, let's.", "Good"])
  }
  @Test func neverGivesTheModelDigitalSilence() throws {
    let s = [Float](repeating: 0, count: 16000) + [Float](repeating: 0.25, count: 16000), u = Reader.unzeroed(s)
    #expect(u[..<16000].allSatisfy { $0 != 0 && abs($0) < 0.001 }); #expect(u[16000...].allSatisfy { $0 == 0.25 })
    let m = Stub { _, _ in Reading(text: "") }
    _ = try Reader(model: m).lines(Chunk(startMs: 0, samples: [Float](repeating: 0, count: 24000), clearMs: 0), before: [])
    #expect(!m.seen[0].samples.contains(0))
  }
  @Test func aShortChunkGetsTheAudioBeforeItAndKeepsOnlyItsOwnWords() throws {
    let m = Stub { _, _ in Reading(text: "before fine.", words: [.init(text: "before", start: 1.0, end: 1.6), .init(text: "fine.", start: 2.7, end: 3.2)]) }
    let r = try Reader(model: m).lines(chunk(30_000, 1.5), before: [Float](repeating: 0.1, count: 160_000))
    #expect(m.seen[0].samples.count == 64_000)
    #expect(r?.map(\.text) == ["fine."]); #expect(r?[0].startMs == 30_200); #expect(r?[0].endMs == 30_700)
  }
  @Test func leadInIsSilenceWhereThereIsNothingBefore() {
    let m = Reader.leadIn([Float](repeating: 0.5, count: 16000), before: [])
    #expect(m.samples.count == 64_000); #expect(m.leadS == 3); #expect(m.samples[0] == 0); #expect(m.samples.last == 0.5)
    #expect(Reader.leadIn([Float](repeating: 0, count: 80_000), before: [1]).leadS == 0)
  }
  @Test func dropsAStockLineOnlyOverAFaintSound() throws {
    let m = Stub { _, _ in says("Thank you.") }
    #expect(try Reader(model: m).lines(chunk(0, 5, clearMs: 200), before: [])?.isEmpty == true)
    #expect(try Reader(model: m).lines(chunk(0, 5, clearMs: 400), before: [])?.count == 1)
  }
  @Test func aLoopIsReadAgainInTwoHalves() throws {
    let m = Stub { n, _ in n == 0 ? Reading(text: "", looped: true) : says(n == 1 ? "First half." : "Second half.", at: 1) }
    let r = try Reader(model: m).finalLines(chunk(1000), before: [])
    #expect(r.map(\.text) == ["First half.", "Second half."])
    #expect(r[1].startMs > r[0].startMs)
  }
  @Test func whatCannotBeReadIsMarked() throws {
    let r = try Reader(model: Stub { _, _ in Reading(text: "", looped: true) }).finalLines(chunk(0), before: [])
    #expect(r.map(\.text) == ["[not transcribed]", "[not transcribed]"])
  }
}

@Suite struct PipelineTests {
  struct Broken: Error {}
  /// runs audio through a pipeline and waits for its end
  func run(_ m: SpeechModel, _ audio: [Float], maxQueuedMs: Double = Pipeline.maxQueuedMs) async -> (lines: [Line], live: [String], troubles: Int) {
    let q = DispatchQueue(label: "test")
    let p = Pipeline(model: m, queue: q, maxQueuedMs: maxQueuedMs)
    nonisolated(unsafe) var lines: [Line] = [], live: [String] = [], troubles = 0
    p.onLine = { lines.append($0) }; p.onLive = { live.append($0) }; p.onTrouble = { _ in troubles += 1 }
    await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
      q.async {
        for i in stride(from: 0, to: audio.count, by: 1600) { p.push(ms: Double(i) / 16, Array(audio[i..<min(audio.count, i + 1600)])) }
        p.finish { k.resume() }
      }
    }
    return (lines, live, troubles)
  }
  @Test func linesComeOutInOrderAndLiveWordsEndEmpty() async {
    let r = await run(Stub { n, _ in says("Line \(n).", at: 3.2) }, tone(5) + quiet(1.5) + tone(5) + quiet(1.5) + tone(5))
    #expect(r.lines.count == 3)
    #expect(r.lines.map(\.startMs) == r.lines.map(\.startMs).sorted())
    #expect(r.live.last ?? "" == "")
  }
  @Test func aSentenceWithAPauseInItIsOneLine() async {
    let said = ["We want to follow up on the", "proposal by Thursday.", "Good."]
    // told apart by length: 5, 6 and 7 s are the finished chunks, anything else is a draft
    let m = Stub { _, s in let sec = s.count / 16000; return says((5...7).contains(sec) ? said[sec - 5] : "draft") }
    let r = await run(m, tone(5) + quiet(1.5) + tone(6) + quiet(1.5) + tone(7))
    #expect(r.lines.map(\.text) == ["We want to follow up on the proposal by Thursday.", "Good."])
    #expect(r.live.contains { $0.hasPrefix("We want to follow up on the") })
  }
  @Test func anUnfinishedLastSentenceStillComesOut() async {
    let r = await run(Stub { _, _ in says("And then we") }, tone(5))
    #expect(r.lines.map(\.text) == ["And then we"])
  }
  @Test func aLongPauseIsANewThought() async {
    let r = await run(Stub { _, _ in says("And then we") }, tone(5) + quiet(9) + tone(5))
    #expect(r.lines.count == 2)
  }
  @Test func aPassingFailureIsReadAgain() async {
    let r = await run(Stub { n, _ in if n == 0 { throw Broken() }; return says("Here.") }, tone(5))
    #expect(r.lines.map(\.text) == ["Here."]); #expect(r.troubles == 0)
  }
  @Test func aLastingFailureIsMarkedAndTold() async {
    let r = await run(Stub { _, _ in throw Broken() }, tone(5))
    #expect(r.lines.map(\.text) == ["[not transcribed]"]); #expect(r.troubles == 1)
  }
  @Test func whatIsDroppedWhenTheModelFallsBehindIsMarked() async {
    let r = await run(Stub { _, _ in says("Read.") }, (0..<6).flatMap { _ in tone(5) + quiet(1.5) }, maxQueuedMs: 12_000)
    #expect(r.lines.count == 6)
    #expect(r.lines.contains { $0.text == "[not transcribed]" })
  }
}
