import json

import pytest

import degrade
import score

Q = {"x": 100, "y": 100, "width": 80, "height": 30, "marked": False, "visible_fraction": 1.0}


def label(queens=(Q,), condition="photo/40cm/clean"):
    return {"queens": list(queens), "condition": condition, "width": 1000, "height": 1000}


def cand(x=100, y=100, w=80, h=30, kind="queen", confidence="high", **extra):
    return {"x": x, "y": y, "width": w, "height": h, "kind": kind, "confidence": confidence, "reason": "", **extra}


def one(lab, pred, criterion="centre", stage="pass1"):
    return score.judge_image(lab, pred, stage=stage, criterion=criterion, iou_threshold=0.3, centre_margin=0.0)


def test_iou_and_centre():
    assert score.iou(Q, Q) == pytest.approx(1.0)
    assert score.iou(Q, cand(x=140)) == pytest.approx(40 * 30 / (2 * 80 * 30 - 40 * 30))
    assert score.iou(Q, cand(x=500)) == 0
    assert score.centre_in_box(cand(x=120, y=95), Q)
    assert not score.centre_in_box(cand(x=150, y=100), Q)
    assert score.centre_in_box(cand(x=150, y=100), Q, margin=0.25)


def test_hit_needs_a_queen_call_of_medium_or_high_on_the_label():
    assert one(label(), {"candidates": [cand(confidence="high")]})["hit"]
    assert one(label(), {"candidates": [cand(confidence="medium")]})["hit"]
    low = one(label(), {"candidates": [cand(confidence="low")]})
    assert not low["hit"] and low["miss_kind"] == "uncertain_at_label" and low["honest_miss"]
    unsure = one(label(), {"candidates": [cand(kind="unsure", confidence="high")]})
    assert not unsure["hit"] and unsure["honest_miss"]
    drone = one(label(), {"candidates": [cand(kind="drone")]})
    assert not drone["hit"] and drone["miss_kind"] == "other" and not drone["honest_miss"]


def test_the_two_criteria_can_disagree():
    # Right place, box four times too big: centre says hit, IoU says miss.
    big = {"candidates": [cand(x=60, y=70, w=160, h=90)]}
    assert one(label(), big, "centre")["hit"]
    assert not one(label(), big, "iou")["hit"]
    assert one(label(), big, "iou")["false_alarm"]


def test_miss_kinds_and_false_alarms():
    silent = one(label(), {"view": "bees_on_comb", "candidates": []})
    assert silent["miss_kind"] == "silent" and not silent["honest_miss"]
    cant = one(label(), {"view": "too_blurry", "candidates": []})
    assert cant["miss_kind"] == "cant_tell" and cant["honest_miss"]
    elsewhere = one(label(), {"candidates": [cand(x=600, y=600)]})
    assert elsewhere["miss_kind"] == "positive_elsewhere" and elsewhere["false_alarm"] and not elsewhere["honest_miss"]
    # Right call plus a second wrong one: a hit and also a false alarm.
    both = one(label(), {"candidates": [cand(), cand(x=600, y=600, confidence="medium")]})
    assert both["hit"] and both["false_alarm"]
    empty = label(queens=())
    assert one(empty, {"candidates": [cand()]})["false_alarm"]
    assert not one(empty, {"candidates": [cand(confidence="low")]})["false_alarm"]
    assert not one(empty, {"candidates": [cand(kind="drone")]})["false_alarm"]
    assert not one(empty, {"candidates": []})["false_alarm"]


def test_a_queen_cut_by_the_tile_edge_is_neither_required_nor_a_false_alarm():
    partial = label(queens=({**Q, "visible_fraction": 0.3},))
    found = one(partial, {"candidates": [cand()]})
    assert not found["has_queen"] and not found["false_alarm"]
    assert not one(partial, {"candidates": []})["has_queen"]


