# Queen Spotter: spec

An iPhone app that looks through Meta glasses at a frame of bees and tells the wearer, through the glasses' speakers, where the queen probably is: "Queen, likely. Upper right, near the edge."

Status: written 2026-12-04, before any code. The app, the Core package and the evaluation harness have since been built; the device measurements (phase 0) and the paid evaluation have not been done. What has changed since is in `improvements/`. It lives in `QueenSpotter/`, beside `CoinSpotter/`, in the same repository, and leaves CoinSpotter untouched.

The build plan in the second half is written to be run by many agents at once, with most of the effort going into an evaluation loop, because the hard part of this app is whether the queen can be recognised at all from this camera. The app code is the easy part.

## The problem in numbers

A queen differs from a worker mainly in the abdomen: about 18 to 22 mm long against 12 to 15 mm, tapering to a point and reaching well past the wing tips. Her thorax is bare and shiny, her legs look longer and splayed, and workers often stand in a ring facing her. Drones are the main lookalike: big, but blunt-ended, with very large eyes.

What the glasses camera gives us (figures marked "estimate" must be measured in phase 0):

| Source | Size | Pixels per mm at 40 cm (estimate) | Queen length in pixels (estimate) |
|---|---|---|---|
| Video stream, `StreamingResolution.high` | 720 x 1280 | about 1.3 | about 27, against about 18 for a worker |
| Still photo, `PhotoResolution.full` | unknown, assumed about 3024 x 4032 | about 4 | about 85 |

The estimates assume an ultra-wide lens covering roughly 100 degrees along the long side. At 40 cm a whole deep Langstroth frame (48 x 23 cm) fits in view.

Consequences that shape the whole design:

1. The video stream cannot tell an unmarked queen from a worker. Nine pixels of difference, through compression, is not enough. The stream is used only for cheap jobs: is this a frame of bees, is it held still, is it sharp, and is there a paint dot.
2. Unmarked queens need the still photo, and even there she is under 100 pixels long. Whether Claude finds her reliably at that size is the open question this project exists to answer. Phase 2 measures it before any more app code is written.
3. A marked queen (paint dot on the thorax) is a much easier target and is detectable on the phone for free. The app treats this as its dependable case.
4. Closer is better. At 25 cm everything gains 60 percent in pixels, at the cost of seeing less of the frame. The app coaches distance out loud.

## What the SDK offers

Read from the public interface of `meta-wearables-dat-ios` 1.0.1 (the version CoinSpotter pins; 1.1.0 is current and adds nothing this app needs).

| Need | API | Standing |
|---|---|---|
| Video frames | `Camera.stream`, `videoFramePublisher` | Stable. Used by CoinSpotter. |
| Still photo, simple | `Stream.capturePhoto(format:)` with `.jpeg` or `.heic`, result on the stream's photo publisher | Stable. Resolution not documented. |
| Still photo, controlled | `Camera.photo.capturePhoto(resolution: .full, quality: .high)`, `photoDataPublisher`, `transferProgressPublisher` | Experimental. Fine for a personal Developer Mode app; cannot be published. |
| Hands-free trigger | `MWDATInputs` (capture button, touchpad), `MWDATSpeech` (on-device transcription) | Experimental. |
| Head steadiness | `MWDATMotion` | Experimental. |
| In-lens display | `MWDATDisplay`, only on Meta Ray-Ban Display glasses | Out of scope for version 1. |
| Simulated glasses | `MWDATMockDevice`, including `MockCameraCaptureKit` | Stable. |

Unknowns to settle on a device in phase 0: the pixel size of each photo path, how long a full photo takes to arrive, and whether taking a photo interrupts the stream or needs the stream stopped (`Photo` has its own `start()` and `stop()`, which suggests it may).

## How it works

