# 19. Deferred scans without signal

Area: reliability. Size: M. Needs: nothing. Spends: nothing extra.

## Why

Apiaries are often where phones do not work. Today a request with no connection waits up to 60 seconds, says "No signal", and the scan is lost. The photo was the hard part to get: the frame was out, held still, in good light. Throwing it away wastes the inspection.

## What changes

1. When the connection is down, or drops mid-scan, the photo and what is known so far (gate metrics, any dot found on the phone, tiles already answered) are saved as a pending scan. Speech: "No signal. Photo saved." If DotFinder saw a dot: "Possible marked queen, lower left, unconfirmed. Photo saved."
2. Pending scans are files in `Documents/Scans/pending/`, so they survive the app being closed.
3. When a connection returns, pending scans run oldest first, one at a time, under the spending cap (spec 18). Requests already answered are not sent again.
4. What is spoken depends on when:
   - within 2 minutes of the photo and still in the same session: spoken in full, with age, "From a minute ago: queen, likely, upper right."
   - later in the same session: only a positive is spoken, as "Earlier photo, frame four: queen, likely."
   - after the session: nothing is spoken. History shows them with a "checked later" tag, and a notification says "3 saved photos checked: queen seen in 1."
5. iOS lets an app finish network work in the background for a short while. Requests use a background `URLSession` so pending scans complete on the drive home without the app open. Results are stored and shown at next launch.
6. A limit: at most 40 pending photos, about 150 MB at full size. Past that, the oldest are dropped with a warning at the time ("Storage for saved photos is full").
7. Settings: "Check saved photos automatically" (on), and a button to run or discard them.

## Where

`App/PendingScans.swift` (new: store, queue, resume), `App/ClaudeClient.swift` (background session variant), `App/ScanPipeline.swift` (save on offline, resume entry point), `Core/Sources/QueenCore/Phrases.swift` (aged verdicts), `Types.swift` (`PendingScan`, Codable), `HistoryView.swift`, `SettingsView.swift`.

## Done when

- Pipeline tests with a fake transport that is offline then online: the scan is saved, resumed, and finishes with the same verdict a live scan gets; answered tiles are not re-sent.
- Phrase tests for the three ages.
- A pending file written, the process ended, and a fresh pipeline started: the scan is picked up.

## Risks

- Background sessions deliver results through delegate callbacks and relaunch the app; this is the fiddliest iOS code in the project and cannot be tested on Linux. Build the foreground path first and ship it alone if the background part drags.
- A late "queen, upper right" refers to a frame long since put back. The wording must always carry the age or the frame number (spec 22).
