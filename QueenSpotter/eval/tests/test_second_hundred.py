import csv
import json
import sys
from pathlib import Path

import pytest
from PIL import Image

import degrade
import run_eval
import score

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
import check_manifest  # noqa: E402
import compare_runs  # noqa: E402
import contact_sheet  # noqa: E402

Q = {"x": 100, "y": 100, "width": 80, "height": 30, "marked": False, "visible_fraction": 1.0}


def label(queens=(Q,), **extra):
    return {"queens": list(queens), "condition": "c", "width": 900, "height": 900, **extra}


def cand(x=100, y=100, verify=None, kind="queen", confidence="high"):
    c = {"x": x, "y": y, "width": 80, "height": 30, "kind": kind, "confidence": confidence, "reason": ""}
    return {**c, "verify": verify} if verify else c


def looked(label="queen", confidence="high", mark=False):
    return {"label": label, "confidence": confidence, "mark_visible": mark}


def preds(*candidates):
    return {"view": "bees_on_comb", "candidates": list(candidates)}


def summary(labels, predictions, stage="pass1"):
    return score.score(labels, {"v": predictions}, stage=stage)["variants"]["v"]["conditions"]["all"]["centre"]


# --- What the scorer measures ---

def test_precision_counts_calls():
    s = summary({"a": label(), "b": label(queens=())}, {"a": preds(cand(), cand(600, 600)), "b": preds(cand())})
    assert s["recall"] == 1 and s["precision"] == pytest.approx(1 / 3, abs=1e-3)


def test_the_ninth_of_the_picture_named():
    # The centre of the box is in the label's box but over the line between two ninths.
    queen = {**Q, "x": 250}                       # centre 290: left
    s = summary({"a": label((queen,)), "b": label()}, {"a": preds(cand(285)), "b": preds(cand())})
    assert s["recall"] == 1 and s["right_cell"] == 0.5


def test_recall_by_size_and_by_source():
    small = {**Q, "width": 30, "height": 20}
    labels = {f"clip{n}": label(group="clip") for n in range(9)} | {"solo": label((small,), group="solo")}
    s = summary(labels, {i: preds(cand()) if i != "solo" else preds() for i in labels})
    assert s["recall"] == 0.9 and s["recall_per_source"] == 0.5 and s["sources_with_queen"] == 2
    assert {k: v["n"] for k, v in s["recall_by_size"].items()} == {"0 to 40 px": 1, "80 to 120 px": 9}


def test_spoken_stage_follows_the_two_queens_rule():
    two = [cand(verify=looked()), cand(600, 600, looked(confidence="medium"))]
    assert score.levels(two, "final") == ["positive", "uncertain"]
    assert score.levels(two, "spoken") == ["uncertain", "uncertain"]
    # A weak second claim does not count, and a paint mark is exempt.
    assert score.levels([two[0], cand(verify=looked("worker"))], "spoken")[0] == "positive"
    assert score.levels([cand(verify=looked(mark=True)), two[1]], "spoken")[0] == "positive"


def test_calibration_shows_whether_the_confidence_words_mean_anything():
    table = score.calibration(
        {"a": label(), "b": label(queens=())},
        {"a": preds(cand(), cand(600, 600), cand(kind="drone")), "b": preds(cand(confidence="low")), "x": preds(cand())})
    assert list(table) == ["queen, high", "queen, low", "drone, high"]
    assert table["queen, high"]["boxes"] == 2 and table["queen, high"]["on_queen"] == 0.5
    assert table["queen, low"]["on_queen"] == 0


def test_weakest_conditions():
    labels = {n: {**label(), "condition": n} for n in ("clean", "mesh", "glare", "blur")}
    report = score.score(labels, {"v": {n: preds(cand()) if n == "clean" else preds() for n in labels}})
    assert [n for n, _ in score.weakest(report["variants"]["v"]["conditions"])] == ["blur", "glare", "mesh"]
    assert "Weakest conditions: blur (0%)" in score.to_markdown(report)


def test_csv_wrong_ids_and_the_bar(tmp_path, capsys):
    (tmp_path / "labels.json").write_text(json.dumps({"images": {"a": label(), "b": label(), "c": label(queens=())}}))
    (tmp_path / "p.json").write_text(json.dumps({"a": preds(cand()), "b": preds(), "c": {"error": "refused", "candidates": []}}))
    argv = ["--labels", str(tmp_path / "labels.json"), "--predictions", str(tmp_path / "p.json"), "--quiet"]
    assert score.main([*argv, "--csv", str(tmp_path / "o.csv"), "--wrong-ids", str(tmp_path / "wrong.txt")]) == 0
    rows = list(csv.DictReader((tmp_path / "o.csv").open()))
    assert [r["hit"] for r in rows] == ["True", "False", ""] and rows[2]["error"] == "refused"
    assert (tmp_path / "wrong.txt").read_text() == "b\nc\n"
    assert score.main([*argv, "--min-recall", "0.5"]) == 0
    assert score.main([*argv, "--min-recall", "0.6"]) == 3
    assert score.main([*argv, "--max-false-alarms", "0.1"]) == 3, "no queenless image was scored"
    assert "below the bar" in capsys.readouterr().err


