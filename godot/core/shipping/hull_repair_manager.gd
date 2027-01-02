extends RefCounted
## L4B 修船流程管理器（1:1 移植 Python HullRepairManager）。
##
## 解耦：不依賴任何船隊類別；吃／回「標準化船隊字典」（契約見 hull_repair.gd 檔頭）。
## 對船隊／船隻的寫回（修後耐久 raw、repair_complete_tick）一律放在回傳的 fleet_update，由呼叫端套用；
## 本檔絕不修改傳入的船隊／船隻字典。管理器自身狀態（遙測、deferred 常規保養記錄）為本物件的顯式字典欄位：
## telemetry、routine_defer_cache、deferred_arrivals（可由 telemetry_snapshot 匯出）。
##
## 回傳慣例：{ok:true, ...} 或 {ok:false, error:Python 例外類別名}。
## execute_repair／try_auto_repair_fleet 成功時回傳：
##   {ok, receipt（null 代表 Python 回傳 None）, fleet_update（null 代表船隊無變動）, accounting_events（Array）}。
## fleet_update：{ship_hull_raw:{ship_id:新耐久 raw}, repair_complete_tick:int}。
## accounting_events（實際修船 repaired_ship_count > 0 時永遠附上，對應 Python AccountingEngine.record_ship_repair 呼叫）：
##   每筆 {kind: "record_ship_repair", payer_account: [類型字串, entity_id], fleet_id: String,
##         net_paid_raw: int, revenue_transfers: [[類型字串, entity_id, raw], ...]}。
## 失敗不得半途改動狀態：與 Python 一致，Python 在報價前會先清除該船隊的常規保養暫緩記錄，本檔同樣處理。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const HullRepair = preload("res://core/shipping/hull_repair.gd")

const EVENT_KIND: String = "record_ship_repair"
const ERR_TYPE: String = "TypeError"

## SHIP_REPAIR 備註前綴與格式（來源：規格已定，同 Python memo_str）。
const MEMO_PREFIX: String = "ship_repair:"
const MEMO_AT: String = "@"
const MEMO_SEP: String = ":"
## 暫緩記錄鍵分隔符（內部用，非遊戲數值）。
const DEFERRED_KEY_SEP: String = "\u0001"

var config: Dictionary = {}
var shipyards: Dictionary = {}
var ticks_per_day: int = 0
var money_scale: int = 0
var auto_upper_ratio: PackedInt64Array = PackedInt64Array()
var telemetry: Dictionary = {}
var routine_defer_cache: Dictionary = {}
var deferred_arrivals: Dictionary = {}
## 開發者審計開關（預設關閉；開啟時於修船會計事件附上 port_id 與 trigger_kind）。
static var audit_fields_enabled: bool = false


## 建立管理器。config 為 make_config 產出、shipyards_by_port 為 {port_id: make_shipyard 產出}。
## 回傳 {ok, manager} 或 {ok:false, error}（ticks_per_day / money_scale < 1 → ValueError）。
static func create(p_config: Dictionary, shipyards_by_port: Dictionary, p_ticks_per_day: int, p_money_scale: int) -> Dictionary:
	if p_ticks_per_day < 1 or p_money_scale < 1:
		return {"ok": false, "error": HullRepair.ERR_VALUE}
	var m: RefCounted = load("res://core/shipping/hull_repair_manager.gd").new()
	m.config = p_config
	m.shipyards = shipyards_by_port.duplicate()
	m.ticks_per_day = p_ticks_per_day
	m.money_scale = p_money_scale
	m.auto_upper_ratio = HullRepair.fmax(p_config["red_zone_mandatory_ratio"], p_config["routine_repair_threshold_ratio"])
	m.telemetry = _new_telemetry()
	return {"ok": true, "manager": m}


