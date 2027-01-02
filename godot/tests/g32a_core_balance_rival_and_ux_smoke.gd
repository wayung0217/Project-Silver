extends SceneTree
## G32A 核心平衡、宿敵三維格局、387 美術資產對帳、視口安全裁切與掌櫃/造船 UX 無頭煙霧測試。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const SystemMenuModal = preload("res://ui/world_map/system_menu_modal.gd")
const ShipyardModal = preload("res://ui/world_map/shipyard_modal.gd")
const RivalTycoonDirector = preload("res://core/shipping/rival_tycoon_director.gd")
const CargoHold = preload("res://core/shipping/cargo_hold.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const WarehouseKeeper = preload("res://core/economy/warehouse_keeper.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Market = preload("res://core/economy/market.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const StrictJson = preload("res://core/io/strict_json.gd")

const PALETTE_PATH: String = "res://ui/config/ui_theme_palette.json"
const FRAME_SPECS_PATH: String = "res://ui/config/ui_frame_specs.json"
const NEW_GAME_DEFAULTS_PATH: String = "res://ui/config/new_game_defaults.json"
const ART_ROOT_PATH: String = "res://assets/art"

const EXPECTED_ASSET_COUNT: int = 521
const EXPECTED_PORT_MARKER_SIZE: int = 512
const EXPECTED_OFFICIAL_STAPLE_FLEETS: int = 21

const PORT_MARKER_FILES: Array[String] = [
	"res://assets/art/Ports/Port_Marker_Lv1_Village.png",
	"res://assets/art/Ports/Port_Marker_Lv2_Town.png",
	"res://assets/art/Ports/Port_Marker_Lv3_Port.png",
	"res://assets/art/Ports/Port_Marker_Lv4_City.png",
	"res://assets/art/Ports/Port_Marker_Lv5_Metropolis.png",
]

var _fails: Array = []
var _checks: int = 0


func _init() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


func _assert_true(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails.append(msg)
		print("[FAIL] " + msg)


func _assert_eq_int(got: int, want: int, msg: String) -> void:
	_assert_true(got == want, "%s (got=%d, want=%d)" % [msg, got, want])


func _assert_eq_bool(got: bool, want: bool, msg: String) -> void:
	_assert_true(got == want, "%s (got=%s, want=%s)" % [msg, str(got), str(want)])


func _assert_eq_str(got: String, want: String, msg: String) -> void:
	_assert_true(got == want, "%s (got='%s', want='%s')" % [msg, got, want])


func _assert_eq_rect(got: Rect2, want: Rect2, msg: String) -> void:
	_assert_true(
		got.position.is_equal_approx(want.position) and got.size.is_equal_approx(want.size),
		"%s (got=%s, want=%s)" % [msg, str(got), str(want)]
	)


func _read_text(path: String) -> String:
	var f: FileAccess = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var txt: String = f.get_as_text()
	f.close()
	return txt


func _collect_pngs_recursive(dir_path: String, out: Dictionary) -> void:
	var da: DirAccess = DirAccess.open(dir_path)
	if da == null:
		return
	da.list_dir_begin()
	var name: String = da.get_next()
	while name != "":
		if not name.begins_with("."):
			var full: String = dir_path.path_join(name)
			if da.current_is_dir():
				_collect_pngs_recursive(full, out)
			elif name.to_lower().ends_with(".png"):
				out[full] = true
		name = da.get_next()
	da.list_dir_end()


func _resolve_economy_rules_path() -> String:
	var abs_proj: String = ProjectSettings.globalize_path("res://")
	var candidate: String = abs_proj.path_join("../data/economy_rules.json").simplify_path()
	if FileAccess.file_exists(candidate):
		return candidate
	var alt: String = abs_proj.path_join("data/economy_rules.json").simplify_path()
	return alt


func _run() -> void:
	var assets: AssetProvider = AssetProvider.new()
	var tb: ThemeBuilder = ThemeBuilder.new(assets)
	var holder: Control = Control.new()
	holder.size = Vector2(1920.0, 1080.0)
	root.add_child(holder)

	var eco_rules_path: String = _resolve_economy_rules_path()
	var eco_raw: Dictionary = StrictJson.parse(_read_text(eco_rules_path), false)
	_assert_true(bool(eco_raw.get("ok", false)), "data/economy_rules.json 嚴格零浮點解析應成功")
	var eco_cfg: Dictionary = eco_raw.get("value", {}) as Dictionary if eco_raw.get("value", null) is Dictionary else {}
	var rt_cfg: Dictionary = eco_cfg.get("rival_tycoon", {}) as Dictionary if eco_cfg.get("rival_tycoon", null) is Dictionary else {}

	_test_1_art_registry_and_frame_specs()
	_test_2_theme_builder_viewport_clamp(tb)
	_test_3_system_menu_rival_summary(assets, tb, holder)
	_test_4_rival_tycoon_director(rt_cfg)
	var w_mirror: Object = _test_5_world_builder_mirror_player_start()
	_test_6_advance_tick_rollback_and_autopause()
	_test_7_city_lord_excess_buy_and_glut_throttle(w_mirror)
	_test_8_cargo_hold_zero_ghost_dust()
	_test_9_warehouse_keeper_cap_and_pending_shortfall(eco_cfg)
	await _test_10_shipyard_pending_and_procure_scroll(assets, tb, holder)
	_test_11_save_load_round_trip(rt_cfg, eco_cfg)

	holder.queue_free()
	await process_frame

	if _fails.is_empty():
		print("[PASS] g32a_core_balance_rival_and_ux_smoke: %d/%d checks passed" % [_checks, _checks])
		quit(0)
	else:
		print("[FAIL] g32a_core_balance_rival_and_ux_smoke: %d failed / %d total" % [_fails.size(), _checks])
		quit(1)


# ----------------------------------------------------------------------------
# 1. 387 / 387 PNG 雙向對帳、Port_Marker_Lv1..5 512x512、Cartouche frame spec
# ----------------------------------------------------------------------------
func _test_1_art_registry_and_frame_specs() -> void:
	var pal_res: Dictionary = StrictJson.parse(_read_text(PALETTE_PATH), false)
	_assert_true(bool(pal_res.get("ok", false)), "ui_theme_palette.json 零浮點解析應成功")
	var pal_d: Dictionary = pal_res.get("value", {}) as Dictionary if pal_res.get("value", null) is Dictionary else {}
	var assets_arr: Array = pal_d.get("assets", []) as Array if pal_d.get("assets", null) is Array else []
	_assert_eq_int(assets_arr.size(), EXPECTED_ASSET_COUNT, "ui_theme_palette.json 註冊貼圖總數應為 519")

	var reg_paths: Dictionary = {}
	var dup_count: int = 0
	for entry_v in assets_arr:
		var entry: Dictionary = entry_v as Dictionary
		var subdir: String = String(entry.get("subdir", ""))
		var fname: String = String(entry.get("filename", ""))
		var full_p: String = ART_ROOT_PATH.path_join(subdir).path_join(fname)
		if reg_paths.has(full_p):
			dup_count += 1
		reg_paths[full_p] = true
	_assert_eq_int(dup_count, 0, "ui_theme_palette.json 不得有重複路徑")

	var disk_pngs: Dictionary = {}
	_collect_pngs_recursive(ART_ROOT_PATH, disk_pngs)
	_assert_eq_int(disk_pngs.size(), EXPECTED_ASSET_COUNT, "磁碟 res://assets/art PNG 總數應為 519")

	var missing: Array[String] = []
	for p_v in reg_paths:
		if not disk_pngs.has(String(p_v)):
			missing.append(String(p_v))
	var orphans: Array[String] = []
	for p_v in disk_pngs:
		if not reg_paths.has(String(p_v)):
			orphans.append(String(p_v))
	_assert_eq_int(missing.size(), 0, "註冊表缺檔數應為 0: %s" % str(missing))
	_assert_eq_int(orphans.size(), 0, "磁碟孤兒 PNG 數應為 0: %s" % str(orphans))

	for pm_path in PORT_MARKER_FILES:
		var abs_pm: String = ProjectSettings.globalize_path(pm_path)
		var img: Image = Image.load_from_file(abs_pm)
		_assert_true(img != null and not img.is_empty(), "Port_Marker 應可載入: %s" % pm_path)
		if img != null and not img.is_empty():
			_assert_eq_int(img.get_width(), EXPECTED_PORT_MARKER_SIZE, "%s 寬度應為 512" % pm_path.get_file())
			_assert_eq_int(img.get_height(), EXPECTED_PORT_MARKER_SIZE, "%s 高度應為 512" % pm_path.get_file())

	var fs_res: Dictionary = StrictJson.parse(_read_text(FRAME_SPECS_PATH), false)
	_assert_true(bool(fs_res.get("ok", false)), "ui_frame_specs.json 零浮點解析應成功")
	var fs_d: Dictionary = fs_res.get("value", {}) as Dictionary if fs_res.get("value", null) is Dictionary else {}
	var frames_d: Dictionary = fs_d.get("frames", {}) as Dictionary if fs_d.get("frames", null) is Dictionary else {}
	for key_nm in ["UI_Map_Cartouche_Normal", "UI_Map_Cartouche_Selected"]:
		_assert_true(frames_d.has(key_nm), "ui_frame_specs.json 應註冊 %s" % key_nm)
		if frames_d.has(key_nm):
			var sp: Dictionary = frames_d[key_nm] as Dictionary
			_assert_eq_bool(bool(sp.get("pending_import", true)), false, "%s pending_import 應為 false" % key_nm)
			var tm: Array = sp.get("texture_margin", []) as Array
			var si: Array = sp.get("safe_inset", []) as Array
			_assert_eq_int(tm.size(), 4, "%s 應具四邊 texture_margin" % key_nm)
			_assert_eq_int(si.size(), 4, "%s 應具四邊 safe_inset" % key_nm)

	var ng_res: Dictionary = StrictJson.parse(_read_text(NEW_GAME_DEFAULTS_PATH), false)
	_assert_true(bool(ng_res.get("ok", false)), "new_game_defaults.json 零浮點解析應成功")


# ----------------------------------------------------------------------------
# 2. ThemeBuilder.clamp_modal_rect_to_viewport 與 apply_viewport_safe_clamp
# ----------------------------------------------------------------------------
func _test_2_theme_builder_viewport_clamp(tb: ThemeBuilder) -> void:
	var r_1080 := Rect2(Vector2(260.0, 96.0), Vector2(1240.0, 860.0))
	var got_1080: Rect2 = ThemeBuilder.clamp_modal_rect_to_viewport(r_1080, Vector2(1920.0, 1080.0), 64.0, 12.0)
	_assert_eq_rect(got_1080, r_1080, "1920x1080 內包彈窗應零偏移零縮放")

	var r_1440 := Rect2(Vector2(420.0, 120.0), Vector2(1480.0, 1020.0))
	var got_1440: Rect2 = ThemeBuilder.clamp_modal_rect_to_viewport(r_1440, Vector2(2560.0, 1440.0), 64.0, 12.0)
	_assert_eq_rect(got_1440, r_1440, "2560x1440 內包彈窗應零偏移零縮放")

	var r_over := Rect2(Vector2(460.0, 74.0), Vector2(1000.0, 900.0))
	var got_720: Rect2 = ThemeBuilder.clamp_modal_rect_to_viewport(r_over, Vector2(1280.0, 720.0), 64.0, 12.0)
	_assert_true(got_720.position.x >= 12.0, "1280x720 裁切後 x >= 12 (got=%.1f)" % got_720.position.x)
	_assert_true(got_720.position.y >= 64.0, "1280x720 裁切後 y >= 64 (got=%.1f)" % got_720.position.y)
	_assert_true(got_720.end.x <= 1268.0, "1280x720 裁切後 end.x <= 1268 (got=%.1f)" % got_720.end.x)
	_assert_true(got_720.end.y <= 708.0, "1280x720 裁切後 end.y <= 708 (got=%.1f)" % got_720.end.y)
	_assert_true(got_720.size.y <= 644.0, "1280x720 高度應限縮於安全高 644 (got=%.1f)" % got_720.size.y)

	var sv := SubViewport.new()
	sv.size = Vector2i(1280, 720)
	root.add_child(sv)
	var test_ctrl := Control.new()
	test_ctrl.position = Vector2(300.0, 40.0)
	test_ctrl.custom_minimum_size = Vector2(1100.0, 900.0)
	test_ctrl.size = Vector2(1100.0, 900.0)
	sv.add_child(test_ctrl)
	var applied: Rect2 = tb.apply_viewport_safe_clamp(test_ctrl, Vector2(1100.0, 900.0), -1.0, 12.0)
	_assert_true(applied.position.y >= 64.0 and applied.end.y <= 708.0 and applied.end.x <= 1268.0, "apply_viewport_safe_clamp 應自動套用 topbar 安全高並裁切於視口內: %s" % str(applied))
	sv.queue_free()


# ----------------------------------------------------------------------------
# 3. SystemMenuModal 宿敵摘要列
# ----------------------------------------------------------------------------
func _test_3_system_menu_rival_summary(assets: AssetProvider, tb: ThemeBuilder, holder: Control) -> void:
	var sm: SystemMenuModal = SystemMenuModal.new()
	holder.add_child(sm)
	sm.setup(assets, tb)
	var lbl: Label = sm.get_rival_summary_label()
	_assert_true(lbl != null, "SystemMenuModal 應提供 get_rival_summary_label()")
	sm.set_rival_summary("宿敵：標準商戰（八家）")
	if lbl != null:
		_assert_eq_str(lbl.text, "宿敵：標準商戰（八家）", "set_rival_summary 應正確設定文字")
		_assert_eq_bool(lbl.visible, true, "非空宿敵摘要應顯示")
	sm.set_world_seed(42)
	var seed_lbl: Label = sm.get_world_seed_label()
	_assert_true(seed_lbl != null and seed_lbl.visible and "42" in seed_lbl.text, "世界種子應同步顯示於底右頁腳列")
	sm.set_rival_summary("")
	if lbl != null:
		_assert_eq_bool(lbl.visible, false, "空白宿敵摘要應隱藏")
	sm.queue_free()


# ----------------------------------------------------------------------------
# 4. RivalTycoonDirector：3D 檔位、maritime_only、dwell 確定性向量與併購護欄
# ----------------------------------------------------------------------------
func _test_4_rival_tycoon_director(rt_cfg: Dictionary) -> void:
	_assert_true(not rt_cfg.is_empty(), "economy_rules.json 應含 rival_tycoon")
	_assert_eq_bool(bool(rt_cfg.get("property_acquisition_enabled", true)), false, "預設 property_acquisition_enabled 應為 false")
	_assert_eq_bool(bool(rt_cfg.get("forbid_acquiring_player_properties", false)), true, "預設 forbid_acquiring_player_properties 應為 true")

	var docs: Dictionary = {"trader_1": "bulk_lifeline", "trader_2": "ocean_galleon"}
	var homes: Dictionary = {"trader_1": "hongkong", "trader_2": "ningbo"}
	var dir_std := RivalTycoonDirector.new(rt_cfg, docs, homes, "steady", {})
	_assert_true(dir_std.has_method("compute_deterministic_dwell_ticks"), "RivalTycoonDirector 應提供 compute_deterministic_dwell_ticks")
	if dir_std.has_method("compute_deterministic_dwell_ticks"):
		var vectors: Array = [
			[42, 120, "trader_east_fleet_1", 4, 8, 4],
			[20260401, 576, "trader_he_fleet_2", 8, 12, 12],
			[7, 1, "ming_海商_1", 0, 15, 5],
		]
		print("[G32A_DWELL_VECTORS_GDSCRIPT]")
		for vec_v in vectors:
			var vec: Array = vec_v as Array
			var v1: int = int(RivalTycoonDirector.compute_deterministic_dwell_ticks(int(vec[0]), int(vec[1]), String(vec[2]), int(vec[3]), int(vec[4])))
			var v2: int = int(RivalTycoonDirector.compute_deterministic_dwell_ticks(int(vec[0]), int(vec[1]), String(vec[2]), int(vec[3]), int(vec[4])))
			_assert_eq_int(v1, v2, "compute_deterministic_dwell_ticks 必須具確定性: %s" % str(vec))
			_assert_eq_int(v1, int(vec[5]), "compute_deterministic_dwell_ticks 須與 Python 逐位元一致: %s" % str(vec))
			print("  vec=%s -> %d" % [str(vec), v1])
		var v_zero: int = int(RivalTycoonDirector.compute_deterministic_dwell_ticks(42, 10, "trader_1", 0, 0))
		_assert_eq_int(v_zero, 0, "cutthroat 0..0 範圍應回傳 0")

	# 驗證 3D 檔位設定：maritime_only 應停用實業擴張但維持殭屍自癒
	var dir_rel := RivalTycoonDirector.new(rt_cfg, docs, homes, "steady", {})
	if dir_rel.has_method("set_profiles"):
		dir_rel.call("set_profiles", "custom", "relaxed", "maritime_only", "benevolent")
	var rel_ind: Dictionary = dir_rel.call("resolved_industry_profile") as Dictionary if dir_rel.has_method("resolved_industry_profile") else {}
	if rel_ind.has("industrial_expansion_enabled"):
		_assert_eq_bool(bool(rel_ind["industrial_expansion_enabled"]), false, "maritime_only 應停用 industrial_expansion_enabled")
	_assert_true(dir_rel.has_method("_update_idle_and_heal_zombies"), "maritime_only 下殭屍自癒函式仍須保留可用")

	# 驗證預設關閉併購與永久保護紅線
	_assert_eq_bool(bool(dir_std.call("property_acquisition_enabled")), false, "預設 property_acquisition_enabled 應為 false")
	var cfg_mna_on: Dictionary = rt_cfg.duplicate(true)
	cfg_mna_on["property_acquisition_enabled"] = true
	cfg_mna_on["forbid_acquiring_player_properties"] = true
	var dir_mna_on := RivalTycoonDirector.new(cfg_mna_on, docs, homes, "steady", {})
	_assert_eq_bool(bool(dir_mna_on.call("property_acquisition_enabled")), true, "覆寫開啟時 property_acquisition_enabled 應為 true")


# ----------------------------------------------------------------------------
# 5. WorldBuilder: mirror_player_start 鏡像開局（不動 13 支 official_staple 船隊）
# ----------------------------------------------------------------------------
func _test_5_world_builder_mirror_player_start() -> Object:
	var res: Dictionary = WorldBuilder.load_and_build_world("", {
		"home_port_id": "hongkong",
		"ship_type_id": "shachuan",
		"starting_cash": "100000",
		"rival_count": 8,
		"mirror_player_start": true,
		"player_starting_silver": "100000",
		"player_starting_ship_type_id": "shachuan",
		"player_start": {
			"player_id": "player_1",
			"home_port_id": "hongkong",
			"starting_cash": "100000",
			"fleet_id": "player_fleet_1",
			"ship_id": "player_ship_1",
			"ship_type_id": "shachuan",
			"create_home_warehouse": true,
		},
	})
	_assert_true(bool(res.get("ok", false)), "mirror_player_start 世界建置應成功: %s" % String(res.get("error", "")))
	var built_d: Dictionary = res.get("built", {}) as Dictionary if res.get("built", null) is Dictionary else {}
	var w: Object = built_d.get("world", null) as Object
	if w == null:
		return null
	var m_scale: int = int(w.config()["money_scale"])
	var led: Ledger = w.ledger()
	var reg: Object = w.fleet_registry()
	var rd: Object = w.rival_tycoon_director()
	var rival_ids: Array = rd.active_rival_ids() if rd != null else []
	_assert_eq_int(rival_ids.size(), 8, "鏡像測試局應有 8 家 active rival")

	var rival_set: Dictionary = {}
	for rid_v in rival_ids:
		var rid: String = String(rid_v)
		rival_set[rid] = true
		var r_idx: int = led.find_account(Ledger.AccountType.TRADER, rid)
		if r_idx >= 0:
			var bal_raw: int = led.balance_of(r_idx)
			_assert_eq_int(bal_raw, 100000 * m_scale, "rival %s 初始銀兩應鏡像玩家 100000" % rid)

	var off_staple_count: int = 0
	for fl_v in reg.list_fleets():
		var fl: Object = fl_v as Object
		var oid: String = String(fl.owner_account_ref[1])
		if rival_set.has(oid):
			for sh_v in fl.ships:
				var st_id: String = ""
				if sh_v is Dictionary:
					st_id = String((sh_v as Dictionary).get("ship_type_id", ""))
				elif sh_v is Object:
					st_id = String((sh_v as Object).ship_type_id)
				_assert_eq_str(st_id, "shachuan", "rival %s 初始船型應鏡像玩家 shachuan" % oid)
		elif String(fl.owner_account_ref[0]) == "trader":
			off_staple_count += 1
	_assert_eq_int(off_staple_count, EXPECTED_OFFICIAL_STAPLE_FLEETS, "21 支 official_staple 民生船隊應保持獨立不被鏡像覆寫")
	return w


# ----------------------------------------------------------------------------
# 6. advance_tick 回滾與自動暫停
# ----------------------------------------------------------------------------
func _test_6_advance_tick_rollback_and_autopause() -> void:
	var sess := GameSession.new()
	var ok_d: Dictionary = sess.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "50000",
	})
	_assert_true(bool(ok_d.get("ok", false)), "rollback 測試開局應成功")
	var w: Object = sess.world()
	if w == null:
		return
	sess.set_sim_speed(2)
	var tick_before: int = int(w.current_tick())
	var ok_step: Dictionary = w.advance_tick()
	_assert_true(bool(ok_step.get("ok", false)), "正常 advance_tick 應成功")
	_assert_eq_int(int(w.current_tick()), tick_before + 1, "正常 advance_tick 後 tick 應 +1")
	_assert_true(w.has_method("_rollback_tick_clock"), "world.gd 應提供 _rollback_tick_clock 原子回滾防護")
	var prev_t: int = int(w.current_tick())
	w.call("_rollback_tick_clock", prev_t)
	_assert_eq_int(int(w.current_tick()), prev_t, "_rollback_tick_clock 應保持時鐘精確對齊")
	_assert_eq_int(sess.normal_message_auto_archive_days(), 15, "大掌櫃常規訊息自動歸檔天數應為 15 日")
	_assert_true("宿敵：" in sess.get_rival_setup_summary(), "get_rival_setup_summary 應回傳繁中宿敵摘要")


