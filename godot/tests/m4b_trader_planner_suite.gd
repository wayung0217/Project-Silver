extends RefCounted
## M4B 批次一黃金檔重算：1:1 驗證 godot/core/shipping/trader_intel.gd 與 trader_route_planner.gd。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Market = preload("res://core/economy/market.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const TraderRoutePlanner = preload("res://core/shipping/trader_route_planner.gd")

const SCORE_TIE_SCALE: int = 1000
const ROUND_TWO: int = 2
const N_RANDOM_SHUFFLE_24: int = 24
const N_RANDOM_SHUFFLE_7: int = 7
const N_WEIGHTED_PICKS: int = 12


static func _bf_pair(bf: Array) -> Array:
	return [BigInt.to_text(bf[0]), BigInt.to_text(bf[1])]


static func _int_pair(pair: Array) -> PackedInt64Array:
	return IntFrac.make(int(pair[0]), int(pair[1]))


static func _sorted_keys(d: Dictionary) -> Array:
	var keys: Array = d.keys()
	keys.sort()
	return keys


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
			fails.append("Pricing.make_profile 失敗（%s）：%s" % [gid, Int128Math.take_error()])
			return null
		profs[gid] = p
	return Pricing.new(profs, qty_scale)


static func _intel_from_json(src: Dictionary, pm: Pricing, fails: Array) -> TraderIntel.CityMarketIntel:
	var fields: Dictionary = src.duplicate(true)
	fields["price_model"] = pm
	var r: Dictionary = TraderIntel.make_city_market_intel(fields)
	if not bool(r.get("ok", false)):
		fails.append("make_city_market_intel 失敗（%s）：%s" % [String(src.get("city_id", "?")), String(r.get("error", ""))])
		return null
	return r["intel"]


static func _intel_to_json(it: TraderIntel.CityMarketIntel) -> Dictionary:
	var bo_out: Dictionary = {}
	for gid_v in _sorted_keys(it.buy_orders_by_good):
		var gid: String = String(gid_v)
		var entries: Array = []
		for e in (it.buy_orders_by_good[gid] as Array):
			entries.append({
				"remaining_qty_raw": int(e["remaining_qty_raw"]),
				"effective_unit_price": _bf_pair(e["effective_unit_price"]),
			})
		bo_out[gid] = entries

	var dc_out: Dictionary = {}
	for gid_v in _sorted_keys(it.daily_consumption):
		var gid: String = String(gid_v)
		dc_out[gid] = _bf_pair(it.daily_consumption[gid])

	var spec_out: Array = _sorted_keys(it.specialty_goods)
	var stocks_out: Dictionary = {}
	for gid_v in _sorted_keys(it.stocks_by_good):
		var gid: String = String(gid_v)
		stocks_out[gid] = int(it.stocks_by_good[gid])

	var true_dc_out: Variant = null
	if it.true_daily_consumption != null:
		var m: Dictionary = {}
		var tdc: Dictionary = it.true_daily_consumption
		for gid_v in _sorted_keys(tdc):
			var gid: String = String(gid_v)
			m[gid] = _bf_pair(tdc[gid])
		true_dc_out = m

	var local_prod_out: Variant = null
	if it.local_daily_production != null:
		var m2: Dictionary = {}
		var lp: Dictionary = it.local_daily_production
		for gid_v in _sorted_keys(lp):
			var gid: String = String(gid_v)
			m2[gid] = _bf_pair(lp[gid])
		local_prod_out = m2

	var ws_out: Variant = null
	if it.active_workshop_counts_by_good != null:
		var m3: Dictionary = {}
		var wsc: Dictionary = it.active_workshop_counts_by_good
		for gid_v in _sorted_keys(wsc):
			var gid: String = String(gid_v)
			m3[gid] = int(wsc[gid])
		ws_out = m3

	return {
		"city_id": it.city_id,
		"qty_scale": it.qty_scale,
		"money_scale": it.money_scale,
		"observed_tick": it.observed_tick,
		"trade_tax_rate": _bf_pair(it.trade_tax_rate),
		"daily_consumption": dc_out,
		"specialty_goods": spec_out,
		"stocks_by_good": stocks_out,
		"buy_orders_by_good": bo_out,
		"true_daily_consumption": true_dc_out,
		"local_daily_production": local_prod_out,
		"total_population": it.total_population,
		"active_workshop_counts_by_good": ws_out,
		"is_unknown_fallback": it.is_unknown_fallback,
	}


static func _plan_to_json(p: Dictionary) -> Dictionary:
	return {
		"origin_port_id": p["origin_port_id"],
		"destination_port_id": p["destination_port_id"],
		"travel_ticks": int(p["travel_ticks"]),
		"buy_quantities": p["buy_quantities"],
		"expected_new_buy_cost_raw": int(p["expected_new_buy_cost_raw"]),
		"expected_new_profit_raw": int(p["expected_new_profit_raw"]),
		"expected_leftover_gain_raw": int(p["expected_leftover_gain_raw"]),
		"expected_net_profit_raw": int(p["expected_net_profit_raw"]),
		"score_per_tick": _bf_pair(p["score_per_tick"]),
		"qualifies": bool(p["qualifies"]),
		"quick_rejects": int(p["quick_rejects"]),
		"dest_leftover_sold": p["dest_leftover_sold"],
		"expected_leftover_sell_net_raw": int(p["expected_leftover_sell_net_raw"]),
		"expected_lighterage_fee_raw": int(p["expected_lighterage_fee_raw"]),
		"expected_lighterage_extra_ticks": int(p["expected_lighterage_extra_ticks"]),
	}


