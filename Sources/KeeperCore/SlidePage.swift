import Foundation

/// The page around a slide: the fixed 1920 by 1080 canvas of Claude Slides, which the window scales to fit.
/// A slide can't run scripts or reach the web: the page forbids it, and the window has scripts off.
public enum SlidePage {
  public static let width = 1920.0, height = 1080.0
  /// what holds for every deck, before its own CSS
  static let base = """
    html, body { margin: 0; height: 100%; } body { display: flex; align-items: center; justify-content: center; overflow: hidden; }
    section { position: relative; box-sizing: border-box; flex: none; width: 1920px; height: 1080px; overflow: hidden; counter-increment: page; font: 400 32px/1.35 -apple-system, "Helvetica Neue", sans-serif; }
    h1, h2, h3, p, ul, ol { margin: 0; } h1, h2, h3 { font-weight: 600; line-height: 1.1; }
    h1 { font-size: 96px; } h2 { font-size: 64px; } h3 { font-size: 44px; } p { font-size: 32px; }
    :where(section div) { position: relative; } aside { display: none !important; }
    table { border-collapse: collapse; width: 100%; } th, td { text-align: left; padding: .35em .6em; border-bottom: 1px solid #8886; }
    x-shape { display: block; box-sizing: border-box; } x-shape[kind=rounded] { border-radius: 24px; } x-shape[kind=ellipse] { border-radius: 50%; }
    x-shape[kind=diamond] { clip-path: polygon(50% 0, 100% 50%, 50% 100%, 0 50%); }
    x-shape[kind=arrow-right] { clip-path: polygon(0 25%, 60% 25%, 60% 0, 100% 50%, 60% 100%, 60% 75%, 0 75%); }
    x-shape[kind=arrow-left] { clip-path: polygon(100% 25%, 40% 25%, 40% 0, 0 50%, 40% 100%, 40% 75%, 100% 75%); }
    x-shape[kind=arrow-up] { clip-path: polygon(25% 100%, 25% 40%, 0 40%, 50% 0, 100% 40%, 75% 40%, 75% 100%); }
    x-shape[kind=arrow-down] { clip-path: polygon(25% 0, 25% 60%, 0 60%, 50% 100%, 100% 60%, 75% 60%, 75% 0); }
    """
  /// the look of a deck nobody has styled yet, so a slide asked for on a call is right at once
  static let starter = """
    :root { --ink: #1c2430; --soft: #5b6675; --line: #d9dee5; --tint: #eef2f8; --paper: #fcfcfd; --accent: #1f5fd0; }
    section { padding: 112px 128px; display: flex; flex-direction: column; gap: 48px; background: var(--paper); color: var(--ink); }
    section.center { justify-content: center; align-items: center; text-align: center; }
    section.accent { background: var(--accent); color: #fcfcfd; }
    h1 { font-size: 88px; font-weight: 700; letter-spacing: -1px; } .center h1 { font-size: 136px; }
    h2 { font-size: 52px; } h3 { font-size: 44px; }
    p, ul, ol { font-size: 42px; line-height: 1.35; } ul, ol { padding-left: 1.1em; } li { margin: 14px 0; } li::marker { color: var(--accent); }
    table { font-size: 36px; } th { color: var(--soft); }
    .soft { color: var(--soft); } .small { font-size: 30px; }
    .cols { display: grid; grid-template-columns: repeat(3, 1fr); gap: 48px; } .cols.two { grid-template-columns: repeat(2, 1fr); }
    .card { background: var(--tint); border-radius: 24px; padding: 44px 48px; box-sizing: border-box; } .card ul, .card p { font-size: 36px; }
    .card .big, .big { font-size: 128px; line-height: 1.1; font-weight: 700; white-space: nowrap; color: var(--accent); }
    .photo { position: absolute; left: 0; top: 0; width: 1920px; height: 1080px; object-fit: cover; }
    """
  /// what the AI is told it can use
  static let howTo = """
    Slides are in the Claude Slides format: each is one <section> of plain HTML on a fixed 1920x1080 canvas, and css is the deck's shared deck.css. Work in px at that size, with text at 28px or more: people read it in a video call window. A deck starts with a plain look, so a quick slide needs only a <section> with h1, h2, p, ul, ol or table; class "center" on the section is for a title or one statement, and "accent" makes it solid color. Inside: "cols" (three equal columns; "cols two" for two), "card", "big" for one large number, "soft", "small", and "photo" on an img, first in the section, for a full background picture. For a deck that matters, write css of your own: set colors as variables, fonts and backgrounds once for the whole deck, from the client's brand guide if there is one. It replaces the css that was there, starter classes too. Any font on this Mac works by name. Draw charts and diagrams as inline svg. Pictures and other fonts: give their paths in files, then use the src it returns, such as <img src="images/logo.png">, or @font-face with url(fonts/x.woff2) in css. Speaker notes for the user go in one <aside>, last in the section: only the user sees them. Scripts, web addresses, x-embed, x-icon and x-connector don't show here, and fragments show all at once. One idea a slide, few words.
    """

  private static let ref = try! NSRegularExpression(pattern: #"(?<=["'(])(images|fonts)/[A-Za-z0-9_-]+\.[A-Za-z0-9]+(?=["')])"#)
  /// `file`: what is in one of the deck's own files. Pictures and fonts go into the page, which then needs nothing else.
  static func page(_ s: Slide?, css: String = "", number: Int = 1, file: (String) -> Data? = { _ in nil }) -> String {
    var body = "<style>\(css)</style></head><body style=\"counter-reset: page \(number - 1)\">" + (s?.html ?? "")
    for m in ref.matches(in: body, range: NSRange(body.startIndex..., in: body)).reversed() {
      let r = Range(m.range, in: body)!, name = String(body[r])
      if let d = file(name) { body.replaceSubrange(r, with: "data:\(SlideFile.type(name));base64,\(d.base64EncodedString())") }
    }
    return """
      <!doctype html><html><head><meta charset="utf-8">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; form-action 'none'; base-uri 'none'">
      <style>\(base)</style>
      """ + body + "</body></html>"
  }
  /// Run by the app after a slide is in: the edges take the slide's color, and a slide with too much on it is made smaller.
  public static let fit = """
    (() => { const s = document.querySelector('section'); if (!s) return 1;
    s.removeAttribute('hidden'); s.querySelectorAll('.fragment').forEach(e => e.classList.add('visible'));
    document.documentElement.style.background = getComputedStyle(s).backgroundColor;
    const pad = parseFloat(getComputedStyle(s).paddingBottom) / 2;
    const flow = [...s.children].filter(e => { const c = getComputedStyle(e); return c.position !== 'absolute' && c.display !== 'none'; });
    const over = () => s.scrollHeight > s.clientHeight + 1 || s.scrollWidth > s.clientWidth + 1 || flow.some(e => e.offsetTop + e.offsetHeight > s.clientHeight - pad);
    let k = 1; while (k > 0.4 && over()) { k -= 0.04; s.style.zoom = k; s.style.width = 1920 / k + 'px'; s.style.height = 1080 / k + 'px'; } return k; })()
    """
}
