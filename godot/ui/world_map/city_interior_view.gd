extends Control
## G17A 《南都繁會圖》城內景全實景等角渲染與平移縮放舞台：
## 1. 載入 6400×4800 明代手繪城景底圖（0.5× 超採樣於 3200×2400 邏輯空間）；
## 2. 依實體棋盤座標逐層繪製駁岸、中央廣場、青石／黃土道路（十字與丁字路口自動換鋪廣場石磚）、
##    G16 收帆停泊船（LayeredShipSprite）、双層城垣（內城牆＋外郭大城牆，舊內牆保留）、
##    竹棚工地、20 種特產工坊、民居與古井松柳；
## 3. 支援滑鼠拖曳平移、滾輪縮放、雙擊或按鈕回正，並預留 G17B 營建格線與殘影預覽 API。

signal building_route_requested(modal_id: String, context: Dictionary)
signal docked_fleet_clicked(fleet_id: String)

const Fleet = preload("res://core/shipping/fleet.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const LayeredShipSprite = preload("res://ui/components/layered_ship_sprite.gd")

const WORLD_W: float = 3200.0
const WORLD_H: float = 2400.0
const MIN_ZOOM: float = 0.48
const MAX_ZOOM: float = 1.55
const DEFAULT_ZOOM: float = 0.56
const ZOOM_STEP: float = 0.10
const BLDG_ICON_PX: int = 18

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
	"bldg_dock": {"title": "港口碼頭", "route": "market_trade", "tooltip": "港口碼頭・雙價交易"},
	"bldg_shipyard": {"title": "造船塢", "route": "shipyard_fleet", "tooltip": "造船港務・造船維修"},
	"bldg_yamen": {"title": "市舶司", "route": "city_yamen_treasury", "tooltip": "公署政務・公庫稅租"},
	"bldg_market": {"title": "大市集", "route": "market_trade", "tooltip": "官市交易・貨物買賣"},
	"bldg_broker": {"title": "牙行館", "route": "city_broker_guild", "tooltip": "商會牙行・跨港商情"},
	"bldg_tavern": {"title": "酒館", "route": "city_tavern", "tooltip": "臨港酒館・水手風聲"},
}

const GOOD_NAME_ZH: Dictionary = {
	"rice": "米", "salt": "鹽", "tea": "茶", "sugar": "糖", "timber": "木材",
	"bricks": "磚瓦", "ore": "金屬礦", "hemp": "原麻", "raw_silk": "生絲", "spices": "香料",
	"meat": "肉", "liquor": "酒", "tools": "工具", "cloth": "布匹", "tung_oil": "桐油",
	"weapons": "武器", "porcelain": "瓷器", "silk": "絲綢", "lacquerware": "漆器", "cannons": "火炮",
}

const SPRITE_DRAW_CFG: Dictionary = {
	"ground_1x1": {"scale_num": 128.0, "scale_den": 313.0, "anchor_x": 512.0, "anchor_y": 512.0},
	"quay_1x1": {"scale_num": 128.0, "scale_den": 284.0, "anchor_x": 512.0, "anchor_y": 581.0},
	"wall_straight": {"scale_num": 128.0, "scale_den": 215.0, "anchor_x": 512.0, "anchor_y": 564.0},
	"wall_corner": {"scale_num": 140.0, "scale_den": 250.0, "anchor_x": 512.0, "anchor_y": 572.0},
	"wall_gate": {"scale_num": 256.0, "scale_den": 381.0, "anchor_x": 512.0, "anchor_y": 606.0},
	"bldg_2x2": {"scale_num": 256.0, "scale_den": 465.0, "anchor_x": 512.0, "anchor_y": 628.0},
	"market_3x3": {"scale_num": 384.0, "scale_den": 656.0, "anchor_x": 512.0, "anchor_y": 668.0},
	"yamen_3x3": {"scale_num": 330.0, "scale_den": 453.0, "anchor_x": 512.0, "anchor_y": 622.0},
	"dock_3x3": {"scale_num": 404.0, "scale_den": 700.0, "anchor_x": 512.0, "anchor_y": 657.0},
	"shipyard_3x3": {"scale_num": 404.0, "scale_den": 712.0, "anchor_x": 512.0, "anchor_y": 607.0},
	"construct_3x3": {"scale_num": 384.0, "scale_den": 613.0, "anchor_x": 512.0, "anchor_y": 660.0},
	"well_1x1": {"scale_num": 0.34, "scale_den": 1.0, "anchor_x": 512.0, "anchor_y": 570.0},
	"pine_1x1": {"scale_num": 0.22, "scale_den": 1.0, "anchor_x": 512.0, "anchor_y": 930.0},
	"willow_1x1": {"scale_num": 0.21, "scale_den": 1.0, "anchor_x": 512.0, "anchor_y": 918.0},
}


