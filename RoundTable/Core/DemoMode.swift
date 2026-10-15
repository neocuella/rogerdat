#if DEBUG
import Foundation

/// Debug-only: fakes a spread of agent statuses so the UI can be reviewed without running CLIs.
/// Launch with ROUNDTABLE_DATA_DIR=<scratch dir> ROUNDTABLE_DEMO=1.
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
        // Debug: ROUNDTABLE_DEMO_SELECT=<name> starts with that card selected.
        if let name = ProcessInfo.processInfo.environment["ROUNDTABLE_DEMO_SELECT"] {
            if let slot = Int(name) { selectSlot(slot) } else { selectedAgentID = agent(named: name)?.id }
        }
        // Sample limits (in memory only), so the usage gauges have something to show.
        for (index, account) in accounts.enumerated() {
            let soon = Date.now.addingTimeInterval(3600), later = Date.now.addingTimeInterval(4 * 86_400)
            usage[account.id] = AccountUsage(fiveHour: UsageWindow(percent: [35, 82, 12][index % 3], resetsAt: soon),
                                             week: UsageWindow(percent: [58, 40, 95][index % 3], resetsAt: later))
        }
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
        if let name = ProcessInfo.processInfo.environment["ROUNDTABLE_DEMO_MOVE"], let agent = agent(named: name) {
            movingAgentID = agent.id
        }
        if let name = ProcessInfo.processInfo.environment["ROUNDTABLE_DEMO_EDIT"], let agent = agent(named: name) {
            editingAgentID = agent.id
        }
        if let name = ProcessInfo.processInfo.environment["ROUNDTABLE_DEMO_OPEN"], let agent = agent(named: name) {
            revealRequest = agent.id
        }
    }
}
#endif
