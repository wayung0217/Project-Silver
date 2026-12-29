"""G38 W1A 實體棋盤重構（跨駁岸碼頭船塢、4×6 坊格道路對齊、外環地段依坊心分級）與拆建原語測試。"""

from __future__ import annotations

from dataclasses import replace
from fractions import Fraction
import json
from pathlib import Path
from typing import Any

import pytest

from silver_sim.city_expansion import CityExpansionConfig
from silver_sim.city_grid import (
    CityGridCatalog,
    CityGridRules,
    GridBuilding,
    PortCityGridState,
    WALL_STAGE_INNER,
    ZONE_B,
    location_score_for_cell,
    ward_origin_for_tpl,
    zone_of_cell,
)
from silver_sim.construction import ConstructionProject
from silver_sim.fixed_point import Money, Quantity
from silver_sim.ledger import AccountId, AccountType
from silver_sim.settlement import ResidentClass
from silver_sim.world_data import build_world_from_data, load_world_data

ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = ROOT / "data"


def _load_catalog() -> CityGridCatalog:
    return CityGridCatalog.load_from_path(DATA_DIR / "city_grid_templates.json")


def _make_sample_expansion_config(**overrides: Any) -> CityExpansionConfig:
    base: dict[str, Any] = {
        "enabled": True,
        "decision_interval_days": 7,
        "city_wallet_gate_enabled": True,
        "housing_standard_beds": 40,
        "housing_zone_scores": {
            "inner_core": 100,
            "city_outer": 60,
            "suburb": 40,
        },
        "housing_zone_vacant_ratios": {
            "inner_core": Fraction(1, 5),
            "city_outer": Fraction(1, 5),
        },
        "housing_occupancy_trigger_ratio": Fraction(9, 10),
        "housing_min_actual_occupancy_ratio": Fraction(4, 5),
        "housing_lookahead_days": 14,
        "housing_max_new_per_review": 0,
        "city_safety_reserve_days": Fraction(5, 1),
        "player_safety_reserve_days": Fraction(0, 1),
        "buy_order_price_multiplier": Fraction(3, 2),
        "housing_buy_order_priority_rank": 0,
        "workshop_buy_order_priority_rank": 1,
        "housing_build_days": 5,
        "workshop_build_days": 7,
        "construction_cash_cost_ratio_of_materials": Fraction(1, 5),
        "housing_build_materials": {"timber": Fraction(2, 1)},
        "workshop_build_materials_by_tier": {
            1: {"timber": Fraction(2, 1)},
            2: {"timber": Fraction(4, 1)},
            3: {"timber": Fraction(6, 1)},
        },
        "workshop_capacity_band_step": Fraction(1, 5),
        "workshop_expansion_cooldown_days": 14,
        "workshop_hot_expansion_cooldown_days": 7,
        "existing_workshop_min_occupancy_ratio": Fraction(4, 5),
        "signal_window_days": 7,
        "high_price_ratio_of_base": Fraction(6, 5),
        "hot_shortage_price_ratio_of_base": Fraction(3, 2),
        "local_shortage_band_day_ratio": Fraction(1, 2),
        "local_tight_stock_days": Fraction(10, 1),
        "export_local_max_stock_days": Fraction(20, 1),
        "startup_zero_to_one_warmup_days": 14,
        "intel_max_age_days": 30,
        "external_shortage_port_ratio": Fraction(1, 2),
        "external_producer_glut_port_ratio": Fraction(1, 2),
        "external_priority_bonus_weight": Fraction(1, 5),
        "min_expansion_margin_ratio": Fraction(1, 10),
        "upgrade_base_lookahead_days": 14,
        "upgrade_base_min_people": 10,
        "workshop_post_start_grace_days": 14,
        "workshop_severe_post_start_grace_days": 7,
        "workshop_mothball_cooldown_days": 14,
        "loss_window_days": 14,
        "loss_days_trigger": 10,
        "severe_loss_margin_threshold": Fraction(-1, 5),
        "severe_loss_days_trigger": 5,
        "mothball_extreme_glut_stock_days": Fraction(60, 1),
        "workshop_reopen_cooldown_days": 14,
        "workshop_t1_emergency_reopen_cooldown_days": 7,
        "reopen_min_input_buffer_days": Fraction(2, 1),
        "reopen_local_max_stock_days": Fraction(15, 1),
        "reopen_export_max_stock_days": Fraction(25, 1),
        "ping_pong_window_days": 30,
    }
    base.update(overrides)
    return CityExpansionConfig(**base)


