"""Godot 移植專項 M5 批次一黃金檔產生器：world_data_loader.gd 與 world_data_validator.gd。

以凍結 Python 核心 silver_sim.world_data 為唯一黃金基準，產出 godot/tests/golden/m5_world_data.json：
- real_world_data_positive：根目錄 6 份 data/*.json 完整載入解析、靜態檢驗零錯誤、20 貨最低生產／加工成本、
  niaochuan 材料純貧民產出證明、8 史實船型、16 城配置與 22 商／66 船隊總覽。
- negative_validation_cases：13 組精簡 JSON Patch 負向案例（覆蓋配方循環、不雞生蛋與階梯斷鏈、
  B2 地板價風險、加工毛利不足、啟用配方引用未啟用料、船隻火炮／定位／海盜禁造、造船工期、
  海圖孤立與單向死路、啟用貨無產地、城市過密／超僱／空白總督、散商配戰船與負現金、戰船無合格船廠）。

用法：
  PYTHONPATH=src python3 scripts/godot_golden_m5_world_data.py --summary
"""

from __future__ import annotations

import argparse
import copy
from fractions import Fraction
import json
from pathlib import Path
import sys
import tempfile
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from silver_sim.settlement import RESIDENT_SUPPLY_PRIORITY
from silver_sim.world_data import (
    WorldDataBundle,
    compute_base_price_processing_costs,
    compute_min_production_costs,
    load_world_data,
    validate_world_data,
)

DATA_DIR = REPO_ROOT / "data"
OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m5_world_data.json"
DATA_FILE_NAMES: tuple[str, ...] = (
    "economy_rules.json",
    "goods.json",
    "recipes.json",
    "consumption.json",
    "ships.json",
    "world_map.json",
)

SCHEMA_VERSION = 1
SOURCE_TAG = "l4d-accepted"


def _bf(v: Fraction) -> list[str]:
    return [str(v.numerator), str(v.denominator)]


def _opt_bf(v: Fraction | None) -> list[str] | None:
    return None if v is None else _bf(v)


def _select_nav(cur: Any, step: Any) -> Any:
    if isinstance(step, str):
        return cur[step]
    if isinstance(step, int):
        return cur[step]
    if isinstance(step, dict):
        k = str(step["by"])
        eq = step["eq"]
        for item in cur:
            if isinstance(item, dict) and item.get(k) == eq:
                return item
        raise KeyError(f"Selector not found: {step}")
    raise TypeError(f"Unsupported path step: {step!r}")


def _apply_patches_to_raw(
    raw_files: dict[str, Any], patches: list[dict[str, Any]]
) -> dict[str, Any]:
    out = copy.deepcopy(raw_files)
    for patch in patches:
        fname = str(patch["file"])
        op = str(patch["op"])
        root = out[fname]
        if op == "set":
            path = list(patch["path"])
            parent = root
            for step in path[:-1]:
                parent = _select_nav(parent, step)
            last = path[-1]
            parent[last] = copy.deepcopy(patch["value"])
        elif op == "del":
            path = list(patch["path"])
            parent = root
            for step in path[:-1]:
                parent = _select_nav(parent, step)
            del parent[path[-1]]
        elif op == "filter_not_any":
            path = list(patch["path"])
            parent = root
            for step in path[:-1]:
                parent = _select_nav(parent, step)
            lst_key = path[-1]
            fields = [str(f) for f in patch["fields"]]
            vals = set(patch["values"])
            parent[lst_key] = [
                item
                for item in parent[lst_key]
                if not any(item.get(f) in vals for f in fields)
            ]
        elif op == "map_set_if":
            path = list(patch["path"])
            cur = root
            for step in path:
                cur = _select_nav(cur, step)
            fields = [str(f) for f in patch["match_any_fields"]]
            vals = set(patch["match_values"])
            updates = dict(patch["updates"])
            for item in cur:
                if any(item.get(f) in vals for f in fields):
                    for uk, uv in updates.items():
                        item[uk] = copy.deepcopy(uv)
        elif op == "filter_city_workshops":
            excl = set(str(x) for x in patch["exclude_recipe_ids"])
            for city in root["cities"]:
                city["workshops"] = [
                    ws
                    for ws in city["workshops"]
                    if str(ws.get("recipe_id", "")) not in excl
                ]
        else:
            raise ValueError(f"Unsupported patch op: {op}")
    return out


