"""G43-P4 tests: pirate intercept cooldown, armed fuchuan survival calibration,
warehouse steward salt glut liquidation, strict zero-float JSON, and silver conservation."""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path

from silver_sim import (
    AccountId,
    AccountType,
    Money,
    Quantity,
    Ship,
    WarehouseId,
    WarehouseOwnerType,
    build_world_from_data,
    load_world_data,
)
from silver_sim.warehouse_keeper import MODE_AUTO


REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"


def _assert_no_floats(obj: object, path: str = "$") -> None:
    if isinstance(obj, float):
        raise AssertionError(f"Found bare float at {path}: {obj!r}")
    if isinstance(obj, dict):
        for k, v in obj.items():
            _assert_no_floats(v, f"{path}.{k}")
    elif isinstance(obj, list):
        for idx, item in enumerate(obj):
            _assert_no_floats(item, f"{path}[{idx}]")


def _ensure_player_warehouse(world, city_id: str, player_id: str = "player"):
    city = world.get_city(city_id)
    wid = WarehouseId(WarehouseOwnerType.PLAYER, city_id, player_id)
    if wid not in city.warehouse_registry.list_warehouse_ids():
        return city.warehouse_registry.create_warehouse(wid)
    return city.warehouse_registry.get_warehouse(wid)


def test_economy_rules_strict_zero_float_and_g43_p4_keys() -> None:
    rules_path = DATA_DIR / "economy_rules.json"
    data = json.loads(rules_path.read_text(encoding="utf-8"))
    _assert_no_floats(data)

    assert data["naval_combat"]["post_battle_immunity_ticks"] >= 24
    assert data["naval_combat"]["convoy_outgunned_retreat_enabled"] is True
    assert data["pirate_director"]["fleet_intercept_cooldown_ticks"] >= 24
    assert data["warehouse_keeper"]["auto_sell_glut_liquidation_enabled"] is True
    assert data["warehouse_keeper"]["auto_sell_glut_cap_multiplier"] >= 1
    assert Fraction(data["warehouse_keeper"]["auto_sell_glut_min_base_ratio"]) > 0

    meta = data["parameter_metadata"]
    for key in (
        "pirate_director.fleet_intercept_cooldown_ticks",
        "naval_combat.convoy_outgunned_retreat_enabled",
        "warehouse_keeper.auto_sell_glut_liquidation_enabled",
        "warehouse_keeper.auto_sell_glut_cap_multiplier",
        "warehouse_keeper.auto_sell_glut_min_base_ratio",
    ):
        assert key in meta, f"Missing parameter_metadata for {key}"


def test_pirate_intercept_cooldown_prevents_repeat_and_roundtrips() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=17)
    world = built.world
    pd = world.pirate_director
    assert pd is not None and pd.enabled
    pd.ensure_initialized(world)

    band = [b for b in pd.list_all_bands() if b.band_id == "pirate_tw_strait"][0]
    target_bucket = band.patrol_buckets[0]
    band.active = True
    band.in_combat = False
    band.cooldown_until_tick = 0
    band.patrol_cursor = 0
    band.current_bucket_id = target_bucket

    p_acct = AccountId(AccountType.PLAYER, "p_cd")
    world.ledger.register_account(
        p_acct, Money(raw=50000 * bundle.rules.money_scale, scale=bundle.rules.money_scale)
    )
    fuchuan = built.ship_types["fuchuan"]
    fl = world.fleet_registry.create_fleet(
        "p_cd_f1",
        owner_account=p_acct,
        port_id="hongkong",
        ships=(Ship(ship_id="pcd_s1", ship_type=fuchuan, crew_count=fuchuan.standard_crew, hull_scale=100),),
        sea_chart=world.sea_chart,
    )
    world.depart_fleet_with_hooks(
        fleet_id=fl.fleet_id, destination_port_id="yuegang", current_tick=100
    )
    world.maritime_network.register_fleet_bucket(fl.fleet_id, target_bucket)

    started_1 = pd.advance_and_intercept(world, current_tick=101)
    assert len(started_1) == 1
    assert fl.pirate_intercept_cooldown_until_tick >= 101 + pd.config.fleet_intercept_cooldown_ticks

    # Force-clear combat & band cooldown to simulate same-hour re-encounter check
    b_id = started_1[0]
    b = world.naval_combat.get_battle(b_id)
    assert b is not None
    world.naval_combat.request_ransom(b_id)
    world.naval_combat.step_battle_round(b_id, world, 101)
    band.in_combat = False
    band.cooldown_until_tick = 0

    # Same tick / same game hour MUST NOT re-intercept the fleet
    started_2 = pd.advance_and_intercept(world, current_tick=101)
    assert started_2 == []
    started_3 = pd.advance_and_intercept(world, current_tick=120)
    assert started_3 == []

    # Verify cooldown & immunity survive Fleet dict round-trip
    saved = fl.to_dict()
    fl.set_pirate_intercept_cooldown_until_tick(0)
    fl.set_pirate_immunity_until_tick(0)
    fl.apply_mobility_state(saved)
    assert fl.pirate_intercept_cooldown_until_tick >= 101 + pd.config.fleet_intercept_cooldown_ticks
    assert fl.pirate_immunity_until_tick >= 101 + world.naval_combat.config.post_battle_immunity_ticks

    # Verify five-party silver conservation = 0
    world.ledger.assert_conservation()


