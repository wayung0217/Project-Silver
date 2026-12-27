extends SceneTree

## G32B 綜合煙霧測試：
## - 方案 B 大海圖活畫（五級比例、器物城名牌、動態有效港稅、迷霧港燈、instant_mode 定格）
## - 方案 B 城景內觀活畫（30 鍵建築疊層、車隊／富商／舢舨／飛鳥／雲影／四季粒子、同行洽購引導）
## - 開局雙分頁（擇港立業／籌備商號、互動海圖立針、宿敵鏡像宣告與三維度自訂面板）
## - 帳房兩榜去 AI 感（港誌 8 欄與迷霧防護、商號榜 9 欄與工坊／民居圖示對調正名、總身家 Tooltip 穿透）
## - 貨棧掌櫃去 AI 感（未勾選列收合、UISealBadge 朱印、max_stock_cap、遠港派船引導）
## - 大掌櫃雙層青銅圓章、頂欄頭標、海戰戰報大印、懸停卡 2x3 與一鍵直航、自動航線未存確認與雜貨卸棧

const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")

const MAIN_MENU_SCN: String = "res://ui/main_menu/main_menu.tscn"
const WORLD_MAP_SCN: String = "res://ui/world_map/world_map_screen.tscn"

var _checks: int = 0
var _fails: int = 0


