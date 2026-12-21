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


## 開航；回傳 {ok, state}。state：{route, departed_tick, speed, remaining_total, seg_idx, remaining_seg, eta, progress_raw, dot_idx, current_lane_id, current_bucket_id}。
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
	var prog_raw: int = int((cursor[0] * PROGRESS_RAW_SCALE) / cursor[1]) if cursor[0] > 0 else 0
	var seg_len_raw: int = int((seg_len[0] * PROGRESS_RAW_SCALE) / seg_len[1]) if seg_len[0] > 0 else 1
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
		},
	}
