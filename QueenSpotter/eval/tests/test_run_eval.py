import base64
import http.server
import io
import json
import threading

import pytest
from PIL import Image

import degrade
import run_eval


@pytest.fixture(scope="module")
def tiles(dataset, tmp_path_factory):
    out = tmp_path_factory.mktemp("tiles")
    assert degrade.main(["--manifest", str(dataset["manifest"]), "--out", str(out), "--seed", "1"]) == 0
    return out


def args_for(tiles, tmp_path, *extra):
    return run_eval.build_parser().parse_args(
        ["--labels", str(tiles / "labels.json"), "--out", str(tmp_path / "pred.json"), *extra])


def test_refuses_to_spend_without_both_flags(tiles, tmp_path, monkeypatch):
    def boom(*a, **k):
        raise AssertionError("a real client must never be built in these tests")
    monkeypatch.setattr(run_eval, "make_real_client", boom)
    prompt = tmp_path / "p1.txt"
    prompt.write_text("Find the queen.")
    cases = [
        [],
        ["--confirm-spend"],
        ["--max-dollars", "5"],
        ["--confirm-spend", "--max-dollars", "0"],
        ["--confirm-spend", "--max-dollars", "5"],                                     # no prompts
        ["--confirm-spend", "--max-dollars", "5", "--pass1-prompt", f"a={prompt}"],     # no pass 2 prompt
        ["--max-dollars", "5", "--pass1-prompt", f"a={prompt}", "--no-pass2"],          # no confirmation
    ]
    for extra in cases:
        with pytest.raises(SystemExit) as e:
            run_eval.run(args_for(tiles, tmp_path, *extra))
        assert "refusing to call the API" in str(e.value)
    assert not (tmp_path / "pred.json").exists()


def test_refuses_when_the_estimate_is_above_the_cap(tiles, tmp_path, monkeypatch):
    monkeypatch.setattr(run_eval, "make_real_client", lambda *a: pytest.fail("must not build a client"))
    prompt = tmp_path / "p1.txt"
    prompt.write_text("Find the queen.")
    with pytest.raises(SystemExit) as e:
        run_eval.run(args_for(tiles, tmp_path, "--confirm-spend", "--max-dollars", "0.01",
                              "--pass1-prompt", f"a={prompt}", "--no-pass2"))
    assert "expected cost" in str(e.value)


def test_unknown_model_needs_prices(tiles, tmp_path):
    with pytest.raises(SystemExit) as e:
        run_eval.run(args_for(tiles, tmp_path, "--dry-run", "--model", "some-future-model"))
    assert "--price-in" in str(e.value)


def test_dry_run_end_to_end(tiles, tmp_path):
    report = run_eval.run(args_for(tiles, tmp_path, "--dry-run", "--report-dir", str(tmp_path / "report")))
    saved = json.loads((tmp_path / "pred.json").read_text())
    (variant,) = saved["variants"]
    assert variant == "placeholder@claude-opus-5-5@medium"
    preds = saved["variants"][variant]
    assert len(preds) == 10 and not any(p.get("error") for p in preds.values())
    info = report["run"]
    assert info["dry_run"] and not info["stopped_by_budget"]
    v = info["variants"][variant]
    assert v["images"] == 10 and v["requests"] >= 10 and v["dollars"] > 0 and v["cents_per_image"] > 0
    # Every medium or high candidate went to pass 2 and carries its answer.
    for p in preds.values():
        for c in p["candidates"]:
            assert ("verify" in c) == (c["confidence"] in ("medium", "high"))
    # Each request is timed the way the app times its own: one locate per
    # image, then a verify per candidate checked, in the order they were sent.
    for p in preds.values():
        timings = p["request_timings"]
        assert len(timings) == p["requests"]
        assert timings[0]["pass"] == "locate" and all(t["pass"] == "verify" for t in timings[1:])
        for t in timings:
            assert 0 <= t["sent"] <= t["finished"] and t["seconds"] >= 0
            assert t["input_tokens"] > 0 and "failure" not in t
    p1 = report["pass1"]["variants"][variant]["conditions"]["all"]["centre"]
    assert p1["queen_images"] == 7 and p1["no_queen_images"] == 3
    assert 0 < p1["recall"] <= 1
    final = report["final"]["variants"][variant]["conditions"]["all"]["centre"]
    assert final["recall"] <= p1["recall"]
    md = (tmp_path / "report" / "claude-opus-5-5_medium_dryrun.md").read_text()
    assert "DRY RUN" in md and "After pass 2" in md
    # The saved file feeds straight back into score.py.
    import score
    assert score.main(["--labels", str(tiles / "labels.json"), "--predictions", str(tmp_path / "pred.json"), "--quiet"]) == 0


