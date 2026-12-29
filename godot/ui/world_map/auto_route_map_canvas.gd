extends Control
## G13 自動循環航線「航圖選線」互動縮小海圖畫布。
## 重用 MAP_SEA_001（Sea_Map_EastAsia_Base）與 sea_map_layout.json 18 港座標等比縮放，
## 支援左鍵點擊港口追加下一站或選中既有站點，並即時繪製帶箭頭與圓標序號（①→②→③）的閉環連線。

signal port_add_requested(port_id: String)
signal stop_selected_on_map(stop_idx: int)
signal port_selected(port_id: String)

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const StrictJson = preload("res://core/io/strict_json.gd")

const PALETTE_CONFIG_PATH: String = "res://ui/config/ui_theme_palette.json"
const DEFAULT_HOME_PORT_PIN_KEY: String = "UI_Icon_HomePort_Pin"
const DEFAULT_HOME_PORT_PIN_ANCHOR_X: float = 64.0
const DEFAULT_HOME_PORT_PIN_ANCHOR_Y: float = 121.0
const DEFAULT_HOME_PORT_PIN_DISPLAY_PX: float = 44.0
const PORT_SELECT_TOP_PAD_PX: float = 14.0
const PORT_SELECT_BOTTOM_PAD_PX: float = 10.0
const PORT_SELECT_SIDE_PAD_PX: float = 8.0
const DIMMED_PORT_ALPHA: float = 0.34
const DIMMED_LABEL_ALPHA: float = 0.50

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

var _port_select_mode: bool = false
var _highlighted_port_ids: Dictionary = {}
var _selected_home_port_id: String = ""
var _pin_tex: Texture2D = null
var _pin_anchor: Vector2 = Vector2(DEFAULT_HOME_PORT_PIN_ANCHOR_X, DEFAULT_HOME_PORT_PIN_ANCHOR_Y)
var _pin_display_px: float = DEFAULT_HOME_PORT_PIN_DISPLAY_PX


func _load_home_port_pin_config() -> void:
	var pin_key: String = DEFAULT_HOME_PORT_PIN_KEY
	_pin_anchor = Vector2(DEFAULT_HOME_PORT_PIN_ANCHOR_X, DEFAULT_HOME_PORT_PIN_ANCHOR_Y)
	_pin_display_px = DEFAULT_HOME_PORT_PIN_DISPLAY_PX
	var f: FileAccess = FileAccess.open(PALETTE_CONFIG_PATH, FileAccess.READ)
	if f != null:
		var parsed: Dictionary = StrictJson.parse(f.get_as_text(), false)
		f.close()
		if bool(parsed.get("ok", false)) and parsed.get("value", null) is Dictionary:
			var cfg: Dictionary = parsed["value"] as Dictionary
			var cfg_key: String = String(cfg.get("home_port_pin_icon_key", DEFAULT_HOME_PORT_PIN_KEY)).strip_edges()
			if not cfg_key.is_empty():
				pin_key = cfg_key
			var anch_v: Variant = cfg.get("home_port_pin_anchor_px", null)
			if anch_v is Array and (anch_v as Array).size() >= 2:
				var anch_arr: Array = anch_v as Array
				_pin_anchor = Vector2(float(int(anch_arr[0])), float(int(anch_arr[1])))
			var disp_v: Variant = cfg.get("home_port_pin_display_size_px", null)
			if disp_v != null:
				_pin_display_px = maxf(16.0, float(int(disp_v)))
	if _assets != null:
		_pin_tex = _assets.get_texture(pin_key)


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder, p_session: GameSession) -> void:
	_assets = p_assets
	_tb = p_tb
	_session = p_session
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	if _assets != null:
		_map_tex = _assets.get_texture("Sea_Map_EastAsia_Base")
	_load_home_port_pin_config()
	sync_static_map()
	if not resized.is_connected(_recompute_map_rect):
		resized.connect(_recompute_map_rect)


