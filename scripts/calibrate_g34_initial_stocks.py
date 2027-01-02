#!/usr/bin/env python3
"""《白銀世紀》G34A 開局庫存三層梯度校準與驗證腳本（REQ-02 / REQ-07）。

用途：
  - 依 `data/economy_rules.json`、`data/goods.json`、`data/recipes.json` 與
    `silver_sim` 真實世界載入器／五段折線定價引擎，重新校準 18 座城市之
    Day-0 `initial_stocks`（其餘欄位一字不動，零 JSON 浮點數）。
  - 驗證港階門檻檔 `godot/ui/config/port_tier_rules.json`（REQ-07）。
  - 驗證開局跨港直達套利航線數與淨利率（Assertion 1）。
  - 驗證無玩家介入下前 10 天糧食（米／鹽）與人口穩定度（Assertion 2）。

用法：
  PYTHONPATH=src python3 scripts/calibrate_g34_initial_stocks.py --apply
  PYTHONPATH=src python3 scripts/calibrate_g34_initial_stocks.py --verify
"""

from __future__ import annotations

import argparse
import copy
import json
import math
import subprocess
import sys
from collections import Counter, deque
from fractions import Fraction
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT / "src") not in sys.path:
    sys.path.insert(0, str(REPO_ROOT / "src"))

from silver_sim.world_data import (  # noqa: E402
    _reject_json_float,
    build_world_from_data,
    load_world_data,
)

DATA_DIR = REPO_ROOT / "data"
WORLD_MAP_PATH = DATA_DIR / "world_map.json"
ECONOMY_RULES_PATH = DATA_DIR / "economy_rules.json"
PORT_TIER_RULES_PATH = REPO_ROOT / "godot" / "ui" / "config" / "port_tier_rules.json"

# 軍械／火炮保留既有城防與造船廠開局戰備庫存，不納入日常三層梯度覆寫。
PRESERVED_MILITARY_GOODS = frozenset({"weapons", "cannons"})

# 建築／下游原料（非純消費品）在非產地略留多一點緩衝，避免剛開局即斷料。
DOWNSTREAM_MATERIAL_GOODS = frozenset(
    {"timber", "bricks", "ore", "hemp", "raw_silk", "tung_oil"}
)

# --- G34A 三層梯度目標天數（以 Day-0 pricing_reference_rate 為分母）---
# Tier 1 一般產地：壓在官方平準船 high_glut_specialty_trigger_days (33) 以下，
# 讓五段定價落於 Band 3（約 80% ~ 86% 基準價），既留套利空間又不觸發開局平準船誤拋售。
TIER1_STANDARD_TARGET_DAYS = Fraction(323, 10)  # 32.3 天（嚴格 < 33 天）
TIER1_MIN_DAYS = Fraction(28, 1)
# Tier 1 少數單一／高度集中主力產地：允許 33 ~ 35 天，開局買價約 75% ~ 80% 基準價。
TIER1_PRIMARY_TARGET_DAYS = Fraction(333, 10)  # 33.3 天
TIER1_PRIMARY_MAX_EXPORTERS = 2
TIER1_PRIMARY_MIN_NET_SHARE = Fraction(55, 100)  # 佔全球淨順差 >= 55%

# 有在地生產但淨產出 <= 0 的少數特產城（如巴達維亞香料、麻六甲礦、寧波生絲、登州麻）：
# 給中性緩衝天數，防止開局假性低價傾銷，亦避免工坊首日即缺料停擺。
BALANCED_PRODUCER_IMPORTER_DAYS = Fraction(12, 1)

# Tier 2 民生主糧（米／鹽）非產地消費城：高於官方 7 天急難與 7.5 天救濟線。
TIER2_STAPLE_TARGET_DAYS = Fraction(23, 2)  # 11.5 天（落於 10 ~ 12 天）

# Tier 3 其他消費／進口目標城：落於 4 ~ 6 天（Band 1 下緣 ~ Band 0 邊緣，約 125% ~ 142%）。
TIER3_CONSUMER_TARGET_DAYS = Fraction(9, 2)  # 4.5 天（高需求／奢侈／消費品）
TIER3_MATERIAL_TARGET_DAYS = Fraction(55, 10)  # 5.5 天（建材與下游原料輸入）

# 驗證門檻
MIN_HIGH_MARGIN_ROUTES = 15
HIGH_MARGIN_THRESHOLD_PCT = 40.0
STABILITY_SIM_DAYS = 10
MAX_POP_DROP_PCT = 1.0
REFERENCE_TRADE_SHIP_ID = None  # Dynamically selected from data/ships.json (100-cap shallow trader)

