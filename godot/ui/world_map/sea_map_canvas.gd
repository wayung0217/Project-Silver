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
const Fleet = preload("res://core/shipping/fleet.gd")

const WAYPOINT_BASE_PX: float = 84.0
const ACTIVE_RING_PX: float = 114.0
const PORT_MARKER_PX: float = 78.0
const SHIP_BASE_PX: float = 64.0
const BADGE_H_PX: float = 24.0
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
var _all_node_ids: PackedStringArray = PackedStringArray()

var _selected_node_id: String = ""
var _calibration_mode: bool = false
var _fleet_groups: Dictionary = {}
var _highlighted_route: PackedStringArray = PackedStringArray()
var _highlighted_is_active: bool = false
var _badge_hit_rects: Array = []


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
	var all_arr: Array = []
	_node_positions.clear()
	for n_v in wm.get("nodes", []):
		var n: Dictionary = n_v
		var nid: String = String(n["node_id"])
		all_arr.append(nid)
		if String(n.get("node_type", "")) == "port":
			p_arr.append(nid)
		_node_positions[nid] = _session.node_pixel_pos(nid)
	_port_ids = PackedStringArray(p_arr)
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
	queue_redraw()


func set_selected_node(node_id: String) -> void:
	_selected_node_id = node_id
	queue_redraw()


func selected_node_id() -> String:
	return _selected_node_id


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


func find_badge_at_pos(world_pos: Vector2) -> Dictionary:
	for rec_v in _badge_hit_rects:
		var rec: Dictionary = rec_v
		var r: Rect2 = rec["rect"] as Rect2
		if r.has_point(world_pos):
			return rec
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


