#!/usr/bin/env python3
"""Score queen-finding predictions against the labels degrade.py wrote.

A prediction is the pass 1 answer from SPEC.md for one image:

    { "view": "...", "comb": "...",
      "candidates": [ { "x", "y", "width", "height", "kind", "confidence", "reason" } ] }

Predictions are keyed by image id, optionally grouped by prompt variant. Reports,
per variant and condition: recall (two ways of matching a box), false alarm
rate, the honest-uncertainty share of misses, and the image ids of every miss
and false alarm so a person can look at them.

See README.md for the commands and the exact definitions.
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import sys
from pathlib import Path

CONFIDENCES = ("low", "medium", "high")
CANT_TELL_VIEWS = ("too_far", "too_blurry")
CRITERIA = ("iou", "centre")
DEFAULT_IOU = 0.3
# A queen whose box is cut by the tile edge counts as present above this
# visible fraction (same number as degrade.py). Below it she is "partial":
# finding her is not required and calling her is not a false alarm.
VISIBLE_FRACTION_FOR_PRESENT = 0.5


# ---------------------------------------------------------------------------
# Loading
# ---------------------------------------------------------------------------

def load_labels(path: Path) -> dict[str, dict]:
    data = json.loads(Path(path).read_text())
    return data["images"] if "images" in data else data


def leaks(labels: dict[str, dict]) -> list[str]:
    """Sources (a video clip, a photo series) with images in more than one
    split. Near-identical frames on both sides make the held-back score
    flatter whatever was tuned on the other side. Needs "group" in the labels,
    which degrade.py copies from the manifest."""
    splits: dict[str, set] = {}
    for label in labels.values():
        if label.get("group") and label.get("split"):
            splits.setdefault(label["group"], set()).add(label["split"])
    both = sorted(group for group, seen in splits.items() if len(seen) > 1)
    if not both:
        return []
    return [f"{len(both)} source(s) have images in more than one split, so the held-back score is not independent: "
            + ", ".join(both[:5]) + (", ..." if len(both) > 5 else "")
            + ". See tools/split_by_group.py."]


def _looks_like_prediction(value) -> bool:
    return isinstance(value, dict) and any(k in value for k in ("candidates", "view", "comb", "error"))


def _as_records(data) -> list[tuple[str, str, dict]]:
    """Flatten any accepted shape into (variant, image id, prediction)."""
    out: list[tuple[str, str, dict]] = []
    if isinstance(data, list):
        for rec in data:
            image_id = rec.get("id", rec.get("image_id"))
            if image_id is None:
                raise ValueError("a prediction record has no 'id'")
            pred = rec.get("prediction")
            if pred is None:
                pred = {k: v for k, v in rec.items() if k not in ("id", "image_id", "variant")}
            out.append((str(rec.get("variant", "default")), str(image_id), pred))
        return out
    if not isinstance(data, dict):
        raise ValueError("predictions must be a JSON object or list")
    if "variants" in data and isinstance(data["variants"], dict):
        data = data["variants"]
    elif "predictions" in data and isinstance(data["predictions"], (dict, list)):
        return _as_records(data["predictions"])
    for key, value in data.items():
        if _looks_like_prediction(value):
            out.append(("default", str(key), value))
        elif isinstance(value, dict):
            for image_id, pred in value.items():
                if not isinstance(pred, dict):
                    raise ValueError(f"prediction for {key}/{image_id} is not an object")
                out.append((str(key), str(image_id), pred))
        else:
            raise ValueError(f"cannot read predictions entry '{key}'")
    return out


def load_predictions(paths: list[Path]) -> dict[str, dict[str, dict]]:
    """Read one or more prediction files into {variant: {image id: prediction}}.

    Accepted shapes: {image id: prediction}; {variant: {image id: prediction}};
    {"variants": {...}}; a list of {"id", "variant"?, ...prediction} records;
    or JSON Lines of such records. Later files override earlier ones."""
    merged: dict[str, dict[str, dict]] = {}
    for path in paths:
        text = Path(path).read_text()
        try:
            data = json.loads(text)
        except json.JSONDecodeError:
            data = [json.loads(line) for line in text.splitlines() if line.strip()]
        for variant, image_id, pred in _as_records(data):
            merged.setdefault(variant, {})[image_id] = pred
    return merged


# ---------------------------------------------------------------------------
# Matching
# ---------------------------------------------------------------------------

def _box(c: dict) -> tuple[float, float, float, float] | None:
    try:
        x, y, w, h = float(c["x"]), float(c["y"]), float(c["width"]), float(c["height"])
    except (KeyError, TypeError, ValueError):
        return None
    if not all(map(math.isfinite, (x, y, w, h))) or w <= 0 or h <= 0:
        return None
    return x, y, w, h


def iou(a: dict, b: dict) -> float:
    ba, bb = _box(a), _box(b)
    if ba is None or bb is None:
        return 0.0
    ix = max(0.0, min(ba[0] + ba[2], bb[0] + bb[2]) - max(ba[0], bb[0]))
    iy = max(0.0, min(ba[1] + ba[3], bb[1] + bb[3]) - max(ba[1], bb[1]))
    inter = ix * iy
    union = ba[2] * ba[3] + bb[2] * bb[3] - inter
    return inter / union if union > 0 else 0.0


def centre_in_box(candidate: dict, label: dict, margin: float = 0.0) -> bool:
    """The candidate's centre lies inside the label box, grown on every side by
    `margin` times the box's own width and height."""
    bc, bl = _box(candidate), _box(label)
    if bc is None or bl is None:
        return False
    cx, cy = bc[0] + bc[2] / 2, bc[1] + bc[3] / 2
    return (bl[0] - margin * bl[2] <= cx <= bl[0] + bl[2] * (1 + margin)
            and bl[1] - margin * bl[3] <= cy <= bl[1] + bl[3] * (1 + margin))


