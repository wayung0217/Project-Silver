extends RefCounted
## M4C 批次一測試套件：高級商人跨城情報過濾與四象限顧問（merchant_advisor.gd）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const MerchantAdvisor = preload("res://core/economy/merchant_advisor.gd")

const TEST_OBSERVER_PORT: String = "quanzhou"
const TEST_CURRENT_TICK: int = 100
const TEST_MAX_AGE_TICKS: int = 24
const TEST_QTY_SCALE: int = 1000
const USEC_PER_MSEC_HUNDREDTHS: int = 1000


static func _sorted_keys(d: Dictionary) -> Array:
	var keys: Array = d.keys()
	keys.sort()
	return keys


static func _bf_pair(bf: Array) -> Array:
	return [BigInt.to_text(bf[0]), BigInt.to_text(bf[1])]


static func _int_pair(pair: Array) -> PackedInt64Array:
	return IntFrac.make(int(pair[0]), int(pair[1]))


static func _parse_bf(v: Variant) -> Array:
	if v is Array:
		var a: Array = v
		if a.size() == 2 and typeof(a[0]) == TYPE_STRING and typeof(a[1]) == TYPE_STRING:
			return BigFrac.from_text_pair(a)
	return BigFrac.from_variant(v)


static func _serialize_config(cfg: Dictionary) -> Dictionary:
	return {
		"high_price_ratio_of_base": _bf_pair(cfg["high_price_ratio_of_base"]),
		"hot_shortage_price_ratio_of_base": _bf_pair(cfg["hot_shortage_price_ratio_of_base"]),
		"local_shortage_band_day_ratio": _bf_pair(cfg["local_shortage_band_day_ratio"]),
		"local_tight_stock_days": _bf_pair(cfg["local_tight_stock_days"]),
		"export_local_max_stock_days": _bf_pair(cfg["export_local_max_stock_days"]),
		"external_shortage_port_ratio": _bf_pair(cfg["external_shortage_port_ratio"]),
		"external_producer_glut_port_ratio": _bf_pair(cfg["external_producer_glut_port_ratio"]),
		"external_priority_bonus_weight": _bf_pair(cfg["external_priority_bonus_weight"]),
		"mothball_extreme_glut_stock_days": _bf_pair(cfg["mothball_extreme_glut_stock_days"]),
		"intel_max_age_days": int(cfg["intel_max_age_days"]),
		"min_external_consumer_ports": int(cfg["min_external_consumer_ports"]),
		"min_external_producer_ports": int(cfg["min_external_producer_ports"]),
	}


static func _ext_view_to_json(v: Dictionary) -> Dictionary:
	return {
		"has_consumer_intel": bool(v["has_consumer_intel"]),
		"consumer_ports": int(v["consumer_ports"]),
		"consumer_shortage_ports": int(v["consumer_shortage_ports"]),
		"consumer_shortage_ratio": _bf_pair(v["consumer_shortage_ratio"]),
		"consumer_weighted_avg_price": _bf_pair(v["consumer_weighted_avg_price"]),
		"consumer_is_shortage": bool(v["consumer_is_shortage"]),
		"has_producer_intel": bool(v["has_producer_intel"]),
		"producer_ports": int(v["producer_ports"]),
		"producer_glut_ports": int(v["producer_glut_ports"]),
		"producer_glut_ratio": _bf_pair(v["producer_glut_ratio"]),
		"producer_is_glutted": bool(v["producer_is_glutted"]),
		"producer_all_band0_critical": bool(v["producer_all_band0_critical"]),
	}


static func _build_pricing(profiles_json: Dictionary, qty_scale: int, fails: Array) -> Pricing:
	var profs: Dictionary = {}
	for gid_v in _sorted_keys(profiles_json):
		var gid: String = String(gid_v)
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
			fails.append("merchant_advisor: Pricing.make_profile 失敗（%s）：%s" % [gid, Int128Math.take_error()])
			return null
		profs[gid] = p
	return Pricing.new(profs, qty_scale)