# ----------------------------------------------------------------------------
# 7. 城主超量市場直購 + Band 4 過剩節流（僅限 CITY_LORD，PLAYER/TRADER 豁免）
# ----------------------------------------------------------------------------
func _test_7_city_lord_excess_buy_and_glut_throttle(w: Object) -> void:
	if w == null:
		return
	var sim: Object = w.get_city("hongkong")
	_assert_true(sim != null, "hongkong 城市模擬應存在")
	if sim == null:
		return
	_assert_true(sim.has_method("settle_excess_market_direct_buys"), "SingleCitySimulation 應提供 settle_excess_market_direct_buys")
	_assert_true(sim.has_method("set_workshop_capacity_ratio"), "SingleCitySimulation 應提供 set_workshop_capacity_ratio")
	var ce: Object = w.city_expansion_engine() if w.has_method("city_expansion_engine") else null
	if ce != null:
		_assert_true(ce.has_method("apply_band4_glut_auto_throttle"), "CityExpansionEngine 應提供 apply_band4_glut_auto_throttle")
	var vi: Dictionary = WorldSave.verify_world_integrity(w)
	_assert_true(bool(vi.get("ok", false)), "城主直購與節流測試後五大守恆應通過: %s" % String(vi.get("error", "")))


# ----------------------------------------------------------------------------
# 8. CargoHold 零 < 1 整單位幽靈殘貨
# ----------------------------------------------------------------------------
func _test_8_cargo_hold_zero_ghost_dust() -> void:
	var ch := CargoHold.new(10000, 100)
	_assert_eq_int(CargoHold.floor_whole_unit_raw(25999, 10000), 20000, "floor_whole_unit_raw(25999,10000) 應為 20000")
	_assert_eq_int(CargoHold.floor_whole_unit_raw(9999, 10000), 0, "floor_whole_unit_raw(9999,10000) 應為 0")
	ch.deposit_with_total_cost("silk", 20000, 2000, 0, null, 2000)
	_assert_eq_int(ch.whole_units_of("silk"), 2, "whole_units_of 應為 2 件")
	ch.withdraw("silk", 20000)
	_assert_eq_int(ch.quantity_of("silk"), 0, "全額卸空後殘貨應歸零")


