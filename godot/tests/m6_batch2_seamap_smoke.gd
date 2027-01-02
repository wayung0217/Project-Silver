extends SceneTree
## M6 批次二無頭海圖 v7.2 互動與大航海家左右鍵閉環煙霧測試：
## 1. 驗證 16 港＋6 要衝、常態港牌無 Lv、Hover 展開深淺/稅率、急單朱紅印記；
## 2. 驗證左鍵單擊港口展開左上角 PortInfoPopup、點擊駐港船隊聯動右欄、雙擊/進城切至城內；
## 3. 驗證右鍵要衝攔截、右鍵停泊港開市場(market_ship)、右鍵危船<=20%木牌攔截、
##    修船冷卻與停泊冷卻攔截、右鍵外港即刻啟航、在航右鍵有/無商棧分流、與急單明細顯示；
## 4. 驗證五大守恆與會計對帳紅線全程為 0 raw、零 SCRIPT ERROR、零物件洩漏。

const Int128Math = preload("res://core/num/int128_math.gd")
const World = preload("res://core/world/world.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const MAX_COOL_WAIT_TICKS: int = 360
const MAX_VOYAGE_WAIT_TICKS: int = 240
const MAX_URGENT_WAIT_DAYS: int = 10

var _failures: PackedStringArray = PackedStringArray()
var _done: bool = false
var _run_all_finished: bool = false


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%d, expected=%d）" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%s, expected=%s）" % [msg, actual, expected])


func _node_tree_contains_text(node: Node, needle: String) -> bool:
	if node == null:
		return false
	if node is Label and needle in (node as Label).text:
		return true
	if node is Button and needle in (node as Button).text:
		return true
	for ch in node.get_children():
		if _node_tree_contains_text(ch, needle):
			return true
	return false


func _assert_five_redlines(world: World, label_prefix: String, day_res: Dictionary = {}) -> void:
	if not day_res.is_empty():
		var st: Dictionary = day_res.get("settlement", {})
		var mc: Dictionary = st.get("money_conservation", {})
		var gc: Dictionary = st.get("global_goods_conservation", {})
		_assert_eq_int(int(mc.get("imbalance_raw", -1)), 0, "%s 全圖金錢守恆應為 0" % label_prefix)
		_assert_true(bool(gc.get("ok", false)), "%s 全球貨物守恆應為 ok" % label_prefix)
	var acct_eng = world.accounting_engine()
	var ctx: Dictionary = world.to_accounting_ctx()
	var cash_recon: Dictionary = acct_eng.verify_cash_reconciliation(ctx)
	var fleet_recon: Dictionary = acct_eng.verify_fleet_to_owner_reconciliation(ctx)
	var lord_recon: Dictionary = acct_eng.verify_city_lord_division_reconciliation(ctx)
	_assert_eq_int(int(cash_recon.get("max_abs_diff_raw", -1)), 0, "%s 現金調節誤差應為 0" % label_prefix)
	_assert_eq_int(int(fleet_recon.get("max_abs_diff_raw", -1)), 0, "%s 船隊對商會總帳誤差應為 0" % label_prefix)
	_assert_eq_int(int(lord_recon.get("max_abs_diff_raw", -1)), 0, "%s 城主雙分部對帳誤差應為 0" % label_prefix)


func _process(_delta: float) -> bool:
	if _done:
		return true
	_done = true
	_run_all()
	if _run_all_finished and _failures.is_empty():
		print("[PASS] M6 批次二海圖懸停標籤、港口浮窗與左右鍵即刻互動測試全部通過")
		UiRegistry.clear()
		quit(0)
	else:
		if not _run_all_finished:
			printerr("[FAIL] _run_all 未執行至終點（可能中途腳本或資源異常中斷）")
		for f in _failures:
			printerr("[FAIL] %s" % f)
		UiRegistry.clear()
		quit(1)
	return true


