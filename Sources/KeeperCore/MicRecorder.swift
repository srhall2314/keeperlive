// Adapted from Yogurt (https://github.com/FrigadeHQ/yogurt), Copyright (c) 2026 Frigade, MIT License: licenses/Yogurt-MIT.txt
// The microphone part of its app/native/yogurt-audio/main.swift: the Mac's default mic only, and no recording kept.
import AVFoundation
import CoreAudio

/// The Mac's default microphone as 16 kHz mono on session time, through device changes. Everything is on `queue`.
public final class MicRecorder {
  /// session time in ms of the first sample, and 100 ms of samples
  public var onAudio: (Double, [Float]) -> Void = { _, _ in }
  /// the mic's name; nil while there is none that works
  public var onMic: (String?) -> Void = { _ in }

  private let queue: DispatchQueue
  private var engine: AVAudioEngine?
  private var generation = 0, tries = 0, stopped = true
  private var changed: NSObjectProtocol?
  private var rebuildItem: DispatchWorkItem?
  private var listener: AudioObjectPropertyListenerBlock?
  private var defaultInput = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

  private static let mono16 = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
  private var conv: AVAudioConverter?
  private var pending: [Float] = []
  private var zero = 0.0
  /// session time where this run of audio began, and the samples sent since
  private var baseMs: Double?, sent = 0
  private var lastHeardEnd: Double?

  public init(queue: DispatchQueue) { self.queue = queue }

