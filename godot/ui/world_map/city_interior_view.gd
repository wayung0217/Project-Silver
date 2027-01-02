extends Control
## G17A 《南都繁會圖》城內景全實景等角渲染與平移縮放舞台：
## 1. 載入 6400×4800 明代手繪城景底圖（0.5× 超採樣於 3200×2400 邏輯空間）；
## 2. 依實體棋盤座標逐層繪製駁岸、中央廣場、青石／黃土道路（十字與丁字路口自動換鋪廣場石磚）、
##    G16 收帆停泊船（LayeredShipSprite）、雙層城垣（內城牆＋外郭大城牆，舊內牆保留）、
##    竹棚工地、20 種特產工坊、民居與古井松柳；
## 3. 支援滑鼠拖曳平移、滾輪縮放、雙擊或按鈕回正，並預留 G17B 營建格線與殘影預覽 API。

signal building_route_requested(modal_id: String, context: Dictionary)
signal docked_fleet_clicked(fleet_id: String)
signal world_state_mutated(status_msg: String)
signal open_broker_acquisition_requested(port_id: String, target_kind: String, target_id: String)
signal build_mode_changed(enabled: bool)

const Fleet = preload("res://core/shipping/fleet.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const LayeredShipSprite = preload("res://ui/components/layered_ship_sprite.gd")
const CityLifeLayer = preload("res://ui/world_map/city_life_layer.gd")

const BIOMES_CONFIG_PATH: String = "res://ui/config/city_regional_biomes.json"
const V2_MANIFEST_PATH: String = "res://ui/config/city_v2_manifest.json"

const WORLD_W: float = 3200.0
const WORLD_H: float = 2400.0
const MIN_ZOOM: float = 0.48
const MAX_ZOOM: float = 1.55
const DEFAULT_ZOOM: float = 0.56
const ZOOM_STEP: float = 0.10
const BLDG_ICON_PX: int = 18
const DEFAULT_SEASON_MONTH: int = 3
const FALLBACK_DAYS_PER_YEAR: int = 360
const FALLBACK_DAYS_PER_MONTH: int = 30

# G35A 五級對三階港貌與動畫／海岸常數（與 city_regional_biomes.json 同步）
const PORT_TIER_T0_MAX: int = 2
const PORT_TIER_ALL_BLUESTONE: int = 4
const PORT_TIER_T2_MIN: int = 5
const ANIM_STRIP_FPS_DEFAULT: float = 3.8
const ANIM_MAX_DELTA_SEC: float = 0.08
const HASH_MUL_X: int = 73856093
const HASH_MUL_Y: int = 19349663
const HASH_MASK_4: int = 3
const CLOSE_BTN_ICON_PX: float = 24.0
const QUAY_DEFAULT_SEG_CELLS: int = 3
const QUAY_DEFAULT_WALL_H: float = 24.0
const SHORE_BANK_DEFAULT_H: float = 18.0
const FOAM_DEFAULT_STRIDE: int = 2
const FOAM_DEFAULT_W: float = 148.0
const FOAM_DEFAULT_H: float = 106.0
const FOAM_DEFAULT_OUTWARD: float = 26.0
const FOAM_BREATHE_SPEED_DEFAULT: float = 1.15
const FOAM_ALPHA_BASE_DEFAULT: float = 0.56
const FOAM_ALPHA_AMP_DEFAULT: float = 0.22
const FOAM_INSTANT_ALPHA_DEFAULT: float = 0.62
const SEA_PAD_BACK_DEFAULT: int = 28
const SEA_PAD_OUT_DEFAULT: int = 36
const SEA_TILE_SIZE_DEFAULT: float = 1024.0
const LANDMARK_OFFSET_3X3: float = 130.0
const LANDMARK_OFFSET_2X2: float = 98.0
const LANDMARK_OFFSET_DOCK: float = 88.0
const LANDMARK_OFFSET_SY: float = 104.0
const PLAZA_LANDMARK_T0_KEY: String = "City_Ming_Plaza_Landmark_T0_1x1_SW"
const PLAZA_LANDMARK_T1T2_PREFIX: String = "City_Ming_Plaza_Landmark_T1T2_1x1"
const TOOLBAR_ICON_WAREHOUSE_SW: String = "City_Ming_Core_Warehouse_2x2_SW"
const TOOLBAR_ICON_HOUSING_SW: String = "City_Ming_Res_Inner_v1_2x2_SW"
const TOOLBAR_ICON_WALL_GATE_SW: String = "City_Ming_Wall_Gate_3x3_SW"
const TOOLBAR_ICON_CONSTRUCT_MED_SW: String = "City_Ming_Core_Construct_Med_2x2_SW"
const TOOLTIP_CLOSE_ZH: String = "關閉（Esc 或右鍵）"

const LEGACY_BASE_ALIAS: Dictionary = {
	"City_Ming_Core_Lighterage_Shallow_3x3": "City_Ming_Core_Lighterage_3x3",
	"City_Ming_Wall_Construct_Straight_1x1": "City_Ming_Wall_Construct_1x1",
	"City_Ming_Wall_Construct_Corner_1x1": "City_Ming_Wall_Construct_1x1",
}

const CORE_T0_MAP: Dictionary = {
	"City_Ming_Core_Yamen_3x3": "City_Ming_Core_Yamen_T0_3x3",
	"City_Ming_Core_Market_3x3": "City_Ming_Core_Market_T0_3x3",
	"City_Ming_Core_Broker_2x2": "City_Ming_Core_Broker_T0_2x2",
	"City_Ming_Core_Tavern_2x2": "City_Ming_Core_Tavern_T0_2x2",
	"City_Ming_Core_Dock_Deep_3x3": "City_Ming_Core_Dock_Deep_T0_3x3",
	"City_Ming_Core_Lighterage_3x3": "City_Ming_Core_Lighterage_T0_3x3",
}

const CORE_T1_REVERSE_MAP: Dictionary = {
	"City_Ming_Core_Yamen_T0_3x3": "City_Ming_Core_Yamen_3x3",
	"City_Ming_Core_Market_T0_3x3": "City_Ming_Core_Market_3x3",
	"City_Ming_Core_Broker_T0_2x2": "City_Ming_Core_Broker_2x2",
	"City_Ming_Core_Tavern_T0_2x2": "City_Ming_Core_Tavern_2x2",
	"City_Ming_Core_Dock_Deep_T0_3x3": "City_Ming_Core_Dock_Deep_3x3",
	"City_Ming_Core_Lighterage_T0_3x3": "City_Ming_Core_Lighterage_3x3",
}

const LEGACY_PROP_KEYS: Dictionary = {
	"City_Ming_Infra_Props_Well_1x1": true,
	"City_Ming_Infra_Foliage_Pine_1x1": true,
	"City_Ming_Infra_Foliage_WillowBamboo_1x1": true,
}

const BUILD_ERROR_SHORT_ZH: Dictionary = {
	"water": "近海禁建",
	"quay": "濱海泊位",
	"plaza_reserved": "官署廣場",
	"wall_corridor": "城垣保留",
	"occupied": "已有建築",
	"road": "官道禁佔",
	"out_of_bounds": "城郭界外",
	"workshop_zone_policy_denied": "工坊區限",
	"not_specialty": "非本港產",
	"already_exists": "已設商棧",
	"no_warehouse": "未設商棧",
	"insufficient_funds": "餘銀未足",
	"standing_locked": "商引未達",
	"fog_locked": "無駐船隻",
	"missing_city_grid": "棋盤未備",
	"world_not_ready": "尚待啟始",
}

## 相容既有煙霧測試之 10 座核心功能建築路由定義（不可移除鍵名）
const BUILDING_SPECS: Array = [
	{"id": "bldg_market", "title": "港口大市集", "owner_tag": "官市", "sub": "雙價交易", "route_modal": "market_trade", "is_player": false},
	{"id": "bldg_yamen", "title": "市舶司", "owner_tag": "公署", "sub": "公庫稅租", "route_modal": "city_yamen_treasury", "is_player": false},
	{"id": "bldg_broker", "title": "牙行館", "owner_tag": "商會", "sub": "跨港商情", "route_modal": "city_broker_guild", "is_player": false},
	{"id": "bldg_shipyard", "title": "造船塢", "owner_tag": "港務", "sub": "造船維修", "route_modal": "shipyard_fleet", "is_player": false},
	{"id": "bldg_city_housing", "title": "城內民居", "owner_tag": "民居", "sub": "人口總覽", "route_modal": "city_info", "is_player": false},
	{"id": "bldg_city_workshop", "title": "地方工坊", "owner_tag": "坊肆", "sub": "特產產能", "route_modal": "city_info", "is_player": false},
	{"id": "bldg_warehouse", "title": "本號商棧", "owner_tag": "棧房", "sub": "貨倉盤點", "route_modal": "city_warehouse", "is_player": true},
	{"id": "bldg_player_housing", "title": "本號民居", "owner_tag": "物業", "sub": "住宅租金", "route_modal": "city_housing", "is_player": true},
	{"id": "bldg_player_workshop", "title": "本號工坊", "owner_tag": "實業", "sub": "工坊調產", "route_modal": "city_workshop", "is_player": true},
	{"id": "bldg_tavern", "title": "臨港酒館", "owner_tag": "酒肆", "sub": "水手風聲", "route_modal": "city_tavern", "icon_key": "UI_Icon_Building_Tavern", "is_player": false},
]

const LANDMARK_LABELS: Dictionary = {
	"bldg_dock": {"title": "港口碼頭", "route": "market_trade", "tooltip": "港口碼頭　雙價交易"},
	"bldg_shipyard": {"title": "造船塢", "route": "shipyard_fleet", "tooltip": "造船港務　造船維修"},
	"bldg_yamen": {"title": "市舶司", "route": "city_yamen_treasury", "tooltip": "公署政務　公庫稅租"},
	"bldg_market": {"title": "大市集", "route": "market_trade", "tooltip": "官市交易　貨物買賣"},
	"bldg_broker": {"title": "牙行館", "route": "city_broker_guild", "tooltip": "商會牙行　跨港商情"},
	"bldg_tavern": {"title": "酒館", "route": "city_tavern", "tooltip": "臨港酒館　水手風聲"},
}

const GOOD_NAME_ZH: Dictionary = {
	"rice": "米", "salt": "鹽", "tea": "茶", "sugar": "糖", "timber": "木材",
	"bricks": "磚瓦", "ore": "金屬礦", "hemp": "原麻", "raw_silk": "生絲", "spices": "香料",
	"meat": "肉", "liquor": "酒", "tools": "工具", "cloth": "布匹", "tung_oil": "桐油",
	"weapons": "武器", "porcelain": "瓷器", "silk": "絲綢", "lacquerware": "漆器", "cannons": "火炮",
}

const SPRITE_DRAW_CFG: Dictionary = {
	"unit_1x1": {"scale_num": 128.0, "scale_den": 644.0, "anchor_x": 512.0, "anchor_y": 821.0},
	"wall_straight": {"scale_num": 128.0, "scale_den": 644.0, "anchor_x": 512.0, "anchor_y": 821.0},
	"wall_corner": {"scale_num": 128.0, "scale_den": 644.0, "anchor_x": 512.0, "anchor_y": 821.0},
	"wall_construct": {"scale_num": 128.0, "scale_den": 644.0, "anchor_x": 512.0, "anchor_y": 821.0},
	"wall_construct_straight": {"scale_num": 128.0, "scale_den": 644.0, "anchor_x": 512.0, "anchor_y": 821.0},
	"wall_construct_corner": {"scale_num": 128.0, "scale_den": 644.0, "anchor_x": 512.0, "anchor_y": 821.0},
	"wall_gate": {"scale_num": 384.0, "scale_den": 1280.0, "anchor_x": 445.0, "anchor_y": 1080.0},
	"wall_gate_sw": {"scale_num": 384.0, "scale_den": 1280.0, "anchor_x": 445.0, "anchor_y": 1080.0},
	"wall_gate_se": {"scale_num": 384.0, "scale_den": 1280.0, "anchor_x": 579.0, "anchor_y": 1080.0},
	"bldg_2x2": {"scale_num": 256.0, "scale_den": 724.0, "anchor_x": 512.0, "anchor_y": 837.0},
	"bldg_3x3": {"scale_num": 384.0, "scale_den": 724.0, "anchor_x": 512.0, "anchor_y": 833.0},
	"market_3x3": {"scale_num": 384.0, "scale_den": 724.0, "anchor_x": 512.0, "anchor_y": 833.0},
	"yamen_3x3": {"scale_num": 384.0, "scale_den": 724.0, "anchor_x": 512.0, "anchor_y": 833.0},
	"dock_3x3": {"scale_num": 384.0, "scale_den": 724.0, "anchor_x": 512.0, "anchor_y": 833.0},
	"shipyard_3x3": {"scale_num": 384.0, "scale_den": 724.0, "anchor_x": 512.0, "anchor_y": 833.0},
	"construct_3x3": {"scale_num": 384.0, "scale_den": 724.0, "anchor_x": 512.0, "anchor_y": 833.0},
	"well_1x1": {"scale_num": 0.34, "scale_den": 1.0, "anchor_x": 512.0, "anchor_y": 570.0},
	"pine_1x1": {"scale_num": 0.22, "scale_den": 1.0, "anchor_x": 512.0, "anchor_y": 930.0},
	"willow_1x1": {"scale_num": 0.21, "scale_den": 1.0, "anchor_x": 512.0, "anchor_y": 918.0},
}

const ROAD_BIT_NE: int = 1
const ROAD_BIT_SE: int = 2
const ROAD_BIT_SW: int = 4
const ROAD_BIT_NW: int = 8
const WALL_CONSTRUCT_VANGUARD_CELLS: int = 3


static func _sanitize_ui_text(raw: String) -> String:
	var s: String = raw
	s = s.replace("／", "　").replace("/", "　")
	s = s.replace("｜", "　").replace("|", "　")
	s = s.replace("・", "　").replace("·", "　")
	s = s.replace("→", "往")
	return s


static func _build_blocked_reason_zh(plan: Dictionary) -> String:
	var code: String = String(plan.get("error", "")).strip_edges()
	var raw_zh: String = _sanitize_ui_text(String(plan.get("error_zh", "")).strip_edges())
	if code in ["PolityStandingError", "fog_locked", "insufficient_funds", "standing_locked", "no_warehouse", "already_exists"] and not raw_zh.is_empty():
		return raw_zh
	if BUILD_ERROR_SHORT_ZH.has(code):
		return String(BUILD_ERROR_SHORT_ZH[code])
	if raw_zh.is_empty():
		return "不可落位"
	if "水域" in raw_zh or "近海" in raw_zh:
		return "近海禁建"
	if "泊岸" in raw_zh or "碼頭" in raw_zh or "泊位" in raw_zh:
		return "濱海泊位"
	if "廣場" in raw_zh:
		return "官署廣場"
	if "城垣" in raw_zh or "走廊" in raw_zh:
		return "城垣保留"
	if "已有建築" in raw_zh:
		return "已有建築"
	return raw_zh


static func _deterministic_hash_4(gx: int, gy: int) -> int:
	return ((gx * HASH_MUL_X) ^ (gy * HASH_MUL_Y)) & HASH_MASK_4


static func _is_quay_allowed_kind(kind: String) -> bool:
	return kind == "dock" or kind == "shipyard"


static func _strip_dir_and_anim_suffix(raw_key: String) -> String:
	var k: String = raw_key
	if k.ends_with("_anim_4x1"):
		k = k.substr(0, k.length() - 9)
	if k.ends_with("_SW") or k.ends_with("_SE") or k.ends_with("_NE") or k.ends_with("_NW"):
		k = k.substr(0, k.length() - 3)
	elif k.ends_with("_N") or k.ends_with("_E") or k.ends_with("_S") or k.ends_with("_W"):
		k = k.substr(0, k.length() - 2)
	return k


static func _resolve_v2_base_key(raw_key: String, kind: String, facing: String, port_tier: int, v2_buildings: Dictionary) -> String:
	if raw_key.is_empty():
		return ""
	if LEGACY_PROP_KEYS.has(raw_key):
		return raw_key
	var base: String = _strip_dir_and_anim_suffix(raw_key)
	if LEGACY_BASE_ALIAS.has(base):
		base = String(LEGACY_BASE_ALIAS[base])
	var f_up: String = facing.strip_edges().to_upper()
	if base == "City_Ming_Wall_Straight_1x1":
		var st_dir: String = f_up if (f_up == "SW" or f_up == "SE" or f_up == "NE" or f_up == "NW") else "SW"
		return "%s_%s" % [base, st_dir]
	if base == "City_Ming_Wall_Corner_1x1":
		var cn_dir: String = f_up if (f_up == "N" or f_up == "E" or f_up == "S" or f_up == "W") else "S"
		return "%s_%s" % [base, cn_dir]
	if kind == "plaza_landmark":
		if port_tier <= PORT_TIER_T0_MAX:
			return PLAZA_LANDMARK_T0_KEY
		var lm_dir: String = "SE" if f_up == "SE" else "SW"
		return "%s_%s" % [PLAZA_LANDMARK_T1T2_PREFIX, lm_dir]
	if base == "City_Ming_Plaza_Landmark_T0_1x1":
		return PLAZA_LANDMARK_T0_KEY
	if port_tier <= PORT_TIER_T0_MAX:
		if CORE_T0_MAP.has(base):
			base = String(CORE_T0_MAP[base])
	else:
		if CORE_T1_REVERSE_MAP.has(base):
			base = String(CORE_T1_REVERSE_MAP[base])
	var dir_tag: String = "SE" if f_up == "SE" else "SW"
	var cand: String = "%s_%s" % [base, dir_tag]
	if v2_buildings.is_empty() or v2_buildings.has(cand):
		return cand
	var alt_tag: String = "SW" if dir_tag == "SE" else "SE"
	var alt: String = "%s_%s" % [base, alt_tag]
	if v2_buildings.has(alt):
		return alt
	return cand


static func _sprite_cfg_for(kind: String, w: int, h: int, asset_key: String) -> Dictionary:
	if kind == "prop":
		return SPRITE_DRAW_CFG["well_1x1"]
	if kind == "foliage":
		if "Willow" in asset_key:
			return SPRITE_DRAW_CFG["willow_1x1"]
		return SPRITE_DRAW_CFG["pine_1x1"]
	if kind == "wall_gate":
		if asset_key.ends_with("_SE"):
			return SPRITE_DRAW_CFG["wall_gate_se"]
		return SPRITE_DRAW_CFG["wall_gate_sw"]
	if kind == "wall" or kind == "wall_construct" or kind == "plaza_landmark":
		return SPRITE_DRAW_CFG["unit_1x1"]
	if kind == "market":
		return SPRITE_DRAW_CFG["market_3x3"]
	if kind == "yamen":
		return SPRITE_DRAW_CFG["yamen_3x3"]
	if kind == "dock":
		return SPRITE_DRAW_CFG["dock_3x3"]
	if kind == "shipyard":
		return SPRITE_DRAW_CFG["shipyard_3x3"]
	if w >= 3 or h >= 3:
		return SPRITE_DRAW_CFG["bldg_3x3"]
	if w == 1 and h == 1:
		return SPRITE_DRAW_CFG["unit_1x1"]
	return SPRITE_DRAW_CFG["bldg_2x2"]


class CitySeaBaseLayer extends Control:
	## G35A 無縫海面底層：依 waterfront_side（SW/SE/NW/NE）與 water_cells 自動推導海岸邊界，
	## 以 1024×1024 City_Sea_Tile_Seamless 連續無縫平鋪於水域外側（置於陸地底圖之上、墨韻波紋著色器之下）。
	var _assets: AssetProvider = null
	var _biomes: Dictionary = {}
	var _sea_key: String = "City_Sea_Tile_Seamless"
	var _sea_poly := PackedVector2Array()
	var _sea_uvs := PackedVector2Array()
	var _shore_band_poly := PackedVector2Array()
	var _port_tier: int = 1
	var _coast_side: String = "SW"

	func setup(p_assets: AssetProvider, p_biomes: Dictionary) -> void:
		_assets = p_assets
		_biomes = p_biomes
		_sea_key = String(p_biomes.get("sea_tile_key", "City_Sea_Tile_Seamless"))
		size = Vector2(WORLD_W, WORLD_H)
		custom_minimum_size = Vector2(WORLD_W, WORLD_H)
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
		add_to_group("ui_decorative")

	func _grid_to_world_tpl(tpl: Dictionary, gx: float, gy: float) -> Vector2:
		var ox: float = float(tpl.get("origin_x", 1600))
		var oy: float = float(tpl.get("origin_y", -488))
		var sx: float = float(tpl.get("iso_step_x", 40))
		var sy: float = float(tpl.get("iso_step_y", 20))
		return Vector2(ox + (gx - gy) * sx, oy + (gx + gy) * sy)

	static func detect_coast_bounds(tpl: Dictionary) -> Dictionary:
		var side: String = String(tpl.get("waterfront_side", "SW")).strip_edges().to_upper()
		if side != "SW" and side != "SE" and side != "NW" and side != "NE":
			side = "SW"
		var water_set: Dictionary = tpl.get("water_cells", {}) as Dictionary
		var cols: int = int(tpl.get("cols", 74))
		var rows: int = int(tpl.get("rows", 74))
		var min_gx: int = cols
		var max_gx: int = -1
		var min_gy: int = rows
		var max_gy: int = -1
		for wk_v in water_set.keys():
			var wk: int = int(wk_v)
			var gx: int = wk & 0xFFFF
			var gy: int = wk >> 16
			min_gx = mini(min_gx, gx)
			max_gx = maxi(max_gx, gx)
			min_gy = mini(min_gy, gy)
			max_gy = maxi(max_gy, gy)
		if min_gx > max_gx:
			min_gx = 0
			max_gx = cols - 1
			min_gy = int(tpl.get("water_min_index", 62))
			max_gy = rows - 1
		var cut_val: int = min_gy
		match side:
			"SW":
				cut_val = min_gy
			"SE":
				cut_val = min_gx
			"NW":
				cut_val = max_gx + 1
			"NE":
				cut_val = max_gy + 1
		return {
			"side": side,
			"cut": cut_val,
			"min_gx": min_gx,
			"max_gx": max_gx,
			"min_gy": min_gy,
			"max_gy": max_gy,
			"cols": cols,
			"rows": rows,
		}

	func apply_template(tpl: Dictionary, port_tier: int) -> void:
		_port_tier = port_tier
		_sea_poly = PackedVector2Array()
		_sea_uvs = PackedVector2Array()
		_shore_band_poly = PackedVector2Array()
		if tpl.is_empty():
			queue_redraw()
			return
		var cb: Dictionary = detect_coast_bounds(tpl)
		_coast_side = String(cb["side"])
		var cut_f: float = float(cb["cut"])
		var cols_f: float = float(cb["cols"])
		var rows_f: float = float(cb["rows"])
		var coast_cfg: Dictionary = _biomes.get("coast_render", {}) as Dictionary
		var pad_back: float = float(int(coast_cfg.get("sea_pad_cells_back", SEA_PAD_BACK_DEFAULT)))
		var pad_out: float = float(int(coast_cfg.get("sea_pad_cells_out", SEA_PAD_OUT_DEFAULT)))
		var tile_sz: float = float(maxi(1, int(_biomes.get("sea_tile_size_px", int(SEA_TILE_SIZE_DEFAULT)))))
		var p0: Vector2
		var p1: Vector2
		var p2: Vector2
		var p3: Vector2
		var b0: Vector2
		var b1: Vector2
		var b2: Vector2
		var b3: Vector2
		var bank_h: float = float(int(coast_cfg.get("shore_bank_height_px", int(SHORE_BANK_DEFAULT_H))))
		match _coast_side:
			"SE":
				p0 = _grid_to_world_tpl(tpl, cut_f, -pad_back)
				p1 = _grid_to_world_tpl(tpl, cols_f + pad_out, -pad_back)
				p2 = _grid_to_world_tpl(tpl, cols_f + pad_out, rows_f + pad_out)
				p3 = _grid_to_world_tpl(tpl, cut_f, rows_f + pad_out)
				b0 = _grid_to_world_tpl(tpl, cut_f, 0.0)
				b1 = _grid_to_world_tpl(tpl, cut_f, rows_f)
				b2 = b1 + Vector2(0.0, bank_h)
				b3 = b0 + Vector2(0.0, bank_h)
			"NW":
				p0 = _grid_to_world_tpl(tpl, -pad_out, -pad_back)
				p1 = _grid_to_world_tpl(tpl, cut_f, -pad_back)
				p2 = _grid_to_world_tpl(tpl, cut_f, rows_f + pad_out)
				p3 = _grid_to_world_tpl(tpl, -pad_out, rows_f + pad_out)
				b0 = _grid_to_world_tpl(tpl, cut_f, 0.0)
				b1 = _grid_to_world_tpl(tpl, cut_f, rows_f)
				b2 = b1 + Vector2(0.0, bank_h)
				b3 = b0 + Vector2(0.0, bank_h)
			"NE":
				p0 = _grid_to_world_tpl(tpl, -pad_back, -pad_out)
				p1 = _grid_to_world_tpl(tpl, cols_f + pad_out, -pad_out)
				p2 = _grid_to_world_tpl(tpl, cols_f + pad_out, cut_f)
				p3 = _grid_to_world_tpl(tpl, -pad_back, cut_f)
				b0 = _grid_to_world_tpl(tpl, 0.0, cut_f)
				b1 = _grid_to_world_tpl(tpl, cols_f, cut_f)
				b2 = b1 + Vector2(0.0, bank_h)
				b3 = b0 + Vector2(0.0, bank_h)
			_:
				# SW（預設）
				p0 = _grid_to_world_tpl(tpl, -pad_back, cut_f)
				p1 = _grid_to_world_tpl(tpl, cols_f + pad_out, cut_f)
				p2 = _grid_to_world_tpl(tpl, cols_f + pad_out, rows_f + pad_out)
				p3 = _grid_to_world_tpl(tpl, -pad_back, rows_f + pad_out)
				b0 = _grid_to_world_tpl(tpl, 0.0, cut_f)
				b1 = _grid_to_world_tpl(tpl, cols_f, cut_f)
				b2 = b1 + Vector2(0.0, bank_h)
				b3 = b0 + Vector2(0.0, bank_h)
		_sea_poly = PackedVector2Array([p0, p1, p2, p3])
		_sea_uvs = PackedVector2Array([
			p0 / tile_sz,
			p1 / tile_sz,
			p2 / tile_sz,
			p3 / tile_sz,
		])
		_shore_band_poly = PackedVector2Array([b0, b1, b2, b3])
		queue_redraw()

	func _draw() -> void:
		if _assets == null or _sea_poly.size() < 4:
			return
		var sea_tex: Texture2D = _assets.get_texture(_sea_key)
		if sea_tex != null:
			var cols := PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE, Color.WHITE])
			draw_polygon(_sea_poly, cols, _sea_uvs, sea_tex)
		if _port_tier <= PORT_TIER_T0_MAX and _shore_band_poly.size() == 4:
			# T0 漁村／市鎮天然沙泥灘緩坡（柔和透明度融入駁岸底圖，避免雙重硬邊線）
			draw_colored_polygon(_shore_band_poly, Color(0.76, 0.67, 0.50, 0.28))
			draw_line(_shore_band_poly[0], _shore_band_poly[1], Color(0.60, 0.50, 0.36, 0.20), 1.0, true)