static func _serialize_config(cfg: Dictionary) -> Dictionary:
	var fex: Variant = cfg.get("fleet_expansion", null)
	var fex_out: Variant = null
	if fex is Dictionary:
		var fd: Dictionary = fex
		var costs: Dictionary = {}
		var src_costs: Dictionary = fd["ship_purchase_cost_by_type"]
		for st_v in _sorted_keys(src_costs):
			costs[String(st_v)] = _bf_pair(src_costs[st_v])
		fex_out = {
			"enabled": bool(fd["enabled"]),
			"review_interval_days": int(fd["review_interval_days"]),
			"min_recent_trade_load_ratio": _bf_pair(fd["min_recent_trade_load_ratio"]),
			"max_ships_per_fleet": int(fd["max_ships_per_fleet"]),
			"cash_reserve_after_purchase": _bf_pair(fd["cash_reserve_after_purchase"]),
			"ship_purchase_cost_by_type": costs,
			"max_new_ships_per_trader_per_review": int(fd["max_new_ships_per_trader_per_review"]),
			"min_trips_since_last_expansion": int(fd["min_trips_since_last_expansion"]),
			"working_capital_per_existing_ship": _bf_pair(fd["working_capital_per_existing_ship"]),
			"require_retained_earnings_only": bool(fd["require_retained_earnings_only"]),
			"require_positive_recent_operating_profit": bool(fd["require_positive_recent_operating_profit"]),
		}
	return {
		"min_dispatch_profit": _bf_pair(cfg["min_dispatch_profit"]),
		"min_dispatch_roi": _bf_pair(cfg["min_dispatch_roi"]),
		"idle_recheck_ticks": int(cfg["idle_recheck_ticks"]),
		"hop_discount_step": _bf_pair(cfg["hop_discount_step"]),
		"min_discount_floor_ratio": _bf_pair(cfg["min_discount_floor_ratio"]),
		"max_cargo_hops": int(cfg["max_cargo_hops"]),
		"max_cargo_hold_ticks": int(cfg["max_cargo_hold_ticks"]),
		"initial_stagger_max_ticks": int(cfg["initial_stagger_max_ticks"]),
		"initial_stagger_seed": int(cfg["initial_stagger_seed"]),
		"include_port_stay_in_score": bool(cfg["include_port_stay_in_score"]),
		"compare_empty_reposition_against_local": bool(cfg["compare_empty_reposition_against_local"]),
		"in_transit_cargo_discount_ratio": _bf_pair(cfg["in_transit_cargo_discount_ratio"]),
		"planned_return_reservation_ratio": _bf_pair(cfg["planned_return_reservation_ratio"]),
		"home_port_return_priority_multiplier": _bf_pair(cfg["home_port_return_priority_multiplier"]),
		"home_port_max_away_hops": int(cfg["home_port_max_away_hops"]),
		"allow_reposition_piggyback_cargo": bool(cfg["allow_reposition_piggyback_cargo"]),
		"empty_reposition_vs_local_min_ratio": _bf_pair(cfg["empty_reposition_vs_local_min_ratio"]),
		"reposition_origin_reservation_ratio": _bf_pair(cfg["reposition_origin_reservation_ratio"]),
		"voyage_consumption_projection_ratio": _bf_pair(cfg["voyage_consumption_projection_ratio"]),
		"same_owner_reservation_only": bool(cfg["same_owner_reservation_only"]),
		"enable_freshness_risk_discount": bool(cfg["enable_freshness_risk_discount"]),
		"freshness_discount_horizon_days": int(cfg["freshness_discount_horizon_days"]),
		"freshness_min_confidence_ratio": _bf_pair(cfg["freshness_min_confidence_ratio"]),
		"enable_top_k_route_dispersion": bool(cfg["enable_top_k_route_dispersion"]),
		"dispersion_top_k": int(cfg["dispersion_top_k"]),
		"dispersion_score_min_ratio": _bf_pair(cfg["dispersion_score_min_ratio"]),
		"enable_home_port_preventive_restock": bool(cfg["enable_home_port_preventive_restock"]),
		"preventive_restock_low_stock_days": _bf_pair(cfg["preventive_restock_low_stock_days"]),
		"preventive_restock_priority_multiplier": _bf_pair(cfg["preventive_restock_priority_multiplier"]),
		"preventive_restock_good_ids": _sorted_keys(cfg["preventive_restock_good_ids"]),
		"fleet_expansion": fex_out,
	}


static func _round_space_micro(sp_bf: Array) -> int:
	var scaled_bf: Array = BigFrac.mul(sp_bf, BigFrac.from_int(TraderRoutePlanner.SCREEN_SPACE_SCALE))
	var q: int = BigFrac.round_half_to_even_int(scaled_bf)
	return maxi(1, q)


# ---------------------------------------------------------------- 段落 1：設定驗證與純整數 PRNG

