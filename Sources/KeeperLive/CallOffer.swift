import AppKit
import Combine
import KeeperCore
import SwiftUI

/// While the app is open, notices a call and offers to listen, in a small window over whatever is in front.
/// Listening starts only when the person presses the button.
@MainActor final class Offers: ObservableObject {
  static let shared = Offers()

  enum Showing: Equatable { case offer(CallOffers.Offer), started }
  @Published private(set) var showing: Showing?
  @Published var isOn: Bool { didSet { defaults.set(!isOn, forKey: Self.offKey); isOn ? watch() : unwatch() } }
  @Published var ignored: Set<String> { didSet { defaults.set(ignored.sorted(), forKey: Self.ignoredKey); rules.ignored = ignored; update() } }

  private static let offKey = "callOffersOff", ignoredKey = "callOffersIgnored"
  private let defaults = UserDefaults.standard, mics = MicWatcher()
  private var rules = CallOffers()
  private var timer: Timer?, phase: AnyCancellable?, panel: NSPanel?, awake: NSObjectProtocol?

  private init() {
    isOn = !defaults.bool(forKey: Self.offKey)
    ignored = Set(defaults.stringArray(forKey: Self.ignoredKey) ?? [])
    rules.ignored = ignored
  }

  func start() {
    phase = Session.shared.$phase.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.update() }
    mics.onChange = { [weak self] in self?.update() }
    if isOn { watch() }
  }
  private func watch() {
    guard timer == nil else { return }
    mics.start()
    // macOS slows the timers of an app that is out of sight, which would make the offer late
    awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Noticing calls")
    timer = .scheduledTimer(withTimeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { Offers.shared.mics.read(); Offers.shared.update() } }
    timer?.tolerance = 0.5
    update()
  }
  private func unwatch() {
    timer?.invalidate(); timer = nil
    mics.stop(); rules = CallOffers(); rules.ignored = ignored
    if let awake { ProcessInfo.processInfo.endActivity(awake) }
    awake = nil
    show(nil)
  }

  private func update() {
    guard timer != nil else { return }
    let s = Session.shared
    let l: CallOffers.Listening = switch s.phase { case .ready: .off; case .listening: .on; default: .busy }
    rules.update(now: ProcessInfo.processInfo.systemUptime, onMic: mics.apps, listening: l, heardAt: s.heardAt)
    if let o = rules.offer { show(.offer(o)) } else if showing != .started { show(nil) }
  }

  // MARK: answers

  func accept() {
    guard case .offer(let o) = showing else { return }
    rules.answer()
    let s = Session.shared
    switch o {
    case .stop: show(nil); s.stop()
    case .listen:
      // what has to be read or allowed first is in the main window
      guard s.isTest || UserDefaults.standard.bool(forKey: "toldAboutConsent") else { show(nil); openMain(); s.askConsent = true; return }
      show(nil); s.startCall()
      Task {
        for _ in 0..<600 where s.phase == .ready && !s.micRefused && s.problem == nil { try? await Task.sleep(for: .milliseconds(100)) }
        guard s.phase == .listening else { openMain(); return }
        show(.started)
        try? await Task.sleep(for: .seconds(4))
        if showing == .started { show(nil) }
      }
    }
  }
  func decline() { rules.answer(); show(nil) }
  func ignore(_ a: CallApp) { rules.answer(); ignored.insert(a.id); show(nil) }

  private func openMain() {
    NSApp.activate(ignoringOtherApps: true)
    let w = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }
    w?.deminiaturize(nil); w?.makeKeyAndOrderFront(nil)
  }

  // MARK: the window

  private func show(_ s: Showing?) {
    if s == showing { return }
    showing = s
    guard s != nil else { panel?.orderOut(nil); return }
    let p = panel ?? makePanel()
    panel = p
    let view = NSHostingView(rootView: OfferView(offers: self))
    p.contentView = view
    p.setContentSize(view.fittingSize)
    // where the person is working: the screen with the pointer, top right, under the menu bar
    let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    if let f = screen?.visibleFrame { p.setFrameTopLeftPoint(NSPoint(x: f.maxX - p.frame.width - 16, y: f.maxY - 16)) }
    p.orderFrontRegardless()
    // for testing with `--audio-file`: says yes to each offer, without a hand on the mouse
    if Session.shared.isTest, CommandLine.arguments.contains("--accept-offers"), case .offer = s {
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if self.showing == s { self.accept() } }
    }
  }

  /// Over full-screen calls and on every desktop. A press on it doesn't take the keyboard from the call.
  private func makePanel() -> NSPanel {
    let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    p.title = "KeeperLive offer"
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    p.isFloatingPanel = true
    p.level = .statusBar  // after isFloatingPanel, which sets its own
    p.hidesOnDeactivate = false; p.becomesKeyOnlyIfNeeded = true; p.isReleasedWhenClosed = false
    p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.isMovableByWindowBackground = true
    return p
  }
}

private struct OfferView: View {
  @ObservedObject var offers: Offers

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.headline)
        Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if case .offer(let o) = offers.showing {
          HStack(spacing: 8) {
            switch o {
            case .listen(let a):
              Button("Start") { offers.accept() }.buttonStyle(MainButton())
              Button("Not Now") { offers.decline() }
              Spacer()
              Menu { Button("Never Ask for \(a.name)") { offers.ignore(a) } } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
            case .stop:
              Button("Stop") { offers.accept() }.buttonStyle(MainButton())
              Button("Keep Listening") { offers.decline() }
            }
          }.padding(.top, 6)
        }
      }
    }
    .padding(14).frame(width: 340, alignment: .leading)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.separator) }
  }

  private var title: String {
    switch offers.showing {
    case .offer(.listen(let a)): a.browser ? "\(a.name) is using your microphone" : "Looks like you\u{2019}re on a \(a.name) call"
    case .offer(.stop(let a)): a.browser ? "\(a.name) let go of the microphone" : "Your \(a.name) call looks over"
    default: "KeeperLive is listening"
    }
  }
  private var detail: String {
    let m = Session.shared.meeting
    switch offers.showing {
    case .offer(.listen(let a)):
      let place = m.transcript == nil ? m.name.map { " It goes in \u{201C}\($0)\u{201D}." } ?? "" : " It goes in a new meeting."
      return (a.browser ? "On a call? KeeperLive can listen in." : "Should KeeperLive listen in?") + place
    case .offer(.stop): return "KeeperLive is still listening. Stop now?"
    default: return "Press Stop in its window when you\u{2019}re done."
    }
  }
}

/// The window never becomes the active one, where the standard main button would be gray.
private struct MainButton: ButtonStyle {
  func makeBody(configuration c: Configuration) -> some View {
    c.label.foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 3)
      .background(Color.blue.opacity(c.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 6))
  }
}

struct CallSettings: View {
  @ObservedObject var offers: Offers
  var body: some View {
    Form {
      Section {
        Toggle("Offer to listen when a call starts", isOn: $offers.isOn)
      } footer: {
        Text("While KeeperLive is open, it notices when one of these apps uses the microphone, and asks. It never starts listening by itself.")
          .font(.callout).foregroundStyle(.secondary)
      }
      Section("Ask for") {
        ForEach(CallApp.all) { a in
          Toggle(a.name, isOn: Binding(get: { !offers.ignored.contains(a.id) }, set: { if $0 { offers.ignored.remove(a.id) } else { offers.ignored.insert(a.id) } }))
        }
      }.disabled(!offers.isOn)
    }.formStyle(.grouped).frame(width: 420, height: 560)
  }
}
