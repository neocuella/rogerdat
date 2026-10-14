# Round Table

Native macOS app that runs many Claude Code and Codex threads across multiple subscriptions and shows what each one is doing. See SPEC.md for the design.

## Build and run

Requires macOS 26, Xcode 26, xcodegen (`brew install xcodegen`), and the `claude` and `codex` CLIs on your shell PATH.

```bash
xcodegen generate
```

```bash
xcodebuild -project RoundTable.xcodeproj -scheme RoundTable -derivedDataPath build build
```

```bash
open "build/Build/Products/Debug/Round Table.app"
```

Or open `RoundTable.xcodeproj` in Xcode and press Run. `RoundTable.xcodeproj` is generated from `project.yml`; edit that, not the project.

## First run

The welcome screen walks through three steps:

1. Add a subscription: pick Claude or Codex, give it a name, sign in in the browser. If a CLI is already signed in on this Mac, the app offers to use it with one click.
2. Add a project folder.
3. Create an agent: name, subscription, project, new or existing thread, focus, permissions.

Then talk to agents from their detail view, or dispatch from the command bar: `Rick: look for X` or `Rick and Ana: check Y`.

## Layout

- `RoundTable/Core/Models.swift` - accounts, projects, agents (persisted)
- `RoundTable/Core/AppStore.swift` - state, persistence, account login/status, dispatch
- `RoundTable/Core/AgentRuntime.swift` - runs the CLIs and turns their JSON events into status + transcript
- `RoundTable/Core/SessionDiscovery.swift` - lists existing CLI threads for a project
- `RoundTable/Core/Shell.swift` - PATH resolution, clean env, Terminal handoff
- `RoundTable/Views/` - main window, agent detail, setup screens, menu bar

State lives in `~/Library/Application Support/RoundTable/` (state.json, accounts/).
