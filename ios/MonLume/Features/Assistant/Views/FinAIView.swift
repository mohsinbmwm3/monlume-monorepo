import SwiftUI

struct FinAIView: View {
    @Environment(AppStore.self) private var store
    @State private var showSettings = false
    @State private var question = ""
    @State private var thread: [(q: String, a: AssistantAnswer)] = []
    private let provider: AssistantProvider = DemoAssistant()

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    AssistantAvatar()
                    Text("Local demo assistant. It answers from your saved records using fixed calculations. No cloud AI is connected.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                }
            }
            Section("Suggested") {
                ForEach(DemoAssistant.suggestions, id: \.self) { s in
                    Button { ask(s) } label: { Label(s, systemImage: "sparkles") }
                }
            }
            ForEach(Array(thread.enumerated().reversed()), id: \.offset) { _, item in
                Section(item.q) {
                    Text(item.a.text)
                    if !item.a.sources.isEmpty {
                        DisclosureGroup("Sources") {
                            ForEach(item.a.sources, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                    if let l = item.a.limitations {
                        Label(l, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .readableWidth()
        .navigationTitle("Fin AI")
        .toolbar { OverflowMenu(showSettings: $showSettings) }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .safeAreaInset(edge: .bottom) {
            HStack {
                TextField("Ask about your money", text: $question)
                    .textFieldStyle(.roundedBorder).submitLabel(.send).onSubmit { ask(question) }
                Button { ask(question) } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("Send")
            }
            .padding()
            .frame(maxWidth: Theme.readableWidth)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
    }

    private func ask(_ q: String) {
        let t = q.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        thread.append((q: t, a: provider.answer(t, store: store)))
        question = ""
    }
}