static func _run_section1(sec: Dictionary, fails: Array) -> Dictionary:
	var valid_r: Dictionary = TraderIntel.make_trader_ai_config(sec["valid_config_fields"])
	if not bool(valid_r.get("ok", false)):
		fails.append("valid_config_fields 建立失敗：%s" % String(valid_r.get("error", "")))
		return {}
	var valid_out: Dictionary = _serialize_config(valid_r["config"])

	var exp_bad_out: Array = []
	for item in (sec["exp_bad_cases"] as Array):
		var r: Dictionary = TraderIntel.make_fleet_expansion_config(item["fields"])
		Int128Math.clear_error()
		exp_bad_out.append({
			"fields": item["fields"].duplicate(true),
			"error": "OK" if bool(r.get("ok", false)) else String(r.get("error", "")),
		})

	var cfg_bad_out: Array = []
	for item in (sec["cfg_bad_cases"] as Array):
		var r2: Dictionary = TraderIntel.make_trader_ai_config(item["fields"])
		Int128Math.clear_error()
		cfg_bad_out.append({
			"fields": item["fields"].duplicate(true),
			"error": "OK" if bool(r2.get("ok", false)) else String(r2.get("error", "")),
		})

	var seed_strings: Array = sec["seed_strings"]
	var hashes: Array = []
	for s in seed_strings:
		hashes.append(TraderIntel.hash_seed_u62(String(s)))

	var rng1: Dictionary = TraderIntel.make_rng(42)
	var arr24: Array = []
	for i in range(N_RANDOM_SHUFFLE_24):
		arr24.append(i)
	TraderIntel.rng_shuffle_inplace(rng1, arr24)

	var rng_neg: Dictionary = TraderIntel.make_rng(-1)
	var arr7: Array = []
	for i in range(N_RANDOM_SHUFFLE_7):
		arr7.append(i)
	TraderIntel.rng_shuffle_inplace(rng_neg, arr7)

	var scores_bf: Array = []
	for p in (sec["weighted_scores"] as Array):
		scores_bf.append(BigFrac.from_text_pair(p))
	var eligible: Array = sec["weighted_eligible"]
	var rng_pick: Dictionary = TraderIntel.make_rng(TraderIntel.hash_seed_u62(String(seed_strings[0])))
	var picks: Array = []
	for _k in range(N_WEIGHTED_PICKS):
		picks.append(TraderIntel.pick_weighted_index_bigfrac(rng_pick, scores_bf, eligible))

	return {
		"valid_config_fields": valid_out,
		"exp_bad_cases": exp_bad_out,
		"cfg_bad_cases": cfg_bad_out,
		"seed_strings": seed_strings,
		"hash_u62": hashes,
		"shuffle_42_n24": arr24,
		"shuffle_neg1_n7": arr7,
		"weighted_scores": sec["weighted_scores"],
		"weighted_eligible": eligible,
		"weighted_picks": picks,
	}


# ---------------------------------------------------------------- 段落 2：CityMarketIntel 與 M3B 橋接

