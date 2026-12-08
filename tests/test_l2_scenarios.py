"""自動化驗證《白銀世紀》L2 四大標準情境與 B1／B2／B4 檢核不變量。"""

from __future__ import annotations

from scripts.run_l2_verification import (
    run_scenario_1_b1_two_city_grain,
    run_scenario_2_three_city_triangle,
    run_scenario_3_player_auto_and_competition,
    run_scenario_4_b2_and_b4_stress,
)


def test_l2_scenario1_b1_grain_rescue_and_trough_tracking() -> None:
    """情境一（B1 專項）：診斷透支紀錄最低谷 ＋ 推薦本金實盤不欠款並救活缺糧工業城。"""
    rep = run_scenario_1_b1_two_city_grain(days=30)

    diag = rep.diagnostic_subrun
    assert diag.max_money_imbalance_raw == 0
    assert diag.max_goods_imbalance_raw == 0
    assert diag.full_replay_money_imbalance_raw == 0
    assert diag.worst_trough_raw < 0
    assert diag.telemetry.trade_dispatches > 0
    assert diag.industry_max_grain_price > 12.0  # 0 級衝高機制有發動拉升
    assert diag.industry_pop_end >= diag.industry_pop_start

    funded = rep.funded_subrun
    assert funded.max_money_imbalance_raw == 0
    assert funded.max_goods_imbalance_raw == 0
    assert funded.full_replay_money_imbalance_raw == 0
    assert all(val >= 0 for val in funded.trader_min_balances_raw.values())
    assert funded.telemetry.trade_dispatches > 0
    assert funded.industry_shortage_days <= 3
    assert funded.industry_pop_end >= funded.industry_pop_start


def test_l2_scenario2_three_city_triangle_repositioning_and_no_zombies() -> None:
    """情境二：三城三角海圖含純消費城與要衝，驗證 7B 空船調度、混裝與零僵屍船。"""
    rep = run_scenario_2_three_city_triangle(days=20)
    assert rep.max_money_imbalance_raw == 0
    assert rep.max_goods_imbalance_raw == 0
    assert rep.full_replay_money_imbalance_raw == 0
    assert rep.zombie_fleet_count == 0
    assert rep.telemetry.trade_dispatches > 0
    assert rep.telemetry.reposition_dispatches > 0
    assert rep.consumer_final_stocks_whole["grain"] > 0
    assert rep.city_pops_end["port_consumer"] >= rep.city_pops_start["port_consumer"]


def test_l2_scenario3_player_tax_free_supply_and_market_competition() -> None:
    """情境三：玩家跨城免稅自運原料供自家工廠生產，另船與散商同場限價競爭。"""
    rep = run_scenario_3_player_auto_and_competition(days=20)
    assert rep.max_money_imbalance_raw == 0
    assert rep.max_goods_imbalance_raw == 0
    assert rep.full_replay_money_imbalance_raw == 0
    assert rep.timber_loaded_tax_free_raw > 0
    assert rep.timber_unloaded_tax_free_raw > 0
    assert rep.player_mill_tools_produced_raw > 0
    assert rep.player_market_buy_count > 0
    assert rep.player_market_sell_count > 0
    assert rep.gov_final_balance_raw > 0
    assert rep.trader_telemetry.trade_dispatches > 0


def test_l2_scenario4_b2_anti_arbitrage_and_compact_b4_stress() -> None:
    """情境四（B2 ＋ B4）：驗證全貨種地板價防傾銷，並以多城多船連跑驗證零雙重守恆誤差與零僵屍船。"""
    rep = run_scenario_4_b2_and_b4_stress(
        b4_cities=10,
        b4_waypoints=4,
        b4_fleets=30,
        b4_days=15,
    )
    assert len(rep.b2_checks) == 5
    assert all(c.floor_strictly_below_cost for c in rep.b2_checks)
    assert rep.b2_manual_dump_profit_raw < 0
    assert rep.b2_trader_deliveries_to_zero_port == 0

    assert rep.b4_total_ticks == 15 * 24
    assert rep.b4_max_money_imbalance_raw == 0
    assert rep.b4_max_goods_imbalance_raw == 0
    assert rep.b4_full_replay_money_imbalance_raw == 0
    assert rep.b4_zombie_fleet_count == 0
    assert rep.b4_telemetry.trade_dispatches > 0
