// Adapted from Yogurt (https://github.com/FrigadeHQ/yogurt), Copyright (c) 2026 Frigade, MIT License: licenses/Yogurt-MIT.txt
// watchMic and what it reads, from its app/native/yogurt-mac/main.swift.
import AppKit
import CoreAudio

/// Which call apps are using a microphone. macOS tells this without a permission, and it says nothing of what is heard.
@MainActor public final class MicWatcher {
  public private(set) var apps: [CallApp] = []
  /// something started or stopped using a microphone
  public var onChange: () -> Void = {}

  private static let system = AudioObjectID(kAudioObjectSystemObject)
  private var list = address(kAudioHardwarePropertyProcessObjectList), input = address(kAudioProcessPropertyIsRunningInput)
  private var watched = Set<AudioObjectID>()
  private var listener: AudioObjectPropertyListenerBlock?
  private var pending = false

  public init() {}

  public func start() {
    guard listener == nil else { return }
    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in MainActor.assumeIsolated { self?.changed() } }
    listener = block
    AudioObjectAddPropertyListenerBlock(Self.system, &list, .main, block)
    read()
  }
  public func stop() {
    guard let listener else { return }
    AudioObjectRemovePropertyListenerBlock(Self.system, &list, .main, listener)
    for o in watched { AudioObjectRemovePropertyListenerBlock(o, &input, .main, listener) }
    watched = []; apps = []; self.listener = nil
  }

  /// A call starting touches several processes at once: one reading for the lot.
  private func changed() {
    if pending { return }
    pending = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.pending = false; self.read(); self.onChange() }
  }

  /// Also called now and then, in case a change is never told.
  public func read() {
    guard let listener else { return }
    let all = Self.processes(), now = Set(all)
    // the same block each time, so removing it finds it
    for o in watched.subtracting(now) { AudioObjectRemovePropertyListenerBlock(o, &input, .main, listener) }
    for o in now.subtracting(watched) { AudioObjectAddPropertyListenerBlock(o, &input, .main, listener) }
    watched = now
    var found: [CallApp] = []
    for o in all where Self.number(o, kAudioProcessPropertyIsRunningInput) != 0 {
      let pid = pid_t(bitPattern: Self.number(o, kAudioProcessPropertyPID))
      let app = CallApp.using(Self.bundleID(o), inside: Self.enclosingApp(pid)) { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
      if let app, !found.contains(app) { found.append(app) }
    }
    apps = found
  }

  private nonisolated static func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
  }
  private static func processes() -> [AudioObjectID] {
    var a = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
    return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
  }
  private static func number(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> UInt32 {
    var a = address(s), v: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(o, &a, 0, nil, &size, &v) == noErr ? v : 0
  }
  private static func bundleID(_ o: AudioObjectID) -> String {
    var a = address(kAudioProcessPropertyBundleID), s: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(o, &a, 0, nil, &size, &s) == noErr else { return "" }
    return s?.takeRetainedValue() as String? ?? ""
  }
  /// The outermost app a process sits in: a browser's microphone helper is in the browser.
  private static func enclosingApp(_ pid: pid_t) -> String? {
    var path = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
    let p = String(cString: path)
    guard let r = p.range(of: ".app/") else { return nil }
    return Bundle(path: String(p[..<r.lowerBound]) + ".app")?.bundleIdentifier
  }
}
