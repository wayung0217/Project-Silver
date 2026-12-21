"""G9C Batch 1 單元與整合測試：雙邊核心日終宏觀統計引擎（BrokerMacroStatsEngine）。"""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path

from silver_sim.broker_intel import BrokerIntelNetwork
from silver_sim.broker_macro_stats import (
    NO_SAMPLE_SENTINEL,
    PERIOD_ALL_TIME,
    PERIOD_CURRENT,
    PERIOD_DAYS_30,
    PERIOD_DAYS_360,
    PLAYER_BOOK_ID,
    BrokerMacroStatsEngine,
    GoodRingSeries,
    _div_half_up_int,
    port_book_id,
)
from silver_sim.ledger import AccountId, AccountType
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType
from silver_sim.world import MultiCityWorld
from silver_sim.world_data import BuiltWorld, build_world_from_data, load_world_data

REPO_ROOT = Path(__file__).resolve().parents[1]
DATA_DIR = REPO_ROOT / "data"


def _build_fresh_world() -> BuiltWorld:
    bundle = load_world_data(DATA_DIR)
    return build_world_from_data(bundle)


def _advance_ticks(world: MultiCityWorld, count: int) -> None:
    for _ in range(count):
        world.advance_tick()


def test_ring_series_400_days_matches_brute_force_with_gaps() -> None:
    """跨 400 天（含無樣本哨兵 -1 缺口）之 O(1) 滑動累加器須與暴力重算 0 raw 誤差。"""
    short_w = 30
    long_w = 360
    series = GoodRingSeries(long_window_days=long_w)

    # 未有任何樣本前，四週期皆回傳 has_data=False 與 -1
    for period in (PERIOD_CURRENT, PERIOD_DAYS_30, PERIOD_DAYS_360, PERIOD_ALL_TIME):
        ok, avg_val, valid_days = series.query_average(period)
        assert ok is False
        assert avg_val == NO_SAMPLE_SENTINEL
        assert valid_days == 0

    history: list[int] = []
    for day in range(400):
        if day < 5 or day % 17 == 0 or (180 <= day <= 195):
            val = NO_SAMPLE_SENTINEL
        else:
            val = 1000 + (day * 37) % 900
        history.append(val)
        series.push(val, short_w)

        # 核對 current
        ok_c, avg_c, vd_c = series.query_average(PERIOD_CURRENT)
        if val >= 0:
            assert (ok_c, avg_c, vd_c) == (True, val, 1)
        else:
            assert (ok_c, avg_c, vd_c) == (False, NO_SAMPLE_SENTINEL, 0)

        # 核對 30 日
        tail_30 = [v for v in history[-short_w:] if v >= 0]
        ok_30, avg_30, vd_30 = series.query_average(PERIOD_DAYS_30)
        if tail_30:
            expected_30 = _div_half_up_int(sum(tail_30), len(tail_30))
            assert (ok_30, avg_30, vd_30) == (True, expected_30, len(tail_30))
        else:
            assert (ok_30, avg_30, vd_30) == (False, NO_SAMPLE_SENTINEL, 0)

        # 核對 360 日
        tail_360 = [v for v in history[-long_w:] if v >= 0]
        ok_360, avg_360, vd_360 = series.query_average(PERIOD_DAYS_360)
        if tail_360:
            expected_360 = _div_half_up_int(sum(tail_360), len(tail_360))
            assert (ok_360, avg_360, vd_360) == (True, expected_360, len(tail_360))
        else:
            assert (ok_360, avg_360, vd_360) == (False, NO_SAMPLE_SENTINEL, 0)

        # 核對開局至今
        all_valid = [v for v in history if v >= 0]
        ok_a, avg_a, vd_a = series.query_average(PERIOD_ALL_TIME)
        if all_valid:
            expected_a = _div_half_up_int(sum(all_valid), len(all_valid))
            assert (ok_a, avg_a, vd_a) == (True, expected_a, len(all_valid))
        else:
            assert (ok_a, avg_a, vd_a) == (False, NO_SAMPLE_SENTINEL, 0)

    # 序列匯出/還原無損
    raw_state = series.export_state()
    restored = GoodRingSeries.from_state(raw_state, long_w)
    for period in (PERIOD_CURRENT, PERIOD_DAYS_30, PERIOD_DAYS_360, PERIOD_ALL_TIME):
        assert restored.query_average(period) == series.query_average(period)


