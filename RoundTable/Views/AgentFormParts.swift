import SwiftUI

/// Model dropdown shared by New Agent and Edit Agent: Default, the subscription's models, or a custom ID.
struct ModelPicker: View {
    var account: Account?
    @Binding var model: String          // "" = the CLI's default
    @State private var models: [ModelOption] = []
    @State private var customModel = false

    var body: some View {
        Picker("Model", selection: Binding(
            get: { customModel ? "__custom" : model },
            set: { value in
                customModel = value == "__custom"
                if !customModel { model = value }
            })
        ) {
            Text("Default").tag("")
            if !models.isEmpty { Divider() }
            ForEach(models) { option in
                Text(option.name).tag(option.id)
            }
            Divider()
            Text("Other…").tag("__custom")
        }
        .task(id: account?.id) { await load() }
        if let option = models.first(where: { $0.id == model }), !customModel, !option.detail.isEmpty {
            Text(option.detail).font(.caption).foregroundStyle(.secondary)
        } else if model.isEmpty && !customModel {
            Text("Uses the model set for this subscription in the CLI.").font(.caption).foregroundStyle(.secondary)
        }
        if customModel {
            TextField("Model ID", text: $model, prompt: Text("e.g. claude-sonnet-5-5"))
        }
    }

    private func load() async {
        models = []
        guard let account else { return }
        models = await ModelCatalog.models(for: account)
        // A saved model this subscription doesn't list stays as a custom ID rather than being dropped.
        if !model.isEmpty && !models.contains(where: { $0.id == model }) { customModel = true }
    }
}

/// Color choice as a row of swatches.
struct ColorSwatches: View {
    @Binding var index: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<AgentPalette.count, id: \.self) { i in
                Button { index = i } label: {
                    Circle()
                        .fill(AgentPalette.colors[i].gradient)
                        .frame(width: 20, height: 20)
                        .overlay(Circle().strokeBorder(.white, lineWidth: index == i ? 2 : 0))
                        .shadow(color: index == i ? AgentPalette.colors[i].opacity(0.6) : .clear, radius: 3)
                }
                .buttonStyle(.plain)
                .help(AgentPalette.names[i])
            }
        }
    }
}

extension AppStore {
    /// Another agent whose name is one letter away from `name` (e.g. "Ana" vs "Anna"), which voice could confuse.
    func similarlyNamedAgent(to name: String, excluding id: UUID? = nil) -> AgentConfig? {
        let target = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard target.count >= 3 else { return nil }
        return agents.first { agent in
            guard agent.id != id else { return false }
            let other = agent.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return other != target && Self.editDistance(other, target) <= 1
        }
    }

    nonisolated static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = a[i - 1] == b[j - 1]
                    ? previous[j - 1]
                    : min(previous[j - 1], previous[j], current[j - 1]) + 1
            }
            previous = current
        }
        return previous[b.count]
    }
}