# G33 基線不變量
EXPECTED_CITIES = 18
EXPECTED_TOTAL_POP = 10598
EXPECTED_WORKSHOPS = 324
EXPECTED_HOUSING = 449
EXPECTED_BEDS = 17960
EXPECTED_TOTAL_BUILDINGS = 773
EXPECTED_TRADERS = 33
EXPECTED_FLEETS = 33
EXPECTED_SHIPS = 56
EXPECTED_LV1_COUNT = 15
EXPECTED_LV2_IDS = frozenset({"ayutthaya", "busan", "manila"})


def _load_json_no_float(path: Path) -> dict[str, Any]:
    with path.open("r", encoding="utf-8") as fh:
        data = json.load(fh, parse_float=_reject_json_float)
    if not isinstance(data, dict):
        raise ValueError(f"{path} root must be a JSON object")
    return data


def _round_half_up(value: Fraction) -> int:
    if value <= 0:
        return 0
    return (value.numerator * 2 + value.denominator) // (2 * value.denominator)


def _choose_tier1_stock(
    target_days: Fraction,
    ref_rate: Fraction,
    *,
    strict_below_days: Fraction | None,
) -> int:
    raw = target_days * ref_rate
    qty = _round_half_up(raw)
    if strict_below_days is not None:
        # 嚴格低於官方觸發門檻（例如 < 33 天），避免小分母四捨五入跨線。
        while qty > 0 and Fraction(qty, 1) >= strict_below_days * ref_rate:
            qty -= 1
    min_qty = math.ceil(TIER1_MIN_DAYS * ref_rate)
    if qty < min_qty and (
        strict_below_days is None
        or Fraction(min_qty, 1) < strict_below_days * ref_rate
    ):
        qty = min_qty
    return max(0, qty)


def _load_policy_params() -> dict[str, Any]:
    rules = _load_json_no_float(ECONOMY_RULES_PATH)
    oss = rules["official_staple_service"]
    return {
        "pure_industrial": frozenset(oss["pure_industrial_goods"]),
        "emergency_goods": frozenset(oss["emergency_goods"]),
        "high_glut_specialty_days": Fraction(
            str(oss["high_glut_specialty_trigger_days"])
        ),
        "high_glut_days": Fraction(str(oss["high_glut_trigger_days"])),
        "emergency_stock_days": Fraction(str(oss["emergency_stock_days"])),
        "low_relief_trigger_days": Fraction(str(oss["low_relief_trigger_days"])),
    }


