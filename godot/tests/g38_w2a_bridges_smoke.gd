extends SceneTree
## G38 Wave 2A 回歸測試：
##   1. build_market_share_ui_data() 與 player_representative_monopoly_title()（20 貨列、迷霧零劇透、揭露後正負資料對齊、零斜線豎線）
##   2. preview_player_workshop_rebuild() 與 execute_player_workshop_rebuild()（拒單路徑＋原地改建 (gx, gy, facing) 不變）
##   3. naval_combat_view() 帶齊 hit_chance_pct / eff_range / fire_block_reason 且不更動 RNG
##   4. world_map_screen 收到 naval_combat_modal.battle_report_requested 正常轉開 battle_report_modal（含空 ID／重複觸發保護）
##   5. ai_audit_logger 開關同步 world.is_audit_capture_enabled()、30 天世界雜湊一致、輸出 .jsonl 零浮點且含高精度欄位
##   6. NPC 官民分流命名零「海商字號」殘留

const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const MarketShare = preload("res://core/economy/market_share.gd")
const World = preload("res://core/world/world.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const CityGrid = preload("res://core/world/city_grid.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SAVE_DIR: String = "user://g38_w2a_test_saves"
const TEST_LOG_PATH: String = "user://g38_w2a_audit_30d.jsonl"
const TEST_SEED: int = 20260420
const TEST_HOME_PORT: String = "hongkong"
const TEST_STARTING_CASH: String = "500000"
const TEST_RIVALS: int = 4
const TEST_DIFF: String = "standard"
const TEST_EXPECTED_GOODS_COUNT: int = 20
const TEST_AUDIT_DAYS: int = 30
const TEST_PIRATE_BAND_ID: String = "pir_w2a_band"
const TEST_PIRATE_NAME: String = "南海試航寇"
const TEST_PIRATE_BUCKET_ID: int = 1
const TEST_AUDIT_SEED_OFFSET: int = 17
const TEST_WORKSHOP_CASH_TOPUP_TAELS: int = 2000000

var _failures: int = 0
var _checks: int = 0


func _init() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run_all")


func _assert_true(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_failures += 1
		printerr("FAIL: %s" % msg)


func _assert_eq(actual: Variant, expected: Variant, msg: String) -> void:
	_checks += 1
	if actual != expected:
		_failures += 1
		printerr("FAIL: %s (got=%s, expected=%s)" % [msg, str(actual), str(expected)])


func _assert_no_slash_pipe(text: String, ctx: String) -> void:
	var bad: bool = (
		text.contains("/")
		or text.contains("／")
		or text.contains("|")
		or text.contains("｜")
	)
	_assert_true(not bad, "零斜線零豎線違規 [%s]: %s" % [ctx, text])


func _make_ws(ws_id: String, owner_ref: Array, good_id: String, cap_raw: int) -> SingleCitySimulation.WorkshopState:
	var ws := SingleCitySimulation.WorkshopState.new()
	ws.workshop_id = ws_id
	ws.owner_account = owner_ref.duplicate()
	ws.worker_class = 1
	ws.active_workers = 0
	ws.max_workers = 10
	ws.is_mothballed = false
	ws.output_good_id = good_id
	ws.full_output_qty_raw = cap_raw
	ws.full_input_demands = []
	return ws


func _specialty_good_ids(sim: SingleCitySimulation) -> Array:
	var out: Array = []
	var sp_d: Dictionary = sim.specialty_goods()
	for k in sp_d.keys():
		out.append(String(k))
	out.sort()
	return out


func _collect_world_hash(sess: GameSession) -> Dictionary:
	var w: World = sess.world()
	var led: Ledger = sess.ledger()
	var accts: Array = []
	for idx_v in led.sorted_indices():
		var idx: int = int(idx_v)
		accts.append("%d:%s:%d" % [led.account_type_of(idx), led.account_entity_of(idx), led.balance_of(idx)])
	var stocks: Array = []
	var prices: Array = []
	var cids: Array = []
	for cid_v in w.list_city_ids():
		cids.append(String(cid_v))
	cids.sort()
	for cid in cids:
		var sim: SingleCitySimulation = w.get_city(cid)
		var wh: Warehouse = sim.city_warehouse()
		for gid_v in sess.active_goods_list():
			var gid: String = String((gid_v as Dictionary)["good_id"])
			stocks.append("%s:%s:%d" % [cid, gid, wh.quantity_of(gid)])
			var op_v: PackedInt64Array = sim.market().current_price(gid)
			prices.append("%s:%s:%s" % [cid, gid, str(op_v)])
	var rng_s: String = str(w.naval_combat().get("_rng_state")) if w.naval_combat() != null else ""
	var blob: String = "|".join(PackedStringArray(accts)) + "||" + "|".join(PackedStringArray(stocks)) + "||" + "|".join(PackedStringArray(prices)) + "||" + rng_s
	return {
		"sha256": blob.sha256_text(),
		"accts": accts,
		"stocks": stocks,
		"prices": prices,
	}


func _test_market_share_and_titles(sess: GameSession, assets: AssetProvider) -> void:
	# 確認三顆獨佔印章真實貼圖鍵存在於資產庫
	for sk in ["UI_Seal_Monopoly_City", "UI_Seal_Monopoly_Circle", "UI_Seal_Monopoly_World"]:
		_assert_true(assets.get_texture(sk) != null, "AssetProvider 應可載入印章貼圖 %s" % sk)

	var rep0: Dictionary = sess.player_representative_monopoly_title()
	_assert_eq(bool(rep0.get("has_title", true)), false, "開局未達門檻時應無獨佔稱號")
	_assert_eq(String(rep0.get("tier", "x")), "", "無稱號 tier 應為空字串")
	_assert_eq(String(rep0.get("seal_asset_key", "x")), "", "無稱號 seal_asset_key 應為空字串")
	_assert_true(not String(rep0.get("title_zh", "")).is_empty(), "無稱號應回傳基礎稱謂")
	_assert_no_slash_pipe(String(rep0.get("title_zh", "")), "rep0.title_zh")

	# 1. 未揭露狀態（僅母港 1 港已探索）：零劇透
	var ms0: Dictionary = sess.build_market_share_ui_data()
	_assert_eq(bool(ms0.get("ok", false)), true, "build_market_share_ui_data() 應成功")
	_assert_eq(bool(ms0.get("world_revealed", true)), false, "僅探索 1 港時 world_revealed 應為 false")
	var rows0: Array = ms0.get("goods_rows", []) as Array
	_assert_eq(rows0.size(), TEST_EXPECTED_GOODS_COUNT, "goods_rows 必須精確含 20 種啟用貨物")
	for rv in rows0:
		var rd: Dictionary = rv as Dictionary
		_assert_eq(bool(rd.get("world_revealed", true)), false, "未揭露天下時列 world_revealed 應為 false")
		_assert_eq(int(rd.get("player_world_share_bps", -1)), 0, "未揭露天下時不得洩漏天下市佔")
		_assert_eq(String(rd.get("leader_name_zh", "x")), "", "未揭露天下時不得洩漏領先對手名稱")
		_assert_eq(int(rd.get("leader_share_bps", -1)), 0, "未揭露天下時不得洩漏領先對手市佔")
		_assert_no_slash_pipe(String(rd.get("good_name_zh", "")), "good_name_zh")
		_assert_no_slash_pipe(String(rd.get("highest_title_zh", "")), "highest_title_zh")
		for cs_v in (rd.get("player_circle_shares", []) as Array):
			var csd: Dictionary = cs_v as Dictionary
			if not bool(csd.get("revealed", false)):
				_assert_eq(int(csd.get("share_bps", -1)), 0, "未揭露貿易圈不得洩漏市佔")
				_assert_eq(String(csd.get("leader_name_zh", "x")), "", "未揭露貿易圈不得洩漏領先者")
				_assert_eq(int(csd.get("leader_share_bps", -1)), 0, "未揭露貿易圈不得洩漏領先者市佔")
				_assert_eq(String(csd.get("title_zh", "x")), "", "未揭露貿易圈不得洩漏稱號")

	# 2. 在多座港口注入玩家超大產能工坊並重算市佔，先測「僅 1 港揭露」防劇透
	var w: World = sess.world()
	var eng: MarketShare = w.market_share_engine() as MarketShare
	_assert_true(eng != null, "market_share_engine() 應已初始化")
	var pa_ref: Array = sess.player_account_ref()
	var target_gid: String = "rice"
	var injected_ports: Array = []
	var injected_ws_ids: Dictionary = {}
	var all_cids: Array = []
	for cid_v in w.list_city_ids():
		all_cids.append(String(cid_v))
	all_cids.sort()
	for cid in all_cids:
		if injected_ports.size() >= 6:
			break
		var sim: SingleCitySimulation = w.get_city(cid)
		if sim == null:
			continue
		injected_ports.append(cid)
		var id_a: String = "ws_w2a_ms_%s_a" % cid
		var id_b: String = "ws_w2a_ms_%s_b" % cid
		var arr_ref: Array = sim.get("_workshops") as Array
		arr_ref.append(_make_ws(id_a, pa_ref, target_gid, 50000000))
		arr_ref.append(_make_ws(id_b, pa_ref, target_gid, 50000000))
		injected_ws_ids[cid] = [id_a, id_b]

	eng.recompute(w, 1)

	# 玩家僅探索 1 港：天下未揭露、所在圈未揭露（3 港才揭露圈）
	var first_port: String = String(injected_ports[0])
	var visited_dict: Dictionary = sess.get("_visited_port_ids") as Dictionary
	var prev_visited: Dictionary = visited_dict.duplicate()
	visited_dict.clear()
	visited_dict[first_port] = true
	var ms_fog: Dictionary = sess.build_market_share_ui_data()
	_assert_eq(bool(ms_fog.get("world_revealed", true)), false, "僅探索 1 港時 world_revealed 必須為 false")
	var fog_row: Dictionary = {}
	for rv in (ms_fog.get("goods_rows", []) as Array):
		if String((rv as Dictionary)["good_id"]) == target_gid:
			fog_row = rv as Dictionary
			break
	_assert_true(not fog_row.is_empty(), "goods_rows 應含測試貨物 %s" % target_gid)
	_assert_eq(int(fog_row.get("player_world_share_bps", -1)), 0, "未揭露天下時測試貨物天下市佔須遮蔽為 0")
	_assert_eq(String(fog_row.get("leader_name_zh", "x")), "", "未揭露天下時不得劇透天下領先者")
	_assert_true(String(fog_row.get("highest_tier", "")) != "world", "未揭露天下時 highest_tier 不得劇透 world")
	_assert_true(bool(ms_fog.get("has_any_player_production", false)), "有在產工坊時 has_any_player_production 應為 true")

	# 已探索單城層級仍可見玩家單城獨佔
	_assert_true(not (fog_row.get("player_city_shares", []) as Array).is_empty(), "已探索港口應可見玩家單城份額")
	var c0: Dictionary = (fog_row["player_city_shares"] as Array)[0] as Dictionary
	_assert_eq(String(c0.get("city_id", "")), first_port, "已探索單城份額應僅含 first_port")
	_assert_eq(bool(c0.get("revealed", false)), true, "已探索單城應 revealed=true")
	_assert_eq(bool(c0.get("is_winner", false)), true, "壓倒性產能單城應 is_winner=true")
	_assert_eq(String(fog_row.get("highest_tier", "")), "city", "僅揭露單城時 highest_tier 應停在 city")
	_assert_eq(String(fog_row.get("seal_asset_key", "")), "UI_Seal_Monopoly_City", "僅揭露單城時印章應為 UI_Seal_Monopoly_City")

	# 3. 揭露全部港口後：驗證 world_revealed、正資料對齊、代表稱號與 UI_Seal_Monopoly_World
	for cid in all_cids:
		visited_dict[cid] = true
	var ms_rev: Dictionary = sess.build_market_share_ui_data()
	_assert_eq(bool(ms_rev.get("world_revealed", false)), true, "探索全港後 world_revealed 應為 true")
	_assert_eq(int(ms_rev.get("explored_port_count", 0)), int(ms_rev.get("total_port_count", -1)), "explored_port_count 應等於 total_port_count")

	var rep1: Dictionary = sess.player_representative_monopoly_title()
	_assert_eq(bool(rep1.get("has_title", false)), true, "取得壓倒性產能後應獲頒稱號")
	_assert_eq(String(rep1.get("tier", "")), "world", "壓倒性產能代表稱號 tier 應為 world")
	_assert_eq(String(rep1.get("seal_asset_key", "")), "UI_Seal_Monopoly_World", "天下稱號印章鍵應為 UI_Seal_Monopoly_World")
	_assert_true((rep1.get("all_titles", []) as Array).size() >= 1, "all_titles 應至少含 1 筆")
	_assert_no_slash_pipe(String(rep1.get("title_zh", "")), "rep1.title_zh")

	var rev_row: Dictionary = {}
	for rv in (ms_rev.get("goods_rows", []) as Array):
		if String((rv as Dictionary)["good_id"]) == target_gid:
			rev_row = rv as Dictionary
			break
	_assert_eq(bool(rev_row.get("world_revealed", false)), true, "揭露後列 world_revealed 應為 true")
	_assert_true(int(rev_row.get("player_world_share_bps", 0)) >= 4000, "揭露後玩家天下市佔應 >= 4000 bps (got=%d)" % int(rev_row.get("player_world_share_bps", 0)))
	_assert_eq(String(rev_row.get("highest_tier", "")), "world", "揭露後列 highest_tier 應為 world")
	_assert_eq(String(rev_row.get("seal_asset_key", "")), "UI_Seal_Monopoly_World", "揭露後列 seal_asset_key 應為 UI_Seal_Monopoly_World")
	_assert_true(bool(rev_row.get("has_any_share", false)), "揭露後列 has_any_share 應為 true")
	_assert_true(not (rev_row.get("player_city_shares", []) as Array).is_empty(), "揭露後 player_city_shares 應非空")
	_assert_no_slash_pipe(String(rev_row.get("highest_title_zh", "")), "rev_row.highest_title_zh")
	_assert_no_slash_pipe(String(rev_row.get("leader_name_zh", "")), "rev_row.leader_name_zh")

	# 清除注入工坊並還原 visited
	for cid in injected_ws_ids.keys():
		var sim_clean: SingleCitySimulation = w.get_city(String(cid))
		for wid_rm in (injected_ws_ids[cid] as Array):
			sim_clean.remove_workshop(String(wid_rm))
	visited_dict.clear()
	for vk in prev_visited.keys():
		visited_dict[vk] = prev_visited[vk]
	eng.recompute(w, 1)


func _test_workshop_rebuild_bridge(sess: GameSession) -> void:
	var w: World = sess.world()
	var led: Ledger = sess.ledger()
	var pa_ref: Array = sess.player_account_ref()
	var city_id: String = TEST_HOME_PORT
	var sim: SingleCitySimulation = w.get_city(city_id)
	var sp_list: Array = _specialty_good_ids(sim)
	_assert_true(sp_list.size() >= 2, "%s 應至少有 2 項特產可供原地改建測試 (got=%d)" % [city_id, sp_list.size()])
	if sp_list.size() < 2:
		return
	var src_gid: String = String(sp_list[0])
	var tgt_gid: String = String(sp_list[1])

	# 補足玩家資金並設立商棧與商引階位（僅測試改建橋接器）
	var p_idx: int = led.find_account(Ledger.AccountType.PLAYER, String(pa_ref[1]))
	led.inject_shareholder_capital(p_idx, TEST_WORKSHOP_CASH_TOPUP_TAELS * sess.money_scale())
	var wh_r: Dictionary = w.player_establish_warehouse(pa_ref, city_id)
	_assert_true(bool(wh_r.get("ok", false)) or w.get_player_warehouse(city_id, String(pa_ref[1])) != null, "應具備本港商棧")
	if w.polity_governance() != null and w.polity_governance().enabled():
		var pg: Object = w.polity_governance()
		var pg_cfg: Dictionary = pg.call("config") as Dictionary
		var req_t: int = int(pg_cfg.get("min_tier_for_property", 2))
		var thresh: Dictionary = pg_cfg.get("tier_thresholds_points", {}) as Dictionary
		var req_pts: int = int(thresh.get(req_t, 0))
		var div_raw: int = int(pg.get("_divisor_raw"))
		var cir_id: String = sess.city_trade_circle_id(city_id)
		var key_s: String = String(pg.call("_pair_key", pa_ref, cir_id))
		var standing_map: Dictionary = pg.get("_circle_standing_raw") as Dictionary
		standing_map[key_s] = maxi(int(standing_map.get(key_s, 0)), req_pts * div_raw)

	var old_wid: String = "ws_w2a_rb_old"
	var arr_ref: Array = sim.get("_workshops") as Array
	arr_ref.append(_make_ws(old_wid, pa_ref, src_gid, 100000))

	# 嘗試在城市網格尋找可同時容納 src_gid 與 tgt_gid 之外城 2x2 格位
	var g: CityGrid.PortCityGridState = w.city_grid_of(city_id)
	var orig_gx: int = -1
	var orig_gy: int = -1
	var orig_facing: String = ""
	if g != null:
		var rules_pol: String = String(g.rules.get("workshop_zone_policy", "outer_only"))
		var found_pair: bool = false
		for s_idx in range(sp_list.size()):
			if found_pair:
				break
			for t_idx in range(sp_list.size()):
				if s_idx == t_idx or found_pair:
					continue
				var cand_s: String = String(sp_list[s_idx])
				var cand_t: String = String(sp_list[t_idx])
				var light_g: Dictionary = g.template.get("light_industry_goods", {}) as Dictionary
				for gy in range(int(g.template["rows"]) - 2):
					if found_pair:
						break
					for gx in range(int(g.template["cols"]) - 2):
						var z: String = CityGrid.zone_of_cell(g.template, gx, gy)
						if not CityGrid.is_workshop_allowed_in_zone("workshop", cand_s, z, g.wall_stage, rules_pol, light_g):
							continue
						if not CityGrid.is_workshop_allowed_in_zone("workshop", cand_t, z, g.wall_stage, rules_pol, light_g):
							continue
						var pb_res: Dictionary = g.place_building(old_wid, "workshop", "", String(pa_ref[1]), cand_s, 1, 1, gx, gy, 2, 2, "", "SE")
						if not pb_res.is_empty():
							src_gid = cand_s
							tgt_gid = cand_t
							# 同步更新舊工坊 output_good_id
							for w_obj in arr_ref:
								if String(w_obj.workshop_id) == old_wid:
									w_obj.output_good_id = src_gid
									break
							orig_gx = int(pb_res.get("gx", -1))
							orig_gy = int(pb_res.get("gy", -1))
							orig_facing = String(pb_res.get("facing", ""))
							found_pair = true
							break

	# 拒單路徑測試
	var rej_missing: Dictionary = sess.preview_player_workshop_rebuild(city_id, "ws_not_exist", tgt_gid)
	_assert_eq(bool(rej_missing.get("ok", true)), false, "不存在工坊 preview 應拒絕")
	_assert_eq(bool(rej_missing.get("can_rebuild", true)), false, "不存在工坊 can_rebuild 應為 false")
	_assert_no_slash_pipe(String(rej_missing.get("message", "")), "rej_missing.message")

	var rej_same: Dictionary = sess.preview_player_workshop_rebuild(city_id, old_wid, src_gid)
	_assert_eq(bool(rej_same.get("ok", true)), false, "相同產出貨物 preview 應拒絕")
	_assert_eq(String(rej_same.get("error", "")), "same_output_good", "相同產出貨物應回報 same_output_good")
	_assert_no_slash_pipe(String(rej_same.get("message", "")), "rej_same.message")

	var rej_non_sp: Dictionary = sess.preview_player_workshop_rebuild(city_id, old_wid, "cannons")
	if not sim.specialty_goods().has("cannons"):
		_assert_eq(bool(rej_non_sp.get("ok", true)), false, "非本港特產 preview 應拒絕")
		_assert_eq(String(rej_non_sp.get("error", "")), "not_specialty_good", "非本港特產應回報 not_specialty_good")

	var rej_exec: Dictionary = sess.execute_player_workshop_rebuild(city_id, old_wid, src_gid)
	_assert_eq(bool(rej_exec.get("ok", true)), false, "相同產出貨物 execute 應拒絕")

	# 合法改建預覽測試
	var prev_ok: Dictionary = sess.preview_player_workshop_rebuild(city_id, old_wid, tgt_gid)
	_assert_eq(bool(prev_ok.get("ok", false)), true, "合法原地改建 preview 應 ok=true (err=%s)" % String(prev_ok.get("error", "")))
	_assert_eq(bool(prev_ok.get("can_rebuild", false)), true, "合法原地改建 can_rebuild 應為 true")
	_assert_true(String(prev_ok.get("cash_cost_display", "")).ends_with(" 兩"), "cash_cost_display 應含 兩")
	_assert_true(prev_ok.get("required_materials_list", null) is Array, "preview 應回傳 required_materials_list")
	_assert_true(prev_ok.get("missing_materials_zh", null) is Array, "preview 應回傳 missing_materials_zh")
	_assert_no_slash_pipe(String(prev_ok.get("cash_cost_display", "")), "prev_ok.cash_cost_display")
	_assert_no_slash_pipe(String(prev_ok.get("message", "")), "prev_ok.message")

	# 成功原地改建測試（座標與朝向必須不變）
	var exec_ok: Dictionary = sess.execute_player_workshop_rebuild(city_id, old_wid, tgt_gid)
	_assert_eq(bool(exec_ok.get("ok", false)), true, "execute_player_workshop_rebuild 應成功 (err=%s)" % String(exec_ok.get("error", "")))
	_assert_eq(int(exec_ok.get("fixed_gx", -99)), orig_gx, "原地改建後 fixed_gx 必須不變")
	_assert_eq(int(exec_ok.get("fixed_gy", -99)), orig_gy, "原地改建後 fixed_gy 必須不變")
	_assert_eq(String(exec_ok.get("fixed_facing", "BAD")), orig_facing, "原地改建後 fixed_facing 必須不變")
	_assert_no_slash_pipe(String(exec_ok.get("message", "")), "exec_ok.message")
	if g != null and orig_gx >= 0 and orig_gy >= 0:
		var new_pid: String = String(exec_ok.get("project_id", ""))
		var nb: Dictionary = g.get_building_by_id("site_%s" % new_pid)
		_assert_eq(int(nb.get("gx", -99)), orig_gx, "城內網格新工地 gx 應等於原 gx")
		_assert_eq(int(nb.get("gy", -99)), orig_gy, "城內網格新工地 gy 應等於原 gy")
		_assert_eq(String(nb.get("facing", "BAD")), orig_facing, "城內網格新工地 facing 應等於原 facing")


func _test_naval_readout_and_battle_report_wiring(sess: GameSession, screen: Node) -> void:
	var w: World = sess.world()
	var fid: String = sess.player_initial_fleet_id()
	var fl: Fleet.FleetInstance = w.fleet_registry().get_fleet(fid)
	_assert_true(fl != null and not fl.ships.is_empty(), "測試海戰前玩家應有初始艦船")
	var src: Dictionary = fl.ships[0] as Dictionary
	var mk: Dictionary = Fleet.make_ship("pir_w2a_1", src["ship_type"], src["crew_count"], src["hull_scale"])
	var b: Object = w.naval_combat().start_battle(
		fl, TEST_PIRATE_BAND_ID, TEST_PIRATE_NAME, [mk["ship"]], 0, "circle_ming", "試航戰報海域", TEST_PIRATE_BUCKET_ID, w.current_tick(), false
	)
	var bid: String = String(b.battle_id)
	var rng_before: Variant = w.naval_combat().get("_rng_state")
	var nv: Dictionary = sess.naval_combat_view(bid)
	var rng_after: Variant = w.naval_combat().get("_rng_state")
	_assert_eq(bool(nv.get("ok", false)), true, "naval_combat_view 應 ok=true")
	_assert_eq(rng_before, rng_after, "naval_combat_view 不得更動海戰 RNG 狀態")

	for list_key in ["player_ships", "enemy_ships"]:
		var arr: Array = nv.get(list_key, []) as Array
		_assert_true(not arr.is_empty(), "naval_combat_view.%s 應非空" % list_key)
		for sv in arr:
			var sd: Dictionary = sv as Dictionary
			_assert_true(sd.has("hit_chance_pct"), "%s 應含 hit_chance_pct" % list_key)
			_assert_true(sd.has("eff_range"), "%s 應含 eff_range" % list_key)
			_assert_true(sd.has("fire_block_reason"), "%s 應含 fire_block_reason" % list_key)

	# 測試 world_map_screen 收到 battle_report_requested
	var ncm: Control = screen.call("get_naval_combat_modal") as Control
	var brm: Control = screen.call("get_battle_report_modal") as Control
	_assert_true(ncm != null and brm != null, "WorldMapScreen 應具備海戰與戰報彈窗")

	screen.call("open_naval_combat_modal", bid)
	await process_frame
	_assert_eq(String(screen.call("active_modal_id")), "naval_combat", "開戰後 active_modal_id 應為 naval_combat")

	# 空 battle_id 防護：不得誤開空白戰報
	ncm.emit_signal("battle_report_requested", "")
	await process_frame
	_assert_eq(String(screen.call("active_modal_id")), "naval_combat", "空 battle_id 不得誤切為 battle_report")

	# 正常轉開戰報並關閉海戰視窗
	ncm.emit_signal("battle_report_requested", bid)
	await process_frame
	_assert_eq(String(screen.call("active_modal_id")), "battle_report", "收到有效 battle_report_requested 應切換至 battle_report")
	_assert_eq(ncm.visible, false, "切換至戰報後海戰彈窗應已關閉")
	_assert_eq(brm.visible, true, "切換至戰報後 battle_report_modal 應可見")

	# 重複觸發保護：再次 emit 相同 ID 不得報錯或關閉
	ncm.emit_signal("battle_report_requested", bid)
	await process_frame
	_assert_eq(String(screen.call("active_modal_id")), "battle_report", "重複觸發後 active_modal_id 仍應為 battle_report")
	_assert_eq(brm.visible, true, "重複觸發後 battle_report_modal 仍應可見")
	screen.call("close_active_modal")
	await process_frame


func _test_split_names_and_audit_30d_determinism() -> void:
	if FileAccess.file_exists(TEST_LOG_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_LOG_PATH))

	var seed_a: int = TEST_SEED + TEST_AUDIT_SEED_OFFSET
	# Run A: OFF
	var s_off := GameSession.new()
	s_off.set_ai_audit_logger_enabled(false, false)
	var ok_off: Dictionary = s_off.start_new_game(seed_a, {"rival_count": TEST_RIVALS, "rival_difficulty_preset": TEST_DIFF})
	_assert_true(bool(ok_off.get("ok", false)), "30d OFF 開局成功")
	_assert_eq(s_off.world().is_audit_capture_enabled(), false, "OFF 時 world.is_audit_capture_enabled() 應為 false")

	# 驗證分流商號零「海商字號」殘留
	var nmap: Dictionary = s_off.npc_trader_name_map()
	_assert_true(not nmap.is_empty(), "npc_trader_name_map 應非空")
	for tid_v in nmap.keys():
		var tid: String = String(tid_v)
		var nm_m: String = String(nmap[tid_v])
		var nm_s: String = s_off.trader_short_name(tid)
		_assert_true(not nm_m.begins_with("海商字號"), "npc_trader_name_map[%s] 不得含海商字號: %s" % [tid, nm_m])
		_assert_true(not nm_s.begins_with("海商字號"), "trader_short_name(%s) 不得含海商字號: %s" % [tid, nm_s])

	for _d in range(TEST_AUDIT_DAYS):
		s_off.step_day()
	var h_off: Dictionary = _collect_world_hash(s_off)

	# Run B: ON
	var s_on := GameSession.new()
	s_on.ai_audit_logger().set_custom_output_path(TEST_LOG_PATH)
	s_on.set_ai_audit_logger_enabled(true, false)
	var ok_on: Dictionary = s_on.start_new_game(seed_a, {"rival_count": TEST_RIVALS, "rival_difficulty_preset": TEST_DIFF})
	_assert_true(bool(ok_on.get("ok", false)), "30d ON 開局成功")
	_assert_eq(s_on.world().is_audit_capture_enabled(), true, "ON 時 world.is_audit_capture_enabled() 應為 true")

	# 驗證即時切換開關位元完全同步
	s_on.set_ai_audit_logger_enabled(false, false)
	_assert_eq(s_on.is_ai_audit_logger_enabled(), false, "即時關閉後 logger.is_enabled 應為 false")
	_assert_eq(s_on.world().is_audit_capture_enabled(), false, "即時關閉後 world.is_audit_capture_enabled 應為 false")
	s_on.set_ai_audit_logger_enabled(true, false)
	_assert_eq(s_on.is_ai_audit_logger_enabled(), true, "即時重開後 logger.is_enabled 應為 true")
	_assert_eq(s_on.world().is_audit_capture_enabled(), true, "即時重開後 world.is_audit_capture_enabled 應為 true")

	for _d2 in range(TEST_AUDIT_DAYS):
		s_on.step_day()
	s_on.flush_ai_audit_logger()
	var h_on: Dictionary = _collect_world_hash(s_on)

	_assert_eq(String(h_off["sha256"]), String(h_on["sha256"]), "30 天 ai_audit_logger OFF vs ON 世界雜湊必須完全一致")

	_assert_true(FileAccess.file_exists(TEST_LOG_PATH), "30 天 .jsonl 審計檔應已產生")
	var f: FileAccess = FileAccess.open(TEST_LOG_PATH, FileAccess.READ)
	var txt: String = f.get_as_text() if f != null else ""
	if f != null:
		f.close()
	var lines: PackedStringArray = txt.split("\n", false)
	_assert_true(lines.size() > 5, "30 天 .jsonl 應有多筆紀錄 (got=%d)" % lines.size())

	var float_errs: int = 0
	var saw_init: bool = false
	var saw_trade: bool = false
	var saw_monthly: bool = false
	var bad_disc: int = 0
	var bad_trade_fields: int = 0
	for ln in lines:
		var pr: Dictionary = StrictJson.parse(ln, false)
		if not bool(pr.get("ok", false)):
			float_errs += 1
			continue
		var ev: Dictionary = pr["value"] as Dictionary
		var ev_t: String = String(ev.get("ev", ""))
		if ev_t == "session_init":
			saw_init = true
		elif ev_t == "ai_trade":
			saw_trade = true
			for req_k in ["qty_units", "fleet_id", "intel_age_days", "port_id", "good_id", "realized_pnl_raw"]:
				if not ev.has(req_k):
					bad_trade_fields += 1
		elif ev_t == "monthly_silver_audit":
			saw_monthly = true
			if int(ev.get("discrepancy_raw", -999)) != 0:
				bad_disc += 1
		elif ev_t == "ai_daily_summary" or ev_t == "rival_monthly_snapshot":
			if not ev.has("net_worth_raw"):
				bad_trade_fields += 1
	_assert_eq(float_errs, 0, "30 天 .jsonl 全檔零浮點且格式合法")
	_assert_true(saw_init, ".jsonl 應含 session_init")
	_assert_true(saw_trade, ".jsonl 應含 ai_trade")
	_assert_true(saw_monthly, ".jsonl 應含 Day 30 monthly_silver_audit")
	_assert_eq(bad_disc, 0, "monthly_silver_audit discrepancy_raw 應為 0")
	_assert_eq(bad_trade_fields, 0, "ai_trade 與摘要紀錄應含 W1-A 高精度欄位")


func _run_all() -> void:
	UiRegistry.set_save_dir_override(TEST_SAVE_DIR)
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()

	var sess := GameSession.new()
	sess.set_ai_audit_logger_enabled(false, false)
	var sr: Dictionary = sess.start_new_game(TEST_SEED, {
		"home_port_id": TEST_HOME_PORT,
		"ship_type_id": "shachuan",
		"starting_cash": TEST_STARTING_CASH,
		"player_display_name": "靖海試號",
	})
	_assert_true(bool(sr.get("ok", false)), "主測試開局成功")
	UiRegistry.set_session(sess)
	sess.set_sim_speed(0)

	var screen: Node = (ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene).instantiate()
	root.add_child(screen)
	await process_frame

	var assets: AssetProvider = UiRegistry.get_assets()
	_test_market_share_and_titles(sess, assets)
	_test_workshop_rebuild_bridge(sess)
	await _test_naval_readout_and_battle_report_wiring(sess, screen)
	_test_split_names_and_audit_30d_determinism()

	screen.queue_free()
	await process_frame

	print("g38_w2a_bridges_smoke: %d checks, %d failures" % [_checks, _failures])
	quit(0 if _failures == 0 else 1)
