extends SceneTree
## G31B 掌櫃通報泡泡與消音總匣、自動航線防壓艙與連空黃燈、全資產總身家勾稽、港稅統一與種子框無頭煙霧測試。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const WorldMapScreen = preload("res://ui/world_map/world_map_screen.gd")
const NotificationFeed = preload("res://ui/world_map/notification_feed.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")
const TopHudBar = preload("res://ui/world_map/top_hud_bar.gd")
const NewGameSetupModal = preload("res://ui/main_menu/new_game_setup_modal.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"

var _fails: Array = []
var _checks: int = 0


func _init() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


func _assert_true(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails.append(msg)
		print("[FAIL] " + msg)


func _assert_eq_int(got: int, want: int, msg: String) -> void:
	_assert_true(got == want, "%s (got=%d, want=%d)" % [msg, got, want])


func _assert_eq_bool(got: bool, want: bool, msg: String) -> void:
	_assert_true(got == want, "%s (got=%s, want=%s)" % [msg, str(got), str(want)])


func _assert_eq_str(got: String, want: String, msg: String) -> void:
	_assert_true(got == want, "%s (got='%s', want='%s')" % [msg, got, want])


func _run() -> void:
	var sess: GameSession = GameSession.new()
	var start_res: Dictionary = sess.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "50000",
		"player_display_name": "大明海商",
	})
	_assert_true(bool(start_res.get("ok", false)), "開局應成功: %s" % String(start_res.get("error", "")))
	sess.set_sim_speed(0)
	UiRegistry.set_session(sess)
	var w: Object = sess.world()
	_assert_true(w != null, "world 不可為 null")

	var assets: AssetProvider = AssetProvider.new()
	var tb: ThemeBuilder = ThemeBuilder.new(assets)
	var holder: Control = Control.new()
	holder.size = Vector2(1920, 1080)
	root.add_child(holder)

	# 1. 掌櫃泡泡單氣泡、六分類篩選、分類消音與存讀檔保留
	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	var ws: WorldMapScreen = map_ps.instantiate() as WorldMapScreen
	root.add_child(ws)
	await process_frame
	await process_frame
	var feed: NotificationFeed = ws.find_child("NotificationFeed", true, false) as NotificationFeed
	_assert_true(feed != null, "WorldMapScreen 應掛載 NotificationFeed")
	_assert_eq_bool(sess.default_auto_pause_on_empty_loops(), false, "新自動航線預設 auto_pause_on_empty_loops 應為 false")

	sess._push_notice("monthly_report", "測試月結", "月結內容", "accounting", "overview")
	sess._push_notice("procurement", "測試急單", "急單內容", "port", "hongkong")
	sess._push_notice("auto_route_empty_warn", "測試連空", "連空內容", "auto_route", "")
	feed.refresh(true)
	_assert_eq_int(feed.banner_count(), 1, "單一氣泡不堆疊，banner_count 恆 <= 1")

	feed.open_drawer()
	_assert_true(feed.is_drawer_open(), "掌櫃通報總匣應可展開")
	feed.set_filter_category("monthly")
	_assert_eq_str(feed.active_filter_category(), "monthly", "總匣篩選應切換為 monthly")
	feed.set_filter_category("all")

	# 分類消音測試
	sess.notices_mark_all_read()
	sess.set_notice_category_muted("route", true)
	_assert_eq_bool(sess.is_notice_category_muted("route"), true, "route 分類應已消音")
	sess._push_notice("auto_route_empty_warn", "消音航線通知", "不應彈氣泡", "auto_route", "test_fleet")
	feed.refresh(true)
	_assert_eq_int(feed.banner_count(), 0, "消音分類通知不得彈出氣泡")
	var found_muted_in_drawer: bool = false
	for nt_v in sess.list_notices():
		if String((nt_v as Dictionary).get("title", "")) == "消音航線通知":
			found_muted_in_drawer = true
	_assert_true(found_muted_in_drawer, "消音通知仍須保留於總匣歷史中")

	# 存讀檔保留消音與 guide_dismissed
	sess.set_guide_dismissed(true)
	var save_res: Dictionary = sess.export_session_save_dict("g31b_test", {})
	_assert_true(bool(save_res.get("ok", false)), "存檔應成功")
	var sess2: GameSession = GameSession.new()
	var load_res: Dictionary = sess2.load_session_from_save_dict(save_res["save_dict"] as Dictionary)
	_assert_true(bool(load_res.get("ok", false)), "讀檔應成功: %s" % String(load_res.get("error", "")))
	_assert_eq_bool(sess2.is_notice_category_muted("route"), true, "讀檔後 route 消音狀態應保留")
	_assert_eq_bool(sess2.get_guide_dismissed(), true, "讀檔後 guide_dismissed 應保留")

	# 2. 同港多筆官府急單合併為 1 則、第 30 日月結財報、工坊連續 3 日缺料預警與 15 日冷卻去重
	sess._poll_notices()
	var before_proc: int = sess.list_notices().size()
	var hk_sim = w.get_city("hongkong")
	var bo_book: BuyOrders = hk_sim.buy_order_book()
	var q_raw: int = 5000
	var hk_city_acct: Array = ["city", "hongkong"]
	var r1: Dictionary = bo_book.create_order(hk_city_acct, BuyOrders.PURPOSE_OFFICIAL_PROCUREMENT, "official_g31b_1", "tea", q_raw, "120", 1, 0, null, "g31b_o1")
	var r2: Dictionary = bo_book.create_order(hk_city_acct, BuyOrders.PURPOSE_OFFICIAL_PROCUREMENT, "official_g31b_2", "silk_fabric", q_raw, "240", 1, 0, null, "g31b_o2")
	var r3: Dictionary = bo_book.create_order(hk_city_acct, BuyOrders.PURPOSE_OFFICIAL_PROCUREMENT, "official_g31b_3", "porcelain", q_raw, "360", 1, 0, null, "g31b_o3")
	_assert_true(not r1.is_empty() and not r2.is_empty() and not r3.is_empty(), "建立三筆官府急單應成功")
	sess._poll_notices()
	var after_proc_list: Array = sess.list_notices()
	_assert_eq_int(after_proc_list.size() - before_proc, 1, "同港同刻 3 筆官府急單應合併為 1 則通知")
	var merged_body: String = String((after_proc_list[after_proc_list.size() - 1] as Dictionary).get("body", ""))
	_assert_true("3 項官府急單" in merged_body and "商引 2 倍" in merged_body, "合併急單文案應含項數與商引 2 倍: " + merged_body)

	# 工坊連續 3 日缺料預警 + 15 日冷卻去重
	var fake_starve_settlement: Dictionary = {
		"city_reports": {
			"hongkong": {
				"workshop_records": [
					{
						"workshop_id": "g31b_ws_test",
						"output_good_id": "cloth",
						"output_quantity": 0,
						"locked_workers": 10,
						"is_mothballed": false,
						"owner_account": sess.player_account_ref(),
					}
				]
			}
		}
	}
	var count_before_starve: int = _count_notice_kind(sess, "workshop_starve")
	sess._poll_daily_steward_notices(1, fake_starve_settlement)
	sess._poll_daily_steward_notices(2, fake_starve_settlement)
	_assert_eq_int(_count_notice_kind(sess, "workshop_starve"), count_before_starve, "連續 2 日斷料不應提前預警")
	sess._poll_daily_steward_notices(3, fake_starve_settlement)
	_assert_eq_int(_count_notice_kind(sess, "workshop_starve"), count_before_starve + 1, "連續 3 日斷料應觸發預警")
	sess._poll_daily_steward_notices(10, fake_starve_settlement)
	_assert_eq_int(_count_notice_kind(sess, "workshop_starve"), count_before_starve + 1, "15 日冷卻期內不應重複預警")
	sess._poll_daily_steward_notices(18, fake_starve_settlement)
	_assert_eq_int(_count_notice_kind(sess, "workshop_starve"), count_before_starve + 2, "超過 15 日冷卻後應可再次預警")

	# 第 30 日月結財報生成
	var count_before_monthly: int = _count_notice_kind(sess, "monthly_report")
	sess._poll_daily_steward_notices(30, null)
	_assert_eq_int(_count_notice_kind(sess, "monthly_report"), count_before_monthly + 1, "第 30 日應生成 1 則月結財報")
	sess._poll_daily_steward_notices(30, null)
	_assert_eq_int(_count_notice_kind(sess, "monthly_report"), count_before_monthly + 1, "同日不得重複生成月結財報")

	# 3. 天下榜全資產 wealth_raw == liquid + cip + fixed 與中文表頭
	var ranking: Dictionary = sess.build_merchant_ranking_data(GameSession.MERCHANT_PERIOD_ALL, GameSession.MERCHANT_SORT_WEALTH)
	var rrows: Array = ranking.get("rows", []) as Array
	_assert_true(rrows.size() >= 1, "天下商號榜至少須含玩家本號")
	var player_row: Dictionary = {}
	for rr_v in rrows:
		var rr: Dictionary = rr_v as Dictionary
		var w_tot: int = int(rr.get("wealth_raw", -1))
		var w_l: int = int(rr.get("wealth_liquid_raw", 0))
		var w_c: int = int(rr.get("wealth_cip_raw", 0))
		var w_f: int = int(rr.get("wealth_fixed_raw", 0))
		_assert_eq_int(w_tot, w_l + w_c + w_f, "%s wealth_raw 應等於 liquid+cip+fixed" % String(rr.get("owner_id", "")))
		if bool(rr.get("is_player", false)):
			player_row = rr
	_assert_true(int(player_row.get("wealth_fixed_raw", 0)) > 0, "玩家開局有在役福船，wealth_fixed_raw 應 > 0")

	var acct_modal: AccountingModal = AccountingModal.new()
	holder.add_child(acct_modal)
	acct_modal.setup(sess, assets, tb)
	acct_modal.open_modal(AccountingModal.TAB_MERCHANTS)
	await process_frame
	for col_spec in AccountingModal.MERCHANT_COLUMNS:
		var title_s: String = String((col_spec as Array)[0])
		_assert_true(not title_s.is_empty(), "天下商號榜欄位表頭不得為空")
	acct_modal.queue_free()

	# 4. 頂欄商圈商引與四處港稅一致
	var st_sum: Dictionary = sess.get_focused_polity_standing_summary("hongkong")
	var disp_st: String = String(st_sum.get("display_text", ""))
	_assert_true("商引：" in disp_st, "頂欄商引摘要應含「商引：」: " + disp_st)
	_assert_true("五大通商圈商引" in String(st_sum.get("tooltip_text", "")), "商引 Tooltip 應列出五大通商圈")
	var top_bar: TopHudBar = ws.find_child("TopHudBar", true, false) as TopHudBar
	if top_bar != null:
		top_bar.refresh(sess)
		var rep_lbl: Label = top_bar.find_child("ReputationLabel", true, false) as Label
		_assert_true(rep_lbl != null and ("商引：" in rep_lbl.text), "TopHudBar 應顯示商圈商引文字")

	var tax_sum: Dictionary = sess.format_port_tax_summary("hongkong")
	_assert_true("實質 " in String(tax_sum.get("short_text", "")), "format_port_tax_summary short_text 應含「實質 」")
	_assert_true("基礎港稅" in String(tax_sum.get("tooltip_text", "")), "format_port_tax_summary tooltip 應含「基礎港稅」")

	# 5. 新自動航線預設不停航、壓艙警示與一鍵補齊
	var pf = sess.all_player_fleets()[0]
	var cfg_def_r: Dictionary = w.configure_player_auto_route(pf.fleet_id, {
		"route_name": "G31B 預設不停航測試",
		"enabled": true,
		"stops": [
			{
				"port_id": "hongkong",
				"actions": [
					{
						"action_type": "buy_from_market",
						"good_id": "tea",
						"mode": "AUTO",
					}
				],
			},
			{"port_id": "yuegang", "actions": []},
		],
	})
	_assert_true(bool(cfg_def_r.get("ok", false)), "設定測試自動航線應成功: %s" % String(cfg_def_r.get("error", "")))
	var ar_insp: Dictionary = w.inspect_player_auto_route(pf.fleet_id)
	var ar_dict: Dictionary = ar_insp.get("auto_route", {}) as Dictionary if (ar_insp.get("auto_route", null) is Dictionary) else {}
	_assert_eq_bool(bool(ar_dict.get("auto_pause_on_empty_loops", true)), false, "未指定時 world.gd 預設 auto_pause_on_empty_loops 應為 false")

	var ar_modal: AutoRouteModal = AutoRouteModal.new()
	holder.add_child(ar_modal)
	ar_modal.setup(sess, assets, tb)
	ar_modal.open_modal(pf.fleet_id)
	ar_modal.call("set_active_tab", 1)
	ar_modal.call("_on_stop_selected_on_map", 1)
	await process_frame
	var ar_ctrls: Dictionary = ar_modal.get_controls()
	var warn_bar: Control = ar_ctrls.get("ballast_warn_bar", null) as Control
	var fill_btn: Button = ar_ctrls.get("btn_fill_unsold_sell", null) as Button
	_assert_true(warn_bar != null and warn_bar.visible, "有買入無賣出站時應顯示壓艙黃色警示列")
	_assert_true(fill_btn != null and not fill_btn.disabled, "一鍵補齊按鈕應可用")
	if fill_btn != null:
		fill_btn.emit_signal("pressed")
	await process_frame
	_assert_true(warn_bar != null and not warn_bar.visible, "一鍵補齊賣出後壓艙警示列應消失")
	ar_modal.queue_free()

	# 6. 右側 FleetSidebar 損益預設收合 + M7-3 節點順序
	var sb: FleetSidebar = ws.call("get_fleet_sidebar") as FleetSidebar
	_assert_true(sb != null, "FleetSidebar 不可為 null")
	var sb_ctrls: Dictionary = sb.get_controls()
	var fin_btn: Button = sb_ctrls.get("btn_toggle_fin_details", null) as Button
	_assert_true(fin_btn != null, "FleetSidebar 應含 BtnToggleFinDetails 切換鈕")
	_assert_true("展開" in fin_btn.text, "損益明細預設應收合（顯示展開明細）: " + fin_btn.text)

	# 7. 開局種子框寬度 >= 196 與左對齊（防首字裁切）
	var setup_modal: NewGameSetupModal = NewGameSetupModal.new()
	holder.add_child(setup_modal)
	setup_modal.setup(assets, tb, {})
	await process_frame
	var seed_edit: LineEdit = setup_modal.find_child("InputWorldSeed", true, false) as LineEdit
	_assert_true(seed_edit != null, "NewGameSetupModal 應含 InputWorldSeed")
	if seed_edit != null:
		seed_edit.text = "20261229"
		_assert_true(seed_edit.custom_minimum_size.x >= 196.0, "InputWorldSeed 寬度應 >= 196px (got=%.1f)" % seed_edit.custom_minimum_size.x)
		_assert_eq_int(int(seed_edit.alignment), int(HORIZONTAL_ALIGNMENT_LEFT), "InputWorldSeed 應為左對齊")
	setup_modal.queue_free()

	# 8. 五大守恆收尾確認
	var vi: Dictionary = WorldSave.verify_world_integrity(w)
	_assert_true(bool(vi.get("ok", false)), "五大守恆驗證 ok (err=%s)" % String(vi.get("error", "")))

	ws.queue_free()
	holder.queue_free()
	await process_frame

	if _fails.is_empty():
		print("[PASS] g31b_steward_comms_networth_and_ux_smoke: %d/%d checks passed" % [_checks, _checks])
		quit(0)
	else:
		print("[FAIL] g31b_steward_comms_networth_and_ux_smoke: %d failed / %d total" % [_fails.size(), _checks])
		quit(1)


func _count_notice_kind(sess: GameSession, kind_s: String) -> int:
	var n: int = 0
	for nt_v in sess.list_notices():
		if String((nt_v as Dictionary).get("kind", "")) == kind_s:
			n += 1
	return n
