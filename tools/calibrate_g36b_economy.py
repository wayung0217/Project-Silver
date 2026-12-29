#!/usr/bin/env python3
"""《白銀世紀》G36B 決定論經濟資料校準腳本（REQ-B3 + REQ-B4.1）。

特性：
- 100% 使用整數與 `fractions.Fraction`，嚴禁任何浮點數。
- 冪等可重跑：重複執行產生完全一致之 `data/world_map.json`。
- 執行四項不變量校準：
  1. 瓷器（yuegang→hoian）與漆器（nagasaki→ningbo）副產地微分散（總人口鎖定 10,598 且四階層總數不變）。
  2. 一階超額 6 品 `active_workers` 溫和收斂至目標緊平衡區間（每次 -2 人，下限 18 人，不刪廠、不動二三階）。
  3. Day-0 `initial_stocks` 分層去泡沫重校（產地 13 日、銷地米鹽 9 日、其餘銷地 6 日、純工料無產無耗 0）。
  4. 所有官督漕船帳號（`official_staple`）縮編為單艘沙船（240 格）且初始現金設為 `"90000"`。
"""

from __future__ import annotations

import json
import sys
from collections import defaultdict
from fractions import Fraction
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"
sys.path.insert(0, str(REPO_ROOT / "src"))

PURE_INDUSTRIAL_GOODS = ("ore", "hemp", "raw_silk", "tung_oil")
MILITARY_RESERVED_GOODS = ("weapons", "cannons")
STAPLE_GOODS = ("rice", "salt")
CIVILIAN_18_GOODS = (
    "rice",
    "salt",
    "tea",
    "sugar",
    "meat",
    "liquor",
    "tools",
    "cloth",
    "porcelain",
    "silk",
    "lacquerware",
    "spices",
    "timber",
    "bricks",
    "ore",
    "hemp",
    "raw_silk",
    "tung_oil",
)

# 目標緊平衡供需比上限（REQ-B3.2）
T1_SUPPLY_DEMAND_TARGETS: dict[str, Fraction] = {
    "tea": Fraction(102, 100),
    "sugar": Fraction(102, 100),
    "timber": Fraction(108, 100),
    "bricks": Fraction(108, 100),
    "ore": Fraction(104, 100),
    "spices": Fraction(102, 100),
}

# 副產地平移規格（REQ-B3.1）
RELOCATION_SPECS: tuple[tuple[str, str, str, str, str, int], ...] = (
    # (good_id, recipe_id, src_city_id, dst_city_id, new_ws_id, transfer_elite_count)
    ("porcelain", "ws_porcelain", "yuegang", "hoian", "ws_hoian_porcelain_1", 30),
    ("lacquerware", "ws_lacquerware", "nagasaki", "ningbo", "ws_ningbo_lacquerware_1", 30),
)

PRODUCER_STOCK_DAYS = 13
CONSUMER_STAPLE_STOCK_DAYS = 9
CONSUMER_OTHER_STOCK_DAYS = 6

MIN_T1_ACTIVE_WORKERS = 18
MAX_T1_ACTIVE_WORKERS = 30
T1_TRIM_STEP = 2

EXPECTED_TOTAL_POP = 10598
EXPECTED_CLASS_POPS = {
    "poor": 7798,
    "middle": 1920,
    "elite": 530,
    "rich": 350,
}

OFFICIAL_STAPLE_CASH_STR = "90000"
OFFICIAL_STAPLE_STATUS = "G36B 極限救急單船漕運（1 艘沙船／240 艙，米鹽樞紐防斷糧中繼）"


def _reject_float(raw: str) -> Any:
    raise ValueError(f"JSON float disallowed: {raw}")


def _load_json(path: Path) -> dict[str, Any]:
    data = json.loads(path.read_text(encoding="utf-8"), parse_float=_reject_float)
    assert isinstance(data, dict)
    return data