def matches(candidate: dict, label: dict, criterion: str, iou_threshold: float, centre_margin: float) -> bool:
    if criterion == "iou":
        return iou(candidate, label) >= iou_threshold
    return centre_in_box(candidate, label, centre_margin)


def call_level(candidate: dict, stage: str = "pass1") -> str:
    """How strongly a candidate says "queen": "positive", "uncertain" or "none".

    pass1 (the pass 1 answer alone):
      positive  = kind queen with medium or high confidence
      uncertain = kind queen with low confidence, or kind unsure
      none      = kind drone
    final (pass 1 plus the pass 2 "verify" object run_eval.py attaches,
    following the Evidence rules in SPEC.md):
      positive  = verify says queen with high confidence, or sees a paint mark on
                  a queen or on a bee it cannot classify
      uncertain = verify says queen with medium or low confidence, or verify
                  cannot tell and pass 1 was a high-confidence queen, or it sees a
                  paint mark on a bee it calls a worker or drone
      none      = anything else; a candidate that never reached pass 2 keeps
                  its pass 1 level, capped at uncertain
    """
    kind = str(candidate.get("kind", "")).lower()
    conf = str(candidate.get("confidence", "")).lower()
    if kind == "queen":
        first = "positive" if conf in ("medium", "high") else "uncertain"
    elif kind == "unsure":
        first = "uncertain"
    else:
        first = "none"
    if stage == "pass1":
        return first
    verify = candidate.get("verify")
    if not isinstance(verify, dict):
        return "uncertain" if first != "none" else "none"
    label = str(verify.get("label", verify.get("verdict", ""))).lower()
    vconf = str(verify.get("confidence", "")).lower()
    # The app's rule for paint (Evidence.markReading): a mark on a bee called a
    # queen, or one too unclear to call, is the marked queen. On a worker or a
    # drone the answer contradicts itself, which is only a possibility.
    if verify.get("mark_visible") is True:
        if label == "cannot_tell":
            return "positive"
        if label in ("worker", "drone"):
            return "uncertain"
    if label == "queen":
        if vconf == "high" or verify.get("mark_visible") is True:
            return "positive"
        return "uncertain"
    if label == "cannot_tell" and kind == "queen" and conf == "high":
        return "uncertain"
    return "none"


def claims(candidate: dict) -> bool:
    """Evidence.claim at "possible" or stronger: a claim that would be spoken
    by itself, and so counts towards "more than one queen"."""
    verify = candidate.get("verify")
    kind, conf = str(candidate.get("kind", "")).lower(), str(candidate.get("confidence", "")).lower()
    if isinstance(verify, dict) and "label" in verify:
        label, vconf = str(verify["label"]).lower(), str(verify.get("confidence", "")).lower()
        if verify.get("mark_visible") is True and label != "not_a_bee":
            return True
        if label == "queen":
            return vconf in ("medium", "high")
        if label != "cannot_tell":
            return False
    return kind == "queen" and conf == "high"


