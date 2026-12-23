extends Control
## M6 批次四輕量 2:1 等角示意城內景（掛載於 CityViewSlot：x=0..1560, y=56..1080）：
## 1. 若資產目錄含選配 `City_Interior_Base.png` 則載入為底圖；否則以宣紙底、遠山、港灣水域與
##    標準 2:1 等角菱形網格（26.57°）＋石砌海堤駁岸碼頭繪製；
## 2. 碼頭渲染該港停泊之我方旗艦真圖與名牌，點擊直接聯動右側 FleetSidebar 選中船隊；
## 3. 九座等角建築立牌依建築歸屬自然分流至對應彈窗，移除任何人工切換鈕。

signal building_route_requested(modal_id: String, context: Dictionary)
signal docked_fleet_clicked(fleet_id: String)

const Fleet = preload("res://core/shipping/fleet.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const LayeredShipSprite = preload("res://ui/components/layered_ship_sprite.gd")

const ISO_GRID_STEP_X: float = 64.0
const ISO_GRID_STEP_Y: float = 32.0
const ISO_ORIGIN_X: float = 780.0
const ISO_ORIGIN_Y: float = 220.0
const PLAQUE_BASE_W: float = 196.0
const PLAQUE_BASE_H: float = 78.0
## 建築立牌圖示邊長（px，版面常數）
const BLDG_ICON_PX: int = 18

## 10 座城內建築定義（gx/gy 為 2:1 等角格座標，w_tiles/h_tiles 為佔格數，route_modal 為導向目標彈窗）
const BUILDING_SPECS: Array = [
	{
		"id": "bldg_market",
		"title": "港口大市集",
		"size_tag": "3×3",
		"owner_tag": "官市",
		"sub": "雙價交易 ⇄ 船艙/商棧",
		"route_modal": "market_trade",
		"gx": -1.6,
		"gy": 2.1,
		"w_tiles": 3,
		"h_tiles": 3,
		"is_player": false,
		"is_unopened": false,
	},
	{
		"id": "bldg_yamen",
		"title": "市舶司／衙門",
		"size_tag": "3×3",
		"owner_tag": "市政公署",
		"sub": "公庫稅租總覽",
		"route_modal": "city_yamen_treasury",
		"gx": 0.4,
		"gy": -0.2,
		"w_tiles": 3,
		"h_tiles": 3,
		"is_player": false,
		"is_unopened": false,
	},
	{
		"id": "bldg_broker",
		"title": "牙行與商會館",
		"size_tag": "2×3",
		"owner_tag": "行會公所",
		"sub": "跨港商情與急單總覽",
		"route_modal": "city_broker_guild",
		"gx": 2.9,
		"gy": 1.3,
		"w_tiles": 2,
		"h_tiles": 3,
		"is_player": false,
		"is_unopened": false,
	},
	{
		"id": "bldg_shipyard",
		"title": "官營／民間造船塢",
		"size_tag": "2×3",
		"owner_tag": "造船港務",
		"sub": "船塢造船編組",
		"route_modal": "shipyard_fleet",
		"gx": -3.8,
		"gy": 3.5,
		"w_tiles": 2,
		"h_tiles": 3,
		"is_player": false,
		"is_unopened": false,
	},
	{
		"id": "bldg_city_housing",
		"title": "城內民居院落",
		"size_tag": "2×2",
		"owner_tag": "民居",
		"sub": "城市人口與建築總覽",
		"route_modal": "city_info",
		"gx": -2.6,
		"gy": -0.8,
		"w_tiles": 2,
		"h_tiles": 2,
		"is_player": false,
		"is_unopened": false,
	},
	{
		"id": "bldg_city_workshop",
		"title": "城主／他方工坊",
		"size_tag": "2×2",
		"owner_tag": "坊肆",
		"sub": "城市特產與產能總覽",
		"route_modal": "city_info",
		"gx": 2.8,
		"gy": -1.3,
		"w_tiles": 2,
		"h_tiles": 2,
		"is_player": false,
		"is_unopened": false,
	},
	{
		"id": "bldg_warehouse",
		"title": "本號商棧貨倉",
		"size_tag": "2×2",
		"owner_tag": "本號棧房",
		"sub": "商棧貨倉盤點",
		"route_modal": "city_warehouse",
		"gx": 0.6,
		"gy": 3.3,
		"w_tiles": 2,
		"h_tiles": 2,
		"is_player": true,
		"is_unopened": false,
	},
	{
		"id": "bldg_player_housing",
		"title": "本號民居院落",
		"size_tag": "2×2",
		"owner_tag": "我方物業",
		"sub": "自有住宅與租金",
		"route_modal": "city_housing",
		"gx": 3.1,
		"gy": 3.6,
		"w_tiles": 2,
		"h_tiles": 2,
		"is_player": true,
		"is_unopened": false,
	},
	{
		"id": "bldg_player_workshop",
		"title": "本號織造工坊",
		"size_tag": "2×2",
		"owner_tag": "我方實業",
		"sub": "自有工坊與成本",
		"route_modal": "city_workshop",
		"gx": 5.9,
		"gy": 1.0,
		"w_tiles": 2,
		"h_tiles": 2,
		"is_player": true,
		"is_unopened": false,
	},
	{
		"id": "bldg_tavern",
		"title": "酒館",
		"size_tag": "2×2",
		"owner_tag": "市井酒肆",
		"sub": "水手、軍械與海寇風聲",
		"route_modal": "city_tavern",
		"icon_key": "UI_Icon_Building_Tavern",
		"gx": -1.0,
		"gy": -3.5,
		"w_tiles": 2,
		"h_tiles": 2,
		"is_player": false,
		"is_unopened": false,
	},
]


class IsoGridCanvas extends Control:
	var _assets: AssetProvider = null
	var _base_tex: Texture2D = null

	func setup_canvas(assets: AssetProvider, base_tex: Texture2D) -> void:
		_assets = assets
		_base_tex = base_tex
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		queue_redraw()

	func _iso_pt(gx: float, gy: float) -> Vector2:
		return Vector2(
			ISO_ORIGIN_X + (gx - gy) * ISO_GRID_STEP_X,
			ISO_ORIGIN_Y + (gx + gy) * ISO_GRID_STEP_Y
		)

	func _draw() -> void:
		if _assets == null:
			return
		var w: float = size.x
		var h: float = size.y
		if w <= 10.0 or h <= 10.0:
			return

		if _base_tex != null:
			draw_texture_rect(_base_tex, Rect2(Vector2.ZERO, size), false)
			return

		# 宣紙底板
		draw_rect(Rect2(Vector2.ZERO, size), _assets.color_of("parchment_bg"), true)

		# 遠山剪影輪廓
		var hill_col: Color = _assets.color_of("iso_hill_tint")
		var hills := PackedVector2Array([
			Vector2(0.0, 175.0),
			Vector2(180.0, 92.0),
			Vector2(390.0, 148.0),
			Vector2(650.0, 74.0),
			Vector2(920.0, 136.0),
			Vector2(1210.0, 82.0),
			Vector2(w, 144.0),
			Vector2(w, 210.0),
			Vector2(0.0, 210.0),
		])
		draw_colored_polygon(hills, hill_col)

		# 下方港灣水域
		var water_poly := PackedVector2Array([
			Vector2(0.0, h * 0.62),
			Vector2(w * 0.72, h),
			Vector2(0.0, h),
		])
		draw_colored_polygon(water_poly, _assets.color_of("iso_water_base"))

		var deep_poly := PackedVector2Array([
			Vector2(0.0, h * 0.76),
			Vector2(w * 0.44, h),
			Vector2(0.0, h),
		])
		draw_colored_polygon(deep_poly, _assets.color_of("iso_water_deep"))

		# 石砌海堤駁岸線
		var wall_c: Color = _assets.color_of("iso_stone_wall")
		draw_line(Vector2(0.0, h * 0.62), Vector2(w * 0.72, h), wall_c, 6.0, true)
		draw_line(Vector2(0.0, h * 0.62 - 6.0), Vector2(w * 0.72, h - 6.0), _assets.color_of("bronze_gold"), 2.0, true)

		# 2:1 等角菱形網格 (26.57°)
		var grid_c: Color = _assets.color_of("iso_grid_line")
		for gx_i in range(-6, 9):
			draw_line(_iso_pt(float(gx_i), -3.5), _iso_pt(float(gx_i), 7.5), grid_c, 1.0, true)
		for gy_i in range(-3, 8):
			draw_line(_iso_pt(-6.0, float(gy_i)), _iso_pt(8.0, float(gy_i)), grid_c, 1.0, true)

		# 9 座建築佔地菱形投影底座
		for sp_v in BUILDING_SPECS:
			var sp: Dictionary = sp_v
			var gx0: float = float(sp["gx"])
			var gy0: float = float(sp["gy"])
			var hw: float = float(sp["w_tiles"]) * 0.42
			var hh: float = float(sp["h_tiles"]) * 0.42
			var poly := PackedVector2Array([
				_iso_pt(gx0, gy0 - hh),
				_iso_pt(gx0 + hw, gy0),
				_iso_pt(gx0, gy0 + hh),
				_iso_pt(gx0 - hw, gy0),
			])
			var fill_c: Color = Color(0.24, 0.42, 0.32, 0.18) if bool(sp["is_player"]) else Color(0.48, 0.38, 0.25, 0.14)
			var edge_c: Color = _assets.color_of("profit_green") if bool(sp["is_player"]) else _assets.color_of("bronze_gold")
			draw_colored_polygon(poly, fill_c)
			for i in range(4):
				draw_line(poly[i], poly[(i + 1) % 4], edge_c, 1.8, true)


var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _city_id: String = ""

var _canvas: IsoGridCanvas = null
var _banner_icon: TextureRect = null
var _banner_title: Label = null
var _banner_sub: Label = null
var _building_layer: Control = null
var _building_buttons: Dictionary = {}
var _building_sub_labels: Dictionary = {}
var _quay_fleets_box: HBoxContainer = null
var _docked_fleet_buttons: Dictionary = {}
var _moored_ship_layer: Control = null
var _moored_ship_sprites: Dictionary = {}


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _build_ui() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true

	var opt_tex: Texture2D = _assets.try_load_optional_art("City_Interior_Base.png")
	_canvas = IsoGridCanvas.new()
	_canvas.name = "IsoGridCanvas"
	add_child(_canvas)
	_canvas.setup_canvas(_assets, opt_tex)

	_moored_ship_layer = Control.new()
	_moored_ship_layer.name = "MooredHarborShipLayer"
	_moored_ship_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_moored_ship_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_moored_ship_layer.add_to_group("ui_decorative")
	add_child(_moored_ship_layer)

	# 左上角深烏木金邊城池等角總覽橫匾
	var banner := PanelContainer.new()
	banner.name = "CityInteriorBanner"
	banner.anchor_left = 0.0
	banner.anchor_top = 0.0
	banner.anchor_right = 0.0
	banner.anchor_bottom = 0.0
	banner.offset_left = 20.0
	banner.offset_top = 16.0
	banner.offset_right = 470.0
	banner.offset_bottom = 92.0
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
	_banner_icon.custom_minimum_size = Vector2(40.0, 40.0)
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

	# 9 座等角建築立牌層
	_building_layer = Control.new()
	_building_layer.name = "IsometricBuildingsLayer"
	_building_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_building_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_building_layer)

	for sp_v in BUILDING_SPECS:
		var sp: Dictionary = sp_v
		var bid: String = String(sp["id"])
		var pt := Vector2(
			ISO_ORIGIN_X + (float(sp["gx"]) - float(sp["gy"])) * ISO_GRID_STEP_X,
			ISO_ORIGIN_Y + (float(sp["gx"]) + float(sp["gy"])) * ISO_GRID_STEP_Y
		)
		var btn := Button.new()
		btn.name = "BtnIso_%s" % bid
		btn.text = ""
		btn.anchor_left = 0.0
		btn.anchor_top = 0.0
		btn.anchor_right = 0.0
		btn.anchor_bottom = 0.0
		btn.offset_left = pt.x - PLAQUE_BASE_W * 0.5
		btn.offset_top = pt.y - PLAQUE_BASE_H * 0.5
		btn.offset_right = pt.x + PLAQUE_BASE_W * 0.5
		btn.offset_bottom = pt.y + PLAQUE_BASE_H * 0.5
		var is_bronze_btn: bool = (String(sp["route_modal"]) == "market_trade") or bool(sp["is_player"])
		if is_bronze_btn:
			_tb.style_primary_button(btn, [10, 6], "full")
		else:
			_tb.style_secondary_button(btn, [10, 6], "full")
		btn.pressed.connect(func() -> void: activate_building(bid))
		UIMotion.attach_button_feedback(btn)
		_building_layer.add_child(btn)

		var fg_title: Color = Color("#1C1613") if is_bronze_btn else Color(0.99, 0.96, 0.89)
		var fg_sub: Color = Color("#1C1613") if is_bronze_btn else Color(0.91, 0.86, 0.77)

		var vb := VBoxContainer.new()
		vb.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		vb.alignment = BoxContainer.ALIGNMENT_CENTER
		vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		vb.add_theme_constant_override("separation", 1)
		btn.add_child(vb)

		var tag_lbl := Label.new()
		tag_lbl.text = String(sp["owner_tag"])
		tag_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		tag_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tag_lbl.add_theme_font_size_override("font_size", 12)
		tag_lbl.add_theme_color_override("font_color", fg_sub)
		vb.add_child(tag_lbl)

		var ttl_lbl := Label.new()
		ttl_lbl.text = String(sp["title"])
		ttl_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		ttl_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		ttl_lbl.add_theme_font_override("font", _tb.bold_font())
		ttl_lbl.add_theme_font_size_override("font_size", 14)
		ttl_lbl.add_theme_color_override("font_color", fg_title)
		if sp.has("icon_key"):
			var ttl_row := HBoxContainer.new()
			ttl_row.alignment = BoxContainer.ALIGNMENT_CENTER
			ttl_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
			ttl_row.add_theme_constant_override("separation", 4)
			var bic := TextureRect.new()
			bic.name = "BldgIcon_%s" % bid
			bic.texture = _assets.get_scaled_icon_texture(String(sp["icon_key"]), BLDG_ICON_PX)
			bic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			bic.custom_minimum_size = Vector2(float(BLDG_ICON_PX), float(BLDG_ICON_PX))
			bic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			bic.mouse_filter = Control.MOUSE_FILTER_IGNORE
			bic.add_to_group("ui_decorative")
			ttl_row.add_child(bic)
			ttl_row.add_child(ttl_lbl)
			vb.add_child(ttl_row)
		else:
			vb.add_child(ttl_lbl)

		var sub_lbl := Label.new()
		sub_lbl.text = String(sp["sub"])
		sub_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		sub_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		sub_lbl.add_theme_font_size_override("font_size", 12)
		sub_lbl.add_theme_color_override("font_color", fg_sub)
		_tb.apply_numeric_font(sub_lbl)
		vb.add_child(sub_lbl)

		_building_buttons[bid] = btn
		_building_sub_labels[bid] = sub_lbl

	# 左下方石砌駁岸碼頭：停泊旗艦聯動列
	var quay_panel := PanelContainer.new()
	quay_panel.name = "CityQuayFleetsPanel"
	quay_panel.anchor_left = 0.0
	quay_panel.anchor_right = 0.0
	quay_panel.anchor_top = 1.0
	quay_panel.anchor_bottom = 1.0
	quay_panel.offset_left = 20.0
	quay_panel.offset_right = 760.0
	quay_panel.offset_top = -126.0
	quay_panel.offset_bottom = -16.0
	_tb.style_framed_parchment_box(quay_panel, 12, 8)
	add_child(quay_panel)
	_tb.attach_parchment_surface(quay_panel, 2.0)
	_tb.attach_drop_shadow(quay_panel, Vector2(6.0, 8.0), 14, Color(0.06, 0.05, 0.04, 0.45), 5)

	var q_vb := VBoxContainer.new()
	q_vb.add_theme_constant_override("separation", 5)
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
	_city_id = city_id
	refresh()


