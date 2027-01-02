extends Control
## G31B 掌櫃通報泡泡與六分類消音總匣（原 NotificationFeed 升級版）：
## 1. 常駐於世界大海圖左下角之掌櫃頭像圓鈕（UI_Icon_Captain）與未讀數量朱印徽章；
## 2. 整合海戰交戰緊湊紅銅戰況籤（平時隱藏，進行中且戰術視窗收合時顯示於泡泡上方）；
## 3. 單一輕量對話氣泡（VISIBLE_MAX = 1，防洗版絕不堆疊，附「同類消音」與「關閉」，6 秒自動收斂回圓鈕）；
## 4. 點擊圓鈕展開「掌櫃通報總匣」（六分類籤、消音開關、全部已讀、保留 16px 捲軸安全軌道）。

signal notice_activated(nid: int)

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const Kit = preload("res://ui/world_map/stage2_ui_kit.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")

const BANNER_KEY: String = "UI_Banner_Toast_Notice"
const COMBAT_ICON_KEY: String = "UI_Icon_Fleet_Combat"
const DEFAULT_AVATAR_KEY: String = "UI_Icon_Steward_Avatar"
const MEDALLION_FRAME_KEY: String = "UI_Frame_Steward_Medallion"

## 同時顯示之未讀氣泡上限（防洗版，最多 1 則）。
const VISIBLE_MAX: int = 1
## 預設尺寸常數（實際執行時優先讀取 ui_theme_palette.json）。
const BANNER_W_PX: int = 410
const BANNER_H_PX: int = 104
const BANNER_GAP_PX: int = 12
const DEFAULT_BUBBLE_SIZE_PX: int = 68
const DEFAULT_AVATAR_SCALE_PCT: int = 85
const DEFAULT_DRAWER_W_PX: int = 540
const DEFAULT_DRAWER_H_PX: int = 460
const DEFAULT_DRAWER_GAP_PX: int = 12
const DEFAULT_AUTO_HIDE_MS: int = 6000
const URGENT_AUTO_HIDE_MULT: float = 2.0
const TOAST_FADE_OUT_SEC: float = 0.8
const MSEC_PER_SEC: float = 1000.0
const SCROLL_GUTTER_PX: int = 16
const COMBAT_BTN_MIN_H_PX: int = 40
const COMBAT_BTN_MIN_W_PX: int = 320
## G34B REQ-09：掌櫃青銅圓徽右上角圓形硃砂未讀計數點常數
const UNREAD_BADGE_DIAMETER_PX: float = 25.0
const UNREAD_BADGE_BORDER_W_PX: float = 1.6
const UNREAD_BADGE_FILL: Color = Color("#8E261E")
const UNREAD_BADGE_BORDER: Color = Color("#D4B47A")
const UNREAD_BADGE_TEXT_COLOR: Color = Color("#FFF8EB")
const UNREAD_BADGE_SINGLE_FS_PX: int = 13
const UNREAD_BADGE_OVERFLOW_FS_PX: int = 12
const UNREAD_BADGE_CAP: int = 9
const UNREAD_BADGE_ANGLE_RAD: float = -PI * 0.25
const UNREAD_BADGE_RIM_RATIO: float = 0.45
const URGENT_RING_OUTSET_PX: float = 5.0
const URGENT_RING_TINT: Color = Color(1.0, 0.22, 0.14, 0.95)
const URGENT_PULSE_SPEED_RAD: float = 4.2
const URGENT_PULSE_MIN_ALPHA: float = 0.45
const URGENT_PULSE_MAX_ALPHA: float = 1.0
const URGENT_INSTANT_ALPHA: float = 0.95
const TAB_BAR_H_PX: int = 34
const TAB_PAD_H_PX: int = 6
const TAB_SEP_PX: int = 4
const CIVIC_TAB_STRETCH: float = 1.45

const TITLE_INK_KEY: String = "bronze_tab_ink"
const BODY_INK_KEY: String = "net_profit_highlight"
const TITLE_FS_PX: int = 15
const BODY_FS_PX: int = 14
const INTERACTIVE_FS_PX: int = 14
const READ_CARD_TINT: Color = Color(0.86, 0.83, 0.78, 1.0)
const READ_INK: Color = Color("#4A3C30")
const UNREAD_TAG_INK: Color = Color("#7A2319")
const BUBBLE_NORMAL_TINT: Color = Color(1.0, 1.0, 1.0, 1.0)
const BUBBLE_HOVER_TINT: Color = Color(1.12, 1.08, 1.0, 1.0)
const BUBBLE_PRESS_TINT: Color = Color(0.88, 0.84, 0.78, 1.0)

const CATEGORY_ORDER: Array[String] = ["all", "combat", "monthly", "route", "industry", "civic"]
const CATEGORY_LABELS: Dictionary = {
	"all": "全部",
	"combat": "海戰",
	"monthly": "月結",
	"route": "航線",
	"industry": "實業",
	"civic": "急單政商",
}
const CATEGORY_TABS: Array = [
	{"id": "all", "label": "全部"},
	{"id": "combat", "label": "海戰"},
	{"id": "monthly", "label": "月結"},
	{"id": "route", "label": "航線"},
	{"id": "industry", "label": "實業"},
	{"id": "civic", "label": "急單政商"},
]

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _callbacks: Dictionary = {}

var _avatar_icon_key: String = DEFAULT_AVATAR_KEY
var _bubble_sz: int = DEFAULT_BUBBLE_SIZE_PX
var _toast_w: int = BANNER_W_PX
var _toast_h: int = BANNER_H_PX
var _auto_hide_sec: float = float(DEFAULT_AUTO_HIDE_MS) / MSEC_PER_SEC
var _drawer_w: int = DEFAULT_DRAWER_W_PX
var _drawer_h: int = DEFAULT_DRAWER_H_PX
var _gap: int = DEFAULT_DRAWER_GAP_PX

