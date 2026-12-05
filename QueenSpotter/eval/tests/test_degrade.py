import hashlib
import json
from pathlib import Path

import numpy as np
import pytest
from PIL import Image

import degrade


def run(dataset, out, *extra):
    args = degrade.build_parser().parse_args(["--manifest", str(dataset["manifest"]), "--out", str(out), *extra])
    return degrade.run(args)


def digest(folder: Path) -> dict:
    return {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(folder.rglob("*")) if p.is_file()}


def test_queen_lands_at_target_length_and_box_tracks_her(dataset, tmp_path):
    result = run(dataset, tmp_path / "o", "--distances", "25,40,55")
    assert not result["skipped"]
    assert len(result["images"]) == 30
    for out_id, label in result["images"].items():
        im = Image.open(tmp_path / "o" / label["file"])
        assert im.size == (label["width"], label["height"])
        assert max(im.size) <= 1792
        d = label["conditions"]["distance_cm"]
        want = 85 * 40 / d
        assert label["conditions"]["queen_px"] == pytest.approx(want, abs=0.1)
        if not label["conditions"]["parent_has_queen"]:
            assert label["queens"] == [] and label["has_queen"] is False
            continue
        (q,) = label["queens"]
        assert q["visible_fraction"] == 1.0 and label["has_queen"]
        assert max(q["width"], q["height"]) == pytest.approx(want, rel=0.03)
        # The synthetic queen is the darkest thing in the photo: the box really is on her.
        arr = np.asarray(im.convert("L"), dtype=np.float32)
        x, y, w, h = (int(round(q[k])) for k in ("x", "y", "width", "height"))
        inside = arr[y + h // 3: y + 2 * h // 3, x + (13 * w) // 20: x + (17 * w) // 20].mean()  # clear of the paint dot
        assert inside < 60, out_id
    # 136 px at 25 cm, 85 at 40, 62 at 55.
    assert {round(v["conditions"]["queen_px"]) for v in result["images"].values()} == {136, 85, 62}


def test_no_queen_images_use_the_dataset_typical_queen_size(dataset, tmp_path):
    result = run(dataset, tmp_path / "o")
    # Every source queen is 300 px in a 2400 px photo, so no-queen photos scale by the same 85/300.
    scales = {v["source_id"]: v["conditions"]["scale"] for v in result["images"].values()}
    assert scales["photo8"] == pytest.approx(85 / 300, abs=1e-3)
    assert result["images"]["photo8__photo_d40__clean__t0"]["conditions"]["size_basis"] == "assumed_from_dataset"


def test_same_seed_same_bytes_and_other_seed_differs(dataset, tmp_path):
    extra = ["--conditions", "clean,all", "--distances", "25", "--limit", "4"]
    run(dataset, tmp_path / "a", *extra, "--seed", "7")
    run(dataset, tmp_path / "b", *extra, "--seed", "7")
    run(dataset, tmp_path / "c", *extra, "--seed", "8")
    a, b, c = digest(tmp_path / "a"), digest(tmp_path / "b"), digest(tmp_path / "c")
    assert a == b
    assert a != c


def test_split_and_limit(dataset, tmp_path):
    result = run(dataset, tmp_path / "o", "--split", "iterate", "--limit", "4")
    used = {v["source_id"] for v in result["images"].values()}
    assert len(used) == 4
    assert all(v["split"] == "iterate" for v in result["images"].values())
    # The iterate split has 4 queen and 2 no-queen photos; four chosen keeps roughly that share.
    assert sum(1 for v in result["images"].values() if v["has_queen"]) == 3


def test_tiles_mode_covers_the_frame_and_keeps_the_queen(dataset, tmp_path):
    # At 20 cm the 2400 px photo becomes 1360 px; force small tiles to exercise the grid.
    result = run(dataset, tmp_path / "o", "--mode", "tiles", "--max-side", "512", "--limit", "2")
    by_source: dict[str, list] = {}
    for label in result["images"].values():
        by_source.setdefault(label["source_id"], []).append(label)
    for source_id, tiles in by_source.items():
        t0 = tiles[0]["conditions"]["tile"]
        covered = np.zeros((t0["frame_height"], t0["frame_width"]), dtype=bool)
        for label in tiles:
            t = label["conditions"]["tile"]
            assert label["width"] <= 512 and label["height"] <= 512
            covered[t["y"]: t["y"] + label["height"], t["x"]: t["x"] + label["width"]] = True
        assert covered.all()
        if tiles[0]["conditions"]["parent_has_queen"]:
            assert any(l["has_queen"] for l in tiles)
            # A tile that only clips her is marked partial, not present.
            for l in tiles:
                for q in l["queens"]:
                    assert (q["visible_fraction"] >= 0.5) == l["has_queen"] or len(l["queens"]) > 1


def test_tile_grid_matches_the_spec_example():
    tiles = degrade.tile_grid(3024, 4032)
    assert len(tiles) == 6
    assert all(w <= 1792 and h <= 1792 for _, _, w, h in tiles)
    xs = sorted({t[0] for t in tiles})
    assert xs[0] == 0 and xs[-1] + 1792 == 3024
    assert xs[0] + 1792 - xs[1] >= 0.15 * 1792


@pytest.mark.parametrize("name", ["blur", "jpeg", "glare", "mesh", "mesh+blur+jpeg"])
def test_each_degradation_changes_the_picture(dataset, tmp_path, name):
    result = run(dataset, tmp_path / "o", "--conditions", f"clean,{name}", "--limit", "1")
    clean, bad = sorted(result["images"].values(), key=lambda v: v["conditions"]["degradations"] != [])
    a = np.asarray(Image.open(tmp_path / "o" / clean["file"]), dtype=np.float32)
    b = np.asarray(Image.open(tmp_path / "o" / bad["file"]), dtype=np.float32)
    assert a.shape == b.shape
    assert np.abs(a - b).mean() > 0.5
    assert clean["queens"] == bad["queens"]
    assert bad["condition"].endswith("/" + name)


def test_blur_lowers_sharpness_and_glare_raises_brightness():
    rng = np.random.default_rng(0)
    img = rng.random((200, 200, 3)).astype(np.float32)
    blurred = degrade.motion_blur(img, 9, 30)
    assert np.var(np.diff(blurred, axis=1)) < 0.5 * np.var(np.diff(img, axis=1))
    assert degrade.glare(img * 0.3, (100, 100), 40).mean() > (img * 0.3).mean() + 0.05
    meshed = degrade.veil_mesh(np.full((200, 200, 3), 0.8, dtype=np.float32), 24, (0, 0), 0)
    assert meshed.min() < 0.6 and meshed.max() < 0.8


def test_images_needing_too_much_enlargement_are_skipped_and_listed(dataset, tmp_path):
    result = run(dataset, tmp_path / "o", "--queen-px", "600", "--limit", "2")
    assert not result["images"]
    assert len(result["skipped"]) == 10 and "enlarging" in result["skipped"][0]["reason"]


def test_limit_counts_usable_images_only(dataset, tmp_path):
    # Shrink three queens' boxes so those photos would need enlarging: --limit 4 still yields 4 with a queen.
    entries = json.loads(dataset["manifest"].read_text())
    for e in entries:
        e["path"] = str(dataset["root"] / e["path"])
    for e in entries[:3]:
        e["queens"][0].update(width=30, height=10)
    entries = [e for e in entries if e["queens"]]
    manifest = tmp_path / "m.json"
    manifest.write_text(json.dumps(entries))
    args = degrade.build_parser().parse_args(["--manifest", str(manifest), "--out", str(tmp_path / "o"), "--limit", "4"])
    result = degrade.run(args)
    assert result["meta"]["images_written"] == 4 and result["meta"]["source_images_usable"] == 4
    assert {s["id"] for s in result["skipped"]} == {"photo0", "photo1", "photo2"}


def test_a_distance_that_needs_too_much_enlargement_is_skipped_alone(dataset, tmp_path):
    # Queens are 300 px: 250 px at 40 cm is fine, 400 px at 25 cm is 1.33x (allowed), 1000 px at 10 cm is not.
    result = run(dataset, tmp_path / "o", "--queen-px", "250", "--distances", "10,40", "--limit", "2")
    assert len(result["images"]) == 2
    assert all(v["conditions"]["distance_cm"] == 40 for v in result["images"].values())
    assert len(result["skipped"]) == 2 and all(s["distance_cm"] == 10 for s in result["skipped"])


def test_stream_camera_uses_27_px(dataset, tmp_path):
    result = run(dataset, tmp_path / "o", "--camera", "stream", "--limit", "2")
    for label in result["images"].values():
        assert label["conditions"]["queen_px"] == 27
        assert label["condition"].startswith("stream/40cm/")


def test_manifest_accepts_json_lines_and_wrapped_object(dataset, tmp_path):
    lines = tmp_path / "m.jsonl"
    lines.write_text("\n".join(json.dumps(e) for e in dataset["entries"]))
    wrapped = tmp_path / "m.json"
    wrapped.write_text(json.dumps({"images": dataset["entries"]}))
    assert len(degrade.load_manifest(lines)) == len(degrade.load_manifest(wrapped)) == 10


def test_command_line_end_to_end(dataset, tmp_path, capsys):
    code = degrade.main(["--manifest", str(dataset["manifest"]), "--out", str(tmp_path / "o"),
                         "--split", "iterate", "--limit", "3"])
    assert code == 0
    assert "wrote 3 images" in capsys.readouterr().out
    labels = json.loads((tmp_path / "o" / "labels.json").read_text())
    assert labels["meta"]["images_written"] == 3 and len(list((tmp_path / "o" / "images").glob("*.jpg"))) == 3
