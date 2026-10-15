import AppKit
import SwiftUI

extension Provider {
    /// The command-line tool behind the subscription.
    var toolName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex CLI"
        case .opencode: "OpenCode"
        }
    }
    var company: String {
        switch self {
        case .claude: "Anthropic"
        case .codex: "OpenAI"
        case .opencode: "OpenCode"
        }
    }
}

/// Shown while adding a subscription when its tool isn't on this Mac: one button installs it,
/// with progress, and a plain message plus a fallback if it fails. Nothing once it's installed.
struct ToolSetup: View {
    @Environment(AppStore.self) private var store
    var provider: Provider

    var body: some View {
        let tools = store.tools
        switch tools.state(provider) {
        case .installed:
            EmptyView()
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking for \(provider.toolName)…").foregroundStyle(.secondary)
            }
            .font(.callout)
        case .missing:
            GroupBox {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(provider.toolName) isn't on this Mac yet").fontWeight(.medium)
                        Text("Round Table runs \(provider.displayName) agents through it. It installs in about a minute "
                             + "from \(provider.company)'s official installer, with no password needed.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Install \(provider.toolName)") { Task { await tools.install(provider) } }
                            .buttonStyle(.borderedProminent)
                            .padding(.top, 2)
                    }
                    Spacer(minLength: 0)
                }
                .padding(4)
            }
        case .installing(let step):
            GroupBox {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Installing \(provider.toolName)…").fontWeight(.medium)
                        Text(step).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                            .contentTransition(.opacity)
                            .animation(.smooth, value: step)
                    }
                    Spacer(minLength: 0)
                }
                .padding(4)
            }
        case .failed(let message):
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Couldn't install \(provider.toolName)", systemImage: "exclamationmark.triangle.fill")
                        .fontWeight(.medium)
                        .foregroundStyle(.orange)
                    Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Try Again") { Task { await tools.install(provider) } }
                            .buttonStyle(.borderedProminent)
                        CopyCommandButton(provider: provider)
                    }
                }
                .padding(4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// For the rare person who'd rather install it in Terminal.
private struct CopyCommandButton: View {
    var provider: Provider
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy Terminal Command") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ToolInstaller.terminalCommand(provider), forType: .string)
            copied = true
        }
        .help(ToolInstaller.terminalCommand(provider))
    }
}

/// On a subscription's page: its tool's version, and Install or Update when needed.
struct ToolStatusRow: View {
    @Environment(AppStore.self) private var store
    var provider: Provider

    var body: some View {
        let tools = store.tools
        HStack(spacing: 12) {
            SettingsTile(symbol: "terminal")
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.toolName).font(.headline)
                Text(detail(tools)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            switch tools.state(provider) {
            case .missing, .failed:
                Button("Install") { Task { await tools.install(provider) } }
            case .installing:
                ProgressView().controlSize(.small)
            case .installed where provider == .codex && tools.codexUpdate != nil:
                Button("Update to \(tools.codexUpdate ?? "")") { Task { await tools.install(provider) } }
            default:
                EmptyView()
            }
        }
        .padding(.vertical, 4)
    }

    private func detail(_ tools: ToolInstaller) -> String {
        switch tools.state(provider) {
        case .checking: "Checking…"
        case .missing: "Not installed. Agents on this subscription can't run until it is."
        case .installing(let step): step
        case .failed(let message): message.components(separatedBy: "\n").first ?? message
        case .installed(let version):
            (version.isEmpty ? "Installed" : "Version \(version)")
                + (provider == .claude ? " · updates itself"
                   : provider == .codex ? (tools.codexUpdate == nil ? " · up to date" : "") : "")
        }
    }
}