static func _new_telemetry() -> Dictionary:
	return {
		"total_repair_cost_raw": 0, "dockyard_received_raw": 0, "split_received_total_raw": 0,
		"repair_spend_by_account_raw": {}, "dockyard_received_by_account_raw": {},
		"repair_fleet_events": 0, "repair_ship_events": 0, "routine_repair_events": 0,
		"mandatory_repair_events": 0, "manual_repair_events": 0, "manual_emergency_repair_events": 0,
		"routine_repair_deferred_low_cash": 0, "emergency_credit_repair_events": 0,
		"emergency_credit_total_raw": 0, "min_observed_hull_ratio": IntFrac.one(),
		"yellow_slowed_departures": 0, "illegal_damaged_or_repairing_departure_count": 0,
		"scheduled_extra_repair_ticks": 0, "scheduled_extra_repair_ship_ticks": 0,
	}


static func _fail(kind: String) -> Dictionary:
	return {"ok": false, "error": kind}


static func _fail_from_state() -> Dictionary:
	var e: String = Int128Math.take_error()
	return {"ok": false, "error": e if e != "" else HullRepair.ERR_VALUE}


static func _none_result() -> Dictionary:
	return {"ok": true, "receipt": null, "fleet_update": null, "accounting_events": []}


static func _acct_pair(ledger: Ledger, idx: int) -> Array:
	return [Ledger.ACCOUNT_TYPE_VALUES[ledger.account_type_of(idx)], ledger.account_entity_of(idx)]


func enabled() -> bool:
	return config["enabled"]


func has_shipyard(port_id: String) -> bool:
	return shipyards.has(port_id)


func ship_zone(ship: Dictionary) -> String:
	if not config["enabled"]:
		return HullRepair.ZONE_GREEN
	return HullRepair.classify_hull_zone(HullRepair.ship_hull_ratio(ship), config)


## 船隊有效航速（IntFrac）；修船停用時為基準航速。
func fleet_effective_speed(fleet: Dictionary) -> PackedInt64Array:
	return HullRepair.fleet_effective_speed(fleet, config if config["enabled"] else null)


func fleet_requires_mandatory_repair(fleet: Dictionary) -> bool:
	if not config["enabled"]:
		return false
	return HullRepair.fcmp(HullRepair.fleet_min_hull_ratio(fleet), config["red_zone_mandatory_ratio"]) <= 0


func _default_reserve_money_raw(ship_count: int) -> int:
	return _reserve_raw(config["routine_repair_working_capital_per_fleet_ship"], ship_count)


func _reserve_raw(per_ship: PackedInt64Array, ship_count: int) -> int:
	var f: PackedInt64Array = HullRepair.fmul(per_ship, HullRepair.fint(ship_count))
	if not IntFrac.is_valid(f):
		return 0
	return FixedPoint.money_from_fraction(f[0], f[1], money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)


## 暫緩常規保養快取是否命中（同一停留、同一船況、現款仍低於所需餘額時為 true）。
func _defer_cache_hit(fleet: Dictionary, port_id: String, shipyard: Dictionary, min_ratio: PackedInt64Array, target: PackedInt64Array, reserve_raw: int, balance_raw: int) -> bool:
	if not routine_defer_cache.has(fleet["fleet_id"]):
		return false
	var c: Array = routine_defer_cache[fleet["fleet_id"]]
	return c[0] == port_id \
		and c[1] == fleet["arrived_tick"] \
		and c[2] == (fleet["ships"] as Array).size() \
		and IntFrac.eq(c[3], min_ratio) \
		and c[4] == HullRepair.fleet_hull_sum_raw(fleet) \
		and IntFrac.eq(c[5], target) \
		and IntFrac.eq(c[6], shipyard["price_multiplier"]) \
		and c[7] == reserve_raw \
		and balance_raw < c[8]