class CityWorldCanvas extends Control:
	var _assets: AssetProvider = null
	var _biomes_cfg: Dictionary = {}
	var _v2_buildings: Dictionary = {}
	var _port_tier: int = 1
	var _foam_phase: float = 0.0
	var _snapshot: Dictionary = {}
	var _grid_overlay_visible: bool = false
	var _preview_plan: Dictionary = {}
	var _valid_placements: Array = []
	var _valid_cell_set: Dictionary = {}
	var _hovered_bldg_id: String = ""
	var _origin_x: float = 1600.0
	var _origin_y: float = -488.0
	var _step_x: float = 40.0
	var _step_y: float = 20.0
	var _cols: int = 74
	var _rows: int = 74
	var _sprite_scale_permille: int = 625
	var _road_map: Dictionary = {}
	var _plaza_map: Dictionary = {}
	var _quay_map: Dictionary = {}
	var _dead_pocket_cells: Dictionary = {}
	var _draw_items_cache: Array = []
	var _wall_survey_cache: Array = []
	var _zone_overlay_cache: Array = []
	var _draw_call_count: int = 0
	var _last_quay_stats: Dictionary = {"rendered": false, "port_tier": 1, "wall_h_px": 0.0, "tile_keys": []}
	var _foam_overlay_ref: Control = null
	var _delegate_ysort: bool = false
	var _draw_base_map: bool = true

	func set_delegated_layers(delegate_ysort: bool, draw_base_map: bool) -> void:
		_delegate_ysort = delegate_ysort
		_draw_base_map = draw_base_map

	func bind_foam_overlay(overlay: Control) -> void:
		_foam_overlay_ref = overlay

	func get_draw_call_count() -> int:
		return _draw_call_count

	func get_last_quay_stats() -> Dictionary:
		return _last_quay_stats.duplicate(true)

	func was_quay_rendered() -> bool:
		return bool(_last_quay_stats.get("rendered", false))

	func get_snapshot_template() -> Dictionary:
		return _snapshot.get("template", {}) as Dictionary

	func set_v2_context(biomes_cfg: Dictionary, v2_buildings: Dictionary, port_tier: int) -> void:
		_biomes_cfg = biomes_cfg
		_v2_buildings = v2_buildings
		_port_tier = clampi(port_tier, 1, 5)
		var tpl_cur: Dictionary = _snapshot.get("template", {}) as Dictionary
		if not tpl_cur.is_empty():
			_last_quay_stats = _compute_quay_stats(tpl_cur)

	func set_foam_phase(phase: float) -> void:
		_foam_phase = phase
		if _foam_overlay_ref != null and _foam_overlay_ref.has_method("set_foam_phase"):
			_foam_overlay_ref.call("set_foam_phase", phase)

	func get_draw_items_cache() -> Array:
		return _draw_items_cache

	func get_wall_survey_cache() -> Array:
		return _wall_survey_cache

	func get_road_map() -> Dictionary:
		return _road_map

	func setup_canvas(p_assets: AssetProvider) -> void:
		_assets = p_assets
		size = Vector2(WORLD_W, WORLD_H)
		custom_minimum_size = Vector2(WORLD_W, WORLD_H)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func apply_snapshot(snap: Dictionary) -> void:
		_snapshot = snap
		var tpl: Dictionary = snap.get("template", {})
		if not tpl.is_empty():
			_origin_x = float(tpl.get("origin_x", 1600))
			_origin_y = float(tpl.get("origin_y", -488))
			_step_x = float(tpl.get("iso_step_x", 40))
			_step_y = float(tpl.get("iso_step_y", 20))
			_cols = int(tpl.get("cols", 74))
			_rows = int(tpl.get("rows", 74))
			_sprite_scale_permille = int(tpl.get("sprite_scale_permille", 625))
			_plaza_map = tpl.get("plaza_reserved", {}) as Dictionary
			_quay_map = tpl.get("quay_cells", {}) as Dictionary
		if snap.has("port_tier"):
			_port_tier = clampi(int(snap.get("port_tier", _port_tier)), 1, 5)
		_road_map.clear()
		for r_v in snap.get("roads", []):
			var r: Dictionary = r_v
			var k: int = (int(r["gy"]) << 16) | (int(r["gx"]) & 0xFFFF)
			_road_map[k] = String(r["style"])
		_rebuild_draw_items()
		_rebuild_zone_overlay_cache()
		_last_quay_stats = _compute_quay_stats(tpl)
		queue_redraw()
		if _foam_overlay_ref != null:
			_foam_overlay_ref.queue_redraw()

	func set_grid_overlay_visible(show_grid: bool) -> void:
		_grid_overlay_visible = show_grid
		queue_redraw()

	func is_grid_overlay_visible() -> bool:
		return _grid_overlay_visible

	func set_preview_plan(plan: Dictionary) -> void:
		_preview_plan = plan.duplicate(true)

	func preview_plan() -> Dictionary:
		return _preview_plan

	static func _collect_cell_set(raw_v: Variant) -> Dictionary:
		var out: Dictionary = {}
		if raw_v is Dictionary:
			return raw_v as Dictionary
		if raw_v is Array:
			for c_v in (raw_v as Array):
				if c_v is Array and (c_v as Array).size() >= 2:
					var c: Array = c_v as Array
					out[(int(c[1]) << 16) | (int(c[0]) & 0xFFFF)] = true
		return out

	func set_valid_placements(placements: Array) -> void:
		_valid_placements.clear()
		_valid_cell_set.clear()
		var tpl: Dictionary = _snapshot.get("template", {}) as Dictionary
		var wall_in: Dictionary = tpl.get("wall_inner", {}) as Dictionary
		var wall_out: Dictionary = tpl.get("wall_outer", {}) as Dictionary
		var wall_corr_in: Dictionary = _collect_cell_set(tpl.get("wall_corridor_inner", null))
		var wall_corr_out: Dictionary = _collect_cell_set(tpl.get("wall_corridor_outer", null))
		var water_set: Dictionary = tpl.get("water_cells", {}) as Dictionary
		var quay_set: Dictionary = tpl.get("quay_cells", {}) as Dictionary
		var plaza_set: Dictionary = _plaza_map if not _plaza_map.is_empty() else (tpl.get("plaza_reserved", {}) as Dictionary)
		var occ_set: Dictionary = {}
		for b_v in _snapshot.get("buildings", []):
			if not (b_v is Dictionary):
				continue
			var b: Dictionary = b_v
			var bx: int = int(b.get("gx", 0))
			var by: int = int(b.get("gy", 0))
			var bw: int = maxi(1, int(b.get("w", 1)))
			var bh: int = maxi(1, int(b.get("h", 1)))
			for dy in range(bh):
				for dx in range(bw):
					occ_set[((by + dy) << 16) | ((bx + dx) & 0xFFFF)] = true
		for p_v in placements:
			if not (p_v is Dictionary):
				continue
			var p: Dictionary = p_v
			var gx0: int = int(p.get("gx", 0))
			var gy0: int = int(p.get("gy", 0))
			var pw: int = maxi(1, int(p.get("w", 2)))
			var ph: int = maxi(1, int(p.get("h", 2)))
			var blocked: bool = false
			for dy in range(ph):
				for dx in range(pw):
					var ck: int = ((gy0 + dy) << 16) | ((gx0 + dx) & 0xFFFF)
					if (
						wall_in.has(ck)
						or wall_out.has(ck)
						or wall_corr_in.has(ck)
						or wall_corr_out.has(ck)
						or water_set.has(ck)
						or quay_set.has(ck)
						or plaza_set.has(ck)
						or _road_map.has(ck)
						or occ_set.has(ck)
					):
						blocked = true
						break
				if blocked:
					break
			if blocked:
				continue
			_valid_placements.append(p.duplicate(true))
			for dy2 in range(ph):
				for dx2 in range(pw):
					var ck2: int = ((gy0 + dy2) << 16) | ((gx0 + dx2) & 0xFFFF)
					_valid_cell_set[ck2] = true

	func get_valid_placements() -> Array:
		return _valid_placements

	func get_valid_cell_set() -> Dictionary:
		return _valid_cell_set.duplicate()

	func set_hovered_building(bid: String) -> void:
		if _hovered_bldg_id != bid:
			_hovered_bldg_id = bid
			queue_redraw()

	static func _in_rect(rect: Dictionary, gx: int, gy: int) -> bool:
		if rect.is_empty():
			return false
		return gx >= int(rect.get("gx_min", 0)) and gx <= int(rect.get("gx_max", -1)) and gy >= int(rect.get("gy_min", 0)) and gy <= int(rect.get("gy_max", -1))

	func _rebuild_zone_overlay_cache() -> void:
		_zone_overlay_cache.clear()
		var tpl: Dictionary = _snapshot.get("template", {})
		if tpl.is_empty():
			return
		var z_a: Dictionary = tpl.get("zone_a_rect", {}) as Dictionary
		var z_b: Dictionary = tpl.get("zone_b_rect", {}) as Dictionary
		var water_set: Dictionary = tpl.get("water_cells", {}) as Dictionary
		var quay_set: Dictionary = tpl.get("quay_cells", {}) as Dictionary
		var wall_in: Dictionary = tpl.get("wall_inner", {}) as Dictionary
		var wall_out: Dictionary = tpl.get("wall_outer", {}) as Dictionary
		var wall_corr_in: Dictionary = _collect_cell_set(tpl.get("wall_corridor_inner", null))
		var wall_corr_out: Dictionary = _collect_cell_set(tpl.get("wall_corridor_outer", null))
		var occ_set: Dictionary = {}
		for b_v in _snapshot.get("buildings", []):
			var b: Dictionary = b_v
			var bx: int = int(b["gx"])
			var by: int = int(b["gy"])
			var bw: int = int(b["w"])
			var bh: int = int(b["h"])
			for dy in range(bh):
				for dx in range(bw):
					occ_set[((by + dy) << 16) | ((bx + dx) & 0xFFFF)] = true
		var c_zone_a := Color(0.84, 0.70, 0.38, 0.14)
		var c_zone_b := Color(0.38, 0.62, 0.60, 0.12)
		var c_blocked := Color(0.70, 0.24, 0.20, 0.26)
		for gy in range(_rows):
			for gx in range(_cols):
				var k: int = (gy << 16) | (gx & 0xFFFF)
				var col: Color
				if water_set.has(k):
					continue
				elif quay_set.has(k) or _plaza_map.has(k) or wall_in.has(k) or wall_out.has(k) or wall_corr_in.has(k) or wall_corr_out.has(k):
					col = c_blocked
				elif occ_set.has(k) or _road_map.has(k):
					continue
				elif _in_rect(z_a, gx, gy):
					col = c_zone_a
				elif _in_rect(z_b, gx, gy):
					col = c_zone_b
				else:
					continue
				var poly := PackedVector2Array([
					grid_to_world(float(gx), float(gy)),
					grid_to_world(float(gx + 1), float(gy)),
					grid_to_world(float(gx + 1), float(gy + 1)),
					grid_to_world(float(gx), float(gy + 1)),
				])
				_zone_overlay_cache.append([poly, col])

	func grid_to_world(gx: float, gy: float) -> Vector2:
		return Vector2(
			_origin_x + (gx - gy) * _step_x,
			_origin_y + (gx + gy) * _step_y
		)

	func world_to_grid(pos: Vector2) -> Vector2i:
		var dx: float = (pos.x - _origin_x) / _step_x
		var dy: float = (pos.y - _origin_y) / _step_y
		var gx: int = int(floor((dy + dx) * 0.5))
		var gy: int = int(floor((dy - dx) * 0.5))
		return Vector2i(gx, gy)

	func _is_road_or_plaza(gx: int, gy: int) -> bool:
		var k: int = (gy << 16) | (gx & 0xFFFF)
		return _road_map.has(k) or _plaza_map.has(k) or _quay_map.has(k)

	static func resolve_road_tile_for_mask(style: String, mask: int) -> Dictionary:
		var prefix: String = "road_bluestone" if style == "bluestone" else "road_dirt"
		var m: int = mask & 15
		var idx: String = "03"
		match m:
			15:
				idx = "03"
			7, 11, 13, 14:
				idx = "04"
			3, 6, 9, 12:
				idx = "05"
			2, 8, 10:
				idx = "02"
			5:
				idx = "01"
			1, 4:
				idx = "06"
			_:
				idx = "01"
		return {"key": "%s_%s" % [prefix, idx], "rot_steps": 0, "flip_h": false}

	static func _resolve_road_uv_spec(use_bluestone: bool, mask: int) -> Dictionary:
		var prefix: String = "road_bluestone" if use_bluestone else "road_dirt"
		var m: int = mask & 15
		# 01=NE+SW(5), 02=NW+SE(10), 03=Cross(15)
		# bluestone_04=closed SE(13), dirt_04=closed NW(7)
		# bluestone_05=open SW+NW(12), dirt_05=open SE+SW(6)
		# 06=dead-end open SW(4)
		match m:
			15:
				return {"key": "%s_03" % prefix, "rot": 0}
			5:
				return {"key": "%s_01" % prefix, "rot": 0}
			10:
				return {"key": "%s_02" % prefix, "rot": 0}
			13:
				return {"key": "%s_04" % prefix, "rot": 0 if use_bluestone else 2}
			11:
				return {"key": "%s_04" % prefix, "rot": 1 if use_bluestone else 3}
			7:
				return {"key": "%s_04" % prefix, "rot": 2 if use_bluestone else 0}
			14:
				return {"key": "%s_04" % prefix, "rot": 3 if use_bluestone else 1}
			12:
				return {"key": "%s_05" % prefix, "rot": 0 if use_bluestone else 1}
			9:
				return {"key": "%s_05" % prefix, "rot": 1 if use_bluestone else 2}
			3:
				return {"key": "%s_05" % prefix, "rot": 2 if use_bluestone else 3}
			6:
				return {"key": "%s_05" % prefix, "rot": 3 if use_bluestone else 0}
			4:
				return {"key": "%s_06" % prefix, "rot": 0}
			8:
				return {"key": "%s_06" % prefix, "rot": 1}
			1:
				return {"key": "%s_06" % prefix, "rot": 2}
			2:
				return {"key": "%s_06" % prefix, "rot": 3}
			_:
				return {"key": "%s_01" % prefix, "rot": 0}

	static func compute_wall_ring_segment_states(total_count: int, progress_permille: int, vanguard_count: int = 3) -> Dictionary:
		var total: int = maxi(0, total_count)
		if total == 0:
			return {"built_count": 0, "vanguard_end": 0, "total": 0}
		var pm: int = clampi(progress_permille, 0, 1000)
		if pm >= 1000:
			return {"built_count": total, "vanguard_end": total, "total": total}
		var built_count: int = clampi((total * pm) / 1000, 0, total)
		var v_len: int = maxi(0, vanguard_count)
		var vanguard_end: int = mini(total, built_count + v_len)
		return {"built_count": built_count, "vanguard_end": vanguard_end, "total": total}

	func _road_mask_at(gx: int, gy: int, extra_set: Dictionary = {}) -> int:
		var has_ne: bool = _is_road_or_plaza(gx, gy - 1) or extra_set.has(((gy - 1) << 16) | (gx & 0xFFFF))
		var has_se: bool = _is_road_or_plaza(gx + 1, gy) or extra_set.has((gy << 16) | ((gx + 1) & 0xFFFF))
		var has_sw: bool = _is_road_or_plaza(gx, gy + 1) or extra_set.has(((gy + 1) << 16) | (gx & 0xFFFF))
		var has_nw: bool = _is_road_or_plaza(gx - 1, gy) or extra_set.has((gy << 16) | ((gx - 1) & 0xFFFF))
		var m_ne: bool = has_ne
		var m_se: bool = has_se
		var m_sw: bool = has_sw
		var m_nw: bool = has_nw
		# 鄰接廣場邊界時消除平行鄰格之假丁字路緣（保留真實轉角、支路丁字與十字路口）
		if has_nw and has_se and not (has_ne and has_sw):
			if has_ne and (_is_road_or_plaza(gx - 1, gy - 1) or extra_set.has(((gy - 1) << 16) | ((gx - 1) & 0xFFFF))) and (_is_road_or_plaza(gx + 1, gy - 1) or extra_set.has(((gy - 1) << 16) | ((gx + 1) & 0xFFFF))):
				m_ne = false
			if has_sw and (_is_road_or_plaza(gx - 1, gy + 1) or extra_set.has(((gy + 1) << 16) | ((gx - 1) & 0xFFFF))) and (_is_road_or_plaza(gx + 1, gy + 1) or extra_set.has(((gy + 1) << 16) | ((gx + 1) & 0xFFFF))):
				m_sw = false
		if has_ne and has_sw and not (has_nw and has_se):
			if has_se and (_is_road_or_plaza(gx + 1, gy - 1) or extra_set.has(((gy - 1) << 16) | ((gx + 1) & 0xFFFF))) and (_is_road_or_plaza(gx + 1, gy + 1) or extra_set.has(((gy + 1) << 16) | ((gx + 1) & 0xFFFF))):
				m_se = false
			if has_nw and (_is_road_or_plaza(gx - 1, gy - 1) or extra_set.has(((gy - 1) << 16) | ((gx - 1) & 0xFFFF))) and (_is_road_or_plaza(gx - 1, gy + 1) or extra_set.has(((gy + 1) << 16) | ((gx - 1) & 0xFFFF))):
				m_nw = false
		var m: int = 0
		if m_ne:
			m |= 1
		if m_se:
			m |= 2
		if m_sw:
			m |= 4
		if m_nw:
			m |= 8
		return m

	func _use_bluestone_for_style(style: String) -> bool:
		var tier_cfg: Dictionary = _biomes_cfg.get("port_tier_thresholds", {}) as Dictionary
		var t0_max: int = int(tier_cfg.get("t0_max_port_tier", PORT_TIER_T0_MAX))
		var all_bs_tier: int = int(tier_cfg.get("t1_port_tier_all_bluestone", PORT_TIER_ALL_BLUESTONE))
		if _port_tier <= t0_max:
			return false
		if _port_tier >= all_bs_tier:
			return true
		return style == "bluestone"

	func _draw_diamond_tile_uv(key: String, gx: int, gy: int, rot_steps: int = 0, mod: Color = Color.WHITE) -> bool:
		return _draw_diamond_tile_uv_on(self, key, gx, gy, rot_steps, mod)

	func _draw_diamond_tile_uv_on(target: CanvasItem, key: String, gx: int, gy: int, rot_steps: int = 0, mod: Color = Color.WHITE) -> bool:
		var tex: Texture2D = _tex(key)
		if tex == null or target == null:
			return false
		var d_map: Dictionary = _biomes_cfg.get("tile_top_diamonds_px", {}) as Dictionary
		var uv_spec: Dictionary = d_map.get(key, {}) as Dictionary
		var raw_uvs: Array = []
		if uv_spec.has("pts") and uv_spec.has("w") and uv_spec.has("h"):
			var tw: float = maxf(1.0, float(int(uv_spec["w"])))
			var th: float = maxf(1.0, float(int(uv_spec["h"])))
			var pts_arr: Array = uv_spec["pts"] as Array
			for p_v in pts_arr:
				var p: Array = p_v as Array
				raw_uvs.append(Vector2(float(int(p[0])) / tw, float(int(p[1])) / th))
		if raw_uvs.size() != 4:
			raw_uvs = [Vector2(0.5, 0.25), Vector2(0.88, 0.50), Vector2(0.5, 0.75), Vector2(0.12, 0.50)]
		var r: int = ((rot_steps % 4) + 4) % 4
		var uvs := PackedVector2Array([
			raw_uvs[(0 - r + 4) % 4] as Vector2,
			raw_uvs[(1 - r + 4) % 4] as Vector2,
			raw_uvs[(2 - r + 4) % 4] as Vector2,
			raw_uvs[(3 - r + 4) % 4] as Vector2,
		])
		var poly := PackedVector2Array([
			grid_to_world(float(gx), float(gy)),
			grid_to_world(float(gx + 1), float(gy)),
			grid_to_world(float(gx + 1), float(gy + 1)),
			grid_to_world(float(gx), float(gy + 1)),
		])
		var cols := PackedColorArray([mod, mod, mod, mod])
		target.draw_polygon(poly, cols, uvs, tex)
		return true

	func _is_adjacent_to_plaza(gx: int, gy: int) -> bool:
		if _plaza_map.is_empty():
			return false
		return (
			_plaza_map.has(((gy - 1) << 16) | (gx & 0xFFFF))
			or _plaza_map.has((gy << 16) | ((gx + 1) & 0xFFFF))
			or _plaza_map.has(((gy + 1) << 16) | (gx & 0xFFFF))
			or _plaza_map.has((gy << 16) | ((gx - 1) & 0xFFFF))
		)

	func _draw_road_tile(style: String, mask: int, gx: int, gy: int, mod: Color = Color.WHITE) -> void:
		_draw_road_tile_on(self, style, mask, gx, gy, mod)

	func _draw_road_tile_on(target: CanvasItem, style: String, mask: int, gx: int, gy: int, mod: Color = Color.WHITE) -> void:
		var use_bs: bool = _use_bluestone_for_style(style)
		var adj_plaza: bool = (not use_bs) and _is_adjacent_to_plaza(gx, gy)
		var tile_mod: Color = Color(mod.r * 0.96, mod.g * 0.94, mod.b * 0.89, mod.a) if adj_plaza else mod
		var uv_spec: Dictionary = _resolve_road_uv_spec(use_bs, mask)
		var rkey: String = String(uv_spec["key"])
		var rot: int = int(uv_spec["rot"])
		_draw_diamond_tile_uv_on(target, rkey, gx, gy, rot, tile_mod)
		# 非連通邊極淡暖石路緣收邊，避免路面與地域底圖接縫過軟（不繪製生硬黑線）
		var curb_col := Color(0.42, 0.35, 0.24, 0.14 * mod.a) if not use_bs else Color(0.32, 0.30, 0.26, 0.20 * mod.a)
		var soft_col := Color(0.50, 0.44, 0.34, 0.08 * mod.a)
		var p_n: Vector2 = grid_to_world(float(gx), float(gy))
		var p_e: Vector2 = grid_to_world(float(gx + 1), float(gy))
		var p_s: Vector2 = grid_to_world(float(gx + 1), float(gy + 1))
		var p_w: Vector2 = grid_to_world(float(gx), float(gy + 1))
		if (mask & ROAD_BIT_NE) == 0 and (not adj_plaza or not _is_road_or_plaza(gx, gy - 1)):
			if adj_plaza:
				target.draw_line(p_n, p_e, soft_col, 2.2, true)
			target.draw_line(p_n, p_e, curb_col, 1.0, true)
		if (mask & ROAD_BIT_SE) == 0 and (not adj_plaza or not _is_road_or_plaza(gx + 1, gy)):
			if adj_plaza:
				target.draw_line(p_e, p_s, soft_col, 2.2, true)
			target.draw_line(p_e, p_s, curb_col, 1.0, true)
		if (mask & ROAD_BIT_SW) == 0 and (not adj_plaza or not _is_road_or_plaza(gx, gy + 1)):
			if adj_plaza:
				target.draw_line(p_s, p_w, soft_col, 2.2, true)
			target.draw_line(p_s, p_w, curb_col, 1.0, true)
		if (mask & ROAD_BIT_NW) == 0 and (not adj_plaza or not _is_road_or_plaza(gx - 1, gy)):
			if adj_plaza:
				target.draw_line(p_w, p_n, soft_col, 2.2, true)
			target.draw_line(p_w, p_n, curb_col, 1.0, true)

	func _draw_plaza_cells(tpl: Dictionary) -> void:
		var plaza_pts: Array = tpl.get("plaza_pts", []) as Array
		if plaza_pts.is_empty():
			return
		var min_gx: int = _cols
		var max_gx: int = -1
		var min_gy: int = _rows
		var max_gy: int = -1
		for p_v in plaza_pts:
			var p: Array = p_v as Array
			var pgx: int = int(p[0])
			var pgy: int = int(p[1])
			min_gx = mini(min_gx, pgx)
			max_gx = maxi(max_gx, pgx)
			min_gy = mini(min_gy, pgy)
			max_gy = maxi(max_gy, pgy)
		var cx: int = int((min_gx + max_gx) / 2)
		var cy: int = int((min_gy + max_gy) / 2)
		var tier_cfg: Dictionary = _biomes_cfg.get("port_tier_thresholds", {}) as Dictionary
		var t0_max: int = int(tier_cfg.get("t0_max_port_tier", PORT_TIER_T0_MAX))
		var t2_min: int = int(tier_cfg.get("t2_min_port_tier", PORT_TIER_T2_MIN))
		for p_v2 in plaza_pts:
			var p2: Array = p_v2 as Array
			var gx: int = int(p2[0])
			var gy: int = int(p2[1])
			var pkey: String = "plaza_01"
			if _port_tier > t0_max:
				var is_center: bool = (absi(gx - cx) <= 1 and absi(gy - cy) <= 1)
				var is_rim: bool = (gx == min_gx or gx == max_gx or gy == min_gy or gy == max_gy)
				if is_center and (gx == cx and gy == cy):
					pkey = "plaza_03"
				elif _port_tier >= t2_min and is_rim:
					pkey = "plaza_04"
				else:
					pkey = "plaza_02"
			# Remove random 4-way rotation for plaza_01 to keep natural aligned paving
			var rot_v: int = 0
			_draw_diamond_tile_uv(pkey, gx, gy, rot_v)

	func _draw_plaza_edge_bridges(tpl: Dictionary) -> void:
		var plaza_pts: Array = tpl.get("plaza_pts", []) as Array
		if plaza_pts.is_empty():
			return
		var tex_01: Texture2D = _tex("plaza_edge_01")
		var tex_02: Texture2D = _tex("plaza_edge_02")
		if tex_01 == null and tex_02 == null:
			return
		var d_map: Dictionary = _biomes_cfg.get("tile_top_diamonds_px", {}) as Dictionary
		var s01: Dictionary = d_map.get("plaza_edge_01", {}) as Dictionary
		var s02: Dictionary = d_map.get("plaza_edge_02", {}) as Dictionary
		var uv_for: Callable = func(spec: Dictionary) -> Array:
			var out: Array = []
			if spec.has("pts") and spec.has("w") and spec.has("h"):
				var tw: float = maxf(1.0, float(int(spec["w"])))
				var th: float = maxf(1.0, float(int(spec["h"])))
				for p_v in (spec["pts"] as Array):
					var p: Array = p_v as Array
					out.append(Vector2(float(int(p[0])) / tw, float(int(p[1])) / th))
			if out.size() != 4:
				out = [Vector2(0.5, 0.27), Vector2(0.91, 0.50), Vector2(0.5, 0.75), Vector2(0.08, 0.50)]
			return out
		var u01: Array = uv_for.call(s01)
		var u02: Array = uv_for.call(s02)
		var mod_col := Color(1.0, 1.0, 1.0, 0.90)
		var cols := PackedColorArray([mod_col, mod_col, mod_col, mod_col])
		var band_frac: float = 0.42
		for p_v in plaza_pts:
			var p: Array = p_v as Array
			var gx: int = int(p[0])
			var gy: int = int(p[1])
			var pn: Vector2 = grid_to_world(float(gx), float(gy))
			var pe: Vector2 = grid_to_world(float(gx + 1), float(gy))
			var ps: Vector2 = grid_to_world(float(gx + 1), float(gy + 1))
			var pw: Vector2 = grid_to_world(float(gx), float(gy + 1))
			# NE 邊界（鄰格 gx, gy-1 非廣場）→ plaza_edge_02 柔邊石緣帶
			if tex_02 != null and not _plaza_map.has(((gy - 1) << 16) | (gx & 0xFFFF)):
				var p_ne_in_n: Vector2 = pn.lerp(pw, band_frac)
				var p_ne_in_e: Vector2 = pe.lerp(ps, band_frac)
				var poly_ne := PackedVector2Array([pn, pe, p_ne_in_e, p_ne_in_n])
				var uv_ne := PackedVector2Array([u02[0], u02[1], u02[1].lerp(u02[2], 0.36), u02[0].lerp(u02[3], 0.36)])
				draw_polygon(poly_ne, cols, uv_ne, tex_02)
			# SW 邊界（鄰格 gx, gy+1 非廣場）→ plaza_edge_02 柔邊石緣帶
			if tex_02 != null and not _plaza_map.has(((gy + 1) << 16) | (gx & 0xFFFF)):
				var p_sw_in_s: Vector2 = ps.lerp(pe, band_frac)
				var p_sw_in_w: Vector2 = pw.lerp(pn, band_frac)
				var poly_sw := PackedVector2Array([p_sw_in_w, p_sw_in_s, ps, pw])
				var uv_sw := PackedVector2Array([u02[2].lerp(u02[1], 0.36), u02[3].lerp(u02[0], 0.36), u02[3], u02[2]])
				draw_polygon(poly_sw, cols, uv_sw, tex_02)
			# NW 邊界（鄰格 gx-1, gy 非廣場）→ plaza_edge_01 柔邊石緣帶
			if tex_01 != null and not _plaza_map.has((gy << 16) | ((gx - 1) & 0xFFFF)):
				var p_nw_in_n: Vector2 = pn.lerp(pe, band_frac)
				var p_nw_in_w: Vector2 = pw.lerp(ps, band_frac)
				var poly_nw := PackedVector2Array([pn, p_nw_in_n, p_nw_in_w, pw])
				var uv_nw := PackedVector2Array([u01[0], u01[0].lerp(u01[1], 0.36), u01[3].lerp(u01[2], 0.36), u01[3]])
				draw_polygon(poly_nw, cols, uv_nw, tex_01)
			# SE 邊界（鄰格 gx+1, gy 非廣場）→ plaza_edge_01 柔邊石緣帶
			if tex_01 != null and not _plaza_map.has((gy << 16) | ((gx + 1) & 0xFFFF)):
				var p_se_in_e: Vector2 = pe.lerp(pn, band_frac)
				var p_se_in_s: Vector2 = ps.lerp(pw, band_frac)
				var poly_se := PackedVector2Array([p_se_in_e, pe, ps, p_se_in_s])
				var uv_se := PackedVector2Array([u01[1].lerp(u01[0], 0.36), u01[1], u01[2], u01[2].lerp(u01[3], 0.36)])
				draw_polygon(poly_se, cols, uv_se, tex_01)

	func _draw_quay_segment(quay_key: String, deck_pts: PackedVector2Array, wall_pts: PackedVector2Array, frac_start: float, frac_end: float, flip_x: bool) -> void:
		var tex: Texture2D = _tex(quay_key)
		if tex == null:
			return
		var q_map: Dictionary = _biomes_cfg.get("quay_face_uv_px", {}) as Dictionary
		var spec: Dictionary = q_map.get(quay_key, {}) as Dictionary
		if not spec.has("deck") or not spec.has("wall"):
			return
		var tw: float = maxf(1.0, float(int(spec.get("w", 512))))
		var th: float = maxf(1.0, float(int(spec.get("h", 512))))
		var d_raw: Array = spec["deck"] as Array
		var w_raw: Array = spec["wall"] as Array
		var d0 := Vector2(float(int((d_raw[0] as Array)[0])) / tw, float(int((d_raw[0] as Array)[1])) / th)
		var d1 := Vector2(float(int((d_raw[1] as Array)[0])) / tw, float(int((d_raw[1] as Array)[1])) / th)
		var d2 := Vector2(float(int((d_raw[2] as Array)[0])) / tw, float(int((d_raw[2] as Array)[1])) / th)
		var d3 := Vector2(float(int((d_raw[3] as Array)[0])) / tw, float(int((d_raw[3] as Array)[1])) / th)
		var du0: Vector2 = d0.lerp(d1, frac_start)
		var du1: Vector2 = d0.lerp(d1, frac_end)
		var du2: Vector2 = d3.lerp(d2, frac_end)
		var du3: Vector2 = d3.lerp(d2, frac_start)
		var d_uvs := PackedVector2Array([du1, du0, du3, du2]) if flip_x else PackedVector2Array([du0, du1, du2, du3])
		var cols := PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE, Color.WHITE])
		draw_polygon(deck_pts, cols, d_uvs, tex)
		if wall_pts.size() == 4:
			var w0 := Vector2(float(int((w_raw[0] as Array)[0])) / tw, float(int((w_raw[0] as Array)[1])) / th)
			var w1 := Vector2(float(int((w_raw[1] as Array)[0])) / tw, float(int((w_raw[1] as Array)[1])) / th)
			var w2 := Vector2(float(int((w_raw[2] as Array)[0])) / tw, float(int((w_raw[2] as Array)[1])) / th)
			var w3 := Vector2(float(int((w_raw[3] as Array)[0])) / tw, float(int((w_raw[3] as Array)[1])) / th)
			var wu0: Vector2 = w0.lerp(w1, frac_start)
			var wu1: Vector2 = w0.lerp(w1, frac_end)
			var wu2: Vector2 = w3.lerp(w2, frac_end)
			var wu3: Vector2 = w3.lerp(w2, frac_start)
			var w_uvs := PackedVector2Array([wu1, wu0, wu3, wu2]) if flip_x else PackedVector2Array([wu0, wu1, wu2, wu3])
			draw_polygon(wall_pts, cols, w_uvs, tex)

	func _compute_quay_stats(tpl: Dictionary) -> Dictionary:
		if tpl.is_empty():
			return {"rendered": false, "port_tier": _port_tier, "wall_h_px": 0.0, "tile_keys": []}
		var q_set: Dictionary = tpl.get("quay_cells", {}) as Dictionary
		if q_set.is_empty():
			return {"rendered": false, "port_tier": _port_tier, "wall_h_px": 0.0, "tile_keys": []}
		var tier_cfg: Dictionary = _biomes_cfg.get("port_tier_thresholds", {}) as Dictionary
		var all_bs_tier: int = int(tier_cfg.get("t1_port_tier_all_bluestone", PORT_TIER_ALL_BLUESTONE))
		var cb: Dictionary = CitySeaBaseLayer.detect_coast_bounds(tpl)
		var side: String = String(cb["side"])
		var coast_cfg: Dictionary = _biomes_cfg.get("coast_render", {}) as Dictionary
		var bank_h: float = float(int(coast_cfg.get("shore_bank_height_px", int(SHORE_BANK_DEFAULT_H))))
		var stone_h: float = float(int(coast_cfg.get("quay_wall_height_px", int(QUAY_DEFAULT_WALL_H))))
		var wall_h: float = bank_h if _port_tier <= 1 else stone_h
		var use_stone: bool = (_port_tier >= all_bs_tier)
		var qkey: String
		if side == "SW" or side == "NE":
			qkey = "quay_03" if use_stone else "quay_01"
		else:
			qkey = "quay_04" if use_stone else "quay_02"
		return {
			"rendered": true,
			"port_tier": _port_tier,
			"wall_h_px": wall_h,
			"tile_keys": [qkey],
		}

	func _draw_quay_embankment(tpl: Dictionary) -> void:
		_last_quay_stats = _compute_quay_stats(tpl)
		var tier_cfg: Dictionary = _biomes_cfg.get("port_tier_thresholds", {}) as Dictionary
		var all_bs_tier: int = int(tier_cfg.get("t1_port_tier_all_bluestone", PORT_TIER_ALL_BLUESTONE))
		var q_set: Dictionary = tpl.get("quay_cells", {}) as Dictionary
		if q_set.is_empty():
			return
		var cb: Dictionary = CitySeaBaseLayer.detect_coast_bounds(tpl)
		var side: String = String(cb["side"])
		var coast_cfg: Dictionary = _biomes_cfg.get("coast_render", {}) as Dictionary
		var seg_len: int = maxi(1, int(coast_cfg.get("quay_segment_cells", QUAY_DEFAULT_SEG_CELLS)))
		var bank_h: float = float(int(coast_cfg.get("shore_bank_height_px", int(SHORE_BANK_DEFAULT_H))))
		var stone_h: float = float(int(coast_cfg.get("quay_wall_height_px", int(QUAY_DEFAULT_WALL_H))))
		var wall_h: float = bank_h if _port_tier <= 1 else stone_h
		var use_stone: bool = (_port_tier >= all_bs_tier)
		var used_keys: Dictionary = {}
		var q_keys: Array = q_set.keys()
		q_keys.sort()
		var gx_min: int = _cols
		var gx_max: int = -1
		var gy_min: int = _rows
		var gy_max: int = -1
		for qk_v in q_keys:
			var qk: int = int(qk_v)
			var gx: int = qk & 0xFFFF
			var gy: int = qk >> 16
			gx_min = mini(gx_min, gx)
			gx_max = maxi(gx_max, gx)
			gy_min = mini(gy_min, gy)
			gy_max = maxi(gy_max, gy)
		if side == "SW" or side == "NE":
			var qy: int = gy_max if side == "SW" else gy_min
			var qkey_sw: String = "quay_03" if use_stone else "quay_01"
			used_keys[qkey_sw] = true
			var flip_ne: bool = (side == "NE")
			var gx_cur: int = gx_min
			while gx_cur <= gx_max:
				var span: int = mini(seg_len, gx_max - gx_cur + 1)
				var f0: float = float(gx_cur)
				var f1: float = float(gx_cur + span)
				var deck_pts := PackedVector2Array([
					grid_to_world(f0, float(qy)),
					grid_to_world(f1, float(qy)),
					grid_to_world(f1, float(qy + 1)),
					grid_to_world(f0, float(qy + 1)),
				])
				var wall_pts := PackedVector2Array()
				if side == "SW":
					var fl: Vector2 = grid_to_world(f0, float(qy + 1))
					var fr: Vector2 = grid_to_world(f1, float(qy + 1))
					wall_pts = PackedVector2Array([fl, fr, fr + Vector2(0.0, wall_h), fl + Vector2(0.0, wall_h)])
				_draw_quay_segment(qkey_sw, deck_pts, wall_pts, 0.0, float(span) / float(seg_len), flip_ne)
				gx_cur += span
		else:
			var qx: int = gx_max if side == "SE" else gx_min
			var qkey_se: String = "quay_04" if use_stone else "quay_02"
			used_keys[qkey_se] = true
			var flip_nw: bool = (side == "NW")
			var gy_cur: int = gy_min
			while gy_cur <= gy_max:
				var span2: int = mini(seg_len, gy_max - gy_cur + 1)
				var g0: float = float(gy_cur)
				var g1: float = float(gy_cur + span2)
				var deck_pts2 := PackedVector2Array([
					grid_to_world(float(qx), g1),
					grid_to_world(float(qx), g0),
					grid_to_world(float(qx + 1), g0),
					grid_to_world(float(qx + 1), g1),
				])
				var wall_pts2 := PackedVector2Array()
				if side == "SE":
					var fl2: Vector2 = grid_to_world(float(qx + 1), g1)
					var fr2: Vector2 = grid_to_world(float(qx + 1), g0)
					wall_pts2 = PackedVector2Array([fl2, fr2, fr2 + Vector2(0.0, wall_h), fl2 + Vector2(0.0, wall_h)])
				_draw_quay_segment(qkey_se, deck_pts2, wall_pts2, 0.0, float(span2) / float(seg_len), flip_nw)
				gy_cur += span2
		var tile_key_list: Array = used_keys.keys()
		tile_key_list.sort()
		_last_quay_stats = {
			"rendered": true,
			"port_tier": _port_tier,
			"wall_h_px": wall_h,
			"tile_keys": tile_key_list,
		}

	func _draw_coast_foam(tpl: Dictionary) -> void:
		draw_coast_foam_on(self, tpl, _foam_phase)

	func draw_coast_foam_on(target: CanvasItem, tpl: Dictionary, foam_phase: float) -> void:
		if target == null:
			return
		var q_set: Dictionary = tpl.get("quay_cells", {}) as Dictionary
		if q_set.is_empty():
			return
		var cb: Dictionary = CitySeaBaseLayer.detect_coast_bounds(tpl)
		var side: String = String(cb["side"])
		var coast_cfg: Dictionary = _biomes_cfg.get("coast_render", {}) as Dictionary
		var stride: int = maxi(1, int(coast_cfg.get("foam_stride_cells", FOAM_DEFAULT_STRIDE)))
		var fw: float = float(int(coast_cfg.get("foam_width_px", int(FOAM_DEFAULT_W))))
		var fh: float = float(int(coast_cfg.get("foam_height_px", int(FOAM_DEFAULT_H))))
		var outward: float = float(int(coast_cfg.get("foam_outward_offset_px", int(FOAM_DEFAULT_OUTWARD))))
		var alpha_base: float = float(int(coast_cfg.get("foam_alpha_base_permille", int(FOAM_ALPHA_BASE_DEFAULT * 1000.0)))) / 1000.0
		var alpha_amp: float = float(int(coast_cfg.get("foam_alpha_amp_permille", int(FOAM_ALPHA_AMP_DEFAULT * 1000.0)))) / 1000.0
		var instant_a: float = float(int(coast_cfg.get("foam_instant_alpha_permille", int(FOAM_INSTANT_ALPHA_DEFAULT * 1000.0)))) / 1000.0
		var is_inst: bool = UIMotion.is_instant()
		var foam_keys: Array = _biomes_cfg.get("foam_tile_keys", ["foam_01", "foam_02", "foam_03", "foam_04"]) as Array
		if foam_keys.is_empty():
			return
		var primary_foam: String = "foam_02" if (side == "SW" or side == "NE") else "foam_01"
		var q_keys: Array = q_set.keys()
		q_keys.sort()
		var idx: int = 0
		for qk_v in q_keys:
			var qk: int = int(qk_v)
			var gx: int = qk & 0xFFFF
			var gy: int = qk >> 16
			idx += 1
			if (idx % stride) != 0:
				continue
			var h: int = _deterministic_hash_4(gx, gy)
			var fkey: String = primary_foam if h < 3 else String(foam_keys[h % foam_keys.size()])
			var ftex: Texture2D = _tex(fkey)
			if ftex == null:
				continue
			var ctr: Vector2
			match side:
				"SE":
					ctr = grid_to_world(float(gx + 1) + 0.35, float(gy) + 0.5) + Vector2(outward * 0.5, outward * 0.65)
				"NW":
					ctr = grid_to_world(float(gx) - 0.35, float(gy) + 0.5) + Vector2(-outward * 0.5, -outward * 0.35)
				"NE":
					ctr = grid_to_world(float(gx) + 0.5, float(gy) - 0.35) + Vector2(outward * 0.35, -outward * 0.45)
				_:
					ctr = grid_to_world(float(gx) + 0.5, float(gy + 1) + 0.35) + Vector2(-outward * 0.35, outward * 0.85)
			var alpha_v: float = instant_a
			if not is_inst:
				alpha_v = clampf(alpha_base + sin(foam_phase + float(h) * 1.45 + float(gx + gy) * 0.37) * alpha_amp, 0.22, 0.88)
			var dst := Rect2(ctr.x - fw * 0.5, ctr.y - fh * 0.5, fw, fh)
			target.draw_texture_rect(ftex, dst, false, Color(1.0, 1.0, 1.0, alpha_v))

	func _tex(key: String) -> Texture2D:
		if _assets == null or key.is_empty():
			return null
		return _assets.get_texture(key)

	func _draw_sprite_at(key: String, anchor_world: Vector2, cfg: Dictionary, flip_h: bool = false, mod: Color = Color(1.0, 1.0, 1.0, 1.0)) -> void:
		var t: Texture2D = _tex(key)
		if t == null:
			return
		var g_scale: float = float(_sprite_scale_permille) / 1000.0
		var sc: float = (float(cfg["scale_num"]) / float(cfg["scale_den"])) * g_scale
		var draw_w: float = float(t.get_width()) * sc
		var draw_h: float = float(t.get_height()) * sc
		var ax: float = float(cfg["anchor_x"]) * sc
		var ay: float = float(cfg["anchor_y"]) * sc
		var dst := Rect2(anchor_world.x - ax, anchor_world.y - ay, draw_w, draw_h)
		if flip_h:
			draw_set_transform(Vector2(anchor_world.x * 2.0, 0.0), 0.0, Vector2(-1.0, 1.0))
			draw_texture_rect(t, dst, false, mod)
			draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
		else:
			draw_texture_rect(t, dst, false, mod)

	static func _sprite_cfg_for(kind: String, w: int, h: int, asset_key: String) -> Dictionary:
		if kind == "prop":
			return SPRITE_DRAW_CFG["well_1x1"]
		if kind == "foliage":
			if "Willow" in asset_key:
				return SPRITE_DRAW_CFG["willow_1x1"]
			return SPRITE_DRAW_CFG["pine_1x1"]
		if kind == "wall_gate":
			if asset_key.ends_with("_SE"):
				return SPRITE_DRAW_CFG["wall_gate_se"]
			return SPRITE_DRAW_CFG["wall_gate_sw"]
		if kind == "wall" or kind == "wall_construct" or kind == "plaza_landmark":
			return SPRITE_DRAW_CFG["unit_1x1"]
		if kind == "market":
			return SPRITE_DRAW_CFG["market_3x3"]
		if kind == "yamen":
			return SPRITE_DRAW_CFG["yamen_3x3"]
		if kind == "dock":
			return SPRITE_DRAW_CFG["dock_3x3"]
		if kind == "shipyard":
			return SPRITE_DRAW_CFG["shipyard_3x3"]
		if w >= 3 or h >= 3:
			return SPRITE_DRAW_CFG["bldg_3x3"]
		if w == 1 and h == 1:
			return SPRITE_DRAW_CFG["unit_1x1"]
		return SPRITE_DRAW_CFG["bldg_2x2"]

	static func _deterministic_hash_4(gx: int, gy: int) -> int:
		return ((gx * HASH_MUL_X) ^ (gy * HASH_MUL_Y)) & HASH_MASK_4

	static func _is_quay_allowed_kind(kind: String) -> bool:
		return kind == "dock" or kind == "shipyard"

	static func _strip_dir_and_anim_suffix(raw_key: String) -> String:
		var k: String = raw_key
		if k.ends_with("_anim_4x1"):
			k = k.substr(0, k.length() - 9)
		if k.ends_with("_SW") or k.ends_with("_SE") or k.ends_with("_NE") or k.ends_with("_NW"):
			k = k.substr(0, k.length() - 3)
		elif k.ends_with("_N") or k.ends_with("_E") or k.ends_with("_S") or k.ends_with("_W"):
			k = k.substr(0, k.length() - 2)
		return k

	static func _resolve_v2_base_key(raw_key: String, kind: String, facing: String, port_tier: int, v2_buildings: Dictionary) -> String:
		if raw_key.is_empty():
			return ""
		if LEGACY_PROP_KEYS.has(raw_key):
			return raw_key
		var base: String = _strip_dir_and_anim_suffix(raw_key)
		if LEGACY_BASE_ALIAS.has(base):
			base = String(LEGACY_BASE_ALIAS[base])
		var f_up: String = facing.strip_edges().to_upper()
		if base == "City_Ming_Wall_Straight_1x1":
			var st_dir: String = f_up if (f_up == "SW" or f_up == "SE" or f_up == "NE" or f_up == "NW") else "SW"
			return "%s_%s" % [base, st_dir]
		if base == "City_Ming_Wall_Corner_1x1":
			var cn_dir: String = f_up if (f_up == "N" or f_up == "E" or f_up == "S" or f_up == "W") else "S"
			return "%s_%s" % [base, cn_dir]
		if kind == "plaza_landmark":
			if port_tier <= PORT_TIER_T0_MAX:
				return PLAZA_LANDMARK_T0_KEY
			var lm_dir: String = "SE" if f_up == "SE" else "SW"
			return "%s_%s" % [PLAZA_LANDMARK_T1T2_PREFIX, lm_dir]
		if base == "City_Ming_Plaza_Landmark_T0_1x1":
			return PLAZA_LANDMARK_T0_KEY
		if port_tier <= PORT_TIER_T0_MAX:
			if CORE_T0_MAP.has(base):
				base = String(CORE_T0_MAP[base])
		else:
			if CORE_T1_REVERSE_MAP.has(base):
				base = String(CORE_T1_REVERSE_MAP[base])
		var dir_tag: String = "SE" if f_up == "SE" else "SW"
		var cand: String = "%s_%s" % [base, dir_tag]
		if v2_buildings.is_empty() or v2_buildings.has(cand):
			return cand
		var alt_tag: String = "SW" if dir_tag == "SE" else "SE"
		var alt: String = "%s_%s" % [base, alt_tag]
		if v2_buildings.has(alt):
			return alt
		return cand

	func _make_v2_draw_item(
			gx0: int, gy0: int, bw: int, bh: int,
			kind: String, sub_order: int, raw_key: String,
			facing: String, cfg: Dictionary, bldg_id: String) -> Dictionary:
		var base_key: String = _resolve_v2_base_key(raw_key, kind, facing, _port_tier, _v2_buildings)
		# G38 Wave 1-B §1.3: Layer 1 buildings are 100% static single-frame (zero *_anim_4x1 loading)
		var anim_frames: int = 1
		var use_anim: bool = false
		var draw_key: String = base_key
		var start_frame: int = 0
		var gx1: int = gx0 + bw
		var gy1: int = gy0 + bh
		return {
			"depth": gx1 + gy1,
			"gy": gy1,
			"gx": gx1,
			"gx0": gx0,
			"gy0": gy0,
			"gx1": gx1,
			"gy1": gy1,
			"kind": kind,
			"sub": sub_order,
			"base_key": base_key,
			"key": draw_key,
			"hframes": 1,
			"vframes": 1,
			"frame": start_frame,
			"anim_frames": anim_frames,
			"anchor": grid_to_world(float(gx1), float(gy1)),
			"cfg": cfg,
			"flip_h": false,
			"bldg_id": bldg_id,
		}

	static func _footprint_hits_cells(gx0: int, gy0: int, bw: int, bh: int, cell_set: Dictionary) -> bool:
		if cell_set.is_empty():
			return false
		for dy in range(bh):
			for dx in range(bw):
				var ck: int = ((gy0 + dy) << 16) | ((gx0 + dx) & 0xFFFF)
				if cell_set.has(ck):
					return true
		return false

	func _rebuild_draw_items() -> void:
		_draw_items_cache.clear()
		_wall_survey_cache.clear()
		var tpl: Dictionary = _snapshot.get("template", {})
		if tpl.is_empty():
			return
		var wf_side: String = String(tpl.get("waterfront_side", "SW")).strip_edges().to_upper()
		var wall_stage: int = int(_snapshot.get("wall_stage", 0))
		var wall_progress_pm: int = int(_snapshot.get("wall_progress_permille", 0))
		var active_wall: Dictionary = _snapshot.get("active_wall_project", {})
		var active_wall_type: String = String(active_wall.get("project_type", ""))
		var water_set: Dictionary = tpl.get("water_cells", {}) as Dictionary
		var quay_set: Dictionary = tpl.get("quay_cells", {}) as Dictionary
		var occupied_cells: Dictionary = {}

		# Buildings & props & civic（防禦過濾：僅 dock／shipyard 可豁免水域與駁岸格檢查，其餘陸地建築嚴禁落水）
		for b_v in _snapshot.get("buildings", []):
			var b: Dictionary = b_v
			var gx: int = int(b["gx"])
			var gy: int = int(b["gy"])
			var bw: int = int(b["w"])
			var bh: int = int(b["h"])
			var kind: String = String(b["kind"])
			var akey: String = String(b.get("asset_key", ""))
			if akey.is_empty():
				continue
			if (not _is_quay_allowed_kind(kind)) and _footprint_hits_cells(gx, gy, bw, bh, water_set):
				continue
			if (not _is_quay_allowed_kind(kind)) and _footprint_hits_cells(gx, gy, bw, bh, quay_set):
				continue
			var b_facing: String = String(b.get("facing", "SW")).to_upper()
			var use_facing: String = wf_side if (kind == "dock" or kind == "shipyard") else b_facing
			if kind == "prop" or kind == "foliage":
				use_facing = "SW"
			var cfg: Dictionary = _sprite_cfg_for(kind, bw, bh, akey)
			var sub_order: int = 12 if (kind == "prop" or kind == "foliage") else 10
			_draw_items_cache.append(_make_v2_draw_item(
				gx, gy, bw, bh, kind, sub_order, akey, use_facing, cfg, String(b.get("building_id", ""))
			))
			for dy in range(bh):
				for dx in range(bw):
					occupied_cells[((gy + dy) << 16) | ((gx + dx) & 0xFFFF)] = true

		# 中央廣場地標（T0 榕樹古井僅 _SW；T1/T2 石牌坊依朝向 _SW/_SE）
		var plaza_pts: Array = tpl.get("plaza_pts", []) as Array
		if not plaza_pts.is_empty():
			var pmin_x: int = _cols
			var pmax_x: int = -1
			var pmin_y: int = _rows
			var pmax_y: int = -1
			for pp_v in plaza_pts:
				var pp: Array = pp_v as Array
				pmin_x = mini(pmin_x, int(pp[0]))
				pmax_x = maxi(pmax_x, int(pp[0]))
				pmin_y = mini(pmin_y, int(pp[1]))
				pmax_y = maxi(pmax_y, int(pp[1]))
			var lmx: int = int((pmin_x + pmax_x) / 2)
			var lmy: int = int((pmin_y + pmax_y) / 2)
			var lmk: int = (lmy << 16) | (lmx & 0xFFFF)
			if (not occupied_cells.has(lmk)) and (not water_set.has(lmk)):
				var lm_facing: String = "SW" if _port_tier <= PORT_TIER_T0_MAX else wf_side
				_draw_items_cache.append(_make_v2_draw_item(
					lmx, lmy, 1, 1, "plaza_landmark", 11,
					PLAZA_LANDMARK_T0_KEY if _port_tier <= PORT_TIER_T0_MAX else PLAZA_LANDMARK_T1T2_PREFIX,
					lm_facing, SPRITE_DRAW_CFG["unit_1x1"], ""
				))

		# Inner Wall (permanently kept at stage 1 AND stage 2!)
		if wall_stage >= 1:
			_append_wall_ring(
				tpl.get("wall_inner", {}) as Dictionary,
				tpl.get("wall_inner_corners", {}) as Dictionary,
				tpl.get("gate_slots_inner", []) as Array,
				tpl.get("gate_pass_inner", {}) as Dictionary,
				wf_side
			)
		elif active_wall_type == "wall_to_inner":
			var ring_in: Array = tpl.get("wall_ring_inner_ordered", []) as Array
			if not ring_in.is_empty():
				_append_progressive_wall_ring(
					ring_in,
					tpl.get("wall_inner", {}) as Dictionary,
					tpl.get("wall_inner_corners", {}) as Dictionary,
					tpl.get("gate_slots_inner", []) as Array,
					tpl.get("gate_pass_inner", {}) as Dictionary,
					wall_progress_pm
				)
			else:
				_append_gate_scaffolds(tpl.get("gate_slots_inner", []) as Array)

		# Outer Wall (stage 2: inner wall stays intact!)
		if wall_stage >= 2:
			_append_wall_ring(
				tpl.get("wall_outer", {}) as Dictionary,
				tpl.get("wall_outer_corners", {}) as Dictionary,
				tpl.get("gate_slots_outer", []) as Array,
				tpl.get("gate_pass_outer", {}) as Dictionary,
				wf_side
			)
		elif active_wall_type == "wall_to_outer":
			var ring_out: Array = tpl.get("wall_ring_outer_ordered", []) as Array
			if not ring_out.is_empty():
				_append_progressive_wall_ring(
					ring_out,
					tpl.get("wall_outer", {}) as Dictionary,
					tpl.get("wall_outer_corners", {}) as Dictionary,
					tpl.get("gate_slots_outer", []) as Array,
					tpl.get("gate_pass_outer", {}) as Dictionary,
					wall_progress_pm
				)
			else:
				_append_gate_scaffolds(tpl.get("gate_slots_outer", []) as Array)

		# 純視覺層：偵測無法容納 2×2 建築之孤立死角空地，轉化為自然庭園過渡地景（絕不動雙核 city_grid 拓撲）
		_rebuild_dead_pocket_decor(tpl, occupied_cells, water_set, quay_set)

		_draw_items_cache.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if int(a["depth"]) != int(b["depth"]):
				return int(a["depth"]) < int(b["depth"])
			if int(a["gy"]) != int(b["gy"]):
				return int(a["gy"]) < int(b["gy"])
			if int(a["gx"]) != int(b["gx"]):
				return int(a["gx"]) < int(b["gx"])
			return int(a["sub"]) < int(b["sub"])
		)

	func _collect_zone_rect_cells(rect_v: Variant, out: Dictionary) -> void:
		if rect_v is Dictionary:
			var d: Dictionary = rect_v
			var x0: int = int(d.get("x", d.get("x0", 0)))
			var y0: int = int(d.get("y", d.get("y0", 0)))
			var x1: int = int(d.get("x1", x0 + int(d.get("w", 0)) - 1))
			var y1: int = int(d.get("y1", y0 + int(d.get("h", 0)) - 1))
			for gy in range(maxi(0, y0), mini(_rows, y1 + 1)):
				for gx in range(maxi(0, x0), mini(_cols, x1 + 1)):
					out[(gy << 16) | (gx & 0xFFFF)] = true
		elif rect_v is Array and (rect_v as Array).size() >= 4:
			var a: Array = rect_v as Array
			var rx0: int = int(a[0])
			var ry0: int = int(a[1])
			var rx1: int = rx0 + int(a[2]) - 1
			var ry1: int = ry0 + int(a[3]) - 1
			for gy in range(maxi(0, ry0), mini(_rows, ry1 + 1)):
				for gx in range(maxi(0, rx0), mini(_cols, rx1 + 1)):
					out[(gy << 16) | (gx & 0xFFFF)] = true

	func _rebuild_dead_pocket_decor(tpl: Dictionary, occupied_cells: Dictionary, water_set: Dictionary, quay_set: Dictionary) -> void:
		_dead_pocket_cells.clear()
		if _road_map.is_empty():
			return
		var wall_in: Dictionary = tpl.get("wall_inner", {}) as Dictionary
		var wall_out: Dictionary = tpl.get("wall_outer", {}) as Dictionary
		var wall_corr_in: Dictionary = _collect_cell_set(tpl.get("wall_corridor_inner", null))
		var wall_corr_out: Dictionary = _collect_cell_set(tpl.get("wall_corridor_outer", null))
		var gate_pass_in: Dictionary = _collect_cell_set(tpl.get("gate_pass_inner", null))
		var gate_pass_out: Dictionary = _collect_cell_set(tpl.get("gate_pass_outer", null))
		var plaza_set: Dictionary = _plaza_map if not _plaza_map.is_empty() else (tpl.get("plaza_reserved", {}) as Dictionary)

		# 僅掃描城區（zone_a / zone_b）或鄰近建築／道路 1 格內之空地，避免在荒野亂灑裝飾
		var candidate: Dictionary = {}
		_collect_zone_rect_cells(tpl.get("zone_a_rect", null), candidate)
		_collect_zone_rect_cells(tpl.get("zone_b_rect", null), candidate)
		for rk_v in _road_map.keys():
			var rk: int = int(rk_v)
			var rx: int = rk & 0xFFFF
			var ry: int = rk >> 16
			for d in [[1, 0], [-1, 0], [0, 1], [0, -1]]:
				var nx: int = rx + int(d[0])
				var ny: int = ry + int(d[1])
				if nx >= 0 and nx < _cols and ny >= 0 and ny < _rows:
					candidate[(ny << 16) | (nx & 0xFFFF)] = true

		# 先記錄全城所有合法空地（排除水／駁岸／廣場／路／建築／城垣走廊）
		var open_cells: Dictionary = {}
		for ck_v in candidate.keys():
			var ck: int = int(ck_v)
			if water_set.has(ck) or quay_set.has(ck) or plaza_set.has(ck) or _road_map.has(ck) or occupied_cells.has(ck):
				continue
			if wall_in.has(ck) or wall_out.has(ck) or wall_corr_in.has(ck) or wall_corr_out.has(ck):
				continue
			if gate_pass_in.has(ck) or gate_pass_out.has(ck) or _valid_cell_set.has(ck):
				continue
			open_cells[ck] = true

		if open_cells.is_empty():
			return

		# 若任一 2×2 視窗四格皆可建，該四格屬正常待建地塊，不視為死角
		var covered_2x2: Dictionary = {}
		for ok_v in open_cells.keys():
			var ok: int = int(ok_v)
			var ox: int = ok & 0xFFFF
			var oy: int = ok >> 16
			var k01: int = (oy << 16) | ((ox + 1) & 0xFFFF)
			var k10: int = ((oy + 1) << 16) | (ox & 0xFFFF)
			var k11: int = ((oy + 1) << 16) | ((ox + 1) & 0xFFFF)
			if open_cells.has(k01) and open_cells.has(k10) and open_cells.has(k11):
				covered_2x2[ok] = true
				covered_2x2[k01] = true
				covered_2x2[k10] = true
				covered_2x2[k11] = true

		var pockets: Array = []
		for ok_v2 in open_cells.keys():
			var ok2: int = int(ok_v2)
			if covered_2x2.has(ok2):
				continue
			# 額外檢查：需至少鄰接 2 側（道路／建築／廣場／城垣），避免孤立散點在荒地邊
			var px: int = ok2 & 0xFFFF
			var py: int = ok2 >> 16
			var adj_struct: int = 0
			for dd in [[1, 0], [-1, 0], [0, 1], [0, -1]]:
				var ak: int = ((py + int(dd[1])) << 16) | ((px + int(dd[0])) & 0xFFFF)
				if _road_map.has(ak) or occupied_cells.has(ak) or plaza_set.has(ak) or wall_in.has(ak) or wall_out.has(ak):
					adj_struct += 1
			if adj_struct >= 2:
				_dead_pocket_cells[ok2] = true
				pockets.append(Vector2i(px, py))

		if pockets.is_empty():
			return

		# 蒐集城門緩衝格（禁止在門前插樹遮門）
		var gate_avoid: Dictionary = {}
		for gs_list_key in ["gate_slots_inner", "gate_slots_outer"]:
			for gs_v in tpl.get(gs_list_key, []) as Array:
				if not (gs_v is Dictionary):
					continue
				var gs: Dictionary = gs_v
				var gsx: int = int(gs.get("gx", 0))
				var gsy: int = int(gs.get("gy", 0))
				var gsw: int = maxi(1, int(gs.get("w", 2)))
				var gsh: int = maxi(1, int(gs.get("h", 2)))
				for dy in range(-1, gsh + 1):
					for dx in range(-1, gsw + 1):
						gate_avoid[((gsy + dy) << 16) | ((gsx + dx) & 0xFFFF)] = true

		# 在死角空地稀疏點綴松、柳竹與古井（bldg_id=""，自動參與 Kahn-DAG Y-sort，零影響點擊與建地）
		pockets.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
			if a.y != b.y:
				return a.y < b.y
			return a.x < b.x
		)
		var placed_props: Array = []
		for pv in pockets:
			var p: Vector2i = pv
			var pk: int = (p.y << 16) | (p.x & 0xFFFF)
			if gate_avoid.has(pk):
				continue
			var too_close: bool = false
			for other_v in placed_props:
				var ot: Vector2i = other_v
				if absi(p.x - ot.x) + absi(p.y - ot.y) < 3:
					too_close = true
					break
			if too_close:
				continue
			var h4: int = _deterministic_hash_4(p.x, p.y)
			if h4 == 3:
				continue
			var prop_key: String = "City_Ming_Infra_Foliage_WillowBamboo_1x1"
			var prop_kind: String = "foliage"
			var prop_cfg: Dictionary = SPRITE_DRAW_CFG["willow_1x1"]
			if h4 == 0:
				prop_key = "City_Ming_Infra_Foliage_Pine_1x1"
				prop_cfg = SPRITE_DRAW_CFG["pine_1x1"]
			elif h4 == 2:
				prop_key = "City_Ming_Infra_Props_Well_1x1"
				prop_kind = "prop"
				prop_cfg = SPRITE_DRAW_CFG["well_1x1"]
			_draw_items_cache.append(_make_v2_draw_item(
				p.x, p.y, 1, 1, prop_kind, 12, prop_key, "SW", prop_cfg, ""
			))
			placed_props.append(p)

	func _draw_dead_pocket_ground() -> void:
		# G40-P1: Keep pure regional CityBaseMapLayer painted ground without semi-transparent road/plaza ghost overlays.
		# Y-sorted foliage/well props placed by _rebuild_dead_pocket_decor() remain intact.
		return

	static func _compute_wall_bbox_center(wall_set: Dictionary) -> Vector2:
		if wall_set.is_empty():
			return Vector2.ZERO
		var gx_min: int = 999999
		var gx_max: int = -999999
		var gy_min: int = 999999
		var gy_max: int = -999999
		for wk_v in wall_set.keys():
			var wk: int = int(wk_v)
			var wx: int = wk & 0xFFFF
			var wy: int = wk >> 16
			gx_min = mini(gx_min, wx)
			gx_max = maxi(gx_max, wx)
			gy_min = mini(gy_min, wy)
			gy_max = maxi(gy_max, wy)
		return Vector2(float(gx_min + gx_max) * 0.5, float(gy_min + gy_max) * 0.5)

	static func _resolve_wall_piece_facing(gx: int, gy: int, is_corner: bool, wall_set: Dictionary, center_x: float, center_y: float) -> String:
		var has_e: bool = wall_set.has((gy << 16) | ((gx + 1) & 0xFFFF))
		var has_w: bool = wall_set.has((gy << 16) | ((gx - 1) & 0xFFFF))
		var has_s: bool = wall_set.has(((gy + 1) << 16) | (gx & 0xFFFF))
		var has_n: bool = wall_set.has(((gy - 1) << 16) | (gx & 0xFFFF))
		if is_corner:
			# Verified Blender-to-Godot offset from ring_test_C.png (+gx=SE, +gy=SW, -gx=NW, -gy=NE):
			# North corner (gx_min, gy_min): has_e & has_s -> W
			# East  corner (gx_max, gy_min): has_w & has_s -> N
			# South corner (gx_max, gy_max): has_w & has_n -> E
			# West  corner (gx_min, gy_max): has_e & has_n -> S
			if has_e and has_s:
				return "W"
			if has_w and has_s:
				return "N"
			if has_w and has_n:
				return "E"
			if has_e and has_n:
				return "S"
			# Coastal corner fallback when only 1 neighbor exists in wall_set
			if float(gx) <= center_x and float(gy) <= center_y:
				return "W"
			if float(gx) > center_x and float(gy) <= center_y:
				return "N"
			if float(gx) > center_x and float(gy) > center_y:
				return "E"
			return "S"
		var is_gx_run: bool = has_e or has_w
		var is_gy_run: bool = has_n or has_s
		if is_gx_run and not is_gy_run:
			return "SW" if float(gy) > center_y else "NE"
		if is_gy_run and not is_gx_run:
			return "SE" if float(gx) > center_x else "NW"
		if is_gx_run:
			return "SW" if float(gy) > center_y else "NE"
		if absf(float(gx) - center_x) >= absf(float(gy) - center_y):
			return "SE" if float(gx) > center_x else "NW"
		return "SW" if float(gy) > center_y else "NE"

	func _append_progressive_wall_ring(
			ring_cells: Array,
			wall_set: Dictionary,
			corners: Dictionary,
			gates: Array,
			gate_pass: Dictionary,
			progress_permille: int) -> void:
		var seg: Dictionary = compute_wall_ring_segment_states(ring_cells.size(), progress_permille, WALL_CONSTRUCT_VANGUARD_CELLS)
		var built_count: int = int(seg["built_count"])
		var vanguard_end: int = int(seg["vanguard_end"])
		var ring_center: Vector2 = _compute_wall_bbox_center(wall_set)

		var idx_by_key: Dictionary = {}
		for i in range(ring_cells.size()):
			var rc: Array = ring_cells[i]
			var rk: int = (int(rc[1]) << 16) | (int(rc[0]) & 0xFFFF)
			idx_by_key[rk] = i

		var gate_cover: Dictionary = {}
		for gs_v in gates:
			var gs: Dictionary = gs_v
			var gx: int = int(gs["gx"])
			var gy: int = int(gs["gy"])
			var gw: int = int(gs["w"])
			var gh: int = int(gs["h"])
			for cdy in range(gh):
				for cdx in range(gw):
					gate_cover[((gy + cdy) << 16) | ((gx + cdx) & 0xFFFF)] = true
			var axis: String = String(gs.get("axis", "NW_SE"))
			var g_facing: String = "SE" if axis == "SW_NE" else "SW"
			var min_idx: int = ring_cells.size()
			for pc_v in (gs.get("pass_cells", []) as Array):
				var pc: Array = pc_v
				var pk: int = (int(pc[1]) << 16) | (int(pc[0]) & 0xFFFF)
				if idx_by_key.has(pk):
					min_idx = mini(min_idx, int(idx_by_key[pk]))
			if min_idx < built_count:
				_draw_items_cache.append(_make_v2_draw_item(
					gx, gy, gw, gh, "wall_gate", 14, "City_Ming_Wall_Gate_3x3", g_facing,
					SPRITE_DRAW_CFG["wall_gate_se"] if g_facing == "SE" else SPRITE_DRAW_CFG["wall_gate_sw"], ""
				))
			elif min_idx < vanguard_end:
				_draw_items_cache.append(_make_v2_draw_item(
					gx, gy, gw, gh, "construction", 15, "City_Ming_Core_Construct_Large_3x3", g_facing, SPRITE_DRAW_CFG["construct_3x3"], ""
				))

		for i in range(ring_cells.size()):
			var rc2: Array = ring_cells[i]
			var gx2: int = int(rc2[0])
			var gy2: int = int(rc2[1])
			var wk: int = (gy2 << 16) | (gx2 & 0xFFFF)
			if gate_pass.has(wk) or gate_cover.has(wk):
				continue
			var is_corner: bool = corners.has(wk)
			var w_facing: String = _resolve_wall_piece_facing(gx2, gy2, is_corner, wall_set, ring_center.x, ring_center.y)
			var has_e: bool = wall_set.has((gy2 << 16) | ((gx2 + 1) & 0xFFFF))
			var has_w: bool = wall_set.has((gy2 << 16) | ((gx2 - 1) & 0xFFFF))
			var construct_facing: String = "SW" if (is_corner or has_e or has_w) else "SE"
			if i < built_count:
				_draw_items_cache.append(_make_v2_draw_item(
					gx2, gy2, 1, 1, "wall", 13,
					"City_Ming_Wall_Corner_1x1" if is_corner else "City_Ming_Wall_Straight_1x1",
					w_facing,
					SPRITE_DRAW_CFG["wall_corner"] if is_corner else SPRITE_DRAW_CFG["wall_straight"], ""
				))
			elif i < vanguard_end:
				_draw_items_cache.append(_make_v2_draw_item(
					gx2, gy2, 1, 1, "wall_construct", 13,
					"City_Ming_Wall_Construct_1x1",
					construct_facing,
					SPRITE_DRAW_CFG["wall_construct"], ""
				))
			else:
				_wall_survey_cache.append(PackedVector2Array([
					grid_to_world(float(gx2), float(gy2)),
					grid_to_world(float(gx2 + 1), float(gy2)),
					grid_to_world(float(gx2 + 1), float(gy2 + 1)),
					grid_to_world(float(gx2), float(gy2 + 1)),
					grid_to_world(float(gx2), float(gy2)),
				]))

	func _append_gate_scaffolds(gates: Array) -> void:
		for g_v in gates:
			var gs: Dictionary = g_v
			var gx: int = int(gs["gx"])
			var gy: int = int(gs["gy"])
			var gw: int = int(gs["w"])
			var gh: int = int(gs["h"])
			var g_facing: String = "SE" if String(gs.get("axis", "NW_SE")) == "SW_NE" else "SW"
			_draw_items_cache.append(_make_v2_draw_item(
				gx, gy, gw, gh, "construction", 15, "City_Ming_Core_Construct_Large_3x3", g_facing, SPRITE_DRAW_CFG["construct_3x3"], ""
			))

	func _append_wall_ring(wall_set: Dictionary, corners: Dictionary, gates: Array, gate_pass: Dictionary, _wf_side: String) -> void:
		var ring_center: Vector2 = _compute_wall_bbox_center(wall_set)
		var gate_cover: Dictionary = {}
		for gs_v in gates:
			var gs: Dictionary = gs_v
			var gx: int = int(gs["gx"])
			var gy: int = int(gs["gy"])
			var gw: int = int(gs["w"])
			var gh: int = int(gs["h"])
			for cdy in range(gh):
				for cdx in range(gw):
					gate_cover[((gy + cdy) << 16) | ((gx + cdx) & 0xFFFF)] = true
			var axis: String = String(gs.get("axis", "NW_SE"))
			var g_facing: String = "SE" if axis == "SW_NE" else "SW"
			_draw_items_cache.append(_make_v2_draw_item(
				gx, gy, gw, gh, "wall_gate", 14, "City_Ming_Wall_Gate_3x3", g_facing,
				SPRITE_DRAW_CFG["wall_gate_se"] if g_facing == "SE" else SPRITE_DRAW_CFG["wall_gate_sw"], ""
			))
		var wkeys: Array = wall_set.keys()
		wkeys.sort()
		for wk_v in wkeys:
			var wk: int = int(wk_v)
			if gate_pass.has(wk) or gate_cover.has(wk):
				continue
			var gx: int = wk & 0xFFFF
			var gy: int = wk >> 16
			var is_corner: bool = corners.has(wk)
			var w_facing: String = _resolve_wall_piece_facing(gx, gy, is_corner, wall_set, ring_center.x, ring_center.y)
			if is_corner:
				_draw_items_cache.append(_make_v2_draw_item(
					gx, gy, 1, 1, "wall", 13, "City_Ming_Wall_Corner_1x1", w_facing, SPRITE_DRAW_CFG["wall_corner"], ""
				))
			else:
				_draw_items_cache.append(_make_v2_draw_item(
					gx, gy, 1, 1, "wall", 13, "City_Ming_Wall_Straight_1x1", w_facing, SPRITE_DRAW_CFG["wall_straight"], ""
				))

	func _draw() -> void:
		_draw_call_count += 1
		if _assets == null or _snapshot.is_empty():
			return
		var tpl: Dictionary = _snapshot.get("template", {})
		if tpl.is_empty():
			return

		# 1. 地域陸地底圖（預設由 CityBaseMapLayer 獨立平鋪，保留兼容回退）
		if _draw_base_map:
			var map_tex: Texture2D = _tex(String(_biomes_cfg.get("default_land_key", "City_BaseMap_01_Jiangnan_Estuary_Land")))
			if map_tex != null:
				draw_texture_rect(map_tex, Rect2(0.0, 0.0, WORLD_W, WORLD_H), true)

		# 2. 駁岸堤（岸線浪沫已拆離至獨立 CityFoamOverlay，避免靜態底圖每幀重繪）
		_draw_quay_embankment(tpl)

		# 2b. 孤立死角空地之自然泥草石坪過渡（純視覺層，絕不影響建地與點擊）
		_draw_dead_pocket_ground()

		# 3. 中央廣場（T0 夯土碎石 plaza_01；T1/T2 青石與雕花中心磚 plaza_02/03/04）＋ 廣場外緣過渡橋接磚
		_draw_plaza_cells(tpl)
		_draw_plaza_edge_bridges(tpl)

		# 4. 全城道路網（G35A 等距菱形 UV 蒙版拼接，嚴防直角露邊）
		var rkeys: Array = _road_map.keys()
		rkeys.sort()
		for rk_v in rkeys:
			var rk: int = int(rk_v)
			var gx: int = rk & 0xFFFF
			var gy: int = rk >> 16
			var style: String = String(_road_map[rk])
			var mask: int = _road_mask_at(gx, gy)
			_draw_road_tile(style, mask, gx, gy)

		# 5. 營建棋盤格線與分區淡暈；有預覽計畫時繪製 A* 自動延伸道路殘影
		if _grid_overlay_visible:
			for ov_v in _zone_overlay_cache:
				var ov: Array = ov_v
				draw_colored_polygon(ov[0] as PackedVector2Array, ov[1] as Color)
			var gc := Color(0.28, 0.22, 0.16, 0.16)
			for i in range(0, _cols + 1):
				draw_line(grid_to_world(float(i), 0.0), grid_to_world(float(i), float(_rows)), gc, 1.0)
			for j in range(0, _rows + 1):
				draw_line(grid_to_world(0.0, float(j)), grid_to_world(float(_cols), float(j)), gc, 1.0)

		# 5.5 尚未動工之城牆放樣基準線
		if not _wall_survey_cache.is_empty():
			var survey_col := Color(0.56, 0.44, 0.30, 0.34)
			for sp_v in _wall_survey_cache:
				draw_polyline(sp_v as PackedVector2Array, survey_col, 1.2, true)

		# 6. 非委派模式下以靜態 1024×1024 繪製建築（委派時交由真實 Y-Sort 動態層渲染）
		if not _delegate_ysort:
			for item_v in _draw_items_cache:
				var item: Dictionary = item_v
				var bid: String = String(item["bldg_id"])
				var mod_c := Color(1.06, 1.04, 0.96, 1.0) if (not bid.is_empty() and bid == _hovered_bldg_id) else Color(1.0, 1.0, 1.0, 1.0)
				_draw_sprite_at(
					String(item.get("base_key", item["key"])),
					item["anchor"] as Vector2,
					item["cfg"] as Dictionary,
					false,
					mod_c
				)

		if not _delegate_ysort:
			draw_ghost_on(self)

	func draw_ghost_on(target: CanvasItem) -> void:
		if target == null:
			return
		# 合法綠格覆蓋層（由獨立輕量 _ghost_overlay 繪製，避免滑鼠選址重繪底圖）
		if not _valid_cell_set.is_empty():
			var valid_fill := Color(0.18, 0.72, 0.44, 0.24)
			var valid_edge := Color(0.14, 0.56, 0.34, 0.92)
			for ck_v in _valid_cell_set.keys():
				var ck: int = int(ck_v)
				var vgx: int = ck & 0xFFFF
				var vgy: int = ck >> 16
				var p0: Vector2 = grid_to_world(float(vgx), float(vgy))
				var p1: Vector2 = grid_to_world(float(vgx + 1), float(vgy))
				var p2: Vector2 = grid_to_world(float(vgx + 1), float(vgy + 1))
				var p3: Vector2 = grid_to_world(float(vgx), float(vgy + 1))
				target.draw_colored_polygon(PackedVector2Array([p0, p1, p2, p3]), valid_fill)
				if not _valid_cell_set.has(((vgy - 1) << 16) | (vgx & 0xFFFF)):
					target.draw_line(p0, p1, valid_edge, 2.2, true)
				if not _valid_cell_set.has((vgy << 16) | ((vgx + 1) & 0xFFFF)):
					target.draw_line(p1, p2, valid_edge, 2.2, true)
				if not _valid_cell_set.has(((vgy + 1) << 16) | (vgx & 0xFFFF)):
					target.draw_line(p2, p3, valid_edge, 2.2, true)
				if not _valid_cell_set.has((vgy << 16) | ((vgx - 1) & 0xFFFF)):
					target.draw_line(p3, p0, valid_edge, 2.2, true)

		if _preview_plan.is_empty():
			return

		var ok_p: bool = bool(_preview_plan.get("ok", false))
		var fill_p := Color(0.18, 0.76, 0.44, 0.36) if ok_p else Color(0.76, 0.22, 0.18, 0.40)
		var stroke_p := Color(0.18, 0.90, 0.48, 0.98) if ok_p else Color(0.95, 0.24, 0.20, 0.98)
		var pgx: int = int(_preview_plan.get("gx", 0))
		var pgy: int = int(_preview_plan.get("gy", 0))
		var pw: int = int(_preview_plan.get("w", 2))
		var ph: int = int(_preview_plan.get("h", 2))
		var poly := PackedVector2Array([
			grid_to_world(float(pgx), float(pgy)),
			grid_to_world(float(pgx + pw), float(pgy)),
			grid_to_world(float(pgx + pw), float(pgy + ph)),
			grid_to_world(float(pgx), float(pgy + ph)),
		])
		target.draw_colored_polygon(poly, fill_p)
		var poly_line := PackedVector2Array([poly[0], poly[1], poly[2], poly[3], poly[0]])
		target.draw_polyline(poly_line, stroke_p, 3.0, true)
		if ok_p:
			var ghost_road_set: Dictionary = {}
			for rc_v in _preview_plan.get("auto_road_cells", []):
				var rc: Dictionary = rc_v
				var grk: int = (int(rc["gy"]) << 16) | (int(rc["gx"]) & 0xFFFF)
				ghost_road_set[grk] = String(rc.get("style", "bluestone"))
			for rc_v in _preview_plan.get("auto_road_cells", []):
				var rc: Dictionary = rc_v
				var rgx: int = int(rc["gx"])
				var rgy: int = int(rc["gy"])
				var rx: float = float(rgx)
				var ry: float = float(rgy)
				var rstyle: String = String(rc.get("style", "bluestone"))
				var gmask: int = _road_mask_at(rgx, rgy, ghost_road_set)
				var rpoly := PackedVector2Array([
					grid_to_world(rx, ry),
					grid_to_world(rx + 1.0, ry),
					grid_to_world(rx + 1.0, ry + 1.0),
					grid_to_world(rx, ry + 1.0),
				])
				target.draw_colored_polygon(rpoly, Color(0.84, 0.72, 0.46, 0.28))
				_draw_road_tile_on(target, rstyle, gmask, rgx, rgy, Color(0.88, 1.0, 0.90, 0.72))
				var rline := PackedVector2Array([rpoly[0], rpoly[1], rpoly[2], rpoly[3], rpoly[0]])
				target.draw_polyline(rline, Color(0.95, 0.85, 0.58, 0.65), 1.5, true)

		var ok_g: bool = bool(_preview_plan.get("ok", false))
		var raw_gkey: String = String(_preview_plan.get("asset_key", ""))
		if raw_gkey.is_empty():
			return
		var g_facing: String = String(_preview_plan.get("facing", "SW")).to_upper()
		var g_kind: String = String(_preview_plan.get("kind", ""))
		# 殘影預覽一律強制使用 1024×1024 靜態貼圖，嚴禁誤用 4096×1024 長條
		var gkey: String = _resolve_v2_base_key(raw_gkey, g_kind, g_facing, _port_tier, _v2_buildings)
		var t: Texture2D = _tex(gkey)
		var ggx: int = int(_preview_plan.get("gx", 0))
		var ggy: int = int(_preview_plan.get("gy", 0))
		var gw: int = int(_preview_plan.get("w", 2))
		var gh: int = int(_preview_plan.get("h", 2))
		var g_anchor: Vector2 = grid_to_world(float(ggx + gw), float(ggy + gh))
		var g_mod := Color(0.76, 1.0, 0.84, 0.72) if ok_g else Color(1.0, 0.56, 0.52, 0.58)
		if t != null:
			var cfg: Dictionary = _sprite_cfg_for(g_kind, gw, gh, gkey)
			var g_scale: float = float(_sprite_scale_permille) / 1000.0
			var sc: float = (float(cfg["scale_num"]) / float(cfg["scale_den"])) * g_scale
			var draw_w: float = float(t.get_width()) * sc
			var draw_h: float = float(t.get_height()) * sc
			var ax: float = float(cfg["anchor_x"]) * sc
			var ay: float = float(cfg["anchor_y"]) * sc
			var dst := Rect2(g_anchor.x - ax, g_anchor.y - ay, draw_w, draw_h)
			target.draw_texture_rect(t, dst, false, g_mod)
		var g_stroke := Color(0.32, 0.80, 0.56, 0.90) if ok_g else Color(0.90, 0.30, 0.24, 0.90)
		var gpoly := PackedVector2Array([
			grid_to_world(float(ggx), float(ggy)),
			grid_to_world(float(ggx + gw), float(ggy)),
			grid_to_world(float(ggx + gw), float(ggy + gh)),
			grid_to_world(float(ggx), float(ggy + gh)),
			grid_to_world(float(ggx), float(ggy)),
		])
		target.draw_polyline(gpoly, g_stroke, 2.0, true)


