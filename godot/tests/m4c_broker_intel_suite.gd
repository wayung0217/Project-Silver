extends RefCounted
## M4C 批次一測試套件：F2 牙行雙層延遲情報網（broker_intel.gd）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const WarehouseRegistry = preload("res://core/economy/warehouse_registry.gd")
const Market = preload("res://core/economy/market.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const TraderAI = preload("res://core/shipping/trader_ai.gd")
const BrokerIntel = preload("res://core/shipping/broker_intel.gd")

const GOV_INIT_CASH_RAW: int = 1000000
const CITY_INIT_CASH_RAW: int = 50000000
const TRADER_INIT_CASH_RAW: int = 1000000
const MIN_VOYAGE_TICKS: int = 1
const PORT_MIN_STAY_TICKS: int = 0
const USEC_PER_MSEC_HUNDREDTHS: int = 1000

const T0: int = 0
const T10: int = 10
const T12: int = 12
const T14: int = 14
const T15: int = 15
const T20: int = 20
const T24: int = 24
const T27: int = 27
const T28: int = 28
const T50: int = 50
const T181: int = 181
const T220: int = 220
const T360: int = 360
const T720: int = 720
const DEPOSIT_SILK_RAW: int = 5000
const ORDER_QTY_RICE_RAW: int = 2000
const ORDER_QTY_SILK_RAW: int = 1000
const CARGO_RICE_QTY_RAW: int = 4000
const CARGO_RICE_COST_RAW: int = 400000
const HUGE_CONS_NUM: int = 1234567
const HUGE_CONS_DEN: int = 99991
const HUGE_RICE_CONS_INT: int = 2
const ROUND_TWO: int = 2


static func _sorted_keys(d: Dictionary) -> Array:
	var keys: Array = d.keys()
	keys.sort()
	return keys


static func _bf_pair(bf: Array) -> Array:
	return [BigInt.to_text(bf[0]), BigInt.to_text(bf[1])]


static func _int_pair(pair: Array) -> PackedInt64Array:
	return IntFrac.make(int(pair[0]), int(pair[1]))


static func _serialize_cfg(cfg: Dictionary) -> Dictionary:
	return {
		"enabled": bool(cfg["enabled"]),
		"seed_initial_world_snapshots": bool(cfg["seed_initial_world_snapshots"]),
		"reversion_horizon_days": int(cfg["reversion_horizon_days"]),
		"stale_specialty_target_days": _bf_pair(cfg["stale_specialty_target_days"]),
		"stale_non_specialty_target_days": _bf_pair(cfg["stale_non_specialty_target_days"]),
		"unknown_port_fallback_daily_demand": _bf_pair(cfg["unknown_port_fallback_daily_demand"]),
		"global_broadcast_buy_orders": bool(cfg["global_broadcast_buy_orders"]),
		"enable_local_departure_chalkboard": bool(cfg["enable_local_departure_chalkboard"]),
		"local_departure_projection_weight": _bf_pair(cfg["local_departure_projection_weight"]),
		"local_departure_horizon_days": int(cfg["local_departure_horizon_days"]),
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
			fails.append("broker_intel: Pricing.make_profile 失敗（%s）：%s" % [gid, Int128Math.take_error()])
			return null
		profs[gid] = p
	return Pricing.new(profs, qty_scale)


static func _build_world_ctx(world_spec: Dictionary, stock_override: Variant, fails: Array) -> Dictionary:
	Int128Math.clear_error()
	var qty_scale: int = int(world_spec["qty_scale"])
	var money_scale: int = int(world_spec["money_scale"])
	var tpd: int = int(world_spec["ticks_per_day"])
	var pm: Pricing = _build_pricing(world_spec["price_model"], qty_scale, fails)
	if pm == null:
		return {}

	var cities_spec: Dictionary = world_spec["cities"]
	var nodes: Array = []
	for cid_v in _sorted_keys(cities_spec):
		nodes.append([String(cid_v), SeaChart.NODE_PORT])
	var lanes: Array = []
	for lane_v in (world_spec["lanes"] as Array):
		var ln: Dictionary = lane_v
		var u: String = String(ln["from"])
		var v: String = String(ln["to"])
		var dist: PackedInt64Array = IntFrac.from_int(int(ln["distance_cells"]))
		lanes.append(SeaChart.make_lane(u, v, dist, IntFrac.zero())["lane"])
		lanes.append(SeaChart.make_lane(v, u, dist, IntFrac.zero())["lane"])
	var chart_res: Dictionary = SeaChart.create(nodes, lanes)
	if not bool(chart_res.get("ok", false)):
		fails.append("broker_intel: SeaChart.create 失敗")
		return {}
	var chart: SeaChart = chart_res["chart"]

	var led: Ledger = Ledger.new(money_scale, false)
	var gov_ref: Array = world_spec["gov_account"]
	var gov_idx: int = led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(gov_ref[0]), String(gov_ref[1]), GOV_INIT_CASH_RAW)
	var trader_idxs: Dictionary = {}
	for tid_v in (world_spec["traders"] as Array):
		var tid: String = String(tid_v)
		trader_idxs[tid] = led.register_account(Ledger.AccountType.TRADER, tid, TRADER_INIT_CASH_RAW)

	var wh_reg: WarehouseRegistry = WarehouseRegistry.new(qty_scale, money_scale)
	var reg: Fleet.FleetRegistry = Fleet.FleetRegistry.new(qty_scale, money_scale)
	var tax_if: PackedInt64Array = _int_pair(world_spec["trade_tax_rate"])
	var cts_if: PackedInt64Array = _int_pair(world_spec["city_tax_share"])
	var cities_ctx: Dictionary = {}

	for cid_v in _sorted_keys(cities_spec):
		var cid: String = String(cid_v)
		var cs: Dictionary = cities_spec[cid]
		var c_ref: Array = cs["city_account"]
		var c_idx: int = led.register_account(Ledger.ACCOUNT_TYPE_VALUES.find(c_ref[0]), String(c_ref[1]), CITY_INIT_CASH_RAW)
		var wh: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.CITY, cid, cid)
		var stk_src: Dictionary = (stock_override as Dictionary)[cid] if stock_override is Dictionary else (cs["stocks_raw"] as Dictionary)
		for gid_v in _sorted_keys(stk_src):
			var q_raw: int = int(stk_src[gid_v])
			if q_raw > 0:
				wh.deposit_with_total_cost(String(gid_v), q_raw, q_raw, q_raw)

		var dc_if: Dictionary = {}
		var dc_src: Dictionary = cs["daily_consumption"]
		for gid_v in _sorted_keys(dc_src):
			dc_if[String(gid_v)] = _int_pair(dc_src[gid_v])
		var spec_set: Dictionary = {}
		for g_v in (cs["specialties"] as Array):
			spec_set[String(g_v)] = true
		var mkt: Market = Market.create(cid, led, c_idx, c_idx, gov_idx, wh, pm, tax_if, dc_if, spec_set, null, cts_if)
		if mkt == null:
			fails.append("broker_intel: Market.create 失敗（%s）：%s" % [cid, Int128Math.take_error()])
			return {}
		var book: BuyOrders = BuyOrders.create(cid, qty_scale)
		cities_ctx[cid] = {
			"market": mkt,
			"city_warehouse": wh,
			"buy_order_book": book,
			"tracked_goods": cs["tracked_goods"],
			"city_account": c_ref,
			"active_daily_production_by_good": cs["local_daily_production"],
			"active_workshop_counts_by_good": cs["active_workshop_counts"],
			"total_population": int(cs["total_population"]),
		}

	var st_r: Dictionary = Fleet.make_ship_type(world_spec["ship_type"])
	if not bool(st_r.get("ok", false)):
		fails.append("broker_intel: make_ship_type 失敗：%s" % String(st_r.get("error", "")))
		return {}

	return {
		"config": {
			"qty_scale": qty_scale,
			"money_scale": money_scale,
			"ticks_per_day": tpd,
			"port_min_stay_ticks": PORT_MIN_STAY_TICKS,
			"min_voyage_ticks": MIN_VOYAGE_TICKS,
			"default_good_cargo_space": IntFrac.one(),
			"per_good_cargo_spaces": {},
		},
		"sea_chart": chart,
		"ledger": led,
		"warehouses": wh_reg,
		"fleet_registry": reg,
		"cities": cities_ctx,
		"harbor_lighterage_manager": null,
		"hull_repair_manager": null,
		"shipbuilding_manager": null,
		"accounting_engine": null,
		"current_tick": 0,
		"active_round_index": 1,
		"_ship_type": st_r["ship_type"],
		"_trader_idxs": trader_idxs,
	}


