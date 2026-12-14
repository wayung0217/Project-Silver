extends RefCounted
## M3B 批次二 trader_advisor 黃金檔重算（1:1 驗證無狀態 L2 商會顧問、純整數開方與真實 16 城情境）。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const TraderAdvisor = preload("res://core/shipping/trader_advisor.gd")


static func _int_pair(pair: Array) -> PackedInt64Array:
	return PackedInt64Array([int(String(pair[0])), int(String(pair[1]))])


static func _build_pricing(profiles_json: Dictionary, qty_scale: int, fails: Array) -> Pricing:
	var profs: Dictionary = {}
	for gid in profiles_json:
		var src: Dictionary = profiles_json[gid]
		Int128Math.clear_error()
		var p: Dictionary = Pricing.make_profile({
			Pricing.P_BASE_PRICE: _int_pair(src["base_price"]),
			Pricing.P_FLOOR: _int_pair(src["price_floor"]),
			Pricing.P_CEILING: _int_pair(src["price_ceiling"]),
			Pricing.P_ELASTICITY: _int_pair(src["elasticity"]),
			Pricing.P_BAND0_WIDTH: _int_pair(src["band0_width_days"]),
			Pricing.P_BAND1_WIDTH: _int_pair(src["band1_width_days"]),
			Pricing.P_BAND2_BASE_WIDTH: _int_pair(src["band2_base_width_days"]),
			Pricing.P_SPECIALTY_MULT: _int_pair(src["specialty_band2_multiplier"]),
			Pricing.P_BAND2_HALF_SWING: _int_pair(src["band2_half_swing_ratio"]),
			Pricing.P_BAND1_SWING: _int_pair(src["band1_swing_ratio"]),
		})
		if p.is_empty():
			fails.append("Pricing.make_profile 失敗（%s）：%s" % [gid, Int128Math.take_error()])
			return null
		profs[gid] = p
	return Pricing.new(profs, qty_scale)


static func _merge_config(base_cfg_json: Dictionary, overrides: Dictionary, fails: Array) -> Dictionary:
	var merged: Dictionary = base_cfg_json.duplicate(true)
	for k in overrides:
		merged[k] = overrides[k]
	var r: Dictionary = TraderAdvisor.make_config(merged)
	if not r["ok"]:
		fails.append("TraderAdvisor.make_config 失敗：%s" % String(r["error"]))
		return {}
	return r["config"]


static func _build_intels(intels_json: Dictionary, pm: Pricing, qty_scale: int, money_scale: int, tax_rate: Array, fails: Array, stocks_override: Variant = null) -> Dictionary:
	var out: Dictionary = {}
	for cid in intels_json:
		var src: Dictionary = intels_json[cid]
		var stocks: Variant = src["stocks_by_good"]
		if stocks_override != null and (stocks_override as Dictionary).has(cid):
			stocks = (stocks_override as Dictionary)[cid]
		var res: Dictionary = TraderAdvisor.make_port_intel_snapshot({
			"city_id": cid,
			"qty_scale": qty_scale,
			"money_scale": money_scale,
			"trade_tax_rate": tax_rate,
			"price_model": pm,
			"daily_consumption": src["daily_consumption"],
			"specialty_goods": src["specialty_goods"],
			"stocks_by_good": stocks,
			"observed_tick": src["observed_tick"],
			"buy_orders_by_good": src["buy_orders_by_good"],
			"true_daily_consumption": src["true_daily_consumption"],
			"local_daily_production": src["local_daily_production"],
		})
		if not res["ok"]:
			fails.append("make_port_intel_snapshot 失敗（%s）：%s" % [cid, String(res["error"])])
			return {}
		out[cid] = res["intel"]
	return out


