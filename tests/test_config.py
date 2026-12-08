"""測試 config/ 參數管理、元資料完整性與待定參數列舉指令。"""

from __future__ import annotations

import subprocess
import sys
from fractions import Fraction

from config import (
    ALL_PARAMS,
    DEFAULT_GOOD_CARGO_SPACE,
    MIN_VOYAGE_TICKS,
    PORT_MIN_STAY_TICKS,
    TICKS_PER_DAY,
    TRADER_ALLOW_NEGATIVE_BUY,
    ParamStatus,
    get_pending_params,
)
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


def test_l2_params_registered_and_band0_swing_ratio_removed() -> None:
    names = {p.name for p in ALL_PARAMS}
    assert "PRICE_BAND0_SWING_RATIO" not in names
    expected_l2_names = {
        "TICKS_PER_DAY",
        "PORT_MIN_STAY_TICKS",
        "MIN_VOYAGE_TICKS",
        "DEFAULT_GOOD_CARGO_SPACE",
        "DEFAULT_SHIP_SPEED_CELLS_PER_TICK",
        "DEFAULT_SHIP_CARGO_CAPACITY",
        "DEFAULT_SHIP_CREW_WAGE_PER_DAY",
        "DEFAULT_ROUTE_SEGMENT_CELLS",
        "TRADER_ALLOW_NEGATIVE_BUY",
        "TRADER_MIN_DISPATCH_PROFIT",
        "TRADER_MIN_DISPATCH_ROI",
        "TRADER_IDLE_RECHECK_TICKS",
        "TRADER_HOP_DISCOUNT_STEP",
        "TRADER_MIN_DISCOUNT_FLOOR_RATIO",
        "TRADER_MAX_CARGO_HOPS",
        "TRADER_MAX_CARGO_HOLD_TICKS",
        "TRADER_INITIAL_STAGGER_MAX_TICKS",
        "TRADER_INITIAL_STAGGER_SEED",
        "TRADER_STARTUP_CAPITAL_SAFETY_MULTIPLIER",
        "TRADER_STARTUP_CAPITAL_MIN_WHOLE",
        "TRADER_STARTUP_CAPITAL_ROUND_STEP_WHOLE",
    }
    assert expected_l2_names.issubset(names)
    assert len(ALL_PARAMS) == 58
    assert len(get_pending_params()) == 56
    assert MIN_VOYAGE_TICKS.status is ParamStatus.SPEC_FIXED
    assert MIN_VOYAGE_TICKS.value == 1
    assert TICKS_PER_DAY.value == 24
    assert PORT_MIN_STAY_TICKS.value == 0
    assert DEFAULT_GOOD_CARGO_SPACE.value == Fraction(1, 1)
    assert TRADER_ALLOW_NEGATIVE_BUY.value is False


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
