# 14. Cerebras and Ollama in the app

Area: providers. Size: M. Needs: nothing (07 tells whether it is worth using). Spends: nothing.

## Why

The `llm-providers` skill sets a convention of four choices: Ollama, OpenRouter, Anthropic, Cerebras. The app has two of them. Cerebras is very fast, which matters when a person is standing over an open hive. Ollama on the home network costs nothing and is the natural way to test the app at a desk against printed photos.

## What changes

1. `LLMProvider` gains `.cerebras` and `.ollama`; `LLMBackend` gains `.cerebras(model:)` and `.ollama(baseURL:, model:)`.
2. Cerebras, as verified on 2026-12-05: `POST https://api.cerebras.ai/v1/chat/completions`, bearer key, model `qwen-3.8-27b`, images as data URLs in user messages only, strict `json_schema` response format, `reasoning_effort`. It shares most of its request shape with OpenRouter, so `OpenRouterRequests` is refactored into a `ChatCompletionsRequests` builder with a small per-provider options struct (URL, extra body fields, how cost is found, image limits).
3. Its limits shape the requests: at most 10 images per request on a paid key and 2 on a free one, so pass 2 (two crops) fits and pass 1 stays at one tile per request. The schema must stay within Cerebras's strict-mode limits; a test checks ours does.
4. Ollama: native `POST {base}/api/chat` with `stream: false`, `format` set to the schema, `images` as a base64 array, `options.num_ctx` raised from its 4096 default to fit a tile. No key. Token counts from `prompt_eval_count` and `eval_count`; cost is zero.
5. iOS needs two entries to reach a LAN server over plain HTTP: `NSLocalNetworkUsageDescription`, and an App Transport Security exception limited to local networking (`NSAllowsLocalNetworking`). Both go in `project.yml`.
6. Settings: the provider picker shows four choices; each has its own key (Keychain) or base URL, and model field. A "Test connection" button sends a tiny request and shows the result, including whether the model accepts images.
7. An honest label: when the provider is Ollama, the main screen shows "Home network only", because it will not work at the apiary.

## Where

`Core/Sources/QueenCore/Providers.swift`, new `ChatCompletionsRequests.swift` and `OllamaRequests.swift`, tests beside `OpenRouterRequestsTests.swift`, `App/KeyStore.swift`, `App/SpotterModel.swift`, `App/Views/SettingsView.swift`, `project.yml`.

## Done when

- Request and reply tests for both, against canned replies taken from each provider's docs: good answer, truncated, error body, wrong model.
- Existing OpenRouter and Anthropic tests pass unchanged after the refactor.
- One real call to each, made from a script with the user's keys, confirms the canned shapes. Until then the spec's own claim is "matches the docs", not "works".

## Risks

- A 27B model may not see the queen at all. This spec adds the option; spec 07 says whether to use it.
- Cerebras's image input is a preview feature and may change. Pin what was verified and the date in a comment.
