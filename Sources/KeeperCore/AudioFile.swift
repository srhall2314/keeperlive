import AVFoundation

/// A recording as the mic would give it, 16 kHz mono: for testing without a mic.
public enum AudioFile {
  public static func read(_ url: URL) throws -> [Float] {
    let f = try AVAudioFile(forReading: url)
    guard let to = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
          let conv = AVAudioConverter(from: f.processingFormat, to: to) else { throw CocoaError(.fileReadCorruptFile) }
    var out: [Float] = [], ended = false
    while !ended {
      guard let b = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: 16000) else { break }
      var err: NSError?
      let st = conv.convert(to: b, error: &err) { n, status in
        guard let r = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n), (try? f.read(into: r, frameCount: n)) != nil, r.frameLength > 0 else { status.pointee = .endOfStream; return nil }
        status.pointee = .haveData
        return r
      }
      if let err { throw err }
      if b.frameLength > 0 { out.append(contentsOf: UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))) }
      ended = st == .endOfStream || st == .error
    }
    return out
  }
}
