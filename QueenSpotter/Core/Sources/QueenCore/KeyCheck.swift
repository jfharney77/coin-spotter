import Foundation

/// Tidying and sanity checks for what is typed or pasted into Settings.
public enum KeyText {

  /// An API key as it should be sent: no white space anywhere, no quotes
  /// round it, and no "Bearer " or "x-api-key:" copied along with it.
  public static func clean(_ text: String) -> String {
    var key = text.trimmingCharacters(in: .whitespacesAndNewlines)
    for prefix in ["x-api-key:", "authorization:", "bearer "] where key.lowercased().hasPrefix(prefix) {
      key = String(key.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    key = key.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`\u{201C}\u{201D}\u{2018}\u{2019}"))
    return String(key.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
  }

  /// What looks wrong with a key before it is ever sent, or nil. Only the
  /// other provider's key is called out: prefixes may change, so an
  /// unfamiliar key is not an error.
  public static func problem(with key: String, for provider: LLMProvider) -> String? {
    let key = clean(key)
    let isOpenRouter = key.hasPrefix("sk-or-"), isAnthropic = key.hasPrefix("sk-ant-")
    switch provider {
    case .anthropic where isOpenRouter:
      return "This looks like an OpenRouter key. Choose OpenRouter as the provider, or paste an Anthropic key."
    case .openRouter where isAnthropic:
      return "This looks like an Anthropic key. Choose Anthropic as the provider, or paste an OpenRouter key."
    default:
      return nil
    }
  }

  /// What looks wrong with an OpenRouter model id, or nil. Empty is fine: the
  /// default is used.
  public static func problem(withModel id: String) -> String? {
    let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !id.isEmpty else { return nil }
    let parts = id.split(separator: "/", omittingEmptySubsequences: false)
    if parts.count == 2, parts.allSatisfy({ !$0.isEmpty }), !id.contains(where: \.isWhitespace) { return nil }
    return "A model is written as maker/model, such as \(Tuning.openRouterDefaultModel)."
  }
}

/// What a test of the API key found.
public enum KeyCheck: Sendable, Hashable {
  /// The key works. `dollarsLeft` is what is left of a limit set on the key
  /// itself, when the provider says (OpenRouter).
  case works(dollarsLeft: Double?)
  /// The key works, but not for the chosen model.
  case modelUnavailable
  case rejected
  case noConnection
  case failed(String)

  public var sentence: String {
    switch self {
    case .works(let left?): return "The key works. \(String(format: "$%.2f", left)) left of its limit."
    case .works(nil): return "The key works."
    case .modelUnavailable: return "The key works, but not for this model. Choose another."
    case .rejected: return "The key was rejected. Check that all of it was copied."
    case .noConnection: return "No connection. Try again when there is a signal."
    case .failed(let why): return "The key could not be tested: \(why)"
    }
  }

  /// The free request that tests a key: the chosen model's entry from
  /// Anthropic, or OpenRouter's description of the key. Nothing is generated,
  /// so nothing is billed.
  public static func request(apiKey: String, backend: LLMBackend) -> ClaudeRequest {
    let key = KeyText.clean(apiKey)
    switch backend {
    case .anthropic(let model):
      return ClaudeRequest(
        url: "\(Tuning.modelsURL)/\(model.id)", method: "GET",
        headers: ["x-api-key": key, "anthropic-version": Tuning.apiVersion], body: Data(),
        timeout: Tuning.keyCheckTimeout)
    case .openRouter:
      return ClaudeRequest(
        url: Tuning.openRouterKeyURL, method: "GET", headers: ["authorization": "Bearer \(key)"], body: Data(),
        timeout: Tuning.keyCheckTimeout)
    }
  }

  /// Reads the answer to `request`.
  public static func parse(status: Int, body: Data, provider: LLMProvider) -> KeyCheck {
    switch status {
    case 200:
      struct Reply: Decodable {
        struct Key: Decodable { var limit_remaining: Double? }
        var data: Key?
      }
      guard provider == .openRouter else { return .works(dollarsLeft: nil) }
      return .works(dollarsLeft: (try? JSONDecoder().decode(Reply.self, from: body))?.data?.limit_remaining)
    case 401, 403:
      return .rejected
    case 404 where provider == .anthropic:
      return .modelUnavailable
    case 429, 500...:
      return .failed("the service is busy. Try again in a minute.")
    default:
      return .failed("error \(status).")
    }
  }
}

extension Tuning {
  /// OpenRouter's description of the key asking, free to call.
  public static let openRouterKeyURL = "https://openrouter.ai/api/v1/key"
}
