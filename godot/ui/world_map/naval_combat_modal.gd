extends Control
## G16 100% 全海面海戰實景觀戰舞台（naval_combat_modal.gd）：
## - 底層 Naval_Sea_Base_Tile + 中層 Naval_Sea_Foam_Overlay_Tile 差速捲動呼吸 + 左上暖天光／微墨暗角；
## - 左下（-100 我方撤退線）↔ 右上（+100 敵方撤退線）2:1 斜對角分道交鋒，共用 LayeredShipSprite 原生尺度差；
## - 左上角純圖示浮動工具列（同步戰術／彈種、軍械桶、自動代管、破財議和、收合為小浮牌）；
## - 每船水線正下方純圖示浮動參數卡（零中文字，我方青銅框／敵方朱紅框，跨 Tick 節點池化不拆毀）；
## - 點擊我方船展開雙排純圖示指令盤，點選彈種或接舷進入敵艦手動鎖定模式（超射程亦可點選）；
## - 懸停／選中我方船繪製古海圖測距虛線與射程帶；右下角帶木紋底板 BBCode 分色實時戰報；
## - 完整保留 get_controls() 與 M7-3 池化契約，向下相容既有全部煙霧測試。

signal modal_closed()
signal world_state_mutated(status_msg: String)

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const LayeredShipSprite = preload("res://ui/components/layered_ship_sprite.gd")
const Kit = preload("res://ui/world_map/stage2_ui_kit.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")

const BOARDING_DIST_MAX: int = 15
const SCROLL_GUTTER_PX: int = 16
const CMD_ICON_PX: int = 24
const STAT_ICON_PX: int = 15
const LOG_W_PX: int = 418
const LOG_H_PX: int = 162
const CARD_W_PX: int = 204
const CARD_H_PX: int = 58
const TOOLBAR_BTN_PX: int = 40
const SPEED_BTN_W_PX: int = 56
const SPEED_BTN_H_PX: int = 36
const SPEED_BTN_FS_PX: int = 14
const WHITE_FLAG_PX: int = 52
const MINI_BAR_W_PX: int = 44
const MINI_BAR_H_PX: int = 7
const EMPTY_CARD_W_PX: int = 360
const EMPTY_CARD_H_PX: int = 216

const PLAYER_BORDER_COL: Color = Color("#C7A366")
const ENEMY_BORDER_COL: Color = Color("#9A2B22")
const TARGET_RING_COL: Color = Color(0.95, 0.34, 0.28, 0.95)
const SELECT_RING_COL: Color = Color(0.96, 0.80, 0.42, 0.92)
const RANGE_LINE_COL: Color = Color(0.96, 0.86, 0.58, 0.86)
const CARD_PARCHMENT_TINT: Color = Color(0.97, 0.94, 0.88, 0.95)
const DERELICT_MODULATE: Color = Color(0.70, 0.70, 0.68, 0.78)
const SURRENDERED_MODULATE: Color = Color(0.86, 0.86, 0.84, 0.86)
const LOG_TEXT_IVORY: String = "#F2E9D2"
const LOG_PLAYER_HEX: String = "#F5D798"
const LOG_ENEMY_HEX: String = "#E05A4F"
const SPEED_DEFS: Array = [
	{"code": 0, "label": "暫停", "tip": "暫停海戰推演"},
	{"code": 1, "label": "慢速", "tip": "戰術慢速推演（每刻 1.2 秒）"},
	{"code": 2, "label": "正常", "tip": "戰術正常推演（每刻 0.6 秒）"},
	{"code": 3, "label": "快速", "tip": "戰術快速推演（每刻 0.25 秒）"},
]

const ORDER_DEFS: Array = [
	{"code": "board", "tip": "接舷肉搏（點擊後可再選敵艦鎖定）", "icon": "UI_Icon_Order_Board"},
	{"code": "skirmish", "tip": "控距周旋（側舷齊射）", "icon": "UI_Icon_Order_Skirmish"},
	{"code": "retreat", "tip": "脫離戰場（駛向撤退線）", "icon": "UI_Icon_Order_Retreat"},
]
const AMMO_DEFS: Array = [
	{"code": "solid", "tip": "實心彈（均衡打船體；點擊後可選敵艦）", "icon": "UI_Icon_Ammo_Solid"},
	{"code": "chain", "tip": "鏈彈（專削船帆；點擊後可選敵艦）", "icon": "UI_Icon_Ammo_Chain"},
	{"code": "grape", "tip": "霰彈（近距殺傷水手，超距自動逼近）", "icon": "UI_Icon_Ammo_Grape"},
]

const ORDER_ICON_MAP: Dictionary = {
	"board": "UI_Icon_Order_Board",
	"skirmish": "UI_Icon_Order_Skirmish",
	"retreat": "UI_Icon_Order_Retreat",
}
const AMMO_ICON_MAP: Dictionary = {
	"solid": "UI_Icon_Ammo_Solid",
	"chain": "UI_Icon_Ammo_Chain",
	"grape": "UI_Icon_Ammo_Grape",
}

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _plaque: UIPlaqueHeader = null
var _battle_id: String = ""
var _last_view: Dictionary = {}
var _last_audio_round: int = -1
var _last_fx_round: int = -1
var _last_hull_pcts: Dictionary = {}
var _last_sail_pcts: Dictionary = {}
var _was_boarding_range: bool = false

var _sea_stage: Control = null
var _sea_base_rect: TextureRect = null
var _sea_foam_rect: TextureRect = null
var _sea_overlay: SeaOverlay = null
var _ships_layer: Control = null
var _cards_layer: Control = null
var _palettes_layer: Control = null
var _fx_layer: Control = null
var _empty_placard: PanelContainer = null

var _toolbar_panel: PanelContainer = null
var _info_lbl: Label = null
var _armory_lbl: Label = null
var _btn_sync: Button = null
var _btn_auto: Button = null
var _btn_ransom: Button = null
var _btn_collapse: Button = null
var _speed_btns: Dictionary = {}
var _speed_intervals_ms: Dictionary = {"0": 0, "1": 1200, "2": 600, "3": 250}
var _tactical_speed: int = 0
var _tactical_accum_ms: int = 0
var _sync_popup: PanelContainer = null
var _fleet_order_btns: Dictionary = {}
var _fleet_ammo_btns: Dictionary = {}

var _escaped_badge: PanelContainer = null
var _escaped_lbl: Label = null
var _log_panel: PanelContainer = null
var _log_rtl: RichTextLabel = null
var _last_log_sig: String = ""

## 池化節點：ship_id -> Dictionary
var _cards: Dictionary = {}
var _enemy_rows: Dictionary = {}
var _ship_sprites: Dictionary = {}

var _selected_ship_id: String = ""
var _hovered_ship_id: String = ""
var _targeting_mode: bool = false
var _sea_scroll_t: float = 0.0
var _splash_nodes: Array[Node] = []


