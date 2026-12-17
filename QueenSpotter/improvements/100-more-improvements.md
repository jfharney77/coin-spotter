# 100 more improvements

Built 2026-12-16 on the `improvements-start` branch, after the [first 100](100-smaller-improvements.md). None needed the glasses or any API spending.

The last column says how far each has been checked:

- **tested** (80): the logic runs in the Linux tests, the harness's tests or `check.sh`. Where it also has a screen, the screen has only been parsed.
- **syntax** (20): app code that has only been parsed here, and two lines of CI configuration that have not run. The Mac build has to compile the app code, and someone has to try it on a phone.

Thresholds marked UNTUNED in `Tuning.swift` are guesses, as before.

## What it says

| # | Improvement | Checked |
|---|---|---|
| 1 | Fixed: when the second look at a bee failed, the app said "No queen seen". It now gives the real reason | tested |
| 2 | Fixed: the same when more bees looked suspicious than get a second look | tested |
| 3 | Fixed: one bee boxed twice in a tile counted as two queens, which held the answer at "possible" | tested |
| 4 | Fixed: a tile that could not be prepared counted as searched | tested |
| 5 | Drones go last in the queue for a second look, so they cannot crowd out a possible queen | tested |
| 6 | Tiles the model could not read narrow the answer to "the sharp part of this side" | tested |
| 7 | "Marked queen, seen a moment ago" when the sighting is from an earlier photo | tested |
| 8 | The same for a possible queen: "That was in an earlier photo" | tested |
| 9 | A possible queen names the second place to look, if there is one | tested |
| 10 | The mark's colour is said when the setting is "any colour" | tested |
| 11 | A mark of the wrong colour is called out: "The mark looks yellow, not blue" | tested |
| 12 | "Look closely there" replaces "hold still" once no more automatic photos are coming | tested |
| 13 | "Too dark" says what to do: "Turn toward the light" | tested |
| 14 | A failed check says "Try again" | tested |
| 15 | Short answers, as a setting: "Queen, likely, lower left" | tested |

## When it scans

| # | Improvement | Checked |
|---|---|---|
| 16 | The gate is easier to keep open than to open, so a small wobble does not restart the wait | tested |
| 17 | When the glasses send no photos, it asks less and less often, down to once a minute | tested |
| 18 | A rejected key or empty account stops automatic scans, which would all fail the same way | tested |
| 19 | They start again when the key, provider or model changes | tested |
| 20 | Three identical "too far", "too clustered" or "not a hive" answers pause scanning, as three "no queen" answers did | tested |
| 21 | Scan now pressed too soon after the last scan is remembered instead of ignored | tested |
| 22 | Scan now during a scan says one is already running | tested |
| 23 | At the hourly limit the screen says how many minutes until the next scan | tested |
| 24 | A missing photo leads to another try | tested |
| 25 | Fixed: changing how much larger a paint dot is in the photo than in the stream had no effect on the photo search | tested |
| 26 | Low Power Mode slows frame checking, as a hot phone already did | syntax |

## Sound and voice

| # | Improvement | Checked |
|---|---|---|
| 27 | A marked or likely queen is announced by a sound before the words | tested |
| 28 | The sound is two rising notes, and speech waits for it | syntax |
| 29 | Stop speaks a summary: frame sides scanned, and where and when she was last seen | syntax |
| 30 | Start warns aloud when there is no API key | syntax |
| 31 | A spoken warning when the phone's battery reaches 10 percent | syntax |
| 32 | A spoken warning at Start when the phone is nearly full | syntax |
| 33 | Siri and Shortcuts: scan now | syntax |
| 34 | Siri and Shortcuts: repeat the last answer | syntax |
| 35 | Siri and Shortcuts: where was the queen? | syntax |

## Keeping scans

| # | Improvement | Checked |
|---|---|---|
| 36 | A photo that could not be searched for want of signal is kept, where it used to be dropped | tested |
| 37 | Any saved photo can be searched again. The new scan points back to the first | tested |
| 38 | A button for that beside the last answer, when the photo was not searched | syntax |
| 39 | History shows what the first search said | syntax |
| 40 | Fixed: if a scan's record could not be written, its photo stayed on the phone unseen | tested |
| 41 | Photos already left behind that way are found and counted | tested |
| 42 | Settings can delete them | syntax |
| 43 | The hive's name is kept with each scan | tested |
| 44 | So is which frame side of the session it was | tested |
| 45 | The main screen shows that frame side | syntax |
| 46 | The scan CSV has seven more columns, among them hive, side, mark colour and failure | tested |

## History

