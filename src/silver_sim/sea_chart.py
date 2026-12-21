"""多城市海圖、海上要衝、固定航道、最短航路與船隊航行進度追蹤。

規格依據：
- docs/design/economy_v8.md §3.1（每 tick 推進航行、跨城航行最少 1 tick）
- docs/design/economy_v8.md §7.1（港口與海上要衝節點、固定格數航道、最短路不強迫停中途港）
- docs/design/economy_v8.md §7.2（船隊每 tick 扣減航速格數、剩餘格數 <= 0 當 tick 靠港）
"""

from __future__ import annotations

import heapq
from dataclasses import dataclass, field
from enum import Enum
from fractions import Fraction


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
        # 以 1000 為整數進度基底（與 qty_scale 獨立）
        prog_raw = (cursor.numerator * 1000) // cursor.denominator if cursor.numerator > 0 else 0
        seg_len_raw = (seg_len.numerator * 1000) // seg_len.denominator if seg_len.numerator > 0 else 1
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
