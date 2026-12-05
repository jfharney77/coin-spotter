#!/usr/bin/env python3
"""The real measurement: run pass 1 and pass 2 through the Claude API on the
degraded tiles, score the answers, and report cost and time.

THIS SPENDS API MONEY. It refuses to send anything unless both --confirm-spend
and --max-dollars are given, and it stops before a request that could take the
run past the cap. --dry-run uses a fake client and costs nothing.

The request shape follows SPEC.md "Claude passes": one image per pass 1 request
sent unscaled with oversized images turned into an error, structured output
through output_config.format, output_config.effort set explicitly, refusal
fallbacks on the models that support them, max_tokens 8000, and no thinking,
temperature or tool_choice fields.

See README.md for the commands.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import io
import json
import math
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from types import SimpleNamespace

from PIL import Image

import score as scoring

# ---------------------------------------------------------------------------
# Constants mirrored from SPEC.md and Core/Sources/QueenCore/Tuning.swift
# ---------------------------------------------------------------------------

DEFAULT_MODEL = "claude-opus-5-5"
DEFAULT_EFFORT = "medium"
EFFORTS = ("low", "medium", "high", "xhigh", "max")
MAX_TOKENS = 8000
FALLBACK_BETA = "server-side-fallback-2026-07-01"
MODELS_WITH_FALLBACKS = ("claude-opus-5-5", "claude-sonnet-5-5")
TILE_MAX_SIDE = 1792
MAX_VISUAL_TOKENS = 4784
VISUAL_TOKEN_PIXELS = 28
MAX_VERIFY_CANDIDATES = 4
VERIFY_CROP_SIDE = 448
VERIFY_CROP_SCALE = 2
CONTEXT_CROP_SIDE = 1024
CROP_JPEG_QUALITY = 90

# Dollars per million tokens (input, output). Checked 2026-12-04 against the
# published price list; pass --price-in/--price-out for any other model.
# Haiku's rate is for prompts up to 100K tokens, which every request here is.
PRICES = {
    "claude-opus-5-5": (4.00, 20.00),
    "claude-sonnet-5-5": (2.00, 10.00),
    "claude-haiku-5-5": (0.10, 0.50),
}
CACHE_WRITE_MULTIPLIER = 1.25
CACHE_READ_MULTIPLIER = 0.10

# Used only for the estimate printed before a run.
ASSUMED_OUTPUT_TOKENS_PASS1 = 1200
ASSUMED_OUTPUT_TOKENS_PASS2 = 600
ASSUMED_PASS2_REQUESTS_PER_IMAGE = 1.0
TEXT_OVERHEAD_TOKENS = 500

PASS1_SCHEMA = {
    "type": "object",
    "properties": {
        "view": {"type": "string", "enum": ["bees_on_comb", "too_far", "too_blurry", "not_a_hive"]},
        "comb": {"type": "string", "enum": ["brood", "honey", "pollen", "empty", "mixed", "unclear"]},
        "candidates": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "x": {"type": "integer"},
                    "y": {"type": "integer"},
                    "width": {"type": "integer"},
                    "height": {"type": "integer"},
                    "kind": {"type": "string", "enum": ["queen", "drone", "unsure"]},
                    "confidence": {"type": "string", "enum": ["high", "medium", "low"]},
                    "reason": {"type": "string"},
                },
                "required": ["x", "y", "width", "height", "kind", "confidence", "reason"],
                "additionalProperties": False,
            },
        },
    },
    "required": ["view", "comb", "candidates"],
    "additionalProperties": False,
}

PASS2_SCHEMA = {
    "type": "object",
    "properties": {
        "label": {"type": "string", "enum": ["queen", "drone", "worker", "not_a_bee", "cannot_tell"]},
        "confidence": {"type": "string", "enum": ["high", "medium", "low"]},
        "mark_visible": {"type": "boolean"},
        "mark_colour": {"type": "string", "enum": ["white", "yellow", "red", "green", "blue", "none"]},
        "reason": {"type": "string"},
    },
    "required": ["label", "confidence", "mark_visible", "mark_colour", "reason"],
    "additionalProperties": False,
}

# Stand-in wording so --dry-run and the tests work before eval/prompts exists.
# A real run must name its prompt files; these are never sent to the API.
PLACEHOLDER_PASS1 = {"system": "", "user": "PLACEHOLDER pass 1 prompt. The image is {width} x {height} pixels."}
PLACEHOLDER_PASS2 = {"system": "", "user": "PLACEHOLDER pass 2 prompt."}


# ---------------------------------------------------------------------------
# Prompts
# ---------------------------------------------------------------------------

USER_SEPARATOR = "---USER---"


def load_prompt(path: Path) -> dict:
    """Read a prompt file into {"system", "user"}.

    .json: an object with "system" and/or "user" strings.
    anything else: plain text. If it has a line reading ---USER---, the text
    above is the system prompt and the text below is the user message;
    otherwise all of it is the user message, placed after the image.
    {width} and {height} in the user text become the image's pixel size."""
    text = Path(path).read_text()
    if Path(path).suffix == ".json":
        data = json.loads(text)
        return {"system": data.get("system", ""), "user": data.get("user", "")}
    if USER_SEPARATOR in text:
        system, user = text.split(USER_SEPARATOR, 1)
        return {"system": system.strip(), "user": user.strip()}
    return {"system": "", "user": text.strip()}


