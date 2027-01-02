extends SceneTree
## G14 核心細粒度熱點剖析器與第 35 日確定性世界指紋基準（Headless）。
## 固定種子 1313 連續推進 35 個遊戲日（840 ticks），拆解：
##   1. 普通小時 Tick (1..23) 各子階段耗時與最慢 Top 5 Tick
##   2. 過日 Tick 24（全部 35 日 & 每週擴建日）Steps 1–11 各子階段耗時與未計時殘差
##   3. 第 30 日存檔序列化細部耗時（雜湊／紅線／export_save_state／encode_value／StrictJson.stringify）
##   4. 第 35 日確定性世界狀態 SHA-256 指紋（優化前後必須 100% 逐字元一致）

const GameSession = preload("res://ui/services/game_session.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const World = preload("res://core/world/world.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Accounting = preload("res://core/economy/accounting.gd")

const TEST_SAVE_DIR: String = "user://saves_g14_core_profiler"
const PERF_SEED: int = 1313
const SIM_DAYS: int = 35
const TICKS_PER_DAY: int = 24
const AUTOSAVE_DAY: int = 30
const WEEKLY_EXPANSION_MOD: int = 7
const TOP_SLOW_TICKS: int = 5
const USEC_PER_MS_F: float = 1000.0
const P95_NUM: int = 95
const P95_DEN: int = 100
const PCT_SCALE_F: float = 100.0


func _init() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


func _stats_ms(samples_us: Array) -> Dictionary:
	if samples_us.is_empty():
		return {"count": 0, "sum": 0.0, "avg": 0.0, "p95": 0.0, "max": 0.0}
	var sorted: Array = samples_us.duplicate()
	sorted.sort()
	var sum_us: int = 0
	for v in sorted:
		sum_us += int(v)
	var n: int = sorted.size()
	var p95_idx: int = clampi(((n * P95_NUM + P95_DEN - 1) / P95_DEN) - 1, 0, n - 1)
	return {
		"count": n,
		"sum": float(sum_us) / USEC_PER_MS_F,
		"avg": float(sum_us) / float(n) / USEC_PER_MS_F,
		"p95": float(int(sorted[p95_idx])) / USEC_PER_MS_F,
		"max": float(int(sorted[n - 1])) / USEC_PER_MS_F,
	}


func _print_row(label: String, samples_us: Array) -> void:
	var st: Dictionary = _stats_ms(samples_us)
	print("  %-44s | n=%3d | sum=%9.2f ms | avg=%8.3f ms | p95=%8.3f ms | max=%8.3f ms" % [
		label, int(st["count"]), float(st["sum"]), float(st["avg"]), float(st["p95"]), float(st["max"])
	])


func _print_phase_table(title: String, phase_totals: Dictionary, grand_total_usec: int) -> void:
	print("  [%s] total=%.2f ms" % [title, float(grand_total_usec) / USEC_PER_MS_F])
	var rows: Array = []
	var accounted_usec: int = 0
	for k_v in phase_totals:
		var ks: String = String(k_v)
		var us: int = int(phase_totals[k_v])
		if us > 0:
			rows.append([us, ks])
			accounted_usec += us
	var residual: int = maxi(0, grand_total_usec - accounted_usec)
	if residual > 0:
		rows.append([residual, "<uninstrumented_residual>"])
	rows.sort_custom(func(a: Array, b: Array) -> bool:
		if int(a[0]) != int(b[0]):
			return int(a[0]) > int(b[0])
		return String(a[1]) < String(b[1]))
	for row_v in rows:
		var row: Array = row_v
		var us: int = int(row[0])
		var pct: float = (float(us) * PCT_SCALE_F / float(grand_total_usec)) if grand_total_usec > 0 else 0.0
		print("    %-42s | %10.2f ms | %5.1f%%" % [String(row[1]), float(us) / USEC_PER_MS_F, pct])


func _append_canonical(val: Variant, buf: PackedStringArray) -> void:
	var t: int = typeof(val)
	if t == TYPE_NIL:
		buf.append("N")
	elif t == TYPE_BOOL:
		buf.append("T" if bool(val) else "F")
	elif t == TYPE_INT:
		buf.append("I:")
		buf.append(String.num_int64(int(val)))
	elif t == TYPE_STRING:
		buf.append("S:")
		buf.append(String.num_int64(String(val).length()))
		buf.append(":")
		buf.append(String(val))
	elif t == TYPE_PACKED_INT64_ARRAY:
		var pi: PackedInt64Array = val
		buf.append("PI[")
		for i in range(pi.size()):
			if i > 0:
				buf.append(",")
			buf.append(String.num_int64(int(pi[i])))
		buf.append("]")
	elif t == TYPE_PACKED_STRING_ARRAY:
		var ps: PackedStringArray = val
		buf.append("PS[")
		for i in range(ps.size()):
			if i > 0:
				buf.append(",")
			buf.append(String.num_int64(String(ps[i]).length()))
			buf.append(":")
			buf.append(String(ps[i]))
		buf.append("]")
	elif t == TYPE_ARRAY:
		var arr: Array = val
		buf.append("A[")
		for i in range(arr.size()):
			if i > 0:
				buf.append(",")
			_append_canonical(arr[i], buf)
		buf.append("]")
	elif t == TYPE_DICTIONARY:
		var d: Dictionary = val
		var pairs: Array = []
		for k_v in d.keys():
			var kb := PackedStringArray()
			_append_canonical(k_v, kb)
			pairs.append(["".join(kb), k_v])
		pairs.sort_custom(func(a: Array, b: Array) -> bool:
			return String(a[0]) < String(b[0]))
		buf.append("D{")
		for i in range(pairs.size()):
			if i > 0:
				buf.append(",")
			var pair: Array = pairs[i]
			buf.append(String(pair[0]))
			buf.append("=")
			_append_canonical(d[pair[1]], buf)
		buf.append("}")
	else:
		buf.append("U:")
		buf.append(str(t))


func _sha256_of_parts(parts: PackedStringArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update("".join(parts).to_utf8_buffer())
	return ctx.finish().hex_encode()


func _compute_world_fingerprint(world: World) -> Dictionary:
	var ledger: Ledger = world.ledger()
	var buf_all := PackedStringArray()
	buf_all.append("TICK=")
	buf_all.append(String.num_int64(world.current_tick()))
	buf_all.append("|DAY=")
	buf_all.append(String.num_int64(world.current_day()))
	buf_all.append("|ENTRIES=")
	buf_all.append(String.num_int64(ledger.total_entry_count()))

	var buf_wallets := PackedStringArray()
	var sorted_idx: PackedInt64Array = ledger.sorted_indices()
	for idx_v in sorted_idx:
		var idx: int = int(idx_v)
		buf_wallets.append("|")
		buf_wallets.append(String.num_int64(idx))
		buf_wallets.append(":")
		buf_wallets.append(String.num_int64(ledger.balance_of(idx)))
	buf_wallets.append("|MARS:")
	buf_wallets.append(String.num_int64(ledger.balance_of(Ledger.MARS_POOL_INDEX)))
	var h_wallets: String = _sha256_of_parts(buf_wallets)
	buf_all.append("|W=")
	buf_all.append(h_wallets)

	var buf_cities := PackedStringArray()
	var city_ids: PackedStringArray = world.list_city_ids()
	for cid_s in city_ids:
		var sim: SingleCitySimulation = world.get_city(cid_s)
		buf_cities.append("|C:")
		buf_cities.append(cid_s)
		buf_cities.append(":POP=")
		buf_cities.append(String.num_int64(sim.total_population()))
		buf_cities.append(":WS=")
		buf_cities.append(String.num_int64(sim.workshops().size()))
		buf_cities.append(":HB=")
		buf_cities.append(String.num_int64(sim.housing_buildings().size()))
		buf_cities.append(":WH=")
		_append_canonical(sim.city_warehouse().export_save_state(), buf_cities)
		buf_cities.append(":MK=")
		_append_canonical(sim.market().export_save_state(), buf_cities)
	var h_cities: String = _sha256_of_parts(buf_cities)
	buf_all.append("|C=")
	buf_all.append(h_cities)

	var buf_fleets := PackedStringArray()
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		buf_fleets.append("|F:")
		buf_fleets.append(fl.fleet_id)
		buf_fleets.append(":ST=")
		buf_fleets.append(fl.status)
		buf_fleets.append(":P=")
		buf_fleets.append(str(fl.current_port_id))
		buf_fleets.append(":V=")
		_append_canonical(fl.voyage, buf_fleets)
		buf_fleets.append(":H=")
		for sh_v in fl.ships:
			var sh: Dictionary = sh_v as Dictionary
			buf_fleets.append(String(sh.get("ship_id", "")))
			buf_fleets.append("@")
			buf_fleets.append(String.num_int64(int(sh.get("current_hull_raw", 0))))
			buf_fleets.append(";")
		buf_fleets.append(":CG=")
		_append_canonical(fl.cargo_hold.export_save_state(), buf_fleets)
	var h_fleets: String = _sha256_of_parts(buf_fleets)
	buf_all.append("|F=")
	buf_all.append(h_fleets)

	var buf_acc := PackedStringArray()
	var acc: Accounting = world.accounting_engine()
	if acc != null:
		_append_canonical(acc.export_save_state(), buf_acc)
	var h_acc: String = _sha256_of_parts(buf_acc)
	buf_all.append("|A=")
	buf_all.append(h_acc)

	var buf_full := PackedStringArray()
	_append_canonical(world.export_save_state(), buf_full)
	var h_full_state: String = _sha256_of_parts(buf_full)
	buf_all.append("|FS=")
	buf_all.append(h_full_state)

	return {
		"master": _sha256_of_parts(buf_all),
		"wallets": h_wallets,
		"cities": h_cities,
		"fleets": h_fleets,
		"accounting": h_acc,
		"full_state": h_full_state,
	}


func _profile_day30_save(session: GameSession, world: World) -> Dictionary:
	var built: Dictionary = session.get("_built") as Dictionary
	var ui_st: Dictionary = session.ui_session_save_state({})

	var t_hash0: int = Time.get_ticks_usec()
	var hash_res: Dictionary = WorldSave.compute_data_sha256_bundle("")
	var t_hash1: int = Time.get_ticks_usec()

	var t_int0: int = Time.get_ticks_usec()
	var int_res: Dictionary = WorldSave.verify_world_integrity(world)
	var t_int1: int = Time.get_ticks_usec()

	var t_exp0: int = Time.get_ticks_usec()
	var raw_world: Dictionary = world.export_save_state()
	var t_exp1: int = Time.get_ticks_usec()

	var t_encw0: int = Time.get_ticks_usec()
	var enc_w: Dictionary = WorldSave.encode_value(raw_world)
	var t_encw1: int = Time.get_ticks_usec()

	var t_encu0: int = Time.get_ticks_usec()
	var enc_u: Dictionary = WorldSave.encode_value(ui_st)
	var t_encu1: int = Time.get_ticks_usec()

	var save_dict: Dictionary = {
		"header": {
			"save_schema_version": WorldSave.SAVE_SCHEMA_VERSION,
			"data_sha256_bundle": hash_res.get("hashes", {}),
			"save_label": "G14剖測",
			"save_kind": "autosave",
			"saved_unix_sec": 1766400000,
			"day_index": world.current_day(),
			"tick_index": world.current_tick(),
		},
		"world_state": enc_w.get("value", {}),
		"ui_session_state": enc_u.get("value", {}),
	}

	var t_str0: int = Time.get_ticks_usec()
	var json_res: Dictionary = StrictJson.stringify(save_dict)
	var t_str1: int = Time.get_ticks_usec()

	var t_full0: int = Time.get_ticks_usec()
	var full_res: Dictionary = session.export_session_save_dict("G14剖測", {}, 1766400000, "autosave", "")
	var t_full1: int = Time.get_ticks_usec()

	var full_text: String = String(full_res.get("json_text", ""))
	var full_bytes: int = full_text.to_utf8_buffer().size()
	var full_hash_ctx := HashingContext.new()
	full_hash_ctx.start(HashingContext.HASH_SHA256)
	full_hash_ctx.update(full_text.to_utf8_buffer())
	var save_sha256: String = full_hash_ctx.finish().hex_encode()

	return {
		"ok": bool(hash_res.get("ok", false)) and bool(int_res.get("ok", false)) and bool(enc_w.get("ok", false)) and bool(enc_u.get("ok", false)) and bool(json_res.get("ok", false)) and bool(full_res.get("ok", false)),
		"bytes": full_bytes,
		"save_sha256": save_sha256,
		"us_sha256_bundle": t_hash1 - t_hash0,
		"us_verify_integrity": t_int1 - t_int0,
		"us_world_export": t_exp1 - t_exp0,
		"us_encode_world": t_encw1 - t_encw0,
		"us_encode_ui": t_encu1 - t_encu0,
		"us_stringify": t_str1 - t_str0,
		"us_full_export": t_full1 - t_full0,
		"built_non_empty": not built.is_empty(),
	}


func _run() -> void:
	UiRegistry.set_save_dir_override(TEST_SAVE_DIR)
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()

	var session := GameSession.new()
	var start_res: Dictionary = session.start_new_game(PERF_SEED, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "50000",
		"player_display_name": "效能測商",
	})
	if not bool(start_res.get("ok", false)):
		push_error("[G14-PROF] start_new_game failed: %s" % String(start_res.get("error", "")))
		quit(1)
		return
	session.set_sim_speed(0)
	UiRegistry.set_session(session)

	var world: World = session.world()
	world.enable_phase_profiling()
	var prev_phases: Dictionary = world.phase_timings_snapshot_usec()

	var us_hour: Array = []
	var us_day_end: Array = []
	var us_weekly_day_end: Array = []
	var hour_phase_totals: Dictionary = {}
	var day_phase_totals: Dictionary = {}
	var weekly_phase_totals: Dictionary = {}
	var hour_total_usec: int = 0
	var day_total_usec: int = 0
	var weekly_total_usec: int = 0
	var slow_hour_ticks: Array = []
	var save_prof: Dictionary = {}

	var total_ticks: int = SIM_DAYS * TICKS_PER_DAY
	for step_i in range(total_ticks):
		var t0: int = Time.get_ticks_usec()
		var res: Dictionary = world.advance_tick()
		var t1: int = Time.get_ticks_usec()
		if not bool(res.get("ok", false)):
			push_error("[G14-PROF] advance_tick failed at step %d: %s" % [step_i, String(res.get("error", ""))])
			quit(1)
			return

		var dt: int = t1 - t0
		var cur_phases: Dictionary = world.phase_timings_snapshot_usec()
		var deltas: Dictionary = {}
		for k_v in cur_phases:
			var ks: String = String(k_v)
			var dv: int = int(cur_phases[k_v]) - int(prev_phases.get(ks, 0))
			if dv > 0:
				deltas[ks] = dv
		prev_phases = cur_phases

		var day_done: bool = res.get("daily_settlement", null) != null
		var completed_day: int = world.current_day()
		var tick_idx: int = int(res.get("tick_index", step_i + 1))
		var tick_in_day: int = int(res.get("tick_in_day", 0))

		if day_done:
			us_day_end.append(dt)
			day_total_usec += dt
			for k_v in deltas:
				var ks: String = String(k_v)
				day_phase_totals[ks] = int(day_phase_totals.get(ks, 0)) + int(deltas[k_v])
			if completed_day > 0 and (completed_day % WEEKLY_EXPANSION_MOD) == 0:
				us_weekly_day_end.append(dt)
				weekly_total_usec += dt
				for k_v in deltas:
					var ks: String = String(k_v)
					weekly_phase_totals[ks] = int(weekly_phase_totals.get(ks, 0)) + int(deltas[k_v])
		else:
			us_hour.append(dt)
			hour_total_usec += dt
			for k_v in deltas:
				var ks: String = String(k_v)
				hour_phase_totals[ks] = int(hour_phase_totals.get(ks, 0)) + int(deltas[k_v])
			slow_hour_ticks.append({
				"dt": dt,
				"tick_idx": tick_idx,
				"day": completed_day + 1,
				"tick_in_day": tick_in_day,
				"deltas": deltas,
			})

		session.call("_refresh_visited_ports")
		if day_done:
			session.call("_refresh_port_tiers")
			session.call("_record_merchant_ring_and_port_pops")
			session.call("record_daily_price_snapshot")
		session.call("_poll_notices")

		if day_done and completed_day == AUTOSAVE_DAY:
			save_prof = _profile_day30_save(session, world)

	slow_hour_ticks.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["dt"]) > int(b["dt"]))

	var fp: Dictionary = _compute_world_fingerprint(world)

	print("================================================================================================")
	print("[G14 CORE HOTSPOTS PROFILER] seed=%d, days=%d (%d ticks)" % [PERF_SEED, SIM_DAYS, total_ticks])
	print("------------------------------------------------------------------------------------------------")
	print("[1] 總覽 stats")
	_print_row("Ordinary Hour Tick (1..23)", us_hour)
	_print_row("Day-End Tick 24 (all 35 days)", us_day_end)
	_print_row("Weekly Expansion Tick 24 (day % 7 == 0)", us_weekly_day_end)
	print("------------------------------------------------------------------------------------------------")
	print("[2] 分項拆解")
	_print_phase_table("Ordinary Hour Ticks TOTAL", hour_phase_totals, hour_total_usec)
	print("")
	_print_phase_table("Day-End Tick 24 TOTAL (35 days)", day_phase_totals, day_total_usec)
	print("")
	_print_phase_table("Weekly Expansion Tick 24 TOTAL (5 days)", weekly_phase_totals, weekly_total_usec)
	print("------------------------------------------------------------------------------------------------")
	print("[3] 最慢 Top %d 普通小時 Tick" % TOP_SLOW_TICKS)
	var limit: int = mini(TOP_SLOW_TICKS, slow_hour_ticks.size())
	for i in range(limit):
		var row: Dictionary = slow_hour_ticks[i]
		print("  #%d tick=%d (day=%d hr=%d) total=%.2f ms" % [
			i + 1, int(row["tick_idx"]), int(row["day"]), int(row["tick_in_day"]), float(int(row["dt"])) / USEC_PER_MS_F
		])
		var d_arr: Array = []
		var dm: Dictionary = row["deltas"] as Dictionary
		for k_v in dm:
			d_arr.append([int(dm[k_v]), String(k_v)])
		d_arr.sort_custom(func(a: Array, b: Array) -> bool:
			return int(a[0]) > int(b[0]))
		for dv in d_arr:
			var dp: Array = dv
			print("      %-40s %9.2f ms" % [String(dp[1]), float(int(dp[0])) / USEC_PER_MS_F])
	print("------------------------------------------------------------------------------------------------")
	print("[4] 第 %d 日存檔序列化細部拆解 (ok=%s, bytes=%d)" % [AUTOSAVE_DAY, str(save_prof.get("ok", false)), int(save_prof.get("bytes", 0))])
	print("  %-44s | %9.2f ms" % ["compute_data_sha256_bundle()", float(int(save_prof.get("us_sha256_bundle", 0))) / USEC_PER_MS_F])
	print("  %-44s | %9.2f ms" % ["verify_world_integrity()", float(int(save_prof.get("us_verify_integrity", 0))) / USEC_PER_MS_F])
	print("  %-44s | %9.2f ms" % ["world.export_save_state()", float(int(save_prof.get("us_world_export", 0))) / USEC_PER_MS_F])
	print("  %-44s | %9.2f ms" % ["WorldSave.encode_value(world_state)", float(int(save_prof.get("us_encode_world", 0))) / USEC_PER_MS_F])
	print("  %-44s | %9.2f ms" % ["WorldSave.encode_value(ui_session_state)", float(int(save_prof.get("us_encode_ui", 0))) / USEC_PER_MS_F])
	print("  %-44s | %9.2f ms" % ["StrictJson.stringify(save_dict)", float(int(save_prof.get("us_stringify", 0))) / USEC_PER_MS_F])
	print("  %-44s | %9.2f ms" % ["session.export_session_save_dict() TOTAL", float(int(save_prof.get("us_full_export", 0))) / USEC_PER_MS_F])
	print("  DAY30_SAVE_SHA256=%s" % String(save_prof.get("save_sha256", "")))
	print("------------------------------------------------------------------------------------------------")
	print("[5] 第 %d 日確定性世界指紋" % SIM_DAYS)
	print("  FP_MASTER=%s" % String(fp["master"]))
	print("  FP_WALLETS=%s" % String(fp["wallets"]))
	print("  FP_CITIES=%s" % String(fp["cities"]))
	print("  FP_FLEETS=%s" % String(fp["fleets"]))
	print("  FP_ACCOUNTING=%s" % String(fp["accounting"]))
	print("  FP_FULL_STATE=%s" % String(fp["full_state"]))
	print("================================================================================================")

	save_mgr.clear_all_saves_for_test()
	quit(0 if bool(save_prof.get("ok", false)) else 1)