def _compute_recipes_map(recipes_data: dict[str, Any]) -> dict[str, dict[str, Any]]:
    rec_map: dict[str, dict[str, Any]] = {}
    for rec in recipes_data["recipes"]:
        rec_map[str(rec["recipe_id"])] = {
            "output_good_id": str(rec["output_good_id"]),
            "worker_class": str(rec["worker_class"]),
            "output_per_worker": Fraction(str(rec["output_per_worker_per_day"])),
            "inputs_per_worker": {
                str(k): Fraction(str(v))
                for k, v in rec["inputs_per_worker_per_day"].items()
            },
        }
    return rec_map


def _compute_supply_demand(
    cities: list[dict[str, Any]],
    rec_map: dict[str, dict[str, Any]],
    per_capita: dict[str, dict[str, str]],
) -> tuple[dict[str, Fraction], dict[str, Fraction], dict[str, Fraction]]:
    prod: dict[str, Fraction] = defaultdict(Fraction)
    pop_cons: dict[str, Fraction] = defaultdict(Fraction)
    ws_cons: dict[str, Fraction] = defaultdict(Fraction)
    for city in cities:
        pops = city["initial_populations"]
        for cls_name, cnt in pops.items():
            cnt_f = Fraction(int(cnt), 1)
            for gid, rate_s in per_capita.get(cls_name, {}).items():
                pop_cons[gid] += cnt_f * Fraction(str(rate_s))
        for ws in city["workshops"]:
            rec = rec_map[str(ws["recipe_id"])]
            aw_f = Fraction(int(ws["active_workers"]), 1)
            prod[rec["output_good_id"]] += aw_f * rec["output_per_worker"]
            for igid, iamt in rec["inputs_per_worker"].items():
                ws_cons[igid] += aw_f * iamt
    return prod, pop_cons, ws_cons


def _verify_pop_and_employment(
    cities: list[dict[str, Any]],
    rec_map: dict[str, dict[str, Any]],
) -> None:
    totals: dict[str, int] = defaultdict(int)
    for city in cities:
        cid = str(city["city_id"])
        pops = city["initial_populations"]
        city_pop = sum(int(v) for v in pops.values())
        city_beds = sum(int(hb["beds"]) for hb in city["housing_buildings"])
        if city_pop > city_beds:
            raise AssertionError(f"{cid}: pop {city_pop} > beds {city_beds}")
        employed: dict[str, int] = defaultdict(int)
        for ws in city["workshops"]:
            cls_name = rec_map[str(ws["recipe_id"])]["worker_class"]
            employed[cls_name] += int(ws["active_workers"])
        for cls_name, emp_cnt in employed.items():
            pop_cnt = int(pops.get(cls_name, 0))
            if emp_cnt > pop_cnt:
                raise AssertionError(
                    f"{cid}: {cls_name} employed {emp_cnt} > pop {pop_cnt}"
                )
        for cls_name, cnt in pops.items():
            totals[cls_name] += int(cnt)
    tot_all = sum(totals.values())
    if tot_all != EXPECTED_TOTAL_POP:
        raise AssertionError(f"total pop {tot_all} != {EXPECTED_TOTAL_POP}")
    for cls_name, exp_cnt in EXPECTED_CLASS_POPS.items():
        if totals[cls_name] != exp_cnt:
            raise AssertionError(
                f"class {cls_name} pop {totals[cls_name]} != {exp_cnt}"
            )


