# 17. A model for each pass

Area: providers. Size: S. Needs: 07 to choose defaults. Spends: nothing.

## Why

One model does everything. The three jobs are not alike. Pass 1 is six large images and most of the bill: a search job where missing nothing matters and extra candidates are cheap. Pass 2 is two small crops and a careful judgement that decides what is spoken. Dot confirmation is one crop and a yes or no. Running all three on Opus pays top price for the bulk work; running all three on a small model risks the judgement.

## What changes

1. `ScanSettings` holds three backends: `locate`, `verify`, `confirmDot`. `LLMRequests` already takes a backend per call, so the pipeline passes the right one.
2. Settings shows one model picker by default, as today. An "Advanced" switch reveals the three. A preset row offers:
   - Best: one top model throughout (today's behaviour).
   - Balanced: a mid model to locate, the top model to verify.
   - Cheapest: a small model to locate and confirm dots, a mid model to verify.
   The model ids behind each preset come from spec 07's report and are plain constants in `Tuning`.
3. Effort is set per pass as well: `Tuning.locateEffort`, `verifyEffort`, `dotEffort`, replacing the single `effort`.
4. Because a cheaper locator finds more doubtful candidates, `maxVerifyCandidates` becomes per preset (4 for Best, 6 for the others).
5. Cost shown in Settings is split by pass for the session, so the effect is visible: "Locate 41 cents, verify 9 cents."
6. The scan record's single `model` string becomes three, with the old field still decoded for saved scans.

## Where

`App/ScanPipeline.swift` (`ScanSettings`, `Outcome`, `ScanRecord`), `Core/Sources/QueenCore/Tuning.swift`, `Providers.swift` (presets), `App/SpotterModel.swift`, `SettingsView.swift`, `HistoryView.swift`.

## Done when

- Pipeline test: with three different backends set, each request goes out with the model and effort for its pass.
- A saved record from before the change still loads.
- The eval harness can score a mixed setup: `run_eval.py --model` for pass 1 and a new `--pass2-model`.

## Risks

- A small model may miss the queen in pass 1, and nothing downstream can recover a candidate that was never proposed. Presets must not ship until spec 07 shows the locator's recall holds. Until then "Best" is the only preset, and the three pickers are for experiment.
- More settings, more ways to confuse. Hidden behind Advanced by default.