func _run_all() -> void:
	var gs := GameSession.new()
	var s_res: Dictionary = gs.start_new_game(42)
	_assert_true(bool(s_res.get("ok", false)), "開局應成功: %s" % str(s_res.get("error", "")))
	if not bool(s_res.get("ok", false)):
		return
	UiRegistry.set_session(gs)

	var map_ps: PackedScene = ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert_true(map_ps != null, "應成功載入 world_map_screen.tscn")
	if map_ps == null:
		return
	var map_screen: Control = map_ps.instantiate() as Control
	root.add_child(map_screen)
	_assert_true(map_screen.has_method("get_session"), "world_map_screen 腳本必須成功載入並提供 get_session")
	if not map_screen.has_method("get_session"):
		root.remove_child(map_screen)
		map_screen.free()
		return

	var session: GameSession = map_screen.call("get_session")
	session.set_sim_speed(0)
	var world: World = session.world()
	var canvas: Node2D = map_screen.call("get_map_canvas")
	var top_bar: Control = map_screen.call("get_top_bar")
	var sidebar: Control = map_screen.call("get_fleet_sidebar")
	var popup: PanelContainer = map_screen.call("get_port_info_popup")
	var danger_plaque: Control = map_screen.call("get_danger_warning_plaque")
	var top_ctrls: Dictionary = top_bar.call("get_controls")
	var btn_exit_sea: Button = top_ctrls["btn_exit_to_seamap"] as Button

	# 1. 18 港＋13 要衝，常態港牌無 Lv，Hover 深淺與稅率標籤
	var port_ids: PackedStringArray = canvas.call("get_port_ids")
	var wp_ids: PackedStringArray = canvas.call("get_waypoint_ids")
	_assert_eq_int(port_ids.size(), 18, "海圖應生成 18 座港口")
	_assert_eq_int(wp_ids.size(), 13, "海圖應生成 13 個海上要衝")
	for pid_s in port_ids:
		var lbl_txt: String = String(canvas.call("port_label_text", String(pid_s)))
		_assert_true(not ("Lv" in lbl_txt), "常態港牌不得包含 Lv 字樣: %s" % lbl_txt)

	canvas.call("set_hovered_node", "hongkong")
	_assert_eq_str(String(canvas.call("hovered_node_id")), "hongkong", "Hover 應記錄 hongkong")
	var ht_hk: Dictionary = canvas.call("get_port_hover_tags", "hongkong")
	_assert_eq_str(String(ht_hk.get("depth_text", "")), "深水", "香港 Hover 應顯示 深水")
	_assert_eq_str(String(ht_hk.get("tax_text", "")), "稅 1.6%", "香港 Hover 應顯示實質有效港稅 稅 1.6%")
	_assert_true(bool(ht_hk.get("is_known", false)), "香港開局應為已知港口")

	canvas.call("set_hovered_node", "ningbo")
	var ht_nb: Dictionary = canvas.call("get_port_hover_tags", "ningbo")
	_assert_eq_str(String(ht_nb.get("depth_text", "")), "淺水", "寧波 Hover 應顯示 淺水")
	_assert_true(String(ht_nb.get("tax_text", "")).begins_with("稅 ") and not ("未探明" in String(ht_nb.get("tax_text", ""))), "G39-W1B: 寧波 Hover 應顯示開局基準快照港稅（actual=%s）" % String(ht_nb.get("tax_text", "")))
	_assert_true(bool(ht_nb.get("is_known", false)), "G39-W1B: 寧波開局具第 0 天基準快照，應為已知港口")
	canvas.call("set_hovered_node", "")

	# 1b. G32B 五階港口縮放、器物 9-Slice 城名牌、活態海面環境層、instant_mode 定格與港燈戰爭迷霧
	_assert_true(absf(float(canvas.call("get_port_marker_px")) - 126.0) < 0.01, "G32B: port_marker_px 應為 126")
	var tier_map: Dictionary = session.layout().get("port_tier_scale_permille", {}) as Dictionary
	for t_i in range(1, 6):
		_assert_true(tier_map.has(str(t_i)), "G32B: port_tier_scale_permille 應含第 %d 階" % t_i)
	var hk_eff_px: float = float(canvas.call("get_port_effective_px", "hongkong"))
	var hk_tier: int = session.get_port_tier("hongkong")
	var hk_expected_px: float = 126.0 * float(int(tier_map.get(str(hk_tier), 1000))) / 1000.0
	_assert_true(absf(hk_eff_px - hk_expected_px) < 0.01, "G32B: 香港港口有效尺寸應符合階級縮放（actual=%.2f expected=%.2f）" % [hk_eff_px, hk_expected_px])

	var cart_texes: Dictionary = canvas.call("get_cartouche_textures") as Dictionary
	_assert_true(cart_texes.get("normal", null) != null, "G32B: UI_Map_Cartouche_Normal 必須成功載入")
	_assert_true(cart_texes.get("selected", null) != null, "G32B: UI_Map_Cartouche_Selected 必須成功載入")

	var ambient_node: Control = canvas.call("get_ambient_layer") as Control
	_assert_true(ambient_node != null, "G32B: SeaMapAmbientLayer 節點必須存在")
	if ambient_node != null:
		_assert_eq_str(ambient_node.name, "SeaMapAmbientLayer", "環境層節點名稱應為 SeaMapAmbientLayer")
		_assert_true(ambient_node.is_in_group("ui_decorative"), "SeaMapAmbientLayer 必須加入 ui_decorative 群組")
		_assert_eq_int(ambient_node.mouse_filter, Control.MOUSE_FILTER_IGNORE, "SeaMapAmbientLayer 必須為 MOUSE_FILTER_IGNORE")
		_assert_eq_int(ambient_node.z_index, -1, "SeaMapAmbientLayer 必須位於底圖(-2)與航線(0)之間")
		var base_layer: Node = canvas.find_child("SeaMapBaseLayer", true, false)
		_assert_true(base_layer != null and (base_layer as CanvasItem).z_index == -2, "SeaMapBaseLayer 應位於 z_index=-2")
		var water_ov: TextureRect = ambient_node.find_child("SeaMapWaterOverlay", false, false) as TextureRect
		_assert_true(water_ov != null and water_ov.material is ShaderMaterial, "SeaMapAmbientLayer 應包含掛載 ShaderMaterial 之 SeaMapWaterOverlay")

	# instant_mode 決定性凍結檢查
	var prev_instant: bool = UIMotion.instant_mode
	UIMotion.instant_mode = true
	canvas.call("tick_transient_highlights", 0.0)
	var amb_before: Dictionary = canvas.call("get_ambient_state") as Dictionary
	canvas.call("tick_transient_highlights", 2.5)
	var amb_after: Dictionary = canvas.call("get_ambient_state") as Dictionary
	_assert_true(absf(float(amb_after.get("time", -1.0))) < 0.0001, "G32B: instant_mode 下 ambient_time 必須鎖定為 0.0")
	_assert_true(absf(float(amb_after.get("water_shader_time", -1.0))) < 0.0001, "G32B: instant_mode 下水紋 shader u_time 必須鎖定為 0.0")
	_assert_eq_int(int(amb_after.get("beacon_frame", -1)), 0, "G32B: instant_mode 下港燈影格必須鎖定為 0")
	var clouds_b: Array = amb_before.get("clouds", []) as Array
	var clouds_a: Array = amb_after.get("clouds", []) as Array
	_assert_eq_int(clouds_a.size(), 3, "G32B: 應建立 3 朵流雲裝飾")
	if clouds_b.size() == clouds_a.size() and clouds_a.size() > 0:
		_assert_true((clouds_b[0] as Vector2).distance_to(clouds_a[0] as Vector2) < 0.001, "G32B: instant_mode 下流雲座標必須定格不動")
	var gulls_b: Array = amb_before.get("seagulls", []) as Array
	var gulls_a: Array = amb_after.get("seagulls", []) as Array
	_assert_eq_int(gulls_a.size(), 3, "G32B: 應建立 3 群海鷗裝飾")
	for gi in range(gulls_a.size()):
		var ga: Dictionary = gulls_a[gi] as Dictionary
		_assert_eq_int(int(ga.get("frame", -1)), 0, "G32B: instant_mode 下海鷗影格必須鎖定為 0")
		if gi < gulls_b.size():
			var gb: Dictionary = gulls_b[gi] as Dictionary
			_assert_true((gb["position"] as Vector2).distance_to(ga["position"] as Vector2) < 0.001, "G32B: instant_mode 下海鷗座標必須定格不動")
	UIMotion.instant_mode = prev_instant

	# G39-W1B: 開局 18 港皆具第 0 天基準快照，驗證港燈函式不報錯且非駐留外港仍為 Tier 2（非即時）
	var active_beacons: PackedStringArray = canvas.call("get_active_beacon_port_ids") as PackedStringArray
	var non_live_checked: int = 0
	for pid_chk_s in port_ids:
		var pid_chk: String = String(pid_chk_s)
		if not session.has_live_port_access(pid_chk):
			non_live_checked += 1
			_assert_eq_int(session.port_visibility_tier(pid_chk), GameSession.VISIBILITY_TIER_KNOWN, "G39-W1B: 非駐留外港 %s 開局應為基準快照 Tier 2" % pid_chk)
			_assert_true(active_beacons.has(pid_chk) == bool(canvas.call("is_port_beacon_eligible", pid_chk)), "港燈渲染應與資格判斷一致：%s" % pid_chk)
	_assert_true(non_live_checked > 0, "G39-W1B: 開局應至少有非駐留外港可供驗證基準快照")

	# 2. 左鍵單擊港口展開左上角 PortInfoPopup + 點擊駐港船隊聯動右欄
	var lc_hk: Dictionary = map_screen.call("handle_map_left_click", "hongkong", false)
	_assert_eq_str(String(lc_hk.get("action", "")), "open_port_popup", "左鍵單擊港口應打開港口資訊浮窗")
	_assert_true(popup != null and popup.visible, "PortInfoPopup 應為可見")
	_assert_true(absf(popup.offset_left - 18.0) < 0.5, "PortInfoPopup x 應為 18")
	_assert_true(absf(popup.offset_top - 80.0) < 0.5, "PortInfoPopup y 應為 80")
	_assert_true(absf(popup.custom_minimum_size.x - 316.0) < 0.5, "PortInfoPopup 寬應為 316")

	var p_ctrls: Dictionary = popup.call("get_controls")
	_assert_true("大明朝廷" in (p_ctrls["gov_label"] as Label).text, "香港地方政權應顯示大明朝廷")
	_assert_eq_str((p_ctrls["depth_label"] as Label).text, "深水港", "浮窗水深應顯示深水港")
	var tax_txt: String = (p_ctrls["tax_label"] as Label).text
	_assert_true("1.6%" in tax_txt and "基 2%" in tax_txt, "浮窗稅率應顯示實質與基礎港稅（actual=%s）" % tax_txt)
	var pop_txt: String = (p_ctrls["pop_label"] as Label).text
	_assert_true(("人" in pop_txt) and pop_txt != "0 人", "浮窗城市人口應為正數: %s" % pop_txt)

	sidebar.call("set_active_tab", FleetSidebar.TAB_LIST)
	var fleets_box: Control = p_ctrls["fleets_box"] as Control
	var btn_hk_fl: Button = fleets_box.find_child("BtnPortFleet_player_fleet_1", true, false) as Button
	_assert_true(btn_hk_fl != null, "駐港船隊區應渲染 player_fleet_1 可點擊標籤")
	if btn_hk_fl != null:
		btn_hk_fl.pressed.emit()
		_assert_eq_int(int(sidebar.call("active_tab")), FleetSidebar.TAB_STATUS, "點選駐港船隊標籤後右欄應切至船隊狀態")
		_assert_eq_str(String(sidebar.call("selected_fleet_id")), "player_fleet_1", "右欄應選中 player_fleet_1")

	# 3. 雙擊港口／進城按鈕 切換至 city 模式並顯示頂欄出海圖按鈕
	var dbl_hk: Dictionary = map_screen.call("handle_map_left_click", "hongkong", true)
	_assert_eq_str(String(dbl_hk.get("action", "")), "enter_city", "左鍵雙擊港口應觸發進城")
	_assert_eq_str(String(map_screen.call("view_mode")), "city", "雙擊後應進入 city 模式")
	_assert_true(not popup.visible, "進城後應隱藏海圖港口浮窗")
	_assert_true(btn_exit_sea.visible, "城內景頂欄應顯示出海圖按鈕")
	map_screen.call("return_to_seamap")
	_assert_eq_str(String(map_screen.call("view_mode")), "seamap", "返回大海圖後應回到 seamap")
	_assert_true(not btn_exit_sea.visible, "返回海圖後應隱藏出海圖按鈕")

	map_screen.call("handle_map_left_click", "hongkong", false)
	var btn_enter: Button = p_ctrls["btn_enter_city"] as Button
	btn_enter.pressed.emit()
	_assert_eq_str(String(map_screen.call("view_mode")), "city", "點擊浮窗進城鈕應進入 city 模式")
	map_screen.call("return_to_seamap")

	# 4. G34B M2：Shift+右鍵海上要衝為繞航途經點；普通右鍵海上要衝可直航駐留（此處先測 Shift+右鍵，避免離港干擾後續停泊港測試）
	var pf: Fleet.FleetInstance = world.fleet_registry().get_fleet("player_fleet_1")
	var wp_shift_rc: Dictionary = map_screen.call("handle_map_right_click", "cp_tw_strait", true)
	_assert_true(bool(wp_shift_rc.get("ok", false)), "Shift+右鍵海上要衝應切換繞航途經點")
	_assert_eq_str(String(wp_shift_rc.get("action", "")), "queue_waypoint", "首次 Shift+右鍵要衝應回傳 queue_waypoint")
	_assert_eq_str(pf.status, Fleet.STATUS_DOCKED, "Shift+右鍵要衝後船隊不得離港")
	var wp_unshift_rc: Dictionary = map_screen.call("handle_map_right_click", "cp_tw_strait", true)
	_assert_eq_str(String(wp_unshift_rc.get("action", "")), "unqueue_waypoint", "再次 Shift+右鍵要衝應移除繞航途經點")

	# 5. 右鍵點擊當前停泊港香港 -> 開啟市場雙價交易（market_ship）
	var rc_hk: Dictionary = map_screen.call("handle_map_right_click", "hongkong")
	_assert_true(bool(rc_hk.get("ok", false)), "右鍵當前停泊港應開啟市場")
	_assert_eq_str(String(rc_hk.get("action", "")), "open_market", "右鍵停泊港應回傳 open_market")
	_assert_eq_str(String(map_screen.call("active_modal_id")), "market_trade", "左中舞台應開啟 market_trade")
	var mctx1: Dictionary = map_screen.call("market_context")
	_assert_eq_str(String(mctx1.get("port_id", "")), "hongkong", "市場鎖定港口應為 hongkong")
	_assert_eq_str(String(mctx1.get("channel", "")), "market_ship", "停泊港右鍵應走 market_ship 通道")
	_assert_eq_str(String(mctx1.get("fleet_id", "")), "player_fleet_1", "市場應鎖定 player_fleet_1")
	map_screen.call("close_active_modal")
	_assert_eq_str(String(map_screen.call("active_modal_id")), "", "關閉市場後應無活躍彈窗")

	# 6. 危船 <=20% 紅燈禁航框 -> 修船（自動關框）-> 修船冷卻改彈預約啟航確認框 -> 取消預約 -> 滿冷卻直航崖州
	var max_h: int = int(pf.ships[0]["max_hull_raw"])
	pf.update_ships_hull({"player_ship_1": int(max_h * 15 / 100)})
	sidebar.call("refresh")
	var red_rc: Dictionary = map_screen.call("handle_map_right_click", "yazhou")
	_assert_true(not bool(red_rc.get("ok", true)), "耐久<=20% 時右鍵外港應禁止出航")
	_assert_eq_str(String(red_rc.get("action", "")), "blocked_red_hull", "應回傳 blocked_red_hull")
	_assert_eq_str(String(map_screen.call("active_modal_id")), "danger_warning", "應開啟 danger_warning 禁航框")
	_assert_true(danger_plaque != null and danger_plaque.visible, "危船禁航框應顯示")
	_assert_eq_str(pf.status, Fleet.STATUS_DOCKED, "危船攔截後應保持停泊")

	var rep_res: Dictionary = sidebar.call("execute_repair_action")
	_assert_true(bool(rep_res.get("ok", false)), "透過右欄常規修船應成功")
	_assert_eq_str(String(map_screen.call("active_modal_id")), "", "修離紅線後危船禁航框應自動關閉")

	var cool_rc: Dictionary = map_screen.call("handle_map_right_click", "yazhou")
	_assert_true(bool(cool_rc.get("ok", false)), "維修中右鍵外港應開啟預約啟航確認框")
	_assert_eq_str(String(cool_rc.get("action", "")), "confirm_queue", "G34B 維修中應回傳 confirm_queue")
	_assert_eq_str(String(cool_rc.get("cooldown_reason", "")), "repair", "冷卻原因應為 repair")
	_assert_true(int(cool_rc.get("remaining_hours", 0)) > 0, "應回傳剩餘小時數")
	var dep_popup: Control = map_screen.call("get_departure_confirm_popup") as Control
	var dep_ctrls: Dictionary = dep_popup.call("get_controls") as Dictionary
	_assert_true(not (dep_ctrls["btn_confirm"] as Button).disabled, "G34B 預約啟航鈕應可用")
	var q_ok: Dictionary = map_screen.call("confirm_pending_departure")
	_assert_eq_str(String(q_ok.get("action", "")), "queued", "確認預約後應回傳 queued")
	_assert_eq_str(String(pf.queued_destination_id), "yazhou", "預約目標應為 yazhou")
	var q_cancel: Dictionary = session.cancel_player_fleet_queued_departure("player_fleet_1")
	_assert_true(bool(q_cancel.get("ok", false)), "取消預約應成功")

	var earliest: int = pf.earliest_departure_tick(session.port_min_stay_ticks())
	var waited: int = 0
	while world.current_tick() < earliest and waited < MAX_COOL_WAIT_TICKS:
		_assert_true(bool(session.step_tick().get("advanced", false)), "推進整備刻應成功")
		waited += 1
	map_screen.call("refresh_ui")

	var dep_ask: Dictionary = map_screen.call("handle_map_right_click", "yazhou")
	var dep_act: String = String(dep_ask.get("action", ""))
	if dep_act == "confirm_departure":
		var dep_rc: Dictionary = map_screen.call("confirm_pending_departure")
		_assert_true(bool(dep_rc.get("ok", false)), "點擊確認出航後應啟航: %s" % str(dep_rc.get("message", "")))
		_assert_eq_str(String(dep_rc.get("action", "")), "departed", "確認後應回傳 departed")
	else:
		_assert_eq_str(dep_act, "departed", "滿冷卻右鍵崖州（無警示）應直接拔錨啟航")
	_assert_eq_str(pf.status, Fleet.STATUS_SAILING, "啟航後船隊狀態應轉為 sailing")
	_assert_true((canvas.call("highlighted_route") as PackedStringArray).size() >= 2, "啟航後大海圖應高亮航線")
	var badge_s: Dictionary = session.fleet_status_badge(pf)
	_assert_eq_str(String(badge_s.get("label", "")), "航行", "右欄徽章應轉為 航行")
	_assert_eq_str(String(badge_s.get("seal", "")), "航", "右欄徽章印信應為 航")

	# 7. G34B M3 在航期間：左鍵點擊在航節點切選船隊；右鍵任何港口（含香港、寧波）一律開啟中途改道確認
	var sailing_node: String = ""
	var disc: Dictionary = session.fleets_by_discrete_node()
	for nid_v in disc:
		var grp: Dictionary = disc[nid_v]
		if not (grp.get("player_fleets", []) as Array).is_empty():
			sailing_node = String(nid_v)
			break
	_assert_true(not sailing_node.is_empty(), "在航船隊應存在於某個離散節點")
	sidebar.call("set_active_tab", FleetSidebar.TAB_LIST)
	var lc_sail: Dictionary = map_screen.call("handle_map_left_click", sailing_node, false, {"node_id": sailing_node, "kind": "player"})
	_assert_eq_str(String(lc_sail.get("action", "")), "select_player_fleet", "點擊含我方在航船隊節點應選中該隊")
	_assert_eq_int(int(sidebar.call("active_tab")), FleetSidebar.TAB_STATUS, "右欄應切換至船隊狀態")

	var hk_rr: Dictionary = map_screen.call("handle_map_right_click", "hongkong")
	_assert_true(bool(hk_rr.get("ok", false)), "G34B M3 在航期間右鍵香港應開啟中途改道確認")
	_assert_eq_str(String(hk_rr.get("action", "")), "confirm_reroute", "右鍵香港應回傳 confirm_reroute（不再開市集）")
	map_screen.call("cancel_pending_departure")

	var nb_rr: Dictionary = map_screen.call("handle_map_right_click", "ningbo")
	_assert_true(bool(nb_rr.get("ok", false)), "G34B M3 在航期間右鍵寧波應開啟中途改道確認")
	_assert_eq_str(String(nb_rr.get("action", "")), "confirm_reroute", "右鍵寧波應回傳 confirm_reroute")
	map_screen.call("cancel_pending_departure")
	_assert_eq_str(String(map_screen.call("active_modal_id")), "", "取消改道後不得開啟其他彈窗")

	# 8. 航行抵達崖州並測進港未滿停泊冷卻右鍵外港 -> confirm_queue（若觸發作業冷卻）
	var arrived: bool = false
	for _step in range(MAX_VOYAGE_WAIT_TICKS):
		_assert_true(bool(session.step_tick().get("advanced", false)), "航行推進 tick 應成功")
		if pf.status == Fleet.STATUS_DOCKED and String(pf.current_port_id) == "yazhou":
			arrived = true
			break
	_assert_true(arrived, "船隊應於預期時限內抵達崖州")
	map_screen.call("refresh_ui")

	var stay_rc: Dictionary = map_screen.call("handle_map_right_click", "hongkong")
	var stay_act: String = String(stay_rc.get("action", ""))
	if stay_act == "confirm_queue":
		_assert_true(int(stay_rc.get("remaining_hours", 0)) > 0, "預約確認框應回傳停泊剩餘小時數")
		map_screen.call("cancel_pending_departure")
	else:
		# G34A 起未動貨可 0h 立即拔錨；或有警示彈出 confirm_departure
		_assert_true(stay_act == "departed" or stay_act == "confirm_departure", "抵港後右鍵香港應合法回應（actual=%s）" % stay_act)
		if stay_act == "confirm_departure":
			map_screen.call("cancel_pending_departure")

	# 9. 驗證活躍急單港口之海圖朱紅「急單」印記與 PortInfoPopup 需求明細
	var urgent_pid: String = ""
	for _d in range(MAX_URGENT_WAIT_DAYS + 1):
		for pid_s in port_ids:
			var pid: String = String(pid_s)
			if session.port_has_active_buy_orders(pid):
				urgent_pid = pid
				break
		if not urgent_pid.is_empty():
			break
		var day_step: Dictionary = session.step_day()
		_assert_true(bool(day_step.get("ok", false)), "推進等候急單日結應成功")
	map_screen.call("refresh_ui")

	_assert_true(not urgent_pid.is_empty(), "10 天內全圖應出現至少 1 個有活躍急單的港口")
	if not urgent_pid.is_empty():
		_assert_true(bool(canvas.call("has_urgent_badge", urgent_pid)), "活躍急單港 %s 海圖必須亮起急單印記" % urgent_pid)
		var orig_pf_port: Variant = pf.current_port_id
		# G12：港口浮窗不再重複顯示急單區塊，急單明細改由海圖急單印記懸停小卡呈現
		_assert_true(not p_ctrls.has("urgent_rows_box") and not p_ctrls.has("urgent_status_label"), "G12: 港口浮窗不應再保留重複的港口急單區塊")
		if not session.has_live_port_access(urgent_pid):
			var bcast_card: Dictionary = session.port_urgent_hover_card_data(urgent_pid)
			_assert_true(bool(bcast_card.get("live", false)), "G27: 公開急單廣播啟用時，未駐留外港亦可即時查看急單明細")
			var bcast_pop: Dictionary = session.build_port_info_popup_data(urgent_pid)
			_assert_true(not bool(bcast_pop.get("can_enter_city", true)), "G27: 公開急單廣播仍不可解鎖未駐留外港進入城內")
			var u_tier: int = session.port_visibility_tier(urgent_pid)
			var u_pop_txt: String = String(bcast_pop.get("population_text", ""))
			if u_tier == GameSession.VISIBILITY_TIER_UNKNOWN:
				_assert_eq_str(u_pop_txt, "未探明", "G27/REQ-06: 未探明外港不可洩漏人口明細")
			else:
				_assert_true(u_pop_txt == "人口未載" or ("市舶舊錄" in u_pop_txt) or ("舊錄" in u_pop_txt) or ("日前）" in u_pop_txt) or ("（今日）" in u_pop_txt), "G40-P1: 已知非在場外港僅能顯示基準／歷史舊錄（actual=%s）" % u_pop_txt)
			pf._current_port_id = urgent_pid
		var live_card: Dictionary = session.port_urgent_hover_card_data(urgent_pid)
		var live_rows: Array = live_card.get("rows", [])
		_assert_true(live_rows.size() >= 1, "急單港懸停小卡應列出急單明細")
		if live_rows.size() >= 1:
			_assert_true("兩" in String((live_rows[0] as Dictionary).get("unit_price_text", "")), "急單明細應含兩位小數格式化單價（兩）")
		print("[M6-Batch2] urgent_port=%s rows=%d silver_raw=%d" % [urgent_pid, live_rows.size(), session.player_silver_raw()])
		pf._current_port_id = orig_pf_port

	# 10. 終局日結推進與五大守恆／會計對帳紅線全 0 驗證
	var final_day: Dictionary = world.advance_day()
	_assert_true(bool(final_day.get("ok", false)), "終局推進一天應成功")
	_assert_five_redlines(world, "Batch2 終局", final_day)
	_assert_eq_str(Int128Math.last_error, "", "Int128Math 全程應無錯誤")

	root.remove_child(map_screen)
	map_screen.free()
	_run_all_finished = true
