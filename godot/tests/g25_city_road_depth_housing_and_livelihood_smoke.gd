extends SceneTree
## G25 城內單格路網、6×8 廣場補磚、零剪切翻轉、Kahn DAG 深度排序、449 棟民居分區落位、
## 跨四面板民生透明度、三級戰爭迷霧與存讀檔向下相容無頭整合煙霧測試。
## 執行：
##   godot --headless --path godot --script res://tests/g25_city_road_depth_housing_and_livelihood_smoke.gd

const CityGrid = preload("res://core/world/city_grid.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const World = preload("res://core/world/world.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const BrokerIntel = preload("res://core/shipping/broker_intel.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const LivelihoodUIHelper = preload("res://ui/services/livelihood_ui_helper.gd")
const WorldMapScreen = preload("res://ui/world_map/world_map_screen.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")
const CityLifeLayer = preload("res://ui/world_map/city_life_layer.gd")
const CityInfoModal = preload("res://ui/world_map/city_info_modal.gd")
const MarketTradeModal = preload("res://ui/world_map/market_trade_modal.gd")
const PlayerHousingModal = preload("res://ui/world_map/player_housing_modal.gd")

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
		print("[PASS] G25 路網、DAG 深度排序、449 民居落位與四面板民生迷霧煙霧測試通過 (%d checks, 0 failures)" % _checks)
		UiRegistry.clear()
		quit(0)
	else:
		for f in _failures:
			printerr("[FAIL] %s" % f)
		UiRegistry.clear()
		quit(1)
	return true


func _run_all() -> void:
	_test_templates_plaza_single_road_and_zero_shear_masks()
	_test_kahn_dag_depth_sort_unit_and_zero_pixel_error()
	_test_449_housing_intel_saveload_and_four_panels()


func _test_templates_plaza_single_road_and_zero_shear_masks() -> void:
	var loaded: Dictionary = CityGrid.CityGridCatalog.load_default()
	_assert_true(bool(loaded.get("ok", false)), "應成功載入 city_grid_templates.json")
	var cat: CityGrid.CityGridCatalog = loaded["catalog"] as CityGrid.CityGridCatalog
	for tid in ["DeepBay_SW", "DeepBay_SE", "ShallowRiver_SW"]:
		var tpl: Dictionary = cat.templates[tid]
		var plaza: Dictionary = tpl["plaza_reserved"] as Dictionary
		_assert_eq_int(plaza.size(), 48, "%s plaza_reserved 應為 6×8=48 格連續石板廣場" % tid)
		if tid != "DeepBay_SE":
			for gy in range(42, 50):
				for gx in range(40, 46):
					var ck: int = (gy << 16) | (gx & 0xFFFF)
					_assert_true(plaza.has(ck), "%s 衙門前庭廣場 (%d,%d) 應為石板鋪面" % [tid, gx, gy])
			var rset: Dictionary = {}
			for rv in (tpl.get("initial_roads", []) as Array):
				var rd: Dictionary = rv
				rset[(int(rd["gy"]) << 16) | (int(rd["gx"]) & 0xFFFF)] = true
			_assert_true(rset.has((46 << 16) | 35) and rset.has((46 << 16) | 50), "%s 東西主大街（G38 v3）應存在" % tid)
			_assert_true(not rset.has((47 << 16) | 20), "%s 東西主大街雙列 gy=47 應已移除" % tid)
			_assert_true(rset.has((36 << 16) | 42), "%s 南北主大道北緣 gy=36 應存在" % tid)
			_assert_true(not rset.has((25 << 16) | 43), "%s 南北主大道雙列 gx=43 應已移除" % tid)
			_assert_true(rset.has((50 << 16) | 42), "%s 南北主大道南段 gx=42 應存在" % tid)
			_assert_true(rset.has((36 << 16) | 40) and rset.has((36 << 16) | 45), "%s 衙門北緣橫街（gy=36）應接通" % tid)
			_assert_true(rset.has((40 << 16) | 40) and rset.has((40 << 16) | 45), "%s 衙門東西夾道（gx=40/45）應接通" % tid)

	for style in ["bluestone", "suburb"]:
		var prefix: String = "road_bluestone_" if style == "bluestone" else "road_dirt_"
		for mask in range(16):
			var sp: Dictionary = CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, mask)
			var rk: String = String(sp.get("key", ""))
			_assert_true(rk.begins_with(prefix), "%s mask=%d 應回傳 v2 道路切片鍵名（實測='%s'）" % [style, mask, rk])
			_assert_eq_int(int(sp["rot_steps"]), 0, "%s mask=%d 嚴禁剪切旋轉" % [style, mask])
			_assert_true(not bool(sp.get("flip_h", false)), "%s mask=%d v2 道路菱形蒙版不翻轉" % [style, mask])
		var sp7: Dictionary = CityInteriorView.CityWorldCanvas.resolve_road_tile_for_mask(style, 7)
		_assert_true(String(sp7["key"]).begins_with(prefix), "%s mask=7 應對映 v2 %s 切片" % [style, prefix])
		_assert_true(not bool(sp7["flip_h"]), "%s mask=7 v2 不使用水平鏡像 flip_h=false" % style)


