extends RefCounted
## M3A settlement 黃金檔重算（1:1 驗證每日結算 Settlement）。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Settlement = preload("res://core/economy/settlement.gd")


static func _err() -> String:
	return Int128Math.take_error()


static func _bf(pair: Array) -> Array:
	return [BigInt.from_text(String(pair[0])), BigInt.from_text(String(pair[1]))]


static func _acct_find(led: Ledger, pair: Array) -> int:
	var t: int = Ledger.ACCOUNT_TYPE_VALUES.find(pair[0])
	if t < 0:
		return -1
	return led.find_account(t, pair[1])


static func _cls_idx(name: String) -> int:
	return Settlement.CLASS_VALUES.find(name)


static func _wt_idx(name: String) -> int:
	return Warehouse.OWNER_TYPE_VALUES.find(name)


static func _run_demands_cases(cases: Array) -> Array:
	var out: Array = []
	for c in cases:
		Int128Math.clear_error()
		var pops: Dictionary = {}
		for k in c["populations"]:
			pops[_cls_idx(k)] = c["populations"][k]
		var pc: Dictionary = {}
		for ck in c["per_capita"]:
			var gm: Dictionary = {}
			for gk in c["per_capita"][ck]:
				gm[gk] = _bf(c["per_capita"][ck][gk])
			pc[_cls_idx(ck)] = gm
		var dem: Dictionary = Settlement.compute_resident_class_demands(pops, pc, c["qty_scale"])
		var e: String = _err()
		var co: Dictionary = c.duplicate(true)
		if e != "":
			co["result"] = {"error": e}
		else:
			var agg: Dictionary = Settlement.aggregate_resident_entitled_demands(dem)
			var dem_str: Dictionary = {}
			for cls_i in dem:
				dem_str[Settlement.CLASS_VALUES[cls_i]] = dem[cls_i]
			co["result"] = {"ok": true, "demands": dem_str, "aggregate": agg}
		out.append(co)
	return out


static func _run_spec_error_cases(cases: Dictionary) -> Dictionary:
	var led: Ledger = Ledger.new(100, false)
	for row in [["city", "c1"], ["city_lord", "l1"], ["trader", "tr1"], ["player", "p1"], ["gov", "g1"]]:
		led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(row[0]), row[1], 0)
	var dummy_wh: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, "c1", "c1", 1000, 100)

	var ws_out: Array = []
	for c in cases["workshops"]:
		Int128Math.clear_error()
		var s: Dictionary = c["spec"]
		var d: Dictionary = {
			"workshop_id": s["workshop_id"],
			"owner_account": _acct_find(led, s["owner_account"]),
			"warehouse": dummy_wh,
			"worker_class": _cls_idx(s["worker_class"]),
			"locked_workers": s["locked_workers"],
			"max_workers": s["max_workers"],
			"is_mothballed": s["is_mothballed"],
			"output_good_id": s["output_good_id"],
			"full_output_qty": s["full_output_qty"],
			"full_input_demands": s["full_input_demands"],
			"recipe_id": "" if s["recipe_id"] == null else s["recipe_id"],
			"tier": s["tier"],
		}
		var sp: Dictionary = Settlement.make_workshop_spec(led, d)
		var e: String = _err()
		var co: Dictionary = c.duplicate(true)
		if e != "" or sp.is_empty():
			co["result"] = {"error": e}
		else:
			co["result"] = {"ok": true, "recipe_id": sp["recipe_id"]}
		ws_out.append(co)

	var h_out: Array = []
	for c2 in cases["housing"]:
		Int128Math.clear_error()
		var s2: Dictionary = c2["spec"]
		var rbc: Array = []
		for pair in s2["residents_by_class"]:
			rbc.append([_cls_idx(pair[0]), pair[1]])
		var hs: Dictionary = Settlement.make_housing_spec(led, {
			"owner_account": _acct_find(led, s2["owner_account"]),
			"residents_by_class": rbc,
		})
		var e2: String = _err()
		var co2: Dictionary = c2.duplicate(true)
		co2["result"] = {"error": e2} if (e2 != "" or hs.is_empty()) else {"ok": true}
		h_out.append(co2)
	return {"workshops": ws_out, "housing": h_out}


static func _acct_ref(led: Ledger, idx: int) -> Array:
	return [Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(idx)], led.account_entity_of(idx)]