def parse_named_prompts(values: list[str] | None) -> dict[str, dict]:
    """--pass1-prompt name=path (repeatable). A bare path is named by its file stem."""
    prompts = {}
    for v in values or []:
        name, _, path = v.partition("=") if "=" in v else (Path(v).stem, "", v)
        prompts[name] = load_prompt(Path(path))
    return prompts


def fill(text: str, width: int, height: int) -> str:
    return text.replace("{width}", str(width)).replace("{height}", str(height))


# ---------------------------------------------------------------------------
# Request bodies
# ---------------------------------------------------------------------------

def image_block(jpeg: bytes) -> dict:
    return {
        "type": "image",
        "source": {"type": "base64", "media_type": "image/jpeg", "data": base64.standard_b64encode(jpeg).decode()},
        # A tile that is too large fails loudly instead of being shrunk.
        "transformations": {"oversized_image": "error"},
    }


def _request(model: str, effort: str, prompt: dict, content: list[dict], schema: dict, fallbacks: bool) -> dict:
    kwargs = {
        "model": model,
        "max_tokens": MAX_TOKENS,
        "output_config": {"effort": effort, "format": {"type": "json_schema", "schema": schema}},
        "messages": [{"role": "user", "content": content}],
    }
    if prompt.get("system"):
        kwargs["system"] = prompt["system"]
    if fallbacks and model in MODELS_WITH_FALLBACKS:
        kwargs["betas"] = [FALLBACK_BETA]
        kwargs["fallbacks"] = "default"
    return kwargs


def build_pass1_request(model: str, effort: str, prompt: dict, jpeg: bytes, width: int, height: int,
                        fallbacks: bool = True) -> dict:
    if max(width, height) > TILE_MAX_SIDE:
        raise ValueError(f"tile is {width} x {height}; the limit is {TILE_MAX_SIDE} px a side")
    content = [image_block(jpeg), {"type": "text", "text": fill(prompt["user"], width, height)}]
    return _request(model, effort, prompt, content, PASS1_SCHEMA, fallbacks)


def build_pass2_request(model: str, effort: str, prompt: dict, close_jpeg: bytes, context_jpeg: bytes,
                        fallbacks: bool = True) -> dict:
    content = [image_block(close_jpeg), image_block(context_jpeg),
               {"type": "text", "text": fill(prompt["user"], VERIFY_CROP_SIDE, VERIFY_CROP_SIDE)}]
    return _request(model, effort, prompt, content, PASS2_SCHEMA, fallbacks)


def send(client, kwargs: dict):
    """Fallbacks are a beta feature, so those requests go through the beta endpoint."""
    if "betas" in kwargs:
        return client.beta.messages.create(**kwargs)
    return client.messages.create(**kwargs)


# ---------------------------------------------------------------------------
# Pass 2 crops
# ---------------------------------------------------------------------------

