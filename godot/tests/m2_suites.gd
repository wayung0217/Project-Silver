extends RefCounted
## M2 黃金檔重算：依黃金檔內的輸入欄位，用 GDScript 實作重新計算，回傳與黃金檔同形狀的結果。
## 由 golden_runner.gd 與黃金檔逐欄位比對；錯誤以 Python 例外類別名字串表示。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const WarehouseRegistry = preload("res://core/economy/warehouse_registry.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const StrictJson = preload("res://core/io/strict_json.gd")

const GOODS_FILE: String = "goods.json"
const RULES_FILE: String = "economy_rules.json"
const NUM: int = 0
const DEN: int = 1
const MISMATCH_MARK: String = "<<MISMATCH>>"

# 直接檢查用的測試常數（用途：BigInt／竄改偵測；單位：無；來源：本檔自訂測試值）。
const BIG_TEST_TWO_POW_32: int = 4294967296
const BIG_TEST_TWO_POW_64_TEXT: String = "18446744073709551616"
const BIG_TEST_TEN_POW_30_TEXT: String = "1000000000000000000000000000000"
const BIG_TEST_TEN_POW_9: int = 1000000000
const BIG_TEST_THOUSAND: int = 1000
const BIG_TEST_LOOPS: int = 200
const BIG_TEST_SEED: int = 20260101
const BIG_TEST_MAG_BITS: int = 62
const TAMPER_MONEY_SCALE: int = 100
const TAMPER_AMOUNT: int = 500
const TAMPER_BAD_DELTA: int = 7


static func _err() -> String:
	return Int128Math.take_error()


# ================================================================ Ledger

static func _row_of_entry(led: Ledger, local_idx: int) -> Array:
	var e: Array = led.entry_at(local_idx)
	return [
		e[0],
		e[1],
		Ledger.CATEGORY_VALUES[e[2]],
		[Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(e[3])], led.account_entity_of(e[3])],
		[Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(e[4])], led.account_entity_of(e[4])],
		e[5],
		Ledger.NATURE_VALUES[e[6]],
		e[7],
	]


static func _opt_int(v: Variant) -> int:
	if v == null:
		return Ledger.NO_VALUE
	return v


static func _ledger_op(led: Ledger, op: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var kind: String = op["op"]
	match kind:
		"register":
			var t: int = Ledger.ACCOUNT_TYPE_VALUES.find(op["type"])
			led.register_account(t, op["id"], op["initial_raw"])
			var e: String = _err()
			return {"error": e} if e != "" else {"ok": true}
		"transfer_atomic":
			var specs: Array = []
			for s in op["specs"]:
				var ft: int = Ledger.ACCOUNT_TYPE_VALUES.find(s["from"][0])
				var tt: int = Ledger.ACCOUNT_TYPE_VALUES.find(s["to"][0])
				var fi: int = led.find_account(ft, s["from"][1])
				var ti: int = led.find_account(tt, s["to"][1])
				if fi < 0 or ti < 0:
					return {"error": Ledger.ERR_KEY}
				specs.append(Ledger.make_spec(
					Ledger.CATEGORY_VALUES.find(s["category"]), fi, ti, s["amount_raw"],
					Ledger.NATURE_VALUES.find(s["nature"]), s["memo"]))
			var before: int = led.total_entry_count()
			var n: int = led.transfer_atomic(op["round"], specs)
			var e2: String = _err()
			if e2 != "":
				return {"error": e2}
			var ids: Array = []
			for i in range(n):
				ids.append(before + Ledger.FIRST_ENTRY_ID + i)
			return {"ok": true, "count": n, "entry_ids": ids}
		"archive":
			var rep: Dictionary = led.archive_entries(_opt_int(op["up_to"]), _opt_int(op["prune"]))
			var e3: String = _err()
			if e3 != "":
				return {"error": e3}
			rep["ok"] = true
			return rep
		"verify":
			var rep2: Dictionary = led.verify_conservation(_opt_int(op["round"]), op["full_replay"])
			var e4: String = _err()
			if e4 != "":
				return {"error": e4}
			rep2["ok"] = true
			return rep2
		"assert":
			led.assert_conservation(_opt_int(op["round"]))
			var e5: String = _err()
			return {"error": e5} if e5 != "" else {"ok": true}
		"entries_since":
			var off: int = led.entries_since(op["start"])
			var e6: String = _err()
			if e6 != "":
				return {"error": e6}
			var rows: Array = []
			for i in range(off, led.local_entry_count()):
				rows.append(_row_of_entry(led, i))
			return {"ok": true, "entries": rows}
		"all_entries":
			led.all_entries()
			var e7: String = _err()
			if e7 != "":
				return {"error": e7}
			var rows2: Array = []
			for i in range(led.local_entry_count()):
				rows2.append(_row_of_entry(led, i))
			return {"ok": true, "entries": rows2}
		"snapshot":
			var accts: Array = []
			var replay: Array = []
			for idx in led.sorted_indices():
				var tv: String = Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(idx)]
				var ev: String = led.account_entity_of(idx)
				accts.append([tv, ev, led.balance_of(idx), led.initial_balance_of(idx), led.min_balance_of(idx)])
				replay.append([tv, ev, led.archived_replay_net_delta_of(idx)])
			return {
				"accounts": accts,
				"total_entry_count": led.total_entry_count(),
				"archived_entry_count": led.archived_entry_count(),
				"archived_replay": replay,
			}
	return {"error": "UnknownOp:" + kind}