static func _add_fleet(
		w: Dictionary,
		fleet_id: String,
		trader_name: String,
		ship_id: String,
		port_id: String,
		fails: Array,
		arrived_tick: int = 0) -> Fleet.FleetInstance:
	var reg: Fleet.FleetRegistry = w["fleet_registry"]
	var tidx: int = int((w["_trader_idxs"] as Dictionary)[trader_name])
	var sh_r: Dictionary = Fleet.make_ship(ship_id, w["_ship_type"])
	if not bool(sh_r.get("ok", false)):
		fails.append("broker_intel: make_ship 失敗（%s）" % ship_id)
		return null
	var f_r: Dictionary = reg.create_fleet(
		fleet_id, tidx, ["trader", trader_name], port_id, [sh_r["ship"]], w["sea_chart"], arrived_tick)
	if not bool(f_r.get("ok", false)):
		fails.append("broker_intel: create_fleet 失敗（%s）：%s" % [fleet_id, String(f_r.get("error", ""))])
		return null
	return f_r["fleet"]


static func _dispatch(w: Dictionary, fl: Fleet.FleetInstance, dest: String, tick: int, fails: Array) -> void:
	var reg: Fleet.FleetRegistry = w["fleet_registry"]
	var r: Dictionary = reg.depart_fleet(fl.fleet_id, dest, w["sea_chart"], tick, PORT_MIN_STAY_TICKS, MIN_VOYAGE_TICKS, null)
	if not bool(r.get("ok", false)):
		fails.append("broker_intel: depart_fleet 失敗（%s -> %s @ %d）：%s" % [fl.fleet_id, dest, tick, String(r.get("error", ""))])