## 海面疊層（暖天光、微墨暗角、±100 撤退虛線、平行航道導引、懸停測距虛線與射程帶）。
class SeaOverlay extends Control:
	var view: Dictionary = {}
	var font: Font = null
	var hovered_ship_id: String = ""
	var selected_ship_id: String = ""
	var ship_centers: Dictionary = {}
	var target_mode: bool = false

	func _draw() -> void:
		var w: float = size.x
		var h: float = size.y
		if w < 40.0 or h < 40.0:
			return
		# 左上 45° 暖天光微暈（左上亮、右下略收）
		draw_circle(Vector2(w * 0.14, h * 0.12), maxf(w, h) * 0.36, Color(0.99, 0.96, 0.88, 0.09))
		draw_circle(Vector2(w * 0.08, h * 0.08), maxf(w, h) * 0.18, Color(0.99, 0.96, 0.88, 0.06))
		# 四周極淡墨韻暗角
		draw_rect(Rect2(0.0, 0.0, w, 26.0), Color(0.09, 0.11, 0.11, 0.18), true)
		draw_rect(Rect2(0.0, h - 26.0, w, 26.0), Color(0.09, 0.11, 0.11, 0.20), true)
		draw_rect(Rect2(0.0, 0.0, 26.0, h), Color(0.09, 0.11, 0.11, 0.15), true)
		draw_rect(Rect2(w - 26.0, 0.0, 26.0, h), Color(0.09, 0.11, 0.11, 0.15), true)

		if view.is_empty() or not bool(view.get("ok", false)):
			return

		# 左下（-100 我方撤退虛線）與右上（+100 敵方撤退虛線）
		_draw_dashed_line(Vector2(w * 0.03, h * 0.56), Vector2(w * 0.28, h * 0.96), Color(0.88, 0.78, 0.54, 0.62), 2.0, 10.0, 7.0)
		_draw_dashed_line(Vector2(w * 0.72, h * 0.04), Vector2(w * 0.97, h * 0.44), Color(0.86, 0.36, 0.30, 0.62), 2.0, 10.0, 7.0)
		if font != null:
			for rec in [
				{"pt": Vector2(w * 0.05, h * 0.84), "txt": "我方撤退界", "fg": Color(0.95, 0.88, 0.70, 0.96)},
				{"pt": Vector2(w * 0.81, h * 0.13), "txt": "敵方撤退界", "fg": Color(0.96, 0.74, 0.70, 0.96)},
			]:
				var rpt: Vector2 = rec["pt"] as Vector2
				var rtx: String = String(rec["txt"])
				var rtw: float = font.get_string_size(rtx, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
				draw_rect(Rect2(rpt + Vector2(-6.0, -14.0), Vector2(rtw + 12.0, 20.0)), Color(0.14, 0.11, 0.09, 0.74), true)
				draw_string(font, rpt, rtx, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, rec["fg"] as Color)

		# 僅於懸停或選中某艘我方船時繪製古海圖測距虛線與極淡射程帶
		var focus_id: String = hovered_ship_id if not hovered_ship_id.is_empty() else selected_ship_id
		if focus_id.is_empty():
			return
		var ps: Array = view.get("player_ships", []) as Array
		var es: Array = view.get("enemy_ships", []) as Array
		var p_data: Dictionary = {}
		for pv in ps:
			if String((pv as Dictionary)["ship_id"]) == focus_id:
				p_data = pv as Dictionary
				break
		if p_data.is_empty() or not ship_centers.has(focus_id):
			return
		var p_ctr: Vector2 = ship_centers[focus_id] as Vector2
		# 極淡射程帶示意橢圓（無砲船不畫）
		var max_cannons: int = int(p_data.get("max_cannons", 0))
		if max_cannons > 0:
			var ammo_s: String = String(p_data.get("ammo", "solid"))
			var rng_val: float = float(view.get("band_mid", 60)) if ammo_s == "grape" else float(view.get("band_long", 85))
			var ax_span: float = maxf(1.0, float(view.get("axis_max", 100)) - float(view.get("axis_min", -100)))
			var rx: float = (w * 0.68) * (rng_val / ax_span)
			var ry: float = rx * 0.44
			_draw_dashed_ellipse(p_ctr, rx, ry, Color(0.96, 0.85, 0.56, 0.34), 1.5)

		var target_id: String = String(p_data.get("resolved_target_id", ""))
		if target_id.is_empty() or not ship_centers.has(target_id):
			return
		var e_data: Dictionary = {}
		for ev in es:
			if String((ev as Dictionary)["ship_id"]) == target_id:
				e_data = ev as Dictionary
				break
		var e_ctr: Vector2 = ship_centers[target_id] as Vector2
		_draw_dashed_line(p_ctr, e_ctr, RANGE_LINE_COL, 2.2, 8.0, 6.0)
		var dist_i: int = absi(int(p_data.get("x", 0)) - int(e_data.get("x", 0))) if not e_data.is_empty() else 0
		if font != null:
			var mid: Vector2 = (p_ctr + e_ctr) * 0.5
			var tag: String = "%d 海丈" % dist_i
			var tw: float = font.get_string_size(tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
			draw_rect(Rect2(mid - Vector2(tw * 0.5 + 6.0, 12.0), Vector2(tw + 12.0, 22.0)), Color(0.14, 0.11, 0.09, 0.82), true)
			draw_rect(Rect2(mid - Vector2(tw * 0.5 + 6.0, 12.0), Vector2(tw + 12.0, 22.0)), Color(0.78, 0.64, 0.40, 0.90), false, 1.0)
			draw_string(font, mid + Vector2(-tw * 0.5, 4.0), tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color("#F6E3BA"))

	func _draw_dashed_line(a: Vector2, b: Vector2, col: Color, width: float, dash: float, gap: float) -> void:
		var delta: Vector2 = b - a
		var total: float = delta.length()
		if total < 1.0:
			return
		var dir: Vector2 = delta / total
		var pos: float = 0.0
		while pos < total:
			var end_p: float = minf(total, pos + dash)
			draw_line(a + dir * pos, a + dir * end_p, col, width, true)
			pos += dash + gap

	func _draw_dashed_ellipse(center: Vector2, rx: float, ry: float, col: Color, width: float) -> void:
		var segs: int = 40
		for i in range(0, segs, 2):
			var a0: float = TAU * float(i) / float(segs)
			var a1: float = TAU * float(i + 1) / float(segs)
			draw_line(center + Vector2(cos(a0) * rx, sin(a0) * ry), center + Vector2(cos(a1) * rx, sin(a1) * ry), col, width, true)


## 迷你耐久／帆力實體條（精簡純圖示卡片專用，高對比零字樣）。
class MiniMeterBar extends Control:
	var pct: int = 100
	var fill_color: Color = Color("#3B6E5C")
	var bg_color: Color = Color("#3A312B")

	func set_pct(p: int, col: Color) -> void:
		pct = clampi(p, 0, 100)
		fill_color = col
		queue_redraw()

	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), bg_color, true)
		var fw: float = maxf(0.0, (size.x - 2.0) * float(pct) / 100.0)
		if fw > 0.0:
			draw_rect(Rect2(1.0, 1.0, fw, size.y - 2.0), fill_color, true)
		draw_rect(Rect2(Vector2.ZERO, size), Color("#6E5229"), false, 1.0)


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _build_ui() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	_backdrop = ColorRect.new()
	_backdrop.name = "NavalCombatBackdrop"
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = UIMotion.BACKDROP_COLOR
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.add_to_group("ui_decorative")
	add_child(_backdrop)

	var rcfg: Dictionary = _assets.modal_rect_cfg_by_prefix("naval_combat_modal")
	var top_h: int = _assets.hud_topbar_height()
	var fx: float = float(int(rcfg["x"]))
	var fy: float = float(maxi(4, int(rcfg["y"]) - top_h))
	var fw: float = float(int(rcfg["w"]))
	var fh: float = float(int(rcfg["h"]))

	_frame_panel = PanelContainer.new()
	_frame_panel.name = "NavalCombatFrame"
	_frame_panel.anchor_left = 0.0
	_frame_panel.anchor_top = 0.0
	_frame_panel.anchor_right = 0.0
	_frame_panel.anchor_bottom = 0.0
	_frame_panel.offset_left = fx
	_frame_panel.offset_top = fy
	_frame_panel.offset_right = fx + fw
	_frame_panel.offset_bottom = fy + fh
	_frame_panel.clip_contents = true
	_frame_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_frame_panel)
	add_child(_frame_panel)

	var root_vb := VBoxContainer.new()
	root_vb.name = "NavalCombatRootVBox"
	root_vb.add_theme_constant_override("separation", 6)
	_frame_panel.add_child(root_vb)

	_plaque = UIPlaqueHeader.new()
	_plaque.setup(_assets, _tb, "海戰實景", "", true, false)
	_plaque.close_requested.connect(close_modal)
	root_vb.add_child(_plaque)
	var btn_close: Button = _plaque.get_close_button()
	if btn_close != null:
		btn_close.name = "BtnCloseNavalCombat"
		btn_close.tooltip_text = "關閉"

	# 100% 全海面舞台容器
	_sea_stage = Control.new()
	_sea_stage.name = "NavalSeaStage"
	_sea_stage.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_sea_stage.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_sea_stage.clip_contents = true
	_sea_stage.mouse_filter = Control.MOUSE_FILTER_STOP
	_sea_stage.gui_input.connect(_on_stage_gui_input)
	_sea_stage.resized.connect(_on_stage_resized)
	root_vb.add_child(_sea_stage)

	# 1) 底層石青工筆海面
	_sea_base_rect = TextureRect.new()
	_sea_base_rect.name = "SeaBaseTile"
	_sea_base_rect.texture = _assets.get_texture("Naval_Sea_Base_Tile")
	_sea_base_rect.stretch_mode = TextureRect.STRETCH_TILE
	_sea_base_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_sea_base_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_sea_base_rect.add_to_group("ui_decorative")
	_sea_stage.add_child(_sea_base_rect)

	# 2) 中層浪沫差速疊紋
	_sea_foam_rect = TextureRect.new()
	_sea_foam_rect.name = "SeaFoamTile"
	_sea_foam_rect.texture = _assets.get_texture("Naval_Sea_Foam_Overlay_Tile")
	_sea_foam_rect.stretch_mode = TextureRect.STRETCH_TILE
	_sea_foam_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_sea_foam_rect.modulate = Color(1.0, 1.0, 1.0, 0.42)
	_sea_foam_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_sea_foam_rect.add_to_group("ui_decorative")
	_sea_stage.add_child(_sea_foam_rect)

	# 3) 頂層暖光暗角、撤退虛線與測距虛線
	_sea_overlay = SeaOverlay.new()
	_sea_overlay.name = "SeaOverlay"
	_sea_overlay.font = _tb.bold_font()
	_sea_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_sea_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_sea_overlay.add_to_group("ui_decorative")
	_sea_stage.add_child(_sea_overlay)

	# 分層船模層
	_ships_layer = Control.new()
	_ships_layer.name = "ShipsLayer"
	_ships_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_ships_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_sea_stage.add_child(_ships_layer)

	# 落海水柱特效層
	_fx_layer = Control.new()
	_fx_layer.name = "StageFxLayer"
	_fx_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_fx_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fx_layer.add_to_group("ui_decorative")
	_sea_stage.add_child(_fx_layer)

	# 隨船純圖示浮動參數卡層
	_cards_layer = Control.new()
	_cards_layer.name = "CardsLayer"
	_cards_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_cards_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_sea_stage.add_child(_cards_layer)

	# 展開式純圖示指令盤層
	_palettes_layer = Control.new()
	_palettes_layer.name = "PalettesLayer"
	_palettes_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_palettes_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_sea_stage.add_child(_palettes_layer)

	# 空態提示銘牌
	_empty_placard = PanelContainer.new()
	_empty_placard.name = "EmptySeaPlacard"
	_empty_placard.custom_minimum_size = Vector2(float(EMPTY_CARD_W_PX), float(EMPTY_CARD_H_PX))
	_tb.style_parchment_panel(_empty_placard)
	_empty_placard.visible = false
	_sea_stage.add_child(_empty_placard)
	var empty_vb := VBoxContainer.new()
	empty_vb.name = "EmptySeaVBox"
	empty_vb.alignment = BoxContainer.ALIGNMENT_CENTER
	empty_vb.add_theme_constant_override("separation", 10)
	empty_vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_empty_placard.add_child(empty_vb)
	var empty_ico := TextureRect.new()
	empty_ico.name = "EmptySeaCompassVignette"
	empty_ico.texture = _assets.get_texture("UI_Empty_Vignette_CalmCompass")
	empty_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	empty_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	empty_ico.custom_minimum_size = Vector2(136.0, 136.0)
	empty_ico.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	empty_ico.mouse_filter = Control.MOUSE_FILTER_IGNORE
	empty_ico.add_to_group("ui_decorative")
	empty_vb.add_child(empty_ico)
	var empty_lbl: Label = Kit.make_label("海域靜平，尚無進行中之海戰", 16, Kit.INK_DARK, _tb, true)
	empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	empty_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	empty_vb.add_child(empty_lbl)

	_build_top_left_toolbar()
	_build_bottom_left_escaped_badge()
	_build_bottom_right_battle_log()
	_layout_sea_tiles()


