"""G17A 城內景《南都繁會圖》實體棋盤、6 棟封閉里坊選址與免費 A* 正交鋪路模組。

與 `godot/core/world/city_grid.gd` 保持 1:1 演算法與純整數資料結構對齊：
- 零浮點數（所有座標、尺寸、分數與費用皆為 int）。
- 每棟建築、工地、道路與景觀點綴皆保存真實 `(gx, gy)` 格子座標。
- 支援 `workshop_zone_policy` 三態：`all_zones`、`split_by_industry`、`outside_walls_only`。
- 嚴格「6 棟一坊（`2×3` 棟 `2×2`）」封閉里坊模數與橫巷截斷（禁無限長貪食蛇街道）。
- 支援三階段築城（`wall_stage` 0 → 1 → 2，舊內牆保留）、道路升級青石板與地段分重估。
"""

from __future__ import annotations

from dataclasses import dataclass, field
import heapq
import json
from pathlib import Path
from typing import Any, Mapping

VALID_WORKSHOP_POLICIES = ("all_zones", "split_by_industry", "outside_walls_only")
WALL_STAGE_NONE = 0
WALL_STAGE_INNER = 1
WALL_STAGE_OUTER = 2

ROAD_BLUESTONE = "bluestone"
ROAD_SUBURB = "suburb"

ZONE_A = "zone_a"
ZONE_B = "zone_b"
ZONE_C = "zone_c"

DEFAULT_MAX_BLOCK_SPAN = 6
DEFAULT_MAX_SUBURB_IND_SPAN = 8
DEFAULT_GATE_OUTER_DIST = 5
DEFAULT_SCORE_INNER = 100
DEFAULT_SCORE_OUTER = 60
DEFAULT_SCORE_SUBURB = 40
DEFAULT_AI_WALL_FILL_PCT = 75
DEFAULT_AI_WALL_INNER_MIN_POP = 120
DEFAULT_AI_WALL_OUTER_MIN_POP = 280

FACING_SW = "SW"
FACING_SE = "SE"
VALID_FACINGS = (FACING_SW, FACING_SE)
DEFAULT_SPRITE_SCALE_PERMILLE = 625

# A* 自動鋪路權重常數（單位：尋路權重；來源：G33-S4 保護完整空置 2×2 可建地塊，待定佔位）
ROAD_STEP_BASE_COST = 1  # 一般可通行巷道／既有道路外緣之單步基礎成本
PROTECTED_LOT_ROAD_STEP_PENALTY = 12  # 踏入完整空置 2×2 里坊地塊之迴避懲罰（單步總成本 13）


def normalize_facing(facing: str | None) -> str:
    val = str(facing or "").strip().upper()
    if val in VALID_FACINGS:
        return val
    return FACING_SW


def _reject_float(raw: str) -> None:
    raise ValueError(f"city_grid_templates.json 禁止出現浮點數：{raw}")


@dataclass(frozen=True)
class CityGridRules:
    workshop_zone_policy: str = "all_zones"
    road_build_free: bool = True
    demolish_enabled: bool = False
    max_block_span_cells: int = DEFAULT_MAX_BLOCK_SPAN
    max_suburb_industrial_span_cells: int = DEFAULT_MAX_SUBURB_IND_SPAN
    ai_wall_auto_upgrade_fill_pct: int = DEFAULT_AI_WALL_FILL_PCT
    ai_wall_inner_min_population: int = DEFAULT_AI_WALL_INNER_MIN_POP
    ai_wall_outer_min_population: int = DEFAULT_AI_WALL_OUTER_MIN_POP
    gate_outer_ring_distance: int = DEFAULT_GATE_OUTER_DIST
    zone_score_inner: int = DEFAULT_SCORE_INNER
    zone_score_outer: int = DEFAULT_SCORE_OUTER
    zone_score_suburb: int = DEFAULT_SCORE_SUBURB

    @classmethod
    def from_mapping(cls, raw: Mapping[str, Any] | None) -> "CityGridRules":
        if not raw:
            return cls()
        policy = str(raw.get("workshop_zone_policy", "all_zones"))
        if policy not in VALID_WORKSHOP_POLICIES:
            raise ValueError(f"未知 workshop_zone_policy：{policy}")
        return cls(
            workshop_zone_policy=policy,
            road_build_free=bool(raw.get("road_build_free", True)),
            demolish_enabled=bool(raw.get("demolish_enabled", False)),
            max_block_span_cells=int(raw.get("max_block_span_cells", DEFAULT_MAX_BLOCK_SPAN)),
            max_suburb_industrial_span_cells=int(
                raw.get("max_suburb_industrial_span_cells", DEFAULT_MAX_SUBURB_IND_SPAN)
            ),
            ai_wall_auto_upgrade_fill_pct=int(
                raw.get("ai_wall_auto_upgrade_fill_pct", DEFAULT_AI_WALL_FILL_PCT)
            ),
            ai_wall_inner_min_population=int(
                raw.get("ai_wall_inner_min_population", DEFAULT_AI_WALL_INNER_MIN_POP)
            ),
            ai_wall_outer_min_population=int(
                raw.get("ai_wall_outer_min_population", DEFAULT_AI_WALL_OUTER_MIN_POP)
            ),
            gate_outer_ring_distance=int(
                raw.get("gate_outer_ring_distance", DEFAULT_GATE_OUTER_DIST)
            ),
            zone_score_inner=int(raw.get("zone_score_inner", DEFAULT_SCORE_INNER)),
            zone_score_outer=int(raw.get("zone_score_outer", DEFAULT_SCORE_OUTER)),
            zone_score_suburb=int(raw.get("zone_score_suburb", DEFAULT_SCORE_SUBURB)),
        )


@dataclass
class GridBuilding:
    building_id: str
    kind: str  # dock/shipyard/yamen/market/broker/tavern/housing/workshop/warehouse/construction/prop/foliage
    sub_id: str
    gx: int
    gy: int
    w: int
    h: int
    owner_id: str = "city"
    variant: int = 1
    zone: str = ZONE_A
    location_score: int = DEFAULT_SCORE_OUTER
    job_id: str = ""
    good_id: str = ""
    tier: int = 1
    asset_key: str = ""
    facing: str = FACING_SW
    # For completed scaffolding conversion
    target_kind: str = ""
    target_sub_id: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "building_id": self.building_id,
            "kind": self.kind,
            "sub_id": self.sub_id,
            "gx": int(self.gx),
            "gy": int(self.gy),
            "w": int(self.w),
            "h": int(self.h),
            "owner_id": self.owner_id,
            "variant": int(self.variant),
            "zone": self.zone,
            "location_score": int(self.location_score),
            "job_id": self.job_id,
            "good_id": self.good_id,
            "tier": int(self.tier),
            "asset_key": self.asset_key,
            "facing": normalize_facing(self.facing),
            "target_kind": self.target_kind,
            "target_sub_id": self.target_sub_id,
        }

    @classmethod
    def from_dict(cls, d: Mapping[str, Any]) -> "GridBuilding":
        return cls(
            building_id=str(d["building_id"]),
            kind=str(d["kind"]),
            sub_id=str(d.get("sub_id", "")),
            gx=int(d["gx"]),
            gy=int(d["gy"]),
            w=int(d["w"]),
            h=int(d["h"]),
            owner_id=str(d.get("owner_id", "city")),
            variant=int(d.get("variant", 1)),
            zone=str(d.get("zone", ZONE_A)),
            location_score=int(d.get("location_score", DEFAULT_SCORE_OUTER)),
            job_id=str(d.get("job_id", "")),
            good_id=str(d.get("good_id", "")),
            tier=int(d.get("tier", 1)),
            asset_key=str(d.get("asset_key", "")),
            facing=normalize_facing(str(d.get("facing", FACING_SW))),
            target_kind=str(d.get("target_kind", "")),
            target_sub_id=str(d.get("target_sub_id", "")),
        )