static func run_ledger(g: Dictionary, _fails: Array) -> Dictionary:
	var out: Dictionary = g.duplicate(true)
	var scenarios: Array = []
	for sc in g["scenarios"]:
		var led: Ledger = Ledger.new(sc["money_scale"], sc["allow_negative_buy"])
		var so: Dictionary = sc.duplicate(true)
		var ops: Array = []
		for op in sc["ops"]:
			var o: Dictionary = op.duplicate(true)
			o["result"] = _ledger_op(led, op)
			ops.append(o)
		so["ops"] = ops
		scenarios.append(so)
	out["scenarios"] = scenarios
	# 名稱表與黃金檔一致（鎖定列舉順序／字串值）。
	out["account_types"] = Array(Ledger.ACCOUNT_TYPE_VALUES)
	out["categories"] = Array(Ledger.CATEGORY_VALUES)
	return out


# ================================================================ Pricing

static func _load_json(file_name: String) -> Dictionary:
	var r: Dictionary = StrictJson.parse(FileAccess.get_file_as_string(RepoPaths.data_path(file_name)))
	return r["value"]


static func _dec(text: Variant) -> PackedInt64Array:
	if text == null:
		return PackedInt64Array()
	return FixedPoint.parse_decimal(text)


static func _build_profiles(fails: Array) -> Dictionary:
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
	return profiles


static func _frac_pair(f: PackedInt64Array) -> Array:
	return [f[NUM], f[DEN]]


static func _big_of_strs(a: Array) -> Array:
	return [BigInt.from_text(a[0]), BigInt.from_text(a[1])]


## 黃金分數（字串對）與計算結果相同時，回傳黃金值本身；否則回傳帶 MISMATCH 標記的實算值。
static func _frac_cells(golden_num: String, golden_den: String, bf: Array) -> Array:
	if bf.is_empty():
		return [MISMATCH_MARK, MISMATCH_MARK + ":" + Int128Math.take_error()]
	var gb: Array = [BigInt.from_text(golden_num), BigInt.from_text(golden_den)]
	if Pricing.big_frac_equals(gb, bf):
		return [golden_num, golden_den]
	return [MISMATCH_MARK + BigInt.to_text(bf[NUM]), BigInt.to_text(bf[DEN])]


static func _intfrac_in(a: Array) -> PackedInt64Array:
	return IntFrac.make(a[0], a[1])


static func _cons_of(case_strs: Array) -> PackedInt64Array:
	return IntFrac.make(String(case_strs[0]).to_int(), String(case_strs[1]).to_int())


