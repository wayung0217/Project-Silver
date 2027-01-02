extends Control
## G9B 酒館彈窗：水手招募（含 3 態自動補員）／軍械補給（一鍵補滿、自動補軍械與單價上限）／海寇風聲。
## 內框一律素宣紙 UI_Frame_Paper_Plain_Ruled（UIPaperGridFrame 預設），嚴禁方格紙。
## 風聲僅在本號船隊停泊於該港時顯示（戰爭迷霧）。M7-3：列表以鍵值原地更新。

signal modal_closed()
signal world_state_mutated(status_msg: String)

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const Kit = preload("res://ui/world_map/stage2_ui_kit.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")

const SCROLL_GUTTER_PX: int = 14
const STAT_ICON_PX: int = 22
const BAR_H_PX: int = 18
const SPACE_INTRA_PX: int = 10
const SPACE_INTER_PX: int = 20
const RUMOR_COL_W_PX: int = 360
const AUTO_MODES: Array = [
	{"code": "off", "text": "不自動補員"},
	{"code": "min_crew", "text": "補至最低編制"},
	{"code": "max_crew", "text": "補至滿員"},
]

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _port_id: String = ""
var _fleet_id: String = ""

var _backdrop: ColorRect = null
var _frame_panel: PanelContainer = null
var _plaque: UIPlaqueHeader = null
var _fleet_row: HBoxContainer = null
var _fleet_btns: Dictionary = {}
var _pool_lbl: Label = null
var _fee_lbl: Label = null
var _crew_lbl: Label = null
var _btn_recruit_n: Button = null
var _btn_recruit_fill: Button = null
var _auto_btns: Dictionary = {}
var _armory_bar: UIPhysicalBar = null
var _armory_lbl: Label = null
var _btn_resupply: Button = null
var _btn_auto_armory: Button = null
var _btn_cap_minus: Button = null
var _btn_cap_plus: Button = null
var _cap_lbl: Label = null
var _rumor_vbox: VBoxContainer = null
var _rumor_rows: Dictionary = {}
var _rumor_empty_box: VBoxContainer = null
var _rumor_empty_lbl: Label = null
var _status_lbl: Label = null
var _no_fleet_lbl: Label = null
var _controls_box: VBoxContainer = null
var _left_scroll: ScrollContainer = null


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	_build_ui()


func _build_ui() -> void:
	var shell: Dictionary = Kit.build_modal_shell(self, _assets, _tb, "tavern_modal", "Tavern", "酒館", "")
	_backdrop = shell["backdrop"]
	_frame_panel = shell["frame"]
	_plaque = shell["plaque"]
	_plaque.close_requested.connect(close_modal)
	var btn_close: Button = _plaque.get_close_button()
	if btn_close != null:
		btn_close.tooltip_text = "關閉（Esc 或右鍵）"
	var body: VBoxContainer = shell["body"]
	body.add_theme_constant_override("separation", SPACE_INTRA_PX)

	_fleet_row = HBoxContainer.new()
	_fleet_row.name = "TavernFleetRow"
	_fleet_row.add_theme_constant_override("separation", SPACE_INTRA_PX)
	body.add_child(_fleet_row)

	_no_fleet_lbl = Kit.make_label("須有本號船隊停泊本港，方可打探消息", 15, Kit.INK_SUB, _tb)
	_no_fleet_lbl.name = "TavernNoFleetLabel"
	body.add_child(_no_fleet_lbl)

	var main_row := HBoxContainer.new()
	main_row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	main_row.add_theme_constant_override("separation", SPACE_INTER_PX)
	body.add_child(main_row)

	var lscroll := ScrollContainer.new()
	lscroll.name = "TavernLeftScroll"
	lscroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lscroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	lscroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	main_row.add_child(lscroll)
	_left_scroll = lscroll
	_controls_box = VBoxContainer.new()
	_controls_box.name = "TavernControls"
	_controls_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_controls_box.add_theme_constant_override("separation", SPACE_INTER_PX)
	_tb.wrap_scroll_content(lscroll, _controls_box, SCROLL_GUTTER_PX)

	_build_sailor_card()
	_build_armory_card()

	var right := VBoxContainer.new()
	right.custom_minimum_size = Vector2(float(RUMOR_COL_W_PX), 0.0)
	right.add_theme_constant_override("separation", SPACE_INTRA_PX)
	main_row.add_child(right)
	right.add_child(Kit.make_label("海寇風聲", 18, Kit.INK_DARK, _tb, true))
	var rdiv := UIInkDivider.new()
	rdiv.setup(_assets, 8, 2)
	right.add_child(rdiv)
	var rscroll := ScrollContainer.new()
	rscroll.name = "TavernRumorScroll"
	rscroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	rscroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right.add_child(rscroll)
	_rumor_vbox = VBoxContainer.new()
	_rumor_vbox.name = "TavernRumorVBox"
	_rumor_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rumor_vbox.add_theme_constant_override("separation", SPACE_INTRA_PX)
	_tb.wrap_scroll_content(rscroll, _rumor_vbox, SCROLL_GUTTER_PX)
	_rumor_empty_box = VBoxContainer.new()
	_rumor_empty_box.name = "TavernRumorEmptyBox"
	_rumor_empty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rumor_empty_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_rumor_empty_box.add_theme_constant_override("separation", 8)
	_rumor_vbox.add_child(_rumor_empty_box)

	var rumor_empty_tex := TextureRect.new()
	rumor_empty_tex.name = "TavernRumorEmptyVignette"
	rumor_empty_tex.texture = _assets.get_texture("UI_Empty_Vignette_RolledScroll")
	rumor_empty_tex.custom_minimum_size = Vector2(148.0, 148.0)
	rumor_empty_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rumor_empty_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	rumor_empty_tex.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	rumor_empty_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rumor_empty_tex.add_to_group("ui_decorative")
	_rumor_empty_box.add_child(rumor_empty_tex)

	_rumor_empty_lbl = Kit.make_label("近日無海寇風聲", 14, Kit.INK_SUB, _tb)
	_rumor_empty_lbl.name = "TavernRumorEmpty"
	_rumor_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_rumor_empty_box.add_child(_rumor_empty_lbl)

	_status_lbl = Kit.make_label("", 14, Kit.INK_SUB, _tb)
	_status_lbl.name = "TavernStatusLabel"
	body.add_child(_status_lbl)