## 供開局母港選擇等無即時 world() 情境使用之靜態海圖初始化入口（不影響既有自動航線 setup()）。
func setup_static_catalog(
		p_assets: AssetProvider,
		p_tb: ThemeBuilder,
		map_layout: Dictionary,
		world_map: Dictionary,
		port_nodes: Array) -> void:
	_assets = p_assets
	_tb = p_tb
	_session = null
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	if _assets != null:
		_map_tex = _assets.get_texture("Sea_Map_EastAsia_Base")
	_load_home_port_pin_config()

	_map_w = maxf(1.0, float(int(map_layout.get("map_width", int(MAP_WIDTH_DEFAULT)))))
	_map_h = maxf(1.0, float(int(map_layout.get("map_height", int(MAP_HEIGHT_DEFAULT)))))
	var layout_nodes: Dictionary = map_layout.get("nodes", {}) as Dictionary

	_node_positions.clear()
	for nid_v in layout_nodes:
		var nid: String = String(nid_v)
		var nd: Dictionary = layout_nodes[nid_v] as Dictionary
		_node_positions[nid] = Vector2(float(int(nd.get("x", 1600))), float(int(nd.get("y", 1200))))

	_port_nodes.clear()
	_port_by_id.clear()
	for p_v in port_nodes:
		var src: Dictionary = p_v as Dictionary
		var pid: String = String(src.get("city_id", ""))
		if pid.is_empty():
			continue
		var entry: Dictionary = src.duplicate(true)
		if not entry.has("pixel_pos"):
			entry["pixel_pos"] = _node_positions.get(pid, Vector2(_map_w * 0.5, _map_h * 0.5))
		_port_nodes.append(entry)
		_port_by_id[pid] = entry
		_node_positions[pid] = entry["pixel_pos"]

	_lanes.clear()
	var seen: Dictionary = {}
	for l_v in (world_map.get("lanes", []) as Array):
		var l: Dictionary = l_v as Dictionary
		var u: String = String(l.get("from_node_id", ""))
		var v: String = String(l.get("to_node_id", ""))
		var pk: String = "%s|%s" % [u, v] if u < v else "%s|%s" % [v, u]
		if seen.has(pk):
			continue
		seen[pk] = true
		_lanes.append([u, v])

	if not resized.is_connected(_recompute_map_rect):
		resized.connect(_recompute_map_rect)
	_recompute_map_rect()
	queue_redraw()


func set_port_select_mode(enabled: bool) -> void:
	_port_select_mode = enabled
	_recompute_map_rect()
	queue_redraw()


func set_highlighted_ports(port_ids: Array) -> void:
	_highlighted_port_ids.clear()
	for pid_v in port_ids:
		var pid: String = String(pid_v).strip_edges()
		if not pid.is_empty():
			_highlighted_port_ids[pid] = true
	queue_redraw()


func set_selected_home_port(port_id: String) -> void:
	_selected_home_port_id = port_id.strip_edges()
	queue_redraw()


func get_selected_home_port() -> String:
	return _selected_home_port_id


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


func set_port_specialties(spec_by_port: Dictionary) -> void:
	for p_v in _port_nodes:
		var p: Dictionary = p_v as Dictionary
		var pid: String = String(p.get("city_id", ""))
		if spec_by_port.has(pid):
			p["specialty_text_zh"] = String(spec_by_port[pid])
	queue_redraw()