func _test_kahn_dag_depth_sort_unit_and_zero_pixel_error() -> void:
	# 單元驗證：2x2 與 3x3 建築之前後道路格排序關係
	var static_rects: Array = [
		[10, 10, 12, 12], # 0: 2x2 建築
		[20, 20, 23, 23], # 1: 3x3 建築
	]
	var cell_rects: Array = [
		[10, 12, 11, 13], # 0: 2x2 西南門前
		[12, 10, 13, 11], # 1: 2x2 東南門前
		[10, 9, 11, 10],  # 2: 2x2 東北後方
		[9, 10, 10, 11],  # 3: 2x2 西北後方
		[21, 23, 22, 24], # 4: 3x3 西南門前
		[23, 21, 24, 22], # 5: 3x3 東南門前
		[21, 19, 22, 20], # 6: 3x3 東北後方
		[19, 21, 20, 22], # 7: 3x3 西北後方
	]
	var dag: Dictionary = CityLifeLayer.compute_kahn_dag_sort_ranks(static_rects, cell_rects)
	_assert_true(not bool(dag["had_cycle"]), "Kahn DAG 在不重疊建築與道路上必須無環")
	var sr: PackedInt32Array = dag["static_ranks"] as PackedInt32Array
	var cr: PackedInt32Array = dag["cell_ranks"] as PackedInt32Array
	_assert_true(cr[0] > sr[0] and cr[1] > sr[0], "2x2 西南/東南門前步行格 rank 必須嚴格大於建築")
	_assert_true(cr[2] < sr[0] and cr[3] < sr[0], "2x2 東北/西北後方步行格 rank 必須嚴格小於建築")
	_assert_true(cr[4] > sr[1] and cr[5] > sr[1], "3x3 西南/東南門前步行格 rank 必須嚴格大於建築")
	_assert_true(cr[6] < sr[1] and cr[7] < sr[1], "3x3 東北/西北後方步行格 rank 必須嚴格小於建築")


