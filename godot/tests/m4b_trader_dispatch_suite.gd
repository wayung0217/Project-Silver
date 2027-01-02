extends RefCounted
## M4B 批次三黃金檔重算：1:1 驗證 godot/core/shipping/trader_ai.gd 後半主決策
## （開局錯開、穩糧三工具、機動船兩段漏斗與高齡 ETA 守門、母港雙程與強制兩跳、
##   7A 止損斬倉與紅線危船就地清倉、7B 兩段空船調度、停港總入口端到端、以及實盤 16 城全圖驗證）。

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
const WORLD_MAP_FILE: String = "world_map.json"
const TAG_NECESSITY_POOR: String = "necessity_poor"
const DEFAULT_GOV_ENTITY: String = "ming"
const DEFAULT_GOV_CASH_WHOLE: int = 100000
const SB_COMPLETE_MAX_DAYS: int = 60
const TOOL1_NOW_DAYS: int = 40
const TOOL1_AGE30_DAYS: int = 10
const TOOL1_AGE15_DAYS: int = 25
const STAGGER_BASE_TICK: int = 10
const WAIT_TICK_AT10: int = 10
const WAIT_TICK_AT20: int = 20
const DEFAULT_HULL_SCALE: int = 100
const DEFAULT_PORT_STAY: int = 8
const DEFAULT_MIN_VOYAGE: int = 1
const DEFAULT_TPD: int = 24
const WHOLE_HUNDRED: int = 100


static func _sorted_keys(d: Dictionary) -> Array:
	var keys: Array = d.keys()
	keys.sort()
	return keys


static func _bf_pair(bf: Array) -> Array:
	return [BigInt.to_text(bf[0]), BigInt.to_text(bf[1])]


static func _parse_frac_pair(v: Variant) -> PackedInt64Array:
	if v is PackedInt64Array:
		return v
	if v is Array and (v as Array).size() == 2:
		var a: Array = v
		if typeof(a[0]) == TYPE_INT and typeof(a[1]) == TYPE_INT:
			return IntFrac.make(int(a[0]), int(a[1]))
		var bf: Array = BigFrac.from_text_pair([String(a[0]), String(a[1])])
		return IntFrac.make(BigInt.to_int(bf[0]), BigInt.to_int(bf[1]))
	return IntFrac.from_int(int(v))


static func _parse_bf(v: Variant) -> Array:
	if v is Array and (v as Array).size() == 2:
		var a: Array = v
		if typeof(a[0]) == TYPE_INT and typeof(a[1]) == TYPE_INT:
			return BigFrac.make_ints(int(a[0]), int(a[1]))
		if typeof(a[0]) == TYPE_STRING and typeof(a[1]) == TYPE_STRING:
			return BigFrac.from_text_pair(a)
	return BigFrac.from_variant(v)


static func _dec(text: Variant) -> PackedInt64Array:
	if text == null:
		return PackedInt64Array()
	return FixedPoint.parse_decimal(text)


static func _acct_idx(led: Ledger, acct_ref: Array) -> int:
	return led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(acct_ref[0]), acct_ref[1])


static func _load_json_data(file_name: String, fails: Array) -> Dictionary:
	var p: String = RepoPaths.data_path(file_name)
	if p.is_empty():
		fails.append("找不到資料檔：%s" % file_name)
		return {}
	var r: Dictionary = StrictJson.parse(FileAccess.get_file_as_string(p))
	if not bool(r.get("ok", false)):
		fails.append("解析資料檔失敗 %s：%s" % [file_name, String(r.get("error", ""))])
		return {}
	return r["value"]


static func _load_templates(fails: Array) -> Dictionary:
	var rules: Dictionary = _load_json_data(RULES_FILE, fails)
	var goods_doc: Dictionary = _load_json_data(GOODS_FILE, fails)
	var ships_doc: Dictionary = _load_json_data(SHIPS_FILE, fails)
	var world_map: Dictionary = _load_json_data(WORLD_MAP_FILE, fails)
	if rules.is_empty() or goods_doc.is_empty() or ships_doc.is_empty() or world_map.is_empty():
		return {}

	var p_rules: Dictionary = rules["pricing"]
	var goods_arr: Array = goods_doc["goods"]
	var profiles: Dictionary = {}
	var active_goods: Dictionary = {}
	var base_prices: Dictionary = {}
	var cargo_spaces: Dictionary = {}
	var necessity_poor_goods: Array = []

	for gd in goods_arr:
		var gid: String = String(gd["good_id"])
		Int128Math.clear_error()
		var p: Dictionary = Pricing.profile_from_base_ratios(
			_dec(gd["base_price"]),
			_dec(p_rules["default_floor_ratio_of_base"]),
			_dec(p_rules["default_ceiling_ratio_of_base"]),
			_dec(gd["elasticity"]),
			_dec(p_rules["band0_width_days"]),
			_dec(p_rules["band1_width_days"]),
			_dec(p_rules["band2_base_width_days"]),
			_dec(p_rules["specialty_band2_multiplier"]),
			_dec(p_rules["band2_half_swing_ratio"]),
			_dec(p_rules["band1_swing_ratio"]),
			_dec(gd["price_floor_override"]),
			_dec(gd["price_ceiling_override"]))
		if p.is_empty() or Int128Math.last_error != "":
			fails.append("無法建立價格曲線參數：%s" % gid)
			return {}
		profiles[gid] = p
		base_prices[gid] = BigFrac.from_variant(gd["base_price"])
		cargo_spaces[gid] = _dec(gd["cargo_space"])
		if gd.get("active_in_simulation", true):
			active_goods[gid] = true
		for tag in gd.get("tags", []):
			if String(tag) == TAG_NECESSITY_POOR:
				necessity_poor_goods.append(gid)
				break
	necessity_poor_goods.sort()

	var sailor_wage: PackedInt64Array = _dec(rules["shipping"]["sailor_wage_per_day"])
	var ship_types: Dictionary = {}
	var mats_by_id: Dictionary = {}
	for st_raw in (ships_doc["ship_types"] as Array):
		var st_id: String = String(st_raw["ship_type_id"])
		ship_types[st_id] = Fleet.make_ship_type_from_data(st_raw, sailor_wage)["ship_type"]
		var raw_mats: Dictionary = st_raw.get("build_materials", {})
		var m_bf: Dictionary = {}
		for gid in raw_mats:
			m_bf[String(gid)] = BigFrac.from_variant(raw_mats[gid])
		mats_by_id[st_id] = m_bf

	return {
		"rules": rules,
		"profiles": profiles,
		"active_goods": active_goods,
		"base_prices": base_prices,
		"cargo_spaces": cargo_spaces,
		"default_good_cargo_space": _dec(rules["shipping"]["default_good_cargo_space"]),
		"necessity_poor_goods": necessity_poor_goods,
		"ship_types": ship_types,
		"mats_by_id": mats_by_id,
		"world_map": world_map,
	}


static func _build_pricing(tmpl: Dictionary, qty_scale: int) -> Pricing:
	return Pricing.new(tmpl["profiles"], qty_scale)


static func _build_trader_config(tmpl: Dictionary, overrides: Dictionary, exp_overrides: Variant, fails: Array) -> Dictionary:
	var src_t: Dictionary = (tmpl["rules"]["trader_ai"] as Dictionary).duplicate(true)
	var src_exp: Dictionary = (src_t["fleet_expansion"] as Dictionary).duplicate(true)
	src_exp["ship_purchase_cost_by_type"] = {}
	if exp_overrides is Dictionary:
		for k in (exp_overrides as Dictionary):
			src_exp[k] = (exp_overrides as Dictionary)[k]
	src_t["fleet_expansion"] = src_exp
	src_t["preventive_restock_good_ids"] = tmpl["necessity_poor_goods"]
	var perf_raw: Variant = (tmpl["rules"] as Dictionary).get("trader_ai_perf", null)
	if perf_raw is Dictionary:
		var pd: Dictionary = perf_raw
		src_t["perf_enabled"] = bool(pd["enabled"])
		src_t["perf_idle_replan_cooldown_hours"] = int(pd["idle_replan_cooldown_hours"])
		src_t["perf_advisor_replan_interval_days"] = int(pd["advisor_replan_interval_days"])
		src_t["perf_max_fleet_evals_per_tick"] = int(pd["max_fleet_evals_per_tick"])
		src_t["perf_enable_tick_intel_cache"] = bool(pd["enable_tick_intel_cache"])
		src_t["perf_enable_fast_candidate_pruning"] = bool(pd["enable_fast_candidate_pruning"])
	for k in overrides:
		src_t[k] = overrides[k]
	var r: Dictionary = TraderIntel.make_trader_ai_config(src_t)
	if not bool(r.get("ok", false)):
		fails.append("make_trader_ai_config 失敗：%s" % String(r.get("error", "")))
		return {}
	return r["config"]


static func _build_advisor_config(
		tmpl: Dictionary,
		tpd: int,
		min_stay: int,
		min_vt: int,
		per_good_spaces: Dictionary,
		overrides: Dictionary,
		fails: Array) -> Variant:
	if overrides.has("enabled") and not bool(overrides["enabled"]) and overrides.has("null_when_disabled") and bool(overrides["null_when_disabled"]):
		return null
	var src_a: Dictionary = (tmpl["rules"]["trader_advisor"] as Dictionary).duplicate(true)
	src_a["ticks_per_day"] = tpd
	src_a["port_min_stay_ticks"] = min_stay
	src_a["min_voyage_ticks"] = min_vt
	src_a["default_good_cargo_space"] = tmpl["default_good_cargo_space"]
	src_a["per_good_cargo_spaces"] = per_good_spaces
	src_a["staple_good_ids"] = tmpl["necessity_poor_goods"]
	for k in overrides:
		if k != "null_when_disabled":
			src_a[k] = overrides[k]
	var r: Dictionary = TraderAdvisor.make_config(src_a)
	if not bool(r.get("ok", false)):
		fails.append("TraderAdvisor.make_config 失敗：%s" % String(r.get("error", "")))
		return null
	return r["config"]


static func _build_hull_config(tmpl: Dictionary, enabled: bool, fails: Array) -> Dictionary:
	var hr: Dictionary = tmpl["rules"]["hull_wear_repair"]
	var spec: Dictionary = {}
	for k in hr:
		if typeof(hr[k]) == TYPE_STRING:
			spec[k] = _dec(hr[k])
		else:
			spec[k] = hr[k]
	spec["enabled"] = enabled
	var r: Dictionary = HullRepair.make_config(spec)
	if not bool(r.get("ok", false)):
		fails.append("HullRepair.make_config 失敗：%s" % String(r.get("error", "")))
		return {}
	return r["config"]


static func _build_lighterage_config(tmpl: Dictionary, enabled: bool) -> Dictionary:
	var lt: Dictionary = tmpl["rules"]["harbor_lighterage"]
	var out: Dictionary = {}
	for k in lt:
		if typeof(lt[k]) == TYPE_STRING:
			out[k] = _dec(lt[k])
		else:
			out[k] = lt[k]
	out["enabled"] = enabled
	return out


