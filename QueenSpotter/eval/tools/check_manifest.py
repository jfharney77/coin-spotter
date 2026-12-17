"""Check the labelled photos before paying to measure anything on them.

Finds: files that are missing or not the size the manifest says, boxes outside
the picture or with no area, repeated ids, and pictures that are nearly the same
on both sides of the split. The last is what a leak looks like when the manifest
does not know two files came from one photo (a resized or re-saved copy).

    python tools/check_manifest.py --manifest data/manifest.json

Exits with 1 when something is wrong.
"""

from __future__ import annotations

import argparse
import json
import sys
from collections import Counter
from pathlib import Path

import numpy as np
from PIL import Image

HASH_SIDE = 16
# Of 256 bits. Unrelated photos differ in about half of them.
NEARLY_THE_SAME = 16


def fingerprint(im: Image.Image) -> np.ndarray:
    """Whether each pixel of a tiny copy is brighter than its right neighbour:
    survives resizing and recompression, differs between photos."""
    small = np.asarray(im.convert("L").resize((HASH_SIDE + 1, HASH_SIDE), Image.BILINEAR), dtype=np.int16)
    return (small[:, 1:] > small[:, :-1]).ravel()


def check(entries: list[dict], root: Path) -> list[str]:
    problems = [f"{image_id}: id used {n} times" for image_id, n in Counter(e["id"] for e in entries).items() if n > 1]
    prints = []
    for e in entries:
        path = root / e["path"]
        if not path.exists():
            problems.append(f"{e['id']}: no file at {e['path']}")
            continue
        with Image.open(path) as im:
            size = im.size
            prints.append((e, fingerprint(im)))
        if size != (e["width"], e["height"]):
            problems.append(f"{e['id']}: the file is {size[0]} x {size[1]}, the manifest says {e['width']} x {e['height']}")
        for q in e.get("queens") or []:
            if q["width"] <= 0 or q["height"] <= 0:
                problems.append(f"{e['id']}: a queen's box has no area")
            elif q["x"] < -1 or q["y"] < -1 or q["x"] + q["width"] > size[0] + 1 or q["y"] + q["height"] > size[1] + 1:
                problems.append(f"{e['id']}: a queen's box runs outside the picture")
    if prints:
        bits = np.stack([p for _, p in prints])
        for i, (e, mine) in enumerate(prints):
            for j in np.flatnonzero((bits[i + 1:] != mine).sum(axis=1) <= NEARLY_THE_SAME) + i + 1:
                other = prints[j][0]
                if e.get("split") != other.get("split"):
                    problems.append(f"{e['id']} ({e.get('split')}) and {other['id']} ({other.get('split')}) are nearly the same picture")
    return problems


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--manifest", required=True)
    p.add_argument("--most", type=int, default=40, help="most problems to list (default: 40)")
    args = p.parse_args(argv)
    path = Path(args.manifest)
    entries = json.loads(path.read_text())
    problems = check(entries, path.resolve().parent)
    for line in problems[: args.most]:
        print(line)
    print(f"{len(entries)} images, {len(problems)} problem(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
