import Foundation

// Request bodies and reply parsing for the Claude passes. No networking: the
// app's ClaudeClient sends a `ClaudeRequest` with URLSession and hands the
// status code and body back to the `parse` functions here.
//
// Shapes checked against the Messages API documentation on 2026-12-04
// (structured outputs, vision, coordinates and bounding boxes, refusals and
// fallback, errors, and the 2026-10-21 migration guide).

// MARK: - Cost

extension ClaudeModel {
  /// What the given usage cost on this model, in US dollars.
  ///
  /// An estimate for the Settings screen, not an invoice: when a refusal
  /// fallback answers in place of this model, the reply's tokens are still
  /// priced here at this model's rates.
  public func dollars(for usage: TokenUsage) -> Double {
    let input = Tuning.inputDollarsPerMillion[self] ?? 0
    let output = Tuning.outputDollarsPerMillion[self] ?? 0
    return (Double(usage.inputTokens) * input + Double(usage.outputTokens) * output)
      / Tuning.priceTokenUnit
  }
}

// MARK: - Request

/// One HTTPS request, ready to send as a POST.
public struct ClaudeRequest: Sendable, Equatable {
  /// Always `Tuning.apiURL`.
  public var url: String
  /// Always "POST".
  public var method: String
  public var headers: [String: String]
  /// The JSON body.
  public var body: Data
  /// Seconds before the transport should give up.
  public var timeout: TimeInterval

  public init(url: String, method: String, headers: [String: String], body: Data, timeout: TimeInterval) {
    self.url = url
    self.method = method
    self.headers = headers
    self.body = body
    self.timeout = timeout
  }
}

// MARK: - Replies

/// A parsed pass 1 reply for one tile.
public struct LocateReply: Sendable, Equatable {
  /// Candidates are in tile coordinates and lie inside the tile.
  public var result: LocateResult
  /// Candidates left out because their box was unusable (missing numbers, no
  /// size, or wholly outside the tile). Kept for the History screen and the
  /// evaluation; a steady non-zero count means the prompt needs work.
  public var droppedCandidates: Int
  public var usage: TokenUsage
  /// The model that wrote the answer. Differs from the one asked when a
  /// refusal fallback stepped in.
  public var servedBy: String?
}

/// A parsed pass 2 or dot confirmation reply.
public struct VerifyReply: Sendable, Equatable {
  public var result: VerifyResult
  public var usage: TokenUsage
  /// The model that wrote the answer. See `LocateReply.servedBy`.
  public var servedBy: String?
}

// MARK: - Building and parsing

public enum ClaudeRequests {

  // MARK: Headers

  /// The headers of every request.
  ///
  /// The fallback beta header goes only to models that support server-side
  /// fallback. It is sent together with the `fallbacks` body field or not at
  /// all, so the two cannot disagree.
  public static func headers(apiKey: String, model: ClaudeModel) -> [String: String] {
    var headers = [
      "content-type": "application/json",
      "x-api-key": apiKey,
      "anthropic-version": Tuning.apiVersion,
    ]
    if model.supportsFallbacks {
      headers["anthropic-beta"] = Tuning.fallbackBeta
    }
    return headers
  }

  // MARK: Pass 1 request

  /// Pass 1: one tile, asking for queen candidates with pixel boxes.
  ///
  /// - Parameters:
  ///   - tileJPEG: the tile as sent, unscaled.
  ///   - tileSize: its size in pixels. Claude is told this so it knows the
  ///     range its coordinates must fall in; pass the same size to `parseLocate`.
  public static func locate(
    apiKey: String, model: ClaudeModel, tileJPEG: Data, tileSize: PixelSize,
    effort: String = Tuning.effort
  ) -> ClaudeRequest {
    request(apiKey: apiKey, model: model,
            body: locateBody(model: model, tileJPEG: tileJPEG, tileSize: tileSize, effort: effort))
  }

  /// The pass 1 body as a JSON object.
  public static func locateBody(
    model: ClaudeModel, tileJPEG: Data, tileSize: PixelSize, effort: String = Tuning.effort
  ) -> [String: Any] {
    // The image goes before the text: the API documentation says Claude does
    // best with that order.
    let content: [[String: Any]] = [
      imageBlock(tileJPEG),
      textBlock(Prompts.locate + "\n\n" + Prompts.imageSizeLine(tileSize)),
    ]
    return body(model: model, content: content, schema: locateSchema, effort: effort)
  }

