// Claude starts this for its KeeperLive entry. It passes tool calls to the open app and says so when the app isn't open,
// so the entry never shows as broken in sessions that have nothing to do with a meeting.
import Foundation
import KeeperCore

let out = NSLock()
@Sendable func say(_ d: Data) { out.lock(); FileHandle.standardOutput.write(d + Data([10])); out.unlock() }

let described = MCPServer(meeting: Meeting(root: nil))

@Sendable func forward(_ body: Data, id: Any) async -> Data {
  let config = URLSessionConfiguration.ephemeral
  config.timeoutIntervalForRequest = 150
  config.connectionProxyDictionary = [:]
  do {
    let o = try JSONSerialization.jsonObject(with: Data(contentsOf: LocalServer.config)) as? [String: Any]
    guard let s = (o?["mcpServers"] as? [String: Any])?["keeperlive"] as? [String: Any], let url = (s["url"] as? String).flatMap(URL.init(string:)) else { throw URLError(.badURL) }
    var r = URLRequest(url: url)
    r.httpMethod = "POST"; r.httpBody = body
    for (k, v) in s["headers"] as? [String: String] ?? [:] { r.setValue(v, forHTTPHeaderField: k) }
    let (d, answer) = try await URLSession(configuration: config).data(for: r)
    guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    return d
  } catch {
    let text = "KeeperLive isn't open on this Mac, or was just closed. Ask the user to open it, then call wait_for_updates again with no cursor."
    return try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": text]], "isError": true] as [String: Any]])
  }
}

for try await line in FileHandle.standardInput.bytes.lines {
  let body = Data(line.utf8)
  Task {
    if let m = try? JSONSerialization.jsonObject(with: body) as? [String: Any], m["method"] as? String == "tools/call", let id = m["id"] {
      say(await forward(body, id: id))
    } else if let d = await described.handle(body) { say(d) }
  }
}
