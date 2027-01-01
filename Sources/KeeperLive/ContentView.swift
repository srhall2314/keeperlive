import KeeperCore
import SwiftUI

struct ContentView: View {
  @ObservedObject var session: Session
  @AppStorage("toldAboutConsent") private var toldAboutConsent = false
  @State private var askConsent = false
  @State private var note = ""
  @State private var sending = false

  var body: some View {
    VStack(spacing: 0) {
      MeetingBar(session: session, meeting: session.meeting)
      Divider()
      HSplitView {
        VStack(spacing: 0) {
          switch session.phase {
          case .needsModel, .downloading: ModelView(session: session)
          default: transcript
          }
          Divider()
          toAI
        }.frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        ActionsView(meeting: session.meeting, problem: session.connectionProblem)
          .frame(minWidth: 280, idealWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
      }
      if let p = session.problem { notice(p) { session.problem = nil } }
      if session.micRefused {
        HStack {
          Text("KeeperLive isn't allowed to use the microphone.")
          Spacer()
          Button("Open Settings") { session.openMicSettings() }
        }.padding(12).background(.quaternary)
      }
      if session.micSilent { notice("The microphone is on but silent. Check that it isn't muted.") }
      if session.phase == .listening, session.mic == nil, !session.paused { notice("Waiting for a microphone.") }
      Divider()
      controls
    }
    .frame(minWidth: 640, minHeight: 360)
    .onOpenURL { if $0.isFileURL { session.open($0) } }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in session.meeting.refreshList() }
    .sheet(isPresented: $sending) { SendView(meeting: session.meeting) }
    .alert("Before you start", isPresented: $askConsent) {
      Button("Start") { toldAboutConsent = true; session.start() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("KeeperLive writes down everything the microphone hears. Tell the people on the call, and get their consent where the law asks for it. The audio stays on this Mac and isn't saved. If you connect Claude, the transcript text goes to Anthropic.")
    }
  }

  private func notice(_ text: String, dismiss: (() -> Void)? = nil) -> some View {
    HStack {
      Text(text).fixedSize(horizontal: false, vertical: true)
      Spacer()
      if let dismiss { Button("Dismiss", action: dismiss) }
    }.padding(12).background(.quaternary)
  }

  private var transcript: some View {
    Feed(session: session, meeting: session.meeting)
      .overlay { if session.paragraphs.isEmpty, session.live.isEmpty { Text(empty).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(40) } }
  }

  /// everything that goes to the AI
  private var toAI: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField("Note or request to your AI", text: $note, axis: .vertical)
        .textFieldStyle(.plain).lineLimit(1...5)
        .onSubmit { session.note(note); note = "" }
      HStack {
        AttentionButton(session: session, meeting: session.meeting)
        if !session.selection.isEmpty {
          Button("Mark for AI", systemImage: "highlighter") { session.markSelection() }.help("Send the selected words to your AI")
        }
        Spacer()
      }.lineLimit(1).fixedSize(horizontal: false, vertical: true)
    }.padding(12)
  }
  private var empty: String {
    switch session.phase {
    case .loading: "Getting the speech model ready…"
    case .listening: "Listening. Words appear here as people talk."
    case .finishing: "Finishing…"
    default: session.started == nil ? "Press Start to transcribe what the microphone hears." : "Nothing was heard."
    }
  }

  private var controls: some View {
    HStack(spacing: 12) {
      Button {
        if session.phase == .listening { session.stop() }
        else if toldAboutConsent || session.isTest { session.start() }
        else { askConsent = true }
      } label: {
        Label(session.phase == .listening ? "Stop" : "Start", systemImage: session.phase == .listening ? "stop.fill" : "mic.fill").frame(minWidth: 70)
      }
      .controlSize(.large).buttonStyle(.borderedProminent).tint(session.phase == .listening ? .red : .accentColor)
      .disabled(session.phase != .ready && session.phase != .listening)
      .keyboardShortcut("r")

      if session.phase == .listening {
        Button(session.paused ? "Resume" : "Pause", systemImage: session.paused ? "play.fill" : "pause.fill") { session.togglePause() }
          .controlSize(.large).keyboardShortcut("p").help(session.paused ? "Turn the microphone back on" : "Turn the microphone off for a while")
      }
      SendButton(session: session, meeting: session.meeting) { sending = true }
      if session.paused { Text("Paused. The microphone is off.").foregroundStyle(.secondary) }
      else if session.phase == .listening, let started = session.started {
        Text(started, style: .timer).monospacedDigit()
        LevelBar(level: session.level)
        Text(session.mic ?? "").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
      } else if session.phase == .finishing { ProgressView().controlSize(.small); Text("Finishing…").foregroundStyle(.secondary) }
      HStack(spacing: 8) {
        if session.paragraphs.contains(where: { $0.kind == .speech }) {
          Button { session.copy() } label: { Image(systemName: "doc.on.doc") }.accessibilityLabel("Copy").help("Copy the transcript")
        }
      }.buttonStyle(.borderless)
      // the corner is the mode's alone, away from everything pressed during a call
      Spacer(minLength: 24)
      ModeButton(session: session, meeting: session.meeting)
    }
    .padding(12)
  }
}