def test_templates_byte_identical_and_zero_float() -> None:
    data_path = DATA_DIR / "city_grid_templates.json"
    godot_path = ROOT / "godot" / "config" / "city_grid_templates.json"
    data_text = data_path.read_text(encoding="utf-8")
    godot_text = godot_path.read_text(encoding="utf-8")
    assert data_text == godot_text

    def _reject_float(raw: str) -> None:
        raise AssertionError(f"JSON 禁止出現浮點數: {raw}")

    doc = json.loads(data_text, parse_float=_reject_float)
    assert set(doc["templates"].keys()) == {"DeepBay_SW", "DeepBay_SE", "ShallowRiver_SW"}


def test_cross_seawall_dock_shipyard_and_integrity_rules() -> None:
    cat = _load_catalog()

    for tid in ("DeepBay_SW", "ShallowRiver_SW", "DeepBay_SE"):
        tpl = cat.templates[tid]
        st = PortCityGridState(f"test_{tid}", tpl, WALL_STAGE_INNER, CityGridRules())
        chk = st.verify_integrity()
        assert chk["ok"], f"{tid} verify_integrity 失敗: {chk['errors']}"

        dock = st.get_building_by_id("bldg_dock")
        shipyard = st.get_building_by_id("bldg_shipyard")
        assert dock is not None and shipyard is not None
        assert (dock.w, dock.h) == (3, 3)
        assert (shipyard.w, shipyard.h) == (3, 3)

        if tid == "DeepBay_SE":
            assert (dock.gx, dock.gy) == (61, 41)
            assert (shipyard.gx, shipyard.gy) == (61, 32)
        else:
            assert (dock.gx, dock.gy) == (41, 61)
            assert (shipyard.gx, shipyard.gy) == (32, 61)

        for b in (dock, shipyard):
            quay_cnt = 0
            water_cnt = 0
            for dy in range(b.h):
                for dx in range(b.w):
                    c = (b.gx + dx, b.gy + dy)
                    if c in tpl.quay_cells:
                        quay_cnt += 1
                    if c in tpl.water_cells:
                        water_cnt += 1
            assert quay_cnt == 3, f"{tid} {b.building_id} 應佔 1 列駁岸 (3 格), got {quay_cnt}"
            assert water_cnt == 6, f"{tid} {b.building_id} 應佔 2 列近海 (6 格), got {water_cnt}"

        # 一般建築嚴禁踩到駁岸或水域（is_cell_blocked_for_building 與 verify_integrity 皆拒）
        if tpl.water_axis == "gy":
            assert st.is_cell_blocked_for_building(20, tpl.quay_index) == "quay"
            assert st.is_cell_blocked_for_building(20, tpl.water_min_index) == "water"
            bad_quay = GridBuilding("bad_q", "housing", "h", 20, tpl.quay_index - 1, 2, 2)
            bad_deep_dock = GridBuilding("bad_d", "dock", "d", 20, tpl.water_min_index, 3, 3)
        else:
            assert st.is_cell_blocked_for_building(tpl.quay_index, 20) == "quay"
            assert st.is_cell_blocked_for_building(tpl.water_min_index, 20) == "water"
            bad_quay = GridBuilding("bad_q", "housing", "h", tpl.quay_index - 1, 20, 2, 2)
            bad_deep_dock = GridBuilding("bad_d", "dock", "d", tpl.water_min_index, 20, 3, 3)

        st._register_building(bad_quay)
        chk_q = st.verify_integrity()
        assert not chk_q["ok"]
        assert any("bad_q: in_quay" in e for e in chk_q["errors"])
        st._unregister_building("bad_q")

        st._register_building(bad_deep_dock)
        chk_d = st.verify_integrity()
        assert not chk_d["ok"]
        assert any("bad_d: in_water" in e for e in chk_d["errors"])


