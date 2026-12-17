# Photo sharpness on the evaluation images

188 queen images measured, each resampled so the queen is 85 px long (8 of 196 left out because that needs more than 1.5x enlargement). Written by `eval/tools/sharpness_table.py`.

The figure is PhotoCheck's: the median, over a 4 x 4 grid, of the variance of the Laplacian on a patch at the middle of each cell.

| Condition | 5th percentile | Median | 95th percentile |
|---|---|---|---|
| Clean | 195 | 793 | 3367 |
| Motion blur, 4 px | 71 | 290 | 1095 |
| Motion blur, 7 px | 33 | 118 | 454 |
| Motion blur, 11 px | 19 | 75 | 273 |

## Thresholds

For each blur length: the threshold that catches the most blurred photos while turning away at most 5% of clean ones.

| Blur | Threshold | Clean photos rejected | Blurred photos caught |
|---|---|---|---|
| 4 px | 194 | 5% | 32% |
| 7 px | 192 | 4% | 73% |
| 11 px | 189 | 4% | 89% |

## The threshold the app uses: 150

`Tuning.photoMinSharpness`. Set low on purpose: a threshold that is too high calls every photo blurred, and none of these images came through the glasses.

| Condition | Photos under the threshold |
|---|---|
| Clean (wrongly turned away) | 0.5% |
| Motion blur, 4 px (caught) | 23% |
| Motion blur, 7 px (caught) | 61% |
| Motion blur, 11 px (caught) | 83% |

## Same photo, before and after

How far the figure falls when one photo is blurred, as blurred divided by clean.

| Blur | 5th percentile | Median | 95th percentile |
|---|---|---|---|
| 4 px | 0.25 | 0.33 | 0.63 |
| 7 px | 0.08 | 0.14 | 0.34 |
| 11 px | 0.05 | 0.10 | 0.20 |
