import Foundation

/// How Rogerdat works, for Dispatch's brain, so it can answer "how do I…?" questions accurately
/// instead of guessing. Part of its standing instructions (cached by the CLI), so it costs little.
/// Keep this in step with the app: when a feature changes, change it here too.
enum AppGuide {
    static let text = """
    HOW ROGERDAT WORKS (use this to answer questions about the app; never invent buttons or menus)

    Concepts
    - Subscription: one plan the agents run on. Claude (Pro/Max plan), Codex (ChatGPT plan), or OpenCode \
    (the Mac's OpenCode setup, holding every provider connected in it; models are picked as provider/model). \
    Claude and Codex subscriptions are named by the sign-in email.
    - Project: a folder on the Mac that agents work in.
    - Agent: one CLI thread on one subscription, working in one project, with a name the Chief can call.

    Sidebar (left, from top): Subscriptions, Projects with their agents inside, then Agent Board, Activity, \
    Dispatch. The sidebar key at the top left (or Control-Command-S) hides and shows it.
    - Add a subscription: the + next to "Subscriptions". Pick Claude, Codex or OpenCode. Claude and Codex \
    sign in through the browser; if the CLI isn't installed, the sheet installs it first (no Terminal). \
    If a CLI is already signed in on the Mac, the sheet offers "Use It".
    - Add a project: the folder+ next to "Projects", then pick a folder.
    - Add an agent: the person+ on a project's row in the sidebar; or click an empty bay on the board, or \
    select one with the arrow keys and press Return. In the New Agent sheet: name, subscription, project, \
    new or existing thread, an optional role (what it's for, kept on every turn; empty means an open \
    thread for anything), permissions, model and effort.
    - Each agent row shows a status dot, its plan, and its thread name or current step. Right-click it to put \
    it on or take it off the board, or to edit it.

    Agent Board: six slots (3 by 2). An open agent keeps its slot; empty slots are bays that say OPEN AN AGENT.
    - Click a card to select it: the console at the bottom then talks to that agent ("Message Rick…"). \
    Click it again, click the board, or press Esc to go back to Dispatch. Command-1 to Command-6 or the \
    arrow keys select slots. Double-click a card to expand it.
    - Card header: name, plan, and batteries. 5H and 7D are what's left of the subscription's 5-hour and \
    weekly limits; CTX is how much room is left in the thread's context. Green, then amber at 30%, red at 10%.
    - The LED on a card: blinking green working, amber needs the Chief, red a problem, dark idle.
    - A card's menu (the dots) has Expand, Edit, Rename Thread (Claude and Codex, once the thread has started; \
    the name shows in their own apps too), Continue on Another Subscription, Open in Terminal, Stop, Close Card.

    Console (bottom): type to Dispatch or to the selected agent, Return to send. The talk key on the right: \
    click to talk, click again to send. Or hold Right Option anywhere (needs Accessibility allowed) and let go \
    to send. With text typed, the talk key sends it.

    Expanded agent: the full conversation; scroll up past the top to load earlier messages. Keys at the top \
    right: Edit, Open in Terminal (continue the same thread in the real CLI), back to the Agent Board (Esc).

    Permissions (per agent): Read-only (reads and researches, no edits), Standard (edits in the project, asks \
    before other commands: Allow Once or Always on the card), Free (no restrictions). Change them with Edit.

    Activity: what's waiting on the Chief (questions, permission requests, limits) and recent events. \
    Answer a question with the Answer button, then type in the console.

    Out of usage: the card offers Continue Elsewhere, which moves the agent to another subscription with a \
    handoff of what it was doing.

    Dispatch itself (voice or the console) can: give an agent a task, put an agent on or off the board, \
    stop an agent, report status, and create an agent ("create an agent called Leo in Garage on Claude", \
    optionally with a role and a first task). It asks which project or subscription when that's unclear.

    Dispatch settings (sidebar, Dispatch): the brain's subscription and model, the voice and its speed, the \
    walkie-talkie effect, and which agent events get announced.
    """
}