func _build_top_left_toolbar() -> void:
	_toolbar_panel = PanelContainer.new()
	_toolbar_panel.name = "NavalToolbarPanel"
	_toolbar_panel.position = Vector2(14.0, 12.0)
	_toolbar_panel.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, Color(0.95, 0.91, 0.82, 0.94)))
	_sea_stage.add_child(_toolbar_panel)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 8)
	_toolbar_panel.add_child(hb)

	# 全隊同步
	_btn_sync = _make_icon_tool_button("BtnFleetSyncToggle", "UI_Icon_Naval_SyncFleet", "全隊同步戰術與彈種", false)
	_btn_sync.toggle_mode = true
	_btn_sync.pressed.connect(func() -> void:
		if _sync_popup != null:
			_sync_popup.visible = _btn_sync.button_pressed
	)
	hb.add_child(_btn_sync)

	# 軍械桶 + 現有/上限純整數
	var arm_chip := PanelContainer.new()
	arm_chip.name = "ArmoryChip"
	arm_chip.tooltip_text = "本隊剩餘軍械點與上限"
	arm_chip.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 4, Color(0.92, 0.86, 0.74, 0.95)))
	var arm_hb := HBoxContainer.new()
	arm_hb.add_theme_constant_override("separation", 5)
	arm_chip.add_child(arm_hb)
	arm_hb.add_child(Kit.icon_rect(_assets, "UI_Icon_Naval_Armory", 22))
	_armory_lbl = Kit.make_label("0（0）", 14, Kit.INK_DARK, _tb, true)
	_armory_lbl.name = "CombatArmoryLabel"
	_tb.apply_numeric_font(_armory_lbl)
	arm_hb.add_child(_armory_lbl)
	hb.add_child(arm_chip)

	# 自動代管
	_btn_auto = _make_icon_tool_button("BtnCombatAutoDelegate", "UI_Icon_Naval_AutoPilot", "自動代管本場戰術", false)
	_btn_auto.toggle_mode = true
	_btn_auto.pressed.connect(_on_auto_pressed)
	hb.add_child(_btn_auto)

	# 破財議和
	_btn_ransom = _make_icon_tool_button("BtnCombatRansom", "UI_Icon_Naval_Negotiate", "全隊破財議和止損", true)
	_btn_ransom.pressed.connect(_on_ransom_pressed)
	hb.add_child(_btn_ransom)

	# 收合為小浮牌
	_btn_collapse = _make_icon_tool_button("BtnCombatCollapse", "UI_Icon_Naval_Collapse", "收合戰場為浮動標記", false)
	_btn_collapse.pressed.connect(_on_collapse_pressed)
	hb.add_child(_btn_collapse)

	# 獨立 4 段戰術倍速切換列（與大地圖時間軸完全解耦，字級 14px）
	var sep := VSeparator.new()
	sep.modulate = Color(0.45, 0.34, 0.20, 0.55)
	sep.add_to_group("ui_decorative")
	hb.add_child(sep)

	var spd_box := HBoxContainer.new()
	spd_box.name = "TacticalSpeedBar"
	spd_box.add_theme_constant_override("separation", 4)
	hb.add_child(spd_box)
	_speed_btns.clear()
	for sd_v in SPEED_DEFS:
		var sd: Dictionary = sd_v
		var scode: int = int(sd["code"])
		var sbtn := Button.new()
		sbtn.name = "BtnCombatSpeed_%d" % scode
		sbtn.text = String(sd["label"])
		sbtn.tooltip_text = String(sd["tip"])
		sbtn.custom_minimum_size = Vector2(float(SPEED_BTN_W_PX), float(SPEED_BTN_H_PX))
		sbtn.add_theme_font_override("font", _tb.bold_font())
		sbtn.add_theme_font_size_override("font_size", SPEED_BTN_FS_PX)
		sbtn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		sbtn.pressed.connect(func() -> void: set_tactical_speed(scode))
		Kit.attach_feedback(sbtn)
		spd_box.add_child(sbtn)
		_speed_btns[scode] = sbtn
	_sync_speed_buttons()

	# 隱藏式戰術距離摘要標籤（供相容 get_controls）
	_info_lbl = Kit.make_label("", 12, Kit.INK_DARK, _tb, true)
	_info_lbl.name = "CombatInfoLabel"
	_info_lbl.visible = false
	hb.add_child(_info_lbl)

	# 全隊同步展開浮盤（常駐於節點樹，點擊工具列開關）
	_sync_popup = PanelContainer.new()
	_sync_popup.name = "FleetSyncPopup"
	_sync_popup.position = Vector2(14.0, 74.0)
	_sync_popup.visible = false
	_sync_popup.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 8, CARD_PARCHMENT_TINT))
	_sea_stage.add_child(_sync_popup)
	var svb := VBoxContainer.new()
	svb.add_theme_constant_override("separation", 6)
	_sync_popup.add_child(svb)
	var o_row := HBoxContainer.new()
	o_row.add_theme_constant_override("separation", 6)
	svb.add_child(o_row)
	for od_v in ORDER_DEFS:
		var od: Dictionary = od_v
		var code: String = String(od["code"])
		var ob: Button = _make_palette_icon_button("BtnFleetOrder_%s" % code, String(od["icon"]), "全隊：" + String(od["tip"]))
		ob.pressed.connect(func() -> void: _on_fleet_order(code))
		o_row.add_child(ob)
		_fleet_order_btns[code] = ob
	var a_row := HBoxContainer.new()
	a_row.add_theme_constant_override("separation", 6)
	svb.add_child(a_row)
	for ad_v in AMMO_DEFS:
		var ad: Dictionary = ad_v
		var code2: String = String(ad["code"])
		var ab: Button = _make_palette_icon_button("BtnFleetAmmo_%s" % code2, String(ad["icon"]), "全隊：" + String(ad["tip"]))
		ab.pressed.connect(func() -> void: _on_fleet_ammo(code2))
		a_row.add_child(ab)
		_fleet_ammo_btns[code2] = ab


func _build_bottom_left_escaped_badge() -> void:
	_escaped_badge = PanelContainer.new()
	_escaped_badge.name = "EscapedStandbyBadge"
	_escaped_badge.visible = false
	_escaped_badge.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(10, 6, CARD_PARCHMENT_TINT))
	_sea_stage.add_child(_escaped_badge)
	_escaped_lbl = Kit.make_label("", 13, Kit.INK_DARK, _tb, true)
	_escaped_badge.add_child(_escaped_lbl)


func _build_bottom_right_battle_log() -> void:
	_log_panel = PanelContainer.new()
	_log_panel.name = "BattleLogPanel"
	_log_panel.custom_minimum_size = Vector2(float(LOG_W_PX), float(LOG_H_PX))
	_log_panel.size = Vector2(float(LOG_W_PX), float(LOG_H_PX))
	_tb.style_ebony_plaque_banner(_log_panel, 12, 10)
	_sea_stage.add_child(_log_panel)

	var mc := MarginContainer.new()
	mc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mc.add_theme_constant_override("margin_right", SCROLL_GUTTER_PX)
	_log_panel.add_child(mc)

	_log_rtl = RichTextLabel.new()
	_log_rtl.name = "LiveBattleLog"
	_log_rtl.bbcode_enabled = true
	_log_rtl.scroll_active = true
	_log_rtl.scroll_following = true
	_log_rtl.fit_content = false
	_log_rtl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_log_rtl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_log_rtl.add_theme_font_override("normal_font", _tb.body_font())
	_log_rtl.add_theme_font_override("bold_font", _tb.bold_font())
	_log_rtl.add_theme_font_size_override("normal_font_size", 13)
	_log_rtl.add_theme_font_size_override("bold_font_size", 13)
	_log_rtl.add_theme_font_size_override("font_size", 13)
	_log_rtl.add_theme_color_override("default_color", Color(LOG_TEXT_IVORY))
	_log_rtl.add_theme_color_override("font_color", Color(LOG_TEXT_IVORY))
	mc.add_child(_log_rtl)


func _make_icon_tool_button(node_name: String, icon_key: String, tip: String, danger: bool) -> Button:
	var btn := Button.new()
	btn.name = node_name
	btn.text = ""
	btn.tooltip_text = tip
	btn.custom_minimum_size = Vector2(float(TOOLBAR_BTN_PX), float(TOOLBAR_BTN_PX))
	btn.icon = _assets.get_scaled_icon_texture(icon_key, 24)
	btn.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	if danger:
		_tb.style_compact_danger_button(btn, [4, 4])
	else:
		_tb.style_compact_secondary_button(btn, [4, 4])
	Kit.attach_feedback(btn)
	return btn


func _make_palette_icon_button(node_name: String, icon_key: String, tip: String) -> Button:
	var btn := Button.new()
	btn.name = node_name
	btn.text = ""
	btn.tooltip_text = tip
	btn.custom_minimum_size = Vector2(36.0, 34.0)
	btn.icon = _assets.get_scaled_icon_texture(icon_key, CMD_ICON_PX)
	btn.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_tb.style_compact_inactive_subtab(btn)
	Kit.attach_feedback(btn)
	return btn


func _on_stage_resized() -> void:
	_layout_sea_tiles()
	_layout_corner_widgets()
	if not _last_view.is_empty():
		_layout_ships_and_cards(_last_view)


