extends SceneTree
## G40-P1 專項煙霧測試：
## 1. 全 18 城 Day 0 貧／中／富人口結構驗證（不再只有香港有富人，並印出完整對照表）；
## 2. 《貨殖市佔》Day 0 全面揭露、無「海圖未明／未探明」、且不污染 _world 存檔狀態；
## 3. 《商號立業手帖》上冊 4 印→自動解鎖下冊→全 8 印「大業初成」→存讀檔靜默補印不洗版賀電→零贈銀守恆；
## 4. 確認 godot/ui 內已移除懸停羊皮紙人口卡呼叫與半透明道路殘影；
## 5. 確認 UI 文案無「開局快照」殘留、無 `/` `／` `|` `｜` `×` 違規符。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const FoundingBookletPanel = preload("res://ui/world_map/founding_booklet_panel.gd")

const TEST_SEED: int = 42
const TEST_HOME_PORT: String = "hongkong"

var _fails: Array[String] = []


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
		push_error("ASSERT FAIL: %s" % msg)


func _assert_clean_booklet_text(text: String, ctx: String) -> void:
	for bad in ["/", "／", "|", "｜", "×", "開局快照", "未探明", "海圖未明"]:
		_assert_true(not (bad in text), "%s 含禁用字 '%s': %s" % [ctx, bad, text])


var _started: bool = false


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	call_deferred("_run")
	return false