static func _sprite_cfg_for(kind: String, w: int, h: int, asset_key: String) -> Dictionary:
	if kind == "market":
		return SPRITE_DRAW_CFG["market_3x3"]
	if kind == "yamen":
		return SPRITE_DRAW_CFG["yamen_3x3"]
	if kind == "dock":
		return SPRITE_DRAW_CFG["dock_3x3"]
	if kind == "shipyard":
		return SPRITE_DRAW_CFG["shipyard_3x3"]
	if kind == "construction" and (w >= 3 or h >= 3):
		return SPRITE_DRAW_CFG["construct_3x3"]
	if kind == "prop":
		return SPRITE_DRAW_CFG["well_1x1"]
	if kind == "foliage":
		if "Willow" in asset_key:
			return SPRITE_DRAW_CFG["willow_1x1"]
		return SPRITE_DRAW_CFG["pine_1x1"]
	return SPRITE_DRAW_CFG["bldg_2x2"]


class CityWorldCanvas extends Control:
	var _assets: AssetProvider = null
	var _snapshot: Dictionary = {}
	var _grid_overlay_visible: bool = false
	var _preview_plan: Dictionary = {}
	var _hovered_bldg_id: String = ""
	var _origin_x: float = 1600.0
	var _origin_y: float = -504.0
	var _step_x: float = 64.0
	var _step_y: float = 32.0
	var _cols: int = 46
	var _rows: int = 46
	var _road_map: Dictionary = {}
	var _plaza_map: Dictionary = {}
	var _draw_items_cache: Array = []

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
			_origin_y = float(tpl.get("origin_y", -504))
			_step_x = float(tpl.get("iso_step_x", 64))
			_step_y = float(tpl.get("iso_step_y", 32))
			_cols = int(tpl.get("cols", 46))
			_rows = int(tpl.get("rows", 46))
			_plaza_map = tpl.get("plaza_reserved", {}) as Dictionary
		_road_map.clear()
		for r_v in snap.get("roads", []):
			var r: Dictionary = r_v
			var k: int = (int(r["gy"]) << 16) | (int(r["gx"]) & 0xFFFF)
			_road_map[k] = String(r["style"])
		_rebuild_draw_items()
		queue_redraw()

	func set_grid_overlay_visible(show_grid: bool) -> void:
		_grid_overlay_visible = show_grid
		queue_redraw()

	func set_preview_plan(plan: Dictionary) -> void:
		_preview_plan = plan.duplicate(true)
		queue_redraw()

	func set_hovered_building(bid: String) -> void:
		if _hovered_bldg_id != bid:
			_hovered_bldg_id = bid
			queue_redraw()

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
		return _road_map.has(k) or _plaza_map.has(k)

	func _tex(key: String) -> Texture2D:
		if _assets == null or key.is_empty():
			return null
		return _assets.get_texture(key)

	func _draw_sprite_at(key: String, anchor_world: Vector2, cfg: Dictionary, flip_h: bool = false, mod: Color = Color(1.0, 1.0, 1.0, 1.0)) -> void:
		var t: Texture2D = _tex(key)
		if t == null:
			return
		var sc: float = float(cfg["scale_num"]) / float(cfg["scale_den"])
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
		if kind == "market":
			return SPRITE_DRAW_CFG["market_3x3"]
		if kind == "yamen":
			return SPRITE_DRAW_CFG["yamen_3x3"]
		if kind == "dock":
			return SPRITE_DRAW_CFG["dock_3x3"]
		if kind == "shipyard":
			return SPRITE_DRAW_CFG["shipyard_3x3"]
		if kind == "construction" and (w >= 3 or h >= 3):
			return SPRITE_DRAW_CFG["construct_3x3"]
		if kind == "prop":
			return SPRITE_DRAW_CFG["well_1x1"]
		if kind == "foliage":
			if "Willow" in asset_key:
				return SPRITE_DRAW_CFG["willow_1x1"]
			return SPRITE_DRAW_CFG["pine_1x1"]
		return SPRITE_DRAW_CFG["bldg_2x2"]

	func _rebuild_draw_items() -> void:
		_draw_items_cache.clear()
		var tpl: Dictionary = _snapshot.get("template", {})
		if tpl.is_empty():
			return
		var wf_side: String = String(tpl.get("waterfront_side", "SW"))
		var wall_stage: int = int(_snapshot.get("wall_stage", 0))
		var active_wall: Dictionary = _snapshot.get("active_wall_project", {})
		var active_wall_type: String = String(active_wall.get("project_type", ""))

		# Buildings & props & civic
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
			var flip_h: bool = (kind == "dock" or kind == "shipyard") and (wf_side == "SE")
			var cfg: Dictionary = _sprite_cfg_for(kind, bw, bh, akey)
			var anchor: Vector2 = grid_to_world(float(gx) + float(bw) * 0.5, float(gy) + float(bh) * 0.5) if kind == "market" else grid_to_world(float(gx + bw), float(gy + bh))
			if kind == "market":
				anchor = grid_to_world(float(gx + bw), float(gy + bh))
			var depth: int = (gx + bw) + (gy + bh)
			var sub_order: int = 10
			if kind == "prop" or kind == "foliage":
				sub_order = 12
			_draw_items_cache.append({
				"depth": depth,
				"gy": gy + bh,
				"gx": gx + bw,
				"sub": sub_order,
				"key": akey,
				"anchor": anchor,
				"cfg": cfg,
				"flip_h": flip_h,
				"bldg_id": String(b.get("building_id", "")),
			})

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
			_append_gate_scaffolds(tpl.get("gate_slots_outer", []) as Array)

		_draw_items_cache.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if int(a["depth"]) != int(b["depth"]):
				return int(a["depth"]) < int(b["depth"])
			if int(a["gy"]) != int(b["gy"]):
				return int(a["gy"]) < int(b["gy"])
			if int(a["gx"]) != int(b["gx"]):
				return int(a["gx"]) < int(b["gx"])
			return int(a["sub"]) < int(b["sub"])
		)

	func _append_gate_scaffolds(gates: Array) -> void:
		for g_v in gates:
			var gs: Dictionary = g_v
			var gx: int = int(gs["gx"])
			var gy: int = int(gs["gy"])
			var gw: int = int(gs["w"])
			var gh: int = int(gs["h"])
			_draw_items_cache.append({
				"depth": (gx + gw) + (gy + gh),
				"gy": gy + gh,
				"gx": gx + gw,
				"sub": 15,
				"key": "City_Ming_Core_Construct_Med_2x2",
				"anchor": grid_to_world(float(gx + gw), float(gy + gh)),
				"cfg": SPRITE_DRAW_CFG["bldg_2x2"],
				"flip_h": false,
				"bldg_id": "",
			})

	func _append_wall_ring(wall_set: Dictionary, corners: Dictionary, gates: Array, gate_pass: Dictionary, _wf_side: String) -> void:
		for gs_v in gates:
			var gs: Dictionary = gs_v
			var gx: int = int(gs["gx"])
			var gy: int = int(gs["gy"])
			var gw: int = int(gs["w"])
			var gh: int = int(gs["h"])
			var axis: String = String(gs.get("axis", "NW_SE"))
			_draw_items_cache.append({
				"depth": (gx + gw) + (gy + gh),
				"gy": gy + gh,
				"gx": gx + gw,
				"sub": 14,
				"key": "City_Ming_Wall_Gate_2x2",
				"anchor": grid_to_world(float(gx + gw), float(gy + gh)),
				"cfg": SPRITE_DRAW_CFG["wall_gate"],
				"flip_h": (axis == "SW_NE"),
				"bldg_id": "",
			})
		var wkeys: Array = wall_set.keys()
		wkeys.sort()
		for wk_v in wkeys:
			var wk: int = int(wk_v)
			if gate_pass.has(wk):
				continue
			var gx: int = wk & 0xFFFF
			var gy: int = wk >> 16
			var anchor: Vector2 = grid_to_world(float(gx + 1), float(gy + 1))
			if corners.has(wk):
				_draw_items_cache.append({
					"depth": (gx + 1) + (gy + 1),
					"gy": gy + 1,
					"gx": gx + 1,
					"sub": 13,
					"key": "City_Ming_Wall_Corner_1x1",
					"anchor": anchor,
					"cfg": SPRITE_DRAW_CFG["wall_corner"],
					"flip_h": false,
					"bldg_id": "",
				})
			else:
				var has_e: bool = wall_set.has((gy << 16) | ((gx + 1) & 0xFFFF))
				var has_w: bool = wall_set.has((gy << 16) | ((gx - 1) & 0xFFFF))
				var is_gx_run: bool = has_e or has_w
				_draw_items_cache.append({
					"depth": (gx + 1) + (gy + 1),
					"gy": gy + 1,
					"gx": gx + 1,
					"sub": 13,
					"key": "City_Ming_Wall_Straight_1x1",
					"anchor": anchor,
					"cfg": SPRITE_DRAW_CFG["wall_straight"],
					"flip_h": (not is_gx_run),
					"bldg_id": "",
				})

	func _draw() -> void:
		if _assets == null or _snapshot.is_empty():
			return
		var tpl: Dictionary = _snapshot.get("template", {})
		if tpl.is_empty():
			return

		# 1. 6400×4800 明代城景底圖（0.5× 超採樣鋪滿 3200×2400）
		var map_tex: Texture2D = _tex(String(tpl.get("map_asset_key", "")))
		if map_tex != null:
			draw_texture_rect(map_tex, Rect2(0.0, 0.0, WORLD_W, WORLD_H), false)

		# 2. 石砌駁岸線
		var wf_side: String = String(tpl.get("waterfront_side", "SW"))
		var quay_set: Dictionary = tpl.get("quay_cells", {}) as Dictionary
		var qkeys: Array = quay_set.keys()
		qkeys.sort()
		var quay_flip: bool = (wf_side == "SE")
		for qk_v in qkeys:
			var qk: int = int(qk_v)
			var gx: int = qk & 0xFFFF
			var gy: int = qk >> 16
			var pt: Vector2 = grid_to_world(float(gx + 1), float(gy + 1))
			_draw_sprite_at("City_Ming_Infra_Quay_Straight_1x1", pt, SPRITE_DRAW_CFG["quay_1x1"], quay_flip)

		# 3. 中央石板大廣場（6×6 保留區）
		for p_v in (tpl.get("plaza_pts", []) as Array):
			var p: Array = p_v
			var ctr: Vector2 = grid_to_world(float(int(p[0])) + 0.5, float(int(p[1])) + 0.5)
			_draw_sprite_at("City_Ming_Infra_Plaza_Stone_1x1", ctr, SPRITE_DRAW_CFG["ground_1x1"], false)

		# 4. 全城道路網（丁字／十字路口自動改鋪四向對稱廣場石磚）
		var rkeys: Array = _road_map.keys()
		rkeys.sort()
		for rk_v in rkeys:
			var rk: int = int(rk_v)
			var gx: int = rk & 0xFFFF
			var gy: int = rk >> 16
			var style: String = String(_road_map[rk])
			var n_c: bool = _is_road_or_plaza(gx, gy - 1)
			var s_c: bool = _is_road_or_plaza(gx, gy + 1)
			var w_c: bool = _is_road_or_plaza(gx - 1, gy)
			var e_c: bool = _is_road_or_plaza(gx + 1, gy)
			var deg: int = (1 if n_c else 0) + (1 if s_c else 0) + (1 if w_c else 0) + (1 if e_c else 0)
			var ctr: Vector2 = grid_to_world(float(gx) + 0.5, float(gy) + 0.5)
			if deg >= 3 or (style == "bluestone" and (n_c or s_c) and (w_c or e_c)):
				_draw_sprite_at("City_Ming_Infra_Plaza_Stone_1x1", ctr, SPRITE_DRAW_CFG["ground_1x1"], false)
			else:
				var tex_key: String = "City_Ming_Infra_Road_Bluestone_1x1" if style == "bluestone" else "City_Ming_Infra_Road_Suburb_1x1"
				var flip_r: bool = (w_c or e_c) and not (n_c or s_c)
				_draw_sprite_at(tex_key, ctr, SPRITE_DRAW_CFG["ground_1x1"], flip_r)

		# 5. G17B 預留：預設隱藏營建棋盤格線與建築／道路殘影
		if _grid_overlay_visible:
			var gc := Color(0.96, 0.90, 0.72, 0.24)
			for i in range(0, _cols + 1):
				draw_line(grid_to_world(float(i), 0.0), grid_to_world(float(i), float(_rows)), gc, 1.0)
			for j in range(0, _rows + 1):
				draw_line(grid_to_world(0.0, float(j)), grid_to_world(float(_cols), float(j)), gc, 1.0)

		if not _preview_plan.is_empty():
			var ok_p: bool = bool(_preview_plan.get("ok", false))
			var fill_p := Color(0.24, 0.62, 0.44, 0.35) if ok_p else Color(0.72, 0.24, 0.20, 0.38)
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
			draw_colored_polygon(poly, fill_p)
			for rc_v in _preview_plan.get("auto_road_cells", []):
				var rc: Dictionary = rc_v
				var rx: float = float(int(rc["gx"]))
				var ry: float = float(int(rc["gy"]))
				var rpoly := PackedVector2Array([
					grid_to_world(rx, ry),
					grid_to_world(rx + 1.0, ry),
					grid_to_world(rx + 1.0, ry + 1.0),
					grid_to_world(rx, ry + 1.0),
				])
				draw_colored_polygon(rpoly, Color(0.84, 0.72, 0.46, 0.35))

		# 6. 嚴格等角畫家演算法：建築、工地、雙重城牆、城門、古井與松柳
		for item_v in _draw_items_cache:
			var item: Dictionary = item_v
			var bid: String = String(item["bldg_id"])
			var mod_c := Color(1.06, 1.04, 0.96, 1.0) if (not bid.is_empty() and bid == _hovered_bldg_id) else Color(1.0, 1.0, 1.0, 1.0)
			_draw_sprite_at(
				String(item["key"]),
				item["anchor"] as Vector2,
				item["cfg"] as Dictionary,
				bool(item["flip_h"]),
				mod_c
			)


