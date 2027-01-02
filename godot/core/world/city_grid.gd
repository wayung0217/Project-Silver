extends RefCounted
## G17A 城內景《南都繁會圖》實體棋盤、6 棟封閉里坊選址與免費 A* 正交鋪路模組（零浮點數）。
## 與 Python `src/silver_sim/city_grid.py` 1:1 對齊：
##   - 全部座標、尺寸、分數與費用皆採純整數 int，嚴禁 float。
##   - 支援 `workshop_zone_policy` 三態：`all_zones` / `split_by_industry` / `outside_walls_only`。
##   - 嚴格「6 棟一坊（2×3 棟 2×2）」封閉里坊模數與橫巷截斷（禁無限長貪食蛇街道）。
##   - 支援三階段築城（wall_stage 0 → 1 → 2，舊內牆永久保留）、黃土路自動轉青石板與地段分升格。

const StrictJson = preload("res://core/io/strict_json.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")

const DEFAULT_TEMPLATES_RES_PATH: String = "res://config/city_grid_templates.json"
const DEFAULT_TEMPLATES_REL_PATH: String = "data/city_grid_templates.json"

const WALL_STAGE_NONE: int = 0
const WALL_STAGE_INNER: int = 1
const WALL_STAGE_OUTER: int = 2

const ROAD_BLUESTONE: String = "bluestone"
const ROAD_SUBURB: String = "suburb"

const ZONE_A: String = "zone_a"
const ZONE_B: String = "zone_b"
const ZONE_C: String = "zone_c"

const POLICY_ALL_ZONES: String = "all_zones"
const POLICY_SPLIT_BY_INDUSTRY: String = "split_by_industry"
const POLICY_OUTSIDE_WALLS_ONLY: String = "outside_walls_only"

const DEFAULT_MAX_BLOCK_SPAN: int = 6
const DEFAULT_MAX_SUBURB_IND_SPAN: int = 8
const DEFAULT_GATE_OUTER_DIST: int = 5
const DEFAULT_SCORE_INNER: int = 100
const DEFAULT_SCORE_OUTER: int = 60
const DEFAULT_SCORE_SUBURB: int = 40
const DEFAULT_AI_WALL_FILL_PCT: int = 75
const DEFAULT_AI_WALL_INNER_MIN_POP: int = 120
const DEFAULT_AI_WALL_OUTER_MIN_POP: int = 280
const LARGE_INT: int = 1000000000

const FACING_SW: String = "SW"
const FACING_SE: String = "SE"
const DEFAULT_SPRITE_SCALE_PERMILLE: int = 625
const ASTAR_MAX_STEPS: int = 8192

# A* 自動鋪路權重常數（單位：尋路權重；來源：G33-S4 保護完整空置 2×2 可建地塊，待定佔位）
const ROAD_STEP_BASE_COST: int = 1  # 一般可通行巷道／既有道路外緣之單步基礎成本
const PROTECTED_LOT_ROAD_STEP_PENALTY: int = 12  # 踏入完整空置 2×2 里坊地塊之迴避懲罰（單步總成本 13）


static func normalize_facing(facing: String) -> String:
	var val: String = facing.strip_edges().to_upper()
	if val == FACING_SE:
		return FACING_SE
	return FACING_SW


static func cell_key(gx: int, gy: int) -> int:
	return (gy << 16) | (gx & 0xFFFF)


static func key_gx(k: int) -> int:
	return k & 0xFFFF


static func key_gy(k: int) -> int:
	return k >> 16


static func default_rules() -> Dictionary:
	return {
		"workshop_zone_policy": POLICY_ALL_ZONES,
		"road_build_free": true,
		"demolish_enabled": false,
		"max_block_span_cells": DEFAULT_MAX_BLOCK_SPAN,
		"max_suburb_industrial_span_cells": DEFAULT_MAX_SUBURB_IND_SPAN,
		"ai_wall_auto_upgrade_fill_pct": DEFAULT_AI_WALL_FILL_PCT,
		"ai_wall_inner_min_population": DEFAULT_AI_WALL_INNER_MIN_POP,
		"ai_wall_outer_min_population": DEFAULT_AI_WALL_OUTER_MIN_POP,
		"gate_outer_ring_distance": DEFAULT_GATE_OUTER_DIST,
		"zone_score_inner": DEFAULT_SCORE_INNER,
		"zone_score_outer": DEFAULT_SCORE_OUTER,
		"zone_score_suburb": DEFAULT_SCORE_SUBURB,
	}


static func parse_rules(raw_v: Variant) -> Dictionary:
	var out: Dictionary = default_rules()
	if not (raw_v is Dictionary):
		return out
	var raw: Dictionary = raw_v
	if raw.has("workshop_zone_policy"):
		out["workshop_zone_policy"] = String(raw["workshop_zone_policy"])
	if raw.has("road_build_free"):
		out["road_build_free"] = bool(raw["road_build_free"])
	if raw.has("demolish_enabled"):
		out["demolish_enabled"] = bool(raw["demolish_enabled"])
	for ik in [
		"max_block_span_cells",
		"max_suburb_industrial_span_cells",
		"ai_wall_auto_upgrade_fill_pct",
		"ai_wall_inner_min_population",
		"ai_wall_outer_min_population",
		"gate_outer_ring_distance",
		"zone_score_inner",
		"zone_score_outer",
		"zone_score_suburb",
	]:
		if raw.has(ik):
			out[ik] = int(raw[ik])
	return out


