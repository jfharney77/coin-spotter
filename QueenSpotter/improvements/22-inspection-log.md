# 22. Inspection log

Area: app. Size: M. Needs: 21. Spends: nothing.

## Why

History is a flat list of scans from one session. A beekeeper thinks in inspections: on this date, in this hive, the queen was seen on frame 6, there were cells on frame 4, frames 1 and 10 were honey. Most keep such notes on paper, after the gloves come off, from memory. The app already knows most of it.

## What changes

1. An inspection is one session on one hive profile. It groups scans into frame sides: a new side begins at each scene change the scheduler already detects, and "next frame" (spec 20) or a long gap with the gate closed advances the frame count.
2. Frame numbers are a best guess and labelled as such: "about frame 4". The log is editable afterwards.
3. For each frame side the log keeps the best verdict, the comb type pass 1 reported (brood, honey, pollen, empty, mixed), queen cells if spec 13 is in, and the best photo.
4. A summary at the end of the session, spoken once on "stop" and shown on screen:
   "Hive three. Eight frame sides scanned. Queen seen on about frame five, marked green. Mostly brood on four frames, honey on two."
   When she was not seen: "Queen not seen. Six frame sides scanned." Never "queenless".
5. Across inspections, per hive: date last seen, a list of inspections, and a plain reminder on the profile, "Queen last seen 23 days ago."
6. Export: a hive's log as CSV (date, hive, frame, side, verdict, comb, cells, cost) and one inspection as a text note fit for pasting into a beekeeping app or a notebook, through the share sheet.
7. Voice notes, small and optional: after "note", the next sentence from the speech transcript is attached to the current frame side ("note: lots of drone brood"). Text only; no audio is kept.

## Where

`Core/Sources/QueenCore/Inspection.swift` (new: grouping scans into sides, summary rules, CSV writer, all pure), `Phrases.swift` (summary sentences), `App/InspectionStore.swift` (new), `App/ScanPipeline.swift` (scene and frame counters on `ScanRecord`), `App/Views/InspectionsView.swift` (new, replacing the flat History as the top level; a scan list remains inside each inspection), `Commands.swift` for "note".

## Done when

- Core tests: a scripted run of scans and scene changes groups into the expected sides; the best verdict of a side wins; summary sentences for seen, not seen, marked, and nothing scanned.
- CSV has a header, one row per frame side, and round-trips through a parser in the test.
- Scans saved before this change appear as one inspection per day with "frame unknown".

## Risks

- Frame counting by scene change will be wrong often: people look away, put a frame down, pick it up again. Say "about", keep it editable, and do not build anything on exact numbers.
- The summary invites reading too much into it. It reports what was seen and nothing about colony health.