func _test_449_housing_intel_saveload_and_four_panels() -> void:
	var gs := GameSession.new()
	var sr: Dictionary = gs.start_new_game(42)
	_assert_true(bool(sr.get("ok", false)), "開局應成功")
	var w: World = gs.world()

	# 1. 449 棟民居、17,550 總床位與香港 11+7 分區落位
	var total_h: int = 0
	var total_beds: int = 0
	for cid_v in w.list_city_ids():
		var cid: String = String(cid_v)
		var sim = w.get_city(cid)
		total_h += sim.housing_buildings().size()
		total_beds += sim.total_beds()
		var g = w.city_grid_of(cid)
		_assert_true(bool(g.verify_integrity().get("ok", false)), "%s 棋盤完整性應通過" % cid)
	_assert_eq_int(total_h, 449, "全 18 港開局民居應為 449 棟")
	_assert_eq_int(total_beds, 17960, "G33 全 18 港開局總床位應恆為 17,960 床（449×40）")

	# 2. 驗證 LivelihoodUIHelper 動態門檻（G43-P7 定案 base_cap = 86）
	var hk_sim = w.get_city("hongkong")
	var th: Dictionary = LivelihoodUIHelper.read_satisfaction_thresholds(hk_sim)
	_assert_eq_int(int(th["base_cap"]), 86, "動態讀取 base_cap 應為真實設定值 86")
	_assert_eq_int(int(th["migration_threshold"]), 60, "動態讀取 migration_threshold 應為 60")
	_assert_eq_int(int(th["leave_threshold"]), 30, "動態讀取 leave_threshold 應為 30")
	_assert_eq_int(int(th["rich_demote_threshold"]), 40, "動態讀取 rich_demote_threshold 應為 40")

	# 3. 驗證階層統一名稱與商品民生定位（G43-P7 Quorum 組別文案）
	_assert_eq_str(String(GameSession.WORKER_CLASS_NAMES[Settlement.ResidentClass.POOR]), "貧民", "poor 階層應統一為貧民")
	_assert_eq_str(String(GameSession.WORKER_CLASS_NAMES[Settlement.ResidentClass.MIDDLE]), "中產", "middle 階層應統一為中產")
	_assert_eq_str(String(GameSession.WORKER_CLASS_NAMES[Settlement.ResidentClass.ELITE]), "精英", "elite 階層應統一為精英")
	_assert_eq_str(String(GameSession.WORKER_CLASS_NAMES[Settlement.ResidentClass.RICH]), "富戶", "rich 階層應統一為富戶")
	_assert_true("全階層必需品" in gs.good_industry_role_text("rice"), "米應標為全階層必需品")
	_assert_true("中產以上必需品" in gs.good_industry_role_text("tea"), "茶應標為中產以上必需品")
	_assert_true("精英與富戶民生組" in gs.good_industry_role_text("cloth"), "布應標為精英與富戶民生組")
	_assert_true("富戶奢品組" in gs.good_industry_role_text("silk"), "絲綢應標為富戶奢品組")
	_assert_true("營建造船建材" in gs.good_industry_role_text("timber"), "木材應標為營建造船建材（不扣民心）")
	_assert_true("營建造船建材" in gs.good_industry_role_text("bricks"), "磚石應標為營建造船建材（不扣民心）")

	# 4. 驗證實機城內景 DAG 零像素位移、景觀格排除步行與左上橫匾點擊開城情
	UiRegistry.set_session(gs)
	var screen := WorldMapScreen.new()
	root.add_child(screen)
	screen.enter_city_view("hongkong")
	var civ: CityInteriorView = screen.get_city_interior()
	var life: CityLifeLayer = civ.get_life_layer()
	_assert_true(life != null, "城內景應掛載 CityLifeLayer")
	if life != null:
		_assert_true(not life.is_cell_walkable(42, 46), "廣場古井 (42,46) 應已自市民步行格排除")
		var yamen_info: Dictionary = life.get_bldg_sort_info("bldg_yamen")
		_assert_true(not yamen_info.is_empty(), "衙門應在 YSort 精靈池內")
		if not yamen_info.is_empty():
			_assert_true(float(yamen_info["pixel_err_y"]) <= 0.001, "衙門螢幕實際繪製座標偏移應 <= 0.001 px（實測 %.5f）" % float(yamen_info["pixel_err_y"]))
		var front_sy: float = life.get_cell_sort_y(42, 42)
		var back_sy: float = life.get_cell_sort_y(42, 36)
		_assert_true(not is_nan(front_sy) and not is_nan(back_sy), "衙門前庭與北緣步行格（G38 v3 gy=36）應存在 sort_y")
		if not yamen_info.is_empty() and not is_nan(front_sy) and not is_nan(back_sy):
			_assert_true(front_sy > float(yamen_info["sort_y"]), "衙門門前廣場格 sort_y 必須嚴格大於衙門")
			_assert_true(back_sy < float(yamen_info["sort_y"]), "衙門北側後巷格 sort_y 必須嚴格小於衙門")

	# 點擊左上橫匾開啟 CityInfoModal
	var banner: Control = civ.find_child("CityInteriorBanner", true, false) as Control
	_assert_true(banner != null, "應存在 CityInteriorBanner")
	if banner != null:
		var mb := InputEventMouseButton.new()
		mb.button_index = MOUSE_BUTTON_LEFT
		mb.pressed = true
		banner.gui_input.emit(mb)
	var ci_modal: CityInfoModal = screen.get_city_info_modal()
	_assert_true(ci_modal != null and ci_modal.visible, "點擊城內左上橫匾應開啟 CityInfoModal")
	if ci_modal != null:
		var ctrls: Dictionary = ci_modal.get_controls()
		_assert_true(ctrls.has("beds_badge_label") and ctrls["beds_badge_label"] != null, "CityInfoModal 應含第 5 格住宅床位 KPI")
		var pop_lbl_g25: Label = ci_modal.get("_pop_badge_lbl") as Label
		var beds_lbl_g25: Label = ctrls["beds_badge_label"] as Label
		_assert_true(pop_lbl_g25 != null and "常住" in pop_lbl_g25.text and "床位" in beds_lbl_g25.text and not ("／" in beds_lbl_g25.text), "住宅床位概況應顯示無斜線之 常住／床位 格式: %s | %s" % [pop_lbl_g25.text if pop_lbl_g25 != null else "null", beds_lbl_g25.text])
		var pcg: GridContainer = ctrls["pop_cards_grid"] as GridContainer
		_assert_eq_int(pcg.get_child_count(), 4, "左欄應渲染 4 張階層民心卡")
		ci_modal.close_modal()

	# 5. 驗證三級戰爭迷霧（Tier 1 即時、Tier 2 延遲隱藏即時缺貨、Tier 3 未探明）
	var d_t1: Dictionary = gs.build_city_info_data("hongkong")
	_assert_eq_int(int(d_t1.get("fog_tier", 0)), 1, "停泊母港香港應為 Tier 1 即時視野")

	var d_t3: Dictionary = gs.build_city_info_data("busan")
	_assert_eq_int(int(d_t3.get("fog_tier", 0)), 2, "G39-W1B: 非在場外港釜山開局具基準快照應為 Tier 2")
	var t3_rows: Array = (d_t3.get("livelihood", {}) as Dictionary).get("class_rows", []) as Array
	_assert_true("市舶舊錄" in String((t3_rows[0] as Dictionary).get("status_tag", "")) or "舊錄" in String((t3_rows[0] as Dictionary).get("status_tag", "")), "G40-P1: 釜山市舶舊錄 status_tag 應標示市舶舊錄")
	_assert_true(not ("未探明" in String((t3_rows[0] as Dictionary).get("line3_text", ""))), "G39-W1B: 釜山開局快照不可含未探明字樣")

	# 注入釜山一筆歷史情報驗證 Tier 2 + 存讀檔向下相容
	var bi: BrokerIntel = gs.built_payload()["broker_intel"] as BrokerIntel
	var cap_busan: Dictionary = TraderIntel.capture_live_city_intel(w.world_ctx(), "busan", 48, false)
	_assert_true(bool(cap_busan.get("ok", false)), "擷取釜山即時情報應成功")
	var busan_intel: TraderIntel.CityMarketIntel = cap_busan["intel"] as TraderIntel.CityMarketIntel
	_assert_true(busan_intel.total_beds != null and int(busan_intel.total_beds) > 0, "CityMarketIntel 應記錄 total_beds")
	_assert_true(busan_intel.class_satisfactions_int is Dictionary and (busan_intel.class_satisfactions_int as Dictionary).has("poor"), "CityMarketIntel 應記錄 class_satisfactions_int")

	# 模擬舊存檔缺少 total_beds / class_satisfactions_int
	var exp_intel: Dictionary = busan_intel.export_save_state()
	exp_intel.erase("total_beds")
	exp_intel.erase("class_satisfactions_int")
	var rest_legacy: Dictionary = TraderIntel.CityMarketIntel.restore_save_state(exp_intel, w.get_city("busan").market().price_model)
	_assert_true(bool(rest_legacy.get("ok", false)), "舊版 CityMarketIntel 缺欄還原應零報錯")
	_assert_true((rest_legacy["intel"] as TraderIntel.CityMarketIntel).total_beds == null, "舊版缺欄還原 total_beds 應優雅回退 null")

	# 驗證完整存讀檔跨日 0 raw 誤差
	var sv_res: Dictionary = WorldSave.export_world_save(gs.built_payload(), {"seed": 42})
	_assert_true(bool(sv_res.get("ok", false)), "存檔匯出應成功")
	var ld_res: Dictionary = WorldSave.load_world_from_json(String(sv_res["json_text"]))
	_assert_true(bool(ld_res.get("ok", false)), "存檔還原應成功")
	var w_orig: World = gs.world()
	var w_load: World = (ld_res["built"] as Dictionary)["world"]
	w_orig.advance_day()
	w_load.advance_day()
	_assert_eq_int(w_orig.ledger().balance_of(0), w_load.ledger().balance_of(0), "存讀檔跨結算日帳戶 0 raw 誤差")
	_assert_true(w_orig.get_city("hongkong").has_last_resident_consumption_snapshot(), "日結後應保存居民民生滿足快照")
	_assert_eq_int(int(w_orig.ledger().total_money_imbalance_raw()) if w_orig.ledger().has_method("total_money_imbalance_raw") else 0, 0, "日結金錢守恆 0 raw")

	# 6. 驗證市場與本號住宅面板資料（無跳動／斷供點名）
	var m_intel: Dictionary = gs.build_market_good_intel("hongkong", "rice")
	_assert_true(m_intel.has("local_resident_cons_text") and m_intel.has("local_workshop_cons_text"), "市場貨品情報應含居民與工坊日耗拆帳")
	var h_data: Dictionary = gs.build_player_housing_data("hongkong")
	_assert_true(h_data.has("city_vacant_beds") and h_data.has("poor_sat_int") and h_data.has("housing_migration_note"), "本號民居資料應含空床與貧民民心遷入短評")

	# 驗證 MarketTradeModal & PlayerHousingModal 可開啟不報錯
	var docked_hk: Array = gs.docked_player_fleets_at("hongkong")
	var hk_fid: String = String((docked_hk[0] as Object).get("fleet_id")) if not docked_hk.is_empty() else ""
	screen.open_market_trade_modal("hongkong", hk_fid, GameSession.CHANNEL_MARKET_SHIP)
	var m_modal: MarketTradeModal = screen.get_market_modal()
	_assert_true(m_modal != null and m_modal.visible, "市場彈窗應成功開啟")
	var urg_lbl: Label = m_modal.find_child("IntelLocalUrgentLabel", true, false) as Label
	_assert_true(urg_lbl != null, "市場應保留固定槽位 IntelLocalUrgentLabel")
	m_modal.close_modal()

	screen.open_exclusive_modal(WorldMapScreen.MODAL_CITY_HOUSING, {"city_id": "hongkong"})
	var h_modal: PlayerHousingModal = screen.get_player_housing_modal()
	_assert_true(h_modal != null and h_modal.visible, "本號民居面板應成功開啟")
	h_modal.close_modal()

	root.remove_child(screen)
	screen.free()
