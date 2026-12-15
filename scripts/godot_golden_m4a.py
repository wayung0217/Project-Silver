"""Godot 移植專項 M4A 黃金檔整合入口（buy_orders／auto_route／construction／shipbuilding）。"""

from __future__ import annotations

from typing import Any

from scripts.godot_golden_m4a_auto_route import build as build_auto_route
from scripts.godot_golden_m4a_buy_orders import build as build_buy_orders
from scripts.godot_golden_m4a_construction import build as build_construction
from scripts.godot_golden_m4a_shipbuilding import build as build_shipbuilding


def build_all() -> dict[str, dict[str, Any]]:
    return {
        "m4a_buy_orders.json": build_buy_orders(),
        "m4a_auto_route.json": build_auto_route(),
        "m4a_construction.json": build_construction(),
        "m4a_shipbuilding.json": build_shipbuilding(),
    }
