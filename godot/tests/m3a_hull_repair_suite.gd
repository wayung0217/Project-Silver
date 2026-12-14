extends RefCounted
## M3A hull_repair 黃金檔重算（1:1 驗證 hull_repair.gd ＋ hull_repair_manager.gd）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const HullRepair = preload("res://core/shipping/hull_repair.gd")
const HullRepairManager = preload("res://core/shipping/hull_repair_manager.gd")


static func _err() -> String:
	return Int128Math.take_error()


static func _acct_find(led: Ledger, pair: Array) -> int:
	var t: int = Ledger.ACCOUNT_TYPE_VALUES.find(pair[0])
	if t < 0:
		return -1
	return led.find_account(t, pair[1])


static func _shipyard_in(sy_json: Dictionary, led: Ledger) -> Dictionary:
	var out: Dictionary = sy_json.duplicate()
	out["owner_account"] = _acct_find(led, sy_json["owner_account"])
	out["city_account"] = _acct_find(led, sy_json["city_account"])
	out["gov_account"] = _acct_find(led, sy_json["gov_account"])
	return out


static func _fleet_in(fl_json: Dictionary, led: Ledger) -> Dictionary:
	var out: Dictionary = fl_json.duplicate(true)
	out["owner_account"] = _acct_find(led, fl_json["owner_account"])
	return out


static func _run_config_cases(cases: Array) -> Array:
	var out: Array = []
	for c in cases:
		var res: Dictionary = HullRepair.make_config(c["spec"])
		var co: Dictionary = c.duplicate(true)
		co["result"] = {"ok": true} if res["ok"] else {"error": res["error"]}
		out.append(co)
	return out


static func _run_shipyard_cases(sc: Dictionary, money_scale: int) -> Dictionary:
	var led: Ledger = Ledger.new(money_scale, false)
	for row in sc["accounts"]:
		led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(row[0]), row[1], 0)
	var cases_out: Array = []
	for c in sc["cases"]:
		var res: Dictionary = HullRepair.make_shipyard(_shipyard_in(c["spec"], led), led)
		var co: Dictionary = c.duplicate(true)
		co["result"] = {"ok": true} if res["ok"] else {"error": res["error"]}
		cases_out.append(co)
	return {"accounts": sc["accounts"], "cases": cases_out}


