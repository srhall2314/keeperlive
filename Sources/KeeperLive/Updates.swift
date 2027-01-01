import Combine
import Sparkle
import SwiftUI

/// Released copies keep themselves current. A copy you build yourself has no feed in its Info.plist, and never updates.
@MainActor final class Updates: NSObject, ObservableObject, SPUUpdaterDelegate {
  static let shared = Updates()
  @Published private(set) var canCheck = false
  private var controller: SPUStandardUpdaterController?
  private var calls: AnyCancellable?

  func start() {
    guard controller == nil, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
    let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    c.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
    controller = c
  }
  func check() { controller?.checkForUpdates(nil) }
  var isOn: Bool { controller != nil }

  private static var inCall: Bool { [.listening, .finishing].contains(Session.shared.phase) }
  /// Nothing about updates comes up during a call. The next check finds it again.
  nonisolated func updater(_: SPUUpdater, mayPerform check: SPUUpdateCheck) throws {
    if MainActor.assumeIsolated({ Self.inCall }) { throw NSError(domain: "KeeperLive", code: 1, userInfo: [NSLocalizedDescriptionKey: "KeeperLive checks for updates when the call is over."]) }
  }
  /// An update that is ready waits for the end of the call.
  nonisolated func updater(_: SPUUpdater, shouldPostponeRelaunchForUpdate _: SUAppcastItem, untilInvokingBlock go: @escaping () -> Void) -> Bool {
    MainActor.assumeIsolated {
      guard Self.inCall else { return false }
      calls = Session.shared.$phase.receive(on: DispatchQueue.main).sink { [weak self] p in if p == .ready { self?.calls = nil; go() } }
      return true
    }
  }
}

struct CheckForUpdatesCommand: View {
  @ObservedObject var updates = Updates.shared
  var body: some View { if updates.isOn { Button("Check for Updates\u{2026}") { updates.check() }.disabled(!updates.canCheck) } }
}
