extends RefCounted
## 船型規格、船隻、船隊編制、屬性快取、停港交易／倉船互搬與全世界貨物守恆（1:1 移植 Python src/silver_sim/fleet.py）。
##
## 【解耦與 M3A 橋接契約】
##   - 單向依賴 M1/M2/M3A：完全無循環 preload，禁止繼承自身 inner class。
##   - FleetInstance 同時保有 owner_account_idx: int（供 market.gd 與 hull_repair_manager.gd）
##     與 owner_account_ref: [類型字串, entity_id]（供 harbor_lighterage.gd、倉庫與無狀態 accounting_events）。
##   - 提供 to_lighterage_dict() / apply_lighterage_timing_update() 與 to_repair_dict() / apply_repair_update()
##     直接對接 M3A 的 HarborLighterage 與 HullRepairManager。
##   - split_fleet / merge_fleets 回傳無狀態 accounting_events（retire_fleets_for_reorg）；
##     add_ship_to_fleet 同步維護 _ship_ids 且回傳空 accounting_events（絕不歸零船隊損益）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Market = preload("res://core/economy/market.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const HullRepair = preload("res://core/shipping/hull_repair.gd")
const CargoHold = preload("res://core/shipping/cargo_hold.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"
const ERR_INSUFFICIENT_STOCK: String = "InsufficientStockError"
const ERR_CARGO_CAPACITY: String = "CargoCapacityExceededError"
const ERR_NOT_DOCKED: String = "FleetNotDockedError"
const ERR_NOT_DOCKED_AT_PORT: String = "FleetNotDockedAtPortError"
const ERR_OWNERSHIP: String = "FleetOwnershipError"
const ERR_PORT_STAY: String = "PortStayNotMetError"
const ERR_HULL_TOO_DAMAGED: String = "FleetHullTooDamagedError"
const ERR_REPAIR_IN_PROGRESS: String = "FleetRepairInProgressError"
const ERR_INSUFFICIENT_CREW: String = "FleetInsufficientCrewError"
const ERR_IN_COMBAT: String = "FleetInCombatError"
const ERR_GLOBAL_GOODS_CONSERVATION: String = "GlobalGoodsConservationError"

const AUTO_RECRUIT_OFF: String = "off"
const AUTO_RECRUIT_MIN: String = "min_crew"
const AUTO_RECRUIT_MAX: String = "max_crew"
const VALID_AUTO_RECRUIT_MODES: PackedStringArray = [AUTO_RECRUIT_OFF, AUTO_RECRUIT_MIN, AUTO_RECRUIT_MAX]

## 船型定位字串值（對應 Python ShipRole.value；禁止寫死 ship_type_id）。
const ROLE_TRADE: String = "trade"
const ROLE_ARMED_TRADE: String = "armed_trade"
const ROLE_WARSHIP: String = "warship"
const ROLE_PIRATE_EXCLUSIVE: String = "pirate_exclusive"
const SHIP_ROLE_VALUES: PackedStringArray = [ROLE_TRADE, ROLE_ARMED_TRADE, ROLE_WARSHIP, ROLE_PIRATE_EXCLUSIVE]
const AI_MERCHANT_SHIP_ROLES: PackedStringArray = [ROLE_TRADE, ROLE_ARMED_TRADE]

## 船隻吃水等級字串值（對應 Python DraftClass.value）。
const DRAFT_SHALLOW: String = "shallow"
const DRAFT_DEEP: String = "deep"
const DRAFT_CLASS_VALUES: PackedStringArray = [DRAFT_SHALLOW, DRAFT_DEEP]

## 船隊航行狀態字串值（對應 Python FleetStatus.value）。
const STATUS_DOCKED: String = "docked"
const STATUS_SAILING: String = "sailing"

## 船隊重編歸檔會計事件 kind（對應 Python AccountingEngine.retire_fleets_for_reorg）。
const EVENT_RETIRE_FLEETS: String = "retire_fleets_for_reorg"

## 未傳入選填整數參數時的哨兵（對應 Python None）。
const NO_TICK: int = -1

## 帳戶對索引與長度。
const ACCT_TYPE_POS: int = 0
const ACCT_ENTITY_POS: int = 1
const ACCT_PAIR_SIZE: int = 2
const FRAC_NUM_POS: int = 0
const FRAC_DEN_POS: int = 1
const FRAC_PAIR_SIZE: int = 2

## ShipTypeSpec 與 Ship 規格已定預設常數（單位與來源見各行註解）。
## 用途：單船定點耐久預設縮放倍率 100（單位：raw/耐久單位；來源：fleet.py:L259 / economy_v15.md §7.5 規格已定）。
const DEFAULT_HULL_SCALE: int = 100
## 用途：預設船隻最大耐久 100（單位：耐久單位；來源：fleet.py:L100 規格已定）。
const DEFAULT_MAX_HULL_NUM: int = 100
const DEFAULT_MAX_HULL_DEN: int = 1
## 用途：預設惡劣海況耐久磨損係數 1（單位：倍率；來源：fleet.py:L102 規格已定）。
const DEFAULT_ROUGH_SEA_WEAR_NUM: int = 1
const DEFAULT_ROUGH_SEA_WEAR_DEN: int = 1
## 用途：軍械點上限每名最大水手配額（單位：點/人；來源：economy_rules.json / tavern.py 規格已定）。
const ARMORY_PTS_PER_MAX_CREW: int = 100
## 用途：缺員跛行航速下限比例預設 1/2（單位：比率；來源：economy_rules.json / fleet.py 規格已定）。
const DEFAULT_UNDERCREW_FLOOR_NUM: int = 1
const DEFAULT_UNDERCREW_FLOOR_DEN: int = 2
## 用途：預設修船費率係數 1（單位：倍率；來源：fleet.py:L113 規格已定）。
const DEFAULT_REPAIR_COST_MULT_NUM: int = 1
const DEFAULT_REPAIR_COST_MULT_DEN: int = 1
## 用途：預設接舷戰倍率 1（單位：倍率；來源：fleet.py:L110 規格已定）。
const DEFAULT_BOARDING_MULT_NUM: int = 1
const DEFAULT_BOARDING_MULT_DEN: int = 1
## 用途：未提供可選整數欄位時之預設起點（單位：人／門／天；來源：fleet.py:L96-115 規格已定）。
const DEFAULT_MIN_CREW: int = 0
const DEFAULT_STANDARD_CREW: int = 0
const DEFAULT_MAX_CREW: int = 0
const DEFAULT_CANNONS: int = 0
const DEFAULT_BUILD_DAYS: int = 0
## 用途：預設旗標（可建造 true、可擄獲 false、防接舷 false；來源：fleet.py:L105-111 規格已定）。
const DEFAULT_BUILDABLE: bool = true
const DEFAULT_CAPTURABLE: bool = false
const DEFAULT_ANTI_BOARDING: bool = false


static func _to_frac(v: Variant) -> PackedInt64Array:
	if v is PackedInt64Array:
		var pf: PackedInt64Array = v
		if pf.size() == FRAC_PAIR_SIZE:
			return pf
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	if typeof(v) == TYPE_INT:
		return IntFrac.from_int(v)
	if typeof(v) == TYPE_STRING:
		return FixedPoint.parse_decimal(v)
	if v is Array:
		var a: Array = v
		if a.size() == FRAC_PAIR_SIZE and typeof(a[0]) == TYPE_INT and typeof(a[1]) == TYPE_INT:
			return IntFrac.make(a[0], a[1])
		Int128Math._fail(ERR_TYPE)
		return PackedInt64Array()
	Int128Math._fail(ERR_TYPE)
	return PackedInt64Array()


static func _fail_dict(kind: String) -> Dictionary:
	return {"ok": false, "error": kind}


static func _fail_from_state() -> Dictionary:
	var e: String = Int128Math.take_error()
	return {"ok": false, "error": e if e != "" else ERR_VALUE}


# ================================================================ ShipTypeSpec 與 Ship

## 建立並驗證 ShipTypeSpec（1:1 對應 Python ShipTypeSpec.__post_init__）。
## 回傳 {ok:true, ship_type:Dictionary} 或 {ok:false, error:類別名}。
static func make_ship_type(spec: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	for req in ["ship_type_id", "speed_cells_per_tick", "cargo_capacity", "crew_wage_per_day"]:
		if not spec.has(req):
			return _fail_dict(ERR_KEY)
	if typeof(spec["ship_type_id"]) != TYPE_STRING:
		return _fail_dict(ERR_TYPE)
	var st_id: String = spec["ship_type_id"]
	if st_id.is_empty():
		return _fail_dict(ERR_VALUE)

	var speed: PackedInt64Array = _to_frac(spec["speed_cells_per_tick"])
	var cap: PackedInt64Array = _to_frac(spec["cargo_capacity"])
	var wage: PackedInt64Array = _to_frac(spec["crew_wage_per_day"])
	if Int128Math.last_error != "":
		return _fail_from_state()
	if IntFrac.sign(speed) <= 0 or IntFrac.sign(cap) < 0 or IntFrac.sign(wage) < 0:
		return _fail_dict(ERR_VALUE)

	var min_c: Variant = spec.get("min_crew", DEFAULT_MIN_CREW)
	var std_c: Variant = spec.get("standard_crew", DEFAULT_STANDARD_CREW)
	var max_c: Variant = spec.get("max_crew", DEFAULT_MAX_CREW)
	if typeof(min_c) != TYPE_INT or typeof(std_c) != TYPE_INT or typeof(max_c) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	var min_crew: int = min_c
	var standard_crew: int = std_c
	var max_crew: int = max_c
	if min_crew < 0 or standard_crew < 0 or max_crew < 0:
		return _fail_dict(ERR_VALUE)

	if standard_crew == 0 and min_crew > 0:
		standard_crew = min_crew
	if standard_crew < min_crew:
		return _fail_dict(ERR_VALUE)
	if max_crew == 0 and standard_crew > 0:
		max_crew = standard_crew
	if max_crew < standard_crew:
		return _fail_dict(ERR_VALUE)

	var sailor_wage: Variant = null
	if spec.has("sailor_wage_per_day") and spec["sailor_wage_per_day"] != null:
		var sw: PackedInt64Array = _to_frac(spec["sailor_wage_per_day"])
		if Int128Math.last_error != "":
			return _fail_from_state()
		if IntFrac.sign(sw) < 0:
			return _fail_dict(ERR_VALUE)
		var expected_wage: PackedInt64Array = IntFrac.mul(IntFrac.from_int(standard_crew), sw)
		if Int128Math.last_error != "":
			return _fail_from_state()
		if not IntFrac.eq(wage, expected_wage):
			return _fail_dict(ERR_VALUE)
		sailor_wage = sw

	var max_hull: PackedInt64Array = _to_frac(spec["max_hull"]) if spec.has("max_hull") else IntFrac.make(DEFAULT_MAX_HULL_NUM, DEFAULT_MAX_HULL_DEN)
	var base_wear: PackedInt64Array = _to_frac(spec["base_wear_rate_per_sailing_day"]) if spec.has("base_wear_rate_per_sailing_day") else IntFrac.zero()
	var rough_wear: PackedInt64Array = _to_frac(spec["rough_sea_wear_factor"]) if spec.has("rough_sea_wear_factor") else IntFrac.make(DEFAULT_ROUGH_SEA_WEAR_NUM, DEFAULT_ROUGH_SEA_WEAR_DEN)
	var base_price: PackedInt64Array = _to_frac(spec["base_price"]) if spec.has("base_price") else IntFrac.zero()
	var ref_price: PackedInt64Array = _to_frac(spec["reference_price"]) if spec.has("reference_price") else IntFrac.zero()
	if Int128Math.last_error != "":
		return _fail_from_state()
	if IntFrac.sign(max_hull) <= 0 or IntFrac.sign(base_wear) < 0 or IntFrac.sign(rough_wear) < 0:
		return _fail_dict(ERR_VALUE)
	if IntFrac.sign(base_price) < 0 or IntFrac.sign(ref_price) < 0:
		return _fail_dict(ERR_VALUE)
	if IntFrac.sign(ref_price) == 0 and IntFrac.sign(base_price) > 0:
		ref_price = base_price
	elif IntFrac.sign(base_price) == 0 and IntFrac.sign(ref_price) > 0:
		base_price = ref_price
	elif IntFrac.sign(ref_price) > 0 and IntFrac.sign(base_price) > 0 and not IntFrac.eq(ref_price, base_price):
		return _fail_dict(ERR_VALUE)

	var ship_role: Variant = spec.get("ship_role", ROLE_TRADE)
	if typeof(ship_role) != TYPE_STRING or SHIP_ROLE_VALUES.find(ship_role) < 0:
		return _fail_dict(ERR_VALUE)
	var draft_class: Variant = spec.get("draft_class", DRAFT_SHALLOW)
	if typeof(draft_class) != TYPE_STRING or DRAFT_CLASS_VALUES.find(draft_class) < 0:
		return _fail_dict(ERR_VALUE)

	var buildable: Variant = spec.get("buildable", DEFAULT_BUILDABLE)
	var capturable: Variant = spec.get("capturable", DEFAULT_CAPTURABLE)
	var anti_boarding: Variant = spec.get("anti_boarding", DEFAULT_ANTI_BOARDING)
	if typeof(buildable) != TYPE_BOOL or typeof(capturable) != TYPE_BOOL or typeof(anti_boarding) != TYPE_BOOL:
		return _fail_dict(ERR_TYPE)

	var cannons: Variant = spec.get("cannons", DEFAULT_CANNONS)
	var build_days: Variant = spec.get("build_days", DEFAULT_BUILD_DAYS)
	if typeof(cannons) != TYPE_INT or typeof(build_days) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	if cannons < 0 or build_days < 0:
		return _fail_dict(ERR_VALUE)

	var deterrence: PackedInt64Array = _to_frac(spec["deterrence_rating"]) if spec.has("deterrence_rating") else IntFrac.zero()
	var boarding: PackedInt64Array = _to_frac(spec["boarding_mult"]) if spec.has("boarding_mult") else IntFrac.make(DEFAULT_BOARDING_MULT_NUM, DEFAULT_BOARDING_MULT_DEN)
	var repair_mult: PackedInt64Array = _to_frac(spec["repair_cost_multiplier"]) if spec.has("repair_cost_multiplier") else IntFrac.make(DEFAULT_REPAIR_COST_MULT_NUM, DEFAULT_REPAIR_COST_MULT_DEN)
	if Int128Math.last_error != "":
		return _fail_from_state()
	if IntFrac.sign(deterrence) < 0 or IntFrac.sign(boarding) <= 0 or IntFrac.sign(repair_mult) <= 0:
		return _fail_dict(ERR_VALUE)

	var origin_region: Variant = spec.get("origin_region", "")
	if typeof(origin_region) != TYPE_STRING:
		return _fail_dict(ERR_TYPE)

	var eff_ref: PackedInt64Array = ref_price if IntFrac.sign(ref_price) > 0 else base_price
	var is_ai_trade: bool = buildable and AI_MERCHANT_SHIP_ROLES.find(ship_role) >= 0
	var is_deep: bool = draft_class == DRAFT_DEEP

	return {
		"ok": true,
		"ship_type": {
			"ship_type_id": st_id,
			"speed_cells_per_tick": speed,
			"cargo_capacity": cap,
			"crew_wage_per_day": wage,
			"min_crew": min_crew,
			"standard_crew": standard_crew,
			"max_crew": max_crew,
			"sailor_wage_per_day": sailor_wage,
			"max_hull": max_hull,
			"base_wear_rate_per_sailing_day": base_wear,
			"rough_sea_wear_factor": rough_wear,
			"base_price": base_price,
			"ship_role": ship_role,
			"buildable": buildable,
			"capturable": capturable,
			"draft_class": draft_class,
			"cannons": cannons,
			"deterrence_rating": deterrence,
			"boarding_mult": boarding,
			"anti_boarding": anti_boarding,
			"origin_region": origin_region,
			"repair_cost_multiplier": repair_mult,
			"reference_price": ref_price,
			"build_days": build_days,
			"effective_reference_price": eff_ref,
			"is_ai_trade_ship": is_ai_trade,
			"is_deep_draft": is_deep,
		},
	}


## 由 data/ships.json 單筆條目＋全域水手日薪建立 ShipTypeSpec（不寫死任何船型）。
static func make_ship_type_from_data(entry: Dictionary, sailor_wage_per_day: Variant) -> Dictionary:
	Int128Math.clear_error()
	var sw: PackedInt64Array = _to_frac(sailor_wage_per_day)
	if Int128Math.last_error != "":
		return _fail_from_state()
	var min_c: Variant = entry.get("min_crew", DEFAULT_MIN_CREW)
	var std_c: Variant = entry.get("standard_crew", DEFAULT_STANDARD_CREW)
	if typeof(min_c) != TYPE_INT or typeof(std_c) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	var resolved_std: int = min_c if (std_c == 0 and min_c > 0) else std_c
	var crew_wage: PackedInt64Array = IntFrac.mul(IntFrac.from_int(resolved_std), sw)
	if Int128Math.last_error != "":
		return _fail_from_state()
	var spec: Dictionary = entry.duplicate()
	spec["sailor_wage_per_day"] = sw
	spec["crew_wage_per_day"] = crew_wage
	return make_ship_type(spec)


## 建立單艘船隻字典（1:1 對應 Python Ship.__post_init__；未指定 crew_count 自動補齊 standard_crew）。
## 輸出格式直接相容 hull_repair.gd。
static func make_ship(
		ship_id: String,
		ship_type: Dictionary,
		crew_count: Variant = null,
		hull_scale: Variant = DEFAULT_HULL_SCALE,
		current_hull_raw: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	if ship_id.is_empty():
		return _fail_dict(ERR_VALUE)
	var resolved_crew: Variant = ship_type["standard_crew"] if crew_count == null else crew_count
	if typeof(resolved_crew) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	var crew_i: int = resolved_crew
	if crew_i < 0:
		return _fail_dict(ERR_VALUE)
	if ship_type["max_crew"] > 0 and crew_i > ship_type["max_crew"]:
		return _fail_dict(ERR_VALUE)
	if typeof(hull_scale) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	var hs: int = hull_scale
	if hs < 1:
		return _fail_dict(ERR_VALUE)

	var max_hull_f: PackedInt64Array = ship_type["max_hull"]
	var max_scaled: PackedInt64Array = IntFrac.mul(max_hull_f, IntFrac.from_int(hs))
	if Int128Math.last_error != "":
		return _fail_from_state()
	if max_scaled[FRAC_DEN_POS] != 1 or max_scaled[FRAC_NUM_POS] < 1:
		return _fail_dict(ERR_VALUE)
	var max_raw: int = max_scaled[FRAC_NUM_POS]

	var resolved_hull: Variant = max_raw if current_hull_raw == null else current_hull_raw
	if typeof(resolved_hull) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	var hull_i: int = resolved_hull
	if hull_i < 0 or hull_i > max_raw:
		return _fail_dict(ERR_VALUE)

	var hull_ratio: PackedInt64Array = IntFrac.make(hull_i, max_raw)
	var cur_hull_f: PackedInt64Array = IntFrac.make(hull_i, hs)
	var daily_wage: PackedInt64Array = ship_type["crew_wage_per_day"]
	if ship_type["sailor_wage_per_day"] != null:
		daily_wage = IntFrac.mul(IntFrac.from_int(crew_i), ship_type["sailor_wage_per_day"])
	if Int128Math.last_error != "":
		return _fail_from_state()

	return {
		"ok": true,
		"ship": {
			"ship_id": ship_id,
			"ship_type_id": ship_type["ship_type_id"],
			"ship_type": ship_type,
			"crew_count": crew_i,
			"hull_scale": hs,
			"current_hull_raw": hull_i,
			"max_hull_raw": max_raw,
			"hull_ratio": hull_ratio,
			"current_hull": cur_hull_f,
			"daily_crew_wage": daily_wage,
		},
	}


static func ship_with_hull_raw(ship: Dictionary, new_hull_raw: int) -> Dictionary:
	return make_ship(ship["ship_id"], ship["ship_type"], ship["crew_count"], ship["hull_scale"], new_hull_raw)


static func ship_with_crew(ship: Dictionary, new_crew: int) -> Dictionary:
	return make_ship(ship["ship_id"], ship["ship_type"], new_crew, ship["hull_scale"], ship["current_hull_raw"])


static func ship_with_hull_and_crew(ship: Dictionary, new_hull_raw: int, new_crew: int) -> Dictionary:
	return make_ship(ship["ship_id"], ship["ship_type"], new_crew, ship["hull_scale"], new_hull_raw)


static func _sort_ships(ships: Array) -> Array:
	var copy: Array = ships.duplicate()
	copy.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return String(a["ship_id"]) < String(b["ship_id"]))
	return copy


# ================================================================ FleetInstance

class FleetInstance extends RefCounted:
	var is_valid: bool = true
	var _fleet_id: String = ""
	var _owner_account_idx: int = -1
	var _owner_account_ref: Array = []
	var _ships: Array = []
	var _min_hull_ratio: PackedInt64Array = IntFrac.one()
	var _has_deep_draft_ship: bool = false
	var _deep_draft_cargo_capacity: PackedInt64Array = IntFrac.zero()
	var _speed_cells_per_tick: PackedInt64Array = IntFrac.zero()
	var _total_cargo_capacity: PackedInt64Array = IntFrac.zero()
	var _crew_wage_per_day: PackedInt64Array = IntFrac.zero()
	var _total_crew: int = 0
	var _total_min_crew: int = 0
	var _total_max_crew: int = 0
	var _total_deterrence_rating: PackedInt64Array = IntFrac.zero()
	var _total_cannons: int = 0
	var _armory_pts: int = 0
	var _auto_recruit_mode: String = AUTO_RECRUIT_MIN
	var _auto_armory_enabled: bool = false
	var _auto_armory_max_unit_price_raw: int = 0
	var _active_battle_id: String = ""
	var _pirate_immunity_until_tick: int = 0
	var _pirate_intercept_cooldown_until_tick: int = 0
	var _effective_speed_cache: Variant = null
	var _status: String = STATUS_DOCKED
	var _current_port_id: Variant = null
	var _arrived_tick: int = 0
	var _home_port_id: Variant = null
	var _voyage: Variant = null
	var _cargo_hold: CargoHold = null
	var _repair_complete_tick: int = 0
	var _min_depart_tick_floor: int = 0
	var _has_cargo_activity_at_port: bool = false
	var _queued_destination_id: String = ""
	var _queued_waypoints: Array[String] = []

	static func _sort_ships(ships: Array) -> Array:
		var copy: Array = ships.duplicate()
		copy.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return String(a["ship_id"]) < String(b["ship_id"]))
		return copy

	static func _ship_with_hull_raw(sh: Dictionary, new_hull_raw: Variant) -> Dictionary:
		if typeof(new_hull_raw) != TYPE_INT:
			return {"ok": false, "error": ERR_TYPE}
		var hull_i: int = new_hull_raw
		var max_raw: int = sh["max_hull_raw"]
		if hull_i < 0 or hull_i > max_raw:
			return {"ok": false, "error": ERR_VALUE}
		var hs: int = sh["hull_scale"]
		var next_sh: Dictionary = sh.duplicate()
		next_sh["current_hull_raw"] = hull_i
		next_sh["hull_ratio"] = IntFrac.make(hull_i, max_raw)
		next_sh["current_hull"] = IntFrac.make(hull_i, hs)
		return {"ok": true, "ship": next_sh}

	static func _validate_account_ref(acct_ref: Variant) -> String:
		if not (acct_ref is Array) or (acct_ref as Array).size() != ACCT_PAIR_SIZE:
			return ERR_TYPE
		var a: Array = acct_ref
		if typeof(a[ACCT_TYPE_POS]) != TYPE_STRING or typeof(a[ACCT_ENTITY_POS]) != TYPE_STRING:
			return ERR_TYPE
		var t_str: String = a[ACCT_TYPE_POS]
		if t_str != Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER] \
				and t_str != Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]:
			return ERR_OWNERSHIP
		if (a[ACCT_ENTITY_POS] as String).is_empty():
			return ERR_VALUE
		return ""

	func _init(
			p_fleet_id: String,
			p_owner_account_idx: int,
			p_owner_account_ref: Array,
			p_ships: Array,
			p_port_id: String,
			p_qty_scale: int,
			p_money_scale: int,
			p_arrived_tick: int = 0,
			p_home_port_id: Variant = null,
			p_repair_complete_tick: int = 0,
			p_min_depart_tick_floor: int = 0) -> void:
		if p_fleet_id.is_empty():
			is_valid = false
			Int128Math._fail(ERR_VALUE)
			return
		var ae: String = _validate_account_ref(p_owner_account_ref)
		if ae != "":
			is_valid = false
			Int128Math._fail(ae)
			return
		if p_ships.is_empty() or p_port_id.is_empty() or p_arrived_tick < 0:
			is_valid = false
			Int128Math._fail(ERR_VALUE)
			return
		if p_home_port_id != null:
			if typeof(p_home_port_id) != TYPE_STRING or (p_home_port_id as String).strip_edges().is_empty():
				is_valid = false
				Int128Math._fail(ERR_VALUE)
				return
		var seen: Dictionary = {}
		for sh in p_ships:
			var sid: String = sh["ship_id"]
			if seen.has(sid):
				is_valid = false
				Int128Math._fail(ERR_VALUE)
				return
			seen[sid] = true

		var ch: CargoHold = CargoHold.new(p_qty_scale, p_money_scale)
		if not ch.is_valid:
			is_valid = false
			return

		_fleet_id = p_fleet_id
		_owner_account_idx = p_owner_account_idx
		_owner_account_ref = [p_owner_account_ref[ACCT_TYPE_POS], p_owner_account_ref[ACCT_ENTITY_POS]]
		_ships = _sort_ships(p_ships)
		_status = STATUS_DOCKED
		_current_port_id = p_port_id
		_arrived_tick = p_arrived_tick
		_home_port_id = p_home_port_id
		_voyage = null
		_cargo_hold = ch
		_repair_complete_tick = p_repair_complete_tick
		_min_depart_tick_floor = p_min_depart_tick_floor
		_refresh_ship_caches()

	var fleet_id: String:
		get: return _fleet_id
	var home_port_id: Variant:
		get: return _home_port_id
	var owner_account_idx: int:
		get: return _owner_account_idx
	var owner_account_ref: Array:
		get: return _owner_account_ref
	var ships: Array:
		get: return _ships
	var status: String:
		get: return _status
	var current_port_id: Variant:
		get: return _current_port_id
	var arrived_tick: int:
		get: return _arrived_tick
	var repair_complete_tick: int:
		get: return _repair_complete_tick
	var min_depart_tick_floor: int:
		get: return _min_depart_tick_floor
	var has_cargo_activity_at_port: bool:
		get: return _has_cargo_activity_at_port
	var queued_destination_id: String:
		get: return _queued_destination_id
	var queued_waypoints: Array[String]:
		get: return _queued_waypoints
	var min_hull_ratio: PackedInt64Array:
		get: return _min_hull_ratio
	var voyage: Variant:
		get: return _voyage
	var cargo_hold: CargoHold:
		get: return _cargo_hold
	var speed_cells_per_tick: PackedInt64Array:
		get: return _speed_cells_per_tick
	var total_cargo_capacity: PackedInt64Array:
		get: return _total_cargo_capacity
	var has_deep_draft_ship: bool:
		get: return _has_deep_draft_ship
	var deep_draft_cargo_capacity: PackedInt64Array:
		get: return _deep_draft_cargo_capacity
	var crew_wage_per_day: PackedInt64Array:
		get: return _crew_wage_per_day
	var total_crew: int:
		get: return _total_crew
	var total_min_crew: int:
		get: return _total_min_crew
	var total_max_crew: int:
		get: return _total_max_crew
	var total_deterrence_rating: PackedInt64Array:
		get: return _total_deterrence_rating
	var total_cannons: int:
		get: return _total_cannons
	var has_min_crew_to_depart: bool:
		get: return _total_crew >= _total_min_crew
	var armory_pts: int:
		get: return _armory_pts
	var armory_pts_cap: int:
		get: return _total_max_crew * ARMORY_PTS_PER_MAX_CREW
	var auto_recruit_mode: String:
		get: return _auto_recruit_mode
	var auto_armory_enabled: bool:
		get: return _auto_armory_enabled
	var auto_armory_max_unit_price_raw: int:
		get: return _auto_armory_max_unit_price_raw
	var active_battle_id: String:
		get: return _active_battle_id
	var in_combat: bool:
		get: return not _active_battle_id.is_empty()
	var pirate_immunity_until_tick: int:
		get: return _pirate_immunity_until_tick
	var pirate_intercept_cooldown_until_tick: int:
		get: return _pirate_intercept_cooldown_until_tick

	func mark_cargo_activity_at_port() -> void:
		_has_cargo_activity_at_port = true

	func clear_cargo_activity_at_port() -> void:
		_has_cargo_activity_at_port = false

	func set_queued_departure(destination_id: String, waypoints: Array = []) -> void:
		_queued_destination_id = destination_id
		var clean: Array[String] = []
		for wp_v in waypoints:
			var wp_s: String = String(wp_v)
			if not wp_s.is_empty():
				clean.append(wp_s)
		_queued_waypoints = clean

	func clear_queued_departure() -> void:
		_queued_destination_id = ""
		_queued_waypoints = []

	func set_armory_pts(pts: int) -> void:
		_armory_pts = clampi(pts, 0, armory_pts_cap)

	func add_armory_pts(delta: int) -> int:
		if delta <= 0:
			return 0
		var before: int = _armory_pts
		_armory_pts = mini(armory_pts_cap, before + delta)
		return _armory_pts - before

	func consume_armory_pts(amount: int) -> int:
		if amount <= 0:
			return 0
		var used: int = mini(_armory_pts, amount)
		_armory_pts -= used
		return used

	func set_auto_recruit_mode(mode: String) -> bool:
		if mode not in VALID_AUTO_RECRUIT_MODES:
			Int128Math._fail(ERR_VALUE)
			return false
		_auto_recruit_mode = mode
		return true

	func set_auto_armory(enabled: bool, max_unit_price_raw: int = 0) -> void:
		_auto_armory_enabled = enabled
		_auto_armory_max_unit_price_raw = maxi(0, max_unit_price_raw)

	func set_active_battle_id(battle_id: String) -> void:
		_active_battle_id = battle_id

	func set_pirate_immunity_until_tick(tick: int) -> void:
		_pirate_immunity_until_tick = maxi(0, tick)

	func set_pirate_intercept_cooldown_until_tick(tick: int) -> void:
		_pirate_intercept_cooldown_until_tick = maxi(0, tick)

	func crew_speed_multiplier(floor_ratio: Variant = null) -> PackedInt64Array:
		var floor_f: PackedInt64Array = IntFrac.make(DEFAULT_UNDERCREW_FLOOR_NUM, DEFAULT_UNDERCREW_FLOOR_DEN)
		if floor_ratio != null:
			if floor_ratio is PackedInt64Array:
				floor_f = floor_ratio as PackedInt64Array
			elif floor_ratio is Array and (floor_ratio as Array).size() == FRAC_PAIR_SIZE:
				var fa: Array = floor_ratio as Array
				floor_f = IntFrac.make(int(fa[FRAC_NUM_POS]), int(fa[FRAC_DEN_POS]))
		if _total_min_crew <= 0 or _total_crew >= _total_min_crew:
			return IntFrac.one()
		if _total_crew <= 0:
			return floor_f
		var ratio: PackedInt64Array = IntFrac.make(_total_crew, _total_min_crew)
		return ratio if IntFrac.cmp(ratio, floor_f) > 0 else floor_f

	func is_repairing(current_tick: int) -> bool:
		return _status == STATUS_DOCKED and current_tick < _repair_complete_tick

	func earliest_departure_tick(port_min_stay_ticks: int, zero_stay_if_no_cargo: bool = false) -> int:
		var base_threshold: int = _arrived_tick if (zero_stay_if_no_cargo and not _has_cargo_activity_at_port) else (_arrived_tick + port_min_stay_ticks)
		return maxi(maxi(base_threshold, _repair_complete_tick), _min_depart_tick_floor)

	func _refresh_ship_caches() -> void:
		var first_st: Dictionary = _ships[0]["ship_type"]
		var min_hull: PackedInt64Array = _ships[0]["hull_ratio"]
		var has_deep: bool = false
		var deep_cap: PackedInt64Array = IntFrac.zero()
		var min_speed: PackedInt64Array = first_st["speed_cells_per_tick"]
		var tot_cap: PackedInt64Array = IntFrac.zero()
		var tot_wage: PackedInt64Array = IntFrac.zero()
		var tot_crew: int = 0
		var tot_min_crew: int = 0
		var tot_max_crew: int = 0
		var tot_det: PackedInt64Array = IntFrac.zero()
		var tot_cannons: int = 0
		for sh in _ships:
			var hr: PackedInt64Array = sh["hull_ratio"]
			if IntFrac.cmp(hr, min_hull) < 0:
				min_hull = hr
			var st: Dictionary = sh["ship_type"]
			var cap: PackedInt64Array = st["cargo_capacity"]
			tot_cap = IntFrac.add(tot_cap, cap)
			if st["is_deep_draft"]:
				has_deep = true
				deep_cap = IntFrac.add(deep_cap, cap)
			var sp: PackedInt64Array = st["speed_cells_per_tick"]
			if IntFrac.cmp(sp, min_speed) < 0:
				min_speed = sp
			tot_wage = IntFrac.add(tot_wage, sh["daily_crew_wage"])
			tot_crew += int(sh["crew_count"])
			var s_min_c: int = int(st.get("min_crew", 0))
			var s_max_c: int = int(st.get("max_crew", 0))
			var s_std_c: int = int(st.get("standard_crew", 0))
			tot_min_crew += s_min_c
			tot_max_crew += s_max_c if s_max_c > 0 else s_std_c
			tot_det = IntFrac.add(tot_det, st.get("deterrence_rating", IntFrac.zero()) as PackedInt64Array)
			tot_cannons += int(st.get("cannons", 0))
		_min_hull_ratio = min_hull
		_has_deep_draft_ship = has_deep
		_deep_draft_cargo_capacity = deep_cap
		_speed_cells_per_tick = min_speed
		_total_cargo_capacity = tot_cap
		_crew_wage_per_day = tot_wage
		_total_crew = tot_crew
		_total_min_crew = tot_min_crew
		_total_max_crew = tot_max_crew
		_total_deterrence_rating = tot_det
		_total_cannons = tot_cannons
		var cap_pts: int = tot_max_crew * 100
		if _armory_pts > cap_pts:
			_armory_pts = cap_pts
		_effective_speed_cache = null

	func effective_speed_cells_per_tick(hull_config: Variant = null, undercrew_floor_ratio: Variant = null) -> PackedInt64Array:
		var crew_mult: PackedInt64Array = crew_speed_multiplier(undercrew_floor_ratio)
		if hull_config == null or not hull_config["enabled"]:
			return _speed_cells_per_tick if IntFrac.eq(crew_mult, IntFrac.one()) else IntFrac.mul(_speed_cells_per_tick, crew_mult)
		var cfg: Dictionary = hull_config
		var y_up: PackedInt64Array = cfg["yellow_zone_upper_ratio"]
		var y_min: PackedInt64Array = cfg["yellow_min_speed_ratio"]
		var r_mand: PackedInt64Array = cfg["red_zone_mandatory_ratio"]
		if _effective_speed_cache != null:
			var c: Array = _effective_speed_cache
			if c[0] == true and IntFrac.eq(c[1], y_up) and IntFrac.eq(c[2], y_min) and IntFrac.eq(c[3], r_mand):
				return c[4] if IntFrac.eq(crew_mult, IntFrac.one()) else IntFrac.mul(c[4], crew_mult)
		var best: PackedInt64Array = PackedInt64Array()
		for sh in _ships:
			var mult: PackedInt64Array = HullRepair.compute_hull_speed_multiplier(sh["hull_ratio"], cfg)
			var spd: PackedInt64Array = IntFrac.mul(sh["ship_type"]["speed_cells_per_tick"], mult)
			if not IntFrac.is_valid(best) or IntFrac.cmp(spd, best) < 0:
				best = spd
		_effective_speed_cache = [true, y_up, y_min, r_mand, best]
		return best if IntFrac.eq(crew_mult, IntFrac.one()) else IntFrac.mul(best, crew_mult)

	func remaining_cargo_space_big(per_good_spaces: Variant = null, default_space: Variant = [1, 1]) -> Array:
		var used: Array = _cargo_hold.used_cargo_space_big(per_good_spaces, default_space)
		if used.is_empty():
			return []
		return BigFrac.sub(BigFrac.from_int_frac(_total_cargo_capacity), used)

	func remaining_cargo_space(per_good_spaces: Variant = null, default_space: Variant = [1, 1]) -> PackedInt64Array:
		var rem: Array = remaining_cargo_space_big(per_good_spaces, default_space)
		if rem.is_empty():
			return PackedInt64Array()
		var num_i: int = BigInt.to_int(rem[0])
		var den_i: int = BigInt.to_int(rem[1])
		if Int128Math.last_error != "":
			return PackedInt64Array()
		return IntFrac.make(num_i, den_i)

	func ensure_can_load(good_id: String, qty_raw: int, per_good_spaces: Variant = null, default_space: Variant = [1, 1]) -> bool:
		if qty_raw <= 0:
			Int128Math._fail(ERR_VALUE)
			return false
		var unit_space: PackedInt64Array = CargoHold.resolve_good_cargo_space(good_id, per_good_spaces, default_space)
		if unit_space.is_empty():
			return false
		var needed: Array = BigFrac.mul(BigFrac.make_ints(qty_raw, _cargo_hold.qty_scale), BigFrac.from_int_frac(unit_space))
		var remaining: Array = remaining_cargo_space_big(per_good_spaces, default_space)
		if remaining.is_empty():
			return false
		if BigFrac.cmp(needed, remaining) > 0:
			Int128Math._fail(ERR_CARGO_CAPACITY)
			return false
		return true

	func replace_ships(new_ships: Array) -> bool:
		if new_ships.is_empty():
			Int128Math._fail(ERR_VALUE)
			return false
		var seen: Dictionary = {}
		for sh in new_ships:
			var sid: String = sh["ship_id"]
			if seen.has(sid):
				Int128Math._fail(ERR_VALUE)
				return false
			seen[sid] = true
		_ships = _sort_ships(new_ships)
		_refresh_ship_caches()
		return true

	func update_ships_hull(updated_hull_raw_by_ship_id: Dictionary) -> bool:
		if updated_hull_raw_by_ship_id.is_empty():
			return true
		var next_ships: Array = []
		for sh in _ships:
			var sid: String = sh["ship_id"]
			if updated_hull_raw_by_ship_id.has(sid):
				var res: Dictionary = _ship_with_hull_raw(sh, updated_hull_raw_by_ship_id[sid])
				if not res["ok"]:
					Int128Math._fail(res["error"])
					return false
				next_ships.append(res["ship"])
			else:
				next_ships.append(sh)
		_ships = next_ships
		var min_hull: PackedInt64Array = _ships[0]["hull_ratio"]
		for sh in _ships:
			if IntFrac.cmp(sh["hull_ratio"], min_hull) < 0:
				min_hull = sh["hull_ratio"]
		_min_hull_ratio = min_hull
		_effective_speed_cache = null
		return true

	func start_repair(complete_tick: int, updated_hull_raw_by_ship_id: Dictionary) -> bool:
		if _status != STATUS_DOCKED:
			Int128Math._fail(ERR_NOT_DOCKED)
			return false
		if complete_tick < 0:
			Int128Math._fail(ERR_VALUE)
			return false
		if not update_ships_hull(updated_hull_raw_by_ship_id):
			return false
		_repair_complete_tick = maxi(_repair_complete_tick, complete_tick)
		return true

	func set_dock_timing_state(p_arrived_tick: int, p_repair_complete_tick: int, p_min_depart_tick_floor: int) -> void:
		_arrived_tick = p_arrived_tick
		_repair_complete_tick = p_repair_complete_tick
		_min_depart_tick_floor = p_min_depart_tick_floor

	func export_save_state() -> Dictionary:
		var ship_rows: Array = []
		for sh_v in _ships:
			var sh: Dictionary = sh_v
			ship_rows.append({
				"ship_id": String(sh["ship_id"]),
				"ship_type_id": String(sh["ship_type_id"]),
				"crew_count": int(sh["crew_count"]),
				"hull_scale": int(sh["hull_scale"]),
				"current_hull_raw": int(sh["current_hull_raw"]),
			})
		return {
			"fleet_id": _fleet_id,
			"owner_account_idx": _owner_account_idx,
			"owner_account_ref": [String(_owner_account_ref[ACCT_TYPE_POS]), String(_owner_account_ref[ACCT_ENTITY_POS])],
			"ships": ship_rows,
			"status": _status,
			"current_port_id": _current_port_id,
			"arrived_tick": _arrived_tick,
			"home_port_id": _home_port_id,
			"voyage": (_voyage as Dictionary).duplicate(true) if _voyage != null else null,
			"cargo_hold": _cargo_hold.export_save_state(),
			"repair_complete_tick": _repair_complete_tick,
			"min_depart_tick_floor": _min_depart_tick_floor,
			"armory_pts": _armory_pts,
			"auto_recruit_mode": _auto_recruit_mode,
			"auto_armory_enabled": _auto_armory_enabled,
			"auto_armory_max_unit_price_raw": _auto_armory_max_unit_price_raw,
			"active_battle_id": _active_battle_id,
			"pirate_immunity_until_tick": _pirate_immunity_until_tick,
			"pirate_intercept_cooldown_until_tick": _pirate_intercept_cooldown_until_tick,
			"has_cargo_activity_at_port": _has_cargo_activity_at_port,
			"queued_destination_id": _queued_destination_id,
			"queued_waypoints": Array(_queued_waypoints),
		}

	func start_voyage(p_voyage: Dictionary) -> bool:
		if _status != STATUS_DOCKED:
			Int128Math._fail(ERR_NOT_DOCKED)
			return false
		var origin: String = p_voyage["route"]["origin"]
		if _current_port_id != origin:
			Int128Math._fail(ERR_NOT_DOCKED_AT_PORT)
			return false
		_status = STATUS_SAILING
		_current_port_id = null
		_repair_complete_tick = 0
		_min_depart_tick_floor = 0
		_has_cargo_activity_at_port = false
		clear_queued_departure()
		_voyage = p_voyage
		return true

	func set_voyage_bucket_id(bucket_id: int) -> void:
		if _voyage is Dictionary:
			(_voyage as Dictionary)["current_bucket_id"] = bucket_id

	func replace_voyage(new_voyage: Dictionary) -> bool:
		if _status != STATUS_SAILING or _voyage == null or in_combat:
			return false
		_voyage = new_voyage
		return true

	func advance_voyage_tick(current_tick: int, min_voyage_ticks: int) -> bool:
		if _status != STATUS_SAILING or _voyage == null:
			return false
		var res: Dictionary = SeaChart.voyage_advance(_voyage, min_voyage_ticks)
		if not res["ok"]:
			Int128Math._fail(res["error"])
			return false
		if res["arrived"]:
			var dest_port: String = _voyage["route"]["destination"]
			_status = STATUS_DOCKED
			_current_port_id = dest_port
			_arrived_tick = current_tick
			_has_cargo_activity_at_port = false
			_voyage = null
			return true
		_voyage = res["state"]
		return false

	# -------------------------------- M3A 駁船與修船橋接

	## 轉為 M3A HarborLighterage 所需的標準化船隊字典（含 [類型字串, entity_id] 帳戶）。
	func to_lighterage_dict() -> Dictionary:
		var out_ships: Array = []
		for sh in _ships:
			var st: Dictionary = sh["ship_type"]
			var cap: PackedInt64Array = st["cargo_capacity"]
			out_ships.append({
				"ship_id": sh["ship_id"],
				"ship_type_id": sh["ship_type_id"],
				"draft_class": st["draft_class"],
				"cargo_capacity": [cap[FRAC_NUM_POS], cap[FRAC_DEN_POS]],
			})
		return {
			"fleet_id": _fleet_id,
			"owner_account": [_owner_account_ref[ACCT_TYPE_POS], _owner_account_ref[ACCT_ENTITY_POS]],
			"ships": out_ships,
			"arrived_tick": _arrived_tick,
			"repair_complete_tick": _repair_complete_tick,
			"min_depart_tick_floor": _min_depart_tick_floor,
		}

	## 無損寫回 M3A HarborLighterage 回傳之 fleet_timing_update（null 為無變更）。
	func apply_lighterage_timing_update(timing_update: Variant) -> void:
		if timing_update == null:
			return
		var u: Dictionary = timing_update
		set_dock_timing_state(u["arrived_tick"], u["repair_complete_tick"], u["min_depart_tick_floor"])

	## 轉為 M3A HullRepair / HullRepairManager 所需的標準化船隊字典（含整數 owner_account_idx）。
	func to_repair_dict() -> Dictionary:
		var out_ships: Array = []
		for sh in _ships:
			out_ships.append({
				"ship_id": sh["ship_id"],
				"ship_type_id": sh["ship_type_id"],
				"max_hull_raw": sh["max_hull_raw"],
				"current_hull_raw": sh["current_hull_raw"],
				"ship_type": sh["ship_type"],
			})
		return {
			"fleet_id": _fleet_id,
			"owner_account": _owner_account_idx,
			"status": _status,
			"current_port_id": _current_port_id,
			"arrived_tick": _arrived_tick,
			"repair_complete_tick": _repair_complete_tick,
			"min_depart_tick_floor": _min_depart_tick_floor,
			"ships": out_ships,
		}

	## 無損寫回 M3A HullRepairManager（損耗或修船）回傳之 fleet_update（null 為無變更）。
	func apply_repair_update(fleet_update: Variant) -> bool:
		if fleet_update == null:
			return true
		var u: Dictionary = fleet_update
		var new_complete: int = u.get("repair_complete_tick", _repair_complete_tick)
		if new_complete < 0:
			Int128Math._fail(ERR_VALUE)
			return false
		if not update_ships_hull(u.get("ship_hull_raw", {})):
			return false
		_repair_complete_tick = maxi(_repair_complete_tick, new_complete)
		return true