## O(1) 前置快篩：停港船隊是否真的需要切進修船階段。回傳 {ok, value}。
func needs_auto_repair_evaluation(fleet: Dictionary, port_id: String, balance_raw: int, allow_negative_buy: bool, has_cargo: bool) -> Dictionary:
	if not config["enabled"]:
		return {"ok": true, "value": false}
	var min_ratio: PackedInt64Array = HullRepair.fleet_min_hull_ratio(fleet)
	if HullRepair.fcmp(min_ratio, auto_upper_ratio) > 0:
		return {"ok": true, "value": false}
	if HullRepair.fcmp(min_ratio, config["red_zone_mandatory_ratio"]) <= 0:
		return {"ok": true, "value": true}
	if HullRepair.fcmp(min_ratio, config["routine_repair_threshold_ratio"]) > 0:
		return {"ok": true, "value": false}
	if has_cargo:
		return {"ok": true, "value": false}
	if not allow_negative_buy:
		var shipyard: Variant = shipyards.get(port_id)
		if shipyard != null:
			var reserve: int = _default_reserve_money_raw((fleet["ships"] as Array).size())
			if _defer_cache_hit(fleet, port_id, shipyard, min_ratio, config["routine_repair_target_ratio"], reserve, balance_raw):
				return {"ok": true, "value": false}
	return {"ok": true, "value": true}


## 靠港瞬間一次結算航程自然損耗。voyage：{departed_tick:int, route:{total, segments, wear_ratio}}。
## 回傳 {ok, fleet_update}（無變動為 null）。修船停用時完全不動作（同 Python）。
func apply_arrival_wear(fleet: Dictionary, voyage: Dictionary, current_tick: int) -> Dictionary:
	if not config["enabled"]:
		return {"ok": true, "fleet_update": null}
	routine_defer_cache.erase(fleet["fleet_id"])
	Int128Math.clear_error()
	var actual_ticks: int = maxi(1, current_tick - voyage["departed_tick"])
	var updated: Dictionary = {}
	var floor_ratio: PackedInt64Array = config["natural_wear_floor_ratio"]
	var cur_min: PackedInt64Array = telemetry["min_observed_hull_ratio"]
	var acc_sailed: int = int(voyage.get("accumulated_sailed_cells_raw", 0))
	var acc_weighted: int = int(voyage.get("accumulated_weighted_wear_raw", 0))
	var seg0_skip: PackedInt64Array = HullRepair.to_frac(voyage.get("reroute_seg0_skip_cells", IntFrac.zero()))
	for ship in fleet["ships"]:
		var max_raw: int = ship["max_hull_raw"]
		var old_raw: int = ship["current_hull_raw"]
		var floor_raw: int = 0
		if floor_ratio[0] > 0:
			floor_raw = Int128Math.mul_div_ceil(floor_ratio[0], max_raw, floor_ratio[1])
		var new_raw: int = old_raw
		if acc_sailed > 0:
			var wear_bf: Array = HullRepair.compute_accumulated_voyage_hull_wear_ratio_big(
				voyage["route"], actual_ticks, ticks_per_day, ship["ship_type"], acc_sailed, acc_weighted, seg0_skip
			)
			if not BigFrac.is_valid(wear_bf):
				return _fail_from_state()
			if BigFrac.sign_of(wear_bf) > 0 and old_raw > floor_raw:
				var wear_raw_big: int = BigFrac.ceil_int(BigFrac.mul(wear_bf, BigFrac.from_int(max_raw)))
				new_raw = maxi(floor_raw, old_raw - wear_raw_big)
		else:
			var wear: PackedInt64Array = HullRepair.compute_voyage_hull_wear_ratio(voyage["route"], actual_ticks, ticks_per_day, ship["ship_type"])
			if not IntFrac.is_valid(wear):
				return _fail_from_state()
			if wear[0] > 0 and old_raw > floor_raw:
				var wear_raw: int = Int128Math.mul_div_ceil(wear[0], max_raw, wear[1])
				new_raw = maxi(floor_raw, old_raw - wear_raw)
		if Int128Math.last_error != "":
			return _fail_from_state()
		if new_raw != old_raw:
			updated[ship["ship_id"]] = new_raw
		var obs: PackedInt64Array = HullRepair.fmake(new_raw, max_raw)
		if HullRepair.fcmp(obs, cur_min) < 0:
			cur_min = obs
	telemetry["min_observed_hull_ratio"] = cur_min
	if updated.is_empty():
		return {"ok": true, "fleet_update": null}
	return {"ok": true, "fleet_update": {"ship_hull_raw": updated, "repair_complete_tick": fleet["repair_complete_tick"]}}


