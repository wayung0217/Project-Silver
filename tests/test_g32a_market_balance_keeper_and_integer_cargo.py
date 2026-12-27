"""G32A 市場均衡直購、Band 4 自動降載、AI 急單／傾銷加權、整數船艙與商棧上限單元測試。"""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path

import pytest

from silver_sim.buy_orders import BuyOrderPurpose
from silver_sim.city_expansion import CityExpansionConfig, CityExpansionEngine
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import (
    Fleet,
    Ship,
    fleet_buy_from_market,
    fleet_sell_to_market,
    floor_to_whole_units_raw,
    transfer_fleet_to_warehouse,
    transfer_warehouse_to_fleet,
)
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.pricing import PriceBand
from silver_sim.settlement import ResidentClass
from silver_sim.shipbuilding import ShipbuildingStatus
from silver_sim.simulation import WorkshopState
from silver_sim.trader_ai import (
    BuyOrderIntelEntry,
    CityMarketIntel,
    TraderAIConfig,
    capture_live_city_intel,
    plan_trade_route,
)
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType
from silver_sim.warehouse_keeper import WarehouseKeeper, WarehouseKeeperConfig
from silver_sim.world_data import build_world_from_data, load_world_data

ROOT_DIR = Path(__file__).resolve().parent.parent
DATA_DIR = ROOT_DIR / "data"
PLAYER_ID = "player"
PLAYER_ACCT = AccountId(AccountType.PLAYER, PLAYER_ID)
TRADER_ACCT = AccountId(AccountType.TRADER, "test_trader_g32a")


def _make_world(seed: int = 42):
    bundle = load_world_data(DATA_DIR)
    return build_world_from_data(bundle, seed_override=seed)


def _ensure_account(world, acct: AccountId) -> None:
    try:
        world.ledger.balance_of(acct)
    except KeyError:
        world.ledger.register_account(acct, initial_balance=Money.zero(world.config.money_scale))


def _fund_account(world, acct: AccountId, taels: int, day_index: int = 0) -> None:
    _ensure_account(world, acct)
    m_scale = world.config.money_scale
    world.ledger.transfer(
        day_index,
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=MARS_POOL_ACCOUNT,
            to_account=acct,
            amount=Money(raw=taels * m_scale, scale=m_scale),
            nature=ExpenseNature.PASSIVE,
            memo=f"g32a_fund:{acct.entity_id}",
        ),
    )


def _ensure_player_warehouse(world, city_id: str):
    city = world.get_city(city_id)
    wid = WarehouseId(WarehouseOwnerType.PLAYER, city_id, PLAYER_ID)
    if wid not in city.warehouse_registry.list_warehouse_ids():
        return city.warehouse_registry.create_warehouse(wid)
    return city.warehouse_registry.get_warehouse(wid)


def _pick_city_with_active_good(world, good_id: str = "timber"):
    for cid in world.list_city_ids():
        city = world.get_city(cid)
        if good_id in city.tracked_goods:
            return cid, city
    cid = world.list_city_ids()[0]
    return cid, world.get_city(cid)


def _pick_city_good_for_city_workshop(world):
    for cid in world.list_city_ids():
        city = world.get_city(cid)
        for ws in city.workshops:
            if ws.is_city_owned and not ws.is_mothballed and ws.max_workers >= 4:
                return cid, city, ws
    raise AssertionError("No active city-owned workshop found")


