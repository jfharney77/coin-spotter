# Evaluation data

Collected 2026-12-04. Everything under `eval/data/` is downloaded or derived and is not committed to git.

## What is on disk

| | Count |
|---|---|
| Images in `eval/data/manifest.json` | 244 |
| With a queen box | 196 (100 marked, 92 unmarked, 4 unknown) |
| Without a queen | 48 |
| With drones labelled | 94 (52 of them also have a queen) |
| Split `iterate` / `holdout` | 152 / 92 (queen 124 / 72, no queen 28 / 20) |
| Size of `eval/data/raw` | about 360 MB |

Read the limits below before trusting any number measured on this set. The counts meet the spec's target, but the variety does not.

## Limits

1. **Few independent scenes.** The 196 queen images come from 58 distinct sources. 142 of them are frames from four video clips (`IMG_2150_MOV` 61, `pexels-sanya-10082788` 37, `pexels-sanya-10082786` 32, `IMG_2152_MOV` 12), so they show the same two or three queens again and again. Every marked queen in the clips is the same red-marked queen. The manifest carries a `group` field naming the clip; score per group, or take one image per group, before quoting recall.
2. **The split leaks.** The split is by hash of the image id, as specified, so frames of one clip land on both sides. Holdout numbers will flatter the prompts. Splitting by `group` would fix this; it was not done because the task fixed the rule.
3. **Mostly comb-patch scale, not whole-frame scale.** 236 images are 640x640. The queen box is typically 150 px long (10th to 90th percentile 75 to 242 px), about 23 percent of the image side, with a median of 25 other bees labelled around her. Only 11 queen images show her under 10 percent of the image side, and 65 show her under 15 percent. `degrade.py` must shrink these to glasses scale; after that each image covers only a patch of a frame.
4. **Stretched.** The 640x640 images were resized by Roboflow with "stretch", from originals of unknown shape (mostly 16:9 video). Bees are squashed or elongated by up to about 1.8 times along one axis. Body proportions, which matter for telling a queen from a worker, are therefore distorted. `stretched_to_square` is true on these.
5. **Some augmentation remains.** The uploader's images were already sheared or rotated before upload. The build picks the cleanest copy of each source image; 22 of the 244 still have dark padded corners (`padding_fraction` above 0.02).
6. **"No queen" means no queen labelled.** 24 of the 48 come from two clips (`IMG_2602_MOV`, `IMG_2603_MOV`). Some are whole frames covered in bees; nobody has checked that a queen is not hiding in them.
7. **`marked` was judged by eye** from a crop of each queen box, by the agent that built the set, not by the dataset authors. The four `unknown` are crops where a dot could not be told from glare.
8. **Eight full-resolution phone photos** (4000x3000, 3000x4000, 2160x3840) are the best images here: real frames, queen 200 to 640 px long, 3 marked. Their `has_drones` is `unknown`, because that set labels only the queen.

## Manifest

`eval/data/manifest.json` is a list of:

```
{ id, path, width, height,
  queens: [{ x, y, width, height, marked }],   // pixels, origin top left; marked is true, false or "unknown"
  has_drones,                                  // true, false or "unknown"
  source, licence,
  split,                                       // "iterate" or "holdout"
  group, stretched_to_square, padding_fraction, other_bee_boxes }   // extras
```

- `path` is relative to `eval/data/`.
- `split`: `int(sha256(id).hexdigest()[:8], 16) % 100 < 60` is `iterate`, otherwise `holdout`.
- Polygon labels were converted to their bounding rectangle.
- Rebuild with `python3 -I eval/data/tools/build_manifest.py`. It reads `eval/data/tools/marked_labels.json` for the by-eye marked labels.

## Sets used

### sharf-l0zyx / bee-model, version 4

- Source: https://universe.roboflow.com/sharf-l0zyx/bee-model/dataset/4
- Fetched from a public mirror of the export: https://github.com/knimnad/BeeHive (commit f98a284, directory `Bee_Detecter/bee-model-4`). No login needed.
- Licence: CC BY 4.0 (stated in `README.dataset.txt` and `data.yaml` inside the export).
- 1695 images, 640x640, YOLO polygon labels, classes `Queen bee`, `bee`, `drone`. Three augmented copies of each source image in train (flip, rotation up to 15 degrees).
- Used: one copy of each of the 236 source images, the one with the least padding. 188 have a queen, 48 do not.
- On disk: `eval/data/raw/roboflow-sharf-bee-model-v4/`

### mouadh-ben-amor / queen-bee-detection

- Source: https://universe.roboflow.com/mouadh-ben-amor/queen-bee-detection-mjyh0-huprt
- Fetched from: https://github.com/Mouadh1311/queen-bee-detection (commit 043a9b2). No login needed.
- Licence: CC BY 4.0 (stated in the export).
- 1350 images, YOLO polygon labels, one class `queen bee`. 1342 are 704x704 augmented copies (mosaic, greyscale, shear) of the same source images as the set above; 8 are phone photos at full resolution.
- Used: only the 8 full-resolution photos.
- On disk: `eval/data/raw/roboflow-mouadh-queen-bee-detection/`

Attribution for both: "Provided by a Roboflow user", CC BY 4.0, at the URLs above. The stock images inside them (Pexels, Unsplash, Pixabay file names) were gathered by the uploaders; their original licences were not checked one by one. Fine for private research; do not redistribute the images.

Only images, label files, `data.yaml` and the two readme files were extracted. Code, model weights and `labels.cache` files in the mirrors were left out or deleted, and nothing from them was run.

## Looked at and rejected

