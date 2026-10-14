# Round Table (working name) - Spec v0.1

Native macOS app to run many Claude Code and Codex threads across multiple subscriptions, dispatch work to them by voice, and watch their progress.

## Environment (verified 2026-10-12)
- macOS 26.6, Apple Silicon, Xcode installed
- Claude Code 2.1.296, Codex CLI 0.162.1
- Target: macOS 26+, Swift 6, SwiftUI, not sandboxed (spawns CLIs, reads home-dir configs), Developer ID / local use

## Core model

| Entity | Fields | Relationships |
|---|---|---|
| Account | id, provider (claude/codex), label, configDir, auth status | has many Agents |
| Project | id, name, folder path | has many Agents |
| Agent | id, name (voice handle), role prompt, permission preset, isolated flag, sessionId | belongs to one Account + one Project; is exactly one thread |

- Many agents per account, running concurrently. They share that account's usage limits.
- Many agents per project, each on its own thread.
- Agent name is unique; it is what you say out loud.

## Accounts
- Each account lives in `~/Library/Application Support/RoundTable/accounts/<id>/`.
- Claude: process env `CLAUDE_CONFIG_DIR=<dir>`; login via `claude auth login`; verify via `claude auth status`.
- Codex: process env `CODEX_HOME=<dir>`; login via `codex login`.
- "Add account" creates the dir, runs the login flow (browser OAuth), verifies, marks ready.
- Import existing logins: default `~/.claude` and `~/.codex` can be registered as accounts as-is (no copy).
- Account card shows: provider, auth status, active agents, rate-limit / usage-limit warnings parsed from events.

## Threads (sessions)
- Claude: long-lived process per agent:
  `claude -p --input-format stream-json --output-format stream-json --verbose --session-id <uuid> | --resume <id>`
  plus `--permission-mode`, `--append-system-prompt <role>`, optional `--worktree`.
  Working directory = project folder.
- Codex: `codex exec --json -C <project> -s <sandbox>` per turn, `codex exec resume <id>` for follow-ups. Evaluate `codex app-server` (JSON-RPC, experimental) as a later upgrade for long-lived sessions and approvals.
- Attach existing thread: list sessions already stored in an account's config dir for a given project, pick one, create agent from it.
- Persistence: agents store sessionId; on relaunch the app resumes them lazily (on first message).

## Isolation
- No git UI in the app. Default: agents share the project folder.
- Per-agent "Isolated" toggle passes the CLI's own `--worktree` flag (both Claude Code and `codex exec` support it). Applied only when the thread is created.

## Permission presets

| Preset | Claude Code | Codex |
|---|---|---|
| Read-only | `--permission-mode plan` | `-s read-only` |
| Standard | `--permission-mode acceptEdits` + allow/deny rules | `-s workspace-write` |
| Free | `--permission-mode bypassPermissions` | `--dangerously-bypass-approvals-and-sandbox` |

Advanced: per-agent extra allow/deny rules (Claude settings file per agent).

## Agent state machine
`idle -> working(step) -> needsInput(question | approval) -> working -> done | error`, plus `rateLimited`.
`step` = latest tool call or todo item, rendered as one short line.

## Getting the user's attention
- Every agent is told (Claude: `--append-system-prompt`, Codex: `-c developer_instructions=...`) to start its final message with `[[needs-input]]` when it is blocked on the user. The app strips the marker and marks the agent "Needs you".
- macOS notification on question / finished / error / usage limit (skipped when that agent is already on screen). Questions have a Reply action; clicking opens the agent with the reply box focused.
- Sidebar "Needs You" section on top; menu bar lists waiting agents first, rows open the agent.
- Claude permission denials show Allow Once / Always Allow. Rules go to `--allowedTools` (always-rules persist per agent); the process restarts on the same thread and is told to continue.

## Voice: Dispatch (built)
- Push-to-talk: hold Right Option (global with Accessibility permission). With the app in front, the bottom bar shows the words live with a voice-following glow and named agents get a ring on their card; otherwise a slim pill drops from the menu bar icon.
- Hearing: SpeechAnalyzer/SpeechTranscriber on device, agent names passed as contextual strings; names matched by sound (Sophia = Sofia).
- Understanding, in order: (1) fixed command phrases (DispatchParser), instant; (2) the Dispatch brain thread, if set; (3) Apple's on-device model, single intent only. The Chief's words reach agents unchanged unless the brain clarifies them.
- Dispatch brain: one long-running thread on a chosen subscription with a small model (Claude haiku / Codex gpt-6-luna), private empty folder, no tools; Round Table sends the board each request and a run digest for finish summaries; JSON replies validated against real agents; rotates thread past ~120k tokens; steps aside when signed out or near the limit.
- Speaking: macOS voices; walkie-talkie effect (band-pass EQ, light distortion, static burst, roger beep) generated in code; replies are radio-style phrases built from real state, or the brain's line.
- Announcements: on finish (runs over a minute, with brain summary + next step), questions, permission blocks, limits, errors; queued, never over the Chief. Levels: everything / long runs, questions and problems / off.
- Not yet: Spanish, Focus-mode awareness, confirmations for risky voice actions, create/move/permissions by voice.

## UI
- Menu bar extra: one row per agent (status dot, name, current step, elapsed). Badge with count of agents needing you.
- Hotkey HUD: floating panel showing live transcript and resolved targets.
- Main window:
  - Sidebar: Agents (grouped by project), Projects, Accounts.
  - Agent detail: rendered conversation (markdown), collapsible tool calls, file changes list with diffs, sources list for research, input box, approve/deny buttons, "Open in Terminal" (resumes the same session in the real CLI).
  - Quick-create sheet: name, account, project, new or existing thread, role, preset, isolated.

## Phases
1. Accounts (add/import/login), projects, agents, typed commands, live status, menu bar + main window, persistence.
2. Voice: hotkey, transcription, intent parsing, dispatcher speech.
3. Polish: Foundation Models status summaries, notifications, approval flow refinements, codex app-server, usage tracking.

## Open decisions
- App name (working name: Round Table)
- Dispatcher voice choice
- Agent naming: user-defined (default) vs suggested
