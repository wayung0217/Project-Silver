extends SceneTree
## G22 城景 80×40 棋盤擴容、8 席朝陸泊位、連續城牆環線、雙角度旋轉營建、門位 A*（含田字側翼回退）與存讀檔相容無頭煙霧測試。
## 執行：
##   godot --headless --path godot --script res://tests/g22_city_grid_80x40_and_rotation_smoke.gd

const CityGrid = preload("res://core/world/city_grid.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const World = preload("res://core/world/world.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const WorldMapScreen = preload("res://ui/world_map/world_map_screen.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")

var _checks: int = 0
var _failures: PackedStringArray = PackedStringArray()
var _done: bool = false


func _assert_true(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_failures.append(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	_checks += 1
	if actual != expected:
		_failures.append("%s (actual=%d, expected=%d)" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	_checks += 1
	if actual != expected:
		_failures.append("%s (actual='%s', expected='%s')" % [msg, actual, expected])


func _process(_delta: float) -> bool:
	if _done:
		return true
	_done = true
	UIMotion.set_instant_mode(true)
	_run_all()
	if _failures.is_empty():
		print("[PASS] G22 城景 80×40、朝陸泊位、連續牆環、雙向旋轉與門位 A* 煙霧測試通過 (%d checks, 0 failures)" % _checks)
		UiRegistry.clear()
		quit(0)
	else:
		for f in _failures:
			printerr("[FAIL] %s" % f)
		UiRegistry.clear()
		quit(1)
	return true


func _run_all() -> void:
	_test_templates_80x40_berths_and_wall_rings()
	_test_door_facing_astar_flank_fallback_and_auto_facing()
	_test_r_key_rotate_button_and_lineedit_guard()
	_test_facing_saveload_and_legacy_fallback()


func _test_templates_80x40_berths_and_wall_rings() -> void:
	var loaded: Dictionary = CityGrid.CityGridCatalog.load_default()
	_assert_true(bool(loaded.get("ok", false)), "應成功載入 80x40 棋盤模板")
	var cat: CityGrid.CityGridCatalog = loaded["catalog"] as CityGrid.CityGridCatalog
	_assert_eq_int(cat.cols, 74, "棋盤 cols 應為 74")
	_assert_eq_int(cat.rows, 74, "棋盤 rows 應為 74")
	_assert_eq_int(cat.tile_w, 80, "tile_w 應為 80")
	_assert_eq_int(cat.tile_h, 40, "tile_h 應為 40")
	_assert_eq_int(cat.sprite_scale_permille, 625, "sprite_scale_permille 應為 625")

	var expected_headings: Dictionary = {
		"DeepBay_SW": "NE",
		"ShallowRiver_SW": "NE",
		"DeepBay_SE": "NW",
	}
	for tid_v in expected_headings.keys():
		var tid: String = String(tid_v)
		var want_h: String = String(expected_headings[tid])
		var tpl: Dictionary = cat.templates[tid]
		var berths: Array = tpl["moored_ship_berths"] as Array
		_assert_true(berths.size() >= 6 and berths.size() <= 8, "%s 泊位應介於 6..8 席（實測 %d）" % [tid, berths.size()])
		for b_v in berths:
			var b: Dictionary = b_v
			_assert_eq_str(String(b.get("heading", "")), want_h, "%s 泊位 heading 應朝陸地 %s" % [tid, want_h])

		var st := CityGrid.PortCityGridState.new(tid, tpl, CityGrid.WALL_STAGE_OUTER, CityGrid.default_rules())
		for stage in [CityGrid.WALL_STAGE_INNER, CityGrid.WALL_STAGE_OUTER]:
			var ring: Array = st.wall_ring_cells(stage)
			_assert_true(ring.size() >= 50, "%s stage %d 牆環格數應 >= 50" % [tid, stage])
			for i in range(1, ring.size()):
				var prev: Array = ring[i - 1]
				var cur: Array = ring[i]
				var dist: int = absi(int(cur[0]) - int(prev[0])) + absi(int(cur[1]) - int(prev[1]))
				_assert_eq_int(dist, 1, "%s stage %d 牆環第 %d 格應連續" % [tid, stage, i])
			var r0: Array = ring[0]
			var rl: Array = ring[ring.size() - 1]
			_assert_eq_int(st.wall_ring_index_of(stage, int(r0[0]), int(r0[1])), 0, "牆環首格索引應為 0")
			_assert_eq_int(st.wall_ring_index_of(stage, int(rl[0]), int(rl[1])), ring.size() - 1, "牆環末格索引應為 size-1")
			_assert_eq_int(st.wall_ring_index_of(stage, 0, 0), -1, "非牆格索引應為 -1")


func _test_door_facing_astar_flank_fallback_and_auto_facing() -> void:
	var loaded: Dictionary = CityGrid.CityGridCatalog.load_default()
	var cat: CityGrid.CityGridCatalog = loaded["catalog"] as CityGrid.CityGridCatalog
	var tpl: Dictionary = cat.templates["DeepBay_SW"]
	var st := CityGrid.PortCityGridState.new("test_g22", tpl, CityGrid.WALL_STAGE_NONE, CityGrid.default_rules())

	# 1. Explicit SW vs SE front-door A*
	var p_sw: Dictionary = st.plan_building_placement("housing", "", 10, 10, 2, 2, "", "", "SW")
	var p_se: Dictionary = st.plan_building_placement("housing", "", 10, 10, 2, 2, "", "", "SE")
	_assert_true(bool(p_sw["ok"]) and String(p_sw["facing"]) == "SW", "SW 預覽應回傳 facing=SW")
	_assert_true(bool(p_se["ok"]) and String(p_se["facing"]) == "SE", "SE 預覽應回傳 facing=SE")
	var sw_roads: Array = p_sw["auto_road_cells"] as Array
	var se_roads: Array = p_se["auto_road_cells"] as Array
	_assert_true(not sw_roads.is_empty() and not se_roads.is_empty(), "SW/SE 預覽皆應產生 A* 道路")
	var first_sw: Dictionary = sw_roads[0]
	var first_se: Dictionary = se_roads[0]
	_assert_eq_int(int(first_sw["gy"]), 12, "SW 正門道路首格應從南側 gy=12 起鋪")
	_assert_eq_int(int(first_se["gx"]), 12, "SE 正門道路首格應從東側 gx=12 起鋪")

	# 2. 田-shaped occlusion fallback
	var b1: Dictionary = st.place_building("blk_sw", "housing", "", "city", "", 1, 1, 10, 12, 2, 2, "", "SW")
	var b2: Dictionary = st.place_building("blk_se", "housing", "", "city", "", 1, 1, 12, 10, 2, 2, "", "SE")
	_assert_true(not b1.is_empty() and not b2.is_empty(), "前置遮擋屋應成功落位")
	for gx_r in range(8, 15):
		for gy_r in range(8, 15):
			st.roads.erase((gy_r << 16) | (gx_r & 0xFFFF))
	var p_occ: Dictionary = st.plan_building_placement("housing", "", 10, 10, 2, 2, "", "", "SW")
	_assert_true(bool(p_occ["ok"]), "田字遮擋下 plan 應成功")
	var occ_roads: Array = p_occ["auto_road_cells"] as Array
	_assert_true(not occ_roads.is_empty(), "田字遮擋下必須回退側翼鋪路不可放棄")
	var first_occ: Dictionary = occ_roads[0]
	_assert_true(int(first_occ["gy"]) != 12, "田字遮擋回退道路應避開被擋正門邊 gy=12")

	# 3. Deterministic AI auto-facing
	var st2 := CityGrid.PortCityGridState.new("test_auto", tpl, CityGrid.WALL_STAGE_NONE, CityGrid.default_rules())
	_assert_eq_str(st2.choose_auto_facing(26, 44, 2, 2), "SW", "緊鄰南側大道應自動朝 SW")
	_assert_eq_str(st2.choose_auto_facing(40, 26, 2, 2), "SE", "緊鄰東側大道應自動朝 SE")


func _test_r_key_rotate_button_and_lineedit_guard() -> void:
	var gs := GameSession.new()
	gs.start_new_game(42)
	var port_id: String = gs.player_home_port_id()
	UiRegistry.set_session(gs)
	var screen := WorldMapScreen.new()
	root.add_child(screen)
	screen.enter_city_view(port_id)
	var civ: CityInteriorView = screen.get_city_interior()
	var ctrls: Dictionary = civ.get_build_controls()
	_assert_true(ctrls.has("rotate_btn") and ctrls["rotate_btn"] != null, "營建 HUD 應包含轉向按鈕")
	var rbtn: Button = ctrls["rotate_btn"] as Button

	civ.set_build_mode(true)
	civ.select_build_item("housing", "")
	_assert_eq_str(civ.get_build_facing(), "SW", "預設營建朝向應為 SW")
	_assert_eq_str(rbtn.text, "轉向：朝西南", "預設按鈕文案應顯示朝西南")

	var ev_r := InputEventKey.new()
	ev_r.keycode = KEY_R
	ev_r.pressed = true
	ev_r.echo = false
	screen._unhandled_input(ev_r)
	_assert_eq_str(civ.get_build_facing(), "SE", "按 R 鍵應切換為 SE")
	_assert_eq_str(rbtn.text, "轉向：朝東南", "切換後按鈕文案應顯示朝東南")

	# 按下轉向按鈕應切回 SW
	rbtn.pressed.emit()
	_assert_eq_str(civ.get_build_facing(), "SW", "按下轉向按鈕應切回 SW")

	# LineEdit 聚焦時不得誤觸 R 鍵
	var le := LineEdit.new()
	screen.add_child(le)
	le.grab_focus()
	screen._unhandled_input(ev_r)
	_assert_eq_str(civ.get_build_facing(), "SW", "LineEdit 聚焦時按 R 不得切換朝向")
	le.release_focus()
	screen.remove_child(le)
	le.free()

	root.remove_child(screen)
	screen.free()


func _test_facing_saveload_and_legacy_fallback() -> void:
	var gs := GameSession.new()
	gs.start_new_game(42)
	var w: World = gs.world()
	var g = w.city_grid_of("hongkong")
	var placed: Dictionary = g.place_construction_site("g22_j1", "housing", "g22_h1", gs.player_id(), "", 1, 1, 10, 10, 2, 2, "SE")
	_assert_true(not placed.is_empty(), "SE 工地應成功落位")
	_assert_eq_str(String(placed["facing"]), "SE", "工地應記錄 facing=SE")
	var done: Dictionary = g.complete_construction_site("g22_j1", "g22_h1")
	_assert_eq_str(String(done["facing"]), "SE", "原址完工應繼承 facing=SE")

	var exp_res: Dictionary = WorldSave.export_world_save(gs.built_payload(), {"seed": 42})
	_assert_true(bool(exp_res.get("ok", false)), "存檔匯出應成功")
	var load_res: Dictionary = WorldSave.load_world_from_json(String(exp_res["json_text"]))
	_assert_true(bool(load_res.get("ok", false)), "存檔還原應成功")
	var w2: World = (load_res["built"] as Dictionary)["world"]
	_assert_eq_str(String(w2.city_grid_of("hongkong").buildings["g22_h1"]["facing"]), "SE", "讀檔後應保留 facing=SE")

	# 移除 facing 欄位模擬舊版 v1/v2 存檔
	var sd: Dictionary = (exp_res["save_dict"] as Dictionary).duplicate(true)
	var cg: Dictionary = (sd["world_state"] as Dictionary)["city_grids"] as Dictionary
	var hk_cg: Dictionary = cg["hongkong"] as Dictionary
	for bd_v in (hk_cg["buildings"] as Array):
		(bd_v as Dictionary).erase("facing")
	var leg_res: Dictionary = WorldSave.load_world_from_save_dict(sd)
	_assert_true(bool(leg_res.get("ok", false)), "舊存檔移除 facing 後應無損讀取")
	var wl: World = (leg_res["built"] as Dictionary)["world"]
	_assert_eq_str(String(wl.city_grid_of("hongkong").buildings["g22_h1"]["facing"]), "SW", "舊存檔無 facing 時應預設回退 SW")
