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
const DEFAULT_PORT_MARKER_PX: float = 126.0
const DEFAULT_PORT_ACTIVE_RING_PX: float = 146.0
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
const HOVER_ICON_SCALE_GAIN: float = 0.12
const WARM_HALO_COLOR: Color = Color(0.969, 0.945, 0.890, 1.0)
const WARM_HALO_RADIUS_RATIO: float = 0.36
const BADGE_ROW_GAP_PX: float = 5.0
const BADGE_TRACK_GAP_PX: float = 5.0
const BADGE_ROW2_SLIDE_PX: float = 6.0
const BADGE_GAP_PX: float = 6.0
const PLAQUE_ICON_PX: float = 18.0
const PLAQUE_ICON_GAP_PX: float = 2.0
const DOCKED_FLAGSHIP_OFFSET: Vector2 = Vector2(34.0, 10.0)
const WAYPOINT_DOCKED_SHIP_OFFSET: Vector2 = Vector2(22.0, -4.0)
const WAYPOINT_DOCKED_MERCHANT_OFFSET: Vector2 = Vector2(20.0, 2.0)
const WAYPOINT_DOCKED_HOSTILE_OFFSET: Vector2 = Vector2(20.0, -2.0)
const HOVER_KEEP_HALF_W_PX: float = 120.0
const HOVER_KEEP_PAD_PX: float = 6.0
const URGENT_SEAL_HIT_PAD_PX: float = 4.0
const SAILING_INTERP_SEC: float = 0.18
const NODE_HIT_RADIUS_PX: float = 58.0
const MULTI_PLAYER_GHOST_LIMIT: int = 2
const LABEL_FONT_SIZE: int = 16
const BADGE_FONT_SIZE: int = 13

## G32B：活態海圖環境層與器物城名牌常數（數值主來源皆為 sea_map_layout.json，此處僅為缺鍵後備）
const WATER_SHADER_PATH: String = "res://ui/shaders/sea_map_water.gdshader"
const DEFAULT_CARTOUCHE_NORMAL_H_PX: float = 30.0
const DEFAULT_CARTOUCHE_SELECTED_H_PX: float = 34.0
const DEFAULT_CARTOUCHE_PAD_X_PX: float = 22.0
const DEFAULT_CARTOUCHE_MIN_W_PX: float = 84.0
const CARTOUCHE_SELECTED_EXTRA_PAD_X_PX: float = 12.0
const CARTOUCHE_NORMAL_TEXT_COLOR: Color = Color(0.141, 0.106, 0.086, 1.0)
const CARTOUCHE_FALLBACK_NORMAL_MARGINS: Array[int] = [87, 66, 87, 66]
const CARTOUCHE_FALLBACK_SELECTED_MARGINS: Array[int] = [93, 55, 93, 55]
const DEFAULT_AMBIENT_WATER_MAX_ALPHA_PERMILLE: int = 180
const DEFAULT_AMBIENT_WATER_WAVE_SPEED_PERMILLE: int = 260
const DEFAULT_AMBIENT_WATER_FLOW_SPEED_PERMILLE: int = 190
const DEFAULT_LANE_GLINT_SPEED_PX_PER_SEC: float = 34.0
const DEFAULT_LANE_GLINT_SPACING_PX: float = 180.0
const DEFAULT_LANE_GLINT_RADIUS_PX: float = 4.0
const DEFAULT_LANE_GLINT_ALPHA_PERMILLE: int = 420
const DEFAULT_CLOUD_WISP_COUNT: int = 3
const DEFAULT_CLOUD_SPEED_MIN_PX_PER_SEC: float = 8.0
const DEFAULT_CLOUD_SPEED_MAX_PX_PER_SEC: float = 16.0
const DEFAULT_CLOUD_ALPHA_MIN_PERMILLE: int = 220
const DEFAULT_CLOUD_ALPHA_MAX_PERMILLE: int = 320
const DEFAULT_CLOUD_SCALE_MIN_PERMILLE: int = 480
const DEFAULT_CLOUD_SCALE_MAX_PERMILLE: int = 760
const DEFAULT_SEAGULL_FLOCK_COUNT: int = 3
const DEFAULT_SEAGULL_FPS: float = 5.0
const DEFAULT_SEAGULL_SPEED_PX_PER_SEC: float = 26.0
const DEFAULT_SEAGULL_ALPHA_PERMILLE: int = 780
const DEFAULT_SEAGULL_DRAW_PX: float = 56.0
const DEFAULT_SHIP_WAKE_ALPHA_PERMILLE: int = 440
const DEFAULT_SHIP_WAKE_SCALE_PERMILLE: int = 560
const DEFAULT_SHIP_WATERLINE_OFFSET_PERMILLE: int = 280
const DEFAULT_SHIP_WAKE_STERN_OFFSET_PERMILLE: int = 180
const DEFAULT_SHIP_WAKE_ISO_Y_SCALE_PERMILLE: int = 760
const DEFAULT_SHIP_BOB_AMP_TENTHS_PX: float = 18.0
const DEFAULT_SHIP_BOB_SPEED_PERMILLE: int = 1800
const DEFAULT_SHIP_SWAY_DEG_TENTHS: float = 32.0
const DEFAULT_HARBOR_BEACON_FPS: float = 4.0
const DEFAULT_HARBOR_BEACON_SIZE_PX: float = 84.0
const DEFAULT_HARBOR_BEACON_ALPHA_PERMILLE: int = 520
const SHEET_2X2_CELL_PX: float = 512.0
const PROSPEROUS_BEACON_MIN_TIER: int = 3
const WAKE_DRAW_MULT: float = 1.65
## 實測 Map_VFX_Ship_Wake.png (1024×1024) V 形浪尖位於頂端 y=97（97/1024 ≈ 0.095）
const WAKE_TIP_TOP_RATIO: float = 0.095
const MOORED_RIPPLE_COLOR: Color = Color(0.92, 0.90, 0.82, 1.0)
const MOORED_RIPPLE_MAX_ALPHA: float = 0.34
const BEACON_OFFSET_NORM: Vector2 = Vector2(0.28, -0.26)
const VIEWPORT_CULL_PAD_PX: float = 120.0
const CLOUD_DRIFT_DIR: Vector2 = Vector2(0.86, 0.51)
## G34B M1：待發航線琥珀銅色虛線預覽常數
const QUEUED_ROUTE_COLOR: Color = Color(0.84, 0.56, 0.16, 0.90)
const QUEUED_ROUTE_GLOW_ALPHA: float = 0.22
const QUEUED_ROUTE_DASH_PX: float = 12.0
const QUEUED_ROUTE_GAP_PX: float = 8.0
const QUEUED_ROUTE_WIDTH_PX: float = 2.6
const QUEUED_ROUTE_GLOW_WIDTH_PX: float = 5.4
const QUEUED_PORT_RING_PX: float = 18.0
const QUEUED_RING_WIDTH_PX: float = 2.2
const QUEUED_RING_INNER_WIDTH_PX: float = 1.2

## 實測 Map_VFX_Cloud_Wisp.png（1024×1024）三朵獨立雲帶之精確裁切範圍
const CLOUD_BAND_REGIONS: Array[Rect2] = [
	Rect2(145.0, 92.0, 724.0, 249.0),
	Rect2(56.0, 395.0, 911.0, 248.0),
	Rect2(135.0, 659.0, 811.0, 295.0),
]

## 三朵流雲之海域初始錨點（避開香港開局視覺焦點）
const CLOUD_SEED_ANCHORS: Array[Vector2] = [
	Vector2(2040.0, 720.0),
	Vector2(1240.0, 1460.0),
	Vector2(1760.0, 1840.0),
]

## 三群海鷗沿岸盤旋錨點與橢圓半徑
const SEAGULL_ANCHORS: Array[Vector2] = [
	Vector2(1360.0, 975.0),
	Vector2(1775.0, 505.0),
	Vector2(1410.0, 1615.0),
]
const SEAGULL_ORBIT_RADII: Array[Vector2] = [
	Vector2(72.0, 48.0),
	Vector2(68.0, 46.0),
	Vector2(80.0, 52.0),
]

## 實測 Lv1..Lv5 港口地標 256×256 PNG 內實體建築視覺質心相對畫布中心 (128, 128) 之正規化偏移
const PORT_CENTROID_OFFSETS_NORM: Array[Vector2] = [
	Vector2(-0.0082, 0.0805),
	Vector2(-0.0203, 0.0617),
	Vector2(-0.0051, 0.0547),
	Vector2(-0.0250, 0.0422),
	Vector2(-0.0059, 0.0348),
]

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _session: GameSession = null

var _node_positions: Dictionary = {}
var _lanes: Array = []
var _port_ids: PackedStringArray = PackedStringArray()
var _waypoint_ids: PackedStringArray = PackedStringArray()
var _all_node_ids: PackedStringArray = PackedStringArray()

var _selected_node_id: String = ""
var _selected_fleet_id: String = ""
var _hovered_node_id: String = ""
var _hover_anim_t: float = 1.0
var _leaving_node_id: String = ""
var _leave_anim_t: float = 1.0
var _hover_keep_rect: Rect2 = Rect2()
var _urgent_seal_rects: Dictionary = {}
var _live_port_ids: Dictionary = {}
var _own_warehouse_port_ids: Dictionary = {}
var _governor_port_ids: Dictionary = {}
var _transient_node_id: String = ""
var _transient_timer: float = 0.0
var _calibration_mode: bool = false
var _fleet_groups: Dictionary = {}
var _sailing_track_fleets: Array = []
var _sailing_prev_pos: Dictionary = {}
var _sailing_curr_pos: Dictionary = {}
var _sailing_interp_t: float = 1.0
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

# G13 靜態貼圖快取與狀態簽章守門（消除每小時無謂重繪）
var _tex_map_base: Texture2D = null
var _tex_track_dot: Texture2D = null
var _tex_wp_normal: Texture2D = null
var _tex_wp_active: Texture2D = null
var _tex_icon_warehouse: Texture2D = null
var _tex_icon_urgent: Texture2D = null
var _tex_icon_governor: Texture2D = null
var _tex_cartouche_normal: Texture2D = null
var _tex_cartouche_selected: Texture2D = null
var _tex_cloud_wisp: Texture2D = null
var _tex_seagull_sheet: Texture2D = null
var _tex_ship_wake: Texture2D = null
var _tex_beacon_sheet: Texture2D = null
var _cart_normal_margins: Array[int] = [87, 66, 87, 66]
var _cart_selected_margins: Array[int] = [93, 55, 93, 55]
var _last_fleets_sig: String = ""

# G32B 活態海圖環境層與快取狀態
var _base_map_layer: TextureRect = null
var _ambient_layer: Control = null
var _water_overlay: TextureRect = null
var _water_material: ShaderMaterial = null
var _cloud_nodes: Array = []
var _cloud_meta: Array = []
var _seagull_nodes: Array = []
var _seagull_atlas_texes: Array = []
var _seagull_meta: Array = []
var _ambient_time: float = 0.0
var _ambient_was_live: bool = false
var _active_beacon_port_ids: PackedStringArray = PackedStringArray()
var _cached_port_marker_px: float = DEFAULT_PORT_MARKER_PX
var _cached_tier_scale_map: Dictionary = {}


func setup(p_assets: AssetProvider, p_tb: ThemeBuilder, p_session: GameSession) -> void:
	_assets = p_assets
	_tb = p_tb
	_session = p_session
	if _assets != null:
		_tex_map_base = _assets.get_texture("Sea_Map_EastAsia_Base")
		_tex_track_dot = _assets.get_texture("Map_Node_TrackPoint_Dot")
		_tex_wp_normal = _assets.get_texture("Map_Node_Waypoint_Normal")
		_tex_wp_active = _assets.get_texture("Map_Node_Waypoint_Active")
		_tex_icon_warehouse = _assets.get_texture("UI_Icon_City_Warehouse")
		_tex_icon_urgent = _assets.get_texture("UI_Icon_City_UrgentOrder")
		_tex_icon_governor = _assets.get_texture("UI_Icon_City_Governor")
		_tex_cartouche_normal = _assets.get_texture("UI_Map_Cartouche_Normal")
		_tex_cartouche_selected = _assets.get_texture("UI_Map_Cartouche_Selected")
		_tex_cloud_wisp = _assets.get_texture("Map_VFX_Cloud_Wisp")
		_tex_seagull_sheet = _assets.get_texture("Map_VFX_Seagull_Sheet")
		_tex_ship_wake = _assets.get_texture("Map_VFX_Ship_Wake")
		_tex_beacon_sheet = _assets.get_texture("Map_VFX_Harbor_Beacon")
		_cart_normal_margins = _read_frame_margins("UI_Map_Cartouche_Normal", CARTOUCHE_FALLBACK_NORMAL_MARGINS)
		_cart_selected_margins = _read_frame_margins("UI_Map_Cartouche_Selected", CARTOUCHE_FALLBACK_SELECTED_MARGINS)
	sync_from_session()


func _read_frame_margins(frame_key: String, fallback: Array[int]) -> Array[int]:
	var out: Array[int] = fallback.duplicate()
	if _assets == null:
		return out
	var spec: Dictionary = _assets.frame_spec(frame_key)
	var raw_v: Variant = spec.get("texture_margin", null)
	if raw_v is Array and (raw_v as Array).size() >= 4:
		var arr: Array = raw_v as Array
		for i in range(4):
			out[i] = int(arr[i])
	return out