```
glasses stream (720x1280, HEVC, 7 fps)
   -> FrameDecoder                       (copied from CoinSpotter)
   -> SceneGate        on phone, free    comb in view? steady? sharp? close enough?
   -> DotFinder        on phone, free    paint dot of a marking colour
   -> capture a still photo when the gate opens, or on request
   -> Tiler            cut the photo into overlapping tiles Claude sees at full size
   -> ClaudeLocator    pass 1: candidates per tile, with pixel boxes
   -> ClaudeVerifier   pass 2: enlarged crop of each candidate, queen / drone / worker
   -> Evidence         combine passes and repeated captures into one verdict
   -> Announcer        speak the verdict and where to look
```

### Scan cycle

One scan is one photo and its analysis. A session is many scans, one for each time the wearer settles on a frame side.

1. Coaching. While the gate is closed the app says why, at most once every 6 seconds: "Move closer", "Hold still", "Too dark", "I can't see comb".
2. Capture. When the gate has been open for 0.7 seconds, or the wearer triggers it, a short tick plays and a photo is taken.
3. Fast answer. If DotFinder saw a dot in the stream or sees one in the photo, a single crop goes to Claude for confirmation. Target: spoken result within 4 seconds of the tick.
4. Full search. Otherwise pass 1 and pass 2 run. Target: spoken result within 12 seconds of the tick. A soft sound every 3 seconds says it is still working.
5. Verdict, then quiet until the scene changes (the wearer turns the frame or picks up another), detected by the gate closing and reopening.

### Verdicts and what is spoken

| Verdict | When | Spoken |
|---|---|---|
| Marked queen | Dot confirmed on a bee | "Marked queen. Lower left." |
| Queen, likely | Pass 2 says queen with high confidence, or two scans agree | "Queen, likely. Centre, slightly right." |
| Possible queen | One medium-confidence candidate | "Possible queen, upper right. Move closer and hold still." Triggers an automatic rescan. |
| Not on this side | Good photo, no candidate | "No queen seen on this side." Never "there is no queen". |
| Can't tell | Photo blurred, too far, bees too clustered, or a suspicious bee whose second look never happened | The reason, and what to change. |

A marked queen's sentence adds the mark's colour when the setting is "any colour", and says so when it is not the expected one. A possible queen names a second place if there is one. An answer resting on an earlier photo says that. "Short answers" in Settings leaves out everything but the verdict and the place. Two rising notes come before "Marked queen" and "Queen, likely".

Position is spoken on a 3 x 3 grid of the photo ("upper left" to "lower right"), plus "near the edge" when within 10 percent of a border. When the frame's wooden bars are visible the grid is taken relative to the frame instead of the photo; that is a refinement, not required for version 1.

Pass 1 also returns what the comb mostly holds. If it is capped honey or empty foundation the app adds "This looks like a honey frame. She is more likely on brood." This costs nothing extra and is often the most useful thing said.

### SceneGate

Runs on every analysed stream frame (twice a second). All four must pass:

- Comb in view: at least 40 percent of pixels fall in the hue and brightness range of wax, honey and bees. A crude colour test is enough; its job is to stop the app photographing grass.
- Sharp: variance of the Laplacian above a threshold.
- Steady: mean absolute difference from the previous analysed frame below a threshold.
- Close enough: bee-sized texture is present. Measured as energy in the spatial frequency band where bees at 30 to 45 cm fall. If this proves unreliable, drop it and rely on Claude's "too far" answer.

Every threshold lives in one `Tuning` enum, as in CoinSpotter.

### DotFinder

Finds small, saturated, roughly round blobs in the five marking colours on a dark surround. The international colour follows the last digit of the queen's birth year: white 1 and 6, yellow 2 and 7, red 3 and 8, green 4 and 9, blue 5 and 0. Settings let the wearer name their queen's colour, which removes most false positives; "any colour" is the default. White and yellow are the hard ones, because capped brood, pollen and glare are also pale. The dot must be 3 to 12 pixels across in the stream, darker on at least three sides, and seen in two consecutive analysed frames.

DotFinder runs on the stream and again on the photo, where the dot is about three times larger.

### Tiler