def test_excess_market_direct_buy_respects_equilibrium_and_conserves_money_goods() -> None:
    built = _make_world()
    world = built.world
    cid, city = _pick_city_with_active_good(world, "timber")
    gid = "timber"
    q_scale = world.config.qty_scale
    base_px = city.market.price_model.profile_of(gid).base_price

    # 1. Withdraw timber below safety reserve so start_workshop_construction opens a real CONSTRUCTION buy order
    req_qty = Quantity.from_whole(20, q_scale)
    _fund_account(world, city.city_lord_account, 100000)
    saved_timber_raw = city.city_warehouse.quantity_of(gid).raw
    if saved_timber_raw > 0:
        city.city_warehouse.withdraw_with_accounting(
            gid, Quantity(raw=saved_timber_raw, scale=q_scale)
        )
        world._day_start_goods = world.snapshot_all_goods()  # noqa: SLF001
    proj = city.start_workshop_construction(
        owner_account=city.city_lord_account,
        owner_warehouse=city.city_warehouse,
        worker_class=ResidentClass.POOR,
        max_workers=10,
        output_good_id=gid,
        full_output_qty=Quantity.from_whole(5, q_scale),
        full_input_demands=(),
        required_materials={gid: req_qty},
        base_prices={gid: base_px},
        total_build_days=5,
        cash_cost=Money.zero(world.config.money_scale),
        round_index=1,
    )
    active_orders = [
        o for o in city.buy_order_book.list_active_orders()
        if o.purpose is BuyOrderPurpose.CONSTRUCTION and o.good_id == gid
    ]
    assert active_orders, "Expected CONSTRUCTION buy order when city warehouse has 0 timber"
    target_order_id = active_orders[0].order_id

    # 2. Ensure market has ample excess stock strictly above 1.00x equilibrium
    eq_raw = city._equilibrium_stock_raw_for_price_ratio(gid, Fraction(1, 1))  # noqa: SLF001
    assert eq_raw is not None
    desired_stock_raw = eq_raw + 50 * q_scale
    cur_stock_raw = city.city_warehouse.quantity_of(gid).raw
    if cur_stock_raw < desired_stock_raw:
        add_raw = desired_stock_raw - cur_stock_raw
        city.city_warehouse.deposit(gid, Quantity(raw=add_raw, scale=q_scale), base_px)
        world._day_start_goods = world.snapshot_all_goods()  # noqa: SLF001

    assert city.market.current_price(gid) <= base_px
    stock_before = city.city_warehouse.quantity_of(gid).raw

    bought = city.settle_excess_market_direct_buys(
        day_index=1,
        max_base_ratio=Fraction(1, 1),
        safety_reserve_raw=0,
    )
    assert bought.get(gid, 0) > 0
    stock_after = city.city_warehouse.quantity_of(gid).raw
    assert stock_after == stock_before - bought[gid]
    assert stock_after >= eq_raw
    city.ledger.assert_conservation()
    assert not city.buy_order_book.has_order(target_order_id) or (
        city.buy_order_book.get_order(target_order_id).remaining_qty.raw < req_qty.raw
    )

    # 3. Verify it does NOT buy when price > 1.00x base price
    if city.market.city_warehouse.quantity_of(gid).raw > 0:
        city.city_warehouse.withdraw_with_accounting(
            gid, city.city_warehouse.quantity_of(gid)
        )
        world._day_start_goods = world.snapshot_all_goods()  # noqa: SLF001
    assert city.market.current_price(gid) > base_px
    city.buy_order_book.create_order(
        owner_account=city.city_lord_account,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id=proj.project_id,
        good_id=gid,
        quantity=Quantity.from_whole(5, q_scale),
        max_unit_price=base_px * Fraction(12, 10),
        priority_rank=1,
        created_day=2,
        construction_kind="workshop",
    )
    bought_when_short = city.settle_excess_market_direct_buys(
        day_index=2,
        max_base_ratio=Fraction(1, 1),
        safety_reserve_raw=0,
    )
    assert bought_when_short == {}
    city.ledger.assert_conservation()


def _pick_city_good_for_city_workshop(world, *, exempt_goods: frozenset[str] = frozenset(), want_exempt: bool = False):
    for cid in world.list_city_ids():
        city = world.get_city(cid)
        q_scale = world.config.qty_scale
        for ws in city.workshops:
            if ws.is_city_owned and not ws.is_mothballed and ws.max_workers >= 4:
                gid = ws.output_good_id
                is_ex = gid in exempt_goods
                if want_exempt and is_ex:
                    return cid, city, ws
                if not want_exempt and not is_ex:
                    daily_cons = city.market.daily_consumption.consumption_of(gid)
                    if daily_cons > 0:
                        unit_ref = daily_cons
                    else:
                        unit_ref = sum(
                            (w.full_output_qty.to_fraction() for w in city.workshops if w.is_city_owned and w.output_good_id == gid),
                            Fraction(0),
                        )
                    test_qty = Quantity.from_fraction_ceil(unit_ref * 65, q_scale)
                    prof = city.market.price_model.profile_of(gid)
                    if prof is not None:
                        ref_rate = city.market._pricing_reference_rate.consumption_of(gid)  # noqa: SLF001
                        band = city.market.price_model.band_at(
                            gid,
                            test_qty,
                            ref_rate,
                            is_specialty=city.market.is_specialty(gid),
                        )
                        if band is PriceBand.BAND_4_GLUT:
                            return cid, city, ws
    raise AssertionError(f"No matching active city-owned workshop found (want_exempt={want_exempt})")


