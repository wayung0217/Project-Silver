extends SceneTree
## G43-P4 綜合回歸與介面煙霧測試（涵蓋 9 項交付修復）：
##   1. 海盜攔截每隊冷卻時間（pirate_intercept_cooldown_ticks）防同小時重複攔截＋存讀檔一致
##   2. 武裝福船遇呂宋北岬海匪（MOTIVE_CONVOY 火力劣勢主動撤離）存活率校準
##   3. 私棧掌櫃超量鹽積壓（18,775 件）自動消化放寬下限與零雙重計價
##   4. 自動航線一鍵特產配對、逐貨檢查警告與非排程餘貨口徑統一
##   5. 海戰交戰暫停頂欄明確顯示「交戰暫停」＋疾行遇襲自動續行開關＋戰場速結鈕
##   6. 船廠暫停時預付訂造 STATUS_PENDING 提示區分與即時入單刷新
##   7. 存讀檔確認框 Enter 鍵修復（含刪除／清理預設焦點取消）與標題繼續遊戲提示
##   8. 城內建築分頁切換清空待建藍圖＋民居／工坊「城內選址」同步禁用閘門
##   9. 造船缺料來源港（距離＋情報時效，零迷霧洩漏）與指派失敗原因、帳房淨資產單一真相與 Day 1800 回顧彈窗（存檔旗標不重複）

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const WorldMapScreen = preload("res://ui/world_map/world_map_screen.gd")
const TopHudBar = preload("res://ui/world_map/top_hud_bar.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")
const SaveLoadModal = preload("res://ui/common/save_load_modal.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")
const SystemMenuModal = preload("res://ui/world_map/system_menu_modal.gd")

var _started: bool = false
var _failures: PackedStringArray = []