class StewardUnreadDot extends Control:
	const ARC_SEGMENTS: int = 48
	var _fill_color: Color = Color("#8E261E")
	var _border_color: Color = Color("#D4B47A")
	var _text_color: Color = Color("#FFF8EB")
	var _border_width: float = 1.6
	var _font: Font = null
	var _font_size: int = 12
	var _text: String = ""

	func setup(p_diameter: float, p_fill: Color, p_border: Color, p_border_w: float, p_text_col: Color, p_font: Font, p_font_size: int) -> void:
		_fill_color = p_fill
		_border_color = p_border
		_border_width = p_border_w
		_text_color = p_text_col
		_font = p_font
		_font_size = p_font_size
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		custom_minimum_size = Vector2(p_diameter, p_diameter)
		size = custom_minimum_size
		queue_redraw()

	func set_count_text(txt: String, font_sz: int = -1) -> void:
		_text = txt
		if font_sz > 0:
			_font_size = font_sz
		queue_redraw()

	func get_badge_text() -> String:
		return _text

	func _draw() -> void:
		var d: float = minf(size.x, size.y)
		if d <= 2.0:
			return
		var c: Vector2 = size * 0.5
		var fill_r: float = d * 0.5 - _border_width * 0.5
		draw_circle(c, fill_r, _fill_color, true, -1.0, true)
		draw_arc(c, fill_r, 0.0, TAU, ARC_SEGMENTS, _border_color, _border_width, true)
		if _font != null and not _text.is_empty():
			var tw: float = _font.get_string_size(_text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, _font_size).x
			var asc: float = _font.get_ascent(_font_size)
			var desc: float = _font.get_descent(_font_size)
			var tx: float = (size.x - tw) * 0.5
			var ty: float = (size.y - (asc + desc)) * 0.5 + asc
			draw_string(_font, Vector2(tx, ty), _text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, _font_size, _text_color)


var _bubble_btn: Button = null
var _avatar_rect: TextureRect = null
var _medallion_frame: TextureRect = null
var _unread_badge: StewardUnreadDot = null
var _urgent_ring: TextureRect = null
var _urgent_pulse_active: bool = false
var _urgent_pulse_phase: float = 0.0
var _combat_btn: Button = null
var _combat_callback: Callable = Callable()
var _combat_active: bool = false

var _banners: Dictionary = {}
var _dying: Array = []
var _active_toast_nid: int = -1
var _toast_elapsed_sec: float = 0.0
var _toast_hovered: bool = false
var _active_toast_is_urgent: bool = false
var _auto_hidden_nids: Dictionary = {}

var _drawer_panel: PanelContainer = null
var _drawer_open: bool = false
var _drawer_tab_bar: UITabBar = null
var _mute_summary_lbl: Label = null
var _btn_toggle_mute: Button = null
var _btn_mark_all: Button = null
var _drawer_scroll: ScrollContainer = null
var _drawer_list: VBoxContainer = null
var _filter_category: String = "all"
var _muted_categories: Dictionary = {}
var _last_drawer_sig: String = ""
var _last_unread_count: int = -1


static func normalize_category(raw_cat: String, kind: String = "", target_kind: String = "") -> String:
	var s: String = raw_cat.strip_edges().to_lower()
	if s.is_empty():
		s = kind.strip_edges().to_lower()
	match s:
		"all":
			return "all"
		"combat", "naval", "battle", "battle_start", "battle_end", "battle_live", "battle_report":
			return "combat"
		"monthly", "monthly_report", "accounting", "finance":
			return "monthly"
		"route", "auto_route", "auto_route_pause", "shipping", "voyage":
			return "route"
		"industry", "shipbuilding", "ship_ready", "warehouse", "workshop", "housing", "shipyard", "construction":
			return "industry"
		"civic", "urgent", "urgent_order", "procurement", "polity", "governor", "yamen", "order", "permit_tier_up":
			return "civic"
	var tk: String = target_kind.strip_edges().to_lower()
	match tk:
		"battle_live", "battle_report":
			return "combat"
		"accounting":
			return "monthly"
		"auto_route":
			return "route"
		"shipyard", "workshop", "warehouse", "housing":
			return "industry"
		"yamen", "port":
			return "civic"
	return "civic"


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder, p_callbacks: Dictionary = {}) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_callbacks = p_callbacks.duplicate()
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	var cfg: Dictionary = _assets.manifest_config() if _assets != null else {}
	_avatar_icon_key = String(cfg.get("steward_avatar_icon_key", DEFAULT_AVATAR_KEY))
	_bubble_sz = maxi(48, int(cfg.get("steward_bubble_size", DEFAULT_BUBBLE_SIZE_PX)))
	_toast_w = maxi(340, int(cfg.get("steward_toast_width", BANNER_W_PX)))
	_toast_h = clampi(int(cfg.get("steward_toast_height", BANNER_H_PX)), 96, 116)
	_auto_hide_sec = maxf(1.0, float(int(cfg.get("steward_toast_auto_hide_ms", DEFAULT_AUTO_HIDE_MS))) / MSEC_PER_SEC)
	_drawer_w = maxi(480, int(cfg.get("steward_drawer_width", DEFAULT_DRAWER_W_PX)))
	_drawer_h = maxi(380, int(cfg.get("steward_drawer_height", DEFAULT_DRAWER_H_PX)))
	_gap = maxi(8, int(cfg.get("steward_drawer_gap", DEFAULT_DRAWER_GAP_PX)))

	var total_w: float = maxf(float(_drawer_w), float(_bubble_sz + _gap + _toast_w))
	var total_h: float = float(_bubble_sz + _gap + _drawer_h)
	custom_minimum_size = Vector2(total_w, total_h)
	size = custom_minimum_size

	_clear_own_children()
	_build_steward_bubble()
	_build_combat_status_button()
	_build_notice_drawer()
	_sync_layout_positions()
	refresh(true)


func _clear_own_children() -> void:
	for ch in get_children():
		remove_child(ch)
		ch.queue_free()
	_banners.clear()
	_dying.clear()
	_active_toast_nid = -1
	_last_drawer_sig = ""


