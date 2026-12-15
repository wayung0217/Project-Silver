"""Godot 移植專項 M4B 黃金檔整合入口（批次一：trader_planner）。"""

from __future__ import annotations

from typing import Any

from scripts.godot_golden_m4b_planner import build as build_trader_planner


def build_all() -> dict[str, dict[str, Any]]:
    return {
        "m4b_trader_planner.json": build_trader_planner(),
    }
