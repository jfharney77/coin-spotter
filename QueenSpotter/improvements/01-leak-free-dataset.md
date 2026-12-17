# 01. Leak-free dataset split

Area: evaluation. Size: M. Needs: nothing. Spends: nothing.

## Why

Every recall figure so far rests on a weak set. Of 196 queen images, 142 are frames from four video clips, so the same queen on the same comb appears dozens of times. The split into `iterate` and `holdout` is made per image, so near-identical frames sit on both sides and the held-back score will flatter any prompt tuned on the other side. Only 11 images show a whole frame, which is the view the glasses give.

## What changes

1. Group before splitting. Every manifest entry gets a `group` that names its true source: one clip, one photo series, one uploader's hive. Today `group` mostly equals the image id. A small tool assigns groups from the source path and, for video sets, from the clip name.
2. Split by group, 60/40, with a fixed seed, keeping the share of marked, unmarked and no-queen images close in both halves. No group may straddle the split.
3. Thin the clips. Keep at most 6 frames per clip, chosen at even spacing, so four clips cannot outvote the rest. The dropped frames stay in `raw/` and are flagged `"use": false`.
4. Find more whole-frame images. A research pass looks for frame-scale photos with a visible queen (beekeeping forums with open licences, Wikimedia Commons, iNaturalist, research sets) and records the licence of each. Target: 60 whole-frame images, at least 20 with no queen and 15 with drones labelled. Unlabelled images are boxed by hand through a tiny local labelling page.
5. A committed manifest. `eval/data/` stays out of git, but `eval/manifest.lock.json` is committed: id, source URL, licence, checksum, group, split, labels. `eval/data/tools/fetch.py` rebuilds the folder from it.

## Where

`eval/data/tools/` (grouping, split, fetch), `eval/manifest.lock.json` (new, committed), `eval/DATA.md`, `.gitignore` unchanged.

## Done when

- A test fails if any group has entries in both splits.
- `DATA.md` reports counts per split by category, and the number of distinct groups behind each count.
- A clean checkout plus `fetch.py` reproduces the same `labels.json` from `degrade.py` byte for byte.
- No clip contributes more than 6 images.

## Risks

- The honest set may be small: perhaps 60 to 80 independent queen sightings. That is still better than 196 that behave like 50. The report must show intervals, as the rehearsal already does.
- Some sources may vanish. The lock file records the checksum so a missing image is reported, not silently skipped.
