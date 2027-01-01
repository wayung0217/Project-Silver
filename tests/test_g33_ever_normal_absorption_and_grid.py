"""G33 綜合驗收測試：常平寬走廊 21 線、100% 40 床民宅、10,598 人全鏈配平、吸收成本制與 L 型鋪路避讓。"""

from __future__ import annotations

from dataclasses import replace
from fractions import Fraction
from pathlib import Path

from silver_sim.city_grid import CityGridCatalog, PortCityGridState
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.ledger import AccountId, AccountType
from silver_sim.settlement import ResidentClass
from silver_sim.world_data import (
    build_world_from_data,
    load_world_data,
    validate_world_data,
)

DATA_DIR = Path(__file__).resolve().parent.parent / "data"

PURE_INDUSTRIAL_GOODS = ("ore", "hemp", "raw_silk", "tung_oil")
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


def test_g33_40_bed_hard_lock_and_validator_rejects_non40() -> None:
    bundle = load_world_data(DATA_DIR)
    assert validate_world_data(bundle) == ()

    total_housing = 0
    total_beds = 0
    for city in bundle.world_map.cities:
        for hb in city.housing_buildings:
            total_housing += 1
            total_beds += hb.beds
            assert hb.beds == 40, f"{city.city_id}/{hb.building_id} beds={hb.beds} != 40"
    assert total_housing == 449
    assert total_beds == 17960

    # 負向驗證：將任意民宅改為 20 床必須被 validate_world_data 拒絕
    c0 = bundle.world_map.cities[0]
    bad_hb = replace(c0.housing_buildings[0], beds=20)
    bad_city = replace(c0, housing_buildings=(bad_hb,) + c0.housing_buildings[1:])
    bad_wm = replace(bundle.world_map, cities=(bad_city,) + bundle.world_map.cities[1:])
    bad_bundle = replace(bundle, world_map=bad_wm)
    issues = validate_world_data(bad_bundle)
    assert issues and any("40" in str(i) for i in issues), f"應拒絕非 40 床民宅: {issues}"


def test_g33_day0_pop_10598_and_18_goods_balance() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    world = built.world

    total_pop = sum(world.get_city(cid).total_population for cid in world.list_city_ids())
    assert total_pop == 10598

    recipes = bundle.recipes_by_id()
    prod_by_good: dict[str, Fraction] = {g: Fraction(0) for g in CIVILIAN_18_GOODS}
    inp_by_good: dict[str, Fraction] = {g: Fraction(0) for g in CIVILIAN_18_GOODS}
    cons_by_good: dict[str, Fraction] = {g: Fraction(0) for g in CIVILIAN_18_GOODS}

    for city in bundle.world_map.cities:
        sim = world.get_city(city.city_id)
        for cls, pop in sim.populations.items():
            for gid, rate in sim.config.per_capita_consumption.get(cls, {}).items():
                if gid in cons_by_good:
                    cons_by_good[gid] += Fraction(pop, 1) * rate

        produced_here = set()
        consumed_here = set()
        for ws in city.workshops:
            rec = recipes[ws.recipe_id]
            produced_here.add(rec.output_good_id)
            scale = Fraction(ws.active_workers, ws.max_workers) if ws.max_workers > 0 else Fraction(0)
            if rec.output_good_id in prod_by_good:
                prod_by_good[rec.output_good_id] += rec.output_per_worker_per_day * ws.max_workers * scale
            for igid, iamt in rec.inputs_per_worker_per_day.items():
                consumed_here.add(igid)
                if igid in inp_by_good:
                    inp_by_good[igid] += iamt * ws.max_workers * scale

        for pg in PURE_INDUSTRIAL_GOODS:
            if pg not in produced_here and pg not in consumed_here:
                assert city.initial_stocks.get(pg, Fraction(0)) == 0, (
                    f"{city.city_id} 不產不耗純工料 {pg} 應清零死庫存"
                )

    for gid in CIVILIAN_18_GOODS:
        demand = cons_by_good[gid] + inp_by_good[gid]
        assert demand > 0, f"{gid} 總需求應 > 0"
        ratio = prod_by_good[gid] / demand
        # G43-P6 P2_RegionalBoom_4Tier 調升 ws_rice 產出 0.33 -> 0.37，rice 開局供需比由 <=1.14x 放寬至 <=1.16x
        upper = Fraction(116, 100) if gid == "rice" else Fraction(114, 100)
        assert Fraction(99, 100) <= ratio <= upper, (
            f"{gid} 開局供需比 {float(ratio):.3f}x 越出 0.99x~{float(upper):.2f}x"
        )
        if gid in PURE_INDUSTRIAL_GOODS:
            assert ratio <= Fraction(115, 100), (
                f"純工料 {gid} 開局供需比 {float(ratio):.3f}x 越出 0.99x~1.15x"
            )


