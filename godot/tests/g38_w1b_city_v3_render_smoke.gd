extends SceneTree
## G38 Wave 1-B 城景 v3 渲染層、四向城牆與轉角、駁岸階級、子掛點動態道具／工人與開停工連動、
## 統一海風煙霧預算（<= 250 粒子）與建城合法格禁區無頭煙霧測試。
## 執行：
##   godot --headless --path godot --script res://tests/g38_w1b_city_v3_render_smoke.gd

const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const WorldMapScreen = preload("res://ui/world_map/world_map_screen.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")

const ALL_PROPS_V3_KEYS: Array[String] = [
	"Prop_Ming_Banner_Flag_SE_strip4x1",
	"Prop_Ming_Banner_Flag_SW_strip4x1",
	"Prop_Ming_Cloth_Drape_SE_strip4x1",
	"Prop_Ming_Cloth_Drape_SW_strip4x1",
	"Prop_Ming_Crane_Hoist_SE_strip4x1",
	"Prop_Ming_Crane_Hoist_SW_strip4x1",
	"Prop_Ming_Red_Lantern_strip4x1",
	"Prop_Ming_Tavern_Sign_SE_strip4x1",
	"Prop_Ming_Tavern_Sign_SW_strip4x1",
	"Prop_Ming_Waterwheel_SE_strip4x1",
	"Prop_Ming_Waterwheel_SW_strip4x1",
]

const ALL_WORKERS_V3_KEYS: Array[String] = [
	"Worker_Forge_Smith_SE_strip4x1",
	"Worker_Forge_Smith_SW_strip4x1",
	"Worker_Lumber_Sawyers_SE_strip4x1",
	"Worker_Lumber_Sawyers_SW_strip4x1",
	"Worker_Oil_Hammer_SE_strip4x1",
	"Worker_Oil_Hammer_SW_strip4x1",
	"Worker_Ore_MinerCart_SE_strip4x1",
	"Worker_Ore_MinerCart_SW_strip4x1",
	"Worker_Salt_Treadle_SE_strip4x1",
	"Worker_Salt_Treadle_SW_strip4x1",
]

var _checks: int = 0
var _failures: PackedStringArray = PackedStringArray()
var _step: int = 0
var _done: bool = false

var _session: GameSession = null
var _assets: AssetProvider = null
var _screen: WorldMapScreen = null
var _civ: CityInteriorView = null
var _test_ports: Array[String] = []
var _lv1_port: String = ""
var _high_tier_port: String = ""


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
	if _step == 0:
		UIMotion.set_instant_mode(true)
		_setup_and_run_immediate_checks()
		# 進入 Lv1 港等待數幀讓 _draw_quay_embankment 執行
		if not _lv1_port.is_empty():
			_screen.get_city_interior().open_city(_lv1_port)
			_civ = _screen.get_city_interior()
			var wc = _civ.get_world_canvas()
			if wc != null:
				wc.queue_redraw()
		_step = 1
		return false
	if _step < 3:
		_step += 1
		return false
	if _step == 3:
		_check_lv1_quay_and_switch_high_tier()
		_step = 4
		return false
	if _step < 6:
		_step += 1
		return false
	if _step == 6:
		_check_high_tier_quay_and_water_culling()
		_check_build_mode_valid_cell_exclusion()
		_check_v3_sockets_workers_smoke_and_idle()
		_finish()
		return true
	return false


func _finish() -> void:
	_done = true
	if _screen != null:
		_screen.queue_free()
	if _failures.is_empty():
		print("[PASS] G38 W1-B 城景 v3 渲染層煙霧測試通過 (%d checks, 0 failures)" % _checks)
		UiRegistry.clear()
		quit(0)
	else:
		for f in _failures:
			printerr("[FAIL] %s" % f)
		UiRegistry.clear()
		quit(1)


func _discover_ports() -> void:
	var w = _session.world()
	var all_ids: Array[String] = []
	for pid_v in w.list_city_ids():
		all_ids.append(String(pid_v))
	all_ids.sort()

	var picked: Array[String] = []
	var lv1_id: String = ""
	var deep_id: String = ""
	var coast_id: String = ""
	var high_id: String = ""
	for pid in all_ids:
		var tier: int = _session.get_port_tier(pid)
		var snap: Dictionary = _session.city_grid_snapshot(pid)
		var tpl: Dictionary = snap.get("template", {}) as Dictionary
		var tid: String = String(tpl.get("template_id", ""))
		if lv1_id.is_empty() and tier <= 1:
			lv1_id = pid
		if deep_id.is_empty() and tid.begins_with("DeepBay_"):
			deep_id = pid
		if coast_id.is_empty() and tid.begins_with("ShallowRiver_"):
			coast_id = pid
		if high_id.is_empty() and tier >= 2:
			high_id = pid

	for cand in [lv1_id, deep_id, coast_id, high_id]:
		if not cand.is_empty() and not picked.has(cand):
			picked.append(cand)
	for pid in all_ids:
		if picked.size() >= 3:
			break
		if not picked.has(pid):
			picked.append(pid)

	_test_ports = picked
	_lv1_port = lv1_id if not lv1_id.is_empty() else picked[0]
	_high_tier_port = high_id if not high_id.is_empty() else picked[mini(1, picked.size() - 1)]


