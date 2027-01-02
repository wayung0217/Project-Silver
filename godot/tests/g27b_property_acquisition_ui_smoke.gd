extends SceneTree
## G27B 專項驗收煙霧：城內點擊收購估價卡、工坊/民宅併購分頁、M7-3 物件池、過戶與存讀檔續跑 24 ticks 0 raw。

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")
const PlayerWorkshopModal = preload("res://ui/world_map/player_workshop_modal.gd")
const PlayerHousingModal = preload("res://ui/world_map/player_housing_modal.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const Ledger = preload("res://core/economy/ledger.gd")

var _passed: int = 0
var _failed: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		printerr("[G27B-FAIL] %s" % msg)


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	UIMotion.instant_mode = true
	var assets: AssetProvider = AssetProvider.new()
	var tb: ThemeBuilder = ThemeBuilder.new(assets)

	var session: GameSession = GameSession.new()
	var start_res: Dictionary = session.start_new_game(42, {
		"player_company_name": "永昌測試商號",
		"home_port_id": "yuegang",
		"starting_preset_id": "wealthy",
		"rival_count": 4,
	})
	_assert_true(bool(start_res.get("ok", false)), "start_new_game ok: %s" % str(start_res))

	var w = session.world()
	var city_id: String = "yuegang"
	var p_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], session.player_id()]
	var pg = w.polity_governance()

	# 確保玩家具備充裕銀兩、商棧與二階商引
	var led: Ledger = w.ledger()
	var m_scale: int = int(w.config()["money_scale"])
	var p_idx: int = led.find_account(Ledger.AccountType.PLAYER, session.player_id())
	led.inject_shareholder_capital(p_idx, 500000 * m_scale)
	w.create_player_warehouse(city_id, session.player_id())
	if pg != null and pg.enabled():
		var cid_circle: String = pg.circle_of_city(city_id)
		var pts_need: int = int((pg.config()["tier_thresholds_points"] as Dictionary)[2])
		var cur_pts: int = pg.standing_points(p_ref, cid_circle)
		if cur_pts < pts_need:
			pg.record_contribution(city_id, p_ref, (pts_need - cur_pts + 10) * pg.divisor_raw(), "market_trade")

	# 1. 驗證城內視圖 M&A 估價卡
	var city_view: CityInteriorView = CityInteriorView.new()
	root.add_child(city_view)
	city_view.size = Vector2(1560.0, 1016.0)
	city_view.setup(session, assets, tb)
	city_view.open_city(city_id)

	var ws_list: Array = session.list_acquirable_properties(city_id, "workshop")
	var hs_list: Array = session.list_acquirable_properties(city_id, "housing")
	_assert_true(ws_list.size() > 0, "list_acquirable_properties(workshop) non-empty")
	_assert_true(hs_list.size() > 0, "list_acquirable_properties(housing) non-empty")

	var first_ws_id: String = String((ws_list[0] as Dictionary)["target_id"])
	var first_hs_id: String = String((hs_list[0] as Dictionary)["target_id"])
	var card_info: Dictionary = city_view.open_acquisition_card("workshop", first_ws_id)
	_assert_true(bool(card_info.get("ok", false)), "open_acquisition_card(workshop) ok")
	var ctrls: Dictionary = city_view.get_acquisition_controls()
	_assert_true((ctrls["panel"] as Control).visible, "acquisition card visible")
	var tot_txt: String = String((ctrls["total_price"] as Label).text)
	_assert_true(tot_txt.ends_with(".00 兩") or tot_txt.contains("."), "money format 2 decimals: %s" % tot_txt)
	_assert_true(not String((ctrls["title"] as Label).text).contains("Lv."), "no Lv. jargon in title")
	_assert_true(not String((ctrls["meta"] as Label).text).contains("×"), "no × multiply char in meta")

	# 2. 驗證工坊彈窗與民宅彈窗「港內可併購產業」分頁與 M7-3 物件池
	var ws_modal: PlayerWorkshopModal = PlayerWorkshopModal.new()
	root.add_child(ws_modal)
	ws_modal.setup(session, assets, tb)
	ws_modal.open_modal(city_id)
	ws_modal.switch_tab(1)
	var wc: Dictionary = ws_modal.get_controls()
	_assert_true((wc["acq_panel"] as Control).visible, "workshop acq tab visible")
	var ws_rows_before: Dictionary = (wc["acq_rows"] as Dictionary).duplicate()
	_assert_true(ws_rows_before.size() == ws_list.size(), "workshop acq rows count match")
	ws_modal.refresh()
	var ws_rows_after: Dictionary = wc["acq_rows"] as Dictionary
	var pool_kept: bool = (ws_rows_before[first_ws_id]["btn"] == ws_rows_after[first_ws_id]["btn"])
	_assert_true(pool_kept, "workshop acq row button reused across refresh (M7-3)")

	var hs_modal: PlayerHousingModal = PlayerHousingModal.new()
	root.add_child(hs_modal)
	hs_modal.setup(session, assets, tb)
	hs_modal.open_modal(city_id)
	hs_modal.switch_tab(1)
	var hc: Dictionary = hs_modal.get_controls()
	_assert_true((hc["acq_panel"] as Control).visible, "housing acq tab visible")
	_assert_true((hc["acq_rows"] as Dictionary).size() == hs_list.size(), "housing acq rows count match")

	# 3. 執行收購工坊與民宅並核對銀兩 / city_grid / 商號資產
	var silver_before: int = session.player_silver_raw()
	var ws_res: Dictionary = ws_modal.execute_acquire_property(first_ws_id)
	_assert_true(bool(ws_res.get("ok", false)), "execute_acquire_property(workshop) ok: %s" % str(ws_res))
	var ws_price: int = int(ws_res.get("final_price_raw", 0))
	_assert_true(session.player_silver_raw() == silver_before - ws_price, "silver deducted accurately after ws buy")
	var grid = w.city_grid_of(city_id)
	_assert_true(String(grid.buildings[first_ws_id]["owner_id"]) == session.player_id(), "city_grid workshop owner synced to player")

	var silver_mid: int = session.player_silver_raw()
	var hs_res: Dictionary = hs_modal.execute_acquire_property(first_hs_id)
	_assert_true(bool(hs_res.get("ok", false)), "execute_acquire_property(housing) ok: %s" % str(hs_res))
	var hs_price: int = int(hs_res.get("final_price_raw", 0))
	_assert_true(session.player_silver_raw() == silver_mid - hs_price, "silver deducted accurately after hs buy")
	_assert_true(String(grid.buildings[first_hs_id]["owner_id"]) == session.player_id(), "city_grid housing owner synced to player")

	# 確認城內快照標記為本號產業
	var snap: Dictionary = session.city_grid_snapshot(city_id)
	var found_mine_ws: bool = false
	for bv in (snap.get("buildings", []) as Array):
		var bd: Dictionary = bv
		if String(bd.get("building_id", "")) == first_ws_id:
			found_mine_ws = (String(bd.get("owner_label_zh", "")) == "本號產業")
			break
	_assert_true(found_mine_ws, "city_grid_snapshot owner_label_zh updated to 本號產業")

	# 4. 存讀檔續跑 24 ticks，確認五大紅線 0 raw 與產權持久化
	var save_res: Dictionary = WorldSave.export_world_save(session.built_payload())
	_assert_true(bool(save_res.get("ok", false)), "export_world_save ok: %s" % str(save_res.get("error", "")))
	if bool(save_res.get("ok", false)):
		var load_res: Dictionary = WorldSave.load_world_from_save_dict(save_res["save_dict"])
		_assert_true(bool(load_res.get("ok", false)), "load_world_from_save_dict ok: %s" % str(load_res.get("error", "")))
		if bool(load_res.get("ok", false)):
			var w2 = load_res["built"]["world"]
			var g2 = w2.city_grid_of(city_id)
			_assert_true(String(g2.buildings[first_ws_id]["owner_id"]) == session.player_id(), "restored city_grid ws owner persisted")
			_assert_true(String(g2.buildings[first_hs_id]["owner_id"]) == session.player_id(), "restored city_grid hs owner persisted")
			for _t in range(24):
				var tr: Dictionary = w2.advance_tick()
				_assert_true(bool(tr.get("ok", false)), "advance_tick ok after restore")
			var vr: Dictionary = WorldSave.verify_world_integrity(w2)
			_assert_true(bool(vr.get("ok", false)), "verify_world_integrity ok after 24 ticks: %s" % str(vr))

	city_view.queue_free()
	ws_modal.queue_free()
	hs_modal.queue_free()

	print("[G27B-UI-SMOKE] passed=%d failed=%d" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)
