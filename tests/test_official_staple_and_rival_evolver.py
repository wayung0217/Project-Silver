"""G26 單元測試：官督民生點對點擺渡（OfficialStapleService）與宿敵開局編制／雙軌演化（RivalFleetEvolver）。"""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path

import pytest

from silver_sim.fleet import ShipRole
from silver_sim.ledger import AccountType
from silver_sim.rival_fleet_evolver import score_escort_candidate, select_rivals_balanced
from silver_sim.world_data import build_world_from_data, load_world_data

DATA_DIR = Path(__file__).resolve().parent.parent / "data"

EXPECTED_OFFICIAL_ROUTES = {
    frozenset(("busan", "dengzhou")),
    frozenset(("busan", "nagasaki")),
    frozenset(("nagasaki", "sakai")),
    frozenset(("anping", "naha")),
    frozenset(("anping", "ningbo")),
    frozenset(("anping", "yuegang")),
    frozenset(("yazhou", "hongkong")),
    frozenset(("hongkong", "hoian")),
    frozenset(("hoian", "manila")),
    frozenset(("makassar", "brunei")),
    frozenset(("makassar", "batavia")),
    frozenset(("melaka", "aceh")),
    frozenset(("ayutthaya", "melaka")),
    frozenset(("dengzhou", "ningbo")),
    frozenset(("nagasaki", "naha")),
    frozenset(("yuegang", "hongkong")),
    frozenset(("hoian", "ayutthaya")),
    frozenset(("melaka", "batavia")),
    frozenset(("manila", "brunei")),
    frozenset(("ningbo", "hongkong")),
    frozenset(("hongkong", "melaka")),
}


def test_world_map_three_tier_roster_and_13_point_to_point_routes() -> None:
    bundle = load_world_data(DATA_DIR)
    officials = [t for t in bundle.world_map.traders if t.actor_tier == "official_staple"]
    rivals = [t for t in bundle.world_map.traders if t.actor_tier == "rival_tycoon"]

    assert len(officials) == 21
    assert len(rivals) == 12
    assert len(bundle.world_map.traders) == 33

    routes = set()
    for off in officials:
        assert len(off.fleets) == 1
        fl = off.fleets[0]
        is_trunk = frozenset(off.fixed_route_ports) in (
            frozenset(("ningbo", "hongkong")),
            frozenset(("hongkong", "melaka")),
        )
        assert len(fl.ships) == 1
        assert off.initial_cash == Fraction(90000, 1)
        assert all(s.ship_type_id == "shachuan" for s in fl.ships)
        assert len(off.fixed_route_ports) == 2
        routes.add(frozenset(off.fixed_route_ports))
    assert routes == EXPECTED_OFFICIAL_ROUTES

    doc_counts: dict[str, int] = {}
    for rv in rivals:
        assert rv.initial_cash == Fraction(20000, 1)
        assert len(rv.fleets) == 1
        assert len(rv.fleets[0].ships) == 1
        assert rv.fleets[0].ships[0].ship_type_id == "niaochuan"
        assert rv.display_name_zh and rv.display_name_zh != rv.trader_id
        doc_counts[rv.doctrine] = doc_counts.get(rv.doctrine, 0) + 1
    assert doc_counts == {
        "industrial_monopolist": 3,
        "ocean_galleon": 3,
        "speculative_clipper": 3,
        "bulk_lifeline": 3,
    }


def test_balanced_rival_selection_avoids_player_home_port() -> None:
    bundle = load_world_data(DATA_DIR)
    rivals = [t for t in bundle.world_map.traders if t.actor_tier == "rival_tycoon"]
    city_circles = {c.city_id: c.trade_circle_id for c in bundle.world_map.cities}

    for count in (4, 6, 8, 12):
        picked = select_rivals_balanced(
            rivals,
            rival_count=count,
            player_home_port_id="hongkong",
            city_circles=city_circles,
        )
        assert len(picked) == count
        assert len({t.trader_id for t in picked}) == count
        if count <= 8:
            assert all(t.fleets[0].home_port_id != "hongkong" for t in picked)
        if count == 4:
            assert len({t.doctrine for t in picked}) == 4


def test_official_staple_zero_governance_and_zero_expansion_over_30_days() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(
        bundle,
        seed_override=42,
        rival_count=4,
        rival_starting_preset_id="humble",
        rival_aggression="standard",
    )
    world = built.world
    off_ids = world.official_staple_trader_ids
    assert len(off_ids) == 21
    assert len(world.rival_fleet_evolver.active_rival_ids) == 4
    assert len(built.trader_accounts) == 21 + 4

    for _ in range(30):
        world.advance_day()

    assert world.ledger.verify_conservation().imbalance.raw == 0
    assert world.official_staple_service.total_trips > 0
    assert world.official_staple_service.total_units_moved_raw > 0

    for oid in off_ids:
        off_fleets = [
            f for f in world.fleet_registry.list_fleets() if f.owner_account.entity_id == oid
        ]
        assert len(off_fleets) == 1
        assert len(off_fleets[0].ships) == 1
        assert off_fleets[0].ships[0].ship_type.ship_type_id == "shachuan"
        if world.polity_governance is not None and world.polity_governance.enabled:
            for cid in world.list_city_ids():
                assert world.polity_governance.port_contribution_raw(built.trader_accounts[oid], cid) == 0


