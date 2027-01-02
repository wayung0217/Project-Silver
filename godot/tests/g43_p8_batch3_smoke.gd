extends SceneTree
## G43-P8 第三批專項無頭 UI 煙霧測試（#4、#5、#6、#10）

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const LivelihoodUIHelper = preload("res://ui/services/livelihood_ui_helper.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const CityInfoModal = preload("res://ui/world_map/city_info_modal.gd")
const PlayerWorkshopModal = preload("res://ui/world_map/player_workshop_modal.gd")
const PlayerHousingModal = preload("res://ui/world_map/player_housing_modal.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")

const FORBIDDEN_LIV_TOKENS: Array[String] = ["/", "／", "|", "｜", "Quorum", "滿分", "［足", "［未供", "（共 "]

var _fails: Array[String] = []


func _init() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
		print("[FAIL] " + msg)


func _assert_eq_str(got: String, want: String, msg: String) -> void:
	if got != want:
		_assert_true(false, "%s (got='%s', want='%s')" % [msg, got, want])


func _make_env() -> Dictionary:
	var s := GameSession.new()
	var r: Dictionary = s.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "800000",
		"player_display_name": "海商號",
	})
	_assert_true(bool(r.get("ok", false)), "新局應成功: %s" % String(r.get("error", "")))
	UiRegistry.set_session(s)
	var ap := AssetProvider.new()
	var tb := ThemeBuilder.new(ap)
	var host := Control.new()
	host.size = Vector2(1920.0, 1080.0)
	root.add_child(host)
	return {"session": s, "assets": ap, "tb": tb, "host": host}


func _collect_texts_and_tips(node: Node, out: Array[Dictionary]) -> void:
	if node is Control:
		var c := node as Control
		if not c.visible:
			return
		var tip: String = c.tooltip_text
		if not tip.is_empty():
			out.append({"src": c.name + ".tooltip", "txt": tip})
		if c is Label:
			var t: String = (c as Label).text
			if not t.is_empty():
				out.append({"src": c.name + ".text", "txt": t})
		elif c is Button:
			var bt: String = (c as Button).text
			if not bt.is_empty():
				out.append({"src": c.name + ".btn", "txt": bt})
	for ch in node.get_children():
		_collect_texts_and_tips(ch, out)


func _check_forbidden_tokens(txt: String, src: String, tokens: Array[String], label: String) -> void:
	for tok in tokens:
		if tok in txt:
			_assert_true(false, "%s: %s 殘留禁用詞 '%s' -> '%s'" % [label, src, tok, txt.substr(0, 80)])


func _test_task_10_city_info(env: Dictionary) -> void:
	print("--- Test #10: city_info_modal & livelihood_ui_helper ---")
	var s: GameSession = env["session"] as GameSession
	var ap: AssetProvider = env["assets"] as AssetProvider
	var tb: ThemeBuilder = env["tb"] as ThemeBuilder
	var host: Control = env["host"] as Control

	var modal := CityInfoModal.new()
	host.add_child(modal)
	modal.setup(s, ap, tb)
	modal.open_modal("hongkong")
	await process_frame
	await process_frame

	var ctrls: Dictionary = modal.get_controls()
	var rules_badge: Control = ctrls.get("livelihood_rules_badge", null) as Control
	_assert_true(rules_badge != null, "#10: 應存在民生法則徽記")
	if rules_badge != null:
		_assert_true(not rules_badge.tooltip_text.is_empty(), "#10: 民生法則 tooltip 不可為空")
		_check_forbidden_tokens(rules_badge.tooltip_text, "livelihood_rules_badge", FORBIDDEN_LIV_TOKENS, "#10")

	var pop_grid: GridContainer = ctrls.get("pop_cards_grid", null) as GridContainer
	_assert_true(pop_grid != null and pop_grid.get_child_count() == 4, "#10: 應有 4 階層單行")
	if pop_grid != null:
		for i in range(pop_grid.get_child_count()):
			var row: Node = pop_grid.get_child(i)
			_assert_true(row is HBoxContainer, "#10: 階層列應為單行 HBoxContainer")
			var bar: UIPhysicalBar = row.find_child("UIPhysicalBar", true, false) as UIPhysicalBar
			_assert_true(bar != null and bar.get_threshold_markers_overlay() != null, "#10: 每列應具備 UIPhysicalBar 與刻度覆蓋層")

	var collected: Array[Dictionary] = []
	_collect_texts_and_tips(modal, collected)
	for item in collected:
		_check_forbidden_tokens(String(item["txt"]), String(item["src"]), FORBIDDEN_LIV_TOKENS, "#10")

	var data: Dictionary = modal.last_data()
	var liv: Dictionary = data.get("livelihood", {}) as Dictionary
	for cr_v in (liv.get("class_rows", []) as Array):
		var cr: Dictionary = cr_v as Dictionary
		_check_forbidden_tokens(String(cr.get("tooltip_text", "")), "helper." + String(cr.get("name_zh", "")), FORBIDDEN_LIV_TOKENS, "#10")
		_check_forbidden_tokens(String(cr.get("short_status_zh", "")), "helper.short." + String(cr.get("name_zh", "")), FORBIDDEN_LIV_TOKENS, "#10")
		_assert_true(not ("門檻規則" in String(cr.get("tooltip_text", ""))), "#10: 階層列 tooltip 不得重複貼門檻規則")
		_assert_true(not ("警戒規則" in String(cr.get("tooltip_text", ""))), "#10: 階層列 tooltip 不得重複貼警戒規則")

	modal.queue_free()