def _window(centre: float, side: int, total: int) -> tuple[int, int]:
    """A span of `side` pixels centred as nearly as the image allows."""
    side = min(side, total)
    start = int(round(centre - side / 2))
    start = max(0, min(start, total - side))
    return start, start + side


def _jpeg(im: Image.Image) -> bytes:
    buf = io.BytesIO()
    im.save(buf, format="JPEG", quality=CROP_JPEG_QUALITY, subsampling=0)
    return buf.getvalue()


def verify_crops(tile: Image.Image, candidate: dict) -> tuple[bytes, bytes]:
    """The close crop (448 x 448 at twice native size) and the context crop
    (1024 x 1024 native, or the whole tile if it is smaller) for a candidate."""
    cx = candidate["x"] + candidate["width"] / 2
    cy = candidate["y"] + candidate["height"] / 2
    native = VERIFY_CROP_SIDE // VERIFY_CROP_SCALE
    x0, x1 = _window(cx, native, tile.width)
    y0, y1 = _window(cy, native, tile.height)
    close = tile.crop((x0, y0, x1, y1)).resize(
        ((x1 - x0) * VERIFY_CROP_SCALE, (y1 - y0) * VERIFY_CROP_SCALE), Image.BICUBIC)
    x0, x1 = _window(cx, CONTEXT_CROP_SIDE, tile.width)
    y0, y1 = _window(cy, CONTEXT_CROP_SIDE, tile.height)
    context = tile.crop((x0, y0, x1, y1))
    return _jpeg(close), _jpeg(context)


def candidates_to_verify(prediction: dict) -> list[int]:
    """Indexes of the candidates above "low", highest confidence first, at most four."""
    rank = {"high": 0, "medium": 1}
    indexed = [(rank[c.get("confidence")], i) for i, c in enumerate(prediction.get("candidates") or [])
               if c.get("confidence") in rank and scoring._box(c) is not None]
    return [i for _, i in sorted(indexed)[:MAX_VERIFY_CANDIDATES]]


# ---------------------------------------------------------------------------
# Replies and cost
# ---------------------------------------------------------------------------

def usage_dict(response) -> dict:
    u = getattr(response, "usage", None)
    get = lambda name: int(getattr(u, name, 0) or 0)  # noqa: E731
    return {"input_tokens": get("input_tokens"), "output_tokens": get("output_tokens"),
            "cache_creation_input_tokens": get("cache_creation_input_tokens"),
            "cache_read_input_tokens": get("cache_read_input_tokens")}


def cost_of(usage: dict, prices: tuple[float, float]) -> float:
    pin, pout = prices
    return (usage["input_tokens"] * pin
            + usage["cache_creation_input_tokens"] * pin * CACHE_WRITE_MULTIPLIER
            + usage["cache_read_input_tokens"] * pin * CACHE_READ_MULTIPLIER
            + usage["output_tokens"] * pout) / 1_000_000


def parse_reply(response) -> tuple[dict | None, str | None]:
    """(parsed JSON, None) or (None, error name). Always check stop_reason
    before the content: a refusal or a cut-off reply has no usable JSON."""
    stop = getattr(response, "stop_reason", None)
    if stop == "refusal":
        return None, "refused"
    if stop == "max_tokens":
        return None, "truncated"
    text = next((b.text for b in (getattr(response, "content", None) or []) if getattr(b, "type", None) == "text"), None)
    if text is None:
        return None, "unreadable: no text block"
    try:
        data = json.loads(text)
    except json.JSONDecodeError as e:
        return None, f"unreadable: {e.msg}"
    if not isinstance(data, dict):
        return None, "unreadable: not an object"
    return data, None


def served_by_fallback(response) -> bool:
    iterations = getattr(getattr(response, "usage", None), "iterations", None) or []
    return any(getattr(e, "type", None) == "fallback_message" for e in iterations)


def visual_tokens(width: int, height: int) -> int:
    return min(math.ceil(width / VISUAL_TOKEN_PIXELS) * math.ceil(height / VISUAL_TOKEN_PIXELS), MAX_VISUAL_TOKENS)