class CityFoamOverlay extends Control:
	var _src_canvas: CityWorldCanvas = null
	var _foam_phase: float = 0.0

	func setup(p_canvas: CityWorldCanvas) -> void:
		_src_canvas = p_canvas
		size = Vector2(WORLD_W, WORLD_H)
		custom_minimum_size = Vector2(WORLD_W, WORLD_H)
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_to_group("ui_decorative")

	func set_foam_phase(phase: float) -> void:
		_foam_phase = phase
		queue_redraw()

	func _draw() -> void:
		if _src_canvas != null:
			_src_canvas.draw_coast_foam_on(self, _src_canvas.get_snapshot_template(), _foam_phase)


class CityGhostOverlay extends Control:
	var _src_canvas: CityWorldCanvas = null
	var _draw_call_count: int = 0

	func setup(p_canvas: CityWorldCanvas) -> void:
		_src_canvas = p_canvas
		size = Vector2(WORLD_W, WORLD_H)
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_to_group("ui_decorative")

	func get_draw_call_count() -> int:
		return _draw_call_count

	func _draw() -> void:
		_draw_call_count += 1
		if _src_canvas != null:
			_src_canvas.draw_ghost_on(self)


class CityOwnershipOverlay extends Control:
	const COL_PLAYER := Color("#9A2B22")
	const COL_OFFICIAL := Color("#6E5229")
	const COL_RIVAL := Color("#2B2623")
	const COL_CIVIC := Color("#26593C")
	const COL_GOLD := Color("#C7A366")
	const COL_SEAL_INK := Color("#FFF8EB")

	var _src_canvas: CityWorldCanvas = null
	var _buildings: Array = []
	var _hovered_id: String = ""
	var _ownership_view: bool = false
	var _seal_char: String = "本"
	var _seal_font: Font = null

	func setup(p_canvas: CityWorldCanvas, p_font: Font) -> void:
		_src_canvas = p_canvas
		_seal_font = p_font
		size = Vector2(WORLD_W, WORLD_H)
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_to_group("ui_decorative")

	func set_state(buildings: Array, hovered_id: String, ownership_view: bool, seal_char: String) -> void:
		_buildings = buildings
		_hovered_id = hovered_id
		_ownership_view = ownership_view
		_seal_char = seal_char if not seal_char.is_empty() else "本"
		queue_redraw()

	func set_hovered_id(bid: String) -> void:
		if _hovered_id != bid:
			_hovered_id = bid
			queue_redraw()

	func set_ownership_view(enabled: bool) -> void:
		if _ownership_view != enabled:
			_ownership_view = enabled
			queue_redraw()

	func is_ownership_view() -> bool:
		return _ownership_view

	static func classify_building_ownership(b: Dictionary) -> String:
		var lbl: String = String(b.get("owner_label_zh", ""))
		if lbl == "本號產業":
			return "player"
		var kind: String = String(b.get("kind", "")).to_lower()
		if lbl == "官府公署" or kind in ["yamen", "market", "dock", "shipyard", "wall_gate", "city_wall", "wall", "fort", "city_gate", "lighterage", "broker", "tavern"]:
			return "official"
		if lbl.is_empty() or lbl == "地方坊肆" or lbl == "民間坊廂產籍":
			return "civic"
		return "rival"

	func _draw_dashed_poly(pts: PackedVector2Array, col: Color, width: float, dash_len: float, gap_len: float) -> void:
		var n: int = pts.size()
		for i in range(n):
			var a: Vector2 = pts[i]
			var b: Vector2 = pts[(i + 1) % n]
			var delta: Vector2 = b - a
			var seg_len: float = delta.length()
			if seg_len <= 0.1:
				continue
			var dir: Vector2 = delta / seg_len
			var t: float = 0.0
			while t < seg_len:
				var t_end: float = minf(t + dash_len, seg_len)
				draw_line(a + dir * t, a + dir * t_end, col, width, true)
				t += dash_len + gap_len

	func _draw_ownership_outline(pts: PackedVector2Array, cat: String) -> void:
		var closed := PackedVector2Array([pts[0], pts[1], pts[2], pts[3], pts[0]])
		if cat == "player":
			draw_polyline(closed, COL_PLAYER, 3.6, true)
		elif cat == "official":
			draw_polyline(closed, COL_OFFICIAL, 2.8, true)
			var center: Vector2 = (pts[0] + pts[1] + pts[2] + pts[3]) * 0.25
			var inner := PackedVector2Array()
			for p in pts:
				inner.append(center + (p - center) * 0.88)
			inner.append(inner[0])
			draw_polyline(inner, COL_OFFICIAL, 1.6, true)
		elif cat == "rival":
			_draw_dashed_poly(pts, COL_RIVAL, 2.8, 9.0, 5.0)
		else:
			_draw_dashed_poly(pts, COL_CIVIC, 2.1, 7.0, 5.0)

	func _draw() -> void:
		if _src_canvas == null or _buildings.is_empty():
			return
		var tpl: Dictionary = _src_canvas.get_snapshot_template()
		var g_scale: float = float(tpl.get("sprite_scale_permille", 625)) / 1000.0
		for b_v in _buildings:
			if not (b_v is Dictionary):
				continue
			var b: Dictionary = b_v as Dictionary
			var kind: String = String(b.get("kind", ""))
			if kind == "tree" or kind == "well" or kind == "willow" or kind == "pine" or kind == "prop" or kind == "road":
				continue
			var bw: int = maxi(1, int(b.get("w", 1)))
			var bh: int = maxi(1, int(b.get("h", 1)))
			var gx: int = int(b.get("gx", 0))
			var gy: int = int(b.get("gy", 0))
			var bid: String = String(b.get("building_id", ""))
			var cat: String = classify_building_ownership(b)
			var p0: Vector2 = _src_canvas.grid_to_world(float(gx), float(gy))
			var p1: Vector2 = _src_canvas.grid_to_world(float(gx + bw), float(gy))
			var p2: Vector2 = _src_canvas.grid_to_world(float(gx + bw), float(gy + bh))
			var p3: Vector2 = _src_canvas.grid_to_world(float(gx), float(gy + bh))
			var pts := PackedVector2Array([p0, p1, p2, p3])
			if _ownership_view or (not _hovered_id.is_empty() and bid == _hovered_id):
				_draw_ownership_outline(pts, cat)
			if cat == "player":
				var top_pt := Vector2((p0.x + p2.x) * 0.5, p0.y)
				var roof_h: float = float(maxi(bw, bh)) * 34.0 * g_scale + 20.0
				var seal_c: Vector2 = top_pt - Vector2(0.0, roof_h)
				var s_half: float = 11.0
				var s_rect := Rect2(seal_c - Vector2(s_half, s_half), Vector2(s_half * 2.0, s_half * 2.0))
				draw_rect(s_rect, COL_PLAYER, true)
				draw_rect(s_rect, COL_GOLD, false, 1.8)
				if _seal_font != null:
					var fsize: int = 14
					var txt_sz: Vector2 = _seal_font.get_string_size(_seal_char, HORIZONTAL_ALIGNMENT_CENTER, -1, fsize)
					var txt_pos := Vector2(seal_c.x - txt_sz.x * 0.5, seal_c.y + fsize * 0.36)
					draw_string(_seal_font, txt_pos, _seal_char, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, COL_SEAL_INK)


