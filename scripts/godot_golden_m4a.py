"""Godot 移植專項 M4A 黃金檔整合入口（批次一：buy_orders／auto_route；批次二再加入 construction／shipbuilding）。"""

from __future__ import annotations

from typing import Any

from scripts.godot_golden_m4a_auto_route import build as build_auto_route
from scripts.godot_golden_m4a_buy_orders import build as build_buy_orders


def build_all() -> dict[str, dict[str, Any]]:
    return {
        "m4a_buy_orders.json": build_buy_orders(),
        "m4a_auto_route.json": build_auto_route(),
    }