func _setup_and_run_immediate_checks() -> void:
	_session = GameSession.new()
	_session.start_new_game(42)
	_assert_true(_session.is_ready(), "開局會話應就緒")
	UiRegistry.set_session(_session)
	_assets = AssetProvider.new()
	_screen = WorldMapScreen.new()
	root.add_child(_screen)
	_discover_ports()
	_assert_true(_test_ports.size() >= 3, "應至少選出 3 座代表港口進行 v3 測試（實測=%d）" % _test_ports.size())

	_check_assert_1_no_legacy_anim_or_corners()
	_check_assert_2_wall_textures_and_corner_facing()


func _check_assert_1_no_legacy_anim_or_corners() -> void:
	var mf: FileAccess = FileAccess.open("res://ui/config/city_v2_manifest.json", FileAccess.READ)
	_assert_true(mf != null, "city_v2_manifest.json 應存在")
	if mf != null:
		var mtxt: String = mf.get_as_text()
		mf.close()
		_assert_true(mtxt.find("_anim_4x1") == -1, "city_v2_manifest.json 嚴禁殘留任何 *_anim_4x1")
		_assert_true(mtxt.find("City_Ming_Wall_Corner_1x1_SW") == -1, "city_v2_manifest.json 嚴禁殘留舊版 Corner_1x1_SW")
		_assert_true(mtxt.find("City_Ming_Wall_Corner_1x1_SE") == -1, "city_v2_manifest.json 嚴禁殘留舊版 Corner_1x1_SE")

	for pid in _test_ports:
		_screen.get_city_interior().open_city(pid)
		var civ: CityInteriorView = _screen.get_city_interior()
		var wc = civ.get_world_canvas()
		var base_snap: Dictionary = civ.get_last_snapshot()
		for mode_d in [
			{"label": "stage1", "wall_stage": 1, "wall_progress_permille": 0, "proj": {}},
			{"label": "stage2", "wall_stage": 2, "wall_progress_permille": 0, "proj": {}},
			{"label": "prog450", "wall_stage": 0, "wall_progress_permille": 450, "proj": {"project_type": "wall_to_inner", "status": "BUILDING"}},
		]:
			var test_snap: Dictionary = base_snap.duplicate(true)
			test_snap["wall_stage"] = int(mode_d["wall_stage"])
			test_snap["wall_progress_permille"] = int(mode_d["wall_progress_permille"])
			test_snap["active_wall_project"] = mode_d["proj"]
			wc.apply_snapshot(test_snap)
			for it_v in wc.get_draw_items_cache():
				var it_d: Dictionary = it_v as Dictionary
				var k_it: String = String(it_d.get("key", ""))
				var bk_it: String = String(it_d.get("base_key", ""))
				_assert_true(k_it.find("_anim_4x1") == -1 and bk_it.find("_anim_4x1") == -1, "%s/%s 不得出現 _anim_4x1：%s" % [pid, String(mode_d["label"]), k_it])
				_assert_true(k_it != "City_Ming_Wall_Corner_1x1_SW" and k_it != "City_Ming_Wall_Corner_1x1_SE", "%s/%s 不得出現舊版轉角：%s" % [pid, String(mode_d["label"]), k_it])