def levels(candidates: list[dict], stage: str) -> list[str]:
    """call_level for each candidate. Stage "spoken" adds the one rule that
    needs them all: with two claims in a photo at least one is wrong, so the app
    says "possible" at most. A confirmed paint mark is exempt."""
    if stage != "spoken":
        return [call_level(c, stage) for c in candidates]
    out = [call_level(c, "final") for c in candidates]
    if sum(map(claims, candidates)) > 1:
        out = ["uncertain" if level == "positive" and not (c.get("verify") or {}).get("mark_visible") else level
               for c, level in zip(candidates, out)]
    return out


def cell(box: dict, label: dict) -> tuple[int, int]:
    """The cell of the 3 x 3 grid a box's centre is in: where the app says to look."""
    x, y, w, h = _box(box)
    at = lambda v, size: min(max(int(3 * v / size), 0), 2)  # noqa: E731
    return at(y + h / 2, label["height"]), at(x + w / 2, label["width"])


def calibration(labels: dict, predictions: dict) -> dict[str, dict]:
    """For each thing pass 1 can say about a bee, how often it was the queen.
    If "queen, medium" is right as often as "queen, high", the word means
    nothing and the thresholds built on it do not either."""
    counts: dict[str, list[int]] = {}
    for image_id, pred in predictions.items():
        if image_id not in labels or pred.get("error"):
            continue
        queens = labels[image_id].get("queens") or []
        for c in pred.get("candidates") or []:
            if not isinstance(c, dict) or _box(c) is None:
                continue
            row = counts.setdefault(f"{c.get('kind')}, {c.get('confidence')}", [0, 0])
            row[0] += any(centre_in_box(c, q) for q in queens)
            row[1] += 1
    order = {"queen": 0, "unsure": 1, "drone": 2, "high": 0, "medium": 1, "low": 2}
    keys = sorted(counts, key=lambda k: [order.get(word, 3) for word in k.split(", ")])
    return {k: {"boxes": counts[k][1], "on_queen": _rate(*counts[k]), "ci95": wilson(*counts[k])} for k in keys}


SIZE_BANDS = ((0, 40), (40, 60), (60, 80), (80, 120), (120, None))


def size_band(label: dict) -> str | None:
    """The longest side of the largest queen in view, in pixels, as a band."""
    sides = [max(q["width"], q["height"]) for q in label.get("queens") or []
             if q.get("visible_fraction", 1.0) >= VISIBLE_FRACTION_FOR_PRESENT]
    if not sides:
        return None
    for low, high in SIZE_BANDS:
        if high is None or max(sides) < high:
            return f"{low} px and over" if high is None else f"{low} to {high} px"


# ---------------------------------------------------------------------------
# One image
# ---------------------------------------------------------------------------

