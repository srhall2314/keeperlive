// Adapted from Yogurt (https://github.com/FrigadeHQ/yogurt), Copyright (c) 2026 Frigade, MIT License: licenses/Yogurt-MIT.txt
// How its app/src/main/asr/cohereWorker.ts calls the model.
import Foundation
import TranscribeCpp

/// Cohere Transcribe 2 Nano, run on this Mac by transcribe.cpp.
public final class CohereModel: SpeechModel {
  private let model: Model

  public init(path: URL) throws {
    Transcribe.disableLogging()
    model = try Model(path: path.path)
  }

  /// The first reading is slow (the graphics card's programs are built then), so it is done before anyone talks.
  public func warmUp() { _ = try? read(Reader.unzeroed([Float](repeating: 0, count: Reader.minSamples)), maxTokens: 16) }

  public func read(_ samples: [Float], maxTokens: Int) throws -> Reading {
    // a new session for each piece: the token cap is set when it is made, and nothing carries over from the last piece
    let session = try model.session(SessionOptions(nThreads: 4, nCtx: Int32(maxTokens)))
    do {
      let t = try session.run(samples, options: RunOptions(timestamps: .word, language: "en"))
      return Reading(text: t.text, words: t.words.map { .init(text: $0.text, start: Double($0.t0Ms) / 1000, end: Double($0.t1Ms) / 1000) }, looped: session.wasTruncated)
    } catch let e as TranscribeError {
      if case .outputRepetition = e { return Reading(text: "", looped: true) }
      if e.isTruncated { return Reading(text: "", looped: true) }
      throw e
    }
  }
}
