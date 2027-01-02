// Adapted from Yogurt (https://github.com/FrigadeHQ/yogurt), Copyright (c) 2026 Frigade, MIT License: licenses/Yogurt-MIT.txt
// The Mac part of the app lists in its app/src/main/detect.ts.
import Foundation

/// An app people make calls in. Only these bring up an offer, so dictation and voice memos never do.
public struct CallApp: Equatable, Identifiable, Sendable {
  public let id: String, name: String
  /// a browser on the microphone may be a call or something else
  public var browser = false

  public static let all: [CallApp] = [
    .init(id: "us.zoom.xos", name: "Zoom"),
    .init(id: "com.microsoft.teams2", name: "Teams"),
    .init(id: "com.cisco.webexmeetingsapp", name: "Webex"),
    .init(id: "com.tinyspeck.slackmacgap", name: "Slack"),
    .init(id: "com.apple.FaceTime", name: "FaceTime"),
    .init(id: "com.google.Chrome", name: "Chrome", browser: true),
    .init(id: "com.apple.Safari", name: "Safari", browser: true),
    .init(id: "com.microsoft.edgemac", name: "Edge", browser: true),
    .init(id: "org.mozilla.firefox", name: "Firefox", browser: true),
    .init(id: "com.brave.Browser", name: "Brave", browser: true),
    .init(id: "company.thebrowser.Browser", name: "Arc", browser: true),
    .init(id: "company.thebrowser.dia", name: "Dia", browser: true),
  ]
  /// other ids the same app goes by
  private static let also = ["com.microsoft.teams": "com.microsoft.teams2", "Cisco-Systems.Spark": "com.cisco.webexmeetingsapp"]
  /// Parts of the system, or of the app under another name, that use the microphone for it. They count only while that app runs.
  private static let helpers = [
    "us.zoom.CptHost": "us.zoom.xos", "org.mozilla.plugincontainer": "org.mozilla.firefox",
    "com.apple.WebKit.GPU": "com.apple.Safari", "com.apple.WebKit.WebContent": "com.apple.Safari",
    "com.apple.avconferenced": "com.apple.FaceTime",
  ]

  /// The call app behind a process on the microphone. `inside`: the app its program file is in, when that is another one.
  public static func using(_ bundleID: String, inside: String? = nil, isRunning: (String) -> Bool) -> CallApp? {
    if let owner = helpers[bundleID] {
      // macOS can answer a FaceTime call without opening FaceTime: the Phone app runs it then
      guard isRunning(owner) || (owner == "com.apple.FaceTime" && isRunning("com.apple.mobilephone")) else { return nil }
      return all.first { $0.id == owner }
    }
    // the app a helper sits in says more than the helper's own id, which two browsers can share
    for id in [inside, bundleID].compactMap({ $0 }) {
      let id = also[id] ?? id
      if let app = all.first(where: { id == $0.id || id.hasPrefix($0.id + ".") }) { return app }
    }
    return nil
  }
}
