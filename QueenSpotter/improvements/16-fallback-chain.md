# 16. Fallback chain

Area: providers. Size: S. Needs: nothing. Spends: nothing extra unless it fires.

## Why

A scan that fails on a provider error ends in "can't tell", with the wearer holding a frame of bees in the air. Rate limits, overloads and the odd refusal are routine. The Anthropic path has a server-side refusal fallback; the OpenRouter path has nothing. The app now holds keys for two providers and uses one.

## What changes

1. Settings gains an ordered list, "If that fails, try", of up to two more backends chosen from those with a key saved. Empty by default.
2. Which failures move to the next backend, per request, not per scan:
   - rate limited (429) when the retry-after is longer than 3 seconds,
   - overloaded or upstream error (5xx, 529),
   - refusal or content filter,
   - a reply that fails schema parsing twice,
   - a timeout.
   Never on a bad key or out-of-credit error: those are spoken once ("Check your API key") and the backend is skipped for the rest of the session.
3. A backend that fails three requests in a row is rested for 2 minutes, so each tile of each scan does not pay the timeout again.
4. On OpenRouter specifically, its own `models` array is used when the fallback is another OpenRouter model: one request, their routing, no extra latency.
5. The scan record lists which backend served each request. History shows "Answered by Sonnet 5.5 via OpenRouter after Opus was rate limited."
6. Mixed answers are allowed within a scan (tile 3 from the fallback), because each tile stands alone. Pass 2 uses the first backend in the chain that is not resting.
7. Spoken only when it costs time: "Slow connection, still looking." Never the provider names.

## Where

`Core/Sources/QueenCore/Providers.swift` (`BackendChain`, the failure classes, the rest timer with an injected clock), `App/ClaudeClient.swift` (walk the chain), `App/ScanPipeline.swift` (`ScanSettings.chain`, per-request `servedBy`), `SettingsView.swift`, `HistoryView.swift`.

## Done when

- Core tests: every failure kind maps to move-on or stop as listed; the rest timer opens and closes on the simulated clock.
- Pipeline test with a fake transport: first backend returns 529 for two tiles, the scan still ends with a verdict and the record shows both backends.
- With an empty chain, behaviour and requests are identical to today's.

## Risks

- A weaker fallback model can produce a confident wrong answer. The chain is the wearer's choice; show spec 07's score beside each model once it exists.
- Timeouts stack. With a 90 second request timeout a fallback is useless. When a chain is set, the first attempt's timeout drops to 20 seconds.
