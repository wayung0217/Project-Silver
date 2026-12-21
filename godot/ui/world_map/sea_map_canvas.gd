extends Node2D
## M6 世界大海圖 2D 畫布（3200×2400）：
## 1. 繪製東亞古海圖底紋與全航道連線；
## 2. 繪製 16 座港口 Lv1–Lv5 動態地標＋6 個海上航道節點；
## 3. 嚴格實作離散航道節點多船隊擁擠規則（有我方則放大 115% 旗艦＋[我方 ×N]，同點 AI 收折為 [商 ×N]；
##    無我方則顯示 80% 略降飽和商船＋[商 ×N]）；
## 4. 支援 F12 開發者拖曳節點對位。

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const Fleet = preload("res://core/shipping/fleet.gd")

const WAYPOINT_BASE_PX: float = 84.0
const ACTIVE_RING_PX: float = 114.0
const PORT_MARKER_PX: float = 78.0
const SHIP_BASE_PX: float = 64.0
const BADGE_H_PX: float = 24.0
const BADGE_PLAYER_H_PX: float = 29.0
const BADGE_MERCHANT_H_PX: float = 23.0
const BADGE_HOSTILE_H_PX: float = 27.0
const TRACK_DOT_PX: float = 8.0
## G9B：海寇巡弋徽章離節點上緣之垂直偏移與交戰標記邊長（px，地圖表現層常數）。
const PIRATE_BADGE_OFFSET_Y_PX: float = 58.0
const COMBAT_MARK_PX: float = 30.0
const COMBAT_MARK_OFFSET_Y_PX: float = 46.0
const HOVER_WING_ANIM_SEC: float = 0.14
const NODE_HIT_RADIUS_PX: float = 58.0
const MULTI_PLAYER_GHOST_LIMIT: int = 2
const LABEL_FONT_SIZE: int = 16
const BADGE_FONT_SIZE: int = 13

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _session: GameSession = null

var _node_positions: Dictionary = {}
var _lanes: Array = []
var _port_ids: PackedStringArray = PackedStringArray()
var _waypoint_ids: PackedStringArray = PackedStringArray()
var _all_node_ids: PackedStringArray = PackedStringArray()

var _selected_node_id: String = ""
var _hovered_node_id: String = ""
var _hover_anim_t: float = 1.0
var _transient_node_id: String = ""
var _transient_timer: float = 0.0
var _calibration_mode: bool = false
var _fleet_groups: Dictionary = {}
var _sailing_track_fleets: Array = []
var _pirate_patrols: Array = []
var _combat_node_marks: Array = []
var _urgent_port_ids: Dictionary = {}
var _highlighted_route: PackedStringArray = PackedStringArray()
var _highlighted_is_active: bool = false
var _auto_route_legs: Array = []
var _auto_route_stop_ports: PackedStringArray = PackedStringArray()
var _auto_route_enabled: bool = false
var _badge_hit_rects: Array = []
var _player_ship_hit_rects: Array = []


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder, p_session: GameSession) -> void:
	_assets = p_assets
	_tb = p_tb
	_session = p_session
	sync_from_session()


func sync_from_session() -> void:
	if _session == null or not _session.is_ready():
		return
	var wm: Dictionary = _session.bundle().get("world_map", {})
	var p_arr: Array = []
	var wp_arr: Array = []
	var all_arr: Array = []
	_node_positions.clear()
	for n_v in wm.get("nodes", []):
		var n: Dictionary = n_v
		var nid: String = String(n["node_id"])
		all_arr.append(nid)
		if String(n.get("node_type", "")) == "port":
			p_arr.append(nid)
		else:
			wp_arr.append(nid)
		_node_positions[nid] = _session.node_pixel_pos(nid)
	_port_ids = PackedStringArray(p_arr)
	_waypoint_ids = PackedStringArray(wp_arr)
	_all_node_ids = PackedStringArray(all_arr)

	_lanes.clear()
	var seen_edges: Dictionary = {}
	for l_v in wm.get("lanes", []):
		var l: Dictionary = l_v
		var u: String = String(l["from_node_id"])
		var v: String = String(l["to_node_id"])
		var pair_key: String = "%s|%s" % [u, v] if u < v else "%s|%s" % [v, u]
		if seen_edges.has(pair_key):
			continue
		seen_edges[pair_key] = true
		_lanes.append([u, v])

	refresh_fleets()


func refresh_fleets() -> void:
	if _session == null or not _session.is_ready():
		return
	_fleet_groups = _session.fleets_by_discrete_node()
	_sailing_track_fleets = _session.sailing_fleets_track_positions()
	_pirate_patrols = _session.visible_pirate_patrols()
	_combat_node_marks.clear()
	for fl_c_v in _session.all_player_fleets():
		var fl_c: Fleet.FleetInstance = fl_c_v
		if fl_c.in_combat and fl_c.status == Fleet.STATUS_DOCKED and fl_c.current_port_id != null:
			_combat_node_marks.append(String(fl_c.current_port_id))
	_urgent_port_ids.clear()
	for pid_s in _port_ids:
		var pid: String = String(pid_s)
		if _session.port_has_active_buy_orders(pid):
			_urgent_port_ids[pid] = true
	queue_redraw()


func get_port_ids() -> PackedStringArray:
	return _port_ids


func get_waypoint_ids() -> PackedStringArray:
	return _waypoint_ids


func set_selected_node(node_id: String) -> void:
	if _selected_node_id == node_id:
		return
	_selected_node_id = node_id
	queue_redraw()


func selected_node_id() -> String:
	return _selected_node_id