def _relocate_luxury_workshops(
    cities_by_id: dict[str, dict[str, Any]],
) -> list[str]:
    logs: list[str] = []
    for gid, recipe_id, src_id, dst_id, new_ws_id, transfer_elite in RELOCATION_SPECS:
        src_city = cities_by_id[src_id]
        dst_city = cities_by_id[dst_id]
        src_matching = [w for w in src_city["workshops"] if w["recipe_id"] == recipe_id]
        dst_matching = [w for w in dst_city["workshops"] if w["recipe_id"] == recipe_id]
        if dst_matching and len(src_matching) <= 2:
            logs.append(f"  [skip-idempotent] {gid}: {dst_id} already has {len(dst_matching)}, {src_id} has {len(src_matching)}")
            continue
        if len(src_matching) < 3:
            raise AssertionError(
                f"Expected >= 3 {recipe_id} workshops in {src_id}, found {len(src_matching)}"
            )
        # Check free beds in dst
        dst_pop = sum(int(v) for v in dst_city["initial_populations"].values())
        dst_beds = sum(int(h["beds"]) for h in dst_city["housing_buildings"])
        if dst_beds - dst_pop < transfer_elite:
            raise AssertionError(
                f"Insufficient beds in {dst_id}: free={dst_beds - dst_pop} < {transfer_elite}"
            )
        # Move the last matching workshop (highest index)
        moved_ws = sorted(src_matching, key=lambda w: str(w["workshop_id"]))[-1]
        src_city["workshops"] = [
            w for w in src_city["workshops"] if w["workshop_id"] != moved_ws["workshop_id"]
        ]
        dst_city["workshops"].append(
            {
                "workshop_id": new_ws_id,
                "recipe_id": recipe_id,
                "active_workers": int(moved_ws["active_workers"]),
                "max_workers": int(moved_ws["max_workers"]),
            }
        )
        src_city["initial_populations"]["elite"] = (
            int(src_city["initial_populations"]["elite"]) - transfer_elite
        )
        dst_city["initial_populations"]["elite"] = (
            int(dst_city["initial_populations"]["elite"]) + transfer_elite
        )
        if gid not in dst_city["specialty_goods"]:
            dst_city["specialty_goods"].append(gid)
        logs.append(
            f"  [moved] {gid}: {src_id}/{moved_ws['workshop_id']} -> {dst_id}/{new_ws_id} (+{transfer_elite} elite)"
        )
    return logs


def _trim_t1_overproduction(
    cities: list[dict[str, Any]],
    rec_map: dict[str, dict[str, Any]],
    per_capita: dict[str, dict[str, str]],
) -> list[str]:
    logs: list[str] = []
    # Reset target goods' active_workers to 30 first for full idempotence
    target_recipe_to_good = {
        rid: info["output_good_id"]
        for rid, info in rec_map.items()
        if info["output_good_id"] in T1_SUPPLY_DEMAND_TARGETS
    }
    for city in cities:
        for ws in city["workshops"]:
            if ws["recipe_id"] in target_recipe_to_good:
                ws["active_workers"] = MAX_T1_ACTIVE_WORKERS

    for gid, target_ratio in T1_SUPPLY_DEMAND_TARGETS.items():
        ws_entries: list[tuple[str, dict[str, Any]]] = []
        for city in cities:
            for ws in city["workshops"]:
                if rec_map[str(ws["recipe_id"])]["output_good_id"] == gid:
                    ws_entries.append((str(city["city_id"]), ws))
        if not ws_entries:
            raise AssertionError(f"No workshops found for {gid}")

        while True:
            prod, pop_cons, ws_cons = _compute_supply_demand(cities, rec_map, per_capita)
            demand = pop_cons[gid] + ws_cons[gid]
            ratio = prod[gid] / demand
            if ratio <= target_ratio:
                break
            eligible = [
                (cid, ws)
                for cid, ws in ws_entries
                if int(ws["active_workers"]) - T1_TRIM_STEP >= MIN_T1_ACTIVE_WORKERS
            ]
            if not eligible:
                raise AssertionError(
                    f"Cannot trim {gid} below {float(target_ratio):.3f}x "
                    f"(stuck at {float(ratio):.3f}x with floor {MIN_T1_ACTIVE_WORKERS})"
                )
            # Pick highest active_workers first, tie-break deterministically by (city_id, workshop_id)
            eligible.sort(
                key=lambda item: (-int(item[1]["active_workers"]), item[0], str(item[1]["workshop_id"]))
            )
            eligible[0][1]["active_workers"] = int(eligible[0][1]["active_workers"]) - T1_TRIM_STEP

        prod, pop_cons, ws_cons = _compute_supply_demand(cities, rec_map, per_capita)
        final_ratio = prod[gid] / (pop_cons[gid] + ws_cons[gid])
        min_aw = min(int(w["active_workers"]) for _, w in ws_entries)
        max_aw = max(int(w["active_workers"]) for _, w in ws_entries)
        logs.append(
            f"  [trim] {gid:8s}: {len(ws_entries):2d} ws, active_workers {min_aw}..{max_aw}, "
            f"ratio={float(final_ratio):.4f}x (target <= {float(target_ratio):.2f}x)"
        )
    return logs


