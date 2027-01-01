import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture or font copied in beside the slides, so nothing is fetched while people are watching.
enum SlideFile {
  struct Added { var src: String; var width: Int?; var height: Int? }
  static let maxBytes = 60_000_000, maxSide = 2560

  static func add(_ path: String, name: String?, to folder: URL) throws -> Added {
    let from = URL(filePath: (path as NSString).expandingTildeInPath)
    func no(_ why: String) -> Meeting.Refusal { Meeting.Refusal(reason: "\(from.lastPathComponent): \(why)") }
    guard let size = ModelStore.size(from), let d = size <= maxBytes ? try? Data(contentsOf: from) : nil else { throw no("there is no such file, or it can't be read, or it is over 60 MB. Give a full path on this Mac.") }
    var base = ((name ?? from.lastPathComponent) as NSString).deletingPathExtension.replacingOccurrences(of: #"[^A-Za-z0-9_-]+"#, with: "-", options: .regularExpression)
    base = String(base.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(60)); if base.isEmpty { base = "picture" }
    let ext = from.pathExtension.lowercased()
    func put(_ d: Data, _ dir: String, _ ext: String) throws -> String {
      let f = folder.appending(path: dir); try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
      try d.write(to: f.appending(path: "\(base).\(ext)"), options: .atomic); return "\(dir)/\(base).\(ext)"
    }
    if ["ttf", "otf", "woff", "woff2"].contains(ext) {
      guard ["\0\u{1}\0\0", "OTTO", "true", "wOFF", "wOF2"].contains(where: { d.starts(with: Data($0.utf8)) }) else { throw no("that isn't a font.") }
      return Added(src: try put(d, "fonts", ext))
    }
    if ext == "svg" {
      guard String(decoding: d.prefix(4000), as: UTF8.self).contains("<svg") else { throw no("that isn't an SVG picture.") }
      return Added(src: try put(d, "images", ext))
    }
    guard let src = CGImageSourceCreateWithData(d as CFData, nil), let type = CGImageSourceGetType(src) as String?,
          let i = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxSide] as CFDictionary) else {
      throw no("that isn't a picture or font. Use png, jpg, heic, webp, gif, svg, ttf, otf or woff2.")
    }
    if type == UTType.gif.identifier { return Added(src: try put(d, "images", "gif"), width: i.width, height: i.height) }
    // written again, so where a photo was taken and the like doesn't come along
    let photo = type != UTType.png.identifier && opaque(i)
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, (photo ? UTType.jpeg : .png).identifier as CFString, 1, nil) else { throw no("it couldn't be converted.") }
    CGImageDestinationAddImage(dest, i, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw no("it couldn't be converted.") }
    return Added(src: try put(out as Data, "images", photo ? "jpg" : "png"), width: i.width, height: i.height)
  }

  /// Many photos come with an alpha channel that is full everywhere.
  private static func opaque(_ i: CGImage) -> Bool {
    if [CGImageAlphaInfo.none, .noneSkipLast, .noneSkipFirst].contains(i.alphaInfo) { return true }
    guard let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
    c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
    guard let d = c.data else { return false }
    return UnsafeRawBufferPointer(start: d, count: c.bytesPerRow * i.height).allSatisfy { $0 >= 254 }
  }

  static func type(_ name: String) -> String {
    switch (name as NSString).pathExtension.lowercased() {
    case "png": "image/png"; case "jpg", "jpeg": "image/jpeg"; case "gif": "image/gif"; case "webp": "image/webp"; case "svg": "image/svg+xml"
    case "woff2": "font/woff2"; case "woff": "font/woff"; case "otf": "font/otf"; default: "font/ttf"
    }
  }
}