func _draw() -> void:
	if _assets == null or _session == null or not _session.is_ready():
		return
	_badge_hit_rects.clear()
	var lay: Dictionary = _session.layout()
	var map_w: float = float(int(lay.get("map_width", 3200)))
	var map_h: float = float(int(lay.get("map_height", 2400)))

	# 1. 古海圖宣紙底板
	var map_tex: Texture2D = _assets.get_texture("Sea_Map_EastAsia_Base")
	draw_texture_rect(map_tex, Rect2(Vector2.ZERO, Vector2(map_w, map_h)), false)

	# 2. 海上航道連線
	var lane_col: Color = _assets.color_of("lane_line")
	var lane_hi: Color = _assets.color_of("lane_highlight")
	for edge_v in _lanes:
		var edge: Array = edge_v
		var u: String = String(edge[0])
		var v: String = String(edge[1])
		var pu: Vector2 = _node_positions.get(u, Vector2.ZERO)
		var pv: Vector2 = _node_positions.get(v, Vector2.ZERO)
		var is_sel_edge: bool = (_selected_node_id != "" and (u == _selected_node_id or v == _selected_node_id))
		var col: Color = lane_hi if is_sel_edge else Color(lane_col.r, lane_col.g, lane_col.b, 0.72)
		var width_px: float = 4.0 if is_sel_edge else 2.5
		draw_dashed_line(pu, pv, col, width_px, 14.0, true)

	# 2b. 高亮選定或啟航中航線
	if _highlighted_route.size() >= 2:
		var hl_col: Color = _assets.color_of("route_active") if _highlighted_is_active else _assets.color_of("route_preview")
		var glow_col := Color(hl_col.r, hl_col.g, hl_col.b, 0.28)
		for idx in range(_highlighted_route.size() - 1):
			var ru: String = String(_highlighted_route[idx])
			var rv: String = String(_highlighted_route[idx + 1])
			var rpu: Vector2 = _node_positions.get(ru, Vector2.ZERO)
			var rpv: Vector2 = _node_positions.get(rv, Vector2.ZERO)
			draw_line(rpu, rpv, glow_col, 12.0, true)
			draw_line(rpu, rpv, hl_col, 5.5, true)

	# 3. 逐節點繪製地標、環圈、船隊旗艦與堆疊籌碼
	var player_scale: float = float(int(lay.get("player_flagship_scale_percent", 115))) / 100.0
	var ai_scale: float = float(int(lay.get("ai_ship_scale_percent", 80))) / 100.0
	var ink_c: Color = _assets.color_of("charcoal_ink")
	var paper_c: Color = _assets.color_of("parchment_card")
	var gold_c: Color = _assets.color_of("bronze_gold")

	for nid_s in _all_node_ids:
		var nid: String = String(nid_s)
		var pos: Vector2 = _node_positions.get(nid, Vector2.ZERO)
		var is_port: bool = _session.is_port_node(nid)
		var is_selected: bool = (nid == _selected_node_id)
		var grp: Dictionary = _fleet_groups.get(nid, {"player_fleets": [], "merchant_fleets": [], "hostile_fleets": []})
		var p_fleets: Array = grp["player_fleets"]
		var m_fleets: Array = grp["merchant_fleets"]
		var h_fleets: Array = grp["hostile_fleets"]
		var has_player: bool = not p_fleets.is_empty()

		# (a) 航點底座／含我方羅盤外環（中空透明不遮地標與船）
		if has_player or is_selected:
			var active_ring: Texture2D = _assets.get_texture("Map_Node_Waypoint_Active")
			var ring_sz := Vector2(ACTIVE_RING_PX, ACTIVE_RING_PX)
			var ring_tint := Color(1.0, 1.0, 1.0, 1.0) if has_player else Color(0.95, 0.85, 0.65, 0.85)
			draw_texture_rect(active_ring, Rect2(pos - ring_sz * 0.5, ring_sz), false, ring_tint)
		elif not is_port:
			var norm_ring: Texture2D = _assets.get_texture("Map_Node_Waypoint_Normal")
			var nsz := Vector2(WAYPOINT_BASE_PX, WAYPOINT_BASE_PX)
			draw_texture_rect(norm_ring, Rect2(pos - nsz * 0.5, nsz), false)

		# (b) 港口 Lv1–Lv5 地標
		if is_port:
			var tier: int = _session.get_port_tier(nid)
			var port_tex: Texture2D = _assets.get_port_texture(tier)
			var psz := Vector2(PORT_MARKER_PX, PORT_MARKER_PX)
			var port_offset := Vector2(-20.0, -18.0) if has_player else Vector2(0.0, -4.0)
			draw_texture_rect(port_tex, Rect2(pos + port_offset - psz * 0.5, psz), false)

		# (c) 船隊渲染（玩家優先佔領節點中央並放大 115%，AI 僅於無我方時以 80% 略降飽和呈現 1 艘）
		if has_player:
			var extra_cnt: int = mini(MULTI_PLAYER_GHOST_LIMIT, p_fleets.size() - 1)
			for g_i in range(extra_cnt, 0, -1):
				var gfl: Fleet.FleetInstance = p_fleets[g_i]
				var g_stype: String = String(gfl.ships[0]["ship_type_id"])
				var g_tex: Texture2D = _assets.get_ship_texture(g_stype)
				var g_sz := Vector2(SHIP_BASE_PX * 0.72, SHIP_BASE_PX * 0.72)
				var g_pos := pos + Vector2(16.0 * float(g_i), -10.0 * float(g_i))
				draw_texture_rect(g_tex, Rect2(g_pos - g_sz * 0.5, g_sz), false, Color(1.0, 1.0, 1.0, 0.55))

			var flag_fl: Fleet.FleetInstance = p_fleets[0]
			var flag_stype: String = String(flag_fl.ships[0]["ship_type_id"])
			var flag_tex: Texture2D = _assets.get_ship_texture(flag_stype)
			var flag_sz := Vector2(SHIP_BASE_PX * player_scale, SHIP_BASE_PX * player_scale)
			draw_texture_rect(flag_tex, Rect2(pos - flag_sz * 0.5, flag_sz), false)
		elif not m_fleets.is_empty():
			var ai_fl: Fleet.FleetInstance = m_fleets[0]
			var ai_stype: String = String(ai_fl.ships[0]["ship_type_id"])
			var ai_tex: Texture2D = _assets.get_ship_texture(ai_stype)
			var ai_sz := Vector2(SHIP_BASE_PX * ai_scale, SHIP_BASE_PX * ai_scale)
			var ai_offset := Vector2(22.0, 8.0) if is_port else Vector2.ZERO
			draw_texture_rect(ai_tex, Rect2(pos + ai_offset - ai_sz * 0.5, ai_sz), false, Color(0.86, 0.84, 0.80, 0.92))

		# (d) 港名／航點銘牌
		var label_str: String = _session.node_name_zh(nid)
		if is_port:
			var lv: int = _session.get_port_tier(nid)
			label_str = "%s Lv%d" % [label_str, lv]
		var font: Font = _tb.bold_font() if is_port else _tb.body_font()
		var txt_sz: Vector2 = font.get_string_size(label_str, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_SIZE)
		var pill_sz := Vector2(txt_sz.x + 16.0, 24.0)
		var pill_pos := pos + Vector2(-pill_sz.x * 0.5, 40.0)
		draw_rect(Rect2(pill_pos, pill_sz), Color(paper_c.r, paper_c.g, paper_c.b, 0.92), true)
		draw_rect(Rect2(pill_pos, pill_sz), gold_c if is_selected else ink_c, false, 1.5)
		draw_string(font, pill_pos + Vector2(8.0, 18.0), label_str, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_SIZE, ink_c)

		# (e) 船隊堆疊籌碼 [我方 ×N] / [商 ×N] / [敵 ×N]
		var badges: Array = []
		if not p_fleets.is_empty():
			badges.append({"kind": "player", "tex": "UI_Badge_Fleet_Player", "text": "我方 ×%d" % p_fleets.size(), "fg": ink_c})
		if not m_fleets.is_empty():
			badges.append({"kind": "merchant", "tex": "UI_Badge_Fleet_Merchant", "text": "商 ×%d" % m_fleets.size(), "fg": paper_c})
		if not h_fleets.is_empty():
			badges.append({"kind": "hostile", "tex": "UI_Badge_Fleet_Hostile", "text": "敵 ×%d" % h_fleets.size(), "fg": paper_c})
		if not badges.is_empty():
			var badge_y: float = pill_pos.y + pill_sz.y + 4.0
			var total_bw: float = 0.0
			var bw_list: Array = []
			for b_v in badges:
				var bt: String = String((b_v as Dictionary)["text"])
				var b_tw: float = _tb.numeric_font().get_string_size(bt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, BADGE_FONT_SIZE).x
				var bw: float = maxf(60.0, b_tw + 16.0)
				bw_list.append(bw)
				total_bw += bw + 4.0
			total_bw -= 4.0
			var cur_bx: float = pos.x - total_bw * 0.5
			for b_idx in range(badges.size()):
				var bd: Dictionary = badges[b_idx]
				var bw: float = float(bw_list[b_idx])
				var b_rect := Rect2(Vector2(cur_bx, badge_y), Vector2(bw, BADGE_H_PX))
				draw_texture_rect(_assets.get_texture(String(bd["tex"])), b_rect, false)
				draw_string(
					_tb.numeric_font(),
					Vector2(cur_bx + 8.0, badge_y + 17.0),
					String(bd["text"]),
					HORIZONTAL_ALIGNMENT_LEFT,
					-1.0,
					BADGE_FONT_SIZE,
					bd["fg"] as Color
				)
				_badge_hit_rects.append({"node_id": nid, "kind": String(bd["kind"]), "rect": b_rect})
				cur_bx += bw + 4.0

		# (f) F12 座標校準框線
		if _calibration_mode:
			var cal_rect := Rect2(pos - Vector2(46.0, 46.0), Vector2(92.0, 92.0))
			draw_rect(cal_rect, _assets.color_of("vermilion_red"), false, 2.0)
