#if DEBUG
import Foundation

/// Debug-only: fakes a spread of agent statuses so the UI can be reviewed without running CLIs.
/// Launch with ROGERDAT_DATA_DIR=<scratch dir> ROGERDAT_DEMO=1.
extension AppStore {
    func applyDemoStatuses() {
        let samples: [(AgentStatus, String, String)] = [
            (.working, "Editing api/routes.ts", ""),
            (.needsYou, "", "Has a question"),
            (.done, "", ""),
            (.working, "Searching the web: email benchmarks 2026", ""),
            (.idle, "", ""),
            (.rateLimited, "", "Hit the usage limit"),
        ]
        // Debug: ROGERDAT_DEMO_SELECT=<name> starts with that card selected.
        if let name = ProcessInfo.processInfo.environment["ROGERDAT_DEMO_SELECT"] {
            if let slot = Int(name) { selectSlot(slot) } else { selectedAgentID = agent(named: name)?.id }
        }
        // Sample limits (in memory only), so the usage gauges have something to show.
        for (index, account) in accounts.enumerated() {
            let soon = Date.now.addingTimeInterval(3600), later = Date.now.addingTimeInterval(4 * 86_400)
            usage[account.id] = AccountUsage(fiveHour: UsageWindow(percent: [35, 82, 12][index % 3], resetsAt: soon),
                                             week: UsageWindow(percent: [58, 40, 95][index % 3], resetsAt: later))
        }
        demoUsageHistory()
        for (index, agent) in agents.enumerated() {
            let rt = runtime(for: agent.id)
            rt.pendingDenials = []
            let sample = samples[index % samples.count]
            // Context used, so the card batteries show full, half, low and nearly empty.
            let used = [0.32, 0.74, 0.55, 0.92, 0.12, 0.6][index % 6]
            rt.context = ContextUsage(used: Int(used * 200_000), window: 200_000)
            rt.status = sample.0
            rt.currentStep = sample.1
            rt.statusNote = sample.2
            if sample.0 == .working { rt.turnStartedAt = .now.addingTimeInterval(-Double(60 + index * 47)) }
        }
        if let first = agents.first {
            let rt = runtime(for: first.id)
            rt.transcript = [
                TranscriptItem(kind: .user, text: "Add rate limiting to the public API routes."),
                TranscriptItem(kind: .tool, text: "Reading routes.ts", detail: "{ \"file_path\": \"api/routes.ts\" }"),
                TranscriptItem(kind: .assistant, text: "The public routes are in `api/routes.ts`. I'll add a token-bucket limiter as middleware so every route gets it."),
                TranscriptItem(kind: .tool, text: "Editing routes.ts"),
                TranscriptItem(kind: .tool, text: "Running: npm install express-rate-limit"),
            ]
            rt.changedFiles = ["/Users/demo/garage/api/routes.ts", "/Users/demo/garage/api/limiter.ts"]
            rt.pendingDenials = [PermissionDenial(summary: "Running: npm install express-rate-limit",
                                                  rule: "Bash(npm install express-rate-limit)")]
        }
        let feed: [(Int, ActivityEvent.Kind, String, Double)] = [
            (3, .finished, "Found 12 recent email benchmark reports; open rates average 38% for B2B.", 4),
            (0, .edited, "routes.ts", 6),
            (2, .finished, "Drafted the 3-email welcome sequence in marketing/welcome.md.", 9),
            (1, .question, "Should the pricing page use the dark or the light hero variant?", 12),
            (5, .limit, "", 15),
            (0, .sent, "Add rate limiting to the public API routes.", 18),
            (3, .sent, "Collect 2026 email benchmark data for B2B SaaS.", 41),
        ]
        activity = feed.compactMap { index, kind, text, minutes in
            guard index < agents.count else { return nil }
            return ActivityEvent(agentID: agents[index].id, kind: kind, text: text,
                                 date: .now.addingTimeInterval(-minutes * 60))
        }
        let tails: [[TranscriptItem]] = [
            [],
            [TranscriptItem(kind: .user, text: "Build the new pricing page from the Figma frames."),
             TranscriptItem(kind: .tool, text: "Reading pricing.tsx"),
             TranscriptItem(kind: .tool, text: "Editing pricing.tsx"),
             TranscriptItem(kind: .assistant, text: """
## Pricing page

The layout is done in [pricing.tsx](/Users/demo/garage/app/pricing.tsx:42). Summary:

- **Plan cards**: three tiers with `annual` toggle
- Comparison table
  - sticky header
  - mobile collapse
1. Hero section
2. FAQ

| Tier | Price | Seats |
|---|---|---|
| Starter | $9 | 1 |
| Team | $29 | 5 |

```ts
export const plans = ["starter", "team", "pro"]
```

> Note: the dark hero matches the landing page.

---

Should the pricing page use the dark or the light hero variant?
""")],
            [TranscriptItem(kind: .user, text: "Write the 3-email welcome sequence."),
             TranscriptItem(kind: .tool, text: "Reading marketing/brand-voice.md"),
             TranscriptItem(kind: .tool, text: "Writing welcome.md"),
             TranscriptItem(kind: .assistant, text: "Drafted all three emails in marketing/welcome.md with subject lines and a plain-text version.")],
            [TranscriptItem(kind: .user, text: "Collect 2026 email benchmark data for B2B SaaS."),
             TranscriptItem(kind: .tool, text: "Searching the web: B2B SaaS email open rate 2026"),
             TranscriptItem(kind: .tool, text: "Reading mailchimp.com/resources/email-marketing-benchmarks"),
             TranscriptItem(kind: .assistant, text: "Three solid sources so far. Open rates cluster around 36–40% for B2B."),
             TranscriptItem(kind: .tool, text: "Searching the web: email benchmarks 2026")],
            [TranscriptItem(kind: .notice, text: "Saved history above")],
            [TranscriptItem(kind: .user, text: "Run the full test suite and fix failures."),
             TranscriptItem(kind: .tool, text: "Running: npm test"),
             TranscriptItem(kind: .error, text: "You've hit your usage limit. It resets at 6:00 PM.")],
        ]
        for (index, agent) in agents.enumerated() where index > 0 && index < tails.count {
            runtime(for: agent.id).transcript = tails[index]
        }
        if ProcessInfo.processInfo.environment["ROGERDAT_DEMO_LOAD"] != nil { startDemoLoad() }
        // Debug: ROGERDAT_DEMO_FAIL=1 plays a failure sequence for Dispatch's announcements: two Codex agents
        // lose the connection together, one again the same way (not repeated), then one isn't signed in.
        if ProcessInfo.processInfo.environment["ROGERDAT_DEMO_FAIL"] != nil, agents.count >= 6 {
            let fail = { (index: Int, note: String) in
                let id = self.agents[index].id, rt = self.runtime(for: id)
                rt.status = .error
                rt.statusNote = note
                self.agentTurnEnded(id)
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                fail(1, "stream disconnected before completion: websocket closed by server before response.completed")
                try? await Task.sleep(for: .seconds(1))
                fail(3, "stream disconnected before completion: websocket closed by server before response.completed")
                try? await Task.sleep(for: .seconds(8))
                fail(1, "stream disconnected before completion")
                try? await Task.sleep(for: .seconds(2))
                fail(4, "Not logged in · Please run /login")
            }
        }
        // Debug: ROGERDAT_DEMO_NOTE=<text> gives the first agent an error with that note (long-text layout).
        if let note = ProcessInfo.processInfo.environment["ROGERDAT_DEMO_NOTE"], let first = agents.first {
            let rt = runtime(for: first.id)
            rt.status = .error
            rt.statusNote = note
        }
        // Debug: ROGERDAT_DEMO_IMAGE=<path> adds that picture to the first agent's conversation.
        if let path = ProcessInfo.processInfo.environment["ROGERDAT_DEMO_IMAGE"], let first = agents.first {
            runtime(for: first.id).transcript.append(TranscriptItem(kind: .image, text: path))
        }
        if let name = ProcessInfo.processInfo.environment["ROGERDAT_DEMO_MOVE"], let agent = agent(named: name) {
            movingAgentID = agent.id
        }
        if let name = ProcessInfo.processInfo.environment["ROGERDAT_DEMO_EDIT"], let agent = agent(named: name) {
            editingAgentID = agent.id
        }
        if let name = ProcessInfo.processInfo.environment["ROGERDAT_DEMO_OPEN"], let agent = agent(named: name) {
            revealRequest = agent.id
        }
    }

