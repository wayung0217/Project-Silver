extends SceneTree
## G26 三層海貿底座、宿敵開局三維度自訂、民間坊廂產籍正名、四階層統一更名、
## 天下商號榜過濾官船與存讀檔向後相容無頭整合煙霧測試。
## 執行：
##   godot --headless --path godot --script res://tests/g26_three_tier_maritime_and_rival_setup_smoke.gd

const WorldSave = preload("res://core/world/world_save.gd")
const World = preload("res://core/world/world.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const LivelihoodUIHelper = preload("res://ui/services/livelihood_ui_helper.gd")
const NewGameSetupModal = preload("res://ui/main_menu/new_game_setup_modal.gd")
const YamenTreasuryModal = preload("res://ui/world_map/yamen_treasury_modal.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")

const TEST_SEED: int = 42
const TEST_HOME_PORT: String = "hongkong"

var _checks: int = 0
var _failures: PackedStringArray = PackedStringArray()
var _done: bool = false


func _assert_true(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_failures.append(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	_checks += 1
	if actual != expected:
		_failures.append("%s (actual=%d, expected=%d)" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	_checks += 1
	if actual != expected:
		_failures.append("%s (actual='%s', expected='%s')" % [msg, actual, expected])


func _collect_text_and_check(node: Node, forbidden_words: Array, ctx: String) -> String:
	var out: String = ""
	if node == null:
		return out
	if node is OptionButton:
		_assert_true(false, "%s 嚴禁使用原生 OptionButton: %s" % [ctx, node.name])
	var t: String = ""
	if node is Label:
		t = (node as Label).text
	elif node is Button:
		t = (node as Button).text
	elif node is RichTextLabel:
		t = (node as RichTextLabel).text
	if not t.is_empty():
		out += t + "\n"
		for bad in forbidden_words:
			var bs: String = String(bad)
			_assert_true(not (bs in t), "%s 不可出現禁用字 '%s'（文字='%s'）" % [ctx, bs, t])
	for ch in node.get_children():
		out += _collect_text_and_check(ch, forbidden_words, ctx)
	return out


func _process(_delta: float) -> bool:
	if _done:
		return true
	_done = true
	UIMotion.set_instant_mode(true)
	_run_all()
	return true


func _run_all() -> void:
	_test_four_class_names_and_gazette_headers()
	_test_new_game_setup_modal_rival_controls()
	_test_rival_counts_and_presets_and_official_staples()
	_test_ranking_filter_and_yamen_rename()
	_test_save_load_roundtrip_and_legacy_compat()

	UiRegistry.clear()
	if _failures.is_empty():
		print("[PASS] G26 三層海貿底座、宿敵開局自訂、坊廂產籍與商號榜過濾測試通過 (%d checks, 0 failures)" % _checks)
		quit(0)
	else:
		for f in _failures:
			printerr("[FAIL] %s" % f)
		printerr("[G26-Smoke] 失敗項目數: %d" % _failures.size())
		quit(1)


func _test_four_class_names_and_gazette_headers() -> void:
	const Settlement = preload("res://core/economy/settlement.gd")
	_assert_eq_str(String(GameSession.WORKER_CLASS_NAMES.get(Settlement.ResidentClass.POOR, "")), "貧民", "poor 應顯示為貧民")
	_assert_eq_str(String(GameSession.WORKER_CLASS_NAMES.get(Settlement.ResidentClass.MIDDLE, "")), "中產", "middle 應顯示為中產")
	_assert_eq_str(String(GameSession.WORKER_CLASS_NAMES.get(Settlement.ResidentClass.ELITE, "")), "精英", "elite 應顯示為精英")
	_assert_eq_str(String(GameSession.WORKER_CLASS_NAMES.get(Settlement.ResidentClass.RICH, "")), "富戶", "rich 應顯示為富戶")
	_assert_eq_str(String(LivelihoodUIHelper.CLASS_NAMES_ZH.get(Settlement.ResidentClass.POOR, "")), "貧民", "Helper poor 應為貧民")
	_assert_eq_str(String(LivelihoodUIHelper.CLASS_NAMES_ZH.get(Settlement.ResidentClass.MIDDLE, "")), "中產", "Helper middle 應為中產")
	_assert_eq_str(String(LivelihoodUIHelper.CLASS_NAMES_ZH.get(Settlement.ResidentClass.ELITE, "")), "精英", "Helper elite 應為精英")
	_assert_eq_str(String(LivelihoodUIHelper.CLASS_NAMES_ZH.get(Settlement.ResidentClass.RICH, "")), "富戶", "Helper rich 應為富戶")
	var found_cols: Dictionary = {}
	for col_v in AccountingModal.GAZETTE_COLUMNS:
		var lbl: String = String((col_v as Array)[0])
		found_cols[lbl] = true
	for req_col in ["總人口", "貧民", "中產", "精英與富戶", "實質港稅"]:
		_assert_true(found_cols.has(req_col), "G39-W2B 海疆港誌表頭應包含 '%s'" % req_col)
	_assert_true(not found_cols.has("急單"), "G39-W2B 海疆港誌表頭應移除 '急單'")


func _test_new_game_setup_modal_rival_controls() -> void:
	var assets = UiRegistry.get_assets()
	var tb = UiRegistry.get_theme_builder()
	var modal := NewGameSetupModal.new()
	root.add_child(modal)
	modal.setup(assets, tb)
	modal.open_modal(true)

	# 雙分頁標籤（嚴禁國字編號前綴）
	var tab_bar = modal.get_tab_bar()
	_assert_true(tab_bar != null, "應具雙分頁 UITabBar")
	if tab_bar != null:
		var tab_btns: Array = tab_bar.get_buttons()
		_assert_eq_int(tab_btns.size(), 2, "開局彈窗應精準為雙分頁")
		if tab_btns.size() == 2:
			_assert_eq_str((tab_btns[0] as Button).text, "擇港立業", "分頁一應為擇港立業")
			_assert_eq_str((tab_btns[1] as Button).text, "籌備商號", "分頁二應為籌備商號")

	# 預設分頁為擇港立業，且互動海圖已掛載並可點選母港
	_assert_eq_int(modal.get_active_tab(), 0, "預設分頁應為 0（擇港立業）")
	var map_canvas = modal.get_port_map_canvas()
	_assert_true(map_canvas != null, "擇港立業分頁應內嵌互動海圖")
	if map_canvas != null:
		_assert_eq_str(String(map_canvas.call("get_selected_home_port")), "hongkong", "預設圖釘母港應為 hongkong")
		map_canvas.call("click_port", "ningbo")
		_assert_eq_str(String(modal.get_current_config().get("home_port_id", "")), "ningbo", "點擊海圖港口應立即切換母港")
		map_canvas.call("click_port", "hongkong")

	# 海域快篩按鈕
	modal.select_region_filter("circle_ming")
	_assert_eq_str(modal.get_region_filter(), "circle_ming", "海域快篩應可切換至大明市舶")
	modal.select_region_filter("all")

	# 切換至第二分頁並檢查鏡像公平宣告與三維宿敵預設折疊
	modal.select_tab(1)
	_assert_eq_int(modal.get_active_tab(), 1, "應可切換至分頁 1（籌備商號）")
	_assert_true(modal.find_child("RivalPresetRow", true, false) == null, "舊版同行家底三鈕列應已移除")
	_assert_eq_str(modal.get_mirror_note_text(), "同行起家本銀與商船將與本號完全相同", "應顯示公平鏡像宣告")

	var cfg0: Dictionary = modal.get_current_config()
	_assert_true(bool(cfg0.get("mirror_player_start", false)), "開新局預設 mirror_player_start 應為 true")
	_assert_eq_int(int(cfg0.get("rival_count", -1)), 8, "開新局預設同行字號應為 8")
	_assert_eq_str(String(cfg0.get("rival_difficulty_preset", "")), "standard", "開新局預設宿敵強度應為 standard")
	_assert_true(not modal.is_custom_dimensions_expanded(), "三維微調面板預設應折疊收合")

	var rc_btns: Dictionary = modal.get_rival_count_buttons()
	var rd_btns: Dictionary = modal.get_rival_difficulty_buttons()
	var tf_btns: Dictionary = modal.get_rival_trade_fleet_buttons()
	var ind_btns: Dictionary = modal.get_rival_industry_buttons()
	var pol_btns: Dictionary = modal.get_rival_politics_buttons()
	for expected_c in [4, 6, 8, 12]:
		_assert_true(rc_btns.has(expected_c), "應具同行字號按鈕 %d" % expected_c)
	for expected_d in ["relaxed", "standard", "cutthroat", "custom"]:
		_assert_true(rd_btns.has(expected_d), "應具宿敵強度按鈕 %s" % expected_d)
	for expected_tf in ["relaxed", "standard", "cutthroat"]:
		_assert_true(tf_btns.has(expected_tf), "應具跑商節奏按鈕 %s" % expected_tf)
	for expected_ind in ["maritime_only", "steady", "tycoon"]:
		_assert_true(ind_btns.has(expected_ind), "應具實業野心按鈕 %s" % expected_ind)
	for expected_pol in ["benevolent", "pragmatic", "ruthless"]:
		_assert_true(pol_btns.has(expected_pol), "應具官商手腕按鈕 %s" % expected_pol)

	# 選擇自訂格局自動展開三維微調
	modal.select_rival_difficulty("custom")
	_assert_true(modal.is_custom_dimensions_expanded(), "選擇自訂格局應自動展開三維微調")

	var sum_txt: String = modal.get_summary_text()
	_assert_true("母港：" in sum_txt and "本銀：" in sum_txt and "同行：" in sum_txt, "常駐摘要條應含母港/本銀/同行: %s" % sum_txt)
	_assert_true("50,000.00" in sum_txt, "常駐摘要條本銀須保留兩位小數: %s" % sum_txt)

	_collect_text_and_check(
		modal,
		["AI", "Lv.", "NPC", "貧民", "同行家底", "×", "|", "｜", "一、", "二、", "✕", "▼", "←", "→"],
		"NewGameSetupModal"
	)

	modal.select_rival_count(12)
	modal.select_rival_trade_fleet("cutthroat")
	modal.select_rival_industry("maritime_only")
	modal.select_rival_politics("ruthless")
	var sub: Dictionary = modal.submit_launch()
	_assert_true(bool(sub.get("ok", false)), "submit_launch 應成功")
	var ov: Dictionary = sub.get("overrides", {}) as Dictionary
	_assert_true(bool(ov.get("mirror_player_start", false)), "launch overrides mirror_player_start 應為 true")
	_assert_eq_int(int(ov.get("rival_count", -1)), 12, "launch overrides rival_count 應為 12")
	_assert_eq_str(String(ov.get("rival_difficulty_preset", "")), "custom", "launch overrides difficulty 應為 custom")
	_assert_eq_str(String(ov.get("rival_trade_fleet_profile", "")), "cutthroat", "launch overrides trade_fleet 應為 cutthroat")
	_assert_eq_str(String(ov.get("rival_industry_profile", "")), "maritime_only", "launch overrides industry 應為 maritime_only")
	_assert_eq_str(String(ov.get("rival_politics_profile", "")), "ruthless", "launch overrides politics 應為 ruthless")

	root.remove_child(modal)
	modal.queue_free()


func _test_rival_counts_and_presets_and_official_staples() -> void:
	for cnt in [4, 6, 8, 12]:
		var s := GameSession.new()
		var res: Dictionary = s.start_new_game(TEST_SEED, {
			"home_port_id": TEST_HOME_PORT,
			"rival_count": cnt,
			"rival_starting_preset_id": "humble",
			"rival_aggression": "standard",
		})
		_assert_true(bool(res.get("ok", false)), "rival_count=%d 開局應成功: %s" % [cnt, String(res.get("error", ""))])
		var w: World = s.world()
		var off_cnt: int = 0
		var riv_cnt: int = 0
		var trader_type_s: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
		for fl in w.fleet_registry().list_fleets():
			var owner_type_s: String = String(fl.owner_account_ref[0])
			var owner_id: String = String(fl.owner_account_ref[1])
			if owner_type_s != trader_type_s:
				continue
			if w.is_official_staple_trader(owner_id):
				off_cnt += 1
				_assert_eq_int(fl.ships.size(), 1, "官督漕船應為單船")
				_assert_eq_str(String(fl.ships[0].ship_type.ship_type_id), "shachuan", "官督漕船應為沙船")
			else:
				riv_cnt += 1
				_assert_eq_str(String(fl.ships[0].ship_type.ship_type_id), "niaochuan", "humble 宿敵應配鳥船")
		_assert_eq_int(off_cnt, 21, "rival_count=%d 官督民生沙船隊數應恆為 21" % cnt)
		_assert_eq_int(riv_cnt, cnt, "rival_count=%d 宿敵初始隊數應等於設定值" % cnt)

	# 驗證 steady / wealthy 起跑船型
	var trader_type_s2: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	for spec in [["steady", "fuchuan", 50000], ["wealthy", "shachuan", 100000]]:
		var s2 := GameSession.new()
		var r2: Dictionary = s2.start_new_game(TEST_SEED, {
			"home_port_id": TEST_HOME_PORT,
			"rival_count": 4,
			"rival_starting_preset_id": String(spec[0]),
			"rival_aggression": "gentle",
		})
		_assert_true(bool(r2.get("ok", false)), "preset=%s 開局應成功" % String(spec[0]))
		var w2: World = s2.world()
		var m_scale: int = s2.money_scale()
		for fl in w2.fleet_registry().list_fleets():
			if String(fl.owner_account_ref[0]) != trader_type_s2:
				continue
			var oid: String = String(fl.owner_account_ref[1])
			if w2.is_official_staple_trader(oid):
				continue
			_assert_eq_str(String(fl.ships[0].ship_type.ship_type_id), String(spec[1]), "preset=%s 宿敵船型應符合" % String(spec[0]))
			var a_idx: int = w2.ledger().find_account(Ledger.AccountType.TRADER, oid)
			_assert_eq_int(w2.ledger().balance_of(a_idx), int(spec[2]) * m_scale, "preset=%s 宿敵庫銀應符合" % String(spec[0]))


func _test_ranking_filter_and_yamen_rename() -> void:
	var s := GameSession.new()
	var res: Dictionary = s.start_new_game(TEST_SEED, {
		"home_port_id": TEST_HOME_PORT,
		"rival_count": 8,
		"rival_starting_preset_id": "humble",
		"rival_aggression": "standard",
	})
	_assert_true(bool(res.get("ok", false)), "ranking 測試開局應成功")
	for _d in range(3):
		var dr: Dictionary = s.step_day()
		_assert_true(bool(dr.get("ok", false)), "推進 3 日應成功")

	# 官督漕船在 PolityGovernance 貢獻必須為 0
	var w: World = s.world()
	var pg: RefCounted = w.polity_governance()
	var trader_type_s3: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	if pg != null and bool(pg.call("enabled")):
		for fl in w.fleet_registry().list_fleets():
			if String(fl.owner_account_ref[0]) == trader_type_s3 and w.is_official_staple_trader(String(fl.owner_account_ref[1])):
				for cid in w.list_city_ids():
					_assert_eq_int(int(pg.call("port_contribution_raw", fl.owner_account_ref, cid)), 0, "官督漕船不可累積商引貢獻")

	# 天下商號榜過濾官船：僅剩玩家 + 8 宿敵 = 9 列
	var rk: Dictionary = s.build_merchant_ranking_data()
	var rows: Array = rk.get("rows", []) as Array
	_assert_eq_int(rows.size(), 9, "天下商號榜應過濾 21 支官船，僅餘 1 玩家 + 8 宿敵 = 9 家")
	for rv in rows:
		var rd: Dictionary = rv as Dictionary
		var tid: String = String(rd.get("entity_id", ""))
		var nm: String = String(rd.get("name_zh", ""))
		_assert_true(not tid.begins_with("official_"), "商號榜不可包含 official_ 實體: %s" % tid)
		_assert_true(not ("官督" in nm), "商號榜不可出現官督漕船: %s" % nm)
		_assert_true(not tid.begins_with("rival_") or not nm.begins_with("rival_"), "商號榜不可外露 rival_ 英文代號: %s" % nm)

	# 市舶司顯示「民間坊廂產籍」而非「城主私庫」
	var ym := YamenTreasuryModal.new()
	root.add_child(ym)
	ym.setup(s, UiRegistry.get_assets(), UiRegistry.get_theme_builder())
	ym.open_modal(TEST_HOME_PORT, YamenTreasuryModal.TAB_TREASURY)
	var ym_text: String = _collect_text_and_check(ym, ["城主私庫", "貧民"], "YamenTreasuryModal")
	_assert_true("民間坊廂產籍" in ym_text, "市舶司應顯示 '民間坊廂產籍'")
	_assert_true("本地庶民農坊與民居結餘" in ym_text, "市舶司應顯示 '本地庶民農坊與民居結餘'")
	root.remove_child(ym)
	ym.free()


func _test_save_load_roundtrip_and_legacy_compat() -> void:
	var s := GameSession.new()
	var res: Dictionary = s.start_new_game(TEST_SEED, {
		"home_port_id": TEST_HOME_PORT,
		"rival_count": 6,
		"rival_starting_preset_id": "steady",
		"rival_aggression": "cutthroat",
	})
	_assert_true(bool(res.get("ok", false)), "存讀檔測試開局應成功")
	var exp_res: Dictionary = s.export_session_save_dict("g26_rt", {}, 1766500000)
	_assert_true(bool(exp_res.get("ok", false)), "export_session_save_dict 應成功: %s" % String(exp_res.get("error", "")))
	var snap: Dictionary = exp_res.get("save_dict", {}) as Dictionary
	_assert_true(not snap.is_empty(), "save_dict 不應為空")

	var reloaded := GameSession.new()
	var lr: Dictionary = reloaded.load_session_from_save_dict(snap)
	_assert_true(bool(lr.get("ok", false)), "讀檔應成功: %s" % String(lr.get("error", "")))
	_assert_eq_int(reloaded.rival_count(), 6, "讀檔後應保留 rival_count=6")
	_assert_eq_str(reloaded.rival_starting_preset_id(), "steady", "讀檔後應保留 preset=steady")
	_assert_eq_str(reloaded.rival_aggression(), "cutthroat", "讀檔後應保留 aggression=cutthroat")
	for _d in range(2):
		var dr: Dictionary = reloaded.step_day()
		_assert_true(bool(dr.get("ok", false)), "讀檔續跑 2 日應成功")
	var chk: Dictionary = WorldSave.verify_world_integrity(reloaded.world())
	var rl: Dictionary = chk.get("redlines", {}) as Dictionary
	for k in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		_assert_eq_int(int(rl.get(k, -1)), 0, "讀檔續跑紅線 %s 須為 0 raw" % k)

	# 模擬舊版存檔缺 G26 欄位（向後相容）
	var legacy_snap: Dictionary = snap.duplicate(true)
	if legacy_snap.has("header") and legacy_snap["header"] is Dictionary:
		(legacy_snap["header"] as Dictionary).erase("rival_count")
		(legacy_snap["header"] as Dictionary).erase("rival_starting_preset_id")
		(legacy_snap["header"] as Dictionary).erase("rival_aggression")
	if legacy_snap.has("ui_state") and legacy_snap["ui_state"] is Dictionary:
		(legacy_snap["ui_state"] as Dictionary).erase("rival_count")
		(legacy_snap["ui_state"] as Dictionary).erase("rival_starting_preset_id")
		(legacy_snap["ui_state"] as Dictionary).erase("rival_aggression")
	var leg_sess := GameSession.new()
	var leg_r: Dictionary = leg_sess.load_session_from_save_dict(legacy_snap)
	_assert_true(bool(leg_r.get("ok", false)), "缺少 G26 欄位之舊存檔仍應無痛載入: %s" % String(leg_r.get("error", "")))
