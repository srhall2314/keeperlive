import CryptoKit
import Foundation
import Network
import Security

/// Sends a finished call to MeetKeeper, over the way in it has for any app: the person approves KeeperLive once in their
/// browser, for filing only, and each call goes up as a file with its summary beside it.
public actor MeetKeeper {
  public static let site = ProcessInfo.processInfo.environment["KEEPERLIVE_MEETKEEPER"].flatMap(URL.init(string:)) ?? URL(string: "https://meetkeeper.app")!
  static let maxSummary = 20_000

  public struct Sent: Equatable, Sendable { public let url: URL; public let meeting: String? }
  public enum Problem: LocalizedError, Equatable {
    case notConnected, declined, timedOut, said(String)
    public var errorDescription: String? {
      switch self {
      case .notConnected: "MeetKeeper needs you to connect again."
      case .declined: "Nothing was connected."
      case .timedOut: "The sign-in took too long. Try again."
      case .said(let s): s
      }
    }
  }
  struct Access: Codable, Equatable { var client: String, access: String, refresh: String, expires: Date }
  /// where the sign-in is kept: the Keychain, or memory in tests
  struct Vault: Sendable { var read: @Sendable () -> Access?; var write: @Sendable (Access?) throws -> Void }

  private let site: URL, vault: Vault
  public init() { site = Self.site; vault = .keychain(account: Self.site.host()! + (Self.site.port.map { ":\($0)" } ?? "")) }
  init(site: URL, vault: Vault) { self.site = site; self.vault = vault }

  public var isConnected: Bool { vault.read() != nil }

  // MARK: connecting

  /// `open` shows the approval page. Returns once the person has approved.
  public func connect(open: @Sendable (URL) -> Void) async throws {
    let back = Callback()
    let port = try await back.start()
    defer { back.stop() }
    // MeetKeeper lets an app on this Mac use whichever port is free, so the registered address has none
    let reg = try await call("mcp/register", type: "application/json", body: JSONSerialization.data(withJSONObject: [
      "client_name": "KeeperLive", "redirect_uris": ["http://127.0.0.1/meetkeeper"]] as [String: Any]))
    guard reg.status == 201, let client = reg.json["client_id"] as? String else { throw Self.problem(reg) }

    let verifier = Self.random(), state = Self.random(), redirect = "http://127.0.0.1:\(port)/meetkeeper"
    var page = URLComponents(url: site.appending(path: "mcp/authorize"), resolvingAgainstBaseURL: false)!
    page.queryItems = [("response_type", "code"), ("client_id", client), ("redirect_uri", redirect), ("scope", "file"), ("state", state),
                       ("code_challenge", Self.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))), ("code_challenge_method", "S256")].map { URLQueryItem(name: $0, value: $1) }
    open(page.url!)
    let code = try await back.code(state: state)
    let r = try await form("mcp/token", ["grant_type": "authorization_code", "client_id": client, "code": code, "redirect_uri": redirect, "code_verifier": verifier])
    guard r.status == 200, let a = Self.access(r.json, client: client) else { throw Self.problem(r) }
    guard (r.json["scope"] as? String ?? "file").split(separator: " ").contains("file") else { throw Problem.said("MeetKeeper needs the filing permission to take a transcript. Connect again and leave it ticked.") }
    try vault.write(a)
  }

  public func disconnect() async {
    if let a = vault.read() { _ = try? await form("mcp/revoke", ["client_id": a.client, "token": a.refresh]) }
    try? vault.write(nil)
  }

  private func token(renew: Bool = false) async throws -> String {
    guard let a = vault.read() else { throw Problem.notConnected }
    if !renew, a.expires > Date().addingTimeInterval(60) { return a.access }
    let r = try await form("mcp/token", ["grant_type": "refresh_token", "client_id": a.client, "refresh_token": a.refresh])
    if r.status == 400 || r.status == 401 { try? vault.write(nil); throw Problem.notConnected }
    guard r.status == 200, let new = Self.access(r.json, client: a.client) else { throw Self.problem(r) }
    try vault.write(new)
    return new.access
  }

  // MARK: sending

  public func send(_ c: CallFile, name: String) async throws -> Sent {
    var file = c; file.sent = nil; file.summaryEdited = nil
    var fields = [("source", "keeperlive"), ("externalId", c.id), ("start", c.start)]
    if let t = c.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { fields.append(("title", t)) }
    if let s = c.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { fields.append(("summary", String(s.prefix(Self.maxSummary)))) }
    let boundary = "keeperlive-\(UUID().uuidString)"
    let body = Self.multipart(fields, file: try file.encoded(), name: name, boundary: boundary)
    func post(_ t: String) async throws -> Answer {
      try await call("api/v1/transcripts/file", type: "multipart/form-data; boundary=\(boundary)", body: body, bearer: t)
    }
    var r = try await post(token())
    if r.status == 401 { r = try await post(token(renew: true)) }
    if r.status == 401 || r.status == 403 { try? vault.write(nil); throw Problem.notConnected }
    guard r.status == 200 || r.status == 201, let id = r.json["id"] as? Int else { throw Self.problem(r) }
    return Sent(url: site.appending(path: "recordings/\(id)"), meeting: (r.json["matched"] as? [String: Any])?["title"] as? String)
  }

  static func multipart(_ fields: [(String, String)], file: Data, name: String, boundary: String) -> Data {
    var d = Data()
    for (k, v) in fields { d += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n".utf8) }
    d += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: application/json\r\n\r\n".utf8)
    return d + file + Data("\r\n--\(boundary)--\r\n".utf8)
  }

  // MARK: the wire

  struct Answer { let status: Int; let json: [String: Any] }
  private static let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 60
    return URLSession(configuration: c)
  }()

  private func call(_ path: String, type: String, body: Data, bearer: String? = nil) async throws -> Answer {
    var r = URLRequest(url: site.appending(path: path))
    r.httpMethod = "POST"; r.httpBody = body
    r.setValue(type, forHTTPHeaderField: "Content-Type")
    if let bearer { r.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
    let (d, a) = try await Self.session.data(for: r)
    return Answer(status: (a as? HTTPURLResponse)?.statusCode ?? 0, json: (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:])
  }
  private func form(_ path: String, _ fields: [String: String]) async throws -> Answer {
    var ok = CharacterSet.alphanumerics; ok.insert(charactersIn: "-._~")
    let body = fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: ok)!)" }.joined(separator: "&")
    return try await call(path, type: "application/x-www-form-urlencoded", body: Data(body.utf8))
  }
  private static func problem(_ a: Answer) -> Problem {
    // {"error": "a sentence"} from the upload, {"error": "a_code", "error_description": …} from the sign-in
    let s = a.json["error_description"] as? String ?? a.json["error"] as? String
    return .said(s ?? "MeetKeeper couldn't take it (\(a.status)). Try again in a minute.")
  }
  private static func access(_ o: [String: Any], client: String) -> Access? {
    guard let a = o["access_token"] as? String, let r = o["refresh_token"] as? String else { return nil }
    return Access(client: client, access: a, refresh: r, expires: Date().addingTimeInterval(o["expires_in"] as? Double ?? 3600))
  }
  private static func random() -> String {
    var b = [UInt8](repeating: 0, count: 32)
    precondition(SecRandomCopyBytes(kSecRandomDefault, b.count, &b) == errSecSuccess)
    return base64url(Data(b))
  }
  private static func base64url(_ d: Data) -> String {
    d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
  }
}

