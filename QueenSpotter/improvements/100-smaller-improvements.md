# 100 smaller improvements

Built 2026-12-15 on the `improvements-start` branch. These are separate from the 25 specs in this folder: none of them needed the glasses or any API spending.

The last column says how far each has been checked:

- **tested** (67): the logic runs in the Linux tests or the harness's tests. Where it also has a screen, the screen itself is in the group below.
- **syntax** (33): it lives in code that imports Apple frameworks. That has only been parsed here. The Mac build in CI has to compile it, and someone has to try it on a phone.

Thresholds marked UNTUNED in `Tuning.swift` are guesses, as before.

## Requests and failures

| # | Improvement | Checked |
|---|---|---|
| 1 | A busy answer (429, 500, 502, 503, 529) is asked again, up to twice, so one overloaded tile no longer spoils a scan | tested |
| 2 | The wait is the one the reply's `retry-after` names, and is not started if it is over 8 s or ends after the scan's deadline | tested |
| 3 | Retries are spread by a random quarter, so a photo's tiles do not all come back at once | tested |
| 4 | An empty account is said as "out of credit" for both providers, not "I couldn't check that photo" | tested |
| 5 | A slow answer is said as "took too long" | tested |
| 6 | Server errors (5xx) are said as "the service is busy" | tested |
| 7 | That sentence no longer names Claude, which was wrong on OpenRouter | tested |
| 8 | Test the key: a free request that says whether the key works, and what is left of an OpenRouter key's limit | tested |
| 9 | Pasted keys are tidied: spaces, line breaks, quotes, "Bearer" | tested |
| 10 | A key pasted under the wrong provider is called out | tested |
| 11 | An OpenRouter model id that is not maker/model is called out | tested |
| 12 | The provider's request id is kept with each request, to quote to support | tested |
| 13 | Error messages are cut to 300 characters on the record | tested |
| 14 | The app has its own network session: no cache of photos or answers on disk, no cookies, 8 connections | syntax |
| 15 | Timeouts reported by the server (408 and 504) count as timeouts and are not sent again | tested |

## Spending

| # | Improvement | Checked |
|---|---|---|
| 16 | Fixed: the close crop was priced at four times its real size in the search estimate | tested |
| 17 | Fixed: "Marked queens only" was said when nothing at all would be checked | tested |
| 18 | Fixed: if the spending file could not be opened, it was replaced by one line and the month was lost | tested |
| 19 | Fixed: replies arriving together could write over each other in that file | tested |
| 20 | A line cut off by a crash no longer takes the next one with it | tested |
| 21 | Lines that cannot be written wait and are written later | tested |
| 22 | The month's total is kept, not added up from every entry at each scan | tested |
| 23 | Fixed: failed searches lowered the expected cost of the next, letting it over the limit | tested |
| 24 | Fixed: after a change of model, the old model's costs were still used | tested |
| 25 | This session's spending by kind of request, in Settings | tested |
| 26 | Spending by month, in Settings | tested |
| 27 | Spending exported as CSV | tested |
| 28 | How many more full searches fit the limits | tested |
| 29 | What a full search costs, shown in Settings | tested |
| 30 | The session's count can be started again without closing the app | tested |
| 31 | A negative or nonsense limit means no limit | tested |

## Scanning

| # | Improvement | Checked |
|---|---|---|
| 32 | Fixed: settings changes could reach the pipeline out of order | syntax |
| 33 | Keys are written to the Keychain when typing pauses, not at every character | syntax |
| 34 | Scans are timed on a clock that the phone's own time corrections cannot move | tested |
| 35 | A record's photo and answer times come from that one clock | tested |
| 36 | Each stream frame is shrunk once, not twice | tested |
| 37 | The same hint, after four times, is repeated every 15 s and not every 6 | tested |
| 38 | A hint that cannot be said at once is dropped, so it never follows a verdict late | syntax |
| 39 | Frames are checked half as often when the phone is running hot | syntax |
| 40 | Candidates dropped for an unusable box are counted on the record | tested |
| 41 | Each scan records the app version | tested |
| 42 | Each scan records the version of the prompts, which the evaluation also prints | tested |
| 43 | The wearer is told, once, when a photo could not be saved | tested |
| 44 | Whether the preview is drawn is sent in order with everything else | syntax |
| 45 | Fixed: marking a scan after a change of time zone left a second record of it | tested |

## Sound