def test_cold_start_excludes_tick_zero_seeds_and_dynamic_counts() -> None:
    """開局 Tick 0 須動態收錄 18 港 20 貨（含兵器火炮），且嚴格剔除 observed_tick==0 假種子。"""
    built = _build_fresh_world()
    world = built.world
    bms = built.broker_macro_stats
    assert isinstance(bms, BrokerMacroStatsEngine)

    city_ids = world.list_city_ids()
    assert len(bms.city_ids) == len(city_ids)
    assert len(bms.book_ids) == len(city_ids) + 1
    assert "weapons" in bms.active_goods
    assert "cannons" in bms.active_goods
    assert len(bms.active_goods) == len(built.bundle.active_goods())

    # 尚無玩家船隊與商棧時，玩家私簿必須 0 已知港、所有貨品皆 has_data=False
    pl_sum = bms.build_book_summary(world, PLAYER_BOOK_ID, PERIOD_CURRENT)
    assert pl_sum["coverage"]["known_ports"] == 0
    assert pl_sum["coverage"]["total_ports"] == len(city_ids)
    for row in pl_sum["goods"]:
        assert row["has_data"] is False
        assert row["avg_price_raw"] == NO_SAMPLE_SENTINEL
        assert row["known_port_count"] == 0

    # 任一港口公簿在開局時僅見自身 1 港（剔除所有 observed_tick==0 外港種子）
    home_cid = city_ids[0]
    port_sum = bms.build_book_summary(world, port_book_id(home_cid), PERIOD_CURRENT)
    assert port_sum["coverage"]["known_ports"] == 1
    assert port_sum["coverage"]["live_ports"] == 1
    assert port_sum["coverage"]["mailbag_ports"] == 0

    # 執行 1 日後仍無玩家觀測 -> 私簿 days_30 / all_time 仍為 has_data=False，分母不得遞增
    _advance_ticks(world, world.config.ticks_per_day)
    pl_after_d1 = bms.build_book_summary(world, PLAYER_BOOK_ID, PERIOD_DAYS_30)
    for row in pl_after_d1["goods"]:
        assert row["has_data"] is False
        assert row["valid_days"] == 0


