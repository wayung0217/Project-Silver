extends SceneTree
## G23 城景生命力動態、4 鄰格道路自動拼接、逐段築城竹棚架前鋒、碼頭真實 NPC 商船（三級迷霧）、
## 水墨動態水體／微風 Shader、行走市民物件池與煙囪淡煙掛點無頭煙霧測試。
## 執行：
##   godot --headless --path godot --script res://tests/g23_city_interior_visuals_and_life_smoke.gd

const Fleet = preload("res://core/shipping/fleet.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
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
		print("[PASS] G23 城景視覺與生命力動態煙霧測試通過 (%d checks, 0 failures)" % _checks)
		UiRegistry.clear()
		quit(0)
	else:
		for f in _failures:
			printerr("[FAIL] %s" % f)
		UiRegistry.clear()
		quit(1)
	return true


func _run_all() -> void:
	_test_road_bitmask_autotile_both_styles()
	_test_progressive_wall_ring_states()
	_test_vfx_json_strict_int_and_assets()
	_test_live_city_npc_ships_fog_and_life_layers()


func _test_road_bitmask_autotile_both_styles() -> void:
	for style in ["bluestone", "suburb"]:
		var prefix: String = "City_Ming_Infra_Road_Bluestone" if style == "bluestone" else "City_Ming_Infra_Road_Suburb"
		for mask in range(16):
			var spec: Dictionary = CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, mask)
			var key: String = String(spec.get("key", ""))
			var rot_s: int = int(spec.get("rot_steps", -1))
			_assert_true(not key.is_empty(), "%s mask=%d 必須回傳貼圖鍵名" % [style, mask])
			_assert_true("Plaza_Stone" not in key, "%s mask=%d 嚴禁退回廣場磚充數" % [style, mask])
			_assert_true(key.begins_with(prefix), "%s mask=%d 必須維持道路風格一致" % [style, mask])
			_assert_eq_int(rot_s, 0, "%s mask=%d G25 嚴禁旋轉剪切（rot_steps 必須為 0）" % [style, mask])

		# 精確拓撲驗證：零剪切無損 flip_h 映射（TD-03 未入庫北/西向磚回退 Cross_1x1）
		_assert_eq_str(String(CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, 15)["key"]), "%s_Cross_1x1" % prefix, "%s 十字路口映射" % style)
		_assert_eq_str(String(CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, 14)["key"]), "%s_TJunc_1x1" % prefix, "%s 丁字路口 mask=14" % style)
		_assert_eq_int(1 if bool(CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, 14)["flip_h"]) else 0, 0, "%s 丁字路口 mask=14 不翻轉" % style)
		_assert_eq_str(String(CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, 7)["key"]), "%s_TJunc_1x1" % prefix, "%s 丁字路口 mask=7" % style)
		_assert_eq_int(1 if bool(CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, 7)["flip_h"]) else 0, 1, "%s 丁字路口 mask=7 水平鏡像" % style)
		_assert_eq_str(String(CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, 6)["key"]), "%s_Corner_1x1" % prefix, "%s 轉角 mask=6" % style)
		for fb_mask in [11, 13, 9, 12, 3]:
			var fb_spec: Dictionary = CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, fb_mask)
			_assert_eq_str(String(fb_spec["key"]), "%s_Cross_1x1" % prefix, "%s TD-03 mask=%d 無損回退 Cross_1x1" % [style, fb_mask])
			_assert_eq_int(1 if bool(fb_spec["flip_h"]) else 0, 0, "%s TD-03 mask=%d 不翻轉" % [style, fb_mask])
		_assert_eq_str(String(CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, 5)["key"]), "%s_1x1" % prefix, "%s SW-NE 直路" % style)
		_assert_eq_int(1 if bool(CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, 5)["flip_h"]) else 0, 0, "%s SW-NE 不翻轉" % style)
		_assert_eq_str(String(CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, 10)["key"]), "%s_1x1" % prefix, "%s NW-SE 直路" % style)
		_assert_eq_int(1 if bool(CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, 10)["flip_h"]) else 0, 1, "%s NW-SE 水平翻轉" % style)


