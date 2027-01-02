extends RefCounted
## 雙層海道拓撲與空間碰撞桶槽子系統（Stage 1 / G9A，1:1 對應 src/silver_sim/maritime_network.py）。
##
## 雙層分離設計：
##   1. 上層宏觀拓撲圖（Macro Graph）：僅含港口（port）與海上要衝（chokepoint / waypoint），
##      載入時預計算純整數 O(1) 全對全最短航路查表，並支援要衝封鎖時重建繞行路由表。
##   2. 下層微觀步進陣列（Micro Track Array）：每條航道維護 track_points 等距水程小航點，
##      航行進度以純整數 progress_raw 累加，透過單次整數除法 O(1) 映射至 dot_idx。
##   3. 空間碰撞桶槽（Spatial Bucket ID）：每座要衝與每顆 (lane_id, dot_idx) 配發唯一整數桶槽 ID，
##      每 tick 做 O(1) 登記／移動，供 Stage 2 海戰攔截直接掛載。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")

const ERR_VALUE: String = "ValueError"
const ERR_ROUTE_NOT_FOUND: String = "RouteNotFoundError"
const DEFAULT_CELLS_PER_TRACK_DOT: int = 4
const DEFAULT_COASTAL_WEAR_NUM: int = 1
const DEFAULT_COASTAL_WEAR_DEN: int = 1
const DEFAULT_OPEN_SEA_WEAR_NUM: int = 6
const DEFAULT_OPEN_SEA_WEAR_DEN: int = 5
const DEFAULT_STRAIT_WEAR_NUM: int = 1
const DEFAULT_STRAIT_WEAR_DEN: int = 1
const MIN_DOTS_PER_LANE: int = 2
const FIRST_BUCKET_ID: int = 1

var _sea_chart: SeaChart = null
var _config: Dictionary = {}
var _node_coords: Dictionary = {}

var _port_ids: Array = []
var _chokepoint_ids: Array = []
var _all_node_ids: Array = []

var _chokepoint_bucket_ids: Dictionary = {}
var _lane_dot_buckets: Dictionary = {}
var _lane_track_points: Dictionary = {}
var _lane_lookup: Dictionary = {}
var _total_buckets: int = 0

var _fleet_bucket: Dictionary = {}
var _bucket_fleets: Dictionary = {}

var _blocked_chokepoints: Dictionary = {}
var _route_table: Dictionary = {}
var _distance_table_int: Dictionary = {}


static func make_config(raw: Dictionary = {}) -> Dictionary:
	var cpd: int = int(raw.get("cells_per_track_dot", DEFAULT_CELLS_PER_TRACK_DOT))
	if cpd < 1:
		return {"ok": false, "error": ERR_VALUE}
	var coastal: PackedInt64Array = IntFrac.make(DEFAULT_COASTAL_WEAR_NUM, DEFAULT_COASTAL_WEAR_DEN)
	if raw.has("coastal_wear_multiplier") and raw["coastal_wear_multiplier"] is PackedInt64Array:
		coastal = raw["coastal_wear_multiplier"]
	var open_sea: PackedInt64Array = IntFrac.make(DEFAULT_OPEN_SEA_WEAR_NUM, DEFAULT_OPEN_SEA_WEAR_DEN)
	if raw.has("open_sea_wear_multiplier") and raw["open_sea_wear_multiplier"] is PackedInt64Array:
		open_sea = raw["open_sea_wear_multiplier"]
	var strait: PackedInt64Array = IntFrac.make(DEFAULT_STRAIT_WEAR_NUM, DEFAULT_STRAIT_WEAR_DEN)
	if raw.has("chokepoint_strait_wear_multiplier") and raw["chokepoint_strait_wear_multiplier"] is PackedInt64Array:
		strait = raw["chokepoint_strait_wear_multiplier"]
	return {
		"ok": true,
		"config": {
			"cells_per_track_dot": cpd,
			"coastal_wear_multiplier": coastal,
			"open_sea_wear_multiplier": open_sea,
			"chokepoint_strait_wear_multiplier": strait,
			"allow_shallow_ship_on_open_sea": bool(raw.get("allow_shallow_ship_on_open_sea", true)),
		},
	}


