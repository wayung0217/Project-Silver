extends RefCounted
## M4B 批次二黃金檔重算：1:1 驗證 godot/core/shipping/trader_ai.gd（商會橋接、71+ bit 踩坑、L1 班輪、帳本游標、4 道擴編護欄、L4C 造船、統銷卸貨）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const WarehouseRegistry = preload("res://core/economy/warehouse_registry.gd")
const Market = preload("res://core/economy/market.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const CargoHold = preload("res://core/shipping/cargo_hold.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")
const HullRepair = preload("res://core/shipping/hull_repair.gd")
const HullRepairManager = preload("res://core/shipping/hull_repair_manager.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const TraderAdvisor = preload("res://core/shipping/trader_advisor.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const TraderRoutePlanner = preload("res://core/shipping/trader_route_planner.gd")
const TraderAI = preload("res://core/shipping/trader_ai.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const StrictJson = preload("res://core/io/strict_json.gd")

const RULES_FILE: String = "economy_rules.json"
const GOODS_FILE: String = "goods.json"
const SHIPS_FILE: String = "ships.json"
const DEFAULT_GOV_CASH_WHOLE: int = 100000
const USEC_PER_MS: int = 1000
const HULL_SCALE: int = 100
const MEGA_FUCHUAN_CAP: int = 5000
const SELL_FUCHUAN_CAP: int = 500
const MAX_SB_FINISH_ITERATIONS: int = 120
const DAY_OFFSET_TO_ROUND: int = 1
const EVENT_EXTRA_MARKET_SELL_KEYS: PackedStringArray = ["round", "city_id", "good_id", "qty_raw"]


class _MockGuildProvider extends RefCounted:
	var calls: Array = []

	func get_guild_advisor_intels(
			world_ctx: Dictionary,
			owner_key: String,
			legal_ports: Array,
			current_tick: int) -> Dictionary:
		var sorted_ports: Array = []
		for p in legal_ports:
			sorted_ports.append(String(p))
		sorted_ports.sort()
		calls.append({
			"owner_key": owner_key,
			"legal_observer_port_ids": sorted_ports,
			"current_tick": current_tick,
		})
		var out: Dictionary = {}
		for pid in sorted_ports:
			var pid_s: String = String(pid)
			var r: Dictionary = TraderIntel.capture_live_city_intel(world_ctx, pid_s, current_tick, true)
			out[pid_s] = r["intel"]
		return out

	func get_all_city_intel(world_ctx: Dictionary, _observer_port_id: String, current_tick: int) -> Dictionary:
		var out: Dictionary = {}
		var cities: Dictionary = world_ctx["cities"]
		var keys: Array = cities.keys()
		keys.sort()
		for pid in keys:
			var pid_s: String = String(pid)
			out[pid_s] = TraderIntel.capture_live_city_intel(world_ctx, pid_s, current_tick, true)["intel"]
		return out

	func get_city_intel(world_ctx: Dictionary, city_id: String, _observer_port_id: String, current_tick: int) -> TraderIntel.CityMarketIntel:
		return TraderIntel.capture_live_city_intel(world_ctx, city_id, current_tick, true)["intel"]


# ---------------------------------------------------------------- 基礎共用工具

static func _sorted_keys(d: Dictionary) -> Array:
	var keys: Array = d.keys()
	keys.sort()
	return keys


static func _bf_pair(bf: Array) -> Array:
	return [BigInt.to_text(bf[0]), BigInt.to_text(bf[1])]


static func _int_pair(pair: Array) -> PackedInt64Array:
	return IntFrac.make(int(pair[0]), int(pair[1]))


static func _bf_to_intfrac(bf: Array) -> PackedInt64Array:
	return IntFrac.make(BigInt.to_int(bf[0]), BigInt.to_int(bf[1]))


static func _big_bit_length(x: PackedInt64Array) -> int:
	if BigInt.is_zero(x):
		return 0
	var top_idx: int = x.size() - 1
	var top: int = x[top_idx]
	var bits: int = 0
	while top > 0:
		bits += 1
		top >>= 1
	return (top_idx - 1) * BigInt.LIMB_BITS + bits


static func _load_json(file_name: String) -> Dictionary:
	var r: Dictionary = StrictJson.parse(FileAccess.get_file_as_string(RepoPaths.data_path(file_name)))
	return r["value"]


static func _dec(text: Variant) -> PackedInt64Array:
	if text == null:
		return PackedInt64Array()
	return FixedPoint.parse_decimal(text)


static func _round_space_micro(sp_bf: Array) -> int:
	var scaled_bf: Array = BigFrac.mul(sp_bf, BigFrac.from_int(TraderRoutePlanner.SCREEN_SPACE_SCALE))
	var q: int = BigFrac.round_half_to_even_int(scaled_bf)
	return maxi(1, q)


static func _acct_idx(led: Ledger, acct_ref: Array) -> int:
	return led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(acct_ref[0])), String(acct_ref[1]))


static func _normalize_events(events: Array) -> Array:
	var out: Array = []
	for ev_v in events:
		var ev: Dictionary = (ev_v as Dictionary).duplicate(true)
		if String(ev.get("kind", "")) == Market.EVENT_MARKET_SELL:
			for k in EVENT_EXTRA_MARKET_SELL_KEYS:
				ev.erase(k)
		out.append(ev)
	return out


static func _load_templates(fails: Array) -> Dictionary:
	var rules: Dictionary = _load_json(RULES_FILE)
	var goods_list: Array = _load_json(GOODS_FILE)["goods"]
	var ships_list: Array = _load_json(SHIPS_FILE)["ship_types"]

	var sailor_wage: PackedInt64Array = _dec(rules["shipping"]["sailor_wage_per_day"])
	var ship_types: Dictionary = {}
	var mats_by_id: Dictionary = {}
	for st_raw in ships_list:
		var st_id: String = String(st_raw["ship_type_id"])
		var st_res: Dictionary = Fleet.make_ship_type_from_data(st_raw, sailor_wage)
		if not bool(st_res.get("ok", false)):
			fails.append("船型建立失敗 %s: %s" % [st_id, String(st_res.get("error", ""))])
			continue
		ship_types[st_id] = st_res["ship_type"]
		var raw_mats: Dictionary = st_raw.get("build_materials", {})
		var m_bf: Dictionary = {}
		for gid in raw_mats:
			m_bf[String(gid)] = BigFrac.from_variant(raw_mats[gid])
		mats_by_id[st_id] = m_bf

	var active_goods: Dictionary = {}
	var base_prices_bf: Dictionary = {}
	var base_prices_if: Dictionary = {}
	var cargo_spaces: Dictionary = {}
	var staple_goods: Array = []
	var def_space: PackedInt64Array = _dec(rules["shipping"]["default_good_cargo_space"])
	for gd in goods_list:
		var gid: String = String(gd["good_id"])
		var bp_if: PackedInt64Array = _dec(gd["base_price"])
		base_prices_if[gid] = bp_if
		base_prices_bf[gid] = BigFrac.from_int_frac(bp_if)
		if bool(gd.get("active_in_simulation", true)):
			active_goods[gid] = true
		var sp_raw: Variant = gd.get("cargo_space", null)
		cargo_spaces[gid] = def_space if sp_raw == null else _dec(sp_raw)
		if String(gd.get("category", "")) == "staple_food":
			staple_goods.append(gid)
	staple_goods.sort()

	return {
		"rules": rules,
		"goods_list": goods_list,
		"ship_types": ship_types,
		"mats": mats_by_id,
		"active_goods": active_goods,
		"base_prices_bf": base_prices_bf,
		"base_prices_if": base_prices_if,
		"cargo_spaces": cargo_spaces,
		"staple_goods": staple_goods,
	}


static func _build_pricing(tmpl: Dictionary, qty_scale: int, fails: Array) -> Pricing:
	var pricing_rules: Dictionary = (tmpl["rules"] as Dictionary)["pricing"]
	var goods: Array = tmpl["goods_list"]
	var profiles: Dictionary = {}
	for good in goods:
		Int128Math.clear_error()
		var p: Dictionary = Pricing.profile_from_base_ratios(
			_dec(good["base_price"]),
			_dec(pricing_rules["default_floor_ratio_of_base"]),
			_dec(pricing_rules["default_ceiling_ratio_of_base"]),
			_dec(good["elasticity"]),
			_dec(pricing_rules["band0_width_days"]),
			_dec(pricing_rules["band1_width_days"]),
			_dec(pricing_rules["band2_base_width_days"]),
			_dec(pricing_rules["specialty_band2_multiplier"]),
			_dec(pricing_rules["band2_half_swing_ratio"]),
			_dec(pricing_rules["band1_swing_ratio"]),
			_dec(good["price_floor_override"]),
			_dec(good["price_ceiling_override"]))
		if p.is_empty() or Int128Math.take_error() != "":
			fails.append("無法建立價格曲線：%s" % String(good["good_id"]))
			continue
		profiles[String(good["good_id"])] = p
	return Pricing.new(profiles, qty_scale)


static func _build_advisor_config(
		tmpl: Dictionary,
		world_spec: Dictionary,
		overrides: Dictionary,
		fails: Array) -> Dictionary:
	var rules: Dictionary = tmpl["rules"]
	var raw: Dictionary = (rules["trader_advisor"] as Dictionary).duplicate(true)
	raw["ticks_per_day"] = int(world_spec["ticks_per_day"])
	raw["port_min_stay_ticks"] = int(world_spec["port_min_stay_ticks"])
	raw["min_voyage_ticks"] = int(world_spec["min_voyage_ticks"])
	raw["default_good_cargo_space"] = _dec(rules["shipping"]["default_good_cargo_space"])
	var sp_map: Dictionary = {}
	var src_sp: Dictionary = world_spec["per_good_cargo_spaces"]
	for gid in src_sp:
		sp_map[String(gid)] = _int_pair(src_sp[gid])
	raw["per_good_cargo_spaces"] = sp_map
	raw["staple_good_ids"] = (tmpl["staple_goods"] as Array).duplicate()
	for k in overrides:
		raw[k] = overrides[k]
	var res: Dictionary = TraderAdvisor.make_config(raw)
	if not bool(res.get("ok", false)):
		fails.append("TraderAdvisor.make_config 失敗：%s" % String(res.get("error", "")))
		return {}
	return res["config"]


static func _build_trader_config(
		tmpl: Dictionary,
		overrides: Dictionary,
		exp_override: Variant,
		fails: Array) -> Dictionary:
	var rules: Dictionary = tmpl["rules"]
	var raw: Dictionary = (rules["trader_ai"] as Dictionary).duplicate(true)
	raw["preventive_restock_good_ids"] = (tmpl["staple_goods"] as Array).duplicate()
	var perf_raw: Variant = rules.get("trader_ai_perf", null)
	if perf_raw is Dictionary:
		var pd: Dictionary = perf_raw
		raw["perf_enabled"] = bool(pd["enabled"])
		raw["perf_idle_replan_cooldown_hours"] = int(pd["idle_replan_cooldown_hours"])
		raw["perf_advisor_replan_interval_days"] = int(pd["advisor_replan_interval_days"])
		raw["perf_max_fleet_evals_per_tick"] = int(pd["max_fleet_evals_per_tick"])
		raw["perf_enable_tick_intel_cache"] = bool(pd["enable_tick_intel_cache"])
		raw["perf_enable_fast_candidate_pruning"] = bool(pd["enable_fast_candidate_pruning"])
	for k in overrides:
		raw[k] = overrides[k]
	if exp_override != null:
		raw["fleet_expansion"] = exp_override
	var res: Dictionary = TraderIntel.make_trader_ai_config(raw)
	if not bool(res.get("ok", false)):
		fails.append("TraderIntel.make_trader_ai_config 失敗：%s" % String(res.get("error", "")))
		return {}
	return res["config"]


static func _build_harbor_lighterage(
		tmpl: Dictionary,
		harbor_specs: Dictionary,
		money_scale: int,
		enabled: bool,
		fails: Array) -> HarborLighterage:
	var lt_raw: Dictionary = ((tmpl["rules"] as Dictionary)["harbor_lighterage"] as Dictionary).duplicate(true)
	lt_raw["enabled"] = enabled
	for fk in [
		"fee_per_deep_cargo_capacity",
		"default_lighterage_revenue_share",
		"default_city_revenue_share",
		"default_gov_revenue_share",
		"default_mars_revenue_share",
	]:
		lt_raw[fk] = _dec(lt_raw[fk])
	Int128Math.clear_error()
	var mgr: HarborLighterage = HarborLighterage.new(lt_raw, harbor_specs, money_scale)
	var err: String = Int128Math.take_error()
	if not mgr.is_valid or err != "":
		fails.append("HarborLighterage.new 失敗：%s" % err)
	return mgr


static func _build_hull_repair_manager(
		tmpl: Dictionary,
		shipyards: Dictionary,
		ticks_per_day: int,
		money_scale: int,
		enabled: bool,
		fails: Array) -> HullRepairManager:
	var hr_raw: Dictionary = ((tmpl["rules"] as Dictionary)["hull_wear_repair"] as Dictionary).duplicate(true)
	hr_raw["enabled"] = enabled
	for fk in HullRepair.CONFIG_FRAC_FIELDS:
		if hr_raw.has(fk):
			hr_raw[fk] = _dec(hr_raw[fk])
	var cfg_r: Dictionary = HullRepair.make_config(hr_raw)
	if not bool(cfg_r.get("ok", false)):
		fails.append("HullRepair.make_config 失敗：%s" % String(cfg_r.get("error", "")))
		return null
	var mgr_r: Dictionary = HullRepairManager.create(cfg_r["config"], shipyards, ticks_per_day, money_scale)
	if not bool(mgr_r.get("ok", false)):
		fails.append("HullRepairManager.create 失敗：%s" % String(mgr_r.get("error", "")))
		return null
	return mgr_r["manager"]


static func _build_world_ctx(
		tmpl: Dictionary,
		world_spec: Dictionary,
		trader_cash: Dictionary,
		player_cash: Dictionary,
		opts: Dictionary,
		fails: Array) -> Dictionary:
	var money_scale: int = int(world_spec["money_scale"])
	var qty_scale: int = int(world_spec["qty_scale"])
	var ticks_per_day: int = int(world_spec["ticks_per_day"])
	var port_min_stay: int = int(world_spec["port_min_stay_ticks"])
	var min_voyage: int = int(world_spec["min_voyage_ticks"])
	var tracked_goods: Array = world_spec["tracked_goods"]
	var allow_neg: bool = bool(opts.get("trader_allow_negative", false))
	var en_hull: bool = bool(opts.get("enable_hull_repair", true))
	var en_lt: bool = bool(opts.get("enable_lighterage", true))
	var en_sb: bool = bool(opts.get("enable_shipbuilding", false))

	var led: Ledger = Ledger.new(money_scale, allow_neg)
	var gov_idx: int = led.register_account(Ledger.AccountType.GOV, "ming", DEFAULT_GOV_CASH_WHOLE * money_scale)
	for tid_v in _sorted_keys(trader_cash):
		var tid: String = String(tid_v)
		led.register_account(Ledger.AccountType.TRADER, tid, int(trader_cash[tid_v]) * money_scale)
	for pid_v in _sorted_keys(player_cash):
		var pid: String = String(pid_v)
		led.register_account(Ledger.AccountType.PLAYER, pid, int(player_cash[pid_v]) * money_scale)

	var wh_reg: WarehouseRegistry = WarehouseRegistry.new(qty_scale, money_scale)
	var pm: Pricing = _build_pricing(tmpl, qty_scale, fails)

	var cities_spec: Dictionary = world_spec["cities"]
	var sorted_cids: Array = _sorted_keys(cities_spec)
	var nodes: Array = []
	for cid_v in sorted_cids:
		nodes.append([String(cid_v), SeaChart.NODE_PORT])
	var lanes: Array = []
	for l_v in (world_spec["lanes"] as Array):
		var l_arr: Array = l_v
		var dist_if: PackedInt64Array = _int_pair(l_arr[2])
		lanes.append(SeaChart.make_lane(String(l_arr[0]), String(l_arr[1]), dist_if, IntFrac.one())["lane"])
		lanes.append(SeaChart.make_lane(String(l_arr[1]), String(l_arr[0]), dist_if, IntFrac.one())["lane"])
	var chart_res: Dictionary = SeaChart.create(nodes, lanes)
	if not bool(chart_res.get("ok", false)):
		fails.append("SeaChart.create 失敗：%s" % String(chart_res.get("error", "")))
		return {}
	var sea_chart: SeaChart = chart_res["chart"]

	var cities: Dictionary = {}
	var harbor_specs: Dictionary = {}
	var harbor_depths: Dictionary = {}
	var repair_shipyards: Dictionary = {}
	var sb_facilities: Dictionary = {}
	var bp_if: Dictionary = tmpl["base_prices_if"]

	for cid_v in sorted_cids:
		var cid: String = String(cid_v)
		var cs: Dictionary = cities_spec[cid_v]
		var city_idx: int = led.register_account(Ledger.AccountType.CITY, cid, int(cs["city_cash_whole"]) * money_scale)
		led.register_account(Ledger.AccountType.LIGHTERAGE, "%s_lighterage" % cid, 0)
		var dy_idx: int = led.register_account(Ledger.AccountType.DOCKYARD, "%s_dockyard" % cid, int(cs["dockyard_cash_whole"]) * money_scale)

		var city_wh: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.CITY, cid, cid)
		var stocks_raw: Dictionary = cs["stocks_raw"]
		for gid_v in _sorted_keys(stocks_raw):
			var gid: String = String(gid_v)
			var q_raw: int = int(stocks_raw[gid_v])
			if q_raw > 0:
				var bp: PackedInt64Array = bp_if[gid]
				city_wh.deposit_unit_frac(gid, q_raw, bp[0], bp[1])

		var dc_map: Dictionary = {}
		var dc_src: Dictionary = cs["daily_consumption"]
		for gid_v in dc_src:
			dc_map[String(gid_v)] = _bf_to_intfrac(BigFrac.from_text_pair(dc_src[gid_v]))
		var spec_map: Dictionary = {}
		for sg_v in (cs["specialty_goods"] as Array):
			spec_map[String(sg_v)] = true
		var tax_rate: PackedInt64Array = _int_pair(cs["tax_rate"])
		var city_tax_share: PackedInt64Array = _int_pair(cs["city_trade_tax_share"])

		var mkt: Market = Market.create(
			cid, led, city_idx, city_idx, gov_idx, city_wh, pm,
			tax_rate, dc_map, spec_map, null, city_tax_share)
		var book: BuyOrders = BuyOrders.create(cid, qty_scale)
		cities[cid] = {
			"city_id": cid,
			"market": mkt,
			"city_warehouse": city_wh,
			"buy_order_book": book,
			"tracked_goods": tracked_goods.duplicate(),
		}

		var depth_s: String = String(cs["depth"])
		harbor_depths[cid] = depth_s
		harbor_specs[cid] = {
			"port_id": cid,
			"harbor_depth": depth_s,
			"owner_account": ["lighterage", "%s_lighterage" % cid],
			"city_account": ["city", cid],
			"gov_account": ["gov", "ming"],
			"lighterage_share": [1, 1],
			"city_share": [0, 1],
			"gov_share": [0, 1],
			"mars_share": [0, 1],
		}
		var sy_res: Dictionary = HullRepair.make_shipyard({
			"port_id": cid,
			"owner_account": dy_idx,
			"city_account": city_idx,
			"gov_account": gov_idx,
			"price_multiplier": [1, 1],
			"speed_multiplier": [1, 1],
			"city_share": [0, 1],
			"gov_share": [0, 1],
			"mars_share": [0, 1],
			"dockyard_share": [1, 1],
		}, led)
		if not bool(sy_res.get("ok", false)):
			fails.append("HullRepair.make_shipyard 失敗 %s: %s" % [cid, String(sy_res.get("error", ""))])
			return {}
		repair_shipyards[cid] = sy_res["shipyard"]

		var fac_res: Dictionary = Shipbuilding.make_facility({
			"port_id": cid,
			"tier": String(cs["shipyard_tier"]),
			"shipyard_regions": cs["regions"],
			"owner_account": ["dockyard", "%s_dockyard" % cid],
			"city_treasury_account": ["city", cid],
			"gov_account": ["gov", "ming"],
			"price_multiplier": [1, 1],
			"speed_multiplier": [1, 1],
			"city_share": cs["sb_city_share"],
			"gov_share": [0, 1],
			"mars_share": [0, 1],
			"dockyard_share": cs["sb_dockyard_share"],
			"max_active_orders_override": cs["max_active_orders_override"],
			"slipways_override": cs["slipways_override"],
		})
		if not bool(fac_res.get("ok", false)):
			fails.append("Shipbuilding.make_facility 失敗 %s: %s" % [cid, String(fac_res.get("error", ""))])
			return {}
		sb_facilities[cid] = fac_res["facility"]

	var reg: Fleet.FleetRegistry = Fleet.FleetRegistry.new(qty_scale, money_scale)
	var lt_mgr: HarborLighterage = _build_harbor_lighterage(tmpl, harbor_specs, money_scale, en_lt, fails)
	var hr_mgr: HullRepairManager = _build_hull_repair_manager(tmpl, repair_shipyards, ticks_per_day, money_scale, en_hull, fails)

	var sb_raw: Dictionary = ((tmpl["rules"] as Dictionary)["shipbuilding"] as Dictionary).duplicate(true)
	sb_raw["enabled"] = en_sb
	var sb_cfg_res: Dictionary = Shipbuilding.make_config(sb_raw)
	if not bool(sb_cfg_res.get("ok", false)):
		fails.append("Shipbuilding.make_config 失敗：%s" % String(sb_cfg_res.get("error", "")))
		return {}
	var hull_scale: int = int(hr_mgr.config["hull_scale"])
	var sb_mgr: Shipbuilding = Shipbuilding.create(
		sb_cfg_res["config"], sb_facilities, tmpl["ship_types"], tmpl["mats"],
		tmpl["active_goods"], tmpl["base_prices_bf"], money_scale, qty_scale, hull_scale)

	var per_sp: Dictionary = {}
	var raw_sp: Dictionary = world_spec["per_good_cargo_spaces"]
	for gid_v in raw_sp:
		per_sp[String(gid_v)] = _int_pair(raw_sp[gid_v])

	return {
		"config": {
			"money_scale": money_scale,
			"qty_scale": qty_scale,
			"ticks_per_day": ticks_per_day,
			"port_min_stay_ticks": port_min_stay,
			"min_voyage_ticks": min_voyage,
			"hull_scale": hull_scale,
			"default_good_cargo_space": [1, 1],
			"per_good_cargo_spaces": per_sp,
		},
		"cities": cities,
		"ledger": led,
		"sea_chart": sea_chart,
		"fleet_registry": reg,
		"warehouses": wh_reg,
		"harbor_depths": harbor_depths,
		"harbor_lighterage_manager": lt_mgr,
		"hull_repair_manager": hr_mgr,
		"shipbuilding_manager": sb_mgr,
		"active_round_index": 1,
		"current_tick": 0,
	}


