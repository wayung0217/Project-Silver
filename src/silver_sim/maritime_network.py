"""雙層海道拓撲與空間碰撞桶槽子系統（Stage 1 / G9A）。

雙層分離設計：
1. 上層宏觀拓撲圖（Macro Graph）：僅含港口（`port`）與海上要衝（`chokepoint` / `waypoint`），
   載入時預計算純整數 O(1) 全對全最短航路查表，並支援要衝封鎖時重建繞行路由表。
2. 下層微觀步進陣列（Micro Track Array）：每條航道維護 `track_points` 等距水程小航點，
   航行進度以純整數 `progress_raw` 累加，透過單次整數除法 O(1) 映射至 `dot_idx`。
3. 空間碰撞桶槽（Spatial Bucket ID）：每座要衝與每顆 `(lane_id, dot_idx)` 配發唯一整數桶槽 ID，
   每 tick 做 O(1) 登記／移動，供 Stage 2 海戰攔截直接掛載。
"""

from __future__ import annotations

import heapq
from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from fractions import Fraction

from silver_sim.sea_chart import RouteNotFoundError, SeaChart, SeaLane, SeaNodeType, SeaRoute


@dataclass(frozen=True, slots=True)
class MaritimeNetworkConfig:
    """雙層海網設定（皆源自 `data/economy_rules.json`）。"""

    cells_per_track_dot: int = 4
    coastal_wear_multiplier: Fraction = Fraction(1, 1)
    open_sea_wear_multiplier: Fraction = Fraction(6, 5)
    chokepoint_strait_wear_multiplier: Fraction = Fraction(1, 1)
    allow_shallow_ship_on_open_sea: bool = True

    def __post_init__(self) -> None:
        if self.cells_per_track_dot < 1:
            raise ValueError(f"cells_per_track_dot must be >= 1, got {self.cells_per_track_dot}")


@dataclass(frozen=True, slots=True)
class LaneDotLocation:
    """船隊當下位於哪一條航道與哪一顆微觀針路點。"""

    lane_id: str
    dot_idx: int
    total_dots: int
    bucket_id: int
    map_x: int
    map_y: int