# --- The run ---

@pytest.fixture(scope="module")
def tiles(dataset, tmp_path_factory):
    out = tmp_path_factory.mktemp("tiles2")
    assert degrade.main(["--manifest", str(dataset["manifest"]), "--out", str(out), "--seed", "1"]) == 0
    return out


def argv(tiles, tmp_path, *extra):
    return ["--labels", str(tiles / "labels.json"), "--out", str(tmp_path / "pred.json"), "--dry-run", *extra]


def test_drones_go_last_to_the_second_look():
    p = preds(*[cand(kind="drone") for _ in range(4)], cand(confidence="medium"), cand(kind="unsure", confidence="low"))
    assert run_eval.candidates_to_verify(p) == [4, 0, 1, 2]


def test_ids_file(tiles, tmp_path):
    some = sorted(score.load_labels(tiles / "labels.json"))[2:5]
    (tmp_path / "ids.txt").write_text("# wrong last time\n\n" + "\n".join(some))
    assert run_eval.main(argv(tiles, tmp_path, "--ids-file", str(tmp_path / "ids.txt"))) == 0
    (done,) = json.loads((tmp_path / "pred.json").read_text())["variants"].values()
    assert list(done) == some
    (tmp_path / "ids.txt").write_text("nobody")
    with pytest.raises(SystemExit, match="nobody"):
        run_eval.main(argv(tiles, tmp_path, "--ids-file", str(tmp_path / "ids.txt")))


def test_resume_refuses_to_mix_two_prompts(tiles, tmp_path):
    prompt = tmp_path / "p.txt"
    prompt.write_text("Find her.")
    go = lambda *extra: run_eval.main(argv(tiles, tmp_path, "--pass1-prompt", f"mine={prompt}", "--resume", *extra))  # noqa: E731
    assert go("--limit", "2") == 0
    assert go("--limit", "3") == 0
    prompt.write_text("Find her, please.")
    with pytest.raises(SystemExit, match="'mine' has changed"):
        go("--limit", "4")


def test_report_has_the_spoken_scores(tiles, tmp_path):
    assert run_eval.main(argv(tiles, tmp_path, "--report-dir", str(tmp_path / "r"))) == 0
    (text,) = [p.read_text() for p in (tmp_path / "r").glob("*.md")]
    assert "## As spoken" in text and "When it says queen it is right" in text


def test_progress_line():
    assert run_eval.progress_line(20, 60, 120, 1.5) == "20 of 60 images, $1.50 so far, about 4 min left"


# --- The tools ---

def test_compare_counts_disagreements_and_sources():
    assert compare_runs.sign_test(0, 0) == 1 and compare_runs.sign_test(5, 5) == 1
    assert compare_runs.sign_test(9, 1) == pytest.approx(0.0215, abs=1e-4)
    labels = {f"c{n}": label(group="clip") for n in range(8)} | {"s": label(group="solo"), "n": label(queens=())}
    a = {i: preds() for i in labels}
    b = {i: preds(cand()) for i in labels}
    r = compare_runs.compare(labels, a, b, stage="pass1")
    assert len(r["queens"]["b_better"]) == 9 and r["queens"]["p"] < 0.01
    assert r["queens"]["sources_better"] == 2 and r["queens"]["p_by_source"] == 0.5, "one clip is one vote"
    assert r["false_alarms"]["b_worse"] == ["n"]


def test_contact_sheet_shows_only_what_went_wrong(tmp_path):
    for name in "abc":
        Image.new("RGB", (900, 900), (200, 150, 40)).save(tmp_path / f"{name}.jpg")
    labels = {"a": label(file="a.jpg"), "b": label(file="b.jpg"), "c": label(queens=(), file="c.jpg")}
    out, count = contact_sheet.sheet(labels, {"a": preds(cand()), "b": preds(), "c": preds(cand())}, tmp_path, stage="pass1")
    assert count == 2 and out.size == (2 * contact_sheet.SIDE, contact_sheet.SIDE + contact_sheet.CAPTION)
    assert contact_sheet.sheet(labels, {"a": preds(cand())}, tmp_path, stage="pass1") == (None, 0)


def test_check_manifest(dataset):
    root, entries = dataset["root"], json.loads(json.dumps(dataset["entries"]))
    assert check_manifest.check(entries, root) == []
    with Image.open(root / entries[0]["path"]) as im:
        im.resize((im.width // 2, im.height // 2)).save(root / "img" / "copy.jpg", quality=60)
    copy = {**entries[0], "id": "copy", "path": "img/copy.jpg", "split": "holdout"}
    entries[1]["queens"][0]["x"] = 5000
    entries[2]["path"] = "img/none.jpg"
    entries[3]["id"] = entries[4]["id"]
    found = "\n".join(check_manifest.check([*entries, copy], root))
    for text in ("runs outside", "no file", "used 2 times", "copy: the file is 1200", "nearly the same picture"):
        assert text in found, found