static func _canon_lane_id(from_id: String, to_id: String, raw_id: String) -> String:
	if raw_id != "":
		return raw_id
	return "%s__%s" % [from_id, to_id] if from_id < to_id else "%s__%s" % [to_id, from_id]


static func _dir_key(u: String, v: String) -> String:
	return "%s->%s" % [u, v]


static func _dot_bucket_key(canon_id: String, dot_idx: int) -> String:
	return "%s#%d" % [canon_id, dot_idx]


static func create(sea_chart: SeaChart, config: Dictionary = {}, node_coords: Dictionary = {}) -> Dictionary:
	var cfg: Dictionary = config
	if cfg.is_empty():
		var cr: Dictionary = make_config({})
		if not bool(cr.get("ok", false)):
			return cr
		cfg = cr["config"]
	var net: RefCounted = load("res://core/world/maritime_network.gd").new()
	net._sea_chart = sea_chart
	net._config = cfg.duplicate(true)
	net._node_coords = node_coords.duplicate(true)

	net._port_ids = sea_chart.list_port_ids().duplicate()
	net._chokepoint_ids = sea_chart.list_waypoint_ids().duplicate()
	var seen_nodes: Dictionary = {}
	for pid in net._port_ids:
		seen_nodes[String(pid)] = true
	for cid in net._chokepoint_ids:
		seen_nodes[String(cid)] = true
	net._all_node_ids = seen_nodes.keys()
	net._all_node_ids.sort()

	var next_bucket: int = FIRST_BUCKET_ID
	for cp_v in net._chokepoint_ids:
		net._chokepoint_bucket_ids[String(cp_v)] = next_bucket
		next_bucket += 1

	var seen_canon: Dictionary = {}
	for u_v in net._all_node_ids:
		var u: String = String(u_v)
		for lane_v in sea_chart.neighbors(u):
			var lane: Dictionary = lane_v
			var fn: String = String(lane["from"])
			var tn: String = String(lane["to"])
			var dk: String = _dir_key(fn, tn)
			net._lane_lookup[dk] = lane
			var canon_id: String = _canon_lane_id(fn, tn, String(lane.get("lane_id", "")))
			var lane_pts: Array = lane.get("track_points", []) as Array
			if not lane_pts.is_empty():
				net._lane_track_points[dk] = lane_pts
			else:
				var pu: Array = net._node_coords.get(fn, [0, 0]) as Array
				var pv: Array = net._node_coords.get(tn, [0, 0]) as Array
				net._lane_track_points[dk] = [pu, pv]
			if not seen_canon.has(canon_id):
				seen_canon[canon_id] = true
				var pts: Array = net._lane_track_points[dk] as Array
				var n_dots: int = maxi(MIN_DOTS_PER_LANE, pts.size())
				for d_idx in range(n_dots):
					net._lane_dot_buckets[_dot_bucket_key(canon_id, d_idx)] = next_bucket
					next_bucket += 1

	net._total_buckets = next_bucket - 1
	net.rebuild_routing_table([])
	return {"ok": true, "network": net}


func sea_chart() -> SeaChart:
	return _sea_chart


func config() -> Dictionary:
	return _config


func blocked_chokepoints() -> Array:
	var out: Array = _blocked_chokepoints.keys()
	out.sort()
	return out


func total_buckets() -> int:
	return _total_buckets


func total_track_point_count(interior_only: bool = false) -> int:
	var seen: Dictionary = {}
	var total: int = 0
	for dk_v in _lane_lookup:
		var lane: Dictionary = _lane_lookup[dk_v]
		var fn: String = String(lane["from"])
		var tn: String = String(lane["to"])
		var canon_id: String = _canon_lane_id(fn, tn, String(lane.get("lane_id", "")))
		if seen.has(canon_id):
			continue
		seen[canon_id] = true
		var pts: Array = _lane_track_points.get(dk_v, []) as Array
		total += maxi(0, pts.size() - 2) if interior_only else pts.size()
	return total


