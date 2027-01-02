extends RefCounted
## 海圖與確定性最短航路（1:1 移植 Python sea_chart.py）。
##
## 所有距離／速度／倍率皆為 IntFrac（PackedInt64Array [分子, 分母]）。
## 方法以 Dictionary 回報結果：{ok, error（對應 Python 例外類別名）, value...}。
## 平手規則：(總距離, 節點路徑字典序) 完全排序；鄰接表依 to_node_id 排序。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")

const NODE_PORT: String = "port"
const NODE_WAYPOINT: String = "waypoint"
const NODE_CHOKEPOINT: String = "chokepoint"

const LANE_CATEGORY_COASTAL: String = "coastal"
const PROGRESS_RAW_SCALE: int = 1000
## 用途：航程格數與進度定點放大倍率（單位：raw/格；來源：G34A M3 規格已定）
const CELL_PROGRESS_SCALE: int = 1000
## 用途：航段海況損耗倍率放大倍率（單位：基點/倍率；來源：G34A M3 規格已定）
const WEAR_MULT_BPS_SCALE: int = 10000
## 用途：累計加權損耗距離放大倍率（單位：raw/格·倍率，= 1000 * 10000；來源：G34A M3 規格已定）
const WEIGHTED_WEAR_SCALE: int = CELL_PROGRESS_SCALE * WEAR_MULT_BPS_SCALE

const REROUTE_BRANCH_TURNAROUND: String = "turnaround"
const REROUTE_BRANCH_FORWARD: String = "forward"

const ERR_VALUE: String = "ValueError"
const ERR_KEY: String = "KeyError"
const ERR_ROUTE_NOT_FOUND: String = "RouteNotFoundError"
const ERR_OVERFLOW: String = "OverflowError"

var _nodes: Dictionary = {}
var _node_names: Dictionary = {}
var _port_ids: Array = []
var _waypoint_ids: Array = []
var _adj: Dictionary = {}
var _route_cache: Dictionary = {}


static func _err(kind: String) -> Dictionary:
	return {"ok": false, "error": kind}


static func _frac_err() -> Dictionary:
	var e: String = Int128Math.take_error()
	return _err(ERR_OVERFLOW if e != "" else ERR_VALUE)


static func _canon_lane_id(from_id: String, to_id: String, raw_lane_id: String = "") -> String:
	if raw_lane_id != "":
		return raw_lane_id
	return "%s__%s" % [from_id, to_id] if from_id < to_id else "%s__%s" % [to_id, from_id]


static func _reverse_track_points(pts: Array) -> Array:
	var out: Array = []
	out.resize(pts.size())
	var n: int = pts.size()
	for i in range(n):
		out[i] = pts[n - 1 - i]
	return out


## 回傳 [delta_cells_raw, delta_weighted_wear_raw]，採精確整數向下取整（1:1 對應 Python compute_segment_wear_raw）。
static func compute_segment_wear_raw(dist: PackedInt64Array, wear: PackedInt64Array) -> Array:
	if not IntFrac.is_valid(dist) or dist[0] <= 0:
		return [0, 0]
	var delta_cells_raw: int = Int128Math.mul_div_floor(dist[0], CELL_PROGRESS_SCALE, dist[1])
	var dw: PackedInt64Array = IntFrac.mul(dist, wear) if IntFrac.is_valid(wear) else dist
	var delta_weighted_raw: int = 0
	if IntFrac.is_valid(dw) and dw[0] > 0:
		delta_weighted_raw = Int128Math.mul_div_floor(dw[0], WEIGHTED_WEAR_SCALE, dw[1])
	return [delta_cells_raw, delta_weighted_raw]


# ---------------------------------------------------------------- 建構

## 建立有向航道；驗證與 Python SeaLane.__post_init__ 一致（回傳 {ok, lane|error}）。
static func make_lane(
	from_id: String,
	to_id: String,
	dist: PackedInt64Array,
	wear: PackedInt64Array,
	lane_id: String = "",
	lane_category: String = LANE_CATEGORY_COASTAL,
	track_points: Array = []
) -> Dictionary:
	if from_id == "" or to_id == "":
		return _err(ERR_VALUE)
	if from_id == to_id:
		return _err(ERR_VALUE)
	if dist[0] <= 0:
		return _err(ERR_VALUE)
	if wear[0] < 0:
		return _err(ERR_VALUE)
	return {
		"ok": true,
		"lane": {
			"from": from_id,
			"to": to_id,
			"dist": dist,
			"wear": wear,
			"lane_id": lane_id,
			"lane_category": lane_category if lane_category != "" else LANE_CATEGORY_COASTAL,
			"track_points": track_points,
		},
	}


