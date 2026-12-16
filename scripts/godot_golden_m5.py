"""Godot 移植專項 M5 批次一黃金檔整合入口（city_expansion ＋ world_data）。"""

from __future__ import annotations

from typing import Any

from scripts.godot_golden_m5_city_expansion import build_golden as build_city_expansion
from scripts.godot_golden_m5_world_data import build_golden as build_world_data


def build_all() -> dict[str, dict[str, Any]]:
    return {
        "m5_city_expansion.json": build_city_expansion(),
        "m5_world_data.json": build_world_data(),
    }