static func run_pricing(g: Dictionary, fails: Array) -> Dictionary:
	var out: Dictionary = g.duplicate(true)
	var qty_scale: int = g["qty_scale"]
	var money_scale: int = g["money_scale"]
	var profiles: Dictionary = _build_profiles(fails)
	var model: Pricing = Pricing.new(profiles, qty_scale)
	var good_ids: Array = g["good_ids"]
	var cons: Array = []
	for c in g["consumption_cases"]:
		cons.append(_cons_of(c))

	# 折點
	var knots: Dictionary = {}
	for gid in good_ids:
		var per: Dictionary = {}
		for spec in [0, 1]:
			var ks: Array = []
			for kn in model.clamped_days_knots(gid, spec == 1):
				ks.append([_frac_pair(kn[0]), _frac_pair(kn[1])])
			per[str(spec)] = ks
		knots[gid] = per
	out["knots"] = knots

	# 點價
	var queries: Array = []
	for r in g["queries"]:
		Int128Math.clear_error()
		var gid: String = good_ids[r[0]]
		var spec_b: bool = r[1] == 1
		var cd: PackedInt64Array = cons[r[2]]
		var band: int = model.band_at(gid, r[3], cd, spec_b)
		var bf: Array = model.price_at_big(gid, r[3], cd, spec_b)
		var cells: Array = _frac_cells(r[5], r[6], bf)
		var fl: Variant = MISMATCH_MARK
		var ce: Variant = MISMATCH_MARK
		if not bf.is_empty():
			fl = Pricing.big_frac_to_money_raw(bf, money_scale, FixedPoint.MoneyRounding.CITY_PAYS)
			ce = Pricing.big_frac_to_money_raw(bf, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
		queries.append([r[0], r[1], r[2], r[3], band, cells[0], cells[1], fl, ce])
	out["queries"] = queries

	# 梯形積分
	var trades: Array = []
	for r in g["trades"]:
		Int128Math.clear_error()
		var gid2: String = good_ids[r[0]]
		var bf2: Array = model.trade_value_big(gid2, r[3], r[4], cons[r[2]], r[1] == 1)
		var cells2: Array = _frac_cells(r[5], r[6], bf2)
		var fl2: Variant = MISMATCH_MARK
		var ce2: Variant = MISMATCH_MARK
		if not bf2.is_empty():
			fl2 = Pricing.big_frac_to_money_raw(bf2, money_scale, FixedPoint.MoneyRounding.CITY_PAYS)
			ce2 = Pricing.big_frac_to_money_raw(bf2, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
		trades.append([r[0], r[1], r[2], r[3], r[4], cells2[0], cells2[1], fl2, ce2])
	out["trades"] = trades

	# 可加性：V(a,c) = V(a,b) + V(b,c)（精確）；ceil(V(a,c)) ≤ ceil(V(a,b)) + ceil(V(b,c))。
	for r in g["additivity_triples"]:
		Int128Math.clear_error()
		var gid3: String = good_ids[r[0]]
		var cd3: PackedInt64Array = cons[r[2]]
		var sp: bool = r[1] == 1
		var v_ac: Array = model.trade_value_big(gid3, r[3], r[5], cd3, sp)
		var v_ab: Array = model.trade_value_big(gid3, r[3], r[4], cd3, sp)
		var v_bc: Array = model.trade_value_big(gid3, r[4], r[5], cd3, sp)
		if v_ac.is_empty() or v_ab.is_empty() or v_bc.is_empty():
			fails.append("可加性三元組計算失敗：%s" % str(r))
			continue
		var sum_n: PackedInt64Array = BigInt.add(
			BigInt.mul(v_ab[NUM], v_bc[DEN]), BigInt.mul(v_bc[NUM], v_ab[DEN]))
		var sum_d: PackedInt64Array = BigInt.mul(v_ab[DEN], v_bc[DEN])
		if not Pricing.big_frac_equals(v_ac, [sum_n, sum_d]):
			fails.append("梯形積分不滿足精確可加性：%s" % str(r))
		var c_ac: int = Pricing.big_frac_to_money_raw(v_ac, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
		var c_ab: int = Pricing.big_frac_to_money_raw(v_ab, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
		var c_bc: int = Pricing.big_frac_to_money_raw(v_bc, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
		if c_ac > c_ab + c_bc:
			fails.append("分段向上取整不應小於整段向上取整：%s" % str(r))

	# 參數驗證
	var perr: Array = []
	for c in g["profile_errors"]:
		Int128Math.clear_error()
		var f: Dictionary = {}
		var f_ok: bool = true
		for k in c["fields"]:
			var v: PackedInt64Array = FixedPoint.parse_decimal(c["fields"][k])
			if v.is_empty():
				f_ok = false
			f[k] = v
		var res: String = "ValueError"
		if f_ok:
			var pr: Dictionary = Pricing.make_profile(f)
			res = "ValueError" if (pr.is_empty() and _err() != "") else "ok"
		var co: Dictionary = c.duplicate(true)
		co["result"] = res
		perr.append(co)
		Int128Math.clear_error()
	out["profile_errors"] = perr

	# 每日消耗
	var cons_out: Array = []
	for c in g["consumption"]:
		cons_out.append(_run_consumption_case(c, qty_scale))
	out["consumption"] = cons_out

	# 參考規模
	var ref_out: Array = []
	for c in g["reference_rate"]:
		ref_out.append(_run_reference_case(c, qty_scale))
	out["reference_rate"] = ref_out
	return out


static func _snapshot_out(snap: Dictionary) -> Dictionary:
	var s: Dictionary = {}
	for k in snap:
		s[k] = _frac_pair(snap[k])
	return s


static func _run_consumption_case(c: Dictionary, qty_scale: int) -> Dictionary:
	var out: Dictionary = c.duplicate(true)
	Int128Math.clear_error()
	var specs: Array = []
	var bad: bool = false
	for w in c["workshops"]:
		var demands: Array = []
		for d in w["full_input_demands"]:
			demands.append([d[0], d[1]])
		var sp: Dictionary = Pricing.make_demand_spec(
			w["workshop_id"], w["is_city_owned"], w["is_mothballed"],
			w["active_workers"], w["max_workers"], demands)
		if sp.is_empty():
			bad = true
			break
		specs.append(sp)
	if bad:
		out["result"] = {"error": _err()}
		return out
	var resident: Dictionary = {}
	for k in c["resident"]:
		resident[k] = c["resident"][k]
	var snap: Dictionary = Pricing.compute_city_daily_consumption(
		resident, specs, _intfrac_in(c["inactive_weight"]), qty_scale)
	var e: String = _err()
	if e != "":
		out["result"] = {"error": e}
	else:
		out["result"] = {"ok": true, "snapshot": _snapshot_out(snap)}
	return out


static func _run_reference_case(c: Dictionary, qty_scale: int) -> Dictionary:
	var out: Dictionary = c.duplicate(true)
	Int128Math.clear_error()
	var specs: Array = []
	var bad: bool = false
	for w in c["workshops"]:
		var sp: Dictionary = Pricing.make_capacity_spec(
			w["workshop_id"], w["is_city_owned"], w["is_mothballed"],
			w["active_workers"], w["max_workers"], w["output_good_id"], w["full_output_qty_raw"])
		if sp.is_empty():
			bad = true
			break
		specs.append(sp)
	if bad:
		out["result"] = {"error": _err()}
		return out
	var cons: Dictionary = {}
	for k in c["consumption"]:
		cons[k] = _intfrac_in(c["consumption"][k])
	var extra: Dictionary = {}
	for k in c["extra"]:
		extra[k] = _intfrac_in(c["extra"][k])
	var snap: Dictionary = Pricing.compute_city_pricing_reference_rate(
		cons, specs, _intfrac_in(c["local_weight"]), extra,
		_intfrac_in(c["inactive_weight"]), _intfrac_in(c["min_ratio"]), qty_scale)
	var e: String = _err()
	if e != "":
		out["result"] = {"error": e}
	else:
		out["result"] = {"ok": true, "snapshot": _snapshot_out(snap)}
	return out


# ================================================================ Warehouse

static func _wh_ids(reg: WarehouseRegistry) -> Array:
	var ids: Array = []
	for wh in reg.list_warehouses():
		ids.append([Warehouse.OWNER_TYPE_VALUES[wh.owner_type], wh.city_id, wh.owner_id])
	return ids


static func _wh_get(reg: WarehouseRegistry, key: Array) -> Warehouse:
	return reg.get_warehouse(Warehouse.OWNER_TYPE_VALUES.find(key[0]), key[1], key[2])


static func _slot_arr(wh: Warehouse, good: String) -> Array:
	return Array(wh.export_slot_raw_state(good))


static func run_warehouse(g: Dictionary, _fails: Array) -> Dictionary:
	var out: Dictionary = g.duplicate(true)
	var reg: WarehouseRegistry = WarehouseRegistry.new(g["qty_scale"], g["money_scale"])
	var ops: Array = []
	for op in g["ops"]:
		var o: Dictionary = op.duplicate(true)
		Int128Math.clear_error()
		o["result"] = _warehouse_op(reg, op)
		ops.append(o)
	out["ops"] = ops
	return out


static func _warehouse_op(reg: WarehouseRegistry, op: Dictionary) -> Variant:
	var kind: String = op["op"]
	var key: Array = op.get("wh", [])
	if kind == "list_ids":
		return _wh_ids(reg)
	if kind == "create":
		reg.create_warehouse(Warehouse.OWNER_TYPE_VALUES.find(key[0]), key[1], key[2])
		var ec: String = _err()
		return {"error": ec} if ec != "" else {"ok": true}
	var wh: Warehouse = _wh_get(reg, key)
	var eg: String = _err()
	if kind == "get":
		return {"error": eg} if eg != "" else {"ok": true}
	if wh == null:
		return {"error": eg}
	if kind == "summary":
		var slots: Dictionary = {}
		var goods: Array = []
		for gd in wh.list_goods():
			goods.append(gd)
			slots[gd] = _slot_arr(wh, gd)
		return {"goods": goods, "acct_total": wh.total_accounting_inventory_value_raw(), "slots": slots}
	var good: String = op["good"]
	var ret: Variant = null
	match kind:
		"cold_start":
			wh.initialize_cold_start(good, op["qty_raw"], op["base_price_raw"])
		"deposit_unit_money":
			wh.deposit_unit_money(good, op["qty_raw"], op["unit_raw"])
		"deposit_unit_frac":
			wh.deposit_unit_frac(good, op["qty_raw"], op["unit_num"], op["unit_den"])
		"deposit_total":
			wh.deposit_with_total_cost(good, op["qty_raw"], op["total_cost_raw"], op["acct_raw"])
		"deposit_production":
			wh.deposit_production(good, op["output_qty_raw"], op["mat_num"], op["mat_den"], op["wages_raw"], op["acct_mat_raw"])
		"withdraw":
			var r: Array = wh.withdraw_with_accounting(good, op["qty_raw"])
			if not r.is_empty():
				ret = [r[0], r[1]]
		"commit":
			wh.commit_slot_raw_state(good, op["qty_raw"], op["total_cost_raw"], op["acct_raw"])
		"export":
			ret = _slot_arr(wh, good)
		_:
			return {"error": "UnknownOp:" + kind}
	var e: String = _err()
	var res: Dictionary = {}
	if e != "":
		res["error"] = e
	else:
		res["ok"] = true
		res["ret"] = ret
	res["slot"] = _slot_arr(wh, good)
	res["avg"] = _frac_pair(wh.avg_unit_cost_of(good))
	return res


# ================================================================ 直接檢查（不依賴黃金檔）

## BigInt 恆等式、文字往返與已知常數；回傳檢查數量。
static func run_bigint_checks(fails: Array) -> int:
	var checks: int = 0
	var two32: PackedInt64Array = BigInt.from_int(BIG_TEST_TWO_POW_32)
	var two64: PackedInt64Array = BigInt.mul(two32, two32)
	checks += 1
	if BigInt.to_text(two64) != BIG_TEST_TWO_POW_64_TEXT:
		fails.append("BigInt 2^64 文字不符：%s" % BigInt.to_text(two64))
	var ten9: PackedInt64Array = BigInt.from_int(BIG_TEST_TEN_POW_9)
	var ten30: PackedInt64Array = BigInt.mul(BigInt.mul(ten9, ten9), BigInt.mul(ten9, BigInt.from_int(BIG_TEST_THOUSAND)))
	checks += 1
	if BigInt.to_text(ten30) != BIG_TEST_TEN_POW_30_TEXT:
		fails.append("BigInt 10^30 文字不符：%s" % BigInt.to_text(ten30))
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = BIG_TEST_SEED
	var mask: int = (1 << BIG_TEST_MAG_BITS) - 1
	for _i in range(BIG_TEST_LOOPS):
		var a: int = rng.randi() & mask
		var b: int = (rng.randi() & mask) + 1
		var c: int = rng.randi() & mask
		if rng.randi() % 2 == 0:
			a = -a
		var ba: PackedInt64Array = BigInt.from_int(a)
		var bb: PackedInt64Array = BigInt.from_int(b)
		var bc: PackedInt64Array = BigInt.from_int(c)
		var prod: PackedInt64Array = BigInt.mul(ba, bb)
		var qr: Array = BigInt.divmod_floor(prod, bb)
		checks += 1
		if not BigInt.eq(qr[0], ba) or not BigInt.is_zero(qr[1]):
			fails.append("BigInt (a*b)/b != a：a=%d b=%d" % [a, b])
		var qr2: Array = BigInt.divmod_floor(BigInt.add(prod, bc), bb)
		var back: PackedInt64Array = BigInt.add(BigInt.mul(qr2[0], bb), qr2[1])
		checks += 1
		if not BigInt.eq(back, BigInt.add(prod, bc)) or BigInt.sign_of(qr2[1]) < 0 or BigInt.cmp(qr2[1], bb) >= 0:
			fails.append("BigInt divmod 恆等式失敗：a=%d b=%d c=%d" % [a, b, c])
		checks += 1
		if not BigInt.eq(BigInt.from_text(BigInt.to_text(prod)), prod):
			fails.append("BigInt 文字往返失敗：a=%d b=%d" % [a, b])
		var g1: PackedInt64Array = BigInt.gcd(BigInt.mul(ba, bc), BigInt.mul(bb, bc))
		checks += 1
		if not BigInt.is_zero(BigInt.divmod_floor(g1, BigInt.abs_of(bc))[1]) and c != 0:
			fails.append("BigInt gcd 應為 c 的倍數：a=%d b=%d c=%d" % [a, b, c])
		checks += 1
		if BigInt.to_int(ba) != a:
			fails.append("BigInt to_int 往返失敗：%d" % a)
		Int128Math.clear_error()
	return checks


## 竄改偵測：直接破壞分類帳內部狀態，守恆檢核必須報 ConservationViolationError。
static func run_tamper_checks(fails: Array) -> int:
	var checks: int = 0
	var led: Ledger = Ledger.new(TAMPER_MONEY_SCALE, false)
	var city: int = led.register_account(Ledger.AccountType.CITY, "c1", 0)
	var player: int = led.register_account(Ledger.AccountType.PLAYER, "p1", TAMPER_AMOUNT * 2)
	Int128Math.clear_error()
	var n: int = led.transfer_atomic(1, [Ledger.make_spec(
		Ledger.MoneyFlowCategory.MARKET_TRADE, player, city, TAMPER_AMOUNT, Ledger.ExpenseNature.ACTIVE, "t")])
	checks += 1
	if n != 1 or _err() != "":
		fails.append("竄改檢查前置轉帳失敗")
		return checks
	checks += 1
	if not led.assert_conservation() or _err() != "":
		fails.append("竄改前守恆檢核應通過")
	led._balance[city] += TAMPER_BAD_DELTA
	Int128Math.clear_error()
	led.assert_conservation()
	checks += 1
	if _err() != Ledger.ERR_CONSERVATION:
		fails.append("竄改餘額後 assert_conservation 應報 ConservationViolationError")
	led._balance[city] -= TAMPER_BAD_DELTA
	led._archived_delta[city] += TAMPER_BAD_DELTA
	Int128Math.clear_error()
	led.verify_conservation(Ledger.NO_VALUE, true)
	checks += 1
	if _err() != Ledger.ERR_CONSERVATION:
		fails.append("竄改封存重播後 verify_conservation(full_replay) 應報 ConservationViolationError")
	Int128Math.clear_error()
	return checks