var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _city_id: String = ""

var _world_stage: Control = null
var _world_canvas: CityWorldCanvas = null
var _moored_ship_layer: Control = null
var _moored_ship_sprites: Dictionary = {}
var _landmark_layer: Control = null
var _landmark_buttons: Dictionary = {}
var _building_buttons: Dictionary = {}
var _building_sub_labels: Dictionary = {}

var _banner_icon: TextureRect = null
var _banner_title: Label = null
var _banner_sub: Label = null
var _recenter_btn: Button = null
var _hover_card: PanelContainer = null
var _hover_title: Label = null
var _hover_sub: Label = null
var _quay_fleets_box: HBoxContainer = null
var _docked_fleet_buttons: Dictionary = {}

var _last_snapshot: Dictionary = {}
var _zoom: float = DEFAULT_ZOOM
var _pan_center: Vector2 = Vector2(1600.0, 1280.0)
var _dragging: bool = false
var _drag_moved: bool = false
var _last_drag_pos: Vector2 = Vector2.ZERO
var _hovered_building: Dictionary = {}
var _grid_overlay_visible: bool = false


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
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

	_world_canvas = CityWorldCanvas.new()
	_world_canvas.name = "IsoGridCanvas"
	_world_stage.add_child(_world_canvas)
	_world_canvas.setup_canvas(_assets)

	_moored_ship_layer = Control.new()
	_moored_ship_layer.name = "MooredHarborShipLayer"
	_moored_ship_layer.size = Vector2(WORLD_W, WORLD_H)
	_moored_ship_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_moored_ship_layer.add_to_group("ui_decorative")
	_world_stage.add_child(_moored_ship_layer)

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
		btn.pressed.connect(func() -> void: _emit_modal_route(bid, target_modal))
		UIMotion.attach_button_feedback(btn)
		_landmark_layer.add_child(btn)
		_landmark_buttons[bid] = btn
		_building_buttons[bid] = btn

	# 相容既有測試：建立不遮擋畫面之隱藏鍵位參照
	var wh_btn := Button.new()
	wh_btn.name = "BtnIso_bldg_warehouse"
	wh_btn.text = "本號商棧"
	wh_btn.tooltip_text = "本號商棧・尚未設棧"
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

	# 左上角深烏木金邊城池橫匾
	var banner := PanelContainer.new()
	banner.name = "CityInteriorBanner"
	banner.anchor_left = 0.0
	banner.anchor_top = 0.0
	banner.offset_left = 20.0
	banner.offset_top = 16.0
	banner.offset_right = 470.0
	banner.offset_bottom = 86.0
	_tb.style_ebony_plaque_banner(banner, 14, 10)
	add_child(banner)
	_tb.attach_drop_shadow(banner, Vector2(6.0, 8.0), 14, Color(0.06, 0.05, 0.04, 0.50), 5)

	var bhb := HBoxContainer.new()
	bhb.add_theme_constant_override("separation", 10)
	banner.add_child(bhb)

	var icon_badge := PanelContainer.new()
	icon_badge.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(3, 3, Color(0.45, 0.39, 0.33, 1.0)))
	bhb.add_child(icon_badge)

	_banner_icon = TextureRect.new()
	_banner_icon.custom_minimum_size = Vector2(38.0, 38.0)
	_banner_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_banner_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_banner_icon.add_to_group("ui_decorative")
	icon_badge.add_child(_banner_icon)

	var bvb := VBoxContainer.new()
	bvb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bvb.add_theme_constant_override("separation", 2)
	bhb.add_child(bvb)

	_banner_title = Label.new()
	_banner_title.name = "CityBannerTitle"
	_banner_title.text = "城內總覽"
	_banner_title.add_theme_font_override("font", _tb.bold_font())
	_banner_title.add_theme_font_size_override("font_size", 18)
	_banner_title.add_theme_color_override("font_color", Color(0.965, 0.890, 0.729))
	bvb.add_child(_banner_title)

	_banner_sub = Label.new()
	_banner_sub.name = "CityBannerSub"
	_banner_sub.text = "商港概況"
	_banner_sub.add_theme_font_size_override("font_size", 12)
	_banner_sub.add_theme_color_override("font_color", Color(0.851, 0.780, 0.659))
	_tb.apply_numeric_font(_banner_sub)
	bvb.add_child(_banner_sub)

	# 右上角視角回正小鈕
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
	var quay_panel := PanelContainer.new()
	quay_panel.name = "CityQuayFleetsPanel"
	quay_panel.anchor_left = 0.0
	quay_panel.anchor_right = 0.0
	quay_panel.anchor_top = 1.0
	quay_panel.anchor_bottom = 1.0
	quay_panel.offset_left = 20.0
	quay_panel.offset_right = 640.0
	quay_panel.offset_top = -114.0
	quay_panel.offset_bottom = -16.0
	_tb.style_framed_parchment_box(quay_panel, 12, 8)
	add_child(quay_panel)
	_tb.attach_parchment_surface(quay_panel, 2.0)
	_tb.attach_drop_shadow(quay_panel, Vector2(6.0, 8.0), 14, Color(0.06, 0.05, 0.04, 0.45), 5)

	var q_vb := VBoxContainer.new()
	q_vb.add_theme_constant_override("separation", 4)
	quay_panel.add_child(q_vb)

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