def test_band4_glut_auto_throttle_city_lord_only_hysteresis_and_zero_consume() -> None:
    built = _make_world()
    world = built.world
    ce = built.city_expansion_engine
    assert ce is not None
    exempt = frozenset(ce.config.band4_glut_exempt_goods)
    assert "rice" in exempt and "timber" in exempt
    assert ce.config.band4_glut_throttle_trigger_stock_days == 60
    assert ce.config.band4_glut_throttle_recover_stock_days == 35
    assert ce.config.band4_glut_throttle_zero_consume_daily_output_mult == 60
    assert ce.config.band4_glut_throttle_output_rate_bps == 5000

    cid, city, city_ws = _pick_city_good_for_city_workshop(world, exempt_goods=exempt, want_exempt=False)
    gid = city_ws.output_good_id
    q_scale = world.config.qty_scale
    base_px = city.market.price_model.profile_of(gid).base_price

    # Add a PLAYER workshop and a TRADER workshop producing the exact same good
    _ensure_account(world, PLAYER_ACCT)
    _ensure_account(world, TRADER_ACCT)
    player_wh = _ensure_player_warehouse(world, cid)
    trader_wid = WarehouseId(WarehouseOwnerType.TRADER, cid, TRADER_ACCT.entity_id)
    if trader_wid not in city.warehouse_registry.list_warehouse_ids():
        city.warehouse_registry.create_warehouse(trader_wid)

    player_ws = WorkshopState(
        workshop_id="test_player_ws_b4",
        owner_account=PLAYER_ACCT,
        warehouse_id=player_wh.warehouse_id,
        worker_class=city_ws.worker_class,
        active_workers=city_ws.max_workers,
        max_workers=city_ws.max_workers,
        is_mothballed=False,
        output_good_id=gid,
        full_output_qty=city_ws.full_output_qty,
        full_input_demands=city_ws.full_input_demands,
    )
    trader_ws = WorkshopState(
        workshop_id="test_trader_ws_b4",
        owner_account=TRADER_ACCT,
        warehouse_id=trader_wid,
        worker_class=city_ws.worker_class,
        active_workers=city_ws.max_workers,
        max_workers=city_ws.max_workers,
        is_mothballed=False,
        output_good_id=gid,
        full_output_qty=city_ws.full_output_qty,
        full_input_demands=city_ws.full_input_demands,
    )
    # Add a manually mothballed CITY_LORD workshop for the same good — must stay mothballed
    moth_ws = WorkshopState(
        workshop_id="test_city_moth_ws_b4",
        owner_account=city.city_lord_account,
        warehouse_id=city.city_warehouse.warehouse_id,
        worker_class=city_ws.worker_class,
        active_workers=0,
        max_workers=city_ws.max_workers,
        is_mothballed=True,
        output_good_id=gid,
        full_output_qty=city_ws.full_output_qty,
        full_input_demands=city_ws.full_input_demands,
    )
    city._workshops = city._workshops + (player_ws, trader_ws, moth_ws)  # noqa: SLF001
    city._invalidate_workshop_caches()  # noqa: SLF001

    # Compute trigger stock (60d of daily consumption, or 60 * daily_output_cap for zero-consumption)
    daily_cons = city.market.daily_consumption.consumption_of(gid)
    if daily_cons > 0:
        unit_ref = daily_cons
    else:
        unit_ref = sum(
            (w.full_output_qty.to_fraction() for w in city.workshops if w.is_city_owned and w.output_good_id == gid),
            Fraction(0),
        )
    # Stock at 50 days (< 60d trigger) must NOT throttle
    below_trig_raw = Quantity.from_fraction_ceil(unit_ref * 50, q_scale).raw
    cur_raw = city.city_warehouse.quantity_of(gid).raw
    if cur_raw < below_trig_raw:
        city.city_warehouse.deposit(gid, Quantity(raw=below_trig_raw - cur_raw, scale=q_scale), base_px)
    elif cur_raw > below_trig_raw:
        city.city_warehouse.withdraw_with_accounting(gid, Quantity(raw=cur_raw - below_trig_raw, scale=q_scale))
    assert ce.apply_band4_glut_auto_throttle(city, day_index=9) == []

    # Stock at 65 days (> 60d trigger) triggers Band 4 throttle to 5000 bps (50%)
    trigger_raw = Quantity.from_fraction_ceil(unit_ref * 65, q_scale).raw
    cur_raw = city.city_warehouse.quantity_of(gid).raw
    if cur_raw < trigger_raw:
        city.city_warehouse.deposit(gid, Quantity(raw=trigger_raw - cur_raw, scale=q_scale), base_px)

    # Confirm Band 4 and trigger auto-throttle
    assert city.market.current_band(gid) is PriceBand.BAND_4_GLUT
    changed = ce.apply_band4_glut_auto_throttle(city, day_index=10)
    assert gid in changed

    ws_map = {w.workshop_id: w for w in city.workshops}
    assert ws_map[city_ws.workshop_id].effective_capacity_ratio == Fraction(5000, 10000)
    # PLAYER and TRADER workshops are 100% exempt
    assert ws_map[player_ws.workshop_id].effective_capacity_ratio == Fraction(1, 1)
    assert ws_map[trader_ws.workshop_id].effective_capacity_ratio == Fraction(1, 1)
    # Mothballed CITY_LORD workshop stays mothballed
    assert ws_map[moth_ws.workshop_id].is_mothballed is True

    # Hysteresis: stock at 45 days (> 35d recovery) stays throttled
    mid_raw = Quantity.from_fraction_ceil(unit_ref * 45, q_scale).raw
    cur_raw = city.city_warehouse.quantity_of(gid).raw
    if cur_raw > mid_raw:
        city.city_warehouse.withdraw_with_accounting(gid, Quantity(raw=cur_raw - mid_raw, scale=q_scale))
    assert ce.apply_band4_glut_auto_throttle(city, day_index=11) == []
    ws_map = {w.workshop_id: w for w in city.workshops}
    assert ws_map[city_ws.workshop_id].effective_capacity_ratio == Fraction(5000, 10000)

    # Below 35 days -> restores CITY_LORD workshop to 100%, mothballed stays mothballed
    low_raw = Quantity.from_fraction_ceil(unit_ref * 30, q_scale).raw
    cur_raw = city.city_warehouse.quantity_of(gid).raw
    if cur_raw > low_raw:
        city.city_warehouse.withdraw_with_accounting(gid, Quantity(raw=cur_raw - low_raw, scale=q_scale))
    changed_back = ce.apply_band4_glut_auto_throttle(city, day_index=12)
    assert gid in changed_back
    ws_map = {w.workshop_id: w for w in city.workshops}
    assert ws_map[city_ws.workshop_id].effective_capacity_ratio == Fraction(1, 1)
    assert ws_map[moth_ws.workshop_id].is_mothballed is True