def test_request_shape_matches_the_spec(tiles, tmp_path):
    labels = json.loads((tiles / "labels.json").read_text())["images"]
    client = run_eval.FakeClient(labels, tiles)
    prompt = tmp_path / "p1.txt"
    prompt.write_text("You look for queen bees.\n---USER---\nTile is {width} x {height}.")
    run_eval.run(args_for(tiles, tmp_path, "--dry-run", "--pass1-prompt", f"v1={prompt}", "--effort", "low"), client=client)
    first = next(c for c in client.calls if len([b for b in c["messages"][0]["content"] if b["type"] == "image"]) == 1)
    assert first["model"] == "claude-opus-5-5" and first["max_tokens"] == 8000
    assert first["system"] == "You look for queen bees."
    assert first["output_config"] == {"effort": "low", "format": {"type": "json_schema", "schema": run_eval.PASS1_SCHEMA}}
    assert first["betas"] == ["server-side-fallback-2026-07-01"] and first["fallbacks"] == "default"
    assert set(first) == {"model", "max_tokens", "output_config", "messages", "system", "betas", "fallbacks"}
    image, text = first["messages"][0]["content"]
    assert image["transformations"] == {"oversized_image": "error"}
    assert image["source"]["media_type"] == "image/jpeg"
    with Image.open(io.BytesIO(base64.standard_b64decode(image["source"]["data"]))) as im:
        assert text["text"] == f"Tile is {im.width} x {im.height}."
        assert max(im.size) <= 1792
    second = next(c for c in client.calls if len(c["messages"][0]["content"]) == 5)
    assert [b["text"] for b in second["messages"][0]["content"][:4:2]] == ["Image 1:", "Image 2:"]
    sizes = []
    for block in second["messages"][0]["content"][1:4:2]:
        with Image.open(io.BytesIO(base64.standard_b64decode(block["source"]["data"]))) as im:
            sizes.append(im.size)
    assert sizes[0] == (448, 448)
    assert sizes[1] == (1024, 1024)
    assert second["output_config"]["format"]["schema"] == run_eval.PASS2_SCHEMA


def test_haiku_gets_no_fallbacks(tiles, tmp_path):
    labels = json.loads((tiles / "labels.json").read_text())["images"]
    client = run_eval.FakeClient(labels, tiles)
    run_eval.run(args_for(tiles, tmp_path, "--dry-run", "--model", "claude-haiku-5-5", "--limit", "2"), client=client)
    assert client.calls and all("betas" not in c and "fallbacks" not in c for c in client.calls)


def test_oversized_tile_is_refused_before_sending():
    with pytest.raises(ValueError):
        run_eval.build_pass1_request("claude-opus-5-5", "medium", run_eval.PLACEHOLDER_PASS1, b"x", 2000, 1000)


def test_budget_cap_stops_the_run_and_resume_finishes_it(tiles, tmp_path):
    labels = json.loads((tiles / "labels.json").read_text())["images"]
    prompt = tmp_path / "p1.txt"
    prompt.write_text("Find the queen.")
    common = ["--confirm-spend", "--pass1-prompt", f"a={prompt}", "--no-pass2", "--concurrency", "1"]
    # Each request reserves its worst case (about $0.17 on Opus) before it is sent. With
    # replies that really cost about $0.15 each, a $0.40 cap allows two and stops the third.
    client = run_eval.FakeClient(labels, tiles)
    client.output_tokens = 7000
    report = run_eval.run(args_for(tiles, tmp_path, *common, "--max-dollars", "0.40"), client=client)
    assert report["run"]["stopped_by_budget"]
    assert len(client.calls) == 2
    assert report["run"]["dollars_this_invocation"] <= 0.40
    done_first = len(json.loads((tmp_path / "pred.json").read_text())["variants"]["a@claude-opus-5-5@medium"])
    assert done_first == len(client.calls)
    client2 = run_eval.FakeClient(labels, tiles)
    report2 = run_eval.run(args_for(tiles, tmp_path, *common, "--max-dollars", "5", "--resume"), client=client2)
    assert not report2["run"]["stopped_by_budget"]
    assert len(client2.calls) == 10 - done_first
    assert len(json.loads((tmp_path / "pred.json").read_text())["variants"]["a@claude-opus-5-5@medium"]) == 10


def test_budget_never_passes_the_cap():
    b = run_eval.Budget(1.0)
    assert b.reserve(0.6)
    assert not b.reserve(0.6) and b.exhausted
    b.settle(0.6, 0.1)
    assert b.reserve(0.6)
    assert b.spent == pytest.approx(0.1)


def test_reply_parsing_and_cost():
    ns = run_eval.SimpleNamespace
    ok = ns(stop_reason="end_turn", content=[ns(type="thinking", thinking=""), ns(type="text", text='{"view": "too_far"}')])
    assert run_eval.parse_reply(ok) == ({"view": "too_far"}, None)
    assert run_eval.parse_reply(ns(stop_reason="refusal", content=[])) == (None, "refused")
    assert run_eval.parse_reply(ns(stop_reason="max_tokens", content=[ns(type="text", text='{"vi')])) == (None, "truncated")
    assert run_eval.parse_reply(ns(stop_reason="end_turn", content=[ns(type="text", text="not json")]))[1].startswith("unreadable")
    assert run_eval.parse_reply(ns(stop_reason="end_turn", content=[]))[1].startswith("unreadable")
    usage = {"input_tokens": 1_000_000, "output_tokens": 100_000, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0}
    assert run_eval.cost_of(usage, run_eval.PRICES["claude-opus-5-5"]) == pytest.approx(6.0)
    assert run_eval.visual_tokens(1792, 1792) == 4096
    # The spec's sum: six full tiles in, modest output, is roughly 12 to 15 cents on Opus 5.5.
    six = {"input_tokens": 6 * 4096 + 3000, "output_tokens": 2000, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0}
    assert 0.10 < run_eval.cost_of(six, run_eval.PRICES["claude-opus-5-5"]) < 0.20


