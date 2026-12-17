import Foundation
import QueenCore
import XCTest

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@testable import QueenPipeline

/// `ClaudeClient`'s queue and its reading of transport errors. No network:
/// the transport is a closure.
final class ClaudeClientTests: XCTestCase {

  private let request = ClaudeRequest(
    url: Tuning.apiURL, method: "POST", headers: [:], body: Data(), timeout: Tuning.requestTimeout)
  private let ok = ClaudeHTTPReply(status: 200, body: Data("{}".utf8), retryAfter: nil)

  private func client(_ outcomes: [TransportOutcome], calls: Locked<Int>) -> ClaudeClient {
    var client = ClaudeClient(transport: { _ in
      let index = calls.change { count -> Int in
        count += 1
        return count - 1
      }
      return outcomes[min(index, outcomes.count - 1)]
    })
    client.retryPause = 0.01
    return client
  }

  private func failure(_ body: () async throws -> ClaudeHTTPReply) async -> ClaudeFailure? {
    do {
      _ = try await body()
      return nil
    } catch {
      return error as? ClaudeFailure
    }
  }

  func testOnlyNoConnectionIsQueuedAndRetried() async throws {
    let calls = Locked(0), offline = Locked(0), replies = Locked(0)
    let client = client([.offline, .offline, .reply(ok)], calls: calls)
    let reply = try await client.send(
      request, queueUntil: Date().addingTimeInterval(5),
      onOffline: { offline.change { $0 += 1 } }, onReply: { _ in replies.change { $0 += 1 } })
    XCTAssertEqual(reply.status, 200)
    XCTAssertEqual(calls.get(), 3)
    XCTAssertEqual(offline.get(), 1, "No signal is reported once")
    XCTAssertEqual(replies.get(), 1)
  }

  func testATimeoutIsNotRetriedAndIsNotOffline() async {
    let calls = Locked(0), offline = Locked(0)
    let client = client([.timedOut, .reply(ok)], calls: calls)
    let failed = await failure {
      try await client.send(
        self.request, queueUntil: Date().addingTimeInterval(5), onOffline: { offline.change { $0 += 1 } })
    }
    XCTAssertEqual(failed, .timedOut)
    XCTAssertEqual(calls.get(), 1, "a request that may have been billed was sent again")
    XCTAssertEqual(offline.get(), 0)
  }

  func testOtherTransportErrorsFailOnce() async {
    let calls = Locked(0)
    let client = client([.failed("TLS"), .reply(ok)], calls: calls)
    let failed = await failure { try await client.send(self.request, queueUntil: Date().addingTimeInterval(5)) }
    XCTAssertEqual(failed, .http(status: 0, message: "TLS"))
    XCTAssertEqual(calls.get(), 1)
  }

  func testOfflinePastTheDeadlineIsNoConnection() async {
    let calls = Locked(0), offline = Locked(0)
    let client = client([.offline], calls: calls)
    // A deadline of now means one try and no queue (the dot check uses this).
    let failed = await failure {
      try await client.send(self.request, queueUntil: Date(), onOffline: { offline.change { $0 += 1 } })
    }
    XCTAssertEqual(failed, .noConnection)
    XCTAssertEqual(calls.get(), 1)
    XCTAssertEqual(offline.get(), 1)

    let queued = await failure { try await client.send(self.request, queueUntil: Date().addingTimeInterval(0.1)) }
    XCTAssertEqual(queued, .noConnection)
    XCTAssertGreaterThan(calls.get(), 2)
  }

  /// A cancelled scan's request does not report "no signal".
  func testCancellationDoesNotReportOffline() async {
    let offline = Locked(0)
    let client = ClaudeClient(transport: { _ in
      try? await Task.sleep(nanoseconds: 5_000_000_000)
      return .offline
    })
    let request = self.request
    let task = Task {
      try await client.send(
        request, queueUntil: Date().addingTimeInterval(60), onOffline: { offline.change { $0 += 1 } })
    }
    try? await Task.sleep(nanoseconds: 50_000_000)
    task.cancel()
    let result = await task.result
    if case .failure(let error) = result {
      XCTAssertEqual(error as? ClaudeFailure, .noConnection)
    } else {
      XCTFail("a cancelled send returned a reply")
    }
    XCTAssertEqual(offline.get(), 0)
  }