func _test_progressive_wall_ring_states() -> void:
	# 進度換算純整數測試：0%、備料半滿、施工中 45%、完工 100%
	_assert_eq_int(GameSession.compute_wall_project_progress_permille({}), 0, "空工程進度為 0")
	_assert_eq_int(GameSession.compute_wall_project_progress_permille({
		"status": "GATHERING_MATERIALS",
		"required_raw": {"timber": 100, "bricks": 100},
		"received_raw": {"timber": 50, "bricks": 50},
	}), 175, "備料一半應換算 175‰")
	_assert_eq_int(GameSession.compute_wall_project_progress_permille({
		"status": "BUILDING",
		"build_days": 20,
		"remaining_build_days": 17,
	}), 447, "施工 3/20 日應換算約 447‰")
	_assert_eq_int(GameSession.compute_wall_project_progress_permille({"status": "COMPLETED"}), 1000, "竣工應為 1000‰")

	# 環線分段狀態驗證：0% / 45% / 100%（施工前鋒 2..4 格）
	var s0: Dictionary = CityInteriorView.CityWorldCanvas.compute_wall_ring_segment_states(82, 0, 3)
	_assert_eq_int(int(s0["built_count"]), 0, "0% 已完工段數為 0")
	_assert_eq_int(int(s0["vanguard_end"]) - int(s0["built_count"]), 3, "0% 竹棚施工前鋒應為 3 格")

	var s45: Dictionary = CityInteriorView.CityWorldCanvas.compute_wall_ring_segment_states(82, 450, 3)
	_assert_eq_int(int(s45["built_count"]), 36, "45% 82 格環線已完工段數為 36")
	var van45: int = int(s45["vanguard_end"]) - int(s45["built_count"])
	_assert_true(van45 >= 2 and van45 <= 4, "45% 竹棚施工前鋒應介於 2..4 格")

	var s100: Dictionary = CityInteriorView.CityWorldCanvas.compute_wall_ring_segment_states(82, 1000, 3)
	_assert_eq_int(int(s100["built_count"]), 82, "100% 全環完工")
	_assert_eq_int(int(s100["vanguard_end"]), 82, "100% 無剩餘竹棚施工前鋒")


func _test_vfx_json_strict_int_and_assets() -> void:
	var f: FileAccess = FileAccess.open("res://ui/config/city_interior_vfx.json", FileAccess.READ)
	_assert_true(f != null, "city_interior_vfx.json 應存在")
	if f == null:
		return
	var txt: String = f.get_as_text()
	f.close()
	var parsed: Dictionary = StrictJson.parse(txt, false)
	_assert_true(bool(parsed.get("ok", false)), "city_interior_vfx.json 必過嚴格零浮點 JSON 解析")
	var cfg: Dictionary = parsed.get("value", {}) as Dictionary
	var em: Dictionary = (cfg.get("smoke", {}) as Dictionary).get("emitters_by_asset_key", {}) as Dictionary
	_assert_true(em.size() >= 8, "煙囪掛點表應涵蓋窯火與爐灶建築（>= 8 項）")
	for k in ["City_Ming_Wks_T3_Porcelain_2x2", "City_Ming_Wks_T2_Tool_2x2", "City_Ming_Wks_T2_Weapons_2x2", "City_Ming_Wks_T3_Cannons_2x2", "City_Ming_Wks_T2_Wine_2x2", "City_Ming_Wks_T2_Sugar_2x2", "City_Ming_Wks_T1_Salt_2x2", "City_Ming_Core_Tavern_2x2"]:
		_assert_true(em.has(k), "煙囪掛點表缺漏：%s" % k)


