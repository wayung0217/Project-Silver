extends SceneTree
## Stage G34C 總收官專項無頭煙霧測試：
## ① 頂欄 BtnReputation 開啟獨立 TradeCirclePermitModal、渲染 5 大商圈進度條與三級迷霧港口清單、右鍵與 Esc 關閉、點擊港名定位回大海圖
## ② YamenTreasuryModal _frame_panel.clip_contents == true 且朝貢表／商首榜皆位於 ScrollContainer 內
## ③ BrokerGuildModal 分頁三標題為「海疆海寇風聞」且無五大商圈重複卡
## ④ CityInfoModal 僅渲染 3 項動態實業（民居／工坊／商棧），無固定 1 座廢格與底部說教橫幅
## ⑤ 掃描全部 12 個改造／微調彈窗之所有可見 Label / Button 文字：0 管道符、0 斜線、0 整數 .0、0 黑名單禁用詞

const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"

const BLACKLIST_SUBSTRINGS: Array[String] = [
	"無法購買", "無現貨", "缺貨", "銀不足", "無餘銀",
	"滿艙", "無持倉", "無庫存", "商棧無存貨", "無停泊船隊", "無法繳納",
	"•", "就緒", "已就緒", "(Esc)", "（Esc）",
	"Lv.", "T1", "T2", "T3",
	"player_fleet_", "player_ship_", "slot_0",
	"CITY_TREASURY", "CITY_LORD",
]

var _fails: PackedStringArray = PackedStringArray()
var _checks: int = 0
var _dot_zero_re: RegEx = null


