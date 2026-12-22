extends Control
## G13 自動循環航線「航圖選線」互動縮小海圖畫布。
## 重用 MAP_SEA_001（Sea_Map_EastAsia_Base）與 sea_map_layout.json 18 港座標等比縮放，
## 支援左鍵點擊港口追加下一站或選中既有站點，並即時繪製帶箭頭與圓標序號（①→②→③）的閉環連線。

signal port_add_requested(port_id: String)
signal stop_selected_on_map(stop_idx: int)

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")

const MAP_WIDTH_DEFAULT: float = 3200.0
const MAP_HEIGHT_DEFAULT: float = 2400.0
const PORT_HIT_RADIUS_PX: float = 20.0
const PORT_DOT_RADIUS_PX: float = 6.5
const PORT_DOT_SELECTED_PX: float = 9.0
const PORT_DOT_STOP_PX: float = 8.0
const LABEL_FONT_PX: int = 12
const BADGE_RADIUS_PX: float = 10.5
const BADGE_FONT_PX: int = 12
const ROUTE_LINE_WIDTH_PX: float = 2.6
const LANE_LINE_WIDTH_PX: float = 1.0
const ARROW_LEN_PX: float = 10.0
const ARROW_HALF_W_PX: float = 4.6
const LABEL_PAD_X_PX: float = 5.0
const LABEL_PAD_Y_PX: float = 2.0
const LABEL_OFFSET_Y_PX: float = 11.0
const SHALLOW_MARK_TEXT: String = "淺"

const CIRCLED_NUMS: PackedStringArray = [
	"①", "②", "③", "④", "⑤", "⑥", "⑦", "⑧", "⑨", "⑩",
	"⑪", "⑫", "⑬", "⑭", "⑮", "⑯", "⑰", "⑱", "⑲", "⑳",
]

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _session: GameSession = null

var _map_tex: Texture2D = null
var _map_w: float = MAP_WIDTH_DEFAULT
var _map_h: float = MAP_HEIGHT_DEFAULT
var _map_rect: Rect2 = Rect2()

var _port_nodes: Array = []
var _port_by_id: Dictionary = {}
var _node_positions: Dictionary = {}
var _lanes: Array = []

var _stop_port_ids: PackedStringArray = PackedStringArray()
var _route_legs: Array = []
var _selected_stop_idx: int = 0
var _hovered_port_id: String = ""
var _route_enabled: bool = false
var _last_ports_sig: String = ""


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder, p_session: GameSession) -> void:
	_assets = p_assets
	_tb = p_tb
	_session = p_session
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	if _assets != null:
		_map_tex = _assets.get_texture("Sea_Map_EastAsia_Base")
	sync_static_map()
	resized.connect(_recompute_map_rect)


func sync_static_map() -> void:
	if _session == null or not _session.is_ready():
		return
	var lay: Dictionary = _session.layout()
	_map_w = maxf(1.0, float(int(lay.get("map_width", int(MAP_WIDTH_DEFAULT)))))
	_map_h = maxf(1.0, float(int(lay.get("map_height", int(MAP_HEIGHT_DEFAULT)))))

	_port_nodes = _session.sea_map_port_nodes_for_autoroute()
	_port_by_id.clear()
	_node_positions.clear()
	var wm: Dictionary = _session.bundle().get("world_map", {}) as Dictionary
	for n_v in (wm.get("nodes", []) as Array):
		var n: Dictionary = n_v as Dictionary
		var nid: String = String(n.get("node_id", ""))
		if not nid.is_empty():
			_node_positions[nid] = _session.node_pixel_pos(nid)
	for p_v in _port_nodes:
		var p: Dictionary = p_v as Dictionary
		var pid: String = String(p.get("city_id", ""))
		_port_by_id[pid] = p
		_node_positions[pid] = p.get("pixel_pos", Vector2.ZERO)

	_lanes.clear()
	var seen: Dictionary = {}
	for l_v in (wm.get("lanes", []) as Array):
		var l: Dictionary = l_v as Dictionary
		var u: String = String(l.get("from_node_id", ""))
		var v: String = String(l.get("to_node_id", ""))
		var pk: String = "%s|%s" % [u, v] if u < v else "%s|%s" % [v, u]
		if seen.has(pk):
			continue
		seen[pk] = true
		_lanes.append([u, v])
	_recompute_map_rect()
	queue_redraw()


