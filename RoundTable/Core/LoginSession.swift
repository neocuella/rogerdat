import AppKit
import Foundation
import Observation

/// Runs the CLI's own sign-in (`claude auth login` / `codex login`) inside the app.
/// The CLI opens the browser; we show its output, surface the sign-in link, forward a pasted
/// code if the CLI asks for one, and poll auth status until the account is signed in.
@Observable
final class LoginSession {
    enum Phase: Equatable { case waiting, succeeded(String), failed(String) }

    let account: Account
    var phase: Phase = .waiting
    var signInURL: URL?
    var asksForCode = false
    var output = ""

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var stdin: FileHandle?
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    init(account: Account) {
        self.account = account
    }

    func start() {
        guard let exe = Shell.resolve(account.provider.binaryName) else {
            phase = .failed("\(account.provider.displayName) isn't installed on this Mac.")
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = account.provider == .claude ? ["auth", "login"] : ["login"]
        process.environment = Shell.environment(for: account)
        let out = Pipe(), input = Pipe()
        process.standardOutput = out
        process.standardError = out
        process.standardInput = input
        stdin = input.fileHandleForWriting

        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.receive(text) }
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in await self?.processEnded() }
        }

        do {
            try process.run()
            self.process = process
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }

        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.phase == .waiting else { return }
                if case .signedIn(let who) = await AppStore.checkAuth(self.account) {
                    self.succeed(who)
                    return
                }
            }
        }
    }

    func openSignInPage() {
        if let signInURL { NSWorkspace.shared.open(signInURL) }
    }

    func submitCode(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try? stdin?.write(contentsOf: Data((trimmed + "\n").utf8))
    }

    func cancel() {
        pollTask?.cancel()
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    private func receive(_ text: String) {
        output += text
        if signInURL == nil, let match = output.firstMatch(of: /https:\/\/[^\s"'<>]+/) {
            signInURL = URL(string: String(match.output))
        }
        let lower = output.lowercased()
        if lower.contains("paste") || lower.contains("enter code") || lower.contains("authorization code") {
            asksForCode = true
        }
    }

    private func processEnded() async {
        guard phase == .waiting else { return }
        if case .signedIn(let who) = await AppStore.checkAuth(account) {
            succeed(who)
        } else {
            let tail = output.split(separator: "\n").suffix(3).joined(separator: "\n")
            phase = .failed(tail.isEmpty ? "Sign-in didn't finish." : tail)
        }
    }

    private func succeed(_ who: String) {
        phase = .succeeded(who)
        pollTask?.cancel()
        try? stdin?.close()
        if let process, process.isRunning { process.terminate() }
        process = nil
    }
}
