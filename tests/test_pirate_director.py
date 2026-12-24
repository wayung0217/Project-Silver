"""Stage 2 (G9B) unit tests for PirateDirector ecology, patrol buckets, deterrence, and respawn."""

from __future__ import annotations

from pathlib import Path

from silver_sim import (
    AccountId,
    AccountType,
    Money,
    Ship,
    build_world_from_data,
    load_world_data,
)


def test_pirate_bands_patrol_chokepoints_and_interior_dots_only() -> None:
    bundle = load_world_data(Path(__file__).resolve().parent.parent / "data")
    built = build_world_from_data(bundle, seed_override=42)
    world = built.world
    pd = world.pirate_director
    assert pd is not None and pd.enabled
    active = pd.list_active_bands()
    assert 4 <= len(active) <= 6
    assert len(active) == pd.config.target_active_bands

    port_ids = set(world.sea_chart.list_port_ids())
    for band in active:
        assert band.chokepoint_id not in port_ids
        assert band.current_bucket_id > 0
        assert len(band.patrol_buckets) >= 1
        # 驗證巡邏桶槽皆合法
        for b_id in band.patrol_buckets:
            assert b_id > 0


def test_pirate_deterrence_avoidance_and_respawn_cooldown() -> None:
    bundle = load_world_data(Path(__file__).resolve().parent.parent / "data")
    built = build_world_from_data(bundle, seed_override=42)
    world = built.world
    pd = world.pirate_director
    assert pd is not None
    band = pd.list_active_bands()[0]
    target_bucket = band.patrol_buckets[0]
    band.patrol_cursor = 0
    band.current_bucket_id = target_bucket

    # 建立高威懾護航艦隊（兩艘蓋倫），應觸發威懾退避而非開戰
    p_acct = AccountId(AccountType.PLAYER, "p_strong")
    world.ledger.register_account(
        p_acct, Money(raw=50000 * bundle.rules.money_scale, scale=bundle.rules.money_scale)
    )
    galleon = built.ship_types["galleon"]
    h_scale = built.hull_repair_config.hull_scale if built.hull_repair_config else 100
    fleet = world.fleet_registry.create_fleet(
        "p_strong_f1",
        owner_account=p_acct,
        port_id="hongkong",
        ships=(
            Ship(ship_id="ps_g1", ship_type=galleon, crew_count=galleon.standard_crew, hull_scale=h_scale),
            Ship(ship_id="ps_g2", ship_type=galleon, crew_count=galleon.standard_crew, hull_scale=h_scale),
        ),
        sea_chart=world.sea_chart,
    )
    # 模擬進入航行態並掛入海寇同桶槽
    world.depart_fleet_with_hooks(
        fleet_id=fleet.fleet_id, destination_port_id="yuegang", current_tick=100
    )
    world.maritime_network.register_fleet_bucket(fleet.fleet_id, target_bucket)
    started = pd.advance_and_intercept(world, current_tick=101)
    assert started == []
    assert pd.telemetry()["deterred_count"] >= 1

    # 測試剿滅冷卻與重生
    pd.on_battle_finished(band.band_id, defeated=True, current_tick=101)
    assert not band.active
    assert band.respawn_at_tick == 101 + pd.config.respawn_cooldown_ticks

    # 未到重生時間不應立即重生同一股（若有第 6 股待命模板則替補維持 target）
    pd.advance_and_intercept(world, current_tick=102)
    assert not band.active

    # 存讀檔往返（含 enabled 旗標）
    saved = pd.export_save_state()
    assert saved["enabled"] is True
    pd.restore_save_state(saved)
    assert pd.enabled is True
    assert pd.telemetry()["deterred_count"] >= 1
    saved_off = dict(saved)
    saved_off["enabled"] = False
    pd.restore_save_state(saved_off)
    assert pd.enabled is False


def test_pirate_director_passes_raider_convoy_motives() -> None:
    bundle = load_world_data(Path(__file__).resolve().parent.parent / "data")
    built = build_world_from_data(bundle, seed_override=42)
    world = built.world
    pd = world.pirate_director
    assert pd is not None
    band = pd.list_active_bands()[0]
    target_bucket = band.patrol_buckets[0]
    band.patrol_cursor = 0
    band.current_bucket_id = target_bucket

    p_acct = AccountId(AccountType.PLAYER, "p_weak")
    world.ledger.register_account(
        p_acct, Money(raw=50000 * bundle.rules.money_scale, scale=bundle.rules.money_scale)
    )
    niao = built.ship_types["niaochuan"]
    h_scale = built.hull_repair_config.hull_scale if built.hull_repair_config else 100
    fleet = world.fleet_registry.create_fleet(
        "p_weak_f1",
        owner_account=p_acct,
        port_id="hongkong",
        ships=(Ship(ship_id="pw_n1", ship_type=niao, crew_count=niao.standard_crew, hull_scale=h_scale),),
        sea_chart=world.sea_chart,
    )
    world.depart_fleet_with_hooks(
        fleet_id=fleet.fleet_id, destination_port_id="yuegang", current_tick=200
    )
    world.maritime_network.register_fleet_bucket(fleet.fleet_id, target_bucket)
    started = pd.advance_and_intercept(world, current_tick=201)
    assert len(started) == 1
    battle = world.naval_combat.get_battle(started[0])
    assert battle is not None
    assert battle.attacker_motive == "raider"
    assert battle.defender_motive == "convoy"

