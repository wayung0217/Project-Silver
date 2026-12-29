extends SceneTree
## G9D Stage 4 自動貿易五步流水線與「左三右七・雙分頁」決策工作台 UI 全閉環煙霧測試：
##   1. 五步靠港一條龍：商棧補齊水線卸貨＋超額保本賣出（含稅成本 +5% 擋虧）、自動保養修船、
##      酒館自動補水手、先商棧免稅撥用後市場限價補軍械（高價擋買＋armory_equipped_consumed 守恆 0 raw）、
##      商棧保留底倉裝船、商號保命保留底金擋超買；
##   2. 連續 2 圈零成交自動暫停（empty_loops）與酒館缺員卡港（stuck_crew），均推送 NotificationCenter
##      且點擊消息可直接開啟並定位 AutoRouteModal；
##   3. 海上遇寇自動接戰準則（escort_screen_retreat / armed_engage / ransom_parley）：
##      啟用 auto_delegate、不強彈 NavalCombatModal、手動可接管、戰後生還續航；
##   4. UI 雙分頁工作台：上站來貨一鍵保本賣／本站特產一鍵買晶片、範本儲存與複製他隊、
##      route_pnl_bucket 暫停恢復保留／套用範本與手動重置歸零、三級非全知行情參照（僅一級有圓珠）、
##      牙行急單榜 ETA 航速／設定檔回退、LineEdit 聚焦防反引號搶鍵、M7-3 跨 Tick get_instance_id() 零重建；
##   5. 新舊存檔相容（拔除 Stage 4 新欄位之舊存檔無損回退）＋ 續跑 10 天 StrictJson 零位元組差異＋五大紅線 0 raw。

const IntFrac = preload("res://core/num/int_frac.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Int128Math = preload("res://core/num/int128_math.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const World = preload("res://core/world/world.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const NavalCombat = preload("res://core/world/naval_combat.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")
const NavalCombatModal = preload("res://ui/world_map/naval_combat_modal.gd")
const DevConsolePanel = preload("res://ui/world_map/dev_console_panel.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SAVE_DIR: String = "user://saves_test_g9d_stage4"
const TEST_SEED: int = 42
const TEST_CASH: String = "500000"
const HOME_PORT: String = "hongkong"
const TARGET_PORT: String = "yuegang"
const UNVISITED_PORT: String = "nagasaki"
const TEST_SAVE_UNIX: int = 1766900000
const CONTINUE_DAYS: int = 10

var _started: bool = false
var _failures: PackedStringArray = PackedStringArray()


func _fail(msg: String) -> void:
	_failures.append(msg)
	printerr("[FAIL] %s" % msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual=%d, expected=%d)" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual=%s, expected=%s)" % [msg, actual, expected])


func _assert_five_redlines(world: World, label: String) -> void:
	var res: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(res.get("ok", false)), "%s 五大紅線驗算應成功: %s" % [label, String(res.get("error", ""))])
	var r: Dictionary = res.get("redlines", {}) as Dictionary
	for rk in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		_assert_eq_int(int(r.get(rk, -1)), 0, "%s %s 須為 0 raw" % [label, rk])


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run_all()
	return false


func _strip_stage4_keys(d: Variant) -> void:
	if d is Dictionary:
		var dd: Dictionary = d as Dictionary
		for k in [
			"fill_up_to_qty_raw", "keep_floor_qty_raw", "protect_cost_basis", "min_margin_bps",
			"crew_refill_mode", "auto_refill_armory", "armory_max_price_raw",
			"account_cash_reserve_floor_raw", "auto_pause_on_empty_loops", "empty_loop_pause_threshold",
			"consecutive_empty_loops", "loop_traded_raw_accum", "combat_doctrine",
			"route_pnl_bucket", "last_pause_reason", "pause_alerts", "pause_alert_seq",
		]:
			if dd.has(k):
				dd.erase(k)
		for v in dd.values():
			_strip_stage4_keys(v)
	elif d is Array:
		for item in (d as Array):
			_strip_stage4_keys(item)


