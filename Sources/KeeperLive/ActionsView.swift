import KeeperCore
import SwiftUI

/// The private list the person and their AI both write in.
struct ActionsView: View {
  @ObservedObject var meeting: Meeting
  let problem: String?
  @FocusState private var focus: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Actions").font(.headline)
        Text("Private to you").foregroundStyle(.secondary)
        Spacer()
      }.padding(12)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          ForEach(ActionItem.Section.allCases, id: \.self, content: section)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
      }
      Divider()
      PresentationControls(deck: meeting.deck)
      Divider()
      connection
    }
    // an item left empty was never meant
    .onChange(of: focus) { old, _ in
      if let old, let i = meeting.items.first(where: { $0.id == old }), i.text.trimmingCharacters(in: .whitespaces).isEmpty { meeting.remove(old) }
    }
  }

  private func section(_ s: ActionItem.Section) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(s.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        Spacer()
        Button { focus = meeting.addItem(s) } label: { Image(systemName: "plus") }.buttonStyle(.borderless).accessibilityLabel("Add to \(s.title)")
      }
      ForEach(meeting.items.filter { $0.section == s }) { ItemRow(meeting: meeting, item: $0, focus: $focus) }
    }
  }

  private var connection: some View {
    TimelineView(.periodic(from: .now, by: 5)) { _ in
      HStack {
        let near = meeting.aiWaiting > 0 || (meeting.aiSeen.map { Date().timeIntervalSince($0) < 60 } ?? false)
        Circle().fill(near ? .green : .secondary).frame(width: 8, height: 8).accessibilityHidden(true)
        Text(problem ?? (near ? "Your AI is following" : SetUpClaude.needed ? "No AI here yet. To add yours, choose Set Up Claude in the KeeperLive menu." : "No AI here yet. Ask Claude to monitor this call.")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Spacer()
      }.padding(12).help("A green dot beside a line in the transcript means your AI has received it.")
    }
  }
}

private struct ItemRow: View {
  let meeting: Meeting
  let item: ActionItem
  var focus: FocusState<String?>.Binding
  @State private var hovering = false

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Toggle("Done", isOn: Binding(get: { item.done }, set: { meeting.setDone(item.id, $0) })).toggleStyle(.checkbox).labelsHidden()
      TextField("New item", text: Binding(get: { item.text }, set: { meeting.edit(item.id, text: $0) }), axis: .vertical)
        .textFieldStyle(.plain).focused(focus, equals: item.id)
        .strikethrough(item.done).foregroundStyle(item.done ? .secondary : .primary)
        .onSubmit { focus.wrappedValue = nil }
      if item.byAI { Image(systemName: "sparkles").font(.caption).foregroundStyle(.tertiary).help("Added by your AI").accessibilityLabel("Added by your AI") }
      Button { meeting.remove(item.id) } label: { Image(systemName: "xmark") }
        .buttonStyle(.borderless).opacity(hovering ? 1 : 0).accessibilityLabel("Remove")
    }
    .onHover { hovering = $0 }
  }
}
