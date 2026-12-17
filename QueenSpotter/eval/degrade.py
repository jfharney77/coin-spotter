#!/usr/bin/env python3
"""Turn labelled bee-frame photos into what the glasses camera would see.

Reads a manifest of labelled photos, resamples each so the queen is the pixel
length the glasses would give at a chosen distance, cuts it into tiles of at
most 1792 px a side (or one crop of that size), optionally adds motion blur,
JPEG compression, glare and a veil-mesh overlay, and writes the degraded JPEGs
plus a labels JSON with the queen boxes in output pixel coordinates.

Deterministic: the same manifest, arguments and seed give the same bytes.

See README.md for the commands.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import math
import statistics
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

# ---------------------------------------------------------------------------
# Numbers from SPEC.md "The problem in numbers". All are estimates until
# phase 0 measures them on the device; override on the command line.
# ---------------------------------------------------------------------------

REFERENCE_DISTANCE_CM = 40.0
# Queen length in pixels at the reference distance, per camera source.
QUEEN_PX_AT_REFERENCE = {"photo": 85.0, "stream": 27.0}
DEFAULT_DISTANCES_CM = (25.0, 40.0, 55.0)

# Tiler limits (SPEC.md "Tiler", mirrored in Core/Tuning.swift).
TILE_MAX_SIDE = 1792
TILE_OVERLAP = 0.15

# Every output is saved at this JPEG quality (Tuning.jpegQuality = 0.9).
OUTPUT_JPEG_QUALITY = 90

# Degradation strengths. Guesses, kept in one place so phase 0 can correct them.
JPEG_HARSH_QUALITY = 35        # the "jpeg" condition: one extra round trip at this quality
BLUR_LENGTH_AT_REFERENCE = 7   # motion blur length in px for the photo at 40 cm; scales with queen size
GLARE_STRENGTH = 0.85          # peak added brightness, 0 to 1
GLARE_RADIUS_FRACTION = 0.15   # glare blob sigma as a fraction of the shorter tile side
MESH_PITCH_QUEENS = 0.30       # mesh pitch as a fraction of queen length (out-of-focus veil threads)
MESH_OPACITY = 0.35            # how dark the blurred threads are
MESH_HAZE = 0.15               # contrast lost to the veil overall

DEGRADATIONS = ("blur", "jpeg", "glare", "mesh")

# A queen cut by a tile edge counts as present only if this much of her box is inside.
VISIBLE_FRACTION_FOR_PRESENT = 0.5


# ---------------------------------------------------------------------------
# Manifest
# ---------------------------------------------------------------------------

def load_manifest(path: Path) -> list[dict]:
    """Load the manifest. Accepts a JSON list, a JSON object with an "images"
    list, or JSON Lines (one entry per line)."""
    text = path.read_text()
    try:
        data = json.loads(text)
    except json.JSONDecodeError:
        data = [json.loads(line) for line in text.splitlines() if line.strip()]
    if isinstance(data, dict):
        data = data.get("images", data.get("entries"))
    if not isinstance(data, list):
        raise ValueError(f"{path}: expected a list of image entries")
    entries = []
    for i, e in enumerate(data):
        for key in ("id", "path"):
            if key not in e:
                raise ValueError(f"{path}: entry {i} has no '{key}'")
        e = dict(e)
        e["queens"] = [dict(q) for q in (e.get("queens") or [])]
        entries.append(e)
    ids = [e["id"] for e in entries]
    if len(set(ids)) != len(ids):
        raise ValueError(f"{path}: duplicate image ids")
    return entries


def queen_length(q: dict) -> float:
    """Queen length in pixels from her axis-aligned box: the longer side.
    For a body about 3.3 times as long as wide this is within 8 percent of the
    true length at any rotation."""
    return float(max(q["width"], q["height"]))


def typical_queen_fractions(entries: list[dict]) -> tuple[dict[str, float], float | None]:
    """Median queen length as a fraction of the image's long side, per source
    dataset and overall. Used to size images that have no queen."""
    by_source: dict[str, list[float]] = {}
    for e in entries:
        long_side = max(e.get("width") or 0, e.get("height") or 0)
        if not long_side:
            continue
        for q in e["queens"]:
            by_source.setdefault(e.get("source", ""), []).append(queen_length(q) / long_side)
    per_source = {s: statistics.median(v) for s, v in by_source.items()}
    everything = [f for v in by_source.values() for f in v]
    return per_source, (statistics.median(everything) if everything else None)


# ---------------------------------------------------------------------------
# Geometry
# ---------------------------------------------------------------------------

def tile_starts(length: int, max_side: int = TILE_MAX_SIDE, overlap: float = TILE_OVERLAP) -> tuple[list[int], int]:
    """Start offsets and tile length along one axis: the fewest tiles of at
    most max_side that cover `length` with at least `overlap` between
    neighbours, evenly spaced."""
    if length <= max_side:
        return [0], length
    min_overlap = int(math.ceil(max_side * overlap))
    n = int(math.ceil((length - min_overlap) / (max_side - min_overlap)))
    n = max(n, 2)
    last = length - max_side
    return [round(i * last / (n - 1)) for i in range(n)], max_side


def tile_grid(width: int, height: int, max_side: int = TILE_MAX_SIDE, overlap: float = TILE_OVERLAP) -> list[tuple[int, int, int, int]]:
    """Tiles (x, y, w, h) covering the image, row by row."""
    xs, tw = tile_starts(width, max_side, overlap)
    ys, th = tile_starts(height, max_side, overlap)
    return [(x, y, tw, th) for y in ys for x in xs]


def clip_box(box: dict, tile: tuple[int, int, int, int]) -> tuple[dict | None, float]:
    """Move a box from image coordinates into tile coordinates, clipped to the
    tile. Returns (box or None, fraction of the box's area inside the tile)."""
    tx, ty, tw, th = tile
    x0 = max(box["x"], tx)
    y0 = max(box["y"], ty)
    x1 = min(box["x"] + box["width"], tx + tw)
    y1 = min(box["y"] + box["height"], ty + th)
    if x1 <= x0 or y1 <= y0:
        return None, 0.0
    area = box["width"] * box["height"]
    fraction = ((x1 - x0) * (y1 - y0)) / area if area > 0 else 0.0
    return {"x": round(x0 - tx, 1), "y": round(y0 - ty, 1),
            "width": round(x1 - x0, 1), "height": round(y1 - y0, 1)}, round(fraction, 3)


def rng_for(seed: int, *parts) -> np.random.Generator:
    """A random generator that depends only on the seed and the named parts,
    so one image's output does not change when others are added or removed."""
    digest = hashlib.sha256(("|".join([str(seed), *map(str, parts)])).encode()).digest()
    return np.random.default_rng(int.from_bytes(digest[:8], "big"))


# ---------------------------------------------------------------------------
# Degradations. Each takes and returns a float32 array, H x W x 3, 0 to 1.
# ---------------------------------------------------------------------------

def motion_blur(img: np.ndarray, length: int, angle_deg: float) -> np.ndarray:
    """Linear motion blur: the mean of `length` copies shifted along a line."""
    length = max(int(length), 1)
    if length == 1:
        return img
    dx, dy = math.cos(math.radians(angle_deg)), math.sin(math.radians(angle_deg))
    offsets = sorted({(round((i - (length - 1) / 2) * dx), round((i - (length - 1) / 2) * dy))
                      for i in range(length)})
    pad = length // 2 + 1
    padded = np.pad(img, ((pad, pad), (pad, pad), (0, 0)), mode="edge")
    h, w = img.shape[:2]
    out = np.zeros_like(img)
    for ox, oy in offsets:
        out += padded[pad + oy: pad + oy + h, pad + ox: pad + ox + w]
    return out / len(offsets)


def jpeg_round_trip(img: np.ndarray, quality: int) -> np.ndarray:
    buf = io.BytesIO()
    to_pil(img).save(buf, format="JPEG", quality=quality, subsampling=2)
    buf.seek(0)
    return to_array(Image.open(buf))


def glare(img: np.ndarray, centre: tuple[float, float], sigma: float, strength: float = GLARE_STRENGTH) -> np.ndarray:
    """A soft blown-out highlight: an elongated Gaussian blob added to the image."""
    h, w = img.shape[:2]
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    cx, cy = centre
    blob = np.exp(-(((xx - cx) / (1.6 * sigma)) ** 2 + ((yy - cy) / sigma) ** 2) / 2)
    return np.clip(img + strength * blob[..., None], 0, 1)


def veil_mesh(img: np.ndarray, pitch: float, offset: tuple[float, float], angle_deg: float) -> np.ndarray:
    """A bee-veil mesh a few centimetres in front of the lens: dark threads far
    out of focus, so a soft grid plus an overall loss of contrast."""
    h, w = img.shape[:2]
    pitch = max(float(pitch), 6.0)
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    a = math.radians(angle_deg)
    u = xx * math.cos(a) + yy * math.sin(a) + offset[0]
    v = -xx * math.sin(a) + yy * math.cos(a) + offset[1]
    thread = max(pitch * 0.14, 1.0)
    lines = ((u % pitch) < thread) | ((v % pitch) < thread)
    mask = Image.fromarray((lines * 255).astype(np.uint8))
    mask = mask.filter(ImageFilter.GaussianBlur(radius=pitch * 0.10))
    m = np.asarray(mask, dtype=np.float32) / 255.0
    # Normalise so the darkest part of a thread reaches MESH_OPACITY.
    peak = float(m.max()) or 1.0
    shade = 1.0 - MESH_OPACITY * (m / peak)
    out = img * shade[..., None]
    return out * (1 - MESH_HAZE) + 0.5 * MESH_HAZE


def to_array(im: Image.Image) -> np.ndarray:
    return np.asarray(im.convert("RGB"), dtype=np.float32) / 255.0


def to_pil(img: np.ndarray) -> Image.Image:
    return Image.fromarray(np.clip(img * 255.0 + 0.5, 0, 255).astype(np.uint8))


def parse_condition(name: str) -> list[str]:
    """ "clean" -> [], "mesh+blur" -> ["mesh", "blur"], "all" -> every degradation."""
    name = name.strip().lower()
    if name in ("clean", "none", ""):
        return []
    if name == "all":
        return list(DEGRADATIONS)
    parts = [p for p in name.split("+") if p]
    for p in parts:
        if p not in DEGRADATIONS:
            raise ValueError(f"unknown degradation '{p}'; choose from clean, all, {', '.join(DEGRADATIONS)} joined with +")
    return parts


def apply_degradations(img: np.ndarray, parts: list[str], rng: np.random.Generator, queen_px: float) -> tuple[np.ndarray, dict]:
    """Apply the named degradations in the order light meets them: mesh in
    front of the lens, glare, motion during the exposure, then compression."""
    h, w = img.shape[:2]
    detail: dict = {}
    scale = queen_px / QUEEN_PX_AT_REFERENCE["photo"]
    if "mesh" in parts:
        pitch = max(MESH_PITCH_QUEENS * queen_px, 6.0)
        offset = (float(rng.uniform(0, pitch)), float(rng.uniform(0, pitch)))
        angle = float(rng.uniform(-8, 8))
        img = veil_mesh(img, pitch, offset, angle)
        detail["mesh"] = {"pitch_px": round(pitch, 1), "angle_deg": round(angle, 1)}
    if "glare" in parts:
        centre = (float(rng.uniform(0.15, 0.85) * w), float(rng.uniform(0.15, 0.85) * h))
        sigma = GLARE_RADIUS_FRACTION * min(w, h)
        img = glare(img, centre, sigma)
        detail["glare"] = {"x": round(centre[0]), "y": round(centre[1]), "sigma_px": round(sigma)}
    if "blur" in parts:
        length = max(int(round(BLUR_LENGTH_AT_REFERENCE * scale)), 3)
        angle = float(rng.uniform(0, 180))
        img = motion_blur(img, length, angle)
        detail["blur"] = {"length_px": length, "angle_deg": round(angle, 1)}
    if "jpeg" in parts:
        img = jpeg_round_trip(img, JPEG_HARSH_QUALITY)
        detail["jpeg"] = {"quality": JPEG_HARSH_QUALITY}
    return img, detail


# ---------------------------------------------------------------------------
# One image
# ---------------------------------------------------------------------------

def resample(im: Image.Image, scale: float) -> Image.Image:
    w = max(int(round(im.width * scale)), 1)
    h = max(int(round(im.height * scale)), 1)
    if (w, h) == im.size:
        return im
    # Lanczos when shrinking (area-averaging like a real sensor), bicubic when enlarging.
    return im.resize((w, h), Image.LANCZOS if scale < 1 else Image.BICUBIC)


def choose_crop(width: int, height: int, queens: list[dict], rng: np.random.Generator, max_side: int) -> tuple[int, int, int, int]:
    """One window of at most max_side that holds the first queen whole, at a
    random place in the window; anywhere at random if there is no queen."""
    cw, ch = min(width, max_side), min(height, max_side)

    def pick(total: int, win: int, lo_box: float | None, hi_box: float | None) -> int:
        lo, hi = 0, total - win
        if lo_box is not None and hi_box - lo_box <= win:
            lo = max(lo, int(math.ceil(hi_box - win)))
            hi = min(hi, int(math.floor(lo_box)))
        if hi <= lo:
            return max(min(lo, total - win), 0)
        return int(rng.integers(lo, hi + 1))

    if queens:
        q = queens[0]
        x = pick(width, cw, q["x"], q["x"] + q["width"])
        y = pick(height, ch, q["y"], q["y"] + q["height"])
    else:
        x = pick(width, cw, None, None)
        y = pick(height, ch, None, None)
    return (x, y, cw, ch)


def degrade_entry(entry: dict, image_path: Path, *, mode: str, source: str, distances: list[float],
                  conditions: list[str], queen_px_at_ref: float, assumed_fraction: float | None,
                  max_side: int, overlap: float, max_upscale: float, seed: int,
                  images_dir: Path) -> tuple[dict, list[dict]]:
    """Degrade one manifest entry. Returns (labels by output id, skipped records)."""
    labels: dict[str, dict] = {}
    skipped: list[dict] = []
    with Image.open(image_path) as opened:
        original = opened.convert("RGB")
    # Trust the pixels over the manifest for size; rescale boxes if they disagree.
    mw, mh = entry.get("width") or original.width, entry.get("height") or original.height
    fx, fy = original.width / mw, original.height / mh
    queens = [{"x": q["x"] * fx, "y": q["y"] * fy, "width": q["width"] * fx, "height": q["height"] * fy,
               "marked": bool(q.get("marked", False))} for q in entry["queens"]]

    if queens:
        native_queen_px = max(queen_length(q) for q in queens[:1])
        size_basis = "queen_box"
    elif assumed_fraction:
        native_queen_px = assumed_fraction * max(original.width, original.height)
        size_basis = "assumed_from_dataset"
    else:
        return labels, [{"id": entry["id"], "reason": "no queen box and no dataset queen size to assume; pass --assumed-queen-fraction"}]
    if native_queen_px <= 0:
        return labels, [{"id": entry["id"], "reason": "queen box has no size"}]

    for distance in distances:
        target_px = queen_px_at_ref * REFERENCE_DISTANCE_CM / distance
        scale = target_px / native_queen_px
        dtag = f"d{distance:g}"
        if scale > max_upscale:
            skipped.append({"id": entry["id"], "distance_cm": distance,
                            "reason": f"would need enlarging {scale:.2f}x (queen is {native_queen_px:.0f} px, target {target_px:.0f}); limit is {max_upscale}x"})
            continue
        resized = resample(original, scale)
        sx, sy = resized.width / original.width, resized.height / original.height
        scaled_queens = [{"x": q["x"] * sx, "y": q["y"] * sy, "width": q["width"] * sx,
                          "height": q["height"] * sy, "marked": q["marked"]} for q in queens]

        if mode == "tiles":
            tiles = tile_grid(resized.width, resized.height, max_side, overlap)
        else:
            tiles = [choose_crop(resized.width, resized.height, scaled_queens,
                                 rng_for(seed, entry["id"], dtag, "crop"), max_side)]

        for ti, tile in enumerate(tiles):
            tx, ty, tw, th = tile
            base = to_array(resized.crop((tx, ty, tx + tw, ty + th)))
            tile_queens = []
            for q in scaled_queens:
                box, fraction = clip_box(q, tile)
                if box is not None:
                    tile_queens.append({**box, "marked": q["marked"], "visible_fraction": fraction})
            present = [q for q in tile_queens if q["visible_fraction"] >= VISIBLE_FRACTION_FOR_PRESENT]

            for cond in conditions:
                parts = parse_condition(cond)
                cname = "+".join(parts) if parts else "clean"
                out_id = f"{entry['id']}__{source}_{dtag}__{cname}__t{ti}"
                img, detail = apply_degradations(base.copy(), parts, rng_for(seed, entry["id"], dtag, cname, ti), target_px)
                rel = Path("images") / f"{out_id}.jpg"
                to_pil(img).save(images_dir.parent / rel, format="JPEG", quality=OUTPUT_JPEG_QUALITY, subsampling=0)
                labels[out_id] = {
                    "file": str(rel),
                    "width": tw,
                    "height": th,
                    "source_id": entry["id"],
                    "split": entry.get("split"),
                    "group": entry.get("group"),
                    "source": entry.get("source"),
                    "licence": entry.get("licence"),
                    "has_drones": entry.get("has_drones"),
                    "has_queen": bool(present),
                    "marked": any(q["marked"] for q in present),
                    "queens": tile_queens,
                    "condition": f"{source}/{distance:g}cm/{cname}",
                    "conditions": {
                        "camera": source,
                        "distance_cm": distance,
                        "degradations": parts,
                        "queen_px": round(target_px, 1),
                        "scale": round(scale, 4),
                        "upsampled": scale > 1.0,
                        "size_basis": size_basis,
                        "mode": mode,
                        "tile": {"index": ti, "of": len(tiles), "x": tx, "y": ty,
                                 "frame_width": resized.width, "frame_height": resized.height},
                        "parent_has_queen": bool(queens),
                        **detail,
                    },
                }
    return labels, skipped


# ---------------------------------------------------------------------------
# Selection and the command line
# ---------------------------------------------------------------------------

def unusable_reason(entry: dict, path: Path, target_px: list[float], assumed_fraction: float | None,
                    max_upscale: float) -> str | None:
    """Why an entry can produce no image at any requested distance, judged from
    the manifest alone, or None if it can. Lets --limit count usable images."""
    if not path.exists():
        return f"file not found: {path}"
    if entry["queens"]:
        native = queen_length(entry["queens"][0])
    elif assumed_fraction and entry.get("width") and entry.get("height"):
        native = assumed_fraction * max(entry["width"], entry["height"])
    else:
        return None  # decided when the image is opened
    if native <= 0:
        return "queen box has no size"
    if min(target_px) / native > max_upscale:
        return (f"would need enlarging {min(target_px) / native:.2f}x at every requested distance "
                f"(queen is {native:.0f} px); limit is {max_upscale}x")
    return None


def select_entries(entries: list[dict], split: str | None, limit: int | None, seed: int) -> list[dict]:
    """Filter by split, then take `limit` entries in a seeded order that keeps
    the split's share of queen and no-queen images."""
    if split and split != "all":
        entries = [e for e in entries if e.get("split") == split]
    entries = sorted(entries, key=lambda e: str(e["id"]))
    if limit is None or limit >= len(entries):
        return entries
    rng = rng_for(seed, "select")
    with_q = [e for e in entries if e["queens"]]
    without = [e for e in entries if not e["queens"]]
    for group in (with_q, without):
        order = rng.permutation(len(group))
        group[:] = [group[i] for i in order]
    n_without = min(len(without), int(round(limit * len(without) / len(entries))))
    n_with = min(len(with_q), limit - n_without)
    n_without = min(len(without), limit - n_with)
    chosen = with_q[:n_with] + without[:n_without]
    return sorted(chosen, key=lambda e: str(e["id"]))


def run(args: argparse.Namespace) -> dict:
    manifest_path = Path(args.manifest).resolve()
    entries = load_manifest(manifest_path)
    per_source, overall = typical_queen_fractions(entries)
    out_dir = Path(args.out).resolve()
    images_dir = out_dir / "images"
    images_dir.mkdir(parents=True, exist_ok=True)
    queen_px_at_ref = args.queen_px if args.queen_px else QUEEN_PX_AT_REFERENCE[args.camera]
    distances = [float(d) for d in str(args.distances).split(",") if d.strip()]
    conditions = [c for c in str(args.conditions).split(",") if c.strip()]
    for c in conditions:
        parse_condition(c)
    image_root = Path(args.image_root).resolve() if args.image_root else manifest_path.parent
    targets = [queen_px_at_ref * REFERENCE_DISTANCE_CM / d for d in distances]

    def path_of(entry: dict) -> Path:
        path = Path(entry["path"])
        return path if path.is_absolute() else image_root / path

    def assumed_for(entry: dict) -> float | None:
        return args.assumed_queen_fraction or per_source.get(entry.get("source", "")) or overall

    # Set aside entries that cannot be used at any requested distance, so that
    # --limit N means N usable source images.
    in_split = select_entries(entries, args.split, None, args.seed)
    skipped: list[dict] = []
    usable = []
    for entry in in_split:
        reason = unusable_reason(entry, path_of(entry), targets, assumed_for(entry), args.max_upscale)
        if reason:
            skipped.append({"id": entry["id"], "reason": reason})
        else:
            usable.append(entry)
    selected = select_entries(usable, None, args.limit, args.seed)

    labels: dict[str, dict] = {}
    for entry in selected:
        path = path_of(entry)
        assumed = assumed_for(entry)
        got, skip = degrade_entry(
            entry, path, mode=args.mode, source=args.camera, distances=distances, conditions=conditions,
            queen_px_at_ref=queen_px_at_ref, assumed_fraction=assumed, max_side=args.max_side,
            overlap=args.overlap, max_upscale=args.max_upscale, seed=args.seed, images_dir=images_dir)
        labels.update(got)
        skipped.extend(skip)

    result = {
        "meta": {
            "manifest": str(manifest_path),
            "split": args.split,
            "limit": args.limit,
            "seed": args.seed,
            "camera": args.camera,
            "queen_px_at_40cm": queen_px_at_ref,
            "distances_cm": distances,
            "conditions": conditions,
            "mode": args.mode,
            "max_side": args.max_side,
            "overlap": args.overlap,
            "max_upscale": args.max_upscale,
            "source_images_in_split": len(in_split),
            "source_images_usable": len(usable),
            "source_images_selected": len(selected),
            "source_images_used": len({v["source_id"] for v in labels.values()}),
            "images_written": len(labels),
            "with_queen": sum(1 for v in labels.values() if v["has_queen"]),
            "without_queen": sum(1 for v in labels.values() if not v["has_queen"]),
        },
        "images": dict(sorted(labels.items())),
        "skipped": skipped,
    }
    (out_dir / "labels.json").write_text(json.dumps(result, indent=1, sort_keys=True) + "\n")
    return result


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--manifest", default=str(Path(__file__).parent / "data" / "manifest.json"),
                   help="manifest of labelled photos (default: data/manifest.json)")
    p.add_argument("--image-root", help="folder that relative image paths are under (default: the manifest's folder)")
    p.add_argument("--out", required=True, help="output folder; gets images/ and labels.json")
    p.add_argument("--split", default="all", help="only entries with this split, e.g. iterate or holdout (default: all)")
    p.add_argument("--limit", type=int, help="use at most this many source images, chosen by the seed")
    p.add_argument("--camera", choices=sorted(QUEEN_PX_AT_REFERENCE), default="photo",
                   help="photo: queen about 85 px at 40 cm. stream: about 27 px (default: photo)")
    p.add_argument("--queen-px", type=float, help="queen length in px at 40 cm, replacing the estimate (phase 0 measurement)")
    p.add_argument("--distances", default="40", help="comma-separated distances in cm (default: 40; the spec's set is 25,40,55)")
    p.add_argument("--conditions", default="clean",
                   help="comma-separated conditions; each is clean, all, or blur/jpeg/glare/mesh joined with + (default: clean)")
    p.add_argument("--mode", choices=("crop", "tiles"), default="crop",
                   help="crop: one tile-sized window per image, holding the queen if there is one. "
                        "tiles: every overlapping tile, as the app's Tiler would cut it (default: crop)")
    p.add_argument("--max-side", type=int, default=TILE_MAX_SIDE, help="largest tile side in px (default: 1792)")
    p.add_argument("--overlap", type=float, default=TILE_OVERLAP, help="tile overlap in tiles mode (default: 0.15)")
    p.add_argument("--max-upscale", type=float, default=1.5,
                   help="skip an image at a distance if it would need enlarging more than this (default: 1.5)")
    p.add_argument("--assumed-queen-fraction", type=float,
                   help="for images with no queen: assumed queen length as a fraction of the long side "
                        "(default: the median over the same source dataset's queen boxes)")
    p.add_argument("--seed", type=int, default=0)
    return p


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    result = run(args)
    m = result["meta"]
    print(f"wrote {m['images_written']} images ({m['with_queen']} with a queen, {m['without_queen']} without) "
          f"from {m['source_images_used']} source images "
          f"({m['source_images_usable']} of {m['source_images_in_split']} in the split are usable at these distances)")
    print(f"labels: {Path(args.out).resolve() / 'labels.json'}")
    if result["skipped"]:
        print(f"skipped {len(result['skipped'])}:", file=sys.stderr)
        for s in result["skipped"][:20]:
            print(f"  {s['id']}: {s['reason']}", file=sys.stderr)
    return 0 if m["images_written"] else 1


if __name__ == "__main__":
    sys.exit(main())