func _specialty_text_for_port(pid: String, pd: Dictionary) -> String:
	var direct: String = String(pd.get("specialty_text_zh", "")).strip_edges()
	if not direct.is_empty():
		return direct
	var names_raw: Variant = pd.get("specialty_names_zh", null)
	if names_raw is Array:
		var psa := PackedStringArray()
		for nv in (names_raw as Array):
			var ns: String = String(nv).strip_edges()
			if not ns.is_empty():
				psa.append(ns)
		if not psa.is_empty():
			return "・".join(psa)
	var goods_raw: Variant = pd.get("specialty_goods", null)
	if goods_raw is Array:
		var gpsa := PackedStringArray()
		for gv in (goods_raw as Array):
			if gv is Dictionary:
				var gnm: String = String((gv as Dictionary).get("name_zh", "")).strip_edges()
				if not gnm.is_empty():
					gpsa.append(gnm)
		if not gpsa.is_empty():
			return "・".join(gpsa)
	if _session != null and _session.is_ready() and not pid.is_empty():
		var sum_arr: Array = _session.city_specialty_goods_summary(pid)
		var spsa := PackedStringArray()
		for sv in sum_arr:
			if sv is Dictionary:
				var snm: String = String((sv as Dictionary).get("name_zh", "")).strip_edges()
				if not snm.is_empty():
					spsa.append(snm)
		if not spsa.is_empty():
			return "・".join(spsa)
	return "無"


func _recompute_map_rect() -> void:
	var sz: Vector2 = size
	if sz.x <= 2.0 or sz.y <= 2.0:
		_map_rect = Rect2(Vector2.ZERO, sz)
		return
	var pad_x: float = PORT_SELECT_SIDE_PAD_PX if _port_select_mode else 0.0
	var pad_top: float = PORT_SELECT_TOP_PAD_PX if _port_select_mode else 0.0
	var pad_bot: float = PORT_SELECT_BOTTOM_PAD_PX if _port_select_mode else 0.0
	var avail_w: float = maxf(1.0, sz.x - pad_x * 2.0)
	var avail_h: float = maxf(1.0, sz.y - pad_top - pad_bot)
	var scale_f: float = minf(avail_w / _map_w, avail_h / _map_h)
	var draw_w: float = _map_w * scale_f
	var draw_h: float = _map_h * scale_f
	_map_rect = Rect2(
		Vector2(pad_x + (avail_w - draw_w) * 0.5, pad_top + (avail_h - draw_h) * 0.5),
		Vector2(draw_w, draw_h)
	)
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
	AudioSvc.play_sfx_static("SFX_UI_Click")
	if _port_select_mode:
		_selected_home_port_id = port_id
		queue_redraw()
		port_selected.emit(port_id)
		return "home_selected"
	var existing_idx: int = -1
	for i in range(_stop_port_ids.size()):
		if _stop_port_ids[i] == port_id:
			existing_idx = i
			break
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
				var spec_zh: String = _specialty_text_for_port(hov, pd)
				if _port_select_mode:
					var circle_zh: String = String(pd.get("trade_circle_name_zh", ""))
					var circle_part: String = ("・" + circle_zh) if not circle_zh.is_empty() else ""
					var status_zh: String = "目前選定開局母港" if hov == _selected_home_port_id else "點擊選為開局母港"
					tooltip_text = "%s（%s%s）　%s\n特產：%s" % [String(pd.get("name_zh", hov)), depth_zh, circle_part, status_zh, spec_zh]
				else:
					var wh_zh: String = "・已設商棧" if bool(pd.get("has_warehouse", false)) else ""
					var st_idx: int = _stop_port_ids.find(hov)
					var act_zh: String = ("點擊選中第 %d 站" % (st_idx + 1)) if st_idx >= 0 else "點擊追加為下一站"
					tooltip_text = "%s（%s%s）　%s\n特產：%s" % [String(pd.get("name_zh", hov)), depth_zh, wh_zh, act_zh, spec_zh]
			else:
				tooltip_text = "點擊海圖任一港口即可選定開局母港" if _port_select_mode else "點擊港口追加站點，點擊已在航線內之港口可切換編輯"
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