## 報價。target_ratio 為 null 時用 routine_repair_target_ratio。回傳 {ok, quote} 或錯誤。
## quote：{fleet_id, port_id, requested_target_ratio, ships:[行報價], total_cost, fleet_repair_hours,
##   fleet_repair_ticks, repaired_ship_count}（分數為 [分子, 分母]，金額為 raw）。
func quote_fleet_repair(fleet: Dictionary, port_id: String, target_ratio: Variant = null) -> Dictionary:
	if not shipyards.has(port_id):
		return _fail(HullRepair.ERR_KEY)
	var shipyard: Dictionary = shipyards[port_id]
	Int128Math.clear_error()
	var resolved: PackedInt64Array = config["routine_repair_target_ratio"] if target_ratio == null else HullRepair.to_frac(target_ratio)
	if not IntFrac.is_valid(resolved):
		return _fail_from_state()
	if resolved[0] <= 0 or HullRepair.fcmp(resolved, IntFrac.one()) > 0:
		return _fail(HullRepair.ERR_VALUE)
	var lines: Array = []
	var total_cost: int = 0
	var max_hours: PackedInt64Array = IntFrac.zero()
	var max_ticks: int = 0
	var repaired: int = 0
	for ship in fleet["ships"]:
		var start_raw: int = ship["current_hull_raw"]
		var max_raw: int = ship["max_hull_raw"]
		var tgt: int = HullRepair.target_hull_raw_for_ship(ship, resolved)
		if tgt < 0:
			return _fail_from_state()
		var target_raw: int = maxi(start_raw, tgt)
		var start_r: PackedInt64Array = HullRepair.fmake(start_raw, max_raw)
		var target_r: PackedInt64Array = HullRepair.fmake(target_raw, max_raw)
		var hours: PackedInt64Array = IntFrac.zero()
		var ticks: int = 0
		var cost: int = 0
		if target_raw > start_raw:
			hours = HullRepair.compute_repair_hours(start_r, target_r, config, shipyard["speed_multiplier"])
			if not IntFrac.is_valid(hours):
				return _fail_from_state()
			ticks = HullRepair.compute_repair_ticks(hours, ticks_per_day, config["hours_per_day"])
			if ticks < 0:
				return _fail_from_state()
			cost = HullRepair.compute_ship_repair_cost(start_r, target_r, ship["ship_type"], config, shipyard["price_multiplier"], money_scale)
			if cost < 0:
				return _fail_from_state()
			repaired += 1
			total_cost += cost
			if HullRepair.fcmp(hours, max_hours) > 0:
				max_hours = hours
			if ticks > max_ticks:
				max_ticks = ticks
		lines.append({
			"ship_id": ship["ship_id"], "ship_type_id": ship["ship_type_id"],
			"start_hull_raw": start_raw, "target_hull_raw": target_raw, "max_hull_raw": max_raw,
			"start_ratio": HullRepair.frac_to_pair(start_r), "target_ratio": HullRepair.frac_to_pair(target_r),
			"repair_hours": HullRepair.frac_to_pair(hours), "repair_ticks": ticks, "repair_cost": cost,
		})
	if Int128Math.last_error != "":
		return _fail_from_state()
	return {"ok": true, "quote": {
		"fleet_id": fleet["fleet_id"], "port_id": port_id,
		"requested_target_ratio": HullRepair.frac_to_pair(resolved), "ships": lines,
		"total_cost": total_cost, "fleet_repair_hours": HullRepair.frac_to_pair(max_hours),
		"fleet_repair_ticks": max_ticks, "repaired_ship_count": repaired,
	}}


