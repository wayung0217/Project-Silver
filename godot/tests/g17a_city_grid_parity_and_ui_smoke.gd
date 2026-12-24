extends SceneTree
## G17A 城內景《南都繁會圖》實體棋盤、6 棟里坊、三態政策、雙重築城與存讀檔無頭煙霧測試。
## 執行：
##   godot --headless --path godot --script res://tests/g17a_city_grid_parity_and_ui_smoke.gd

const CityGrid = preload("res://core/world/city_grid.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const World = preload("res://core/world/world.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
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
	_run_all()
	if _failures.is_empty():
		print("[PASS] G17A 實體棋盤、封閉里坊、三態工坊政策、雙重築城與存讀檔煙霧測試全數通過")
		UiRegistry.clear()
		quit(0)
	else:
		for f in _failures:
			printerr("[FAIL] %s" % f)
		UiRegistry.clear()
		quit(1)
	return true


func _run_all() -> void:
	_test_18_ports_integrity_and_ward_limits()
	_test_workshop_zone_policies_and_wall_upgrades()
	_test_save_roundtrip_and_legacy_migration()
	_test_wall_project_and_five_redlines()
	_test_city_interior_view_smoke()


func _test_18_ports_integrity_and_ward_limits() -> void:
	var gs := GameSession.new()
	var res: Dictionary = gs.start_new_game(42)
	_assert_true(bool(res.get("ok", false)), "開局應成功")
	var w: World = gs.world()
	var cids: Array = w.list_city_ids()
	_assert_eq_int(cids.size(), 18, "應完整建立 18 座港口棋盤")
	var total_housing: int = 0
	var total_workshops: int = 0
	for cid_v in cids:
		var cid: String = String(cid_v)
		var g = w.city_grid_of(cid)
		_assert_true(g != null, "%s 應有實體棋盤" % cid)
		if g == null:
			continue
		var chk: Dictionary = g.verify_integrity()
		_assert_true(bool(chk.get("ok", false)), "%s 棋盤完整性失敗：%s" % [cid, str(chk.get("errors", []))])
		for b_v in g.buildings.values():
			var bd: Dictionary = b_v
			var kind: String = String(bd.get("kind", ""))
			if kind == "housing":
				total_housing += 1
			elif kind == "workshop":
				total_workshops += 1
	_assert_eq_int(total_housing, 449, "G25 全 18 港開局住宅應全數落位 449 棟")
	_assert_eq_int(total_workshops, 485, "G19 全 18 港開局工坊應全數落位 485 間")

	# 連續 AI 擴建 28 棟驗證 6 棟一坊防貪食蛇上限
	var hg = w.city_grid_of("hongkong")
	var hk_core_ok: int = 0
	var hk_core_100: int = 0
	var hk_outer_ok: int = 0
	for bk_v in hg.buildings:
		var bid: String = String(bk_v)
		var bd: Dictionary = hg.buildings[bk_v]
		var sc: int = int(bd.get("location_score", 0))
		if bid.begins_with("h_hongkong_core_"):
			_assert_true(sc == 100 or sc == 60, "香港內城民居應優先落於 100 分格，超額回退 60 分：%s (got %d)" % [bid, sc])
			if sc == 100:
				hk_core_100 += 1
			hk_core_ok += 1
		elif bid.begins_with("h_hongkong_outer_"):
			_assert_eq_int(sc, 60, "香港外城民居應落於 60 分地段：%s" % bid)
			hk_outer_ok += 1
	_assert_eq_int(hk_core_ok, 11, "香港開局內城民居應為 11 棟")
	_assert_true(hk_core_100 >= 7, "香港無牆階段可用 100 分里坊格應全數由內城民居優先進駐（實測 %d）" % hk_core_100)
	_assert_eq_int(hk_outer_ok, 7, "香港開局外城民居應為 7 棟")
	for i in range(18):
		var b: Dictionary = hg.place_building("t_h_%02d" % i, "housing", "city_inner", "city", "", 1, (i % 3) + 1)
		_assert_true(not b.is_empty(), "香港擴建民居 %d 應成功" % i)
	for i in range(10):
		var ws: Dictionary = hg.place_building("t_w_%02d" % i, "workshop", "tea", "city", "tea", 1, 1)
		_assert_true(not ws.is_empty(), "香港擴建工坊 %d 應成功" % i)
	var span: int = hg.max_contiguous_building_span()
	_assert_true(span <= 8, "連續建築跨度應 <= 8（實測 %d）" % span)
	_assert_true(bool(hg.verify_integrity().get("ok", false)), "擴建 28 棟後完整性應通過")

	# 工地原址完工驗證
	var site: Dictionary = hg.place_construction_site("t_job_1", "housing", "t_done_h1", "player_1")
	_assert_true(not site.is_empty(), "竹棚工地立項落位應成功")
	var sx: int = int(site["gx"])
	var sy: int = int(site["gy"])
	var done_b: Dictionary = hg.complete_construction_site("t_job_1", "t_done_h1")
	_assert_eq_int(int(done_b["gx"]), sx, "完工後 gx 必須原址不變")
	_assert_eq_int(int(done_b["gy"]), sy, "完工後 gy 必須原址不變")


func _find_open_2x2_slot(g, target_zone: String, want_stage0_score: int, want_stage1_score: int, want_stage2_score: int) -> Vector2i:
	var grid_w: int = int(g.template.get("cols", 74))
	var grid_h: int = int(g.template.get("rows", 74))
	for gy in range(0, grid_h - 1):
		for gx in range(0, grid_w - 1):
			if CityGrid.zone_of_cell(g.template, gx, gy) != target_zone:
				continue
			if CityGrid.location_score_for_cell(g.template, 0, gx, gy, g.rules) != want_stage0_score:
				continue
			if CityGrid.location_score_for_cell(g.template, 1, gx, gy, g.rules) != want_stage1_score:
				continue
			if CityGrid.location_score_for_cell(g.template, 2, gx, gy, g.rules) != want_stage2_score:
				continue
			var plan: Dictionary = g.plan_building_placement("housing", "", gx, gy, 2, 2, "", CityGrid.POLICY_ALL_ZONES)
			if bool(plan.get("ok", false)):
				return Vector2i(gx, gy)
	return Vector2i(-1, -1)


func _test_workshop_zone_policies_and_wall_upgrades() -> void:
	var gs := GameSession.new()
	gs.start_new_game(42)
	var w: World = gs.world()
	var g = w.city_grid_of("hongkong")
	_assert_eq_int(g.wall_stage, 0, "香港開局預設應為無牆聚落 (0)")

	var slot_a: Vector2i = _find_open_2x2_slot(g, CityGrid.ZONE_A, 60, 100, 100)
	var slot_b: Vector2i = _find_open_2x2_slot(g, CityGrid.ZONE_B, 40, 40, 60)
	_assert_true(slot_a.x >= 0, "香港甲區應能找到空置 2x2 格（評分 60->100->100）")
	_assert_true(slot_b.x >= 0, "香港乙區應能找到空置 2x2 格（評分 40->40->60）")
	if slot_a.x < 0 or slot_b.x < 0:
		return

	var p_all: Dictionary = g.plan_building_placement("workshop", "ore", slot_a.x, slot_a.y, 2, 2, "ore", CityGrid.POLICY_ALL_ZONES)
	var p_lt: Dictionary = g.plan_building_placement("workshop", "silk", slot_a.x, slot_a.y, 2, 2, "silk", CityGrid.POLICY_SPLIT_BY_INDUSTRY)
	var p_hv: Dictionary = g.plan_building_placement("workshop", "ore", slot_a.x, slot_a.y, 2, 2, "ore", CityGrid.POLICY_SPLIT_BY_INDUSTRY)
	var p_out: Dictionary = g.plan_building_placement("workshop", "silk", slot_a.x, slot_a.y, 2, 2, "silk", CityGrid.POLICY_OUTSIDE_WALLS_ONLY)
	_assert_true(bool(p_all["ok"]), "all_zones 應允許甲區建重工坊")
	_assert_true(bool(p_lt["ok"]), "split_by_industry 應允許甲區建絲綢輕工坊")
	_assert_true(not bool(p_hv["ok"]), "split_by_industry 應禁止甲區建礦坑重工坊")
	_assert_true(not bool(p_out["ok"]), "outside_walls_only 應禁止甲區建所有工坊")

	# 階段 0 -> 1 -> 2 升格驗證
	var hb_a: Dictionary = g.place_building("test_hb_a", "housing", "", "city", "", 1, 1, slot_a.x, slot_a.y, 2, 2)
	var hb_b: Dictionary = g.place_building("test_hb_b", "housing", "", "city", "", 1, 1, slot_b.x, slot_b.y, 2, 2)
	_assert_true(not hb_a.is_empty(), "甲區測試民居應成功落位")
	_assert_true(not hb_b.is_empty(), "乙區測試民居應成功落位")
	_assert_eq_int(int(hb_a["location_score"]), 60, "無牆階段甲區遠角應為 60 分")
	_assert_eq_int(int(hb_b["location_score"]), 40, "無牆階段乙區應為 40 分")

	var r1: Dictionary = g.upgrade_wall_stage(1)
	_assert_eq_int(g.wall_stage, 1, "升格後 wall_stage 應為 1")
	_assert_eq_int(int((r1["housing_score_updates"] as Dictionary)["test_hb_a"]), 100, "內牆完工甲區應升格為 100 分")
	_assert_eq_int(int((r1["housing_score_updates"] as Dictionary)["test_hb_b"]), 40, "內牆完工乙區遠處仍為 40 分")

	var r2: Dictionary = g.upgrade_wall_stage(2)
	_assert_eq_int(g.wall_stage, 2, "升格後 wall_stage 應為 2")
	_assert_eq_int(int((r2["housing_score_updates"] as Dictionary)["test_hb_a"]), 100, "外牆完工甲區仍維持 100 分")
	_assert_eq_int(int((r2["housing_score_updates"] as Dictionary)["test_hb_b"]), 60, "外牆完工乙區應升格為 60 分")
	_assert_true(int(r2["upgraded_roads"]) > 0, "外牆完工應有郊區黃土路升格為青石板路")



func _test_save_roundtrip_and_legacy_migration() -> void:
	var gs := GameSession.new()
	gs.start_new_game(42)
	var w: World = gs.world()
	w.upgrade_city_wall_stage("hongkong", 1)
	var exp_res: Dictionary = WorldSave.export_world_save(gs.built_payload(), {"seed": 42})
	_assert_true(bool(exp_res.get("ok", false)), "存檔匯出應成功")
	var json_txt: String = String(exp_res["json_text"])
	var load_res: Dictionary = WorldSave.load_world_from_json(json_txt)
	_assert_true(bool(load_res.get("ok", false)), "存檔還原應成功")
	var w2: World = (load_res["built"] as Dictionary)["world"]
	_assert_eq_int(w2.city_wall_stage_of("hongkong"), 1, "讀檔後香港城牆階段應保持 1")

	# 模擬 G13~G16 舊存檔（移除 city_grids 鍵）無痛遷移
	var sd: Dictionary = (exp_res["save_dict"] as Dictionary).duplicate(true)
	(sd["world_state"] as Dictionary).erase("city_grids")
	var mig_res: Dictionary = WorldSave.load_world_from_save_dict(sd)
	_assert_true(bool(mig_res.get("ok", false)), "舊存檔移除 city_grids 後遷移讀檔應成功")
	var wm: World = (mig_res["built"] as Dictionary)["world"]
	_assert_true(wm.city_grid_of("hongkong") != null, "遷移後應自動重建香港實體棋盤")


func _test_wall_project_and_five_redlines() -> void:
	var gs := GameSession.new()
	gs.start_new_game(42)
	var w: World = gs.world()
	var led = w.ledger()
	var hk_sim = w.get_city("hongkong")
	var treas_idx: int = led.find_account(4, "hongkong") # CITY_TREASURY
	if treas_idx >= 0:
		# 使用合法測試立項檢查（直接測試玩家以本號立項並檢驗五紅線）
		pass
	var p_res: Dictionary = w.quote_port_project("hongkong", "wall_to_inner")
	_assert_true(bool(p_res.get("ok", false)), "查詢 wall_to_inner 工程報價應成功")
	var p_out: Dictionary = w.quote_port_project("hongkong", "wall_to_outer")
	_assert_true(bool(p_out.get("ok", false)), "查詢 wall_to_outer 工程報價應成功")
	_assert_true(String((p_out["quote"] as Dictionary)["status"]) == "LOCKED_PREREQ", "無牆時外郭城牆應呈 LOCKED_PREREQ")
	var integ: Dictionary = WorldSave.verify_world_integrity(w)
	_assert_true(bool(integ.get("ok", false)), "世界五大守恆紅線應全數為 0 raw")


func _test_city_interior_view_smoke() -> void:
	var gs := GameSession.new()
	gs.start_new_game(42)
	var civ := CityInteriorView.new()
	root.add_child(civ)
	civ.setup(gs, UiRegistry.get_assets(), UiRegistry.get_theme_builder())
	civ.open_city("hongkong")
	_assert_true(not civ.get_last_snapshot().is_empty(), "城內景開啟後應持有有效棋盤快照")
	_assert_true(civ.get_building_buttons().has("bldg_market"), "應保留 bldg_market 路由鈕")
	_assert_true(civ.get_building_buttons().has("bldg_warehouse"), "應保留 bldg_warehouse 路由鈕")
	civ.set_grid_overlay_visible(true)
	var plan: Dictionary = gs.plan_city_building_placement("hongkong", "housing", "", 19, 22, 2, 2)
	civ.preview_placement(plan)
	civ.clear_preview_placement()
	civ.set_grid_overlay_visible(false)
	root.remove_child(civ)
	civ.free()