def _recalibrate_initial_stocks(
    cities: list[dict[str, Any]],
    rec_map: dict[str, dict[str, Any]],
    per_capita: dict[str, dict[str, str]],
    min_ref_map: dict[str, Fraction],
) -> None:
    pure_ind_set = set(PURE_INDUSTRIAL_GOODS)
    staple_set = set(STAPLE_GOODS)
    half = Fraction(1, 2)

    for city in cities:
        pops = city["initial_populations"]
        local_cons: dict[str, Fraction] = defaultdict(Fraction)
        local_prod: dict[str, Fraction] = defaultdict(Fraction)
        for cls_name, cnt in pops.items():
            cnt_f = Fraction(int(cnt), 1)
            for gid, rate_s in per_capita.get(cls_name, {}).items():
                local_cons[gid] += cnt_f * Fraction(str(rate_s))
        for ws in city["workshops"]:
            rec = rec_map[str(ws["recipe_id"])]
            aw_f = Fraction(int(ws["active_workers"]), 1)
            local_prod[rec["output_good_id"]] += aw_f * rec["output_per_worker"]
            for igid, iamt in rec["inputs_per_worker"].items():
                local_cons[igid] += aw_f * iamt

        spec_set = {str(g) for g in city["specialty_goods"]}
        old_stocks = city["initial_stocks"]
        new_stocks: dict[str, int] = {}
        # Keep existing ordering: 18 civilian + 2 military
        for gid in list(CIVILIAN_18_GOODS) + list(MILITARY_RESERVED_GOODS):
            if gid in MILITARY_RESERVED_GOODS:
                # Preserve existing military opening stock verbatim (convert str int to int? keep exact value)
                new_stocks[gid] = int(str(old_stocks.get(gid, 0)))
                continue
            lc = local_cons[gid]
            lp = local_prod[gid]
            if gid in pure_ind_set and lc == 0 and lp == 0:
                new_stocks[gid] = 0
                continue
            min_ref = min_ref_map.get(gid, Fraction(0, 1))
            ref_rate = max(lc, half * lp, min_ref)
            if lp > 0 or gid in spec_set:
                days = PRODUCER_STOCK_DAYS
            elif gid in staple_set:
                days = CONSUMER_STAPLE_STOCK_DAYS
            else:
                days = CONSUMER_OTHER_STOCK_DAYS
            qty_int = max(1, int(round(ref_rate * days)))
            new_stocks[gid] = qty_int
        # Preserve any unexpected extra key if present
        for k, v in old_stocks.items():
            if k not in new_stocks:
                new_stocks[k] = int(str(v))
        city["initial_stocks"] = new_stocks


def _downsize_official_staples(traders: list[dict[str, Any]]) -> int:
    count = 0
    for tr in traders:
        if tr.get("actor_tier") != "official_staple":
            continue
        tr["initial_cash"] = OFFICIAL_STAPLE_CASH_STR
        for fl in tr.get("fleets", []):
            ships = list(fl.get("ships", []))
            if not ships:
                raise AssertionError(f"{tr['trader_id']} fleet has no ships")
            first_ship = ships[0]
            if first_ship.get("ship_type_id") != "shachuan":
                raise AssertionError(
                    f"{tr['trader_id']} first ship is {first_ship.get('ship_type_id')}, expected shachuan"
                )
            fl["ships"] = [first_ship]
        tr["status"] = OFFICIAL_STAPLE_STATUS
        count += 1
    return count


