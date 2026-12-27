"""L4B.2（8 種明清史實船型、吃水與淺港駁船、獨立會計損益模組）完整單元與整合測試。

覆蓋 `docs/design/economy_v13.md §11.I` 全部核對項：
1. 資料驅動與反偷懶紅線（零 JSON 浮點數、8 船屬性與兩段水手制、開局 66 艘重配、零寫死 ship_type_id）
2. 3 種戰船／海盜船自然損耗／進塢維修與 AI 絕不誤購戰船防呆
3. 淺港駁船轉運機制（總開關、+8h 與修船不重疊取 max、拆併不降冷卻、見底 PASSIVE 保底、淺船／深港豁免與疏浚升級）
4. L1 / L2 航線與顧問對駁船感知（不汙染 expected_new_profit）
5. 獨立會計損益模組 AccountingEngine（不含稅 COGS、全帳 0 誤差對帳、拆併歸檔 vs 加掛新船保留損益、6.2 B 工坊內部定價、3 日實盤 < 2 MB 檢查）
6. acceptance_scorecard.py L4B.2 擴充與舊版 JSON 顯示 N/A 向下相容
"""

from __future__ import annotations

import ast
import copy
import json
import math
import sys
from collections import Counter
from fractions import Fraction
from pathlib import Path
from typing import Any

import pytest