static func _build_sb_config(tmpl: Dictionary, enabled: bool, fails: Array) -> Dictionary:
	var sb_raw: Dictionary = (tmpl["rules"]["shipbuilding"] as Dictionary).duplicate(true)
	sb_raw["enabled"] = enabled
	var r: Dictionary = Shipbuilding.make_config(sb_raw)
	if not bool(r.get("ok", false)):
		fails.append("Shipbuilding.make_config 失敗：%s" % String(r.get("error", "")))
		return {}
	return r["config"]


static func _build_world_ctx(
		tmpl: Dictionary,
		world_spec: Dictionary,
		trader_cash: Dictionary,
		player_cash: Dictionary,
		opts: Dictionary,
		fails: Array) -> Dictionary:
	Int128Math.clear_error()
	var money_scale: int = int(world_spec["money_scale"])
	var qty_scale: int = int(world_spec["qty_scale"])
	var tpd: int = int(world_spec["ticks_per_day"])
	var min_stay: int = int(world_spec["port_min_stay_ticks"])
	var min_vt: int = int(world_spec["min_voyage_ticks"])
	var hull_enabled: bool = bool(opts.get("enable_hull_repair", false))
	var lt_enabled: bool = bool(opts.get("enable_lighterage", false))
	var sb_enabled: bool = bool(opts.get("enable_shipbuilding", false))

	var pm: Pricing = _build_pricing(tmpl, qty_scale)
	var cities_spec: Dictionary = world_spec["cities"]
	var city_ids: Array = _sorted_keys(cities_spec)

	var nodes: Array = []
	for cid_v in city_ids:
		nodes.append([String(cid_v), SeaChart.NODE_PORT])
	var lanes: Array = []
	for lane_v in (world_spec["lanes"] as Array):
		var lane: Array = lane_v
		var u: String = String(lane[0])
		var v: String = String(lane[1])
		var dist: PackedInt64Array = _parse_frac_pair(lane[2])
		lanes.append(SeaChart.make_lane(u, v, dist, IntFrac.zero())["lane"])
		lanes.append(SeaChart.make_lane(v, u, dist, IntFrac.zero())["lane"])
	var chart_res: Dictionary = SeaChart.create(nodes, lanes)
	if not bool(chart_res.get("ok", false)):
		fails.append("SeaChart.create 失敗")
		return {}
	var chart: SeaChart = chart_res["chart"]

	var led: Ledger = Ledger.new(money_scale, bool(opts.get("trader_allow_negative", false)))
	var gov_idx: int = led.register_account(Ledger.AccountType.GOV, DEFAULT_GOV_ENTITY, DEFAULT_GOV_CASH_WHOLE * money_scale)
	for tid_v in _sorted_keys(trader_cash):
		var tid: String = String(tid_v)
		led.register_account(Ledger.AccountType.TRADER, tid, int(trader_cash[tid_v]) * money_scale)
	for pid_v in _sorted_keys(player_cash):
		var pid: String = String(pid_v)
		led.register_account(Ledger.AccountType.PLAYER, pid, int(player_cash[pid_v]) * money_scale)

	var wh_reg: WarehouseRegistry = WarehouseRegistry.new(qty_scale, money_scale)
	var reg: Fleet.FleetRegistry = Fleet.FleetRegistry.new(qty_scale, money_scale)
	var cities_ctx: Dictionary = {}
	var h_specs: Dictionary = {}
	var r_yards: Dictionary = {}
	var sb_facs: Dictionary = {}

	var base_prices: Dictionary = tmpl["base_prices"]
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		var cs: Dictionary = cities_spec[cid]
		var c_idx: int = led.register_account(Ledger.AccountType.CITY, cid, int(cs["city_cash_whole"]) * money_scale)
		var dock_ent: String = "%s_dockyard" % cid
		var dock_idx: int = led.register_account(Ledger.AccountType.DOCKYARD, dock_ent, int(cs["dockyard_cash_whole"]) * money_scale)
		var lt_ent: String = "%s_lighterage" % cid
		led.register_account(Ledger.AccountType.LIGHTERAGE, lt_ent, 0)

		var wh: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.CITY, cid, cid)
		var stk_map: Dictionary = cs["stocks_raw"]
		for gid_v in _sorted_keys(stk_map):
			var gid: String = String(gid_v)
			var q_raw: int = int(stk_map[gid_v])
			if q_raw > 0:
				var bp_raw: int = BigFrac.floor_int(BigFrac.mul(base_prices[gid], BigFrac.from_int(money_scale)))
				wh.deposit_unit_money(gid, q_raw, bp_raw)

		var dc_src: Dictionary = cs["daily_consumption"]
		var dc_if: Dictionary = {}
		for gid_v in _sorted_keys(dc_src):
			dc_if[String(gid_v)] = _parse_frac_pair(dc_src[gid_v])
		var spec_set: Dictionary = {}
		for g in (cs["specialty_goods"] as Array):
			spec_set[String(g)] = true

		var tax_if: PackedInt64Array = _parse_frac_pair(cs["tax_rate"])
		var cts_if: PackedInt64Array = _parse_frac_pair(cs["city_trade_tax_share"])
		var mkt: Market = Market.create(cid, led, c_idx, c_idx, gov_idx, wh, pm, tax_if, dc_if, spec_set, null, cts_if)
		if mkt == null:
			fails.append("Market.create 失敗：%s (%s)" % [cid, Int128Math.take_error()])
			return {}
		var book: BuyOrders = BuyOrders.create(cid, qty_scale)
		cities_ctx[cid] = {
			"market": mkt,
			"city_warehouse": wh,
			"buy_order_book": book,
			"tracked_goods": world_spec["tracked_goods"],
			"regions": cs["regions"],
			"city_account": ["city", cid],
			"gov_account": ["gov", DEFAULT_GOV_ENTITY],
			"city_treasury_account": ["city", cid],
		}

		h_specs[cid] = {
			"port_id": cid,
			"harbor_depth": String(cs["depth"]),
			"owner_account": ["lighterage", lt_ent],
			"city_account": ["city", cid],
			"gov_account": ["gov", DEFAULT_GOV_ENTITY],
			"lighterage_share": IntFrac.one(),
			"city_share": IntFrac.zero(),
			"gov_share": IntFrac.zero(),
			"mars_share": IntFrac.zero(),
		}
		var sy_r: Dictionary = HullRepair.make_shipyard({
			"port_id": cid,
			"owner_account": dock_idx,
			"city_account": c_idx,
			"gov_account": gov_idx,
			"price_multiplier": IntFrac.one(),
			"speed_multiplier": IntFrac.one(),
			"city_share": IntFrac.zero(),
			"gov_share": IntFrac.zero(),
			"mars_share": IntFrac.zero(),
			"dockyard_share": IntFrac.one(),
		}, led)
		if not bool(sy_r.get("ok", false)):
			fails.append("make_shipyard 失敗：%s" % cid)
			return {}
		r_yards[cid] = sy_r["shipyard"]

		var fac_r: Dictionary = Shipbuilding.make_facility({
			"port_id": cid,
			"tier": String(cs["shipyard_tier"]),
			"shipyard_regions": cs["regions"],
			"owner_account": ["dockyard", dock_ent],
			"city_treasury_account": ["city", cid],
			"gov_account": ["gov", DEFAULT_GOV_ENTITY],
			"price_multiplier": [1, 1],
			"speed_multiplier": [1, 1],
			"city_share": cs["sb_city_share"],
			"gov_share": [0, 1],
			"mars_share": [0, 1],
			"dockyard_share": cs["sb_dockyard_share"],
			"max_active_orders_override": cs.get("max_active_orders_override", null),
			"slipways_override": cs.get("slipways_override", null),
		})
		if not bool(fac_r.get("ok", false)):
			fails.append("Shipbuilding.make_facility 失敗：%s (%s)" % [cid, String(fac_r.get("error", ""))])
			return {}
		sb_facs[cid] = fac_r["facility"]

	var hull_cfg: Dictionary = _build_hull_config(tmpl, hull_enabled, fails)
	var hr_res: Dictionary = HullRepairManager.create(hull_cfg, r_yards, tpd, money_scale)
	if not bool(hr_res.get("ok", false)):
		fails.append("HullRepairManager.create 失敗")
		return {}
	var hr_mgr: HullRepairManager = hr_res["manager"]
	var lt_cfg: Dictionary = _build_lighterage_config(tmpl, lt_enabled)
	var lt_mgr: HarborLighterage = HarborLighterage.new(lt_cfg, h_specs, money_scale)
	if not lt_mgr.is_valid:
		fails.append("HarborLighterage.new 失敗：%s" % Int128Math.take_error())
		return {}

	var sbm: Variant = null
	if sb_enabled:
		var sb_cfg: Dictionary = _build_sb_config(tmpl, true, fails)
		if sb_cfg.is_empty():
			return {}
		sbm = Shipbuilding.create(
			sb_cfg, sb_facs, tmpl["ship_types"], tmpl["mats_by_id"], tmpl["active_goods"], tmpl["base_prices"],
			money_scale, qty_scale, DEFAULT_HULL_SCALE)
		if sbm == null:
			fails.append("Shipbuilding.create 失敗：%s" % Int128Math.take_error())
			return {}

	var per_good_sp: Dictionary = {}
	var raw_pgs: Dictionary = world_spec.get("per_good_cargo_spaces", {})
	for gid_v in _sorted_keys(raw_pgs):
		per_good_sp[String(gid_v)] = _parse_frac_pair(raw_pgs[gid_v])

	return {
		"config": {
			"money_scale": money_scale,
			"qty_scale": qty_scale,
			"hull_scale": DEFAULT_HULL_SCALE,
			"ticks_per_day": tpd,
			"port_min_stay_ticks": min_stay,
			"min_voyage_ticks": min_vt,
			"per_good_cargo_spaces": per_good_sp,
			"default_good_cargo_space": tmpl["default_good_cargo_space"],
		},
		"sea_chart": chart,
		"ledger": led,
		"warehouses": wh_reg,
		"fleet_registry": reg,
		"cities": cities_ctx,
		"harbor_lighterage_manager": lt_mgr,
		"hull_repair_manager": hr_mgr,
		"shipbuilding_manager": sbm,
		"active_round_index": 0,
		"current_tick": 0,
	}


static func _normalize_events(events: Array) -> Array:
	var out: Array = []
	for ev_v in events:
		var ev: Dictionary = (ev_v as Dictionary).duplicate(true)
		var k: String = String(ev.get("kind", ""))
		if k == Market.EVENT_MARKET_BUY or k == Market.EVENT_MARKET_SELL:
			ev.erase("round")
			ev.erase("city_id")
			ev.erase("good_id")
			ev.erase("qty_raw")
		out.append(ev)
	return out