func set_hovered_node(node_id: String) -> void:
	if _hovered_node_id == node_id:
		return
	_hovered_node_id = node_id
	if node_id.is_empty():
		_hover_anim_t = 0.0
	elif UIMotion.is_instant():
		_hover_anim_t = 1.0
	else:
		_hover_anim_t = 0.0
	queue_redraw()


func hovered_node_id() -> String:
	return _hovered_node_id


func set_transient_highlight_node(node_id: String, duration_sec: float = 2.2) -> void:
	_transient_node_id = node_id
	_transient_timer = maxf(0.0, duration_sec)
	queue_redraw()


func tick_transient_highlights(delta: float) -> void:
	var dirty: bool = false
	if _transient_timer > 0.0:
		_transient_timer -= delta
		if _transient_timer <= 0.0:
			_transient_timer = 0.0
			_transient_node_id = ""
			dirty = true
	if not _hovered_node_id.is_empty() and _hover_anim_t < 1.0:
		if UIMotion.is_instant():
			_hover_anim_t = 1.0
		else:
			_hover_anim_t = minf(1.0, _hover_anim_t + delta / HOVER_WING_ANIM_SEC)
		dirty = true
	if dirty:
		queue_redraw()


func transient_highlight_node_id() -> String:
	return _transient_node_id


func port_label_text(port_id: String) -> String:
	if _session == null:
		return port_id
	return _session.node_name_zh(port_id)


func has_urgent_badge(port_id: String) -> bool:
	return _urgent_port_ids.has(port_id)


func get_port_hover_tags(port_id: String) -> Dictionary:
	if _session == null:
		return {}
	var depth: String = _session.city_harbor_depth(port_id)
	return {
		"name_text": port_label_text(port_id),
		"depth_text": "深水" if depth == "deep" else "淺水",
		"tax_text": "稅 %s" % _session.city_trade_tax_text(port_id),
		"has_urgent": has_urgent_badge(port_id),
	}


func set_highlighted_route(node_path: Array, is_active: bool = false) -> void:
	var arr: Array = []
	for np_v in node_path:
		arr.append(String(np_v))
	_highlighted_route = PackedStringArray(arr)
	_highlighted_is_active = is_active
	queue_redraw()


func clear_highlighted_route() -> void:
	if _highlighted_route.is_empty():
		return
	_highlighted_route = PackedStringArray()
	_highlighted_is_active = false
	queue_redraw()


func highlighted_route() -> PackedStringArray:
	return _highlighted_route


func set_auto_route_loop(legs: Array, stop_ports: PackedStringArray, enabled: bool) -> void:
	var norm_legs: Array = []
	for leg_v in legs:
		var leg_arr: PackedStringArray = PackedStringArray()
		if leg_v is PackedStringArray:
			leg_arr = (leg_v as PackedStringArray).duplicate()
		elif leg_v is Array:
			for nid_v in (leg_v as Array):
				leg_arr.append(String(nid_v))
		if leg_arr.size() >= 2:
			norm_legs.append(leg_arr)
	_auto_route_legs = norm_legs
	_auto_route_stop_ports = stop_ports.duplicate()
	_auto_route_enabled = enabled
	queue_redraw()


func clear_auto_route_loop() -> void:
	if _auto_route_legs.is_empty() and _auto_route_stop_ports.is_empty():
		return
	_auto_route_legs.clear()
	_auto_route_stop_ports = PackedStringArray()
	_auto_route_enabled = false
	queue_redraw()


func auto_route_loop_legs() -> Array:
	return _auto_route_legs.duplicate()


func find_badge_at_pos(world_pos: Vector2) -> Dictionary:
	for rec_v in _badge_hit_rects:
		var rec: Dictionary = rec_v
		var r: Rect2 = rec["rect"] as Rect2
		if r.has_point(world_pos):
			return rec
	return {}


func find_player_ship_at_pos(world_pos: Vector2) -> Dictionary:
	for rec_v in _player_ship_hit_rects:
		var rec: Dictionary = rec_v
		var r: Rect2 = rec["rect"] as Rect2
		if r.has_point(world_pos):
			return {"node_id": rec["node_id"], "fleet_id": rec["fleet_id"]}
	return {}


func set_calibration_mode(enabled: bool) -> void:
	_calibration_mode = enabled
	queue_redraw()


func is_calibration_mode() -> bool:
	return _calibration_mode


func set_node_position(node_id: String, pos: Vector2) -> void:
	if not _node_positions.has(node_id):
		return
	var lay: Dictionary = _session.layout()
	var max_w: float = float(int(lay.get("map_width", 3200)))
	var max_h: float = float(int(lay.get("map_height", 2400)))
	_node_positions[node_id] = Vector2(clampf(pos.x, 0.0, max_w), clampf(pos.y, 0.0, max_h))
	queue_redraw()


func reset_positions_from_session() -> void:
	for nid_s in _all_node_ids:
		var nid: String = String(nid_s)
		_node_positions[nid] = _session.node_pixel_pos(nid)
	queue_redraw()


func get_node_positions() -> Dictionary:
	return _node_positions.duplicate()


func find_node_at_pos(world_pos: Vector2) -> String:
	var best_id: String = ""
	var best_d2: float = NODE_HIT_RADIUS_PX * NODE_HIT_RADIUS_PX
	for nid_s in _all_node_ids:
		var nid: String = String(nid_s)
		var p: Vector2 = _node_positions.get(nid, Vector2.ZERO)
		var d2: float = p.distance_squared_to(world_pos)
		if d2 <= best_d2:
			best_d2 = d2
			best_id = nid
	return best_id