# ================================================================ 停港交易與倉船互搬

static func _ensure_docked_at_port(fleet: FleetInstance, port_id: String) -> bool:
	if fleet.status != STATUS_DOCKED:
		Int128Math._fail(ERR_NOT_DOCKED)
		return false
	if fleet.current_port_id != port_id:
		Int128Math._fail(ERR_NOT_DOCKED_AT_PORT)
		return false
	return true


static func floor_to_whole_units_raw(qty_raw: int, p_qty_scale: int) -> int:
	if qty_raw <= 0 or p_qty_scale < 1:
		return 0
	return (qty_raw / p_qty_scale) * p_qty_scale


## 停港船隊向城市市場買貨上船（含貿易稅進業務總成本，不含稅貨款進 _ex_tax_costs_raw；強制整數件入艙）。
## 成功回傳 M3A TradeReceipt 字典（含 accounting_events）；失敗回傳空字典並設錯誤。
static func fleet_buy_from_market(
		fleet: FleetInstance,
		market: Market,
		round_index: int,
		current_tick: int,
		good_id: String,
		qty_raw: int,
		per_good_spaces: Variant = null,
		default_good_cargo_space: Variant = [1, 1]) -> Dictionary:
	Int128Math.clear_error()
	if not _ensure_docked_at_port(fleet, market.city_id):
		return {}
	if market.city_warehouse.qty_scale != fleet.cargo_hold.qty_scale:
		Int128Math._fail(ERR_VALUE)
		return {}
	var eff_qty_raw: int = floor_to_whole_units_raw(qty_raw, fleet.cargo_hold.qty_scale)
	if eff_qty_raw <= 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	if not fleet.ensure_can_load(good_id, eff_qty_raw, per_good_spaces, default_good_cargo_space):
		return {}
	var receipt: Dictionary = market.buy_from_city(
		round_index, fleet.owner_account_idx, good_id, eff_qty_raw, null, fleet.fleet_id)
	if receipt.is_empty():
		return {}
	var q: Dictionary = receipt["quote"]
	var total_cost_with_tax: int = q["trade_amount_raw"] + q["tax_amount_raw"]
	var slot: PackedInt64Array = fleet.cargo_hold.deposit_with_total_cost(
		good_id, eff_qty_raw, total_cost_with_tax, current_tick, null, q["trade_amount_raw"])
	if slot.is_empty():
		return {}
	if eff_qty_raw > 0:
		fleet.mark_cargo_activity_at_port()
	return receipt