func _ensure_map_layers() -> void:
	if _session == null or not _session.is_ready():
		return
	var lay: Dictionary = _session.layout()
	var map_w: float = float(int(lay.get("map_width", 3200)))
	var map_h: float = float(int(lay.get("map_height", 2400)))
	_cached_port_marker_px = float(int(lay.get("port_marker_px", int(DEFAULT_PORT_MARKER_PX))))
	_cached_tier_scale_map = lay.get("port_tier_scale_permille", {}) as Dictionary

	var map_tex: Texture2D = _tex_map_base
	if map_tex == null and _assets != null:
		map_tex = _assets.get_texture("Sea_Map_EastAsia_Base")

	if _base_map_layer == null:
		_base_map_layer = TextureRect.new()
		_base_map_layer.name = "SeaMapBaseLayer"
		_base_map_layer.z_index = -2
		_base_map_layer.z_as_relative = true
		_base_map_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_base_map_layer.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_base_map_layer.stretch_mode = TextureRect.STRETCH_SCALE
		_base_map_layer.add_to_group("ui_decorative")
		add_child(_base_map_layer)
	_base_map_layer.position = Vector2.ZERO
	_base_map_layer.size = Vector2(map_w, map_h)
	_base_map_layer.texture = map_tex

	if _ambient_layer == null:
		_ambient_layer = Control.new()
		_ambient_layer.name = "SeaMapAmbientLayer"
		_ambient_layer.z_index = -1
		_ambient_layer.z_as_relative = true
		_ambient_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_ambient_layer.clip_contents = true
		_ambient_layer.add_to_group("ui_decorative")
		add_child(_ambient_layer)
	_ambient_layer.position = Vector2.ZERO
	_ambient_layer.size = Vector2(map_w, map_h)

	if _water_overlay == null:
		_water_overlay = TextureRect.new()
		_water_overlay.name = "SeaMapWaterOverlay"
		_water_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_water_overlay.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_water_overlay.stretch_mode = TextureRect.STRETCH_SCALE
		_water_overlay.add_to_group("ui_decorative")
		var sh: Shader = ResourceLoader.load(WATER_SHADER_PATH) as Shader
		if sh != null:
			_water_material = ShaderMaterial.new()
			_water_material.shader = sh
			_water_overlay.material = _water_material
		_ambient_layer.add_child(_water_overlay)
	_water_overlay.position = Vector2.ZERO
	_water_overlay.size = Vector2(map_w, map_h)
	_water_overlay.texture = map_tex
	if _water_material != null:
		var max_a: float = float(int(lay.get("ambient_water_max_alpha_permille", DEFAULT_AMBIENT_WATER_MAX_ALPHA_PERMILLE))) / 1000.0
		var w_spd: float = float(int(lay.get("ambient_water_wave_speed_permille", DEFAULT_AMBIENT_WATER_WAVE_SPEED_PERMILLE))) / 1000.0
		var f_spd: float = float(int(lay.get("ambient_water_flow_speed_permille", DEFAULT_AMBIENT_WATER_FLOW_SPEED_PERMILLE))) / 1000.0
		_water_material.set_shader_parameter("u_max_alpha", max_a)
		_water_material.set_shader_parameter("u_wave_speed", w_spd)
		_water_material.set_shader_parameter("u_flow_speed", f_spd)
		_water_material.set_shader_parameter("u_map_size", Vector2(map_w, map_h))

	# 裁切並建立 3 朵流雲裝飾節點（各自取獨立雲帶子區域）
	var cloud_cnt: int = maxi(0, int(lay.get("cloud_wisp_count", DEFAULT_CLOUD_WISP_COUNT)))
	var c_spd_min: float = float(int(lay.get("cloud_speed_min_px_per_sec", int(DEFAULT_CLOUD_SPEED_MIN_PX_PER_SEC))))
	var c_spd_max: float = float(int(lay.get("cloud_speed_max_px_per_sec", int(DEFAULT_CLOUD_SPEED_MAX_PX_PER_SEC))))
	var c_a_min: float = float(int(lay.get("cloud_alpha_min_permille", DEFAULT_CLOUD_ALPHA_MIN_PERMILLE))) / 1000.0
	var c_a_max: float = float(int(lay.get("cloud_alpha_max_permille", DEFAULT_CLOUD_ALPHA_MAX_PERMILLE))) / 1000.0
	var c_s_min: float = float(int(lay.get("cloud_scale_min_permille", DEFAULT_CLOUD_SCALE_MIN_PERMILLE))) / 1000.0
	var c_s_max: float = float(int(lay.get("cloud_scale_max_permille", DEFAULT_CLOUD_SCALE_MAX_PERMILLE))) / 1000.0
	if _cloud_nodes.is_empty() and _tex_cloud_wisp != null and cloud_cnt > 0:
		for ci in range(cloud_cnt):
			var frac: float = float(ci) / float(maxi(1, cloud_cnt - 1)) if cloud_cnt > 1 else 0.5
			var band: Rect2 = CLOUD_BAND_REGIONS[ci % CLOUD_BAND_REGIONS.size()]
			var atex := AtlasTexture.new()
			atex.atlas = _tex_cloud_wisp
			atex.region = band
			var tr := TextureRect.new()
			tr.name = "CloudWisp_%d" % ci
			tr.texture = atex
			tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
			tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			tr.stretch_mode = TextureRect.STRETCH_SCALE
			var c_scale: float = lerpf(c_s_min, c_s_max, frac)
			var c_sz: Vector2 = band.size * c_scale
			tr.size = c_sz
			var c_alpha: float = lerpf(c_a_min, c_a_max, fmod(frac + 0.35, 1.0))
			tr.modulate = Color(1.0, 1.0, 1.0, c_alpha)
			tr.add_to_group("ui_decorative")
			_ambient_layer.add_child(tr)
			var anchor: Vector2 = CLOUD_SEED_ANCHORS[ci % CLOUD_SEED_ANCHORS.size()]
			var c_spd: float = lerpf(c_spd_min, c_spd_max, frac)
			_cloud_nodes.append(tr)
			_cloud_meta.append({"anchor": anchor, "speed": c_spd, "size": c_sz, "alpha": c_alpha})

	# 建立 3 群沿岸盤旋海鷗（2×2 序列圖）
	var gull_cnt: int = maxi(0, int(lay.get("seagull_flock_count", DEFAULT_SEAGULL_FLOCK_COUNT)))
	var gull_draw_px: float = float(int(lay.get("seagull_draw_px", int(DEFAULT_SEAGULL_DRAW_PX))))
	var gull_spd: float = float(int(lay.get("seagull_speed_px_per_sec", int(DEFAULT_SEAGULL_SPEED_PX_PER_SEC))))
	var gull_alpha: float = float(int(lay.get("seagull_alpha_permille", DEFAULT_SEAGULL_ALPHA_PERMILLE))) / 1000.0
	if _seagull_nodes.is_empty() and _tex_seagull_sheet != null and gull_cnt > 0:
		for gi in range(gull_cnt):
			var g_atex := AtlasTexture.new()
			g_atex.atlas = _tex_seagull_sheet
			g_atex.region = Rect2(0.0, 0.0, SHEET_2X2_CELL_PX, SHEET_2X2_CELL_PX)
			var g_tr := TextureRect.new()
			g_tr.name = "SeagullFlock_%d" % gi
			g_tr.texture = g_atex
			g_tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
			g_tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			g_tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			g_tr.size = Vector2(gull_draw_px, gull_draw_px)
			g_tr.modulate = Color(1.0, 1.0, 1.0, gull_alpha)
			g_tr.add_to_group("ui_decorative")
			_ambient_layer.add_child(g_tr)
			var g_anchor: Vector2 = SEAGULL_ANCHORS[gi % SEAGULL_ANCHORS.size()]
			var g_rad: Vector2 = SEAGULL_ORBIT_RADII[gi % SEAGULL_ORBIT_RADII.size()]
			var avg_r: float = maxf(16.0, (g_rad.x + g_rad.y) * 0.5)
			var omega: float = (gull_spd / avg_r) * (1.0 if (gi % 2 == 0) else -0.88)
			_seagull_nodes.append(g_tr)
			_seagull_atlas_texes.append(g_atex)
			_seagull_meta.append({
				"anchor": g_anchor,
				"radius": g_rad,
				"omega": omega,
				"phase": float(gi) * 2.094395,
				"size": Vector2(gull_draw_px, gull_draw_px),
			})


func _get_visible_world_rect() -> Rect2:
	var vp: Viewport = get_viewport()
	if vp == null:
		return Rect2()
	var vp_rect: Rect2 = vp.get_visible_rect()
	if vp_rect.size.x <= 0.0 or vp_rect.size.y <= 0.0:
		return Rect2()
	var inv_xf: Transform2D = get_canvas_transform().affine_inverse()
	var p0: Vector2 = inv_xf * vp_rect.position
	var p1: Vector2 = inv_xf * Vector2(vp_rect.end.x, vp_rect.position.y)
	var p2: Vector2 = inv_xf * Vector2(vp_rect.position.x, vp_rect.end.y)
	var p3: Vector2 = inv_xf * vp_rect.end
	var min_x: float = minf(minf(p0.x, p1.x), minf(p2.x, p3.x))
	var min_y: float = minf(minf(p0.y, p1.y), minf(p2.y, p3.y))
	var max_x: float = maxf(maxf(p0.x, p1.x), maxf(p2.x, p3.x))
	var max_y: float = maxf(maxf(p0.y, p1.y), maxf(p2.y, p3.y))
	return Rect2(Vector2(min_x, min_y), Vector2(max_x - min_x, max_y - min_y)).grow(VIEWPORT_CULL_PAD_PX)


func _update_ambient_layer() -> void:
	if _session == null or not _session.is_ready():
		return
	var lay: Dictionary = _session.layout()
	var map_w: float = float(int(lay.get("map_width", 3200)))
	var map_h: float = float(int(lay.get("map_height", 2400)))
	var instant: bool = UIMotion.is_instant()
	var t_eff: float = 0.0 if instant else _ambient_time
	if _water_material != null:
		_water_material.set_shader_parameter("u_time", t_eff)

	var gull_fps: float = float(int(lay.get("seagull_fps", int(DEFAULT_SEAGULL_FPS))))
	var cull_rect: Rect2 = Rect2() if instant else _get_visible_world_rect()
	var use_cull: bool = (not instant and cull_rect.size.x > 0.0 and cull_rect.size.y > 0.0)

	# 雲帶緩慢斜飄（環繞捲動）
	var drift_n: Vector2 = CLOUD_DRIFT_DIR.normalized()
	for ci in range(_cloud_nodes.size()):
		var c_tr: TextureRect = _cloud_nodes[ci] as TextureRect
		var cm: Dictionary = _cloud_meta[ci] as Dictionary
		var anchor: Vector2 = cm["anchor"] as Vector2
		var spd: float = float(cm["speed"])
		var c_sz: Vector2 = cm["size"] as Vector2
		var wrap_w: float = map_w + c_sz.x
		var wrap_h: float = map_h + c_sz.y
		var raw_pos: Vector2 = anchor + drift_n * (spd * t_eff)
		var wx: float = fposmod(raw_pos.x + c_sz.x * 0.5, wrap_w) - c_sz.x * 0.5
		var wy: float = fposmod(raw_pos.y + c_sz.y * 0.5, wrap_h) - c_sz.y * 0.5
		c_tr.position = Vector2(wx, wy)
		c_tr.visible = (not use_cull) or cull_rect.intersects(Rect2(c_tr.position, c_sz))

	# 海鷗沿岸盤旋與 2×2 揮翅格切換（instant_mode 鎖定第 0 格）
	for gi in range(_seagull_nodes.size()):
		var g_tr: TextureRect = _seagull_nodes[gi] as TextureRect
		var g_atex: AtlasTexture = _seagull_atlas_texes[gi] as AtlasTexture
		var gm: Dictionary = _seagull_meta[gi] as Dictionary
		var anchor_g: Vector2 = gm["anchor"] as Vector2
		var rad_g: Vector2 = gm["radius"] as Vector2
		var omega_g: float = float(gm["omega"])
		var phase_g: float = float(gm["phase"])
		var g_sz: Vector2 = gm["size"] as Vector2
		var ang: float = phase_g + omega_g * t_eff
		var center_g: Vector2 = anchor_g + Vector2(cos(ang) * rad_g.x, sin(ang) * rad_g.y)
		g_tr.position = center_g - g_sz * 0.5
		var vx: float = -sin(ang) * rad_g.x * omega_g
		g_tr.flip_h = (vx < 0.0)
		var frame_idx: int = 0 if instant else (int(floorf(t_eff * gull_fps + float(gi))) % 4)
		g_atex.region = Rect2(float(frame_idx % 2) * SHEET_2X2_CELL_PX, float(frame_idx / 2) * SHEET_2X2_CELL_PX, SHEET_2X2_CELL_PX, SHEET_2X2_CELL_PX)
		g_tr.visible = (not use_cull) or cull_rect.intersects(Rect2(g_tr.position, g_sz))


func _current_beacon_frame() -> int:
	if UIMotion.is_instant() or _session == null or not _session.is_ready():
		return 0
	var b_fps: float = float(int(_session.layout().get("harbor_beacon_fps", int(DEFAULT_HARBOR_BEACON_FPS))))
	return int(floorf(_ambient_time * maxf(0.1, b_fps))) % 4


func sync_from_session() -> void:
	if _session == null or not _session.is_ready():
		return
	_ensure_map_layers()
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

	_last_fleets_sig = ""
	refresh_fleets()
	_update_ambient_layer()


func _filter_docked_at_node(raw: Array, nid: String) -> Array:
	var out: Array = []
	for fl_v in raw:
		var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
		if fl != null and fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null and String(fl.current_port_id) == nid:
			out.append(fl)
	return out