def main() -> int:
    wm_path = DATA_DIR / "world_map.json"
    wm = _load_json(wm_path)
    recipes_data = _load_json(DATA_DIR / "recipes.json")
    cons_data = _load_json(DATA_DIR / "consumption.json")
    rules_data = _load_json(DATA_DIR / "economy_rules.json")

    rec_map = _compute_recipes_map(recipes_data)
    per_capita: dict[str, dict[str, str]] = cons_data["per_capita_daily"]
    min_ref_map = {
        str(k): Fraction(str(v))
        for k, v in rules_data["pricing"]["min_reference_rates_by_good"].items()
    }

    cities: list[dict[str, Any]] = wm["cities"]
    cities_by_id = {str(c["city_id"]): c for c in cities}

    print("[1/4] Relocating porcelain & lacquerware workshops...")
    for line in _relocate_luxury_workshops(cities_by_id):
        print(line)
    _verify_pop_and_employment(cities, rec_map)

    print("[2/4] Trimming over-produced T1 workshops...")
    for line in _trim_t1_overproduction(cities, rec_map, per_capita):
        print(line)
    _verify_pop_and_employment(cities, rec_map)

    print("[3/4] Recalibrating Day-0 initial_stocks...")
    _recalibrate_initial_stocks(cities, rec_map, per_capita, min_ref_map)

    print("[4/4] Downsizing official_staple fleets to 1 shachuan & 90000 cash...")
    off_count = _downsize_official_staples(wm["traders"])
    print(f"  [official_staple] updated {off_count} accounts")

    wm["status"] = "G36B 結構性緊平衡、瓷漆副產地分散、去泡沫開局庫存與單船極限救急漕運"

    wm_text = json.dumps(wm, indent=2, ensure_ascii=False) + "\n"
    json.loads(wm_text, parse_float=_reject_float)
    wm_path.write_text(wm_text, encoding="utf-8")

    # Print final supply/demand table
    prod, pop_cons, ws_cons = _compute_supply_demand(cities, rec_map, per_capita)
    print("\n=== Final Day-0 Supply/Demand (18 Civilian/Industrial Goods) ===")
    for gid in CIVILIAN_18_GOODS:
        dem = pop_cons[gid] + ws_cons[gid]
        ratio = prod[gid] / dem if dem > 0 else Fraction(0, 1)
        print(
            f"  {gid:12s} prod={float(prod[gid]):7.2f} dem={float(dem):7.2f} ratio={float(ratio):.4f}x"
        )

    # Validate via Python core loader / validator / builder
    from silver_sim.pricing import PriceBand
    from silver_sim.world_data import (
        build_world_from_data,
        load_world_data,
        validate_world_data,
    )

    bundle = load_world_data(DATA_DIR)
    issues = validate_world_data(bundle)
    if issues:
        print(f"\n[ERROR] validate_world_data failed ({len(issues)} issues):", file=sys.stderr)
        for iss in issues:
            print(f"  - {iss}", file=sys.stderr)
        return 1

    built = build_world_from_data(bundle, seed_override=42)
    world = built.world
    band_counts: dict[str, int] = defaultdict(int)
    bad_band_cells: list[str] = []
    for cid in world.list_city_ids():
        sim = world.get_city(cid)
        for gid in CIVILIAN_18_GOODS:
            if gid not in sim.tracked_goods:
                continue
            ref = sim.market.pricing_reference_rate.consumption_of(gid)
            stock_q = sim.city_warehouse.quantity_of(gid)
            band = sim.market.price_model.band_at(
                gid,
                stock_q,
                ref,
                is_specialty=sim.market.is_specialty(gid),
            )
            band_counts[band.name] += 1
            if band in (PriceBand.BAND_3_SURPLUS, PriceBand.BAND_4_GLUT):
                bad_band_cells.append(f"{cid}:{gid}={band.name}")

    print("\n=== Day-0 Price Band Distribution (18 cities × 18 goods) ===")
    for k in sorted(band_counts.keys()):
        print(f"  {k}: {band_counts[k]}")
    if bad_band_cells:
        print(f"[WARNING] Found Band 3/4 cells at Day-0: {bad_band_cells[:20]}", file=sys.stderr)
        return 1

    print("\n[OK] G36B calibration and validation passed (0 errors, 0 Band 3, 0 Band 4).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
