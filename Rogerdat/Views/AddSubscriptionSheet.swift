import SwiftUI

/// Guided flow: pick Claude or Codex, sign in. The subscription is named by its account email.
struct AddSubscriptionSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// When set, skips straight to signing in this existing subscription again.
    var reconnect: Account? = nil

    private enum Step { case choose, signingIn, done }

    @State private var step: Step = .choose
    @State private var provider: Provider = .claude
    @State private var doneTitle = ""
    @State private var duplicateOf: String?
    @State private var existing: [(Provider, String)] = []
    @State private var session: LoginSession?
    @State private var code = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            switch step {
            case .choose: chooseStep
            case .signingIn: signingInStep
            case .done: doneStep
            }
        }
        .padding(24)
        .frame(width: 480)
        .task {
            if let reconnect, session == nil {
                provider = reconnect.provider
                doneTitle = reconnect.label
                let login = LoginSession(account: reconnect)
                session = login
                step = .signingIn
                login.start()
            } else {
                #if DEBUG
                // Debug: ROGERDAT_ADD_SUBSCRIPTION=codex picks Codex; ROGERDAT_AUTOINSTALL=1 presses Install.
                if ProcessInfo.processInfo.environment["ROGERDAT_ADD_SUBSCRIPTION"] == "codex" { provider = .codex }
                if ProcessInfo.processInfo.environment["ROGERDAT_ADD_SUBSCRIPTION"] == "opencode" { provider = .opencode }
                if ProcessInfo.processInfo.environment["ROGERDAT_AUTOINSTALL"] != nil {
                    Task {
                        try? await Task.sleep(for: .seconds(3))
                        if store.tools.state(provider) == .missing { await store.tools.install(provider) }
                    }
                }
                #endif
                existing = await store.detectExistingLogins()
            }
        }
        .onChange(of: toolReady) { if toolReady { Task { existing = await store.detectExistingLogins() } } }
    }

    // MARK: Step 1

    private var chooseStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Add a subscription").font(.title2.bold())

            HStack(spacing: 12) {
                ForEach(Provider.allCases) { p in
                    Button { provider = p } label: {
                        VStack(spacing: 6) {
                            Image(systemName: p.symbol).font(.title)
                            Text(p.displayName).font(.headline)
                            Text(p.planHint).font(.caption).foregroundStyle(.secondary)
                            if store.tools.state(p) == .missing {
                                Text("Installs \(p.toolName)").font(.caption2).foregroundStyle(.tint)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(provider == p ? Phosphor.accent.opacity(0.15) : Color.secondary.opacity(0.06),
                                    in: .rect(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(provider == p ? Phosphor.accent : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                }
            }

            ToolSetup(provider: provider)

            if provider == .opencode {
                openCodeSetup
            } else {
            Text("You'll sign in with the account in your browser. The subscription is named by that account's email, "
                 + "so names stay free for your agents.")
                .font(.callout).foregroundStyle(.secondary)
            SharingNote(provider: provider, shared: store.nextAccountShared(provider))

            let matches = existing.filter { $0.0 == provider }
            if toolReady, let (p, who) = matches.first {
                GroupBox {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(p.displayName) is already signed in on this Mac").fontWeight(.medium)
                            Text(who).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Use It") {
                            store.importDefaultAccount(p, label: who)
                            doneTitle = who
                            step = .done
                        }
                    }
                    .padding(4)
                }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Sign In with \(provider.displayName)", action: startSignIn)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!toolReady)
            }
            }
        }
    }

    /// OpenCode has no sign-in of its own: it uses the Mac's OpenCode setup, with whatever providers
    /// (keys or sign-ins) have been connected in it.
    @ViewBuilder
    private var openCodeSetup: some View {
        let found = existing.first { $0.0 == .opencode }
        if store.accounts.contains(where: { $0.provider == .opencode }) {
            Text("OpenCode is already added. Its agents can use any provider connected in OpenCode.")
                .font(.callout).foregroundStyle(.secondary)
        } else if toolReady, let (_, who) = found {
            GroupBox {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("OpenCode is set up on this Mac").fontWeight(.medium)
                        Text("\(who) connected").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Use It") {
                        store.importDefaultAccount(.opencode, label: "OpenCode")
                        doneTitle = "OpenCode"
                        step = .done
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(4)
            }
            Text("Agents pick any model from those providers. Add more providers in OpenCode at any time.")
                .font(.caption).foregroundStyle(.secondary)
        } else if toolReady {
            VStack(alignment: .leading, spacing: 8) {
                Text("Connect at least one provider in OpenCode first: an API key or a sign-in, such as OpenRouter, "
                     + "Anthropic or OpenAI.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Connect a Provider in Terminal") {
                        store.signIn(Account(provider: .opencode, label: "OpenCode",
                                             configDir: Provider.opencode.defaultConfigDir, usesDefaultConfig: true))
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Check Again") { Task { existing = await store.detectExistingLogins() } }
                }
            }
        }
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
        }
    }

    /// Signing in runs the tool, so it has to be installed first.
    private var toolReady: Bool {
        if case .installed = store.tools.state(provider) { true } else { false }
    }

    // MARK: Step 2

    @ViewBuilder
    private var signingInStep: some View {
        if let session {
            VStack(alignment: .leading, spacing: 16) {
                Text("Sign in to \(provider.displayName)").font(.title2.bold())

                switch session.phase {
                case .waiting:
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Finish signing in in your browser, with the \(provider.displayName) account you want to add.")
                    }
                    SharingNote(provider: provider, shared: session.account.usesDefaultConfig)
                    if session.signInURL != nil {
                        Button("Browser didn't open? Open the sign-in page") { session.openSignInPage() }
                            .buttonStyle(.phosphorLink)
                    }
                    if session.asksForCode {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Paste the code shown in your browser").font(.headline)
                            HStack {
                                TextField("Code", text: $code).textFieldStyle(.roundedBorder)
                                    .onSubmit { session.submitCode(code) }
                                Button("Submit") { session.submitCode(code) }
                                    .disabled(code.isEmpty)
                            }
                        }
                    }
                case .failed(let message):
                    Label("Sign-in didn't complete", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    Button("Try Again") { restartSignIn() }
                case .succeeded:
                    EmptyView()
                }

                HStack {
                    Button("Sign in with Terminal instead") {
                        store.signIn(session.account)
                    }
                    .buttonStyle(.phosphorLink)
                    .font(.caption)
                    Spacer()
                    Button("Cancel", role: .cancel) {
                        session.cancel()
                        if reconnect == nil { store.discardAccount(session.account.id) }
                        dismiss()
                    }
                }
            }
            .onChange(of: session.phase) {
                if case .succeeded = session.phase {
                    let id = session.account.id
                    // Same account added twice: keep the existing one, drop the new folder.
                    if reconnect == nil, let existing = store.duplicate(of: id) {
                        store.discardAccount(id)
                        doneTitle = existing.label
                        duplicateOf = existing.label
                        step = .done
                        return
                    }
                    store.adoptEmail(for: id)
                    doneTitle = store.account(id)?.label ?? provider.displayName
                    Task { await store.refreshAuth(session.account) }
                    step = .done
                }
            }
        }
    }

    // MARK: Step 3

    private var doneStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let duplicateOf {
                Label("This account is already added", systemImage: "info.circle.fill")
                    .font(.title2.bold())
                    .foregroundStyle(.orange)
                Text("\(duplicateOf) is already one of your \(provider.displayName) subscriptions, so nothing new was added.")
                    .foregroundStyle(.secondary)
            } else {
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .font(.title2.bold())
                    .foregroundStyle(.green)
                Text(doneTitle).font(.headline)
                Text(nextHint).foregroundStyle(.secondary)
            }
            HStack {
                if reconnect == nil { Button("Add Another") { reset() } }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private var nextHint: String {
        if store.projects.isEmpty { return "Next, add a project folder for your agents to work in." }
        return "You can now create agents that use this subscription."
    }

    // MARK: Actions

    private func startSignIn() {
        // Named by its email once signed in; until then just the kind of plan.
        guard let account = try? store.addAccount(provider: provider, label: "\(provider.displayName) subscription") else { return }
        let login = LoginSession(account: account)
        session = login
        step = .signingIn
        login.start()
    }

    private func restartSignIn() {
        guard let old = session else { return }
        old.cancel()
        code = ""
        let login = LoginSession(account: old.account)
        session = login
        login.start()
    }

    private func reset() {
        session = nil
        doneTitle = ""
        duplicateOf = nil
        code = ""
        step = .choose
        Task { existing = await store.detectExistingLogins() }
    }
}

extension Provider {
    var symbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .opencode: "square.stack.3d.up"
        }
    }
    var planHint: String {
        switch self {
        case .claude: "Pro or Max plan"
        case .codex: "ChatGPT plan"
        case .opencode: "Many providers"
        }
    }
}

/// Where this subscription's threads live, said once, at sign-in: the first Claude subscription shares the
/// Mac's own setup with Claude Desktop and Claude Code (so it should be the same account); further accounts
/// keep their threads to themselves. (Codex's app and CLI share one sign-in already: nothing to say.)
private struct SharingNote: View {
    var provider: Provider
    /// It uses the Mac's own setup (the first of its kind).
    var shared: Bool

    var body: some View {
        if let text {
            Label(text, systemImage: shared ? "arrow.triangle.2.circlepath" : "folder")
                .font(.callout)
                .foregroundStyle(shared ? Phosphor.accent : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var text: String? {
        switch (provider, shared) {
        case (.claude, true):
            "Shares threads with Claude Desktop and Claude Code. Sign in with the account you use there."
        case (.claude, false), (.codex, false):
            "This account keeps its own threads in Rogerdat: \(provider == .claude ? "Claude Desktop" : "the Codex app") won't see them."
        default:
            nil
        }
    }
}
