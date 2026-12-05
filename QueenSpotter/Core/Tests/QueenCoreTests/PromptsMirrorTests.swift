import XCTest

@testable import QueenCore

/// The spec wants the prompts mirrored in `eval/prompts/` so the evaluation
/// runs the text the app ships. `Prompts.mirror` is that text; this test
/// writes the files on request and fails when the files there have drifted.
///
/// To write them: `QUEEN_PROMPTS_DIR=../eval/prompts swift test --filter PromptsMirrorTests`.
final class PromptsMirrorTests: XCTestCase {

  /// `QueenSpotter/eval/prompts`, found from this file's place in the package.
  private var evalPrompts: URL {
    URL(fileURLWithPath: #filePath)  // Core/Tests/QueenCoreTests/PromptsMirrorTests.swift
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("eval/prompts", isDirectory: true)
  }

  func testMirrorHoldsTheShippedPrompts() {
    let mirror = Prompts.mirror
    XCTAssertEqual(mirror.map(\.file), ["pass1.txt", "pass2.txt", "confirm_dot.txt"])
    // Filling the placeholders the way run_eval.py does gives the text ClaudeRequests sends.
    let size = PixelSize(width: 1792, height: 1500)
    let filled = mirror[0].text
      .replacingOccurrences(of: "{width}", with: "1792").replacingOccurrences(of: "{height}", with: "1500")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertEqual(filled, Prompts.locate + "\n\n" + Prompts.imageSizeLine(size))
    XCTAssertEqual(mirror[1].text.trimmingCharacters(in: .whitespacesAndNewlines), Prompts.verify)
    XCTAssertEqual(mirror[2].text.trimmingCharacters(in: .whitespacesAndNewlines), Prompts.confirmDot)
    for entry in mirror {
      // run_eval.py splits a file on this line into system and user parts.
      XCTAssertFalse(entry.text.contains("---USER---"), entry.file)
      XCTAssertTrue(entry.text.hasSuffix("\n"), entry.file)
    }
    // Only the pass 1 file has placeholders; no other brace pairs that Python's
    // str.format would trip over.
    XCTAssertFalse(mirror[1].text.contains("{"))
    XCTAssertFalse(mirror[2].text.contains("{"))
  }

  /// Writes the files when `QUEEN_PROMPTS_DIR` is set.
  func testWriteMirrorOnRequest() throws {
    guard let directory = ProcessInfo.processInfo.environment["QUEEN_PROMPTS_DIR"], !directory.isEmpty else {
      throw XCTSkip("set QUEEN_PROMPTS_DIR to write the prompt files")
    }
    let folder = URL(fileURLWithPath: directory, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for entry in Prompts.mirror {
      try Data(entry.text.utf8).write(to: folder.appendingPathComponent(entry.file), options: .atomic)
    }
  }

  /// A mirrored file that exists must match. Files that have not been
  /// generated yet are skipped, so a fresh checkout does not fail.
  func testMirroredFilesMatchWhenPresent() throws {
    var compared = 0
    for entry in Prompts.mirror {
      let url = evalPrompts.appendingPathComponent(entry.file)
      guard let onDisk = try? String(contentsOf: url, encoding: .utf8) else { continue }
      compared += 1
      XCTAssertEqual(
        onDisk, entry.text,
        "\(entry.file) differs from Prompts.swift; regenerate with QUEEN_PROMPTS_DIR (see this file's header)")
    }
    if compared == 0 { throw XCTSkip("eval/prompts has no mirrored prompt files yet") }
  }
}