def _classify_issue_code(msg: str) -> str:
    if "未知原料" in msg or "未知產出貨物" in msg or "配方重複" in msg or "recipes 不可為空" in msg:
        if "recipe " in msg and ("須 > 0" in msg or "數量須 > 0" in msg or "不可與產出相同" in msg or "已存在另一筆" in msg):
            return "RECIPE_INVALID"
        if "未知" in msg or "未啟用預留貨物" in msg:
            return "RECIPE_INVALID"
    if "未啟用預留原料" in msg:
        return "RECIPE_INACTIVE_INPUT"
    if "循環依賴" in msg:
        return "RECIPE_CYCLE"
    if "缺乏配方" in msg:
        return "GOOD_NO_RECIPE"
    if "B2 刷錢風險" in msg:
        return "B2_FLOOR_VIOLATION"
    if "最低理論成本" in msg and "應低於基準價" in msg:
        return "MIN_COST_EXCEEDS_BASE"
    if "加工毛利不足" in msg:
        return "PROCESSING_MARGIN_LOW"
    if "不雞生蛋" in msg:
        return "CHICKEN_AND_EGG"
    if "消費階梯斷鏈" in msg:
        return "CONSUMPTION_LADDER_BROKEN"
    if "per_capita_daily" in msg or "necessity_shortage_penalties" in msg or "consumer_good_bonuses" in msg or "必需品" in msg or "享受消費品" in msg:
        return "CONSUMPTION_INVALID"
    if "海盜專屬船型須設 buildable=false" in msg:
        return "SHIP_PIRATE_BUILDABLE"
    if "build_days" in msg:
        return "SHIP_BUILD_DAYS_INVALID"
    if "火炮船型" in msg or "無炮船型" in msg:
        return "SHIP_CANNON_MISMATCH"
    if "戰艦船型" in msg:
        return "SHIP_WARSHIP_NO_COMBAT"
    if "散商初始船隊僅允許配置可建造商船／武裝商船" in msg:
        return "TRADER_NON_MERCHANT_SHIP"
    if "未知船型" in msg:
        return "TRADER_INVALID"
    if msg.startswith("ship ") or "造船材料" in msg or "可建造船型" in msg or "ship_types" in msg:
        return "SHIP_INVALID"
    if "海圖連通性失敗" in msg:
        return "SEA_CHART_DISCONNECTED"
    if "全海圖缺乏工坊生產以下啟用貨物" in msg:
        return "ACTIVE_GOOD_UNPRODUCED"
    if "初始總人口" in msg and "超過總床位" in msg:
        return "CITY_OVERPOPULATION"
    if "在職人數" in msg and ("超過初始人口" in msg or "超過可就業初始人口" in msg):
        return "CITY_OVEREMPLOYMENT"
    if msg.startswith("city ") or "住宅建築重複" in msg or "工坊重複" in msg:
        return "CITY_INVALID"
    if msg.startswith("trader ") or msg.startswith("fleet ") or "world_map.traders" in msg:
        return "TRADER_INVALID"
    if "可建戰船" in msg:
        return "SHIPBUILDING_WARSHIP_UNSUPPORTED"
    if msg.startswith("shipbuilding."):
        return "SHIPBUILDING_INVALID"
    if msg.startswith("rules.") or "default_floor_ratio" in msg or "default_ceiling_ratio" in msg or "money_scale" in msg or "qty_scale" in msg or "city_expansion" in msg or "land_rent" in msg:
        return "RULE_INVALID"
    if msg.startswith("good ") or msg.startswith("goods"):
        return "GOOD_INVALID"
    if msg.startswith("government ") or msg.startswith("lane ") or msg.startswith("world_map.") or "海圖 " in msg or "cities 未在海圖" in msg:
        return "MAP_INVALID"
    raise ValueError(f"Unclassified validation message: {msg}")


