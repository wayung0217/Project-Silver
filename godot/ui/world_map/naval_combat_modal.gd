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
signal battle_report_requested(battle_id: String)

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const LayeredShipSprite = preload("res://ui/components/layered_ship_sprite.gd")
const Kit = preload("res://ui/world_map/stage2_ui_kit.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const NavalTacticalReadout = preload("res://ui/world_map/naval_tactical_readout.gd")

const BOARDING_DIST_MAX: int = 15
const SCROLL_GUTTER_PX: int = 16
const CMD_ICON_PX: int = 24
const STAT_ICON_PX: int = 15
const LOG_W_PX: int = 418
const LOG_H_PX: int = 162
const CARD_W_PX: int = 216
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

# 物件池上限（預先配置循環複用，嚴禁每回合 new 與 queue_free）
const PROJECTILE_POOL_SIZE: int = 24
const FX_SPRITE_POOL_SIZE: int = 24
const FLOAT_LBL_POOL_SIZE: int = 24

# 速度檔位對應之彈道飛行與船體位移時長（秒；來源：G38-W1C 規格已定）
const SPEED_CODE_SLOW: int = 1
const SPEED_CODE_NORMAL: int = 2
const SPEED_CODE_FAST: int = 3
const FLIGHT_SEC_SLOW: float = 0.32
const FLIGHT_SEC_NORMAL: float = 0.22
const FLIGHT_SEC_FAST: float = 0.11
const FLIGHT_SEC_FALLBACK: float = 0.22
const MOVE_SEC_SLOW: float = 0.38
const MOVE_SEC_NORMAL: float = 0.26
const MOVE_SEC_FAST: float = 0.16
const MOVE_SEC_FALLBACK: float = 0.26
const FIRE_STAGGER_SLOW_SEC: float = 0.18
const FIRE_STAGGER_NORMAL_SEC: float = 0.12
const FIRE_STAGGER_FAST_SEC: float = 0.06

# 拋物線與三彈種渲染常數（像素／比率；來源：G38-W1C 規格已定）
const ARC_HEIGHT_RATIO: float = 0.22
const ARC_HEIGHT_MIN_PX: float = 26.0
const ARC_HEIGHT_MAX_PX: float = 128.0
const SOLID_BALL_RADIUS_PX: float = 3.25
const CHAIN_BALL_RADIUS_PX: float = 2.6
const CHAIN_HALF_SPAN_PX: float = 4.6
const CHAIN_SPIN_TURNS: float = 1.8
const GRAPE_PELLET_COUNT: int = 4
const GRAPE_PELLET_RADIUS_PX: float = 1.9
const FX_TRAIL_SPAN_T: float = 0.28
const FX_TRAIL_SEGMENTS: int = 10

# 三拍落地特效尺寸、錨點與時長（來源：G38-W1C 規格已定）
const FX_SPLINTER_SIZE_PX: float = 80.0
const FX_SPLINTER_DUR_SEC: float = 0.42
const FX_SAIL_TEAR_SIZE_PX: float = 84.0
const FX_SAIL_TEAR_DUR_SEC: float = 0.45
const FX_SAIL_OFFSET_Y_RATIO: float = -0.16
const FX_GRAPE_SPLINTER_SIZE_PX: float = 58.0
const FX_GRAPE_SPLINTER_DUR_SEC: float = 0.38
const FX_SPLASH_TALL_SIZE_PX: float = 76.0
const FX_SPLASH_TALL_DUR_SEC: float = 0.48
const FX_SPLASH_TALL_ANCHOR_Y: float = 0.89
const FX_SPLASH_RIPPLE_SIZE_PX: float = 42.0
const FX_SPLASH_RIPPLE_DUR_SEC: float = 0.52
const FX_CLASH_SIZE_PX: float = 70.0
const FX_CLASH_DUR_SEC: float = 0.48
const FX_CLASH_TILT_DEG: float = 8.0
const FX_SINK_SPLINTER_SIZE_PX: float = 104.0
const FX_SINK_SPLINTER_DUR_SEC: float = 0.55
const FX_SINK_SPLASH_SIZE_PX: float = 96.0
const FX_SINK_SPLASH_DUR_SEC: float = 0.62
const FX_SINK_ANIM_SEC: float = 0.60
const FX_SINK_GHOST_HOLD_SEC: float = 0.95

# 接舷靠攏、鉤索與合併式飄字池常數（來源：G38-W1C 規格已定）
const GRAPPLE_SEP_RATIO: float = 0.48
const GRAPPLE_ROPE_COUNT: int = 3
const GRAPPLE_FADE_SEC: float = 0.45
const FLOAT_LBL_W_PX: float = 88.0
const FLOAT_LBL_H_PX: float = 24.0
const FLOAT_LBL_FS_PX: int = 16
const FLOAT_MISS_FS_PX: int = 13
const FLOAT_STACK_STEP_PX: float = 18.0
const FLOAT_RISE_PX: float = 34.0
const FLOAT_DUR_SEC: float = 0.78
const FLOAT_OUTLINE_PX: int = 3
const DERELICT_TILT_RAD: float = -0.06
const SURRENDERED_TILT_RAD: float = 0.04

const PLAYER_BORDER_COL: Color = Color("#C7A366")
const ENEMY_BORDER_COL: Color = Color("#9A2B22")
const TARGET_RING_COL: Color = Color(0.95, 0.34, 0.28, 0.95)
const SELECT_RING_COL: Color = Color(0.96, 0.80, 0.42, 0.92)
const RANGE_LINE_COL: Color = Color(0.96, 0.86, 0.58, 0.86)
const CARD_PARCHMENT_TINT: Color = Color(0.97, 0.94, 0.88, 0.95)
const DERELICT_MODULATE: Color = Color(0.70, 0.70, 0.68, 0.78)
const SURRENDERED_MODULATE: Color = Color(0.86, 0.86, 0.84, 0.86)
const DMG_HULL_COL: Color = Color("#C94035")
const DMG_SAIL_COL: Color = Color("#C89438")
const DMG_CREW_COL: Color = Color("#9E2A3B")
const DMG_MISS_COL: Color = Color(0.84, 0.85, 0.86, 0.88)
const GRAPE_TINT_COL: Color = Color(1.0, 0.72, 0.42, 1.0)
const SHOT_IRON_COL: Color = Color("#1E1B18")
const SHOT_IRON_RIM_COL: Color = Color(0.55, 0.52, 0.48, 0.75)
const SHOT_TRAIL_SOLID_COL: Color = Color(0.24, 0.23, 0.22, 0.44)
const SHOT_TRAIL_CHAIN_COL: Color = Color(0.86, 0.88, 0.88, 0.36)
const SHOT_SPARK_GRAPE_COL: Color = Color(0.95, 0.56, 0.22, 0.78)
const GRAPPLE_ROPE_COL: Color = Color(0.28, 0.20, 0.13, 0.90)
const GRAPPLE_ROPE_HI_COL: Color = Color(0.56, 0.44, 0.29, 0.55)
const RANGE_LINE_ENEMY_COL: Color = Color(0.86, 0.34, 0.28, 0.84)
const RANGE_BAND_FILL_COL: Color = Color(0.96, 0.85, 0.56, 0.11)
const RANGE_BAND_EDGE_COL: Color = Color(0.96, 0.85, 0.56, 0.38)
const BLOCK_TAG_FS_PX: int = 12
const BLOCK_TAG_PAD_H: int = 6
const BLOCK_TAG_PAD_V: int = 2
const BLOCK_TAG_GAP_PX: float = 3.0
const BLOCK_TAG_BG_COL: Color = Color(0.95, 0.90, 0.80, 0.94)
const BLOCK_TAG_INK_COL: Color = Color("#7A231D")
const START_PULSE_SPEED: float = 3.2
const START_PULSE_AMOUNT: float = 0.18
const CLOSE_TOOLTIP_ZH: String = "關閉（Esc 或右鍵）"
const OUTCOME_BANNER_W_PX: float = 472.0
const OUTCOME_BANNER_MIN_H_PX: float = 228.0
const OUTCOME_SEAL_PX: int = 76
const OUTCOME_TITLE_FS_PX: int = 28
const OUTCOME_SUB_FS_PX: int = 14
const OUTCOME_BTN_MIN_W_PX: float = 136.0
const OUTCOME_BTN_MIN_H_PX: float = 42.0
const OUTCOME_SUB_MAX_PARTS: int = 4
const SEAL_VICTORY_KEY: String = "UI_Seal_Battle_Victory"
const SEAL_DEFEAT_KEY: String = "UI_Seal_Battle_Defeat"
const OUTCOME_TITLE_VICTORY: String = "海戰大捷"
const OUTCOME_TITLE_DEFEAT: String = "海戰失利"
const OUTCOME_TITLE_RETREAT: String = "脫離戰場"
const OUTCOME_RETREAT_TINT_COL: Color = Color(0.95, 0.91, 0.86, 0.92)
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
var _float_layer: Control = null
var _fx_canvas: FxCanvas = null
var _empty_placard: PanelContainer = null
var _outcome_banner: Control = null
var _outcome_frozen: bool = false
var _outcome_battle_id: String = ""
var _outcome_seal_rect: TextureRect = null
var _outcome_title_lbl: Label = null
var _outcome_sub_lbl: Label = null
var _btn_view_report: Button = null
var _btn_return_map: Button = null
var _pulse_time: float = 0.0
var _block_tag_nodes: Dictionary = {}

var _toolbar_panel: PanelContainer = null
var _info_lbl: Label = null
var _armory_lbl: Label = null
var _btn_sync: Button = null
var _btn_auto: Button = null
var _btn_quick_resolve: Button = null
var _btn_ransom: Button = null
var _ransom_confirm_panel: PanelContainer = null
var _ransom_confirm_lbl: Label = null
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

## 預建上限循環特效池（零每回合 new 與 queue_free）
var _fx_sprite_pool: Array[TextureRect] = []
var _fx_sprite_tweens: Array[Tween] = []
var _fx_sprite_cursor: int = 0
var _float_lbl_pool: Array[Label] = []
var _float_lbl_tweens: Array[Tween] = []
var _float_lbl_cursor: int = 0
var _active_projectiles: Array[Dictionary] = []
var _projectile_cursor: int = 0

## 位移補間、接舷鉤索與沉沒幽靈追蹤
var _move_tweens: Dictionary = {}
var _placed_once: Dictionary = {}
var _last_ship_centers: Dictionary = {}
var _last_ship_sizes: Dictionary = {}
var _grapple_pairs: Array[Dictionary] = []
var _dying_grapples: Array[Dictionary] = []
var _sinking_ghosts: Dictionary = {}
var _pending_round_dmg: Dictionary = {}
var _clash_flip: int = 1
var _miss_offset_idx: int = 0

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

		# 懸停或選中我方／敵方存活船隻時繪製細虛線瞄準線與命中率小牌；我方另標示 eff_range 有效射程帶
		var focus_id: String = hovered_ship_id if not hovered_ship_id.is_empty() else selected_ship_id
		if focus_id.is_empty():
			return
		var ps: Array = view.get("player_ships", []) as Array
		var es: Array = view.get("enemy_ships", []) as Array
		var focus_data: Dictionary = {}
		var focus_is_player: bool = true
		for pv in ps:
			if String((pv as Dictionary).get("ship_id", "")) == focus_id:
				focus_data = pv as Dictionary
				focus_is_player = true
				break
		if focus_data.is_empty():
			for ev in es:
				if String((ev as Dictionary).get("ship_id", "")) == focus_id:
					focus_data = ev as Dictionary
					focus_is_player = false
					break
		if focus_data.is_empty() or not ship_centers.has(focus_id):
			return
		if bool(focus_data.get("is_surrendered", false)) or bool(focus_data.get("is_derelict", false)):
			return
		var f_ctr: Vector2 = ship_centers[focus_id] as Vector2
		var max_cannons: int = int(focus_data.get("max_cannons", 0))
		# 僅我方有砲船繪製 eff_range 有效射程半透明色帶與虛線界
		if focus_is_player and max_cannons > 0:
			var rng_val: float = float(focus_data.get("eff_range", 0))
			if rng_val <= 0.0 and not focus_data.has("eff_range"):
				var ammo_s: String = String(focus_data.get("ammo", "solid"))
				rng_val = float(view.get("band_mid", 60)) if ammo_s == "grape" else float(view.get("band_long", 85))
			if rng_val > 0.0:
				var ax_span: float = maxf(1.0, float(view.get("axis_max", 100)) - float(view.get("axis_min", -100)))
				var axis_p0 := Vector2(w * 0.13, h * 0.72)
				var axis_p1 := Vector2(w * 0.86, h * 0.25)
				var axis_vec: Vector2 = axis_p1 - axis_p0
				var axis_len: float = axis_vec.length()
				if axis_len > 10.0:
					var axis_dir: Vector2 = axis_vec / axis_len
					var axis_nrm: Vector2 = Vector2(-axis_dir.y, axis_dir.x)
					var half_band_len: float = axis_len * (rng_val / ax_span)
					var band_hw: float = 24.0
					var b0: Vector2 = f_ctr - axis_dir * half_band_len
					var b1: Vector2 = f_ctr + axis_dir * half_band_len
					var poly := PackedVector2Array([
						b0 - axis_nrm * band_hw,
						b1 - axis_nrm * band_hw,
						b1 + axis_nrm * band_hw,
						b0 + axis_nrm * band_hw,
					])
					draw_colored_polygon(poly, RANGE_BAND_FILL_COL)
				var rx: float = (w * 0.68) * (rng_val / ax_span)
				var ry: float = rx * 0.42
				_draw_dashed_ellipse(f_ctr, rx, ry, RANGE_BAND_EDGE_COL, 1.5)

		var target_id: String = String(focus_data.get("resolved_target_id", ""))
		if target_id.is_empty() or not ship_centers.has(target_id):
			return
		var opp_list: Array = es if focus_is_player else ps
		var t_data: Dictionary = {}
		for ov in opp_list:
			if String((ov as Dictionary).get("ship_id", "")) == target_id:
				t_data = ov as Dictionary
				break
		var t_ctr: Vector2 = ship_centers[target_id] as Vector2
		var line_col: Color = RANGE_LINE_COL if focus_is_player else RANGE_LINE_ENEMY_COL
		_draw_dashed_line(f_ctr, t_ctr, line_col, 2.2, 8.0, 6.0)
		var dist_i: int = absi(int(focus_data.get("x", 0)) - int(t_data.get("x", 0))) if not t_data.is_empty() else 0
		var hit_pct: int = int(focus_data.get("hit_chance_pct", 0))
		if font != null:
			var mid: Vector2 = (f_ctr + t_ctr) * 0.5
			var tag: String = ("%d 海丈　命中 %d%%" % [dist_i, hit_pct]) if (hit_pct > 0 or max_cannons > 0) else ("%d 海丈" % dist_i)
			var tw: float = font.get_string_size(tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
			var badge_rect := Rect2(mid - Vector2(tw * 0.5 + 8.0, 12.0), Vector2(tw + 16.0, 24.0))
			var border_c: Color = Color(0.78, 0.64, 0.40, 0.92) if focus_is_player else Color(0.84, 0.36, 0.30, 0.90)
			draw_rect(badge_rect, Color(0.14, 0.11, 0.09, 0.86), true)
			draw_rect(badge_rect, border_c, false, 1.0)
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


## 拋物線彈道（實心彈、鏈彈、霰彈）與接舷鉤索麻繩即時繪製畫布。
class FxCanvas extends Control:
	var projectiles: Array[Dictionary] = []
	var grapple_pairs: Array[Dictionary] = []
	var dying_grapples: Array[Dictionary] = []
	var ship_sprites: Dictionary = {}
	var last_centers: Dictionary = {}

	func _resolve_center(sid: String) -> Vector2:
		var sp: Control = ship_sprites.get(sid, null) as Control
		if sp != null and is_instance_valid(sp):
			return sp.position + sp.size * 0.5
		if last_centers.has(sid):
			return last_centers[sid] as Vector2
		return Vector2(-1000.0, -1000.0)

	func _resolve_hull_half_w(sid: String) -> float:
		var sp: Control = ship_sprites.get(sid, null) as Control
		if sp != null and is_instance_valid(sp):
			return maxf(18.0, sp.size.x * 0.24)
		return 28.0

	func _eval_quad(p0: Vector2, p1: Vector2, p2: Vector2, t: float) -> Vector2:
		var inv: float = 1.0 - t
		return inv * inv * p0 + 2.0 * inv * t * p1 + t * t * p2

	func _draw() -> void:
		for g_v in grapple_pairs:
			var g: Dictionary = g_v as Dictionary
			_draw_grapple_pair(String(g.get("a_id", "")), String(g.get("b_id", "")), float(g.get("alpha", 1.0)))
		for dg_v in dying_grapples:
			var dg: Dictionary = dg_v as Dictionary
			_draw_grapple_pair(String(dg.get("a_id", "")), String(dg.get("b_id", "")), float(dg.get("alpha", 0.0)))
		for p_v in projectiles:
			var p: Dictionary = p_v as Dictionary
			if not bool(p.get("active", false)) or float(p.get("delay_rem", 0.0)) > 0.0:
				continue
			_draw_projectile(p)

	func _draw_grapple_pair(aid: String, bid: String, alpha: float) -> void:
		if alpha <= 0.02:
			return
		var a: Vector2 = _resolve_center(aid)
		var b: Vector2 = _resolve_center(bid)
		if a.x < -500.0 or b.x < -500.0:
			return
		var delta: Vector2 = b - a
		var dlen: float = delta.length()
		if dlen < 4.0:
			return
		var dir: Vector2 = delta / dlen
		var perp: Vector2 = Vector2(-dir.y, dir.x)
		var ha: float = minf(_resolve_hull_half_w(aid), dlen * 0.32)
		var hb: float = minf(_resolve_hull_half_w(bid), dlen * 0.32)
		var base_a: Vector2 = a + dir * ha + Vector2(0.0, 8.0)
		var base_b: Vector2 = b - dir * hb + Vector2(0.0, 8.0)
		var rope_col := Color(GRAPPLE_ROPE_COL.r, GRAPPLE_ROPE_COL.g, GRAPPLE_ROPE_COL.b, GRAPPLE_ROPE_COL.a * alpha)
		var hi_col := Color(GRAPPLE_ROPE_HI_COL.r, GRAPPLE_ROPE_HI_COL.g, GRAPPLE_ROPE_HI_COL.b, GRAPPLE_ROPE_HI_COL.a * alpha)
		for i in range(GRAPPLE_ROPE_COUNT):
			var spread: float = (float(i) - 1.0) * 10.5
			var pa: Vector2 = base_a + perp * spread
			var pb: Vector2 = base_b + perp * spread
			var sag: float = 9.0 + absf(float(i) - 1.0) * 3.5
			var pc: Vector2 = (pa + pb) * 0.5 + Vector2(0.0, sag)
			var prev: Vector2 = pa
			for s_idx in range(1, 9):
				var cur: Vector2 = _eval_quad(pa, pc, pb, float(s_idx) / 8.0)
				draw_line(prev, cur, rope_col, 2.2, true)
				draw_line(prev + Vector2(0.0, -0.7), cur + Vector2(0.0, -0.7), hi_col, 0.9, true)
				prev = cur

	func _draw_projectile(p: Dictionary) -> void:
		var t: float = clampf(float(p.get("t", 0.0)), 0.0, 1.0)
		var p0: Vector2 = p.get("start_pt", Vector2.ZERO) as Vector2
		var p1: Vector2 = p.get("ctrl_pt", Vector2.ZERO) as Vector2
		var p2: Vector2 = p.get("end_pt", Vector2.ZERO) as Vector2
		var ammo: String = String(p.get("ammo", "solid"))
		var cur: Vector2 = _eval_quad(p0, p1, p2, t)
		var t_start: float = maxf(0.0, t - FX_TRAIL_SPAN_T)

		if ammo == "chain":
			var prev_c: Vector2 = _eval_quad(p0, p1, p2, t_start)
			for i in range(1, FX_TRAIL_SEGMENTS + 1):
				var frac: float = float(i) / float(FX_TRAIL_SEGMENTS)
				var ti: float = lerpf(t_start, t, frac)
				var pt_i: Vector2 = _eval_quad(p0, p1, p2, ti)
				var tr_col := Color(SHOT_TRAIL_CHAIN_COL.r, SHOT_TRAIL_CHAIN_COL.g, SHOT_TRAIL_CHAIN_COL.b, SHOT_TRAIL_CHAIN_COL.a * frac)
				draw_line(prev_c, pt_i, tr_col, 1.8, true)
				prev_c = pt_i
			var ang: float = t * TAU * CHAIN_SPIN_TURNS
			var off: Vector2 = Vector2(cos(ang), sin(ang)) * CHAIN_HALF_SPAN_PX
			var b1: Vector2 = cur + off
			var b2: Vector2 = cur - off
			draw_line(b1, b2, SHOT_IRON_COL, 1.6, true)
			draw_circle(b1, CHAIN_BALL_RADIUS_PX, SHOT_IRON_COL)
			draw_circle(b2, CHAIN_BALL_RADIUS_PX, SHOT_IRON_COL)
			draw_circle(b1 + Vector2(-0.8, -0.8), 0.9, SHOT_IRON_RIM_COL)
			draw_circle(b2 + Vector2(-0.8, -0.8), 0.9, SHOT_IRON_RIM_COL)
		elif ammo == "grape":
			var t_prev: float = maxf(0.0, t - 0.08)
			var back_pt: Vector2 = _eval_quad(p0, p1, p2, t_prev)
			var fwd: Vector2 = (cur - back_pt)
			var tan_dir: Vector2 = fwd.normalized() if fwd.length_squared() > 0.001 else Vector2(1.0, 0.0)
			var nrm_dir: Vector2 = Vector2(-tan_dir.y, tan_dir.x)
			for g_i in range(GRAPE_PELLET_COUNT):
				var rel: float = float(g_i) - float(GRAPE_PELLET_COUNT - 1) * 0.5
				var spread_px: float = rel * (3.2 + t * 4.5)
				var lead_px: float = (1.0 - absf(rel) * 0.35) * 2.5
				var pel_pt: Vector2 = cur + nrm_dir * spread_px + tan_dir * lead_px
				var spark_tail: Vector2 = pel_pt - tan_dir * 12.0
				draw_line(spark_tail, pel_pt, Color(SHOT_SPARK_GRAPE_COL.r, SHOT_SPARK_GRAPE_COL.g, SHOT_SPARK_GRAPE_COL.b, 0.52), 1.4, true)
				draw_circle(pel_pt, GRAPE_PELLET_RADIUS_PX, SHOT_IRON_COL)
				draw_circle(pel_pt - tan_dir * 1.4, 1.1, SHOT_SPARK_GRAPE_COL)
		else:
			var prev_s: Vector2 = _eval_quad(p0, p1, p2, t_start)
			for i in range(1, FX_TRAIL_SEGMENTS + 1):
				var frac_s: float = float(i) / float(FX_TRAIL_SEGMENTS)
				var ti_s: float = lerpf(t_start, t, frac_s)
				var pt_s: Vector2 = _eval_quad(p0, p1, p2, ti_s)
				var tr_s := Color(SHOT_TRAIL_SOLID_COL.r, SHOT_TRAIL_SOLID_COL.g, SHOT_TRAIL_SOLID_COL.b, SHOT_TRAIL_SOLID_COL.a * frac_s)
				draw_line(prev_s, pt_s, tr_s, 1.0 + frac_s * 1.6, true)
				prev_s = pt_s
			draw_circle(cur, SOLID_BALL_RADIUS_PX, SHOT_IRON_COL)
			draw_circle(cur + Vector2(-1.0, -1.0), 1.2, SHOT_IRON_RIM_COL)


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
		btn_close.tooltip_text = CLOSE_TOOLTIP_ZH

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

	# 彈道、鉤索與循環特效物件池層
	_fx_layer = Control.new()
	_fx_layer.name = "StageFxLayer"
	_fx_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_fx_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fx_layer.add_to_group("ui_decorative")
	_sea_stage.add_child(_fx_layer)
	_init_fx_pools()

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

	# 傷害飄字獨立頂層（置於隨船參數卡與指令盤之上，絕不被卡片遮擋）
	_float_layer = Control.new()
	_float_layer.name = "FloatDmgLayer"
	_float_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_float_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_float_layer.add_to_group("ui_decorative")
	_sea_stage.add_child(_float_layer)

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
	_build_outcome_banner()
	_build_ransom_confirm_dialog()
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

	# 快速結算（啟用自動代管並推進至分出勝負）
	_btn_quick_resolve = _make_icon_tool_button("BtnCombatQuickResolve", "UI_Icon_Naval_AutoPilot", "啟用自動代管並快速結算本場海戰", true)
	_btn_quick_resolve.text = "速結"
	_btn_quick_resolve.custom_minimum_size = Vector2(float(TOOLBAR_BTN_PX) + 42.0, float(TOOLBAR_BTN_PX))
	_btn_quick_resolve.add_theme_font_override("font", _tb.bold_font())
	_btn_quick_resolve.add_theme_font_size_override("font_size", 14)
	_btn_quick_resolve.pressed.connect(_on_quick_resolve_pressed)
	hb.add_child(_btn_quick_resolve)

	# 破財議和（明示文字標籤 + 二次確認防誤觸）
	_btn_ransom = _make_icon_tool_button("BtnCombatRansom", "UI_Icon_Naval_Negotiate", "全隊破財議和止損（點擊先查看賠款明細）", true)
	_btn_ransom.text = "議和"
	_btn_ransom.custom_minimum_size = Vector2(float(TOOLBAR_BTN_PX) + 46.0, float(TOOLBAR_BTN_PX))
	_btn_ransom.add_theme_font_override("font", _tb.bold_font())
	_btn_ransom.add_theme_font_size_override("font_size", 14)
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
	_log_rtl.add_theme_font_size_override("normal_font_size", 14)
	_log_rtl.add_theme_font_size_override("bold_font_size", 14)
	_log_rtl.add_theme_font_size_override("font_size", 14)
	_log_rtl.add_theme_color_override("default_color", Color(LOG_TEXT_IVORY))
	_log_rtl.add_theme_color_override("font_color", Color(LOG_TEXT_IVORY))
	mc.add_child(_log_rtl)


func _build_outcome_banner() -> void:
	_outcome_banner = PanelContainer.new()
	_outcome_banner.name = "OutcomeSealBanner"
	_outcome_banner.custom_minimum_size = Vector2(OUTCOME_BANNER_W_PX, OUTCOME_BANNER_MIN_H_PX)
	_outcome_banner.size = Vector2(OUTCOME_BANNER_W_PX, OUTCOME_BANNER_MIN_H_PX)
	_outcome_banner.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_outcome_banner, [26, 20])
	_outcome_banner.visible = false
	_sea_stage.add_child(_outcome_banner)

	var vb := VBoxContainer.new()
	vb.name = "OutcomeBannerVBox"
	vb.alignment = BoxContainer.ALIGNMENT_CENTER
	vb.add_theme_constant_override("separation", 16)
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_outcome_banner.add_child(vb)

	var top_hb := HBoxContainer.new()
	top_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	top_hb.add_theme_constant_override("separation", 18)
	top_hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_child(top_hb)

	_outcome_seal_rect = TextureRect.new()
	_outcome_seal_rect.name = "OutcomeSealIcon"
	_outcome_seal_rect.custom_minimum_size = Vector2(float(OUTCOME_SEAL_PX), float(OUTCOME_SEAL_PX))
	_outcome_seal_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_outcome_seal_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_outcome_seal_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_outcome_seal_rect.add_to_group("ui_decorative")
	top_hb.add_child(_outcome_seal_rect)

	var txt_vb := VBoxContainer.new()
	txt_vb.alignment = BoxContainer.ALIGNMENT_CENTER
	txt_vb.add_theme_constant_override("separation", 6)
	txt_vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_hb.add_child(txt_vb)

	_outcome_title_lbl = Kit.make_label(OUTCOME_TITLE_VICTORY, OUTCOME_TITLE_FS_PX, Kit.INK_DARK, _tb, true)
	_outcome_title_lbl.name = "OutcomeTitleLabel"
	_outcome_title_lbl.autowrap_mode = TextServer.AUTOWRAP_OFF
	_outcome_title_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	txt_vb.add_child(_outcome_title_lbl)

	_outcome_sub_lbl = Kit.make_label("", OUTCOME_SUB_FS_PX, Kit.INK_DARK, _tb, false)
	_outcome_sub_lbl.name = "OutcomeSubLabel"
	_outcome_sub_lbl.autowrap_mode = TextServer.AUTOWRAP_OFF
	_outcome_sub_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	txt_vb.add_child(_outcome_sub_lbl)

	var btn_hb := HBoxContainer.new()
	btn_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	btn_hb.add_theme_constant_override("separation", 14)
	vb.add_child(btn_hb)

	_btn_view_report = Button.new()
	_btn_view_report.name = "BtnOutcomeViewReport"
	_btn_view_report.text = "查閱戰報"
	_btn_view_report.custom_minimum_size = Vector2(OUTCOME_BTN_MIN_W_PX, OUTCOME_BTN_MIN_H_PX)
	_tb.style_primary_button(_btn_view_report)
	Kit.attach_feedback(_btn_view_report)
	_btn_view_report.pressed.connect(func() -> void:
		var rbid: String = _outcome_battle_id
		battle_report_requested.emit(rbid)
	)
	btn_hb.add_child(_btn_view_report)

	_btn_return_map = Button.new()
	_btn_return_map.name = "BtnOutcomeReturnMap"
	_btn_return_map.text = "返回海圖"
	_btn_return_map.custom_minimum_size = Vector2(OUTCOME_BTN_MIN_W_PX, OUTCOME_BTN_MIN_H_PX)
	_tb.style_secondary_button(_btn_return_map)
	Kit.attach_feedback(_btn_return_map)
	_btn_return_map.pressed.connect(close_modal)
	btn_hb.add_child(_btn_return_map)


func _hide_outcome_banner() -> void:
	if _outcome_banner != null and _outcome_banner.visible:
		UIMotion.close_modal(_outcome_banner, null, Callable(), true)
	elif _outcome_banner != null:
		_outcome_banner.scale = Vector2.ONE
		_outcome_banner.modulate = Color.WHITE


func _reset_speed_pulse() -> void:
	_pulse_time = 0.0
	var nbtn: Button = _speed_btns.get(SPEED_CODE_NORMAL, null) as Button
	if nbtn != null and nbtn.modulate != Color.WHITE:
		nbtn.modulate = Color.WHITE


func _enter_outcome_freeze(bid: String) -> void:
	if _outcome_frozen and _outcome_battle_id == bid:
		return
	_tactical_speed = 0
	_tactical_accum_ms = 0
	_sync_speed_buttons()
	_reset_speed_pulse()
	_selected_ship_id = ""
	_targeting_mode = false
	_sync_palettes_and_highlights()
	_outcome_frozen = true
	_outcome_battle_id = bid

	var rep: Dictionary = _session.battle_report_view(bid) if _session != null else {}
	var out_code: String = String(rep.get("outcome_code", ""))
	var title_txt: String = OUTCOME_TITLE_RETREAT
	var seal_key: String = SEAL_DEFEAT_KEY
	var banner_tint: Color = OUTCOME_RETREAT_TINT_COL
	if out_code == "victory":
		title_txt = OUTCOME_TITLE_VICTORY
		seal_key = SEAL_VICTORY_KEY
		banner_tint = Color.WHITE
		AudioSvc.play_sfx_static("SFX_Combat_Victory")
	elif out_code == "defeat":
		title_txt = OUTCOME_TITLE_DEFEAT
		seal_key = SEAL_DEFEAT_KEY
		banner_tint = Color.WHITE

	if _outcome_title_lbl != null:
		_outcome_title_lbl.text = title_txt
	if _outcome_seal_rect != null and _assets != null:
		_outcome_seal_rect.texture = _assets.get_scaled_icon_texture(seal_key, OUTCOME_SEAL_PX)
		_outcome_seal_rect.modulate = Color.WHITE if out_code == "victory" or out_code == "defeat" else Color(0.86, 0.80, 0.72, 0.82)

	var rounds_n: int = int(rep.get("rounds", _last_view.get("rounds", 0)))
	var sub_parts: PackedStringArray = PackedStringArray()
	sub_parts.append("第 %d 刻止戈" % rounds_n)
	for cr_v in (rep.get("count_rows", []) as Array):
		var cr: String = String(cr_v)
		if not cr.ends_with("（0）"):
			sub_parts.append(cr)
			if sub_parts.size() >= OUTCOME_SUB_MAX_PARTS:
				break
	if _outcome_sub_lbl != null:
		_outcome_sub_lbl.text = "　".join(sub_parts)

	if _outcome_banner != null:
		_outcome_banner.modulate = banner_tint
		_outcome_banner.reset_size()
		_layout_corner_widgets()
		UIMotion.open_modal(_outcome_banner, null, UIMotion.is_instant(), false)
		if out_code != "victory" and out_code != "defeat" and UIMotion.is_instant():
			_outcome_banner.modulate = banner_tint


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
	if _outcome_banner != null:
		var bw: float = maxf(OUTCOME_BANNER_W_PX, _outcome_banner.size.x)
		var bh: float = maxf(OUTCOME_BANNER_MIN_H_PX, _outcome_banner.size.y)
		_outcome_banner.position = Vector2(roundf((w - bw) * 0.5), roundf((h - bh) * 0.5))


func set_tactical_speed(spd: int) -> void:
	_tactical_speed = clampi(spd, 0, 3)
	_tactical_accum_ms = 0
	_sync_speed_buttons()
	if _tactical_speed != 0:
		_reset_speed_pulse()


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
	if _outcome_frozen or _tactical_speed <= 0 or _battle_id.is_empty() or _session == null:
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
		_reset_speed_pulse()
		if bool(res.get("resolved", false)) or bool(_session.battle_report_view(_battle_id).get("ok", false)):
			_enter_outcome_freeze(_battle_id)
		else:
			refresh()
		world_state_mutated.emit("海戰已分勝負，可查閱戰報")
		return
	refresh()
	world_state_mutated.emit("海戰推進一拍")


func _input(event: InputEvent) -> void:
	if not visible or _outcome_frozen:
		return
	if not (event is InputEventKey):
		return
	var ke: InputEventKey = event as InputEventKey
	if not ke.pressed or ke.echo or ke.ctrl_pressed or ke.alt_pressed or ke.meta_pressed:
		return
	if ke.keycode != KEY_SPACE:
		return
	var vp: Viewport = get_viewport()
	if vp == null:
		return
	var focused: Control = vp.gui_get_focus_owner()
	if focused is LineEdit or focused is TextEdit:
		return
	if _battle_id.is_empty():
		return
	set_tactical_speed(SPEED_CODE_NORMAL if _tactical_speed == 0 else 0)
	vp.set_input_as_handled()


func _process(delta: float) -> void:
	if not visible:
		return
	if UIMotion.is_instant():
		_sea_scroll_t = 0.0
		_reset_speed_pulse()
		if _sea_foam_rect != null:
			_sea_foam_rect.modulate.a = 0.42
		_layout_sea_tiles()
		if _fx_canvas != null and not _grapple_pairs.is_empty():
			_fx_canvas.queue_redraw()
		return
	_sea_scroll_t += delta
	if _sea_foam_rect != null:
		_sea_foam_rect.modulate.a = 0.50 + sin(_sea_scroll_t * 0.85) * 0.22
	_layout_sea_tiles()
	var need_fx_draw: bool = _step_fx_projectiles(delta)
	if _step_dying_grapples(delta):
		need_fx_draw = true
	_step_sinking_ghosts(delta)
	if _fx_canvas != null and (need_fx_draw or not _grapple_pairs.is_empty()):
		_fx_canvas.queue_redraw()
	var want_pulse: bool = (not _outcome_frozen) and (not _battle_id.is_empty()) and bool(_last_view.get("ok", false)) and int(_last_view.get("rounds", -1)) == 0 and _tactical_speed == 0
	if want_pulse:
		_pulse_time += delta
		var nbtn: Button = _speed_btns.get(SPEED_CODE_NORMAL, null) as Button
		if nbtn != null:
			var pk: float = (sin(_pulse_time * START_PULSE_SPEED) + 1.0) * 0.5
			nbtn.modulate = Color(1.0 + pk * START_PULSE_AMOUNT, 1.0 + pk * (START_PULSE_AMOUNT * 0.65), 1.0 - pk * 0.08, 1.0)
	else:
		_reset_speed_pulse()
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
	_outcome_frozen = false
	_outcome_battle_id = ""
	if _ransom_confirm_panel != null:
		_ransom_confirm_panel.visible = false
	_hide_outcome_banner()
	_reset_speed_pulse()
	_reset_fx_pools()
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
	_reset_speed_pulse()
	_outcome_frozen = false
	_outcome_battle_id = ""
	if _ransom_confirm_panel != null:
		_ransom_confirm_panel.visible = false
	_hide_outcome_banner()
	_selected_ship_id = ""
	_targeting_mode = false
	_reset_fx_pools()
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


func _on_quick_resolve_pressed() -> void:
	if _session == null or _battle_id.is_empty():
		return
	_session.naval_combat_set_auto_delegate(_battle_id, true)
	const MAX_QUICK_RESOLVE_ROUNDS: int = 200
	var done: bool = false
	for _i in range(MAX_QUICK_RESOLVE_ROUNDS):
		var step_r: Dictionary = _session.step_combat_tick(_battle_id)
		if not bool(step_r.get("ok", false)) or bool(step_r.get("resolved", false)):
			done = bool(step_r.get("resolved", false))
			break
	if done:
		_enter_outcome_freeze(_battle_id)
	else:
		refresh()


func _build_ransom_confirm_dialog() -> void:
	_ransom_confirm_panel = PanelContainer.new()
	_ransom_confirm_panel.name = "RansomConfirmDialog"
	_ransom_confirm_panel.visible = false
	_ransom_confirm_panel.custom_minimum_size = Vector2(440.0, 210.0)
	_ransom_confirm_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_ransom_confirm_panel.z_index = 40
	_tb.style_parchment_panel(_ransom_confirm_panel, [22, 18])
	_sea_stage.add_child(_ransom_confirm_panel)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	_ransom_confirm_panel.add_child(vb)

	var title := Kit.make_label("確認破財議和？", 18, Kit.INK_LOSS, _tb, true)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vb.add_child(title)

	_ransom_confirm_lbl = Kit.make_label("", 14, Kit.INK_DARK, _tb)
	_ransom_confirm_lbl.name = "RansomConfirmDetails"
	_ransom_confirm_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_ransom_confirm_lbl.custom_minimum_size = Vector2(380.0, 68.0)
	_tb.apply_numeric_font(_ransom_confirm_lbl)
	vb.add_child(_ransom_confirm_lbl)

	var btn_row := HBoxContainer.new()
	btn_row.alignment = BoxContainer.ALIGNMENT_CENTER
	btn_row.add_theme_constant_override("separation", 14)
	vb.add_child(btn_row)

	var btn_cancel := Button.new()
	btn_cancel.name = "BtnRansomCancel"
	btn_cancel.text = "繼續接戰"
	btn_cancel.custom_minimum_size = Vector2(130.0, 36.0)
	btn_cancel.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(btn_cancel, [12, 4])
	Kit.attach_feedback(btn_cancel)
	btn_cancel.pressed.connect(func() -> void:
		if _ransom_confirm_panel != null:
			_ransom_confirm_panel.visible = false)
	btn_row.add_child(btn_cancel)

	var btn_ok := Button.new()
	btn_ok.name = "BtnRansomConfirm"
	btn_ok.text = "確認賠款議和"
	btn_ok.custom_minimum_size = Vector2(150.0, 36.0)
	btn_ok.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_danger_button(btn_ok, [12, 4])
	Kit.attach_feedback(btn_ok)
	btn_ok.pressed.connect(_confirm_ransom_execute)
	btn_row.add_child(btn_ok)


func _on_ransom_pressed() -> void:
	if _ransom_confirm_panel == null or _session == null:
		return
	var est: Dictionary = _session.estimate_naval_combat_ransom(_battle_id)
	var cash_txt: String = String(est.get("cash_text", "0.00 兩"))
	var cargo_txt: String = String(est.get("cargo_summary_text", "無貨物損失"))
	var pct: int = int(est.get("cargo_share_pct", 0))
	_ransom_confirm_lbl.text = "預估賠償銀兩：%s\n預估棄貨比例：約 %d%%\n預估貨物損失：%s\n\n確認後將於下一刻結算扣款並脫離戰鬥。" % [cash_txt, pct, cargo_txt]
	_ransom_confirm_panel.reset_size()
	var sw: float = _sea_stage.size.x if _sea_stage.size.x > 100.0 else 1280.0
	var sh: float = _sea_stage.size.y if _sea_stage.size.y > 100.0 else 720.0
	_ransom_confirm_panel.position = Vector2(maxf(12.0, (sw - _ransom_confirm_panel.size.x) * 0.5), maxf(12.0, (sh - _ransom_confirm_panel.size.y) * 0.5))
	_ransom_confirm_panel.visible = true
	_ransom_confirm_panel.move_to_front()


func _confirm_ransom_execute() -> void:
	if _ransom_confirm_panel != null:
		_ransom_confirm_panel.visible = false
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
	if _outcome_frozen:
		return
	var v: Dictionary = _session.naval_combat_view(_battle_id)
	if not bool(v.get("ok", false)):
		if not _battle_id.is_empty() and bool(_last_view.get("ok", false)) and String(_last_view.get("battle_id", "")) == _battle_id:
			var rep_chk: Dictionary = _session.battle_report_view(_battle_id)
			if bool(rep_chk.get("ok", false)):
				_enter_outcome_freeze(_battle_id)
				return
		var alt: String = _session.combat_focus_battle_id()
		if not alt.is_empty() and alt != _battle_id:
			_battle_id = alt
			v = _session.naval_combat_view(_battle_id)
	if not bool(v.get("ok", false)):
		_last_view = v
		if not _battle_id.is_empty():
			if bool(_session.battle_report_view(_battle_id).get("ok", false)):
				_enter_outcome_freeze(_battle_id)
				return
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
		_reset_fx_pools()
		_clear_dead_entities({}, {})
		_sync_tactical_readouts(v)
		return

	v = NavalTacticalReadout.enrich_view(v, _session.world(), _battle_id)
	_last_view = v
	if _sea_overlay != null:
		_sea_overlay.view = v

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
	_sync_tactical_readouts(v)


## 預留錨點：供後續戰術讀數面板與勝敗橫幅接手精修，維持最小合併衝突面。
func _sync_tactical_readouts(_v: Dictionary) -> void:
	pass


func _sync_audio(v: Dictionary) -> void:
	var cur_round: int = int(v.get("rounds", 0))
	var dist: int = int(v.get("nearest_distance", -1))
	var is_boarding: bool = (dist >= 0 and dist <= BOARDING_DIST_MAX)
	# 開火與命中音效已移至三拍彈道（第一拍砲聲、第三拍木碎／破帆），此處僅保留進入接舷距離提示
	if _last_audio_round >= 0 and cur_round != _last_audio_round:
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
	var sinking_ids: Dictionary = {}
	var cur_round: int = int(v.get("rounds", 0))
	if _last_fx_round >= 0 and cur_round != _last_fx_round and not UIMotion.is_instant():
		for ev_v in (v.get("round_events", []) as Array):
			var ev: Dictionary = ev_v as Dictionary
			if int(ev.get("round", -1)) == cur_round and String(ev.get("kind", "")) == "sunk":
				var sink_sid: String = String(ev.get("target_id", ev.get("actor_id", "")))
				if not sink_sid.is_empty():
					sinking_ids[sink_sid] = true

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

	_clear_dead_entities(live_p, live_e, sinking_ids)
	if not _selected_ship_id.is_empty() and not live_p.has(_selected_ship_id):
		_selected_ship_id = ""
		_targeting_mode = false


func _kill_move_tween(sid: String) -> void:
	if not _move_tweens.has(sid):
		return
	var tw: Tween = _move_tweens[sid] as Tween
	if tw != null and tw.is_valid():
		tw.kill()
	_move_tweens.erase(sid)


func _clear_dead_entities(live_p: Dictionary, live_e: Dictionary, sinking_ids: Dictionary = {}) -> void:
	for sid_v in _cards.keys().duplicate():
		var sid: String = String(sid_v)
		if not live_p.has(sid):
			_kill_move_tween(sid)
			var cd: Dictionary = _cards[sid] as Dictionary
			var keep_ghost: bool = sinking_ids.has(sid) and not UIMotion.is_instant()
			for k in ["root", "palette", "sprite", "derelict_badge", "block_tag"]:
				var n: Node = cd.get(k, null) as Node
				if n == null or not is_instance_valid(n):
					continue
				if keep_ghost and k == "sprite":
					_sinking_ghosts[sid] = {"sprite": n, "rem_sec": FX_SINK_GHOST_HOLD_SEC, "is_player": true}
				else:
					n.queue_free()
			_cards.erase(sid)
			_block_tag_nodes.erase(sid)
			_ship_sprites.erase(sid)
			_placed_once.erase(sid)
			if not keep_ghost:
				_last_ship_centers.erase(sid)
				_last_ship_sizes.erase(sid)
	for esid_v in _enemy_rows.keys().duplicate():
		var esid: String = String(esid_v)
		if not live_e.has(esid):
			_kill_move_tween(esid)
			var ed: Dictionary = _enemy_rows[esid] as Dictionary
			var keep_e_ghost: bool = sinking_ids.has(esid) and not UIMotion.is_instant()
			for k2 in ["root", "sprite", "white_flag", "surrender_badge", "block_tag"]:
				var n2: Node = ed.get(k2, null) as Node
				if n2 == null or not is_instance_valid(n2):
					continue
				if keep_e_ghost and k2 == "sprite":
					_sinking_ghosts[esid] = {"sprite": n2, "rem_sec": FX_SINK_GHOST_HOLD_SEC, "is_player": false}
				else:
					n2.queue_free()
			_enemy_rows.erase(esid)
			_block_tag_nodes.erase(esid)
			_ship_sprites.erase(esid)
			_placed_once.erase(esid)
			if not keep_e_ghost:
				_last_ship_centers.erase(esid)
				_last_ship_sizes.erase(esid)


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
	derelict_badge.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(6, 2, Color(0.92, 0.89, 0.84, 0.92)))
	var d_lbl: Label = Kit.make_label("失控", 12, Kit.INK_DARK, _tb, true)
	d_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	derelict_badge.add_child(d_lbl)
	_cards_layer.add_child(derelict_badge)

	var block_d: Dictionary = _build_block_tag_node(sid)
	parts["sprite"] = sprite
	parts["palette"] = pal
	parts["derelict_badge"] = derelict_badge
	parts["block_tag"] = block_d["panel"]
	parts["block_tag_lbl"] = block_d["label"]
	parts["ammo_row"] = a_row
	parts["order_btns"] = order_btns
	parts["ammo_btns"] = ammo_btns
	parts["last_order"] = ""
	parts["last_ammo"] = ""
	return parts


