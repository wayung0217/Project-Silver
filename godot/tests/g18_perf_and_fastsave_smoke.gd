extends SceneTree
## G18 專項無頭驗收測試（TD-01 算力降載 ＋ TD-02 存檔瘦身與高速非同步存檔）：
##   1. data/economy_rules.json 之 trader_ai_perf 與 save_retention 參數載入、驗證與零浮點檢查；
##   2. 商號 AI 閒置冷卻與即時喚醒、顧問錯峰排班間隔驗證；
##   3. 第 30 天 v2 存檔體積 < 1.5 MB、主執行緒自動存檔停頓 < 300 ms、背景寫檔完整落碟且零浮點；
##   4. v2 存檔 → 還原 → 續跑 7 天與連續直跑逐位元 0 raw 一致、五大紅線恆為 0 raw；
##   5. 向下相容舊版 schema_version = 1 存檔結構（舊版 burn_memory／GoodRingSeries／broker_intel／city_grid／city_expansion）還原成功且五大紅線 0 raw；
##   6. 第 30 天 vs 第 60 天存檔成長有界檢查。

const StrictJson = preload("res://core/io/strict_json.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const TraderAdvisor = preload("res://core/shipping/trader_advisor.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")

const TEST_SEED: int = 1313
const TICKS_PER_DAY: int = 24
const DAY_30: int = 30
const DAY_60: int = 60
const PARITY_DAYS: int = 7
# G18 1x 基線（102 工坊）為 1.30 MB／門檻 1.5 MB；G19 5x（485 工坊）實測 1,627,224 bytes (1.55 MB)，同步調為 1.9 MB 保留成長餘裕。
const MAX_DAY30_SAVE_BYTES: int = 1900000
const MAX_AUTOSAVE_MAIN_MS: int = 300
const MAX_GROWTH_RATIO_NUM: int = 25
const MAX_GROWTH_RATIO_DEN: int = 10
const TEST_UNIX_TS: int = 1766500000
const TMP_SAVE_DIR: String = "user://g18_smoke_saves"

var _failed: int = 0


func _fail(msg: String) -> void:
	_failed += 1
	printerr("[FAIL] %s" % msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual=%d, expected=%d)" % [msg, actual, expected])


func _assert_redlines_zero(res: Dictionary, label: String) -> void:
	_assert_true(bool(res.get("ok", false)), "%s 紅線檢核應成功: %s" % [label, String(res.get("error", ""))])
	var r: Dictionary = res.get("redlines", {}) as Dictionary
	for rk in ["money_err_raw", "goods_max_diff_raw", "cash_max_diff_raw", "fleet_max_diff_raw", "lord_div_max_diff_raw"]:
		_assert_eq_int(int(r.get(rk, -1)), 0, "%s 紅線 %s 須為 0" % [label, rk])


func _canonical_json(gs: GameSession, tag: String) -> String:
	var exp_res: Dictionary = gs.export_session_save_dict(tag, {}, TEST_UNIX_TS, "g18_parity")
	if not bool(exp_res.get("ok", false)):
		_fail("%s 匯出失敗: %s" % [tag, String(exp_res.get("error", ""))])
		return ""
	var sd: Dictionary = exp_res["save_dict"]
	var ui_clean: Dictionary = (sd["ui_session_state"] as Dictionary).duplicate(true)
	ui_clean.erase("camera")
	var payload: Dictionary = {
		"world_state": sd["world_state"],
		"ui_session_state": ui_clean,
	}
	var sr: Dictionary = StrictJson.stringify(payload)
	if not bool(sr.get("ok", false)):
		_fail("%s StrictJson.stringify 失敗: %s" % [tag, String(sr.get("error", ""))])
		return ""
	return String(sr["text"])


func _convert_v2_dict_to_legacy_v1(v2_dict: Dictionary) -> Dictionary:
	var sd: Dictionary = v2_dict.duplicate(true)
	(sd["header"] as Dictionary)["save_schema_version"] = 1
	var ws: Dictionary = sd["world_state"] as Dictionary

	# 1. broker_intel：展開 dc_pool / spec_pool / ldp_pool / wsc_pool / gkeys_pool 為 v1 內嵌字典
	if ws.has("broker_intel"):
		var bi: Dictionary = ws["broker_intel"] as Dictionary
		var pool: Array = bi.get("snap_pool", []) as Array
		var dc_pool: Array = bi.get("dc_pool", []) as Array
		var spec_pool: Array = bi.get("spec_pool", []) as Array
		var ldp_pool: Array = bi.get("ldp_pool", []) as Array
		var wsc_pool: Array = bi.get("wsc_pool", []) as Array
		var gkeys_pool: Array = bi.get("gkeys_pool", []) as Array
		for i in range(pool.size()):
			var sn: Dictionary = pool[i] as Dictionary
			if sn.has("dc_i"):
				var dce: Variant = dc_pool[int(sn["dc_i"])]
				if dce is Array:
					var dks: Array = gkeys_pool[int((dce as Array)[0])]
					var dvs: Array = (dce as Array)[1]
					var dc_d: Dictionary = {}
					for ki in range(dks.size()):
						dc_d[String(dks[ki])] = [dvs[ki * 2], dvs[ki * 2 + 1]]
					sn["daily_consumption"] = dc_d
				else:
					sn["daily_consumption"] = (dce as Dictionary).duplicate(true)
				sn.erase("dc_i")
			if sn.has("tdc_i"):
				var tdce: Variant = dc_pool[int(sn["tdc_i"])]
				if tdce is Array:
					var tks: Array = gkeys_pool[int((tdce as Array)[0])]
					var tvs: Array = (tdce as Array)[1]
					var tdc_d: Dictionary = {}
					for ki in range(tks.size()):
						tdc_d[String(tks[ki])] = [tvs[ki * 2], tvs[ki * 2 + 1]]
					sn["true_daily_consumption"] = tdc_d
				else:
					sn["true_daily_consumption"] = (tdce as Dictionary).duplicate(true)
				sn.erase("tdc_i")
			if sn.has("sp_i"):
				sn["specialty_goods"] = (spec_pool[int(sn["sp_i"])] as Dictionary).duplicate(true)
				sn.erase("sp_i")
			if sn.has("ldp_i"):
				sn["local_daily_production"] = (ldp_pool[int(sn["ldp_i"])] as Dictionary).duplicate(true)
				sn.erase("ldp_i")
			if sn.has("wsc_i"):
				sn["active_workshop_counts_by_good"] = (wsc_pool[int(sn["wsc_i"])] as Dictionary).duplicate(true)
				sn.erase("wsc_i")
			if sn.has("stk_p"):
				var sp_a: Array = sn["stk_p"] as Array
				var sks: Array = gkeys_pool[int(sp_a[0])]
				var svs: Array = sp_a[1]
				var stk_d: Dictionary = {}
				for ki in range(sks.size()):
					stk_d[String(sks[ki])] = int(svs[ki])
				sn["stocks_by_good"] = stk_d
				sn.erase("stk_p")
			sn["qty_scale"] = 1000
			sn["money_scale"] = 100
			sn["is_five_band"] = true
			sn["k_buy"] = [1, 1]
			sn["k_sell"] = [1, 1]
		for pk in ["dc_pool", "spec_pool", "ldp_pool", "wsc_pool", "gkeys_pool"]:
			bi.erase(pk)

	# 2. trader_ai.burn_memory：展開為 v1 字典格式（severity 維持 G17B pi64 BigFrac 對）
	if ws.has("trader_ai"):
		var tai: Dictionary = ws["trader_ai"] as Dictionary
		var bm_in: Dictionary = tai.get("burn_memory", {}) as Dictionary
		var bm_v1: Dictionary = {}
		for ok in bm_in:
			var recs: Dictionary = bm_in[ok] as Dictionary
			var r_out: Dictionary = {}
			for bk in recs:
				var rv: Variant = recs[bk]
				if rv is Array:
					var parts: PackedStringArray = String(bk).split(TraderAdvisor.KEY_SEP)
					var sev_pair: Array = (rv as Array)[1] as Array
					var sev_v1: Array = []
					for comp in sev_pair:
						if typeof(comp) == TYPE_INT:
							var ci: int = int(comp)
							sev_v1.append({WorldSave.TAG_KEY: WorldSave.TAG_PI64, "v": [0, 0] if ci == 0 else [1 if ci > 0 else -1, absi(ci)]})
						else:
							sev_v1.append(comp)
					r_out[bk] = {
						"port_id": parts[0] if parts.size() >= 1 else "",
						"good_id": parts[1] if parts.size() >= 2 else "",
						"last_burn_tick": int((rv as Array)[0]),
						"severity": sev_v1,
					}
				else:
					r_out[bk] = (rv as Dictionary).duplicate(true)
			bm_v1[ok] = r_out
		tai["burn_memory"] = bm_v1

	# 3. city_grids：道路還原為 {gx, gy, style} 字典
	if ws.has("city_grids"):
		var cg: Dictionary = ws["city_grids"] as Dictionary
		for cid in cg:
			var g_st: Dictionary = cg[cid] as Dictionary
			var roads_in: Array = g_st.get("roads", []) as Array
			var roads_v1: Array = []
			for rv in roads_in:
				if rv is Array:
					var rk: int = int((rv as Array)[0])
					roads_v1.append({"gx": rk & 0xFFFF, "gy": rk >> 16, "style": String((rv as Array)[1])})
				else:
					roads_v1.append((rv as Dictionary).duplicate(true))
			g_st["roads"] = roads_v1

	# 4. city_expansion：展開 flat/tuple 陣列為 v1 字典列（BigFrac 以 WorldSave pi64 格式編碼）
	if ws.has("city_expansion"):
		var ce: Dictionary = ws["city_expansion"] as Dictionary
		var gl_in: Dictionary = ce.get("group_loss_history", {}) as Dictionary
		for cid in gl_in:
			var cmap: Dictionary = gl_in[cid] as Dictionary
			for gk in cmap:
				var gl_arr: Array = cmap[gk] as Array
				var gl_v1: Array = []
				for row_v in gl_arr:
					if row_v is Array:
						var ra: Array = row_v as Array
						var p_v1: Array = []
						for comp in [ra[1], ra[2]]:
							if typeof(comp) == TYPE_INT:
								var ci: int = int(comp)
								p_v1.append({WorldSave.TAG_KEY: WorldSave.TAG_PI64, "v": [0, 0] if ci == 0 else [1 if ci > 0 else -1, absi(ci)]})
							else:
								p_v1.append(comp)
						gl_v1.append({
							"day_index": int(ra[0]),
							"actual_profit": p_v1,
							"is_mild_loss": int(ra[3]) != 0,
							"is_severe_loss": int(ra[4]) != 0,
						})
					else:
						gl_v1.append((row_v as Dictionary).duplicate(true))
				cmap[gk] = gl_v1
		var gs_in: Dictionary = ce.get("good_signal_history", {}) as Dictionary
		for cid in gs_in:
			var smap: Dictionary = gs_in[cid] as Dictionary
			for gid in smap:
				var arr: Array = smap[gid] as Array
				var rows_v1: Array = []
				if not arr.is_empty() and not (arr[0] is Array) and not (arr[0] is Dictionary):
					var cnt: int = arr.size() / 5
					for i in range(cnt):
						var bo: int = i * 5
						var px_v1: Array = []
						for comp in [arr[bo + 1], arr[bo + 2]]:
							if typeof(comp) == TYPE_INT:
								var ci: int = int(comp)
								px_v1.append({WorldSave.TAG_KEY: WorldSave.TAG_PI64, "v": [0, 0] if ci == 0 else [1 if ci > 0 else -1, absi(ci)]})
							else:
								px_v1.append(comp)
						rows_v1.append({
							"day_index": int(arr[bo]),
							"price": px_v1,
							"band": int(arr[bo + 3]),
							"stock_raw": int(arr[bo + 4]),
						})
				else:
					rows_v1 = arr.duplicate(true)
				smap[gid] = rows_v1

	# 5. broker_macro_stats.books：將 GoodRingSeries 陣列展開為 v1 字典
	if ws.has("broker_macro_stats"):
		var bms: Dictionary = ws["broker_macro_stats"] as Dictionary
		var lw: int = int(bms.get("long_window_days", 360))
		var books: Dictionary = bms.get("books", {}) as Dictionary
		for bid in books:
			var bm: Dictionary = books[bid] as Dictionary
			for gid in bm:
				var ev: Variant = bm[gid]
				if ev is Array:
					var ea: Array = ev as Array
					var ring_arr: Array = []
					ring_arr.resize(lw)
					ring_arr.fill(-1)
					if ea.is_empty():
						bm[gid] = {"ring_price_raw": ring_arr, "head_idx": 0, "recorded_days": 0}
					else:
						var h_i: int = int(ea[0])
						var r_d: int = int(ea[1])
						var f_a: Array = ea[9] as Array
						var fc: int = mini(f_a.size(), lw)
						for fi in range(fc):
							var sl: int = (h_i - fc + fi) % lw
							if sl < 0:
								sl += lw
							ring_arr[sl] = int(f_a[fi])
						bm[gid] = {
							"ring_price_raw": ring_arr,
							"head_idx": h_i,
							"recorded_days": r_d,
							"rolling_sum_short_raw": int(ea[2]),
							"rolling_valid_days_short": int(ea[3]),
							"rolling_sum_long_raw": int(ea[4]),
							"rolling_valid_days_long": int(ea[5]),
							"all_time_sum_raw": int(ea[6]),
							"all_time_valid_days": int(ea[7]),
							"last_price_raw": int(ea[8]),
						}
	return sd


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	print("[G18] === G18 TD-01 & TD-02 專項無頭驗收開始 ===")

	# 1. 驗證 data/economy_rules.json 之 trader_ai_perf 與 save_retention
	var loaded: Dictionary = WorldBuilder.load_and_build_world("", {"seed_override": TEST_SEED})
	_assert_true(bool(loaded.get("ok", false)), "WorldBuilder.load_and_build_world 須成功")
	if not bool(loaded.get("ok", false)):
		quit(1)
		return
	var built_d: Dictionary = loaded["built"] as Dictionary
	var rules: Dictionary = ((built_d["world"].get("_world_ctx") as Dictionary).get("rules", {}) as Dictionary) if built_d.has("world") else {}
	if rules.is_empty():
		var wdl: Dictionary = preload("res://core/world/world_data_loader.gd").load_world_data("")
		rules = (wdl["bundle"] as Dictionary)["rules"] if wdl.has("bundle") else {}
	_assert_true(rules.has("trader_ai_perf"), "rules 必須含 trader_ai_perf")
	_assert_true(rules.has("save_retention"), "rules 必須含 save_retention")
	var perf_cfg: Dictionary = rules["trader_ai_perf"]
	var ret_cfg: Dictionary = rules["save_retention"]
	_assert_true(bool(perf_cfg["enabled"]), "trader_ai_perf.enabled 應為 true")
	_assert_true(int(perf_cfg["idle_replan_cooldown_hours"]) > 0, "idle_replan_cooldown_hours 應 > 0")
	_assert_true(int(perf_cfg["advisor_replan_interval_days"]) > 0, "advisor_replan_interval_days 應 > 0")
	_assert_true(int(ret_cfg["ledger_retain_days"]) > 0, "ledger_retain_days 應 > 0")

	# 2. 初始化 GameSession 與暫存 SaveSlotManager，推進到第 30 天
	var gs := GameSession.new()
	var init_r: Dictionary = gs.start_new_game(TEST_SEED)
	_assert_true(bool(init_r.get("ok", false)), "GameSession.start_new_game 須成功")
	var mgr := SaveSlotManager.new(TMP_SAVE_DIR)
	for _i in range(DAY_30 * TICKS_PER_DAY):
		var sr: Dictionary = gs.step_tick()
		if not bool(sr.get("ok", false)):
			_fail("推進第 30 天失敗: %s" % String(sr.get("error", "")))
			break

	# 確認 AI 顧問錯峰間隔已生效
	var ai_h = gs.world().trader_ai_handler()
	var ai_cfg: Dictionary = ai_h.get("_config")
	_assert_eq_int(int(ai_cfg["perf_advisor_replan_interval_days"]), int(perf_cfg["advisor_replan_interval_days"]), "AI 實例須載入 advisor_replan_interval_days")
	_assert_eq_int(int(ai_cfg["perf_idle_replan_cooldown_hours"]), int(perf_cfg["idle_replan_cooldown_hours"]), "AI 實例須載入 idle_replan_cooldown_hours")
	_assert_true(int(ai_h.telemetry()["trade_dispatches"]) > 0, "30 天內 AI 商號須持續正常出航貿易")

	# 3. 驗證主執行緒自動存檔耗時 < 300 ms、體積、零浮點與背景落碟
	var t0: int = Time.get_ticks_usec()
	var as_r: Dictionary = mgr.save_autosave_async(gs, {}, TEST_UNIX_TS)
	var main_block_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0
	_assert_true(bool(as_r.get("ok", false)), "save_autosave_async 須成功: %s" % String(as_r.get("error", "")))
	var wait_r: Dictionary = mgr.wait_for_pending_autosave()
	_assert_true(bool(wait_r.get("ok", true)), "wait_for_pending_autosave 須成功: %s" % String(wait_r.get("error", "")))
	var slot_id: String = String(as_r.get("slot_id", "auto_1"))
	var auto_path: String = TMP_SAVE_DIR.path_join("%s.sav.json" % slot_id)
	_assert_true(FileAccess.file_exists(auto_path), "%s.sav.json 須已落碟" % slot_id)
	var sav_txt: String = FileAccess.get_file_as_string(auto_path)
	var day30_bytes: int = sav_txt.to_utf8_buffer().size()
	var pi64_cnt: int = sav_txt.count("\"%s\":\"%s\"" % [WorldSave.TAG_KEY, WorldSave.TAG_PI64])
	print("[G18] Day 30 save bytes=%d (%.2f MB), pi64_wrappers=%d, autosave main_block=%.2f ms" % [day30_bytes, float(day30_bytes) / 1048576.0, pi64_cnt, main_block_ms])
	_assert_true(day30_bytes < MAX_DAY30_SAVE_BYTES, "第 30 天未壓縮存檔須 < 1.9 MB (G19 5x 485 工坊, actual=%d)" % day30_bytes)
	_assert_true(main_block_ms < float(MAX_AUTOSAVE_MAIN_MS), "主執行緒自動存檔停頓須 < 300 ms (actual=%.2f ms)" % main_block_ms)

	var p_res: Dictionary = StrictJson.parse(sav_txt, false)
	_assert_true(bool(p_res.get("ok", false)), "v2 存檔須嚴格符合零浮點 StrictJson: %s" % String(p_res.get("error", "")))
	var v2_dict: Dictionary = p_res["value"] as Dictionary
	_assert_eq_int(int((v2_dict["header"] as Dictionary)["save_schema_version"]), WorldSave.SAVE_SCHEMA_VERSION, "存檔版號須為 SAVE_SCHEMA_VERSION (2)")

	# 4. v2 存檔 → 還原 → 續跑 7 天與連續直跑 0 raw 誤差
	var gs_reloaded := GameSession.new()
	var lr_v2: Dictionary = gs_reloaded.load_session_from_save_dict(v2_dict)
	_assert_true(bool(lr_v2.get("ok", false)), "v2 存檔還原須成功: %s" % String(lr_v2.get("error", "")))
	_assert_redlines_zero(WorldSave.verify_world_integrity(gs_reloaded.world()), "v2 還原當刻")
	for _j in range(PARITY_DAYS * TICKS_PER_DAY):
		_assert_true(bool(gs.step_tick().get("ok", false)), "直跑續推 7 天")
		_assert_true(bool(gs_reloaded.step_tick().get("ok", false)), "v2 重載續推 7 天")
	var canon_direct: String = _canonical_json(gs, "direct_d37")
	var canon_reloaded: String = _canonical_json(gs_reloaded, "reloaded_d37")
	_assert_true(not canon_direct.is_empty() and canon_direct == canon_reloaded, "v2 重載續跑 7 天與連續直跑須 100% 逐位元一致")
	_assert_redlines_zero(WorldSave.verify_world_integrity(gs_reloaded.world()), "v2 重載續跑 7 天")

	# 5. 向下相容舊版 schema_version = 1 存檔還原與五大紅線 0 raw
	var v1_dict: Dictionary = _convert_v2_dict_to_legacy_v1(v2_dict)
	var gs_v1 := GameSession.new()
	var lr_v1: Dictionary = gs_v1.load_session_from_save_dict(v1_dict)
	_assert_true(bool(lr_v1.get("ok", false)), "舊版 v1 存檔還原須成功: %s" % String(lr_v1.get("error", "")))
	_assert_redlines_zero(WorldSave.verify_world_integrity(gs_v1.world()), "舊版 v1 還原當刻")
	for _k in range(TICKS_PER_DAY):
		_assert_true(bool(gs_v1.step_tick().get("ok", false)), "舊版 v1 還原後推進 1 天")
	_assert_redlines_zero(WorldSave.verify_world_integrity(gs_v1.world()), "舊版 v1 推進 1 天後")

	# 6. 第 30 天 vs 第 60 天體積有界成長檢查
	for _m in range((DAY_60 - DAY_30 - PARITY_DAYS) * TICKS_PER_DAY):
		_assert_true(bool(gs.step_tick().get("ok", false)), "推進至第 60 天")
	var exp60: Dictionary = gs.export_session_save_dict("d60", {}, TEST_UNIX_TS, "d60")
	_assert_true(bool(exp60.get("ok", false)), "第 60 天匯出須成功")
	var s60: Dictionary = StrictJson.stringify(exp60["save_dict"])
	_assert_true(bool(s60.get("ok", false)), "第 60 天 StrictJson.stringify 須成功")
	var day60_bytes: int = String(s60["text"]).to_utf8_buffer().size()
	var ratio: float = float(day60_bytes) / float(maxi(1, day30_bytes))
	print("[G18] Day 60 save bytes=%d (%.2f MB), ratio d60/d30=%.2fx" % [day60_bytes, float(day60_bytes) / 1048576.0, ratio])
	_assert_true(day60_bytes * MAX_GROWTH_RATIO_DEN <= day30_bytes * MAX_GROWTH_RATIO_NUM, "第 60 天存檔成長倍率須 <= 2.5x (actual=%.2fx)" % ratio)

	# 清理暫存測試存檔目錄
	var d_abs: String = ProjectSettings.globalize_path(TMP_SAVE_DIR)
	if DirAccess.dir_exists_absolute(d_abs):
		var da: DirAccess = DirAccess.open(TMP_SAVE_DIR)
		if da != null:
			da.list_dir_begin()
			var fn: String = da.get_next()
			while not fn.is_empty():
				if not da.current_is_dir():
					da.remove(fn)
				fn = da.get_next()
			da.list_dir_end()
		DirAccess.remove_absolute(d_abs)

	if _failed > 0:
		printerr("[G18] FAILED: %d checks failed" % _failed)
		quit(1)
	else:
		print("[G18] ALL CHECKS PASSED (0 failures)")
		quit(0)