func refresh_fleets() -> void:
	if _session == null or not _session.is_ready():
		return
	_fleet_groups = _session.docked_fleets_by_node()
	var next_sailing: Array = _session.sailing_fleets_track_positions()
	var next_curr: Dictionary = {}
	var next_prev: Dictionary = {}
	var moved_any: bool = false
	var sig_parts: PackedStringArray = PackedStringArray()
	for tr_v in next_sailing:
		var tr_d: Dictionary = tr_v as Dictionary
		var fid: String = String(tr_d.get("fleet_id", ""))
		var target_p: Vector2 = tr_d.get("pos", Vector2.ZERO)
		next_curr[fid] = target_p
		sig_parts.append("s:%s=%d,%d" % [fid, int(roundf(target_p.x)), int(roundf(target_p.y))])
		if _sailing_curr_pos.has(fid) and not UIMotion.is_instant():
			var old_p: Vector2 = _sailing_curr_pos[fid] as Vector2
			if old_p.distance_squared_to(target_p) > 0.25 and old_p.distance_squared_to(target_p) < 250000.0:
				next_prev[fid] = old_p
				moved_any = true
			else:
				next_prev[fid] = target_p
		else:
			next_prev[fid] = target_p
	_sailing_prev_pos = next_prev
	_sailing_curr_pos = next_curr
	_sailing_interp_t = 0.0 if (moved_any and not UIMotion.is_instant()) else 1.0
	_sailing_track_fleets = next_sailing
	for gnid_v in _fleet_groups.keys():
		var gnid: String = String(gnid_v)
		var g_d: Dictionary = _fleet_groups[gnid] as Dictionary
		var p_cnt: int = _filter_docked_at_node(g_d.get("player_fleets", []) as Array, gnid).size()
		var m_cnt: int = _filter_docked_at_node(g_d.get("merchant_fleets", []) as Array, gnid).size()
		var h_cnt: int = _filter_docked_at_node(g_d.get("hostile_fleets", []) as Array, gnid).size()
		sig_parts.append("g:%s=%d:%d:%d" % [gnid, p_cnt, m_cnt, h_cnt])
	_pirate_patrols = _session.visible_pirate_patrols()
	sig_parts.append("pi:%d" % _pirate_patrols.size())
	_combat_node_marks.clear()
	for fl_c_v in _session.all_player_fleets():
		var fl_c: Fleet.FleetInstance = fl_c_v
		if fl_c.in_combat and fl_c.status == Fleet.STATUS_DOCKED and fl_c.current_port_id != null:
			var cnid: String = String(fl_c.current_port_id)
			_combat_node_marks.append(cnid)
			sig_parts.append("c:" + cnid)
		if fl_c.status == Fleet.STATUS_DOCKED and not fl_c.queued_destination_id.is_empty():
			sig_parts.append("q:%s=%s:%s" % [fl_c.fleet_id, fl_c.queued_destination_id, ",".join(PackedStringArray(fl_c.queued_waypoints))])
	_urgent_port_ids.clear()
	_live_port_ids.clear()
	_own_warehouse_port_ids.clear()
	_governor_port_ids.clear()
	for pid_s in _port_ids:
		var pid: String = String(pid_s)
		if _session.port_has_active_buy_orders(pid):
			_urgent_port_ids[pid] = true
			sig_parts.append("u:" + pid)
		if _session.has_live_port_access(pid):
			_live_port_ids[pid] = true
			sig_parts.append("l:" + pid)
		if _session.player_has_warehouse_at(pid):
			_own_warehouse_port_ids[pid] = true
			sig_parts.append("w:" + pid)
		if _session.is_player_mayor_at(pid):
			_governor_port_ids[pid] = true
			sig_parts.append("m:" + pid)
	var new_sig: String = "|".join(sig_parts)
	if moved_any or new_sig != _last_fleets_sig:
		_last_fleets_sig = new_sig
		queue_redraw()


func set_selected_fleet(fleet_id: String) -> void:
	if _selected_fleet_id == fleet_id:
		return
	_selected_fleet_id = fleet_id
	queue_redraw()


func selected_fleet_id() -> String:
	return _selected_fleet_id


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
	var old_id: String = _hovered_node_id
	_hovered_node_id = node_id
	if not old_id.is_empty() and not UIMotion.is_instant() and _session != null and _session.is_port_node(old_id):
		_leaving_node_id = old_id
		_leave_anim_t = 0.0
	else:
		_leaving_node_id = ""
		_leave_anim_t = 1.0
	if node_id.is_empty():
		_hover_anim_t = 0.0
		_hover_keep_rect = Rect2()
	elif UIMotion.is_instant():
		_hover_anim_t = 1.0
	else:
		_hover_anim_t = 0.0
	if node_id == _leaving_node_id:
		_leaving_node_id = ""
	queue_redraw()


func _ease_out(lin_t: float) -> float:
	var c: float = clampf(lin_t, 0.0, 1.0)
	return 1.0 - pow(1.0 - c, 2.0)


## 港口圖示懸停強度（0..1，已套緩出曲線；離開時平滑回落）
func hover_strength_of(node_id: String) -> float:
	if node_id.is_empty():
		return 0.0
	if node_id == _hovered_node_id:
		return 1.0 if UIMotion.is_instant() else _ease_out(_hover_anim_t)
	if node_id == _leaving_node_id:
		return _ease_out(1.0 - _leave_anim_t)
	return 0.0


func find_urgent_seal_at_pos(world_pos: Vector2) -> String:
	for nid_v in _urgent_seal_rects.keys():
		var r: Rect2 = (_urgent_seal_rects[nid_v] as Rect2).grow(URGENT_SEAL_HIT_PAD_PX)
		if r.has_point(world_pos):
			return String(nid_v)
	return ""


func urgent_seal_rect_of(node_id: String) -> Rect2:
	return _urgent_seal_rects.get(node_id, Rect2()) as Rect2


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
	if not _leaving_node_id.is_empty():
		if UIMotion.is_instant():
			_leave_anim_t = 1.0
		else:
			_leave_anim_t = minf(1.0, _leave_anim_t + delta / HOVER_WING_ANIM_SEC)
		if _leave_anim_t >= 1.0:
			_leaving_node_id = ""
		dirty = true
	if _sailing_interp_t < 1.0:
		if UIMotion.is_instant():
			_sailing_interp_t = 1.0
		else:
			_sailing_interp_t = minf(1.0, _sailing_interp_t + delta / SAILING_INTERP_SEC)
		dirty = true

	if UIMotion.is_instant():
		if _ambient_time != 0.0 or _ambient_was_live:
			_ambient_time = 0.0
			_ambient_was_live = false
			_update_ambient_layer()
			dirty = true
	else:
		_ambient_time += maxf(0.0, delta)
		_ambient_was_live = true
		if visible:
			_update_ambient_layer()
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


func get_port_marker_px() -> float:
	if _session != null and _session.is_ready():
		return float(int(_session.layout().get("port_marker_px", int(DEFAULT_PORT_MARKER_PX))))
	return _cached_port_marker_px


func get_port_effective_px(port_id: String) -> float:
	var base_px: float = get_port_marker_px()
	if _session == null or not _session.is_ready():
		return base_px
	var tier: int = _session.get_port_tier(port_id)
	var scale_map: Dictionary = _session.layout().get("port_tier_scale_permille", _cached_tier_scale_map) as Dictionary
	var permille: int = int(scale_map.get(str(tier), 1000))
	return base_px * float(permille) / 1000.0


func get_cartouche_textures() -> Dictionary:
	return {
		"normal": _tex_cartouche_normal,
		"selected": _tex_cartouche_selected,
	}


func get_ambient_layer() -> Control:
	return _ambient_layer


func get_wing_effective_tax_enabled() -> bool:
	if _session == null or not _session.is_ready():
		return true
	return bool(_session.layout().get("wing_effective_tax_enabled", true))


func is_port_beacon_eligible(port_id: String) -> bool:
	if _session == null or not _session.is_ready() or not _session.is_port_node(port_id):
		return false
	# 資訊時效由資料橋接統一決定：僅在場或具實質情報且繁榮／急單港繪製航燈
	var known_obs: bool = (
		_live_port_ids.has(port_id)
		or _own_warehouse_port_ids.has(port_id)
		or _session.has_real_broker_intel(port_id)
	)
	if not known_obs:
		return false
	var tier: int = _session.get_port_tier(port_id)
	return (tier >= PROSPEROUS_BEACON_MIN_TIER) or _urgent_port_ids.has(port_id)


func get_active_beacon_port_ids() -> PackedStringArray:
	return _active_beacon_port_ids.duplicate()


func get_ambient_state() -> Dictionary:
	var cloud_positions: Array = []
	for c_v in _cloud_nodes:
		var c_tr: TextureRect = c_v as TextureRect
		cloud_positions.append(c_tr.position)
	var gull_states: Array = []
	for gi in range(_seagull_nodes.size()):
		var g_tr: TextureRect = _seagull_nodes[gi] as TextureRect
		var g_atex: AtlasTexture = _seagull_atlas_texes[gi] as AtlasTexture
		var f_col: int = int(roundf(g_atex.region.position.x / SHEET_2X2_CELL_PX))
		var f_row: int = int(roundf(g_atex.region.position.y / SHEET_2X2_CELL_PX))
		gull_states.append({
			"position": g_tr.position,
			"frame": f_row * 2 + f_col,
			"visible": g_tr.visible,
		})
	var sh_t: float = -1.0
	if _water_material != null:
		sh_t = float(_water_material.get_shader_parameter("u_time"))
	return {
		"time": _ambient_time,
		"water_shader_time": sh_t,
		"beacon_frame": _current_beacon_frame(),
		"clouds": cloud_positions,
		"seagulls": gull_states,
		"active_beacon_ports": _active_beacon_port_ids.duplicate(),
	}


func _clean_hover_text(raw: String) -> String:
	return raw.replace("/", "　").replace("／", "　").replace("|", "　").replace("｜", "　").replace("・", "、").replace("·", "　").replace("•", "　").strip_edges()