func _build_block_tag_node(sid: String) -> Dictionary:
	var panel := PanelContainer.new()
	panel.name = "BlockTag_%s" % sid
	panel.visible = false
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_to_group("ui_decorative")
	panel.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(BLOCK_TAG_PAD_H, BLOCK_TAG_PAD_V, BLOCK_TAG_BG_COL))
	var lbl: Label = Kit.make_label("", BLOCK_TAG_FS_PX, BLOCK_TAG_INK_COL, _tb, true)
	lbl.name = "BlockTagLabel"
	lbl.autowrap_mode = TextServer.AUTOWRAP_OFF
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_child(lbl)
	_cards_layer.add_child(panel)
	_block_tag_nodes[sid] = panel
	return {"panel": panel, "label": lbl}


func _create_enemy_entity(sid: String) -> Dictionary:
	var sprite := LayeredShipSprite.new()
	sprite.name = "EnemySprite_%s" % sid
	sprite.mouse_filter = Control.MOUSE_FILTER_STOP
	sprite.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and ev.pressed and (ev as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			_on_enemy_ship_clicked(sid)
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

	var surrender_badge := PanelContainer.new()
	surrender_badge.name = "SurrenderBadge_%s" % sid
	surrender_badge.visible = false
	surrender_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	surrender_badge.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(6, 2, Color(0.92, 0.89, 0.84, 0.92)))
	surrender_badge.add_to_group("ui_decorative")
	var s_lbl: Label = Kit.make_label("投降", 12, Kit.INK_DARK, _tb, true)
	s_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	surrender_badge.add_child(s_lbl)
	_cards_layer.add_child(surrender_badge)

	var parts: Dictionary = _build_param_card_nodes(sid, false)
	var card_root: PanelContainer = parts["root"] as PanelContainer
	card_root.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and ev.pressed and (ev as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			_on_enemy_ship_clicked(sid)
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
	var block_d: Dictionary = _build_block_tag_node(sid)
	parts["sprite"] = sprite
	parts["white_flag"] = white_flag
	parts["surrender_badge"] = surrender_badge
	parts["block_tag"] = block_d["panel"]
	parts["block_tag_lbl"] = block_d["label"]
	return parts


func _apply_sprite_base_modulate(sp: LayeredShipSprite, col: Color) -> void:
	if sp == null:
		return
	if sp.has_method("set_base_modulate"):
		sp.call("set_base_modulate", col)
	else:
		sp.modulate = col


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
	var is_sunk: bool = (hull_cur <= 0) or (String(s.get("status", "")) == "sunk")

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
	var is_sinking: bool = sprite_n != null and sprite_n.has_method("is_sinking_or_sunk") and bool(sprite_n.call("is_sinking_or_sunk"))
	if sprite_n != null:
		if sprite_n.has_method("set_hull_pct"):
			sprite_n.call("set_hull_pct", hull_pct, is_sunk)
		if is_sinking and not is_sunk and sprite_n.has_method("reset_sink_pose"):
			sprite_n.call("reset_sink_pose")
			is_sinking = false

	var status_tip: String = ""
	if is_surr:
		status_tip = "已降伏（勝戰可俘獲）"
		_apply_sprite_base_modulate(sprite_n, SURRENDERED_MODULATE)
		if sprite_n != null and not is_sinking:
			sprite_n.set_moored(true, not UIMotion.is_instant())
			sprite_n.pivot_offset = sprite_n.size * 0.5
			sprite_n.rotation = SURRENDERED_TILT_RAD
		card_root.modulate = Color(0.92, 0.92, 0.90, 0.80)
	elif is_derelict:
		status_tip = "失控漂流（勝戰可拖帶救回）"
		_apply_sprite_base_modulate(sprite_n, DERELICT_MODULATE)
		if sprite_n != null and not is_sinking:
			sprite_n.set_moored(true, not UIMotion.is_instant())
			sprite_n.pivot_offset = sprite_n.size * 0.5
			sprite_n.rotation = DERELICT_TILT_RAD
		card_root.modulate = Color(0.84, 0.84, 0.82, 0.82)
	else:
		_apply_sprite_base_modulate(sprite_n, Color.WHITE)
		if sprite_n != null and not is_sinking:
			sprite_n.set_moored(false, not UIMotion.is_instant())
			sprite_n.rotation = 0.0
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
		var sb: Control = cd.get("surrender_badge", null) as Control
		if sb != null:
			sb.visible = is_surr
			sb.tooltip_text = "已降伏（勝戰可俘獲）"

	var bt_panel: Control = cd.get("block_tag", null) as Control
	var bt_lbl: Label = cd.get("block_tag_lbl", null) as Label
	if bt_panel != null and bt_lbl != null:
		var reason_code: String = String(s.get("fire_block_reason", ""))
		var reason_zh: String = NavalTacticalReadout.fire_block_label_zh(reason_code)
		var show_bt: bool = (not reason_zh.is_empty()) and (not is_sunk) and (not is_surr) and (not is_derelict)
		if show_bt:
			if bt_lbl.text != reason_zh:
				bt_lbl.text = reason_zh
				bt_panel.reset_size()
			bt_panel.visible = true
		else:
			bt_panel.visible = false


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


func _clamp_ship_center(cx: float, cy: float, w: float, h: float, ship_px: float) -> Vector2:
	var rcx: float = clampf(cx, float(CARD_W_PX) * 0.5 + 16.0, w - float(CARD_W_PX) * 0.5 - 16.0)
	var rcy: float = clampf(cy, ship_px * 0.45 + 78.0, h - float(CARD_H_PX) - 42.0)
	if rcx + float(CARD_W_PX) * 0.5 > w - float(LOG_W_PX) - 24.0 and rcy + float(CARD_H_PX) > h - float(LOG_H_PX) - 34.0:
		rcy = h - float(LOG_H_PX) - float(CARD_H_PX) - 52.0
	var tb_right: float = (_toolbar_panel.position.x + maxf(340.0, _toolbar_panel.size.x) + 18.0) if _toolbar_panel != null else 580.0
	if rcx - float(CARD_W_PX) * 0.5 < tb_right and rcy - ship_px * 0.45 < 78.0:
		rcy = 78.0 + ship_px * 0.45
	return Vector2(rcx, rcy)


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

	var ship_targets: Dictionary = {}
	var ship_meta: Dictionary = {}
	_place_side_ships(ps, true, w, h, ship_px, lo, span, ship_targets, ship_meta)
	_place_side_ships(es, false, w, h, ship_px, lo, span, ship_targets, ship_meta)

	# 1v1 接舷實體靠攏：讀取 melee_partner_id，將配對雙方平滑貼齊中線呈舷側相靠咬合姿態
	var new_pairs: Array[Dictionary] = _collect_grapple_pairs(ps, es)
	_sync_grapple_pairs(new_pairs)
	for gp in new_pairs:
		var a_id: String = String(gp["a_id"])
		var b_id: String = String(gp["b_id"])
		if ship_targets.has(a_id) and ship_targets.has(b_id):
			var p_pt: Vector2 = ship_targets[a_id] as Vector2
			var e_pt: Vector2 = ship_targets[b_id] as Vector2
			var mid: Vector2 = (p_pt + e_pt) * 0.5
			var side_sign: float = 1.0 if (e_pt.x - p_pt.x) >= 0.0 else -1.0
			var off: Vector2 = Vector2(side_sign, -0.18).normalized() * (ship_px * GRAPPLE_SEP_RATIO * 0.5)
			ship_targets[a_id] = _clamp_ship_center(mid.x - off.x, mid.y - off.y, w, h, ship_px)
			ship_targets[b_id] = _clamp_ship_center(mid.x + off.x, mid.y + off.y, w, h, ship_px)

	# 先在目標座標上完成卡片防重疊，再統一交由位移 Tween 平滑插值，避免硬切覆蓋
	var card_targets: Dictionary = {}
	for sid_v in ship_targets.keys():
		var sid: String = String(sid_v)
		var ctr: Vector2 = ship_targets[sid] as Vector2
		var card_x: float = clampf(ctr.x - float(CARD_W_PX) * 0.5, 10.0, w - float(CARD_W_PX) - 10.0)
		var card_y: float = clampf(ctr.y + ship_px * 0.14, 72.0, h - float(CARD_H_PX) - 10.0)
		card_targets[sid] = Vector2(card_x, card_y)

	_resolve_card_overlaps_targets(w, h, card_targets)

	var centers: Dictionary = {}
	_apply_ship_and_widget_targets(ship_targets, card_targets, ship_meta, ship_px, w, h, centers)

	_sea_overlay.view = v
	_sea_overlay.ship_centers = centers
	_sync_overlay_focus()
	if _fx_canvas != null:
		_fx_canvas.queue_redraw()


func _collect_grapple_pairs(ps: Array, es: Array) -> Array[Dictionary]:
	var p_map: Dictionary = {}
	var e_map: Dictionary = {}
	for pv in ps:
		var pd: Dictionary = pv as Dictionary
		p_map[String(pd.get("ship_id", ""))] = String(pd.get("melee_partner_id", ""))
	for ev in es:
		var ed: Dictionary = ev as Dictionary
		e_map[String(ed.get("ship_id", ""))] = String(ed.get("melee_partner_id", ""))
	var seen: Dictionary = {}
	var out: Array[Dictionary] = []
	for pid_v in p_map.keys():
		var pid: String = String(pid_v)
		var partner: String = String(p_map[pid])
		if not partner.is_empty() and e_map.has(partner):
			var key: String = "%s:%s" % [pid, partner]
			if not seen.has(key):
				seen[key] = true
				out.append({"a_id": pid, "b_id": partner, "alpha": 1.0})
	for eid_v in e_map.keys():
		var eid: String = String(eid_v)
		var partner_p: String = String(e_map[eid])
		if not partner_p.is_empty() and p_map.has(partner_p):
			var key2: String = "%s:%s" % [partner_p, eid]
			if not seen.has(key2):
				seen[key2] = true
				out.append({"a_id": partner_p, "b_id": eid, "alpha": 1.0})
	return out


func _sync_grapple_pairs(new_pairs: Array[Dictionary]) -> void:
	var new_keys: Dictionary = {}
	for np in new_pairs:
		new_keys["%s:%s" % [String(np["a_id"]), String(np["b_id"])]] = true
	if not UIMotion.is_instant():
		var dying_keys: Dictionary = {}
		for dg in _dying_grapples:
			dying_keys["%s:%s" % [String(dg["a_id"]), String(dg["b_id"])]] = true
		for old_p in _grapple_pairs:
			var okey: String = "%s:%s" % [String(old_p["a_id"]), String(old_p["b_id"])]
			if not new_keys.has(okey) and not dying_keys.has(okey):
				_dying_grapples.append({"a_id": String(old_p["a_id"]), "b_id": String(old_p["b_id"]), "alpha": 1.0})
	else:
		_dying_grapples.clear()
	_grapple_pairs.clear()
	for np2 in new_pairs:
		_grapple_pairs.append(np2)


func _resolve_card_overlaps_targets(w: float, h: float, card_targets: Dictionary) -> void:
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
	for sid_v in card_targets.keys():
		var sid: String = String(sid_v)
		var pt: Vector2 = card_targets[sid] as Vector2
		var bt_n: Control = _block_tag_nodes.get(sid, null) as Control
		var extra_h: float = 0.0
		if bt_n != null and bt_n.visible:
			var bt_sz: Vector2 = bt_n.get_combined_minimum_size()
			extra_h = BLOCK_TAG_GAP_PX + maxf(22.0, maxf(bt_n.size.y, bt_sz.y))
		entries.append({"id": sid, "x": pt.x, "y": pt.y, "h": ch + extra_h})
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

	for _pass_idx in range(4):
		for i in range(entries.size()):
			var a: Dictionary = entries[i] as Dictionary
			var ax: float = float(a["x"])
			var ay: float = float(a["y"])
			var ah: float = float(a["h"])
			var y_max_a: float = maxf(y_min, h - ah - 10.0)
			for j in range(i + 1, entries.size()):
				var b: Dictionary = entries[j] as Dictionary
				var bx: float = float(b["x"])
				var by: float = float(b["y"])
				var bh: float = float(b["h"])
				var y_max_b: float = maxf(y_min, h - bh - 10.0)
				if ax < bx + cw + gap and bx < ax + cw + gap:
					var cy_a: float = ay + ah * 0.5
					var cy_b: float = by + bh * 0.5
					if cy_a <= cy_b:
						var ov: float = (ay + ah + gap) - by
						if ov > 0.0:
							ay = clampf(ay - ov * 0.5, y_min, y_max_a)
							by = clampf(by + ov * 0.5, y_min, y_max_b)
							var rem: float = (ay + ah + gap) - by
							if rem > 0.0:
								if by + rem <= y_max_b:
									by += rem
								elif ay - rem >= y_min:
									ay -= rem
							b["y"] = by
					else:
						var ov2: float = (by + bh + gap) - ay
						if ov2 > 0.0:
							by = clampf(by - ov2 * 0.5, y_min, y_max_b)
							ay = clampf(ay + ov2 * 0.5, y_min, y_max_a)
							var rem2: float = (by + bh + gap) - ay
							if rem2 > 0.0:
								if ay + rem2 <= y_max_a:
									ay += rem2
								elif by - rem2 >= y_min:
									by -= rem2
							b["y"] = by
			if tb_rect.size.x > 0.0:
				var ra := Rect2(ax, ay, cw, ah)
				if ra.intersects(tb_rect):
					ay = maxf(ay, tb_rect.end.y)
			if log_rect.size.x > 0.0:
				var ra2 := Rect2(ax, ay, cw, ah)
				if ra2.intersects(log_rect):
					ay = minf(ay, log_rect.position.y - ah)
			a["y"] = clampf(ay, y_min, y_max_a)

	for e_v in entries:
		var e: Dictionary = e_v as Dictionary
		card_targets[String(e["id"])] = Vector2(roundf(clampf(float(e["x"]), 10.0, w - cw - 10.0)), roundf(float(e["y"])))


func _place_side_ships(
		ships: Array,
		is_player: bool,
		w: float,
		h: float,
		ship_px: float,
		axis_lo: float,
		axis_span: float,
		out_targets: Dictionary,
		out_meta: Dictionary) -> void:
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
		var ctr: Vector2 = _clamp_ship_center(base_x + stagger_x, base_y + stagger_y, w, h, ship_px)
		out_targets[sid] = ctr
		out_meta[sid] = {"data": s, "is_player": is_player, "idx": i}


func _apply_ship_and_widget_targets(
		ship_targets: Dictionary,
		card_targets: Dictionary,
		ship_meta: Dictionary,
		ship_px: float,
		w: float,
		h: float,
		out_centers: Dictionary) -> void:
	var is_inst: bool = UIMotion.is_instant()
	var dur: float = _ship_move_sec()
	for sid_v in ship_targets.keys():
		var sid: String = String(sid_v)
		var meta: Dictionary = ship_meta[sid] as Dictionary
		var s: Dictionary = meta["data"] as Dictionary
		var is_player: bool = bool(meta["is_player"])
		var i: int = int(meta["idx"])
		var ctr: Vector2 = ship_targets[sid] as Vector2
		out_centers[sid] = ctr
		_last_ship_centers[sid] = ctr
		_last_ship_sizes[sid] = ship_px

		var pool: Dictionary = _cards if is_player else _enemy_rows
		if not pool.has(sid):
			continue
		var cd: Dictionary = pool[sid] as Dictionary
		var sprite: LayeredShipSprite = cd["sprite"] as LayeredShipSprite
		var is_sinking: bool = sprite.has_method("is_sinking_or_sunk") and bool(sprite.call("is_sinking_or_sunk"))
		if is_sinking:
			continue
		var stid: String = String(s.get("ship_type_id", "fuchuan"))
		var dir_code: String = _ship_heading_for_state(s, is_player)
		var is_moored: bool = bool(s.get("is_surrendered", false)) or bool(s.get("is_derelict", false))
		var cfg_sig: String = "%s|%s|%d" % [stid, dir_code, int(round(ship_px))]
		if String(cd.get("cfg_sig", "")) != cfg_sig:
			sprite.configure(_assets, stid, dir_code, "player" if is_player else "pirate", ship_px, is_moored, float(i) * 1.1)
			cd["cfg_sig"] = cfg_sig
		elif sprite.has_method("set_moored"):
			sprite.call("set_moored", is_moored)
		sprite.set_sail_hp(int(s.get("sail_cur", 100)))
		if is_moored:
			sprite.pivot_offset = sprite.size * 0.5

		var sp_tgt := Vector2(ctr.x - ship_px * 0.5, ctr.y - ship_px * 0.62)
		var card_root: Control = cd["root"] as Control
		var card_tgt: Vector2 = card_targets.get(sid, card_root.position) as Vector2
		var widget_targets: Array = []

		if is_player:
			var pal: Control = cd["palette"] as Control
			var pal_x: float = clampf(ctr.x - 64.0, 10.0, w - 138.0)
			var pal_y: float = maxf(68.0, ctr.y - ship_px * 0.62 - 68.0)
			widget_targets.append({"node": pal, "pos": Vector2(roundf(pal_x), roundf(pal_y))})
			var dbadge: Control = cd.get("derelict_badge", null) as Control
			if dbadge != null:
				var bw: float = maxf(46.0, dbadge.size.x)
				var bx: float = clampf(ctr.x - bw * 0.5, 10.0, w - bw - 10.0)
				var by: float = maxf(70.0, ctr.y - ship_px * 0.62 - 26.0)
				widget_targets.append({"node": dbadge, "pos": Vector2(roundf(bx), roundf(by))})
		else:
			var wf: TextureRect = cd.get("white_flag", null) as TextureRect
			var fx: float = clampf(ctr.x - float(WHITE_FLAG_PX) * 0.5 + 8.0, 10.0, w - float(WHITE_FLAG_PX) - 10.0)
			var fy: float = maxf(64.0, ctr.y - ship_px * 0.66 - float(WHITE_FLAG_PX) * 0.55)
			if wf != null:
				widget_targets.append({"node": wf, "pos": Vector2(roundf(fx), roundf(fy))})
			var sb: Control = cd.get("surrender_badge", null) as Control
			if sb != null:
				var sbw: float = maxf(42.0, sb.size.x)
				var sbx: float = clampf(fx + float(WHITE_FLAG_PX) + 4.0, 10.0, w - sbw - 10.0)
				var sby: float = clampf(fy + float(WHITE_FLAG_PX) * 0.35, 64.0, h - 30.0)
				widget_targets.append({"node": sb, "pos": Vector2(roundf(sbx), roundf(sby))})

		var bt_panel: Control = cd.get("block_tag", null) as Control
		if bt_panel != null:
			var bsz: Vector2 = bt_panel.get_combined_minimum_size()
			var b_w: float = maxf(54.0, maxf(bt_panel.size.x, bsz.x))
			var b_h: float = maxf(20.0, maxf(bt_panel.size.y, bsz.y))
			var b_x: float = clampf(card_tgt.x + (float(CARD_W_PX) - b_w) * 0.5, 10.0, w - b_w - 10.0)
			var b_y: float = card_tgt.y + float(CARD_H_PX) + BLOCK_TAG_GAP_PX
			var hits_log: bool = (_log_panel != null and _log_panel.visible and Rect2(b_x, b_y, b_w, b_h).intersects(Rect2(_log_panel.position, _log_panel.size).grow(4.0)))
			if b_y + b_h > h - 6.0 or hits_log:
				b_y = maxf(68.0, card_tgt.y - b_h - BLOCK_TAG_GAP_PX)
			widget_targets.append({"node": bt_panel, "pos": Vector2(roundf(b_x), roundf(b_y))})

		_kill_move_tween(sid)
		if is_inst or not _placed_once.has(sid):
			sprite.position = sp_tgt
			card_root.position = card_tgt
			for wt_v in widget_targets:
				var wt: Dictionary = wt_v as Dictionary
				(wt["node"] as Control).position = wt["pos"] as Vector2
			_placed_once[sid] = true
		else:
			var tw: Tween = create_tween()
			tw.set_parallel(true)
			tw.set_trans(Tween.TRANS_QUAD)
			tw.set_ease(Tween.EASE_OUT)
			tw.tween_property(sprite, "position", sp_tgt, dur)
			tw.tween_property(card_root, "position", card_tgt, dur)
			for wt_v2 in widget_targets:
				var wt2: Dictionary = wt_v2 as Dictionary
				tw.tween_property(wt2["node"] as Control, "position", wt2["pos"] as Vector2, dur)
			_move_tweens[sid] = tw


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
	var r_cur: int = int(v.get("rounds", 0))
	var dist_cur: int = maxi(0, int(v.get("nearest_distance", 0)))
	var sig: String = "%d:%d:%d" % [r_cur, evs.size(), dist_cur]
	if sig == _last_log_sig:
		return
	_last_log_sig = sig
	if evs.is_empty():
		if r_cur <= 0:
			_log_rtl.text = "[color=%s]兩軍列陣對峙，靜候接戰…[/color]" % LOG_TEXT_IVORY
		else:
			_log_rtl.text = "[color=%s]第%d刻 雙方迫近機動中，最近海距 %d 海丈，尚未開火交鋒[/color]" % [LOG_TEXT_IVORY, r_cur, dist_cur]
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
			_:
				lines.append("[color=%s]第%d刻[/color] [color=%s]%s[/color] 接戰異動（%s）" % [LOG_TEXT_IVORY, r_i, a_col, a_nm, kind])
	_log_rtl.text = "\n".join(lines)


# ── 特效物件池（上限循環複用）與三拍演出 ────────────────────────────────────

func _projectile_flight_sec() -> float:
	match _tactical_speed:
		SPEED_CODE_SLOW:
			return FLIGHT_SEC_SLOW
		SPEED_CODE_NORMAL:
			return FLIGHT_SEC_NORMAL
		SPEED_CODE_FAST:
			return FLIGHT_SEC_FAST
		_:
			return FLIGHT_SEC_FALLBACK


func _ship_move_sec() -> float:
	match _tactical_speed:
		SPEED_CODE_SLOW:
			return MOVE_SEC_SLOW
		SPEED_CODE_NORMAL:
			return MOVE_SEC_NORMAL
		SPEED_CODE_FAST:
			return MOVE_SEC_FAST
		_:
			return MOVE_SEC_FALLBACK


func _fire_stagger_sec() -> float:
	match _tactical_speed:
		SPEED_CODE_SLOW:
			return FIRE_STAGGER_SLOW_SEC
		SPEED_CODE_NORMAL:
			return FIRE_STAGGER_NORMAL_SEC
		SPEED_CODE_FAST:
			return FIRE_STAGGER_FAST_SEC
		_:
			return FIRE_STAGGER_NORMAL_SEC


func _init_fx_pools() -> void:
	if _fx_layer == null:
		return
	_fx_canvas = FxCanvas.new()
	_fx_canvas.name = "StageFxCanvas"
	_fx_canvas.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_fx_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fx_canvas.add_to_group("ui_decorative")
	_fx_canvas.projectiles = _active_projectiles
	_fx_canvas.grapple_pairs = _grapple_pairs
	_fx_canvas.dying_grapples = _dying_grapples
	_fx_canvas.ship_sprites = _ship_sprites
	_fx_canvas.last_centers = _last_ship_centers
	_fx_layer.add_child(_fx_canvas)

	_fx_sprite_pool.clear()
	_fx_sprite_tweens.clear()
	for i in range(FX_SPRITE_POOL_SIZE):
		var tr := TextureRect.new()
		tr.name = "FxSpritePool_%d" % i
		tr.visible = false
		tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_SCALE
		tr.add_to_group("ui_decorative")
		_fx_layer.add_child(tr)
		_fx_sprite_pool.append(tr)
		_fx_sprite_tweens.append(null)

	_float_lbl_pool.clear()
	_float_lbl_tweens.clear()
	var num_font: Font = _tb.bold_numeric_font() if _tb != null else null
	for j in range(FLOAT_LBL_POOL_SIZE):
		var lb := Label.new()
		lb.name = "FloatDmgPool_%d" % j
		lb.visible = false
		lb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		lb.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		lb.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		lb.size = Vector2(FLOAT_LBL_W_PX, FLOAT_LBL_H_PX)
		lb.custom_minimum_size = Vector2(FLOAT_LBL_W_PX, FLOAT_LBL_H_PX)
		if num_font != null:
			lb.add_theme_font_override("font", num_font)
		lb.add_theme_font_size_override("font_size", FLOAT_LBL_FS_PX)
		lb.add_theme_color_override("font_outline_color", Color(0.08, 0.06, 0.05, 0.90))
		lb.add_theme_constant_override("outline_size", FLOAT_OUTLINE_PX)
		lb.add_to_group("ui_decorative")
		if _float_layer != null:
			_float_layer.add_child(lb)
		else:
			_fx_layer.add_child(lb)
		_float_lbl_pool.append(lb)
		_float_lbl_tweens.append(null)

	_active_projectiles.clear()
	for _k in range(PROJECTILE_POOL_SIZE):
		_active_projectiles.append({"active": false})


func _reset_fx_pools() -> void:
	for p in _active_projectiles:
		p["active"] = false
	for i in range(_fx_sprite_pool.size()):
		if i < _fx_sprite_tweens.size():
			var tw: Tween = _fx_sprite_tweens[i]
			if tw != null and tw.is_valid():
				tw.kill()
			_fx_sprite_tweens[i] = null
		var tr: TextureRect = _fx_sprite_pool[i]
		if tr != null and is_instance_valid(tr):
			tr.visible = false
			tr.modulate = Color.WHITE
			tr.scale = Vector2.ONE
			tr.rotation = 0.0
	for j in range(_float_lbl_pool.size()):
		if j < _float_lbl_tweens.size():
			var ltw: Tween = _float_lbl_tweens[j]
			if ltw != null and ltw.is_valid():
				ltw.kill()
			_float_lbl_tweens[j] = null
		var lb: Label = _float_lbl_pool[j]
		if lb != null and is_instance_valid(lb):
			lb.visible = false
			lb.modulate = Color.WHITE
			lb.scale = Vector2.ONE
			lb.text = ""
	for sid_v in _move_tweens.keys().duplicate():
		_kill_move_tween(String(sid_v))
	_move_tweens.clear()
	_placed_once.clear()
	_grapple_pairs.clear()
	_dying_grapples.clear()
	_pending_round_dmg.clear()
	for gsid_v in _sinking_ghosts.keys():
		var gd: Dictionary = _sinking_ghosts[gsid_v] as Dictionary
		var gsp: Node = gd.get("sprite", null) as Node
		if gsp != null and is_instance_valid(gsp):
			gsp.queue_free()
	_sinking_ghosts.clear()
	_last_ship_centers.clear()
	_last_ship_sizes.clear()
	_clash_flip = 1
	_miss_offset_idx = 0
	if _fx_canvas != null:
		_fx_canvas.queue_redraw()


func _get_fx_pool_stats() -> Dictionary:
	var act_proj: int = 0
	for p in _active_projectiles:
		if bool(p.get("active", false)):
			act_proj += 1
	var act_sp: int = 0
	for tr in _fx_sprite_pool:
		if tr != null and tr.visible:
			act_sp += 1
	var act_lbl: int = 0
	for lb in _float_lbl_pool:
		if lb != null and lb.visible:
			act_lbl += 1
	return {
		"projectile_capacity": PROJECTILE_POOL_SIZE,
		"projectile_active": act_proj,
		"sprite_capacity": FX_SPRITE_POOL_SIZE,
		"sprite_active": act_sp,
		"label_capacity": FLOAT_LBL_POOL_SIZE,
		"label_active": act_lbl,
		"sinking_ghosts": _sinking_ghosts.size(),
	}


func _acquire_fx_sprite() -> Dictionary:
	if _fx_sprite_pool.is_empty():
		return {}
	var idx: int = _fx_sprite_cursor % _fx_sprite_pool.size()
	_fx_sprite_cursor = (idx + 1) % _fx_sprite_pool.size()
	var old_tw: Tween = _fx_sprite_tweens[idx]
	if old_tw != null and old_tw.is_valid():
		old_tw.kill()
	_fx_sprite_tweens[idx] = null
	var tr: TextureRect = _fx_sprite_pool[idx]
	tr.visible = false
	tr.rotation = 0.0
	tr.scale = Vector2.ONE
	tr.modulate = Color.WHITE
	return {"idx": idx, "node": tr}


func _acquire_float_lbl() -> Dictionary:
	if _float_lbl_pool.is_empty():
		return {}
	var idx: int = _float_lbl_cursor % _float_lbl_pool.size()
	_float_lbl_cursor = (idx + 1) % _float_lbl_pool.size()
	var old_tw: Tween = _float_lbl_tweens[idx]
	if old_tw != null and old_tw.is_valid():
		old_tw.kill()
	_float_lbl_tweens[idx] = null
	var lb: Label = _float_lbl_pool[idx]
	lb.visible = false
	lb.scale = Vector2.ONE
	lb.modulate = Color.WHITE
	lb.text = ""
	return {"idx": idx, "node": lb}


func _acquire_projectile_slot() -> int:
	var n: int = _active_projectiles.size()
	if n <= 0:
		return -1
	for off in range(n):
		var idx: int = (_projectile_cursor + off) % n
		if not bool(_active_projectiles[idx].get("active", false)):
			_projectile_cursor = (idx + 1) % n
			return idx
	var fallback_idx: int = _projectile_cursor % n
	_projectile_cursor = (fallback_idx + 1) % n
	return fallback_idx


func _find_sprite_any(sid: String) -> LayeredShipSprite:
	var live: LayeredShipSprite = _ship_sprites.get(sid, null) as LayeredShipSprite
	if live != null and is_instance_valid(live):
		return live
	if _sinking_ghosts.has(sid):
		var gd: Dictionary = _sinking_ghosts[sid] as Dictionary
		var gsp: LayeredShipSprite = gd.get("sprite", null) as LayeredShipSprite
		if gsp != null and is_instance_valid(gsp):
			return gsp
	return null


func _ship_center_any(sid: String) -> Vector2:
	var sp: LayeredShipSprite = _find_sprite_any(sid)
	if sp != null:
		return sp.position + sp.size * 0.5
	if _last_ship_centers.has(sid):
		return _last_ship_centers[sid] as Vector2
	return Vector2(-1000.0, -1000.0)


func _ship_size_any(sid: String) -> Vector2:
	var sp: LayeredShipSprite = _find_sprite_any(sid)
	if sp != null:
		return sp.size
	var sz: float = float(_last_ship_sizes.get(sid, 148.0))
	return Vector2(sz, sz)


func _play_fx_sprite(
		tex_key: String,
		pos: Vector2,
		size_px: float,
		anchor_norm: Vector2,
		dur_sec: float,
		tint: Color = Color.WHITE,
		start_scale: float = 0.65,
		end_scale: float = 1.05,
		rot_deg: float = 0.0,
		scale_y_only: bool = false,
		bounce_clash: bool = false) -> void:
	var tex: Texture2D = _assets.get_texture(tex_key)
	if tex == null:
		return
	var slot: Dictionary = _acquire_fx_sprite()
	if slot.is_empty():
		return
	var idx: int = int(slot["idx"])
	var tr: TextureRect = slot["node"] as TextureRect
	tr.texture = tex
	tr.size = Vector2(size_px, size_px)
	tr.pivot_offset = Vector2(size_px * anchor_norm.x, size_px * anchor_norm.y)
	tr.position = pos - tr.pivot_offset
	tr.rotation = 0.0 if (bounce_clash and not UIMotion.is_instant()) else deg_to_rad(rot_deg)
	tr.visible = true

	if UIMotion.is_instant():
		tr.scale = Vector2.ONE
		tr.modulate = Color(tint.r, tint.g, tint.b, 0.88)
		return

	var s_vec: Vector2 = Vector2(1.0, start_scale) if scale_y_only else Vector2(start_scale, start_scale)
	var e_vec: Vector2 = Vector2(1.0, end_scale) if scale_y_only else Vector2(end_scale, end_scale)
	tr.scale = s_vec
	tr.modulate = tint
	var tw: Tween = create_tween()
	if bounce_clash:
		tw.set_parallel(true)
		tw.tween_property(tr, "scale", Vector2(1.12, 1.12), dur_sec * 0.36).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
		tw.tween_property(tr, "rotation", deg_to_rad(rot_deg), dur_sec * 0.36).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
		tw.chain().set_parallel(true)
		tw.tween_property(tr, "scale", Vector2.ONE, dur_sec * 0.28).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN_OUT)
		tw.tween_property(tr, "modulate:a", 0.0, dur_sec * 0.64).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	else:
		tw.set_parallel(true)
		tw.tween_property(tr, "scale", e_vec, dur_sec * 0.52).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
		if tex_key == "Naval_FX_SailTearBurst":
			tw.tween_property(tr, "rotation", deg_to_rad(rot_deg + 10.0), dur_sec)
		elif tex_key == "Naval_FX_WaterSplash":
			tw.tween_property(tr, "position", tr.position + Vector2(0.0, -10.0), dur_sec * 0.7)
		tw.tween_property(tr, "modulate:a", 0.0, dur_sec * 0.70).set_delay(dur_sec * 0.30)
	tw.chain().tween_callback(func() -> void:
		if is_instance_valid(tr):
			tr.visible = false
	)
	_fx_sprite_tweens[idx] = tw