static func _run_section2(sec: Dictionary, qty_scale: int, money_scale: int, fails: Array) -> Dictionary:
	var pm: Pricing = _build_pricing(sec["profiles"], qty_scale, fails)
	var intel: TraderIntel.CityMarketIntel = _intel_from_json(sec["intel"], pm, fails)
	if intel == null:
		return {}

	var spot_prices: Dictionary = {}
	var drawdowns: Dictionary = {}
	for gid in ["rice", "silk", "iron"]:
		spot_prices[gid] = _bf_pair(intel.current_price_big(gid))
		drawdowns[gid] = _bf_pair(intel.net_daily_drawdown_of(gid))

	var buy_quotes: Dictionary = {}
	for spec in [["rice", 10], ["silk", 4], ["iron", 5]]:
		var gid: String = String(spec[0])
		var q_w: int = int(spec[1])
		var bq: Dictionary = intel.quote_buy_total(gid, q_w * qty_scale)
		if not bool(bq.get("ok", false)):
			fails.append("quote_buy_total 失敗：%s" % gid)
			return {}
		buy_quotes[gid] = [int(bq["trade_amount_raw"]), int(bq["tax_amount_raw"]), int(bq["total_cost_raw"])]

	var sell_quotes: Dictionary = {}
	for spec in [["rice", 12, 0], ["rice", 8, 20], ["silk", 5, 0], ["iron", 5, 0]]:
		var gid: String = String(spec[0])
		var q_w: int = int(spec[1])
		var off_w: int = int(spec[2])
		var sq: Dictionary = intel.quote_sell_net(gid, q_w * qty_scale, off_w * qty_scale)
		if not bool(sq.get("ok", false)):
			fails.append("quote_sell_net 失敗：%s" % gid)
			return {}
		sell_quotes["%s_%d_%d" % [gid, q_w, off_w]] = [
			int(sq["trade_amount_raw"]),
			int(sq["tax_amount_raw"]),
			int(sq["net_proceeds_raw"]),
		]

	var consumed_intel: TraderIntel.CityMarketIntel = intel.with_consumed_self_sale({
		"rice": 7 * qty_scale,
		"iron": 2 * qty_scale,
	})

	var snap_r: Dictionary = intel.to_advisor_port_snapshot()
	if not bool(snap_r.get("ok", false)):
		fails.append("to_advisor_port_snapshot 失敗：%s" % String(snap_r.get("error", "")))
		return {}
	var snap: Dictionary = snap_r["intel"]
	if String(snap.get("city_id", "")) != intel.city_id:
		fails.append("to_advisor_port_snapshot city_id 不符")
	if not BigFrac.eq(snap.get("trade_tax_rate", []), intel.trade_tax_rate):
		fails.append("to_advisor_port_snapshot trade_tax_rate 不符")

	var tradable_arr: Array = []
	var net_dd_map: Dictionary = {}
	for gid in intel.list_tradable_goods():
		tradable_arr.append(gid)
		net_dd_map[gid] = _bf_pair(intel.net_daily_drawdown_of(gid))
	var advisor_snap_check: Dictionary = {
		"tradable_goods": tradable_arr,
		"net_drawdown": net_dd_map,
		"k_buy": _bf_pair(intel.k_buy),
		"k_sell": _bf_pair(intel.k_sell),
	}

	# Live capture_live_city_intel 驗證（經真實 Market + Warehouse + PortBuyOrderBook）
	var lc_sec: Dictionary = sec["live_capture"]
	var led: Ledger = Ledger.new(money_scale, false)
	var c_idx: int = led.register_account(Ledger.AccountType.CITY, "naha", 500000)
	var t_idx: int = led.register_account(Ledger.AccountType.CITY_TREASURY, "naha_treasury", 200000)
	var g_idx: int = led.register_account(Ledger.AccountType.GOV, "ming", 100000)
	var lord_ref: Array = ["city_lord", "naha_lord"]
	var city_ref: Array = ["city", "naha"]
	led.register_account(Ledger.AccountType.CITY_LORD, "naha_lord", 300000)

	var wh: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, "naha", "naha", qty_scale, money_scale)
	var init_stocks: Dictionary = lc_sec["stocks_init"]
	wh.initialize_cold_start("rice", int(init_stocks["rice"]), 35 * 10 * money_scale)
	wh.initialize_cold_start("silk", int(init_stocks["silk"]), 2 * 80 * money_scale)

	var dc_if: Dictionary = {}
	for gid_v in (lc_sec["daily_cons"] as Dictionary):
		var pair: Array = lc_sec["daily_cons"][gid_v]
		dc_if[String(gid_v)] = IntFrac.make(int(pair[0]), int(pair[1]))
	var mkt: Market = Market.create(
		"naha", led, c_idx, t_idx, g_idx, wh, pm,
		IntFrac.make(1, 20), dc_if, {"silk": true}, null, IntFrac.zero())
	var book_res: Variant = BuyOrders.create("naha", qty_scale)
	if book_res == null:
		fails.append("BuyOrders.create 失敗")
		return {}
	var book: BuyOrders = book_res
	var o1: Dictionary = book.create_order(
		lord_ref, BuyOrders.PURPOSE_CONSTRUCTION, "prj_naha_1", "silk",
		5 * qty_scale, IntFrac.make(110, 1), 0, 1)
	var o2: Dictionary = book.create_order(
		city_ref, BuyOrders.PURPOSE_SHIPBUILDING, "sb_naha_1", "rice",
		12 * qty_scale, IntFrac.make(14, 1), 2, 1, null, null, IntFrac.make(21, 20))
	if o1.is_empty() or o2.is_empty():
		fails.append("BuyOrders.create_order 失敗")
		return {}

	var world_ctx: Dictionary = {
		"config": {"qty_scale": qty_scale, "money_scale": money_scale},
		"cities": {
			"naha": {
				"city_id": "naha",
				"market": mkt,
				"city_warehouse": wh,
				"buy_order_book": book,
				"tracked_goods": ["rice", "silk", "iron"],
				"active_daily_production_by_good": {"rice": ["3", "2"]},
				"active_workshop_counts_by_good": {"rice": 1},
				"total_population": 6400,
			},
		},
	}
	var live_r: Dictionary = TraderIntel.capture_live_city_intel(world_ctx, "naha", 72, true)
	if not bool(live_r.get("ok", false)):
		fails.append("capture_live_city_intel 失敗：%s" % String(live_r.get("error", "")))
		return {}
	var rt_provider := TraderIntel.RealtimeMarketIntelProvider.new()
	var rt_r: Dictionary = rt_provider.get_city_intel(world_ctx, "naha", "quanzhou", 72)
	if not bool(rt_r.get("ok", false)):
		fails.append("RealtimeMarketIntelProvider.get_city_intel 失敗")
		return {}
	var live_json: Dictionary = _intel_to_json(live_r["intel"])
	var rt_json: Dictionary = _intel_to_json(rt_r["intel"])
	if live_json != rt_json:
		fails.append("capture_live_city_intel 與 RealtimeMarketIntelProvider 不一致")

	return {
		"profiles": sec["profiles"],
		"intel": _intel_to_json(intel),
		"spot_prices": spot_prices,
		"drawdowns": drawdowns,
		"buy_quotes": buy_quotes,
		"sell_quotes": sell_quotes,
		"consumed_intel": _intel_to_json(consumed_intel),
		"advisor_snap_check": advisor_snap_check,
		"live_capture": {
			"daily_cons": lc_sec["daily_cons"],
			"stocks_init": init_stocks,
			"expected": live_json,
		},
	}


# ---------------------------------------------------------------- 段落 3：252-bit 水位填充與邊際線段