class OwnershipLegendSwatch extends Control:
	var _cat: String = "player"

	func setup(cat: String) -> void:
		_cat = cat
		custom_minimum_size = Vector2(22.0, 14.0)
		size_flags_vertical = Control.SIZE_SHRINK_CENTER
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_to_group("ui_decorative")

	func _draw() -> void:
		var y: float = size.y * 0.5
		if _cat == "player":
			draw_line(Vector2(1.0, y), Vector2(size.x - 1.0, y), CityOwnershipOverlay.COL_PLAYER, 2.6, true)
		elif _cat == "official":
			draw_line(Vector2(1.0, y - 2.2), Vector2(size.x - 1.0, y - 2.2), CityOwnershipOverlay.COL_OFFICIAL, 1.6, true)
			draw_line(Vector2(1.0, y + 2.2), Vector2(size.x - 1.0, y + 2.2), CityOwnershipOverlay.COL_OFFICIAL, 1.4, true)
		elif _cat == "rival":
			draw_line(Vector2(1.0, y), Vector2(7.0, y), CityOwnershipOverlay.COL_RIVAL, 2.2, true)
			draw_line(Vector2(11.0, y), Vector2(17.0, y), CityOwnershipOverlay.COL_RIVAL, 2.2, true)
		else:
			draw_line(Vector2(1.0, y), Vector2(6.0, y), CityOwnershipOverlay.COL_CIVIC, 1.6, true)
			draw_line(Vector2(9.0, y), Vector2(14.0, y), CityOwnershipOverlay.COL_CIVIC, 1.6, true)
			draw_line(Vector2(17.0, y), Vector2(21.0, y), CityOwnershipOverlay.COL_CIVIC, 1.6, true)


class BuildingOverlayController extends RefCounted:
	## G35A 原位烘焙 4×1 建築微動態影格控制器：
	## 追蹤 CityLifeLayer 之 4×1 建築 Sprite2D（優先呼叫 get_anim_building_sprites()，
	## 亦支援直接掃描 get_bldg_pool_count() 內 hframes == 4 之精靈），於 update(delta) 以 3.8 fps 推進；
	## UIMotion.is_instant() 下鎖定於確定性起始影格 start_frame。
	var _assets: AssetProvider = null
	var _anim_def_count: int = 0
	var _anim_fps: float = ANIM_STRIP_FPS_DEFAULT
	var _max_delta: float = ANIM_MAX_DELTA_SEC
	var _tracked: Array = [] # [{ "sprite": Sprite2D, "start_frame": int, "phase": float, "bldg_id": String, "key": String }]
	var _unique_keys: Dictionary = {}
	var _time_accum: float = 0.0

	func setup(p_assets: AssetProvider, p_anim_def_count: int = 0, p_biomes_cfg: Dictionary = {}) -> void:
		_assets = p_assets
		_anim_def_count = p_anim_def_count
		var acfg: Dictionary = p_biomes_cfg.get("anim_render", {}) as Dictionary
		_anim_fps = float(int(acfg.get("strip_fps_tenths", 38))) / 10.0
		_max_delta = float(int(acfg.get("max_delta_ms", 80))) / 1000.0
		if _anim_fps <= 0.1:
			_anim_fps = ANIM_STRIP_FPS_DEFAULT
		if _max_delta <= 0.005:
			_max_delta = ANIM_MAX_DELTA_SEC

	func sync_overlays(life: CityLifeLayer) -> void:
		_tracked.clear()
		_unique_keys.clear()
		if life == null:
			return
		var is_instant: bool = UIMotion.is_instant()
		if life.has_method("get_anim_building_sprites"):
			var anim_list: Array = life.call("get_anim_building_sprites") as Array
			for rec_v in anim_list:
				if not (rec_v is Dictionary):
					continue
				var rec: Dictionary = rec_v as Dictionary
				var sp: Sprite2D = rec.get("sprite", null) as Sprite2D
				if sp == null or not is_instance_valid(sp) or not sp.visible or sp.hframes < 2:
					continue
				var sf: int = clampi(int(rec.get("start_frame", 0)), 0, sp.hframes - 1)
				var bid: String = String(rec.get("bldg_id", ""))
				var k_str: String = String(rec.get("key", ""))
				if not k_str.is_empty():
					_unique_keys[k_str] = true
				elif sp.texture != null:
					_unique_keys[sp.texture.get_instance_id()] = true
				if not sp.is_in_group("ui_decorative"):
					sp.add_to_group("ui_decorative")
				sp.frame = sf
				_tracked.append({
					"sprite": sp,
					"start_frame": sf,
					"phase": float(sf),
					"bldg_id": bid,
					"key": k_str,
				})
			if not _tracked.is_empty():
				return
		# 後備掃描：直接遍歷 CityLifeLayer 建築池內 hframes == 4 之精靈
		var count: int = life.get_bldg_pool_count()
		for i in range(count):
			var sp2: Sprite2D = life.get_bldg_sprite_at(i)
			if sp2 == null or not is_instance_valid(sp2) or not sp2.visible or sp2.hframes != 4:
				continue
			var item: Dictionary = life.get_bldg_item_at(i)
			var gx0: int = int(item.get("gx0", item.get("gx", 0)))
			var gy0: int = int(item.get("gy0", item.get("gy", 0)))
			var sf2: int = int(item.get("frame", ((gx0 * HASH_MUL_X) ^ (gy0 * HASH_MUL_Y)) & HASH_MASK_4)) & 3
			var k2: String = String(item.get("key", ""))
			if not k2.is_empty():
				_unique_keys[k2] = true
			elif sp2.texture != null:
				_unique_keys[sp2.texture.get_instance_id()] = true
			if not sp2.is_in_group("ui_decorative"):
				sp2.add_to_group("ui_decorative")
			sp2.frame = sf2 if is_instant else (sf2 % sp2.hframes)
			_tracked.append({
				"sprite": sp2,
				"start_frame": sf2,
				"phase": float(sf2),
				"bldg_id": String(item.get("bldg_id", "")),
				"key": k2,
			})

	func update(delta: float, view_world_rect: Rect2 = Rect2()) -> void:
		if _tracked.is_empty():
			return
		var is_inst: bool = UIMotion.is_instant()
		var dt: float = minf(delta, _max_delta)
		var use_cull: bool = (not is_inst) and view_world_rect.size.x > 0.0
		var cull_rect: Rect2 = view_world_rect.grow(180.0) if use_cull else Rect2()
		if not is_inst:
			_time_accum += dt
		for i in range(_tracked.size()):
			var rec: Dictionary = _tracked[i] as Dictionary
			var sp: Sprite2D = rec.get("sprite", null) as Sprite2D
			if sp == null or not is_instance_valid(sp) or not sp.visible or sp.hframes < 2:
				continue
			var sf: int = int(rec.get("start_frame", 0))
			if is_inst:
				sp.frame = sf % sp.hframes
				rec["phase"] = float(sf)
			else:
				var ph: float = float(rec.get("phase", float(sf))) + _anim_fps * dt
				rec["phase"] = ph
				if use_cull and not cull_rect.has_point(sp.position):
					_tracked[i] = rec
					continue
				sp.frame = (int(ph)) % sp.hframes
			_tracked[i] = rec

	func get_overlay_sprites() -> Array:
		var out: Array = []
		for rec_v in _tracked:
			var rec: Dictionary = rec_v as Dictionary
			var sp: Sprite2D = rec.get("sprite", null) as Sprite2D
			if sp != null and is_instance_valid(sp) and sp.visible:
				out.append(sp)
		return out

	func get_stats() -> Dictionary:
		var active: int = 0
		for rec_v in _tracked:
			var rec: Dictionary = rec_v as Dictionary
			var sp: Sprite2D = rec.get("sprite", null) as Sprite2D
			if sp != null and is_instance_valid(sp) and sp.visible:
				active += 1
		return {
			"overlay_def_count": _anim_def_count,
			"overlay_active_count": active,
			"overlay_pool_size": _tracked.size(),
			"overlay_texture_cache_count": _unique_keys.size(),
		}


const DEMO_COL_POOR: Color = Color("#806039")
const DEMO_COL_MIDDLE: Color = Color("#688286")
const DEMO_COL_RICH: Color = Color("#C7A366")
const DEMO_COL_ELITE: Color = Color("#6B3B5E")
const DEMO_COL_FRAME: Color = Color("#3A312B")
const DEMO_COL_BG: Color = Color("#EAE2D3")
const DEMO_COL_SEAM: Color = Color("#F7F2E7")
const CITY_BANNER_DEFAULT_W: float = 408.0
const CITY_BANNER_MIN_W: float = 340.0


class CityDemographicsBar extends Control:
	var _poor: int = 0
	var _middle: int = 0
	var _rich: int = 0
	var _elite: int = 0
	var _total: int = 0

	func _init() -> void:
		custom_minimum_size = Vector2(0.0, 12.0)
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		mouse_filter = Control.MOUSE_FILTER_PASS

	func set_counts(poor: int, middle: int, rich: int, total_override: int = -1, elite: int = 0) -> void:
		_poor = maxi(0, poor)
		_middle = maxi(0, middle)
		_rich = maxi(0, rich)
		_elite = maxi(0, elite)
		var sum_c: int = _poor + _middle + _rich + _elite
		_total = total_override if total_override >= 0 else sum_c
		queue_redraw()

	func get_counts() -> Array[int]:
		return [_poor, _middle, _rich, _elite]

	func get_total() -> int:
		return _total

	func _draw() -> void:
		var w: float = size.x
		var h: float = size.y
		if w <= 2.0 or h <= 2.0:
			return
		draw_rect(Rect2(Vector2.ZERO, Vector2(w, h)), DEMO_COL_FRAME, true)
		var inner := Rect2(Vector2(1.0, 1.0), Vector2(maxf(0.0, w - 2.0), maxf(0.0, h - 2.0)))
		draw_rect(inner, DEMO_COL_BG, true)
		var denom: int = maxi(_total, _poor + _middle + _rich + _elite)
		if denom <= 0 or inner.size.x <= 1.0:
			return
		var vals: Array[int] = [_poor, _middle, _elite, _rich]
		var cols: Array[Color] = [DEMO_COL_POOR, DEMO_COL_MIDDLE, DEMO_COL_ELITE, DEMO_COL_RICH]
		var nz: int = 0
		for v in vals:
			if v > 0:
				nz += 1
		var seam_w: float = 1.0
		var usable_w: float = maxf(0.0, inner.size.x - float(maxi(0, nz - 1)) * seam_w)
		var cur_x: float = inner.position.x
		var drawn: int = 0
		var rem: int = nz
		for i in range(4):
			if vals[i] <= 0:
				continue
			if drawn > 0:
				draw_rect(Rect2(Vector2(cur_x, inner.position.y), Vector2(seam_w, inner.size.y)), DEMO_COL_SEAM, true)
				cur_x += seam_w
			var seg_w: float = maxf(0.0, inner.end.x - cur_x) if rem == 1 else clampf(roundf(usable_w * float(vals[i]) / float(denom)), 2.0, usable_w)
			draw_rect(Rect2(Vector2(cur_x, inner.position.y), Vector2(seg_w, inner.size.y)), cols[i], true)
			cur_x += seg_w
			drawn += 1
			rem -= 1
		# 左上 45° 受光柔邊與底緣內影
		draw_line(inner.position, Vector2(inner.end.x, inner.position.y), Color(1.0, 0.973, 0.922, 0.28), 1.0)
		draw_line(Vector2(inner.position.x, inner.end.y - 0.5), Vector2(inner.end.x, inner.end.y - 0.5), Color(0.133, 0.106, 0.090, 0.22), 1.0)


var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _city_id: String = ""

var _world_stage: Control = null
var _base_map_rect: TextureRect = null
var _water_host: Control = null
var _foam_overlay: CityFoamOverlay = null
var _world_canvas: CityWorldCanvas = null
var _moored_ship_layer: Control = null
var _ysort_host: Control = null
var _smoke_host: Control = null
var _ghost_overlay: CityGhostOverlay = null
var _ownership_overlay: CityOwnershipOverlay = null
var _ownership_view_enabled: bool = false
var _modal_open_checker: Callable = Callable()
var _ownership_toggle_btn: Button = null
var _ownership_legend: PanelContainer = null
var _life: CityLifeLayer = null
var _overlay_ctrl: BuildingOverlayController = null
var _moored_ship_sprites: Dictionary = {}
var _moored_ship_meta: Dictionary = {}
var _moored_ship_bob_time: float = 0.0
var _moored_bob_amp_px: float = 2.4
var _moored_bob_speed: float = 1.6
var _moored_sway_rad: float = 0.0314
var _npc_fleet_card: PanelContainer = null
var _npc_fleet_title_lbl: Label = null
var _npc_fleet_flagship_lbl: Label = null
var _npc_fleet_count_lbl: Label = null
var _npc_fleet_status_lbl: Label = null
var _active_npc_fleet_id: String = ""
var _landmark_layer: Control = null
var _landmark_buttons: Dictionary = {}
var _building_buttons: Dictionary = {}
var _building_sub_labels: Dictionary = {}

var _banner_panel: PanelContainer = null
var _banner_icon: TextureRect = null
var _banner_title: Label = null
var _banner_meta_lbl: Label = null
var _banner_info_tag: Label = null
var _banner_sub: Label = null
var _banner_mood_lbl: Label = null
var _banner_pop_total_lbl: Label = null
var _banner_pop_pct_lbl: Label = null
var _banner_pop_bar: CityDemographicsBar = null
var _banner_poor_lbl: Label = null
var _banner_mid_lbl: Label = null
var _banner_rich_lbl: Label = null
var _banner_elite_lbl: Label = null
var _banner_poor_pair: HBoxContainer = null
var _banner_mid_pair: HBoxContainer = null
var _banner_rich_pair: HBoxContainer = null
var _banner_elite_pair: HBoxContainer = null
var _build_toggle_btn: Button = null
var _recenter_btn: Button = null
var _hover_card: PanelContainer = null
var _hover_title: Label = null
var _hover_sub: Label = null
var _quay_panel: PanelContainer = null
var _quay_fleets_box: HBoxContainer = null
var _docked_fleet_buttons: Dictionary = {}

# G17B 營建模式 UI 與狀態（M7-3 節點池化）
var _build_mode: bool = false
var _build_tab: int = 1
var _armed_kind: String = ""
var _armed_sub_id: String = ""
var _armed_facing: String = "SW"
var _last_hover_cell: Vector2i = Vector2i(-999, -999)
var _last_preview_plan: Dictionary = {}
var _valid_placements_cache: Array = []
var _valid_placements_cache_key: String = ""
var _last_build_catalog: Dictionary = {}
var _last_wall_data: Dictionary = {}

var _ghost_tooltip_card: PanelContainer = null
var _ghost_tip_title: Label = null
var _ghost_tip_line1: Label = null
var _ghost_tip_line2: Label = null

var _build_toolbar_panel: PanelContainer = null
var _build_tab_buttons: Array = []
var _btn_rotate_build: Button = null
var _policy_badge_lbl: Label = null
var _btn_exit_build: Button = null
var _build_tab_pages: Array = []
var _build_wh_card_btn: Button = null
var _build_wh_sub_lbl: Label = null
var _build_house_card_btn: Button = null
var _build_house_sub_lbl: Label = null
var _build_house_tier_badge: Label = null
var _build_ws_scroll_box: HBoxContainer = null
var _build_ws_keys: Array = []
var _build_ws_cards: Dictionary = {}
var _build_ws_empty_lbl: Label = null
var _wall_stage_badge_lbl: Label = null
var _wall_cards_box: HBoxContainer = null
var _wall_card_nodes: Dictionary = {}

var _site_card_panel: PanelContainer = null
var _active_site_id: String = ""
var _site_title_lbl: Label = null
var _site_owner_lbl: Label = null
var _site_status_lbl: Label = null
var _site_mat_rows: Array = []
var _site_btn_supply_wh: Button = null
var _site_btn_supply_fl: Button = null
var _site_supply_hint_lbl: Label = null
var _site_btn_procure: Button = null
var _site_procure_panel: PanelContainer = null
var _site_procure_plan_lbl: Label = null
var _site_procure_fleet_opt: OptionButton = null
var _site_procure_confirm_btn: Button = null
var _site_procure_close_btn: Button = null
var _site_procure_open: bool = false
var _site_procure_needed_units: Dictionary = {}
var _site_procure_plan_cache: Dictionary = {}
var _site_feedback_lbl: Label = null

var _acq_card_panel: PanelContainer = null
var _active_acq_kind: String = ""
var _active_acq_target_id: String = ""
var _acq_title_lbl: Label = null
var _acq_owner_lbl: Label = null
var _acq_meta_lbl: Label = null
var _acq_basis_pill: PanelContainer = null
var _acq_basis_badge: Label = null
var _acq_nav_box: PanelContainer = null
var _acq_nav_val_lbl: Label = null
var _acq_earn_box: PanelContainer = null
var _acq_earn_cap_lbl: Label = null
var _acq_earn_val_lbl: Label = null
var _acq_distressed_lbl: Label = null
var _acq_premium_lbl: Label = null
var _acq_total_lbl: Label = null
var _acq_btn_buy: Button = null
var _acq_btn_city_info: Button = null
var _acq_btn_broker: Button = null
var _acq_feedback_lbl: Label = null
var _acq_last_quote: Dictionary = {}

var _last_snapshot: Dictionary = {}
var _biomes_cfg: Dictionary = {}
var _v2_manifest_buildings: Dictionary = {}
var _v2_anim_def_count: int = 0
var _current_port_tier: int = 1
var _sea_base_layer: CitySeaBaseLayer = null
var _foam_phase: float = 0.0
var _foam_accum_sec: float = 0.0
var _foam_breathe_speed: float = FOAM_BREATHE_SPEED_DEFAULT
var _zoom: float = DEFAULT_ZOOM
var _pan_center: Vector2 = Vector2(1600.0, 1280.0)
var _right_hud_inset_px: float = 0.0
var _dragging: bool = false
var _drag_moved: bool = false
var _last_drag_pos: Vector2 = Vector2.ZERO
var _hovered_building: Dictionary = {}
var _grid_overlay_visible: bool = false


func _load_v2_configs() -> void:
	_biomes_cfg = {}
	_v2_manifest_buildings = {}
	_v2_anim_def_count = 0
	var bf: FileAccess = FileAccess.open(BIOMES_CONFIG_PATH, FileAccess.READ)
	if bf != null:
		var btxt: String = bf.get_as_text()
		bf.close()
		var bp: Dictionary = StrictJson.parse(btxt, false)
		if bool(bp.get("ok", false)) and bp.get("value", null) is Dictionary:
			_biomes_cfg = (bp["value"] as Dictionary).duplicate(true)
	var coast_cfg: Dictionary = _biomes_cfg.get("coast_render", {}) as Dictionary
	_foam_breathe_speed = float(int(coast_cfg.get("foam_breathe_speed_permille", int(FOAM_BREATHE_SPEED_DEFAULT * 1000.0)))) / 1000.0
	var mf: FileAccess = FileAccess.open(V2_MANIFEST_PATH, FileAccess.READ)
	if mf != null:
		var mtxt: String = mf.get_as_text()
		mf.close()
		var mp: Dictionary = StrictJson.parse(mtxt, false)
		if bool(mp.get("ok", false)) and mp.get("value", null) is Dictionary:
			var mval: Dictionary = mp["value"] as Dictionary
			var bdict: Dictionary = mval.get("buildings", {}) as Dictionary
			_v2_manifest_buildings = bdict.duplicate(true)
			for bk_v in _v2_manifest_buildings.keys():
				var be: Dictionary = _v2_manifest_buildings[bk_v] as Dictionary
				if int(be.get("anim_frames", 1)) == 4:
					_v2_anim_def_count += 1


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_load_v2_configs()
	_build_ui()


func _build_ui() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	resized.connect(_apply_camera_transform)

	_world_stage = Control.new()
	_world_stage.name = "CityWorldStage"
	_world_stage.size = Vector2(WORLD_W, WORLD_H)
	_world_stage.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_world_stage)

	_base_map_rect = TextureRect.new()
	_base_map_rect.name = "CityBaseMapLayer"
	_base_map_rect.size = Vector2(WORLD_W, WORLD_H)
	_base_map_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_base_map_rect.stretch_mode = TextureRect.STRETCH_TILE
	_base_map_rect.texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
	_base_map_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_base_map_rect.add_to_group("ui_decorative")
	_world_stage.add_child(_base_map_rect)

	_sea_base_layer = CitySeaBaseLayer.new()
	_sea_base_layer.name = "CitySeaBaseLayer"
	_sea_base_layer.setup(_assets, _biomes_cfg)
	_world_stage.add_child(_sea_base_layer)

	_water_host = Control.new()
	_water_host.name = "CityWaterShaderHost"
	_water_host.size = Vector2(WORLD_W, WORLD_H)
	_water_host.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_water_host.add_to_group("ui_decorative")
	_world_stage.add_child(_water_host)

	_foam_overlay = CityFoamOverlay.new()
	_foam_overlay.name = "CityFoamOverlay"
	_world_stage.add_child(_foam_overlay)

	_world_canvas = CityWorldCanvas.new()
	_world_canvas.name = "IsoGridCanvas"
	_world_stage.add_child(_world_canvas)
	_world_canvas.setup_canvas(_assets)
	_world_canvas.set_v2_context(_biomes_cfg, _v2_manifest_buildings, _current_port_tier)
	_world_canvas.set_delegated_layers(true, false)
	_foam_overlay.setup(_world_canvas)
	_world_canvas.bind_foam_overlay(_foam_overlay)

	var sampan_host := Control.new()
	sampan_host.name = "CitySampanHost"
	sampan_host.size = Vector2(WORLD_W, WORLD_H)
	sampan_host.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sampan_host.add_to_group("ui_decorative")
	_world_stage.add_child(sampan_host)

	_ysort_host = Control.new()
	_ysort_host.name = "CityYSortHost"
	_ysort_host.size = Vector2(WORLD_W, WORLD_H)
	_ysort_host.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ysort_host.add_to_group("ui_decorative")
	_world_stage.add_child(_ysort_host)

	# 停泊大船置於 _ysort_host 之後、_smoke_host 之前：等角透視下永遠位於岸邊碼頭與建築前景，飄動絕不被切臉遮擋
	_moored_ship_layer = Control.new()
	_moored_ship_layer.name = "MooredHarborShipLayer"
	_moored_ship_layer.size = Vector2(WORLD_W, WORLD_H)
	_moored_ship_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_moored_ship_layer.add_to_group("ui_decorative")
	_world_stage.add_child(_moored_ship_layer)

	_smoke_host = Control.new()
	_smoke_host.name = "CitySmokeHost"
	_smoke_host.size = Vector2(WORLD_W, WORLD_H)
	_smoke_host.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_smoke_host.add_to_group("ui_decorative")
	_world_stage.add_child(_smoke_host)

	_ghost_overlay = CityGhostOverlay.new()
	_ghost_overlay.name = "CityBuildGhostOverlay"
	_ghost_overlay.setup(_world_canvas)
	_world_stage.add_child(_ghost_overlay)

	_ownership_overlay = CityOwnershipOverlay.new()
	_ownership_overlay.name = "CityOwnershipOverlay"
	_ownership_overlay.setup(_world_canvas, _tb.bold_font())
	_world_stage.add_child(_ownership_overlay)

	_life = CityLifeLayer.new()
	_life.setup(_assets, _water_host, _ysort_host, _smoke_host, sampan_host)
	var vfx_wcfg: Dictionary = (_life.get_vfx_config().get("water", {}) as Dictionary)
	_moored_bob_amp_px = float(int(vfx_wcfg.get("moored_ship_bob_amp_tenths_px", 24))) / 10.0
	_moored_bob_speed = float(int(vfx_wcfg.get("moored_ship_bob_speed_permille", 1600))) / 1000.0
	_moored_sway_rad = deg_to_rad(float(int(vfx_wcfg.get("moored_ship_sway_deg_tenths", 18))) / 10.0)
	_overlay_ctrl = BuildingOverlayController.new()
	_overlay_ctrl.setup(_assets, _v2_anim_def_count, _biomes_cfg)

	_landmark_layer = Control.new()
	_landmark_layer.name = "IsometricLandmarksLayer"
	_landmark_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_landmark_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_landmark_layer)

	# 預建核心功能地標牌匾（置於螢幕座標層，維持 1:1 清晰字級與 M7-3 物件池原地更新）
	for bid_v in LANDMARK_LABELS.keys():
		var bid: String = String(bid_v)
		var info: Dictionary = LANDMARK_LABELS[bid]
		var btn := Button.new()
		btn.name = "BtnIso_%s" % bid
		btn.text = String(info["title"])
		btn.tooltip_text = String(info.get("tooltip", info["title"]))
		btn.custom_minimum_size = Vector2(96.0, 32.0)
		btn.size = Vector2(96.0, 32.0)
		btn.add_theme_font_override("font", _tb.bold_font())
		btn.add_theme_font_size_override("font_size", 14)
		_tb.style_secondary_button(btn, [8, 3], "full")
		btn.add_theme_color_override("font_color", Color(0.97, 0.94, 0.87))
		var target_modal: String = String(info["route"])
		btn.mouse_filter = Control.MOUSE_FILTER_STOP
		btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		btn.pressed.connect(func() -> void: _emit_modal_route(bid, target_modal))
		UIMotion.attach_button_feedback(btn)
		_landmark_layer.add_child(btn)
		_landmark_buttons[bid] = btn
		_building_buttons[bid] = btn

	# 相容既有測試：建立不遮擋畫面之隱藏鍵位參照
	var wh_btn := Button.new()
	wh_btn.name = "BtnIso_bldg_warehouse"
	wh_btn.text = "本號商棧"
	wh_btn.tooltip_text = "本號商棧　尚未設棧"
	wh_btn.custom_minimum_size = Vector2(96.0, 32.0)
	wh_btn.size = Vector2(96.0, 32.0)
	wh_btn.add_theme_font_override("font", _tb.bold_font())
	wh_btn.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(wh_btn, [8, 3], "full")
	wh_btn.hide()
	wh_btn.pressed.connect(func() -> void: activate_building("bldg_warehouse"))
	_landmark_layer.add_child(wh_btn)
	_landmark_buttons["bldg_warehouse"] = wh_btn
	_building_buttons["bldg_warehouse"] = wh_btn

	# 左上角明代古籍卷軸城市名牌卡（G39-W2C 去 AI 感重塑：烏木嵌銅題匾＋溫潤熟宣紙＋三階層人口分佈條）
	_banner_panel = PanelContainer.new()
	_banner_panel.name = "CityInteriorBanner"
	_banner_panel.anchor_left = 0.0
	_banner_panel.anchor_top = 0.0
	_banner_panel.offset_left = 20.0
	_banner_panel.offset_top = 16.0
	_banner_panel.offset_right = 20.0 + CITY_BANNER_DEFAULT_W
	_banner_panel.offset_bottom = 16.0
	_banner_panel.custom_minimum_size = Vector2(CITY_BANNER_DEFAULT_W, 0.0)
	_banner_panel.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_banner_panel.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_banner_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_banner_panel.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_banner_panel.tooltip_text = "點擊查看本港城情、住房床位與四階層民心明細"
	var banner_frame_sb := StyleBoxTexture.new()
	banner_frame_sb.texture = _assets.get_parchment_popup_texture()
	banner_frame_sb.texture_margin_left = 10.0
	banner_frame_sb.texture_margin_top = 10.0
	banner_frame_sb.texture_margin_right = 10.0
	banner_frame_sb.texture_margin_bottom = 10.0
	banner_frame_sb.content_margin_left = 2.0
	banner_frame_sb.content_margin_top = 2.0
	banner_frame_sb.content_margin_right = 2.0
	banner_frame_sb.content_margin_bottom = 2.0
	_banner_panel.add_theme_stylebox_override("panel", banner_frame_sb)
	_banner_panel.mouse_entered.connect(func() -> void:
		_banner_panel.modulate = Color(1.03, 1.02, 1.00, 1.0)
	)
	_banner_panel.mouse_exited.connect(func() -> void:
		_banner_panel.modulate = Color(1.0, 1.0, 1.0, 1.0)
	)
	_banner_panel.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton:
			var mb: InputEventMouseButton = ev as InputEventMouseButton
			if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
				building_route_requested.emit("city_info", {"city_id": _city_id, "port_id": _city_id, "building_id": "bldg_city_banner"})
	)
	add_child(_banner_panel)
	_tb.attach_parchment_surface(_banner_panel, 2.0)
	_tb.attach_drop_shadow(_banner_panel, Vector2(5.0, 7.0), 12, Color(0.06, 0.05, 0.04, 0.42), 4)

	var banner_vb := VBoxContainer.new()
	banner_vb.name = "CityBannerRootVBox"
	banner_vb.mouse_filter = Control.MOUSE_FILTER_PASS
	banner_vb.add_theme_constant_override("separation", 0)
	_banner_panel.add_child(banner_vb)

	# 頂部烏木嵌銅題匾條（無嵌套灰框，呈現古籍匾額質感）
	var hdr_bar := PanelContainer.new()
	hdr_bar.name = "CityBannerHeader"
	hdr_bar.mouse_filter = Control.MOUSE_FILTER_PASS
	hdr_bar.custom_minimum_size = Vector2(0.0, 42.0)
	hdr_bar.add_theme_stylebox_override("panel", _assets.build_configured_stylebox("UI_Plaque_Header_Ebony", [26, 24, 5, 5]))
	banner_vb.add_child(hdr_bar)

	var hdr_hb := HBoxContainer.new()
	hdr_hb.mouse_filter = Control.MOUSE_FILTER_PASS
	hdr_hb.add_theme_constant_override("separation", 8)
	hdr_bar.add_child(hdr_hb)

	_banner_icon = TextureRect.new()
	_banner_icon.name = "CityBannerIcon"
	_banner_icon.custom_minimum_size = Vector2(24.0, 24.0)
	_banner_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_banner_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_banner_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_banner_icon.mouse_filter = Control.MOUSE_FILTER_PASS
	_banner_icon.add_to_group("ui_decorative")
	hdr_hb.add_child(_banner_icon)

	_banner_title = Label.new()
	_banner_title.name = "CityBannerTitle"
	_banner_title.text = "城內總覽"
	_banner_title.mouse_filter = Control.MOUSE_FILTER_PASS
	_banner_title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_banner_title.add_theme_font_override("font", _tb.bold_font())
	_banner_title.add_theme_font_size_override("font_size", 18)
	_banner_title.add_theme_color_override("font_color", _assets.color_of("hud_text_ivory", Color("#FFF8EB")))
	hdr_hb.add_child(_banner_title)

	_banner_meta_lbl = Label.new()
	_banner_meta_lbl.name = "CityBannerMeta"
	_banner_meta_lbl.text = "商港"
	_banner_meta_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_banner_meta_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_banner_meta_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_banner_meta_lbl.clip_text = true
	_banner_meta_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_banner_meta_lbl.add_theme_font_size_override("font_size", 12)
	_banner_meta_lbl.add_theme_color_override("font_color", _assets.color_of("ebony_header_sub", Color("#D9C7A8")))
	hdr_hb.add_child(_banner_meta_lbl)

	_banner_info_tag = Label.new()
	_banner_info_tag.name = "CityBannerInfoTag"
	_banner_info_tag.text = "城情"
	_banner_info_tag.mouse_filter = Control.MOUSE_FILTER_PASS
	_banner_info_tag.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_banner_info_tag.add_theme_font_override("font", _tb.bold_font())
	_banner_info_tag.add_theme_font_size_override("font_size", 12)
	_banner_info_tag.add_theme_color_override("font_color", _assets.color_of("tab_active_hi", Color("#EAD09E")))
	hdr_hb.add_child(_banner_info_tag)

	# 下方溫潤宣紙區（直接落墨，零嵌套灰框）
	var body_pad := MarginContainer.new()
	body_pad.name = "CityBannerBodyMargin"
	body_pad.mouse_filter = Control.MOUSE_FILTER_PASS
	body_pad.add_theme_constant_override("margin_left", 14)
	body_pad.add_theme_constant_override("margin_right", 14)
	body_pad.add_theme_constant_override("margin_top", 8)
	body_pad.add_theme_constant_override("margin_bottom", 10)
	banner_vb.add_child(body_pad)

	var body_vb := VBoxContainer.new()
	body_vb.name = "CityBannerBodyVBox"
	body_vb.mouse_filter = Control.MOUSE_FILTER_PASS
	body_vb.add_theme_constant_override("separation", 6)
	body_pad.add_child(body_vb)

	# 城況列：實質港稅（左）＋ 民心狀態（右）
	var status_row := HBoxContainer.new()
	status_row.name = "CityBannerStatusRow"
	status_row.mouse_filter = Control.MOUSE_FILTER_PASS
	status_row.add_theme_constant_override("separation", 10)
	body_vb.add_child(status_row)

	_banner_sub = Label.new()
	_banner_sub.name = "CityBannerSub"
	_banner_sub.text = ""
	_banner_sub.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_banner_sub.clip_text = true
	_banner_sub.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_banner_sub.mouse_filter = Control.MOUSE_FILTER_PASS
	_banner_sub.add_theme_font_size_override("font_size", 13)
	_banner_sub.add_theme_color_override("font_color", _assets.color_of("secondary_ink", Color("#5C4938")))
	_tb.apply_numeric_font(_banner_sub)
	status_row.add_child(_banner_sub)

	_banner_mood_lbl = Label.new()
	_banner_mood_lbl.name = "CityBannerMood"
	_banner_mood_lbl.text = "民心 安穩"
	_banner_mood_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_banner_mood_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_banner_mood_lbl.add_theme_font_override("font", _tb.bold_font())
	_banner_mood_lbl.add_theme_font_size_override("font_size", 13)
	_banner_mood_lbl.add_theme_color_override("font_color", _assets.color_of("profit_green", Color("#26593C")))
	status_row.add_child(_banner_mood_lbl)

	var div_b := UIInkDivider.new()
	div_b.setup(_assets, 6, 1)
	div_b.mouse_filter = Control.MOUSE_FILTER_PASS
	body_vb.add_child(div_b)

	# 人口分佈區：總人口與上限 ＋ 三段古籍礦物比例條 ＋ 單行三階層人數
	var pop_hdr := HBoxContainer.new()
	pop_hdr.name = "CityBannerPopHeader"
	pop_hdr.mouse_filter = Control.MOUSE_FILTER_PASS
	pop_hdr.add_theme_constant_override("separation", 8)
	body_vb.add_child(pop_hdr)

	_banner_pop_total_lbl = Label.new()
	_banner_pop_total_lbl.name = "CityBannerPopTotal"
	_banner_pop_total_lbl.text = "常住 0 人"
	_banner_pop_total_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_banner_pop_total_lbl.clip_text = true
	_banner_pop_total_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_banner_pop_total_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_banner_pop_total_lbl.add_theme_font_size_override("font_size", 13)
	_banner_pop_total_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink", Color("#1E1815")))
	_tb.apply_bold_numeric_font(_banner_pop_total_lbl)
	pop_hdr.add_child(_banner_pop_total_lbl)

	_banner_pop_pct_lbl = Label.new()
	_banner_pop_pct_lbl.name = "CityBannerPopPct"
	_banner_pop_pct_lbl.text = "貧 0%　中 0%　精 0%　富 0%"
	_banner_pop_pct_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_banner_pop_pct_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_banner_pop_pct_lbl.add_theme_font_size_override("font_size", 12)
	_banner_pop_pct_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink", Color("#5C4938")))
	_tb.apply_numeric_font(_banner_pop_pct_lbl)
	pop_hdr.add_child(_banner_pop_pct_lbl)

	_banner_pop_bar = CityDemographicsBar.new()
	_banner_pop_bar.name = "CityBannerPopBar"
	body_vb.add_child(_banner_pop_bar)

	var leg_row := HBoxContainer.new()
	leg_row.name = "CityBannerPopLegend"
	leg_row.mouse_filter = Control.MOUSE_FILTER_PASS
	leg_row.add_theme_constant_override("separation", 12)
	body_vb.add_child(leg_row)

	var p_pair: Dictionary = _make_demo_icon_pair(leg_row, "UI_Icon_Class_Poor", "CityBannerPopPoor", "0")
	_banner_poor_pair = p_pair["pair"] as HBoxContainer
	_banner_poor_lbl = p_pair["label"] as Label
	var m_pair: Dictionary = _make_demo_icon_pair(leg_row, "UI_Icon_Class_Middle", "CityBannerPopMid", "0")
	_banner_mid_pair = m_pair["pair"] as HBoxContainer
	_banner_mid_lbl = m_pair["label"] as Label
	var e_pair: Dictionary = _make_demo_icon_pair(leg_row, "UI_Icon_Class_Elite", "CityBannerPopElite", "0")
	_banner_elite_pair = e_pair["pair"] as HBoxContainer
	_banner_elite_lbl = e_pair["label"] as Label
	var r_pair: Dictionary = _make_demo_icon_pair(leg_row, "UI_Icon_Class_Rich", "CityBannerPopRich", "0")
	_banner_rich_pair = r_pair["pair"] as HBoxContainer
	_banner_rich_lbl = r_pair["label"] as Label

	# 右上角產籍視角鈕、營建切換鈕與視角回正小鈕
	_ownership_toggle_btn = Button.new()
	_ownership_toggle_btn.name = "BtnToggleOwnershipView"
	_ownership_toggle_btn.text = "產籍"
	_ownership_toggle_btn.tooltip_text = "切換產籍視角（快捷鍵 O）"
	_ownership_toggle_btn.anchor_left = 1.0
	_ownership_toggle_btn.anchor_right = 1.0
	_ownership_toggle_btn.anchor_top = 0.0
	_ownership_toggle_btn.offset_left = -332.0
	_ownership_toggle_btn.offset_right = -246.0
	_ownership_toggle_btn.offset_top = 18.0
	_ownership_toggle_btn.offset_bottom = 52.0
	_ownership_toggle_btn.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_ownership_toggle_btn, [10, 4], "full")
	_ownership_toggle_btn.add_theme_color_override("font_color", Color(0.97, 0.94, 0.87))
	_ownership_toggle_btn.pressed.connect(func() -> void: toggle_ownership_view())
	UIMotion.attach_button_feedback(_ownership_toggle_btn)
	add_child(_ownership_toggle_btn)

	_ownership_legend = PanelContainer.new()
	_ownership_legend.name = "CityOwnershipLegend"
	_ownership_legend.visible = false
	_ownership_legend.anchor_left = 1.0
	_ownership_legend.anchor_right = 1.0
	_ownership_legend.anchor_top = 0.0
	_ownership_legend.offset_left = -332.0
	_ownership_legend.offset_right = -20.0
	_ownership_legend.offset_top = 62.0
	_ownership_legend.offset_bottom = 94.0
	_ownership_legend.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ownership_legend.add_theme_stylebox_override(
		"panel",
		_assets.build_configured_stylebox("UI_Frame_Paper_Plain_Ruled", [8, 8, 2, 2])
	)
	var leg_hb := HBoxContainer.new()
	leg_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	leg_hb.add_theme_constant_override("separation", 12)
	_ownership_legend.add_child(leg_hb)
	for pair_v in [["player", "本號"], ["official", "官府"], ["rival", "他號"], ["civic", "民間"]]:
		var pair_arr: Array = pair_v as Array
		var item_hb := HBoxContainer.new()
		item_hb.add_theme_constant_override("separation", 4)
		var sw := OwnershipLegendSwatch.new()
		sw.setup(String(pair_arr[0]))
		item_hb.add_child(sw)
		var lb := Label.new()
		lb.text = String(pair_arr[1])
		lb.add_theme_font_override("font", _tb.bold_font())
		lb.add_theme_font_size_override("font_size", 12)
		lb.add_theme_color_override("font_color", Color("#2B2623"))
		item_hb.add_child(lb)
		leg_hb.add_child(item_hb)
	add_child(_ownership_legend)

	_build_toggle_btn = Button.new()
	_build_toggle_btn.name = "BtnToggleCityBuildMode"
	_build_toggle_btn.text = "營建"
	_build_toggle_btn.tooltip_text = "切換實體棋盤營建模式（快捷鍵 B）"
	_build_toggle_btn.anchor_left = 1.0
	_build_toggle_btn.anchor_right = 1.0
	_build_toggle_btn.anchor_top = 0.0
	_build_toggle_btn.offset_left = -236.0
	_build_toggle_btn.offset_right = -134.0
	_build_toggle_btn.offset_top = 18.0
	_build_toggle_btn.offset_bottom = 52.0
	_build_toggle_btn.add_theme_font_size_override("font_size", 14)
	_build_toggle_btn.icon = _assets.get_texture("UI_Icon_Stat_Build")
	_build_toggle_btn.expand_icon = true
	_tb.style_secondary_button(_build_toggle_btn, [10, 4], "full")
	_build_toggle_btn.add_theme_color_override("font_color", Color(0.97, 0.94, 0.87))
	_build_toggle_btn.pressed.connect(func() -> void: toggle_build_mode())
	UIMotion.attach_button_feedback(_build_toggle_btn)
	add_child(_build_toggle_btn)

	_recenter_btn = Button.new()
	_recenter_btn.name = "BtnRecenterCityView"
	_recenter_btn.text = "回正視角"
	_recenter_btn.anchor_left = 1.0
	_recenter_btn.anchor_right = 1.0
	_recenter_btn.anchor_top = 0.0
	_recenter_btn.offset_left = -124.0
	_recenter_btn.offset_right = -20.0
	_recenter_btn.offset_top = 18.0
	_recenter_btn.offset_bottom = 52.0
	_recenter_btn.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_recenter_btn, [10, 4], "full")
	_recenter_btn.pressed.connect(recenter_camera)
	UIMotion.attach_button_feedback(_recenter_btn)
	add_child(_recenter_btn)

	# 懸停建築／竹棚資訊小卡（平時隱藏，滑鼠指上民居／工坊時浮現）
	_hover_card = PanelContainer.new()
	_hover_card.name = "CityHoverInfoCard"
	_hover_card.anchor_left = 0.0
	_hover_card.anchor_top = 1.0
	_hover_card.offset_left = 20.0
	_hover_card.offset_right = 310.0
	_hover_card.offset_top = -200.0
	_hover_card.offset_bottom = -132.0
	_hover_card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hover_card.hide()
	_tb.style_framed_parchment_box(_hover_card, 12, 8)
	add_child(_hover_card)
	_tb.attach_parchment_surface(_hover_card, 2.0)

	var hvb := VBoxContainer.new()
	hvb.add_theme_constant_override("separation", 3)
	_hover_card.add_child(hvb)

	_hover_title = Label.new()
	_hover_title.add_theme_font_override("font", _tb.bold_font())
	_hover_title.add_theme_font_size_override("font_size", 14)
	_hover_title.add_theme_color_override("font_color", Color("#2B2623"))
	hvb.add_child(_hover_title)

	_hover_sub = Label.new()
	_hover_sub.add_theme_font_size_override("font_size", 12)
	_hover_sub.add_theme_color_override("font_color", Color("#5C4938"))
	_tb.apply_numeric_font(_hover_sub)
	hvb.add_child(_hover_sub)

	# 左下方碼頭停泊船隊條
	_quay_panel = PanelContainer.new()
	_quay_panel.name = "CityQuayFleetsPanel"
	_quay_panel.anchor_left = 0.0
	_quay_panel.anchor_right = 0.0
	_quay_panel.anchor_top = 1.0
	_quay_panel.anchor_bottom = 1.0
	_quay_panel.offset_left = 96.0
	_quay_panel.offset_right = 700.0
	_quay_panel.offset_top = -114.0
	_quay_panel.offset_bottom = -16.0
	_tb.style_framed_parchment_box(_quay_panel, 12, 8)
	add_child(_quay_panel)
	_tb.attach_parchment_surface(_quay_panel, 2.0)
	_tb.attach_drop_shadow(_quay_panel, Vector2(6.0, 8.0), 14, Color(0.06, 0.05, 0.04, 0.45), 5)

	var q_vb := VBoxContainer.new()
	q_vb.add_theme_constant_override("separation", 4)
	_quay_panel.add_child(q_vb)

	var q_hdr := Label.new()
	q_hdr.text = "碼頭停泊船隊"
	q_hdr.add_theme_font_override("font", _tb.bold_font())
	q_hdr.add_theme_font_size_override("font_size", 13)
	q_hdr.add_theme_color_override("font_color", Color("#2B2623"))
	q_vb.add_child(q_hdr)

	var q_div := UIInkDivider.new()
	q_div.setup(_assets, 8, 1)
	q_vb.add_child(q_div)

	var q_scroll := ScrollContainer.new()
	q_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	q_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	q_vb.add_child(q_scroll)

	_quay_fleets_box = HBoxContainer.new()
	_quay_fleets_box.name = "QuayDockedFleetsBox"
	_quay_fleets_box.add_theme_constant_override("separation", 8)
	q_scroll.add_child(_quay_fleets_box)

	# G17B 隨游標報價浮標（宣紙器物紋理底板，動態避邊）
	_ghost_tooltip_card = PanelContainer.new()
	_ghost_tooltip_card.name = "CityBuildGhostTooltip"
	_ghost_tooltip_card.custom_minimum_size = Vector2(210.0, 62.0)
	_ghost_tooltip_card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ghost_tooltip_card.hide()
	_tb.style_framed_parchment_box(_ghost_tooltip_card, 12, 8)
	add_child(_ghost_tooltip_card)
	_tb.attach_parchment_surface(_ghost_tooltip_card, 2.0)
	_tb.attach_drop_shadow(_ghost_tooltip_card, Vector2(4.0, 6.0), 10, Color(0.06, 0.05, 0.04, 0.42), 4)

	var gtvb := VBoxContainer.new()
	gtvb.add_theme_constant_override("separation", 2)
	_ghost_tooltip_card.add_child(gtvb)

	_ghost_tip_title = Label.new()
	_ghost_tip_title.add_theme_font_override("font", _tb.bold_font())
	_ghost_tip_title.add_theme_font_size_override("font_size", 13)
	_ghost_tip_title.add_theme_color_override("font_color", Color("#2B2623"))
	gtvb.add_child(_ghost_tip_title)

	_ghost_tip_line1 = Label.new()
	_ghost_tip_line1.add_theme_font_size_override("font_size", 12)
	_ghost_tip_line1.add_theme_color_override("font_color", Color("#5C4938"))
	_tb.apply_numeric_font(_ghost_tip_line1)
	gtvb.add_child(_ghost_tip_line1)

	_ghost_tip_line2 = Label.new()
	_ghost_tip_line2.add_theme_font_size_override("font_size", 12)
	_ghost_tip_line2.add_theme_color_override("font_color", Color("#26593C"))
	_tb.apply_numeric_font(_ghost_tip_line2)
	gtvb.add_child(_ghost_tip_line2)

	_build_g17b_toolbar()
	_build_g17b_site_card()
	_build_g27b_acquisition_card()
	_build_npc_fleet_card()


