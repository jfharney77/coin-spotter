#!/usr/bin/env python3
"""Mistakes in the app that only the Mac build, or nobody, would notice.

The screens cannot be type-checked on Linux, so this reads the source as text:

- every PipelineEvent is handled in SpotterModel (a missing one stops the build)
- files shared with the Linux tests are real links and import nothing of Apple's
- every stored setting is both read and written, under one spelling
- "Reset settings" covers every setting, or says here why not
- every member of the model a screen uses exists
- every threshold in Tuning is used by something

Prints what is wrong and exits with 1, or prints nothing much and exits with 0.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# Kept by "Reset settings" on purpose.
NOT_RESET = {"scanRetention": "resetting must not decide what is deleted", "hive": "a name, not a preference"}
# Figures in Tuning that others are worked out from by hand.
FACTS = {"streamWidth", "streamHeight", "maxFullSizeLongSide", "streamPixelsPerMm"}
ALLOWED_IMPORTS = {"Foundation", "FoundationNetworking", "QueenCore"}


def body(source: str, opening: str) -> str:
    """The braces that follow `opening`, matched."""
    start = source.index("{", source.index(opening))
    depth = 0
    for i in range(start, len(source)):
        depth += {"{": 1, "}": -1}.get(source[i], 0)
        if depth == 0:
            return source[start:i + 1]
    raise ValueError(f"no end to '{opening}'")


def unhandled_events(pipeline: str, model: str) -> list[str]:
    cases = re.findall(r"^  case (\w+)", body(pipeline, "enum PipelineEvent"), re.M)
    handler = body(model, "func handle(_ event: PipelineEvent)")
    return [f"SpotterModel.handle has no case for PipelineEvent.{c}" for c in cases
            if not re.search(rf"case \.{c}\b", handler)]


def bad_links(folder: Path) -> list[str]:
    out = []
    for path in sorted(folder.glob("*.swift")):
        if not path.is_symlink() or not path.exists():
            out.append(f"{path.name} in QueenPipeline is not a link to a file in App")
            continue
        for module in re.findall(r"^\s*(?:@\w+ )?import (\w+)", path.read_text(), re.M):
            if module not in ALLOWED_IMPORTS:
                out.append(f"{path.name} imports {module}, which Linux does not have")
    return out


def setting_problems(model: str) -> list[str]:
    written = {key: name for name, key in
               re.findall(r"\bvar (\w+)[^\n]*\{\s*didSet \{\s*UserDefaults\.standard\.set\([^\n]*?forKey: \"(\w+)\"", model)}
    read = set(re.findall(r"defaults\.\w+\(forKey: \"(\w+)\"", model))
    reset = body(model, "func resetSettings()")
    out = [f"setting '{k}' is read and never written" for k in sorted(read - written.keys())]
    out += [f"setting '{k}' is written and never read" for k in sorted(written.keys() - read)]
    out += [f"resetSettings leaves out '{name}'" for key, name in sorted(written.items())
            if key not in NOT_RESET and not re.search(rf"^\s*{name} = ", reset, re.M)]
    return out


def unknown_members(view: str, model: str) -> list[str]:
    """Members of `model` a screen uses that SpotterModel does not declare."""
    declared = set(re.findall(r"\b(?:var|let|func) (\w+)", model))
    used = set(re.findall(r"(?<![\w.])\$?model\??\.(\w+)", view))
    return sorted(used - declared)


def unused_thresholds(tuning: str, rest: str) -> list[str]:
    return [f"Tuning.{name} is used by nothing" for name in re.findall(r"static let (\w+)", tuning)
            if name not in FACTS and not re.search(rf"\bTuning\.{name}\b", rest)
            and len(re.findall(rf"\b{name}\b", re.sub(r"//.*", "", tuning))) < 2]


def main() -> int:
    model = (ROOT / "App/SpotterModel.swift").read_text()
    problems = (unhandled_events((ROOT / "App/ScanPipeline.swift").read_text(), model)
                + bad_links(ROOT / "Core/Sources/QueenPipeline") + setting_problems(model))
    for path in [*sorted((ROOT / "App/Views").glob("*.swift")), ROOT / "App/QueenSpotterApp.swift"]:
        problems += [f"{path.name} uses model.{m}, which SpotterModel does not have"
                     for m in unknown_members(path.read_text(), model)]
    core = ROOT / "Core/Sources/QueenCore"
    rest = "".join(p.read_text() for p in [*(ROOT / "App").rglob("*.swift"), *core.glob("*.swift")] if p.name != "Tuning.swift")
    problems += unused_thresholds((core / "Tuning.swift").read_text(), rest)
    for line in problems:
        print(line)
    if not problems:
        print("App wiring is sound.")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