func _assert(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails.append(msg)
		push_error("[FAIL] " + msg)


func _initialize() -> void:
	UIMotion.instant_mode = true
	_dot_zero_re = RegEx.new()
	_dot_zero_re.compile("\\d+\\.0(?:x|X|\\s*(?:件|格|座|棟|人|門|日|天|艘|次|點|層|處|館))(?![0-9])")
	call_deferred("_run")


func _is_effectively_visible(n: Node, stop_root: Node) -> bool:
	var cur: Node = n
	while cur != null:
		if cur is CanvasItem and not (cur as CanvasItem).visible:
			return false
		if cur == stop_root:
			return true
		cur = cur.get_parent()
	return true


func _inside_scroll_container(n: Node, stop_root: Node) -> bool:
	var cur: Node = n.get_parent() if n != null else null
	while cur != null and cur != stop_root:
		if cur is ScrollContainer:
			return true
		cur = cur.get_parent()
	return false


func _scan_visible_text(modal: Control, modal_label: String) -> int:
	var hits: int = 0
	var nodes: Array[Node] = []
	nodes.append_array(modal.find_children("*", "Label", true, false))
	nodes.append_array(modal.find_children("*", "Button", true, false))
	for nd in nodes:
		if not _is_effectively_visible(nd, modal):
			continue
		var txt: String = ""
		if nd is Label:
			txt = (nd as Label).text
		elif nd is Button:
			txt = (nd as Button).text
		if txt.is_empty():
			continue
		if "|" in txt or "｜" in txt:
			hits += 1
			_fails.append("[%s] 殘留管道符 於 %s: %s" % [modal_label, nd.name, txt])
		if "/" in txt or "／" in txt:
			hits += 1
			_fails.append("[%s] 殘留斜線 於 %s: %s" % [modal_label, nd.name, txt])
		if "×" in txt:
			hits += 1
			_fails.append("[%s] 殘留乘號計數 於 %s: %s" % [modal_label, nd.name, txt])
		if _dot_zero_re.search(txt) != null:
			hits += 1
			_fails.append("[%s] 殘留整數 .0 尾綴 於 %s: %s" % [modal_label, nd.name, txt])
		for bad in BLACKLIST_SUBSTRINGS:
			if bad in txt:
				hits += 1
				_fails.append("[%s] 命中黑名單 '%s' 於 %s: %s" % [modal_label, bad, nd.name, txt])
	return hits


func _run() -> void:
	var session := GameSession.new()
	session.start_new_game(202604, {
		"home_port_id": "hongkong",
		"ship_type_id": "niaochuan",
		"starting_cash": "120000",
		"player_display_name": "海疆總商號",
	})
	UiRegistry.set_session(session)

	var ps: PackedScene = load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert(ps != null, "world_map_screen.tscn loaded")
	if ps == null:
		quit(1)
		return
	var ws: Control = ps.instantiate() as Control
	root.add_child(ws)
	await process_frame
	await process_frame

	var home_pid: String = session.player_home_port_id()
	var fid: String = session.player_initial_fleet_id()

	# ── 1. 頂欄 BtnReputation → TradeCirclePermitModal ──
	var top_bar: Control = ws.get("_top_bar") as Control
	var tc: Dictionary = top_bar.call("get_controls") as Dictionary
	var btn_rep: Button = tc.get("btn_reputation", null) as Button
	_assert(btn_rep != null, "TopHudBar BtnReputation 存在")
	btn_rep.emit_signal("pressed")
	await process_frame
	await process_frame

	var permit: Control = ws.call("get_trade_circle_permit_modal") as Control
	_assert(permit != null and permit.visible, "點擊 BtnReputation 應開啟 TradeCirclePermitModal")
	if permit != null:
		var pc: Dictionary = permit.call("get_controls") as Dictionary
		var p_frame: Control = pc.get("frame_panel", null) as Control
		_assert(p_frame != null and p_frame.clip_contents, "TradeCirclePermitModal _frame_panel.clip_contents == true")
		var cards: Array = pc.get("circle_cards", []) as Array
		_assert(cards.size() == 5, "TradeCirclePermitModal 應渲染 5 大商圈槽位 (actual=%d)" % cards.size())
		var p_scroll: ScrollContainer = pc.get("scroll", null) as ScrollContainer
		_assert(p_scroll != null, "TradeCirclePermitModal 具 ScrollContainer")
		_scan_visible_text(permit, "TradeCirclePermitModal")

		# 測試 Esc 關閉
		var ev_esc := InputEventKey.new()
		ev_esc.pressed = true
		ev_esc.keycode = KEY_ESCAPE
		ws.call("_unhandled_input", ev_esc)
		await process_frame
		_assert(not permit.visible, "Esc 應關閉 TradeCirclePermitModal")

		# 重新開啟並測試右鍵關閉
		btn_rep.emit_signal("pressed")
		await process_frame
		_assert(permit.visible, "重新開啟 TradeCirclePermitModal")
		var rc_ok: bool = bool(ws.call("_handle_global_right_click_exit"))
		await process_frame
		_assert(rc_ok and not permit.visible, "滑鼠右鍵第 2 層應關閉 TradeCirclePermitModal")

		# 重新開啟並測試點擊港名定位回大海圖
		btn_rep.emit_signal("pressed")
		await process_frame
		var found_port_btn: Button = null
		for c_v in cards:
			var cd: Dictionary = c_v as Dictionary
			for b_v in (cd.get("port_btns", []) as Array):
				var pb: Button = b_v as Button
				if pb != null and pb.visible:
					found_port_btn = pb
					break
			if found_port_btn != null:
				break
		if found_port_btn != null:
			found_port_btn.emit_signal("pressed")
			await process_frame
			_assert(not permit.visible, "點擊轄下港名應關閉 TradeCirclePermitModal 並定位回大海圖")
		else:
			_assert(false, "TradeCirclePermitModal 應至少有一顆可見港口跳轉鈕")
			permit.call("close_modal")
			await process_frame

	# ── 2. YamenTreasuryModal 防溢框與 ScrollContainer 檢驗 ──
	ws.call("open_yamen_modal", home_pid, 0)
	await process_frame
	var yamen: Control = ws.call("get_yamen_modal") as Control
	_assert(yamen != null and yamen.visible, "YamenTreasuryModal 開啟")
	if yamen != null:
		var ym_frame: Control = yamen.get("_frame_panel") as Control
		_assert(ym_frame != null and ym_frame.clip_contents, "YamenTreasuryModal _frame_panel.clip_contents == true")
		var trib_rows_box: Node = yamen.get("_tribute_rows_box") as Node
		if trib_rows_box != null:
			_assert(_inside_scroll_container(trib_rows_box, yamen), "朝貢紀錄表應位於 ScrollContainer 內")
		_scan_visible_text(yamen, "YamenTreasuryModal_T0")
		yamen.call("set_active_tab", 1)
		await process_frame
		var contrib_box: Node = yamen.get("_contrib_rows_box") as Node
		if contrib_box != null:
			_assert(_inside_scroll_container(contrib_box, yamen), "商首貢獻排行榜應位於 ScrollContainer 內")
		_scan_visible_text(yamen, "YamenTreasuryModal_T1")
		yamen.call("set_active_tab", 2)
		await process_frame
		_scan_visible_text(yamen, "YamenTreasuryModal_T2")
		yamen.call("close_modal")
		await process_frame

	# ── 3. BrokerGuildModal 瘦身驗證 ──
	ws.call("open_broker_guild_modal", "", 2)
	await process_frame
	var guild: Control = ws.call("get_broker_guild_modal") as Control
	_assert(guild != null and guild.visible, "BrokerGuildModal 分頁三開啟")
	if guild != null:
		var gc: Dictionary = guild.call("get_controls") as Dictionary
		var g_cards: Array = gc.get("circle_cards", []) as Array
		_assert(g_cards.is_empty(), "BrokerGuildModal 應已移除五大商圈重複卡")
		var tab_labels: PackedStringArray = guild.get("TAB_LABELS")
		_assert(tab_labels.size() >= 3 and String(tab_labels[2]) == "海疆海寇風聞", "BrokerGuildModal 分頁三標題應為『海疆海寇風聞』(actual=%s)" % (String(tab_labels[2]) if tab_labels.size() >= 3 else "none"))
		for ti in range(3):
			guild.call("set_active_tab", ti)
			await process_frame
			_scan_visible_text(guild, "BrokerGuildModal_T%d" % ti)
		guild.call("close_modal")
		await process_frame

	# ── 4. CityInfoModal 三項動態實業與去說教橫幅 ──
	ws.call("open_exclusive_modal", "city_info", {"city_id": home_pid})
	await process_frame
	var ci: Control = ws.call("get_city_info_modal") as Control
	_assert(ci != null and ci.visible, "CityInfoModal 開啟")
	if ci != null:
		var gg_lbl: Node = ci.find_child("CityGrowthGuideLabel", true, false)
		_assert(gg_lbl == null or not (gg_lbl is CanvasItem and (gg_lbl as CanvasItem).visible), "CityInfoModal 應無底部說教橫幅")
		var lbl_texts: Array[String] = []
		for nd in ci.find_children("*", "Label", true, false):
			if _is_effectively_visible(nd, ci):
				lbl_texts.append((nd as Label).text)
		var joined: String = "\n".join(lbl_texts)
		_assert("民居院落" in joined and "各類工坊" in joined and "商棧貨倉" in joined, "CityInfoModal 應保留 3 項動態實業")
		_assert(not ("港口市集" in joined) and not ("牙行商會" in joined) and not ("1座" in joined), "CityInfoModal 應已刪除固定 1 座廢格")
		_scan_visible_text(ci, "CityInfoModal")
		ci.call("close_modal")
		await process_frame

	# ── 5. 掃描其餘 8 個彈窗之可見文字黑名單 ──
	var scan_specs: Array = [
		{"name": "PlayerHousingModal", "fn": func() -> Control:
			ws.call("open_exclusive_modal", "city_housing", {"port_id": home_pid})
			return ws.get("_player_housing_modal") as Control},
		{"name": "PlayerWorkshopModal", "fn": func() -> Control:
			ws.call("open_exclusive_modal", "city_workshop", {"port_id": home_pid})
			return ws.get("_player_workshop_modal") as Control},
		{"name": "BattleReportModal", "fn": func() -> Control:
			ws.call("open_battle_report_modal", "")
			return ws.get("_battle_report_modal") as Control},
		{"name": "AutoRouteModal", "fn": func() -> Control:
			ws.call("open_auto_route_modal", fid)
			return ws.get("_auto_route_modal") as Control},
		{"name": "ShipyardModal", "fn": func() -> Control:
			ws.call("open_shipyard_modal", home_pid, fid, 0)
			return ws.get("_shipyard_modal") as Control},
		{"name": "WarehouseModal", "fn": func() -> Control:
			ws.call("open_warehouse_modal", home_pid, fid)
			return ws.get("_warehouse_modal") as Control},
		{"name": "MarketTradeModal", "fn": func() -> Control:
			ws.call("open_exclusive_modal", "market_trade", {"port_id": home_pid, "fleet_id": fid})
			return ws.get("_market_modal") as Control},
		{"name": "TavernModal", "fn": func() -> Control:
			ws.call("open_exclusive_modal", "city_tavern", {"port_id": home_pid, "fleet_id": fid})
			return ws.get("_tavern_modal") as Control},
	]
	for sp_v in scan_specs:
		var sp: Dictionary = sp_v
		var m_name: String = String(sp["name"])
		var m_ctrl: Control = (sp["fn"] as Callable).call() as Control
		await process_frame
		if m_ctrl != null and m_ctrl.visible:
			var h: int = _scan_visible_text(m_ctrl, m_name)
			_assert(h == 0, "%s 可見文字零違規 (hits=%d)" % [m_name, h])
			m_ctrl.call("close_modal")
			await process_frame
		else:
			_assert(false, "%s 無法開啟進行掃描" % m_name)

	ws.queue_free()
	await process_frame

	if _fails.is_empty():
		print("[PASS] g34c_trade_circle_and_full_deai_smoke: %d checks passed" % _checks)
		quit(0)
	else:
		print("[FAIL] g34c_trade_circle_and_full_deai_smoke: %d failure(s) out of %d checks" % [_fails.size(), _checks])
		for f in _fails:
			print("  - " + f)
		quit(1)
