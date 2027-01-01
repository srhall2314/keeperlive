import KeeperCore
import SwiftUI
import WebKit

/// The window to share on a call. Slides only, nothing private and no controls.
struct PresentationView: View {
  @ObservedObject var deck: Deck
  static weak var window: NSWindow?
  var body: some View {
    SlideView(page: deck.page) { deck.step($0) }
      .frame(minWidth: 480, minHeight: 270).background(.white)
      .onAppear { deck.isOpen = true }
      // SwiftUI keeps a closed window's view, so the window itself says when it opens and closes
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { if Self.window === $0.object as? NSWindow { deck.isOpen = false } }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { if let w = Self.window, w === $0.object as? NSWindow { deck.isOpen = w.isVisible || w.isMiniaturized } }
  }
}

private struct SlideView: NSViewRepresentable {
  let page: String
  let step: (Int) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> SlideWebView {
    let c = WKWebViewConfiguration()
    c.defaultWebpagePreferences.allowsContentJavaScript = false
    c.websiteDataStore = .nonPersistent()
    let v = SlideWebView(frame: .zero, configuration: c)
    v.navigationDelegate = context.coordinator
    return v
  }
  func updateNSView(_ v: SlideWebView, context: Context) {
    v.step = step
    let c = context.coordinator
    if c.page == page { return }
    c.page = page
    c.ours = true
    v.loadHTMLString(page, baseURL: nil)
  }

  final class Coordinator: NSObject, WKNavigationDelegate {
    var page: String?, ours = false
    /// only the app puts pages here; a link or a redirect in a slide goes nowhere
    func webView(_: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
      let ok = ours && a.navigationType == .other && a.request.url?.absoluteString == "about:blank"
      ours = false
      return ok ? .allow : .cancel
    }
    func webView(_ v: WKWebView, didFinish _: WKNavigation!) { v.evaluateJavaScript(SlidePage.fit) }
  }
}

final class SlideWebView: WKWebView {
  var step: (Int) -> Void = { _ in }
  /// the canvas keeps its size, and the window looks at it from nearer or further
  override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); if s.width > 0, s.height > 0 { pageZoom = min(s.width / SlidePage.width, s.height / SlidePage.height) } }
  /// the shared window opens when the person opens it, never by itself with the app
  override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if let window { PresentationView.window = window }; window?.isRestorable = false;
    // the shape of a slide from the start, with no bars beside it
    DispatchQueue.main.async { [weak self] in
      guard let w = self?.window, !w.styleMask.contains(.fullScreen) else { return }
      // the title bar is not part of it
      w.styleMask.remove(.fullSizeContentView); w.contentAspectRatio = NSSize(width: 16, height: 9)
      let c = w.contentLayoutRect.width; w.setContentSize(NSSize(width: c, height: (c * 9 / 16).rounded()))
    }
  }
  override func willOpenMenu(_ menu: NSMenu, with _: NSEvent) { menu.removeAllItems() }
  /// the keys of any slide show, and of a clicker
  override func keyDown(with e: NSEvent) {
    switch e.keyCode {
    case 124, 125, 121, 49: step(1)
    case 123, 126, 116: step(-1)
    default: super.keyDown(with: e)
    }
  }
}

/// In the main window: which slide is up, and moving between them.
struct PresentationControls: View {
  @ObservedObject var deck: Deck
  @Environment(\.openWindow) private var openWindow
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Presentation").font(.headline)
        Text(deck.isOpen ? "Public" : "Not open").foregroundStyle(.secondary).lineLimit(1)
        Spacer()
        if deck.isOpen { Button("Close") { PresentationView.window?.close() }.help("Close the shared window. The slides stay.") }
        else { Button("Open") { openWindow(id: "presentation") }.help("Open the window to share on the call") }
      }
      if deck.slides.isEmpty {
        Text("Ask your AI for a slide.").foregroundStyle(.secondary)
      } else {
        HStack {
          Button { deck.step(-1) } label: { Image(systemName: "chevron.left") }.disabled(!deck.canStep(-1)).accessibilityLabel("Previous slide")
          Menu {
            ForEach(Array(deck.slides.enumerated()), id: \.element.id) { n, s in
              Button { deck.show(s.id) } label: { if s.id == deck.current { Label("\(n + 1). \(s.title)", systemImage: "checkmark") } else { Text("\(n + 1). \(s.title)") } }
            }
            Divider()
            Button("Show nothing") { deck.show(nil) }.disabled(deck.current == nil)
            if let c = deck.current { Button("Remove this slide", role: .destructive) { deck.remove(c) } }
          } label: { Text(label).lineLimit(1).truncationMode(.tail) }
            .accessibilityLabel("Slides")
          Button { deck.step(1) } label: { Image(systemName: "chevron.right") }.disabled(!deck.canStep(1)).accessibilityLabel("Next slide")
          Toggle(isOn: Binding(get: { deck.frozen }, set: { deck.freeze($0) })) { Image(systemName: "snowflake") }
            .toggleStyle(.button).accessibilityLabel("Freeze").help("Keep showing the same slide while you or your AI work on others")
        }
        if let n = deck.position.flatMap({ deck.slides[$0].notes }) {
          ScrollView { Text(n).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            .frame(maxHeight: 90).fixedSize(horizontal: false, vertical: true).accessibilityLabel("Speaker notes, only you see them")
        }
        if deck.frozen { Text(deck.shown.map { "Frozen. Everyone still sees \u{201C}\($0.title)\u{201D}." } ?? "Frozen. Everyone sees an empty screen.").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
      }
    }.padding(12)
  }
  private var label: String {
    guard let p = deck.position else { return deck.slides.count == 1 ? "1 slide, none showing" : "\(deck.slides.count) slides, none showing" }
    return "\(p + 1) of \(deck.slides.count): \(deck.slides[p].title)"
  }
}

struct PresentationCommands: Commands {
  @ObservedObject var deck: Deck
  @Environment(\.openWindow) private var openWindow
  var body: some Commands {
    CommandMenu("Presentation") {
      Button(deck.isOpen ? "Bring Presentation to Front" : "Open Presentation") { openWindow(id: "presentation") }.keyboardShortcut("p", modifiers: [.command, .shift])
      Divider()
      Button("Next Slide") { deck.step(1) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled(!deck.canStep(1))
      Button("Previous Slide") { deck.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled(!deck.canStep(-1))
      Button("Show Nothing") { deck.show(nil) }.disabled(deck.current == nil)
      Toggle("Freeze", isOn: Binding(get: { deck.frozen }, set: { deck.freeze($0) })).keyboardShortcut("f", modifiers: [.command, .shift])
    }
  }
}