func _spawn_float_text(pos: Vector2, text_str: String, col: Color, font_size_px: int = FLOAT_LBL_FS_PX, is_inst: bool = false) -> void:
	var slot: Dictionary = _acquire_float_lbl()
	if slot.is_empty():
		return
	var idx: int = int(slot["idx"])
	var lb: Label = slot["node"] as Label
	lb.text = text_str
	lb.add_theme_font_size_override("font_size", font_size_px)
	lb.add_theme_color_override("font_color", col)
	var base_pos := Vector2(pos.x - FLOAT_LBL_W_PX * 0.5, pos.y - FLOAT_LBL_H_PX * 0.5)
	lb.position = base_pos
	lb.modulate = Color.WHITE
	lb.visible = true
	if is_inst:
		lb.position = base_pos + Vector2(0.0, -10.0)
		return
	var tw: Tween = create_tween()
	tw.set_parallel(true)
	tw.tween_property(lb, "position", base_pos + Vector2(0.0, -FLOAT_RISE_PX), FLOAT_DUR_SEC).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tw.tween_property(lb, "modulate:a", 0.0, FLOAT_DUR_SEC * 0.55).set_delay(FLOAT_DUR_SEC * 0.45)
	tw.chain().tween_callback(func() -> void:
		if is_instance_valid(lb):
			lb.visible = false
	)
	_float_lbl_tweens[idx] = tw