## 停港船隊將船艙貨物賣給城市市場（部分賣出強制整數件；全槽清倉允許一次歸零清除舊餘料）。
static func fleet_sell_to_market(
		fleet: FleetInstance,
		market: Market,
		round_index: int,
		good_id: String,
		qty_raw: int) -> Dictionary:
	Int128Math.clear_error()
	if not _ensure_docked_at_port(fleet, market.city_id):
		return {}
	if market.city_warehouse.qty_scale != fleet.cargo_hold.qty_scale:
		Int128Math._fail(ERR_VALUE)
		return {}
	if qty_raw <= 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	var avail: int = fleet.cargo_hold.quantity_of(good_id)
	if qty_raw > avail:
		Int128Math._fail(ERR_INSUFFICIENT_STOCK)
		return {}
	var eff_qty_raw: int = qty_raw
	if qty_raw < avail:
		eff_qty_raw = floor_to_whole_units_raw(qty_raw, fleet.cargo_hold.qty_scale)
		if eff_qty_raw <= 0:
			Int128Math._fail(ERR_VALUE)
			return {}
	var receipt: Dictionary = market.sell_to_city(
		round_index, fleet.owner_account_idx, good_id, eff_qty_raw, null, true)
	if receipt.is_empty():
		return {}
	var wd: Array = fleet.cargo_hold.withdraw_with_ex_tax(good_id, eff_qty_raw)
	if wd.is_empty():
		return {}
	if eff_qty_raw > 0:
		fleet.mark_cargo_activity_at_port()
	var seller_total_cogs_raw: int = wd[0]
	var seller_ex_tax_cogs_raw: int = wd[1]
	var acct_res: Dictionary = market.record_fleet_sell_accounting(
		receipt, fleet.fleet_id, seller_ex_tax_cogs_raw, seller_total_cogs_raw)
	return {
		"round": receipt["round"],
		"counterparty": receipt["counterparty"],
		"quote": receipt["quote"],
		"city_accounting_cogs_raw": receipt["city_accounting_cogs_raw"],
		"seller_accounting_cogs_raw": seller_ex_tax_cogs_raw,
		"accounting_events": acct_res["accounting_events"],
	}