static func _run_section3(sec: Dictionary, qty_scale: int, money_scale: int, fails: Array) -> Dictionary:
	var pm: Pricing = _build_pricing(sec["profiles"], qty_scale, fails)
	var intel_a: TraderIntel.CityMarketIntel = _intel_from_json(sec["origin"], pm, fails)
	var intel_b: TraderIntel.CityMarketIntel = _intel_from_json(sec["dest"], pm, fails)
	if intel_a == null or intel_b == null:
		return {}

	var unit_spaces: Dictionary = sec["unit_spaces"]
	var rem_space: Array = BigFrac.from_text_pair(sec["remaining_space"])
	var segs_by_good: Dictionary = {}
	var segs_json: Dictionary = {}
	var rejected_flags: Dictionary = {}
	var max_bits: int = 0

	for gid_v in _sorted_keys(unit_spaces):
		var gid: String = String(gid_v)
		var u_sp: Array = BigFrac.from_text_pair(unit_spaces[gid])
		var max_q: Array = BigFrac.div(rem_space, u_sp)
		var seg_r: Dictionary = TraderRoutePlanner.build_good_marginal_segments(
			intel_a, intel_b, gid, 0, max_q, u_sp)
		if not bool(seg_r.get("ok", false)):
			fails.append("build_good_marginal_segments 失敗（%s）：%s" % [gid, String(seg_r.get("error", ""))])
			return {}
		rejected_flags[gid] = bool(seg_r["was_quick_rejected"])
		var segs: Array = seg_r["segments"]
		if not segs.is_empty():
			segs_by_good[gid] = segs
			var row_list: Array = []
			for s in segs:
				row_list.append([
					String(s[0]),
					_bf_pair(s[1]),
					_bf_pair(s[2]),
					_bf_pair(s[3]),
					_bf_pair(s[4]),
				])
				for bi in range(1, 5):
					var vbf: Array = s[bi]
					max_bits = maxi(max_bits, BigInt.bit_length(vbf[0]))
					max_bits = maxi(max_bits, BigInt.bit_length(vbf[1]))
			segs_json[gid] = row_list

	var active_keys: Array = _sorted_keys(segs_by_good)
	var active_goods: PackedStringArray = PackedStringArray(active_keys)
	var wf_res: Dictionary = TraderRoutePlanner.waterfill_space_trajectory(
		active_goods, segs_by_good, rem_space)
	var alloc: Dictionary = wf_res["alloc"]
	var snaps: Array = wf_res["snapshots"]

	var alloc_json: Dictionary = {}
	for gid in active_goods:
		var val: Array = alloc[gid]
		max_bits = maxi(max_bits, BigInt.bit_length(val[0]))
		max_bits = maxi(max_bits, BigInt.bit_length(val[1]))
		alloc_json[gid] = _bf_pair(val)

	var snaps_json: Array = []
	for sn in snaps:
		var sn_out: Dictionary = {}
		for gid in active_goods:
			var val2: Array = sn[gid]
			max_bits = maxi(max_bits, BigInt.bit_length(val2[0]))
			max_bits = maxi(max_bits, BigInt.bit_length(val2[1]))
			sn_out[gid] = _bf_pair(val2)
		snaps_json.append(sn_out)

	var s_tea50: Dictionary = TraderRoutePlanner.max_sell_qty_for_intel(
		intel_b, "tea", BigFrac.from_int(50), 30 * qty_scale)
	var s_tea200: Dictionary = TraderRoutePlanner.max_sell_qty_for_intel(
		intel_b, "tea", BigFrac.from_int(200), 30 * qty_scale)
	var s_spice: Dictionary = TraderRoutePlanner.max_sell_qty_for_intel(
		intel_b, "spice", BigFrac.from_int(1), 25 * qty_scale)
	var b_tea: Dictionary = TraderRoutePlanner.max_affordable_buy_qty_for_intel(
		intel_a, "tea", 40 * qty_scale, 1500 * money_scale)
	var b_porc: Dictionary = TraderRoutePlanner.max_affordable_buy_qty_for_intel(
		intel_a, "porcelain", 30 * qty_scale, 2000 * money_scale)

	return {
		"profiles": sec["profiles"],
		"origin": sec["origin"],
		"dest": sec["dest"],
		"unit_spaces": unit_spaces,
		"remaining_space": sec["remaining_space"],
		"max_observed_bits": max_bits,
		"rejected_flags": rejected_flags,
		"segments_by_good": segs_json,
		"waterfill_alloc": alloc_json,
		"waterfill_snapshots": snaps_json,
		"max_sell_tests": {
			"tea_min50": int(s_tea50["qty_raw"]),
			"tea_min200": int(s_tea200["qty_raw"]),
			"spice_floor": int(s_spice["qty_raw"]),
		},
		"max_buy_tests": {
			"tea_budget_1500": int(b_tea["qty_raw"]),
			"porcelain_budget_2000": int(b_porc["qty_raw"]),
		},
	}


# ---------------------------------------------------------------- 段落 4：plan_trade_route 邊界矩陣

static func _run_section4(sec: Dictionary, qty_scale: int, fails: Array) -> Dictionary:
	var pm: Pricing = _build_pricing(sec["profiles"], qty_scale, fails)
	var intel_a: TraderIntel.CityMarketIntel = _intel_from_json(sec["origin"], pm, fails)
	var intel_b: TraderIntel.CityMarketIntel = _intel_from_json(sec["dest"], pm, fails)
	if intel_a == null or intel_b == null:
		return {}

	var unit_spaces_raw: Dictionary = sec["unit_spaces"]
	var unit_spaces: Dictionary = {}
	for gid_v in unit_spaces_raw:
		unit_spaces[String(gid_v)] = BigFrac.from_text_pair(unit_spaces_raw[gid_v])

	var cases_out: Array = []
	for c in (sec["cases"] as Array):
		var cfg_r: Dictionary = TraderIntel.make_trader_ai_config({
			"min_dispatch_profit": c["min_dispatch_profit"],
			"min_dispatch_roi": c["min_dispatch_roi"],
			"idle_recheck_ticks": 6,
			"hop_discount_step": ["1", "10"],
			"min_discount_floor_ratio": ["3", "5"],
			"max_cargo_hops": 3,
			"max_cargo_hold_ticks": 96,
			"include_port_stay_in_score": true,
			"voyage_consumption_projection_ratio": ["1", "2"],
		})
		if not bool(cfg_r.get("ok", false)):
			fails.append("section4 config 失敗（%s）" % String(c["name"]))
			return {}
		var lo_src: Dictionary = c["leftover_goods"]
		var lo_arg: Variant = null if lo_src.is_empty() else lo_src
		var plan_r: Dictionary = TraderRoutePlanner.plan_trade_route({
			"origin_intel": intel_a,
			"dest_intel": intel_b,
			"travel_ticks": int(c["travel_ticks"]),
			"remaining_cargo_space": c["remaining_cargo_space"],
			"available_cash_raw": int(c["available_cash_raw"]),
			"unlimited_cash": bool(c["unlimited_cash"]),
			"per_good_spaces": unit_spaces,
			"default_good_cargo_space": BigFrac.one(),
			"leftover_goods": lo_arg,
			"config": cfg_r["config"],
			"port_min_stay_ticks": int(c["port_min_stay_ticks"]),
			"ticks_per_day": 24,
			"dest_lighterage_extra_ticks": int(c["dest_lighterage_extra_ticks"]),
			"dest_lighterage_fee_raw": int(c["dest_lighterage_fee_raw"]),
		})
		if not bool(plan_r.get("ok", false)):
			fails.append("plan_trade_route 失敗（%s）：%s" % [String(c["name"]), String(plan_r.get("error", ""))])
			return {}
		var co: Dictionary = c.duplicate(true)
		co["expected"] = _plan_to_json(plan_r["plan"])
		cases_out.append(co)

	return {
		"profiles": sec["profiles"],
		"unit_spaces": sec["unit_spaces"],
		"origin": sec["origin"],
		"dest": sec["dest"],
		"cases": cases_out,
	}