func open_city(city_id: String) -> void:
	var changed: bool = (_city_id != city_id)
	_city_id = city_id
	if changed:
		clear_build_selection()
		close_site_card()
		close_acquisition_card()
		close_npc_fleet_card()
		if _build_mode:
			set_build_mode(false)
	refresh()
	if changed:
		recenter_camera()


func current_city_id() -> String:
	return _city_id


func recenter_camera() -> void:
	var tpl: Dictionary = _last_snapshot.get("template", {})
	var cx: float = float(tpl.get("focus_center_x", 1600))
	var cy: float = float(tpl.get("focus_center_y", 1280))
	var vw: float = size.x if size.x > 100.0 else 1920.0
	var vh: float = size.y if size.y > 100.0 else 1016.0
	var min_z_fit: float = maxf(vw / WORLD_W, vh / WORLD_H)
	_zoom = clampf(DEFAULT_ZOOM, maxf(MIN_ZOOM, min_z_fit), MAX_ZOOM)
	_pan_center = Vector2(cx + (_right_hud_inset_px * 0.5) / _zoom, cy)
	_apply_camera_transform()


func set_right_hud_inset(inset_px: float) -> void:
	_right_hud_inset_px = maxf(0.0, inset_px)
	_apply_camera_transform()


func _apply_camera_transform() -> void:
	if _world_stage == null:
		return
	var vw: float = size.x if size.x > 100.0 else 1920.0
	var vh: float = size.y if size.y > 100.0 else 1016.0
	var usable_w: float = maxf(320.0, vw - _right_hud_inset_px)
	var min_z_fit: float = maxf(vw / WORLD_W, vh / WORLD_H)
	_zoom = clampf(_zoom, maxf(MIN_ZOOM, min_z_fit), MAX_ZOOM)
	var half_w: float = (vw * 0.5) / _zoom
	var half_h: float = (vh * 0.5) / _zoom
	var max_pan_x: float = maxf(half_w, WORLD_W - half_w + (_right_hud_inset_px / _zoom))
	_pan_center.x = clampf(_pan_center.x, half_w, max_pan_x)
	_pan_center.y = clampf(_pan_center.y, half_h, WORLD_H - half_h)
	_world_stage.scale = Vector2(_zoom, _zoom)
	_world_stage.position = Vector2(vw * 0.5, vh * 0.5) - _pan_center * _zoom
	_layout_floating_panels(vw, vh, usable_w)
	_reposition_landmarks()


func _make_demo_icon_pair(parent: HBoxContainer, icon_key: String, lbl_name: String, init_txt: String) -> Dictionary:
	var pair := HBoxContainer.new()
	pair.name = "%sPair" % lbl_name
	pair.mouse_filter = Control.MOUSE_FILTER_PASS
	pair.add_theme_constant_override("separation", 3)
	parent.add_child(pair)

	var ic := TextureRect.new()
	ic.texture = _assets.get_scaled_icon_texture(icon_key, 20)
	ic.custom_minimum_size = Vector2(20.0, 20.0)
	ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ic.add_to_group("ui_decorative")
	pair.add_child(ic)

	var lbl := Label.new()
	lbl.name = lbl_name
	lbl.text = init_txt
	lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink", Color("#1E1815")))
	_tb.apply_numeric_font(lbl)
	pair.add_child(lbl)
	return {"pair": pair, "icon": ic, "label": lbl}


func _layout_floating_panels(vw: float, vh: float, usable_w_in: float = -1.0) -> void:
	var usable_w: float = usable_w_in if usable_w_in > 0.0 else maxf(320.0, vw - _right_hud_inset_px)
	var right_ins: float = maxf(0.0, vw - usable_w)
	if _banner_panel != null:
		var bw: float = clampf(CITY_BANNER_DEFAULT_W, CITY_BANNER_MIN_W, maxf(CITY_BANNER_MIN_W, usable_w - 280.0))
		_banner_panel.custom_minimum_size = Vector2(bw, 0.0)
		_banner_panel.offset_left = 20.0
		_banner_panel.offset_top = 16.0
		_banner_panel.offset_right = 20.0 + bw
		_banner_panel.reset_size()
	if _ownership_toggle_btn != null:
		_ownership_toggle_btn.offset_left = -(right_ins + 332.0)
		_ownership_toggle_btn.offset_right = -(right_ins + 246.0)
	if _ownership_legend != null:
		_ownership_legend.offset_left = -(right_ins + 332.0)
		_ownership_legend.offset_right = -(right_ins + 20.0)
	if _build_toggle_btn != null:
		_build_toggle_btn.offset_left = -(right_ins + 236.0)
		_build_toggle_btn.offset_right = -(right_ins + 134.0)
	if _recenter_btn != null:
		_recenter_btn.offset_left = -(right_ins + 124.0)
		_recenter_btn.offset_right = -(right_ins + 20.0)
	if _build_toolbar_panel != null:
		var tb_w: float = maxf(640.0, usable_w - 40.0)
		var tb_h: float = 224.0
		_build_toolbar_panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
		_build_toolbar_panel.position = Vector2(20.0, maxf(80.0, vh - tb_h - 16.0))
		_build_toolbar_panel.size = Vector2(tb_w, tb_h)
		_build_toolbar_panel.remove_meta(UIMotion.META_BASE_POS)
	var card_top_y: float = 100.0 if _ownership_view_enabled else 68.0
	if _site_card_panel != null:
		var sc_w: float = 368.0
		_site_card_panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
		_site_card_panel.position = Vector2(maxf(20.0, usable_w - sc_w - 20.0), card_top_y)
		_site_card_panel.custom_minimum_size = Vector2(sc_w, 0.0)
		_site_card_panel.size = Vector2(sc_w, 0.0)
		_site_card_panel.reset_size()
		_site_card_panel.remove_meta(UIMotion.META_BASE_POS)
	if _acq_card_panel != null:
		var ac_w: float = 432.0
		_acq_card_panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
		_acq_card_panel.position = Vector2(maxf(20.0, usable_w - ac_w - 20.0), card_top_y)
		_acq_card_panel.custom_minimum_size = Vector2(ac_w, 0.0)
		_acq_card_panel.size = Vector2(ac_w, 0.0)
		_acq_card_panel.reset_size()
		_acq_card_panel.remove_meta(UIMotion.META_BASE_POS)
	if _npc_fleet_card != null:
		var nc_w: float = 272.0
		_npc_fleet_card.set_anchors_preset(Control.PRESET_TOP_LEFT)
		_npc_fleet_card.custom_minimum_size = Vector2(nc_w, 0.0)
		_npc_fleet_card.size = Vector2(nc_w, 0.0)
		_npc_fleet_card.reset_size()
		var nc_h: float = maxf(116.0, _npc_fleet_card.get_combined_minimum_size().y)
		_npc_fleet_card.position = Vector2(20.0, maxf(96.0, vh - nc_h - 128.0))
		_npc_fleet_card.remove_meta(UIMotion.META_BASE_POS)


func get_visible_world_rect(margin_px: float = 160.0) -> Rect2:
	var vw: float = size.x if size.x > 100.0 else 1560.0
	var vh: float = size.y if size.y > 100.0 else 1016.0
	var half_vis: Vector2 = Vector2(vw * 0.5, vh * 0.5) / maxf(_zoom, 0.05)
	var pad: Vector2 = Vector2(margin_px, margin_px)
	return Rect2(_pan_center - half_vis - pad, (half_vis + pad) * 2.0)


func _process(delta: float) -> void:
	if not visible:
		return
	if _life != null:
		_life.update_citizens(delta)
		if _life.has_method("update_vfx"):
			_life.call("update_vfx", delta, get_visible_world_rect())
	if _overlay_ctrl != null:
		_overlay_ctrl.update(delta, get_visible_world_rect())
	if _foam_overlay != null and not UIMotion.is_instant():
		_foam_accum_sec += minf(delta, ANIM_MAX_DELTA_SEC)
		if _foam_accum_sec >= 0.05:
			var step_t: float = _foam_accum_sec
			_foam_accum_sec = fmod(_foam_accum_sec, 0.05)
			_foam_phase += step_t * _foam_breathe_speed
			_foam_overlay.set_foam_phase(_foam_phase)
	_update_moored_ship_bobbing(delta)


func _update_moored_ship_bobbing(delta: float) -> void:
	if _moored_ship_sprites.is_empty():
		return
	var is_instant: bool = UIMotion.is_instant()
	if not is_instant:
		_moored_ship_bob_time += minf(delta, ANIM_MAX_DELTA_SEC)
	for fid_v in _moored_ship_sprites.keys():
		var fid: String = String(fid_v)
		var sp: LayeredShipSprite = _moored_ship_sprites[fid] as LayeredShipSprite
		if sp == null or not is_instance_valid(sp):
			continue
		var meta: Dictionary = _moored_ship_meta.get(fid, {}) as Dictionary
		if not meta.has("base_pos"):
			continue
		var base_pos: Vector2 = meta["base_pos"] as Vector2
		if is_instant:
			sp.position = base_pos
			sp.rotation = 0.0
		else:
			var ph: float = float(meta.get("phase", 0.0))
			var bob_y: float = sin(_moored_ship_bob_time * _moored_bob_speed + ph) * _moored_bob_amp_px
			var sway: float = sin(_moored_ship_bob_time * (_moored_bob_speed * 0.72) + ph * 1.3) * _moored_sway_rad
			sp.position = Vector2(base_pos.x, base_pos.y + bob_y)
			sp.rotation = sway


func _resolve_snapshot_month() -> int:
	var snap_m: int = int(_last_snapshot.get("month", 0))
	if snap_m >= 1 and snap_m <= 12:
		return snap_m
	if _session != null and _session.world() != null:
		var tpd: int = maxi(1, _session.ticks_per_day())
		var day_z: int = maxi(0, _session.world().current_tick()) / tpd
		return ((day_z % FALLBACK_DAYS_PER_YEAR) / FALLBACK_DAYS_PER_MONTH) + 1
	return DEFAULT_SEASON_MONTH


func _build_workshop_runtime_states() -> Dictionary:
	var states: Dictionary = {}
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return states
	var w = _session.world()
	if w == null or not w.has_method("get_city"):
		return states
	var sim = w.get_city(_city_id)
	if sim == null:
		return states
	var shortage_ids: Dictionary = {}
	if sim.has_method("last_settlement_report"):
		var rep_v = sim.call("last_settlement_report")
		if rep_v is Dictionary:
			var rep: Dictionary = rep_v as Dictionary
			var ms_v = rep.get("material_shortage", {})
			if ms_v is Dictionary:
				for mk in (ms_v as Dictionary).keys():
					if bool((ms_v as Dictionary)[mk]):
						shortage_ids[String(mk)] = true
			elif ms_v is Array:
				for mk in (ms_v as Array):
					shortage_ids[String(mk)] = true
	if not sim.has_method("workshops"):
		return states
	for ws_v in sim.workshops():
		if ws_v == null:
			continue
		var wid: String = String(ws_v.get("workshop_id"))
		if wid.is_empty():
			continue
		var is_moth: bool = bool(ws_v.get("is_mothballed"))
		var act_w: int = int(ws_v.get("active_workers"))
		var has_shortage: bool = shortage_ids.has(wid)
		var is_op: bool = (not is_moth) and (act_w > 0) and (not has_shortage)
		states[wid] = {
			"active_workers": act_w,
			"is_mothballed": is_moth,
			"is_operating": is_op,
			"material_shortage": has_shortage,
		}
	return states


func refresh() -> void:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var ci: Dictionary = _session.build_city_info_data(_city_id)
	var port_tier: int = clampi(int(ci.get("port_tier", _session.get_port_tier(_city_id))), 1, 5)
	_current_port_tier = port_tier
	_last_snapshot = _session.city_grid_snapshot(_city_id)
	var tpl_r: Dictionary = _last_snapshot.get("template", {}) as Dictionary
	if _base_map_rect != null:
		var land_map: Dictionary = _biomes_cfg.get("port_land_map", {}) as Dictionary
		var default_land: String = String(_biomes_cfg.get("default_land_key", "City_BaseMap_01_Jiangnan_Estuary_Land"))
		var land_key: String = String(land_map.get(_city_id, default_land))
		_base_map_rect.texture = _assets.get_texture(land_key)
	if _sea_base_layer != null and not tpl_r.is_empty():
		_sea_base_layer.apply_template(tpl_r, port_tier)
	if _world_canvas != null:
		_world_canvas.set_v2_context(_biomes_cfg, _v2_manifest_buildings, port_tier)
		_world_canvas.apply_snapshot(_last_snapshot)
	if _ghost_overlay != null:
		_ghost_overlay.queue_redraw()
	if _ownership_overlay != null:
		var seal_ch: String = _resolve_player_seal_char()
		_ownership_overlay.set_state(
			_last_snapshot.get("buildings", []) as Array,
			String(_hovered_building.get("building_id", "")),
			_ownership_view_enabled,
			seal_ch
		)
	if _life != null and _world_canvas != null and not tpl_r.is_empty():
		if _life.has_method("set_port_tier"):
			_life.call("set_port_tier", port_tier)
		_life.set_month(_resolve_snapshot_month())
		var draw_items_r: Array = _world_canvas.get_draw_items_cache()
		var scale_pm_r: int = int(tpl_r.get("sprite_scale_permille", 625))
		var hover_id_r: String = String(_hovered_building.get("building_id", ""))
		var ws_states_r: Dictionary = _build_workshop_runtime_states()
		var supports_ws_states: bool = false
		for m_v in _life.get_method_list():
			var m: Dictionary = m_v as Dictionary
			if String(m.get("name", "")) == "sync_draw_items":
				var m_args: Array = m.get("args", []) as Array
				supports_ws_states = (m_args.size() >= 4)
				break
		if supports_ws_states:
			_life.call("sync_draw_items", draw_items_r, scale_pm_r, hover_id_r, ws_states_r)
		else:
			_life.sync_draw_items(draw_items_r, scale_pm_r, hover_id_r)
		var pop_val: int = int(ci.get("total_population", 1200))
		_life.sync_citizens(tpl_r, _world_canvas.get_road_map(), pop_val, scale_pm_r)
		if _overlay_ctrl != null:
			_overlay_ctrl.sync_overlays(_life)

	_banner_icon.texture = _assets.get_port_texture(port_tier)
	_banner_title.text = String(ci.get("name_zh", _city_id))
	var wall_lbl: String = _sanitize_ui_text(String(_last_snapshot.get("wall_stage_label_zh", "無牆聚落")))
	var depth_raw: String = String(ci.get("harbor_depth", ""))
	var depth_short: String = "深水" if depth_raw == "deep" else ("淺水" if depth_raw == "shallow" else _sanitize_ui_text(String(ci.get("depth_label_zh", ""))))
	var eff_tax_txt: String = _sanitize_ui_text(_session.city_effective_trade_tax_text(_city_id))
	var is_live_b: bool = bool(_last_snapshot.get("is_live", false))
	var liv_b: Dictionary = ci.get("livelihood", {}) as Dictionary
	var pop_total_b: int = int(ci.get("pop_total", ci.get("total_population", 0)))
	var pop_poor_b: int = maxi(0, int(ci.get("pop_poor", 0)))
	var pop_mid_b: int = maxi(0, int(ci.get("pop_middle", 0)))
	var pop_rich_b: int = maxi(0, int(ci.get("pop_rich", 0)))
	var pop_elite_b: int = maxi(0, int(ci.get("pop_elite", 0)))
	var pop_rich_only_b: int = maxi(0, int(ci.get("pop_rich_only", pop_rich_b - pop_elite_b)))
	var pop_poor_pct_b: int = int(ci.get("pop_poor_pct", 0))
	var pop_mid_pct_b: int = int(ci.get("pop_mid_pct", ci.get("pop_middle_pct", 0)))
	var pop_rich_only_pct_b: int = int(ci.get("pop_rich_only_pct", ci.get("pop_rich_pct", 0)))
	var pop_elite_pct_b: int = int(ci.get("pop_elite_pct", 0))
	var t_bed_b: int = int(liv_b.get("total_beds", ci.get("total_beds", 0)))
	var fresh_b: String = _sanitize_ui_text(String(ci.get("freshness_text", "即時" if is_live_b else "市舶舊錄")))

	if _banner_meta_lbl != null:
		_banner_meta_lbl.text = "%s　%s" % [wall_lbl, depth_short] if not depth_short.is_empty() else wall_lbl
	if _banner_info_tag != null:
		_banner_info_tag.text = "城情" if is_live_b else fresh_b

	var liv_state_txt: String = "暫無即時值"
	var mood_col: Color = _assets.color_of("secondary_ink", Color("#5C4938"))
	if is_live_b and not liv_b.is_empty():
		liv_state_txt = _sanitize_ui_text(String(liv_b.get("banner_state_text", "安穩")))
		var tone_b: String = String(liv_b.get("banner_state_tone", "normal"))
		if tone_b == "danger":
			mood_col = _assets.color_of("loss_red", Color("#9A2B22"))
		elif tone_b == "amber":
			mood_col = Color("#8C5D18")
		elif tone_b == "good":
			mood_col = _assets.color_of("profit_green", Color("#26593C"))
		else:
			mood_col = _assets.color_of("secondary_ink", Color("#5C4938"))
	else:
		liv_state_txt = _sanitize_ui_text(String(liv_b.get("banner_state_text", "")))
		if liv_state_txt.is_empty() or liv_state_txt == fresh_b:
			liv_state_txt = "暫無即時值"

	var tax_tip_b: String = "%s\n點擊城牌查看城情、床位與四階層民心明細" % _sanitize_ui_text(_session.city_trade_tax_tooltip(_city_id))
	_banner_sub.text = "港稅 %s" % eff_tax_txt
	_banner_sub.tooltip_text = tax_tip_b
	if _banner_mood_lbl != null:
		_banner_mood_lbl.text = "民心 %s" % liv_state_txt
		_banner_mood_lbl.add_theme_color_override("font_color", mood_col)
		_banner_mood_lbl.tooltip_text = tax_tip_b

	if _banner_pop_total_lbl != null:
		if t_bed_b > 0:
			_banner_pop_total_lbl.text = "常住 %s 人（上限 %s）" % [_session.format_int_comma(pop_total_b), _session.format_int_comma(t_bed_b)]
		else:
			_banner_pop_total_lbl.text = "常住 %s 人（%s）" % [_session.format_int_comma(pop_total_b), fresh_b]
	if _banner_pop_pct_lbl != null:
		_banner_pop_pct_lbl.text = "貧 %d%%　中 %d%%　精 %d%%　富 %d%%" % [pop_poor_pct_b, pop_mid_pct_b, pop_elite_pct_b, pop_rich_only_pct_b]
	var pop_detail_tip: String = "總人口 %s 人　貧民 %s　中產 %s　精英 %s　富戶 %s" % [
		_session.format_int_comma(pop_total_b),
		_session.format_int_comma(pop_poor_b),
		_session.format_int_comma(pop_mid_b),
		_session.format_int_comma(pop_elite_b),
		_session.format_int_comma(pop_rich_only_b),
	]
	if _banner_pop_bar != null:
		_banner_pop_bar.set_counts(pop_poor_b, pop_mid_b, pop_rich_only_b, pop_total_b, pop_elite_b)
		_banner_pop_bar.tooltip_text = pop_detail_tip
	if _banner_poor_lbl != null:
		_banner_poor_lbl.text = _session.format_int_comma(pop_poor_b)
	if _banner_poor_pair != null:
		_banner_poor_pair.tooltip_text = "貧民 %s 人（佔 %d%%）\n%s" % [_session.format_int_comma(pop_poor_b), pop_poor_pct_b, pop_detail_tip]
	if _banner_mid_lbl != null:
		_banner_mid_lbl.text = _session.format_int_comma(pop_mid_b)
	if _banner_mid_pair != null:
		_banner_mid_pair.tooltip_text = "中產 %s 人（佔 %d%%）\n%s" % [_session.format_int_comma(pop_mid_b), pop_mid_pct_b, pop_detail_tip]
	if _banner_rich_lbl != null:
		_banner_rich_lbl.text = _session.format_int_comma(pop_rich_only_b)
	if _banner_rich_pair != null:
		_banner_rich_pair.tooltip_text = "富戶 %s 人（佔 %d%%）\n%s" % [_session.format_int_comma(pop_rich_only_b), pop_rich_only_pct_b, pop_detail_tip]
	if _banner_elite_lbl != null:
		_banner_elite_lbl.text = _session.format_int_comma(pop_elite_b)
	if _banner_elite_pair != null:
		_banner_elite_pair.tooltip_text = "精英 %s 人（佔 %d%%）\n%s" % [_session.format_int_comma(pop_elite_b), pop_elite_pct_b, pop_detail_tip]
	if _banner_panel != null:
		_banner_panel.reset_size()

	_refresh_quay_fleets()
	if _build_mode:
		_refresh_build_toolbar()
		_refresh_valid_placements_overlay()
	if not _active_site_id.is_empty() and _site_card_panel != null and _site_card_panel.visible:
		_refresh_site_card()
	if not _active_acq_target_id.is_empty() and _acq_card_panel != null and _acq_card_panel.visible:
		_refresh_acquisition_card()
	_apply_camera_transform()


func _reposition_landmarks() -> void:
	if _world_canvas == null or _last_snapshot.is_empty():
		return
	var vw: float = size.x if size.x > 100.0 else 1920.0
	var vh: float = size.y if size.y > 100.0 else 1016.0
	var usable_w: float = maxf(320.0, vw - _right_hud_inset_px)
	var bmap: Dictionary = {}
	for b_v in _last_snapshot.get("buildings", []):
		var b: Dictionary = b_v
		bmap[String(b["building_id"])] = b
		if String(b["kind"]) == "warehouse" and String(b.get("owner_label_zh", "")) == "本號產業":
			bmap["bldg_warehouse"] = b

	for bid_v in _landmark_buttons.keys():
		var bid: String = String(bid_v)
		var btn: Button = _landmark_buttons[bid] as Button
		if not bmap.has(bid):
			if bid == "bldg_warehouse":
				btn.tooltip_text = "本號商棧　尚未設棧"
			btn.hide()
			continue
		if bid == "bldg_warehouse":
			btn.tooltip_text = "本號商棧　貨倉盤點"
		var b: Dictionary = bmap[bid]
		var gx: float = float(int(b["gx"])) + float(int(b["w"])) * 0.5
		var gy: float = float(int(b["gy"])) + float(int(b["h"])) * 0.5
		var wpt: Vector2 = _world_canvas.grid_to_world(gx, gy)
		var tpl_lm: Dictionary = _last_snapshot.get("template", {})
		var g_scale_lm: float = float(tpl_lm.get("sprite_scale_permille", 625)) / 1000.0
		var y_off: float = (LANDMARK_OFFSET_3X3 if int(b["w"]) >= 3 else LANDMARK_OFFSET_2X2) * g_scale_lm
		if bid == "bldg_dock":
			y_off = LANDMARK_OFFSET_DOCK * g_scale_lm
		elif bid == "bldg_shipyard":
			y_off = LANDMARK_OFFSET_SY * g_scale_lm
		var spt: Vector2 = Vector2(vw * 0.5, vh * 0.5) + (wpt - Vector2(0.0, y_off) - _pan_center) * _zoom
		var bw: float = maxf(96.0, btn.size.x)
		var bh: float = maxf(32.0, btn.size.y)
		var px: float = spt.x - bw * 0.5
		var py: float = spt.y - bh * 0.5
		if px < 4.0 or py < 4.0 or px + bw > usable_w - 4.0 or py + bh > vh - 4.0:
			btn.hide()
			continue
		var btn_rect := Rect2(px, py, bw, bh)
		var blocked_by_hud: bool = false
		if _banner_panel != null and _banner_panel.visible and _banner_panel.get_rect().grow(6.0).intersects(btn_rect):
			blocked_by_hud = true
		if _quay_panel != null and _quay_panel.visible and _quay_panel.get_rect().grow(6.0).intersects(btn_rect):
			blocked_by_hud = true
		if blocked_by_hud:
			btn.hide()
			continue
		btn.size = Vector2(bw, bh)
		btn.position = Vector2(px, py)
		btn.show()


func _landmark_building_at_local_pos(local_pos: Vector2) -> Dictionary:
	if _last_snapshot.is_empty():
		return {}
	var bmap: Dictionary = {}
	for b_v in _last_snapshot.get("buildings", []):
		var b: Dictionary = b_v
		bmap[String(b["building_id"])] = b
		if String(b["kind"]) == "warehouse" and String(b.get("owner_label_zh", "")) == "本號產業":
			bmap["bldg_warehouse"] = b
	for bid_v in _landmark_buttons.keys():
		var bid: String = String(bid_v)
		var btn: Button = _landmark_buttons[bid] as Button
		if btn == null or not btn.visible:
			continue
		if btn.get_rect().has_point(local_pos) and bmap.has(bid):
			return bmap[bid] as Dictionary
	return {}


