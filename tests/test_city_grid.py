"""G17A 實體棋盤、6 棟封閉里坊選址、三態工坊政策、免費 A* 鋪路與三階段築城測試。"""

from __future__ import annotations

import json
from pathlib import Path

from silver_sim.city_grid import (
    CityGridCatalog,
    CityGridRules,
    PortCityGridState,
    ROAD_BLUESTONE,
    ROAD_SUBURB,
    WALL_STAGE_INNER,
    WALL_STAGE_NONE,
    WALL_STAGE_OUTER,
    ZONE_A,
    ZONE_B,
    ZONE_C,
    location_score_for_cell,
    zone_of_cell,
)

ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = ROOT / "data"


def _load_catalog() -> CityGridCatalog:
    return CityGridCatalog.load_from_path(DATA_DIR / "city_grid_templates.json")


def test_city_grid_templates_zero_float_and_mirror_identical() -> None:
    p1 = DATA_DIR / "city_grid_templates.json"
    p2 = ROOT / "godot" / "config" / "city_grid_templates.json"
    assert p1.read_text(encoding="utf-8") == p2.read_text(encoding="utf-8")

    def reject_float(raw: str) -> None:
        raise AssertionError(f"JSON float disallowed: {raw}")

    doc = json.loads(p1.read_text(encoding="utf-8"), parse_float=reject_float)
    assert len(doc["port_template_map"]) == 18
    assert len(doc["workshop_asset_by_good"]) == 20
    assert set(doc["templates"].keys()) == {"DeepBay_SW", "DeepBay_SE", "ShallowRiver_SW"}


def test_all_18_ports_valid_placement_and_road_connectivity() -> None:
    cat = _load_catalog()
    wm = json.loads((DATA_DIR / "world_map.json").read_text(encoding="utf-8"))
    for c in wm["cities"]:
        cid = c["city_id"]
        h_specs = [{"building_id": h["building_id"], "ring_id": h.get("ring_id", "")} for h in c["housing_buildings"]]
        w_specs = [
            {
                "workshop_id": w["workshop_id"],
                "recipe_id": w.get("recipe_id", ""),
                "good_id": w.get("recipe_id", "").replace("make_", ""),
                "tier": 1,
            }
            for w in c["workshops"]
        ]
        st = PortCityGridState.rebuild_from_city_entities(cid, cat, h_specs, w_specs)
        chk = st.verify_integrity()
        assert chk["ok"], f"{cid} integrity failed: {chk['errors']}"
        assert st.max_contiguous_building_span() <= 8


def test_24_plus_ai_buildings_respect_6_house_ward_anti_snake_limit() -> None:
    cat = _load_catalog()
    tpl, _ = cat.template_for_port("hongkong")
    rules = CityGridRules(workshop_zone_policy="all_zones", max_block_span_cells=6, max_suburb_industrial_span_cells=8)
    st = PortCityGridState("hongkong", tpl, WALL_STAGE_NONE, rules=rules)

    for i in range(18):
        b = st.place_building(f"h_{i:02d}", "housing", "city_inner", "city", variant=(i % 3) + 1)
        assert b is not None, f"Failed to place housing {i}"
    for i in range(10):
        w = st.place_building(f"w_{i:02d}", "workshop", "tea", "city", good_id="tea", tier=1)
        assert w is not None, f"Failed to place workshop {i}"

    chk = st.verify_integrity()
    assert chk["ok"], chk["errors"]
    # Max contiguous run must NEVER exceed 8 (6 inside walls / 8 suburb industrial)
    assert st.max_contiguous_building_span() <= 8
    # Verify construction site -> in-place completion keeps exact (gx, gy)
    site = st.place_construction_site("job_99", "housing", "h_job_99", "player_1")
    assert site is not None
    sx, sy = site.gx, site.gy
    done = st.complete_construction_site("job_99", "h_job_99")
    assert done is not None
    assert (done.gx, done.gy) == (sx, sy)
    assert done.kind == "housing"