# ---------------------------------------------------------------- 段落 5：在途投射、防扎堆與緊急缺口

static func _run_section5(sec: Dictionary, qty_scale: int, money_scale: int, fails: Array) -> Dictionary:
	var pm: Pricing = _build_pricing(sec["profiles"], qty_scale, fails)
	var raw_json: Dictionary = sec["raw_intels"]
	var raw_map: Dictionary = {}
	for cid_v in raw_json:
		var cid: String = String(cid_v)
		raw_map[cid] = _intel_from_json(raw_json[cid], pm, fails)
	var intel_b: TraderIntel.CityMarketIntel = raw_map["naha"]

	var cloned: TraderIntel.CityMarketIntel = TraderRoutePlanner.clone_intel_with_stock_deltas(
		intel_b, {"rice": -70 * qty_scale, "silk": 5 * qty_scale})
	var proj_v: TraderIntel.CityMarketIntel = TraderRoutePlanner.project_dest_intel_for_voyage(
		intel_b, 48, 24, BigFrac.make_ints(3, 4))

	var urgent_rice_d0: bool = TraderRoutePlanner.has_urgent_band_at_dest(intel_b, ["rice"], BigFrac.zero())
	var urgent_rice_d2: bool = TraderRoutePlanner.has_urgent_band_at_dest(intel_b, ["rice"], BigFrac.from_int(2))
	var urgent_silk_d0: bool = TraderRoutePlanner.has_urgent_band_at_dest(intel_b, ["silk"], BigFrac.zero())

	var chart_res: Dictionary = SeaChart.create_from_spec(
		[["quanzhou", SeaChart.NODE_PORT], ["naha", SeaChart.NODE_PORT], ["anping", SeaChart.NODE_PORT]],
		[
			["quanzhou", "naha", "12", false, null],
			["naha", "anping", "12", false, null],
			["quanzhou", "anping", "10", false, null],
		])
	if not bool(chart_res.get("ok", false)):
		fails.append("section5 SeaChart 建立失敗")
		return {}
	var chart: SeaChart = chart_res["chart"]
	var st_r: Dictionary = Fleet.make_ship_type({
		"ship_type_id": "niaochuan",
		"cargo_capacity": "80",
		"speed_cells_per_tick": [1, 2],
		"min_crew": 10,
		"standard_crew": 10,
		"crew_wage_per_day": "2",
		"draft_class": Fleet.DRAFT_SHALLOW,
	})
	if not bool(st_r.get("ok", false)):
		fails.append("section5 ShipType 建立失敗：%s" % String(st_r.get("error", "")))
		return {}
	var st: Dictionary = st_r["ship_type"]

	var reg: Fleet.FleetRegistry = Fleet.FleetRegistry.new(qty_scale, money_scale)
	var t1_ref: Array = ["trader", "t1"]
	var t2_ref: Array = ["trader", "t2"]
	var p1_ref: Array = ["player", "p1"]
	var s_self: Dictionary = Fleet.make_ship("sh_self", st)["ship"]
	var s_tr: Dictionary = Fleet.make_ship("sh_tr", st)["ship"]
	var s_ret: Dictionary = Fleet.make_ship("sh_ret", st)["ship"]
	var s_repo: Dictionary = Fleet.make_ship("sh_repo", st)["ship"]
	var s_pl: Dictionary = Fleet.make_ship("sh_pl", st)["ship"]

	var fl_self: Fleet.FleetInstance = reg.create_fleet("fl_self", 0, t1_ref, "quanzhou", [s_self], chart)["fleet"]
	var fl_tr: Fleet.FleetInstance = reg.create_fleet("fl_transit", 1, t2_ref, "quanzhou", [s_tr], chart)["fleet"]
	var fl_ret: Fleet.FleetInstance = reg.create_fleet("fl_ret", 0, t1_ref, "naha", [s_ret], chart)["fleet"]
	var fl_repo: Fleet.FleetInstance = reg.create_fleet("fl_repo", 1, t2_ref, "anping", [s_repo], chart)["fleet"]
	var fl_pl: Fleet.FleetInstance = reg.create_fleet("fl_player", 2, p1_ref, "quanzhou", [s_pl], chart)["fleet"]

	fl_tr.cargo_hold.deposit_with_total_cost("rice", 20 * qty_scale, 200 * money_scale, 50)
	fl_pl.cargo_hold.deposit_with_total_cost("rice", 30 * qty_scale, 300 * money_scale, 50)

	var route_qn: Dictionary = chart.shortest_route("quanzhou", "naha")["route"]
	var v_tr: Dictionary = SeaChart.voyage_start(route_qn, 50, IntFrac.make(1, 2), 1)
	var v_pl: Dictionary = SeaChart.voyage_start(route_qn, 50, IntFrac.make(1, 2), 1)
	fl_tr.start_voyage(v_tr["state"])
	fl_pl.start_voyage(v_pl["state"])

	var fleets: Array = [fl_self, fl_tr, fl_ret, fl_repo, fl_pl]
	var planned_returns: Dictionary = {
		"fl_ret": ["quanzhou", "naha", {"silk": 10 * qty_scale}],
	}
	var planned_repos: Dictionary = {
		"fl_repo": ["naha", "anping", {"rice": 25 * qty_scale}],
	}

	var proj_all: Dictionary = _eval_proj_case(fleets, raw_map, planned_returns, planned_repos, t1_ref, false, fails)
	var proj_same: Dictionary = _eval_proj_case(fleets, raw_map, planned_returns, planned_repos, t1_ref, true, fails)

	return {
		"profiles": sec["profiles"],
		"raw_intels": sec["raw_intels"],
		"cloned_rice_silk": [cloned.stock_of("rice"), cloned.stock_of("silk")],
		"proj_voyage_rice_silk": [proj_v.stock_of("rice"), proj_v.stock_of("silk")],
		"urgent_b_rice_d0": urgent_rice_d0,
		"urgent_b_rice_d2": urgent_rice_d2,
		"urgent_b_silk_d0": urgent_silk_d0,
		"proj_all_owners": proj_all,
		"proj_same_owner": proj_same,
	}


