import Foundation

/// When to offer to listen to a call, and when to offer to stop. It decides only what to ask: nothing starts or stops here.
public struct CallOffers {
  public enum Offer: Equatable { case listen(CallApp), stop(CallApp) }
  public enum Listening { case off, on, /** the model is loading, or the last call is being finished */ busy }

  /// on the microphone this long before it counts: a mic test or a chime is over by then. A browser gets longer, for a voice search.
  static let settle = 3.0, settleBrowser = 6.0
  /// a change of headset lets go of the microphone for a moment
  static let blip = 4.0
  /// off the microphone this long, its next use is another call. Some apps let go of it while muted.
  static let over = 60.0
  /// an offer nobody answers goes away
  static let unanswered = 60.0
  /// Before offering to stop: the app is off the microphone, and nothing is heard. Someone muted still hears the others.
  static let gone = 20.0, quiet = 20.0

  /// apps the person doesn't want to be asked about
  public var ignored: Set<String> = []
  public private(set) var offer: Offer?

  private struct Use { var since: Double, last: Double, answered = false }
  private var uses: [String: Use] = [:]
  private var shownAt = 0.0
  private var before = Listening.off
  /// the app whose call is being listened to, when it was last on the microphone, and whether the offer to stop was turned down
  private var call: (app: CallApp, last: Double, keep: Bool)?

  public init() {}

  /// `now` and `heardAt`, when words last came, are seconds on one clock. Call it on each change, and every few seconds.
  public mutating func update(now: Double, onMic: [CallApp], listening: Listening, heardAt: Double) {
    for a in onMic {
      if let u = uses[a.id], now - u.last > Self.blip { uses[a.id]!.since = now }
      uses[a.id, default: Use(since: now, last: now)].last = now
    }
    uses = uses.filter { now - $0.value.last <= Self.over }
    // stopped by hand in the middle of a call: that answers for it
    if before == .on, listening != .on { for id in uses.keys { uses[id]!.answered = true } }
    before = listening

    if listening == .on {
      if case .listen = offer { offer = nil }
      if let a = onMic.first(where: { $0.id == call?.app.id }) ?? (call == nil ? onMic.first : nil) {
        call = (a, now, false); offer = nil
      } else if let c = call, !c.keep, now - c.last >= Self.gone, now - heardAt >= Self.quiet { offer = .stop(c.app) }
      return
    }
    call = nil
    if case .stop = offer { offer = nil }
    if case .listen(let a) = offer {
      if now - shownAt >= Self.unanswered { uses[a.id]?.answered = true }
      if wants(a, now) { return }
      offer = nil
    }
    if listening == .off, let a = onMic.first(where: { wants($0, now) }) { offer = .listen(a); shownAt = now }
  }

  private func wants(_ a: CallApp, _ now: Double) -> Bool {
    guard !ignored.contains(a.id), let u = uses[a.id], !u.answered, now - u.last <= Self.blip else { return false }
    return u.last - u.since >= (a.browser ? Self.settleBrowser : Self.settle)
  }

  /// The person answered, either way: not asked again about this call.
  public mutating func answer() {
    switch offer {
    case .listen(let a): uses[a.id]?.answered = true
    case .stop: call?.keep = true
    case nil: break
    }
    offer = nil
  }
}
