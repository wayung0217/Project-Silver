"""多城市海圖、海上要衝、固定航道、最短航路與船隊航行進度追蹤。

規格依據：
- docs/design/economy_v8.md §3.1（每 tick 推進航行、跨城航行最少 1 tick）
- docs/design/economy_v8.md §7.1（港口與海上要衝節點、固定格數航道、最短路不強迫停中途港）
- docs/design/economy_v8.md §7.2（船隊每 tick 扣減航速格數、剩餘格數 <= 0 當 tick 靠港）
"""

from __future__ import annotations

import heapq
from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass, field
from enum import Enum
from fractions import Fraction
from typing import Any

# 用途：航程格數與進度定點放大倍率（單位：raw/格；來源：G34A M3 規格已定）
CELL_PROGRESS_SCALE: int = 1000
# 用途：航段海況損耗倍率放大倍率（單位：基點/倍率；來源：G34A M3 規格已定）
WEAR_MULT_BPS_SCALE: int = 10_000
# 用途：累計加權損耗距離放大倍率（單位：raw/格·倍率，= 1000 * 10000；來源：G34A M3 規格已定）
WEIGHTED_WEAR_SCALE: int = CELL_PROGRESS_SCALE * WEAR_MULT_BPS_SCALE


def compute_segment_wear_raw(
    distance_cells: Fraction,
    wear_multiplier: Fraction,
) -> tuple[int, int]:
    """回傳 (delta_cells_raw, delta_weighted_wear_raw)，皆採精確整數向下取整。"""
    if distance_cells <= 0:
        return (0, 0)
    delta_cells_raw = (
        distance_cells.numerator * CELL_PROGRESS_SCALE
    ) // distance_cells.denominator
    dw = distance_cells * wear_multiplier
    delta_weighted_raw = (
        (dw.numerator * WEIGHTED_WEAR_SCALE) // dw.denominator
        if dw.numerator > 0
        else 0
    )
    return (delta_cells_raw, delta_weighted_raw)


class SeaNodeType(str, Enum):
    """海圖節點類型（economy_v8.md §7.1）。"""

    PORT = "port"  # 城市港口（可停靠、交易與裝卸）
    WAYPOINT = "waypoint"  # 海上要衝／轉折航點（舊版相容名稱，不設市場）
    CHOKEPOINT = "chokepoint"  # 海上要衝／海峽咽喉（Stage 1 雙層海道拓撲，不設市場）


@dataclass(frozen=True, order=True)
class SeaNode:
    """海圖節點。"""

    node_id: str
    node_type: SeaNodeType
    name_zh_tw: str = ""

    def __post_init__(self) -> None:
        if not self.node_id:
            raise ValueError("SeaNode.node_id must be non-empty")


@dataclass(frozen=True)
class SeaLane:
    """有向固定航道邊（支援預設對稱雙向與未來順逆風不對稱格數、海況損耗倍率與微觀航點陣列）。"""

    from_node_id: str
    to_node_id: str
    distance_cells: Fraction
    sea_condition_wear_mult: Fraction = Fraction(1, 1)
    lane_id: str = ""
    lane_category: str = "coastal"
    track_points: tuple[tuple[int, int], ...] = ()

    def __post_init__(self) -> None:
        if not self.from_node_id:
            raise ValueError("SeaLane.from_node_id must be non-empty")
        if not self.to_node_id:
            raise ValueError("SeaLane.to_node_id must be non-empty")
        if self.from_node_id == self.to_node_id:
            raise ValueError(
                f"Self-loop sea lane is not allowed: {self.from_node_id!r}"
            )
        if self.distance_cells <= 0:
            raise ValueError(
                f"SeaLane.distance_cells must be > 0, got {self.distance_cells}"
            )
        if not isinstance(self.sea_condition_wear_mult, Fraction):
            raise TypeError(
                f"SeaLane.sea_condition_wear_mult must be Fraction, "
                f"got {type(self.sea_condition_wear_mult).__name__}"
            )
        if self.sea_condition_wear_mult < 0:
            raise ValueError(
                f"SeaLane.sea_condition_wear_mult must be >= 0, "
                f"got {self.sea_condition_wear_mult}"
            )