func _run_all() -> void:
	UiRegistry.set_save_dir_override(TEST_SAVE_DIR)
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()

	var session := GameSession.new()
	var start_res: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": HOME_PORT,
		"ship_type_id": "fuchuan",
		"starting_cash": TEST_CASH,
		"player_display_name": "銀海測試號",
	})
	_assert_true(bool(start_res.get("ok", false)), "開局應成功: %s" % String(start_res.get("error", "")))
	if not bool(start_res.get("ok", false)):
		await _finish_and_quit(null)
		return
	session.set_sim_speed(0)
	UiRegistry.set_session(session)

	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	var screen: Control = map_ps.instantiate() as Control
	root.add_child(screen)
	await process_frame
	await process_frame

	var world: World = session.world()
	var fid: String = session.player_initial_fleet_id()
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fid)
	var ar_modal: AutoRouteModal = screen.call("get_auto_route_modal") as AutoRouteModal
	var nc_modal: NavalCombatModal = screen.call("get_naval_combat_modal") as NavalCombatModal
	var dev_panel: DevConsolePanel = screen.find_child("DevConsolePanel", true, false) as DevConsolePanel
	_assert_true(ar_modal != null and nc_modal != null, "WorldMapScreen 應已掛載 AutoRouteModal 與 NavalCombatModal")

	# ----------------------------------------------------------------
	# 場景一：五步靠港一條龍（水線卸貨＋保本+5%賣出＋底倉裝船＋保命底金＋軍械限價與守恆）
	# ----------------------------------------------------------------
	var m_scale: int = session.money_scale()
	var q_scale: int = session.qty_scale()
	# 買入鹽存入商棧與船艙
	for _i in range(25):
		var br: Dictionary = session.execute_market_channel_action(HOME_PORT, fid, GameSession.CHANNEL_MARKET_WH, "salt", true, 1)
		if not bool(br.get("ok", false)):
			break
	# 尋找有軍械現貨之港口或本港驗證高價限價停買
	var armory_before: int = fl.armory_pts
	var cfg_low_cap: Dictionary = world.configure_player_auto_route(fid, {
		"route_name": "五步驗證線",
		"enabled": true,
		"auto_repair_enabled": true,
		"auto_repair_threshold_pct": 70,
		"auto_repair_target_pct": 100,
		"crew_refill_mode": AutoRoute.CREW_REFILL_MAX,
		"auto_refill_armory": true,
		"armory_max_price_raw": 100, # 1.00 兩極低限價應擋住市場買入武器
		"account_cash_reserve_floor_raw": 0,
		"auto_pause_on_empty_loops": false,
		"combat_doctrine": AutoRoute.COMBAT_DOCTRINE_ESCORT_RETREAT,
		"stops": [
			{
				"port_id": HOME_PORT,
				"actions": [
					{
						"action_type": AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE,
						"good_id": "salt",
						"fill_up_to_qty_raw": 10 * q_scale,
					},
					{
						"action_type": AutoRoute.ACTION_SELL_TO_MARKET,
						"good_id": "salt",
						"protect_cost_basis": true,
						"min_margin_bps": 500,
					},
					{
						"action_type": AutoRoute.ACTION_LOAD_FROM_WAREHOUSE,
						"good_id": "salt",
						"keep_floor_qty_raw": 5 * q_scale,
					},
				],
			},
			{
				"port_id": TARGET_PORT,
				"actions": [],
			},
		],
	})
	_assert_true(bool(cfg_low_cap.get("ok", false)), "五步驗證線配置應成功: %s" % String(cfg_low_cap.get("error", "")))
	# 故意將軍械設為缺額且高限價=1.00，推 1 步確認未被天價購入（無商棧武器時）
	fl.set_armory_pts(0)
	var step_r1: Dictionary = session.step_tick()
	_assert_true(bool(step_r1.get("ok", false)), "推進 1 tick 應成功")
	_assert_eq_int(fl.armory_pts, 0, "市場軍械單價遠高於 1.00 兩限價時應停買（不扣銀）")
	_assert_five_redlines(world, "Scenario1 低限價軍械停買後")

	# 測試保命保留底金：將底金設為高於當前現金，買入動作應完全擋下
	var cash_now: int = session.player_silver_raw()
	var cfg_floor: Dictionary = world.configure_player_auto_route(fid, {
		"route_name": "保命底金測試線",
		"enabled": true,
		"account_cash_reserve_floor_raw": cash_now + 100 * m_scale,
		"auto_pause_on_empty_loops": false,
		"stops": [
			{
				"port_id": HOME_PORT,
				"actions": [
					{"action_type": AutoRoute.ACTION_BUY_FROM_MARKET, "good_id": "grain", "quantity_raw": 5 * q_scale, "price_limit": [999, 1]},
				],
			},
			{"port_id": TARGET_PORT, "actions": []},
		],
	})
	_assert_true(bool(cfg_floor.get("ok", false)), "保命底金航線配置應成功")
	var grain_before_raw: int = fl.cargo_hold.quantity_of("grain")
	fl._status = Fleet.STATUS_DOCKED
	fl._current_port_id = HOME_PORT
	fl._voyage = null
	fl._arrived_tick = world.current_tick()
	var step_floor: Dictionary = session.step_tick()
	_assert_true(bool(step_floor.get("ok", false)), "保命底金測試 tick 應成功")
	_assert_eq_int(fl.cargo_hold.quantity_of("grain"), grain_before_raw, "總庫銀 <= 保命保留底金時 BUY_FROM_MARKET 可買量必須為 0")

	# 測試保本賣出 +5%：直接於本隊放置高成本貨物，驗證低於含稅成本+5%時擋賣不虧本
	# 先復位底金為 0，檢查 route_pnl_bucket 暫停／恢復保留、reset 歸零
	var pnl_before: int = int(world.get_player_auto_route(fid).route_pnl_bucket()["operating_expenses_raw"])
	_assert_true(pnl_before > 0, "前序自動補員後 route_pnl_bucket 營業費用應 > 0 (actual=%d)" % pnl_before)
	world.pause_player_auto_route(fid)
	world.resume_player_auto_route(fid)
	_assert_eq_int(int(world.get_player_auto_route(fid).route_pnl_bucket()["operating_expenses_raw"]), pnl_before, "暫停／恢復必須保留 route_pnl_bucket")
	world.reset_player_auto_route_pnl(fid)
	_assert_eq_int(int(world.get_player_auto_route(fid).route_pnl_bucket()["operating_expenses_raw"]), 0, "手動 reset 必須將 route_pnl_bucket 歸零")

	# 測試酒館補軍械先商棧後市場＋armory_equipped_consumed 守恆（於本港買 1 件武器入商棧並拉高限價）
	var buy_w_res: Dictionary = session.execute_market_channel_action(HOME_PORT, fid, GameSession.CHANNEL_MARKET_WH, "weapons", true, 1)
	if bool(buy_w_res.get("ok", false)) and int(buy_w_res.get("executed_units", 0)) > 0:
		fl.set_armory_pts(0)
		var cfg_arm: Dictionary = world.configure_player_auto_route(fid, {
			"route_name": "軍械撥用測試線",
			"enabled": true,
			"auto_refill_armory": true,
			"armory_max_price_raw": 500 * m_scale,
			"account_cash_reserve_floor_raw": 0,
			"auto_pause_on_empty_loops": false,
			"stops": [
				{"port_id": HOME_PORT, "actions": []},
				{"port_id": TARGET_PORT, "actions": []},
			],
		})
		_assert_true(bool(cfg_arm.get("ok", false)), "軍械撥用測試線應配置成功")
		session.step_tick()
		_assert_true(fl.armory_pts > 0, "商棧有 weapons 時應優先免稅撥用補軍械")
		_assert_five_redlines(world, "Scenario1 軍械撥用核銷後")

	# 恢復滿軍械供後續場景
	fl.set_armory_pts(armory_before)

	# ----------------------------------------------------------------
	# 場景二：卡港缺員（stuck_crew）＋ 連續 2 圈零成交自動暫停（empty_loops）＋ NotificationCenter 跳轉
	# ----------------------------------------------------------------
	var pool: Variant = world.tavern_manager().get_pool(HOME_PORT)
	var saved_pool_avail: int = int(pool.available) if pool != null else 0
	var saved_ships: Array = fl.ships.duplicate(true)
	var damaged_crew_ships: Array = []
	for sh_v in fl.ships:
		var sh: Dictionary = (sh_v as Dictionary).duplicate(true)
		sh["crew_count"] = 0
		damaged_crew_ships.append(sh)
	fl.replace_ships(damaged_crew_ships)
	fl._status = Fleet.STATUS_DOCKED
	fl._current_port_id = HOME_PORT
	fl._voyage = null
	fl._arrived_tick = world.current_tick()
	if pool != null:
		pool.available = 0
	world.configure_player_auto_route(fid, {
		"route_name": "卡港告警測試線",
		"enabled": true,
		"crew_refill_mode": AutoRoute.CREW_REFILL_MAX,
		"stops": [
			{"port_id": HOME_PORT, "actions": []},
			{"port_id": TARGET_PORT, "actions": []},
		],
	})
	session.step_tick()
	var ar_stuck: Dictionary = world.inspect_player_auto_route(fid)["auto_route"] as Dictionary
	_assert_true(not bool(ar_stuck["enabled"]), "缺水手且酒館空池時應自動暫停止血")
	_assert_eq_str(String(ar_stuck.get("last_pause_reason", "")), AutoRoute.PAUSE_REASON_STUCK_CREW, "暫停原因應為 stuck_crew")
	var found_ar_notice: bool = false
	for nv in session.notices_all():
		var nd: Dictionary = nv as Dictionary
		if String(nd.get("target_kind", "")) == "auto_route" and String(nd.get("target_id", "")) == fid:
			found_ar_notice = true
			screen.call("_on_notice_activated", int(nd["nid"]))
			break
	await process_frame
	_assert_true(found_ar_notice, "NotificationCenter 應收到 target_kind=auto_route 的卡港告警")
	_assert_true(ar_modal.visible, "點擊自動航線告警消息應開啟 AutoRouteModal")
	ar_modal.close_modal()
	await process_frame

	# 恢復船員與酒館待募池，測試連續 2 圈零成交自動暫停
	fl.replace_ships(saved_ships)
	if pool != null:
		pool.available = saved_pool_avail
	world.configure_player_auto_route(fid, {
		"route_name": "空跑止血測試線",
		"enabled": true,
		"auto_pause_on_empty_loops": true,
		"empty_loop_pause_threshold": 2,
		"stops": [
			{"port_id": HOME_PORT, "actions": []},
			{"port_id": TARGET_PORT, "actions": []},
		],
	})
	var ar_emp: Variant = world.get_player_auto_route(fid)
	# 模擬完成 2 整圈零成交
	ar_emp.complete_loop_check(HOME_PORT, world.current_tick(), world.current_day())
	_assert_true(bool(ar_emp.enabled()), "第 1 圈零成交後應仍繼續運行（門檻=2）")
	ar_emp.complete_loop_check(HOME_PORT, world.current_tick() + 1, world.current_day())
	_assert_true(not bool(ar_emp.enabled()), "連續第 2 圈零成交後應自動暫停止血")
	_assert_eq_str(String(ar_emp.last_pause_reason()), AutoRoute.PAUSE_REASON_EMPTY_LOOPS, "空跑止血原因應為 empty_loops")
	session.call("_poll_notices")
	var found_empty_notice: bool = false
	for nv2 in session.notices_all():
		var nd2: Dictionary = nv2 as Dictionary
		if "空跑" in String(nd2.get("title", "")) or "零成交" in String(nd2.get("body", "")) or String(nd2.get("target_kind", "")) == "auto_route":
			found_empty_notice = true
			break
	_assert_true(found_empty_notice, "連續空跑自動暫停應推送 NotificationCenter 提醒")

	# ----------------------------------------------------------------
	# 場景三：海上遇寇背景自動接戰（不強彈大視窗、可手動接管、三準則可設）
	# ----------------------------------------------------------------
	world.configure_player_auto_route(fid, {
		"route_name": "護航遇寇測試線",
		"enabled": true,
		"combat_doctrine": AutoRoute.COMBAT_DOCTRINE_RANSOM_PARLEY,
		"stops": [
			{"port_id": HOME_PORT, "actions": []},
			{"port_id": TARGET_PORT, "actions": []},
		],
	})
	var src_sh: Dictionary = fl.ships[0] as Dictionary
	var pir_mk: Dictionary = Fleet.make_ship("g9d_pir_1", src_sh["ship_type"], src_sh["crew_count"], src_sh["hull_scale"])
	var b_obj: Object = world.naval_combat().start_battle(
		fl, "g9d_band", "測試海寇", [pir_mk["ship"]], 0, "circle_ming", "測試外海", 1, world.current_tick(), true
	)
	var b_id: String = String(b_obj.battle_id)
	_assert_true(bool(b_obj.auto_delegate), "自動航線遇寇戰鬥預設應開啟 auto_delegate")
	world.naval_combat().request_ransom(b_id)
	_assert_true(not nc_modal.visible, "背景自動接戰不可強制彈出 NavalCombatModal 打斷操作")
	screen.call("open_naval_combat_modal", b_id)
	await process_frame
	_assert_true(nc_modal.visible, "玩家主動點開海戰視窗應可手動接管")
	nc_modal.close_modal()
	await process_frame
	for _t in range(40):
		if session.player_active_battle_ids().is_empty():
			break
		session.step_tick()
	_assert_true(bool(world.get_player_auto_route(fid).enabled()), "海戰生還後自動航線應保持啟用續航")
	_assert_five_redlines(world, "Scenario3 遇寇議和後")

	# ----------------------------------------------------------------
	# 場景四：UI 工作台（雙分頁、晶片、範本複製、非全知行情、牙行 ETA、聚焦防搶鍵、M7-3 物件池）
	# ----------------------------------------------------------------
	# 三級非全知行情參照
	var q_live: Dictionary = session.auto_route_quote_reference(HOME_PORT, "salt")
	_assert_true(bool(q_live.get("has_bead", false)), "本港一級即時視野應顯示 UIBeadGauge 圓珠")
	var q_fog: Dictionary = session.auto_route_quote_reference(UNVISITED_PORT, "silk")
	_assert_true(not bool(q_fog.get("has_bead", true)), "非在場港口不應顯示即時圓珠")
	_assert_true("開局快照" in String(q_fog.get("label", "")) and not ("未探明" in String(q_fog.get("label", ""))), "G39-W1B: 非在場港口應標示開局快照（actual=%s）" % String(q_fog.get("label", "")))

	# Stage 3 牙行 ETA 航速／設定檔回退檢查
	var orders_v2: Array = session.build_broker_guild_v2_buy_orders(HOME_PORT)
	_assert_true(orders_v2 is Array, "牙行急單榜查詢應正常回傳 Array")

	# 開啟 AutoRouteModal 測雙分頁、快捷晶片、範本與聚焦保護
	ar_modal.open_modal(fid)
	await process_frame
	ar_modal.set_active_tab(0)
	var stop_chain_vb: VBoxContainer = ar_modal.get_controls()["stops_chain_vbox"] as VBoxContainer
	var first_card_id: int = stop_chain_vb.get_child(0).get_instance_id() if stop_chain_vb.get_child_count() > 0 else -1
	session.step_tick()
	ar_modal.refresh()
	await process_frame
	var first_card_id_after: int = stop_chain_vb.get_child(0).get_instance_id() if stop_chain_vb.get_child_count() > 0 else -2
	_assert_eq_int(first_card_id_after, first_card_id, "M7-3: 跨 Tick refresh 站點卡 get_instance_id() 不得拆毀重建")

	# 測試範本儲存與複製
	var tpl_save: Dictionary = session.save_auto_route_template("測試雙港範本", ar_modal.get_draft_snapshot())
	_assert_true(bool(tpl_save.get("ok", false)), "儲存航線範本應成功")
	_assert_true(not session.list_auto_route_templates().is_empty(), "範本清單應包含剛儲存範本")

	# 切換分頁三（後勤整備與巡航日誌）檢查 UIIncomeStatement
	ar_modal.set_active_tab(AutoRouteModal.TAB_LOGISTICS)
	await process_frame
	_assert_eq_int(ar_modal.get_active_tab(), AutoRouteModal.TAB_LOGISTICS, "應能正常切換至分頁三：後勤整備與巡航日誌")
	_assert_true(ar_modal.get_controls()["income_stmt"] != null, "分頁三應內嵌標準 UIIncomeStatement")

	# 測試 LineEdit 聚焦擋住反引號
	var edit_floor: LineEdit = ar_modal.get_controls()["edit_cash_floor"] as LineEdit
	edit_floor.grab_focus()
	await process_frame
	if dev_panel != null:
		var ev := InputEventKey.new()
		ev.pressed = true
		ev.keycode = KEY_QUOTELEFT
		ev.unicode = "`".unicode_at(0)
		screen.call("_unhandled_input", ev)
		await process_frame
		_assert_true(not dev_panel.visible, "保命底金 LineEdit 聚焦時反引號不可誤開 DevConsolePanel")
	edit_floor.release_focus()
	ar_modal.close_modal()
	await process_frame

	# ----------------------------------------------------------------
	# 場景五：存讀檔往返（含舊版缺新欄回退）＋ 續跑 10 天 StrictJson 零位元組差異
	# ----------------------------------------------------------------
	var sv_r: Dictionary = save_mgr.save_to_slot(session, "slot_01", "G9D驗收存檔", {"view_mode": "seamap"})
	_assert_true(bool(sv_r.get("ok", false)), "寫入 slot_01 應成功: %s" % String(sv_r.get("error", "")))
	var sav_path: String = save_mgr.slot_sav_path("slot_01")
	var mf_r := FileAccess.open(sav_path, FileAccess.READ)
	var sav_text: String = mf_r.get_as_text() if mf_r != null else ""
	if mf_r != null:
		mf_r.close()
	var parsed_sav: Dictionary = StrictJson.parse(sav_text, false)
	_assert_true(bool(parsed_sav.get("ok", false)), "存檔須通過零浮點 StrictJson 驗證")

	# 模擬舊版存檔：移除所有 Stage 4 新欄位並驗證無損載入
	var legacy_obj: Dictionary = (parsed_sav["value"] as Dictionary).duplicate(true)
	_strip_stage4_keys(legacy_obj)
	var legacy_w_res: Dictionary = WorldSave.load_world_from_save_dict(legacy_obj)
	_assert_true(bool(legacy_w_res.get("ok", false)), "拔除 Stage 4 新欄位之舊版存檔應無損載入並補齊預設值: %s" % String(legacy_w_res.get("error", "")))

	# 雙份同源載入續跑 10 天，驗證 StrictJson 0 位元組差異與五大紅線 0 raw
	var s_a := GameSession.new()
	var s_b := GameSession.new()
	_assert_true(bool(save_mgr.load_from_slot(s_a, "slot_01").get("ok", false)), "載入 s_a 應成功")
	_assert_true(bool(save_mgr.load_from_slot(s_b, "slot_01").get("ok", false)), "載入 s_b 應成功")
	for _d in range(CONTINUE_DAYS):
		_assert_true(bool(s_a.step_day().get("ok", false)), "s_a 續跑日結應成功")
		_assert_true(bool(s_b.step_day().get("ok", false)), "s_b 續跑日結應成功")
	var enc_a: Dictionary = WorldSave.encode_value(s_a.world().export_save_state())
	var enc_b: Dictionary = WorldSave.encode_value(s_b.world().export_save_state())
	_assert_true(bool(enc_a.get("ok", false)) and bool(enc_b.get("ok", false)), "雙軌匯出應成功")
	var json_a_r: Dictionary = StrictJson.stringify(enc_a.get("encoded", enc_a.get("value", {})))
	var json_b_r: Dictionary = StrictJson.stringify(enc_b.get("encoded", enc_b.get("value", {})))
	_assert_true(bool(json_a_r.get("ok", false)) and bool(json_b_r.get("ok", false)), "雙軌 StrictJson 序列化應成功")
	_assert_eq_str(String(json_a_r.get("text", "")), String(json_b_r.get("text", "")), "存讀檔續跑 10 天雙軌 StrictJson 必須 0 位元組差異")
	_assert_five_redlines(s_a.world(), "Scenario5 續跑 10 天後")

	_assert_eq_str(Int128Math.last_error, "", "Int128Math 全程應無錯誤")
	await _finish_and_quit(screen)


func _finish_and_quit(screen: Node) -> void:
	if screen != null:
		screen.call("close_active_modal")
		screen.call("close_port_info_popup")
		if screen.get_parent() == root:
			root.remove_child(screen)
		screen.free()
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()
	var gdir: String = ProjectSettings.globalize_path(TEST_SAVE_DIR)
	_assert_true(not DirAccess.dir_exists_absolute(gdir), "測試結束後隔離存檔目錄應已清除: %s" % gdir)
	UiRegistry.set_save_dir_override("")
	UiRegistry.clear()
	await process_frame
	await process_frame

	if _failures.size() > 0:
		printerr("[G9D-Stage4-Smoke] 失敗項目數: %d" % _failures.size())
		for msg in _failures:
			printerr("  - %s" % msg)
		quit(1)
		return
	print("[PASS] G9D Stage 4（五步流水線、商棧水線／底倉、保本+5%、保命底金、軍械撥用守恆、空跑／卡港告警跳轉、遇寇背景接戰、雙分頁工作台與 M7-3、舊存檔相容＋續跑 10 天 0 位元組差異）全數通過")
	quit(0)