private struct Feed: View {
  @ObservedObject var session: Session
  @ObservedObject var meeting: Meeting
  var body: some View {
    FeedView(entries: session.paragraphs, live: session.live, liveAsked: session.liveAsked, marks: session.marks, delivered: meeting.delivered) { session.selection = $0 }
  }
}

/// Which meeting this is, and the way to the others.
private struct MeetingBar: View {
  @ObservedObject var session: Session
  @ObservedObject var meeting: Meeting
  @State private var naming = false
  @State private var name = ""

  var body: some View {
    HStack(spacing: 8) {
      Menu {
        let planned = meeting.all.filter { $0.held == nil }, held = meeting.all.filter { $0.held != nil }
        if !planned.isEmpty { Section("Coming up") { ForEach(planned.prefix(20), content: item) } }
        if !held.isEmpty { Section("Held") { ForEach(held.prefix(15), content: item) } }
        Divider()
        Button("Show in Finder") { session.reveal() }.disabled(meeting.file == nil)
      } label: { Text(meeting.name ?? "New meeting").font(.headline).lineLimit(1).truncationMode(.middle) }
        .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true).layoutPriority(1).disabled(!session.canSwitch)
        .accessibilityLabel("Meeting").help("Open another meeting")
      Button { name = meeting.unnamed ? "" : meeting.name ?? ""; naming = true } label: { Image(systemName: "pencil") }
        .buttonStyle(.borderless).disabled(!session.canSwitch).accessibilityLabel("Name this meeting").help("Name this meeting")
        .popover(isPresented: $naming, arrowEdge: .bottom) {
          HStack {
            TextField("Name", text: $name, prompt: Text("Name this meeting")).textFieldStyle(.roundedBorder).labelsHidden().frame(width: 260).onSubmit(save)
            Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
          }.padding(12)
        }
      if let s = meeting.starts, meeting.transcript == nil { Text(Self.when(s)).foregroundStyle(.secondary).lineLimit(1).fixedSize() }
      Spacer(minLength: 0)
      Button("New meeting", systemImage: "square.and.pencil") { session.open(nil) }
        .fixedSize().keyboardShortcut("n").disabled(!session.canSwitch || (meeting.isEmpty && meeting.file == nil && session.paragraphs.isEmpty))
        .help("Put this meeting down, saved, and begin another")
    }.padding(.horizontal, 12).padding(.vertical, 8)
  }
  private func save() { if !name.trimmingCharacters(in: .whitespaces).isEmpty { session.rename(name); naming = false } }
  private func item(_ i: MeetingInfo) -> some View {
    Button { session.open(i.file) } label: {
      let t = [i.name, (i.held ?? i.starts).map(Self.when)].compactMap { $0 }.joined(separator: "  \u{00B7}  ")
      if i.id == meeting.id { Label(t, systemImage: "checkmark") } else { Text(t) }
    }
  }
  private static func when(_ d: Date) -> String {
    let time = d.formatted(date: .omitted, time: .shortened)
    if Calendar.current.isDateInToday(d) { return "Today \(time)" }
    if Calendar.current.isDateInTomorrow(d) { return "Tomorrow \(time)" }
    return d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) + " " + time
  }
}

