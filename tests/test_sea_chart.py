"""測試多城市海圖（港口、海上要衝、固定航道、最短路、不對稱順逆風與逐 tick 航行進度）。"""

from __future__ import annotations

from fractions import Fraction

import pytest

from silver_sim.sea_chart import (
    RouteNotFoundError,
    SeaChart,
    SeaLane,
    SeaNode,
    SeaNodeType,
    VoyageState,
    compute_voyage_ticks,
)


def _sample_chart() -> SeaChart:
    nodes = (
        SeaNode("port_a", SeaNodeType.PORT),
        SeaNode("port_b", SeaNodeType.PORT),
        SeaNode("port_c", SeaNodeType.PORT),
        SeaNode("port_island", SeaNodeType.PORT),  # 孤立不可達港口
        SeaNode("wp_1", SeaNodeType.WAYPOINT),
        SeaNode("wp_2", SeaNodeType.WAYPOINT),
    )
    lanes = (
        *SeaChart.bidirectional_lane("port_a", "wp_1", Fraction(12, 1)),
        *SeaChart.bidirectional_lane("wp_1", "port_b", Fraction(12, 1)),
        *SeaChart.bidirectional_lane("port_b", "port_c", Fraction(15, 1)),
        *SeaChart.bidirectional_lane("port_a", "wp_2", Fraction(20, 1)),
        *SeaChart.bidirectional_lane("wp_2", "port_c", Fraction(20, 1)),
    )
    return SeaChart(nodes=nodes, lanes=lanes)


def test_shortest_route_through_waypoint_and_transit_port() -> None:
    chart = _sample_chart()
    assert chart.list_port_ids() == ("port_a", "port_b", "port_c", "port_island")
    assert chart.list_waypoint_ids() == ("wp_1", "wp_2")

    # port_a -> port_c 兩條路徑：
    # 1) port_a -> wp_1 -> port_b -> port_c = 12 + 12 + 15 = 39 格（經過要衝與過境港）
    # 2) port_a -> wp_2 -> port_c = 20 + 20 = 40 格
    route = chart.shortest_route("port_a", "port_c")
    assert route.total_distance_cells == Fraction(39, 1)
    assert route.node_path == ("port_a", "wp_1", "port_b", "port_c")
    assert len(route.segments) == 3

    # 不可達孤立港口必拋出 RouteNotFoundError
    with pytest.raises(RouteNotFoundError):
        chart.shortest_route("port_a", "port_island")

    # 起終點相同或使用海上要衝當起點必拒絕
    with pytest.raises(ValueError):
        chart.shortest_route("port_a", "port_a")
    with pytest.raises(ValueError):
        chart.shortest_route("wp_1", "port_b")


def test_deterministic_tie_break_and_asymmetric_wind_lanes() -> None:
    nodes = (
        SeaNode("port_start", SeaNodeType.PORT),
        SeaNode("port_end", SeaNodeType.PORT),
        SeaNode("wp_alpha", SeaNodeType.WAYPOINT),
        SeaNode("wp_beta", SeaNodeType.WAYPOINT),
    )
    # 兩條總格數完全同為 20 的路（依路徑字典序 wp_alpha < wp_beta），且逆風返程較遠
    lanes = (
        SeaLane("port_start", "wp_beta", Fraction(10, 1)),
        SeaLane("wp_beta", "port_end", Fraction(10, 1)),
        SeaLane("port_start", "wp_alpha", Fraction(10, 1)),
        SeaLane("wp_alpha", "port_end", Fraction(10, 1)),
        SeaLane("port_end", "wp_alpha", Fraction(18, 1)),
        SeaLane("wp_alpha", "port_start", Fraction(18, 1)),
    )
    chart = SeaChart(nodes=nodes, lanes=lanes)

    out_route = chart.shortest_route("port_start", "port_end")
    back_route = chart.shortest_route("port_end", "port_start")
    assert out_route.total_distance_cells == Fraction(20, 1)
    assert out_route.node_path == ("port_start", "wp_alpha", "port_end")
    assert back_route.total_distance_cells == Fraction(36, 1)


def test_compute_voyage_ticks_and_step_by_step_progress() -> None:
    # 向上取整與最短航程下限驗證
    assert (
        compute_voyage_ticks(
            Fraction(10, 1), Fraction(3, 1), min_voyage_ticks=1
        )
        == 4
    )
    assert (
        compute_voyage_ticks(
            Fraction(1, 2), Fraction(5, 1), min_voyage_ticks=1
        )
        == 1
    )
    assert (
        compute_voyage_ticks(
            Fraction(1, 2), Fraction(5, 1), min_voyage_ticks=2
        )
        == 2
    )

    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("wp_mid", SeaNodeType.WAYPOINT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=(
            *SeaChart.bidirectional_lane("port_a", "wp_mid", Fraction(4, 1)),
            *SeaChart.bidirectional_lane("wp_mid", "port_b", Fraction(6, 1)),
        ),
    )
    route = chart.shortest_route("port_a", "port_b")

    # 總距 10 格（段 0 = 4 格, 段 1 = 6 格），船速 3 格/tick -> 4 tick 靠港
    v = VoyageState.start(
        route,
        departed_tick=0,
        speed_cells_per_tick=Fraction(3, 1),
        min_voyage_ticks=1,
    )
    assert v.remaining_total_cells == Fraction(10, 1)
    assert v.current_segment_index == 0
    assert v.remaining_segment_cells == Fraction(4, 1)
    assert v.eta_ticks == 4

    # Tick 1：前進 3 格，剩 7 格，還在段 0 剩 1 格
    v1, arr1 = v.advance_one_tick(min_voyage_ticks=1)
    assert not arr1 and v1 is not None
    assert v1.remaining_total_cells == Fraction(7, 1)
    assert v1.current_segment_index == 0
    assert v1.remaining_segment_cells == Fraction(1, 1)
    assert v1.eta_ticks == 3

    # Tick 2：前進 3 格（累計 6 格），進入段 1 剩 4 格
    v2, arr2 = v1.advance_one_tick(min_voyage_ticks=1)
    assert not arr2 and v2 is not None
    assert v2.remaining_total_cells == Fraction(4, 1)
    assert v2.current_segment_index == 1
    assert v2.remaining_segment_cells == Fraction(4, 1)
    assert v2.eta_ticks == 2

    # Tick 3：前進 3 格（累計 9 格），段 1 剩 1 格
    v3, arr3 = v2.advance_one_tick(min_voyage_ticks=1)
    assert not arr3 and v3 is not None
    assert v3.remaining_total_cells == Fraction(1, 1)
    assert v3.current_segment_index == 1
    assert v3.remaining_segment_cells == Fraction(1, 1)
    assert v3.eta_ticks == 1

    # Tick 4：靠港抵達
    v4, arr4 = v3.advance_one_tick(min_voyage_ticks=1)
    assert arr4 and v4 is None
