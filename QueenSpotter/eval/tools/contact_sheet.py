"""Pictures of what went wrong: a sheet of every miss and false alarm.

A score says how many; only looking says why. Each square shows one image around
the queen (green box) or the wrong call (red), with the id and what happened.

    python tools/contact_sheet.py --labels data/degraded/holdout/labels.json \\
        --predictions report/run.json --out report/wrong.jpg
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import score  # noqa: E402

SIDE = 320
CAPTION = 34
MARGIN = 60  # pixels of picture shown beyond the boxes


def square(image: Image.Image, label: dict, pred: dict, judged: dict, stage: str, caption: str) -> Image.Image:
    candidates = [c for c in pred.get("candidates") or [] if isinstance(c, dict) and score._box(c)]
    calls = [c for c, level in zip(candidates, score.levels(candidates, stage)) if level == "positive"]
    queens = label.get("queens") or []
    boxes = (queens if judged["miss_kind"] else calls) or queens or calls
    if boxes:
        x0 = min(b["x"] for b in boxes) - MARGIN
        y0 = min(b["y"] for b in boxes) - MARGIN
        side = max(max(b["x"] + b["width"] for b in boxes) + MARGIN - x0, max(b["y"] + b["height"] for b in boxes) + MARGIN - y0)
    else:
        x0, y0, side = 0, 0, max(image.size)
    scale = SIDE / side
    out = Image.new("RGB", (SIDE, SIDE + CAPTION), (255, 255, 255))
    # Outside the image `crop` gives black, which is fine for looking at.
    out.paste(image.crop((int(x0), int(y0), int(x0 + side), int(y0 + side))).resize((SIDE, SIDE), Image.BICUBIC), (0, 0))
    draw = ImageDraw.Draw(out)
    for group, colour in ((queens, (0, 200, 0)), (calls, (230, 0, 0))):
        for b in group:
            x, y = (b["x"] - x0) * scale, (b["y"] - y0) * scale
            draw.rectangle((x, y, x + b["width"] * scale, y + b["height"] * scale), outline=colour, width=2)
    draw.rectangle((0, SIDE, SIDE, SIDE + CAPTION), fill=(255, 255, 255))
    draw.text((4, SIDE + 3), caption[-50:], fill=(0, 0, 0))
    draw.text((4, SIDE + 18), (judged["miss_kind"] or "false alarm").replace("_", " "), fill=(90, 90, 90))
    return out


def sheet(labels: dict, preds: dict, root: Path, *, stage: str, columns: int = 4, most: int = 60) -> tuple[Image.Image | None, int]:
    """The sheet, and how many images went wrong (which may be more than fit)."""
    wrong = []
    for image_id in sorted(i for i in preds if i in labels and not preds[i].get("error")):
        judged = score.judge_image(labels[image_id], preds[image_id], stage=stage, criterion="centre",
                                   iou_threshold=score.DEFAULT_IOU, centre_margin=0.0)
        if judged["miss_kind"] or judged["false_alarm"]:
            wrong.append((image_id, judged))
    squares = []
    for image_id, judged in wrong[:most]:
        with Image.open(root / labels[image_id]["file"]) as im:
            squares.append(square(im.convert("RGB"), labels[image_id], preds[image_id], judged, stage, image_id))
    if not squares:
        return None, 0
    columns = min(columns, len(squares))
    rows = -(-len(squares) // columns)
    out = Image.new("RGB", (columns * SIDE, rows * (SIDE + CAPTION)), (255, 255, 255))
    for n, im in enumerate(squares):
        out.paste(im, (n % columns * SIDE, n // columns * (SIDE + CAPTION)))
    return out, len(wrong)


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--labels", required=True)
    p.add_argument("--image-root", help="folder the image paths are under (default: the labels file's folder)")
    p.add_argument("--predictions", required=True, nargs="+")
    p.add_argument("--variant", help="which variant, when the files hold several")
    p.add_argument("--stage", choices=("pass1", "final", "spoken"), default="final")
    p.add_argument("--out", required=True, help="the sheet, .jpg or .png")
    p.add_argument("--most", type=int, default=60)
    args = p.parse_args(argv)
    variants = score.load_predictions([Path(x) for x in args.predictions])
    name = args.variant or (next(iter(variants)) if len(variants) == 1 else None)
    if name not in variants:
        p.error("name one with --variant: " + ", ".join(variants))
    root = Path(args.image_root) if args.image_root else Path(args.labels).resolve().parent
    out, count = sheet(score.load_labels(Path(args.labels)), variants[name], root, stage=args.stage, most=args.most)
    if out is None:
        print("nothing went wrong, so there is no sheet")
        return 0
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    out.save(args.out)
    print(f"{min(count, args.most)} of {count} wrong images in {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
