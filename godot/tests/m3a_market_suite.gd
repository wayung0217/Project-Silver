extends RefCounted
## M3A market 黃金檔重算（1:1 驗證 CityMarket）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Market = preload("res://core/economy/market.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const StrictJson = preload("res://core/io/strict_json.gd")

const GOODS_FILE: String = "goods.json"
const RULES_FILE: String = "economy_rules.json"
const MISMATCH_MARK: String = "<<MISMATCH>>"


static func _err() -> String:
	return Int128Math.take_error()


static func _load_json(file_name: String) -> Dictionary:
	var r: Dictionary = StrictJson.parse(FileAccess.get_file_as_string(RepoPaths.data_path(file_name)))
	return r["value"]


static func _dec(text: Variant) -> PackedInt64Array:
	if text == null:
		return PackedInt64Array()
	return FixedPoint.parse_decimal(text)


static func _build_price_model(qty_scale: int, fails: Array) -> Pricing:
	var rules: Dictionary = _load_json(RULES_FILE)["pricing"]
	var goods: Array = _load_json(GOODS_FILE)["goods"]
	var profiles: Dictionary = {}
	for good in goods:
		Int128Math.clear_error()
		var p: Dictionary = Pricing.profile_from_base_ratios(
			_dec(good["base_price"]),
			_dec(rules["default_floor_ratio_of_base"]),
			_dec(rules["default_ceiling_ratio_of_base"]),
			_dec(good["elasticity"]),
			_dec(rules["band0_width_days"]),
			_dec(rules["band1_width_days"]),
			_dec(rules["band2_base_width_days"]),
			_dec(rules["specialty_band2_multiplier"]),
			_dec(rules["band2_half_swing_ratio"]),
			_dec(rules["band1_swing_ratio"]),
			_dec(good["price_floor_override"]),
			_dec(good["price_ceiling_override"]))
		if p.is_empty() or _err() != "":
			fails.append("無法建立價格曲線參數：%s" % good["good_id"])
			continue
		profiles[good["good_id"]] = p
	return Pricing.new(profiles, qty_scale)


static func _pair_frac(a: Array) -> PackedInt64Array:
	return IntFrac.make(a[0], a[1])


static func _frac_map(d: Variant) -> Variant:
	if d == null:
		return null
	var out: Dictionary = {}
	for k in (d as Dictionary):
		out[k] = _pair_frac(d[k])
	return out


static func _big_cells(golden_pair: Array, bf: Array) -> Array:
	if bf.is_empty():
		return [MISMATCH_MARK, MISMATCH_MARK]
	var gb: Array = [BigInt.from_text(golden_pair[0]), BigInt.from_text(golden_pair[1])]
	if Pricing.big_frac_equals(gb, bf):
		return [golden_pair[0], golden_pair[1]]
	return [MISMATCH_MARK + BigInt.to_text(bf[0]), BigInt.to_text(bf[1])]


static func _intfrac_cells(golden_pair: Variant, f: PackedInt64Array) -> Variant:
	if f.is_empty():
		return null if golden_pair == null else [MISMATCH_MARK, MISMATCH_MARK]
	if golden_pair == null:
		return [MISMATCH_MARK, MISMATCH_MARK]
	return _big_cells(golden_pair as Array, Pricing.big_frac_of(f))


static func _acct_find(led: Ledger, pair: Variant) -> int:
	if pair == null:
		return -1
	var p: Array = pair as Array
	var t: int = Ledger.ACCOUNT_TYPE_VALUES.find(p[0])
	if t < 0:
		return -1
	return led.find_account(t, p[1])


static func _acct_ref(led: Ledger, idx: int) -> Array:
	return [Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(idx)], led.account_entity_of(idx)]


static func _entry_row(led: Ledger, local_idx: int) -> Array:
	var e: Array = led.entry_at(local_idx)
	return [
		e[0], e[1], Ledger.CATEGORY_VALUES[e[2]],
		_acct_ref(led, e[3]), _acct_ref(led, e[4]),
		e[5], Ledger.NATURE_VALUES[e[6]], e[7],
	]


static func _slot_arr(wh: Warehouse, good: String) -> Array:
	return [wh.quantity_of(good), wh.total_cost_of(good), wh.accounting_cost_raw_of(good)]


static func _quote_out(q: Dictionary, gq: Dictionary) -> Dictionary:
	return {
		"side": q["side"],
		"good_id": q["good_id"],
		"qty_raw": q["qty_raw"],
		"raw_integral": _big_cells(gq["raw_integral"], q["raw_integral"]),
		"trade_amount_raw": q["trade_amount_raw"],
		"tax_amount_raw": q["tax_amount_raw"],
		"net_cash_delta_raw": q["net_cash_delta_raw"],
		"stock_before_raw": q["stock_before_raw"],
		"stock_after_raw": q["stock_after_raw"],
		"price_before": _intfrac_cells(gq["price_before"], q["price_before"]),
		"price_after": _intfrac_cells(gq["price_after"], q["price_after"]),
		"band_before": q["band_before"],
		"band_after": q["band_after"],
		"city_tax_raw": q["city_tax_raw"],
		"gov_tax_raw": q["gov_tax_raw"],
	}


