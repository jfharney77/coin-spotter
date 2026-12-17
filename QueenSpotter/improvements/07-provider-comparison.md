# 07. Compare providers and models

Area: evaluation. Size: M. Needs: 01. Spends: yes, capped.

## Why

The app can now call any OpenRouter model, and the `llm-providers` skill adds Cerebras and Ollama. Nobody knows whether anything other than Claude Opus can see an 85 pixel queen. `run_eval.py` only speaks to the Anthropic API, so the question cannot be asked. The paid measurement in the original spec (package K) has also never been run.

## What changes

1. `run_eval.py` gets `--provider anthropic|openrouter|cerebras|ollama` and sends through the skill's `llm_client.complete()`, which already returns text, token counts and cost in one shape. The Anthropic path keeps its own code for the two things the common call lacks: the oversized-image error and refusal fallbacks.
2. The existing guards stay in force for every provider: `--confirm-spend`, `--max-dollars`, `--resume`, `--dry-run`. For OpenRouter the running total uses the cost each reply reports.
3. A run matrix in one file, `eval/matrix.toml`, so a comparison is a single command:
   - Anthropic direct: Opus 5.5, Sonnet 5.5, Haiku 5.5, at low and medium effort.
   - OpenRouter: the same three (to confirm the route changes nothing), plus two strong non-Claude vision models chosen from the models API at run time, filtered to those that accept images and enforce JSON schemas.
   - Cerebras `qwen-3.8-27b`: one tile per request, because its image input is in preview and limited per request.
   - Ollama: whatever vision model is installed locally, at no cost, as the floor.
4. Stages, each needing its own go-ahead:
   - Stage 1, about 3 dollars: 20 held-back images, every row of the matrix, pass 1 only. Drops any model that scores far below the rest.
   - Stage 2, up to 60 dollars: the survivors on the whole held-back split, both passes, three distances, with and without mesh.
5. The report: recall, false alarms, honest-uncertainty share, seconds and cents per scan, per row, with intervals, and one plain paragraph naming the default model and whether unmarked detection meets the 60 percent bar.

## Where

`eval/run_eval.py`, `eval/matrix.toml` (new), `eval/providers.py` (thin wrapper over a copy of the skill's `llm_client.py`), `eval/report/models.md`, tests with stubbed replies for each provider.

## Done when

- `--dry-run` runs the whole matrix for free and the report renders.
- Anthropic direct and the same model through OpenRouter agree within noise, or the report explains the gap.
- Stage 1 has run and its table is in the report. Stage 2 waits for approval.

## Risks

- Other models may shrink images before reading them. Spec 15 covers sizing; until it lands, note each model's documented limit beside its score.
- Prompts were written for Claude. A model that fails may be failing the wording. Do not tune prompts per model at this stage; record it and move on.
