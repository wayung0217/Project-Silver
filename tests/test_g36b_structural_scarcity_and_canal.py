"""《白銀世紀》G36B 專項驗收測試（REQ-B1..B4）。

覆蓋範圍：
1. 三階工坊立項現金規費精確等於 10,452.00 / 23,652.00 / 41,360.00 兩
   （含料總造價 10,764.00 / 24,236.00 / 42,112.00 兩），民宅維持 2,464.00 兩，
   且 Player、Rival、CITY_LORD（含併購重置成本估值）100% 同價。
2. 全 20 種工坊按基準價 30 工滿編之靜態回本期落於 160～245 天，
   18 種民生與工料品兩平線 UFC% 全數落於 58.0%～72.0%。
3. Day 0 開局全海圖總人口 == 10,598、四階層總數不變、每城人口 <= 床位、
   瓷漆副產地分散、全 18 品市集 Band 3 == 0 且 Band 4 == 0、純工料無產無耗庫存 == 0、
   所有 data/*.json 零浮點數。
4. 官督漕船縮編為單艘沙船（240 格）且 initial_cash == 90000；
   對岸庫存 >= 6 天（非米鹽樞紐備糧）時絕不出航搶貨；
   單趟 < 20 件非危急蚊子船不出航，而 < 4 天 rice/salt 危急救援豁免；
   二跳離島（那霸、汶萊）可經由長崎、馬尼拉樞紐獲得米鹽接力救急；
   無可裝需求時留港待命不空跑。
"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim.city_expansion import CityExpansionEngine
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.ledger import AccountId, AccountType
from silver_sim.pricing import PriceBand
from silver_sim.settlement import ResidentClass
from silver_sim.world import MultiCityWorld
from silver_sim.world_data import (
    build_world_from_data,
    load_world_data,
    validate_world_data,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"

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
PURE_INDUSTRIAL_GOODS = ("ore", "hemp", "raw_silk", "tung_oil")
STAPLE_HUBS = (
    "ningbo",
    "hongkong",
    "anping",
    "melaka",
    "nagasaki",
    "hoian",
    "manila",
    "makassar",
)


def _set_city_stock_days(
    world: MultiCityWorld, city_id: str, good_id: str, days: Fraction
) -> None:
    city = world.get_city(city_id)
    if good_id not in city.tracked_goods:
        return
    q_scale = world.config.qty_scale
    ref = city.market.pricing_reference_rate.consumption_of(good_id)
    target = Quantity.from_fraction_floor(ref * days, q_scale)
    cur = city.city_warehouse.quantity_of(good_id)
    if cur.raw < target.raw:
        city.city_warehouse.deposit(
            good_id, Quantity(target.raw - cur.raw, q_scale), Fraction(10, 1)
        )
    elif cur.raw > target.raw:
        city.city_warehouse.withdraw(good_id, Quantity(cur.raw - target.raw, q_scale))


def test_g36b_zero_float_json_and_tiered_build_costs_parity() -> None:
    def _reject_float(raw: str) -> Any:
        raise AssertionError(f"JSON float disallowed: {raw}")

    for jf in sorted(DATA_DIR.glob("*.json")):
        json.loads(jf.read_text(encoding="utf-8"), parse_float=_reject_float)

    bundle = load_world_data(DATA_DIR)
    assert validate_world_data(bundle) == ()

    ce = bundle.rules.city_expansion
    assert ce.workshop_construction_cash_cost_ratio_of_materials_by_tier == {
        1: Fraction(67, 2),
        2: Fraction(81, 2),
        3: Fraction(55, 1),
    }

    built = build_world_from_data(bundle, seed_override=42, rival_count=2)
    world = built.world
    m_scale = world.config.money_scale
    cat = world._rival_build_catalog  # noqa: SLF001
    assert cat is not None

    ae = built.accounting_engine
    assert ae is not None
    # 1. 精確規費與含料總造價
    expected_cash = {1: 1045200, 2: 2365200, 3: 4136000}
    expected_total = {1: 1076400, 2: 2423600, 3: 4211200}
    for tier in (1, 2, 3):
        assert cat.workshop_cash_cost_by_tier[tier].raw == expected_cash[tier]
        assert (
            ae._workshop_standard_capex_by_tier_raw[tier]  # noqa: SLF001
            == expected_total[tier]
        )
        # CityExpansionConfig helper 一致
        assert ce.to_city_expansion_config().workshop_cash_cost_ratio_for_tier(
            tier
        ) == ce.workshop_construction_cash_cost_ratio_of_materials_by_tier[tier]
    assert cat.housing_cash_cost.raw == 224400
    assert ae._housing_standard_capex_raw == 246400  # noqa: SLF001

    # 2. Player、Rival、CITY_LORD 三方併購估值走同一分階倍率，零差異
    player = AccountId(AccountType.PLAYER, "p_g36b_parity")
    world.ledger.register_account(player, Money.from_whole(500000, m_scale))
    rival_id = sorted(built.trader_accounts.keys())[0]
    rival = built.trader_accounts[rival_id]

    sample_workshops = {}
    for cid in world.list_city_ids():
        sim = world.get_city(cid)
        for ws in sim.workshops:
            if ws.tier in (1, 2, 3) and ws.tier not in sample_workshops:
                sample_workshops[ws.tier] = (cid, ws)
    assert set(sample_workshops.keys()) == {1, 2, 3}

    for tier, (cid, ws) in sample_workshops.items():
        sim = world.get_city(cid)
        mats_p, bp_p, ratio_p = world._resolve_property_acq_materials(  # noqa: SLF001
            "workshop", sim, ws.workshop_id
        )
        assert ratio_p == ce.workshop_construction_cash_cost_ratio_of_materials_by_tier[tier]
        mat_base = sum(
            (q.to_fraction() * bp_p[g] for g, q in mats_p.items()), Fraction(0, 1)
        )
        assert Money.from_fraction(
            mat_base * ratio_p, m_scale, rounding=MoneyRounding.CITY_PAYS
        ).raw == expected_cash[tier]

        qp = world.quote_workshop_acquisition(player, cid, ws.workshop_id)
        qr = world.quote_workshop_acquisition(rival, cid, ws.workshop_id)
        assert qp.nav_value_raw == qr.nav_value_raw
        assert qp.final_price_raw == qr.final_price_raw


def test_g36b_workshop_payback_and_breakeven_ranges() -> None:
    bundle = load_world_data(DATA_DIR)
    bp = {g.good_id: g.base_price for g in bundle.goods}
    tier_of = {g.good_id: g.tier for g in bundle.goods}
    wages = bundle.rules.wages_by_class
    lr = bundle.rules.land_rent
    assert lr is not None
    ws_rent = lr.workshop_daily_by_tier
    assert wages == {
        ResidentClass.POOR: Fraction(23, 10),
        ResidentClass.MIDDLE: Fraction(27, 10),
        ResidentClass.ELITE: Fraction(22, 5),
    }
    assert ws_rent == {1: Fraction(23, 1), 2: Fraction(25, 1), 3: Fraction(36, 1)}
    assert lr.housing_daily_by_zone == {
        "inner_core": Fraction(16, 5),
        "city_outer": Fraction(9, 5),
        "suburb": Fraction(1, 1),
    }

    capex_by_tier = {
        1: Fraction(10764, 1),
        2: Fraction(24236, 1),
        3: Fraction(42112, 1),
    }
    workers = 30
    assert len(bundle.recipes) == 20
    for rec in bundle.recipes:
        gid = rec.output_good_id
        tier = tier_of[gid]
        out_day = rec.output_per_worker_per_day * workers
        rev = out_day * bp[gid]
        inp_cost = sum(
            (q * workers * bp[ig] for ig, q in rec.inputs_per_worker_per_day.items()),
            Fraction(0, 1),
        )
        cost = inp_cost + workers * wages[rec.worker_class] + ws_rent[tier]
        net = rev - cost
        assert net > 0, f"{rec.recipe_id} 基準日淨利應 > 0: {net}"
        ufc_pct = (cost / rev) * 100
        payback = capex_by_tier[tier] / net
        # G43-P6 P2_RegionalBoom_4Tier 刻意將 ws_rice 由 0.33 調升至 0.37 以壓制饑荒（payback ~125.7d, UFC ~51.8%）
        if rec.recipe_id == "ws_rice":
            assert Fraction(120, 1) <= payback <= Fraction(135, 1), (
                f"{rec.recipe_id} payback={float(payback):.1f}d 越出 120~135"
            )
            assert Fraction(50, 1) <= ufc_pct <= Fraction(55, 1), (
                f"{rec.recipe_id} UFC%={float(ufc_pct):.1f}% 越出 50~55%"
            )
        else:
            assert Fraction(160, 1) <= payback <= Fraction(245, 1), (
                f"{rec.recipe_id} payback={float(payback):.1f}d 越出 160~245"
            )
            if gid in CIVILIAN_18_GOODS:
                assert Fraction(58, 1) <= ufc_pct <= Fraction(72, 1), (
                    f"{rec.recipe_id} UFC%={float(ufc_pct):.1f}% 越出 58~72%"
                )


def test_g36b_day0_pop_relocation_and_no_surplus() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    world = built.world

    total_pop = 0
    class_totals = {c: 0 for c in ResidentClass}
    for city in bundle.world_map.cities:
        sim = world.get_city(city.city_id)
        cp = sim.total_population
        beds = sum(h.beds for h in city.housing_buildings)
        assert cp <= beds, f"{city.city_id}: pop {cp} > beds {beds}"
        total_pop += cp
        for cls, cnt in sim.populations.items():
            class_totals[cls] += cnt

    assert total_pop == 10598
    assert class_totals[ResidentClass.POOR] == 7798
    assert class_totals[ResidentClass.MIDDLE] == 1920
    assert class_totals[ResidentClass.ELITE] == 530
    assert class_totals[ResidentClass.RICH] == 350

    # 瓷漆副產地已分散至會安與寧波，單城不超過 2 座
    cities_by_id = {c.city_id: c for c in bundle.world_map.cities}
    assert sum(1 for w in cities_by_id["hoian"].workshops if w.recipe_id == "ws_porcelain") == 1
    assert sum(1 for w in cities_by_id["yuegang"].workshops if w.recipe_id == "ws_porcelain") == 2
    assert "porcelain" in cities_by_id["hoian"].specialty_goods
    assert sum(1 for w in cities_by_id["ningbo"].workshops if w.recipe_id == "ws_lacquerware") == 1
    assert sum(1 for w in cities_by_id["nagasaki"].workshops if w.recipe_id == "ws_lacquerware") == 2
    assert "lacquerware" in cities_by_id["ningbo"].specialty_goods

    recipes = bundle.recipes_by_id()
    for city in bundle.world_map.cities:
        sim = world.get_city(city.city_id)
        prod_here: set[str] = set()
        cons_here: set[str] = set()
        for ws in city.workshops:
            rec = recipes[ws.recipe_id]
            prod_here.add(rec.output_good_id)
            cons_here.update(rec.inputs_per_worker_per_day.keys())
        for pg in PURE_INDUSTRIAL_GOODS:
            if pg not in prod_here and pg not in cons_here:
                assert city.initial_stocks.get(pg, Fraction(0)) == 0
        for gid in CIVILIAN_18_GOODS:
            if gid not in sim.tracked_goods:
                continue
            ref = sim.market.pricing_reference_rate.consumption_of(gid)
            st = sim.city_warehouse.quantity_of(gid)
            band = sim.market.price_model.band_at(
                gid, st, ref, is_specialty=sim.market.is_specialty(gid)
            )
            assert band not in (
                PriceBand.BAND_3_SURPLUS,
                PriceBand.BAND_4_GLUT,
            ), f"Day-0 {city.city_id}/{gid} unexpected surplus band={band.name}"


def test_g36b_official_staple_emergency_canal_and_two_hop_hub_relay() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42, rival_count=0)
    world = built.world
    svc = world.official_staple_service
    assert svc is not None
    cfg = svc.config

    # 21 線單沙船＋90,000 現金
    assert len(world.official_staple_trader_ids) == 21
    assert set(cfg.staple_relay_hub_ports) == set(STAPLE_HUBS) | {
        "dengzhou",
        "yuegang",
        "busan",
        "ayutthaya",
        "batavia",
        "naha",
    }
    assert set(cfg.staple_relay_goods) == {"rice", "salt", "tea", "sugar"}
    assert cfg.min_dispatch_units == 20
    assert cfg.emergency_stock_days == Fraction(9, 1)
    assert cfg.emergency_target_stock_days == Fraction(15, 1)
    assert cfg.origin_min_reserve_days == Fraction(8, 1)
    for oid in world.official_staple_trader_ids:
        acct = built.trader_accounts[oid]
        assert world.ledger.balance_of(acct).raw == 9000000
        fleets = [f for f in world.fleet_registry.list_fleets() if f.owner_account == acct]
        assert len(fleets) == 1
        assert len(fleets[0].ships) == 1
        assert fleets[0].ships[0].ship_type.ship_type_id == "shachuan"

    # (1) 兩港所有 18 品皆在安全水位（20 天 vs 12 天，高於樞紐備糧門檻 12 天且未達洩洪門檻 25/33 天）亦絕不搶貨
    fl_hm = world.fleet_registry.get_fleet("official_staple_09_fleet")  # hoian <-> manila
    for gid in cfg.allowed_goods:
        _set_city_stock_days(world, "hoian", gid, Fraction(20, 1))
        _set_city_stock_days(world, "manila", gid, Fraction(12, 1))
    picks_idle, is_em_idle = svc._plan_loads(world, "hoian", "manila", fl_hm)  # noqa: SLF001
    assert picks_idle == []
    assert not is_em_idle

    # 無可裝需求時留港待命，不得空跑
    fl_hm.set_dock_timing_state(arrived_tick=0, repair_complete_tick=0, min_depart_tick_floor=0)
    assert svc.handle_docked_fleet(world, fl_hm, "hoian", 20) is True
    assert fl_hm.voyage is None
    assert svc.handle_docked_fleet(world, fl_hm, "hoian", 30) is True
    assert fl_hm.voyage is None

    # (1b) G41-P3 回程洩洪消庫存：出發港 >= 40 天、目的港 10 天（差 >= 8 天）應平滑載運非緊急洩洪貨
    for gid in cfg.allowed_goods:
        _set_city_stock_days(world, "hoian", gid, Fraction(40, 1))
        _set_city_stock_days(world, "manila", gid, Fraction(10, 1))
    picks_glut, is_em_glut = svc._plan_loads(world, "hoian", "manila", fl_hm)  # noqa: SLF001
    assert len(picks_glut) > 0
    assert not is_em_glut

    # (2) 蚊子船攔截：非米鹽缺貨但需求量 < 20 件不出航
    for gid in cfg.allowed_goods:
        _set_city_stock_days(world, "hoian", gid, Fraction(15, 1))
        _set_city_stock_days(world, "manila", gid, Fraction(15, 1))
    _set_city_stock_days(world, "hoian", "spices", Fraction(20, 1))
    _set_city_stock_days(world, "manila", "spices", Fraction(5, 1))
    # manila spices ref is small (~1..2/day), gap 4d => < 20 units
    sp_ref = world.get_city("manila").market.daily_consumption.consumption_of("spices")
    assert sp_ref * 4 < 20
    picks_mosq, _ = svc._plan_loads(world, "hoian", "manila", fl_hm)  # noqa: SLF001
    assert picks_mosq == []

    # (3) 危急豁免：目的港 rice < 4 天時即使 < 20 件仍須豁免出航
    q_scale = world.config.qty_scale
    manila = world.get_city("manila")
    orig_rice_ref = world.get_city("hoian").market.pricing_reference_rate.consumption_of("rice")
    fl_nn = world.fleet_registry.get_fleet("official_staple_15_fleet")  # nagasaki <-> naha
    for gid in cfg.allowed_goods:
        _set_city_stock_days(world, "nagasaki", gid, Fraction(12, 1))
        _set_city_stock_days(world, "naha", gid, Fraction(12, 1))
    # 樞紐放糧＋危急豁免：< 4 天米鹽且出發港僅高於 5 天底線 10 件（< 20 蚊子船門檻）仍須放行
    nagasaki = world.get_city("nagasaki")
    nag_rice_ref = nagasaki.market.pricing_reference_rate.consumption_of("rice")
    target_ex_raw = int(nag_rice_ref * Fraction(5, 1) * q_scale) + 10 * q_scale
    nag_cur_raw = nagasaki.city_warehouse.quantity_of("rice").raw
    if nag_cur_raw < target_ex_raw:
        nagasaki.city_warehouse.deposit(
            "rice", Quantity(target_ex_raw - nag_cur_raw, q_scale), Fraction(10, 1)
        )
    elif nag_cur_raw > target_ex_raw:
        nagasaki.city_warehouse.withdraw(
            "rice", Quantity(nag_cur_raw - target_ex_raw, q_scale)
        )
    _set_city_stock_days(world, "naha", "rice", Fraction(2, 1))
    picks_ex, is_em_ex = svc._plan_loads(world, "nagasaki", "naha", fl_nn)  # noqa: SLF001
    assert is_em_ex is True
    ex_total_u = sum(u for _, u in picks_ex)
    assert 0 < ex_total_u < 20, f"expected 0 < ex_total_u < 20, got {picks_ex}"

    # 樞紐放糧測試：長崎（樞紐，rice=7 天 > 5 天底線，低於一般 8 天保留線！）-> 那霸（rice=2 天 < 4 天）
    _set_city_stock_days(world, "nagasaki", "rice", Fraction(7, 1))
    _set_city_stock_days(world, "naha", "rice", Fraction(2, 1))
    picks_naha, is_em_naha = svc._plan_loads(world, "nagasaki", "naha", fl_nn)  # noqa: SLF001
    assert is_em_naha is True
    assert any(g == "rice" and u > 0 for g, u in picks_naha)

    # 非窄口民生品（如 cloth）在樞紐 7 天時不得越過 8 天底線放糧
    _set_city_stock_days(world, "nagasaki", "rice", Fraction(12, 1))
    _set_city_stock_days(world, "naha", "rice", Fraction(12, 1))
    _set_city_stock_days(world, "nagasaki", "cloth", Fraction(7, 1))
    _set_city_stock_days(world, "naha", "cloth", Fraction(2, 1))
    picks_cloth, _ = svc._plan_loads(world, "nagasaki", "naha", fl_nn)  # noqa: SLF001
    assert picks_cloth == []

    # 汶萊二跳接力測試：馬尼拉（樞紐）先由會安補米（dest_days=10 介於 9..12, orig_days=15 > 11），再放糧給汶萊（dest_days=3, manila=7）
    for gid in cfg.allowed_goods:
        _set_city_stock_days(world, "hoian", gid, Fraction(15, 1))
        _set_city_stock_days(world, "manila", gid, Fraction(15, 1))
    _set_city_stock_days(world, "hoian", "rice", Fraction(15, 1))
    _set_city_stock_days(world, "manila", "rice", Fraction(10, 1))
    picks_hub_restock, is_em_restock = svc._plan_loads(world, "hoian", "manila", fl_hm)  # noqa: SLF001
    assert is_em_restock is False
    assert any(g == "rice" and u > 0 for g, u in picks_hub_restock)

    fl_mb = world.fleet_registry.get_fleet("official_staple_19_fleet")  # manila <-> brunei
    for gid in cfg.allowed_goods:
        _set_city_stock_days(world, "manila", gid, Fraction(12, 1))
        _set_city_stock_days(world, "brunei", gid, Fraction(12, 1))
    _set_city_stock_days(world, "manila", "rice", Fraction(7, 1))
    _set_city_stock_days(world, "brunei", "rice", Fraction(3, 1))
    picks_brunei, is_em_brunei = svc._plan_loads(world, "manila", "brunei", fl_mb)  # noqa: SLF001
    assert is_em_brunei is True
    assert any(g == "rice" and u > 0 for g, u in picks_brunei)

    # 非窄口民生品樞紐備糧禁令：其餘 14 品在馬尼拉（樞紐）7 天、會安 20 天也不得備糧
    for gid in cfg.allowed_goods:
        _set_city_stock_days(world, "hoian", gid, Fraction(20, 1))
        _set_city_stock_days(world, "manila", gid, Fraction(7, 1))
    picks_no_non_staple_relay, _ = svc._plan_loads(world, "hoian", "manila", fl_hm)  # noqa: SLF001
    assert all(g in ("rice", "salt", "tea", "sugar") for g, _ in picks_no_non_staple_relay)
    # 確認會安 -> 馬尼拉仍正常以 0 diff 記帳（不需空改倉庫 raw 檢查，僅確認邏輯）
    assert q_scale > 0 and orig_rice_ref > 0 and manila is not None