def test_malformed_candidates_are_counted_not_fatal():
    out = one(label(), {"candidates": [{"kind": "queen", "confidence": "high"}, cand(w=0), "junk", cand()]})
    assert out["hit"] and out["malformed_candidates"] == 2


def test_final_stage_follows_pass_two():
    assert score.call_level(cand(verify={"label": "queen", "confidence": "high"}), "final") == "positive"
    assert score.call_level(cand(verify={"label": "queen", "confidence": "medium"}), "final") == "uncertain"
    assert score.call_level(cand(verify={"label": "queen", "confidence": "low", "mark_visible": True}), "final") == "positive"
    assert score.call_level(cand(verify={"label": "cannot_tell", "confidence": "low"}), "final") == "uncertain"
    assert score.call_level(cand(confidence="medium", verify={"label": "cannot_tell", "confidence": "low"}), "final") == "none"
    assert score.call_level(cand(verify={"label": "worker", "confidence": "high"}), "final") == "none"
    assert score.call_level(cand(), "final") == "uncertain"          # never reached pass 2
    assert score.call_level(cand(kind="drone"), "final") == "none"
    assert not one(label(), {"candidates": [cand(verify={"label": "drone", "confidence": "high"})]}, stage="final")["hit"]


def build():
    labels = {
        "q_hit": label(), "q_low": label(), "q_silent": label(), "q_wrong": label(),
        "m_hit": label(queens=({**Q, "marked": True},)),
        "e_ok": label(queens=()), "e_fa": label(queens=()),
        "g_hit": label(condition="photo/40cm/mesh"), "g_miss": label(condition="photo/40cm/mesh"),
        "unpredicted": label(),
    }
    preds = {
        "q_hit": {"view": "bees_on_comb", "comb": "brood", "candidates": [cand()]},
        "q_low": {"candidates": [cand(confidence="low")]},
        "q_silent": {"candidates": []},
        "q_wrong": {"candidates": [cand(x=700, y=700)]},
        "m_hit": {"candidates": [cand(confidence="medium")]},
        "e_ok": {"candidates": []},
        "e_fa": {"candidates": [cand()]},
        "g_hit": {"candidates": [cand()]},
        "g_miss": {"view": "too_far", "candidates": []},
        "stranger": {"candidates": []},
    }
    return labels, preds


def test_report_numbers():
    labels, preds = build()
    report = score.score(labels, {"v1": preds})
    body = report["variants"]["v1"]
    assert body["coverage"]["scored"] == 9
    assert body["coverage"]["no_prediction_ids"] == ["unpredicted"]
    assert body["coverage"]["unknown_id_list"] == ["stranger"]
    allc = body["conditions"]["all"]["centre"]
    assert allc["queen_images"] == 7 and allc["no_queen_images"] == 2
    assert allc["recall"] == pytest.approx(3 / 7, abs=1e-4)
    assert allc["recall_marked"] == {"n": 1, "hits": 1, "recall": 1.0, "ci95": score.wilson(1, 1)}
    assert allc["recall_unmarked"]["recall"] == pytest.approx(2 / 6, abs=1e-4)
    assert allc["false_alarm_rate_no_queen"] == 0.5
    assert allc["false_alarm_rate"] == pytest.approx(2 / 9, abs=1e-4)
    assert allc["missed_ids"] == ["g_miss", "q_low", "q_silent", "q_wrong"]
    assert allc["false_alarm_ids"] == ["e_fa", "q_wrong"]
    assert allc["honest_uncertainty_share"] == 0.5
    assert allc["miss_kinds"] == {"cant_tell": 1, "positive_elsewhere": 1, "silent": 1, "uncertain_at_label": 1}
    mesh = body["conditions"]["photo/40cm/mesh"]["iou"]
    assert mesh["recall"] == 0.5 and mesh["honest_uncertainty_share"] == 1.0
    lo, hi = allc["recall_ci95"]
    assert lo < 3 / 7 < hi