    /// A week of readings for the Usage screen (in memory only): each subscription's previous weekly window
    /// filling up and resetting part-way back, the current one rising to today's value; the Codex one also
    /// reset early once (a free reset), and has two free resets on hand.
    private func demoUsageHistory() {
        var samples: [UsageSample] = []
        for account in accounts {
            guard let week = usage[account.id]?.week, let reset = week.resetsAt else { continue }
            let previousReset = reset.addingTimeInterval(-7 * 86_400)
            var t = Date.now.addingTimeInterval(-7 * 86_400)
            while t < .now {
                let inCurrent = t >= previousReset
                let windowStart = inCurrent ? previousReset : previousReset.addingTimeInterval(-7 * 86_400)
                let progress = t.timeIntervalSince(windowStart) / (Date.now.timeIntervalSince(previousReset) + 1)
                var percent = inCurrent ? week.percent * min(1, progress) : min(100, 15 + 11 * t.timeIntervalSince(windowStart) / 86_400)
                if account.provider == .codex, !inCurrent, t > previousReset.addingTimeInterval(-2 * 86_400) { percent = max(3, percent - 60) }
                samples.append(UsageSample(account: account.id, window: .week, percent: percent.rounded(),
                                           resetsAt: inCurrent ? reset : previousReset, at: t))
                t = t.addingTimeInterval(90 * 60)
            }
            if account.provider == .codex {
                let soon = Date.now.addingTimeInterval(12 * 86_400), later = Date.now.addingTimeInterval(24 * 86_400)
                resetCredits[account.id] = [ResetCredit(title: "Full reset (Weekly + 5 hr)", grantedAt: nil, expiresAt: soon, status: "available"),
                                            ResetCredit(title: "Full reset (Weekly + 5 hr)", grantedAt: nil, expiresAt: later, status: "available")]
            }
        }
        usageHistory = samples
    }