def judge_image(label: dict, pred: dict, *, stage: str, criterion: str,
                iou_threshold: float, centre_margin: float) -> dict:
    """Outcome of one image under one matching criterion."""
    queens = label.get("queens") or []
    present = [q for q in queens if q.get("visible_fraction", 1.0) >= VISIBLE_FRACTION_FOR_PRESENT]
    partial = [q for q in queens if q not in present]
    candidates = [c for c in (pred.get("candidates") or []) if isinstance(c, dict)]
    malformed = sum(1 for c in candidates if _box(c) is None)
    candidates = [c for c in candidates if _box(c) is not None]

    def on(c, boxes):
        return any(matches(c, q, criterion, iou_threshold, centre_margin) for q in boxes)

    rated = list(zip(candidates, levels(candidates, stage)))
    positives = [c for c, level in rated if level == "positive"]
    uncertain = [c for c, level in rated if level == "uncertain"]
    found = [c for c in positives if on(c, present)]
    hit = bool(found)
    sized = bool(label.get("width") and label.get("height"))
    # A positive call that lands on no queen at all, whole or partial.
    stray_positives = [c for c in positives if not on(c, present) and not on(c, partial)]
    view = str(pred.get("view", "")).lower()

    miss_kind = None
    if present and not hit:
        if stray_positives:
            miss_kind = "positive_elsewhere"      # confident and wrong
        elif any(on(c, present) for c in uncertain):
            miss_kind = "uncertain_at_label"      # "possible queen", right place
        elif view in CANT_TELL_VIEWS:
            miss_kind = "cant_tell"               # said the photo was not good enough
        elif not candidates:
            miss_kind = "silent"                  # "not on this side"
        else:
            miss_kind = "other"                   # drone at the label, or unsure somewhere else
    return {
        "has_queen": bool(present),
        "marked": any(q.get("marked") for q in present),
        "hit": hit,
        "false_alarm": bool(stray_positives),
        "positives": len(positives),
        # The wearer hears a place, not a box: is it the right one?
        "right_cell": any(cell(c, label) == cell(q, label) for c in found for q in present) if hit and sized else None,
        "size_band": size_band(label),
        "group": label.get("group"),
        "stray_positives": len(stray_positives),
        "miss_kind": miss_kind,
        "honest_miss": miss_kind in ("uncertain_at_label", "cant_tell"),
        "malformed_candidates": malformed,
    }


# ---------------------------------------------------------------------------
# Aggregation
# ---------------------------------------------------------------------------

def wilson(k: int, n: int, z: float = 1.96) -> list[float] | None:
    """95 percent Wilson interval for a proportion."""
    if n == 0:
        return None
    p = k / n
    denom = 1 + z * z / n
    mid = (p + z * z / (2 * n)) / denom
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / denom
    return [round(max(0.0, mid - half), 4), round(min(1.0, mid + half), 4)]


def _rate(k: int, n: int) -> float | None:
    return round(k / n, 4) if n else None


def summarise(outcomes: dict[str, dict]) -> dict:
    """Measures for one group of images under one criterion. `outcomes` maps
    image id to judge_image's result."""
    ids = sorted(outcomes)
    queen_ids = [i for i in ids if outcomes[i]["has_queen"]]
    empty_ids = [i for i in ids if not outcomes[i]["has_queen"]]
    hits = [i for i in queen_ids if outcomes[i]["hit"]]
    missed = [i for i in queen_ids if not outcomes[i]["hit"]]
    fa_empty = [i for i in empty_ids if outcomes[i]["false_alarm"]]
    fa_any = [i for i in ids if outcomes[i]["false_alarm"]]
    honest = [i for i in missed if outcomes[i]["honest_miss"]]
    kinds: dict[str, int] = {}
    for i in missed:
        kinds[outcomes[i]["miss_kind"]] = kinds.get(outcomes[i]["miss_kind"], 0) + 1

    def recall_of(subset: list[str]) -> dict:
        k = sum(1 for i in subset if outcomes[i]["hit"])
        return {"n": len(subset), "hits": k, "recall": _rate(k, len(subset)), "ci95": wilson(k, len(subset))}

    calls = sum(outcomes[i]["positives"] for i in ids)
    wrong_calls = sum(outcomes[i]["stray_positives"] for i in ids)
    placed = [i for i in hits if outcomes[i]["right_cell"] is not None]
    by_source: dict[str, list[bool]] = {}
    for i in queen_ids:
        by_source.setdefault(outcomes[i]["group"] or i, []).append(outcomes[i]["hit"])
    shares = [sum(h) / len(h) for h in by_source.values()]
    bands = {}
    for low, high in SIZE_BANDS:
        name = f"{low} px and over" if high is None else f"{low} to {high} px"
        subset = [i for i in queen_ids if outcomes[i]["size_band"] == name]
        if subset:
            bands[name] = recall_of(subset)

    return {
        "images": len(ids),
        # Of the times the app would say "queen", how often she is there.
        "precision": _rate(calls - wrong_calls, calls),
        "precision_ci95": wilson(calls - wrong_calls, calls),
        "right_cell": _rate(sum(outcomes[i]["right_cell"] for i in placed), len(placed)),
        "recall_by_size": bands,
        # Every clip or photo series counts once, however many frames it gave.
        "sources_with_queen": len(shares),
        "recall_per_source": round(sum(shares) / len(shares), 4) if shares else None,
        "queen_images": len(queen_ids),
        "no_queen_images": len(empty_ids),
        "recall": _rate(len(hits), len(queen_ids)),
        "recall_ci95": wilson(len(hits), len(queen_ids)),
        "recall_marked": recall_of([i for i in queen_ids if outcomes[i]["marked"]]),
        "recall_unmarked": recall_of([i for i in queen_ids if not outcomes[i]["marked"]]),
        # Share of no-queen images where a queen was called.
        "false_alarm_rate_no_queen": _rate(len(fa_empty), len(empty_ids)),
        "false_alarm_rate_no_queen_ci95": wilson(len(fa_empty), len(empty_ids)),
        # Share of all images with a queen called somewhere she is not
        # (includes a box on a worker or drone in an image that has a queen).
        "false_alarm_rate": _rate(len(fa_any), len(ids)),
        "false_alarm_rate_ci95": wilson(len(fa_any), len(ids)),
        "stray_positive_calls": sum(outcomes[i]["stray_positives"] for i in ids),
        "misses": len(missed),
        "honest_uncertainty_share": _rate(len(honest), len(missed)),
        "miss_kinds": dict(sorted(kinds.items())),
        "malformed_candidates": sum(outcomes[i]["malformed_candidates"] for i in ids),
        "missed_ids": missed,
        "false_alarm_ids": fa_any,
    }


