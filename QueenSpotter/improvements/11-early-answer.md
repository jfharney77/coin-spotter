# 11. Early answer from the likeliest tiles

Area: pipeline. Size: M. Needs: nothing. Spends: nothing extra, sometimes less.

## Why

Pass 1 sends every tile at once and waits for all of them before pass 2 starts. The scan is as slow as its slowest tile. Yet the queen is in one tile, and replies come back at different times. If tile 2 answers "queen, high" after 3 seconds, the wearer hears nothing until tile 5 has finished saying "no candidates".

## What changes

1. Act on each reply as it lands. As soon as any tile returns a candidate with kind queen at high confidence, pass 2 for that candidate starts at once, without waiting for the remaining tiles.
2. If that pass 2 confirms queen at high confidence, the verdict is spoken then. The remaining tiles are left to finish; their results still go into the record and may add a note, but they cannot overturn the spoken verdict in this scan unless one holds a second high-confidence queen, in which case the correction rule in Evidence applies ("possible" at most) and a short follow-up is spoken.
3. "Not on this side" still needs every tile, because it is a claim about the whole photo.
4. Order matters when the network is slow or a provider limits parallel requests. Tiles are ranked before sending: more brood-coloured comb first, more bee texture first, the centre before the corners. With a concurrency limit of N, the top N go first.
5. An optional saving, off by default: `Tuning.stopAfterConfirmedQueen`. When on, tiles not yet sent are never sent after a confirmed queen. It only matters under a concurrency limit.

## Where

`App/ScanPipeline.swift` (`search` becomes an async stream of tile results), `App/ClaudeClient.swift` (`sendAll` yields results as they complete, with an optional concurrency limit), `Core/Sources/QueenCore/Tiler.swift` (ranking), `Evidence.swift` (a late second queen).

## Done when

- Pipeline tests with a fake transport that answers tiles at chosen delays: the verdict event comes before the slowest tile's reply; a late second queen downgrades to "possible" with one follow-up sentence; with no early queen, behaviour matches today's.
- Tile ranking has a property test: ranking never drops or duplicates a tile.
- Spec 24's timing shows the gain: median time to verdict on found-queen scans, before and after.

## Risks

- Speaking early and then correcting is worse than waiting. The correction path should be rare; count how often it fires in the evaluation set before turning this on by default.
- Merging candidates across overlapping tiles assumes all tiles are in. An early candidate near a tile edge may be a clipped duplicate of a better box in the neighbour. Start pass 2 early only for boxes that sit clear of the overlap band, or whose neighbour has already answered.