func _test_task_4_workshop_and_housing(env: Dictionary) -> void:
	print("--- Test #4: player_workshop_modal & player_housing_modal ---")
	var s: GameSession = env["session"] as GameSession
	var ap: AssetProvider = env["assets"] as AssetProvider
	var tb: ThemeBuilder = env["tb"] as ThemeBuilder
	var host: Control = env["host"] as Control

	var hs_modal := PlayerHousingModal.new()
	host.add_child(hs_modal)
	hs_modal.setup(s, ap, tb)
	hs_modal.open_modal("hongkong")
	await process_frame
	var h_ctrls: Dictionary = hs_modal.get_controls()
	_assert_true(h_ctrls.get("switcher_box", null) == null, "#4: player_housing_modal 不得再保留重複 _switcher_box")
	_assert_true(hs_modal.find_child("BtnSingleHsGoCitywide", true, false) == null, "#4: player_housing_modal 頁籤 0 不得有重複跳轉鈕")
	hs_modal.switch_tab(PlayerHousingModal.TAB_CITYWIDE)
	await process_frame
	var h_acq_wrap: Control = h_ctrls.get("acq_body_wrap", null) as Control
	_assert_true(h_acq_wrap != null and not h_acq_wrap.visible, "#4: housing 可收購坊肆預設應收合")
	hs_modal.queue_free()

	var ws_modal := PlayerWorkshopModal.new()
	host.add_child(ws_modal)
	ws_modal.setup(s, ap, tb)
	var b_opts: Array = s.build_player_workshop_data("hongkong").get("buildable_workshops", []) as Array
	if not b_opts.is_empty():
		var gid: String = String((b_opts[0] as Dictionary).get("output_good_id", ""))
		s.execute_build_player_workshop("hongkong", gid)
	ws_modal.open_modal("hongkong")
	await process_frame
	await process_frame
	var w_ctrls: Dictionary = ws_modal.get_controls()
	_assert_true(ws_modal.find_child("BtnSingleWsGoGroup", true, false) == null, "#4: player_workshop_modal 頁籤 0 不得有重複跳轉鈕")
	var btn_minus: Button = w_ctrls.get("single_cap_minus_button", null) as Button
	var btn_plus: Button = w_ctrls.get("single_cap_plus_button", null) as Button
	var lbl_cap: Label = w_ctrls.get("single_cap_value_label", null) as Label
	var btn_moth: Button = w_ctrls.get("single_mothball_button", null) as Button
	_assert_true(btn_minus != null and btn_plus != null and lbl_cap != null and btn_moth != null, "#4: 工坊步進器與動態停復工鈕應存在")

	var ws_rows: Array = ws_modal.last_data().get("workshops", []) as Array
	if not ws_rows.is_empty():
		var before_txt: String = lbl_cap.text
		btn_minus.pressed.emit()
		await process_frame
		_assert_true(lbl_cap.text == "八成" or lbl_cap.text != before_txt, "#4: 點擊 － 應切換開工成數")
		btn_plus.pressed.emit()
		await process_frame
		_assert_eq_str(lbl_cap.text, "十成", "#4: 點擊 ＋ 應恢復十成")
		_assert_eq_str(btn_moth.text, "封存停工", "#4: 運作中按鈕應顯示封存停工")
		btn_moth.pressed.emit()
		await process_frame
		_assert_eq_str(btn_moth.text, "啟用復工", "#4: 已封存按鈕應顯示啟用復工")
		_assert_true(not ("/" in btn_moth.text) and not ("／" in btn_moth.text), "#4: 停復工鈕不得包含斜線")
		btn_moth.pressed.emit()
		await process_frame
		_assert_eq_str(btn_moth.text, "封存停工", "#4: 復工後應顯示封存停工")

	ws_modal.switch_tab(PlayerWorkshopModal.TAB_GROUP)
	await process_frame
	var w_acq_wrap: Control = w_ctrls.get("acq_body_wrap", null) as Control
	_assert_true(w_acq_wrap != null and not w_acq_wrap.visible, "#4: workshop 可收購坊肆預設應收合")
	ws_modal.queue_free()