func _draw_h3slice_texture(tex: Texture2D, rect: Rect2, ml: int, mr: int, tint: Color = Color(1.0, 1.0, 1.0, 1.0)) -> void:
	if tex == null or rect.size.x <= 0.0 or rect.size.y <= 0.0:
		return
	var tw: float = float(tex.get_width())
	var th: float = float(tex.get_height())
	if tw <= 0.0 or th <= 0.0:
		return
	var s: float = rect.size.y / th
	var left_w: float = minf(float(ml) * s, rect.size.x * 0.45)
	var right_w: float = minf(float(mr) * s, rect.size.x * 0.45)
	var mid_w: float = maxf(0.0, rect.size.x - left_w - right_w)
	var src_ml: float = clampf(float(ml), 0.0, tw * 0.45)
	var src_mr: float = clampf(float(mr), 0.0, tw * 0.45)
	var src_mid: float = maxf(1.0, tw - src_ml - src_mr)
	if left_w > 0.0 and src_ml > 0.0:
		draw_texture_rect_region(tex, Rect2(rect.position, Vector2(left_w, rect.size.y)), Rect2(Vector2.ZERO, Vector2(src_ml, th)), tint)
	if mid_w > 0.0:
		draw_texture_rect_region(tex, Rect2(Vector2(rect.position.x + left_w, rect.position.y), Vector2(mid_w, rect.size.y)), Rect2(Vector2(src_ml, 0.0), Vector2(src_mid, th)), tint)
	if right_w > 0.0 and src_mr > 0.0:
		draw_texture_rect_region(tex, Rect2(Vector2(rect.position.x + left_w + mid_w, rect.position.y), Vector2(right_w, rect.size.y)), Rect2(Vector2(tw - src_mr, 0.0), Vector2(src_mr, th)), tint)


func _draw_pirate_patrol_badge(node_pos: Vector2, text: String) -> void:
	var tex_key: String = "UI_Badge_Fleet_Hostile"
	var entry: Dictionary = _assets.asset_entry(tex_key)
	var tex: Texture2D = (
		_assets.get_prescaled_ui_texture(tex_key, int(entry["prescale_width"]), int(entry["prescale_height"]))
		if entry.has("prescale_width") else _assets.get_texture(tex_key)
	)
	if tex == null:
		return
	var sm_arr: Array = entry.get("slice_margins", [16, 16, 0, 0])
	var ml: int = int(sm_arr[0]) if sm_arr.size() >= 2 else 16
	var mr: int = int(sm_arr[1]) if sm_arr.size() >= 2 else 16
	var fs: int = 13
	var font: Font = _tb.bold_font()
	var tw: float = font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs).x
	var s: float = BADGE_HOSTILE_H_PX / float(maxi(1, tex.get_height()))
	var bw: float = roundf(maxf(68.0, tw + (float(ml) + float(mr)) * s + 12.0))
	var rect := Rect2(Vector2(roundf(node_pos.x - bw * 0.5), roundf(node_pos.y - PIRATE_BADGE_OFFSET_Y_PX)), Vector2(bw, BADGE_HOSTILE_H_PX))
	_draw_h3slice_texture(tex, rect, ml, mr)
	draw_string(font, Vector2(rect.position.x + roundf((bw - tw) * 0.5), rect.position.y + roundf((BADGE_HOSTILE_H_PX + float(fs)) * 0.5 - 2.0)), text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs, _assets.color_of("hud_text_ivory"))