def test_initial_roads_ward_aligned_no_2x2_or_parallel_double_roads() -> None:
    cat = _load_catalog()

    sw_tpl = cat.templates["DeepBay_SW"]
    sw_roads = {(int(r["gx"]), int(r["gy"])) for r in sw_tpl.initial_roads}

    # 主幹道與內城巷道精確座標驗證
    assert (40, 32) in sw_roads and (40, 22) in sw_roads
    assert (30, 50) in sw_roads and (55, 50) in sw_roads
    assert (22, 50) in sw_roads and (60, 50) in sw_roads
    assert (35, 36) in sw_roads and (45, 36) in sw_roads and (45, 41) in sw_roads
    assert all((gx, 60) in sw_roads for gx in range(31, 55))
    assert all((gx, 57) in sw_roads for gx in range(31, 55))
    # 舊雙軌路與舊主幹應已清除
    assert (44, 40) not in sw_roads
    assert (42, 38) not in sw_roads
    assert (42, 46) not in sw_roads
    assert (42, 58) not in sw_roads

    # 檢驗 3 張模板皆無 2×2 純道路方塊與同軸並排雙軌路
    for tid in ("DeepBay_SW", "ShallowRiver_SW", "DeepBay_SE"):
        tpl = cat.templates[tid]
        roads = {(int(r["gx"]), int(r["gy"])) for r in tpl.initial_roads}
        for rx, ry in sorted(roads):
            # 不可存在 2×2 純道路方塊
            assert not (
                (rx + 1, ry) in roads and (rx, ry + 1) in roads and (rx + 1, ry + 1) in roads
            ), f"{tid} 發現 2×2 道路方塊於 ({rx},{ry})"
            # 水平並排雙軌檢查：若本格屬於水平連續段，正下方不可同為水平連續段
            if (rx + 1, ry) in roads:
                assert not (
                    (rx, ry + 1) in roads and (rx + 1, ry + 1) in roads
                ), f"{tid} 發現水平並排雙軌路於 ({rx},{ry})"
            # 垂直並排雙軌檢查：若本格屬於垂直連續段，正右方不可同為垂直連續段
            if (rx, ry + 1) in roads:
                assert not (
                    (rx + 1, ry) in roads and (rx + 1, ry + 1) in roads
                ), f"{tid} 發現垂直並排雙軌路於 ({rx},{ry})"

    # 動態 _would_create_parallel_road 驗證：SW 擋並排、允許垂直交叉
    st = PortCityGridState("hongkong", sw_tpl, WALL_STAGE_INNER, CityGridRules())
    assert st._would_create_parallel_road(36, 40, axis="v")
    assert st._would_create_parallel_road(32, 59, axis="h")
    # 在 SE，gx=36 為主路，動態試圖在 gx=37 鋪設垂直邊界巷應被攔截
    se_tpl = cat.templates["DeepBay_SE"]
    st_se = PortCityGridState("se_test", se_tpl, WALL_STAGE_INNER, CityGridRules())
    assert st_se._would_create_parallel_road(37, 40, axis="v")


def test_prune_dead_end_road_stubs_preserves_trunks_gates_and_buildings() -> None:
    cat = _load_catalog()
    tpl = cat.templates["DeepBay_SW"]
    st = PortCityGridState("hongkong", tpl, WALL_STAGE_INNER, CityGridRules())

    # 先放一棟建築並加入一格緊鄰實際建築的動態短道（必須保留）
    b = st.place_building("h_stub_keep", "housing", "h", "city", gx=10, gy=20, w=2, h=2)
    assert b is not None
    adj_cell = (10, 22)
    assert adj_cell not in st._initial_road_cells
    st.roads[adj_cell] = "suburb"

    # 1. 加入與所有建築、城門無鄰接的動態盲腸路鏈 (12, 10) -> (12, 11) -> (12, 12)
    st.roads[(12, 10)] = "suburb"
    st.roads[(12, 11)] = "suburb"
    st.roads[(12, 12)] = "suburb"
    # 2. 加入與既有幹道 (65, 50) 相連但未觸及任何建築／城門的 2 格動態死巷 (65, 49) -> (65, 48)
    assert (65, 49) not in st.roads and (65, 48) not in st.roads
    st.roads[(65, 49)] = "suburb"
    st.roads[(65, 48)] = "suburb"

    base_trunks = set(st._initial_road_cells)
    assert base_trunks & set(tpl.gate_pass_cells())
    removed = st._prune_dead_end_road_stubs()
    assert removed >= 5
    for dead in ((12, 10), (12, 11), (12, 12), (65, 48), (65, 49)):
        assert dead not in st.roads
    assert adj_cell in st.roads
    assert base_trunks.issubset(set(st.roads.keys()))

    # 3. 驗證 place_building 亦會自動修剪既有的動態死巷
    st.roads[(12, 10)] = "suburb"
    b2 = st.place_building("h_stub_auto", "housing", "h", "city", gx=16, gy=20, w=2, h=2)
    assert b2 is not None
    assert (12, 10) not in st.roads