func open_city(city_id: String) -> void:
	var changed: bool = (_city_id != city_id)
	_city_id = city_id
	refresh()
	if changed:
		recenter_camera()


func current_city_id() -> String:
	return _city_id


func recenter_camera() -> void:
	var tpl: Dictionary = _last_snapshot.get("template", {})
	var cx: float = float(tpl.get("focus_center_x", 1600))
	var cy: float = float(tpl.get("focus_center_y", 1280))
	_zoom = DEFAULT_ZOOM
	_pan_center = Vector2(cx, cy)
	_apply_camera_transform()


func _apply_camera_transform() -> void:
	if _world_stage == null:
		return
	var vw: float = size.x if size.x > 100.0 else 1560.0
	var vh: float = size.y if size.y > 100.0 else 1016.0
	var min_z_fit: float = maxf(vw / WORLD_W, vh / WORLD_H)
	_zoom = clampf(_zoom, maxf(MIN_ZOOM, min_z_fit), MAX_ZOOM)
	var half_w: float = (vw * 0.5) / _zoom
	var half_h: float = (vh * 0.5) / _zoom
	_pan_center.x = clampf(_pan_center.x, half_w, WORLD_W - half_w)
	_pan_center.y = clampf(_pan_center.y, half_h, WORLD_H - half_h)
	_world_stage.scale = Vector2(_zoom, _zoom)
	_world_stage.position = Vector2(vw * 0.5, vh * 0.5) - _pan_center * _zoom
	_reposition_landmarks()


