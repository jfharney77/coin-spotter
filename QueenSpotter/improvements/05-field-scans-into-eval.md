# 05. Field scans into the evaluation set

Area: evaluation. Size: S. Needs: nothing. Spends: nothing.

## Why

The most valuable images are the wearer's own, through the real lens and veil. The app already saves each scan to `Documents/Scans` (photo plus a JSON record) and History lets the wearer mark a verdict right or wrong. Nothing carries those files into `eval/data/`, and a "right" or "wrong" mark does not say where the queen was.

## What changes

1. One more thing to record in History: when the wearer marks a scan wrong, or right with no box, they can tap the photo to say "she is here" or choose "no queen in this photo". The tap is stored in the record as `truth: {x, y}` in photo pixels, or `truth: none`. A tap is enough; the importer turns it into a box of queen size.
2. An "Export marked scans" button in History that shares one zip: photos and records of every scan that has a mark, with a small `export.json` (app version, prompt hash, Tuning values for pixels per mm).
3. `eval/data/tools/import_scans.py`: reads the zip, adds each photo to the manifest with source `field`, licence `own`, group set to the session date and hive name (so one inspection never straddles the split), labels from `truth`, and the app's own verdict kept beside them for later comparison.
4. Field images skip `degrade.py`'s rescaling. They are already at glasses resolution, so they go through `--mode tiles` untouched.
5. The scorer gains a `--source field` filter, and reports field results in a table of their own.

## Where

`App/ScanPipeline.swift` (`ScanRecord.truth`, optional so old records still decode), `App/Views/HistoryView.swift`, `App/Views/ScanPhotoView.swift` (tap to place), `eval/data/tools/import_scans.py` (new), `eval/degrade.py` (pass-through for field images), `eval/score.py`.

## Done when

- A record written by the current build still loads after the change (decoding test with a saved sample).
- Importing a sample zip twice adds nothing the second time.
- `DATA.md` shows a field row in its counts.

## Risks

- A tap on a phone screen over a 12 megapixel photo is imprecise. The view zooms on the first tap and asks for a second.
- Photos may show the apiary, a house or a person. The export stays on the wearer's machine; nothing is uploaded. Field images are never added to the committed lock file by default.