func current_city_id() -> String:
	return _city_id


func refresh() -> void:
	if _session == null or not _session.is_ready() or _city_id.is_empty():
		return
	var ci: Dictionary = _session.build_city_info_data(_city_id)
	var ph: Dictionary = _session.build_player_housing_data(_city_id)
	var pw: Dictionary = _session.build_player_workshop_data(_city_id)
	var bc: Dictionary = ci.get("building_counts", {})

	_banner_icon.texture = _assets.get_port_texture(int(ci.get("port_tier", 1)))
	_banner_title.text = "%s城內" % String(ci.get("name_zh", _city_id))
	var eff_tax_txt: String = _session.city_effective_trade_tax_text(_city_id)
	_banner_sub.text = "%s　%s　實質港稅 %s　人口 %s" % [
		String(ci.get("port_tier_label", "商港")),
		String(ci.get("depth_label_zh", "")),
		eff_tax_txt,
		String(ci.get("total_population_text", "0 人")),
	]
	_banner_sub.mouse_filter = Control.MOUSE_FILTER_PASS
	_banner_sub.tooltip_text = _session.city_trade_tax_tooltip(_city_id)

	if _building_sub_labels.has("bldg_city_housing"):
		(_building_sub_labels["bldg_city_housing"] as Label).text = "城內 %d 棟 · 城情" % int(bc.get("housing", 0))
	if _building_sub_labels.has("bldg_city_workshop"):
		(_building_sub_labels["bldg_city_workshop"] as Label).text = "全城 %d 間 · 城情" % int(bc.get("workshop", 0))
	if _building_sub_labels.has("bldg_player_housing"):
		(_building_sub_labels["bldg_player_housing"] as Label).text = "本號 %d 棟" % int(ph.get("owned_count", 0))
	if _building_sub_labels.has("bldg_player_workshop"):
		(_building_sub_labels["bldg_player_workshop"] as Label).text = "本號 %d 間" % int(pw.get("owned_count", 0))
	if _building_sub_labels.has("bldg_shipyard"):
		(_building_sub_labels["bldg_shipyard"] as Label).text = "%s" % String(bc.get("shipyard_tier_zh", "造船塢"))
	if _building_sub_labels.has("bldg_warehouse"):
		var has_pwh: bool = int(bc.get("player_warehouse", 0)) > 0
		(_building_sub_labels["bldg_warehouse"] as Label).text = "本號已設棧" if has_pwh else "尚未設棧"

	_refresh_quay_fleets()


