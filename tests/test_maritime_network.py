"""雙層海道拓撲與空間桶槽（MaritimeNetwork）單元測試（Stage 1 / G9A）。"""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path

from silver_sim.maritime_network import MaritimeNetwork
from silver_sim.sea_chart import RouteNotFoundError, SeaNodeType, VoyageState
from silver_sim.world_data import build_world_from_data, load_world_data

DATA_DIR = Path(__file__).resolve().parent.parent / "data"


def test_stage1_world_map_topology_and_track_points() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    mn: MaritimeNetwork = built.maritime_network
    chart = built.sea_chart

    assert len(chart.list_port_ids()) == 18
    assert len(chart.list_waypoint_ids()) == 13
    assert len(bundle.world_map.nodes) == 31
    assert len(bundle.world_map.lanes) == 59
    assert all(
        n.node_type in (SeaNodeType.PORT, SeaNodeType.CHOKEPOINT)
        for n in bundle.world_map.nodes
    )
    interior = mn.total_track_point_count(interior_only=True)
    assert 400 <= interior <= 460
    assert mn.total_buckets > interior

    # 所有 18 港全對全 O(1) 路由表連通
    ports = chart.list_port_ids()
    for p1 in ports:
        for p2 in ports:
            if p1 == p2:
                assert mn.shortest_distance_cells_int(p1, p2) == 0
                continue
            r = mn.shortest_route_fast(p1, p2)
            assert r.origin_port_id == p1
            assert r.destination_port_id == p2
            assert r.total_distance_cells > 0
            assert mn.shortest_distance_cells_int(p1, p2) == int(r.total_distance_cells)


def test_malacca_single_bottleneck_and_blockade_detour() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    mn: MaritimeNetwork = built.maritime_network

    # 亞齊至巴達維亞必經麻六甲與龍牙門
    route = mn.shortest_route_fast("aceh", "batavia")
    assert "melaka" in route.node_path
    assert "cp_malacca_w" in route.node_path
    assert "cp_longyamen" in route.node_path

    # 封鎖台灣海峽：香港至寧波必須改繞呂宋或他道（仍連通但水程變長）
    direct = mn.shortest_route_fast("hongkong", "ningbo")
    mn.rebuild_routing_table({"cp_tw_strait"})
    detour = mn.shortest_route_fast("hongkong", "ningbo")
    assert "cp_tw_strait" not in detour.node_path
    assert detour.total_distance_cells >= direct.total_distance_cells

    # 封鎖馬六甲海峽：亞齊完全斷航
    mn.rebuild_routing_table({"cp_malacca_w"})
    try:
        mn.shortest_route_fast("aceh", "batavia")
        raise AssertionError("Expected RouteNotFoundError when cp_malacca_w is blocked")
    except RouteNotFoundError:
        pass
    assert mn.shortest_distance_cells_int("aceh", "batavia") is None

    # 解除封鎖恢復
    mn.rebuild_routing_table()
    assert mn.shortest_distance_cells_int("aceh", "batavia") is not None


def test_shift_click_waypoint_route_and_wear_categories() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    mn: MaritimeNetwork = built.maritime_network

    direct = mn.shortest_route_fast("hongkong", "nagasaki")
    via_kuro = mn.route_via_waypoints("hongkong", "nagasaki", ["cp_kuroshio"])
    assert "cp_kuroshio" in via_kuro.node_path
    assert via_kuro.total_distance_cells > direct.total_distance_cells

    # 檢查近岸 vs 外洋損耗倍率區分
    cats = {l.lane_category: l.sea_condition_wear_mult for l in bundle.world_map.lanes}
    assert cats["coastal"] == Fraction(1, 1)
    assert cats["open_sea"] == Fraction(6, 5)
    assert cats["chokepoint_strait"] == Fraction(1, 1)


def test_discrete_dot_mapping_and_spatial_buckets() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    mn: MaritimeNetwork = built.maritime_network
    route = mn.shortest_route_fast("hongkong", "yuegang")
    seg = route.segments[0]
    loc0 = mn.locate_on_segment(seg, 0, 1000)
    loc_mid = mn.locate_on_segment(seg, 500, 1000)
    loc_end = mn.locate_on_segment(seg, 1000, 1000)
    assert loc0.dot_idx == 0
    assert 0 <= loc_mid.dot_idx <= loc_end.dot_idx
    assert loc0.bucket_id > 0

    mn.register_fleet_bucket("fl_a", loc0.bucket_id)
    assert mn.fleets_in_bucket(loc0.bucket_id) == ("fl_a",)
    mn.register_fleet_bucket("fl_a", loc_end.bucket_id)
    assert mn.fleets_in_bucket(loc0.bucket_id) == ()
    assert mn.fleets_in_bucket(loc_end.bucket_id) == ("fl_a",)
    mn.register_fleet_bucket("fl_a", 0)
    assert mn.fleets_in_bucket(loc_end.bucket_id) == ()

    # VoyageState 推進時會更新 progress_raw 與 dot_idx
    v = VoyageState.start(route, departed_tick=0, speed_cells_per_tick=Fraction(1, 2), min_voyage_ticks=1)
    v2, arrived = v.advance_one_tick(min_voyage_ticks=1)
    assert not arrived and v2 is not None
    assert v2.progress_raw > 0
    assert v2.current_lane_id != ""
