import Foundation

// A second way to reach a model: OpenRouter, beside Anthropic's own API.
//
// `LLMRequests` is what the app calls. It builds each request and reads each
// reply for whichever provider is chosen, so the pipeline never needs to know
// which one it is talking to. The Anthropic shapes stay in `ClaudeRequests`;
// the OpenRouter shapes are in `OpenRouterRequests` below.
//
// OpenRouter shapes checked against its documentation on 2026-12-05 (chat
// completions, image inputs, structured outputs, reasoning tokens, errors,
// usage accounting) and its public model list.

// MARK: - Choice of provider

/// The services the app can send photos to.
public enum LLMProvider: String, Sendable, Hashable, Codable, CaseIterable {
  case anthropic
  case openRouter

  /// Name shown in Settings.
  public var displayName: String {
    switch self {
    case .anthropic: return "Anthropic"
    case .openRouter: return "OpenRouter"
    }
  }
}

/// A provider together with the model to ask for there.
public enum LLMBackend: Sendable, Hashable {
  case anthropic(ClaudeModel)
  /// `model` is an OpenRouter model id such as "anthropic/claude-opus-5.5".
  case openRouter(model: String)

  public var provider: LLMProvider {
    switch self {
    case .anthropic: return .anthropic
    case .openRouter: return .openRouter
    }
  }

  /// The `model` field of a request, also what History records.
  public var modelID: String {
    switch self {
    case .anthropic(let model): return model.id
    case .openRouter(let model): return model
    }
  }

  /// What the given usage cost, in US dollars.
  ///
  /// A cost the provider reported wins. Otherwise Anthropic usage is priced
  /// from the table in `Tuning`, and OpenRouter usage without a reported cost
  /// counts as zero, because its price depends on a model list the app does
  /// not carry.
  public func dollars(for usage: TokenUsage) -> Double {
    if let reported = usage.reportedDollars { return reported }
    switch self {
    case .anthropic(let model): return model.dollars(for: usage)
    case .openRouter: return 0
    }
  }
}

extension Tuning {
  /// OpenRouter's chat completions endpoint.
  public static let openRouterURL = "https://openrouter.ai/api/v1/chat/completions"
  /// Model asked for on OpenRouter unless the wearer types another.
  public static let openRouterDefaultModel = "anthropic/claude-opus-5.5"
}

// MARK: - What the app calls

/// Requests and reply parsing for whichever provider is chosen.
public enum LLMRequests {

  /// Pass 1: one tile, asking for queen candidates with pixel boxes.
  public static func locate(
    apiKey: String, backend: LLMBackend, tileJPEG: Data, tileSize: PixelSize
  ) -> ClaudeRequest {
    switch backend {
    case .anthropic(let model):
      return ClaudeRequests.locate(apiKey: apiKey, model: model, tileJPEG: tileJPEG, tileSize: tileSize)
    case .openRouter(let model):
      return OpenRouterRequests.locate(apiKey: apiKey, model: model, tileJPEG: tileJPEG, tileSize: tileSize)
    }
  }

  /// Pass 2: one candidate, as a close crop and a context crop.
  public static func verify(
    apiKey: String, backend: LLMBackend, closeCropJPEG: Data, contextCropJPEG: Data
  ) -> ClaudeRequest {
    switch backend {
    case .anthropic(let model):
      return ClaudeRequests.verify(
        apiKey: apiKey, model: model, closeCropJPEG: closeCropJPEG, contextCropJPEG: contextCropJPEG)
    case .openRouter(let model):
      return OpenRouterRequests.verify(
        apiKey: apiKey, model: model, closeCropJPEG: closeCropJPEG, contextCropJPEG: contextCropJPEG)
    }
  }

  /// The fast path: one crop centred on a dot the phone found.
  public static func confirmDot(apiKey: String, backend: LLMBackend, cropJPEG: Data) -> ClaudeRequest {
    switch backend {
    case .anthropic(let model):
      return ClaudeRequests.confirmDot(apiKey: apiKey, model: model, cropJPEG: cropJPEG)
    case .openRouter(let model):
      return OpenRouterRequests.confirmDot(apiKey: apiKey, model: model, cropJPEG: cropJPEG)
    }
  }

  /// Reads a pass 1 reply. Throws `ClaudeFailure`.
  public static func parseLocate(
    backend: LLMBackend, status: Int, body: Data, tileSize: PixelSize, retryAfter: String? = nil
  ) throws -> LocateReply {
    switch backend {
    case .anthropic:
      return try ClaudeRequests.parseLocate(status: status, body: body, tileSize: tileSize, retryAfter: retryAfter)
    case .openRouter:
      let answer = try OpenRouterRequests.answer(status: status, body: body, retryAfter: retryAfter)
      return try ClaudeRequests.locateReply(
        fromAnswer: answer.text, tileSize: tileSize, usage: answer.usage, servedBy: answer.model)
    }
  }