def _build_positive_section(bundle: WorldDataBundle) -> dict[str, Any]:
    issues = validate_world_data(bundle)
    assert issues == (), f"Expected valid data bundle, got issues={issues}"

    r = bundle.rules
    ce = r.city_expansion
    min_costs = compute_min_production_costs(bundle)
    proc_costs = compute_base_price_processing_costs(bundle)
    recipes_by_out = bundle.recipes_by_output_good()
    ships_by_id = bundle.ship_types_by_id()

    goods_rows: list[dict[str, Any]] = []
    for g in sorted(bundle.goods, key=lambda x: x.good_id):
        resolved_floor = g.resolved_floor(r.default_floor_ratio_of_base)
        resolved_ceil = g.resolved_ceiling(r.default_ceiling_ratio_of_base)
        mc = min_costs.get(g.good_id)
        pc = proc_costs.get(g.good_id)
        goods_rows.append(
            {
                "good_id": g.good_id,
                "tier": g.tier,
                "category": g.category,
                "active_in_simulation": g.active_in_simulation,
                "base_price": _bf(g.base_price),
                "elasticity": _bf(g.elasticity),
                "cargo_space": _bf(g.cargo_space),
                "resolved_floor": _bf(resolved_floor),
                "resolved_ceiling": _bf(resolved_ceil),
                "min_production_cost": _opt_bf(mc),
                "base_price_processing_cost": _opt_bf(pc),
            }
        )

    recipes_rows = [
        {
            "recipe_id": rec.recipe_id,
            "output_good_id": rec.output_good_id,
            "worker_class": rec.worker_class.value,
            "output_per_worker_per_day": _bf(rec.output_per_worker_per_day),
            "inputs_per_worker_per_day": {
                ik: _bf(iv)
                for ik, iv in sorted(rec.inputs_per_worker_per_day.items())
            },
        }
        for rec in sorted(bundle.recipes, key=lambda x: x.recipe_id)
    ]

    cons_summary: dict[str, Any] = {}
    for cls in RESIDENT_SUPPLY_PRIORITY:
        per_cap = bundle.consumption.per_capita_daily[cls]
        total_qty = sum(per_cap.values(), Fraction(0))
        cons_summary[cls.value] = {
            "per_capita_count": len(per_cap),
            "per_capita_total": _bf(total_qty),
            "shortage_penalties_count": len(
                bundle.consumption.necessity_shortage_penalties[cls]
            ),
            "consumer_bonuses_count": len(
                bundle.consumption.consumer_good_bonuses[cls]
            ),
        }

    ships_rows = [
        {
            "ship_type_id": st.ship_type_id,
            "ship_role": st.ship_role.value,
            "buildable": st.buildable,
            "capturable": st.capturable,
            "draft_class": st.draft_class.value,
            "build_days": st.build_days,
            "cannons": st.cannons,
            "min_crew": st.min_crew,
            "standard_crew": st.standard_crew,
            "max_crew": st.max_crew,
            "cargo_capacity": _bf(st.cargo_capacity),
            "speed_cells_per_tick": _bf(st.speed_cells_per_tick),
            "effective_reference_price": _bf(st.effective_reference_price),
            "origin_region": st.origin_region,
            "build_materials": {
                mk: _bf(mv) for mk, mv in sorted(st.build_materials.items())
            },
        }
        for st in sorted(bundle.ship_types, key=lambda x: x.ship_type_id)
    ]

    niao = ships_by_id["niaochuan"]
    niao_mat_classes = {
        mat_gid: recipes_by_out[mat_gid].worker_class.value
        for mat_gid in sorted(niao.build_materials)
    }
    assert all(wc == "poor" for wc in niao_mat_classes.values()), niao_mat_classes

    cities_rows: list[dict[str, Any]] = []
    for city in sorted(bundle.world_map.cities, key=lambda x: x.city_id):
        resolved_share = (
            city.city_trade_tax_share
            if city.city_trade_tax_share is not None
            else r.city_trade_tax_share
        )
        cities_rows.append(
            {
                "city_id": city.city_id,
                "gov_id": city.gov_id,
                "trade_tax_rate": _bf(city.trade_tax_rate),
                "resolved_city_trade_tax_share": _bf(resolved_share),
                "harbor_depth": city.harbor_depth.value,
                "shipyard_tier": (
                    city.shipyard_tier.value if city.shipyard_tier is not None else None
                ),
                "shipyard_regions": list(city.shipyard_regions),
                "governor_account": city.governor_account,
                "total_beds": sum(h.beds for h in city.housing_buildings),
                "housing_count": len(city.housing_buildings),
                "workshop_count": len(city.workshops),
                "total_initial_pop": sum(city.initial_populations.values()),
                "initial_populations": {
                    cls.value: int(city.initial_populations.get(cls, 0))
                    for cls in RESIDENT_SUPPLY_PRIORITY
                },
                "initial_stock_goods_count": len(city.initial_stocks),
                "specialty_goods": sorted(city.specialty_goods),
            }
        )

    traders_rows: list[dict[str, Any]] = []
    total_fleets = 0
    total_ships = 0
    for tr in sorted(bundle.world_map.traders, key=lambda x: x.trader_id):
        fl_cnt = len(tr.fleets)
        sh_cnt = sum(len(fl.ships) for fl in tr.fleets)
        total_fleets += fl_cnt
        total_ships += sh_cnt
        traders_rows.append(
            {
                "trader_id": tr.trader_id,
                "archetype": tr.archetype.value,
                "initial_cash": _bf(tr.initial_cash),
                "fleet_count": fl_cnt,
                "ship_count": sh_cnt,
                "fleets": [
                    {
                        "fleet_id": fl.fleet_id,
                        "home_port_id": fl.home_port_id,
                        "bound_to_home_port": fl.bound_to_home_port,
                        "ship_types": [sh.ship_type_id for sh in fl.ships],
                    }
                    for fl in tr.fleets
                ],
            }
        )

    return {
        "counts": {
            "goods": len(bundle.goods),
            "active_goods": len(bundle.active_goods()),
            "recipes": len(bundle.recipes),
            "ship_types": len(bundle.ship_types),
            "governments": len(bundle.world_map.governments),
            "nodes": len(bundle.world_map.nodes),
            "lanes": len(bundle.world_map.lanes),
            "cities": len(bundle.world_map.cities),
            "traders": len(bundle.world_map.traders),
            "total_fleets": total_fleets,
            "total_ships": total_ships,
        },
        "rules_summary": {
            "schema_version": r.schema_version,
            "money_scale": r.money_scale,
            "qty_scale": r.qty_scale,
            "ticks_per_day": r.ticks_per_day,
            "port_min_stay_ticks": r.port_min_stay_ticks,
            "min_voyage_ticks": r.min_voyage_ticks,
            "default_trade_tax_rate": _bf(r.default_trade_tax_rate),
            "city_trade_tax_share": _bf(r.city_trade_tax_share),
            "default_floor_ratio_of_base": _bf(r.default_floor_ratio_of_base),
            "default_ceiling_ratio_of_base": _bf(r.default_ceiling_ratio_of_base),
            "min_processing_base_margin_ratio": _bf(r.min_processing_base_margin_ratio),
            "sailor_wage_per_day": _bf(r.sailor_wage_per_day),
            "trader_initial_stagger_seed": r.trader_initial_stagger_seed,
            "trader_startup_capital_safety_multiplier": _bf(
                r.trader_startup_capital_safety_multiplier
            ),
            "city_expansion_enabled": ce.enabled,
            "city_expansion_decision_interval_days": ce.decision_interval_days,
            "city_expansion_initial_city_cash": _bf(ce.initial_city_cash),
            "city_expansion_city_wallet_safety_reserve": _bf(
                ce.city_wallet_safety_reserve
            ),
            "land_rent_enabled": (
                r.land_rent.enabled if r.land_rent is not None else False
            ),
            "hull_wear_enabled": (
                r.hull_wear_repair.enabled if r.hull_wear_repair is not None else False
            ),
            "harbor_lighterage_enabled": (
                r.harbor_lighterage.enabled
                if r.harbor_lighterage is not None
                else False
            ),
            "shipbuilding_enabled": (
                r.shipbuilding.enabled if r.shipbuilding is not None else False
            ),
        },
        "goods": goods_rows,
        "recipes": recipes_rows,
        "consumption_summary": cons_summary,
        "ship_types": ships_rows,
        "niaochuan_material_worker_classes": niao_mat_classes,
        "governments": [
            {
                "gov_id": gov.gov_id,
                "default_trade_tax_rate": _bf(gov.default_trade_tax_rate),
            }
            for gov in sorted(bundle.world_map.governments, key=lambda x: x.gov_id)
        ],
        "cities": cities_rows,
        "traders": traders_rows,
        "expected_issues": [],
        "expected_detailed": [],
    }