func _test_live_city_npc_ships_fog_and_life_layers() -> void:
	var AssetProvider = preload("res://ui/services/asset_provider.gd")
	var session := GameSession.new()
	session.start_new_game(42)
	_assert_true(session.is_ready(), "開局會話應就緒")
	UiRegistry.set_session(session)
	var world = session.world()
	var home_port: String = session.player_home_port_id()

	# 驗證預推 5 張 UI PNG 已可透過 AssetProvider 讀取
	var screen := WorldMapScreen.new()
	root.add_child(screen)
	var assets = AssetProvider.new()
	for ukey in ["UI_Naval_WhiteFlag", "UI_Icon_Captain", "UI_Icon_Crew_Rookie", "UI_Icon_Crew_Veteran", "UI_Icon_Crew_Elite"]:
		_assert_true(assets.get_texture(ukey) != null, "新入冊 UI 貼圖應可載入：%s" % ukey)

	# 找一艘真實 NPC 商船，若本港目前沒有停泊 NPC 船隊則推進幾天或檢視某個有 NPC 的港口
	var trader_t: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var test_npc_fleet: Fleet.FleetInstance = null
	var test_fog_port: String = ""
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS]) == trader_t and fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null:
			var pid: String = String(fl.current_port_id)
			if pid != home_port and session.docked_player_fleets_at(pid).is_empty() and not world.has_player_warehouse(pid, session.player_id()):
				test_npc_fleet = fl
				test_fog_port = pid
				break

	# 三級戰爭迷霧斷言：無駐船無商棧之外港不得回傳 NPC 商船清單
	if not test_fog_port.is_empty():
		_assert_eq_int(session.docked_npc_fleets_at(test_fog_port).size(), 0, "迷霧外港不得外洩停泊 NPC 商船")

	# 推進至有 NPC 商船停泊於 home_port，或使用 test_npc_fleet 所在港暫時驗證（不改核心規則）
	var live_port: String = home_port
	var npc_at_home: Array = session.docked_npc_fleets_at(home_port)
	var check_npc: Fleet.FleetInstance = npc_at_home[0] if not npc_at_home.is_empty() else test_npc_fleet
	if npc_at_home.is_empty() and test_npc_fleet != null:
		live_port = test_fog_port
		# 透過正常查詢前確認我們已驗證迷霧為 0；此處僅針對摘要欄位格式進行驗證
		var sm_direct: Dictionary = session.public_npc_fleet_summary(test_npc_fleet)
		_assert_true(sm_direct.has("trader_name_zh"), "NPC 摘要必含公開商號名")
		_assert_true(sm_direct.has("flagship_name_zh"), "NPC 摘要必含旗艦淨船名")
		_assert_true("(" not in String(sm_direct["flagship_name_zh"]) and "（" not in String(sm_direct["flagship_name_zh"]), "旗艦船名不得含括號後綴")
		_assert_true(not sm_direct.has("cargo") and not sm_direct.has("cash") and not sm_direct.has("silver"), "NPC 摘要嚴禁外洩貨艙明細或庫銀")
		live_port = home_port

	# 進入本港城景並放置窯火工坊以驗證煙囪淡煙與微風 Shader
	var g_home = world.city_grid_of(home_port)
	if g_home != null:
		g_home.place_building("g23_smoke_kiln", "workshop", "city_porcelain", "city", "porcelain", 2, 1)
		g_home.place_building("g23_breeze_cloth", "workshop", "city_cloth", "city", "cloth", 2, 1)

	screen.enter_city_view(live_port)
	var civ: CityInteriorView = screen.get_city_interior()
	civ.refresh()

	# 驗證動態水體 Shader、微風 Shader、市民物件池（15..40）與煙囪淡煙
	var stats: Dictionary = civ.get_life_stats()
	_assert_true(bool(stats.get("water_shader_ready", false)), "水墨水面 Shader 必須就緒零編譯錯誤")
	_assert_true(bool(stats.get("breeze_shader_ready", false)), "微風擺動 Shader 必須就緒零編譯錯誤")
	_assert_eq_int(int(stats.get("citizen_frame_rows", 0)), 3, "市民精靈圖應完整切出 3 類角色列（平民／商賈／挑夫）")
	var cit_act: int = int(stats.get("citizen_active_count", 0))
	_assert_true(cit_act >= 15 and cit_act <= 40, "市民啟用數量應依人口動態落於 15..40（實測=%d）" % cit_act)
	_assert_true(int(stats.get("smoke_active_count", 0)) >= 1, "具窯爐／灶火特徵建築應掛載煙囪淡煙粒子")

	# 驗證 _process 驅動市民平滑移動不報錯、不增加節點數
	var life = civ.get_life_layer()
	var before_bldg_pool: int = int(stats.get("bldg_pool_size", 0))
	for _step in range(10):
		life.update_citizens(0.05)
	var after_stats: Dictionary = civ.get_life_stats()
	_assert_eq_int(int(after_stats.get("bldg_pool_size", 0)), before_bldg_pool, "_process 市民步進不得擴增建築池節點")

	# 驗證進度城牆竹棚架在快照階段正確產生 CTY_061 / CTY_062 與放樣線
	var w_canvas = civ.get_world_canvas()
	var test_snap: Dictionary = civ.get_last_snapshot().duplicate(true)
	test_snap["wall_stage"] = 0
	test_snap["wall_progress_permille"] = 450
	test_snap["active_wall_project"] = {"project_type": "wall_to_inner", "status": "BUILDING"}
	w_canvas.apply_snapshot(test_snap)
	var items: Array = w_canvas.get_draw_items_cache()
	var cnt_built: int = 0
	var cnt_const: int = 0
	for it_v in items:
		var k_it: String = String((it_v as Dictionary).get("key", ""))
		if k_it == "City_Ming_Wall_Straight_1x1" or k_it == "City_Ming_Wall_Corner_1x1":
			cnt_built += 1
		elif k_it == "City_Ming_Wall_Construct_Straight_1x1" or k_it == "City_Ming_Wall_Construct_Corner_1x1":
			cnt_const += 1
	_assert_true(cnt_built > 0, "45%% 進度城牆應有已完工牆段（實測=%d）" % cnt_built)
	_assert_true(cnt_const >= 2 and cnt_const <= 4, "45%% 進度城牆應有 2..4 格竹棚施工前鋒（實測=%d）" % cnt_const)
	_assert_true(not w_canvas.get_wall_survey_cache().is_empty(), "45%% 進度城牆應保留未動工段放樣線")

	# 驗證若本港有真實 NPC 停泊船隊，其朝向必為 NE/NW 且點擊浮窗不外洩秘密資料
	var moored_meta: Dictionary = civ.get_moored_harbor_ship_meta()
	var tpl_m: Dictionary = (civ.get_last_snapshot().get("template", {}) as Dictionary)
	var expect_heading: String = "NW" if String(tpl_m.get("waterfront_side", "SW")) == "SE" else "NE"
	_assert_true(moored_meta.size() <= 8, "碼頭停泊船隊總數不可超過 8 席")
	for fid_v in moored_meta.keys():
		var m_d: Dictionary = moored_meta[fid_v] as Dictionary
		_assert_eq_str(String(m_d.get("heading", "")), expect_heading, "停泊船頭應朝向陸地 %s" % expect_heading)
		if bool(m_d.get("is_npc", false)):
			var opened: Dictionary = civ.open_npc_fleet_card(String(fid_v))
			_assert_true(bool(opened.get("ok", false)), "點擊停泊 NPC 商船應開啟公開浮窗")
			_assert_true(civ.get_npc_fleet_card().visible, "NPC 浮窗應為可見")
			var sm_o: Dictionary = opened.get("summary", {}) as Dictionary
			_assert_true(not sm_o.has("cargo") and not sm_o.has("silver") and not sm_o.has("cash"), "NPC 浮窗摘要嚴禁含貨艙或庫銀")
			civ.close_npc_fleet_card()
			_assert_true(not civ.get_npc_fleet_card().visible, "關閉後 NPC 浮窗應隱藏")
			break

	screen.queue_free()