func _receipt(fleet_id: String, port_id: String, trigger_kind: String, round_index: int, current_tick: int, complete_tick: int, target: PackedInt64Array, quoted_total: int, net_paid: int, passive_credit: int, repaired: int, transfers: Array, quote: Dictionary) -> Dictionary:
	return {
		"fleet_id": fleet_id, "port_id": port_id, "trigger_kind": trigger_kind, "round_index": round_index,
		"current_tick": current_tick, "repair_complete_tick": complete_tick,
		"requested_target_ratio": HullRepair.frac_to_pair(target), "quoted_total_cost": quoted_total,
		"net_paid_cost": net_paid, "passive_credit_used": passive_credit, "repaired_ship_count": repaired,
		"revenue_transfers": transfers, "quote": quote,
	}


## 執行船塢扣款過帳（SHIP_REPAIR 分流）並回傳修後狀態更新。expense_nature 為 Ledger.ExpenseNature。
func execute_repair(fleet: Dictionary, port_id: String, ledger: Ledger, round_index: int, current_tick: int, port_min_stay_ticks: int, target_ratio: Variant, trigger_kind: String, expense_nature: int) -> Dictionary:
	if not config["enabled"]:
		return _fail(HullRepair.ERR_RUNTIME)
	if fleet["status"] != HullRepair.FLEET_DOCKED:
		return _fail(HullRepair.ERR_NOT_DOCKED)
	if fleet["current_port_id"] != port_id:
		return _fail(HullRepair.ERR_NOT_DOCKED_AT_PORT)
	if HullRepair.fleet_is_repairing(fleet, current_tick):
		return _fail(HullRepair.ERR_REPAIR_IN_PROGRESS)
	routine_defer_cache.erase(fleet["fleet_id"])
	if not shipyards.has(port_id):
		return _fail(HullRepair.ERR_KEY)
	var shipyard: Dictionary = shipyards[port_id]
	if target_ratio == null:
		return _fail(ERR_TYPE)
	var q: Dictionary = quote_fleet_repair(fleet, port_id, target_ratio)
	if not q["ok"]:
		return q
	var quote: Dictionary = q["quote"]
	var target: PackedInt64Array = HullRepair.to_frac(target_ratio)
	if quote["repaired_ship_count"] == 0:
		var rc0: Dictionary = _receipt(fleet["fleet_id"], port_id, trigger_kind, round_index, current_tick,
				fleet["repair_complete_tick"], target, 0, 0, 0, 0, [], quote)
		return {"ok": true, "receipt": rc0, "fleet_update": null, "accounting_events": []}

	var payer: int = fleet["owner_account"]
	Int128Math.clear_error()
	var bal_before: int = ledger.balance_of(payer)
	if Int128Math.last_error != "":
		return _fail_from_state()
	var splits: Variant = HullRepair.compute_revenue_split_transfers(quote["total_cost"], shipyard)
	if splits == null:
		return _fail_from_state()

	var specs: Array = []
	var posted: Array = []
	var net_paid: int = 0
	var memo: String = "%s%s%s%s%s%s" % [MEMO_PREFIX, fleet["fleet_id"], MEMO_AT, port_id, MEMO_SEP, trigger_kind]
	for pair in splits:
		if pair[0] == payer or pair[1] <= 0:
			continue
		specs.append(Ledger.make_spec(Ledger.MoneyFlowCategory.SHIP_REPAIR, payer, pair[0], pair[1], expense_nature, memo))
		posted.append(pair)
		net_paid += pair[1]
	if not specs.is_empty():
		ledger.transfer_atomic(round_index, specs)
		if Int128Math.last_error != "":
			return _fail_from_state()

	var passive_credit: int = 0
	if expense_nature == Ledger.ExpenseNature.PASSIVE:
		passive_credit = maxi(0, net_paid - maxi(0, bal_before))

	var updated: Dictionary = {}
	for sq in quote["ships"]:
		if sq["target_hull_raw"] > sq["start_hull_raw"]:
			updated[sq["ship_id"]] = sq["target_hull_raw"]
	var complete_tick: int = current_tick + quote["fleet_repair_ticks"]
	var new_complete: int = maxi(fleet["repair_complete_tick"], complete_tick)

	var tel: Dictionary = telemetry
	tel["total_repair_cost_raw"] += net_paid
	var spend: Dictionary = tel["repair_spend_by_account_raw"]
	spend[payer] = spend.get(payer, 0) + net_paid
	var posted_pairs: Array = []
	for pair in posted:
		tel["split_received_total_raw"] += pair[1]
		if ledger.account_type_of(pair[0]) == Ledger.AccountType.DOCKYARD:
			tel["dockyard_received_raw"] += pair[1]
			var dr: Dictionary = tel["dockyard_received_by_account_raw"]
			dr[pair[0]] = dr.get(pair[0], 0) + pair[1]
		var acct_p: Array = _acct_pair(ledger, pair[0])
		posted_pairs.append([acct_p[0], acct_p[1], pair[1]])
	tel["repair_fleet_events"] += 1
	tel["repair_ship_events"] += quote["repaired_ship_count"]
	match trigger_kind:
		HullRepair.TRIGGER_AUTO_ROUTINE:
			tel["routine_repair_events"] += 1
		HullRepair.TRIGGER_AUTO_MANDATORY:
			tel["mandatory_repair_events"] += 1
		HullRepair.TRIGGER_AUTO_EMERGENCY_CREDIT:
			tel["mandatory_repair_events"] += 1
			tel["emergency_credit_repair_events"] += 1
			tel["emergency_credit_total_raw"] += passive_credit
		HullRepair.TRIGGER_MANUAL:
			tel["manual_repair_events"] += 1
		HullRepair.TRIGGER_MANUAL_EMERGENCY:
			tel["manual_emergency_repair_events"] += 1
			tel["emergency_credit_repair_events"] += 1
			tel["emergency_credit_total_raw"] += passive_credit
	var normal_depart: int = maxi(current_tick, maxi(fleet["arrived_tick"] + port_min_stay_ticks, fleet["min_depart_tick_floor"]))
	var extra_ticks: int = maxi(0, complete_tick - normal_depart)
	tel["scheduled_extra_repair_ticks"] += extra_ticks
	tel["scheduled_extra_repair_ship_ticks"] += extra_ticks * (fleet["ships"] as Array).size()

	var receipt: Dictionary = _receipt(fleet["fleet_id"], port_id, trigger_kind, round_index, current_tick, complete_tick,
			target, quote["total_cost"], net_paid, passive_credit, quote["repaired_ship_count"], posted_pairs, quote)
	var repair_ev: Dictionary = {
		"kind": EVENT_KIND,
		"payer_account": _acct_pair(ledger, payer),
		"fleet_id": fleet["fleet_id"],
		"net_paid_raw": net_paid,
		"revenue_transfers": posted_pairs.duplicate(true),
	}
	if audit_fields_enabled:
		repair_ev["port_id"] = port_id
		repair_ev["trigger_kind"] = trigger_kind
	var events: Array = [repair_ev]
	return {
		"ok": true, "receipt": receipt, "accounting_events": events,
		"fleet_update": {"ship_hull_raw": updated, "repair_complete_tick": new_complete},
	}