def test_band4_glut_exempt_goods_never_throttled_and_auto_restored() -> None:
    built = _make_world()
    world = built.world
    ce = built.city_expansion_engine
    assert ce is not None
    exempt = frozenset(ce.config.band4_glut_exempt_goods)
    cid, city, ex_ws = _pick_city_good_for_city_workshop(world, exempt_goods=exempt, want_exempt=True)
    gid = ex_ws.output_good_id
    q_scale = world.config.qty_scale
    base_px = city.market.price_model.profile_of(gid).base_price

    daily_cons = city.market.daily_consumption.consumption_of(gid)
    unit_ref = (
        daily_cons
        if daily_cons > 0
        else sum(
            (w.full_output_qty.to_fraction() for w in city.workshops if w.is_city_owned and w.output_good_id == gid),
            Fraction(0),
        )
    )
    huge_raw = Quantity.from_fraction_ceil(unit_ref * 120, q_scale).raw
    cur_raw = city.city_warehouse.quantity_of(gid).raw
    if cur_raw < huge_raw:
        city.city_warehouse.deposit(gid, Quantity(raw=huge_raw - cur_raw, scale=q_scale), base_px)

    assert city.market.current_band(gid) is PriceBand.BAND_4_GLUT
    assert ce.apply_band4_glut_auto_throttle(city, day_index=10) == []
    ws_map = {w.workshop_id: w for w in city.workshops}
    assert ws_map[ex_ws.workshop_id].effective_capacity_ratio == Fraction(1, 1)

    # If an exempt good was somehow pre-throttled, calling apply_band4_glut_auto_throttle restores it
    target_ratio = Fraction(ce.config.band4_glut_throttle_output_rate_bps, 10000)
    city.set_workshop_capacity_ratio(workshop_id=ex_ws.workshop_id, capacity_ratio=target_ratio, day=11)
    ce._band4_glut_throttled.setdefault(cid, set()).add(gid)  # noqa: SLF001
    restored = ce.apply_band4_glut_auto_throttle(city, day_index=12)
    assert gid in restored
    ws_map = {w.workshop_id: w for w in city.workshops}
    assert ws_map[ex_ws.workshop_id].effective_capacity_ratio == Fraction(1, 1)
    assert gid not in ce._band4_glut_throttled.get(cid, set())  # noqa: SLF001


