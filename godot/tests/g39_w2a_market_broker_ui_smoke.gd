extends SceneTree
## G39-W2A 回歸測試：交易雙價畫面（產品卡消費定位＋實需過濾外港行情）與牙行公簿去未探明。
## 驗證項目：
##   1. 交易雙價產品卡顯示非空消費定位與銷售指引，且生絲明確標註工坊原料屬性（無居民直耗）；
##   2. 外港行情與推薦賣出港絕不會把 has_real_demand == false 的天花板價港口排成首選；
##   3. 牙行公簿開局可見全 18 港、含需求狀態欄，且兩彈窗所有可見文字零「未探明」「已探明」及零 / ／ | ｜。

const BrokerIntel = preload("res://core/shipping/broker_intel.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const MarketTradeModal = preload("res://ui/world_map/market_trade_modal.gd")
const BrokerGuildModal = preload("res://ui/world_map/broker_guild_modal.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const HOME_PORT: String = "hongkong"
const TEST_SEED: int = 42
const TEST_CASH: String = "200000"
const EXPECTED_PORT_COUNT: int = 18

const FORBIDDEN_CHARS: PackedStringArray = ["/", "／", "|", "｜"]
const FORBIDDEN_TERMS: PackedStringArray = ["未探明", "已探明", "展開未探明港口", "收合未探明港口", "該港市情尚未探明"]

var _started: bool = false
var _failures: PackedStringArray = []


func _fail(msg: String) -> void:
	_failures.append(msg)
	printerr("[G39-W2A-FAIL] %s" % msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual=%d expected=%d)" % [msg, actual, expected])


func _scan_clean_ui_tree(node: Node, ctx: String) -> void:
	if node == null:
		return
	var txt: String = ""
	if node is Label:
		txt = (node as Label).text
	elif node is Button:
		txt = (node as Button).text
	if not txt.is_empty():
		for ch in FORBIDDEN_CHARS:
			if ch in txt:
				_fail("%s.%s 含禁用字元 '%s': '%s'" % [ctx, node.name, ch, txt])
		for term in FORBIDDEN_TERMS:
			if term in txt:
				_fail("%s.%s 含已退役字樣 '%s': '%s'" % [ctx, node.name, term, txt])
	for child in node.get_children():
		_scan_clean_ui_tree(child, ctx)


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run_all()
	return false


func _run_all() -> void:
	var session := GameSession.new()
	var init_res: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": HOME_PORT,
		"ship_type_id": "shachuan",
		"starting_cash": TEST_CASH,
		"player_display_name": "銀海驗收號",
	})
	_assert_true(bool(init_res.get("ok", false)), "start_new_game 應成功: %s" % String(init_res.get("error", "")))
	session.set_sim_speed(0)
	UiRegistry.set_session(session)

	var scn: PackedScene = load(WORLD_MAP_SCN_PATH) as PackedScene
	var screen: Control = scn.instantiate() as Control
	root.add_child(screen)
	await process_frame
	await process_frame

	var mkt_modal: MarketTradeModal = screen.call("get_market_modal") as MarketTradeModal
	var bg_modal: BrokerGuildModal = screen.call("get_broker_guild_modal") as BrokerGuildModal
	_assert_true(mkt_modal != null, "MarketTradeModal 應存在")
	_assert_true(bg_modal != null, "BrokerGuildModal 應存在")

	var pf_id: String = "player_fleet_1"

	# ── 1. 交易雙價產品卡：民生品與純工坊原料定位 ──
	screen.call("open_market_trade_modal", HOME_PORT, pf_id, GameSession.CHANNEL_MARKET_SHIP)
	await process_frame
	mkt_modal.select_good("rice")
	await process_frame

	var ctrls: Dictionary = mkt_modal.get_controls()
	var role_slots: Dictionary = ctrls.get("role_badge_slots", {}) as Dictionary
	var class_slots: Dictionary = ctrls.get("class_badge_slots", {}) as Dictionary
	var ws_note_lbl: Label = ctrls.get("workshop_only_note_label", null) as Label
	_assert_true(role_slots.size() == 4 and class_slots.size() == 4, "產品卡應預建 4 用途圖標槽與 4 階層圖標槽")
	if role_slots.has("necessity"):
		_assert_true(((role_slots["necessity"] as Dictionary)["box"] as Control).visible, "大米應點亮必需品圖標")
	var rice_any_cls: bool = false
	for ck_r in class_slots.keys():
		if ((class_slots[ck_r] as Dictionary)["icon"] as Control).visible:
			rice_any_cls = true
	_assert_true(rice_any_cls, "大米應顯示消費階層帽款圖標")
	if ws_note_lbl != null:
		_assert_true(not ws_note_lbl.visible, "大米有居民直耗時不應顯示純工坊註記")
	_scan_clean_ui_tree(mkt_modal, "MarketTradeModal.rice")

	# ── 2. 注入無需求天花板價（釜山 raw_silk = 0），驗證推薦不推釜山 ──
	var bi: BrokerIntel = session.built_payload().get("broker_intel", null) as BrokerIntel
	if bi != null:
		var p_owner_snaps: Dictionary = bi.owner_ledger_snapshot(session.player_account_ref())
		var busan_base: TraderIntel.CityMarketIntel = p_owner_snaps.get("busan", null) as TraderIntel.CityMarketIntel
		if busan_base != null:
			var fake_stocks: Dictionary = busan_base.stocks_by_good.duplicate()
			fake_stocks["raw_silk"] = 0
			var fake_snap: TraderIntel.CityMarketIntel = TraderIntel.CityMarketIntel.from_derived(busan_base, fake_stocks, busan_base.buy_orders_by_good, false, true, true)
			fake_snap.observed_tick = 24
			p_owner_snaps["busan"] = fake_snap
			var p_led: Dictionary = bi.port_ledger_snapshot(HOME_PORT)
			p_led["busan"] = fake_snap

	mkt_modal.select_good("raw_silk")
	await process_frame
	if role_slots.has("raw_material"):
		_assert_true(((role_slots["raw_material"] as Dictionary)["box"] as Control).visible, "生絲應點亮工坊原料圖標")
	if role_slots.has("necessity"):
		_assert_true(not ((role_slots["necessity"] as Dictionary)["box"] as Control).visible, "生絲不應點亮必需品圖標")
	for ck_s in class_slots.keys():
		_assert_true(not ((class_slots[ck_s] as Dictionary)["icon"] as Control).visible, "純工坊原料生絲不應顯示階層帽款圖標 (%s)" % String(ck_s))
	if ws_note_lbl != null:
		_assert_true(ws_note_lbl.visible and "用" in ws_note_lbl.text, "生絲應顯示耗用工坊簡註（actual='%s'）" % ws_note_lbl.text)

	var sell_box: VBoxContainer = ctrls.get("broker_sell_box", null) as VBoxContainer
	var found_busan_rec: bool = false
	var visible_sell_cards: int = 0
	var saw_demand_text: bool = false
	if sell_box != null:
		for ch in sell_box.get_children():
			if ch is PanelContainer and (ch as PanelContainer).visible:
				visible_sell_cards += 1
				var stack: Array[Node] = [ch]
				while not stack.is_empty():
					var cur: Node = stack.pop_back()
					if cur is Label:
						var ltxt: String = (cur as Label).text
						if "釜山" in ltxt:
							found_busan_rec = true
						if ("需求" in ltxt) or ("日耗" in ltxt):
							saw_demand_text = true
					for c2 in cur.get_children():
						stack.append(c2)
	_assert_true(visible_sell_cards > 0, "生絲應顯示有本地需求之推薦賣出港")
	_assert_true(not found_busan_rec, "無絲綢工坊需求的天花板價釜山絕不可出現在推薦賣出港卡片中")
	_assert_true(saw_demand_text, "外港推薦卡片應顯示需求狀態文字")
	_scan_clean_ui_tree(mkt_modal, "MarketTradeModal.raw_silk")
	mkt_modal.close_modal()
	await process_frame

	# ── 3. 牙行公簿：開局直出全 18 港、零未探明／已探明、零禁用斜線／管道符 ──
	screen.call("open_broker_guild_modal", "raw_silk", BrokerGuildModal.TAB_DETAILS)
	await process_frame
	bg_modal.set_details_subview(0)
	await process_frame

	var bg_data: Dictionary = bg_modal.get_last_data()
	var price_rows: Array = bg_data.get("price_rows", []) as Array
	_assert_eq_int(price_rows.size(), EXPECTED_PORT_COUNT, "牙行公簿單貨比價開局應可見全 18 港")
	var known_cnt: int = 0
	for pr_v in price_rows:
		if bool((pr_v as Dictionary).get("known", false)):
			known_cnt += 1
	_assert_eq_int(known_cnt, EXPECTED_PORT_COUNT, "牙行公簿開局 18 港應全數具基準快照（known=true）")
	_scan_clean_ui_tree(bg_modal, "BrokerGuildModal.by_good")

	bg_modal.set_details_subview(1)
	bg_modal.set_selected_port("nagasaki")
	await process_frame
	_scan_clean_ui_tree(bg_modal, "BrokerGuildModal.by_port")

	bg_modal.set_active_tab(BrokerGuildModal.TAB_CIRCLES)
	await process_frame
	_scan_clean_ui_tree(bg_modal, "BrokerGuildModal.chokepoints")

	bg_modal.close_modal()
	await process_frame

	if not _failures.is_empty():
		printerr("[G39-W2A] FAILED with %d error(s)" % _failures.size())
		quit(1)
		return
	print("[G39-W2A] PASS — all MarketTrade & BrokerGuild UI assertions green")
	quit(0)