func _check_assert_2_wall_textures_and_corner_facing() -> void:
	for dir_s in ["SW", "SE", "NE", "NW"]:
		var s_key: String = "City_Ming_Wall_Straight_1x1_%s" % dir_s
		_assert_true(_assets.get_texture(s_key) != null, "直牆貼圖應可載入：%s" % s_key)
	for dir_c in ["S", "E", "N", "W"]:
		var c_key: String = "City_Ming_Wall_Corner_1x1_%s" % dir_c
		_assert_true(_assets.get_texture(c_key) != null, "轉角城牆貼圖應可載入：%s" % c_key)

	# 封閉 6x6 城牆環驗證四隅朝向映射：North->W, East->N, South->E, West->S
	var ring: Dictionary = {}
	var x0: int = 10
	var x1: int = 15
	var y0: int = 10
	var y1: int = 15
	for x in range(x0, x1 + 1):
		ring[(y0 << 16) | (x & 0xFFFF)] = true
		ring[(y1 << 16) | (x & 0xFFFF)] = true
	for y in range(y0, y1 + 1):
		ring[(y << 16) | (x0 & 0xFFFF)] = true
		ring[(y << 16) | (x1 & 0xFFFF)] = true
	var cx: float = float(x0 + x1) * 0.5
	var cy: float = float(y0 + y1) * 0.5
	_assert_eq_str(CityInteriorView.CityWorldCanvas._resolve_wall_piece_facing(x0, y0, true, ring, cx, cy), "W", "北角 (gx_min, gy_min) 應映射為 W")
	_assert_eq_str(CityInteriorView.CityWorldCanvas._resolve_wall_piece_facing(x1, y0, true, ring, cx, cy), "N", "東角 (gx_max, gy_min) 應映射為 N")
	_assert_eq_str(CityInteriorView.CityWorldCanvas._resolve_wall_piece_facing(x1, y1, true, ring, cx, cy), "E", "南角 (gx_max, gy_max) 應映射為 E")
	_assert_eq_str(CityInteriorView.CityWorldCanvas._resolve_wall_piece_facing(x0, y1, true, ring, cx, cy), "S", "西角 (gx_min, gy_max) 應映射為 S")


func _check_lv1_quay_and_switch_high_tier() -> void:
	var wc = _civ.get_world_canvas()
	var q_lv1: Dictionary = wc.get_last_quay_stats()
	_assert_true(wc.was_quay_rendered(), "Lv1 港口（%s）應實際繪製駁岸" % _lv1_port)
	_assert_true(is_equal_approx(float(q_lv1.get("wall_h_px", 0.0)), 18.0), "Lv1 港口駁岸高度應為 18.0px（實測=%s）" % str(q_lv1.get("wall_h_px", 0.0)))

	# 切換高階港口並等待 _draw
	_screen.get_city_interior().open_city(_high_tier_port)
	_civ = _screen.get_city_interior()
	var wc_h = _civ.get_world_canvas()
	wc_h.set_v2_context(wc_h.get("_biomes_cfg"), wc_h.get("_v2_buildings"), maxi(2, _session.get_port_tier(_high_tier_port)))
	wc_h.queue_redraw()


func _check_high_tier_quay_and_water_culling() -> void:
	var wc = _civ.get_world_canvas()
	var q_hi: Dictionary = wc.get_last_quay_stats()
	_assert_true(wc.was_quay_rendered(), "高階港口（%s）應實際繪製石砌駁岸" % _high_tier_port)
	_assert_true(is_equal_approx(float(q_hi.get("wall_h_px", 0.0)), 24.0), "高階港口駁岸高度應為 24.0px（實測=%s）" % str(q_hi.get("wall_h_px", 0.0)))

	# 驗證 dock / shipyard 置於 water_cells 不被剔除，一般建築置於 water_cells 會被剔除
	var snap: Dictionary = _civ.get_last_snapshot().duplicate(true)
	var tpl: Dictionary = snap.get("template", {}) as Dictionary
	var water_set: Dictionary = tpl.get("water_cells", {}) as Dictionary
	_assert_true(not water_set.is_empty(), "測試港口 template 必含 water_cells")
	if not water_set.is_empty():
		var wk: int = int(water_set.keys()[0])
		var wx: int = wk & 0xFFFF
		var wy: int = wk >> 16
		var b_arr: Array = (snap.get("buildings", []) as Array).duplicate(true)
		b_arr.append({"building_id": "g38_water_dock", "kind": "dock", "gx": wx, "gy": wy, "w": 1, "h": 1, "facing": "SW", "asset_key": "City_Ming_Core_Dock_Shallow_T0_3x3"})
		b_arr.append({"building_id": "g38_water_shipyard", "kind": "shipyard", "gx": wx, "gy": wy, "w": 1, "h": 1, "facing": "SW", "asset_key": "City_Ming_Core_Shipyard_3x3"})
		b_arr.append({"building_id": "g38_water_illegal_wks", "kind": "workshop", "gx": wx, "gy": wy, "w": 1, "h": 1, "facing": "SW", "asset_key": "City_Ming_Wks_T1_Lumber_2x2"})
		snap["buildings"] = b_arr
		wc.apply_snapshot(snap)
		var found_dock: bool = false
		var found_shipyard: bool = false
		var found_illegal_wks: bool = false
		for it_v in wc.get_draw_items_cache():
			var bid: String = String((it_v as Dictionary).get("bldg_id", ""))
			if bid == "g38_water_dock":
				found_dock = true
			elif bid == "g38_water_shipyard":
				found_shipyard = true
			elif bid == "g38_water_illegal_wks":
				found_illegal_wks = true
		_assert_true(found_dock, "dock 置於 water_cells 不得被水域過濾剔除")
		_assert_true(found_shipyard, "shipyard 置於 water_cells 不得被水域過濾剔除")
		_assert_true(not found_illegal_wks, "一般工坊置於 water_cells 必須被剔除")


