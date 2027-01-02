extends RefCounted
## 城內酒館（Tavern）水手池、軍械「配發即核銷」補給與海寇傳聞子系統（Stage 2 / G9B）。
## 1:1 移植 Python src/silver_sim/tavern.py（全模組零浮點、零寫死船型 ID）。
##
## 核心守恆設計：
## 1. 每港維護獨立 PortSailorPool 待募水手池（隨總人口比例放大與每日自然回補，不扣減工坊居民）。
## 2. 水手安家銀一律自船隊業主錢包經 SAILOR_RECRUITMENT 轉入 MARS_POOL，並記入 OpEx.sailor_recruitment_raw。
## 3. 武器 weapons 補充至船隊 armory_pts 採「配發即核銷（只進不出）」：
##    ① 優先免稅自本港自家商棧撥用（計入 pending_armory_consumed_raw 與 OpEx.armory_supply_raw）；
##    ② 差額於單價上限內向本港市場購買（呼叫 accounting_engine.consume_events 套用賣方營收／稅費／COGS，並補記 OpEx.armory_supply_raw）。

const IntFrac = preload("res://core/num/int_frac.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Market = preload("res://core/economy/market.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")

const WEAPON_GOOD_ID: String = "weapons"
const TRADER_TYPE_STR: String = "trader"
const PLAYER_TYPE_STR: String = "player"
const MEMO_RECRUIT_PREFIX: String = "tavern_recruit:"

## 預設設定常數（來源：economy_rules.json / tavern.py 規格已定）。
const DEFAULT_POOL_CAP_MIN: int = 20
const DEFAULT_DAILY_REGEN_MIN: int = 2
const DEFAULT_ARMORY_PTS_PER_SAILOR_CAP: int = 100
const DEFAULT_ARMORY_PTS_PER_WEAPON_UNIT: int = 300
const DEFAULT_RUMOR_MAX_HOPS: int = 2
const DEFAULT_RECRUIT_FEE_TAELS: int = 15
const DEFAULT_AUTO_ARMORY_MAX_UNIT_TAELS: int = 120

var _config: Dictionary = {}
var _money_scale: int = 10000
var _qty_scale: int = 100
var _pools: Dictionary = {}
var _total_crew_recruited: int = 0
var _total_recruit_cash_raw: int = 0
var _total_armory_weapons_raw: int = 0
var _total_armory_cost_raw: int = 0
var _pending_armory_consumed_raw: Dictionary = {}


func _init(p_config: Dictionary, p_money_scale: int, p_qty_scale: int) -> void:
	_config = p_config.duplicate(true)
	_money_scale = p_money_scale
	_qty_scale = p_qty_scale


static func _parse_bf(v: Variant, fallback: Array) -> Array:
	if v == null:
		return fallback
	if v is Array and BigFrac.is_valid(v):
		return v as Array
	if v is PackedInt64Array and IntFrac.is_valid(v as PackedInt64Array):
		return BigFrac.from_int_frac(v as PackedInt64Array)
	return BigFrac.from_variant(v)


static func make_config(raw: Dictionary, enabled_override: Variant = null) -> Dictionary:
	var is_enabled: bool = bool(raw.get("enabled", true)) if enabled_override == null else bool(enabled_override)
	return {
		"enabled": is_enabled,
		"recruit_fee_per_sailor": _parse_bf(raw.get("recruit_fee_per_sailor", null), BigFrac.from_int(DEFAULT_RECRUIT_FEE_TAELS)),
		"pool_cap_min": int(raw.get("pool_cap_min", DEFAULT_POOL_CAP_MIN)),
		"pool_cap_per_pop_ratio": _parse_bf(raw.get("pool_cap_per_pop_ratio", null), BigFrac.make_ints(18, 100)),
		"daily_regen_min": int(raw.get("daily_regen_min", DEFAULT_DAILY_REGEN_MIN)),
		"daily_regen_per_pop_ratio": _parse_bf(raw.get("daily_regen_per_pop_ratio", null), BigFrac.make_ints(25, 1000)),
		"undercrew_speed_floor_ratio": _parse_bf(raw.get("undercrew_speed_floor_ratio", null), BigFrac.make_ints(1, 2)),
		"armory_pts_per_sailor_cap": int(raw.get("armory_pts_per_sailor_cap", DEFAULT_ARMORY_PTS_PER_SAILOR_CAP)),
		"armory_pts_per_weapon_unit": int(raw.get("armory_pts_per_weapon_unit", DEFAULT_ARMORY_PTS_PER_WEAPON_UNIT)),
		"default_auto_armory_max_unit_price": _parse_bf(raw.get("default_auto_armory_max_unit_price", null), BigFrac.from_int(DEFAULT_AUTO_ARMORY_MAX_UNIT_TAELS)),
		"ai_auto_recruit_enabled": bool(raw.get("ai_auto_recruit_enabled", true)),
		"rumor_max_hops": int(raw.get("rumor_max_hops", DEFAULT_RUMOR_MAX_HOPS)),
	}


static func _ceil_div(num: int, den: int) -> int:
	if num <= 0:
		return 0
	return (num + den - 1) / den


func _money_raw_city_receives(amount_bf: Array) -> int:
	var scaled: Array = BigFrac.mul(amount_bf, BigFrac.from_int(_money_scale))
	if BigFrac.sign_of(scaled) <= 0:
		return 0
	return BigFrac.ceil_int(scaled)


func config() -> Dictionary:
	return _config


func enabled() -> bool:
	return bool(_config.get("enabled", false))


func set_enabled(val: bool) -> void:
	_config["enabled"] = val


func total_crew_recruited() -> int:
	return _total_crew_recruited


func total_recruit_cash_raw() -> int:
	return _total_recruit_cash_raw


func total_armory_weapons_raw() -> int:
	return _total_armory_weapons_raw


func total_armory_cost_raw() -> int:
	return _total_armory_cost_raw


func pending_armory_consumed_raw() -> Dictionary:
	return _pending_armory_consumed_raw.duplicate()


func consume_pending_armory_consumed() -> Dictionary:
	var snap: Dictionary = _pending_armory_consumed_raw.duplicate()
	_pending_armory_consumed_raw.clear()
	return snap


func _compute_pool_params(total_pop: int) -> Array:
	var pop: int = maxi(0, total_pop)
	var pop_bf: Array = BigFrac.from_int(pop)
	var cap_calc: int = BigFrac.floor_int(BigFrac.mul(_config["pool_cap_per_pop_ratio"] as Array, pop_bf))
	var regen_calc: int = BigFrac.floor_int(BigFrac.mul(_config["daily_regen_per_pop_ratio"] as Array, pop_bf))
	var cap: int = maxi(int(_config["pool_cap_min"]), cap_calc)
	var regen: int = maxi(int(_config["daily_regen_min"]), regen_calc)
	return [cap, regen]


func ensure_pools(world: Object) -> void:
	var cids: PackedStringArray = world.call("list_city_ids")
	for cid in cids:
		if not _pools.has(cid):
			var sim: Object = world.call("get_city", cid)
			var params: Array = _compute_pool_params(int(sim.call("total_population")))
			_pools[cid] = {
				"city_id": cid,
				"available": int(params[0]),
				"cap": int(params[0]),
				"daily_regen": int(params[1]),
			}


func get_pool(city_id: String) -> Variant:
	return _pools.get(city_id, null)


func regen_daily_pools(world: Object) -> void:
	if not enabled():
		return
	ensure_pools(world)
	var cids: PackedStringArray = world.call("list_city_ids")
	for cid in cids:
		var sim: Object = world.call("get_city", cid)
		var params: Array = _compute_pool_params(int(sim.call("total_population")))
		var cap: int = int(params[0])
		var regen: int = int(params[1])
		var pool: Dictionary = _pools[cid] as Dictionary
		pool["cap"] = cap
		pool["daily_regen"] = regen
		pool["available"] = mini(cap, int(pool["available"]) + regen)


func recruit_fee_raw_for(count: int) -> int:
	if count <= 0:
		return 0
	return _money_raw_city_receives(_config["recruit_fee_per_sailor"] as Array) * count


func recruit_sailors(
		world: Object,
		fleet_id: String,
		requested_count: int,
		ship_id: String = "",
		round_index: int = 0,
		cash_reserve_floor_raw: int = 0) -> Dictionary:
	if not enabled():
		return {"ok": false, "error": "tavern_disabled", "message": "酒館系統未啟用"}
	if requested_count <= 0:
		return {"ok": false, "error": "invalid_count", "message": "招募人數須大於 0"}
	var fl_reg: Fleet.FleetRegistry = world.call("fleet_registry")
	if not fl_reg.has_fleet(fleet_id):
		return {"ok": false, "error": "fleet_not_found", "message": "找不到指定船隊"}
	var fleet: Fleet.FleetInstance = fl_reg.get_fleet(fleet_id)
	if fleet.in_combat:
		return {"ok": false, "error": "in_combat", "message": "交戰中無法招募水手"}
	if fleet.status != Fleet.STATUS_DOCKED or fleet.current_port_id == null:
		return {"ok": false, "error": "not_docked", "message": "船隊未停泊於港口"}
	var city_id: String = String(fleet.current_port_id)
	ensure_pools(world)
	if not _pools.has(city_id):
		return {"ok": false, "error": "unknown_port", "message": "找不到本港酒館"}
	var pool: Dictionary = _pools[city_id] as Dictionary

	var target_ships: Array = []
	for s_v in fleet.ships:
		var sh: Dictionary = s_v as Dictionary
		if ship_id.is_empty() or String(sh["ship_id"]) == ship_id:
			target_ships.append(sh)
	if target_ships.is_empty():
		return {"ok": false, "error": "ship_not_found", "message": "找不到指定船隻"}

	var total_space: int = 0
	for sh_v in target_ships:
		var sh: Dictionary = sh_v as Dictionary
		var st: Dictionary = sh["ship_type"] as Dictionary
		var max_c: int = int(st["max_crew"])
		var std_c: int = int(st["standard_crew"])
		var cap_c: int = max_c if max_c > 0 else std_c
		total_space += maxi(0, cap_c - int(sh["crew_count"]))
	if total_space <= 0:
		return {"ok": false, "error": "crew_full", "message": "水手編制已滿"}
	var pool_avail: int = int(pool["available"])
	if pool_avail <= 0:
		return {"ok": false, "error": "pool_empty", "message": "本港酒館暫無待募水手"}

	var unit_raw: int = _money_raw_city_receives(_config["recruit_fee_per_sailor"] as Array)
	var ledger: Ledger = world.call("ledger")
	var bal_raw: int = ledger.balance_of(fleet.owner_account_idx)
	var usable_raw: int = maxi(0, bal_raw - maxi(0, cash_reserve_floor_raw))
	var max_afford: int = requested_count if unit_raw <= 0 else (usable_raw / unit_raw if usable_raw > 0 else 0)
	if max_afford <= 0:
		return {"ok": false, "error": "insufficient_funds", "message": "庫銀不足以支付招募安家銀"}

	var hire_cnt: int = mini(mini(requested_count, total_space), mini(pool_avail, max_afford))
	if hire_cnt <= 0:
		return {"ok": false, "error": "nothing_hired", "message": "無可招募人數"}

	var fee_raw: int = unit_raw * hire_cnt
	var eff_round: int = round_index if round_index > 0 else (int(world.call("current_day")) + 1)
	if fee_raw > 0:
		var mars_idx: int = ledger.find_account(Ledger.AccountType.MARS_POOL, Ledger.MARS_POOL_ENTITY_ID)
		ledger.transfer(eff_round, Ledger.make_spec(
			Ledger.MoneyFlowCategory.SAILOR_RECRUITMENT,
			fleet.owner_account_idx,
			mars_idx,
			fee_raw,
			Ledger.ExpenseNature.ACTIVE,
			"%s%s:%s:%d" % [MEMO_RECRUIT_PREFIX, city_id, fleet_id, hire_cnt]
		))
	pool["available"] = pool_avail - hire_cnt

	# 先補不足 min_crew 者，再補至 max_crew（固定 ship_id 順序確保決定性）
	var remaining: int = hire_cnt
	var alloc: Dictionary = {}
	for sh_v in target_ships:
		if remaining <= 0:
			break
		var sh: Dictionary = sh_v as Dictionary
		var st: Dictionary = sh["ship_type"] as Dictionary
		var sid: String = String(sh["ship_id"])
		var need_min: int = maxi(0, int(st["min_crew"]) - int(sh["crew_count"]))
		if need_min > 0:
			var give: int = mini(remaining, need_min)
			alloc[sid] = int(alloc.get(sid, 0)) + give
			remaining -= give
	for sh_v in target_ships:
		if remaining <= 0:
			break
		var sh: Dictionary = sh_v as Dictionary
		var st: Dictionary = sh["ship_type"] as Dictionary
		var sid: String = String(sh["ship_id"])
		var max_c: int = int(st["max_crew"])
		var std_c: int = int(st["standard_crew"])
		var cap_c: int = max_c if max_c > 0 else std_c
		var already: int = int(alloc.get(sid, 0))
		var space: int = maxi(0, cap_c - (int(sh["crew_count"]) + already))
		if space > 0:
			var give2: int = mini(remaining, space)
			alloc[sid] = already + give2
			remaining -= give2

	var new_ships: Array = []
	for sh_v in fleet.ships:
		var sh: Dictionary = sh_v as Dictionary
		var sid: String = String(sh["ship_id"])
		if alloc.has(sid):
			var swc: Dictionary = Fleet.ship_with_crew(sh, int(sh["crew_count"]) + int(alloc[sid]))
			new_ships.append(swc["ship"] if bool(swc.get("ok", false)) else sh)
		else:
			new_ships.append(sh)
	fleet.replace_ships(new_ships)
	_total_crew_recruited += hire_cnt
	_total_recruit_cash_raw += fee_raw

	var acc: Object = world.call("accounting_engine")
	if acc != null:
		acc.call("record_sailor_recruitment", fleet.owner_account_ref, fleet_id, fee_raw)

	return {
		"ok": true,
		"city_id": city_id,
		"fleet_id": fleet_id,
		"hired_count": hire_cnt,
		"cost_raw": fee_raw,
		"pool_remaining": int(pool["available"]),
		"allocations": alloc,
	}


func supply_fleet_armory(
		world: Object,
		fleet_id: String,
		desired_weapon_units: int,
		max_unit_price_raw: int = -1,
		round_index: int = 0,
		cash_reserve_floor_raw: int = 0) -> Dictionary:
	if not enabled():
		return {"ok": false, "error": "tavern_disabled", "message": "酒館與軍械系統未啟用"}
	var fl_reg: Fleet.FleetRegistry = world.call("fleet_registry")
	if not fl_reg.has_fleet(fleet_id):
		return {"ok": false, "error": "fleet_not_found", "message": "找不到指定船隊"}
	var fleet: Fleet.FleetInstance = fl_reg.get_fleet(fleet_id)
	if fleet.in_combat:
		return {"ok": false, "error": "in_combat", "message": "交戰中無法補充軍械"}
	if fleet.status != Fleet.STATUS_DOCKED or fleet.current_port_id == null:
		return {"ok": false, "error": "not_docked", "message": "船隊未停泊於港口"}
	var city_id: String = String(fleet.current_port_id)
	var sim: Object = world.call("get_city", city_id)
	var pts_per_unit: int = int(_config["armory_pts_per_weapon_unit"])
	var gap_pts: int = fleet.armory_pts_cap - fleet.armory_pts
	if gap_pts <= 0:
		return {"ok": false, "error": "armory_full", "message": "本隊軍械已滿"}
	var max_units_fit: int = _ceil_div(gap_pts, pts_per_unit)
	var target_units: int = max_units_fit if desired_weapon_units <= 0 else mini(desired_weapon_units, max_units_fit)
	if target_units <= 0:
		return {"ok": false, "error": "nothing_needed", "message": "無須補充軍械"}

	var price_cap_raw: int = 0
	if max_unit_price_raw > 0:
		price_cap_raw = max_unit_price_raw
	elif fleet.auto_armory_max_unit_price_raw > 0:
		price_cap_raw = fleet.auto_armory_max_unit_price_raw
	else:
		price_cap_raw = _money_raw_city_receives(_config["default_auto_armory_max_unit_price"] as Array)

	var acc: Object = world.call("accounting_engine")

	# ① 優先從自家商棧免稅撥用 weapons
	var from_wh_units: int = 0
	var from_wh_cost_raw: int = 0
	var wh: Warehouse = null
	if String(fleet.owner_account_ref[Fleet.ACCT_TYPE_POS]) == PLAYER_TYPE_STR:
		wh = world.call("get_player_warehouse", city_id, String(fleet.owner_account_ref[Fleet.ACCT_ENTITY_POS])) as Warehouse
	if wh != null and target_units > 0:
		var avail_wh_units: int = wh.quantity_of(WEAPON_GOOD_ID) / _qty_scale
		var take_units: int = mini(target_units, avail_wh_units)
		if take_units > 0:
			var take_raw: int = take_units * _qty_scale
			var wd: Array = wh.withdraw_with_accounting(WEAPON_GOOD_ID, take_raw)
			if not wd.is_empty():
				var ex_tax_cost_raw: int = int(wd[1])
				from_wh_units = take_units
				from_wh_cost_raw = ex_tax_cost_raw
				_pending_armory_consumed_raw[WEAPON_GOOD_ID] = int(_pending_armory_consumed_raw.get(WEAPON_GOOD_ID, 0)) + take_raw
				if acc != null:
					acc.call("record_armory_warehouse_pull", fleet.owner_account_ref, fleet_id, ex_tax_cost_raw)

	# ② 差額於單價上限內向本港市場購買
	var eff_round: int = round_index if round_index > 0 else (int(world.call("current_day")) + 1)
	var remain_units: int = target_units - from_wh_units
	var from_mkt_units: int = 0
	var from_mkt_trade_raw: int = 0
	var from_mkt_tax_raw: int = 0
	var mkt: Market = sim.call("market") as Market
	var tracked: PackedStringArray = sim.call("tracked_goods")
	var has_weapons: bool = false
	for tg in tracked:
		if tg == WEAPON_GOOD_ID:
			has_weapons = true
			break
	var ledger: Ledger = world.call("ledger")
	var reserve_floor: int = maxi(0, cash_reserve_floor_raw)
	if remain_units > 0 and has_weapons:
		for _i in range(remain_units):
			if mkt.city_warehouse.quantity_of(WEAPON_GOOD_ID) < _qty_scale:
				break
			var quote: Dictionary = mkt.quote_buy(WEAPON_GOOD_ID, _qty_scale, fleet.owner_account_idx)
			if quote.is_empty():
				break
			var unit_total_raw: int = int(quote["trade_amount_raw"]) + int(quote["tax_amount_raw"])
			if unit_total_raw > price_cap_raw:
				break
			if ledger.balance_of(fleet.owner_account_idx) - reserve_floor < unit_total_raw:
				break
			var rcpt: Dictionary = mkt.buy_from_city(eff_round, fleet.owner_account_idx, WEAPON_GOOD_ID, _qty_scale, null, fleet_id)
			if rcpt.is_empty():
				break
			_pending_armory_consumed_raw[WEAPON_GOOD_ID] = int(_pending_armory_consumed_raw.get(WEAPON_GOOD_ID, 0)) + _qty_scale
			var q_res: Dictionary = rcpt["quote"] as Dictionary
			var tr_raw: int = int(q_res["trade_amount_raw"])
			var tx_raw: int = int(q_res["tax_amount_raw"])
			from_mkt_units += 1
			from_mkt_trade_raw += tr_raw
			from_mkt_tax_raw += tx_raw
			if acc != null:
				acc.call("consume_events", rcpt.get("accounting_events", []) as Array)
				acc.call("record_armory_market_buy", fleet.owner_account_ref, fleet_id, tr_raw)

	var total_units: int = from_wh_units + from_mkt_units
	if total_units <= 0:
		return {"ok": false, "error": "no_weapons_supplied", "message": "商棧無存貨且市場無符合單價上限或庫銀條件之武器"}
	var added_pts: int = fleet.add_armory_pts(total_units * pts_per_unit)
	_total_armory_weapons_raw += total_units * _qty_scale
	_total_armory_cost_raw += from_wh_cost_raw + from_mkt_trade_raw + from_mkt_tax_raw
	return {
		"ok": true,
		"city_id": city_id,
		"fleet_id": fleet_id,
		"weapons_from_warehouse": from_wh_units,
		"weapons_from_market": from_mkt_units,
		"total_weapons": total_units,
		"added_armory_pts": added_pts,
		"armory_pts_now": fleet.armory_pts,
		"armory_pts_cap": fleet.armory_pts_cap,
		"cost_raw": from_wh_cost_raw + from_mkt_trade_raw + from_mkt_tax_raw,
	}


func auto_resupply_docked_fleet(world: Object, fleet: Fleet.FleetInstance, port_id: String, round_index: int) -> void:
	if not enabled() or fleet.in_combat:
		return
	if fleet.status != Fleet.STATUS_DOCKED or fleet.current_port_id == null or String(fleet.current_port_id) != port_id:
		return
	var mode: String = fleet.auto_recruit_mode
	if String(fleet.owner_account_ref[Fleet.ACCT_TYPE_POS]) == TRADER_TYPE_STR:
		if not bool(_config.get("ai_auto_recruit_enabled", true)):
			return
		if mode == Fleet.AUTO_RECRUIT_OFF:
			mode = Fleet.AUTO_RECRUIT_MIN
	if mode == Fleet.AUTO_RECRUIT_MIN and fleet.total_crew < fleet.total_min_crew:
		recruit_sailors(world, fleet.fleet_id, fleet.total_min_crew - fleet.total_crew, "", round_index)
	elif mode == Fleet.AUTO_RECRUIT_MAX and fleet.total_crew < fleet.total_max_crew:
		recruit_sailors(world, fleet.fleet_id, fleet.total_max_crew - fleet.total_crew, "", round_index)

	if fleet.auto_armory_enabled and fleet.armory_pts < fleet.armory_pts_cap:
		supply_fleet_armory(world, fleet.fleet_id, 0, -1, round_index)


func pirate_rumors_for_port(world: Object, port_id: String) -> Array:
	var pd: Object = world.call("pirate_director")
	if pd == null or not bool(pd.call("enabled")):
		return []
	var sc: SeaChart = world.call("sea_chart")
	var dist_map: Dictionary = {port_id: 0}
	var queue: Array = [port_id]
	var q_idx: int = 0
	var max_h: int = int(_config.get("rumor_max_hops", DEFAULT_RUMOR_MAX_HOPS))
	while q_idx < queue.size():
		var cur: String = String(queue[q_idx])
		q_idx += 1
		var d: int = int(dist_map[cur])
		if d >= max_h:
			continue
		for lane_v in sc.neighbors(cur):
			var nxt: String = String((lane_v as Dictionary).get("to", ""))
			if not dist_map.has(nxt):
				dist_map[nxt] = d + 1
				queue.append(nxt)
	var rumors: Array = []
	for band_v in (pd.call("list_active_bands") as Array):
		var cp_id: String = String(band_v.get("chokepoint_id"))
		if dist_map.has(cp_id):
			var cp_zh: String = sc.get_node_name_zh(cp_id)
			var det_bf: Array = band_v.call("total_deterrence_rating_bf")
			rumors.append({
				"band_id": String(band_v.get("band_id")),
				"name_zh_tw": String(band_v.get("name_zh_tw")),
				"chokepoint_id": cp_id,
				"chokepoint_name_zh": cp_zh if not cp_zh.is_empty() else cp_id,
				"hops": int(dist_map[cp_id]),
				"ship_count": (band_v.get("ships") as Array).size(),
				"deterrence": BigFrac.floor_int(det_bf),
			})
	rumors.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ha: int = int(a["hops"])
		var hb: int = int(b["hops"])
		if ha != hb:
			return ha < hb
		return String(a["band_id"]) < String(b["band_id"]))
	return rumors