func _build_steward_bubble() -> void:
	_bubble_btn = Button.new()
	_bubble_btn.name = "BtnStewardBubble"
	_bubble_btn.custom_minimum_size = Vector2(float(_bubble_sz), float(_bubble_sz))
	_bubble_btn.size = _bubble_btn.custom_minimum_size
	_bubble_btn.pivot_offset = _bubble_btn.size * 0.5
	_bubble_btn.focus_mode = Control.FOCUS_NONE
	_bubble_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_bubble_btn.tooltip_text = "掌櫃通報總匣（點擊展開）"

	var empty_sb := StyleBoxEmpty.new()
	_bubble_btn.add_theme_stylebox_override("normal", empty_sb)
	_bubble_btn.add_theme_stylebox_override("hover", empty_sb)
	_bubble_btn.add_theme_stylebox_override("pressed", empty_sb)
	_bubble_btn.add_theme_stylebox_override("focus", empty_sb)
	UIMotion.attach_button_feedback(_bubble_btn)
	_bubble_btn.mouse_entered.connect(func() -> void:
		if _medallion_frame != null:
			_medallion_frame.modulate = BUBBLE_HOVER_TINT
		if _avatar_rect != null:
			_avatar_rect.modulate = BUBBLE_HOVER_TINT)
	_bubble_btn.mouse_exited.connect(func() -> void:
		if _medallion_frame != null:
			_medallion_frame.modulate = BUBBLE_NORMAL_TINT
		if _avatar_rect != null:
			_avatar_rect.modulate = BUBBLE_NORMAL_TINT)
	_bubble_btn.button_down.connect(func() -> void:
		if _medallion_frame != null:
			_medallion_frame.modulate = BUBBLE_PRESS_TINT
		if _avatar_rect != null:
			_avatar_rect.modulate = BUBBLE_PRESS_TINT)
	_bubble_btn.button_up.connect(func() -> void:
		if _medallion_frame != null:
			_medallion_frame.modulate = BUBBLE_NORMAL_TINT
		if _avatar_rect != null:
			_avatar_rect.modulate = BUBBLE_NORMAL_TINT)
	_bubble_btn.pressed.connect(_on_bubble_pressed)
	add_child(_bubble_btn)

	var cfg: Dictionary = _assets.manifest_config() if _assets != null else {}
	var frame_key: String = String(cfg.get("steward_frame_icon_key", MEDALLION_FRAME_KEY))
	var avatar_scale_pct: int = clampi(int(cfg.get("steward_avatar_scale_pct", DEFAULT_AVATAR_SCALE_PCT)), 50, 100)
	var ring_px: int = _bubble_sz + int(URGENT_RING_OUTSET_PX * 2.0)

	# 外圍硃砂急警光環（僅在有未讀沉船／全滅 urgent_red_ring 事件時顯示）
	_urgent_ring = TextureRect.new()
	_urgent_ring.name = "StewardUrgentRing"
	_urgent_ring.texture = _assets.get_scaled_icon_texture(frame_key, ring_px)
	_urgent_ring.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_urgent_ring.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_urgent_ring.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_urgent_ring.offset_left = -URGENT_RING_OUTSET_PX
	_urgent_ring.offset_top = -URGENT_RING_OUTSET_PX
	_urgent_ring.offset_right = URGENT_RING_OUTSET_PX
	_urgent_ring.offset_bottom = URGENT_RING_OUTSET_PX
	_urgent_ring.self_modulate = URGENT_RING_TINT
	_urgent_ring.modulate = Color(1.0, 1.0, 1.0, URGENT_INSTANT_ALPHA)
	_urgent_ring.visible = false
	_urgent_ring.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_urgent_ring.add_to_group("ui_decorative")
	_bubble_btn.add_child(_urgent_ring)

	# 底層：大掌櫃圓像（依設定 85% 比例置中嵌於銅徽內徑）
	var icon_px: int = maxi(32, int((_bubble_sz * avatar_scale_pct) / 100))
	var inset_px: float = maxf(2.0, float(_bubble_sz - icon_px) * 0.5)
	_avatar_rect = TextureRect.new()
	_avatar_rect.name = "StewardAvatarIcon"
	_avatar_rect.texture = _assets.get_scaled_icon_texture(_avatar_icon_key, icon_px)
	_avatar_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_avatar_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_avatar_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_avatar_rect.offset_left = inset_px
	_avatar_rect.offset_top = inset_px
	_avatar_rect.offset_right = -inset_px
	_avatar_rect.offset_bottom = -inset_px
	_avatar_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_avatar_rect.add_to_group("ui_decorative")
	_bubble_btn.add_child(_avatar_rect)

	# 頂層：大掌櫃古銅圓框
	_medallion_frame = TextureRect.new()
	_medallion_frame.name = "StewardMedallionFrame"
	_medallion_frame.texture = _assets.get_scaled_icon_texture(frame_key, _bubble_sz)
	_medallion_frame.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_medallion_frame.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_medallion_frame.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_medallion_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_medallion_frame.add_to_group("ui_decorative")
	_bubble_btn.add_child(_medallion_frame)

	# G34B REQ-09：右上角圓形硃砂未讀計數徽章（純向量反鋸齒圓形＋細古銅金邊）
	_unread_badge = StewardUnreadDot.new()
	_unread_badge.name = "StewardUnreadBadge"
	_unread_badge.visible = false
	var badge_font: Font = _tb.bold_font() if _tb != null else null
	_unread_badge.setup(
		UNREAD_BADGE_DIAMETER_PX,
		UNREAD_BADGE_FILL,
		UNREAD_BADGE_BORDER,
		UNREAD_BADGE_BORDER_W_PX,
		UNREAD_BADGE_TEXT_COLOR,
		badge_font,
		UNREAD_BADGE_SINGLE_FS_PX
	)
	add_child(_unread_badge)


func _build_combat_status_button() -> void:
	_combat_btn = Button.new()
	_combat_btn.name = "CombatStatusBtn"
	_combat_btn.visible = false
	_combat_btn.icon = _assets.get_scaled_icon_texture(COMBAT_ICON_KEY, 20)
	_combat_btn.custom_minimum_size = Vector2(float(COMBAT_BTN_MIN_W_PX), float(COMBAT_BTN_MIN_H_PX))
	_combat_btn.focus_mode = Control.FOCUS_NONE
	_combat_btn.add_theme_font_size_override("font_size", INTERACTIVE_FS_PX)
	_tb.style_compact_danger_button(_combat_btn, [12, 6])
	Kit.attach_feedback(_combat_btn)
	_combat_btn.pressed.connect(_on_combat_btn_pressed)
	add_child(_combat_btn)