func _check_build_mode_valid_cell_exclusion() -> void:
	for pid in _test_ports:
		_screen.get_city_interior().open_city(pid)
		var civ: CityInteriorView = _screen.get_city_interior()
		civ.set_build_mode(true)
		var wc = civ.get_world_canvas()
		var valid_cells: Dictionary = wc.get_valid_cell_set()
		var snap: Dictionary = civ.get_last_snapshot()
		var tpl: Dictionary = snap.get("template", {}) as Dictionary
		var forbidden_maps: Array = [
			{"name": "wall_inner", "map": tpl.get("wall_inner", {}) as Dictionary},
			{"name": "wall_outer", "map": tpl.get("wall_outer", {}) as Dictionary},
			{"name": "wall_corridor_inner", "map": tpl.get("wall_corridor_inner", {}) as Dictionary},
			{"name": "wall_corridor_outer", "map": tpl.get("wall_corridor_outer", {}) as Dictionary},
			{"name": "roads", "map": wc.get_road_map()},
			{"name": "water_cells", "map": tpl.get("water_cells", {}) as Dictionary},
			{"name": "quay_cells", "map": tpl.get("quay_cells", {}) as Dictionary},
			{"name": "plaza_reserved", "map": tpl.get("plaza_reserved", {}) as Dictionary},
		]
		for fm_v in forbidden_maps:
			var fm: Dictionary = fm_v as Dictionary
			var fmap: Dictionary = fm["map"] as Dictionary
			var overlap_cnt: int = 0
			for ck_v in valid_cells.keys():
				if fmap.has(ck_v) or fmap.has(int(ck_v)):
					overlap_cnt += 1
			_assert_eq_int(overlap_cnt, 0, "%s 建城合法格不得重疊禁區 %s" % [pid, String(fm["name"])])
		civ.set_build_mode(false)

	var reason_txt: String = CityInteriorView._build_blocked_reason_zh({"error": "wall_corridor"})
	_assert_true(not reason_txt.is_empty(), "_build_blocked_reason_zh(wall_corridor) 不得為空")
	for bad_ch in ["/", "／", "|", "｜"]:
		_assert_true(bad_ch not in reason_txt, "禁建原因文案嚴禁含斜線或管道符 '%s'（實測='%s'）" % [bad_ch, reason_txt])