func rebuild_routing_table(blocked_list: Array = []) -> void:
	_blocked_chokepoints.clear()
	for cp_v in blocked_list:
		var cp_id: String = String(cp_v)
		if _chokepoint_bucket_ids.has(cp_id):
			_blocked_chokepoints[cp_id] = true

	var new_routes: Dictionary = {}
	var new_dists: Dictionary = {}

	for origin_v in _all_node_ids:
		var origin: String = String(origin_v)
		var start_path: Array = [origin]
		var best: Dictionary = {origin: [IntFrac.zero(), start_path]}
		var open: Array = [[IntFrac.zero(), start_path, origin]]
		while not open.is_empty():
			var min_i: int = 0
			for i in range(1, open.size()):
				if SeaChart._key_cmp(open[i][0], open[i][1], open[min_i][0], open[min_i][1]) < 0:
					min_i = i
			var item: Array = open[min_i]
			open.remove_at(min_i)
			var dist: PackedInt64Array = item[0]
			var path: Array = item[1]
			var curr: String = item[2]
			var cb: Array = best[curr]
			if SeaChart._key_cmp(dist, path, cb[0], cb[1]) > 0:
				continue
			for lane_v in _sea_chart.neighbors(curr):
				var lane: Dictionary = lane_v
				var nxt: String = String(lane["to"])
				if _blocked_chokepoints.has(nxt):
					continue
				var nxt_dist: PackedInt64Array = IntFrac.add(dist, lane["dist"])
				if not IntFrac.is_valid(nxt_dist):
					Int128Math.take_error()
					continue
				var nxt_path: Array = path.duplicate()
				nxt_path.append(nxt)
				var prev: Variant = best.get(nxt, null)
				if prev == null or SeaChart._key_cmp(nxt_dist, nxt_path, prev[0], prev[1]) < 0:
					best[nxt] = [nxt_dist, nxt_path]
					open.append([nxt_dist, nxt_path, nxt])

		for dest_v in _all_node_ids:
			var dest: String = String(dest_v)
			if dest == origin or _blocked_chokepoints.has(dest):
				continue
			if not best.has(dest):
				continue
			var entry: Array = best[dest]
			var d_frac: PackedInt64Array = entry[0]
			var p_arr: Array = entry[1]
			var segs: Array = []
			for i in range(p_arr.size() - 1):
				segs.append(_lane_lookup[_dir_key(String(p_arr[i]), String(p_arr[i + 1]))])
			var ratio: PackedInt64Array = SeaChart._wear_ratio(segs, d_frac)
			var rk: String = _dir_key(origin, dest)
			new_routes[rk] = {
				"origin": origin,
				"destination": dest,
				"segments": segs,
				"node_path": p_arr,
				"total": d_frac,
				"wear_ratio": ratio,
			}
			new_dists[rk] = int(d_frac[0] / d_frac[1])

	_route_table = new_routes
	_distance_table_int = new_dists


func shortest_route_fast(origin_port_id: String, destination_port_id: String) -> Dictionary:
	var rk: String = _dir_key(origin_port_id, destination_port_id)
	if _route_table.has(rk):
		return {"ok": true, "route": _route_table[rk]}
	if origin_port_id == destination_port_id:
		return {"ok": false, "error": ERR_VALUE}
	if not _blocked_chokepoints.is_empty():
		return {"ok": false, "error": ERR_ROUTE_NOT_FOUND}
	if not _sea_chart.is_port(origin_port_id) or not _sea_chart.is_port(destination_port_id):
		return _shortest_between_any_nodes(origin_port_id, destination_port_id)
	return _sea_chart.shortest_route(origin_port_id, destination_port_id)


func shortest_distance_cells_int(origin_port_id: String, destination_port_id: String) -> Variant:
	if origin_port_id == destination_port_id:
		return 0
	var rk: String = _dir_key(origin_port_id, destination_port_id)
	return _distance_table_int.get(rk, null)