static func _lane_less(a: Dictionary, b: Dictionary) -> bool:
	return String(a["to"]) < String(b["to"])


## nodes: Array of [id, type]；lanes: Array of 有向 lane（make_lane 的 lane）。
static func create(nodes: Array, lanes: Array) -> Dictionary:
	var chart: RefCounted = load("res://core/world/sea_chart.gd").new()
	for n in nodes:
		var nid: String = n[0]
		if nid == "":
			return _err(ERR_VALUE)
		if chart._nodes.has(nid):
			return _err(ERR_VALUE)
		chart._nodes[nid] = n[1]
		if (n as Array).size() > 2 and n[2] != null:
			chart._node_names[nid] = String(n[2])
	var adj: Dictionary = {}
	for nid in chart._nodes:
		adj[nid] = []
	var seen: Dictionary = {}
	for lane in lanes:
		if not chart._nodes.has(lane["from"]):
			return _err(ERR_KEY)
		if not chart._nodes.has(lane["to"]):
			return _err(ERR_KEY)
		var key: String = "%s->%s" % [lane["from"], lane["to"]]
		if seen.has(key):
			return _err(ERR_VALUE)
		seen[key] = true
		adj[lane["from"]].append(lane)
	for nid in chart._nodes:
		var nt: String = String(chart._nodes[nid])
		if nt == NODE_PORT:
			chart._port_ids.append(nid)
		elif nt == NODE_WAYPOINT or nt == NODE_CHOKEPOINT:
			chart._waypoint_ids.append(nid)
	chart._port_ids.sort()
	chart._waypoint_ids.sort()
	for nid in adj:
		var edges: Array = adj[nid]
		edges.sort_custom(_lane_less)
		chart._adj[nid] = edges
	return {"ok": true, "chart": chart}


## 由輸入描述建圖：nodes [[id,type,(可選)name_zh_tw]]；lanes [[from,to,距離十進位字串,雙向 bool,倍率字串或 null, (可選) lane_id, lane_category, track_points]]。
## 先依序建立所有航道（錯誤即回傳），再做圖層級檢查，與 Python 例外發生順序一致。
static func create_from_spec(nodes: Array, lane_specs: Array) -> Dictionary:
	var lanes: Array = []
	for spec in lane_specs:
		Int128Math.clear_error()
		var dist: PackedInt64Array = FixedPoint.parse_decimal(String(spec[2]))
		if not IntFrac.is_valid(dist):
			return _frac_err()
		var wear: PackedInt64Array = IntFrac.one()
		if spec[4] != null:
			wear = FixedPoint.parse_decimal(String(spec[4]))
			if not IntFrac.is_valid(wear):
				return _frac_err()
		var lid: String = String(spec[5]) if spec.size() > 5 and spec[5] != null else ""
		var lcat: String = String(spec[6]) if spec.size() > 6 and spec[6] != null else LANE_CATEGORY_COASTAL
		var tps: Array = (spec[7] as Array) if spec.size() > 7 and spec[7] is Array else []
		var fwd: Dictionary = make_lane(spec[0], spec[1], dist, wear, lid, lcat, tps)
		if not fwd["ok"]:
			return fwd
		lanes.append(fwd["lane"])
		if spec[3]:
			var rev_tps: Array = _reverse_track_points(tps) if not tps.is_empty() else []
			var back: Dictionary = make_lane(spec[1], spec[0], dist, wear, lid, lcat, rev_tps)
			lanes.append(back["lane"])
	return create(nodes, lanes)


## 由 data/world_map.json 解析後的 Dictionary 建圖。
static func create_from_world_map(world_map: Dictionary) -> Dictionary:
	var nodes: Array = []
	for n in world_map["nodes"]:
		nodes.append([n["node_id"], n["node_type"], String(n.get("name_zh_tw", ""))])
	var specs: Array = []
	for lane in world_map["lanes"]:
		var wear: Variant = lane["sea_condition_wear_mult"] if lane.has("sea_condition_wear_mult") else null
		var lid: String = String(lane.get("lane_id", ""))
		var lcat: String = String(lane.get("lane_category", LANE_CATEGORY_COASTAL))
		var tps: Array = (lane.get("track_points", []) as Array) if lane.get("track_points", null) is Array else []
		specs.append([lane["from_node_id"], lane["to_node_id"], lane["distance_cells"], lane["bidirectional"], wear, lid, lcat, tps])
	return create_from_spec(nodes, specs)