def score(labels: dict[str, dict], predictions: dict[str, dict[str, dict]], *, stage: str = "pass1",
          iou_threshold: float = DEFAULT_IOU, centre_margin: float = 0.0) -> dict:
    """Full report: {variants: {variant: {coverage, conditions: {condition: {iou: ..., centre: ...}}}}}."""
    report = {
        "settings": {"stage": stage, "iou_threshold": iou_threshold, "centre_margin": centre_margin,
                     "labelled_images": len(labels)},
        "variants": {},
    }
    for variant in sorted(predictions):
        preds = predictions[variant]
        unknown = sorted(i for i in preds if i not in labels)
        errored = sorted(i for i in preds if i in labels and preds[i].get("error"))
        scored_ids = sorted(i for i in preds if i in labels and not preds[i].get("error"))
        missing = sorted(i for i in labels if i not in preds)
        groups: dict[str, list[str]] = {"all": scored_ids}
        for i in scored_ids:
            groups.setdefault(labels[i].get("condition", "unknown"), []).append(i)
        conditions = {}
        for cond in ["all"] + sorted(c for c in groups if c != "all"):
            conditions[cond] = {}
            for criterion in CRITERIA:
                outcomes = {i: judge_image(labels[i], preds[i], stage=stage, criterion=criterion,
                                           iou_threshold=iou_threshold, centre_margin=centre_margin)
                            for i in groups[cond]}
                conditions[cond][criterion] = summarise(outcomes)
        report["variants"][variant] = {
            "coverage": {
                "scored": len(scored_ids),
                "no_prediction": len(missing),
                "errors": len(errored),
                "unknown_ids": len(unknown),
                "no_prediction_ids": missing,
                "error_ids": errored,
                "unknown_id_list": unknown,
            },
            "calibration": calibration(labels, preds),
            "conditions": conditions,
        }
    return report


# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------

def _pct(v) -> str:
    return "-" if v is None else f"{100 * v:.0f}%"