def compute_calibrated_stocks() -> tuple[dict[str, dict[str, int]], dict[tuple[str, str], str]]:
    """以真實 silver_sim 世界計算 18 城 × 20 貨之三層梯度開局庫存。"""
    policy = _load_policy_params()
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle)
    world = built.world

    pure_ind: frozenset[str] = policy["pure_industrial"]
    emergency_goods: frozenset[str] = policy["emergency_goods"]
    glut_spec_days: Fraction = policy["high_glut_specialty_days"]
    glut_non_spec_days: Fraction = policy["high_glut_days"]

    city_ids = sorted(world.list_city_ids())
    goods = [g.good_id for g in bundle.goods]

    # 先統計每項商品之全球淨出口產地數與總淨順差，辨識高度集中主力產地。
    net_by_good_city: dict[str, dict[str, Fraction]] = {g: {} for g in goods}
    prod_by_good_city: dict[str, dict[str, Fraction]] = {g: {} for g in goods}
    cons_by_good_city: dict[str, dict[str, Fraction]] = {g: {} for g in goods}
    ref_by_good_city: dict[str, dict[str, Fraction]] = {g: {} for g in goods}
    ws_out_by_city: dict[str, set[str]] = {}
    ws_in_by_city: dict[str, set[str]] = {}

    for cid in city_ids:
        city = world.get_city(cid)
        prod_map = city.active_daily_production_by_good
        ws_out_by_city[cid] = {w.output_good_id for w in city.workshops}
        ws_in_by_city[cid] = {d[0] for w in city.workshops for d in w.full_input_demands}
        for gid in goods:
            p = prod_map.get(gid, Fraction(0))
            co = city.market.daily_consumption.consumption_of(gid)
            rf = city.market.pricing_reference_rate.consumption_of(gid)
            prod_by_good_city[gid][cid] = p
            cons_by_good_city[gid][cid] = co
            ref_by_good_city[gid][cid] = rf
            net_by_good_city[gid][cid] = p - co

    primary_origins: set[tuple[str, str]] = set()
    for gid in goods:
        if gid in PRESERVED_MILITARY_GOODS:
            continue
        exporters = {
            cid: net for cid, net in net_by_good_city[gid].items() if net > 0
        }
        if not exporters:
            continue
        tot_surplus = sum(exporters.values(), Fraction(0))
        if len(exporters) <= TIER1_PRIMARY_MAX_EXPORTERS and tot_surplus > 0:
            for cid, net in exporters.items():
                if net / tot_surplus >= TIER1_PRIMARY_MIN_NET_SHARE:
                    primary_origins.add((cid, gid))

    calibrated: dict[str, dict[str, int]] = {cid: {} for cid in city_ids}
    tier_tags: dict[tuple[str, str], str] = {}

    for cid in city_ids:
        city = world.get_city(cid)
        specs = set(city.market.specialty_goods)
        for gid in goods:
            if gid in PRESERVED_MILITARY_GOODS:
                cur_qty = int(city.city_warehouse.quantity_of(gid).to_fraction())
                calibrated[cid][gid] = cur_qty
                tier_tags[(cid, gid)] = "MILITARY_KEEP"
                continue

            p = prod_by_good_city[gid][cid]
            co = cons_by_good_city[gid][cid]
            rf = ref_by_good_city[gid][cid]
            has_ws = (gid in ws_out_by_city[cid]) or (gid in ws_in_by_city[cid])

            if gid in pure_ind and p <= 0 and not has_ws:
                calibrated[cid][gid] = 0
                tier_tags[(cid, gid)] = "DEAD_ZERO"
                continue

            if p > 0 and p > co:
                is_spec = gid in specs
                strict_cap = glut_spec_days if is_spec else glut_non_spec_days
                if (cid, gid) in primary_origins and is_spec:
                    qty = _choose_tier1_stock(
                        TIER1_PRIMARY_TARGET_DAYS, rf, strict_below_days=None
                    )
                    tier_tags[(cid, gid)] = "TIER1_PRIMARY"
                else:
                    qty = _choose_tier1_stock(
                        TIER1_STANDARD_TARGET_DAYS,
                        rf,
                        strict_below_days=strict_cap,
                    )
                    tier_tags[(cid, gid)] = "TIER1_ORIGIN"
                calibrated[cid][gid] = qty
                continue

            if p > 0 and p <= co:
                calibrated[cid][gid] = _round_half_up(
                    BALANCED_PRODUCER_IMPORTER_DAYS * rf
                )
                tier_tags[(cid, gid)] = "TIER2_BALANCED_LOCAL"
                continue

            if gid in emergency_goods:
                calibrated[cid][gid] = _round_half_up(TIER2_STAPLE_TARGET_DAYS * rf)
                tier_tags[(cid, gid)] = "TIER2_STAPLE"
                continue

            if co > 0:
                target = (
                    TIER3_MATERIAL_TARGET_DAYS
                    if gid in DOWNSTREAM_MATERIAL_GOODS
                    else TIER3_CONSUMER_TARGET_DAYS
                )
                qty = max(0, _round_half_up(target * rf))
                # 若四捨五入略低於 4 天且 +1 仍 <= 6 天，則向上取整維持嚴格 4~6 天區間。
                if Fraction(qty, 1) < Fraction(4, 1) * rf and Fraction(qty + 1, 1) <= Fraction(6, 1) * rf:
                    qty += 1
                calibrated[cid][gid] = qty
                tier_tags[(cid, gid)] = "TIER3_CONSUMER"
                continue

            calibrated[cid][gid] = 0
            tier_tags[(cid, gid)] = "ZERO_UNUSED"

    return calibrated, tier_tags


def apply_calibration() -> None:
    calibrated, tier_tags = compute_calibrated_stocks()
    raw_wm = _load_json_no_float(WORLD_MAP_PATH)

    changed_entries = 0
    for city_obj in raw_wm["cities"]:
        cid = city_obj["city_id"]
        stocks = city_obj["initial_stocks"]
        new_city_stocks = calibrated[cid]
        for gid, new_val in new_city_stocks.items():
            if gid in PRESERVED_MILITARY_GOODS:
                continue  # 保持原始型別與數值一字不動
            new_str = str(int(new_val))
            if stocks.get(gid) != new_str:
                stocks[gid] = new_str
                changed_entries += 1

    out_text = json.dumps(raw_wm, indent=2, ensure_ascii=False) + "\n"
    # 寫入前再次驗證零 JSON 浮點數
    json.loads(out_text, parse_float=_reject_json_float)
    WORLD_MAP_PATH.write_text(out_text, encoding="utf-8")

    counts = Counter(tier_tags.values())
    print(f"[APPLY] 已寫入 {WORLD_MAP_PATH}，修改欄位數={changed_entries}")
    print(f"[APPLY] 分層統計：{dict(sorted(counts.items()))}")