func _test_task_5_city_interior(env: Dictionary) -> void:
	print("--- Test #5: city_interior_view ownership & keybindings ---")
	var s: GameSession = env["session"] as GameSession
	var ap: AssetProvider = env["assets"] as AssetProvider
	var tb: ThemeBuilder = env["tb"] as ThemeBuilder
	var host: Control = env["host"] as Control

	var civ := CityInteriorView.new()
	host.add_child(civ)
	civ.setup(s, ap, tb)
	civ.open_city("hongkong")
	await process_frame
	await process_frame

	var bc: Dictionary = civ.get_build_controls()
	var own_btn: Button = bc.get("ownership_btn", null) as Button
	var own_leg: Control = bc.get("ownership_legend", null) as Control
	var own_ov: Control = bc.get("ownership_overlay", null) as Control
	_assert_true(own_btn != null and own_leg != null and own_ov != null, "#5: 產籍按鈕、圖例與繪製層應存在")
	_assert_true(not civ.is_ownership_view_enabled(), "#5: 預設應為常駐清雅模式（產籍視角關閉）")
	_assert_true(not own_leg.visible, "#5: 產籍視角關閉時圖例應隱藏")
	_assert_true(not ("/" in own_btn.tooltip_text) and not ("／" in own_btn.tooltip_text), "#5: 產籍按鈕提示不得有斜線")

	own_btn.pressed.emit()
	await process_frame
	_assert_true(civ.is_ownership_view_enabled(), "#5: 點擊產籍鈕應開啟產籍視角")
	_assert_true(own_leg.visible, "#5: 產籍視角開啟時圖例應顯示")

	var ev_o := InputEventKey.new()
	ev_o.pressed = true
	ev_o.keycode = KEY_O
	ev_o.echo = false
	civ._unhandled_input(ev_o)
	await process_frame
	_assert_true(not civ.is_ownership_view_enabled(), "#5: 按下 O 鍵應關閉產籍視角")

	var ev_tab := InputEventKey.new()
	ev_tab.pressed = true
	ev_tab.keycode = KEY_TAB
	ev_tab.echo = false
	root.set_input_as_handled() # reset test marker is not possible; verify state unchanged & no crash
	civ._unhandled_input(ev_tab)
	await process_frame
	_assert_true(not civ.is_ownership_view_enabled(), "#5: Tab 鍵不得切換產籍視角")

	# Verify classification mapping
	_assert_eq_str(CityInteriorView.CityOwnershipOverlay.classify_building_ownership({"owner_label_zh": "本號產業", "kind": "workshop"}), "player", "#5: 本號產業分類")
	_assert_eq_str(CityInteriorView.CityOwnershipOverlay.classify_building_ownership({"owner_label_zh": "官府公署", "kind": "yamen"}), "official", "#5: 官府分類")
	_assert_eq_str(CityInteriorView.CityOwnershipOverlay.classify_building_ownership({"owner_label_zh": "萬順商號", "kind": "workshop"}), "rival", "#5: 他號商賈分類")
	_assert_eq_str(CityInteriorView.CityOwnershipOverlay.classify_building_ownership({"owner_label_zh": "地方坊肆", "kind": "housing"}), "civic", "#5: 民間坊肆分類")

	civ.queue_free()