static func _receipt_out(rc: Dictionary, led: Ledger, gr: Dictionary) -> Dictionary:
	return {
		"round": rc["round"],
		"counterparty": _acct_ref(led, rc["counterparty"]),
		"quote": _quote_out(rc["quote"], gr["quote"]),
		"city_accounting_cogs_raw": rc["city_accounting_cogs_raw"],
		"seller_accounting_cogs_raw": rc["seller_accounting_cogs_raw"],
	}


static func _run_constructor_cases(cases: Array, model: Pricing, qty_scale: int, money_scale: int) -> Array:
	var out: Array = []
	for c in cases:
		Int128Math.clear_error()
		var led: Ledger = Ledger.new(money_scale, false)
		for row in [
			["city", "c1", 5000000], ["city_treasury", "ct1", 1000000], ["gov", "g1", 0],
			["city_lord", "lord1", 0], ["dockyard", "dy1", 0], ["player", "p1", 0], ["trader", "t1", 0],
		]:
			led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(row[0]), row[1], row[2])
		var wt: int = Warehouse.OWNER_TYPE_VALUES.find(c["wh_owner_type"])
		var wh: Warehouse = Warehouse.new(wt, c["city_id"] if c["city_id"] != "" else "c", "id", qty_scale, c["wh_money_scale"])
		var m: Variant = null
		if _err() == "":
			var tax_idx: int = -1 if c["tax_account"] == null else _acct_find(led, c["tax_account"])
			m = Market.create(
				c["city_id"], led, _acct_find(led, c["city_account"]), tax_idx,
				_acct_find(led, c["gov_account"]), wh, model,
				_pair_frac(c["tax_rate"]), {}, {}, null, _pair_frac(c["share"]))
		var e: String = _err()
		var co: Dictionary = c.duplicate(true)
		co["result"] = e if (e != "" or m == null) else "ok"
		out.append(co)
	return out


