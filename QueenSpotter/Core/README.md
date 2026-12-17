# QueenCore

The part of Queen Spotter that can be wrong without a device: pure Swift over plain pixel buffers, Foundation only, so it builds and tests on Linux as well as iOS 17.2. The spec is `../SPEC.md`.

## Build and test

This machine's toolchain is Swift 6.4.3, unpacked under `~/.local/swift` and not on `PATH`. Call it by its full path:

```
SWIFT=$HOME/.local/swift/swift-6.4.3-RELEASE-ubuntu24.04/usr/bin/swift
cd QueenSpotter/Core
$SWIFT build
$SWIFT test
$SWIFT test --filter ContractTests      # one test class
```

On a Mac or in CI, plain `swift build` and `swift test` do the same.

Several agents build in this directory at once and share `.build`. If another agent's half-written file stops the package compiling, wait and retry; do not edit their file. To build without waiting on each other, pass a private build directory: `$SWIFT test --build-path /some/scratch/dir`.

## The contract files

`Tuning.swift`, `PixelImage.swift` and `Types.swift` are fixed. Every other file imports from them and none may change them without the coordinator. (The review round changed them with the coordinator's leave: new `Tuning` values, `ClaudeFailure.timedOut`, `CantTellReason.apiBusy` and `.noPhoto`, and `ScanResult.finishedTime` and `.dotOnly`.) Tests use XCTest, one test file per source file, in `Tests/QueenCoreTests`.

- `Tuning`: every threshold and limit. Values marked UNTUNED are starting guesses; read them from `Tuning`, never copy the number.
- `PixelImage`: 8-bit RGBA or BGRA image with safe pixel access, luma, HSV, crop and downscale. Its `solid`, `noise`, `fillRect`, `fillDisc`, `fillEllipse`, `addNoise` and `boxBlurred` helpers, with `SeededGenerator`, build repeatable test pictures.
- `Types`: `Box`, `PixelRect`, `GridPosition`, `GateState`, `DotCandidate`, `Tile`, the pass 1 and pass 2 reply types, `ScanResult`, `Verdict`, `Assessment`, `SpokenStatus`, `ClaudeModel`, `ClaudeFailure`.

## Where the packages meet

The types are arranged so no package needs another package's file to compile or test:

- SceneGate returns a `GateState`; ScanScheduler and Phrases consume `GateState` and `GateReason` only.
- Tiler does not call SceneGate. Dropping non-comb tiles takes the comb test as a closure, for example `(PixelRect) -> Double` returning the comb-coloured fraction, which the app supplies from SceneGate.
- Geometry turns per-tile `LocateResult`s into `[ScanCandidate]` in photo coordinates and fills in each `position` with `GridPosition(of:in:)`.
- Evidence reads `ScanCandidate.position`, so it needs nothing from Geometry, and returns an `Assessment`.
- Geometry also combines the tiles' `view` and `comb` answers (`combinedView`, `combinedComb`) and picks the candidates pass 2 is sent (`indicesToVerify`), so the app's `ScanPipeline` holds no rules of its own.
- `ScanScheduler.automaticCapture` is the Settings switch: when false only a manual trigger starts a scan.
- ClaudeRequests parses replies into `LocateResult`, `VerifyResult` and `TokenUsage`, or throws a `ClaudeFailure`. The transport in the app adds `ClaudeFailure.noConnection`.

## The whole path

`Tests/QueenCoreTests/EndToEndTests.swift` drives a simulated scan through every file here in the order the app's `ScanPipeline` does, on a clock it can step: synthetic frames into SceneGate, DotFinder and ScanScheduler, a synthetic photo into Tiler, canned Messages API replies through the ClaudeRequests parsers, then Geometry, Evidence and Phrases, asserting the spoken sentence. Its `Session.analyse` is a copy of `ScanPipeline`'s analysis; when that changes, change the copy to match.

## The app's pipeline, tested here

`Tests/QueenPipelineTests` drives the app's real `ScanPipeline` actor and `ClaudeClient`, with a fake camera, a fake JPEG codec and a fake network. The target `QueenPipeline` exists only for this: `Sources/QueenPipeline` holds symbolic links to `ScanPipeline.swift`, `ScanHistory.swift`, `ClaudeClient.swift` and `SpendLedger.swift` in `../App`, which import nothing but Foundation and QueenCore. The app compiles the same files into its own target, and `QueenPipeline` is in no product, so the app build never builds it. Keep those files free of Apple-only imports, or `swift test` stops building on Linux.

```
$SWIFT test --filter QueenPipelineTests
```

## Prompts for the evaluation

`Prompts.mirror` is the text of `eval/prompts/locate.txt`, `verify.txt` and `confirm_dot.txt`. To write the files after a prompt changes:

```
QUEEN_PROMPTS_DIR=../eval/prompts $SWIFT test --filter PromptsMirrorTests
```

`PromptsMirrorTests` fails when one of those files exists and differs from `Prompts.swift`, and skips the comparison when none has been generated.
