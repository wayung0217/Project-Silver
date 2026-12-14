"""Godot 移植專項 M1 黃金檔產生器（以 Python 凍結核心為標準答案 Oracle）。

產出（皆為整數／字串／布林／null，零浮點）：
- m1_mul_div.json         128-bit 安全乘除與整數除法（floor／ceil）
- m1_rounding_matrix.json 定點數捨入矩陣與十進位字串解析
- m1_intfrac.json         IntFrac 有理數運算
- m1_sea_routes.json      真實 world_map.json 16×15 航路與含非 1 磨損倍率小海圖
- m1_tie_break.json       確定性平手規則與海圖建構錯誤
- m1_voyage_ticks.json    航行 tick、黃燈降速、逐 tick 推進軌跡與預期錯誤
"""

from __future__ import annotations

import json
import random
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.hull_repair import HullRepairConfig, compute_hull_speed_multiplier
from silver_sim.sea_chart import (
    SeaChart,
    SeaLane,
    SeaNode,
    SeaNodeType,
    SeaRoute,
    VoyageState,
    compute_voyage_ticks,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"

SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1

INT64_MAX = 2**63 - 1
INT64_MIN = -(2**63)
# 固定亂數種子（用途：黃金檔可重現；單位：無）。
RNG_SEED = 20260101
# 隨機乘除案例筆數與整數除法案例上限（控制檔案大小）。
RANDOM_MUL_DIV_COUNT = 260
RANDOM_BITS_MAX = 63

BOUNDARY_VALUES: list[int] = [
    0, 1, -1, 2, -2, 3, 7, 100, 1000,
    2**31 - 1, 2**31, 2**31 + 1, -(2**31) - 1,
    2**32, 2**53 - 1, 2**53, 2**53 + 1, -(2**53) - 1,
    10**12, 10**15, 10**18, -(10**12), -(10**15), -(10**18),
    INT64_MAX, INT64_MAX - 1, INT64_MIN, INT64_MIN + 1,
]


def in_i64(x: int) -> bool:
    return INT64_MIN <= x <= INT64_MAX


def fr(x: Fraction) -> list[int]:
    return [x.numerator, x.denominator]


def header(extra: dict[str, Any]) -> dict[str, Any]:
    out: dict[str, Any] = {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
    }
    out.update(extra)
    return out


# ---------------------------------------------------------------- mul_div / 整數除法

def build_mul_div() -> dict[str, Any]:
    rng = random.Random(RNG_SEED)
    triples: list[tuple[int, int, int]] = []
    # 手工邊界：溢位與剛好不溢位。
    triples += [
        (INT64_MAX, 2, 1), (INT64_MAX, 2, 2), (INT64_MAX, INT64_MAX, INT64_MAX),
        (INT64_MIN, 1, 1), (INT64_MIN, 1, -1), (INT64_MIN, -1, 1), (INT64_MIN, -1, 2),
        (INT64_MIN, INT64_MIN, INT64_MAX), (INT64_MAX, INT64_MIN, INT64_MAX),
        (2**62, 2, 1), (2**62, 2, 3), (2**62, -2, 1), (-(2**62), 2, 1),
        (10**18, 10**18, 10**18), (10**18, 10**18, 10**17), (10**15, 10**15, 10**12),
        (2**53 + 1, 2**53 + 1, 2**53 + 1), (2**31 + 1, 2**31 + 1, 3),
        (-(2**31) - 1, 2**31 + 1, 7), (1, INT64_MAX, INT64_MAX), (1, INT64_MAX, 2),
        (-1, INT64_MAX, 2), (-1, INT64_MIN, 1), (3, INT64_MAX, 2),
    ]
    # 邊界值交叉抽樣。
    for _ in range(200):
        a = rng.choice(BOUNDARY_VALUES)
        b = rng.choice(BOUNDARY_VALUES)
        c = rng.choice([v for v in BOUNDARY_VALUES if v not in (0, INT64_MIN)])
        triples.append((a, b, c))
    # 固定種子隨機（正負、各種位元長度）。
    for _ in range(RANDOM_MUL_DIV_COUNT):
        vals: list[int] = []
        for _k in range(3):
            bits = rng.randint(1, RANDOM_BITS_MAX)
            v = rng.getrandbits(bits)
            if rng.getrandbits(1):
                v = -v
            vals.append(v)
        if vals[2] in (0, INT64_MIN):
            vals[2] = 7
        triples.append((vals[0], vals[1], vals[2]))
    rows: list[list[Any]] = []
    for a, b, c in triples:
        exact = a * b
        fl = exact // c
        ce = -((-exact) // c)
        rows.append([a, b, c, fl if in_i64(fl) else None, ce if in_i64(ce) else None])
    div_rows: list[list[Any]] = []
    for n in BOUNDARY_VALUES:
        for d in [1, -1, 2, -2, 3, -3, 7, 1000, INT64_MAX, INT64_MIN + 1, INT64_MIN]:
            fl = n // d
            ce = -((-n) // d)
            div_rows.append([n, d, fl if in_i64(fl) else None, ce if in_i64(ce) else None])
    zero_rows = [[a, b] for a, b in [(0, 0), (1, 5), (INT64_MAX, INT64_MAX), (-7, 3)]]
    return header({
        "note": "mul_div 列：[a,b,c,floor,ceil]；null 代表結果超出 int64（須報錯）；c 不含 0 與 int64 最小值。",
        "mul_div": rows,
        "div": div_rows,
        "zero_div": zero_rows,
    })


# ---------------------------------------------------------------- 定點數捨入矩陣

NUMERATORS = [0, 1, -1, 7, -7, 1001, 333, 2**53 + 1, 10**12, -(10**15), 10**18, INT64_MAX]
DENOMINATORS = [1, 2, 3, 7, 100, 1000, -3, 10**9]
RATE_BASES = [0, 1, 111, 333, -333, 10**9, 10**12, 5 * 10**13, INT64_MAX, INT64_MIN]
RATES = [(2, 100), (1, 3), (7, 8), (-1, 3), (3, 2), (123456789, 1000000007)]
DECIMAL_TEXTS = [
    "0", "-0", "14", "0.25", "-12.30", "00.5", "1.50", "0.001", "0.0005", "12.345",
    "9223372036854775807", "-9223372036854775808", "9223372036854775808", "92233720368547758.07",
    "1.", ".5", "+1", " 1", "1e5", "1_0", "1/2", "", "-", "1.5.2", "0x10", "abc",
    "0.1000000000000000000", "123456789012345678.9",
]
DECIMAL_RE_OK = __import__("re").compile(r"^-?[0-9]+(\.[0-9]+)?$")


def build_rounding_matrix() -> dict[str, Any]:
    rules = json.loads((DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"))
    money_scale = int(rules["precision"]["money_scale"])
    qty_scale = int(rules["precision"]["qty_scale"])
    modes = [("ceil", MoneyRounding.CITY_RECEIVES), ("floor", MoneyRounding.CITY_PAYS)]
    money_rows: list[list[Any]] = []
    for num in NUMERATORS:
        for den in DENOMINATORS:
            for name, mode in modes:
                raw = Money.from_fraction(Fraction(num, den), money_scale, rounding=mode).raw
                money_rows.append([num, den, name, raw if in_i64(raw) else None])
    qty_rows: list[list[Any]] = []
    for num in NUMERATORS:
        for den in DENOMINATORS:
            f = Quantity.from_fraction_floor(Fraction(num, den), qty_scale).raw
            c = Quantity.from_fraction_ceil(Fraction(num, den), qty_scale).raw
            qty_rows.append([num, den, f if in_i64(f) else None, c if in_i64(c) else None])
    rate_rows: list[list[Any]] = []
    for base in RATE_BASES:
        for rn, rd in RATES:
            for name, mode in modes:
                m = Money(raw=base, scale=money_scale).apply_rate(Fraction(rn, rd), rounding=mode)
                rate_rows.append([base, rn, rd, name, m.raw if in_i64(m.raw) else None])
    dec_rows: list[list[Any]] = []
    for text in DECIMAL_TEXTS:
        for scale in (money_scale, qty_scale):
            raw_val: int | None = None
            if DECIMAL_RE_OK.match(text):
                scaled = Fraction(text) * scale
                if scaled.denominator == 1 and in_i64(scaled.numerator):
                    raw_val = scaled.numerator
            dec_rows.append([text, scale, raw_val])
    return header({
        "precision": {"money_scale": money_scale, "qty_scale": qty_scale},
        "money_from_fraction": money_rows,
        "qty_from_fraction": qty_rows,
        "money_apply_rate": rate_rows,
        "decimal_to_raw": dec_rows,
    })


# ---------------------------------------------------------------- IntFrac

FRACTIONS: list[tuple[int, int]] = [
    (0, 1), (1, 3), (-1, 3), (7, 2), (-22, 7), (INT64_MAX, 1), (INT64_MIN, 1), (1, INT64_MAX),
    (INT64_MAX, INT64_MAX - 1), (10**15, 7), (1, 2**40 * 3), (1, 2**40 * 5), (3 * 10**17, 7 * 10**5),
    (-(2**62), 3),
]
MAKE_INPUTS: list[tuple[int, int]] = [
    (0, 5), (4, 6), (-4, 6), (4, -6), (-4, -6), (10**18, 10**18), (3 * 10**17, 9 * 10**17),
    (INT64_MIN, -1), (INT64_MIN, 2), (INT64_MIN, INT64_MIN), (INT64_MAX, -INT64_MAX), (6, INT64_MIN),
    (2**62, 2**62 + 2**61),
]
IF_DECIMALS = [
    "0.25", "-12.30", "14", "0.001", "123456789.123456789", "-0.5", "9223372036854775807",
    "0.000000000000000001", "0.0000000000000000001", "1.5", "007.50", "abc", "1e2", "--1", "",
]


def _fit(x: Fraction) -> Any:
    if in_i64(x.numerator) and in_i64(x.denominator):
        return fr(x)
    return "OverflowError"


def build_intfrac() -> dict[str, Any]:
    make_rows: list[list[Any]] = []
    for n, d in MAKE_INPUTS:
        res: Any = _fit(Fraction(n, d))
        make_rows.append([n, d, res])
    make_rows.append([5, 0, "ZeroDivisionError"])
    fracs = [Fraction(n, d) for n, d in FRACTIONS]
    op_rows: list[list[Any]] = []
    for x in fracs:
        for y in fracs:
            xs, ys = fr(x), fr(y)
            op_rows.append(["add", *xs, *ys, _fit(x + y)])
            op_rows.append(["sub", *xs, *ys, _fit(x - y)])
            op_rows.append(["mul", *xs, *ys, _fit(x * y)])
            op_rows.append(["div", *xs, *ys, "ZeroDivisionError" if y == 0 else _fit(x / y)])
            op_rows.append(["cmp", *xs, *ys, (x > y) - (x < y)])
    unary_rows: list[list[Any]] = []
    for x in fracs:
        unary_rows.append(["floor", *fr(x), x.numerator // x.denominator])
        unary_rows.append(["ceil", *fr(x), -((-x.numerator) // x.denominator)])
    dec_rows: list[list[Any]] = []
    for text in IF_DECIMALS:
        out: Any
        if not DECIMAL_RE_OK.match(text):
            out = "ValueError"
        else:
            out = _fit(Fraction(text))
        dec_rows.append([text, out])
    return header({
        "make": make_rows,
        "ops": op_rows,
        "unary": unary_rows,
        "parse_decimal": dec_rows,
    })


# ---------------------------------------------------------------- 海圖

def build_chart(nodes: list[list[str]], lane_specs: list[list[Any]]) -> SeaChart:
    lanes: list[SeaLane] = []
    for f, t, dist, bidir, wear in lane_specs:
        d = Fraction(dist)
        w = Fraction(wear) if wear is not None else Fraction(1)
        if bidir:
            lanes.extend(SeaChart.bidirectional_lane(f, t, d, sea_condition_wear_mult=w))
        else:
            lanes.append(
                SeaLane(from_node_id=f, to_node_id=t, distance_cells=d, sea_condition_wear_mult=w)
            )
    return SeaChart(
        nodes=tuple(SeaNode(i, SeaNodeType(t)) for i, t in nodes),
        lanes=tuple(lanes),
    )


def route_result(chart: SeaChart, origin: str, dest: str) -> Any:
    try:
        r = chart.shortest_route(origin, dest)
    except Exception as exc:  # noqa: BLE001 - 以例外類別名作為預期結果
        return type(exc).__name__
    return {
        "node_path": list(r.node_path),
        "segments": [fr(s.distance_cells) for s in r.segments],
        "total": fr(r.total_distance_cells),
        "wear": fr(r.weighted_wear_distance_ratio),
    }


def chart_case(
    name: str, nodes: list[list[str]], lanes: list[list[Any]], queries: list[tuple[str, str]]
) -> dict[str, Any]:
    try:
        chart = build_chart(nodes, lanes)
    except Exception as exc:  # noqa: BLE001
        return {
            "name": name, "nodes": nodes, "lanes": lanes,
            "chart_error": type(exc).__name__, "queries": [],
        }
    return {
        "name": name, "nodes": nodes, "lanes": lanes, "chart_error": None,
        "queries": [[o, d, route_result(chart, o, d)] for o, d in queries],
    }


def load_world_chart() -> tuple[SeaChart, list[list[str]], list[list[Any]]]:
    wm = json.loads((DATA_DIR / "world_map.json").read_text(encoding="utf-8"))
    nodes = [[n["node_id"], n["node_type"]] for n in wm["nodes"]]
    specs = [
        [ln["from_node_id"], ln["to_node_id"], ln["distance_cells"], ln["bidirectional"],
         ln.get("sea_condition_wear_mult")]
        for ln in wm["lanes"]
    ]
    return build_chart(nodes, specs), nodes, specs


def all_port_pairs(chart: SeaChart) -> list[tuple[str, str]]:
    ports = chart.list_port_ids()
    return [(o, d) for o in ports for d in ports if o != d]


def build_sea_routes() -> dict[str, Any]:
    chart, _n, _s = load_world_chart()
    pairs = all_port_pairs(chart)
    wear_nodes = [["A", "port"], ["B", "port"], ["C", "port"], ["D", "port"], ["W1", "waypoint"]]
    wear_lanes: list[list[Any]] = [
        ["A", "W1", "10", True, "1.5"],
        ["W1", "B", "7.5", True, "0.5"],
        ["B", "C", "2.25", True, "2"],
        ["A", "C", "20", False, "1.25"],
        ["C", "A", "20", False, "0.75"],
        ["C", "D", "4", True, None],
    ]
    wear_pairs = [(o, d) for o in ["A", "B", "C", "D", "Z"] for d in ["A", "B", "C", "D", "W1"]]
    return header({
        "real_chart": {
            "ports": list(chart.list_port_ids()),
            "waypoints": list(chart.list_waypoint_ids()),
            "queries": [[o, d, route_result(chart, o, d)] for o, d in pairs],
        },
        "wear_chart": chart_case("wear_mult_chart", wear_nodes, wear_lanes, wear_pairs),
    })


def build_tie_break() -> dict[str, Any]:
    cases: list[dict[str, Any]] = []
    cases.append(chart_case(
        "diamond_reverse_insertion",
        [["s", "port"], ["t", "port"], ["a_way", "waypoint"], ["b_way", "waypoint"]],
        [["b_way", "t", "5", True, None], ["s", "b_way", "5", True, None],
         ["a_way", "t", "5", True, None], ["s", "a_way", "5", True, None]],
        [("s", "t"), ("t", "s")],
    ))
    cases.append(chart_case(
        "direct_vs_two_hops_tie",
        [["s", "port"], ["t", "port"], ["m", "waypoint"]],
        [["s", "t", "10", True, None], ["s", "m", "5", True, None], ["m", "t", "5", True, None]],
        [("s", "t"), ("t", "s")],
    ))
    cases.append(chart_case(
        "direct_vs_two_hops_tie_late_mid",
        [["s", "port"], ["t", "port"], ["x", "waypoint"]],
        [["s", "t", "10", True, None], ["s", "x", "5", True, None], ["x", "t", "5", True, None]],
        [("s", "t"), ("t", "s")],
    ))
    cases.append(chart_case(
        "case_digit_ordering",
        [["s", "port"], ["t", "port"], ["Z1", "waypoint"], ["a1", "waypoint"], ["p10", "waypoint"],
         ["p2", "waypoint"]],
        [["s", "a1", "3", True, None], ["a1", "t", "3", True, None],
         ["s", "Z1", "3", True, None], ["Z1", "t", "3", True, None],
         ["s", "p10", "9", True, None], ["p10", "t", "9", True, None],
         ["s", "p2", "9", True, None], ["p2", "t", "9", True, None]],
        [("s", "t"), ("t", "s")],
    ))
    cases.append(chart_case(
        "fraction_sum_tie",
        [["s", "port"], ["t", "port"], ["m", "waypoint"]],
        [["s", "t", "0.3", True, None], ["s", "m", "0.1", True, None], ["m", "t", "0.2", True, None]],
        [("s", "t"), ("t", "s")],
    ))
    cases.append(chart_case(
        "one_way_and_island",
        [["p", "port"], ["q", "port"], ["r", "port"], ["isle", "port"], ["wp", "waypoint"]],
        [["p", "q", "4", False, None], ["q", "r", "4", False, None], ["r", "wp", "1", True, None]],
        [("p", "r"), ("r", "p"), ("p", "isle"), ("isle", "p"), ("p", "p"), ("p", "wp"), ("zz", "p"),
         ("p", "zz")],
    ))
    base_nodes = [["a", "port"], ["b", "port"]]
    cases.append(chart_case("err_dup_node", base_nodes + [["a", "port"]], [["a", "b", "1", True, None]], []))
    cases.append(chart_case("err_unknown_from", base_nodes, [["x", "b", "1", True, None]], []))
    cases.append(chart_case("err_unknown_to", base_nodes, [["a", "x", "1", False, None]], []))
    cases.append(chart_case(
        "err_dup_edge", base_nodes, [["a", "b", "1", False, None], ["a", "b", "2", False, None]], []))
    cases.append(chart_case(
        "err_dup_edge_bidir", base_nodes, [["a", "b", "1", True, None], ["b", "a", "2", False, None]], []))
    cases.append(chart_case("err_self_loop", base_nodes, [["a", "a", "1", True, None]], []))
    cases.append(chart_case("err_zero_distance", base_nodes, [["a", "b", "0", True, None]], []))
    cases.append(chart_case("err_negative_wear", base_nodes, [["a", "b", "1", True, "-0.5"]], []))
    cases.append(chart_case(
        "ok_zero_wear", base_nodes, [["a", "b", "3", True, "0"]], [("a", "b")]))
    return header({"cases": cases})


# ---------------------------------------------------------------- 航行 tick

def build_voyage_ticks() -> dict[str, Any]:
    chart, _n, _s = load_world_chart()
    pairs = all_port_pairs(chart)
    routes = {p: chart.shortest_route(*p) for p in pairs}
    ships = json.loads((DATA_DIR / "ships.json").read_text(encoding="utf-8"))["ship_types"]
    cfg = HullRepairConfig()
    hull_ratios = [Fraction(1, 4), Fraction(2, 5), Fraction(11, 20)]

    def ticks_for(speed: Fraction, min_ticks: int) -> list[int]:
        return [
            compute_voyage_ticks(routes[p].total_distance_cells, speed, min_voyage_ticks=min_ticks)
            for p in pairs
        ]

    table: list[dict[str, Any]] = []
    for ship in ships:
        sid = ship["ship_type_id"]
        base = Fraction(ship["speed_cells_per_tick"])
        table.append({
            "label": f"{sid}/base", "speed_text": ship["speed_cells_per_tick"], "speed": fr(base),
            "min_ticks": 1, "ticks": ticks_for(base, 1),
        })
        for hr in hull_ratios:
            sp = base * compute_hull_speed_multiplier(hr, cfg)
            table.append({
                "label": f"{sid}/hull_{hr.numerator}_{hr.denominator}", "speed_text": None,
                "speed": fr(sp), "min_ticks": 1, "ticks": ticks_for(sp, 1),
            })
    for ship in (ships[0], ships[-1]):
        base = Fraction(ship["speed_cells_per_tick"])
        for m in (3, 24):
            table.append({
                "label": f"{ship['ship_type_id']}/min_{m}", "speed_text": ship["speed_cells_per_tick"],
                "speed": fr(base), "min_ticks": m, "ticks": ticks_for(base, m),
            })

    # 逐 tick 推進軌跡：挑多航段且總格數適中的航路。
    cand = sorted(
        (p for p in pairs if len(routes[p].segments) >= 3 and routes[p].total_distance_cells <= 120),
        key=lambda p: (-len(routes[p].segments), p),
    )
    short = sorted(pairs, key=lambda p: (routes[p].total_distance_cells, p))[:1]
    chosen = cand[:4] + short
    speeds = [Fraction(3, 2), Fraction(7, 10), Fraction(13, 4), Fraction(1, 1)]
    yellow = Fraction(ships[0]["speed_cells_per_tick"]) * compute_hull_speed_multiplier(
        Fraction(2, 5), cfg
    )
    speeds.append(yellow)
    trajectories: list[dict[str, Any]] = []
    for i, p in enumerate(chosen):
        for j, sp in enumerate(speeds):
            if (i + j) % 2 and len(chosen) > 2:
                continue
            m = 1 if (i + j) % 3 else 2
            st = VoyageState.start(
                routes[p], departed_tick=5, speed_cells_per_tick=sp, min_voyage_ticks=m
            )
            start_eta = st.eta_ticks
            steps: list[list[int]] = []
            k = 0
            state = st
            while True:
                nxt, arrived = state.advance_one_tick(min_voyage_ticks=m)
                k += 1
                if arrived or nxt is None:
                    break
                steps.append([
                    *fr(nxt.remaining_total_cells), nxt.current_segment_index,
                    *fr(nxt.remaining_segment_cells), nxt.eta_ticks,
                ])
                state = nxt
            trajectories.append({
                "origin": p[0], "destination": p[1], "speed": fr(sp), "min_ticks": m,
                "departed_tick": 5, "start_eta": start_eta, "steps": steps, "arrival_step": k,
            })

    def tick_err(tn: int, td: int, sn: int, sd: int, m: int) -> list[Any]:
        try:
            v: Any = compute_voyage_ticks(Fraction(tn, td), Fraction(sn, sd), min_voyage_ticks=m)
        except Exception as exc:  # noqa: BLE001
            v = type(exc).__name__
        return [tn, td, sn, sd, m, v]

    tick_cases = [
        tick_err(0, 1, 1, 1, 1), tick_err(-5, 1, 1, 1, 1), tick_err(5, 1, 0, 1, 1),
        tick_err(5, 1, -1, 1, 1), tick_err(5, 1, 1, 1, 0), tick_err(5, 1, 1, 1, -3),
        tick_err(5, 1, 1, 1, 1), tick_err(1, 3, 2, 1, 1), tick_err(7, 2, 3, 2, 1),
        tick_err(10, 1, 3, 1, 1), tick_err(10, 1, 5, 1, 1), tick_err(10, 1, 5, 1, 4),
        tick_err(INT64_MAX, 1, 1, 1, 1), tick_err(INT64_MAX, 1, 2, 1, 1),
    ]

    first = pairs[0]

    def start_err(kind: str, departed: int, sn: int, sd: int, m: int) -> list[Any]:
        if kind == "empty":
            route = SeaRoute(
                origin_port_id="x", destination_port_id="y", segments=(), node_path=("x", "y"),
                total_distance_cells=Fraction(0),
            )
        else:
            route = routes[first]
        try:
            VoyageState.start(
                route, departed_tick=departed, speed_cells_per_tick=Fraction(sn, sd),
                min_voyage_ticks=m,
            )
            v: Any = "ok"
        except Exception as exc:  # noqa: BLE001
            v = type(exc).__name__
        return [kind, departed, sn, sd, m, v]

    start_cases = [
        start_err("real", -1, 1, 1, 1), start_err("real", 0, 0, 1, 1), start_err("real", 0, -1, 2, 1),
        start_err("real", 0, 1, 1, 0), start_err("real", 0, 1, 1, 1), start_err("empty", 0, 1, 1, 1),
    ]
    return header({
        "first_route": list(first),
        "route_order": "ports 字典序 origin × destination（origin != destination）",
        "ticks_table": table,
        "trajectories": trajectories,
        "tick_error_cases": tick_cases,
        "start_cases": start_cases,
    })


def build_all() -> dict[str, dict[str, Any]]:
    return {
        "m1_mul_div.json": build_mul_div(),
        "m1_rounding_matrix.json": build_rounding_matrix(),
        "m1_intfrac.json": build_intfrac(),
        "m1_sea_routes.json": build_sea_routes(),
        "m1_tie_break.json": build_tie_break(),
        "m1_voyage_ticks.json": build_voyage_ticks(),
    }