def test_zone_b_ward_center_uniform_location_score_at_inner_wall_stage() -> None:
    cat = _load_catalog()
    rules = CityGridRules()

    for tid in ("DeepBay_SW", "DeepBay_SE"):
        tpl = cat.templates[tid]
        # 收集所有在 zone_b 的細胞，按所屬 4×6 里坊原點分組
        ward_scores: dict[tuple[int, int], set[int]] = {}
        for gy in range(tpl.zone_b_rect["gy_min"], tpl.zone_b_rect["gy_max"] + 1):
            for gx in range(tpl.zone_b_rect["gx_min"], tpl.zone_b_rect["gx_max"] + 1):
                if zone_of_cell(tpl, gx, gy) != ZONE_B:
                    continue
                wo = ward_origin_for_tpl(tpl, gx, gy)
                sc = location_score_for_cell(tpl, WALL_STAGE_INNER, gx, gy, rules)
                ward_scores.setdefault(wo, set()).add(sc)

        assert ward_scores, f"{tid} 應至少有一個 ZONE_B 里坊"
        distinct_scores: set[int] = set()
        for wo, scs in ward_scores.items():
            assert len(scs) == 1, f"{tid} 里坊 {wo} 內出現不一致地段分: {scs}"
            distinct_scores |= scs
        # 外環必同時存在中圈（60）與郊圈（40）兩種分級
        assert distinct_scores == {rules.zone_score_outer, rules.zone_score_suburb}