def text_tokens(prompt: dict) -> int:
    return (len(prompt.get("system", "")) + len(prompt.get("user", ""))) // 3 + TEXT_OVERHEAD_TOKENS


PASS2_IMAGE_TOKENS = visual_tokens(VERIFY_CROP_SIDE, VERIFY_CROP_SIDE) + visual_tokens(CONTEXT_CROP_SIDE, CONTEXT_CROP_SIDE)


def estimate(labels: dict[str, dict], ids: list[str], pass1: dict[str, dict], pass2: dict | None,
             prices: tuple[float, float]) -> dict:
    """Expected and worst-case dollars for the run, before anything is sent."""
    pin, pout = prices
    expected = worst = 0.0
    requests = 0
    for prompt in pass1.values():
        for i in ids:
            tin = visual_tokens(labels[i]["width"], labels[i]["height"]) + text_tokens(prompt)
            expected += (tin * pin + ASSUMED_OUTPUT_TOKENS_PASS1 * pout) / 1e6
            worst += (tin * pin + MAX_TOKENS * pout) / 1e6
            requests += 1
            if pass2:
                tin2 = PASS2_IMAGE_TOKENS + text_tokens(pass2)
                expected += ASSUMED_PASS2_REQUESTS_PER_IMAGE * (tin2 * pin + ASSUMED_OUTPUT_TOKENS_PASS2 * pout) / 1e6
                worst += MAX_VERIFY_CANDIDATES * (tin2 * pin + MAX_TOKENS * pout) / 1e6
    return {"pass1_requests": requests, "expected_dollars": round(expected, 4), "worst_case_dollars": round(worst, 4)}


class Budget:
    """Tracks spend against the cap. A request must reserve its worst-case
    cost before it is sent, so the total can never pass the cap."""

    def __init__(self, max_dollars: float):
        self.max_dollars = max_dollars
        self.spent = 0.0
        self.reserved = 0.0
        self.exhausted = False
        self._lock = threading.Lock()

    def reserve(self, worst_case: float) -> bool:
        with self._lock:
            if self.spent + self.reserved + worst_case > self.max_dollars:
                self.exhausted = True
                return False
            self.reserved += worst_case
            return True

    def settle(self, worst_case: float, actual: float) -> None:
        with self._lock:
            self.reserved -= worst_case
            self.spent += actual


# ---------------------------------------------------------------------------
# Fake client for --dry-run and the tests
# ---------------------------------------------------------------------------

