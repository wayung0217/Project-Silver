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
    frozenset(("anping", "manila")),
    frozenset(("makassar", "brunei")),
    frozenset(("makassar", "batavia")),
    frozenset(("melaka", "aceh")),
    frozenset(("ayutthaya", "melaka")),
}


def test_world_map_three_tier_roster_and_13_point_to_point_routes() -> None:
    bundle = load_world_data(DATA_DIR)
    officials = [t for t in bundle.world_map.traders if t.actor_tier == "official_staple"]
    rivals = [t for t in bundle.world_map.traders if t.actor_tier == "rival_tycoon"]

    assert len(officials) == 13
    assert len(rivals) == 12
    assert len(bundle.world_map.traders) == 25

    routes = set()
    for off in officials:
        assert off.initial_cash == Fraction(30000, 1)
        assert len(off.fleets) == 1
        fl = off.fleets[0]
        assert len(fl.ships) == 1
        assert fl.ships[0].ship_type_id == "shachuan"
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
    assert len(off_ids) == 13
    assert len(world.rival_fleet_evolver.active_rival_ids) == 4
    assert len(built.trader_accounts) == 13 + 4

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
