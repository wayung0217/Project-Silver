extends SceneTree
## G17B 玩家 B 鍵實體棋盤營建模式、建築與道路殘影預覽、工地直點補料與城防築城介面無頭煙霧測試。
## 執行：
##   godot --headless --path godot --script res://tests/g17b_city_build_ui_smoke.gd

const WorldSave = preload("res://core/world/world_save.gd")
const World = preload("res://core/world/world.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const WorldMapScreen = preload("res://ui/world_map/world_map_screen.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")

var _failures: PackedStringArray = PackedStringArray()
var _done: bool = false


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_failures.append("%s (actual=%d, expected=%d)" % [msg, actual, expected])


func _process(_delta: float) -> bool:
	if _done:
		return true
	_done = true
	UIMotion.set_instant_mode(true)
	_run_all()
	if _failures.is_empty():
		print("[PASS] G17B 營建模式、殘影預覽、定點落位、工地補料與城防築城煙霧測試全數通過")
		UiRegistry.clear()
		quit(0)
	else:
		for f in _failures:
			printerr("[FAIL] %s" % f)
		UiRegistry.clear()
		quit(1)
	return true


func _find_legal_cell(gs: GameSession, city_id: String, kind: String, sub_id: String, require_auto_roads: bool = false) -> Vector2i:
	var g = gs.world().city_grid_of(city_id)
	var cols: int = int(g.template["cols"])
	var rows: int = int(g.template["rows"])
	var fallback := Vector2i(-1, -1)
	for gy in range(2, rows - 3):
		for gx in range(2, cols - 3):
			var gid: String = sub_id if kind == "workshop" else ""
			var plan: Dictionary = gs.plan_city_building_placement(city_id, kind, sub_id, gx, gy, 2, 2, gid)
			if bool(plan.get("ok", false)):
				if not require_auto_roads:
					return Vector2i(gx, gy)
				if int(plan.get("auto_road_count", 0)) > 0:
					return Vector2i(gx, gy)
				if fallback.x < 0:
					fallback = Vector2i(gx, gy)
	return fallback


func _run_all() -> void:
	_test_b_key_toolbar_tabs_and_pooling()
	_test_preview_legal_and_illegal_cells()
	_test_place_supply_and_complete_in_place()
	_test_wall_project_and_shipyard_isolation()


func _test_b_key_toolbar_tabs_and_pooling() -> void:
	var gs := GameSession.new()
	gs.start_new_game(42)
	var port_id: String = gs.player_home_port_id()
	UiRegistry.set_session(gs)
	var screen := WorldMapScreen.new()
	root.add_child(screen)
	screen.enter_city_view(port_id)
	var civ: CityInteriorView = screen.get_city_interior()
	var ctrls: Dictionary = civ.get_build_controls()

	_assert_true(not civ.is_build_mode(), "預設進城應處於純觀覽態")
	_assert_true(not (ctrls["toolbar"] as Control).visible, "預設營建工具列應隱藏")

	# 模擬按 B 鍵開啟營建模式
	var ev_b := InputEventKey.new()
	ev_b.keycode = KEY_B
	ev_b.pressed = true
	ev_b.echo = false
	screen._unhandled_input(ev_b)
	_assert_true(civ.is_build_mode(), "按下 B 鍵應進入營建模式")
	_assert_true((ctrls["toolbar"] as Control).visible, "營建模式應展開底部營建工具列")

	# 切換 4 個分頁
	for ti in range(4):
		civ.set_build_tab(ti)
		_assert_eq_int(civ.get_build_tab(), ti, "應可切換至營建分頁 %d" % ti)

	# 檢查 M7-3 工坊卡片節點池化
	civ.set_build_tab(2)
	var ws_cards: Dictionary = ctrls["ws_cards"] as Dictionary
	var saved_ids: Dictionary = {}
	for k_v in ws_cards.keys():
		var k: String = String(k_v)
		saved_ids[k] = ((ws_cards[k] as Dictionary)["btn"] as Node).get_instance_id()
	civ.refresh()
	var ws_cards_after: Dictionary = civ.get_build_controls()["ws_cards"] as Dictionary
	for k_v in saved_ids.keys():
		var k: String = String(k_v)
		_assert_true(ws_cards_after.has(k), "M7-3 池化工坊卡應保留鍵名 %s" % k)
		var new_id: int = ((ws_cards_after[k] as Dictionary)["btn"] as Node).get_instance_id()
		_assert_eq_int(new_id, int(saved_ids[k]), "M7-3 池化工坊卡 %s 不應被銷毀重建" % k)

	# 驗證 Esc 分段退回：先放下手持建築 -> 再退出營建模式
	civ.select_build_item("housing", "")
	var ev_esc := InputEventKey.new()
	ev_esc.keycode = KEY_ESCAPE
	ev_esc.pressed = true
	ev_esc.echo = false
	screen._unhandled_input(ev_esc)
	_assert_true(civ.is_build_mode(), "首次 Esc 應先放下手持建築而非直接退出營建模式")
	screen._unhandled_input(ev_esc)
	_assert_true(not civ.is_build_mode(), "二次 Esc 應退出營建模式回到觀覽態")
	_assert_true(String(screen.view_mode()) == "city", "退出營建模式後仍應留在城內景")

	# 驗證民居彈窗「城內選址」聯動
	var ph_modal = screen.get_player_housing_modal()
	screen.open_exclusive_modal("city_housing", {"city_id": port_id})
	ph_modal.city_build_requested.emit(port_id, "housing", "")
	_assert_true(civ.is_build_mode(), "從民居彈窗點選城內選址應自動切入城內營建模式")
	_assert_eq_int(civ.get_build_tab(), 1, "民居選址聯動應切至本號民居分頁")

	root.remove_child(screen)
	screen.free()


func _test_preview_legal_and_illegal_cells() -> void:
	var gs := GameSession.new()
	gs.start_new_game(42)
	var port_id: String = gs.player_home_port_id()
	var w: World = gs.world()
	# G42-P2：先驗證未達商引／未設商棧前，plan 與 place 門禁判定完全一致（禁止綠框誤導）
	var g = w.city_grid_of(port_id)
	var tpl: Dictionary = g.template
	var pg_pre: RefCounted = w.polity_governance()
	var wh_pre = w.get_player_warehouse(port_id, gs.player_id())
	if wh_pre == null:
		var est_pre: Dictionary = gs.execute_establish_player_warehouse(port_id)
		_assert_true(bool(est_pre.get("ok", false)), "測試開棧應成功")
	gs.execute_dev_grant_player_silver(500000)
	if pg_pre != null and bool(pg_pre.call("enabled")):
		var any_pt: Vector2i = _find_legal_cell(gs, port_id, "housing", "", false)
		_assert_true(any_pt.x < 0, "未達二階商引前，民居 plan_city_building_placement 不應回傳綠框 ok=true")
		var div_pre: int = maxi(1, int(pg_pre.call("divisor_raw")))
		pg_pre.call("record_contribution", port_id, gs.player_account_ref(), 600 * div_pre, "trade_tax")

	# 合法格（優先找會延伸免費道路者）
	var legal_pt: Vector2i = _find_legal_cell(gs, port_id, "housing", "", true)
	_assert_true(legal_pt.x >= 0, "應能找到合法民居空地")
	var p_ok: Dictionary = gs.plan_city_building_placement(port_id, "housing", "", legal_pt.x, legal_pt.y, 2, 2, "")
	_assert_true(bool(p_ok.get("ok", false)), "合法空地預覽應為 ok=true")
	_assert_true(not String(p_ok.get("asset_key", "")).is_empty(), "合法預覽應附帶建築立繪鍵名")
	_assert_true(int(p_ok.get("cash_cost_raw", 0)) > 0, "合法預覽應附帶現金規費")

	# 非法格：水域
	var water_keys: Array = (tpl["water_cells"] as Dictionary).keys()
	_assert_true(not water_keys.is_empty(), "模板應含水域格")
	var wk: int = int(water_keys[0])
	var p_water: Dictionary = gs.plan_city_building_placement(port_id, "housing", "", wk & 0xFFFF, wk >> 16, 2, 2, "")
	_assert_true(not bool(p_water.get("ok", false)), "水域格預覽應拒絕")
	_assert_true(String(p_water.get("error_zh", "")) == "水域禁建", "水域格錯誤中文應為水域禁建")

	# 非法格：中央廣場保留區
	var plaza_pts: Array = tpl["plaza_pts"] as Array
	var pp: Array = plaza_pts[0]
	var p_plaza: Dictionary = gs.plan_city_building_placement(port_id, "housing", "", int(pp[0]), int(pp[1]), 2, 2, "")
	_assert_true(not bool(p_plaza.get("ok", false)), "中央廣場保留區預覽應拒絕")
	_assert_true(String(p_plaza.get("error_zh", "")) == "官街廣場保留", "廣場錯誤中文應為官街廣場保留")

	# 非法格：城垣預留走廊
	var wall_keys: Array = (tpl["wall_inner"] as Dictionary).keys()
	_assert_true(not wall_keys.is_empty(), "模板應含城垣走廊格")
	var wallk: int = int(wall_keys[0])
	var p_wall: Dictionary = gs.plan_city_building_placement(port_id, "housing", "", wallk & 0xFFFF, wallk >> 16, 2, 2, "")
	_assert_true(not bool(p_wall.get("ok", false)), "城垣走廊預覽應拒絕")
	_assert_true(not String(p_wall.get("error_zh", "")).is_empty(), "城垣走廊應回傳簡短中文拒絕原因")


func _test_place_supply_and_complete_in_place() -> void:
	var gs := GameSession.new()
	gs.start_new_game(42)
	var port_id: String = gs.player_home_port_id()
	var w: World = gs.world()
	var g = w.city_grid_of(port_id)
	var qs: int = gs.qty_scale()

	# 確保開局本港有足夠本號商棧庫存與現金供測試補料（使用正規股東注資與測試倉儲）
	var wh = w.get_player_warehouse(port_id, gs.player_id())
	if wh == null:
		var est_wh: Dictionary = gs.execute_establish_player_warehouse(port_id)
		_assert_true(bool(est_wh.get("ok", false)), "測試開棧應成功")
		wh = w.get_player_warehouse(port_id, gs.player_id())
	gs.execute_dev_grant_player_silver(500000)

	# 若啟用政權商引門檻，先驗證未達二階 plan 與 place 皆拒絕（無綠框誤導），再注入合規測試商稅貢獻以實測定點落位
	var pg_t: RefCounted = w.polity_governance()
	if pg_t != null and bool(pg_t.call("enabled")):
		var blocked_pt: Vector2i = _find_legal_cell(gs, port_id, "housing", "", false)
		_assert_true(blocked_pt.x < 0, "未達二階商引前不應有任何民居 plan 回傳綠框 ok=true")
		var div_t: int = maxi(1, int(pg_t.call("divisor_raw")))
		pg_t.call("record_contribution", port_id, gs.player_account_ref(), 600 * div_t, "trade_tax")
	var h_pt: Vector2i = _find_legal_cell(gs, port_id, "housing", "", true)
	_assert_true(h_pt.x >= 0, "應有合法民居落位點")

	# 測試定點下單民居
	var silver_before: int = gs.player_silver_raw()
	var h_res: Dictionary = gs.place_city_building_at(port_id, "housing", "", h_pt.x, h_pt.y)
	_assert_true(bool(h_res.get("ok", false)), "定點落位民居應成功：%s" % str(h_res))
	if not bool(h_res.get("ok", false)):
		return
	var h_pid: String = String(h_res.get("project_id", ""))
	var h_site_id: String = "site_%s" % h_pid
	_assert_true(g.buildings.has(h_site_id), "民居工地竹棚應立即出現於棋盤")
	if not g.buildings.has(h_site_id):
		return
	var h_site_b: Dictionary = g.buildings[h_site_id]
	_assert_eq_int(int(h_site_b["gx"]), h_pt.x, "竹棚 gx 必須精準位於指定格")
	_assert_eq_int(int(h_site_b["gy"]), h_pt.y, "竹棚 gy 必須精準位於指定格")
	_assert_true(gs.player_silver_raw() < silver_before, "定點下單民居應扣除現金規費")

	# 驗證免費自動延伸道路已鋪設
	for rc_v in (h_res.get("auto_road_cells", []) as Array):
		var rc: Dictionary = rc_v
		var rk: int = (int(rc["gy"]) << 16) | (int(rc["gx"]) & 0xFFFF)
		_assert_true(g.roads.has(rk), "免費延伸道路應已真實寫入棋盤")

	# 透過合法市場購買缺口建材存入本港商棧，測試直點竹棚工地免稅補料
	var info_before: Dictionary = gs.inspect_city_construction_site(port_id, h_site_id)
	_assert_true(bool(info_before.get("ok", false)), "應可查詢竹棚工地詳情")
	var sim = w.get_city(port_id)
	var mkt = sim.market()
	for m_v in (info_before.get("materials", []) as Array):
		var md: Dictionary = m_v
		var gid: String = String(md["good_id"])
		var short_q: int = int(md["shortfall_raw"])
		if short_q > 0:
			var buy_q: int = mini(short_q, mkt.max_buyable_quantity(gid))
			var buy_units: int = int(buy_q / qs)
			if buy_units > 0:
				var buy_r: Dictionary = gs.execute_warehouse_buy(port_id, gid, buy_units)
				_assert_true(bool(buy_r.get("ok", false)), "自市場購料入商棧應成功：%s" % gid)

	# 打開工地浮卡並執行商棧免稅直供
	var civ := CityInteriorView.new()
	root.add_child(civ)
	civ.setup(gs, UiRegistry.get_assets(), UiRegistry.get_theme_builder())
	civ.open_city(port_id)
	var card_info: Dictionary = civ.open_site_card(h_site_id)
	_assert_true(bool(card_info.get("ok", false)), "開啟竹棚工地卡應成功")
	_assert_true((civ.get_build_controls()["site_card"] as Control).visible, "工地卡應為可見")
	var wh_pre_total: int = 0
	for m_v in (card_info.get("materials", []) as Array):
		wh_pre_total += wh.quantity_of(String((m_v as Dictionary)["good_id"]))
	if wh_pre_total > 0 and bool(card_info.get("can_supply_warehouse", false)):
		var sup_r: Dictionary = gs.supply_city_construction_site(port_id, h_site_id, "warehouse")
		_assert_true(bool(sup_r.get("ok", false)), "商棧免稅直供補料應成功：%s" % str(sup_r))
		var wh_post_total: int = 0
		for m_v in (card_info.get("materials", []) as Array):
			wh_post_total += wh.quantity_of(String((m_v as Dictionary)["good_id"]))
		_assert_true(wh_post_total < wh_pre_total, "商棧庫存應精準扣減")

	# 測試定點下單本港特產工坊
	var cat: Dictionary = gs.city_build_catalog_for_port(port_id)
	var ws_list: Array = cat.get("workshops", []) as Array
	_assert_true(not ws_list.is_empty(), "母港應有可興建特產工坊")
	if not ws_list.is_empty():
		var ws_gid: String = String((ws_list[0] as Dictionary)["good_id"])
		var w_pt: Vector2i = _find_legal_cell(gs, port_id, "workshop", ws_gid, false)
		_assert_true(w_pt.x >= 0, "應能找到合法工坊空地")
		var w_res: Dictionary = gs.place_city_building_at(port_id, "workshop", ws_gid, w_pt.x, w_pt.y)
		_assert_true(bool(w_res.get("ok", false)), "定點落位工坊應成功：%s" % str(w_res))
		var w_site_id: String = "site_%s" % String(w_res.get("project_id", ""))
		_assert_true(g.buildings.has(w_site_id), "工坊竹棚工地應立即出現於棋盤")
		_assert_eq_int(int(g.buildings[w_site_id]["gx"]), w_pt.x, "工坊竹棚 gx 必須精準位於指定格")

	# 驗證非法落位不扣錢
	var s_check: int = gs.player_silver_raw()
	var w_keys: Array = (g.template["water_cells"] as Dictionary).keys()
	var bad_wk: int = int(w_keys[0])
	var bad_r: Dictionary = gs.place_city_building_at(port_id, "housing", "", bad_wk & 0xFFFF, bad_wk >> 16)
	_assert_true(not bool(bad_r.get("ok", false)), "非法水域落位必須拒絕")
	_assert_eq_int(gs.player_silver_raw(), s_check, "非法落位不得扣除任何現金")

	# 驗證世界五大守恆紅線誤差為 0 raw
	var integ: Dictionary = WorldSave.verify_world_integrity(w)
	_assert_true(bool(integ.get("ok", false)), "定點營建與補料後五大守恆必須 0 raw：%s" % str(integ.get("errors", [])))

	# 推進天數驗證工地原址轉為正式建築（透過直接完成工單模擬）
	var h_target_id: String = String(h_site_b.get("target_sub_id", ""))
	if not h_target_id.is_empty():
		var done_b: Dictionary = g.complete_construction_site(h_pid, h_target_id)
		_assert_eq_int(int(done_b["gx"]), h_pt.x, "原址完工 gx 不可偏移")
		_assert_eq_int(int(done_b["gy"]), h_pt.y, "原址完工 gy 不可偏移")
		_assert_true(String(done_b["kind"]) == "housing", "原址完工型別應轉為 housing")

	root.remove_child(civ)
	civ.free()


func _test_wall_project_and_shipyard_isolation() -> void:
	var gs := GameSession.new()
	gs.start_new_game(42)
	var port_id: String = gs.player_home_port_id()
	var w: World = gs.world()
	gs.execute_dev_grant_player_silver(500000)

	# 確認造船塢分頁三嚴格維持 3 項核心港務工程
	var sy_proj: Dictionary = w.inspect_port_projects(port_id)
	_assert_eq_int((sy_proj.get("projects", []) as Array).size(), 3, "造船塢預設 inspect_port_projects 必須嚴格維持 3 項")
	var sy_ui: Dictionary = gs.build_port_projects_ui_data(port_id)
	_assert_eq_int((sy_ui.get("projects", []) as Array).size(), 3, "造船塢 UI 資料必須嚴格維持 3 項")

	# 確認城防築城獨立門面回傳 2 項城牆工程
	var wall_ui: Dictionary = gs.inspect_city_wall_projects(port_id)
	_assert_true(bool(wall_ui.get("ok", false)), "城防築城查詢應成功")
	var w_cards: Array = wall_ui.get("projects", []) as Array
	_assert_eq_int(w_cards.size(), 2, "城防築城應獨立呈現 2 項城牆工程")
	var found_inner: bool = false
	for wc_v in w_cards:
		if String((wc_v as Dictionary).get("project_type", "")) == "wall_to_inner":
			found_inner = true
	_assert_true(found_inner, "城防築城應包含 wall_to_inner")

	# 若當前港為無牆聚落（如香港），實測立項 wall_to_inner
	var target_city: String = port_id
	if w.city_wall_stage_of(target_city) >= 1:
		for cid_v in w.list_city_ids():
			if w.city_wall_stage_of(String(cid_v)) == 0:
				target_city = String(cid_v)
				break
	var st_r: Dictionary = gs.start_city_wall_project(target_city, "wall_to_inner", false)
	_assert_true(bool(st_r.get("ok", false)), "捐資立項 wall_to_inner 應成功：%s" % str(st_r))

	# 立項後造船塢分頁三依舊只能顯示 3 項！
	var sy_after: Dictionary = w.inspect_port_projects(target_city)
	_assert_eq_int((sy_after.get("projects", []) as Array).size(), 3, "城牆立項後造船塢預設仍必須維持 3 項")
	_assert_eq_int((sy_after.get("active_projects", []) as Array).size(), 0, "城牆立項不得混入造船塢 active_projects")

	# 驗證五大守恆紅線
	var integ: Dictionary = WorldSave.verify_world_integrity(w)
	_assert_true(bool(integ.get("ok", false)), "築城立項後五大守恆必須 0 raw：%s" % str(integ.get("errors", [])))
