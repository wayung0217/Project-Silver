"""《白銀世紀》四帳分離（CITY / CITY_LORD / CITY_TREASURY / governor_account）、方案 A 地租、雙分部會計與三賽道 ROI 測試。"""

from __future__ import annotations

import copy
import dataclasses
from fractions import Fraction
from pathlib import Path
from typing import Any

import pytest

from scripts.acceptance_scorecard import extract_scorecard, format_scorecard_markdown
from scripts.l4b2_report_helpers import (
    build_l4b2_report_payload,
    collect_initial_ships_by_type,
)
from silver_sim import (
    AccountId,
    AccountType,
    BuyOrderPurpose,
    CityExpansionEngine,
    ConstructionKind,
    DailyLandRentChargeSpec,
    HousingOccupancySpec,
    HousingZoneRing,
    Ledger,
    Money,
    MoneyFlowCategory,
    MoneyRounding,
    Quantity,
    ResidentClass,
    SingleCitySimulation,
    StaleLedgerCursorError,
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
    WorkshopSettlementSpec,
    WorldDataBundle,
    build_world_from_data,
    load_world_data,
    run_daily_settlement,
    validate_world_data,
)
from silver_sim.fleet import FleetStatus, Ship, fleet_buy_from_market
from silver_sim.simulation import _resolve_housing_zone_ring

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"

TEST_SEED = 42
SHORT_DAYS_3 = 3
ARCHIVE_HALF_DAYS = 5
SCORECARD_DAYS_14 = 14
GATE_REVIEW_DAYS_14 = 14
INITIAL_CITY_CASH_WHOLE = 250000
LOW_GATE_CASH_WHOLE = 15000
PASSIVE_LOW_CASH_WHOLE = 5
REMAINING_TINY_CASH_WHOLE = 100
LARGE_TRADER_CASH_WHOLE = 500000
BUYER_FLEET_SHIPS_COUNT = 2
SAMPLE_BUY_QTY_WHOLE = 10
HOUSING_CUSTOM_BEDS_LARGE = 100
HOUSING_STD_BEDS = 40
INNER_CORE_RENT_WHOLE = 7
WORKSHOP_T2_RENT_WHOLE = 12
WORKSHOP_T2_TIER = 2
TEST_STOCK_START_QTY = 1000
TEST_GOOD_UNIT_COST_WHOLE = 10
SCARCE_INPUT_QTY_WHOLE = 10
SCARCE_INPUT_COST_WHOLE = 5
WORKSHOP_FULL_INPUT_QTY = 10
WORKSHOP_FULL_OUTPUT_QTY = 10
WORKSHOP_MAX_WORKERS_SAMPLE = 30
SYNTHETIC_DAYS_SINGLE = 1
SYNTHETIC_DAYS_WAIT = 2
PROFIT_CHECK_ROUND_IDX = 1
MARGIN_TEST_PRICE_DENOM = 100
BUY_ORDER_MAX_MULT = Fraction(2, 1)


def _load_real_bundle() -> WorldDataBundle:
    bundle = load_world_data(DATA_DIR)
    assert validate_world_data(bundle) == ()
    return bundle


def _advance_days(world: Any, days: int) -> list[Any]:
    reports: list[Any] = []
    for _ in range(days):
        day_rep = world.advance_day()
        assert all(
            rec.imbalance.raw == 0
            for rec in day_rep.settlement.global_goods_conservation.records
        )
        reports.append(day_rep)
    return reports


def test_four_account_startup_balances_ownership_and_disabled_fallback() -> None:
    """1. 四帳預設啟用與關閉旗標退回之期初餘額與產權歸屬。"""
    bundle = _load_real_bundle()
    built_on = build_world_from_data(bundle, seed_override=TEST_SEED)
    built_off = build_world_from_data(
        bundle, separate_city_treasury_override=False, seed_override=TEST_SEED
    )

    m_scale = bundle.rules.money_scale
    zero_m = Money.from_whole(0, m_scale)
    fifty_k = Money.from_whole(INITIAL_CITY_CASH_WHOLE, m_scale)
    expected_city_count = len(bundle.world_map.cities)

    assert len(built_on.city_accounts) == expected_city_count
    assert len(built_on.city_lord_accounts) == expected_city_count
    assert len(built_on.city_treasury_accounts) == expected_city_count
    for c in bundle.world_map.cities:
        cid = c.city_id
        sim = built_on.world.get_city(cid)
        c_acct = built_on.city_accounts[cid]
        lord_acct = built_on.city_lord_accounts[cid]
        tr_acct = built_on.city_treasury_accounts[cid]
        assert sim.city_lord_account == lord_acct
        assert sim.municipal_treasury_account == tr_acct
        assert built_on.ledger.balance_of(c_acct) == zero_m
        assert built_on.ledger.balance_of(tr_acct) == zero_m
        assert built_on.ledger.balance_of(lord_acct) == fifty_k
        assert all(ws.owner_account == lord_acct for ws in sim.workshops)
        assert all(hb.owner_account == lord_acct for hb in sim.housing_buildings)

    assert built_off.city_lord_accounts == {}
    assert built_off.city_treasury_accounts == {}
    for c in bundle.world_map.cities:
        cid = c.city_id
        sim_off = built_off.world.get_city(cid)
        c_acct_off = built_off.city_accounts[cid]
        assert sim_off.city_lord_account == c_acct_off
        assert sim_off.municipal_treasury_account == c_acct_off
        assert built_off.ledger.balance_of(c_acct_off) == fifty_k
        assert all(ws.owner_account == c_acct_off for ws in sim_off.workshops)
        assert all(hb.owner_account == c_acct_off for hb in sim_off.housing_buildings)