    /// Debug: ROGERDAT_DEMO_LOAD=1 keeps every agent busy, for profiling: long Markdown transcripts,
    /// a new step about five times a second each, and a new reply every couple of seconds.
    private func startDemoLoad() {
        let reply = """
        ## Rate limits

        Checked **every** public route in [routes.ts](/Users/demo/garage/api/routes.ts:42). Summary:

        - `GET /users`: 100/min, matches the agreement
        - `POST /orders`: *missing*, added a token bucket
          - burst 20, refill 5/s
        1. Updated the middleware
        2. Added tests

        | Route | Limit | Status |
        |---|---|---|
        | /users | 100/min | ok |
        | /orders | 60/min | fixed |
        """
        for agent in agents {
            let rt = runtime(for: agent.id)
            rt.status = .working
            rt.turnStartedAt = .now
            rt.transcript = (0..<400).map { i in
                switch i % 4 {
                case 0: TranscriptItem(kind: .user, text: "Check the limits on batch \(i).")
                case 1: TranscriptItem(kind: .tool, text: "Reading routes.ts")
                default: TranscriptItem(kind: .assistant, text: reply)
                }
            }
        }
        let steps = ["Reading routes.ts", "Editing limiter.ts", "Running: npm test", "Searching the web: rate limit best practice",
                     "Reading package.json", "Editing routes.ts"]
        Task { @MainActor [weak self] in
            var tick = 0
            while let self, !Task.isCancelled {
                tick += 1
                for (index, agent) in self.agents.enumerated() {
                    let rt = self.runtime(for: agent.id)
                    rt.currentStep = steps[(tick + index) % steps.count] + " (\(tick))"
                    if (tick + index * 3) % 10 == 0 {
                        rt.transcript.append(TranscriptItem(kind: .tool, text: rt.currentStep))
                        rt.transcript.append(TranscriptItem(kind: .assistant, text: reply))
                    }
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
}
#endif