def to_markdown(report: dict, list_ids: bool = True) -> str:
    s = report["settings"]
    lines = [
        "# Queen Spotter scores",
        "",
        f"Stage: {s['stage']}. Box match: IoU at least {s['iou_threshold']}, or candidate centre inside the label box "
        f"(margin {s['centre_margin']}). Rates are shares of images; brackets are 95% intervals.",
        "",
        "| Variant | Condition | Queen / no queen | Recall (IoU) | Recall (centre) | Marked (centre) | Unmarked (centre) "
        "| False alarms, no-queen images | False alarms, all images | Honest share of misses |",
        "|---|---|---|---|---|---|---|---|---|---|",
    ]

    def ci(v, interval):
        if v is None:
            return "-"
        return f"{_pct(v)} [{_pct(interval[0])}-{_pct(interval[1])}]"

    for variant, body in report["variants"].items():
        for cond, by in body["conditions"].items():
            a, c = by["iou"], by["centre"]
            lines.append(
                f"| {variant} | {cond} | {c['queen_images']} / {c['no_queen_images']} "
                f"| {ci(a['recall'], a['recall_ci95'])} | {ci(c['recall'], c['recall_ci95'])} "
                f"| {_pct(c['recall_marked']['recall'])} (n={c['recall_marked']['n']}) "
                f"| {_pct(c['recall_unmarked']['recall'])} (n={c['recall_unmarked']['n']}) "
                f"| {ci(c['false_alarm_rate_no_queen'], c['false_alarm_rate_no_queen_ci95'])} "
                f"| {ci(c['false_alarm_rate'], c['false_alarm_rate_ci95'])} "
                f"| {_pct(c['honest_uncertainty_share'])} of {c['misses']} |")
    for variant, body in report["variants"].items():
        cov = body["coverage"]
        lines += ["", f"## {variant}", "",
                  f"Scored {cov['scored']} images. No prediction for {cov['no_prediction']}; "
                  f"{cov['errors']} errored; {cov['unknown_ids']} prediction ids not in the labels."]
        if not list_ids:
            continue
        c = body["conditions"]["all"]["centre"]
        a = body["conditions"]["all"]["iou"]
        lines += ["", f"When it says queen it is right {ci(c['precision'], c['precision_ci95'])} of the time (centre match). "
                      f"Of the queens found, {_pct(c['right_cell'])} are in the ninth of the picture it would name. "
                      f"With each source counted once, recall is {_pct(c['recall_per_source'])} over {c['sources_with_queen']} sources."]
        if c["recall_by_size"]:
            lines += ["", "| Queen's length | Images | Recall (centre) |", "|---|---|---|"]
            lines += [f"| {band} | {r['n']} | {ci(r['recall'], r['ci95'])} |" for band, r in c["recall_by_size"].items()]
        worst = weakest(body["conditions"])
        if worst:
            lines += ["", "Weakest conditions: " + ", ".join(f"{name} ({_pct(recall)})" for name, recall in worst) + "."]
        if body["calibration"]:
            lines += ["", "| Pass 1 said | Boxes | Were the queen |", "|---|---|---|"]
            lines += [f"| {said} | {r['boxes']} | {ci(r['on_queen'], r['ci95'])} |" for said, r in body["calibration"].items()]
        lines += ["", f"Kinds of miss (centre match): {c['miss_kinds'] or 'none'}",
                  "", f"Missed (centre match), {len(c['missed_ids'])}:", ""]
        lines += [f"- {i}" for i in c["missed_ids"]] or ["- none"]
        only_iou = sorted(set(a["missed_ids"]) - set(c["missed_ids"]))
        if only_iou:
            lines += ["", f"Found by centre but missed by IoU (box in the right place, wrong size), {len(only_iou)}:", ""]
            lines += [f"- {i}" for i in only_iou]
        lines += ["", f"False alarms (centre match), {len(c['false_alarm_ids'])}:", ""]
        lines += [f"- {i}" for i in c["false_alarm_ids"]] or ["- none"]
    return "\n".join(lines) + "\n"


def write_csv(path: Path, labels: dict, predictions: dict, args: argparse.Namespace) -> None:
    """One row per image and variant, for a spreadsheet."""
    fields = ["variant", "id", "condition", "split", "group", "has_queen", "marked", "size_band", "hit", "false_alarm",
              "right_cell", "miss_kind", "view", "candidates", "error"]
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="") as f:
        out = csv.DictWriter(f, fields)
        out.writeheader()
        for variant in sorted(predictions):
            for image_id in sorted(i for i in predictions[variant] if i in labels):
                label, pred = labels[image_id], predictions[variant][image_id]
                row = {"variant": variant, "id": image_id, "view": pred.get("view"), "error": pred.get("error"),
                       "candidates": len(pred.get("candidates") or []),
                       **{k: label.get(k) for k in ("condition", "split", "group")}}
                if not pred.get("error"):
                    judged = judge_image(label, pred, stage=args.stage, criterion="centre", iou_threshold=args.iou,
                                         centre_margin=args.centre_margin)
                    row.update({k: judged[k] for k in fields if k in judged})
                out.writerow(row)