static func _validate_player_warehouse_transfer(fleet: FleetInstance, warehouse: Warehouse) -> bool:
	if not _ensure_docked_at_port(fleet, warehouse.city_id):
		return false
	var acct_type_str: String = String(fleet.owner_account_ref[ACCT_TYPE_POS])
	var expected_wh_type: int = -1
	if acct_type_str == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]:
		expected_wh_type = Warehouse.OwnerType.PLAYER
	elif acct_type_str == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]:
		expected_wh_type = Warehouse.OwnerType.TRADER
	if expected_wh_type < 0:
		Int128Math._fail(ERR_OWNERSHIP)
		return false
	if warehouse.owner_type != expected_wh_type:
		Int128Math._fail(ERR_OWNERSHIP)
		return false
	if warehouse.owner_id != fleet.owner_account_ref[ACCT_ENTITY_POS]:
		Int128Math._fail(ERR_OWNERSHIP)
		return false
	if warehouse.qty_scale != fleet.cargo_hold.qty_scale or warehouse.money_scale != fleet.cargo_hold.money_scale:
		Int128Math._fail(ERR_VALUE)
		return false
	return true


## 從玩家本地邏輯倉庫裝貨上自家停港船隊（免稅、照原均價移轉雙成本桶；強制整數件入艙）；失敗回傳 -1。
static func transfer_warehouse_to_fleet(
		fleet: FleetInstance,
		warehouse: Warehouse,
		current_tick: int,
		good_id: String,
		qty_raw: int,
		per_good_spaces: Variant = null,
		default_good_cargo_space: Variant = [1, 1]) -> int:
	Int128Math.clear_error()
	if not _validate_player_warehouse_transfer(fleet, warehouse):
		return -1
	if qty_raw <= 0:
		Int128Math._fail(ERR_VALUE)
		return -1
	if qty_raw > warehouse.quantity_of(good_id):
		Int128Math._fail(ERR_INSUFFICIENT_STOCK)
		return -1
	var eff_qty_raw: int = floor_to_whole_units_raw(qty_raw, warehouse.qty_scale)
	if eff_qty_raw <= 0:
		Int128Math._fail(ERR_VALUE)
		return -1
	if not fleet.ensure_can_load(good_id, eff_qty_raw, per_good_spaces, default_good_cargo_space):
		return -1
	var wd: Array = warehouse.withdraw_with_accounting(good_id, eff_qty_raw)
	if wd.is_empty():
		return -1
	var slot: PackedInt64Array = fleet.cargo_hold.deposit_with_total_cost(
		good_id, eff_qty_raw, wd[0], current_tick, null, wd[1])
	if slot.is_empty():
		return -1
	if eff_qty_raw > 0:
		fleet.mark_cargo_activity_at_port()
	return wd[0]


