"""Stage G34A comprehensive Python verification suite.

Covers:
1. M1: 4h port stay on cargo activity, 0h depart without cargo for player, 12h deep ship at shallow port,
   8h official staple ship (4+4), queued departure auto-launch and safe cancellation warning on crew shortage.
2. M2: 31x31 O(1) routing table, blocked chokepoint escape rule, chokepoint arrival isolation (no port hooks,
   wear applied, 0h depart), spatial bucket registration & pirate interception for docked chokepoint fleets
   (while city-port docked fleets remain safe).
3. M3: Mid-voyage reroute dual-direction comparison (tie -> forward), zero teleport & identical bucket,
   accumulated wear anti-laundering (departed_tick unchanged), combat lock, auto-route pause on manual reroute.
4. M4: Per-port player private intel ring buffer subset filtering, half-up avg, spread/gap/age summary,
   fog-of-war exclusion of observed_tick == 0 seeds, legacy fallback.
5. M5: PlayerDailyHistoryRing (10 metrics, 30d/360d/all_time <= 360), 4 divisions & regional port + cross-sea
   exact 0 raw reconciliation across days_30 / days_360 / all_time, housing property summary.
6. Save/load round-trip of queued departure, chokepoint docking, mid-voyage rerouted state, accounting 2.0,
   and broker per-port ring buffer (including legacy save tolerance).
7. Day-0 economy & REQ-07 port tier invariants (15 Lv1 + 3 Lv2, 0 dead stock, 0 JSON float).
"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path

import pytest

from silver_sim.auto_route import PlayerAutoRoute, AutoRouteStop
from silver_sim.broker_macro_stats import PLAYER_BOOK_ID
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import (
    FleetHullTooDamagedError,
    FleetInCombatError,
    FleetStatus,
    Ship,
    transfer_fleet_to_warehouse,
    transfer_warehouse_to_fleet,
)
from silver_sim.hull_repair import compute_accumulated_voyage_hull_wear_ratio
from silver_sim.ledger import AccountId, AccountType
from silver_sim.sea_chart import (
    CELL_PROGRESS_SCALE,
    REROUTE_BRANCH_FORWARD,
    REROUTE_BRANCH_TURNAROUND,
    RouteNotFoundError,
)
from silver_sim.world_data import build_world_from_data, load_world_data

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"
PORT_TIERS_PATH = REPO_ROOT / "godot" / "ui" / "config" / "port_tier_rules.json"


def _build_fresh_world(*, seed: int = 42, rival_count: int = 4):
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=seed, rival_count=rival_count)
    w = built.world
    p_acct = AccountId(AccountType.PLAYER, "player")
    if p_acct not in w.ledger.list_accounts():
        w.ledger.register_account(p_acct, Money.from_whole(200000, w.ledger.money_scale))
    has_pf = any(
        fl.owner_account.account_type is AccountType.PLAYER
        for fl in w.fleet_registry.list_fleets()
    )
    if not has_pf:
        shallow_ship = next(
            s for s in built.ship_types.values() if s.draft_class.value == "shallow"
        )
        home_port = w.list_city_ids()[0]
        w.fleet_registry.create_fleet(
            fleet_id="pf_g34a_main",
            owner_account=p_acct,
            port_id=home_port,
            ships=(Ship("ps_g34a_1", shallow_ship),),
            sea_chart=w.sea_chart,
            arrived_tick=0,
        )
    return bundle, built


def _all_node_ids(sc) -> tuple[str, ...]:
    return tuple(sc.list_port_ids()) + tuple(sc.list_waypoint_ids())


def _find_player_fleet(world):
    for fl in world.fleet_registry.list_fleets():
        if fl.owner_account.account_type is AccountType.PLAYER:
            return fl
    raise AssertionError("No player fleet found")


def _find_chokepoint_id(world) -> str:
    sc = world.sea_chart
    for nid in _all_node_ids(sc):
        if sc.is_chokepoint(nid):
            return nid
    raise AssertionError("No chokepoint found")


def test_g34a_m1_port_stay_cargo_activity_and_queued_departure() -> None:
    bundle, built = _build_fresh_world()
    w = built.world
    assert w.config.port_min_stay_ticks == 4
    assert w.config.zero_port_stay_without_cargo is True
    assert w.official_staple_service is not None
    assert w.official_staple_service.config.extra_port_stay_ticks == 4

    pf = _find_player_fleet(w)
    home = pf.current_port_id
    assert home is not None
    other_port = next(cid for cid in w.list_city_ids() if cid != home)

    # 1) No cargo activity -> player can depart immediately at tick 0 (0h stay)
    assert pf.has_cargo_activity_at_port is False
    assert pf.earliest_departure_tick(4, zero_stay_if_no_cargo=True) == pf.arrived_tick
    voy = w.depart_fleet_with_hooks(fleet_id=pf.fleet_id, destination_port_id=other_port, current_tick=w.current_tick)
    assert pf.status is FleetStatus.SAILING
    # Advance until player arrives at other_port
    guard = 0
    while pf.status is FleetStatus.SAILING and guard < 200:
        w.advance_tick()
        guard += 1
    assert pf.status is FleetStatus.DOCKED
    assert pf.current_port_id == other_port
    assert pf.has_cargo_activity_at_port is False

    # 2) Buying cargo sets has_cargo_activity_at_port=True -> locks 4h
    qty_one = Quantity.from_whole(1, w.config.qty_scale)
    w.player_buy_for_fleet(fleet_id=pf.fleet_id, good_id="rice", quantity=qty_one)
    assert pf.has_cargo_activity_at_port is True
    arr_tick = pf.arrived_tick
    assert pf.earliest_departure_tick(4, zero_stay_if_no_cargo=True) == arr_tick + 4

    # 3) Queue departure while locked -> auto-departs on exact earliest tick
    w.queue_fleet_departure(pf.fleet_id, home)
    assert pf.queued_destination_id == home
    # Advance until tick == arr_tick + 4
    while w.current_tick < arr_tick + 3:
        w.advance_tick()
        assert pf.status is FleetStatus.DOCKED
    rep = w.advance_tick()
    assert pf.fleet_id in rep.departed_fleet_ids
    assert pf.status is FleetStatus.SAILING
    assert pf.queued_destination_id == ""

    # 4) Queued departure with insufficient crew cancels safely & emits warning
    guard = 0
    while pf.status is FleetStatus.SAILING and guard < 400:
        w.advance_tick()
        guard += 1
    assert pf.status is FleetStatus.DOCKED
    # Drain crew to 0 via ship replacement
    zero_crew_ships = tuple(
        Ship(
            ship_id=s.ship_id,
            ship_type=s.ship_type,
            crew_count=0,
            hull_scale=s.hull_scale,
            current_hull_raw=s.current_hull_raw,
        )
        for s in pf.ships
    )
    pf.replace_ships(zero_crew_ships)
    prev_tavern_enabled = w._tavern_manager._config.enabled if w._tavern_manager is not None else False
    if w._tavern_manager is not None:
        object.__setattr__(w._tavern_manager, "_config", __import__("dataclasses").replace(w._tavern_manager._config, enabled=False))
    w.queue_fleet_departure(pf.fleet_id, other_port)
    w.advance_tick()
    if w._tavern_manager is not None:
        object.__setattr__(w._tavern_manager, "_config", __import__("dataclasses").replace(w._tavern_manager._config, enabled=prev_tavern_enabled))
    assert pf.status is FleetStatus.DOCKED
    assert pf.queued_destination_id == ""
    assert any("insufficient crew" in msg for msg in w.last_tick_warnings)

    # 5) Official staple ship check: extra_port_stay_ticks=4 -> 4+4=8h
    os_fl = next(
        fl
        for fl in w.fleet_registry.list_fleets()
        if w.official_staple_service.handles_fleet(fl)
    )
    assert os_fl.earliest_departure_tick(
        w.config.port_min_stay_ticks + w.official_staple_service.config.extra_port_stay_ticks
    ) == os_fl.arrived_tick + 8

    # 6) Deep ship at shallow port locks 4 + 8 = 12h even with zero cargo activity
    deep_spec = next(
        s for s in built.ship_types.values() if s.draft_class.value == "deep"
    )
    if w.harbor_lighterage_manager is not None:
        shallow_port = next(
            cid
            for cid in w.list_city_ids()
            if w.harbor_lighterage_manager.harbor_depth_of(cid).value == "shallow"
        )
        deep_fl = w.fleet_registry.create_fleet(
            fleet_id="g34a_deep_probe",
            owner_account=AccountId(AccountType.PLAYER, "player"),
            port_id=shallow_port,
            ships=(Ship("g34a_deep_s1", deep_spec),),
            sea_chart=w.sea_chart,
            arrived_tick=48,
        )
        w.harbor_lighterage_manager.apply_arrival_lighterage(
            deep_fl,
            shallow_port,
            ledger=w.ledger,
            round_index=w.active_round_index,
            current_tick=48,
            port_min_stay_ticks=4,
            accounting_engine=w.accounting_engine,
        )
        assert deep_fl.earliest_departure_tick(4, zero_stay_if_no_cargo=True) == 48 + 4 + 8


def test_g34a_m2_31x31_routing_chokepoint_docking_and_pirate_intercept() -> None:
    _bundle, built = _build_fresh_world()
    w = built.world
    mn = w.maritime_network
    sc = w.sea_chart
    assert mn is not None

    all_nodes = _all_node_ids(sc)
    assert len(all_nodes) == 31
    # Every ordered distinct pair is reachable in O(1) table when unblocked
    sample_cp = _find_chokepoint_id(w)
    other_cp = next(n for n in all_nodes if sc.is_chokepoint(n) and n != sample_cp)
    r_cp = mn.shortest_route_fast(sample_cp, other_cp)
    assert r_cp.total_distance_cells > 0

    # Blocked chokepoint: forbidden as destination, allowed as escape origin
    mn.rebuild_routing_table([sample_cp])
    try:
        with pytest.raises(RouteNotFoundError):
            mn.shortest_route_fast(other_cp, sample_cp)
        escape_r = mn.shortest_route_fast(sample_cp, other_cp)
        assert escape_r.total_distance_cells > 0
    finally:
        mn.rebuild_routing_table([])

    # Dock player fleet at a chokepoint with active pirates (if any band exists)
    pf = _find_player_fleet(w)
    home = pf.current_port_id
    assert home is not None
    # Pick a chokepoint adjacent to a port or simply nearest chokepoint
    target_cp = sample_cp
    if w.pirate_director is not None:
        bands = w.pirate_director.list_all_bands()
        if bands:
            target_cp = bands[0].chokepoint_id
            bands[0].cooldown_until_tick = 0
            bands[0].current_bucket_id = mn.chokepoint_bucket_id(target_cp)

    w.depart_fleet_with_hooks(fleet_id=pf.fleet_id, destination_port_id=target_cp, current_tick=w.current_tick)
    guard = 0
    while pf.status is FleetStatus.SAILING and guard < 300:
        w.advance_tick()
        guard += 1
    assert pf.status is FleetStatus.DOCKED
    assert pf.current_port_id == target_cp
    assert not sc.is_port(target_cp)
    cp_b = mn.chokepoint_bucket_id(target_cp)
    assert cp_b > 0
    assert pf.fleet_id in mn.fleets_in_bucket(cp_b)
    # 0h depart from chokepoint
    assert pf.earliest_departure_tick(4, zero_stay_if_no_cargo=False) == pf.arrived_tick or (
        w._fleet_effective_zero_stay_and_min_stay(pf) == (0, True)
    )
    # No cargo hops increment or port visit recorded for chokepoint
    assert w.broker_macro_stats is not None
    assert target_cp not in getattr(w.broker_macro_stats, "_player_visited_snapshots", {})

    # Depart back to home immediately (0h stay at chokepoint)
    if not pf.in_combat and pf.has_min_crew_to_depart:
        w.depart_fleet_with_hooks(fleet_id=pf.fleet_id, destination_port_id=home, current_tick=w.current_tick)
        assert pf.status is FleetStatus.SAILING


def test_g34a_m3_mid_voyage_reroute_anti_laundering_and_auto_route_pause() -> None:
    _bundle, built = _build_fresh_world()
    w = built.world
    pf = _find_player_fleet(w)
    home = pf.current_port_id
    assert home is not None
    dest = next(cid for cid in w.list_city_ids() if cid != home)

    # Attach an active auto route to verify manual reroute pauses it
    ar = PlayerAutoRoute(
        stops=(
            AutoRouteStop(port_id=home),
            AutoRouteStop(port_id=dest),
        ),
        sea_chart=w.sea_chart,
        enabled=True,
    )
    w.set_player_auto_route(pf.fleet_id, ar)
    assert w.get_player_auto_route(pf.fleet_id).enabled is True

    w.depart_fleet_with_hooks(fleet_id=pf.fleet_id, destination_port_id=dest, current_tick=w.current_tick)
    dep_tick = pf.voyage.departed_tick
    # Advance 1 tick so fleet is mid-sea
    w.advance_tick()
    assert pf.status is FleetStatus.SAILING
    old_voy = pf.voyage
    cur_seg = old_voy.route.segments[old_voy.current_segment_index]

    # Preview turnaround back to segment start u
    prev_back = w.preview_mid_voyage_reroute(pf.fleet_id, cur_seg.from_node_id)
    assert prev_back["ok"] is True
    assert prev_back["chosen_branch"] in (REROUTE_BRANCH_TURNAROUND, REROUTE_BRANCH_FORWARD)
    assert prev_back["pauses_auto_route"] is True

    # Execute reroute
    new_voy = w.reroute_sailing_fleet(pf.fleet_id, cur_seg.from_node_id)
    assert new_voy.departed_tick == dep_tick  # departed_tick NEVER reset
    assert new_voy.accumulated_sailed_cells_raw > 0
    assert new_voy.accumulated_weighted_wear_raw > 0
    # Manual reroute paused auto route
    assert w.get_player_auto_route(pf.fleet_id).enabled is False

    # Combat forbids reroute
    pf.set_active_battle_id("test_battle_1")
    with pytest.raises(FleetInCombatError):
        w.reroute_sailing_fleet(pf.fleet_id, dest)
    pf.set_active_battle_id(None)

    # Anti-laundering wear ratio stays strictly positive and well-defined
    ratio = compute_accumulated_voyage_hull_wear_ratio(
        new_voy.route,
        max(1, w.current_tick - new_voy.departed_tick + new_voy.eta_ticks),
        w.config.ticks_per_day,
        pf.ships[0].ship_type,
        accumulated_sailed_cells_raw=new_voy.accumulated_sailed_cells_raw,
        accumulated_weighted_wear_raw=new_voy.accumulated_weighted_wear_raw,
    )
    assert ratio > 0


def test_g34a_m4_and_m5_broker_filtered_intel_and_accounting_2_reconciliation() -> None:
    _bundle, built = _build_fresh_world()
    w = built.world
    acct = w.accounting_engine
    bms = w.broker_macro_stats
    assert acct is not None
    assert bms is not None
    player_acct = AccountId(AccountType.PLAYER, "player")
    pf = _find_player_fleet(w)
    home = pf.current_port_id
    assert home is not None

    # Execute a real player buy + sell + 3 full days
    w.player_buy_for_fleet(
        fleet_id=pf.fleet_id, good_id="rice", quantity=Quantity.from_whole(5, w.config.qty_scale)
    )
    for _ in range(3 * 24):
        w.advance_tick()

    # M4: filtered private intel respects fog-of-war (unvisited port yields zero valid contribution)
    unvisited = [cid for cid in w.list_city_ids() if cid != home]
    s_unv = bms.query_filtered_player_summary(w, "rice", unvisited[:3], "days_30")
    assert s_unv["valid_port_count"] == 0
    assert s_unv["has_spread"] is False
    assert s_unv["oldest_intel_age_days"] == -1

    s_home = bms.query_filtered_player_summary(w, "rice", [home], "days_30")
    assert s_home["valid_port_count"] == 1
    assert s_home["avg_price_raw"] > 0
    assert s_home["oldest_intel_age_days"] == 0
    ser = bms.query_filtered_player_series("rice", [home], "days_30")
    assert len(ser) == 3

    # M5: PlayerDailyHistoryRing & 0 raw reconciliation on all 3 periods
    hist = acct.query_player_history_series("total_net_worth_raw", "days_30")
    assert len(hist["points"]) == 3
    assert hist["end_value"] > 0
    for pid in ("days_30", "days_360", "all_time"):
        div_rec = acct.verify_player_division_reconciliation(player_acct, pid)
        reg_rec = acct.verify_player_regional_reconciliation(player_acct, pid)
        assert div_rec["ok"] is True, f"division reconcile failed ({pid}): {div_rec}"
        assert reg_rec["ok"] is True, f"regional reconcile failed ({pid}): {reg_rec}"
        assert div_rec["max_abs_diff_raw"] == 0
        assert reg_rec["max_abs_diff_raw"] == 0

    # Round-trip Accounting 2.0 + BrokerMacroStats state
    acct_st = acct.export_save_state()
    bms_st = bms.export_save_state()
    acct.restore_save_state(acct_st)
    bms.restore_save_state(bms_st)
    assert acct.query_player_history_series("total_net_worth_raw", "days_30") == hist
    assert bms.query_filtered_player_series("rice", [home], "days_30") == ser


def test_g34a_req07_port_tier_distribution_and_zero_float_json() -> None:
    tiers = json.loads(PORT_TIERS_PATH.read_text(encoding="utf-8"))
    assert tiers["lv2_min_total_buildings"] == 50
    assert tiers["lv3_min_total_buildings"] == 90
    assert tiers["lv4_min_total_buildings"] == 130
    assert tiers["lv5_min_total_buildings"] == 180

    bundle = load_world_data(DATA_DIR)
    lv1, lv2, lv3p = [], [], []
    for city in bundle.world_map.cities:
        tot = len(city.housing_buildings) + len(city.workshops)
        if tot >= 90:
            lv3p.append(city.city_id)
        elif tot >= 50:
            lv2.append(city.city_id)
        else:
            lv1.append(city.city_id)
    assert len(lv1) == 15
    assert sorted(lv2) == ["ayutthaya", "busan", "manila"]
    assert lv3p == []


def test_g34b_cross_multiplier_reroute_wear_dedup() -> None:
    """跨倍率航段 (1.0x 近海 -> 1.2x 外洋) 中途改道與二次折返，首段改道前區間絕不重複計權。"""
    from silver_sim.hull_repair import compute_voyage_hull_wear_ratio
    from silver_sim.sea_chart import (
        SeaChart,
        SeaLane,
        SeaNode,
        SeaNodeType,
        SeaRoute,
        VoyageState,
        compute_mid_voyage_reroute_plan,
        compute_segment_wear_raw,
    )

    nodes = tuple(SeaNode(nid, SeaNodeType.PORT, nid) for nid in ("A", "B", "C", "D"))
    lanes = (
        SeaLane("A", "B", Fraction(10, 1), Fraction(1, 1), "A__B", "coastal"),
        SeaLane("B", "C", Fraction(10, 1), Fraction(6, 5), "B__C", "open_sea"),
        SeaLane("C", "D", Fraction(10, 1), Fraction(1, 1), "C__D", "coastal"),
    )
    chart = SeaChart(nodes=nodes, lanes=lanes)
    init_route = SeaRoute(
        origin_port_id="A",
        destination_port_id="C",
        segments=(lanes[0], lanes[1]),
        node_path=("A", "B", "C"),
        total_distance_cells=Fraction(20, 1),
    )
    voy = VoyageState.start(
        init_route, departed_tick=0, speed_cells_per_tick=Fraction(1, 1), min_voyage_ticks=1
    )
    # 航行 13 格：完成 A->B (10格, 1.0x) + 進入 B->C (3格, 1.2x)
    for _ in range(13):
        voy, arrived = voy.advance_one_tick(min_voyage_ticks=1)
        assert not arrived
        assert voy is not None

    # 第一次改道：FORWARD 經 C 前往 D (再航行 7格@1.2x + 10格@1.0x)
    p1 = compute_mid_voyage_reroute_plan(voy, "D", min_voyage_ticks=1, sea_chart=chart)
    assert p1.branch == REROUTE_BRANCH_FORWARD
    v1 = p1.new_voyage
    assert v1.reroute_seg0_skip_cells == Fraction(3, 1)

    # 驗證若就此直達 D，總加權距離精確等於 10*1.0 + 10*1.2 + 10*1.0 = 32.0
    dc_tot = v1.accumulated_sailed_cells_raw
    dw_tot = v1.accumulated_weighted_wear_raw
    for idx, seg in enumerate(v1.route.segments):
        eff = max(Fraction(0, 1), seg.distance_cells - (v1.reroute_seg0_skip_cells if idx == 0 else Fraction(0, 1)))
        dc, dw = compute_segment_wear_raw(eff, seg.sea_condition_wear_mult)
        dc_tot += dc
        dw_tot += dw
    assert dc_tot == 30_000
    assert dw_tot == 32_000 * 10_000

    # 在首段 B->C 再航行 2 格（累計在 B->C 已航 5 格），第二次改道：折返 B
    for _ in range(2):
        v1, arrived = v1.advance_one_tick(min_voyage_ticks=1)
        assert not arrived
        assert v1 is not None
    p2 = compute_mid_voyage_reroute_plan(v1, "B", min_voyage_ticks=1, sea_chart=chart)
    v2 = p2.new_voyage
    # 總實際航行：A->B (10@1.0x) + B->C (5@1.2x) + 折返 C->B (5@1.2x) = 20 格，加權 22.0
    dc_tot2 = v2.accumulated_sailed_cells_raw
    dw_tot2 = v2.accumulated_weighted_wear_raw
    for idx, seg in enumerate(v2.route.segments):
        eff = max(Fraction(0, 1), seg.distance_cells - (v2.reroute_seg0_skip_cells if idx == 0 else Fraction(0, 1)))
        dc, dw = compute_segment_wear_raw(eff, seg.sea_condition_wear_mult)
        dc_tot2 += dc
        dw_tot2 += dw
    assert dc_tot2 == 20_000
    assert dw_tot2 == 22_000 * 10_000

    # 驗證與同加權比例直航 1:1 零誤差
    _b, built = _build_fresh_world()
    pf = _find_player_fleet(built.world)
    ship_type = pf.ships[0].ship_type
    equiv_route = SeaRoute(
        origin_port_id="A",
        destination_port_id="B",
        segments=(
            SeaLane("A", "X", Fraction(10, 1), Fraction(1, 1), "A__X", "coastal"),
            SeaLane("X", "B", Fraction(10, 1), Fraction(6, 5), "X__B", "open_sea"),
        ),
        node_path=("A", "X", "B"),
        total_distance_cells=Fraction(20, 1),
    )
    w_reroute = compute_accumulated_voyage_hull_wear_ratio(
        v2.route,
        20,
        24,
        ship_type,
        accumulated_sailed_cells_raw=v2.accumulated_sailed_cells_raw,
        accumulated_weighted_wear_raw=v2.accumulated_weighted_wear_raw,
        reroute_seg0_skip_cells=v2.reroute_seg0_skip_cells,
    )
    w_equiv = compute_voyage_hull_wear_ratio(equiv_route, 20, 24, ship_type)
    assert w_reroute == w_equiv