## 自動化進塢維修入口（嚴禁透支常規與防卡死紅線急救）。opts 可含：
## mandatory_only(bool)、routine_threshold_override、routine_target_override、working_capital_per_ship_override（皆 null 或分數）。
func try_auto_repair_fleet(fleet: Dictionary, port_id: String, ledger: Ledger, round_index: int, current_tick: int, port_min_stay_ticks: int, allow_negative_buy: bool, opts: Dictionary = {}) -> Dictionary:
	if not config["enabled"] or HullRepair.fleet_is_repairing(fleet, current_tick):
		return _none_result()
	Int128Math.clear_error()
	var min_ratio: PackedInt64Array = HullRepair.fleet_min_hull_ratio(fleet)
	var red_thresh: PackedInt64Array = config["red_zone_mandatory_ratio"]
	var is_red: bool = HullRepair.fcmp(min_ratio, red_thresh) <= 0
	if opts.get("mandatory_only", false) and not is_red:
		return _none_result()
	var routine_thresh: PackedInt64Array = config["routine_repair_threshold_ratio"]
	if opts.get("routine_threshold_override") != null:
		routine_thresh = HullRepair.to_frac(opts["routine_threshold_override"])
	if not is_red and HullRepair.fcmp(min_ratio, routine_thresh) > 0:
		return _none_result()
	if not shipyards.has(port_id):
		return _fail(HullRepair.ERR_KEY)
	var shipyard: Dictionary = shipyards[port_id]
	var payer: int = fleet["owner_account"]
	var balance: int = ledger.balance_of(payer)
	if Int128Math.last_error != "":
		return _fail_from_state()
	var wc: PackedInt64Array = config["routine_repair_working_capital_per_fleet_ship"]
	if opts.get("working_capital_per_ship_override") != null:
		wc = HullRepair.to_frac(opts["working_capital_per_ship_override"])
	var ship_count: int = (fleet["ships"] as Array).size()
	var reserve: int = 0
	if not allow_negative_buy:
		reserve = _reserve_raw(wc, ship_count)
	var routine_target: PackedInt64Array = config["routine_repair_target_ratio"]
	if opts.get("routine_target_override") != null:
		routine_target = HullRepair.to_frac(opts["routine_target_override"])
	if Int128Math.last_error != "":
		return _fail_from_state()

	if is_red:
		var fq: Dictionary = quote_fleet_repair(fleet, port_id, routine_target)
		if not fq["ok"]:
			return fq
		if allow_negative_buy:
			return execute_repair(fleet, port_id, ledger, round_index, current_tick, port_min_stay_ticks,
					routine_target, HullRepair.TRIGGER_AUTO_MANDATORY, Ledger.ExpenseNature.PASSIVE)
		if balance - fq["quote"]["total_cost"] >= reserve:
			return execute_repair(fleet, port_id, ledger, round_index, current_tick, port_min_stay_ticks,
					routine_target, HullRepair.TRIGGER_AUTO_MANDATORY, Ledger.ExpenseNature.ACTIVE)
		var available_pos: int = maxi(0, balance)
		var min_emerg: PackedInt64Array = config["emergency_repair_target_ratio"]
		var upper: PackedInt64Array = routine_target
		if HullRepair.fcmp(min_emerg, routine_target) > 0:
			upper = HullRepair.fmax(min_emerg, routine_target)
		var best: Variant = HullRepair.compute_max_affordable_target_ratio(fleet, available_pos, shipyard, config, min_emerg, upper, money_scale)
		if Int128Math.last_error != "":
			return _fail_from_state()
		if best != null:
			return execute_repair(fleet, port_id, ledger, round_index, current_tick, port_min_stay_ticks,
					best, HullRepair.TRIGGER_AUTO_MANDATORY, Ledger.ExpenseNature.ACTIVE)
		return execute_repair(fleet, port_id, ledger, round_index, current_tick, port_min_stay_ticks,
				config["emergency_repair_target_ratio"], HullRepair.TRIGGER_AUTO_EMERGENCY_CREDIT, Ledger.ExpenseNature.PASSIVE)

	# 常規保養：嚴格為主動 ACTIVE 支出且必保周轉金底線。
	if not allow_negative_buy:
		if _defer_cache_hit(fleet, port_id, shipyard, min_ratio, routine_target, reserve, balance):
			return _none_result()
	var rq: Dictionary = quote_fleet_repair(fleet, port_id, routine_target)
	if not rq["ok"]:
		return rq
	var routine_quote: Dictionary = rq["quote"]
	if routine_quote["repaired_ship_count"] == 0:
		return _none_result()
	if not allow_negative_buy and balance - routine_quote["total_cost"] < reserve:
		_record_deferred_routine(fleet["fleet_id"], fleet["arrived_tick"])
		routine_defer_cache[fleet["fleet_id"]] = [
			port_id, fleet["arrived_tick"], ship_count, min_ratio, HullRepair.fleet_hull_sum_raw(fleet),
			routine_target, shipyard["price_multiplier"], reserve, routine_quote["total_cost"] + reserve,
		]
		return _none_result()
	return execute_repair(fleet, port_id, ledger, round_index, current_tick, port_min_stay_ticks, routine_target,
			HullRepair.TRIGGER_AUTO_ROUTINE,
			Ledger.ExpenseNature.PASSIVE if allow_negative_buy else Ledger.ExpenseNature.ACTIVE)