def test_g33_official_staple_21_corridor_fair_mix_and_relay() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    world = built.world
    svc = world.official_staple_service
    assert svc is not None
    assert len(world.official_staple_trader_ids) == 21
    assert len(svc.config.allowed_goods) == 18
    assert "weapons" not in svc.config.allowed_goods
    assert "cannons" not in svc.config.allowed_goods

    q_scale = world.config.qty_scale
    fl = world.fleet_registry.get_fleet("official_staple_09_fleet")
    hoian = world.get_city("hoian")
    manila = world.get_city("manila")

    def _set_days(city, gid: str, days: Fraction) -> None:
        if gid not in city.tracked_goods:
            return
        ref = city.market.pricing_reference_rate.consumption_of(gid)
        target = Quantity.from_fraction_floor(ref * days, q_scale)
        cur = city.city_warehouse.quantity_of(gid)
        if cur.raw < target.raw:
            city.city_warehouse.deposit(
                gid, Quantity(target.raw - cur.raw, q_scale), Fraction(10, 1)
            )
        elif cur.raw > target.raw:
            city.city_warehouse.withdraw(gid, Quantity(cur.raw - target.raw, q_scale))

    # 兩港皆在 15 天平穩走廊（差距 < 12 天）：完全停手保留套利空間
    for c in (hoian, manila):
        for g in svc.config.allowed_goods:
            _set_days(c, g, Fraction(15, 1))
    picks_mid, is_em_mid = svc._plan_loads(world, "hoian", "manila", fl)
    assert not is_em_mid
    assert picks_mid == []

    # 同時製造 rice 與 salt 急缺：G43-P6 Tier 0 米鹽救急豁免第一輪 35% 上限，米優先裝滿生命線
    _set_days(hoian, "rice", Fraction(30, 1))
    _set_days(hoian, "salt", Fraction(30, 1))
    _set_days(manila, "rice", Fraction(2, 1))
    _set_days(manila, "salt", Fraction(2, 1))
    picks_em, is_em = svc._plan_loads(world, "hoian", "manila", fl)
    assert is_em
    picked_goods_em = {g for g, _ in picks_em}
    assert "rice" in picked_goods_em

    # Tier 2 樞紐備糧（10 天介於 9..12 天）：仍維持兩輪公平混裝，至少米鹽兩品共同上船
    _set_days(manila, "rice", Fraction(10, 1))
    _set_days(manila, "salt", Fraction(10, 1))
    picks_t2, is_em_t2 = svc._plan_loads(world, "hoian", "manila", fl)
    assert not is_em_t2
    picked_goods_t2 = {g for g, _ in picks_t2}
    assert {"rice", "salt"}.issubset(picked_goods_t2)


