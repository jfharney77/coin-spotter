import io
import json
import sys
from pathlib import Path

import pytest
from PIL import Image

import degrade
import run_eval
import score

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
import split_by_group  # noqa: E402


@pytest.fixture(scope="module")
def tiles(dataset, tmp_path_factory):
    out = tmp_path_factory.mktemp("tiles")
    assert degrade.main(["--manifest", str(dataset["manifest"]), "--out", str(out), "--seed", "1"]) == 0
    return out


def run(tiles, tmp_path, *extra, client=None):
    args = run_eval.build_parser().parse_args(
        ["--labels", str(tiles / "labels.json"), "--out", str(tmp_path / "pred.json"), "--dry-run", *extra])
    return run_eval.run(args, client=client)


# --- Pass 2 crops, as the app makes them ---

def test_a_bee_in_the_corner_stays_at_the_centre_of_both_crops():
    tile = Image.new("RGB", (800, 600), (200, 150, 40))
    tile.paste((255, 0, 0), (10, 20, 30, 40))  # centre 20, 30
    for jpeg, side in zip(run_eval.verify_crops(tile, {"x": 10, "y": 20, "width": 20, "height": 20}), (448, 1024)):
        with Image.open(io.BytesIO(jpeg)) as im:
            assert im.size == (side, side)
            r, g, b = im.getpixel((side // 2, side // 2))
            assert r > 200 and g < 60 and b < 60
            assert all(abs(v - run_eval.CROP_PADDING_GREY) < 6 for v in im.getpixel((2, 2)))


def test_a_centre_outside_the_image_still_gives_crops():
    tile = Image.new("RGB", (300, 300), (200, 150, 40))
    for x in (-500, 5000):
        close, context = run_eval.verify_crops(tile, {"x": x, "y": x, "width": 10, "height": 10})
        assert close and context


# --- Choosing images ---

def test_split_sample_and_limit():
    labels = {f"i{n:02}": {"split": "iterate" if n < 12 else "holdout"} for n in range(20)}
    pick = lambda **k: run_eval.select_ids(labels, **{"split": None, "sample": None, "limit": None, "seed": 0, **k})  # noqa: E731
    assert len(pick()) == 20 and len(pick(split="holdout")) == 8 and pick(limit=3) == ["i00", "i01", "i02"]
    chosen = pick(sample=5)
    assert chosen == pick(sample=5) and chosen == sorted(chosen) and len(set(chosen)) == 5
    assert any(pick(sample=5, seed=s) != chosen for s in range(1, 5))
    assert len(pick(sample=500)) == 20
    with pytest.raises(SystemExit):
        run_eval.select_ids({"a": {}}, split="holdout", sample=None, limit=None, seed=0)


def test_estimate_only_sends_and_writes_nothing(tiles, tmp_path, monkeypatch, capsys):
    monkeypatch.setattr(run_eval, "make_real_client", lambda *a: pytest.fail("must not build a client"))
    argv = ["--labels", str(tiles / "labels.json"), "--out", str(tmp_path / "pred.json"), "--estimate-only"]
    assert run_eval.main(argv) == 0
    assert "Nothing was sent" in capsys.readouterr().out
    assert not (tmp_path / "pred.json").exists()


# --- What a run leaves behind ---

def test_answers_are_saved_while_the_run_goes_on(tiles, tmp_path, monkeypatch):
    monkeypatch.setattr(run_eval, "CHECKPOINT_EVERY", 2)
    saved = []
    real = run_eval.write_json
    monkeypatch.setattr(run_eval, "write_json", lambda path, data: (saved.append(json.loads(json.dumps(data))), real(path, data)))
    run(tiles, tmp_path, "--limit", "5")
    counts = [len(next(iter(s["variants"].values()))) for s in saved]
    assert counts == [2, 4, 5]
    assert saved[0]["run"]["unfinished"] and saved[0]["run"]["prompts"] and "unfinished" not in saved[-1]["run"]
    assert not list(tmp_path.glob("*.part"))


def test_a_key_that_fails_stops_the_run(tiles, tmp_path):
    class AuthenticationError(Exception):
        pass

    labels = json.loads((tiles / "labels.json").read_text())["images"]
    client = run_eval.FakeClient(labels, tiles)
    calls = []

    def refuse(**kwargs):
        calls.append(1)
        raise AuthenticationError("no")

    client.messages.create = client.beta.messages.create = refuse
    with pytest.raises(AuthenticationError):
        run(tiles, tmp_path, "--concurrency", "1", client=client)
    assert len(calls) < len(labels)


def test_the_summary_names_the_wording_and_the_spread(tiles, tmp_path):
    info = run(tiles, tmp_path, "--report-dir", str(tmp_path / "report"))["run"]
    assert info["prompts"]["placeholder"] == run_eval.prompt_hash("", run_eval.PLACEHOLDER_PASS1["user"])
    assert info["prompts"]["placeholder"] != info["pass2_prompt"]
    assert len(info["app_prompt_version"]) == 8 and info["finished_at"].endswith("+00:00")
    (v,) = info["variants"].values()
    assert 0 <= v["seconds_median"] <= v["seconds_p90"]
    ids = list(next(iter(json.loads((tmp_path / "pred.json").read_text())["variants"].values())))
    assert ids == sorted(ids)


def test_quantiles_and_hash():
    assert run_eval.quantiles([]) == (None, None)
    assert run_eval.quantiles(list(range(10, 0, -1))) == (5.5, 9)
    assert run_eval.prompt_hash() == "811c9dc5" and run_eval.prompt_hash("a") == "e40c292c"  # published FNV-1a values


# --- Scoring paint the way the app does ---

@pytest.mark.parametrize("label, level", [
    ("queen", "positive"), ("cannot_tell", "positive"), ("worker", "uncertain"), ("drone", "uncertain"), ("not_a_bee", "none")])
def test_a_visible_mark(label, level):
    candidate = {"kind": "unsure", "confidence": "medium",
                 "verify": {"label": label, "confidence": "low", "mark_visible": True}}
    assert score.call_level(candidate, "final") == level


# --- Splits by source ---

def test_leaks_are_named():
    labels = {"a": {"group": "clip1", "split": "iterate"}, "b": {"group": "clip1", "split": "holdout"},
              "c": {"group": "clip2", "split": "iterate"}, "d": {"split": "holdout"}}
    (warning,) = score.leaks(labels)
    assert "clip1" in warning and "clip2" not in warning
    del labels["b"]
    assert score.leaks(labels) == []


def test_split_by_group_keeps_sources_whole_and_shares_close():
    entries = []
    for g in range(40):
        for n in range(1 + g % 7):
            queens = [] if g % 4 == 0 else [{"marked": g % 4 == 1}]
            entries.append({"id": f"g{g}-{n}", "group": f"g{g}", "queens": queens, "split": "iterate"})
    result = split_by_group.split(entries, seed=3)
    assert [e["id"] for e in result] == [e["id"] for e in entries]
    assert score.leaks({e["id"]: e for e in result}) == []
    assert result == split_by_group.split(entries, seed=3)
    for kind in ("marked", "unmarked", "no queen"):
        mine = [e for e in result if split_by_group.kind(e) == kind]
        assert 0.45 < sum(e["split"] == "iterate" for e in mine) / len(mine) < 0.75, kind
    assert all(e["split"] == "iterate" for e in entries), "the input is not changed"


def test_split_by_group_thins_and_refuses_to_overwrite(tmp_path):
    entries = [{"id": f"c{n}", "group": "clip", "queens": []} for n in range(30)] + [{"id": "solo", "queens": []}]
    manifest = tmp_path / "m.json"
    manifest.write_text(json.dumps(entries))
    out = tmp_path / "out.json"
    assert split_by_group.main(["--manifest", str(manifest), "--out", str(out), "--max-per-group", "6"]) == 0
    kept = [e["id"] for e in json.loads(out.read_text())]
    assert len(kept) == 7 and "c0" in kept and "c29" in kept and "solo" in kept
    with pytest.raises(SystemExit):
        split_by_group.main(["--manifest", str(manifest), "--out", str(manifest)])