def test_workshop_market_settlement_and_zero_diff_conservation() -> None:
    """2. 城主工坊向市場免稅按日結鎖定市價買料賣成品、城市倉帳面成本入帳與全圖 0 誤差對帳。"""
    bundle = _load_real_bundle()
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    world = built.world
    world.set_trader_ai_handler(None)
    ae = built.accounting_engine
    assert ae is not None

    target_city_id = next(
        c.city_id
        for c in bundle.world_map.cities
        if any(
            len(ws.full_input_demands) > 0
            for ws in world.get_city(c.city_id).workshops
        )
    )
    lord_acct = built.city_lord_accounts[target_city_id]
    city_acct = built.city_accounts[target_city_id]

    reports = _advance_days(world, SHORT_DAYS_3)
    last_rep = reports[-1]
    city_step = dict(last_rep.settlement.city_reports)[target_city_id]
    ws_groups = city_step.settlement.workshop_group_summaries
    assert any(g.market_settled and g.market_output_revenue_raw > 0 for g in ws_groups)
    assert any(
        g.market_settled and g.market_input_cost_raw > 0 and len(g.inputs_consumed_raw) > 0
        for g in ws_groups
    )

    entries = tuple(world.ledger.iter_entries_since(0))
    assert any(
        e.category is MoneyFlowCategory.MARKET_TRADE
        and e.from_account == lord_acct
        and e.to_account == city_acct
        and e.memo.startswith("ws_market_in:")
        for e in entries
    )
    assert any(
        e.category is MoneyFlowCategory.MARKET_TRADE
        and e.from_account == city_acct
        and e.to_account == lord_acct
        and e.memo.startswith("ws_market_out:")
        for e in entries
    )
    assert not any(
        e.category is MoneyFlowCategory.TRADE_TAX
        and e.from_account == lord_acct
        for e in entries
    )

    assert world.ledger.verify_conservation(full_replay=True).imbalance.raw == 0
    assert ae.verify_cash_reconciliation(world).max_abs_diff_raw == 0
    assert ae.verify_city_lord_division_reconciliation(world).max_abs_diff_raw == 0