  // MARK: Pass 2 request

  /// Pass 2: one candidate, as a close crop (enlarged) and a context crop.
  public static func verify(
    apiKey: String, model: ClaudeModel, closeCropJPEG: Data, contextCropJPEG: Data,
    effort: String = Tuning.effort
  ) -> ClaudeRequest {
    request(apiKey: apiKey, model: model,
            body: verifyBody(model: model, closeCropJPEG: closeCropJPEG,
                             contextCropJPEG: contextCropJPEG, effort: effort))
  }

  /// The pass 2 body as a JSON object.
  public static func verifyBody(
    model: ClaudeModel, closeCropJPEG: Data, contextCropJPEG: Data, effort: String = Tuning.effort
  ) -> [String: Any] {
    // Each image has a label in front of it so the prompt can say "image 1"
    // and "image 2", as the API documentation suggests for several images.
    let content: [[String: Any]] = [
      textBlock(Prompts.imageLabel(1)), imageBlock(closeCropJPEG),
      textBlock(Prompts.imageLabel(2)), imageBlock(contextCropJPEG),
      textBlock(Prompts.verify),
    ]
    return body(model: model, content: content, schema: verifySchema, effort: effort)
  }

  // MARK: Dot confirmation request

  /// The fast path: one crop centred on a dot the phone found. The reply has
  /// the pass 2 shape; read it with `parseVerify`.
  public static func confirmDot(
    apiKey: String, model: ClaudeModel, cropJPEG: Data, effort: String = Tuning.effort
  ) -> ClaudeRequest {
    request(apiKey: apiKey, model: model,
            body: confirmDotBody(model: model, cropJPEG: cropJPEG, effort: effort))
  }

  /// The dot confirmation body as a JSON object.
  public static func confirmDotBody(
    model: ClaudeModel, cropJPEG: Data, effort: String = Tuning.effort
  ) -> [String: Any] {
    let content: [[String: Any]] = [imageBlock(cropJPEG), textBlock(Prompts.confirmDot)]
    return body(model: model, content: content, schema: verifySchema, effort: effort)
  }

  // MARK: Body parts

  /// The part of the body every request shares.
  ///
  /// There is deliberately no `thinking`, `temperature` or `tool_choice`
  /// field. API version 2026-10-21 rejects `temperature`, Opus 5.5 and Sonnet
  /// 5.5 reject forced tool use and `thinking: disabled`, and leaving
  /// `thinking` out gives adaptive thinking, steered by `effort`.
  static func body(
    model: ClaudeModel, content: [[String: Any]], schema: [String: Any], effort: String
  ) -> [String: Any] {
    var body: [String: Any] = [
      "model": model.id,
      "max_tokens": Tuning.maxTokens,
      "messages": [["role": "user", "content": content]],
      "output_config": [
        "effort": effort,
        "format": ["type": "json_schema", "schema": schema],
      ],
    ]
    // If a safety classifier declines a picture of bees by mistake, the API
    // retries on the model it recommends, inside the same request. Haiku has
    // no server-side fallback, so it gets neither the field nor the header.
    if model.supportsFallbacks {
      body["fallbacks"] = Tuning.fallbacks
    }
    return body
  }

  /// A base64 JPEG image block.
  ///
  /// `oversized_image: error` makes the API reject an image it would have to
  /// shrink (HTTP 400). Shrinking would throw away the detail the photo was
  /// taken for and would put Claude's pixel coordinates on a different scale
  /// from the tile, both without any sign that it had happened.
  static func imageBlock(_ jpeg: Data) -> [String: Any] {
    [
      "type": "image",
      "source": [
        "type": "base64",
        "media_type": "image/jpeg",
        "data": jpeg.base64EncodedString(),
      ],
      "transformations": ["oversized_image": Tuning.oversizedImage],
    ]
  }

  static func textBlock(_ text: String) -> [String: Any] {
    ["type": "text", "text": text]
  }