## 將停港船隊貨物卸入玩家本地邏輯倉庫（部分卸貨強制整數件；全槽卸空允許清除舊餘料）；失敗回傳 -1。
static func transfer_fleet_to_warehouse(
		fleet: FleetInstance,
		warehouse: Warehouse,
		good_id: String,
		qty_raw: int) -> int:
	Int128Math.clear_error()
	if not _validate_player_warehouse_transfer(fleet, warehouse):
		return -1
	if qty_raw <= 0:
		Int128Math._fail(ERR_VALUE)
		return -1
	var avail: int = fleet.cargo_hold.quantity_of(good_id)
	if qty_raw > avail:
		Int128Math._fail(ERR_INSUFFICIENT_STOCK)
		return -1
	var eff_qty_raw: int = qty_raw
	if qty_raw < avail:
		eff_qty_raw = floor_to_whole_units_raw(qty_raw, fleet.cargo_hold.qty_scale)
		if eff_qty_raw <= 0:
			Int128Math._fail(ERR_VALUE)
			return -1
	var wd: Array = fleet.cargo_hold.withdraw_with_ex_tax(good_id, eff_qty_raw)
	if wd.is_empty():
		return -1
	var slot: PackedInt64Array = warehouse.deposit_with_total_cost(
		good_id, eff_qty_raw, wd[0], wd[1])
	if slot.is_empty():
		return -1
	if eff_qty_raw > 0:
		fleet.mark_cargo_activity_at_port()
	return wd[0]


# ================================================================ FleetRegistry