def weakest(conditions: dict, most: int = 3) -> list[tuple[str, float]]:
    """The conditions where the fewest queens are found, worst first; none
    when there is only one to choose from."""
    found = [(name, c["centre"]["recall"]) for name, c in conditions.items()
             if name != "all" and c["centre"]["recall"] is not None]
    return sorted(found, key=lambda x: (x[1], x[0]))[:most] if len(found) > 1 else []


def shortfalls(report: dict, min_recall: float | None, max_false_alarms: float | None) -> list[str]:
    """What falls short of the bar, by variant (centre match, every condition together)."""
    out = []
    for variant, body in report["variants"].items():
        c = body["conditions"]["all"]["centre"]
        if min_recall is not None and (c["recall"] or 0) < min_recall:
            out.append(f"{variant}: recall {_pct(c['recall'])} is below {_pct(min_recall)}")
        # With no queenless image scored, nothing shows the bar is met.
        rate = c["false_alarm_rate_no_queen"]
        if max_false_alarms is not None and (rate is None or rate > max_false_alarms):
            out.append(f"{variant}: false alarms {_pct(rate)} of queenless images, allowed {_pct(max_false_alarms)}")
    return out


def wrong_ids(report: dict) -> list[str]:
    """Every image some variant missed or raised a false alarm on."""
    found = set()
    for body in report["variants"].values():
        c = body["conditions"]["all"]["centre"]
        found |= set(c["missed_ids"]) | set(c["false_alarm_ids"]) | set(body["coverage"]["error_ids"])
    return sorted(found)


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--labels", required=True, help="labels.json written by degrade.py")
    p.add_argument("--predictions", required=True, nargs="+", help="one or more predictions files (JSON or JSON Lines)")
    p.add_argument("--stage", choices=("pass1", "final", "spoken"), default="pass1",
                   help="pass1: score pass 1 candidates. final: use the pass 2 'verify' result on each candidate. "
                        "spoken: final, plus the app's rule that two queens in one photo are 'possible' at most (default: pass1)")
    p.add_argument("--iou", type=float, default=DEFAULT_IOU, help="IoU needed for a box match (default: 0.3)")
    p.add_argument("--centre-margin", type=float, default=0.0,
                   help="grow the label box by this fraction of its size for the centre test (default: 0)")
    p.add_argument("--out", help="write the full report as JSON here")
    p.add_argument("--markdown", help="write the table and id lists as Markdown here")
    p.add_argument("--csv", help="write one row per image and variant here")
    p.add_argument("--wrong-ids", help="write the ids of every miss, false alarm and error here, for run_eval.py --ids-file")
    p.add_argument("--min-recall", type=float, help="exit with 3 when a variant finds a smaller share of queens than this")
    p.add_argument("--max-false-alarms", type=float, help="exit with 3 when a variant calls a queen on a larger share of queenless images")
    p.add_argument("--quiet", action="store_true", help="do not print the table")
    return p


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    labels = load_labels(Path(args.labels))
    for warning in leaks(labels):
        print(f"warning: {warning}", file=sys.stderr)
    predictions = load_predictions([Path(p) for p in args.predictions])
    if not predictions:
        print("no predictions found", file=sys.stderr)
        return 1
    report = score(labels, predictions, stage=args.stage, iou_threshold=args.iou, centre_margin=args.centre_margin)
    if args.out:
        Path(args.out).parent.mkdir(parents=True, exist_ok=True)
        Path(args.out).write_text(json.dumps(report, indent=1) + "\n")
    md = to_markdown(report)
    if args.markdown:
        Path(args.markdown).parent.mkdir(parents=True, exist_ok=True)
        Path(args.markdown).write_text(md)
    if not args.quiet:
        print(md)
    if not any(v["coverage"]["scored"] for v in report["variants"].values()):
        print("no prediction matched a labelled image id", file=sys.stderr)
        return 1
    if args.csv:
        write_csv(Path(args.csv), labels, predictions, args)
    if args.wrong_ids:
        Path(args.wrong_ids).write_text("".join(f"{i}\n" for i in wrong_ids(report)))
    short = shortfalls(report, args.min_recall, args.max_false_alarms)
    for line in short:
        print(f"below the bar: {line}", file=sys.stderr)
    return 3 if short else 0


if __name__ == "__main__":
    sys.exit(main())