static func _run_pure_cases(pure: Dictionary, money_scale: int, ticks_per_day: int, fails: Array) -> Dictionary:
	var out: Dictionary = pure.duplicate(true)
	var cfg_on: Dictionary = HullRepair.make_config({})["config"]
	var cfg_off: Dictionary = HullRepair.make_config({"enabled": false})["config"]

	# zone_speed
	var zs_out: Array = []
	for r in pure["zone_speed"]:
		var cfg: Dictionary = cfg_on if r["enabled"] else cfg_off
		var ratio: PackedInt64Array = HullRepair.to_frac(r["ratio"])
		var ro: Dictionary = r.duplicate(true)
		ro["zone"] = HullRepair.classify_hull_zone(ratio, cfg)
		ro["speed_mult"] = HullRepair.frac_to_pair(HullRepair.compute_hull_speed_multiplier(ratio, cfg))
		zs_out.append(ro)
	out["zone_speed"] = zs_out

	# wear_cases
	var wc_out: Array = []
	for w in pure["wear_cases"]:
		Int128Math.clear_error()
		var wf: PackedInt64Array = HullRepair.compute_voyage_hull_wear_ratio(
			w["route"], w["ticks"], w["ticks_per_day"], w["ship_type"])
		var e: String = _err()
		var wo: Dictionary = w.duplicate(true)
		if e != "" or not IntFrac.is_valid(wf):
			wo["result"] = {"error": e}
		else:
			wo["result"] = {"ok": true, "wear": HullRepair.frac_to_pair(wf)}
		wc_out.append(wo)
	out["wear_cases"] = wc_out

	# repair_hours_cases
	var rh_out: Array = []
	for h in pure["repair_hours_cases"]:
		Int128Math.clear_error()
		var hf: PackedInt64Array = HullRepair.compute_repair_hours(
			HullRepair.to_frac(h["a"]), HullRepair.to_frac(h["b"]), cfg_on, HullRepair.to_frac(h["speed_mult"]))
		var tks: int = HullRepair.compute_repair_ticks(hf, ticks_per_day, cfg_on["hours_per_day"])
		var ho: Dictionary = h.duplicate(true)
		ho["hours"] = HullRepair.frac_to_pair(hf)
		ho["ticks"] = tks
		rh_out.append(ho)
	out["repair_hours_cases"] = rh_out

	# 防拆單區間可加性直接驗證（hours(a,c) == hours(a,b) + hours(b,c) 且 ticks(a,c) <= ticks(a,b) + ticks(b,c)）。
	for tr in pure["anti_split_triples"]:
		var a: PackedInt64Array = HullRepair.to_frac(tr[0])
		var b: PackedInt64Array = HullRepair.to_frac(tr[1])
		var c: PackedInt64Array = HullRepair.to_frac(tr[2])
		var sm: PackedInt64Array = HullRepair.to_frac(tr[3])
		var h_ac: PackedInt64Array = HullRepair.compute_repair_hours(a, c, cfg_on, sm)
		var h_ab: PackedInt64Array = HullRepair.compute_repair_hours(a, b, cfg_on, sm)
		var h_bc: PackedInt64Array = HullRepair.compute_repair_hours(b, c, cfg_on, sm)
		if not IntFrac.eq(h_ac, HullRepair.fadd(h_ab, h_bc)):
			fails.append("修船工期不滿足區間可加性：%s" % str(tr))
		var t_ac: int = HullRepair.compute_repair_ticks(h_ac, ticks_per_day, cfg_on["hours_per_day"])
		var t_ab: int = HullRepair.compute_repair_ticks(h_ab, ticks_per_day, cfg_on["hours_per_day"])
		var t_bc: int = HullRepair.compute_repair_ticks(h_bc, ticks_per_day, cfg_on["hours_per_day"])
		if t_ac > t_ab + t_bc:
			fails.append("拆單修船 tick 總數不應小於一次修完：%s" % str(tr))

	# repair_err_cases
	var dummy_st: Dictionary = pure["wear_cases"][0]["ship_type"]
	var re_out: Array = []
	for rec in pure["repair_err_cases"]:
		Int128Math.clear_error()
		match rec["op"]:
			"bad_speed":
				HullRepair.compute_repair_hours(HullRepair.fmake(1, 5), HullRepair.fmake(3, 5), cfg_on, HullRepair.fmake(0, 1))
			"bad_ticks_per_day":
				HullRepair.compute_repair_ticks(HullRepair.fmake(1, 1), 0, cfg_on["hours_per_day"])
			"bad_hours_per_day":
				HullRepair.compute_repair_ticks(HullRepair.fmake(1, 1), ticks_per_day, 0)
			"bad_price_mult":
				HullRepair.compute_ship_repair_cost(HullRepair.fmake(1, 5), HullRepair.fmake(3, 5), dummy_st, cfg_on, HullRepair.fmake(0, 1), money_scale)
		var e2: String = _err()
		var ro2: Dictionary = rec.duplicate(true)
		ro2["result"] = {"error": e2} if e2 != "" else {"ok": true}
		re_out.append(ro2)
	out["repair_err_cases"] = re_out

	# cost_cases
	var cc_out: Array = []
	for cc in pure["cost_cases"]:
		Int128Math.clear_error()
		var c_raw: int = HullRepair.compute_ship_repair_cost(
			HullRepair.to_frac(cc["a"]), HullRepair.to_frac(cc["b"]), cc["ship_type"],
			cfg_on, HullRepair.to_frac(cc["price_mult"]), cc["money_scale"])
		var co: Dictionary = cc.duplicate(true)
		co["cost_raw"] = c_raw
		cc_out.append(co)
	out["cost_cases"] = cc_out

	# split_cases
	var led_sp: Ledger = Ledger.new(money_scale, false)
	for row in [["dockyard", "dy_a"], ["city", "c_a"], ["gov", "g_a"]]:
		led_sp.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(row[0]), row[1], 0)
	var sp_out: Array = []
	for sp in pure["split_cases"]:
		Int128Math.clear_error()
		var sy: Dictionary = HullRepair.make_shipyard(_shipyard_in(sp["shipyard"], led_sp), led_sp)["shipyard"]
		var trs: Variant = HullRepair.compute_revenue_split_transfers(sp["total_raw"], sy)
		var rows: Array = []
		if trs != null:
			for pair in trs:
				var idx: int = pair[0]
				rows.append([Ledger.ACCOUNT_TYPE_VALUES[led_sp.account_type_of(idx)], led_sp.account_entity_of(idx), pair[1]])
		var spo: Dictionary = sp.duplicate(true)
		spo["transfers"] = rows
		sp_out.append(spo)
	out["split_cases"] = sp_out

	# afford_cases
	var led_af: Ledger = Ledger.new(money_scale, false)
	for row2 in [["dockyard", "dy_a"], ["city", "c_a"], ["gov", "g_a"], ["player", "p1"]]:
		led_af.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(row2[0]), row2[1], 0)
	var af_out: Array = []
	for af in pure["afford_cases"]:
		Int128Math.clear_error()
		var fl: Dictionary = _fleet_in(af["fleet"], led_af)
		var sy_af: Dictionary = HullRepair.make_shipyard(_shipyard_in(af["shipyard"], led_af), led_af)["shipyard"]
		var best: Variant = HullRepair.compute_max_affordable_target_ratio(
			fl, af["cash_raw"], sy_af, cfg_on,
			HullRepair.to_frac(af["min_ratio"]), HullRepair.to_frac(af["max_ratio"]), money_scale)
		var afo: Dictionary = af.duplicate(true)
		afo["best"] = null if best == null else HullRepair.frac_to_pair(best)
		af_out.append(afo)
	out["afford_cases"] = af_out
	return out