func _layout_sea_tiles() -> void:
	if _sea_stage == null:
		return
	var w: float = _sea_stage.size.x if _sea_stage.size.x > 10.0 else 1420.0
	var h: float = _sea_stage.size.y if _sea_stage.size.y > 10.0 else 840.0
	var pad: float = 1024.0
	if _sea_base_rect != null:
		_sea_base_rect.size = Vector2(w + pad, h + pad)
		_sea_base_rect.position = Vector2(-fmod(_sea_scroll_t * 14.0, 512.0), -fmod(_sea_scroll_t * 8.0, 512.0))
	if _sea_foam_rect != null:
		_sea_foam_rect.size = Vector2(w + pad, h + pad)
		_sea_foam_rect.position = Vector2(-fmod(_sea_scroll_t * 14.0 * 1.35, 512.0), -fmod(_sea_scroll_t * 8.0 * 1.35, 512.0))
	_layout_corner_widgets()


func _layout_corner_widgets() -> void:
	if _sea_stage == null:
		return
	var w: float = _sea_stage.size.x if _sea_stage.size.x > 10.0 else 1420.0
	var h: float = _sea_stage.size.y if _sea_stage.size.y > 10.0 else 840.0
	if _log_panel != null:
		_log_panel.size = Vector2(float(LOG_W_PX), float(LOG_H_PX))
		_log_panel.position = Vector2(w - float(LOG_W_PX) - 14.0, h - float(LOG_H_PX) - 14.0)
	if _escaped_badge != null:
		_escaped_badge.position = Vector2(14.0, h - 46.0)
	if _empty_placard != null:
		_empty_placard.position = Vector2((w - float(EMPTY_CARD_W_PX)) * 0.5, (h - float(EMPTY_CARD_H_PX)) * 0.5)


func set_tactical_speed(spd: int) -> void:
	_tactical_speed = clampi(spd, 0, 3)
	_tactical_accum_ms = 0
	_sync_speed_buttons()


func tactical_speed() -> int:
	return _tactical_speed


func _sync_speed_buttons() -> void:
	for sc_v in _speed_btns.keys():
		var sc: int = int(sc_v)
		var btn: Button = _speed_btns[sc_v] as Button
		if btn == null:
			continue
		if sc == _tactical_speed:
			_tb.style_compact_active_subtab(btn)
		else:
			_tb.style_compact_inactive_subtab(btn)


func _step_tactical_clock(delta_ms: int) -> void:
	if _tactical_speed <= 0 or _battle_id.is_empty() or _session == null:
		return
	var interval_ms: int = int(_speed_intervals_ms.get(str(_tactical_speed), 0))
	if interval_ms <= 0:
		return
	_tactical_accum_ms += maxi(0, delta_ms)
	if _tactical_accum_ms < interval_ms:
		return
	_tactical_accum_ms = mini(_tactical_accum_ms - interval_ms, interval_ms)
	var res: Dictionary = _session.step_combat_tick(_battle_id)
	if not bool(res.get("ok", false)) or bool(res.get("resolved", false)):
		_tactical_speed = 0
		_tactical_accum_ms = 0
		_sync_speed_buttons()
		refresh()
		world_state_mutated.emit("海戰已分勝負，可至商行訊息匣查閱戰報")
		return
	refresh()
	world_state_mutated.emit("海戰推進一拍")


func _process(delta: float) -> void:
	if not visible:
		return
	if UIMotion.is_instant():
		_sea_scroll_t = 0.0
		if _sea_foam_rect != null:
			_sea_foam_rect.modulate.a = 0.42
		_layout_sea_tiles()
		return
	_sea_scroll_t += delta
	if _sea_foam_rect != null:
		_sea_foam_rect.modulate.a = 0.50 + sin(_sea_scroll_t * 0.85) * 0.22
	_layout_sea_tiles()
	_step_tactical_clock(int(round(delta * 1000.0)))


# ── 外部 API ────────────────────────────────────────────────────────────────

func open_modal(battle_id: String = "") -> void:
	if not battle_id.is_empty():
		_session.set_combat_focus_battle(battle_id)
	_battle_id = _session.combat_focus_battle_id()
	_session.set_combat_collapsed(false)
	_speed_intervals_ms = _session.naval_combat_speed_intervals_ms()
	_tactical_speed = 0
	_tactical_accum_ms = 0
	_sync_speed_buttons()
	_last_audio_round = -1
	_last_fx_round = -1
	_last_hull_pcts.clear()
	_last_sail_pcts.clear()
	_last_log_sig = ""
	_was_boarding_range = false
	_selected_ship_id = ""
	_hovered_ship_id = ""
	_targeting_mode = false
	if _sync_popup != null:
		_sync_popup.visible = false
	if _btn_sync != null:
		_btn_sync.button_pressed = false
	visible = true
	refresh()
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())
	AudioSvc.enter_naval_combat_overlay_static()


func close_modal() -> void:
	if not visible:
		return
	_tactical_speed = 0
	_tactical_accum_ms = 0
	_sync_speed_buttons()
	_selected_ship_id = ""
	_targeting_mode = false
	AudioSvc.exit_naval_combat_overlay_static()
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit()
	, UIMotion.is_instant())


func current_battle_id() -> String:
	return _battle_id


func _on_collapse_pressed() -> void:
	_session.set_combat_collapsed(true)
	close_modal()


func _on_stage_gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
		_selected_ship_id = ""
		_targeting_mode = false
		if _sync_popup != null and _sync_popup.visible:
			_sync_popup.visible = false
			if _btn_sync != null:
				_btn_sync.button_pressed = false
		_sync_palettes_and_highlights()


# ── 指令 ────────────────────────────────────────────────────────────────────

func _on_order_pressed(ship_id: String, code: String) -> void:
	if _session.naval_combat_set_ship_order(_battle_id, ship_id, code):
		if code == "board":
			AudioSvc.play_sfx_static("SFX_Combat_Board")
			_selected_ship_id = ship_id
			_targeting_mode = true
		else:
			_targeting_mode = false
		refresh()
		world_state_mutated.emit("已調整該船指令")


func _on_ammo_pressed(ship_id: String, code: String) -> void:
	if _session.naval_combat_set_ship_ammo(_battle_id, ship_id, code):
		_selected_ship_id = ship_id
		_targeting_mode = true
		refresh()
		world_state_mutated.emit("已切換該船彈種，請點選敵艦鎖定目標")


func _on_fleet_order(code: String) -> void:
	if _session.naval_combat_set_fleet_order(_battle_id, code) > 0:
		if code == "board":
			AudioSvc.play_sfx_static("SFX_Combat_Board")
		refresh()
		world_state_mutated.emit("已同步全隊指令")


func _on_fleet_ammo(code: String) -> void:
	if _session.naval_combat_set_fleet_ammo(_battle_id, code) > 0:
		refresh()
		world_state_mutated.emit("已同步全隊彈種")


func _on_auto_pressed() -> void:
	_session.naval_combat_set_auto_delegate(_battle_id, _btn_auto.button_pressed)
	refresh()


func _on_ransom_pressed() -> void:
	if _session.naval_combat_request_ransom(_battle_id):
		refresh()
		world_state_mutated.emit("已請求破財議和")


func _is_ship_flagged(ship_id: String, list_key: String, flag_key: String) -> bool:
	for sv in (_last_view.get(list_key, []) as Array):
		var sd: Dictionary = sv as Dictionary
		if String(sd.get("ship_id", "")) == ship_id:
			return bool(sd.get(flag_key, false))
	return false


func _on_player_ship_clicked(ship_id: String) -> void:
	if _is_ship_flagged(ship_id, "player_ships", "is_derelict"):
		return
	if _selected_ship_id == ship_id and not _targeting_mode:
		_selected_ship_id = ""
		_targeting_mode = false
	else:
		_selected_ship_id = ship_id
		_targeting_mode = false
	_sync_palettes_and_highlights()


func _on_enemy_ship_clicked(enemy_ship_id: String) -> void:
	if _is_ship_flagged(enemy_ship_id, "enemy_ships", "is_surrendered"):
		return
	if _targeting_mode and not _selected_ship_id.is_empty():
		if _session.naval_combat_set_ship_target(_battle_id, _selected_ship_id, enemy_ship_id):
			_targeting_mode = false
			_selected_ship_id = ""
			refresh()
			world_state_mutated.emit("已鎖定目標敵艦")
	elif not _selected_ship_id.is_empty():
		# 選中我方船後直接點敵艦亦允許快速鎖定
		if _session.naval_combat_set_ship_target(_battle_id, _selected_ship_id, enemy_ship_id):
			_targeting_mode = false
			refresh()
			world_state_mutated.emit("已鎖定目標敵艦")


# ── 刷新（M7-3：以 ship_id 為鍵池化原地更新） ───────────────────────────────

func refresh() -> void:
	if not visible or _session == null:
		return
	var v: Dictionary = _session.naval_combat_view(_battle_id)
	if not bool(v.get("ok", false)):
		var alt: String = _session.combat_focus_battle_id()
		if not alt.is_empty() and alt != _battle_id:
			_battle_id = alt
			v = _session.naval_combat_view(_battle_id)
	_last_view = v
	if not bool(v.get("ok", false)):
		if not _battle_id.is_empty():
			_battle_id = ""
			close_modal()
			return
		_plaque.set_title("海戰實景", "海域靜待接戰")
		_info_lbl.text = "目前無進行中之海戰"
		_armory_lbl.text = "0（0）"
		_sea_overlay.view = {}
		_sea_overlay.queue_redraw()
		_empty_placard.visible = true
		_log_panel.visible = false
		_escaped_badge.visible = false
		_toolbar_panel.visible = false
		_sync_popup.visible = false
		_clear_dead_entities({}, {})
		return

	_empty_placard.visible = false
	_toolbar_panel.visible = true
	_log_panel.visible = true

	var cur_round: int = int(v["rounds"])
	var max_rounds: int = int(v.get("max_rounds", 96))
	_plaque.set_title("海戰實景", "%s　第 %d 刻（限 %d）" % [String(v["location_label"]), cur_round, max_rounds])
	var dist: int = int(v["nearest_distance"])
	_info_lbl.text = "第 %d 刻　最近海距 %d 海丈" % [cur_round, maxi(0, dist)]
	_armory_lbl.text = "%d（%d）" % [int(v["armory_pts"]), int(v["armory_cap"])]
	_btn_auto.set_pressed_no_signal(bool(v["auto_delegate"]))
	Kit.set_btn_enabled(_btn_ransom, not bool(v["ransom_pending"]), "已提出議和")

	_sync_audio(v)
	_sync_ship_pools(v)
	_layout_ships_and_cards(v)
	_sync_escaped_badge(v)
	_sync_battle_log(v)
	_sync_fx_events(v)
	_sync_palettes_and_highlights()