class FleetRegistry extends RefCounted:
	var is_valid: bool = true
	var _qty_scale: int = 0
	var _money_scale: int = 0
	var _fleets: Dictionary = {}
	var _ship_ids: Dictionary = {}
	var _sorted_fleet_ids_cache: Variant = null
	var _sorted_fleets_cache: Variant = null

	func _init(p_qty_scale: int, p_money_scale: int) -> void:
		if p_qty_scale < 1 or p_money_scale < 1:
			is_valid = false
			Int128Math._fail(ERR_VALUE)
			return
		_qty_scale = p_qty_scale
		_money_scale = p_money_scale

	var qty_scale: int:
		get: return _qty_scale
	var money_scale: int:
		get: return _money_scale

	func _invalidate_fleet_list_caches() -> void:
		_sorted_fleet_ids_cache = null
		_sorted_fleets_cache = null

	func create_fleet(
			fleet_id: String,
			owner_account_idx: int,
			owner_account_ref: Array,
			port_id: String,
			ships: Array,
			sea_chart: SeaChart,
			arrived_tick: int = 0,
			home_port_id: Variant = null) -> Dictionary:
		Int128Math.clear_error()
		if _fleets.has(fleet_id):
			return {"ok": false, "error": ERR_VALUE}
		if not sea_chart.is_port(port_id):
			return {"ok": false, "error": ERR_VALUE}
		if home_port_id != null:
			if typeof(home_port_id) != TYPE_STRING or not sea_chart.is_port(home_port_id):
				return {"ok": false, "error": ERR_VALUE}
		for sh in ships:
			if _ship_ids.has(sh["ship_id"]):
				return {"ok": false, "error": ERR_VALUE}
		var fl: FleetInstance = FleetInstance.new(
			fleet_id, owner_account_idx, owner_account_ref, ships, port_id,
			_qty_scale, _money_scale, arrived_tick, home_port_id)
		if not fl.is_valid:
			var e: String = Int128Math.take_error()
			return {"ok": false, "error": e if e != "" else ERR_VALUE}
		_fleets[fleet_id] = fl
		_invalidate_fleet_list_caches()
		for sh in ships:
			_ship_ids[sh["ship_id"]] = true
		return {"ok": true, "fleet": fl}

	func get_fleet(fleet_id: String) -> FleetInstance:
		if not _fleets.has(fleet_id):
			Int128Math._fail(ERR_KEY)
			return null
		return _fleets[fleet_id]

	func has_fleet(fleet_id: String) -> bool:
		return _fleets.has(fleet_id)

	func remove_fleet(fleet_id: String) -> void:
		if _fleets.has(fleet_id):
			var fl: FleetInstance = _fleets[fleet_id]
			for sh in fl.ships:
				_ship_ids.erase(String(sh["ship_id"]))
			_fleets.erase(fleet_id)
			_invalidate_fleet_list_caches()

	func release_ship_ids(ship_ids: Array) -> void:
		for sid_v in ship_ids:
			_ship_ids.erase(String(sid_v))

	func reserve_ship_id(ship_id: String) -> void:
		if not ship_id.is_empty():
			_ship_ids[ship_id] = true

	func list_fleet_ids() -> PackedStringArray:
		if _sorted_fleet_ids_cache == null:
			var keys: Array = _fleets.keys()
			keys.sort()
			_sorted_fleet_ids_cache = PackedStringArray(keys)
		return _sorted_fleet_ids_cache

	func list_fleets() -> Array:
		if _sorted_fleets_cache == null:
			var out: Array = []
			for fid in list_fleet_ids():
				out.append(_fleets[fid])
			_sorted_fleets_cache = out
		return _sorted_fleets_cache

	func snapshot_ship_crews() -> Dictionary:
		var out: Dictionary = {}
		var rows: Array = []
		for fl in list_fleets():
			for sh in (fl as FleetInstance).ships:
				rows.append([sh["ship_id"], sh["crew_count"]])
		rows.sort_custom(func(a: Array, b: Array) -> bool: return String(a[0]) < String(b[0]))
		for row in rows:
			out[row[0]] = row[1]
		return out

	func docked_fleets_at_port(port_id: String) -> Array:
		var docked: Array = []
		for fid in _fleets:
			var fl: FleetInstance = _fleets[fid]
			if fl.status == STATUS_DOCKED and fl.current_port_id == port_id:
				docked.append(fl)
		docked.sort_custom(func(a: FleetInstance, b: FleetInstance) -> bool:
			if a.arrived_tick != b.arrived_tick:
				return a.arrived_tick < b.arrived_tick
			return a.fleet_id < b.fleet_id)
		return docked

	## 同港合併兩支同業主停泊船隊（繼承 max 冷卻防作弊；回傳 retire_fleets_for_reorg 無狀態會計事件）。
	func merge_fleets(
			target_fleet_id: String,
			source_fleet_id: String,
			current_tick: int = NO_TICK,
			port_min_stay_ticks: int = 0) -> Dictionary:
		Int128Math.clear_error()
		if target_fleet_id == source_fleet_id:
			return {"ok": false, "error": ERR_VALUE}
		if not _fleets.has(target_fleet_id) or not _fleets.has(source_fleet_id):
			return {"ok": false, "error": ERR_KEY}
		var target: FleetInstance = _fleets[target_fleet_id]
		var source: FleetInstance = _fleets[source_fleet_id]
		if target.status != STATUS_DOCKED or source.status != STATUS_DOCKED:
			return {"ok": false, "error": ERR_NOT_DOCKED}
		if target.owner_account_ref != source.owner_account_ref:
			return {"ok": false, "error": ERR_OWNERSHIP}
		if target.current_port_id != source.current_port_id:
			return {"ok": false, "error": ERR_NOT_DOCKED_AT_PORT}
		if current_tick != NO_TICK:
			if target.is_repairing(current_tick) or source.is_repairing(current_tick):
				return {"ok": false, "error": ERR_REPAIR_IN_PROGRESS}

		var merged_arrived: int = maxi(target.arrived_tick, source.arrived_tick)
		var merged_repair: int = maxi(target.repair_complete_tick, source.repair_complete_tick)
		var merged_floor: int = maxi(
			target.earliest_departure_tick(port_min_stay_ticks),
			source.earliest_departure_tick(port_min_stay_ticks))
		var combined_ships: Array = target.ships.duplicate()
		combined_ships.append_array(source.ships)
		if not target.replace_ships(combined_ships):
			return {"ok": false, "error": Int128Math.take_error()}
		target.set_dock_timing_state(merged_arrived, merged_repair, merged_floor)
		target.clear_queued_departure()
		source.clear_queued_departure()

		for gid in source.cargo_hold.list_active_goods():
			var qty: int = source.cargo_hold.quantity_of(gid)
			var lot_age: Variant = source.cargo_hold.lot_age_of(gid)
			var wd: Array = source.cargo_hold.withdraw_with_ex_tax(gid, qty)
			if wd.is_empty():
				return {"ok": false, "error": Int128Math.take_error()}
			target.cargo_hold.deposit_with_total_cost(gid, qty, wd[0], 0, lot_age, wd[1])

		_fleets.erase(source_fleet_id)
		_invalidate_fleet_list_caches()
		return {
			"ok": true,
			"fleet": target,
			"accounting_events": [{
				"kind": EVENT_RETIRE_FLEETS,
				"owner_account": [target.owner_account_ref[ACCT_TYPE_POS], target.owner_account_ref[ACCT_ENTITY_POS]],
				"fleet_ids": [target_fleet_id, source_fleet_id],
			}],
		}

	## 原地加掛新船（同步維護 _ship_ids；絕不觸發 retire_fleets_for_reorg，accounting_events 必為空）。
	func add_ship_to_fleet(fleet_id: String, ship: Dictionary) -> Dictionary:
		Int128Math.clear_error()
		if not _fleets.has(fleet_id):
			return {"ok": false, "error": ERR_KEY}
		var fl: FleetInstance = _fleets[fleet_id]
		if fl.status != STATUS_DOCKED or fl.current_port_id == null:
			return {"ok": false, "error": ERR_NOT_DOCKED}
		var new_sid: String = ship["ship_id"]
		if _ship_ids.has(new_sid):
			return {"ok": false, "error": ERR_VALUE}
		for fid in _fleets:
			for sh in (_fleets[fid] as FleetInstance).ships:
				if sh["ship_id"] == new_sid:
					return {"ok": false, "error": ERR_VALUE}
		var next_ships: Array = fl.ships.duplicate()
		next_ships.append(ship)
		if not fl.replace_ships(next_ships):
			return {"ok": false, "error": Int128Math.take_error()}
		_ship_ids[new_sid] = true
		return {"ok": true, "fleet": fl, "accounting_events": []}

	## 同港拆分為兩支（先原子檢核所有限制與雙方倉容，繼承原隊停泊與修船冷卻，回傳歸檔事件）。
	func split_fleet(
			source_fleet_id: String,
			new_fleet_id: String,
			moved_ship_ids: Array,
			cargo_transfers: Dictionary = {},
			per_good_spaces: Variant = null,
			default_good_cargo_space: Variant = [1, 1],
			current_tick: int = NO_TICK) -> Dictionary:
		Int128Math.clear_error()
		if new_fleet_id.is_empty() or _fleets.has(new_fleet_id):
			return {"ok": false, "error": ERR_VALUE}
		if not _fleets.has(source_fleet_id):
			return {"ok": false, "error": ERR_KEY}
		var source: FleetInstance = _fleets[source_fleet_id]
		if source.status != STATUS_DOCKED or source.current_port_id == null:
			return {"ok": false, "error": ERR_NOT_DOCKED}
		if current_tick != NO_TICK and source.is_repairing(current_tick):
			return {"ok": false, "error": ERR_REPAIR_IN_PROGRESS}
		if moved_ship_ids.is_empty():
			return {"ok": false, "error": ERR_VALUE}

		var moved_set: Dictionary = {}
		for sid in moved_ship_ids:
			if moved_set.has(sid):
				return {"ok": false, "error": ERR_VALUE}
			moved_set[sid] = true

		var source_ship_ids: Dictionary = {}
		for sh in source.ships:
			source_ship_ids[sh["ship_id"]] = true
		for sid in moved_ship_ids:
			if not source_ship_ids.has(sid):
				return {"ok": false, "error": ERR_KEY}
		if moved_set.size() >= source.ships.size():
			return {"ok": false, "error": ERR_VALUE}

		var moved_ships: Array = []
		var kept_ships: Array = []
		for sh in source.ships:
			if moved_set.has(sh["ship_id"]):
				moved_ships.append(sh)
			else:
				kept_ships.append(sh)

		var transfer_keys: Array = cargo_transfers.keys()
		transfer_keys.sort()
		var transfers_clean: Array = []
		var transfer_map: Dictionary = {}
		for gid in transfer_keys:
			var qty: int = cargo_transfers[gid]
			if qty < 0:
				return {"ok": false, "error": ERR_VALUE}
			if qty == 0:
				continue
			var avail: int = source.cargo_hold.quantity_of(gid)
			if qty > avail:
				return {"ok": false, "error": ERR_INSUFFICIENT_STOCK}
			transfers_clean.append([gid, qty])
			transfer_map[gid] = qty

		var kept_cap: Array = BigFrac.zero()
		for sh in kept_ships:
			kept_cap = BigFrac.add(kept_cap, BigFrac.from_int_frac(sh["ship_type"]["cargo_capacity"]))
		var moved_cap: Array = BigFrac.zero()
		for sh in moved_ships:
			moved_cap = BigFrac.add(moved_cap, BigFrac.from_int_frac(sh["ship_type"]["cargo_capacity"]))

		var kept_used: Array = BigFrac.zero()
		var moved_used: Array = BigFrac.zero()
		for gid in source.cargo_hold.list_active_goods():
			var sp: PackedInt64Array = CargoHold.resolve_good_cargo_space(gid, per_good_spaces, default_good_cargo_space)
			if sp.is_empty():
				return {"ok": false, "error": Int128Math.take_error()}
			var sp_bf: Array = BigFrac.from_int_frac(sp)
			var orig_qty: int = source.cargo_hold.quantity_of(gid)
			var move_qty: int = transfer_map.get(gid, 0)
			var keep_qty: int = orig_qty - move_qty
			kept_used = BigFrac.add(kept_used, BigFrac.mul(BigFrac.make_ints(keep_qty, _qty_scale), sp_bf))
			moved_used = BigFrac.add(moved_used, BigFrac.mul(BigFrac.make_ints(move_qty, _qty_scale), sp_bf))

		if BigFrac.cmp(kept_used, kept_cap) > 0:
			return {"ok": false, "error": ERR_CARGO_CAPACITY}
		if BigFrac.cmp(moved_used, moved_cap) > 0:
			return {"ok": false, "error": ERR_CARGO_CAPACITY}

		var new_fleet: FleetInstance = FleetInstance.new(
			new_fleet_id,
			source.owner_account_idx,
			source.owner_account_ref,
			moved_ships,
			source.current_port_id,
			_qty_scale,
			_money_scale,
			source.arrived_tick,
			source.home_port_id,
			source.repair_complete_tick,
			source.min_depart_tick_floor)
		if not new_fleet.is_valid:
			return {"ok": false, "error": Int128Math.take_error()}
		source.replace_ships(kept_ships)
		source.clear_queued_departure()
		for pair in transfers_clean:
			var gid: String = pair[0]
			var move_qty: int = pair[1]
			var orig_age: Variant = source.cargo_hold.lot_age_of(gid)
			var wd: Array = source.cargo_hold.withdraw_with_ex_tax(gid, move_qty)
			new_fleet.cargo_hold.deposit_with_total_cost(gid, move_qty, wd[0], 0, orig_age, wd[1])

		_fleets[new_fleet_id] = new_fleet
		_invalidate_fleet_list_caches()
		return {
			"ok": true,
			"source_fleet": source,
			"new_fleet": new_fleet,
			"accounting_events": [{
				"kind": EVENT_RETIRE_FLEETS,
				"owner_account": [source.owner_account_ref[ACCT_TYPE_POS], source.owner_account_ref[ACCT_ENTITY_POS]],
				"fleet_ids": [source_fleet_id],
			}],
		}

	## 同港將單艘船隻直接調撥至另一支同業主停泊船隊（自動處理溢出貨物轉移或最後一艘自動併隊退役）。
	func transfer_ship_between_fleets(
			source_fleet_id: String,
			target_fleet_id: String,
			ship_id: String,
			cargo_transfers: Dictionary = {},
			per_good_spaces: Variant = null,
			default_good_cargo_space: Variant = [1, 1],
			current_tick: int = NO_TICK,
			port_min_stay_ticks: int = 0) -> Dictionary:
		Int128Math.clear_error()
		if source_fleet_id == target_fleet_id or ship_id.is_empty():
			return {"ok": false, "error": ERR_VALUE, "message": "調撥來源與目標船隊不可相同，且船隻代號不可為空"}
		if not _fleets.has(source_fleet_id) or not _fleets.has(target_fleet_id):
			return {"ok": false, "error": ERR_KEY, "message": "找不到來源或目標船隊"}
		var source: FleetInstance = _fleets[source_fleet_id]
		var target: FleetInstance = _fleets[target_fleet_id]
		if source.status != STATUS_DOCKED or target.status != STATUS_DOCKED:
			return {"ok": false, "error": ERR_NOT_DOCKED, "message": "僅停泊中之船隊可進行編組調撥"}
		if source.owner_account_ref != target.owner_account_ref:
			return {"ok": false, "error": ERR_OWNERSHIP, "message": "來源與目標船隊業主不同，禁止調撥"}
		if source.current_port_id == null or target.current_port_id == null or source.current_port_id != target.current_port_id:
			return {"ok": false, "error": ERR_NOT_DOCKED_AT_PORT, "message": "兩支船隊須停泊於同一港口方可互調船隻"}
		if current_tick != NO_TICK:
			if source.is_repairing(current_tick) or target.is_repairing(current_tick):
				return {"ok": false, "error": ERR_REPAIR_IN_PROGRESS, "message": "進塢大修中之船隊不可調撥船隻"}

		var moved_ship: Variant = null
		var kept_ships: Array = []
		for sh in source.ships:
			if String(sh["ship_id"]) == ship_id and moved_ship == null:
				moved_ship = sh
			else:
				kept_ships.append(sh)
		if moved_ship == null:
			return {"ok": false, "error": ERR_KEY, "message": "來源船隊內找不到指定船隻"}

		var transfer_keys: Array = cargo_transfers.keys()
		transfer_keys.sort()
		var move_map: Dictionary = {}
		for gid_v in transfer_keys:
			var gid_s: String = String(gid_v)
			var q: int = int(cargo_transfers[gid_v])
			if q < 0:
				return {"ok": false, "error": ERR_VALUE, "message": "調撥貨量不可為負數"}
			if q > source.cargo_hold.quantity_of(gid_s):
				return {"ok": false, "error": ERR_INSUFFICIENT_STOCK, "message": "來源船隊貨量不足"}
			if q > 0:
				move_map[gid_s] = q

		# 若來源船隊僅剩最後一艘，直接走併隊退役流程（貨艙、冷卻與會計退役一次完成）。
		if kept_ships.is_empty():
			var cargo_snap: Dictionary = {}
			for gid_s in source.cargo_hold.list_active_goods():
				var q_s: int = source.cargo_hold.quantity_of(gid_s)
				if q_s > 0:
					cargo_snap[gid_s] = q_s
			var merge_res: Dictionary = merge_fleets(target_fleet_id, source_fleet_id, current_tick, port_min_stay_ticks)
			if not bool(merge_res.get("ok", false)):
				return merge_res
			return {
				"ok": true,
				"source_retired": true,
				"source_fleet_id": source_fleet_id,
				"target_fleet_id": target_fleet_id,
				"target_fleet": merge_res["fleet"],
				"moved_ship_id": ship_id,
				"moved_cargo_raw": cargo_snap,
				"accounting_events": merge_res["accounting_events"],
			}

		var moved_dict: Dictionary = moved_ship
		var target_next_ships: Array = target.ships.duplicate()
		target_next_ships.append(moved_dict)

		var kept_cap: Array = BigFrac.zero()
		for sh in kept_ships:
			kept_cap = BigFrac.add(kept_cap, BigFrac.from_int_frac(sh["ship_type"]["cargo_capacity"]))
		var target_new_cap: Array = BigFrac.add(
			BigFrac.from_int_frac(target.total_cargo_capacity),
			BigFrac.from_int_frac(moved_dict["ship_type"]["cargo_capacity"])
		)

		var target_used: Array = target.cargo_hold.used_cargo_space_big(per_good_spaces, default_good_cargo_space)
		if target_used.is_empty():
			return {"ok": false, "error": Int128Math.take_error(), "message": "計算目標船隊艙容失敗"}
		var kept_used: Array = BigFrac.zero()
		var rem_in_source: Dictionary = {}
		var space_bf_by_good: Dictionary = {}
		var active_src_goods: PackedStringArray = source.cargo_hold.list_active_goods()
		for gid_s in active_src_goods:
			var sp: PackedInt64Array = CargoHold.resolve_good_cargo_space(gid_s, per_good_spaces, default_good_cargo_space)
			if sp.is_empty():
				return {"ok": false, "error": Int128Math.take_error(), "message": "解析貨物單位艙積失敗"}
			var sp_bf: Array = BigFrac.from_int_frac(sp)
			space_bf_by_good[gid_s] = sp_bf
			var orig_qty: int = source.cargo_hold.quantity_of(gid_s)
			var mv_q: int = int(move_map.get(gid_s, 0))
			var kp_q: int = orig_qty - mv_q
			rem_in_source[gid_s] = kp_q
			if kp_q > 0:
				kept_used = BigFrac.add(kept_used, BigFrac.mul(BigFrac.make_ints(kp_q, _qty_scale), sp_bf))
			if mv_q > 0:
				target_used = BigFrac.add(target_used, BigFrac.mul(BigFrac.make_ints(mv_q, _qty_scale), sp_bf))

		if BigFrac.cmp(target_used, target_new_cap) > 0:
			return {"ok": false, "error": ERR_CARGO_CAPACITY, "message": "目標船隊剩餘艙容不足以承接指定轉移貨物"}

		if BigFrac.cmp(kept_used, kept_cap) > 0:
			var excess_bf: Array = BigFrac.sub(kept_used, kept_cap)
			var target_free_bf: Array = BigFrac.sub(target_new_cap, target_used)
			if BigFrac.cmp(excess_bf, target_free_bf) > 0:
				return {"ok": false, "error": ERR_CARGO_CAPACITY, "message": "移出此艦後原船隊超載，且目標船隊剩餘艙容不足以承接溢出貨物"}
			var qty_scale_bf: Array = BigFrac.from_int(_qty_scale)
			for gid_s in active_src_goods:
				if BigFrac.cmp(kept_used, kept_cap) <= 0:
					break
				var avail_q: int = int(rem_in_source.get(gid_s, 0))
				if avail_q <= 0:
					continue
				var sp_bf: Array = space_bf_by_good[gid_s]
				if BigFrac.is_zero(sp_bf):
					continue
				var still_excess: Array = BigFrac.sub(kept_used, kept_cap)
				var still_free: Array = BigFrac.sub(target_new_cap, target_used)
				var need_raw: int = BigFrac.ceil_int(BigFrac.mul(BigFrac.div(still_excess, sp_bf), qty_scale_bf))
				var fit_raw: int = BigFrac.floor_int(BigFrac.mul(BigFrac.div(still_free, sp_bf), qty_scale_bf))
				var extra_mv: int = mini(avail_q, mini(need_raw, fit_raw))
				if extra_mv <= 0:
					continue
				move_map[gid_s] = int(move_map.get(gid_s, 0)) + extra_mv
				rem_in_source[gid_s] = avail_q - extra_mv
				var d_sp: Array = BigFrac.mul(BigFrac.make_ints(extra_mv, _qty_scale), sp_bf)
				kept_used = BigFrac.sub(kept_used, d_sp)
				target_used = BigFrac.add(target_used, d_sp)

			if BigFrac.cmp(kept_used, kept_cap) > 0 or BigFrac.cmp(target_used, target_new_cap) > 0:
				return {"ok": false, "error": ERR_CARGO_CAPACITY, "message": "貨物整數件數無法於兩隊間無超載配平，請先卸貨後再移艦"}

		var merged_arrived: int = maxi(target.arrived_tick, source.arrived_tick)
		var merged_repair: int = maxi(target.repair_complete_tick, source.repair_complete_tick)
		var merged_floor: int = maxi(
			target.earliest_departure_tick(port_min_stay_ticks),
			source.earliest_departure_tick(port_min_stay_ticks)
		)
		if not source.replace_ships(kept_ships):
			return {"ok": false, "error": Int128Math.take_error(), "message": "更新來源船隊編制失敗"}
		if not target.replace_ships(target_next_ships):
			return {"ok": false, "error": Int128Math.take_error(), "message": "更新目標船隊編制失敗"}
		target.set_dock_timing_state(merged_arrived, merged_repair, merged_floor)

		var final_move_keys: Array = move_map.keys()
		final_move_keys.sort()
		var moved_cargo_out: Dictionary = {}
		for gid_v in final_move_keys:
			var gid_s: String = String(gid_v)
			var mv_q: int = int(move_map[gid_v])
			if mv_q <= 0:
				continue
			var orig_age: Variant = source.cargo_hold.lot_age_of(gid_s)
			var wd: Array = source.cargo_hold.withdraw_with_ex_tax(gid_s, mv_q)
			if wd.is_empty():
				return {"ok": false, "error": Int128Math.take_error(), "message": "移撥貨物成本拆算失敗"}
			target.cargo_hold.deposit_with_total_cost(gid_s, mv_q, wd[0], 0, orig_age, wd[1])
			moved_cargo_out[gid_s] = mv_q

		return {
			"ok": true,
			"source_retired": false,
			"source_fleet_id": source_fleet_id,
			"target_fleet_id": target_fleet_id,
			"source_fleet": source,
			"target_fleet": target,
			"moved_ship_id": ship_id,
			"moved_cargo_raw": moved_cargo_out,
			"accounting_events": [{
				"kind": EVENT_RETIRE_FLEETS,
				"owner_account": [target.owner_account_ref[ACCT_TYPE_POS], target.owner_account_ref[ACCT_ENTITY_POS]],
				"fleet_ids": [target_fleet_id, source_fleet_id],
			}],
		}

	## 檢驗停泊／交戰／缺員／修船／紅線危船／最短航路後出航；回傳 {ok:true, voyage} 或 {ok:false, error}。
	func depart_fleet(
			fleet_id: String,
			destination_port_id: String,
			sea_chart: SeaChart,
			current_tick: int,
			port_min_stay_ticks: int,
			min_voyage_ticks: int,
			hull_config: Variant = null,
			route_override: Variant = null,
			undercrew_floor_ratio: Variant = null,
			zero_stay_if_no_cargo: bool = false) -> Dictionary:
		Int128Math.clear_error()
		if port_min_stay_ticks < 0:
			return {"ok": false, "error": ERR_VALUE}
		if not _fleets.has(fleet_id):
			return {"ok": false, "error": ERR_KEY}
		var fl: FleetInstance = _fleets[fleet_id]
		if fl.in_combat:
			return {"ok": false, "error": ERR_IN_COMBAT}
		if fl.status != STATUS_DOCKED or fl.current_port_id == null:
			return {"ok": false, "error": ERR_NOT_DOCKED}
		if not fl.has_min_crew_to_depart:
			return {"ok": false, "error": ERR_INSUFFICIENT_CREW}
		if fl.is_repairing(current_tick):
			return {"ok": false, "error": ERR_REPAIR_IN_PROGRESS}
		var earliest: int = fl.earliest_departure_tick(port_min_stay_ticks, zero_stay_if_no_cargo)
		if current_tick < earliest:
			return {"ok": false, "error": ERR_PORT_STAY}
		if hull_config != null and hull_config["enabled"]:
			if IntFrac.cmp(fl.min_hull_ratio, hull_config["red_zone_mandatory_ratio"]) <= 0:
				return {"ok": false, "error": ERR_HULL_TOO_DAMAGED}

		var chosen_route: Dictionary
		if route_override is Dictionary and not (route_override as Dictionary).is_empty():
			chosen_route = route_override as Dictionary
		else:
			var route_res: Dictionary = sea_chart.shortest_route(fl.current_port_id, destination_port_id)
			if not route_res["ok"]:
				return {"ok": false, "error": route_res["error"]}
			chosen_route = route_res["route"]
		var depart_speed: PackedInt64Array = fl.effective_speed_cells_per_tick(hull_config, undercrew_floor_ratio)
		var voy_res: Dictionary = SeaChart.voyage_start(chosen_route, current_tick, depart_speed, min_voyage_ticks)
		if not voy_res["ok"]:
			return {"ok": false, "error": voy_res["error"]}
		if not fl.start_voyage(voy_res["state"]):
			return {"ok": false, "error": Int128Math.take_error()}
		return {"ok": true, "voyage": voy_res["state"]}

	func export_save_state() -> Dictionary:
		var fleet_list: Array = []
		for fl_v in list_fleets():
			fleet_list.append((fl_v as FleetInstance).export_save_state())
		return {
			"qty_scale": _qty_scale,
			"money_scale": _money_scale,
			"fleets": fleet_list,
		}

	func restore_save_state(st: Dictionary, ship_type_specs: Dictionary, make_ship_fn: Callable) -> Dictionary:
		if int(st.get("qty_scale", -1)) != _qty_scale or int(st.get("money_scale", -1)) != _money_scale:
			return {"ok": false, "error": "FleetRegistry scale 不符"}
		_fleets.clear()
		_ship_ids.clear()
		_invalidate_fleet_list_caches()
		Int128Math.clear_error()
		for fl_v in st.get("fleets", []):
			var fl_st: Dictionary = fl_v
			var ships_rebuilt: Array = []
			for sh_v in fl_st.get("ships", []):
				var sh_d: Dictionary = sh_v
				var st_id: String = String(sh_d["ship_type_id"])
				if not ship_type_specs.has(st_id):
					return {"ok": false, "error": "未知船型 %s" % st_id}
				var sh_res: Dictionary = make_ship_fn.call(
					String(sh_d["ship_id"]),
					ship_type_specs[st_id],
					int(sh_d["crew_count"]),
					int(sh_d["hull_scale"]),
					int(sh_d["current_hull_raw"])
				)
				if not sh_res.get("ok", false):
					return sh_res
				var ship_obj: Dictionary = sh_res["ship"]
				ships_rebuilt.append(ship_obj)
				_ship_ids[String(ship_obj["ship_id"])] = true
			var init_port: String = String(fl_st["current_port_id"]) if fl_st.get("current_port_id", null) != null else (String(fl_st["home_port_id"]) if fl_st.get("home_port_id", null) != null else "__at_sea__")
			var fl := FleetInstance.new(
				String(fl_st["fleet_id"]),
				int(fl_st["owner_account_idx"]),
				fl_st["owner_account_ref"] as Array,
				ships_rebuilt,
				init_port,
				_qty_scale,
				_money_scale,
				int(fl_st["arrived_tick"]),
				fl_st.get("home_port_id", null),
				int(fl_st["repair_complete_tick"]),
				int(fl_st["min_depart_tick_floor"])
			)
			if not fl.is_valid:
				return {"ok": false, "error": "FleetInstance 還原無效"}
			fl._status = String(fl_st["status"])
			fl._current_port_id = fl_st.get("current_port_id", null)
			fl._arrived_tick = int(fl_st["arrived_tick"])
			fl._home_port_id = fl_st.get("home_port_id", null)
			var voy_v: Variant = fl_st.get("voyage", null)
			if voy_v is Dictionary:
				var voy_copy: Dictionary = (voy_v as Dictionary).duplicate(true)
				if not voy_copy.has("accumulated_sailed_cells_raw"):
					voy_copy["accumulated_sailed_cells_raw"] = 0
				if not voy_copy.has("accumulated_weighted_wear_raw"):
					voy_copy["accumulated_weighted_wear_raw"] = 0
				if not voy_copy.has("reroute_seg0_skip_cells"):
					voy_copy["reroute_seg0_skip_cells"] = IntFrac.zero()
				fl._voyage = voy_copy
			else:
				fl._voyage = null
			fl._repair_complete_tick = int(fl_st["repair_complete_tick"])
			fl._min_depart_tick_floor = int(fl_st["min_depart_tick_floor"])
			fl._armory_pts = maxi(0, int(fl_st.get("armory_pts", 0)))
			fl._auto_recruit_mode = String(fl_st.get("auto_recruit_mode", AUTO_RECRUIT_MIN))
			fl._auto_armory_enabled = bool(fl_st.get("auto_armory_enabled", false))
			fl._auto_armory_max_unit_price_raw = maxi(0, int(fl_st.get("auto_armory_max_unit_price_raw", 0)))
			var ab_v: Variant = fl_st.get("active_battle_id", "")
			fl._active_battle_id = String(ab_v) if ab_v != null else ""
			fl._pirate_immunity_until_tick = int(fl_st.get("pirate_immunity_until_tick", 0))
			fl._pirate_intercept_cooldown_until_tick = int(fl_st.get("pirate_intercept_cooldown_until_tick", 0))
			fl._has_cargo_activity_at_port = bool(fl_st.get("has_cargo_activity_at_port", false))
			var qd_v: Variant = fl_st.get("queued_destination_id", "")
			fl._queued_destination_id = String(qd_v) if qd_v != null else ""
			var qwp_clean: Array[String] = []
			var qwp_v: Variant = fl_st.get("queued_waypoints", [])
			if qwp_v is Array:
				for wp_item in (qwp_v as Array):
					var wp_s: String = String(wp_item)
					if not wp_s.is_empty():
						qwp_clean.append(wp_s)
			fl._queued_waypoints = qwp_clean
			var ch_res: Dictionary = fl._cargo_hold.restore_save_state(fl_st["cargo_hold"] as Dictionary)
			if not bool(ch_res.get("ok", false)):
				return ch_res
			fl._refresh_ship_caches()
			_fleets[fl.fleet_id] = fl
		_invalidate_fleet_list_caches()
		return {"ok": true}


