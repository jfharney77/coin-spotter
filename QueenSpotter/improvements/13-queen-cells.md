# 13. Queen cell spotting

Area: pipeline. Size: M. Needs: nothing. Spends: a small evaluation run.

## Why

Much of the reason to look for a queen is to know the colony's state. Queen cells answer a related question and are far easier to see: a peanut-shaped wax cell about 25 mm long hanging off the comb, roughly 100 pixels in the photo and unmoving. Spotting one matters a great deal (the colony is preparing to swarm, or replacing its queen), and a beekeeper scanning for a 20 mm bee can miss them at the frame's lower edge. Pass 1 is already looking at every tile; asking about cells costs a few output tokens.

## What changes

1. The pass 1 answer gains one field:
   ```json
   "cells": [ { "x": 0, "y": 0, "width": 0, "height": 0,
                "kind": "queen_cell | queen_cup | unsure",
                "state": "open | capped | hatched | unclear",
                "confidence": "high | medium | low" } ]
   ```
   A cup is the small empty acorn-shaped start of a cell, common and harmless; a cell is drawn out and charged or capped.
2. The prompt adds one paragraph describing cells and cups, where they sit (lower edge and face of the comb), and the lookalikes: drone brood domes and burr comb.
3. Cells are merged across tiles like candidates. No pass 2 for cells in this version.
4. Speech, after the queen verdict and only for medium or high confidence cells, not cups: "Two queen cells, lower edge. One capped." Counts above three are spoken as "several".
5. A Settings switch, on by default, since some beekeepers will not want the extra talk.
6. History draws cell boxes in a second colour, and the inspection log (spec 22) counts them per frame side.

## Where

`Core/Sources/QueenCore/Types.swift` (`CellFinding`, optional on the locate reply so older saved records decode), `ClaudeRequests.swift` (schema), `Prompts.swift` and `eval/prompts/pass1.txt`, `Geometry.swift` (merge), `Phrases.swift`, `App/ScanPipeline.swift`, `ScanPhotoView.swift`.

## Done when

- Parsing tests: replies with and without `cells`, and with unknown kinds, parse to typed results.
- Phrase tests for none, one, several, capped and open.
- A rehearsal on 30 tiles (15 with cells, 15 without, including drone brood) shows the added paragraph does not lower queen recall on the spec 03 set, and reports cell recall and false alarms.

## Risks

- Images with labelled queen cells must be found and licence-checked; none are in the current set.
- A longer prompt and schema can pull attention from the main job. If queen recall drops outside the noise, cells move to a separate, optional request on the one or two tiles covering the frame's lower edge.
- A false "queen cells" call causes real worry. Keep the wording to what was seen, and never advise action.