def test_scheme_a_land_rent_empty_housing_mothballed_ws_and_bed_scaling() -> None:
    """3. 方案 A 定額地租：空屋與封存停工以 PASSIVE 照繳，且初始 >40 床大住宅按等效棟數比例計收。"""
    bundle = _load_real_bundle()
    q_scale = bundle.rules.qty_scale
    m_scale = bundle.rules.money_scale
    good_id = bundle.goods[0].good_id

    ledger = Ledger(money_scale=m_scale)
    city_acct = AccountId(AccountType.CITY, "test_city")
    lord_acct = AccountId(AccountType.CITY_LORD, "test_city")
    tr_acct = AccountId(AccountType.CITY_TREASURY, "test_city")
    ledger.register_account(city_acct, Money.from_whole(TEST_STOCK_START_QTY, m_scale))
    ledger.register_account(lord_acct, Money.from_whole(PASSIVE_LOW_CASH_WHOLE, m_scale))
    ledger.register_account(tr_acct, Money.from_whole(0, m_scale))

    wh_reg = WarehouseRegistry(qty_scale=q_scale, money_scale=m_scale)
    wh_id = WarehouseId(WarehouseOwnerType.CITY, "test_city", "test_city")
    city_wh = wh_reg.create_warehouse(wh_id)
    city_wh.initialize_cold_start(
        good_id,
        Quantity.from_whole(TEST_STOCK_START_QTY, q_scale),
        Money.from_whole(TEST_GOOD_UNIT_COST_WHOLE, m_scale),
    )

    # 100 床空屋（= 2.5 標準棟 × 內城 7 元 = 17.5 元）＋ 1 座封存中 T2 工坊（12 元）＝ 29.5 元
    h_charge = Money.from_fraction(
        Fraction(HOUSING_CUSTOM_BEDS_LARGE, HOUSING_STD_BEDS)
        * Fraction(INNER_CORE_RENT_WHOLE, 1),
        m_scale,
        rounding=MoneyRounding.CITY_PAYS,
    )
    w_charge = Money.from_whole(WORKSHOP_T2_RENT_WHOLE, m_scale)
    lr_spec = DailyLandRentChargeSpec(
        owner_account=lord_acct,
        recipient_account=tr_acct,
        housing_charges_by_zone=(
            (HousingZoneRing.INNER_CORE.value, h_charge, 1, HOUSING_CUSTOM_BEDS_LARGE),
        ),
        workshop_charges_by_tier=((WORKSHOP_T2_TIER, w_charge, 1),),
    )
    mothballed_ws = WorkshopSettlementSpec(
        workshop_id="ws_mothballed",
        owner_account=lord_acct,
        warehouse_id=wh_id,
        worker_class=ResidentClass.POOR,
        locked_workers=0,
        max_workers=WORKSHOP_MAX_WORKERS_SAMPLE,
        is_mothballed=True,
        output_good_id=good_id,
        full_output_qty=Quantity.from_whole(WORKSHOP_FULL_OUTPUT_QTY, q_scale),
        full_input_demands=(),
        tier=WORKSHOP_T2_TIER,
    )
    empty_occ = HousingOccupancySpec(
        owner_account=lord_acct,
        residents_by_class=(),
        zone_residents_by_class=(
            (HousingZoneRing.INNER_CORE.value, (), 1, HOUSING_CUSTOM_BEDS_LARGE),
        ),
    )
    rep = run_daily_settlement(
        round_index=PROFIT_CHECK_ROUND_IDX,
        city_account=city_acct,
        city_warehouse=city_wh,
        warehouses={wh_id: city_wh},
        ledger=ledger,
        locked_market_prices={good_id: Fraction(TEST_GOOD_UNIT_COST_WHOLE, 1)},
        locked_populations={cls: 0 for cls in ResidentClass},
        per_capita_consumption={cls: {} for cls in ResidentClass},
        workshops=(mothballed_ws,),
        housing_occupancies=(empty_occ,),
        wages_by_class=dict(bundle.rules.wages_by_class),
        rents_by_class=dict(bundle.rules.rents_by_class),
        land_rent_charges=(lr_spec,),
    )
    expected_tot = h_charge.raw + w_charge.raw
    assert ledger.balance_of(tr_acct).raw == expected_tot
    assert ledger.balance_of(lord_acct).raw == (
        Money.from_whole(PASSIVE_LOW_CASH_WHOLE, m_scale).raw - expected_tot
    )
    assert rep.money_conservation.imbalance.raw == 0
    assert len(rep.land_rent_records) == 1
    assert rep.land_rent_records[0].housing_land_rent_raw == h_charge.raw
    assert rep.land_rent_records[0].workshop_land_rent_raw == w_charge.raw

    # G25 後真實海圖 449 棟初始民居皆已拆為 <=40 床標準棟；選取含餘數小棟之港口驗證按床位等效棟數課徵地租
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    built.world.set_trader_ai_handler(None)
    for c in bundle.world_map.cities:
        for hb in built.world.get_city(c.city_id).housing_buildings:
            assert hb.beds <= HOUSING_STD_BEDS
    multi_bed_cid = next(
        c.city_id
        for c in bundle.world_map.cities
        if built.world.get_city(c.city_id).total_beds
        < len(built.world.get_city(c.city_id).housing_buildings) * HOUSING_STD_BEDS
    )
    sim_mb = built.world.get_city(multi_bed_cid)
    assert bundle.rules.land_rent is not None
    beds_by_zone: dict[str, int] = {}
    for hb in sim_mb.housing_buildings:
        ring = _resolve_housing_zone_ring(hb, sim_mb.config.housing_zone_scores)
        beds_by_zone[ring] = beds_by_zone.get(ring, 0) + hb.beds
    expected_housing_lr = 0
    for ring, z_beds in beds_by_zone.items():
        rate = bundle.rules.land_rent.housing_daily_by_zone[ring]
        expected_housing_lr += Money.from_fraction(
            Fraction(z_beds, HOUSING_STD_BEDS) * rate,
            m_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        ).raw
    day1 = _advance_days(built.world, SYNTHETIC_DAYS_SINGLE)[0]
    city_day1 = dict(day1.settlement.city_reports)[multi_bed_cid].settlement
    actual_housing_lr = sum(r.housing_land_rent_raw for r in city_day1.land_rent_records)
    assert actual_housing_lr > 0
    assert actual_housing_lr == expected_housing_lr