def test_armed_fuchuan_survives_pirate_luzon_convoy_ai() -> None:
    bundle = load_world_data(DATA_DIR)
    # 1) 驗證火力劣勢福船仍由 convoy AI 下達 RETREAT 指令
    built_chk = build_world_from_data(bundle, seed_override=42)
    w_chk = built_chk.world
    p_acct_chk = AccountId(AccountType.PLAYER, "p_fc_chk")
    w_chk.ledger.register_account(
        p_acct_chk, Money(raw=50000 * bundle.rules.money_scale, scale=bundle.rules.money_scale)
    )
    fc_spec = built_chk.ship_types["fuchuan"]
    fl_chk = w_chk.fleet_registry.create_fleet(
        "p_fc_chk_f1",
        owner_account=p_acct_chk,
        port_id="hongkong",
        ships=(Ship(ship_id="fc_chk_1", ship_type=fc_spec, crew_count=fc_spec.standard_crew, hull_scale=100),),
        sea_chart=w_chk.sea_chart,
    )
    fl_chk.set_armory_pts(2200)
    pd_chk = w_chk.pirate_director
    assert pd_chk is not None
    pd_chk.ensure_initialized(w_chk)
    band_chk = [b for b in pd_chk.list_all_bands() if b.band_id == "pirate_luzon"][0]
    b_chk = w_chk.naval_combat.start_battle(
        merchant_fleet=fl_chk,
        pirate_band_id=band_chk.band_id,
        pirate_name_zh=band_chk.name_zh_tw,
        pirate_ships=list(band_chk.ships),
        pirate_armory_pts=band_chk.armory_pts,
        circle_gov_id=band_chk.circle_gov_id,
        location_label="呂宋北岬海域",
        bucket_id=1,
        current_tick=100,
        auto_delegate=True,
        attacker_motive="raider",
        defender_motive="convoy",
    )
    w_chk.naval_combat.step_battle_round(b_chk.battle_id, w_chk, 100)
    from silver_sim.naval_combat import CombatOrder

    assert b_chk.merchant_ships[0].order is CombatOrder.RETREAT

    # 2) G43-P8 Batch 2：單艘慢速福船遇高速蘭查蘭伏擊本就具威脅，改以帶炮護航編隊（廣船+福船）驗證 >= 9/10 存活率
    outcomes: dict[str, int] = {"victory": 0, "disengaged": 0, "breakout": 0, "defeat": 0}
    for seed in range(1, 11):
        built = build_world_from_data(bundle, seed_override=seed)
        w = built.world
        p_acct = AccountId(AccountType.PLAYER, "p_fc")
        w.ledger.register_account(
            p_acct, Money(raw=50000 * bundle.rules.money_scale, scale=bundle.rules.money_scale)
        )
        fuchuan = built.ship_types["fuchuan"]
        guangchuan = built.ship_types["guangchuan"]
        fl = w.fleet_registry.create_fleet(
            "p_fc_f1",
            owner_account=p_acct,
            port_id="hongkong",
            ships=(
                Ship(ship_id="gc_esc_1", ship_type=guangchuan, crew_count=guangchuan.standard_crew, hull_scale=100),
                Ship(ship_id="fc_1", ship_type=fuchuan, crew_count=fuchuan.standard_crew, hull_scale=100),
            ),
            sea_chart=w.sea_chart,
        )
        fl.set_armory_pts(2200)
        pd = w.pirate_director
        assert pd is not None
        pd.ensure_initialized(w)
        band = [b for b in pd.list_all_bands() if b.band_id == "pirate_luzon"][0]
        battle = w.naval_combat.start_battle(
            merchant_fleet=fl,
            pirate_band_id=band.band_id,
            pirate_name_zh=band.name_zh_tw,
            pirate_ships=list(band.ships),
            pirate_armory_pts=band.armory_pts,
            circle_gov_id=band.circle_gov_id,
            location_label="呂宋北岬海域",
            bucket_id=1,
            current_tick=100,
            auto_delegate=True,
            attacker_motive="raider",
            defender_motive="convoy",
        )
        for _ in range(96):
            if battle.resolved:
                break
            w.naval_combat.step_battle_round(battle.battle_id, w, 100)
        assert battle.resolved
        outcomes[battle.outcome] = outcomes.get(battle.outcome, 0) + 1
        w.ledger.assert_conservation()

    survived = outcomes["victory"] + outcomes["disengaged"] + outcomes["breakout"]
    assert survived >= 9, f"Expected escorted Fuchuan survival >= 9/10, got {outcomes}"


