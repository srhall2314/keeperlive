import Foundation

/// A finished call as one JSON file, beside its transcript, for MeetKeeper or anything else that reads transcripts.
/// Nothing private goes in: no Actions, no typed notes, no replies from the AI.
public struct CallFile: Codable, Equatable, Sendable {
  public struct Segment: Codable, Equatable, Sendable {
    /// milliseconds from the start of the call
    public var start: Int, end: Int
    public var text: String
  }
  /// stays the same however often the call is sent, so it is updated there and never doubled
  public var id: String
  /// ISO 8601
  public var start: String
  public var title: String?
  public var summary: String?
  /// the person has changed the summary: the AI leaves it alone
  public var summaryEdited: Bool?
  public var segments: [Segment]
  /// where it is in MeetKeeper, once sent
  public var sent: String?

  public init(started: Date, lines: [Line]) {
    id = UUID().uuidString.lowercased()
    start = ISO8601DateFormatter().string(from: started)
    segments = lines.map { Segment(start: Int(max(0, $0.startMs)), end: Int(max(0, $0.endMs)), text: $0.text) }
  }

  static func url(transcript: String, folder: URL) -> URL { folder.appending(path: (transcript as NSString).deletingPathExtension + ".json") }
  public func encoded() throws -> Data {
    let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try e.encode(self)
  }
}