Claude sees an image at full size only up to 2576 pixels on the long side and 4784 visual tokens (one token per 28 x 28 pixels) on Opus 4.7 and later. A larger image is shrunk, which would throw away the detail the photo exists to provide. So the photo is cut into tiles of at most 1792 x 1792 pixels (4096 tokens) with 15 percent overlap, sent unscaled. A 3024 x 4032 photo makes 6 tiles, about 25,000 input tokens. Each image block sets `"transformations": {"oversized_image": "error"}` so a mistake in tiling fails loudly instead of quietly blurring.

Tiles that SceneGate's colour test marks as mostly not comb are dropped.

### Claude passes

Raw HTTPS to `POST /v1/messages`, as in CoinSpotter (there is no official Swift SDK): `anthropic-version: 2026-10-21`, structured output through `output_config.format`, refusal fallbacks through the `server-side-fallback-2026-07-01` beta with `fallbacks: "default"` on models that support it. Default model `claude-opus-5-5`, with Sonnet 5.5 and Haiku 5.5 selectable. `output_config.effort` is set explicitly; the starting value is `medium` and phase 2 picks the final one. No `thinking`, `temperature` or forced `tool_choice` fields. `max_tokens` 8000.

Pass 1, locate. One request per tile, all sent at once. The answer:

```json
{
  "view": "bees_on_comb | too_far | too_blurry | not_a_hive",
  "comb": "brood | honey | pollen | empty | mixed | unclear",
  "candidates": [
    { "x": 0, "y": 0, "width": 0, "height": 0,
      "kind": "queen | drone | unsure",
      "confidence": "high | medium | low",
      "reason": "one short sentence" }
  ]
}
```

Coordinates are absolute pixels in the tile with the origin at the top left; the app converts to photo coordinates. Candidates from overlapping tiles are merged when their boxes overlap.

Pass 2, verify. For each merged candidate above "low", up to 4, a 448 x 448 crop centred on it at twice native size, plus a 1024 x 1024 context crop, in one request. The answer is `queen | drone | worker | not_a_bee | cannot_tell` with a confidence and whether a paint mark is visible and its colour.

The prompts describe the task and the cost of each mistake in plain prose, name the lookalikes, and say that an honest "cannot tell" is a good answer. Their exact wording is the output of phase 2 and lives in one file, `Prompts.swift`, mirrored in `eval/prompts/` so the evaluation runs the same text the app ships.

### Evidence

A pure function from the scan history of the current frame side to a verdict.

- Pass 2 "queen, high": Queen, likely.
- Pass 2 "queen, medium", or pass 1 "high" with pass 2 "cannot tell": Possible queen, and rescan.
- A candidate above "low" that got no second look (the request failed, or there were more than four) has not been ruled out: can't tell, with the reason, never "no queen seen".
- Two scans within 20 seconds with candidates in the same grid cell or adjacent cells: promote one level. She walks, so exact position is not required.
- Dot confirmed: Marked queen, regardless of the rest.
- More than one "queen" in a scan: keep the highest confidence and say "possible" at most. A hive has one queen; two means at least one is wrong.

### Limits and cost

At most one scan every 5 seconds and 120 an hour, in `Tuning`. Automatic scans are held while the key is rejected or the account is empty, come less often while the glasses send no photos, and pause after the same empty answer three times. Estimated cost of a full search on Opus 5.5 is about 12 to 15 cents (6 tiles in, pass 2 crops, modest output); a dot confirmation is under 1 cent. The Settings screen shows the session's running total from the `usage` field of each reply. Phase 2 reports the real figure per model.

## Screens

The phone is in a pocket inside a bee suit for the whole inspection, so the screens are for setup and for review afterwards.

- Main: connection state, Start and Stop, the last photo with candidate boxes drawn on it, the last verdict, counts of scans and requests.
- History: every scan of the session with photo, boxes, verdict and Claude's reasons. This is how the wearer learns whether to trust it, and photos the wearer marks right or wrong can be exported to the evaluation set.
- Settings: API key (Keychain), model, queen marked or not and which colour, automatic capture on or off, test mode, play a test announcement.

## Hands-free control

Gloves and propolis rule out touching the phone.

