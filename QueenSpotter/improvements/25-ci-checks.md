# 25. CI checks for prompts and harness

Area: tooling. Size: S. Needs: nothing. Spends: nothing.

## Status: built 2026-12-10, workflow not yet run on GitHub

Corrections to the text below, found while building it:

- The prompt mirror was already enforced. `PromptsMirrorTests` compares `eval/prompts/*.txt` with `Prompts.swift` on every `swift test`. What was missing was the schemas, and a way to fail when the files are absent. So items 1 and 2 were done inside that test, not as a new `queen-prompts` executable: it now also writes and checks `pass1.schema.json` and `pass2.schema.json`, `run_eval.py` reads its schemas from those files, and CI sets `QUEEN_REQUIRE_MIRROR=1`.
- The slow-expression flag was dropped. The luma expression that timed out in Xcode type-checks in under 50 ms with the Linux compiler here, so the flag would not have caught it. The fourth "Done when" line cannot be met this way. Warnings as errors is on for the Core package.
- The repository is public, so Mac minutes are free and every branch gets the full build.

Built: the schema mirror, a Python job (`uv run pytest`, 42 tests, with a committed `uv.lock`), a syntax pass over `App/`, warnings as errors, a build on any branch that touches `QueenSpotter/`, a cache for the SDK checkout, build errors echoed to the run summary, and a Monday run of the Linux jobs.

## Why

There is no Mac here, so GitHub Actions is the only place the iOS code is ever compiled, and the workflow checks less than it could. Three gaps have already cost time or could soon:

- Both failed builds so far were things a faster check would have caught before the 10 minute Mac job (an expression Xcode's type checker timed out on, a `switch` missing a case in an iOS-only file).
- The Python harness has 41 tests that CI never runs.
- The prompts exist twice, in `Prompts.swift` and in `eval/prompts/`, with the promise that the evaluation runs the text the app ships. Nothing enforces it.

## What changes

1. A prompt mirror check. A small executable in the Core package, `queen-prompts`, prints each prompt exactly as the app sends it. A CI step runs it and compares with `eval/prompts/pass1.txt`, `pass2.txt` and `confirm_dot.txt`. Any difference fails the build and prints the diff. The same tool, with `--write`, regenerates the files, so the mirror is produced and never hand-edited.
2. The schema gets the same treatment: the JSON schemas the app sends are printed and compared with the ones `run_eval.py` uses, which move to `eval/prompts/*.schema.json`.
3. A Python job on the Linux runner: install from `eval/pyproject.toml`, run `pytest`, in about a minute.
4. A second compiler flag on the Linux test job: `-warnings-as-errors` for the Core package, plus the type checker's slow-expression warnings (`-Xfrontend -warn-long-expression-type-checking=200`), so an expression that would time out in Xcode fails here first.
5. A fast syntax pass over `App/` on Linux: `swiftc -parse` on every file. It cannot catch type errors in code that imports Apple frameworks, but it catches broken syntax in seconds.
6. The Mac job keeps a build cache keyed on `project.yml` and the package manifests, and uploads the Xcode log on failure with the first error lines echoed into the job summary, so a failure can be read without downloading anything.
7. The workflow's branch list is replaced by building any branch whose push touches `QueenSpotter/**`, so a new feature branch does not need a manual run or an edit to the workflow.
8. A weekly scheduled run of the Linux jobs only, to notice toolchain drift on the runners while nothing else is changing.

## Where

`.github/workflows/build-queenspotter.yml`, `Core/Package.swift` (the `queen-prompts` target), `Core/Sources/queen-prompts/main.swift` (new), `eval/prompts/*.schema.json` (new), `eval/run_eval.py` (read schemas from files), `eval/README.md`.

## Done when

- Changing one word in `Prompts.swift` without regenerating fails CI with a readable diff.
- The Python job is green and shows 41 tests.
- Reintroducing the long luma expression from the first failed build is caught by the Linux job.
- A push to a new branch touching `QueenSpotter/` starts the build with no workflow edit.

## Risks

- The Linux Swift version on the runner is not Xcode's. The slow-expression warning uses a time limit, which depends on machine speed; set it loosely and treat it as an early warning, not proof.
- Building every branch uses more Mac minutes. Private repositories pay ten times the Linux rate for them; if the repository is private, keep the Mac job to `main` and pull requests and let other branches run the Linux jobs only.