extension MeetKeeper.Vault {
  static func keychain(account: String) -> Self {
    let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "KeeperLive MeetKeeper", kSecAttrAccount as String: account]
    let boxed = NSDictionary(dictionary: item)
    nonisolated(unsafe) let q = boxed
    return .init(read: {
      var out: AnyObject?
      let find = NSMutableDictionary(dictionary: q); find[kSecReturnData] = true
      guard SecItemCopyMatching(find, &out) == errSecSuccess, let d = out as? Data else { return nil }
      return try? JSONDecoder().decode(MeetKeeper.Access.self, from: d)
    }, write: { a in
      guard let a else { SecItemDelete(q); return }
      let value = [kSecValueData as String: try JSONEncoder().encode(a)] as NSDictionary
      var status = SecItemUpdate(q, value)
      if status == errSecItemNotFound {
        let new = NSMutableDictionary(dictionary: q); new.addEntries(from: value as! [AnyHashable: Any])
        status = SecItemAdd(new, nil)
      }
      if status != errSecSuccess { throw MeetKeeper.Problem.said("The MeetKeeper sign-in couldn't be saved in your Keychain (\(status)).") }
    })
  }
}

/// Hears the browser come back from the approval page. Listens on this Mac only, for one sign-in.
final class Callback: @unchecked Sendable {
  private let queue = DispatchQueue(label: "keeperlive.callback")
  private var listener: NWListener?
  private var state = "", waiting: CheckedContinuation<String, Error>?, early: Result<String, Error>?

