# 15. Image limits per model

Area: providers. Size: M. Needs: nothing. Spends: a few cents for the probe.

## Why

Tiles are cut for Claude: at most 1792 pixels a side and 4784 visual tokens, because that is the largest image Claude reads without shrinking. On the Anthropic API an oversized image fails loudly. Through OpenRouter there is no such guard, and other models have other limits. A model that quietly shrinks a 1792 pixel tile to 768 turns an 85 pixel queen into a 36 pixel one, and the only symptom is a worse answer.

## What changes

1. `ImageLimits`: a small struct (largest side, largest pixel count, whether the model tiles internally) and a table keyed by model id prefix, in one file. Claude's entry holds the present numbers. Entries for other models come from their makers' documentation, each with a source link and date in a comment. Unknown models get a cautious default of 1024 pixels a side.
2. `Tiler` takes the limits as a parameter instead of reading `Tuning` directly. A smaller limit means more, smaller tiles. `Tuning.maxTiles` still caps the count; when the cap forces shrinking, the scan record says so.
3. A warning before it costs anything: when the chosen model would need more than `maxTiles` tiles at full size, Settings says "This model reads smaller images. A scan will send 14 tiles, or lose detail at 8."
4. A probe to check the table against reality, `eval/tools/probe_image_limit.py`. It renders an image of fine numbered marks at several sizes (512 to 2048 pixels) and asks the model to read the numbers. The size at which it starts failing is its working limit. A handful of cheap calls per model, run once and recorded in the table.
5. Settings gains an "Image size" override for a model not in the table.

## Where

`Core/Sources/QueenCore/ImageLimits.swift` (new), `Tiler.swift`, `Tuning.swift`, `Providers.swift` (backend to limits), `App/ScanPipeline.swift`, `SettingsView.swift`, `eval/tools/probe_image_limit.py`, `eval/degrade.py` (`--max-side` already exists; default it from the same table, exported as JSON).

## Done when

- Tiler property tests run across three different limits: full coverage, no tile over the limit, exact coordinate round trip.
- With Claude selected, tiling is byte-identical to today's.
- The probe's findings for each model in spec 07's matrix are recorded with a date.

## Risks

- Providers on OpenRouter may differ for the same model. The probe measures the route actually used; record the provider it was served by.
- Limits change with model versions. The table is advice, and the probe is the check; rerun it when a model id changes.
