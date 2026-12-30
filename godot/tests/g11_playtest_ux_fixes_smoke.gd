extends SceneTree
## G11 半年試玩 UX／資訊透明度與防呆全面修復專項無頭煙霧測試。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const World = preload("res://core/world/world.gd")
const WorldMapScreen = preload("res://ui/world_map/world_map_screen.gd")
const MarketTradeModal = preload("res://ui/world_map/market_trade_modal.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")
const BrokerGuildModal = preload("res://ui/world_map/broker_guild_modal.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")
const NotificationFeed = preload("res://ui/world_map/notification_feed.gd")

var _fails: Array[String] = []
var _checks: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails.append(msg)
		push_error("[FAIL] " + msg)


func _assert_eq_str(got: String, exp: String, msg: String) -> void:
	_assert_true(got == exp, "%s (got='%s', exp='%s')" % [msg, got, exp])


func _assert_eq_int(got: int, exp: int, msg: String) -> void:
	_assert_true(got == exp, "%s (got=%d, exp=%d)" % [msg, got, exp])


func _init() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"


func _run() -> void:
	var session := GameSession.new()
	var start_res: Dictionary = session.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "50000",
		"player_display_name": "大明海商",
	})
	_assert_true(bool(start_res.get("ok", false)), "開新局成功")
	session.set_sim_speed(0)
	UiRegistry.set_session(session)

	# 1. 零負號金額格式化檢查
	_assert_eq_str(session.format_money_raw(0, 2), "0.00", "0 raw 不得顯示 -0.00")
	_assert_eq_str(session.format_signed_money_raw(0, 2), "0.00", "signed 0 raw 不得顯示 -0.00")
	_assert_eq_str(GameSession._strip_negative_zero("-0.00"), "0.00", "應剝除 -0.00 負號")
	_assert_eq_str(GameSession._strip_negative_zero("-0"), "0", "應剝除 -0 負號")
	_assert_eq_str(GameSession._strip_negative_zero("-12.34"), "-12.34", "非零負數應保留負號")

	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	var screen: WorldMapScreen = map_ps.instantiate() as WorldMapScreen
	root.add_child(screen)
	await process_frame
	await process_frame

	var world: World = session.world()
	var fid: String = session.player_initial_fleet_id()
	var pf: Fleet.FleetInstance = world.fleet_registry().get_fleet(fid)
	var home_pid: String = String(pf.current_port_id)
	var qs: int = session.qty_scale()

	# 2. 維修按鈕無負號 & 整備倒數提前顯示
	var max_h: int = int((pf.ships[0] as Dictionary)["max_hull_raw"])
	pf.update_ships_hull({String((pf.ships[0] as Dictionary)["ship_id"]): int(max_h * 60 / 100)})
	var rep_spec: Dictionary = session.fleet_repair_action_spec(pf)
	var rep_lbl: String = String(rep_spec.get("label", ""))
	_assert_true(not rep_lbl.contains("-"), "維修按鈕不應含負號: %s" % rep_lbl)
	_assert_true(rep_lbl.begins_with("修滿（"), "維修按鈕應採 修滿（X 兩） 格式: %s" % rep_lbl)
	pf.update_ships_hull({String((pf.ships[0] as Dictionary)["ship_id"]): max_h})

	var card_d: Dictionary = session.build_fleet_sidebar_card_data(pf)
	if world.current_tick() < pf.earliest_departure_tick(session.port_min_stay_ticks()):
		_assert_true("靠港裝卸" in String(card_d.get("location_text", "")) or "駁船轉運" in String(card_d.get("location_text", "")), "停泊冷卻期側欄應提前顯示精準停港狀態")

	# 3. 市場單件現價 vs 批量均價、>=5% 偏離警示、精準單一禁用原因、部分成交與貨名按鈕高度
	var mkt_modal: MarketTradeModal = screen.find_child("MarketTradeModal", true, false) as MarketTradeModal
	_assert_true(mkt_modal != null, "應掛載 MarketTradeModal")
	screen.open_market_trade_modal(home_pid, fid, GameSession.CHANNEL_MARKET_SHIP)
	await process_frame
	var m_ctrls: Dictionary = mkt_modal.get_controls()
	var row_w: Dictionary = m_ctrls["row_widgets"] as Dictionary
	var any_gid: String = String(row_w.keys()[0])
	var name_btn: Button = (row_w[any_gid] as Dictionary)["name_btn"] as Button
	_assert_true(name_btn.custom_minimum_size.y >= 28.0, "商品貨名點擊高度應 >= 28px")

	# 單一禁用原因（無貨在艙 -> 船艙未持有此貨）
	var q_check: Dictionary = session.compute_effective_channel_quotes(home_pid, pf, GameSession.CHANNEL_MARKET_SHIP, "salt", 10)
	_assert_eq_str(String(q_check.get("right_disable_reason", "")), "船艙未持有此貨", "無貨賣出禁用原因應精準單一")

	# 批量預覽單件 vs 均價
	var pv_big: Dictionary = session.build_market_batch_preview(home_pid, pf, GameSession.CHANNEL_MARKET_SHIP, "rice", 100)
	_assert_true(not String(pv_big.get("spot_vs_batch_text", "")).is_empty(), "應輸出單件與批量均價對照")
	_assert_true(pv_big.has("price_impact_warning_text"), "批量預覽應含偏離警示欄位")

	# 測試部分成交截斷回饋（買最大港存+100）
	var mkt_stock_u: int = maxi(0, world.get_city(home_pid).market().max_buyable_quantity("salt")) / qs
	if mkt_stock_u > 0 and mkt_stock_u < 500:
		var part_res: Dictionary = session.execute_market_channel_action(home_pid, fid, GameSession.CHANNEL_MARKET_SHIP, "salt", true, mkt_stock_u + 100)
		_assert_true(bool(part_res.get("ok", false)), "部分成交買入應成功")
		_assert_true(bool(part_res.get("partial_fill", false)), "實際成交低於請求量應標記 partial_fill")
		_assert_true("實買" in String(part_res.get("message", "")), "部分成交訊息應明寫實買件數: %s" % String(part_res.get("message", "")))

	# 清倉後側欄無 0 件殘留行
	var cur_salt: int = pf.cargo_hold.quantity_of("salt")
	if cur_salt > 0:
		session.execute_market_channel_action(home_pid, fid, GameSession.CHANNEL_MARKET_SHIP, "salt", false, 0)
	var det_after: Dictionary = session.build_fleet_status_detail(pf)
	for cr_v in (det_after.get("cargo_rows", []) as Array):
		_assert_true(int((cr_v as Dictionary).get("qty_raw", 0)) > 0, "船隊側欄貨物清單嚴禁 0 件殘留行")
	screen.close_active_modal()
	await process_frame

	# 4. 自動航線預設修正、排序、禁用、警告與暫停原因
	var ar_data: Dictionary = session.build_fleet_auto_route_ui_data(fid)
	var p_opts: Array = ar_data.get("port_options", []) as Array
	_assert_true(p_opts.size() >= 2, "港口下拉應有多個港口")
	if p_opts.size() >= 2:
		var d0: int = int((p_opts[0] as Dictionary).get("leg_days_from_prev", 0))
		var d1: int = int((p_opts[1] as Dictionary).get("leg_days_from_prev", 0))
		var d_last: int = int((p_opts[p_opts.size() - 1] as Dictionary).get("leg_days_from_prev", 0))
		_assert_true(d0 <= d1 and d1 <= d_last, "站點下拉應依航程由近到遠排序")

	var sug_buy_txt: String = session.suggest_auto_route_buy_limit_text(home_pid, "rice")
	var spot_rice_raw: int = session.known_market_price_raw_for_port(home_pid, "rice")
	var sug_bf: Array = session.parse_price_limit_text_to_big_frac(sug_buy_txt).get("big_frac", BigFrac.zero())
	var sug_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(sug_bf, BigFrac.from_int(session.money_scale())))
	_assert_true(sug_raw >= spot_rice_raw, "預設買價應高於或等於已知市價 (+15%)")

	var ar_modal: AutoRouteModal = screen.find_child("AutoRouteModal", true, false) as AutoRouteModal
	_assert_true(ar_modal != null, "應掛載 AutoRouteModal")
	ar_modal.open_modal(fid)
	await process_frame
	ar_modal.add_stop(home_pid)
	var btn_tog: Button = ar_modal.get_controls()["btn_toggle"] as Button
	_assert_true(btn_tog.disabled, "站點 < 2 時應禁用啟用自動巡航鈕")
	ar_modal.add_stop("yazhou")
	_assert_true(btn_tog.disabled, "所有站點皆無有效動作時應禁用啟用自動巡航鈕")
	ar_modal.call("_quick_buy_good", "rice")
	var snap: Dictionary = ar_modal.get_draft_snapshot()
	var acts_sel: Array = ((snap["stops"] as Array)[1] as Dictionary)["actions"] as Array
	var b_act: Dictionary = acts_sel[0] as Dictionary
	_assert_true(not bool(b_act.get("unlimited_qty", true)), "新增買入預設應為限量而非不限量")
	_assert_true(String(b_act.get("mode", "")) == "AUTO", "新增買入預設應為 AUTO 動態算量模式")
	ar_modal.call("_quick_sell_goods", ["salt"])
	var snap2: Dictionary = ar_modal.get_draft_snapshot()
	var acts_sel2: Array = ((snap2["stops"] as Array)[1] as Dictionary)["actions"] as Array
	var s_act: Dictionary = acts_sel2[1] as Dictionary
	_assert_true(not bool(s_act.get("protect_cost_basis", true)), "新增賣出預設應不開啟強制保本保護")
	var warns: PackedStringArray = ar_modal.call("_collect_draft_warnings") as PackedStringArray
	_assert_true(warns.size() >= 1, "買入米但無賣出/卸棧動作時應產生提醒")
	# G38 防護欄要求每一站皆至少 1 項動作；補齊第 1 站動作後應可啟用
	if ar_modal.has_method("select_stop"):
		ar_modal.call("select_stop", 0)
	else:
		ar_modal.set("_selected_stop_idx", 0)
	ar_modal.call("_quick_sell_goods", ["rice"])
	_assert_true(not btn_tog.disabled, "各站皆具動作且 >=2 站後應可啟用")
	ar_modal.close_modal()
	await process_frame

	# 5. 牙行彙總去黑匣子 & 開局空態收斂
	var macro_d: Dictionary = session.build_macro_stats_ui_data("port", home_pid, "days_30", "rice")
	var sc: Dictionary = macro_d["summary_card"] as Dictionary
	_assert_true(not ("全海圖" in String(sc.get("cell2_label", ""))) or int(macro_d.get("reconcile_known_ports", 0)) >= int(macro_d.get("total_ports", 1)), "僅知少數港時標題不得稱全海圖")
	_assert_true("覆蓋" in String(sc.get("cell2_sub", "")), "彙總卡應同框揭露覆蓋港數")
	_assert_true("未計航程" in String(sc.get("cell4_sub", "")), "最佳價差應含免責提示")

	var bg_modal: BrokerGuildModal = screen.find_child("BrokerGuildModal", true, false) as BrokerGuildModal
	_assert_true(bg_modal != null, "應掛載 BrokerGuildModal")
	bg_modal.open_modal({"port_id": home_pid})
	await process_frame
	var mtv: Control = bg_modal.get_macro_table()
	var mtv_c: Dictionary = mtv.call("get_controls") as Dictionary
	var btn_unk: Button = mtv_c["btn_toggle_unknown"] as Button
	var unknown_cnt: int = int(macro_d.get("total_ports", 0)) - int(macro_d.get("reconcile_known_ports", 0))
	if unknown_cnt > 0:
		_assert_true(btn_unk.visible and ("展開其餘海港" in btn_unk.text or "展開舊錄港口" in btn_unk.text), "預設應折疊未即港並顯示展開鈕（got='%s'）" % btn_unk.text)
		btn_unk.pressed.emit()
		await process_frame
		_assert_true("收合其餘海港" in btn_unk.text or "收合舊錄港口" in btn_unk.text, "點擊後應切換為收合鈕（got='%s'）" % btn_unk.text)
	bg_modal.close_modal()
	await process_frame

	# 6. 右鍵外港：裝卸期開預約確認框，整備完畢一鍵直航，航行中右鍵觸發中途改道確認
	var ask_cd: Dictionary = screen.handle_map_right_click("yazhou")
	var act_cd: String = String(ask_cd.get("action", ""))
	_assert_true(act_cd in ["confirm_departure", "confirm_queue", "departed"], "右鍵外港應開確認／預約框或一鍵直航 (got=%s)" % act_cd)
	if act_cd != "departed":
		_assert_true(screen.is_departure_confirm_open(), "DepartureConfirmPopup 應處於開啟狀態")
		screen.cancel_pending_departure()
		_assert_eq_str(pf.status, Fleet.STATUS_DOCKED, "取消後船隊仍應維持停泊")
		var earliest: int = pf.earliest_departure_tick(session.port_min_stay_ticks())
		while world.current_tick() < earliest:
			session.step_tick()
		var ask_ok: Dictionary = screen.handle_map_right_click("yazhou")
		if String(ask_ok.get("action", "")) == "confirm_departure":
			ask_ok = screen.confirm_pending_departure()
		_assert_eq_str(String(ask_ok.get("action", "")), "departed", "整備完畢應實際離港")
		_assert_true(not ("｜" in String(ask_ok.get("message", ""))), "離港吐司不得含全形管線")
		_assert_true(not ("+8h" in String(ask_ok.get("message", ""))), "離港吐司不得含英文 +8h")
	else:
		_assert_true(not ("｜" in String(ask_cd.get("message", ""))), "離港吐司不得含全形管線")
		_assert_true(not ("+8h" in String(ask_cd.get("message", ""))), "離港吐司不得含英文 +8h")

	# 7. 帳房口徑一致性（期初以來淨增減 == 資產總值 - 期初本金）
	var acct_modal: AccountingModal = screen.find_child("AccountingModal", true, false) as AccountingModal
	_assert_true(acct_modal != null, "應掛載 AccountingModal")
	screen.open_exclusive_modal(WorldMapScreen.MODAL_ACCOUNTING)
	await process_frame
	var overview_txt: String = _collect_labels_text(acct_modal)
	_assert_true(not ("-0.00" in overview_txt), "帳房畫面不得出現 -0.00")
	_assert_true(not ("在途船貨帳面值" in overview_txt), "帳房畫面不得殘留舊稱 在途船貨帳面值")
	acct_modal.set_finance_subtab(1)
	await process_frame
	var stmt_txt: String = _collect_labels_text(acct_modal)
	_assert_true(("存貨估值" in stmt_txt) and ("船艙" in stmt_txt), "帳房財務報表應顯示存貨估值與船艙明細")
	screen.close_active_modal()
	await process_frame

	# 8. 通知去重、7 日自動歸檔與一鍵清除
	session._push_notice("auto_route_pause", "航線空跑止血", "福船一隊於香港已自動暫停：限價偏低", "auto_route", fid)
	session._push_notice("auto_route_pause", "航線空跑止血", "福船一隊於香港已自動暫停：限價偏低", "auto_route", fid)
	var pause_cnt: int = 0
	var rep_body: String = ""
	for nt_v in session.notices_all():
		var nt: Dictionary = nt_v
		if not bool(nt.get("read", false)) and String(nt.get("kind", "")) == "auto_route_pause":
			pause_cnt += 1
			rep_body = String(nt.get("body", ""))
	_assert_eq_int(pause_cnt, 1, "同船隊同類型空跑暫停未讀通知應原地去重")
	_assert_true("累計 2 次" in rep_body, "去重通知應顯示累計次數")

	var feed: NotificationFeed = screen.find_child("NotificationFeed", true, false) as NotificationFeed
	_assert_true(feed != null, "應掛載 NotificationFeed")
	feed.refresh()
	await process_frame
	_assert_true(feed.banner_count() >= 1, "應顯示未讀橫幅")
	session.notices_mark_all_read()
	feed.refresh()
	_assert_eq_int(session.notices_unread_count(), 0, "一鍵清除後未讀數應為 0")

	# 7 日自動歸檔（將該筆通知時間往回撥 7 個遊戲日驗證自動消退）
	session._push_notice("auto_route_pause", "航線空跑止血", "舊通知測試", "auto_route", fid)
	var all_n: Array = session.notices_all()
	var last_n: Dictionary = all_n[all_n.size() - 1] as Dictionary
	last_n["tick"] = world.current_tick() - (GameSession.NOTICE_AUTO_EXPIRE_DAYS * session.ticks_per_day())
	_assert_eq_int(session.notices_unread_count(), 0, "超過 7 遊戲日未互動之未讀通知應自動歸檔")

	screen.queue_free()
	await process_frame

	if _fails.is_empty():
		print("[PASS] g11_playtest_ux_fixes_smoke: %d/%d checks passed" % [_checks, _checks])
		quit(0)
	else:
		print("[FAIL] g11_playtest_ux_fixes_smoke: %d/%d failed" % [_fails.size(), _checks])
		for f in _fails:
			print("  - " + f)
		quit(1)


func _collect_labels_text(node: Node) -> String:
	var parts: PackedStringArray = PackedStringArray()
	if node is Label:
		parts.append((node as Label).text)
	for ch in node.get_children():
		parts.append(_collect_labels_text(ch))
	return "\n".join(parts)