  func testSendAllKeepsOrderAndEachRequestsOwnFailure() async {
    let offline = Locked(0)
    var client = ClaudeClient(transport: { request in
      switch request.headers["n"] {
      case "0": return .timedOut
      case "1": return .reply(ClaudeHTTPReply(status: 429, body: Data(), retryAfter: "7"))
      case "2": return .offline
      default: return .offline
      }
    })
    client.retryPause = 0.01
    let requests = (0..<4).map { n in
      ClaudeRequest(url: Tuning.apiURL, method: "POST", headers: ["n": String(n)], body: Data(), timeout: 1)
    }
    let results = await client.sendAll(
      requests, queueUntil: Date().addingTimeInterval(0.05), onOffline: { offline.change { $0 += 1 } })
    XCTAssertEqual(results.count, 4)
    if case .failure(let failure) = results[0] { XCTAssertEqual(failure, .timedOut) } else { XCTFail("0") }
    if case .success(let reply) = results[1] {
      XCTAssertEqual(reply.status, 429)
      XCTAssertEqual(reply.retryAfter, "7")
    } else {
      XCTFail("1")
    }
    if case .failure(let failure) = results[2] { XCTAssertEqual(failure, .noConnection) } else { XCTFail("2") }
    if case .failure(let failure) = results[3] { XCTAssertEqual(failure, .noConnection) } else { XCTFail("3") }
    XCTAssertEqual(offline.get(), 1, "one No signal for the whole batch")
  }

  func testURLErrorsAreSortedIntoOfflineTimedOutAndOther() {
    func kind(_ code: URLError.Code) -> String {
      switch ClaudeClient.outcome(for: URLError(code)) {
      case .offline: return "offline"
      case .timedOut: return "timedOut"
      case .failed: return "failed"
      case .reply: return "reply"
      }
    }
    for code in [
      URLError.Code.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
      .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .callIsActive,
    ] {
      XCTAssertEqual(kind(code), "offline", "\(code)")
    }
    XCTAssertEqual(kind(.timedOut), "timedOut")
    for code in [URLError.Code.cancelled, .badServerResponse, .secureConnectionFailed, .badURL] {
      XCTAssertEqual(kind(code), "failed", "\(code)")
    }
    struct Other: Error {}
    if case .failed = ClaudeClient.outcome(for: Other()) {} else { XCTFail("a non-URL error") }
  }

  // MARK: Busy answers

  private func busy(_ status: Int, retryAfter: String? = nil) -> TransportOutcome {
    .reply(ClaudeHTTPReply(status: status, body: Data(), retryAfter: retryAfter))
  }

  func testABusyAnswerIsAskedAgain() async throws {
    for status in [429, 500, 502, 503, 529] {
      let calls = Locked(0)
      var client = client([busy(status), .reply(ok)], calls: calls)
      client.busyPause = 0.01
      let trace = await client.sendTraced(request, queueUntil: Date().addingTimeInterval(5))
      XCTAssertEqual(try trace.result.get().status, 200, "\(status)")
      XCTAssertEqual(trace.tries, 2)
    }
  }

  func testBusyForGoodIsReturnedAfterTheLastTry() async throws {
    let calls = Locked(0)
    var client = client([busy(529)], calls: calls)
    client.busyPause = 0.01
    let reply = try await client.send(request, queueUntil: Date().addingTimeInterval(5))
    XCTAssertEqual(reply.status, 529)
    XCTAssertEqual(calls.get(), 1 + Tuning.maxBusyRetries)
  }

  /// A wait that is too long, or ends after the deadline, is not started; nor
  /// is an error that asking again cannot mend.
  func testWhatIsNotAskedAgain() async throws {
    for (outcome, deadline) in [
      (busy(429, retryAfter: String(Int(Tuning.maxBusyWait) + 1)), 60.0), (busy(429, retryAfter: "2"), 1.0),
      (busy(429), 0.0), (busy(400), 60.0), (busy(401), 60.0), (busy(402), 60.0), (busy(504), 60.0),
    ] {
      let calls = Locked(0)
      _ = try await client([outcome], calls: calls).send(request, queueUntil: Date().addingTimeInterval(deadline))
      XCTAssertEqual(calls.get(), 1, "\(outcome)")
    }
  }

  func testKeyCheckReadsTheTransport() async {
    func check(_ outcome: TransportOutcome) async -> KeyCheck {
      await client([outcome], calls: Locked(0)).check(apiKey: "k", backend: .anthropic(.opus))
    }
    let results = [await check(.reply(ok)), await check(busy(401)), await check(.offline)]
    XCTAssertEqual(results, [.works(dollarsLeft: nil), .rejected, .noConnection])
    if case .failed = await check(.timedOut) {} else { XCTFail("timed out") }
  }
}