class FakeClient:
    """Stands in for anthropic.Anthropic. Answers from the labels with seeded
    noise, checks each request has the shape the spec asks for, and never
    touches the network."""

    def __init__(self, labels: dict[str, dict] | None = None, image_root: Path | None = None, seed: int = 0):
        self.seed = seed
        self.output_tokens = 300  # reported per reply; tests raise it to exercise the cap
        self.calls: list[dict] = []
        self._by_hash: dict[str, dict] = {}
        self._lock = threading.Lock()
        for label in (labels or {}).values():
            path = Path(image_root or ".") / label["file"]
            if path.exists():
                self._by_hash[hashlib.sha256(path.read_bytes()).hexdigest()] = label
        self.messages = SimpleNamespace(create=self._create)
        self.beta = SimpleNamespace(messages=SimpleNamespace(create=self._create))

    def _roll(self, key: str) -> float:
        digest = hashlib.sha256(f"{self.seed}|{key}".encode()).digest()
        return int.from_bytes(digest[:8], "big") / 2 ** 64

    @staticmethod
    def check_shape(kwargs: dict) -> None:
        for banned in ("thinking", "temperature", "top_p", "top_k", "tool_choice"):
            if banned in kwargs:
                raise AssertionError(f"request must not set {banned}")
        if kwargs.get("max_tokens") != MAX_TOKENS:
            raise AssertionError("max_tokens must be 8000")
        oc = kwargs.get("output_config") or {}
        if oc.get("effort") not in EFFORTS:
            raise AssertionError("output_config.effort must be set explicitly")
        if (oc.get("format") or {}).get("type") != "json_schema":
            raise AssertionError("output_config.format must be a json_schema")
        if ("fallbacks" in kwargs) != ("betas" in kwargs):
            raise AssertionError("fallbacks and the fallback beta go together")
        images = [b for b in kwargs["messages"][0]["content"] if b.get("type") == "image"]
        if not images:
            raise AssertionError("request has no image")
        for b in images:
            if b.get("transformations") != {"oversized_image": "error"}:
                raise AssertionError("every image block must set transformations.oversized_image to error")

    def _create(self, **kwargs):
        self.check_shape(kwargs)
        with self._lock:
            self.calls.append(kwargs)
        content = kwargs["messages"][0]["content"]
        images = [b for b in content if b["type"] == "image"]
        raw = base64.standard_b64decode(images[0]["source"]["data"])
        key = hashlib.sha256(raw).hexdigest()
        input_tokens = TEXT_OVERHEAD_TOKENS
        for b in images:
            with Image.open(io.BytesIO(base64.standard_b64decode(b["source"]["data"]))) as im:
                input_tokens += visual_tokens(im.width, im.height)
        if len(images) == 1:
            answer = self._pass1(key)
        else:
            answer = self._pass2(key)
        return SimpleNamespace(
            model=kwargs["model"], stop_reason="end_turn", stop_details=None,
            content=[SimpleNamespace(type="text", text=json.dumps(answer))],
            usage=SimpleNamespace(input_tokens=input_tokens, output_tokens=self.output_tokens,
                                  cache_creation_input_tokens=0, cache_read_input_tokens=0, iterations=None))

    def _pass1(self, key: str) -> dict:
        label = self._by_hash.get(key)
        roll = self._roll(key)
        candidates = []
        queens = [q for q in (label or {}).get("queens", []) if q.get("visible_fraction", 1) >= 0.5]
        if queens:
            q = queens[0]
            box = {"x": int(q["x"]), "y": int(q["y"]), "width": int(q["width"]), "height": int(q["height"])}
            if roll < 0.7:
                candidates.append({**box, "kind": "queen", "confidence": "high" if roll < 0.4 else "medium",
                                   "reason": "long tapered abdomen past the wing tips"})
            elif roll < 0.85:
                candidates.append({**box, "kind": "unsure", "confidence": "low", "reason": "larger bee, partly hidden"})
        elif roll < 0.1:
            candidates.append({"x": 10, "y": 10, "width": 60, "height": 30, "kind": "queen", "confidence": "medium",
                               "reason": "large bee"})
        return {"view": "bees_on_comb", "comb": "brood", "candidates": candidates}

    def _pass2(self, key: str) -> dict:
        roll = self._roll("verify|" + key)
        if roll < 0.6:
            label, conf = "queen", "high"
        elif roll < 0.8:
            label, conf = "cannot_tell", "low"
        else:
            label, conf = "worker", "medium"
        return {"label": label, "confidence": conf, "mark_visible": False, "mark_colour": "none",
                "reason": "dry run"}


# ---------------------------------------------------------------------------
# The run
# ---------------------------------------------------------------------------