# ================================================================ 全世界貨物守恆

## 彙總全海圖所有倉庫與船隊（在港及在途）之貨物總量。
static func snapshot_global_goods(warehouses: Array, fleets: Array, qty_scale: int) -> Dictionary:
	if qty_scale < 1:
		return {"ok": false, "error": ERR_VALUE}
	var totals: Dictionary = {}
	for wh in warehouses:
		var w: Warehouse = wh
		if w.qty_scale != qty_scale:
			return {"ok": false, "error": ERR_VALUE}
		for gid in w.list_goods():
			var raw: int = w.quantity_of(gid)
			if raw > 0:
				totals[gid] = totals.get(gid, 0) + raw
	for fl in fleets:
		var f: FleetInstance = fl
		if f.cargo_hold.qty_scale != qty_scale:
			return {"ok": false, "error": ERR_VALUE}
		for gid in f.cargo_hold.list_active_goods():
			var raw: int = f.cargo_hold.quantity_of(gid)
			if raw > 0:
				totals[gid] = totals.get(gid, 0) + raw
	var sorted_keys: Array = totals.keys()
	sorted_keys.sort()
	var out: Dictionary = {}
	for gid in sorted_keys:
		out[gid] = totals[gid]
	return {"ok": true, "totals": out}


## 檢查全世界貨物守恆：總庫存變化 == 產出 - 居民實耗 - 工坊實耗 - 施工消耗 - 造船消耗 - 官府採辦消耗 - 軍械核銷 - 戰損沉貨。
static func verify_global_goods_conservation(
		before_totals: Dictionary,
		after_totals: Dictionary,
		qty_scale: int,
		produced: Dictionary = {},
		resident_consumed: Dictionary = {},
		workshop_consumed: Dictionary = {},
		construction_consumed: Dictionary = {},
		shipbuilding_consumed: Dictionary = {},
		official_procurement_consumed: Dictionary = {},
		armory_equipped_consumed: Dictionary = {},
		combat_lost_or_sunk_goods: Dictionary = {}) -> Dictionary:
	if qty_scale < 1:
		return {"ok": false, "error": ERR_VALUE}
	var goods_set: Dictionary = {}
	for d in [
		before_totals, after_totals, produced, resident_consumed, workshop_consumed,
		construction_consumed, shipbuilding_consumed, official_procurement_consumed,
		armory_equipped_consumed, combat_lost_or_sunk_goods
	]:
		for gid in d:
			goods_set[gid] = true
	var all_goods: Array = goods_set.keys()
	all_goods.sort()

	var records: Array = []
	for gid in all_goods:
		var b_raw: int = before_totals.get(gid, 0)
		var a_raw: int = after_totals.get(gid, 0)
		var p_raw: int = produced.get(gid, 0)
		var r_raw: int = resident_consumed.get(gid, 0)
		var w_raw: int = workshop_consumed.get(gid, 0)
		var c_raw: int = construction_consumed.get(gid, 0)
		var s_raw: int = shipbuilding_consumed.get(gid, 0)
		var op_raw: int = official_procurement_consumed.get(gid, 0)
		var arm_raw: int = armory_equipped_consumed.get(gid, 0)
		var cbt_raw: int = combat_lost_or_sunk_goods.get(gid, 0)
		var expected_raw: int = b_raw + p_raw - r_raw - w_raw - c_raw - s_raw - op_raw - arm_raw - cbt_raw
		var imbalance_raw: int = a_raw - expected_raw
		if imbalance_raw != 0:
			return {
				"ok": false,
				"error": ERR_GLOBAL_GOODS_CONSERVATION,
				"good_id": gid,
				"expected_raw": expected_raw,
				"actual_raw": a_raw,
				"imbalance_raw": imbalance_raw,
			}
		var rec: Dictionary = {
			"good_id": gid,
			"before_total_raw": b_raw,
			"produced_raw": p_raw,
			"resident_consumed_raw": r_raw,
			"workshop_consumed_raw": w_raw,
			"construction_consumed_raw": c_raw,
			"shipbuilding_consumed_raw": s_raw,
			"expected_after_raw": expected_raw,
			"actual_after_raw": a_raw,
			"imbalance_raw": 0,
		}
		if op_raw != 0:
			rec["official_procurement_consumed_raw"] = op_raw
		if arm_raw != 0:
			rec["armory_equipped_consumed_raw"] = arm_raw
		if cbt_raw != 0:
			rec["combat_lost_or_sunk_raw"] = cbt_raw
		records.append(rec)
	return {"ok": true, "records": records}
