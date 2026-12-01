# Rogerdat

A native macOS app for running many coding agents at once (Claude Code, Codex and OpenCode) across several subscriptions, and directing them by voice like a radio dispatcher.

- Run dozens of agent threads side by side, each in its own project folder, on whichever plan has room left.
- See every agent's status, current step, questions and usage limits on one board and in the menu bar.
- Hold a key and say "Rick, run the tests" or "what does Ana want?" from any app. Speech is transcribed on your Mac.

Rogerdat drives the official CLIs (`claude`, `codex`, `opencode`) with your own logins. It has no server and stores no API keys; everything stays on your Mac.

See [SPEC.md](SPEC.md) for the design.

## Requirements

- An Apple Silicon Mac running macOS 26 or later
- Xcode 26 or later, with its Metal Toolchain (needed for the screen shader)
- At least one of: a Claude plan (Pro or Max) for Claude Code, a ChatGPT plan for Codex, or an [OpenCode](https://opencode.ai) setup with your providers connected

You don't need to install the CLIs first: when you add a subscription, Rogerdat finds them on your shell `PATH` or in `~/.local/bin`, and offers to install any that are missing with the official installer.

## Build and run

1. Clone the repo:

   ```bash
   git clone https://github.com/neocuella/rogerdat.git
   ```

2. Install Xcode's Metal Toolchain if you haven't (a one-time download from Apple):

   ```bash
   xcodebuild -downloadComponent MetalToolchain
   ```

3. Open `Rogerdat.xcodeproj` in Xcode and press Run. Or from the terminal:

   ```bash
   xcodebuild -project Rogerdat.xcodeproj -scheme Rogerdat -derivedDataPath build build
   ```

   ```bash
   open build/Build/Products/Debug/Rogerdat.app
   ```

No Apple developer account is needed: the app is signed ad hoc by default.

### Optional: sign with your own team

With ad-hoc signing, macOS treats every rebuild as a new app and asks again for Microphone, Speech Recognition and Accessibility. If you rebuild often, sign with your own Apple Development certificate (a free Apple ID works):

```bash
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Then put your team ID in `Config/Local.xcconfig` (Xcode > Settings > Accounts shows it). That file is git-ignored.

### Changing the project

`Rogerdat.xcodeproj` is generated from `project.yml` by [XcodeGen](https://github.com/yonaskolb/XcodeGen). To add files or change build settings, edit `project.yml` and regenerate:

```bash
brew install xcodegen
```

```bash
xcodegen generate
```

## First run

1. **Add a subscription** (+ next to Subscriptions). Pick Claude or Codex and sign in in the browser; if a CLI is already signed in on this Mac, Rogerdat offers to use that login. OpenCode has no sign-in: Rogerdat uses your existing OpenCode setup.
2. **Add a project** (folder + next to Projects): a folder on your Mac for agents to work in.
3. **Create an agent** (person + on a project): give it a name you can say out loud, pick a subscription, a new or existing thread, an optional role, a permission level and a model.

Then message an agent from its card, type `Rick: look for X` in the bottom bar, or hold Right Option and say it.

### How it's organized

- **Subscription**: one Claude or Codex plan, named by the email you sign in with. Agents on it share its usage limits. An OpenCode subscription covers every provider you've connected in OpenCode.
- **Project**: a folder agents work in.
- **Agent**: one CLI thread on one subscription in one project. Its name is what you say to Dispatch.

### Permission levels

Each agent gets one of three levels, mapped to the CLI's own flags:

| Level | Claude Code | Codex |
|---|---|---|
| Read-only | `--permission-mode plan` | `-s read-only` |
| Standard | `--permission-mode acceptEdits` | `-s workspace-write` |
| Free | `--permission-mode bypassPermissions` | `--dangerously-bypass-approvals-and-sandbox` |

**Free** lets the agent run any command without asking. Use it only in folders you're happy for it to change.

## Voice (Dispatch)

- Hold **Right Option** to talk and release to send. It works in any app once you allow Accessibility (menu bar panel > "Allow in all apps…"); otherwise only while Rogerdat is in front.
- macOS asks for Microphone and Speech Recognition the first time. Speech is transcribed on your Mac.
- Common commands ("Rick, run the tests", "open Ana", "what does Leo want?", "how's everyone?") are handled instantly.
- **Optional brain** (sidebar > Dispatch): pick a subscription and a small model to handle anything else and to write spoken summaries when agents finish. It has no file or command access. It uses that subscription's limits.
- Replies use a walkie-talkie voice, which you can turn off. Announcements can be set to everything, only long runs, questions and problems, or off.

## Your data

Rogerdat keeps its state in `~/Library/Application Support/Rogerdat/`:

- `state.json`: subscriptions, projects, agents and Dispatch settings
- `activity.jsonl`, `usage.json`, `dispatch-log.jsonl`: activity, usage and Dispatch history
- `accounts/`: each added subscription's CLI login folder (the CLI's own credentials, kept by the CLI)

Quit Rogerdat and delete that folder to reset it. Deleting `accounts/` also removes the sign-ins (and thread history) of subscriptions added in Rogerdat; logins you imported from `~/.claude` or `~/.codex` stay where they are.

## Code layout

- `Rogerdat/Core/`: models and persistence (`AppStore`), the CLI runtime (`AgentRuntime`), thread history and discovery, usage limits, sign-in
- `Rogerdat/Views/`: sidebar and main window, agent board and conversation, sheets, Markdown and image rendering, menu bar
- `Rogerdat/Voice/`: hotkey, speech recognition, Dispatch (command phrases, brain thread, replies), radio voice, menu bar pill
- `Config/`: signing settings
- `project.yml`: the XcodeGen spec the Xcode project is built from

## Debug options

A few environment variables (set them in the Xcode scheme) help with testing without touching real data. The demo ones only work in Debug builds.

- `ROGERDAT_DATA_DIR=<folder>`: use another data folder
- `ROGERDAT_DEMO=1`: fake agents, statuses and messages
- `ROGERDAT_OPEN=<agent name>`: open that agent on launch

## License

[MIT](LICENSE). The bundled [Departure Mono](https://departuremono.com) font is by Helena Zhang under the SIL Open Font License ([license](Rogerdat/Resources/Fonts/DepartureMono-LICENSE.txt)).