  static func request(apiKey: String, model: ClaudeModel, body: [String: Any]) -> ClaudeRequest {
    // The body holds only strings, numbers, arrays and dictionaries built in
    // this file, which JSONSerialization always accepts. Sorted keys make the
    // bytes repeatable, so the same input gives the same request.
    let data = try! JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    return ClaudeRequest(
      url: Tuning.apiURL, method: "POST",
      headers: headers(apiKey: apiKey, model: model),
      body: data, timeout: Tuning.requestTimeout)
  }

  // MARK: Schemas

  // Structured outputs need `additionalProperties: false` on every object.
  // Every property is listed as required: the API allows only a few optional
  // properties per request and puts required ones first, and a reply that
  // always has every key is simpler to read. Where "nothing" is a valid
  // answer the enum has a value for it ("none", an empty array).
  //
  // Numeric limits (`minimum`, `maximum`) are not supported in these schemas,
  // so boxes are checked against the tile after parsing instead.

  /// A JSON schema for a string that must be one of the given values.
  static func enumSchema(_ values: [String], _ description: String? = nil) -> [String: Any] {
    var schema: [String: Any] = ["type": "string", "enum": values]
    if let description { schema["description"] = description }
    return schema
  }

  static var confidenceSchema: [String: Any] { enumSchema(Confidence.allCases.reversed().map(\.rawValue)) }

  /// `reason` asks for one short sentence about what was seen. It must not ask
  /// for step-by-step reasoning: the API can refuse output fields that try to
  /// extract the model's thinking.
  static var reasonSchema: [String: Any] { [
    "type": "string",
    "description": "One short sentence naming what was seen.",
  ] }

  /// The pass 1 answer, as in the spec.
  static var locateSchema: [String: Any] { [
    "type": "object",
    "properties": [
      "view": enumSchema(ViewKind.allCases.map(\.rawValue)),
      "comb": enumSchema(CombKind.allCases.map(\.rawValue)),
      "candidates": [
        "type": "array",
        "items": [
          "type": "object",
          "properties": [
            "x": ["type": "integer", "description": "Left edge, in pixels of the image."],
            "y": ["type": "integer", "description": "Top edge, in pixels of the image."],
            "width": ["type": "integer", "description": "In pixels."],
            "height": ["type": "integer", "description": "In pixels."],
            "kind": enumSchema(CandidateKind.allCases.map(\.rawValue)),
            "confidence": confidenceSchema,
            "reason": reasonSchema,
          ],
          "required": ["x", "y", "width", "height", "kind", "confidence", "reason"],
          "additionalProperties": false,
        ],
      ],
    ],
    "required": ["view", "comb", "candidates"],
    "additionalProperties": false,
  ] }

  /// The two schemas as files for `eval/prompts/`, so `run_eval.py` asks for
  /// the answer shape the app asks for. `PromptsMirrorTests` writes them on
  /// request and fails when a file there differs.
  public static var schemaMirror: [(file: String, schema: [String: Any])] {
    [
      ("pass1.schema.json", locateSchema),
      ("pass2.schema.json", verifySchema),
    ]
  }

