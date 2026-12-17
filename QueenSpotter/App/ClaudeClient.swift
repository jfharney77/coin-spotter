import Foundation
import QueenCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// What came back from the API, unread. `ClaudeRequests.parseLocate` and
/// `parseVerify` take exactly these three values.
struct ClaudeHTTPReply: Sendable {
  var status: Int
  var body: Data
  /// The `retry-after` response header, if there was one.
  var retryAfter: String?
  /// The provider's name for this request, from its response headers.
  var requestID: String?
}

/// What one try at sending a request came to.
enum TransportOutcome: Sendable {
  /// The API answered, with whatever status.
  case reply(ClaudeHTTPReply)
  /// There is no connection: the request did not get through, so it is safe
  /// and useful to try again when the signal is back.
  case offline
  /// The request went out and no answer came in time. It may have been
  /// received and billed, so it is not sent again.
  case timedOut
  /// Anything else that stopped the request (TLS, a bad URL, cancellation).
  case failed(String)
}

/// How one request went, with its times on the client's clock.
struct SendTrace: Sendable {
  var result: Result<ClaudeHTTPReply, ClaudeFailure>
  /// When it was first sent.
  var started: TimeInterval
  /// When the answer arrived or the request was given up.
  var finished: TimeInterval
  /// Times it was tried. More than one means it waited for a connection, or
  /// was told the service was busy.
  var tries: Int
}

/// The network half of talking to Claude: raw HTTPS to `POST /v1/messages`
/// (there is no official Swift SDK). `ClaudeRequests` in QueenCore builds each
/// request and reads each reply, including error statuses; this type only
/// moves bytes, sends pass 1's requests side by side, and holds requests in a
/// queue while there is no connection.
struct ClaudeClient: Sendable {
  /// One try at one request. Replaced in tests; the app uses URLSession.
  var transport: @Sendable (ClaudeRequest) async -> TransportOutcome = ClaudeClient.urlSession(ClaudeClient.session)

  /// Seconds between tries while there is no connection.
  var retryPause: TimeInterval = 3

  /// Seconds before asking again after a "busy" answer that names no wait.
  var busyPause: TimeInterval = Tuning.busyRetryPause