@pytest.mark.parametrize(
    ("preset_id", "expected_cash", "expected_ship"),
    [
        ("humble", Fraction(20000, 1), "niaochuan"),
        ("steady", Fraction(50000, 1), "fuchuan"),
        ("wealthy", Fraction(100000, 1), "shachuan"),
    ],
)
def test_rival_starting_presets_apply_cash_and_ship(
    preset_id: str, expected_cash: Fraction, expected_ship: str
) -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(
        bundle,
        seed_override=42,
        rival_count=6,
        rival_starting_preset_id=preset_id,
        rival_aggression="cutthroat",
    )
    world = built.world
    rids = world.rival_fleet_evolver.active_rival_ids
    assert len(rids) == 6
    for rid in rids:
        assert world.ledger.balance_of(built.trader_accounts[rid]).to_fraction() == expected_cash
        fls = [
            f for f in world.fleet_registry.list_fleets() if f.owner_account.entity_id == rid
        ]
        assert len(fls) == 1
        assert fls[0].ships[0].ship_type.ship_type_id == expected_ship
    assert world.rival_fleet_evolver.aggression_id == "cutthroat"


def test_escort_candidate_enforces_non_slowing_and_value_risk_rules() -> None:
    # 慢於主力商船的護航艦一律拒絶
    assert not score_escort_candidate(
        main_cargo_speed=Fraction(12, 1),
        escort_speed=Fraction(10, 1),
        escort_deterrence=Fraction(30, 1),
        escort_role=ShipRole.TRADE,
        polity_tier=3,
        min_polity_tier=2,
        is_high_value_route=True,
    )
    # 純戰艦要求商引二階以上＋高貨值航線
    assert not score_escort_candidate(
        main_cargo_speed=Fraction(10, 1),
        escort_speed=Fraction(12, 1),
        escort_deterrence=Fraction(50, 1),
        escort_role=ShipRole.WARSHIP,
        polity_tier=1,
        min_polity_tier=2,
        is_high_value_route=True,
    )
    assert not score_escort_candidate(
        main_cargo_speed=Fraction(10, 1),
        escort_speed=Fraction(12, 1),
        escort_deterrence=Fraction(50, 1),
        escort_role=ShipRole.WARSHIP,
        polity_tier=2,
        min_polity_tier=2,
        is_high_value_route=False,
    )
    assert score_escort_candidate(
        main_cargo_speed=Fraction(10, 1),
        escort_speed=Fraction(12, 1),
        escort_deterrence=Fraction(50, 1),
        escort_role=ShipRole.WARSHIP,
        polity_tier=2,
        min_polity_tier=2,
        is_high_value_route=True,
    )
    # 武裝商船不拖速即可護航
    assert score_escort_candidate(
        main_cargo_speed=Fraction(10, 1),
        escort_speed=Fraction(11, 1),
        escort_deterrence=Fraction(20, 1),
        escort_role=ShipRole.TRADE,
        polity_tier=1,
        min_polity_tier=2,
        is_high_value_route=False,
    )