private struct SendButton: View {
  @ObservedObject var session: Session
  @ObservedObject var meeting: Meeting
  let action: () -> Void
  var body: some View {
    if session.phase == .ready, let call = meeting.call {
      Button(call.sent == nil ? "Send to MeetKeeper" : "Sent to MeetKeeper", systemImage: call.sent == nil ? "paperplane" : "checkmark", action: action)
        .controlSize(.large).fixedSize().help("Send this call's transcript and summary to MeetKeeper")
    }
  }
}

/// Who can ask the AI for something: only the person, or anyone who says the keyword.
private struct ModeButton: View {
  let session: Session
  @ObservedObject var meeting: Meeting
  var body: some View {
    Button { session.togglePublic() } label: {
      Label(meeting.isPublic ? "Public" : "Private", systemImage: meeting.isPublic ? "person.2.fill" : "lock.fill")
        .lineLimit(1).fixedSize().padding(.horizontal, 10).padding(.vertical, 5)
        .foregroundStyle(meeting.isPublic ? Color.black : Color.primary)
        .background(meeting.isPublic ? Color.orange : Color.secondary.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
    }.buttonStyle(.plain)
      .keyboardShortcut("k", modifiers: [.command, .shift])
      .help(meeting.isPublic ? "Anyone on the call can say Kyle and ask your AI for things, including what only you can see. Press for Private (⇧⌘K)."
        : "Your AI acts only on Pay attention, passages you mark and notes you type. Press to let anyone who says Kyle ask it for things (⇧⌘K).")
  }
}

/// On, everything said counts as said to the AI, with no keyword.
private struct AttentionButton: View {
  let session: Session
  @ObservedObject var meeting: Meeting
  var body: some View {
    Button { session.toggleAttention() } label: {
      Label(meeting.attentive ? "Paying attention" : "Pay attention", systemImage: meeting.attentive ? "ear.fill" : "ear")
        .padding(.horizontal, 10).padding(.vertical, 5)
        .foregroundStyle(meeting.attentive ? Color.white : Color.primary)
        .background(meeting.attentive ? Color.purple : Color.secondary.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
    }.buttonStyle(.plain)
      .disabled(!meeting.listening || session.phase != .listening || session.paused)
      .keyboardShortcut("k").help("What you say while this is on goes to your AI as a request (⌘K)")
  }
}

private struct LevelBar: View {
  let level: Double
  var body: some View {
    Capsule().fill(.quaternary).frame(width: 60, height: 6)
      .overlay(alignment: .leading) { Capsule().fill(.green).frame(width: 60 * level, height: 6) }
      .animation(.linear(duration: 0.1), value: level)
      .accessibilityLabel("Microphone level").accessibilityValue("\(Int(level * 100)) percent")
  }
}

private struct ModelView: View {
  @ObservedObject var session: Session
  var body: some View {
    VStack(spacing: 14) {
      Text("KeeperLive needs its speech model").font(.title2)
      Text("It's a one-time download of about 530 MB. After that, transcription runs on this Mac, with no internet needed.")
        .foregroundStyle(.secondary).multilineTextAlignment(.center)
      if case .downloading(let p) = session.phase {
        ProgressView(value: p) { Text(p < 1 ? "Downloading, \(Int(p * 100))%" : "Checking the download…").monospacedDigit() }.frame(width: 260)
        Button("Cancel") { session.cancelInstall() }
      } else { Button("Download") { session.install() }.controlSize(.large).buttonStyle(.borderedProminent) }
    }
    .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