func set_route_state(stop_port_ids: PackedStringArray, route_legs: Array, selected_stop_idx: int, route_enabled: bool) -> void:
	_stop_port_ids = stop_port_ids.duplicate()
	_route_legs = route_legs.duplicate(true)
	_selected_stop_idx = selected_stop_idx
	_route_enabled = route_enabled
	if _session != null and _session.is_ready():
		var parts: PackedStringArray = PackedStringArray()
		for p_v in _port_nodes:
			var p: Dictionary = p_v as Dictionary
			var pid: String = String(p.get("city_id", ""))
			var hw: bool = _session.player_has_warehouse_at(pid)
			p["has_warehouse"] = hw
			parts.append("%s:%d" % [pid, 1 if hw else 0])
		_last_ports_sig = ",".join(parts)
	queue_redraw()


func _recompute_map_rect() -> void:
	var sz: Vector2 = size
	if sz.x <= 2.0 or sz.y <= 2.0:
		_map_rect = Rect2(Vector2.ZERO, sz)
		return
	var scale_f: float = minf(sz.x / _map_w, sz.y / _map_h)
	var draw_w: float = _map_w * scale_f
	var draw_h: float = _map_h * scale_f
	_map_rect = Rect2(Vector2((sz.x - draw_w) * 0.5, (sz.y - draw_h) * 0.5), Vector2(draw_w, draw_h))
	queue_redraw()


func map_to_local(map_pos: Vector2) -> Vector2:
	if _map_rect.size.x <= 1.0 or _map_rect.size.y <= 1.0:
		_recompute_map_rect()
	var sx: float = _map_rect.size.x / maxf(1.0, _map_w)
	var sy: float = _map_rect.size.y / maxf(1.0, _map_h)
	return Vector2(_map_rect.position.x + map_pos.x * sx, _map_rect.position.y + map_pos.y * sy)


func find_port_at_local_pos(local_pos: Vector2) -> String:
	var best_pid: String = ""
	var best_d2: float = PORT_HIT_RADIUS_PX * PORT_HIT_RADIUS_PX
	for p_v in _port_nodes:
		var p: Dictionary = p_v as Dictionary
		var pid: String = String(p.get("city_id", ""))
		var pt: Vector2 = map_to_local(p.get("pixel_pos", Vector2.ZERO))
		var d2: float = pt.distance_squared_to(local_pos)
		if d2 <= best_d2:
			best_d2 = d2
			best_pid = pid
	return best_pid


func click_port(port_id: String) -> String:
	if port_id.is_empty() or not _port_by_id.has(port_id):
		return "invalid"
	var existing_idx: int = -1
	for i in range(_stop_port_ids.size()):
		if _stop_port_ids[i] == port_id:
			existing_idx = i
			break
	AudioSvc.play_sfx_static("SFX_UI_Click")
	if existing_idx >= 0:
		stop_selected_on_map.emit(existing_idx)
		return "selected"
	port_add_requested.emit(port_id)
	return "added"


func get_port_ids() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for p_v in _port_nodes:
		out.append(String((p_v as Dictionary).get("city_id", "")))
	return out


func get_stop_port_ids() -> PackedStringArray:
	return _stop_port_ids.duplicate()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var mm: InputEventMouseMotion = event as InputEventMouseMotion
		var hov: String = find_port_at_local_pos(mm.position)
		if hov != _hovered_port_id:
			_hovered_port_id = hov
			if not hov.is_empty() and _port_by_id.has(hov):
				var pd: Dictionary = _port_by_id[hov] as Dictionary
				var depth_zh: String = "淺水港" if String(pd.get("harbor_depth", "shallow")) == "shallow" else "深水港"
				var wh_zh: String = " · 已設商棧" if bool(pd.get("has_warehouse", false)) else ""
				var st_idx: int = _stop_port_ids.find(hov)
				var act_zh: String = ("點擊選中第 %d 站" % (st_idx + 1)) if st_idx >= 0 else "點擊追加為下一站"
				tooltip_text = "%s（%s%s）— %s" % [String(pd.get("name_zh", hov)), depth_zh, wh_zh, act_zh]
			else:
				tooltip_text = "點擊港口追加站點，點擊已在航線內之港口可切換編輯"
			mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if not hov.is_empty() else Control.CURSOR_ARROW
			queue_redraw()
		return
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			var hit_pid: String = find_port_at_local_pos(mb.position)
			if not hit_pid.is_empty():
				click_port(hit_pid)
				accept_event()


