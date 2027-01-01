// Adapted from Yogurt (https://github.com/FrigadeHQ/yogurt), Copyright (c) 2026 Frigade, MIT License: licenses/Yogurt-MIT.txt
// Its app/test/chunker.test.ts, less what is about two tracks and muting.
import Testing
import Foundation
@testable import KeeperCore

let rate = 16000
func wave(_ sec: Double, _ f: (Int) -> Double) -> [Float] { (0..<Int((sec * Double(rate)).rounded())).map { Float(f($0)) } }
func tone(_ sec: Double, _ amp: Double = 0.3) -> [Float] { wave(sec) { amp * sin(Double($0) / 10) } }
func quiet(_ sec: Double) -> [Float] { wave(sec) { _ in 0 } }
/// feeds samples the way the mic does: 100 ms frames on session time
func feed(_ c: Chunker, _ all: [Float], from startMs: Double = 0, step: Int = rate / 10) {
  for i in stride(from: 0, to: all.count, by: step) { c.push(ms: startMs + Double(i) / 16, Array(all[i..<min(all.count, i + step)])) }
}
func run(_ all: [Float]) -> [Chunk] {
  var out: [Chunk] = []
  let c = Chunker(onChunk: { out.append($0) })
  feed(c, all); c.flush()
  return out
}
func secs(_ c: Chunk) -> Double { Double(c.samples.count) / Double(rate) }

@Suite struct ChunkerTests {
  @Test func twoStretchesOfToneMakeTwoChunksAtTheRightTimes() {
    let out = run(tone(3) + quiet(1) + tone(2))
    #expect(out.map(\.startMs) == [0, 4000])
    #expect(secs(out[0]) >= 3 && secs(out[0]) < 3.5)
    #expect(secs(out[1]) >= 2)
  }
  @Test func dropsLeadingSilence() { #expect(run(quiet(2) + tone(1.5)).map(\.startMs) == [2000]) }
  @Test func doesNotSplitOnAShortPause() { #expect(run(tone(2) + quiet(0.4) + tone(2)).count == 1) }
  @Test func nonstopToneIsCoveredByChunksOf15sOrLess() {
    let out = run(tone(40))
    #expect(out.count >= 3)
    #expect(out.allSatisfy { secs($0) <= 15 })
    #expect(out.reduce(0) { $0 + $1.samples.count } == 40 * rate)
    for i in 1..<out.count { #expect(out[i].startMs == out[i - 1].startMs + secs(out[i - 1]) * 1000) }
  }
  @Test func cutsALongRunAtItsQuietest100msInTheLast2s() {
    var all = tone(20)
    for i in Int(13.4 * 16000)..<Int(13.5 * 16000) { all[i] = 0.01 }
    let out = run(all)
    #expect(out[0].startMs == 0)
    #expect(abs(secs(out[0]) - 13.5) < 0.05)
  }
  @Test func ignoresAClick() { #expect(run(quiet(1) + tone(0.1) + quiet(2)).isEmpty) }
  @Test func startsFreshAfterAJumpInTime() {
    var out: [Chunk] = []
    let c = Chunker(onChunk: { out.append($0) })
    feed(c, tone(2)); feed(c, tone(2), from: 10_000); c.flush()
    #expect(out.map(\.startMs) == [0, 10_000])
  }
  @Test func hearsQuietSpeechAndIgnoresSteadyNoise() {
    #expect(run(quiet(3) + tone(2, 0.007) + quiet(2) + tone(2, 0.007)).count == 2)
    let hiss = { (s: Double) in wave(s) { 0.02 * sin(Double($0) * 1.7) } }
    let talk = { (s: Double) in wave(s) { 0.02 * sin(Double($0) * 1.7) + 0.08 * sin(Double($0) / 10) } }
    // (the first 2 s are the learning period, when any hiss louder than a quiet room still counts)
    #expect(run(hiss(5) + talk(2) + hiss(3)).filter { $0.startMs >= 2000 }.map(\.startMs) == [5000])
  }
  @Test func hearsThePeopleAcrossTheTable() {
    // the case that matters most here: voices only a little over the room, as from a speaker
    let room = { (s: Double) in wave(s) { 0.003 * 2.0.squareRoot() * sin(Double($0) * 1.3) } }
    let far = { (s: Double) in tone(s, 0.007 * 2.0.squareRoot()) }, near = { (s: Double) in tone(s, 0.04 * 2.0.squareRoot()) }
    let parts: [([Float], Bool)] = [(room(4), false), (near(3), false), (room(0.3), false), (far(3), true), (room(1), false), (far(3), true), (room(2), false), (near(2), false), (room(1), false)]
    var farAt: [(Double, Double)] = [], at = 0.0
    for (x, isFar) in parts { let ms = Double(x.count) / 16; if isFar { farAt.append((at, at + ms)) }; at += ms }
    let out = run(parts.flatMap(\.0))
    for (a, b) in farAt {
      let covered = out.reduce(0.0) { $0 + max(0, min(b, $1.endMs) - max(a, $1.startMs)) }
      #expect(covered / (b - a) > 0.95)
    }
  }
  @Test func saysHowMuchOfAChunkIsClearlySpeech() {
    let hum = { (s: Double) in wave(s) { 0.0014 * sin(Double($0) * 1.3) } }
    let out = run(hum(4) + tone(0.6, 0.008) + hum(2) + tone(1.5, 0.3) + hum(1))
    #expect(out.count == 2)
    #expect(out[0].clearMs == 0)
    #expect(out[1].clearMs >= 1400)
    #expect(run(quiet(3) + tone(2, 0.007))[0].clearMs >= 1900)
  }
  @Test func worksWithFramesOfAnySize() {
    var out: [Chunk] = []
    let c = Chunker(onChunk: { out.append($0) })
    feed(c, tone(3) + quiet(1) + tone(2), step: 777); c.flush()
    #expect(out.map(\.startMs) == [0, 4000])
  }
  @Test func givesTheChunkSoFarEvery800ms() {
    var parts: [Chunk] = [], finals: [Chunk] = []
    let c = Chunker(onChunk: { finals.append($0) }, onPartial: { parts.append($0) })
    feed(c, tone(3) + quiet(1)); c.flush()
    #expect(parts.count >= 3)
    #expect(parts.allSatisfy { $0.startMs == 0 })
    #expect(abs(secs(parts[0]) - 0.8) < 0.05 && abs(secs(parts[1]) - 1.6) < 0.05)
    #expect(finals.count == 1)
  }
  @Test func givesNoPartialForAShortRemark() {
    var parts = 0
    let c = Chunker(onChunk: { _ in }, onPartial: { _ in parts += 1 })
    feed(c, tone(0.5) + quiet(1)); c.flush()
    #expect(parts == 0)
  }
  @Test func saysWhetherSomeoneIsMidSentence() {
    let c = Chunker(onChunk: { _ in })
    feed(c, tone(1)); #expect(c.isOpen)
    feed(c, quiet(1), from: 1000); #expect(!c.isOpen)
  }
  @Test func aPartialOfALongSentenceReadsTheWholeOpenChunk() {
    var parts: [Chunk] = []
    let c = Chunker(onChunk: { _ in }, onPartial: { parts.append($0) })
    feed(c, tone(12), from: 5000)
    #expect(parts.allSatisfy { $0.startMs == 5000 })
    #expect(secs(parts.last!) > 11)
  }
}
