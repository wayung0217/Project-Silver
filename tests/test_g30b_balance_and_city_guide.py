"""G30B 大員產能配平、商引升階除數校準與全圖零浮點／守恆回歸測試。"""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path

from silver_sim.world_data import build_world_from_data, load_world_data

DATA_DIR = Path(__file__).resolve().parent.parent / "data"


def test_g30b_standing_divisor_calibrated_to_six() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    assert built.polity_governance is not None
    assert built.polity_governance.config.standing_points_divisor_taels == Fraction(6, 1)


def test_g30b_anping_rebalanced_and_world_salt_sugar_preserved() -> None:
    bundle = load_world_data(DATA_DIR)
    cities = bundle.cities_by_id()
    recipes = bundle.recipes_by_id()

    # 大員已由 30 座工坊配平至 12 座（米7 / 鹽2 / 糖2 / 木1）
    anp_counts: dict[str, int] = {}
    for ws in cities["anping"].workshops:
        out_g = recipes[ws.recipe_id].output_good_id
        anp_counts[out_g] = anp_counts.get(out_g, 0) + 1
    assert anp_counts == {"rice": 5, "salt": 2, "sugar": 2, "timber": 1}  # G33 10,598 人全鏈配平

    # 釜山無鹽坊契約維持，鹽／糖／米全圖總工坊健康
    busan_outs = {recipes[ws.recipe_id].output_good_id for ws in cities["busan"].workshops}
    assert "salt" not in busan_outs

    tot_counts: dict[str, int] = {}
    for city in bundle.world_map.cities:
        for ws in city.workshops:
            out_g = recipes[ws.recipe_id].output_good_id
            tot_counts[out_g] = tot_counts.get(out_g, 0) + 1
    assert tot_counts["salt"] == 29
    assert tot_counts["sugar"] == 29
    assert tot_counts["rice"] == 64


def test_g30b_anping_30day_conservation_and_no_floor_collapse() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42, rival_count=12)
    w = built.world
    anp = w.get_city("anping")
    goods_map = bundle.goods_by_id()
    # G38 W1A §2.2：官督漕船停止常態搬運非米鹽商業品（如 sugar），大員 sugar 依產地盈餘自然探底留給玩家／私商套利；
    # 活命品 rice/salt 與基礎建材 timber 維持不崩盤紅線。
    target = ("rice", "salt", "timber")

    for _ in range(30 * 24):
        w.advance_tick()

    assert w.ledger.verify_conservation(full_replay=True).imbalance.raw == 0
    for gid in target:
        base = goods_map[gid].base_price
        ratio = anp.market.current_price(gid) / base
        assert ratio >= Fraction(30, 100), f"Day 30 {gid} 過早貼死地板: {float(ratio):.2f}x"