@dataclass(frozen=True)
class SeaRoute:
    """兩座港口間經海圖計算之確定性最短航路。"""

    origin_port_id: str
    destination_port_id: str
    segments: tuple[SeaLane, ...]
    node_path: tuple[str, ...]
    total_distance_cells: Fraction
    weighted_wear_distance_ratio: Fraction = field(
        init=False, repr=False, compare=False
    )

    def __post_init__(self) -> None:
        if not self.segments or self.total_distance_cells <= 0:
            ratio = Fraction(1, 1)
        else:
            weighted = sum(
                (seg.distance_cells * seg.sea_condition_wear_mult for seg in self.segments),
                Fraction(0, 1),
            )
            ratio = weighted / self.total_distance_cells
        object.__setattr__(self, "weighted_wear_distance_ratio", ratio)


class RouteNotFoundError(ValueError):
    """兩座港口之間不存在連通航路。"""


def compute_voyage_ticks(
    total_distance_cells: Fraction,
    speed_cells_per_tick: Fraction,
    *,
    min_voyage_ticks: int,
) -> int:
    """依航程總格數、船隊航速與最短航程下限精確計算預計航行 tick 數（向上取整）。"""
    if total_distance_cells.numerator <= 0:
        raise ValueError(
            f"total_distance_cells must be > 0, got {total_distance_cells}"
        )
    if speed_cells_per_tick.numerator <= 0:
        raise ValueError(
            f"speed_cells_per_tick must be > 0, got {speed_cells_per_tick}"
        )
    if min_voyage_ticks < 1:
        raise ValueError(f"min_voyage_ticks must be >= 1, got {min_voyage_ticks}")

    num = total_distance_cells.numerator * speed_cells_per_tick.denominator
    den = total_distance_cells.denominator * speed_cells_per_tick.numerator
    raw_ticks = (num + den - 1) // den
    return max(min_voyage_ticks, raw_ticks)