static func _serialize_fleet_state(fl: Fleet.FleetInstance, qty_scale: int) -> Dictionary:
	var cargo_out: Dictionary = {}
	var goods_out: Dictionary = {}
	for gid in fl.cargo_hold.list_active_goods():
		var q_raw: int = fl.cargo_hold.quantity_of(gid)
		if q_raw <= 0:
			continue
		var age_v: Variant = fl.cargo_hold.lot_age_of(gid)
		var hops: int = int(age_v[CargoHold.AGE_HOPS]) if age_v != null else 0
		var flt: int = int(age_v[CargoHold.AGE_FIRST_TICK]) if age_v != null else 0
		cargo_out[gid] = {
			"qty_raw": q_raw,
			"total_cost_raw": fl.cargo_hold.total_cost_of(gid),
			"ex_tax_cost_raw": fl.cargo_hold.ex_tax_cost_raw_of(gid),
			"hops_held": hops,
			"first_loaded_tick": flt,
		}
		goods_out[gid] = q_raw

	var hulls: Array = []
	for sh in fl.ships:
		hulls.append([String(sh["ship_id"]), int(sh["current_hull_raw"])])

	var dest: Variant = null
	var eta_t: Variant = null
	if fl.voyage != null:
		var voy: Dictionary = fl.voyage
		dest = String(voy["route"]["destination"])
		eta_t = int(voy["departed_tick"]) + int(voy["eta"])

	return {
		"fleet_id": fl.fleet_id,
		"status": fl.status,
		"current_port_id": fl.current_port_id,
		"arrived_tick": fl.arrived_tick,
		"repair_complete_tick": fl.repair_complete_tick,
		"destination": dest,
		"eta_tick": eta_t,
		"ships_hull_raw": hulls,
		"cargo": cargo_out,
		"total_goods_raw": goods_out,
		"qty_scale": qty_scale,
	}


static func _serialize_ai_maps(ai: TraderAI) -> Dictionary:
	var pr_src: Dictionary = ai.planned_returns_snapshot()
	var pr_out: Dictionary = {}
	for fid_v in _sorted_keys(pr_src):
		var fid: String = String(fid_v)
		var row: Array = pr_src[fid_v]
		var qtys: Dictionary = row[2]
		var q_out: Dictionary = {}
		for g_v in _sorted_keys(qtys):
			q_out[String(g_v)] = int(qtys[g_v])
		pr_out[fid] = [String(row[0]), String(row[1]), q_out]

	var repo_src: Dictionary = ai.planned_reposition_buys_snapshot()
	var repo_out: Dictionary = {}
	for fid_v in _sorted_keys(repo_src):
		var fid: String = String(fid_v)
		var row: Array = repo_src[fid_v]
		var qtys: Dictionary = row[2]
		var q_out: Dictionary = {}
		for g_v in _sorted_keys(qtys):
			q_out[String(g_v)] = int(qtys[g_v])
		repo_out[fid] = [String(row[0]), String(row[1]), q_out]

	var fl_map: Dictionary = ai.forced_liquidation_goods_snapshot() if ai.has_method("forced_liquidation_goods_snapshot") else {}
	if fl_map.is_empty():
		for fid_v in _sorted_keys(ai._forced_liquidation_goods):
			var fid: String = String(fid_v)
			var gs: Array = ai.forced_liquidation_goods_of(fid)
			if not gs.is_empty():
				fl_map[fid] = gs

	var ah_out: Dictionary = {}
	for fid_v in _sorted_keys(ai._away_hops):
		ah_out[String(fid_v)] = int(ai._away_hops[fid_v])

	return {
		"planned_returns": pr_out,
		"planned_reposition_buys": repo_out,
		"forced_liquidation_goods": fl_map,
		"away_hops": ah_out,
	}


static func _serialize_telemetry(ai: TraderAI, fleet_ids: Array) -> Dictionary:
	var tel: Dictionary = ai.telemetry()
	var ft_snap: Dictionary = ai.fleet_telemetry_snapshot()
	var sorted_fids: Array = fleet_ids.duplicate()
	sorted_fids.sort()
	var per_fleet: Dictionary = {}
	for fid_v in sorted_fids:
		var fid: String = String(fid_v)
		if not ft_snap.has(fid):
			continue
		var fs: Dictionary = ft_snap[fid]
		per_fleet[fid] = {
			"trade_dispatches": int(fs["trade_dispatches"]),
			"empty_reposition_dispatches": int(fs["empty_reposition_dispatches"]),
			"stop_loss_local_liquidations": int(fs["stop_loss_local_liquidations"]),
			"stop_loss_relocation_dispatches": int(fs["stop_loss_relocation_dispatches"]),
			"home_arrivals": int(fs["home_arrivals"]),
			"total_departures": int(fs["total_departures"]),
			"reposition_piggyback_dispatches": int(fs["reposition_piggyback_dispatches"]),
			"chained_empty_repositions": int(fs["chained_empty_repositions"]),
			"buy_order_deliveries": int(fs["buy_order_deliveries"]),
			"buy_order_delivered_qty_raw": int(fs["buy_order_delivered_qty_raw"]),
			"expected_trade_profit_raw_total": int(fs["expected_trade_profit_raw_total"]),
			"stop_loss_local_sold_qty_raw": int(fs["stop_loss_local_sold_qty_raw"]),
			"stop_loss_relocation_qty_raw": int(fs["stop_loss_relocation_qty_raw"]),
			"top_k_dispersed_dispatches": int(fs["top_k_dispersed_dispatches"]),
			"preventive_restock_dispatches": int(fs["preventive_restock_dispatches"]),
			"roamer_trade_dispatches": int(fs["roamer_trade_dispatches"]),
			"roamer_stop_loss_local_liquidations": int(fs["roamer_stop_loss_local_liquidations"]),
			"roamer_stop_loss_local_sold_qty_raw": int(fs["roamer_stop_loss_local_sold_qty_raw"]),
			"goods_bought_qty_raw": int(fs["goods_bought_qty_raw"]),
			"goods_sold_qty_raw": int(fs["goods_sold_qty_raw"]),
		}
	return {
		"global": {
			"decision_evaluations": int(tel["decision_evaluations"]),
			"idle_cooldown_skips": int(tel["idle_cooldown_skips"]),
			"quick_reject_skips": int(tel["quick_reject_skips"]),
			"trade_dispatches": int(tel["trade_dispatches"]),
			"reposition_dispatches": int(tel["reposition_dispatches"]),
			"stop_loss_local_liquidations": int(tel["stop_loss_local_liquidations"]),
			"stop_loss_relocation_dispatches": int(tel["stop_loss_relocation_dispatches"]),
			"buy_order_deliveries": int(tel["buy_order_deliveries"]),
			"ships_added": int(tel["ships_added"]),
			"crew_added": int(tel["crew_added"]),
			"stop_loss_local_sold_qty_raw": int(tel["stop_loss_local_sold_qty_raw"]),
			"stop_loss_relocation_qty_raw": int(tel["stop_loss_relocation_qty_raw"]),
			"expected_trade_profit_raw_total": int(tel["expected_trade_profit_raw_total"]),
			"top_k_dispersed_dispatches": int(tel["top_k_dispersed_dispatches"]),
			"preventive_restock_dispatches": int(tel["preventive_restock_dispatches"]),
			"roamer_trade_dispatches": int(tel["roamer_trade_dispatches"]),
			"roamer_stop_loss_local_liquidations": int(tel["roamer_stop_loss_local_liquidations"]),
			"roamer_stop_loss_local_sold_qty_raw": int(tel["roamer_stop_loss_local_sold_qty_raw"]),
		},
		"fleets": per_fleet,
	}


static func _call_handle(ai: TraderAI, wctx: Dictionary, fl: Fleet.FleetInstance, port_id: String, tick: int, events_acc: Variant = null) -> Dictionary:
	var tpd: int = int((wctx["config"] as Dictionary)["ticks_per_day"])
	wctx["current_tick"] = tick
	if int(wctx["active_round_index"]) <= 0 and tick >= tpd:
		wctx["active_round_index"] = tick / tpd
	var r: Dictionary = ai.handle_docked_trader_fleet(wctx, fl, port_id, tick)
	if events_acc is Array and r.has("accounting_events"):
		(events_acc as Array).append_array(r["accounting_events"])
	return r


static func _complete_sb_order_physically(
		sbm: Shipbuilding,
		wctx: Dictionary,
		order_id: String,
		start_day: int,
		tpd: int,
		forced_ready_day: Variant) -> void:
	wctx["active_round_index"] = start_day
	wctx["current_tick"] = start_day * tpd
	sbm.activate_pending_orders(wctx, start_day, start_day * tpd)
	var day: int = start_day
	for _step in range(SB_COMPLETE_MAX_DAYS):
		wctx["active_round_index"] = day
		wctx["current_tick"] = day * tpd
		var step_res: Dictionary = sbm.run_daily_settlement_step(wctx, day, {})
		if not bool(step_res.get("ok", false)):
			break
		var ord_d: Dictionary = sbm.get_order(order_id)
		if String(ord_d["status"]) == Shipbuilding.STATUS_READY_FOR_PICKUP:
			break
		day += 1
	if forced_ready_day != null:
		sbm.get_order(order_id)["ready_day"] = int(forced_ready_day)


# ---------------------------------------------------------------- Section 1: 錯開 ＋ 穩糧三工具

static func _run_section1_tool1(
		src: Dictionary,
		ws: Dictionary,
		tmpl: Dictionary,
		enable_disc: bool,
		fails: Array) -> Dictionary:
	var tpd: int = int(ws["ticks_per_day"])
	var wctx: Dictionary = _build_world_ctx(tmpl, ws, {"t1": 10000}, {}, {}, fails)
	var reg: Fleet.FleetRegistry = wctx["fleet_registry"]
	var led: Ledger = wctx["ledger"]
	var chart: SeaChart = wctx["sea_chart"]
	var st: Dictionary = tmpl["ship_types"]["niaochuan"]
	var fl: Fleet.FleetInstance = reg.create_fleet(
		"fl_t1", _acct_idx(led, ["trader", "t1"]), ["trader", "t1"], "quanzhou",
		[Fleet.make_ship("s_t1", st, null, DEFAULT_HULL_SCALE)["ship"]], chart)["fleet"]

	var t_cfg: Dictionary = _build_trader_config(tmpl, {
		"enable_freshness_risk_discount": enable_disc,
		"freshness_discount_horizon_days": 30,
		"freshness_min_confidence_ratio": [7, 10],
		"enable_top_k_route_dispersion": false,
		"enable_home_port_preventive_restock": false,
		"initial_stagger_max_ticks": 0,
	}, null, fails)
	var ai: TraderAI = TraderAI.new(t_cfg)
	var now_tick: int = TOOL1_NOW_DAYS * tpd
	var intel_qz: TraderIntel.CityMarketIntel = TraderIntel.capture_live_city_intel(wctx, "quanzhou", now_tick)["intel"]
	var intel_nb_30: TraderIntel.CityMarketIntel = TraderIntel.capture_live_city_intel(wctx, "ningbo", TOOL1_AGE30_DAYS * tpd)["intel"]
	var intel_nb_15: TraderIntel.CityMarketIntel = TraderIntel.capture_live_city_intel(wctx, "ningbo", TOOL1_AGE15_DAYS * tpd)["intel"]
	var intel_nb_45: TraderIntel.CityMarketIntel = TraderIntel.capture_live_city_intel(wctx, "ningbo", 0)["intel"]
	var intel_mc: TraderIntel.CityMarketIntel = TraderIntel.capture_live_city_intel(wctx, "macau", now_tick)["intel"]
	var intel_unk: TraderIntel.CityMarketIntel = TraderIntel.CityMarketIntel.from_derived(
		intel_mc, intel_mc.stocks_by_good, intel_mc.buy_orders_by_good, true, true)

	var raw_intel: Dictionary = {"quanzhou": intel_qz, "ningbo": intel_nb_30, "macau": intel_mc}
	var mults: Dictionary = {
		"age0": _bf_pair(ai._freshness_confidence_multiplier(intel_mc, now_tick, tpd)),
		"age15": _bf_pair(ai._freshness_confidence_multiplier(intel_nb_15, now_tick, tpd)),
		"age30": _bf_pair(ai._freshness_confidence_multiplier(intel_nb_30, now_tick, tpd)),
		"age45": _bf_pair(ai._freshness_confidence_multiplier(intel_nb_45, now_tick, tpd)),
		"unknown": _bf_pair(ai._freshness_confidence_multiplier(intel_unk, now_tick, tpd)),
	}
	var found: Variant = ai._find_best_outbound_plan_with_rank(
		wctx, fl, "quanzhou", now_tick, raw_intel, raw_intel, false)
	var plan_dest: String = ""
	var rank_pair: Array = []
	if found is Dictionary:
		var fd: Dictionary = found
		plan_dest = String((fd["plan"] as Dictionary)["destination_port_id"])
		rank_pair = _bf_pair(fd["rank_score"])
	elif found is Array:
		var fa: Array = found
		plan_dest = String((fa[0] as Dictionary)["destination_port_id"])
		rank_pair = _bf_pair(fa[1])
	else:
		fails.append("section1 tool1 找不到方案 (enable=%s)" % str(enable_disc))
	wctx.clear()
	return {
		"enabled": enable_disc,
		"mults": mults,
		"dest": plan_dest,
		"rank_score": rank_pair,
		"frz_dest": src["frz_dest"],
	}