from silver_sim.accounting import AccountingEngine
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import (
    DraftClass,
    Fleet,
    FleetHullTooDamagedError,
    FleetRepairInProgressError,
    FleetStatus,
    PortStayNotMetError,
    Ship,
    ShipRole,
    ShipTypeSpec,
)
from silver_sim.harbor_lighterage import HarborDepth, compute_lighterage_fee
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.trader_advisor import (
    FleetProfile,
    MandateRole,
    MerchantArchetype,
    TraderAdvisorConfig,
    assign_guild_mandates,
)
from silver_sim.trader_ai import (
    CityMarketIntel,
    capture_live_city_intel,
    plan_trade_route,
)
from silver_sim.world import MultiCityWorld
from silver_sim.world_data import (
    WorldDataBundle,
    build_world_from_data,
    load_world_data,
    validate_world_data,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"

EXPECTED_SHIP_COUNT = 8
EXPECTED_INITIAL_FLEET_COUNT = 33
EXPECTED_INITIAL_SHIP_COUNT = 56
EXPECTED_INITIAL_TOTAL_CAPACITY = Fraction(11760, 1)
EXPECTED_INITIAL_TOTAL_CREW = 736
EXPECTED_TRADER_COUNT = 33
EXPECTED_PORT_COUNT = 18
EXPECTED_DEEP_PORT_IDS = frozenset(
    {
        "aceh",
        "batavia",
        "busan",
        "dengzhou",
        "hongkong",
        "makassar",
        "manila",
        "melaka",
        "nagasaki",
        "yazhou",
    }
)
EXPECTED_SHALLOW_PORT_IDS = frozenset(
    {
        "ningbo",
        "yuegang",
        "anping",
        "sakai",
        "naha",
        "hoian",
        "ayutthaya",
        "brunei",
    }
)
EXPECTED_INITIAL_SHIP_COUNTS: dict[str, int] = {
    "shachuan": 44,
    "niaochuan": 12,
}
FORBIDDEN_HARDCODED_SHIP_IDS = frozenset(
    {
        "small_junk",
        "medium_merchant",
        "large_armed_junk",
        "niaochuan",
        "shachuan",
        "fuchuan",
        "guangchuan",
        "galleon",
        "sekibune",
        "geobukseon",
        "lancaran",
    }
)
LEGACY_FROZEN_SCRIPT_NAMES = frozenset({"run_l2_verification.py"})

PLAYER_INITIAL_CASH_WHOLE = 250000
PLAYER_LOW_CASH_WHOLE = 0
TEST_SEED = 42
SMOKE_DAYS = 3
MAX_VOYAGE_ADVANCE_TICKS = 400
MAX_ACCOUNTING_RAM_BYTES = 2 * 1024 * 1024
LIGHTERAGE_EXTRA_TICKS = 8
PORT_MIN_STAY_TICKS = 4
RED_ZONE_SAFE_REPAIR_RATIO = Fraction(1, 2)
FORCED_LOW_HULL_RATIO = Fraction(3, 20)
SHALLOW_TEST_PORT_ID = "ningbo"
DEEP_NEIGHBOR_PORT_ID = "dengzhou"
ALT_DEEP_PORT_ID = "hongkong"
EXPANSION_TEST_DAYS = 60
HIGH_EXPANSION_TRIPS = 12
SURPLUS_REWARD_WHOLE = 60000


def _load_real_bundle() -> WorldDataBundle:
    bundle = load_world_data(DATA_DIR)
    assert validate_world_data(bundle) == ()
    return bundle


def _wait_until_departable(world: MultiCityWorld, fleet: Fleet) -> None:
    while world.current_tick < fleet.earliest_departure_tick(world.config.port_min_stay_ticks):
        world.advance_tick()


def _advance_until_arrived(world: MultiCityWorld, fleet_id: str) -> int:
    for _ in range(MAX_VOYAGE_ADVANCE_TICKS):
        world.advance_tick()
        fl = world.fleet_registry.get_fleet(fleet_id)
        if fl.status is FleetStatus.DOCKED:
            return fl.arrived_tick
    raise AssertionError(f"Fleet {fleet_id!r} failed to arrive within {MAX_VOYAGE_ADVANCE_TICKS} ticks")


def _extract_ast_string_literals(py_path: Path) -> list[tuple[int, str]]:
    tree = ast.parse(py_path.read_text(encoding="utf-8"), filename=str(py_path))
    found: list[tuple[int, str]] = []
    for node in ast.walk(tree):
        if isinstance(node, ast.Constant) and isinstance(node.value, str):
            found.append((node.lineno, node.value))
    return found


def test_l4b2_data_zero_json_floats_8_ships_allocation_and_no_hardcoded_ids() -> None:
    """檢查全資料檔零浮點數、8 種史實船型、兩段水手制、8深8淺港口、66 艘重配與程式碼零寫死 ID。"""

    def _reject_float(literal: str) -> Any:
        raise AssertionError(f"JSON 禁止出現浮點數字面值: {literal!r}")

    json_paths = sorted(DATA_DIR.glob("*.json"))
    assert json_paths
    for jp in json_paths:
        json.loads(jp.read_text(encoding="utf-8"), parse_float=_reject_float)

    bundle = _load_real_bundle()
    assert len(bundle.ship_types) == EXPECTED_SHIP_COUNT
    assert bundle.rules.trader_fleet_expansion is not None
    assert bundle.rules.trader_fleet_expansion.ship_purchase_cost_by_type == {}

    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    specs = built.ship_types
    assert len(specs) == EXPECTED_SHIP_COUNT

    for st_id, spec in specs.items():
        assert spec.reference_price > 0
        assert spec.standard_crew == spec.min_crew
        assert spec.max_crew > spec.min_crew
        assert spec.max_hull > 0
        if spec.ship_role in (ShipRole.TRADE, ShipRole.ARMED_TRADE) and spec.buildable:
            assert spec.is_ai_trade_ship
        else:
            assert not spec.is_ai_trade_ship, f"Non-trade ship {st_id!r} must not be AI-eligible"

    expected_attrs = {
        "niaochuan": (ShipRole.TRADE, DraftClass.SHALLOW, True, False, 0),
        "shachuan": (ShipRole.TRADE, DraftClass.SHALLOW, True, False, 0),
        "fuchuan": (ShipRole.TRADE, DraftClass.DEEP, True, False, 6),
        "guangchuan": (ShipRole.ARMED_TRADE, DraftClass.DEEP, True, False, 12),
        "galleon": (ShipRole.ARMED_TRADE, DraftClass.DEEP, True, False, 24),
        "sekibune": (ShipRole.WARSHIP, DraftClass.SHALLOW, True, True, 4),
        "geobukseon": (ShipRole.WARSHIP, DraftClass.DEEP, True, False, 18),
        "lancaran": (ShipRole.PIRATE_EXCLUSIVE, DraftClass.SHALLOW, False, True, 8),
    }
    assert set(specs.keys()) == set(expected_attrs.keys())
    for sid, (role, draft, buildable, capturable, cannons) in expected_attrs.items():
        sp = specs[sid]
        assert sp.ship_role is role
        assert sp.draft_class is draft
        assert sp.buildable is buildable
        assert sp.capturable is capturable
        assert sp.cannons == cannons

    # 16 港 8 深 8 淺檢查
    hlm = built.harbor_lighterage_manager
    assert hlm is not None
    assert len(bundle.world_map.cities) == EXPECTED_PORT_COUNT
    deep_ports = {
        c.city_id for c in bundle.world_map.cities if c.harbor_depth is HarborDepth.DEEP
    }
    shallow_ports = {
        c.city_id for c in bundle.world_map.cities if c.harbor_depth is HarborDepth.SHALLOW
    }
    assert deep_ports == EXPECTED_DEEP_PORT_IDS
    assert shallow_ports == EXPECTED_SHALLOW_PORT_IDS
    assert hlm.shallow_port_ids == EXPECTED_SHALLOW_PORT_IDS

    # 開局 22 商、66 艘貿易船重配、12,040 總倉容與 992 總水手
    assert len(bundle.world_map.traders) == EXPECTED_TRADER_COUNT
    ship_counter: Counter[str] = Counter()
    total_cap = Fraction(0)
    total_crew = 0
    for tr in bundle.world_map.traders:
        for fl in tr.fleets:
            for sh in fl.ships:
                ship_counter[sh.ship_type_id] += 1
                sp = specs[sh.ship_type_id]
                total_cap += sp.cargo_capacity
                total_crew += sp.min_crew
                assert sp.is_ai_trade_ship
    assert sum(len(tr.fleets) for tr in bundle.world_map.traders) == EXPECTED_INITIAL_FLEET_COUNT
    assert sum(ship_counter.values()) == EXPECTED_INITIAL_SHIP_COUNT
    assert dict(ship_counter) == EXPECTED_INITIAL_SHIP_COUNTS
    assert total_cap == EXPECTED_INITIAL_TOTAL_CAPACITY
    assert total_crew == EXPECTED_INITIAL_TOTAL_CREW

    # 嚴守反硬編碼紅線：src/ 全部檔案與 L3+/L4 腳本不得寫死任何船型 ID 字面值
    checked_files: list[Path] = sorted((REPO_ROOT / "src" / "silver_sim").glob("*.py"))
    checked_files.extend(
        p
        for p in sorted((REPO_ROOT / "scripts").glob("*.py"))
        if p.name not in LEGACY_FROZEN_SCRIPT_NAMES and not p.name.startswith("godot_golden_")
    )
    violations: list[str] = []
    for py_path in checked_files:
        for lineno, literal in _extract_ast_string_literals(py_path):
            if literal in FORBIDDEN_HARDCODED_SHIP_IDS:
                violations.append(f"{py_path.relative_to(REPO_ROOT)}:{lineno}: {literal!r}")
    assert violations == [], f"偵測到硬編碼 ship_type_id: {violations}"


def test_l4b2_warships_pirate_ship_wear_repair_and_ai_purchase_guard() -> None:
    """驗證 3 種戰船／海盜船皆可正常航行磨耗與進塢維修，且 AI 擴編絕不誤買戰船或不可建造海盜船。"""
    bundle = _load_real_bundle()
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    world = built.world
    world.set_trader_ai_handler(None)

    player = AccountId(AccountType.PLAYER, "naval_commander")
    world.ledger.register_account(
        player, Money.from_whole(PLAYER_INITIAL_CASH_WHOLE, world.config.money_scale)
    )
    non_trade_specs = [
        sp for sp in built.ship_types.values() if not sp.is_ai_trade_ship
    ]
    assert len(non_trade_specs) == 3

    created_fleets: list[tuple[Fleet, ShipTypeSpec]] = []
    for idx, sp in enumerate(non_trade_specs):
        fl = world.fleet_registry.create_fleet(
            f"player_naval_{idx}",
            owner_account=player,
            port_id=DEEP_NEIGHBOR_PORT_ID,
            ships=(Ship(f"naval_ship_{idx}", sp),),
            sea_chart=world.sea_chart,
            arrived_tick=0,
        )
        created_fleets.append((fl, sp))

    assert built.accounting_engine is not None
    built.accounting_engine.capture_initial_baselines(world)

    hrm = world.hull_repair_manager
    assert hrm is not None

    for fl, sp in created_fleets:
        _wait_until_departable(world, fl)
        start_hull_raw = fl.ships[0].effective_hull_raw
        world.player_depart_fleet(fleet_id=fl.fleet_id, destination_port_id=ALT_DEEP_PORT_ID)
        _advance_until_arrived(world, fl.fleet_id)
        worn_hull_raw = fl.ships[0].effective_hull_raw
        assert worn_hull_raw < start_hull_raw, f"{sp.ship_type_id} did not incur hull wear"

        # 強迫降至紅線以下驗證禁航攔截與依 reference_price 計價之船塢維修
        red_raw = int(
            (Fraction(fl.ships[0].max_hull_raw, 1) * FORCED_LOW_HULL_RATIO).numerator
        )
        fl.update_ships_hull({fl.ships[0].ship_id: max(1, red_raw)})
        _wait_until_departable(world, fl)
        with pytest.raises(FleetHullTooDamagedError):
            world.player_depart_fleet(
                fleet_id=fl.fleet_id, destination_port_id=DEEP_NEIGHBOR_PORT_ID
            )

        dock_before = sum(world.ledger.balance_of(a).raw for a in built.dockyard_accounts.values())
        quote = world.quote_fleet_repair(
            fleet_id=fl.fleet_id, target_ratio=RED_ZONE_SAFE_REPAIR_RATIO
        )
        assert quote.total_cost.raw > 0
        receipt = world.player_repair_fleet(
            fleet_id=fl.fleet_id, target_ratio=RED_ZONE_SAFE_REPAIR_RATIO
        )
        assert receipt.quoted_total_cost.raw == quote.total_cost.raw
        dock_after = sum(world.ledger.balance_of(a).raw for a in built.dockyard_accounts.values())
        assert dock_after - dock_before == receipt.net_paid_cost.raw

        if fl.is_repairing(world.current_tick):
            with pytest.raises(FleetRepairInProgressError):
                world.player_depart_fleet(
                    fleet_id=fl.fleet_id, destination_port_id=DEEP_NEIGHBOR_PORT_ID
                )
        while world.current_tick < fl.earliest_departure_tick(world.config.port_min_stay_ticks):
            world.advance_tick()
        world.player_depart_fleet(
            fleet_id=fl.fleet_id, destination_port_id=DEEP_NEIGHBOR_PORT_ID
        )
        _advance_until_arrived(world, fl.fleet_id)

    assert built.accounting_engine.verify_cash_reconciliation(world).max_abs_diff_raw == 0
    assert world.ledger.verify_conservation().imbalance.raw == 0

    # 測試 AI 擴編防呆：為 AI 商人配發戰船與海盜船隊，即使滿載與淨利達標也絕不加掛購買
    built_ai = build_world_from_data(
        bundle, shipbuilding_enabled_override=False, seed_override=TEST_SEED
    )
    ai = built_ai.trader_ai
    exp_cfg = ai.config.fleet_expansion
    assert exp_cfg is not None
    trader_acct = next(
        a
        for a in sorted(built_ai.trader_accounts.values())
        if a.entity_id not in built_ai.world.official_staple_trader_ids
    )
    eligible_trade_fleet = next(
        fl
        for fl in built_ai.world.fleet_registry.list_fleets()
        if fl.owner_account == trader_acct
        and fl.status is FleetStatus.DOCKED
        and fl.ships[0].ship_type.is_ai_trade_ship
    )

    bad_fids: list[str] = []
    for idx, sp in enumerate(non_trade_specs):
        fid = f"trader_forbidden_ship_{idx}"
        built_ai.world.fleet_registry.create_fleet(
            fid,
            owner_account=trader_acct,
            port_id=DEEP_NEIGHBOR_PORT_ID,
            ships=(Ship(f"bad_ship_{idx}", sp),),
            sea_chart=built_ai.sea_chart,
        )
        bad_fids.append(fid)

    ai._advance_recent_operating_net_by_trader(built_ai.world)
    richest_city_acct = max(
        built_ai.city_accounts.values(),
        key=lambda a: built_ai.ledger.balance_of(a).raw,
    )
    built_ai.ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.MARKET_TRADE,
            from_account=richest_city_acct,
            to_account=trader_acct,
            amount=Money.from_whole(SURPLUS_REWARD_WHOLE, built_ai.world.config.money_scale),
            nature=ExpenseNature.ACTIVE,
            memo="test_surplus_for_expansion_guard",
        ),
    )

    for fid in bad_fids + [eligible_trade_fleet.fleet_id]:
        ai._exp_window_trade_dispatches[fid] = HIGH_EXPANSION_TRIPS
        ai._exp_window_trade_load_sum[fid] = Fraction(HIGH_EXPANSION_TRIPS, 1)

    added_count = ai.review_fleet_expansions(built_ai.world, day_index=EXPANSION_TEST_DAYS)
    assert added_count == 1
    assert len(eligible_trade_fleet.ships) == 2
    for fid in bad_fids:
        bad_fl = built_ai.world.fleet_registry.get_fleet(fid)
        assert len(bad_fl.ships) == 1
        ai._pending_ship_expansion.add(fid)
        assert not ai._try_execute_pending_ship_expansion(
            world=built_ai.world, fleet=bad_fl, round_index=EXPANSION_TEST_DAYS
        )
        assert len(bad_fl.ships) == 1