static func _make_liner_mandate(fid: String, loop_ports: Array, focus_goods: Array = ["tea", "silk", "rice"]) -> Dictionary:
	return TraderAdvisor.make_mandate(
		fid,
		TraderAdvisor.ROLE_TRUNK_TRADE_LOOP,
		loop_ports,
		focus_goods,
		0,
		500,
		"test_liner",
		[])


static func _depart_fleet_test(wctx: Dictionary, fleet: Fleet.FleetInstance, dest_port_id: String, current_tick: int) -> bool:
	var reg: Fleet.FleetRegistry = wctx["fleet_registry"]
	var wcfg: Dictionary = wctx["config"]
	var hm: HullRepairManager = wctx["hull_repair_manager"]
	var dep_res: Dictionary = reg.depart_fleet(
		fleet.fleet_id,
		dest_port_id,
		wctx["sea_chart"],
		current_tick,
		int(wcfg["port_min_stay_ticks"]),
		int(wcfg["min_voyage_ticks"]),
		hm.config)
	if not bool(dep_res.get("ok", false)):
		return false
	if hm.enabled():
		hm.record_departure(fleet.to_repair_dict(), current_tick)
	return true


# ---------------------------------------------------------------- Section 1: 商會顧問橋接與零洩漏

static func _run_section1(sec: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var world_spec: Dictionary = sec["world_spec"]
	var trader_cash: Dictionary = {"owner_a": 50000, "owner_b": 50000, "owner_c": 50000}
	var wctx: Dictionary = _build_world_ctx(tmpl, world_spec, trader_cash, {}, {"enable_shipbuilding": false}, fails)
	if wctx.is_empty():
		return {}

	var led: Ledger = wctx["ledger"]
	var reg: Fleet.FleetRegistry = wctx["fleet_registry"]
	var chart: SeaChart = wctx["sea_chart"]
	var ship_types: Dictionary = tmpl["ship_types"]
	var hull_scale: int = int((wctx["config"] as Dictionary)["hull_scale"])

	var fl_a1: Fleet.FleetInstance = reg.create_fleet(
		"fl_a1",
		_acct_idx(led, ["trader", "owner_a"]),
		["trader", "owner_a"],
		"quanzhou",
		[Fleet.make_ship("s_a1", ship_types["niaochuan"], null, hull_scale, int(sec["repair_hull_raw_fl_a1"]))["ship"]],
		chart,
		0,
		"naha")["fleet"]
	fl_a1.start_repair(int(sec["repair_complete_tick_fl_a1"]), {"s_a1": int(fl_a1.ships[0]["max_hull_raw"])})

	reg.create_fleet(
		"fl_b1",
		_acct_idx(led, ["trader", "owner_b"]),
		["trader", "owner_b"],
		"ningbo",
		[Fleet.make_ship("s_b1", ship_types["shachuan"], null, hull_scale)["ship"]],
		chart,
		0,
		null)

	var fl_c1: Fleet.FleetInstance = reg.create_fleet(
		"fl_c1",
		_acct_idx(led, ["trader", "owner_c"]),
		["trader", "owner_c"],
		"quanzhou",
		[Fleet.make_ship("s_c1", ship_types["shachuan"], null, hull_scale)["ship"]],
		chart,
		0,
		null)["fleet"]
	if not _depart_fleet_test(wctx, fl_c1, String(sec["fl_c1_voyage_dest"]), int(sec["fl_c1_depart_tick"])):
		fails.append("section1 fl_c1 出航失敗")
		return {}

	var adv_cfg: Dictionary = _build_advisor_config(tmpl, world_spec, {
		"enabled": true,
		"review_interval_days": int(sec["review_interval_days"]),
		"staple_good_ids": sec["staple_good_ids"],
	}, fails)
	var t_cfg: Dictionary = _build_trader_config(tmpl, {
		"initial_stagger_seed": int(sec["advisor_seed"]),
		"perf_advisor_replan_interval_days": 0,
	}, null, fails)
	var provider: _MockGuildProvider = _MockGuildProvider.new()
	var ai: TraderAI = TraderAI.new(t_cfg, provider, adv_cfg, sec["archetypes"])

	ai.initialize_advisor_mandates(wctx, 0)
	var init_calls: Array = provider.calls.duplicate(true)
	var init_mandates: Dictionary = ai.mandates_snapshot()
	var gd_phases: Dictionary = ai.advisor_owner_phases_snapshot()

	provider.calls.clear()
	var daily_reviews: Array = []
	for day_idx in range(7):
		var cnt: int = ai.review_trader_advisor_mandates(wctx, day_idx)
		daily_reviews.append({"day": day_idx, "reviewed_count": cnt})
	var weekly_calls: Array = provider.calls.duplicate(true)
	var after_week_mandates: Dictionary = ai.mandates_snapshot()

	return {
		"world_spec": sec["world_spec"],
		"advisor_seed": int(sec["advisor_seed"]),
		"review_interval_days": int(sec["review_interval_days"]),
		"staple_good_ids": sec["staple_good_ids"],
		"archetypes": sec["archetypes"],
		"repair_complete_tick_fl_a1": fl_a1.repair_complete_tick,
		"repair_hull_fl_a1": int(sec["repair_hull_fl_a1"]),
		"repair_hull_raw_fl_a1": int(sec["repair_hull_raw_fl_a1"]),
		"fl_c1_voyage_dest": sec["fl_c1_voyage_dest"],
		"fl_c1_depart_tick": int(sec["fl_c1_depart_tick"]),
		"gd_advisor_owner_phases": gd_phases,
		"init_calls": init_calls,
		"init_mandates": init_mandates,
		"daily_reviews": daily_reviews,
		"weekly_calls": weekly_calls,
		"after_week_mandates": after_week_mandates,
	}


# ---------------------------------------------------------------- Section 2: >=72-bit 踩坑記憶與恢復

static func _run_section2(sec: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var world_spec: Dictionary = sec["world_spec"]
	var money_scale: int = int(world_spec["money_scale"])
	var qty_scale: int = int(world_spec["qty_scale"])
	var tpd: int = int(world_spec["ticks_per_day"])
	var wctx: Dictionary = _build_world_ctx(
		tmpl, world_spec, {"burn_trader": 500000, "cond_a_owner": 50000}, {}, {"enable_shipbuilding": false}, fails)
	if wctx.is_empty():
		return {}

	var led: Ledger = wctx["ledger"]
	var reg: Fleet.FleetRegistry = wctx["fleet_registry"]
	var chart: SeaChart = wctx["sea_chart"]
	var ship_types: Dictionary = tmpl["ship_types"]
	var hull_scale: int = int((wctx["config"] as Dictionary)["hull_scale"])

	var mega_st: Dictionary = (ship_types["fuchuan"] as Dictionary).duplicate(true)
	mega_st["cargo_capacity"] = IntFrac.make(MEGA_FUCHUAN_CAP, 1)

	var fl_b: Fleet.FleetInstance = reg.create_fleet(
		"fl_burn",
		_acct_idx(led, ["trader", "burn_trader"]),
		["trader", "burn_trader"],
		"quanzhou",
		[Fleet.make_ship("s_burn", mega_st, null, hull_scale)["ship"]],
		chart,
		0,
		"quanzhou")["fleet"]

	var adv_cfg: Dictionary = _build_advisor_config(tmpl, world_spec, {
		"enabled": true,
		"enable_burn_memory": true,
		"burn_memory_horizon_days": 14,
		"burn_realization_threshold": [3, 10],
		"burn_initial_discount_ratio": [13, 20],
	}, fails)
	var t_cfg: Dictionary = _build_trader_config(tmpl, {}, null, fails)
	var ai: TraderAI = TraderAI.new(t_cfg, null, adv_cfg)
	ai.set_initial_start_ticks({"fl_cond_a": 0, "fl_burn": 0})

	# Cond A
	var cond_a_in: Dictionary = sec["cond_a"]
	var fl_a: Fleet.FleetInstance = reg.create_fleet(
		"fl_cond_a",
		_acct_idx(led, ["trader", String(cond_a_in["owner"])]),
		["trader", String(cond_a_in["owner"])],
		String(cond_a_in["port_id"]),
		[Fleet.make_ship("s_ca", ship_types["niaochuan"], null, hull_scale)["ship"]],
		chart,
		int(cond_a_in["tick"]),
		"quanzhou")["fleet"]
	fl_a.cargo_hold.deposit_with_total_cost(
		"tea",
		int(cond_a_in["qty_raw"]),
		int(cond_a_in["total_cost_raw"]),
		0,
		CargoHold.make_lot_age(1, 0),
		2400 * money_scale)
	wctx["current_tick"] = int(cond_a_in["tick"])
	ai.handle_docked_trader_fleet(wctx, fl_a, String(cond_a_in["port_id"]), int(cond_a_in["tick"]))
	var cond_a_snap: Dictionary = ai.burn_memory_snapshot(String(cond_a_in["owner"]))
	var cond_a_keys: Array = []
	for bk in cond_a_snap:
		cond_a_keys.append(String(bk).replace(TraderAdvisor.KEY_SEP, ":"))
	cond_a_keys.sort()

	# Cond B 72-bit
	var cond_b_in: Dictionary = sec["cond_b"]
	var pre_arr: Dictionary = cond_b_in["pre_arrival"]
	var burn_goods: Array = world_spec["tracked_goods"]
	var prime_totals: Array = [10007, 10009, 10037, 10039, 10061, 10067, 10069]
	var bought_qtys: Array = [9000, 9002, 9030, 9032, 9054, 9060, 9062]
	var qz_mkt: Market = (wctx["cities"] as Dictionary)["quanzhou"]["market"]
	var def_sp: PackedInt64Array = IntFrac.one()

	wctx["current_tick"] = 10
	var bought_entries: Array = []
	var bought_map: Dictionary = {}
	for i in range(burn_goods.size()):
		var gid: String = String(burn_goods[i])
		var bq: int = int(bought_qtys[i])
		var pq: int = int(prime_totals[i]) - bq
		fl_b.cargo_hold.deposit_with_total_cost(
			gid, pq, 1 * money_scale, 0, CargoHold.make_lot_age(1, 0), 1 * money_scale)
		var buy_rcpt: Dictionary = Fleet.fleet_buy_from_market(fl_b, qz_mkt, 1, 10, gid, bq, null, def_sp)
		if buy_rcpt.is_empty():
			fails.append("section2 買入失敗 %s: %s" % [gid, Int128Math.take_error()])
			return {}
		fl_b.cargo_hold._lot_ages[gid] = CargoHold.make_lot_age(1, 10)
		var uc_bf: Array = BigFrac.from_int_frac(fl_b.cargo_hold.avg_unit_cost_of(gid))
		bought_entries.append([gid, bq, uc_bf])
		bought_map[gid] = bq

	# 使用獨立暫時市場估算 realized_total 並檢查分子/分母位元長度
	var nb_mkt: Market = (wctx["cities"] as Dictionary)["ningbo"]["market"]
	var tmp_wh: Warehouse = Warehouse.new(Warehouse.OwnerType.CITY, "tmp", "tmp", qty_scale, money_scale)
	var bp_if: Dictionary = tmpl["base_prices_if"]
	var pre_nb_stocks: Dictionary = pre_arr["ningbo_stocks"]
	for gid_v in burn_goods:
		var gid2: String = String(gid_v)
		var bpi: PackedInt64Array = bp_if[gid2]
		tmp_wh.deposit_unit_frac(gid2, int(pre_nb_stocks[gid2]), bpi[0], bpi[1])
	var tmp_led: Ledger = Ledger.new(money_scale, true)
	var tmp_c: int = tmp_led.register_account(Ledger.AccountType.CITY, "ningbo", 500000 * money_scale)
	var tmp_g: int = tmp_led.register_account(Ledger.AccountType.GOV, "ming", 100000 * money_scale)
	var tmp_pm: Pricing = _build_pricing(tmpl, qty_scale, fails)
	var tmp_mkt: Market = Market.create(
		"ningbo", tmp_led, tmp_c, tmp_c, tmp_g, tmp_wh, tmp_pm,
		IntFrac.make(1, 20), nb_mkt.daily_consumption, {}, null, IntFrac.one())

	var realized_total_bf: Array = BigFrac.zero()
	for entry_v in bought_entries:
		var entry: Array = entry_v
		var gid3: String = String(entry[0])
		var bq3: int = int(entry[1])
		var uc_bf3: Array = entry[2]
		var tot_s: int = fl_b.cargo_hold.quantity_of(gid3)
		var q_s: Dictionary = tmp_mkt.quote_sell(gid3, tot_s)
		var proc_g: int = int(q_s["net_cash_delta_raw"])
		var rev_f: Array = BigFrac.make(BigInt.mul(BigInt.from_int(proc_g), BigInt.from_int(bq3)), BigInt.from_int(tot_s))
		var cost_f: Array = BigFrac.mul(BigFrac.make_ints(bq3 * money_scale, qty_scale), uc_bf3)
		realized_total_bf = BigFrac.add(realized_total_bf, BigFrac.sub(rev_f, cost_f))

	var num_bits: int = _big_bit_length(realized_total_bf[0])
	var den_bits: int = _big_bit_length(realized_total_bf[1])

	var cargo_snap: Dictionary = {}
	for gid_v in burn_goods:
		var gid4: String = String(gid_v)
		var age_p: PackedInt64Array = fl_b.cargo_hold.lot_age_of(gid4)
		cargo_snap[gid4] = {
			"qty_raw": fl_b.cargo_hold.quantity_of(gid4),
			"total_cost_raw": fl_b.cargo_hold.total_cost_of(gid4),
			"ex_tax_cost_raw": fl_b.cargo_hold.ex_tax_cost_raw_of(gid4),
			"hops": int(age_p[CargoHold.AGE_HOPS]),
			"first_loaded_tick": int(age_p[CargoHold.AGE_FIRST_TICK]),
		}

	var pre_arrival_out: Dictionary = {
		"cash_raw": led.balance_of(_acct_idx(led, ["trader", "burn_trader"])),
		"arrived_tick": 100,
		"ningbo_stocks": pre_nb_stocks.duplicate(true),
		"bought_entries": [],
		"cargo": cargo_snap,
	}
	for entry_v in bought_entries:
		var entry2: Array = entry_v
		(pre_arrival_out["bought_entries"] as Array).append([entry2[0], int(entry2[1]), _bf_pair(entry2[2])])

	ai._pending_leg_expectations["fl_burn"] = ["ningbo", int(cond_b_in["expected_new_raw"]), bought_entries]
	fl_b._current_port_id = "ningbo"
	fl_b._arrived_tick = 100
	wctx["current_tick"] = 100
	ai.handle_docked_trader_fleet(wctx, fl_b, "ningbo", 100)

	var cond_b_snap: Dictionary = ai.burn_memory_snapshot(String(cond_b_in["owner"]))
	var cond_b_keys: Array = []
	for bk in cond_b_snap:
		cond_b_keys.append(String(bk).replace(TraderAdvisor.KEY_SEP, ":"))
	cond_b_keys.sort()

	var sold_check: Dictionary = {}
	var nb_wh: Warehouse = (wctx["cities"] as Dictionary)["ningbo"]["city_warehouse"]
	for gid_v in burn_goods:
		var gid5: String = String(gid_v)
		sold_check[gid5] = nb_wh.quantity_of(gid5) - int(pre_nb_stocks[gid5])

	var decay_points: Dictionary = {
		"d0": _bf_pair(ai._route_burn_multiplier(fl_b, "ningbo", burn_goods, 100)),
		"d7": _bf_pair(ai._route_burn_multiplier(fl_b, "ningbo", burn_goods, 100 + 7 * tpd)),
		"d14": _bf_pair(ai._route_burn_multiplier(fl_b, "ningbo", burn_goods, 100 + 14 * tpd)),
	}

	var orig_intel: TraderIntel.CityMarketIntel = TraderIntel.capture_live_city_intel(wctx, "quanzhou", 100)["intel"]
	var dest_intel: TraderIntel.CityMarketIntel = TraderIntel.capture_live_city_intel(wctx, "ningbo", 100)["intel"]
	var plan_r: Dictionary = TraderRoutePlanner.plan_trade_route({
		"origin_intel": orig_intel,
		"dest_intel": dest_intel,
		"travel_ticks": 10,
		"remaining_cargo_space": [100, 1],
		"available_cash_raw": 10000 * money_scale,
		"unlimited_cash": false,
		"per_good_spaces": (wctx["config"] as Dictionary)["per_good_cargo_spaces"],
		"default_good_cargo_space": BigFrac.one(),
		"leftover_goods": null,
		"config": t_cfg,
		"port_min_stay_ticks": int(world_spec["port_min_stay_ticks"]),
		"ticks_per_day": tpd,
	})
	var plan_ref: Dictionary = plan_r["plan"]

	return {
		"world_spec": sec["world_spec"],
		"cond_a": {
			"owner": cond_a_in["owner"],
			"port_id": cond_a_in["port_id"],
			"tick": int(cond_a_in["tick"]),
			"qty_raw": int(cond_a_in["qty_raw"]),
			"total_cost_raw": int(cond_a_in["total_cost_raw"]),
			"expected_keys": cond_a_keys,
		},
		"cond_b": {
			"owner": cond_b_in["owner"],
			"origin_port": cond_b_in["origin_port"],
			"dest_port": cond_b_in["dest_port"],
			"expected_new_raw": int(cond_b_in["expected_new_raw"]),
			"pre_arrival": pre_arrival_out,
			"sold_after_arrival_raw": sold_check,
			"realized_total": _bf_pair(realized_total_bf),
			"num_bits": num_bits,
			"den_bits": den_bits,
			"expected_burn_keys": cond_b_keys,
			"decay_points": decay_points,
		},
		"plan_unaffected": {
			"expected_net_profit_raw": int(plan_ref["expected_net_profit_raw"]),
			"buy_quantities": plan_ref["buy_quantities"],
		},
	}


# ---------------------------------------------------------------- Section 3: L1 班輪 O(1) 執行器與熔斷

static func _run_section3(sec: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var sec_dir: Dictionary = sec["direct"]
	var sec_repo: Dictionary = sec["reposition"]
	var sec_skip: Dictionary = sec["skip_stop"]
	var sec_eta: Dictionary = sec["eta_redline"]
	var sec_cb: Dictionary = sec["circuit_breaker"]

	var ship_types: Dictionary = tmpl["ship_types"]
	var loop3: Array = ["quanzhou", "ningbo", "macau"]
	var tracked: Array = (sec_dir["world_spec"] as Dictionary)["tracked_goods"]

	var adv_over: Dictionary = {
		"enabled": true,
		"enable_liner_loops": true,
		"enable_liner_circuit_breaker": true,
		"broken_loop_replan_delay_ticks": 12,
		"broken_consecutive_unprofitable_legs": 2,
		"emergency_replan_cooldown_days": 3,
		"staple_good_ids": ["rice", "salt"],
	}
	var tr_over: Dictionary = {
		"initial_stagger_max_ticks": 0,
		"max_cargo_hops": 4,
		"max_cargo_hold_ticks": 336,
	}

	# (a) + (d) Direct + Out-of-loop smooth entry + Fast screen int
	var ws_a: Dictionary = sec_dir["world_spec"]
	var wctx_a: Dictionary = _build_world_ctx(tmpl, ws_a, {"lin_owner": 100000}, {}, {"enable_shipbuilding": false}, fails)
	var reg_a: Fleet.FleetRegistry = wctx_a["fleet_registry"]
	var led_a: Ledger = wctx_a["ledger"]
	var hull_a: int = int((wctx_a["config"] as Dictionary)["hull_scale"])
	var adv_cfg: Dictionary = _build_advisor_config(tmpl, ws_a, adv_over, fails)
	var t_cfg: Dictionary = _build_trader_config(tmpl, tr_over, null, fails)
	var ai_a: TraderAI = TraderAI.new(t_cfg, null, adv_cfg)
	ai_a._initial_stagger_initialized = true
	ai_a.set_advisor_owner_phases({"lin_owner": 0})

	var fl_a: Fleet.FleetInstance = reg_a.create_fleet(
		"fl_dir", _acct_idx(led_a, ["trader", "lin_owner"]), ["trader", "lin_owner"],
		"quanzhou", [Fleet.make_ship("sa", ship_types["niaochuan"], null, hull_a)["ship"]], wctx_a["sea_chart"], 0, "quanzhou")["fleet"]
	ai_a._mandates["fl_dir"] = _make_liner_mandate("fl_dir", loop3)
	ai_a.set_initial_start_ticks({"fl_dir": 0})
	wctx_a["current_tick"] = 20
	ai_a.handle_docked_trader_fleet(wctx_a, fl_a, "quanzhou", 20)
	var dest_a: Variant = fl_a.voyage["route"]["destination"] if fl_a.voyage != null else null
	var buys_a: Dictionary = {}
	for g in fl_a.cargo_hold.list_active_goods():
		buys_a[g] = fl_a.cargo_hold.quantity_of(g)

	var fl_d: Fleet.FleetInstance = reg_a.create_fleet(
		"fl_smooth", _acct_idx(led_a, ["trader", "lin_owner"]), ["trader", "lin_owner"],
		"naha", [Fleet.make_ship("sd", ship_types["shachuan"], null, hull_a)["ship"]], wctx_a["sea_chart"], 0, "quanzhou")["fleet"]
	ai_a._mandates["fl_smooth"] = _make_liner_mandate("fl_smooth", loop3)
	ai_a.set_initial_start_ticks({"fl_dir": 0, "fl_smooth": 0})
	ai_a.handle_docked_trader_fleet(wctx_a, fl_d, "naha", 20)
	var dest_d: Variant = fl_d.voyage["route"]["destination"] if fl_d.voyage != null else null

	# (b) Empty reposition
	var ws_b: Dictionary = sec_repo["world_spec"]
	var wctx_b: Dictionary = _build_world_ctx(tmpl, ws_b, {"lin_owner": 100000}, {}, {"enable_shipbuilding": false}, fails)
	var reg_b: Fleet.FleetRegistry = wctx_b["fleet_registry"]
	var led_b: Ledger = wctx_b["ledger"]
	var ai_b: TraderAI = TraderAI.new(t_cfg, null, adv_cfg)
	ai_b._initial_stagger_initialized = true
	ai_b.set_advisor_owner_phases({"lin_owner": 0})
	var fl_b: Fleet.FleetInstance = reg_b.create_fleet(
		"fl_repo", _acct_idx(led_b, ["trader", "lin_owner"]), ["trader", "lin_owner"],
		"quanzhou", [Fleet.make_ship("sb", ship_types["niaochuan"], null, hull_a)["ship"]], wctx_b["sea_chart"], 0, "quanzhou")["fleet"]
	ai_b._mandates["fl_repo"] = _make_liner_mandate("fl_repo", loop3)
	ai_b.set_initial_start_ticks({"fl_repo": 0})
	wctx_b["current_tick"] = 20
	ai_b.handle_docked_trader_fleet(wctx_b, fl_b, "quanzhou", 20)
	var dest_b: Variant = fl_b.voyage["route"]["destination"] if fl_b.voyage != null else null
	var empty_repo_cnt_b: int = int(ai_b.telemetry()["liner_empty_reposition_dispatches"])

	# (c) 3-port skip
	var ws_c: Dictionary = sec_skip["world_spec"]
	var wctx_c: Dictionary = _build_world_ctx(tmpl, ws_c, {"lin_owner": 100000}, {}, {"enable_shipbuilding": false}, fails)
	var reg_c: Fleet.FleetRegistry = wctx_c["fleet_registry"]
	var led_c: Ledger = wctx_c["ledger"]
	var qc: int = int(ws_c["qty_scale"])
	var mc: int = int(ws_c["money_scale"])
	var ai_c: TraderAI = TraderAI.new(t_cfg, null, adv_cfg)
	ai_c._initial_stagger_initialized = true
	ai_c.set_advisor_owner_phases({"lin_owner": 0})
	var fl_c: Fleet.FleetInstance = reg_c.create_fleet(
		"fl_skip", _acct_idx(led_c, ["trader", "lin_owner"]), ["trader", "lin_owner"],
		"quanzhou", [Fleet.make_ship("sc", ship_types["niaochuan"], null, hull_a)["ship"]], wctx_c["sea_chart"], 0, "quanzhou")["fleet"]
	fl_c.cargo_hold.deposit_with_total_cost("rice", 10 * qc, 120 * mc, 10, CargoHold.make_lot_age(1, 10))
	ai_c._mandates["fl_skip"] = _make_liner_mandate("fl_skip", loop3)
	ai_c.set_initial_start_ticks({"fl_skip": 0})
	wctx_c["current_tick"] = 20
	ai_c.handle_docked_trader_fleet(wctx_c, fl_c, "quanzhou", 20)
	var dest_c: Variant = fl_c.voyage["route"]["destination"] if fl_c.voyage != null else null
	var skip_cnt_c: int = int(ai_c.telemetry()["liner_skip_stop_dispatches"])

	# (e) ETA redline block
	var ws_e: Dictionary = sec_eta["world_spec"]
	var wctx_e: Dictionary = _build_world_ctx(tmpl, ws_e, {"lin_owner": 100000}, {}, {"enable_shipbuilding": false}, fails)
	var reg_e: Fleet.FleetRegistry = wctx_e["fleet_registry"]
	var led_e: Ledger = wctx_e["ledger"]
	var ai_e: TraderAI = TraderAI.new(t_cfg, null, adv_cfg)
	ai_e._initial_stagger_initialized = true
	var fl_e: Fleet.FleetInstance = reg_e.create_fleet(
		"fl_eta", _acct_idx(led_e, ["trader", "lin_owner"]), ["trader", "lin_owner"],
		"quanzhou", [Fleet.make_ship("se", ship_types["niaochuan"], null, hull_a)["ship"]], wctx_e["sea_chart"], 0, "quanzhou")["fleet"]
	fl_e.cargo_hold.deposit_with_total_cost("tea", 20 * qc, 160 * mc, 1, CargoHold.make_lot_age(1, 1))
	var m_e: Dictionary = _make_liner_mandate("fl_eta", loop3)
	ai_e._mandates["fl_eta"] = m_e
	wctx_e["current_tick"] = 335
	var eta_events: Array = []
	var eta_dispatched: bool = ai_e._try_dispatch_liner(wctx_e, fl_e, "quanzhou", 335, m_e, eta_events)

	# (f) + (g) Repairing skip + Circuit Breaker
	var ws_cb: Dictionary = sec_cb["world_spec"]
	var wctx_cb: Dictionary = _build_world_ctx(tmpl, ws_cb, {"lin_cb": 100000}, {}, {"enable_shipbuilding": false}, fails)
	var reg_cb: Fleet.FleetRegistry = wctx_cb["fleet_registry"]
	var led_cb: Ledger = wctx_cb["ledger"]
	var adv_cb_cfg: Dictionary = _build_advisor_config(tmpl, ws_cb, adv_over, fails)
	var ai_cb: TraderAI = TraderAI.new(t_cfg, null, adv_cb_cfg)
	ai_cb._initial_stagger_initialized = true
	ai_cb.set_advisor_owner_phases({"lin_cb": 0})
	var sh_cb_spec: Dictionary = ship_types["niaochuan"]
	var fl_cb: Fleet.FleetInstance = reg_cb.create_fleet(
		"fl_cb", _acct_idx(led_cb, ["trader", "lin_cb"]), ["trader", "lin_cb"],
		"quanzhou", [Fleet.make_ship("scb", sh_cb_spec, null, hull_a, 50 * hull_a)["ship"]], wctx_cb["sea_chart"], 0, "quanzhou")["fleet"]
	fl_cb.start_repair(25, {"scb": int(fl_cb.ships[0]["max_hull_raw"])})
	ai_cb._mandates["fl_cb"] = _make_liner_mandate("fl_cb", loop3)
	ai_cb.set_initial_start_ticks({"fl_cb": 0})

	wctx_cb["current_tick"] = 15
	ai_cb.handle_docked_trader_fleet(wctx_cb, fl_cb, "quanzhou", 15)
	var streak_during_repair: int = int(ai_cb._liner_unprofitable_streak.get("fl_cb", 0))

	wctx_cb["current_tick"] = 30
	ai_cb.handle_docked_trader_fleet(wctx_cb, fl_cb, "quanzhou", 30)
	var streak_pre_12: int = int(ai_cb._liner_unprofitable_streak.get("fl_cb", 0))

	wctx_cb["current_tick"] = 37
	ai_cb.handle_docked_trader_fleet(wctx_cb, fl_cb, "quanzhou", 37)
	var streak_1: int = int(ai_cb._liner_unprofitable_streak.get("fl_cb", 0))

	wctx_cb["current_tick"] = 49
	ai_cb.handle_docked_trader_fleet(wctx_cb, fl_cb, "quanzhou", 49)
	var triggers_after_cb: int = int(ai_cb.telemetry()["liner_circuit_breaker_triggers"])
	var m_after_cb: Variant = ai_cb.mandate_of("fl_cb")
	var role_after_cb: Variant = null if m_after_cb == null else (m_after_cb as Dictionary)["role"]

	reg_cb.create_fleet(
		"fl_cb2", _acct_idx(led_cb, ["trader", "lin_cb"]), ["trader", "lin_cb"],
		"ningbo", [Fleet.make_ship("scb2", sh_cb_spec, null, hull_a)["ship"]], wctx_cb["sea_chart"], 0, "quanzhou")
	var fl_cb2: Fleet.FleetInstance = reg_cb.get_fleet("fl_cb2")
	ai_cb._mandates["fl_cb2"] = _make_liner_mandate("fl_cb2", loop3)
	ai_cb.set_initial_start_ticks({"fl_cb": 0, "fl_cb2": 0})
	ai_cb._liner_unprofitable_streak["fl_cb2"] = 1
	ai_cb._liner_last_fail_mark["fl_cb2"] = ["quanzhou", 0, 10]
	wctx_cb["current_tick"] = 65
	ai_cb.handle_docked_trader_fleet(wctx_cb, fl_cb2, "ningbo", 65)
	var triggers_during_cooldown: int = int(ai_cb.telemetry()["liner_circuit_breaker_triggers"])

	var per_good_micro: Dictionary = {}
	var w_sp: Dictionary = (wctx_a["config"] as Dictionary)["per_good_cargo_spaces"]
	for g_v in tracked:
		var gs: String = String(g_v)
		per_good_micro[gs] = _round_space_micro(BigFrac.from_int_frac(w_sp[gs]))
	var i_qz: TraderIntel.CityMarketIntel = TraderIntel.capture_live_city_intel(wctx_a, "quanzhou", 20)["intel"]
	var i_nb: TraderIntel.CityMarketIntel = TraderIntel.capture_live_city_intel(wctx_a, "ningbo", 20)["intel"]
	var int_fast: Dictionary = TraderRoutePlanner.fast_screen_route_int({
		"origin_intel": i_qz,
		"dest_intel": i_nb,
		"remaining_space_micro": 100 * TraderRoutePlanner.SCREEN_SPACE_SCALE,
		"available_cash_raw": 100000 * mc,
		"unlimited_cash": false,
		"per_good_spaces_micro": per_good_micro,
		"default_space_micro": TraderRoutePlanner.SCREEN_SPACE_SCALE,
		"leftover_goods": null,
		"config": t_cfg,
		"voyage_days_scaled": 0,
	})

	return {
		"direct": {
			"world_spec": ws_a,
			"dest": dest_a,
			"buys_raw": buys_a,
			"smooth_entry_dest": dest_d,
			"fast_screen_int_net": int(int_fast["est_net_profit_raw"]),
		},
		"reposition": {
			"world_spec": ws_b,
			"dest": dest_b,
			"empty_repo_dispatches": empty_repo_cnt_b,
		},
		"skip_stop": {
			"world_spec": ws_c,
			"dest": dest_c,
			"skip_stop_dispatches": skip_cnt_c,
		},
		"eta_redline": {
			"world_spec": ws_e,
			"dispatched": eta_dispatched,
		},
		"circuit_breaker": {
			"world_spec": ws_cb,
			"streak_during_repair": streak_during_repair,
			"streak_pre_12": streak_pre_12,
			"streak_1": streak_1,
			"triggers_after_cb": triggers_after_cb,
			"role_after_cb": role_after_cb,
			"triggers_during_cooldown": triggers_during_cooldown,
		},
	}


# ---------------------------------------------------------------- Section 4: 帳本增量游標掃描與封存

static func _post_ledger_txs(led: Ledger, rnd: int, txs: Array) -> void:
	for row_v in txs:
		var row: Array = row_v
		var cat_i: int = Ledger.CATEGORY_VALUES.find(String(row[0]).to_lower())
		var f_idx: int = _acct_idx(led, row[1])
		var t_idx: int = _acct_idx(led, row[2])
		var amt: int = int(row[3])
		var memo: String = String(row[4])
		led.transfer(rnd, Ledger.make_spec(cat_i, f_idx, t_idx, amt, Ledger.ExpenseNature.ACTIVE, memo))


static func _run_section4(sec: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var trader_cash: Dictionary = {}
	for tid_v in (sec["traders"] as Array):
		trader_cash[String(tid_v)] = 100000
	var wctx: Dictionary = _build_world_ctx(tmpl, sec["world_spec"], trader_cash, {}, {"enable_shipbuilding": false}, fails)
	if wctx.is_empty():
		return {}

	var led: Ledger = wctx["ledger"]
	_post_ledger_txs(led, 1, sec["batch1"])

	var t_cfg: Dictionary = _build_trader_config(tmpl, {}, null, fails)
	var ai: TraderAI = TraderAI.new(t_cfg)
	ai._accumulate_operating_net_from_ledger(wctx)
	var cursor_b1: int = ai.exp_ledger_cursor()
	var pending_b1: Dictionary = {}
	for k_v in _sorted_keys(ai._pending_review_operating_net_raw):
		pending_b1[String(k_v)] = int(ai._pending_review_operating_net_raw[k_v])

	led.archive_entries(int(sec["archive_count"]))
	_post_ledger_txs(led, 2, sec["batch2"])
	var final_raw: Dictionary = ai._advance_recent_operating_net_by_trader(wctx)
	var final_out: Dictionary = {}
	for k_v in _sorted_keys(final_raw):
		final_out[String(k_v)] = int(final_raw[k_v])

	return {
		"world_spec": sec["world_spec"],
		"traders": sec["traders"],
		"batch1": sec["batch1"],
		"archive_count": int(sec["archive_count"]),
		"batch2": sec["batch2"],
		"cursor_after_b1": cursor_b1,
		"pending_after_b1": pending_b1,
		"final_operating_net": final_out,
		"cursor_after_b2": ai.exp_ledger_cursor(),
	}


# ---------------------------------------------------------------- Section 5: 4 道擴編護欄與舊制買船

static func _run_section5(sec: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var ws: Dictionary = sec["world_spec"]
	var money_scale: int = int(ws["money_scale"])
	var wctx: Dictionary = _build_world_ctx(tmpl, ws, sec["trader_cash"], {}, {"enable_shipbuilding": false}, fails)
	if wctx.is_empty():
		return {}

	var led: Ledger = wctx["ledger"]
	var reg: Fleet.FleetRegistry = wctx["fleet_registry"]
	var chart: SeaChart = wctx["sea_chart"]
	var ship_types: Dictionary = tmpl["ship_types"]
	var hull_scale: int = int((wctx["config"] as Dictionary)["hull_scale"])

	var deltas: Dictionary = sec["seed_mkt_deltas_whole"]
	var city_idx: int = _acct_idx(led, ["city", "quanzhou"])
	for tid_v in _sorted_keys(deltas):
		var tid: String = String(tid_v)
		var dw: int = int(deltas[tid_v])
		var tr_idx: int = _acct_idx(led, ["trader", tid])
		var from_i: int = city_idx if dw >= 0 else tr_idx
		var to_i: int = tr_idx if dw >= 0 else city_idx
		var amt_raw: int = (dw if dw >= 0 else -dw) * money_scale
		led.transfer(1, Ledger.make_spec(
			Ledger.MoneyFlowCategory.MARKET_TRADE, from_i, to_i, amt_raw,
			Ledger.ExpenseNature.ACTIVE, "seed_%s" % tid))

	var exp_override: Dictionary = {
		"enabled": true,
		"review_interval_days": 60,
		"min_recent_trade_load_ratio": [82, 100],
		"max_ships_per_fleet": 8,
		"cash_reserve_after_purchase": 24000,
		"ship_purchase_cost_by_type": {"niaochuan": 3500},
		"max_new_ships_per_trader_per_review": 1,
		"min_trips_since_last_expansion": 6,
		"working_capital_per_existing_ship": 2500,
		"require_retained_earnings_only": true,
		"require_positive_recent_operating_profit": true,
	}
	var t_cfg: Dictionary = _build_trader_config(tmpl, {}, exp_override, fails)
	var ai: TraderAI = TraderAI.new(t_cfg)

	var st_niao: Dictionary = ship_types["niaochuan"]
	var st_seki: Dictionary = ship_types["sekibune"]
	reg.create_fleet("fl_few", _acct_idx(led, ["trader", "o_few_trips"]), ["trader", "o_few_trips"], "quanzhou", [Fleet.make_ship("s_few", st_niao, null, hull_scale)["ship"]], chart, 0, "quanzhou")
	reg.create_fleet("fl_low", _acct_idx(led, ["trader", "o_low_load"]), ["trader", "o_low_load"], "quanzhou", [Fleet.make_ship("s_low", st_niao, null, hull_scale)["ship"]], chart, 0, "quanzhou")
	reg.create_fleet("fl_war", _acct_idx(led, ["trader", "o_warship"]), ["trader", "o_warship"], "quanzhou", [Fleet.make_ship("s_war", st_seki, null, hull_scale)["ship"]], chart, 0, "quanzhou")
	var m8_ships: Array = []
	for i in range(8):
		m8_ships.append(Fleet.make_ship("s_m%d" % i, st_niao, null, hull_scale)["ship"])
	reg.create_fleet("fl_max", _acct_idx(led, ["trader", "o_max_ships"]), ["trader", "o_max_ships"], "quanzhou", m8_ships, chart, 0, "quanzhou")
	reg.create_fleet("fl_neg", _acct_idx(led, ["trader", "o_neg_net"]), ["trader", "o_neg_net"], "quanzhou", [Fleet.make_ship("s_neg", st_niao, null, hull_scale)["ship"]], chart, 0, "quanzhou")
	reg.create_fleet("fl_ret", _acct_idx(led, ["trader", "o_low_ret"]), ["trader", "o_low_ret"], "quanzhou", [Fleet.make_ship("s_ret", st_niao, null, hull_scale)["ship"]], chart, 0, "quanzhou")
	reg.create_fleet("fl_wc", _acct_idx(led, ["trader", "o_low_wc"]), ["trader", "o_low_wc"], "quanzhou", [Fleet.make_ship("s_wc", st_niao, null, hull_scale)["ship"]], chart, 0, "quanzhou")
	reg.create_fleet("fl_win_lo", _acct_idx(led, ["trader", "o_winner"]), ["trader", "o_winner"], "quanzhou", [Fleet.make_ship("s_w1", st_niao, null, hull_scale)["ship"]], chart, 0, "quanzhou")
	var fl_hi: Fleet.FleetInstance = reg.create_fleet(
		"fl_win_hi", _acct_idx(led, ["trader", "o_winner"]), ["trader", "o_winner"],
		"quanzhou", [Fleet.make_ship("s_w2", st_niao, null, hull_scale)["ship"]], chart, 0, "quanzhou")["fleet"]

	fl_hi.cargo_hold.deposit_with_total_cost("rice", 500, 50 * money_scale, 0, null, 48 * money_scale)

	var wd: Dictionary = sec["window_data"]
	for fid_v in wd:
		var fid: String = String(fid_v)
		var pair: Array = wd[fid_v]
		ai._exp_window_trade_dispatches[fid] = int(pair[0])
		ai._exp_window_trade_load_sum[fid] = BigFrac.from_text_pair(pair[1])
	ai._get_fleet_stats(fl_hi)["goods_bought_qty_raw"] = 777

	var r59: Dictionary = ai.review_fleet_expansions(wctx, 59)
	var r60: Dictionary = ai.review_fleet_expansions(wctx, 60)
	var evs: Array = []
	evs.append_array(r59["accounting_events"])
	evs.append_array(r60["accounting_events"])

	var pending_keys: Array = _sorted_keys(ai.pending_ship_expansion_snapshot())
	var f_tel: Dictionary = ai.fleet_telemetry_snapshot()

	return {
		"world_spec": ws,
		"seed_mkt_deltas_whole": deltas,
		"trader_cash": sec["trader_cash"],
		"window_data": wd,
		"added_day59": int(r59["added_now"]),
		"added_day60": int(r60["added_now"]),
		"fl_win_hi_ships": fl_hi.ships.size(),
		"fl_win_hi_new_ship_crew": int(fl_hi.ships[1]["crew_count"]) if fl_hi.ships.size() > 1 else 0,
		"fl_few_retained_trips": int(ai._exp_window_trade_dispatches.get("fl_few", 0)),
		"pending_after": pending_keys,
		"added_ship_crews": ai.added_ship_crews(),
		"fl_win_hi_cargo_cost_raw": fl_hi.cargo_hold.total_cost_of("rice"),
		"fl_win_hi_goods_bought_raw": int((f_tel["fl_win_hi"] as Dictionary)["goods_bought_qty_raw"]),
		"accounting_events": _normalize_events(evs),
		"o_winner_bal_raw": led.balance_of(_acct_idx(led, ["trader", "o_winner"])),
		"mars_bal_raw": led.balance_of(Ledger.MARS_POOL_INDEX),
	}


# ---------------------------------------------------------------- Section 6: L4C 尋港下單、領船與逾期導航

static func _complete_sb_order_physically(
		sbm: Shipbuilding,
		wctx: Dictionary,
		order_id: String,
		start_day: int,
		tpd: int,
		forced_ready_day: Variant = null) -> Dictionary:
	sbm.activate_pending_orders(wctx, start_day, start_day * tpd)
	var day: int = start_day
	var margin_evs: Array = []
	for _i in range(MAX_SB_FINISH_ITERATIONS):
		var cur_ord: Dictionary = sbm.get_order(order_id)
		if String(cur_ord["status"]) == Shipbuilding.STATUS_READY_FOR_PICKUP:
			break
		var step_res: Dictionary = sbm.run_daily_settlement_step(wctx, day, {})
		for ev in step_res["accounting_events"]:
			if String((ev as Dictionary)["kind"]) == Shipbuilding.EVENT_SHIPBUILDING_MARGIN_SPLIT:
				margin_evs.append(ev)
		cur_ord = sbm.get_order(order_id)
		if String(cur_ord["status"]) == Shipbuilding.STATUS_READY_FOR_PICKUP:
			break
		day += 1
	if forced_ready_day != null:
		sbm.get_order(order_id)["ready_day"] = int(forced_ready_day)
	return {"finish_day": day, "margin_events": margin_evs}


static func _run_section6(sec: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var ws: Dictionary = sec["world_spec"]
	var money_scale: int = int(ws["money_scale"])
	var tpd: int = int(ws["ticks_per_day"])
	var trader_cash: Dictionary = sec["trader_cash"]
	var wctx: Dictionary = _build_world_ctx(tmpl, ws, trader_cash, {}, {"enable_shipbuilding": true}, fails)
	if wctx.is_empty():
		return {}

	var led: Ledger = wctx["ledger"]
	var reg: Fleet.FleetRegistry = wctx["fleet_registry"]
	var chart: SeaChart = wctx["sea_chart"]
	var sbm: Shipbuilding = wctx["shipbuilding_manager"]
	var ship_types: Dictionary = tmpl["ship_types"]
	var hull_scale: int = int((wctx["config"] as Dictionary)["hull_scale"])

	var exp_override: Dictionary = {
		"enabled": true,
		"review_interval_days": 60,
		"min_recent_trade_load_ratio": [82, 100],
		"max_ships_per_fleet": 8,
		"cash_reserve_after_purchase": 24000,
		"ship_purchase_cost_by_type": {},
		"max_new_ships_per_trader_per_review": 1,
		"min_trips_since_last_expansion": 6,
		"working_capital_per_existing_ship": 2500,
		"require_retained_earnings_only": true,
		"require_positive_recent_operating_profit": true,
	}
	var t_cfg: Dictionary = _build_trader_config(tmpl, {"initial_stagger_max_ticks": 0}, exp_override, fails)
	var ai: TraderAI = TraderAI.new(t_cfg)
	ai._initial_stagger_initialized = true

	var city_qz_idx: int = _acct_idx(led, ["city", "quanzhou"])
	var op_seed_whole: int = int(sec["op_seed_whole"])
	for tid_v in _sorted_keys(trader_cash):
		var tid: String = String(tid_v)
		led.transfer(1, Ledger.make_spec(
			Ledger.MoneyFlowCategory.MARKET_TRADE, city_qz_idx, _acct_idx(led, ["trader", tid]),
			op_seed_whole * money_scale, Ledger.ExpenseNature.ACTIVE, "op_%s" % tid))

	var fl_deep: Fleet.FleetInstance = reg.create_fleet(
		"fl_sb_deep", _acct_idx(led, ["trader", "sb_deep"]), ["trader", "sb_deep"],
		"quanzhou", [Fleet.make_ship("s_sbd", ship_types["fuchuan"], null, hull_scale)["ship"]], chart, 0, "quanzhou")["fleet"]
	var fl_seek: Fleet.FleetInstance = reg.create_fleet(
		"fl_sb_seek", _acct_idx(led, ["trader", "sb_seek"]), ["trader", "sb_seek"],
		"naha", [Fleet.make_ship("s_sbs", ship_types["fuchuan"], null, hull_scale)["ship"]], chart, 0, "naha")["fleet"]
	var fl_over_pig: Fleet.FleetInstance = reg.create_fleet(
		"fl_over_pig", _acct_idx(led, ["trader", "sb_over"]), ["trader", "sb_over"],
		"quanzhou", [Fleet.make_ship("s_op1", ship_types["niaochuan"], null, hull_scale)["ship"]], chart, 0, "quanzhou")["fleet"]
	var fl_over_emp: Fleet.FleetInstance = reg.create_fleet(
		"fl_over_emp", _acct_idx(led, ["trader", "sb_over2"]), ["trader", "sb_over2"],
		"ningbo", [Fleet.make_ship("s_oe1", ship_types["niaochuan"], null, hull_scale)["ship"]], chart, 0, "quanzhou")["fleet"]

	ai._exp_window_trade_dispatches["fl_sb_deep"] = 6
	ai._exp_window_trade_load_sum["fl_sb_deep"] = BigFrac.make_ints(570, 100)
	ai._exp_window_trade_dispatches["fl_sb_seek"] = 6
	ai._exp_window_trade_load_sum["fl_sb_seek"] = BigFrac.make_ints(570, 100)

	wctx["active_round_index"] = 59 + DAY_OFFSET_TO_ROUND
	wctx["current_tick"] = 60 * tpd
	var exp60: Dictionary = ai.review_fleet_expansions(wctx, 60)
	var added_at_60: int = int(exp60["added_now"])
	var prepay_events: Array = []
	for ev_v in (exp60["accounting_events"] as Array):
		var ev: Dictionary = ev_v
		if String(ev["kind"]) == Shipbuilding.EVENT_SHIPBUILDING_PREPAYMENT:
			prepay_events.append(ev)

	var deep_orders: Array = sbm.list_orders(null, null, "fl_sb_deep")
	var deep_ord_id: String = String((deep_orders[0] as Dictionary)["order_id"])
	var comp_res: Dictionary = _complete_sb_order_physically(sbm, wctx, deep_ord_id, 60, tpd)
	var finish_day: int = int(comp_res["finish_day"])
	var build_margin_events: Array = comp_res["margin_events"]

	wctx["active_round_index"] = finish_day
	wctx["current_tick"] = finish_day * tpd + 20
	ai.set_initial_start_ticks({"fl_sb_deep": 0, "fl_sb_seek": 0, "fl_over_pig": 0, "fl_over_emp": 0})
	var claim_d_res: Dictionary = ai.handle_docked_trader_fleet(wctx, fl_deep, "quanzhou", int(wctx["current_tick"]))
	var deep_ships_after_claim: int = fl_deep.ships.size()
	var claim_events: Array = []
	claim_events.append_array(build_margin_events)
	for ev_v in (claim_d_res["accounting_events"] as Array):
		var ev2: Dictionary = ev_v
		var k2: String = String(ev2["kind"])
		if k2 == Shipbuilding.EVENT_SHIPBUILDING_MARGIN_SPLIT or k2 == Shipbuilding.EVENT_REATTRIBUTE_CAPEX:
			claim_events.append(ev2)

	# Case (c): 30-day seek redirect
	wctx["active_round_index"] = 89 + DAY_OFFSET_TO_ROUND
	wctx["current_tick"] = 90 * tpd + 20
	ai.handle_docked_trader_fleet(wctx, fl_seek, "naha", int(wctx["current_tick"]))
	var seek_dest: Variant = fl_seek.voyage["route"]["destination"] if fl_seek.voyage != null else null
	var seek_redirects: int = int(sbm.telemetry()["seek_order_redirects"])

	# Case (d): 14-day overdue redirect
	var o_pig_r: Dictionary = sbm.place_order(wctx, "macau", ["trader", "sb_over"], "niaochuan", "fl_over_pig", 70)
	var o_pig_id: String = String((o_pig_r["order"] as Dictionary)["order_id"])
	_complete_sb_order_physically(sbm, wctx, o_pig_id, 70, tpd, 76)

	var o_emp_r: Dictionary = sbm.place_order(wctx, "macau", ["trader", "sb_over2"], "niaochuan", "fl_over_emp", 70)
	var o_emp_id: String = String((o_emp_r["order"] as Dictionary)["order_id"])
	_complete_sb_order_physically(sbm, wctx, o_emp_id, 70, tpd, 76)

	wctx["active_round_index"] = 88 + DAY_OFFSET_TO_ROUND
	wctx["current_tick"] = 89 * tpd + 20
	ai.handle_docked_trader_fleet(wctx, fl_over_emp, "ningbo", int(wctx["current_tick"]))
	var over_emp_day89_redirects: int = int(sbm.telemetry()["overdue_pickup_redirects"])

	wctx["active_round_index"] = 89 + DAY_OFFSET_TO_ROUND
	wctx["current_tick"] = 90 * tpd + 40
	ai.handle_docked_trader_fleet(wctx, fl_over_pig, "quanzhou", int(wctx["current_tick"]))
	var pig_dest: Variant = fl_over_pig.voyage["route"]["destination"] if fl_over_pig.voyage != null else null
	var pig_has_cargo: bool = fl_over_pig.cargo_hold.has_active_cargo()

	fl_over_emp.set_dock_timing_state(0, 0, 0)
	fl_over_emp._status = Fleet.STATUS_DOCKED
	fl_over_emp._current_port_id = "ningbo"
	fl_over_emp._voyage = null
	ai._last_arrival_processed_tick.erase("fl_over_emp")
	ai._idle_next_check_tick.erase("fl_over_emp")
	ai.handle_docked_trader_fleet(wctx, fl_over_emp, "ningbo", int(wctx["current_tick"]))
	var emp_dest: Variant = fl_over_emp.voyage["route"]["destination"] if fl_over_emp.voyage != null else null
	var emp_has_cargo: bool = fl_over_emp.cargo_hold.has_active_cargo()

	return {
		"world_spec": ws,
		"op_seed_whole": op_seed_whole,
		"trader_cash": trader_cash,
		"added_at_60": added_at_60,
		"finish_day": finish_day,
		"prepay_events": _normalize_events(prepay_events),
		"deep_ships_after_claim": deep_ships_after_claim,
		"deep_new_ship_crew": int(fl_deep.ships[1]["crew_count"]),
		"claim_events": _normalize_events(claim_events),
		"seek_dest": seek_dest,
		"seek_redirects": seek_redirects,
		"over_emp_day89_redirects": over_emp_day89_redirects,
		"pig_dest": pig_dest,
		"pig_has_cargo": pig_has_cargo,
		"emp_dest": emp_dest,
		"emp_has_cargo": emp_has_cargo,
		"final_overdue_redirects": int(sbm.telemetry()["overdue_pickup_redirects"]),
	}


# ---------------------------------------------------------------- Section 7: 統銷卸貨與雙重守恆

static func _run_section7(sec: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var ws: Dictionary = sec["world_spec"]
	var money_scale: int = int(ws["money_scale"])
	var qty_scale: int = int(ws["qty_scale"])
	var tpd: int = int(ws["ticks_per_day"])
	var trader_cash: Dictionary = sec["trader_cash"]
	var player_cash: Dictionary = sec["player_cash"]
	var wctx: Dictionary = _build_world_ctx(tmpl, ws, trader_cash, player_cash, {"enable_shipbuilding": true}, fails)
	if wctx.is_empty():
		return {}

	var led: Ledger = wctx["ledger"]
	var reg: Fleet.FleetRegistry = wctx["fleet_registry"]
	var chart: SeaChart = wctx["sea_chart"]
	var wh_reg: WarehouseRegistry = wctx["warehouses"]
	var sbm: Shipbuilding = wctx["shipbuilding_manager"]
	var qz_ctx: Dictionary = (wctx["cities"] as Dictionary)["quanzhou"]
	var qz_mkt: Market = qz_ctx["market"]
	var book: BuyOrders = qz_ctx["buy_order_book"]
	var ship_types: Dictionary = tmpl["ship_types"]
	var hull_scale: int = int((wctx["config"] as Dictionary)["hull_scale"])

	var sell_fu: Dictionary = (ship_types["fuchuan"] as Dictionary).duplicate(true)
	sell_fu["cargo_capacity"] = IntFrac.make(SELL_FUCHUAN_CAP, 1)
	var fl_sell: Fleet.FleetInstance = reg.create_fleet(
		"fl_sell", _acct_idx(led, ["trader", "seller"]), ["trader", "seller"],
		"quanzhou", [Fleet.make_ship("s_u1", sell_fu, null, hull_scale)["ship"]], chart, 0, "quanzhou")["fleet"]
	fl_sell.cargo_hold.deposit_with_total_cost("tea", 30 * qty_scale, 150 * money_scale, 0)
	fl_sell.cargo_hold.deposit_with_total_cost("rice", 30 * qty_scale, 150 * money_scale, 0)
	fl_sell.cargo_hold.deposit_with_total_cost("timber", 25 * qty_scale, 100 * money_scale, 0)

	var fl_self: Fleet.FleetInstance = reg.create_fleet(
		"fl_self", _acct_idx(led, ["player", "player_self"]), ["player", "player_self"],
		"quanzhou", [Fleet.make_ship("s_uself", ship_types["niaochuan"], null, hull_scale)["ship"]], chart, 0, "quanzhou")["fleet"]
	fl_self.cargo_hold.deposit_with_total_cost("cloth", 10 * qty_scale, 50 * money_scale, 0)

	var p_wh_ids: Dictionary = {}
	for pid_v in _sorted_keys(player_cash):
		var pid: String = String(pid_v)
		wh_reg.create_warehouse(Warehouse.OwnerType.PLAYER, "quanzhou", pid)
		p_wh_ids[pid] = BuyOrders.make_warehouse_id(Warehouse.OwnerType.PLAYER, "quanzhou", pid)

	book.create_order(
		["player", "player_self"], BuyOrders.PURPOSE_PLAYER_ORDER, "ws_self", "cloth",
		20 * qty_scale, [999, 1], 1, 1, p_wh_ids["player_self"], "ord_self_cloth")
	book.create_order(
		["player", "player_rich"], BuyOrders.PURPOSE_PLAYER_ORDER, "ws_hi", "tea",
		5 * qty_scale, [25, 1], 1, 1, p_wh_ids["player_rich"], "ord_hi_tea")
	var tea_mkt_px: PackedInt64Array = qz_mkt.current_price("tea")
	book.create_order(
		["player", "player_rich"], BuyOrders.PURPOSE_PLAYER_ORDER, "ws_tie", "tea",
		6 * qty_scale, tea_mkt_px, 1, 1, p_wh_ids["player_rich"], "ord_tie_tea")
	book.create_order(
		["player", "player_1"], BuyOrders.PURPOSE_PLAYER_ORDER, "ws_p1", "rice",
		25 * qty_scale, [103, 10], 1, 1, p_wh_ids["player_1"], "ord_player_rice")

	reg.create_fleet(
		"fl_other_sb", _acct_idx(led, ["trader", "other_t"]), ["trader", "other_t"],
		"quanzhou", [Fleet.make_ship("s_other_sb", ship_types["niaochuan"], null, hull_scale)["ship"]], chart, 0, "quanzhou")
	var sb_place: Dictionary = sbm.place_order(wctx, "quanzhou", ["trader", "other_t"], "niaochuan", "fl_other_sb", 1)
	var sb_ord: Dictionary = sb_place["order"]
	sbm.activate_pending_orders(wctx, 1, tpd)
	var sb_timber_ord_id: String = String((sb_ord["buy_order_ids_by_good"] as Dictionary)["timber"])

	var t_cfg: Dictionary = _build_trader_config(tmpl, {}, null, fails)
	var ai: TraderAI = TraderAI.new(t_cfg)
	var z_bf: Array = BigFrac.zero()
	var r_cloth: Dictionary = ai._sell_fleet_cargo_at_port(wctx, fl_self, "quanzhou", "cloth", 10 * qty_scale, z_bf, z_bf)
	var r_tea: Dictionary = ai._sell_fleet_cargo_at_port(wctx, fl_sell, "quanzhou", "tea", 30 * qty_scale, z_bf, z_bf)
	var r_rice: Dictionary = ai._sell_fleet_cargo_at_port(wctx, fl_sell, "quanzhou", "rice", 30 * qty_scale, z_bf, z_bf)
	var r_timber: Dictionary = ai._sell_fleet_cargo_at_port(wctx, fl_sell, "quanzhou", "timber", 25 * qty_scale, z_bf, z_bf)

	var all_events: Array = []
	var sb_consumed_delta: Dictionary = {}
	for res in [r_cloth, r_tea, r_rice, r_timber]:
		var d: Dictionary = res
		all_events.append_array(d["accounting_events"])
		for gid_v in (d["shipbuilding_consumed_delta"] as Dictionary):
			sb_consumed_delta[String(gid_v)] = int(sb_consumed_delta.get(gid_v, 0)) + int(d["shipbuilding_consumed_delta"][gid_v])

	var rem_orders: Dictionary = {}
	for oid in ["ord_self_cloth", "ord_hi_tea", "ord_tie_tea", "ord_player_rice", sb_timber_ord_id]:
		if not book.has_order(oid):
			rem_orders[oid] = 0
		else:
			rem_orders[oid] = int(book.get_order(oid)["remaining_qty_raw"])

	Int128Math.clear_error()
	var conserved: bool = led.assert_conservation()
	if not conserved:
		fails.append("section7 Ledger 守恆失敗：%s" % Int128Math.take_error())

	return {
		"world_spec": ws,
		"trader_cash": trader_cash,
		"player_cash": player_cash,
		"tea_mkt_px": _bf_pair(BigFrac.from_int_frac(tea_mkt_px)),
		"sb_order_id": String(sb_ord["order_id"]),
		"sb_timber_ord_id": sb_timber_ord_id,
		"sold_cloth_self_raw": int(r_cloth["sold_qty_raw"]),
		"sold_tea_raw": int(r_tea["sold_qty_raw"]),
		"sold_rice_raw": int(r_rice["sold_qty_raw"]),
		"sold_timber_raw": int(r_timber["sold_qty_raw"]),
		"shipbuilding_consumed_delta": sb_consumed_delta,
		"remaining_orders": rem_orders,
		"player_bal_after_raw": led.balance_of(_acct_idx(led, ["player", "player_1"])),
		"seller_bal_after_raw": led.balance_of(_acct_idx(led, ["trader", "seller"])),
		"sb_ord_timber_gathered_raw": int((sb_ord["physical_received_raw"] as Dictionary).get("timber", 0)),
		"accounting_events": _normalize_events(all_events),
		"ledger_conserved": conserved,
	}


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var t0: int = Time.get_ticks_usec()
	var tmpl: Dictionary = _load_templates(fails)
	var res: Dictionary = {
		"schema_version": int(g["schema_version"]),
		"source_tag": String(g["source_tag"]),
		"module": String(g["module"]),
		"advisor_bridge_and_zero_leakage": _run_section1(g["advisor_bridge_and_zero_leakage"], tmpl, fails),
		"burn_memory_71bit_and_decay": _run_section2(g["burn_memory_71bit_and_decay"], tmpl, fails),
		"liner_o1_dispatch_and_circuit_breaker": _run_section3(g["liner_o1_dispatch_and_circuit_breaker"], tmpl, fails),
		"ledger_cursor_and_archive": _run_section4(g["ledger_cursor_and_archive"], tmpl, fails),
		"fleet_expansion_four_guardrails_and_legacy": _run_section5(g["fleet_expansion_four_guardrails_and_legacy"], tmpl, fails),
		"l4c_shipbuilding_seek_claim_overdue": _run_section6(g["l4c_shipbuilding_seek_claim_overdue"], tmpl, fails),
		"unified_sell_unload_and_accounting_events": _run_section7(g["unified_sell_unload_and_accounting_events"], tmpl, fails),
	}
	var elapsed_us: int = Time.get_ticks_usec() - t0
	print("[M4B] trader_liner_expansion 總耗時: %d.%03d ms" % [elapsed_us / USEC_PER_MS, elapsed_us % USEC_PER_MS])
	return res