- Version 1: automatic capture when the gate opens. Nothing to press. The glasses' own tap-to-pause still works because the SDK provides it.
- Siri and Shortcuts (`ScanIntents.swift`): scan now, repeat the last answer, where was the queen. The app must be open and streaming for a scan. Not tried on a phone yet.
- Phase 4: the capture button through `MWDATInputs` forces a scan; "scan" and "again" through `MWDATSpeech`.

## Things that can sink it

| Risk | What we do about it |
|---|---|
| Too few pixels on an unmarked queen, even in the photo | Phase 2 measures recall against simulated glasses resolution before the app is built further. If recall is poor, version 1 ships as a marked-queen finder with an honest "possible queen" mode, and the on-device detector (below) becomes the next project. |
| The veil. Mesh a few centimetres in front of the lens lowers contrast and may confuse autofocus | Phase 0 device test with the veil on. The evaluation adds a synthetic mesh overlay as one condition. |
| Photo capture stops the stream, or takes several seconds to transfer | Phase 0 measures it. The scan cycle already tolerates a gap: the gate only needs the stream before capture. Fall back to `Stream.capturePhoto`, then to the sharpest of the last few stream frames (dot detection only). |
| No mobile signal at the apiary | Scans queue for up to 60 seconds and say "No signal"; the photo is then kept, to be searched from History later. Dot detection keeps working and announces "Possible marked queen" unconfirmed. |
| Glare, smoke, hard shadow from direct sun | Coaching ("Too bright, tilt the frame"). Evaluation conditions include glare. |
| False confidence | Wording never goes beyond "likely" for an unmarked queen. "Not on this side" is never stated as absence. |
| Battery and heat: streaming plus photos on a hot day | Stream at 7 fps as CoinSpotter does. Stop streaming after 3 minutes with the gate closed and say so. Handle `thermalHot` and `batteryLow` with a spoken message. |

## Code layout

```
QueenSpotter/
  SPEC.md
  project.yml                 XcodeGen, bundle id com.example.queenspotter, URL scheme queenspotter
  Core/                       Swift package, no Apple-only imports, builds and tests on Linux
    Package.swift
    Sources/QueenCore/
      Tuning.swift            every threshold and limit
      PixelImage.swift        plain width/height/bytes image the logic works on
      SceneGate.swift
      DotFinder.swift
      Tiler.swift
      Geometry.swift          box merging, tile-to-photo coordinates, grid positions
      Prompts.swift
      ClaudeRequests.swift    request bodies and reply parsing, no networking
      Evidence.swift
      Phrases.swift           verdict to spoken sentence
      ScanScheduler.swift     gate timing, rate limits, coaching cadence, as a state machine driven by an injected clock
    Tests/QueenCoreTests/
  App/
    QueenSpotterApp.swift
    SpotterModel.swift        glasses registration, session, stream, photo capture
    FrameDecoder.swift        copied from CoinSpotter
    KeyStore.swift            copied from CoinSpotter
    PixelBridge.swift         CVPixelBuffer and JPEG to PixelImage, crops to JPEG
    ClaudeClient.swift        URLSession transport around ClaudeRequests
    ScanPipeline.swift        actor wiring gate, capture, Claude, evidence
    ScanIntents.swift         Siri and Shortcuts
    Announcer.swift           speech, tick and progress sounds
    Views/
  eval/                       Python, runs on this machine
    README.md
    data/                     images and labels, not committed
    prompts/                  generated from Prompts.swift
    degrade.py                resample labelled photos to glasses pixel density, add blur, glare, mesh
    run_eval.py               runs both passes through the Claude API, scores, reports cost
    report/
```

Decisions behind the layout:

