# 03. Prompt round three

Area: prompts. Size: M. Needs: 01. Spends: nothing (subscription tokens through subagents).

## Why

`Prompts.swift` still holds the first draft. Two rehearsal rounds ended at 6 of 8 with every variant tied, so they could not rank anything. The rounds were too easy in one way and too small in every way: the queen sat in the middle of 7 of 8 tiles, all tiles were clean at 40 cm, and one image moved recall by 12.5 points. The lessons were clear though: the model finds her and then will not commit, drones are never reported, and one `unsure` box per empty tile is the going rate.

## What changes

1. A rehearsal set that can tell variants apart: 48 tiles from the `iterate` split after spec 01, made in `tiles` mode so the queen falls wherever she falls. Half with a queen (half of those marked), a quarter no-queen with drones labelled, a quarter no-queen without. Conditions: 24 clean at 40 cm, 8 at 55 cm, 8 with motion blur, 8 with veil mesh.
2. Each tile is read three times per variant by separate agents, so answer stability is measured and a single odd answer does not decide a round.
3. Round three variants, all starting from round 2's v3:
   - A: the commitment rule from round 2 v1 added (clearly longer than every neighbour, abdomen past the wing tips: queen, medium).
   - B: A plus the paint-mark and hard-case paragraph from round 2 v2.
   - C: B with a worked example of each outcome written as prose, including one empty answer.
4. Scoring adds two columns: candidates per no-queen tile (each one is a paid pass 2 call), and agreement across the three reads.
5. The stop rule from the spec stands: two rounds with no gain ends it. The winner replaces the draft in `Prompts.swift` and `eval/prompts/pass1.txt` in one commit.

## Where

`eval/rehearsal/round3/` (not committed), `eval/report/rehearsal.md`, `eval/prompts/round3/`, `Core/Sources/QueenCore/Prompts.swift`.

## Done when

- The report shows, per variant, recall with interval, false alarms, pass 2 load and agreement, split by condition.
- Either a variant beats the others outside the interval and is adopted, or the report says plainly that wording is not the limit and names what is (pixels, most likely).
- The prompt-mirror test (spec 25) passes after the swap.

## Risks

- Agents are not the bare API. Anything adopted here is provisional until spec 07 confirms it with real calls.
- 144 reads per variant is about 430 agent runs a round. Run it as a workflow, in the hour before a usage reset.
