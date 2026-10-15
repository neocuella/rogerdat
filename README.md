# Round Table

Native macOS app that runs many Claude Code, Codex and OpenCode agents at once, across several subscriptions, and lets you direct them by voice. See SPEC.md for the design.

## Build and run

Requires macOS 26, Xcode 26 and xcodegen (`brew install xcodegen`). The `claude` and `codex` CLIs are found on your shell PATH or in `~/.local/bin`; if one is missing, the app installs it with the official installer when you add a subscription.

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

## How it's organized

- **Subscription**: one of your Claude or Codex plans, named by the email you sign in with; agents run on it and use its limits. Or your OpenCode setup: one subscription with every provider connected in OpenCode, models picked as provider/model.
- **Project**: a folder on your Mac that agents work in.
- **Agent**: one CLI thread on one subscription, working in one project. You name agents; that name is what you say to Dispatch.

The sidebar follows that order: Subscriptions, Projects (with their agents inside), then Agent Board, Activity and Dispatch. A card's border carries a moving beam while its agent works.

## First run

1. Add a subscription (+ next to Subscriptions): pick Claude or Codex and sign in in the browser. If Claude Code or Codex CLI isn't installed, the sheet offers to install it first (no Terminal or password). Each subscription's page shows its tool's version, with Update for Codex (Claude Code updates itself). If a CLI is already signed in on this Mac, the app offers to use it.
2. Add a project folder (folder + next to Projects).
3. Create an agent (person + on a project): name, subscription, new or existing thread, an optional role, permissions, model.

Then message an agent from its card or conversation, type `Rick: look for X` in the bottom bar, or hold Right Option and say it to Dispatch.

## Voice (Dispatch)

- Hold **Right Option** to talk; release to send. Works in any app once Accessibility is allowed (menu bar panel → "Allow in all apps…"), otherwise while Round Table is in front.
- With Round Table in front, your words show in the bottom bar as you speak and the agents you name light up; from any other app, a small pill drops from the menu bar icon instead.
- Speech is transcribed on this Mac. Common commands ("Rick, run the tests", "open Ana", "what does Leo want?", "how's everyone?") are handled instantly.
- Optional brain (sidebar → Dispatch): a subscription and a small model that handles anything else and writes spoken finish summaries. It has no file or command access.
- Replies use a walkie-talkie voice (can be turned off). Announcement levels: everything / long runs, questions and problems / off.

## Layout

- `RoundTable/Core/` - models and persistence (`AppStore`), CLI runtime (`AgentRuntime`), thread history and discovery, usage limits, sign-in
- `RoundTable/Views/` - sidebar and main window, agent board and conversation, sheets, Markdown and image rendering, menu bar
- `RoundTable/Voice/` - hotkey, speech recognition, Dispatch (command phrases, brain thread, replies), radio voice, menu bar pill

State lives in `~/Library/Application Support/RoundTable/`: `state.json` (subscriptions, projects, agents, Dispatch settings), `activity.jsonl`, `usage.json`, `dispatch-log.jsonl`, and `accounts/` (each added subscription's CLI login folder).

## Debug options

Debug builds read a few environment variables, for testing without touching real data:

- `ROUNDTABLE_DATA_DIR=<folder>` - use another data folder
- `ROUNDTABLE_DEMO=1` - fake agent statuses and sample messages
- `ROUNDTABLE_OPEN=<agent name>` - open that agent on launch