func _build_notice_drawer() -> void:
	_drawer_panel = PanelContainer.new()
	_drawer_panel.name = "StewardNoticeDrawer"
	_drawer_panel.visible = false
	_drawer_panel.custom_minimum_size = Vector2(float(_drawer_w), float(_drawer_h))
	_drawer_panel.size = Vector2(float(_drawer_w), float(_drawer_h))
	_drawer_panel.clip_contents = true
	_drawer_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_drawer_panel)
	add_child(_drawer_panel)

	var root_vb := VBoxContainer.new()
	root_vb.name = "DrawerRootVBox"
	root_vb.add_theme_constant_override("separation", 6)
	_drawer_panel.add_child(root_vb)

	var plaque := UIPlaqueHeader.new()
	plaque.setup(_assets, _tb, "掌櫃通報總匣", "", true, true)
	plaque.close_requested.connect(close_drawer)
	root_vb.add_child(plaque)
	var btn_close: Button = plaque.get_close_button()
	if btn_close != null:
		btn_close.name = "BtnCloseStewardDrawer"

	_drawer_tab_bar = UITabBar.new()
	_drawer_tab_bar.name = "DrawerCategoryTabBar"
	_drawer_tab_bar.setup(_assets, _tb, CATEGORY_TABS, 0, true, TAB_BAR_H_PX, TAB_PAD_H_PX)
	_drawer_tab_bar.add_theme_constant_override("separation", TAB_SEP_PX)
	var t_btns: Array[Button] = _drawer_tab_bar.get_buttons()
	for i in range(t_btns.size()):
		var tb_btn: Button = t_btns[i]
		tb_btn.add_theme_font_size_override("font_size", INTERACTIVE_FS_PX)
		if i == t_btns.size() - 1:
			tb_btn.size_flags_stretch_ratio = CIVIC_TAB_STRETCH
	_drawer_tab_bar.tab_changed.connect(_on_drawer_tab_changed)
	root_vb.add_child(_drawer_tab_bar)

	var ctrl_row := HBoxContainer.new()
	ctrl_row.name = "DrawerControlRow"
	ctrl_row.add_theme_constant_override("separation", 8)
	root_vb.add_child(ctrl_row)

	_mute_summary_lbl = Kit.make_label("", 13, Kit.INK_SUB, _tb)
	_mute_summary_lbl.name = "DrawerMuteSummary"
	_mute_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mute_summary_lbl.clip_text = true
	_mute_summary_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	ctrl_row.add_child(_mute_summary_lbl)

	_btn_toggle_mute = Button.new()
	_btn_toggle_mute.name = "BtnToggleCatMute"
	_btn_toggle_mute.visible = false
	_btn_toggle_mute.custom_minimum_size = Vector2(180.0, 32.0)
	_btn_toggle_mute.focus_mode = Control.FOCUS_NONE
	_btn_toggle_mute.add_theme_font_size_override("font_size", INTERACTIVE_FS_PX)
	_tb.style_compact_secondary_button(_btn_toggle_mute, [10, 4])
	Kit.attach_feedback(_btn_toggle_mute)
	_btn_toggle_mute.pressed.connect(_on_toggle_current_cat_mute)
	ctrl_row.add_child(_btn_toggle_mute)

	_btn_mark_all = Button.new()
	_btn_mark_all.name = "BtnClearAllNotices"
	_btn_mark_all.text = "全部已讀"
	_btn_mark_all.custom_minimum_size = Vector2(96.0, 32.0)
	_btn_mark_all.focus_mode = Control.FOCUS_NONE
	_btn_mark_all.add_theme_font_size_override("font_size", INTERACTIVE_FS_PX)
	_tb.style_compact_secondary_button(_btn_mark_all, [10, 4])
	Kit.attach_feedback(_btn_mark_all)
	_btn_mark_all.pressed.connect(clear_all_unread)
	ctrl_row.add_child(_btn_mark_all)

	var div := UIInkDivider.new()
	div.setup(_assets, 4, 2)
	root_vb.add_child(div)

	_drawer_scroll = ScrollContainer.new()
	_drawer_scroll.name = "DrawerNoticeScroll"
	_drawer_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_drawer_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_drawer_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root_vb.add_child(_drawer_scroll)

	var gutter := MarginContainer.new()
	gutter.name = "DrawerScrollGutter"
	gutter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	gutter.add_theme_constant_override("margin_right", SCROLL_GUTTER_PX)
	_drawer_scroll.add_child(gutter)

	_drawer_list = VBoxContainer.new()
	_drawer_list.name = "DrawerNoticeList"
	_drawer_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_drawer_list.add_theme_constant_override("separation", 8)
	gutter.add_child(_drawer_list)


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		_sync_layout_positions()


func _sync_layout_positions() -> void:
	if _bubble_btn == null:
		return
	var base_y: float = size.y - float(_bubble_sz)
	_bubble_btn.position = Vector2(0.0, base_y)
	_bubble_btn.pivot_offset = _bubble_btn.size * 0.5
	if _unread_badge != null:
		var r_med: float = float(_bubble_sz) * UNREAD_BADGE_RIM_RATIO
		var cx_med: float = float(_bubble_sz) * 0.5
		var cy_med: float = base_y + float(_bubble_sz) * 0.5
		var bd: float = UNREAD_BADGE_DIAMETER_PX
		_unread_badge.position = Vector2(
			cx_med + cos(UNREAD_BADGE_ANGLE_RAD) * r_med - bd * 0.5,
			cy_med + sin(UNREAD_BADGE_ANGLE_RAD) * r_med - bd * 0.5
		)
	if _drawer_panel != null:
		var dpos := Vector2(0.0, base_y - float(_gap) - float(_drawer_h))
		_drawer_panel.position = dpos
		_drawer_panel.set_meta(UIMotion.META_BASE_POS, dpos)
	if _combat_btn != null:
		var cpos: Vector2
		if _drawer_open:
			cpos = Vector2(float(_bubble_sz + _gap), size.y - float(COMBAT_BTN_MIN_H_PX) - 10.0)
		else:
			var toast_showing: bool = (_active_toast_nid >= 0 and _banners.has(_active_toast_nid))
			if toast_showing:
				cpos = Vector2(0.0, size.y - float(maxi(_bubble_sz, _toast_h)) - float(_gap) - float(COMBAT_BTN_MIN_H_PX))
			else:
				cpos = Vector2(0.0, base_y - float(_gap) - float(COMBAT_BTN_MIN_H_PX))
		_combat_btn.position = cpos


