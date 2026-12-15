"""Godot 移植專項 M4B 黃金檔整合入口（批次一：trader_planner ＋ 批次二：trader_liner_expansion ＋ 批次三：trader_dispatch）。"""

from __future__ import annotations

from typing import Any

from scripts.godot_golden_m4b_dispatch import build as build_trader_dispatch
from scripts.godot_golden_m4b_liner_expansion import build as build_trader_liner_expansion
from scripts.godot_golden_m4b_planner import build as build_trader_planner


def build_all() -> dict[str, dict[str, Any]]:
    return {
        "m4b_trader_planner.json": build_trader_planner(),
        "m4b_trader_liner_expansion.json": build_trader_liner_expansion(),
        "m4b_trader_dispatch.json": build_trader_dispatch(),
    }