func _check_v3_sockets_workers_smoke_and_idle() -> void:
	# 1. 解析 all_52_buildings_v3_sockets.json（零浮點、310 sockets、36 smoke emitters）
	var sf: FileAccess = FileAccess.open("res://ui/config/city_v3_meta/all_52_buildings_v3_sockets.json", FileAccess.READ)
	_assert_true(sf != null, "all_52_buildings_v3_sockets.json 應存在")
	if sf != null:
		var parsed: Dictionary = StrictJson.parse(sf.get_as_text(), false)
		sf.close()
		_assert_true(bool(parsed.get("ok", false)), "all_52_buildings_v3_sockets.json 必過嚴格零浮點 JSON 解析")
		var bldgs: Dictionary = (parsed.get("value", {}) as Dictionary).get("buildings", {}) as Dictionary
		var s_cnt: int = 0
		var sm_cnt: int = 0
		for bk_v in bldgs.keys():
			var facings: Dictionary = (bldgs[bk_v] as Dictionary).get("facings", {}) as Dictionary
			for fk_v in facings.keys():
				var fv: Dictionary = facings[fk_v] as Dictionary
				s_cnt += (fv.get("sockets", []) as Array).size()
				sm_cnt += (fv.get("smoke_emitters", []) as Array).size()
		# G43-P8 第四批：City_Ming_Wall_Gate_2x2 升格為 3×3 城門並移除舊版 8 處燈籠掛點（310 -> 302）
		_assert_eq_int(s_cnt, 302, "all_52_buildings_v3_sockets.json sockets 總數必須為 302")
		_assert_eq_int(sm_cnt, 36, "all_52_buildings_v3_sockets.json smoke_emitters 總數必須為 36")

	# 2. 全部 11 張道具長條與 10 張工人長條可載入
	for pk in ALL_PROPS_V3_KEYS:
		_assert_true(_assets.get_texture(pk) != null, "v3 道具貼圖應可載入：%s" % pk)
	for wk in ALL_WORKERS_V3_KEYS:
		_assert_true(_assets.get_texture(wk) != null, "v3 工人貼圖應可載入：%s" % wk)

	# 3. 實測停工連動：隱藏工人精靈＋熄滅煙囪＋布坊不套用微風擺動 Shader＋總粒子 <= 250
	var home_port: String = _session.player_home_port_id()
	var g_home = _session.world().city_grid_of(home_port)
	if g_home != null:
		g_home.place_building("g38_lumber", "workshop", "city_timber", "city", "timber", 2, 1)
		g_home.place_building("g38_forge", "workshop", "city_tools", "city", "tools", 2, 1)
		g_home.place_building("g38_cloth", "workshop", "city_cloth", "city", "cloth", 2, 1)

	_screen.get_city_interior().open_city(home_port)
	var civ: CityInteriorView = _screen.get_city_interior()
	civ.refresh()
	var life = civ.get_life_layer()
	var wc = civ.get_world_canvas()

	# 布坊停用 cloth breeze sway Shader
	for bi in range(life.get_bldg_pool_count()):
		var item_b: Dictionary = life.get_bldg_item_at(bi)
		if String(item_b.get("bldg_id", "")) == "g38_cloth":
			var sp_c: Sprite2D = life.get_bldg_sprite_at(bi)
			_assert_true(sp_c != null and sp_c.material == null, "City_Ming_Wks_T2_Cloth_2x2 不得套用微風擺動 Shader")
			break

	# 先設全部開工並確認存在可見工人與燃燒煙囪
	life.sync_draw_items(wc.get_draw_items_cache(), int(civ.get_last_snapshot().get("template", {}).get("sprite_scale_permille", 625)), "", {
		"g38_lumber": {"active_workers": 5, "is_mothballed": false, "is_operating": true},
		"g38_forge": {"active_workers": 5, "is_mothballed": false, "is_operating": true},
	})
	var lumber_w_on: Sprite2D = null
	var forge_w_on: Sprite2D = null
	for wsp_v in life.get_v3_worker_sprites():
		var wsp: Sprite2D = wsp_v as Sprite2D
		var bid_w: String = String(wsp.get_meta("bldg_id", ""))
		if bid_w == "g38_lumber":
			lumber_w_on = wsp
		elif bid_w == "g38_forge":
			forge_w_on = wsp
	var forge_smk_on: CPUParticles2D = null
	for cp_v in life.get_v3_smoke_emitters():
		var cp: CPUParticles2D = cp_v as CPUParticles2D
		if String(cp.get_meta("bldg_id", "")) == "g38_forge":
			forge_smk_on = cp
			break
	_assert_true(lumber_w_on != null and lumber_w_on.visible, "開工中之 g38_lumber 應顯示鋸木工人")
	_assert_true(forge_w_on != null and forge_w_on.visible, "開工中之 g38_forge 應顯示鐵匠工人")
	_assert_true(forge_smk_on != null and forge_smk_on.emitting, "開工中之 g38_forge 應燃燒煙囪粒子")
	_assert_true(int(life.get_stats().get("smoke_total_particles_active", 0)) <= 250, "開工態煙霧總粒子數必須 <= 250")

	# 停工連動：g38_lumber active_workers=0、g38_forge is_mothballed=true
	life.set_workshop_runtime_states({
		"g38_lumber": {"active_workers": 0, "is_mothballed": false, "is_operating": false},
		"g38_forge": {"active_workers": 5, "is_mothballed": true, "is_operating": false},
	})
	_assert_true(lumber_w_on != null and not lumber_w_on.visible, "停工（active_workers=0）之 g38_lumber 必須隱藏工人精靈")
	_assert_true(forge_w_on != null and not forge_w_on.visible, "封存（is_mothballed=true）之 g38_forge 必須隱藏工人精靈")
	_assert_true(forge_smk_on != null and not forge_smk_on.emitting, "封存（is_mothballed=true）之 g38_forge 必須熄滅煙囪粒子")
	var st_idle: Dictionary = life.get_stats()
	_assert_true(int(st_idle.get("socket_worker_hidden_idle_count", 0)) >= 2, "停工工人隱藏計數應 >= 2")
	_assert_true(int(st_idle.get("smoke_hidden_idle_count", 0)) >= 1, "停工煙囪熄滅計數應 >= 1")
	_assert_true(int(st_idle.get("smoke_total_particles_active", 0)) <= 250, "停工重算後煙霧總粒子數必須 <= 250")