  /// A session of the app's own: photos and answers are never written to a
  /// cache on the phone, no cookies are kept, and all of a photo's tiles can
  /// go out side by side.
  static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.httpShouldSetCookies = false
    configuration.httpMaximumConnectionsPerHost = Tuning.maxTiles
    return URLSession(configuration: configuration)
  }()

  /// The clock request times are read from. The pipeline sets its own, so a
  /// scan's times all come from one clock.
  var clock: @Sendable () -> TimeInterval = { Date().timeIntervalSinceReferenceDate }

  /// Sends one request and returns whatever the API answered, whatever the status.
  ///
  /// With no connection the request waits in a queue: it is retried every few
  /// seconds until `deadline`, and `onOffline` is called the first time it
  /// fails that way, so the wearer can be told "No signal". Cancelling the
  /// task ends the wait.
  ///
  /// A "busy" answer (429, 529 or another server error, none of them billed)
  /// is asked again up to `Tuning.maxBusyRetries` times, after the wait the
  /// reply names, as long as that is short and falls before the deadline. One
  /// overloaded tile would otherwise spoil a whole scan.
  ///
  /// A request that timed out is not retried. It is a slow answer, not a
  /// missing network: sending it again would bill the same tile twice, and
  /// saying "No signal" would be untrue.
  ///
  /// - Parameter onReply: called with every reply as it arrives, for the
  ///   running cost.
  /// - Throws: `ClaudeFailure.noConnection` when there was no connection up to
  ///   the deadline (or the task was cancelled), `.timedOut` when the request
  ///   ran out of time, `.http(status: 0, ...)` for any other transport error.
  func send(
    _ request: ClaudeRequest, queueUntil deadline: Date,
    onOffline: (@Sendable () -> Void)? = nil,
    onReply: (@Sendable (ClaudeHTTPReply) -> Void)? = nil
  ) async throws -> ClaudeHTTPReply {
    try await sendTraced(request, queueUntil: deadline, onOffline: onOffline, onReply: onReply).result.get()
  }

  /// `send`, returning how it went instead of throwing, with when the request
  /// was first sent, when it ended and how many times it was tried.
  func sendTraced(
    _ request: ClaudeRequest, queueUntil deadline: Date,
    onOffline: (@Sendable () -> Void)? = nil,
    onReply: (@Sendable (ClaudeHTTPReply) -> Void)? = nil
  ) async -> SendTrace {
    let started = clock()
    var tries = 0
    func ended(_ result: Result<ClaudeHTTPReply, ClaudeFailure>) -> SendTrace {
      SendTrace(result: result, started: started, finished: clock(), tries: tries)
    }
    var toldOffline = false
    var busyTries = 0
    while true {
      tries += 1
      let outcome = await transport(request)
      // Counted before anything else: a reply that came in as the scan was
      // dropped has been billed all the same.
      if case .reply(let reply) = outcome { onReply?(reply) }
      // A cancelled scan's requests fail in whatever way the transport
      // reports cancellation; none of that is news about the network.
      if Task.isCancelled { return ended(.failure(.noConnection)) }
      switch outcome {
      case .reply(let reply):
        guard busyTries < Tuning.maxBusyRetries, let pause = busyWait(reply, try: busyTries),
          Date().addingTimeInterval(pause) < deadline
        else { return ended(.success(reply)) }
        busyTries += 1
        try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
        if Task.isCancelled { return ended(.failure(.noConnection)) }
        continue
      case .timedOut:
        return ended(.failure(.timedOut))
      case .failed(let message):
        return ended(.failure(.http(status: 0, message: message)))
      case .offline:
        break
      }
      if !toldOffline {
        toldOffline = true
        onOffline?()
      }
      guard Date().addingTimeInterval(retryPause) < deadline else {
        return ended(.failure(.noConnection))
      }
      try? await Task.sleep(nanoseconds: UInt64(retryPause * 1_000_000_000))
      if Task.isCancelled { return ended(.failure(.noConnection)) }
    }
  }

  /// Seconds to wait before asking again after this reply, or nil when it is
  /// an answer, or an error that asking again will not mend.
  private func busyWait(_ reply: ClaudeHTTPReply, try count: Int) -> TimeInterval? {
    switch reply.status {
    case 429, 500, 502, 503, 529: break
    default: return nil
    }
    let asked = ClaudeRequests.retryAfterSeconds(reply.retryAfter)
    let wait = asked ?? busyPause * pow(2, Double(count))
    guard wait <= Tuning.maxBusyWait else { return nil }
    // The tiles of one photo are turned away together. A random quarter more
    // keeps them from all coming back at the same instant.
    return wait * Double.random(in: 1...1.25)
  }

  /// Asks the provider whether a key works. Free: see `KeyCheck.request`.
  func check(apiKey: String, backend: LLMBackend) async -> KeyCheck {
    switch await transport(KeyCheck.request(apiKey: apiKey, backend: backend)) {
    case .reply(let reply):
      return KeyCheck.parse(status: reply.status, body: reply.body, provider: backend.provider)
    case .offline: return .noConnection
    case .timedOut: return .failed("no answer came in time.")
    case .failed(let message): return .failed(message)
    }
  }

  /// Sends several requests at once (pass 1 sends one per tile) and returns
  /// their outcomes in the same order. They share one queue deadline, and
  /// `onOffline` is called at most once for the whole batch.
  func sendAll(
    _ requests: [ClaudeRequest], queueUntil deadline: Date,
    onOffline: (@Sendable () -> Void)? = nil,
    onReply: (@Sendable (ClaudeHTTPReply) -> Void)? = nil
  ) async -> [Result<ClaudeHTTPReply, ClaudeFailure>] {
    await sendAllTraced(requests, queueUntil: deadline, onOffline: onOffline, onReply: onReply).map(\.result)
  }

  /// `sendAll`, with each request's times.
  func sendAllTraced(
    _ requests: [ClaudeRequest], queueUntil deadline: Date,
    onOffline: (@Sendable () -> Void)? = nil,
    onReply: (@Sendable (ClaudeHTTPReply) -> Void)? = nil
  ) async -> [SendTrace] {
    let once = OnceFlag()
    let offline: @Sendable () -> Void = {
      if once.claim() { onOffline?() }
    }
    let now = clock()
    return await withTaskGroup(of: (Int, SendTrace).self) { group in
      for (index, request) in requests.enumerated() {
        group.addTask {
          (index, await self.sendTraced(request, queueUntil: deadline, onOffline: offline, onReply: onReply))
        }
      }
      var results = [SendTrace](
        repeating: SendTrace(result: .failure(.noConnection), started: now, finished: now, tries: 0),
        count: requests.count)
      for await (index, result) in group {
        results[index] = result
      }
      return results
    }
  }

  // MARK: URLSession

  /// The real transport: one request through `session`.
  static func urlSession(_ session: URLSession) -> @Sendable (ClaudeRequest) async -> TransportOutcome {
    { request in
      guard let url = URL(string: request.url) else { return .failed("bad URL") }
      var urlRequest = URLRequest(url: url)
      urlRequest.httpMethod = request.method
      urlRequest.timeoutInterval = request.timeout
      for (name, value) in request.headers {
        urlRequest.setValue(value, forHTTPHeaderField: name)
      }
      if !request.body.isEmpty { urlRequest.httpBody = request.body }

      do {
        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else { return .failed("not an HTTP response") }
        return .reply(
          ClaudeHTTPReply(
            status: http.statusCode, body: data, retryAfter: http.value(forHTTPHeaderField: "retry-after"),
            requestID: http.value(forHTTPHeaderField: "request-id")
              ?? http.value(forHTTPHeaderField: "x-request-id")))
      } catch {
        return outcome(for: error)
      }
    }
  }

  /// Sorts a URLSession error into "no connection" (queue and retry), "timed
  /// out" (a slow answer; do not resend) and everything else.
  static func outcome(for error: Error) -> TransportOutcome {
    guard let urlError = error as? URLError else {
      return .failed(error.localizedDescription)
    }
    switch urlError.code {
    case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
      .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
      return .offline
    case .timedOut:
      return .timedOut
    default:
      return .failed(urlError.localizedDescription)
    }
  }
}

/// A flag that can be claimed once, from any thread.
private final class OnceFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var claimed = false

  func claim() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if claimed { return false }
    claimed = true
    return true
  }
}