@dataclass(frozen=True)
class VoyageState:
    """航行中船隊之完整進度狀態（預留目前所在航段與格數，供未來擴充中途改道）。"""

    route: SeaRoute
    departed_tick: int
    speed_cells_per_tick: Fraction
    remaining_total_cells: Fraction
    current_segment_index: int
    remaining_segment_cells: Fraction
    eta_ticks: int
    progress_raw: int = 0
    dot_idx: int = 0
    current_lane_id: str = ""
    current_bucket_id: int = 0
    accumulated_sailed_cells_raw: int = 0
    accumulated_weighted_wear_raw: int = 0
    reroute_seg0_skip_cells: Fraction = Fraction(0, 1)

    def to_dict(self) -> dict[str, Any]:
        """序列化航行狀態（零浮點；分數以 [num, den] 儲存）。"""
        return {
            "route": {
                "origin_port_id": self.route.origin_port_id,
                "destination_port_id": self.route.destination_port_id,
                "node_path": list(self.route.node_path),
                "total_distance_cells": [
                    self.route.total_distance_cells.numerator,
                    self.route.total_distance_cells.denominator,
                ],
                "segments": [
                    {
                        "from_node_id": seg.from_node_id,
                        "to_node_id": seg.to_node_id,
                        "distance_cells": [
                            seg.distance_cells.numerator,
                            seg.distance_cells.denominator,
                        ],
                        "sea_condition_wear_mult": [
                            seg.sea_condition_wear_mult.numerator,
                            seg.sea_condition_wear_mult.denominator,
                        ],
                        "lane_id": seg.lane_id,
                        "lane_category": seg.lane_category,
                        "track_points": [[p[0], p[1]] for p in seg.track_points],
                    }
                    for seg in self.route.segments
                ],
            },
            "departed_tick": self.departed_tick,
            "speed_cells_per_tick": [
                self.speed_cells_per_tick.numerator,
                self.speed_cells_per_tick.denominator,
            ],
            "remaining_total_cells": [
                self.remaining_total_cells.numerator,
                self.remaining_total_cells.denominator,
            ],
            "current_segment_index": self.current_segment_index,
            "remaining_segment_cells": [
                self.remaining_segment_cells.numerator,
                self.remaining_segment_cells.denominator,
            ],
            "eta_ticks": self.eta_ticks,
            "progress_raw": self.progress_raw,
            "dot_idx": self.dot_idx,
            "current_lane_id": self.current_lane_id,
            "current_bucket_id": self.current_bucket_id,
            "accumulated_sailed_cells_raw": self.accumulated_sailed_cells_raw,
            "accumulated_weighted_wear_raw": self.accumulated_weighted_wear_raw,
            "reroute_seg0_skip_cells": [
                self.reroute_seg0_skip_cells.numerator,
                self.reroute_seg0_skip_cells.denominator,
            ],
        }

    @classmethod
    def from_dict(cls, data: Mapping[str, Any]) -> VoyageState:
        """自序列化字典還原航行狀態（缺漏新欄位時安全退回預設 0）。"""
        r_data = data["route"]
        segs: list[SeaLane] = []
        for s in r_data["segments"]:
            d_pair = s["distance_cells"]
            w_pair = s.get("sea_condition_wear_mult", [1, 1])
            pts = tuple((int(p[0]), int(p[1])) for p in s.get("track_points", ()))
            segs.append(
                SeaLane(
                    from_node_id=str(s["from_node_id"]),
                    to_node_id=str(s["to_node_id"]),
                    distance_cells=Fraction(int(d_pair[0]), int(d_pair[1])),
                    sea_condition_wear_mult=Fraction(int(w_pair[0]), int(w_pair[1])),
                    lane_id=str(s.get("lane_id", "")),
                    lane_category=str(s.get("lane_category", "coastal")),
                    track_points=pts,
                )
            )
        t_pair = r_data["total_distance_cells"]
        route = SeaRoute(
            origin_port_id=str(r_data["origin_port_id"]),
            destination_port_id=str(r_data["destination_port_id"]),
            segments=tuple(segs),
            node_path=tuple(str(n) for n in r_data["node_path"]),
            total_distance_cells=Fraction(int(t_pair[0]), int(t_pair[1])),
        )
        spd_pair = data["speed_cells_per_tick"]
        rem_tot_pair = data["remaining_total_cells"]
        rem_seg_pair = data["remaining_segment_cells"]
        skip_pair = data.get("reroute_seg0_skip_cells", [0, 1])
        return cls(
            route=route,
            departed_tick=int(data["departed_tick"]),
            speed_cells_per_tick=Fraction(int(spd_pair[0]), int(spd_pair[1])),
            remaining_total_cells=Fraction(int(rem_tot_pair[0]), int(rem_tot_pair[1])),
            current_segment_index=int(data["current_segment_index"]),
            remaining_segment_cells=Fraction(int(rem_seg_pair[0]), int(rem_seg_pair[1])),
            eta_ticks=int(data["eta_ticks"]),
            progress_raw=int(data.get("progress_raw", 0)),
            dot_idx=int(data.get("dot_idx", 0)),
            current_lane_id=str(data.get("current_lane_id", "")),
            current_bucket_id=int(data.get("current_bucket_id", 0)),
            accumulated_sailed_cells_raw=int(data.get("accumulated_sailed_cells_raw", 0)),
            accumulated_weighted_wear_raw=int(data.get("accumulated_weighted_wear_raw", 0)),
            reroute_seg0_skip_cells=Fraction(int(skip_pair[0]), int(skip_pair[1])),
        )

    @classmethod
    def start(
        cls,
        route: SeaRoute,
        *,
        departed_tick: int,
        speed_cells_per_tick: Fraction,
        min_voyage_ticks: int,
    ) -> VoyageState:
        if departed_tick < 0:
            raise ValueError(f"departed_tick must be >= 0, got {departed_tick}")
        if not route.segments:
            raise ValueError("SeaRoute must contain at least one segment")
        if speed_cells_per_tick <= 0:
            raise ValueError(
                f"speed_cells_per_tick must be > 0, got {speed_cells_per_tick}"
            )
        eta = compute_voyage_ticks(
            route.total_distance_cells,
            speed_cells_per_tick,
            min_voyage_ticks=min_voyage_ticks,
        )
        first_seg = route.segments[0]
        return cls(
            route=route,
            departed_tick=departed_tick,
            speed_cells_per_tick=speed_cells_per_tick,
            remaining_total_cells=route.total_distance_cells,
            current_segment_index=0,
            remaining_segment_cells=first_seg.distance_cells,
            eta_ticks=eta,
            progress_raw=0,
            dot_idx=0,
            current_lane_id=first_seg.lane_id or f"{min(first_seg.from_node_id, first_seg.to_node_id)}__{max(first_seg.from_node_id, first_seg.to_node_id)}",
            current_bucket_id=0,
            accumulated_sailed_cells_raw=0,
            accumulated_weighted_wear_raw=0,
        )

    def advance_one_tick(
        self, *, min_voyage_ticks: int
    ) -> tuple[VoyageState | None, bool]:
        """推進 1 個 tick 的海上航程。

        Returns:
            `(next_state, arrived)`: 若本 tick 靠港則回傳 `(None, True)`，
            否則回傳更新後航段與剩餘格數的 `(next_state, False)`。
        """
        new_remaining = self.remaining_total_cells - self.speed_cells_per_tick
        if new_remaining <= 0:
            return (None, True)

        traveled = self.route.total_distance_cells - new_remaining
        cursor = traveled
        seg_idx = 0
        seg_rem = Fraction(0)
        seg_lane = self.route.segments[0]
        for idx, seg in enumerate(self.route.segments):
            if cursor < seg.distance_cells:
                seg_idx = idx
                seg_rem = seg.distance_cells - cursor
                seg_lane = seg
                break
            cursor -= seg.distance_cells

        # 純整數離散航點進度映射（O(1) 單次整數除法）
        seg_len = seg_lane.distance_cells
        n_seg_dots = max(1, len(seg_lane.track_points) - 1) if seg_lane.track_points else 1
        # 以 CELL_PROGRESS_SCALE (1000) 為整數進度基底（與 qty_scale 獨立）
        prog_raw = (cursor.numerator * CELL_PROGRESS_SCALE) // cursor.denominator if cursor.numerator > 0 else 0
        seg_len_raw = (seg_len.numerator * CELL_PROGRESS_SCALE) // seg_len.denominator if seg_len.numerator > 0 else 1
        dot_idx = min(n_seg_dots, max(0, (prog_raw * n_seg_dots) // max(1, seg_len_raw)))
        lane_id = seg_lane.lane_id or f"{min(seg_lane.from_node_id, seg_lane.to_node_id)}__{max(seg_lane.from_node_id, seg_lane.to_node_id)}"

        next_eta = compute_voyage_ticks(
            new_remaining,
            self.speed_cells_per_tick,
            min_voyage_ticks=min_voyage_ticks,
        )
        return (
            VoyageState(
                route=self.route,
                departed_tick=self.departed_tick,
                speed_cells_per_tick=self.speed_cells_per_tick,
                remaining_total_cells=new_remaining,
                current_segment_index=seg_idx,
                remaining_segment_cells=seg_rem,
                eta_ticks=next_eta,
                progress_raw=prog_raw,
                dot_idx=dot_idx,
                current_lane_id=lane_id,
                current_bucket_id=0,
                accumulated_sailed_cells_raw=self.accumulated_sailed_cells_raw,
                accumulated_weighted_wear_raw=self.accumulated_weighted_wear_raw,
                reroute_seg0_skip_cells=self.reroute_seg0_skip_cells,
            ),
            False,
        )


class SeaChart:
    """多城市海圖與固定航道網路（含確定性最短航路查詢與快取）。"""

    def __init__(
        self,
        *,
        nodes: tuple[SeaNode, ...],
        lanes: tuple[SeaLane, ...],
    ) -> None:
        node_map: dict[str, SeaNode] = {}
        for node in nodes:
            if node.node_id in node_map:
                raise ValueError(f"Duplicate SeaNode id: {node.node_id!r}")
            node_map[node.node_id] = node

        adj: dict[str, list[SeaLane]] = {nid: [] for nid in node_map}
        seen_edges: set[tuple[str, str]] = set()
        for lane in lanes:
            if lane.from_node_id not in node_map:
                raise KeyError(
                    f"Unknown from_node_id in SeaLane: {lane.from_node_id!r}"
                )
            if lane.to_node_id not in node_map:
                raise KeyError(
                    f"Unknown to_node_id in SeaLane: {lane.to_node_id!r}"
                )
            edge_key = (lane.from_node_id, lane.to_node_id)
            if edge_key in seen_edges:
                raise ValueError(f"Duplicate SeaLane edge: {edge_key}")
            seen_edges.add(edge_key)
            adj[lane.from_node_id].append(lane)

        self._nodes = node_map
        self._port_ids: tuple[str, ...] = tuple(
            sorted(
                nid
                for nid, node in node_map.items()
                if node.node_type is SeaNodeType.PORT
            )
        )
        self._waypoint_ids: tuple[str, ...] = tuple(
            sorted(
                nid
                for nid, node in node_map.items()
                if node.node_type in (SeaNodeType.WAYPOINT, SeaNodeType.CHOKEPOINT)
            )
        )
        self._adj: dict[str, tuple[SeaLane, ...]] = {
            nid: tuple(sorted(edges, key=lambda e: e.to_node_id))
            for nid, edges in adj.items()
        }
        self._route_cache: dict[tuple[str, str], SeaRoute] = {}

    @staticmethod
    def bidirectional_lane(
        node_a: str,
        node_b: str,
        distance_cells: Fraction,
        *,
        sea_condition_wear_mult: Fraction = Fraction(1, 1),
    ) -> tuple[SeaLane, SeaLane]:
        """建立一對去回同距的雙向固定航道（可選預留海況損耗倍率）。"""
        return (
            SeaLane(
                from_node_id=node_a,
                to_node_id=node_b,
                distance_cells=distance_cells,
                sea_condition_wear_mult=sea_condition_wear_mult,
            ),
            SeaLane(
                from_node_id=node_b,
                to_node_id=node_a,
                distance_cells=distance_cells,
                sea_condition_wear_mult=sea_condition_wear_mult,
            ),
        )

    def has_node(self, node_id: str) -> bool:
        return node_id in self._nodes

    def get_node(self, node_id: str) -> SeaNode | None:
        return self._nodes.get(node_id)

    def is_port(self, node_id: str) -> bool:
        node = self._nodes.get(node_id)
        return node is not None and node.node_type is SeaNodeType.PORT

    def is_chokepoint(self, node_id: str) -> bool:
        """判斷節點是否為海上要衝／轉折航點。"""
        node = self._nodes.get(node_id)
        return node is not None and node.node_type in (
            SeaNodeType.WAYPOINT,
            SeaNodeType.CHOKEPOINT,
        )

    def list_port_ids(self) -> tuple[str, ...]:
        """依字典序回傳海圖上所有城市港口 ID。"""
        return self._port_ids

    def list_waypoint_ids(self) -> tuple[str, ...]:
        """依字典序回傳海圖上所有海上要衝節點 ID。"""
        return self._waypoint_ids

    def neighbors(self, node_id: str) -> tuple[SeaLane, ...]:
        if node_id not in self._adj:
            raise KeyError(f"Unknown sea node: {node_id!r}")
        return self._adj[node_id]

    def _validate_port(self, port_id: str) -> None:
        node = self._nodes.get(port_id)
        if node is None:
            raise KeyError(f"Unknown sea node: {port_id!r}")
        if node.node_type is not SeaNodeType.PORT:
            raise ValueError(
                f"Node {port_id!r} is {node.node_type.value}, expected port"
            )

    def shortest_route(
        self, origin_port_id: str, destination_port_id: str
    ) -> SeaRoute:
        """計算兩座港口間的最短總格數固定航路（同距離依節點路徑字典序確定性打破）。"""
        self._validate_port(origin_port_id)
        self._validate_port(destination_port_id)
        if origin_port_id == destination_port_id:
            raise ValueError(
                f"Origin and destination port must differ: {origin_port_id!r}"
            )

        cache_key = (origin_port_id, destination_port_id)
        cached = self._route_cache.get(cache_key)
        if cached is not None:
            return cached

        # 確定性 Dijkstra：鍵為 (total_distance, node_path)
        start_key: tuple[Fraction, tuple[str, ...]] = (Fraction(0), (origin_port_id,))
        best: dict[str, tuple[Fraction, tuple[str, ...]]] = {origin_port_id: start_key}
        heap: list[tuple[Fraction, tuple[str, ...], str]] = [
            (Fraction(0), (origin_port_id,), origin_port_id)
        ]

        while heap:
            dist, path, curr = heapq.heappop(heap)
            if (dist, path) > best[curr]:
                continue
            if curr == destination_port_id:
                segments: list[SeaLane] = []
                for idx in range(len(path) - 1):
                    u = path[idx]
                    v = path[idx + 1]
                    edge = next(e for e in self._adj[u] if e.to_node_id == v)
                    segments.append(edge)
                route = SeaRoute(
                    origin_port_id=origin_port_id,
                    destination_port_id=destination_port_id,
                    segments=tuple(segments),
                    node_path=path,
                    total_distance_cells=dist,
                )
                self._route_cache[cache_key] = route
                return route

            for lane in self._adj[curr]:
                next_dist = dist + lane.distance_cells
                next_path = path + (lane.to_node_id,)
                next_key = (next_dist, next_path)
                prev_best = best.get(lane.to_node_id)
                if prev_best is None or next_key < prev_best:
                    best[lane.to_node_id] = next_key
                    heapq.heappush(heap, (next_dist, next_path, lane.to_node_id))

        raise RouteNotFoundError(
            f"No sea route from port {origin_port_id!r} to {destination_port_id!r}"
        )

    def shortest_route_any_node(
        self,
        origin_node_id: str,
        destination_node_id: str,
        *,
        blocked_chokepoints: Iterable[str] = (),
    ) -> SeaRoute:
        """計算任意兩宏觀節點（港口或要衝）間的最短固定航路（若起點遭封鎖仍允許向外撤離）。"""
        if origin_node_id not in self._nodes:
            raise KeyError(f"Unknown sea node: {origin_node_id!r}")
        if destination_node_id not in self._nodes:
            raise KeyError(f"Unknown sea node: {destination_node_id!r}")
        if origin_node_id == destination_node_id:
            raise ValueError(
                f"Origin and destination node must differ: {origin_node_id!r}"
            )
        blocked = frozenset(blocked_chokepoints)
        if destination_node_id in blocked:
            raise RouteNotFoundError(
                f"Destination node is blocked: {destination_node_id!r}"
            )
        if not blocked and self.is_port(origin_node_id) and self.is_port(destination_node_id):
            return self.shortest_route(origin_node_id, destination_node_id)

        start_key: tuple[Fraction, tuple[str, ...]] = (Fraction(0), (origin_node_id,))
        best: dict[str, tuple[Fraction, tuple[str, ...]]] = {origin_node_id: start_key}
        heap: list[tuple[Fraction, tuple[str, ...], str]] = [
            (Fraction(0), (origin_node_id,), origin_node_id)
        ]
        while heap:
            dist, path, curr = heapq.heappop(heap)
            if (dist, path) > best[curr]:
                continue
            if curr == destination_node_id:
                segments: list[SeaLane] = []
                for idx in range(len(path) - 1):
                    u = path[idx]
                    v = path[idx + 1]
                    edge = next(e for e in self._adj[u] if e.to_node_id == v)
                    segments.append(edge)
                return SeaRoute(
                    origin_port_id=origin_node_id,
                    destination_port_id=destination_node_id,
                    segments=tuple(segments),
                    node_path=path,
                    total_distance_cells=dist,
                )
            for lane in self._adj[curr]:
                nxt = lane.to_node_id
                if nxt in blocked:
                    continue
                next_dist = dist + lane.distance_cells
                next_path = path + (nxt,)
                next_key = (next_dist, next_path)
                prev_best = best.get(nxt)
                if prev_best is None or next_key < prev_best:
                    best[nxt] = next_key
                    heapq.heappush(heap, (next_dist, next_path, nxt))

        raise RouteNotFoundError(
            f"No sea route from node {origin_node_id!r} to {destination_node_id!r}"
        )

    def route_via_waypoints(
        self,
        origin_node_id: str,
        destination_node_id: str,
        waypoints: Iterable[str],
        *,
        blocked_chokepoints: Iterable[str] = (),
    ) -> SeaRoute:
        """計算經中繼節點依序串接之固定航路（支援港口與要衝節點）。"""
        wp_list = [
            wp
            for wp in waypoints
            if wp and wp != origin_node_id and wp != destination_node_id
        ]
        if not wp_list:
            return self.shortest_route_any_node(
                origin_node_id,
                destination_node_id,
                blocked_chokepoints=blocked_chokepoints,
            )
        chain = [origin_node_id, *wp_list, destination_node_id]
        all_segs: list[SeaLane] = []
        node_path: list[str] = [origin_node_id]
        total_dist = Fraction(0, 1)
        for idx in range(len(chain) - 1):
            if chain[idx] == chain[idx + 1]:
                continue
            leg = self.shortest_route_any_node(
                chain[idx],
                chain[idx + 1],
                blocked_chokepoints=blocked_chokepoints,
            )
            all_segs.extend(leg.segments)
            node_path.extend(leg.node_path[1:])
            total_dist += leg.total_distance_cells
        if not all_segs:
            raise ValueError(
                f"Origin and destination node must differ: {origin_node_id!r}"
            )
        return SeaRoute(
            origin_port_id=origin_node_id,
            destination_port_id=destination_node_id,
            segments=tuple(all_segs),
            node_path=tuple(node_path),
            total_distance_cells=total_dist,
        )


_EMPTY_TAIL_SENTINEL = object()
_UNREACHABLE_SENTINEL = object()

REROUTE_BRANCH_TURNAROUND: str = "turnaround"
REROUTE_BRANCH_FORWARD: str = "forward"


@dataclass(frozen=True)
class MidVoyageReroutePlan:
    """中途改道試算與新航程狀態結果（防洗損耗、零座標跳移）。"""

    branch: str
    target_node_id: str
    new_voyage: VoyageState
    candidate_a_cells: Fraction | None
    candidate_b_cells: Fraction | None


def compute_mid_voyage_reroute_plan(
    voyage: VoyageState,
    target_node_id: str,
    *,
    waypoints: Iterable[str] = (),
    min_voyage_ticks: int,
    route_finder: Callable[[str, str, tuple[str, ...]], SeaRoute | None] | None = None,
    sea_chart: SeaChart | None = None,
    blocked_chokepoints: Iterable[str] = (),
) -> MidVoyageReroutePlan:
    """計算航行中途改道之雙向較短路徑與累計損耗防洗新 `VoyageState`。

    - 候選 A（turnaround）：原地掉頭返航段起點 `u`，再前往目標（若經中繼點）。
    - 候選 B（forward）：續行至航段終點 `v`，再前往目標（若經中繼點）。
    - 平手（`total_A == total_B`）採 forward；若僅一方可達則採可達方。
    - 保留 `departed_tick` 不變，並累加先前已完成航段與本航段已航距離 `d_done`。
    """
    segs = voyage.route.segments
    if not segs:
        raise ValueError("VoyageState route has no segments")
    seg_idx = voyage.current_segment_index
    if seg_idx < 0 or seg_idx >= len(segs):
        raise ValueError(
            f"current_segment_index {seg_idx} out of bounds [0, {len(segs) - 1}]"
        )
    blocked = frozenset(blocked_chokepoints)
    if target_node_id in blocked:
        raise RouteNotFoundError(
            f"Mid-voyage reroute target node is blocked: {target_node_id!r}"
        )

    seg = segs[seg_idx]
    u = seg.from_node_id
    v = seg.to_node_id
    seg_len = seg.distance_cells
    d_rem = max(Fraction(0, 1), min(seg_len, voyage.remaining_segment_cells))
    d_done = seg_len - d_rem
    wp_tuple = tuple(str(w) for w in waypoints if str(w))

    def _find_tail(start_id: str) -> Any:
        eff_wps = tuple(
            w for w in wp_tuple if w != start_id and w != target_node_id
        )
        if start_id == target_node_id and not eff_wps:
            return _EMPTY_TAIL_SENTINEL
        if route_finder is not None:
            try:
                found = route_finder(start_id, target_node_id, eff_wps)
            except RouteNotFoundError:
                return _UNREACHABLE_SENTINEL
            return _UNREACHABLE_SENTINEL if found is None else found
        if sea_chart is not None:
            try:
                return sea_chart.route_via_waypoints(
                    start_id,
                    target_node_id,
                    eff_wps,
                    blocked_chokepoints=blocked,
                )
            except RouteNotFoundError:
                return _UNREACHABLE_SENTINEL
        raise ValueError("Either route_finder or sea_chart must be provided")

    tail_a = _find_tail(u)
    if tail_a is _EMPTY_TAIL_SENTINEL:
        total_a: Fraction | None = d_done
    elif tail_a is _UNREACHABLE_SENTINEL:
        total_a = None
    else:
        total_a = d_done + tail_a.total_distance_cells

    tail_b = _find_tail(v)
    if tail_b is _EMPTY_TAIL_SENTINEL:
        total_b: Fraction | None = d_rem
    elif tail_b is _UNREACHABLE_SENTINEL:
        total_b = None
    else:
        total_b = d_rem + tail_b.total_distance_cells

    if total_a is None and total_b is None:
        raise RouteNotFoundError(
            f"No reachable mid-voyage reroute from ({u!r}->{v!r}) to {target_node_id!r}"
        )

    if total_b is None:
        branch = REROUTE_BRANCH_TURNAROUND
    elif total_a is None:
        branch = REROUTE_BRANCH_FORWARD
    elif total_a < total_b:
        branch = REROUTE_BRANCH_TURNAROUND
    else:
        branch = REROUTE_BRANCH_FORWARD

    prev_seg0_skip = voyage.reroute_seg0_skip_cells
    new_acc_cells = voyage.accumulated_sailed_cells_raw
    new_acc_weighted = voyage.accumulated_weighted_wear_raw
    for idx in range(seg_idx):
        p_dist = segs[idx].distance_cells
        if idx == 0 and prev_seg0_skip > 0:
            p_dist = max(Fraction(0, 1), p_dist - prev_seg0_skip)
        dc, dw = compute_segment_wear_raw(
            p_dist, segs[idx].sea_condition_wear_mult
        )
        new_acc_cells += dc
        new_acc_weighted += dw
    cur_d_done = d_done
    if seg_idx == 0 and prev_seg0_skip > 0:
        cur_d_done = max(Fraction(0, 1), cur_d_done - prev_seg0_skip)
    cur_dc, cur_dw = compute_segment_wear_raw(cur_d_done, seg.sea_condition_wear_mult)
    new_acc_cells += cur_dc
    new_acc_weighted += cur_dw

    canon_lane_id = seg.lane_id or f"{min(u, v)}__{max(u, v)}"
    if branch == REROUTE_BRANCH_FORWARD:
        assert total_b is not None
        tail_segs = () if tail_b is _EMPTY_TAIL_SENTINEL else tail_b.segments
        tail_nodes = () if tail_b is _EMPTY_TAIL_SENTINEL else tail_b.node_path[1:]
        tail_dist = (
            Fraction(0, 1)
            if tail_b is _EMPTY_TAIL_SENTINEL
            else tail_b.total_distance_cells
        )
        new_route = SeaRoute(
            origin_port_id=u,
            destination_port_id=target_node_id,
            segments=(seg,) + tail_segs,
            node_path=(u, v) + tail_nodes,
            total_distance_cells=seg_len + tail_dist,
        )
        new_rem_total = total_b
        new_rem_seg = d_rem
        new_prog_raw = voyage.progress_raw
        new_dot_idx = voyage.dot_idx
    else:
        assert total_a is not None
        rev_seg = SeaLane(
            from_node_id=v,
            to_node_id=u,
            distance_cells=seg_len,
            sea_condition_wear_mult=seg.sea_condition_wear_mult,
            lane_id=seg.lane_id,
            lane_category=seg.lane_category,
            track_points=tuple(reversed(seg.track_points)),
        )
        tail_segs = () if tail_a is _EMPTY_TAIL_SENTINEL else tail_a.segments
        tail_nodes = () if tail_a is _EMPTY_TAIL_SENTINEL else tail_a.node_path[1:]
        tail_dist = (
            Fraction(0, 1)
            if tail_a is _EMPTY_TAIL_SENTINEL
            else tail_a.total_distance_cells
        )
        new_route = SeaRoute(
            origin_port_id=v,
            destination_port_id=target_node_id,
            segments=(rev_seg,) + tail_segs,
            node_path=(v, u) + tail_nodes,
            total_distance_cells=seg_len + tail_dist,
        )
        new_rem_total = total_a
        new_rem_seg = d_done
        n_seg_dots = max(1, len(seg.track_points) - 1) if seg.track_points else 1
        old_dot_idx = max(0, min(n_seg_dots, voyage.dot_idx))
        new_dot_idx = max(0, min(n_seg_dots, n_seg_dots - old_dot_idx))
        new_prog_raw = (
            (d_rem.numerator * CELL_PROGRESS_SCALE) // d_rem.denominator
            if d_rem.numerator > 0
            else 0
        )

    eta_ticks = (
        compute_voyage_ticks(
            new_rem_total,
            voyage.speed_cells_per_tick,
            min_voyage_ticks=min_voyage_ticks,
        )
        if new_rem_total > 0
        else min_voyage_ticks
    )
    new_seg0_skip = max(Fraction(0, 1), seg_len - new_rem_seg)
    new_voyage = VoyageState(
        route=new_route,
        departed_tick=voyage.departed_tick,
        speed_cells_per_tick=voyage.speed_cells_per_tick,
        remaining_total_cells=new_rem_total,
        current_segment_index=0,
        remaining_segment_cells=new_rem_seg,
        eta_ticks=eta_ticks,
        progress_raw=new_prog_raw,
        dot_idx=new_dot_idx,
        current_lane_id=canon_lane_id,
        current_bucket_id=voyage.current_bucket_id,
        accumulated_sailed_cells_raw=new_acc_cells,
        accumulated_weighted_wear_raw=new_acc_weighted,
        reroute_seg0_skip_cells=new_seg0_skip,
    )
    return MidVoyageReroutePlan(
        branch=branch,
        target_node_id=target_node_id,
        new_voyage=new_voyage,
        candidate_a_cells=total_a,
        candidate_b_cells=total_b,
    )