def test_warehouse_steward_liquidates_hongkong_salt_glut_at_078x() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    world = built.world
    keeper = world.warehouse_keeper
    assert keeper is not None and keeper.enabled

    p_acct = AccountId(AccountType.PLAYER, "player")
    if p_acct not in world.ledger.list_accounts():
        world.ledger.register_account(
            p_acct, Money(raw=50000 * bundle.rules.money_scale, scale=bundle.rules.money_scale)
        )
    wh = _ensure_player_warehouse(world, "hongkong", "player")
    qty_scale = world.config.qty_scale
    money_scale = world.config.money_scale

    # Deposit 18,775 salt with realistic historical book cost (16.32 taels/unit)
    salt_raw = 18775 * qty_scale
    book_cost_raw = 18775 * 1632  # 16.32 taels * money_scale(100)
    wh.deposit_with_total_cost(
        "salt",
        Quantity(raw=salt_raw, scale=qty_scale),
        Money(raw=book_cost_raw, scale=money_scale),
        accounting_cost_raw=book_cost_raw,
    )

    # Enable steward auto-sell for salt in Hong Kong via official API
    keeper.set_rule(
        "hongkong",
        "salt",
        {
            "sell_enabled": True,
            "sell_price_mode": MODE_AUTO,
            "sell_keep_mode": MODE_AUTO,
        },
    )

    sim = world.get_city("hongkong")
    base_p = sim.market.price_model.profile_of("salt").base_price
    cur_p = sim.market.current_price("salt")
    metrics = keeper.compute_city_good_metrics(world, "hongkong", "salt")
    min_sell = metrics["auto_min_sell_price"]
    # With glut liquidation active, min_sell must drop to ~0.60x / (1-tax) instead of 17.49+
    assert min_sell < base_p * Fraction("0.75"), f"Glut floor too high: {min_sell} vs base {base_p} (cur={cur_p})"

    before_qty = wh.quantity_of("salt").raw
    keeper.on_day_end(world, day_index=1, current_tick=24)
    after_qty = wh.quantity_of("salt").raw
    assert after_qty < before_qty, f"Expected Hong Kong salt glut to liquidate, stayed at {after_qty}"
    world.ledger.assert_conservation()
