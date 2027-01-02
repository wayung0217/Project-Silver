extends RefCounted
## M3B population 黃金檔重算（1:1 驗證 population.gd ＋ BigFrac 超 64-bit 長期壓測與效能計時）。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const Population = preload("res://core/economy/population.gd")


static func _cls_int(s: String) -> int:
	return Settlement.CLASS_VALUES.find(s)


static func _bf_cls_in(mp: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k in mp:
		out[_cls_int(k)] = BigFrac.from_text_pair(mp[k])
	return out


static func _int_cls_in(mp: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k in mp:
		out[_cls_int(k)] = mp[k]
	return out


static func _bf_cls_out(mp: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		if mp.has(cls):
			out[Settlement.CLASS_VALUES[cls]] = BigFrac.to_text_pair(mp[cls])
	return out


static func _int_cls_out(mp: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		if mp.has(cls):
			out[Settlement.CLASS_VALUES[cls]] = mp[cls]
	return out


static func _nested_bf_in(mp: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for cls_str in mp:
		var inner: Dictionary = {}
		var src: Dictionary = mp[cls_str]
		for gid in src:
			inner[gid] = BigFrac.from_text_pair(src[gid])
		out[_cls_int(cls_str)] = inner
	return out


static func _rem_in(r: Dictionary) -> Dictionary:
	return {
		"upgrade_by_class": _bf_cls_in(r["upgrade_by_class"]),
		"poor_migration": BigFrac.from_text_pair(r["poor_migration"]),
		"unemployed_demote_by_class": _bf_cls_in(r["unemployed_demote_by_class"]),
		"rich_demote": BigFrac.from_text_pair(r["rich_demote"]),
		"leave_by_class": _bf_cls_in(r["leave_by_class"]),
	}


static func _rem_out(r: Dictionary) -> Dictionary:
	return {
		"upgrade_by_class": _bf_cls_out(r["upgrade_by_class"]),
		"poor_migration": BigFrac.to_text_pair(r["poor_migration"]),
		"unemployed_demote_by_class": _bf_cls_out(r["unemployed_demote_by_class"]),
		"rich_demote": BigFrac.to_text_pair(r["rich_demote"]),
		"leave_by_class": _bf_cls_out(r["leave_by_class"]),
	}


static func _ws_out(w: Dictionary) -> Dictionary:
	return {
		"workshop_id": w["workshop_id"],
		"worker_class": Settlement.CLASS_VALUES[w["worker_class"]],
		"active_workers": w["active_workers"],
		"max_workers": w["max_workers"],
		"is_mothballed": w["is_mothballed"],
		"is_city_owned": w["is_city_owned"],
		"effective_max_workers": w["effective_max_workers"],
	}


static func _report_out(rep: Dictionary) -> Dictionary:
	var ws_arr: Array = []
	for w in rep["workshops"]:
		ws_arr.append(_ws_out(w))
	return {
		"populations": _int_cls_out(rep["populations"]),
		"satisfactions": _bf_cls_out(rep["satisfactions"]),
		"workshops": ws_arr,
		"remainders": _rem_out(rep["remainders"]),
		"upgraded_elite_to_rich": rep["upgraded_elite_to_rich"],
		"upgraded_middle_to_elite": rep["upgraded_middle_to_elite"],
		"upgraded_poor_to_middle": rep["upgraded_poor_to_middle"],
		"local_hired_by_class": _int_cls_out(rep["local_hired_by_class"]),
		"migrated_poor_to_jobs": rep["migrated_poor_to_jobs"],
		"migrated_poor_unemployed": rep["migrated_poor_unemployed"],
		"demoted_elite_to_middle": rep["demoted_elite_to_middle"],
		"demoted_middle_to_poor": rep["demoted_middle_to_poor"],
		"demoted_rich_to_elite": rep["demoted_rich_to_elite"],
		"left_by_class": _int_cls_out(rep["left_by_class"]),
		"rich_labor_guard_triggered": bool(rep.get("rich_labor_guard_triggered", false)),
	}


static func _run_largest_remainder(cases: Array) -> Array:
	var out: Array = []
	for c in cases:
		var res: Dictionary = Population.allocate_largest_remainder(c["total"], c["weights"])
		var co: Dictionary = c.duplicate(true)
		co["result"] = res if res["ok"] else {"ok": false, "error": res["error"]}
		out.append(co)
	return out


static func _run_validation(vc: Dictionary) -> Dictionary:
	var sat_out: Array = []
	for c in vc["satisfaction_configs"]:
		var r: Dictionary = Population.make_satisfaction_config(c["spec"])
		var co: Dictionary = c.duplicate(true)
		co["result"] = {"ok": true} if r["ok"] else {"ok": false, "error": r["error"]}
		sat_out.append(co)
	var ws_out: Array = []
	for c in vc["workshops"]:
		var r2: Dictionary = Population.make_workshop_labor_state(c["spec"])
		var co2: Dictionary = c.duplicate(true)
		co2["result"] = {"ok": true} if r2["ok"] else {"ok": false, "error": r2["error"]}
		ws_out.append(co2)
	var fl_out: Array = []
	for c in vc["flow_configs"]:
		var r3: Dictionary = Population.make_population_flow_config(c["spec"])
		var co3: Dictionary = c.duplicate(true)
		co3["result"] = {"ok": true} if r3["ok"] else {"ok": false, "error": r3["error"]}
		fl_out.append(co3)
	return {"satisfaction_configs": sat_out, "workshops": ws_out, "flow_configs": fl_out}


static func _run_satisfaction_cases(sc: Dictionary) -> Dictionary:
	var cfg: Dictionary = Population.make_satisfaction_config(sc["config"])["config"]
	var nec: Dictionary = _nested_bf_in(sc["necessity_shortage_penalties"])
	var bon: Dictionary = _nested_bf_in(sc["consumer_good_bonuses"])

	var s1: Dictionary = sc["single_step"]
	var r1: Dictionary = Population.update_class_satisfactions(
		_int_cls_in(s1["populations"]), _bf_cls_in(s1["current_satisfactions"]),
		s1["records"], nec, bon, cfg)
	var s1_out: Dictionary = s1.duplicate(true)
	s1_out["expected"] = _bf_cls_out(r1["satisfactions"])

	var s45: Dictionary = sc["consec_45_days_stress"]
	var pops45: Dictionary = _int_cls_in(s45["populations"])
	var cur45: Dictionary = _bf_cls_in(s45["init_satisfactions"])
	var cp45_targets: Dictionary = {}
	for cp in s45["checkpoints"]:
		cp45_targets[cp["day"]] = true
	var cp45_out: Array = []
	for day in range(1, s45["days"] + 1):
		cur45 = Population.update_class_satisfactions(pops45, cur45, s45["records"], nec, bon, cfg)["satisfactions"]
		if cp45_targets.has(day):
			cp45_out.append({"day": day, "satisfactions": _bf_cls_out(cur45)})
	var s45_out: Dictionary = s45.duplicate(true)
	s45_out["checkpoints"] = cp45_out

	var s100: Dictionary = sc["oscillating_100_days_stress"]
	var pops100: Dictionary = _int_cls_in(s100["populations"])
	var cur100: Dictionary = _bf_cls_in(s100["init_satisfactions"])
	var cp100_targets: Dictionary = {}
	for cp in s100["checkpoints"]:
		cp100_targets[cp["day"]] = true
	var cp100_out: Array = []
	for day in range(1, s100["days"] + 1):
		var recs: Array = s100["odd_records"] if day % 2 == 1 else s100["even_records"]
		cur100 = Population.update_class_satisfactions(pops100, cur100, recs, nec, bon, cfg)["satisfactions"]
		if cp100_targets.has(day):
			cp100_out.append({"day": day, "satisfactions": _bf_cls_out(cur100)})
	var s100_out: Dictionary = s100.duplicate(true)
	s100_out["checkpoints"] = cp100_out

	var quorum_out: Array = []
	if sc.has("quorum_matrix"):
		for qc in sc["quorum_matrix"]:
			var qr: Dictionary = Population.update_class_satisfactions(
				_int_cls_in(qc["populations"]), _bf_cls_in(qc["current_satisfactions"]),
				qc["records"], nec, bon, cfg)
			var qco: Dictionary = qc.duplicate(true)
			qco["expected"] = _bf_cls_out(qr["satisfactions"])
			quorum_out.append(qco)

	var sat_ret: Dictionary = {
		"config": sc["config"].duplicate(true),
		"necessity_shortage_penalties": sc["necessity_shortage_penalties"].duplicate(true),
		"consumer_good_bonuses": sc["consumer_good_bonuses"].duplicate(true),
		"single_step": s1_out,
		"consec_45_days_stress": s45_out,
		"oscillating_100_days_stress": s100_out,
	}
	if sc.has("quorum_matrix"):
		sat_ret["quorum_matrix"] = quorum_out
	return sat_ret


static func _run_flow_scenarios(scenarios: Array, sat_sc: Dictionary) -> Array:
	var nec: Dictionary = _nested_bf_in(sat_sc["necessity_shortage_penalties"])
	var bon: Dictionary = _nested_bf_in(sat_sc["consumer_good_bonuses"])
	var out: Array = []
	for sc in scenarios:
		var name: String = sc["name"]
		var cfg: Dictionary = Population.make_population_flow_config(sc["config"])["config"]
		var so: Dictionary = sc.duplicate(true)
		if name == "five_step_full_interaction" or name == "remainder_carry_and_break_reset" or name == "rich_labor_guard_and_pyramid_40_30_20_10":
			var days_out: Array = []
			var rem: Variant = null
			for d in sc["days"]:
				var ws_arr: Array = []
				for ws_spec in d["workshops"]:
					ws_arr.append(Population.make_workshop_labor_state(ws_spec)["workshop"])
				var rep: Dictionary = Population.run_daily_population_flow(
					_int_cls_in(d["populations"]), _bf_cls_in(d["satisfactions"]),
					d["total_beds"], ws_arr, cfg, rem)["report"]
				rem = rep["remainders"]
				var do_row: Dictionary = d.duplicate(true)
				do_row["report"] = _report_out(rep)
				days_out.append(do_row)
			so["days"] = days_out
		elif name == "p1_monotonic_poor_floor_and_empty_reset":
			var cases_out: Array = []
			for c in sc["cases"]:
				var ws_arr2: Array = []
				for ws_spec in c["workshops"]:
					ws_arr2.append(Population.make_workshop_labor_state(ws_spec)["workshop"])
				var rep2: Dictionary = Population.run_daily_population_flow(
					_int_cls_in(c["populations"]), _bf_cls_in(c["satisfactions"]),
					c["total_beds"], ws_arr2, cfg, _rem_in(c["init_remainders"]))["report"]
				var co: Dictionary = c.duplicate(true)
				co["report"] = _report_out(rep2)
				cases_out.append(co)
			so["cases"] = cases_out
		elif name == "loop_60_days_big_frac_stress":
			var sat_cfg: Dictionary = Population.make_satisfaction_config(sc["sat_config"])["config"]
			var cur_p: Dictionary = _int_cls_in(sc["init_populations"])
			var cur_s: Dictionary = _bf_cls_in(sc["init_satisfactions"])
			var cur_ws: Array = []
			for ws_spec in sc["init_workshops"]:
				cur_ws.append(Population.make_workshop_labor_state(ws_spec)["workshop"])
			var cur_r: Dictionary = Population.zero_remainders()
			var cp_targets: Dictionary = {}
			for cp in sc["checkpoints"]:
				cp_targets[cp["day"]] = true
			var cps_out: Array = []
			for day in range(1, sc["days"] + 1):
				var recs: Array = sc["odd_records"] if day % 2 == 1 else sc["even_records"]
				cur_s = Population.update_class_satisfactions(cur_p, cur_s, recs, nec, bon, sat_cfg)["satisfactions"]
				var rep3: Dictionary = Population.run_daily_population_flow(
					cur_p, cur_s, sc["total_beds"], cur_ws, cfg, cur_r)["report"]
				cur_p = rep3["populations"]
				cur_s = rep3["satisfactions"]
				cur_ws = rep3["workshops"]
				cur_r = rep3["remainders"]
				if cp_targets.has(day):
					cps_out.append({"day": day, "report": _report_out(rep3)})
			so["checkpoints"] = cps_out
		elif name == "loop_100_days_big_frac_stress":
			var sat_cfg100: Dictionary = Population.make_satisfaction_config(sc["sat_config"])["config"]
			var cur_p100: Dictionary = _int_cls_in(sc["init_populations"])
			var cur_s100: Dictionary = _bf_cls_in(sc["init_satisfactions"])
			var cur_ws100: Array = []
			for ws_spec in sc["init_workshops"]:
				cur_ws100.append(Population.make_workshop_labor_state(ws_spec)["workshop"])
			var cur_r100: Dictionary = Population.zero_remainders()
			var cp_targets100: Dictionary = {}
			for cp in sc["checkpoints"]:
				cp_targets100[cp["day"]] = true
			var cps_out100: Array = []
			for day in range(1, sc["days"] + 1):
				var recs100: Array = sc["odd_records"] if day % 5 == 1 else sc["even_records"]
				cur_s100 = Population.update_class_satisfactions(cur_p100, cur_s100, recs100, nec, bon, sat_cfg100)["satisfactions"]
				var rep100: Dictionary = Population.run_daily_population_flow(
					cur_p100, cur_s100, sc["total_beds"], cur_ws100, cfg, cur_r100)["report"]
				cur_p100 = rep100["populations"]
				cur_s100 = rep100["satisfactions"]
				cur_ws100 = rep100["workshops"]
				cur_r100 = rep100["remainders"]
				if cp_targets100.has(day):
					cps_out100.append({"day": day, "report": _report_out(rep100)})
			so["checkpoints"] = cps_out100
		out.append(so)
	return out


static func run(g: Dictionary, _fails: Array) -> Dictionary:
	var t0: int = Time.get_ticks_usec()
	var res: Dictionary = {
		"schema_version": g["schema_version"],
		"source_tag": g["source_tag"],
		"largest_remainder_cases": _run_largest_remainder(g["largest_remainder_cases"]),
		"validation_cases": _run_validation(g["validation_cases"]),
		"satisfaction_cases": _run_satisfaction_cases(g["satisfaction_cases"]),
		"flow_scenarios": _run_flow_scenarios(g["flow_scenarios"], g["satisfaction_cases"]),
	}
	var elapsed_us: int = Time.get_ticks_usec() - t0
	print("[M3B] population BigFrac 總耗時: %d.%03d ms" % [elapsed_us / 1000, elapsed_us % 1000])
	return res
