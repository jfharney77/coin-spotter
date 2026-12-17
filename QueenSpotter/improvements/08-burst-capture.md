# 08. Burst capture

Area: pipeline. Size: M. Needs: 06 (transfer time must be known). Spends: nothing extra per scan in the basic form.

## Why

One photo is one chance. Heads move, bees walk across the queen, a wing catches the sun. The Evidence rules already reward two scans that agree, but they wait for a second full scan cycle, at least 5 seconds later and at full cost.

## What changes

Two steps, the second only if the first proves useful.

Step 1, pick the best of three.
1. When the gate opens, take up to three photos in a row (`Tuning.burstCount = 3`), as fast as the photo path allows.
2. Score each with `PhotoCheck` (spec 02) and send only the sharpest. The others are kept on disk until the scan ends.
3. If calibration (spec 06) shows a photo takes more than 1.5 seconds to arrive, the burst drops to two; over 3 seconds, burst is off. The tick plays once, at the first shutter.

Step 2, a second opinion from the runner-up.
1. When pass 1 on the best photo yields a candidate at medium or below, cut the same region from the second photo and send both crops to pass 2 in one request, told that they are the same spot a moment apart.
2. Evidence treats agreement across the two as one promotion, the same as two scans agreeing. She may have walked: the second crop is 1.5 times wider.
3. Costs one slightly larger pass 2 call, no extra pass 1.

## Where

`App/SpotterModel.swift` (`capturePhoto` returns an array), `App/ScanPipeline.swift` (`runGlassesScan`, choose and keep), `Core/Sources/QueenCore/Tuning.swift`, `ClaudeRequests.swift` and `Prompts.swift` for the two-crop verify, `Evidence.swift`.

## Done when

- Pipeline tests with a fake camera: three photos of differing sharpness, the sharpest is the one tiled; when the camera delivers only one, the scan proceeds as today.
- Step 2 has a table test in `EvidenceTests` for agree, disagree and missing second crop.
- The History entry says how many photos were taken and which was used.

## Risks

- Unknown until measured: whether the glasses can take photos back to back at all, and whether each one interrupts the stream. If not, this spec reduces to "retake once when PhotoCheck fails", which spec 02 already does.
- Battery and heat. Three full photos per scan triples the transfer load. Count photos per session and fall back to single shots after a thermal warning.
