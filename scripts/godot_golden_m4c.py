"""Godot 移植專項 M4C 黃金檔整合入口（accounting ＋ broker_intel ＋ merchant_advisor ＋ simulation）。"""

from __future__ import annotations

from typing import Any

from scripts.godot_golden_m4c_accounting import build_golden as build_accounting
from scripts.godot_golden_m4c_broker_intel import build_golden as build_broker_intel
from scripts.godot_golden_m4c_merchant_advisor import build_golden as build_merchant_advisor
from scripts.godot_golden_m4c_simulation import build_golden as build_simulation


def build_all() -> dict[str, dict[str, Any]]:
    return {
        "m4c_accounting.json": build_accounting(),
        "m4c_broker_intel.json": build_broker_intel(),
        "m4c_merchant_advisor.json": build_merchant_advisor(),
        "m4c_simulation.json": build_simulation(),
    }
