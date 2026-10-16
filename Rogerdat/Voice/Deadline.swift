import Foundation

/// Runs `operation` and waits at most `limit` for it: true if it finished in time. Past the limit it keeps
/// running on its own; this only stops waiting. For system calls that can hang without ever failing
/// (a microphone request macOS never answers, a speech analyzer that never finishes without audio).
func finishes(within limit: Duration, _ operation: @escaping () async -> Void) async -> Bool {
    let race = DeadlineRace()
    return await withCheckedContinuation { continuation in
        race.continuation = continuation
        Task { await operation(); race.settle(true) }
        Task { try? await Task.sleep(for: limit); race.settle(false) }
    }
}

/// The first of the two outcomes wins; the other is ignored.
private final class DeadlineRace {
    var continuation: CheckedContinuation<Bool, Never>?

    func settle(_ value: Bool) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