func _section_card(title: String, node_name: String) -> VBoxContainer:
	var card := Kit.make_card(_tb)
	card.name = node_name
	_controls_box.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", SPACE_INTRA_PX)
	card.add_child(vb)
	vb.add_child(Kit.make_label(title, 18, Kit.INK_DARK, _tb, true))
	var dv := UIInkDivider.new()
	dv.setup(_assets, 8, 2)
	vb.add_child(dv)
	return vb


func _mk_btn(text: String, node_name: String, compact_primary: bool = false) -> Button:
	var b := Button.new()
	b.name = node_name
	b.text = text
	if compact_primary:
		_tb.style_compact_primary_button(b)
	else:
		_tb.style_compact_secondary_button(b)
	Kit.attach_feedback(b)
	return b


func _build_sailor_card() -> void:
	var vb: VBoxContainer = _section_card("水手招募", "TavernSailorCard")
	var r1 := HBoxContainer.new()
	r1.add_theme_constant_override("separation", SPACE_INTER_PX)
	vb.add_child(r1)
	r1.add_child(Kit.icon_rect(_assets, "UI_Icon_Stat_Crew", STAT_ICON_PX))
	_pool_lbl = Kit.make_label("", 15, Kit.INK_DARK, _tb, true)
	_pool_lbl.name = "TavernPoolLabel"
	r1.add_child(_pool_lbl)
	_fee_lbl = Kit.make_label("", 14, Kit.INK_SUB, _tb)
	_fee_lbl.name = "TavernFeeLabel"
	r1.add_child(_fee_lbl)
	_crew_lbl = Kit.make_label("", 14, Kit.INK_DARK, _tb)
	_crew_lbl.name = "TavernCrewLabel"
	vb.add_child(_crew_lbl)
	var r2 := HBoxContainer.new()
	r2.add_theme_constant_override("separation", SPACE_INTRA_PX)
	vb.add_child(r2)
	_btn_recruit_n = _mk_btn("招募水手", "BtnTavernRecruit", true)
	_btn_recruit_n.pressed.connect(_on_recruit_step)
	r2.add_child(_btn_recruit_n)
	_btn_recruit_fill = _mk_btn("補滿至上限", "BtnTavernRecruitFill")
	_btn_recruit_fill.pressed.connect(_on_recruit_fill)
	r2.add_child(_btn_recruit_fill)
	vb.add_child(Kit.make_label("靠港自動補員", 14, Kit.INK_SUB, _tb, true))
	var r3 := HBoxContainer.new()
	r3.add_theme_constant_override("separation", SPACE_INTRA_PX)
	vb.add_child(r3)
	for m_v in AUTO_MODES:
		var m: Dictionary = m_v
		var b := _mk_btn(String(m["text"]), "BtnTavernAuto_%s" % String(m["code"]))
		b.pressed.connect(_on_auto_mode.bind(String(m["code"])))
		r3.add_child(b)
		_auto_btns[String(m["code"])] = b


