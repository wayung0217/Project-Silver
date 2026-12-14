"""Godot 移植專項 M3A 黃金檔整合入口（回傳全部 4 份 Layer 2 核心黃金檔）。"""

from __future__ import annotations

from typing import Any

from scripts.godot_golden_m3a_hull_repair import build as build_hull_repair
from scripts.godot_golden_m3a_lighterage import build as build_lighterage
from scripts.godot_golden_m3a_market import build as build_market
from scripts.godot_golden_m3a_settlement import build as build_settlement


def build_all() -> dict[str, dict[str, Any]]:
    return {
        "m3a_market.json": build_market(),
        "m3a_settlement.json": build_settlement(),
        "m3a_lighterage.json": build_lighterage(),
        "m3a_hull_repair.json": build_hull_repair(),
    }