static func _eval_proj_case(
		fleets: Array,
		raw_map: Dictionary,
		planned_returns: Dictionary,
		planned_repos: Dictionary,
		owner_ref: Array,
		same_owner: bool,
		fails: Array) -> Dictionary:
	var cfg_r: Dictionary = TraderIntel.make_trader_ai_config({
		"min_dispatch_profit": "50",
		"min_dispatch_roi": ["1", "20"],
		"idle_recheck_ticks": 6,
		"hop_discount_step": ["1", "10"],
		"min_discount_floor_ratio": ["3", "5"],
		"max_cargo_hops": 3,
		"max_cargo_hold_ticks": 96,
		"in_transit_cargo_discount_ratio": ["1", "2"],
		"planned_return_reservation_ratio": ["2", "5"],
		"reposition_origin_reservation_ratio": ["3", "5"],
		"same_owner_reservation_only": same_owner,
	})
	if not bool(cfg_r.get("ok", false)):
		fails.append("section5 config 失敗")
		return {}
	var maps: Dictionary = TraderRoutePlanner.build_projected_intel_maps(
		fleets, raw_map, "fl_self", cfg_r["config"], planned_returns, planned_repos, owner_ref)
	var sm: Dictionary = maps["sell_intel"]
	var fbm: Dictionary = maps["future_buy_intel"]
	var sell_out: Dictionary = {}
	var fbuy_out: Dictionary = {}
	for cid_v in _sorted_keys(sm):
		var cid: String = String(cid_v)
		var it_s: TraderIntel.CityMarketIntel = sm[cid]
		var it_f: TraderIntel.CityMarketIntel = fbm[cid]
		sell_out[cid] = {"rice": it_s.stock_of("rice"), "silk": it_s.stock_of("silk")}
		fbuy_out[cid] = {"rice": it_f.stock_of("rice"), "silk": it_f.stock_of("silk")}
	return {
		"sell_stocks": sell_out,
		"future_buy_stocks": fbuy_out,
	}


# ---------------------------------------------------------------- 段落 6：實盤 16 城精確 32 組 ＋ 純 int64 快篩 240 組

static func _rank_row_better(a: Array, b: Array) -> bool:
	var sa: int = int(a[0])
	var sb: int = int(b[0])
	if sa != sb:
		return sa > sb
	var na: int = int(a[2])
	var nb: int = int(b[2])
	if na != nb:
		return na > nb
	return String(a[1]) < String(b[1])


static func _sort_ranked_rows(rows: Array) -> void:
	for i in range(1, rows.size()):
		var cur: Array = rows[i]
		var j: int = i - 1
		while j >= 0 and _rank_row_better(cur, rows[j]):
			rows[j + 1] = rows[j]
			j -= 1
		rows[j + 1] = cur


