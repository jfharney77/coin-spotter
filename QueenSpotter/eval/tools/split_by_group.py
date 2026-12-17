"""Split a manifest into iterate and holdout by source, not by image.

Frames cut from one video clip are nearly the same picture. Split image by
image, they land on both sides, and the held-back score then flatters any
prompt tuned on the other side. This keeps every group (the manifest's "group"
field: one clip, one photo series) whole, on one side.

Groups are placed largest first, each on the side that is furthest below its
share of three kinds of image: marked queen, unmarked queen, no queen. The
seed only orders groups of equal size, so the same seed gives the same split.

It writes a new file and never changes the one it read.

    python tools/split_by_group.py --manifest data/manifest.json --out data/manifest.grouped.json
"""

from __future__ import annotations

import argparse
import json
import random
import sys
from collections import Counter, defaultdict
from pathlib import Path

SPLITS = ("iterate", "holdout")


def kind(entry: dict) -> str:
    queens = entry.get("queens") or []
    if not queens:
        return "no queen"
    return "marked" if any(q.get("marked") for q in queens) else "unmarked"


def thin(members: list[dict], most: int) -> list[dict]:
    """At most `most` of a group, evenly spaced, so one clip cannot outvote the rest."""
    if len(members) <= most:
        return members
    if most == 1:
        return [members[len(members) // 2]]
    return [members[round(i * (len(members) - 1) / (most - 1))] for i in range(most)]


def split(entries: list[dict], *, iterate: float = 0.6, seed: int = 0, max_per_group: int | None = None) -> list[dict]:
    """New entries, in the order given, with "split" set so that no group straddles it."""
    groups: dict[str, list[dict]] = defaultdict(list)
    for entry in entries:
        groups[str(entry.get("group") or entry["id"])].append(entry)
    if max_per_group:
        groups = {name: thin(members, max_per_group) for name, members in groups.items()}
    share = {"iterate": iterate, "holdout": 1 - iterate}
    total = Counter(kind(e) for members in groups.values() for e in members)
    placed = {s: Counter() for s in SPLITS}

    names = sorted(groups)
    random.Random(seed).shuffle(names)
    names.sort(key=lambda name: -len(groups[name]))
    side: dict[str, str] = {}
    for name in names:
        kinds = Counter(kind(e) for e in groups[name])

        def cost(choice: str) -> float:
            """How far the two sides are from their shares with this group placed there."""
            return sum(((placed[s][k] + (kinds[k] if s == choice else 0)) / total[k] - share[s]) ** 2
                       for s in SPLITS for k in total)

        side[name] = min(SPLITS, key=cost)
        placed[side[name]].update(kinds)

    kept = {id(e): name for name, members in groups.items() for e in members}
    return [{**e, "split": side[kept[id(e)]]} for e in entries if id(e) in kept]


def table(entries: list[dict]) -> str:
    lines = []
    for s in SPLITS:
        mine = [e for e in entries if e["split"] == s]
        sources = {str(e.get("group") or e["id"]) for e in mine}
        counts = Counter(kind(e) for e in mine)
        lines.append(f"{s}: {len(mine)} images from {len(sources)} sources ("
                     + ", ".join(f"{counts[k]} {k}" for k in ("marked", "unmarked", "no queen")) + ")")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--manifest", required=True)
    p.add_argument("--out", required=True, help="the new manifest; must not be the one read")
    p.add_argument("--iterate", type=float, default=0.6, help="share of images to iterate on (default: 0.6)")
    p.add_argument("--max-per-group", type=int, help="keep at most this many images of one source, evenly spaced")
    p.add_argument("--seed", type=int, default=0)
    args = p.parse_args(argv)
    if not 0 < args.iterate < 1:
        p.error("--iterate must be between 0 and 1")
    if args.max_per_group is not None and args.max_per_group < 1:
        p.error("--max-per-group must be at least 1")
    source, out = Path(args.manifest), Path(args.out)
    if source.resolve() == out.resolve():
        p.error("--out must not be the manifest that is read")
    entries = json.loads(source.read_text())
    result = split(entries, iterate=args.iterate, seed=args.seed, max_per_group=args.max_per_group)
    out.write_text(json.dumps(result, indent=1) + "\n")
    print(table(result))
    if len(result) < len(entries):
        print(f"{len(entries) - len(result)} images left out by --max-per-group")
    return 0


if __name__ == "__main__":
    sys.exit(main())
