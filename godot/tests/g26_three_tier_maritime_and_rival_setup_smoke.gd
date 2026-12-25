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
	_assert_eq_str(String(GameSession.WORKER_CLASS_NAMES.get(Settlement.ResidentClass.POOR, "")), "平民", "poor 應顯示為平民")
	_assert_eq_str(String(GameSession.WORKER_CLASS_NAMES.get(Settlement.ResidentClass.MIDDLE, "")), "中產", "middle 應顯示為中產")
	_assert_eq_str(String(GameSession.WORKER_CLASS_NAMES.get(Settlement.ResidentClass.ELITE, "")), "精英", "elite 應顯示為精英")
	_assert_eq_str(String(GameSession.WORKER_CLASS_NAMES.get(Settlement.ResidentClass.RICH, "")), "富人", "rich 應顯示為富人")
	_assert_eq_str(String(LivelihoodUIHelper.CLASS_NAMES_ZH.get(Settlement.ResidentClass.POOR, "")), "平民", "Helper poor 應為平民")
	_assert_eq_str(String(LivelihoodUIHelper.CLASS_NAMES_ZH.get(Settlement.ResidentClass.MIDDLE, "")), "中產", "Helper middle 應為中產")
	_assert_eq_str(String(LivelihoodUIHelper.CLASS_NAMES_ZH.get(Settlement.ResidentClass.ELITE, "")), "精英", "Helper elite 應為精英")
	_assert_eq_str(String(LivelihoodUIHelper.CLASS_NAMES_ZH.get(Settlement.ResidentClass.RICH, "")), "富人", "Helper rich 應為富人")
	var found_pingmin: bool = false
	for col_v in AccountingModal.GAZETTE_COLUMNS:
		var lbl: String = String((col_v as Array)[0])
		_assert_true(not ("貧民" in lbl), "海疆港誌表頭不可殘留 '貧民': %s" % lbl)
		if "平民" in lbl:
			found_pingmin = true
	_assert_true(found_pingmin, "海疆港誌表頭應包含 '平民'")


func _test_new_game_setup_modal_rival_controls() -> void:
	var assets = UiRegistry.get_assets()
	var tb = UiRegistry.get_theme_builder()
	var modal := NewGameSetupModal.new()
	root.add_child(modal)
	modal.setup(assets, tb)
	modal.open_modal(true)

	var cfg0: Dictionary = modal.get_current_config()
	_assert_eq_int(int(cfg0.get("rival_count", -1)), 8, "開新局預設同行字號應為 8")
	_assert_eq_str(String(cfg0.get("rival_starting_preset_id", "")), "humble", "開新局預設同行家底應為 humble")
	_assert_eq_str(String(cfg0.get("rival_aggression", "")), "standard", "開新局預設商戰風氣應為 standard")

	var rc_btns: Dictionary = modal.get_rival_count_buttons()
	var rp_btns: Dictionary = modal.get_rival_preset_buttons()
	var ra_btns: Dictionary = modal.get_rival_aggression_buttons()
	for expected_c in [4, 6, 8, 12]:
		_assert_true(rc_btns.has(expected_c), "應具同行字號按鈕 %d" % expected_c)
	for expected_p in ["humble", "steady", "wealthy"]:
		_assert_true(rp_btns.has(expected_p), "應具同行家底按鈕 %s" % expected_p)
	for expected_a in ["gentle", "standard", "cutthroat"]:
		_assert_true(ra_btns.has(expected_a), "應具商戰風氣按鈕 %s" % expected_a)

	_collect_text_and_check(modal, ["AI", "Lv.", "NPC", "貧民"], "NewGameSetupModal")

	modal.select_rival_count(12)
	modal.select_rival_starting_preset("wealthy")
	modal.select_rival_aggression("cutthroat")
	var sub: Dictionary = modal.submit_launch()
	_assert_true(bool(sub.get("ok", false)), "submit_launch 應成功")
	var ov: Dictionary = sub.get("overrides", {}) as Dictionary
	_assert_eq_int(int(ov.get("rival_count", -1)), 12, "launch overrides rival_count 應為 12")
	_assert_eq_str(String(ov.get("rival_starting_preset_id", "")), "wealthy", "launch overrides preset 應為 wealthy")
	_assert_eq_str(String(ov.get("rival_aggression", "")), "cutthroat", "launch overrides aggression 應為 cutthroat")

	root.remove_child(modal)
	modal.free()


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
		_assert_eq_int(off_cnt, 13, "rival_count=%d 官督民生沙船隊數應恆為 13" % cnt)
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
	_assert_eq_int(rows.size(), 9, "天下商號榜應過濾 13 支官船，僅餘 1 玩家 + 8 宿敵 = 9 家")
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
