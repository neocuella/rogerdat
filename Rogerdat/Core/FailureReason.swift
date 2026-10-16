import Foundation

/// Why an agent's turn failed, read from the error the CLI gave: what Dispatch and notifications say about it,
/// and whether a failure repeats the last one (so it isn't announced again).
///
/// Retries never get here: Codex reports "Reconnecting… n/5" and Claude its retry attempts while the turn stays
/// open (shown on the card as the live step); OpenCode retries up to 5 times without reporting them. Only the
/// failure left once they give up ends the turn.
nonisolated enum FailureReason: Equatable, Sendable {
    /// The connection to the provider dropped or timed out (servers overloaded, network down).
    case connection
    /// The subscription isn't signed in, or its sign-in expired.
    case signIn
    case other

    init(_ message: String) {
        let text = message.lowercased()
        let signIn = ["not logged in", "log in", "login", "sign in", "unauthorized", "authentication", "invalid api key",
                      "api key", "401", "403", "token expired", "credentials"]
        let connection = ["stream disconnected", "websocket", "connection", "network", "timed out", "timeout",
                          "econnreset", "econnrefused", "socket", "overloaded", "unavailable", "502", "503", "504",
                          "529", "reconnect", "fetch failed"]
        if signIn.contains(where: text.contains) {
            self = .signIn
        } else if connection.contains(where: text.contains) {
            self = .connection
        } else {
            self = .other
        }
    }
}