func get_port_hover_tags(port_id: String) -> Dictionary:
	if _session == null:
		return {}
	var hd: Dictionary = _session.build_sea_map_port_hover_data(port_id)
	if hd.is_empty():
		var depth: String = _session.city_harbor_depth(port_id)
		var base_fb: String = _session.city_trade_tax_text(port_id)
		var eff_fb: String = _session.city_effective_trade_tax_text(port_id)
		var use_eff_fb: bool = get_wing_effective_tax_enabled()
		return {
			"name_text": port_label_text(port_id),
			"depth_text": "深水" if depth == "deep" else "淺水",
			"tax_text": "稅 %s" % (eff_fb if use_eff_fb else base_fb),
			"effective_tax_text": eff_fb,
			"base_tax_text": base_fb,
			"known": true,
			"is_known": true,
			"is_live": false,
			"freshness_text": "開局快照",
			"specialty_text_zh": "無",
			"pop_total": 0,
			"pop_poor": 0,
			"pop_middle": 0,
			"pop_rich": 0,
			"pop_poor_pct": 0,
			"pop_middle_pct": 0,
			"pop_rich_pct": 0,
			"pop_breakdown_short_zh": "貧 0　中 0　富 0",
			"has_urgent": has_urgent_badge(port_id),
		}
	var use_eff: bool = get_wing_effective_tax_enabled()
	var base_tax_text: String = String(hd.get("base_tax_text", ""))
	var eff_tax_text: String = String(hd.get("effective_tax_text", base_tax_text))
	var chosen_tax: String = eff_tax_text if use_eff else base_tax_text
	return {
		"name_text": String(hd.get("name_zh", port_label_text(port_id))),
		"depth_text": _clean_hover_text(String(hd.get("depth_text", "淺水"))),
		"tax_text": "稅 %s" % _clean_hover_text(chosen_tax),
		"effective_tax_text": _clean_hover_text(eff_tax_text),
		"base_tax_text": _clean_hover_text(base_tax_text),
		"known": true,
		"is_known": true,
		"is_live": bool(hd.get("is_live", false)),
		"freshness_text": _clean_hover_text(String(hd.get("freshness_text", "開局快照"))),
		"specialty_text_zh": _clean_hover_text(String(hd.get("specialty_text_zh", "無"))),
		"pop_total": int(hd.get("pop_total", 0)),
		"pop_poor": int(hd.get("pop_poor", 0)),
		"pop_middle": int(hd.get("pop_middle", 0)),
		"pop_rich": int(hd.get("pop_rich", 0)),
		"pop_poor_pct": int(hd.get("pop_poor_pct", 0)),
		"pop_middle_pct": int(hd.get("pop_middle_pct", 0)),
		"pop_rich_pct": int(hd.get("pop_rich_pct", 0)),
		"pop_breakdown_short_zh": _clean_hover_text(String(hd.get("pop_breakdown_short_zh", "貧 0　中 0　富 0"))),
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
	var unchanged: bool = (enabled == _auto_route_enabled and stop_ports == _auto_route_stop_ports and norm_legs.size() == _auto_route_legs.size())
	if unchanged:
		for i in range(norm_legs.size()):
			if (norm_legs[i] as PackedStringArray) != (_auto_route_legs[i] as PackedStringArray):
				unchanged = false
				break
	if unchanged:
		return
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
	if not _hovered_node_id.is_empty() and _hover_keep_rect.size.x > 0.0 and _hover_keep_rect.has_point(world_pos):
		return _hovered_node_id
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


func _draw_pirate_patrol_badge(node_pos: Vector2, text: String, offset_y_px: float = PIRATE_BADGE_OFFSET_Y_PX) -> void:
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
	var rect := Rect2(Vector2(roundf(node_pos.x - bw * 0.5), roundf(node_pos.y - offset_y_px)), Vector2(bw, BADGE_HOSTILE_H_PX))
	_draw_h3slice_texture(tex, rect, ml, mr)
	draw_string(font, Vector2(rect.position.x + roundf((bw - tw) * 0.5), rect.position.y + roundf((BADGE_HOSTILE_H_PX + float(fs)) * 0.5 - 2.0)), text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs, _assets.color_of("hud_text_ivory"))


func get_sailing_track_fleets() -> Array:
	return _sailing_track_fleets.duplicate()


## 以等比縮放（s = target_h / tex_h）繪製器物 9-Slice 城名牌，確保左右耳飾與四角銅件絕不被硬擠變形
func _draw_cartouche_9slice(tex: Texture2D, rect: Rect2, margins: Array[int], tint: Color = Color(1.0, 1.0, 1.0, 1.0)) -> void:
	if tex == null or rect.size.x <= 0.0 or rect.size.y <= 0.0:
		return
	var tw: float = float(tex.get_width())
	var th: float = float(tex.get_height())
	if tw <= 0.0 or th <= 0.0:
		return
	var src_ml: float = clampf(float(margins[0]), 0.0, tw * 0.45)
	var src_mt: float = clampf(float(margins[1]), 0.0, th * 0.45)
	var src_mr: float = clampf(float(margins[2]), 0.0, tw * 0.45)
	var src_mb: float = clampf(float(margins[3]), 0.0, th * 0.45)
	var src_mw: float = maxf(1.0, tw - src_ml - src_mr)
	var src_mh: float = maxf(1.0, th - src_mt - src_mb)

	var s: float = rect.size.y / th
	var dst_l: float = minf(src_ml * s, rect.size.x * 0.45)
	var dst_r: float = minf(src_mr * s, rect.size.x * 0.45)
	var dst_mw: float = maxf(0.0, rect.size.x - dst_l - dst_r)
	var dst_t: float = minf(src_mt * s, rect.size.y * 0.45)
	var dst_b: float = minf(src_mb * s, rect.size.y * 0.45)
	var dst_mh: float = maxf(0.0, rect.size.y - dst_t - dst_b)

	var xs: Array[float] = [rect.position.x, rect.position.x + dst_l, rect.position.x + dst_l + dst_mw]
	var ws: Array[float] = [dst_l, dst_mw, dst_r]
	var ys: Array[float] = [rect.position.y, rect.position.y + dst_t, rect.position.y + dst_t + dst_mh]
	var hs: Array[float] = [dst_t, dst_mh, dst_b]
	var sxs: Array[float] = [0.0, src_ml, tw - src_mr]
	var sws: Array[float] = [src_ml, src_mw, src_mr]
	var sys: Array[float] = [0.0, src_mt, th - src_mb]
	var shs: Array[float] = [src_mt, src_mh, src_mb]

	for row in range(3):
		if hs[row] <= 0.01 or shs[row] <= 0.01:
			continue
		for col in range(3):
			if ws[col] <= 0.01 or sws[col] <= 0.01:
				continue
			draw_texture_rect_region(
				tex,
				Rect2(Vector2(xs[col], ys[row]), Vector2(ws[col], hs[row])),
				Rect2(Vector2(sxs[col], sys[row]), Vector2(sws[col], shs[row])),
				tint
			)


func _draw_centered_text(font: Font, rect: Rect2, text: String, font_size: int, color: Color) -> void:
	if font == null or text.is_empty():
		return
	var tw: float = font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x
	var asc: float = font.get_ascent(font_size)
	var desc: float = font.get_descent(font_size)
	var tx: float = roundf(rect.position.x + (rect.size.x - tw) * 0.5)
	var ty: float = roundf(rect.position.y + (rect.size.y - (asc + desc)) * 0.5 + asc)
	draw_string(font, Vector2(tx, ty), text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, color)


func _draw_lane_glints(poly: PackedVector2Array, speed: float, spacing: float, radius: float, col: Color, phase_seed: float) -> void:
	if poly.size() < 2 or spacing <= 1.0 or radius <= 0.1 or col.a <= 0.005:
		return
	var total_len: float = 0.0
	var seg_lens: PackedFloat32Array = PackedFloat32Array()
	seg_lens.resize(poly.size() - 1)
	for i in range(poly.size() - 1):
		var d: float = poly[i].distance_to(poly[i + 1])
		seg_lens[i] = d
		total_len += d
	if total_len < spacing * 0.5:
		return
	var t_eff: float = 0.0 if UIMotion.is_instant() else _ambient_time
	var dist: float = fposmod(t_eff * speed + phase_seed * spacing, spacing)
	var seg_i: int = 0
	var acc: float = 0.0
	var glow_col := Color(col.r, col.g, col.b, col.a * 0.35)
	while dist < total_len:
		while seg_i < seg_lens.size() - 1 and acc + seg_lens[seg_i] < dist:
			acc += seg_lens[seg_i]
			seg_i += 1
		var sl: float = maxf(0.001, seg_lens[seg_i])
		var k: float = clampf((dist - acc) / sl, 0.0, 1.0)
		var pt: Vector2 = poly[seg_i].lerp(poly[seg_i + 1], k)
		draw_circle(pt, radius * 1.9, glow_col)
		draw_circle(pt, radius * 0.85, col)
		dist += spacing


func _heading_dir_to_vec(heading_dir: String) -> Vector2:
	match heading_dir:
		"E":
			return Vector2(1.0, 0.0)
		"SE":
			return Vector2(0.7071, 0.7071)
		"S":
			return Vector2(0.0, 1.0)
		"SW":
			return Vector2(-0.7071, 0.7071)
		"W":
			return Vector2(-1.0, 0.0)
		"NW":
			return Vector2(-0.7071, -0.7071)
		"N":
			return Vector2(0.0, -1.0)
		"NE":
			return Vector2(0.7071, -0.7071)
	return Vector2(0.7071, 0.7071)


func _resolve_sailing_heading_vec(tr_d: Dictionary, target_p: Vector2, prev_p: Vector2) -> Vector2:
	var dv: Vector2 = target_p - prev_p
	if dv.length_squared() > 1.0:
		return dv.normalized()
	var u: String = String(tr_d.get("from_node_id", ""))
	var v: String = String(tr_d.get("to_node_id", ""))
	if _node_positions.has(u) and _node_positions.has(v):
		var seg_dv: Vector2 = (_node_positions[v] as Vector2) - (_node_positions[u] as Vector2)
		if seg_dv.length_squared() > 1.0:
			return seg_dv.normalized()
	return _heading_dir_to_vec(String(tr_d.get("heading_dir", "SE")))


func _ship_bob_offset(seed_key: String, amp_px: float, bob_speed: float) -> float:
	if UIMotion.is_instant() or amp_px <= 0.01:
		return 0.0
	var phase: float = float(absi(seed_key.hash()) % 628) * 0.01
	return sin(_ambient_time * bob_speed + phase) * amp_px


func _ship_sway_rad(seed_key: String, sway_rad: float, bob_speed: float) -> float:
	if UIMotion.is_instant() or sway_rad <= 0.0005:
		return 0.0
	var phase: float = float(absi(seed_key.hash()) % 628) * 0.01 + 1.15
	return sin(_ambient_time * bob_speed * 0.78 + phase) * sway_rad


func _draw_moored_ripple(center: Vector2, rx: float, ry: float, seed_key: String, bob_speed: float) -> void:
	var phase: float = float(absi(seed_key.hash()) % 628) * 0.01
	var wave: float = 0.0 if UIMotion.is_instant() else fposmod(_ambient_time * (bob_speed * 0.22) + phase * 0.16, 1.0)
	var expand: float = 1.0 + wave * 0.42
	var alpha: float = MOORED_RIPPLE_MAX_ALPHA * (1.0 - wave * 0.65)
	var col := Color(MOORED_RIPPLE_COLOR.r, MOORED_RIPPLE_COLOR.g, MOORED_RIPPLE_COLOR.b, alpha)
	const SEGMENTS: int = 20
	var pts := PackedVector2Array()
	pts.resize(SEGMENTS + 1)
	for i in range(SEGMENTS + 1):
		var ang: float = TAU * float(i) / float(SEGMENTS)
		pts[i] = center + Vector2(cos(ang) * rx * expand, sin(ang) * ry * expand)
	draw_polyline(pts, col, 1.4, true)


func _assemble_route_polyline(node_path: PackedStringArray) -> PackedVector2Array:
	var out := PackedVector2Array()
	if node_path.size() < 2 or _session == null:
		return out
	for idx in range(node_path.size() - 1):
		var ru: String = String(node_path[idx])
		var rv: String = String(node_path[idx + 1])
		var seg_pts: Array = _session.get_lane_track_points(ru, rv)
		var seg_poly := PackedVector2Array()
		if seg_pts.size() >= 2:
			for pt_v in seg_pts:
				if pt_v is Array and (pt_v as Array).size() >= 2:
					seg_poly.append(Vector2(float((pt_v as Array)[0]), float((pt_v as Array)[1])))
		if seg_poly.size() < 2:
			if _node_positions.has(ru) and _node_positions.has(rv):
				seg_poly.append(_node_positions[ru] as Vector2)
				seg_poly.append(_node_positions[rv] as Vector2)
		for si in range(seg_poly.size()):
			if idx > 0 and si == 0 and not out.is_empty():
				continue
			out.append(seg_poly[si])
	return out


func _draw_dashed_polyline(poly: PackedVector2Array, col: Color, width: float, dash_len: float, gap_len: float) -> void:
	if poly.size() < 2 or dash_len <= 0.5:
		return
	var step_len: float = dash_len + maxf(0.5, gap_len)
	var dist_acc: float = 0.0
	for i in range(poly.size() - 1):
		var p0: Vector2 = poly[i]
		var p1: Vector2 = poly[i + 1]
		var seg_len: float = p0.distance_to(p1)
		if seg_len <= 0.25:
			continue
		var local_d: float = 0.0
		while local_d < seg_len:
			var cycle_pos: float = fposmod(dist_acc + local_d, step_len)
			if cycle_pos < dash_len:
				var draw_rem: float = dash_len - cycle_pos
				var seg_end: float = minf(local_d + draw_rem, seg_len)
				var t0: float = local_d / seg_len
				var t1: float = seg_end / seg_len
				draw_line(p0.lerp(p1, t0), p0.lerp(p1, t1), col, width, true)
				local_d = seg_end
			else:
				var gap_rem: float = step_len - cycle_pos
				local_d += gap_rem
		dist_acc += seg_len


func _draw_ship_wake(
	base_pos: Vector2,
	ship_sz: Vector2,
	heading_vec: Vector2,
	wake_alpha: float,
	wake_scale: float,
	waterline_ratio: float,
	stern_ratio: float,
	iso_y_scale: float
) -> void:
	if _tex_ship_wake == null or wake_alpha <= 0.005:
		return
	var dir_n: Vector2 = heading_vec.normalized() if heading_vec.length_squared() > 0.0001 else Vector2(0.7071, 0.7071)
	# Map_VFX_Ship_Wake.png (1024×1024) V 形浪尖位於頂端 (512, 97)，朝向 -Y；
	# 以無浮沉海面吃水線中心為基準，沿 -dir_n 依等角 Y 壓縮偏移至船尾吃水線，再繞浪尖旋轉對準反航向。
	var waterline_center: Vector2 = base_pos + Vector2(0.0, ship_sz.y * waterline_ratio)
	var stern_offset := Vector2(-dir_n.x * ship_sz.x * stern_ratio, -dir_n.y * ship_sz.y * stern_ratio * iso_y_scale)
	var tip_pos: Vector2 = waterline_center + stern_offset
	var rot_ang: float = dir_n.angle() + PI * 0.5
	var w_sz: Vector2 = ship_sz * wake_scale * WAKE_DRAW_MULT
	var tip_top_px: float = w_sz.y * WAKE_TIP_TOP_RATIO
	draw_set_transform(tip_pos, rot_ang, Vector2.ONE)
	draw_texture_rect(_tex_ship_wake, Rect2(Vector2(-w_sz.x * 0.5, -tip_top_px), w_sz), false, Color(1.0, 1.0, 1.0, wake_alpha))
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


func _draw_harbor_beacon(port_pos: Vector2, port_eff_px: float, beacon_sz_px: float, beacon_alpha: float, frame_idx: int) -> void:
	if _tex_beacon_sheet == null or beacon_alpha <= 0.005:
		return
	var f_idx: int = clampi(frame_idx, 0, 3)
	var src := Rect2(float(f_idx % 2) * SHEET_2X2_CELL_PX, float(f_idx / 2) * SHEET_2X2_CELL_PX, SHEET_2X2_CELL_PX, SHEET_2X2_CELL_PX)
	var b_center: Vector2 = port_pos + BEACON_OFFSET_NORM * port_eff_px
	var b_sz := Vector2(beacon_sz_px, beacon_sz_px)
	draw_texture_rect_region(_tex_beacon_sheet, Rect2(b_center - b_sz * 0.5, b_sz), src, Color(1.0, 1.0, 1.0, beacon_alpha))


func _draw() -> void:
	if _assets == null or _session == null or not _session.is_ready():
		return
	_badge_hit_rects.clear()
	_player_ship_hit_rects.clear()
	_urgent_seal_rects.clear()
	_hover_keep_rect = Rect2()
	var lay: Dictionary = _session.layout()
	var map_w: float = float(int(lay.get("map_width", 3200)))
	var map_h: float = float(int(lay.get("map_height", 2400)))

	# 1. 古海圖宣紙底板（已掛載 SeaMapBaseLayer z=-2 時略過重複繪製，確保 SeaMapAmbientLayer 夾於底圖與航線之間）
	if _base_map_layer == null or _base_map_layer.texture == null:
		var map_tex: Texture2D = _tex_map_base if _tex_map_base != null else _assets.get_texture("Sea_Map_EastAsia_Base")
		draw_texture_rect(map_tex, Rect2(Vector2.ZERO, Vector2(map_w, map_h)), false)

	# 2. 手繪古海圖針路線（沿 track_points 貼水折線繪製；常態收細調淡退居背景引導層）
	var lane_alpha: float = float(int(lay.get("lane_alpha_pct", 34))) / 100.0
	var strait_alpha: float = float(int(lay.get("strait_alpha_pct", 48))) / 100.0
	var lane_wash_alpha: float = float(int(lay.get("lane_wash_alpha_pct", 10))) / 100.0
	var lane_w: float = float(int(lay.get("lane_width_tenths_px", 12))) / 10.0
	var strait_w: float = float(int(lay.get("strait_width_tenths_px", 15))) / 10.0
	var dot_px: float = float(int(lay.get("track_dot_px", 6)))
	var dot_active_px: float = float(int(lay.get("track_dot_active_px", 8)))
	var dot_alpha: float = float(int(lay.get("track_dot_alpha_pct", 42))) / 100.0
	var glint_speed: float = float(int(lay.get("lane_glint_speed_px_per_sec", int(DEFAULT_LANE_GLINT_SPEED_PX_PER_SEC))))
	var glint_spacing: float = float(int(lay.get("lane_glint_spacing_px", int(DEFAULT_LANE_GLINT_SPACING_PX))))
	var glint_radius: float = float(int(lay.get("lane_glint_radius_px", int(DEFAULT_LANE_GLINT_RADIUS_PX))))
	var glint_alpha: float = float(int(lay.get("lane_glint_alpha_permille", DEFAULT_LANE_GLINT_ALPHA_PERMILLE))) / 1000.0
	var wp_base_px: float = float(int(lay.get("waypoint_base_px", 50)))
	var wp_active_ring_px: float = float(int(lay.get("waypoint_active_ring_px", 72)))
	var wp_normal_alpha: float = float(int(lay.get("waypoint_normal_alpha_pct", 85))) / 100.0
	var wp_ring_clearance_px: float = float(int(lay.get("waypoint_ring_clearance_px", 8)))
	var wp_label_font_px: int = int(lay.get("waypoint_label_font_px", 13))
	var wp_label_h_px: float = float(int(lay.get("waypoint_label_height_px", 22)))
	var wp_label_pad_x_px: float = float(int(lay.get("waypoint_label_pad_x_px", 14)))
	var port_marker_px: float = float(int(lay.get("port_marker_px", int(DEFAULT_PORT_MARKER_PX))))
	var port_active_ring_px: float = float(int(lay.get("port_active_ring_px", int(DEFAULT_PORT_ACTIVE_RING_PX))))
	var tier_scale_map: Dictionary = lay.get("port_tier_scale_permille", {}) as Dictionary
	var port_label_font_px: int = int(lay.get("port_label_font_px", 16))
	var port_label_off_y: float = float(int(lay.get("port_label_offset_y_px", 46)))
	var cart_norm_h: float = float(int(lay.get("cartouche_normal_height_px", int(DEFAULT_CARTOUCHE_NORMAL_H_PX))))
	var cart_sel_h: float = float(int(lay.get("cartouche_selected_height_px", int(DEFAULT_CARTOUCHE_SELECTED_H_PX))))
	var cart_pad_x: float = float(int(lay.get("cartouche_pad_x_px", int(DEFAULT_CARTOUCHE_PAD_X_PX))))
	var cart_min_w: float = float(int(lay.get("cartouche_min_width_px", int(DEFAULT_CARTOUCHE_MIN_W_PX))))
	var ai_sailing_scale: float = float(int(lay.get("ai_sailing_scale_percent", 58))) / 100.0
	var wake_alpha: float = float(int(lay.get("ship_wake_alpha_permille", DEFAULT_SHIP_WAKE_ALPHA_PERMILLE))) / 1000.0
	var wake_scale: float = float(int(lay.get("ship_wake_scale_permille", DEFAULT_SHIP_WAKE_SCALE_PERMILLE))) / 1000.0
	var wake_waterline_ratio: float = float(int(lay.get("ship_waterline_offset_permille", DEFAULT_SHIP_WATERLINE_OFFSET_PERMILLE))) / 1000.0
	var wake_stern_ratio: float = float(int(lay.get("ship_wake_stern_offset_permille", DEFAULT_SHIP_WAKE_STERN_OFFSET_PERMILLE))) / 1000.0
	var wake_iso_y_scale: float = float(int(lay.get("ship_wake_iso_y_scale_permille", DEFAULT_SHIP_WAKE_ISO_Y_SCALE_PERMILLE))) / 1000.0
	var bob_amp_px: float = float(int(lay.get("ship_bob_amp_tenths_px", int(DEFAULT_SHIP_BOB_AMP_TENTHS_PX)))) / 10.0
	var bob_speed: float = float(int(lay.get("ship_bob_speed_permille", DEFAULT_SHIP_BOB_SPEED_PERMILLE))) / 1000.0
	var sway_rad: float = deg_to_rad(float(int(lay.get("ship_sway_deg_tenths", int(DEFAULT_SHIP_SWAY_DEG_TENTHS)))) / 10.0)
	var beacon_sz_px: float = float(int(lay.get("harbor_beacon_size_px", int(DEFAULT_HARBOR_BEACON_SIZE_PX))))
	var beacon_alpha: float = float(int(lay.get("harbor_beacon_alpha_permille", DEFAULT_HARBOR_BEACON_ALPHA_PERMILLE))) / 1000.0
	var beacon_frame: int = _current_beacon_frame()

	var lane_ink := Color(0.267, 0.204, 0.149, lane_alpha)
	var lane_wash := Color(0.431, 0.329, 0.212, lane_wash_alpha)
	var open_sea_ink := Color(0.240, 0.300, 0.340, lane_alpha)
	var strait_ink := Color(0.560, 0.210, 0.150, strait_alpha)
	var sel_ink: Color = _assets.color_of("bronze_gold")
	var glint_base: Color = _assets.color_of("bronze_bright")
	var glint_col := Color(lerpf(glint_base.r, 0.96, 0.35), lerpf(glint_base.g, 0.91, 0.35), lerpf(glint_base.b, 0.78, 0.35), glint_alpha)
	var trans_hi: Color = _assets.color_of("route_preview")
	var dot_tex: Texture2D = _tex_track_dot if _tex_track_dot != null else _assets.get_texture("Map_Node_TrackPoint_Dot")
	var dot_sz := Vector2(dot_px, dot_px)
	var dot_tint := Color(1.0, 1.0, 1.0, dot_alpha)
	var lane_idx: int = 0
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
			draw_polyline(poly, Color(trans_hi.r, trans_hi.g, trans_hi.b, 0.28), 5.0, true)
			draw_polyline(poly, trans_hi, 2.0, true)
		elif is_sel_edge:
			draw_polyline(poly, Color(sel_ink.r, sel_ink.g, sel_ink.b, 0.22), 4.0, true)
			draw_polyline(poly, sel_ink, 1.8, true)
		else:
			draw_polyline(poly, lane_wash, 2.6, true)
			draw_polyline(poly, base_col, strait_w if cat == "chokepoint_strait" else lane_w, true)
		# 低對比古金流光沿主航道緩慢流動
		_draw_lane_glints(poly, glint_speed, glint_spacing, glint_radius, glint_col, fmod(float(lane_idx) * 0.37, 1.0))
		lane_idx += 1
		# 繪製內部離散 TrackPoint 小航點（精緻針孔尺度退居背景引導層）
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

	# 2b. 高亮選定或啟航中航線（沉穩暗硃砂礦物紅實線沿 track_points ＋ 高亮步進航點）
	if _highlighted_route.size() >= 2:
		var hl_col: Color = _assets.color_of("cinnabar_route") if _highlighted_is_active else _assets.color_of("route_preview")
		var glow_col := Color(hl_col.r, hl_col.g, hl_col.b, 0.25)
		var dot_hi_sz := Vector2(dot_active_px, dot_active_px)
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
			if dot_tex != null and hpoly.size() > 2:
				for hpi in range(1, hpoly.size() - 1):
					draw_texture_rect(dot_tex, Rect2(hpoly[hpi] - dot_hi_sz * 0.5, dot_hi_sz), false, Color(1.0, 0.96, 0.88, 0.92))
		var ring_gold: Color = _assets.color_of("cartouche_sel_border")
		for idx_n in range(_highlighted_route.size()):
			var rn_id: String = String(_highlighted_route[idx_n])
			var rn_pos: Vector2 = _node_positions.get(rn_id, Vector2.ZERO)
			var rn_r: float = 14.0 if _session.is_port_node(rn_id) else (wp_base_px * 0.5 + 3.0)
			draw_arc(rn_pos, rn_r, 0.0, TAU, 24, hl_col, 2.0, true)
			draw_arc(rn_pos, rn_r + 2.0, 0.0, TAU, 24, Color(ring_gold.r, ring_gold.g, ring_gold.b, 0.72), 1.0, true)

	# 3. 逐節點繪製地標、環圈、水彩接觸影、船隊旗艦、器物城名牌與堆疊籌碼
	var player_scale: float = float(int(lay.get("player_flagship_scale_percent", 115))) / 100.0
	var ai_scale: float = float(int(lay.get("ai_ship_scale_percent", 80))) / 100.0
	var ink_c: Color = CARTOUCHE_NORMAL_TEXT_COLOR
	var cart_sel_fg: Color = _assets.color_of("cartouche_sel_fg")
	var seal_bg_c: Color = _assets.color_of("seal_vermilion_bg")
	var contact_shadow_c := Color(0.149, 0.118, 0.094, 0.24)
	var pill_shadow_c := Color(0.078, 0.059, 0.043, 0.35)

	var hovered_overlays: Array = []
	var beacon_drawn_arr: Array = []

	# G20 項目 3：金色十字羅盤框唯一專屬於「當前選中我方船隊之即時座標」；在航時絕不出現在起終港。
	var sel_fleet_obj: Fleet.FleetInstance = null
	var sel_fleet_docked_nid: String = ""
	var sel_fleet_is_sailing: bool = false
	if not _selected_fleet_id.is_empty():
		for pf_sel_v in _session.all_player_fleets():
			var pf_sel: Fleet.FleetInstance = pf_sel_v
			if pf_sel != null and pf_sel.fleet_id == _selected_fleet_id:
				sel_fleet_obj = pf_sel
				if pf_sel.status == Fleet.STATUS_DOCKED and pf_sel.current_port_id != null:
					sel_fleet_docked_nid = String(pf_sel.current_port_id)
				else:
					sel_fleet_is_sailing = true
				break

	# 2c. G34B M1：選中停泊我方船隊若已預約啟航（queued_destination_id != ""），繪製琥珀銅色虛線預覽航線與目標環圈
	if sel_fleet_obj != null and sel_fleet_obj.status == Fleet.STATUS_DOCKED and not sel_fleet_docked_nid.is_empty() and not sel_fleet_obj.queued_destination_id.is_empty():
		var q_dest_id: String = sel_fleet_obj.queued_destination_id
		var q_nodes: PackedStringArray = _session.preview_route_nodes(sel_fleet_docked_nid, q_dest_id, Array(sel_fleet_obj.queued_waypoints))
		if q_nodes.size() >= 2:
			var q_poly: PackedVector2Array = _assemble_route_polyline(q_nodes)
			if q_poly.size() >= 2:
				var q_glow := Color(QUEUED_ROUTE_COLOR.r, QUEUED_ROUTE_COLOR.g, QUEUED_ROUTE_COLOR.b, QUEUED_ROUTE_GLOW_ALPHA)
				_draw_dashed_polyline(q_poly, q_glow, QUEUED_ROUTE_GLOW_WIDTH_PX, QUEUED_ROUTE_DASH_PX, QUEUED_ROUTE_GAP_PX)
				_draw_dashed_polyline(q_poly, QUEUED_ROUTE_COLOR, QUEUED_ROUTE_WIDTH_PX, QUEUED_ROUTE_DASH_PX, QUEUED_ROUTE_GAP_PX)
				if _node_positions.has(q_dest_id):
					var q_end_pos: Vector2 = _node_positions[q_dest_id] as Vector2
					var q_r: float = QUEUED_PORT_RING_PX if _session.is_port_node(q_dest_id) else (wp_base_px * 0.5 + 5.0)
					draw_arc(q_end_pos, q_r, 0.0, TAU, 28, QUEUED_ROUTE_COLOR, QUEUED_RING_WIDTH_PX, true)
					draw_arc(q_end_pos, q_r + 3.5, 0.0, TAU, 28, Color(QUEUED_ROUTE_COLOR.r, QUEUED_ROUTE_COLOR.g, QUEUED_ROUTE_COLOR.b, 0.50), QUEUED_RING_INNER_WIDTH_PX, true)

	var route_dest_nid: String = String(_highlighted_route[_highlighted_route.size() - 1]) if _highlighted_route.size() >= 2 else ""

	for nid_s in _all_node_ids:
		var nid: String = String(nid_s)
		var pos: Vector2 = _node_positions.get(nid, Vector2.ZERO)
		var is_port: bool = _session.is_port_node(nid)
		var is_selected: bool = (nid == _selected_node_id)
		var is_hovered: bool = (nid == _hovered_node_id)
		var is_leaving: bool = (nid == _leaving_node_id)
		var is_route_dest: bool = (is_port and not route_dest_nid.is_empty() and nid == route_dest_nid)
		var hov_k: float = hover_strength_of(nid)
		var grp: Dictionary = _fleet_groups.get(nid, {"player_fleets": [], "merchant_fleets": [], "hostile_fleets": []})
		var p_fleets: Array = _filter_docked_at_node(grp.get("player_fleets", []) as Array, nid)
		var m_fleets: Array = _filter_docked_at_node(grp.get("merchant_fleets", []) as Array, nid)
		var h_fleets: Array = _filter_docked_at_node(grp.get("hostile_fleets", []) as Array, nid)
		var show_compass_ring: bool = (not sel_fleet_is_sailing and not sel_fleet_docked_nid.is_empty() and nid == sel_fleet_docked_nid)

		# (a) 要衝底圖永遠保留繪製；金色十字羅盤選框僅跟隨當前選中我方船隊即時位置
		if not is_port:
			var norm_ring: Texture2D = _tex_wp_normal if _tex_wp_normal != null else _assets.get_texture("Map_Node_Waypoint_Normal")
			var nsz := Vector2(wp_base_px, wp_base_px)
			var wp_alpha: float = 1.0 if (show_compass_ring or is_hovered or is_selected) else wp_normal_alpha
			draw_texture_rect(norm_ring, Rect2(pos - nsz * 0.5, nsz), false, Color(1.0, 1.0, 1.0, wp_alpha))
		if show_compass_ring:
			var active_ring: Texture2D = _tex_wp_active if _tex_wp_active != null else _assets.get_texture("Map_Node_Waypoint_Active")
			var ring_px: float = port_active_ring_px if is_port else wp_active_ring_px
			var ring_sz := Vector2(ring_px, ring_px)
			draw_texture_rect(active_ring, Rect2(pos - ring_sz * 0.5, ring_sz), false, Color(1.0, 0.94, 0.76, 0.96))

		# (b) 港口五階差異化高對比地標（port_marker_px × port_tier_scale_permille，視覺質心死鎖 pos）
		var port_eff_px: float = port_marker_px
		if is_port:
			var tier: int = _session.get_port_tier(nid)
			var tier_permille: int = int(tier_scale_map.get(str(tier), 1000))
			port_eff_px = port_marker_px * float(tier_permille) / 1000.0
			var port_tex: Texture2D = _assets.get_port_texture(tier)
			var psz := Vector2(port_eff_px, port_eff_px)
			var psz_s: Vector2 = psz * (1.0 + HOVER_ICON_SCALE_GAIN * hov_k)
			var c_idx: int = clampi(tier - 1, 0, PORT_CENTROID_OFFSETS_NORM.size() - 1)
			var c_off: Vector2 = PORT_CENTROID_OFFSETS_NORM[c_idx]
			var draw_center: Vector2 = pos - Vector2(c_off.x * psz_s.x, c_off.y * psz_s.y)
			_draw_warm_paper_halo(pos, psz_s.x * WARM_HALO_RADIUS_RATIO)
			_draw_ellipse_shadow(pos + Vector2(0.0, psz_s.y * 0.22), psz_s.x * 0.34, psz_s.y * 0.11, contact_shadow_c)
			draw_texture_rect(port_tex, Rect2(draw_center - psz_s * 0.5, psz_s), false)
			# 僅對符合條件之繁榮／急單港繪製航燈
			if is_port_beacon_eligible(nid):
				_draw_harbor_beacon(pos, psz_s.x, beacon_sz_px, beacon_alpha, beacon_frame)
				beacon_drawn_arr.append(nid)

		# (c) 停港／停泊要衝船隊渲染（微幅上下浮沉與淡墨波紋環，嚴格僅含 STATUS_DOCKED）
		if not p_fleets.is_empty():
			var extra_cnt: int = mini(MULTI_PLAYER_GHOST_LIMIT, p_fleets.size() - 1)
			var p_anchor: Vector2 = (pos + DOCKED_FLAGSHIP_OFFSET) if is_port else (pos + WAYPOINT_DOCKED_SHIP_OFFSET)
			for g_i in range(extra_cnt, 0, -1):
				var gfl: Fleet.FleetInstance = p_fleets[g_i]
				if gfl.ships.is_empty():
					continue
				var g_stype: String = String(gfl.ships[0]["ship_type_id"])
				var g_tex: Texture2D = _assets.get_ship_texture(g_stype)
				var g_sz := Vector2(SHIP_BASE_PX * 0.72, SHIP_BASE_PX * 0.72)
				var g_bob: float = _ship_bob_offset(gfl.fleet_id, bob_amp_px * 0.75, bob_speed)
				var g_pos := p_anchor + Vector2(14.0 * float(g_i), -10.0 * float(g_i) + g_bob)
				draw_texture_rect(g_tex, Rect2(g_pos - g_sz * 0.5, g_sz), false, Color(1.0, 1.0, 1.0, 0.55))

			var flag_fl: Fleet.FleetInstance = p_fleets[0]
			var flag_stype: String = String(flag_fl.ships[0]["ship_type_id"]) if not flag_fl.ships.is_empty() else "fuchuan"
			var flag_tex: Texture2D = _assets.get_ship_texture(flag_stype)
			var flag_sz := Vector2(SHIP_BASE_PX * player_scale, SHIP_BASE_PX * player_scale)
			var flag_bob: float = _ship_bob_offset(flag_fl.fleet_id, bob_amp_px, bob_speed)
			_draw_moored_ripple(p_anchor + Vector2(0.0, flag_sz.y * wake_waterline_ratio), flag_sz.x * 0.40, flag_sz.y * 0.14, flag_fl.fleet_id, bob_speed)
			_draw_ellipse_shadow(p_anchor + Vector2(0.0, flag_sz.y * 0.30), flag_sz.x * 0.34, flag_sz.y * 0.11, contact_shadow_c)
			var flag_rect := Rect2(p_anchor + Vector2(0.0, flag_bob) - flag_sz * 0.5, flag_sz)
			draw_texture_rect(flag_tex, flag_rect, false)
			_player_ship_hit_rects.append({"node_id": nid, "fleet_id": flag_fl.fleet_id, "rect": flag_rect})
		elif not m_fleets.is_empty():
			var ai_fl: Fleet.FleetInstance = m_fleets[0]
			var ai_stype: String = String(ai_fl.ships[0]["ship_type_id"]) if not ai_fl.ships.is_empty() else "fuchuan"
			var ai_tex: Texture2D = _assets.get_ship_texture(ai_stype)
			var ai_sz := Vector2(SHIP_BASE_PX * ai_scale, SHIP_BASE_PX * ai_scale)
			var ai_offset := Vector2(30.0, 12.0) if is_port else WAYPOINT_DOCKED_MERCHANT_OFFSET
			var ai_center: Vector2 = pos + ai_offset
			var ai_bob: float = _ship_bob_offset(ai_fl.fleet_id, bob_amp_px * 0.8, bob_speed)
			_draw_moored_ripple(ai_center + Vector2(0.0, ai_sz.y * wake_waterline_ratio), ai_sz.x * 0.36, ai_sz.y * 0.12, ai_fl.fleet_id, bob_speed)
			_draw_ellipse_shadow(ai_center + Vector2(0.0, ai_sz.y * 0.30), ai_sz.x * 0.32, ai_sz.y * 0.10, contact_shadow_c)
			draw_texture_rect(ai_tex, Rect2(ai_center + Vector2(0.0, ai_bob) - ai_sz * 0.5, ai_sz), false, Color(0.86, 0.84, 0.80, 0.92))
		elif not is_port and not h_fleets.is_empty():
			var ho_fl: Fleet.FleetInstance = h_fleets[0]
			var ho_stype: String = String(ho_fl.ships[0]["ship_type_id"]) if not ho_fl.ships.is_empty() else "fuchuan"
			var ho_tex: Texture2D = _assets.get_ship_texture(ho_stype)
			var ho_sz := Vector2(SHIP_BASE_PX * ai_scale, SHIP_BASE_PX * ai_scale)
			var ho_center: Vector2 = pos + WAYPOINT_DOCKED_HOSTILE_OFFSET
			var ho_bob: float = _ship_bob_offset(ho_fl.fleet_id, bob_amp_px * 0.8, bob_speed)
			_draw_moored_ripple(ho_center + Vector2(0.0, ho_sz.y * wake_waterline_ratio), ho_sz.x * 0.36, ho_sz.y * 0.12, ho_fl.fleet_id, bob_speed)
			_draw_ellipse_shadow(ho_center + Vector2(0.0, ho_sz.y * 0.30), ho_sz.x * 0.32, ho_sz.y * 0.10, contact_shadow_c)
			draw_texture_rect(ho_tex, Rect2(ho_center + Vector2(0.0, ho_bob) - ho_sz * 0.5, ho_sz), false, Color(0.95, 0.72, 0.66, 0.96))

		# (d) 器物 9-Slice 城名牌／要衝銘牌（狀態印章圖示掛載於城名木牌右上側）
		var label_str: String = _session.node_name_zh(nid)
		var font: Font = _tb.bold_font() if is_port else _tb.body_font()
		var lbl_fs: int = port_label_font_px if is_port else wp_label_font_px
		var txt_sz: Vector2 = font.get_string_size(label_str, HORIZONTAL_ALIGNMENT_LEFT, -1.0, lbl_fs)
		var is_lit: bool = (is_selected or is_hovered or is_route_dest)
		var pill_h: float = (cart_sel_h if is_lit else cart_norm_h) if is_port else wp_label_h_px
		var pill_w: float = (
			maxf(cart_min_w + (CARTOUCHE_SELECTED_EXTRA_PAD_X_PX if is_lit else 0.0), roundf(txt_sz.x + cart_pad_x + (CARTOUCHE_SELECTED_EXTRA_PAD_X_PX if is_lit else 0.0)))
			if is_port else roundf(txt_sz.x + wp_label_pad_x_px)
		)
		var pill_sz := Vector2(pill_w, pill_h)
		var wp_outer_r: float = (wp_active_ring_px if show_compass_ring else wp_base_px) * 0.5
		var p_label_y: float = roundf(pos.y + port_label_off_y + (port_eff_px - port_marker_px) * 0.25)
		var pill_y: float = p_label_y if is_port else roundf(pos.y + wp_outer_r + wp_ring_clearance_px)
		var pill_pos := Vector2(roundf(pos.x - pill_sz.x * 0.5), pill_y)
		var pill_rect := Rect2(pill_pos, pill_sz)

		if is_port and (is_hovered or is_leaving):
			hovered_overlays.append({
				"lin": (1.0 if UIMotion.is_instant() else _hover_anim_t) if is_hovered else (1.0 - _leave_anim_t),
				"nid": nid,
				"label_str": label_str,
				"font": font,
				"pill_pos": pill_pos,
				"pill_sz": pill_sz,
				"is_lit": is_lit,
				"lbl_fs": lbl_fs,
			})
		else:
			draw_rect(Rect2(pill_pos + Vector2(2.0, 2.0), pill_sz), pill_shadow_c, true)
			var c_tex: Texture2D = (_tex_cartouche_selected if is_lit else _tex_cartouche_normal)
			var c_margins: Array[int] = (_cart_selected_margins if is_lit else _cart_normal_margins)
			var c_tint: Color = Color(1.0, 1.0, 1.0, 1.0 if (is_port or is_lit) else 0.90)
			if c_tex != null:
				_draw_cartouche_9slice(c_tex, pill_rect, c_margins, c_tint)
			_draw_centered_text(font, pill_rect, label_str, lbl_fs, cart_sel_fg if is_lit else ink_c)
			if is_port:
				_draw_plaque_status_icons(nid, pill_rect, 1.0, pill_shadow_c)

		# (e) 動態緊湊垂直堆疊船牌（依 我方 → 商船 → 海寇 順序，僅渲染數量 > 0 且絕不留空白斷層）
		var ivory_fg: Color = _assets.color_of("hud_text_ivory")
		var gold_fg: Color = _assets.color_of("hud_silver_gold")
		var player_entry: Dictionary = {"kind": "player", "tex": "UI_Badge_Fleet_Player", "text": "我方（%d）" % p_fleets.size(), "fg": gold_fg, "h": BADGE_PLAYER_H_PX, "fs": 13, "bold": true}
		var merchant_entry: Dictionary = {"kind": "merchant", "tex": "UI_Badge_Fleet_Merchant", "text": "商船（%d）" % m_fleets.size(), "fg": ivory_fg, "h": BADGE_MERCHANT_H_PX, "fs": 12, "bold": false}
		var hostile_entry: Dictionary = {"kind": "hostile", "tex": "UI_Badge_Fleet_Hostile", "text": "海寇（%d）" % h_fleets.size(), "fg": ivory_fg, "h": BADGE_HOSTILE_H_PX, "fs": 13, "bold": true}
		var cur_top_y: float = roundf(pill_pos.y + pill_sz.y + BADGE_ROW_GAP_PX)
		if is_port:
			var stacked_rows: Array = []
			if not p_fleets.is_empty():
				stacked_rows.append({"entry": player_entry, "alpha": 1.0, "slide": 0.0, "hit": true})
			var row2_k: float = maxf(hov_k, 1.0 if is_selected else 0.0)
			if _live_port_ids.has(nid) and row2_k > 0.02:
				if not m_fleets.is_empty():
					stacked_rows.append({"entry": merchant_entry, "alpha": row2_k, "slide": (1.0 - row2_k) * -BADGE_ROW2_SLIDE_PX, "hit": row2_k >= 0.99})
				if not h_fleets.is_empty():
					stacked_rows.append({"entry": hostile_entry, "alpha": row2_k, "slide": (1.0 - row2_k) * -BADGE_ROW2_SLIDE_PX, "hit": row2_k >= 0.99})
			for sr_v in stacked_rows:
				var sr: Dictionary = sr_v as Dictionary
				var ent: Dictionary = sr["entry"] as Dictionary
				var rh: float = float(ent["h"])
				_draw_badge_row(nid, pos.x, [ent], roundf(cur_top_y + rh * 0.5) + float(sr["slide"]), float(sr["alpha"]), bool(sr["hit"]), pill_shadow_c)
				cur_top_y += rh + BADGE_TRACK_GAP_PX
			if is_hovered and not stacked_rows.is_empty():
				var keep_bottom: float = cur_top_y - BADGE_TRACK_GAP_PX + HOVER_KEEP_PAD_PX
				_hover_keep_rect = Rect2(Vector2(pos.x - HOVER_KEEP_HALF_W_PX, pill_pos.y - HOVER_KEEP_PAD_PX), Vector2(HOVER_KEEP_HALF_W_PX * 2.0, keep_bottom - pill_pos.y + HOVER_KEEP_PAD_PX))
		else:
			var wp_rows: Array = []
			if not p_fleets.is_empty():
				wp_rows.append(player_entry)
			if not m_fleets.is_empty() and (is_hovered or is_selected):
				wp_rows.append(merchant_entry)
			if not h_fleets.is_empty():
				wp_rows.append(hostile_entry)
			for wp_ent_v in wp_rows:
				var wp_ent: Dictionary = wp_ent_v as Dictionary
				var wrh: float = float(wp_ent["h"])
				_draw_badge_row(nid, pos.x, [wp_ent], roundf(cur_top_y + wrh * 0.5), 1.0, true, pill_shadow_c)
				cur_top_y += wrh + BADGE_TRACK_GAP_PX
			if is_hovered and not wp_rows.is_empty():
				var wp_keep_bottom: float = cur_top_y - BADGE_TRACK_GAP_PX + HOVER_KEEP_PAD_PX
				_hover_keep_rect = Rect2(Vector2(pos.x - HOVER_KEEP_HALF_W_PX, pill_pos.y - HOVER_KEEP_PAD_PX), Vector2(HOVER_KEEP_HALF_W_PX * 2.0, wp_keep_bottom - pill_pos.y + HOVER_KEEP_PAD_PX))

		# (f) F12 座標校準框線
		if _calibration_mode:
			var cal_rect := Rect2(pos - Vector2(46.0, 46.0), Vector2(92.0, 92.0))
			draw_rect(cal_rect, seal_bg_c, false, 2.0)

	_active_beacon_port_ids = PackedStringArray(beacon_drawn_arr)

	# 3a. 繪製在航船隊（層級高於針路／要衝／港口；航向尾浪＋微幅橫搖＋浮沉）
	var ai_sailing_buckets: Dictionary = {}
	var interp_k: float = 1.0 if UIMotion.is_instant() else clampf(_sailing_interp_t, 0.0, 1.0)
	for tr_v in _sailing_track_fleets:
		var tr_d: Dictionary = tr_v as Dictionary
		var t_fl: Fleet.FleetInstance = tr_d.get("fleet", null) as Fleet.FleetInstance
		if t_fl == null:
			continue
		var fid_t: String = String(tr_d.get("fleet_id", ""))
		var target_p: Vector2 = tr_d.get("pos", Vector2.ZERO)
		var prev_p: Vector2 = _sailing_prev_pos.get(fid_t, target_p) as Vector2
		var t_pos: Vector2 = prev_p.lerp(target_p, interp_k)
		var t_is_p: bool = bool(tr_d.get("is_player", false))
		var t_is_h: bool = bool(tr_d.get("is_hostile", false))
		if t_is_p:
			continue
		var h_vec: Vector2 = _resolve_sailing_heading_vec(tr_d, target_p, prev_p)
		var key_xy: String = "%d,%d,%s" % [int(roundf(t_pos.x)), int(roundf(t_pos.y)), "h" if t_is_h else "m"]
		if not ai_sailing_buckets.has(key_xy):
			ai_sailing_buckets[key_xy] = {
				"pos": t_pos,
				"fleet_id": fid_t,
				"is_hostile": t_is_h,
				"ship_type_id": String(tr_d.get("ship_type_id", "fuchuan")),
				"heading_dir": String(tr_d.get("heading_dir", "SE")),
				"heading_vec": h_vec,
				"count": 1,
			}
		else:
			var bk: Dictionary = ai_sailing_buckets[key_xy] as Dictionary
			bk["count"] = int(bk["count"]) + 1

	var flag_player_tex: Texture2D = _assets.get_texture("Naval_Flag_Player")
	var flag_merch_tex: Texture2D = _assets.get_texture("Naval_Flag_Merchant")
	var flag_pirate_tex: Texture2D = _assets.get_texture("Naval_Flag_Pirate")

	for bk_v in ai_sailing_buckets.values():
		var bk: Dictionary = bk_v as Dictionary
		var b_pos: Vector2 = bk["pos"] as Vector2
		var b_fid: String = String(bk.get("fleet_id", ""))
		var b_h: bool = bool(bk["is_hostile"])
		var b_stid: String = String(bk["ship_type_id"])
		var b_dir: String = String(bk.get("heading_dir", "SE"))
		var b_hvec: Vector2 = bk.get("heading_vec", Vector2(0.7071, 0.7071)) as Vector2
		var b_info: Dictionary = _assets.get_ship_layer_info(b_stid, b_dir, "combined")
		var b_tex: Texture2D = b_info.get("texture", null) as Texture2D
		var b_flip: bool = bool(b_info.get("flip_h", false))
		var b_cnt: int = int(bk["count"])
		var b_sz := Vector2(SHIP_BASE_PX * ai_sailing_scale, SHIP_BASE_PX * ai_sailing_scale)
		var b_bob: float = _ship_bob_offset(b_fid, bob_amp_px * 0.75, bob_speed)
		var b_sway: float = _ship_sway_rad(b_fid, sway_rad * 0.85, bob_speed)
		var b_draw_pos := b_pos + Vector2(0.0, b_bob)
		_draw_ship_wake(b_pos, b_sz, b_hvec, wake_alpha * 0.82, wake_scale, wake_waterline_ratio, wake_stern_ratio, wake_iso_y_scale)
		_draw_ellipse_shadow(b_pos + Vector2(0.0, b_sz.y * wake_waterline_ratio), b_sz.x * 0.30, b_sz.y * 0.10, contact_shadow_c)
		if b_tex != null:
			var b_tint: Color = Color(0.95, 0.72, 0.66, 0.96) if b_h else Color(0.90, 0.88, 0.84, 0.90)
			if b_flip or absf(b_sway) > 0.0005:
				draw_set_transform(b_draw_pos, b_sway, Vector2(-1.0 if b_flip else 1.0, 1.0))
				draw_texture_rect(b_tex, Rect2(-b_sz * 0.5, b_sz), false, b_tint)
				draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
			else:
				draw_texture_rect(b_tex, Rect2(b_draw_pos - b_sz * 0.5, b_sz), false, b_tint)
		var b_flag: Texture2D = flag_pirate_tex if b_h else flag_merch_tex
		if b_flag != null:
			var b_anc: Dictionary = _assets.get_ship_anchors(b_stid, b_dir)
			var b_ft: Variant = b_anc.get("flag_top", null)
			var bf_pos: Vector2 = b_draw_pos + Vector2(0.0, -b_sz.y * 0.32)
			if b_ft is Array and (b_ft as Array).size() >= 2:
				var fta: Array = b_ft as Array
				bf_pos = (b_draw_pos - b_sz * 0.5) + Vector2(float(fta[0]) * b_sz.x / 1024.0, float(fta[1]) * b_sz.y / 1024.0)
			var bf_sz := Vector2(12.0, 12.0)
			draw_texture_rect(b_flag, Rect2(bf_pos - Vector2(2.0, 9.0), bf_sz), false)
		if b_cnt > 1:
			var cnt_txt: String = "海寇（%d）" % b_cnt if b_h else "商船（%d）" % b_cnt
			var c_tw: float = _tb.numeric_font().get_string_size(cnt_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12).x
			var c_rect := Rect2(Vector2(roundf(b_pos.x - (c_tw + 10.0) * 0.5), roundf(b_pos.y + b_sz.y * 0.34)), Vector2(roundf(c_tw + 10.0), 17.0))
			draw_rect(c_rect, Color(0.14, 0.11, 0.09, 0.78), true)
			draw_string(_tb.numeric_font(), c_rect.position + Vector2(5.0, 13.0), cnt_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12, _assets.color_of("hud_text_ivory"))

	# 我方在航旗艦置於最上層（絕不被海港、要衝或散商遮蓋）
	for trp_v in _sailing_track_fleets:
		var trp: Dictionary = trp_v as Dictionary
		if not bool(trp.get("is_player", false)):
			continue
		var p_fl: Fleet.FleetInstance = trp.get("fleet", null) as Fleet.FleetInstance
		if p_fl == null:
			continue
		var fid_p: String = String(trp.get("fleet_id", ""))
		var target_pp: Vector2 = trp.get("pos", Vector2.ZERO)
		var prev_pp: Vector2 = _sailing_prev_pos.get(fid_p, target_pp) as Vector2
		var p_pos: Vector2 = prev_pp.lerp(target_pp, interp_k)
		var p_stid: String = String(trp.get("ship_type_id", "fuchuan"))
		var p_dir: String = String(trp.get("heading_dir", "SE"))
		var p_hvec: Vector2 = _resolve_sailing_heading_vec(trp, target_pp, prev_pp)
		var p_info: Dictionary = _assets.get_ship_layer_info(p_stid, p_dir, "combined")
		var p_tex: Texture2D = p_info.get("texture", null) as Texture2D
		var p_flip: bool = bool(p_info.get("flip_h", false))
		var p_sz := Vector2(SHIP_BASE_PX * player_scale, SHIP_BASE_PX * player_scale)
		var p_bob: float = _ship_bob_offset(fid_p, bob_amp_px, bob_speed)
		var p_sway: float = _ship_sway_rad(fid_p, sway_rad, bob_speed)
		var p_draw_pos := p_pos + Vector2(0.0, p_bob)
		var p_rect := Rect2(p_draw_pos - p_sz * 0.5, p_sz)
		_draw_ship_wake(p_pos, p_sz, p_hvec, wake_alpha, wake_scale, wake_waterline_ratio, wake_stern_ratio, wake_iso_y_scale)
		_draw_ellipse_shadow(p_pos + Vector2(0.0, p_sz.y * wake_waterline_ratio), p_sz.x * 0.34, p_sz.y * 0.11, contact_shadow_c)
		if fid_p == _selected_fleet_id:
			var active_ring_t: Texture2D = _tex_wp_active if _tex_wp_active != null else _assets.get_texture("Map_Node_Waypoint_Active")
			var r_sz := Vector2(p_sz.x * 1.25, p_sz.y * 1.25)
			draw_texture_rect(active_ring_t, Rect2(p_pos - r_sz * 0.5, r_sz), false, Color(1.0, 0.94, 0.76, 0.96))
		if p_tex != null:
			if p_flip or absf(p_sway) > 0.0005:
				draw_set_transform(p_draw_pos, p_sway, Vector2(-1.0 if p_flip else 1.0, 1.0))
				draw_texture_rect(p_tex, Rect2(-p_sz * 0.5, p_sz), false)
				draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
			else:
				draw_texture_rect(p_tex, p_rect, false)
		if flag_player_tex != null:
			var p_anc: Dictionary = _assets.get_ship_anchors(p_stid, p_dir)
			var p_ft: Variant = p_anc.get("flag_top", null)
			var pf_pos: Vector2 = p_draw_pos + Vector2(0.0, -p_sz.y * 0.34)
			if p_ft is Array and (p_ft as Array).size() >= 2:
				var pfta: Array = p_ft as Array
				pf_pos = p_rect.position + Vector2(float(pfta[0]) * p_sz.x / 1024.0, float(pfta[1]) * p_sz.y / 1024.0)
			var pf_sz := Vector2(14.0, 14.0)
			draw_texture_rect(flag_player_tex, Rect2(pf_pos - Vector2(2.0, 11.0), pf_sz), false)
		_player_ship_hit_rects.append({"node_id": String(trp.get("to_node_id", "")), "fleet_id": p_fl.fleet_id, "rect": p_rect})

	# 3a-2. G9B 海寇巡弋徽章（推離要衝選取環外徑至少 8px 淨空）與交戰中船隊標記
	for pp_v in _pirate_patrols:
		var pp: Dictionary = pp_v
		var pp_node: String = String(pp["node_id"])
		if not _node_positions.has(pp_node):
			continue
		var pp_is_sel: bool = (not sel_fleet_is_sailing and pp_node == sel_fleet_docked_nid)
		var pp_r: float = (wp_active_ring_px if pp_is_sel else wp_base_px) * 0.5
		_draw_pirate_patrol_badge(_node_positions[pp_node] as Vector2, "海寇（%d）" % int(pp["ship_count"]), pp_r + wp_ring_clearance_px + BADGE_HOSTILE_H_PX)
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

	# 3b. 頂層總繪懸停港口的滑出雙翼籤條與中央器物城名牌，確保不被鄰港船隊遮擋
	for hovered_overlay in hovered_overlays:
		var h_nid: String = String(hovered_overlay["nid"])
		var h_label: String = String(hovered_overlay["label_str"])
		var h_font: Font = hovered_overlay["font"] as Font
		var h_pos: Vector2 = hovered_overlay["pill_pos"]
		var h_sz: Vector2 = hovered_overlay["pill_sz"]
		var h_lit: bool = bool(hovered_overlay["is_lit"])
		var h_fs: int = int(hovered_overlay["lbl_fs"])
		var h_rect := Rect2(h_pos, h_sz)
		var ease_t: float = _ease_out(float(hovered_overlay["lin"]))
		var htags: Dictionary = get_port_hover_tags(h_nid)
		if ease_t > 0.02:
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
			var wing_y: float = h_pos.y + roundf((h_sz.y - wing_h) * 0.5)
			var wing_tint := Color(1.0, 1.0, 1.0, ease_t)
			var wing_shadow := Color(pill_shadow_c.r, pill_shadow_c.g, pill_shadow_c.b, pill_shadow_c.a * ease_t)
			var ivory_c: Color = Color(_assets.color_of("hud_text_ivory").r, _assets.color_of("hud_text_ivory").g, _assets.color_of("hud_text_ivory").b, ease_t)
			var gold_hi_c: Color = Color(_assets.color_of("hud_silver_gold").r, _assets.color_of("hud_silver_gold").g, _assets.color_of("hud_silver_gold").b, ease_t)

			var d_sz: Vector2 = _tb.bold_font().get_string_size(d_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12)
			var d_w: float = roundf(d_sz.x + 18.0)
			var d_target_x: float = h_pos.x - d_w - 2.0
			var d_start_x: float = h_pos.x - 4.0
			var d_rect := Rect2(Vector2(roundf(lerpf(d_start_x, d_target_x, ease_t)), wing_y), Vector2(d_w, wing_h))
			draw_rect(Rect2(d_rect.position + Vector2(2.0, 2.0), d_rect.size), wing_shadow, true)
			_draw_h3slice_texture(wing_tex, d_rect, w_ml, w_mr, wing_tint)
			_draw_centered_text(_tb.bold_font(), d_rect, d_txt, 12, ivory_c)

			var t_sz: Vector2 = _tb.numeric_font().get_string_size(t_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12)
			var t_w: float = roundf(t_sz.x + 18.0)
			var t_target_x: float = h_pos.x + h_sz.x + 2.0
			var t_start_x: float = h_pos.x + h_sz.x - t_w + 4.0
			var t_rect := Rect2(Vector2(roundf(lerpf(t_start_x, t_target_x, ease_t)), wing_y), Vector2(t_w, wing_h))
			draw_rect(Rect2(t_rect.position + Vector2(2.0, 2.0), t_rect.size), wing_shadow, true)
			_draw_h3slice_texture(wing_tex, t_rect, w_ml, w_mr, wing_tint)
			_draw_centered_text(_tb.numeric_font(), t_rect, t_txt, 12, gold_hi_c)

		draw_rect(Rect2(h_pos + Vector2(2.0, 3.0), h_sz), pill_shadow_c, true)
		var hc_tex: Texture2D = (_tex_cartouche_selected if h_lit else _tex_cartouche_normal)
		var hc_margins: Array[int] = (_cart_selected_margins if h_lit else _cart_normal_margins)
		if hc_tex != null:
			_draw_cartouche_9slice(hc_tex, h_rect, hc_margins, Color.WHITE)
		_draw_centered_text(h_font, h_rect, h_label, h_fs, cart_sel_fg if h_lit else ink_c)
		_draw_plaque_status_icons(h_nid, h_rect, 1.0, pill_shadow_c)

		if ease_t > 0.02 and not htags.is_empty():
			_draw_port_demographics_hover_card(h_nid, h_rect, htags, ease_t, pill_shadow_c)


func _draw_port_demographics_hover_card(port_id: String, plaque_rect: Rect2, htags: Dictionary, alpha: float, shadow_c: Color) -> void:
	var pop_tex: Texture2D = _assets.get_parchment_popup_texture()
	if pop_tex == null:
		return
	var b_font: Font = _tb.bold_font()
	var n_font: Font = _tb.numeric_font()
	var name_txt: String = String(htags.get("name_text", port_label_text(port_id)))
	var fresh_txt: String = String(htags.get("freshness_text", "開局快照"))
	var spec_txt: String = String(htags.get("specialty_text_zh", "無"))
	var tax_txt: String = String(htags.get("tax_text", ""))
	var meta_txt: String = "特產 %s" % spec_txt if not spec_txt.is_empty() and spec_txt != "無" else "暫無特產"
	var pop_short: String = String(htags.get("pop_breakdown_short_zh", "貧 0　中 0　富 0"))
	var p_poor: int = maxi(0, int(htags.get("pop_poor", 0)))
	var p_mid: int = maxi(0, int(htags.get("pop_middle", 0)))
	var p_rich: int = maxi(0, int(htags.get("pop_rich", 0)))
	var p_total: int = maxi(int(htags.get("pop_total", 0)), p_poor + p_mid + p_rich)
	var pop_total_txt: String = "共 %s 人" % _session.format_int_comma(p_total)
	var tw_tot_calc: float = n_font.get_string_size(pop_total_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12).x
	var pad_x: float = 12.0
	var title_w: float = b_font.get_string_size(name_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 14).x + 12.0 + n_font.get_string_size(fresh_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12).x
	var meta_w: float = n_font.get_string_size(meta_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12).x
	var pop_w: float = n_font.get_string_size(pop_short, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12).x + 36.0 + tw_tot_calc
	var card_w: float = clampf(roundf(maxf(maxf(title_w, pop_w), minf(meta_w, 300.0)) + pad_x * 2.0), 236.0, 344.0)
	var card_h: float = 88.0

	# 避免遮擋本港已展開之船隊徽牌，往下偏移少許；靠近視窗底緣則翻至上方
	var extra_down: float = 0.0
	var grp_h: Dictionary = _fleet_groups.get(port_id, {}) as Dictionary
	if not _filter_docked_at_node(grp_h.get("player_fleets", []) as Array, port_id).is_empty():
		extra_down += BADGE_PLAYER_H_PX + BADGE_TRACK_GAP_PX
	if _live_port_ids.has(port_id):
		if not _filter_docked_at_node(grp_h.get("merchant_fleets", []) as Array, port_id).is_empty():
			extra_down += BADGE_MERCHANT_H_PX + BADGE_TRACK_GAP_PX
		if not _filter_docked_at_node(grp_h.get("hostile_fleets", []) as Array, port_id).is_empty():
			extra_down += BADGE_HOSTILE_H_PX + BADGE_TRACK_GAP_PX

	var cx: float = plaque_rect.position.x + plaque_rect.size.x * 0.5
	var card_x: float = roundf(cx - card_w * 0.5)
	var card_y: float = roundf(plaque_rect.end.y + 8.0 + extra_down + (1.0 - alpha) * 4.0)

	var vis: Rect2 = _get_visible_world_rect()
	if vis.size.x > 0.0 and vis.size.y > 0.0:
		var inner_pad: float = 128.0
		var safe_max_y: float = vis.end.y - inner_pad
		if card_y + card_h > safe_max_y:
			card_y = roundf(plaque_rect.position.y - card_h - 68.0)
		card_x = clampf(card_x, vis.position.x + inner_pad, maxf(vis.position.x + inner_pad, vis.end.x - inner_pad - card_w))
		card_y = clampf(card_y, vis.position.y + inner_pad, maxf(vis.position.y + inner_pad, vis.end.y - inner_pad - card_h))

	var c_rect := Rect2(Vector2(card_x, card_y), Vector2(card_w, card_h))
	draw_rect(Rect2(c_rect.position + Vector2(3.0, 4.0), c_rect.size), Color(shadow_c.r, shadow_c.g, shadow_c.b, shadow_c.a * 0.9 * alpha), true)
	var margins_p: Array[int] = [10, 10, 10, 10]
	_draw_cartouche_9slice(pop_tex, c_rect, margins_p, Color(1.0, 1.0, 1.0, alpha))

	var ink_dark := Color(0.118, 0.094, 0.082, alpha)
	var ink_sub := Color(0.361, 0.286, 0.220, alpha)
	var inner_w: float = card_w - pad_x * 2.0
	var lx: float = c_rect.position.x + pad_x

	# Row 1: 港名 + 情報時效
	var y1: float = c_rect.position.y + 21.0
	draw_string(b_font, Vector2(lx, y1), name_txt, HORIZONTAL_ALIGNMENT_LEFT, inner_w * 0.65, 14, ink_dark)
	var fw: float = n_font.get_string_size(fresh_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12).x
	draw_string(n_font, Vector2(lx + inner_w - fw, y1), fresh_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12, ink_sub)

	# Row 2: 實質港稅 + 特產
	var y2: float = c_rect.position.y + 39.0
	var disp_meta: String = meta_txt
	if n_font.get_string_size(disp_meta, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12).x > inner_w:
		while disp_meta.length() > 4 and n_font.get_string_size(disp_meta + "…", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12).x > inner_w:
			disp_meta = disp_meta.left(disp_meta.length() - 1)
		disp_meta += "…"
	draw_string(n_font, Vector2(lx, y2), disp_meta, HORIZONTAL_ALIGNMENT_LEFT, inner_w, 12, ink_sub)

	# 細銅分隔線
	draw_line(Vector2(lx, c_rect.position.y + 45.0), Vector2(lx + inner_w, c_rect.position.y + 45.0), Color(0.54, 0.45, 0.33, 0.36 * alpha), 1.0)

	# Row 3: 三段古籍礦物色比例條（赭褐／青灰／鎏金）
	var bar_rect := Rect2(Vector2(lx, c_rect.position.y + 51.0), Vector2(inner_w, 9.0))
	draw_rect(bar_rect, Color(0.227, 0.192, 0.169, alpha), true)
	var bi := Rect2(bar_rect.position + Vector2(1.0, 1.0), bar_rect.size - Vector2(2.0, 2.0))
	draw_rect(bi, Color(0.918, 0.886, 0.827, alpha), true)
	var col_poor := Color(0.502, 0.376, 0.224, alpha)
	var col_mid := Color(0.408, 0.510, 0.525, alpha)
	var col_rich := Color(0.780, 0.639, 0.400, alpha)
	if p_total > 0 and bi.size.x > 1.0:
		var vals: Array[int] = [p_poor, p_mid, p_rich]
		var cols: Array[Color] = [col_poor, col_mid, col_rich]
		var nz: int = 0
		for v in vals:
			if v > 0:
				nz += 1
		var usable: float = maxf(0.0, bi.size.x - float(maxi(0, nz - 1)))
		var bx: float = bi.position.x
		var drawn: int = 0
		var rem: int = nz
		for i in range(3):
			if vals[i] <= 0:
				continue
			if drawn > 0:
				draw_rect(Rect2(Vector2(bx, bi.position.y), Vector2(1.0, bi.size.y)), Color(0.969, 0.949, 0.906, alpha), true)
				bx += 1.0
			var sw: float = maxf(0.0, bi.end.x - bx) if rem == 1 else clampf(roundf(usable * float(vals[i]) / float(p_total)), 2.0, usable)
			draw_rect(Rect2(Vector2(bx, bi.position.y), Vector2(sw, bi.size.y)), cols[i], true)
			bx += sw
			drawn += 1
			rem -= 1
	draw_line(bi.position, Vector2(bi.end.x, bi.position.y), Color(1.0, 0.973, 0.922, 0.26 * alpha), 1.0)

	# Row 4: 三色方印圖例 + 三階層人口數字 + 總人口
	var y4: float = c_rect.position.y + 77.0
	var sw_y: float = y4 - 7.5
	var leg_x: float = lx
	draw_rect(Rect2(Vector2(leg_x, sw_y), Vector2(6.0, 6.0)), col_poor, true)
	draw_rect(Rect2(Vector2(leg_x + 8.0, sw_y), Vector2(6.0, 6.0)), col_mid, true)
	draw_rect(Rect2(Vector2(leg_x + 16.0, sw_y), Vector2(6.0, 6.0)), col_rich, true)
	var tw_tot: float = n_font.get_string_size(pop_total_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12).x
	var pop_max_w: float = maxf(60.0, inner_w - 26.0 - tw_tot - 10.0)
	draw_string(n_font, Vector2(leg_x + 26.0, y4), pop_short, HORIZONTAL_ALIGNMENT_LEFT, pop_max_w, 12, ink_dark)
	draw_string(n_font, Vector2(lx + inner_w - tw_tot, y4), pop_total_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12, ink_sub)


func _draw_badge_row(nid: String, center_x: float, entries: Array, row_center_y: float, alpha: float, register_hits: bool, shadow_c: Color) -> void:
	var b_meta_list: Array = []
	var total_bw: float = 0.0
	for bd_v in entries:
		var bd: Dictionary = bd_v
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
		var sc: float = bh / float(maxi(1, tex.get_height()))
		var bt: String = String(bd["text"])
		var b_tw: float = b_font.get_string_size(bt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs).x
		var pad_lr: float = (float(ml) + float(mr)) * sc + 12.0
		var bw: float = roundf(maxf(68.0, b_tw + pad_lr))
		b_meta_list.append({"bd": bd, "tex": tex, "ml": ml, "mr": mr, "font": b_font, "tw": b_tw, "bh": bh, "fs": fs, "bw": bw})
		total_bw += bw + BADGE_GAP_PX
	total_bw -= BADGE_GAP_PX
	var cur_bx: float = roundf(center_x - total_bw * 0.5)
	var tint := Color(1.0, 1.0, 1.0, alpha)
	for bm_v in b_meta_list:
		var bm: Dictionary = bm_v
		var bd2: Dictionary = bm["bd"]
		var bw2: float = float(bm["bw"])
		var bh2: float = float(bm["bh"])
		var by: float = roundf(row_center_y - bh2 * 0.5)
		var b_rect := Rect2(Vector2(cur_bx, by), Vector2(bw2, bh2))
		draw_rect(Rect2(b_rect.position + Vector2(2.0, 2.0), b_rect.size), Color(shadow_c.r, shadow_c.g, shadow_c.b, shadow_c.a * alpha), true)
		_draw_h3slice_texture(bm["tex"] as Texture2D, b_rect, int(bm["ml"]), int(bm["mr"]), tint)
		var b_font2: Font = bm["font"] as Font
		var fs2: int = int(bm["fs"])
		var b_tw2: float = float(bm["tw"])
		var baseline_y: float = by + roundf((bh2 + float(fs2)) * 0.5 - 2.0)
		var fg: Color = bd2["fg"] as Color
		draw_string(b_font2, Vector2(cur_bx + roundf((bw2 - b_tw2) * 0.5), baseline_y), String(bd2["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs2, Color(fg.r, fg.g, fg.b, fg.a * alpha))
		if register_hits:
			_badge_hit_rects.append({"node_id": nid, "kind": String(bd2["kind"]), "rect": b_rect})
		cur_bx += bw2 + BADGE_GAP_PX


func _draw_ellipse_shadow(center: Vector2, rx: float, ry: float, col: Color) -> void:
	const SEGMENTS: int = 18
	var pts := PackedVector2Array()
	pts.resize(SEGMENTS)
	for i in range(SEGMENTS):
		var ang: float = TAU * float(i) / float(SEGMENTS)
		pts[i] = center + Vector2(cos(ang) * rx, sin(ang) * ry)
	draw_colored_polygon(pts, col)


## 柔和暖熟宣紙微亮托底暈（無硬邊圓環、無黃圈）
func _draw_warm_paper_halo(center: Vector2, radius: float) -> void:
	draw_circle(center, radius * 1.18, Color(WARM_HALO_COLOR.r, WARM_HALO_COLOR.g, WARM_HALO_COLOR.b, 0.14))
	draw_circle(center, radius * 0.88, Color(WARM_HALO_COLOR.r, WARM_HALO_COLOR.g, WARM_HALO_COLOR.b, 0.24))
	draw_circle(center, radius * 0.58, Color(WARM_HALO_COLOR.r, WARM_HALO_COLOR.g, WARM_HALO_COLOR.b, 0.30))


## 於城名木牌右上側掛載微型器物印章圖示（已設商棧、港口急單、本號主政），並註冊急單懸停熱區
func _draw_plaque_status_icons(nid: String, pill_rect: Rect2, alpha: float, shadow_c: Color) -> void:
	var icons: Array = []
	if _own_warehouse_port_ids.has(nid) and _tex_icon_warehouse != null:
		icons.append({"id": "warehouse", "tex": _tex_icon_warehouse})
	if _urgent_port_ids.has(nid) and _tex_icon_urgent != null:
		icons.append({"id": "urgent", "tex": _tex_icon_urgent})
	if _governor_port_ids.has(nid) and _tex_icon_governor != null:
		icons.append({"id": "governor", "tex": _tex_icon_governor})
	if icons.is_empty():
		return
	var ic_sz := Vector2(PLAQUE_ICON_PX, PLAQUE_ICON_PX)
	var start_x: float = roundf(pill_rect.position.x + pill_rect.size.x - PLAQUE_ICON_PX * 0.45)
	var ic_y: float = roundf(pill_rect.position.y - PLAQUE_ICON_PX * 0.55)
	var tint := Color(1.0, 1.0, 1.0, alpha)
	for i in range(icons.size()):
		var item: Dictionary = icons[i] as Dictionary
		var ir := Rect2(Vector2(start_x + float(i) * (PLAQUE_ICON_PX + PLAQUE_ICON_GAP_PX), ic_y), ic_sz)
		draw_circle(ir.get_center() + Vector2(1.0, 1.0), PLAQUE_ICON_PX * 0.52, Color(shadow_c.r, shadow_c.g, shadow_c.b, shadow_c.a * 0.85 * alpha))
		draw_circle(ir.get_center(), PLAQUE_ICON_PX * 0.54, Color(0.957, 0.929, 0.871, 0.86 * alpha))
		draw_texture_rect(item["tex"] as Texture2D, ir, false, tint)
		if String(item["id"]) == "urgent":
			_urgent_seal_rects[nid] = ir