def run_image(client, label: dict, image_path: Path, *, model: str, effort: str, pass1: dict, pass2: dict | None,
              prices: tuple[float, float], budget: Budget, fallbacks: bool) -> dict | None:
    """Both passes for one image under one prompt. Returns the prediction, or
    None if the budget ran out before pass 1 could be sent."""
    pin, pout = prices
    jpeg = image_path.read_bytes()
    with Image.open(io.BytesIO(jpeg)) as opened:
        tile = opened.convert("RGB")
    totals = {"input_tokens": 0, "output_tokens": 0, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0}
    result: dict = {"requests": 0, "dollars": 0.0, "fallback_used": False}
    started = time.monotonic()

    def call(kwargs: dict, input_estimate: int):
        worst = (input_estimate * pin + MAX_TOKENS * pout) / 1e6
        if not budget.reserve(worst):
            return None, "budget"
        actual = 0.0
        try:
            response = send(client, kwargs)
        except Exception as e:
            # A bad or unpermitted key fails every request the same way: stop the run.
            if type(e).__name__ in ("AuthenticationError", "PermissionDeniedError"):
                raise
            # Anything else (rate limit after the SDK's retries, timeout, 400 for an
            # oversized image, ...) is recorded against this image and the run goes on.
            return None, f"{type(e).__name__}: {str(e)[:200]}"
        else:
            usage = usage_dict(response)
            actual = cost_of(usage, prices)
            for k in totals:
                totals[k] += usage[k]
            result["requests"] += 1
            result["fallback_used"] = result["fallback_used"] or served_by_fallback(response)
            return parse_reply(response)
        finally:
            budget.settle(worst, actual)
            result["dollars"] += actual

    data, error = call(build_pass1_request(model, effort, pass1, jpeg, tile.width, tile.height, fallbacks),
                       visual_tokens(tile.width, tile.height) + text_tokens(pass1))
    if error == "budget":
        return None
    if error:
        result.update({"error": error, "candidates": []})
    else:
        result.update({"view": data.get("view"), "comb": data.get("comb"),
                       "candidates": [c for c in (data.get("candidates") or []) if isinstance(c, dict)]})
        if pass2:
            for index in candidates_to_verify(result):
                candidate = result["candidates"][index]
                close, context = verify_crops(tile, candidate)
                vdata, verror = call(build_pass2_request(model, effort, pass2, close, context, fallbacks),
                                     PASS2_IMAGE_TOKENS + text_tokens(pass2))
                if verror == "budget":
                    result["pass2_incomplete"] = True
                    break
                candidate["verify"] = vdata if vdata is not None else {"error": verror}
    result["seconds"] = round(time.monotonic() - started, 2)
    result["usage"] = totals
    result["dollars"] = round(result["dollars"], 6)
    return result


def make_real_client(timeout: float):
    import anthropic  # imported here so --dry-run and the tests never need credentials
    return anthropic.Anthropic(timeout=timeout)


def run(args: argparse.Namespace, client=None) -> dict:
    labels_path = Path(args.labels).resolve()
    labels = scoring.load_labels(labels_path)
    image_root = Path(args.image_root).resolve() if args.image_root else labels_path.parent
    ids = sorted(labels)
    if args.limit is not None:
        ids = ids[: args.limit]

    pass1 = parse_named_prompts(args.pass1_prompt)
    pass2 = load_prompt(Path(args.pass2_prompt)) if args.pass2_prompt else None
    if args.dry_run:
        pass1 = pass1 or {"placeholder": PLACEHOLDER_PASS1}
        if pass2 is None and not args.no_pass2:
            pass2 = PLACEHOLDER_PASS2
    if args.no_pass2:
        pass2 = None

    if args.model in PRICES and args.price_in is None and args.price_out is None:
        prices = PRICES[args.model]
    elif args.price_in is not None and args.price_out is not None:
        prices = (args.price_in, args.price_out)
    else:
        raise SystemExit(f"no price known for {args.model}; pass both --price-in and --price-out (dollars per million tokens)")

    # --- The spend gate. Nothing below this block runs for real without it. ---
    if not args.dry_run:
        problems = []
        if not args.confirm_spend:
            problems.append("--confirm-spend is missing")
        if args.max_dollars is None or args.max_dollars <= 0:
            problems.append("--max-dollars must be given and above zero")
        if not pass1:
            problems.append("no --pass1-prompt given (the built-in placeholder is for --dry-run only)")
        if pass2 is None and not args.no_pass2:
            problems.append("no --pass2-prompt given (or pass --no-pass2 to measure pass 1 alone)")
        if problems:
            raise SystemExit("refusing to call the API: " + "; ".join(problems) + ". Use --dry-run to rehearse for free.")
    est = estimate(labels, ids, pass1, pass2, prices)
    cap = args.max_dollars if args.max_dollars is not None else float("inf")
    print(f"{len(ids)} images x {len(pass1)} prompt variant(s) on {args.model} at effort {args.effort}: "
          f"expected about ${est['expected_dollars']:.2f}, worst case ${est['worst_case_dollars']:.2f}"
          + ("" if args.dry_run else f", cap ${cap:.2f}"), file=sys.stderr)
    if not args.dry_run and est["expected_dollars"] > cap:
        raise SystemExit(f"refusing to start: the expected cost ${est['expected_dollars']:.2f} is above "
                         f"--max-dollars {cap:.2f}. Raise the cap or lower --limit.")

    if client is None:
        client = FakeClient(labels, image_root, args.seed) if args.dry_run else make_real_client(args.timeout)
    budget = Budget(cap)

    out_path = Path(args.out).resolve()
    out_path.parent.mkdir(parents=True, exist_ok=True)
    predictions: dict[str, dict[str, dict]] = {}
    if args.resume and out_path.exists():
        predictions = json.loads(out_path.read_text()).get("variants", {})

    started = time.monotonic()
    try:
        for name, prompt in pass1.items():
            variant = f"{name}@{args.model}@{args.effort}"
            done = predictions.setdefault(variant, {})
            todo = [i for i in ids if i not in done or done[i].get("error")]

            def work(image_id: str):
                if budget.exhausted:
                    return image_id, None
                return image_id, run_image(client, labels[image_id], image_root / labels[image_id]["file"],
                                           model=args.model, effort=args.effort, pass1=prompt, pass2=pass2,
                                           prices=prices, budget=budget, fallbacks=not args.no_fallbacks)

            with ThreadPoolExecutor(max_workers=max(args.concurrency, 1)) as pool:
                for image_id, result in pool.map(work, todo):
                    if result is not None:
                        done[image_id] = result
    finally:
        wall = time.monotonic() - started
        summary = summarise_run(predictions, budget, est, args, wall)
        out_path.write_text(json.dumps({"run": summary, "variants": predictions}, indent=1) + "\n")

    report = {
        "run": summary,
        "pass1": scoring.score(labels, predictions, stage="pass1", iou_threshold=args.iou, centre_margin=args.centre_margin),
        "final": scoring.score(labels, predictions, stage="final", iou_threshold=args.iou, centre_margin=args.centre_margin)
        if pass2 else None,
    }
    if args.report_dir:
        write_report(Path(args.report_dir).resolve(), report, args)
    return report