# ---------------------------------------------------------------- 查詢

func list_port_ids() -> Array:
	return _port_ids


func list_waypoint_ids() -> Array:
	return _waypoint_ids


func has_node(node_id: String) -> bool:
	return _nodes.has(node_id)


func get_node_name_zh(node_id: String) -> String:
	return String(_node_names.get(node_id, ""))


func is_port(node_id: String) -> bool:
	return _nodes.get(node_id, "") == NODE_PORT


func is_chokepoint(node_id: String) -> bool:
	var nt: String = String(_nodes.get(node_id, ""))
	return nt == NODE_WAYPOINT or nt == NODE_CHOKEPOINT


func neighbors(node_id: String) -> Array:
	return _adj.get(node_id, [])


func _validate_port(port_id: String) -> String:
	if not _nodes.has(port_id):
		return ERR_KEY
	if _nodes[port_id] != NODE_PORT:
		return ERR_VALUE
	return ""


# (距離, 路徑) 的完整順序：回傳 -1 / 0 / 1（同 Python tuple 比較）。
static func _key_cmp(d1: PackedInt64Array, p1: Array, d2: PackedInt64Array, p2: Array) -> int:
	var c: int = IntFrac.cmp(d1, d2)
	if c != 0:
		return c
	var n: int = mini(p1.size(), p2.size())
	for i in range(n):
		if String(p1[i]) != String(p2[i]):
			return -1 if String(p1[i]) < String(p2[i]) else 1
	if p1.size() == p2.size():
		return 0
	return -1 if p1.size() < p2.size() else 1


## 回傳 {ok, route} 或 {ok:false, error}。route：{origin, destination, segments, node_path, total, wear_ratio}。
func shortest_route(origin: String, destination: String) -> Dictionary:
	var e: String = _validate_port(origin)
	if e != "":
		return _err(e)
	e = _validate_port(destination)
	if e != "":
		return _err(e)
	if origin == destination:
		return _err(ERR_VALUE)
	var cache_key: String = "%s->%s" % [origin, destination]
	if _route_cache.has(cache_key):
		return {"ok": true, "route": _route_cache[cache_key]}
	Int128Math.clear_error()
	var start_path: Array = [origin]
	# best[node] = [dist, path]
	var best: Dictionary = {origin: [IntFrac.zero(), start_path]}
	# 開放清單項目：[dist, path, node]；每輪取全域最小鍵（等同 Python heapq 彈出順序）。
	var open: Array = [[IntFrac.zero(), start_path, origin]]
	while not open.is_empty():
		var min_i: int = 0
		for i in range(1, open.size()):
			if _key_cmp(open[i][0], open[i][1], open[min_i][0], open[min_i][1]) < 0:
				min_i = i
		var item: Array = open[min_i]
		open.remove_at(min_i)
		var dist: PackedInt64Array = item[0]
		var path: Array = item[1]
		var curr: String = item[2]
		var cb: Array = best[curr]
		if _key_cmp(dist, path, cb[0], cb[1]) > 0:
			continue
		if curr == destination:
			var segments: Array = []
			for idx in range(path.size() - 1):
				for lane in _adj[path[idx]]:
					if lane["to"] == path[idx + 1]:
						segments.append(lane)
						break
			var ratio: PackedInt64Array = _wear_ratio(segments, dist)
			if not IntFrac.is_valid(ratio):
				return _frac_err()
			var route: Dictionary = {
				"origin": origin,
				"destination": destination,
				"segments": segments,
				"node_path": path,
				"total": dist,
				"wear_ratio": ratio,
			}
			_route_cache[cache_key] = route
			return {"ok": true, "route": route}
		for lane in _adj[curr]:
			var next_dist: PackedInt64Array = IntFrac.add(dist, lane["dist"])
			if not IntFrac.is_valid(next_dist):
				return _frac_err()
			var next_path: Array = path.duplicate()
			next_path.append(lane["to"])
			var prev: Variant = best.get(lane["to"])
			if prev == null or _key_cmp(next_dist, next_path, prev[0], prev[1]) < 0:
				best[lane["to"]] = [next_dist, next_path]
				open.append([next_dist, next_path, lane["to"]])
	return _err(ERR_ROUTE_NOT_FOUND)