func _shortest_between_any_nodes(start_id: String, end_id: String) -> Dictionary:
	if start_id == end_id:
		return {"ok": false, "error": ERR_VALUE}
	if _blocked_chokepoints.has(end_id):
		return {"ok": false, "error": ERR_ROUTE_NOT_FOUND}
	var start_path: Array = [start_id]
	var best: Dictionary = {start_id: [IntFrac.zero(), start_path]}
	var open: Array = [[IntFrac.zero(), start_path, start_id]]
	while not open.is_empty():
		var min_i: int = 0
		for i in range(1, open.size()):
			if SeaChart._key_cmp(open[i][0], open[i][1], open[min_i][0], open[min_i][1]) < 0:
				min_i = i
		var item: Array = open[min_i]
		open.remove_at(min_i)
		var dist: PackedInt64Array = item[0]
		var path: Array = item[1]
		var curr: String = item[2]
		var cb: Array = best[curr]
		if SeaChart._key_cmp(dist, path, cb[0], cb[1]) > 0:
			continue
		if curr == end_id:
			var segs: Array = []
			for i in range(path.size() - 1):
				segs.append(_lane_lookup[_dir_key(String(path[i]), String(path[i + 1]))])
			var ratio: PackedInt64Array = SeaChart._wear_ratio(segs, dist)
			return {
				"ok": true,
				"route": {
					"origin": start_id,
					"destination": end_id,
					"segments": segs,
					"node_path": path,
					"total": dist,
					"wear_ratio": ratio,
				},
			}
		for lane_v in _sea_chart.neighbors(curr):
			var lane: Dictionary = lane_v
			var nxt: String = String(lane["to"])
			if _blocked_chokepoints.has(nxt):
				continue
			var nxt_dist: PackedInt64Array = IntFrac.add(dist, lane["dist"])
			if not IntFrac.is_valid(nxt_dist):
				Int128Math.take_error()
				continue
			var nxt_path: Array = path.duplicate()
			nxt_path.append(nxt)
			var prev: Variant = best.get(nxt, null)
			if prev == null or SeaChart._key_cmp(nxt_dist, nxt_path, prev[0], prev[1]) < 0:
				best[nxt] = [nxt_dist, nxt_path]
				open.append([nxt_dist, nxt_path, nxt])
	return {"ok": false, "error": ERR_ROUTE_NOT_FOUND}


func route_via_waypoints(origin_port_id: String, destination_port_id: String, waypoints: Array) -> Dictionary:
	var wp_list: Array = []
	for wp_v in waypoints:
		var wp: String = String(wp_v)
		if wp != "" and wp != origin_port_id and wp != destination_port_id:
			wp_list.append(wp)
	if wp_list.is_empty():
		return shortest_route_fast(origin_port_id, destination_port_id)
	var chain: Array = [origin_port_id]
	chain.append_array(wp_list)
	chain.append(destination_port_id)
	var all_segs: Array = []
	var node_path: Array = [origin_port_id]
	var total_dist: PackedInt64Array = IntFrac.zero()
	for idx in range(chain.size() - 1):
		var a: String = String(chain[idx])
		var b: String = String(chain[idx + 1])
		if a == b:
			continue
		var leg_res: Dictionary = shortest_route_fast(a, b)
		if not bool(leg_res.get("ok", false)):
			return leg_res
		var leg: Dictionary = leg_res["route"]
		all_segs.append_array(leg["segments"] as Array)
		var leg_nodes: Array = leg["node_path"] as Array
		for j in range(1, leg_nodes.size()):
			node_path.append(leg_nodes[j])
		total_dist = IntFrac.add(total_dist, leg["total"])
	if all_segs.is_empty():
		return {"ok": false, "error": ERR_VALUE}
	var ratio: PackedInt64Array = SeaChart._wear_ratio(all_segs, total_dist)
	return {
		"ok": true,
		"route": {
			"origin": origin_port_id,
			"destination": destination_port_id,
			"segments": all_segs,
			"node_path": node_path,
			"total": total_dist,
			"wear_ratio": ratio,
		},
	}


func chokepoint_bucket_id(chokepoint_id: String) -> int:
	return int(_chokepoint_bucket_ids.get(chokepoint_id, 0))