def test_weighted_average_hand_check_and_info_asymmetry() -> None:
    """手算驗證經濟規模加權均價公式，並驗證玩家商棧/駐船領先當地牙行公簿之信息差。"""
    built = _build_fresh_world()
    world = built.world
    bms = built.broker_macro_stats
    assert isinstance(bms, BrokerMacroStatsEngine)

    city_ids = world.list_city_ids()
    home_cid = city_ids[0]
    far_cid = city_ids[-1]
    assert home_cid != far_cid

    # 註冊玩家帳戶並於 home_cid 與 far_cid 設立商棧（使玩家私簿即時掌握兩港，而 home_cid 公簿僅見自身）
    player_acct = AccountId(AccountType.PLAYER, "player")
    world.ledger.register_account(
        player_acct,
        initial_balance=world.ledger.balance_of(built.city_accounts[home_cid]),
    )
    wh_home = world.get_city(home_cid).warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, home_cid, "player")
    )
    wh_far = world.get_city(far_cid).warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, far_cid, "player")
    )
    assert wh_home is not None and wh_far is not None

    # 推進 1 日使日終統計取樣
    _advance_ticks(world, world.config.ticks_per_day)

    pl_sum = bms.build_book_summary(world, PLAYER_BOOK_ID, PERIOD_CURRENT)
    pt_sum = bms.build_book_summary(world, port_book_id(home_cid), PERIOD_CURRENT)
    assert pl_sum["coverage"]["known_ports"] >= 2
    assert pt_sum["coverage"]["known_ports"] >= 1

    # 針對米（rice）手算加權均價對帳
    qty_scale = world.config.qty_scale
    money_scale = world.config.money_scale
    live_ports = bms._player_live_ports(world)  # noqa: SLF001
    bi = world.intel_sync_hook
    assert isinstance(bi, BrokerIntelNetwork)
    raw_snaps = bi.owner_ledger_snapshot(player_acct)
    snap_ports = {
        cid: s
        for cid, s in raw_snaps.items()
        if cid not in live_ports and s is not None and s.observed_tick > 0
    }
    w_sum = 0
    w_tot = 0
    for cid in sorted(live_ports):
        city = world.get_city(cid)
        px = city.market.current_price("rice")
        px_raw = _div_half_up_int(px.numerator * money_scale, px.denominator)
        cons = city.market.daily_consumption.consumption_of("rice")
        cons_raw = _div_half_up_int(cons.numerator * qty_scale, cons.denominator)
        prod = city.active_daily_production_by_good.get("rice", Fraction(0))
        prod_raw = _div_half_up_int(prod.numerator * qty_scale, prod.denominator)
        w = max(qty_scale, cons_raw + prod_raw)
        w_sum += w * px_raw
        w_tot += w
    for cid in sorted(snap_ports):
        s = snap_ports[cid]
        px = s.current_price("rice")
        px_raw = _div_half_up_int(px.numerator * money_scale, px.denominator)
        cons = s.true_consumption_of("rice")
        cons_raw = _div_half_up_int(cons.numerator * qty_scale, cons.denominator)
        prod = s.local_production_of("rice")
        prod_raw = _div_half_up_int(prod.numerator * qty_scale, prod.denominator)
        w = max(qty_scale, cons_raw + prod_raw)
        w_sum += w * px_raw
        w_tot += w

    expected_weighted = _div_half_up_int(w_sum, w_tot)
    rice_row = pl_sum["goods_by_id"]["rice"]
    assert rice_row["has_data"] is True
    assert rice_row["avg_price_raw"] == expected_weighted

    # 雙簿對照存在真實數據且結構完整
    diff = bms.build_dual_ledger_diff(world, home_cid, PERIOD_CURRENT)
    assert diff["port_book_id"] == port_book_id(home_cid)
    assert diff["player_book_id"] == PLAYER_BOOK_ID
    assert len(diff["rows"]) == len(bms.active_goods)
    rice_diff = next(r for r in diff["rows"] if r["good_id"] == "rice")
    assert rice_diff["both_have_data"] is True
    assert rice_diff["delta_price_raw"] == (
        rice_diff["player_avg_price_raw"] - rice_diff["port_avg_price_raw"]
    )

    # 驗證存讀檔回退（None 清空並可重新累積）
    saved = bms.export_save_state()
    bms.restore_save_state(None)
    assert bms.last_recorded_day == NO_SAMPLE_SENTINEL
    assert bms.query_ring_series(PLAYER_BOOK_ID, "rice").all_time_valid_days == 0
    bms.restore_save_state(saved)
    assert bms.last_recorded_day == 1
    assert bms.query_ring_series(PLAYER_BOOK_ID, "rice").all_time_valid_days == 1


def test_zero_interference_with_world_simulation() -> None:
    """掛載 BrokerMacroStatsEngine 前後，AI 散商、市場價格與帳本餘額須 100% 一致。"""
    built_a = _build_fresh_world()
    built_b = _build_fresh_world()

    # 將 world_b 之 _broker_macro_stats 設為 None 做對照組
    built_b.world._broker_macro_stats = None  # noqa: SLF001

    ticks = built_a.world.config.ticks_per_day * 5
    _advance_ticks(built_a.world, ticks)
    _advance_ticks(built_b.world, ticks)

    for cid in built_a.world.list_city_ids():
        ca = built_a.world.get_city(cid)
        cb = built_b.world.get_city(cid)
        assert built_a.world.ledger.balance_of(ca.city_account).raw == (
            built_b.world.ledger.balance_of(cb.city_account).raw
        )
        for gid in built_a.broker_macro_stats.active_goods:
            assert ca.city_warehouse.quantity_of(gid).raw == (
                cb.city_warehouse.quantity_of(gid).raw
            )
            assert ca.market.current_price(gid) == cb.market.current_price(gid)

    for fa, fb in zip(
        built_a.world.fleet_registry.list_fleets(),
        built_b.world.fleet_registry.list_fleets(),
        strict=True,
    ):
        assert fa.fleet_id == fb.fleet_id
        assert fa.current_port_id == fb.current_port_id
        assert built_a.world.ledger.balance_of(fa.owner_account).raw == (
            built_b.world.ledger.balance_of(fb.owner_account).raw
        )