func _draw_home_port_pin(port_pt: Vector2) -> void:
	if _pin_tex == null:
		return
	var tex_sz: Vector2 = _pin_tex.get_size()
	if tex_sz.x <= 1.0 or tex_sz.y <= 1.0:
		return
	var scale_f: float = _pin_display_px / tex_sz.y
	var draw_sz := Vector2(tex_sz.x * scale_f, tex_sz.y * scale_f)
	var draw_pos := port_pt - Vector2(_pin_anchor.x * scale_f, _pin_anchor.y * scale_f)
	draw_texture_rect(_pin_tex, Rect2(draw_pos, draw_sz), false)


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

	var route_col: Color = Color("#1F5E46") if _route_enabled else Color("#8E4226")
	var stop_indices_by_port: Dictionary = {}

	if not _port_select_mode:
		# 3. 循環航線閉環連線與方向箭頭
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
	var has_filter: bool = _port_select_mode and (not _highlighted_port_ids.is_empty())
	var selected_pin_pt: Vector2 = Vector2.ZERO
	var draw_selected_pin: bool = false

	# 5. 繪製 18 座港口點、淺水標記、站序圓標與中文港名
	for p_v in _port_nodes:
		var p: Dictionary = p_v as Dictionary
		var pid: String = String(p.get("city_id", ""))
		var nm: String = String(p.get("name_zh", pid))
		var is_shallow: bool = String(p.get("harbor_depth", "shallow")) == "shallow"
		var has_wh: bool = (not _port_select_mode) and bool(p.get("has_warehouse", false))
		var is_hov: bool = (pid == _hovered_port_id)
		var is_home_sel: bool = _port_select_mode and (pid == _selected_home_port_id)
		var is_dimmed: bool = has_filter and (not _highlighted_port_ids.has(pid)) and (not is_home_sel) and (not is_hov)
		var idxs: Array = stop_indices_by_port.get(pid, []) as Array
		var in_route: bool = (not _port_select_mode) and (not idxs.is_empty())
		var is_sel_stop: bool = is_home_sel or (in_route and idxs.has(_selected_stop_idx))
		var pt: Vector2 = map_to_local(p.get("pixel_pos", Vector2.ZERO))
		var dot_alpha: float = DIMMED_PORT_ALPHA if is_dimmed else 1.0
		var lbl_alpha: float = DIMMED_LABEL_ALPHA if is_dimmed else 1.0

		if is_home_sel:
			selected_pin_pt = pt
			draw_selected_pin = true

		if is_hov or is_sel_stop:
			draw_circle(pt, PORT_DOT_SELECTED_PX + 5.0, Color(active_gold.r, active_gold.g, active_gold.b, 0.38 if is_home_sel else 0.35))

		if has_wh:
			draw_arc(pt, PORT_DOT_STOP_PX + 3.5, 0.0, TAU, 24, Color("#1F5E46"), 1.6, true)

		var dot_r: float = PORT_DOT_SELECTED_PX if is_sel_stop else (PORT_DOT_STOP_PX if in_route else PORT_DOT_RADIUS_PX)
		var dot_fill: Color = active_gold if is_home_sel else (route_col if in_route else (shallow_col if is_shallow else deep_col))
		var ring_col := Color(0.96, 0.94, 0.89, dot_alpha)
		var fill_col := Color(dot_fill.r, dot_fill.g, dot_fill.b, dot_alpha)
		draw_circle(pt, dot_r + 1.4, ring_col)
		draw_circle(pt, dot_r, fill_col)

		if is_shallow:
			var sm_sz: Vector2 = font.get_string_size(SHALLOW_MARK_TEXT, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 10)
			var s_pos := Vector2(pt.x + dot_r + 2.0, pt.y - dot_r + 2.0)
			var s_rect := Rect2(s_pos - Vector2(2.0, sm_sz.y - 2.0), Vector2(sm_sz.x + 4.0, sm_sz.y + 1.0))
			draw_rect(s_rect, Color(0.96, 0.94, 0.89, dot_alpha), true)
			draw_rect(s_rect, Color(shallow_col.r, shallow_col.g, shallow_col.b, dot_alpha), false, 1.0)
			draw_string(font, s_pos, SHALLOW_MARK_TEXT, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 10, Color(shallow_col.r, shallow_col.g, shallow_col.b, dot_alpha))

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
		var bg_base: Color = Color("#EFE3C8") if is_sel_stop else parchment_bg
		var brd_base: Color = active_gold if is_sel_stop else (route_col if in_route else Color(0.42, 0.32, 0.22, 0.45))
		var txt_base: Color = ink_dark if (in_route or is_hov or is_home_sel) else ink_sub
		draw_rect(pill_rect, Color(bg_base.r, bg_base.g, bg_base.b, bg_base.a * lbl_alpha), true)
		draw_rect(pill_rect, Color(brd_base.r, brd_base.g, brd_base.b, brd_base.a * lbl_alpha), false, 1.4 if is_sel_stop else 0.9)
		draw_string(
			font,
			Vector2(pill_x + LABEL_PAD_X_PX, pill_y + LABEL_PAD_Y_PX + t_sz.y * 0.78),
			nm,
			HORIZONTAL_ALIGNMENT_LEFT,
			-1.0,
			LABEL_FONT_PX,
			Color(txt_base.r, txt_base.g, txt_base.b, lbl_alpha)
		)

	# 6. 母港選擇模式：將青銅圖釘（UI_Icon_HomePort_Pin）針尖精準釘於選定母港上
	if draw_selected_pin:
		_draw_home_port_pin(selected_pin_pt)

	# 7. 頂層繪製懸停港（優先）之特產副籤，確保一眼鎖定特產港且不遮擋其餘港名
	var focus_pid: String = _hovered_port_id
	if not focus_pid.is_empty() and _port_by_id.has(focus_pid):
		var fpd: Dictionary = _port_by_id[focus_pid] as Dictionary
		var f_spec: String = _specialty_text_for_port(focus_pid, fpd)
		if not f_spec.is_empty() and f_spec != "無":
			var f_pt: Vector2 = map_to_local(fpd.get("pixel_pos", Vector2.ZERO))
			var f_nm: String = String(fpd.get("name_zh", focus_pid))
			var f_nm_sz: Vector2 = font.get_string_size(f_nm, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_PX)
			var f_nm_pill_h: float = f_nm_sz.y + LABEL_PAD_Y_PX * 2.0
			var f_nm_pill_y: float = clampf(f_pt.y + LABEL_OFFSET_Y_PX, 2.0, maxf(2.0, size.y - f_nm_pill_h - 2.0))
			var sp_lbl_txt: String = "特產：%s" % f_spec
			var sp_font_px: int = maxi(11, LABEL_FONT_PX - 1)
			var sp_sz: Vector2 = font.get_string_size(sp_lbl_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, sp_font_px)
			var sp_w: float = sp_sz.x + LABEL_PAD_X_PX * 2.0
			var sp_h: float = sp_sz.y + LABEL_PAD_Y_PX * 2.0
			var sp_x: float = clampf(f_pt.x - sp_w * 0.5, 2.0, maxf(2.0, size.x - sp_w - 2.0))
			var sp_y: float = f_nm_pill_y + f_nm_pill_h + 2.0
			if sp_y + sp_h > size.y - 2.0:
				sp_y = maxf(2.0, f_pt.y - PORT_DOT_SELECTED_PX - sp_h - 6.0)
			var sp_rect := Rect2(Vector2(sp_x, sp_y), Vector2(sp_w, sp_h))
			draw_rect(sp_rect, Color(0.95, 0.90, 0.78, 0.97), true)
			draw_rect(sp_rect, active_gold, false, 1.3)
			draw_string(
				font,
				Vector2(sp_x + LABEL_PAD_X_PX, sp_y + LABEL_PAD_Y_PX + sp_sz.y * 0.78),
				sp_lbl_txt,
				HORIZONTAL_ALIGNMENT_LEFT,
				-1.0,
				sp_font_px,
				ink_dark
			)

