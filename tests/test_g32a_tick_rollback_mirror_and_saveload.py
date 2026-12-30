"""G32A Phase 1 單元測試：tick 原子回滾、單隊故障隔離、宿敵 100% 鏡像開局、港口歇腳與存檔相容。"""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path
from unittest.mock import patch

import pytest

from silver_sim.fixed_point import Money, MoneyRounding
from silver_sim.ledger import AccountId, AccountType
from silver_sim.world_data import (
    build_world_from_data,
    load_world_data,
    resolve_rival_3d_profile,
    validate_world_data,
)

REPO_ROOT = Path(__file__).resolve().parents[1]
DATA_DIR = REPO_ROOT / "data"


class _DummyDwellDirector:
    """最小假總管，提供 get_port_dwell_range() 與 snapshot/restore_state()。"""

    def __init__(self, min_ticks: int = 4, max_ticks: int = 8) -> None:
        self._min_ticks = min_ticks
        self._max_ticks = max_ticks
        self.profile_tag = "standard"

    def get_port_dwell_range(self) -> tuple[int, int]:
        return (self._min_ticks, self._max_ticks)

    def snapshot_state(self) -> dict:
        return {"profile_tag": self.profile_tag}

    def restore_state(self, state: dict) -> None:
        if "profile_tag" in state:
            self.profile_tag = str(state["profile_tag"])


class _ExplodingShipbuilding:
    enabled = True

    def has_pending_orders(self) -> bool:
        return True

    def activate_pending_orders(self, world, current_day: int, current_tick: int) -> None:
        raise RuntimeError("injected step0 failure")


class _ExplodingTraderAI:
    def __init__(self, target_fleet_id: str) -> None:
        self._target = target_fleet_id
        self.called_fleets: list[str] = []

    def handle_docked_trader_fleet(self, world, fl, port_id: str, tick_idx: int) -> None:
        self.called_fleets.append(fl.fleet_id)
        if fl.fleet_id == self._target:
            raise ValueError("injected fleet dispatch edge error")


def test_g32a_config_fields_parsed_and_valid() -> None:
    bundle = load_world_data(DATA_DIR)
    issues = validate_world_data(bundle)
    assert issues == ()

    ce = bundle.rules.city_expansion
    assert ce.excess_market_direct_buy_enabled is True
    assert ce.excess_market_direct_buy_max_base_ratio == Fraction(1, 1)
    assert ce.band4_glut_throttle_enabled is True
    assert ce.band4_glut_throttle_trigger_stock_days == 60
    assert ce.band4_glut_throttle_recover_stock_days == 35
    assert ce.band4_glut_throttle_zero_consume_daily_output_mult == 60
    assert ce.band4_glut_throttle_output_rate_bps == 5000
    assert "rice" in ce.band4_glut_exempt_goods
    assert "timber" in ce.band4_glut_exempt_goods
    assert "tung_oil" in ce.band4_glut_exempt_goods

    assert bundle.rules.trader_shipbuilding_ordnance_urgent_priority_mult == Fraction(2, 1)
    assert bundle.rules.trader_band4_glut_export_priority_mult == Fraction(1, 1)  # G33 宿敵純營利解鏈
    assert bundle.rules.warehouse_keeper_default_max_stock_cap == 200
    assert bundle.rules.steward_normal_message_auto_archive_days == 15

    # 三維度預設與自訂混搭解析
    diff, tf, ind, pol, merged = resolve_rival_3d_profile(
        bundle.rules.rival_tycoon_raw,
        rival_difficulty_preset="relaxed",
    )
    assert (diff, tf, ind, pol) == ("relaxed", "relaxed", "maritime_only", "benevolent")
    assert merged["port_dwell_min_ticks"] == 72
    assert merged["port_dwell_max_ticks"] == 84
    assert merged["industrial_expansion_enabled"] is False

    cdiff, ctf, cind, cpol, cmerged = resolve_rival_3d_profile(
        bundle.rules.rival_tycoon_raw,
        rival_difficulty_preset="standard",
        rival_trade_fleet_profile="cutthroat",
        rival_industry_profile="maritime_only",
        rival_politics_profile="ruthless",
    )
    assert (cdiff, ctf, cind, cpol) == ("custom", "cutthroat", "maritime_only", "ruthless")
    assert cmerged["port_dwell_min_ticks"] == 8
    assert cmerged["port_dwell_max_ticks"] == 14
    assert cmerged["ai_governor_anti_rival_defense_enabled"] is True


def test_advance_tick_atomic_rollback_on_step0_failure() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, rival_count=4, seed_override=1234)
    world = built.world
    prev_tick = world.current_tick
    prev_ctx_tick = world._world_ctx["current_tick"]

    orig_sb = world._shipbuilding_manager
    world._shipbuilding_manager = _ExplodingShipbuilding()
    try:
        with pytest.raises(RuntimeError, match="injected step0 failure"):
            world.advance_tick()
    finally:
        world._shipbuilding_manager = orig_sb

    assert world.current_tick == prev_tick
    assert world._world_ctx["current_tick"] == prev_ctx_tick
    assert world.current_day == 0


