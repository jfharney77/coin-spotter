# Queen Spotter prompt rehearsal

Each round, three variants of the pass 1 (locate) prompt are tried on 12 degraded photos. The answers come from Opus agents who see only the prompt and one image, not from the bare API, and 12 images is far too few for firm rates. Treat every number here as indicative only.

## Round 1

Set: 12 tiles (8 with a queen, 5 of them marked; 4 without), all `photo/40cm/clean`, crop mode, queen scaled to 85 px. Labels in `eval/rehearsal/round1/labels.json`, answers in `predictions.json`, full scorer output in `score.json` and `score.md` in the same folder.

These numbers are indicative only. There are 12 images, so one image moves recall by 12.5 points and the 95% intervals span about 50 points. The answers come from agents shown the prompt and the image, not from the bare API.

### Variants

| Variant | Change |
|---|---|
| v1 | Baseline: first-draft locate prompt from `Prompts.swift`, sizes filled in (worker 48 to 60 px, queen 72 to 88 px). |
| v2 | v1 plus a search method paragraph: strip by strip, compare each bee with its neighbours, finish the picture before deciding. |
| v3 | v1 with the queen description rewritten around what shows at 70 to 90 px (1.5 times a worker, wings stop halfway, bare even abdomen, paint dot as a few bright pixels). |

### Scores (pass 1, a hit needs kind queen at medium or high confidence on the label)

| Variant | Recall | Marked | Unmarked | False alarms, no-queen images | False alarms, all images | Misses | Candidates on the 4 no-queen images |
|---|---|---|---|---|---|---|---|
| v1 | 75% (6/8) [41%-93%] | 4/5 | 2/3 | 0% (0/4) [0%-49%] | 0% (0/12) | img06, img08 | 4, spread over 3 images |
| v2 | 75% (6/8) [41%-93%] | 4/5 | 2/3 | 0% (0/4) [0%-49%] | 0% (0/12) | img06, img08 | 3, spread over 3 images |
| v3 | 62% (5/8) [31%-86%] | 3/5 | 2/3 | 0% (0/4) [0%-49%] | 0% (0/12) | img06, img07, img08 | 3, spread over 2 images |

IoU and centre matching give the same result. v1 and v2 tie; v1 is kept as best because it is the shorter prompt. The differences between variants are one image and are within noise.

### What the failures look like

Every miss is the kind the scorer calls "uncertain at label": the agent boxed the right bee and called it `unsure`. No variant missed the queen's location on any image. The best box on each queen image had IoU 0.56 to 0.92 against the label, in all three variants. No variant made a confident call on the wrong bee.

- img06 (unmarked, 664 px tile, dense cluster): all three variants boxed the reddish queen in the middle and said `unsure`, low. She is surrounded by touching workers and her outline merges with them. The boxes were about 62 to 66 px tall against an 85 px label, so the agents saw only part of her length.
- img08 (marked, dark queen, 344 px tile): all three boxed her and said `unsure` (medium in v1 and v2, low in v3). The label says she is marked, but the mark is a pale speck a few pixels wide and no agent mentioned it. Her body is dark like the comb, so only her length stood out.
- img07 (marked, turquoise dot, sparse comb): v1 and v2 said queen, high, on the paint dot. v3 saw the same dot and said `unsure`, medium, "could be a paint mark". The v3 wording describes the dot as a few flat bright pixels and stresses the 1.5 times length test; this queen does not look much longer than her neighbours, and the agent hedged.
- No-queen images (img02, img03, img04): most answers put one `unsure` box on the longest-looking worker. The scorer does not count these as false alarms, but each one is a pass 2 call. Only img11 got an empty list from all three.
- Drones: img02 and img03 are labelled as having drones. No variant reported a single `drone` candidate in the whole round.

### Limits of this round

- The queen sits within 10% of the tile centre in 7 of the 8 queen tiles, because crop mode cuts the tile around her. Several reasons say "near the center". An agent could score well here by boxing the middle bee, so location accuracy in this round says little.
- The size line in the prompt is wrong for some tiles. In the no-queen tiles (img02, img03, img04) workers are 90 to 120 px long, not 48 to 60, because the scale was assumed from the dataset. The agents compared with neighbours and did not call these queens.
- All tiles are clean and at 40 cm. Nothing here tests blur, distance or the `too_far` and `too_blurry` views. Every answer said `bees_on_comb`.
- No false alarms were scored, so the round cannot rank the variants on false alarms.

### Lessons for round 2