func _refresh_moored_harbor_ships(docked_player: Array, docked_npc: Array = []) -> void:
	if _moored_ship_layer == null:
		return
	var tpl: Dictionary = _last_snapshot.get("template", {})
	var berths: Array = tpl.get("moored_ship_berths", [])
	var g_scale: float = float(tpl.get("sprite_scale_permille", 625)) / 1000.0
	var keep_ids: Dictionary = {}
	var ship_centers: Array = []
	_moored_ship_meta.clear()
	# 校準停泊大船比例：1024px 畫布中實船體僅佔約 55%，故放大至 310 * g_scale（≈194px 畫布，福船實寬高約 110×128px）
	var ship_px: float = roundf(310.0 * g_scale)
	if ship_px < 168.0:
		ship_px = 168.0
	# 純視覺向海側外推 1.85 格，讓船體吃水線完全避開岸邊碼頭與造船塢（gy=64 屋簷），不改動核心泊位資料
	var wf_side_m: String = String(tpl.get("waterfront_side", "SW")).strip_edges().to_upper()
	var step_x_m: float = float(tpl.get("iso_step_x", 40))
	var step_y_m: float = float(tpl.get("iso_step_y", 20))
	var seaward_off := Vector2(-step_x_m * 1.85, step_y_m * 1.85)
	if wf_side_m == "SE":
		seaward_off = Vector2(step_x_m * 1.85, step_y_m * 1.85)
	elif wf_side_m == "NE":
		seaward_off = Vector2(step_x_m * 1.85, -step_y_m * 1.85)
	elif wf_side_m == "NW":
		seaward_off = Vector2(-step_x_m * 1.85, -step_y_m * 1.85)

	var assigned: Array = []
	for fl_v in docked_player:
		if assigned.size() >= berths.size():
			break
		assigned.append({"fleet": fl_v, "is_npc": false})
	for npc_v in docked_npc:
		if assigned.size() >= berths.size():
			break
		assigned.append({"fleet": npc_v, "is_npc": true})

	var depth_order: Array = []
	for i in range(assigned.size()):
		var entry: Dictionary = assigned[i]
		var fl: Fleet.FleetInstance = entry["fleet"]
		var is_npc: bool = bool(entry["is_npc"])
		var fid: String = fl.fleet_id
		keep_ids[fid] = true
		var lead_type: String = String((fl.ships[0] as Dictionary).get("ship_type_id", "fuchuan")) if not fl.ships.is_empty() else "fuchuan"
		var berth: Dictionary = berths[i]
		var default_heading: String = "NW" if wf_side_m == "SE" else "NE"
		var dir_code: String = String(berth.get("heading", berth.get("dir", default_heading)))
		var faction: String = "merchant" if is_npc else "player"
		var sprite: LayeredShipSprite = _moored_ship_sprites.get(fid, null) as LayeredShipSprite
		if sprite == null or not is_instance_valid(sprite):
			sprite = LayeredShipSprite.new()
			sprite.name = "MooredShip_%s" % fid
			sprite.add_to_group("ui_decorative")
			_moored_ship_layer.add_child(sprite)
			_moored_ship_sprites[fid] = sprite
		sprite.configure(_assets, lead_type, dir_code, faction, ship_px, true, float(i) * 1.4)
		sprite.set_show_wake(false)
		if _life != null and _life.flag_breeze_material() != null:
			sprite.set_flag_material(_life.flag_breeze_material())
		var bx: float = float(berth["x"]) + seaward_off.x
		var by: float = float(berth["y"]) + seaward_off.y
		var sx: float = bx - ship_px * 0.5
		var sy: float = by - ship_px * 0.62
		var base_pos := Vector2(sx, sy)
		sprite.pivot_offset = Vector2(ship_px * 0.5, ship_px * 0.62)
		sprite.position = base_pos
		sprite.rotation = 0.0
		var b_center := Vector2(bx, by + ship_px * 0.04)
		ship_centers.append(b_center)
		depth_order.append({"sprite": sprite, "sort_y": by})
		var summary: Dictionary = _session.public_npc_fleet_summary(fl) if (is_npc and _session != null) else {}
		_moored_ship_meta[fid] = {
			"fleet_id": fid,
			"is_npc": is_npc,
			"faction": faction,
			"heading": dir_code,
			"berth_index": i,
			"world_rect": Rect2(sx + ship_px * 0.16, sy + ship_px * 0.16, ship_px * 0.68, ship_px * 0.68),
			"summary": summary,
			"center": b_center,
			"base_pos": base_pos,
			"phase": float(i) * 1.4,
		}
	# 停泊大船彼此依水線 Y 固定排序（飄動僅改 position，不觸發跨幀換序）
	depth_order.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["sort_y"]) < float(b["sort_y"])
	)
	for di in range(depth_order.size()):
		var dsp: Node = depth_order[di]["sprite"] as Node
		if dsp != null and dsp.get_parent() == _moored_ship_layer:
			_moored_ship_layer.move_child(dsp, di)
	if _life != null:
		_life.sync_water(tpl, ship_centers)
	for old_id_v in _moored_ship_sprites.keys().duplicate():
		var old_id: String = String(old_id_v)
		if not keep_ids.has(old_id):
			var old_sp: Node = _moored_ship_sprites[old_id] as Node
			if old_sp != null and is_instance_valid(old_sp):
				if old_sp.get_parent() != null:
					old_sp.get_parent().remove_child(old_sp)
				old_sp.queue_free()
			_moored_ship_sprites.erase(old_id)
	if not _active_npc_fleet_id.is_empty() and not _moored_ship_meta.has(_active_npc_fleet_id):
		close_npc_fleet_card()


func _refresh_quay_fleets() -> void:
	for ch in _quay_fleets_box.get_children():
		_quay_fleets_box.remove_child(ch)
		ch.queue_free()
	_docked_fleet_buttons.clear()

	if _session == null or not _session.is_ready() or _city_id.is_empty():
		_refresh_moored_harbor_ships([], [])
		return
	var docked: Array = _session.docked_player_fleets_at(_city_id)
	var docked_npc: Array = _session.docked_npc_fleets_at(_city_id)
	_refresh_moored_harbor_ships(docked, docked_npc)
	if docked.is_empty():
		var empty_lbl := Label.new()
		empty_lbl.text = "本港目前無我方停泊船隊"
		empty_lbl.add_theme_font_size_override("font_size", 13)
		empty_lbl.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		_quay_fleets_box.add_child(empty_lbl)
		return

	for fl_v in docked:
		var fl: Fleet.FleetInstance = fl_v
		var fid: String = fl.fleet_id
		var lead_type: String = String((fl.ships[0] as Dictionary).get("ship_type_id", "fuchuan")) if not fl.ships.is_empty() else "fuchuan"
		var btn := Button.new()
		btn.name = "BtnQuayFleet_%s" % fid
		btn.text = ""
		btn.custom_minimum_size = Vector2(210.0, 44.0)
		_tb.style_secondary_button(btn, [8, 4])
		btn.pressed.connect(func() -> void: docked_fleet_clicked.emit(fid))
		UIMotion.attach_button_feedback(btn)
		_quay_fleets_box.add_child(btn)

		var hb := HBoxContainer.new()
		hb.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		hb.alignment = BoxContainer.ALIGNMENT_CENTER
		hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		hb.add_theme_constant_override("separation", 6)
		btn.add_child(hb)

		var s_ico := TextureRect.new()
		s_ico.texture = _assets.get_ship_texture(lead_type)
		s_ico.custom_minimum_size = Vector2(28.0, 28.0)
		s_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		s_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		s_ico.mouse_filter = Control.MOUSE_FILTER_IGNORE
		s_ico.add_to_group("ui_decorative")
		hb.add_child(s_ico)

		var n_lbl := Label.new()
		n_lbl.text = "%s　艦船（%d）" % [_session.fleet_display_name(fl), fl.ships.size()]
		n_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		n_lbl.add_theme_font_size_override("font_size", 12)
		n_lbl.add_theme_color_override("font_color", Color(0.97, 0.94, 0.87))
		_tb.apply_numeric_font(n_lbl)
		hb.add_child(n_lbl)

		_docked_fleet_buttons[fid] = btn


func _building_at_local_pos(local_pos: Vector2) -> Dictionary:
	if _world_canvas == null or _last_snapshot.is_empty():
		return {}
	var world_pos: Vector2 = _pan_center + (local_pos - size * 0.5) / _zoom
	var gp: Vector2i = _world_canvas.world_to_grid(world_pos)
	var aw: Dictionary = _last_snapshot.get("active_wall_project", {}) as Dictionary
	if not aw.is_empty():
		var aw_pt: String = String(aw.get("project_type", ""))
		var tpl: Dictionary = _last_snapshot.get("template", {}) as Dictionary
		var g_key: String = "gate_slots_inner" if aw_pt == "wall_to_inner" else ("gate_slots_outer" if aw_pt == "wall_to_outer" else "")
		if not g_key.is_empty():
			for gs_v in (tpl.get(g_key, []) as Array):
				var gs: Dictionary = gs_v
				var gx: int = int(gs.get("gx", 0))
				var gy: int = int(gs.get("gy", 0))
				var gw: int = int(gs.get("w", 3))
				var gh: int = int(gs.get("h", 3))
				if gp.x >= gx and gp.x < gx + gw and gp.y >= gy and gp.y < gy + gh:
					return {
						"building_id": String(aw.get("project_id", "wall_gate_inner" if aw_pt == "wall_to_inner" else "wall_gate_outer")),
						"kind": "wall_construction",
						"project_id": String(aw.get("project_id", "")),
						"project_type": aw_pt,
						"owner_label_zh": "城防築城",
						"title_zh": String(aw.get("display_name_zh", "城門築城工地")),
						"gx": gx, "gy": gy, "w": gw, "h": gh,
					}
	for b_v in _last_snapshot.get("buildings", []):
		var b: Dictionary = b_v
		var k: String = String(b["kind"])
		if k == "prop" or k == "foliage":
			continue
		var gx: int = int(b["gx"])
		var gy: int = int(b["gy"])
		var bw: int = int(b["w"])
		var bh: int = int(b["h"])
		if gp.x >= gx and gp.x < gx + bw and gp.y >= gy and gp.y < gy + bh:
			return b
	return _landmark_building_at_local_pos(local_pos)


func _describe_building(b: Dictionary) -> Dictionary:
	var k: String = String(b.get("kind", ""))
	var owner_lbl: String = String(b.get("owner_label_zh", "地方坊肆"))
	var score: int = int(b.get("location_score", 40))
	var title: String = "建築"
	var sub: String = owner_lbl
	match k:
		"market":
			title = "港口大市集"
			sub = "官市　點擊開啟雙價交易"
		"yamen":
			title = "市舶司衙門"
			sub = "公署　點擊查看公庫與築城"
		"broker":
			title = "牙行商會館"
			sub = "商會　點擊查閱商情"
		"shipyard":
			title = "造船塢"
			sub = "港務　點擊造船與修船"
		"dock":
			title = "港口碼頭"
			sub = "官碼頭　泊位裝卸"
		"tavern":
			title = "臨港酒館"
			sub = "市井　招募水手與打探風聲"
		"warehouse":
			title = "商棧貨倉"
			sub = "%s　點擊盤點貨倉" % owner_lbl
		"housing":
			title = "內城大院" if score >= 100 else ("外城青瓦民居" if score >= 60 else "鄉郊草堂瓦舍")
			sub = "%s　地段分 %d" % [owner_lbl, score]
		"workshop":
			var gid: String = String(b.get("good_id", ""))
			title = "%s工坊" % String(GOOD_NAME_ZH.get(gid, "特產"))
			sub = "%s　地段分 %d" % [owner_lbl, score]
		"construction":
			title = "竹棚營建工地"
			sub = "%s　點擊查看進度與補料" % owner_lbl
		"wall_construction":
			title = String(b.get("title_zh", "城門築城工地"))
			sub = "城防工地　點擊查看進度與補料"
	return {"title": title, "sub": sub}


func _make_bronze_close_button(btn_name: String, on_pressed: Callable) -> TextureButton:
	var btn := TextureButton.new()
	btn.name = btn_name
	btn.texture_normal = _assets.get_texture("UI_Icon_Close_Bronze")
	btn.ignore_texture_size = true
	btn.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
	btn.custom_minimum_size = Vector2(CLOSE_BTN_ICON_PX, CLOSE_BTN_ICON_PX)
	btn.tooltip_text = TOOLTIP_CLOSE_ZH
	btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn.pressed.connect(on_pressed)
	return btn


func _resolve_player_seal_char() -> String:
	if _session != null and _session.has_method("player_display_name"):
		var nm: String = String(_session.call("player_display_name")).strip_edges()
		if not nm.is_empty():
			return nm.substr(0, 1)
	return "本"


func is_ownership_view_enabled() -> bool:
	return _ownership_view_enabled


func set_modal_open_checker(cb: Callable) -> void:
	_modal_open_checker = cb


func _has_blocking_upper_modal() -> bool:
	if _modal_open_checker.is_valid():
		return bool(_modal_open_checker.call())
	var cur: Node = get_parent()
	while cur != null:
		if cur.has_method("is_any_upper_modal_open"):
			return bool(cur.call("is_any_upper_modal_open"))
		cur = cur.get_parent()
	return false


func set_ownership_view_enabled(enabled: bool) -> void:
	_ownership_view_enabled = enabled
	if _ownership_overlay != null:
		_ownership_overlay.set_state(
			_last_snapshot.get("buildings", []) as Array,
			String(_hovered_building.get("building_id", "")),
			_ownership_view_enabled,
			_resolve_player_seal_char()
		)
	if _ownership_legend != null:
		_ownership_legend.visible = _ownership_view_enabled
	if _ownership_toggle_btn != null:
		if _ownership_view_enabled:
			_ownership_toggle_btn.text = "產籍中"
			_tb.style_primary_button(_ownership_toggle_btn, [10, 4], "full")
		else:
			_ownership_toggle_btn.text = "產籍"
			_tb.style_secondary_button(_ownership_toggle_btn, [10, 4], "full")
			_ownership_toggle_btn.add_theme_color_override("font_color", Color(0.97, 0.94, 0.87))
	var vw: float = size.x if size.x > 100.0 else 1560.0
	var vh: float = size.y if size.y > 100.0 else 1016.0
	_layout_floating_panels(vw, vh)


func toggle_ownership_view() -> void:
	set_ownership_view_enabled(not _ownership_view_enabled)


func _unhandled_input(event: InputEvent) -> void:
	if not visible:
		return
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			var fo: Control = get_viewport().gui_get_focus_owner() if get_viewport() != null else null
			if fo is LineEdit or fo is TextEdit:
				return
			if ke.keycode == KEY_O:
				if _has_blocking_upper_modal():
					return
				toggle_ownership_view()
				get_viewport().set_input_as_handled()
				return
			if _build_mode and ke.keycode == KEY_R:
				rotate_build_facing()
				get_viewport().set_input_as_handled()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_zoom = clampf(_zoom + ZOOM_STEP, MIN_ZOOM, MAX_ZOOM)
			_apply_camera_transform()
			accept_event()
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_zoom = clampf(_zoom - ZOOM_STEP, MIN_ZOOM, MAX_ZOOM)
			_apply_camera_transform()
			accept_event()
		elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
			if _build_mode:
				handle_escape()
				accept_event()
		elif mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.double_click and mb.pressed and _armed_kind.is_empty():
				recenter_camera()
				accept_event()
			elif mb.pressed:
				_dragging = true
				_drag_moved = false
				_last_drag_pos = mb.position
				accept_event()
			else:
				if _dragging and not _drag_moved:
					if _build_mode:
						if not _armed_kind.is_empty() and _world_canvas != null:
							var wp: Vector2 = _pan_center + (mb.position - size * 0.5) / _zoom
							var gp: Vector2i = _world_canvas.world_to_grid(wp)
							confirm_build_placement_at_grid(gp.x, gp.y)
					else:
						var ship_hit: Dictionary = _moored_ship_at_local_pos(mb.position)
						if not ship_hit.is_empty():
							if bool(ship_hit.get("is_npc", false)):
								open_npc_fleet_card(String(ship_hit["fleet_id"]))
							else:
								close_npc_fleet_card()
								docked_fleet_clicked.emit(String(ship_hit["fleet_id"]))
						else:
							var hit: Dictionary = _building_at_local_pos(mb.position)
							if not hit.is_empty():
								_handle_building_click(hit)
							else:
								close_npc_fleet_card()
				_dragging = false
				accept_event()
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if _dragging:
			var delta: Vector2 = mm.position - _last_drag_pos
			if delta.length_squared() > 9.0:
				_drag_moved = true
			_last_drag_pos = mm.position
			_pan_center -= delta / _zoom
			_apply_camera_transform()
			if _ghost_tooltip_card != null:
				_ghost_tooltip_card.hide()
			accept_event()
		elif _build_mode:
			_hover_card.hide()
			if not _armed_kind.is_empty() and _world_canvas != null:
				var wp2: Vector2 = _pan_center + (mm.position - size * 0.5) / _zoom
				var gp2: Vector2i = _world_canvas.world_to_grid(wp2)
				if gp2 != _last_hover_cell or _last_preview_plan.is_empty():
					preview_grid_cell(gp2.x, gp2.y)
				_position_ghost_tooltip(mm.position)
			elif _ghost_tooltip_card != null:
				_ghost_tooltip_card.hide()
		else:
			if _ghost_tooltip_card != null:
				_ghost_tooltip_card.hide()
			var ship_hv: Dictionary = _moored_ship_at_local_pos(mm.position)
			if not ship_hv.is_empty():
				_hovered_building = {}
				if _world_canvas != null:
					_world_canvas.set_hovered_building("")
				if _ownership_overlay != null:
					_ownership_overlay.set_hovered_id("")
				if _life != null:
					_life.update_hovered_building("")
				if bool(ship_hv.get("is_npc", false)):
					var sm: Dictionary = ship_hv.get("summary", {}) as Dictionary
					_hover_title.text = String(sm.get("trader_name_zh", "外來商號"))
					_hover_sub.text = "%s　艦船（%d）　點擊查看公開船訊" % [String(sm.get("flagship_name_zh", "商船")), int(sm.get("ship_count", 1))]
				else:
					_hover_title.text = "我方停泊船隊"
					_hover_sub.text = "本號艦隊　點擊開啟調度"
				_hover_card.show()
			else:
				var hit: Dictionary = _building_at_local_pos(mm.position)
				_hovered_building = hit
				var hbid: String = String(hit.get("building_id", ""))
				if _world_canvas != null:
					_world_canvas.set_hovered_building(hbid)
				if _ownership_overlay != null:
					_ownership_overlay.set_hovered_id(hbid)
				if _life != null:
					_life.update_hovered_building(hbid)
				if hit.is_empty():
					_hover_card.hide()
				else:
					var info: Dictionary = _describe_building(hit)
					_hover_title.text = String(info["title"])
					_hover_sub.text = String(info["sub"])
					_hover_card.show()


func _handle_building_click(b: Dictionary) -> void:
	var k: String = String(b.get("kind", ""))
	if k == "construction" or k == "wall_construction":
		open_site_card(String(b.get("building_id", b.get("project_id", ""))))
		return
	var is_player: bool = (String(b.get("owner_label_zh", "")) == "本號產業")
	match k:
		"market", "dock":
			_emit_modal_route(String(b["building_id"]), "market_trade")
		"yamen":
			_emit_modal_route("bldg_yamen", "city_yamen_treasury")
		"broker":
			_emit_modal_route("bldg_broker", "city_broker_guild")
		"shipyard":
			_emit_modal_route("bldg_shipyard", "shipyard_fleet")
		"tavern":
			_emit_modal_route("bldg_tavern", "city_tavern")
		"warehouse":
			_emit_modal_route("bldg_warehouse", "city_warehouse")
		"housing":
			if is_player:
				close_acquisition_card()
				var h_bid: String = String(b.get("building_id", ""))
				_emit_modal_route(
					h_bid if not h_bid.is_empty() else "bldg_player_housing",
					"city_housing",
					{"selected_building_id": h_bid, "default_tab": 0}
				)
			else:
				open_acquisition_card("housing", String(b.get("building_id", "")))
		"workshop":
			if is_player:
				close_acquisition_card()
				var w_bid: String = String(b.get("building_id", ""))
				_emit_modal_route(
					w_bid if not w_bid.is_empty() else "bldg_player_workshop",
					"city_workshop",
					{"selected_building_id": w_bid, "default_tab": 0, "output_good_id": String(b.get("good_id", ""))}
				)
			else:
				open_acquisition_card("workshop", String(b.get("building_id", "")))


func _emit_modal_route(bldg_id: String, modal_id: String, extra: Dictionary = {}) -> void:
	var ctx: Dictionary = {"city_id": _city_id, "port_id": _city_id, "building_id": bldg_id}
	for k in extra.keys():
		ctx[k] = extra[k]
	building_route_requested.emit(modal_id, ctx)


func activate_building(bldg_id: String) -> Dictionary:
	for sp_v in BUILDING_SPECS:
		var sp: Dictionary = sp_v
		if String(sp["id"]) == bldg_id:
			var modal_id: String = String(sp["route_modal"])
			var ctx: Dictionary = {"city_id": _city_id, "port_id": _city_id, "building_id": bldg_id}
			building_route_requested.emit(modal_id, ctx)
			return {"ok": true, "modal_id": modal_id, "context": ctx}
	return {"ok": false, "error": "未知建築編號：%s" % bldg_id}


# ================================================================ G17B 營建工具列與工地浮卡

func _style_tab_btn(btn: Button, active: bool) -> void:
	var key: String = "UI_Tab_Active_Bronze" if active else "UI_Tab_Inactive_WoodWell"
	var sb: StyleBoxTexture = _assets.build_configured_stylebox(key, [14, 5], Color(1.0, 1.0, 1.0, 1.0), "full")
	btn.add_theme_stylebox_override("normal", sb)
	btn.add_theme_stylebox_override("hover", sb)
	btn.add_theme_stylebox_override("pressed", sb)
	btn.add_theme_stylebox_override("focus", sb)
	btn.add_theme_color_override("font_color", Color("#FFF8EB") if active else Color("#F5EFE2"))
	btn.add_theme_color_override("font_hover_color", Color("#FFF8EB"))
	btn.add_theme_color_override("font_pressed_color", Color("#FFF8EB"))


func _build_g17b_toolbar() -> void:
	_build_toolbar_panel = PanelContainer.new()
	_build_toolbar_panel.name = "CityBuildToolbar"
	_build_toolbar_panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_build_toolbar_panel.position = Vector2(20.0, 776.0)
	_build_toolbar_panel.size = Vector2(1520.0, 224.0)
	_build_toolbar_panel.custom_minimum_size = Vector2(0.0, 216.0)
	_build_toolbar_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_build_toolbar_panel.hide()
	_tb.style_framed_parchment_box(_build_toolbar_panel, 14, 10)
	add_child(_build_toolbar_panel)
	_tb.attach_parchment_surface(_build_toolbar_panel, 2.0)
	_tb.attach_drop_shadow(_build_toolbar_panel, Vector2(0.0, -4.0), 14, Color(0.06, 0.05, 0.04, 0.44), 5)

	var root_vb := VBoxContainer.new()
	root_vb.add_theme_constant_override("separation", 8)
	_build_toolbar_panel.add_child(root_vb)

	# 頂部頁籤列：4 分頁 + 工坊區策唯讀徽標 + 退出營建鈕
	var tab_hb := HBoxContainer.new()
	tab_hb.add_theme_constant_override("separation", 8)
	root_vb.add_child(tab_hb)

	var tab_names: Array = ["本號商棧", "本號民居", "本號工坊", "城防築城"]
	_build_tab_buttons.clear()
	for i in range(tab_names.size()):
		var tbtn := Button.new()
		tbtn.name = "BtnBuildTab_%d" % i
		tbtn.text = String(tab_names[i])
		tbtn.custom_minimum_size = Vector2(108.0, 32.0)
		tbtn.add_theme_font_override("font", _tb.bold_font())
		tbtn.add_theme_font_size_override("font_size", 14)
		var cap_i: int = i
		tbtn.pressed.connect(func() -> void: set_build_tab(cap_i))
		_style_tab_btn(tbtn, i == _build_tab)
		UIMotion.attach_button_feedback(tbtn)
		tab_hb.add_child(tbtn)
		_build_tab_buttons.append(tbtn)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tab_hb.add_child(spacer)

	_btn_rotate_build = Button.new()
	_btn_rotate_build.name = "BtnRotateCityBuildFacing"
	_btn_rotate_build.text = "轉向：朝西南"
	_btn_rotate_build.tooltip_text = "切換建築朝向（快捷鍵 R）"
	_btn_rotate_build.custom_minimum_size = Vector2(138.0, 32.0)
	_btn_rotate_build.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_rotate_build, [10, 4], "full")
	_btn_rotate_build.add_theme_color_override("font_color", Color(0.97, 0.94, 0.87))
	_btn_rotate_build.pressed.connect(func() -> void: rotate_build_facing())
	UIMotion.attach_button_feedback(_btn_rotate_build)
	tab_hb.add_child(_btn_rotate_build)

	var pol_badge := PanelContainer.new()
	pol_badge.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 4, Color(0.95, 0.92, 0.85, 1.0)))
	tab_hb.add_child(pol_badge)

	_policy_badge_lbl = Label.new()
	_policy_badge_lbl.name = "CityWorkshopPolicyBadge"
	_policy_badge_lbl.text = "工坊：城內外皆可"
	_policy_badge_lbl.add_theme_font_size_override("font_size", 12)
	_policy_badge_lbl.add_theme_color_override("font_color", Color("#5C4938"))
	pol_badge.add_child(_policy_badge_lbl)

	_btn_exit_build = Button.new()
	_btn_exit_build.name = "BtnExitCityBuildMode"
	_btn_exit_build.text = "退出營建"
	_btn_exit_build.tooltip_text = "退出營建模式返回觀覽"
	_btn_exit_build.custom_minimum_size = Vector2(104.0, 32.0)
	_btn_exit_build.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_exit_build, [10, 4], "full")
	_btn_exit_build.add_theme_color_override("font_color", Color(0.97, 0.94, 0.87))
	_btn_exit_build.pressed.connect(func() -> void: set_build_mode(false))
	UIMotion.attach_button_feedback(_btn_exit_build)
	tab_hb.add_child(_btn_exit_build)

	var tb_div := UIInkDivider.new()
	tb_div.setup(_assets, 8, 1)
	root_vb.add_child(tb_div)

	# 分頁內容區
	_build_tab_pages.clear()

	# Tab 0: 本號商棧
	var p_wh := HBoxContainer.new()
	p_wh.name = "BuildPageWarehouse"
	p_wh.add_theme_constant_override("separation", 12)
	p_wh.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vb.add_child(p_wh)
	var wh_pair: Dictionary = _make_single_build_card(p_wh, "BtnPickWarehouse", TOOLBAR_ICON_WAREHOUSE_SW, "本號商棧", "貨倉與免稅轉運基地")
	_build_wh_card_btn = wh_pair["btn"] as Button
	_build_wh_sub_lbl = wh_pair["sub"] as Label
	_build_wh_card_btn.pressed.connect(_on_warehouse_card_pressed)
	var wh_note := Label.new()
	wh_note.text = "每港限設一座，落位後自動連通官街"
	wh_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	wh_note.custom_minimum_size = Vector2(280.0, 0.0)
	wh_note.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wh_note.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	wh_note.add_theme_font_size_override("font_size", 13)
	wh_note.add_theme_color_override("font_color", Color("#5C4938"))
	p_wh.add_child(wh_note)
	_build_tab_pages.append(p_wh)

	# Tab 1: 本號民居
	var p_hs := HBoxContainer.new()
	p_hs.name = "BuildPageHousing"
	p_hs.add_theme_constant_override("separation", 12)
	p_hs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vb.add_child(p_hs)
	var hs_pair: Dictionary = _make_single_build_card(p_hs, "BtnPickHousing", TOOLBAR_ICON_HOUSING_SW, "本號民居", "依選址分區自動建宅")
	_build_house_card_btn = hs_pair["btn"] as Button
	_build_house_sub_lbl = hs_pair["sub"] as Label
	_build_house_tier_badge = hs_pair["tier_badge"] as Label
	_build_house_card_btn.pressed.connect(func() -> void: _on_build_card_clicked("housing", ""))
	var hs_note := Label.new()
	hs_note.text = "甲區大院　乙區商宅　丙區瓦舍，點空地即建"
	hs_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hs_note.custom_minimum_size = Vector2(280.0, 0.0)
	hs_note.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hs_note.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hs_note.add_theme_font_size_override("font_size", 13)
	hs_note.add_theme_color_override("font_color", Color("#5C4938"))
	p_hs.add_child(hs_note)
	_build_tab_pages.append(p_hs)

	# Tab 2: 本號工坊（水平捲動 M7-3 池化）
	var p_ws := ScrollContainer.new()
	p_ws.name = "BuildPageWorkshops"
	p_ws.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p_ws.size_flags_vertical = Control.SIZE_EXPAND_FILL
	p_ws.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	p_ws.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	root_vb.add_child(p_ws)
	_build_ws_scroll_box = HBoxContainer.new()
	_build_ws_scroll_box.name = "BuildWorkshopsHBox"
	_build_ws_scroll_box.add_theme_constant_override("separation", 10)
	_build_ws_scroll_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	p_ws.add_child(_build_ws_scroll_box)
	_build_ws_empty_lbl = Label.new()
	_build_ws_empty_lbl.text = "本港目前無可興建之特產工坊"
	_build_ws_empty_lbl.add_theme_font_size_override("font_size", 13)
	_build_ws_empty_lbl.add_theme_color_override("font_color", Color("#5C4938"))
	_build_ws_empty_lbl.hide()
	_build_ws_scroll_box.add_child(_build_ws_empty_lbl)
	_build_tab_pages.append(p_ws)

	# Tab 3: 城防築城
	var p_wall := HBoxContainer.new()
	p_wall.name = "BuildPageWalls"
	p_wall.add_theme_constant_override("separation", 12)
	p_wall.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vb.add_child(p_wall)

	var st_box := PanelContainer.new()
	st_box.custom_minimum_size = Vector2(156.0, 0.0)
	st_box.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, Color(0.95, 0.92, 0.85, 1.0)))
	p_wall.add_child(st_box)
	var st_vb := VBoxContainer.new()
	st_vb.alignment = BoxContainer.ALIGNMENT_CENTER
	st_vb.add_theme_constant_override("separation", 4)
	st_box.add_child(st_vb)
	var st_cap := Label.new()
	st_cap.text = "目前城防"
	st_cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	st_cap.add_theme_font_size_override("font_size", 12)
	st_cap.add_theme_color_override("font_color", Color("#5C4938"))
	st_vb.add_child(st_cap)
	_wall_stage_badge_lbl = Label.new()
	_wall_stage_badge_lbl.name = "CityWallStageBadge"
	_wall_stage_badge_lbl.text = "無牆聚落"
	_wall_stage_badge_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_wall_stage_badge_lbl.add_theme_font_override("font", _tb.bold_font())
	_wall_stage_badge_lbl.add_theme_font_size_override("font_size", 15)
	_wall_stage_badge_lbl.add_theme_color_override("font_color", Color("#2B2623"))
	st_vb.add_child(_wall_stage_badge_lbl)

	_wall_cards_box = HBoxContainer.new()
	_wall_cards_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_wall_cards_box.add_theme_constant_override("separation", 12)
	p_wall.add_child(_wall_cards_box)
	_build_wall_card_slot("wall_to_inner", "修築內城牆")
	_build_wall_card_slot("wall_to_outer", "擴築外郭大城牆")
	_build_tab_pages.append(p_wall)

	_sync_build_tab_visibility()


func _make_single_build_card(parent: Control, btn_name: String, asset_key: String, title: String, sub_txt: String) -> Dictionary:
	var btn := Button.new()
	btn.name = btn_name
	btn.text = ""
	btn.custom_minimum_size = Vector2(288.0, 82.0)
	btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn.add_theme_stylebox_override("normal", _tb.make_recessed_card_stylebox(10, 8, Color(0.96, 0.93, 0.87, 1.0)))
	btn.add_theme_stylebox_override("hover", _tb.make_recessed_card_stylebox(10, 8, Color(0.99, 0.96, 0.89, 1.0)))
	btn.add_theme_stylebox_override("pressed", _tb.make_recessed_card_stylebox(10, 8, Color(0.90, 0.85, 0.72, 1.0)))
	btn.add_theme_stylebox_override("focus", _tb.make_recessed_card_stylebox(10, 8, Color(0.99, 0.96, 0.89, 1.0)))
	UIMotion.attach_button_feedback(btn)
	parent.add_child(btn)

	var hb := HBoxContainer.new()
	hb.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	hb.offset_left = 10.0
	hb.offset_right = -10.0
	hb.offset_top = 6.0
	hb.offset_bottom = -6.0
	hb.add_theme_constant_override("separation", 10)
	hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	btn.add_child(hb)

	var ico := TextureRect.new()
	ico.texture = _assets.get_texture(asset_key)
	ico.custom_minimum_size = Vector2(62.0, 62.0)
	ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ico.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ico.add_to_group("ui_decorative")
	hb.add_child(ico)

	var vb := VBoxContainer.new()
	vb.alignment = BoxContainer.ALIGNMENT_CENTER
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 3)
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hb.add_child(vb)

	var thb := HBoxContainer.new()
	thb.add_theme_constant_override("separation", 6)
	thb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_child(thb)

	var tl := Label.new()
	tl.text = title
	tl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tl.add_theme_font_override("font", _tb.bold_font())
	tl.add_theme_font_size_override("font_size", 14)
	tl.add_theme_color_override("font_color", Color("#2B2623"))
	tl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	thb.add_child(tl)

	var tier_badge := Label.new()
	tier_badge.text = ""
	tier_badge.visible = false
	tier_badge.add_theme_font_override("font", _tb.bold_font())
	tier_badge.add_theme_font_size_override("font_size", 12)
	tier_badge.add_theme_color_override("font_color", Color("#8E261E"))
	tier_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	thb.add_child(tier_badge)

	var sl := Label.new()
	sl.text = sub_txt
	sl.add_theme_font_size_override("font_size", 12)
	sl.add_theme_color_override("font_color", Color("#5C4938"))
	sl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	sl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tb.apply_numeric_font(sl)
	vb.add_child(sl)

	var pl := Label.new()
	pl.visible = false
	pl.add_theme_font_size_override("font_size", 12)
	pl.add_theme_color_override("font_color", Color("#2C6E49"))
	pl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	pl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tb.apply_numeric_font(pl)
	vb.add_child(pl)

	var ll := Label.new()
	ll.visible = false
	ll.add_theme_font_size_override("font_size", 12)
	ll.add_theme_color_override("font_color", Color("#5C4938"))
	ll.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	ll.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tb.apply_numeric_font(ll)
	vb.add_child(ll)
	return {"btn": btn, "title": tl, "sub": sl, "profit": pl, "labor": ll, "icon": ico, "tier_badge": tier_badge}


func _build_wall_card_slot(project_type: String, default_title: String) -> void:
	var card := PanelContainer.new()
	card.name = "WallProjectCard_%s" % project_type
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 6, Color(0.96, 0.93, 0.87, 1.0)))
	_wall_cards_box.add_child(card)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 10)
	card.add_child(hb)

	var ico := TextureRect.new()
	ico.texture = _assets.get_texture(TOOLBAR_ICON_WALL_GATE_SW)
	ico.custom_minimum_size = Vector2(56.0, 56.0)
	ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ico.add_to_group("ui_decorative")
	hb.add_child(ico)

	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.alignment = BoxContainer.ALIGNMENT_CENTER
	vb.add_theme_constant_override("separation", 2)
	hb.add_child(vb)

	var tl := Label.new()
	tl.text = default_title
	tl.add_theme_font_override("font", _tb.bold_font())
	tl.add_theme_font_size_override("font_size", 14)
	tl.add_theme_color_override("font_color", Color("#2B2623"))
	vb.add_child(tl)

	var sub := Label.new()
	sub.text = "待查"
	sub.add_theme_font_size_override("font_size", 12)
	sub.add_theme_color_override("font_color", Color("#5C4938"))
	sub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tb.apply_numeric_font(sub)
	vb.add_child(sub)

	var btn_vb := VBoxContainer.new()
	btn_vb.alignment = BoxContainer.ALIGNMENT_CENTER
	btn_vb.custom_minimum_size = Vector2(204.0, 0.0)
	btn_vb.add_theme_constant_override("separation", 4)
	hb.add_child(btn_vb)

	var btn_start := Button.new()
	btn_start.name = "BtnStartWall_%s" % project_type
	btn_start.text = "捐資立項"
	btn_start.custom_minimum_size = Vector2(108.0, 32.0)
	btn_start.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_primary_button(btn_start, [8, 3])
	UIMotion.attach_button_feedback(btn_start)
	var cap_pt: String = project_type
	btn_start.pressed.connect(func() -> void: _on_wall_start_pressed(cap_pt))
	btn_vb.add_child(btn_start)

	var sup_hb := HBoxContainer.new()
	sup_hb.add_theme_constant_override("separation", 6)
	btn_vb.add_child(sup_hb)

	var btn_wh := Button.new()
	btn_wh.name = "BtnWallSupplyWh_%s" % project_type
	btn_wh.text = "商棧直供"
	btn_wh.custom_minimum_size = Vector2(96.0, 32.0)
	btn_wh.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(btn_wh, [6, 2], "full")
	UIMotion.attach_button_feedback(btn_wh)
	btn_wh.pressed.connect(func() -> void: _on_wall_supply_pressed(cap_pt, "warehouse"))
	sup_hb.add_child(btn_wh)

	var btn_fl := Button.new()
	btn_fl.name = "BtnWallSupplyFl_%s" % project_type
	btn_fl.text = "船隊直供"
	btn_fl.custom_minimum_size = Vector2(96.0, 32.0)
	btn_fl.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(btn_fl, [6, 2], "full")
	UIMotion.attach_button_feedback(btn_fl)
	btn_fl.pressed.connect(func() -> void: _on_wall_supply_pressed(cap_pt, "fleet"))
	sup_hb.add_child(btn_fl)

	var supply_hint_lbl := Label.new()
	supply_hint_lbl.name = "WallSupplyDisabledHint_%s" % project_type
	supply_hint_lbl.visible = false
	supply_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	supply_hint_lbl.custom_minimum_size = Vector2(198.0, 0.0)
	supply_hint_lbl.add_theme_font_size_override("font_size", 12)
	supply_hint_lbl.add_theme_color_override("font_color", Color("#5C4938"))
	btn_vb.add_child(supply_hint_lbl)

	_wall_card_nodes[project_type] = {
		"title": tl, "sub": sub,
		"btn_start": btn_start, "btn_wh": btn_wh, "btn_fl": btn_fl,
		"supply_hint_lbl": supply_hint_lbl,
	}