static func _snapshot(led: Ledger, whs: Dictionary, sorted_wh_keys: Array) -> Dictionary:
	var accts: Array = []
	for idx in led.sorted_indices():
		accts.append([Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(idx)], led.account_entity_of(idx), led.balance_of(idx)])
	var entries: Array = []
	for i in range(led.local_entry_count()):
		var e: Array = led.entry_at(i)
		entries.append([
			e[0], e[1], Ledger.CATEGORY_VALUES[e[2]],
			_acct_ref(led, e[3]), _acct_ref(led, e[4]),
			e[5], Ledger.NATURE_VALUES[e[6]], e[7],
		])
	var wh_rows: Array = []
	for wk in sorted_wh_keys:
		var wh: Warehouse = whs[wk]
		var slots: Dictionary = {}
		for g in wh.list_goods():
			slots[g] = Array(wh.export_slot_raw_state(g))
		wh_rows.append({"warehouse_id": [Warehouse.OWNER_TYPE_VALUES[wh.owner_type], wh.city_id, wh.owner_id], "slots": slots})
	return {
		"accounts": accts,
		"entry_count": led.total_entry_count(),
		"entries": entries,
		"warehouses": wh_rows,
	}


static func _wh_find(whs: Dictionary, row: Array) -> Warehouse:
	var k: String = Settlement.WarehouseRegistry.key_of(_wt_idx(row[0]), row[1], row[2])
	return whs.get(k, null)


static func _make_cb(spec: Dictionary) -> Callable:
	return func(ws_map: Dictionary) -> Dictionary:
		var out_pull: Dictionary = {}
		for entry in spec.get("pulls", []):
			var w_row: Array = entry["wh"]
			var wk: String = Settlement.WarehouseRegistry.key_of(_wt_idx(w_row[0]), w_row[1], w_row[2])
			var target_wh: Warehouse = ws_map[wk]
			var w_raw: int = entry["withdraw_raw"]
			if w_raw > 0:
				target_wh.withdraw_with_accounting(entry["good"], w_raw)
			if entry.get("include_report", true):
				var rw: Array = entry.get("report_wh", w_row)
				var rwk: String = Settlement.WarehouseRegistry.key_of(_wt_idx(rw[0]), rw[1], rw[2])
				if not out_pull.has(rwk):
					out_pull[rwk] = {}
				out_pull[rwk][entry["good"]] = entry["report_raw"]
		return out_pull