  /// A schema as the text of its mirror file: sorted keys, so the file does
  /// not change from run to run.
  public static func schemaFileText(_ schema: [String: Any]) -> String {
    let data =
      (try? JSONSerialization.data(withJSONObject: schema, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    return String(decoding: data, as: UTF8.self) + "\n"
  }

  /// What `mark_colour` holds when there is no mark or its colour cannot be
  /// named. A plain enum value keeps the schema free of nullable types.
  static let noMarkColour = "none"

  /// The pass 2 answer. Keys match `VerifyResult`.
  static var verifySchema: [String: Any] { [
    "type": "object",
    "properties": [
      "label": enumSchema(VerifyLabel.allCases.map(\.rawValue)),
      "confidence": confidenceSchema,
      "mark_visible": ["type": "boolean"],
      "mark_colour": enumSchema(MarkColour.paints.map(\.rawValue) + [noMarkColour]),
      "reason": reasonSchema,
    ],
    "required": ["label", "confidence", "mark_visible", "mark_colour", "reason"],
    "additionalProperties": false,
  ] }

  // MARK: Parsing replies

  /// Reads a pass 1 reply.
  ///
  /// - Parameters:
  ///   - status: the HTTP status code.
  ///   - body: the response body, whatever the status.
  ///   - tileSize: the size passed to `locate`.
  ///   - retryAfter: the `retry-after` response header, if there was one.
  /// - Throws: `ClaudeFailure`.
  public static func parseLocate(
    status: Int, body: Data, tileSize: PixelSize, retryAfter: String? = nil
  ) throws -> LocateReply {
    let (text, envelope) = try answerText(status: status, body: body, retryAfter: retryAfter)
    return try locateReply(
      fromAnswer: text, tileSize: tileSize, usage: envelope.tokenUsage, servedBy: envelope.model)
  }

  /// The provider-independent half of reading a pass 1 reply: `text` is the
  /// JSON the model wrote, however it was wrapped on the wire.
  static func locateReply(
    fromAnswer text: String, tileSize: PixelSize, usage: TokenUsage, servedBy: String?
  ) throws -> LocateReply {
    let raw = try decodeAnswer(RawLocate.self, from: text)

    // Without a view the app cannot tell a usable tile from a useless one,
    // and there is no neutral value to fall back on, so the reply is unusable.
    guard let view = ViewKind(rawValue: normalised(raw.view)) else {
      throw ClaudeFailure.unreadable("unknown view \"\(raw.view)\"")
    }
    // The comb only feeds the honey frame hint, so an unknown value becomes
    // "unclear" and the candidates are kept.
    let comb = raw.comb.flatMap { CombKind(rawValue: normalised($0)) } ?? .unclear

    var candidates: [LocateCandidate] = []
    var dropped = 0
    for item in raw.candidates {
      guard let candidate = item.value.flatMap({ locateCandidate($0, in: tileSize) }) else {
        dropped += 1
        continue
      }
      candidates.append(candidate)
    }
    return LocateReply(
      result: LocateResult(view: view, comb: comb, candidates: candidates),
      droppedCandidates: dropped,
      usage: usage, servedBy: servedBy)
  }

  /// Reads a pass 2 or dot confirmation reply. Parameters as for `parseLocate`.
  /// - Throws: `ClaudeFailure`.
  public static func parseVerify(
    status: Int, body: Data, retryAfter: String? = nil
  ) throws -> VerifyReply {
    let (text, envelope) = try answerText(status: status, body: body, retryAfter: retryAfter)
    return try verifyReply(fromAnswer: text, usage: envelope.tokenUsage, servedBy: envelope.model)
  }

  /// The provider-independent half of reading a pass 2 reply.
  static func verifyReply(fromAnswer text: String, usage: TokenUsage, servedBy: String?) throws -> VerifyReply {
    let raw = try decodeAnswer(RawVerify.self, from: text)

    // An unknown label becomes "cannot tell": it claims nothing, so it can
    // never produce a wrong "queen".
    let label = VerifyLabel(rawValue: normalised(raw.label)) ?? .cannotTell
    let markVisible = raw.mark_visible ?? false
    // "none", an unknown colour and "any" (a setting, never a paint) all mean
    // no colour. A colour without a visible mark is dropped as well.
    let colour = raw.mark_colour.flatMap { MarkColour(rawValue: normalised($0)) }
    let markColour = colour.flatMap { markVisible && MarkColour.paints.contains($0) ? $0 : nil }

    let result = VerifyResult(
      label: label, confidence: confidence(raw.confidence),
      markVisible: markVisible, markColour: markColour, reason: raw.reason ?? "")
    return VerifyReply(result: result, usage: usage, servedBy: servedBy)
  }

  /// Token counts from a reply body, or zero when it has none.
  ///
  /// The `parse` functions return usage on success. Call this when they throw
  /// `truncated`, `unreadable` or `refused`, because those replies used tokens
  /// too and the running total should include them. Error bodies (non-200)
  /// have no usage and give zero.
  public static func usage(fromReply body: Data) -> TokenUsage {
    (try? JSONDecoder().decode(Envelope.self, from: body))?.tokenUsage ?? .zero
  }

  /// The `retry-after` header as seconds. The API sends a whole number of
  /// seconds; anything else gives nil.
  public static func retryAfterSeconds(_ header: String?) -> TimeInterval? {
    guard let header, let seconds = TimeInterval(header.trimmingCharacters(in: .whitespaces)),
      seconds >= 0
    else { return nil }
    return seconds
  }

  // MARK: Parsing steps

  /// Turns a status code and body into the JSON text Claude wrote, or throws
  /// the failure that explains why there is none.
  static func answerText(
    status: Int, body: Data, retryAfter: String?
  ) throws -> (text: String, envelope: Envelope) {
    guard status == 200 else {
      throw failure(status: status, body: body, retryAfter: retryAfter)
    }
    guard let envelope = try? JSONDecoder().decode(Envelope.self, from: body) else {
      throw ClaudeFailure.unreadable("the reply is not a message")
    }
    // A refusal arrives as a normal 200 reply. Its content is empty or
    // partial and must not be read.
    if envelope.stop_reason == "refusal" { throw ClaudeFailure.refused }
    // Cut off at max_tokens: the JSON stops part way through. Reported apart
    // from "unreadable" because the cure is different (fewer candidates or a
    // higher limit, not a retry).
    if envelope.stop_reason == "max_tokens" { throw ClaudeFailure.truncated }
    // The answer is the text block. Thinking blocks and the `fallback` marker
    // block are skipped; after a fallback the answer comes last.
    guard let text = envelope.content?.last(where: { $0.type == "text" })?.text else {
      throw ClaudeFailure.unreadable("the reply has no text")
    }
    return (text, envelope)
  }

  /// Maps a non-200 status to a failure. See `ClaudeFailure` for the cases.
  static func failure(status: Int, body: Data, retryAfter: String?) -> ClaudeFailure {
    switch status {
    case 401, 403:
      return .badKey
    case 429, 529:
      // 529 is "overloaded": like a rate limit, the answer is to wait.
      return .rateLimited(retryAfter: retryAfterSeconds(retryAfter))
    case 504:
      // "timeout_error": it took too long on their side.
      return .timedOut
    default:
      let message = errorMessage(from: body)
      // An empty prepaid balance is documented as 402, but has also been
      // answered as a 400 that says so in its message.
      if message.lowercased().contains("credit balance is too low") {
        return .http(status: 402, message: message)
      }
      return .http(status: status, message: message)
    }
  }

  /// The `error.message` of an API error body. Some errors come from a proxy
  /// in front of the API and are not JSON, so this never fails.
  static func errorMessage(from body: Data) -> String {
    capped((try? JSONDecoder().decode(ErrorBody.self, from: body))?.error.message ?? "no details")
  }

  /// An error message cut to a length worth keeping on a scan's record. A
  /// provider may quote the whole request back.
  static func capped(_ message: String) -> String {
    message.count > Tuning.maxErrorMessageLength
      ? String(message.prefix(Tuning.maxErrorMessageLength)) + "..." : message
  }

  static func decodeAnswer<T: Decodable>(_ type: T.Type, from text: String) throws -> T {
    do {
      return try JSONDecoder().decode(type, from: Data(text.utf8))
    } catch {
      throw ClaudeFailure.unreadable("the answer is not the JSON asked for")
    }
  }

  /// One pass 1 candidate, or nil when its box is unusable.
  ///
  /// Claude's coordinates are approximate, and a bee at the border of a tile
  /// often gets a box that runs a few pixels over it. Such a box is trimmed to
  /// the tile. A box with no size, or wholly outside the tile, points at
  /// nothing and is dropped; keeping it would put a candidate in the wrong
  /// part of the photo once tile coordinates become photo coordinates.
  static func locateCandidate(_ raw: RawCandidate, in tileSize: PixelSize) -> LocateCandidate? {
    let reported = Box(x: raw.x, y: raw.y, width: raw.width, height: raw.height)
    guard let box = reported.clamped(to: tileSize) else { return nil }
    return LocateCandidate(
      x: box.x, y: box.y, width: box.width, height: box.height,
      // An unknown kind is still a bee Claude pointed at, so it stays, as "unsure".
      kind: raw.kind.flatMap { CandidateKind(rawValue: normalised($0)) } ?? .unsure,
      confidence: confidence(raw.confidence),
      reason: raw.reason ?? "")
  }

  /// A missing or unknown confidence counts as low, the least that can be claimed.
  static func confidence(_ raw: String?) -> Confidence {
    raw.flatMap { Confidence(rawValue: normalised($0)) } ?? .low
  }

  /// Enum values as Claude may write them, made comparable with ours.
  /// Structured outputs do not guarantee the capitalisation of enum values,
  /// so "Bees_On_Comb" or "Not a bee" must still match.
  static func normalised(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      .replacingOccurrences(of: " ", with: "_")
      .replacingOccurrences(of: "-", with: "_")
  }

  // MARK: Wire types

  // Property names below are the JSON keys, so no CodingKeys are needed.

  /// The parts of a Messages API reply this app reads.
  struct Envelope: Decodable {
    var model: String?
    var stop_reason: String?
    var content: [Block]?
    var usage: Usage?

    struct Block: Decodable {
      var type: String
      var text: String?
      /// On a `fallback` block: why the model before it declined.
      var trigger: Trigger?

      struct Trigger: Decodable {
        var category: String?
      }
    }

    struct Usage: Decodable {
      var input_tokens: Int?
      var output_tokens: Int?
      var cache_creation_input_tokens: Int?
      var cache_read_input_tokens: Int?
      /// One entry per attempt when a refusal fallback was in play.
      var iterations: [Lossy<Iteration>]?

      var input: Int {
        (input_tokens ?? 0) + (cache_creation_input_tokens ?? 0) + (cache_read_input_tokens ?? 0)
      }
    }

    /// One attempt in `usage.iterations`. `type` is `message` for an attempt
    /// that declined and `fallback_message` for the one that answered.
    struct Iteration: Decodable {
      var type: String?
      var input_tokens: Int?
      var output_tokens: Int?
      var cache_creation_input_tokens: Int?
      var cache_read_input_tokens: Int?

      var input: Int {
        (input_tokens ?? 0) + (cache_creation_input_tokens ?? 0) + (cache_read_input_tokens ?? 0)
      }
    }

    /// Refusal categories that are billed even when the model declined before
    /// writing anything (the API documentation's table, read 2026-12-04).
    static let billedRefusalCategories: Set<String> = ["bio", "frontier_llm", "reasoning_extraction"]

    /// Tokens to count towards the running total for this reply.
    ///
    /// Without a fallback these are the top-level counts. Cached input is
    /// reported apart from `input_tokens`; this app sets no cache points, but
    /// if any appear they are counted as input so the total is not understated.
    ///
    /// When a refusal fallback answered, the top-level counts describe only
    /// the attempt that produced the reply, and `usage.iterations` lists every
    /// attempt. The answering attempt is always counted. An attempt that
    /// declined is counted when it is billed: it wrote some output first, or
    /// its refusal category is one of the billed ones.
    var tokenUsage: TokenUsage {
      guard let usage else { return .zero }
      let attempts = (usage.iterations ?? []).compactMap(\.value)
      guard !attempts.isEmpty else {
        return TokenUsage(inputTokens: usage.input, outputTokens: usage.output_tokens ?? 0, requests: 1)
      }
      let declinedAreBilled = (content ?? []).contains { block in
        block.type == "fallback"
          && (block.trigger?.category).map(Self.billedRefusalCategories.contains) == true
      }
      var total = TokenUsage(requests: 1)
      for (index, attempt) in attempts.enumerated() {
        let answered = index == attempts.count - 1
        let output = attempt.output_tokens ?? 0
        guard answered || output > 0 || declinedAreBilled else { continue }
        total.inputTokens += attempt.input
        total.outputTokens += output
      }
      return total
    }
  }

  /// An API error body: `{"type": "error", "error": {"type": ..., "message": ...}}`.
  struct ErrorBody: Decodable {
    var error: Detail
    struct Detail: Decodable {
      var message: String
    }
  }

  /// Decodes to nil in place of failing, so one bad item in an array does not
  /// lose the others.
  struct Lossy<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws {
      value = try? T(from: decoder)
    }
  }

  /// Pass 1 as written by Claude, before enum values and boxes are checked.
  struct RawLocate: Decodable {
    var view: String
    var comb: String?
    var candidates: [Lossy<RawCandidate>]
  }

  struct RawCandidate: Decodable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var kind: String?
    var confidence: String?
    var reason: String?
  }

  /// Pass 2 as written by Claude.
  struct RawVerify: Decodable {
    var label: String
    var confidence: String?
    var mark_visible: Bool?
    var mark_colour: String?
    var reason: String?
  }
}
