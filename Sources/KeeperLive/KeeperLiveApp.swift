import KeeperCore
import SwiftUI

@main
struct KeeperLiveApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  var body: some Scene {
    Window("KeeperLive", id: "main") { ContentView(session: Session.shared) }
      .defaultSize(width: 940, height: 640)
      .commands {
        PresentationCommands(deck: Session.shared.meeting.deck)
        CommandGroup(after: .appInfo) {
          CheckForUpdatesCommand()
          Button("Set Up Claude\u{2026}") { SetUpClaude.ask() }
        }
        CommandGroup(after: .saveItem) { ExportCommand(meeting: Session.shared.meeting) }
      }
    Window("KeeperLive Presentation", id: "presentation") { PresentationView(deck: Session.shared.meeting.deck) }
      .defaultSize(width: 1120, height: 630)
    Settings { CallSettings(offers: Offers.shared) }
  }
}

private struct ExportCommand: View {
  @ObservedObject var meeting: Meeting
  var body: some View { Button("Export Transcript\u{2026}") { Session.shared.export() }.disabled(meeting.call == nil) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_: Notification) { Task { @MainActor in
    Updates.shared.start(); Offers.shared.start()
    // a test copy must not point Claude at itself
    if ProcessInfo.processInfo.environment["KEEPERLIVE_FOLDER"] == nil { SetUpClaude.refresh() }
  } }
  func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
  /// quitting while listening: the last words are read and saved first
  @MainActor func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
    let s = Session.shared
    guard s.phase == .listening || s.phase == .finishing else { return .terminateNow }
    s.whenFinished = { app.reply(toApplicationShouldTerminate: true) }
    s.stop()
    return .terminateLater
  }
  /// The speech library aborts in its own exit cleanup if a model is still loaded or loading, which macOS reports as a
  /// crash. Everything is saved by now, so the app ends here without that cleanup.
  func applicationWillTerminate(_: Notification) {
    UserDefaults.standard.synchronize()
    _exit(0)
  }
}
