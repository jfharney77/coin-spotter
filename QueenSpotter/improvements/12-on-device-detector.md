# 12. On-device detector for pass 1

Area: pipeline. Size: L, a project of its own. Needs: 01, and 07's result. Spends: nothing to run; GPU time to train.

## Why

Pass 1 is where the time, money and signal dependence are: six image requests, about 12 cents, several seconds, and no use without coverage. A small detector on the phone could propose candidates in under a second for free and offline, leaving a hosted model only the verify step. The original spec parks this until the evaluation says it is needed. This spec says what "it" would be, so the decision can be made quickly.

## Go or no-go

Start only if spec 07 shows one of: unmarked recall under 60 percent with the best hosted model, or median scan time over 12 seconds, or the wearer has no signal at the hives.

## What changes

1. Training data: the labelled set from spec 01 plus field scans from spec 05, pushed through `degrade.py` at many distances and conditions. Target at least 2,000 training tiles after augmentation, with the held-back split never used.
2. Model: a small single-class detector trained on this machine's RTX 4060, at 640 pixel input, tuned for recall. It is a proposer, not a judge: the working point is "catches 95 percent of queens" even at 5 to 10 boxes per photo.
3. Licence check before choosing a framework. Some popular detector code is under AGPL, which is awkward even for a personal app if it is ever shared. Prefer a permissively licensed model family.
4. Export to Core ML, run on photo tiles through the Vision framework. A new `Proposer` protocol in the pipeline has two implementations: the existing hosted pass 1, and the local one. Settings chooses: hosted, local, or local with hosted backup when it finds nothing.
5. Pass 2 is unchanged and still decides what is spoken. Offline, local proposals are announced as "Possible queen, unconfirmed" and queued for verify (spec 19).
6. The eval harness gets a `--proposer local` mode that runs the exported model through Python so both proposers are scored on the same held-back images.

## Where

`train/` (new, Python, outside the app), `App/LocalProposer.swift` (new), `App/ScanPipeline.swift` (`Proposer`), the model file added to `project.yml`, `eval/run_eval.py`.

## Done when

- On the held-back split: proposal recall at least 95 percent for marked and 85 percent for unmarked queens at 40 cm, at no more than 10 boxes per photo.
- End to end with pass 2: recall and false alarms no worse than the hosted pass 1 from spec 07.
- On the phone: proposals for a full photo in under 1.5 seconds.

## Risks

- The data may be too thin. A few hundred independent queen sightings is little for a detector; heavy augmentation helps but copies the same queens.
- The detector cannot be tested on Linux in its Core ML form. The Python and Core ML outputs must be compared on a fixed set of tiles in CI on the Mac runner.
