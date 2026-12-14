extends RefCounted
## M3A lighterage 黃金檔重算（1:1 驗證 HarborLighterage）。

const Int128Math = preload("res://core/num/int128_math.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Lighterage = preload("res://core/shipping/harbor_lighterage.gd")


static func _err() -> String:
	return Int128Math.take_error()


static func _acct_ref(led: Ledger, idx: int) -> Array:
	return [Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(idx)], led.account_entity_of(idx)]


static func _run_config_cases(cases: Array) -> Array:
	var out: Array = []
	for c in cases:
		var e: String = Lighterage.validate_config(c["config"])
		var co: Dictionary = c.duplicate(true)
		co["result"] = {"error": e} if e != "" else {"ok": true}
		out.append(co)
	return out


static func _run_port_spec_cases(cases: Array) -> Array:
	var out: Array = []
	for c in cases:
		var e: String = Lighterage.validate_port_spec(c["spec"])
		var co: Dictionary = c.duplicate(true)
		co["result"] = {"error": e} if e != "" else {"ok": true}
		out.append(co)
	return out


static func _run_fee_cases(cases: Array) -> Array:
	var out: Array = []
	for c in cases:
		Int128Math.clear_error()
		var fee: int = Lighterage.compute_lighterage_fee(c["cap"], c["config"], c["money_scale"])
		var co: Dictionary = c.duplicate(true)
		co["fee_raw"] = fee
		out.append(co)
	return out


static func _run_split_cases(cases: Array) -> Array:
	var out: Array = []
	for c in cases:
		Int128Math.clear_error()
		var splits: Array = Lighterage.compute_lighterage_revenue_splits(c["fee_raw"], c["spec"])
		var co: Dictionary = c.duplicate(true)
		co["splits"] = splits
		out.append(co)
	return out


static func _run_scenario(sc: Dictionary, fails: Array) -> Dictionary:
	var so: Dictionary = sc.duplicate(true)
	var led: Ledger = Ledger.new(sc["money_scale"], false)
	for row in sc["accounts"]:
		led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(row[0]), row[1], row[2])
	Int128Math.clear_error()
	var mgr: Lighterage = Lighterage.new(sc["config"], sc["ports"], sc["money_scale"])
	if not mgr.is_valid or _err() != "":
		fails.append("情境 %s 建立 HarborLighterageManager 失敗" % sc["name"])
		return so

	var ops_out: Array = []
	for op in sc["ops"]:
		var oo: Dictionary = op.duplicate(true)
		Int128Math.clear_error()
		var kind: String = op["op"]
		match kind:
			"estimate":
				oo["result"] = mgr.estimate_arrival_penalty(op["has_deep"], op["cap"], op["port_id"])
			"apply":
				var fl_copy: Dictionary = op["fleet"].duplicate(true)
				var res: Dictionary = mgr.apply_arrival_lighterage(
					fl_copy, op["port_id"], led, op["round"], op["tick"], op["min_stay"])
				if fl_copy != op["fleet"]:
					fails.append("apply_arrival_lighterage 不可就地修改輸入 fleet 字典：%s" % op["fleet"]["fleet_id"])
				oo["result"] = res
				oo["telemetry"] = Lighterage.telemetry_export(mgr.telemetry)
				oo["reconciliation_diff_raw"] = Lighterage.reconciliation_diff_raw(mgr.telemetry, led)
			"upgrade":
				var up: Variant = mgr.upgrade_harbor_to_deep(op["port_id"])
				var e: String = _err()
				oo["result"] = {"error": e} if e != "" else {"upgraded": up}
			"depth":
				var d: String = mgr.harbor_depth_of(op["port_id"])
				var e2: String = _err()
				if e2 != "":
					oo["result"] = {"error": e2}
				else:
					var sh: Variant = mgr.is_shallow_port(op["port_id"])
					oo["result"] = {"depth": d, "is_shallow": sh}
			"shallow_ids":
				oo["result"] = {"ids": mgr.shallow_port_ids()}
			"snapshot":
				led.assert_conservation()
				var accts: Array = []
				for idx in led.sorted_indices():
					accts.append([Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(idx)], led.account_entity_of(idx), led.balance_of(idx)])
				var entries: Array = []
				for i in range(led.local_entry_count()):
					var er: Array = led.entry_at(i)
					entries.append([
						er[0], er[1], Ledger.CATEGORY_VALUES[er[2]],
						_acct_ref(led, er[3]), _acct_ref(led, er[4]),
						er[5], Ledger.NATURE_VALUES[er[6]], er[7],
					])
				oo["result"] = {
					"accounts": accts,
					"total_entry_count": led.total_entry_count(),
					"entries": entries,
					"reconciliation_diff_raw": Lighterage.reconciliation_diff_raw(mgr.telemetry, led),
				}
		ops_out.append(oo)
	so["ops"] = ops_out
	return so


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var out: Dictionary = g.duplicate(true)
	out["config_cases"] = _run_config_cases(g["config_cases"])
	out["port_spec_cases"] = _run_port_spec_cases(g["port_spec_cases"])
	out["fee_cases"] = _run_fee_cases(g["fee_cases"])
	out["split_cases"] = _run_split_cases(g["split_cases"])
	var scenarios: Array = []
	for sc in g["scenarios"]:
		scenarios.append(_run_scenario(sc, fails))
	out["scenarios"] = scenarios
	return out