func _flush_merged_damage(tid: String, is_inst: bool) -> void:
	if not _pending_round_dmg.has(tid):
		return
	var rec: Dictionary = _pending_round_dmg[tid] as Dictionary
	if bool(rec.get("flushed", false)):
		return
	rec["flushed"] = true
	var base_pos: Vector2 = rec.get("pos", _ship_center_any(tid)) as Vector2
	if base_pos.x < -500.0:
		return
	var top_pt: Vector2 = base_pos + Vector2(0.0, -_ship_size_any(tid).y * 0.30)
	var row_idx: int = 0
	var hd: int = int(rec.get("hull", 0))
	var sd: int = int(rec.get("sail", 0))
	var cd_i: int = int(rec.get("crew", 0))
	if hd > 0:
		_spawn_float_text(top_pt + Vector2(0.0, -float(row_idx) * FLOAT_STACK_STEP_PX), "-%d" % hd, DMG_HULL_COL, FLOAT_LBL_FS_PX, is_inst)
		row_idx += 1
	if sd > 0:
		_spawn_float_text(top_pt + Vector2(0.0, -float(row_idx) * FLOAT_STACK_STEP_PX), "-%d" % sd, DMG_SAIL_COL, FLOAT_LBL_FS_PX, is_inst)
		row_idx += 1
	if cd_i > 0:
		_spawn_float_text(top_pt + Vector2(0.0, -float(row_idx) * FLOAT_STACK_STEP_PX), "-%d" % cd_i, DMG_CREW_COL, FLOAT_LBL_FS_PX, is_inst)