func _build_armory_card() -> void:
	var vb: VBoxContainer = _section_card("軍械補給", "TavernArmoryCard")
	_armory_bar = UIPhysicalBar.new()
	_armory_bar.setup(_assets, _tb, UIPhysicalBar.MODE_RATIO, 0, "0%", "", BAR_H_PX, false)
	_armory_bar.name = "TavernArmoryBar"
	var ar := HBoxContainer.new()
	ar.add_theme_constant_override("separation", SPACE_INTRA_PX)
	vb.add_child(ar)
	ar.add_child(Kit.icon_rect(_assets, "UI_Icon_Stat_Armory", STAT_ICON_PX))
	_armory_lbl = Kit.make_label("", 15, Kit.INK_DARK, _tb, true)
	_armory_lbl.name = "TavernArmoryLabel"
	ar.add_child(_armory_lbl)
	vb.add_child(_armory_bar)
	var r2 := HBoxContainer.new()
	r2.add_theme_constant_override("separation", SPACE_INTRA_PX)
	vb.add_child(r2)
	_btn_resupply = _mk_btn("一鍵補滿軍械", "BtnTavernResupply", true)
	_btn_resupply.pressed.connect(_on_resupply)
	r2.add_child(_btn_resupply)
	_btn_auto_armory = _mk_btn("自動補軍械", "BtnTavernAutoArmory")
	_btn_auto_armory.toggle_mode = true
	_btn_auto_armory.pressed.connect(_on_auto_armory)
	r2.add_child(_btn_auto_armory)
	var r3 := HBoxContainer.new()
	r3.add_theme_constant_override("separation", SPACE_INTRA_PX)
	vb.add_child(r3)
	r3.add_child(Kit.make_label("單價上限", 14, Kit.INK_SUB, _tb, true))
	_btn_cap_minus = _mk_btn("減", "BtnTavernCapMinus")
	_btn_cap_minus.pressed.connect(_on_cap_step.bind(-1))
	r3.add_child(_btn_cap_minus)
	_cap_lbl = Kit.make_label("", 15, Kit.INK_DARK, _tb, true)
	_cap_lbl.name = "TavernCapLabel"
	r3.add_child(_cap_lbl)
	_btn_cap_plus = _mk_btn("增", "BtnTavernCapPlus")
	_btn_cap_plus.pressed.connect(_on_cap_step.bind(1))
	r3.add_child(_btn_cap_plus)


# ── 開關 ──────────────────────────────────────────────────────────────────

func open_modal(port_id: String, fleet_id: String = "") -> void:
	_port_id = port_id
	_fleet_id = fleet_id
	if _status_lbl != null:
		_status_lbl.text = ""
	visible = true
	refresh()
	UIMotion.open_modal(_frame_panel, _backdrop, UIMotion.is_instant())
	AudioSvc.set_ambience_static("AMB_Tavern")


func close_modal() -> void:
	if not visible:
		return
	AudioSvc.stop_ambience_static()
	UIMotion.close_modal(_frame_panel, _backdrop, func() -> void:
		visible = false
		modal_closed.emit()
	, UIMotion.is_instant())


func current_port_id() -> String:
	return _port_id


# ── 指令 ──────────────────────────────────────────────────────────────────

func _emit_msg(res: Dictionary, fallback: String) -> void:
	var msg: String = String(res.get("message", fallback))
	_status_lbl.text = msg
	world_state_mutated.emit(msg)


func _on_fleet_pick(fid: String) -> void:
	_fleet_id = fid
	refresh()


func _on_recruit_step() -> void:
	var res: Dictionary = _session.tavern_recruit(_fleet_id, GameSession.TAVERN_RECRUIT_STEP_DEFAULT)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Tavern_Recruit")
		var msg: String = "已招募水手（%d），雇金 %s 兩" % [int(res.get("hired_count", 0)), _session.format_money_raw(int(res.get("cost_raw", 0)), 2)]
		_status_lbl.text = msg
		world_state_mutated.emit(msg)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		_emit_msg(res, "招募未成")
	refresh()