## 計算任意兩宏觀節點（港口或要衝）間的最短固定航路（起點遭封鎖仍允許向外撤離）。
func shortest_route_any_node(origin: String, destination: String, blocked_chokepoints: Array = []) -> Dictionary:
	if not _nodes.has(origin):
		return _err(ERR_KEY)
	if not _nodes.has(destination):
		return _err(ERR_KEY)
	if origin == destination:
		return _err(ERR_VALUE)
	var blocked: Dictionary = {}
	for cp_v in blocked_chokepoints:
		blocked[String(cp_v)] = true
	if blocked.has(destination):
		return _err(ERR_ROUTE_NOT_FOUND)
	if blocked.is_empty() and is_port(origin) and is_port(destination):
		return shortest_route(origin, destination)
	Int128Math.clear_error()
	var start_path: Array = [origin]
	var best: Dictionary = {origin: [IntFrac.zero(), start_path]}
	var open: Array = [[IntFrac.zero(), start_path, origin]]
	while not open.is_empty():
		var min_i: int = 0
		for i in range(1, open.size()):
			if _key_cmp(open[i][0], open[i][1], open[min_i][0], open[min_i][1]) < 0:
				min_i = i
		var item: Array = open[min_i]
		open.remove_at(min_i)
		var dist: PackedInt64Array = item[0]
		var path: Array = item[1]
		var curr: String = item[2]
		var cb: Array = best[curr]
		if _key_cmp(dist, path, cb[0], cb[1]) > 0:
			continue
		if curr == destination:
			var segments: Array = []
			for idx in range(path.size() - 1):
				for lane in _adj[path[idx]]:
					if lane["to"] == path[idx + 1]:
						segments.append(lane)
						break
			var ratio: PackedInt64Array = _wear_ratio(segments, dist)
			if not IntFrac.is_valid(ratio):
				return _frac_err()
			return {
				"ok": true,
				"route": {
					"origin": origin,
					"destination": destination,
					"segments": segments,
					"node_path": path,
					"total": dist,
					"wear_ratio": ratio,
				},
			}
		for lane in _adj[curr]:
			var nxt: String = String(lane["to"])
			if blocked.has(nxt):
				continue
			var next_dist: PackedInt64Array = IntFrac.add(dist, lane["dist"])
			if not IntFrac.is_valid(next_dist):
				return _frac_err()
			var next_path: Array = path.duplicate()
			next_path.append(nxt)
			var prev: Variant = best.get(nxt)
			if prev == null or _key_cmp(next_dist, next_path, prev[0], prev[1]) < 0:
				best[nxt] = [next_dist, next_path]
				open.append([next_dist, next_path, nxt])
	return _err(ERR_ROUTE_NOT_FOUND)


## 計算經中繼節點依序串接之固定航路（支援港口與要衝節點）。
func route_via_waypoints(origin: String, destination: String, waypoints: Array, blocked_chokepoints: Array = []) -> Dictionary:
	var wp_list: Array = []
	for wp_v in waypoints:
		var wp: String = String(wp_v)
		if wp != "" and wp != origin and wp != destination:
			wp_list.append(wp)
	if wp_list.is_empty():
		return shortest_route_any_node(origin, destination, blocked_chokepoints)
	var chain: Array = [origin]
	chain.append_array(wp_list)
	chain.append(destination)
	var all_segs: Array = []
	var node_path: Array = [origin]
	var total_dist: PackedInt64Array = IntFrac.zero()
	for idx in range(chain.size() - 1):
		var a: String = String(chain[idx])
		var b: String = String(chain[idx + 1])
		if a == b:
			continue
		var leg_res: Dictionary = shortest_route_any_node(a, b, blocked_chokepoints)
		if not bool(leg_res.get("ok", false)):
			return leg_res
		var leg: Dictionary = leg_res["route"]
		all_segs.append_array(leg["segments"] as Array)
		var leg_nodes: Array = leg["node_path"] as Array
		for j in range(1, leg_nodes.size()):
			node_path.append(leg_nodes[j])
		total_dist = IntFrac.add(total_dist, leg["total"])
		if not IntFrac.is_valid(total_dist):
			return _frac_err()
	if all_segs.is_empty():
		return _err(ERR_VALUE)
	var ratio: PackedInt64Array = _wear_ratio(all_segs, total_dist)
	if not IntFrac.is_valid(ratio):
		return _frac_err()
	return {
		"ok": true,
		"route": {
			"origin": origin,
			"destination": destination,
			"segments": all_segs,
			"node_path": node_path,
			"total": total_dist,
			"wear_ratio": ratio,
		},
	}