func _trigger_fire_beat1(a_sp: LayeredShipSprite, chosen_side: String, to_t: Vector2, ammo: String = "solid") -> void:
	if a_sp != null and is_instance_valid(a_sp):
		a_sp.trigger_broadside(chosen_side, to_t)
		if a_sp.has_method("trigger_recoil"):
			a_sp.call("trigger_recoil", to_t)
	AudioSvc.play_sfx_static("SFX_Combat_Cannon", ammo if not ammo.is_empty() else "solid")


func _trigger_projectile_impact(p: Dictionary, is_inst: bool) -> void:
	var kind: String = String(p.get("kind", "shot_hit"))
	var ammo: String = String(p.get("ammo", "solid"))
	var tid: String = String(p.get("target_id", ""))
	var end_pt: Vector2 = p.get("end_pt", Vector2.ZERO) as Vector2
	var to_dir: Vector2 = p.get("to_dir", Vector2.RIGHT) as Vector2
	var t_sp: LayeredShipSprite = _find_sprite_any(tid)

	if kind == "shot_miss":
		_play_fx_sprite(
			"Naval_FX_WaterSplash_Tall",
			end_pt,
			FX_SPLASH_TALL_SIZE_PX,
			Vector2(0.50, FX_SPLASH_TALL_ANCHOR_Y),
			FX_SPLASH_TALL_DUR_SEC,
			Color.WHITE,
			0.40,
			1.05,
			0.0,
			true
		)
		_play_fx_sprite(
			"Naval_FX_WaterSplash",
			end_pt + Vector2(0.0, 2.0),
			FX_SPLASH_RIPPLE_SIZE_PX,
			Vector2(0.50, 0.72),
			FX_SPLASH_RIPPLE_DUR_SEC,
			Color(1.0, 1.0, 1.0, 0.85),
			0.65,
			1.12
		)
		if _tactical_speed != SPEED_CODE_FAST:
			_spawn_float_text(end_pt + Vector2(0.0, -34.0), "落空", DMG_MISS_COL, FLOAT_MISS_FS_PX, is_inst)
		return

	if ammo == "chain":
		_play_fx_sprite(
			"Naval_FX_SailTearBurst",
			end_pt,
			FX_SAIL_TEAR_SIZE_PX,
			Vector2(0.50, 0.50),
			FX_SAIL_TEAR_DUR_SEC,
			Color.WHITE,
			0.70,
			1.08,
			-6.0
		)
		if t_sp != null and t_sp.has_method("trigger_hit_feedback"):
			t_sp.call("trigger_hit_feedback", "chain", to_dir)
		AudioSvc.play_sfx_static("SFX_Combat_SailTear")
	elif ammo == "grape":
		_play_fx_sprite(
			"Naval_FX_HitSplinter",
			end_pt,
			FX_GRAPE_SPLINTER_SIZE_PX,
			Vector2(0.50, 0.50),
			FX_GRAPE_SPLINTER_DUR_SEC,
			GRAPE_TINT_COL,
			0.65,
			1.05
		)
		if t_sp != null and t_sp.has_method("trigger_hit_feedback"):
			t_sp.call("trigger_hit_feedback", "grape", to_dir)
		AudioSvc.play_sfx_static("SFX_Combat_WoodHit")
	else:
		_play_fx_sprite(
			"Naval_FX_HitSplinter",
			end_pt,
			FX_SPLINTER_SIZE_PX,
			Vector2(0.50, 0.50),
			FX_SPLINTER_DUR_SEC,
			Color.WHITE,
			0.65,
			1.05
		)
		if t_sp != null and t_sp.has_method("trigger_hit_feedback"):
			t_sp.call("trigger_hit_feedback", "solid", to_dir)
		AudioSvc.play_sfx_static("SFX_Combat_WoodHit")

	if _pending_round_dmg.has(tid):
		var rec: Dictionary = _pending_round_dmg[tid] as Dictionary
		var rem: int = maxi(0, int(rec.get("pending_hits", 0)) - 1)
		rec["pending_hits"] = rem
		if rem == 0:
			_flush_merged_damage(tid, is_inst)