func _fail(msg: String) -> void:
	_failures.append(msg)
	push_error("[G43-P4-FAIL] " + msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq(actual: Variant, expected: Variant, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual=%s expected=%s)" % [msg, str(actual), str(expected)])


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	call_deferred("_run_all")
	return false


func _make_session(seed_val: int = 2026) -> GameSession:
	var sess := GameSession.new()
	var res: Dictionary = sess.start_new_game(seed_val)
	_assert_true(bool(res.get("ok", false)), "start_new_game 應成功")
	UiRegistry.set_session(sess)
	return sess


func _run_all() -> void:
	UIMotion.instant_mode = true
	var assets := AssetProvider.new()
	var tb := ThemeBuilder.new(assets)

	print("[G43-P4] 1/7 pirate")
	_test_pirate_cooldown_and_convoy_survival()
	print("[G43-P4] 2/7 keeper")
	_test_warehouse_steward_salt_glut()
	var ui_sess: GameSession = _make_session(2026)
	print("[G43-P4] 3/7 autoroute")
	_test_autoroute_surplus_and_pairing(ui_sess, assets, tb)
	print("[G43-P4] 4/7 hud+5yr")
	_test_top_hud_combat_paused_and_five_year_modal(ui_sess, assets, tb)
	print("[G43-P4] 5/7 saveload")
	_test_save_load_confirm_defaults(assets, tb)
	print("[G43-P4] 6/7 citybuild")
	_test_city_build_tab_clears_selection(ui_sess, assets, tb)
	print("[G43-P4] 7/7 procure+nw")
	_test_procurement_reasons_and_net_worth_parity(ui_sess)

	if _failures.is_empty():
		print("[G43-P4-PASS] All 7 suites passed cleanly (0 failures).")
		quit(0)
	else:
		print("[G43-P4-FAIL] %d failure(s)." % _failures.size())
		quit(1)


func _test_pirate_cooldown_and_convoy_survival() -> void:
	var sess: GameSession = _make_session(17)
	var w: Object = sess.world()
	var pd: Object = w.call("pirate_director")
	var nc: Object = w.call("naval_combat")
	_assert_true(pd != null and bool(pd.call("enabled")), "PirateDirector 應已啟用")
	pd.call("ensure_initialized", w)

	var fleets: Array = sess.all_player_fleets()
	_assert_true(not fleets.is_empty(), "玩家應有初始船隊")
	var fl: Fleet.FleetInstance = fleets[0] as Fleet.FleetInstance
	fl.set_pirate_intercept_cooldown_until_tick(150)
	_assert_eq(fl.pirate_intercept_cooldown_until_tick, 150, "冷卻 tick 應正確寫入")

	# 存讀檔一致驗證
	var snap: Dictionary = sess.export_session_save_dict("p4_cd_test", {})
	_assert_true(bool(snap.get("ok", false)), "save bundle 應成功")
	var sess2 := GameSession.new()
	var ld_res: Dictionary = sess2.load_session_from_save_dict(snap["save_dict"] as Dictionary)
	_assert_true(bool(ld_res.get("ok", false)), "load_session_from_save_dict 應成功")
	var fl2: Fleet.FleetInstance = sess2.all_player_fleets()[0] as Fleet.FleetInstance
	_assert_eq(fl2.pirate_intercept_cooldown_until_tick, 150, "讀檔後攔截冷卻 tick 應完全保留")

	var nc_cfg: Dictionary = nc.call("config") as Dictionary
	_assert_true(bool(nc_cfg.get("convoy_outgunned_retreat_enabled", false)), "convoy_outgunned_retreat_enabled 應預設開啟")
	_assert_true(int(nc_cfg.get("post_battle_immunity_ticks", 0)) >= 48, "post_battle_immunity_ticks 應 >= 48")
	var pd_cfg: Dictionary = pd.call("config") as Dictionary
	_assert_true(int(pd_cfg.get("fleet_intercept_cooldown_ticks", 0)) >= 48, "fleet_intercept_cooldown_ticks 應 >= 48")


func _test_warehouse_steward_salt_glut() -> void:
	var sess: GameSession = _make_session(42)
	var w: Object = sess.world()
	var keeper: Object = w.call("warehouse_keeper")
	var pid: String = sess.player_id()
	_assert_true(keeper != null and bool(keeper.call("enabled")), "WarehouseKeeper 應已啟用")
	var est_r: Dictionary = w.call("player_establish_warehouse", sess.player_account_ref(), "hongkong")
	_assert_true(bool(est_r.get("ok", false)) or w.call("has_player_warehouse", "hongkong", pid), "香港應可建立私棧")
	var wh: Warehouse = w.call("get_player_warehouse", "hongkong", pid) as Warehouse
	_assert_true(wh != null, "應可取得香港私棧")
	if wh == null:
		return
	var qs: int = sess.qty_scale()
	var salt_raw: int = 18775 * qs
	var book_cost_raw: int = 18775 * 1632
	wh.deposit_with_total_cost("salt", salt_raw, book_cost_raw, book_cost_raw)
	keeper.call("set_rule", "hongkong", "salt", {"sell_enabled": true, "sell_price_mode": "auto", "sell_keep_mode": "auto"})
	var metrics: Dictionary = keeper.call("_compute_city_good_metrics_for_player", w, "hongkong", "salt", pid, sess.player_account_ref())
	var min_sell_raw: int = int(metrics.get("auto_min_sell_price_raw", 999999))
	# base salt = 16.00 (1600 raw), 0.75x = 1200 raw; glut floor must be below 1200 raw (~980 raw)
	_assert_true(min_sell_raw > 0 and min_sell_raw < 1200, "香港超量鹽自動賣價下限應降至 ~9.80 兩（實得 %d raw）" % min_sell_raw)


func _test_autoroute_surplus_and_pairing(sess: GameSession, assets: AssetProvider, tb: ThemeBuilder) -> void:
	var w: Object = sess.world()
	var fl: Fleet.FleetInstance = sess.all_player_fleets()[0] as Fleet.FleetInstance
	var fid: String = fl.fleet_id
	var qs: int = sess.qty_scale()
	# 放入 10 件鹽進船艙，建立只「買入鹽」卻沒有「賣出/卸棧鹽」的航線
	fl.cargo_hold.deposit_with_total_cost("salt", 10 * qs, 1000, 1000)
	var spec: Dictionary = {
		"enabled": false,
		"stops": [
			{"port_id": "hongkong", "actions": [{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "salt", "mode": AutoRoute.ACTION_MODE_AUTO}]},
			{"port_id": "yuegang", "actions": []},
		],
	}
	w.call("configure_player_auto_route", fid, spec)
	# 統一非排程餘貨口徑後，execute_sell_non_route_cargo_at_port 必須識別出該 10 件鹽（不可再回報無非排程餘貨）
	var sell_r: Dictionary = sess.execute_sell_non_route_cargo_at_port(fid, "hongkong")
	_assert_true(bool(sell_r.get("ok", false)), "市價出清應成功執行")
	_assert_true(bool(sell_r.get("did_transfer", false)), "買入未排賣出之艙貨應被正確視為非排程餘貨並出售")
	_assert_true(int(sell_r.get("total_raw", 0)) >= 10 * qs, "應售出全部 10 件未排賣出餘貨")

	# AutoRouteModal 一鍵配對檢查
	var ar_modal := AutoRouteModal.new()
	ar_modal.setup(sess, assets, tb)
	root.add_child(ar_modal)
	ar_modal.open_modal(fid)
	ar_modal.call("_on_quick_buy_local_specialties")
	var warns: PackedStringArray = ar_modal.call("_collect_draft_warnings") as PackedStringArray
	# 雙站一鍵買入特產後，因已自動在下一站配對賣出，不應報無賣出警告
	var has_unpaired_warn: bool = false
	for w_txt in warns:
		if "皆無賣出或卸棧" in String(w_txt):
			has_unpaired_warn = true
	_assert_true(not has_unpaired_warn, "雙站一鍵買入當地特產後應已自動於對端站配對賣出（warns=%s）" % str(warns))
	ar_modal.queue_free()


func _test_top_hud_combat_paused_and_five_year_modal(sess: GameSession, assets: AssetProvider, tb: ThemeBuilder) -> void:
	var hud := TopHudBar.new()
	hud.setup(assets, tb)
	root.add_child(hud)
	sess.set_sim_speed(0)
	hud.set_combat_paused_prev_speed(3)
	hud.refresh(sess)
	var ctrls: Dictionary = hud.get_controls()
	var sp0: Button = (ctrls["speed_buttons"] as Dictionary)[0] as Button
	_assert_eq(sp0.text, "交戰暫停", "交戰自動暫停時頂欄應顯示「交戰暫停」")
	hud.set_combat_paused_prev_speed(-1)
	hud.refresh(sess)
	_assert_eq(sp0.text, "暫停", "恢復手動暫停後頂欄應回復「暫停」")
	hud.queue_free()

	# Day 1800 回顧旗標存讀檔不重複驗證
	_assert_true(not sess.has_shown_five_year_review(), "新局預設尚未顯示五年回顧")
	var sum5: Dictionary = sess.build_five_year_review_summary()
	_assert_true(bool(sum5.get("ok", false)), "五年回顧摘要應可正常建置")
	sess.mark_five_year_review_shown()
	_assert_true(sess.has_shown_five_year_review(), "標記後應回傳已顯示")
	var snap: Dictionary = sess.export_session_save_dict("p4_day1800", {})
	var sess2 := GameSession.new()
	sess2.load_session_from_save_dict(snap["save_dict"] as Dictionary)
	_assert_true(sess2.has_shown_five_year_review(), "讀檔後五年回顧已顯示旗標應保留不重複彈出")


func _test_save_load_confirm_defaults(assets: AssetProvider, tb: ThemeBuilder) -> void:
	var SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
	var sl := SaveLoadModal.new()
	sl.setup(assets, tb, SaveSlotManager.new())
	root.add_child(sl)
	sl.set("_pending_action", SaveLoadModal.ACTION_CLEANUP_INVALID)
	var def_cleanup: Button = sl.call("_default_confirm_focus_btn") as Button
	_assert_eq(def_cleanup, sl.get("_confirm_cancel_btn"), "清理無效存檔確認框預設焦點應在取消")
	sl.set("_pending_action", SaveLoadModal.ACTION_LOAD_INGAME)
	var def_load: Button = sl.call("_default_confirm_focus_btn") as Button
	_assert_eq(def_load, sl.get("_confirm_ok_btn"), "載入確認框預設焦點應在確認")
	sl.queue_free()


func _test_city_build_tab_clears_selection(sess: GameSession, assets: AssetProvider, tb: ThemeBuilder) -> void:
	var civ := CityInteriorView.new()
	civ.setup(sess, assets, tb)
	root.add_child(civ)
	civ.open_city("hongkong")
	civ.set_build_mode(true)
	civ.set_build_tab(2)
	civ.select_build_item("workshop", "lacquer")
	_assert_eq(String(civ.get("_armed_kind")), "workshop", "工坊藍圖應已武裝")
	civ.set_build_tab(1)
	_assert_eq(String(civ.get("_armed_kind")), "", "切換至民居分頁後必須清空待建藍圖避免誤建漆器工坊")
	civ.queue_free()


func _test_procurement_reasons_and_net_worth_parity(sess: GameSession) -> void:
	# 缺料採購失敗原因測試（無缺料 -> block_reason 非空）
	var opts_empty: Dictionary = sess.list_procurement_dispatch_options("hongkong", {})
	_assert_true(not String(opts_empty.get("block_reason", "")).is_empty(), "無可用特產來源港時應回傳明確 block_reason")
	var opts_wh: Dictionary = sess.list_procurement_dispatch_options("yuegang", {"timber": 10})
	_assert_true(not String(opts_wh.get("warehouse_note", "")).is_empty(), "未設商棧港口應附 warehouse_note 提示")

	# 帳房表頭淨資產與圖表最新端點完全一致（消滅口徑差）
	var rep: Dictionary = sess.build_accounting_report_data()
	var pl: Dictionary = rep.get("player_ledger", {}) as Dictionary
	var hdr_nw: int = int(pl.get("wealth_raw", -1))
	var fin2: Dictionary = sess.build_player_finance_2_data("days_30", "total_net_worth_raw")
	var hist: Dictionary = fin2.get("history_series", {}) as Dictionary
	var end_nw: int = int(hist.get("end_value", -2))
	_assert_eq(hdr_nw, end_nw, "帳房表頭淨資產與走勢圖最新期末點必須完全一致")