class CityGridCatalog extends RefCounted:
	var cols: int = 74
	var rows: int = 74
	var tile_w: int = 80
	var tile_h: int = 40
	var iso_step_x: int = 40
	var iso_step_y: int = 20
	var origin_x: int = 1600
	var origin_y: int = -488
	var sprite_scale_permille: int = DEFAULT_SPRITE_SCALE_PERMILLE
	var canvas_width: int = 3200
	var canvas_height: int = 2400
	var ward_net_w: int = 4
	var ward_net_h: int = 6
	var ward_period_x: int = 5
	var ward_period_y: int = 7
	var workshop_asset_by_good: Dictionary = {}
	var light_industry_goods: Dictionary = {}
	var port_template_map: Dictionary = {}
	var templates: Dictionary = {}

	static func load_default(path_override: String = "") -> Dictionary:
		var path: String = path_override
		if path.is_empty():
			if FileAccess.file_exists(DEFAULT_TEMPLATES_RES_PATH):
				path = DEFAULT_TEMPLATES_RES_PATH
			else:
				path = RepoPaths.repo_root().path_join(DEFAULT_TEMPLATES_REL_PATH)
		if not FileAccess.file_exists(path):
			return {"ok": false, "error": "找不到棋盤模板設定檔：%s" % path}
		var txt: String = FileAccess.get_file_as_string(path)
		if txt.is_empty():
			return {"ok": false, "error": "棋盤模板設定檔為空：%s" % path}
		var pr: Dictionary = StrictJson.parse(txt, false)
		if not bool(pr.get("ok", false)):
			return {"ok": false, "error": "棋盤模板 JSON 解析失敗：%s" % String(pr.get("error", ""))}
		var cat := CityGridCatalog.new()
		cat._init_from_dict(pr["value"] as Dictionary)
		return {"ok": true, "catalog": cat}

	func _init_from_dict(raw: Dictionary) -> void:
		var g: Dictionary = raw["grid"]
		canvas_width = int(g["canvas_width"])
		canvas_height = int(g["canvas_height"])
		cols = int(g["cols"])
		rows = int(g["rows"])
		tile_w = int(g["tile_w"])
		tile_h = int(g["tile_h"])
		iso_step_x = int(g["iso_step_x"])
		iso_step_y = int(g["iso_step_y"])
		origin_x = int(g["origin_x"])
		origin_y = int(g["origin_y"])
		sprite_scale_permille = int(g.get("sprite_scale_permille", DEFAULT_SPRITE_SCALE_PERMILLE))
		ward_net_w = int(g.get("ward_net_w", 4))
		ward_net_h = int(g.get("ward_net_h", 6))
		ward_period_x = int(g.get("ward_period_x", 5))
		ward_period_y = int(g.get("ward_period_y", 7))

		workshop_asset_by_good.clear()
		var wag: Dictionary = raw.get("workshop_asset_by_good", {})
		for gid_v in wag:
			workshop_asset_by_good[String(gid_v)] = String(wag[gid_v])

		light_industry_goods.clear()
		for lg_v in raw.get("light_industry_goods", []):
			light_industry_goods[String(lg_v)] = true

		port_template_map.clear()
		var ptm: Dictionary = raw.get("port_template_map", {})
		for cid_v in ptm:
			var entry: Dictionary = ptm[cid_v]
			port_template_map[String(cid_v)] = {
				"template_id": String(entry["template_id"]),
				"initial_wall_stage": int(entry.get("initial_wall_stage", 0)),
			}

		templates.clear()
		var tmap: Dictionary = raw.get("templates", {})
		for tid_v in tmap:
			var tid: String = String(tid_v)
			var td: Dictionary = tmap[tid_v]
			templates[tid] = _compile_template(tid, td)

	func _compile_template(tid: String, td: Dictionary) -> Dictionary:
		var wi_set: Dictionary = {}
		for c_v in td.get("wall_corridor_inner", []):
			var c: Array = c_v
			wi_set[(int(c[1]) << 16) | (int(c[0]) & 0xFFFF)] = true
		var wi_corners: Dictionary = {}
		for c_v in td.get("wall_corridor_inner_corners", []):
			var c: Array = c_v
			wi_corners[(int(c[1]) << 16) | (int(c[0]) & 0xFFFF)] = true
		var wo_set: Dictionary = {}
		for c_v in td.get("wall_corridor_outer", []):
			var c: Array = c_v
			wo_set[(int(c[1]) << 16) | (int(c[0]) & 0xFFFF)] = true
		var wo_corners: Dictionary = {}
		for c_v in td.get("wall_corridor_outer_corners", []):
			var c: Array = c_v
			wo_corners[(int(c[1]) << 16) | (int(c[0]) & 0xFFFF)] = true
		var gp_in: Dictionary = {}
		var gp_in_pts: Array = []
		for gs_v in td.get("gate_slots_inner", []):
			var gs: Dictionary = gs_v
			for p_v in gs.get("pass_cells", []):
				var p: Array = p_v
				var k: int = (int(p[1]) << 16) | (int(p[0]) & 0xFFFF)
				gp_in[k] = true
				gp_in_pts.append([int(p[0]), int(p[1])])
		var gp_out: Dictionary = {}
		for gs_v in td.get("gate_slots_outer", []):
			var gs: Dictionary = gs_v
			for p_v in gs.get("pass_cells", []):
				var p: Array = p_v
				gp_out[(int(p[1]) << 16) | (int(p[0]) & 0xFFFF)] = true
		var gate_footprint: Dictionary = {}
		var gate_channel: Dictionary = {}
		for gs_list_v in [td.get("gate_slots_inner", []), td.get("gate_slots_outer", [])]:
			for gs_v in (gs_list_v as Array):
				var gs: Dictionary = gs_v
				var gx0: int = int(gs.get("gx", 0))
				var gy0: int = int(gs.get("gy", 0))
				var gw: int = int(gs.get("w", 3))
				var gh: int = int(gs.get("h", 3))
				var axis: String = String(gs.get("axis", "NW_SE"))
				for dy in range(gh):
					for dx in range(gw):
						gate_footprint[((gy0 + dy) << 16) | ((gx0 + dx) & 0xFFFF)] = true
				for p_v in gs.get("pass_cells", []):
					var p: Array = p_v
					var px: int = int(p[0])
					var py: int = int(p[1])
					if axis == "NW_SE":
						for dy in range(gh):
							gate_channel[((gy0 + dy) << 16) | (px & 0xFFFF)] = true
					else:
						for dx in range(gw):
							gate_channel[(py << 16) | ((gx0 + dx) & 0xFFFF)] = true
		var gate_wings: Dictionary = {}
		for fk_v in gate_footprint.keys():
			if not gate_channel.has(fk_v):
				gate_wings[fk_v] = true
		var plaza_set: Dictionary = {}
		var plaza_pts: Array = []
		var sum_x: int = 0
		var sum_y: int = 0
		for c_v in td.get("plaza_reserved", []):
			var c: Array = c_v
			var gx: int = int(c[0])
			var gy: int = int(c[1])
			plaza_set[(gy << 16) | (gx & 0xFFFF)] = true
			plaza_pts.append([gx, gy])
			sum_x += gx
			sum_y += gy
		var p_cx: int = int(sum_x / maxi(1, plaza_pts.size()))
		var p_cy: int = int(sum_y / maxi(1, plaza_pts.size()))
		var water_set: Dictionary = {}
		for c_v in td.get("water_cells", []):
			var c: Array = c_v
			water_set[(int(c[1]) << 16) | (int(c[0]) & 0xFFFF)] = true
		var quay_set: Dictionary = {}
		for c_v in td.get("quay_cells", []):
			var c: Array = c_v
			quay_set[(int(c[1]) << 16) | (int(c[0]) & 0xFFFF)] = true
		var fc: Array = td.get("focus_center_xy", [1600, 1280])
		var wr: Dictionary = td.get("wall_rings", {}) if td.get("wall_rings", null) is Dictionary else {}
		var raw_ring_in: Array = wr.get("inner", td.get("wall_corridor_inner", [])) as Array
		var raw_ring_out: Array = wr.get("outer", td.get("wall_corridor_outer", [])) as Array
		var ring_in: Array = []
		var ring_in_idx: Dictionary = {}
		for i_ri in range(raw_ring_in.size()):
			var ci: Array = raw_ring_in[i_ri]
			var gx_i: int = int(ci[0])
			var gy_i: int = int(ci[1])
			ring_in.append([gx_i, gy_i])
			ring_in_idx[(gy_i << 16) | (gx_i & 0xFFFF)] = i_ri
		var ring_out: Array = []
		var ring_out_idx: Dictionary = {}
		for i_ro in range(raw_ring_out.size()):
			var co: Array = raw_ring_out[i_ro]
			var gx_o: int = int(co[0])
			var gy_o: int = int(co[1])
			ring_out.append([gx_o, gy_o])
			ring_out_idx[(gy_o << 16) | (gx_o & 0xFFFF)] = i_ro
		var dock_gx: int = p_cx
		var dock_gy: int = p_cy
		for cb_d_v in td.get("civic_buildings", []):
			var cb_d: Dictionary = cb_d_v
			if String(cb_d.get("kind", "")) == "dock":
				dock_gx = int(cb_d["gx"])
				dock_gy = int(cb_d["gy"])
				break
		return {
			"template_id": tid,
			"map_asset_key": String(td["map_asset_key"]),
			"default_dock_asset_key": String(td["default_dock_asset_key"]),
			"waterfront_side": String(td["waterfront_side"]),
			"water_axis": String(td["water_axis"]),
			"water_min_index": int(td["water_min_index"]),
			"quay_index": int(td["quay_index"]),
			"zone_a_rect": (td["zone_a_rect"] as Dictionary).duplicate(true),
			"zone_b_rect": (td["zone_b_rect"] as Dictionary).duplicate(true),
			"wall_inner": wi_set,
			"wall_inner_corners": wi_corners,
			"wall_outer": wo_set,
			"wall_outer_corners": wo_corners,
			"wall_ring_inner_ordered": ring_in,
			"wall_ring_inner_index": ring_in_idx,
			"wall_ring_outer_ordered": ring_out,
			"wall_ring_outer_index": ring_out_idx,
			"gate_slots_inner": (td["gate_slots_inner"] as Array).duplicate(true),
			"gate_slots_outer": (td["gate_slots_outer"] as Array).duplicate(true),
			"gate_pass_inner": gp_in,
			"gate_pass_inner_pts": gp_in_pts,
			"gate_pass_outer": gp_out,
			"gate_footprint_cells": gate_footprint,
			"gate_wing_cells": gate_wings,
			"plaza_reserved": plaza_set,
			"plaza_pts": plaza_pts,
			"plaza_cx": p_cx,
			"plaza_cy": p_cy,
			"dock_gx": dock_gx,
			"dock_gy": dock_gy,
			"civic_buildings": (td["civic_buildings"] as Array).duplicate(true),
			"plaza_props": (td.get("plaza_props", []) as Array).duplicate(true),
			"initial_roads": (td["initial_roads"] as Array).duplicate(true),
			"water_cells": water_set,
			"quay_cells": quay_set,
			"moored_ship_berths": (td["moored_ship_berths"] as Array).duplicate(true),
			"ward_phase_x": int(td["ward_phase_x"]),
			"ward_phase_y": int(td["ward_phase_y"]),
			"focus_center_x": int(fc[0]),
			"focus_center_y": int(fc[1]),
			"cols": cols,
			"rows": rows,
			"tile_w": tile_w,
			"tile_h": tile_h,
			"iso_step_x": iso_step_x,
			"iso_step_y": iso_step_y,
			"origin_x": origin_x,
			"origin_y": origin_y,
			"sprite_scale_permille": sprite_scale_permille,
			"ward_net_w": ward_net_w,
			"ward_net_h": ward_net_h,
			"ward_period_x": ward_period_x,
			"ward_period_y": ward_period_y,
			"workshop_asset_by_good": workshop_asset_by_good,
			"light_industry_goods": light_industry_goods,
		}

	func template_for_port(city_id: String) -> Dictionary:
		if port_template_map.has(city_id):
			var entry: Dictionary = port_template_map[city_id]
			var tid: String = String(entry["template_id"])
			return {
				"template": templates[tid],
				"initial_wall_stage": int(entry["initial_wall_stage"]),
			}
		return {
			"template": templates["DeepBay_SW"],
			"initial_wall_stage": 0,
		}


static func in_rect(rect: Dictionary, gx: int, gy: int) -> bool:
	return gx >= int(rect["gx_min"]) and gx <= int(rect["gx_max"]) and gy >= int(rect["gy_min"]) and gy <= int(rect["gy_max"])


static func zone_of_cell(tpl: Dictionary, gx: int, gy: int) -> String:
	if in_rect(tpl["zone_a_rect"] as Dictionary, gx, gy):
		return ZONE_A
	if in_rect(tpl["zone_b_rect"] as Dictionary, gx, gy):
		return ZONE_B
	return ZONE_C


static func min_manhattan_pts(gx: int, gy: int, pts: Array) -> int:
	var best: int = 9999
	for p_v in pts:
		var p: Array = p_v
		var d: int = absi(gx - int(p[0])) + absi(gy - int(p[1]))
		if d < best:
			best = d
	return best


static func min_manhattan_half_pts(cx2: int, cy2: int, pts: Array) -> int:
	var best: int = 9999
	for p_v in pts:
		var p: Array = p_v
		var d2: int = absi(cx2 - 2 * int(p[0])) + absi(cy2 - 2 * int(p[1]))
		if d2 < best:
			best = d2
	return best


static func ward_origin_for_tpl(tpl: Dictionary, gx: int, gy: int) -> Vector2i:
	var px: int = int(tpl["ward_period_x"])
	var py: int = int(tpl["ward_period_y"])
	var ox: int = ((int(tpl["ward_phase_x"]) % px) + px) % px
	var oy: int = ((int(tpl["ward_phase_y"]) % py) + py) % py
	var dx: int = gx - ox
	var dy: int = gy - oy
	var fx: int = int(dx / px) if dx >= 0 else int((dx - px + 1) / px)
	var fy: int = int(dy / py) if dy >= 0 else int((dy - py + 1) / py)
	return Vector2i(fx * px + ox, fy * py + oy)


static func location_score_for_cell(tpl: Dictionary, wall_stage: int, gx: int, gy: int, rules: Dictionary) -> int:
	var z: String = zone_of_cell(tpl, gx, gy)
	var gate_d: int = int(rules.get("gate_outer_ring_distance", DEFAULT_GATE_OUTER_DIST))
	var s_in: int = int(rules.get("zone_score_inner", DEFAULT_SCORE_INNER))
	var s_out: int = int(rules.get("zone_score_outer", DEFAULT_SCORE_OUTER))
	var s_sub: int = int(rules.get("zone_score_suburb", DEFAULT_SCORE_SUBURB))
	if wall_stage <= WALL_STAGE_NONE:
		if z == ZONE_A and min_manhattan_pts(gx, gy, tpl["plaza_pts"] as Array) <= gate_d:
			return s_in
		if z == ZONE_A:
			return s_out
		return s_sub
	if wall_stage == WALL_STAGE_INNER:
		if z == ZONE_A:
			return s_in
		if z == ZONE_B:
			var wo: Vector2i = ward_origin_for_tpl(tpl, gx, gy)
			var cx2: int = 2 * wo.x + int(tpl["ward_net_w"]) - 1
			var cy2: int = 2 * wo.y + int(tpl["ward_net_h"]) - 1
			if min_manhattan_half_pts(cx2, cy2, tpl["gate_pass_inner_pts"] as Array) <= 2 * gate_d:
				return s_out
		return s_sub
	if z == ZONE_A:
		return s_in
	if z == ZONE_B:
		return s_out
	return s_sub


static func road_style_for_cell(tpl: Dictionary, wall_stage: int, gx: int, gy: int) -> String:
	var z: String = zone_of_cell(tpl, gx, gy)
	if z == ZONE_A:
		return ROAD_BLUESTONE
	if wall_stage >= WALL_STAGE_OUTER and z == ZONE_B:
		return ROAD_BLUESTONE
	var k: int = cell_key(gx, gy)
	if (tpl["gate_pass_inner"] as Dictionary).has(k):
		return ROAD_BLUESTONE
	if wall_stage >= WALL_STAGE_OUTER and (tpl["gate_pass_outer"] as Dictionary).has(k):
		return ROAD_BLUESTONE
	return ROAD_SUBURB