## 同一次靠港停留若因周轉金不足暫緩常規保養，至多只計數一次。
func _record_deferred_routine(fleet_id: String, arrived_tick: int) -> bool:
	var key: String = "%s%s%d" % [fleet_id, DEFERRED_KEY_SEP, arrived_tick]
	if deferred_arrivals.has(key):
		return false
	deferred_arrivals[key] = [fleet_id, arrived_tick]
	telemetry["routine_repair_deferred_low_cash"] += 1
	return true


## 出航瞬間檢查是否違規（紅線危船或未完修出航）與是否屬黃燈降速航次。
func record_departure(fleet: Dictionary, current_tick: int) -> void:
	if not config["enabled"]:
		return
	var min_ratio: PackedInt64Array = HullRepair.fleet_min_hull_ratio(fleet)
	if HullRepair.fleet_is_repairing(fleet, current_tick) or HullRepair.fcmp(min_ratio, config["red_zone_mandatory_ratio"]) <= 0:
		telemetry["illegal_damaged_or_repairing_departure_count"] += 1
	elif HullRepair.fcmp(min_ratio, config["yellow_zone_upper_ratio"]) <= 0:
		telemetry["yellow_slowed_departures"] += 1


# ---------------------------------------------------------------- 狀態匯出

static func _sorted_account_rows(ledger: Ledger, by_idx: Dictionary) -> Array:
	var rows: Array = []
	for idx in ledger.sorted_indices():
		if by_idx.has(idx):
			rows.append([Ledger.ACCOUNT_TYPE_VALUES[ledger.account_type_of(idx)], ledger.account_entity_of(idx), by_idx[idx]])
	return rows


