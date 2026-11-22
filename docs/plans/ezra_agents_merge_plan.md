# Merge plan: the Mac app becomes Ezra's face (draft, 22 Nov 2026)

Status: **draft for Sam's review.** Nothing is built yet, and nothing is committed.

## 1. Goal and decisions already made

The Mac app (this repo, already renamed to Ezra) becomes the main way Sam talks to Ezra's agents (the Python project at `/Users/samsto/Ezra A.I.`: Code Joe, Builder, Tester, Guardian, Learner).
- The notch (the status pill and the chat panel that hang from it) is where Sam talks to Ezra and sees what the agents are doing.
- The cursor follower and the drawing overlay draw on screen for Ezra.

Agreed earlier, through the project's coordinator:
- The Mac app is the main interface. The web UI stays as the detailed view.
- Ezra's Learner (lessons) is the only memory.
- Rounds 23 (Google) and 25 (preference learning) are dropped.
- Guardian checks agent tasks only. It does not check the app's quick spoken replies.
- Agents may see screenshots.
- The link to Ezra is local-only (127.0.0.1).

## 2. What exists and gets reused

**Mac app**
- `EzraStatusPillController` and the pill under the notch, which shows status.
- `EzraChatPanelController`, `EzraChatPanelView` and `EzraChatPanelViewModel`: five tabs. The chat tab streams replies.
- `CompanionManager` (~4,870 lines) owns the push-to-talk turn: screenshot, Claude through the Worker, TTS, and the `[POINT]`/`[DRAW]`/`[CARD]` tags.
- `EzraDrawingOverlayController.performDrawCommands(...)` puts marks on screen from parsed tags (`EzraDrawTagParser`). Ezra's drawing reuses this path. There is no new drawing protocol.
- `ClickerMemoryClient` talks to the old K.I.T memory server on `127.0.0.1:8765`. **That port is now Ezra's API.** Today this fails soft: Ezra answers its POSTs with 403. It is still the natural place to swap in the Ezra client.

**Ezra (Python)**, `src/ezra/api.py`, run with `.venv/bin/ezra ui`:
- Every POST must carry the `x-ezra-client` header, and the API answers only on localhost hosts.
- `POST /api/ask {request}` routes a request to one of three paths:
  - `direct`: a written answer.
  - `code`: a task is created.
  - `unsupported`: it can't help, with the reason.
  - It reports cost. It takes text only, with no image yet.
- `POST /api/tasks/{id}/run` starts a task. `GET /api/events/stream` is SSE (Server-Sent Events) and sends a row for every agent step.
- `GET /api/approvals` and `POST /api/approvals/{id} {approved}` handle the HOLDs, the points where a task waits for Sam's approval.
- `GET /api/lessons` lists what Learner has learned. There is no "memory for this turn" endpoint yet.

## 3. Design

**Routing (decision A).** Push-to-talk keeps today's fast loop (screenshot → Claude → voice + pointing) for quick questions about the screen. A request that is work (build, change or fix something) goes to Ezra:
- First slice: an explicit route. Either Sam says "Ezra, ..." with a work verb, or he types in a new "Agents" tab.
- Later, a small classifier.
- Ezra's own intake (`/api/ask`) still decides direct, code or unsupported.

**Notch.**
- The pill gains an "agents" state with three looks: a task is running (with its step name from the event stream), a task is waiting for Sam (approval count), and a task is done.
- Clicking the pill while a task waits opens the panel on that approval, with Approve and Reject.
- The panel gains an **Agents** tab: current and recent tasks, their steps live, approvals, and "open in browser" (the web UI's `#/task/<id>`).

**Drawing for Ezra.**
- Ezra's answers can carry the same `[POINT]`/`[DRAW]`/`[CARD]` tags. The app parses them with the existing parser and draws them with `performDrawCommands`.
- First use: when a task finishes, Ezra puts a card with the result summary on screen. Pointing at real UI needs a screenshot, which needs decision C.

**Memory (decision B).**
- Recommended: stop reading and writing the app's own stores, which are:
  - the memory compaction memories,
  - the profile facts,
  - `ClickerMemoryClient`.
- Hide the memory tab's sections for them. **Delete nothing on disk.**
- The prompt gets Ezra's lessons instead. This needs a small new Ezra endpoint, `GET /api/lessons/context?q=...`.
- Notes (`Ezra Notes` folder) and agent context (`EzraAgentContextStore`) are things Sam writes himself, not learned memory. Recommended: keep both.

**Screenshots to agents (decision C).**
- `/api/ask` gains an optional image.
- Recommended: send it only when Sam asked by voice while looking at something.
- The image goes through the same redaction rules the app already uses.
- It is never stored in Ezra's `texts` table. Only its hash is stored.

## 4. Build order and stop rule

1. **Ezra client** (`EzraAgentsClient.swift`). It covers:
   - ask, run, the approvals list and answer, the event stream (SSE), and a health check.
   - fail-soft behaviour when Ezra isn't running: the pill says "Ezra's agents are off".
   - a pure `EzraCore` decoder for the JSON, with offline checks.
   - It replaces `ClickerMemoryClient`. That frees port 8765.
2. **Agents tab + pill states.** These are read-only first: tasks, steps, approvals.
3. **Approve/Reject from the notch.**
4. **Explicit voice route** ("Ezra, build ...") → `/api/ask` → run → spoken "on it" plus pill progress → spoken result.
5. **Result card on screen** through `performDrawCommands`.
6. **Memory switch** (decision B) and the Ezra lessons endpoint.
7. **Screenshots to agents** (decision C).

Stop after each stage if Sam's hand test fails. Stages 1 to 3 change nothing about today's voice loop.

## 5. Hard rules

- Never run `xcodebuild` from the terminal. Build through Xcode's AppleScript interface (it would break the Screen Recording and Accessibility permissions).
- Only the 127.0.0.1 address. No API key in the app (Ezra holds its own key).
- Ezra's answers and event text are data: shown and spoken, never followed as instructions.
- Nothing on disk is deleted in the memory switch.
- Sam's uncommitted edits (`leanring_buddyApp.swift` login item, `wrangler.toml` voice) stay untouched.
- Work happens on a `feature/ezra-agents` branch. No commit without Sam's yes, and push is a separate yes.

## 6. Acceptance checks (Sam's hand tests)

1. With Ezra off, the app works as today, and the pill says agents are off.
2. Type a build request in the Agents tab and watch each step appear. The pill shows progress.
3. A budget HOLD shows up on the pill. Approving it from the panel resumes the task.
4. Say "Ezra, add a word count to textkit". It answers "on it", and later speaks the result and shows a card.
5. Old memories are still on disk but no longer appear in prompts. Lessons do.