func _sync_audio(v: Dictionary) -> void:
	var cur_round: int = int(v.get("rounds", 0))
	var dist: int = int(v.get("nearest_distance", -1))
	var is_boarding: bool = (dist >= 0 and dist <= BOARDING_DIST_MAX)
	if _last_audio_round >= 0 and cur_round != _last_audio_round:
		var any_hull_drop: bool = false
		var any_sail_drop: bool = false
		for sv in (v.get("player_ships", []) as Array) + (v.get("enemy_ships", []) as Array):
			var sd: Dictionary = sv
			var sid: String = String(sd.get("ship_id", ""))
			var hp: int = int(sd.get("hull_pct", 100))
			var sp: int = int(sd.get("sail_pct", 100))
			if _last_hull_pcts.has(sid) and hp < int(_last_hull_pcts[sid]):
				any_hull_drop = true
			if _last_sail_pcts.has(sid) and sp < int(_last_sail_pcts[sid]):
				any_sail_drop = true
		if any_hull_drop:
			AudioSvc.play_sfx_static("SFX_Combat_Cannon")
		if any_sail_drop:
			AudioSvc.play_sfx_static("SFX_Combat_SailTear")
		if is_boarding and not _was_boarding_range:
			AudioSvc.play_sfx_static("SFX_Combat_Board")
	_last_audio_round = cur_round
	_was_boarding_range = is_boarding
	for sv2 in (v.get("player_ships", []) as Array) + (v.get("enemy_ships", []) as Array):
		var sd2: Dictionary = sv2
		var sid2: String = String(sd2.get("ship_id", ""))
		_last_hull_pcts[sid2] = int(sd2.get("hull_pct", 100))
		_last_sail_pcts[sid2] = int(sd2.get("sail_pct", 100))


func _sync_ship_pools(v: Dictionary) -> void:
	var ps: Array = v.get("player_ships", []) as Array
	var es: Array = v.get("enemy_ships", []) as Array
	var live_p: Dictionary = {}
	var live_e: Dictionary = {}

	for s_v in ps:
		var s: Dictionary = s_v
		var sid: String = String(s["ship_id"])
		live_p[sid] = true
		if not _cards.has(sid):
			_cards[sid] = _create_player_entity(sid)
		_update_ship_card(_cards[sid] as Dictionary, s, true)

	for e_v in es:
		var e: Dictionary = e_v
		var esid: String = String(e["ship_id"])
		live_e[esid] = true
		if not _enemy_rows.has(esid):
			_enemy_rows[esid] = _create_enemy_entity(esid)
		_update_ship_card(_enemy_rows[esid] as Dictionary, e, false)

	_clear_dead_entities(live_p, live_e)
	if not _selected_ship_id.is_empty() and not live_p.has(_selected_ship_id):
		_selected_ship_id = ""
		_targeting_mode = false


func _clear_dead_entities(live_p: Dictionary, live_e: Dictionary) -> void:
	for sid_v in _cards.keys().duplicate():
		var sid: String = String(sid_v)
		if not live_p.has(sid):
			var cd: Dictionary = _cards[sid] as Dictionary
			for k in ["root", "palette", "sprite", "derelict_badge"]:
				var n: Node = cd.get(k, null) as Node
				if n != null and is_instance_valid(n):
					n.queue_free()
			_cards.erase(sid)
			_ship_sprites.erase(sid)
	for esid_v in _enemy_rows.keys().duplicate():
		var esid: String = String(esid_v)
		if not live_e.has(esid):
			var ed: Dictionary = _enemy_rows[esid] as Dictionary
			for k2 in ["root", "sprite", "white_flag"]:
				var n2: Node = ed.get(k2, null) as Node
				if n2 != null and is_instance_valid(n2):
					n2.queue_free()
			_enemy_rows.erase(esid)
			_ship_sprites.erase(esid)


func _build_param_card_nodes(sid: String, is_player: bool) -> Dictionary:
	var root := PanelContainer.new()
	root.name = "ShipCard_%s" % sid
	root.custom_minimum_size = Vector2(float(CARD_W_PX), float(CARD_H_PX))
	root.size = Vector2(float(CARD_W_PX), float(CARD_H_PX))
	root.mouse_filter = Control.MOUSE_FILTER_STOP
	var plate_key: String = "UI_Card_Naval_Ship_Player" if is_player else "UI_Card_Naval_Ship_Enemy"
	var sb: StyleBoxTexture = _assets.build_configured_stylebox(plate_key, [11, 11, 7, 7])
	root.add_theme_stylebox_override("panel", sb)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(vb)

	# 第 1 行：耐久 + 帆力（純圖示＋迷你條＋整數）
	var r1 := HBoxContainer.new()
	r1.add_theme_constant_override("separation", 4)
	r1.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_child(r1)
	r1.add_child(Kit.icon_rect(_assets, "UI_Icon_Naval_Hull", STAT_ICON_PX))
	var hull_bar := MiniMeterBar.new()
	hull_bar.custom_minimum_size = Vector2(float(MINI_BAR_W_PX), float(MINI_BAR_H_PX))
	hull_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hull_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	r1.add_child(hull_bar)
	var hull_lbl: Label = Kit.make_label("", 12, Kit.INK_DARK, _tb, true)
	hull_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tb.apply_numeric_font(hull_lbl)
	r1.add_child(hull_lbl)

	var r1_sp := Control.new()
	r1_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	r1_sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	r1.add_child(r1_sp)

	r1.add_child(Kit.icon_rect(_assets, "UI_Icon_Naval_Sail", STAT_ICON_PX))
	var sail_bar := MiniMeterBar.new()
	sail_bar.custom_minimum_size = Vector2(float(MINI_BAR_W_PX), float(MINI_BAR_H_PX))
	sail_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	sail_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	r1.add_child(sail_bar)
	var sail_lbl: Label = Kit.make_label("", 12, Kit.INK_DARK, _tb, true)
	sail_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tb.apply_numeric_font(sail_lbl)
	r1.add_child(sail_lbl)

	# 第 2 行：水手 + 火炮 + 戰術圖示 + 彈種圖示
	var r2 := HBoxContainer.new()
	r2.add_theme_constant_override("separation", 4)
	r2.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_child(r2)
	r2.add_child(Kit.icon_rect(_assets, "UI_Icon_Naval_Crew", STAT_ICON_PX))
	var crew_lbl: Label = Kit.make_label("", 12, Kit.INK_DARK, _tb)
	crew_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tb.apply_numeric_font(crew_lbl)
	r2.add_child(crew_lbl)
	var c_ico: TextureRect = Kit.icon_rect(_assets, "UI_Icon_Naval_Cannon", STAT_ICON_PX)
	r2.add_child(c_ico)
	var cannon_lbl: Label = Kit.make_label("", 12, Kit.INK_DARK, _tb)
	cannon_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tb.apply_numeric_font(cannon_lbl)
	r2.add_child(cannon_lbl)
	var r2_sp := Control.new()
	r2_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	r2_sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	r2.add_child(r2_sp)
	var ord_ico: TextureRect = Kit.icon_rect(_assets, "UI_Icon_Order_Skirmish", 16)
	r2.add_child(ord_ico)
	var ammo_ico: TextureRect = Kit.icon_rect(_assets, "UI_Icon_Ammo_Solid", 16)
	r2.add_child(ammo_ico)

	return {
		"root": root,
		"hull_bar": hull_bar,
		"hull_lbl": hull_lbl,
		"sail_bar": sail_bar,
		"sail_lbl": sail_lbl,
		"crew_lbl": crew_lbl,
		"cannon_ico": c_ico,
		"cannon_lbl": cannon_lbl,
		"ord_ico": ord_ico,
		"ammo_ico": ammo_ico,
	}