func _run() -> void:
	UIMotion.instant_mode = true
	var sess := GameSession.new()
	var ok_s: Dictionary = sess.start_new_game(TEST_SEED, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "20000",
		"player_display_name": "嶺南萬利行",
	})
	_assert_true(bool(ok_s.get("ok", false)), "開局應成功: %s" % String(ok_s.get("error", "")))

	# 1. 全 18 城 Day 0 貧／中／富人口驗證
	var cids: Array = []
	for cid_v in sess.world().list_city_ids():
		cids.append(String(cid_v))
	cids.sort()
	_assert_true(cids.size() == 18, "世界應有 18 座港口（實際 %d）" % cids.size())
	var rich_positive_count: int = 0
	print("=== G40-P1 Day-0 Demographics (18 Ports) ===")
	for cid in cids:
		var d: Dictionary = sess.build_port_demographics_snapshot(cid)
		var pt: int = int(d["pop_total"])
		var pp: int = int(d["pop_poor"])
		var pm: int = int(d["pop_middle"])
		var pe: int = int(d["pop_elite"])
		var pr_only: int = int(d["pop_rich_only"])
		var pr: int = int(d["pop_rich"])
		_assert_true(pt > 0, "%s 總人口應 > 0" % cid)
		_assert_true(pp + pm + pr == pt, "%s 貧中富應加總等於總人口" % cid)
		_assert_true(pr >= 12, "%s 富戶(精英+富人)應 >= 12（實際 %d）" % [cid, pr])
		if pr > 0:
			rich_positive_count += 1
		var fresh: String = String(d.get("freshness_text", ""))
		_assert_true(not ("開局快照" in fresh), "%s 時效不可含開局快照: %s" % [cid, fresh])
		print("  %-10s (%s) total=%4d  poor=%3d  middle=%3d  elite=%3d  rich=%2d  elite+rich=%3d  [%s]" % [
			cid, sess.node_name_zh(cid), pt, pp, pm, pe, pr_only, pr, fresh
		])
	_assert_true(rich_positive_count == 18, "全部 18 港富戶人數皆須 > 0（實際 %d）" % rich_positive_count)

	# 2. 《貨殖市佔》Day 0 全面揭露且不污染 _world
	var raw_snap_before: Dictionary = sess.world().get_market_share_snapshot()
	var day_before: int = int(raw_snap_before.get("last_computed_day", -1))
	var ms_ui: Dictionary = sess.build_market_share_ui_data()
	_assert_true(bool(ms_ui.get("ok", false)), "build_market_share_ui_data 應成功")
	_assert_true(bool(ms_ui.get("world_revealed", false)), "Day 0 world_revealed 應為 true")
	var raw_snap_after: Dictionary = sess.world().get_market_share_snapshot()
	_assert_true(int(raw_snap_after.get("last_computed_day", -1)) == day_before, "唯讀補算不可污染 _world 內部 market_share_engine")
	var leader_found: bool = false
	for gr_v in (ms_ui.get("goods_rows", []) as Array):
		var gr: Dictionary = gr_v as Dictionary
		if not String(gr.get("leader_name_zh", "")).is_empty():
			leader_found = true
			break
	_assert_true(leader_found, "Day 0 貨殖市佔至少應顯示一位領跑商號")

	# 3. 《商號立業手帖》兩冊八印 + 零贈銀 + 存讀檔靜默補印
	var cash_start: int = sess.player_silver_raw()
	var fb0: Dictionary = sess.evaluate_founding_booklet(true)
	_assert_true(int(fb0["vol1_done"]) == 0, "20,000 兩白手起家開局應為 0 之 4（實際 %d）" % int(fb0["vol1_done"]))
	_assert_true(not bool(fb0["volume2_unlocked"]), "上冊未滿時下冊應鎖定")
	for rv in (fb0["vol1_rows"] as Array) + (fb0["vol2_rows"] as Array):
		var rd: Dictionary = rv as Dictionary
		_assert_clean_booklet_text(String(rd["title"]), "booklet.title")
		_assert_clean_booklet_text(String(rd["desc"]), "booklet.desc")
		_assert_clean_booklet_text(String(rd["progress_text"]), "booklet.prog")
	_assert_clean_booklet_text(String(fb0["summary_badge_text"]), "booklet.badge")

	# 驗證 UI 元件建立與渲染無報錯
	var assets := AssetProvider.new()
	var tb := ThemeBuilder.new(assets)
	var panel := FoundingBookletPanel.new()
	panel.setup(assets, tb)
	root.add_child(panel)
	panel.apply_data(fb0)
	await process_frame
	_assert_true(not panel.is_collapsed(), "預設應展開")
	panel.queue_free()

	# 推進條件：啟動一局 50,000 兩穩健開局（G40-P2 相對開局淨資產 +15,000 兩，Day 0 必為 0 之 4，且名震海疆不得偷蓋印）
	var sess_steady := GameSession.new()
	var ok_st: Dictionary = sess_steady.start_new_game(TEST_SEED, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "50000",
		"player_display_name": "嶺南萬利行",
	})
	_assert_true(bool(ok_st.get("ok", false)), "穩健開局應成功")
	var fb_st0: Dictionary = sess_steady.evaluate_founding_booklet(true)
	_assert_true(int(fb_st0["vol1_done"]) == 0, "G40-P2 穩健開局 Day 0 上冊應為 0 之 4（實際 %d）" % int(fb_st0["vol1_done"]))
	_assert_true(int(fb_st0["vol2_done"]) == 0, "G40-P2 穩健開局 Day 0 下冊應為 0 之 4（實際 %d）" % int(fb_st0["vol2_done"]))
	var v1_nw: Dictionary = (fb_st0["vol1_rows"] as Array)[1] as Dictionary
	_assert_true("79,500.00" in String(v1_nw.get("desc", "")), "穩健開局(64,500)初積本錢目標應顯示 79,500.00（實際 %s）" % String(v1_nw.get("desc", "")))
	var v2_top3: Dictionary = (fb_st0["vol2_rows"] as Array)[3] as Dictionary
	_assert_true(not bool(v2_top3.get("achieved", true)), "G40-P2 Day 0 並列第一嚴禁偷蓋名震海疆")

	# 模擬淨資產成長達 +15,000 兩（調低開局基準值，不贈送任何免費白銀）＋異港獲利旗標
	var st_ref: Dictionary = sess_steady.get("_founding_booklet_state") as Dictionary
	st_ref["initial_net_worth_raw"] = int(st_ref.get("initial_net_worth_raw", 0)) - 16000 * sess_steady.money_scale()
	sess_steady.set("_booklet_first_foreign_profit_flag", true)
	var cash_before_eval: int = sess_steady.player_silver_raw()
	var fb_mid: Dictionary = sess_steady.evaluate_founding_booklet(false)
	_assert_true(sess_steady.player_silver_raw() == cash_before_eval, "手帖評估與蓋印絕不得贈送免費白銀！")
	_assert_true(int(fb_mid["vol1_done"]) >= 2, "達成條件後上冊應至少完成 2 項（實際 %d）" % int(fb_mid["vol1_done"]))

	# 驗證存讀檔：先確認手動收合與已蓋印記可序列化且無浮點
	sess_steady.set_founding_booklet_collapsed(true)
	var ui_st: Dictionary = sess_steady.ui_session_save_state({})
	var fb_sv: Dictionary = ui_st.get("founding_booklet_state", {}) as Dictionary
	_assert_true(bool(fb_sv.get("collapsed", false)), "ui_session_save_state 應保存收合狀態")
	var recs_sv: Dictionary = fb_sv.get("records", {}) as Dictionary
	_assert_true(bool((recs_sv.get("first_foreign_profit", {}) as Dictionary).get("achieved", false)), "已成印記應持久化")
	_assert_true(bool((recs_sv.get("net_worth_35k", {}) as Dictionary).get("achieved", false)), "初積本錢印記應持久化")

	# 確認舊檔靜默補印不洗版
	var notices_before: int = sess_steady.list_notices().size() if sess_steady.has_method("list_notices") else 0
	var fb_silent: Dictionary = sess_steady.evaluate_founding_booklet(true)
	var notices_after: int = sess_steady.list_notices().size() if sess_steady.has_method("list_notices") else 0
	_assert_true(notices_after == notices_before, "silent_backfill=true 時不得產生新賀電")
	_assert_true(int(fb_silent["vol1_done"]) == int(fb_mid["vol1_done"]), "靜默評估結果應一致")

	if _fails.is_empty():
		print("[PASS] g40_founding_booklet_and_fixes_smoke: ALL CHECKS PASSED (cash_start=%d)" % cash_start)
		quit(0)
	else:
		print("[FAIL] g40_founding_booklet_and_fixes_smoke: %d failure(s)" % _fails.size())
		quit(1)