static func _run_section6(sec: Dictionary, fails: Array) -> Dictionary:
	var qty_scale: int = int(sec["qty_scale"])
	var tpd: int = int(sec["ticks_per_day"])
	var min_stay: int = int(sec["port_min_stay_ticks"])
	var pm: Pricing = _build_pricing(sec["profiles"], qty_scale, fails)
	var cfg_r: Dictionary = TraderIntel.make_trader_ai_config(sec["config"])
	if not bool(cfg_r.get("ok", false)):
		fails.append("section6 config 失敗：%s" % String(cfg_r.get("error", "")))
		return {}
	var cfg: Dictionary = cfg_r["config"]

	var intels_json: Dictionary = sec["intels"]
	var intels: Dictionary = {}
	var city_ids: Array = sec["city_ids"]
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		intels[cid] = _intel_from_json(intels_json[cid], pm, fails)

	var per_good_raw: Dictionary = sec["per_good_cargo_spaces"]
	var per_good_bf: Dictionary = {}
	var per_good_micro: Dictionary = {}
	for gid_v in per_good_raw:
		var gid: String = String(gid_v)
		var bf: Array = BigFrac.from_text_pair(per_good_raw[gid])
		per_good_bf[gid] = bf
		per_good_micro[gid] = _round_space_micro(bf)
	var def_sp_bf: Array = BigFrac.from_text_pair(sec["default_good_cargo_space"])
	var def_sp_micro: int = _round_space_micro(def_sp_bf)

	var exact_out: Array = []
	for ec in (sec["exact_cases"] as Array):
		var orig: String = String(ec["origin"])
		var dest: String = String(ec["dest"])
		var lo_src: Dictionary = ec["leftover_goods"]
		var lo_arg: Variant = null if lo_src.is_empty() else lo_src
		var plan_r: Dictionary = TraderRoutePlanner.plan_trade_route({
			"origin_intel": intels[orig],
			"dest_intel": intels[dest],
			"travel_ticks": int(ec["travel_ticks"]),
			"remaining_cargo_space": ec["remaining_cargo_space"],
			"available_cash_raw": int(ec["available_cash_raw"]),
			"unlimited_cash": bool(ec["unlimited_cash"]),
			"per_good_spaces": per_good_bf,
			"default_good_cargo_space": def_sp_bf,
			"leftover_goods": lo_arg,
			"config": cfg,
			"port_min_stay_ticks": min_stay,
			"ticks_per_day": tpd,
			"dest_lighterage_extra_ticks": int(ec["dest_lighterage_extra_ticks"]),
			"dest_lighterage_fee_raw": int(ec["dest_lighterage_fee_raw"]),
		})
		if not bool(plan_r.get("ok", false)):
			fails.append("section6 exact %s->%s 失敗：%s" % [orig, dest, String(plan_r.get("error", ""))])
			return {}
		var row: Dictionary = ec.duplicate(true)
		row["expected"] = _plan_to_json(plan_r["plan"])
		exact_out.append(row)

	var cap_bf: Array = BigFrac.from_text_pair(sec["fast_screen_space"])
	var screen_space_micro: int = BigFrac.floor_int(
		BigFrac.mul(cap_bf, BigFrac.from_int(TraderRoutePlanner.SCREEN_SPACE_SCALE)))
	var screen_cash_raw: int = int(sec["fast_screen_cash_raw"])
	var proj_ratio: Array = cfg["voyage_consumption_projection_ratio"]
	var has_proj: bool = BigFrac.sign_of(proj_ratio) > 0
	var include_stay: bool = bool(cfg["include_port_stay_in_score"])
	var tt_map: Dictionary = sec["travel_ticks_by_pair"]

	var top3_out: Dictionary = {}
	var all_rows_out: Dictionary = {}
	for orig_v in city_ids:
		var orig: String = String(orig_v)
		var orig_rows: Dictionary = {}
		var ranked: Array = []
		var tt_orig: Dictionary = tt_map[orig]
		for dest_v in city_ids:
			var dest: String = String(dest_v)
			if dest == orig:
				continue
			var tt: int = int(tt_orig[dest])
			var v_days_s: int = 0
			if has_proj:
				v_days_s = BigFrac.floor_int(BigFrac.mul(
					BigFrac.make_ints(tt * TraderRoutePlanner.SCREEN_DAYS_SCALE, tpd), proj_ratio))
			var sr: Dictionary = TraderRoutePlanner.fast_screen_route_int({
				"origin_intel": intels[orig],
				"dest_intel": intels[dest],
				"remaining_space_micro": screen_space_micro,
				"available_cash_raw": screen_cash_raw,
				"unlimited_cash": false,
				"per_good_spaces_micro": per_good_micro,
				"default_space_micro": def_sp_micro,
				"leftover_goods": null,
				"config": cfg,
				"voyage_days_scaled": v_days_s,
			})
			var net_r: int = int(sr["est_net_profit_raw"])
			var qr_r: int = int(sr["quick_rejects"])
			orig_rows[dest] = [net_r, qr_r]
			if net_r > 0:
				var denom: int = (tt + min_stay) if include_stay else tt
				var score_num: int = Int128Math.mul_div_floor(net_r, SCORE_TIE_SCALE, denom)
				ranked.append([score_num, dest, net_r, qr_r])
		all_rows_out[orig] = orig_rows
		_sort_ranked_rows(ranked)
		var top3: Array = []
		for i in range(mini(3, ranked.size())):
			var rk: Array = ranked[i]
			top3.append([String(rk[1]), int(rk[2]), int(rk[3])])
		top3_out[orig] = top3

	return {
		"qty_scale": qty_scale,
		"money_scale": int(sec["money_scale"]),
		"ticks_per_day": tpd,
		"port_min_stay_ticks": min_stay,
		"city_ids": city_ids,
		"profiles": sec["profiles"],
		"default_good_cargo_space": sec["default_good_cargo_space"],
		"per_good_cargo_spaces": sec["per_good_cargo_spaces"],
		"config": sec["config"],
		"intels": sec["intels"],
		"travel_ticks_by_pair": tt_map,
		"exact_cases": exact_out,
		"fast_screen_space": sec["fast_screen_space"],
		"fast_screen_cash_raw": screen_cash_raw,
		"fast_screen_top3_by_origin": top3_out,
		"fast_screen_240": all_rows_out,
	}


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var t0: int = Time.get_ticks_usec()
	var qty_scale: int = int(g["qty_scale"])
	var money_scale: int = int(g["money_scale"])
	var res: Dictionary = {
		"schema_version": g["schema_version"],
		"source_tag": g["source_tag"],
		"qty_scale": qty_scale,
		"money_scale": money_scale,
		"config_validation_and_prng": _run_section1(g["config_validation_and_prng"], fails),
		"city_intel_and_advisor_bridge": _run_section2(g["city_intel_and_advisor_bridge"], qty_scale, money_scale, fails),
		"waterfill_252bit_and_segments": _run_section3(g["waterfill_252bit_and_segments"], qty_scale, money_scale, fails),
		"plan_trade_route_matrix": _run_section4(g["plan_trade_route_matrix"], qty_scale, fails),
		"projected_intel_maps_and_urgent_band": _run_section5(g["projected_intel_maps_and_urgent_band"], qty_scale, money_scale, fails),
		"real_world_16city_exact_and_fast_screen": _run_section6(g["real_world_16city_exact_and_fast_screen"], fails),
	}
	var elapsed_us: int = Time.get_ticks_usec() - t0
	print("[M4B] trader_planner 總耗時: %d.%03d ms" % [elapsed_us / 1000, elapsed_us % 1000])
	return res