func _toast_slot_pos() -> Vector2:
	return Vector2(float(_bubble_sz + _gap), size.y - float(_toast_h))


func _process(delta: float) -> void:
	if _urgent_ring != null and _urgent_pulse_active:
		if UIMotion.is_instant():
			_urgent_ring.modulate.a = URGENT_INSTANT_ALPHA
		else:
			_urgent_pulse_phase += delta * URGENT_PULSE_SPEED_RAD
			var wave: float = (sin(_urgent_pulse_phase) + 1.0) * 0.5
			_urgent_ring.modulate.a = lerpf(URGENT_PULSE_MIN_ALPHA, URGENT_PULSE_MAX_ALPHA, wave)
	if _drawer_open or UIMotion.is_instant() or _active_toast_nid < 0:
		return
	tick_toast_fade(delta)


## 推進單一氣泡自動淡出計時（一般 6 秒、急報 12 秒；末段 0.8 秒漸隱，收合後保留於總匣並維持急報紅環）。
func tick_toast_fade(delta: float) -> void:
	if _active_toast_nid < 0 or not _banners.has(_active_toast_nid) or _toast_hovered:
		return
	var bn: PanelContainer = _banners[_active_toast_nid] as PanelContainer
	if bn == null or not is_instance_valid(bn):
		return
	_toast_elapsed_sec += maxf(0.0, delta)
	var limit_sec: float = _auto_hide_sec * (URGENT_AUTO_HIDE_MULT if _active_toast_is_urgent else 1.0)
	var fade_start: float = maxf(0.0, limit_sec - TOAST_FADE_OUT_SEC)
	if _toast_elapsed_sec >= limit_sec:
		_auto_hidden_nids[_active_toast_nid] = true
		_close_active_toast()
		_sync_layout_positions()
	elif _toast_elapsed_sec >= fade_start:
		var t_fade: float = clampf((_toast_elapsed_sec - fade_start) / TOAST_FADE_OUT_SEC, 0.0, 1.0)
		bn.modulate.a = 1.0 - t_fade
	else:
		bn.modulate.a = 1.0


func _close_active_toast() -> void:
	if _active_toast_nid < 0:
		return
	var nid: int = _active_toast_nid
	_active_toast_nid = -1
	_toast_elapsed_sec = 0.0
	_toast_hovered = false
	_active_toast_is_urgent = false
	if _banners.has(nid):
		var old: PanelContainer = _banners[nid]
		_banners.erase(nid)
		UIMotion.close_drawer(old, false, UIMotion.is_instant())
		if UIMotion.is_instant():
			if is_instance_valid(old):
				remove_child(old)
				old.queue_free()
		else:
			_dying.append(old)


func _make_banner(n: Dictionary) -> PanelContainer:
	var nid: int = int(n["nid"])
	var cat: String = _notice_category(n)
	var p := PanelContainer.new()
	p.name = "NoticeBanner_%d" % nid
	var si: Array[int] = _assets.frame_safe_inset(BANNER_KEY)
	var pad_t: int = mini(si[1], 12)
	var pad_b: int = mini(si[3], 12)
	p.add_theme_stylebox_override("panel", _assets.build_configured_stylebox(BANNER_KEY, [si[0], si[2], pad_t, pad_b]))
	p.custom_minimum_size = Vector2(float(_toast_w), float(_toast_h))
	p.size = p.custom_minimum_size
	p.clip_contents = false
	p.mouse_filter = Control.MOUSE_FILTER_STOP
	p.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	p.mouse_entered.connect(func() -> void:
		_toast_hovered = true
		p.modulate.a = 1.0)
	p.mouse_exited.connect(func() -> void: _toast_hovered = false)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	p.add_child(vb)

	var top_hb := HBoxContainer.new()
	top_hb.add_theme_constant_override("separation", 6)
	top_hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_child(top_hb)

	var t := Kit.make_label(String(n.get("title", "")), TITLE_FS_PX, _assets.color_of(TITLE_INK_KEY, Color("#FFF8EB")), _tb, true)
	t.name = "NoticeTitle"
	t.custom_minimum_size = Vector2(0.0, 22.0)
	t.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	t.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	t.clip_text = true
	t.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	t.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_hb.add_child(t)

	var btn_mute := Button.new()
	btn_mute.name = "BtnMuteCat_%d" % nid
	btn_mute.text = "同類消音"
	btn_mute.tooltip_text = "不再彈出「%s」類氣泡，紀錄仍保留於總匣" % String(CATEGORY_LABELS.get(cat, "此"))
	btn_mute.custom_minimum_size = Vector2(82.0, 28.0)
	btn_mute.focus_mode = Control.FOCUS_NONE
	btn_mute.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(btn_mute, [6, 2])
	Kit.attach_feedback(btn_mute)
	btn_mute.pressed.connect(func() -> void: _mute_category_from_toast(cat))
	top_hb.add_child(btn_mute)

	var btn_x := Button.new()
	btn_x.name = "BtnCloseNotice_%d" % nid
	btn_x.text = "×"
	btn_x.tooltip_text = "關閉氣泡（紀錄仍保留於總匣）"
	btn_x.custom_minimum_size = Vector2(32.0, 28.0)
	btn_x.focus_mode = Control.FOCUS_NONE
	btn_x.add_theme_font_size_override("font_size", 16)
	_tb.style_compact_secondary_button(btn_x, [4, 2])
	Kit.attach_feedback(btn_x)
	btn_x.pressed.connect(func() -> void: dismiss(nid))
	top_hb.add_child(btn_x)

	var b := Kit.make_label(_format_notice_body(n), 12, _assets.color_of(BODY_INK_KEY, Color("#EAD09E")), _tb)
	b.name = "NoticeBody"
	b.custom_minimum_size = Vector2(0.0, 28.0)
	b.clip_text = false
	b.max_lines_visible = 2
	b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.size_flags_vertical = Control.SIZE_EXPAND_FILL
	b.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_child(b)

	p.gui_input.connect(_on_banner_input.bind(nid))
	return p


