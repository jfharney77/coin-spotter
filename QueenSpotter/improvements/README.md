# Queen Spotter: 25 improvements

Written 2026-12-10 against `main` plus the `openrouter-provider` branch. Each file is a spec for one change.

Built so far, on the `improvements-start` branch: 02, 18, 24 and 25. Each of those files has a Status section saying what exists and where it differs from the spec. The rest are not built.

A further [100 smaller improvements](100-smaller-improvements.md), none of them needing a device or spending money, are built and listed separately. They include parts 2 and 3 of spec 01 as a tool, `eval/tools/split_by_group.py`.

A second set of [100 more improvements](100-more-improvements.md) followed on 2026-12-16, on the same terms.

Sizes: S is under a day of agent work, M is a workflow of a few agents, L is a project of its own.

"Needs" lists what must exist first. "Spends" marks work that costs API money and so needs a budget agreed beforehand.

## Does it find the queen? (evaluation and prompts)

| # | Spec | Size | Needs | Spends |
|---|---|---|---|---|
| 01 | [Leak-free dataset split](01-leak-free-dataset.md) | M | | |
| 02 | [Photo quality check before spending](02-photo-quality-check.md) | S | | |
| 03 | [Prompt round three](03-prompt-round-three.md) | M | 01 | |
| 04 | [Rehearse the verify pass](04-verify-pass-rehearsal.md) | M | 01 | |
| 05 | [Field scans into the evaluation set](05-field-scans-into-eval.md) | S | | |
| 06 | [Calibration screen](06-calibration-screen.md) | M | a device | |
| 07 | [Compare providers and models](07-provider-comparison.md) | M | 01 | yes |

## Finding her better (pipeline)

| # | Spec | Size | Needs | Spends |
|---|---|---|---|---|
| 08 | [Burst capture](08-burst-capture.md) | M | 06 | |
| 09 | [Position relative to the frame](09-frame-relative-position.md) | M | | |
| 10 | [Follow the queen in the stream](10-follow-the-queen.md) | L | a device | |
| 11 | [Early answer from the likeliest tiles](11-early-answer.md) | M | | |
| 12 | [On-device detector for pass 1](12-on-device-detector.md) | L | 01, 07 | |
| 13 | [Queen cell spotting](13-queen-cells.md) | M | | small |

## Providers, cost and signal

| # | Spec | Size | Needs | Spends |
|---|---|---|---|---|
| 14 | [Cerebras and Ollama in the app](14-cerebras-and-ollama.md) | M | | |
| 15 | [Image limits per model](15-image-limits-per-model.md) | M | | |
| 16 | [Fallback chain](16-fallback-chain.md) | S | | |
| 17 | [A model for each pass](17-model-per-pass.md) | S | 07 for the defaults | |
| 18 | [Spending cap](18-spending-cap.md) | S | | |
| 19 | [Deferred scans without signal](19-deferred-scans.md) | M | | |

## Using it at the hive

| # | Spec | Size | Needs | Spends |
|---|---|---|---|---|
| 20 | [Capture button and voice commands](20-button-and-voice.md) | M | a device | |
| 21 | [Hive profiles](21-hive-profiles.md) | S | | |
| 22 | [Inspection log](22-inspection-log.md) | M | 21 | |

## Building it with confidence

| # | Spec | Size | Needs | Spends |
|---|---|---|---|---|
| 23 | [Session recorder and replay](23-recorder-and-replay.md) | M | | |
| 24 | [Scan timing breakdown](24-timing-breakdown.md) | S | | |
| 25 | [CI checks for prompts and harness](25-ci-checks.md) | S | | |

## Suggested order

1. 25, 02, 24, 18: small, no device, each removes a way to waste money or time.
2. 01, then 03 and 04 together: the numbers these produce decide whether the unmarked search is worth more work.
3. 06 and 23 at the first session with the glasses; 05 from then on.
4. 07 with a budget, then 17 and 16 using what it finds.
5. The rest by appetite. 12 only if 07 says the hosted models are not good enough.
