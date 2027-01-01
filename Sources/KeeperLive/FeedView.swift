import AppKit
import KeeperCore
import SwiftUI

/// The transcript, the person's notes and their AI's replies, as one text they can select across.
struct FeedView: NSViewRepresentable {
  let entries: [Session.Paragraph]
  let live: String
  /// said to the AI, with Pay attention on
  let liveAsked: Bool
  let marks: [Session.Mark]
  /// the newest event the AI has been given: what it has gets a dot
  let delivered: Int
  /// what is selected of the transcript: a range in each paragraph
  let onSelect: ([Session.Mark]) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    // the older text system, whose layout manager gives the frames for the tinted boxes
    let text = FeedText(usingTextLayoutManager: false)
    text.isEditable = false; text.isSelectable = true; text.drawsBackground = false
    text.textContainerInset = NSSize(width: 6, height: 16)
    text.isVerticallyResizable = true; text.autoresizingMask = .width
    text.textContainer?.widthTracksTextView = true
    text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    text.delegate = context.coordinator
    let scroll = NSScrollView()
    scroll.documentView = text; scroll.hasVerticalScroller = true; scroll.drawsBackground = false
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    let c = context.coordinator, text = scroll.documentView as! NSTextView
    c.onSelect = onSelect
    guard let store = text.textStorage, c.entries != entries || c.live != live || c.liveAsked != liveAsked || c.marks != marks || entries.contains(where: { ($0.seq <= delivered) != ($0.seq <= c.delivered) }) else { return }
    let clip = scroll.contentView.bounds
    let atEnd = clip.maxY >= text.frame.height - 40