func _create_player_entity(sid: String) -> Dictionary:
	var sprite := LayeredShipSprite.new()
	sprite.name = "ShipSprite_%s" % sid
	sprite.mouse_filter = Control.MOUSE_FILTER_STOP
	sprite.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and ev.pressed and (ev as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			_on_player_ship_clicked(sid)
			sprite.accept_event()
	)
	sprite.mouse_entered.connect(func() -> void:
		_hovered_ship_id = sid
		_sync_overlay_focus()
	)
	sprite.mouse_exited.connect(func() -> void:
		if _hovered_ship_id == sid:
			_hovered_ship_id = ""
			_sync_overlay_focus()
	)
	_ships_layer.add_child(sprite)
	_ship_sprites[sid] = sprite

	var parts: Dictionary = _build_param_card_nodes(sid, true)
	var card_root: PanelContainer = parts["root"] as PanelContainer
	card_root.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and ev.pressed and (ev as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			_on_player_ship_clicked(sid)
			card_root.accept_event()
	)
	card_root.mouse_entered.connect(func() -> void:
		_hovered_ship_id = sid
		_sync_overlay_focus()
	)
	card_root.mouse_exited.connect(func() -> void:
		if _hovered_ship_id == sid:
			_hovered_ship_id = ""
			_sync_overlay_focus()
	)
	_cards_layer.add_child(card_root)

	# 雙排純圖示指令盤（常駐於節點樹，按鈕實例跨 Tick 不拆毀）
	var pal := PanelContainer.new()
	pal.name = "CommandPalette_%s" % sid
	pal.visible = false
	pal.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(6, 5, CARD_PARCHMENT_TINT))
	_palettes_layer.add_child(pal)
	var pvb := VBoxContainer.new()
	pvb.add_theme_constant_override("separation", 4)
	pal.add_child(pvb)
	var o_row := HBoxContainer.new()
	o_row.add_theme_constant_override("separation", 4)
	pvb.add_child(o_row)
	var order_btns: Dictionary = {}
	for od_v in ORDER_DEFS:
		var od: Dictionary = od_v
		var code: String = String(od["code"])
		var ob: Button = _make_palette_icon_button("BtnOrder_%s_%s" % [sid, code], String(od["icon"]), String(od["tip"]))
		ob.pressed.connect(func() -> void: _on_order_pressed(sid, code))
		o_row.add_child(ob)
		order_btns[code] = ob
	var a_row := HBoxContainer.new()
	a_row.add_theme_constant_override("separation", 4)
	pvb.add_child(a_row)
	var ammo_btns: Dictionary = {}
	for ad_v in AMMO_DEFS:
		var ad: Dictionary = ad_v
		var code2: String = String(ad["code"])
		var ab: Button = _make_palette_icon_button("BtnAmmo_%s_%s" % [sid, code2], String(ad["icon"]), String(ad["tip"]))
		ab.pressed.connect(func() -> void: _on_ammo_pressed(sid, code2))
		a_row.add_child(ab)
		ammo_btns[code2] = ab

	var derelict_badge := PanelContainer.new()
	derelict_badge.name = "DerelictBadge_%s" % sid
	derelict_badge.visible = false
	derelict_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	derelict_badge.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(8, 3, Color(0.92, 0.89, 0.84, 0.92)))
	var d_lbl: Label = Kit.make_label("失控漂流", 12, Kit.INK_DARK, _tb, true)
	d_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	derelict_badge.add_child(d_lbl)
	_cards_layer.add_child(derelict_badge)

	parts["sprite"] = sprite
	parts["palette"] = pal
	parts["derelict_badge"] = derelict_badge
	parts["ammo_row"] = a_row
	parts["order_btns"] = order_btns
	parts["ammo_btns"] = ammo_btns
	parts["last_order"] = ""
	parts["last_ammo"] = ""
	return parts


func _create_enemy_entity(sid: String) -> Dictionary:
	var sprite := LayeredShipSprite.new()
	sprite.name = "EnemySprite_%s" % sid
	sprite.mouse_filter = Control.MOUSE_FILTER_STOP
	sprite.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and ev.pressed and (ev as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			_on_enemy_ship_clicked(sid)
			sprite.accept_event()
	)
	_ships_layer.add_child(sprite)
	_ship_sprites[sid] = sprite

	var white_flag := TextureRect.new()
	white_flag.name = "WhiteFlag_%s" % sid
	white_flag.texture = _assets.get_texture("UI_Naval_WhiteFlag")
	white_flag.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	white_flag.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	white_flag.size = Vector2(float(WHITE_FLAG_PX), float(WHITE_FLAG_PX))
	white_flag.visible = false
	white_flag.mouse_filter = Control.MOUSE_FILTER_IGNORE
	white_flag.add_to_group("ui_decorative")
	_ships_layer.add_child(white_flag)

	var parts: Dictionary = _build_param_card_nodes(sid, false)
	var card_root: PanelContainer = parts["root"] as PanelContainer
	card_root.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and ev.pressed and (ev as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			_on_enemy_ship_clicked(sid)
			card_root.accept_event()
	)
	_cards_layer.add_child(card_root)
	parts["sprite"] = sprite
	parts["white_flag"] = white_flag
	return parts


func _update_ship_card(cd: Dictionary, s: Dictionary, is_player: bool) -> void:
	var hull_cur: int = int(s.get("hull_cur", 0))
	var hull_max: int = maxi(1, int(s.get("hull_max", 1)))
	var hull_pct: int = int(s.get("hull_pct", 100))
	var sail_cur: int = int(s.get("sail_cur", 100))
	var sail_max: int = maxi(1, int(s.get("sail_max", 100)))
	var crew_cur: int = int(s.get("crew", 0))
	var crew_max: int = maxi(1, int(s.get("max_crew", maxi(1, crew_cur))))
	var can_cur: int = int(s.get("cannons", 0))
	var can_max: int = int(s.get("max_cannons", can_cur))
	var ord_s: String = String(s.get("order", "skirmish"))
	var ammo_s: String = String(s.get("ammo", "solid"))
	var is_surr: bool = bool(s.get("is_surrendered", false))
	var is_derelict: bool = bool(s.get("is_derelict", false))

	var hull_col: Color = Color("#3B6E5C") if hull_pct > 60 else (Color("#B87A28") if hull_pct > 25 else Color("#9A2B22"))
	(cd["hull_bar"] as MiniMeterBar).set_pct(hull_pct, hull_col)
	(cd["hull_lbl"] as Label).text = "%d" % hull_cur
	(cd["sail_bar"] as MiniMeterBar).set_pct(clampi(sail_cur * 100 / sail_max, 0, 100), Color("#3B7CA8"))
	(cd["sail_lbl"] as Label).text = "%d" % sail_cur
	(cd["crew_lbl"] as Label).text = "%d（%d）" % [crew_cur, crew_max]
	(cd["cannon_lbl"] as Label).text = "%d（%d）" % [can_cur, can_max]
	var no_cannon: bool = (can_max <= 0)
	(cd["cannon_ico"] as TextureRect).modulate.a = 0.35 if no_cannon else 1.0
	(cd["cannon_lbl"] as Label).modulate.a = 0.35 if no_cannon else 1.0

	var ord_key: String = String(ORDER_ICON_MAP.get(ord_s, "UI_Icon_Order_Skirmish"))
	(cd["ord_ico"] as TextureRect).texture = _assets.get_scaled_icon_texture(ord_key, 16)
	var ammo_ico: TextureRect = cd["ammo_ico"] as TextureRect
	ammo_ico.visible = not no_cannon and not is_surr and not is_derelict
	if ammo_ico.visible:
		var ammo_key: String = String(AMMO_ICON_MAP.get(ammo_s, "UI_Icon_Ammo_Solid"))
		ammo_ico.texture = _assets.get_scaled_icon_texture(ammo_key, 16)

	var sprite_n: LayeredShipSprite = cd.get("sprite", null) as LayeredShipSprite
	var card_root: Control = cd["root"] as Control
	var status_tip: String = ""
	if is_surr:
		status_tip = "已降伏（勝戰可俘獲）"
		if sprite_n != null:
			sprite_n.modulate = SURRENDERED_MODULATE
		card_root.modulate = Color(0.92, 0.92, 0.90, 0.80)
	elif is_derelict:
		status_tip = "失控漂流（勝戰可拖帶救回）"
		if sprite_n != null:
			sprite_n.modulate = DERELICT_MODULATE
		card_root.modulate = Color(0.84, 0.84, 0.82, 0.82)
	else:
		if sprite_n != null:
			sprite_n.modulate = Color.WHITE
		card_root.modulate = Color.WHITE

	var tip_core: String = "%s　船體 %d（滿 %d）　帆 %d（滿 %d）　水手 %d（滿 %d）　火炮 %d（滿 %d）" % [
		String(s.get("name_zh", "")), hull_cur, hull_max, sail_cur, sail_max, crew_cur, crew_max, can_cur, can_max
	]
	var tip_line: String = "%s\n%s" % [status_tip, tip_core] if not status_tip.is_empty() else tip_core
	card_root.tooltip_text = tip_line
	if sprite_n != null:
		sprite_n.tooltip_text = status_tip if not status_tip.is_empty() else String(s.get("name_zh", ""))

	if is_player:
		var dbadge: Control = cd.get("derelict_badge", null) as Control
		if dbadge != null:
			dbadge.visible = is_derelict
			dbadge.tooltip_text = "失控漂流（勝戰可拖帶救回）"
		var ammo_row: Control = cd["ammo_row"] as Control
		ammo_row.visible = not no_cannon and not is_derelict
		if is_derelict and _selected_ship_id == String(s.get("ship_id", "")):
			_selected_ship_id = ""
			_targeting_mode = false
		if String(cd["last_order"]) != ord_s:
			cd["last_order"] = ord_s
			for code_v in (cd["order_btns"] as Dictionary).keys():
				var ob: Button = (cd["order_btns"] as Dictionary)[code_v]
				if String(code_v) == ord_s:
					_tb.style_compact_active_subtab(ob)
				else:
					_tb.style_compact_inactive_subtab(ob)
		if String(cd["last_ammo"]) != ammo_s:
			cd["last_ammo"] = ammo_s
			for code_v in (cd["ammo_btns"] as Dictionary).keys():
				var ab: Button = (cd["ammo_btns"] as Dictionary)[code_v]
				if String(code_v) == ammo_s:
					_tb.style_compact_active_subtab(ab)
				else:
					_tb.style_compact_inactive_subtab(ab)
		# G16：葡萄彈超射程仍可點選（自動逼近）
		Kit.set_btn_enabled((cd["ammo_btns"] as Dictionary)["grape"] as Button, not no_cannon and not is_derelict, "")
	else:
		var wf: TextureRect = cd.get("white_flag", null) as TextureRect
		if wf != null:
			wf.visible = is_surr
			wf.tooltip_text = "已降伏（勝戰可俘獲）"


func _ship_heading_for_state(s: Dictionary, is_player: bool) -> String:
	var ord_s: String = String(s.get("order", "skirmish"))
	var pinned: int = int(s.get("pinned_by_count", 0))
	if pinned > 0:
		return "NW" if is_player else "SE"
	match ord_s:
		"board":
			return "NE" if is_player else "SW"
		"retreat":
			return "SW" if is_player else "NE"
		_:
			return "NW" if is_player else "SE"