static func _build_dists(dists_json: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k in dists_json:
		out[k] = BigFrac.from_text_pair(dists_json[k])
	return out


static func _build_shallow_set(arr: Array) -> Dictionary:
	var s: Dictionary = {}
	for pid in arr:
		s[pid] = true
	return s


static func _build_fleet(fl_json: Dictionary, fails: Array) -> Dictionary:
	var r: Dictionary = TraderAdvisor.make_fleet_profile(fl_json)
	if not r["ok"]:
		fails.append("make_fleet_profile 失敗：%s" % String(r["error"]))
		return {}
	return r["fleet"]


static func _build_fleets(arr: Array, fails: Array) -> Array:
	var out: Array = []
	for fj in arr:
		out.append(_build_fleet(fj, fails))
	return out


static func _build_memory(recs: Variant, fails: Array) -> Variant:
	if recs == null:
		return null
	var r: Dictionary = TraderAdvisor.make_trade_memory(recs)
	if not r["ok"]:
		fails.append("make_trade_memory 失敗：%s" % String(r["error"]))
		return null
	return r["memory"]


static func _build_existing_mandates(ex_json: Variant) -> Variant:
	if ex_json == null:
		return null
	var src: Dictionary = ex_json
	var out: Dictionary = {}
	for fid in src:
		var m: Dictionary = src[fid]
		out[fid] = TraderAdvisor.make_mandate(
			m["fleet_id"],
			m["role"],
			m["loop_ports"],
			m["focus_goods"],
			int(m["issued_tick"]),
			int(m["expected_daily_score"]),
			String(m["reason_tag"]),
			m["home_rescue_goods"]
		)
	return out


static func _profile_out(p: Dictionary) -> Dictionary:
	return {
		"surplus_goods": p["surplus_goods"],
		"deficit_goods": p["deficit_goods"],
		"staple_deficit_goods": p["staple_deficit_goods"],
		"urgent_buy_order_goods": p["urgent_buy_order_goods"],
	}


static func _mandates_out(mp: Dictionary) -> Dictionary:
	var keys: Array = mp.keys()
	keys.sort()
	var out: Dictionary = {}
	for k in keys:
		out[k] = mp[k]
	return out


static func _run_math_power(cases: Array, fails: Array) -> Array:
	var pow_cache: Dictionary = {}
	var out: Array = []
	for c in cases:
		var alpha: Array = BigFrac.from_text_pair(c["alpha"])
		var r1: Array = TraderAdvisor.compute_loop_days_power(int(c["total_ticks"]), int(c["ticks_per_day"]), alpha, pow_cache)
		var r2: Array = TraderAdvisor.compute_loop_days_power(int(c["total_ticks"]), int(c["ticks_per_day"]), alpha, pow_cache)
		if not BigFrac.eq(r1, r2):
			fails.append("compute_loop_days_power 快取重查不一致：%s" % str(c))
		var item: Dictionary = c.duplicate(true)
		item["expected"] = BigFrac.to_text_pair(r1)
		out.append(item)
	return out


static func _run_config_validation(base_cfg_json: Dictionary, cases: Array) -> Array:
	var out: Array = []
	for c in cases:
		var merged: Dictionary = base_cfg_json.duplicate(true)
		var ov: Dictionary = c["overrides"]
		for k in ov:
			merged[k] = ov[k]
		var r: Dictionary = TraderAdvisor.make_config(merged)
		var item: Dictionary = c.duplicate(true)
		item["ok"] = bool(r["ok"])
		item["error"] = "" if bool(r["ok"]) else String(r["error"])
		out.append(item)
	return out


static func _run_burn_memory(base_cfg_json: Dictionary, cases: Array, fails: Array) -> Array:
	var out: Array = []
	for c in cases:
		var cfg: Dictionary = _merge_config(base_cfg_json, {"enable_burn_memory": c["enable_burn_memory"]}, fails)
		var mem: Variant = _build_memory(c["records"], fails)
		var mult: Array = TraderAdvisor.burn_multiplier(mem, c["port_id"], c["good_id"], int(c["current_tick"]), cfg)
		var item: Dictionary = c.duplicate(true)
		item["expected"] = BigFrac.to_text_pair(mult)
		out.append(item)
	return out


static func _run_synthetic(base_cfg_json: Dictionary, scenarios: Array, fails: Array) -> Array:
	var out: Array = []
	for sc in scenarios:
		var q_scale: int = int(sc["qty_scale"])
		var m_scale: int = int(sc["money_scale"])
		var tax_bf: Array = BigFrac.from_text_pair(sc["trade_tax_rate"])
		var pm: Pricing = _build_pricing(sc["price_profiles"], q_scale, fails)
		var intels: Dictionary = _build_intels(sc["intels"], pm, q_scale, m_scale, tax_bf, fails)
		var dists: Dictionary = _build_dists(sc["distances"])
		var shallow_set: Dictionary = _build_shallow_set(sc["shallow_port_ids"])
		var lt_stay: int = int(sc["lighterage_extra_stay_ticks"])
		var lt_fee: Array = BigFrac.from_text_pair(sc["lighterage_fee_per_deep_cap"])

		var checks_out: Array = []
		for chk in sc["checks"]:
			var kind: String = chk["kind"]
			var cfg: Dictionary = _merge_config(base_cfg_json, chk["config_overrides"], fails)
			var co: Dictionary = chk.duplicate(true)
			if kind == "extract_profiles":
				var profs: Dictionary = TraderAdvisor.extract_port_supply_demand_profiles(intels, cfg)
				var exp_p: Dictionary = {}
				for cid in profs:
					exp_p[cid] = _profile_out(profs[cid])
				co["expected"] = exp_p
			elif kind == "candidate_loops":
				var profs2: Dictionary = TraderAdvisor.extract_port_supply_demand_profiles(intels, cfg)
				var known_ids: Array = intels.keys()
				known_ids.sort()
				co["expected"] = TraderAdvisor.generate_candidate_loops(chk["anchor_port_id"], known_ids, profs2, dists, cfg)
			elif kind == "score_loop":
				var profs3: Dictionary = TraderAdvisor.extract_port_supply_demand_profiles(intels, cfg)
				var fl: Dictionary = _build_fleet(chk["fleet"], fails)
				var mem: Variant = _build_memory(chk["trade_memory"], fails)
				co["expected"] = TraderAdvisor.score_candidate_loop(
					chk["loop_ports"], fl, chk["archetype"], intels, profs3, dists,
					int(chk["current_tick"]), cfg, mem, shallow_set, lt_stay, lt_fee)
			elif kind == "assign_mandates":
				var fleets: Array = _build_fleets(chk["fleets"], fails)
				var ex_m: Variant = _build_existing_mandates(chk["existing_mandates"])
				var ex_snapshot: Variant = (ex_m as Dictionary).duplicate(true) if ex_m != null else null
				var mem_m: Variant = _build_memory(chk["trade_memory"], fails)
				var broken_set: Dictionary = _build_shallow_set(chk["broken_fleet_ids"])
				var eff_intels: Dictionary = intels
				if chk["intels_override"] != null:
					eff_intels = _build_intels(chk["intels_override"], pm, q_scale, m_scale, tax_bf, fails)
				var res1: Dictionary = TraderAdvisor.assign_guild_mandates(
					chk["owner_key"], chk["archetype"], chk["home_port_id"], fleets, eff_intels,
					dists, int(chk["current_tick"]), cfg, ex_m, mem_m, broken_set,
					shallow_set, lt_stay, lt_fee)
				var res2: Dictionary = TraderAdvisor.assign_guild_mandates(
					chk["owner_key"], chk["archetype"], chk["home_port_id"], fleets, eff_intels,
					dists, int(chk["current_tick"]), cfg, ex_m, mem_m, broken_set,
					shallow_set, lt_stay, lt_fee)
				if res1 != res2:
					fails.append("assign_mandates 重覆呼叫結果不一致：%s" % String(chk["owner_key"]))
				if ex_snapshot != null and ex_m != ex_snapshot:
					fails.append("assign_mandates 不可變異 existing_mandates：%s" % String(chk["owner_key"]))
				co["expected"] = _mandates_out(res1)
			checks_out.append(co)

		var sc_out: Dictionary = sc.duplicate(true)
		sc_out["checks"] = checks_out
		out.append(sc_out)
	return out


static func _run_real_world(fixture: Dictionary, cases: Array, fails: Array) -> Array:
	var q_scale: int = int(fixture["qty_scale"])
	var m_scale: int = int(fixture["money_scale"])
	var tax_bf: Array = BigFrac.from_text_pair(fixture["trade_tax_rate"])
	var pm: Pricing = _build_pricing(fixture["price_profiles"], q_scale, fails)
	var day0_intels: Dictionary = _build_intels(fixture["day0_intels"], pm, q_scale, m_scale, tax_bf, fails)
	var stress_intels: Dictionary = _build_intels(
		fixture["day0_intels"], pm, q_scale, m_scale, tax_bf, fails, fixture["stress_deficit_stocks"])
	var dists: Dictionary = _build_dists(fixture["distances"])
	var shallow_set: Dictionary = _build_shallow_set(fixture["shallow_port_ids"])
	var lt_stay: int = int(fixture["lighterage_extra_stay_ticks"])
	var lt_fee: Array = BigFrac.from_text_pair(fixture["lighterage_fee_per_deep_cap"])
	var rw_base_cfg_json: Dictionary = fixture["base_config"]
	var default_cfg: Dictionary = _merge_config(rw_base_cfg_json, {}, fails)

	var out: Array = []
	for rc in cases:
		var ov: Dictionary = rc["config_overrides"]
		var cfg: Dictionary = default_cfg if ov.is_empty() else _merge_config(rw_base_cfg_json, ov, fails)
		var fleets: Array = _build_fleets(rc["fleets"], fails)
		var eff_intels: Dictionary = stress_intels if bool(rc["use_stress"]) else day0_intels
		var res: Dictionary = TraderAdvisor.assign_guild_mandates(
			rc["owner_key"], rc["archetype"], rc["home_port_id"], fleets, eff_intels,
			dists, int(rc["current_tick"]), cfg, null, null, {}, shallow_set, lt_stay, lt_fee)
		var item: Dictionary = rc.duplicate(true)
		item["expected"] = _mandates_out(res)
		out.append(item)
	return out


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var t0: int = Time.get_ticks_usec()
	var base_cfg_json: Dictionary = g["base_config"]
	var res: Dictionary = {
		"schema_version": g["schema_version"],
		"source_tag": g["source_tag"],
		"base_config": g["base_config"],
		"math_power_cases": _run_math_power(g["math_power_cases"], fails),
		"config_validation_cases": _run_config_validation(base_cfg_json, g["config_validation_cases"]),
		"burn_memory_cases": _run_burn_memory(base_cfg_json, g["burn_memory_cases"], fails),
		"synthetic_scenarios": _run_synthetic(base_cfg_json, g["synthetic_scenarios"], fails),
		"real_world_16_fixture": g["real_world_16_fixture"],
		"real_world_cases": _run_real_world(g["real_world_16_fixture"], g["real_world_cases"], fails),
	}
	var elapsed_us: int = Time.get_ticks_usec() - t0
	print("[M3B] trader_advisor 總耗時: %d.%03d ms" % [elapsed_us / 1000, elapsed_us % 1000])
	return res