static func is_workshop_allowed_in_zone(
		kind: String,
		good_id: String,
		zone: String,
		wall_stage: int,
		policy: String,
		light_goods: Dictionary) -> bool:
	if kind != "workshop":
		return true
	if policy == POLICY_ALL_ZONES:
		return true
	if policy == POLICY_OUTSIDE_WALLS_ONLY:
		if wall_stage >= WALL_STAGE_OUTER:
			return zone == ZONE_C
		return zone == ZONE_B or zone == ZONE_C
	if policy == POLICY_SPLIT_BY_INDUSTRY:
		if light_goods.has(good_id):
			return true
		if wall_stage >= WALL_STAGE_OUTER:
			return zone == ZONE_C
		return zone == ZONE_B or zone == ZONE_C
	return false


static func housing_asset_for_score(score: int, variant: int) -> String:
	var v: int = 1 if (variant % 2 == 1) else 2
	if score >= 100:
		return "City_Ming_Res_Inner_v%d_2x2" % v
	if score >= 60:
		return "City_Ming_Res_Outer_v%d_2x2" % v
	if variant % 3 == 0:
		return "City_Ming_Res_Suburb_Yard_v1_2x2"
	return "City_Ming_Res_Suburb_v%d_2x2" % v


class PortCityGridState extends RefCounted:
	var city_id: String = ""
	var template: Dictionary = {}
	var wall_stage: int = WALL_STAGE_NONE
	var rules: Dictionary = {}
	var buildings: Dictionary = {}
	var roads: Dictionary = {}
	var _occupied: Dictionary = {}
	var _initial_road_cells: Dictionary = {}
	var _prop_seq: int = 1

	static func default_rules() -> Dictionary:
		return {
			"workshop_zone_policy": POLICY_ALL_ZONES,
			"road_build_free": true,
			"demolish_enabled": false,
			"max_block_span_cells": DEFAULT_MAX_BLOCK_SPAN,
			"max_suburb_industrial_span_cells": DEFAULT_MAX_SUBURB_IND_SPAN,
			"ai_wall_auto_upgrade_fill_pct": DEFAULT_AI_WALL_FILL_PCT,
			"ai_wall_inner_min_population": DEFAULT_AI_WALL_INNER_MIN_POP,
			"ai_wall_outer_min_population": DEFAULT_AI_WALL_OUTER_MIN_POP,
			"gate_outer_ring_distance": DEFAULT_GATE_OUTER_DIST,
			"zone_score_inner": DEFAULT_SCORE_INNER,
			"zone_score_outer": DEFAULT_SCORE_OUTER,
			"zone_score_suburb": DEFAULT_SCORE_SUBURB,
		}

	static func parse_rules(raw_v: Variant) -> Dictionary:
		var out: Dictionary = default_rules()
		if not (raw_v is Dictionary):
			return out
		var raw: Dictionary = raw_v
		if raw.has("workshop_zone_policy"):
			out["workshop_zone_policy"] = String(raw["workshop_zone_policy"])
		if raw.has("road_build_free"):
			out["road_build_free"] = bool(raw["road_build_free"])
		if raw.has("demolish_enabled"):
			out["demolish_enabled"] = bool(raw["demolish_enabled"])
		for ik in [
			"max_block_span_cells", "max_suburb_industrial_span_cells",
			"ai_wall_auto_upgrade_fill_pct", "ai_wall_inner_min_population",
			"ai_wall_outer_min_population", "gate_outer_ring_distance",
			"zone_score_inner", "zone_score_outer", "zone_score_suburb",
		]:
			if raw.has(ik):
				out[ik] = int(raw[ik])
		return out

	static func in_rect(rect: Dictionary, gx: int, gy: int) -> bool:
		return gx >= int(rect["gx_min"]) and gx <= int(rect["gx_max"]) and gy >= int(rect["gy_min"]) and gy <= int(rect["gy_max"])

	static func zone_of_cell(tpl: Dictionary, gx: int, gy: int) -> String:
		if in_rect(tpl["zone_a_rect"] as Dictionary, gx, gy):
			return ZONE_A
		if in_rect(tpl["zone_b_rect"] as Dictionary, gx, gy):
			return ZONE_B
		return ZONE_C

	static func min_manhattan_pts(gx: int, gy: int, pts: Array) -> int:
		var best: int = 9999
		for p_v in pts:
			var p: Array = p_v
			var d: int = absi(gx - int(p[0])) + absi(gy - int(p[1]))
			if d < best:
				best = d
		return best

	static func min_manhattan_half_pts(cx2: int, cy2: int, pts: Array) -> int:
		var best: int = 9999
		for p_v in pts:
			var p: Array = p_v
			var d2: int = absi(cx2 - 2 * int(p[0])) + absi(cy2 - 2 * int(p[1]))
			if d2 < best:
				best = d2
		return best

	static func ward_origin_for_tpl(tpl: Dictionary, gx: int, gy: int) -> Vector2i:
		var px: int = int(tpl["ward_period_x"])
		var py: int = int(tpl["ward_period_y"])
		var ox: int = ((int(tpl["ward_phase_x"]) % px) + px) % px
		var oy: int = ((int(tpl["ward_phase_y"]) % py) + py) % py
		var dx: int = gx - ox
		var dy: int = gy - oy
		var fx: int = int(dx / px) if dx >= 0 else int((dx - px + 1) / px)
		var fy: int = int(dy / py) if dy >= 0 else int((dy - py + 1) / py)
		return Vector2i(fx * px + ox, fy * py + oy)

	static func location_score_for_cell(tpl: Dictionary, ws: int, gx: int, gy: int, r: Dictionary) -> int:
		var z: String = zone_of_cell(tpl, gx, gy)
		var gate_d: int = int(r.get("gate_outer_ring_distance", DEFAULT_GATE_OUTER_DIST))
		var s_in: int = int(r.get("zone_score_inner", DEFAULT_SCORE_INNER))
		var s_out: int = int(r.get("zone_score_outer", DEFAULT_SCORE_OUTER))
		var s_sub: int = int(r.get("zone_score_suburb", DEFAULT_SCORE_SUBURB))
		if ws <= WALL_STAGE_NONE:
			if z == ZONE_A and min_manhattan_pts(gx, gy, tpl["plaza_pts"] as Array) <= gate_d:
				return s_in
			if z == ZONE_A:
				return s_out
			return s_sub
		if ws == WALL_STAGE_INNER:
			if z == ZONE_A:
				return s_in
			if z == ZONE_B:
				var wo: Vector2i = ward_origin_for_tpl(tpl, gx, gy)
				var cx2: int = 2 * wo.x + int(tpl["ward_net_w"]) - 1
				var cy2: int = 2 * wo.y + int(tpl["ward_net_h"]) - 1
				if min_manhattan_half_pts(cx2, cy2, tpl["gate_pass_inner_pts"] as Array) <= 2 * gate_d:
					return s_out
			return s_sub
		if z == ZONE_A:
			return s_in
		if z == ZONE_B:
			return s_out
		return s_sub

	static func road_style_for_cell(tpl: Dictionary, ws: int, gx: int, gy: int) -> String:
		var z: String = zone_of_cell(tpl, gx, gy)
		if z == ZONE_A:
			return ROAD_BLUESTONE
		if ws >= WALL_STAGE_OUTER and z == ZONE_B:
			return ROAD_BLUESTONE
		var k: int = (gy << 16) | (gx & 0xFFFF)
		if (tpl["gate_pass_inner"] as Dictionary).has(k):
			return ROAD_BLUESTONE
		if ws >= WALL_STAGE_OUTER and (tpl["gate_pass_outer"] as Dictionary).has(k):
			return ROAD_BLUESTONE
		return ROAD_SUBURB

	static func is_workshop_allowed_in_zone(kind: String, good_id: String, zone: String, ws: int, policy: String, light_goods: Dictionary) -> bool:
		if kind != "workshop":
			return true
		if policy == POLICY_ALL_ZONES:
			return true
		if policy == POLICY_OUTSIDE_WALLS_ONLY:
			if ws >= WALL_STAGE_OUTER:
				return zone == ZONE_C
			return zone == ZONE_B or zone == ZONE_C
		if policy == POLICY_SPLIT_BY_INDUSTRY:
			if light_goods.has(good_id):
				return true
			if ws >= WALL_STAGE_OUTER:
				return zone == ZONE_C
			return zone == ZONE_B or zone == ZONE_C
		return false

	static func housing_asset_for_score(score: int, variant: int) -> String:
		var v: int = 1 if (variant % 2 == 1) else 2
		if score >= 100:
			return "City_Ming_Res_Inner_v%d_2x2" % v
		if score >= 60:
			return "City_Ming_Res_Outer_v%d_2x2" % v
		if variant % 3 == 0:
			return "City_Ming_Res_Suburb_Yard_v1_2x2"
		return "City_Ming_Res_Suburb_v%d_2x2" % v

	func _init(p_city_id: String, p_tpl: Dictionary, p_wall_stage: int = WALL_STAGE_NONE, p_rules: Dictionary = {}) -> void:
		city_id = p_city_id
		template = p_tpl
		wall_stage = p_wall_stage
		rules = parse_rules(p_rules) if not p_rules.is_empty() else default_rules()
		_seed_template_base()

	func _seed_template_base() -> void:
		_initial_road_cells.clear()
		for r_v in template.get("initial_roads", []):
			var r: Dictionary = r_v
			var gx: int = int(r["gx"])
			var gy: int = int(r["gy"])
			var k: int = (gy << 16) | (gx & 0xFFFF)
			_initial_road_cells[k] = true
			roads[k] = road_style_for_cell(template, wall_stage, gx, gy)
		for cb_v in template.get("civic_buildings", []):
			var cb: Dictionary = cb_v
			var b: Dictionary = {
				"building_id": String(cb["id"]),
				"kind": String(cb["kind"]),
				"sub_id": String(cb["sub_id"]),
				"gx": int(cb["gx"]),
				"gy": int(cb["gy"]),
				"w": int(cb["w"]),
				"h": int(cb["h"]),
				"owner_id": "city",
				"variant": 1,
				"zone": zone_of_cell(template, int(cb["gx"]), int(cb["gy"])),
				"location_score": location_score_for_cell(template, wall_stage, int(cb["gx"]), int(cb["gy"]), rules),
				"job_id": "",
				"good_id": "",
				"tier": 1,
				"asset_key": String(cb.get("asset_key", "")),
				"facing": FACING_SE if String(cb.get("facing", FACING_SW)).strip_edges().to_upper() == FACING_SE else FACING_SW,
				"target_kind": "",
				"target_sub_id": "",
			}
			_register_building(b)
		for pp_v in template.get("plaza_props", []):
			var pp: Dictionary = pp_v
			var pb: Dictionary = {
				"building_id": String(pp["id"]),
				"kind": String(pp["kind"]),
				"sub_id": String(pp["sub_id"]),
				"gx": int(pp["gx"]),
				"gy": int(pp["gy"]),
				"w": int(pp["w"]),
				"h": int(pp["h"]),
				"owner_id": "city",
				"variant": 1,
				"zone": ZONE_A,
				"location_score": int(rules["zone_score_inner"]),
				"job_id": "",
				"good_id": "",
				"tier": 1,
				"asset_key": String(pp.get("asset_key", "")),
				"facing": FACING_SE if String(pp.get("facing", FACING_SW)).strip_edges().to_upper() == FACING_SE else FACING_SW,
				"target_kind": "",
				"target_sub_id": "",
			}
			_register_building(pb)

	func _register_building(b: Dictionary) -> void:
		var bid: String = String(b["building_id"])
		buildings[bid] = b
		var gx: int = int(b["gx"])
		var gy: int = int(b["gy"])
		var bw: int = int(b["w"])
		var bh: int = int(b["h"])
		for dy in range(bh):
			for dx in range(bw):
				_occupied[((gy + dy) << 16) | ((gx + dx) & 0xFFFF)] = bid

	func _unregister_building(bid: String) -> Dictionary:
		if not buildings.has(bid):
			return {}
		var b: Dictionary = buildings[bid]
		buildings.erase(bid)
		var gx: int = int(b["gx"])
		var gy: int = int(b["gy"])
		var bw: int = int(b["w"])
		var bh: int = int(b["h"])
		for dy in range(bh):
			for dx in range(bw):
				var ck: int = ((gy + dy) << 16) | ((gx + dx) & 0xFFFF)
				if String(_occupied.get(ck, "")) == bid:
					_occupied.erase(ck)
		return b

	func get_building_by_id(building_id: String) -> Dictionary:
		if not buildings.has(building_id):
			return {}
		return buildings[building_id] as Dictionary

	func find_building_by_sub_id(sub_id: String) -> Dictionary:
		var bkeys: Array = buildings.keys()
		bkeys.sort()
		for bk_v in bkeys:
			var b: Dictionary = buildings[bk_v]
			if String(b.get("sub_id", "")) == sub_id:
				return b
		return {}

	func remove_building(building_id: String) -> Dictionary:
		var b: Dictionary = _unregister_building(building_id)
		if b.is_empty():
			return {}
		_prune_dead_end_road_stubs()
		var raw_facing: String = String(b.get("facing", FACING_SW)).strip_edges().to_upper()
		return {
			"building_id": String(b["building_id"]),
			"kind": String(b["kind"]),
			"sub_id": String(b.get("sub_id", "")),
			"gx": int(b["gx"]),
			"gy": int(b["gy"]),
			"w": int(b["w"]),
			"h": int(b["h"]),
			"facing": FACING_SE if raw_facing == FACING_SE else FACING_SW,
			"good_id": String(b.get("good_id", "")),
			"tier": int(b.get("tier", 1)),
			"variant": int(b.get("variant", 1)),
			"owner_id": String(b.get("owner_id", "city")),
		}

	func set_building_owner(building_id: String, new_owner_id: String) -> bool:
		if not buildings.has(building_id):
			return false
		var b: Dictionary = buildings[building_id]
		b["owner_id"] = new_owner_id
		buildings[building_id] = b
		return true

	func zone_ring_of_building(building_id: String, default_ring: String = "city_outer") -> String:
		if not buildings.has(building_id):
			return default_ring
		var b: Dictionary = buildings[building_id]
		var sc: int = int(b.get("location_score", 0))
		if sc >= int(rules.get("zone_score_inner", DEFAULT_SCORE_INNER)):
			return "inner_core"
		if sc >= int(rules.get("zone_score_outer", DEFAULT_SCORE_OUTER)):
			return "city_outer"
		return "suburb"

	func is_in_bounds(gx: int, gy: int) -> bool:
		return gx >= 0 and gx < int(template["cols"]) and gy >= 0 and gy < int(template["rows"])

	func is_cell_blocked_for_building(gx: int, gy: int) -> String:
		if not is_in_bounds(gx, gy):
			return "out_of_bounds"
		var ck: int = (gy << 16) | (gx & 0xFFFF)
		if (template["water_cells"] as Dictionary).has(ck):
			return "water"
		if (template["quay_cells"] as Dictionary).has(ck):
			return "quay"
		if (template["plaza_reserved"] as Dictionary).has(ck):
			return "plaza_reserved"
		if (template["wall_inner"] as Dictionary).has(ck) or (template["wall_outer"] as Dictionary).has(ck) or (template.get("gate_footprint_cells", {}) as Dictionary).has(ck):
			return "wall_corridor"
		if roads.has(ck):
			return "road"
		if _occupied.has(ck):
			return "occupied"
		return ""

	func is_cell_walkable_for_road(gx: int, gy: int) -> bool:
		if not is_in_bounds(gx, gy):
			return false
		var ck: int = (gy << 16) | (gx & 0xFFFF)
		if (template["water_cells"] as Dictionary).has(ck) or (template["quay_cells"] as Dictionary).has(ck):
			return false
		if (template["plaza_reserved"] as Dictionary).has(ck):
			return false
		if _occupied.has(ck):
			return false
		if (template.get("gate_wing_cells", {}) as Dictionary).has(ck):
			return false
		if (template["wall_inner"] as Dictionary).has(ck) or (template["wall_outer"] as Dictionary).has(ck):
			return (template["gate_pass_inner"] as Dictionary).has(ck) or (template["gate_pass_outer"] as Dictionary).has(ck)
		return true

	func _target_set() -> Dictionary:
		var t: Dictionary = {}
		for rk in roads:
			t[rk] = true
		for pk in (template["plaza_reserved"] as Dictionary):
			t[pk] = true
		return t

	func _h_cost(x: int, y: int, target_keys: Array) -> int:
		var best: int = 9999
		for tk_v in target_keys:
			var tk: int = int(tk_v)
			var tx: int = tk & 0xFFFF
			var ty: int = tk >> 16
			var d: int = absi(x - tx) + absi(y - ty)
			if d < best:
				best = d
				if best <= 1:
					break
		return best

	func wall_ring_cells(stage: int) -> Array:
		if stage == WALL_STAGE_INNER:
			return template.get("wall_ring_inner_ordered", []) as Array
		if stage == WALL_STAGE_OUTER:
			return template.get("wall_ring_outer_ordered", []) as Array
		return []

	func wall_ring_index_of(stage: int, gx: int, gy: int) -> int:
		var ck: int = (gy << 16) | (gx & 0xFFFF)
		if stage == WALL_STAGE_INNER:
			var idx_in: Dictionary = template.get("wall_ring_inner_index", {}) as Dictionary
			return int(idx_in.get(ck, -1))
		if stage == WALL_STAGE_OUTER:
			var idx_out: Dictionary = template.get("wall_ring_outer_index", {}) as Dictionary
			return int(idx_out.get(ck, -1))
		return -1

	static func door_adjacent_cells(gx: int, gy: int, w: int, h: int, facing: String) -> Array:
		var f: String = FACING_SE if facing.strip_edges().to_upper() == FACING_SE else FACING_SW
		var out: Array = []
		if f == FACING_SE:
			for dy in range(h):
				out.append([gx + w, gy + dy])
		else:
			for dx in range(w):
				out.append([gx + dx, gy + h])
		return out

	func _is_cell_in_intact_vacant_2x2_lot(gx: int, gy: int, footprint: Dictionary) -> bool:
		if not is_in_bounds(gx, gy):
			return false
		var wo: Vector2i = _ward_origin_of(gx, gy)
		var lx: int = gx - wo.x
		var ly: int = gy - wo.y
		var nw: int = int(template["ward_net_w"])
		var nh: int = int(template["ward_net_h"])
		if lx < 0 or ly < 0 or lx >= nw or ly >= nh:
			return false
		var sx: int = wo.x + int(lx / 2) * 2
		var sy: int = wo.y + int(ly / 2) * 2
		var cols: int = int(template["cols"])
		var rows: int = int(template["rows"])
		if sx < 0 or sy < 0 or sx + 1 >= cols or sy + 1 >= rows:
			return false
		for dy in range(2):
			for dx in range(2):
				var cx: int = sx + dx
				var cy: int = sy + dy
				var ck: int = (cy << 16) | (cx & 0xFFFF)
				if footprint.has(ck):
					return false
				if not is_cell_blocked_for_building(cx, cy).is_empty():
					return false
		return true

	func _protected_buildable_2x2_cells(footprint: Dictionary) -> Dictionary:
		var px: int = int(template["ward_period_x"])
		var py: int = int(template["ward_period_y"])
		var ox: int = int(template["ward_phase_x"]) % px
		var oy: int = int(template["ward_phase_y"]) % py
		var cols: int = int(template["cols"])
		var rows: int = int(template["rows"])
		var lot_cols: int = int(int(template["ward_net_w"]) / 2)
		var lot_rows: int = int(int(template["ward_net_h"]) / 2)
		var protected: Dictionary = {}
		var wy: int = oy - py
		while wy < rows - 1:
			var wx: int = ox - px
			while wx < cols - 1:
				for row_i in range(lot_rows):
					for col_i in range(lot_cols):
						var sx: int = wx + col_i * 2
						var sy: int = wy + row_i * 2
						if sx < 0 or sy < 0 or sx + 1 >= cols or sy + 1 >= rows:
							continue
						var k0: int = (sy << 16) | (sx & 0xFFFF)
						var k1: int = (sy << 16) | ((sx + 1) & 0xFFFF)
						var k2: int = ((sy + 1) << 16) | (sx & 0xFFFF)
						var k3: int = ((sy + 1) << 16) | ((sx + 1) & 0xFFFF)
						if footprint.has(k0) or footprint.has(k1) or footprint.has(k2) or footprint.has(k3):
							continue
						if (
							not is_cell_blocked_for_building(sx, sy).is_empty()
							or not is_cell_blocked_for_building(sx + 1, sy).is_empty()
							or not is_cell_blocked_for_building(sx, sy + 1).is_empty()
							or not is_cell_blocked_for_building(sx + 1, sy + 1).is_empty()
						):
							continue
						protected[k0] = true
						protected[k1] = true
						protected[k2] = true
						protected[k3] = true
				wx += px
			wy += py
		return protected

	func choose_auto_facing(gx: int, gy: int, w: int = 2, h: int = 2) -> String:
		var targets: Dictionary = _target_set()
		var sw_cells: Array = door_adjacent_cells(gx, gy, w, h, FACING_SW)
		var se_cells: Array = door_adjacent_cells(gx, gy, w, h, FACING_SE)
		var sw_adj: int = 0
		for c_v in sw_cells:
			var c: Array = c_v
			if targets.has((int(c[1]) << 16) | (int(c[0]) & 0xFFFF)):
				sw_adj += 1
		var se_adj: int = 0
		for c_v in se_cells:
			var c: Array = c_v
			if targets.has((int(c[1]) << 16) | (int(c[0]) & 0xFFFF)):
				se_adj += 1
		if sw_adj > se_adj:
			return FACING_SW
		if se_adj > sw_adj:
			return FACING_SE
		if sw_adj == 0 and se_adj == 0:
			var footprint: Dictionary = {}
			for dy in range(h):
				for dx in range(w):
					footprint[((gy + dy) << 16) | ((gx + dx) & 0xFFFF)] = true
			var sw_prot: int = 0
			var se_prot: int = 0
			for c_v in sw_cells:
				var c: Array = c_v
				if _is_cell_in_intact_vacant_2x2_lot(int(c[0]), int(c[1]), footprint):
					sw_prot += 1
			for c_v in se_cells:
				var c: Array = c_v
				if _is_cell_in_intact_vacant_2x2_lot(int(c[0]), int(c[1]), footprint):
					se_prot += 1
			if sw_prot < se_prot:
				return FACING_SW
			if se_prot < sw_prot:
				return FACING_SE
			var sw_walk: int = 0
			var se_walk: int = 0
			for c_v in sw_cells:
				var c: Array = c_v
				if is_cell_walkable_for_road(int(c[0]), int(c[1])):
					sw_walk += 1
			for c_v in se_cells:
				var c: Array = c_v
				if is_cell_walkable_for_road(int(c[0]), int(c[1])):
					se_walk += 1
			if sw_walk > se_walk:
				return FACING_SW
			if se_walk > sw_walk:
				return FACING_SE
		return FACING_SW if ((gx + gy) % 2 == 0) else FACING_SE

	func _is_road_or_plaza(gx: int, gy: int, extra_roads: Dictionary = {}) -> bool:
		var ck: int = (gy << 16) | (gx & 0xFFFF)
		if roads.has(ck) or (template["plaza_reserved"] as Dictionary).has(ck):
			return true
		if not extra_roads.is_empty() and extra_roads.has(ck):
			return true
		return false

	func _would_create_parallel_road(gx: int, gy: int, axis: String = "", extra_roads: Dictionary = {}) -> bool:
		# 1. Prevent completing any 2x2 block of (roads | plaza_reserved)
		for ox in [-1, 0]:
			for oy in [-1, 0]:
				var bx: int = gx + int(ox)
				var by: int = gy + int(oy)
				var filled: bool = true
				for dy in [0, 1]:
					for dx in [0, 1]:
						var cx: int = bx + int(dx)
						var cy: int = by + int(dy)
						if cx == gx and cy == gy:
							continue
						if not _is_road_or_plaza(cx, cy, extra_roads):
							filled = false
							break
					if not filled:
						break
				if filled:
					return true
		# 2. Prevent laying a parallel adjacent road cell next to an existing same-axis road/plaza edge
		if axis == "h":
			for ny_v in [gy - 1, gy + 1]:
				var ny: int = int(ny_v)
				if _is_road_or_plaza(gx, ny, extra_roads) and (_is_road_or_plaza(gx - 1, ny, extra_roads) or _is_road_or_plaza(gx + 1, ny, extra_roads)):
					return true
		elif axis == "v":
			for nx_v in [gx - 1, gx + 1]:
				var nx: int = int(nx_v)
				if _is_road_or_plaza(nx, gy, extra_roads) and (_is_road_or_plaza(nx, gy - 1, extra_roads) or _is_road_or_plaza(nx, gy + 1, extra_roads)):
					return true
		return false

	func _prune_dead_end_road_stubs() -> int:
		var gp_in: Dictionary = template["gate_pass_inner"] as Dictionary
		var gp_out: Dictionary = template["gate_pass_outer"] as Dictionary
		var plaza_d: Dictionary = template["plaza_reserved"] as Dictionary
		var gate_cells: Dictionary = {}
		for k_in in gp_in:
			gate_cells[int(k_in)] = true
		for k_out in gp_out:
			gate_cells[int(k_out)] = true
		for gs_list_v in [template["gate_slots_inner"], template["gate_slots_outer"]]:
			var gs_list: Array = gs_list_v
			for gs_v in gs_list:
				var gs: Dictionary = gs_v
				var gx0: int = int(gs["gx"])
				var gy0: int = int(gs["gy"])
				var gw: int = int(gs["w"])
				var gh: int = int(gs["h"])
				for dy in range(gh):
					for dx in range(gw):
						gate_cells[((gy0 + dy) << 16) | ((gx0 + dx) & 0xFFFF)] = true
		var removed: int = 0
		var changed: bool = true
		while changed:
			changed = false
			var to_remove: Array = []
			var rkeys: Array = roads.keys()
			rkeys.sort()
			for rk_v in rkeys:
				var rk: int = int(rk_v)
				if _initial_road_cells.has(rk) or gp_in.has(rk) or gp_out.has(rk):
					continue
				var rx: int = rk & 0xFFFF
				var ry: int = rk >> 16
				var road_deg: int = 0
				var touches_bldg_or_gate: bool = false
				for dir_v in [[-1, 0], [1, 0], [0, -1], [0, 1]]:
					var d: Array = dir_v
					var nx: int = rx + int(d[0])
					var ny: int = ry + int(d[1])
					var nk: int = (ny << 16) | (nx & 0xFFFF)
					if roads.has(nk) or plaza_d.has(nk):
						road_deg += 1
					if _occupied.has(nk) or gate_cells.has(nk):
						touches_bldg_or_gate = true
				if road_deg <= 1 and not touches_bldg_or_gate:
					to_remove.append(rk)
			for rem_k_v in to_remove:
				roads.erase(int(rem_k_v))
				removed += 1
				changed = true
		return removed

	func _run_astar_from_starts(
			starts: Array,
			footprint: Dictionary,
			targets: Dictionary,
			target_keys: Array,
			protected_cells: Dictionary = {},
			avoid_parallel: bool = true) -> Array:
		if starts.is_empty():
			return []
		var open_arr: Array = []
		var g_score: Dictionary = {}
		var parent: Dictionary = {}
		for sk_v in starts:
			var sk: int = int(sk_v)
			var sx: int = sk & 0xFFFF
			var sy: int = sk >> 16
			if avoid_parallel and _would_create_parallel_road(sx, sy):
				continue
			var step_cost: int = ROAD_STEP_BASE_COST + (PROTECTED_LOT_ROAD_STEP_PENALTY if protected_cells.has(sk) else 0)
			var hv: int = _h_cost(sx, sy, target_keys)
			g_score[sk] = step_cost
			parent[sk] = -1
			open_arr.append([step_cost + hv, step_cost, sy, sx])

		var found_end: int = -1
		var steps: int = 0
		while not open_arr.is_empty() and steps < ASTAR_MAX_STEPS:
			steps += 1
			var best_idx: int = 0
			var best_item: Array = open_arr[0]
			for i in range(1, open_arr.size()):
				var cur_item: Array = open_arr[i]
				if _cmp_astar(cur_item, best_item):
					best_item = cur_item
					best_idx = i
			open_arr.remove_at(best_idx)
			var g: int = int(best_item[1])
			var cy: int = int(best_item[2])
			var cx: int = int(best_item[3])
			var ck: int = (cy << 16) | (cx & 0xFFFF)
			if g > int(g_score.get(ck, LARGE_INT)):
				continue
			for dir_v in [[-1, 0], [1, 0], [0, -1], [0, 1]]:
				var d: Array = dir_v
				var tx: int = cx + int(d[0])
				var ty: int = cy + int(d[1])
				if targets.has((ty << 16) | (tx & 0xFFFF)):
					found_end = ck
					break
			if found_end >= 0:
				break
			for dir_v in [[0, -1], [-1, 0], [1, 0], [0, 1]]:
				var d: Array = dir_v
				var nx: int = cx + int(d[0])
				var ny: int = cy + int(d[1])
				var nk: int = (ny << 16) | (nx & 0xFFFF)
				if footprint.has(nk) or not is_cell_walkable_for_road(nx, ny):
					continue
				if avoid_parallel:
					var step_axis: String = "h" if nx != cx else "v"
					if _would_create_parallel_road(nx, ny, step_axis):
						continue
				var step_cost: int = ROAD_STEP_BASE_COST + (PROTECTED_LOT_ROAD_STEP_PENALTY if protected_cells.has(nk) else 0)
				var ng: int = g + step_cost
				if ng < int(g_score.get(nk, LARGE_INT)):
					g_score[nk] = ng
					parent[nk] = ck
					var hv: int = _h_cost(nx, ny, target_keys)
					open_arr.append([ng + hv, ng, ny, nx])

		if found_end < 0:
			return []
		var path_keys: Array = []
		var cur_k: int = found_end
		while cur_k >= 0:
			path_keys.append(cur_k)
			cur_k = int(parent.get(cur_k, -1))
		path_keys.reverse()
		var out: Array = []
		for pk_v in path_keys:
			var pk: int = int(pk_v)
			var px: int = pk & 0xFFFF
			var py: int = pk >> 16
			out.append({
				"gx": px,
				"gy": py,
				"style": road_style_for_cell(template, wall_stage, px, py),
			})
		return out

	func _plan_auto_road_cells(
			gx: int,
			gy: int,
			w: int,
			h: int,
			facing: String = FACING_SW,
			prefer_unprotected_front: bool = false) -> Array:
		var targets: Dictionary = _target_set()
		if targets.is_empty():
			return []
		var footprint: Dictionary = {}
		for dy in range(h):
			for dx in range(w):
				footprint[((gy + dy) << 16) | ((gx + dx) & 0xFFFF)] = true

		var fp_keys: Array = footprint.keys()
		fp_keys.sort()
		for fk_v in fp_keys:
			var fk: int = int(fk_v)
			var fx: int = fk & 0xFFFF
			var fy: int = fk >> 16
			for dir_v in [[-1, 0], [1, 0], [0, -1], [0, 1]]:
				var d: Array = dir_v
				var nx: int = fx + int(d[0])
				var ny: int = fy + int(d[1])
				var nk: int = (ny << 16) | (nx & 0xFFFF)
				if not footprint.has(nk) and targets.has(nk):
					return []

		var protected_cells: Dictionary = _protected_buildable_2x2_cells(footprint)

		var seen_front: Dictionary = {}
		var front_starts: Array = []
		for dc_v in door_adjacent_cells(gx, gy, w, h, facing):
			var dc: Array = dc_v
			var dx_i: int = int(dc[0])
			var dy_i: int = int(dc[1])
			var dk: int = (dy_i << 16) | (dx_i & 0xFFFF)
			if not footprint.has(dk) and not seen_front.has(dk) and is_cell_walkable_for_road(dx_i, dy_i):
				seen_front[dk] = true
				front_starts.append(dk)
		front_starts.sort()

		var seen_flank: Dictionary = {}
		var flank_starts: Array = []
		for fk_v in fp_keys:
			var fk: int = int(fk_v)
			var fx: int = fk & 0xFFFF
			var fy: int = fk >> 16
			for dir_v in [[-1, 0], [1, 0], [0, -1], [0, 1]]:
				var d: Array = dir_v
				var nx: int = fx + int(d[0])
				var ny: int = fy + int(d[1])
				var nk: int = (ny << 16) | (nx & 0xFFFF)
				if footprint.has(nk) or seen_front.has(nk) or seen_flank.has(nk):
					continue
				if is_cell_walkable_for_road(nx, ny):
					seen_flank[nk] = true
					flank_starts.append(nk)
		flank_starts.sort()

		var target_keys: Array = targets.keys()
		target_keys.sort()

		for avoid_parallel in [true, false]:
			# When facing is auto-selected, avoid punching the road into an intact vacant 2×2 lot
			# if an unprotected corridor front or flank start is reachable.
			if prefer_unprotected_front:
				var front_open: Array = []
				for fk_o in front_starts:
					if not protected_cells.has(int(fk_o)):
						front_open.append(fk_o)
				if not front_open.is_empty():
					var open_door_path: Array = _run_astar_from_starts(front_open, footprint, targets, target_keys, protected_cells, bool(avoid_parallel))
					if not open_door_path.is_empty():
						return open_door_path
				var flank_open: Array = []
				for flk_o in flank_starts:
					if not protected_cells.has(int(flk_o)):
						flank_open.append(flk_o)
				if not flank_open.is_empty():
					var open_flank_path: Array = _run_astar_from_starts(flank_open, footprint, targets, target_keys, protected_cells, bool(avoid_parallel))
					if not open_flank_path.is_empty():
						return open_flank_path

			# Phase A: prefer connecting road to the building's front door edge
			if not front_starts.is_empty():
				var door_path: Array = _run_astar_from_starts(front_starts, footprint, targets, target_keys, protected_cells, bool(avoid_parallel))
				if not door_path.is_empty():
					return door_path

			# Phase B: fallback to any open flank edge (guarantees reachability under 田-shaped occlusion)
			if not flank_starts.is_empty():
				var flank_path: Array = _run_astar_from_starts(flank_starts, footprint, targets, target_keys, protected_cells, bool(avoid_parallel))
				if not flank_path.is_empty():
					return flank_path
		return []

	static func _cmp_astar(a: Array, b: Array) -> bool:
		if int(a[0]) != int(b[0]):
			return int(a[0]) < int(b[0])
		if int(a[1]) != int(b[1]):
			return int(a[1]) < int(b[1])
		if int(a[2]) != int(b[2]):
			return int(a[2]) < int(b[2])
		return int(a[3]) < int(b[3])

	func plan_building_placement(
			kind: String,
			_sub_id: String,
			gx: int,
			gy: int,
			w: int = 2,
			h: int = 2,
			good_id: String = "",
			policy_override: String = "",
			facing: String = "") -> Dictionary:
		var policy: String = policy_override if not policy_override.is_empty() else String(rules["workshop_zone_policy"])
		var z: String = zone_of_cell(template, gx, gy)
		var lscore: int = location_score_for_cell(template, wall_stage, gx, gy, rules)
		var explicit_facing: bool = not facing.is_empty()
		var eff_facing: String = (FACING_SE if facing.strip_edges().to_upper() == FACING_SE else FACING_SW) if explicit_facing else choose_auto_facing(gx, gy, w, h)
		var light_goods: Dictionary = template["light_industry_goods"]
		for dy in range(h):
			for dx in range(w):
				var reason: String = is_cell_blocked_for_building(gx + dx, gy + dy)
				if not reason.is_empty():
					return {
						"ok": false, "error": reason, "gx": gx, "gy": gy, "w": w, "h": h,
						"zone": z, "location_score": lscore, "auto_road_cells": [],
						"cash_cost": 0, "material_cost": {}, "facing": eff_facing,
					}
				var cz: String = zone_of_cell(template, gx + dx, gy + dy)
				if not is_workshop_allowed_in_zone(kind, good_id, cz, wall_stage, policy, light_goods):
					return {
						"ok": false, "error": "workshop_zone_policy_denied", "gx": gx, "gy": gy, "w": w, "h": h,
						"zone": cz, "location_score": lscore, "auto_road_cells": [],
						"cash_cost": 0, "material_cost": {}, "facing": eff_facing,
					}
		var auto_roads: Array = _plan_auto_road_cells(gx, gy, w, h, eff_facing, not explicit_facing)
		return {
			"ok": true, "error": "", "gx": gx, "gy": gy, "w": w, "h": h,
			"zone": z, "location_score": lscore, "auto_road_cells": auto_roads,
			"cash_cost": 0, "material_cost": {}, "facing": eff_facing,
		}

	func _is_non_civic_bldg_cell(gx: int, gy: int) -> bool:
		var ck: int = (gy << 16) | (gx & 0xFFFF)
		if not _occupied.has(ck):
			return false
		var b: Dictionary = buildings.get(String(_occupied[ck]), {})
		if b.is_empty():
			return false
		var k: String = String(b["kind"])
		return k != "prop" and k != "foliage" and k != "dock" and k != "shipyard" and k != "yamen" and k != "market" and k != "broker" and k != "tavern"

	func _violates_contiguous_span(gx: int, gy: int, w: int, h: int, kind: String, zone: String) -> bool:
		var max_span: int = int(rules["max_suburb_industrial_span_cells"]) if (kind == "workshop" and zone == ZONE_C) else int(rules["max_block_span_cells"])
		var cols: int = int(template["cols"])
		var rows: int = int(template["rows"])
		for ry in range(gy, gy + h):
			var lo: int = gx
			while lo - 1 >= 0 and _is_non_civic_bldg_cell(lo - 1, ry):
				lo -= 1
			var hi: int = gx + w - 1
			while hi + 1 < cols and _is_non_civic_bldg_cell(hi + 1, ry):
				hi += 1
			if (hi - lo + 1) > max_span:
				return true
		for rx in range(gx, gx + w):
			var lo: int = gy
			while lo - 1 >= 0 and _is_non_civic_bldg_cell(rx, lo - 1):
				lo -= 1
			var hi: int = gy + h - 1
			while hi + 1 < rows and _is_non_civic_bldg_cell(rx, hi + 1):
				hi += 1
			if (hi - lo + 1) > max_span:
				return true
		return false

	func _ward_origin_of(gx: int, gy: int) -> Vector2i:
		return ward_origin_for_tpl(template, gx, gy)

	func _ward_building_count(wx: int, wy: int) -> int:
		var nw: int = int(template["ward_net_w"])
		var nh: int = int(template["ward_net_h"])
		var seen: Dictionary = {}
		for dy in range(nh):
			for dx in range(nw):
				var ck: int = ((wy + dy) << 16) | ((wx + dx) & 0xFFFF)
				if _occupied.has(ck):
					var bid: String = String(_occupied[ck])
					var b: Dictionary = buildings.get(bid, {})
					if not b.is_empty():
						var k: String = String(b["kind"])
						if k != "prop" and k != "foliage":
							seen[bid] = true
		return seen.size()

	func _ensure_ward_perimeter_roads(wx: int, wy: int) -> void:
		var nw: int = int(template["ward_net_w"])
		var nh: int = int(template["ward_net_h"])
		for dx in range(0, nw):
			for cy_v in [wy - 1, wy + nh]:
				var cx: int = wx + dx
				var cy: int = int(cy_v)
				var ck: int = (cy << 16) | (cx & 0xFFFF)
				if not roads.has(ck) and is_cell_walkable_for_road(cx, cy) and not _would_create_parallel_road(cx, cy, "h"):
					roads[ck] = road_style_for_cell(template, wall_stage, cx, cy)
		for dy in range(0, nh):
			for cx_v in [wx - 1, wx + nw]:
				var cx: int = int(cx_v)
				var cy: int = wy + dy
				var ck: int = (cy << 16) | (cx & 0xFFFF)
				if not roads.has(ck) and is_cell_walkable_for_road(cx, cy) and not _would_create_parallel_road(cx, cy, "v"):
					roads[ck] = road_style_for_cell(template, wall_stage, cx, cy)
		for corner_v in [[wx - 1, wy - 1], [wx + nw, wy - 1], [wx - 1, wy + nh], [wx + nw, wy + nh]]:
			var cc: Array = corner_v
			var cx_c: int = int(cc[0])
			var cy_c: int = int(cc[1])
			var ck_c: int = (cy_c << 16) | (cx_c & 0xFFFF)
			if not roads.has(ck_c) and is_cell_walkable_for_road(cx_c, cy_c) and not _would_create_parallel_road(cx_c, cy_c, ""):
				roads[ck_c] = road_style_for_cell(template, wall_stage, cx_c, cy_c)

	func _maybe_seed_ward_prop(wx: int, wy: int) -> void:
		if _ward_building_count(wx, wy) < 5:
			return
		var nw: int = int(template["ward_net_w"])
		var nh: int = int(template["ward_net_h"])
		for b_v in buildings.values():
			var b: Dictionary = b_v
			var k: String = String(b["kind"])
			if (k == "prop" or k == "foliage") and int(b["gx"]) >= wx - 1 and int(b["gx"]) <= wx + nw and int(b["gy"]) >= wy - 1 and int(b["gy"]) <= wy + nh:
				return
		var corners: Array = [
			[wx - 1, wy - 1],
			[wx + nw, wy + nh],
			[wx + nw, wy - 1],
			[wx - 1, wy + nh],
		]
		for c_v in corners:
			var c: Array = c_v
			var cx: int = int(c[0])
			var cy: int = int(c[1])
			if is_cell_blocked_for_building(cx, cy).is_empty():
				var pkind: String = "prop" if (_prop_seq % 3 == 1) else "foliage"
				var psub: String = "well" if pkind == "prop" else ("pine" if _prop_seq % 2 == 0 else "willow")
				var akey: String = "City_Ming_Infra_Props_Well_1x1" if psub == "well" else ("City_Ming_Infra_Foliage_Pine_1x1" if psub == "pine" else "City_Ming_Infra_Foliage_WillowBamboo_1x1")
				var pb: Dictionary = {
					"building_id": "auto_prop_%04d" % _prop_seq,
					"kind": pkind,
					"sub_id": psub,
					"gx": cx,
					"gy": cy,
					"w": 1,
					"h": 1,
					"owner_id": "city",
					"variant": 1,
					"zone": zone_of_cell(template, cx, cy),
					"location_score": location_score_for_cell(template, wall_stage, cx, cy, rules),
					"job_id": "",
					"good_id": "",
					"tier": 1,
					"asset_key": akey,
					"facing": FACING_SW,
					"target_kind": "",
					"target_sub_id": "",
				}
				_prop_seq += 1
				_register_building(pb)
				return

	static func _cmp_tuple6(a: Array, b: Array) -> bool:
		for i in range(6):
			if int(a[i]) != int(b[i]):
				return int(a[i]) < int(b[i])
		return false

	static func _housing_target_match_rank(target_score: int, cell_score: int) -> int:
		if target_score <= 0:
			return 0
		if target_score >= 100:
			return 0 if cell_score >= 100 else 1
		if target_score >= 60:
			return 0 if (cell_score >= 60 and cell_score < 100) else 1
		return 0 if (cell_score > 0 and cell_score < 60) else 1

	var _lscore_cache: Dictionary = {}

	func _cached_lscore(gx: int, gy: int) -> int:
		var ck: int = (wall_stage << 24) | (gy << 12) | (gx & 0xFFF)
		if _lscore_cache.has(ck):
			return int(_lscore_cache[ck])
		var sc: int = location_score_for_cell(template, wall_stage, gx, gy, rules)
		_lscore_cache[ck] = sc
		return sc

	func choose_ward_placement(
			kind: String,
			sub_id: String = "",
			good_id: String = "",
			w: int = 2,
			h: int = 2,
			preferred_zone: String = "",
			policy_override: String = "",
			target_location_score: int = 0) -> Dictionary:
		var policy: String = policy_override if not policy_override.is_empty() else String(rules["workshop_zone_policy"])
		var light_goods: Dictionary = template["light_industry_goods"]
		var water_d: Dictionary = template["water_cells"]
		var quay_d: Dictionary = template["quay_cells"]
		var plaza_d: Dictionary = template["plaza_reserved"]
		var wi_d: Dictionary = template["wall_inner"]
		var wo_d: Dictionary = template["wall_outer"]
		var gf_d: Dictionary = template.get("gate_footprint_cells", {})
		var plaza_cx: int = int(template["plaza_cx"])
		var plaza_cy: int = int(template["plaza_cy"])
		var px: int = int(template["ward_period_x"])
		var py: int = int(template["ward_period_y"])
		var ox: int = int(template["ward_phase_x"]) % px
		var oy: int = int(template["ward_phase_y"]) % py
		var cols: int = int(template["cols"])
		var rows: int = int(template["rows"])
		var is_housing: bool = (kind == "housing")
		var is_warehouse: bool = (kind == "warehouse")
		var is_workshop: bool = (kind == "workshop")
		var d_gx: int = int(template.get("dock_gx", plaza_cx))
		var d_gy: int = int(template.get("dock_gy", plaza_cy))
		var wf_sw: bool = String(template.get("waterfront_side", "SW")) == "SW"
		var wh_tx: int = d_gx - 3 if wf_sw else d_gx - 1
		var wh_ty: int = d_gy - 1 if wf_sw else d_gy - 3

		var has_best: bool = false
		var best_key: Array = []
		var best_gx: int = -1
		var best_gy: int = -1

		var wy: int = oy
		while wy <= rows - h:
			var wx: int = ox
			while wx <= cols - w:
				var wcnt: int = _ward_building_count(wx, wy)
				if wcnt >= 6 and w == 2 and h == 2:
					wx += px
					continue
				for row_i in range(3):
					for col_i in range(2):
						var gx: int = wx + col_i * 2
						var gy: int = wy + row_i * 2
						var z: String = zone_of_cell(template, gx, gy)
						if is_workshop and not is_workshop_allowed_in_zone(kind, good_id, z, wall_stage, policy, light_goods):
							continue
						var blocked: bool = false
						for dy in range(h):
							var cy: int = gy + dy
							if cy < 0 or cy >= rows:
								blocked = true
								break
							for dx in range(w):
								var cx: int = gx + dx
								if cx < 0 or cx >= cols:
									blocked = true
									break
								var ck: int = (cy << 16) | (cx & 0xFFFF)
								if _occupied.has(ck) or roads.has(ck) or water_d.has(ck) or quay_d.has(ck) or plaza_d.has(ck) or wi_d.has(ck) or wo_d.has(ck) or gf_d.has(ck):
									blocked = true
									break
							if blocked:
								break
						if blocked:
							continue
						if _violates_contiguous_span(gx, gy, w, h, kind, z):
							continue
						var dist: int = absi(gx - plaza_cx) + absi(gy - plaza_cy)
						var skey: Array
						if is_warehouse:
							dist = absi(gx - wh_tx) + absi(gy - wh_ty)
							var pr: int = 0 if z == ZONE_A else (1 if z == ZONE_B else 2)
							var part: int = 0 if (wcnt > 0 and wcnt < 6) else 1
							skey = [pr, part, dist, gy, gx, 0]
						elif is_workshop:
							var pr: int = 0 if ((not preferred_zone.is_empty() and z == preferred_zone) or z == ZONE_B) else (1 if z == ZONE_C else 2)
							var part: int = 0 if (wcnt > 0 and wcnt < 6) else 1
							skey = [pr, part, dist, gy, gx, 0]
						else:
							var lscore: int = _cached_lscore(gx, gy)
							var pr: int = 0 if (preferred_zone.is_empty() or z == preferred_zone) else 1
							var mr: int = _housing_target_match_rank(target_location_score, lscore)
							var part: int = 0 if (wcnt > 0 and wcnt < 6) else 1
							skey = [pr * 2 + mr, -lscore, part, dist, gy, gx]
						if not has_best or _cmp_tuple6(skey, best_key):
							has_best = true
							best_key = skey
							best_gx = gx
							best_gy = gy
				wx += px
			wy += py

		if has_best:
			return plan_building_placement(kind, sub_id, best_gx, best_gy, w, h, good_id, policy_override)

		# Pass 2 fallback over any legal non-snake cell
		for gy in range(rows - h + 1):
			for gx in range(cols - w + 1):
				var z: String = zone_of_cell(template, gx, gy)
				if not is_workshop_allowed_in_zone(kind, good_id, z, wall_stage, policy, light_goods):
					continue
				if _violates_contiguous_span(gx, gy, w, h, kind, z):
					continue
				var blocked: bool = false
				for dy in range(h):
					for dx in range(w):
						if not is_cell_blocked_for_building(gx + dx, gy + dy).is_empty():
							blocked = true
							break
					if blocked:
						break
				if blocked:
					continue
				var lscore: int = location_score_for_cell(template, wall_stage, gx, gy, rules)
				var dist: int = absi(gx - plaza_cx) + absi(gy - plaza_cy)
				var mr: int = _housing_target_match_rank(target_location_score, lscore) if kind == "housing" else 0
				var skey: Array = [mr, -lscore if kind == "housing" else 0, dist, gy, gx, 0]
				if not has_best or _cmp_tuple6(skey, best_key):
					has_best = true
					best_key = skey
					best_gx = gx
					best_gy = gy
		if not has_best:
			return {"ok": false, "error": "no_available_slot"}
		return plan_building_placement(kind, sub_id, best_gx, best_gy, w, h, good_id, policy_override)

	func place_building(
			building_id: String,
			kind: String,
			sub_id: String = "",
			owner_id: String = "city",
			good_id: String = "",
			tier: int = 1,
			variant: int = 1,
			gx: int = -1,
			gy: int = -1,
			w: int = 2,
			h: int = 2,
			preferred_zone: String = "",
			facing: String = "",
			target_location_score: int = 0) -> Dictionary:
		if buildings.has(building_id):
			return buildings[building_id]
		var plan: Dictionary = choose_ward_placement(kind, sub_id, good_id, w, h, preferred_zone, "", target_location_score) if (gx < 0 or gy < 0) else plan_building_placement(kind, sub_id, gx, gy, w, h, good_id, "", facing)
		if not bool(plan.get("ok", false)):
			return {}
		for rc_v in plan.get("auto_road_cells", []):
			var rc: Dictionary = rc_v
			roads[(int(rc["gy"]) << 16) | (int(rc["gx"]) & 0xFFFF)] = String(rc["style"])
		var akey: String = ""
		if kind == "housing":
			akey = housing_asset_for_score(int(plan["location_score"]), variant)
		elif kind == "workshop":
			akey = String((template["workshop_asset_by_good"] as Dictionary).get(good_id, ""))
		elif kind == "warehouse":
			akey = "City_Ming_Core_Warehouse_2x2"
		elif kind == "construction":
			akey = "City_Ming_Core_Construct_Large_3x3" if (w >= 3 or h >= 3) else "City_Ming_Core_Construct_Small_2x2"
		var eff_facing: String = (FACING_SE if facing.strip_edges().to_upper() == FACING_SE else FACING_SW) if not facing.is_empty() else String(plan.get("facing", FACING_SW))
		var b: Dictionary = {
			"building_id": building_id,
			"kind": kind,
			"sub_id": sub_id,
			"gx": int(plan["gx"]),
			"gy": int(plan["gy"]),
			"w": int(plan["w"]),
			"h": int(plan["h"]),
			"owner_id": owner_id,
			"variant": variant,
			"zone": String(plan["zone"]),
			"location_score": int(plan["location_score"]),
			"job_id": "",
			"good_id": good_id,
			"tier": tier,
			"asset_key": akey,
			"facing": eff_facing,
			"target_kind": "",
			"target_sub_id": "",
		}
		_register_building(b)
		var wo: Vector2i = _ward_origin_of(int(b["gx"]), int(b["gy"]))
		if _ward_building_count(wo.x, wo.y) >= 2:
			_ensure_ward_perimeter_roads(wo.x, wo.y)
		if _ward_building_count(wo.x, wo.y) >= 5:
			_maybe_seed_ward_prop(wo.x, wo.y)
		_prune_dead_end_road_stubs()
		return b

	func place_construction_site(
			job_id: String,
			target_kind: String,
			target_sub_id: String = "",
			owner_id: String = "city",
			good_id: String = "",
			tier: int = 1,
			variant: int = 1,
			gx: int = -1,
			gy: int = -1,
			w: int = 2,
			h: int = 2,
			facing: String = "") -> Dictionary:
		var bid: String = "site_%s" % job_id
		var b: Dictionary = place_building(bid, "construction", target_sub_id, owner_id, good_id, tier, variant, gx, gy, w, h, "", facing)
		if b.is_empty():
			return {}
		b["job_id"] = job_id
		b["target_kind"] = target_kind
		b["target_sub_id"] = target_sub_id
		b["asset_key"] = "City_Ming_Core_Construct_Large_3x3" if (w >= 3 or h >= 3) else ("City_Ming_Core_Construct_Med_2x2" if target_kind == "workshop" else "City_Ming_Core_Construct_Small_2x2")
		return b

	func complete_construction_site(job_id: String, final_building_id: String = "") -> Dictionary:
		var site_id: String = "site_%s" % job_id
		if not buildings.has(site_id):
			for bid_v in buildings:
				var cand: Dictionary = buildings[bid_v]
				if String(cand["kind"]) == "construction" and String(cand["job_id"]) == job_id:
					site_id = String(bid_v)
					break
		var site: Dictionary = _unregister_building(site_id)
		if site.is_empty():
			return {}
		var new_id: String = final_building_id if not final_building_id.is_empty() else (String(site["target_sub_id"]) if not String(site["target_sub_id"]).is_empty() else ("bldg_%s" % job_id))
		var tkind: String = String(site["target_kind"]) if not String(site["target_kind"]).is_empty() else "housing"
		var akey: String = ""
		if tkind == "housing":
			akey = housing_asset_for_score(int(site["location_score"]), int(site["variant"]))
		elif tkind == "workshop":
			akey = String((template["workshop_asset_by_good"] as Dictionary).get(String(site["good_id"]), ""))
		elif tkind == "warehouse":
			akey = "City_Ming_Core_Warehouse_2x2"
		var done: Dictionary = {
			"building_id": new_id,
			"kind": tkind,
			"sub_id": String(site["target_sub_id"]),
			"gx": int(site["gx"]),
			"gy": int(site["gy"]),
			"w": int(site["w"]),
			"h": int(site["h"]),
			"owner_id": String(site["owner_id"]),
			"variant": int(site["variant"]),
			"zone": String(site["zone"]),
			"location_score": int(site["location_score"]),
			"job_id": "",
			"good_id": String(site["good_id"]),
			"tier": int(site["tier"]),
			"asset_key": akey,
			"facing": FACING_SE if String(site.get("facing", FACING_SW)).to_upper() == FACING_SE else FACING_SW,
			"target_kind": "",
			"target_sub_id": "",
		}
		_register_building(done)
		return done

	func walled_buildable_fill_pct() -> int:
		var rect: Dictionary = template["zone_a_rect"] if wall_stage <= WALL_STAGE_INNER else template["zone_b_rect"]
		var total: int = 0
		var used: int = 0
		for gy in range(int(rect["gy_min"]), int(rect["gy_max"]) + 1):
			for gx in range(int(rect["gx_min"]), int(rect["gx_max"]) + 1):
				var ck: int = (gy << 16) | (gx & 0xFFFF)
				if (template["water_cells"] as Dictionary).has(ck) or (template["quay_cells"] as Dictionary).has(ck) or (template["plaza_reserved"] as Dictionary).has(ck):
					continue
				if (template["wall_inner"] as Dictionary).has(ck) or (template["wall_outer"] as Dictionary).has(ck) or (template.get("gate_footprint_cells", {}) as Dictionary).has(ck):
					continue
				total += 1
				if _occupied.has(ck) or roads.has(ck):
					used += 1
		if total <= 0:
			return 0
		return int((used * 100) / total)

	func upgrade_wall_stage(new_stage: int) -> Dictionary:
		if new_stage <= wall_stage:
			return {"ok": true, "wall_stage": wall_stage, "housing_score_updates": {}, "upgraded_roads": 0}
		wall_stage = mini(WALL_STAGE_OUTER, new_stage)
		var upgraded_roads: int = 0
		var rkeys: Array = roads.keys()
		for rk_v in rkeys:
			var rk: int = int(rk_v)
			var gx: int = rk & 0xFFFF
			var gy: int = rk >> 16
			var ns: String = road_style_for_cell(template, wall_stage, gx, gy)
			if ns != String(roads[rk]):
				roads[rk] = ns
				upgraded_roads += 1
		var score_updates: Dictionary = {}
		for bid_v in buildings:
			var b: Dictionary = buildings[bid_v]
			var new_score: int = location_score_for_cell(template, wall_stage, int(b["gx"]), int(b["gy"]), rules)
			b["location_score"] = new_score
			if String(b["kind"]) == "housing":
				b["asset_key"] = housing_asset_for_score(new_score, int(b["variant"]))
				score_updates[String(b["building_id"])] = new_score
		return {
			"ok": true,
			"wall_stage": wall_stage,
			"housing_score_updates": score_updates,
			"upgraded_roads": upgraded_roads,
		}

	func max_contiguous_building_span() -> int:
		var cols: int = int(template["cols"])
		var rows: int = int(template["rows"])
		var best: int = 0
		for gy in range(rows):
			var cur: int = 0
			for gx in range(cols):
				if _is_non_civic_bldg_cell(gx, gy):
					cur += 1
					if cur > best:
						best = cur
				else:
					cur = 0
		for gx in range(cols):
			var cur: int = 0
			for gy in range(rows):
				if _is_non_civic_bldg_cell(gx, gy):
					cur += 1
					if cur > best:
						best = cur
				else:
					cur = 0
		return best

	func verify_integrity() -> Dictionary:
		var errors: Array = []
		var bkeys: Array = buildings.keys()
		bkeys.sort()
		var water_axis: String = String(template["water_axis"])
		var water_min_idx: int = int(template["water_min_index"])
		for bid_v in bkeys:
			var b: Dictionary = buildings[bid_v]
			var gx: int = int(b["gx"])
			var gy: int = int(b["gy"])
			var bw: int = int(b["w"])
			var bh: int = int(b["h"])
			var kind: String = String(b["kind"])
			var is_maritime_facility: bool = (kind == "dock" or kind == "shipyard")
			if (kind == "prop" or kind == "foliage") and (template["plaza_reserved"] as Dictionary).has((gy << 16) | (gx & 0xFFFF)):
				continue
			for dy in range(bh):
				for dx in range(bw):
					var cx: int = gx + dx
					var cy: int = gy + dy
					var ck: int = (cy << 16) | (cx & 0xFFFF)
					if not is_in_bounds(cx, cy):
						errors.append("%s: out_of_bounds (%d,%d)" % [String(bid_v), cx, cy])
					if (template["water_cells"] as Dictionary).has(ck):
						var axis_idx: int = cy if water_axis == "gy" else cx
						var is_near_sea: bool = is_maritime_facility and axis_idx >= water_min_idx and axis_idx <= water_min_idx + 1
						if not is_near_sea:
							errors.append("%s: in_water (%d,%d)" % [String(bid_v), cx, cy])
					if not is_maritime_facility and (template["quay_cells"] as Dictionary).has(ck):
						errors.append("%s: in_quay (%d,%d)" % [String(bid_v), cx, cy])
					if (template["plaza_reserved"] as Dictionary).has(ck):
						errors.append("%s: in_plaza (%d,%d)" % [String(bid_v), cx, cy])
					if (template["wall_inner"] as Dictionary).has(ck) or (template["wall_outer"] as Dictionary).has(ck) or (template.get("gate_footprint_cells", {}) as Dictionary).has(ck):
						errors.append("%s: in_wall (%d,%d)" % [String(bid_v), cx, cy])
					if roads.has(ck):
						errors.append("%s: overlaps_road (%d,%d)" % [String(bid_v), cx, cy])
		return {"ok": errors.is_empty(), "errors": errors}

	func export_state() -> Dictionary:
		var b_list: Array = []
		var bkeys: Array = buildings.keys()
		bkeys.sort()
		for bk_v in bkeys:
			var b_src: Dictionary = buildings[bk_v]
			var b_out: Dictionary = {}
			for k in b_src:
				var v: Variant = b_src[k]
				if k == "owner_id" and String(v) == "city":
					continue
				if k == "variant" and int(v) == 1:
					continue
				if k == "tier" and int(v) == 1:
					continue
				if (k == "job_id" or k == "good_id" or k == "target_kind" or k == "target_sub_id" or k == "sub_id") and String(v).is_empty():
					continue
				b_out[k] = v.duplicate(true) if typeof(v) == TYPE_DICTIONARY or typeof(v) == TYPE_ARRAY else v
			b_list.append(b_out)
		var r_list: Array = []
		var rkeys: Array = roads.keys()
		rkeys.sort()
		for rk_v in rkeys:
			var rk: int = int(rk_v)
			r_list.append([rk, String(roads[rk])])
		return {
			"city_id": city_id,
			"template_id": String(template["template_id"]),
			"wall_stage": wall_stage,
			"prop_seq": _prop_seq,
			"buildings": b_list,
			"roads": r_list,
		}

	static func restore_state(data: Dictionary, catalog: CityGridCatalog, p_rules: Dictionary = {}) -> PortCityGridState:
		var tid: String = String(data["template_id"])
		var tpl: Dictionary = catalog.templates[tid]
		var st := PortCityGridState.new(String(data["city_id"]), tpl, int(data.get("wall_stage", 0)), p_rules)
		st.buildings.clear()
		st.roads.clear()
		st._occupied.clear()
		st._prop_seq = int(data.get("prop_seq", 1))
		for r_v in data.get("roads", []):
			if r_v is Array:
				var ra: Array = r_v
				if ra.size() >= 2:
					st.roads[int(ra[0])] = String(ra[1])
			elif r_v is Dictionary:
				var r: Dictionary = r_v
				st.roads[(int(r["gy"]) << 16) | (int(r["gx"]) & 0xFFFF)] = String(r["style"])
		for bd_v in data.get("buildings", []):
			var b_in: Dictionary = (bd_v as Dictionary).duplicate(true)
			if not b_in.has("owner_id"):
				b_in["owner_id"] = "city"
			if not b_in.has("variant"):
				b_in["variant"] = 1
			if not b_in.has("tier"):
				b_in["tier"] = 1
			for dk in ["job_id", "good_id", "target_kind", "target_sub_id", "sub_id"]:
				if not b_in.has(dk):
					b_in[dk] = ""
			if not b_in.has("facing"):
				b_in["facing"] = FACING_SW
			else:
				b_in["facing"] = FACING_SE if String(b_in["facing"]).strip_edges().to_upper() == FACING_SE else FACING_SW
			st._register_building(b_in)
		return st

	static func rebuild_from_city_entities(
			p_city_id: String,
			catalog: CityGridCatalog,
			housing_specs: Array,
			workshop_specs: Array,
			player_warehouse_ids: Array = [],
			active_sites: Array = [],
			wall_stage_override: int = -1,
			p_rules: Dictionary = {}) -> PortCityGridState:
		var info: Dictionary = catalog.template_for_port(p_city_id)
		var ws: int = int(info["initial_wall_stage"]) if wall_stage_override < 0 else wall_stage_override
		var st := PortCityGridState.new(p_city_id, info["template"] as Dictionary, ws, p_rules)
		var hs: Array = housing_specs.duplicate()
		hs.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return String(a["building_id"]) < String(b["building_id"]))
		for i in range(hs.size()):
			var h: Dictionary = hs[i]
			var rid: String = String(h.get("ring_id", ""))
			var target_score: int = int(h.get("location_score", 0))
			if target_score <= 0:
				if rid == "inner_core":
					target_score = 100
				elif rid == "city_outer":
					target_score = 60
				elif rid == "suburb":
					target_score = 40
			st.place_building(
				String(h["building_id"]), "housing", rid,
				String(h.get("owner_id", "city")), "", 1, (i % 3) + 1, -1, -1, 2, 2, "", "", target_score
			)
		var ws_list: Array = workshop_specs.duplicate()
		ws_list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return String(a["workshop_id"]) < String(b["workshop_id"]))
		for i in range(ws_list.size()):
			var w_sp: Dictionary = ws_list[i]
			st.place_building(
				String(w_sp["workshop_id"]), "workshop", String(w_sp.get("recipe_id", w_sp.get("good_id", ""))),
				String(w_sp.get("owner_id", "city")), String(w_sp.get("good_id", "")),
				int(w_sp.get("tier", 1)), (i % 2) + 1, -1, -1, 2, 2
			)
		var wids: Array = player_warehouse_ids.duplicate()
		wids.sort()
		for wid_v in wids:
			var wid: String = String(wid_v)
			st.place_building(wid, "warehouse", "player_warehouse", wid, "", 1, 1, -1, -1, 2, 2)
		var ss: Array = active_sites.duplicate()
		ss.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return String(a["job_id"]) < String(b["job_id"]))
		for s_v in ss:
			var s_sp: Dictionary = s_v
			st.place_construction_site(
				String(s_sp["job_id"]), String(s_sp.get("target_kind", "housing")),
				String(s_sp.get("target_sub_id", "")), String(s_sp.get("owner_id", "city")),
				String(s_sp.get("good_id", "")), int(s_sp.get("tier", 1)), 1,
				-1, -1, int(s_sp.get("w", 2)), int(s_sp.get("h", 2))
			)
		return st