def test_official_staple_g26b_water_levels_and_idle_turnaround() -> None:
    """驗證 G36B 官督漕船高低水位分層：
    1) 兩港皆 >= 9 天樞紐備糧線且 >= 6 天一般救急線時不搶運、不空跑；
    2) 對岸出現 < 6 天急缺且本港有貨時才出航救急；
    3) 目的港米 < 6 天時即使無商業正毛利亦無條件急診馳援。
    """
    from silver_sim.fixed_point import Quantity

    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(
        bundle,
        seed_override=42,
        rival_count=4,
        rival_starting_preset_id="humble",
        rival_aggression="standard",
    )
    world = built.world
    svc = world.official_staple_service
    assert svc is not None
    assert svc.config.emergency_stock_days == Fraction(9, 1)
    assert svc.config.emergency_target_stock_days == Fraction(15, 1)
    assert svc.config.origin_min_reserve_days == Fraction(8, 1)
    assert svc.config.idle_recheck_ticks == 6

    fl = world.fleet_registry.get_fleet("official_staple_09_fleet")
    assert fl.current_port_id == "hoian"
    assert svc.route_ports_of("official_staple_09") == ("hoian", "manila")

    hoian = world.get_city("hoian")
    manila = world.get_city("manila")
    q_scale = world.config.qty_scale

    # 兩港全部 18 種啟用物資皆處於 15 天平穩水位：不搶運且留港待命不空跑
    for city in (hoian, manila):
        for gid in svc.config.allowed_goods:
            if gid in city.tracked_goods:
                ref = city.market.pricing_reference_rate.consumption_of(gid)
                cur = city.city_warehouse.quantity_of(gid)
                target = Quantity.from_fraction_floor(ref * Fraction(15, 1), q_scale)
                if cur.raw < target.raw:
                    city.city_warehouse.deposit(
                        gid,
                        Quantity(target.raw - cur.raw, q_scale),
                        Fraction(10, 1),
                    )
                elif cur.raw > target.raw:
                    city.city_warehouse.withdraw(
                        gid,
                        Quantity(cur.raw - target.raw, q_scale),
                    )
    picks_normal, is_em_normal = svc._plan_loads(world, "hoian", "manila", fl)
    assert not is_em_normal
    assert picks_normal == []

    # 雙向皆無需求時：即使過了 idle_recheck_ticks (6) 亦留港待命，絕不空跑
    tick0 = 20
    fl.set_dock_timing_state(arrived_tick=0, repair_complete_tick=0, min_depart_tick_floor=0)  # 確保已過 port_min_stay_ticks
    assert svc.handle_docked_fleet(world, fl, "hoian", tick0) is True
    assert fl.voyage is None
    assert svc.handle_docked_fleet(world, fl, "hoian", tick0 + 6) is True
    assert fl.voyage is None

    # 製造馬尼拉米嚴重斷糧（< 6 天），驗證急診馳援立即啟動
    manila_rice = manila.city_warehouse.quantity_of("rice")
    manila_ref = manila.market.pricing_reference_rate.consumption_of("rice")
    keep_rice = Quantity.from_fraction_floor(manila_ref * Fraction(2, 1), q_scale)
    if manila_rice.raw > keep_rice.raw:
        manila.city_warehouse.withdraw(
            "rice", Quantity(raw=manila_rice.raw - keep_rice.raw, scale=q_scale)
        )
    picks_em, is_em = svc._plan_loads(world, "hoian", "manila", fl)
    assert is_em is True
    assert any(gid == "rice" and qty > 0 for gid, qty in picks_em)
    assert svc.handle_docked_fleet(world, fl, "hoian", tick0 + 12) is True
    assert fl.voyage is not None
    assert fl.voyage.route.destination_port_id == "manila"


def test_rival_evolver_g26b_config_and_two_order_track_a_priority() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(
        bundle,
        seed_override=42,
        rival_count=4,
        rival_starting_preset_id="humble",
        rival_aggression="standard",
    )
    world = built.world
    ev = world.rival_fleet_evolver
    assert ev is not None
    assert ev.config.add_ship_min_load_ratio == Fraction(68, 100)
    assert ev.config.new_fleet_min_retained_surplus == Fraction(18000, 1)
    assert ev.config.priority_expand_fleet_max_ships == 4
    assert ev.config.max_orders_per_review == 2
    assert world.shipbuilding_manager.config.max_concurrent_orders_per_trader == 2

    # 使用 steady/wealthy 實盤家底驗證優先軌道 A 加船且每期最多可下 2 單（1A + 1B）
    built_w = build_world_from_data(
        bundle,
        seed_override=42,
        rival_count=4,
        rival_starting_preset_id="wealthy",
        rival_aggression="standard",
        rival_difficulty_preset="cutthroat",
    )
    world_w = built_w.world
    ev_w = world_w.rival_fleet_evolver
    tid = ev_w.active_rival_ids[0]
    acct = built_w.trader_accounts[tid]
    fl = next(f for f in world_w.fleet_registry.list_fleets() if f.owner_account == acct)
    # G38 W1A + G39-W1A：首輪確定性緩衝錯峰審查＋單商號同時在建上限 1 艘＋Track B 優先開新隊
    from silver_sim.rival_fleet_evolver import compute_deterministic_initial_review_day
    r_min, r_max = ev_w.get_initial_fleet_review_day_range()
    stagger_day = compute_deterministic_initial_review_day(world_w.world_seed, tid, r_min, r_max)
    assert 25 <= stagger_day <= 35
    ev_w.on_day_end(world_w, day_index=stagger_day, tick_idx=stagger_day * 24)
    assert ev_w.config.max_concurrent_shipbuilding_orders_per_rival == 1
    assert ev_w.telemetry["track_a_orders"] + ev_w.telemetry["track_b_orders"] == 1
    assert ev_w.telemetry["track_b_orders"] == 1

