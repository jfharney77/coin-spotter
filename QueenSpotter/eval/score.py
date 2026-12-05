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
      positive  = verify says queen with high confidence, or sees a paint mark on a queen
      uncertain = verify says queen with medium or low confidence, or verify
                  cannot tell and pass 1 was a high-confidence queen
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
    if label == "queen":
        if vconf == "high" or verify.get("mark_visible") is True:
            return "positive"
        return "uncertain"
    if label == "cannot_tell" and kind == "queen" and conf == "high":
        return "uncertain"
    return "none"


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

    positives = [c for c in candidates if call_level(c, stage) == "positive"]
    uncertain = [c for c in candidates if call_level(c, stage) == "uncertain"]
    hit = bool(present) and any(on(c, present) for c in positives)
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

    return {
        "images": len(ids),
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


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--labels", required=True, help="labels.json written by degrade.py")
    p.add_argument("--predictions", required=True, nargs="+", help="one or more predictions files (JSON or JSON Lines)")
    p.add_argument("--stage", choices=("pass1", "final"), default="pass1",
                   help="pass1: score pass 1 candidates. final: use the pass 2 'verify' result on each candidate (default: pass1)")
    p.add_argument("--iou", type=float, default=DEFAULT_IOU, help="IoU needed for a box match (default: 0.3)")
    p.add_argument("--centre-margin", type=float, default=0.0,
                   help="grow the label box by this fraction of its size for the centre test (default: 0)")
    p.add_argument("--out", help="write the full report as JSON here")
    p.add_argument("--markdown", help="write the table and id lists as Markdown here")
    p.add_argument("--quiet", action="store_true", help="do not print the table")
    return p


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    labels = load_labels(Path(args.labels))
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
    return 0


if __name__ == "__main__":
    sys.exit(main())