  private static func now() -> Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) * 1000 }

  /// Call on `queue`, with the microphone allowed. `fromMs`: the session time now, after a pause.
  public func start(fromMs: Double = 0) {
    guard stopped else { return }
    stopped = false; tries = 0; zero = Self.now() - fromMs; baseMs = nil; lastHeardEnd = nil; pending = []
    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.rebuild() }
    listener = block
    AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultInput, queue, block)
    if !open() { retry() }
  }

  /// Call on `queue`. What was heard until now is sent first.
  public func stop() {
    guard !stopped else { return }
    stopped = true
    rebuildItem?.cancel()
    if let listener { AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultInput, queue, listener) }
    listener = nil
    close(); resync()
  }

  private func open() -> Bool {
    let e = AVAudioEngine()
    // No voice processing: with it on, a call app on the same mic got near silence. The call out of the speakers is wanted here anyway.
    guard tap(e) else { return false }
    e.prepare()
    do { try e.start() } catch { e.inputNode.removeTap(onBus: 0); return false }
    engine = e; tries = 0
    changed = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: nil) { [weak self] _ in
      guard let self else { return }
      self.queue.async { self.restart() }
    }
    onMic(Self.micName() ?? "Microphone")
    return true
  }

  private func close() {
    generation += 1
    if let changed { NotificationCenter.default.removeObserver(changed) }
    changed = nil
    engine?.inputNode.removeTap(onBus: 0)
    engine?.stop()
    engine = nil
  }

  /// The input unit doesn't convert rates: its client side keeps the last mic's, and a mic at another then won't start.
  private func matchRate(_ au: AudioUnit) {
    var hw = AudioStreamBasicDescription(), client = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    guard AudioUnitGetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hw, &size) == noErr, hw.mSampleRate > 0,
          AudioUnitGetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &client, &size) == noErr,
          client.mSampleRate != hw.mSampleRate else { return }
    client.mSampleRate = hw.mSampleRate
    AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &client, size)
  }

  private func tap(_ e: AVAudioEngine) -> Bool {
    let input = e.inputNode
    if let au = input.audioUnit { matchRate(au) }
    let fmt = input.inputFormat(forBus: 0)
    guard fmt.sampleRate > 0, fmt.channelCount > 0 else { return false }
    generation += 1
    let current = generation
    // format nil: the bus's own, whatever it is now. Asking for a remembered one throws after a switch of mic.
    input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(fmt.sampleRate / 10), format: nil) { [weak self] b, at in
      let heard = at.isHostTimeValid ? AVAudioTime.seconds(forHostTime: at.hostTime) * 1000 : nil
      guard let self, let m = Self.firstChannel(b) else { return }
      self.queue.async { if self.generation == current { self.append(m, heard) } }
    }
    return true
  }

  /// The engine stopped for a change of device or format: the same one starts again at once, a new one only if that fails.
  private func restart() {
    guard !stopped, let e = engine, !e.isRunning else { return }
    resync()
    e.inputNode.removeTap(onBus: 0)
    if tap(e) { e.prepare(); if (try? e.start()) != nil { onMic(Self.micName() ?? "Microphone"); return } }
    rebuild()
  }

  /// Device changes come in bursts: one new engine once they settle.
  private func rebuild(after delay: Double = 0.3) {
    rebuildItem?.cancel()
    let item = DispatchWorkItem { [weak self] in
      guard let self, !self.stopped else { return }
      self.close(); self.resync()
      if !self.open() { self.retry() }
    }
    rebuildItem = item
    queue.asyncAfter(deadline: .now() + delay, execute: item)
  }

  /// A mic that won't start is tried again after 1, 2, 4, then every 5 seconds, for as long as the session runs.
  private func retry() {
    onMic(nil)
    tries += 1
    rebuild(after: min(5, pow(2, Double(tries - 1))))
  }

  /// A new run of audio: its times follow the clock again.
  private func resync() { if !pending.isEmpty { emit(pending.count) }; baseMs = nil; lastHeardEnd = nil }

  private func append(_ buf: AVAudioPCMBuffer, _ heard: Double?) {
    let lengthMs = Double(buf.frameLength) / buf.format.sampleRate * 1000
    let startMs = (heard ?? Self.now() - lengthMs) - zero
    // the mic stopped delivering for a while: later audio stays on the clock instead of sliding early
    if heard != nil {
      if let last = lastHeardEnd, startMs - last > 250 { resync() }
      lastHeardEnd = startMs + lengthMs
    }
    if conv?.inputFormat != buf.format { conv = AVAudioConverter(from: buf.format, to: Self.mono16) }
    if baseMs == nil { baseMs = max(0, startMs); sent = 0 }
    guard let conv, let out = Self.convert(conv, buf), out.frameLength > 0 else { return }
    pending.append(contentsOf: UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    while pending.count >= 1600 { emit(1600) }
  }

  private func emit(_ n: Int) {
    guard let baseMs else { return }
    let samples = Array(pending.prefix(n))
    pending.removeFirst(n)
    let ms = baseMs + Double(sent) / 16
    sent += n
    onAudio(ms, samples)
  }

  /// The first channel: a many-channel interface's first input.
  private static func firstChannel(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    let n = Int(b.frameLength)
    guard n > 0, let src = b.floatChannelData,
          let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: b.format.sampleRate, channels: 1, interleaved: false),
          let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)) else { return nil }
    out.frameLength = AVAudioFrameCount(n)
    let dst = out.floatChannelData![0], stride = b.stride
    for i in 0..<n { dst[i] = src[0][i * stride] }
    return out
  }

  private static func convert(_ conv: AVAudioConverter, _ buf: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    let cap = AVAudioFrameCount(Double(buf.frameLength) * 16000 / buf.format.sampleRate) + 256
    guard let out = AVAudioPCMBuffer(pcmFormat: mono16, frameCapacity: cap) else { return nil }
    var given = false, err: NSError?
    let st = conv.convert(to: out, error: &err) { _, status in
      if given { status.pointee = .noDataNow; return nil }
      given = true; status.pointee = .haveData
      return buf
    }
    return st == .error ? nil : out
  }

  private static func micName() -> String? {
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var dev = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &dev) == noErr, dev != kAudioObjectUnknown else { return nil }
    a.mSelector = kAudioObjectPropertyName
    var name: Unmanaged<CFString>?
    size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &name) == noErr else { return nil }
    return name?.takeRetainedValue() as String?
  }
}
