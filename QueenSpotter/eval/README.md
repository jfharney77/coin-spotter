# Queen Spotter evaluation harness

Measures whether Claude can find the queen in what the glasses camera sees. Three scripts:

- `degrade.py` turns labelled photos into glasses-resolution tiles and writes their ground truth.
- `score.py` scores a file of answers against that ground truth.
- `run_eval.py` gets the answers from the Claude API (costs money) and scores them.

The spec is `../SPEC.md`, section "Evaluation".

## Setup

```
cd QueenSpotter/eval
uv venv .venv
uv pip install --python .venv/bin/python numpy==2.3.5 pillow==12.0.0 anthropic==2.17.0 pytest==9.0.1
.venv/bin/python -m pytest
```

The pins are also in `pyproject.toml`. The tests make their own synthetic photos, need no data and no network, and take about 20 seconds.

## 1. Degrade

Input is a manifest: a JSON list (or `{"images": [...]}`, or JSON Lines) of

```json
{ "id": "a1", "path": "raw/set/a1.jpg", "width": 4000, "height": 3000,
  "queens": [ { "x": 0, "y": 0, "width": 0, "height": 0, "marked": false } ],
  "has_drones": false, "source": "set", "licence": "CC BY 4.0", "split": "iterate" }
```

Boxes are pixels in the original photo, origin top left. Relative paths are taken from the manifest's folder unless `--image-root` is given. The default manifest is `data/manifest.json`.

A rehearsal set of N tiles from the iterate split, one tile per photo, at 40 cm, no added degradation:

```
.venv/bin/python degrade.py --split iterate --limit N --out rehearsal/round1 --seed 1
```

The full grid the spec asks for (three distances, with and without mesh) on the held-back split:

```
.venv/bin/python degrade.py --split holdout --distances 25,40,55 --conditions clean,mesh --out data/degraded/holdout --seed 1
```

Output: `OUT/images/<image id>.jpg` and `OUT/labels.json`. Image ids look like `a1__photo_d40__clean__t0` (source id, camera and distance, condition, tile number).

What it does to each photo:

1. Resamples it so the queen (the longer side of her box) is the length the glasses would give. Photo: 85 px at 40 cm, so 136 px at 25 cm and 62 px at 55 cm. `--camera stream` uses 27 px at 40 cm. `--queen-px` replaces the 40 cm figure once phase 0 has measured it.
2. A photo with no queen is resampled as if it held a queen of the typical size for its `source` dataset (the median queen length as a fraction of the photo's long side), or `--assumed-queen-fraction`.
3. Cuts out one window of at most 1792 px a side with the queen whole and at a random place in it (`--mode crop`, the default), or every overlapping tile as the app's Tiler would (`--mode tiles`, 15 percent overlap). Queen boxes are moved into tile coordinates. A queen cut by a tile edge keeps a `visible_fraction`; under 0.5 she does not count as present in that tile.
4. Applies the condition. `clean` is nothing. `blur`, `jpeg`, `glare`, `mesh` can be joined with `+`, and `all` is all four. Order: mesh, glare, motion blur, JPEG.
5. Saves at JPEG quality 90, the quality the app sends.

`--limit N` takes N usable source photos in an order fixed by the seed, keeping the split's share of queen and no-queen photos. A photo is not usable when its queen is so small that reaching the target would mean enlarging it more than `--max-upscale` (default 1.5); those are listed under `skipped` in `labels.json` and on stderr. The same manifest, arguments and seed give byte-identical output.

`labels.json`:

```json
{ "meta": { "...": "the arguments and counts" },
  "images": {
    "a1__photo_d40__clean__t0": {
      "file": "images/a1__photo_d40__clean__t0.jpg", "width": 655, "height": 491,
      "source_id": "a1", "split": "iterate", "source": "set", "licence": "CC BY 4.0", "has_drones": false,
      "has_queen": true, "marked": false,
      "queens": [ { "x": 292.6, "y": 221.9, "width": 85.0, "height": 35.0, "marked": false, "visible_fraction": 1.0 } ],
      "condition": "photo/40cm/clean",
      "conditions": { "camera": "photo", "distance_cm": 40, "degradations": [], "queen_px": 85.0, "scale": 0.1638,
                      "upsampled": false, "size_basis": "queen_box", "mode": "crop",
                      "tile": { "index": 0, "of": 1, "x": 0, "y": 0, "frame_width": 655, "frame_height": 491 } } } },
  "skipped": [ { "id": "b7", "reason": "would need enlarging 2.07x ..." } ] }
```

## 2. Score

```
.venv/bin/python score.py --labels rehearsal/round1/labels.json --predictions rehearsal/round1/predictions.json \
    --out rehearsal/round1/score.json --markdown rehearsal/round1/score.md
```

It prints the table and the lists of missed and false-alarm image ids, and writes the same as JSON and Markdown. `--predictions` takes several files and merges them, so one file per image or per agent works.

### Predictions format

One pass 1 answer per image, exactly as in the spec, with coordinates in pixels of the tile the model was shown:

```json
{ "view": "bees_on_comb", "comb": "brood",
  "candidates": [ { "x": 290, "y": 220, "width": 88, "height": 36,
                    "kind": "queen", "confidence": "high", "reason": "long tapered abdomen" } ] }
```

Accepted file shapes:

- by prompt variant: `{ "variant-a": { "<image id>": {answer}, ... }, "variant-b": { ... } }`
- no variants: `{ "<image id>": {answer}, ... }` (scored as variant `default`)
- records, as a JSON list or JSON Lines: `{ "id": "<image id>", "variant": "variant-a", "view": ..., "comb": ..., "candidates": [...] }`
- the file `run_eval.py` writes: `{ "run": {...}, "variants": {...} }`

An answer with an `"error"` key is counted as an error and left out of the rates. Images with no answer are left out and counted under "no prediction".

### What the numbers mean

An image has a queen if at least one queen box is at least half inside the tile. A candidate is a positive call if `kind` is `queen` and `confidence` is `medium` or `high`. It matches a label two ways, both reported:

- IoU: intersection over union with the label box of at least `--iou` (default 0.3).
- Centre: the candidate's centre is inside the label box (`--centre-margin 0.25` grows the box by a quarter of its size on each side).

Per variant and condition (`all`, and each `camera/distance/degradations`):

- Recall: share of queen images with a positive call matching a queen. Also split into marked and unmarked queens.
- False alarms, no-queen images: share of no-queen images with any positive call.
- False alarms, all images: share of all images with a positive call that matches no queen. This includes a box on a worker or drone in an image that does hold a queen.
- Honest share of misses: of the queen images that were missed, the share where the answer was honestly unsure: a `queen`/`low` or `unsure` candidate on the queen, or a `view` of `too_far` or `too_blurry`, and no positive call elsewhere. The other kinds of miss are `positive_elsewhere` (confident and wrong), `silent` (no candidates, the app would say "not on this side") and `other` (called her a drone, or unsure somewhere else).
- Brackets are 95 percent Wilson intervals. With ten images they are wide; read them.

`--stage final` scores the verdict after pass 2. It reads the `verify` object `run_eval.py` attaches to a candidate: positive if pass 2 says queen with high confidence or sees a paint mark on a queen; unsure if pass 2 says queen with less confidence, or cannot tell after a high-confidence pass 1; otherwise not a call. Rehearsal answers have no `verify`, so use the default `--stage pass1` for them.

`--stage spoken` is `final` with one more of the app's rules: two queens in one photo are "possible" at most, so neither is a call. It is the closest to what the wearer hears.

The report also gives, for each variant: precision (how often a call is right), how often the place named would be the right ninth of the picture, recall by the queen's length in pixels, recall with each source counted once, the weakest conditions, and how often each of pass 1's confidence words was right.

    python score.py ... --csv report/x.csv --wrong-ids report/wrong.txt --min-recall 0.6 --max-false-alarms 0.1

The last two make it exit with 3 when a variant falls short (centre match, all conditions together).

### Looking closer

    python tools/compare_runs.py --labels L --predictions report/a.json report/b.json
    python tools/contact_sheet.py --labels L --predictions report/a.json --out report/wrong.jpg

`compare_runs.py` counts the images two variants disagree on and says how likely that is by luck, once by image and once by source. Frames of one clip are not independent, so go by the second. `contact_sheet.py` puts every miss and false alarm on one picture.

## 3. The paid measurement

`run_eval.py` sends every tile to the Claude API through the Anthropic Python SDK and spends real money. It will not send anything unless both `--confirm-spend` and `--max-dollars` are on the command line, and the budget must be approved by the wearer first (spec: about 15 cents an image on Opus 5.5).

Free rehearsal of the whole path with a fake client:

```
.venv/bin/python run_eval.py --labels data/degraded/holdout/labels.json --out report/dryrun.json --report-dir report --dry-run
```

The real run (do not run without an approved budget):

```
.venv/bin/python run_eval.py --labels data/degraded/holdout/labels.json \
    --pass1-prompt a=prompts/pass1_a.txt --pass1-prompt b=prompts/pass1_b.txt --pass2-prompt prompts/pass2.txt \
    --model claude-opus-5-5 --effort medium \
    --out report/opus_medium.json --report-dir report \
    --confirm-spend --max-dollars 20
```

- Credentials: `ant auth login`, or set `ANTHROPIC_API_KEY`. The key is read by the SDK and never written anywhere.
- Before sending, it prints the expected and worst-case cost and refuses if the expected cost is above the cap. During the run each request reserves its worst-case cost (input plus 8000 output tokens) before it is sent, so the total cannot pass the cap. If the cap stops it, the exit code is 2; rerun with `--resume` and a higher cap to finish without paying twice.
- Request shape, per the spec: `max_tokens` 8000; `output_config.effort` set explicitly; structured output through `output_config.format`; each image block carries `"transformations": {"oversized_image": "error"}`; on Opus 5.5 and Sonnet 5.5 the `server-side-fallback-2026-07-01` beta with `fallbacks: "default"` (Haiku 5.5 has no server-side fallback, so it is left off); no `thinking`, `temperature` or `tool_choice`. The SDK sends `anthropic-version: 2026-10-21`.
- Pass 1: one request per tile. Pass 2: for each candidate above `low` (at most 4, highest confidence first, drones last), one request with a 448 x 448 crop at twice native size and a 1024 x 1024 context crop.
- Cost is computed from each reply's `usage` at the prices in `PRICES` at the top of the file (Opus 5.5 $4/$20, Sonnet 5.5 $2/$10, Haiku 5.5 $0.10/$0.50 per million tokens in/out, checked 2026-12-04). Pass `--price-in` and `--price-out` for any other model.
- Output: the predictions file (same format as above, plus `verify`, `usage`, `dollars` and `seconds` per image) and, with `--report-dir`, `<model>_<effort>.json` and `.md` holding cost and time per image, the pass 1 scores and the final scores.

Prompt files are plain text. A line reading `---USER---` splits the system prompt (above) from the user message (below); without it the whole file is the user message. A `.json` file with `system` and `user` keys also works. `{width}` and `{height}` in the user text become the tile's pixel size. The user text is placed after the image.

## Prompts and schemas come from the app

`prompts/pass1.txt`, `pass2.txt`, `confirm_dot.txt` and the two answer schemas (`pass1.schema.json`, `pass2.schema.json`) are written from the Swift package, so the evaluation sends what the app sends. Do not edit them by hand. After changing `Prompts.swift` or a schema in `ClaudeRequests.swift`, regenerate them:

    cd ../Core && QUEEN_PROMPTS_DIR=../eval/prompts swift test --filter PromptsMirrorTests

CI fails when a file is missing or differs.

Choosing what to run, and seeing the price first:

    python run_eval.py --labels data/degraded/holdout/labels.json --out report/x.json --estimate-only
    python run_eval.py ... --split holdout --sample 40 --seed 1

`--sample` takes images at random, the same ones for the same seed. `--limit` takes the first by name, which is often a single video clip. `--ids-file` runs only the images listed in a file, such as the one `score.py --wrong-ids` writes. Answers are saved to `--out` every 20 images, so `--resume` works after a crash too. It refuses when a prompt or the labels have changed since, because the scores would mix two measurements. The summary records a hash of each prompt; `app_prompt_version` is the same figure the app keeps on every saved scan as its prompt version.

## Splitting by source

    python tools/split_by_group.py --manifest data/manifest.json --out data/manifest.grouped.json --max-per-group 6

Puts every image of one source (the manifest's `group`: a video clip, a photo series) on the same side of the split, and with `--max-per-group` keeps evenly spaced frames of a long clip. It writes a new manifest and leaves the old one alone. `run_eval.py` and `score.py` warn when a source has images on both sides.

Check the result before measuring on it:

    python tools/check_manifest.py --manifest data/manifest.grouped.json

It reports missing files, wrong sizes, bad boxes, and near-identical pictures on both sides of the split. On 2026-12-16 `data/manifest.json` had 17 such pairs and the grouped split none.

## Photo sharpness

    python tools/sharpness_table.py --out report/sharpness.md

Measures the figure the app's photo check uses (`PhotoCheck.swift`) on the queen images, clean and motion-blurred, and reports what a threshold would catch. `Tuning.photoMinSharpness` was chosen from `report/sharpness.md`. Rerun it with `--threshold` after changing that value, and again once there are real glasses photos.

## Request timings

Each prediction carries `request_timings`: one entry per request with its pass (`locate` or `verify`), when it was sent and finished in seconds from the start of that image, and its token counts. The app records the same fields for each scan, so seconds per model here can be compared with what the phone sees.

## Phase 0 numbers

Not measured yet. Until they are, every size here is the spec's estimate: queen 85 px in the full photo and 27 px in the stream at 40 cm. When phase 0 gives the real figure, pass it as `--queen-px`. The strengths of blur, glare, mesh and JPEG are guesses kept as constants at the top of `degrade.py`; the veil test in phase 0 should correct the mesh.

## Known limits

- Many public photos are close-ups. Shrunk so the queen is 85 px they become small images (a 4000 px close-up becomes about 650 px), so the model searches far fewer bees than in a real 1792 px tile. Recall on those is optimistic. `width` and `height` are in the labels so results can be split by tile size.
- Each tile is scored alone. In `--mode tiles` the app would merge candidates across overlapping tiles and judge the whole photo; this harness does not.
- Queen length is taken as the longer side of her box, which is within about 8 percent of her true length at any rotation.
- Cost for a request served by a fallback model is computed at the requested model's prices; the report counts how many there were.