static func _wear_ratio(segments: Array, total: PackedInt64Array) -> PackedInt64Array:
	if segments.is_empty() or total[0] <= 0:
		return IntFrac.one()
	var weighted: PackedInt64Array = IntFrac.zero()
	for seg in segments:
		var term: PackedInt64Array = IntFrac.mul(seg["dist"], seg["wear"])
		if not IntFrac.is_valid(term):
			return PackedInt64Array()
		weighted = IntFrac.add(weighted, term)
		if not IntFrac.is_valid(weighted):
			return PackedInt64Array()
	return IntFrac.div(weighted, total)


# ---------------------------------------------------------------- 航行 tick

## 預計航行 tick 數（向上取整，且不低於 min_ticks）。回傳 {ok, value} 或 {ok:false, error}。
static func compute_voyage_ticks(total: PackedInt64Array, speed: PackedInt64Array, min_ticks: int) -> Dictionary:
	if total[0] <= 0:
		return _err(ERR_VALUE)
	if speed[0] <= 0:
		return _err(ERR_VALUE)
	if min_ticks < 1:
		return _err(ERR_VALUE)
	Int128Math.clear_error()
	var q: PackedInt64Array = IntFrac.div(total, speed)
	if not IntFrac.is_valid(q):
		return _frac_err()
	var raw_ticks: int = IntFrac.ceil_int(q)
	return {"ok": true, "value": maxi(min_ticks, raw_ticks)}


## 開航；回傳 {ok, state}。state：{route, departed_tick, speed, remaining_total, seg_idx, remaining_seg, eta, progress_raw, dot_idx, current_lane_id, current_bucket_id, accumulated_sailed_cells_raw, accumulated_weighted_wear_raw}。
static func voyage_start(route: Dictionary, departed_tick: int, speed: PackedInt64Array, min_ticks: int) -> Dictionary:
	if departed_tick < 0:
		return _err(ERR_VALUE)
	if route["segments"].is_empty():
		return _err(ERR_VALUE)
	if speed[0] <= 0:
		return _err(ERR_VALUE)
	var eta: Dictionary = compute_voyage_ticks(route["total"], speed, min_ticks)
	if not eta["ok"]:
		return eta
	var first_seg: Dictionary = route["segments"][0]
	var lane_id: String = _canon_lane_id(String(first_seg.get("from", "")), String(first_seg.get("to", "")), String(first_seg.get("lane_id", "")))
	return {
		"ok": true,
		"state": {
			"route": route,
			"departed_tick": departed_tick,
			"speed": speed,
			"remaining_total": route["total"],
			"seg_idx": 0,
			"remaining_seg": first_seg["dist"],
			"eta": eta["value"],
			"progress_raw": 0,
			"dot_idx": 0,
			"current_lane_id": lane_id,
			"current_bucket_id": 0,
			"accumulated_sailed_cells_raw": 0,
			"accumulated_weighted_wear_raw": 0,
			"reroute_seg0_skip_cells": IntFrac.zero(),
		},
	}