func _test_task_6_auto_route(env: Dictionary) -> void:
	print("--- Test #6: auto_route_modal Tab 2 ---")
	var s: GameSession = env["session"] as GameSession
	var ap: AssetProvider = env["assets"] as AssetProvider
	var tb: ThemeBuilder = env["tb"] as ThemeBuilder
	var host: Control = env["host"] as Control

	var fleets: Array = s.all_player_fleets()
	_assert_true(not fleets.is_empty(), "#6: 開局應有至少 1 支玩家船隊")
	var f0 = fleets[0]
	var fid: String = String(f0["fleet_id"]) if f0 is Dictionary else String(f0.fleet_id)
	var tpl: Dictionary = s.build_auto_route_shuttle_template("hongkong", "yazhou", "rice", "timber")
	_assert_true(bool(tpl.get("ok", false)), "#6: 雙港範本應建立成功")
	if bool(tpl.get("ok", false)):
		var save_r: Dictionary = s.execute_save_player_auto_route(fid, {
			"route_name": "測試航線",
			"enabled": true,
			"stops": tpl.get("stops", []),
		})
		_assert_true(bool(save_r.get("ok", false)), "#6: 航線應儲存成功: %s" % String(save_r.get("error", "")))

	var modal := AutoRouteModal.new()
	host.add_child(modal)
	modal.setup(s, ap, tb)
	modal.open_modal(fid)
	await process_frame
	modal.set_active_tab(AutoRouteModal.TAB_SCHEDULE)
	await process_frame
	await process_frame

	var ctrls: Dictionary = modal.get_controls()
	var btn_unload: Button = ctrls.get("btn_unload_ballast", null) as Button
	var btn_sell: Button = ctrls.get("btn_sell_ballast", null) as Button
	var btn_pause: Button = ctrls.get("btn_pause_manual", null) as Button
	_assert_true(btn_unload != null and btn_sell != null and btn_pause != null, "#6: 清艙與暫停按鈕應存在")
	_assert_eq_str(btn_unload.text, "卸入本港商棧", "#6: 安全卸棧按鈕名稱")
	_assert_eq_str(btn_sell.text, "市價出清", "#6: 危險出清按鈕縮短為市價出清")
	_assert_true(btn_pause.get_parent() != btn_unload.get_parent(), "#6: 暫停航線轉手動應已移離排程清艙列")
	var spacer: Control = modal.find_child("BallastSafeDangerSpacer", true, false) as Control
	_assert_true(spacer != null and spacer.custom_minimum_size.x >= 24.0, "#6: 安全與危險清艙鈕之間應有至少 24px 間距")

	var row0: Control = modal.find_child("ActionRow_0_0", true, false) as Control
	_assert_true(row0 != null, "#6: 應存在單行排程指令列 ActionRow_0_0")
	if row0 != null:
		var rm_btn: Button = row0.find_child("BtnRmAct_0_0", true, false) as Button
		_assert_true(rm_btn != null and rm_btn.text == "刪", "#6: 刪除鈕應為單字 刪")
		var px_edit: LineEdit = row0.find_child("EditLimitPx_0_0", true, false) as LineEdit
		if px_edit != null:
			_assert_eq_str(px_edit.placeholder_text, "市價", "#6: 行內限價框 placeholder 應為 市價")
			px_edit.text = "12.5"
			px_edit.text_submitted.emit("12.5")
			await process_frame
			_assert_eq_str(px_edit.text, "12.50", "#6: 行內限價輸入應正規化為兩位小數")

	modal.queue_free()


func _run() -> void:
	var env: Dictionary = _make_env()
	await _test_task_10_city_info(env)
	await _test_task_4_workshop_and_housing(env)
	await _test_task_5_city_interior(env)
	await _test_task_6_auto_route(env)
	print("========================================")
	if _fails.is_empty():
		print("[PASS] g43_p8_batch3_smoke: ALL CHECKS PASSED")
		quit(0)
	else:
		print("[FAIL] g43_p8_batch3_smoke: %d failure(s)" % _fails.size())
		quit(1)
