import Combine
import Foundation

public struct Slide: Codable, Identifiable, Equatable, Sendable {
  public var id: String
  /// for the list in the main window; not shown on the slide
  public var title: String
  /// one <section id="…">, as in Claude Slides
  public var html: String

  private var tag: Substring { html.prefix { $0 != ">" } }
  /// marked as skipped: moving through the slides passes it by
  public var isHidden: Bool { tag.range(of: #"\shidden(\s|=|$)"#, options: .regularExpression) != nil }
  /// the speaker's notes, which the shared window never shows
  public var notes: String? {
    guard let r = html.range(of: #"<aside[^>]*>[\s\S]*?</aside>"#, options: .regularExpression) else { return nil }
    let t = html[r].replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
      .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? nil : t
  }

  static func isID(_ s: String) -> Bool { s.range(of: #"^[A-Za-z0-9_-]{1,64}$"#, options: .regularExpression) != nil }
  /// the id a section gives itself, if it can be one
  static func ownID(_ html: String) -> String? {
    let h = html.trimmingCharacters(in: .whitespacesAndNewlines)
    guard h.hasPrefix("<section"), let r = h.prefix(while: { $0 != ">" }).range(of: #"\sid="[^"]*""#, options: .regularExpression) else { return nil }
    let id = String(h[r].dropFirst(5).dropLast()); return isID(id) ? id : nil
  }
  /// `html` as one section with this id. A bare fragment gets a section around it.
  static func section(_ html: String, id: String) -> String {
    var h = html.trimmingCharacters(in: .whitespacesAndNewlines)
    if !h.hasPrefix("<section") {
      // before 0.9 a slide was a fragment, sometimes in a div of its own
      if h.hasPrefix("<div class=\"slide"), h.hasSuffix("</div>"), let end = h.firstIndex(of: ">") {
        let middle = h[..<end].contains("center") ? " class=\"center\"" : ""
        return "<section id=\"\(id)\"\(middle)>\(h[h.index(after: end)...].dropLast(6))</section>"
      }
      return "<section id=\"\(id)\">\(h)</section>"
    }
    let end = h.firstIndex(of: ">") ?? h.endIndex
    let open = h[..<end].replacingOccurrences(of: #"\sid="[^"]*""#, with: "", options: .regularExpression)
    h.replaceSubrange(..<end, with: "<section id=\"\(id)\"" + open.dropFirst("<section".count))
    return h
  }
}

/// The slides, and which one the people on the call see. The AI writes them; the person can move, freeze and remove.
/// On disk it is laid out as Claude Slides lays out a deck: deck.json, deck.css and a file for each slide, and beside them images and fonts.
@MainActor public final class Deck: ObservableObject {
  static let maxSlides = 100, maxHTML = 100_000

  @Published public private(set) var slides: [Slide] = []
  /// the look, shared by every slide
  private(set) var css = SlidePage.starter
  /// the slide that is up, or would be if the screen weren't frozen
  @Published public private(set) var current: String?
  /// what the shared window shows
  @Published public private(set) var shown: Slide?
  /// the same as a whole page. While frozen it stays as it was, whatever changes.
  @Published public private(set) var page = SlidePage.page(nil)
  @Published public private(set) var frozen = false
  /// the shared window is open
  @Published public var isOpen = false
  var changed: () -> Void = {}
  /// the deck's folder, if it has one yet
  var folder: () -> URL? = { nil }

  public var position: Int? { slides.firstIndex { $0.id == current } }
  private func refresh() {
    if frozen { return }
    let p = position, s = p.map { slides[$0] }
    if s != shown { shown = s }
    let new = SlidePage.page(s, css: css, number: (p ?? 0) + 1) { [folder] name in folder().flatMap { try? Data(contentsOf: $0.appending(path: name)) } }
    if new != page { page = new }
  }
  private func update() { refresh(); changed() }

  public func show(_ id: String?) { if id == nil || slides.contains(where: { $0.id == id }) { current = id; update() } }
  private func next(_ by: Int) -> Int? {
    // from an empty screen, forward goes to the first slide
    var n = (position ?? (by > 0 ? -1 : slides.count)) + by
    if position == nil, by < 0 { return nil }
    while slides.indices.contains(n) { if !slides[n].isHidden { return n }; n += by }
    return nil
  }
  public func step(_ by: Int) { if let n = next(by) { show(slides[n].id) } }
  public func canStep(_ by: Int) -> Bool { next(by) != nil }
  public func freeze(_ on: Bool) { frozen = on; refresh() }
  public func remove(_ id: String) {
    guard let n = slides.firstIndex(where: { $0.id == id }) else { return }
    slides.remove(at: n)
    // nothing takes its place by itself: what comes next may not be for showing yet
    if current == id { current = nil }
    update()
  }

  // MARK: on disk

  /// what each file held when it was last written or read
  private var written: [String: Data] = [:]
  private struct Mine: Codable { var titles: [String: String] }

  /// Nothing is showing after this: slides of another meeting never go up by themselves.
  func load() {
    slides = []; css = SlidePage.starter; current = nil; frozen = false; written = [:]
    defer { refresh() }
    guard let f = folder(), let d = try? Data(contentsOf: f.appending(path: "deck.json")), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
    let titles = (o["keeperlive"] as? [String: Any])?["titles"] as? [String: String] ?? [:]
    written["deck.json"] = d
    if let d = try? Data(contentsOf: f.appending(path: "deck.css")) { css = String(decoding: d, as: UTF8.self); written["deck.css"] = d }
    for id in o["order"] as? [String] ?? [] where Slide.isID(id) && !slides.contains(where: { $0.id == id }) {
      guard let d = try? Data(contentsOf: f.appending(path: "slides/\(id).html")) else { continue }
      written["slides/\(id).html"] = d
      slides.append(Slide(id: id, title: titles[id] ?? id, html: Slide.section(String(decoding: d, as: UTF8.self), id: id)))
    }
  }
  func save(title: String) throws {
    guard let f = folder(), !slides.isEmpty || !written.isEmpty || css != SlidePage.starter else { return }
    // anything in the index that isn't ours stays as it is
    var o = written["deck.json"].flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
      ?? ["v": 5, "createdOnFiles": ["v": 1, "at": ISO8601DateFormatter().string(from: Date())] as [String: Any], "lists": "css", "format": ["v": 1, "shared": ["project/deck.css"]] as [String: Any]]
    o["title"] = title; o["order"] = slides.map(\.id); o["keeperlive"] = ["titles": Dictionary(slides.map { ($0.id, $0.title) }) { a, _ in a }]
    var files = ["deck.css": Data(css.utf8), "deck.json": try JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])]
    for s in slides { files["slides/\(s.id).html"] = Data(s.html.utf8) }
    try FileManager.default.createDirectory(at: f.appending(path: "slides"), withIntermediateDirectories: true)
    for (name, d) in files where written[name] != d { try d.write(to: f.appending(path: name), options: .atomic); written[name] = d }
    for name in written.keys where files[name] == nil { try? FileManager.default.removeItem(at: f.appending(path: name)); written[name] = nil }
  }
  public var files: [String] {
    guard let f = folder() else { return [] }
    return ["images", "fonts"].flatMap { d in ((try? FileManager.default.contentsOfDirectory(atPath: f.appending(path: d).path)) ?? []).filter { !$0.hasPrefix(".") }.sorted().map { "\(d)/\($0)" } }
  }

  // MARK: the AI

  func aiAdd(title: String, html: String, after: String?) throws -> Slide {
    try check(html)
    if slides.count >= Self.maxSlides { throw Meeting.Refusal(reason: "There are \(Self.maxSlides) slides already. Remove some first.") }
    var id = Slide.ownID(html) ?? ""
    while id.isEmpty || slides.contains(where: { $0.id == id }) { id = "s" + UUID().uuidString.prefix(3).lowercased() }
    let s = Slide(id: id, title: title, html: Slide.section(html, id: id))
    if let after { slides.insert(s, at: try index(after) + 1) } else { slides.append(s) }
    update()
    return s
  }
  func aiUpdate(_ id: String, title: String?, html: String?) throws {
    let n = try index(id)
    if let html { try check(html); slides[n].html = Slide.section(html, id: id) }
    if let title { slides[n].title = title }
    update()
  }
  func aiRemove(_ id: String) throws { _ = try index(id); remove(id) }
  func aiShow(_ id: String) throws { _ = try index(id); show(id) }
  func aiStyle(_ css: String) throws {
    try check(css)
    if css.lowercased().contains("</style") { throw Meeting.Refusal(reason: "css is plain CSS, with no tags.") }
    self.css = css; update()
  }
  /// `folder`: made if it wasn't there
  func aiAddFile(_ path: String, name: String?, folder: URL) throws -> SlideFile.Added {
    let a = try SlideFile.add(path, name: name, to: folder); update(); return a
  }
  private func index(_ id: String) throws -> Int {
    guard let n = slides.firstIndex(where: { $0.id == id }) else { throw Meeting.Refusal(reason: "There is no slide \(id). The user may have removed it.") }
    return n
  }
  private func check(_ html: String) throws { if html.utf8.count > Self.maxHTML { throw Meeting.Refusal(reason: "That is too long: \(Self.maxHTML / 1000) KB at most.") } }
}