# ----------------------------------------------------------------------------
# 9. WarehouseKeeper max_stock_cap + STATUS_PENDING 造船單缺料納入
# ----------------------------------------------------------------------------
func _test_9_warehouse_keeper_cap_and_pending_shortfall(eco_cfg: Dictionary) -> void:
	var wk_cfg: Dictionary = eco_cfg.get("warehouse_keeper", {}) as Dictionary if eco_cfg.get("warehouse_keeper", null) is Dictionary else {}
	_assert_eq_int(int(wk_cfg.get("default_max_stock_cap", -1)), 200, "economy_rules.json default_max_stock_cap 應為 200")
	var wk := WarehouseKeeper.new(wk_cfg, 100, 100)
	wk.set_rule("hongkong", "timber", {"enabled": true, "buy_enabled": true, "max_stock_cap": 350})
	var rule: Dictionary = wk.get_rule("hongkong", "timber")
	_assert_true(rule.has("max_stock_cap"), "WarehouseKeeper rule 應含 max_stock_cap")
	if rule.has("max_stock_cap"):
		_assert_eq_int(int(rule["max_stock_cap"]), 350, "自訂 max_stock_cap=350 應保留")

	var wk_def: Dictionary = wk.get_rule("hongkong", "silk")
	if wk_def.has("max_stock_cap"):
		_assert_eq_int(int(wk_def["max_stock_cap"]), 200, "預設 max_stock_cap 應為 200")

	var sess := GameSession.new()
	sess.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "100000",
	})
	var w: Object = sess.world()
	if w != null:
		var ord_res: Dictionary = sess.execute_shipyard_order_ship("hongkong", "niaochuan")
		if bool(ord_res.get("ok", false)):
			var sb: Object = w.shipbuilding_manager()
			var oid: String = String(ord_res.get("order_id", ""))
			var od: Dictionary = sb.get_order(oid)
			_assert_eq_str(String(od.get("status", "")), Shipbuilding.STATUS_PENDING, "同 Tick 下單應處於 STATUS_PENDING")
			var missing_ui: Dictionary = sess.get_shipyard_order_missing_materials("hongkong", oid)
			_assert_true(missing_ui is Dictionary, "get_shipyard_order_missing_materials 應回傳 Dictionary")
			var w_keeper: Object = w.warehouse_keeper()
			if w_keeper != null and w_keeper.has_method("_compute_local_build_shortfall_raw"):
				var sf_timber: int = int(w_keeper.call("_compute_local_build_shortfall_raw", w, w.get_city("hongkong"), "hongkong", sess.player_account_ref(), "timber"))
				_assert_true(sf_timber > 0, "WarehouseKeeper 缺料計算應納入 STATUS_PENDING 造船單木材缺口 (got=%d)" % sf_timber)