- Everything that can be wrong without a device is in `Core`, as pure functions over `PixelImage`, so it has unit tests that run with `swift test` on Linux. CoinSpotter was written with no compiler at hand and tuned on paper; this app should not be.
- `FrameDecoder` and `KeyStore` are copied, not shared. Two files, about 150 lines, and CoinSpotter's build stays independent.
- The root `project.yml` and `build-ios.yml` are not modified. A second workflow, `.github/workflows/build-queenspotter.yml`, runs only when `QueenSpotter/**` changes: `swift test` in `QueenSpotter/Core` on a Linux runner, then the unsigned iOS build on macOS, uploading `QueenSpotter-ipa`. CoinSpotter's workflow gains a `paths` filter so the two stop triggering each other; that one-line change to an existing file is the only edit outside `QueenSpotter/` and the new workflow.
- Test mode works as in CoinSpotter (phone camera as simulated glasses), plus "scan a photo from the library", which pushes any saved picture through the real pipeline. That second mode is how most development testing will happen.

## Evaluation

The evaluation decides whether the product works, picks the model and effort, and produces the prompts. It is where most of the build's effort should go.

Data, in order of value:

1. The wearer's own photos through the glasses, once phase 0 produces them.
2. Public labelled images of frames with a queen. A research agent finds candidate sets, records each licence, and keeps only those that permit this use. Target: at least 150 frame-scale images with the queen boxed, 50 with no queen, and a share with marked queens and with drones present.
3. Close-up queen photos are easy to find and nearly useless: at glasses resolution she never fills the picture. They are used only after `degrade.py` pastes or shrinks them to realistic scale.

`degrade.py` turns each labelled image into what the glasses would see: resampled so a bee is the pixel length measured in phase 0 (default the estimates above) at 25, 40 and 55 cm, then optionally motion blur, JPEG compression, glare, and veil mesh.

Measures, per model, effort and condition:

- Recall: queen present, final verdict "likely" or "marked", box overlapping the label.
- False alarm rate: verdict "likely" where there is no queen or the box is on a worker or drone.
- Honest uncertainty: share of misses that were "possible" or "can't tell" and not "not on this side".
- Seconds and cents per scan.

Targets for version 1: marked queens, recall at least 90 percent with under 3 percent false alarms at 40 cm. Unmarked queens, report whatever is true; the bar to call the feature "works" is 60 percent recall with under 10 percent false alarms at 40 cm on the full photo. Below that it ships labelled experimental.

Two ways to run it:

- `run_eval.py` against the Claude API. This is the real measurement and costs API money: roughly 15 cents per image on Opus 5.5, so about 30 dollars for a 200 image pass, and it needs explicit approval of the budget before each full run.
- Rehearsal with Claude Code subagents: each agent reads a degraded image with the exact pass 1 prompt and returns the same JSON, scored by the same code. This spends subscription tokens, not API money, and is good for iterating on prompt wording quickly. Its numbers are indicative only, because the agent harness is not the bare API; anything it suggests is confirmed with `run_eval.py`.

A split is fixed at the start: 60 percent of images for iterating on prompts, 40 percent held back and scored only for the final report.

## Build plan

Each phase ends with something checked. Phases 1 and 2 do not depend on each other and run at the same time.

### Phase 0: facts (the wearer, 20 minutes with the glasses, can happen any time before phase 3)

Using CoinSpotter's existing build plus a small capture button added in phase 1's first build: photograph a ruler and a printed bee-sized target at 25, 40 and 55 cm through both photo paths, with and without the veil. Record pixel size, pixels per mm, transfer time, and what happens to the stream. Put the numbers in `eval/README.md` and `Tuning`. Until then the estimates stand.

### Phase 1: Core package and app shell

Set up first, by one agent, before anything parallel starts: install a Swift toolchain on this machine (none is present) so `swift build` and `swift test` work locally; create `Core/Package.swift`, `Tuning.swift`, `PixelImage.swift` and the shared types (`Box`, `Candidate`, `Verdict`, `ScanResult`) that every other file imports. These types are the contract; they are fixed here and later agents may not change them without the coordinator.

Then in parallel, one agent per row, each owning only its files and their tests:

| Package | Files | Done when |
|---|---|---|
| A. Gate | `SceneGate.swift` | Tests on synthetic and sample images pass: comb opens, grass and blur do not. |
| B. Dots | `DotFinder.swift` | Finds drawn dots of all five colours on bee-textured images; ignores pollen-coloured blobs larger than the size range. |
| C. Tiles and geometry | `Tiler.swift`, `Geometry.swift` | Property tests: tiles cover the photo, none exceeds 1792 px or 4784 tokens, round trip of coordinates is exact, merged boxes are stable under tile order. |
| D. Claude contract | `ClaudeRequests.swift`, `Prompts.swift` (first draft) | Request bodies match the Messages API shape; replies including refusals, truncation and malformed JSON parse to typed results or typed errors. Checked against the current API docs, not from memory. |
| E. Verdict and speech | `Evidence.swift`, `Phrases.swift` | Table-driven tests for every rule under "Evidence" and every row under "Verdicts". |
| F. Scheduler | `ScanScheduler.swift` | Simulated-clock tests: capture after 0.7 s of open gate, rate limits, coaching cadence, quiet until scene change. |
| G. App shell | everything in `App/`, `project.yml`, the workflow | CI produces `QueenSpotter-ipa`. Reads the SDK's `.swiftinterface` files for every call it makes; does not guess signatures. |

Then one integration agent wires `ScanPipeline` to the finished Core, and two review agents read the result independently: one for concurrency and lifecycle in `App/` (the stream callback is off the main thread; photos arrive on another publisher), one tracing a full scan from frame to speech against this spec. Findings are fixed, then CI must be green.

### Phase 2: evaluation and prompts (at the same time as phase 1)

| Package | Work |
|---|---|
| H. Data | Find, licence-check, download and label-convert the image sets. Report counts by category. |
| I. Harness | `degrade.py`, `run_eval.py`, scoring, the report. Tested on ten images before any large run. |
| J. Prompt rehearsal | Several rounds on the 60 percent split, using subagents as described above: run, read the misses, change one thing, rerun. Each round runs three prompt variants side by side. Stop after two rounds with no gain. |
| K. Measurement | With the budget approved: `run_eval.py` on the held-back 40 percent for Opus 5.5, Sonnet 5.5 and Haiku 5.5 at low and medium effort, at three distances, with and without mesh. |

Output: `eval/report/` with the table of measures, example hits and misses, the chosen model, effort and prompts, and a plain statement of whether unmarked detection meets the bar. The chosen prompts replace the first draft in `Prompts.swift`.

### Phase 3: on the device

Install through Sideloadly as with CoinSpotter. Run "scan a photo from the library" on known images, then the simulated glasses, then the real glasses on a printed frame photo taped to a board, then a hive. Feed the phase 0 numbers and the wearer's marked-right-or-wrong scans back into the evaluation set and rerun package K's held-back measurement.

### Phase 4: after it works

Capture button and voice trigger. Position relative to the frame's bars. Following a found queen in the stream so the direction stays current as the head moves. In-lens display for Ray-Ban Display glasses.

### Later: an on-device detector

If Claude's recall on unmarked queens is poor or the latency is annoying, the next step is a small object detector trained on the same labelled set (this machine has an RTX 4060), converted to Core ML and run on photo tiles in place of pass 1, with Claude kept as the verifier. It is a separate project and should not start until phase 2's report says it is needed.

### Running the build with many agents

Phase 1 after setup is seven independent packages plus integration and two reviews; phase 2 is four packages, one of which loops. That is two workflows of under ten agents each, or about twenty agents in total, run together. To start it, say "use a workflow to build phases 1 and 2 of QueenSpotter/SPEC.md". The API measurement in package K waits for a spoken-for budget; everything else can run unattended.

## Open questions for the wearer

These have defaults in the text above and do not block the build.

1. Are your queens marked? If all are, version 1 can lean entirely on the dot and the unmarked search becomes a bonus.
2. Which glasses: Ray-Ban Meta, Oakley Meta, or Ray-Ban Display? Display glasses could show an arrow instead of speaking.
3. Do you wear the glasses inside the veil? If the veil sits against the lens, phase 0's veil test matters most.
4. Is there mobile signal at the hives?
5. What API budget is acceptable for package K's measurement (suggested: 60 dollars covering three models)?
