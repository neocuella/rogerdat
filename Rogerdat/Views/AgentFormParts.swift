import SwiftUI

/// Model dropdown shared by New Agent and Edit Agent: Default, the subscription's models, or a custom ID.
struct ModelPicker: View {
    var account: Account?
    @Binding var model: String          // "" = the CLI's default
    /// The effort level, for agents (nil = the model's default). Leave out to hide the effort choice.
    var effort: Binding<String?>? = nil
    @State private var models: [ModelOption] = []
    @State private var customModel = false
    @State private var loading = false

    var body: some View {
        if account?.provider == .opencode {
            groupedPicker
        } else {
            standardPicker
        }
        if let option = models.first(where: { $0.id == model }), !customModel, !option.detail.isEmpty {
            Text(option.detail).font(.caption).foregroundStyle(.secondary)
        } else if model.isEmpty && !customModel {
            Text(account?.provider == .opencode ? "Uses the default model set in OpenCode."
                                                : "Uses the model set for this subscription in the CLI.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if customModel {
            TextField("Model ID", text: $model, prompt: Text(account?.provider == .opencode ? "e.g. openrouter/anthropic/claude-sonnet-5.5"
                                                                                          : "e.g. claude-sonnet-5-5"))
        }
        // OpenCode models only take an effort when they list variants for it.
        if let effort, !(account?.provider == .opencode && (models.first { $0.id == model }?.efforts.isEmpty ?? true)) {
            effortPicker(effort)
        }
    }

    /// OpenCode: hundreds of models across providers, so one submenu per provider.
    private var groupedPicker: some View {
        let groups = Dictionary(grouping: models, by: { $0.group ?? "" })
        let current = customModel ? "Other…" : (models.first { $0.id == model }?.name ?? (model.isEmpty ? "Default" : model))
        return LabeledContent("Model") {
            Menu(current) {
                Button("Default") { customModel = false; model = "" }
                Divider()
                ForEach(groups.keys.sorted(), id: \.self) { group in
                    Menu(Self.providerName(group)) {
                        ForEach(groups[group] ?? []) { option in
                            Button(option.name) { customModel = false; model = option.id }
                        }
                    }
                }
                Divider()
                Button("Other…") { customModel = true }
            }
            .fixedSize()
            .disabled(loading && models.isEmpty)
        }
        .task(id: account?.id) { await load() }
        .onChange(of: model) { keepEffortValid() }
    }

    /// "openrouter" → "OpenRouter", "opencode-go" → "OpenCode Go".
    static func providerName(_ id: String) -> String {
        let known = ["opencode": "OpenCode", "opencode-go": "OpenCode Go", "openrouter": "OpenRouter", "openai": "OpenAI",
                     "anthropic": "Anthropic", "nvidia": "Nvidia", "zenmux": "ZenMux", "cerebras": "Cerebras",
                     "tokenrouter": "TokenRouter", "google": "Google", "groq": "Groq", "xai": "xAI", "deepseek": "DeepSeek"]
        return known[id] ?? id.split(separator: "-").map { $0.capitalized }.joined(separator: " ")
    }

    private var standardPicker: some View {
        Picker("Model", selection: Binding(
            get: { customModel ? "__custom" : model },
            set: { value in
                customModel = value == "__custom"
                if !customModel { model = value }
            })
        ) {
            Text("Default").tag("")
            if !models.isEmpty { Divider() }
            ForEach(models.filter { !$0.earlier }) { option in
                Text(option.name).tag(option.id)
            }
            let earlier = models.filter(\.earlier)
            if !earlier.isEmpty {
                Section("Earlier versions") {
                    ForEach(earlier) { option in Text(option.name).tag(option.id) }
                }
            }
            Divider()
            Text("Other…").tag("__custom")
        }
        .disabled(loading && models.isEmpty)
        .task(id: account?.id) { await load() }
        .onChange(of: model) { keepEffortValid() }
    }

    /// The levels the chosen model takes; Default uses the model's own level.
    @ViewBuilder
    private func effortPicker(_ effort: Binding<String?>) -> some View {
        let option = models.first { $0.id == model }
        // Default model or a custom ID: offer every level the CLI knows; it lowers one a model can't do.
        let levels = option?.efforts.nonEmptyArray ?? (account?.provider == .codex
            ? ["low", "medium", "high", "xhigh", "max"] : ["low", "medium", "high", "xhigh", "max"])
        Picker("Effort", selection: Binding(get: { effort.wrappedValue ?? "" },
                                           set: { effort.wrappedValue = $0.isEmpty ? nil : $0 })) {
            Text(option?.defaultEffort.map { "Default (\(ModelCatalog.effortNames[$0] ?? $0))" } ?? "Default").tag("")
            Divider()
            ForEach(levels, id: \.self) { level in
                Text(ModelCatalog.effortNames[level] ?? level.capitalized).tag(level)
            }
        }
        Text("How long it thinks before answering. Higher is more thorough, slower and uses more of the limits.")
            .font(.caption).foregroundStyle(.secondary)
    }

    /// A level the newly picked model doesn't take goes back to its default.
    private func keepEffortValid() {
        guard let effort, let level = effort.wrappedValue,
              let option = models.first(where: { $0.id == model }), !option.efforts.isEmpty,
              !option.efforts.contains(level) else { return }
        effort.wrappedValue = nil
    }

    private func load() async {
        models = []
        guard let account else { return }
        loading = true
        models = await ModelCatalog.models(for: account)
        loading = false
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

private extension Array {
    var nonEmptyArray: Self? { isEmpty ? nil : self }
}