func _assert(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails += 1
		push_error("[G32B FAIL] %s" % msg)


func _initialize() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


func _run() -> void:
	# 1. 開局雙分頁與互動海圖擇港
	var mm_ps: PackedScene = load(MAIN_MENU_SCN) as PackedScene
	_assert(mm_ps != null, "main_menu.tscn loaded")
	if mm_ps != null:
		var mm: Control = mm_ps.instantiate() as Control
		root.add_child(mm)
		await process_frame
		mm.call("open_setup_modal")
		await process_frame
		var sm: Control = mm.call("get_setup_modal") as Control
		_assert(sm != null, "NewGameSetupModal should exist")
		if sm != null:
			var tb: Control = sm.call("get_tab_bar") as Control
			_assert(tb != null, "UITabBar should exist on NewGameSetupModal")
			sm.call("select_tab", 0)
			_assert(int(sm.call("get_active_tab")) == 0, "Tab 0 active")
			var map_c: Control = sm.call("get_port_map_canvas") as Control
			_assert(map_c != null, "Embedded port selection map canvas should exist")
			sm.call("select_port", "hongkong")
			_assert(String(map_c.call("get_selected_home_port")) == "hongkong", "Map pin synced to hongkong")
			sm.call("select_tab", 1)
			_assert(int(sm.call("get_active_tab")) == 1, "Tab 1 active")
			var mirror_txt: String = String(sm.call("get_mirror_note_text"))
			_assert("完全相同" in mirror_txt, "Mirror note text present")
			_assert(not bool(sm.call("is_custom_dimensions_expanded")), "Custom 3D box collapsed by default")
			sm.call("select_rival_difficulty", "custom")
			_assert(bool(sm.call("is_custom_dimensions_expanded")), "Custom 3D box auto-expanded for custom preset")
			var sum_txt: String = String(sm.call("get_summary_text"))
			_assert("|" not in sum_txt and "｜" not in sum_txt and "←" not in sum_txt and "→" not in sum_txt, "Summary bar free of banned delimiters")
			_assert("一、" not in sum_txt and "二、" not in sum_txt, "Summary bar free of Chinese numeral prefixes")
		root.remove_child(mm)
		mm.queue_free()
		await process_frame

	# 2. 進入主畫面驗證海圖、城景、帳房、貨棧、大掌櫃、頂欄、戰報、懸停卡、自動航線
	var ws_ps: PackedScene = load(WORLD_MAP_SCN) as PackedScene
	_assert(ws_ps != null, "world_map_screen.tscn loaded")
	if ws_ps == null:
		quit(1)
		return
	var ws: Control = ws_ps.instantiate() as Control
	root.add_child(ws)
	await process_frame
	await process_frame
	var sess: RefCounted = ws.call("get_session") as RefCounted
	if sess != null:
		sess.call("set_sim_speed", 0)

	# 2a. 大海圖方案 B
	var map_canvas: Node2D = ws.call("get_map_canvas") as Node2D
	_assert(map_canvas != null, "SeaMapCanvas exists")
	if map_canvas != null:
		_assert(absf(float(map_canvas.call("get_port_marker_px")) - 126.0) < 0.01, "port_marker_px == 126")
		var amb: Control = map_canvas.call("get_ambient_layer") as Control
		_assert(amb != null and amb.is_in_group("ui_decorative") and amb.mouse_filter == Control.MOUSE_FILTER_IGNORE, "SeaMapAmbientLayer decorative & mouse ignore")
		_assert(not bool(map_canvas.call("is_port_beacon_eligible", "aceh")), "Unexplored fog port aceh must NOT display harbor beacon")
		var ht_hk: Dictionary = map_canvas.call("get_port_hover_tags", "hongkong") as Dictionary
		_assert(String(ht_hk.get("tax_text", "")) == "稅 1.6%", "Hongkong wing displays effective tax 稅 1.6%")

	# 2b. 頂欄圖示
	var hud: Control = ws.call("get_top_bar") as Control
	_assert(hud != null, "TopHudBar exists")
	if hud != null:
		var cal_tex: Node = hud.find_child("*Calendar*", true, false)
		_assert(cal_tex != null, "TopHudBar has calendar icon")

	# 2c. 大掌櫃雙層青銅圓章
	var feed: Control = ws.call("get_notice_feed") as Control
	_assert(feed != null, "NotificationFeed exists")
	if feed != null:
		var bubble: Button = feed.find_child("BtnStewardBubble", true, false) as Button
		_assert(bubble != null, "BtnStewardBubble exists")
		if bubble != null:
			_assert(bubble.find_child("StewardAvatarIcon", true, false) != null, "StewardAvatarIcon layer exists")
			_assert(bubble.find_child("StewardMedallionFrame", true, false) != null, "StewardMedallionFrame layer exists")
		var unread_badge: Control = feed.find_child("StewardUnreadBadge", true, false) as Control
		_assert(unread_badge != null and not (unread_badge is PanelContainer), "StewardUnreadBadge is circular Control (no square PanelContainer)")

	# 2d. 帳房兩榜瘦身、圖示正名與迷霧防護
	_assert(AccountingModal.GAZETTE_COLUMNS.size() == 11, "Gazette columns == 11 (got %d)" % AccountingModal.GAZETTE_COLUMNS.size())
	_assert(AccountingModal.MERCHANT_COLUMNS.size() == 9, "Merchant columns == 9 (got %d)" % AccountingModal.MERCHANT_COLUMNS.size())
	ws.call("open_exclusive_modal", "accounting", {"tab_idx": 3})
	await process_frame
	var acct: Control = ws.call("get_accounting_modal") as Control
	if acct != null:
		var aceh_row: Node = acct.find_child("GazetteRow_aceh", true, false)
		if aceh_row != null:
			var row_txt: String = ""
			for lbl in aceh_row.find_children("*", "Label", true, false):
				var l: Label = lbl as Label
				row_txt += l.text + " "
				_assert("平民" not in l.tooltip_text and "富人" not in l.tooltip_text, "Unexplored fog port aceh tooltip must not leak tier pop")
			_assert("未探明" in row_txt, "Unexplored fog port aceh shows 未探明")
		var hk_row: Node = acct.find_child("GazetteRow_hongkong", true, false)
		if hk_row != null:
			var found_tier_tip: bool = false
			for lbl in hk_row.find_children("*", "Label", true, false):
				var l: Label = lbl as Label
				if "平民" in l.tooltip_text and "富人" in l.tooltip_text:
					found_tier_tip = true
			_assert(found_tier_tip, "Known port hongkong 總人口 tooltip shows 4 pop tiers")
		_assert(acct.find_child("PlaqueLedgerIcon", true, false) != null, "Accounting modal header has PlaqueLedgerIcon")
	ws.call("close_active_modal")
	await process_frame

	# 2e. 貨棧掌櫃去 AI 感（遠港引導；world_map_screen 維持 [A7] 迷霧擋門，於視窗內直開 aceh 檢驗引導卡）
	var wh: Control = ws.call("get_warehouse_modal") as Control
	if wh != null:
		wh.call("open_modal", "aceh", "", 0)
		await process_frame
		var wh_ctrls: Dictionary = wh.call("get_controls") as Dictionary
		var rg: Control = wh_ctrls.get("remote_guide_box", null) as Control
		_assert(rg != null and rg.visible, "Remote port aceh shows dispatch guide box (city=%s visible=%s)" % [String(wh.get("_city_id")), str(rg.visible if rg != null else false)])
		_assert(wh.has_signal("dispatch_fleet_to_port_requested"), "WarehouseModal exposes dispatch_fleet_to_port_requested")
		wh.call("close_modal")
		await process_frame

	# 2f. 城景活畫與洽購訊號
	ws.call("enter_city_view", "hongkong")
	await process_frame
	var ci: Control = ws.call("get_city_interior") as Control
	_assert(ci != null, "CityInteriorView exists")
	if ci != null:
		_assert(ci.has_signal("open_broker_acquisition_requested"), "CityInteriorView exposes open_broker_acquisition_requested")
		var stats: Dictionary = ci.call("get_life_stats") as Dictionary
		_assert(int(stats.get("overlay_def_count", 0)) >= 30, "building_overlays >= 30 definitions")
	ws.call("return_to_seamap")
	await process_frame

	# 2g. 初航引導與危船關閉鈕無純文字 ✕
	var guide_close: Button = ws.find_child("BtnCloseFirstVoyageGuide", true, false) as Button
	if guide_close != null:
		_assert("✕" not in guide_close.text and guide_close.icon != null, "BtnCloseFirstVoyageGuide uses bronze icon instead of text ✕")
	var danger_close: Button = ws.find_child("BtnCloseDangerPlaque", true, false) as Button
	if danger_close != null:
		_assert("✕" not in danger_close.text and danger_close.icon != null, "BtnCloseDangerPlaque uses bronze icon instead of text ✕")

	# 2h. 自動航線非排程雜貨卸棧門面
	_assert(sess != null and sess.has_method("execute_unload_non_route_cargo_to_warehouse"), "GameSession exposes execute_unload_non_route_cargo_to_warehouse")
	var ar_modal: Control = ws.call("get_auto_route_modal") as Control
	_assert(ar_modal != null and ar_modal.has_signal("unload_non_route_cargo_requested"), "AutoRouteModal exposes unload_non_route_cargo_requested")
	if sess != null:
		var un_res: Dictionary = sess.call("execute_unload_non_route_cargo_to_warehouse", "", "hongkong") as Dictionary
		_assert(bool(un_res.get("ok", false)), "Empty non-route cargo unload succeeds gracefully")

	# 2i. 懸停卡精簡文案
	ws.call("open_port_info_popup", "naha")
	await process_frame
	var popup: Control = ws.call("get_port_info_popup") as Control
	_assert(popup != null, "PortInfoPopup exists")
	if popup != null:
		var btn_dep: Button = popup.find_child("BtnDepartToPort", true, false) as Button
		_assert(btn_dep != null and btn_dep.text == "派船前往", "PortInfoPopup depart button concise 派船前往")

	root.remove_child(ws)
	ws.queue_free()
	await process_frame

	if _fails > 0:
		printerr("[FAIL] G32B smoke test failed: %d/%d checks failed" % [_fails, _checks])
		quit(1)
	else:
		print("[PASS] G32B living world, two-tab setup & de-AI UI smoke test passed (%d checks, 0 failures)" % _checks)
		quit(0)