func _step_fx_projectiles(delta: float) -> bool:
	var any_active: bool = false
	for p in _active_projectiles:
		if not bool(p.get("active", false)):
			continue
		var delay_r: float = float(p.get("delay_rem", 0.0))
		if delay_r > 0.0:
			delay_r -= delta
			p["delay_rem"] = delay_r
			any_active = true
			if delay_r > 0.0:
				continue
		if not bool(p.get("fired_beat1", false)):
			p["fired_beat1"] = true
			var a_sp: LayeredShipSprite = _find_sprite_any(String(p.get("actor_id", "")))
			_trigger_fire_beat1(a_sp, String(p.get("chosen_side", "starboard")), p.get("to_dir", Vector2.RIGHT) as Vector2, String(p.get("ammo", "solid")))
		var dur: float = maxf(0.04, float(p.get("duration", FLIGHT_SEC_FALLBACK)))
		var t: float = float(p.get("t", 0.0)) + delta / dur
		if t >= 1.0:
			p["t"] = 1.0
			p["active"] = false
			_trigger_projectile_impact(p, false)
			any_active = true
		else:
			p["t"] = t
			any_active = true
	return any_active


func _step_dying_grapples(delta: float) -> bool:
	if _dying_grapples.is_empty():
		return false
	for i in range(_dying_grapples.size() - 1, -1, -1):
		var dg: Dictionary = _dying_grapples[i] as Dictionary
		var a: float = float(dg.get("alpha", 0.0)) - delta / GRAPPLE_FADE_SEC
		if a <= 0.0:
			_dying_grapples.remove_at(i)
		else:
			dg["alpha"] = a
	return true