1. Finding her is not the problem at this size; committing is. The misses are queens that were boxed and then called `unsure`. Variants should work on when to say queen at medium confidence, for example: a bee clearly longer than every neighbour with abdomen showing past the wings is queen, medium, even when the thorax and the ring of workers cannot be seen.
2. Keep the paint dot as a strong, simple cue. v3's more careful wording cost a hit on the clearest mark in the set. Say plainly that a dot of flat colour on the thorax that is not pollen on a leg is enough for queen, high. Add that a mark can be pale, worn or only a few pixels, so look at the thorax of any long bee (img08).
3. Say how a dark queen on dark comb and a queen in a tight cluster look: only part of her may show, and length compared with neighbours is the cue left.
4. Do not lean on the absolute pixel sizes. Tell the model the sizes are a guide and neighbours are the reference, since tile scale varies.
5. One `unsure` box per no-queen tile is the going rate. A variant could try to cut this (name the stretched worker test: wings still reach the tip) but must be checked against recall, because the same hedging is what keeps img06 and img08 in the list at all.
6. The drone instruction did nothing this round. Either make it concrete for this size (wide, blunt, wings cover the end) or accept that drones go unreported at pass 1.
7. v2's search method changed nothing measurable on centred tiles. It may matter on tiles where the queen is off centre, so the next set should include off-centre queens, a degraded condition or a second distance before it is dropped.

## Round 2

Set: 12 new tiles (8 with a queen, 4 of them marked; 4 without), all `photo/40cm/clean`, crop mode, queen scaled to 85 px, none of the round 1 source images. Tile sizes run from 362 px square to 1709 x 1281. Labels in `eval/rehearsal/round2/labels.json`, answers in `predictions.json`, full scorer output in `score.json` and `score.md` in the same folder.

These numbers are indicative only. There are 12 images, so one image moves recall by 12.5 points and the 95% intervals span about 50 points. The answers come from Opus agents shown the prompt and the image, not from the bare API. The set is different from round 1, so the two rounds' rates cannot be compared directly.

### Variants (all start from round 1 v1)

| Variant | Change |
|---|---|
| v1 | Commitment rule: a bee clearly longer than every neighbour with abdomen past its wing tips is queen, medium, even without thorax or retinue; unsure is for marginal length or hidden wing ends. States that only medium or high candidates get the second look. |
| v2 | Paint mark and hard cases: flat colour on the thorax alone is queen, high; a mark can be pale, worn or a few pixels; a paragraph on the dark queen on dark comb and the queen partly hidden in a cluster. |
| v3 | Non-queens judged against neighbours: pixel sizes are a rough guide, the drone is described by outline, the stretched worker gets the wing test. |

### Scores (pass 1, a hit needs kind queen at medium or high confidence on the label)

| Variant | Recall | Marked | Unmarked | False alarms, no-queen images | False alarms, all images | Misses | Kind of miss | Candidates on the 4 no-queen images | Wrong-bee candidates on queen images |
|---|---|---|---|---|---|---|---|---|---|
| v1 | 75% (6/8) [41%-93%] | 4/4 | 2/4 | 0% (0/4) [0%-49%] | 0% (0/12) | img08, img12 | empty list on both | 3 on 2 images (1 drone, 2 unsure) | 0 |
| v2 | 75% (6/8) [41%-93%] | 4/4 | 2/4 | 0% (0/4) [0%-49%] | 0% (0/12) | img08, img12 | unsure box on a different bee | 2 on 2 images | 3 (1 medium) |
| v3 | 75% (6/8) [41%-93%] | 4/4 | 2/4 | 0% (0/4) [0%-49%] | 0% (0/12) | img08, img12 | unsure box on a different bee | 1 on 1 image | 2 (both low) |

IoU and centre matching give the same result. All three variants tie on recall and false alarms, with the same two misses. v3 is named best on the tie-break of fewest extra candidates (fewest pass 2 calls) and it is also the shortest prompt of the three. That tie-break rests on one or two boxes and is within noise. Best recall is the same as round 1's best (75%), so this round did not improve on it.

### What the failures look like

Round 1's misses were queens that were boxed and called `unsure`. That did not happen once this round: every queen that was boxed was called queen (17 of 18 hits at high, v3 gave img01 medium). Both misses this round are queens that no variant boxed at all. I opened both with the label box drawn on.