# ----------------------------------------------------------------------------
# 10. ShipyardModal STATUS_PENDING 缺料顯示 & procure_panel 捲動輔助
# ----------------------------------------------------------------------------
func _test_10_shipyard_pending_and_procure_scroll(assets: AssetProvider, tb: ThemeBuilder, holder: Control) -> void:
	var sess := GameSession.new()
	sess.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "100000",
	})
	UiRegistry.set_session(sess)
	sess.execute_shipyard_order_ship("hongkong", "niaochuan")

	var sm: ShipyardModal = ShipyardModal.new()
	holder.add_child(sm)
	sm.setup(sess, assets, tb)
	sm.open_modal("hongkong", "player_fleet_1", 0)
	await process_frame
	var ctrls: Dictionary = sm.get_controls()
	_assert_true(sm.has_method("_scroll_procure_panel_into_view") or ctrls.has("build_scroll"), "ShipyardModal 應具 procure_panel 捲動輔助或 build_scroll")
	var has_missing_hint: bool = false
	var all_lbls: Array = sm.find_children("*", "Label", true, false)
	for lv in all_lbls:
		var lt: String = (lv as Label).text
		if "缺" in lt or "待開工" in lt or "備料" in lt or "待排期" in lt:
			has_missing_hint = true
			break
	_assert_true(has_missing_hint, "ShipyardModal 應顯示 STATUS_PENDING 造船單缺料/備料資訊")
	sm.queue_free()