def test_errored_predictions_are_left_out_and_listed():
    labels, preds = build()
    preds["q_hit"] = {"error": "refused", "candidates": []}
    body = score.score(labels, {"v1": preds})["variants"]["v1"]
    assert body["coverage"]["error_ids"] == ["q_hit"]
    assert body["conditions"]["all"]["centre"]["queen_images"] == 6


def test_prediction_file_shapes(tmp_path):
    labels, preds = build()
    flat, grouped, wrapped, records, lines = (tmp_path / n for n in ("f.json", "g.json", "w.json", "r.json", "l.jsonl"))
    flat.write_text(json.dumps(preds))
    grouped.write_text(json.dumps({"a": preds, "b": preds}))
    wrapped.write_text(json.dumps({"run": {"x": 1}, "variants": {"a": preds}}))
    recs = [{"id": k, "variant": "a", **v} for k, v in preds.items()]
    records.write_text(json.dumps(recs))
    lines.write_text("\n".join(json.dumps({"image_id": r["id"], "prediction": preds[r["id"]]}) for r in recs))
    assert score.load_predictions([flat]) == {"default": preds}
    assert score.load_predictions([grouped]) == {"a": preds, "b": preds}
    assert score.load_predictions([wrapped]) == {"a": preds}
    assert score.load_predictions([records]) == {"a": preds}
    assert score.load_predictions([lines]) == {"default": preds}
    # Several files merge: one file per image is fine.
    parts = []
    for k, v in preds.items():
        p = tmp_path / f"part_{k}.json"
        p.write_text(json.dumps({k: v}))
        parts.append(p)
    assert score.load_predictions(parts) == {"default": preds}


def test_degrade_then_score_end_to_end(dataset, tmp_path, capsys):
    """The whole rehearsal loop on synthetic photos: degrade, 'predict', score from the command line."""
    out = tmp_path / "set"
    assert degrade.main(["--manifest", str(dataset["manifest"]), "--out", str(out),
                         "--conditions", "clean,mesh", "--seed", "3"]) == 0
    labels = json.loads((out / "labels.json").read_text())["images"]
    assert len(labels) == 20
    perfect, blind = {}, {}
    for image_id, lab in labels.items():
        boxes = [cand(int(q["x"]), int(q["y"]), int(q["width"]), int(q["height"])) for q in lab["queens"]]
        perfect[image_id] = {"view": "bees_on_comb", "comb": "brood", "candidates": boxes}
        blind[image_id] = {"view": "bees_on_comb", "comb": "brood", "candidates": []}
    pred_file = tmp_path / "pred.json"
    pred_file.write_text(json.dumps({"perfect": perfect, "blind": blind}))
    code = score.main(["--labels", str(out / "labels.json"), "--predictions", str(pred_file),
                       "--out", str(tmp_path / "report.json"), "--markdown", str(tmp_path / "report.md")])
    assert code == 0
    report = json.loads((tmp_path / "report.json").read_text())
    for cond in ("all", "photo/40cm/clean", "photo/40cm/mesh"):
        for criterion in ("iou", "centre"):
            p = report["variants"]["perfect"]["conditions"][cond][criterion]
            b = report["variants"]["blind"]["conditions"][cond][criterion]
            assert p["recall"] == 1.0 and p["false_alarm_rate"] == 0.0 and p["missed_ids"] == []
            assert b["recall"] == 0.0 and b["honest_uncertainty_share"] == 0.0
            assert len(b["missed_ids"]) == b["queen_images"] == (14 if cond == "all" else 7)
    assert report["variants"]["perfect"]["conditions"]["all"]["centre"]["recall_marked"]["n"] == 4
    printed = capsys.readouterr().out
    assert "| perfect | photo/40cm/mesh | 7 / 3 | 100%" in printed
    assert "photo0__photo_d40__clean__t0" in (tmp_path / "report.md").read_text()
