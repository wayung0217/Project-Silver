extends SceneTree
## G30B 黑盒盲測第二批「商引升階透明化、養城決策面板、初航四步微引導與 P3 修復」無頭煙霧測試。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const PortInfoPopup = preload("res://ui/world_map/port_info_popup.gd")
const CityInfoModal = preload("res://ui/world_map/city_info_modal.gd")
const YamenTreasuryModal = preload("res://ui/world_map/yamen_treasury_modal.gd")
const SystemMenuModal = preload("res://ui/world_map/system_menu_modal.gd")
const NewGameSetupModal = preload("res://ui/main_menu/new_game_setup_modal.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"

var _fails: Array = []


func _init() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
		print("[FAIL] " + msg)


func _assert_eq_int(got: int, want: int, msg: String) -> void:
	if got != want:
		_assert_true(false, "%s (got=%d, want=%d)" % [msg, got, want])


func _assert_eq_str(got: String, want: String, msg: String) -> void:
	if got != want:
		_assert_true(false, "%s (got='%s', want='%s')" % [msg, got, want])


func _run() -> void:
	root.size = Vector2i(1920, 1080)
	var assets: AssetProvider = UiRegistry.get_assets()
	var tb: ThemeBuilder = UiRegistry.get_theme_builder()

	# ── 1. NewGameSetupModal 種子輸入框聚焦自動全選 ──
	var ng := NewGameSetupModal.new()
	root.add_child(ng)
	ng.setup(assets, tb, {})
	await process_frame
	var seed_edit: LineEdit = ng.find_child("InputWorldSeed", true, false) as LineEdit
	_assert_true(seed_edit != null, "NewGameSetupModal 應包含 InputWorldSeed")
	if seed_edit != null:
		_assert_true(seed_edit.select_all_on_focus, "InputWorldSeed 應啟用 select_all_on_focus")
	ng.queue_free()
	await process_frame

	# ── 2. 建立新局並掛載 WorldMapScreen ──
	var session := GameSession.new()
	var start_res: Dictionary = session.start_new_game(12345, {
		"home_port_id": "hongkong",
		"ship_type_id": "niaochuan",
		"starting_cash": "100000",
		"player_display_name": "G30B測試商號",
	})
	_assert_true(bool(start_res.get("ok", false)), "G30B 新局建立應成功")
	UiRegistry.set_session(session)

	var screen = (load(WORLD_MAP_SCN_PATH) as PackedScene).instantiate()
	root.add_child(screen)
	await process_frame
	await process_frame

	# ── 3. Slice 2：商引除數 "6"、進度格式與全鏈路動態換算文案 ──
	var st_hk: Dictionary = session.player_circle_standing_info("hongkong")
	_assert_true(bool(st_hk.get("enabled", false)), "香港商圈商引應啟用")
	_assert_eq_str(String(st_hk.get("standing_points_divisor_taels_text", "")), "6", "standing_points_divisor_taels 應校準為 6")
	_assert_eq_int(int(st_hk.get("trade_taels_per_point_int", 0)), 300, "2% 基礎港稅下每 300 兩應獲 +1 點商引")
	var prog_txt: String = String(st_hk.get("progress_text", ""))
	_assert_true("一階（" in prog_txt and "晉階 350" in prog_txt, "progress_text 應呈無斜線晉階格式: %s" % prog_txt)
	var st_tip: String = String(st_hk.get("standing_formula_tooltip", ""))
	_assert_true("350" in st_tip and "700" in st_tip and "300" in st_tip, "商引 Tooltip 應含門檻與換算: %s" % st_tip)
	_assert_true("1.5 倍" in st_tip and "2.0 倍" in st_tip and "4.0 倍" in st_tip, "商引 Tooltip 應含動態急單倍率: %s" % st_tip)
	_assert_true(not ("×" in st_tip), "商引 Tooltip 嚴禁使用乘號 ×（防黑名單）: %s" % st_tip)

	# 3a. PortInfoPopup
	var popup: PortInfoPopup = screen.find_child("PortInfoPopup", true, false) as PortInfoPopup
	_assert_true(popup != null, "應存在 PortInfoPopup")
	if popup != null:
		popup.open_for_port("hongkong")
		await process_frame
		var st_lbl: Label = popup.find_child("StandingLabel", true, false) as Label
		_assert_true(st_lbl != null, "PortInfoPopup 應含 StandingLabel")
		if st_lbl != null:
			_assert_true("晉階 350" in st_lbl.text and not ("／" in st_lbl.text) and not ("/" in st_lbl.text), "PortInfoPopup 商引格應顯示無斜線進度: %s" % st_lbl.text)
			_assert_true("300" in st_lbl.tooltip_text and "4.0 倍" in st_lbl.tooltip_text, "PortInfoPopup 商引 Tooltip 應含動態換算與救荒倍率")
		popup.close_popup()

	# 3b. YamenTreasuryModal
	var yamen: YamenTreasuryModal = screen.find_child("YamenTreasuryModal", true, false) as YamenTreasuryModal
	_assert_true(yamen != null, "應存在 YamenTreasuryModal")
	if yamen != null:
		yamen.open_modal("hongkong")
		await process_frame
		var found_guide_txt: bool = false
		for ch in yamen.find_children("*", "Label", true, false):
			var l: Label = ch as Label
			if "300" in l.text and "1.5 倍" in l.text and "4.0 倍" in l.text:
				found_guide_txt = true
				break
		_assert_true(found_guide_txt, "YamenTreasuryModal 應動態顯示商引換算與急單倍率說明")
		yamen.close_modal()

	# 3c. UrgentHoverCard 空狀態與有單倍率
	var w = session.world()
	var hk_sim = w.get_city("hongkong")
	var empty_card: Dictionary = session.port_urgent_hover_card_data("hongkong")
	if (empty_card.get("rows", []) as Array).is_empty():
		screen._update_urgent_hover_card("hongkong")
		await process_frame
		var r0: Label = screen.find_child("UrgentCardRow_0", true, false) as Label
		_assert_true(r0 != null and "本港目前無待辦急單" in r0.text, "無急單時應顯示「本港目前無待辦急單」: %s" % (r0.text if r0 != null else "null"))
	# 插入一筆城建急單驗證倍率顯示
	var bricks_px_if: PackedInt64Array = hk_sim.market().current_price("bricks")
	var bo_res: Dictionary = hk_sim.buy_order_book().create_order(
		hk_sim.municipal_treasury_account(),
		"construction",
		"g30b_test_proj",
		"bricks",
		10 * session.qty_scale(),
		bricks_px_if,
		0,
		0
	)
	_assert_true(not bo_res.is_empty(), "建立測試城建急單應成功")
	var urg_card: Dictionary = session.port_urgent_hover_card_data("hongkong")
	var urows: Array = urg_card.get("rows", []) as Array
	_assert_true(not urows.is_empty(), "新增急單後應回傳列資料")
	if not urows.is_empty():
		var ur0: Dictionary = urows[0] as Dictionary
		_assert_true("每件" in String(ur0.get("unit_price_text", "")) and not ("/" in String(ur0.get("unit_price_text", ""))), "急單單價應含無斜線「每件」格式: %s" % String(ur0.get("unit_price_text", "")))
		_assert_true("尚缺" in String(ur0.get("qty_text", "")), "急單數量應含「尚缺」")
		_assert_true("商引 1.5 倍" in String(ur0.get("standing_mult_text", "")), "城建急單應標註「商引 1.5 倍」: %s" % String(ur0.get("standing_mult_text", "")))

	# ── 4. Slice 3：CityInfoModal 養城決策閉環 ──
	var ci_modal: CityInfoModal = screen.get_city_info_modal()
	_assert_true(ci_modal != null, "應存在 CityInfoModal")
	# 模擬香港斷米，觸發民生緊缺警訊與日耗／產地／15日補給提示
	var hk_wh = hk_sim.market().city_warehouse
	var rice_raw: int = int(hk_wh.quantity_of("rice"))
	if rice_raw > 0:
		hk_wh.withdraw("rice", rice_raw)
	# 推進一天刷新居民消費快照
	for _t in range(session.ticks_per_day()):
		w.advance_tick()
	var ci_d: Dictionary = session.build_city_info_data("hongkong")
	var gg: Dictionary = ci_d.get("growth_guide", {}) as Dictionary
	_assert_eq_str(String(gg.get("tone", "")), "danger", "斷米後養城指引 tone 應為 danger")
	var gg_hl: String = String(gg.get("headline", ""))
	_assert_true("民生緊缺" in gg_hl and "米" in gg_hl and "60" in gg_hl, "斷米後養城指引應提示缺品與回升門檻 60: %s" % gg_hl)
	var adv_rice: Dictionary = (gg.get("good_advice_by_id", {}) as Dictionary).get("rice", {}) as Dictionary
	_assert_true(not adv_rice.is_empty(), "good_advice_by_id 應含 rice")
	_assert_true("全城日耗" in String(adv_rice.get("line_text", "")) and "15 日補給約" in String(adv_rice.get("line_text", "")) and "特產產地：" in String(adv_rice.get("line_text", "")), "rice 指引應含日耗、15 日補給與產地: %s" % String(adv_rice.get("line_text", "")))
	ci_modal.open_modal("hongkong")
	await process_frame
	var gg_lbl: Label = ci_modal.find_child("CityGrowthGuideLabel", true, false) as Label
	_assert_true(gg_lbl == null or not gg_lbl.visible, "CityInfoModal 應已移除底部可見養城說教橫幅")
	var ci_ctrls: Dictionary = ci_modal.get_controls()
	var pt_seal: Control = ci_ctrls.get("port_tier_seal", null) as Control
	var pt_tip: String = pt_seal.tooltip_text if pt_seal != null else ""
	if pt_seal != null and pt_seal.get_parent() is Control and not ("民生緊缺" in pt_tip):
		pt_tip = (pt_seal.get_parent() as Control).tooltip_text
	_assert_true("民生緊缺" in pt_tip, "五級港階印章 Tooltip 應承載養城緊缺診斷: %s" % pt_tip)
	ci_modal.close_modal()

	# 驗證在建民居床位提示
	var hk_cm = hk_sim.construction_manager()
	var start_h_res: Dictionary = hk_cm.start_housing_project(
		w.current_day(),
		hk_sim.municipal_treasury_account(),
		hk_sim.city_warehouse(),
		w.ledger(),
		hk_sim.buy_order_book(),
		{},
		40,
		{"bricks": 5 * session.qty_scale(), "timber": 5 * session.qty_scale()},
		{"bricks": hk_sim.market().current_price("bricks"), "timber": hk_sim.market().current_price("timber")},
		10,
		100 * session.money_scale()
	)
	if bool(start_h_res.get("ok", false)):
		var ci_d2: Dictionary = session.build_city_info_data("hongkong")
		var ph: Dictionary = (ci_d2.get("growth_guide", {}) as Dictionary).get("pending_housing", {}) as Dictionary
		_assert_true(int(ph.get("total_count", 0)) >= 1 and int(ph.get("pending_beds", 0)) >= 40, "應偵測到在建民居工地與待增床位: %s" % str(ph))
		_assert_true("在建民居" in String(ph.get("summary_text", "")) and "+40 床" in String(ph.get("summary_text", "")), "在建民居摘要應標示竣工後 +40 床: %s" % String(ph.get("summary_text", "")))

	# ── 5. Slice 4：系統選單世界種子顯示 ──
	screen.open_system_menu()
	await process_frame
	var sys_modal: SystemMenuModal = screen.find_child("SystemMenuModal", true, false) as SystemMenuModal
	var seed_lbl: Label = sys_modal.get_world_seed_label() if sys_modal != null else null
	_assert_true(seed_lbl != null and seed_lbl.visible and "12345" in seed_lbl.text, "系統選單應顯示世界種子 12345: %s" % (seed_lbl.text if seed_lbl != null else "null"))
	screen.close_system_menu(false)

	# ── 6. Slice 4：初航四步微引導條（新局顯示、自動推進、關閉） ──
	screen.queue_free()
	await process_frame
	var s2 := GameSession.new()
	s2.start_new_game(777, {
		"home_port_id": "hongkong",
		"ship_type_id": "niaochuan",
		"starting_cash": "100000",
		"player_display_name": "引導測試商號",
	})
	UiRegistry.set_session(s2)
	var scr2 = (load(WORLD_MAP_SCN_PATH) as PackedScene).instantiate()
	root.add_child(scr2)
	await process_frame
	await process_frame
	var g_st0: Dictionary = scr2.first_voyage_guide_state()
	_assert_true(bool(g_st0.get("visible", false)), "新局進場應顯示初航四步微引導條")
	var step4_lbl: Label = scr2.find_child("FirstVoyageStep_4", true, false) as Label
	_assert_true(step4_lbl != null and "350" in step4_lbl.text, "第 4 步應動態顯示二階門檻 350")
	# 模擬買入貨物（Step 1）、出航外港（Step 2）、設自動航線（Step 3）、達二階商引（Step 4）
	var fid_g: String = s2.player_initial_fleet_id()
	var fl_g = s2.world().fleet_registry().get_fleet(fid_g)
	fl_g.cargo_hold.deposit_with_total_cost("salt", 2 * s2.qty_scale(), 20 * s2.money_scale())
	scr2._refresh_first_voyage_guide()
	_assert_true(bool((scr2.first_voyage_guide_state()["steps_done"] as Array)[0]), "艙內有貨後應自動勾選第 1 步")
	scr2._guide_departed_once = true
	scr2._refresh_first_voyage_guide()
	_assert_true(bool((scr2.first_voyage_guide_state()["steps_done"] as Array)[1]), "派船出航後應自動勾選第 2 步")
	var pg_g = s2.world().polity_governance()
	pg_g.call("record_contribution", "hongkong", s2.player_account_ref(), 4000 * s2.money_scale(), "market_trade")
	scr2._refresh_first_voyage_guide()
	var g_st_all: Dictionary = scr2.first_voyage_guide_state()
	_assert_true(bool((g_st_all["steps_done"] as Array)[2]), "商引增加後應自動勾選第 3 步")
	_assert_true(bool((g_st_all["steps_done"] as Array)[3]), "達二階商引後應自動勾選第 4 步")
	_assert_true(not bool(g_st_all.get("visible", true)), "4 步全滿後應自動收起微引導條")

	# 另測手動關閉按鈕
	scr2._activate_first_voyage_guide()
	_assert_true(bool(scr2.first_voyage_guide_state().get("visible", false)), "重啟微引導條應可見")
	scr2.dismiss_first_voyage_guide()
	_assert_true(not bool(scr2.first_voyage_guide_state().get("visible", true)), "手動關閉後應隱藏微引導條")

	# ── 彙總 ──
	if _fails.is_empty():
		print("[PASS] g30b_standing_and_city_guide_smoke: ALL CHECKS PASSED")
		quit(0)
	else:
		print("[FAIL] g30b_standing_and_city_guide_smoke: %d failure(s)" % _fails.size())
		quit(1)