func refresh() -> void:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var ci: Dictionary = _session.build_city_info_data(_city_id)
	_last_snapshot = _session.city_grid_snapshot(_city_id)
	if _world_canvas != null:
		_world_canvas.apply_snapshot(_last_snapshot)

	_banner_icon.texture = _assets.get_port_texture(int(ci.get("port_tier", 1)))
	_banner_title.text = "%s城內" % String(ci.get("name_zh", _city_id))
	var wall_lbl: String = String(_last_snapshot.get("wall_stage_label_zh", "無牆聚落"))
	var eff_tax_txt: String = _session.city_effective_trade_tax_text(_city_id)
	var pop_txt: String = String(ci.get("total_population_text", "0 人")) if bool(_last_snapshot.get("is_live", false)) else "情報未詳"
	_banner_sub.text = "%s　%s　港稅 %s　人口 %s" % [
		wall_lbl,
		String(ci.get("depth_label_zh", "")),
		eff_tax_txt,
		pop_txt,
	]
	_banner_sub.mouse_filter = Control.MOUSE_FILTER_PASS
	_banner_sub.tooltip_text = _session.city_trade_tax_tooltip(_city_id)

	_refresh_quay_fleets()
	_apply_camera_transform()


func _reposition_landmarks() -> void:
	if _world_canvas == null or _last_snapshot.is_empty():
		return
	var vw: float = size.x if size.x > 100.0 else 1560.0
	var vh: float = size.y if size.y > 100.0 else 1016.0
	var bmap: Dictionary = {}
	for b_v in _last_snapshot.get("buildings", []):
		var b: Dictionary = b_v
		bmap[String(b["building_id"])] = b
		if String(b["kind"]) == "warehouse" and String(b.get("owner_id", "")) != "city":
			bmap["bldg_warehouse"] = b

	for bid_v in _landmark_buttons.keys():
		var bid: String = String(bid_v)
		var btn: Button = _landmark_buttons[bid] as Button
		if not bmap.has(bid):
			if bid == "bldg_warehouse":
				btn.tooltip_text = "本號商棧・尚未設棧"
			btn.hide()
			continue
		if bid == "bldg_warehouse":
			btn.tooltip_text = "本號商棧・貨倉盤點"
		var b: Dictionary = bmap[bid]
		var gx: float = float(int(b["gx"])) + float(int(b["w"])) * 0.5
		var gy: float = float(int(b["gy"])) + float(int(b["h"])) * 0.5
		var wpt: Vector2 = _world_canvas.grid_to_world(gx, gy)
		var y_off: float = 158.0 if int(b["w"]) >= 3 else 134.0
		if bid == "bldg_dock":
			y_off = 112.0
		elif bid == "bldg_shipyard":
			y_off = 122.0
		var spt: Vector2 = Vector2(vw * 0.5, vh * 0.5) + (wpt - Vector2(0.0, y_off) - _pan_center) * _zoom
		var bw: float = maxf(96.0, btn.size.x)
		var bh: float = maxf(32.0, btn.size.y)
		var px: float = spt.x - bw * 0.5
		var py: float = spt.y - bh * 0.5
		if px < 4.0 or py < 4.0 or px + bw > vw - 4.0 or py + bh > vh - 4.0:
			btn.hide()
			continue
		btn.size = Vector2(bw, bh)
		btn.position = Vector2(px, py)
		btn.show()