static func _run_scenario(sc: Dictionary, model: Pricing, qty_scale: int, money_scale: int, fails: Array) -> Dictionary:
	var so: Dictionary = sc.duplicate(true)
	var led: Ledger = Ledger.new(money_scale, sc["allow_negative_buy"])
	var acct_indices: Array[int] = []
	for row in sc["accounts"]:
		var t: int = Ledger.ACCOUNT_TYPE_VALUES.find(row[0])
		acct_indices.append(led.register_account(t, row[1], row[2]))

	var city_id: String = sc["city_id"]
	var city_wh: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, city_id, city_id, qty_scale, money_scale)
	var player_whs: Dictionary = {}
	for ow in sc["wh_owners"]:
		player_whs[ow] = Warehouse.new(Warehouse.OwnerType.PLAYER, city_id, ow, qty_scale, money_scale)

	var spec_set: Dictionary = {}
	for sg in sc["specialty"]:
		spec_set[sg] = true

	var tax_idx: int = -1 if sc["city_tax_account"] == null else _acct_find(led, sc["city_tax_account"])
	var m: Market = Market.create(
		city_id, led, _acct_find(led, sc["city_account"]), tax_idx, _acct_find(led, sc["gov_account"]),
		city_wh, model, _pair_frac(sc["tax_rate"]), _frac_map(sc["consumption"]),
		spec_set, _frac_map(sc["ref_rate"]), _pair_frac(sc["share"]))
	if m == null:
		fails.append("情境 %s 建立 CityMarket 失敗：%s" % [sc["name"], _err()])
		return so

	var goods: Array = sc["goods"]
	var receipts: Dictionary = {}
	var ops_out: Array = []
	for op_idx in range((sc["ops"] as Array).size()):
		var op: Dictionary = sc["ops"][op_idx]
		var oo: Dictionary = op.duplicate(true)
		Int128Math.clear_error()
		var kind: String = op["op"]
		match kind:
			"stock":
				var wh: Warehouse = city_wh if op["wh"] == null else player_whs[op["wh"]]
				wh.deposit_with_total_cost(op["good"], op["qty_raw"], op["total_cost_raw"], op["acct_raw"])
				var e: String = _err()
				oo["result"] = {"error": e} if e != "" else {"ok": true}
			"quote":
				var q: Dictionary = m.quote_buy(op["good"], op["qty_raw"]) if op["side"] == "buy" else m.quote_sell(op["good"], op["qty_raw"])
				var eq: String = _err()
				if eq != "" or q.is_empty():
					oo["result"] = {"error": eq}
				else:
					oo["result"] = {"ok": true, "quote": _quote_out(q, op["result"]["quote"])}
			"tax":
				oo["result"] = m.compute_trade_tax(op["amount_raw"])
			"buy", "sell", "shipyard_buy", "construction_buy":
				var start_seq: int = led.total_entry_count()
				var who_idx: int = _acct_find(led, op["who"])
				var rc: Dictionary
				if kind == "buy":
					var bwh: Warehouse = null if op["wh"] == null else player_whs[op["wh"]]
					rc = m.buy_from_city(op["round"], who_idx, op["good"], op["qty_raw"], bwh, op["fleet_id"])
				elif kind == "sell":
					var swh: Warehouse = null if op["wh"] == null else player_whs[op["wh"]]
					rc = m.sell_to_city(op["round"], who_idx, op["good"], op["qty_raw"], swh, op["defer"])
				elif kind == "shipyard_buy":
					rc = m.execute_shipyard_direct_buy(op["round"], who_idx, op["good"], op["qty_raw"], op["memo"])
				else:
					rc = m.execute_construction_direct_buy(op["round"], who_idx, op["good"], op["qty_raw"], op["housing"], op["memo"])
				var et: String = _err()
				var res: Dictionary
				if et != "" or rc.is_empty():
					res = {"error": et}
				else:
					receipts[op_idx] = rc
					res = {
						"ok": true,
						"receipt": _receipt_out(rc, led, op["result"]["receipt"]),
						"events": rc["accounting_events"],
					}
				var wallets: Array = []
				for ai in acct_indices:
					wallets.append(led.balance_of(ai))
				var entries: Array = []
				var off: int = led.entries_since(start_seq)
				for li in range(off, led.local_entry_count()):
					entries.append(_entry_row(led, li))
				var ow_key: Variant = op.get("wh", null)
				var g_min: Variant = op["result"]["state"]["min_buy"]
				var min_p: PackedInt64Array = m.min_buy_price_today(op["good"])
				res["state"] = {
					"wallets": wallets,
					"entries": entries,
					"city_slot": _slot_arr(city_wh, op["good"]),
					"wh_slot": null if ow_key == null else _slot_arr(player_whs[ow_key], op["good"]),
					"min_buy": _intfrac_cells(g_min, min_p),
				}
				oo["result"] = res
			"fleet_sell":
				var r_fs: Dictionary = m.record_fleet_sell_accounting(receipts[op["ref"]], op["fleet_id"], op["seller_cogs_raw"])
				oo["result"] = {"ok": true, "events": r_fs["accounting_events"]}
			"update_consumption":
				m.update_daily_consumption(_frac_map(op["consumption"]), _frac_map(op["ref"]))
				oo["result"] = {"ok": true}
			"current":
				var g_cur: Dictionary = op["result"]
				var gd: String = op["good"]
				oo["result"] = {
					"price": _intfrac_cells(g_cur["price"], m.current_price(gd)),
					"band": m.current_band(gd),
					"max_buyable_raw": m.max_buyable_quantity(gd),
					"min_buy": _intfrac_cells(g_cur["min_buy"], m.min_buy_price_today(gd)),
				}
			"snapshot":
				var rep: Dictionary = led.verify_conservation(Ledger.NO_VALUE, true)
				var wallets2: Array = []
				for ai2 in acct_indices:
					wallets2.append(led.balance_of(ai2))
				var city_slots: Dictionary = {}
				var min_map: Dictionary = {}
				for gd2 in goods:
					city_slots[gd2] = _slot_arr(city_wh, gd2)
					min_map[gd2] = _intfrac_cells(op["result"]["min_buy"][gd2], m.min_buy_price_today(gd2))
				var player_slots: Dictionary = {}
				for ow2 in sc["wh_owners"]:
					var pmap: Dictionary = {}
					for gd3 in goods:
						pmap[gd3] = _slot_arr(player_whs[ow2], gd3)
					player_slots[ow2] = pmap
				oo["result"] = {
					"wallets": wallets2,
					"entry_count": led.total_entry_count(),
					"city": city_slots,
					"players": player_slots,
					"min_buy": min_map,
					"conservation": [
						rep["wallet_net_sum_raw"], rep["mars_pool_net_raw"],
						rep["imbalance_raw"], rep["entry_count"],
					],
				}
		ops_out.append(oo)
	so["ops"] = ops_out
	return so


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var out: Dictionary = g.duplicate(true)
	var qty_scale: int = g["qty_scale"]
	var money_scale: int = g["money_scale"]
	var model: Pricing = _build_price_model(qty_scale, fails)
	out["constructor_cases"] = _run_constructor_cases(g["constructor_cases"], model, qty_scale, money_scale)
	var scenarios: Array = []
	for sc in g["scenarios"]:
		scenarios.append(_run_scenario(sc, model, qty_scale, money_scale, fails))
	out["scenarios"] = scenarios
	return out