def test_l4b2_harbor_lighterage_mechanics_split_merge_passive_and_dredging() -> None:
    """驗證淺港駁船總開關、深吃水時間/費用、與修船不疊加、拆併不降冷卻、見底 PASSIVE 與疏浚升級。"""
    bundle = _load_real_bundle()

    # 1. harbor_lighterage.enabled=False 時完全零費用、零額外等待
    built_off = build_world_from_data(
        bundle, harbor_lighterage_enabled_override=False, seed_override=TEST_SEED
    )
    w_off = built_off.world
    w_off.set_trader_ai_handler(None)
    p_acct = AccountId(AccountType.PLAYER, "lighterage_tester")
    w_off.ledger.register_account(
        p_acct, Money.from_whole(PLAYER_INITIAL_CASH_WHOLE, w_off.config.money_scale)
    )
    deep_spec = next(sp for sp in built_off.ship_types.values() if sp.is_deep_draft)
    shallow_spec = next(sp for sp in built_off.ship_types.values() if not sp.is_deep_draft)

    fl_off = w_off.fleet_registry.create_fleet(
        "player_off_deep",
        owner_account=p_acct,
        port_id=DEEP_NEIGHBOR_PORT_ID,
        ships=(Ship("ship_off_1", deep_spec),),
        sea_chart=w_off.sea_chart,
        arrived_tick=0,
    )
    _wait_until_departable(w_off, fl_off)
    w_off.player_depart_fleet(fleet_id=fl_off.fleet_id, destination_port_id=SHALLOW_TEST_PORT_ID)
    arr_off = _advance_until_arrived(w_off, fl_off.fleet_id)
    assert fl_off.earliest_departure_tick(PORT_MIN_STAY_TICKS) == arr_off + PORT_MIN_STAY_TICKS
    assert all(bal == 0 for bal in (w_off.ledger.balance_of(a).raw for a in built_off.lighterage_accounts.values()))
    assert not any(e.category is MoneyFlowCategory.HARBOR_LIGHTERAGE for e in w_off.ledger.entries)

    # 2. harbor_lighterage.enabled=True 完整測試
    built_on = build_world_from_data(
        bundle, harbor_lighterage_enabled_override=True, seed_override=TEST_SEED
    )
    w_on = built_on.world
    w_on.set_trader_ai_handler(None)
    poor_acct = AccountId(AccountType.PLAYER, "penniless_captain")
    w_on.ledger.register_account(
        p_acct, Money.from_whole(PLAYER_INITIAL_CASH_WHOLE, w_on.config.money_scale)
    )
    w_on.ledger.register_account(poor_acct, Money.zero(w_on.config.money_scale))
    hlm = built_on.harbor_lighterage_manager
    assert hlm is not None and hlm.enabled

    fl_deep = w_on.fleet_registry.create_fleet(
        "player_deep_two",
        owner_account=p_acct,
        port_id=DEEP_NEIGHBOR_PORT_ID,
        ships=(Ship("deep_s1", deep_spec), Ship("shallow_s2", shallow_spec)),
        sea_chart=w_on.sea_chart,
        arrived_tick=0,
    )
    fl_shallow = w_on.fleet_registry.create_fleet(
        "player_shallow_only",
        owner_account=p_acct,
        port_id=DEEP_NEIGHBOR_PORT_ID,
        ships=(Ship("shallow_only_1", shallow_spec),),
        sea_chart=w_on.sea_chart,
        arrived_tick=0,
    )
    fl_deep_merge_peer = w_on.fleet_registry.create_fleet(
        "player_merge_peer",
        owner_account=p_acct,
        port_id=SHALLOW_TEST_PORT_ID,
        ships=(Ship("peer_shallow", shallow_spec),),
        sea_chart=w_on.sea_chart,
        arrived_tick=0,
    )
    fl_poor = w_on.fleet_registry.create_fleet(
        "player_poor_deep",
        owner_account=poor_acct,
        port_id=DEEP_NEIGHBOR_PORT_ID,
        ships=(Ship("poor_deep_1", deep_spec),),
        sea_chart=w_on.sea_chart,
        arrived_tick=0,
    )
    fl_post_dredge = w_on.fleet_registry.create_fleet(
        "player_post_dredge",
        owner_account=p_acct,
        port_id=DEEP_NEIGHBOR_PORT_ID,
        ships=(Ship("dredge_deep_1", deep_spec),),
        sea_chart=w_on.sea_chart,
        arrived_tick=0,
    )
    ae_on = built_on.accounting_engine
    assert ae_on is not None
    ae_on.capture_initial_baselines(w_on)

    # 2a. 深吃水停靠淺水港：+8h 等候與獨立駁船專戶對帳
    expected_fee = compute_lighterage_fee(
        deep_spec.cargo_capacity, hlm.config, money_scale=w_on.config.money_scale
    )
    light_bal_before = sum(
        w_on.ledger.balance_of(a).raw for a in built_on.lighterage_accounts.values()
    )
    _wait_until_departable(w_on, fl_deep)
    w_on.player_depart_fleet(fleet_id=fl_deep.fleet_id, destination_port_id=SHALLOW_TEST_PORT_ID)
    arr_deep = _advance_until_arrived(w_on, fl_deep.fleet_id)
    assert (
        fl_deep.earliest_departure_tick(PORT_MIN_STAY_TICKS)
        == arr_deep + PORT_MIN_STAY_TICKS + LIGHTERAGE_EXTRA_TICKS
    )
    assert fl_deep.min_depart_tick_floor == arr_deep + PORT_MIN_STAY_TICKS + LIGHTERAGE_EXTRA_TICKS
    with pytest.raises(PortStayNotMetError):
        w_on.player_depart_fleet(fleet_id=fl_deep.fleet_id, destination_port_id=DEEP_NEIGHBOR_PORT_ID)

    light_bal_after = sum(
        w_on.ledger.balance_of(a).raw for a in built_on.lighterage_accounts.values()
    )
    assert light_bal_after - light_bal_before == expected_fee.raw
    assert hlm.telemetry.reconciliation_diff_raw(w_on.ledger) == 0

    # 2b. 拆併隊冷卻保留：將船隻拆出與合併至停泊已久的友軍船隊，皆須繼承最長 min_depart_tick_floor
    _, split_fl = w_on.player_split_fleet(
        source_fleet_id=fl_deep.fleet_id,
        new_fleet_id="player_deep_split",
        moved_ship_ids=("shallow_s2",),
    )
    assert split_fl.min_depart_tick_floor >= arr_deep + PORT_MIN_STAY_TICKS + LIGHTERAGE_EXTRA_TICKS
    with pytest.raises(PortStayNotMetError):
        w_on.player_depart_fleet(
            fleet_id=split_fl.fleet_id, destination_port_id=DEEP_NEIGHBOR_PORT_ID
        )
    merged_peer = w_on.player_merge_fleets(
        target_fleet_id=fl_deep_merge_peer.fleet_id,
        source_fleet_id=split_fl.fleet_id,
    )
    assert merged_peer.min_depart_tick_floor >= arr_deep + PORT_MIN_STAY_TICKS + LIGHTERAGE_EXTRA_TICKS

    # 2c. 修船與駁船重疊：取 max 而不累加
    fl_deep.update_ships_hull(
        {fl_deep.ships[0].ship_id: max(1, fl_deep.ships[0].max_hull_raw // 4)}
    )
    rep_rcpt = w_on.player_repair_fleet(fleet_id=fl_deep.fleet_id, target_ratio=Fraction(1, 1))
    expected_floor = max(
        arr_deep + PORT_MIN_STAY_TICKS + LIGHTERAGE_EXTRA_TICKS,
        rep_rcpt.repair_complete_tick,
    )
    assert fl_deep.earliest_departure_tick(PORT_MIN_STAY_TICKS) == expected_floor
    assert rep_rcpt.repair_complete_tick > arr_deep + PORT_MIN_STAY_TICKS + LIGHTERAGE_EXTRA_TICKS
    assert fl_deep.earliest_departure_tick(PORT_MIN_STAY_TICKS) == rep_rcpt.repair_complete_tick

    # 2d. 淺吃水船停淺水港：零駁船費、零額外等待
    _wait_until_departable(w_on, fl_shallow)
    w_on.player_depart_fleet(fleet_id=fl_shallow.fleet_id, destination_port_id=SHALLOW_TEST_PORT_ID)
    arr_sh = _advance_until_arrived(w_on, fl_shallow.fleet_id)
    assert fl_shallow.earliest_departure_tick(PORT_MIN_STAY_TICKS) == arr_sh + PORT_MIN_STAY_TICKS
    assert (
        sum(w_on.ledger.balance_of(a).raw for a in built_on.lighterage_accounts.values())
        == light_bal_after
    )

    # 2e. 低現金 PASSIVE 被動扣款保底防死鎖＋深水港／疏浚升級免駁船
    poor_bal_before = w_on.ledger.balance_of(poor_acct).raw
    _wait_until_departable(w_on, fl_poor)
    w_on.player_depart_fleet(fleet_id=fl_poor.fleet_id, destination_port_id=SHALLOW_TEST_PORT_ID)
    _advance_until_arrived(w_on, fl_poor.fleet_id)
    assert w_on.ledger.balance_of(poor_acct).raw <= poor_bal_before - expected_fee.raw
    assert w_on.ledger.balance_of(poor_acct).raw < 0
    assert hlm.telemetry.reconciliation_diff_raw(w_on.ledger) == 0
    assert ae_on.verify_cash_reconciliation(w_on).max_abs_diff_raw == 0
    assert w_on.ledger.verify_conservation().imbalance.raw == 0

    # 2f. 疏浚升級（upgrade_harbor_to_deep）冪等，升級後深吃水船停靠免駁船費與時間
    assert w_on.upgrade_harbor_to_deep(SHALLOW_TEST_PORT_ID) is True
    assert w_on.upgrade_harbor_to_deep(SHALLOW_TEST_PORT_ID) is False
    before_dredge_bal = sum(
        w_on.ledger.balance_of(a).raw for a in built_on.lighterage_accounts.values()
    )
    _wait_until_departable(w_on, fl_post_dredge)
    w_on.player_depart_fleet(
        fleet_id=fl_post_dredge.fleet_id, destination_port_id=SHALLOW_TEST_PORT_ID
    )
    arr_pd = _advance_until_arrived(w_on, fl_post_dredge.fleet_id)
    assert (
        fl_post_dredge.earliest_departure_tick(PORT_MIN_STAY_TICKS)
        == arr_pd + PORT_MIN_STAY_TICKS
    )
    after_dredge_bal = sum(
        w_on.ledger.balance_of(a).raw for a in built_on.lighterage_accounts.values()
    )
    assert after_dredge_bal == before_dredge_bal


def test_l4b2_l1_and_l2_lighterage_perception() -> None:
    """驗證 L1 單趟比價（保留 expected_new_profit 不失真）與 L2 顧問委任正確感知淺水港駁船成本。"""
    bundle = _load_real_bundle()
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    w = built.world

    # L1 plan_trade_route: 動態擇取當日實盤最優可派遣航線比較無駁船 vs 有駁船
    ai_cfg = built.trader_ai_config
    avail_cash = Money.from_whole(PLAYER_INITIAL_CASH_WHOLE, w.config.money_scale)
    port_ids = sorted(w.list_city_ids())
    live_intels = {p: capture_live_city_intel(w, p, current_tick=0) for p in port_ids}

    orig_intel: CityMarketIntel | None = None
    dest_intel: CityMarketIntel | None = None
    route_no_light = None
    for p1 in port_ids:
        for p2 in port_ids:
            if p1 == p2:
                continue
            cand = plan_trade_route(
                origin_intel=live_intels[p1],
                dest_intel=live_intels[p2],
                travel_ticks=24,
                remaining_cargo_space=Fraction(300, 1),
                available_cash=avail_cash,
                unlimited_cash=False,
                per_good_spaces=w.config.per_good_cargo_spaces,
                default_good_cargo_space=w.config.default_good_cargo_space,
                leftover_goods=None,
                config=ai_cfg,
                port_min_stay_ticks=PORT_MIN_STAY_TICKS,
                ticks_per_day=w.config.ticks_per_day,
                dest_lighterage_extra_ticks=0,
                dest_lighterage_fee_raw=0,
            )
            if cand.qualifies and (
                route_no_light is None
                or cand.expected_net_profit.raw > route_no_light.expected_net_profit.raw
            ):
                orig_intel = live_intels[p1]
                dest_intel = live_intels[p2]
                route_no_light = cand
    assert orig_intel is not None and dest_intel is not None and route_no_light is not None
    assert route_no_light.qualifies
    fee_sample_raw = max(1, route_no_light.expected_net_profit.raw // 3)
    route_with_light = plan_trade_route(
        origin_intel=orig_intel,
        dest_intel=dest_intel,
        travel_ticks=24,
        remaining_cargo_space=Fraction(300, 1),
        available_cash=avail_cash,
        unlimited_cash=False,
        per_good_spaces=w.config.per_good_cargo_spaces,
        default_good_cargo_space=w.config.default_good_cargo_space,
        leftover_goods=None,
        config=ai_cfg,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        ticks_per_day=w.config.ticks_per_day,
        dest_lighterage_extra_ticks=LIGHTERAGE_EXTRA_TICKS,
        dest_lighterage_fee_raw=fee_sample_raw,
    )
    assert route_with_light.expected_new_profit.raw == route_no_light.expected_new_profit.raw
    assert route_with_light.expected_lighterage_fee is not None
    assert route_with_light.expected_lighterage_fee.raw == fee_sample_raw
    assert route_with_light.expected_lighterage_extra_ticks == LIGHTERAGE_EXTRA_TICKS
    assert route_with_light.score_per_tick < route_no_light.score_per_tick

    route_crushed = plan_trade_route(
        origin_intel=orig_intel,
        dest_intel=dest_intel,
        travel_ticks=24,
        remaining_cargo_space=Fraction(300, 1),
        available_cash=avail_cash,
        unlimited_cash=False,
        per_good_spaces=w.config.per_good_cargo_spaces,
        default_good_cargo_space=w.config.default_good_cargo_space,
        leftover_goods=None,
        config=ai_cfg,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        ticks_per_day=w.config.ticks_per_day,
        dest_lighterage_extra_ticks=LIGHTERAGE_EXTRA_TICKS,
        dest_lighterage_fee_raw=route_no_light.expected_net_profit.raw + 1000,
    )
    assert not route_crushed.qualifies
    assert route_crushed.score_per_tick == 0

    # L2 assign_guild_mandates: 同時存在淺吃水與深吃水船隊時，顧問正常運行且深吃水優先配給非淺水路線或顯式扣減駁船成本
    adv_cfg = built.trader_advisor_config
    assert adv_cfg is not None
    # 建立兩個鏡像港口情報（一深一淺、距母港等距）
    base_intel = orig_intel
    shallow_clone = CityMarketIntel(
        city_id=SHALLOW_TEST_PORT_ID,
        qty_scale=dest_intel.qty_scale,
        money_scale=dest_intel.money_scale,
        trade_tax_rate=dest_intel.trade_tax_rate,
        price_model=dest_intel.price_model,
        daily_consumption=dest_intel.daily_consumption,
        specialty_goods=dest_intel.specialty_goods,
        stocks_by_good=dest_intel.stocks_by_good,
        observed_tick=0,
        true_daily_consumption=dest_intel.true_daily_consumption,
        local_daily_production=dest_intel.local_daily_production,
        total_population=dest_intel.total_population,
        active_workshop_counts_by_good=dest_intel.active_workshop_counts_by_good,
    )
    deep_clone = CityMarketIntel(
        city_id=ALT_DEEP_PORT_ID,
        qty_scale=dest_intel.qty_scale,
        money_scale=dest_intel.money_scale,
        trade_tax_rate=dest_intel.trade_tax_rate,
        price_model=dest_intel.price_model,
        daily_consumption=dest_intel.daily_consumption,
        specialty_goods=dest_intel.specialty_goods,
        stocks_by_good=dest_intel.stocks_by_good,
        observed_tick=0,
        true_daily_consumption=dest_intel.true_daily_consumption,
        local_daily_production=dest_intel.local_daily_production,
        total_population=dest_intel.total_population,
        active_workshop_counts_by_good=dest_intel.active_workshop_counts_by_good,
    )
    dist_map: dict[tuple[str, str], Fraction] = {}
    ports3 = (DEEP_NEIGHBOR_PORT_ID, SHALLOW_TEST_PORT_ID, ALT_DEEP_PORT_ID)
    for pa in ports3:
        for pb in ports3:
            if pa != pb:
                dist_map[(pa, pb)] = Fraction(40, 1)

    mandates = assign_guild_mandates(
        owner_key="guild_test",
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        home_port_id=DEEP_NEIGHBOR_PORT_ID,
        fleets=(
            FleetProfile(
                fleet_id="fl_shallow",
                home_port_id=DEEP_NEIGHBOR_PORT_ID,
                bound_to_home_port=True,
                current_or_dest_port_id=DEEP_NEIGHBOR_PORT_ID,
                cargo_capacity=Fraction(100, 1),
                speed_cells_per_tick=Fraction(1, 1),
                has_deep_draft_ship=False,
                deep_draft_cargo_capacity=Fraction(0, 1),
            ),
            FleetProfile(
                fleet_id="fl_deep",
                home_port_id=DEEP_NEIGHBOR_PORT_ID,
                bound_to_home_port=True,
                current_or_dest_port_id=DEEP_NEIGHBOR_PORT_ID,
                cargo_capacity=Fraction(300, 1),
                speed_cells_per_tick=Fraction(1, 1),
                has_deep_draft_ship=True,
                deep_draft_cargo_capacity=Fraction(300, 1),
            ),
        ),
        known_intels={
            DEEP_NEIGHBOR_PORT_ID: base_intel,
            SHALLOW_TEST_PORT_ID: shallow_clone,
            ALT_DEEP_PORT_ID: deep_clone,
        },
        distance_cells_by_pair=dist_map,
        current_tick=0,
        config=adv_cfg,
        shallow_port_ids=frozenset({SHALLOW_TEST_PORT_ID}),
        lighterage_extra_stay_ticks=LIGHTERAGE_EXTRA_TICKS,
        lighterage_fee_per_deep_cap=Fraction(1, 4),
    )
    assert set(mandates.keys()) == {"fl_shallow", "fl_deep"}


def test_l4b2_accounting_engine_cogs_reorg_expansion_and_3day_world() -> None:
    """驗證獨立會計模組：不含稅 COGS、全系統 0 誤差對帳、拆併歸檔 vs 加掛新船不歸零、6.2 B 工坊、3 日實盤 < 2 MB。"""
    from scripts.l4b2_report_helpers import estimate_accounting_engine_memory_bytes

    bundle = _load_real_bundle()
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    w = built.world
    w.set_trader_ai_handler(None)
    ae = built.accounting_engine
    assert ae is not None

    p_acct = AccountId(AccountType.PLAYER, "acct_tester")
    w.ledger.register_account(
        p_acct, Money.from_whole(PLAYER_INITIAL_CASH_WHOLE, w.config.money_scale)
    )
    trade_spec = next(sp for sp in built.ship_types.values() if sp.is_ai_trade_ship)
    fl_main = w.fleet_registry.create_fleet(
        "player_acct_main",
        owner_account=p_acct,
        port_id=DEEP_NEIGHBOR_PORT_ID,
        ships=(
            Ship("acct_s1", trade_spec),
            Ship("acct_s2", trade_spec),
        ),
        sea_chart=w.sea_chart,
        arrived_tick=0,
    )
    ae.capture_initial_baselines(w)

    # 1. 買賣含稅貨物並檢驗不含稅 COGS 結轉 vs Total Cost (7A 不干擾)
    city = w.get_city(DEEP_NEIGHBOR_PORT_ID)
    assert city.market.trade_tax_rate > 0
    buy_good = next(
        gid
        for gid in city.market.city_warehouse.list_goods()
        if city.market.city_warehouse.quantity_of(gid).raw >= 10 * w.config.qty_scale
    )
    qty_buy = Quantity.from_whole(5, w.config.qty_scale)
    buy_rcpt = w.player_buy_for_fleet(fleet_id=fl_main.fleet_id, good_id=buy_good, quantity=qty_buy)
    assert buy_rcpt.quote.tax_amount.raw > 0
    ex_tax_held = fl_main.cargo_hold.ex_tax_cost_raw_of(buy_good)
    gross_held = fl_main.cargo_hold.total_cost_of(buy_good).raw
    assert gross_held == abs(buy_rcpt.quote.counterparty_net_cash_delta.raw)
    assert ex_tax_held == buy_rcpt.quote.trade_amount.raw
    assert ex_tax_held < gross_held

    sell_qty = Quantity.from_whole(2, w.config.qty_scale)
    sell_rcpt = w.player_sell_from_fleet(fleet_id=fl_main.fleet_id, good_id=buy_good, quantity=sell_qty)
    fl_bkt = ae.fleet_bucket_of(fl_main.fleet_id)
    assert fl_bkt.sales_revenue_raw > 0
    assert fl_bkt.cogs_raw > 0
    assert fl_bkt.cogs_raw < gross_held
    assert fl_bkt.trade_tax_raw == buy_rcpt.quote.tax_amount.raw + sell_rcpt.quote.tax_amount.raw

    # 2. 原地加掛新船（動態擴編）：嚴禁將該船隊累計損益歸零，且 CapEx 精準累計並維持 0 誤差對帳
    rev_before_exp = fl_bkt.sales_revenue_raw
    cogs_before_exp = fl_bkt.cogs_raw
    tax_before_exp = fl_bkt.trade_tax_raw
    ship_price_money = Money.from_fraction(
        trade_spec.effective_reference_price,
        w.config.money_scale,
        rounding=MoneyRounding.CITY_RECEIVES,
    )
    w.fleet_registry.add_ship_to_fleet(fl_main.fleet_id, Ship("acct_s3_added", trade_spec))
    w.ledger.transfer(
        w.active_round_index,
        TransferSpec(
            category=MoneyFlowCategory.SHIP_PURCHASE,
            from_account=p_acct,
            to_account=MARS_POOL_ACCOUNT,
            amount=ship_price_money,
            nature=ExpenseNature.ACTIVE,
            memo="test_inplace_expansion_preserve",
        ),
    )
    ae.record_ship_purchase(
        owner_account=p_acct, fleet_id=fl_main.fleet_id, cost_raw=ship_price_money.raw
    )
    fl_bkt_after_exp = ae.fleet_bucket_of(fl_main.fleet_id)
    assert fl_bkt_after_exp.sales_revenue_raw == rev_before_exp
    assert fl_bkt_after_exp.cogs_raw == cogs_before_exp
    assert fl_bkt_after_exp.trade_tax_raw == tax_before_exp
    assert fl_bkt_after_exp.capex_ship_purchase_raw == ship_price_money.raw
    assert ae.retired_fleet_bucket_of(p_acct).sales_revenue_raw == 0
    assert ae.verify_cash_reconciliation(w).max_abs_diff_raw == 0
    assert ae.verify_fleet_to_owner_reconciliation(w).max_abs_diff_raw == 0

    # 3. 船隊拆分與合併：參與拆併舊隊累計損益滾入 retired_fleets 歸檔桶並歸零重算，對帳維持 0 誤差
    _, fl_split = w.player_split_fleet(
        source_fleet_id=fl_main.fleet_id,
        new_fleet_id="player_acct_split",
        moved_ship_ids=("acct_s2", "acct_s3_added"),
    )
    assert ae.fleet_bucket_of(fl_main.fleet_id).sales_revenue_raw == 0
    assert ae.fleet_bucket_of(fl_split.fleet_id).sales_revenue_raw == 0
    retired_bkt = ae.retired_fleet_bucket_of(p_acct)
    assert retired_bkt.sales_revenue_raw == rev_before_exp
    assert retired_bkt.cogs_raw == cogs_before_exp
    assert retired_bkt.capex_ship_purchase_raw == ship_price_money.raw
    assert ae.verify_fleet_to_owner_reconciliation(w).max_abs_diff_raw == 0

    # 在新拆出的兩隊其中之一再成交一筆後合併回主隊
    w.player_sell_from_fleet(
        fleet_id=fl_main.fleet_id,
        good_id=buy_good,
        quantity=Quantity.from_whole(1, w.config.qty_scale),
    )
    rev_extra = ae.fleet_bucket_of(fl_main.fleet_id).sales_revenue_raw
    assert rev_extra > 0
    w.player_merge_fleets(target_fleet_id=fl_main.fleet_id, source_fleet_id=fl_split.fleet_id)
    assert ae.fleet_bucket_of(fl_main.fleet_id).sales_revenue_raw == 0
    assert ae.retired_fleet_bucket_of(p_acct).sales_revenue_raw == rev_before_exp + rev_extra
    assert ae.verify_cash_reconciliation(w).max_abs_diff_raw == 0
    assert ae.verify_fleet_to_owner_reconciliation(w).max_abs_diff_raw == 0

    # 4. 3 天實盤跑測（含 22 商 AI、工坊群組 6.2 B、計時與 < 2 MB 記憶體檢驗）
    built_3d = build_world_from_data(bundle, seed_override=TEST_SEED)
    w_3d = built_3d.world
    w_3d.enable_phase_profiling()
    ae_3d = built_3d.accounting_engine
    assert ae_3d is not None
    hlm_3d = built_3d.harbor_lighterage_manager
    assert hlm_3d is not None

    for _ in range(SMOKE_DAYS):
        rep = w_3d.advance_day()
        assert rep.settlement.money_conservation.imbalance.raw == 0
        assert all(
            r.imbalance.raw == 0 for r in rep.settlement.global_goods_conservation.records
        )

    assert ae_3d.verify_cash_reconciliation(w_3d).max_abs_diff_raw == 0
    assert ae_3d.verify_fleet_to_owner_reconciliation(w_3d).max_abs_diff_raw == 0
    assert hlm_3d.telemetry.reconciliation_diff_raw(w_3d.ledger) == 0

    mem_bytes = estimate_accounting_engine_memory_bytes(ae_3d)
    assert mem_bytes < MAX_ACCOUNTING_RAM_BYTES

    timings = w_3d.phase_timings_snapshot()
    assert "tick_harbor_lighterage" in timings
    assert "accounting_pnl_aggregation" in timings

    ws_groups = ae_3d.workshop_group_buckets()
    assert len(ws_groups) > 0
    producing_groups = [g for g in ws_groups.values() if g.output_qty_raw > 0]
    assert len(producing_groups) > 0
    assert any(g.internal_output_value_raw > 0 and g.wages_paid_raw > 0 for g in producing_groups)

    summary = ae_3d.export_summary_dict(
        w_3d,
        trader_archetypes={t.trader_id: t.archetype for t in bundle.world_map.traders},
    )
    assert summary["accounting_cash_reconcile_max_diff_raw"] == 0
    assert summary["fleet_to_trader_pnl_max_diff_raw"] == 0
    assert len(summary["workshop_groups"]["by_recipe"]) > 0


def test_l4b2_acceptance_scorecard_and_legacy_na_compatibility() -> None:
    """驗證 acceptance_scorecard 渲染 L4B.2 全新表格與舊版 L4B JSON 欄位缺漏顯示 N/A 向下相容。"""
    if str(REPO_ROOT) not in sys.path:
        sys.path.insert(0, str(REPO_ROOT))
    from scripts.acceptance_scorecard import extract_scorecard, format_scorecard_markdown

    l4b2_base: dict[str, Any] = {
        "days": 360,
        "total_fleets": 66,
        "funded_subrun": {
            "days": 360,
            "initial_total_crew": 992,
            "final_total_crew": 1002,
            "max_money_imbalance_raw": 0,
            "full_replay_money_imbalance_raw": 0,
            "max_goods_imbalance_raw": 0,
            "crew_mismatch_count": 0,
            "zombie_fleet_count": 0,
            "max_trader_pnl_diff_raw": 0,
            "fleet_time_mismatch_count": 0,
            "ship_repair_dockyard_wallet_diff_raw": 0,
            "illegal_damaged_or_repairing_departure_count": 0,
            "accounting_cash_reconcile_max_diff_raw": 0,
            "fleet_to_trader_pnl_max_diff_raw": 0,
            "lighterage_fee_reconcile_diff_raw": 0,
            "accounting_engine_memory_mb": 0.42,
            "ms_per_day": 520.0,
            "elapsed_seconds": 187.2,
            "peak_memory_mb": 215.0,
            "phase_timings_seconds": {
                "tick_voyage": 4.0,
                "tick_hull_wear_and_repair": 0.45,
                "tick_harbor_lighterage": 0.12,
                "accounting_pnl_aggregation": 0.18,
                "tick_trader_arrival_sell": 60.0,
            },
            "phase_timings_ms_per_day": {
                "tick_voyage": 11.11,
                "tick_hull_wear_and_repair": 1.25,
                "tick_harbor_lighterage": 0.33,
                "accounting_pnl_aggregation": 0.50,
                "tick_trader_arrival_sell": 166.67,
            },
            "hull_repair_telemetry": {
                "dockyard_wallet_balance_whole": 180000.0,
                "repair_spend_vs_crew_wage_pct": 14.0,
                "repair_fleet_events": 110,
                "repair_ship_events": 135,
                "routine_repair_events": 108,
                "mandatory_repair_events": 2,
                "routine_repair_deferred_low_cash": 5,
                "emergency_credit_repair_events": 1,
                "emergency_credit_total_whole": 480.0,
                "min_observed_hull_pct": 19.2,
                "final_avg_hull_pct": 88.0,
                "yellow_slowed_departures": 15,
                "extra_repair_ship_days": 78.0,
                "extra_repair_ship_days_pct": 0.32,
            },
            "harbor_lighterage_telemetry": {
                "lighterage_wallet_balance_whole": 12450.0,
                "lighterage_spend_vs_crew_wage_pct": 1.25,
                "lighterage_events": 166,
                "extra_lighterage_ship_days": 55.3,
                "extra_lighterage_ship_days_pct": 0.23,
                "passive_overdraft_lighterage_events": 0,
            },
            "ship_type_ecology": [
                {
                    "ship_type_id": "niaochuan",
                    "name_zh_tw": "鳥船",
                    "ship_role": "trade",
                    "draft_class": "shallow",
                    "reference_price_whole": 3500.0,
                    "cargo_capacity_per_ship": 100.0,
                    "speed_cells_per_tick": 0.7,
                    "min_crew": 10,
                    "initial_ships": 32,
                    "final_ships": 33,
                    "ships_added": 1,
                    "total_departures": 1200,
                    "trade_dispatches": 1150,
                    "avg_trade_load_ratio_pct": 88.5,
                    "lighterage_events": 0,
                    "final_avg_hull_pct": 89.2,
                }
            ],
            "accounting_summary": {
                "accounting_cash_reconcile_max_diff_raw": 0,
                "fleet_to_trader_pnl_max_diff_raw": 0,
                "accounting_engine_memory_mb": 0.42,
                "traders_total": {
                    "total_revenue": 1200000.0,
                    "cogs": 780000.0,
                    "gross_profit": 420000.0,
                    "gross_margin_pct": 35.0,
                    "trade_tax": 48000.0,
                    "crew_wages": 120000.0,
                    "ship_repair": 18000.0,
                    "lighterage_fee": 12450.0,
                    "operating_net_profit": 221550.0,
                    "operating_net_margin_pct": 18.46,
                    "capex_ship_purchase": 3500.0,
                },
                "traders_by_archetype": {},
                "cities_total": {"city_count": 16, "operating_net_profit": 40000.0},
                "gov_total": {"operating_net_profit": 48000.0},
                "dockyard_total": {"operating_net_profit": 18000.0},
                "lighterage_total": {"operating_net_profit": 12450.0},
                "fleet_profit_centers": {
                    "active_fleet_count": 66,
                    "positive_net_profit_count": 62,
                    "positive_net_profit_pct": 93.94,
                    "gross_margin_pct": {"min": 12.0, "median": 33.5, "max": 52.0},
                    "net_margin_pct": {"min": -4.0, "median": 17.8, "max": 38.0},
                    "by_ship_type": [
                        {
                            "ship_type_id": "niaochuan",
                            "name_zh_tw": "鳥船（閩浙快哨船）",
                            "active_fleet_count": 32,
                            "positive_net_profit_fleets": 31,
                            "final_ship_count": 33,
                            "total_revenue": 1000000.0,
                            "cogs": 650000.0,
                            "gross_profit": 350000.0,
                            "gross_margin_pct": 35.0,
                            "trade_tax": 40000.0,
                            "crew_wages": 100000.0,
                            "ship_repair": 15000.0,
                            "lighterage_fee": 0.0,
                            "operating_net_profit": 195000.0,
                            "operating_net_margin_pct": 19.5,
                        }
                    ],
                    "retired_fleets_total": {
                        "total_revenue": 200000.0,
                        "cogs": 130000.0,
                        "gross_profit": 70000.0,
                        "gross_margin_pct": 35.0,
                        "trade_tax": 8000.0,
                        "crew_wages": 20000.0,
                        "ship_repair": 3000.0,
                        "lighterage_fee": 12450.0,
                        "operating_net_profit": 26550.0,
                        "operating_net_margin_pct": 13.28,
                    },
                    "top_5_by_net_margin": [
                        {
                            "fleet_id": "trader_sakai_1_fleet_0",
                            "owner_id": "trader_sakai_1",
                            "archetype": "regional_staple",
                            "ships_by_type": [
                                {
                                    "ship_type_id": "niaochuan",
                                    "name_zh_tw": "鳥船（閩浙快哨船）",
                                    "count": 2,
                                }
                            ],
                            "mandate_role": "staple_feeder_loop",
                            "mandate_track": "liner",
                            "total_revenue": 80000.0,
                            "cogs": 50000.0,
                            "gross_profit": 30000.0,
                            "gross_margin_pct": 37.5,
                            "crew_wages": 6000.0,
                            "ship_repair": 1000.0,
                            "lighterage_fee": 0.0,
                            "operating_net_profit": 20000.0,
                            "operating_net_margin_pct": 25.0,
                        }
                    ],
                    "bottom_5_by_net_margin": [
                        {
                            "fleet_id": "trader_batavia_1_fleet_0",
                            "owner_id": "trader_batavia_1",
                            "archetype": "trunk_merchant",
                            "ships_by_type": [
                                {
                                    "ship_type_id": "galleon",
                                    "name_zh_tw": "卡拉克／蓋倫遠洋巨舶",
                                    "count": 1,
                                }
                            ],
                            "mandate_role": "opportunist_roamer",
                            "mandate_track": "roamer",
                            "total_revenue": 25000.0,
                            "cogs": 20000.0,
                            "gross_profit": 5000.0,
                            "gross_margin_pct": 20.0,
                            "crew_wages": 5000.0,
                            "ship_repair": 800.0,
                            "lighterage_fee": 200.0,
                            "operating_net_profit": -1000.0,
                            "operating_net_margin_pct": -4.0,
                        }
                    ],
                },
                "workshop_groups": {
                    "group_count": 48,
                    "active_group_count": 45,
                    "positive_net_profit_count": 42,
                    "positive_net_profit_pct": 87.5,
                    "internal_output_value": 500000.0,
                    "internal_input_cost": 260000.0,
                    "wages_paid": 95000.0,
                    "gross_margin_pct": 48.0,
                    "net_margin_pct": 29.0,
                    "top_5_by_net_margin": [],
                    "bottom_5_by_net_margin": [],
                    "by_recipe": [
                        {
                            "recipe_id": "flour",
                            "output_good_id": "flour",
                            "group_count": 6,
                            "positive_net_groups": 6,
                            "output_qty": 1200.0,
                            "internal_output_value": 45000.0,
                            "internal_input_cost": 22000.0,
                            "wages_paid": 8000.0,
                            "net_profit": 15000.0,
                            "gross_margin_pct": 51.1,
                            "net_margin_pct": 33.3,
                        }
                    ],
                },
            },
            "archetype_summaries": {
                "regional_staple": {
                    "count": 10,
                    "ships_added": 1,
                    "ship_repair_spend_whole": 9000.0,
                    "harbor_lighterage_spend_whole": 2400.0,
                    "total_net_profit_whole": 480000.0,
                    "avg_net_profit_whole": 48000.0,
                    "weakest_final_balance_whole": 31000.0,
                    "liner_trade_dispatches": 1000,
                    "roamer_trade_dispatches": 500,
                }
            },
            "city_reports": [
                {
                    "city_id": "quanzhou",
                    "name_zh_tw": "泉州",
                    "pop_start": 1000,
                    "pop_end": 1200,
                    "pops_start_by_class": {"poor": 800, "middle": 100, "elite": 50, "rich": 50},
                    "pops_end_by_class": {"poor": 900, "middle": 180, "elite": 60, "rich": 60},
                    "total_beds": 1500,
                    "rice_shortage_days": 0,
                    "salt_shortage_days": 0,
                    "active_workshops": 10,
                    "mothballed_workshops": 0,
                    "built_housing_count": 2,
                    "built_workshop_count": 1,
                }
            ],
            "trader_records": [
                {
                    "trader_id": "trader_a",
                    "initial_cash_whole": 22000.0,
                    "final_balance_whole": 45000.0,
                    "net_profit_whole": 23000.0,
                    "ship_repair_spend_whole": 900.0,
                    "harbor_lighterage_spend_whole": 200.0,
                }
            ],
        },
    }

    legacy_l4b = copy.deepcopy(l4b2_base)
    legacy_sub = legacy_l4b["funded_subrun"]
    assert isinstance(legacy_sub, dict)
    for k in (
        "accounting_cash_reconcile_max_diff_raw",
        "fleet_to_trader_pnl_max_diff_raw",
        "lighterage_fee_reconcile_diff_raw",
        "accounting_engine_memory_mb",
        "harbor_lighterage_telemetry",
        "ship_type_ecology",
        "accounting_summary",
    ):
        legacy_sub.pop(k)
    legacy_sub["phase_timings_seconds"].pop("tick_harbor_lighterage")
    legacy_sub["phase_timings_seconds"].pop("accounting_pnl_aggregation")
    legacy_sub["phase_timings_ms_per_day"].pop("tick_harbor_lighterage")
    legacy_sub["phase_timings_ms_per_day"].pop("accounting_pnl_aggregation")
    legacy_sub["archetype_summaries"]["regional_staple"].pop("harbor_lighterage_spend_whole")

    sc = extract_scorecard(baseline_json=l4b2_base, compare_baseline_json=legacy_l4b)
    md = format_scorecard_markdown(sc, has_compare=True)

    assert "# 《白銀世紀》經濟模擬驗收數據總覽" in md
    assert "七、吃水與淺港駁船轉運（L4B.2）" in md
    assert "船型動態生態與吃水運行一覽" in md
    assert "| 駁船(艘次) |" in md
    assert "| 駁船(次) |" not in md
    assert "獨立會計損益與毛利／純利率總覽" in md
    assert "商號三大流派與公私體系會計損益總表" in md
    assert "現役船隊利潤中心績效分佈摘要" in md
    assert "#### 按船隊主船型彙總損益與利潤率" in md
    assert "| 船型 | 現役隊數(正純利) | 期末總船數 | 總營收(元) | 不含稅 COGS(元) | 毛利(元) | 毛利率% | 貿易稅(元) | 水手薪(元) | 修船費(元) | 駁船費(元) | 營業純利(元) | 營業純利率% |" in md
    assert "已結清歸檔船隊 (`retired_fleets`)" in md
    assert "#### 營業純利率最高前 5 ＋ 最低前 5 現役船隊明細" in md
    assert "| 分榜 | 船隊 ID | 所屬商號（及流派） | 船型×艘數 | 當前委任角色 | 總營收(元) | 不含稅 COGS(元) | 毛利(元) | 毛利率% | 水手薪(元) | 修船費(元) | 駁船費(元) | 營業純利(元) | 營業純利率% |" in md
    assert "`trader_sakai_1` (近海民生)" in md
    assert "班輪 (穩糧補給)" in md
    assert "`trader_batavia_1` (主幹特產)" in md
    assert "機動 (自由套利)" in md
    assert "工坊群組（業主 × 城市 × 配方）管理損益摘要" in md
    assert "N/A" in md
    for forbidden in ("PASS", "WARN", "FAIL"):
        assert forbidden not in md

    # 舊版僅含分位數、缺船隊明細子表之 L4B.2 JSON 亦須無誤略過且維持摘要渲染
    older_l4b2 = copy.deepcopy(l4b2_base)
    older_fpc = older_l4b2["funded_subrun"]["accounting_summary"]["fleet_profit_centers"]
    for new_k in (
        "by_ship_type",
        "retired_fleets_total",
        "non_fleet_traders_total",
        "top_5_by_net_margin",
        "bottom_5_by_net_margin",
    ):
        older_fpc.pop(new_k, None)
    older_md = format_scorecard_markdown(
        extract_scorecard(baseline_json=older_l4b2), has_compare=False
    )
    assert "### 2. 現役船隊利潤中心績效分佈摘要" in older_md
    assert "#### 按船隊主船型彙總損益與利潤率" not in older_md
    assert "#### 營業純利率最高前 5 ＋ 最低前 5 現役船隊明細" not in older_md


def test_l4b2_tiered_startup_cash_and_no_script_override() -> None:
    """驗證 L4B.2 三層分層開局本金（30k/50k/80k，合計 960,000）且三大實盤腳本皆不覆蓋 initial_cash。"""
    if str(REPO_ROOT) not in sys.path:
        sys.path.insert(0, str(REPO_ROOT))
    from scripts.run_l3a_baseline import run_l3a_baseline
    from scripts.run_l3b_long_horizon import run_long_horizon_seed
    from scripts.run_l4a_diagnostic import run_l4a_diagnostic

    bundle = load_world_data(DATA_DIR)
    by_id = {t.trader_id: t.initial_cash for t in bundle.world_map.traders}
    assert len(by_id) == 33
    assert sum(by_id.values()) == Fraction(4200000, 1)
    assert min(by_id.values()) == Fraction(20000, 1)
    assert by_id["official_staple_01"] == Fraction(180000, 1)
    assert by_id["rival_manila_zheng"] == Fraction(20000, 1)

    baseline_rep = run_l3a_baseline(data_dir=DATA_DIR, days=2, seed_override=TEST_SEED)
    funded = baseline_rep.funded_subrun
    assert funded.initial_trader_cash_whole is None
    assert funded.initial_total_cash_whole == 4200000.0
    assert funded.min_initial_cash_whole == 20000.0
    funded_init_by_trader = {r.trader_id: r.initial_cash_whole for r in funded.trader_records}
    assert funded_init_by_trader["official_staple_01"] == 180000.0
    assert funded_init_by_trader["rival_manila_zheng"] == 20000.0
    assert funded_init_by_trader["rival_batavia_wu"] == 20000.0
    assert funded_init_by_trader["rival_hongkong_he"] == 20000.0

    diag_rep = run_l4a_diagnostic(data_dir=DATA_DIR, days=2, seed_override=TEST_SEED)
    assert diag_rep.startup_cash_whole is None
    assert diag_rep.initial_total_cash_whole == 4200000.0
    assert diag_rep.min_initial_cash_whole == 20000.0

    lh_rep = run_long_horizon_seed(
        data_dir=DATA_DIR,
        days=2,
        milestones=(2,),
        seed=TEST_SEED,
    )
    day0_snap = lh_rep["initial_snapshot"]
    assert day0_snap["total_trader_cash_whole"] == 4200000.0
    assert day0_snap["weakest_trader_cash_whole"] == 20000.0


def test_l4b2_hull_deferral_cache_exact_equivalence() -> None:
    """驗證 HullRepairManager 常規維修暫緩快取在低現金待機期間零誤觸、入帳後即時恢復修船，結果與未快取完全一致。"""
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    w = built.world
    hull_mgr = w.hull_repair_manager
    assert hull_mgr is not None and hull_mgr.enabled

    fleet = next(fl for fl in w.fleet_registry.list_fleets() if fl.current_port_id)
    port_id = fleet.current_port_id
    assert port_id is not None
    owner = fleet.owner_account
    ship0 = fleet.ships[0]

    # 讓船降至 65%（常規保養區間 > 20% 且 <= 70%）
    mid_raw = (ship0.max_hull_raw * 65) // 100
    fleet.update_ships_hull({ship0.ship_id: mid_raw})
    quote = hull_mgr.quote_fleet_repair(fleet, port_id, target_ratio=hull_mgr.config.routine_repair_target_ratio)
    reserve_raw = hull_mgr._default_reserve_money_raw(len(fleet.ships))
    need_bal_raw = quote.total_cost.raw + reserve_raw

    # 將業主餘額精確設為差 1 raw 不足
    cur_bal = w.ledger.balance_of(owner)
    target_low = Money(raw=need_bal_raw - 1, scale=w.config.money_scale)
    delta_raw = cur_bal.raw - target_low.raw
    city_acct = w.get_city(port_id).city_account
    if delta_raw > 0:
        w.ledger.transfer(
            w.active_round_index,
            TransferSpec(
                category=MoneyFlowCategory.CREW_WAGE,
                from_account=owner,
                to_account=MARS_POOL_ACCOUNT,
                amount=Money(raw=delta_raw, scale=w.config.money_scale),
                nature=ExpenseNature.PASSIVE,
                memo="test_set_low_bal",
            ),
        )
    elif delta_raw < 0:
        w.ledger.transfer(
            w.active_round_index,
            TransferSpec(
                category=MoneyFlowCategory.MARKET_TRADE,
                from_account=city_acct,
                to_account=owner,
                amount=Money(raw=-delta_raw, scale=w.config.money_scale),
                nature=ExpenseNature.PASSIVE,
                memo="test_set_low_bal",
            ),
        )

    assert not fleet.cargo_hold.has_active_cargo()
    # 首次檢查：應進入評估、估價並記錄 1 次暫緩，同時寫入快取
    assert hull_mgr.needs_auto_repair_evaluation(
        fleet,
        port_id,
        balance_raw=w.ledger.balance_of(owner).raw,
        allow_negative_buy=False,
        has_cargo=False,
    )
    r1 = hull_mgr.try_auto_repair_fleet(
        fleet,
        port_id,
        ledger=w.ledger,
        round_index=w.active_round_index,
        current_tick=1,
        port_min_stay_ticks=w.config.port_min_stay_ticks,
        allow_negative_buy=False,
    )
    assert r1 is None
    deferred_cnt_1 = hull_mgr.telemetry.routine_repair_deferred_low_cash
    assert deferred_cnt_1 >= 1

    # 同條件再次檢查：前置快篩直接略過，直接呼叫 try_auto_repair_fleet 亦命中快取返回 None 且不重複計數
    assert not hull_mgr.needs_auto_repair_evaluation(
        fleet,
        port_id,
        balance_raw=w.ledger.balance_of(owner).raw,
        allow_negative_buy=False,
        has_cargo=False,
    )
    r2 = hull_mgr.try_auto_repair_fleet(
        fleet,
        port_id,
        ledger=w.ledger,
        round_index=w.active_round_index,
        current_tick=2,
        port_min_stay_ticks=w.config.port_min_stay_ticks,
        allow_negative_buy=False,
    )
    assert r2 is None
    assert hull_mgr.telemetry.routine_repair_deferred_low_cash == deferred_cnt_1

    # 補足最後 1 raw（剛好到達 need_bal_raw）：快篩立刻放行並完成維修與清快取
    w.ledger.transfer(
        w.active_round_index,
        TransferSpec(
            category=MoneyFlowCategory.MARKET_TRADE,
            from_account=city_acct,
            to_account=owner,
            amount=Money(raw=1, scale=w.config.money_scale),
            nature=ExpenseNature.PASSIVE,
            memo="test_topup_1_raw",
        ),
    )
    assert hull_mgr.needs_auto_repair_evaluation(
        fleet,
        port_id,
        balance_raw=w.ledger.balance_of(owner).raw,
        allow_negative_buy=False,
        has_cargo=False,
    )
    r3 = hull_mgr.try_auto_repair_fleet(
        fleet,
        port_id,
        ledger=w.ledger,
        round_index=w.active_round_index,
        current_tick=3,
        port_min_stay_ticks=w.config.port_min_stay_ticks,
        allow_negative_buy=False,
    )
    assert r3 is not None
    assert fleet.fleet_id not in hull_mgr._routine_defer_cache
    assert ship0.ship_id in {s.ship_id for s in fleet.ships}
    assert fleet.min_hull_ratio == hull_mgr.config.routine_repair_target_ratio


def test_l4b2_fleet_pnl_breakdown_export_and_reconciliation() -> None:
    """驗證船隊按主船型彙總、前／後 5 名明細、已結清歸檔桶與 traders_total 全欄位 0 誤差對帳。"""
    from silver_sim.world import CrewWagePaymentRecord

    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    w = built.world
    ae = built.accounting_engine
    assert ae is not None
    assert built.trader_ai is not None

    for _ in range(SMOKE_DAYS):
        w.advance_day()

    trader_archetypes = {t.trader_id: t.archetype for t in bundle.world_map.traders}
    ship_type_names = {st.ship_type_id: st.name_zh_tw for st in bundle.ship_types}
    mandate_roles = {
        fid: m.role for fid, m in built.trader_ai.mandates_snapshot().items()
    }
    summary = ae.export_summary_dict(
        w,
        trader_archetypes=trader_archetypes,
        ship_type_names=ship_type_names,
        fleet_mandate_roles=mandate_roles,
    )
    assert summary["accounting_cash_reconcile_max_diff_raw"] == 0
    assert summary["fleet_to_trader_pnl_max_diff_raw"] == 0

    fpc = summary["fleet_profit_centers"]
    by_st = fpc["by_ship_type"]
    retired = fpc["retired_fleets_total"] or {}
    non_fleet = fpc["non_fleet_traders_total"] or {}
    traders_tot = summary["traders_total"]

    assert len(by_st) > 0
    expected_order = [
        st.ship_type_id
        for st in bundle.ship_types
        if any(row["ship_type_id"] == st.ship_type_id for row in by_st)
    ]
    assert [row["ship_type_id"] for row in by_st] == expected_order

    reconcile_raw_fields = (
        "total_revenue_raw",
        "cogs_raw",
        "gross_profit_raw",
        "trade_tax_raw",
        "crew_wages_raw",
        "ship_repair_raw",
        "lighterage_fee_raw",
        "operating_net_profit_raw",
        "capex_ship_purchase_raw",
    )
    for field_name in reconcile_raw_fields:
        agg_val = (
            sum(int(row[field_name]) for row in by_st)
            + int(retired.get(field_name, 0))
            + int(non_fleet.get(field_name, 0))
        )
        assert agg_val == int(traders_tot[field_name])

    top5 = fpc["top_5_by_net_margin"]
    bot5 = fpc["bottom_5_by_net_margin"]
    assert 1 <= len(top5) <= 5
    assert 1 <= len(bot5) <= 5
    for idx in range(len(top5) - 1):
        assert float(top5[idx]["operating_net_margin_pct"]) >= float(
            top5[idx + 1]["operating_net_margin_pct"]
        )
    for fl_entry in [*top5, *bot5]:
        exp_role = mandate_roles.get(fl_entry["fleet_id"])
        if exp_role is not None:
            assert fl_entry["mandate_role"] == exp_role.value
            if exp_role in (MandateRole.STAPLE_FEEDER_LOOP, MandateRole.TRUNK_TRADE_LOOP):
                assert fl_entry["mandate_track"] == "liner"
            else:
                assert fl_entry["mandate_track"] == "roamer"

    # 2. 驗證 retired_fleets_total 非 0 與零營收虧損船隊進入 Bottom 5 第一位（且對帳維持 0 誤差）
    built2 = build_world_from_data(bundle, seed_override=TEST_SEED)
    w2 = built2.world
    ae2 = built2.accounting_engine
    assert ae2 is not None
    trader_fleets = [
        fl
        for fl in w2.fleet_registry.list_fleets()
        if fl.owner_account.account_type is AccountType.TRADER
    ]
    fl_win = trader_fleets[0]
    fl_zero_loss = trader_fleets[1]
    fl_retire = trader_fleets[2]
    city_id = w2.list_city_ids()[0]
    city = w2.get_city(city_id)
    m_scale = w2.config.money_scale

    ae2.record_market_sell(
        city_account=city.city_account,
        gov_account=city.gov_account,
        seller_account=fl_win.owner_account,
        fleet_id=fl_win.fleet_id,
        trade_amount_raw=100 * m_scale,
        city_tax_raw=5 * m_scale,
        gov_tax_raw=0,
        seller_cogs_raw=40 * m_scale,
    )
    ae2.record_market_sell(
        city_account=city.city_account,
        gov_account=city.gov_account,
        seller_account=fl_retire.owner_account,
        fleet_id=fl_retire.fleet_id,
        trade_amount_raw=80 * m_scale,
        city_tax_raw=4 * m_scale,
        gov_tax_raw=0,
        seller_cogs_raw=30 * m_scale,
    )
    ae2.retire_fleets_for_reorg(
        owner_account=fl_retire.owner_account,
        fleet_ids=(fl_retire.fleet_id,),
    )
    ae2.record_crew_wages(
        (
            CrewWagePaymentRecord(
                fleet_id=fl_zero_loss.fleet_id,
                owner_account=fl_zero_loss.owner_account,
                amount=Money(raw=50 * m_scale, scale=m_scale),
            ),
        )
    )
    assert ae2.verify_fleet_to_owner_reconciliation(w2).max_abs_diff_raw == 0

    summary2 = ae2.export_summary_dict(
        w2,
        trader_archetypes=trader_archetypes,
        ship_type_names=ship_type_names,
    )
    assert summary2["fleet_to_trader_pnl_max_diff_raw"] == 0
    fpc2 = summary2["fleet_profit_centers"]
    assert fpc2["retired_fleets_total"] is not None
    assert fpc2["retired_fleets_total"]["total_revenue_raw"] == 80 * m_scale
    assert fpc2["bottom_5_by_net_margin"][0]["fleet_id"] == fl_zero_loss.fleet_id
    assert fpc2["bottom_5_by_net_margin"][0]["operating_net_margin_pct"] is None
    assert fpc2["bottom_5_by_net_margin"][0]["operating_net_profit_raw"] == -50 * m_scale

    for field_name in reconcile_raw_fields:
        agg_val2 = (
            sum(int(row[field_name]) for row in fpc2["by_ship_type"])
            + int(fpc2["retired_fleets_total"].get(field_name, 0))
            + int((fpc2["non_fleet_traders_total"] or {}).get(field_name, 0))
        )
        assert agg_val2 == int(summary2["traders_total"][field_name])


def test_wave3_accounting_group_summary_fast_path_zero_drift() -> None:
    """Wave 3 會計直通驗證：AccountingEngine 直讀 workshop_group_summaries 必須與退回逐座 workshop_records 路徑 0 raw 完全一致。"""
    from dataclasses import replace

    bundle = load_world_data(DATA_DIR)
    built_fast = build_world_from_data(bundle, seed_override=TEST_SEED)

    w_fast = built_fast.world
    ae_fast = AccountingEngine(
        money_scale=w_fast.config.money_scale,
        qty_scale=w_fast.config.qty_scale,
    )
    ae_slow = AccountingEngine(
        money_scale=w_fast.config.money_scale,
        qty_scale=w_fast.config.qty_scale,
    )

    test_days = 5
    for _ in range(test_days):
        rep_fast = w_fast.advance_day()
        for cid, city_rep in rep_fast.settlement.city_reports:
            c_fast = w_fast.get_city(cid)
            assert len(city_rep.settlement.workshop_group_summaries) > 0
            ae_fast.record_city_daily_settlement(
                city_id=cid,
                city_account=c_fast.city_account,
                settlement=city_rep.settlement,
                locked_market_prices=city_rep.locked_prices,
            )
            fallback_settlement = replace(
                city_rep.settlement, workshop_group_summaries=()
            )
            ae_slow.record_city_daily_settlement(
                city_id=cid,
                city_account=c_fast.city_account,
                settlement=fallback_settlement,
                locked_market_prices=city_rep.locked_prices,
            )

    assert len(ae_fast._workshop_group_buckets) > 0
    assert set(ae_fast._workshop_group_buckets.keys()) == set(
        ae_slow._workshop_group_buckets.keys()
    )
    for key, b_fast in ae_fast._workshop_group_buckets.items():
        b_slow = ae_slow._workshop_group_buckets[key]
        assert b_fast.wages_paid_raw == b_slow.wages_paid_raw
        assert b_fast.workshop_days == b_slow.workshop_days
        assert b_fast.producing_days == b_slow.producing_days
        assert b_fast.output_qty_raw == b_slow.output_qty_raw
        assert b_fast.locked_worker_days == b_slow.locked_worker_days
        assert b_fast.max_worker_days == b_slow.max_worker_days
        assert b_fast.internal_output_value_raw == b_slow.internal_output_value_raw
        assert b_fast.internal_input_cost_raw == b_slow.internal_input_cost_raw

    for cid in w_fast.list_city_ids():
        acct = w_fast.get_city(cid).city_account
        assert ae_fast._acct_bucket(acct) == ae_slow._acct_bucket(acct)