func _stop_badge_text(idx: int) -> String:
	if idx >= 0 and idx < CIRCLED_NUMS.size():
		return CIRCLED_NUMS[idx]
	return str(idx + 1)


func _draw_arrow_head(tip: Vector2, dir: Vector2, col: Color) -> void:
	if dir.length_squared() <= 0.0001:
		return
	var u: Vector2 = dir.normalized()
	var n: Vector2 = Vector2(-u.y, u.x)
	var base: Vector2 = tip - u * ARROW_LEN_PX
	var pts := PackedVector2Array([
		tip,
		base + n * ARROW_HALF_W_PX,
		base - n * ARROW_HALF_W_PX,
	])
	draw_colored_polygon(pts, col)


func _draw() -> void:
	if _map_rect.size.x <= 2.0 or _map_rect.size.y <= 2.0:
		_recompute_map_rect()

	# 1. 海圖底板（等比內嵌於素雅宣紙底）
	draw_rect(Rect2(Vector2.ZERO, size), Color("#F5EFE2"), true)
	if _map_tex != null:
		draw_texture_rect(_map_tex, _map_rect, false)
	draw_rect(_map_rect, Color(0.42, 0.31, 0.20, 0.55), false, 1.5)

	# 2. 背景航道淡線
	var lane_col := Color(0.28, 0.22, 0.16, 0.26)
	for e_v in _lanes:
		var e: Array = e_v as Array
		var u: String = String(e[0])
		var v: String = String(e[1])
		if not _node_positions.has(u) or not _node_positions.has(v):
			continue
		var p1: Vector2 = map_to_local(_node_positions[u] as Vector2)
		var p2: Vector2 = map_to_local(_node_positions[v] as Vector2)
		draw_line(p1, p2, lane_col, LANE_LINE_WIDTH_PX, true)

	# 3. 循環航線閉環連線與方向箭頭
	var route_col: Color = Color("#1F5E46") if _route_enabled else Color("#8E4226")
	var route_glow := Color(route_col.r, route_col.g, route_col.b, 0.24)
	for leg_v in _route_legs:
		var leg: Array = []
		if leg_v is PackedStringArray:
			for s in (leg_v as PackedStringArray):
				leg.append(String(s))
		elif leg_v is Array:
			leg = leg_v as Array
		if leg.size() < 2:
			continue
		var pts := PackedVector2Array()
		for nid_v in leg:
			var nid: String = String(nid_v)
			if _node_positions.has(nid):
				pts.append(map_to_local(_node_positions[nid] as Vector2))
		if pts.size() < 2:
			continue
		draw_polyline(pts, route_glow, ROUTE_LINE_WIDTH_PX + 3.4, true)
		draw_polyline(pts, route_col, ROUTE_LINE_WIDTH_PX, true)
		# 於航段中點畫方向箭頭
		var total_len: float = 0.0
		for i in range(pts.size() - 1):
			total_len += pts[i].distance_to(pts[i + 1])
		var target_d: float = total_len * 0.56
		var acc_d: float = 0.0
		for i in range(pts.size() - 1):
			var seg_len: float = pts[i].distance_to(pts[i + 1])
			if acc_d + seg_len >= target_d and seg_len > 1.0:
				var frac: float = (target_d - acc_d) / seg_len
				var tip: Vector2 = pts[i].lerp(pts[i + 1], frac)
				_draw_arrow_head(tip, pts[i + 1] - pts[i], route_col)
				break
			acc_d += seg_len

	# 4. 建立每個港口對應的站點序號清單
	var stop_indices_by_port: Dictionary = {}
	for i in range(_stop_port_ids.size()):
		var spid: String = _stop_port_ids[i]
		if not stop_indices_by_port.has(spid):
			stop_indices_by_port[spid] = []
		(stop_indices_by_port[spid] as Array).append(i)

	var font: Font = _tb.bold_font() if _tb != null else ThemeDB.fallback_font
	var ink_dark := Color("#2B2623")
	var ink_sub := Color("#5C4938")
	var parchment_bg := Color(0.96, 0.94, 0.89, 0.92)
	var shallow_col := Color("#8A5418")
	var deep_col := Color("#2A4B5C")
	var active_gold := Color("#B8893A")

	# 5. 繪製 18 座港口點、淺水標記、站序圓標與中文港名
	for p_v in _port_nodes:
		var p: Dictionary = p_v as Dictionary
		var pid: String = String(p.get("city_id", ""))
		var nm: String = String(p.get("name_zh", pid))
		var is_shallow: bool = String(p.get("harbor_depth", "shallow")) == "shallow"
		var has_wh: bool = bool(p.get("has_warehouse", false))
		var is_hov: bool = (pid == _hovered_port_id)
		var idxs: Array = stop_indices_by_port.get(pid, []) as Array
		var in_route: bool = not idxs.is_empty()
		var is_sel_stop: bool = in_route and idxs.has(_selected_stop_idx)
		var pt: Vector2 = map_to_local(p.get("pixel_pos", Vector2.ZERO))

		if is_hov or is_sel_stop:
			draw_circle(pt, PORT_DOT_SELECTED_PX + 5.0, Color(active_gold.r, active_gold.g, active_gold.b, 0.35))

		if has_wh:
			draw_arc(pt, PORT_DOT_STOP_PX + 3.5, 0.0, TAU, 24, Color("#1F5E46"), 1.6, true)

		var dot_r: float = PORT_DOT_SELECTED_PX if is_sel_stop else (PORT_DOT_STOP_PX if in_route else PORT_DOT_RADIUS_PX)
		var dot_fill: Color = route_col if in_route else (shallow_col if is_shallow else deep_col)
		draw_circle(pt, dot_r + 1.4, Color("#F5EFE2"))
		draw_circle(pt, dot_r, dot_fill)

		if is_shallow:
			var sm_sz: Vector2 = font.get_string_size(SHALLOW_MARK_TEXT, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 10)
			var s_pos := Vector2(pt.x + dot_r + 2.0, pt.y - dot_r + 2.0)
			var s_rect := Rect2(s_pos - Vector2(2.0, sm_sz.y - 2.0), Vector2(sm_sz.x + 4.0, sm_sz.y + 1.0))
			draw_rect(s_rect, Color("#F5EFE2"), true)
			draw_rect(s_rect, shallow_col, false, 1.0)
			draw_string(font, s_pos, SHALLOW_MARK_TEXT, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 10, shallow_col)

		if in_route:
			var b_center := pt + Vector2(-dot_r - 3.0, -dot_r - 3.0)
			var badge_txt: String = _stop_badge_text(int(idxs[0]))
			if idxs.size() > 1:
				badge_txt = "%s+" % badge_txt
			draw_circle(b_center, BADGE_RADIUS_PX, active_gold if is_sel_stop else route_col)
			draw_arc(b_center, BADGE_RADIUS_PX, 0.0, TAU, 20, Color("#F5EFE2"), 1.3, true)
			var bt_sz: Vector2 = font.get_string_size(badge_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, BADGE_FONT_PX)
			draw_string(
				font,
				Vector2(b_center.x - bt_sz.x * 0.5, b_center.y + bt_sz.y * 0.30),
				badge_txt,
				HORIZONTAL_ALIGNMENT_LEFT,
				-1.0,
				BADGE_FONT_PX,
				Color("#F5EFE2")
			)

		# 中文港名暖宣紙底籤（確保對比度 >= 4.5:1）
		var t_sz: Vector2 = font.get_string_size(nm, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_PX)
		var pill_w: float = t_sz.x + LABEL_PAD_X_PX * 2.0
		var pill_h: float = t_sz.y + LABEL_PAD_Y_PX * 2.0
		var pill_x: float = clampf(pt.x - pill_w * 0.5, 2.0, maxf(2.0, size.x - pill_w - 2.0))
		var pill_y: float = clampf(pt.y + LABEL_OFFSET_Y_PX, 2.0, maxf(2.0, size.y - pill_h - 2.0))
		var pill_rect := Rect2(Vector2(pill_x, pill_y), Vector2(pill_w, pill_h))
		draw_rect(pill_rect, Color("#EFE3C8") if is_sel_stop else parchment_bg, true)
		draw_rect(pill_rect, active_gold if is_sel_stop else (route_col if in_route else Color(0.42, 0.32, 0.22, 0.45)), false, 1.2 if is_sel_stop else 0.9)
		draw_string(
			font,
			Vector2(pill_x + LABEL_PAD_X_PX, pill_y + LABEL_PAD_Y_PX + t_sz.y * 0.78),
			nm,
			HORIZONTAL_ALIGNMENT_LEFT,
			-1.0,
			LABEL_FONT_PX,
			ink_dark if (in_route or is_hov) else ink_sub
		)