func _on_banner_input(ev: InputEvent, nid: int) -> void:
	if ev is InputEventMouseButton and (ev as InputEventMouseButton).pressed and (ev as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
		activate(nid)


func _on_bubble_pressed() -> void:
	AudioSvc.play_sfx_static("SFX_UI_BronzeClick")
	if _drawer_open:
		close_drawer()
	else:
		open_drawer()


func _on_combat_btn_pressed() -> void:
	AudioSvc.play_sfx_static("SFX_UI_BronzeClick")
	if _combat_callback.is_valid():
		_combat_callback.call()


func _on_drawer_tab_changed(_idx: int, tab_id: String) -> void:
	set_filter_category(tab_id)


func _on_toggle_current_cat_mute() -> void:
	if _filter_category == "all":
		return
	AudioSvc.play_sfx_static("SFX_UI_BronzeClick")
	var next_muted: bool = not is_category_muted(_filter_category)
	_set_category_muted(_filter_category, next_muted)
	refresh(true)


func _mute_category_from_toast(cat: String) -> void:
	AudioSvc.play_sfx_static("SFX_UI_BronzeClick")
	_set_category_muted(cat, true)
	refresh(true)


func open_drawer() -> void:
	if _drawer_panel == null:
		return
	_drawer_open = true
	_close_active_toast()
	_sync_layout_positions()
	_refresh_drawer_content(true)
	UIMotion.open_drawer(_drawer_panel, false, UIMotion.is_instant())


func close_drawer() -> void:
	if _drawer_panel == null:
		return
	_drawer_open = false
	UIMotion.close_drawer(_drawer_panel, false, UIMotion.is_instant())
	_sync_layout_positions()


func is_drawer_open() -> bool:
	return _drawer_open


func set_filter_category(cat: String) -> void:
	var norm: String = normalize_category(cat)
	if not CATEGORY_ORDER.has(norm):
		norm = "all"
	_filter_category = norm
	if _drawer_tab_bar != null:
		var idx: int = CATEGORY_ORDER.find(_filter_category)
		if idx >= 0 and _drawer_tab_bar.active_index() != idx:
			_drawer_tab_bar.set_active_index(idx, false)
	_refresh_drawer_content(true)


func active_filter_category() -> String:
	return _filter_category


func set_active_combat_tag(show_tag: bool, label_text: String, on_click: Callable = Callable()) -> void:
	_combat_active = show_tag
	_combat_callback = on_click
	if _combat_btn == null:
		return
	if show_tag and not label_text.is_empty():
		if _combat_btn.text != label_text:
			_combat_btn.text = label_text
		if not _combat_btn.visible:
			_combat_btn.visible = true
	else:
		if _combat_btn.visible:
			_combat_btn.visible = false
	_sync_layout_positions()


## 單筆關閉：標為已讀並播放按鈕音效，不開啟目標彈窗。
func dismiss(nid: Variant) -> void:
	var nid_i: int = int(nid)
	AudioSvc.play_sfx_static("SFX_UI_BronzeClick")
	_session_dismiss_notice(nid_i)
	if _active_toast_nid == nid_i:
		_close_active_toast()
	refresh(true)


## 一鍵全部已讀。
func clear_all_unread() -> void:
	AudioSvc.play_sfx_static("SFX_UI_BronzeClick")
	_session_mark_all_read()
	_close_active_toast()
	refresh(true)


## 點擊或程式觸發：標為已讀並通知上層開啟對應目標。
func activate(nid: Variant) -> void:
	var nid_i: int = int(nid)
	_session_mark_notice_read(nid_i)
	if _active_toast_nid == nid_i:
		_close_active_toast()
	notice_activated.emit(nid_i)
	var cb_v: Variant = _callbacks.get("on_notice_activated", Callable())
	if cb_v is Callable and (cb_v as Callable).is_valid():
		(cb_v as Callable).call(nid_i)
	refresh(true)


func refresh(force: bool = false) -> void:
	if _session == null:
		return
	for d_v in _dying.duplicate():
		var d: Control = d_v
		if not is_instance_valid(d) or not d.visible:
			if is_instance_valid(d):
				if d.get_parent() == self:
					remove_child(d)
				d.queue_free()
			_dying.erase(d_v)

	var all_notices: Array = _session_list_notices()
	var unread_total: int = _session_unread_count()
	_update_unread_badge(unread_total)

	var any_urgent_red: bool = false
	for nu_v in all_notices:
		var nu: Dictionary = nu_v as Dictionary
		if not bool(nu.get("read", false)) and bool(nu.get("urgent_red_ring", false)):
			any_urgent_red = true
			break
	if _urgent_ring != null:
		_urgent_ring.visible = any_urgent_red
		_urgent_pulse_active = any_urgent_red
		if any_urgent_red:
			if UIMotion.is_instant():
				_urgent_ring.modulate.a = URGENT_INSTANT_ALPHA
		else:
			_urgent_pulse_phase = 0.0
			_urgent_ring.modulate.a = URGENT_INSTANT_ALPHA

	# 選擇最新 1 則未讀通報作為氣泡：急報（urgent_red_ring，豁免消音）優先，其次要報（pinned），最後一般未讀非消音且未自動收斂者
	var chosen: Dictionary = {}
	if not _drawer_open:
		var chosen_urgent: Dictionary = {}
		var chosen_pinned: Dictionary = {}
		var chosen_normal: Dictionary = {}
		for i in range(all_notices.size() - 1, -1, -1):
			var n: Dictionary = all_notices[i] as Dictionary
			if bool(n.get("read", false)):
				continue
			var nid_c: int = int(n.get("nid", -1))
			if nid_c < 0:
				continue
			var is_red: bool = bool(n.get("urgent_red_ring", false))
			var is_pin: bool = bool(n.get("pinned", false))
			var is_muted: bool = is_category_muted(_notice_category(n))
			var is_auto_hidden: bool = (not UIMotion.is_instant() and _auto_hidden_nids.has(nid_c))
			if is_red:
				if not is_auto_hidden and chosen_urgent.is_empty():
					chosen_urgent = n
					break
			elif is_pin:
				if not is_muted and not is_auto_hidden and chosen_pinned.is_empty():
					chosen_pinned = n
			else:
				if not is_muted and not is_auto_hidden and chosen_normal.is_empty():
					chosen_normal = n
		if not chosen_urgent.is_empty():
			chosen = chosen_urgent
		elif not chosen_pinned.is_empty():
			chosen = chosen_pinned
		else:
			chosen = chosen_normal

	if chosen.is_empty():
		_close_active_toast()
	else:
		var cid: int = int(chosen["nid"])
		var pos: Vector2 = _toast_slot_pos()
		if _active_toast_nid != cid:
			_close_active_toast()
			var bn: PanelContainer = _make_banner(chosen)
			add_child(bn)
			bn.position = pos
			bn.set_meta(UIMotion.META_BASE_POS, pos)
			_banners[cid] = bn
			_active_toast_nid = cid
			_toast_elapsed_sec = 0.0
			_toast_hovered = false
			_active_toast_is_urgent = bool(chosen.get("urgent_red_ring", false))
			bn.modulate.a = 1.0
			UIMotion.open_drawer(bn, false, UIMotion.is_instant())
			if not UIMotion.is_instant():
				AudioSvc.play_sfx_static("SFX_Notice_Alert")
		else:
			var ex: PanelContainer = _banners[cid]
			var tl: Label = ex.find_child("NoticeTitle", true, false) as Label
			if tl != null:
				tl.text = String(chosen.get("title", ""))
			var bl: Label = ex.find_child("NoticeBody", true, false) as Label
			if bl != null:
				bl.text = _format_notice_body(chosen)
			if ex.position != pos and not ex.has_meta(UIMotion.META_TWEEN):
				ex.position = pos
			ex.set_meta(UIMotion.META_BASE_POS, pos)

	if _drawer_open or force:
		_refresh_drawer_content(force, all_notices)
	_sync_layout_positions()


func _update_unread_badge(unread_total: int) -> void:
	if _unread_badge == null:
		return
	if unread_total != _last_unread_count:
		_last_unread_count = unread_total
		if unread_total <= 0:
			_unread_badge.visible = false
			_unread_badge.set_count_text("", UNREAD_BADGE_SINGLE_FS_PX)
		elif unread_total > UNREAD_BADGE_CAP:
			_unread_badge.visible = true
			_unread_badge.set_count_text("%d+" % UNREAD_BADGE_CAP, UNREAD_BADGE_OVERFLOW_FS_PX)
		else:
			_unread_badge.visible = true
			_unread_badge.set_count_text(str(unread_total), UNREAD_BADGE_SINGLE_FS_PX)
		if _bubble_btn != null:
			_bubble_btn.tooltip_text = ("掌櫃通報總匣（未讀 %d 則）" % unread_total) if unread_total > 0 else "掌櫃通報總匣（點擊展開）"


func _refresh_drawer_content(force: bool = false, preloaded: Variant = null) -> void:
	if _drawer_list == null or _session == null:
		return
	var all_notices: Array = preloaded as Array if preloaded is Array else _session_list_notices()

	# 消音狀態列
	if _filter_category == "all":
		if _btn_toggle_mute != null:
			_btn_toggle_mute.visible = false
		if _mute_summary_lbl != null:
			var muted_names: PackedStringArray = PackedStringArray()
			for cat_id in CATEGORY_ORDER:
				if cat_id != "all" and is_category_muted(cat_id):
					muted_names.append(String(CATEGORY_LABELS[cat_id]))
			if muted_names.is_empty():
				_mute_summary_lbl.text = "氣泡提醒：五類皆已開啟"
			else:
				_mute_summary_lbl.text = "已消音：%s" % "、".join(muted_names)
			_mute_summary_lbl.tooltip_text = "點選上方分類籤可個別開關氣泡提醒"
	else:
		var cat_lbl: String = String(CATEGORY_LABELS.get(_filter_category, _filter_category))
		var muted: bool = is_category_muted(_filter_category)
		if _mute_summary_lbl != null:
			_mute_summary_lbl.text = "%s類氣泡提醒" % cat_lbl
			_mute_summary_lbl.tooltip_text = ""
		if _btn_toggle_mute != null:
			_btn_toggle_mute.visible = true
			if muted:
				_btn_toggle_mute.text = "已消音（僅留紀錄）"
				_tb.style_compact_secondary_button(_btn_toggle_mute, [10, 4])
			else:
				_btn_toggle_mute.text = "氣泡提醒：開啟"
				_tb.style_compact_primary_button(_btn_toggle_mute, [10, 4])

	var unread_priority: Array = []
	var unread_normal: Array = []
	var read_items: Array = []
	for i in range(all_notices.size() - 1, -1, -1):
		var n: Dictionary = all_notices[i] as Dictionary
		if _filter_category != "all" and _notice_category(n) != _filter_category:
			continue
		if bool(n.get("read", false)):
			read_items.append(n)
		elif bool(n.get("urgent_red_ring", false)) or bool(n.get("pinned", false)):
			unread_priority.append(n)
		else:
			unread_normal.append(n)
	var filtered: Array = []
	filtered.append_array(unread_priority)
	filtered.append_array(unread_normal)
	filtered.append_array(read_items)

	if _btn_mark_all != null:
		var any_unread: bool = _session_unread_count() > 0
		Kit.set_btn_enabled(_btn_mark_all, any_unread, "目前無未讀通報")

	var sig_parts: PackedStringArray = PackedStringArray()
	sig_parts.append(_filter_category)
	for n_v in filtered:
		var nd: Dictionary = n_v as Dictionary
		sig_parts.append("%d:%d:%d:%d:%d:%s:%s" % [
			int(nd.get("nid", -1)),
			1 if bool(nd.get("read", false)) else 0,
			1 if bool(nd.get("pinned", false)) else 0,
			1 if bool(nd.get("urgent_red_ring", false)) else 0,
			int(nd.get("repeat_count", 1)),
			String(nd.get("title", "")),
			String(nd.get("body", "")),
		])
	var new_sig: String = "\n".join(sig_parts)
	if not force and new_sig == _last_drawer_sig:
		return
	_last_drawer_sig = new_sig

	for ch in _drawer_list.get_children():
		_drawer_list.remove_child(ch)
		ch.queue_free()

	if filtered.is_empty():
		var empty_lbl := Kit.make_label("目前無相關通報紀錄", 14, Kit.INK_SUB, _tb)
		empty_lbl.name = "DrawerEmptyLabel"
		empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		empty_lbl.custom_minimum_size = Vector2(0.0, 72.0)
		empty_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_drawer_list.add_child(empty_lbl)
		return

	var tpd: int = maxi(1, _session.ticks_per_day()) if _session.has_method("ticks_per_day") else 1
	for n_v in filtered:
		var n: Dictionary = n_v as Dictionary
		_drawer_list.add_child(_make_drawer_row(n, tpd))


func _format_notice_body(n: Dictionary) -> String:
	var body: String = String(n.get("body", ""))
	var rep: int = maxi(1, int(n.get("repeat_count", 1)))
	if rep > 1 and not ("累計" in body and "次" in body):
		if body.is_empty():
			return "累計 %d 次" % rep
		return "%s（累計 %d 次）" % [body, rep]
	return body


func _make_drawer_row(n: Dictionary, tpd: int) -> PanelContainer:
	var nid: int = int(n.get("nid", -1))
	var is_read: bool = bool(n.get("read", false))
	var is_red_ring: bool = bool(n.get("urgent_red_ring", false))
	var is_pinned: bool = bool(n.get("pinned", false))
	var cat: String = _notice_category(n)
	var cat_zh: String = String(CATEGORY_LABELS.get(cat, "通報"))
	var day_num: int = int(n.get("day", -1))
	if day_num < 0:
		day_num = int(n.get("tick", 0)) / tpd + 1

	var card := PanelContainer.new()
	card.name = "DrawerNoticeCard_%d" % nid
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var tint: Color = READ_CARD_TINT if is_read else Kit.CARD_TINT
	card.add_theme_stylebox_override("panel", _tb.make_recessed_card_stylebox(12, 6, tint))
	card.mouse_filter = Control.MOUSE_FILTER_STOP
	card.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	card.tooltip_text = "點擊查閱並跳轉"

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 3)
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	card.add_child(vb)

	var top_hb := HBoxContainer.new()
	top_hb.add_theme_constant_override("separation", 8)
	top_hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_child(top_hb)

	var tag_txt: String = "第 %d 日　%s" % [day_num, cat_zh]
	if not is_read and is_red_ring:
		tag_txt = "急報　" + tag_txt
	elif not is_read and is_pinned:
		tag_txt = "要報　" + tag_txt
	var tag_lbl := Kit.make_label(
		tag_txt,
		12,
		READ_INK if is_read else UNREAD_TAG_INK,
		_tb,
		not is_read
	)
	tag_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_hb.add_child(tag_lbl)

	var title_lbl := Kit.make_label(
		String(n.get("title", "")),
		14,
		READ_INK if is_read else Kit.INK_DARK,
		_tb,
		not is_read
	)
	title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_lbl.clip_text = true
	title_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_hb.add_child(title_lbl)

	var state_lbl := Kit.make_label(
		"已讀" if is_read else "未讀",
		12,
		READ_INK if is_read else UNREAD_TAG_INK,
		_tb,
		not is_read
	)
	state_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_hb.add_child(state_lbl)

	var body_lbl := Kit.make_label(
		_format_notice_body(n),
		14,
		READ_INK if is_read else Kit.INK_SUB,
		_tb
	)
	body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_child(body_lbl)

	card.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and (ev as InputEventMouseButton).pressed and (ev as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			activate(nid)
	)
	return card


