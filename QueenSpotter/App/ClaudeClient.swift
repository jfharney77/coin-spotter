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

/// The network half of talking to Claude: raw HTTPS to `POST /v1/messages`
/// (there is no official Swift SDK). `ClaudeRequests` in QueenCore builds each
/// request and reads each reply, including error statuses; this type only
/// moves bytes, sends pass 1's requests side by side, and holds requests in a
/// queue while there is no connection.
struct ClaudeClient: Sendable {
  /// One try at one request. Replaced in tests; the app uses URLSession.
  var transport: @Sendable (ClaudeRequest) async -> TransportOutcome = ClaudeClient.urlSession(.shared)

  /// Seconds between tries while there is no connection.
  var retryPause: TimeInterval = 3

  /// Sends one request and returns whatever the API answered, whatever the status.
  ///
  /// With no connection the request waits in a queue: it is retried every few
  /// seconds until `deadline`, and `onOffline` is called the first time it
  /// fails that way, so the wearer can be told "No signal". Cancelling the
  /// task ends the wait.
  ///
  /// Only "no connection" is retried. A request that timed out is a slow
  /// answer, not a missing network: sending it again would bill the same
  /// tile twice, and saying "No signal" would be untrue.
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
    var toldOffline = false
    while true {
      let outcome = await transport(request)
      // A cancelled scan's requests fail in whatever way the transport
      // reports cancellation; none of that is news about the network.
      if Task.isCancelled { throw ClaudeFailure.noConnection }
      switch outcome {
      case .reply(let reply):
        onReply?(reply)
        return reply
      case .timedOut:
        throw ClaudeFailure.timedOut
      case .failed(let message):
        throw ClaudeFailure.http(status: 0, message: message)
      case .offline:
        break
      }
      if !toldOffline {
        toldOffline = true
        onOffline?()
      }
      guard Date().addingTimeInterval(retryPause) < deadline else {
        throw ClaudeFailure.noConnection
      }
      try? await Task.sleep(nanoseconds: UInt64(retryPause * 1_000_000_000))
      if Task.isCancelled { throw ClaudeFailure.noConnection }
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
    let once = OnceFlag()
    let offline: @Sendable () -> Void = {
      if once.claim() { onOffline?() }
    }
    return await withTaskGroup(of: (Int, Result<ClaudeHTTPReply, ClaudeFailure>).self) { group in
      for (index, request) in requests.enumerated() {
        group.addTask {
          do {
            let reply = try await self.send(request, queueUntil: deadline, onOffline: offline, onReply: onReply)
            return (index, .success(reply))
          } catch {
            return (index, .failure((error as? ClaudeFailure) ?? .noConnection))
          }
        }
      }
      var results = [Result<ClaudeHTTPReply, ClaudeFailure>](
        repeating: .failure(.noConnection), count: requests.count)
      for await (index, result) in group {
        results[index] = result
      }
      return results
    }
  }

  // MARK: URLSession

  /// The real transport: one POST through `session`.
  static func urlSession(_ session: URLSession) -> @Sendable (ClaudeRequest) async -> TransportOutcome {
    { request in
      guard let url = URL(string: request.url) else { return .failed("bad URL") }
      var urlRequest = URLRequest(url: url)
      urlRequest.httpMethod = request.method
      urlRequest.timeoutInterval = request.timeout
      for (name, value) in request.headers {
        urlRequest.setValue(value, forHTTPHeaderField: name)
      }
      urlRequest.httpBody = request.body

      do {
        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else { return .failed("not an HTTP response") }
        return .reply(
          ClaudeHTTPReply(
            status: http.statusCode, body: data, retryAfter: http.value(forHTTPHeaderField: "retry-after")))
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