def summarise_run(predictions: dict, budget: Budget, est: dict, args: argparse.Namespace, wall: float) -> dict:
    per_variant = {}
    for variant, preds in predictions.items():
        done = [p for p in preds.values()]
        ok = [p for p in done if not p.get("error")]
        n = len(done)
        per_variant[variant] = {
            "images": n,
            "errors": n - len(ok),
            "requests": sum(p.get("requests", 0) for p in done),
            "dollars": round(sum(p.get("dollars", 0.0) for p in done), 4),
            "cents_per_image": round(100 * sum(p.get("dollars", 0.0) for p in done) / n, 3) if n else None,
            "seconds_per_image": round(sum(p.get("seconds", 0.0) for p in done) / n, 2) if n else None,
            "input_tokens": sum(p.get("usage", {}).get("input_tokens", 0) for p in done),
            "output_tokens": sum(p.get("usage", {}).get("output_tokens", 0) for p in done),
            "served_by_fallback": sum(1 for p in done if p.get("fallback_used")),
        }
    return {
        "dry_run": bool(args.dry_run),
        "model": args.model,
        "effort": args.effort,
        "labels": str(Path(args.labels).resolve()),
        "max_dollars": args.max_dollars,
        "estimate": est,
        # In a dry run this is what the fake client's token counts would have cost; nothing was spent.
        "dollars_this_invocation": round(budget.spent, 4),
        "stopped_by_budget": budget.exhausted,
        "wall_seconds": round(wall, 1),
        "variants": per_variant,
        "note": "Cost uses the requested model's prices. If served_by_fallback is above zero, those "
                "requests were billed at the fallback model's rates and the figure is approximate.",
    }