def _evaluate_patched_case(
    raw_files: dict[str, Any],
    case_id: str,
    patches: list[dict[str, Any]],
) -> dict[str, Any]:
    mutated = _apply_patches_to_raw(raw_files, patches)
    with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        for fname in DATA_FILE_NAMES:
            (tmp_path / fname).write_text(
                json.dumps(mutated[fname], ensure_ascii=False), encoding="utf-8"
            )
        bundle = load_world_data(tmp_path, validate=False)
    issues = list(validate_world_data(bundle))
    assert issues, f"Negative case {case_id!r} unexpectedly passed validation"
    detailed = [
        {"code": _classify_issue_code(msg), "severity": "error", "message": msg}
        for msg in issues
    ]
    unique_codes = sorted({item["code"] for item in detailed})
    return {
        "case_id": case_id,
        "patches": patches,
        "expected_issues": issues,
        "expected_codes": unique_codes,
        "expected_severity": "error",
        "expected_detailed": detailed,
    }


def _build_negative_cases(raw_files: dict[str, Any]) -> list[dict[str, Any]]:
    specs: list[tuple[str, list[dict[str, Any]], list[str]]] = [
        (
            "recipe_cycle",
            [
                {
                    "file": "recipes.json",
                    "op": "set",
                    "path": ["recipes", {"by": "output_good_id", "eq": "rice"}, "inputs_per_worker_per_day"],
                    "value": {"salt": "1/2"},
                },
                {
                    "file": "recipes.json",
                    "op": "set",
                    "path": ["recipes", {"by": "output_good_id", "eq": "salt"}, "inputs_per_worker_per_day"],
                    "value": {"rice": "1/2"},
                },
            ],
            ["RECIPE_CYCLE"],
        ),
        (
            "chicken_and_egg_and_ladder",
            [
                {
                    "file": "consumption.json",
                    "op": "set",
                    "path": ["per_capita_daily", "poor", "tools"],
                    "value": "1/20",
                },
                {
                    "file": "consumption.json",
                    "op": "set",
                    "path": ["consumer_good_bonuses", "poor", "tools"],
                    "value": "5",
                },
                {
                    "file": "consumption.json",
                    "op": "del",
                    "path": ["necessity_shortage_penalties", "middle", "tea"],
                },
            ],
            ["CHICKEN_AND_EGG", "CONSUMPTION_LADDER_BROKEN"],
        ),
        (
            "b2_floor_violation",
            [
                {
                    "file": "goods.json",
                    "op": "set",
                    "path": ["goods", {"by": "good_id", "eq": "rice"}, "price_floor_override"],
                    "value": "7",
                },
            ],
            ["B2_FLOOR_VIOLATION"],
        ),
        (
            "processing_margin_too_low",
            [
                {
                    "file": "economy_rules.json",
                    "op": "set",
                    "path": ["pricing", "min_processing_base_margin_ratio"],
                    "value": "9/10",
                },
            ],
            ["PROCESSING_MARGIN_LOW"],
        ),
        (
            "active_recipe_inactive_input",
            [
                {
                    "file": "goods.json",
                    "op": "set",
                    "path": ["goods", {"by": "good_id", "eq": "weapons"}, "active_in_simulation"],
                    "value": False,
                },
                {
                    "file": "recipes.json",
                    "op": "set",
                    "path": ["recipes", {"by": "output_good_id", "eq": "tools"}, "inputs_per_worker_per_day"],
                    "value": {"ore": "4/5", "weapons": "1/5"},
                },
            ],
            ["RECIPE_INACTIVE_INPUT"],
        ),
        (
            "ship_cannon_and_role_violations",
            [
                {
                    "file": "ships.json",
                    "op": "set",
                    "path": ["ship_types", {"by": "ship_type_id", "eq": "lancaran"}, "buildable"],
                    "value": True,
                },
                {
                    "file": "ships.json",
                    "op": "set",
                    "path": ["ship_types", {"by": "ship_type_id", "eq": "lancaran"}, "build_days"],
                    "value": 10,
                },
                {
                    "file": "ships.json",
                    "op": "set",
                    "path": ["ship_types", {"by": "ship_type_id", "eq": "lancaran"}, "origin_region"],
                    "value": "fujian",
                },
                {
                    "file": "ships.json",
                    "op": "set",
                    "path": ["ship_types", {"by": "ship_type_id", "eq": "fuchuan"}, "build_materials"],
                    "value": {"timber": "100", "cloth": "45", "cannons": "2"},
                },
                {
                    "file": "ships.json",
                    "op": "set",
                    "path": ["ship_types", {"by": "ship_type_id", "eq": "sekibune"}, "cannons"],
                    "value": 0,
                },
                {
                    "file": "ships.json",
                    "op": "set",
                    "path": ["ship_types", {"by": "ship_type_id", "eq": "sekibune"}, "boarding_mult"],
                    "value": "1",
                },
                {
                    "file": "ships.json",
                    "op": "set",
                    "path": ["ship_types", {"by": "ship_type_id", "eq": "sekibune"}, "build_materials"],
                    "value": {"timber": "70", "cloth": "30"},
                },
            ],
            ["SHIP_CANNON_MISMATCH", "SHIP_PIRATE_BUILDABLE", "SHIP_WARSHIP_NO_COMBAT"],
        ),
        (
            "ship_build_days_violations",
            [
                {
                    "file": "ships.json",
                    "op": "set",
                    "path": ["ship_types", {"by": "ship_type_id", "eq": "niaochuan"}, "build_days"],
                    "value": 0,
                },
                {
                    "file": "ships.json",
                    "op": "set",
                    "path": ["ship_types", {"by": "ship_type_id", "eq": "lancaran"}, "build_days"],
                    "value": 5,
                },
            ],
            ["SHIP_BUILD_DAYS_INVALID"],
        ),
        (
            "sea_chart_disconnected_port",
            [
                {
                    "file": "world_map.json",
                    "op": "filter_not_any",
                    "path": ["lanes"],
                    "fields": ["from_node_id", "to_node_id"],
                    "values": ["sakai"],
                },
            ],
            ["SEA_CHART_DISCONNECTED"],
        ),
        (
            "sea_chart_one_way_dead_end",
            [
                {
                    "file": "world_map.json",
                    "op": "map_set_if",
                    "path": ["lanes"],
                    "match_any_fields": ["from_node_id", "to_node_id"],
                    "match_values": ["sakai"],
                    "updates": {
                        "from_node_id": "wp_tsushima_strait",
                        "to_node_id": "sakai",
                        "bidirectional": False,
                    },
                },
            ],
            ["SEA_CHART_DISCONNECTED"],
        ),
        (
            "unproduced_active_good",
            [
                {
                    "file": "world_map.json",
                    "op": "filter_city_workshops",
                    "exclude_recipe_ids": ["ws_silk"],
                },
            ],
            ["ACTIVE_GOOD_UNPRODUCED"],
        ),
        (
            "city_pop_employment_and_governor_violations",
            [
                {
                    "file": "world_map.json",
                    "op": "set",
                    "path": ["cities", {"by": "city_id", "eq": "hongkong"}, "initial_populations", "middle"],
                    "value": 1,
                },
                {
                    "file": "world_map.json",
                    "op": "set",
                    "path": ["cities", {"by": "city_id", "eq": "hongkong"}, "initial_populations", "elite"],
                    "value": 1,
                },
                {
                    "file": "world_map.json",
                    "op": "set",
                    "path": ["cities", {"by": "city_id", "eq": "hongkong"}, "initial_populations", "poor"],
                    "value": 1,
                },
                {
                    "file": "world_map.json",
                    "op": "set",
                    "path": ["cities", {"by": "city_id", "eq": "hongkong"}, "initial_populations", "rich"],
                    "value": 5000,
                },
                {
                    "file": "world_map.json",
                    "op": "set",
                    "path": ["cities", {"by": "city_id", "eq": "hongkong"}, "governor_account"],
                    "value": "   ",
                },
            ],
            ["CITY_INVALID", "CITY_OVEREMPLOYMENT", "CITY_OVERPOPULATION"],
        ),
        (
            "trader_non_merchant_ship_and_negative_cash",
            [
                {
                    "file": "world_map.json",
                    "op": "set",
                    "path": ["traders", 0, "initial_cash"],
                    "value": "-10",
                },
                {
                    "file": "world_map.json",
                    "op": "set",
                    "path": ["traders", 0, "fleets", 0, "ships", 0, "ship_type_id"],
                    "value": "sekibune",
                },
            ],
            ["TRADER_INVALID", "TRADER_NON_MERCHANT_SHIP"],
        ),
        (
            "shipbuilding_warship_unsupported_region",
            [
                {
                    "file": "ships.json",
                    "op": "set",
                    "path": ["ship_types", {"by": "ship_type_id", "eq": "sekibune"}, "origin_region"],
                    "value": "nowhere_sea",
                },
            ],
            ["SHIPBUILDING_WARSHIP_UNSUPPORTED"],
        ),
    ]

    cases: list[dict[str, Any]] = []
    for cid, patches, required_codes in specs:
        evaluated = _evaluate_patched_case(raw_files, cid, patches)
        for req_code in required_codes:
            assert req_code in evaluated["expected_codes"], (
                f"{cid}: expected code {req_code} not in {evaluated['expected_codes']} "
                f"(issues={evaluated['expected_issues']})"
            )
        cases.append(evaluated)
    return cases


def build_golden() -> dict[str, Any]:
    bundle = load_world_data(DATA_DIR, validate=True)
    raw_files: dict[str, Any] = {
        fname: json.loads((DATA_DIR / fname).read_text(encoding="utf-8"))
        for fname in DATA_FILE_NAMES
    }
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "real_world_data_positive": _build_positive_section(bundle),
        "negative_validation_cases": _build_negative_cases(raw_files),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--summary", action="store_true")
    args = parser.parse_args()
    g = build_golden()
    if args.summary:
        pos = g["real_world_data_positive"]
        neg = g["negative_validation_cases"]
        print(
            "world_data positive:",
            pos["counts"],
            "niaochuan_mats=",
            pos["niaochuan_material_worker_classes"],
        )
        print(
            "world_data negative cases:",
            [(c["case_id"], c["expected_codes"]) for c in neg],
        )
    else:
        OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
        OUTPUT_PATH.write_text(
            json.dumps(g, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
            + "\n",
            encoding="utf-8",
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