static func _run_section1(sec: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var ws: Dictionary = sec["world_spec"]
	var tpd: int = int(ws["ticks_per_day"])
	var w_stag: Dictionary = _build_world_ctx(tmpl, ws, {"t_stag": 10000}, {}, {}, fails)
	var reg_s: Fleet.FleetRegistry = w_stag["fleet_registry"]
	var led_s: Ledger = w_stag["ledger"]
	var chart_s: SeaChart = w_stag["sea_chart"]
	var st_nio: Dictionary = tmpl["ship_types"]["niaochuan"]
	for idx in range(5):
		reg_s.create_fleet(
			"fl_s%d" % idx, _acct_idx(led_s, ["trader", "t_stag"]), ["trader", "t_stag"],
			"quanzhou", [Fleet.make_ship("s_s%d" % idx, st_nio, null, DEFAULT_HULL_SCALE)["ship"]], chart_s)
	var cfg_stag: Dictionary = _build_trader_config(tmpl, {
		"initial_stagger_max_ticks": 4,
		"initial_stagger_seed": 97,
	}, null, fails)
	var ai_stag: TraderAI = TraderAI.new(cfg_stag)
	ai_stag._ensure_initial_stagger_schedule(w_stag, STAGGER_BASE_TICK)
	var stag_ticks: Dictionary = ai_stag.initial_start_ticks_snapshot()
	w_stag.clear()

	# Wait test
	var w_wait: Dictionary = _build_world_ctx(tmpl, ws, {"t_w": 10000}, {}, {}, fails)
	var fl_w: Fleet.FleetInstance = (w_wait["fleet_registry"] as Fleet.FleetRegistry).create_fleet(
		"fl_wait", _acct_idx(w_wait["ledger"], ["trader", "t_w"]), ["trader", "t_w"],
		"quanzhou", [Fleet.make_ship("sw1", st_nio, null, DEFAULT_HULL_SCALE)["ship"]], w_wait["sea_chart"])["fleet"]
	var ai_wait: TraderAI = TraderAI.new(cfg_stag)
	ai_wait.set_initial_start_ticks({"fl_wait": WAIT_TICK_AT20})
	_call_handle(ai_wait, w_wait, fl_w, "quanzhou", WAIT_TICK_AT10)
	if fl_w.current_port_id != "quanzhou" or fl_w.voyage != null:
		fails.append("section1 fl_wait t=10 應留在泉州等待")
	_call_handle(ai_wait, w_wait, fl_w, "quanzhou", WAIT_TICK_AT20)
	var wait_dest: Variant = fl_w.voyage["route"]["destination"] if fl_w.voyage != null else null
	w_wait.clear()

	# Tool 1
	var tool1_off: Dictionary = _run_section1_tool1(sec["tool1_off"], ws, tmpl, false, fails)
	var tool1_on: Dictionary = _run_section1_tool1(sec["tool1_on"], ws, tmpl, true, fails)

	# Tool 2
	var cfg_t2: Dictionary = _build_trader_config(tmpl, {
		"enable_freshness_risk_discount": false,
		"enable_top_k_route_dispersion": true,
		"dispersion_top_k": 3,
		"dispersion_score_min_ratio": [22, 25],
		"enable_home_port_preventive_restock": false,
		"initial_stagger_seed": 42,
		"initial_stagger_max_ticks": 0,
	}, null, fails)
	var scores_bf: Array = []
	for sp in (sec["tool2_scores"] as Array):
		scores_bf.append(_parse_bf(sp))
	var ai_t2: TraderAI = TraderAI.new(cfg_t2)
	var pick_probes: Array = []
	for p_src in (sec["tool2_pick_probes"] as Array):
		var tp: int = int((p_src as Dictionary)["tick"])
		var pk: Dictionary = ai_t2._select_dispersed_candidate_index("fl_d", "quanzhou", tp, "outbound", scores_bf)
		pick_probes.append({
			"tick": tp,
			"chosen_idx": int(pk["chosen_idx"]),
			"was_dispersed": bool(pk["was_dispersed"]),
		})
	var cfg_t2_off: Dictionary = _build_trader_config(tmpl, {
		"enable_freshness_risk_discount": false,
		"enable_top_k_route_dispersion": false,
		"dispersion_top_k": 3,
		"dispersion_score_min_ratio": [22, 25],
		"enable_home_port_preventive_restock": false,
		"initial_stagger_seed": 42,
		"initial_stagger_max_ticks": 0,
	}, null, fails)
	var ai_t2_off: TraderAI = TraderAI.new(cfg_t2_off)
	var pk_off: Dictionary = ai_t2_off._select_dispersed_candidate_index("fl_d", "quanzhou", 72, "outbound", scores_bf)
	var off_pick: Array = [int(pk_off["chosen_idx"]), bool(pk_off["was_dispersed"])]

	var ws_t2: Dictionary = sec["tool2_world_spec"]
	var w_t2: Dictionary = _build_world_ctx(tmpl, ws_t2, {"t2": 10000}, {}, {}, fails)
	var fl_t2: Fleet.FleetInstance = (w_t2["fleet_registry"] as Fleet.FleetRegistry).create_fleet(
		"fl_t2", _acct_idx(w_t2["ledger"], ["trader", "t2"]), ["trader", "t2"],
		"quanzhou", [Fleet.make_ship("s_t2", st_nio, null, DEFAULT_HULL_SCALE)["ship"]], w_t2["sea_chart"])["fleet"]
	var ai_t2_exec: TraderAI = TraderAI.new(cfg_t2)
	var inj_key: String = String(sec["tool2_inj_key"])
	ai_t2_exec.set_dispersion_picks({inj_key: 1})
	_call_handle(ai_t2_exec, w_t2, fl_t2, "quanzhou", 24)
	var t2_inj_dest: Variant = fl_t2.voyage["route"]["destination"] if fl_t2.voyage != null else null
	var t2_inj_fleet: Dictionary = _serialize_fleet_state(fl_t2, int(ws_t2["qty_scale"]))
	var t2_tel: Dictionary = _serialize_telemetry(ai_t2_exec, ["fl_t2"])
	w_t2.clear()

	# Tool 3
	var ws_t3: Dictionary = sec["tool3_world_spec"]
	var tpd_3: int = int(ws_t3["ticks_per_day"])
	var w_t3: Dictionary = _build_world_ctx(tmpl, ws_t3, {"t3": 10000}, {}, {}, fails)
	var cfg_t3_on: Dictionary = _build_trader_config(tmpl, {
		"enable_freshness_risk_discount": false,
		"enable_top_k_route_dispersion": false,
		"enable_home_port_preventive_restock": true,
		"preventive_restock_low_stock_days": [15, 1],
		"preventive_restock_priority_multiplier": [3, 2],
		"preventive_restock_good_ids": ["rice"],
		"initial_stagger_max_ticks": 0,
	}, null, fails)
	var cfg_t3_off: Dictionary = _build_trader_config(tmpl, {
		"enable_freshness_risk_discount": false,
		"enable_top_k_route_dispersion": false,
		"enable_home_port_preventive_restock": false,
		"preventive_restock_low_stock_days": [15, 1],
		"preventive_restock_priority_multiplier": [3, 2],
		"preventive_restock_good_ids": ["rice"],
		"initial_stagger_max_ticks": 0,
	}, null, fails)
	var intel_qz_0: TraderIntel.CityMarketIntel = TraderIntel.capture_live_city_intel(w_t3, "quanzhou", tpd_3)["intel"]
	var qz_ctx: Dictionary = (w_t3["cities"] as Dictionary)["quanzhou"]
	qz_ctx["active_daily_production_by_good"] = {"rice": [5, 1]}
	var intel_qz_p: TraderIntel.CityMarketIntel = TraderIntel.capture_live_city_intel(w_t3, "quanzhou", tpd_3)["intel"]
	qz_ctx.erase("active_daily_production_by_good")

	var ai_t3_on: TraderAI = TraderAI.new(cfg_t3_on)
	var ai_t3_off: TraderAI = TraderAI.new(cfg_t3_off)
	var z_bf: Array = BigFrac.zero()
	var half_bf: Array = BigFrac.make_ints(1, 2)
	var p_zp: Dictionary = ai_t3_on._home_port_priority_multiplier(intel_qz_0, ["rice"], z_bf, half_bf)
	var p_wp: Dictionary = ai_t3_on._home_port_priority_multiplier(intel_qz_p, ["rice"], z_bf, half_bf)
	var p_ns: Dictionary = ai_t3_on._home_port_priority_multiplier(intel_qz_0, ["salt"], z_bf, half_bf)
	var p_of: Dictionary = ai_t3_off._home_port_priority_multiplier(intel_qz_0, ["rice"], z_bf, half_bf)

	var fl_t3: Fleet.FleetInstance = (w_t3["fleet_registry"] as Fleet.FleetRegistry).create_fleet(
		"fl_t3", _acct_idx(w_t3["ledger"], ["trader", "t3"]), ["trader", "t3"],
		"ningbo", [Fleet.make_ship("s_t3", st_nio, null, DEFAULT_HULL_SCALE)["ship"]],
		w_t3["sea_chart"], 0, "quanzhou")["fleet"]
	_call_handle(ai_t3_on, w_t3, fl_t3, "ningbo", tpd_3)
	var t3_dest: Variant = fl_t3.voyage["route"]["destination"] if fl_t3.voyage != null else null
	var t3_fleet: Dictionary = _serialize_fleet_state(fl_t3, int(ws_t3["qty_scale"]))
	var t3_tel: Dictionary = _serialize_telemetry(ai_t3_on, ["fl_t3"])
	w_t3.clear()

	return {
		"world_spec": ws,
		"stagger_ticks": stag_ticks,
		"wait_dest": wait_dest,
		"tool1_off": tool1_off,
		"tool1_on": tool1_on,
		"tool2_world_spec": ws_t2,
		"tool2_scores": sec["tool2_scores"],
		"tool2_pick_probes": pick_probes,
		"tool2_off_pick": off_pick,
		"tool2_inj_key": inj_key,
		"tool2_inj_dest": t2_inj_dest,
		"tool2_inj_fleet": t2_inj_fleet,
		"tool2_tel": t2_tel,
		"tool3_world_spec": ws_t3,
		"tool3_multipliers": {
			"zero_prod": [_bf_pair(p_zp["multiplier"]), bool(p_zp["was_preventive"])],
			"with_prod": [_bf_pair(p_wp["multiplier"]), bool(p_wp["was_preventive"])],
			"not_in_restock_set": [_bf_pair(p_ns["multiplier"]), bool(p_ns["was_preventive"])],
			"off": [_bf_pair(p_of["multiplier"]), bool(p_of["was_preventive"])],
		},
		"tool3_exec_dest": t3_dest,
		"tool3_exec_fleet": t3_fleet,
		"tool3_exec_tel": t3_tel,
	}


# ---------------------------------------------------------------- Section 2: 機動船漏斗與 ETA 守門

static func _run_section2_case(src: Dictionary, ws: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var adv_on: bool = bool(src["adv_on"])
	var hold_age: int = int(src["hold_tick_age"])
	var cost_whole: int = int(src["rice_cost_whole"])
	var now_t: int = int(src["now_tick"])
	var qty_scale: int = int(ws["qty_scale"])
	var money_scale: int = int(ws["money_scale"])
	var tpd: int = int(ws["ticks_per_day"])
	var min_vt: int = int(ws["min_voyage_ticks"])
	var min_stay: int = int(ws["port_min_stay_ticks"])

	var wctx: Dictionary = _build_world_ctx(tmpl, ws, {"tr": 15000}, {}, {"enable_lighterage": true}, fails)
	var fl: Fleet.FleetInstance = (wctx["fleet_registry"] as Fleet.FleetRegistry).create_fleet(
		"fl_fun", _acct_idx(wctx["ledger"], ["trader", "tr"]), ["trader", "tr"],
		"quanzhou", [Fleet.make_ship("sf1", tmpl["ship_types"]["fuchuan"], null, DEFAULT_HULL_SCALE)["ship"]],
		wctx["sea_chart"])["fleet"]
	if hold_age > 0:
		fl.cargo_hold.deposit_with_total_cost(
			"rice", 10 * qty_scale, cost_whole * money_scale, 0, CargoHold.make_lot_age(1, 10))
	var adv_cfg: Variant = null
	if adv_on:
		adv_cfg = _build_advisor_config(
			tmpl, tpd, min_stay, min_vt, (wctx["config"] as Dictionary)["per_good_cargo_spaces"],
			{"enabled": true, "roamer_exact_shortlist_size": 3}, fails)
	var t_cfg: Dictionary = _build_trader_config(tmpl, {
		"enable_freshness_risk_discount": false,
		"enable_top_k_route_dispersion": false,
		"enable_home_port_preventive_restock": false,
		"initial_stagger_max_ticks": 0,
		"max_cargo_hold_ticks": 336,
	}, null, fails)
	var ai: TraderAI = TraderAI.new(t_cfg, null, adv_cfg, {})
	var evs: Array = []
	_call_handle(ai, wctx, fl, "quanzhou", now_t, evs)
	var dest: Variant = fl.voyage["route"]["destination"] if fl.voyage != null else null
	var tel: Dictionary = _serialize_telemetry(ai, ["fl_fun"])
	var fl_s: Dictionary = _serialize_fleet_state(fl, qty_scale)
	wctx.clear()
	return {
		"adv_on": adv_on,
		"now_tick": now_t,
		"hold_tick_age": hold_age,
		"rice_cost_whole": cost_whole,
		"dest": dest,
		"frz_dest": src["frz_dest"],
		"fleet": fl_s,
		"events": _normalize_events(evs),
		"tel": tel,
		"frz_roamer_dispatches": int(src["frz_roamer_dispatches"]),
	}


static func _run_section2(sec: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var ws: Dictionary = sec["world_spec"]
	return {
		"world_spec": ws,
		"case_no_adv": _run_section2_case(sec["case_no_adv"], ws, tmpl, fails),
		"case_adv_roamer": _run_section2_case(sec["case_adv_roamer"], ws, tmpl, fails),
		"case_eta_partial": _run_section2_case(sec["case_eta_partial"], ws, tmpl, fails),
		"case_eta_all_blocked": _run_section2_case(sec["case_eta_all_blocked"], ws, tmpl, fails),
	}


# ---------------------------------------------------------------- Section 3: 母港雙程與強制兩跳

static func _run_section3_case(src: Dictionary, cash_whole: int, tmpl: Dictionary, fails: Array) -> Dictionary:
	var ws: Dictionary = src["world_spec"]
	var qty_scale: int = int(ws["qty_scale"])
	var ai_maps_src: Dictionary = src["ai_maps"]
	var away_hops_src: Dictionary = ai_maps_src["away_hops"]
	var away_start: int = int(away_hops_src.get("fl_hp", 0))
	var start_port: String = "macau" if away_start > 0 else "quanzhou"

	var wctx: Dictionary = _build_world_ctx(tmpl, ws, {"th": cash_whole}, {}, {}, fails)
	var fl: Fleet.FleetInstance = (wctx["fleet_registry"] as Fleet.FleetRegistry).create_fleet(
		"fl_hp", _acct_idx(wctx["ledger"], ["trader", "th"]), ["trader", "th"],
		start_port, [Fleet.make_ship("shp1", tmpl["ship_types"]["niaochuan"], null, DEFAULT_HULL_SCALE)["ship"]],
		wctx["sea_chart"], 0, "quanzhou")["fleet"]
	var cfg_hp: Dictionary = _build_trader_config(tmpl, {
		"enable_freshness_risk_discount": false,
		"enable_top_k_route_dispersion": false,
		"enable_home_port_preventive_restock": true,
		"preventive_restock_good_ids": ["rice"],
		"home_port_return_priority_multiplier": [5, 4],
		"home_port_max_away_hops": 2,
		"planned_return_reservation_ratio": [1, 2],
		"initial_stagger_max_ticks": 0,
	}, null, fails)
	var ai: TraderAI = TraderAI.new(cfg_hp)
	if away_start > 0:
		ai._away_hops["fl_hp"] = away_start
	var evs: Array = []
	_call_handle(ai, wctx, fl, start_port, 24, evs)
	var dest: Variant = fl.voyage["route"]["destination"] if fl.voyage != null else null
	var fl_s: Dictionary = _serialize_fleet_state(fl, qty_scale)
	var maps_s: Dictionary = _serialize_ai_maps(ai)
	var tel_s: Dictionary = _serialize_telemetry(ai, ["fl_hp"])
	wctx.clear()
	return {
		"dest": dest,
		"fleet": fl_s,
		"ai_maps": maps_s,
		"events": _normalize_events(evs),
		"tel": tel_s,
		"world_spec": ws,
	}


static func _run_section3(sec: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var cw: int = int(sec["cash_whole"])
	return {
		"cash_whole": cw,
		"case_3a": _run_section3_case(sec["case_3a"], cw, tmpl, fails),
		"case_3b": _run_section3_case(sec["case_3b"], cw, tmpl, fails),
		"case_3c": _run_section3_case(sec["case_3c"], cw, tmpl, fails),
		"case_3d": _run_section3_case(sec["case_3d"], cw, tmpl, fails),
	}


# ---------------------------------------------------------------- Section 4: 7A 止損斬倉與紅線急救

static func _run_section4(sec: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var ws: Dictionary = sec["world_spec"]
	var qty_scale: int = int(ws["qty_scale"])
	var money_scale: int = int(ws["money_scale"])
	var min_vt: int = int(ws["min_voyage_ticks"])
	var st_nio: Dictionary = tmpl["ship_types"]["niaochuan"]
	var cfg_sl: Dictionary = _build_trader_config(tmpl, {
		"enable_freshness_risk_discount": false,
		"enable_top_k_route_dispersion": false,
		"enable_home_port_preventive_restock": false,
		"initial_stagger_max_ticks": 0,
		"max_cargo_hops": 3,
		"max_cargo_hold_ticks": 336,
	}, null, fails)

	# 4A
	var w_reloc: Dictionary = _build_world_ctx(tmpl, ws, {"tsl": 20000}, {}, {}, fails)
	var fl_r: Fleet.FleetInstance = (w_reloc["fleet_registry"] as Fleet.FleetRegistry).create_fleet(
		"fl_reloc", _acct_idx(w_reloc["ledger"], ["trader", "tsl"]), ["trader", "tsl"],
		"quanzhou", [Fleet.make_ship("sr1", st_nio, null, DEFAULT_HULL_SCALE)["ship"]],
		w_reloc["sea_chart"], 20)["fleet"]
	fl_r.cargo_hold.deposit_with_total_cost(
		"cannons", 18 * qty_scale, 3600 * money_scale, 0, CargoHold.make_lot_age(3, 0))
	var ai_r: TraderAI = TraderAI.new(cfg_sl)
	var evs_r: Array = []
	_call_handle(ai_r, w_reloc, fl_r, "quanzhou", 24, evs_r)
	if fl_r.voyage != null:
		fails.append("section4 4A tick=24 應受最小停泊限制")
	_call_handle(ai_r, w_reloc, fl_r, "quanzhou", 28, evs_r)
	var reloc_dest: Variant = fl_r.voyage["route"]["destination"] if fl_r.voyage != null else null
	var reloc_forced: Array = ai_r.forced_liquidation_goods_of("fl_reloc")
	var eta_m: int = (int(fl_r.voyage["departed_tick"]) + int(fl_r.voyage["eta"])) if fl_r.voyage != null else 44
	var t_adv: int = 28
	while fl_r.voyage != null:
		t_adv += 1
		fl_r.advance_voyage_tick(t_adv, min_vt)
	_call_handle(ai_r, w_reloc, fl_r, "macau", t_adv, evs_r)
	var after_arrive_cannons: int = fl_r.cargo_hold.quantity_of("cannons")
	var reloc_fl_s: Dictionary = _serialize_fleet_state(fl_r, qty_scale)
	var reloc_tel_s: Dictionary = _serialize_telemetry(ai_r, ["fl_reloc"])
	w_reloc.clear()

	# 4B
	var src_red: Dictionary = sec["case_redzone"]
	var red_hull_raw: int = int(src_red["red_hull_raw"])
	var w_red: Dictionary = _build_world_ctx(tmpl, ws, {"tred": 30000}, {}, {"enable_hull_repair": true}, fails)
	var fl_red: Fleet.FleetInstance = (w_red["fleet_registry"] as Fleet.FleetRegistry).create_fleet(
		"fl_red", _acct_idx(w_red["ledger"], ["trader", "tred"]), ["trader", "tred"],
		"quanzhou", [Fleet.make_ship("s_red", st_nio, null, DEFAULT_HULL_SCALE, red_hull_raw)["ship"]],
		w_red["sea_chart"], 0)["fleet"]
	fl_red.cargo_hold.deposit_with_total_cost(
		"cannons", 5 * qty_scale, 1000 * money_scale, 0, CargoHold.make_lot_age(3, 0))
	var ai_red: TraderAI = TraderAI.new(cfg_sl)
	var evs_red: Array = []
	_call_handle(ai_red, w_red, fl_red, "quanzhou", 24, evs_red)
	var red_fl_s: Dictionary = _serialize_fleet_state(fl_red, qty_scale)
	var red_tel_s: Dictionary = _serialize_telemetry(ai_red, ["fl_red"])
	w_red.clear()

	# 4C
	var w_exp: Dictionary = _build_world_ctx(tmpl, ws, {"texp": 15000}, {}, {}, fails)
	var fl_exp: Fleet.FleetInstance = (w_exp["fleet_registry"] as Fleet.FleetRegistry).create_fleet(
		"fl_exp", _acct_idx(w_exp["ledger"], ["trader", "texp"]), ["trader", "texp"],
		"quanzhou", [Fleet.make_ship("s_ex", st_nio, null, DEFAULT_HULL_SCALE)["ship"]],
		w_exp["sea_chart"], 20)["fleet"]
	fl_exp.cargo_hold.deposit_with_total_cost(
		"tea", 10 * qty_scale, 300 * money_scale, 0, CargoHold.make_lot_age(2, 0))
	var ai_exp: TraderAI = TraderAI.new(cfg_sl)
	var intel_exp: Dictionary = {}
	for cid_v in _sorted_keys(w_exp["cities"]):
		var cid: String = String(cid_v)
		intel_exp[cid] = TraderIntel.capture_live_city_intel(w_exp, cid, 30)["intel"]
	var has_exp_tea: bool = ai_exp._has_profitable_export_from_port(w_exp, "quanzhou", "tea", intel_exp)
	var has_exp_cannons: bool = ai_exp._has_profitable_export_from_port(w_exp, "quanzhou", "cannons", intel_exp)
	var evs_exp: Array = []
	_call_handle(ai_exp, w_exp, fl_exp, "quanzhou", 30, evs_exp)
	var exp_fl_s: Dictionary = _serialize_fleet_state(fl_exp, qty_scale)
	w_exp.clear()

	# 4D
	var src_s5: Dictionary = sec["case_step5"]
	var st_small: Dictionary = st_nio.duplicate(true)
	st_small["cargo_capacity"] = _dec(String(src_s5["small_cargo_cap_str"]))
	var w_st5: Dictionary = _build_world_ctx(tmpl, ws, {"ts5": 15000}, {}, {}, fails)
	var fl_s5: Fleet.FleetInstance = (w_st5["fleet_registry"] as Fleet.FleetRegistry).create_fleet(
		"fl_st5", _acct_idx(w_st5["ledger"], ["trader", "ts5"]), ["trader", "ts5"],
		"quanzhou", [Fleet.make_ship("s5", st_small, null, DEFAULT_HULL_SCALE)["ship"]],
		w_st5["sea_chart"], 0)["fleet"]
	fl_s5.cargo_hold.deposit_with_total_cost(
		"rice", 10 * qty_scale, 500 * money_scale, 0, CargoHold.make_lot_age(1, 20))
	var ai_s5: TraderAI = TraderAI.new(cfg_sl)
	var evs_s5: Array = []
	_call_handle(ai_s5, w_st5, fl_s5, "quanzhou", 24, evs_s5)
	var s5_dest: Variant = fl_s5.voyage["route"]["destination"] if fl_s5.voyage != null else null
	var s5_fl_s: Dictionary = _serialize_fleet_state(fl_s5, qty_scale)
	var s5_tel_s: Dictionary = _serialize_telemetry(ai_s5, ["fl_st5"])
	w_st5.clear()

	return {
		"world_spec": ws,
		"case_reloc": {
			"reloc_dest": reloc_dest,
			"reloc_forced": reloc_forced,
			"eta_m": eta_m,
			"arrive_tick": t_adv,
			"after_arrive_cannons": after_arrive_cannons,
			"fleet": reloc_fl_s,
			"events": _normalize_events(evs_r),
			"tel": reloc_tel_s,
		},
		"case_redzone": {
			"red_hull_raw": red_hull_raw,
			"hull_after": int((fl_red.ships[0] as Dictionary)["current_hull_raw"]),
			"repair_complete_tick": int(red_fl_s["repair_complete_tick"]),
			"cannons_after": int((red_fl_s["total_goods_raw"] as Dictionary).get("cannons", 0)),
			"fleet": red_fl_s,
			"events": _normalize_events(evs_red),
			"tel": red_tel_s,
		},
		"case_export_guard": {
			"has_exp_tea": has_exp_tea,
			"has_exp_cannons": has_exp_cannons,
			"fleet": exp_fl_s,
			"events": _normalize_events(evs_exp),
		},
		"case_step5": {
			"small_cargo_cap_str": String(src_s5["small_cargo_cap_str"]),
			"dest": s5_dest,
			"fleet": s5_fl_s,
			"events": _normalize_events(evs_s5),
			"tel": s5_tel_s,
		},
	}


# ---------------------------------------------------------------- Section 5: 7B 兩段空船調度與比價

static func _run_section5_cmp(
		ws: Dictionary,
		min_ratio_pair: Array,
		tmpl: Dictionary,
		fails: Array) -> Variant:
	var cfg_m: Dictionary = _build_trader_config(tmpl, {
		"enable_freshness_risk_discount": false,
		"enable_top_k_route_dispersion": false,
		"enable_home_port_preventive_restock": false,
		"initial_stagger_max_ticks": 0,
		"compare_empty_reposition_against_local": true,
		"empty_reposition_vs_local_min_ratio": min_ratio_pair,
	}, null, fails)
	var wctx: Dictionary = _build_world_ctx(tmpl, ws, {"t_m": 20000}, {}, {}, fails)
	var fl: Fleet.FleetInstance = (wctx["fleet_registry"] as Fleet.FleetRegistry).create_fleet(
		"fl_cm", _acct_idx(wctx["ledger"], ["trader", "t_m"]), ["trader", "t_m"],
		"quanzhou", [Fleet.make_ship("sm1", tmpl["ship_types"]["niaochuan"], null, DEFAULT_HULL_SCALE)["ship"]],
		wctx["sea_chart"], 0)["fleet"]
	var ai: TraderAI = TraderAI.new(cfg_m)
	_call_handle(ai, wctx, fl, "quanzhou", 24)
	var dest: Variant = fl.voyage["route"]["destination"] if fl.voyage != null else null
	wctx.clear()
	return dest


static func _run_section5(sec: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var ws_c: Dictionary = sec["world_spec_classic"]
	var qty_c: int = int(ws_c["qty_scale"])
	var cfg_classic: Dictionary = _build_trader_config(tmpl, {
		"enable_freshness_risk_discount": false,
		"enable_top_k_route_dispersion": false,
		"enable_home_port_preventive_restock": false,
		"initial_stagger_max_ticks": 0,
	}, null, fails)
	var w_c: Dictionary = _build_world_ctx(tmpl, ws_c, {"t_c": 20000}, {}, {"enable_lighterage": true}, fails)
	var fl_c: Fleet.FleetInstance = (w_c["fleet_registry"] as Fleet.FleetRegistry).create_fleet(
		"fl_c", _acct_idx(w_c["ledger"], ["trader", "t_c"]), ["trader", "t_c"],
		"quanzhou", [Fleet.make_ship("sc1", tmpl["ship_types"]["fuchuan"], null, DEFAULT_HULL_SCALE)["ship"]],
		w_c["sea_chart"], 0)["fleet"]
	var ai_c: TraderAI = TraderAI.new(cfg_classic)
	_call_handle(ai_c, w_c, fl_c, "quanzhou", 24)
	var c_dest: Variant = fl_c.voyage["route"]["destination"] if fl_c.voyage != null else null
	var c_fleet: Dictionary = _serialize_fleet_state(fl_c, qty_c)
	var c_tel: Dictionary = _serialize_telemetry(ai_c, ["fl_c"])
	w_c.clear()

	# 5B piggy + same owner
	var ws_p: Dictionary = sec["world_spec_piggy"]
	var qty_p: int = int(ws_p["qty_scale"])
	var cfg_piggy: Dictionary = _build_trader_config(tmpl, {
		"enable_freshness_risk_discount": false,
		"enable_top_k_route_dispersion": false,
		"enable_home_port_preventive_restock": false,
		"initial_stagger_max_ticks": 0,
		"compare_empty_reposition_against_local": true,
		"allow_reposition_piggyback_cargo": true,
		"reposition_origin_reservation_ratio": [4, 5],
		"same_owner_reservation_only": true,
		"empty_reposition_vs_local_min_ratio": [1, 1],
	}, null, fails)
	var w_p: Dictionary = _build_world_ctx(
		tmpl, ws_p, {"t_same": 20000, "t_diff": 20000}, {}, {"enable_lighterage": true}, fails)
	var led_p: Ledger = w_p["ledger"]
	var reg_p: Fleet.FleetRegistry = w_p["fleet_registry"]
	var chart_p: SeaChart = w_p["sea_chart"]
	var st_fu: Dictionary = tmpl["ship_types"]["fuchuan"]
	var fl_p1: Fleet.FleetInstance = reg_p.create_fleet(
		"fl_p1", _acct_idx(led_p, ["trader", "t_same"]), ["trader", "t_same"],
		"quanzhou", [Fleet.make_ship("sp1", st_fu, null, DEFAULT_HULL_SCALE)["ship"]], chart_p, 0)["fleet"]
	reg_p.create_fleet(
		"fl_p2", _acct_idx(led_p, ["trader", "t_same"]), ["trader", "t_same"],
		"quanzhou", [Fleet.make_ship("sp2", st_fu, null, DEFAULT_HULL_SCALE)["ship"]], chart_p, 0)
	reg_p.create_fleet(
		"fl_p3", _acct_idx(led_p, ["trader", "t_diff"]), ["trader", "t_diff"],
		"quanzhou", [Fleet.make_ship("sp3", st_fu, null, DEFAULT_HULL_SCALE)["ship"]], chart_p, 0)
	var ai_p: TraderAI = TraderAI.new(cfg_piggy)
	var raw_p: Dictionary = {}
	for cid_v in _sorted_keys(w_p["cities"]):
		var cid: String = String(cid_v)
		raw_p[cid] = TraderIntel.capture_live_city_intel(w_p, cid, 24)["intel"]
	var p_evs: Array = []
	_call_handle(ai_p, w_p, fl_p1, "quanzhou", 24, p_evs)
	var maps_same: Dictionary = TraderAI.TraderRoutePlanner.build_projected_intel_maps(
		reg_p.list_fleets(), raw_p, "fl_p2", cfg_piggy,
		ai_p.planned_returns_snapshot(), ai_p.planned_reposition_buys_snapshot(), ["trader", "t_same"])
	var maps_diff: Dictionary = TraderAI.TraderRoutePlanner.build_projected_intel_maps(
		reg_p.list_fleets(), raw_p, "fl_p3", cfg_piggy,
		ai_p.planned_returns_snapshot(), ai_p.planned_reposition_buys_snapshot(), ["trader", "t_diff"])
	var same_tea: int = (maps_same["future_buy_intel"]["ningbo"] as TraderIntel.CityMarketIntel).stock_of("tea")
	var diff_tea: int = (maps_diff["future_buy_intel"]["ningbo"] as TraderIntel.CityMarketIntel).stock_of("tea")
	var p_fl_s: Dictionary = _serialize_fleet_state(fl_p1, qty_p)
	var p_maps_s: Dictionary = _serialize_ai_maps(ai_p)
	var p_tel_s: Dictionary = _serialize_telemetry(ai_p, ["fl_p1"])
	w_p.clear()

	# 5C ratio flip
	var ws_cmp: Dictionary = sec["world_spec_cmp"]
	var cmp_lo: Variant = _run_section5_cmp(ws_cmp, [1, 1], tmpl, fails)
	var cmp_hi: Variant = _run_section5_cmp(ws_cmp, [10, 1], tmpl, fails)

	return {
		"world_spec_classic": ws_c,
		"classic_dest": c_dest,
		"classic_fleet": c_fleet,
		"classic_tel": c_tel,
		"world_spec_piggy": ws_p,
		"piggy_fleet1": p_fl_s,
		"piggy_ai_maps": p_maps_s,
		"piggy_events": _normalize_events(p_evs),
		"piggy_tel": p_tel_s,
		"same_future_nb_tea": same_tea,
		"diff_future_nb_tea": diff_tea,
		"world_spec_cmp": ws_cmp,
		"cmp_lo_dest": cmp_lo,
		"cmp_hi_dest": cmp_hi,
	}


# ---------------------------------------------------------------- Section 6: 停港閉環與雙重守恆

static func _run_section6(sec: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var ws: Dictionary = sec["world_spec"]
	var qty_scale: int = int(ws["qty_scale"])
	var money_scale: int = int(ws["money_scale"])
	var tpd: int = int(ws["ticks_per_day"])
	var trader_cash: Dictionary = sec["trader_cash"]
	var player_cash: Dictionary = sec["player_cash"]

	var wctx: Dictionary = _build_world_ctx(
		tmpl, ws, trader_cash, player_cash,
		{"enable_hull_repair": true, "enable_lighterage": true, "enable_shipbuilding": true}, fails)
	var led: Ledger = wctx["ledger"]
	var wh_reg: WarehouseRegistry = wctx["warehouses"]
	var reg: Fleet.FleetRegistry = wctx["fleet_registry"]
	var sbm: Shipbuilding = wctx["shipbuilding_manager"]
	var st_nio: Dictionary = tmpl["ship_types"]["niaochuan"]
	var warn_hull_raw: int = int(sec["warn_hull_raw"])

	var fl: Fleet.FleetInstance = reg.create_fleet(
		"fl_e2e", _acct_idx(led, ["trader", "t_e2e"]), ["trader", "t_e2e"],
		"quanzhou", [Fleet.make_ship("s_e1", st_nio, null, DEFAULT_HULL_SCALE, warn_hull_raw)["ship"]],
		wctx["sea_chart"], 24, "quanzhou")["fleet"]
	fl.cargo_hold.deposit_with_total_cost(
		"silk", 15 * qty_scale, 150 * money_scale, 0, CargoHold.make_lot_age(1, 12))

	var pwh: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.PLAYER, "quanzhou", "p1")
	var book: BuyOrders = (wctx["cities"]["quanzhou"] as Dictionary)["buy_order_book"]
	var bo_res: Dictionary = book.create_order(
		["player", "p1"], BuyOrders.PURPOSE_PLAYER_ORDER, "ws_e2e", "silk",
		5 * qty_scale, String(sec["order_max_unit_price_str"]), 1, 1, pwh, "ord_p1_silk")
	if bo_res.is_empty():
		fails.append("section6 create_order 失敗：%s" % Int128Math.take_error())
		return {}

	var sb_res: Dictionary = sbm.place_order(wctx, "quanzhou", ["trader", "t_e2e"], "niaochuan", "fl_e2e", 1)
	if not bool(sb_res.get("ok", false)):
		fails.append("section6 place_order 失敗：%s" % String(sb_res.get("error", "")))
		return {}
	var sb_order_id: String = String((sb_res["order"] as Dictionary)["order_id"])
	_complete_sb_order_physically(sbm, wctx, sb_order_id, 1, tpd, 1)

	var before_snap: Dictionary = Fleet.snapshot_global_goods(wh_reg.list_warehouses(), reg.list_fleets(), qty_scale)
	var cfg_e2e: Dictionary = _build_trader_config(tmpl, {
		"enable_freshness_risk_discount": false,
		"enable_top_k_route_dispersion": false,
		"enable_home_port_preventive_restock": true,
		"preventive_restock_good_ids": ["rice"],
		"initial_stagger_max_ticks": 4,
		"initial_stagger_seed": 11,
	}, null, fails)
	var adv_e2e: Dictionary = _build_advisor_config(
		tmpl, tpd, int(ws["port_min_stay_ticks"]), int(ws["min_voyage_ticks"]),
		(wctx["config"] as Dictionary)["per_good_cargo_spaces"],
		{"enabled": true, "enable_liner_loops": false}, fails)
	var ai: TraderAI = TraderAI.new(cfg_e2e, null, adv_e2e, {})
	ai.set_initial_start_ticks({"fl_e2e": 28})
	wctx["active_round_index"] = 1

	var all_events: Array = []
	_call_handle(ai, wctx, fl, "quanzhou", 24, all_events)
	var snap_t24: Dictionary = _serialize_fleet_state(fl, qty_scale)

	_call_handle(ai, wctx, fl, "quanzhou", 28, all_events)
	var snap_t28: Dictionary = _serialize_fleet_state(fl, qty_scale)

	var rep_done_t: int = fl.repair_complete_tick
	wctx["active_round_index"] = rep_done_t / tpd
	_call_handle(ai, wctx, fl, "quanzhou", rep_done_t, all_events)
	var snap_after: Dictionary = _serialize_fleet_state(fl, qty_scale)

	var after_snap: Dictionary = Fleet.snapshot_global_goods(wh_reg.list_warehouses(), reg.list_fleets(), qty_scale)
	var goods_chk: Dictionary = Fleet.verify_global_goods_conservation(
		before_snap["totals"], after_snap["totals"], qty_scale)
	var goods_ok: bool = bool(goods_chk.get("ok", false))
	var ledger_ok: bool = led.assert_conservation()
	if not ledger_ok:
		fails.append("section6 ledger 不守恆：%s" % Int128Math.take_error())

	var bal_after: Dictionary = {}
	for idx in led.sorted_indices():
		var t_s: String = Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(idx)]
		var e_s: String = led.account_entity_of(idx)
		bal_after["%s:%s" % [t_s, e_s]] = led.balance_of(idx)

	var p1_wh_silk: int = pwh.quantity_of("silk")
	var tel_s: Dictionary = _serialize_telemetry(ai, ["fl_e2e"])
	wctx.clear()

	return {
		"world_spec": ws,
		"trader_cash": trader_cash,
		"player_cash": player_cash,
		"order_max_unit_price_str": String(sec["order_max_unit_price_str"]),
		"warn_hull_raw": warn_hull_raw,
		"sb_order_id": sb_order_id,
		"rep_done_tick": rep_done_t,
		"snap_t24": snap_t24,
		"snap_t28": snap_t28,
		"snap_after": snap_after,
		"p1_wh_silk_raw": p1_wh_silk,
		"balances_after": bal_after,
		"events": _normalize_events(all_events),
		"tel": tel_s,
		"ledger_conserved": ledger_ok,
		"goods_conserved": goods_ok,
	}


# ---------------------------------------------------------------- Section 7: 16 城實盤全圖 0 誤差交叉檢核

static func _run_section7(sec: Dictionary, tmpl: Dictionary, fails: Array) -> Dictionary:
	var now_tick: int = int(sec["now_tick"])
	var money_scale: int = int(sec["money_scale"])
	var qty_scale: int = int(sec["qty_scale"])
	var tpd: int = int(sec["ticks_per_day"])
	var min_stay: int = int(sec["port_min_stay_ticks"])
	var min_vt: int = int(sec["min_voyage_ticks"])
	var allow_neg: bool = bool(sec["trader_allow_negative"])

	var chart_res: Dictionary = SeaChart.create_from_world_map(tmpl["world_map"])
	if not bool(chart_res.get("ok", false)):
		fails.append("section7 SeaChart.create_from_world_map 失敗")
		return {}
	var chart: SeaChart = chart_res["chart"]
	var pm: Pricing = _build_pricing(tmpl, qty_scale)
	var led: Ledger = Ledger.new(money_scale, allow_neg)

	var gov_cash: Dictionary = sec["gov_cash_raw"]
	for g_ent in _sorted_keys(gov_cash):
		led.register_account(Ledger.AccountType.GOV, String(g_ent), int(gov_cash[g_ent]))
	var dock_ent: String = String(sec["dockyard_entity"])
	var lt_ent: String = String(sec["lighterage_entity"])
	var dock_idx: int = led.register_account(Ledger.AccountType.DOCKYARD, dock_ent, int(sec["dockyard_cash_raw"]))
	led.register_account(Ledger.AccountType.LIGHTERAGE, lt_ent, int(sec["lighterage_cash_raw"]))

	var traders_cash: Dictionary = sec["traders_cash_raw"]
	for t_ent in _sorted_keys(traders_cash):
		led.register_account(Ledger.AccountType.TRADER, String(t_ent), int(traders_cash[t_ent]))

	var wh_reg: WarehouseRegistry = WarehouseRegistry.new(qty_scale, money_scale)
	var cities_snap: Dictionary = sec["cities"]
	var city_ids: Array = _sorted_keys(cities_snap)
	var tracked_goods: Array = sec["tracked_goods"]
	var base_prices: Dictionary = tmpl["base_prices"]

	var cities_ctx: Dictionary = {}
	var h_specs: Dictionary = {}
	var r_yards: Dictionary = {}
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		var cs: Dictionary = cities_snap[cid]
		var c_idx: int = led.register_account(Ledger.AccountType.CITY, cid, int(cs["city_cash_raw"]))
		var gov_id: String = String(cs["gov_entity"])
		var gov_idx: int = led.find_account(Ledger.AccountType.GOV, gov_id)
		var tax_type_s: String = String(cs["city_tax_account_type"])
		var tax_type_e: int = Ledger.ACCOUNT_TYPE_VALUES.find(tax_type_s)
		var tax_ent: String = String(cs["city_tax_entity"])
		var tax_idx: int = led.find_account(tax_type_e, tax_ent)
		if tax_idx < 0:
			Int128Math.clear_error()
			tax_idx = led.register_account(tax_type_e, tax_ent, int(cs["city_tax_cash_raw"]))

		var wh: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.CITY, cid, cid)
		var stk_raw: Dictionary = cs["stocks_raw"]
		for gid_v in tracked_goods:
			var gid: String = String(gid_v)
			var q_raw: int = int(stk_raw[gid])
			if q_raw > 0:
				var bp_raw: int = BigFrac.floor_int(BigFrac.mul(base_prices[gid], BigFrac.from_int(money_scale)))
				wh.deposit_unit_money(gid, q_raw, bp_raw)

		var dc_if: Dictionary = {}
		var dc_src: Dictionary = cs["daily_consumption"]
		for gid_v in _sorted_keys(dc_src):
			dc_if[String(gid_v)] = _parse_frac_pair(dc_src[gid_v])
		var spec_set: Dictionary = {}
		for sg in (cs["specialty_goods"] as Array):
			spec_set[String(sg)] = true
		var tax_if: PackedInt64Array = _parse_frac_pair(cs["tax_rate"])
		var cts_if: PackedInt64Array = _parse_frac_pair(cs["city_trade_tax_share"])
		var mkt: Market = Market.create(cid, led, c_idx, tax_idx, gov_idx, wh, pm, tax_if, dc_if, spec_set, null, cts_if)
		if mkt == null:
			fails.append("section7 Market.create 失敗：%s (%s)" % [cid, Int128Math.take_error()])
			return {}
		var book: BuyOrders = BuyOrders.create(cid, qty_scale)
		cities_ctx[cid] = {
			"market": mkt,
			"city_warehouse": wh,
			"buy_order_book": book,
			"tracked_goods": tracked_goods,
		}
		h_specs[cid] = {
			"port_id": cid,
			"harbor_depth": String(cs["depth"]),
			"owner_account": ["lighterage", lt_ent],
			"city_account": ["city", cid],
			"gov_account": ["gov", gov_id],
			"lighterage_share": IntFrac.one(),
			"city_share": IntFrac.zero(),
			"gov_share": IntFrac.zero(),
			"mars_share": IntFrac.zero(),
		}
		r_yards[cid] = HullRepair.make_shipyard({
			"port_id": cid,
			"owner_account": dock_idx,
			"city_account": c_idx,
			"gov_account": gov_idx,
			"price_multiplier": IntFrac.one(),
			"speed_multiplier": IntFrac.one(),
			"city_share": IntFrac.zero(),
			"gov_share": IntFrac.zero(),
			"mars_share": IntFrac.zero(),
			"dockyard_share": IntFrac.one(),
		}, led)["shipyard"]

	var hull_cfg: Dictionary = _build_hull_config(tmpl, false, fails)
	var hr_mgr: HullRepairManager = HullRepairManager.create(hull_cfg, r_yards, tpd, money_scale)["manager"]
	var lt_cfg: Dictionary = _build_lighterage_config(tmpl, true)
	var lt_mgr: HarborLighterage = HarborLighterage.new(lt_cfg, h_specs, money_scale)

	var reg: Fleet.FleetRegistry = Fleet.FleetRegistry.new(qty_scale, money_scale)
	var ship_types: Dictionary = tmpl["ship_types"]
	for fs_v in (sec["fleets"] as Array):
		var fs: Dictionary = fs_v
		var ships_arr: Array = []
		for ss_v in (fs["ships"] as Array):
			var ss: Dictionary = ss_v
			ships_arr.append(Fleet.make_ship(
				String(ss["ship_id"]), ship_types[String(ss["ship_type_id"])],
				null, DEFAULT_HULL_SCALE, int(ss["hull_raw"]))["ship"])
		var voy_v: Variant = fs["voyage"]
		var start_p: String = String(fs["current_port_id"]) if fs["current_port_id"] != null else String((voy_v as Dictionary)["origin"])
		var acct_ref: Array = ["trader", String(fs["owner_entity"])]
		var fl: Fleet.FleetInstance = reg.create_fleet(
			String(fs["fleet_id"]), _acct_idx(led, acct_ref), acct_ref,
			start_p, ships_arr, chart, int(fs["arrived_tick"]), fs["home_port_id"])["fleet"]
		fl.set_dock_timing_state(
			int(fs["arrived_tick"]), int(fs["repair_complete_tick"]), int(fs["min_depart_tick_floor"]))
		var c_src: Dictionary = fs["cargo"]
		for gid_v in _sorted_keys(c_src):
			var gid: String = String(gid_v)
			var cd: Dictionary = c_src[gid]
			fl.cargo_hold.deposit_with_total_cost(
				gid, int(cd["qty_raw"]), int(cd["total_cost_raw"]), 0,
				CargoHold.make_lot_age(int(cd["hops_held"]), int(cd["first_loaded_tick"])),
				int(cd["ex_tax_cost_raw"]))
		if String(fs["status"]) == Fleet.STATUS_SAILING and voy_v != null:
			var voy: Dictionary = voy_v
			reg.depart_fleet(fl.fleet_id, String(voy["destination"]), chart, int(voy["departed_tick"]), 0, 1, null)

	var wctx: Dictionary = {
		"config": {
			"money_scale": money_scale,
			"qty_scale": qty_scale,
			"hull_scale": DEFAULT_HULL_SCALE,
			"ticks_per_day": tpd,
			"port_min_stay_ticks": min_stay,
			"min_voyage_ticks": min_vt,
			"per_good_cargo_spaces": tmpl["cargo_spaces"],
			"default_good_cargo_space": tmpl["default_good_cargo_space"],
		},
		"sea_chart": chart,
		"ledger": led,
		"warehouses": wh_reg,
		"fleet_registry": reg,
		"cities": cities_ctx,
		"harbor_lighterage_manager": lt_mgr,
		"hull_repair_manager": hr_mgr,
		"shipbuilding_manager": null,
		"active_round_index": now_tick / tpd,
		"current_tick": now_tick,
	}

	var t_cfg: Dictionary = _build_trader_config(tmpl, {
		"enable_top_k_route_dispersion": false,
		"initial_stagger_max_ticks": 0,
	}, null, fails)
	var adv_cfg: Dictionary = _build_advisor_config(
		tmpl, tpd, min_stay, min_vt, tmpl["cargo_spaces"], {"enabled": true}, fails)
	var ai: TraderAI = TraderAI.new(t_cfg, null, adv_cfg, sec["archetypes"])
	var mandates_src: Dictionary = sec["mandates"]
	for fid_v in _sorted_keys(mandates_src):
		var md: Dictionary = mandates_src[fid_v]
		ai._mandates[String(fid_v)] = TraderAdvisor.make_mandate(
			String(md["fleet_id"]),
			String(md["role"]),
			md["loop_ports"],
			md["focus_goods"],
			int(md["issued_tick"]),
			int(md["expected_daily_score"]),
			String(md["reason_tag"]),
			md["home_rescue_goods"])
	var away_src: Dictionary = sec["away_hops"]
	for fid_v in _sorted_keys(away_src):
		ai._away_hops[String(fid_v)] = int(away_src[fid_v])

	var eval_out: Array = []
	var eval_fids: Array = []
	var frz_matches: int = 0
	for ev_src_v in (sec["eval_results"] as Array):
		var ev_src: Dictionary = ev_src_v
		var fid: String = String(ev_src["fleet_id"])
		eval_fids.append(fid)
		var fl: Fleet.FleetInstance = reg.get_fleet(fid)
		var port_id: String = String(fl.current_port_id)
		var ev_arr: Array = []
		_call_handle(ai, wctx, fl, port_id, now_tick, ev_arr)
		var p_dest: Variant = fl.voyage["route"]["destination"] if fl.voyage != null else null
		var p_buy: Dictionary = {}
		for gid in fl.cargo_hold.list_active_goods():
			p_buy[gid] = fl.cargo_hold.quantity_of(gid)
		var frz_d: Variant = ev_src["frz_dest"]
		var matched: bool = (p_dest == frz_d) and (p_dest == ev_src["pure_dest"])
		if matched:
			frz_matches += 1
		eval_out.append({
			"fleet_id": fid,
			"port_id": port_id,
			"pure_dest": p_dest,
			"frz_dest": frz_d,
			"pure_cargo_raw": p_buy,
			"pure_events": _normalize_events(ev_arr),
			"matched_frozen": matched,
		})

	if not led.assert_conservation():
		fails.append("section7 16 城帳本不守恆：%s" % Int128Math.take_error())
	var tel_s: Dictionary = _serialize_telemetry(ai, eval_fids)
	wctx.clear()

	return {
		"now_tick": now_tick,
		"money_scale": money_scale,
		"qty_scale": qty_scale,
		"ticks_per_day": tpd,
		"port_min_stay_ticks": min_stay,
		"min_voyage_ticks": min_vt,
		"trader_allow_negative": allow_neg,
		"gov_cash_raw": gov_cash,
		"dockyard_entity": dock_ent,
		"dockyard_cash_raw": int(sec["dockyard_cash_raw"]),
		"lighterage_entity": lt_ent,
		"lighterage_cash_raw": int(sec["lighterage_cash_raw"]),
		"traders_cash_raw": traders_cash,
		"tracked_goods": tracked_goods,
		"cities": cities_snap,
		"fleets": sec["fleets"],
		"archetypes": sec["archetypes"],
		"mandates": sec["mandates"],
		"away_hops": sec["away_hops"],
		"eval_results": eval_out,
		"frz_match_count": frz_matches,
		"frz_total_count": eval_out.size(),
		"tel": tel_s,
	}


# ---------------------------------------------------------------- 總入口

static func run(g: Dictionary, fails: Array) -> Dictionary:
	var t0: int = Time.get_ticks_usec()
	var tmpl: Dictionary = _load_templates(fails)
	if tmpl.is_empty():
		return {}

	var res: Dictionary = {
		"schema_version": g["schema_version"],
		"source_tag": g["source_tag"],
		"module": g["module"],
		"stagger_and_three_tools": _run_section1(g["stagger_and_three_tools"], tmpl, fails),
		"roamer_funnel_and_aging_eta_guard": _run_section2(g["roamer_funnel_and_aging_eta_guard"], tmpl, fails),
		"home_port_loop_and_forced_2hop": _run_section3(g["home_port_loop_and_forced_2hop"], tmpl, fails),
		"stop_loss_7a_and_redzone_repair": _run_section4(g["stop_loss_7a_and_redzone_repair"], tmpl, fails),
		"reposition_7b_piggyback_and_compare": _run_section5(g["reposition_7b_piggyback_and_compare"], tmpl, fails),
		"end_to_end_docked_lifecycle": _run_section6(g["end_to_end_docked_lifecycle"], tmpl, fails),
		"real_world_16city_crosscheck": _run_section7(g["real_world_16city_crosscheck"], tmpl, fails),
	}
	var elapsed_us: int = Time.get_ticks_usec() - t0
	print("[M4B] trader_dispatch 總耗時: %d.%03d ms" % [elapsed_us / 1000, elapsed_us % 1000])
	return res