| # | Improvement | Checked |
|---|---|---|
| 46 | Say it again: repeats the last answer | syntax |
| 47 | Speaking speed: slow, normal, fast | syntax |
| 48 | An English voice on phones set to another language | syntax |
| 49 | Hints can be switched off | syntax |
| 50 | The searching sound can be switched off | syntax |
| 51 | Settings shows where sound is going | syntax |
| 52 | "Watching for comb" is said when the camera comes on | syntax |
| 53 | A session that ends on an error says so aloud | syntax |
| 54 | The main screen keeps the session's scans and cost after Stop | syntax |

## History

| # | Improvement | Checked |
|---|---|---|
| 55 | Scans from earlier sessions are in History; before, they could only be reached in the Files app | tested |
| 56 | Saved scans that cannot be read are counted and left in place | tested |
| 57 | Delete a scan, photo and record, after confirming | tested |
| 58 | Delete all the scans the current filter shows, after confirming | syntax |
| 59 | Space used by saved scans | tested |
| 60 | Optional: delete scans after 30 or 90 days. Off by default; marked scans and those with notes are kept | tested |
| 61 | Scans grouped by day | tested |
| 62 | Filter: all, queen, not marked, wrong | tested |
| 63 | A tally of how many were marked and how many were right | tested |
| 64 | A note on each scan | tested |
| 65 | One row per scan exported as CSV | tested |
| 66 | CSV values holding a carriage return are quoted | tested |
| 67 | Share a scan's record as well as its photo | syntax |
| 68 | The photo opens full screen and can be enlarged up to 8 times | syntax |
| 69 | Boxes on the photo are numbered as in the list under it | syntax |
| 70 | Pictures already decoded are kept while scrolling | syntax |
| 71 | The list shows where she was and what the scan cost | syntax |
| 72 | VoiceOver reads out each box and where it is | tested |
| 73 | History opens whenever there are saved scans, not only after one this session | syntax |
| 74 | Swipe a scan in the list to mark it right or wrong | syntax |

## Screens and settings

| # | Improvement | Checked |
|---|---|---|
| 75 | The request count names the provider in use | syntax |
| 76 | Measurements panel: each gate reading beside its threshold, for setting them on real frames | tested |
| 77 | Paint dots are ringed on the live view; they were found but never shown | syntax |
| 78 | The live view stays on screen after the first scan | syntax |
| 79 | Seconds since the scan began | syntax |
| 80 | Disconnecting the glasses asks first | syntax |
| 81 | Reset settings, keeping keys and scans | syntax |
| 82 | Links to where each provider's keys are made | syntax |
| 83 | The mark's colour can be chosen by the year the queen was born | syntax |
| 84 | A library picture that cannot be opened says so | syntax |
| 85 | Full searches left, on the main screen | syntax |

## Evaluation harness

| # | Improvement | Checked |
|---|---|---|
| 86 | Pass 2 crops stay centred on the bee and are padded with grey, as in the app | tested |
| 87 | Pass 2 images are labelled "Image 1:" and "Image 2:", as in the app | tested |
| 88 | `--split` runs one side of the split only | tested |
| 89 | A warning when one source has images on both sides of the split | tested |
| 90 | `degrade.py` carries each image's group, which that warning needs | tested |
| 91 | `--estimate-only` prints the price and stops | tested |
| 92 | Answers are saved every 20 images, by replacing the file whole | tested |
| 93 | Median and 90th percentile seconds per image | tested |
| 94 | `--sample` takes images at random; `--limit` takes the first by name, often one clip | tested |
| 95 | Each run records which prompts it used, by hash | tested |
| 96 | Each run records when it finished | tested |
| 97 | Scoring reads a paint mark by the app's own rule | tested |
| 98 | `tools/split_by_group.py` splits by source and can cap images per source (parts 2 and 3 of spec 01) | tested |

## Project

| # | Improvement | Checked |
|---|---|---|
| 99 | Fixed: the timing test that failed now and then | tested |
| 100 | `tools/check.sh` runs every check that does not need a Mac | tested |

## Changed on purpose

- Evaluation results from before 86, 87 and 97 are not comparable with ones after: pass 2 now sees different images and paint marks are scored differently. No paid run had been made.
- `timingCSV` has one more column, `request_id`, at the end.
- Busy answers are retried, so a scan on an overloaded service can take up to about 20 s longer before it gives up.
