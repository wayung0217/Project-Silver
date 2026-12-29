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
		var prefix: String = "road_bluestone_" if style == "bluestone" else "road_dirt_"
		for mask in range(16):
			var spec: Dictionary = CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, mask)
			var key: String = String(spec.get("key", ""))
			var rot_s: int = int(spec.get("rot_steps", -1))
			_assert_true(not key.is_empty(), "%s mask=%d 必須回傳貼圖鍵名" % [style, mask])
			_assert_true("Plaza_Stone" not in key and "plaza_" not in key, "%s mask=%d 嚴禁退回廣場磚充數" % [style, mask])
			_assert_true(key.begins_with(prefix), "%s mask=%d 必須維持 v2 道路風格一致（實測='%s'）" % [style, mask, key])
			_assert_eq_int(rot_s, 0, "%s mask=%d 嚴禁旋轉剪切（rot_steps 必須為 0）" % [style, mask])
			_assert_true(not bool(spec.get("flip_h", false)), "%s mask=%d v2 菱形蒙版不得使用 flip_h 鏡像" % [style, mask])

	# G35A 貼圖總帳 549/549 與 4 大地域底圖映射檢查
	var pal_f: FileAccess = FileAccess.open("res://ui/config/ui_theme_palette.json", FileAccess.READ)
	_assert_true(pal_f != null, "ui_theme_palette.json 應存在")
	if pal_f != null:
		var pal_p: Dictionary = StrictJson.parse(pal_f.get_as_text(), false)
		pal_f.close()
		_assert_true(bool(pal_p.get("ok", false)), "ui_theme_palette.json 必過零浮點 StrictJson")
		var assets_arr: Array = (pal_p.get("value", {}) as Dictionary).get("assets", []) as Array
		_assert_eq_int(assets_arr.size(), 606, "貼圖總表必須精確註冊 606 張正式 PNG")
		var city_cnt: int = 0
		var props_v3_cnt: int = 0
		var workers_v3_cnt: int = 0
		for a_v in assets_arr:
			var sd: String = String((a_v as Dictionary).get("subdir", ""))
			if sd == "City":
				city_cnt += 1
			elif sd == "City/props_v3":
				props_v3_cnt += 1
			elif sd == "City/workers_v3":
				workers_v3_cnt += 1
		_assert_eq_int(city_cnt, 252, "City 目錄貼圖必須為 252 張")
		_assert_eq_int(props_v3_cnt, 11, "City/props_v3 目錄貼圖必須為 11 張")
		_assert_eq_int(workers_v3_cnt, 10, "City/workers_v3 目錄貼圖必須為 10 張")
		_assert_eq_int(assets_arr.size() - city_cnt - props_v3_cnt - workers_v3_cnt, 333, "非 City 目錄貼圖必須維持 333 張")

	var bio_f: FileAccess = FileAccess.open("res://ui/config/city_regional_biomes.json", FileAccess.READ)
	_assert_true(bio_f != null, "city_regional_biomes.json 應存在")
	if bio_f != null:
		var bio_p: Dictionary = StrictJson.parse(bio_f.get_as_text(), false)
		bio_f.close()
		_assert_true(bool(bio_p.get("ok", false)), "city_regional_biomes.json 必過零浮點 StrictJson")
		var bio_cfg: Dictionary = bio_p.get("value", {}) as Dictionary
		var port_biomes: Dictionary = bio_cfg.get("port_land_map", {}) as Dictionary
		_assert_eq_int(port_biomes.size(), 18, "city_regional_biomes.json port_land_map 應完整映射 18 座海港")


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
	var smoke_cfg: Dictionary = cfg.get("smoke", {}) as Dictionary
	var v3_smoke_cfg: Dictionary = cfg.get("v3_smoke", {}) as Dictionary
	_assert_eq_int(int(v3_smoke_cfg.get("max_total_active_particles", 0)), 250, "v3_smoke.max_total_active_particles 必須為 250")
	var v3_sock_path: String = String(cfg.get("v3_sockets_path", ""))
	_assert_true(not v3_sock_path.is_empty(), "city_interior_vfx.json 必含 v3_sockets_path")
	var sf: FileAccess = FileAccess.open(v3_sock_path, FileAccess.READ)
	_assert_true(sf != null, "all_52_buildings_v3_sockets.json 應存在：%s" % v3_sock_path)
	if sf != null:
		var sp_res: Dictionary = StrictJson.parse(sf.get_as_text(), false)
		sf.close()
		_assert_true(bool(sp_res.get("ok", false)), "all_52_buildings_v3_sockets.json 必過嚴格零浮點 JSON 解析")
		var bldgs_d: Dictionary = (sp_res.get("value", {}) as Dictionary).get("buildings", {}) as Dictionary
		_assert_eq_int(bldgs_d.size(), 52, "v3 sockets JSON 必須完整涵蓋 52 棟建築")
		var total_sock: int = 0
		var total_smk: int = 0
		for bk_v in bldgs_d.keys():
			var facings_d: Dictionary = (bldgs_d[bk_v] as Dictionary).get("facings", {}) as Dictionary
			for fk_v in facings_d.keys():
				var fv: Dictionary = facings_d[fk_v] as Dictionary
				total_sock += (fv.get("sockets", []) as Array).size()
				total_smk += (fv.get("smoke_emitters", []) as Array).size()
		_assert_eq_int(total_sock, 310, "v3 sockets 總掛點數必須精確為 310")
		_assert_eq_int(total_smk, 36, "v3 smoke_emitters 總掛點數必須精確為 36")

	var em: Dictionary = smoke_cfg.get("emitters_by_asset_key", {}) as Dictionary
	_assert_eq_int(em.size(), 14, "保留舊版程式黑煙參考掛點表應涵蓋 7 類重工坊 × SW/SE 共 14 鍵")
	_assert_true(not em.has("City_Ming_Core_Tavern_T0_2x2_SW"), "舊版參考表酒館不應掛載程式窯煙")
	_assert_true(not em.has("City_Ming_Wks_T2_Cloth_2x2_SW"), "舊版參考表布匹輕工坊不應掛載程式窯煙")
	for ek_v in em.keys():
		var ek: String = String(ek_v)
		_assert_true("Res_" not in ek, "舊版參考表民居不應出現在程式窯煙掛點表：%s" % ek)
		var pts: Array = em[ek] as Array
		for pt_v in pts:
			var pt: Array = pt_v as Array
			_assert_true(pt.size() == 2 and typeof(pt[0]) == TYPE_INT and typeof(pt[1]) == TYPE_INT, "煙囪掛點座標必為純整數：%s" % ek)
	var c_start: Array = smoke_cfg.get("color_start_rgb", []) as Array
	_assert_true(c_start.size() == 3 and int(c_start[0]) == 44 and int(c_start[1]) == 40 and int(c_start[2]) == 38, "窯煙起始色必為炭黑 [44, 40, 38]")
	_assert_true(not cfg.has("building_overlays"), "G35A 應已移除廢棄之舊版 building_overlays 字典")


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

	# 驗證動態水體 Shader、微風 Shader、12 組 4×4 雙軸生態物件池與煙囪淡煙
	var stats: Dictionary = civ.get_life_stats()
	_assert_true(bool(stats.get("water_shader_ready", false)), "水墨水面 Shader 必須就緒零編譯錯誤")
	_assert_true(bool(stats.get("breeze_shader_ready", false)), "微風擺動 Shader 必須就緒零編譯錯誤")
	_assert_eq_int(int(stats.get("life_sprite_sheet_count", 0)), 12, "G35A 應完整載入 12 張 4×4 雙軸生態精靈圖")
	_assert_eq_int(int(stats.get("citizen_frame_rows", 0)), 8, "市民角色種類應涵蓋全部 8 類階層精靈圖")
	_assert_eq_int(int(stats.get("citizen_pool_size", 0)), 60, "市民物件池上限應擴充至 60")
	var cit_act: int = int(stats.get("citizen_active_count", 0))
	_assert_true(cit_act >= 25 and cit_act <= 60, "市民啟用數量應依人口動態落於 25..60（實測=%d）" % cit_act)
	_assert_true(int(stats.get("smoke_active_count", 0)) >= 1, "具窯爐／灶火特徵建築應掛載煙囪淡煙粒子")

	# G38 W1-B 驗證 v3 靜態建築（hframes=1）＋ 子掛點動態道具／工人物件池（hframes=4/vframes=1、ui_decorative、instant_mode 鎖定 frame 0）
	var life = civ.get_life_layer()
	var bldg_pool_cnt: int = life.get_bldg_pool_count()
	_assert_true(bldg_pool_cnt >= 1, "城內應至少載入 1 座建築精靈")
	for bi in range(bldg_pool_cnt):
		var bsp: Sprite2D = life.get_bldg_sprite_at(bi)
		if bsp != null and bsp.visible:
			_assert_eq_int(bsp.hframes, 1, "v3 靜態建築精靈 hframes 應為 1")
			_assert_eq_int(bsp.vframes, 1, "v3 靜態建築精靈 vframes 應為 1")
	_assert_true(bool(stats.get("v3_sockets_loaded", false)), "v3 sockets JSON 應已載入")
	_assert_eq_int(int(stats.get("socket_def_total", 0)), 310, "CityLifeLayer 載入之 v3 socket 總數應為 310")
	_assert_eq_int(int(stats.get("smoke_def_total", 0)), 36, "CityLifeLayer 載入之 v3 煙囪總數應為 36")
	var prop_act: int = int(stats.get("socket_prop_active_count", 0))
	var prop_pool: int = int(stats.get("socket_prop_pool_size", 0))
	var worker_pool: int = int(stats.get("socket_worker_pool_size", 0))
	var smoke_pool: int = int(stats.get("smoke_pool_size", 0))
	_assert_true(prop_act >= 1, "城內應至少掛載 1 個 v3 子建築動態道具（實測=%d）" % prop_act)
	_assert_true(int(stats.get("smoke_total_particles_active", 0)) <= 250, "啟用煙霧總粒子數必須 <= 250")
	for psp_v in life.get_v3_prop_sprites():
		var psp: Sprite2D = psp_v as Sprite2D
		_assert_eq_int(psp.z_index, 0, "v3 道具精靈應設 local z_index = 0")
		_assert_true(psp.is_in_group("ui_decorative"), "v3 道具精靈必須加入 ui_decorative 群組")
		_assert_eq_int(psp.hframes, 4, "v3 道具長條 hframes 應為 4")
		_assert_eq_int(psp.vframes, 1, "v3 道具長條 vframes 應為 1")
		_assert_eq_int(psp.frame, 0, "instant_mode 下 v3 道具應凍結於影格 0")
	for wsp_v in life.get_v3_worker_sprites():
		var wsp: Sprite2D = wsp_v as Sprite2D
		_assert_true(wsp.is_in_group("ui_decorative"), "v3 工人精靈必須加入 ui_decorative 群組")
		_assert_eq_int(wsp.hframes, 4, "v3 工人長條 hframes 應為 4")
		_assert_eq_int(wsp.vframes, 1, "v3 工人長條 vframes 應為 1")
		_assert_eq_int(wsp.frame, 0, "instant_mode 下 v3 工人應凍結於影格 0")

	# 重複呼叫 refresh() 不得新增重複節點或擴增物件池
	civ.refresh()
	var stats_r: Dictionary = civ.get_life_stats()
	_assert_eq_int(int(stats_r.get("socket_prop_pool_size", -1)), prop_pool, "重複 refresh() 不得擴增 v3 道具池")
	_assert_eq_int(int(stats_r.get("socket_worker_pool_size", -1)), worker_pool, "重複 refresh() 不得擴增 v3 工人池")
	_assert_eq_int(int(stats_r.get("smoke_pool_size", -1)), smoke_pool, "重複 refresh() 不得擴增煙霧粒子池")

	# G35A 驗證港階 1 ➔ 3 ➔ 5 動態解鎖階層角色、手推車與四人抬轎
	life.set_port_tier(1)
	var st_t1: Dictionary = life.get_stats()
	_assert_eq_int(int(st_t1.get("port_tier", -1)), 1, "港階切換至 T1")
	_assert_eq_int(int(st_t1.get("vehicle_active_count", -1)), 0, "T1 漁村尚未解鎖手推貨車／轎子")
	_assert_true(int(st_t1.get("sampan_active_count", 0)) >= 2 and int(st_t1.get("sampan_active_count", 0)) <= 5, "T1 港灣舢舨啟用數量應落於 2..5")
	_assert_true(int(st_t1.get("bird_flock_active_count", 0)) >= 2 and int(st_t1.get("bird_flock_active_count", 0)) <= 3, "T1 高空飛鳥群啟用數量應落於 2..3")
	_assert_true(bool(st_t1.get("cloud_shadow_ready", false)), "緩移雲影應就緒")
	_assert_true(not bool(st_t1.get("petals_enabled", true)), "G35C 落花飛葉粒子必須停用")
	var petal_node: CPUParticles2D = civ.find_child("CitySeasonalPetalsLeaves", true, false) as CPUParticles2D
	if petal_node != null:
		_assert_true(not petal_node.emitting and not petal_node.visible, "落花飛葉粒子節點不得發射或顯示")

	life.set_port_tier(3)
	var st_t3: Dictionary = life.get_stats()
	_assert_eq_int(int(st_t3.get("port_tier", -1)), 3, "港階切換至 T3")
	_assert_true(int(st_t3.get("handcart_active_count", 0)) >= 3, "T3 商港應解鎖手推貨車（>= 3）")
	_assert_eq_int(int(st_t3.get("sedan_chair_active_count", -1)), 0, "T3 商港尚未解鎖四人抬轎")

	life.set_port_tier(5)
	var st_t5: Dictionary = life.get_stats()
	_assert_eq_int(int(st_t5.get("port_tier", -1)), 5, "港階切換至 T5")
	_assert_true(int(st_t5.get("vehicle_active_count", 0)) >= 6 and int(st_t5.get("vehicle_active_count", 0)) <= 8, "T5 巨埠車隊總數應落於 6..8（實測=%d）" % int(st_t5.get("vehicle_active_count", 0)))
	_assert_true(int(st_t5.get("sedan_chair_active_count", 0)) >= 2, "T5 巨埠應解鎖四人抬轎（>= 2）")
	var role_cnts_t5: Dictionary = st_t5.get("citizen_role_counts", {}) as Dictionary
	_assert_true(int(role_cnts_t5.get("tycoon", 0)) >= 1, "T5 巨埠應出現錦衣巨賈")
	_assert_true(int(role_cnts_t5.get("lady", 0)) >= 1, "T5 巨埠應出現撐傘仕女")

	# 驗證季節月份貼圖影格切換
	life.set_month(3)
	_assert_eq_int(int(life.get_stats().get("petals_season_frame", -1)), 0, "三月應使用春季柳葉影格 0")
	life.set_month(10)
	_assert_eq_int(int(life.get_stats().get("petals_season_frame", -1)), 2, "十月應使用秋季落葉影格 2")
	life.set_month(1)
	_assert_eq_int(int(life.get_stats().get("petals_season_frame", -1)), 3, "正月應使用海浪水花影格 3")

	# 驗證 _process 驅動市民／v3 子掛點動態在 instant_mode 下零報錯、不增加節點且凍結影格
	var before_bldg_pool: int = int(stats_r.get("bldg_pool_size", 0))
	for _step in range(10):
		life.update_citizens(0.05)
		life.update_vfx(0.05)
	var after_stats: Dictionary = civ.get_life_stats()
	_assert_eq_int(int(after_stats.get("bldg_pool_size", 0)), before_bldg_pool, "_process 市民步進不得擴增建築池節點")
	for psp_after_v in life.get_v3_prop_sprites():
		_assert_eq_int((psp_after_v as Sprite2D).frame, 0, "instant_mode 下 v3 道具影格必須凍結於 0")
	for wsp_after_v in life.get_v3_worker_sprites():
		_assert_eq_int((wsp_after_v as Sprite2D).frame, 0, "instant_mode 下 v3 工人影格必須凍結於 0")

	# G32B 驗證競爭對手產業點擊估價浮窗之「前往牙行洽購產權」按鈕與訊號
	var acq_kind: String = "workshop"
	var acq_list: Array = session.list_acquirable_properties(home_port, "workshop")
	if acq_list.is_empty():
		acq_kind = "housing"
		acq_list = session.list_acquirable_properties(home_port, "housing")
	if not acq_list.is_empty():
		var target_id: String = String((acq_list[0] as Dictionary).get("target_id", ""))
		var opened_acq: Dictionary = civ.open_acquisition_card(acq_kind, target_id)
		_assert_true(bool(opened_acq.get("ok", false)), "開啟非本號產業估價浮窗應成功")
		var acq_ctrls: Dictionary = civ.get_acquisition_controls()
		var owner_lbl: Label = acq_ctrls.get("owner", null) as Label
		var broker_btn: Button = acq_ctrls.get("btn_broker", null) as Button
		_assert_true(owner_lbl != null and not owner_lbl.text.is_empty(), "估價浮窗必須清楚顯示業主資訊")
		_assert_true(broker_btn != null and broker_btn.visible and not broker_btn.disabled, "估價浮窗必須顯示可點擊之前往牙行洽購產權按鈕")
		if broker_btn != null:
			_assert_eq_str(broker_btn.text, "前往牙行洽購產權", "牙行洽購引導按鈕文案必須完全符合規格")
			var emitted: Dictionary = {"fired": false, "port_id": "", "kind": "", "target_id": ""}
			civ.open_broker_acquisition_requested.connect(func(pid: String, tk: String, tid: String) -> void:
				emitted["fired"] = true
				emitted["port_id"] = pid
				emitted["kind"] = tk
				emitted["target_id"] = tid
			)
			broker_btn.pressed.emit()
			_assert_true(bool(emitted["fired"]), "點擊前往牙行洽購產權按鈕應發出 open_broker_acquisition_requested 訊號")
			_assert_eq_str(String(emitted["port_id"]), home_port, "訊號 port_id 應相符")
			_assert_eq_str(String(emitted["kind"]), acq_kind, "訊號 target_kind 應相符")
			_assert_eq_str(String(emitted["target_id"]), target_id, "訊號 target_id 應相符")
			_assert_true(not civ.get_acquisition_card_panel().visible, "點擊後應自動收起估價浮窗")

	# 驗證進度城牆竹棚架在快照階段正確產生 v2 雙向 Wall_*_{SW|SE} 與放樣線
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
		var it_d: Dictionary = it_v as Dictionary
		var k_it: String = String(it_d.get("base_key", it_d.get("key", "")))
		if k_it.begins_with("City_Ming_Wall_Straight_1x1_") or k_it.begins_with("City_Ming_Wall_Corner_1x1_"):
			cnt_built += 1
		elif k_it.begins_with("City_Ming_Wall_Construct_1x1_"):
			cnt_const += 1
	_assert_true(cnt_built > 0, "45%% 進度城牆應有已完工 v2 雙向牆段（實測=%d）" % cnt_built)
	_assert_true(cnt_const >= 2 and cnt_const <= 4, "45%% 進度城牆應有 2..4 格竹棚施工前鋒（實測=%d）" % cnt_const)
	_assert_true(not w_canvas.get_wall_survey_cache().is_empty(), "45%% 進度城牆應保留未動工段放樣線")

	# G35A 驗證港階 T0 vs T2 城景核心建築與廣場地標切換
	var prev_port_tier: int = 1
	w_canvas.set_v2_context(w_canvas.get("_biomes_cfg"), w_canvas.get("_v2_buildings"), 1)
	w_canvas.apply_snapshot(test_snap)
	var has_t0_yamen: bool = false
	var has_t0_lm: bool = false
	for it_v in w_canvas.get_draw_items_cache():
		var bk: String = String((it_v as Dictionary).get("base_key", ""))
		if bk.begins_with("City_Ming_Core_Yamen_T0_3x3_"):
			has_t0_yamen = true
		elif bk == "City_Ming_Plaza_Landmark_T0_1x1_SW":
			has_t0_lm = true
	_assert_true(has_t0_yamen, "T0 漁村應顯示 City_Ming_Core_Yamen_T0_3x3")
	_assert_true(has_t0_lm, "T0 漁村廣場應放置古井大榕樹地標 T0_1x1_SW")

	w_canvas.set_v2_context(w_canvas.get("_biomes_cfg"), w_canvas.get("_v2_buildings"), 5)
	w_canvas.apply_snapshot(test_snap)
	var has_t2_yamen: bool = false
	var has_t2_lm: bool = false
	for it_v in w_canvas.get_draw_items_cache():
		var bk2: String = String((it_v as Dictionary).get("base_key", ""))
		if bk2.begins_with("City_Ming_Core_Yamen_3x3_"):
			has_t2_yamen = true
		elif bk2.begins_with("City_Ming_Plaza_Landmark_T1T2_1x1_"):
			has_t2_lm = true
	_assert_true(has_t2_yamen, "T2 巨埠應升級飛簷青瓦大院 City_Ming_Core_Yamen_3x3")
	_assert_true(has_t2_lm, "T2 巨埠廣場應升級雕花石牌坊 T1T2_1x1")
	w_canvas.set_v2_context(w_canvas.get("_biomes_cfg"), w_canvas.get("_v2_buildings"), prev_port_tier)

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

	# G35C-1：效能斷言 — 連續推進浪花相位 10 次後，CityWorldCanvas._draw() 計數增量必須嚴格為 0
	var draw_cnt_before: int = w_canvas.get_draw_call_count()
	for step_f in range(10):
		w_canvas.set_foam_phase(0.25 + float(step_f) * 0.12)
	_assert_eq_int(w_canvas.get_draw_call_count() - draw_cnt_before, 0, "G35C 浪花相位更新不得觸發 CityWorldCanvas 重繪")

	# G35C-2：Blender 正交縮放母數與南角錨點斷言
	var cfg_2x2: Dictionary = CityInteriorView.SPRITE_DRAW_CFG["bldg_2x2"] as Dictionary
	var cfg_3x3: Dictionary = CityInteriorView.SPRITE_DRAW_CFG["bldg_3x3"] as Dictionary
	var cfg_1x1: Dictionary = CityInteriorView.SPRITE_DRAW_CFG["unit_1x1"] as Dictionary
	var cfg_gate: Dictionary = CityInteriorView.SPRITE_DRAW_CFG["wall_gate"] as Dictionary
	_assert_true(is_equal_approx(float(cfg_2x2["scale_den"]), 724.0) and is_equal_approx(float(cfg_2x2["anchor_y"]), 837.0), "G35C bldg_2x2 必為 scale_den=724, anchor_y=837")
	_assert_true(is_equal_approx(float(cfg_3x3["scale_den"]), 724.0) and is_equal_approx(float(cfg_3x3["anchor_y"]), 833.0), "G35C bldg_3x3 必為 scale_den=724, anchor_y=833")
	_assert_true(is_equal_approx(float(cfg_1x1["scale_den"]), 644.0) and is_equal_approx(float(cfg_1x1["anchor_y"]), 821.0), "G35C unit_1x1 必為 scale_den=644, anchor_y=821")
	_assert_true(is_equal_approx(float(cfg_gate["scale_den"]), 644.0) and is_equal_approx(float(cfg_gate["anchor_y"]), 831.0), "G35C wall_gate 必為 scale_den=644, anchor_y=831")

	# G35C-3：市民可步行路網零踩建築格斷言
	var tpl_w: Dictionary = (civ.get_last_snapshot().get("template", {}) as Dictionary)
	life.sync_draw_items(w_canvas.get_draw_items_cache(), int(tpl_w.get("sprite_scale_permille", 625)), "")
	life.sync_citizens(tpl_w, w_canvas.get_road_map(), 1200, int(tpl_w.get("sprite_scale_permille", 625)))
	var bad_walk_cells: int = 0
	for item_w_v in w_canvas.get_draw_items_cache():
		var item_w: Dictionary = item_w_v as Dictionary
		var gx0_w: int = int(item_w.get("gx0", int(item_w.get("gx", 1)) - 1))
		var gy0_w: int = int(item_w.get("gy0", int(item_w.get("gy", 1)) - 1))
		var gx1_w: int = int(item_w.get("gx1", gx0_w + 1))
		var gy1_w: int = int(item_w.get("gy1", gy0_w + 1))
		for cy_w in range(gy0_w, gy1_w):
			for cx_w in range(gx0_w, gx1_w):
				if life.is_cell_walkable(cx_w, cy_w):
					bad_walk_cells += 1
	_assert_eq_int(bad_walk_cells, 0, "G35C 所有實體建築格不得存在於市民可步行路網內")

	screen.queue_free()
