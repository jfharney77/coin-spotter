# 04. Rehearse the verify pass

Area: prompts. Size: M. Needs: 01. Spends: nothing (subscription tokens).

## Why

Pass 2 decides what is spoken. A pass 1 candidate only becomes "Queen, likely" when pass 2 says queen with high confidence. Yet pass 2 has never been tried on a single image: both rehearsal rounds scored pass 1 alone. Its prompt, its crop sizes (448 pixel crop at twice native size, 1024 pixel context) and the meaning of its confidence levels are all guesses.

## What changes

1. A crop set built from labels, not from pass 1 output, so pass 2 is measured on its own: for each image in the `iterate` split, cut the verify crop and the context crop exactly as `ScanPipeline` does, centred on
   - the labelled queen (target answer: queen),
   - a labelled drone where there is one (drone),
   - two workers chosen at random, one of them the longest-looking bee pass 1 flagged in earlier rounds where known (worker).
2. Offsets: half the queen crops are centred with a random shift of up to 30 percent of the box, because pass 1 boxes are not exact.
3. Variants to compare, three reads each:
   - the current prompt and crops;
   - context crop first, close crop second, with a sentence saying which is which;
   - close crop at three times native size instead of two.
4. Measures: of true queens, the share called queen at high and at medium; of workers and drones, the share called queen at any level. A calibration table: for each stated confidence, how often the answer was right.
5. Evidence rules are checked against the table. If "queen, medium" turns out right 9 times in 10, the rule that it only earns "Possible queen" is too timid; if "queen, high" is right 7 times in 10, "likely" is too bold. Any change to `Evidence.swift` is proposed in the report, not made silently.

## Where

`eval/tools/make_verify_crops.py` (new; must share crop geometry with `Geometry.swift`, checked by a golden-file test), `eval/rehearsal/verify1/`, `eval/report/verify.md`, `Prompts.swift` and `Evidence.swift` if the results call for it.

## Done when

- `verify.md` holds the confusion table and the calibration table per variant, with counts and intervals.
- A chosen variant, or a statement that none differs.
- A written recommendation on the Evidence thresholds, with the numbers behind it.

## Risks

- Drone labels are scarce (most images say `has_drones: unknown`). The drone row may be too small to trust; say so.
- Crops of marked queens are easy and will lift the average. Report marked and unmarked apart.