func telemetry() -> Dictionary:
	return {
		"total_crew_recruited": _total_crew_recruited,
		"total_recruit_cash_raw": _total_recruit_cash_raw,
		"total_armory_weapons_raw": _total_armory_weapons_raw,
		"total_armory_cost_raw": _total_armory_cost_raw,
		"pool_count": _pools.size(),
	}


func export_save_state() -> Dictionary:
	var pools_out: Dictionary = {}
	var keys: Array = _pools.keys()
	keys.sort()
	for cid_v in keys:
		var cid: String = String(cid_v)
		var p: Dictionary = _pools[cid] as Dictionary
		pools_out[cid] = {
			"available": int(p["available"]),
			"cap": int(p["cap"]),
			"daily_regen": int(p["daily_regen"]),
		}
	return {
		"enabled": enabled(),
		"pools": pools_out,
		"total_crew_recruited": _total_crew_recruited,
		"total_recruit_cash_raw": _total_recruit_cash_raw,
		"total_armory_weapons_raw": _total_armory_weapons_raw,
		"total_armory_cost_raw": _total_armory_cost_raw,
		"pending_armory_consumed_raw": _pending_armory_consumed_raw.duplicate(),
	}


func restore_save_state(st: Variant) -> Dictionary:
	if st == null or not (st is Dictionary):
		return {"ok": true}
	var state: Dictionary = st as Dictionary
	if state.has("enabled"):
		_config["enabled"] = bool(state["enabled"])
	_pools.clear()
	var pools_in: Variant = state.get("pools", {})
	if pools_in is Dictionary:
		for cid_v in (pools_in as Dictionary):
			var cid: String = String(cid_v)
			var pd: Dictionary = (pools_in as Dictionary)[cid_v] as Dictionary
			_pools[cid] = {
				"city_id": cid,
				"available": int(pd.get("available", 0)),
				"cap": int(pd.get("cap", 0)),
				"daily_regen": int(pd.get("daily_regen", 0)),
			}
	_total_crew_recruited = int(state.get("total_crew_recruited", 0))
	_total_recruit_cash_raw = int(state.get("total_recruit_cash_raw", 0))
	_total_armory_weapons_raw = int(state.get("total_armory_weapons_raw", 0))
	_total_armory_cost_raw = int(state.get("total_armory_cost_raw", 0))
	_pending_armory_consumed_raw = {}
	var pac_in: Variant = state.get("pending_armory_consumed_raw", {})
	if pac_in is Dictionary:
		for k_v in (pac_in as Dictionary):
			_pending_armory_consumed_raw[String(k_v)] = int((pac_in as Dictionary)[k_v])
	return {"ok": true}
