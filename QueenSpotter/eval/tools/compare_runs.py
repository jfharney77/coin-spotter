"""Compare two prompt variants image by image.

Two recall figures with overlapping intervals say little, but both variants saw
the same images, so the ones they disagree on say more: if B finds 9 queens A
missed and loses 1, that is unlikely to be luck. The p-value is the exact sign
test on those disagreements (McNemar's test).

Frames of one video clip are not independent, so the same test is also made with
each source counted once, by whether it favours A or B. Believe that one.

    python tools/compare_runs.py --labels data/degraded/holdout/labels.json \\
        --predictions report/a.json report/b.json --a round1@... --b round2@...

With exactly two variants in the files, --a and --b can be left out.
"""

from __future__ import annotations

import argparse
import math
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import score  # noqa: E402


def sign_test(wins: int, losses: int) -> float:
    """Two-sided exact p for wins against losses when both are equally likely."""
    n = wins + losses
    if n == 0:
        return 1.0
    tail = sum(math.comb(n, k) for k in range(min(wins, losses) + 1)) / 2 ** n
    return min(1.0, 2 * tail)


def compare(labels: dict, a: dict, b: dict, *, stage: str = "final") -> dict:
    """How B differs from A on the images both answered, for queens found and for false alarms."""
    both = sorted(i for i in labels if i in a and i in b and not a[i].get("error") and not b[i].get("error"))

    def judge(preds, i):
        return score.judge_image(labels[i], preds[i], stage=stage, criterion="centre",
                                 iou_threshold=score.DEFAULT_IOU, centre_margin=0.0)

    judged = {i: (judge(a, i), judge(b, i)) for i in both}

    def disagreement(ids, key, good):
        better = [i for i in ids if judged[i][1][key] == good and judged[i][0][key] != good]
        worse = [i for i in ids if judged[i][0][key] == good and judged[i][1][key] != good]
        lean = Counter()
        for i in better:
            lean[labels[i].get("group") or i] += 1
        for i in worse:
            lean[labels[i].get("group") or i] -= 1
        up, down = sum(v > 0 for v in lean.values()), sum(v < 0 for v in lean.values())
        return {"images": len(ids), "b_better": better, "b_worse": worse, "p": sign_test(len(better), len(worse)),
                "sources_better": up, "sources_worse": down, "p_by_source": sign_test(up, down)}

    return {
        "compared": len(both),
        "queens": disagreement([i for i in both if judged[i][0]["has_queen"]], "hit", True),
        "false_alarms": disagreement(both, "false_alarm", False),
    }


def describe(result: dict, a: str, b: str) -> str:
    lines = [f"A: {a}", f"B: {b}", f"{result['compared']} images answered by both.", ""]
    for key, what in (("queens", "Queens found"), ("false_alarms", "False alarms avoided")):
        r = result[key]
        lines += [f"{what} ({r['images']} images): B better on {len(r['b_better'])}, worse on {len(r['b_worse'])}, p = {r['p']:.3f}.",
                  f"  By source: B better on {r['sources_better']}, worse on {r['sources_worse']}, p = {r['p_by_source']:.3f}."]
        lines += [f"  only B right: {i}" for i in r["b_better"]] + [f"  only A right: {i}" for i in r["b_worse"]]
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--labels", required=True)
    p.add_argument("--predictions", required=True, nargs="+")
    p.add_argument("--a", help="the variant to compare with")
    p.add_argument("--b", help="the variant being judged")
    p.add_argument("--stage", choices=("pass1", "final", "spoken"), default="final")
    args = p.parse_args(argv)
    variants = score.load_predictions([Path(x) for x in args.predictions])
    names = list(variants)
    if args.a is None and args.b is None and len(names) == 2:
        args.a, args.b = names
    if args.a not in variants or args.b not in variants:
        p.error("name two variants with --a and --b; the files hold: " + ", ".join(names))
    result = compare(score.load_labels(Path(args.labels)), variants[args.a], variants[args.b], stage=args.stage)
    print(describe(result, args.a, args.b))
    return 0


if __name__ == "__main__":
    sys.exit(main())