def test_workshop_zone_policy_three_modes() -> None:
    cat = _load_catalog()
    tpl, _ = cat.template_for_port("hongkong")
    st = PortCityGridState("hongkong", tpl, WALL_STAGE_INNER, CityGridRules())

    # Pick a clean land cell in zone_a (inside inner wall)
    za_slot = None
    for gy in range(tpl.zone_a_rect["gy_min"], tpl.zone_a_rect["gy_max"] - 1):
        for gx in range(tpl.zone_a_rect["gx_min"], tpl.zone_a_rect["gx_max"] - 1):
            p = st.plan_building_placement("housing", "", gx, gy, 2, 2, policy_override="all_zones")
            if p.ok and zone_of_cell(tpl, gx, gy) == ZONE_A:
                za_slot = (gx, gy)
                break
        if za_slot is not None:
            break
    assert za_slot is not None
    gx, gy = za_slot

    # 1. all_zones allows heavy workshop (ore) inside zone_a
    p_all = st.plan_building_placement("workshop", "ore", gx, gy, 2, 2, good_id="ore", policy_override="all_zones")
    assert p_all.ok

    # 2. split_by_industry allows light good (tea/silk) inside zone_a, denies heavy (ore)
    p_light = st.plan_building_placement("workshop", "silk", gx, gy, 2, 2, good_id="silk", policy_override="split_by_industry")
    p_heavy = st.plan_building_placement("workshop", "ore", gx, gy, 2, 2, good_id="ore", policy_override="split_by_industry")
    assert p_light.ok
    assert not p_heavy.ok and p_heavy.error == "workshop_zone_policy_denied"

    # 3. outside_walls_only denies ALL workshops inside zone_a
    p_out = st.plan_building_placement("workshop", "silk", gx, gy, 2, 2, good_id="silk", policy_override="outside_walls_only")
    assert not p_out.ok and p_out.error == "workshop_zone_policy_denied"


def test_wall_stages_0_to_1_to_2_location_scores_roads_and_roundtrip() -> None:
    cat = _load_catalog()
    tpl, _ = cat.template_for_port("hongkong")
    rules = CityGridRules()
    st = PortCityGridState("hongkong", tpl, WALL_STAGE_NONE, rules=rules)

    # Verify a cell in zone_a (far corner from plaza) and a cell in zone_b (far from inner gate)
    za_far = (19, 24)
    zb_far = (15, 15)
    zc_pt = (10, 10)
    assert zone_of_cell(tpl, *za_far) == ZONE_A
    assert zone_of_cell(tpl, *zb_far) == ZONE_B
    assert zone_of_cell(tpl, *zc_pt) == ZONE_C

    assert location_score_for_cell(tpl, WALL_STAGE_NONE, *za_far, rules) == 60
    assert location_score_for_cell(tpl, WALL_STAGE_NONE, *zb_far, rules) == 40
    assert location_score_for_cell(tpl, WALL_STAGE_NONE, *zc_pt, rules) == 40

    # Place real housing in zone_a and zone_b
    hb_a = st.place_building("hb_a", "housing", "", "city", gx=za_far[0], gy=za_far[1])
    hb_b = st.place_building("hb_b", "housing", "", "city", gx=zb_far[0], gy=zb_far[1])
    assert hb_a is not None and hb_b is not None
    assert hb_a.location_score == 60
    assert hb_b.location_score == 40

    # Stage 0 -> 1 (inner wall): zone_a promotes 60 -> 100!
    r1 = st.upgrade_wall_stage(WALL_STAGE_INNER)
    assert st.wall_stage == WALL_STAGE_INNER
    assert r1["housing_score_updates"]["hb_a"] == 100
    assert r1["housing_score_updates"]["hb_b"] == 40
    assert "Res_Inner" in st.buildings["hb_a"].asset_key

    # Stage 1 -> 2 (outer wall): zone_a stays 100, zone_b promotes 40 -> 60, suburb roads -> bluestone!
    r2 = st.upgrade_wall_stage(WALL_STAGE_OUTER)
    assert st.wall_stage == WALL_STAGE_OUTER
    assert r2["housing_score_updates"]["hb_a"] == 100
    assert r2["housing_score_updates"]["hb_b"] == 60
    assert "Res_Outer" in st.buildings["hb_b"].asset_key
    assert r2["upgraded_roads"] > 0
    # Confirm inner wall cells untouched and zone_b road upgraded
    assert st.roads[(26, 16)] == ROAD_BLUESTONE
    assert st.roads[(26, 11)] == ROAD_SUBURB

    # Export / restore roundtrip 100% identical
    snap = st.export_state()
    st2 = PortCityGridState.restore_state(snap, cat, rules)
    assert st2.export_state() == snap