static func _make_intel(spec: Dictionary, pm: Pricing, fails: Array) -> TraderIntel.CityMarketIntel:
	var fields: Dictionary = spec.duplicate(true)
	fields["price_model"] = pm
	var r: Dictionary = TraderIntel.make_city_market_intel(fields)
	if not bool(r.get("ok", false)):
		fails.append("merchant_advisor: make_city_market_intel 失敗（%s）：%s" % [String(spec.get("city_id", "?")), String(r.get("error", ""))])
		return null
	return r["intel"]


static func run(g: Dictionary, extra_errors: Array) -> Dictionary:
	var t0_us: int = Time.get_ticks_usec()

	var real_cfg_r: Dictionary = MerchantAdvisor.make_config(g["real_config"])
	if not bool(real_cfg_r.get("ok", false)):
		extra_errors.append("merchant_advisor: real_config 建構失敗：%s" % String(real_cfg_r.get("error", "")))
		return {}
	var real_cfg: Dictionary = real_cfg_r["config"]

	var rel_cfg_r: Dictionary = MerchantAdvisor.make_config(g["relaxed_config"])
	if not bool(rel_cfg_r.get("ok", false)):
		extra_errors.append("merchant_advisor: relaxed_config 建構失敗：%s" % String(rel_cfg_r.get("error", "")))
		return {}
	var rel_cfg: Dictionary = rel_cfg_r["config"]

	for ic_v in (g["invalid_configs"] as Array):
		var ic: Dictionary = ic_v
		var bad_r: Dictionary = MerchantAdvisor.make_config(ic["raw"])
		if bool(bad_r.get("ok", false)):
			extra_errors.append("merchant_advisor: 非法設定 %s 應拒絕卻通過" % String(ic["name"]))

	var pool_specs: Array = g["intels_pool_list"]
	var qty_scale: int = int((pool_specs[0] as Dictionary).get("qty_scale", TEST_QTY_SCALE)) if not pool_specs.is_empty() else TEST_QTY_SCALE
	var pm: Pricing = _build_pricing(g["price_model"], qty_scale, extra_errors)
	if pm == null:
		return {}

	var pool_list: Array = []
	for sp_v in pool_specs:
		var it: TraderIntel.CityMarketIntel = _make_intel(sp_v as Dictionary, pm, extra_errors)
		if it == null:
			return {}
		pool_list.append(it)

	var extra_tight_list: Array = []
	var combined_by_city: Dictionary = {}
	for sp_v2 in (g["extra_tight_intels"] as Array):
		var it2: TraderIntel.CityMarketIntel = _make_intel(sp_v2 as Dictionary, pm, extra_errors)
		if it2 == null:
			return {}
		extra_tight_list.append(it2)
		combined_by_city[it2.city_id] = it2

	var flist_r: Dictionary = MerchantAdvisor.filter_fresh_external_intels(
		pool_list, TEST_OBSERVER_PORT, TEST_CURRENT_TICK, TEST_MAX_AGE_TICKS)
	if not bool(flist_r.get("ok", false)):
		extra_errors.append("merchant_advisor: filter_fresh_external_intels(list) 失敗")
		return {}
	var filtered: Dictionary = flist_r["intels"]
	for cid_v in filtered:
		combined_by_city[String(cid_v)] = filtered[cid_v]

	var dict_in: Dictionary = {}
	var d_idx: int = 0
	for pidx_v in (g["dict_input_indices"] as Array):
		dict_in["k_%d" % d_idx] = pool_list[int(pidx_v)]
		d_idx += 1
	var fdict_r: Dictionary = MerchantAdvisor.filter_fresh_external_intels(
		dict_in, TEST_OBSERVER_PORT, TEST_CURRENT_TICK, TEST_MAX_AGE_TICKS)
	if not bool(fdict_r.get("ok", false)):
		extra_errors.append("merchant_advisor: filter_fresh_external_intels(dict) 失敗")
		return {}
	var filtered_dict: Dictionary = fdict_r["intels"]

	var filter_list_keys: Array = _sorted_keys(filtered)
	var filter_dict_keys: Array = _sorted_keys(filtered_dict)
	var filtered_obs_ticks: Dictionary = {}
	for cid_v in filter_list_keys:
		var cid: String = String(cid_v)
		filtered_obs_ticks[cid] = (filtered[cid] as TraderIntel.CityMarketIntel).observed_tick

	var actual_views: Array = []
	var views_by_name: Dictionary = {}
	for vc_v in (g["view_cases"] as Array):
		var vc: Dictionary = vc_v
		var cname: String = String(vc["name"])
		var gid: String = String(vc["good_id"])
		var base_px: Array = _parse_bf(vc["base_price"])
		var cfg_use: Dictionary = rel_cfg if bool(vc["use_relaxed_cfg"]) else real_cfg
		var ext_subset: Dictionary = {}
		for cid_v in (vc["external_city_ids"] as Array):
			var cid: String = String(cid_v)
			if not combined_by_city.has(cid):
				extra_errors.append("merchant_advisor: 找不到外港快照 %s（%s）" % [cid, cname])
				return {}
			ext_subset[cid] = combined_by_city[cid]
		var ev: Dictionary = MerchantAdvisor.analyze_external_good_view(gid, base_px, ext_subset, cfg_use)
		views_by_name[cname] = ev
		actual_views.append({
			"name": cname,
			"good_id": gid,
			"base_price": _bf_pair(base_px),
			"use_relaxed_cfg": bool(vc["use_relaxed_cfg"]),
			"external_city_ids": _sorted_keys(ext_subset),
			"expected": _ext_view_to_json(ev),
		})

	var actual_quads: Array = []
	for qc_v in (g["quadrant_cases"] as Array):
		var qc: Dictionary = qc_v
		var vname: String = String(qc["view_case"])
		var res_q: String = MerchantAdvisor.classify_good_quadrant(
			int(qc["local_band"]),
			bool(qc["extreme_glut"]),
			bool(qc["severe_distress"]),
			bool(qc["local_tight_ok"]),
			views_by_name[vname] as Dictionary)
		actual_quads.append({
			"name": String(qc["name"]),
			"local_band": int(qc["local_band"]),
			"extreme_glut": bool(qc["extreme_glut"]),
			"severe_distress": bool(qc["severe_distress"]),
			"local_tight_ok": bool(qc["local_tight_ok"]),
			"view_case": vname,
			"expected_quadrant": res_q,
		})

	var actual_priorities: Array = []
	for pc_v in (g["priority_cases"] as Array):
		var pc: Dictionary = pc_v
		var avg_px: Array = _parse_bf(pc["avg_local_price"])
		var base_px2: Array = _parse_bf(pc["base_price"])
		var vname2: String = String(pc["view_case"])
		var sc: Array = MerchantAdvisor.compute_expansion_priority_score(
			avg_px, base_px2, views_by_name[vname2] as Dictionary, real_cfg)
		actual_priorities.append({
			"name": String(pc["name"]),
			"avg_local_price": _bf_pair(avg_px),
			"base_price": _bf_pair(base_px2),
			"view_case": vname2,
			"expected_score": _bf_pair(sc),
		})

	var elapsed_us: int = Time.get_ticks_usec() - t0_us
	var elapsed_ms_str: String = "%d.%03d" % [elapsed_us / USEC_PER_MSEC_HUNDREDTHS, elapsed_us % USEC_PER_MSEC_HUNDREDTHS]
	print("[M4C] merchant_advisor 總耗時: %s ms" % elapsed_ms_str)

	return {
		"schema_version": int(g["schema_version"]),
		"source_tag": String(g["source_tag"]),
		"price_model": g["price_model"],
		"real_config": _serialize_config(real_cfg),
		"relaxed_config": _serialize_config(rel_cfg),
		"invalid_configs": g["invalid_configs"],
		"intels_pool_list": g["intels_pool_list"],
		"extra_tight_intels": g["extra_tight_intels"],
		"dict_input_indices": g["dict_input_indices"],
		"filter_expected_from_list": filter_list_keys,
		"filter_expected_from_dict": filter_dict_keys,
		"filtered_observed_ticks": filtered_obs_ticks,
		"view_cases": actual_views,
		"quadrant_cases": actual_quads,
		"priority_cases": actual_priorities,
	}