  /// Reads a pass 2 or dot confirmation reply. Throws `ClaudeFailure`.
  public static func parseVerify(
    backend: LLMBackend, status: Int, body: Data, retryAfter: String? = nil
  ) throws -> VerifyReply {
    switch backend {
    case .anthropic:
      return try ClaudeRequests.parseVerify(status: status, body: body, retryAfter: retryAfter)
    case .openRouter:
      let answer = try OpenRouterRequests.answer(status: status, body: body, retryAfter: retryAfter)
      return try ClaudeRequests.verifyReply(fromAnswer: answer.text, usage: answer.usage, servedBy: answer.model)
    }
  }

  /// Token counts (and reported cost) from a reply body, or zero when it has
  /// none. For replies the `parse` functions rejected: they were billed too.
  public static func usage(fromReply body: Data, backend: LLMBackend) -> TokenUsage {
    switch backend {
    case .anthropic: return ClaudeRequests.usage(fromReply: body)
    case .openRouter: return OpenRouterRequests.usage(fromReply: body)
    }
  }
}

// MARK: - OpenRouter

/// OpenRouter's chat completions shape (the OpenAI one) for the same three
/// questions `ClaudeRequests` asks.
///
/// What is different from the Anthropic path, and why it matters:
/// - There is no `oversized_image: error` guard. The tiles are cut to fit
///   Claude's limits, so a Claude model behind OpenRouter should see them
///   unshrunk, but OpenRouter's documentation does not say whether it or
///   another provider ever resizes images, and nothing would report it.
/// - There is no server-side refusal fallback.
/// - `provider.require_parameters` makes OpenRouter route only to a provider
///   that enforces the JSON schema. A model with no such provider is refused
///   with an error instead of answering in free text.
public enum OpenRouterRequests {

  public static func headers(apiKey: String) -> [String: String] {
    [
      "content-type": "application/json",
      "authorization": "Bearer \(apiKey)",
    ]
  }

  public static func locate(apiKey: String, model: String, tileJPEG: Data, tileSize: PixelSize) -> ClaudeRequest {
    let content: [[String: Any]] = [
      imagePart(tileJPEG),
      textPart(Prompts.locate + "\n\n" + Prompts.imageSizeLine(tileSize)),
    ]
    return request(
      apiKey: apiKey,
      body: body(model: model, content: content, schemaName: "locate", schema: ClaudeRequests.locateSchema))
  }

  public static func verify(
    apiKey: String, model: String, closeCropJPEG: Data, contextCropJPEG: Data
  ) -> ClaudeRequest {
    let content: [[String: Any]] = [
      textPart(Prompts.imageLabel(1)), imagePart(closeCropJPEG),
      textPart(Prompts.imageLabel(2)), imagePart(contextCropJPEG),
      textPart(Prompts.verify),
    ]
    return request(
      apiKey: apiKey,
      body: body(model: model, content: content, schemaName: "verify", schema: ClaudeRequests.verifySchema))
  }

  public static func confirmDot(apiKey: String, model: String, cropJPEG: Data) -> ClaudeRequest {
    let content: [[String: Any]] = [imagePart(cropJPEG), textPart(Prompts.confirmDot)]
    return request(
      apiKey: apiKey,
      body: body(model: model, content: content, schemaName: "verify", schema: ClaudeRequests.verifySchema))
  }

  /// The body every request shares.
  static func body(
    model: String, content: [[String: Any]], schemaName: String, schema: [String: Any]
  ) -> [String: Any] {
    var body: [String: Any] = [
      "model": model,
      "max_tokens": Tuning.maxTokens,
      "messages": [["role": "user", "content": content]],
      "response_format": [
        "type": "json_schema",
        "json_schema": ["name": schemaName, "strict": true, "schema": schema],
      ],
      "provider": ["require_parameters": true],
    ]
    // Effort is sent only to Claude models, where OpenRouter documents what it
    // maps to. With `require_parameters` on, sending it to a model that has no
    // reasoning setting would leave no provider able to take the request.
    if model.hasPrefix("anthropic/") {
      body["reasoning"] = ["effort": Tuning.effort]
    }
    return body
  }

