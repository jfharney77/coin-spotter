# 18. Spending cap

Area: cost. Size: S. Needs: nothing. Spends: nothing.

## Status: built 2026-12-10, screens not yet compiled or run on a device

What exists: `Budget.swift` (levels, month totals, the estimate of a search), `App/SpendLedger.swift` (one JSON line per reply in `Documents/spend.jsonl`), the limits in `ScanPipeline` and `ScanScheduler`, the same-frame pause after three empty scans, the spoken sentences, and a Spending section in Settings with both limits, this session, this month and a list by day.

Differences from the text below:

- The warning says "of the budget", not "today's budget", because either limit can be the one that is near.
- When the queen is unmarked there is no cheap dot check to fall back on, so reaching the limit stops scanning outright.
- "Three in a row on the same scene" is judged by the gate: scans with no closed spell of 2 seconds or more between them. The app says "Same answer 3 times. Waiting for a new frame" once, and Scan now still works.
- Item 6 (a price field for a model with no known price) was not built. Both providers the app has today report or tabulate their prices, so nothing needs it yet. A local or unpriced backend (spec 14) will.
- The estimate for an OpenRouter model, which has no price table in the app, is the average of what this session's searches have cost; before the first search there is none.

## Why

Scans start by themselves whenever the gate opens, with the phone zipped inside a bee suit. The only brakes are one scan per 5 seconds and 120 an hour, which on Opus allows about 15 dollars an hour. The session total is shown in Settings, where nobody is looking. A gate that keeps opening on a honey super, or a phone left running on a table facing a wooden floor, spends money in silence.

## What changes

1. Two limits in Settings, in dollars: per session (default 3) and per calendar month (default 20). Zero means no limit.
2. A ledger kept on the phone: one line per reply with date, backend, pass and dollars, in a small JSON-lines file. Month totals are computed from it, so they survive restarts. The existing `.spent` event feeds it.
3. Behaviour as the session limit nears:
   - at 80 percent, once: "Eighty percent of today's budget used."
   - at 100 percent: full searches stop. "Budget reached. Marked queens only." Dot confirmations, at under a cent, continue until 120 percent, then everything stops and automatic capture switches off.
   - a manual "scan" (spec 20) after the limit is refused with the same sentence, not silently ignored.
4. Before a scan starts, its likely cost is estimated from tile count and the backend's prices; a scan that would cross the limit is not started.
5. A cheaper guard against pointless scans: after three scans in a row on the same scene with "not on this side", automatic capture waits for a scene change, however often the gate reopens.
6. Unknown prices. For an OpenRouter model the reply carries its cost. For a backend with no cost figure and no price table entry (a local model is free; a new hosted one is unknown), Settings asks for a price per million tokens or marks the cap as "cannot be enforced for this model".
7. Settings shows this session, this month, and a per-day list from the ledger.

## Where

`Core/Sources/QueenCore/Budget.swift` (new: pure rules with injected clock and ledger totals), `ScanScheduler.swift` (budget state as an input), `Phrases.swift`, `App/SpendLedger.swift` (new, file handling), `App/ScanPipeline.swift`, `SettingsView.swift`.

## Done when

- Core tests on a simulated clock: warnings fire once, searches stop at the limit, dot confirmation continues to 120 percent, month totals roll over at midnight on the first.
- The three-in-a-row rule has a scheduler test.
- Killing and reopening the app keeps the month total.

## Risks

- The estimate can be low when pass 2 runs on many candidates. Stop at the limit on actual spend, and treat the estimate as a second check.
- A cap that silences the app mid-inspection will annoy. The defaults are guesses; the sentence says why it stopped.