def test_ai_trader_ordnance_urgent_and_band4_glut_score_boosts_no_negative_profit() -> None:
    built = _make_world()
    world = built.world
    city_ids = world.list_city_ids()
    orig_id, dest_id = city_ids[0], city_ids[1]
    orig_city = world.get_city(orig_id)
    dest_city = world.get_city(dest_id)
    q_scale = world.config.qty_scale
    m_scale = world.config.money_scale
    gid = "cannons"
    if gid not in orig_city.tracked_goods:
        gid = "timber"
    base_px = orig_city.market.price_model.profile_of(gid).base_price

    # Put origin in deep glut (Band 4) and dest low (Band 0/1) for profitable route
    orig_intel_base = capture_live_city_intel(world, orig_id, current_tick=1)
    dest_intel_base = capture_live_city_intel(world, dest_id, current_tick=1)
    orig_daily = orig_intel_base.consumption_of(gid)
    glut_raw = (
        Quantity.from_fraction_ceil(orig_daily * 100, q_scale).raw
        if orig_daily > 0
        else 500 * q_scale
    )
    orig_stocks = dict(orig_intel_base.stocks_by_good)
    orig_stocks[gid] = Quantity(raw=glut_raw, scale=q_scale)
    orig_intel = CityMarketIntel(
        city_id=orig_id,
        qty_scale=q_scale,
        money_scale=m_scale,
        trade_tax_rate=orig_intel_base.trade_tax_rate,
        price_model=orig_intel_base.price_model,
        daily_consumption=orig_intel_base.daily_consumption,
        specialty_goods=orig_intel_base.specialty_goods,
        stocks_by_good=orig_stocks,
        observed_tick=1,
    )
    dest_stocks = dict(dest_intel_base.stocks_by_good)
    dest_stocks[gid] = Quantity.zero(q_scale)
    dest_intel_plain = CityMarketIntel(
        city_id=dest_id,
        qty_scale=q_scale,
        money_scale=m_scale,
        trade_tax_rate=dest_intel_base.trade_tax_rate,
        price_model=dest_intel_base.price_model,
        daily_consumption=dest_intel_base.daily_consumption,
        specialty_goods=dest_intel_base.specialty_goods,
        stocks_by_good=dest_stocks,
        observed_tick=1,
    )
    dest_intel_ord = CityMarketIntel(
        city_id=dest_id,
        qty_scale=q_scale,
        money_scale=m_scale,
        trade_tax_rate=dest_intel_base.trade_tax_rate,
        price_model=dest_intel_base.price_model,
        daily_consumption=dest_intel_base.daily_consumption,
        specialty_goods=dest_intel_base.specialty_goods,
        stocks_by_good=dest_stocks,
        observed_tick=1,
        buy_orders_by_good={
            "cannons": (
                BuyOrderIntelEntry(
                    remaining_qty=Quantity.from_whole(10, q_scale),
                    effective_unit_price=base_px * Fraction(2, 1),
                    purpose="shipbuilding",
                ),
            )
        }
        if gid == "cannons"
        else {},
    )

    cfg_no_boost = TraderAIConfig(
        min_dispatch_profit=Fraction(1, 1),
        min_dispatch_roi=Fraction(0, 1),
        idle_recheck_ticks=1,
        hop_discount_step=Fraction(0, 1),
        min_discount_floor_ratio=Fraction(1, 1),
        max_cargo_hops=3,
        max_cargo_hold_ticks=100,
        shipbuilding_ordnance_urgent_priority_mult=Fraction(1, 1),
        band4_glut_export_priority_mult=Fraction(1, 1),
    )
    cfg_boost = TraderAIConfig(
        min_dispatch_profit=Fraction(1, 1),
        min_dispatch_roi=Fraction(0, 1),
        idle_recheck_ticks=1,
        hop_discount_step=Fraction(0, 1),
        min_discount_floor_ratio=Fraction(1, 1),
        max_cargo_hops=3,
        max_cargo_hold_ticks=100,
        shipbuilding_ordnance_urgent_priority_mult=Fraction(2, 1),
        band4_glut_export_priority_mult=Fraction(135, 100),
    )
    cash = Money.from_whole(500000, m_scale)

    p_base = plan_trade_route(
        origin_intel=orig_intel,
        dest_intel=dest_intel_plain,
        travel_ticks=24,
        remaining_cargo_space=Fraction(50, 1),
        available_cash=cash,
        unlimited_cash=True,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        leftover_goods=None,
        config=cfg_no_boost,
    )
    p_glut = plan_trade_route(
        origin_intel=orig_intel,
        dest_intel=dest_intel_plain,
        travel_ticks=24,
        remaining_cargo_space=Fraction(50, 1),
        available_cash=cash,
        unlimited_cash=True,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        leftover_goods=None,
        config=cfg_boost,
    )
    assert p_base.qualifies and p_glut.qualifies
    assert p_glut.score_per_tick == p_base.score_per_tick * Fraction(135, 100)
    # All planned buys are whole-unit multiples of qty_scale (zero < 1 unit ghost dust)
    for _, bq in p_glut.buy_quantities:
        assert bq.raw % q_scale == 0

    if gid == "cannons":
        p_ord_no = plan_trade_route(
            origin_intel=orig_intel,
            dest_intel=dest_intel_ord,
            travel_ticks=24,
            remaining_cargo_space=Fraction(50, 1),
            available_cash=cash,
            unlimited_cash=True,
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_good_cargo_space=world.config.default_good_cargo_space,
            leftover_goods=None,
            config=cfg_no_boost,
        )
        p_ord_yes = plan_trade_route(
            origin_intel=orig_intel,
            dest_intel=dest_intel_ord,
            travel_ticks=24,
            remaining_cargo_space=Fraction(50, 1),
            available_cash=cash,
            unlimited_cash=True,
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_good_cargo_space=world.config.default_good_cargo_space,
            leftover_goods=None,
            config=cfg_boost,
        )
        assert p_ord_yes.qualifies
        assert p_ord_yes.score_per_tick == p_ord_no.score_per_tick * Fraction(2, 1)

    # Unprofitable route (empty dest stock same as origin glut -> negative profit) must NOT qualify even with boosts
    p_loss = plan_trade_route(
        origin_intel=orig_intel,
        dest_intel=orig_intel,
        travel_ticks=24,
        remaining_cargo_space=Fraction(50, 1),
        available_cash=cash,
        unlimited_cash=True,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        leftover_goods=None,
        config=cfg_boost,
    )
    assert not p_loss.qualifies
    assert p_loss.score_per_tick == 0