static func _run_scenario(sc: Dictionary, fails: Array) -> Dictionary:
	var so: Dictionary = sc.duplicate(true)
	var led: Ledger = Ledger.new(sc["money_scale"], sc["allow_negative_buy"])
	for row in sc["accounts"]:
		led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(row[0]), row[1], row[2])
	var cfg_res: Dictionary = HullRepair.make_config(sc["config"])
	if not cfg_res["ok"]:
		fails.append("情境 %s make_config 失敗：%s" % [sc["name"], cfg_res["error"]])
		return so
	var shipyards: Dictionary = {}
	for pid in sc["shipyards"]:
		var sy_res: Dictionary = HullRepair.make_shipyard(_shipyard_in(sc["shipyards"][pid], led), led)
		if not sy_res["ok"]:
			fails.append("情境 %s make_shipyard %s 失敗：%s" % [sc["name"], pid, sy_res["error"]])
			return so
		shipyards[pid] = sy_res["shipyard"]
	var mgr_res: Dictionary = HullRepairManager.create(cfg_res["config"], shipyards, sc["ticks_per_day"], sc["money_scale"])
	if not mgr_res["ok"]:
		fails.append("情境 %s create manager 失敗：%s" % [sc["name"], mgr_res["error"]])
		return so
	var mgr: HullRepairManager = mgr_res["manager"]

	var ops_out: Array = []
	for op in sc["ops"]:
		var oo: Dictionary = op.duplicate(true)
		Int128Math.clear_error()
		var kind: String = op["op"]
		match kind:
			"checks":
				var fl_c: Dictionary = _fleet_in(op["fleet"], led)
				var zones: Array = []
				for sh in fl_c["ships"]:
					zones.append(mgr.ship_zone(sh))
				var needs: Dictionary = mgr.needs_auto_repair_evaluation(
					fl_c, op["port_id"], op["balance_raw"], op["allow_negative_buy"], op["has_cargo"])
				oo["result"] = {
					"ship_zones": zones,
					"effective_speed": HullRepair.frac_to_pair(mgr.fleet_effective_speed(fl_c)),
					"requires_mandatory": mgr.fleet_requires_mandatory_repair(fl_c),
					"needs_auto_eval": needs["value"],
				}
			"arrival_wear":
				var fl_w: Dictionary = _fleet_in(op["fleet"], led)
				var fl_w_snap: Dictionary = fl_w.duplicate(true)
				var res_w: Dictionary = mgr.apply_arrival_wear(fl_w, op["voyage"], op["tick"])
				if fl_w != fl_w_snap:
					fails.append("apply_arrival_wear 不可就地修改輸入 fleet：%s" % fl_w["fleet_id"])
				oo["result"] = res_w if res_w["ok"] else {"error": res_w["error"]}
				oo["telemetry"] = mgr.telemetry_snapshot(led)
			"execute_repair":
				var fl_e: Dictionary = _fleet_in(op["fleet"], led)
				var fl_e_snap: Dictionary = fl_e.duplicate(true)
				var nat: int = Ledger.NATURE_VALUES.find(op["nature"])
				var res_e: Dictionary = mgr.execute_repair(
					fl_e, op["port_id"], led, op["round"], op["tick"], op["min_stay"],
					op["target"], op["trigger"], nat)
				if fl_e != fl_e_snap:
					fails.append("execute_repair 不可就地修改輸入 fleet：%s" % fl_e["fleet_id"])
				if res_e["ok"]:
					oo["result"] = {
						"ok": true,
						"receipt": res_e["receipt"],
						"fleet_update": res_e["fleet_update"],
						"accounting_events": res_e["accounting_events"],
					}
				else:
					oo["result"] = {"error": res_e["error"]}
				oo["telemetry"] = mgr.telemetry_snapshot(led)
			"auto_repair":
				var fl_a: Dictionary = _fleet_in(op["fleet"], led)
				var fl_a_snap: Dictionary = fl_a.duplicate(true)
				var res_a: Dictionary = mgr.try_auto_repair_fleet(
					fl_a, op["port_id"], led, op["round"], op["tick"], op["min_stay"],
					op["allow_negative_buy"], op["opts"])
				if fl_a != fl_a_snap:
					fails.append("try_auto_repair_fleet 不可就地修改輸入 fleet：%s" % fl_a["fleet_id"])
				if res_a["ok"]:
					oo["result"] = {
						"ok": true,
						"receipt": res_a["receipt"],
						"fleet_update": res_a["fleet_update"],
						"accounting_events": res_a["accounting_events"],
					}
				else:
					oo["result"] = {"error": res_a["error"]}
				oo["telemetry"] = mgr.telemetry_snapshot(led)
			"record_departure":
				var fl_d: Dictionary = _fleet_in(op["fleet"], led)
				mgr.record_departure(fl_d, op["tick"])
				oo["telemetry"] = mgr.telemetry_snapshot(led)
			"credit":
				var to_idx: int = _acct_find(led, op["to"])
				var c_idx: int = _acct_find(led, ["city", "c_a"])
				led.transfer(op["round"], Ledger.make_spec(
					Ledger.MoneyFlowCategory.MARKET_TRADE, c_idx, to_idx,
					op["amount_raw"], Ledger.ExpenseNature.PASSIVE, "topup"))
			"snapshot":
				led.assert_conservation()
				var accts: Array = []
				for idx in led.sorted_indices():
					accts.append([Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(idx)], led.account_entity_of(idx), led.balance_of(idx)])
				oo["result"] = {
					"accounts": accts,
					"total_entry_count": led.total_entry_count(),
					"telemetry": mgr.telemetry_snapshot(led),
				}
		ops_out.append(oo)
	so["ops"] = ops_out
	return so


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var out: Dictionary = g.duplicate(true)
	var money_scale: int = g["money_scale"]
	var ticks_per_day: int = g["ticks_per_day"]
	out["config_cases"] = _run_config_cases(g["config_cases"])
	out["shipyard_cases"] = _run_shipyard_cases(g["shipyard_cases"], money_scale)
	out["pure_cases"] = _run_pure_cases(g["pure_cases"], money_scale, ticks_per_day, fails)
	var scenarios: Array = []
	for sc in g["scenarios"]:
		scenarios.append(_run_scenario(sc, fails))
	out["scenarios"] = scenarios
	return out
