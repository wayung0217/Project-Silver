extends SceneTree
## G38 Wave 2C 專屬無頭 UI 煙霧測試：
## 1. REQ-03 自有已完工工坊「原地改建」按鈕與 UI_Icon_Workshop_Rebuild 圖示（非自有/覆寫/施工中隱藏）；
## 2. 內嵌素宣紙展開列（零灰盒、零雙層彈窗）、目標選單排除自身、現金 0.00 兩、商棧建材「現存 X 件，需 Y 件」、原址保留提示；
## 3. 缺錢拒單禁用確認鈕＋朱紅中文人話（禁英文 error 碼）與成功原地改建（驗證 exact old_gx, old_gy, old_facing 不變、展開列收合）；
## 4. Playtest 3.3 新建工坊卡片「保本單價 每件 X.XX 兩　本港市價 每件 Y.YY 兩」、低於保本／貨滿價低朱砂色預警、未探明港口不洩漏市價；
## 5. 全面板可見文字零斜線（/ ／）、零豎線（| ｜）、零 .0 尾綴、零黑名單廢字、零英文代號，且重複 refresh() 零節點洩漏。

const Ledger = preload("res://core/economy/ledger.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const CityGrid = preload("res://core/world/city_grid.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const World = preload("res://core/world/world.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const PlayerWorkshopModal = preload("res://ui/world_map/player_workshop_modal.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const SEED_ID: int = 42
const MAX_BUILD_WAIT_DAYS: int = 45

const FORBIDDEN_ERROR_CODES: Array[String] = [
	"insufficient_funds",
	"insufficient_materials",
	"zone_disallowed",
	"rebuild_disabled",
	"workshop_not_found",
	"not_owner",
	"no_warehouse",
	"standing_tier_too_low",
	"same_output_good",
	"not_specialty_good",
	"recipe_not_found",
	"remaining_inventory",
	"rebuild_rejected",
]

const FORBIDDEN_SUBSTRINGS: Array[String] = [
	"/",
	"／",
	"|",
	"｜",
	"Lv.",
	"無法購買",
	"無現貨",
	"滿艙",
	"無持倉",
	"唯讀",
	"就緒",
]

var _failures: PackedStringArray = PackedStringArray()
var _done: bool = false
var _completed_ok: bool = false
var _rx_fake_dot0: RegEx = null
var _rx_mult: RegEx = null
var _rx_tier_code: RegEx = null


func _init() -> void:
	_rx_fake_dot0 = RegEx.new()
	_rx_fake_dot0.compile("[0-9]+\\.0(?![0-9])")
	_rx_mult = RegEx.new()
	_rx_mult.compile("(?:×\\s*\\d|\\d\\s*×)")
	_rx_tier_code = RegEx.new()
	_rx_tier_code.compile("\\bT[123]\\b")


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%d, expected=%d）" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		_failures.append("%s（actual=%s, expected=%s）" % [msg, actual, expected])


func _count_nodes(node: Node) -> int:
	if node == null:
		return 0
	var c: int = 1
	for ch in node.get_children():
		c += _count_nodes(ch)
	return c


func _audit_visible_text(node: Node, tag: String) -> void:
	if node == null:
		return
	if node is Control and not (node as Control).visible:
		return
	if "DevConsolePanel" in String(node.name):
		return
	var samples: Array[String] = []
	if node is Label:
		samples.append((node as Label).text)
	elif node is OptionButton:
		var ob: OptionButton = node as OptionButton
		for i in range(ob.item_count):
			samples.append(ob.get_item_text(i))
	elif node is Button:
		samples.append((node as Button).text)

	for s in samples:
		if s.is_empty():
			continue
		for bad in FORBIDDEN_SUBSTRINGS:
			if bad in s:
				_failures.append("[%s] 違禁字元「%s」出現於 %s: %s" % [tag, bad, node.name, s])
		for code in FORBIDDEN_ERROR_CODES:
			if code in s:
				_failures.append("[%s] 英文錯誤碼「%s」外洩於 %s: %s" % [tag, code, node.name, s])
		if _rx_fake_dot0.search(s) != null:
			_failures.append("[%s] 發現 .0 假小數於 %s: %s" % [tag, node.name, s])
		if _rx_mult.search(s) != null:
			_failures.append("[%s] 發現 ×N 乘號計數於 %s: %s" % [tag, node.name, s])
		if _rx_tier_code.search(s) != null:
			_failures.append("[%s] 發現 T1/T2/T3 術語於 %s: %s" % [tag, node.name, s])
	for ch in node.get_children():
		_audit_visible_text(ch, tag)


func _supply_project_completely(w: World, session: GameSession, city_id: String, pid: String) -> void:
	var wh: Warehouse = w.get_player_warehouse(city_id, session.player_id())
	if wh == null:
		return
	var q_scale: int = maxi(1, session.qty_scale())
	var sites_r: Dictionary = w.list_player_construction_sites(session.player_account_ref(), city_id)
	if not bool(sites_r.get("ok", false)):
		return
	for sv in (sites_r.get("sites", []) as Array):
		var sd: Dictionary = sv
		if String(sd.get("project_id", "")) != pid:
			continue
		for mv in (sd.get("materials", []) as Array):
			var md: Dictionary = mv
			var gid: String = String(md.get("good_id", ""))
			var short_raw: int = int(md.get("shortfall_raw", 0))
			if short_raw <= 0:
				continue
			var have_raw: int = wh.quantity_of(gid)
			var need_buy_raw: int = maxi(0, short_raw - have_raw)
			if need_buy_raw > 0:
				var need_u: int = int((need_buy_raw + q_scale - 1) / q_scale)
				var max_u: int = session.compute_max_warehouse_buy_units(city_id, gid)
				if max_u > 0:
					session.execute_warehouse_buy(city_id, gid, mini(need_u, max_u))
				var sim: SingleCitySimulation = w.get_city(city_id)
				if wh.quantity_of(gid) < short_raw and sim != null:
					var extra_needed: int = short_raw - wh.quantity_of(gid)
					var c_wh: Warehouse = sim.market().city_warehouse
					var take: int = mini(extra_needed, c_wh.quantity_of(gid))
					if take > 0:
						c_wh.withdraw_with_accounting(gid, take)
						wh.deposit_with_total_cost(gid, take, 0, 0)
		session.execute_supply_construction_site(city_id, pid, false, "")
		return


func _process(_delta: float) -> bool:
	if _done:
		return true
	_done = true
	_run_tests()
	if not _completed_ok:
		_failures.append("_run_tests 未執行至結尾（可能發生執行期腳本錯誤）")
	if _failures.is_empty():
		print("[g38_w2c_workshop_ui_smoke] ALL PASS")
		quit(0)
	else:
		printerr("[g38_w2c_workshop_ui_smoke] FAILED (%d):" % _failures.size())
		for f in _failures:
			printerr("  - %s" % f)
		quit(1)
	return true


func _run_tests() -> void:
	UIMotion.instant_mode = true
	var packed: PackedScene = load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert_true(packed != null, "應可載入 world_map_screen.tscn")
	if packed == null:
		return
	var map_screen: Control = packed.instantiate() as Control
	root.add_child(map_screen)
	map_screen.set_size(Vector2(1920.0, 1080.0))

	var session: GameSession = map_screen.call("get_session") as GameSession
	_assert_true(session != null, "GameSession 應已建立")
	if session == null:
		return
	session.start_new_game(SEED_ID)
	_assert_true(session.is_ready(), "新開局後 GameSession 應已就緒")
	var w: World = session.world()
	var led: Ledger = w.ledger()
	var home_port: String = session.player_home_port_id()
	var m_scale: int = maxi(1, session.money_scale())
	var q_scale: int = maxi(1, session.qty_scale())
	var pa_ref: Array = session.player_account_ref()

	# 開立本港商棧與對稱股東注資（供測試建廠與改建）
	w.player_establish_warehouse(pa_ref, home_port)
	session.refresh_port_tiers()
	var p_idx: int = led.find_account(Ledger.AccountType.PLAYER, session.player_id())
	if p_idx >= 0 and session.player_silver_raw() < 200000 * m_scale:
		led.inject_shareholder_capital(p_idx, 200000 * m_scale)

	var pw_modal: PlayerWorkshopModal = map_screen.call("get_player_workshop_modal") as PlayerWorkshopModal
	_assert_true(pw_modal != null, "應可取得 PlayerWorkshopModal")
	if pw_modal == null:
		return

	# --- 1. 空態與 Playtest 3.3（保本單價＋低價飽和預警＋迷霧保護） ---
	pw_modal.open_modal(home_port)
	_assert_true(pw_modal.is_empty_state(), "開局無自有工坊時應為空態")
	var ctrls_empty: Dictionary = pw_modal.get_controls()
	var rb_single_btn: Button = ctrls_empty["single_rebuild_button"] as Button
	_assert_true(rb_single_btn != null, "應具備 BtnSingleWsRebuild 按鈕")
	_audit_visible_text(pw_modal.get_frame_panel(), "empty_tab0")

	pw_modal.switch_tab(PlayerWorkshopModal.TAB_GROUP)
	_audit_visible_text(pw_modal.get_frame_panel(), "empty_tab1")

	var bld_cards: Dictionary = ctrls_empty["buildable_cards"] as Dictionary
	_assert_true(not bld_cards.is_empty(), "本港應至少有一張可建工坊卡片")
	var sample_gid: String = ""
	for gk_v in bld_cards.keys():
		var gk: String = String(gk_v)
		if sample_gid.is_empty():
			sample_gid = gk
		var card_d: Dictionary = bld_cards[gk] as Dictionary
		var be_lbl: Label = card_d["be_lbl"] as Label
		_assert_true("保本單價 每件 " in be_lbl.text and " 兩" in be_lbl.text, "建造卡 %s 應顯示「保本單價 每件 X.XX 兩」（actual=%s）" % [gk, be_lbl.text])
		_assert_true("本港市價 每件 " in be_lbl.text, "建造卡 %s 應並列顯示「本港市價 每件 Y.YY 兩」（actual=%s）" % [gk, be_lbl.text])

	# 低於保本預警實測：暴增市庫存貨模擬貨滿價低，確認朱砂色預警亮起
	if not sample_gid.is_empty():
		var sim_h: SingleCitySimulation = w.get_city(home_port)
		var c_wh: Warehouse = sim_h.market().city_warehouse
		var flood_qty: int = 50000 * q_scale
		c_wh.deposit_with_total_cost(sample_gid, flood_qty, 0, 0)
		pw_modal.refresh()
		var flooded_card: Dictionary = (pw_modal.get_controls()["buildable_cards"] as Dictionary)[sample_gid] as Dictionary
		var flooded_alert: Label = flooded_card["be_alert_lbl"] as Label
		_assert_true(flooded_alert.visible, "市庫貨滿價低後，%s 建造卡應觸發朱砂色預警徽標" % sample_gid)
		_assert_true(
			("市價低於保本" in flooded_alert.text) or ("本港貨滿價低" in flooded_alert.text),
			"預警文案應明確警示虧損或積壓（actual=%s）" % flooded_alert.text
		)
		var alert_col: Color = flooded_alert.get_theme_color("font_color")
		_assert_true(alert_col.is_equal_approx(PlayerWorkshopModal.INK_LOSS), "預警徽標應為朱砂色 INK_LOSS")
		c_wh.withdraw_with_accounting(sample_gid, flood_qty)

	# 迷霧保護：找一個未駐船且無商棧的外港，確認不洩漏市價與低價預警
	var unrevealed_port: String = ""
	for cid_v in session.all_city_ids_sorted():
		var cid_s: String = String(cid_v)
		if cid_s != home_port and not session.has_live_port_access(cid_s):
			var lr_u: Dictionary = w.list_player_buildable_workshops(pa_ref, cid_s)
			if bool(lr_u.get("ok", false)) and not (lr_u.get("options", []) as Array).is_empty():
				unrevealed_port = cid_s
				break
	if not unrevealed_port.is_empty():
		pw_modal.open_modal(unrevealed_port, null, "", PlayerWorkshopModal.TAB_GROUP)
		var u_cards: Dictionary = pw_modal.get_controls()["buildable_cards"] as Dictionary
		for uk_v in u_cards.keys():
			var u_card: Dictionary = u_cards[uk_v] as Dictionary
			var u_be: Label = u_card["be_lbl"] as Label
			var u_alert: Label = u_card["be_alert_lbl"] as Label
			_assert_true("暫缺本港市價" in u_be.text and not ("每件 " in u_be.text), "非在場港 %s 不得洩漏即時市價（actual=%s）" % [unrevealed_port, u_be.text])
			_assert_true(not u_alert.visible, "未探明港 %s 不得洩漏低價預警" % unrevealed_port)

	# --- 2. 建立並完工一座自有 2×2 工坊，完整測試 REQ-03 原地改建流程 ---
	var build_opts_r: Dictionary = w.list_player_buildable_workshops(pa_ref, home_port)
	var chosen_old: String = ""
	for ov in (build_opts_r.get("options", []) as Array):
		var od: Dictionary = ov
		if bool(od.get("can_build", false)):
			chosen_old = String(od["output_good_id"])
			break
	_assert_true(not chosen_old.is_empty(), "本港應可立項至少一座自有工坊")
	if chosen_old.is_empty():
		return

	var b_res: Dictionary = w.player_build_workshop(pa_ref, home_port, chosen_old)
	_assert_true(bool(b_res.get("ok", false)), "立項初始工坊應成功: %s" % str(b_res.get("error", "")))
	if not bool(b_res.get("ok", false)):
		return
	var init_pid: String = String((b_res["project"] as Dictionary)["project_id"])
	var init_wid: String = String(((b_res["project"] as Dictionary)["workshop_spec"] as Dictionary)["workshop_id"])
	var sim_home: SingleCitySimulation = w.get_city(home_port)
	var init_done: bool = false
	for _d in range(MAX_BUILD_WAIT_DAYS):
		_supply_project_completely(w, session, home_port, init_pid)
		session.step_day()
		for ws_v in sim_home.workshops():
			if String(ws_v.workshop_id) == init_wid:
				init_done = true
				break
		if init_done:
			break
	_assert_true(init_done, "初始自有工坊應順利完工: %s" % init_wid)
	if not init_done:
		return

	w.sync_city_grid_from_sim(home_port)
	var grid_h: CityGrid.PortCityGridState = w.city_grid_of(home_port)
	_assert_true(grid_h != null, "應具備港口棋盤 grid")
	var old_b: Dictionary = grid_h.get_building_by_id(init_wid)
	_assert_true(not old_b.is_empty(), "原工坊應存在於港口棋盤")
	var old_gx: int = int(old_b.get("gx", -1))
	var old_gy: int = int(old_b.get("gy", -1))
	var old_facing: String = String(old_b.get("facing", ""))

	var chosen_new: String = ""
	pw_modal.open_modal(home_port, null, init_wid, PlayerWorkshopModal.TAB_SINGLE)
	var c0: Dictionary = pw_modal.get_controls()
	var btn_rb0: Button = c0["single_rebuild_button"] as Button
	_assert_true(btn_rb0 != null and btn_rb0.visible, "自有已完工工坊 Tab 0 應顯示「原地改建」按鈕")
	_assert_eq_str(btn_rb0.text, "原地改建", "按鈕文字應為「原地改建」")
	_assert_true(btn_rb0.icon != null, "「原地改建」按鈕應掛載 UI_Icon_Workshop_Rebuild 圖示")

	# 展開 Tab 0 內嵌素宣紙改建列
	btn_rb0.pressed.emit()
	var rb_ui0: Dictionary = c0["single_rebuild_ui"] as Dictionary
	var rb_root0: VBoxContainer = rb_ui0["root"] as VBoxContainer
	_assert_true(rb_root0.visible, "點擊「原地改建」後應展開內嵌素宣紙改建區塊")
	var rb_keep0: Label = rb_ui0["keep_lbl"] as Label
	var rb_cost0: Label = rb_ui0["cost_lbl"] as Label
	var rb_mats0: Label = rb_ui0["mats_lbl"] as Label
	var rb_opt0: OptionButton = rb_ui0["opt"] as OptionButton
	_assert_true("沿用原址地契" in rb_keep0.text, "改建區塊應提示沿用原址地契（actual=%s）" % rb_keep0.text)

	# 選單必須排除自身品項
	var target_idx: int = -1
	for i in range(rb_opt0.item_count):
		var meta_gid: String = String(rb_opt0.get_item_metadata(i))
		_assert_true(meta_gid != chosen_old, "改建目標選單不得包含原品項 %s" % chosen_old)

	_audit_visible_text(pw_modal.get_frame_panel(), "tab0_rebuild_open")

	# 確認內嵌改建區塊無套用灰底 PanelContainer（素宣紙禁套盒；排除 OptionButton 內建 PopupMenu 節點）
	var nested_panels: Array[Node] = []
	for ch in rb_root0.find_children("*", "PanelContainer", true, false):
		if "PopupMenu" in String(ch.get_path()):
			continue
		nested_panels.append(ch)
	_assert_eq_int(nested_panels.size(), 0, "內嵌素宣紙改建區塊嚴禁嵌套 PanelContainer")

	# 拒單路徑 A：貿易圈聲望不足時禁用確認鈕且僅顯示中文人話（禁英文 error 碼）
	var pg: Object = w.polity_governance()
	var need_tier_elevate: bool = false
	if pg != null and bool(pg.call("enabled")):
		var circle_id: String = String(pg.call("circle_of_city", home_port))
		var req_t: int = int((pg.call("config") as Dictionary).get("min_tier_for_property", 2))
		var pts_need: int = int(((pg.call("config") as Dictionary)["tier_thresholds_points"] as Dictionary)[req_t])
		var cur_pts: int = int(pg.call("standing_points", pa_ref, circle_id))
		if cur_pts < pts_need:
			var btn_cf_tier: Button = rb_ui0["btn_confirm"] as Button
			var rsn_tier: Label = rb_ui0["reason_lbl"] as Label
			_assert_true(btn_cf_tier.disabled, "聲望不足時「確認改建」鈕應禁用")
			_assert_true(rsn_tier.visible and ("商引階位不足" in rsn_tier.text or "聲望不足" in rsn_tier.text), "聲望不足應顯示中文人話拒單原因（actual=%s）" % rsn_tier.text)
			_audit_visible_text(pw_modal.get_frame_panel(), "tab0_rebuild_tier_reject")
			pg.call("record_contribution", home_port, pa_ref, (pts_need - cur_pts + 10) * int(pg.call("divisor_raw")), "market_trade")
			need_tier_elevate = true
			pw_modal.refresh()
	if need_tier_elevate:
		# 聲望已達標後重新選擇合法目標
		chosen_new = ""
		for ov2b in (build_opts_r.get("options", []) as Array):
			var gs2b: String = String((ov2b as Dictionary)["output_good_id"])
			if gs2b == chosen_old:
				continue
			var qrb: Dictionary = w.quote_workshop_rebuild(pa_ref, home_port, init_wid, gs2b)
			if bool(qrb.get("ok", false)) and bool(qrb.get("can_rebuild", false)):
				chosen_new = gs2b
				break
		_assert_true(not chosen_new.is_empty(), "聲望達標後本港應至少有一個可合法原地改建之目標特產")
		target_idx = -1
		for i2 in range(rb_opt0.item_count):
			if String(rb_opt0.get_item_metadata(i2)) == chosen_new:
				target_idx = i2
				break
		if target_idx >= 0:
			rb_opt0.select(target_idx)
			rb_opt0.item_selected.emit(target_idx)
		pw_modal.refresh()
		_assert_true("兩" in rb_cost0.text and "." in rb_cost0.text, "聲望達標後改建區塊應顯示兩位小數現金規費（actual=%s）" % rb_cost0.text)
		_assert_true("現存 " in rb_mats0.text and "需 " in rb_mats0.text, "聲望達標後建材應使用「現存 X 件，需 Y 件」格式（actual=%s）" % rb_mats0.text)
		_assert_true(not ("/" in rb_mats0.text) and not ("／" in rb_mats0.text), "建材清單嚴禁斜線（actual=%s）" % rb_mats0.text)
		_assert_true(target_idx >= 0, "改建目標選單應包含合法目標 %s" % chosen_new)

	# Tab 1 同業群組卡片改建按鈕與圖示驗證
	pw_modal.switch_tab(PlayerWorkshopModal.TAB_GROUP)
	var grp_rb_btns: Dictionary = pw_modal.get_controls()["group_rebuild_buttons"] as Dictionary
	_assert_true(grp_rb_btns.has(chosen_old), "Tab 1 群組卡 %s 應具備「原地改建」按鈕" % chosen_old)
	if grp_rb_btns.has(chosen_old):
		var gb: Button = grp_rb_btns[chosen_old] as Button
		_assert_true(gb.visible and gb.icon != null, "Tab 1 群組卡改建按鈕應可見並具圖示")
		gb.pressed.emit()
		_audit_visible_text(pw_modal.get_frame_panel(), "tab1_rebuild_open")
		gb.pressed.emit()

	# 重複 refresh() 零節點洩漏測試
	pw_modal.switch_tab(PlayerWorkshopModal.TAB_SINGLE)
	var nodes_before: int = _count_nodes(pw_modal)
	for _r in range(10):
		pw_modal.refresh()
	var nodes_after: int = _count_nodes(pw_modal)
	_assert_eq_int(nodes_after, nodes_before, "重複 refresh() 10 次不得產生節點洩漏")

	# 拒單路徑 B：缺錢拒單反饋測試（暫時將測試帳戶餘額歸零，測完即刻原額復原）
	if p_idx >= 0:
		var orig_bal: int = led.balance_of(p_idx)
		led._balance[p_idx] = 0
		pw_modal.refresh()
		var btn_cf_poor: Button = rb_ui0["btn_confirm"] as Button
		var rsn_poor: Label = rb_ui0["reason_lbl"] as Label
		_assert_true(btn_cf_poor.disabled, "資金不足時「確認改建」鈕應禁用")
		_assert_true(rsn_poor.visible and ("庫銀不足" in rsn_poor.text or "現銀不足" in rsn_poor.text), "資金不足應顯示朱紅中文人話拒單原因（actual=%s）" % rsn_poor.text)
		_audit_visible_text(pw_modal.get_frame_panel(), "tab0_rebuild_reject")
		led._balance[p_idx] = orig_bal
		pw_modal.refresh()

	# 執行真實原地改建並驗證原址 (gx, gy, facing) 保留、展開列收合
	if not chosen_new.is_empty():
		var btn_cf_ok: Button = rb_ui0["btn_confirm"] as Button
		_assert_true(not btn_cf_ok.disabled, "資金足夠時「確認改建」鈕應啟用")
		btn_cf_ok.pressed.emit()
		_assert_true(not rb_root0.visible, "改建成功後內嵌展開列應自動收合")
		var old_still_exists: bool = false
		for ws_chk in sim_home.workshops():
			if String(ws_chk.workshop_id) == init_wid:
				old_still_exists = true
				break
		_assert_true(not old_still_exists, "改建成功後舊工坊應已自運作清單移除")
		var found_site: Dictionary = {}
		var sites_after: Dictionary = w.list_player_construction_sites(pa_ref, home_port)
		for sv2 in (sites_after.get("sites", []) as Array):
			var sd2: Dictionary = sv2
			var wsp: Dictionary = sd2.get("workshop_spec", {}) as Dictionary
			if String(wsp.get("output_good_id", "")) == chosen_new:
				found_site = sd2
				break
		_assert_true(not found_site.is_empty(), "改建成功後應建立目標品項 %s 的施工工地" % chosen_new)
		if not found_site.is_empty():
			var new_pid: String = String(found_site["project_id"])
			var site_b: Dictionary = grid_h.get_building_by_id("site_%s" % new_pid)
			_assert_true(not site_b.is_empty(), "新改建工地 site_%s 應登錄於港口棋盤" % new_pid)
			_assert_eq_int(int(site_b.get("gx", -99)), old_gx, "原地改建應精確保留原 gx")
			_assert_eq_int(int(site_b.get("gy", -99)), old_gy, "原地改建應精確保留原 gy")
			_assert_eq_str(String(site_b.get("facing", "")), old_facing, "原地改建應精確保留原 facing")
		_audit_visible_text(pw_modal.get_frame_panel(), "after_rebuild")

	# 覆寫模式（非真實自有已完工工坊）不顯示原地改建按鈕
	var fake_ws_r: Dictionary = SingleCitySimulation.make_workshop_state({
		"workshop_id": "ui_fake_override_ws",
		"owner_account": pa_ref,
		"warehouse_id": ["city", home_port, "city"],
		"worker_class": "poor",
		"active_workers": 10,
		"max_workers": 30,
		"is_mothballed": false,
		"output_good_id": chosen_old,
		"full_output_qty_raw": 10 * q_scale,
		"full_input_demands": [],
		"tier": 1,
	}, led)
	if bool(fake_ws_r.get("ok", false)):
		pw_modal.open_modal(home_port, [fake_ws_r["workshop"]], "ui_fake_override_ws", PlayerWorkshopModal.TAB_SINGLE)
		_assert_true(not (pw_modal.get_controls()["single_rebuild_button"] as Button).visible, "覆寫模式不應顯示原地改建按鈕")

	map_screen.queue_free()
	_completed_ok = true