def test_ship_cargo_hold_eliminates_sub_unit_ghost_dust_with_exact_conservation() -> None:
    built = _make_world()
    world = built.world
    cid = world.list_city_ids()[0]
    city = world.get_city(cid)
    gid = "timber"
    q_scale = world.config.qty_scale
    m_scale = world.config.money_scale
    _fund_account(world, PLAYER_ACCT, 100000)
    wh = _ensure_player_warehouse(world, cid)

    ship_type = next(iter(built.ship_types.values()))
    fleet = Fleet(
        fleet_id="g32a_test_fleet",
        owner_account=PLAYER_ACCT,
        ships=(Ship(ship_id="g32a_s1", ship_type=ship_type),),
        port_id=cid,
        qty_scale=q_scale,
        money_scale=m_scale,
    )
    assert floor_to_whole_units_raw(5 * q_scale + 75, q_scale) == 5 * q_scale

    base_px = city.market.price_model.profile_of(gid).base_price
    if city.city_warehouse.quantity_of(gid).raw < 20 * q_scale:
        city.city_warehouse.deposit(gid, Quantity.from_whole(20, q_scale), base_px)
        world._day_start_goods = world.snapshot_all_goods()  # noqa: SLF001

    # Buying 3.45 units must floor to 3 whole units with exact goods conservation
    before_goods = city.city_warehouse.quantity_of(gid).raw + wh.quantity_of(gid).raw + fleet.cargo_hold.quantity_of(gid).raw
    fleet_buy_from_market(
        fleet=fleet,
        market=city.market,
        round_index=1,
        current_tick=1,
        good_id=gid,
        quantity=Quantity(raw=3 * q_scale + q_scale // 3, scale=q_scale),
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
    )
    assert fleet.cargo_hold.quantity_of(gid).raw == 3 * q_scale
    assert fleet.cargo_hold.whole_units_of(gid) == 3
    after_buy_goods = city.city_warehouse.quantity_of(gid).raw + wh.quantity_of(gid).raw + fleet.cargo_hold.quantity_of(gid).raw
    assert after_buy_goods == before_goods

    # Reject buying strictly < 1 unit
    with pytest.raises(ValueError):
        fleet_buy_from_market(
            fleet=fleet,
            market=city.market,
            round_index=1,
            current_tick=1,
            good_id=gid,
            quantity=Quantity(raw=q_scale // 2, scale=q_scale),
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_good_cargo_space=world.config.default_good_cargo_space,
        )

    # Partial unload 1.5 units floors to 1 whole unit leaving 2 whole units on ship
    transfer_fleet_to_warehouse(
        fleet=fleet,
        warehouse=wh,
        good_id=gid,
        quantity=Quantity(raw=q_scale + q_scale // 2, scale=q_scale),
    )
    assert fleet.cargo_hold.quantity_of(gid).raw == 2 * q_scale
    assert wh.quantity_of(gid).raw == 1 * q_scale
    assert city.city_warehouse.quantity_of(gid).raw + wh.quantity_of(gid).raw + fleet.cargo_hold.quantity_of(gid).raw == before_goods

    # Load back 0.7 units rejected; sell 1.4 floors to 1 leaving 1 whole unit
    with pytest.raises(ValueError):
        transfer_warehouse_to_fleet(
            fleet=fleet,
            warehouse=wh,
            current_tick=2,
            good_id=gid,
            quantity=Quantity(raw=q_scale // 2, scale=q_scale),
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_good_cargo_space=world.config.default_good_cargo_space,
        )
    fleet_sell_to_market(
        fleet=fleet,
        market=city.market,
        round_index=1,
        good_id=gid,
        quantity=Quantity(raw=q_scale + q_scale // 4, scale=q_scale),
    )
    assert fleet.cargo_hold.quantity_of(gid).raw == 1 * q_scale
    assert city.city_warehouse.quantity_of(gid).raw + wh.quantity_of(gid).raw + fleet.cargo_hold.quantity_of(gid).raw == before_goods

    # Legacy dust full-slot clearance succeeds cleanly to 0 raw
    fleet.cargo_hold.deposit_with_total_cost(
        "salt", Quantity(raw=q_scale // 4, scale=q_scale), Money.zero(m_scale)
    )
    transfer_fleet_to_warehouse(
        fleet=fleet,
        warehouse=wh,
        good_id="salt",
        quantity=Quantity(raw=q_scale // 4, scale=q_scale),
    )
    assert fleet.cargo_hold.quantity_of("salt").raw == 0
    assert wh.quantity_of("salt").raw == q_scale // 4
    city.ledger.assert_conservation()


def test_warehouse_keeper_max_stock_cap_and_pending_shipbuilding_shortfall() -> None:
    built = _make_world()
    world = built.world
    sb = world.shipbuilding_manager
    assert sb is not None and sb.enabled
    cid = sb.list_port_ids()[0]
    city = world.get_city(cid)
    q_scale = world.config.qty_scale
    m_scale = world.config.money_scale
    _fund_account(world, PLAYER_ACCT, 500000)
    wh = _ensure_player_warehouse(world, cid)

    # 1. Keeper max_stock_cap default = 200, persists across save/restore, notifies once
    keeper = WarehouseKeeper(
        WarehouseKeeperConfig(default_max_stock_cap=200),
        money_scale=m_scale,
        player_id=PLAYER_ID,
    )
    assert keeper.get_good_max_stock_cap(cid, "timber") == 200
    keeper.set_good_max_stock_cap(cid, "timber", 5)
    keeper.set_rule(
        cid,
        "timber",
        {
            "buy_enabled": True,
            "buy_qty_mode": "custom",
            "buy_custom_target_raw": 50 * q_scale,
            "buy_price_mode": "custom",
            "buy_custom_max_price_raw": 1000 * m_scale,
        },
    )
    keeper.set_cash_reserve_floor_raw(0)
    base_px = city.market.price_model.profile_of("timber").base_price
    if city.city_warehouse.quantity_of("timber").raw < 20 * q_scale:
        city.city_warehouse.deposit("timber", Quantity.from_whole(20, q_scale), base_px)
        world._day_start_goods = world.snapshot_all_goods()  # noqa: SLF001

    keeper.on_day_end(world, day_index=1, current_tick=24)
    assert wh.quantity_of("timber").raw == 5 * q_scale
    alerts1 = keeper.consume_stock_cap_notifications()
    assert len(alerts1) == 1
    assert alerts1[0]["cap_units"] == 5

    # Next day already at cap -> no repeat spam
    keeper.on_day_end(world, day_index=2, current_tick=48)
    assert wh.quantity_of("timber").raw == 5 * q_scale
    assert keeper.consume_stock_cap_notifications() == []

    # Save / restore preserves cap and notified flag
    snap = keeper.to_save_dict()
    keeper2 = WarehouseKeeper(money_scale=m_scale, player_id=PLAYER_ID)
    keeper2.restore_save_dict(snap)
    assert keeper2.get_good_max_stock_cap(cid, "timber") == 5
    assert keeper2.get_rule(cid, "timber").stock_cap_notified is True
    # 0 = unlimited cap works cleanly
    keeper2.set_good_max_stock_cap(cid, "timber", 0)
    assert keeper2.get_good_max_stock_cap(cid, "timber") == 0

    # 2. Shipbuilding STATUS_PENDING order shortfall included in shipyard query API & keeper metrics
    eligible_type = None
    depth_by_city = {c.city_id: c.harbor_depth for c in built.bundle.world_map.cities}
    for stid in sorted(sb.ship_types.keys()):
        ok, _ = sb.check_eligibility(cid, stid, harbor_depth=depth_by_city[cid])
        if ok:
            eligible_type = stid
            break
    assert eligible_type is not None
    order = sb.place_order(
        port_id=cid,
        buyer_account=PLAYER_ACCT,
        ship_type_id=eligible_type,
        target_fleet_id=None,
        world=world,
    )
    assert order.status is ShipbuildingStatus.PENDING
    assert order.physical_required_raw

    short_gross = sb.compute_player_material_shortfalls(cid, PLAYER_ACCT)
    assert short_gross
    sample_gid = next(iter(short_gross.keys()))
    assert short_gross[sample_gid] >= order.physical_required_raw[sample_gid]

    short_net = sb.compute_player_material_shortfalls(
        cid,
        PLAYER_ACCT,
        local_warehouse_stock_raw={sample_gid: wh.quantity_of(sample_gid).raw},
    )
    expected_net = max(0, short_gross[sample_gid] - wh.quantity_of(sample_gid).raw)
    assert short_net.get(sample_gid, 0) == expected_net

    metrics = keeper.compute_city_good_metrics(world, cid, sample_gid)
    assert metrics["build_shortfall_raw"] >= order.physical_required_raw[sample_gid]