func _build_g17b_site_card() -> void:
	_site_card_panel = PanelContainer.new()
	_site_card_panel.name = "CityConstructionSiteCard"
	_site_card_panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_site_card_panel.position = Vector2(1172.0, 68.0)
	_site_card_panel.size = Vector2(368.0, 260.0)
	_site_card_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_site_card_panel.hide()
	_tb.style_framed_parchment_box(_site_card_panel, 14, 10)
	add_child(_site_card_panel)
	_tb.attach_parchment_surface(_site_card_panel, 2.0)
	_tb.attach_drop_shadow(_site_card_panel, Vector2(6.0, 8.0), 14, Color(0.06, 0.05, 0.04, 0.46), 5)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	_site_card_panel.add_child(vb)

	var hdr_hb := HBoxContainer.new()
	hdr_hb.add_theme_constant_override("separation", 8)
	vb.add_child(hdr_hb)

	var t_vb := VBoxContainer.new()
	t_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	t_vb.add_theme_constant_override("separation", 1)
	hdr_hb.add_child(t_vb)

	_site_title_lbl = Label.new()
	_site_title_lbl.name = "SiteCardTitle"
	_site_title_lbl.text = "營建工地"
	_site_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_site_title_lbl.add_theme_font_size_override("font_size", 15)
	_site_title_lbl.add_theme_color_override("font_color", Color("#2B2623"))
	t_vb.add_child(_site_title_lbl)

	_site_owner_lbl = Label.new()
	_site_owner_lbl.text = "本號產業"
	_site_owner_lbl.add_theme_font_size_override("font_size", 12)
	_site_owner_lbl.add_theme_color_override("font_color", Color("#5C4938"))
	t_vb.add_child(_site_owner_lbl)

	var btn_x: TextureButton = _make_bronze_close_button("BtnCloseSiteCard", close_site_card)
	hdr_hb.add_child(btn_x)

	var s_div := UIInkDivider.new()
	s_div.setup(_assets, 8, 1)
	vb.add_child(s_div)

	_site_status_lbl = Label.new()
	_site_status_lbl.text = "籌料備建中"
	_site_status_lbl.add_theme_font_size_override("font_size", 13)
	_site_status_lbl.add_theme_color_override("font_color", Color("#2B2623"))
	_tb.apply_numeric_font(_site_status_lbl)
	vb.add_child(_site_status_lbl)

	_site_mat_rows.clear()
	for i in range(3):
		var row_hb := HBoxContainer.new()
		row_hb.add_theme_constant_override("separation", 6)
		vb.add_child(row_hb)
		var ml := Label.new()
		ml.custom_minimum_size = Vector2(54.0, 0.0)
		ml.add_theme_font_size_override("font_size", 12)
		ml.add_theme_color_override("font_color", Color("#2B2623"))
		row_hb.add_child(ml)
		var pbar := UIPhysicalBar.new()
		pbar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pbar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		pbar.setup(_assets, _tb, UIPhysicalBar.MODE_PROGRESS, 0, "0（限 0）", "建材進度", 14, false, 0)
		row_hb.add_child(pbar)
		var ql := Label.new()
		ql.custom_minimum_size = Vector2(68.0, 0.0)
		ql.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		ql.add_theme_font_size_override("font_size", 12)
		ql.add_theme_color_override("font_color", Color("#5C4938"))
		_tb.apply_numeric_font(ql)
		row_hb.add_child(ql)
		_site_mat_rows.append({"row": row_hb, "name": ml, "bar": pbar, "qty": ql})

	var btn_hb := HBoxContainer.new()
	btn_hb.add_theme_constant_override("separation", 8)
	vb.add_child(btn_hb)

	_site_btn_supply_wh = Button.new()
	_site_btn_supply_wh.name = "BtnSiteSupplyWarehouse"
	_site_btn_supply_wh.text = "從本號商棧直供"
	_site_btn_supply_wh.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_site_btn_supply_wh.custom_minimum_size = Vector2(0.0, 34.0)
	_site_btn_supply_wh.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_primary_button(_site_btn_supply_wh, [8, 4])
	_site_btn_supply_wh.pressed.connect(func() -> void: _on_site_supply_pressed("warehouse"))
	UIMotion.attach_button_feedback(_site_btn_supply_wh)
	btn_hb.add_child(_site_btn_supply_wh)

	_site_btn_supply_fl = Button.new()
	_site_btn_supply_fl.name = "BtnSiteSupplyFleet"
	_site_btn_supply_fl.text = "從停港船隊直供"
	_site_btn_supply_fl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_site_btn_supply_fl.custom_minimum_size = Vector2(0.0, 34.0)
	_site_btn_supply_fl.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_site_btn_supply_fl, [8, 4], "full")
	_site_btn_supply_fl.pressed.connect(func() -> void: _on_site_supply_pressed("fleet"))
	UIMotion.attach_button_feedback(_site_btn_supply_fl)
	btn_hb.add_child(_site_btn_supply_fl)

	_site_supply_hint_lbl = Label.new()
	_site_supply_hint_lbl.name = "SiteSupplyDisabledHint"
	_site_supply_hint_lbl.visible = false
	_site_supply_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_site_supply_hint_lbl.add_theme_font_size_override("font_size", 12)
	_site_supply_hint_lbl.add_theme_color_override("font_color", Color("#5C4938"))
	vb.add_child(_site_supply_hint_lbl)

	_site_btn_procure = Button.new()
	_site_btn_procure.name = "BtnSiteProcureMaterials"
	_site_btn_procure.text = "指派船隊採購缺料"
	_site_btn_procure.visible = false
	_site_btn_procure.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_site_btn_procure.custom_minimum_size = Vector2(0.0, 34.0)
	_site_btn_procure.add_theme_font_size_override("font_size", 14)
	_site_btn_procure.tooltip_text = "查看系統擬定的缺料採購航程，並指派一艘我方船隊前往採辦運回本港"
	_tb.style_secondary_button(_site_btn_procure, [10, 4], "full")
	_site_btn_procure.pressed.connect(func() -> void: _toggle_site_procure_panel())
	UIMotion.attach_button_feedback(_site_btn_procure)
	vb.add_child(_site_btn_procure)

	_site_procure_panel = PanelContainer.new()
	_site_procure_panel.name = "SiteProcurePanel"
	_site_procure_panel.visible = false
	_site_procure_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var proc_empty_sb := StyleBoxEmpty.new()
	proc_empty_sb.content_margin_top = 4.0
	proc_empty_sb.content_margin_bottom = 2.0
	_site_procure_panel.add_theme_stylebox_override("panel", proc_empty_sb)
	vb.add_child(_site_procure_panel)

	var p_vb := VBoxContainer.new()
	p_vb.add_theme_constant_override("separation", 6)
	_site_procure_panel.add_child(p_vb)

	var proc_div := UIInkDivider.new()
	proc_div.setup(_assets, 8, 1)
	p_vb.add_child(proc_div)

	_site_procure_plan_lbl = Label.new()
	_site_procure_plan_lbl.name = "SiteProcurePlanLabel"
	_site_procure_plan_lbl.text = "採購計畫：查詢中……"
	_site_procure_plan_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_site_procure_plan_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_site_procure_plan_lbl.add_theme_font_size_override("font_size", 12)
	_site_procure_plan_lbl.add_theme_color_override("font_color", Color("#2B2623"))
	_tb.apply_numeric_font(_site_procure_plan_lbl)
	p_vb.add_child(_site_procure_plan_lbl)

	_site_procure_fleet_opt = OptionButton.new()
	_site_procure_fleet_opt.name = "OptSiteProcureFleet"
	_site_procure_fleet_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_site_procure_fleet_opt.custom_minimum_size = Vector2(0.0, 34.0)
	_site_procure_fleet_opt.add_theme_font_size_override("font_size", 14)
	_tb.apply_numeric_font(_site_procure_fleet_opt)
	p_vb.add_child(_site_procure_fleet_opt)

	var p_btn_hb := HBoxContainer.new()
	p_btn_hb.add_theme_constant_override("separation", 8)
	p_vb.add_child(p_btn_hb)

	_site_procure_close_btn = Button.new()
	_site_procure_close_btn.name = "BtnSiteProcureClose"
	_site_procure_close_btn.text = "收起"
	_site_procure_close_btn.custom_minimum_size = Vector2(72.0, 34.0)
	_site_procure_close_btn.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_site_procure_close_btn, [10, 4], "full")
	_site_procure_close_btn.pressed.connect(func() -> void: _set_site_procure_panel_open(false))
	UIMotion.attach_button_feedback(_site_procure_close_btn)
	p_btn_hb.add_child(_site_procure_close_btn)

	_site_procure_confirm_btn = Button.new()
	_site_procure_confirm_btn.name = "BtnSiteProcureConfirm"
	_site_procure_confirm_btn.text = "確認派出備料"
	_site_procure_confirm_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_site_procure_confirm_btn.custom_minimum_size = Vector2(0.0, 34.0)
	_site_procure_confirm_btn.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_primary_button(_site_procure_confirm_btn, [10, 4])
	_site_procure_confirm_btn.pressed.connect(func() -> void: _confirm_site_procure_dispatch())
	UIMotion.attach_button_feedback(_site_procure_confirm_btn)
	p_btn_hb.add_child(_site_procure_confirm_btn)

	_site_procure_fleet_opt.item_selected.connect(func(sel_i: int) -> void:
		var ok_sel: bool = sel_i >= 0 and (not _site_procure_fleet_opt.disabled) and (not _site_procure_fleet_opt.is_item_disabled(sel_i))
		var cached_ok: bool = bool(_site_procure_plan_cache.get("ok", false))
		_site_procure_confirm_btn.disabled = (not cached_ok) or (not ok_sel)
		UIMotion.sync_button_state(_site_procure_confirm_btn)
	)

	_site_feedback_lbl = Label.new()
	_site_feedback_lbl.text = ""
	_site_feedback_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_site_feedback_lbl.add_theme_font_size_override("font_size", 12)
	_site_feedback_lbl.add_theme_color_override("font_color", Color("#26593C"))
	vb.add_child(_site_feedback_lbl)


func _sync_build_tab_visibility() -> void:
	for i in range(_build_tab_buttons.size()):
		_style_tab_btn(_build_tab_buttons[i] as Button, i == _build_tab)
	for j in range(_build_tab_pages.size()):
		(_build_tab_pages[j] as Control).visible = (j == _build_tab)


func _refresh_build_toolbar() -> void:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	_last_build_catalog = _session.city_build_catalog_for_port(_city_id)
	_policy_badge_lbl.text = String(_last_build_catalog.get("policy_label_zh", "工坊：城內外皆可"))

	var req_prop_tier: int = 2
	var lacks_prop_tier: bool = false
	var st_info: Dictionary = _session.player_circle_standing_info(_city_id)
	if bool(st_info.get("enabled", false)) and _session.world() != null and _session.world().polity_governance() != null:
		var pg_cfg: Dictionary = _session.world().polity_governance().call("config") as Dictionary
		req_prop_tier = int(pg_cfg.get("min_tier_for_property", 2))
		lacks_prop_tier = int(st_info.get("tier", 0)) < req_prop_tier
	var tier_zh_lbl: String = "需二階商引" if req_prop_tier == 2 else ("需%d階商引" % req_prop_tier)
	var cur_pts_i: int = int(st_info.get("reputation_points", 0))
	var tier_thrs: Dictionary = st_info.get("tier_thresholds_points", {}) as Dictionary
	var req_pts_i: int = int(tier_thrs.get(str(req_prop_tier), 350))
	var tier_detail_zh: String = "需商引二階解鎖（目前 %d，需 %d）" % [cur_pts_i, req_pts_i] if req_prop_tier == 2 else ("需商引 %d 階解鎖（目前 %d，需 %d）" % [req_prop_tier, cur_pts_i, req_pts_i])

	var wh: Dictionary = _last_build_catalog.get("warehouse", {}) as Dictionary
	var has_wh: bool = bool(wh.get("already_exists", false))
	var wh_can_build: bool = bool(wh.get("can_build", false))
	var wh_reason_txt: String = _sanitize_ui_text(String(wh.get("reason", "")))
	if has_wh:
		_build_wh_sub_lbl.text = "已設棧，點擊定位"
		_build_wh_card_btn.tooltip_text = "本港已設立本號商棧，點擊將視角移至商棧"
		_build_wh_card_btn.modulate = Color(1.0, 1.0, 1.0, 1.0)
	elif wh_can_build:
		_build_wh_sub_lbl.text = "規費 %s" % String(wh.get("cash_cost_text", "—"))
		_build_wh_card_btn.tooltip_text = "選擇後點擊城內空地落位商棧"
		_build_wh_card_btn.modulate = Color(1.0, 1.0, 1.0, 1.0)
	else:
		_build_wh_sub_lbl.text = wh_reason_txt if not wh_reason_txt.is_empty() else "暫不可設棧"
		_build_wh_card_btn.tooltip_text = wh_reason_txt if not wh_reason_txt.is_empty() else "目前尚未滿足設立商棧條件"
		_build_wh_card_btn.modulate = Color(1.0, 1.0, 1.0, 0.65)

	var hs: Dictionary = _last_build_catalog.get("housing", {}) as Dictionary
	var st_tip: String = String(st_info.get("standing_formula_tooltip", ""))
	_build_house_sub_lbl.text = tier_detail_zh if lacks_prop_tier else ("規費 %s　%d 日" % [String(hs.get("cash_cost_text", "—")), int(hs.get("build_days", 10))])
	_build_house_card_btn.disabled = lacks_prop_tier
	var hs_base_tip: String = tier_detail_zh if lacks_prop_tier else (String(hs.get("reason", "")) if not bool(hs.get("can_build", false)) else "選擇後點擊城內空地規劃民居")
	_build_house_card_btn.tooltip_text = ("%s\n\n%s" % [hs_base_tip, st_tip]) if (lacks_prop_tier and not st_tip.is_empty()) else hs_base_tip
	if _build_house_tier_badge != null:
		_build_house_tier_badge.text = tier_zh_lbl
		_build_house_tier_badge.visible = lacks_prop_tier
	_build_house_card_btn.modulate = Color(1.0, 1.0, 1.0, 0.58 if lacks_prop_tier else (1.0 if bool(hs.get("can_build", false)) else 0.72))

	# M7-3 池化更新工坊卡片
	var ws_arr: Array = _last_build_catalog.get("workshops", []) as Array
	var new_keys: Array = []
	for w_v in ws_arr:
		new_keys.append(String((w_v as Dictionary).get("good_id", "")))
	if ws_arr.is_empty():
		_build_ws_empty_lbl.show()
		for k_old in _build_ws_cards.keys():
			((_build_ws_cards[k_old] as Dictionary)["btn"] as Button).hide()
	else:
		_build_ws_empty_lbl.hide()
		if new_keys != _build_ws_keys:
			for old_k in _build_ws_cards.keys().duplicate():
				var old_btn: Button = ((_build_ws_cards[old_k] as Dictionary)["btn"] as Button)
				if old_btn != null and is_instance_valid(old_btn):
					_build_ws_scroll_box.remove_child(old_btn)
					old_btn.queue_free()
			_build_ws_cards.clear()
			_build_ws_keys = new_keys.duplicate()
			for w_v2 in ws_arr:
				var wd: Dictionary = w_v2
				var gid: String = String(wd["good_id"])
				var raw_ws_key: String = String(wd.get("asset_key", TOOLBAR_ICON_CONSTRUCT_MED_SW))
				var ws_static_key: String = _resolve_v2_base_key(raw_ws_key, "workshop", "SW", _current_port_tier, _v2_manifest_buildings)
				var pair: Dictionary = _make_single_build_card(
					_build_ws_scroll_box,
					"BtnPickWorkshop_%s" % gid,
					ws_static_key,
					String(wd.get("name_zh", "工坊")),
					String(wd.get("cash_cost_text", "—"))
				)
				var b_ws: Button = pair["btn"] as Button
				b_ws.custom_minimum_size = Vector2(316.0, 114.0)
				var cap_gid: String = gid
				b_ws.pressed.connect(func() -> void: _on_build_card_clicked("workshop", cap_gid))
				_build_ws_cards[gid] = pair
		for w_v3 in ws_arr:
			var wd3: Dictionary = w_v3
			var gid3: String = String(wd3["good_id"])
			var rec: Dictionary = _build_ws_cards[gid3]
			var b3: Button = rec["btn"] as Button
			b3.show()
			var ind_tag: String = "輕工" if bool(wd3.get("is_light_industry", false)) else "重工"
			(rec["sub"] as Label).text = "%s　%s" % [ind_tag, String(wd3.get("cash_cost_text", "—"))]
			var prof_lbl: Label = rec.get("profit", null) as Label
			var lab_lbl: Label = rec.get("labor", null) as Label
			var ws_est_tip: String = ""
			if _session.has_method("estimate_workshop_build_profitability"):
				var est: Dictionary = _session.estimate_workshop_build_profitability(_city_id, gid3)
				if bool(est.get("ok", false)):
					if prof_lbl != null:
						var sum_txt: String = _sanitize_ui_text(String(est.get("summary_text", "")))
						prof_lbl.text = sum_txt
						prof_lbl.add_theme_color_override("font_color", Color("#2C6E49") if bool(est.get("is_profitable", false)) else Color("#A03328"))
						prof_lbl.visible = not sum_txt.is_empty()
					if lab_lbl != null:
						var lab_txt: String = _sanitize_ui_text(String(est.get("labor_text", "")))
						lab_lbl.text = lab_txt
						lab_lbl.add_theme_color_override("font_color", Color("#5C4938") if bool(est.get("has_enough_workers", true)) else Color("#A03328"))
						lab_lbl.visible = not lab_txt.is_empty()
					if not bool(est.get("has_enough_workers", true)):
						ws_est_tip = _sanitize_ui_text(String(est.get("labor_text", "")))
				else:
					if prof_lbl != null:
						prof_lbl.visible = false
					if lab_lbl != null:
						lab_lbl.visible = false
			else:
				if prof_lbl != null:
					prof_lbl.visible = false
				if lab_lbl != null:
					lab_lbl.visible = false
			var ws_tier_badge: Label = rec.get("tier_badge", null) as Label
			if ws_tier_badge != null:
				ws_tier_badge.text = tier_zh_lbl
				ws_tier_badge.visible = lacks_prop_tier
			if lacks_prop_tier:
				(rec["sub"] as Label).text = tier_detail_zh
			var ws_base_tip: String = tier_detail_zh if lacks_prop_tier else (_sanitize_ui_text(String(wd3.get("reason", ""))) if not bool(wd3.get("can_build", false)) else "選擇後點擊城內合法空地落位")
			if not ws_est_tip.is_empty():
				ws_base_tip = "%s\n%s" % [ws_base_tip, ws_est_tip] if not ws_base_tip.is_empty() else ws_est_tip
			b3.tooltip_text = ("%s\n\n%s" % [ws_base_tip, _sanitize_ui_text(st_tip)]) if (lacks_prop_tier and not st_tip.is_empty()) else ws_base_tip
			var sel_ok: bool = (_armed_kind == "workshop" and _armed_sub_id == gid3)
			b3.modulate = Color(1.06, 1.04, 0.92, 1.0) if sel_ok else Color(1.0, 1.0, 1.0, 0.58 if lacks_prop_tier else (1.0 if bool(wd3.get("can_build", false)) else 0.65))

	# 城防築城分頁
	_last_wall_data = _session.inspect_city_wall_projects(_city_id)
	_wall_stage_badge_lbl.text = String(_last_wall_data.get("wall_stage_label_zh", "無牆聚落"))
	for pr_v in (_last_wall_data.get("projects", []) as Array):
		var pr: Dictionary = pr_v
		var pt: String = String(pr.get("project_type", ""))
		if not _wall_card_nodes.has(pt):
			continue
		var wn: Dictionary = _wall_card_nodes[pt]
		(wn["title"] as Label).text = String(pr.get("display_name_zh", pt))
		var st_lbl: String = String(pr.get("status_label_zh", ""))
		var fee_txt: String = String(pr.get("cash_fee_text", "—"))
		var st_code: String = String(pr.get("status", ""))
		var sub_txt: String = "%s　規費 %s" % [st_lbl, fee_txt]
		if st_code == "GATHERING_MATERIALS":
			var m_parts: PackedStringArray = PackedStringArray()
			for m_v in (pr.get("materials", []) as Array):
				var md: Dictionary = m_v
				m_parts.append("%s %s" % [String(md["name_zh"]), _sanitize_ui_text(String(md["progress_text"]))])
			sub_txt = "%s　%s" % [st_lbl, "、".join(m_parts)]
		elif st_code == "BUILDING":
			sub_txt = "%s　剩餘 %d 日" % [st_lbl, int(pr.get("remaining_build_days", 0))]
		elif st_code == "LOCKED_PREREQ" and not String(pr.get("locked_reason", "")).is_empty():
			sub_txt = _sanitize_ui_text(String(pr["locked_reason"]))
		(wn["sub"] as Label).text = sub_txt
		var b_st: Button = wn["btn_start"] as Button
		b_st.disabled = not bool(pr.get("can_start", false))
		b_st.tooltip_text = String(pr.get("start_disabled_reason", "")) if b_st.disabled else String(pr.get("benefit_summary", "發起捐資立項"))
		UIMotion.sync_button_state(b_st)
		var b_wh: Button = wn["btn_wh"] as Button
		var wh_dis_r: String = String(pr.get("warehouse_disabled_reason", ""))
		b_wh.disabled = not bool(pr.get("can_supply_warehouse", false))
		b_wh.tooltip_text = wh_dis_r if b_wh.disabled else "自本號商棧免稅直供缺料"
		UIMotion.sync_button_state(b_wh)
		var b_fl: Button = wn["btn_fl"] as Button
		var fl_dis_r: String = String(pr.get("fleet_disabled_reason", ""))
		b_fl.disabled = not bool(pr.get("can_supply_fleet", false))
		b_fl.tooltip_text = fl_dis_r if b_fl.disabled else "自停港船隊免稅直供缺料"
		UIMotion.sync_button_state(b_fl)
		var w_hint_lbl: Label = wn.get("supply_hint_lbl", null) as Label
		if w_hint_lbl != null:
			var w_hint_txt: String = _compose_supply_disabled_hint(not b_wh.disabled, wh_dis_r, not b_fl.disabled, fl_dis_r)
			w_hint_lbl.text = w_hint_txt
			w_hint_lbl.visible = not w_hint_txt.is_empty()


func _on_warehouse_card_pressed() -> void:
	if _session == null or _city_id.is_empty():
		return
	var wh: Dictionary = _last_build_catalog.get("warehouse", {}) as Dictionary
	if bool(wh.get("already_exists", false)):
		for b_v in _last_snapshot.get("buildings", []):
			var b: Dictionary = b_v
			if String(b.get("kind", "")) == "warehouse" and String(b.get("owner_label_zh", "")) == "本號產業":
				_pan_center = _world_canvas.grid_to_world(float(int(b["gx"])) + 1.0, float(int(b["gy"])) + 1.0)
				_apply_camera_transform()
				return
		return
	if not bool(wh.get("can_build", false)):
		var wh_rsn: String = _sanitize_ui_text(String(wh.get("reason", "目前尚未滿足設立商棧條件")))
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		world_state_mutated.emit(wh_rsn)
		return
	select_build_item("warehouse", "")


func _on_wall_start_pressed(project_type: String) -> void:
	if _session == null or _city_id.is_empty():
		return
	var res: Dictionary = _session.start_city_wall_project(_city_id, project_type, false)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		refresh()
		world_state_mutated.emit(String(res.get("message", "已立項築城工程")))
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		world_state_mutated.emit(String(res.get("message", res.get("error", "立項築城失敗"))))


func _on_wall_supply_pressed(project_type: String, source: String) -> void:
	if _session == null or _city_id.is_empty():
		return
	var pid: String = ""
	for pr_v in (_last_wall_data.get("projects", []) as Array):
		var pr: Dictionary = pr_v
		if String(pr.get("project_type", "")) == project_type:
			pid = String(pr.get("project_id", ""))
			break
	if pid.is_empty():
		return
	var res: Dictionary = _session.supply_city_wall_project(_city_id, pid, source)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Cargo_Load")
		refresh()
		world_state_mutated.emit(String(res.get("message", "已直供築城建材")))
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		world_state_mutated.emit(String(res.get("message", res.get("error", "直供失敗"))))


static func _compose_supply_disabled_hint(can_wh: bool, wh_reason: String, can_fl: bool, fl_reason: String) -> String:
	if can_wh and can_fl:
		return ""
	var rw: String = wh_reason.strip_edges()
	var rf: String = fl_reason.strip_edges()
	if (not can_wh) and (not can_fl):
		if rw.is_empty():
			rw = "本港商棧無缺口建材"
		if rf.is_empty():
			rf = "目前無停港船隊可卸料"
		if rw == rf:
			return "提示：%s" % rw
		return "提示：商棧：%s　船隊：%s" % [rw, rf]
	if not can_wh:
		return "提示：商棧直供不可用（%s）" % (rw if not rw.is_empty() else "本港商棧無缺口建材")
	return "提示：船隊直供不可用（%s）" % (rf if not rf.is_empty() else "目前無停港船隊可卸料")


static func _format_procurement_plan_text(opts: Dictionary) -> String:
	var target_name: String = String(opts.get("target_city_name_zh", ""))
	var source_plan: Array = opts.get("source_plan", []) as Array
	if source_plan.is_empty():
		var need_sum: String = String(opts.get("needed_summary_text", ""))
		if not need_sum.is_empty():
			return "採購計畫：尚缺 %s（暫無合適特產採購港）" % need_sum
		return "採購計畫：目前無可用採購路線"
	var port_order: Array = []
	var port_items: Dictionary = {}
	for sp_v in source_plan:
		var sp: Dictionary = sp_v
		var cname: String = String(sp.get("city_name_zh", sp.get("city_id", "")))
		var gname: String = String(sp.get("good_name_zh", sp.get("good_id", "")))
		var qty: int = int(sp.get("qty_units", 0))
		if cname.is_empty() or gname.is_empty() or qty <= 0:
			continue
		if not port_items.has(cname):
			port_order.append(cname)
			port_items[cname] = PackedStringArray()
		(port_items[cname] as PackedStringArray).append("%s %d" % [gname, qty])
	if port_order.is_empty():
		return "採購計畫：目前無可用採購路線"
	var segments: PackedStringArray = PackedStringArray()
	for pn_v in port_order:
		var pn: String = String(pn_v)
		segments.append("%s（%s）" % [pn, "、".join(port_items[pn] as PackedStringArray)])
	var arrow_tail: String = (" 往 %s" % target_name) if not target_name.is_empty() else ""
	return "採購計畫：%s%s" % ["、".join(segments), arrow_tail]


func _calc_site_needed_units(mats: Array) -> Dictionary:
	var out: Dictionary = {}
	var qs: int = maxi(1, _session.qty_scale()) if _session != null else 1
	for m_v in mats:
		var m: Dictionary = m_v
		var gid: String = String(m.get("good_id", ""))
		var sq: int = int(m.get("shortfall_raw", maxi(0, int(m.get("required_raw", 0)) - int(m.get("delivered_raw", 0)))))
		if not gid.is_empty() and sq > 0:
			out[gid] = int((sq + qs - 1) / qs)
	return out


func _refresh_site_card() -> void:
	if _session == null or _city_id.is_empty() or _active_site_id.is_empty():
		close_site_card()
		return
	var info: Dictionary = _session.inspect_city_construction_site(_city_id, _active_site_id)
	if not bool(info.get("ok", false)):
		close_site_card()
		return
	_site_title_lbl.text = String(info.get("title_zh", "營建工地"))
	_site_owner_lbl.text = String(info.get("owner_label_zh", "地方坊肆"))
	var st_code: String = String(info.get("status", ""))
	var st_lbl: String = String(info.get("status_label_zh", "籌料備建中"))
	var rem_d: int = int(info.get("remaining_days", 0))
	var tot_d: int = int(info.get("total_days", 1))
	_site_status_lbl.text = "%s　剩餘 %d 日（共 %d 日）" % [st_lbl, rem_d, tot_d]
	var mats: Array = info.get("materials", []) as Array
	for i in range(_site_mat_rows.size()):
		var mr_ui: Dictionary = _site_mat_rows[i]
		var row_c: Control = mr_ui["row"] as Control
		if i < mats.size():
			var m: Dictionary = mats[i]
			row_c.show()
			(mr_ui["name"] as Label).text = String(m.get("name_zh", ""))
			var pbar: UIPhysicalBar = mr_ui["bar"] as UIPhysicalBar
			pbar.set_value(int(m.get("ratio_bp", 0)) / 100, "")
			(mr_ui["qty"] as Label).text = String(m.get("progress_text", "0（限 0）"))
		else:
			row_c.hide()
	var can_wh: bool = bool(info.get("can_supply_warehouse", false))
	var can_fl: bool = bool(info.get("can_supply_fleet", false))
	var wh_dis_r: String = String(info.get("warehouse_disabled_reason", ""))
	var fl_dis_r: String = String(info.get("fleet_disabled_reason", ""))
	_site_btn_supply_wh.disabled = not can_wh
	_site_btn_supply_wh.tooltip_text = wh_dis_r if not can_wh else "自本號商棧免稅直供缺料"
	UIMotion.sync_button_state(_site_btn_supply_wh)
	_site_btn_supply_fl.disabled = not can_fl
	_site_btn_supply_fl.tooltip_text = fl_dis_r if not can_fl else ("自 %s 免稅直供缺料" % String(info.get("supply_fleet_name_zh", "停港船隊")))
	UIMotion.sync_button_state(_site_btn_supply_fl)
	if _site_supply_hint_lbl != null:
		var hint_txt: String = _compose_supply_disabled_hint(can_wh, wh_dis_r, can_fl, fl_dis_r)
		if can_fl:
			var fl_hint: String = "停泊船隊「%s」載有本工地所需建材，可點擊「船艙直投」免稅供料" % String(info.get("supply_fleet_name_zh", "停港船隊"))
			hint_txt = fl_hint if hint_txt.is_empty() else (fl_hint + "　" + hint_txt)
		_site_supply_hint_lbl.text = hint_txt
		_site_supply_hint_lbl.visible = not hint_txt.is_empty()
	var needed_units: Dictionary = _calc_site_needed_units(mats) if st_code == "GATHERING_MATERIALS" else {}
	var can_procure: bool = (st_code == "GATHERING_MATERIALS") and bool(info.get("is_player_owned", false)) and (not bool(info.get("fog_masked", false))) and (not needed_units.is_empty())
	_site_procure_needed_units = needed_units if can_procure else {}
	if not can_procure:
		_site_procure_open = false
	if _site_btn_procure != null:
		_site_btn_procure.visible = can_procure
		_site_btn_procure.text = "收起備料指派" if _site_procure_open else "指派船隊採購缺料"
		UIMotion.sync_button_state(_site_btn_procure)
	if _site_procure_panel != null:
		_site_procure_panel.visible = can_procure and _site_procure_open
		if _site_procure_panel.visible:
			_refresh_site_procure_panel()
	if _site_card_panel != null:
		_site_card_panel.reset_size()


func _toggle_site_procure_panel() -> void:
	_set_site_procure_panel_open(not _site_procure_open)


func _set_site_procure_panel_open(open_state: bool) -> void:
	_site_procure_open = open_state
	if _site_btn_procure != null:
		_site_btn_procure.text = "收起備料指派" if open_state else "指派船隊採購缺料"
	if _site_procure_panel != null:
		_site_procure_panel.visible = open_state
		if open_state:
			_refresh_site_procure_panel()
	if _site_card_panel != null:
		_site_card_panel.reset_size()


func _refresh_site_procure_panel() -> void:
	if _site_procure_plan_lbl == null or _site_procure_fleet_opt == null or _site_procure_confirm_btn == null:
		return
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		_site_procure_plan_lbl.text = "採購計畫：港口尚未開放"
		_site_procure_confirm_btn.disabled = true
		UIMotion.sync_button_state(_site_procure_confirm_btn)
		return
	if not _session.has_method("list_procurement_dispatch_options"):
		_site_procure_plan_lbl.text = "採購計畫：目前版本尚未啟用船隊備料派班"
		ThemeBuilder.sync_option_button_items(_site_procure_fleet_opt, [], "", "暫無可用船隊")
		_site_procure_confirm_btn.disabled = true
		UIMotion.sync_button_state(_site_procure_confirm_btn)
		return
	if _site_procure_needed_units.is_empty():
		_site_procure_plan_lbl.text = "採購計畫：本工地已無缺料"
		ThemeBuilder.sync_option_button_items(_site_procure_fleet_opt, [], "", "無須派船")
		_site_procure_confirm_btn.disabled = true
		UIMotion.sync_button_state(_site_procure_confirm_btn)
		return
	var opts: Dictionary = _session.list_procurement_dispatch_options(_city_id, _site_procure_needed_units)
	_site_procure_plan_cache = opts
	_site_procure_plan_lbl.text = _format_procurement_plan_text(opts)
	var fleets: Array = opts.get("fleets", []) as Array
	var fl_entries: Array = []
	var has_assignable: bool = false
	for fl_v in fleets:
		var fl: Dictionary = fl_v
		var fid: String = String(fl.get("fleet_id", ""))
		var dname: String = String(fl.get("display_name", fid))
		var loc_txt: String = String(fl.get("location_text", "未知水域"))
		var has_rt: bool = bool(fl.get("has_active_route", false))
		var rt_name: String = String(fl.get("current_route_name", ""))
		var rt_lbl: String = rt_name if (has_rt and not rt_name.is_empty()) else "閒置"
		var can_a: bool = bool(fl.get("can_assign", false))
		var reason: String = String(fl.get("reason", ""))
		var entry_lbl: String = "%s（%s　%s）" % [dname, _sanitize_ui_text(loc_txt), _sanitize_ui_text(rt_lbl)]
		if not can_a and not reason.is_empty():
			entry_lbl += "　%s" % _sanitize_ui_text(reason)
		if can_a:
			has_assignable = true
		fl_entries.append({
			"meta": fid,
			"label": entry_lbl,
			"disabled": not can_a,
		})
	var prev_fid: String = ""
	if _site_procure_fleet_opt.selected >= 0 and not _site_procure_fleet_opt.disabled:
		prev_fid = String(_site_procure_fleet_opt.get_item_metadata(_site_procure_fleet_opt.selected))
	ThemeBuilder.sync_option_button_items(_site_procure_fleet_opt, fl_entries, prev_fid, "暫無可用船隊")
	if not _site_procure_fleet_opt.disabled and _site_procure_fleet_opt.item_count > 0:
		if _site_procure_fleet_opt.selected < 0 or _site_procure_fleet_opt.is_item_disabled(_site_procure_fleet_opt.selected):
			for fi in range(_site_procure_fleet_opt.item_count):
				if not _site_procure_fleet_opt.is_item_disabled(fi):
					_site_procure_fleet_opt.select(fi)
					break
	var ok_opts: bool = bool(opts.get("ok", false))
	var sel_valid: bool = _site_procure_fleet_opt.selected >= 0 and (not _site_procure_fleet_opt.disabled) and (not _site_procure_fleet_opt.is_item_disabled(_site_procure_fleet_opt.selected))
	_site_procure_confirm_btn.disabled = (not ok_opts) or (not has_assignable) or (not sel_valid)
	if _site_procure_confirm_btn.disabled:
		var blk_r: String = String(opts.get("block_reason", opts.get("error", opts.get("message", "")))).strip_edges()
		if blk_r.is_empty():
			blk_r = "目前無可指派之船隊" if not has_assignable else "請先選擇一艘可用船隊"
		_site_procure_confirm_btn.tooltip_text = blk_r
		if _site_feedback_lbl != null:
			_site_feedback_lbl.add_theme_color_override("font_color", Color("#8E261E"))
			_site_feedback_lbl.text = blk_r
	else:
		_site_procure_confirm_btn.tooltip_text = "指派所選船隊前往來源港採購缺料"
		var wh_note: String = String(opts.get("warehouse_note", "")).strip_edges()
		if not wh_note.is_empty() and _site_feedback_lbl != null:
			_site_feedback_lbl.add_theme_color_override("font_color", Color("#7A5A28"))
			_site_feedback_lbl.text = wh_note
	UIMotion.sync_button_state(_site_procure_confirm_btn)


func _confirm_site_procure_dispatch() -> Dictionary:
	if _session == null or not _session.is_ready() or _city_id.is_empty() or _active_site_id.is_empty():
		return {"ok": false, "error": "港口尚未開放"}
	if not _session.has_method("assign_fleet_procurement_route"):
		return {"ok": false, "error": "目前尚未啟用船隊備料派班"}
	var fid: String = ""
	if _site_procure_fleet_opt != null and _site_procure_fleet_opt.selected >= 0 and not _site_procure_fleet_opt.disabled:
		fid = String(_site_procure_fleet_opt.get_item_metadata(_site_procure_fleet_opt.selected))
	if fid.is_empty():
		_site_feedback_lbl.add_theme_color_override("font_color", Color("#8E261E"))
		_site_feedback_lbl.text = "請先選擇一艘可用船隊"
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		return {"ok": false, "error": "未選擇船隊"}
	var res: Dictionary = _session.assign_fleet_procurement_route(fid, _city_id, _site_procure_needed_units, "營建備料")
	var msg: String = String(res.get("message", res.get("error", "")))
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		_site_procure_open = false
		_site_feedback_lbl.add_theme_color_override("font_color", Color("#26593C"))
		_site_feedback_lbl.text = msg if not msg.is_empty() else "已派出船隊採購缺料"
		refresh()
		world_state_mutated.emit(_site_feedback_lbl.text)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		_site_feedback_lbl.add_theme_color_override("font_color", Color("#8E261E"))
		_site_feedback_lbl.text = msg if not msg.is_empty() else "指派備料失敗"
		world_state_mutated.emit(_site_feedback_lbl.text)
	return res


func _on_site_supply_pressed(source: String) -> void:
	if _session == null or _city_id.is_empty() or _active_site_id.is_empty():
		return
	var res: Dictionary = _session.supply_city_construction_site(_city_id, _active_site_id, source)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Cargo_Load")
		_site_feedback_lbl.add_theme_color_override("font_color", Color("#26593C"))
		_site_feedback_lbl.text = String(res.get("message", "已免稅直供建材"))
		refresh()
		world_state_mutated.emit(_site_feedback_lbl.text)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		_site_feedback_lbl.add_theme_color_override("font_color", Color("#8E261E"))
		_site_feedback_lbl.text = String(res.get("message", res.get("error", "直供失敗")))