    // only what changed is replaced, so a selection further up stays
    var same = 0
    while same < min(entries.count, c.entries.count), entries[same] == c.entries[same], (entries[same].seq <= delivered) == (entries[same].seq <= c.delivered),
          marks.filter({ $0.entry == entries[same].id }) == c.marks.filter({ $0.entry == entries[same].id }) { same += 1 }
    let from = same < c.starts.count ? c.starts[same].at : (c.liveAt ?? store.length)
    var starts = Array(c.starts[..<same]), add = NSMutableAttributedString()
    for e in entries[same...] {
      let (s, lead) = Self.render(e, marks.filter { $0.entry == e.id }, received: e.seq <= delivered)
      starts.append(.init(at: from + add.length, textAt: from + add.length + lead, length: (e.text as NSString).length, entry: e))
      add.append(s)
    }
    let liveAt = from + add.length
    if !live.isEmpty { add.append(NSAttributedString(string: "\t" + live + "\n", attributes: Self.base(liveAsked ? .systemPurple.withAlphaComponent(0.75) : .secondaryLabelColor))) }
    let selected = text.selectedRange()
    c.updating = true
    store.replaceCharacters(in: NSRange(location: from, length: store.length - from), with: add)
    // a passage just marked shows its mark instead of the selection
    if marks.count > c.marks.count { text.setSelectedRange(NSRange(location: min(selected.location, store.length), length: 0)) }
    else if NSMaxRange(selected) <= store.length, selected.length > 0 { text.setSelectedRange(selected) }
    c.updating = false
    c.entries = entries; c.live = live; c.liveAsked = liveAsked; c.marks = marks; c.delivered = delivered; c.starts = starts; c.liveAt = liveAt
    if atEnd { text.layoutManager?.ensureLayout(for: text.textContainer!); text.scrollToEndOfDocument(nil) }
  }

  /// the margin is inside the text, since nothing drawn outside it is sure to show
  private static let margin: CGFloat = 8, indent: CGFloat = 68 + margin
  private static func base(_ color: NSColor, boxed: Bool = false) -> [NSAttributedString.Key: Any] {
    let p = NSMutableParagraphStyle()
    p.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
    p.firstLineHeadIndent = margin; p.headIndent = indent; p.tailIndent = -margin; p.lineSpacing = 3; p.paragraphSpacing = 12
    if boxed { p.paragraphSpacingBefore = 8; p.paragraphSpacing = 20; p.tailIndent = -margin * 2 }
    return [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: color, .paragraphStyle: p]
  }

  /// the entry's text, and where its words begin in it
  private static func render(_ e: Session.Paragraph, _ marks: [Session.Mark], received: Bool) -> (NSAttributedString, Int) {
    let color: NSColor, lead: String
    switch e.kind {
    case .speech: color = e.asked ? .systemPurple : .labelColor; lead = TranscriptFile.stamp(e.startMs)
    case .note: color = .controlAccentColor; lead = "You"
    case .ai: color = .labelColor; lead = "AI"
    }
    let dot = received ? " \u{25CF}" : ""
    // a line break inside a message stays in its paragraph
    let words = e.text.replacingOccurrences(of: "\r\n", with: "\u{2028} ").replacingOccurrences(of: "\n", with: "\u{2028}")
    let s = NSMutableAttributedString(string: lead + dot + "\t" + words + "\n", attributes: base(color, boxed: e.kind == .ai))
    if e.kind == .ai { s.addAttribute(FeedText.boxed, value: e.id, range: NSRange(location: 0, length: s.length - 1)) }
    let n = (lead as NSString).length
    s.addAttributes([.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: e.kind == .speech ? .regular : .semibold),
                     .foregroundColor: e.kind == .ai || e.asked ? NSColor.systemPurple : e.kind == .speech ? .tertiaryLabelColor : color], range: NSRange(location: 0, length: n))
    let d = (dot as NSString).length
    if d > 0 { s.addAttributes([.font: NSFont.systemFont(ofSize: 6), .foregroundColor: NSColor.systemGreen, .baselineOffset: 1.5], range: NSRange(location: n, length: d)) }
    for m in marks where NSMaxRange(m.range) <= (words as NSString).length {
      s.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.35), range: NSRange(location: n + d + 1 + m.range.location, length: m.range.length))
    }
    return (s, n + d + 1)
  }

  /// draws a tinted box behind each reply
  final class FeedText: NSTextView {
    static let boxed = NSAttributedString.Key("keeperlive.boxed")
    override func drawBackground(in rect: NSRect) {
      super.drawBackground(in: rect)
      guard let store = textStorage, let lm = layoutManager, let tc = textContainer else { return }
      let o = textContainerOrigin
      let seen = lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc), actualGlyphRange: nil)
      store.enumerateAttribute(Self.boxed, in: seen) { value, r, _ in
        guard value != nil else { return }
        var whole = NSRange()
        store.attribute(Self.boxed, at: r.location, longestEffectiveRange: &whole, in: NSRange(location: 0, length: store.length))
        var box: NSRect?
        lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(forCharacterRange: whole, actualCharacterRange: nil)) { _, used, _, _, _ in box = box?.union(used) ?? used }
        guard let b = box else { return }
        NSColor.systemPurple.withAlphaComponent(0.2).setFill()
        NSBezierPath(roundedRect: NSRect(x: 7, y: b.minY + o.y - 7, width: bounds.width - 14, height: b.height + 14), xRadius: 8, yRadius: 8).fill()
      }
    }
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    struct Start { let at: Int, textAt: Int, length: Int, entry: Session.Paragraph }
    var entries: [Session.Paragraph] = [], live = "", liveAsked = false, marks: [Session.Mark] = [], delivered = 0, starts: [Start] = []
    var liveAt: Int?, updating = false
    var onSelect: ([Session.Mark]) -> Void = { _ in }

    func textViewDidChangeSelection(_ n: Notification) {
      guard !updating, let text = n.object as? NSTextView else { return }
      let sel = text.selectedRange()
      let picked = sel.length == 0 ? [] : starts.compactMap { s -> Session.Mark? in
        guard s.entry.kind == .speech else { return nil }
        let r = NSIntersectionRange(sel, NSRange(location: s.textAt, length: s.length))
        return r.length > 0 ? Session.Mark(entry: s.entry.id, range: NSRange(location: r.location - s.textAt, length: r.length)) : nil
      }
      DispatchQueue.main.async { self.onSelect(picked) }
    }
  }
}