def _check_only_initial_stocks_changed() -> list[str]:
    """與 HEAD 比對，確認 data/world_map.json 僅 initial_stocks 有變動。"""
    errors: list[str] = []
    proc = subprocess.run(
        ["git", "show", "HEAD:data/world_map.json"],
        cwd=REPO_ROOT,
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        return ["無法讀取 git HEAD:data/world_map.json"]

    head_wm = json.loads(proc.stdout, parse_float=_reject_json_float)
    cur_wm = _load_json_no_float(WORLD_MAP_PATH)

    head_stripped = copy.deepcopy(head_wm)
    cur_stripped = copy.deepcopy(cur_wm)
    for city_obj in head_stripped["cities"]:
        city_obj["initial_stocks"] = {}
    for city_obj in cur_stripped["cities"]:
        city_obj["initial_stocks"] = {}

    if head_stripped != cur_stripped:
        errors.append("data/world_map.json 除了 initial_stocks 之外尚有其他欄位被修改！")

    for h_c, c_c in zip(head_wm["cities"], cur_wm["cities"]):
        cid = c_c["city_id"]
        for gid in PRESERVED_MILITARY_GOODS:
            if h_c["initial_stocks"].get(gid) != c_c["initial_stocks"].get(gid):
                errors.append(
                    f"{cid}.{gid} 戰備庫存被意外修改："
                    f"{h_c['initial_stocks'].get(gid)} -> {c_c['initial_stocks'].get(gid)}"
                )
    return errors


def _classify_port_tier(
    city_obj: dict[str, Any],
    rules: dict[str, Any],
) -> int:
    total_bld = len(city_obj["housing_buildings"]) + len(city_obj["workshops"])
    if total_bld < rules["lv2_min_total_buildings"]:
        return 1
    shipyard_tier = city_obj.get("shipyard_tier", "small")
    has_t2_t3_ws = any(int(w.get("tier", 1)) >= 2 for w in city_obj["workshops"])
    outer_ring_id = rules["outer_ring_id"]
    suburb_ring_id = rules["suburb_ring_id"]
    outer_h = sum(
        1 for h in city_obj["housing_buildings"] if h.get("zone") == outer_ring_id
    )
    suburb_h = sum(
        1 for h in city_obj["housing_buildings"] if h.get("zone") == suburb_ring_id
    )
    tier = 2
    if (
        total_bld >= rules["lv3_min_total_buildings"]
        and (has_t2_t3_ws or rules["lv3_min_t2_t3_workshops"] == 0)
        and shipyard_tier in rules["lv3_qualifying_shipyard_tiers"]
    ):
        tier = 3
    if (
        tier >= 3
        and total_bld >= rules["lv4_min_total_buildings"]
        and outer_h >= rules["lv4_min_outer_ring_housing"]
    ):
        tier = 4
    if (
        tier >= 4
        and total_bld >= rules["lv5_min_total_buildings"]
        and outer_h >= rules["lv5_min_outer_ring_housing"]
        and suburb_h >= rules["lv5_min_suburb_housing"]
        and shipyard_tier in rules["lv5_qualifying_shipyard_tiers"]
    ):
        tier = 5
    return tier


def _adjacent_port_distances(world: Any) -> dict[tuple[str, str], int]:
    """僅經由海路節點（不穿越中間港口）計算直接相鄰港口距離（格）。"""
    sc = world.sea_chart
    ports = sorted(sc.list_port_ids())
    best: dict[tuple[str, str], int] = {}
    for start in ports:
        q: deque[tuple[str, int]] = deque([(start, 0)])
        seen_wp: dict[str, int] = {}
        while q:
            node, dist = q.popleft()
            for lane in sc.neighbors(node):
                nb = lane.to_node_id
                if nb == start:
                    continue
                nd = dist + int(lane.distance_cells)
                if sc.is_port(nb):
                    key = (min(start, nb), max(start, nb))
                    if key not in best or nd < best[key]:
                        best[key] = nd
                else:
                    if nb not in seen_wp or nd < seen_wp[nb]:
                        seen_wp[nb] = nd
                        q.append((nb, nd))
    return best


def verify_all() -> int:
    errors: list[str] = []
    policy = _load_policy_params()
    pure_ind: frozenset[str] = policy["pure_industrial"]
    glut_spec_days: Fraction = policy["high_glut_specialty_days"]

    print("=" * 72)
    print("G34A 開局經濟與港階校準驗證報告")
    print("=" * 72)

    # --- Assertion 0: 結構、零浮點、僅改 initial_stocks、零死庫存、G33 不變量、REQ-07 港階 ---
    wm_raw = _load_json_no_float(WORLD_MAP_PATH)
    tier_rules = _load_json_no_float(PORT_TIER_RULES_PATH)
    errors.extend(_check_only_initial_stocks_changed())

    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle)
    world = built.world
    gmap = {g.good_id: g for g in bundle.goods}
    goods = [g.good_id for g in bundle.goods]
    city_ids = sorted(world.list_city_ids())

    tot_pop = sum(world.get_city(c).total_population for c in city_ids)
    tot_ws = sum(len(world.get_city(c).workshops) for c in city_ids)
    tot_h = sum(len(world.get_city(c).housing_buildings) for c in city_ids)
    tot_beds = sum(world.get_city(c).total_beds for c in city_ids)
    fleets = world.fleet_registry.list_fleets()
    tot_ships = sum(len(f.ships) for f in fleets)
    ship_type_counts = Counter(s.ship_type.ship_type_id for f in fleets for s in f.ships)

    if len(city_ids) != EXPECTED_CITIES:
        errors.append(f"城市數錯誤：{len(city_ids)} != {EXPECTED_CITIES}")
    if tot_pop != EXPECTED_TOTAL_POP:
        errors.append(f"總人口變動：{tot_pop} != {EXPECTED_TOTAL_POP}")
    if tot_ws != EXPECTED_WORKSHOPS:
        errors.append(f"工坊數變動：{tot_ws} != {EXPECTED_WORKSHOPS}")
    if tot_h != EXPECTED_HOUSING:
        errors.append(f"住宅數變動：{tot_h} != {EXPECTED_HOUSING}")
    if tot_beds != EXPECTED_BEDS:
        errors.append(f"總床位變動：{tot_beds} != {EXPECTED_BEDS}")
    if tot_ws + tot_h != EXPECTED_TOTAL_BUILDINGS:
        errors.append(f"總棟數變動：{tot_ws + tot_h} != {EXPECTED_TOTAL_BUILDINGS}")
    if len(bundle.world_map.traders) != EXPECTED_TRADERS:
        errors.append(f"商號數變動：{len(bundle.world_map.traders)} != {EXPECTED_TRADERS}")
    if len(fleets) != EXPECTED_FLEETS or tot_ships != EXPECTED_SHIPS:
        errors.append(f"船隊／船隻數變動：{len(fleets)}/{tot_ships}")

    # 港階驗證（REQ-07）
    tiers: dict[str, int] = {}
    for cobj in wm_raw["cities"]:
        tiers[cobj["city_id"]] = _classify_port_tier(cobj, tier_rules)
    lv_counts = Counter(tiers.values())
    lv2_ids = {cid for cid, lv in tiers.items() if lv == 2}
    if lv_counts.get(1, 0) != EXPECTED_LV1_COUNT or lv2_ids != EXPECTED_LV2_IDS or any(
        lv >= 3 for lv in tiers.values()
    ):
        errors.append(f"REQ-07 港階分布不符：{dict(lv_counts)}, lv2={sorted(lv2_ids)}")

    # 零死庫存 & 三層價格／天數檢核
    dead_nonzero: list[tuple[str, str, int]] = []
    tier1_ratios: list[float] = []
    tier1_under_33 = 0
    tier1_ge_33: list[tuple[str, str, float, float]] = []
    tier2_days: list[float] = []
    tier3_ratios: list[float] = []
    tier3_days: list[float] = []

    for cid in city_ids:
        city = world.get_city(cid)
        ws_out = {w.output_good_id for w in city.workshops}
        ws_in = {d[0] for w in city.workshops for d in w.full_input_demands}
        prod_map = city.active_daily_production_by_good
        for gid in goods:
            if gid in PRESERVED_MILITARY_GOODS:
                continue
            p = prod_map.get(gid, Fraction(0))
            co = city.market.daily_consumption.consumption_of(gid)
            rf = city.market.pricing_reference_rate.consumption_of(gid)
            stk = city.city_warehouse.quantity_of(gid).to_fraction()
            if gid in pure_ind and p <= 0 and gid not in ws_out and gid not in ws_in:
                if stk != 0:
                    dead_nonzero.append((cid, gid, int(stk)))
                continue
            if rf <= 0:
                continue
            days = float(stk / rf)
            ratio_pct = float(city.market.current_price(gid) / gmap[gid].base_price) * 100.0
            if p > 0 and p > co:
                tier1_ratios.append(ratio_pct)
                if stk < glut_spec_days * rf:
                    tier1_under_33 += 1
                else:
                    tier1_ge_33.append((cid, gid, days, ratio_pct))
            elif p <= 0 and gid in policy["emergency_goods"]:
                tier2_days.append(days)
            elif p <= 0 and co > 0:
                tier3_days.append(days)
                tier3_ratios.append(ratio_pct)

    if dead_nonzero:
        errors.append(f"存在非零死庫存：{dead_nonzero}")

    print("\n[Assertion 0] 結構、零浮點、不變量與港階")
    print(f"  JSON 零浮點: PASS (world_map.json + port_tier_rules.json)")
    print(
        f"  G33 基線: pop={tot_pop}, W={tot_ws}, H={tot_h}({tot_beds}床), "
        f"合計={tot_ws+tot_h}棟, 商號/船隊/船={len(bundle.world_map.traders)}/{len(fleets)}/{tot_ships} "
        f"{dict(ship_type_counts)}"
    )
    print(
        f"  REQ-07 港階: Lv1={lv_counts.get(1,0)}, Lv2={lv_counts.get(2,0)} "
        f"{sorted(lv2_ids)}, Lv3+={sum(v for k,v in lv_counts.items() if k>=3)}"
    )
    print(f"  純工業死庫存: {len(dead_nonzero)} 項 (須為 0)")
    print(
        f"  Tier 1 產地價區間: {min(tier1_ratios):.1f}% ~ {max(tier1_ratios):.1f}% "
        f"(共 {len(tier1_ratios)} 組，其中 <33天={tier1_under_33} 組，>=33天主力產地={len(tier1_ge_33)} 組)"
    )
    for cid, gid, days, pct in tier1_ge_33:
        print(f"    主力集中產地: {cid:10s} {gid:11s} {days:.2f}d ({pct:.1f}%)")
    print(f"  Tier 2 民生米鹽天數: {min(tier2_days):.2f}d ~ {max(tier2_days):.2f}d (目標 10~12d)")
    print(
        f"  Tier 3 消費目標天數: {min(tier3_days):.2f}d ~ {max(tier3_days):.2f}d "
        f"| 售價區間: {min(tier3_ratios):.1f}% ~ {max(tier3_ratios):.1f}%"
    )

    # --- Assertion 1: Day-0 直達相鄰幹線高利潤航線 ---
    ref_candidates = sorted(
        (s for s in built.ship_types.values() if str(s.draft_class) == "shallow" and float(s.cargo_capacity) >= 80),
        key=lambda s: (abs(float(s.cargo_capacity) - 100.0), s.ship_type_id),
    )
    ship_spec = ref_candidates[0] if ref_candidates else sorted(built.ship_types.values(), key=lambda s: s.ship_type_id)[0]
    ref_ship_id = ship_spec.ship_type_id
    speed_per_day = float(ship_spec.speed_cells_per_tick) * built.world_config.ticks_per_day
    wage_per_day = float(ship_spec.crew_wage_per_day)
    cargo_cap = float(ship_spec.cargo_capacity)
    adj_dists = _adjacent_port_distances(world)

    routes: list[dict[str, Any]] = []
    for (p1, p2), dist in adj_dists.items():
        voyage_days = dist / speed_per_day
        rt_wage_per_unit = (wage_per_day * 2.0 * voyage_days) / cargo_cap
        for orig, dest in ((p1, p2), (p2, p1)):
            c_orig = world.get_city(orig)
            c_dest = world.get_city(dest)
            tax_o = float(c_orig.market.trade_tax_rate)
            tax_d = float(c_dest.market.trade_tax_rate)
            for gid in goods:
                if gid in PRESERVED_MILITARY_GOODS:
                    continue
                if c_orig.city_warehouse.quantity_of(gid).raw <= 0:
                    continue
                if c_dest.market.daily_consumption.consumption_of(gid) <= 0:
                    continue
                buy_p = float(c_orig.market.current_price(gid))
                sell_p = float(c_dest.market.current_price(gid))
                buy_tax = buy_p * tax_o
                sell_tax = sell_p * tax_d
                eff_cost = buy_p + buy_tax
                eff_rev = sell_p - sell_tax
                net_profit = eff_rev - eff_cost - rt_wage_per_unit
                margin_pct = (net_profit / eff_cost) * 100.0 if eff_cost > 0 else 0.0
                if margin_pct >= HIGH_MARGIN_THRESHOLD_PCT:
                    routes.append(
                        {
                            "origin": orig,
                            "dest": dest,
                            "good": gid,
                            "dist": dist,
                            "days": voyage_days,
                            "buy_p": buy_p,
                            "sell_p": sell_p,
                            "tax": buy_tax + sell_tax,
                            "wage": rt_wage_per_unit,
                            "net_profit": net_profit,
                            "margin_pct": margin_pct,
                        }
                    )

    routes.sort(key=lambda r: (-r["margin_pct"], -r["net_profit"], r["origin"], r["dest"], r["good"]))
    distinct_pairs = {(r["origin"], r["dest"], r["good"]) for r in routes}
    distinct_corridors = {(r["origin"], r["dest"]) for r in routes}
    distinct_goods = {r["good"] for r in routes}

    # 額外統計「零中繼航點之單段直連港口對」高利潤航線數作為最嚴格下界。
    direct_zero_wp_pairs: set[tuple[str, str]] = set()
    for p in sorted(world.sea_chart.list_port_ids()):
        for lane in world.sea_chart.neighbors(p):
            if world.sea_chart.is_port(lane.to_node_id):
                direct_zero_wp_pairs.add((min(p, lane.to_node_id), max(p, lane.to_node_id)))
    direct_zero_wp_routes = [
        r for r in routes if (min(r["origin"], r["dest"]), max(r["origin"], r["dest"])) in direct_zero_wp_pairs
    ]

    print(f"\n[Assertion 1] Day-0 直接相鄰幹線高利潤航線（基準船：{ref_ship_id}，艙容 {int(cargo_cap)}、日薪 {int(wage_per_day)}、航速 {speed_per_day:.1f} 格/日）")
    print(f"  相鄰港口對數（不含中間港）: {len(adj_dists)} | 零中繼單段直連港對數: {len(direct_zero_wp_pairs)}")
    print(
        f"  淨利率 >= {HIGH_MARGIN_THRESHOLD_PCT:.0f}% 航線數: {len(distinct_pairs)} 條 "
        f"(涵蓋 {len(distinct_corridors)} 條港對、{len(distinct_goods)} 種商品；門檻 >= {MIN_HIGH_MARGIN_ROUTES})"
    )
    print(
        f"  其中零中繼單段直連高利潤航線數: {len(direct_zero_wp_routes)} 條 "
        f"(涵蓋 {len({r['good'] for r in direct_zero_wp_routes})} 種商品)"
    )
    if len(distinct_pairs) < MIN_HIGH_MARGIN_ROUTES or len(direct_zero_wp_routes) < MIN_HIGH_MARGIN_ROUTES:
        errors.append(
            f"高利潤開局航線不足：相鄰={len(distinct_pairs)}, 單段直連={len(direct_zero_wp_routes)} < {MIN_HIGH_MARGIN_ROUTES}"
        )

    print("\n  Top 20 開局套利航線（已扣雙邊關稅與來回水手日薪）：")
    print(
        f"  {'#':>2s} {'起點':10s} {'終點':10s} {'貨物':11s} {'買價':>7s} {'賣價':>7s} "
        f"{'雙稅':>6s} {'來回薪':>6s} {'淨利/件':>8s} {'淨利率':>7s}"
    )
    print("  " + "-" * 80)
    for idx, r in enumerate(routes[:20], start=1):
        print(
            f"  {idx:2d} {r['origin']:10s} {r['dest']:10s} {r['good']:11s} "
            f"{r['buy_p']:7.2f} {r['sell_p']:7.2f} {r['tax']:6.2f} {r['wage']:6.2f} "
            f"{r['net_profit']:8.2f} {r['margin_pct']:6.1f}%"
        )

    # --- Assertion 2: 無玩家介入前 10 天糧食與人口穩定度 ---
    init_pop = {cid: world.get_city(cid).total_population for cid in city_ids}
    min_rice_stock = (float("inf"), "", 0)
    min_rice_days = (float("inf"), "", 0)
    min_salt_stock = (float("inf"), "", 0)
    min_salt_days = (float("inf"), "", 0)
    zero_rice_hits: list[tuple[int, str]] = []
    zero_salt_hits: list[tuple[int, str]] = []
    max_pop_drop = (0.0, "", 0, 0, 0)  # pct, city, day, init, cur
    ticks_per_day = built.world_config.ticks_per_day

    for day in range(1, STABILITY_SIM_DAYS + 1):
        for _ in range(ticks_per_day):
            world.advance_tick()
        for cid in city_ids:
            city = world.get_city(cid)
            rice_stk = float(city.city_warehouse.quantity_of("rice").to_fraction())
            rice_ref = float(city.market.pricing_reference_rate.consumption_of("rice"))
            rice_d = rice_stk / rice_ref if rice_ref > 0 else 0.0
            salt_stk = float(city.city_warehouse.quantity_of("salt").to_fraction())
            salt_ref = float(city.market.pricing_reference_rate.consumption_of("salt"))
            salt_d = salt_stk / salt_ref if salt_ref > 0 else 0.0
            if rice_stk <= 0.0:
                zero_rice_hits.append((day, cid))
            if salt_stk <= 0.0:
                zero_salt_hits.append((day, cid))
            if rice_stk < min_rice_stock[0]:
                min_rice_stock = (rice_stk, cid, day)
            if rice_d < min_rice_days[0]:
                min_rice_days = (rice_d, cid, day)
            if salt_stk < min_salt_stock[0]:
                min_salt_stock = (salt_stk, cid, day)
            if salt_d < min_salt_days[0]:
                min_salt_days = (salt_d, cid, day)
            cur_p = city.total_population
            drop_pct = ((init_pop[cid] - cur_p) / init_pop[cid]) * 100.0 if init_pop[cid] > 0 else 0.0
            if drop_pct > max_pop_drop[0]:
                max_pop_drop = (drop_pct, cid, day, init_pop[cid], cur_p)

    end_total_pop = sum(world.get_city(c).total_population for c in city_ids)
    money_res = world.ledger.verify_conservation(full_replay=True)

    print(f"\n[Assertion 2] 前 {STABILITY_SIM_DAYS} 天無玩家介入穩定度")
    print(f"  0 米饑荒次數: {len(zero_rice_hits)} {zero_rice_hits[:5]}")
    print(f"  0 鹽斷供次數: {len(zero_salt_hits)} {zero_salt_hits[:5]}")
    print(
        f"  最低米庫存: {min_rice_stock[0]:.2f} 件 ({min_rice_stock[1]} Day {min_rice_stock[2]}) | "
        f"最低米天數: {min_rice_days[0]:.2f} 天 ({min_rice_days[1]} Day {min_rice_days[2]})"
    )
    print(
        f"  最低鹽庫存: {min_salt_stock[0]:.2f} 件 ({min_salt_stock[1]} Day {min_salt_stock[2]}) | "
        f"最低鹽天數: {min_salt_days[0]:.2f} 天 ({min_salt_days[1]} Day {min_salt_days[2]})"
    )
    print(
        f"  最大單城人口跌幅: {max_pop_drop[0]:.2f}% "
        f"({max_pop_drop[1] or '-'} Day {max_pop_drop[2]}: {max_pop_drop[3]} -> {max_pop_drop[4]}) "
        f"| 總人口: {tot_pop} -> {end_total_pop}"
    )
    print(f"  金錢守恆誤差 raw: {int(money_res.imbalance.raw)}")

    if zero_rice_hits:
        errors.append(f"前 {STABILITY_SIM_DAYS} 天出現 0 米饑荒：{zero_rice_hits}")
    if zero_salt_hits:
        errors.append(f"前 {STABILITY_SIM_DAYS} 天出現 0 鹽斷供：{zero_salt_hits}")
    if max_pop_drop[0] > MAX_POP_DROP_PCT:
        errors.append(
            f"前 {STABILITY_SIM_DAYS} 天單城人口跌幅超標：{max_pop_drop[0]:.2f}% > {MAX_POP_DROP_PCT}%"
        )
    if int(money_res.imbalance.raw) != 0:
        errors.append(f"金錢守恆異常：{int(money_res.imbalance.raw)}")

    print("\n" + "=" * 72)
    if errors:
        print(f"結果：FAIL（{len(errors)} 項錯誤）")
        for e in errors:
            print(f"  - {e}")
        return 1
    print("結果：PASS（Assertion 0 / 1 / 2 全數通過）")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description="G34A 開局庫存三層梯度校準與驗證腳本"
    )
    group = parser.add_mutually_exclusive_group()
    group.add_argument(
        "--apply", action="store_true", help="寫入校準後 initial_stocks 到 data/world_map.json"
    )
    group.add_argument(
        "--verify", action="store_true", help="唯讀驗證當前資料（預設）"
    )
    args = parser.parse_args()

    if args.apply:
        apply_calibration()
        return 0
    return verify_all()


if __name__ == "__main__":
    raise SystemExit(main())
