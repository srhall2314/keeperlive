// keeperlive-transcribe FILE [--realtime]
// The app's transcription on an audio file. --realtime feeds it at the speed of speech and reports the delay.
import Foundation
import KeeperCore

func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }

func transcribe(_ path: String, realtime: Bool) throws {
  let audio = try AudioFile.read(URL(filePath: path))
  let t0 = Date()
  let model = try CohereModel(path: ModelStore.file)
  model.warmUp()
  FileHandle.standardError.write(Data(String(format: "model ready in %.1f s\n", Date().timeIntervalSince(t0)).utf8))
  let queue = DispatchQueue(label: "keeperlive.audio")
  // file speed: never drop a chunk for being behind
  let p = Pipeline(model: model, queue: queue, maxQueuedMs: realtime ? Pipeline.maxQueuedMs : .infinity)
  p.onLine = { print("[\(TranscriptFile.stamp($0.startMs))] \($0.text)") }
  p.onTrouble = { FileHandle.standardError.write(Data("trouble: \($0)\n".utf8)) }
  let start = Date(), done = DispatchSemaphore(value: 0)
  for i in stride(from: 0, to: audio.count, by: 1600) {
    let end = min(audio.count, i + 1600)
    if realtime { Thread.sleep(until: start.addingTimeInterval(Double(end) / 16000)) }
    queue.sync { p.push(ms: Double(i) / 16, Array(audio[i..<end])) }
  }
  queue.async { p.finish { done.signal() } }
  done.wait()
  let took = Date().timeIntervalSince(start), secs = Double(audio.count) / 16000
  var report = String(format: "%.1f s of audio in %.1f s\n", secs, took)
  if realtime {
    for partial in [true, false] {
      let ds = p.delays.filter { $0.partial == partial }.map(\.ms).sorted()
      if !ds.isEmpty { report += String(format: "%@: n=%d median %.0f ms, slowest %.0f ms\n", partial ? "live words" : "finished lines", ds.count, ds[ds.count / 2], ds.last!) }
    }
  }
  FileHandle.standardError.write(Data(report.utf8))
}

let args = CommandLine.arguments.dropFirst()
guard let path = args.first(where: { !$0.hasPrefix("--") }) else { fail("usage: keeperlive-transcribe FILE [--realtime]") }
do {
  if !ModelStore.isInstalled {
    FileHandle.standardError.write(Data("downloading the speech model\n".utf8))
    try await ModelStore.install { _ in }
  }
  try transcribe(path, realtime: args.contains("--realtime"))
} catch { fail("\(error)") }