def test_advance_tick_isolates_single_fleet_error_and_completes_day() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, rival_count=4, seed_override=42)
    world = built.world
    official_ids = world.official_staple_trader_ids
    non_official = [
        fl for fl in world.fleet_registry.list_fleets()
        if fl.owner_account.entity_id not in official_ids
    ]
    assert len(non_official) >= 2
    target_fid = non_official[0].fleet_id
    other_fid = non_official[1].fleet_id

    exploding = _ExplodingTraderAI(target_fid)
    world._trader_ai_handler = exploding

    # 推進整日 24 tick，不應凍結日結算，且其他船隊正常運作
    rep = world.advance_day()
    assert rep.day_index == 1
    assert world.current_day == 1
    assert world.current_tick == 24
    assert other_fid in exploding.called_fleets
    assert any(target_fid in w for w in world.last_tick_warnings)
    assert world.ledger.verify_conservation().imbalance.raw == 0


@pytest.mark.parametrize("rival_count", [4, 6, 8, 12])
def test_mirror_player_start_matches_rivals_and_preserves_official_staples(rival_count: int) -> None:
    bundle = load_world_data(DATA_DIR)
    # 基準組（不鏡像）紀錄 13 艘官漕米糧船隊的起始銀兩與船型
    base = build_world_from_data(bundle, rival_count=rival_count, seed_override=77)
    base_official_ids = base.world.official_staple_trader_ids
    assert len(base_official_ids) == 21  # G33 21 線雙環官船
    base_official_cash = {
        tid: base.ledger.balance_of(AccountId(AccountType.TRADER, tid)).raw
        for tid in base_official_ids
    }
    base_official_ships = {
        fl.fleet_id: tuple(sh.ship_type.ship_type_id for sh in fl.ships)
        for fl in base.world.fleet_registry.list_fleets()
        if fl.owner_account.entity_id in base_official_ids
    }

    target_silver = Fraction(77500, 1)
    target_silver_raw = Money.from_fraction(
        target_silver, bundle.rules.money_scale, rounding=MoneyRounding.CITY_PAYS
    ).raw
    target_ship_type = "fuchuan"

    mirrored = build_world_from_data(
        bundle,
        rival_count=rival_count,
        mirror_player_start=True,
        player_starting_silver=target_silver,
        player_starting_ship_type_id=target_ship_type,
        rival_difficulty_preset="relaxed",
        seed_override=77,
    )
    assert mirrored.mirror_player_start is True
    assert mirrored.rival_difficulty_preset == "relaxed"
    assert mirrored.rival_trade_fleet_profile == "relaxed"
    assert mirrored.rival_industry_profile == "maritime_only"
    assert mirrored.rival_politics_profile == "benevolent"

    official_ids = mirrored.world.official_staple_trader_ids
    assert official_ids == base_official_ids

    rival_ids = [tid for tid in mirrored.trader_accounts if tid not in official_ids]
    assert len(rival_ids) == rival_count

    for tid in rival_ids:
        bal = mirrored.ledger.balance_of(AccountId(AccountType.TRADER, tid)).raw
        assert bal == target_silver_raw, f"{tid} silver {bal} != {target_silver_raw}"

    for fl in mirrored.world.fleet_registry.list_fleets():
        if fl.owner_account.entity_id in official_ids:
            assert tuple(sh.ship_type.ship_type_id for sh in fl.ships) == base_official_ships[fl.fleet_id]
        else:
            for sh in fl.ships:
                assert sh.ship_type.ship_type_id == target_ship_type

    for tid in official_ids:
        bal = mirrored.ledger.balance_of(AccountId(AccountType.TRADER, tid)).raw
        assert bal == base_official_cash[tid]


def test_legacy_rival_preset_override_still_works() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(
        bundle,
        rival_count=6,
        rival_starting_preset_id="wealthy",
        rival_aggression="cutthroat",
        mirror_player_start=False,
        seed_override=99,
    )
    official_ids = built.world.official_staple_trader_ids
    rival_ids = [tid for tid in built.trader_accounts if tid not in official_ids]
    assert len(rival_ids) == 6
    expected_wealthy_raw = Money.from_fraction(
        Fraction(100000, 1), bundle.rules.money_scale, rounding=MoneyRounding.CITY_PAYS
    ).raw
    for tid in rival_ids:
        assert built.ledger.balance_of(AccountId(AccountType.TRADER, tid)).raw == expected_wealthy_raw
    for fl in built.world.fleet_registry.list_fleets():
        if fl.owner_account.entity_id not in official_ids:
            for sh in fl.ships:
                assert sh.ship_type.ship_type_id == "shachuan"