func _refresh_moored_harbor_ships(docked: Array) -> void:
	if _moored_ship_layer == null:
		return
	var tpl: Dictionary = _last_snapshot.get("template", {})
	var berths: Array = tpl.get("moored_ship_berths", [])
	var keep_ids: Dictionary = {}
	var max_draw: int = mini(mini(3, docked.size()), berths.size())
	for i in range(max_draw):
		var fl: Fleet.FleetInstance = docked[i]
		var fid: String = fl.fleet_id
		keep_ids[fid] = true
		var lead_type: String = String((fl.ships[0] as Dictionary).get("ship_type_id", "fuchuan")) if not fl.ships.is_empty() else "fuchuan"
		var berth: Dictionary = berths[i]
		var dir_code: String = String(berth.get("dir", "SE"))
		var sprite: LayeredShipSprite = _moored_ship_sprites.get(fid, null) as LayeredShipSprite
		if sprite == null or not is_instance_valid(sprite):
			sprite = LayeredShipSprite.new()
			sprite.name = "MooredShip_%s" % fid
			sprite.add_to_group("ui_decorative")
			_moored_ship_layer.add_child(sprite)
			_moored_ship_sprites[fid] = sprite
		var ship_px: float = 215.0
		sprite.configure(_assets, lead_type, dir_code, "player", ship_px, true, float(i) * 1.4)
		sprite.set_show_wake(false)
		sprite.position = Vector2(float(berth["x"]) - ship_px * 0.5, float(berth["y"]) - ship_px * 0.58)
	for old_id_v in _moored_ship_sprites.keys().duplicate():
		var old_id: String = String(old_id_v)
		if not keep_ids.has(old_id):
			var old_sp: Node = _moored_ship_sprites[old_id] as Node
			if old_sp != null and is_instance_valid(old_sp):
				old_sp.queue_free()
			_moored_ship_sprites.erase(old_id)