func _on_recruit_fill() -> void:
	var v: Dictionary = _session.tavern_view(_port_id)
	for f_v in (v.get("fleets", []) as Array):
		var f: Dictionary = f_v
		if String(f["fleet_id"]) == _fleet_id:
			var gap: int = maxi(0, int(f["max_crew"]) - int(f["cur_crew"]))
			var res: Dictionary = _session.tavern_recruit(_fleet_id, mini(gap, int(v["pool_available"])))
			if bool(res.get("ok", false)):
				AudioSvc.play_sfx_static("SFX_Tavern_Recruit")
			else:
				AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
			_emit_msg(res, "招募未成")
			break
	refresh()


func _on_auto_mode(code: String) -> void:
	_session.tavern_set_auto_recruit(_fleet_id, code)
	refresh()


func _on_resupply() -> void:
	var res: Dictionary = _session.tavern_resupply_armory(_fleet_id)
	if bool(res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_Tavern_Recruit")
		var txt: String = "已補軍械，增（%d）點，花費 %s 兩" % [int(res.get("added_armory_pts", 0)), _session.format_money_raw(int(res.get("cost_raw", 0)), 2)]
		_status_lbl.text = txt
		world_state_mutated.emit(txt)
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		_emit_msg(res, "補軍械未成")
	refresh()


func _on_auto_armory() -> void:
	_session.tavern_set_auto_armory(_fleet_id, _btn_auto_armory.button_pressed)
	refresh()


func _on_cap_step(direction: int) -> void:
	_session.tavern_step_armory_cap(_fleet_id, direction)
	refresh()


# ── 原地更新 ──────────────────────────────────────────────────────────────

func refresh() -> void:
	if _session == null or _port_id.is_empty():
		return
	var v: Dictionary = _session.tavern_view(_port_id)
	if not bool(v.get("ok", false)):
		_no_fleet_lbl.visible = true
		_left_scroll.visible = false
		return
	_plaque.set_title("酒館", String(v["city_name"]))
	var fleets: Array = v["fleets"] as Array
	var has_fleet: bool = not fleets.is_empty()
	if has_fleet:
		var found_cur: bool = false
		for f_chk_v in fleets:
			if String((f_chk_v as Dictionary).get("fleet_id", "")) == _fleet_id:
				found_cur = true
				break
		if not found_cur:
			_fleet_id = String((fleets[0] as Dictionary).get("fleet_id", ""))
	_no_fleet_lbl.visible = not has_fleet
	_left_scroll.visible = true
	_pool_lbl.text = "酒館水手 %d 人（上限 %d 人）" % [int(v["pool_available"]), int(v["pool_cap"])]
	_fee_lbl.text = "每名雇金 %s　每日回補（%d）" % [String(v["fee_one_text"]), int(v["pool_regen"])]
	_sync_fleet_buttons(fleets)
	var cur: Dictionary = {}
	for f_v in fleets:
		if String((f_v as Dictionary)["fleet_id"]) == _fleet_id:
			cur = f_v
	var gate_tip: String = "須有本號船隊停泊"
	if cur.is_empty():
		for b_v in [_btn_recruit_n, _btn_recruit_fill, _btn_resupply, _btn_auto_armory, _btn_cap_minus, _btn_cap_plus]:
			Kit.set_btn_enabled(b_v as Button, false, gate_tip)
		for ab_v in _auto_btns.values():
			Kit.set_btn_enabled(ab_v as Button, false, gate_tip)
		_crew_lbl.text = ""
		_armory_lbl.text = ""
		_cap_lbl.text = ""
		_sync_rumors([])
		return
	var in_combat: bool = bool(cur["in_combat"])
	var ar_running: bool = bool(cur.get("auto_route_running", false))
	var combat_tip: String = "交戰中無法操作"
	var ar_tip: String = "自動貿易運行中，請先暫停後手動整補"
	var pool_n: int = int(v["pool_available"])
	var gap: int = maxi(0, int(cur["max_crew"]) - int(cur["cur_crew"]))
	_crew_lbl.text = "本隊水手 %d 人（滿編 %d 人，最低 %d 人）" % [int(cur["cur_crew"]), int(cur["max_crew"]), int(cur["min_crew"])]
	_btn_recruit_n.text = "招募水手（%d）" % GameSession.TAVERN_RECRUIT_STEP_DEFAULT
	var recruit_tip: String = combat_tip if in_combat else (ar_tip if ar_running else ("船員已滿編" if gap <= 0 else "酒館已無閒散水手"))
	var can_recruit: bool = not in_combat and not ar_running and gap > 0 and pool_n > 0
	Kit.set_btn_enabled(_btn_recruit_n, can_recruit, recruit_tip)
	Kit.set_btn_enabled(_btn_recruit_fill, can_recruit, recruit_tip)
	for code_v in _auto_btns.keys():
		var ab: Button = _auto_btns[code_v]
		Kit.set_btn_enabled(ab, true)
		if String(code_v) == String(cur["auto_recruit_mode"]):
			_tb.style_compact_active_subtab(ab)
		else:
			_tb.style_compact_secondary_button(ab)
	var cap_pts: int = maxi(1, int(cur["armory_cap"]))
	var pct: int = clampi((int(cur["armory_pts"]) * GameSession.PCT_DEN) / cap_pts, 0, GameSession.PCT_DEN)
	_armory_bar.set_value(pct, "%d%%" % pct, "")
	_armory_lbl.text = "本隊軍械 %d 點（上限 %d 點）" % [int(cur["armory_pts"]), int(cur["armory_cap"])]
	var full: bool = int(cur["armory_pts"]) >= int(cur["armory_cap"])
	Kit.set_btn_enabled(_btn_resupply, not in_combat and not full, combat_tip if in_combat else "軍械已滿")
	Kit.set_btn_enabled(_btn_auto_armory, true)
	_btn_auto_armory.set_pressed_no_signal(bool(cur["auto_armory"]))
	Kit.set_btn_enabled(_btn_cap_minus, true)
	Kit.set_btn_enabled(_btn_cap_plus, true)
	_cap_lbl.text = String(cur["armory_price_cap_text"])
	_sync_rumors(v["rumors"] as Array)


func _sync_fleet_buttons(fleets: Array) -> void:
	var live: Dictionary = {}
	for f_v in fleets:
		var f: Dictionary = f_v
		var fid: String = String(f["fleet_id"])
		live[fid] = true
		if _fleet_id.is_empty():
			_fleet_id = fid
		if not _fleet_btns.has(fid):
			var b := Button.new()
			b.name = "BtnTavernFleet_%s" % fid
			b.text = String(f["display_name"])
			_tb.style_compact_inactive_subtab(b)
			Kit.attach_feedback(b)
			b.pressed.connect(_on_fleet_pick.bind(fid))
			_fleet_row.add_child(b)
			_fleet_btns[fid] = b
		var btn: Button = _fleet_btns[fid]
		if fid == _fleet_id:
			_tb.style_compact_active_subtab(btn)
		else:
			_tb.style_compact_inactive_subtab(btn)
	for fid_v in _fleet_btns.keys():
		if not live.has(fid_v):
			(_fleet_btns[fid_v] as Node).queue_free()
			_fleet_btns.erase(fid_v)
	if not live.has(_fleet_id):
		_fleet_id = ""
		if not live.is_empty():
			_fleet_id = String(live.keys()[0])


func _sync_rumors(rumors: Array) -> void:
	var live: Dictionary = {}
	for r_v in rumors:
		var r: Dictionary = r_v
		var bid: String = String(r["band_id"])
		live[bid] = true
		if not _rumor_rows.has(bid):
			var card := Kit.make_card(_tb)
			card.name = "RumorRow_%s" % bid
			var lbl := Kit.make_label("", 14, Kit.INK_DARK, _tb)
			lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			card.add_child(lbl)
			_rumor_vbox.add_child(card)
			_rumor_rows[bid] = {"root": card, "lbl": lbl}
		((_rumor_rows[bid] as Dictionary)["lbl"] as Label).text = "%s\n距本港 %d 站　船隻（%d）　震懾 %d" % [String(r["text"]), int(r["hops"]), int(r["ship_count"]), int(r["deterrence"])]
	for bid_v in _rumor_rows.keys():
		if not live.has(bid_v):
			((_rumor_rows[bid_v] as Dictionary)["root"] as Node).queue_free()
			_rumor_rows.erase(bid_v)
	if _rumor_empty_box != null:
		_rumor_empty_box.visible = live.is_empty()
	_rumor_empty_lbl.visible = live.is_empty()


func get_controls() -> Dictionary:
	return {
		"frame_panel": _frame_panel,
		"pool_label": _pool_lbl,
		"btn_recruit": _btn_recruit_n,
		"btn_recruit_fill": _btn_recruit_fill,
		"auto_btns": _auto_btns,
		"btn_resupply": _btn_resupply,
		"btn_auto_armory": _btn_auto_armory,
		"rumor_rows": _rumor_rows,
		"fleet_btns": _fleet_btns,
	}
