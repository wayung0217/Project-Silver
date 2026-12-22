extends Control
## G9B 海戰戰況面板（x=40,y=80,w=1480,h=960）：
## 頂部 UI_Banner_Naval_RangeScroll 距離軸 [-100 ── 0 ── +100]（4 段距離帶＋船標＋整數距離＋左側脫離待命區），
## 我方艦船卡（船體／帆具 UIPhysicalBar、水手／軍械圖示、3 令、3 彈）、海寇艦列、全隊同步／自動代管／全隊破財議和。
## M7-3：艦卡以 ship_id 為鍵原地更新，不逐刻 queue_free 重建。

signal modal_closed()
signal world_state_mutated(status_msg: String)

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const Kit = preload("res://ui/world_map/stage2_ui_kit.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const BOARDING_DIST_MAX: int = 20

const RANGE_BANNER_KEY: String = "UI_Banner_Naval_RangeScroll"
## 距離軸橫幅最小高度（px，版面常數）。
const RANGE_BANNER_H_PX: int = 156
## 右欄（敵艦列）寬度（px）。
const ENEMY_COL_W_PX: int = 340
## 艦卡指令欄最小寬（px）。
const CMD_COL_W_PX: int = 330
## 艦卡資訊欄最小寬（px）。
const INFO_COL_W_PX: int = 200
const SCROLL_GUTTER_PX: int = 14
const BAR_H_PX: int = 18
const STAT_ICON_PX: int = 20
const SPACE_INTRA_PX: int = 10
const SPACE_INTER_PX: int = 20

const ORDER_DEFS: Array = [
	{"code": "board", "text": "接舷"},
	{"code": "skirmish", "text": "周旋"},
	{"code": "retreat", "text": "脫離"},
]
const AMMO_DEFS: Array = [
	{"code": "solid", "text": "實心彈", "icon": "UI_Icon_Ammo_Solid"},
	{"code": "chain", "text": "鏈彈", "icon": "UI_Icon_Ammo_Chain"},
	{"code": "grape", "text": "霰彈", "icon": "UI_Icon_Ammo_Grape"},
]

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _plaque: UIPlaqueHeader = null
var _battle_id: String = ""
var _last_audio_round: int = -1
var _last_hull_pcts: Dictionary = {}
var _last_sail_pcts: Dictionary = {}
var _was_boarding_range: bool = false

var _strip: RangeStrip = null
var _info_lbl: Label = null
var _armory_lbl: Label = null
var _btn_auto: Button = null
var _btn_ransom: Button = null
var _btn_collapse: Button = null
var _fleet_order_btns: Dictionary = {}
var _fleet_ammo_btns: Dictionary = {}
var _cards_vbox: VBoxContainer = null
var _cards: Dictionary = {}
var _enemy_vbox: VBoxContainer = null
var _enemy_rows: Dictionary = {}
var _enemy_title: Label = null
var _escaped_title: Label = null
var _escaped_lbl: Label = null
var _status_lbl: Label = null


## 距離軸（自繪：軸線、4 段距離帶刻度、船標、最近距離）。僅取整數資料。
class RangeStrip extends Control:
	const BAND_ALPHA_PCT: int = 16
	const PCT_DEN: int = 100
	const STANDBY_W_PX: int = 150
	const MARKER_R_PX: int = 8
	const AXIS_W_PX: int = 3
	const TICK_H_PX: int = 10
	const LABEL_FS_PX: int = 14
	const AUX_FS_PX: int = 12
	const LANE_GAP_PX: int = 18
	const INK: Color = Color("#2A211A")
	const INK_SUB: Color = Color("#5C4938")
	const PLAYER_C: Color = Color("#2F6B5A")
	const ENEMY_C: Color = Color("#8B2E22")
	const STANDBY_C: Color = Color("#7A6A55")
	var view: Dictionary = {}
	var font: Font = null

	func set_view(v: Dictionary) -> void:
		view = v
		queue_redraw()

	func _axis_x(x_val: int, x0: float, x1: float) -> float:
		var lo: int = int(view.get("axis_min", -100))
		var hi: int = int(view.get("axis_max", 100))
		var span: int = maxi(1, hi - lo)
		return x0 + (x1 - x0) * float(x_val - lo) / float(span)

	func _draw() -> void:
		if view.is_empty() or font == null:
			return
		var w: float = size.x
		var h: float = size.y
		var x0: float = float(STANDBY_W_PX)
		var x1: float = w - 8.0
		var ay: float = h * 0.55
		var lo: int = int(view.get("axis_min", -100))
		var hi: int = int(view.get("axis_max", 100))
		var b1: int = int(view.get("band_boarding", 20))
		var b2: int = int(view.get("band_mid", 60))
		var b3: int = int(view.get("band_long", 85))
		# 4 段距離帶（以 0 為中心對稱）：<=b1 / <=b2 / <=b3 / 其餘至 ±max 撤退線
		var edges: Array = [lo, -b3, -b2, -b1, b1, b2, b3, hi]
		var tones: Array = [0.0, 0.35, 0.7, 1.0, 0.7, 0.35, 0.0]
		for i in range(edges.size() - 1):
			var xa: float = _axis_x(int(edges[i]), x0, x1)
			var xb: float = _axis_x(int(edges[i + 1]), x0, x1)
			var tone: float = float(tones[i])
			var col := Color(0.55, 0.36, 0.2, (float(BAND_ALPHA_PCT) / float(PCT_DEN)) * (0.4 + tone))
			draw_rect(Rect2(xa, ay - 30.0, xb - xa, 60.0), col, true)
		draw_line(Vector2(x0, ay), Vector2(x1, ay), INK, float(AXIS_W_PX), true)
		for e_v in edges:
			var ex: float = _axis_x(int(e_v), x0, x1)
			draw_line(Vector2(ex, ay - float(TICK_H_PX)), Vector2(ex, ay + float(TICK_H_PX)), INK_SUB, 2.0, true)
		var zx: float = _axis_x(0, x0, x1)
		draw_line(Vector2(zx, ay - 36.0), Vector2(zx, ay + 36.0), INK, 2.0, true)
		# 軸標：-100 / 0 / +100；刻度帶界以輔助字小標於軸下
		draw_string(font, Vector2(x0 - 4.0, ay + 54.0), "%d" % lo, HORIZONTAL_ALIGNMENT_LEFT, -1, LABEL_FS_PX, INK)
		draw_string(font, Vector2(zx - 6.0, ay + 54.0), "0", HORIZONTAL_ALIGNMENT_LEFT, -1, LABEL_FS_PX, INK)
		draw_string(font, Vector2(x1 - 36.0, ay + 54.0), "+%d" % hi, HORIZONTAL_ALIGNMENT_LEFT, -1, LABEL_FS_PX, INK)
		for bnd in [b1, b2, b3]:
			var bxr: float = _axis_x(int(bnd), x0, x1)
			var bxl: float = _axis_x(-int(bnd), x0, x1)
			draw_string(font, Vector2(bxr - 8.0, ay + 54.0), "%d" % int(bnd), HORIZONTAL_ALIGNMENT_LEFT, -1, AUX_FS_PX, INK_SUB)
			draw_string(font, Vector2(bxl - 12.0, ay + 54.0), "-%d" % int(bnd), HORIZONTAL_ALIGNMENT_LEFT, -1, AUX_FS_PX, INK_SUB)
		# 船標
		var nearest_p: float = -1.0
		var nearest_e: float = -1.0
		var best_d: int = -1
		var ps: Array = view.get("player_ships", []) as Array
		var es: Array = view.get("enemy_ships", []) as Array
		for pi in range(ps.size()):
			var px: float = _axis_x(int((ps[pi] as Dictionary)["x"]), x0, x1)
			var py: float = ay - 18.0 - float(pi % 2) * float(LANE_GAP_PX)
			draw_circle(Vector2(px, py), float(MARKER_R_PX), PLAYER_C)
			draw_string(font, Vector2(px - 4.0, py + 5.0), "%d" % (pi + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, AUX_FS_PX, Color("#F1E8D6"))
		for ei in range(es.size()):
			var ex2: float = _axis_x(int((es[ei] as Dictionary)["x"]), x0, x1)
			var ey: float = ay + 18.0 + float(ei % 2) * float(LANE_GAP_PX)
			draw_circle(Vector2(ex2, ey), float(MARKER_R_PX), ENEMY_C)
			draw_string(font, Vector2(ex2 - 4.0, ey + 5.0), "%d" % (ei + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, AUX_FS_PX, Color("#F1E8D6"))
		for pv in ps:
			for ev in es:
				var d: int = absi(int((pv as Dictionary)["x"]) - int((ev as Dictionary)["x"]))
				if best_d < 0 or d < best_d:
					best_d = d
					nearest_p = _axis_x(int((pv as Dictionary)["x"]), x0, x1)
					nearest_e = _axis_x(int((ev as Dictionary)["x"]), x0, x1)
		if best_d >= 0:
			var mid_x: float = (nearest_p + nearest_e) * 0.5
			draw_string(font, Vector2(mid_x - 20.0, ay - 52.0), "距離 %d" % best_d, HORIZONTAL_ALIGNMENT_LEFT, -1, LABEL_FS_PX, INK)
		# 左側脫離待命區
		var esc: Array = view.get("escaped_ships", []) as Array
		draw_string(font, Vector2(12.0, ay - 30.0), "脫離待命（%d）" % esc.size(), HORIZONTAL_ALIGNMENT_LEFT, -1, LABEL_FS_PX, INK_SUB)
		for si in range(mini(esc.size(), 5)):
			draw_circle(Vector2(24.0 + float(si) * 22.0, ay + 4.0), float(MARKER_R_PX) - 2.0, STANDBY_C)
		draw_line(Vector2(x0 - 10.0, ay - 40.0), Vector2(x0 - 10.0, ay + 40.0), INK_SUB, 2.0, true)


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _build_ui() -> void:
	var shell: Dictionary = Kit.build_modal_shell(self, _assets, _tb, "naval_combat_modal", "NavalCombat", "海戰戰況", "")
	_backdrop = shell["backdrop"]
	_frame_panel = shell["frame"]
	_plaque = shell["plaque"]
	_plaque.close_requested.connect(close_modal)
	var body: VBoxContainer = shell["body"]
	body.add_theme_constant_override("separation", SPACE_INTRA_PX)

	# 頂部距離軸
	var banner := PanelContainer.new()
	banner.name = "RangeScrollBanner"
	banner.custom_minimum_size = Vector2(0.0, float(RANGE_BANNER_H_PX))
	var si: Array[int] = _assets.frame_safe_inset(RANGE_BANNER_KEY)
	banner.add_theme_stylebox_override("panel", _assets.build_configured_stylebox(RANGE_BANNER_KEY, [si[0], si[2], si[1], si[3]]))
	body.add_child(banner)
	_strip = RangeStrip.new()
	_strip.name = "RangeStrip"
	_strip.font = _tb.bold_font()
	_strip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_strip.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_strip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	banner.add_child(_strip)

	# 資訊列：最近距離／軍械
	var info_row := HBoxContainer.new()
	info_row.add_theme_constant_override("separation", SPACE_INTER_PX)
	body.add_child(info_row)
	_info_lbl = Kit.make_label("", 15, Kit.INK_DARK, _tb, true)
	_info_lbl.name = "CombatInfoLabel"
	info_row.add_child(_info_lbl)
	info_row.add_child(Kit.icon_rect(_assets, "UI_Icon_Stat_Armory", STAT_ICON_PX))
	_armory_lbl = Kit.make_label("", 15, Kit.INK_DARK, _tb)
	_armory_lbl.name = "CombatArmoryLabel"
	info_row.add_child(_armory_lbl)
	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	info_row.add_child(sp)
	_btn_auto = Button.new()
	_btn_auto.name = "BtnCombatAutoDelegate"
	_btn_auto.toggle_mode = true
	_btn_auto.text = "自動代管"
	_tb.style_compact_secondary_button(_btn_auto)
	Kit.attach_feedback(_btn_auto)
	_btn_auto.pressed.connect(_on_auto_pressed)
	info_row.add_child(_btn_auto)
	_btn_ransom = Button.new()
	_btn_ransom.name = "BtnCombatRansom"
	_btn_ransom.text = "全隊破財議和"
	_tb.style_compact_danger_button(_btn_ransom)
	Kit.attach_feedback(_btn_ransom)
	_btn_ransom.pressed.connect(_on_ransom_pressed)
	info_row.add_child(_btn_ransom)
	_btn_collapse = Button.new()
	_btn_collapse.name = "BtnCombatCollapse"
	_btn_collapse.text = "收合為小浮牌"
	_tb.style_compact_secondary_button(_btn_collapse)
	Kit.attach_feedback(_btn_collapse)
	_btn_collapse.pressed.connect(_on_collapse_pressed)
	info_row.add_child(_btn_collapse)

	# 全隊同步列
	var sync_row := HBoxContainer.new()
	sync_row.add_theme_constant_override("separation", SPACE_INTRA_PX)
	body.add_child(sync_row)
	sync_row.add_child(Kit.make_label("全隊同步", 14, Kit.INK_SUB, _tb, true))
	for od_v in ORDER_DEFS:
		var od: Dictionary = od_v
		var b := Button.new()
		b.name = "BtnFleetOrder_%s" % String(od["code"])
		b.text = String(od["text"])
		_tb.style_compact_secondary_button(b)
		Kit.attach_feedback(b)
		b.pressed.connect(_on_fleet_order_pressed.bind(String(od["code"])))
		sync_row.add_child(b)
		_fleet_order_btns[String(od["code"])] = b
	var sep_lbl := Control.new()
	sep_lbl.custom_minimum_size = Vector2(float(SPACE_INTER_PX), 0.0)
	sync_row.add_child(sep_lbl)
	for ad_v in AMMO_DEFS:
		var ad: Dictionary = ad_v
		var ab := Button.new()
		ab.name = "BtnFleetAmmo_%s" % String(ad["code"])
		ab.text = String(ad["text"])
		ab.icon = _assets.get_scaled_icon_texture(String(ad["icon"]), STAT_ICON_PX)
		_tb.style_compact_secondary_button(ab)
		Kit.attach_feedback(ab)
		ab.pressed.connect(_on_fleet_ammo_pressed.bind(String(ad["code"])))
		sync_row.add_child(ab)
		_fleet_ammo_btns[String(ad["code"])] = ab

	# 主體：左艦卡捲軸、右敵艦欄
	var main_row := HBoxContainer.new()
	main_row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	main_row.add_theme_constant_override("separation", SPACE_INTER_PX)
	body.add_child(main_row)

	var scroll := ScrollContainer.new()
	scroll.name = "CombatCardScroll"
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	main_row.add_child(scroll)
	_cards_vbox = VBoxContainer.new()
	_cards_vbox.name = "CombatCardsVBox"
	_cards_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cards_vbox.add_theme_constant_override("separation", SPACE_INTRA_PX)
	_tb.wrap_scroll_content(scroll, _cards_vbox, SCROLL_GUTTER_PX)

	var right := VBoxContainer.new()
	right.custom_minimum_size = Vector2(float(ENEMY_COL_W_PX), 0.0)
	right.add_theme_constant_override("separation", SPACE_INTRA_PX)
	main_row.add_child(right)
	_enemy_title = Kit.make_label("海寇艦（0）", 16, Kit.INK_DARK, _tb, true)
	_enemy_title.name = "EnemyTitle"
	right.add_child(_enemy_title)
	var escroll := ScrollContainer.new()
	escroll.name = "EnemyScroll"
	escroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	escroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right.add_child(escroll)
	_enemy_vbox = VBoxContainer.new()
	_enemy_vbox.name = "EnemyRowsVBox"
	_enemy_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_enemy_vbox.add_theme_constant_override("separation", SPACE_INTRA_PX)
	_tb.wrap_scroll_content(escroll, _enemy_vbox, SCROLL_GUTTER_PX)
	_escaped_title = Kit.make_label("脫離待命（0）", 16, Kit.INK_DARK, _tb, true)
	_escaped_title.name = "EscapedTitle"
	right.add_child(_escaped_title)
	_escaped_lbl = Kit.make_label("", 14, Kit.INK_SUB, _tb)
	_escaped_lbl.name = "EscapedLabel"
	_escaped_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	right.add_child(_escaped_lbl)

	_status_lbl = Kit.make_label("", 14, Kit.INK_SUB, _tb)
	_status_lbl.name = "CombatStatusLabel"
	body.add_child(_status_lbl)


# ── 開關 ──────────────────────────────────────────────────────────────────

func open_modal(battle_id: String = "") -> void:
	if not battle_id.is_empty():
		_session.set_combat_focus_battle(battle_id)
	_battle_id = _session.combat_focus_battle_id()
	_session.set_combat_collapsed(false)
	_last_audio_round = -1
	_last_hull_pcts.clear()
	_last_sail_pcts.clear()
	_was_boarding_range = false
	visible = true
	refresh()
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())
	AudioSvc.enter_naval_combat_overlay_static()


func close_modal() -> void:
	if not visible:
		return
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


# ── 指令 ──────────────────────────────────────────────────────────────────

func _on_order_pressed(ship_id: String, code: String) -> void:
	if _session.naval_combat_set_ship_order(_battle_id, ship_id, code):
		if code == "board":
			AudioSvc.play_sfx_static("SFX_Combat_Board")
		refresh()


func _on_ammo_pressed(ship_id: String, code: String) -> void:
	if _session.naval_combat_set_ship_ammo(_battle_id, ship_id, code):
		refresh()


func _on_fleet_order_pressed(code: String) -> void:
	_session.naval_combat_set_fleet_order(_battle_id, code)
	if code == "board":
		AudioSvc.play_sfx_static("SFX_Combat_Board")
	refresh()


func _on_fleet_ammo_pressed(code: String) -> void:
	_session.naval_combat_set_fleet_ammo(_battle_id, code)
	refresh()


func _on_auto_pressed() -> void:
	_session.naval_combat_set_auto_delegate(_battle_id, _btn_auto.button_pressed)
	refresh()


func _on_ransom_pressed() -> void:
	if _session.naval_combat_request_ransom(_battle_id):
		world_state_mutated.emit("已遞出議和文書，下一刻交割")
	refresh()


# ── 原地更新 ──────────────────────────────────────────────────────────────

func refresh() -> void:
	if _session == null or not visible and _battle_id.is_empty():
		return
	var v: Dictionary = _session.naval_combat_view(_battle_id)
	if not bool(v.get("ok", false)):
		var alt: String = _session.combat_focus_battle_id()
		if not alt.is_empty() and alt != _battle_id:
			_battle_id = alt
			v = _session.naval_combat_view(_battle_id)
	if not bool(v.get("ok", false)):
		if visible:
			close_modal()
		return
	_plaque.set_title("海戰戰況", "%s · %s" % [String(v["location_label"]), String(v["pirate_name"])])
	_strip.set_view(v)
	var nearest: int = int(v["nearest_distance"])
	_info_lbl.text = "最近敵艦距離 %s 格" % (str(nearest) if nearest >= 0 else "—")
	_armory_lbl.text = "軍械 %d／%d" % [int(v["armory_pts"]), int(v["armory_cap"])]
	_btn_auto.set_pressed_no_signal(bool(v["auto_delegate"]))
	Kit.set_btn_enabled(_btn_ransom, not bool(v["ransom_pending"]), "議和文書已遞出，待下一刻交割")
	var grape_ok: bool = bool(v["grape_allowed"])
	var grape_tip: String = "距離超過 %d 格，霰彈打不到" % int(v["grape_range"])
	Kit.set_btn_enabled(_fleet_ammo_btns["grape"] as Button, grape_ok, grape_tip)
	_sync_player_cards(v, grape_ok, grape_tip)
	_sync_enemy_rows(v)
	var esc: Array = v["escaped_ships"] as Array
	_escaped_title.text = "脫離待命（%d）" % esc.size()
	var esc_names: PackedStringArray = PackedStringArray()
	for e_v in esc:
		esc_names.append(String((e_v as Dictionary)["name_zh"]))
	_escaped_lbl.text = "、".join(esc_names)
	var cur_round: int = int(v["rounds"])
	_status_lbl.text = "交戰第 %d 刻 · 我方在場（%d）" % [cur_round, (v["player_ships"] as Array).size()]
	_emit_combat_tick_sfx(v, cur_round, nearest)


func _ammo_to_pitch_variant(ammo_code: String) -> String:
	match ammo_code:
		"solid":
			return "round_shot"
		"chain":
			return "chain_shot"
		"grape":
			return "grape_shot"
		_:
			return "default"


func _emit_combat_tick_sfx(v: Dictionary, cur_round: int, nearest: int) -> void:
	if not visible:
		return
	var ships: Array = v.get("player_ships", []) as Array
	var hull_hit: bool = false
	var sail_tear: bool = false
	var lead_ammo: String = "solid"
	if not ships.is_empty():
		lead_ammo = String((ships[0] as Dictionary).get("ammo", "solid"))
	var next_hulls: Dictionary = {}
	var next_sails: Dictionary = {}
	for s_v in ships:
		var s: Dictionary = s_v
		var sid: String = String(s.get("ship_id", ""))
		var hp: int = int(s.get("hull_pct", 100))
		var sp: int = int(s.get("sail_pct", 100))
		next_hulls[sid] = hp
		next_sails[sid] = sp
		if _last_hull_pcts.has(sid) and hp < int(_last_hull_pcts[sid]):
			hull_hit = true
		if _last_sail_pcts.has(sid) and sp < int(_last_sail_pcts[sid]):
			sail_tear = true
	var boarding_now: bool = (nearest >= 0 and nearest <= BOARDING_DIST_MAX)
	if _last_audio_round >= 0 and cur_round > _last_audio_round:
		AudioSvc.play_sfx_static("SFX_Combat_Cannon", _ammo_to_pitch_variant(lead_ammo))
		if hull_hit:
			AudioSvc.play_sfx_static("SFX_Combat_WoodHit")
		if sail_tear:
			AudioSvc.play_sfx_static("SFX_Combat_SailTear")
		if boarding_now and not _was_boarding_range:
			AudioSvc.play_sfx_static("SFX_Combat_Board")
	_last_audio_round = cur_round
	_last_hull_pcts = next_hulls
	_last_sail_pcts = next_sails
	_was_boarding_range = boarding_now


func _sync_player_cards(v: Dictionary, grape_ok: bool, grape_tip: String) -> void:
	var live: Dictionary = {}
	var ships: Array = v["player_ships"] as Array
	for s_v in ships:
		var s: Dictionary = s_v
		var sid: String = String(s["ship_id"])
		live[sid] = true
		if not _cards.has(sid):
			_cards[sid] = _make_player_card(sid)
		_update_player_card(_cards[sid] as Dictionary, s, grape_ok, grape_tip)
	for sid_v in _cards.keys():
		if not live.has(sid_v):
			var cd: Dictionary = _cards[sid_v]
			(cd["root"] as Node).queue_free()
			_cards.erase(sid_v)


func _make_player_card(sid: String) -> Dictionary:
	var card := Kit.make_card(_tb)
	card.name = "ShipCard_%s" % sid
	_cards_vbox.add_child(card)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", SPACE_INTER_PX)
	card.add_child(hb)

	var info := VBoxContainer.new()
	info.custom_minimum_size = Vector2(float(INFO_COL_W_PX), 0.0)
	info.add_theme_constant_override("separation", 4)
	hb.add_child(info)
	var name_lbl := Kit.make_label("", 16, Kit.INK_DARK, _tb, true)
	info.add_child(name_lbl)
	var crew_row := HBoxContainer.new()
	crew_row.add_theme_constant_override("separation", 6)
	crew_row.add_child(Kit.icon_rect(_assets, "UI_Icon_Stat_Crew", STAT_ICON_PX))
	var crew_lbl := Kit.make_label("", 14, Kit.INK_DARK, _tb)
	crew_row.add_child(crew_lbl)
	info.add_child(crew_row)
	var arm_row := HBoxContainer.new()
	arm_row.add_theme_constant_override("separation", 6)
	arm_row.add_child(Kit.icon_rect(_assets, "UI_Icon_Stat_Armory", STAT_ICON_PX))
	var arm_lbl := Kit.make_label("", 14, Kit.INK_DARK, _tb)
	arm_row.add_child(arm_lbl)
	info.add_child(arm_row)

	var bars := VBoxContainer.new()
	bars.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bars.alignment = BoxContainer.ALIGNMENT_CENTER
	bars.add_theme_constant_override("separation", SPACE_INTRA_PX)
	hb.add_child(bars)
	var hull_bar := UIPhysicalBar.new()
	hull_bar.setup(_assets, _tb, UIPhysicalBar.MODE_HULL, 100, "100%", "", BAR_H_PX, true)
	hull_bar.name = "HullBar"
	bars.add_child(hull_bar)
	var sail_bar := UIPhysicalBar.new()
	sail_bar.setup(_assets, _tb, UIPhysicalBar.MODE_SAIL, 100, "100%", "", BAR_H_PX, true)
	sail_bar.name = "SailBar"
	bars.add_child(sail_bar)

	var cmd := VBoxContainer.new()
	cmd.custom_minimum_size = Vector2(float(CMD_COL_W_PX), 0.0)
	cmd.add_theme_constant_override("separation", 6)
	hb.add_child(cmd)
	var order_row := HBoxContainer.new()
	order_row.add_theme_constant_override("separation", 6)
	cmd.add_child(order_row)
	var order_btns: Dictionary = {}
	for od_v in ORDER_DEFS:
		var od: Dictionary = od_v
		var b := Button.new()
		b.name = "BtnOrder_%s_%s" % [sid, String(od["code"])]
		b.text = String(od["text"])
		_tb.style_compact_inactive_subtab(b)
		Kit.attach_feedback(b)
		b.pressed.connect(_on_order_pressed.bind(sid, String(od["code"])))
		order_row.add_child(b)
		order_btns[String(od["code"])] = b
	var ammo_row := HBoxContainer.new()
	ammo_row.add_theme_constant_override("separation", 6)
	cmd.add_child(ammo_row)
	var ammo_btns: Dictionary = {}
	for ad_v in AMMO_DEFS:
		var ad: Dictionary = ad_v
		var ab := Button.new()
		ab.name = "BtnAmmo_%s_%s" % [sid, String(ad["code"])]
		ab.text = String(ad["text"])
		ab.icon = _assets.get_scaled_icon_texture(String(ad["icon"]), STAT_ICON_PX)
		_tb.style_compact_inactive_subtab(ab)
		Kit.attach_feedback(ab)
		ab.pressed.connect(_on_ammo_pressed.bind(sid, String(ad["code"])))
		ammo_row.add_child(ab)
		ammo_btns[String(ad["code"])] = ab
	return {
		"root": card, "name": name_lbl, "crew": crew_lbl, "armory": arm_lbl,
		"hull": hull_bar, "sail": sail_bar,
		"order_btns": order_btns, "ammo_btns": ammo_btns,
		"last_order": "", "last_ammo": "",
	}


func _update_player_card(cd: Dictionary, s: Dictionary, grape_ok: bool, grape_tip: String) -> void:
	(cd["name"] as Label).text = String(s["name_zh"])
	(cd["crew"] as Label).text = "水手 %d 人" % int(s["crew"])
	(cd["armory"] as Label).text = "軍械 %d" % int(s["armory_share"])
	(cd["hull"] as UIPhysicalBar).set_value(int(s["hull_pct"]), String(s["hull_text"]), "")
	(cd["sail"] as UIPhysicalBar).set_value(int(s["sail_pct"]), String(s["sail_text"]), "")
	var cur_order: String = String(s["order"])
	if String(cd["last_order"]) != cur_order:
		cd["last_order"] = cur_order
		for code_v in (cd["order_btns"] as Dictionary).keys():
			var ob: Button = (cd["order_btns"] as Dictionary)[code_v]
			if String(code_v) == cur_order:
				_tb.style_compact_active_subtab(ob)
			else:
				_tb.style_compact_inactive_subtab(ob)
	var cur_ammo: String = String(s["ammo"])
	if String(cd["last_ammo"]) != cur_ammo:
		cd["last_ammo"] = cur_ammo
		for code_v in (cd["ammo_btns"] as Dictionary).keys():
			var abt: Button = (cd["ammo_btns"] as Dictionary)[code_v]
			if String(code_v) == cur_ammo:
				_tb.style_compact_active_subtab(abt)
			else:
				_tb.style_compact_inactive_subtab(abt)
	Kit.set_btn_enabled((cd["ammo_btns"] as Dictionary)["grape"] as Button, grape_ok, grape_tip)


func _sync_enemy_rows(v: Dictionary) -> void:
	var es: Array = v["enemy_ships"] as Array
	_enemy_title.text = "海寇艦（%d）" % es.size()
	var live: Dictionary = {}
	for e_v in es:
		var e: Dictionary = e_v
		var sid: String = String(e["ship_id"])
		live[sid] = true
		if not _enemy_rows.has(sid):
			var card := Kit.make_card(_tb)
			card.name = "EnemyRow_%s" % sid
			var lbl := Kit.make_label("", 14, Kit.INK_DARK, _tb)
			lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			card.add_child(lbl)
			_enemy_vbox.add_child(card)
			_enemy_rows[sid] = {"root": card, "lbl": lbl}
		var row: Dictionary = _enemy_rows[sid]
		(row["lbl"] as Label).text = "%s\n耐久 %s · 帆具 %s · 水手 %d 人" % [String(e["name_zh"]), String(e["hull_text"]), String(e["sail_text"]), int(e["crew"])]
	for sid_v in _enemy_rows.keys():
		if not live.has(sid_v):
			((_enemy_rows[sid_v] as Dictionary)["root"] as Node).queue_free()
			_enemy_rows.erase(sid_v)


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"strip": _strip,
		"info_label": _info_lbl,
		"cards": _cards,
		"enemy_rows": _enemy_rows,
		"btn_auto": _btn_auto,
		"btn_ransom": _btn_ransom,
		"btn_collapse": _btn_collapse,
		"fleet_order_btns": _fleet_order_btns,
		"fleet_ammo_btns": _fleet_ammo_btns,
	}