func bucket_id_for_lane_dot(lane: Dictionary, dot_idx: int) -> int:
	var fn: String = String(lane["from"])
	var tn: String = String(lane["to"])
	var pts: Array = lane.get("track_points", []) as Array
	var n_dots: int = maxi(MIN_DOTS_PER_LANE, pts.size())
	var canon_id: String = _canon_lane_id(fn, tn, String(lane.get("lane_id", "")))
	var mapped_idx: int = dot_idx
	if fn > tn:
		mapped_idx = maxi(0, (n_dots - 1) - dot_idx)
	mapped_idx = clampi(mapped_idx, 0, n_dots - 1)
	return int(_lane_dot_buckets.get(_dot_bucket_key(canon_id, mapped_idx), 0))


func locate_on_segment(lane: Dictionary, progress_raw: int, segment_len_raw: int) -> Dictionary:
	var fn: String = String(lane["from"])
	var tn: String = String(lane["to"])
	var dk: String = _dir_key(fn, tn)
	var pts: Array = _lane_track_points.get(dk, []) as Array
	if pts.is_empty():
		var pu: Array = _node_coords.get(fn, [0, 0]) as Array
		var pv: Array = _node_coords.get(tn, [0, 0]) as Array
		pts = [pu, pv]
	var n_dots: int = pts.size()
	var n_seg: int = maxi(1, n_dots - 1)
	var dot_idx: int = 0
	if segment_len_raw <= 0 or progress_raw <= 0:
		dot_idx = 0
	elif progress_raw >= segment_len_raw:
		dot_idx = n_seg
	else:
		dot_idx = clampi(int((progress_raw * n_seg) / segment_len_raw), 0, n_seg)
	var canon_id: String = _canon_lane_id(fn, tn, String(lane.get("lane_id", "")))
	var pt: Array = pts[dot_idx] as Array
	var b_id: int = bucket_id_for_lane_dot(lane, dot_idx)
	return {
		"lane_id": canon_id,
		"dot_idx": dot_idx,
		"total_dots": n_dots,
		"bucket_id": b_id,
		"map_x": int(pt[0]),
		"map_y": int(pt[1]),
	}


func register_fleet_bucket(fleet_id: String, bucket_id: int) -> void:
	var prev: int = int(_fleet_bucket.get(fleet_id, 0))
	if prev == bucket_id:
		return
	if prev > 0 and _bucket_fleets.has(prev):
		var prev_set: Dictionary = _bucket_fleets[prev]
		prev_set.erase(fleet_id)
		if prev_set.is_empty():
			_bucket_fleets.erase(prev)
	if bucket_id > 0:
		_fleet_bucket[fleet_id] = bucket_id
		if not _bucket_fleets.has(bucket_id):
			_bucket_fleets[bucket_id] = {}
		(_bucket_fleets[bucket_id] as Dictionary)[fleet_id] = true
	else:
		_fleet_bucket.erase(fleet_id)


func fleet_bucket_id(fleet_id: String) -> int:
	return int(_fleet_bucket.get(fleet_id, 0))


func fleets_in_bucket(bucket_id: int) -> Array:
	if not _bucket_fleets.has(bucket_id):
		return []
	var out: Array = (_bucket_fleets[bucket_id] as Dictionary).keys()
	out.sort()
	return out


func lane_track_points(from_id: String, to_id: String) -> Array:
	return _lane_track_points.get(_dir_key(from_id, to_id), []) as Array


func export_save_state() -> Dictionary:
	var fb_out: Dictionary = {}
	var fkeys: Array = _fleet_bucket.keys()
	fkeys.sort()
	for fk in fkeys:
		fb_out[String(fk)] = int(_fleet_bucket[fk])
	return {
		"blocked_chokepoints": blocked_chokepoints(),
		"fleet_bucket": fb_out,
	}


func restore_save_state(st: Variant) -> Dictionary:
	if st == null:
		return {"ok": true}
	if not (st is Dictionary):
		return {"ok": false, "error": ERR_VALUE}
	var d: Dictionary = st
	var blk: Array = d.get("blocked_chokepoints", []) as Array
	rebuild_routing_table(blk)
	_fleet_bucket.clear()
	_bucket_fleets.clear()
	var fb: Dictionary = d.get("fleet_bucket", {}) as Dictionary
	for fk_v in fb:
		register_fleet_bucket(String(fk_v), int(fb[fk_v]))
	return {"ok": true}