  /// An image as a base64 data URL; OpenRouter does not need it hosted anywhere.
  static func imagePart(_ jpeg: Data) -> [String: Any] {
    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]]
  }

  static func textPart(_ text: String) -> [String: Any] {
    ["type": "text", "text": text]
  }

  static func request(apiKey: String, body: [String: Any]) -> ClaudeRequest {
    let data = try! JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    return ClaudeRequest(
      url: Tuning.openRouterURL, method: "POST", headers: headers(apiKey: apiKey),
      body: data, timeout: Tuning.requestTimeout)
  }

  // MARK: Replies

  struct Answer {
    var text: String
    var usage: TokenUsage
    var model: String?
  }

  /// Turns a status code and body into the JSON text the model wrote, or
  /// throws the failure that explains why there is none.
  static func answer(status: Int, body: Data, retryAfter: String?) throws -> Answer {
    guard status == 200 else { throw failure(status: status, body: body, retryAfter: retryAfter) }
    guard let envelope = try? JSONDecoder().decode(Envelope.self, from: body) else {
      throw ClaudeFailure.unreadable("the reply is not a chat completion")
    }
    // A failure part way through generation still arrives with status 200,
    // with the error in the body.
    if let error = envelope.error ?? envelope.choices?.first?.error {
      throw failure(
        status: error.code?.value ?? 0, message: error.message ?? "no details", retryAfter: retryAfter,
        limitSource: error.metadata?.limitSource)
    }
    guard let choice = envelope.choices?.first else {
      throw ClaudeFailure.unreadable("the reply has no choices")
    }
    if choice.finish_reason == "content_filter" || choice.message?.refusal != nil {
      throw ClaudeFailure.refused
    }
    if choice.finish_reason == "length" { throw ClaudeFailure.truncated }
    guard let content = choice.message?.content, !content.isEmpty else {
      throw ClaudeFailure.unreadable("the reply has no text")
    }
    return Answer(text: unfenced(content), usage: envelope.tokenUsage, model: envelope.model)
  }

  static func usage(fromReply body: Data) -> TokenUsage {
    (try? JSONDecoder().decode(Envelope.self, from: body))?.tokenUsage ?? .zero
  }

  static func failure(status: Int, body: Data, retryAfter: String?) -> ClaudeFailure {
    let error = (try? JSONDecoder().decode(Envelope.self, from: body))?.error
    return failure(
      status: status, message: error?.message ?? "no details", retryAfter: retryAfter,
      limitSource: error?.metadata?.limitSource)
  }

  /// OpenRouter's statuses: 401 is a bad key; 403 is a moderation or guardrail
  /// block, not a key problem, so it is reported with its message; 402 is no
  /// credit left; 408 is a timeout; 429 is a rate limit. A key whose own
  /// limit is used up can answer 402 or 403, and says which limit it was in
  /// `error.metadata.limit_source`.
  static func failure(
    status: Int, message: String, retryAfter: String?, limitSource: String? = nil
  ) -> ClaudeFailure {
    let message = ClaudeRequests.capped(message)
    switch limitSource {
    case "openrouter_key_limit", "openrouter_credits":
      return .http(status: 402, message: message)
    case "openrouter_in_flight_budget":
      // Too many requests at once for the credit left: waiting helps.
      return .rateLimited(retryAfter: ClaudeRequests.retryAfterSeconds(retryAfter))
    default:
      break
    }
    switch status {
    case 401:
      return .badKey
    case 408, 504:
      return .timedOut
    case 429:
      return .rateLimited(retryAfter: ClaudeRequests.retryAfterSeconds(retryAfter))
    default:
      return .http(status: status, message: message)
    }
  }

  /// Some models wrap JSON in a Markdown code fence even when given a schema.
  static func unfenced(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("```"), trimmed.hasSuffix("```"), trimmed.count > 6,
      let firstNewline = trimmed.firstIndex(of: "\n")
    else { return trimmed }
    let inner = trimmed[trimmed.index(after: firstNewline)..<trimmed.index(trimmed.endIndex, offsetBy: -3)]
    return inner.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  // MARK: Wire types

  /// The parts of a chat completion (or an error body) this app reads.
  struct Envelope: Decodable {
    var model: String?
    var choices: [Choice]?
    var usage: Usage?
    var error: ErrorDetail?

    struct Choice: Decodable {
      var finish_reason: String?
      var message: Message?
      var error: ErrorDetail?
    }

    struct Message: Decodable {
      var content: String?
      var refusal: String?
    }

    struct Usage: Decodable {
      var prompt_tokens: Int?
      var completion_tokens: Int?
      /// What the request cost in credits, which are US dollars.
      var cost: Double?
    }

    struct ErrorDetail: Decodable {
      var code: Code?
      var message: String?
      var metadata: Metadata?
    }

    /// Free-form on the wire, so nothing in it may fail the decoding.
    struct Metadata: Decodable {
      var limitSource: String?
      enum Keys: String, CodingKey { case limit_source }
      init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: Keys.self)
        limitSource = try? container?.decode(String.self, forKey: .limit_source)
      }
    }

    /// `error.code` is documented as a number; a string is tolerated.
    struct Code: Decodable {
      var value: Int?
      init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int.self) {
          value = number
        } else if let text = try? container.decode(String.self) {
          value = Int(text)
        }
      }
    }

    var tokenUsage: TokenUsage {
      guard let usage else { return .zero }
      return TokenUsage(
        inputTokens: usage.prompt_tokens ?? 0, outputTokens: usage.completion_tokens ?? 0,
        requests: 1, reportedDollars: usage.cost)
    }
  }
}
