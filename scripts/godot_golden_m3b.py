"""Godot 移植專項 M3B 黃金檔整合入口（批次一：fleet／population；批次二補上 trader_advisor）。"""

from __future__ import annotations

from typing import Any

from scripts.godot_golden_m3b_fleet import build as build_fleet
from scripts.godot_golden_m3b_population import build as build_population


def build_all() -> dict[str, dict[str, Any]]:
    return {
        "m3b_fleet.json": build_fleet(),
        "m3b_population.json": build_population(),
    }
