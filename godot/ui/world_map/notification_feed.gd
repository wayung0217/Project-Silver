extends Control
## G9B 商行訊息匣（NotificationCenter 前台）：以 UI_Banner_Toast_Notice 橫幅在地圖右上滑入未讀訊息，
## 不搶焦點、不強制彈窗；點擊橫幅＝標為已讀並請求開啟對應目標。
## 以訊息編號為鍵原地更新；新橫幅經 UIMotion.open_drawer 滑入（支援 instant_mode）。

signal notice_activated(nid: int)

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const Kit = preload("res://ui/world_map/stage2_ui_kit.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")

const BANNER_KEY: String = "UI_Banner_Toast_Notice"
## 同時顯示之未讀橫幅上限（UI 表現層）。
const VISIBLE_MAX: int = 3
## 橫幅尺寸（px；比例同母圖 640x128）。
const BANNER_W_PX: int = 480
const BANNER_H_PX: int = 96
const BANNER_GAP_PX: int = 10
## 深檀木橫幅上之淺米字色（取自全域色盤，保對比度）。
const TITLE_INK_KEY: String = "bronze_tab_ink"
const BODY_INK_KEY: String = "net_profit_highlight"
const TITLE_FS_PX: int = 15
const BODY_FS_PX: int = 14

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _banners: Dictionary = {}
var _dying: Array = []
var _more_lbl: Label = null
var _btn_clear_all: Button = null


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	custom_minimum_size = Vector2(float(BANNER_W_PX), 0.0)
	_more_lbl = Kit.make_label("", 13, Kit.INK_SUB, _tb)
	_more_lbl.name = "NoticeMoreLabel"
	_more_lbl.visible = false
	add_child(_more_lbl)

	_btn_clear_all = Button.new()
	_btn_clear_all.name = "BtnClearAllNotices"
	_btn_clear_all.text = "清除未讀"
	_btn_clear_all.visible = false
	_btn_clear_all.custom_minimum_size = Vector2(102.0, 28.0)
	_btn_clear_all.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_clear_all, [10, 3], "regular")
	UIMotion.attach_button_feedback(_btn_clear_all)
	_btn_clear_all.pressed.connect(clear_all_unread)
	add_child(_btn_clear_all)


func _slot_pos(idx: int) -> Vector2:
	return Vector2(0.0, float(idx * (BANNER_H_PX + BANNER_GAP_PX)))


func _make_banner(n: Dictionary) -> PanelContainer:
	var nid: int = int(n["nid"])
	var p := PanelContainer.new()
	p.name = "NoticeBanner_%d" % nid
	var si: Array[int] = _assets.frame_safe_inset(BANNER_KEY)
	p.add_theme_stylebox_override("panel", _assets.build_configured_stylebox(BANNER_KEY, [si[0], si[2], si[1], si[3]]))
	p.custom_minimum_size = Vector2(float(BANNER_W_PX), float(BANNER_H_PX))
	p.size = p.custom_minimum_size
	p.mouse_filter = Control.MOUSE_FILTER_STOP
	p.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	p.add_child(vb)

	var top_hb := HBoxContainer.new()
	top_hb.add_theme_constant_override("separation", 6)
	top_hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_child(top_hb)

	var t := Kit.make_label(String(n["title"]), TITLE_FS_PX, _assets.color_of(TITLE_INK_KEY), _tb, true)
	t.name = "NoticeTitle"
	t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	t.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_hb.add_child(t)

	var btn_x := Button.new()
	btn_x.name = "BtnCloseNotice_%d" % nid
	btn_x.text = "關閉"
	btn_x.custom_minimum_size = Vector2(56.0, 24.0)
	btn_x.focus_mode = Control.FOCUS_NONE
	btn_x.add_theme_font_size_override("font_size", 14)
	_tb.style_compact_secondary_button(btn_x, [6, 2])
	UIMotion.attach_button_feedback(btn_x)
	btn_x.pressed.connect(func() -> void: dismiss(nid))
	top_hb.add_child(btn_x)

	var b := Kit.make_label(String(n["body"]), BODY_FS_PX, _assets.color_of(BODY_INK_KEY), _tb)
	b.name = "NoticeBody"
	b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	b.clip_text = true
	b.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_child(b)
	p.gui_input.connect(_on_banner_input.bind(nid))
	return p