def test_port_dwell_wiring_skips_trader_ai_and_resumes_cleanly() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, rival_count=4, seed_override=55)
    world = built.world
    official_ids = world.official_staple_trader_ids
    target_fl = next(
        fl for fl in world.fleet_registry.list_fleets()
        if fl.owner_account.entity_id not in official_ids
    )
    dummy_dir = _DummyDwellDirector(min_ticks=3, max_ticks=3)
    world.set_rival_tycoon_director(dummy_dir)

    seen_calls: list[tuple[str, int]] = []

    class _SpyTraderAI:
        def handle_docked_trader_fleet(self, w, fl, port_id: str, tick_idx: int) -> None:
            seen_calls.append((fl.fleet_id, tick_idx))

    world._trader_ai_handler = _SpyTraderAI()

    # 模擬抵港 tick = 5 時觸發確定性歇腳（即使 A1 尚未寫入模組函式亦透過 patch 測試完整接線）
    from silver_sim import rival_tycoon_director as rtd_mod

    with patch.object(
        rtd_mod,
        "compute_deterministic_dwell_ticks",
        create=True,
        return_value=3,
    ):
        world._assign_trader_arrival_dwell(target_fl, arrival_tick=5)
        assert world.get_fleet_dwell_until_tick(target_fl.fleet_id) == 8
        assert world.is_fleet_dwelling(target_fl.fleet_id, 5) is True
        assert world.is_fleet_dwelling(target_fl.fleet_id, 7) is True
        assert world.is_fleet_dwelling(target_fl.fleet_id, 8) is False

        # advance_tick() 到 tick 1..7 期間應跳過 target_fl；到達 tick 8 應自動解除並呼叫 TraderAI
        for _ in range(7):
            world.advance_tick()
        assert all(fid != target_fl.fleet_id for fid, _t in seen_calls)
        world.advance_tick()
        assert (target_fl.fleet_id, 8) in seen_calls
        assert world.get_fleet_dwell_until_tick(target_fl.fleet_id) == 0


def test_world_save_load_preserves_dwell_and_handles_old_saves() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, rival_count=4, seed_override=2026)
    world = built.world
    dummy_dir = _DummyDwellDirector(4, 8)
    dummy_dir.profile_tag = "cutthroat"
    world.set_rival_tycoon_director(dummy_dir)
    world.set_fleet_dwell_until_tick("rival_alpha", 42)
    world.set_fleet_dwell_until_tick("expired_zero", 0)

    saved = world.export_save_state()
    assert saved["world_seed"] == 2026
    assert saved["fleet_dwell_until_tick"] == {"rival_alpha": 42}
    assert saved["rival_tycoon_director"] == {"profile_tag": "cutthroat"}

    # 還原至新世界實例
    built2 = build_world_from_data(bundle, rival_count=4, seed_override=1)
    dummy_dir2 = _DummyDwellDirector(4, 8)
    built2.world.set_rival_tycoon_director(dummy_dir2)
    built2.world.restore_save_state(saved)
    assert built2.world.world_seed == 2026
    assert built2.world.get_fleet_dwell_until_tick("rival_alpha") == 42
    assert dummy_dir2.profile_tag == "cutthroat"

    # 舊存檔缺少 fleet_dwell_until_tick / world_seed / rival_tycoon_director 時應安全載入
    old_save = {"current_tick": 10, "current_day": 0}
    built2.world.restore_save_state(old_save)
    assert built2.world.current_tick == 10
    assert built2.world.get_fleet_dwell_until_tick("rival_alpha") == 0


def test_real_director_profile_and_dwell_integration() -> None:
    bundle = load_world_data(DATA_DIR)
    for preset, expected_range in (
        ("relaxed", (72, 84)),
        ("standard", (58, 70)),
        ("cutthroat", (8, 14)),
    ):
        built = build_world_from_data(
            bundle,
            rival_count=4,
            rival_difficulty_preset=preset,
            seed_override=321,
        )
        assert built.rival_tycoon_director is not None
        assert built.rival_tycoon_director.get_port_dwell_range() == expected_range

    built_rel = build_world_from_data(
        bundle,
        rival_count=4,
        rival_difficulty_preset="relaxed",
        seed_override=321,
    )
    official_ids = built_rel.world.official_staple_trader_ids
    rival_fl = next(
        fl for fl in built_rel.world.fleet_registry.list_fleets()
        if fl.owner_account.entity_id not in official_ids
    )
    built_rel.world._assign_trader_arrival_dwell(rival_fl, arrival_tick=12)
    until = built_rel.world.get_fleet_dwell_until_tick(rival_fl.fleet_id)
    assert 12 + 72 <= until <= 12 + 84

    # 官漕船隊不受港口歇腳延遲影響
    official_fl = next(
        fl for fl in built_rel.world.fleet_registry.list_fleets()
        if fl.owner_account.entity_id in official_ids
    )
    built_rel.world._assign_trader_arrival_dwell(official_fl, arrival_tick=12)
    assert built_rel.world.get_fleet_dwell_until_tick(official_fl.fleet_id) == 0