| # | Improvement | Checked |
|---|---|---|
| 47 | Search in notes, hives and answers, ignoring case and accents | tested |
| 48 | Show one hive | tested |
| 49 | Show only scans marked right | tested |
| 50 | Show only scans with a note | tested |
| 51 | Show only photos that were not searched | tested |
| 52 | Each day shows its scans, sightings and cost | tested |
| 53 | How often each kind of answer was right, from your marks | tested |
| 54 | The same for each model and prompt version | tested |
| 55 | A scan marked wrong can say why: worker, drone, not a bee, elsewhere, missed | syntax |
| 56 | "Next not marked" moves to the next scan to judge | tested |
| 57 | A scan's details show its hive and frame side | syntax |
| 58 | A scan's details show unread tiles and why a second look failed | syntax |
| 59 | The main screen shows when and where she was last seen | tested |

## Spending and measurements

| # | Improvement | Checked |
|---|---|---|
| 60 | Fixed: the cost of a reply that arrived as a scan was cancelled was not counted | tested |
| 61 | What the month comes to at this rate | tested |
| 62 | When the month's count starts again | tested |
| 63 | This month's spending by model | tested |
| 64 | The spending tables are worked out once a scan, not at every reply | syntax |
| 65 | How often the camera view was good enough this session, and what held it up most | tested |
| 66 | Those camera readings as CSV, for setting the untuned thresholds | tested |
| 67 | Fixed: the main screen said paint dots are still spotted without a key. They are not | syntax |

## Evaluation: scoring

| # | Improvement | Checked |
|---|---|---|
| 68 | Precision: how often it is right when it says queen | tested |
| 69 | Whether the place it would name is the right ninth of the picture | tested |
| 70 | Recall by the queen's size in pixels | tested |
| 71 | Recall with each video clip counted once | tested |
| 72 | A "spoken" stage that applies the app's two-queens rule | tested |
| 73 | Run reports include it | tested |
| 74 | Whether "high", "medium" and "low" mean anything: how often each was the queen | tested |
| 75 | The three weakest conditions are named | tested |
| 76 | `--csv` writes one row per image | tested |
| 77 | `--wrong-ids` lists every miss, false alarm and error | tested |
| 78 | `--min-recall` fails the command below a bar | tested |
| 79 | `--max-false-alarms` does the same for false alarms | tested |

## Evaluation: running

| # | Improvement | Checked |
|---|---|---|
| 80 | `--ids-file` runs only the listed images, such as the wrong ones | tested |
| 81 | Second looks are chosen in the app's order, with drones last | tested |
| 82 | `--resume` refuses to mix answers from two versions of a prompt | tested |
| 83 | It also refuses when the labels have changed | tested |
| 84 | Each run records which labels it used, by hash | tested |
| 85 | Progress shows money spent and minutes left | tested |
| 86 | `compare_runs.py` tests whether one prompt beats another on the same images | tested |
| 87 | It repeats the test with each clip counted once | tested |
| 88 | `contact_sheet.py` makes one picture of everything that went wrong | tested |
| 89 | `check_manifest.py` finds missing files and wrong sizes | tested |
| 90 | It finds boxes outside the picture or with no area | tested |
| 91 | It finds near-identical pictures on both sides of the split | tested |

## Project

| # | Improvement | Checked |
|---|---|---|
| 92 | A newer push cancels the older Mac build | syntax |
| 93 | The build has read-only access to the repository | syntax |
| 94 | `tools/lint_app.py` finds pipeline events the app does not handle | tested |
| 95 | It finds shared files that are not links, or that import Apple frameworks | tested |
| 96 | It finds settings that are not saved, not read or not reset | tested |
| 97 | It finds screens using something the model does not have | tested |
| 98 | It finds thresholds nothing uses | tested |
| 99 | That check runs in `check.sh` and at the start of CI | tested |
| 100 | Fixed: a cost test that failed now and then | tested |

## Found in the data

`check_manifest.py` finds 17 pairs of near-identical pictures with one on each side of the split in `eval/data/manifest.json`. They are neighbouring frames of the same video clips. Scores on the held-back side would look better than they are. The split made by `split_by_group.py --max-per-group 6` has none (114 images). `manifest.json` itself has not been changed.

## Changed on purpose

- Several spoken sentences are different; see `Phrases.swift`.
- A scan dropped for want of signal now leaves a record in History, marked as not searched.
- The scan CSV has more columns, at the end.
- `run_eval.py` picks second looks in a different order when pass 1 names drones, so final scores are not comparable with earlier ones in those cases. No paid run had been made.
- `--resume` stops where it used to carry on, if a prompt or the labels changed.