static func _deferred_less(a: Array, b: Array) -> bool:
	if String(a[0]) != String(b[0]):
		return String(a[0]) < String(b[0])
	return int(a[1]) < int(b[1])


## 匯出管理器狀態為 JSON 友善字典（遙測、暫緩記錄、常規保養暫緩快取；帳戶以 [類型, entity_id, raw] 依帳戶順序排序）。
func telemetry_snapshot(ledger: Ledger) -> Dictionary:
	var out: Dictionary = {}
	for k in telemetry:
		var v: Variant = telemetry[k]
		if k == "repair_spend_by_account_raw" or k == "dockyard_received_by_account_raw":
			out[k] = _sorted_account_rows(ledger, v)
		elif k == "min_observed_hull_ratio":
			out[k] = HullRepair.frac_to_pair(v)
		else:
			out[k] = v
	var deferred: Array = []
	for key in deferred_arrivals:
		deferred.append(deferred_arrivals[key])
	deferred.sort_custom(_deferred_less)
	out["deferred_arrivals"] = deferred
	var cache_rows: Array = []
	var ids: Array = routine_defer_cache.keys()
	ids.sort()
	for fid in ids:
		var c: Array = routine_defer_cache[fid]
		cache_rows.append([fid, c[0], c[1], c[2], HullRepair.frac_to_pair(c[3]), c[4],
				HullRepair.frac_to_pair(c[5]), HullRepair.frac_to_pair(c[6]), c[7], c[8]])
	out["routine_defer_cache"] = cache_rows
	return out


func export_save_state() -> Dictionary:
	return {
		"telemetry": telemetry.duplicate(true),
		"routine_defer_cache": routine_defer_cache.duplicate(true),
		"deferred_arrivals": deferred_arrivals.duplicate(true),
	}


func restore_save_state(st: Dictionary) -> Dictionary:
	telemetry = (st["telemetry"] as Dictionary).duplicate(true)
	routine_defer_cache = (st["routine_defer_cache"] as Dictionary).duplicate(true)
	deferred_arrivals = (st["deferred_arrivals"] as Dictionary).duplicate(true)
	return {"ok": true}
