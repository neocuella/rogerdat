import Foundation

nonisolated enum Provider: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude, codex
    /// OpenCode: one setup holding many providers (each with its own key or sign-in), models as provider/model.
    case opencode

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        }
    }
    var binaryName: String { rawValue }
    /// Env var that points the CLI at an isolated config/auth directory. (OpenCode always uses the Mac's own setup.)
    var configEnvKey: String {
        switch self {
        case .claude: "CLAUDE_CONFIG_DIR"
        case .codex: "CODEX_HOME"
        case .opencode: "XDG_DATA_HOME"
        }
    }
    var defaultConfigDir: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        switch self {
        case .claude: return "\(home)/.claude"
        case .codex: return "\(home)/.codex"
        case .opencode: return "\(home)/.local/share/opencode"
        }
    }
}

nonisolated enum PermissionPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case readOnly, standard, free

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .readOnly: "Read-only"
        case .standard: "Standard"
        case .free: "Free"
        }
    }
    var summary: String {
        switch self {
        case .readOnly: "Can read and research, no edits"
        case .standard: "Edits files in the project, limited commands"
        case .free: "No restrictions, no prompts"
        }
    }
}

nonisolated struct Account: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var provider: Provider
    var label: String
    var configDir: String
    /// Imported from the CLI's default location (~/.claude, ~/.codex). No env override is set for these,
    /// so the CLI keeps using its normal credentials.
    var usesDefaultConfig = false
}

nonisolated struct Project: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var path: String
}

nonisolated struct AgentConfig: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var accountID: UUID
    var projectID: UUID
    var role: String = ""
    var preset: PermissionPreset = .standard
    var isolated = false
    var model: String = ""
    /// Effort level (low … max; Codex also ultra). nil uses the model's default. Optional so older state decodes.
    var effort: String?
    /// CLI session / thread id. nil until the first turn creates it.
    var sessionID: String?
    var threadTitle: String = ""
    /// Claude permission rules the user approved permanently ("Always allow"). Optional so older saved state decodes.
    var allowedTools: [String]?
    /// Index into the agent color palette. Optional so older saved state decodes.
    var colorIndex: Int?
    /// Status worth restoring after a restart (pending question/permission, interrupted turn, usage limit).
    var savedState: SavedAgentState?
    /// Whether the agent has a card on the workspace grid. Optional so older saved state decodes.
    var onWorkspace: Bool?
    /// Its place on the board while open: slots 0-5 are page one, left to right, top to bottom.
    /// Kept until the card closes, so cards don't move when others open or close.
    var boardSlot: Int?
    /// Threads this agent used on earlier subscriptions before it was moved, oldest first.
    var previousThreads: [PreviousThread]?

    /// Agents start closed (on the bench) and open when created, used, or picked.
    var isOnWorkspace: Bool { onWorkspace ?? false }
}

/// A thread an agent left behind when it moved to another subscription. Kept so its history still shows.
nonisolated struct PreviousThread: Codable, Hashable, Sendable {
    var accountID: UUID
    var sessionID: String
    var accountLabel: String
    var date = Date()
}

/// Only the states that need the user survive a restart. Done and errors are left to the timeline.
nonisolated struct SavedAgentState: Codable, Hashable, Sendable {
    nonisolated enum Kind: String, Codable, Sendable { case question, permission, interrupted, limit }
    nonisolated struct Denial: Codable, Hashable, Sendable {
        var summary: String
        var rule: String
    }
    var kind: Kind
    var message = ""
    var denials: [Denial] = []
    var date = Date()
}

nonisolated struct PersistedState: Codable, Sendable {
    var accounts: [Account] = []
    var projects: [Project] = []
    var agents: [AgentConfig] = []
    var dispatch: DispatchSettings?
}

/// How Dispatch behaves: its optional brain thread, voice and announcements.
nonisolated struct DispatchSettings: Codable, Hashable, Sendable {
    nonisolated enum Announce: String, Codable, CaseIterable, Identifiable, Sendable {
        case everything, important, off
        var id: String { rawValue }
        var title: String {
            switch self {
            case .everything: "Everything"
            case .important: "Long runs, questions and problems"
            case .off: "Off"
            }
        }
    }
    /// Subscription whose CLI runs the brain thread. nil = off (command phrases + Apple's model only).
    var brainAccountID: UUID?
    var brainModel = ""
    var brainSessionID: String?
    var radioEffect = true
    var announce: Announce = .important
    /// The speech voice Dispatch talks with; nil picks the best installed English voice.
    /// Optional so settings saved before it existed still load.
    var voiceID: String?
    /// Speaking speed as a multiple of the voice's natural pace; nil means the default.
    var voiceSpeed: Double?

    static let defaultVoiceSpeed = 1.04
    var speed: Double { voiceSpeed ?? Self.defaultVoiceSpeed }
}

/// One line in the Activity feed.
nonisolated struct ActivityEvent: Identifiable, Codable, Sendable {
    nonisolated enum Kind: String, Codable, Sendable { case sent, edited, finished, question, blocked, failed, limit, moved }
    var id = UUID()
    var agentID: UUID
    var kind: Kind
    var text: String
    var date = Date()
}

nonisolated struct ThreadInfo: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var date: Date
}

nonisolated enum AuthState: Equatable, Sendable {
    case unknown, checking, signedIn(String), signedOut, error(String)
}
