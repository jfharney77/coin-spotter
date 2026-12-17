"""Measure the photo sharpness figure the app uses (PhotoCheck.swift) on the
evaluation images, clean and motion-blurred, and suggest a threshold.

Each queen image is resampled so the queen is the length the glasses photo
would show at 40 cm (as degrade.py does), then measured as it is and again
after degrade.py's motion blur. The figure is the same one the app computes:
the photo is cut into a 4 x 4 grid, the variance of the Laplacian of the
brightness is taken on a patch at the middle of each cell, and the photo's
figure is the median over cells.

One difference from the app: the app skips cells that are not comb-coloured.
Every image in the set is comb edge to edge, so all 16 cells are used here.

    python tools/sharpness_table.py --manifest data/manifest.json --out report/sharpness.md
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import degrade  # noqa: E402

GRID = 4          # PhotoCheck.grid
PATCH_SIDE = 256  # Tuning.photoSharpnessPatchSide


def luma(img: np.ndarray) -> np.ndarray:
    """Brightness as PixelImage.luma computes it (BT.601, whole numbers)."""
    # degrade.py works in floats from 0 to 1; the app sees whole bytes.
    if np.issubdtype(img.dtype, np.floating):
        img = np.clip(np.rint(img * 255.0), 0, 255)
    rgb = img.astype(np.int64)
    return (77 * rgb[..., 0] + 150 * rgb[..., 1] + 29 * rgb[..., 2]) >> 8


def laplacian_variance(plane: np.ndarray) -> float:
    """SceneGate.laplacianVariance: four neighbours minus four times the pixel."""
    if plane.shape[0] < 3 or plane.shape[1] < 3:
        return 0.0
    c = plane[1:-1, 1:-1]
    response = plane[1:-1, :-2] + plane[1:-1, 2:] + plane[:-2, 1:-1] + plane[2:, 1:-1] - 4 * c
    return float(response.var())


def cell_sharpness(img: np.ndarray) -> list[float]:
    """One figure per grid cell, row by row."""
    plane = luma(img)
    h, w = plane.shape
    out = []
    for row in range(GRID):
        for col in range(GRID):
            x0, x1 = w * col // GRID, w * (col + 1) // GRID
            y0, y1 = h * row // GRID, h * (row + 1) // GRID
            side = min(PATCH_SIDE, x1 - x0, y1 - y0)
            px = x0 + (x1 - x0 - side) // 2
            py = y0 + (y1 - y0 - side) // 2
            out.append(laplacian_variance(plane[py:py + side, px:px + side]))
    return out


def photo_sharpness(img: np.ndarray) -> float:
    return float(np.median(cell_sharpness(img)))


def measure(args: argparse.Namespace) -> dict:
    manifest = Path(args.manifest)
    root = Path(args.image_root) if args.image_root else manifest.parent
    entries = [e for e in degrade.load_manifest(manifest) if e.get("queens")]
    target = degrade.QUEEN_PX_AT_REFERENCE["photo"]
    rows = []
    skipped = 0
    for entry in entries:
        length = max(degrade.queen_length(q) for q in entry["queens"])
        scale = target / length
        if scale > args.max_upscale:
            skipped += 1
            continue
        with Image.open(root / entry["path"]) as im:
            im = degrade.resample(im.convert("RGB"), scale)
        clean = degrade.to_array(im)
        rng = degrade.rng_for(args.seed, entry["id"])
        row = {"id": entry["id"], "scale": scale, "clean": photo_sharpness(clean)}
        for length_px in args.blur:
            blurred = degrade.motion_blur(clean, length_px, float(rng.uniform(0, 180)))
            row[f"blur{length_px}"] = photo_sharpness(blurred)
        rows.append(row)
    return {"rows": rows, "skipped": skipped, "queen_images": len(entries)}


def best_threshold(clean: np.ndarray, blurred: np.ndarray, max_clean_rejected: float) -> tuple[float, float, float]:
    """The threshold that catches the most blurred photos while rejecting at
    most `max_clean_rejected` of the clean ones."""
    best = (0.0, 0.0, 0.0)
    for t in np.unique(np.concatenate([clean, blurred])):
        rejected = float((clean < t).mean())
        caught = float((blurred < t).mean())
        if rejected <= max_clean_rejected and caught > best[2]:
            best = (float(t), rejected, caught)
    return best


def report(result: dict, args: argparse.Namespace) -> str:
    rows = result["rows"]
    clean = np.array([r["clean"] for r in rows])
    lines = [
        "# Photo sharpness on the evaluation images",
        "",
        f"{len(rows)} queen images measured, each resampled so the queen is 85 px long "
        f"({result['skipped']} of {result['queen_images']} left out because that needs more than "
        f"{args.max_upscale}x enlargement). Written by `eval/tools/sharpness_table.py`.",
        "",
        "The figure is PhotoCheck's: the median, over a 4 x 4 grid, of the variance of the Laplacian "
        "on a patch at the middle of each cell.",
        "",
        "| Condition | 5th percentile | Median | 95th percentile |",
        "|---|---|---|---|",
    ]

    def pct(a):
        return " | ".join(f"{np.percentile(a, p):.0f}" for p in (5, 50, 95))

    lines.append(f"| Clean | {pct(clean)} |")
    for length_px in args.blur:
        lines.append(f"| Motion blur, {length_px} px | {pct(np.array([r[f'blur{length_px}'] for r in rows]))} |")
    lines += ["", "## Thresholds", "",
              "For each blur length: the threshold that catches the most blurred photos while turning away "
              f"at most {args.max_clean_rejected:.0%} of clean ones.", "",
              "| Blur | Threshold | Clean photos rejected | Blurred photos caught |", "|---|---|---|---|"]
    for length_px in args.blur:
        blurred = np.array([r[f"blur{length_px}"] for r in rows])
        t, rejected, caught = best_threshold(clean, blurred, args.max_clean_rejected)
        lines.append(f"| {length_px} px | {t:.0f} | {rejected:.0%} | {caught:.0%} |")
    t = args.threshold
    lines += ["", f"## The threshold the app uses: {t:.0f}", "",
              "`Tuning.photoMinSharpness`. Set low on purpose: a threshold that is too high calls every photo "
              "blurred, and none of these images came through the glasses.", "",
              "| Condition | Photos under the threshold |", "|---|---|",
              f"| Clean (wrongly turned away) | {float((clean < t).mean()):.1%} |"]
    for length_px in args.blur:
        blurred = np.array([r[f"blur{length_px}"] for r in rows])
        lines.append(f"| Motion blur, {length_px} px (caught) | {float((blurred < t).mean()):.0%} |")
    lines += ["", "## Same photo, before and after", "",
              "How far the figure falls when one photo is blurred, as blurred divided by clean.", "",
              "| Blur | 5th percentile | Median | 95th percentile |", "|---|---|---|---|"]
    for length_px in args.blur:
        ratio = np.array([r[f"blur{length_px}"] / r["clean"] for r in rows if r["clean"] > 0])
        lines.append(f"| {length_px} px | " + " | ".join(f"{np.percentile(ratio, p):.2f}" for p in (5, 50, 95)) + " |")
    return "\n".join(lines) + "\n"


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--manifest", default=str(Path(__file__).resolve().parent.parent / "data" / "manifest.json"))
    p.add_argument("--image-root")
    p.add_argument("--out", help="write the Markdown report here")
    p.add_argument("--blur", type=int, nargs="+", default=[4, 7, 11], help="motion blur lengths in px (default: 4 7 11)")
    p.add_argument("--max-upscale", type=float, default=1.5)
    p.add_argument("--max-clean-rejected", type=float, default=0.05)
    p.add_argument("--seed", type=int, default=0)
    p.add_argument("--threshold", type=float, default=150.0, help="the app's Tuning.photoMinSharpness (default: 150)")
    args = p.parse_args(argv)
    text = report(measure(args), args)
    if args.out:
        Path(args.out).write_text(text, encoding="utf-8")
    print(text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
