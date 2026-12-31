import SwiftUI

/// Adds and removes a photo's keywords, which Immich keeps as tags.
struct KeywordSheet: View {
    let client: ImmichClient
    let asset: String
    let changed: ([ImmichTag]) -> Void

    @State private var applied: [ImmichTag]
    @State private var all: [ImmichTag] = []
    @State private var name = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(client: ImmichClient, asset: String, applied: [ImmichTag], changed: @escaping ([ImmichTag]) -> Void) {
        self.client = client
        self.asset = asset
        self.changed = changed
        _applied = State(initialValue: applied)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("New Keyword", text: $name)
                        .submitLabel(.done)
                        .onSubmit(add)
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
                Section {
                    ForEach(choices) { tag in
                        let on = applied.contains { $0.id == tag.id }
                        Button { toggle(tag, !on) } label: {
                            HStack {
                                Text(tag.value).foregroundStyle(.primary)
                                Spacer()
                                if on { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Keywords")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done", systemImage: "checkmark") {
                    add()
                    dismiss()
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            do { all = try await client.allKeywords() } catch { self.error = error.localizedDescription }
        }
    }

    private var choices: [ImmichTag] {
        (all + applied.filter { tag in !all.contains { $0.id == tag.id } })
            .sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
    }

    private func add() {
        let text = name.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        name = ""
        Task {
            do {
                guard let tag = try await client.keyword(named: text) else { return }
                if !all.contains(where: { $0.id == tag.id }) { all.append(tag) }
                toggle(tag, true)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func toggle(_ tag: ImmichTag, _ on: Bool) {
        Task {
            do {
                try await client.setKeyword(tag.id, on: asset, on)
                applied.removeAll { $0.id == tag.id }
                if on { applied.append(tag) }
                error = nil
                changed(applied)
            } catch { self.error = error.localizedDescription }
        }
    }
}