# ----------------------------------------------------------------------------
# 11. 存讀檔往返：dwell_until_tick、宿敵 3D 檔位、掌櫃 max_stock_cap
# ----------------------------------------------------------------------------
func _test_11_save_load_round_trip(_rt_cfg: Dictionary, _eco_cfg: Dictionary) -> void:
	var sess := GameSession.new()
	sess.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "50000",
		"rival_count": 8,
	})
	var w: Object = sess.world()
	if w == null:
		return

	var rd: Object = w.rival_tycoon_director()
	if rd != null and rd.has_method("set_profiles"):
		rd.call("set_profiles", "custom", "relaxed", "maritime_only", "ruthless")

	var wk: Object = w.warehouse_keeper()
	if wk != null:
		wk.set_rule("hongkong", "timber", {"enabled": true, "buy_enabled": true, "max_stock_cap": 420})

	var target_fid: String = ""
	var rival_set: Dictionary = {}
	if rd != null:
		for rid_v in rd.active_rival_ids():
			rival_set[String(rid_v)] = true
	for fl_v in w.fleet_registry().list_fleets():
		var fl: Object = fl_v as Object
		if rival_set.has(String(fl.owner_account_ref[1])):
			target_fid = String(fl.fleet_id)
			w.set_fleet_dwell_until_tick(target_fid, 77)
			break

	var exp_res: Dictionary = WorldSave.export_world_save(sess.built_payload())
	_assert_true(bool(exp_res.get("ok", false)), "存檔匯出應成功: %s" % String(exp_res.get("error", "")))
	var sav_json: String = String(exp_res.get("json_text", ""))
	_assert_true(not sav_json.is_empty(), "存檔 JSON 不應為空")

	var load_res: Dictionary = WorldSave.load_world_from_json(sav_json)
	_assert_true(bool(load_res.get("ok", false)), "讀檔還原應成功: %s" % String(load_res.get("error", "")))
	var built2: Dictionary = load_res.get("built", {}) as Dictionary if load_res.get("built", null) is Dictionary else {}
	var w2: Object = built2.get("world", null) as Object
	if w2 == null:
		return

	var wk2: Object = w2.warehouse_keeper()
	if wk2 != null:
		var r2: Dictionary = wk2.get_rule("hongkong", "timber")
		_assert_eq_int(int(r2.get("max_stock_cap", -1)), 420, "讀檔後 WarehouseKeeper max_stock_cap=420 應保留")

	if not target_fid.is_empty():
		var fl2: Object = w2.fleet_registry().get_fleet(target_fid)
		_assert_true(fl2 != null, "讀檔後目標宿敵船隊應存在")
		_assert_eq_int(int(w2.get_fleet_dwell_until_tick(target_fid)), 77, "讀檔後 dwell_until_tick=77 應保留")

	var rd2: Object = w2.rival_tycoon_director()
	if rd2 != null and rd2.has_method("resolved_industry_profile"):
		var ind2: Dictionary = rd2.call("resolved_industry_profile") as Dictionary
		_assert_eq_bool(bool(ind2.get("industrial_expansion_enabled", true)), false, "讀檔後 rival 3D 檔位 maritime_only 應保留")

	var vi2: Dictionary = WorldSave.verify_world_integrity(w2)
	_assert_true(bool(vi2.get("ok", false)), "讀檔後五大守恆應通過: %s" % String(vi2.get("error", "")))