func _position_ghost_tooltip(cursor_local: Vector2) -> void:
	if _ghost_tooltip_card == null or _last_preview_plan.is_empty():
		return
	var ok_p: bool = bool(_last_preview_plan.get("ok", false))
	var bname: String = String(_last_preview_plan.get("building_name_zh", "建築"))
	var zlbl: String = String(_last_preview_plan.get("zone_label_zh", "內城"))
	var sc: int = int(_last_preview_plan.get("location_score", 40))
	var facing_zh: String = "朝東南" if String(_last_preview_plan.get("facing", _armed_facing)).to_upper() == "SE" else "朝西南"
	_ghost_tip_title.text = "%s　%s %d 分（%s）" % [bname, zlbl, sc, facing_zh]
	if ok_p:
		var rcnt: int = int(_last_preview_plan.get("auto_road_count", 0))
		_ghost_tip_line1.text = "規費 %s　道路免費延伸（%d 格）" % [String(_last_preview_plan.get("cash_cost_text", "0.00 兩")), rcnt]
		_ghost_tip_line1.add_theme_color_override("font_color", Color("#5C4938"))
		var m_parts: PackedStringArray = PackedStringArray()
		for mr_v in (_last_preview_plan.get("material_rows", []) as Array):
			var mr: Dictionary = mr_v
			m_parts.append("%s（%s）" % [String(mr["name_zh"]), String(mr["qty_text"])])
		if m_parts.is_empty():
			_ghost_tip_line2.text = "點擊落位即刻完工啟用"
		else:
			_ghost_tip_line2.text = "所需：%s" % "、".join(m_parts)
		_ghost_tip_line2.add_theme_color_override("font_color", Color("#26593C"))
		_ghost_tip_line2.show()
	else:
		_ghost_tip_line1.text = _build_blocked_reason_zh(_last_preview_plan)
		_ghost_tip_line1.add_theme_color_override("font_color", Color("#8E261E"))
		_ghost_tip_line2.hide()
	var card_sz: Vector2 = _ghost_tooltip_card.get_combined_minimum_size()
	var vw: float = size.x if size.x > 100.0 else 1560.0
	var vh: float = size.y if size.y > 100.0 else 1016.0
	var max_y: float = vh - (256.0 if _build_mode else 16.0) - card_sz.y
	var px: float = clampf(cursor_local.x + 18.0, 16.0, maxf(16.0, vw - card_sz.x - 16.0))
	var py: float = clampf(cursor_local.y + 18.0, 16.0, maxf(16.0, max_y))
	_ghost_tooltip_card.position = Vector2(px, py)
	_ghost_tooltip_card.show()


# ================================================================ G17B 公開 API

func _compute_valid_placements_cache_key() -> String:
	var b_cnt: int = (_last_snapshot.get("buildings", []) as Array).size() if not _last_snapshot.is_empty() else 0
	var r_cnt: int = (_last_snapshot.get("road_cells", []) as Array).size() if not _last_snapshot.is_empty() else 0
	var w_st: int = int(_last_snapshot.get("wall_stage", 0)) if not _last_snapshot.is_empty() else 0
	return "%s|%s|%s|%s|%d|%d|%d" % [_city_id, _armed_kind, _armed_sub_id, _armed_facing.to_lower(), b_cnt, r_cnt, w_st]


func _refresh_valid_placements_overlay(force: bool = false) -> void:
	if _world_canvas == null:
		return
	if (not _build_mode) or _armed_kind.is_empty() or _session == null or _city_id.is_empty() or (not _session.has_method("list_valid_build_placements")):
		_valid_placements_cache = []
		_valid_placements_cache_key = ""
		_world_canvas.set_valid_placements([])
		if _ghost_overlay != null:
			_ghost_overlay.queue_redraw()
		return
	var next_key: String = _compute_valid_placements_cache_key()
	if (not force) and next_key == _valid_placements_cache_key:
		if _ghost_overlay != null:
			_ghost_overlay.queue_redraw()
		return
	var valid_list: Array = _session.list_valid_build_placements(_city_id, _armed_kind, _armed_sub_id, _armed_facing.to_lower())
	_valid_placements_cache = valid_list
	_valid_placements_cache_key = next_key
	_world_canvas.set_valid_placements(valid_list)
	if _ghost_overlay != null:
		_ghost_overlay.queue_redraw()
	if _ownership_overlay != null:
		var seal_ch: String = _resolve_player_seal_char()
		_ownership_overlay.set_state(
			_last_snapshot.get("buildings", []) as Array,
			String(_hovered_building.get("building_id", "")),
			_ownership_view_enabled,
			seal_ch
		)


func set_build_mode(enabled: bool) -> void:
	_build_mode = enabled
	set_grid_overlay_visible(enabled)
	if _build_toggle_btn != null:
		if enabled:
			_build_toggle_btn.text = "營建中"
			_tb.style_primary_button(_build_toggle_btn, [10, 4], "full")
		else:
			_build_toggle_btn.text = "營建"
			_tb.style_secondary_button(_build_toggle_btn, [10, 4], "full")
			_build_toggle_btn.add_theme_color_override("font_color", Color(0.97, 0.94, 0.87))
	if _quay_panel != null:
		_quay_panel.visible = not enabled
	if enabled:
		_hover_card.hide()
		_sync_rotate_button_label()
		_refresh_build_toolbar()
		_refresh_valid_placements_overlay()
		_layout_floating_panels(size.x if size.x > 100.0 else 1560.0, size.y if size.y > 100.0 else 1016.0)
		if _build_toolbar_panel != null:
			UIMotion.open_drawer(_build_toolbar_panel, false)
	else:
		clear_build_selection()
		if _build_toolbar_panel != null:
			_build_toolbar_panel.remove_meta(UIMotion.META_BASE_POS)
			UIMotion.close_drawer(_build_toolbar_panel, false)
	build_mode_changed.emit(enabled)


func get_build_toolbar_clearance_px() -> float:
	if not _build_mode or _build_toolbar_panel == null:
		return 0.0
	var bar_h: float = _build_toolbar_panel.size.y
	if bar_h <= 1.0:
		bar_h = _build_toolbar_panel.custom_minimum_size.y
	if bar_h <= 1.0:
		bar_h = 224.0
	return bar_h + 24.0


func _sync_rotate_button_label() -> void:
	if _btn_rotate_build != null:
		_btn_rotate_build.text = "轉向：朝東南" if _armed_facing == "SE" else "轉向：朝西南"


func get_build_facing() -> String:
	return _armed_facing


func set_build_facing(facing: String) -> void:
	_armed_facing = "SE" if facing.strip_edges().to_upper() == "SE" else "SW"
	_sync_rotate_button_label()
	if _build_mode and not _armed_kind.is_empty():
		_refresh_valid_placements_overlay()
		if _last_hover_cell.x >= 0 and _last_hover_cell.y >= 0:
			preview_grid_cell(_last_hover_cell.x, _last_hover_cell.y)


func rotate_build_facing() -> String:
	var nxt: String = "SE" if _armed_facing == "SW" else "SW"
	set_build_facing(nxt)
	return _armed_facing


func toggle_build_mode() -> bool:
	set_build_mode(not _build_mode)
	return _build_mode


func is_build_mode() -> bool:
	return _build_mode


func set_build_tab(tab_idx: int) -> void:
	var next_tab: int = clampi(tab_idx, 0, 3)
	var changed: bool = (next_tab != _build_tab)
	_build_tab = next_tab
	if changed and not _armed_kind.is_empty():
		clear_build_selection()
	_sync_build_tab_visibility()
	if _build_mode:
		_refresh_build_toolbar()


func get_build_tab() -> int:
	return _build_tab


func _on_build_card_clicked(kind: String, sub_id: String = "") -> void:
	if (kind == "housing" or kind == "workshop") and _session != null and not _city_id.is_empty():
		var st_info: Dictionary = _session.player_circle_standing_info(_city_id)
		if bool(st_info.get("enabled", false)) and _session.world() != null and _session.world().polity_governance() != null:
			var pg_cfg: Dictionary = _session.world().polity_governance().call("config") as Dictionary
			var req_t: int = int(pg_cfg.get("min_tier_for_property", 2))
			var cur_t: int = int(st_info.get("tier", 0))
			if cur_t < req_t:
				var cur_p: int = int(st_info.get("reputation_points", 0))
				var req_p: int = int((st_info.get("tier_thresholds_points", {}) as Dictionary).get(str(req_t), 350))
				AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
				world_state_mutated.emit("需商引二階解鎖（目前 %d，需 %d），可透過跨港成交、完成急單與自動航線結算累積" % [cur_p, req_p])
				return
	select_build_item(kind, sub_id)


func select_build_item(kind: String, sub_id: String = "") -> void:
	_armed_kind = kind
	_armed_sub_id = sub_id
	_last_hover_cell = Vector2i(-999, -999)
	if _build_mode:
		_refresh_build_toolbar()
		_refresh_valid_placements_overlay()


func clear_build_selection() -> void:
	_armed_kind = ""
	_armed_sub_id = ""
	_last_hover_cell = Vector2i(-999, -999)
	_last_preview_plan = {}
	_valid_placements_cache = []
	_valid_placements_cache_key = ""
	if _world_canvas != null:
		_world_canvas.set_valid_placements([])
	clear_preview_placement()
	if _ghost_tooltip_card != null:
		_ghost_tooltip_card.hide()


func enter_build_mode_with_selection(kind: String, sub_id: String = "") -> void:
	set_build_mode(true)
	if kind == "warehouse":
		set_build_tab(0)
	elif kind == "housing":
		set_build_tab(1)
	elif kind == "workshop":
		set_build_tab(2)
	_on_build_card_clicked(kind, sub_id)


func handle_escape() -> bool:
	if not _armed_kind.is_empty():
		clear_build_selection()
		return true
	if _site_card_panel != null and _site_card_panel.visible:
		close_site_card()
		return true
	if _acq_card_panel != null and _acq_card_panel.visible:
		close_acquisition_card()
		return true
	if _npc_fleet_card != null and _npc_fleet_card.visible:
		close_npc_fleet_card()
		return true
	if _build_mode:
		set_build_mode(false)
		return true
	return false


func preview_grid_cell(gx: int, gy: int) -> Dictionary:
	if _session == null or _city_id.is_empty() or _armed_kind.is_empty():
		return {}
	_last_hover_cell = Vector2i(gx, gy)
	var gid: String = _armed_sub_id if _armed_kind == "workshop" else ""
	var plan: Dictionary = _session.plan_city_building_placement(_city_id, _armed_kind, _armed_sub_id, gx, gy, 2, 2, gid, "", _armed_facing)
	_last_preview_plan = plan
	preview_placement(plan)
	return plan


func confirm_build_placement_at_grid(gx: int, gy: int) -> Dictionary:
	if _session == null or _city_id.is_empty() or _armed_kind.is_empty():
		return {"ok": false, "error": "no_selection"}
	var res: Dictionary = _session.place_city_building_at(_city_id, _armed_kind, _armed_sub_id, gx, gy, _armed_facing)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		var keep_kind: String = _armed_kind
		if keep_kind == "warehouse":
			clear_build_selection()
		else:
			_last_hover_cell = Vector2i(-999, -999)
		refresh()
		if not _armed_kind.is_empty():
			_refresh_valid_placements_overlay()
		world_state_mutated.emit(String(res.get("message", "已定點落位營建")))
	else:
		var fail_msg: String = String(res.get("message", res.get("error", "此處不可營建")))
		if _ghost_tip_line1 != null:
			_ghost_tip_line1.text = fail_msg
			_ghost_tip_line1.add_theme_color_override("font_color", Color("#9E2F26"))
		if _ghost_tooltip_card != null and _last_hover_cell.x > -900:
			_ghost_tooltip_card.visible = true
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		world_state_mutated.emit(fail_msg)
	return res


func open_site_card(site_id: String) -> Dictionary:
	if _session == null or _city_id.is_empty() or site_id.is_empty():
		return {"ok": false}
	var info: Dictionary = _session.inspect_city_construction_site(_city_id, site_id)
	if not bool(info.get("ok", false)):
		return info
	close_acquisition_card()
	_active_site_id = site_id
	_site_procure_open = false
	if _site_procure_panel != null:
		_site_procure_panel.visible = false
	if _site_feedback_lbl != null:
		_site_feedback_lbl.text = ""
	_refresh_site_card()
	if _site_card_panel != null:
		_site_card_panel.remove_meta(UIMotion.META_BASE_POS)
		UIMotion.open_drawer(_site_card_panel, true)
	return info


func close_site_card() -> void:
	_active_site_id = ""
	_site_procure_open = false
	if _site_procure_panel != null:
		_site_procure_panel.visible = false
	if _site_card_panel != null:
		_site_card_panel.remove_meta(UIMotion.META_BASE_POS)
		UIMotion.close_drawer(_site_card_panel, true)


func _build_g27b_acquisition_card() -> void:
	_acq_card_panel = PanelContainer.new()
	_acq_card_panel.name = "CityPropertyAcquisitionCard"
	_acq_card_panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_acq_card_panel.position = Vector2(1108.0, 68.0)
	_acq_card_panel.size = Vector2(432.0, 316.0)
	_acq_card_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_acq_card_panel.hide()
	_tb.style_framed_parchment_box(_acq_card_panel, 16, 12)
	add_child(_acq_card_panel)
	_tb.attach_parchment_surface(_acq_card_panel, 2.0)
	_tb.attach_drop_shadow(_acq_card_panel, Vector2(6.0, 8.0), 14, Color(0.06, 0.05, 0.04, 0.46), 5)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)
	_acq_card_panel.add_child(vb)

	var hdr_hb := HBoxContainer.new()
	hdr_hb.add_theme_constant_override("separation", 8)
	vb.add_child(hdr_hb)

	var t_vb := VBoxContainer.new()
	t_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	t_vb.add_theme_constant_override("separation", 2)
	hdr_hb.add_child(t_vb)

	_acq_title_lbl = Label.new()
	_acq_title_lbl.name = "AcqCardTitle"
	_acq_title_lbl.text = "產業估價"
	_acq_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_acq_title_lbl.add_theme_font_size_override("font_size", 16)
	_acq_title_lbl.add_theme_color_override("font_color", Color("#2B2623"))
	t_vb.add_child(_acq_title_lbl)

	_acq_owner_lbl = Label.new()
	_acq_owner_lbl.name = "AcqCardOwner"
	_acq_owner_lbl.text = "民間坊廂產籍"
	_acq_owner_lbl.add_theme_font_size_override("font_size", 12)
	_acq_owner_lbl.add_theme_color_override("font_color", Color("#5C4938"))
	t_vb.add_child(_acq_owner_lbl)

	_acq_basis_pill = PanelContainer.new()
	_acq_basis_pill.name = "AcqCardBasisPill"
	_acq_basis_pill.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var basis_empty_sb := StyleBoxEmpty.new()
	basis_empty_sb.content_margin_left = 4.0
	basis_empty_sb.content_margin_right = 4.0
	_acq_basis_pill.add_theme_stylebox_override("panel", basis_empty_sb)
	hdr_hb.add_child(_acq_basis_pill)

	_acq_basis_badge = Label.new()
	_acq_basis_badge.text = "地價抄底"
	_acq_basis_badge.add_theme_font_override("font", _tb.bold_font())
	_acq_basis_badge.add_theme_font_size_override("font_size", 12)
	_acq_basis_badge.add_theme_color_override("font_color", Color("#8E261E"))
	_acq_basis_pill.add_child(_acq_basis_badge)

	var btn_x: TextureButton = _make_bronze_close_button("BtnCloseAcqCard", close_acquisition_card)
	hdr_hb.add_child(btn_x)

	var div1 := UIInkDivider.new()
	div1.setup(_assets, 8, 1)
	vb.add_child(div1)

	_acq_meta_lbl = Label.new()
	_acq_meta_lbl.name = "AcqCardMeta"
	_acq_meta_lbl.text = "外城坊廂 1.25 倍　核定床位 40 床"
	_acq_meta_lbl.add_theme_font_size_override("font_size", 13)
	_acq_meta_lbl.add_theme_color_override("font_color", Color("#2B2623"))
	_tb.apply_numeric_font(_acq_meta_lbl)
	vb.add_child(_acq_meta_lbl)

	# 雙軌估值並排對照（素宣直墨分層，禁套灰底凹陷盒）
	var dual_hb := HBoxContainer.new()
	dual_hb.add_theme_constant_override("separation", 14)
	vb.add_child(dual_hb)

	_acq_nav_box = PanelContainer.new()
	_acq_nav_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var nav_empty_sb := StyleBoxEmpty.new()
	nav_empty_sb.content_margin_top = 4.0
	nav_empty_sb.content_margin_bottom = 4.0
	_acq_nav_box.add_theme_stylebox_override("panel", nav_empty_sb)
	dual_hb.add_child(_acq_nav_box)
	var nav_vb := VBoxContainer.new()
	nav_vb.add_theme_constant_override("separation", 3)
	_acq_nav_box.add_child(nav_vb)
	var nav_cap := Label.new()
	nav_cap.text = "重置地價底線"
	nav_cap.add_theme_font_size_override("font_size", 12)
	nav_cap.add_theme_color_override("font_color", Color("#5C4938"))
	nav_vb.add_child(nav_cap)
	_acq_nav_val_lbl = Label.new()
	_acq_nav_val_lbl.name = "AcqCardNavVal"
	_acq_nav_val_lbl.text = "0.00 兩"
	_acq_nav_val_lbl.add_theme_font_override("font", _tb.bold_font())
	_acq_nav_val_lbl.add_theme_font_size_override("font_size", 15)
	_acq_nav_val_lbl.add_theme_color_override("font_color", Color("#2B2623"))
	_tb.apply_bold_numeric_font(_acq_nav_val_lbl)
	nav_vb.add_child(_acq_nav_val_lbl)

	_acq_earn_box = PanelContainer.new()
	_acq_earn_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var earn_empty_sb := StyleBoxEmpty.new()
	earn_empty_sb.content_margin_top = 4.0
	earn_empty_sb.content_margin_bottom = 4.0
	_acq_earn_box.add_theme_stylebox_override("panel", earn_empty_sb)
	dual_hb.add_child(_acq_earn_box)
	var earn_vb := VBoxContainer.new()
	earn_vb.add_theme_constant_override("separation", 3)
	_acq_earn_box.add_child(earn_vb)
	_acq_earn_cap_lbl = Label.new()
	_acq_earn_cap_lbl.text = "近30日年化營業利益（1 年）"
	_acq_earn_cap_lbl.add_theme_font_size_override("font_size", 12)
	_acq_earn_cap_lbl.add_theme_color_override("font_color", Color("#5C4938"))
	_acq_earn_cap_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	earn_vb.add_child(_acq_earn_cap_lbl)
	_acq_earn_val_lbl = Label.new()
	_acq_earn_val_lbl.name = "AcqCardEarnVal"
	_acq_earn_val_lbl.text = "0.00 兩"
	_acq_earn_val_lbl.add_theme_font_override("font", _tb.bold_font())
	_acq_earn_val_lbl.add_theme_font_size_override("font_size", 15)
	_acq_earn_val_lbl.add_theme_color_override("font_color", Color("#2B2623"))
	_tb.apply_bold_numeric_font(_acq_earn_val_lbl)
	earn_vb.add_child(_acq_earn_val_lbl)

	_acq_distressed_lbl = Label.new()
	_acq_distressed_lbl.name = "AcqCardDistressedHint"
	_acq_distressed_lbl.text = "不良資產　觸發地價抄底"
	_acq_distressed_lbl.add_theme_font_override("font", _tb.bold_font())
	_acq_distressed_lbl.add_theme_font_size_override("font_size", 12)
	_acq_distressed_lbl.add_theme_color_override("font_color", Color("#8E261E"))
	_acq_distressed_lbl.hide()
	vb.add_child(_acq_distressed_lbl)

	var div_tot := UIInkDivider.new()
	div_tot.setup(_assets, 8, 1)
	vb.add_child(div_tot)

	var tot_panel := PanelContainer.new()
	var tot_empty_sb := StyleBoxEmpty.new()
	tot_empty_sb.content_margin_top = 4.0
	tot_empty_sb.content_margin_bottom = 4.0
	tot_panel.add_theme_stylebox_override("panel", tot_empty_sb)
	vb.add_child(tot_panel)
	var tot_hb := HBoxContainer.new()
	tot_hb.add_theme_constant_override("separation", 8)
	tot_panel.add_child(tot_hb)
	_acq_premium_lbl = Label.new()
	_acq_premium_lbl.name = "AcqCardPremium"
	_acq_premium_lbl.text = "公允價（1.00 倍）"
	_acq_premium_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acq_premium_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_acq_premium_lbl.add_theme_font_size_override("font_size", 12)
	_acq_premium_lbl.add_theme_color_override("font_color", Color("#5C4938"))
	tot_hb.add_child(_acq_premium_lbl)
	var tot_cap := Label.new()
	tot_cap.text = "收購交割總價"
	tot_cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	tot_cap.add_theme_font_size_override("font_size", 12)
	tot_cap.add_theme_color_override("font_color", Color("#2B2623"))
	tot_hb.add_child(tot_cap)
	_acq_total_lbl = Label.new()
	_acq_total_lbl.name = "AcqCardTotalPrice"
	_acq_total_lbl.text = "0.00 兩"
	_acq_total_lbl.add_theme_font_override("font", _tb.bold_font())
	_acq_total_lbl.add_theme_font_size_override("font_size", 15)
	_acq_total_lbl.add_theme_color_override("font_color", Color("#8E261E"))
	_tb.apply_bold_numeric_font(_acq_total_lbl)
	tot_hb.add_child(_acq_total_lbl)

	var btn_hb := HBoxContainer.new()
	btn_hb.add_theme_constant_override("separation", 8)
	vb.add_child(btn_hb)

	_acq_btn_buy = Button.new()
	_acq_btn_buy.name = "BtnAcqExecuteBuy"
	_acq_btn_buy.text = "收購產權"
	_acq_btn_buy.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acq_btn_buy.custom_minimum_size = Vector2(0.0, 34.0)
	_acq_btn_buy.add_theme_font_size_override("font_size", 13)
	_tb.style_compact_primary_button(_acq_btn_buy, [10, 4])
	_acq_btn_buy.pressed.connect(_on_acq_buy_pressed)
	UIMotion.attach_button_feedback(_acq_btn_buy)
	btn_hb.add_child(_acq_btn_buy)

	_acq_btn_city_info = Button.new()
	_acq_btn_city_info.name = "BtnAcqOpenCityInfo"
	_acq_btn_city_info.text = "查看城情民生"
	_acq_btn_city_info.custom_minimum_size = Vector2(126.0, 34.0)
	_acq_btn_city_info.add_theme_font_size_override("font_size", 12)
	_tb.style_secondary_button(_acq_btn_city_info, [10, 4], "full")
	_acq_btn_city_info.pressed.connect(func() -> void:
		close_acquisition_card()
		_emit_modal_route("bldg_city_info", "city_info")
	)
	UIMotion.attach_button_feedback(_acq_btn_city_info)
	btn_hb.add_child(_acq_btn_city_info)

	_acq_btn_broker = Button.new()
	_acq_btn_broker.name = "BtnAcqOpenBrokerGuild"
	_acq_btn_broker.text = "前往牙行洽購產權"
	_acq_btn_broker.tooltip_text = "前往本港牙行商會洽購此處產權並查閱估值明細"
	_acq_btn_broker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_acq_btn_broker.custom_minimum_size = Vector2(0.0, 34.0)
	_acq_btn_broker.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_acq_btn_broker, [10, 4], "full")
	_acq_btn_broker.pressed.connect(func() -> void:
		var pid: String = _city_id
		var tk: String = _active_acq_kind
		var tid: String = _active_acq_target_id
		close_acquisition_card()
		open_broker_acquisition_requested.emit(pid, tk, tid)
	)
	UIMotion.attach_button_feedback(_acq_btn_broker)
	vb.add_child(_acq_btn_broker)

	_acq_feedback_lbl = Label.new()
	_acq_feedback_lbl.name = "AcqCardFeedback"
	_acq_feedback_lbl.text = ""
	_acq_feedback_lbl.add_theme_font_size_override("font_size", 12)
	_acq_feedback_lbl.add_theme_color_override("font_color", Color("#5C4938"))
	_acq_feedback_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vb.add_child(_acq_feedback_lbl)


func _refresh_acquisition_card() -> void:
	if _session == null or _city_id.is_empty() or _active_acq_target_id.is_empty():
		close_acquisition_card()
		return
	var info: Dictionary = _session.inspect_property_acquisition(_city_id, _active_acq_kind, _active_acq_target_id)
	if not bool(info.get("ok", false)):
		close_acquisition_card()
		return
	_acq_last_quote = info
	_acq_title_lbl.text = String(info.get("title_zh", "產業估價"))
	_acq_owner_lbl.text = "原業主　%s" % String(info.get("owner_label_zh", "民間坊廂產籍"))
	_acq_meta_lbl.text = "%s　%s" % [String(info.get("zone_label_zh", "")), String(info.get("status_label_zh", ""))]
	var is_dist: bool = bool(info.get("is_distressed", false))
	_acq_basis_badge.text = String(info.get("valuation_badge_zh", "地價抄底"))
	_acq_basis_badge.add_theme_color_override("font_color", Color("#8E261E") if is_dist else Color("#26593C"))
	_acq_nav_val_lbl.add_theme_color_override("font_color", Color("#8E261E") if is_dist else Color("#5C4938"))
	_acq_earn_val_lbl.add_theme_color_override("font_color", Color("#5C4938") if is_dist else Color("#26593C"))
	_acq_nav_val_lbl.text = String(info.get("nav_value_text", "0.00 兩"))
	_acq_earn_cap_lbl.text = _sanitize_ui_text(String(info.get("earnings_label_zh", "近30日年化營業利益（1 年）"))).replace("（1.0 年）", "（1 年）")
	_acq_earn_val_lbl.text = String(info.get("earnings_value_text", "0.00 兩"))
	var earn_raw: int = int(info.get("earnings_value_raw", 0))
	_acq_distressed_lbl.visible = is_dist
	if earn_raw <= 0:
		_acq_distressed_lbl.text = "不良資產　觸發地價抄底"
	else:
		_acq_distressed_lbl.text = "低於重置底線　採用地價抄底"
	_acq_premium_lbl.text = String(info.get("premium_label_zh", "公允價（1.00 倍）"))
	_acq_total_lbl.text = String(info.get("final_price_text", "0.00 兩"))
	var can_buy: bool = bool(info.get("can_acquire", false))
	_acq_btn_buy.disabled = not can_buy
	var rej_zh: String = String(info.get("reject_reason_zh", ""))
	_acq_btn_buy.text = "收購產權" if can_buy else rej_zh
	_acq_btn_buy.tooltip_text = "斥資 %s 立即過戶為本號產業" % String(info.get("final_price_text", "0.00 兩")) if can_buy else rej_zh
	UIMotion.sync_button_state(_acq_btn_buy)
	if _acq_btn_broker != null:
		_acq_btn_broker.visible = not _active_acq_target_id.is_empty()
		_acq_btn_broker.disabled = _active_acq_target_id.is_empty()
		UIMotion.sync_button_state(_acq_btn_broker)
	if not can_buy and _acq_feedback_lbl.text.is_empty():
		_acq_feedback_lbl.add_theme_color_override("font_color", Color("#8E261E"))
		_acq_feedback_lbl.text = rej_zh


func _on_acq_buy_pressed() -> void:
	if _session == null or _city_id.is_empty() or _active_acq_target_id.is_empty():
		return
	var res: Dictionary = _session.execute_property_acquisition(_city_id, _active_acq_kind, _active_acq_target_id)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Stamp_Seal")
		var msg: String = String(res.get("message", "已完成產權過戶"))
		_acq_feedback_lbl.add_theme_color_override("font_color", Color("#26593C"))
		_acq_feedback_lbl.text = msg
		refresh()
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		_acq_feedback_lbl.add_theme_color_override("font_color", Color("#8E261E"))
		_acq_feedback_lbl.text = String(res.get("message", res.get("error", "暫不符合收購條件")))


func open_acquisition_card(property_kind: String, target_id: String) -> Dictionary:
	if _session == null or _city_id.is_empty() or target_id.is_empty():
		return {"ok": false}
	var info: Dictionary = _session.inspect_property_acquisition(_city_id, property_kind, target_id)
	if not bool(info.get("ok", false)):
		return info
	close_site_card()
	close_npc_fleet_card()
	_active_acq_kind = property_kind
	_active_acq_target_id = target_id
	if _acq_feedback_lbl != null:
		_acq_feedback_lbl.text = ""
	_refresh_acquisition_card()
	if _acq_card_panel != null:
		_acq_card_panel.remove_meta(UIMotion.META_BASE_POS)
		UIMotion.open_drawer(_acq_card_panel, true)
	return info


func close_acquisition_card() -> void:
	_active_acq_kind = ""
	_active_acq_target_id = ""
	if _acq_card_panel != null:
		_acq_card_panel.remove_meta(UIMotion.META_BASE_POS)
		UIMotion.close_drawer(_acq_card_panel, true)


func get_acquisition_card_panel() -> PanelContainer:
	return _acq_card_panel


func get_acquisition_controls() -> Dictionary:
	return {
		"panel": _acq_card_panel,
		"title": _acq_title_lbl,
		"owner": _acq_owner_lbl,
		"meta": _acq_meta_lbl,
		"basis_badge": _acq_basis_badge,
		"nav_val": _acq_nav_val_lbl,
		"earn_val": _acq_earn_val_lbl,
		"premium": _acq_premium_lbl,
		"total_price": _acq_total_lbl,
		"btn_buy": _acq_btn_buy,
		"btn_city_info": _acq_btn_city_info,
		"btn_broker": _acq_btn_broker,
		"feedback": _acq_feedback_lbl,
		"last_quote": _acq_last_quote,
	}


func set_grid_overlay_visible(show_grid: bool) -> void:
	_grid_overlay_visible = show_grid
	if _world_canvas != null:
		_world_canvas.set_grid_overlay_visible(show_grid)


func preview_placement(plan: Dictionary) -> void:
	_last_preview_plan = plan.duplicate(true)
	if _world_canvas != null:
		_world_canvas.set_preview_plan(plan)
	if _ghost_overlay != null:
		_ghost_overlay.queue_redraw()
	if _ownership_overlay != null:
		var seal_ch: String = _resolve_player_seal_char()
		_ownership_overlay.set_state(
			_last_snapshot.get("buildings", []) as Array,
			String(_hovered_building.get("building_id", "")),
			_ownership_view_enabled,
			seal_ch
		)


func clear_preview_placement() -> void:
	if _world_canvas != null:
		_world_canvas.set_preview_plan({})
	if _ghost_overlay != null:
		_ghost_overlay.queue_redraw()
	if _ownership_overlay != null:
		var seal_ch: String = _resolve_player_seal_char()
		_ownership_overlay.set_state(
			_last_snapshot.get("buildings", []) as Array,
			String(_hovered_building.get("building_id", "")),
			_ownership_view_enabled,
			seal_ch
		)


func get_building_buttons() -> Dictionary:
	return _building_buttons.duplicate()


func get_docked_fleet_buttons() -> Dictionary:
	return _docked_fleet_buttons.duplicate()


func get_moored_harbor_ship_meta() -> Dictionary:
	return _moored_ship_meta.duplicate(true)


func get_npc_fleet_card() -> PanelContainer:
	return _npc_fleet_card


func _moored_ship_at_local_pos(local_pos: Vector2) -> Dictionary:
	if _moored_ship_meta.is_empty():
		return {}
	var world_pos: Vector2 = _pan_center + (local_pos - size * 0.5) / _zoom
	for fid_v in _moored_ship_meta.keys():
		var meta: Dictionary = _moored_ship_meta[fid_v] as Dictionary
		var r: Rect2 = meta.get("world_rect", Rect2()) as Rect2
		if r.has_point(world_pos):
			return meta
	return {}


func _build_npc_fleet_card() -> void:
	_npc_fleet_card = PanelContainer.new()
	_npc_fleet_card.name = "CityNpcFleetInfoCard"
	_npc_fleet_card.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_npc_fleet_card.position = Vector2(20.0, 680.0)
	_npc_fleet_card.size = Vector2(272.0, 152.0)
	_npc_fleet_card.mouse_filter = Control.MOUSE_FILTER_STOP
	_npc_fleet_card.hide()
	_tb.style_framed_parchment_box(_npc_fleet_card, 14, 10)
	add_child(_npc_fleet_card)
	_tb.attach_parchment_surface(_npc_fleet_card, 2.0)
	_tb.attach_drop_shadow(_npc_fleet_card, Vector2(6.0, 8.0), 14, Color(0.06, 0.05, 0.04, 0.48), 5)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	_npc_fleet_card.add_child(vb)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 8)
	vb.add_child(hdr)

	var flag_ico := TextureRect.new()
	flag_ico.texture = _assets.get_texture("Naval_Flag_Merchant")
	flag_ico.custom_minimum_size = Vector2(22.0, 22.0)
	flag_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	flag_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	flag_ico.mouse_filter = Control.MOUSE_FILTER_IGNORE
	flag_ico.add_to_group("ui_decorative")
	hdr.add_child(flag_ico)

	_npc_fleet_title_lbl = Label.new()
	_npc_fleet_title_lbl.name = "NpcFleetCardTitle"
	_npc_fleet_title_lbl.text = "來港商隊"
	_npc_fleet_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_npc_fleet_title_lbl.add_theme_font_override("font", _tb.bold_font())
	_npc_fleet_title_lbl.add_theme_font_size_override("font_size", 15)
	_npc_fleet_title_lbl.add_theme_color_override("font_color", Color("#2B2623"))
	hdr.add_child(_npc_fleet_title_lbl)

	var close_btn := TextureButton.new()
	close_btn.name = "BtnCloseNpcFleetCard"
	close_btn.texture_normal = _assets.get_texture("UI_Icon_Close_Bronze")
	close_btn.ignore_texture_size = true
	close_btn.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
	close_btn.custom_minimum_size = Vector2(CLOSE_BTN_ICON_PX, CLOSE_BTN_ICON_PX)
	close_btn.tooltip_text = TOOLTIP_CLOSE_ZH
	close_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	close_btn.pressed.connect(close_npc_fleet_card)
	hdr.add_child(close_btn)

	var div := UIInkDivider.new()
	div.setup(_assets, 8, 1)
	vb.add_child(div)

	_npc_fleet_flagship_lbl = Label.new()
	_npc_fleet_flagship_lbl.name = "NpcFleetCardFlagship"
	_npc_fleet_flagship_lbl.add_theme_font_size_override("font_size", 14)
	_npc_fleet_flagship_lbl.add_theme_color_override("font_color", Color("#2B2623"))
	vb.add_child(_npc_fleet_flagship_lbl)

	_npc_fleet_count_lbl = Label.new()
	_npc_fleet_count_lbl.name = "NpcFleetCardCount"
	_npc_fleet_count_lbl.add_theme_font_size_override("font_size", 14)
	_npc_fleet_count_lbl.add_theme_color_override("font_color", Color("#5C4938"))
	_tb.apply_numeric_font(_npc_fleet_count_lbl)
	vb.add_child(_npc_fleet_count_lbl)

	_npc_fleet_status_lbl = Label.new()
	_npc_fleet_status_lbl.name = "NpcFleetCardStatus"
	_npc_fleet_status_lbl.add_theme_font_size_override("font_size", 12)
	_npc_fleet_status_lbl.add_theme_color_override("font_color", Color("#26593C"))
	vb.add_child(_npc_fleet_status_lbl)


func open_npc_fleet_card(fleet_id: String) -> Dictionary:
	if not _moored_ship_meta.has(fleet_id):
		return {"ok": false}
	var meta: Dictionary = _moored_ship_meta[fleet_id] as Dictionary
	if not bool(meta.get("is_npc", false)):
		return {"ok": false}
	var summary: Dictionary = meta.get("summary", {}) as Dictionary
	if summary.is_empty():
		return {"ok": false}
	_active_npc_fleet_id = fleet_id
	_npc_fleet_title_lbl.text = String(summary.get("trader_name_zh", "外來商號"))
	_npc_fleet_flagship_lbl.text = "旗艦船型：%s" % String(summary.get("flagship_name_zh", "商船"))
	_npc_fleet_count_lbl.text = "編隊規模：艦船（%d）" % int(summary.get("ship_count", 1))
	_npc_fleet_status_lbl.text = "泊靠狀態：%s" % String(summary.get("status_label_zh", "靠港停泊"))
	if _npc_fleet_card != null:
		_npc_fleet_card.remove_meta(UIMotion.META_BASE_POS)
		UIMotion.open_drawer(_npc_fleet_card, true)
	return {"ok": true, "summary": summary.duplicate(true)}


func close_npc_fleet_card() -> void:
	_active_npc_fleet_id = ""
	if _npc_fleet_card != null and _npc_fleet_card.visible:
		_npc_fleet_card.remove_meta(UIMotion.META_BASE_POS)
		UIMotion.close_drawer(_npc_fleet_card, true)


func get_life_stats() -> Dictionary:
	var out: Dictionary = _life.get_stats() if _life != null else {}
	if _overlay_ctrl != null:
		var ov_st: Dictionary = _overlay_ctrl.get_stats()
		for k in ov_st.keys():
			out[k] = ov_st[k]
	return out


func get_life_layer() -> CityLifeLayer:
	return _life


func get_overlay_controller() -> BuildingOverlayController:
	return _overlay_ctrl


func get_world_canvas() -> CityWorldCanvas:
	return _world_canvas


func get_ghost_overlay() -> CityGhostOverlay:
	return _ghost_overlay


func get_foam_overlay() -> CityFoamOverlay:
	return _foam_overlay


func get_last_snapshot() -> Dictionary:
	return _last_snapshot


func get_build_controls() -> Dictionary:
	return {
		"toggle_btn": _build_toggle_btn,
		"toolbar": _build_toolbar_panel,
		"tab_buttons": _build_tab_buttons,
		"rotate_btn": _btn_rotate_build,
		"exit_btn": _btn_exit_build,
		"policy_badge": _policy_badge_lbl,
		"wh_btn": _build_wh_card_btn,
		"house_btn": _build_house_card_btn,
		"ws_cards": _build_ws_cards,
		"wall_stage_badge": _wall_stage_badge_lbl,
		"wall_cards": _wall_card_nodes,
		"ghost_tooltip": _ghost_tooltip_card,
		"site_card": _site_card_panel,
		"site_supply_wh_btn": _site_btn_supply_wh,
		"site_supply_fl_btn": _site_btn_supply_fl,
		"site_supply_hint_lbl": _site_supply_hint_lbl,
		"site_procure_btn": _site_btn_procure,
		"ownership_btn": _ownership_toggle_btn,
		"ownership_legend": _ownership_legend,
		"ownership_overlay": _ownership_overlay,
	}