func _draw() -> void:
	if _assets == null or _session == null or not _session.is_ready():
		return
	_badge_hit_rects.clear()
	_player_ship_hit_rects.clear()
	var lay: Dictionary = _session.layout()
	var map_w: float = float(int(lay.get("map_width", 3200)))
	var map_h: float = float(int(lay.get("map_height", 2400)))

	# 1. 古海圖宣紙底板
	var map_tex: Texture2D = _assets.get_texture("Sea_Map_EastAsia_Base")
	draw_texture_rect(map_tex, Rect2(Vector2.ZERO, Vector2(map_w, map_h)), false)

	# 2. 手繪古海圖針路線（沿 track_points 貼水折線繪製 ＋ 複用 Map_Node_Waypoint_Normal 等比縮小航點）
	var lane_ink := Color(0.267, 0.204, 0.149, 0.48)
	var lane_wash := Color(0.431, 0.329, 0.212, 0.18)
	var open_sea_ink := Color(0.240, 0.300, 0.340, 0.46)
	var strait_ink := Color(0.560, 0.210, 0.150, 0.62)
	var sel_ink: Color = _assets.color_of("bronze_gold")
	var trans_hi: Color = _assets.color_of("route_preview")
	var dot_tex: Texture2D = _assets.get_texture("Map_Node_TrackPoint_Dot")
	var dot_sz := Vector2(TRACK_DOT_PX, TRACK_DOT_PX)
	var dot_tint := Color(1.0, 1.0, 1.0, 0.55)
	for edge_v in _lanes:
		var edge: Array = edge_v
		var u: String = String(edge[0])
		var v: String = String(edge[1])
		var is_trans_edge: bool = (_transient_node_id != "" and (u == _transient_node_id or v == _transient_node_id))
		var is_sel_edge: bool = (_selected_node_id != "" and (u == _selected_node_id or v == _selected_node_id))
		var cat: String = _session.get_lane_category(u, v)
		var raw_pts: Array = _session.get_lane_track_points(u, v)
		var poly := PackedVector2Array()
		if raw_pts.size() >= 2:
			for pt_v in raw_pts:
				if pt_v is Array and (pt_v as Array).size() >= 2:
					poly.append(Vector2(float((pt_v as Array)[0]), float((pt_v as Array)[1])))
		if poly.size() < 2:
			poly.append(_node_positions.get(u, Vector2.ZERO))
			poly.append(_node_positions.get(v, Vector2.ZERO))
		var base_col: Color = lane_ink
		if cat == "open_sea":
			base_col = open_sea_ink
		elif cat == "chokepoint_strait":
			base_col = strait_ink
		if is_trans_edge:
			draw_polyline(poly, Color(trans_hi.r, trans_hi.g, trans_hi.b, 0.28), 6.0, true)
			draw_polyline(poly, trans_hi, 2.2, true)
		elif is_sel_edge:
			draw_polyline(poly, Color(sel_ink.r, sel_ink.g, sel_ink.b, 0.24), 5.0, true)
			draw_polyline(poly, sel_ink, 2.0, true)
		else:
			draw_polyline(poly, lane_wash, 3.5, true)
			draw_polyline(poly, base_col, 1.8 if cat == "chokepoint_strait" else 1.5, true)
		# 繪製內部離散 TrackPoint 小航點（專屬 Map_Node_TrackPoint_Dot 小航點貼圖）
		if dot_tex != null and poly.size() > 2:
			for pi in range(1, poly.size() - 1):
				var p_dot: Vector2 = poly[pi]
				draw_texture_rect(dot_tex, Rect2(p_dot - dot_sz * 0.5, dot_sz), false, dot_tint)

	# 2a. 自動循環航線淡藍色虛線預覽（繪於即時航段之下避免搶奪焦點）
	if not _auto_route_legs.is_empty():
		var base_loop_c: Color = _assets.color_of("auto_route_loop_line")
		var loop_c := Color(base_loop_c.r, base_loop_c.g, base_loop_c.b, 0.72 if _auto_route_enabled else 0.42)
		var ring_c := Color(base_loop_c.r, base_loop_c.g, base_loop_c.b, 0.85 if _auto_route_enabled else 0.55)
		var dash_len: float = 12.0
		var gap_len: float = 8.0
		for leg_v in _auto_route_legs:
			var leg: PackedStringArray = leg_v as PackedStringArray
			for idx_l in range(leg.size() - 1):
				var lu: String = String(leg[idx_l])
				var lv: String = String(leg[idx_l + 1])
				var lpts_raw: Array = _session.get_lane_track_points(lu, lv)
				if lpts_raw.size() >= 2:
					var lpoly := PackedVector2Array()
					for lpv in lpts_raw:
						if lpv is Array and (lpv as Array).size() >= 2:
							lpoly.append(Vector2(float((lpv as Array)[0]), float((lpv as Array)[1])))
					if lpoly.size() >= 2:
						draw_polyline(lpoly, loop_c, 2.2, true)
						continue
				var p0: Vector2 = _node_positions.get(lu, Vector2.ZERO)
				var p1: Vector2 = _node_positions.get(lv, Vector2.ZERO)
				var seg_vec: Vector2 = p1 - p0
				var seg_len: float = seg_vec.length()
				if seg_len <= 0.5:
					continue
				var dir: Vector2 = seg_vec / seg_len
				var d: float = 0.0
				while d < seg_len:
					var d_end: float = minf(d + dash_len, seg_len)
					draw_line(p0 + dir * d, p0 + dir * d_end, loop_c, 2.4, true)
					d += dash_len + gap_len
		for sp_v in _auto_route_stop_ports:
			var sp_id: String = String(sp_v)
			if _node_positions.has(sp_id):
				draw_arc(_node_positions[sp_id] as Vector2, 19.0, 0.0, TAU, 24, ring_c, 1.8, true)

	# 2b. 高亮選定或啟航中航線（沉穩暗硃砂礦物紅實線沿 track_points ＋ 航點銅環）
	if _highlighted_route.size() >= 2:
		var hl_col: Color = _assets.color_of("cinnabar_route") if _highlighted_is_active else _assets.color_of("route_preview")
		var glow_col := Color(hl_col.r, hl_col.g, hl_col.b, 0.25)
		for idx in range(_highlighted_route.size() - 1):
			var ru: String = String(_highlighted_route[idx])
			var rv: String = String(_highlighted_route[idx + 1])
			var hpts_raw: Array = _session.get_lane_track_points(ru, rv)
			var hpoly := PackedVector2Array()
			if hpts_raw.size() >= 2:
				for hpv in hpts_raw:
					if hpv is Array and (hpv as Array).size() >= 2:
						hpoly.append(Vector2(float((hpv as Array)[0]), float((hpv as Array)[1])))
			if hpoly.size() < 2:
				hpoly.append(_node_positions.get(ru, Vector2.ZERO))
				hpoly.append(_node_positions.get(rv, Vector2.ZERO))
			draw_polyline(hpoly, glow_col, 5.5, true)
			draw_polyline(hpoly, hl_col, 2.4, true)
		var ring_gold: Color = _assets.color_of("cartouche_sel_border")
		for idx_n in range(_highlighted_route.size()):
			var rn_pos: Vector2 = _node_positions.get(String(_highlighted_route[idx_n]), Vector2.ZERO)
			draw_arc(rn_pos, 14.0, 0.0, TAU, 24, hl_col, 2.0, true)
			draw_arc(rn_pos, 16.0, 0.0, TAU, 24, Color(ring_gold.r, ring_gold.g, ring_gold.b, 0.72), 1.0, true)

	# 3. 逐節點繪製地標、環圈、水彩接觸影、船隊旗艦、古籍籤條港名牌與堆疊籌碼
	var player_scale: float = float(int(lay.get("player_flagship_scale_percent", 115))) / 100.0
	var ai_scale: float = float(int(lay.get("ai_ship_scale_percent", 80))) / 100.0
	var ink_c: Color = _assets.color_of("charcoal_ink")
	var cart_bg: Color = _assets.color_of("cartouche_bg")
	var cart_outer: Color = _assets.color_of("cartouche_outer")
	var cart_inner: Color = _assets.color_of("cartouche_inner")
	var cart_sel_bg: Color = _assets.color_of("cartouche_sel_bg")
	var cart_sel_bd: Color = _assets.color_of("cartouche_sel_border")
	var cart_sel_fg: Color = _assets.color_of("cartouche_sel_fg")
	var gold_c: Color = _assets.color_of("bronze_gold")
	var ebony_c: Color = _assets.color_of("ebony_header_bg")
	var seal_bg_c: Color = _assets.color_of("seal_vermilion_bg")
	var seal_bd_c: Color = _assets.color_of("seal_vermilion_border")
	var seal_fg_c: Color = _assets.color_of("seal_vermilion_fg")
	var contact_shadow_c := Color(0.149, 0.118, 0.094, 0.24)
	var pill_shadow_c := Color(0.078, 0.059, 0.043, 0.35)

	var hovered_overlay: Dictionary = {}

	for nid_s in _all_node_ids:
		var nid: String = String(nid_s)
		var pos: Vector2 = _node_positions.get(nid, Vector2.ZERO)
		var is_port: bool = _session.is_port_node(nid)
		var is_selected: bool = (nid == _selected_node_id)
		var is_hovered: bool = (nid == _hovered_node_id)
		var grp: Dictionary = _fleet_groups.get(nid, {"player_fleets": [], "merchant_fleets": [], "hostile_fleets": []})
		var p_fleets: Array = grp["player_fleets"]
		var m_fleets: Array = grp["merchant_fleets"]
		var h_fleets: Array = grp["hostile_fleets"]
		var has_player: bool = not p_fleets.is_empty()

		# (a) 航點底座／含我方羅盤外環（中空透明不遮地標與船）
		if has_player or is_selected or nid == _transient_node_id:
			var active_ring: Texture2D = _assets.get_texture("Map_Node_Waypoint_Active")
			var ring_sz := Vector2(ACTIVE_RING_PX, ACTIVE_RING_PX)
			var ring_tint := Color(1.0, 1.0, 1.0, 1.0) if has_player else Color(0.95, 0.85, 0.65, 0.85)
			draw_texture_rect(active_ring, Rect2(pos - ring_sz * 0.5, ring_sz), false, ring_tint)
		elif not is_port:
			var norm_ring: Texture2D = _assets.get_texture("Map_Node_Waypoint_Normal")
			var nsz := Vector2(WAYPOINT_BASE_PX, WAYPOINT_BASE_PX)
			draw_texture_rect(norm_ring, Rect2(pos - nsz * 0.5, nsz), false)

		# (b) 港口 Lv1–Lv5 地標、水彩接觸影與急單朱紅小印
		if is_port:
			var tier: int = _session.get_port_tier(nid)
			var port_tex: Texture2D = _assets.get_port_texture(tier)
			var psz := Vector2(PORT_MARKER_PX, PORT_MARKER_PX)
			var port_offset := Vector2(-20.0, -18.0) if has_player else Vector2(0.0, -4.0)
			var port_center: Vector2 = pos + port_offset
			_draw_ellipse_shadow(port_center + Vector2(0.0, psz.y * 0.30), psz.x * 0.36, psz.y * 0.12, contact_shadow_c)
			draw_texture_rect(port_tex, Rect2(port_center - psz * 0.5, psz), false)
			if _urgent_port_ids.has(nid):
				var seal_rect := Rect2(Vector2(roundf(port_center.x + 12.0), roundf(port_center.y - 34.0)), Vector2(36.0, 18.0))
				draw_rect(Rect2(seal_rect.position + Vector2(2.0, 2.0), seal_rect.size), pill_shadow_c, true)
				draw_rect(seal_rect, seal_bg_c, true)
				draw_rect(seal_rect, seal_bd_c, false, 1.2)
				draw_string(
					_tb.bold_font(),
					seal_rect.position + Vector2(6.0, 13.0),
					"急單",
					HORIZONTAL_ALIGNMENT_LEFT,
					-1.0,
					11,
					seal_fg_c
				)

		# (c) 停港船隊渲染（在航船隊改於下方 3a 依 TrackPoint 精確像素座標繪製，避免重複殘影）
		var p_docked: Array = []
		for pf_chk in p_fleets:
			var pf_inst: Fleet.FleetInstance = pf_chk
			if pf_inst != null and pf_inst.status == Fleet.STATUS_DOCKED:
				p_docked.append(pf_inst)
		var m_docked: Array = []
		for mf_chk in m_fleets:
			var mf_inst: Fleet.FleetInstance = mf_chk
			if mf_inst != null and mf_inst.status == Fleet.STATUS_DOCKED:
				m_docked.append(mf_inst)
		if not p_docked.is_empty():
			var extra_cnt: int = mini(MULTI_PLAYER_GHOST_LIMIT, p_docked.size() - 1)
			for g_i in range(extra_cnt, 0, -1):
				var gfl: Fleet.FleetInstance = p_docked[g_i]
				var g_stype: String = String(gfl.ships[0]["ship_type_id"])
				var g_tex: Texture2D = _assets.get_ship_texture(g_stype)
				var g_sz := Vector2(SHIP_BASE_PX * 0.72, SHIP_BASE_PX * 0.72)
				var g_pos := pos + Vector2(16.0 * float(g_i), -10.0 * float(g_i))
				draw_texture_rect(g_tex, Rect2(g_pos - g_sz * 0.5, g_sz), false, Color(1.0, 1.0, 1.0, 0.55))

			var flag_fl: Fleet.FleetInstance = p_docked[0]
			var flag_stype: String = String(flag_fl.ships[0]["ship_type_id"])
			var flag_tex: Texture2D = _assets.get_ship_texture(flag_stype)
			var flag_sz := Vector2(SHIP_BASE_PX * player_scale, SHIP_BASE_PX * player_scale)
			_draw_ellipse_shadow(pos + Vector2(0.0, flag_sz.y * 0.30), flag_sz.x * 0.34, flag_sz.y * 0.11, contact_shadow_c)
			var flag_rect := Rect2(pos - flag_sz * 0.5, flag_sz)
			draw_texture_rect(flag_tex, flag_rect, false)
			_player_ship_hit_rects.append({"node_id": nid, "fleet_id": flag_fl.fleet_id, "rect": flag_rect})
		elif not m_docked.is_empty():
			var ai_fl: Fleet.FleetInstance = m_docked[0]
			var ai_stype: String = String(ai_fl.ships[0]["ship_type_id"])
			var ai_tex: Texture2D = _assets.get_ship_texture(ai_stype)
			var ai_sz := Vector2(SHIP_BASE_PX * ai_scale, SHIP_BASE_PX * ai_scale)
			var ai_offset := Vector2(22.0, 8.0) if is_port else Vector2.ZERO
			var ai_center: Vector2 = pos + ai_offset
			_draw_ellipse_shadow(ai_center + Vector2(0.0, ai_sz.y * 0.30), ai_sz.x * 0.32, ai_sz.y * 0.10, contact_shadow_c)
			draw_texture_rect(ai_tex, Rect2(ai_center - ai_sz * 0.5, ai_sz), false, Color(0.86, 0.84, 0.80, 0.92))

		# (d) 明代古籍籤條港名／航點銘牌（懸停港口改延後至頂層總繪，避免雙翼被鄰港船隻遮擋）
		var label_str: String = _session.node_name_zh(nid)
		var font: Font = _tb.bold_font() if is_port else _tb.body_font()
		var txt_sz: Vector2 = font.get_string_size(label_str, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_SIZE)
		var pill_sz := Vector2(roundf(txt_sz.x + 18.0), 25.0)
		var pill_pos := Vector2(roundf(pos.x - pill_sz.x * 0.5), roundf(pos.y + 40.0))
		var pill_rect := Rect2(pill_pos, pill_sz)
		var is_lit: bool = (is_selected or is_hovered)

		if is_port and is_hovered:
			hovered_overlay = {
				"nid": nid,
				"label_str": label_str,
				"font": font,
				"pill_pos": pill_pos,
				"pill_sz": pill_sz,
				"is_lit": is_lit,
			}
		else:
			draw_rect(Rect2(pill_pos + Vector2(2.0, 3.0), pill_sz), pill_shadow_c, true)
			draw_rect(pill_rect, cart_sel_bg if is_lit else cart_bg, true)
			draw_rect(pill_rect, cart_sel_bd if is_lit else cart_outer, false, 1.5)
			var inner_rect := Rect2(pill_pos + Vector2(2.0, 2.0), pill_sz - Vector2(4.0, 4.0))
			draw_rect(inner_rect, Color(0.56, 0.43, 0.22, 0.85) if is_lit else cart_inner, false, 1.0)
			draw_string(font, pill_pos + Vector2(9.0, 18.0), label_str, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_SIZE, cart_sel_fg if is_lit else ink_c)

		# (e) 分層船隊主次籌碼：我方（N）> 海寇（N）> 商船（N）（升級版暗底嵌銅，暖象牙白字高對比）
		var ivory_fg: Color = _assets.color_of("hud_text_ivory")
		var gold_fg: Color = _assets.color_of("hud_silver_gold")
		var badges: Array = []
		if not p_fleets.is_empty():
			badges.append({"kind": "player", "tex": "UI_Badge_Fleet_Player", "text": "我方（%d）" % p_fleets.size(), "fg": gold_fg, "h": BADGE_PLAYER_H_PX, "fs": 13, "bold": true})
		if not m_fleets.is_empty():
			badges.append({"kind": "merchant", "tex": "UI_Badge_Fleet_Merchant", "text": "商船（%d）" % m_fleets.size(), "fg": ivory_fg, "h": BADGE_MERCHANT_H_PX, "fs": 12, "bold": false})
		if not h_fleets.is_empty():
			badges.append({"kind": "hostile", "tex": "UI_Badge_Fleet_Hostile", "text": "海寇（%d）" % h_fleets.size(), "fg": ivory_fg, "h": BADGE_HOSTILE_H_PX, "fs": 13, "bold": true})
		if not badges.is_empty():
			var row_center_y: float = roundf(pill_pos.y + pill_sz.y + 5.0 + BADGE_PLAYER_H_PX * 0.5)
			var total_bw: float = 0.0
			var b_meta_list: Array = []
			for b_v in badges:
				var bd: Dictionary = b_v
				var tex_key: String = String(bd["tex"])
				var entry: Dictionary = _assets.asset_entry(tex_key)
				var tex: Texture2D = (
					_assets.get_prescaled_ui_texture(tex_key, int(entry["prescale_width"]), int(entry["prescale_height"]))
					if entry.has("prescale_width") else _assets.get_texture(tex_key)
				)
				var sm_arr: Array = entry.get("slice_margins", [16, 16, 0, 0])
				var ml: int = int(sm_arr[0]) if sm_arr.size() >= 2 else 16
				var mr: int = int(sm_arr[1]) if sm_arr.size() >= 2 else 16
				var bh: float = float(bd["h"])
				var fs: int = int(bd["fs"])
				var b_font: Font = _tb.bold_font() if bool(bd["bold"]) else _tb.numeric_font()
				var s: float = bh / float(maxi(1, tex.get_height()))
				var bt: String = String(bd["text"])
				var b_tw: float = b_font.get_string_size(bt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs).x
				var pad_lr: float = (float(ml) + float(mr)) * s + 12.0
				var bw: float = roundf(maxf(68.0, b_tw + pad_lr))
				b_meta_list.append({"bd": bd, "tex": tex, "ml": ml, "mr": mr, "font": b_font, "tw": b_tw, "bh": bh, "fs": fs, "bw": bw})
				total_bw += bw + 6.0
			total_bw -= 6.0
			var cur_bx: float = roundf(pos.x - total_bw * 0.5)
			for bm_v in b_meta_list:
				var bm: Dictionary = bm_v
				var bd: Dictionary = bm["bd"]
				var bw: float = float(bm["bw"])
				var bh: float = float(bm["bh"])
				var by: float = roundf(row_center_y - bh * 0.5)
				var b_rect := Rect2(Vector2(cur_bx, by), Vector2(bw, bh))
				draw_rect(Rect2(b_rect.position + Vector2(2.0, 2.0), b_rect.size), pill_shadow_c, true)
				_draw_h3slice_texture(bm["tex"] as Texture2D, b_rect, int(bm["ml"]), int(bm["mr"]))
				var b_font: Font = bm["font"] as Font
				var fs: int = int(bm["fs"])
				var b_tw: float = float(bm["tw"])
				var baseline_y: float = by + roundf((bh + float(fs)) * 0.5 - 2.0)
				draw_string(
					b_font,
					Vector2(cur_bx + roundf((bw - b_tw) * 0.5), baseline_y),
					String(bd["text"]),
					HORIZONTAL_ALIGNMENT_LEFT,
					-1.0,
					fs,
					bd["fg"] as Color
				)
				_badge_hit_rects.append({"node_id": nid, "kind": String(bd["kind"]), "rect": b_rect})
				cur_bx += bw + 6.0

		# (f) F12 座標校準框線
		if _calibration_mode:
			var cal_rect := Rect2(pos - Vector2(46.0, 46.0), Vector2(92.0, 92.0))
			draw_rect(cal_rect, seal_bg_c, false, 2.0)

	# 3a. 繪製在航船隊（依 maritime_network TrackPoint 精確像素座標平滑定位，支援滑鼠點擊選取我方在航艦隊）
	for tr_v in _sailing_track_fleets:
		var tr_d: Dictionary = tr_v as Dictionary
		var t_fl: Fleet.FleetInstance = tr_d.get("fleet", null) as Fleet.FleetInstance
		if t_fl == null:
			continue
		var t_pos: Vector2 = tr_d.get("pos", Vector2.ZERO)
		var t_is_p: bool = bool(tr_d.get("is_player", false))
		var t_is_h: bool = bool(tr_d.get("is_hostile", false))
		var t_stype: String = String(tr_d.get("ship_type_id", "fuchuan"))
		var t_tex: Texture2D = _assets.get_ship_texture(t_stype)
		var t_scale: float = player_scale if t_is_p else ai_scale
		var t_sz := Vector2(SHIP_BASE_PX * t_scale, SHIP_BASE_PX * t_scale)
		var t_rect := Rect2(t_pos - t_sz * 0.5, t_sz)
		_draw_ellipse_shadow(t_pos + Vector2(0.0, t_sz.y * 0.30), t_sz.x * 0.33, t_sz.y * 0.11, contact_shadow_c)
		if t_is_p:
			var active_ring_t: Texture2D = _assets.get_texture("Map_Node_Waypoint_Active")
			var r_sz := Vector2(t_sz.x * 1.15, t_sz.y * 1.15)
			draw_texture_rect(active_ring_t, Rect2(t_pos - r_sz * 0.5, r_sz), false, Color(0.95, 0.85, 0.65, 0.72))
			draw_texture_rect(t_tex, t_rect, false)
			_player_ship_hit_rects.append({"node_id": String(tr_d.get("to_node_id", "")), "fleet_id": t_fl.fleet_id, "rect": t_rect})
		elif t_is_h:
			draw_texture_rect(t_tex, t_rect, false, Color(0.92, 0.62, 0.56, 0.96))
		else:
			draw_texture_rect(t_tex, t_rect, false, Color(0.86, 0.84, 0.80, 0.92))

	# 3a-2. G9B 海寇巡弋徽章（僅限本號停泊港之風聲範圍，戰爭迷霧）與交戰中船隊標記
	for pp_v in _pirate_patrols:
		var pp: Dictionary = pp_v
		var pp_node: String = String(pp["node_id"])
		if not _node_positions.has(pp_node):
			continue
		_draw_pirate_patrol_badge(_node_positions[pp_node] as Vector2, "海寇（%d）" % int(pp["ship_count"]))
	var combat_tex: Texture2D = _assets.get_texture("UI_Icon_Fleet_Combat")
	if combat_tex != null:
		var cm_sz := Vector2(COMBAT_MARK_PX, COMBAT_MARK_PX)
		for cn_v in _combat_node_marks:
			var cn_pos: Vector2 = _node_positions.get(String(cn_v), Vector2.ZERO)
			draw_texture_rect(combat_tex, Rect2(cn_pos + Vector2(0.0, -COMBAT_MARK_OFFSET_Y_PX) - cm_sz * 0.5, cm_sz), false)
		for tr2_v in _sailing_track_fleets:
			var tr2: Dictionary = tr2_v as Dictionary
			var t2_fl: Fleet.FleetInstance = tr2.get("fleet", null) as Fleet.FleetInstance
			if t2_fl != null and t2_fl.in_combat and bool(tr2.get("is_player", false)):
				var t2_pos: Vector2 = tr2.get("pos", Vector2.ZERO)
				draw_texture_rect(combat_tex, Rect2(t2_pos + Vector2(0.0, -COMBAT_MARK_OFFSET_Y_PX) - cm_sz * 0.5, cm_sz), false)

	# 3b. 頂層總繪懸停港口的滑出雙翼籤條與中央名牌，確保不被鄰港船隊遮擋
	if not hovered_overlay.is_empty():
		var h_nid: String = String(hovered_overlay["nid"])
		var h_label: String = String(hovered_overlay["label_str"])
		var h_font: Font = hovered_overlay["font"] as Font
		var h_pos: Vector2 = hovered_overlay["pill_pos"]
		var h_sz: Vector2 = hovered_overlay["pill_sz"]
		var h_lit: bool = bool(hovered_overlay["is_lit"])
		var h_rect := Rect2(h_pos, h_sz)
		var ease_t: float = 1.0 if UIMotion.is_instant() else (1.0 - pow(1.0 - clampf(_hover_anim_t, 0.0, 1.0), 2.0))
		if ease_t > 0.02:
			var htags: Dictionary = get_port_hover_tags(h_nid)
			var d_txt: String = String(htags.get("depth_text", ""))
			var t_txt: String = String(htags.get("tax_text", ""))
			var wing_entry: Dictionary = _assets.asset_entry("UI_Badge_Port_Wing")
			var wing_tex: Texture2D = (
				_assets.get_prescaled_ui_texture("UI_Badge_Port_Wing", int(wing_entry["prescale_width"]), int(wing_entry["prescale_height"]))
				if wing_entry.has("prescale_width") else _assets.get_texture("UI_Badge_Port_Wing")
			)
			var wing_sm: Array = wing_entry.get("slice_margins", [16, 16, 11, 11])
			var w_ml: int = int(wing_sm[0]) if wing_sm.size() >= 2 else 16
			var w_mr: int = int(wing_sm[1]) if wing_sm.size() >= 2 else 16
			var wing_h: float = 23.0
			var wing_tint := Color(1.0, 1.0, 1.0, ease_t)
			var wing_shadow := Color(pill_shadow_c.r, pill_shadow_c.g, pill_shadow_c.b, pill_shadow_c.a * ease_t)
			var ivory_c: Color = Color(_assets.color_of("hud_text_ivory").r, _assets.color_of("hud_text_ivory").g, _assets.color_of("hud_text_ivory").b, ease_t)
			var gold_hi_c: Color = Color(_assets.color_of("hud_silver_gold").r, _assets.color_of("hud_silver_gold").g, _assets.color_of("hud_silver_gold").b, ease_t)

			var d_sz: Vector2 = _tb.bold_font().get_string_size(d_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12)
			var d_w: float = roundf(d_sz.x + 18.0)
			var d_target_x: float = h_pos.x - d_w - 2.0
			var d_start_x: float = h_pos.x - 4.0
			var d_rect := Rect2(Vector2(roundf(lerpf(d_start_x, d_target_x, ease_t)), h_pos.y + 1.0), Vector2(d_w, wing_h))
			draw_rect(Rect2(d_rect.position + Vector2(2.0, 2.0), d_rect.size), wing_shadow, true)
			_draw_h3slice_texture(wing_tex, d_rect, w_ml, w_mr, wing_tint)
			draw_string(_tb.bold_font(), d_rect.position + Vector2(roundf((d_w - d_sz.x) * 0.5), 16.0), d_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12, ivory_c)

			var t_sz: Vector2 = _tb.numeric_font().get_string_size(t_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12)
			var t_w: float = roundf(t_sz.x + 18.0)
			var t_target_x: float = h_pos.x + h_sz.x + 2.0
			var t_start_x: float = h_pos.x + h_sz.x - t_w + 4.0
			var t_rect := Rect2(Vector2(roundf(lerpf(t_start_x, t_target_x, ease_t)), h_pos.y + 1.0), Vector2(t_w, wing_h))
			draw_rect(Rect2(t_rect.position + Vector2(2.0, 2.0), t_rect.size), wing_shadow, true)
			_draw_h3slice_texture(wing_tex, t_rect, w_ml, w_mr, wing_tint)
			draw_string(_tb.numeric_font(), t_rect.position + Vector2(roundf((t_w - t_sz.x) * 0.5), 16.0), t_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12, gold_hi_c)

		draw_rect(Rect2(h_pos + Vector2(2.0, 3.0), h_sz), pill_shadow_c, true)
		draw_rect(h_rect, cart_sel_bg if h_lit else cart_bg, true)
		draw_rect(h_rect, cart_sel_bd if h_lit else cart_outer, false, 1.5)
		var h_inner := Rect2(h_pos + Vector2(2.0, 2.0), h_sz - Vector2(4.0, 4.0))
		draw_rect(h_inner, Color(0.56, 0.43, 0.22, 0.85) if h_lit else cart_inner, false, 1.0)
		draw_string(h_font, h_pos + Vector2(9.0, 18.0), h_label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_SIZE, cart_sel_fg if h_lit else ink_c)


func _draw_ellipse_shadow(center: Vector2, rx: float, ry: float, col: Color) -> void:
	const SEGMENTS: int = 18
	var pts := PackedVector2Array()
	pts.resize(SEGMENTS)
	for i in range(SEGMENTS):
		var ang: float = TAU * float(i) / float(SEGMENTS)
		pts[i] = center + Vector2(cos(ang) * rx, sin(ang) * ry)
	draw_colored_polygon(pts, col)