  func start() async throws -> UInt16 {
    let p = NWParameters.tcp
    p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let l = try NWListener(using: p)
    listener = l
    l.newConnectionHandler = { [weak self] c in guard let self else { return }; c.start(queue: self.queue); self.read(c, Data()) }
    return try await withCheckedThrowingContinuation { k in
      // only used on `queue`
      final class Once: @unchecked Sendable { var k: CheckedContinuation<UInt16, Error>?; init(_ k: CheckedContinuation<UInt16, Error>) { self.k = k } }
      let once = Once(k)
      l.stateUpdateHandler = { s in
        switch s {
        case .ready: once.k?.resume(returning: l.port!.rawValue); once.k = nil
        case .failed(let e): once.k?.resume(throwing: e); once.k = nil
        case .cancelled: once.k?.resume(throwing: CancellationError()); once.k = nil
        default: break
        }
      }
      l.start(queue: queue)
    }
  }
  func stop() { queue.async { self.listener?.cancel(); self.listener = nil } }

  func code(state: String, within: TimeInterval = 600) async throws -> String {
    queue.asyncAfter(deadline: .now() + within) { [weak self] in self?.end(.failure(MeetKeeper.Problem.timedOut)) }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { k in
        queue.async { self.state = state; if let e = self.early { k.resume(with: e) } else { self.waiting = k } }
      }
    } onCancel: { queue.async { self.end(.failure(CancellationError())) } }
  }
  private func end(_ r: Result<String, Error>) {
    if early != nil { return }
    early = r; waiting?.resume(with: r); waiting = nil
  }

  private func read(_ c: NWConnection, _ had: Data) {
    switch LocalServer.parse(had) {
    case .bad: c.cancel()
    case .needMore:
      c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, _, e in
        guard let self, let d, !d.isEmpty, e == nil else { c.cancel(); return }
        self.read(c, had + d)
      }
    case .request(let r, _):
      let u = URLComponents(string: r.path), q = Dictionary((u?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
      // anything that doesn't know the secret of this sign-in is somebody else
      guard r.method == "GET", u?.path == "/meetkeeper", !state.isEmpty, q["state"] == state else { answer(c, "404 Not Found", "Not found."); return }
      if let code = q["code"], !code.isEmpty { answer(c, "200 OK", "KeeperLive is connected to MeetKeeper. You can close this page."); end(.success(code)) }
      else { answer(c, "200 OK", "Nothing was connected. You can close this page."); end(.failure(MeetKeeper.Problem.declined)) }
    }
  }
  private func answer(_ c: NWConnection, _ status: String, _ text: String) {
    let page = Data("<!doctype html><meta charset=utf-8><title>KeeperLive</title><body style=\"font: 17px -apple-system; margin: 80px auto; max-width: 28em; text-align: center; color-scheme: light dark\"><p>\(text)</p>".utf8)
    let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
    c.send(content: Data(head.utf8) + page, completion: .contentProcessed { _ in c.cancel() })
  }
}