func _layout_ships_and_cards(v: Dictionary) -> void:
	var w: float = _sea_stage.size.x if _sea_stage.size.x > 10.0 else 1420.0
	var h: float = _sea_stage.size.y if _sea_stage.size.y > 10.0 else 840.0
	var ps: Array = v.get("player_ships", []) as Array
	var es: Array = v.get("enemy_ships", []) as Array
	var crowd_scale: float = 0.86 if (ps.size() >= 4 or es.size() >= 4) else 1.0
	var ship_px: float = clampf(h * 0.195, 132.0, 178.0) * crowd_scale
	var lo: float = float(v.get("axis_min", -100))
	var hi: float = float(v.get("axis_max", 100))
	var span: float = maxf(1.0, hi - lo)

	var centers: Dictionary = {}
	_place_side_ships(ps, true, w, h, ship_px, lo, span, centers)
	_place_side_ships(es, false, w, h, ship_px, lo, span, centers)
	_resolve_card_overlaps(w, h)

	_sea_overlay.view = v
	_sea_overlay.ship_centers = centers
	_sync_overlay_focus()


func _resolve_card_overlaps(w: float, h: float) -> void:
	var gap: float = 6.0
	var cw: float = float(CARD_W_PX)
	var ch: float = float(CARD_H_PX)
	var y_min: float = 72.0
	var y_max: float = maxf(y_min, h - ch - 10.0)
	var tb_rect := Rect2(0.0, 0.0, 0.0, 0.0)
	if _toolbar_panel != null and _toolbar_panel.visible:
		var tb_w: float = maxf(340.0, _toolbar_panel.size.x)
		var tb_h: float = maxf(54.0, _toolbar_panel.size.y)
		tb_rect = Rect2(_toolbar_panel.position, Vector2(tb_w, tb_h)).grow(gap)
	var log_rect := Rect2(0.0, 0.0, 0.0, 0.0)
	if _log_panel != null and _log_panel.visible:
		log_rect = Rect2(_log_panel.position, _log_panel.size).grow(gap)

	var entries: Array = []
	for sid_v in _cards.keys():
		var cd: Dictionary = _cards[sid_v] as Dictionary
		var r: Control = cd.get("root", null) as Control
		if r != null and is_instance_valid(r) and r.visible:
			entries.append({"id": String(sid_v), "ctrl": r, "x": r.position.x, "y": r.position.y})
	for esid_v in _enemy_rows.keys():
		var ed: Dictionary = _enemy_rows[esid_v] as Dictionary
		var r2: Control = ed.get("root", null) as Control
		if r2 != null and is_instance_valid(r2) and r2.visible:
			entries.append({"id": String(esid_v), "ctrl": r2, "x": r2.position.x, "y": r2.position.y})
	if entries.size() < 2 and tb_rect.size.x <= 0.0 and log_rect.size.x <= 0.0:
		return

	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ay: float = float(a["y"])
		var by: float = float(b["y"])
		if not is_equal_approx(ay, by):
			return ay < by
		var ax: float = float(a["x"])
		var bx: float = float(b["x"])
		if not is_equal_approx(ax, bx):
			return ax < bx
		return String(a["id"]) < String(b["id"])
	)

	for _pass_idx in range(3):
		for i in range(entries.size()):
			var a: Dictionary = entries[i] as Dictionary
			var ax: float = float(a["x"])
			var ay: float = float(a["y"])
			for j in range(i + 1, entries.size()):
				var b: Dictionary = entries[j] as Dictionary
				var bx: float = float(b["x"])
				var by: float = float(b["y"])
				if ax < bx + cw + gap and bx < ax + cw + gap:
					var cy_a: float = ay + ch * 0.5
					var cy_b: float = by + ch * 0.5
					if cy_a <= cy_b:
						var ov: float = (ay + ch + gap) - by
						if ov > 0.0:
							ay = clampf(ay - ov * 0.5, y_min, y_max)
							by = clampf(by + ov * 0.5, y_min, y_max)
							# If top/bottom clamp prevented full separation, push remaining slack to the free side
							var rem: float = (ay + ch + gap) - by
							if rem > 0.0:
								if by + rem <= y_max:
									by += rem
								elif ay - rem >= y_min:
									ay -= rem
							b["y"] = by
					else:
						var ov2: float = (by + ch + gap) - ay
						if ov2 > 0.0:
							by = clampf(by - ov2 * 0.5, y_min, y_max)
							ay = clampf(ay + ov2 * 0.5, y_min, y_max)
							var rem2: float = (by + ch + gap) - ay
							if rem2 > 0.0:
								if ay + rem2 <= y_max:
									ay += rem2
								elif by - rem2 >= y_min:
									by -= rem2
							b["y"] = by
			if tb_rect.size.x > 0.0:
				var ra := Rect2(ax, ay, cw, ch)
				if ra.intersects(tb_rect):
					ay = maxf(ay, tb_rect.end.y)
			if log_rect.size.x > 0.0:
				var ra2 := Rect2(ax, ay, cw, ch)
				if ra2.intersects(log_rect):
					ay = minf(ay, log_rect.position.y - ch)
			a["y"] = clampf(ay, y_min, y_max)

	for e_v in entries:
		var e: Dictionary = e_v as Dictionary
		var ctrl: Control = e["ctrl"] as Control
		ctrl.position = Vector2(roundf(clampf(float(e["x"]), 10.0, w - cw - 10.0)), roundf(float(e["y"])))


func _place_side_ships(
		ships: Array,
		is_player: bool,
		w: float,
		h: float,
		ship_px: float,
		axis_lo: float,
		axis_span: float,
		out_centers: Dictionary) -> void:
	var cnt: int = ships.size()
	for i in range(cnt):
		var s: Dictionary = ships[i]
		var sid: String = String(s["ship_id"])
		var x_val: float = float(s.get("x", -38 if is_player else 38))
		var t: float = clampf((x_val - axis_lo) / axis_span, 0.08, 0.92)
		# 2:1 斜對角軸（我方偏左下、敵方偏右上）
		var base_x: float = lerpf(w * 0.13, w * 0.86, t)
		var base_y: float = lerpf(h * 0.72, h * 0.25, t)
		# 平行航道錯開，確保多船滿載時隨船參數卡零重疊且避開角落工具列與戰報
		var lane_rel: float = float(i) - float(cnt - 1) * 0.5
		var stagger_x: float = lane_rel * 164.0 if cnt >= 2 else 0.0
		var stagger_y: float = lane_rel * 86.0 if cnt >= 2 else 0.0
		var cx: float = clampf(base_x + stagger_x, float(CARD_W_PX) * 0.5 + 16.0, w - float(CARD_W_PX) * 0.5 - 16.0)
		var cy: float = clampf(base_y + stagger_y, ship_px * 0.45 + 78.0, h - float(CARD_H_PX) - 42.0)
		# 避開右下角戰報區
		if cx + float(CARD_W_PX) * 0.5 > w - float(LOG_W_PX) - 24.0 and cy + float(CARD_H_PX) > h - float(LOG_H_PX) - 34.0:
			cy = h - float(LOG_H_PX) - float(CARD_H_PX) - 52.0
		# 避開左上角工具列區（含 4 段戰術倍速列動態寬度）
		var tb_right: float = (_toolbar_panel.position.x + maxf(340.0, _toolbar_panel.size.x) + 18.0) if _toolbar_panel != null else 580.0
		if cx - float(CARD_W_PX) * 0.5 < tb_right and cy - ship_px * 0.45 < 78.0:
			cy = 78.0 + ship_px * 0.45

		out_centers[sid] = Vector2(cx, cy)

		var pool: Dictionary = _cards if is_player else _enemy_rows
		if not pool.has(sid):
			continue
		var cd: Dictionary = pool[sid] as Dictionary
		var sprite: LayeredShipSprite = cd["sprite"] as LayeredShipSprite
		var stid: String = String(s.get("ship_type_id", "fuchuan"))
		var dir_code: String = _ship_heading_for_state(s, is_player)
		sprite.configure(_assets, stid, dir_code, "player" if is_player else "pirate", ship_px, false, float(i) * 1.1)
		sprite.set_sail_hp(int(s.get("sail_cur", 100)))
		sprite.position = Vector2(cx - ship_px * 0.5, cy - ship_px * 0.62)

		var card_root: Control = cd["root"] as Control
		var card_x: float = clampf(cx - float(CARD_W_PX) * 0.5, 10.0, w - float(CARD_W_PX) - 10.0)
		var card_y: float = clampf(cy + ship_px * 0.14, 72.0, h - float(CARD_H_PX) - 10.0)
		card_root.position = Vector2(roundf(card_x), roundf(card_y))

		if is_player:
			var pal: Control = cd["palette"] as Control
			var pal_x: float = clampf(cx - 64.0, 10.0, w - 138.0)
			var pal_y: float = maxf(68.0, cy - ship_px * 0.62 - 68.0)
			pal.position = Vector2(roundf(pal_x), roundf(pal_y))
			var dbadge: Control = cd.get("derelict_badge", null) as Control
			if dbadge != null:
				var bw: float = maxf(68.0, dbadge.size.x)
				var bx: float = clampf(cx - bw * 0.5, 10.0, w - bw - 10.0)
				var by: float = maxf(70.0, cy - ship_px * 0.62 - 26.0)
				dbadge.position = Vector2(roundf(bx), roundf(by))
		else:
			var wf: TextureRect = cd.get("white_flag", null) as TextureRect
			if wf != null:
				var fx: float = clampf(cx - float(WHITE_FLAG_PX) * 0.5 + 8.0, 10.0, w - float(WHITE_FLAG_PX) - 10.0)
				var fy: float = maxf(64.0, cy - ship_px * 0.66 - float(WHITE_FLAG_PX) * 0.55)
				wf.position = Vector2(roundf(fx), roundf(fy))