@dataclass(frozen=True)
class CityGridTemplate:
    template_id: str
    map_asset_key: str
    default_dock_asset_key: str
    waterfront_side: str
    water_axis: str
    water_min_index: int
    quay_index: int
    zone_a_rect: dict[str, int]
    zone_b_rect: dict[str, int]
    wall_inner: frozenset[tuple[int, int]]
    wall_inner_corners: frozenset[tuple[int, int]]
    wall_outer: frozenset[tuple[int, int]]
    wall_outer_corners: frozenset[tuple[int, int]]
    wall_ring_inner_ordered: tuple[tuple[int, int], ...]
    wall_ring_outer_ordered: tuple[tuple[int, int], ...]
    gate_slots_inner: tuple[dict[str, Any], ...]
    gate_slots_outer: tuple[dict[str, Any], ...]
    gate_pass_inner: frozenset[tuple[int, int]]
    gate_pass_outer: frozenset[tuple[int, int]]
    gate_footprint_cells: frozenset[tuple[int, int]]
    gate_wing_cells: frozenset[tuple[int, int]]
    plaza_reserved: frozenset[tuple[int, int]]
    civic_buildings: tuple[dict[str, Any], ...]
    plaza_props: tuple[dict[str, Any], ...]
    initial_roads: tuple[dict[str, Any], ...]
    water_cells: frozenset[tuple[int, int]]
    quay_cells: frozenset[tuple[int, int]]
    moored_ship_berths: tuple[dict[str, Any], ...]
    ward_phase_x: int
    ward_phase_y: int
    focus_center_xy: tuple[int, int]
    cols: int
    rows: int
    tile_w: int
    tile_h: int
    iso_step_x: int
    iso_step_y: int
    origin_x: int
    origin_y: int
    sprite_scale_permille: int
    ward_net_w: int
    ward_net_h: int
    ward_period_x: int
    ward_period_y: int
    workshop_asset_by_good: dict[str, str]
    light_industry_goods: frozenset[str]

    def gate_pass_cells(self) -> frozenset[tuple[int, int]]:
        return self.gate_pass_inner | self.gate_pass_outer

    def all_wall_cells(self) -> frozenset[tuple[int, int]]:
        return self.wall_inner | self.wall_outer

    def wall_ring_cells(self, stage: int) -> tuple[tuple[int, int], ...]:
        if stage == WALL_STAGE_INNER:
            return self.wall_ring_inner_ordered
        if stage == WALL_STAGE_OUTER:
            return self.wall_ring_outer_ordered
        return ()

    def wall_ring_index_of(self, stage: int, gx: int, gy: int) -> int:
        ring = self.wall_ring_cells(stage)
        target = (int(gx), int(gy))
        try:
            return ring.index(target)
        except ValueError:
            return -1

    def dock_anchor(self) -> tuple[int, int]:
        for cb in self.civic_buildings:
            if str(cb.get("kind", "")) == "dock":
                return (int(cb["gx"]), int(cb["gy"]))
        return self.plaza_center()

    def plaza_center(self) -> tuple[int, int]:
        if not self.plaza_reserved:
            return (self.cols // 2, self.rows // 2)
        sx = sum(c[0] for c in self.plaza_reserved)
        sy = sum(c[1] for c in self.plaza_reserved)
        n = len(self.plaza_reserved)
        return (sx // n, sy // n)


class CityGridCatalog:
    """載入並管理 `city_grid_templates.json`（18 港映射與 3 張地貌模板）。"""

    def __init__(self, raw: Mapping[str, Any]) -> None:
        self.raw = dict(raw)
        g = raw["grid"]
        self.cols = int(g["cols"])
        self.rows = int(g["rows"])
        self.sprite_scale_permille = int(g.get("sprite_scale_permille", DEFAULT_SPRITE_SCALE_PERMILLE))
        self.workshop_asset_by_good = {str(k): str(v) for k, v in raw["workshop_asset_by_good"].items()}
        self.light_industry_goods = frozenset(str(x) for x in raw.get("light_industry_goods", []))
        self.port_template_map: dict[str, dict[str, Any]] = {
            str(cid): {
                "template_id": str(v["template_id"]),
                "initial_wall_stage": int(v.get("initial_wall_stage", 0)),
            }
            for cid, v in raw["port_template_map"].items()
        }
        self.templates: dict[str, CityGridTemplate] = {}
        for tid, td in raw["templates"].items():
            gi = tuple(td["gate_slots_inner"])
            go = tuple(td["gate_slots_outer"])
            gp_in = frozenset((int(p[0]), int(p[1])) for gs in gi for p in gs["pass_cells"])
            gp_out = frozenset((int(p[0]), int(p[1])) for gs in go for p in gs["pass_cells"])
            g_foot: set[tuple[int, int]] = set()
            g_channel: set[tuple[int, int]] = set()
            for gs in gi + go:
                gx0, gy0, gw, gh = int(gs["gx"]), int(gs["gy"]), int(gs["w"]), int(gs["h"])
                axis = str(gs.get("axis", "NW_SE"))
                for dy in range(gh):
                    for dx in range(gw):
                        g_foot.add((gx0 + dx, gy0 + dy))
                for p in gs.get("pass_cells", []):
                    px, py = int(p[0]), int(p[1])
                    if axis == "NW_SE":
                        for dy in range(gh):
                            g_channel.add((px, gy0 + dy))
                    else:
                        for dx in range(gw):
                            g_channel.add((gx0 + dx, py))
            gate_footprint = frozenset(g_foot)
            gate_wings = frozenset(g_foot - g_channel)
            fc = td.get("focus_center_xy", [1600, 1280])
            wr = td.get("wall_rings", {})
            raw_ring_in = wr.get("inner", td["wall_corridor_inner"])
            raw_ring_out = wr.get("outer", td["wall_corridor_outer"])
            ring_in = tuple((int(c[0]), int(c[1])) for c in raw_ring_in)
            ring_out = tuple((int(c[0]), int(c[1])) for c in raw_ring_out)
            self.templates[str(tid)] = CityGridTemplate(
                template_id=str(tid),
                map_asset_key=str(td["map_asset_key"]),
                default_dock_asset_key=str(td["default_dock_asset_key"]),
                waterfront_side=str(td["waterfront_side"]),
                water_axis=str(td["water_axis"]),
                water_min_index=int(td["water_min_index"]),
                quay_index=int(td["quay_index"]),
                zone_a_rect={str(k): int(v) for k, v in td["zone_a_rect"].items()},
                zone_b_rect={str(k): int(v) for k, v in td["zone_b_rect"].items()},
                wall_inner=frozenset((int(c[0]), int(c[1])) for c in td["wall_corridor_inner"]),
                wall_inner_corners=frozenset(
                    (int(c[0]), int(c[1])) for c in td["wall_corridor_inner_corners"]
                ),
                wall_outer=frozenset((int(c[0]), int(c[1])) for c in td["wall_corridor_outer"]),
                wall_outer_corners=frozenset(
                    (int(c[0]), int(c[1])) for c in td["wall_corridor_outer_corners"]
                ),
                wall_ring_inner_ordered=ring_in,
                wall_ring_outer_ordered=ring_out,
                gate_slots_inner=gi,
                gate_slots_outer=go,
                gate_pass_inner=gp_in,
                gate_pass_outer=gp_out,
                gate_footprint_cells=gate_footprint,
                gate_wing_cells=gate_wings,
                plaza_reserved=frozenset((int(c[0]), int(c[1])) for c in td["plaza_reserved"]),
                civic_buildings=tuple(dict(cb) for cb in td["civic_buildings"]),
                plaza_props=tuple(dict(pp) for pp in td.get("plaza_props", [])),
                initial_roads=tuple(dict(r) for r in td["initial_roads"]),
                water_cells=frozenset((int(c[0]), int(c[1])) for c in td["water_cells"]),
                quay_cells=frozenset((int(c[0]), int(c[1])) for c in td["quay_cells"]),
                moored_ship_berths=tuple(dict(b) for b in td["moored_ship_berths"]),
                ward_phase_x=int(td["ward_phase_x"]),
                ward_phase_y=int(td["ward_phase_y"]),
                focus_center_xy=(int(fc[0]), int(fc[1])),
                cols=int(g["cols"]),
                rows=int(g["rows"]),
                tile_w=int(g["tile_w"]),
                tile_h=int(g["tile_h"]),
                iso_step_x=int(g["iso_step_x"]),
                iso_step_y=int(g["iso_step_y"]),
                origin_x=int(g["origin_x"]),
                origin_y=int(g["origin_y"]),
                sprite_scale_permille=int(g.get("sprite_scale_permille", DEFAULT_SPRITE_SCALE_PERMILLE)),
                ward_net_w=int(g.get("ward_net_w", 4)),
                ward_net_h=int(g.get("ward_net_h", 6)),
                ward_period_x=int(g.get("ward_period_x", 5)),
                ward_period_y=int(g.get("ward_period_y", 7)),
                workshop_asset_by_good=dict(self.workshop_asset_by_good),
                light_industry_goods=self.light_industry_goods,
            )

    @classmethod
    def load_from_path(cls, path: Path) -> "CityGridCatalog":
        raw = json.loads(path.read_text(encoding="utf-8"), parse_float=_reject_float)
        return cls(raw)

    def template_for_port(self, city_id: str) -> tuple[CityGridTemplate, int]:
        entry = self.port_template_map.get(city_id)
        if entry is None:
            # Deterministic fallback for synthetic unit-test city IDs
            tid = "DeepBay_SW"
            return self.templates[tid], 0
        return self.templates[entry["template_id"]], int(entry["initial_wall_stage"])


@dataclass(frozen=True)
class PlacementPlan:
    ok: bool
    error: str
    gx: int
    gy: int
    w: int
    h: int
    zone: str
    location_score: int
    auto_road_cells: tuple[dict[str, Any], ...]
    cash_cost: int = 0
    material_cost: dict[str, int] = field(default_factory=dict)
    facing: str = FACING_SW


def in_rect(rect: Mapping[str, int], gx: int, gy: int) -> bool:
    return (
        int(rect["gx_min"]) <= gx <= int(rect["gx_max"])
        and int(rect["gy_min"]) <= gy <= int(rect["gy_max"])
    )


def zone_of_cell(tpl: CityGridTemplate, gx: int, gy: int) -> str:
    if in_rect(tpl.zone_a_rect, gx, gy):
        return ZONE_A
    if in_rect(tpl.zone_b_rect, gx, gy):
        return ZONE_B
    return ZONE_C


def _min_manhattan(gx: int, gy: int, targets: frozenset[tuple[int, int]]) -> int:
    if not targets:
        return 999
    best = 999
    for tx, ty in targets:
        d = abs(gx - tx) + abs(gy - ty)
        if d < best:
            best = d
    return best


def _min_manhattan_half(cx2: int, cy2: int, targets: frozenset[tuple[int, int]]) -> int:
    if not targets:
        return 9999
    best = 9999
    for tx, ty in targets:
        d2 = abs(cx2 - 2 * tx) + abs(cy2 - 2 * ty)
        if d2 < best:
            best = d2
    return best


def ward_origin_for_tpl(tpl: CityGridTemplate, gx: int, gy: int) -> tuple[int, int]:
    px = tpl.ward_period_x
    py = tpl.ward_period_y
    ox = tpl.ward_phase_x % px
    oy = tpl.ward_phase_y % py
    wx = ((gx - ox) // px) * px + ox
    wy = ((gy - oy) // py) * py + oy
    return (wx, wy)


def location_score_for_cell(
    tpl: CityGridTemplate,
    wall_stage: int,
    gx: int,
    gy: int,
    rules: CityGridRules | None = None,
) -> int:
    r = rules or CityGridRules()
    z = zone_of_cell(tpl, gx, gy)
    if wall_stage <= WALL_STAGE_NONE:
        if z == ZONE_A and _min_manhattan(gx, gy, tpl.plaza_reserved) <= r.gate_outer_ring_distance:
            return r.zone_score_inner
        if z == ZONE_A:
            return r.zone_score_outer
        return r.zone_score_suburb
    if wall_stage == WALL_STAGE_INNER:
        if z == ZONE_A:
            return r.zone_score_inner
        if z == ZONE_B:
            wx, wy = ward_origin_for_tpl(tpl, gx, gy)
            cx2 = 2 * wx + tpl.ward_net_w - 1
            cy2 = 2 * wy + tpl.ward_net_h - 1
            if _min_manhattan_half(cx2, cy2, tpl.gate_pass_inner) <= 2 * r.gate_outer_ring_distance:
                return r.zone_score_outer
        return r.zone_score_suburb
    # WALL_STAGE_OUTER (wall_stage >= 2): inner wall preserved!
    if z == ZONE_A:
        return r.zone_score_inner
    if z == ZONE_B:
        return r.zone_score_outer
    return r.zone_score_suburb


def road_style_for_cell(tpl: CityGridTemplate, wall_stage: int, gx: int, gy: int) -> str:
    z = zone_of_cell(tpl, gx, gy)
    if z == ZONE_A:
        return ROAD_BLUESTONE
    if wall_stage >= WALL_STAGE_OUTER and z == ZONE_B:
        return ROAD_BLUESTONE
    if (gx, gy) in tpl.gate_pass_inner:
        return ROAD_BLUESTONE
    if wall_stage >= WALL_STAGE_OUTER and (gx, gy) in tpl.gate_pass_outer:
        return ROAD_BLUESTONE
    return ROAD_SUBURB


def is_workshop_allowed_in_zone(
    kind: str,
    good_id: str,
    zone: str,
    wall_stage: int,
    policy: str,
    light_goods: frozenset[str],
) -> bool:
    if kind != "workshop":
        return True
    if policy == "all_zones":
        return True
    if policy == "outside_walls_only":
        if wall_stage >= WALL_STAGE_OUTER:
            return zone == ZONE_C
        return zone in (ZONE_B, ZONE_C)
    if policy == "split_by_industry":
        if good_id in light_goods:
            return True
        if wall_stage >= WALL_STAGE_OUTER:
            return zone == ZONE_C
        return zone in (ZONE_B, ZONE_C)
    raise ValueError(f"未知 workshop_zone_policy：{policy}")


def _housing_asset_for_score(score: int, variant: int) -> str:
    v = 1 if (variant % 2 == 1) else 2
    if score >= 100:
        return f"City_Ming_Res_Inner_v{v}_2x2"
    if score >= 60:
        return f"City_Ming_Res_Outer_v{v}_2x2"
    if variant % 3 == 0:
        return "City_Ming_Res_Suburb_Yard_v1_2x2"
    return f"City_Ming_Res_Suburb_v{v}_2x2"


class PortCityGridState:
    """單港實體棋盤狀態（含存讀檔序列化、免費 A* 鋪路與 6 棟里坊自動選址）。"""

    def __init__(
        self,
        city_id: str,
        template: CityGridTemplate,
        wall_stage: int = WALL_STAGE_NONE,
        rules: CityGridRules | None = None,
    ) -> None:
        self.city_id = city_id
        self.template = template
        self.wall_stage = int(wall_stage)
        self.rules = rules or CityGridRules()
        self.buildings: dict[str, GridBuilding] = {}
        self.roads: dict[tuple[int, int], str] = {}
        self._occupied: dict[tuple[int, int], str] = {}
        self._initial_road_cells: frozenset[tuple[int, int]] = frozenset(
            (int(r["gx"]), int(r["gy"])) for r in template.initial_roads
        )
        self._prop_seq = 1
        self._seed_template_base()

    def _seed_template_base(self) -> None:
        tpl = self.template
        for r in tpl.initial_roads:
            gx, gy = int(r["gx"]), int(r["gy"])
            style = road_style_for_cell(tpl, self.wall_stage, gx, gy)
            self.roads[(gx, gy)] = style
        for cb in tpl.civic_buildings:
            b = GridBuilding(
                building_id=str(cb["id"]),
                kind=str(cb["kind"]),
                sub_id=str(cb["sub_id"]),
                gx=int(cb["gx"]),
                gy=int(cb["gy"]),
                w=int(cb["w"]),
                h=int(cb["h"]),
                owner_id="city",
                zone=zone_of_cell(tpl, int(cb["gx"]), int(cb["gy"])),
                location_score=location_score_for_cell(
                    tpl, self.wall_stage, int(cb["gx"]), int(cb["gy"]), self.rules
                ),
                asset_key=str(cb.get("asset_key", "")),
            )
            self._register_building(b)
        for pp in tpl.plaza_props:
            b = GridBuilding(
                building_id=str(pp["id"]),
                kind=str(pp["kind"]),
                sub_id=str(pp["sub_id"]),
                gx=int(pp["gx"]),
                gy=int(pp["gy"]),
                w=int(pp["w"]),
                h=int(pp["h"]),
                owner_id="city",
                zone=ZONE_A,
                location_score=self.rules.zone_score_inner,
                asset_key=str(pp.get("asset_key", "")),
            )
            self._register_building(b)

    def _register_building(self, b: GridBuilding) -> None:
        self.buildings[b.building_id] = b
        for dy in range(b.h):
            for dx in range(b.w):
                self._occupied[(b.gx + dx, b.gy + dy)] = b.building_id

    def _unregister_building(self, bid: str) -> GridBuilding | None:
        b = self.buildings.pop(bid, None)
        if b is None:
            return None
        for dy in range(b.h):
            for dx in range(b.w):
                c = (b.gx + dx, b.gy + dy)
                if self._occupied.get(c) == bid:
                    del self._occupied[c]
        return b

    def get_building_by_id(self, building_id: str) -> GridBuilding | None:
        return self.buildings.get(building_id)

    def find_building_by_sub_id(self, sub_id: str) -> GridBuilding | None:
        target = str(sub_id)
        for bid in sorted(self.buildings.keys()):
            b = self.buildings[bid]
            if b.sub_id == target:
                return b
        return None

    def remove_building(self, building_id: str) -> dict[str, Any] | None:
        b = self._unregister_building(building_id)
        if b is None:
            return None
        self._prune_dead_end_road_stubs()
        return {
            "building_id": b.building_id,
            "kind": b.kind,
            "sub_id": b.sub_id,
            "gx": int(b.gx),
            "gy": int(b.gy),
            "w": int(b.w),
            "h": int(b.h),
            "facing": normalize_facing(b.facing),
            "good_id": b.good_id,
            "tier": int(b.tier),
            "variant": int(b.variant),
            "owner_id": b.owner_id,
        }

    def set_building_owner(self, building_id: str, new_owner_id: str) -> bool:
        b = self.buildings.get(building_id)
        if b is None:
            return False
        b.owner_id = str(new_owner_id)
        return True

    def zone_ring_of_building(
        self, building_id: str, default_ring: str = "city_outer"
    ) -> str:
        b = self.buildings.get(building_id)
        if b is None:
            return default_ring
        if b.location_score >= self.rules.zone_score_inner:
            return "inner_core"
        if b.location_score >= self.rules.zone_score_outer:
            return "city_outer"
        return "suburb"

    def is_in_bounds(self, gx: int, gy: int) -> bool:
        return 0 <= gx < self.template.cols and 0 <= gy < self.template.rows

    def is_cell_blocked_for_building(self, gx: int, gy: int) -> str | None:
        if not self.is_in_bounds(gx, gy):
            return "out_of_bounds"
        c = (gx, gy)
        if c in self.template.water_cells:
            return "water"
        if c in self.template.quay_cells:
            return "quay"
        if c in self.template.plaza_reserved:
            return "plaza_reserved"
        if c in self.template.wall_inner or c in self.template.wall_outer or c in self.template.gate_footprint_cells:
            return "wall_corridor"
        if c in self.roads:
            return "road"
        if c in self._occupied:
            return "occupied"
        return None

    def is_cell_walkable_for_road(self, gx: int, gy: int) -> bool:
        if not self.is_in_bounds(gx, gy):
            return False
        c = (gx, gy)
        if c in self.template.water_cells or c in self.template.quay_cells:
            return False
        if c in self.template.plaza_reserved:
            return False
        if c in self._occupied:
            return False
        if c in self.template.gate_wing_cells:
            return False
        if c in self.template.wall_inner or c in self.template.wall_outer:
            return c in self.template.gate_pass_cells()
        return True

    def _road_targets(self) -> set[tuple[int, int]]:
        return set(self.roads.keys()) | set(self.template.plaza_reserved)

    @staticmethod
    def door_adjacent_cells(gx: int, gy: int, w: int, h: int, facing: str) -> list[tuple[int, int]]:
        f = normalize_facing(facing)
        if f == FACING_SE:
            return [(gx + w, gy + dy) for dy in range(h)]
        return [(gx + dx, gy + h) for dx in range(w)]

    def _is_cell_in_intact_vacant_2x2_lot(
        self, gx: int, gy: int, footprint: set[tuple[int, int]]
    ) -> bool:
        if not self.is_in_bounds(gx, gy):
            return False
        wx, wy = self._ward_origin_of(gx, gy)
        lx = gx - wx
        ly = gy - wy
        if lx < 0 or ly < 0 or lx >= self.template.ward_net_w or ly >= self.template.ward_net_h:
            return False
        sx = wx + (lx // 2) * 2
        sy = wy + (ly // 2) * 2
        if sx < 0 or sy < 0 or sx + 1 >= self.template.cols or sy + 1 >= self.template.rows:
            return False
        for dy in range(2):
            for dx in range(2):
                cx, cy = sx + dx, sy + dy
                if (cx, cy) in footprint:
                    return False
                if self.is_cell_blocked_for_building(cx, cy) is not None:
                    return False
        return True

    def _protected_buildable_2x2_cells(
        self, footprint: set[tuple[int, int]]
    ) -> set[tuple[int, int]]:
        tpl = self.template
        px = tpl.ward_period_x
        py = tpl.ward_period_y
        ox = tpl.ward_phase_x % px
        oy = tpl.ward_phase_y % py
        lot_cols = tpl.ward_net_w // 2
        lot_rows = tpl.ward_net_h // 2
        protected: set[tuple[int, int]] = set()
        for wy in range(oy - py, tpl.rows - 1, py):
            for wx in range(ox - px, tpl.cols - 1, px):
                for row_i in range(lot_rows):
                    for col_i in range(lot_cols):
                        sx = wx + col_i * 2
                        sy = wy + row_i * 2
                        if sx < 0 or sy < 0 or sx + 1 >= tpl.cols or sy + 1 >= tpl.rows:
                            continue
                        c0 = (sx, sy)
                        c1 = (sx + 1, sy)
                        c2 = (sx, sy + 1)
                        c3 = (sx + 1, sy + 1)
                        if c0 in footprint or c1 in footprint or c2 in footprint or c3 in footprint:
                            continue
                        if (
                            self.is_cell_blocked_for_building(sx, sy) is not None
                            or self.is_cell_blocked_for_building(sx + 1, sy) is not None
                            or self.is_cell_blocked_for_building(sx, sy + 1) is not None
                            or self.is_cell_blocked_for_building(sx + 1, sy + 1) is not None
                        ):
                            continue
                        protected.add(c0)
                        protected.add(c1)
                        protected.add(c2)
                        protected.add(c3)
        return protected

    def choose_auto_facing(self, gx: int, gy: int, w: int = 2, h: int = 2) -> str:
        targets = self._road_targets()
        sw_cells = self.door_adjacent_cells(gx, gy, w, h, FACING_SW)
        se_cells = self.door_adjacent_cells(gx, gy, w, h, FACING_SE)
        sw_adj = sum(1 for c in sw_cells if c in targets)
        se_adj = sum(1 for c in se_cells if c in targets)
        if sw_adj > se_adj:
            return FACING_SW
        if se_adj > sw_adj:
            return FACING_SE
        if sw_adj == 0 and se_adj == 0:
            footprint = {(gx + dx, gy + dy) for dy in range(h) for dx in range(w)}
            sw_prot = sum(
                1 for c in sw_cells if self._is_cell_in_intact_vacant_2x2_lot(c[0], c[1], footprint)
            )
            se_prot = sum(
                1 for c in se_cells if self._is_cell_in_intact_vacant_2x2_lot(c[0], c[1], footprint)
            )
            if sw_prot < se_prot:
                return FACING_SW
            if se_prot < sw_prot:
                return FACING_SE
            sw_walk = sum(1 for c in sw_cells if self.is_cell_walkable_for_road(c[0], c[1]))
            se_walk = sum(1 for c in se_cells if self.is_cell_walkable_for_road(c[0], c[1]))
            if sw_walk > se_walk:
                return FACING_SW
            if se_walk > sw_walk:
                return FACING_SE
        # Deterministic fallback when tied
        return FACING_SW if ((gx + gy) % 2 == 0) else FACING_SE

    def _is_road_or_plaza(
        self, gx: int, gy: int, extra_roads: set[tuple[int, int]] | None = None
    ) -> bool:
        c = (gx, gy)
        if c in self.roads or c in self.template.plaza_reserved:
            return True
        if extra_roads is not None and c in extra_roads:
            return True
        return False

    def _would_create_parallel_road(
        self,
        gx: int,
        gy: int,
        axis: str = "",
        extra_roads: set[tuple[int, int]] | None = None,
    ) -> bool:
        # 1. Prevent completing any 2x2 block of (roads | plaza_reserved)
        for ox in (-1, 0):
            for oy in (-1, 0):
                bx, by = gx + ox, gy + oy
                filled = True
                for dy in (0, 1):
                    for dx in (0, 1):
                        cx, cy = bx + dx, by + dy
                        if (cx, cy) == (gx, gy):
                            continue
                        if not self._is_road_or_plaza(cx, cy, extra_roads):
                            filled = False
                            break
                    if not filled:
                        break
                if filled:
                    return True
        # 2. Prevent laying a parallel adjacent road cell next to an existing same-axis road/plaza edge
        if axis == "h":
            for ny in (gy - 1, gy + 1):
                if self._is_road_or_plaza(gx, ny, extra_roads) and (
                    self._is_road_or_plaza(gx - 1, ny, extra_roads)
                    or self._is_road_or_plaza(gx + 1, ny, extra_roads)
                ):
                    return True
        elif axis == "v":
            for nx in (gx - 1, gx + 1):
                if self._is_road_or_plaza(nx, gy, extra_roads) and (
                    self._is_road_or_plaza(nx, gy - 1, extra_roads)
                    or self._is_road_or_plaza(nx, gy + 1, extra_roads)
                ):
                    return True
        return False

    def _prune_dead_end_road_stubs(self) -> int:
        tpl = self.template
        gate_pass = tpl.gate_pass_cells()
        gate_cells: set[tuple[int, int]] = set(gate_pass)
        for gs in tpl.gate_slots_inner + tpl.gate_slots_outer:
            gx0, gy0, gw, gh = int(gs["gx"]), int(gs["gy"]), int(gs["w"]), int(gs["h"])
            for dy in range(gh):
                for dx in range(gw):
                    gate_cells.add((gx0 + dx, gy0 + dy))
        removed = 0
        changed = True
        while changed:
            changed = False
            to_remove: list[tuple[int, int]] = []
            for rx, ry in sorted(self.roads.keys()):
                rc = (rx, ry)
                if rc in self._initial_road_cells or rc in gate_pass:
                    continue
                road_deg = 0
                touches_bldg_or_gate = False
                for nx, ny in ((rx - 1, ry), (rx + 1, ry), (rx, ry - 1), (rx, ry + 1)):
                    nc = (nx, ny)
                    if nc in self.roads or nc in tpl.plaza_reserved:
                        road_deg += 1
                    if nc in self._occupied or nc in gate_cells:
                        touches_bldg_or_gate = True
                if road_deg <= 1 and not touches_bldg_or_gate:
                    to_remove.append(rc)
            for rc in to_remove:
                del self.roads[rc]
                removed += 1
                changed = True
        return removed

    def _run_astar_from_starts(
        self,
        starts: list[tuple[int, int]],
        footprint: set[tuple[int, int]],
        targets: set[tuple[int, int]],
        target_list: list[tuple[int, int]],
        protected_cells: set[tuple[int, int]] | None = None,
        avoid_parallel: bool = True,
    ) -> list[dict[str, Any]]:
        if not starts:
            return []
        prot = protected_cells if protected_cells is not None else set()

        def h_cost(x: int, y: int) -> int:
            best = 9999
            for tx, ty in target_list:
                d = abs(x - tx) + abs(y - ty)
                if d < best:
                    best = d
                    if best <= 1:
                        break
            return best

        heap: list[tuple[int, int, int, int]] = []
        g_score: dict[tuple[int, int], int] = {}
        parent: dict[tuple[int, int], tuple[int, int] | None] = {}
        for sx, sy in sorted(starts):
            if avoid_parallel and self._would_create_parallel_road(sx, sy):
                continue
            step_cost = ROAD_STEP_BASE_COST + (
                PROTECTED_LOT_ROAD_STEP_PENALTY if (sx, sy) in prot else 0
            )
            g_score[(sx, sy)] = step_cost
            parent[(sx, sy)] = None
            heapq.heappush(heap, (step_cost + h_cost(sx, sy), step_cost, sy, sx))

        found_end: tuple[int, int] | None = None
        while heap:
            _f, g, cy, cx = heapq.heappop(heap)
            if g > g_score.get((cx, cy), 10**9):
                continue
            for nx, ny in ((cx - 1, cy), (cx + 1, cy), (cx, cy - 1), (cx, cy + 1)):
                if (nx, ny) in targets:
                    found_end = (cx, cy)
                    break
            if found_end is not None:
                break
            for nx, ny in ((cx, cy - 1), (cx - 1, cy), (cx + 1, cy), (cx, cy + 1)):
                if (nx, ny) in footprint or not self.is_cell_walkable_for_road(nx, ny):
                    continue
                if avoid_parallel:
                    step_axis = "h" if nx != cx else "v"
                    if self._would_create_parallel_road(nx, ny, axis=step_axis):
                        continue
                step_cost = ROAD_STEP_BASE_COST + (
                    PROTECTED_LOT_ROAD_STEP_PENALTY if (nx, ny) in prot else 0
                )
                ng = g + step_cost
                if ng < g_score.get((nx, ny), 10**9):
                    g_score[(nx, ny)] = ng
                    parent[(nx, ny)] = (cx, cy)
                    heapq.heappush(heap, (ng + h_cost(nx, ny), ng, ny, nx))

        if found_end is None:
            return []
        path: list[tuple[int, int]] = []
        cur: tuple[int, int] | None = found_end
        while cur is not None:
            path.append(cur)
            cur = parent[cur]
        path.reverse()
        return [
            {
                "gx": px,
                "gy": py,
                "style": road_style_for_cell(self.template, self.wall_stage, px, py),
            }
            for px, py in path
        ]

    def _plan_auto_road_cells(
        self,
        gx: int,
        gy: int,
        w: int,
        h: int,
        facing: str = FACING_SW,
        prefer_unprotected_front: bool = False,
    ) -> list[dict[str, Any]]:
        targets = self._road_targets()
        if not targets:
            return []
        footprint: set[tuple[int, int]] = set()
        for dy in range(h):
            for dx in range(w):
                footprint.add((gx + dx, gy + dy))

        # Check if footprint already touches any road or plaza cell
        for fx, fy in sorted(footprint):
            for nx, ny in ((fx - 1, fy), (fx + 1, fy), (fx, fy - 1), (fx, fy + 1)):
                if (nx, ny) not in footprint and (nx, ny) in targets:
                    return []

        protected_cells = self._protected_buildable_2x2_cells(footprint)

        door_set = set(self.door_adjacent_cells(gx, gy, w, h, facing))
        front_starts: list[tuple[int, int]] = []
        seen_front: set[tuple[int, int]] = set()
        for nx, ny in sorted(door_set):
            if (nx, ny) not in footprint and (nx, ny) not in seen_front and self.is_cell_walkable_for_road(nx, ny):
                seen_front.add((nx, ny))
                front_starts.append((nx, ny))

        flank_starts: list[tuple[int, int]] = []
        seen_flank: set[tuple[int, int]] = set()
        for fx, fy in sorted(footprint):
            for nx, ny in ((fx - 1, fy), (fx + 1, fy), (fx, fy - 1), (fx, fy + 1)):
                if (nx, ny) in footprint or (nx, ny) in seen_front or (nx, ny) in seen_flank:
                    continue
                if self.is_cell_walkable_for_road(nx, ny):
                    seen_flank.add((nx, ny))
                    flank_starts.append((nx, ny))

        target_list = sorted(targets)
        for avoid_parallel in (True, False):
            # When facing is auto-selected, avoid punching the road into an intact vacant 2×2 lot
            # if an unprotected corridor front or flank start is reachable.
            if prefer_unprotected_front:
                front_open = [c for c in front_starts if c not in protected_cells]
                if front_open:
                    open_door_path = self._run_astar_from_starts(
                        front_open, footprint, targets, target_list, protected_cells, avoid_parallel=avoid_parallel
                    )
                    if open_door_path:
                        return open_door_path
                flank_open = [c for c in flank_starts if c not in protected_cells]
                if flank_open:
                    open_flank_path = self._run_astar_from_starts(
                        flank_open, footprint, targets, target_list, protected_cells, avoid_parallel=avoid_parallel
                    )
                    if open_flank_path:
                        return open_flank_path

            # Phase A: prefer connecting road to the building's front door edge
            if front_starts:
                door_path = self._run_astar_from_starts(
                    front_starts, footprint, targets, target_list, protected_cells, avoid_parallel=avoid_parallel
                )
                if door_path:
                    return door_path

            # Phase B: fallback to any open flank edge (guarantees reachability under 田-shaped occlusion)
            if flank_starts:
                flank_path = self._run_astar_from_starts(
                    flank_starts, footprint, targets, target_list, protected_cells, avoid_parallel=avoid_parallel
                )
                if flank_path:
                    return flank_path
        return []

    def plan_building_placement(
        self,
        kind: str,
        sub_id: str,
        gx: int,
        gy: int,
        w: int = 2,
        h: int = 2,
        good_id: str = "",
        policy_override: str | None = None,
        facing: str = "",
    ) -> PlacementPlan:
        policy = policy_override if policy_override is not None else self.rules.workshop_zone_policy
        z = zone_of_cell(self.template, gx, gy)
        loc_score = location_score_for_cell(self.template, self.wall_stage, gx, gy, self.rules)
        explicit_facing = bool(facing)
        eff_facing = normalize_facing(facing) if explicit_facing else self.choose_auto_facing(gx, gy, w, h)
        for dy in range(h):
            for dx in range(w):
                reason = self.is_cell_blocked_for_building(gx + dx, gy + dy)
                if reason is not None:
                    return PlacementPlan(False, reason, gx, gy, w, h, z, loc_score, (), facing=eff_facing)
                cz = zone_of_cell(self.template, gx + dx, gy + dy)
                if not is_workshop_allowed_in_zone(
                    kind, good_id, cz, self.wall_stage, policy, self.template.light_industry_goods
                ):
                    return PlacementPlan(
                        False, "workshop_zone_policy_denied", gx, gy, w, h, cz, loc_score, (), facing=eff_facing
                    )
        auto_roads = self._plan_auto_road_cells(
            gx, gy, w, h, eff_facing, prefer_unprotected_front=not explicit_facing
        )
        return PlacementPlan(
            ok=True,
            error="",
            gx=gx,
            gy=gy,
            w=w,
            h=h,
            zone=z,
            location_score=loc_score,
            auto_road_cells=tuple(auto_roads),
            cash_cost=0,
            material_cost={},
            facing=eff_facing,
        )

    def _is_non_civic_bldg_cell(self, gx: int, gy: int) -> bool:
        bid = self._occupied.get((gx, gy))
        if bid is None:
            return False
        b = self.buildings.get(bid)
        if b is None:
            return False
        return b.kind not in ("prop", "foliage", "dock", "shipyard", "yamen", "market", "broker", "tavern")

    def _violates_contiguous_span(
        self, gx: int, gy: int, w: int, h: int, kind: str, zone: str
    ) -> bool:
        max_span = (
            self.rules.max_suburb_industrial_span_cells
            if (kind == "workshop" and zone == ZONE_C)
            else self.rules.max_block_span_cells
        )
        # Check horizontal contiguous run along each row covered by (gx..gx+w-1, gy..gy+h-1)
        for ry in range(gy, gy + h):
            lo = gx
            while lo - 1 >= 0 and self._is_non_civic_bldg_cell(lo - 1, ry):
                lo -= 1
            hi = gx + w - 1
            while hi + 1 < self.template.cols and self._is_non_civic_bldg_cell(hi + 1, ry):
                hi += 1
            if (hi - lo + 1) > max_span:
                return True
        # Check vertical contiguous run along each col covered
        for rx in range(gx, gx + w):
            lo = gy
            while lo - 1 >= 0 and self._is_non_civic_bldg_cell(rx, lo - 1):
                lo -= 1
            hi = gy + h - 1
            while hi + 1 < self.template.rows and self._is_non_civic_bldg_cell(rx, hi + 1):
                hi += 1
            if (hi - lo + 1) > max_span:
                return True
        return False

    def _ward_origin_of(self, gx: int, gy: int) -> tuple[int, int]:
        return ward_origin_for_tpl(self.template, gx, gy)

    def _ward_building_count(self, wx: int, wy: int) -> int:
        nw, nh = self.template.ward_net_w, self.template.ward_net_h
        seen: set[str] = set()
        for dy in range(nh):
            for dx in range(nw):
                bid = self._occupied.get((wx + dx, wy + dy))
                if bid is not None:
                    b = self.buildings.get(bid)
                    if b is not None and b.kind not in ("prop", "foliage"):
                        seen.add(bid)
        return len(seen)

    def _ensure_ward_perimeter_roads(self, wx: int, wy: int) -> list[dict[str, Any]]:
        nw, nh = self.template.ward_net_w, self.template.ward_net_h
        added: list[dict[str, Any]] = []
        border_cells: list[tuple[int, int, str]] = []
        for dx in range(0, nw):
            border_cells.append((wx + dx, wy - 1, "h"))
            border_cells.append((wx + dx, wy + nh, "h"))
        for dy in range(0, nh):
            border_cells.append((wx - 1, wy + dy, "v"))
            border_cells.append((wx + nw, wy + dy, "v"))
        border_cells.extend(
            [
                (wx - 1, wy - 1, ""),
                (wx + nw, wy - 1, ""),
                (wx - 1, wy + nh, ""),
                (wx + nw, wy + nh, ""),
            ]
        )
        for cx, cy, axis in border_cells:
            if (cx, cy) in self.roads:
                continue
            if not self.is_cell_walkable_for_road(cx, cy):
                continue
            if self._would_create_parallel_road(cx, cy, axis=axis):
                continue
            st = road_style_for_cell(self.template, self.wall_stage, cx, cy)
            self.roads[(cx, cy)] = st
            added.append({"gx": cx, "gy": cy, "style": st})
        return added

    def _maybe_seed_ward_prop(self, wx: int, wy: int) -> None:
        if self._ward_building_count(wx, wy) < 5:
            return
        nw, nh = self.template.ward_net_w, self.template.ward_net_h
        # Only look for 1x1 leftover pockets around the ward's perimeter corners/edges
        candidates: list[tuple[int, int]] = [
            (wx - 1, wy - 1),
            (wx + nw, wy + nh),
            (wx + nw, wy - 1),
            (wx - 1, wy + nh),
        ]
        # Prefer placing 1 prop per ward
        for b in self.buildings.values():
            if b.kind in ("prop", "foliage") and wx - 1 <= b.gx <= wx + nw and wy - 1 <= b.gy <= wy + nh:
                return
        for cx, cy in candidates:
            if self.is_cell_blocked_for_building(cx, cy) is None:
                kind = "prop" if (self._prop_seq % 3 == 1) else "foliage"
                sub_id = "well" if kind == "prop" else ("pine" if self._prop_seq % 2 == 0 else "willow")
                akey = (
                    "City_Ming_Infra_Props_Well_1x1"
                    if sub_id == "well"
                    else (
                        "City_Ming_Infra_Foliage_Pine_1x1"
                        if sub_id == "pine"
                        else "City_Ming_Infra_Foliage_WillowBamboo_1x1"
                    )
                )
                pb = GridBuilding(
                    building_id=f"auto_prop_{self._prop_seq:04d}",
                    kind=kind,
                    sub_id=sub_id,
                    gx=cx,
                    gy=cy,
                    w=1,
                    h=1,
                    owner_id="city",
                    zone=zone_of_cell(self.template, cx, cy),
                    location_score=location_score_for_cell(
                        self.template, self.wall_stage, cx, cy, self.rules
                    ),
                    asset_key=akey,
                )
                self._prop_seq += 1
                self._register_building(pb)
                return

    @staticmethod
    def _housing_target_match_rank(target_score: int, cell_score: int) -> int:
        if target_score <= 0:
            return 0
        if target_score >= 100:
            return 0 if cell_score >= 100 else 1
        if target_score >= 60:
            return 0 if (60 <= cell_score < 100) else 1
        return 0 if (0 < cell_score < 60) else 1

    def choose_ward_placement(
        self,
        kind: str,
        sub_id: str = "",
        good_id: str = "",
        w: int = 2,
        h: int = 2,
        preferred_zone: str = "",
        policy_override: str | None = None,
        target_location_score: int = 0,
    ) -> PlacementPlan | None:
        tpl = self.template
        policy = policy_override if policy_override is not None else self.rules.workshop_zone_policy
        plaza_cx, plaza_cy = tpl.plaza_center()
        px, py = tpl.ward_period_x, tpl.ward_period_y
        ox, oy = tpl.ward_phase_x % px, tpl.ward_phase_y % py

        # Pass 1: exact 6-building enclosed ward slots (2x3 of 2x2)
        candidates: list[tuple[tuple[int, int, int, int, int, int], PlacementPlan]] = []
        for wy in range(oy, tpl.rows - h + 1, py):
            for wx in range(ox, tpl.cols - w + 1, px):
                wcnt = self._ward_building_count(wx, wy)
                for row_i in range(3):  # 3 rows * 2 = 6 cells
                    for col_i in range(2):  # 2 cols * 2 = 4 cells
                        gx = wx + col_i * 2
                        gy = wy + row_i * 2
                        z = zone_of_cell(tpl, gx, gy)
                        if not is_workshop_allowed_in_zone(
                            kind, good_id, z, self.wall_stage, policy, tpl.light_industry_goods
                        ):
                            continue
                        if self._violates_contiguous_span(gx, gy, w, h, kind, z):
                            continue
                        # Fast block check before running A*
                        blocked = False
                        for dy in range(h):
                            for dx in range(w):
                                if self.is_cell_blocked_for_building(gx + dx, gy + dy) is not None:
                                    blocked = True
                                    break
                            if blocked:
                                break
                        if blocked:
                            continue
                        lscore = location_score_for_cell(tpl, self.wall_stage, gx, gy, self.rules)
                        dist = abs(gx - plaza_cx) + abs(gy - plaza_cy)
                        if kind == "warehouse":
                            # Close to harbor quay flank (leaves Market front clear!)
                            dock_gx, dock_gy = tpl.dock_anchor()
                            wh_tx = dock_gx - 3 if tpl.waterfront_side == "SW" else dock_gx - 1
                            wh_ty = dock_gy - 1 if tpl.waterfront_side == "SW" else dock_gy - 3
                            dist = abs(gx - wh_tx) + abs(gy - wh_ty)
                            pref_rank = 0 if z == ZONE_A else (1 if z == ZONE_B else 2)
                            partial_rank = 0 if (0 < wcnt < 6) else 1
                            score_key = (pref_rank, partial_rank, dist, gy, gx, 0)
                        elif kind == "workshop":
                            if preferred_zone and z == preferred_zone:
                                pref_rank = 0
                            elif z == ZONE_B:
                                pref_rank = 0
                            elif z == ZONE_C:
                                pref_rank = 1
                            else:
                                pref_rank = 2
                            partial_rank = 0 if (0 < wcnt < 6) else 1
                            score_key = (pref_rank, partial_rank, dist, gy, gx, 0)
                        else:
                            # Housing: match target location_score tier first, then higher location_score, then fill partial wards!
                            pref_rank = 0 if (not preferred_zone or z == preferred_zone) else 1
                            match_rank = self._housing_target_match_rank(target_location_score, lscore)
                            partial_rank = 0 if (0 < wcnt < 6) else 1
                            score_key = (pref_rank * 2 + match_rank, -lscore, partial_rank, dist, gy, gx)
                        plan = PlacementPlan(True, "", gx, gy, w, h, z, lscore, (), 0, {})
                        candidates.append((score_key, plan))

        if candidates:
            candidates.sort(key=lambda item: item[0])
            best = candidates[0][1]
            # Run exact A* road plan for chosen winning slot
            return self.plan_building_placement(
                kind, sub_id, best.gx, best.gy, w, h, good_id=good_id, policy_override=policy_override
            )

        # Pass 2: fallback scan over any legal non-snake cell
        fallback: list[tuple[tuple[int, int, int, int, int], int, int]] = []
        for gy in range(tpl.rows - h + 1):
            for gx in range(tpl.cols - w + 1):
                z = zone_of_cell(tpl, gx, gy)
                if not is_workshop_allowed_in_zone(
                    kind, good_id, z, self.wall_stage, policy, tpl.light_industry_goods
                ):
                    continue
                if self._violates_contiguous_span(gx, gy, w, h, kind, z):
                    continue
                blocked = False
                for dy in range(h):
                    for dx in range(w):
                        if self.is_cell_blocked_for_building(gx + dx, gy + dy) is not None:
                            blocked = True
                            break
                    if blocked:
                        break
                if blocked:
                    continue
                lscore = location_score_for_cell(tpl, self.wall_stage, gx, gy, self.rules)
                dist = abs(gx - plaza_cx) + abs(gy - plaza_cy)
                match_rank = self._housing_target_match_rank(target_location_score, lscore) if kind == "housing" else 0
                key = (match_rank, -lscore if kind == "housing" else 0, dist, gy, gx)
                fallback.append((key, gx, gy))
        if not fallback:
            return None
        fallback.sort(key=lambda item: item[0])
        _, fx, fy = fallback[0]
        return self.plan_building_placement(
            kind, sub_id, fx, fy, w, h, good_id=good_id, policy_override=policy_override
        )

    def place_building(
        self,
        building_id: str,
        kind: str,
        sub_id: str = "",
        owner_id: str = "city",
        good_id: str = "",
        tier: int = 1,
        variant: int = 1,
        gx: int | None = None,
        gy: int | None = None,
        w: int = 2,
        h: int = 2,
        preferred_zone: str = "",
        facing: str = "",
        target_location_score: int = 0,
    ) -> GridBuilding | None:
        if building_id in self.buildings:
            return self.buildings[building_id]
        if gx is None or gy is None:
            plan = self.choose_ward_placement(
                kind,
                sub_id=sub_id,
                good_id=good_id,
                w=w,
                h=h,
                preferred_zone=preferred_zone,
                target_location_score=target_location_score,
            )
        else:
            plan = self.plan_building_placement(
                kind, sub_id, gx, gy, w=w, h=h, good_id=good_id, facing=facing
            )
        if plan is None or not plan.ok:
            return None

        # Lay free A* connecting road cells
        for rc in plan.auto_road_cells:
            self.roads[(int(rc["gx"]), int(rc["gy"]))] = str(rc["style"])

        akey = ""
        if kind == "housing":
            akey = _housing_asset_for_score(plan.location_score, variant)
        elif kind == "workshop":
            akey = self.template.workshop_asset_by_good.get(good_id, "")
        elif kind == "warehouse":
            akey = "City_Ming_Core_Warehouse_2x2"
        elif kind == "construction":
            akey = "City_Ming_Core_Construct_Large_3x3" if (w >= 3 or h >= 3) else "City_Ming_Core_Construct_Small_2x2"

        eff_facing = normalize_facing(facing) if facing else normalize_facing(plan.facing)
        b = GridBuilding(
            building_id=building_id,
            kind=kind,
            sub_id=sub_id,
            gx=plan.gx,
            gy=plan.gy,
            w=plan.w,
            h=plan.h,
            owner_id=owner_id,
            variant=variant,
            zone=plan.zone,
            location_score=plan.location_score,
            good_id=good_id,
            tier=tier,
            asset_key=akey,
            facing=eff_facing,
        )
        self._register_building(b)
        wx, wy = self._ward_origin_of(b.gx, b.gy)
        if self._ward_building_count(wx, wy) >= 2:
            self._ensure_ward_perimeter_roads(wx, wy)
        if self._ward_building_count(wx, wy) >= 5:
            self._maybe_seed_ward_prop(wx, wy)
        self._prune_dead_end_road_stubs()
        return b

    def place_construction_site(
        self,
        job_id: str,
        target_kind: str,
        target_sub_id: str = "",
        owner_id: str = "city",
        good_id: str = "",
        tier: int = 1,
        variant: int = 1,
        gx: int | None = None,
        gy: int | None = None,
        w: int = 2,
        h: int = 2,
        facing: str = "",
    ) -> GridBuilding | None:
        bid = f"site_{job_id}"
        b = self.place_building(
            building_id=bid,
            kind="construction",
            sub_id=target_sub_id,
            owner_id=owner_id,
            good_id=good_id,
            tier=tier,
            variant=variant,
            gx=gx,
            gy=gy,
            w=w,
            h=h,
            facing=facing,
        )
        if b is None:
            return None
        b.job_id = job_id
        b.target_kind = target_kind
        b.target_sub_id = target_sub_id
        b.asset_key = (
            "City_Ming_Core_Construct_Large_3x3"
            if (w >= 3 or h >= 3)
            else ("City_Ming_Core_Construct_Med_2x2" if target_kind == "workshop" else "City_Ming_Core_Construct_Small_2x2")
        )
        return b

    def complete_construction_site(
        self, job_id: str, final_building_id: str = ""
    ) -> GridBuilding | None:
        site_id = f"site_{job_id}"
        site = self.buildings.get(site_id)
        if site is None:
            for cand in self.buildings.values():
                if cand.kind == "construction" and cand.job_id == job_id:
                    site = cand
                    site_id = cand.building_id
                    break
        if site is None:
            return None
        new_id = final_building_id or site.target_sub_id or f"bldg_{job_id}"
        self._unregister_building(site_id)
        kind = site.target_kind or "housing"
        akey = ""
        if kind == "housing":
            akey = _housing_asset_for_score(site.location_score, site.variant)
        elif kind == "workshop":
            akey = self.template.workshop_asset_by_good.get(site.good_id, "")
        elif kind == "warehouse":
            akey = "City_Ming_Core_Warehouse_2x2"
        done = GridBuilding(
            building_id=new_id,
            kind=kind,
            sub_id=site.target_sub_id,
            gx=site.gx,
            gy=site.gy,
            w=site.w,
            h=site.h,
            owner_id=site.owner_id,
            variant=site.variant,
            zone=site.zone,
            location_score=site.location_score,
            job_id="",
            good_id=site.good_id,
            tier=site.tier,
            asset_key=akey,
            facing=normalize_facing(site.facing),
        )
        self._register_building(done)
        return done

    def walled_buildable_fill_pct(self) -> int:
        tpl = self.template
        rect = tpl.zone_a_rect if self.wall_stage <= WALL_STAGE_INNER else tpl.zone_b_rect
        total = 0
        used = 0
        for gy in range(rect["gy_min"], rect["gy_max"] + 1):
            for gx in range(rect["gx_min"], rect["gx_max"] + 1):
                c = (gx, gy)
                if c in tpl.water_cells or c in tpl.quay_cells or c in tpl.plaza_reserved:
                    continue
                if c in tpl.wall_inner or c in tpl.wall_outer or c in tpl.gate_footprint_cells:
                    continue
                total += 1
                if c in self._occupied or c in self.roads:
                    used += 1
        if total <= 0:
            return 0
        return (used * 100) // total

    def upgrade_wall_stage(self, new_stage: int) -> dict[str, Any]:
        target = int(new_stage)
        if target <= self.wall_stage:
            return {"ok": True, "wall_stage": self.wall_stage, "housing_score_updates": {}, "upgraded_roads": 0}
        self.wall_stage = min(WALL_STAGE_OUTER, target)
        upgraded_roads = 0
        for (gx, gy), old_style in list(self.roads.items()):
            ns = road_style_for_cell(self.template, self.wall_stage, gx, gy)
            if ns != old_style:
                self.roads[(gx, gy)] = ns
                upgraded_roads += 1
        score_updates: dict[str, int] = {}
        for b in self.buildings.values():
            new_score = location_score_for_cell(self.template, self.wall_stage, b.gx, b.gy, self.rules)
            b.location_score = new_score
            if b.kind == "housing":
                b.asset_key = _housing_asset_for_score(new_score, b.variant)
                score_updates[b.building_id] = new_score
        return {
            "ok": True,
            "wall_stage": self.wall_stage,
            "housing_score_updates": score_updates,
            "upgraded_roads": upgraded_roads,
        }

    def max_contiguous_building_span(self) -> int:
        best = 0
        for gy in range(self.template.rows):
            cur = 0
            for gx in range(self.template.cols):
                if self._is_non_civic_bldg_cell(gx, gy):
                    cur += 1
                    if cur > best:
                        best = cur
                else:
                    cur = 0
        for gx in range(self.template.cols):
            cur = 0
            for gy in range(self.template.rows):
                if self._is_non_civic_bldg_cell(gx, gy):
                    cur += 1
                    if cur > best:
                        best = cur
                else:
                    cur = 0
        return best

    def verify_integrity(self) -> dict[str, Any]:
        errors: list[str] = []
        tpl = self.template
        for bid, b in sorted(self.buildings.items()):
            if b.kind in ("prop", "foliage") and (b.gx, b.gy) in tpl.plaza_reserved:
                continue
            is_maritime_facility = b.kind in ("dock", "shipyard")
            for dy in range(b.h):
                for dx in range(b.w):
                    cx, cy = b.gx + dx, b.gy + dy
                    c = (cx, cy)
                    if not self.is_in_bounds(cx, cy):
                        errors.append(f"{bid}: out_of_bounds {c}")
                    if c in tpl.water_cells:
                        axis_idx = cy if tpl.water_axis == "gy" else cx
                        is_near_sea = (
                            is_maritime_facility
                            and tpl.water_min_index <= axis_idx <= tpl.water_min_index + 1
                        )
                        if not is_near_sea:
                            errors.append(f"{bid}: in_water {c}")
                    if not is_maritime_facility and c in tpl.quay_cells:
                        errors.append(f"{bid}: in_quay {c}")
                    if c in tpl.plaza_reserved:
                        errors.append(f"{bid}: in_plaza {c}")
                    if c in tpl.wall_inner or c in tpl.wall_outer or c in tpl.gate_footprint_cells:
                        errors.append(f"{bid}: in_wall {c}")
                    if c in self.roads:
                        errors.append(f"{bid}: overlaps_road {c}")
        return {"ok": len(errors) == 0, "errors": errors}

    def export_state(self) -> dict[str, Any]:
        return {
            "city_id": self.city_id,
            "template_id": self.template.template_id,
            "wall_stage": int(self.wall_stage),
            "prop_seq": int(self._prop_seq),
            "buildings": [
                self.buildings[k].to_dict() for k in sorted(self.buildings.keys())
            ],
            "roads": [
                {"gx": int(gx), "gy": int(gy), "style": str(st)}
                for (gx, gy), st in sorted(self.roads.items())
            ],
        }

    @classmethod
    def restore_state(
        cls,
        data: Mapping[str, Any],
        catalog: CityGridCatalog,
        rules: CityGridRules | None = None,
    ) -> "PortCityGridState":
        tid = str(data["template_id"])
        tpl = catalog.templates[tid]
        st = cls(
            city_id=str(data["city_id"]),
            template=tpl,
            wall_stage=int(data.get("wall_stage", 0)),
            rules=rules,
        )
        # Clear seeded base before restoring exact serialized snapshot
        st.buildings.clear()
        st.roads.clear()
        st._occupied.clear()
        st._prop_seq = int(data.get("prop_seq", 1))
        for r in data.get("roads", []):
            st.roads[(int(r["gx"]), int(r["gy"]))] = str(r["style"])
        for bd in data.get("buildings", []):
            st._register_building(GridBuilding.from_dict(bd))
        return st

    @classmethod
    def rebuild_from_city_entities(
        cls,
        city_id: str,
        catalog: CityGridCatalog,
        housing_specs: list[Mapping[str, Any]],
        workshop_specs: list[Mapping[str, Any]],
        player_warehouse_ids: list[str] = (),
        active_sites: list[Mapping[str, Any]] = (),
        wall_stage_override: int | None = None,
        rules: CityGridRules | None = None,
    ) -> "PortCityGridState":
        tpl, init_wall = catalog.template_for_port(city_id)
        ws = init_wall if wall_stage_override is None else int(wall_stage_override)
        st = cls(city_id=city_id, template=tpl, wall_stage=ws, rules=rules)
        for i, h in enumerate(sorted(housing_specs, key=lambda x: str(x["building_id"]))):
            rid = str(h.get("ring_id", ""))
            ts_raw = h.get("location_score", 0)
            target_score = int(ts_raw) if ts_raw is not None and int(ts_raw) > 0 else 0
            if target_score <= 0:
                if rid == "inner_core":
                    target_score = 100
                elif rid == "city_outer":
                    target_score = 60
                elif rid == "suburb":
                    target_score = 40
            st.place_building(
                building_id=str(h["building_id"]),
                kind="housing",
                sub_id=rid,
                owner_id=str(h.get("owner_id", "city")),
                variant=(i % 3) + 1,
                w=2,
                h=2,
                target_location_score=target_score,
            )
        for i, w_sp in enumerate(sorted(workshop_specs, key=lambda x: str(x["workshop_id"]))):
            st.place_building(
                building_id=str(w_sp["workshop_id"]),
                kind="workshop",
                sub_id=str(w_sp.get("recipe_id", w_sp.get("good_id", ""))),
                owner_id=str(w_sp.get("owner_id", "city")),
                good_id=str(w_sp.get("good_id", "")),
                tier=int(w_sp.get("tier", 1)),
                variant=(i % 2) + 1,
                w=2,
                h=2,
            )
        for wid in sorted(player_warehouse_ids):
            st.place_building(
                building_id=str(wid),
                kind="warehouse",
                sub_id="player_warehouse",
                owner_id=str(wid),
                w=2,
                h=2,
            )
        for s_sp in sorted(active_sites, key=lambda x: str(x["job_id"])):
            st.place_construction_site(
                job_id=str(s_sp["job_id"]),
                target_kind=str(s_sp.get("target_kind", "housing")),
                target_sub_id=str(s_sp.get("target_sub_id", "")),
                owner_id=str(s_sp.get("owner_id", "city")),
                good_id=str(s_sp.get("good_id", "")),
                tier=int(s_sp.get("tier", 1)),
                w=int(s_sp.get("w", 2)),
                h=int(s_sp.get("h", 2)),
            )
        return st
