"""測試 config/ 參數管理、元資料完整性與待定參數列舉指令。"""

from __future__ import annotations

import subprocess
import sys

from config import ALL_PARAMS, ParamStatus, get_pending_params
from config.list_pending import format_pending_report


def test_all_params_have_complete_metadata() -> None:
    seen_names: set[str] = set()
    for param in ALL_PARAMS:
        assert param.name
        assert param.name not in seen_names
        seen_names.add(param.name)
        assert isinstance(param.status, ParamStatus)
        assert param.purpose.strip()
        assert param.unit.strip()
        assert param.source.strip()


def test_get_pending_params_is_deterministically_sorted() -> None:
    pending = get_pending_params()
    names = [p.name for p in pending]
    assert names == sorted(names)
    assert all(p.status is ParamStatus.PENDING for p in pending)
    assert len(pending) > 0


def test_list_pending_cli_runs_and_lists_all_pending_params() -> None:
    proc = subprocess.run(
        [sys.executable, "-m", "config.list_pending"],
        capture_output=True,
        text=True,
        check=True,
    )
    expected = format_pending_report()
    assert proc.stdout.strip() == expected.strip()
    for param in get_pending_params():
        assert param.name in proc.stdout
        assert str(param.value) in proc.stdout
