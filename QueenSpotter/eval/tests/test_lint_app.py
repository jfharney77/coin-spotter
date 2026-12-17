import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent.parent / "tools"))
import lint_app  # noqa: E402

MODEL = '''
  var a: Bool { didSet { UserDefaults.standard.set(a, forKey: "a") } }
  var b: Int {
    didSet { UserDefaults.standard.set(b, forKey: "bee") }
  }
  init() { a = defaults.bool(forKey: "a"); c = defaults.string(forKey: "c") }
  func handle(_ event: PipelineEvent) { switch event { case .tick: x { } } }
  func resetSettings() {
    b = 1
  }
'''


def test_the_app_as_it_stands():
    assert lint_app.main() == 0


def test_each_mistake_is_found(tmp_path):
    assert lint_app.setting_problems(MODEL) == [
        "setting 'c' is read and never written", "setting 'bee' is written and never read", "resetSettings leaves out 'a'"]
    events = "enum PipelineEvent: Sendable {\n  /// x\n  case tick\n  case coach(String)\n}"
    assert lint_app.unhandled_events(events, MODEL) == ["SpotterModel.handle has no case for PipelineEvent.coach"]
    (tmp_path / "Copy.swift").write_text("import Foundation")
    real = tmp_path / "real"
    real.write_text("import Foundation\nimport UIKit\n")
    (tmp_path / "Link.swift").symlink_to(real)
    (tmp_path / "Dead.swift").symlink_to(tmp_path / "nowhere")
    found = "\n".join(lint_app.bad_links(tmp_path))
    assert "Copy.swift" in found and "Dead.swift" in found and "imports UIKit" in found


def test_members_and_thresholds():
    assert lint_app.unknown_members("$model.a model.handle(x) model.gone other.model.no", MODEL) == ["gone"]
    tuning = "static let one = 1 // two\nstatic let two = 2\nstatic let half = 1\nstatic let all = half * 2\nstatic let streamWidth = 1"
    assert lint_app.unused_thresholds(tuning, "Tuning.one Tuning.all") == ["Tuning.two is used by nothing"]