- img08 (unmarked, 1709 x 1281, whole frame side with roughly 300 bees): the queen is at the lower middle (label at x 928, y 980), inside a dense band of workers along the bottom of the frame. Zoomed in she is plain to see: a long dark amber abdomen, longer than any neighbour. At full-tile view she is one bee in 300 and about 5% of the tile width. v1 returned nothing. v2 and v3 both boxed the same worker about 490 px away (x 535, y 690), a bee standing alone on pale capped comb, and called it `unsure`, low. The lone bee on a clear background drew the eye; the queen in the crowd did not. This is a search failure, not a judgement failure, and it is the first tile in either round where the queen was far from the centre of a large, busy tile.
- img12 (unmarked, 645 px, from a video frame): the queen sits under a hazy, smeared patch in the middle of the tile, probably motion blur. With the label box drawn I can make out a pale grey shape and nothing else: no abdomen, no wings, no outline. v1 returned nothing. v2 and v3 boxed a long dark shape at the right edge (x 520, y 255), which lies outside the label, v2 at medium. v2 also boxed a shiny worker just left of the label as a possible worn mark. No one said `too_blurry`, which is fair, as the rest of the tile is sharp. I do not think any prompt finds this queen at pass 1 from the still; the most a prompt can do is get an `unsure` box put on a smeared patch among sharp bees.
- img09 (no queen labelled, 1280 px, beekeeper holding a pointer to the comb): all three variants boxed the bee at the pointer tip as `unsure`, medium, and gave the pointer as the reason. Not scored as a false alarm, but medium means a pass 2 call. The reasoning is sensible (the label could even be wrong here) and worth keeping; the bees on this tile are about 40 px and no shape can be judged.
- img07 (no queen, has drones, 486 px): v1 reported a drone, medium, the first `drone` in either round, and it does look like one (broad, blunt, big eyes). v1 and v2 also put an `unsure`, low, on a long-looking worker next to it. v3, with the wing test for stretched workers, returned an empty list, which is the right answer.
- img03 (no queen, 1280 px, whole frame at arm's length): all three said `too_far` with no candidates. Bees are about 35 to 45 px. Reasonable. img08 and img09 have bees nearly as small and were called `bees_on_comb`.
- Marked queens: 4 of 4 in every variant, all at high, all citing the paint dot. On this set the plain paint-dot wording works whichever variant carries it.
- img02 and img12 are also labelled as having drones; no drone was reported there.

### What the failures share

- Both misses are unmarked queens, and both are failures to find her, one from crowd size (img08) and one from blur (img12). Neither is about when to commit, so round 1's commitment rule (v1) was not tested by this set: nothing was correctly boxed and then hedged.
- When the true queen is not found, the hard-case and include-if-in-doubt wording (v2, and the base text in v3) produces an `unsure` box on some other bee. That costs a pass 2 call and gains nothing. v1 gave an empty list in the same cases.
- Coordinates were on the right scale everywhere. Boxes on the six found queens sit on the labels (offsets of a few pixels), including on the 1133 and 1256 px tiles, so there is no sign of the agents answering in a resized frame.

### Limits of this round

- Still all clean, 40 cm, crop mode. Zero scored false alarms again, so variants cannot be ranked on false alarms.
- The three variants each changed a different thing and all scored the same, so the round gives no evidence for or against any single edit except the small candidate-count differences above.
- img12 is close to unwinnable and img09's label is doubtful. With those out, the set has one informative miss (img08).

### Lessons for round 3

1. Merge rather than choose. No edit from round 2 hurt recall. v3's wing test removed an `unsure` on a stretched worker, v1 gave the first drone report (on the unchanged base drone wording, so that may be chance), and the plain paint-dot rule held at 4 of 4. A sensible base for round 3 is v3 plus v2's paint-mark sentence; treat v1's commitment rule as untested and carry it only if the next set has a hedged queen to test it on.
2. The open problem is search on a large crowded tile (img08). Try a variant with a search method tied to crowd size: when there are more than about a hundred bees, work through the tile in quarters or strips and look hardest inside the dense clusters, since a queen is usually in the crowd and not alone on open comb. Round 1's v2 search paragraph showed nothing on centred tiles; img08 is the case it was written for.
3. Warn against the lone-bee pull: a bee standing by itself on pale comb looks bigger and clearer than bees in a crowd, and that alone is not a reason to list it. Compare it with the nearest workers first.
4. Try a variant for blur patches: a smeared or hazy patch among otherwise sharp bees may be a moving queen; box the patch as `unsure`, low or medium, and say why. Check it against no-queen tiles, since it could add a box to every tile with a fanning worker.
5. Keep the pointer cue. A beekeeper's finger or tool pointing at a bee is a fair reason for an `unsure` box; consider saying so in the prompt so the confidence is chosen on purpose (medium sends it to pass 2).
6. Consider a tile-size hint in place of fixed sizes: if bees are under about 40 px long, say `too_far` (img03) or at least do not go above `unsure`. Agents were not consistent between img03 (`too_far`) and img08 and img09 (`bees_on_comb`) at similar bee sizes.
7. The next set should contain what this one lacked: more large tiles with the queen off centre in a crowd, at least one hedge-prone queen (dense cluster, dark on dark) to test the commitment rule, a degraded condition, and no-queen tiles with a long-looking worker. Without those, three more variants will tie again.
8. Change one thing per variant, and keep the 12-image caveat: a tie at 6 of 8 says nothing about which wording is better.

## Prompts adopted at the end of the build

- Pass 1: round 1 v1, which is the first-draft locate prompt unchanged. It is in `Prompts.swift` and mirrored in `eval/prompts/pass1.txt` (without the JSON-shape lines the rehearsal variants carry, because the API enforces the shape with a schema). Round 2 did not beat it: all three round 2 variants tied it at 6 of 8 on a different set.
- Pass 2 and the dot check: the first drafts, mirrored in `eval/prompts/pass2.txt` and `confirm_dot.txt`. Neither has been rehearsed or measured.
- The three files are written from `Prompts.swift` by `QUEEN_PROMPTS_DIR=../eval/prompts swift test --filter PromptsMirrorTests`, run in `Core`. `swift test` fails if they drift.

Not done: the paid measurement with `run_eval.py`. No model, effort or prompt has been chosen on API results, the 40 percent holdout has not been scored, and there is no statement yet on whether unmarked detection meets the spec's bar. The round 2 lessons (search on large crowded tiles, the wing test for stretched workers) are not in the shipped prompt.