## 推進 1 tick；回傳 {ok, arrived, state}（靠港時 state 為 null）。
static func voyage_advance(state: Dictionary, min_ticks: int) -> Dictionary:
	Int128Math.clear_error()
	var new_remaining: PackedInt64Array = IntFrac.sub(state["remaining_total"], state["speed"])
	if not IntFrac.is_valid(new_remaining):
		return _frac_err()
	if new_remaining[0] <= 0:
		return {"ok": true, "arrived": true, "state": null}
	var route: Dictionary = state["route"]
	var traveled: PackedInt64Array = IntFrac.sub(route["total"], new_remaining)
	if not IntFrac.is_valid(traveled):
		return _frac_err()
	var cursor: PackedInt64Array = traveled
	var seg_idx: int = 0
	var seg_rem: PackedInt64Array = IntFrac.zero()
	var seg_lane: Dictionary = route["segments"][0]
	var idx: int = 0
	for seg in route["segments"]:
		if IntFrac.cmp(cursor, seg["dist"]) < 0:
			seg_idx = idx
			seg_rem = IntFrac.sub(seg["dist"], cursor)
			seg_lane = seg
			break
		cursor = IntFrac.sub(cursor, seg["dist"])
		idx += 1
	if not IntFrac.is_valid(seg_rem) or not IntFrac.is_valid(cursor):
		return _frac_err()
	var seg_len: PackedInt64Array = seg_lane["dist"]
	var lane_pts: Array = (seg_lane.get("track_points", []) as Array) if seg_lane.get("track_points", null) is Array else []
	var n_seg_dots: int = maxi(1, lane_pts.size() - 1) if not lane_pts.is_empty() else 1
	var prog_raw: int = int((cursor[0] * CELL_PROGRESS_SCALE) / cursor[1]) if cursor[0] > 0 else 0
	var seg_len_raw: int = int((seg_len[0] * CELL_PROGRESS_SCALE) / seg_len[1]) if seg_len[0] > 0 else 1
	var dot_idx: int = clampi(int((prog_raw * n_seg_dots) / maxi(1, seg_len_raw)), 0, n_seg_dots)
	var lane_id: String = _canon_lane_id(String(seg_lane.get("from", "")), String(seg_lane.get("to", "")), String(seg_lane.get("lane_id", "")))
	var eta: Dictionary = compute_voyage_ticks(new_remaining, state["speed"], min_ticks)
	if not eta["ok"]:
		return eta
	return {
		"ok": true,
		"arrived": false,
		"state": {
			"route": route,
			"departed_tick": state["departed_tick"],
			"speed": state["speed"],
			"remaining_total": new_remaining,
			"seg_idx": seg_idx,
			"remaining_seg": seg_rem,
			"eta": eta["value"],
			"progress_raw": prog_raw,
			"dot_idx": dot_idx,
			"current_lane_id": lane_id,
			"current_bucket_id": 0,
			"accumulated_sailed_cells_raw": int(state.get("accumulated_sailed_cells_raw", 0)),
			"accumulated_weighted_wear_raw": int(state.get("accumulated_weighted_wear_raw", 0)),
			"reroute_seg0_skip_cells": state.get("reroute_seg0_skip_cells", IntFrac.zero()),
		},
	}