def test_module_d_primitives_remove_building_workshop_and_fixed_coords() -> None:
    cat = _load_catalog()
    tpl = cat.templates["DeepBay_SW"]
    st = PortCityGridState("hongkong", tpl, WALL_STAGE_INNER, CityGridRules())

    b = st.place_building(
        "ws_rebuild_old",
        "workshop",
        "ws_tea",
        owner_id="rival_1",
        good_id="tea",
        tier=1,
        variant=2,
        gx=46,
        gy=37,
        w=2,
        h=2,
        facing="SE",
    )
    assert b is not None
    assert st.get_building_by_id("ws_rebuild_old") is b
    assert st.find_building_by_sub_id("ws_tea") is b
    assert st.remove_building("nonexistent") is None

    removed_meta = st.remove_building("ws_rebuild_old")
    assert removed_meta == {
        "building_id": "ws_rebuild_old",
        "kind": "workshop",
        "sub_id": "ws_tea",
        "gx": 46,
        "gy": 37,
        "w": 2,
        "h": 2,
        "facing": "SE",
        "good_id": "tea",
        "tier": 1,
        "variant": 2,
        "owner_id": "rival_1",
    }
    assert st.get_building_by_id("ws_rebuild_old") is None
    assert st.find_building_by_sub_id("ws_tea") is None
    # 原座標釋放後應可立即重用
    assert st.is_cell_blocked_for_building(46, 37) is None

    # CityExpansionConfig 新欄位預設與邊界檢驗
    cfg = _make_sample_expansion_config()
    assert cfg.workshop_rebuild_enabled is True
    assert cfg.workshop_rebuild_cash_cost_multiplier == Fraction(1, 1)
    assert cfg.workshop_rebuild_cooldown_days == 90
    assert cfg.workshop_rebuild_loss_window_days == 30
    assert cfg.workshop_rebuild_ai_material_buffer_multiplier == Fraction(2, 1)
    with pytest.raises(ValueError):
        _make_sample_expansion_config(workshop_rebuild_loss_window_days=0)
    with pytest.raises(ValueError):
        _make_sample_expansion_config(workshop_rebuild_cooldown_days=-1)

    # remove_workshop：0 人口漂移、失業人口精確增加 active_workers、損益歷史清空
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42, rival_count=0)
    world = built.world
    hk = world.get_city("hongkong")
    target_ws = next(ws for ws in hk.workshops if ws.active_workers > 0)
    ws_class = target_ws.worker_class
    pop_before = dict(hk.populations)
    employed_before = sum(
        w.active_workers for w in hk.workshops if w.worker_class == ws_class
    )
    unemployed_before = pop_before[ws_class] - employed_before
    hk._workshop_daily_ebitda_history.setdefault(target_ws.workshop_id, hk._workshop_daily_ebitda_history.get(target_ws.workshop_id, None) or __import__("collections").deque()).append(-500)

    assert hk.remove_workshop("missing_ws") is None
    rem_ws = hk.remove_workshop(target_ws.workshop_id)
    assert rem_ws is not None and rem_ws.workshop_id == target_ws.workshop_id
    assert dict(hk.populations) == pop_before
    employed_after = sum(
        w.active_workers for w in hk.workshops if w.worker_class == ws_class
    )
    unemployed_after = hk.populations[ws_class] - employed_after
    assert unemployed_after - unemployed_before == target_ws.active_workers
    assert target_ws.workshop_id not in hk._workshop_daily_ebitda_history

    # ConstructionProject 固定座標欄位與預設回退（使用已注資之 PLAYER 帳戶避開 CITY_GATE 0 餘額攔截）
    from silver_sim.warehouse import WarehouseId, WarehouseOwnerType

    m_scale = world.config.money_scale
    q_scale = world.config.qty_scale
    player_acct = AccountId(AccountType.PLAYER, "p_g38_rebuild_test")
    world.ledger.register_account(player_acct, Money.from_whole(10000, m_scale))
    p_wid = WarehouseId(WarehouseOwnerType.PLAYER, "hongkong", "p_g38_rebuild_test")
    player_wh = hk.warehouse_registry.create_warehouse(p_wid)
    proj_fixed = hk.start_workshop_construction(
        owner_account=player_acct,
        owner_warehouse=player_wh,
        worker_class=ResidentClass.POOR,
        max_workers=10,
        output_good_id="tea",
        full_output_qty=Quantity.from_whole(10, q_scale),
        full_input_demands=(),
        required_materials={"timber": Quantity.from_whole(1, q_scale)},
        base_prices={"timber": Fraction(10, 1)},
        total_build_days=3,
        cash_cost=Money.from_whole(0, m_scale),
        project_id="proj_g38_fixed_test",
        workshop_id="ws_g38_fixed_test",
        fixed_gx=46,
        fixed_gy=37,
        fixed_facing="se",
    )
    assert isinstance(proj_fixed, ConstructionProject)
    assert proj_fixed.fixed_gx == 46
    assert proj_fixed.fixed_gy == 37
    assert proj_fixed.fixed_facing == "SE"

    proj_default = hk.start_workshop_construction(
        owner_account=player_acct,
        owner_warehouse=player_wh,
        worker_class=ResidentClass.POOR,
        max_workers=10,
        output_good_id="tea",
        full_output_qty=Quantity.from_whole(10, q_scale),
        full_input_demands=(),
        required_materials={"timber": Quantity.from_whole(1, q_scale)},
        base_prices={"timber": Fraction(10, 1)},
        total_build_days=3,
        cash_cost=Money.from_whole(0, m_scale),
        project_id="proj_g38_default_test",
        workshop_id="ws_g38_default_test",
    )
    assert proj_default.fixed_gx is None
    assert proj_default.fixed_gy is None
    assert proj_default.fixed_facing == ""

    # 舊存檔結構缺少 fixed_* 時，dataclass replace/預設語意保持相容
    legacy_like = replace(proj_fixed)
    assert legacy_like.fixed_gx == 46
    with pytest.raises(ValueError):
        hk.start_workshop_construction(
            owner_account=player_acct,
            owner_warehouse=player_wh,
            worker_class=ResidentClass.POOR,
            max_workers=10,
            output_good_id="tea",
            full_output_qty=Quantity.from_whole(10, q_scale),
            full_input_demands=(),
            required_materials={"timber": Quantity.from_whole(1, q_scale)},
            base_prices={"timber": Fraction(10, 1)},
            total_build_days=3,
            cash_cost=Money.from_whole(0, m_scale),
            project_id="proj_g38_bad_fixed",
            workshop_id="ws_g38_bad_fixed",
            fixed_gx=46,
            fixed_gy=None,
        )