func _on_banner_input(ev: InputEvent, nid: int) -> void:
	if ev is InputEventMouseButton and (ev as InputEventMouseButton).pressed and (ev as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
		activate(nid)


## 單筆關閉：僅標為已讀並播放 G10 按鈕音效，不開啟目標彈窗。
func dismiss(nid: int) -> void:
	AudioSvc.play_sfx_static("SFX_UI_BronzeClick")
	_session.notice_mark_read(nid)
	refresh()


## 一鍵清除未讀。
func clear_all_unread() -> void:
	AudioSvc.play_sfx_static("SFX_UI_BronzeClick")
	_session.notices_mark_all_read()
	refresh()


## 點擊或程式觸發：標為已讀並通知上層開啟對應目標。
func activate(nid: int) -> void:
	_session.notice_mark_read(nid)
	notice_activated.emit(nid)
	refresh()


func refresh() -> void:
	if _session == null:
		return
	for d_v in _dying.duplicate():
		var d: Control = d_v
		if not is_instance_valid(d) or not d.visible:
			if is_instance_valid(d):
				d.queue_free()
			_dying.erase(d_v)
	var unread: Array = []
	for n_v in _session.notices_all():
		if not bool((n_v as Dictionary).get("read", false)):
			unread.append(n_v)
	var shown: Array = unread.slice(maxi(0, unread.size() - VISIBLE_MAX))
	var live: Dictionary = {}
	for i in range(shown.size()):
		var n: Dictionary = shown[i]
		var nid: int = int(n["nid"])
		live[nid] = true
		var pos: Vector2 = _slot_pos(i)
		if not _banners.has(nid):
			var bn: PanelContainer = _make_banner(n)
			add_child(bn)
			bn.position = pos
			bn.set_meta(UIMotion.META_BASE_POS, pos)
			_banners[nid] = bn
			UIMotion.open_drawer(bn, true, UIMotion.is_instant())
			if not UIMotion.is_instant():
				AudioSvc.play_sfx_static("SFX_Notice_Alert")
		else:
			var ex: PanelContainer = _banners[nid]
			var tl: Label = ex.find_child("NoticeTitle", true, false) as Label
			if tl != null:
				tl.text = String(n["title"])
			var bl: Label = ex.find_child("NoticeBody", true, false) as Label
			if bl != null:
				bl.text = String(n["body"])
			if ex.position != pos and not ex.has_meta(UIMotion.META_TWEEN):
				ex.position = pos
			ex.set_meta(UIMotion.META_BASE_POS, pos)
	for nid_v in _banners.keys():
		if not live.has(nid_v):
			var old: PanelContainer = _banners[nid_v]
			_banners.erase(nid_v)
			UIMotion.close_drawer(old, true, UIMotion.is_instant())
			if UIMotion.is_instant():
				old.queue_free()
			else:
				_dying.append(old)
	var hidden_n: int = unread.size() - shown.size()
	var foot_pos: Vector2 = _slot_pos(shown.size())
	_more_lbl.visible = hidden_n > 0
	_more_lbl.text = "另有未讀（%d）" % hidden_n
	_more_lbl.position = foot_pos + Vector2(0.0, 4.0)
	if _btn_clear_all != null:
		_btn_clear_all.visible = unread.size() >= 2
		_btn_clear_all.position = foot_pos + Vector2(float(BANNER_W_PX) - 102.0, 0.0)


func banner_count() -> int:
	return _banners.size()


func get_banner(nid: int) -> Control:
	return _banners.get(nid, null) as Control


func get_clear_all_button() -> Button:
	return _btn_clear_all