func _sync_palettes_and_highlights() -> void:
	for sid_v in _cards.keys():
		var sid: String = String(sid_v)
		var cd: Dictionary = _cards[sid] as Dictionary
		var pal: Control = cd["palette"] as Control
		var is_derelict: bool = _is_ship_flagged(sid, "player_ships", "is_derelict")
		var is_sel: bool = (sid == _selected_ship_id) and not is_derelict
		pal.visible = is_sel
		var sp: LayeredShipSprite = cd["sprite"] as LayeredShipSprite
		sp.set_target_highlight(is_sel, SELECT_RING_COL)
		var card_root: Control = cd.get("root", null) as Control
		if card_root != null and not is_derelict:
			card_root.modulate = Color(1.06, 1.02, 0.90, 1.0) if is_sel else Color.WHITE

	var es: Array = _last_view.get("enemy_ships", []) as Array
	var tgt_map: Dictionary = {}
	for ev in es:
		var ed: Dictionary = ev
		tgt_map[String(ed["ship_id"])] = bool(ed.get("targetable", true)) and not bool(ed.get("is_surrendered", false))
	for esid_v in _enemy_rows.keys():
		var esid: String = String(esid_v)
		var ed_row: Dictionary = _enemy_rows[esid] as Dictionary
		var sp_e: LayeredShipSprite = ed_row["sprite"] as LayeredShipSprite
		var show_ring: bool = _targeting_mode and bool(tgt_map.get(esid, false))
		sp_e.set_target_highlight(show_ring, TARGET_RING_COL)
	_sync_overlay_focus()


func _sync_overlay_focus() -> void:
	if _sea_overlay == null:
		return
	_sea_overlay.hovered_ship_id = _hovered_ship_id
	_sea_overlay.selected_ship_id = _selected_ship_id
	_sea_overlay.target_mode = _targeting_mode
	_sea_overlay.queue_redraw()


func _sync_escaped_badge(v: Dictionary) -> void:
	var esc: Array = v.get("escaped_ships", []) as Array
	_escaped_badge.visible = not esc.is_empty()
	if not esc.is_empty():
		_escaped_lbl.text = "已脫離待命（%d）" % esc.size()


func _sync_battle_log(v: Dictionary) -> void:
	var evs: Array = v.get("round_events", []) as Array
	var sig: String = "%d:%d" % [int(v.get("rounds", 0)), evs.size()]
	if sig == _last_log_sig:
		return
	_last_log_sig = sig
	if evs.is_empty():
		_log_rtl.text = "[color=%s]兩軍列陣對峙，靜候接戰…[/color]" % LOG_TEXT_IVORY
		return
	var lines: PackedStringArray = PackedStringArray()
	var start_i: int = maxi(0, evs.size() - 24)
	for i in range(start_i, evs.size()):
		var ev: Dictionary = evs[i] as Dictionary
		var r_i: int = int(ev.get("round", 0))
		var kind: String = String(ev.get("kind", ""))
		var a_col: String = LOG_PLAYER_HEX if String(ev.get("actor_side", "")) == "player" else LOG_ENEMY_HEX
		var t_col: String = LOG_PLAYER_HEX if String(ev.get("target_side", "")) == "player" else LOG_ENEMY_HEX
		var a_nm: String = String(ev.get("actor_name_zh", ""))
		var t_nm: String = String(ev.get("target_name_zh", ""))
		var hd: int = int(ev.get("hull_dmg_display", ev.get("hull_dmg", 0)))
		var sd: int = int(ev.get("sail_dmg", 0))
		var cd_i: int = int(ev.get("crew_dmg", 0))
		match kind:
			"shot_hit":
				lines.append("[color=%s]第%d刻[/color] [color=%s]%s[/color] 砲擊 [color=%s]%s[/color] 命中（船-%d 帆-%d 人-%d）" % [LOG_TEXT_IVORY, r_i, a_col, a_nm, t_col, t_nm, hd, sd, cd_i])
			"shot_miss":
				lines.append("[color=%s]第%d刻[/color] [color=%s]%s[/color] 砲擊 [color=%s]%s[/color] 落空" % [LOG_TEXT_IVORY, r_i, a_col, a_nm, t_col, t_nm])
			"melee":
				lines.append("[color=%s]第%d刻[/color] [color=%s]%s[/color] 接舷白刃傷 [color=%s]%s[/color]（人-%d）" % [LOG_TEXT_IVORY, r_i, a_col, a_nm, t_col, t_nm, cd_i])
			"disengage":
				lines.append("[color=%s]第%d刻[/color] [color=%s]%s[/color] 成功脫鉤後撤" % [LOG_TEXT_IVORY, r_i, a_col, a_nm])
			"sunk":
				lines.append("[color=%s]第%d刻[/color] [color=%s]%s[/color] 毀損沉沒" % [LOG_TEXT_IVORY, r_i, a_col, a_nm])
			"surrender":
				lines.append("[color=%s]第%d刻[/color] [color=%s]%s[/color] 掛出白旗投降" % [LOG_TEXT_IVORY, r_i, a_col, a_nm])
			"derelict":
				lines.append("[color=%s]第%d刻[/color] [color=%s]%s[/color] 水手耗盡，失控漂流" % [LOG_TEXT_IVORY, r_i, a_col, a_nm])
	_log_rtl.text = "\n".join(lines)


func _sync_fx_events(v: Dictionary) -> void:
	var cur_round: int = int(v.get("rounds", 0))
	if _last_fx_round < 0:
		_last_fx_round = cur_round
		return
	if cur_round == _last_fx_round:
		return
	_last_fx_round = cur_round
	var evs: Array = v.get("round_events", []) as Array
	var is_inst: bool = UIMotion.is_instant()
	var fire_idx: int = 0
	for ev_v in evs:
		var ev: Dictionary = ev_v as Dictionary
		if int(ev.get("round", -1)) != cur_round:
			continue
		var kind: String = String(ev.get("kind", ""))
		if kind != "shot_hit" and kind != "shot_miss":
			continue
		var aid: String = String(ev.get("actor_id", ""))
		var tid: String = String(ev.get("target_id", ""))
		var a_sp: LayeredShipSprite = _ship_sprites.get(aid, null) as LayeredShipSprite
		var t_sp: LayeredShipSprite = _ship_sprites.get(tid, null) as LayeredShipSprite
		if a_sp == null or t_sp == null:
			continue
		var a_ctr: Vector2 = a_sp.position + a_sp.size * 0.5
		var t_ctr: Vector2 = t_sp.position + t_sp.size * 0.5
		var to_t: Vector2 = t_ctr - a_ctr
		# 以左右舷砲口實際位置與敵艦方向內積，100% 保證從面向敵陣那一側射出
		var port_pts: Array = a_sp.get_port_positions_local("port")
		var stbd_pts: Array = a_sp.get_port_positions_local("starboard")
		var p_avg: Vector2 = Vector2.ZERO
		for pp in port_pts:
			p_avg += (pp as Vector2)
		p_avg /= float(maxi(1, port_pts.size()))
		var s_avg: Vector2 = Vector2.ZERO
		for sp_pt in stbd_pts:
			s_avg += (sp_pt as Vector2)
		s_avg /= float(maxi(1, stbd_pts.size()))
		var chosen_side: String = "starboard" if (s_avg - a_sp.size * 0.5).dot(to_t) >= (p_avg - a_sp.size * 0.5).dot(to_t) else "port"
		var splash_pt: Vector2 = t_ctr + Vector2(t_sp.size.x * 0.44, t_sp.size.y * 0.06)
		if is_inst:
			a_sp.trigger_broadside(chosen_side, to_t)
		else:
			var delay_s: float = float(fire_idx) * 0.18
			fire_idx += 1
			var tw := create_tween()
			tw.tween_interval(delay_s)
			tw.tween_callback(func() -> void:
				if is_instance_valid(a_sp):
					a_sp.trigger_broadside(chosen_side, to_t)
				if kind == "shot_miss" and is_instance_valid(t_sp):
					_spawn_water_splash(splash_pt)
			)
		if is_inst and kind == "shot_miss":
			_spawn_water_splash(splash_pt)


func _spawn_water_splash(pos: Vector2) -> void:
	var sp_tex: Texture2D = _assets.get_texture("Naval_FX_WaterSplash")
	if sp_tex == null or _fx_layer == null:
		return
	var tr := TextureRect.new()
	tr.texture = sp_tex
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_SCALE
	tr.size = Vector2(42.0, 42.0)
	tr.position = pos - Vector2(21.0, 30.0)
	tr.add_to_group("ui_decorative")
	_fx_layer.add_child(tr)
	if UIMotion.is_instant():
		_splash_nodes.append(tr)
		return
	var tw := tr.create_tween()
	tw.set_parallel(true)
	tw.tween_property(tr, "position", tr.position + Vector2(0.0, -14.0), 0.35)
	tw.tween_property(tr, "modulate:a", 0.0, 0.55).set_delay(0.18)
	tw.chain().tween_callback(tr.queue_free)


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"strip": _sea_overlay,
		"sea_stage": _sea_stage,
		"info_label": _info_lbl,
		"cards": _cards,
		"enemy_rows": _enemy_rows,
		"btn_auto": _btn_auto,
		"btn_ransom": _btn_ransom,
		"btn_collapse": _btn_collapse,
		"btn_sync": _btn_sync,
		"toolbar_panel": _toolbar_panel,
		"speed_btns": _speed_btns,
		"tactical_speed": _tactical_speed,
		"battle_log": _log_rtl,
		"fleet_order_btns": _fleet_order_btns,
		"fleet_ammo_btns": _fleet_ammo_btns,
		"target_mode_active": _targeting_mode,
	}
