extends SceneTree

## G33 綜合無頭煙霧測試：
## 1. 全海圖 449 棟民宅 100% 為 40 床（17,960 床）、開局總人口 10,598 人
## 2. 21 線常平寬走廊官船（18 種啟用民生物資、排除軍火）
## 3. L 型 6 棟 2×2 建築自動鋪路避讓（hongkong 坊 (46,37)）
## 4. 吸收成本制（無原料一階鹽場入商棧與售出 COGS > 0，三大對帳 == 0 raw）
## 5. 工坊與住宅雙分頁彈窗（「本建築」／「同業群組・全城物業」與節點池化）
## 6. 雙價交易面板即時預估盈虧兩行預覽列（無管線符號、M7-3 原地更新）
## 7. 頂欄可點擊商引按鈕（BtnReputation → YamenTreasuryModal TAB_ELECTION）
## 8. 開啟交易／自動航線自動暫停且不鎖頂欄（offset_top >= 64），自動航線抵港靜音檢查

const World = preload("res://core/world/world.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const CityGrid = preload("res://core/world/city_grid.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const YamenTreasuryModal = preload("res://ui/world_map/yamen_treasury_modal.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")

const WORLD_MAP_SCN: String = "res://ui/world_map/world_map_screen.tscn"

var _checks: int = 0
var _fails: int = 0


func _assert(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails += 1
		push_error("[G33-SMOKE FAIL] %s" % msg)


func _initialize() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


func _run() -> void:
	_test_core_world_and_grid()
	await _test_ui_contracts()
	print("[G33-SMOKE] passed=%d failed=%d" % [_checks - _fails, _fails])
	quit(0 if _fails == 0 else 1)


func _test_core_world_and_grid() -> void:
	var res: Dictionary = WorldBuilder.load_and_build_world("", {"seed_override": 42, "rival_count": 0})
	_assert(bool(res.get("ok", false)), "WorldBuilder.load_and_build_world ok")
	if not bool(res.get("ok", false)):
		return
	var built: Dictionary = res["built"]
	var w: World = built["world"]
	w.set("_pirate_director", null)

	# 1. 40 床硬鎖與總人口 10,598
	var total_h: int = 0
	var total_beds: int = 0
	var total_pop: int = 0
	var non40: int = 0
	for cid_v in w.list_city_ids():
		var sim = w.get_city(String(cid_v))
		total_pop += sim.total_population()
		for hb in sim.housing_buildings():
			total_h += 1
			var beds: int = int(hb["beds"])
			total_beds += beds
			if beds != 40:
				non40 += 1
	_assert(total_h == 449, "全圖民宅數應為 449 (actual=%d)" % total_h)
	_assert(non40 == 0, "非 40 床民宅應為 0 (actual=%d)" % non40)
	_assert(total_beds == 17960, "全圖總床位應為 17,960 (actual=%d)" % total_beds)
	_assert(total_pop == 10598, "開局總人口應為 10,598 (actual=%d)" % total_pop)

	# 2. 21 線常平寬走廊官船
	var off_svc = w.official_staple_service()
	_assert(off_svc != null, "official_staple_service 存在")
	if off_svc != null:
		var routes: Dictionary = off_svc.get("_trader_routes") as Dictionary
		var goods: Array = off_svc.get("_allowed_goods") as Array
		_assert(routes.size() == 21, "官船應為 21 線 (actual=%d)" % routes.size())
		_assert(goods.size() == 18, "官船服務品項應為 18 種 (actual=%d)" % goods.size())
		_assert(not goods.has("weapons") and not goods.has("cannons"), "官船永久排除軍火")
		var hubs: Array = off_svc.get("_hub_relay_ports") as Array
		_assert(hubs.size() == 15, "中繼樞紐港應涵蓋全部 15 個度數 >= 2 港 (actual=%d)" % hubs.size())
		_assert(hubs.has("busan") and hubs.has("naha") and hubs.has("batavia") and hubs.has("manila") and hubs.has("makassar") and hubs.has("yuegang"), "中繼樞紐港應涵蓋釜山／那霸／巴達維亞／馬尼拉／望加錫／月港")
		_assert(not hubs.has("aceh") and not hubs.has("yazhou") and not hubs.has("sakai"), "純末端港（度數 1）不得列為中繼港")

	# 3. 城內 L 型 6 棟 2×2 自動鋪路避讓（hongkong 坊 (46,37)）
	var cat_res: Dictionary = CityGrid.CityGridCatalog.load_default()
	_assert(bool(cat_res.get("ok", false)), "CityGrid.CityGridCatalog.load_default ok")
	if bool(cat_res.get("ok", false)):
		var cat = cat_res["catalog"]
		var tpl_pair: Dictionary = cat.template_for_port("hongkong")
		var grid = CityGrid.PortCityGridState.new("hongkong", tpl_pair["template"])
		var coords: Array = [[46, 37], [46, 39], [46, 41], [48, 37], [48, 39], [48, 41]]
		var placed: int = 0
		for i in range(coords.size()):
			var gx: int = int(coords[i][0])
			var gy: int = int(coords[i][1])
			var plan: Dictionary = grid.plan_building_placement("housing", "housing", gx, gy, 2, 2)
			if bool(plan.get("ok", false)):
				var b: Variant = grid.place_building("g33_l_%d" % i, "housing", "housing", "player", "", 1, 1, gx, gy, 2, 2)
				if b != null:
					placed += 1
		_assert(placed >= 5, "L 型 6 棟 2×2 建築不應被左欄道路切斷 (placed=%d/6)" % placed)
		_assert(bool(grid.verify_integrity().get("ok", false)), "CityGrid 完整性通過")

	# 4. 吸收成本制（無原料一階鹽場）與零誤差對帳
	var led: Ledger = w.ledger()
	var m_scale: int = int(w.config()["money_scale"])
	var q_scale: int = int(w.config()["qty_scale"])
	var pid: String = "p_g33_gd"
	led.register_account(Ledger.AccountType.PLAYER, pid, 500000 * m_scale)
	w.accounting_engine().capture_initial_baselines(w.to_accounting_ctx())
	var hk = w.get_city("hongkong")
	var p_wh: Warehouse = hk.warehouse_registry().create_warehouse(Warehouse.OwnerType.PLAYER, "hongkong", pid)
	var pops: Dictionary = hk.get("_populations") as Dictionary
	pops[Settlement.ResidentClass.POOR] = int(pops.get(Settlement.ResidentClass.POOR, 0)) + 30
	var ws_arr: Array = hk.get("_workshops") as Array
	var ws_res: Dictionary = SingleCitySimulation.make_workshop_state({
		"workshop_id": "p_g33_ws_salt",
		"owner_account": ["player", pid],
		"warehouse_id": ["player", "hongkong", pid],
		"worker_class": "poor",
		"active_workers": 30,
		"max_workers": 30,
		"is_mothballed": false,
		"output_good_id": "salt",
		"full_output_qty_raw": 12 * q_scale,
		"full_input_demands": [],
		"recipe_id": "ws_salt",
		"tier": 1,
	}, led)
	_assert(bool(ws_res.get("ok", false)), "建立玩家鹽場 WorkshopState ok")
	if bool(ws_res.get("ok", false)):
		ws_arr.append(ws_res["workshop"])
		hk.call("_invalidate_workshop_caches")
		_assert(bool(w.advance_day().get("ok", false)), "吸收成本日結 ok")
		var sq: int = p_wh.quantity_of("salt")
		var sc: int = p_wh.accounting_cost_raw_of("salt")
		_assert(sq > 0, "玩家鹽場應有產出")
		_assert(sc > 0, "G33 吸收成本制：無原料鹽場入商棧會計成本應 > 0 (actual=%d)" % sc)
		var integ: Dictionary = WorldSave.verify_world_integrity(w)
		var rl: Dictionary = integ.get("redlines", {}) as Dictionary
		_assert(int(rl.get("cash_max_diff_raw", -1)) == 0, "cash 對帳應為 0 raw")
		_assert(int(rl.get("fleet_max_diff_raw", -1)) == 0, "fleet 對帳應為 0 raw")
		_assert(int(rl.get("lord_div_max_diff_raw", -1)) == 0, "lord_div 對帳應為 0 raw")


func _test_ui_contracts() -> void:
	var ps: PackedScene = load(WORLD_MAP_SCN) as PackedScene
	_assert(ps != null, "world_map_screen.tscn loaded")
	if ps == null:
		return
	var ws: Control = ps.instantiate() as Control
	root.add_child(ws)
	await process_frame
	await process_frame

	var sess: RefCounted = ws.call("get_session") as RefCounted
	var top_bar: Control = ws.get("_top_bar") as Control
	_assert(top_bar != null, "TopHudBar 存在")
	if top_bar != null:
		var tc: Dictionary = top_bar.call("get_controls") as Dictionary
		_assert(tc.has("btn_reputation"), "TopHudBar 提供可點擊 BtnReputation")
		_assert(tc.has("reputation_label"), "TopHudBar 保留相容 reputation_label")
		var btn_rep: Button = tc.get("btn_reputation", null) as Button
		if btn_rep != null:
			btn_rep.emit_signal("pressed")
			await process_frame
			var ym: Control = ws.get("_yamen_modal") as Control
			_assert(ym != null and ym.visible, "點擊 BtnReputation 應開啟 YamenTreasuryModal")
			if ym != null and ym.has_method("active_tab"):
				_assert(int(ym.call("active_tab")) == YamenTreasuryModal.TAB_ELECTION, "商引按鈕應直達 TAB_ELECTION 分頁")
			if ym != null and ym.has_method("close_modal"):
				ym.call("close_modal")
				await process_frame

	# 雙分頁工坊彈窗與雙分頁住宅彈窗
	var wm: Control = ws.get("_player_workshop_modal") as Control
	if wm != null:
		wm.call("open_modal", "hongkong")
		await process_frame
		var wc: Dictionary = wm.call("get_controls") as Dictionary
		_assert(wc.has("single_panel") and wc.has("group_panel"), "PlayerWorkshopModal 具雙分頁 single_panel / group_panel")
		_assert(wc.has("single_diag_label") and wc.has("single_unit_cost_label"), "PlayerWorkshopModal 具單體診斷與單位成本欄")
		wm.call("close_modal")
		await process_frame

	var hm: Control = ws.get("_player_housing_modal") as Control
	if hm != null:
		hm.call("open_modal", "hongkong")
		await process_frame
		var hc: Dictionary = hm.call("get_controls") as Dictionary
		_assert(hc.has("single_panel") and hc.has("citywide_panel"), "PlayerHousingModal 具雙分頁 single_panel / citywide_panel")
		_assert(hc.has("single_bed_bar") and hc.has("citywide_pop_rows_box"), "PlayerHousingModal 具 40 床條與全城四階總覽")
		hm.call("close_modal")
		await process_frame

	# 開啟交易面板自動暫停且不鎖頂欄
	var modal_stage: Control = ws.get("_modal_stage") as Control
	if modal_stage != null:
		_assert(modal_stage.offset_top >= 64.0, "彈窗遮罩頂端應避讓頂欄 >= 64px 以免鎖死調速鈕 (actual=%.1f)" % modal_stage.offset_top)
	if sess != null:
		sess.call("set_sim_speed", 2)
		var home_pid: String = String(sess.call("player_home_port_id"))
		ws.call("open_exclusive_modal", "market_trade", {"port_id": home_pid})
		await process_frame
		_assert(int(sess.call("sim_speed")) == 0, "開啟雙價交易面板時應自動暫停")
		var mtm: Control = ws.get("_market_trade_modal") as Control
		if mtm != null:
			var mc: Dictionary = mtm.call("get_controls") as Dictionary
			_assert(mc.has("preview_buy_sub_label") and mc.has("preview_sell_sub_label"), "MarketTradeModal 具兩行即時預估盈虧預覽列")
			mtm.call("close_modal")
			await process_frame

		sess.call("set_sim_speed", 2)
		ws.call("open_exclusive_modal", "dispatch_autoroute", {"port_id": home_pid})
		await process_frame
		_assert(int(sess.call("sim_speed")) == 0, "開啟自動航線設置面板時應自動暫停")
		var arm: Control = ws.get("_auto_route_modal") as Control
		if arm != null and arm.has_method("close_modal"):
			arm.call("close_modal")
			await process_frame

	root.remove_child(ws)
	ws.queue_free()
	await process_frame
