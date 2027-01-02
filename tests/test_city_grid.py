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
    za_far = (31, 33)
    zb_far = (23, 23)
    zc_pt = (15, 15)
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
    # Confirm zone_b road upgraded to bluestone while zone_c stays suburb
    assert st.roads[(40, 26)] == ROAD_BLUESTONE
    assert st.roads[(40, 18)] == ROAD_SUBURB

    # Export / restore roundtrip 100% identical
    snap = st.export_state()
    st2 = PortCityGridState.restore_state(snap, cat, rules)
    assert st2.export_state() == snap


def test_g22_80x40_capacity_berths_and_continuous_wall_rings() -> None:
    cat = _load_catalog()
    assert cat.cols == 74 and cat.rows == 74
    assert cat.sprite_scale_permille == 625
    expected_headings = {
        "DeepBay_SW": "NE",
        "ShallowRiver_SW": "NE",
        "DeepBay_SE": "NW",
    }
    for tid, want_heading in expected_headings.items():
        tpl = cat.templates[tid]
        assert tpl.tile_w == 80 and tpl.tile_h == 40
        assert tpl.iso_step_x == 40 and tpl.iso_step_y == 20
        assert tpl.sprite_scale_permille == 625
        # Berths: 6..8 seats facing land
        assert 6 <= len(tpl.moored_ship_berths) <= 8
        for b in tpl.moored_ship_berths:
            assert b["heading"] == want_heading
            assert b["dir"] == want_heading
        # Continuous wall rings (manhattan step == 1)
        for stage in (WALL_STAGE_INNER, WALL_STAGE_OUTER):
            ring = tpl.wall_ring_cells(stage)
            assert len(ring) >= 50
            assert len(set(ring)) == len(ring)
            for i in range(1, len(ring)):
                d = abs(ring[i][0] - ring[i - 1][0]) + abs(ring[i][1] - ring[i - 1][1])
                assert d == 1, f"{tid} stage {stage} ring broken at {i}: {ring[i-1]} -> {ring[i]}"
            assert tpl.wall_ring_index_of(stage, ring[0][0], ring[0][1]) == 0
            assert tpl.wall_ring_index_of(stage, ring[-1][0], ring[-1][1]) == len(ring) - 1
            assert tpl.wall_ring_index_of(stage, 0, 0) == -1
        # Visible ward 2x2 capacity check (450..540 after v3 cross-seawall dock/road alignment)
        st = PortCityGridState(tid, tpl, WALL_STAGE_OUTER, CityGridRules())
        ox = tpl.ward_phase_x % tpl.ward_period_x
        oy = tpl.ward_phase_y % tpl.ward_period_y
        vis_slots = 0
        for wy in range(oy, tpl.rows - 1, tpl.ward_period_y):
            for wx in range(ox, tpl.cols - 1, tpl.ward_period_x):
                for ri in range(3):
                    for ci in range(2):
                        gx, gy = wx + ci * 2, wy + ri * 2
                        if all(st.is_cell_blocked_for_building(gx + dx, gy + dy) is None for dy in range(2) for dx in range(2)):
                            cx = tpl.origin_x + (gx + 1 - (gy + 1)) * tpl.iso_step_x
                            cy = tpl.origin_y + (gx + 1 + (gy + 1)) * tpl.iso_step_y
                            if 0 <= cx <= 3200 and 0 <= cy <= 2400:
                                vis_slots += 1
        assert 450 <= vis_slots <= 540, f"{tid} vis_slots={vis_slots} out of [450, 540]"


def test_g22_facing_door_astar_flank_fallback_and_legacy_restore() -> None:
    cat = _load_catalog()
    tpl = cat.templates["DeepBay_SW"]
    st = PortCityGridState("test_g22", tpl, WALL_STAGE_NONE, CityGridRules())

    # 1. Explicit SW vs SE door-facing A* connects through preferred front door edge
    # Place isolated slot in open suburb with clear paths both SW and SE
    p_sw = st.plan_building_placement("housing", "", 10, 10, 2, 2, facing="SW")
    p_se = st.plan_building_placement("housing", "", 10, 10, 2, 2, facing="SE")
    assert p_sw.ok and p_sw.facing == "SW" and len(p_sw.auto_road_cells) > 0
    assert p_se.ok and p_se.facing == "SE" and len(p_se.auto_road_cells) > 0
    first_sw = (p_sw.auto_road_cells[0]["gx"], p_sw.auto_road_cells[0]["gy"])
    first_se = (p_se.auto_road_cells[0]["gx"], p_se.auto_road_cells[0]["gy"])
    assert first_sw in set(st.door_adjacent_cells(10, 10, 2, 2, "SW"))
    assert first_se in set(st.door_adjacent_cells(10, 10, 2, 2, "SE"))

    # 2. Diamond / 田-shaped occlusion: block SW & SE front edges completely; must fall back to open flank!
    b_front_sw = st.place_building("blk_sw", "housing", "", "city", gx=10, gy=12, w=2, h=2, facing="SW")
    b_front_se = st.place_building("blk_se", "housing", "", "city", gx=12, gy=10, w=2, h=2, facing="SE")
    assert b_front_sw is not None and b_front_se is not None
    # Remove any auto roads touching (10,10) so we test true flank fallback from blocked doors
    for gx_r in range(8, 15):
        for gy_r in range(8, 15):
            if (gx_r, gy_r) in st.roads:
                del st.roads[(gx_r, gy_r)]
    # Block corner diagonals too around door edges
    p_occ = st.plan_building_placement("housing", "", 10, 10, 2, 2, facing="SW")
    assert p_occ.ok and len(p_occ.auto_road_cells) > 0, "田字遮擋下必須回退至開放側翼鋪路"
    first_occ = (p_occ.auto_road_cells[0]["gx"], p_occ.auto_road_cells[0]["gy"])
    assert first_occ not in set(st.door_adjacent_cells(10, 10, 2, 2, "SW"))

    # 3. AI deterministic auto-facing
    st2 = PortCityGridState("test_auto", tpl, WALL_STAGE_NONE, CityGridRules())
    # Directly adjacent to a road on SW side (gy=50 is road -> building at gy=48 touches SW)
    f_sw = st2.choose_auto_facing(26, 48, 2, 2)
    assert f_sw == "SW"
    # Directly adjacent to a road on SE side (gx=40 is road -> building at gx=38 touches SE)
    f_se = st2.choose_auto_facing(38, 26, 2, 2)
    assert f_se == "SE"

    # 4. Facing persists across construction completion and save/restore; missing facing defaults to SW
    site = st2.place_construction_site("j_rot", "housing", "h_rot", "player_1", gx=10, gy=10, facing="SE")
    assert site is not None and site.facing == "SE"
    done = st2.complete_construction_site("j_rot", "h_rot")
    assert done is not None and done.facing == "SE"
    snap = st2.export_state()
    # Strip facing to simulate legacy v1/v2 save
    for bd in snap["buildings"]:
        if bd["building_id"] == "h_rot":
            bd.pop("facing", None)
    st3 = PortCityGridState.restore_state(snap, cat, CityGridRules())
    assert st3.buildings["h_rot"].facing == "SW"

