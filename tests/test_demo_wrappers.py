import subprocess
from pathlib import Path

import pytest


ROOT = Path(__file__).parents[1]


@pytest.mark.parametrize(
    ("script", "message"),
    [
        ("demo-terminal-bench.sh", "Set OUTPUT="),
        ("demo-browsergym-branch.sh", "Usage:"),
        ("demo-tau2-branch.sh", "Usage:"),
    ],
)
def test_wrapper_rejects_an_output_argument(script: str, message: str) -> None:
    result = subprocess.run(
        [str(ROOT / script), "--output", "/tmp/ignored.json"],
        cwd=ROOT,
        text=True,
        capture_output=True,
    )

    assert result.returncode == 2
    assert message in result.stderr


def test_branch_state_wrapper_validates_fanout_before_using_smolvm() -> None:
    result = subprocess.run(
        [str(ROOT / "demo-branch-state.sh")],
        cwd=ROOT,
        env={"FANOUT": "0", "PATH": "/usr/bin:/bin"},
        text=True,
        capture_output=True,
    )

    assert result.returncode == 2
    assert "positive integers" in result.stderr