static func _advance_to_arrival(fl: Fleet.FleetInstance, target_tick: int, fails: Array) -> void:
	if fl.voyage == null:
		fails.append("broker_intel: advance_to_arrival 時無 voyage（%s）" % fl.fleet_id)
		return
	var dep_t: int = int((fl.voyage as Dictionary)["departed_tick"])
	var arrived: bool = false
	for t in range(dep_t + 1, target_tick + 1):
		arrived = fl.advance_voyage_tick(t, MIN_VOYAGE_TICKS)
		if arrived:
			if t != target_tick:
				fails.append("broker_intel: %s 提前於 tick %d 到港（預期 %d）" % [fl.fleet_id, t, target_tick])
			break
	if not arrived:
		fails.append("broker_intel: %s 未於 tick %d 到港" % [fl.fleet_id, target_tick])


static func _snap_ticks(snaps: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for cid_v in _sorted_keys(snaps):
		var cid: String = String(cid_v)
		out[cid] = (snaps[cid] as TraderIntel.CityMarketIntel).observed_tick
	return out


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


static func _run_section1(sec: Dictionary, fails: Array) -> Dictionary:
	var cfg_r: Dictionary = BrokerIntel.make_config(sec["real_config"])
	if not bool(cfg_r.get("ok", false)):
		fails.append("broker_intel sec1: real_config 失敗")
		return {}
	for ic_v in (sec["invalid_configs"] as Array):
		var ic: Dictionary = ic_v
		var br: Dictionary = BrokerIntel.make_config(ic["raw"])
		if bool(br.get("ok", false)):
			fails.append("broker_intel sec1: 非法設定 %s 應拒絕卻通過" % String(ic["name"]))

	var w_on: Dictionary = _build_world_ctx(sec["world_spec"], null, fails)
	if w_on.is_empty():
		return {}
	_add_fleet(w_on, "f1", "alpha", "s1", "quanzhou", fails)
	var net_on: BrokerIntel = BrokerIntel.create(sec["real_config"])["network"]
	net_on.initialize_world(w_on, T0)

	var cfg_off_raw: Dictionary = (sec["real_config"] as Dictionary).duplicate(true)
	cfg_off_raw["seed_initial_world_snapshots"] = false
	cfg_off_raw["enable_local_departure_chalkboard"] = false
	cfg_off_raw["global_broadcast_buy_orders"] = true
	var net_off: BrokerIntel = BrokerIntel.create(cfg_off_raw)["network"]
	net_off.initialize_world(w_on, T0)

	return {
		"real_config": _serialize_cfg(cfg_r["config"]),
		"invalid_configs": sec["invalid_configs"],
		"world_spec": sec["world_spec"],
		"seeded_health": net_on.world_intel_health_snapshot(w_on, T12),
		"unseeded_health": net_off.world_intel_health_snapshot(w_on, T12),
		"seeded_quanzhou_ticks": _snap_ticks(net_on.port_ledger_snapshot("quanzhou")),
		"unseeded_quanzhou_ticks": _snap_ticks(net_off.port_ledger_snapshot("quanzhou")),
	}


static func _run_section2(sec: Dictionary, cfg_template: Dictionary, fails: Array) -> Dictionary:
	var cfg_raw: Dictionary = cfg_template.duplicate(true)
	cfg_raw["enabled"] = true
	cfg_raw["seed_initial_world_snapshots"] = false
	cfg_raw["global_broadcast_buy_orders"] = true
	cfg_raw["enable_local_departure_chalkboard"] = false

	var w: Dictionary = _build_world_ctx(sec["world_spec"], null, fails)
	if w.is_empty():
		return {}
	var f_alpha: Fleet.FleetInstance = _add_fleet(w, "f_alpha", "alpha", "sa", "quanzhou", fails)
	_add_fleet(w, "f_beta", "beta", "sb", "fuzhou", fails)
	var net: BrokerIntel = BrokerIntel.create(cfg_raw)["network"]
	net.initialize_world(w, T0)

	_dispatch(w, f_alpha, "fuzhou", T0, fails)
	net.on_fleet_departure(w, f_alpha, "quanzhou", T0)
	var mailbag_t0: Dictionary = _snap_ticks(net.fleet_mailbag_snapshot("f_alpha"))

	var beta_all_t10: Array = _sorted_keys(net.get_all_city_intel(w, "quanzhou", T10))
	var unk_nb: TraderIntel.CityMarketIntel = net.get_city_intel(w, "ningbo", "quanzhou", T10)

	_advance_to_arrival(f_alpha, T10, fails)
	net.on_fleet_arrival(w, f_alpha, "fuzhou", T10)
	var mailbag_t10: Dictionary = _snap_ticks(net.fleet_mailbag_snapshot("f_alpha"))

	_dispatch(w, f_alpha, "ningbo", T15, fails)
	net.on_fleet_departure(w, f_alpha, "fuzhou", T15)
	_advance_to_arrival(f_alpha, T27, fails)
	net.on_fleet_arrival(w, f_alpha, "ningbo", T27)

	var f_alpha2: Fleet.FleetInstance = _add_fleet(w, "f_alpha2", "alpha", "sa2", "fuzhou", fails)
	_dispatch(w, f_alpha, "quanzhou", T28, fails)
	net.on_fleet_departure(w, f_alpha, "ningbo", T28)
	var qz_wh: Warehouse = (w["cities"]["quanzhou"] as Dictionary)["city_warehouse"]
	qz_wh.deposit_with_total_cost("silk", DEPOSIT_SILK_RAW, DEPOSIT_SILK_RAW, DEPOSIT_SILK_RAW)
	_advance_to_arrival(f_alpha, T50, fails)
	net.on_fleet_arrival(w, f_alpha, "quanzhou", T50)

	_dispatch(w, f_alpha2, "ningbo", T50, fails)
	net.on_fleet_departure(w, f_alpha2, "fuzhou", T50)

	var fz_port_t50: Dictionary = _snap_ticks(net.port_ledger_snapshot("fuzhou"))
	var alpha_own_t50: Dictionary = _snap_ticks(net.owner_ledger_snapshot(["trader", "alpha"]))
	var beta_own_t50: Dictionary = _snap_ticks(net.owner_ledger_snapshot("beta"))
	var beta_qz_fz: TraderIntel.CityMarketIntel = net.get_trader_city_intel(w, "quanzhou", "fuzhou", "trader:beta", T50)
	var alpha_qz_fz: TraderIntel.CityMarketIntel = net.get_trader_city_intel(w, "quanzhou", "fuzhou", "alpha", T50)
	var fz_b1: Array = _sorted_keys(net.get_all_city_intel(w, "fuzhou", T50))

	return {
		"world_spec": sec["world_spec"],
		"beta_quanzhou_all_before_t10": beta_all_t10,
		"unknown_ningbo_get_city": _intel_to_json(unk_nb),
		"mailbag_alpha_t0": mailbag_t0,
		"mailbag_alpha_after_arrival_t10": mailbag_t10,
		"fuzhou_port_ticks_t50": fz_port_t50,
		"alpha_owner_ticks_t50": alpha_own_t50,
		"beta_owner_ticks_t50": beta_own_t50,
		"fuzhou_all_b1_t50": fz_b1,
		"beta_view_qz_from_fz_t50": _intel_to_json(beta_qz_fz),
		"alpha_view_qz_from_fz_t50": _intel_to_json(alpha_qz_fz),
		"health_t50": net.world_intel_health_snapshot(w, T50),
	}


static func _run_section3(sec: Dictionary, fails: Array) -> Dictionary:
	var w: Dictionary = _build_world_ctx(sec["world_spec"], null, fails)
	if w.is_empty():
		return {}
	var net: BrokerIntel = BrokerIntel.create(sec["real_config"])["network"]
	net.initialize_world(w, T0)

	var qz: Dictionary = w["cities"]["quanzhou"]
	var book: BuyOrders = qz["buy_order_book"]
	var init_px: Array = sec["order_initial_max_price"]
	var upd_px: Array = sec["order_updated_max_price"]
	var o1: Dictionary = book.create_order(
		["city", "quanzhou"], BuyOrders.PURPOSE_CONSTRUCTION, "c1", "rice",
		ORDER_QTY_RICE_RAW, init_px, 0, 1, null, null, null, "housing")
	var snap_t0: TraderIntel.CityMarketIntel = net.get_trader_city_intel(w, "quanzhou", "fuzhou", "trader:alpha", T0)
	var snap_t360: TraderIntel.CityMarketIntel = net.get_trader_city_intel(w, "quanzhou", "fuzhou", "trader:alpha", T360)
	var snap_t720: TraderIntel.CityMarketIntel = net.get_trader_city_intel(w, "quanzhou", "fuzhou", "trader:alpha", T720)
	book.update_order_max_unit_price(String(o1["order_id"]), upd_px)
	var snap_t360_upd: TraderIntel.CityMarketIntel = net.get_trader_city_intel(w, "quanzhou", "fuzhou", "trader:alpha", T360)

	var net_noglob: BrokerIntel = BrokerIntel.create(sec["no_glob_config"])["network"]
	net_noglob.initialize_world(w, T0)
	var snap_noglob_t360: TraderIntel.CityMarketIntel = net_noglob.get_trader_city_intel(w, "quanzhou", "fuzhou", "trader:alpha", T360)

	var huge_stocks: Dictionary = {
		"quanzhou": {"rice": 6000, "silk": int(sec["huge_silk_stock_raw"]), "salt": 3000},
		"fuzhou": {"rice": 20000, "silk": 1000, "salt": 4000},
		"ningbo": {"rice": 12000, "silk": 5000, "salt": 8000},
	}
	var huge_w: Dictionary = _build_world_ctx(sec["world_spec"], huge_stocks, fails)
	if huge_w.is_empty():
		return {}
	var huge_qz: Dictionary = huge_w["cities"]["quanzhou"]
	var huge_mkt: Market = huge_qz["market"]
	huge_mkt.update_daily_consumption({
		"rice": IntFrac.from_int(HUGE_RICE_CONS_INT),
		"silk": IntFrac.make(HUGE_CONS_NUM, HUGE_CONS_DEN),
		"salt": IntFrac.zero(),
	})
	var net_huge: BrokerIntel = BrokerIntel.create(sec["huge_config"])["network"]
	net_huge.initialize_world(huge_w, T0)
	var huge_snap_t220: TraderIntel.CityMarketIntel = net_huge.get_trader_city_intel(huge_w, "quanzhou", "fuzhou", "trader:alpha", T220)

	return {
		"world_spec": sec["world_spec"],
		"real_config": _serialize_cfg(net.config()),
		"no_glob_config": _serialize_cfg(net_noglob.config()),
		"order_initial_max_price": sec["order_initial_max_price"],
		"order_updated_max_price": sec["order_updated_max_price"],
		"snap_t0": _intel_to_json(snap_t0),
		"snap_t360": _intel_to_json(snap_t360),
		"snap_t720": _intel_to_json(snap_t720),
		"snap_t360_updated_order": _intel_to_json(snap_t360_upd),
		"snap_noglob_t360": _intel_to_json(snap_noglob_t360),
		"huge_config": _serialize_cfg(net_huge.config()),
		"huge_silk_cons": sec["huge_silk_cons"],
		"huge_silk_stock_raw": int(sec["huge_silk_stock_raw"]),
		"huge_snap_t220": _intel_to_json(huge_snap_t220),
	}


static func _run_section4(sec: Dictionary, fails: Array) -> Dictionary:
	var w: Dictionary = _build_world_ctx(sec["world_spec"], null, fails)
	if w.is_empty():
		return {}
	var f_a: Fleet.FleetInstance = _add_fleet(w, "f_chalk_a", "alpha", "sca", "quanzhou", fails)
	f_a.cargo_hold.deposit_with_total_cost("rice", CARGO_RICE_QTY_RAW, CARGO_RICE_COST_RAW, 0)
	var fz: Dictionary = w["cities"]["fuzhou"]
	var fz_book: BuyOrders = fz["buy_order_book"]
	fz_book.create_order(
		["city", "fuzhou"], BuyOrders.PURPOSE_CONSTRUCTION, "ws1", "silk",
		ORDER_QTY_SILK_RAW, BigFrac.make_ints(300, 1), 1, 1, null, null, null, "workshop")

	var net_off: BrokerIntel = BrokerIntel.create(sec["cfg_off"])["network"]
	net_off.initialize_world(w, T0)
	var net_on: BrokerIntel = BrokerIntel.create(sec["cfg_on"])["network"]
	net_on.initialize_world(w, T0)

	_dispatch(w, f_a, "fuzhou", T12, fails)
	net_off.on_fleet_departure(w, f_a, "quanzhou", T12)
	net_on.on_fleet_departure(w, f_a, "quanzhou", T12)

	var chalk_t12: Array = net_on.local_departure_chalkboard_snapshot("quanzhou")
	var beta_off_t12: TraderIntel.CityMarketIntel = net_off.get_trader_city_intel(w, "fuzhou", "quanzhou", "trader:beta", T12)
	var beta_on_t12: TraderIntel.CityMarketIntel = net_on.get_trader_city_intel(w, "fuzhou", "quanzhou", "trader:beta", T12)
	var alpha_on_t12: TraderIntel.CityMarketIntel = net_on.get_trader_city_intel(w, "fuzhou", "quanzhou", "trader:alpha", T12)
	var beta_on_t181: TraderIntel.CityMarketIntel = net_on.get_trader_city_intel(w, "fuzhou", "quanzhou", "trader:beta", T181)

	var f_c: Fleet.FleetInstance = _add_fleet(w, "f_mail_c", "alpha", "scc", "fuzhou", fails)
	_dispatch(w, f_c, "quanzhou", T14, fails)
	net_on.on_fleet_departure(w, f_c, "fuzhou", T14)
	_advance_to_arrival(f_c, T24, fails)
	net_on.on_fleet_arrival(w, f_c, "quanzhou", T24)
	var chalk_t24: Array = net_on.local_departure_chalkboard_snapshot("quanzhou")

	return {
		"world_spec": sec["world_spec"],
		"cfg_off": _serialize_cfg(net_off.config()),
		"cfg_on": _serialize_cfg(net_on.config()),
		"chalk_t12": chalk_t12,
		"beta_view_off_t12": _intel_to_json(beta_off_t12),
		"beta_view_on_t12": _intel_to_json(beta_on_t12),
		"alpha_view_on_t12": _intel_to_json(alpha_on_t12),
		"beta_view_on_expired_t181": _intel_to_json(beta_on_t181),
		"chalk_after_prune_t24": chalk_t24,
	}


static func _run_section5(sec: Dictionary, fails: Array) -> Dictionary:
	var stock_ov: Dictionary = {
		"quanzhou": {"rice": 8000, "silk": 40000, "salt": 3000},
		"fuzhou": {"rice": 20000, "silk": 500, "salt": 4000},
		"ningbo": {"rice": 12000, "silk": 5000, "salt": 8000},
	}
	var w: Dictionary = _build_world_ctx(sec["world_spec"], stock_ov, fails)
	if w.is_empty():
		return {}
	var f_qz: Fleet.FleetInstance = _add_fleet(w, "f_qz", "alpha", "sq1", "quanzhou", fails, T0)
	var f_fz: Fleet.FleetInstance = _add_fleet(w, "f_fz", "beta", "sf1", "fuzhou", fails, T0)
	var net: BrokerIntel = BrokerIntel.create(sec["real_config"])["network"]
	net.initialize_world(w, T0)

	net.on_fleet_arrival(w, f_qz, "quanzhou", T0)
	net.on_fleet_arrival(w, f_fz, "fuzhou", T0)
	_dispatch(w, f_fz, "quanzhou", T0, fails)
	net.on_fleet_departure(w, f_fz, "fuzhou", T0)
	_advance_to_arrival(f_fz, T10, fails)
	net.on_fleet_arrival(w, f_fz, "quanzhou", T10)

	var gh_raw: Dictionary = net.get_guild_advisor_intels(w, "trader:alpha", ["quanzhou"], T20)
	var guild_home_t20: Dictionary = {}
	for cid_v in _sorted_keys(gh_raw):
		guild_home_t20[String(cid_v)] = _intel_to_json(gh_raw[cid_v] as TraderIntel.CityMarketIntel)

	var gs_raw: Dictionary = net.get_guild_advisor_intels(w, "trader:alpha", [], T20)
	var guild_sea_t20: Dictionary = {}
	for cid_v in _sorted_keys(gs_raw):
		guild_sea_t20[String(cid_v)] = _intel_to_json(gs_raw[cid_v] as TraderIntel.CityMarketIntel)

	var ai_cfg_r: Dictionary = TraderIntel.make_trader_ai_config(sec["trader_ai_config"])
	if not bool(ai_cfg_r.get("ok", false)):
		fails.append("broker_intel sec5: make_trader_ai_config 失敗：%s" % String(ai_cfg_r.get("error", "")))
		return {}
	var ai: TraderAI = TraderAI.new(ai_cfg_r["config"], net)
	w["current_tick"] = T24
	w["active_round_index"] = ROUND_TWO
	ai.handle_docked_trader_fleet(w, f_qz, "quanzhou", T24)
	if f_qz.voyage != null:
		net.on_fleet_departure(w, f_qz, "quanzhou", T24)

	var dest_id: Variant = String((f_qz.voyage as Dictionary)["route"]["destination"]) if f_qz.voyage != null else null
	var cargo_bought: Dictionary = {}
	for gid in f_qz.cargo_hold.list_active_goods():
		cargo_bought[gid] = f_qz.cargo_hold.quantity_of(gid)
	var led: Ledger = w["ledger"]
	var cash_after: int = led.balance_of(int((w["_trader_idxs"] as Dictionary)["alpha"]))
	var tel: Dictionary = ai.telemetry()

	return {
		"world_spec": sec["world_spec"],
		"real_config": _serialize_cfg(net.config()),
		"trader_ai_config": sec["trader_ai_config"],
		"guild_home_t20": guild_home_t20,
		"guild_sea_t20": guild_sea_t20,
		"trader_ai_dispatch_t24": {
			"destination": dest_id,
			"cargo_bought_raw": cargo_bought,
			"alpha_cash_after_raw": cash_after,
			"roamer_dispatches": int(tel["roamer_trade_dispatches"]),
		},
		"health_after_ai": net.world_intel_health_snapshot(w, T24),
	}


static func run(g: Dictionary, extra_errors: Array) -> Dictionary:
	var t0_us: int = Time.get_ticks_usec()

	var sec1: Dictionary = _run_section1(g["config_and_seeding"], extra_errors)
	var sec2: Dictionary = _run_section2(g["sync_and_zero_leakage"], (g["config_and_seeding"] as Dictionary)["real_config"], extra_errors)
	var sec3: Dictionary = _run_section3(g["mean_reversion_and_overflow"], extra_errors)
	var sec4: Dictionary = _run_section4(g["local_departure_chalkboard"], extra_errors)
	var sec5: Dictionary = _run_section5(g["guild_and_trader_ai"], extra_errors)

	var elapsed_us: int = Time.get_ticks_usec() - t0_us
	var elapsed_ms_str: String = "%d.%03d" % [elapsed_us / USEC_PER_MSEC_HUNDREDTHS, elapsed_us % USEC_PER_MSEC_HUNDREDTHS]
	print("[M4C] broker_intel 總耗時: %s ms" % elapsed_ms_str)

	return {
		"schema_version": int(g["schema_version"]),
		"source_tag": String(g["source_tag"]),
		"config_and_seeding": sec1,
		"sync_and_zero_leakage": sec2,
		"mean_reversion_and_overflow": sec3,
		"local_departure_chalkboard": sec4,
		"guild_and_trader_ai": sec5,
	}
