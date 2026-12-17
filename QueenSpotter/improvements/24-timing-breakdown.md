# 24. Scan timing breakdown

Area: tooling. Size: S. Needs: nothing. Spends: nothing.

## Status: built 2026-12-10, screens not yet compiled or run on a device

What exists: `Timings.swift` (`ScanTimings`, `RequestTiming`, steps, the slowest-step sentence, medians), per-request times from `ClaudeClient.sendTraced`, timings on every `ScanRecord`, "Getting the photo" after 3 seconds, a "Where the time went" section in each History entry, medians against the targets and a CSV export in Settings, and `request_timings` in `run_eval.py`.

Differences from the text below:

- No first-byte time, as the Risks section allowed. Requests are not streamed, so first byte and finish are nearly the same moment.
- No "speech started" time. The pipeline hands the sentence to the announcer and does not hear back.
- The clock is the pipeline's injected one, which in the app is the wall clock, not a monotonic one. A clock change during a scan would skew that scan's times.
- History shows the steps as a list of seconds, not bars.

## Why

The spec sets targets: a spoken result within 4 seconds for a marked queen and 12 for a full search. A scan record holds two numbers, seconds to the photo and seconds to the verdict. When a scan takes 19 seconds, nothing says whether the glasses were slow to send the photo, the JPEG encoding of tiles dragged, one tile's request stalled, or pass 2 waited on a rate limit. Several other specs here (08, 11, 16, 17) are about speed and need a before and after.

## What changes

1. A `ScanTimings` value on each scan record, all in seconds from the tick:
   - photo requested, photo arrived (and its size in bytes and pixels),
   - quality check done, tiles cut and encoded,
   - for each request: pass, tile index, sent, first byte, finished, status, retries, input and output tokens, served by which backend,
   - pass 1 complete, pass 2 complete, verdict ready, speech started.
2. Times come from one injected monotonic clock, so tests are exact and wall-clock changes cannot skew them.
3. History shows a scan's timings as a simple bar list (capture, prepare, locate, verify, speak), with the slowest step named in words: "Slowest step: waiting for tile 4, 7.2 s."
4. Settings shows session medians against the targets: "Full search: median 10.4 s (target 12). Marked: median 3.1 s (target 4)."
5. An export of all timings as CSV, for comparing builds.
6. The eval harness records the same per-request fields, so latency per model in spec 07 is measured the same way as on the phone.
7. One behaviour change, small: the "still working" sound interval stays at 3 seconds, but when the photo itself takes over 3 seconds to arrive the app says "Getting the photo" once, so a slow transfer is not mistaken for slow thinking.

## Where

`Core/Sources/QueenCore/Types.swift` (`ScanTimings`, `RequestTiming`, Codable and optional on the record), `App/ClaudeClient.swift` (per-request times; first byte needs the URLSession task metrics or a bytes stream), `App/ScanPipeline.swift`, `HistoryView.swift`, `SettingsView.swift`, `eval/run_eval.py`.

## Done when

- A pipeline test with a fake transport and a simulated clock produces exactly the expected timings, including a retried request.
- Old records without timings still load.
- The medians shown in Settings match a hand calculation over a fixture of ten records.

## Risks

- Little. The main one is clutter in History; keep the bars collapsed by default.
- First-byte time through `URLSession` on iOS cannot be checked on Linux; if it proves awkward, drop that one field.