def test_full_trade_tax_to_city_treasury_and_zero_gov_transfer_skip() -> None:
    """4. 貿易稅 100% 進 CITY_TREASURY、GOV 0 元轉帳乾淨略過（含市場買賣與 PortBuyOrder）。"""
    bundle = _load_real_bundle()
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    world = built.world
    world.set_trader_ai_handler(None)
    ae = built.accounting_engine
    assert ae is not None

    m_scale = world.config.money_scale
    q_scale = world.config.qty_scale

    docked_fl = next(
        fl
        for fl in world.fleet_registry.list_fleets()
        if fl.status is FleetStatus.DOCKED
        and fl.owner_account.account_type is AccountType.TRADER
    )
    port_id = docked_fl.current_port_id
    assert port_id is not None
    sim = world.get_city(port_id)
    tr_acct = built.city_treasury_accounts[port_id]
    lord_acct = built.city_lord_accounts[port_id]
    gov_id = next(c.gov_id for c in bundle.world_map.cities if c.city_id == port_id)
    gov_acct = built.gov_accounts[gov_id]

    buy_gid = next(
        gid
        for gid in sim.tracked_goods
        if sim.city_warehouse.quantity_of(gid).raw
        >= Quantity.from_whole(SAMPLE_BUY_QTY_WHOLE * 2, q_scale).raw
    )
    giant_ship = max(built.ship_types.values(), key=lambda s: s.cargo_capacity)
    rich_player = AccountId(AccountType.PLAYER, "tax_probe_buyer")
    world.ledger.register_account(
        rich_player, Money.from_whole(LARGE_TRADER_CASH_WHOLE, m_scale)
    )
    probe_fl = world.fleet_registry.create_fleet(
        "tax_probe_fl",
        owner_account=rich_player,
        port_id=port_id,
        ships=tuple(
            Ship(f"tax_s_{i}", giant_ship) for i in range(BUYER_FLEET_SHIPS_COUNT)
        ),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    ae.capture_initial_baselines(world)

    tr_before = world.ledger.balance_of(tr_acct).raw
    gov_before = world.ledger.balance_of(gov_acct).raw
    qty_buy = Quantity.from_whole(SAMPLE_BUY_QTY_WHOLE, q_scale)
    receipt = fleet_buy_from_market(
        fleet=probe_fl,
        market=sim.market,
        round_index=world.active_round_index,
        current_tick=world.current_tick,
        good_id=buy_gid,
        quantity=qty_buy,
        per_good_spaces={g.good_id: g.cargo_space for g in bundle.goods},
        default_good_cargo_space=Fraction(1, 1),
    )
    assert receipt.quote.city_tax_amount.raw > 0
    assert receipt.quote.gov_tax_amount.raw == 0
    assert (
        world.ledger.balance_of(tr_acct).raw
        == tr_before + receipt.quote.city_tax_amount.raw
    )
    assert world.ledger.balance_of(gov_acct).raw == gov_before

    # 建立一張 CITY_LORD 城建急單並由剛買貨的船隊交貨，檢查稅款進 CITY_TREASURY 且無 0 元 GOV 分錄
    order = sim.buy_order_book.create_order(
        owner_account=lord_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="proj_tax_probe",
        good_id=buy_gid,
        quantity=qty_buy,
        max_unit_price=sim.market.current_price(buy_gid) * BUY_ORDER_MAX_MULT,
        priority_rank=1,
        created_day=world.current_day,
        destination_warehouse_id=None,
        construction_kind=ConstructionKind.WORKSHOP.value,
    )
    delivered: list[tuple[str, str, Quantity]] = []
    del_receipt = sim.buy_order_book.execute_fleet_delivery_to_order(
        order_id=order.order_id,
        fleet=probe_fl,
        market=sim.market,
        round_index=world.active_round_index,
        quantity=qty_buy,
        warehouses={sim.city_warehouse.warehouse_id: sim.city_warehouse},
        on_construction_delivery=lambda pid, gid, q: delivered.append((pid, gid, q)),
    )
    assert delivered == [(order.target_id, buy_gid, qty_buy)]
    assert del_receipt.quote.city_tax_amount.raw > 0
    assert del_receipt.quote.gov_tax_amount.raw == 0
    assert (
        world.ledger.balance_of(tr_acct).raw
        == tr_before
        + receipt.quote.city_tax_amount.raw
        + del_receipt.quote.city_tax_amount.raw
    )
    assert world.ledger.balance_of(gov_acct).raw == gov_before
    assert all(e.amount.raw > 0 for e in world.ledger.iter_entries_since(0))
    assert ae.verify_cash_reconciliation(world).max_abs_diff_raw == 0
    assert ae.verify_city_lord_division_reconciliation(world).max_abs_diff_raw == 0


def test_governor_account_strict_validation_and_private_isolation() -> None:
    """5. governor_account 嚴格限定 PLAYER/TRADER，禁止綁定公帳並與公庫/城主完全隔離。"""
    bundle = _load_real_bundle()
    cities = list(bundle.world_map.cities)
    tc = cities[0]

    for bad_gov in (
        f"city:{tc.city_id}",
        f"city_lord:{tc.city_id}",
        f"city_treasury:{tc.city_id}",
        "gov:ming",
        f"dockyard:{tc.city_id}",
        f"lighterage:{tc.city_id}",
        "mars_pool:world",
        "   ",
    ):
        mod_c = list(cities)
        mod_c[0] = dataclasses.replace(tc, governor_account=bad_gov)
        bad_bundle = dataclasses.replace(
            bundle,
            world_map=dataclasses.replace(bundle.world_map, cities=tuple(mod_c)),
        )
        msgs = validate_world_data(bad_bundle)
        assert any(
            "僅限 PLAYER 或 TRADER" in m or "不可為空白字串" in m for m in msgs
        ), f"Expected validation error for governor_account={bad_gov!r}, got {msgs}"

    # SingleCitySimulation.governor_account 亦不允許傳入非 PLAYER/TRADER AccountId（如 CITY）
    built_base = build_world_from_data(bundle, seed_override=TEST_SEED)
    sim0 = built_base.world.get_city(tc.city_id)
    with pytest.raises(ValueError, match="PLAYER or TRADER"):
        SingleCitySimulation(
            city_id=sim0.city_id,
            config=sim0.config,
            price_model=sim0.market.price_model,
            tracked_goods=sim0.tracked_goods,
            specialty_goods=sim0.market.specialty_goods,
            initial_populations=sim0.populations,
            initial_satisfactions=None,
            housing_buildings=sim0.housing_buildings,
            workshops=sim0.workshops,
            ledger=built_base.ledger,
            warehouse_registry=sim0._warehouse_registry,
            city_account=sim0.city_account,
            gov_account=sim0.gov_account,
            city_warehouse=sim0.city_warehouse,
            housing_zone_quota=sim0.housing_zone_quota,
            construction_rules=sim0.construction_rules,
            governor_account=sim0.city_account,
            city_lord_account=sim0.city_lord_account,
            municipal_treasury_account=sim0.municipal_treasury_account,
        )

    # 正向測試：設定 PLAYER 私帳作為市長私庫，跑 5 天確認公私帳完全隔離
    mod_c_ok = list(cities)
    mod_c_ok[0] = dataclasses.replace(tc, governor_account="player:mayor_private_01")
    ok_bundle = dataclasses.replace(
        bundle,
        world_map=dataclasses.replace(bundle.world_map, cities=tuple(mod_c_ok)),
    )
    built_ok = build_world_from_data(ok_bundle, seed_override=TEST_SEED)
    sim_ok = built_ok.world.get_city(tc.city_id)
    gov_priv = sim_ok.governor_account
    assert gov_priv == AccountId(AccountType.PLAYER, "mayor_private_01")
    built_ok.world.ledger.register_account(
        gov_priv,
        Money.from_whole(INITIAL_CITY_CASH_WHOLE, built_ok.world.config.money_scale),
    )
    assert built_ok.accounting_engine is not None
    built_ok.accounting_engine.capture_initial_baselines(built_ok.world)

    priv_start = built_ok.world.ledger.balance_of(gov_priv).raw
    _advance_days(built_ok.world, ARCHIVE_HALF_DAYS)
    assert built_ok.world.ledger.balance_of(gov_priv).raw == priv_start
    assert (
        built_ok.world.ledger.balance_of(built_ok.city_treasury_accounts[tc.city_id]).raw
        > 0
    )
    assert (
        built_ok.accounting_engine.verify_cash_reconciliation(built_ok.world).max_abs_diff_raw
        == 0
    )
    assert (
        built_ok.accounting_engine.verify_city_lord_division_reconciliation(
            built_ok.world
        ).max_abs_diff_raw
        == 0
    )


def test_guardrails_g1_passive_and_gate_skips_and_g2_land_rent_checks() -> None:
    """6. 護欄 G1（20,000 安全線擋新案＋在建工地與日常營運 PASSIVE 保底）與 G2（試算與溫和虧損扣地租）。"""
    bundle = _load_real_bundle()
    # G1a: 全城初始城主資金設為 15,000（低於 20,000 安全線）-> 14 天內週檢擋建累計 > 0
    low_cities = tuple(
        dataclasses.replace(c, initial_cash=Fraction(LOW_GATE_CASH_WHOLE, 1))
        for c in bundle.world_map.cities
    )
    low_bundle = dataclasses.replace(
        bundle,
        world_map=dataclasses.replace(bundle.world_map, cities=low_cities),
    )
    built_low = build_world_from_data(low_bundle, seed_override=TEST_SEED)
    _advance_days(built_low.world, GATE_REVIEW_DAYS_14)
    d1_low = built_low.city_expansion_engine.telemetry_snapshot()
    total_skips = sum(
        cs.housing_wallet_gate_skips + cs.workshop_wallet_gate_skips
        for cs in d1_low.by_city.values()
    )
    assert total_skips > 0
    assert built_low.world.ledger.verify_conservation().imbalance.raw == 0
    assert built_low.accounting_engine is not None
    assert (
        built_low.accounting_engine.verify_cash_reconciliation(built_low.world).max_abs_diff_raw
        == 0
    )

    # G1b: 先行立項在建住宅把城主現金消耗至接近見底（僅剩 100 元），驗證日常 PASSIVE 與在建專案仍能完工
    ungated_ce = dataclasses.replace(
        bundle.rules.city_expansion, city_wallet_gate_enabled=False
    )
    ungated_bundle = dataclasses.replace(
        bundle, rules=dataclasses.replace(bundle.rules, city_expansion=ungated_ce)
    )
    built_pass = build_world_from_data(ungated_bundle, seed_override=TEST_SEED)
    built_pass.world.set_trader_ai_handler(None)
    cid0 = bundle.world_map.cities[0].city_id
    sim0 = built_pass.world.get_city(cid0)
    lord0 = built_pass.city_lord_accounts[cid0]
    m_scale = built_pass.world.config.money_scale
    q_scale = built_pass.world.config.qty_scale
    mat_gid = next(iter(bundle.rules.city_expansion.housing_build_materials.keys()))
    drain_cash = Money(
        raw=(
            built_pass.world.ledger.balance_of(lord0).raw
            - Money.from_whole(REMAINING_TINY_CASH_WHOLE, m_scale).raw
        ),
        scale=m_scale,
    )
    proj = sim0.start_housing_construction(
        owner_account=lord0,
        owner_warehouse=sim0.city_warehouse,
        beds=HOUSING_STD_BEDS,
        required_materials={mat_gid: Quantity.from_whole(1, q_scale)},
        base_prices={g.good_id: g.base_price for g in bundle.goods},
        total_build_days=SYNTHETIC_DAYS_WAIT,
        cash_cost=drain_cash,
        round_index=built_pass.world.active_round_index,
    )
    assert proj is not None
    _advance_days(built_pass.world, SYNTHETIC_DAYS_WAIT)
    assert built_pass.world.ledger.verify_conservation().imbalance.raw == 0
    assert built_pass.accounting_engine is not None
    assert (
        built_pass.accounting_engine.verify_cash_reconciliation(built_pass.world).max_abs_diff_raw
        == 0
    )

    # G2: _passes_conservative_margin 扣除工坊地租後拒絕邊際微利工坊；_record_daily_city_observations 將地租計入 actual_profit
    built_g2 = build_world_from_data(bundle, seed_override=TEST_SEED)
    built_g2.world.set_trader_ai_handler(None)
    ce_engine: CityExpansionEngine = built_g2.city_expansion_engine
    target_c = next(
        c.city_id
        for c in bundle.world_map.cities
        if any(
            len(w.full_input_demands) == 0
            for w in built_g2.world.get_city(c.city_id).workshops
        )
    )
    sim_g2 = built_g2.world.get_city(target_c)
    ws_sample = next(w for w in sim_g2.workshops if len(w.full_input_demands) == 0)
    wage_cost = (
        Fraction(ws_sample.max_workers, 1)
        * sim_g2.config.wages_by_class[ws_sample.worker_class]
    )
    ws_lr = ce_engine.config.workshop_land_rent_by_tier[ws_sample.tier]
    marginal_price = (
        wage_cost * (Fraction(1) + ce_engine.config.min_expansion_margin_ratio)
    ) / ws_sample.full_output_qty.to_fraction() + Fraction(1, MARGIN_TEST_PRICE_DENOM)
    assert (
        ce_engine._passes_conservative_margin(
            city=sim_g2,
            worker_class=ws_sample.worker_class,
            max_workers=ws_sample.max_workers,
            full_output_qty=ws_sample.full_output_qty,
            full_input_demands=(),
            expected_sell_price=marginal_price,
            tier=ws_sample.tier,
        )
        is False
    )
    profitable_price = (
        (wage_cost + ws_lr) * (Fraction(1) + ce_engine.config.min_expansion_margin_ratio)
    ) / ws_sample.full_output_qty.to_fraction() + Fraction(1, MARGIN_TEST_PRICE_DENOM)
    assert (
        ce_engine._passes_conservative_margin(
            city=sim_g2,
            worker_class=ws_sample.worker_class,
            max_workers=ws_sample.max_workers,
            full_output_qty=ws_sample.full_output_qty,
            full_input_demands=(),
            expected_sell_price=profitable_price,
            tier=ws_sample.tier,
        )
        is True
    )

    _advance_days(built_g2.world, SYNTHETIC_DAYS_SINGLE)
    loss_pt = ce_engine._group_loss_history[target_c][ws_sample.output_good_id][-1]
    assert loss_pt.actual_profit is not None


def test_dual_division_accounting_three_track_benchmarks_and_scorecard_tables() -> None:
    """7. CITY_LORD 雙分部 0 誤差對帳、CapEx 分帳、three_track_benchmarks 與 Scorecard 新表格渲染／向下相容。"""
    bundle = _load_real_bundle()
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    _advance_days(built.world, SCORECARD_DAYS_14)

    ae = built.accounting_engine
    assert ae is not None
    assert built.world.ledger.verify_conservation(full_replay=True).imbalance.raw == 0
    assert ae.verify_cash_reconciliation(built.world).max_abs_diff_raw == 0
    div_rep = ae.verify_city_lord_division_reconciliation(built.world)
    assert div_rep.max_abs_diff_raw == 0

    payload = build_l4b2_report_payload(
        bundle=bundle,
        built=built,
        fleet_snaps={},
        initial_ships_by_type=collect_initial_ships_by_type(built.world),
        harbor_lighterage_raw_by_trader={},
        harbor_lighterage_paid_total_raw=0,
        harbor_lighterage_wallet_inflow_raw=0,
        extra_lighterage_ship_ticks=0,
        total_available_ship_ticks=0,
    )
    acc = payload["accounting_summary"]
    assert acc["city_lord_division_reconcile_max_diff_raw"] == 0
    assert "three_track_benchmarks" in acc
    tb = acc["three_track_benchmarks"]
    assert set(tb["workshops"].keys()) == {"T1", "T2", "T3", "total"}
    assert set(tb["housing"].keys()) == {
        "inner_core",
        "city_outer",
        "suburb",
        "total",
    }
    for cid, lord_acct in built.city_lord_accounts.items():
        row_cl = acc["city_lord_by_city"][cid]
        tot_b = row_cl["total_bucket"]
        assert (
            tot_b["capex_housing_raw"] + tot_b["capex_workshop_raw"]
            == tot_b["total_capex_raw"]
        )
        assert "housing_wallet_gate_skips" in row_cl
        assert "workshop_wallet_gate_skips" in row_cl
        assert built.world.ledger.balance_of(lord_acct).raw is not None

    city_reports = [
        {"city_id": c.city_id, "name_zh_tw": c.name_zh_tw}
        for c in bundle.world_map.cities
    ]
    baseline_mock: dict[str, Any] = {
        "days": SCORECARD_DAYS_14,
        "total_fleets": len(built.world.fleet_registry.list_fleets()),
        "funded_subrun": {
            "days": SCORECARD_DAYS_14,
            "max_money_imbalance_raw": 0,
            "full_replay_money_imbalance_raw": 0,
            "max_goods_imbalance_raw": 0,
            "accounting_cash_reconcile_max_diff_raw": 0,
            "fleet_to_trader_pnl_max_diff_raw": 0,
            "lighterage_fee_reconcile_diff_raw": 0,
            "accounting_summary": acc,
            "city_reports": city_reports,
        },
    }
    sc = extract_scorecard(baseline_json=baseline_mock)
    assert sc.schema_version == "l4c_acceptance_scorecard_v4"
    rows_by_id = {r.metric_id: r for r in sc.rows}
    assert rows_by_id["city_lord_division_reconcile_max_diff_raw"].current_value == 0

    md = format_scorecard_markdown(sc)
    assert "城主雙分部對總帳最大誤差 `0` raw" in md
    assert "城市市場結算池" in md
    assert "獨立城主合計" in md
    assert "└─ 城主：工坊實業分部" in md
    assert "└─ 城主：住宅收租分部" in md
    assert "城市金庫合計" in md
    assert "三大賽道報酬率橫向對標表" in md
    assert "開船貿易（全部散商合計）" in md
    assert "各城城主（CITY_LORD）損益與現金安全線 vs 城市金庫（CITY_TREASURY）攢錢明細表" in md
    for forbidden in ("PASS", "WARN", "FAIL"):
        assert forbidden not in md

    # 移除四帳欄位時，Scorecard 顯示 N/A 並退回舊版表一與省略新表
    legacy_mock = copy.deepcopy(baseline_mock)
    legacy_acc = legacy_mock["funded_subrun"]["accounting_summary"]
    for k in (
        "city_lord_division_reconcile_max_diff_raw",
        "city_lords_total",
        "city_treasury_total",
        "city_lord_workshop_division_total",
        "city_lord_housing_division_total",
        "three_track_benchmarks",
        "city_lord_by_city",
        "city_treasury_by_city",
    ):
        legacy_acc.pop(k, None)
    legacy_sc = extract_scorecard(baseline_json=legacy_mock)
    legacy_rows = {r.metric_id: r for r in legacy_sc.rows}
    assert legacy_rows["city_lord_division_reconcile_max_diff_raw"].current_value is None
    legacy_md = format_scorecard_markdown(legacy_sc)
    assert "城市公庫" in legacy_md
    assert "三大賽道報酬率橫向對標表" not in legacy_md
    assert "16 城城主（CITY_LORD）損益與現金安全線" not in legacy_md


def test_wave1_rolling_archive_and_wave3_dirty_flag_under_four_account() -> None:
    """8. Wave 1 滾動帳本封存（full_replay==0 與陳舊游標保護）及 Wave 3 異動標記／工坊扣料順序。"""
    bundle = _load_real_bundle()
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    world = built.world
    ae = built.accounting_engine
    assert ae is not None

    _advance_days(world, ARCHIVE_HALF_DAYS)
    arch_seq = world.ledger.total_entry_count
    prune_round = world.active_round_index
    rep_arch = world.ledger.archive_entries(
        up_to_seq=arch_seq, prune_rounds_up_to=prune_round
    )
    assert rep_arch.archived_entries_delta > 0
    assert world.ledger.verify_conservation(full_replay=True).imbalance.raw == 0
    with pytest.raises(StaleLedgerCursorError):
        world.ledger.verify_conservation(round_index=PROFIT_CHECK_ROUND_IDX)
    with pytest.raises(StaleLedgerCursorError):
        world.ledger.archive_entries(up_to_seq=0)

    _advance_days(world, ARCHIVE_HALF_DAYS)
    assert world.ledger.verify_conservation(full_replay=True).imbalance.raw == 0
    assert ae.verify_cash_reconciliation(world).max_abs_diff_raw == 0
    assert ae.verify_city_lord_division_reconciliation(world).max_abs_diff_raw == 0

    # Wave 3a: Step 8 -> Step 10 異動標記在無建案完工與人口／產能不變時維持 False（免無謂重算）
    built_w3 = build_world_from_data(bundle, seed_override=TEST_SEED)
    built_w3.world.set_trader_ai_handler(None)
    sim_w3 = built_w3.world.get_city(bundle.world_map.cities[0].city_id)
    sim_w3.advance_day()
    pre_w3 = sim_w3.advance_day_steps_1_to_8()
    sim_w3._populations = dict(sim_w3._cached_consumption_populations or sim_w3.populations)
    assert sim_w3._consumption_and_ref_dirty is False
    sim_w3.finalize_day_step_10(pre_w3)
    assert sim_w3._consumption_and_ref_dirty is False

    # Wave 3b: 兩座同屬 CITY_LORD 工坊共用稀缺原料時，嚴格依 workshop_id 字典序整數順序扣料不打架
    q_scale = bundle.rules.qty_scale
    m_scale = bundle.rules.money_scale
    inp_gid = bundle.goods[0].good_id
    out_gid = bundle.goods[1].good_id
    ledger = Ledger(money_scale=m_scale)
    c_acct = AccountId(AccountType.CITY, "order_city")
    l_acct = AccountId(AccountType.CITY_LORD, "order_city")
    ledger.register_account(c_acct, Money.from_whole(INITIAL_CITY_CASH_WHOLE, m_scale))
    ledger.register_account(l_acct, Money.from_whole(INITIAL_CITY_CASH_WHOLE, m_scale))

    wh_reg = WarehouseRegistry(qty_scale=q_scale, money_scale=m_scale)
    wh_id = WarehouseId(WarehouseOwnerType.CITY, "order_city", "order_city")
    c_wh = wh_reg.create_warehouse(wh_id)
    c_wh.initialize_cold_start(
        inp_gid,
        Quantity.from_whole(SCARCE_INPUT_QTY_WHOLE, q_scale),
        Money.from_whole(SCARCE_INPUT_COST_WHOLE, m_scale),
    )
    ws_a = WorkshopSettlementSpec(
        workshop_id="ws_a_first",
        owner_account=l_acct,
        warehouse_id=wh_id,
        worker_class=ResidentClass.POOR,
        locked_workers=WORKSHOP_MAX_WORKERS_SAMPLE,
        max_workers=WORKSHOP_MAX_WORKERS_SAMPLE,
        is_mothballed=False,
        output_good_id=out_gid,
        full_output_qty=Quantity.from_whole(WORKSHOP_FULL_OUTPUT_QTY, q_scale),
        full_input_demands=(
            (inp_gid, Quantity.from_whole(WORKSHOP_FULL_INPUT_QTY, q_scale)),
        ),
        tier=1,
    )
    ws_b = WorkshopSettlementSpec(
        workshop_id="ws_b_second",
        owner_account=l_acct,
        warehouse_id=wh_id,
        worker_class=ResidentClass.POOR,
        locked_workers=WORKSHOP_MAX_WORKERS_SAMPLE,
        max_workers=WORKSHOP_MAX_WORKERS_SAMPLE,
        is_mothballed=False,
        output_good_id=out_gid,
        full_output_qty=Quantity.from_whole(WORKSHOP_FULL_OUTPUT_QTY, q_scale),
        full_input_demands=(
            (inp_gid, Quantity.from_whole(WORKSHOP_FULL_INPUT_QTY, q_scale)),
        ),
        tier=1,
    )
    half_out = Quantity.from_whole(SCARCE_INPUT_QTY_WHOLE // 2, q_scale)
    rep_rev = run_daily_settlement(
        round_index=PROFIT_CHECK_ROUND_IDX,
        city_account=c_acct,
        city_warehouse=c_wh,
        warehouses={wh_id: c_wh},
        ledger=ledger,
        locked_market_prices={
            inp_gid: Fraction(SCARCE_INPUT_COST_WHOLE, 1),
            out_gid: Fraction(TEST_GOOD_UNIT_COST_WHOLE * 2, 1),
        },
        locked_populations={cls: 0 for cls in ResidentClass},
        per_capita_consumption={cls: {} for cls in ResidentClass},
        workshops=(ws_b, ws_a),
        housing_occupancies=(),
        wages_by_class=dict(bundle.rules.wages_by_class),
        rents_by_class=dict(bundle.rules.rents_by_class),
    )
    by_ws_rev = {r.workshop_id: r for r in rep_rev.workshop_records}
    assert tuple(r.workshop_id for r in rep_rev.workshop_records) == (
        "ws_a_first",
        "ws_b_second",
    )
    assert by_ws_rev["ws_a_first"].output_quantity == half_out
    assert by_ws_rev["ws_b_second"].output_quantity == half_out
    assert rep_rev.money_conservation.imbalance.raw == 0