def write_report(report_dir: Path, report: dict, args: argparse.Namespace) -> None:
    report_dir.mkdir(parents=True, exist_ok=True)
    stem = f"{args.model}_{args.effort}" + ("_dryrun" if args.dry_run else "")
    (report_dir / f"{stem}.json").write_text(json.dumps(report, indent=1) + "\n")
    run_info = report["run"]
    lines = [f"# Run: {args.model}, effort {args.effort}" + (" (DRY RUN, fake client, numbers mean nothing)" if args.dry_run else ""),
             "",
             f"Labels: {run_info['labels']}",
             "",
             "| Variant | Images | Errors | Requests | Dollars | Cents per image | Seconds per image | Served by fallback |",
             "|---|---|---|---|---|---|---|---|"]
    for variant, v in run_info["variants"].items():
        lines.append(f"| {variant} | {v['images']} | {v['errors']} | {v['requests']} | {v['dollars']:.2f} "
                     f"| {v['cents_per_image']} | {v['seconds_per_image']} | {v['served_by_fallback']} |")
    if run_info["stopped_by_budget"]:
        lines += ["", "The run stopped early because the next request could have passed --max-dollars. "
                      "Rerun with --resume and a higher cap to finish it."]
    lines += ["", "## Pass 1 alone", "", scoring.to_markdown(report["pass1"]).split("\n", 2)[2]]
    if report["final"]:
        lines += ["", "## After pass 2 (final verdict)", "", scoring.to_markdown(report["final"]).split("\n", 2)[2]]
    (report_dir / f"{stem}.md").write_text("\n".join(lines) + "\n")


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--labels", required=True, help="labels.json written by degrade.py")
    p.add_argument("--image-root", help="folder the labels' image paths are under (default: the labels file's folder)")
    p.add_argument("--out", required=True, help="where to write the predictions JSON")
    p.add_argument("--report-dir", help="also write the scored report here (e.g. report/)")
    p.add_argument("--pass1-prompt", action="append", metavar="NAME=PATH",
                   help="a pass 1 prompt variant; repeat for several side by side")
    p.add_argument("--pass2-prompt", metavar="PATH", help="the pass 2 prompt")
    p.add_argument("--no-pass2", action="store_true", help="measure pass 1 alone")
    p.add_argument("--model", default=DEFAULT_MODEL, help=f"model id (default: {DEFAULT_MODEL})")
    p.add_argument("--effort", choices=EFFORTS, default=DEFAULT_EFFORT, help=f"output_config.effort (default: {DEFAULT_EFFORT})")
    p.add_argument("--no-fallbacks", action="store_true", help="do not send the refusal-fallback beta and field")
    p.add_argument("--limit", type=int, help="only the first N image ids")
    p.add_argument("--concurrency", type=int, default=4, help="images in flight at once (default: 4)")
    p.add_argument("--timeout", type=float, default=120.0, help="seconds before a request is abandoned (default: 120)")
    p.add_argument("--resume", action="store_true", help="keep answers already in --out and only run what is missing or errored")
    p.add_argument("--confirm-spend", action="store_true", help="required for a real run: yes, spend API money")
    p.add_argument("--max-dollars", type=float, help="required for a real run: stop before the run could cost more than this")
    p.add_argument("--dry-run", action="store_true", help="use a fake client; costs nothing")
    p.add_argument("--price-in", type=float, help="dollars per million input tokens, for a model not in the table")
    p.add_argument("--price-out", type=float, help="dollars per million output tokens, for a model not in the table")
    p.add_argument("--iou", type=float, default=scoring.DEFAULT_IOU)
    p.add_argument("--centre-margin", type=float, default=0.0)
    p.add_argument("--seed", type=int, default=0, help="seed for the fake client in --dry-run")
    return p


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    report = run(args)
    info = report["run"]
    word = "would have cost about" if args.dry_run else "spent"
    print(f"{'DRY RUN: ' if args.dry_run else ''}{word} ${info['dollars_this_invocation']:.2f} "
          f"in {info['wall_seconds']} s; predictions in {Path(args.out).resolve()}", file=sys.stderr)
    for variant, v in info["variants"].items():
        print(f"  {variant}: {v['images']} images, {v['cents_per_image']} cents and {v['seconds_per_image']} s per image, "
              f"{v['errors']} errors", file=sys.stderr)
    if info["stopped_by_budget"]:
        print("stopped early: the next request could have passed --max-dollars", file=sys.stderr)
    print(scoring.to_markdown(report["final"] or report["pass1"], list_ids=False))
    return 2 if info["stopped_by_budget"] else 0


if __name__ == "__main__":
    sys.exit(main())
