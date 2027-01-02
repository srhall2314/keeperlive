import Testing
@testable import KeeperCore

private func app(_ name: String) -> CallApp { CallApp.all.first { $0.name == name }! }
private let zoom = app("Zoom")
private let chrome = app("Chrome")

/// A made-up afternoon: each step is the seconds it lasts and who is on the microphone.
private final class Day {
  var offers = CallOffers(), now = 1000.0, heardAt = 0.0
  /// every second; true if the offer came up or stayed at any point
  @discardableResult func pass(_ s: Int, _ onMic: [CallApp] = [], _ l: CallOffers.Listening = .off, talking: Bool = false) -> Bool {
    var seen = false
    for _ in 0..<s {
      now += 1
      if talking { heardAt = now }
      offers.update(now: now, onMic: onMic, listening: l, heardAt: heardAt)
      seen = seen || offers.offer != nil
    }
    return seen
  }
}

struct CallOffersTests {
  @Test func asksOnceACallHasSettled() {
    let d = Day()
    #expect(!d.pass(3, [zoom]))
    d.pass(2, [zoom]); #expect(d.offers.offer == .listen(zoom))
  }
  @Test func aQuickUseIsNoCall() {
    let d = Day()
    #expect(!d.pass(2, [zoom])); #expect(!d.pass(30))
    #expect(!d.pass(5, [chrome])); #expect(!d.pass(30))
    // two short ones a while apart don't add up
    d.pass(2, [zoom]); d.pass(10); #expect(!d.pass(2, [zoom]))
  }
  @Test func notNowHoldsForTheCallAndNotTheNext() {
    let d = Day()
    d.pass(10, [zoom]); d.offers.answer(); #expect(d.offers.offer == nil)
    #expect(!d.pass(300, [zoom]))
    // muted, and Zoom let go of the microphone for a while
    #expect(!d.pass(40)); #expect(!d.pass(60, [zoom]))
    d.pass(61); #expect(d.pass(10, [zoom]))
  }
  @Test func anOfferGoesWithItsCallOrAfterAMinute() {
    let d = Day()
    d.pass(10, [zoom]); d.pass(6); #expect(d.offers.offer == nil)
    let e = Day()
    e.pass(70, [zoom]); #expect(e.offers.offer == nil); #expect(!e.pass(100, [zoom]))
  }
  @Test func aHeadsetChangeIsTheSameOffer() {
    let d = Day()
    d.pass(10, [zoom]); d.pass(2); #expect(d.offers.offer == .listen(zoom))
    d.pass(2, [zoom]); #expect(d.offers.offer == .listen(zoom))
  }
  @Test func ignoredAppsAreNotAskedAbout() {
    let d = Day()
    d.offers.ignored = [zoom.id]
    #expect(!d.pass(30, [zoom])); #expect(d.pass(10, [zoom, chrome])); #expect(d.offers.offer == .listen(chrome))
    d.offers.ignored = [zoom.id, chrome.id]; d.pass(1, [zoom, chrome]); #expect(d.offers.offer == nil)
  }
  @Test func waitsForTheModelThenAsks() {
    let d = Day()
    #expect(!d.pass(20, [zoom], .busy)); #expect(d.pass(1, [zoom]))
  }
  @Test func neverAsksWhileListeningNorRightAfterAStop() {
    let d = Day()
    #expect(!d.pass(60, [zoom], .on, talking: true))
    #expect(!d.pass(2, [zoom], .busy)); #expect(!d.pass(200, [zoom]))
  }
  @Test func offersToStopWhenTheAppIsGoneAndItIsQuiet() {
    let d = Day()
    d.pass(60, [zoom], .on, talking: true)
    #expect(!d.pass(18, [], .on)); d.pass(4, [], .on); #expect(d.offers.offer == .stop(zoom))
    d.pass(5, [], .busy); #expect(d.offers.offer == nil)
  }
  @Test func aMutedListenerIsStillOnTheCall() {
    let d = Day()
    d.pass(60, [zoom], .on, talking: true)
    #expect(!d.pass(300, [], .on, talking: true))
  }
  @Test func keepListeningHoldsUntilTheAppIsBack() {
    let d = Day()
    d.pass(60, [zoom], .on, talking: true); d.pass(30, [], .on); d.offers.answer()
    #expect(!d.pass(300, [], .on)); #expect(!d.pass(10, [zoom], .on)); #expect(d.pass(30, [], .on))
  }
  @Test func listeningWithNoCallIsNeverOfferedAStop() {
    let d = Day()
    #expect(!d.pass(600, [], .on))
  }

  @Test func knowsTheAppBehindAProcess() {
    func name(_ id: String, _ inside: String? = nil, running: Set<String> = []) -> String? { CallApp.using(id, inside: inside) { running.contains($0) }?.name }
    #expect(name("us.zoom.xos") == "Zoom"); #expect(name("com.microsoft.teams2.modulehost") == "Teams"); #expect(name("com.microsoft.teams") == "Teams")
    #expect(name("com.google.Chrome.helper") == "Chrome"); #expect(name("shared.helper", "company.thebrowser.dia") == "Dia")
    #expect(name("com.apple.WebKit.GPU") == nil); #expect(name("com.apple.WebKit.GPU", running: ["com.apple.Safari"]) == "Safari")
    #expect(name("com.apple.avconferenced", running: ["com.apple.mobilephone"]) == "FaceTime")
    for other in ["com.lyr3.keeperlive", "com.apple.VoiceMemos", "com.apple.CoreSpeech", "com.google.ChromeRemoteDesktop", ""] { #expect(name(other) == nil) }
  }
}