func _refresh_quay_fleets() -> void:
	for ch in _quay_fleets_box.get_children():
		_quay_fleets_box.remove_child(ch)
		ch.queue_free()
	_docked_fleet_buttons.clear()

	if _session == null or not _session.is_ready() or _city_id.is_empty():
		_refresh_moored_harbor_ships([])
		return
	var docked: Array = _session.docked_player_fleets_at(_city_id)
	_refresh_moored_harbor_ships(docked)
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
	return {}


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
			sub = "%s　籌料施工中" % owner_lbl
	return {"title": title, "sub": sub}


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
		elif mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.double_click and mb.pressed:
				recenter_camera()
				accept_event()
			elif mb.pressed:
				_dragging = true
				_drag_moved = false
				_last_drag_pos = mb.position
				accept_event()
			else:
				if _dragging and not _drag_moved:
					var hit: Dictionary = _building_at_local_pos(mb.position)
					if not hit.is_empty():
						_handle_building_click(hit)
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
			accept_event()
		else:
			var hit: Dictionary = _building_at_local_pos(mm.position)
			_hovered_building = hit
			if _world_canvas != null:
				_world_canvas.set_hovered_building(String(hit.get("building_id", "")))
			if hit.is_empty():
				_hover_card.hide()
			else:
				var info: Dictionary = _describe_building(hit)
				_hover_title.text = String(info["title"])
				_hover_sub.text = String(info["sub"])
				_hover_card.show()