func _notice_category(n: Dictionary) -> String:
	return normalize_category(
		String(n.get("category", "")),
		String(n.get("kind", "")),
		String(n.get("target_kind", ""))
	)


func is_category_muted(cat: String) -> bool:
	var norm: String = normalize_category(cat)
	if norm == "all":
		return false
	if _session != null and _session.has_method("is_notice_category_muted"):
		return bool(_session.call("is_notice_category_muted", norm))
	return bool(_muted_categories.get(norm, false))


func _set_category_muted(cat: String, muted: bool) -> void:
	var norm: String = normalize_category(cat)
	if norm == "all":
		return
	_muted_categories[norm] = muted
	if _session != null and _session.has_method("set_notice_category_muted"):
		_session.call("set_notice_category_muted", norm, muted)


func _session_list_notices() -> Array:
	if _session == null:
		return []
	if _session.has_method("list_notices"):
		var r: Variant = _session.call("list_notices")
		if r is Array:
			return r as Array
	if _session.has_method("notices_all"):
		return _session.notices_all()
	return []


func _session_unread_count() -> int:
	if _session == null:
		return 0
	if _session.has_method("unread_notice_count"):
		return int(_session.call("unread_notice_count"))
	if _session.has_method("notices_unread_count"):
		return _session.notices_unread_count()
	return 0


