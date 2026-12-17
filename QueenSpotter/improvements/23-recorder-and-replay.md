# 23. Session recorder and replay

Area: tooling. Size: M. Needs: nothing. Spends: nothing.

## Why

Nothing has run on a device yet, and when it does, each trip to the hive yields a few minutes of real input that cannot be had again. If the gate never opens through the veil, the only evidence will be a memory of the app saying "I can't see comb". There is no Mac here, so there is no debugger either. Separately, the app's test mode with simulated glasses delivers video but no still photo, so the main path cannot be exercised without the real glasses.

## What changes

1. A recorder, switched on in Settings ("Record this session"). It writes to `Documents/Recordings/<date>/`:
   - every analysed stream frame as a JPEG at analysis size (two a second, small),
   - every captured photo as received,
   - a timeline file, one JSON line per event with a timestamp: gate metrics and state, dots found, scheduler events, speech, each request and reply (body without the image data, status, timing, cost), verdicts, errors, and device events such as thermal or battery warnings.
2. A size limit of 500 MB a session, oldest stream frames dropped first; photos and the timeline are kept.
3. Sharing: one zip per session from Settings, through the share sheet or the Files app.
4. Replay on this machine: a `queen-replay` command in the Core package (Linux) that reads a recording and
   - re-runs SceneGate and DotFinder on the stored frames with the current `Tuning`, printing where the result differs from what the phone decided at the time;
   - drives `ScanScheduler` with the recorded times;
   - re-runs the pipeline on the stored photos, either with the recorded replies (free, exact) or with live calls (`--live`, needs a key and the spend flags).
   Its output is a text report and an HTML page of frames with overlays.
5. Replay in the app: test mode gains "Replay a recording", which feeds a recording's frames and photos through the real pipeline in place of the glasses. This also fills the gap in simulated-glasses mode: a bundled sample recording gives it a still photo to deliver.
6. A threshold sweep: `queen-replay --sweep minSharpness=40..100` shows how often the gate would have opened at each value, on real footage. This is how `Tuning` gets tuned.

## Where

`App/Recorder.swift` (new), hooks in `App/ScanPipeline.swift` and `App/SpotterModel.swift` (one `record(_:)` call per event, a no-op when off), `Core/Sources/QueenCore/Recording.swift` (the timeline types, Codable, shared by app and tool), `Core/Sources/queen-replay/` (new executable target; JPEG decoding on Linux through a small pure-Swift decoder or by pre-converting with a Python script), `SettingsView.swift`.

## Done when

- A recording made by a test with a fake camera replays on Linux to the same gate states and the same verdict.
- With recording off, a pipeline test shows no files written and no measurable slowdown.
- The bundled sample lets test mode complete a full scan with a still photo.

## Risks

- Recordings hold the wearer's photos and, in the replies, nothing secret, but request headers must never be written: the recorder drops `x-api-key` and `Authorization` by construction, and a test checks it.
- Decoding JPEG on Linux without Apple's frameworks needs a dependency or a conversion step. Converting to PNG or raw with the Python already in `eval/` is the cheap route.
