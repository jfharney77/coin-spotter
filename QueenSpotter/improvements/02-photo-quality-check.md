# 02. Photo quality check before spending

Area: pipeline. Size: S. Needs: nothing. Spends: nothing (saves money).

## Status: built 2026-12-10, not yet run on a device

What exists: `PhotoCheck.swift` and its tests, the check in `ScanPipeline.search`, the retake rule in `ScanScheduler` (`retakeRequested`, `Tuning.retakeInterval`), the narrowed "sharp part" wording, a Settings switch, the figure shown in History, and `eval/tools/sharpness_table.py` with its report in `eval/report/sharpness.md`.

Where it falls short of "Done when":

- The threshold target was not met. At the chosen value (150) the check turns away 0.5 percent of clean evaluation photos and catches 61 percent of those with a 7 pixel motion blur and 83 percent with 11 pixels. The best any threshold did while rejecting under 5 percent of clean photos was 72 and 89 percent. The clean images vary seventeen-fold in sharpness, so no single figure separates them from blurred ones. A blur measure that divides out contrast (re-blurring the photo and comparing) was tried and did worse.
- The threshold is a guess for the glasses. Most evaluation images are 640 pixel pictures enlarged, not glasses photos. If the glasses' photos are softer than these, every photo will be called blurred; the Settings switch exists for that case, and the footer says so. Recalibrate with spec 06 or 23.
- The test for blur uses blur in every direction. A one-way 9 pixel blur on the high-contrast test picture stays above the threshold, which matches the measured weakness.

## Why

SceneGate judges the video stream, at 320 pixels on the long side. The still photo that follows can be blurred by a head movement during the shutter, and nothing checks it. A blurred photo still goes out as six tiles, costs about 13 cents on Opus, takes 12 seconds, and comes back "too blurry". The review of phase 1 also found the stream sharpness threshold lets soft frames through.

## What changes

1. A new pure function in Core, `PhotoCheck.assess(_ photo: PixelImage) -> PhotoQuality`, run on the photo before tiling. It returns `good`, or one of `blurred`, `tooDark`, `tooBright`, `notComb`, with the numbers behind it.
2. Blur is measured per region, not for the whole photo: the photo is split into a 4 x 4 grid and the Laplacian variance is taken in each cell that passes the comb colour test. The photo fails when the median over comb cells is under `Tuning.photoMinSharpness`. A photo sharp in the middle and soft at the edge passes, and the soft cells are noted.
3. On failure the scan ends at once with the existing "can't tell" verdict and the matching coaching line ("Blurred. Hold still."), and an automatic recapture is allowed without waiting for the 5 second scan interval, up to `maxAutomaticRescans`.
4. Soft cells in an otherwise good photo: tiles that fall wholly inside soft cells are dropped, and the verdict wording becomes "No queen seen in the sharp part of this side."
5. The threshold is set from data, not guessed: `degrade.py` already produces blurred variants, so a script reports the sharpness measure for clean and blurred versions of every image and picks the threshold that separates them best.

## Where

`Core/Sources/QueenCore/PhotoCheck.swift` (new), `Tuning.swift`, `Phrases.swift`, `App/ScanPipeline.swift` (`search`), `eval/tools/sharpness_table.py` (new).

## Done when

- Tests: a sharp synthetic bee texture passes; the same texture with a 9 pixel motion blur fails; half sharp, half blurred passes with the right cells flagged.
- The threshold report shows under 5 percent of clean images rejected and over 90 percent of motion-blurred ones caught, on the evaluation images.
- A blurred photo spends nothing: the History entry shows zero requests.

## Risks

- Sharpness depends on scale. The measure must be taken at the photo's own resolution and the threshold re-derived once phase 0 gives the real photo size.
- Dense, dark bee clusters have little edge energy. Use the comb test to choose cells, and never reject on fewer than 3 comb cells.
