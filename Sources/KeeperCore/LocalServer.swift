import Foundation
import Network
import Security

/// A small HTTP server for the AI on this Mac. It listens on 127.0.0.1 only, so no other computer can reach it, and wants
/// a secret key, so no other user of this Mac or web page can read the meeting.
public final class LocalServer: @unchecked Sendable {
  public static let port: UInt16 = ProcessInfo.processInfo.environment["KEEPERLIVE_PORT"].flatMap(UInt16.init) ?? 47821
  static let maxBody = 1 << 20

  private let port: UInt16, key: String
  private let answer: @Sendable (Data) async -> Data?
  private let queue = DispatchQueue(label: "keeperlive.server")
  private var listener: NWListener?

  public init(port: UInt16 = LocalServer.port, key: String, answer: @escaping @Sendable (Data) async -> Data?) { self.port = port; self.key = key; self.answer = answer }

  /// `failed` hears why it can't listen, for example when the port is taken.
  public func start(failed: @escaping @Sendable (Error) -> Void) {
    do {
      let p = NWParameters.tcp
      p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
      p.allowLocalEndpointReuse = true
      let l = try NWListener(using: p)
      l.stateUpdateHandler = { if case .failed(let e) = $0 { failed(e) } }
      l.newConnectionHandler = { [weak self] c in guard let self else { return }; c.start(queue: self.queue); self.read(c, Data()) }
      listener = l
      l.start(queue: queue)
    } catch { failed(error) }
  }
  public func stop() { listener?.cancel(); listener = nil }

  struct Request { var method: String, path: String, headers: [String: String], body: Data }
  enum Parsed { case needMore, bad, request(Request, rest: Data) }

  static func parse(_ data: Data) -> Parsed {
    guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return data.count > 32_768 ? .bad : .needMore }
    var lines = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
    let first = lines.removeFirst().split(separator: " ")
    guard first.count == 3 else { return .bad }
    var headers: [String: String] = [:]
    for l in lines { if let c = l.firstIndex(of: ":") { headers[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces) } }
    if headers["transfer-encoding"] != nil { return .bad }
    guard let n = Int(headers["content-length"] ?? "0"), n >= 0, n <= maxBody else { return .bad }
    guard data.distance(from: end.upperBound, to: data.endIndex) >= n else { return .needMore }
    let to = data.index(end.upperBound, offsetBy: n)
    return .request(Request(method: String(first[0]), path: String(first[1]), headers: headers, body: Data(data[end.upperBound..<to])), rest: Data(data[to...]))
  }

  /// nil: allowed. Otherwise the status to refuse with.
  func refusal(_ r: Request) -> String? {
    // a web page reaching for this port sends its own Origin, or a Host that isn't this Mac
    if r.headers["origin"] != nil { return "403 Forbidden" }
    guard ["127.0.0.1:\(port)", "localhost:\(port)"].contains(r.headers["host"] ?? "") else { return "403 Forbidden" }
    let given = Array((r.headers["authorization"] ?? "").utf8), want = Array("Bearer \(key)".utf8)
    guard given.count == want.count, zip(given, want).reduce(0, { $0 | ($1.0 ^ $1.1) }) == 0 else { return "401 Unauthorized" }
    guard r.path == "/mcp" else { return "404 Not Found" }
    return r.method == "POST" ? nil : "405 Method Not Allowed"
  }

  private func read(_ c: NWConnection, _ had: Data) {
    switch Self.parse(had) {
    case .bad: send(c, "400 Bad Request", nil) { c.cancel() }
    case .request(let r, let rest):
      if let no = refusal(r) { send(c, no, nil) { c.cancel() }; return }
      Task {
        let out = await answer(r.body)
        self.queue.async { self.send(c, out == nil ? "202 Accepted" : "200 OK", out) { self.read(c, rest) } }
      }
    case .needMore:
      c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, done, e in
        guard let self, let d, !d.isEmpty, e == nil else { if done || e != nil { c.cancel() }; return }
        self.read(c, had + d)
      }
    }
  }

  private func send(_ c: NWConnection, _ status: String, _ body: Data?, then: @escaping @Sendable () -> Void) {
    let head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body?.count ?? 0)\r\nCache-Control: no-store\r\n\r\n"
    c.send(content: Data(head.utf8) + (body ?? Data()), completion: .contentProcessed { e in if e == nil { then() } else { c.cancel() } })
  }

  // MARK: the address and key, for keeperlive-mcp

  public static let config = ModelStore.folder.appending(path: "connection.json")

  /// Reads the key from the config file, or makes a key and the file, which only this user can read.
  public static func prepareConfig() throws -> String {
    let url = "http://127.0.0.1:\(port)/mcp"
    if let d = try? Data(contentsOf: config), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
       let s = (o["mcpServers"] as? [String: Any])?["keeperlive"] as? [String: Any], s["url"] as? String == url,
       let k = (s["headers"] as? [String: String])?["Authorization"], k.count > 40 { return String(k.dropFirst("Bearer ".count)) }
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
    let key = bytes.map { String(format: "%02x", $0) }.joined()
    let server: [String: Any] = ["type": "http", "url": url, "headers": ["Authorization": "Bearer \(key)"]]
    let data = try JSONSerialization.data(withJSONObject: ["mcpServers": ["keeperlive": server]], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    let fm = FileManager.default
    try fm.createDirectory(at: ModelStore.folder, withIntermediateDirectories: true)
    try? fm.removeItem(at: config)
    guard fm.createFile(atPath: config.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
    return key
  }
}