func _handle_building_click(b: Dictionary) -> void:
	var k: String = String(b.get("kind", ""))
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
			_emit_modal_route("bldg_player_housing" if is_player else "bldg_city_housing", "city_housing" if is_player else "city_info")
		"workshop":
			_emit_modal_route("bldg_player_workshop" if is_player else "bldg_city_workshop", "city_workshop" if is_player else "city_info")


func _emit_modal_route(bldg_id: String, modal_id: String) -> void:
	var ctx: Dictionary = {"city_id": _city_id, "port_id": _city_id, "building_id": bldg_id}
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


# ================================================================ G17B 預留：格線切換與殘影預覽接口

func set_grid_overlay_visible(show_grid: bool) -> void:
	_grid_overlay_visible = show_grid
	if _world_canvas != null:
		_world_canvas.set_grid_overlay_visible(show_grid)


func preview_placement(plan: Dictionary) -> void:
	if _world_canvas != null:
		_world_canvas.set_preview_plan(plan)


func clear_preview_placement() -> void:
	if _world_canvas != null:
		_world_canvas.set_preview_plan({})


func get_building_buttons() -> Dictionary:
	return _building_buttons.duplicate()


func get_docked_fleet_buttons() -> Dictionary:
	return _docked_fleet_buttons.duplicate()


func get_last_snapshot() -> Dictionary:
	return _last_snapshot