func _step_sinking_ghosts(delta: float) -> void:
	if _sinking_ghosts.is_empty():
		return
	for sid_v in _sinking_ghosts.keys().duplicate():
		var sid: String = String(sid_v)
		var gd: Dictionary = _sinking_ghosts[sid] as Dictionary
		var rem: float = float(gd.get("rem_sec", 0.0)) - delta
		if rem <= 0.0:
			var gsp: Node = gd.get("sprite", null) as Node
			if gsp != null and is_instance_valid(gsp):
				gsp.queue_free()
			_sinking_ghosts.erase(sid)
			_last_ship_centers.erase(sid)
			_last_ship_sizes.erase(sid)
		else:
			gd["rem_sec"] = rem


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

	_pending_round_dmg.clear()
	var round_evs: Array[Dictionary] = []
	for ev_v in evs:
		var ev: Dictionary = ev_v as Dictionary
		if int(ev.get("round", -1)) == cur_round:
			round_evs.append(ev)

	# 彙整本回合各船合併傷害（同船同類單條顯示，避免飄字重疊）
	for ev_m in round_evs:
		var k_m: String = String(ev_m.get("kind", ""))
		if k_m != "shot_hit" and k_m != "melee":
			continue
		var t_id_m: String = String(ev_m.get("target_id", ""))
		if t_id_m.is_empty():
			continue
		if not _pending_round_dmg.has(t_id_m):
			_pending_round_dmg[t_id_m] = {
				"hull": 0,
				"sail": 0,
				"crew": 0,
				"pending_hits": 0,
				"pos": _ship_center_any(t_id_m),
				"flushed": false,
			}
		var bkt: Dictionary = _pending_round_dmg[t_id_m] as Dictionary
		if k_m == "shot_hit":
			bkt["hull"] = int(bkt["hull"]) + int(ev_m.get("hull_dmg_display", ev_m.get("hull_dmg", 0)))
			bkt["sail"] = int(bkt["sail"]) + int(ev_m.get("sail_dmg", 0))
		bkt["crew"] = int(bkt["crew"]) + int(ev_m.get("crew_dmg", 0))

	var miss_offsets: Array = [
		Vector2(0.46, 0.10),
		Vector2(-0.46, 0.08),
		Vector2(0.40, -0.18),
		Vector2(-0.42, -0.16),
	]
	var fire_idx: int = 0
	var melee_pairs_done: Dictionary = {}
	var flight_dur: float = _projectile_flight_sec()
	var stagger_s: float = _fire_stagger_sec()

	for ev_d in round_evs:
		var kind: String = String(ev_d.get("kind", ""))
		var aid: String = String(ev_d.get("actor_id", ""))
		var tid: String = String(ev_d.get("target_id", ""))
		if kind == "shot_hit" or kind == "shot_miss":
			var a_sp: LayeredShipSprite = _find_sprite_any(aid)
			var t_ctr: Vector2 = _ship_center_any(tid)
			if a_sp == null or t_ctr.x < -500.0:
				continue
			var a_ctr: Vector2 = a_sp.position + a_sp.size * 0.5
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
			var start_pt: Vector2 = a_sp.position + (s_avg if chosen_side == "starboard" else p_avg)

			var ammo_s: String = String(ev_d.get("ammo", "solid"))
			if ammo_s != "chain" and ammo_s != "grape":
				ammo_s = "solid"
			var t_sz: Vector2 = _ship_size_any(tid)
			var end_pt: Vector2 = t_ctr
			if kind == "shot_miss":
				var mo: Vector2 = miss_offsets[_miss_offset_idx % miss_offsets.size()] as Vector2
				_miss_offset_idx = (_miss_offset_idx + 1) % miss_offsets.size()
				end_pt = t_ctr + Vector2(t_sz.x * mo.x, t_sz.y * mo.y)
			elif ammo_s == "chain":
				end_pt = t_ctr + Vector2(0.0, t_sz.y * FX_SAIL_OFFSET_Y_RATIO)

			var dist_px: float = start_pt.distance_to(end_pt)
			var arc_h: float = clampf(dist_px * ARC_HEIGHT_RATIO, ARC_HEIGHT_MIN_PX, ARC_HEIGHT_MAX_PX)
			var ctrl_pt: Vector2 = (start_pt + end_pt) * 0.5 + Vector2(0.0, -arc_h)
			var p_data: Dictionary = {
				"active": true,
				"t": 0.0,
				"duration": flight_dur,
				"delay_rem": 0.0,
				"fired_beat1": false,
				"chosen_side": chosen_side,
				"start_pt": start_pt,
				"ctrl_pt": ctrl_pt,
				"end_pt": end_pt,
				"ammo": ammo_s,
				"kind": kind,
				"actor_id": aid,
				"target_id": tid,
				"to_dir": to_t,
			}
			if kind == "shot_hit" and _pending_round_dmg.has(tid):
				var bkt_h: Dictionary = _pending_round_dmg[tid] as Dictionary
				bkt_h["pending_hits"] = int(bkt_h["pending_hits"]) + 1
			if is_inst:
				_trigger_fire_beat1(a_sp, chosen_side, to_t, ammo_s)
				_trigger_projectile_impact(p_data, true)
			else:
				var slot_idx: int = _acquire_projectile_slot()
				if slot_idx >= 0:
					var delay_s: float = float(fire_idx) * stagger_s
					p_data["delay_rem"] = delay_s
					if fire_idx == 0:
						p_data["fired_beat1"] = true
						_trigger_fire_beat1(a_sp, chosen_side, to_t, ammo_s)
					_active_projectiles[slot_idx] = p_data
					fire_idx += 1
				else:
					_trigger_fire_beat1(a_sp, chosen_side, to_t, ammo_s)
					_trigger_projectile_impact(p_data, false)
		elif kind == "melee":
			var p_key: String = "%s:%s" % [aid, tid] if aid <= tid else "%s:%s" % [tid, aid]
			if melee_pairs_done.has(p_key):
				continue
			melee_pairs_done[p_key] = true
			var ma_ctr: Vector2 = _ship_center_any(aid)
			var mb_ctr: Vector2 = _ship_center_any(tid)
			if ma_ctr.x < -500.0 or mb_ctr.x < -500.0:
				continue
			var clash_mid: Vector2 = (ma_ctr + mb_ctr) * 0.5
			var tilt_deg: float = float(_clash_flip) * FX_CLASH_TILT_DEG
			_clash_flip = -_clash_flip
			_play_fx_sprite(
				"Naval_FX_BoardingClash",
				clash_mid,
				FX_CLASH_SIZE_PX,
				Vector2(0.50, 0.50),
				FX_CLASH_DUR_SEC,
				Color.WHITE,
				0.55,
				1.12,
				tilt_deg,
				false,
				true
			)
			var ma_sp: LayeredShipSprite = _find_sprite_any(aid)
			var mb_sp: LayeredShipSprite = _find_sprite_any(tid)
			var bump_dir: Vector2 = (mb_ctr - ma_ctr).normalized() if (mb_ctr - ma_ctr).length_squared() > 0.01 else Vector2.RIGHT
			if ma_sp != null and ma_sp.has_method("trigger_impact_bump"):
				ma_sp.call("trigger_impact_bump", bump_dir)
			if mb_sp != null and mb_sp.has_method("trigger_impact_bump"):
				mb_sp.call("trigger_impact_bump", -bump_dir)
			AudioSvc.play_sfx_static("SFX_Combat_Board")
		elif kind == "disengage":
			if not is_inst and not aid.is_empty() and not tid.is_empty():
				var dup_found: bool = false
				for dg_e in _dying_grapples:
					var da: String = String(dg_e["a_id"])
					var db: String = String(dg_e["b_id"])
					if (da == aid and db == tid) or (da == tid and db == aid):
						dup_found = true
						break
				if not dup_found:
					_dying_grapples.append({"a_id": aid, "b_id": tid, "alpha": 1.0})
		elif kind == "sunk":
			var sid_sunk: String = tid if not tid.is_empty() else aid
			var s_ctr: Vector2 = _ship_center_any(sid_sunk)
			var s_sp: LayeredShipSprite = _find_sprite_any(sid_sunk)
			if s_ctr.x > -500.0:
				_play_fx_sprite(
					"Naval_FX_HitSplinter",
					s_ctr,
					FX_SINK_SPLINTER_SIZE_PX,
					Vector2(0.50, 0.50),
					FX_SINK_SPLINTER_DUR_SEC,
					Color.WHITE,
					0.65,
					1.12
				)
				_play_fx_sprite(
					"Naval_FX_WaterSplash_Tall",
					s_ctr + Vector2(0.0, _ship_size_any(sid_sunk).y * 0.16),
					FX_SINK_SPLASH_SIZE_PX,
					Vector2(0.50, FX_SPLASH_TALL_ANCHOR_Y),
					FX_SINK_SPLASH_DUR_SEC,
					Color.WHITE,
					0.45,
					1.08,
					0.0,
					true
				)
			if s_sp != null:
				if s_sp.has_method("set_hull_pct"):
					s_sp.call("set_hull_pct", 0, true)
				if not is_inst and s_sp.has_method("trigger_sink_animation"):
					var dir_sign: float = -1.0 if String(ev_d.get("actor_side", "")) == "player" else 1.0
					s_sp.call("trigger_sink_animation", FX_SINK_ANIM_SEC, dir_sign)

	# 任何無待落地彈道之受損船（如純接舷白刃傷），立即顯示合併飄字
	for tid_v in _pending_round_dmg.keys():
		var tid_s: String = String(tid_v)
		var rec_c: Dictionary = _pending_round_dmg[tid_s] as Dictionary
		if int(rec_c.get("pending_hits", 0)) == 0:
			_flush_merged_damage(tid_s, is_inst)

	if _fx_canvas != null:
		_fx_canvas.queue_redraw()


func _spawn_water_splash(pos: Vector2) -> void:
	_play_fx_sprite(
		"Naval_FX_WaterSplash",
		pos,
		FX_SPLASH_RIPPLE_SIZE_PX,
		Vector2(0.50, 0.72),
		FX_SPLASH_RIPPLE_DUR_SEC,
		Color.WHITE,
		0.65,
		1.08
	)


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"strip": _sea_overlay,
		"sea_overlay": _sea_overlay,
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
		"fx_pool_stats": _get_fx_pool_stats(),
		"grapple_pairs": _grapple_pairs.duplicate(true),
		"outcome_banner": _outcome_banner,
		"outcome_title_lbl": _outcome_title_lbl,
		"btn_view_report": _btn_view_report,
		"btn_return_map": _btn_return_map,
		"is_outcome_frozen": _outcome_frozen,
		"block_tag_nodes": _block_tag_nodes,
	}