func _refresh_moored_harbor_ships(docked: Array) -> void:
	if _moored_ship_layer == null:
		return
	var keep_ids: Dictionary = {}
	var view_w: float = size.x if size.x > 100.0 else 1560.0
	var view_h: float = size.y if size.y > 100.0 else 1024.0
	var max_draw: int = mini(3, docked.size())
	var slot_fracs: Array = [
		Vector2(0.09, 0.78),
		Vector2(0.22, 0.84),
		Vector2(0.36, 0.90),
	]
	for i in range(max_draw):
		var fl: Fleet.FleetInstance = docked[i]
		var fid: String = fl.fleet_id
		keep_ids[fid] = true
		var lead_type: String = String((fl.ships[0] as Dictionary).get("ship_type_id", "fuchuan")) if not fl.ships.is_empty() else "fuchuan"
		var dir_code: String = "SE" if (i % 2 == 0) else "SW"
		var sprite: LayeredShipSprite = _moored_ship_sprites.get(fid, null) as LayeredShipSprite
		if sprite == null or not is_instance_valid(sprite):
			sprite = LayeredShipSprite.new()
			sprite.name = "MooredShip_%s" % fid
			sprite.add_to_group("ui_decorative")
			_moored_ship_layer.add_child(sprite)
			_moored_ship_sprites[fid] = sprite
		var ship_px: float = clampf(view_h * 0.21, 150.0, 220.0)
		sprite.configure(_assets, lead_type, dir_code, "player", ship_px, true, float(i) * 1.4)
		sprite.set_show_wake(false)
		var sf: Vector2 = slot_fracs[i] as Vector2
		sprite.position = Vector2(view_w * sf.x - ship_px * 0.5, view_h * sf.y - ship_px * 0.62)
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
		empty_lbl.text = "本港碼頭目前無我方停泊船隊"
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
		btn.custom_minimum_size = Vector2(210.0, 46.0)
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
		s_ico.custom_minimum_size = Vector2(30.0, 30.0)
		s_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		s_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		s_ico.mouse_filter = Control.MOUSE_FILTER_IGNORE
		s_ico.add_to_group("ui_decorative")
		hb.add_child(s_ico)

		var n_lbl := Label.new()
		n_lbl.text = "%s · 艦船（%d）" % [_session.fleet_display_name(fl), fl.ships.size()]
		n_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		n_lbl.add_theme_font_size_override("font_size", 12)
		n_lbl.add_theme_color_override("font_color", Color(0.97, 0.94, 0.87))
		_tb.apply_numeric_font(n_lbl)
		hb.add_child(n_lbl)

		_docked_fleet_buttons[fid] = btn


func activate_building(bldg_id: String) -> Dictionary:
	for sp_v in BUILDING_SPECS:
		var sp: Dictionary = sp_v
		if String(sp["id"]) == bldg_id:
			var modal_id: String = String(sp["route_modal"])
			var ctx: Dictionary = {"city_id": _city_id, "port_id": _city_id, "building_id": bldg_id}
			building_route_requested.emit(modal_id, ctx)
			return {"ok": true, "modal_id": modal_id, "context": ctx}
	return {"ok": false, "error": "未知建築編號：%s" % bldg_id}


func get_building_buttons() -> Dictionary:
	return _building_buttons.duplicate()


func get_docked_fleet_buttons() -> Dictionary:
	return _docked_fleet_buttons.duplicate()
