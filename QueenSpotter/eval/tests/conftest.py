"""Synthetic bee-frame photos: a textured comb-coloured background, small dark
"workers", and one longer "queen" whose box is known exactly."""

import json
from pathlib import Path

import numpy as np
import pytest
from PIL import Image, ImageDraw


def make_photo(path: Path, width: int, height: int, queen: tuple[int, int, int, int] | None, seed: int, marked=False):
    rng = np.random.default_rng(seed)
    base = np.array([170, 120, 40], dtype=np.float32) + rng.normal(0, 18, (height, width, 3))
    im = Image.fromarray(np.clip(base, 0, 255).astype(np.uint8))
    draw = ImageDraw.Draw(im)
    for _ in range(150):
        x, y = int(rng.integers(0, width - 80)), int(rng.integers(0, height - 40))
        draw.ellipse((x, y, x + 70, y + 26), fill=(40, 28, 12))
    if queen:
        x, y, w, h = queen
        draw.ellipse((x, y, x + w, y + h), fill=(25, 15, 5))
        if marked:
            draw.ellipse((x + w // 3, y + h // 4, x + w // 3 + h // 2, y + h // 4 + h // 2), fill=(255, 255, 0))
    im.save(path, quality=95)


@pytest.fixture(scope="session")
def dataset(tmp_path_factory):
    """Ten source photos: seven with a queen (two marked), three without,
    in two source datasets and two splits."""
    root = tmp_path_factory.mktemp("data")
    (root / "img").mkdir()
    entries = []
    for i in range(10):
        has_queen = i < 7
        width, height = (2400, 1800) if i % 2 == 0 else (1800, 2400)
        queen = (300 + 150 * i, 400 + 100 * i, 300, 100) if has_queen else None
        marked = i in (0, 1)
        path = root / "img" / f"photo{i}.jpg"
        make_photo(path, width, height, queen, seed=i, marked=marked)
        entries.append({
            "id": f"photo{i}", "path": f"img/photo{i}.jpg", "width": width, "height": height,
            "queens": [{"x": queen[0], "y": queen[1], "width": queen[2], "height": queen[3], "marked": marked}] if queen else [],
            "has_drones": i % 3 == 0, "source": "setA" if i % 2 == 0 else "setB",
            "licence": "CC0-1.0", "split": "iterate" if i % 5 < 3 else "holdout",
        })
    manifest = root / "manifest.json"
    manifest.write_text(json.dumps(entries))
    return {"root": root, "manifest": manifest, "entries": entries}