static func _run_scenario(sc: Dictionary, fails: Array) -> Dictionary:
	var so: Dictionary = sc.duplicate(true)
	var qty_scale: int = sc["qty_scale"]
	var money_scale: int = sc["money_scale"]
	var led: Ledger = Ledger.new(money_scale, false)
	for row in sc["accounts"]:
		led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(row[0]), row[1], row[2])

	var whs: Dictionary = {}
	var wh_list: Array = []
	for w in sc["warehouses"]:
		var wh: Warehouse = Warehouse.new(_wt_idx(w[0]), w[1], w[2], qty_scale, money_scale)
		whs[Settlement.wh_key(wh)] = wh
		wh_list.append(wh)
	wh_list = Settlement._stable_sorted(wh_list, Settlement._wh_less)
	var sorted_wh_keys: Array = []
	for wh2 in wh_list:
		sorted_wh_keys.append(Settlement.wh_key(wh2))

	for dep in sc["deposits"]:
		var w_dep: Warehouse = _wh_find(whs, dep["wh"])
		w_dep.deposit_with_total_cost(dep["good"], dep["qty_raw"], dep["cost_raw"], dep["acct_raw"])

	var def_c_acct: int = _acct_find(led, sc["city_account"])
	var def_c_wh: Warehouse = _wh_find(whs, sc["city_warehouse"])
	var rounds_out: Array = []
	for r_item in sc["rounds"]:
		var r_in: Dictionary = r_item["input"]
		var ro: Dictionary = r_item.duplicate(true)
		Int128Math.clear_error()

		var prices: Dictionary = {}
		for gid in r_in["prices"]:
			prices[gid] = _bf(r_in["prices"][gid])
		var pops: Dictionary = {}
		for ck in r_in["populations"]:
			pops[_cls_idx(ck)] = r_in["populations"][ck]
		var per_cap: Dictionary = {}
		for ck2 in r_in["per_capita"]:
			var gm: Dictionary = {}
			for gk in r_in["per_capita"][ck2]:
				gm[gk] = _bf(r_in["per_capita"][ck2][gk])
			per_cap[_cls_idx(ck2)] = gm
		var wages: Dictionary = {}
		for ck3 in r_in["wages"]:
			wages[_cls_idx(ck3)] = _bf(r_in["wages"][ck3])
		var rents: Dictionary = {}
		for ck4 in r_in["rents"]:
			rents[_cls_idx(ck4)] = _bf(r_in["rents"][ck4])

		var pre_dem: Variant = null
		if r_in.get("precomputed_class_demands", null) != null:
			var pd: Dictionary = {}
			for ck5 in r_in["precomputed_class_demands"]:
				pd[_cls_idx(ck5)] = r_in["precomputed_class_demands"][ck5]
			pre_dem = pd

		var workshops: Array = []
		for w_raw in r_in["workshops"]:
			var w_wh: Warehouse = _wh_find(whs, w_raw["warehouse_id"])
			if w_wh == null:
				w_wh = Warehouse.new(_wt_idx(w_raw["warehouse_id"][0]), w_raw["warehouse_id"][1], w_raw["warehouse_id"][2], qty_scale, money_scale)
			var ws_d: Dictionary = {
				"workshop_id": w_raw["workshop_id"],
				"owner_account": _acct_find(led, w_raw["owner_account"]),
				"warehouse": w_wh,
				"worker_class": _cls_idx(w_raw["worker_class"]),
				"locked_workers": w_raw["locked_workers"],
				"max_workers": w_raw["max_workers"],
				"is_mothballed": w_raw["is_mothballed"],
				"output_good_id": w_raw["output_good_id"],
				"full_output_qty": w_raw["full_output_qty"],
				"full_input_demands": w_raw["full_input_demands"],
				"recipe_id": w_raw["recipe_id"],
				"tier": w_raw["tier"],
			}
			var made_ws: Dictionary = Settlement.make_workshop_spec(led, ws_d)
			if made_ws.is_empty():
				fails.append("情境 %s 回合 %d 工坊規格失敗：%s" % [sc["name"], r_in["round_index"], _err()])
				return so
			workshops.append(made_ws)

		var housing: Array = []
		for h_raw in r_in["housing"]:
			var rbc: Array = []
			for pr in h_raw["residents_by_class"]:
				rbc.append([_cls_idx(pr[0]), pr[1]])
			var zrbc: Array = []
			for zr in h_raw.get("zone_residents_by_class", []):
				var z_pairs: Array = []
				for zp in zr[1]:
					z_pairs.append([_cls_idx(zp[0]), zp[1]])
				zrbc.append([zr[0], z_pairs, zr[2], zr[3]])
			var made_h: Dictionary = Settlement.make_housing_spec(led, {
				"owner_account": _acct_find(led, h_raw["owner_account"]),
				"residents_by_class": rbc,
				"zone_residents_by_class": zrbc,
			})
			if made_h.is_empty():
				fails.append("情境 %s 回合 %d 住宅規格失敗：%s" % [sc["name"], r_in["round_index"], _err()])
				return so
			housing.append(made_h)

		var lrs: Array = []
		for lr in r_in.get("land_rent_charges", []):
			lrs.append({
				"owner_account": _acct_find(led, lr["owner_account"]),
				"recipient_account": _acct_find(led, lr["recipient_account"]),
				"housing_charges_by_zone": lr["housing_charges_by_zone"],
				"workshop_charges_by_tier": lr["workshop_charges_by_tier"],
			})

		var call_c_acct: int = def_c_acct if not r_in.has("override_city_account") else _acct_find(led, r_in["override_city_account"])
		var call_c_wh: Warehouse = def_c_wh
		if r_in.has("override_city_wh_new"):
			var ow_arr: Array = r_in["override_city_wh_new"]
			call_c_wh = Warehouse.new(_wt_idx(ow_arr[0]), ow_arr[1], ow_arr[2], qty_scale, money_scale)

		var params: Dictionary = {
			"round_index": r_in["round_index"],
			"city_account": call_c_acct,
			"city_warehouse": call_c_wh,
			"warehouses": whs,
			"ledger": led,
			"locked_market_prices": prices,
			"locked_populations": pops,
			"per_capita_consumption": per_cap,
			"workshops": workshops,
			"housing_occupancies": housing,
			"wages_by_class": wages,
			"rents_by_class": rents,
			"precomputed_class_demands": pre_dem,
			"land_rent_charges": lrs,
		}
		if r_in.get("construction_pull", null) != null:
			params["construction_pull_callback"] = _make_cb(r_in["construction_pull"])

		var rep: Dictionary = Settlement.run_daily_settlement(params)
		var err: String = _err()
		if err != "" or rep.is_empty():
			ro["result"] = {"error": err}
		else:
			ro["result"] = {"ok": true, "report": rep}
		ro["snapshot"] = _snapshot(led, whs, sorted_wh_keys)
		rounds_out.append(ro)
	so["rounds"] = rounds_out
	return so


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var out: Dictionary = g.duplicate(true)
	out["demands_cases"] = _run_demands_cases(g["demands_cases"])
	out["spec_error_cases"] = _run_spec_error_cases(g["spec_error_cases"])
	var scenarios: Array = []
	for sc in g["scenarios"]:
		scenarios.append(_run_scenario(sc, fails))
	out["scenarios"] = scenarios
	return out