## 計算航行中途改道之雙向較短路徑與累計損耗防洗新 VoyageState（1:1 對應 Python compute_mid_voyage_reroute_plan）。
## route_finder：可選 Callable(start_id: String, target_id: String, waypoints: Array) -> Dictionary ({ok, route})。
## 若 route_finder 為 invalid，改用 sea_chart.route_via_waypoints。
static func compute_mid_voyage_reroute_plan(
	voyage: Dictionary,
	target_node_id: String,
	min_voyage_ticks: int,
	waypoints: Array = [],
	route_finder: Callable = Callable(),
	sea_chart: RefCounted = null,
	blocked_chokepoints: Array = []
) -> Dictionary:
	var route: Dictionary = voyage["route"]
	var segs: Array = route["segments"] as Array
	if segs.is_empty():
		return _err(ERR_VALUE)
	var seg_idx: int = int(voyage["seg_idx"])
	if seg_idx < 0 or seg_idx >= segs.size():
		return _err(ERR_VALUE)
	var blocked_set: Dictionary = {}
	for cp_v in blocked_chokepoints:
		blocked_set[String(cp_v)] = true
	if blocked_set.has(target_node_id):
		return _err(ERR_ROUTE_NOT_FOUND)

	var seg: Dictionary = segs[seg_idx]
	var u: String = String(seg["from"])
	var v: String = String(seg["to"])
	var seg_len: PackedInt64Array = seg["dist"]
	var d_rem: PackedInt64Array = voyage["remaining_seg"]
	if IntFrac.cmp(d_rem, IntFrac.zero()) < 0:
		d_rem = IntFrac.zero()
	elif IntFrac.cmp(d_rem, seg_len) > 0:
		d_rem = seg_len
	var d_done: PackedInt64Array = IntFrac.sub(seg_len, d_rem)
	if not IntFrac.is_valid(d_done):
		return _frac_err()

	var wp_clean: Array = []
	for w_v in waypoints:
		var ws: String = String(w_v)
		if ws != "":
			wp_clean.append(ws)

	var _find_tail := func(start_id: String) -> Dictionary:
		var eff_wps: Array = []
		for w_s in wp_clean:
			if w_s != start_id and w_s != target_node_id:
				eff_wps.append(w_s)
		if start_id == target_node_id and eff_wps.is_empty():
			return {"status": "empty", "route": null}
		if route_finder.is_valid():
			var fr: Dictionary = route_finder.call(start_id, target_node_id, eff_wps)
			if bool(fr.get("ok", false)) and fr.get("route", null) is Dictionary:
				return {"status": "route", "route": fr["route"]}
			return {"status": "unreachable", "route": null}
		if sea_chart != null:
			var sr: Dictionary = sea_chart.route_via_waypoints(start_id, target_node_id, eff_wps, blocked_chokepoints)
			if bool(sr.get("ok", false)) and sr.get("route", null) is Dictionary:
				return {"status": "route", "route": sr["route"]}
			return {"status": "unreachable", "route": null}
		return {"status": "error", "route": null}

	var tail_a_res: Dictionary = _find_tail.call(u)
	if String(tail_a_res["status"]) == "error":
		return _err(ERR_VALUE)
	var tail_b_res: Dictionary = _find_tail.call(v)
	if String(tail_b_res["status"]) == "error":
		return _err(ERR_VALUE)

	var total_a: Variant = null
	if String(tail_a_res["status"]) == "empty":
		total_a = d_done
	elif String(tail_a_res["status"]) == "route":
		total_a = IntFrac.add(d_done, (tail_a_res["route"] as Dictionary)["total"])
		if not IntFrac.is_valid(total_a):
			return _frac_err()

	var total_b: Variant = null
	if String(tail_b_res["status"]) == "empty":
		total_b = d_rem
	elif String(tail_b_res["status"]) == "route":
		total_b = IntFrac.add(d_rem, (tail_b_res["route"] as Dictionary)["total"])
		if not IntFrac.is_valid(total_b):
			return _frac_err()

	if total_a == null and total_b == null:
		return _err(ERR_ROUTE_NOT_FOUND)

	var branch: String = REROUTE_BRANCH_FORWARD
	if total_b == null:
		branch = REROUTE_BRANCH_TURNAROUND
	elif total_a == null:
		branch = REROUTE_BRANCH_FORWARD
	elif IntFrac.cmp(total_a, total_b) < 0:
		branch = REROUTE_BRANCH_TURNAROUND
	else:
		branch = REROUTE_BRANCH_FORWARD

	var prev_seg0_skip: PackedInt64Array = voyage.get("reroute_seg0_skip_cells", IntFrac.zero())
	var new_acc_cells: int = int(voyage.get("accumulated_sailed_cells_raw", 0))
	var new_acc_weighted: int = int(voyage.get("accumulated_weighted_wear_raw", 0))
	for i in range(seg_idx):
		var p_seg: Dictionary = segs[i]
		var p_dist: PackedInt64Array = p_seg["dist"]
		if i == 0 and prev_seg0_skip[0] > 0:
			p_dist = IntFrac.sub(p_dist, prev_seg0_skip)
			if p_dist[0] < 0:
				p_dist = IntFrac.zero()
		var pw: Array = compute_segment_wear_raw(p_dist, p_seg["wear"])
		new_acc_cells += int(pw[0])
		new_acc_weighted += int(pw[1])
	var cur_d_done: PackedInt64Array = d_done
	if seg_idx == 0 and prev_seg0_skip[0] > 0:
		cur_d_done = IntFrac.sub(cur_d_done, prev_seg0_skip)
		if cur_d_done[0] < 0:
			cur_d_done = IntFrac.zero()
	var cur_pw: Array = compute_segment_wear_raw(cur_d_done, seg["wear"])
	new_acc_cells += int(cur_pw[0])
	new_acc_weighted += int(cur_pw[1])

	var canon_lane_id: String = _canon_lane_id(u, v, String(seg.get("lane_id", "")))
	var new_segs: Array = []
	var new_node_path: Array = []
	var new_route_total: PackedInt64Array = seg_len
	var new_origin: String = u
	var new_rem_total: PackedInt64Array = IntFrac.zero()
	var new_rem_seg: PackedInt64Array = IntFrac.zero()
	var new_prog_raw: int = int(voyage.get("progress_raw", 0))
	var new_dot_idx: int = int(voyage.get("dot_idx", 0))

	if branch == REROUTE_BRANCH_FORWARD:
		new_origin = u
		new_segs.append(seg)
		new_node_path = [u, v]
		if String(tail_b_res["status"]) == "route":
			var tb: Dictionary = tail_b_res["route"]
			new_segs.append_array(tb["segments"] as Array)
			var tbn: Array = tb["node_path"] as Array
			for j in range(1, tbn.size()):
				new_node_path.append(tbn[j])
			new_route_total = IntFrac.add(seg_len, tb["total"])
		new_rem_total = total_b
		new_rem_seg = d_rem
	else:
		new_origin = v
		var seg_pts: Array = (seg.get("track_points", []) as Array) if seg.get("track_points", null) is Array else []
		var rev_pts: Array = _reverse_track_points(seg_pts) if not seg_pts.is_empty() else []
		var rev_seg: Dictionary = {
			"from": v,
			"to": u,
			"dist": seg_len,
			"wear": seg["wear"],
			"lane_id": String(seg.get("lane_id", "")),
			"lane_category": String(seg.get("lane_category", LANE_CATEGORY_COASTAL)),
			"track_points": rev_pts,
		}
		new_segs.append(rev_seg)
		new_node_path = [v, u]
		if String(tail_a_res["status"]) == "route":
			var ta: Dictionary = tail_a_res["route"]
			new_segs.append_array(ta["segments"] as Array)
			var tan: Array = ta["node_path"] as Array
			for j in range(1, tan.size()):
				new_node_path.append(tan[j])
			new_route_total = IntFrac.add(seg_len, ta["total"])
		new_rem_total = total_a
		new_rem_seg = d_done
		var n_seg_dots: int = maxi(1, seg_pts.size() - 1) if not seg_pts.is_empty() else 1
		var old_dot_idx: int = clampi(int(voyage.get("dot_idx", 0)), 0, n_seg_dots)
		new_dot_idx = clampi(n_seg_dots - old_dot_idx, 0, n_seg_dots)
		new_prog_raw = Int128Math.mul_div_floor(d_rem[0], CELL_PROGRESS_SCALE, d_rem[1]) if d_rem[0] > 0 else 0

	if not IntFrac.is_valid(new_route_total):
		return _frac_err()
	var new_ratio: PackedInt64Array = _wear_ratio(new_segs, new_route_total)
	if not IntFrac.is_valid(new_ratio):
		return _frac_err()

	var eta_ticks: int = min_voyage_ticks
	if IntFrac.cmp(new_rem_total, IntFrac.zero()) > 0:
		var eta_res: Dictionary = compute_voyage_ticks(new_rem_total, voyage["speed"], min_voyage_ticks)
		if not bool(eta_res.get("ok", false)):
			return eta_res
		eta_ticks = int(eta_res["value"])

	var new_route: Dictionary = {
		"origin": new_origin,
		"destination": target_node_id,
		"segments": new_segs,
		"node_path": new_node_path,
		"total": new_route_total,
		"wear_ratio": new_ratio,
	}
	var new_seg0_skip: PackedInt64Array = IntFrac.sub(seg_len, new_rem_seg)
	if not IntFrac.is_valid(new_seg0_skip):
		return _frac_err()
	if new_seg0_skip[0] < 0:
		new_seg0_skip = IntFrac.zero()
	var new_voyage: Dictionary = {
		"route": new_route,
		"departed_tick": int(voyage["departed_tick"]),
		"speed": voyage["speed"],
		"remaining_total": new_rem_total,
		"seg_idx": 0,
		"remaining_seg": new_rem_seg,
		"eta": eta_ticks,
		"progress_raw": new_prog_raw,
		"dot_idx": new_dot_idx,
		"current_lane_id": canon_lane_id,
		"current_bucket_id": int(voyage.get("current_bucket_id", 0)),
		"accumulated_sailed_cells_raw": new_acc_cells,
		"accumulated_weighted_wear_raw": new_acc_weighted,
		"reroute_seg0_skip_cells": new_seg0_skip,
	}
	return {
		"ok": true,
		"branch": branch,
		"target_node_id": target_node_id,
		"new_voyage": new_voyage,
		"candidate_a_cells": total_a,
		"candidate_b_cells": total_b,
	}

