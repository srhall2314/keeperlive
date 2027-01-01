import KeeperCore
import SwiftUI

/// What goes to MeetKeeper, to look over before it goes.
struct SendView: View {
  @ObservedObject var meeting: Meeting
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  private enum Step: Equatable { case checking, connect, approving, ready, sending, sent(MeetKeeper.Sent) }
  @State private var step = Step.checking
  @State private var problem: String?
  @State private var work: Task<Void, Never>?
  private static let link = MeetKeeper()

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Send to MeetKeeper").font(.title3.bold())
      if case .sent(let s) = step {
        Text(s.meeting.map { "Sent, and matched to \u{201C}\($0)\u{201D}." } ?? "Sent. It didn't match a meeting on your calendar, so you can pick one in MeetKeeper.")
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text("The transcript goes with the title and summary below. Actions and your notes stay on this Mac.")
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        TextField("Title", text: Binding(get: { meeting.call?.title ?? "" }, set: { meeting.setTitle($0) }), prompt: Text("Title (empty: the meeting's own)"))
          .textFieldStyle(.roundedBorder).labelsHidden()
        Text("Summary").font(.headline)
        TextEditor(text: Binding(get: { meeting.call?.summary ?? "" }, set: { meeting.editSummary($0) }))
          .font(.body).frame(minHeight: 160).padding(4)
          .overlay { RoundedRectangle(cornerRadius: 6).stroke(.quaternary) }
          .accessibilityLabel("Summary")
        Text((meeting.call?.summary ?? "").isEmpty
          ? "Your AI writes this after the call. If it's empty, MeetKeeper writes its own."
          : "If the client's group in MeetKeeper has a CRM connected, the summary goes there too.")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if step == .approving { HStack { ProgressView().controlSize(.small); Text("Approve KeeperLive in your browser.") } }
      if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
      HStack {
        if step == .ready { Button("Disconnect") { run { await Self.link.disconnect(); step = .connect } }.buttonStyle(.link).help("Sign KeeperLive out of MeetKeeper") }
        Spacer()
        if case .sent(let s) = step {
          Button("Open in MeetKeeper") { openURL(s.url) }
          Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        } else {
          Button("Cancel", role: .cancel) { work?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
          switch step {
          case .connect, .approving:
            Button("Connect MeetKeeper") { connect() }.keyboardShortcut(.defaultAction).disabled(step == .approving)
          default:
            Button(meeting.call?.sent == nil ? "Send" : "Send again") { send() }.keyboardShortcut(.defaultAction).disabled(step != .ready)
          }
        }
      }
    }
    .padding(20).frame(width: 480)
    .task { step = await Self.link.isConnected ? .ready : .connect }
    .onDisappear { work?.cancel() }
  }

  private func run(_ f: @escaping @MainActor () async throws -> Void) {
    problem = nil
    work = Task {
      do { try await f() } catch is CancellationError {} catch {
        if error as? MeetKeeper.Problem == .notConnected { step = .connect } else if step == .approving { step = .connect } else { step = .ready }
        problem = error.localizedDescription
      }
    }
  }
  private func connect() {
    step = .approving
    run { try await Self.link.connect { u in Task { @MainActor in
      // a test copy leaves the person's browser alone
      if Session.shared.isTest { print("approve", u.absoluteString); fflush(stdout) } else { NSWorkspace.shared.open(u) }
    } }; NSApp.activate(); step = .ready }
  }
  private func send() {
    guard let call = meeting.call, let name = meeting.callFileName else { return }
    step = .sending
    run { let s = try await Self.link.send(call, name: name); meeting.markSent(s.url, id: call.id); step = .sent(s) }
  }
}