def test_failed_request_is_recorded_and_scored_as_an_error(tiles, tmp_path):
    labels = json.loads((tiles / "labels.json").read_text())["images"]
    client = run_eval.FakeClient(labels, tiles)
    real = client.beta.messages.create
    count = {"n": 0}

    def flaky(**kwargs):
        count["n"] += 1
        if count["n"] == 1:
            raise TimeoutError("slow")
        return real(**kwargs)
    client.beta.messages.create = flaky
    report = run_eval.run(args_for(tiles, tmp_path, "--dry-run", "--no-pass2", "--concurrency", "1"), client=client)
    (variant,) = report["pass1"]["variants"]
    assert report["pass1"]["variants"][variant]["coverage"]["errors"] == 1
    assert report["run"]["variants"][variant]["errors"] == 1


def test_real_sdk_sends_the_expected_request_to_a_local_stub(tiles, monkeypatch):
    """The real Anthropic SDK, pointed at a server on localhost. No request
    leaves this machine. Proves the SDK accepts and sends every field."""
    import anthropic

    seen = {}

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            seen["path"] = self.path
            seen["headers"] = {k.lower(): v for k, v in self.headers.items()}
            seen["body"] = json.loads(self.rfile.read(int(self.headers["content-length"])))
            reply = json.dumps({
                "id": "msg_stub", "type": "message", "role": "assistant", "model": "claude-opus-5-5",
                "content": [{"type": "text", "text": json.dumps({"view": "bees_on_comb", "comb": "brood", "candidates": []})}],
                "stop_reason": "end_turn", "stop_sequence": None,
                "usage": {"input_tokens": 4200, "output_tokens": 50},
            }).encode()
            self.send_response(200)
            self.send_header("content-type", "application/json")
            self.send_header("content-length", str(len(reply)))
            self.end_headers()
            self.wfile.write(reply)

        def log_message(self, *a):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        for name in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_PROFILE", "ANTHROPIC_BASE_URL"):
            monkeypatch.delenv(name, raising=False)
        client = anthropic.Anthropic(api_key="test-key-not-real", base_url=f"http://127.0.0.1:{server.server_port}",
                                     max_retries=0, timeout=10)
        labels = json.loads((tiles / "labels.json").read_text())["images"]
        label = next(iter(labels.values()))
        jpeg = (tiles / label["file"]).read_bytes()
        kwargs = run_eval.build_pass1_request("claude-opus-5-5", "medium", {"system": "S", "user": "U {width}"},
                                              jpeg, label["width"], label["height"])
        response = run_eval.send(client, kwargs)
    finally:
        server.shutdown()
    assert run_eval.parse_reply(response) == ({"view": "bees_on_comb", "comb": "brood", "candidates": []}, None)
    assert run_eval.usage_dict(response)["input_tokens"] == 4200
    assert seen["path"].startswith("/v1/messages")
    assert seen["headers"]["anthropic-version"] == "2026-10-21"
    assert "server-side-fallback-2026-07-01" in seen["headers"]["anthropic-beta"]
    body = seen["body"]
    assert body["fallbacks"] == "default"
    assert body["max_tokens"] == 8000 and body["model"] == "claude-opus-5-5" and body["system"] == "S"
    assert body["output_config"]["effort"] == "medium"
    assert body["output_config"]["format"] == {"type": "json_schema", "schema": run_eval.PASS1_SCHEMA}
    image = body["messages"][0]["content"][0]
    assert image["transformations"] == {"oversized_image": "error"}
    assert image["source"]["type"] == "base64"
    for banned in ("thinking", "temperature", "tool_choice", "betas"):
        assert banned not in body


def test_schemas_are_the_app_s_own():
    """run_eval.py asks for the answer shape the app asks for: the schema
    files are written from the Swift package (PromptsMirrorTests)."""
    assert run_eval.PASS1_SCHEMA == json.loads((run_eval.PROMPTS_DIR / "pass1.schema.json").read_text())
    assert run_eval.PASS1_SCHEMA["properties"]["candidates"]["items"]["required"] == [
        "x", "y", "width", "height", "kind", "confidence", "reason"]
    assert run_eval.PASS2_SCHEMA["required"] == ["label", "confidence", "mark_visible", "mark_colour", "reason"]
    assert run_eval.PASS1_SCHEMA["additionalProperties"] is False