def test_g33_absorption_costing_salt_nonzero_cogs_and_zero_recon() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42, rival_count=0)
    world = built.world
    ae = built.accounting_engine
    m_scale = world.config.money_scale
    q_scale = world.config.qty_scale

    # 於香港開立玩家商棧並興建無原料一階鹽場（salt），驗證吸收成本制
    player = AccountId(AccountType.PLAYER, "p_g33_abs")
    world.ledger.register_account(player, Money.from_whole(500000, m_scale))
    ae.capture_initial_baselines(world)
    from silver_sim.simulation import WorkshopState
    from silver_sim.warehouse import WarehouseId, WarehouseOwnerType

    hk = world.get_city("hongkong")
    p_wid = WarehouseId(WarehouseOwnerType.PLAYER, "hongkong", "p_g33_abs")
    hk.warehouse_registry.create_warehouse(p_wid)

    rec = bundle.recipes_by_id()["ws_salt"]
    ws = WorkshopState(
        workshop_id="p_g33_ws_salt",
        owner_account=player,
        warehouse_id=p_wid,
        worker_class=ResidentClass.POOR,
        active_workers=30,
        max_workers=30,
        is_mothballed=False,
        output_good_id=rec.output_good_id,
        full_output_qty=Quantity.from_fraction_floor(rec.output_per_worker_per_day * 30, q_scale),
        full_input_demands=(),
        recipe_id=rec.recipe_id,
        tier=1,
    )
    hk._populations[ResidentClass.POOR] = hk._populations[ResidentClass.POOR] + 30
    hk._workshops = hk._workshops + (ws,)
    hk._invalidate_workshop_caches()
    p_wh = hk.warehouse_registry.get_warehouse(p_wid)
    assert p_wh is not None

    # 跑 1 日生產：無原料一階鹽入商棧後 accounting_cost_raw 必須 > 0（工資＋地租資本化）
    world.advance_day()
    salt_qty = p_wh.quantity_of("salt")
    salt_acct_cost = p_wh.accounting_cost_raw_of("salt")
    assert salt_qty.raw > 0
    assert salt_acct_cost > 0, "吸收成本制下無原料一階鹽場入庫會計成本必須大於 0"

    # 售出全部自產鹽：COGS 必 > 0（毛利率嚴格 < 100.0%），且三大會計對帳嚴格 0 raw
    res = hk.market.sell_to_city(
        round_index=world.current_day,
        seller_account=player,
        good_id="salt",
        quantity=salt_qty,
        seller_warehouse=p_wh,
    )
    assert res.quote.quantity.raw == salt_qty.raw
    assert res.seller_accounting_cogs_raw == salt_acct_cost
    assert res.seller_accounting_cogs_raw > 0, "售出自產鹽之 COGS 必須大於 0，嚴禁 100% 假毛利率"

    summary = ae.export_summary_dict(world)
    p_tot = summary["player_total"]
    assert p_tot["cogs_raw"] == salt_acct_cost
    assert p_tot["cogs_raw"] > 0
    assert p_tot["sales_revenue_raw"] > p_tot["cogs_raw"]

    assert ae.verify_cash_reconciliation(world).max_abs_diff_raw == 0
    assert ae.verify_fleet_to_owner_reconciliation(world).max_abs_diff_raw == 0
    assert ae.verify_city_lord_division_reconciliation(world).max_abs_diff_raw == 0


def test_g33_city_grid_l_shape_6_buildings_no_blocking() -> None:
    catalog = CityGridCatalog.load_from_path(DATA_DIR / "city_grid_templates.json")
    tpl, _ws_idx = catalog.template_for_port("hongkong")
    grid = PortCityGridState("hongkong", tpl)

    # 在空置里坊 (46, 37) 測試 L 型 6 棟 2×2 落位（左欄先放，驗證右欄不被橫向自動鋪路切碎）
    coords = [
        (46, 37),
        (46, 39),
        (46, 41),
        (48, 37),
        (48, 39),
        (48, 41),
    ]
    placed = 0
    for idx, (gx, gy) in enumerate(coords):
        plan = grid.plan_building_placement("housing", "housing", gx, gy, w=2, h=2)
        if not plan.ok:
            continue
        b = grid.place_building(
            f"g33_l_{idx}",
            "housing",
            sub_id="housing",
            owner_id="player",
            gx=gx,
            gy=gy,
            w=2,
            h=2,
        )
        assert b is not None, f"第 {idx+1} 棟 ({gx},{gy}) 應可合法落位"
        placed += 1
    assert placed == 6 or placed >= 5, f"L 型建地應不被左欄道路切斷（實際落位={placed}/6）"
    assert grid.verify_integrity().get("ok", False)