func _session_mark_notice_read(nid: int) -> void:
	if _session == null:
		return
	if _session.has_method("mark_notice_read"):
		_session.call("mark_notice_read", nid)
	elif _session.has_method("notice_mark_read"):
		_session.notice_mark_read(nid)


func _session_dismiss_notice(nid: int) -> void:
	if _session == null:
		return
	if _session.has_method("dismiss_notice"):
		_session.call("dismiss_notice", nid)
	elif _session.has_method("mark_notice_read"):
		_session.call("mark_notice_read", nid)
	elif _session.has_method("notice_mark_read"):
		_session.notice_mark_read(nid)


func _session_mark_all_read() -> void:
	if _session == null:
		return
	if _session.has_method("mark_all_notices_read"):
		_session.call("mark_all_notices_read")
	elif _session.has_method("notices_mark_all_read"):
		_session.notices_mark_all_read()


func banner_count() -> int:
	return _banners.size()


func get_banner(nid: Variant) -> Control:
	if _banners.has(nid):
		return _banners[nid] as Control
	var nid_i: int = int(nid)
	return _banners.get(nid_i, null) as Control


func get_clear_all_button() -> Button:
	return _btn_mark_all


func get_steward_bubble() -> Button:
	return _bubble_btn


func get_drawer() -> Control:
	return _drawer_panel


func get_combat_status_button() -> Button:
	return _combat_btn


func get_unread_badge() -> Control:
	return _unread_badge