class MaritimeNetwork:
    """雙層海道拓撲、預計算 O(1) 路由表與空間桶槽登記器。"""

    def __init__(
        self,
        sea_chart: SeaChart,
        *,
        config: MaritimeNetworkConfig | None = None,
        node_coords: Mapping[str, tuple[int, int]] | None = None,
    ) -> None:
        self._sea_chart = sea_chart
        self._config = config if config is not None else MaritimeNetworkConfig()
        self._node_coords: dict[str, tuple[int, int]] = dict(node_coords or {})

        # 宏觀節點集合
        self._port_ids: tuple[str, ...] = sea_chart.list_port_ids()
        self._chokepoint_ids: tuple[str, ...] = sea_chart.list_waypoint_ids()
        self._all_node_ids: tuple[str, ...] = tuple(
            sorted(set(self._port_ids) | set(self._chokepoint_ids))
        )

        # 建立唯一整數空間桶槽 ID：先配發要衝，再依排序航道與小航點索引配發
        self._chokepoint_bucket_ids: dict[str, int] = {}
        self._lane_dot_buckets: dict[tuple[str, int], int] = {}
        self._lane_track_points: dict[str, tuple[tuple[int, int], ...]] = {}
        self._lane_lookup: dict[tuple[str, str], SeaLane] = {}

        next_bucket = 1
        for cp_id in self._chokepoint_ids:
            self._chokepoint_bucket_ids[cp_id] = next_bucket
            next_bucket += 1

        # 將雙向對邊共用同一組 lane_id 桶槽（避免同一條水道正反向分裂成兩桶）
        seen_canon: set[str] = set()
        for u in self._all_node_ids:
            for lane in sea_chart.neighbors(u):
                self._lane_lookup[(lane.from_node_id, lane.to_node_id)] = lane
                canon_id = lane.lane_id or f"{min(lane.from_node_id, lane.to_node_id)}__{max(lane.from_node_id, lane.to_node_id)}"
                if lane.track_points:
                    self._lane_track_points[(lane.from_node_id, lane.to_node_id)] = lane.track_points
                else:
                    p_u = self._node_coords.get(lane.from_node_id, (0, 0))
                    p_v = self._node_coords.get(lane.to_node_id, (0, 0))
                    self._lane_track_points[(lane.from_node_id, lane.to_node_id)] = (p_u, p_v)
                if canon_id not in seen_canon:
                    seen_canon.add(canon_id)
                    pts = self._lane_track_points[(lane.from_node_id, lane.to_node_id)]
                    n_dots = max(2, len(pts))
                    for d_idx in range(n_dots):
                        self._lane_dot_buckets[(canon_id, d_idx)] = next_bucket
                        next_bucket += 1

        self._total_buckets = next_bucket - 1

        # 空間桶槽 O(1) 追蹤表：fleet_id -> bucket_id，bucket_id -> set[fleet_id]
        self._fleet_bucket: dict[str, int] = {}
        self._bucket_fleets: dict[int, set[str]] = {}

        # 要衝封鎖集合與預計算全對全路由查表
        self._blocked_chokepoints: frozenset[str] = frozenset()
        self._route_table: dict[tuple[str, str], SeaRoute] = {}
        self._distance_table_int: dict[tuple[str, str], int] = {}
        self.rebuild_routing_table(frozenset())

    @property
    def sea_chart(self) -> SeaChart:
        return self._sea_chart

    @property
    def config(self) -> MaritimeNetworkConfig:
        return self._config

    @property
    def blocked_chokepoints(self) -> frozenset[str]:
        return self._blocked_chokepoints

    @property
    def total_buckets(self) -> int:
        return self._total_buckets

    def total_track_point_count(self, *, interior_only: bool = False) -> int:
        """統計所有無向航道之 `track_points` 數量。"""
        seen: set[str] = set()
        total = 0
        for (u, v), lane in self._lane_lookup.items():
            canon_id = lane.lane_id or f"{min(u, v)}__{max(u, v)}"
            if canon_id in seen:
                continue
            seen.add(canon_id)
            pts = self._lane_track_points.get((u, v), ())
            total += max(0, len(pts) - 2) if interior_only else len(pts)
        return total

    def rebuild_routing_table(self, blocked_chokepoints: Iterable[str] = ()) -> None:
        """預計算純整數 O(1) 全節點（港口＋海上要衝，31×31）最短航路表；要衝遭封鎖時禁作中轉與終點，但允許已停駐封鎖起點向外撤離。"""
        blocked = frozenset(cp for cp in blocked_chokepoints if cp in self._chokepoint_bucket_ids)
        self._blocked_chokepoints = blocked
        new_routes: dict[tuple[str, str], SeaRoute] = {}
        new_dists: dict[tuple[str, str], int] = {}

        for origin in self._all_node_ids:
            # 確定性 Dijkstra（距離為 Fraction，轉存整數格距供快查）
            # 若 origin 本身位於封鎖要衝，仍從 origin 展開鄰邊允許向外撤離；
            # nxt in blocked 統一禁止踏入封鎖節點作為中轉或終點。
            best: dict[str, tuple[Fraction, tuple[str, ...]]] = {
                origin: (Fraction(0, 1), (origin,))
            }
            heap: list[tuple[Fraction, tuple[str, ...], str]] = [
                (Fraction(0, 1), (origin,), origin)
            ]
            while heap:
                dist, path, curr = heapq.heappop(heap)
                if (dist, path) > best[curr]:
                    continue
                for lane in self._sea_chart.neighbors(curr):
                    nxt = lane.to_node_id
                    if nxt in blocked:
                        continue
                    nxt_dist = dist + lane.distance_cells
                    nxt_path = path + (nxt,)
                    nxt_key = (nxt_dist, nxt_path)
                    prev = best.get(nxt)
                    if prev is None or nxt_key < prev:
                        best[nxt] = nxt_key
                        heapq.heappush(heap, (nxt_dist, nxt_path, nxt))

            for dest in self._all_node_ids:
                if dest == origin or dest in blocked:
                    continue
                entry = best.get(dest)
                if entry is None:
                    continue
                dist, path = entry
                segs = tuple(
                    self._lane_lookup[(path[i], path[i + 1])]
                    for i in range(len(path) - 1)
                )
                new_routes[(origin, dest)] = SeaRoute(
                    origin_port_id=origin,
                    destination_port_id=dest,
                    segments=segs,
                    node_path=path,
                    total_distance_cells=dist,
                )
                # 整數格距（若為整數直接取分子）
                new_dists[(origin, dest)] = dist.numerator // dist.denominator

        self._route_table = new_routes
        self._distance_table_int = new_dists

    def shortest_route_fast(self, origin_port_id: str, destination_port_id: str) -> SeaRoute:
        """O(1) 查表取得任意兩宏觀節點（港口或要衝，31×31）間最短安全航路。"""
        route = self._route_table.get((origin_port_id, destination_port_id))
        if route is not None:
            return route
        if origin_port_id == destination_port_id:
            raise ValueError(
                f"Origin and destination node must differ: {origin_port_id!r}"
            )
        if self._blocked_chokepoints:
            raise RouteNotFoundError(
                f"No unblocked route from {origin_port_id!r} to {destination_port_id!r} "
                f"(blocked={sorted(self._blocked_chokepoints)})"
            )
        if not self._sea_chart.is_port(origin_port_id) or not self._sea_chart.is_port(
            destination_port_id
        ):
            return self._shortest_between_any_nodes(origin_port_id, destination_port_id)
        return self._sea_chart.shortest_route(origin_port_id, destination_port_id)

    def shortest_distance_cells_int(self, origin_port_id: str, destination_port_id: str) -> int | None:
        """O(1) 回傳任意兩宏觀節點最短水程整數格數（封鎖斷航時回傳 None）。"""
        if origin_port_id == destination_port_id:
            return 0
        return self._distance_table_int.get((origin_port_id, destination_port_id))

    def _shortest_between_any_nodes(self, start_id: str, end_id: str) -> SeaRoute:
        """計算任意兩宏觀節點（港口或要衝）之間的最短路（排除封鎖要衝，允許自封鎖起點撤離）。"""
        if start_id == end_id:
            raise ValueError(f"Start and end nodes must differ: {start_id!r}")
        if end_id in self._blocked_chokepoints:
            raise RouteNotFoundError(f"Destination node is blocked: {end_id!r}")
        best: dict[str, tuple[Fraction, tuple[str, ...]]] = {
            start_id: (Fraction(0, 1), (start_id,))
        }
        heap: list[tuple[Fraction, tuple[str, ...], str]] = [
            (Fraction(0, 1), (start_id,), start_id)
        ]
        while heap:
            dist, path, curr = heapq.heappop(heap)
            if (dist, path) > best[curr]:
                continue
            if curr == end_id:
                segs = tuple(
                    self._lane_lookup[(path[i], path[i + 1])]
                    for i in range(len(path) - 1)
                )
                return SeaRoute(
                    origin_port_id=start_id,
                    destination_port_id=end_id,
                    segments=segs,
                    node_path=path,
                    total_distance_cells=dist,
                )
            for lane in self._sea_chart.neighbors(curr):
                nxt = lane.to_node_id
                if nxt in self._blocked_chokepoints:
                    continue
                nxt_dist = dist + lane.distance_cells
                nxt_path = path + (nxt,)
                prev = best.get(nxt)
                if prev is None or (nxt_dist, nxt_path) < prev:
                    best[nxt] = (nxt_dist, nxt_path)
                    heapq.heappush(heap, (nxt_dist, nxt_path, nxt))
        raise RouteNotFoundError(f"No route from {start_id!r} to {end_id!r}")

    def route_via_waypoints(
        self,
        origin_port_id: str,
        destination_port_id: str,
        waypoints: Iterable[str],
    ) -> SeaRoute:
        """支援玩家 Shift 點擊中繼要衝指定繞行路線（各段走 O(1) 31×31 查表）。"""
        wp_list = [wp for wp in waypoints if wp and wp != origin_port_id and wp != destination_port_id]
        if not wp_list:
            return self.shortest_route_fast(origin_port_id, destination_port_id)
        chain = [origin_port_id, *wp_list, destination_port_id]
        all_segs: list[SeaLane] = []
        node_path: list[str] = [origin_port_id]
        total_dist = Fraction(0, 1)
        for idx in range(len(chain) - 1):
            if chain[idx] == chain[idx + 1]:
                continue
            leg = self.shortest_route_fast(chain[idx], chain[idx + 1])
            all_segs.extend(leg.segments)
            node_path.extend(leg.node_path[1:])
            total_dist += leg.total_distance_cells
        if not all_segs:
            raise ValueError(
                f"Origin and destination node must differ: {origin_port_id!r}"
            )
        return SeaRoute(
            origin_port_id=origin_port_id,
            destination_port_id=destination_port_id,
            segments=tuple(all_segs),
            node_path=tuple(node_path),
            total_distance_cells=total_dist,
        )

    def chokepoint_bucket_id(self, chokepoint_id: str) -> int:
        return self._chokepoint_bucket_ids.get(chokepoint_id, 0)

    def bucket_id_for_lane_dot(self, lane: SeaLane, dot_idx: int) -> int:
        """回傳航道上第 dot_idx 顆點的唯一整數空間桶槽 ID（雙向共用同一水道桶）。"""
        pts = lane.track_points
        n_dots = max(2, len(pts))
        canon_id = lane.lane_id or f"{min(lane.from_node_id, lane.to_node_id)}__{max(lane.from_node_id, lane.to_node_id)}"
        # 若為反向航段，對齊正向航道的 dot_idx
        mapped_idx = dot_idx
        if lane.from_node_id > lane.to_node_id:
            mapped_idx = max(0, (n_dots - 1) - dot_idx)
        mapped_idx = max(0, min(n_dots - 1, mapped_idx))
        return self._lane_dot_buckets.get((canon_id, mapped_idx), 0)

    def locate_on_segment(
        self,
        lane: SeaLane,
        progress_raw: int,
        segment_len_raw: int,
    ) -> LaneDotLocation:
        """純整數單次除法將航段進度 `progress_raw` 映射至離散 `TrackPoint` 索引與空間桶槽 ID（O(1)）。"""
        pts = self._lane_track_points.get((lane.from_node_id, lane.to_node_id))
        if not pts:
            p_u = self._node_coords.get(lane.from_node_id, (0, 0))
            p_v = self._node_coords.get(lane.to_node_id, (0, 0))
            pts = (p_u, p_v)
        n_dots = len(pts)
        n_seg = max(1, n_dots - 1)
        if segment_len_raw <= 0 or progress_raw <= 0:
            dot_idx = 0
        elif progress_raw >= segment_len_raw:
            dot_idx = n_seg
        else:
            dot_idx = (progress_raw * n_seg) // segment_len_raw
            if dot_idx > n_seg:
                dot_idx = n_seg
        canon_id = lane.lane_id or f"{min(lane.from_node_id, lane.to_node_id)}__{max(lane.from_node_id, lane.to_node_id)}"
        mx, my = pts[dot_idx]
        bucket_id = self.bucket_id_for_lane_dot(lane, dot_idx)
        return LaneDotLocation(
            lane_id=canon_id,
            dot_idx=dot_idx,
            total_dots=n_dots,
            bucket_id=bucket_id,
            map_x=mx,
            map_y=my,
        )

    def register_fleet_bucket(self, fleet_id: str, bucket_id: int) -> None:
        """O(1) 更新船隊所在空間桶槽（bucket_id == 0 代表停港清除登記）。"""
        prev = self._fleet_bucket.get(fleet_id, 0)
        if prev == bucket_id:
            return
        if prev > 0:
            prev_set = self._bucket_fleets.get(prev)
            if prev_set is not None:
                prev_set.discard(fleet_id)
                if not prev_set:
                    del self._bucket_fleets[prev]
        if bucket_id > 0:
            self._fleet_bucket[fleet_id] = bucket_id
            self._bucket_fleets.setdefault(bucket_id, set()).add(fleet_id)
        else:
            self._fleet_bucket.pop(fleet_id, None)

    def fleet_bucket_id(self, fleet_id: str) -> int:
        return self._fleet_bucket.get(fleet_id, 0)

    def fleets_in_bucket(self, bucket_id: int) -> tuple[str, ...]:
        s = self._bucket_fleets.get(bucket_id)
        if not s:
            return ()
        return tuple(sorted(s))