| Set | URL | Licence | Images, labels | Why not |
|---|---|---|---|---|
| bees-wxttk / Queen Bee v4 | https://universe.roboflow.com/bees-wxttk/queen-bee-8uwsj/dataset/4 (mirror https://github.com/youssefesmaelabdellal/-Queen-Worker-Bee-Detector) | CC BY 4.0 | 1095, YOLO, `Queen-Bee`, `worker-bee` | Downloaded, inspected, deleted. The 154 queen images are small stock close-ups (many 275x183); the other 941 are a hive entrance video. |
| matt-nudi / Honey Bee Detection Model v2 | https://universe.roboflow.com/matt-nudi/honey-bee-detection-model-zgjnb (mirror https://github.com/fathaaa/Bee-Detector) | CC BY 4.0 stated | 834, CSV boxes, `bee`, `drone`, `pollenbee`, `queen` | Downloaded, inspected, deleted. Only 28 queen images, mostly close-ups taken from stock agencies (Getty, Alamy, iStock watermarks visible), so the stated licence is doubtful. The rest is entrance video. |
| alis-workspace / queen v4 | https://universe.roboflow.com/alis-workspace-ckgzp/queen-vokz2 (mirror https://github.com/sandeshbnyak/queen-honey-bee-detection) | CC BY 4.0 | 2836, YOLO, `queen` | Not downloaded. 640x640 stretched with shear and noise augmentation. Has negatives; a fallback if more are wanted. |
| BruceYounggit/Queenbee_Detect | https://github.com/BruceYounggit/Queenbee_Detect | none stated | 49, YOLO, `queen`, `worker` | No licence. |
| yyaddaden/QueenBeeDetection | https://github.com/yyaddaden/QueenBeeDetection | MIT | 238 queen and 238 worker crops | Single-bee crops for a classifier, no boxes. |
| BEEHIVE (Mendeley) | https://data.mendeley.com/datasets/5yz78xxpmy/1 | CC BY 4.0 | 2057 frame images, YOLO, `bee`, `blurred_bee` | No queen class. Could supply extra no-queen frames, but a queen may be present unlabelled. Not downloaded. |
| FAIRHiveFrames-1K | https://zenodo.org/records/19241078 | CC BY 4.0 | 1265 frames, cell-level classes | Comb cells, not bees. |
| Effective Searching for the Honeybee Queen | https://zenodo.org/records/15042229 | CC BY 4.0 | one 5 GB text file | Queen coordinates only, no images. |
| On the Movement of the Honeybee Queen | https://zenodo.org/records/15682344 | CC BY 4.0 | CSV detections | No images. |
| training dataset of honeybee | https://zenodo.org/records/10827406 | CC BY 4.0 | 3411 PNG, YOLO | Tiny single-bee crops (5 to 10 kB each), no description. |
| SCIBee, Bee Image Object Detection, timm/bee-dataset | IEEE DataPort, Dataset Ninja, Hugging Face | various | bees at hive entrance or on flowers | No queen labels. |

Searches of Hugging Face, Kaggle, Figshare and Dryad found no queen image set with boxes. The Kaggle results were audio (queenless hive sound).

## Needs login

Roboflow Universe is where almost all labelled queen images live, and it only exports with a free account and API key. None was available, so these were not fetched. The first two are the ones worth getting: ask for the original images, not an augmented version.

| Set | URL | Licence | Size, classes |
|---|---|---|---|
| Queen_Bee by SharedWS | https://universe.roboflow.com/sharedws/queen_bee-kcfnv | check on page | 583, `queenBee` |
| Bee Detection by Workspace 1 | https://universe.roboflow.com/workspace-1-tu7e5/bee-detection-h59jf | CC BY 4.0 | `bee`, `drone`, `pollenbee`, `queen` |
| bees by Nectar / Andrew Hofer | https://universe.roboflow.com/nectar/bees-ytrmp-o8kmc and https://universe.roboflow.com/andrew-hofer-1qh7e/bees-ytrmp | CC BY 4.0 on the first | about 6400, `bee`, `queen`, `mite` |
| queen_drone_bee-detection | https://universe.roboflow.com/beekeeper4/queen_drone_bee-detection | check on page | queen, drone, bee |
| Find the queen | https://universe.roboflow.com/lars-workspace-1/find-the-queen | check on page | unknown |
| Queen_bee_detection | https://universe.roboflow.com/queenbee/queen_bee_detection-k2nw7 | check on page | unknown |
| Queen Bee by Detection | https://universe.roboflow.com/detection-a6lof/queen-bee | CC BY 4.0 | 97, `Queen-Bee` |
| sharf-l0zyx / bee-model and mouadh-ben-amor (the two sets used here) | URLs above | CC BY 4.0 | Worth refetching: the "raw" export gives the source images unstretched and without augmentation, which removes limits 4 and 5. |

Steps:

1. Create a free account at https://roboflow.com and copy the private API key from Settings, API Keys.
2. On the dataset page open Dataset, pick a version (or "raw images" where offered), choose Download Dataset, format YOLOv8, "show download code". The page shows a `curl -L "https://universe.roboflow.com/ds/<token>?key=<API key>"` line.
3. Run it into a new empty directory: `mkdir eval/data/raw/<set-name> && cd eval/data/raw/<set-name> && curl -L "<that url>" -o roboflow.zip && unzip roboflow.zip && rm roboflow.zip`.
4. Add the set to `eval/data/tools/build_manifest.py` (class index of the queen, source URL, licence) and rebuild.

A catalogue of further Roboflow queen sets, with notes, is kept at https://github.com/Gratheon/models-queen-bee-detector (`datasets/catalog.yaml`).

## What would improve this most

The wearer's own photos through the glasses (spec, data source 1) matter more than anything above. Among public data, unstretched originals from Roboflow with an API key come next. Wikimedia Commons has CC-licensed whole-frame photos with queens, but they carry no boxes and would need labelling by hand.
