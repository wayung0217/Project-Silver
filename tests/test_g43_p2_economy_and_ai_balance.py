"""《白銀世紀》G43-P2 5 年宏觀經濟物價地板與 12-AI 複利平衡專項回歸測試。"""

from __future__ import annotations

import json
from collections import deque
from fractions import Fraction
from pathlib import Path

from silver_sim.auto_route import ACTION_MODE_AUTO, AutoRouteActionType
from silver_sim.city_expansion import _DailyGoodSignalPoint
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    Money,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.merchant_advisor import ExternalGoodView
from silver_sim.pricing import PriceBand
import dataclasses
from silver_sim.fixed_point import Quantity
from silver_sim.rival_fleet_evolver import parse_rival_tycoon_config
from silver_sim.world_data import build_world_from_data, load_world_data, validate_world_data

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"


def _fund_account(world, acct: AccountId, silver: int, day_index: int = 1) -> None:
    m_scale = world.config.money_scale
    world.ledger.transfer(
        day_index,
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=MARS_POOL_ACCOUNT,
            to_account=acct,
            amount=Money(raw=silver * m_scale, scale=m_scale),
            nature=ExpenseNature.PASSIVE,
            memo=f"g43_p2_fund:{acct.entity_id}",
        ),
    )


def test_g43_p2_zero_float_json_and_metadata_coverage() -> None:
    def _reject_float(raw_s: str):
        raise AssertionError(f"JSON float disallowed: {raw_s}")

    for folder in (DATA_DIR, REPO_ROOT / "godot" / "config", REPO_ROOT / "godot" / "ui" / "config"):
        for p in sorted(folder.rglob("*.json")):
            json.loads(p.read_text(encoding="utf-8"), parse_float=_reject_float)

    rules_raw = json.loads((DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"))
    meta = rules_raw.get("parameter_metadata", {})
    for key in (
        "city_expansion.price_floor_stop_bleed_enabled",
        "city_expansion.price_floor_stop_bleed_ratio_of_base",
        "city_expansion.price_floor_stop_bleed_days_trigger",
        "city_expansion.price_floor_stop_bleed_min_stock_days",
        "city_expansion.price_floor_stop_bleed_grace_days",
        "city_expansion.price_floor_stop_bleed_cooldown_days",
        "city_expansion.price_floor_reopen_min_price_ratio_of_base",
    ):
        assert key in meta, f"missing parameter_metadata for {key}"

    bundle = load_world_data(DATA_DIR)
    assert validate_world_data(bundle) == ()


def test_g43_p2_three_tier_fleet_and_industry_caps_and_intel_relay_off() -> None:
    rules_raw = json.loads((DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"))
    assert rules_raw["official_staple_service"]["intel_relay_enabled"] is False

    cfg = parse_rival_tycoon_config(rules_raw["rival_tycoon"])
    rel = cfg.trade_fleet_profiles["relaxed"]
    std = cfg.trade_fleet_profiles["standard"]
    cut = cfg.trade_fleet_profiles["cutthroat"]
    assert (rel.max_fleets_general, std.max_fleets_general, cut.max_fleets_general) == (3, 4, 10)
    assert (rel.max_fleets_wealthy, std.max_fleets_wealthy, cut.max_fleets_wealthy) == (4, 5, 12)
    assert rel.max_ships_per_fleet < std.max_ships_per_fleet < cut.max_ships_per_fleet
    assert rel.port_dwell_min_ticks > std.port_dwell_min_ticks > cut.port_dwell_min_ticks

    steady = cfg.industry_profiles["steady"]
    tycoon = cfg.industry_profiles["tycoon"]
    assert steady.max_warehouses_general == 2
    assert steady.max_warehouses_wealthy == 4
    assert steady.greenfield_max_workshops_per_city == 1
    assert steady.industrial_review_interval_days == 75
    assert steady.max_industrial_liner_fleets_general == 1
    assert steady.max_industrial_liner_fleets_wealthy == 2
    assert std.port_dwell_min_ticks == 42
    assert std.port_dwell_max_ticks == 54
    assert std.fleet_review_interval_days == 70
    assert std.surplus_req_bps == 17000
    assert std.new_fleet_cooldown_days == 75
    assert steady.max_warehouses_wealthy < tycoon.max_warehouses_wealthy
    assert steady.max_industrial_liner_fleets_wealthy < tycoon.max_industrial_liner_fleets_wealthy


def test_g43_p2_track_b_counts_pending_new_fleet_orders_and_overdue_claim_respects_cap() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(
        bundle,
        seed_override=42,
        rival_count=4,
        rival_starting_preset_id="humble",
        rival_difficulty_preset="relaxed",
    )
    w = built.world
    ev = w.rival_fleet_evolver
    sb = w.shipbuilding_manager
    assert ev is not None and sb is not None
    tid = ev.active_rival_ids[0]
    acct = built.trader_accounts[tid]
    _fund_account(w, acct, 300000, day_index=1)

    tf = ev._resolved_profile.trade_fleet  # noqa: SLF001
    max_fleets = tf.max_fleets_wealthy
    assert max_fleets == 4

    # 讓該商號剛好擁有 max_fleets - 1 支船隊，再掛 1 張在造新隊訂單（target_fleet_id=None）
    existing = [fl for fl in w.fleet_registry.list_fleets() if fl.owner_account == acct]
    proto_fl = existing[0]
    proto_ship = proto_fl.ships[0]
    home = ev.home_port_of(tid)
    seq = 10
    while len([fl for fl in w.fleet_registry.list_fleets() if fl.owner_account == acct]) < max_fleets - 1:
        seq += 1
        cloned = proto_ship.__class__(
            ship_id=f"{tid}_cap_s_{seq}",
            ship_type=proto_ship.ship_type,
            crew_count=proto_ship.crew_count,
            hull_scale=proto_ship.hull_scale,
            current_hull_raw=proto_ship.current_hull_raw,
        )
        w.fleet_registry.create_fleet(
            f"{tid}_cap_fl_{seq}",
            owner_account=acct,
            port_id=home,
            ships=(cloned,),
            sea_chart=w.sea_chart,
        )
        w.fleet_registry.reserve_ship_id(cloned.ship_id)

    ord_obj = sb.place_order(
        world=w,
        port_id=home,
        buyer_account=acct,
        ship_type_id="niaochuan",
        target_fleet_id=None,
        approved_day=1,
        enforce_concurrent_limits=False,
    )
    assert ord_obj.target_fleet_id is None

    orders_before = len(sb.list_orders(buyer_account=acct))
    r_min, r_max = ev.get_initial_fleet_review_day_range()
    ev.on_day_end(w, day_index=r_max + 5, tick_idx=(r_max + 5) * 24)
    new_fleet_orders_after = [
        o for o in sb.list_orders(buyer_account=acct) if o.target_fleet_id is None
    ]
    assert len(new_fleet_orders_after) == orders_before, (
        "Track B must count pending new-fleet orders toward max_fleets"
    )


def test_g43_p2_price_floor_stop_bleed_and_reopen_guard() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42, rival_count=4)
    w = built.world
    ce = w._city_expansion_handler  # noqa: SLF001
    assert ce is not None
    assert ce.config.price_floor_stop_bleed_enabled is True
    assert ce.config.price_floor_stop_bleed_ratio_of_base == Fraction(30, 100)
    assert ce.config.price_floor_stop_bleed_days_trigger == 21
    assert ce.config.price_floor_reopen_min_price_ratio_of_base == Fraction(58, 100)
    assert ce.config.band4_glut_exempt_goods == ("rice", "timber", "tung_oil")

    cid = "hongkong"
    city = w.get_city(cid)
    gid = "salt"
    city_ws = [ws for ws in city.workshops if ws.is_city_owned and ws.output_good_id == gid]
    assert city_ws
    q_scale = city.config.qty_scale

    # 塞入高庫存使 salt 跌至 <= 0.30x 基準價並超過 16 天庫存
    base_px = ce._base_prices[gid]  # noqa: SLF001
    cwh = city.city_warehouse
    cwh.deposit(gid, Quantity(raw=5000 * q_scale, scale=q_scale), unit_cost=Money(raw=100, scale=100))
    cur_px = city.market.current_price(gid)
    assert cur_px <= base_px * ce.config.price_floor_stop_bleed_ratio_of_base

    # 清空虧損歷史，塞入連續 21 天貼地市價訊號
    ce._group_loss_history.setdefault(cid, {})[gid] = deque()  # noqa: SLF001
    sig_dq = ce._good_signal_history.setdefault(cid, {}).setdefault(gid, deque())  # noqa: SLF001
    sig_dq.clear()
    day_now = 30
    for d in range(day_now - 20, day_now + 1):
        sig_dq.append(
            _DailyGoodSignalPoint(
                day_index=d,
                price=cur_px,
                band=city.market.current_band(gid),
                stock_raw=cwh.quantity_of(gid).raw,
            )
        )
    ext_short = {
        g: ExternalGoodView(
            has_consumer_intel=True,
            consumer_ports=1,
            consumer_shortage_ports=1,
            consumer_shortage_ratio=Fraction(1, 1),
            consumer_weighted_avg_price=base_px * 2,
            consumer_is_shortage=True,
            has_producer_intel=False,
            producer_ports=0,
            producer_glut_ports=0,
            producer_glut_ratio=Fraction(0, 1),
            producer_is_glutted=False,
            producer_all_band0_critical=False,
        )
        for g in city.tracked_goods
    }
    # G43-P5 預設 loss_window_days=14 < days_trigger=21，常規視窗下不得提早貼地降檔
    ce._run_step9_1_capacity_step_down(city=city, day_index=day_now, ext_views=ext_short)  # noqa: SLF001
    city_ws_def = [ws for ws in city.workshops if ws.is_city_owned and ws.output_good_id == gid]
    assert max(ws.effective_capacity_ratio for ws in city_ws_def) == Fraction(1, 1)

    # 測試本地放寬觀察視窗至 21 天，以驗證 21 天貼地止血降檔與 0.58x 重啟防乒乓機制本身
    orig_ce_cfg = ce._config  # noqa: SLF001
    ce._config = dataclasses.replace(orig_ce_cfg, loss_window_days=21)  # noqa: SLF001
    try:
        ce._run_step9_1_capacity_step_down(city=city, day_index=day_now, ext_views=ext_short)  # noqa: SLF001
    finally:
        ce._config = orig_ce_cfg  # noqa: SLF001
    city_ws_after = [ws for ws in city.workshops if ws.is_city_owned and ws.output_good_id == gid]
    assert max(ws.effective_capacity_ratio for ws in city_ws_after) == Fraction(4, 5)

    # 重啟防乒乓：市價仍低於 0.58x 基準價（非 BAND_0_CRITICAL）時，即使過了冷卻期也不得重啟
    drain_raw = max(0, cwh.quantity_of(gid).raw - 300 * q_scale)
    if drain_raw > 0:
        cwh.withdraw(gid, Quantity(raw=drain_raw, scale=q_scale))
    # 調整庫存到 Band 3（低於 0.58x 但非 BAND_4_GLUT 也非 BAND_0_CRITICAL）
    while city.market.current_band(gid) is PriceBand.BAND_4_GLUT and cwh.quantity_of(gid).raw > 5 * q_scale:
        cwh.withdraw(gid, Quantity(raw=5 * q_scale, scale=q_scale))
    while (
        city.market.current_price(gid) >= base_px * ce.config.price_floor_reopen_min_price_ratio_of_base
        and cwh.quantity_of(gid).raw < 5000 * q_scale
    ):
        cwh.deposit(gid, Quantity(raw=5 * q_scale, scale=q_scale), unit_cost=Money(raw=100, scale=100))
    if (
        city.market.current_band(gid) not in (PriceBand.BAND_4_GLUT, PriceBand.BAND_0_CRITICAL)
        and city.market.current_price(gid) < base_px * ce.config.price_floor_reopen_min_price_ratio_of_base
    ):
        ce._run_step9_2_capacity_step_up(city=city, day_index=day_now + 30, ext_views=ext_short)  # noqa: SLF001
        city_ws_re = [ws for ws in city.workshops if ws.is_city_owned and ws.output_good_id == gid]
        assert max(ws.effective_capacity_ratio for ws in city_ws_re) == Fraction(4, 5)


def test_g43_p2_private_warehouse_reserve_and_template_a_auto_unload() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42, rival_count=4)
    w = built.world
    rdir = w.rival_tycoon_director
    assert rdir is not None
    tid = rdir.active_rival_ids[0]
    acct = built.trader_accounts[tid]
    cid = "hongkong"
    sim = w.get_city(cid)
    fee_raw = int(rdir.config.warehouse_establish_fee) * w.config.money_scale
    _fund_account(w, acct, 100000, day_index=1)
    assert w.establish_trader_warehouse(trader_id=tid, city_id=cid, fee_raw=fee_raw)
    wh = w.get_trader_warehouse(cid, tid)
    assert wh is not None

    # 克隆既有 ws_tools 作為商號私營工坊並驗證 ore 備料保留達 workshop_unload_target_days = 18d
    base_ws = next(ws for ws in sim.workshops if ws.output_good_id == "tools")
    ws_tools = dataclasses.replace(
        base_ws,
        workshop_id=f"{tid}_test_tools",
        owner_account=acct,
        warehouse_id=wh.warehouse_id,
        completed_day=1,
        is_mothballed=False,
    )
    sim._workshops = (*sim._workshops, ws_tools)  # noqa: SLF001
    sim._invalidate_workshop_caches()  # noqa: SLF001
    unload_days = int(w.auto_route_rules["workshop_unload_target_days"])
    assert unload_days >= 18
    q_scale = w.config.qty_scale
    ore_daily_raw = dict(ws_tools.full_input_demands)["ore"].raw
    put_raw = ore_daily_raw * (unload_days + 2)
    wh.deposit("ore", Quantity(raw=put_raw, scale=q_scale), unit_cost=Money(raw=100, scale=100))

    rdir._clear_private_warehouse_surplus(w, tid, day_index=2)  # noqa: SLF001
    assert wh.quantity_of("ore").raw >= ore_daily_raw * unload_days

    # 驗證 Template A UNLOAD_TO_WAREHOUSE 採 ACTION_MODE_AUTO
    fl = next(f for f in w.fleet_registry.list_fleets() if f.owner_account == acct)
    other_ports = [p for p in sorted(w.list_city_ids()) if p != cid]
    route = rdir._build_template_a_route(  # noqa: SLF001
        w, tid, cid, ws_tools, other_ports, {cid}, {}, set(), 2, fl
    )
    if route is not None:
        unload_actions = [
            a
            for st in route.stops
            for a in st.actions
            if a.action_type is AutoRouteActionType.UNLOAD_TO_WAREHOUSE
        ]
        assert unload_actions
        assert all(a.mode == ACTION_MODE_AUTO for a in unload_actions)


def test_g43_p2_10day_conservation_zero_raw() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(
        bundle,
        seed_override=20261228,
        rival_count=12,
        rival_difficulty_preset="standard",
        player_home_port_id="hongkong",
        player_starting_silver="20000",
        player_starting_ship_type_id="niaochuan",
        mirror_player_start=True,
    )
    w = built.world
    for _ in range(10):
        rep = w.advance_day()
        assert rep.settlement.money_conservation.imbalance.raw == 0
        for rec in rep.settlement.global_goods_conservation.records:
            assert rec.imbalance.raw == 0
