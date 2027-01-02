extends RefCounted
## 單一城市完整每日迴圈整合器（1:1 移植 Python src/silver_sim/simulation.py）。
##
## 規格依據：docs/design/economy_v15.md §2, §3.2, §4, §5, §6, §8.1, §8.2, §9；
## 涵蓋四帳分離（CITY / CITY_LORD / CITY_TREASURY / 可選 PLAYER|TRADER 之 governor_account）、
## 地段優先住滿制、方案 A 定額地租、兩階段施工與步驟 8→10 異動標記護欄。
##
## 嚴格護欄：
##  - 100% 零 float：所有分數／金額／計時均為整數或 BigFrac／IntFrac（耗時僅存微秒整數）。
##  - 無循環 preload：僅單向依賴數值核心、Ledger、Pricing、Warehouse、Market、
##    Settlement、Population、BuyOrders、Construction 與 Accounting。
##  - 失敗時設定 Int128Math.last_error 並回傳 {ok: false, error: ...} 或空集合。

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
const Settlement = preload("res://core/economy/settlement.gd")
const Population = preload("res://core/economy/population.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const Construction = preload("res://core/economy/construction.gd")
const Accounting = preload("res://core/economy/accounting.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"
const ERR_RUNTIME: String = "RuntimeError"

## 規格已定結構／計數基準（來源：simulation.py / economy_v15.md 規格已定）。
const DEFAULT_TIER: int = 1
const DEFAULT_COMPLETED_DAY: int = 0
const START_ROUND_INDEX: int = 0
const DAY_STEP_INCREMENT: int = 1
const MIN_SCALE_VALUE: int = 1
const MIN_MAX_WORKERS: int = 1
const MIN_BEDS_OR_POP: int = 0
const MIN_DAY_INDEX: int = 0
const UNSET_ROUND_SENTINEL: int = -1
const CACHE_INIT_VERSION: int = 1

## 帳戶與倉庫識別陣列欄位索引（內部結構位置，非遊戲規則數值）。
const ACCT_TYPE_POS: int = 0
const ACCT_ENTITY_POS: int = 1
const ACCT_PAIR_SIZE: int = 2
const WH_TYPE_POS: int = 0
const WH_CITY_POS: int = 1
const WH_OWNER_POS: int = 2
const WH_REF_SIZE: int = 3
const INPUT_GOOD_POS: int = 0
const INPUT_QTY_POS: int = 1
const INPUT_PAIR_SIZE: int = 2
const BF_NUM: int = 0
const BF_DEN: int = 1

## Dictionary 複合鍵分隔符（內部用）。
const KEY_SEP: String = "\u001f"

## 合法帳戶型別白名單（規格已定：simulation.py L311-316, L575-596）。
const ACCT_CITY_STR: String = "city"
const ACCT_CITY_LORD_STR: String = "city_lord"
const ACCT_CITY_TREASURY_STR: String = "city_treasury"
const ACCT_GOV_STR: String = "gov"
const ACCT_PLAYER_STR: String = "player"
const ACCT_TRADER_STR: String = "trader"

const TREASURY_ALLOWED_TYPES: PackedStringArray = [ACCT_CITY_STR, ACCT_CITY_TREASURY_STR]
const GOVERNOR_ALLOWED_TYPES: PackedStringArray = [ACCT_PLAYER_STR, ACCT_TRADER_STR]
const LORD_ALLOWED_TYPES: PackedStringArray = [ACCT_CITY_STR, ACCT_CITY_LORD_STR]
const HOUSING_OWNER_ALLOWED_TYPES: PackedStringArray = [ACCT_CITY_STR, ACCT_CITY_LORD_STR, ACCT_PLAYER_STR, ACCT_TRADER_STR]
const CITY_SIDE_OWNER_TYPES: PackedStringArray = [ACCT_CITY_STR, ACCT_CITY_LORD_STR, ACCT_CITY_TREASURY_STR]

const WORKSHOP_OPTIONAL_FRAC_DEFAULTS: PackedStringArray = []


static func _fail_dict(kind: String) -> Dictionary:
	Int128Math._fail(kind)
	return {"ok": false, "error": kind}


static func _fail_from_state() -> Dictionary:
	var e: String = Int128Math.take_error()
	return {"ok": false, "error": e if not e.is_empty() else ERR_VALUE}


static func _copy_acct(acct: Array) -> Array:
	return [String(acct[ACCT_TYPE_POS]), String(acct[ACCT_ENTITY_POS])]


static func _acct_key_str(acct: Array) -> String:
	return "%s%s%s" % [String(acct[ACCT_TYPE_POS]), KEY_SEP, String(acct[ACCT_ENTITY_POS])]


static func _acct_less(a: Array, b: Array) -> bool:
	var ta: String = String(a[ACCT_TYPE_POS])
	var tb: String = String(b[ACCT_TYPE_POS])
	if ta != tb:
		return ta < tb
	return String(a[ACCT_ENTITY_POS]) < String(b[ACCT_ENTITY_POS])


static func _normalize_acct_ref(v: Variant, ledger: Variant = null) -> Array:
	if v is Array:
		var arr: Array = v
		if arr.size() == ACCT_PAIR_SIZE and typeof(arr[ACCT_TYPE_POS]) == TYPE_STRING and typeof(arr[ACCT_ENTITY_POS]) == TYPE_STRING:
			var t_str: String = String(arr[ACCT_TYPE_POS])
			var e_str: String = String(arr[ACCT_ENTITY_POS])
			if not e_str.is_empty() and Ledger.ACCOUNT_TYPE_VALUES.find(t_str) >= 0:
				return [t_str, e_str]
	elif typeof(v) == TYPE_INT and ledger is Ledger:
		var idx: int = int(v)
		var led: Ledger = ledger
		if idx >= 0 and idx < led.account_count():
			return [Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(idx)], led.account_entity_of(idx)]
	return []


static func _find_acct_idx(led: Ledger, acct: Array) -> int:
	var t_int: int = Ledger.ACCOUNT_TYPE_VALUES.find(String(acct[ACCT_TYPE_POS]))
	if t_int < 0:
		return -1
	return led.find_account(t_int, String(acct[ACCT_ENTITY_POS]))


static func _normalize_wh_ref(v: Variant) -> Array:
	if v is Warehouse:
		var wh: Warehouse = v
		return [Warehouse.OWNER_TYPE_VALUES[wh.owner_type], wh.city_id, wh.owner_id]
	if v is Dictionary:
		var d: Dictionary = v
		if d.has("owner_type") and d.has("city_id") and d.has("owner_id"):
			var ot_v: Variant = d["owner_type"]
			var ot_str: String = Warehouse.OWNER_TYPE_VALUES[int(ot_v)] if typeof(ot_v) == TYPE_INT else String(ot_v)
			if Warehouse.OWNER_TYPE_VALUES.find(ot_str) >= 0:
				return [ot_str, String(d["city_id"]), String(d["owner_id"])]
	if v is Array:
		var arr: Array = v
		if arr.size() == WH_REF_SIZE:
			var ot2_v: Variant = arr[WH_TYPE_POS]
			var ot2_str: String = Warehouse.OWNER_TYPE_VALUES[int(ot2_v)] if typeof(ot2_v) == TYPE_INT else String(ot2_v)
			if Warehouse.OWNER_TYPE_VALUES.find(ot2_str) >= 0 and not String(arr[WH_CITY_POS]).is_empty() and not String(arr[WH_OWNER_POS]).is_empty():
				return [ot2_str, String(arr[WH_CITY_POS]), String(arr[WH_OWNER_POS])]
	return []


static func _wh_registry_key(wh_ref: Array) -> String:
	var ot_int: int = Warehouse.OWNER_TYPE_VALUES.find(String(wh_ref[WH_TYPE_POS]))
	return WarehouseRegistry.key_of(ot_int, String(wh_ref[WH_CITY_POS]), String(wh_ref[WH_OWNER_POS]))


static func _resolve_class(v: Variant) -> int:
	if typeof(v) == TYPE_INT:
		var iv: int = int(v)
		if Settlement.RESIDENT_SUPPLY_PRIORITY.has(iv):
			return iv
		return -1
	if typeof(v) == TYPE_STRING:
		return Settlement.CLASS_VALUES.find(String(v))
	return -1


static func _to_big_frac(v: Variant) -> Array:
	if v is Array and BigFrac.is_valid(v):
		return BigFrac.make((v as Array)[BF_NUM], (v as Array)[BF_DEN])
	return BigFrac.from_variant(v)


static func _to_int_frac(v: Variant) -> PackedInt64Array:
	if v is PackedInt64Array:
		var p: PackedInt64Array = v
		if IntFrac.is_valid(p):
			return p
		return PackedInt64Array()
	var bf: Array = _to_big_frac(v)
	if bf.is_empty():
		return PackedInt64Array()
	return Pricing.big_frac_to_intfrac(bf)


# ================================================================ 內部資料結構

## 單一工坊狀態（對應 Python simulation.py WorkshopState）。
class WorkshopState:
	var workshop_id: String = ""
	var owner_account: Array = []
	var warehouse_id: Array = []
	var worker_class: int = Settlement.ResidentClass.POOR
	var active_workers: int = 0
	var max_workers: int = 1
	var is_mothballed: bool = false
	var output_good_id: String = ""
	var full_output_qty_raw: int = 0
	var full_input_demands: Array = []
	var completed_day: int = 0
	var last_mothballed_day: Variant = null
	var last_reopened_day: Variant = null
	var capacity_ratio: Array = []
	var last_throttled_day: Variant = null
	var recipe_id: String = ""
	var tier: int = 1
	var last_acquired_day: Variant = null

	func is_city_owned() -> bool:
		var ot: String = String(owner_account[0])
		return ot == "city" or ot == "city_lord"

	func effective_capacity_ratio() -> Array:
		if is_mothballed:
			return BigFrac.zero()
		return capacity_ratio

	func effective_max_workers() -> int:
		if is_mothballed:
			return 0
		var ratio: Array = effective_capacity_ratio()
		if BigFrac.sign_of(ratio) <= 0:
			return 0
		var scaled_num: PackedInt64Array = BigInt.mul(BigInt.from_int(max_workers), ratio[0])
		return BigInt.to_int(BigInt.floor_div(scaled_num, ratio[1]))

	func to_demand_spec() -> Dictionary:
		return Pricing.make_demand_spec(
			workshop_id,
			is_city_owned(),
			is_mothballed,
			active_workers,
			max_workers,
			full_input_demands
		)

	func to_production_capacity_spec() -> Dictionary:
		return Pricing.make_capacity_spec(
			workshop_id,
			is_city_owned(),
			is_mothballed,
			active_workers,
			max_workers,
			output_good_id,
			full_output_qty_raw
		)

	func to_settlement_spec(led: Ledger, warehouses_by_key: Dictionary) -> Dictionary:
		var owner_t: int = Ledger.ACCOUNT_TYPE_VALUES.find(String(owner_account[0]))
		var owner_idx: int = led.find_account(owner_t, String(owner_account[1]))
		if owner_idx < 0:
			Int128Math._fail("KeyError")
			return {}
		var ot_int: int = Warehouse.OWNER_TYPE_VALUES.find(String(warehouse_id[0]))
		var wk: String = WarehouseRegistry.key_of(ot_int, String(warehouse_id[1]), String(warehouse_id[2]))
		if not warehouses_by_key.has(wk):
			Int128Math._fail("KeyError")
			return {}
		return Settlement.make_workshop_spec(led, {
			"workshop_id": workshop_id,
			"owner_account": owner_idx,
			"warehouse": warehouses_by_key[wk],
			"worker_class": worker_class,
			"locked_workers": active_workers,
			"max_workers": max_workers,
			"is_mothballed": is_mothballed,
			"output_good_id": output_good_id,
			"full_output_qty": full_output_qty_raw,
			"full_input_demands": full_input_demands,
			"recipe_id": recipe_id,
			"tier": tier,
		})

	func to_labor_state() -> Dictionary:
		return Population.make_workshop_labor_state({
			"workshop_id": workshop_id,
			"worker_class": worker_class,
			"active_workers": active_workers,
			"max_workers": max_workers,
			"is_mothballed": is_mothballed,
			"is_city_owned": is_city_owned(),
			"effective_max_workers": effective_max_workers(),
		})["workshop"]

	func _clone_base() -> WorkshopState:
		var nxt: WorkshopState = WorkshopState.new()
		nxt.workshop_id = workshop_id
		nxt.owner_account = [String(owner_account[0]), String(owner_account[1])]
		nxt.warehouse_id = [String(warehouse_id[0]), String(warehouse_id[1]), String(warehouse_id[2])]
		nxt.worker_class = worker_class
		nxt.active_workers = active_workers
		nxt.max_workers = max_workers
		nxt.is_mothballed = is_mothballed
		nxt.output_good_id = output_good_id
		nxt.full_output_qty_raw = full_output_qty_raw
		var cloned_inputs: Array = []
		for row in full_input_demands:
			cloned_inputs.append([String(row[0]), int(row[1])])
		nxt.full_input_demands = cloned_inputs
		nxt.completed_day = completed_day
		nxt.last_mothballed_day = last_mothballed_day
		nxt.last_reopened_day = last_reopened_day
		nxt.capacity_ratio = BigFrac.make(capacity_ratio[0], capacity_ratio[1])
		nxt.last_throttled_day = last_throttled_day
		nxt.recipe_id = recipe_id
		nxt.tier = tier
		nxt.last_acquired_day = last_acquired_day
		return nxt

	func with_active_workers(new_workers: int) -> WorkshopState:
		var nxt: WorkshopState = _clone_base()
		nxt.active_workers = new_workers
		return nxt

	func with_capacity_ratio(new_ratio_v: Variant, day: int) -> Dictionary:
		if typeof(day) != TYPE_INT or day < 0:
			Int128Math._fail("ValueError")
			return {"ok": false, "error": "ValueError"}
		var new_ratio: Array = BigFrac.from_variant(new_ratio_v)
		if new_ratio.is_empty():
			return {"ok": false, "error": Int128Math.take_error()}
		var zero: Array = BigFrac.zero()
		var one: Array = BigFrac.one()
		if BigFrac.cmp(new_ratio, zero) < 0 or BigFrac.cmp(new_ratio, one) > 0:
			Int128Math._fail("ValueError")
			return {"ok": false, "error": "ValueError"}
		var old_ratio: Array = effective_capacity_ratio()
		var new_cap: int = 0
		if BigFrac.sign_of(new_ratio) > 0:
			var scaled: PackedInt64Array = BigInt.mul(BigInt.from_int(max_workers), new_ratio[0])
			new_cap = BigInt.to_int(BigInt.floor_div(scaled, new_ratio[1]))
		var nxt: WorkshopState = _clone_base()
		var cmp_r: int = BigFrac.cmp(new_ratio, old_ratio)
		if cmp_r < 0:
			nxt.last_throttled_day = day
			if BigFrac.is_zero(new_ratio):
				nxt.last_mothballed_day = day
		elif cmp_r > 0:
			nxt.last_reopened_day = day
		nxt.is_mothballed = BigFrac.is_zero(new_ratio)
		nxt.capacity_ratio = new_ratio
		nxt.active_workers = mini(active_workers, new_cap)
		return {"ok": true, "workshop": nxt}

	func with_mothballed(p_mothballed: bool, day: int) -> Dictionary:
		if typeof(day) != TYPE_INT or day < 0:
			Int128Math._fail("ValueError")
			return {"ok": false, "error": "ValueError"}
		var nxt: WorkshopState = _clone_base()
		if p_mothballed:
			nxt.is_mothballed = true
			nxt.capacity_ratio = BigFrac.zero()
			nxt.active_workers = 0
			nxt.last_mothballed_day = day
			nxt.last_throttled_day = day
		else:
			nxt.is_mothballed = false
			nxt.capacity_ratio = BigFrac.one()
			nxt.active_workers = 0
			nxt.last_reopened_day = day
		return {"ok": true, "workshop": nxt}

	func export_save_state() -> Dictionary:
		return {
			"workshop_id": workshop_id,
			"owner_account": [String(owner_account[0]), String(owner_account[1])],
			"warehouse_id": [String(warehouse_id[0]), String(warehouse_id[1]), String(warehouse_id[2])],
			"worker_class": worker_class,
			"active_workers": active_workers,
			"max_workers": max_workers,
			"is_mothballed": is_mothballed,
			"output_good_id": output_good_id,
			"full_output_qty_raw": full_output_qty_raw,
			"full_input_demands": full_input_demands.duplicate(true),
			"completed_day": completed_day,
			"last_mothballed_day": last_mothballed_day,
			"last_reopened_day": last_reopened_day,
			"capacity_ratio": [BigFrac.make(capacity_ratio[0], capacity_ratio[1])][0],
			"last_throttled_day": last_throttled_day,
			"recipe_id": recipe_id,
			"tier": tier,
			"last_acquired_day": last_acquired_day,
		}

	static func restore_save_state(st: Dictionary) -> WorkshopState:
		var ws := WorkshopState.new()
		ws.workshop_id = String(st["workshop_id"])
		var oa: Array = st["owner_account"]
		ws.owner_account = [String(oa[0]), String(oa[1])]
		var wha: Array = st["warehouse_id"]
		ws.warehouse_id = [String(wha[0]), String(wha[1]), String(wha[2])]
		ws.worker_class = int(st["worker_class"])
		ws.active_workers = int(st["active_workers"])
		ws.max_workers = int(st["max_workers"])
		ws.is_mothballed = bool(st["is_mothballed"])
		ws.output_good_id = String(st["output_good_id"])
		ws.full_output_qty_raw = int(st["full_output_qty_raw"])
		var inp_out: Array = []
		for row_v in st["full_input_demands"]:
			var row: Array = row_v
			inp_out.append([String(row[0]), int(row[1])])
		ws.full_input_demands = inp_out
		ws.completed_day = int(st["completed_day"])
		ws.last_mothballed_day = st.get("last_mothballed_day", null)
		ws.last_reopened_day = st.get("last_reopened_day", null)
		var cr: Array = st["capacity_ratio"]
		ws.capacity_ratio = BigFrac.make(cr[0], cr[1])
		ws.last_throttled_day = st.get("last_throttled_day", null)
		ws.recipe_id = String(st["recipe_id"])
		ws.tier = int(st["tier"])
		ws.last_acquired_day = st.get("last_acquired_day", null)
		return ws


## 單棟住宅建築規格（對應 Python simulation.py HousingBuildingSpec）。
class HousingBuildingSpec:
	var building_id: String = ""
	var owner_account: Array = []
	var beds: int = 0
	var location_score: int = 0
	var zone_ring: Variant = null
	var completed_day: int = 0
	var last_acquired_day: Variant = null

	func with_location_score(new_score: int) -> Dictionary:
		if typeof(new_score) != TYPE_INT:
			Int128Math._fail("TypeError")
			return {"ok": false, "error": "TypeError"}
		var nxt: HousingBuildingSpec = HousingBuildingSpec.new()
		nxt.building_id = building_id
		nxt.owner_account = [String(owner_account[0]), String(owner_account[1])]
		nxt.beds = beds
		nxt.location_score = new_score
		nxt.zone_ring = zone_ring
		nxt.completed_day = completed_day
		nxt.last_acquired_day = last_acquired_day
		return {"ok": true, "building": nxt}

	func export_save_state() -> Dictionary:
		return {
			"building_id": building_id,
			"owner_account": [String(owner_account[0]), String(owner_account[1])],
			"beds": beds,
			"location_score": location_score,
			"zone_ring": zone_ring,
			"completed_day": completed_day,
			"last_acquired_day": last_acquired_day,
		}

	static func restore_save_state(st: Dictionary) -> HousingBuildingSpec:
		var hb := HousingBuildingSpec.new()
		hb.building_id = String(st["building_id"])
		var oa: Array = st["owner_account"]
		hb.owner_account = [String(oa[0]), String(oa[1])]
		hb.beds = int(st["beds"])
		hb.location_score = int(st["location_score"])
		hb.zone_ring = st.get("zone_ring", null)
		hb.completed_day = int(st.get("completed_day", 0))
		hb.last_acquired_day = st.get("last_acquired_day", null)
		return hb


## 建構並驗證 WorkshopState；回傳 {ok:true, workshop} 或 {ok:false, error}。
static func make_workshop_state(raw: Dictionary, ledger: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	for req in ["workshop_id", "owner_account", "warehouse_id", "worker_class", "active_workers", "max_workers", "is_mothballed", "output_good_id", "full_output_qty_raw"]:
		if not raw.has(req):
			return _fail_dict(ERR_KEY)
	if typeof(raw["workshop_id"]) != TYPE_STRING or String(raw["workshop_id"]).is_empty():
		return _fail_dict(ERR_VALUE)
	if typeof(raw["output_good_id"]) != TYPE_STRING or String(raw["output_good_id"]).is_empty():
		return _fail_dict(ERR_VALUE)
	var owner_acct: Array = _normalize_acct_ref(raw["owner_account"], ledger)
	if owner_acct.is_empty():
		return _fail_dict(ERR_VALUE)
	var wh_ref: Array = _normalize_wh_ref(raw["warehouse_id"])
	if wh_ref.is_empty():
		return _fail_dict(ERR_VALUE)
	var wc: int = _resolve_class(raw["worker_class"])
	if Settlement.EMPLOYABLE_CLASSES.find(wc) < 0:
		return _fail_dict(ERR_VALUE)
	if typeof(raw["active_workers"]) != TYPE_INT or typeof(raw["max_workers"]) != TYPE_INT or typeof(raw["full_output_qty_raw"]) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	if typeof(raw["is_mothballed"]) != TYPE_BOOL:
		return _fail_dict(ERR_TYPE)
	var max_w: int = int(raw["max_workers"])
	var act_w: int = int(raw["active_workers"])
	var full_out: int = int(raw["full_output_qty_raw"])
	var mothballed: bool = bool(raw["is_mothballed"])
	if max_w < MIN_MAX_WORKERS or act_w < MIN_BEDS_OR_POP or act_w > max_w or full_out <= 0:
		return _fail_dict(ERR_VALUE)

	var raw_inputs: Variant = raw.get("full_input_demands", [])
	var norm_inputs: Array = []
	if raw_inputs is Array:
		for item in (raw_inputs as Array):
			if not (item is Array) or (item as Array).size() != INPUT_PAIR_SIZE:
				return _fail_dict(ERR_TYPE)
			var row: Array = item
			if typeof(row[INPUT_GOOD_POS]) != TYPE_STRING or String(row[INPUT_GOOD_POS]).is_empty() or typeof(row[INPUT_QTY_POS]) != TYPE_INT or int(row[INPUT_QTY_POS]) <= 0:
				return _fail_dict(ERR_VALUE)
			norm_inputs.append([String(row[INPUT_GOOD_POS]), int(row[INPUT_QTY_POS])])
	elif raw_inputs is Dictionary:
		var dm: Dictionary = raw_inputs
		var dkeys: Array = dm.keys()
		dkeys.sort()
		for k in dkeys:
			norm_inputs.append([String(k), int(dm[k])])
	else:
		return _fail_dict(ERR_TYPE)

	var ratio_v: Variant = raw.get("capacity_ratio", null)
	var resolved_ratio: Array
	if ratio_v == null:
		resolved_ratio = BigFrac.zero() if mothballed else BigFrac.one()
	else:
		resolved_ratio = _to_big_frac(ratio_v)
		if resolved_ratio.is_empty():
			return _fail_from_state()
		if BigFrac.cmp(resolved_ratio, BigFrac.zero()) < 0 or BigFrac.cmp(resolved_ratio, BigFrac.one()) > 0:
			return _fail_dict(ERR_VALUE)
		if BigFrac.is_zero(resolved_ratio) and not mothballed:
			mothballed = true
		elif BigFrac.sign_of(resolved_ratio) > 0 and mothballed:
			return _fail_dict(ERR_VALUE)

	var tier_v: Variant = raw.get("tier", DEFAULT_TIER)
	if typeof(tier_v) != TYPE_INT or int(tier_v) < DEFAULT_TIER:
		return _fail_dict(ERR_VALUE)
	var recipe_v: Variant = raw.get("recipe_id", null)
	var resolved_recipe: String = String(raw["output_good_id"]) if (recipe_v == null or String(recipe_v).is_empty()) else String(recipe_v)

	var ws: WorkshopState = WorkshopState.new()
	ws.workshop_id = String(raw["workshop_id"])
	ws.owner_account = owner_acct
	ws.warehouse_id = wh_ref
	ws.worker_class = wc
	ws.active_workers = act_w
	ws.max_workers = max_w
	ws.is_mothballed = mothballed
	ws.output_good_id = String(raw["output_good_id"])
	ws.full_output_qty_raw = full_out
	ws.full_input_demands = norm_inputs
	ws.completed_day = int(raw.get("completed_day", DEFAULT_COMPLETED_DAY))
	ws.last_mothballed_day = raw.get("last_mothballed_day", null)
	ws.last_reopened_day = raw.get("last_reopened_day", null)
	ws.capacity_ratio = resolved_ratio
	ws.last_throttled_day = raw.get("last_throttled_day", null)
	ws.recipe_id = resolved_recipe
	ws.tier = int(tier_v)
	ws.last_acquired_day = raw.get("last_acquired_day", null)
	return {"ok": true, "workshop": ws}


## 建構並驗證 HousingBuildingSpec；回傳 {ok:true, building} 或 {ok:false, error}。
static func make_housing_building_spec(raw: Dictionary, ledger: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	for req in ["building_id", "owner_account", "beds", "location_score"]:
		if not raw.has(req):
			return _fail_dict(ERR_KEY)
	if typeof(raw["building_id"]) != TYPE_STRING or String(raw["building_id"]).is_empty():
		return _fail_dict(ERR_VALUE)
	var owner_acct: Array = _normalize_acct_ref(raw["owner_account"], ledger)
	if owner_acct.is_empty():
		return _fail_dict(ERR_VALUE)
	if HOUSING_OWNER_ALLOWED_TYPES.find(String(owner_acct[ACCT_TYPE_POS])) < 0:
		return _fail_dict(ERR_VALUE)
	if typeof(raw["beds"]) != TYPE_INT or typeof(raw["location_score"]) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	if int(raw["beds"]) < MIN_BEDS_OR_POP:
		return _fail_dict(ERR_VALUE)
	var zr_v: Variant = raw.get("zone_ring", null)
	if zr_v != null and typeof(zr_v) != TYPE_STRING:
		return _fail_dict(ERR_TYPE)

	var hb: HousingBuildingSpec = HousingBuildingSpec.new()
	hb.building_id = String(raw["building_id"])
	hb.owner_account = owner_acct
	hb.beds = int(raw["beds"])
	hb.location_score = int(raw["location_score"])
	hb.zone_ring = String(zr_v) if zr_v != null else null
	hb.completed_day = int(raw.get("completed_day", DEFAULT_COMPLETED_DAY))
	hb.last_acquired_day = raw.get("last_acquired_day", null)
	return {"ok": true, "building": hb}


## 驗證並建立 CitySimulationConfig（所有數值由外部傳入，零 magic number）。
static func make_config(raw: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	for req in [
		"money_scale", "qty_scale", "trade_tax_rate", "inactive_city_workshop_weight",
		"per_capita_consumption", "necessity_shortage_penalties", "consumer_good_bonuses",
		"wages_by_class", "rents_by_class", "satisfaction_config", "population_flow_config",
	]:
		if not raw.has(req):
			return _fail_dict(ERR_KEY)
	if typeof(raw["money_scale"]) != TYPE_INT or typeof(raw["qty_scale"]) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	var m_scale: int = int(raw["money_scale"])
	var q_scale: int = int(raw["qty_scale"])
	if m_scale < MIN_SCALE_VALUE or q_scale < MIN_SCALE_VALUE:
		return _fail_dict(ERR_VALUE)

	var tax_rate: PackedInt64Array = _to_int_frac(raw["trade_tax_rate"])
	var inact_w: PackedInt64Array = _to_int_frac(raw["inactive_city_workshop_weight"])
	var local_prod_w: PackedInt64Array = _to_int_frac(raw.get("local_production_reference_weight", 0))
	var inact_prod_w: PackedInt64Array = _to_int_frac(raw.get("inactive_city_workshop_production_weight", 0))
	var min_ref_r: PackedInt64Array = _to_int_frac(raw.get("active_city_workshop_min_reference_ratio", 0))
	var tax_share: PackedInt64Array = _to_int_frac(raw.get("city_trade_tax_share", 0))
	if Int128Math.last_error != "" or tax_rate.is_empty() or inact_w.is_empty() or local_prod_w.is_empty() or inact_prod_w.is_empty() or min_ref_r.is_empty() or tax_share.is_empty():
		return _fail_from_state()
	if IntFrac.sign(local_prod_w) < 0 or IntFrac.sign(inact_prod_w) < 0:
		return _fail_dict(ERR_VALUE)
	if IntFrac.sign(min_ref_r) < 0 or IntFrac.cmp(min_ref_r, IntFrac.one()) > 0:
		return _fail_dict(ERR_VALUE)
	if IntFrac.sign(tax_share) < 0 or IntFrac.cmp(tax_share, IntFrac.one()) > 0:
		return _fail_dict(ERR_VALUE)

	var sat_res: Dictionary = Population.make_satisfaction_config(raw["satisfaction_config"])
	if not sat_res.get("ok", false):
		return sat_res
	var flow_res: Dictionary = Population.make_population_flow_config(raw["population_flow_config"])
	if not flow_res.get("ok", false):
		return flow_res

	var pc_norm: Dictionary = {}
	for cls_k in (raw["per_capita_consumption"] as Dictionary):
		var cls_i: int = _resolve_class(cls_k)
		if cls_i < 0:
			return _fail_dict(ERR_VALUE)
		var g_map: Dictionary = {}
		for gid_v in (raw["per_capita_consumption"][cls_k] as Dictionary):
			var bf: Array = _to_big_frac(raw["per_capita_consumption"][cls_k][gid_v])
			if bf.is_empty():
				return _fail_from_state()
			g_map[String(gid_v)] = bf
		pc_norm[cls_i] = g_map

	var nec_norm: Dictionary = {}
	for cls_k in (raw["necessity_shortage_penalties"] as Dictionary):
		var cls_i: int = _resolve_class(cls_k)
		if cls_i < 0:
			return _fail_dict(ERR_VALUE)
		var g_map2: Dictionary = {}
		for gid_v in (raw["necessity_shortage_penalties"][cls_k] as Dictionary):
			var bf2: Array = _to_big_frac(raw["necessity_shortage_penalties"][cls_k][gid_v])
			if bf2.is_empty():
				return _fail_from_state()
			g_map2[String(gid_v)] = bf2
		nec_norm[cls_i] = g_map2

	var bon_norm: Dictionary = {}
	for cls_k in (raw["consumer_good_bonuses"] as Dictionary):
		var cls_i: int = _resolve_class(cls_k)
		if cls_i < 0:
			return _fail_dict(ERR_VALUE)
		var g_map3: Dictionary = {}
		for gid_v in (raw["consumer_good_bonuses"][cls_k] as Dictionary):
			var bf3: Array = _to_big_frac(raw["consumer_good_bonuses"][cls_k][gid_v])
			if bf3.is_empty():
				return _fail_from_state()
			g_map3[String(gid_v)] = bf3
		bon_norm[cls_i] = g_map3

	var wages_norm: Dictionary = {}
	for cls_k in (raw["wages_by_class"] as Dictionary):
		var cls_i: int = _resolve_class(cls_k)
		if cls_i < 0:
			return _fail_dict(ERR_VALUE)
		var wbf: Array = _to_big_frac(raw["wages_by_class"][cls_k])
		if wbf.is_empty():
			return _fail_from_state()
		wages_norm[cls_i] = wbf

	var rents_norm: Dictionary = {}
	for cls_k in (raw["rents_by_class"] as Dictionary):
		var cls_i: int = _resolve_class(cls_k)
		if cls_i < 0:
			return _fail_dict(ERR_VALUE)
		var rbf: Array = _to_big_frac(raw["rents_by_class"][cls_k])
		if rbf.is_empty():
			return _fail_from_state()
		rents_norm[cls_i] = rbf

	var lr_enabled_v: Variant = raw.get("land_rent_enabled", false)
	if typeof(lr_enabled_v) != TYPE_BOOL:
		return _fail_dict(ERR_TYPE)

	var h_lr_norm: Dictionary = {}
	for zr_k in (raw.get("housing_land_rent_by_zone", {}) as Dictionary):
		var zbf: Array = _to_big_frac(raw["housing_land_rent_by_zone"][zr_k])
		if zbf.is_empty():
			return _fail_from_state()
		h_lr_norm[String(zr_k)] = zbf

	var w_lr_norm: Dictionary = {}
	for t_k in (raw.get("workshop_land_rent_by_tier", {}) as Dictionary):
		var t_i: int = int(t_k)
		var tbf: Array = _to_big_frac(raw["workshop_land_rent_by_tier"][t_k])
		if tbf.is_empty():
			return _fail_from_state()
		w_lr_norm[t_i] = tbf

	var h_scores_norm: Dictionary = {}
	for zr_k in (raw.get("housing_zone_scores", {}) as Dictionary):
		h_scores_norm[String(zr_k)] = int(raw["housing_zone_scores"][zr_k])

	var std_beds: Variant = raw.get("housing_standard_beds", null)
	if std_beds != null:
		std_beds = int(std_beds)

	var min_ref_rates_norm: Dictionary = Pricing.parse_min_reference_rates_by_good(raw.get("min_reference_rates_by_good", {}))
	if Int128Math.last_error != "":
		return _fail_from_state()

	return {
		"ok": true,
		"config": {
			"money_scale": m_scale,
			"qty_scale": q_scale,
			"trade_tax_rate": tax_rate,
			"inactive_city_workshop_weight": inact_w,
			"per_capita_consumption": pc_norm,
			"necessity_shortage_penalties": nec_norm,
			"consumer_good_bonuses": bon_norm,
			"wages_by_class": wages_norm,
			"rents_by_class": rents_norm,
			"satisfaction_config": sat_res["config"],
			"population_flow_config": flow_res["config"],
			"local_production_reference_weight": local_prod_w,
			"inactive_city_workshop_production_weight": inact_prod_w,
			"active_city_workshop_min_reference_ratio": min_ref_r,
			"city_trade_tax_share": tax_share,
			"land_rent_enabled": bool(lr_enabled_v),
			"housing_land_rent_by_zone": h_lr_norm,
			"workshop_land_rent_by_tier": w_lr_norm,
			"housing_zone_scores": h_scores_norm,
			"housing_standard_beds": std_beds,
			"min_reference_rates_by_good": min_ref_rates_norm,
		},
	}


# ================================================================ 地段優先住滿制輔助

static func resolve_housing_zone_ring(building: HousingBuildingSpec, zone_scores: Dictionary) -> String:
	if building.zone_ring != null:
		return String(building.zone_ring)
	var ordered: Array = []
	for zr in zone_scores:
		ordered.append([String(zr), int(zone_scores[zr])])
	ordered.sort_custom(func(a: Array, b: Array) -> bool:
		if int(a[1]) != int(b[1]):
			return int(a[1]) > int(b[1])
		return String(a[0]) < String(b[0]))
	for pair in ordered:
		if building.location_score == int(pair[1]):
			return String(pair[0])
	var best_name: Variant = null
	var best_dist: Variant = null
	for pair in ordered:
		var dist: int = absi(building.location_score - int(pair[1]))
		if best_dist == null or dist < int(best_dist):
			best_dist = dist
			best_name = String(pair[0])
	return String(best_name) if best_name != null else Construction.RING_SUBURB


static func _sort_housing_buildings(buildings: Array) -> Array:
	var out: Array = buildings.duplicate()
	out.sort_custom(func(a: HousingBuildingSpec, b: HousingBuildingSpec) -> bool:
		if a.location_score != b.location_score:
			return a.location_score > b.location_score
		return a.building_id < b.building_id)
	return out


static func _sort_workshops(ws_list: Array) -> Array:
	var out: Array = ws_list.duplicate()
	out.sort_custom(func(a: WorkshopState, b: WorkshopState) -> bool:
		return a.workshop_id < b.workshop_id)
	return out


static func _sorted_acct_refs_by_key(key_to_ref: Dictionary) -> Array:
	var refs: Array = key_to_ref.values()
	refs.sort_custom(_acct_less)
	return refs


## 依地段優先住滿制彙總各業主入住人數（回傳 Settlement.make_housing_spec 字典陣列）。
static func build_housing_occupancies(
		led: Ledger,
		populations: Dictionary,
		housing_buildings: Array,
		buildings_presorted: bool = false) -> Array:
	if housing_buildings.is_empty():
		return []
	var ordered: Array = housing_buildings if buildings_presorted else _sort_housing_buildings(housing_buildings)
	var n_buildings: int = ordered.size()
	var b_idx: int = 0
	var first_b: HousingBuildingSpec = ordered[0]
	var avail: int = first_b.beds
	var cur_owner_key: String = _acct_key_str(first_b.owner_account)
	var owner_refs: Dictionary = {cur_owner_key: _copy_acct(first_b.owner_account)}
	var cur_owner_map: Dictionary = {}
	var owner_class_counts: Dictionary = {cur_owner_key: cur_owner_map}

	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		if b_idx >= n_buildings:
			break
		var remaining: int = int(populations.get(cls, 0))
		while remaining > 0:
			while avail == 0:
				b_idx += 1
				if b_idx >= n_buildings:
					break
				var b: HousingBuildingSpec = ordered[b_idx]
				avail = b.beds
				var okey: String = _acct_key_str(b.owner_account)
				if okey != cur_owner_key:
					cur_owner_key = okey
					owner_refs[okey] = _copy_acct(b.owner_account)
					if not owner_class_counts.has(okey):
						cur_owner_map = {}
						owner_class_counts[okey] = cur_owner_map
					else:
						cur_owner_map = owner_class_counts[okey]
			if b_idx >= n_buildings:
				break
			var seated: int = remaining if remaining < avail else avail
			cur_owner_map[cls] = int(cur_owner_map.get(cls, 0)) + seated
			remaining -= seated
			avail -= seated

	for idx in range(b_idx + 1, n_buildings):
		var b_rest: HousingBuildingSpec = ordered[idx]
		var rkey: String = _acct_key_str(b_rest.owner_account)
		owner_refs[rkey] = _copy_acct(b_rest.owner_account)
		if not owner_class_counts.has(rkey):
			owner_class_counts[rkey] = {}

	var out: Array = []
	for ref in _sorted_acct_refs_by_key(owner_refs):
		var ak: String = _acct_key_str(ref)
		var cmap: Dictionary = owner_class_counts[ak]
		var res_rows: Array = []
		for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
			var cnt: int = int(cmap.get(cls, 0))
			if cnt > 0:
				res_rows.append([cls, cnt])
		var oidx: int = _find_acct_idx(led, ref)
		if oidx < 0:
			Int128Math._fail(ERR_KEY)
			return []
		var spec: Dictionary = Settlement.make_housing_spec(led, {
			"owner_account": oidx,
			"residents_by_class": res_rows,
		})
		if spec.is_empty():
			return []
		out.append(spec)
	return out


## 依地段優先住滿制分配各階人口並保留三圈分攤統計（inner_core/city_outer/suburb）。
static func build_housing_occupancies_with_zones(
		led: Ledger,
		populations: Dictionary,
		housing_buildings: Array,
		zone_scores: Dictionary,
		buildings_presorted: bool = false) -> Array:
	if housing_buildings.is_empty():
		return []
	var ordered: Array = housing_buildings if buildings_presorted else _sort_housing_buildings(housing_buildings)
	var owner_refs: Dictionary = {}
	var owner_class_counts: Dictionary = {}
	var zone_counts: Dictionary = {}
	var zone_building_counts: Dictionary = {}
	var zone_beds_counts: Dictionary = {}

	for b_v in ordered:
		var b: HousingBuildingSpec = b_v
		var okey: String = _acct_key_str(b.owner_account)
		owner_refs[okey] = _copy_acct(b.owner_account)
		var zr: String = resolve_housing_zone_ring(b, zone_scores)
		if not zone_building_counts.has(okey):
			zone_building_counts[okey] = {}
			zone_beds_counts[okey] = {}
			zone_counts[okey] = {}
		var z_bc: Dictionary = zone_building_counts[okey]
		z_bc[zr] = int(z_bc.get(zr, 0)) + 1
		var z_bed: Dictionary = zone_beds_counts[okey]
		z_bed[zr] = int(z_bed.get(zr, 0)) + b.beds
		var zc_map: Dictionary = zone_counts[okey]
		if not zc_map.has(zr):
			zc_map[zr] = {}

	var n_buildings: int = ordered.size()
	var b_idx: int = 0
	var cur_b: HousingBuildingSpec = ordered[0]
	var avail: int = cur_b.beds
	var cur_key: String = _acct_key_str(cur_b.owner_account)
	var cur_zone: String = resolve_housing_zone_ring(cur_b, zone_scores)
	if not owner_class_counts.has(cur_key):
		owner_class_counts[cur_key] = {}
	var cur_owner_map: Dictionary = owner_class_counts[cur_key]
	var cur_zone_map: Dictionary = zone_counts[cur_key][cur_zone]

	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		if b_idx >= n_buildings:
			break
		var remaining: int = int(populations.get(cls, 0))
		while remaining > 0:
			while avail == 0:
				b_idx += 1
				if b_idx >= n_buildings:
					break
				cur_b = ordered[b_idx]
				avail = cur_b.beds
				cur_key = _acct_key_str(cur_b.owner_account)
				cur_zone = resolve_housing_zone_ring(cur_b, zone_scores)
				if not owner_class_counts.has(cur_key):
					owner_class_counts[cur_key] = {}
				cur_owner_map = owner_class_counts[cur_key]
				cur_zone_map = zone_counts[cur_key][cur_zone]
			if b_idx >= n_buildings:
				break
			var seated: int = remaining if remaining < avail else avail
			cur_owner_map[cls] = int(cur_owner_map.get(cls, 0)) + seated
			cur_zone_map[cls] = int(cur_zone_map.get(cls, 0)) + seated
			remaining -= seated
			avail -= seated

	var out: Array = []
	for ref in _sorted_acct_refs_by_key(owner_refs):
		var ak: String = _acct_key_str(ref)
		var cmap: Dictionary = owner_class_counts.get(ak, {})
		var res_rows: Array = []
		for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
			var cnt: int = int(cmap.get(cls, 0))
			if cnt > 0:
				res_rows.append([cls, cnt])
		var z_keys: Array = (zone_building_counts[ak] as Dictionary).keys()
		z_keys.sort()
		var z_rows: Array = []
		for zr in z_keys:
			var zr_str: String = String(zr)
			var zc_cls_map: Dictionary = zone_counts[ak][zr_str]
			var z_cls_rows: Array = []
			for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
				var cnt2: int = int(zc_cls_map.get(cls, 0))
				if cnt2 > 0:
					z_cls_rows.append([cls, cnt2])
			z_rows.append([
				zr_str,
				z_cls_rows,
				int(zone_building_counts[ak][zr_str]),
				int(zone_beds_counts[ak][zr_str]),
			])
		var oidx: int = _find_acct_idx(led, ref)
		if oidx < 0:
			Int128Math._fail(ERR_KEY)
			return []
		var spec: Dictionary = Settlement.make_housing_spec(led, {
			"owner_account": oidx,
			"residents_by_class": res_rows,
			"zone_residents_by_class": z_rows,
		})
		if spec.is_empty():
			return []
		out.append(spec)
	return out


# ================================================================ 模擬器實例成員與建構

var _city_id: String = ""
var _config: Dictionary = {}
var _price_model: Pricing = null
var _tracked_goods: PackedStringArray = PackedStringArray()
var _specialty_goods: Dictionary = {}
var _ledger: Ledger = null
var _warehouse_registry: WarehouseRegistry = null
var _city_account: Array = []
var _city_lord_account: Array = []
var _municipal_treasury_account: Array = []
var _governor_account: Variant = null
var _governor_self_land_rent_mult: Array = BigFrac.one()
var _non_governor_workshop_land_rent_mult: Array = BigFrac.one()
var _gov_account: Array = []
var _city_warehouse: Warehouse = null
var _housing_buildings: Array = []
var _total_beds: int = 0
var _workshops: Array = []
var _workshops_version: int = CACHE_INIT_VERSION
var _cached_active_daily_production: Variant = null
var _cached_active_workshop_counts: Variant = null
var _populations: Dictionary = {}
var _cached_resident_class_demands: Variant = null
var _cached_resident_demands_pops: Variant = null
var _consumption_and_ref_dirty: bool = true
var _cached_daily_consumption: Variant = null
var _cached_pricing_reference_rate: Variant = null
var _cached_consumption_populations: Variant = null
var _cached_consumption_workshops_version: int = -1
var _satisfactions: Dictionary = {}
const ROLLING_PROFIT_WINDOW_DAYS: int = 30
var _last_resident_consumption_satisfied: Dictionary = {}
var _workshop_daily_ebitda_history: Dictionary = {}
var _housing_daily_noi_history: Dictionary = {}
var _remainders: Dictionary = {}
var _current_round: int = START_ROUND_INDEX
var _buy_order_book: BuyOrders = null
var _housing_zone_quota: Variant = null
var _construction_rules: Variant = null
var _construction_manager: Variant = null
var _market: Market = null
var _pending_construction_consumed_raw: Dictionary = {}
var _pending_shipbuilding_consumed_raw: Dictionary = {}
var _pending_official_procurement_consumed_raw: Dictionary = {}
var _polity_governance: Variant = null
var _official_procurement_engine: Variant = null
var _shipbuilding_delivery_callback: Callable = Callable()
var _port_project_delivery_callback: Callable = Callable()
var _accounting_engine: Variant = null
var _auto_record_settlement: bool = true
var _phase_timings_usec: Variant = null


## 建立 SingleCitySimulation 實例（含嚴格四帳型別檢核與初值初始化）；
## 回傳 {ok:true, simulation} 或 {ok:false, error}。
static func create(params: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	for req in [
		"city_id", "config", "price_model", "tracked_goods", "specialty_goods",
		"initial_populations", "housing_buildings", "workshops", "ledger",
		"warehouse_registry", "city_account", "gov_account", "city_warehouse",
	]:
		if not params.has(req):
			return _fail_dict(ERR_KEY)

	var cid: String = String(params["city_id"])
	if cid.is_empty():
		return _fail_dict(ERR_VALUE)
	var led: Ledger = params["ledger"]
	var wh_reg: WarehouseRegistry = params["warehouse_registry"]
	var city_wh: Warehouse = params["city_warehouse"]
	var pmodel: Pricing = params["price_model"]
	var cfg: Dictionary = params["config"]

	var city_acct: Array = _normalize_acct_ref(params["city_account"], led)
	if city_acct.is_empty() or String(city_acct[ACCT_TYPE_POS]) != ACCT_CITY_STR:
		return _fail_dict(ERR_VALUE)
	var gov_acct: Array = _normalize_acct_ref(params["gov_account"], led)
	if gov_acct.is_empty() or String(gov_acct[ACCT_TYPE_POS]) != ACCT_GOV_STR:
		return _fail_dict(ERR_VALUE)

	var raw_treasury: Variant = params.get("municipal_treasury_account", null)
	var resolved_treasury: Array = _copy_acct(city_acct) if raw_treasury == null else _normalize_acct_ref(raw_treasury, led)
	if resolved_treasury.is_empty() or TREASURY_ALLOWED_TYPES.find(String(resolved_treasury[ACCT_TYPE_POS])) < 0:
		return _fail_dict(ERR_VALUE)

	var raw_gov_lord: Variant = params.get("governor_account", null)
	var resolved_governor: Variant = null
	if raw_gov_lord != null:
		var ga: Array = _normalize_acct_ref(raw_gov_lord, led)
		if ga.is_empty() or GOVERNOR_ALLOWED_TYPES.find(String(ga[ACCT_TYPE_POS])) < 0:
			return _fail_dict(ERR_VALUE)
		resolved_governor = ga

	var raw_lord: Variant = params.get("city_lord_account", null)
	var resolved_lord: Array = _copy_acct(city_acct) if raw_lord == null else _normalize_acct_ref(raw_lord, led)
	if resolved_lord.is_empty() or LORD_ALLOWED_TYPES.find(String(resolved_lord[ACCT_TYPE_POS])) < 0:
		return _fail_dict(ERR_VALUE)

	var city_idx: int = _find_acct_idx(led, city_acct)
	var treasury_idx: int = _find_acct_idx(led, resolved_treasury)
	var gov_idx: int = _find_acct_idx(led, gov_acct)
	var lord_idx: int = _find_acct_idx(led, resolved_lord)
	if city_idx < 0 or treasury_idx < 0 or gov_idx < 0 or lord_idx < 0:
		return _fail_dict(ERR_KEY)

	var goods_arr: Array = []
	for g in params["tracked_goods"]:
		goods_arr.append(String(g))
	goods_arr.sort()
	var tracked_sorted: PackedStringArray = PackedStringArray(goods_arr)

	var spec_dict: Dictionary = {}
	var raw_spec: Variant = params["specialty_goods"]
	if raw_spec is Dictionary:
		for g in (raw_spec as Dictionary):
			if bool((raw_spec as Dictionary)[g]):
				spec_dict[String(g)] = true
	else:
		for g in raw_spec:
			spec_dict[String(g)] = true

	var hb_list: Array = []
	for hb_v in params["housing_buildings"]:
		if hb_v is HousingBuildingSpec:
			hb_list.append(hb_v)
		elif hb_v is Dictionary:
			var h_res: Dictionary = make_housing_building_spec(hb_v as Dictionary, led)
			if not h_res.get("ok", false):
				return h_res
			hb_list.append(h_res["building"])
		else:
			return _fail_dict(ERR_TYPE)
	hb_list = _sort_housing_buildings(hb_list)
	var tot_beds: int = 0
	for hb in hb_list:
		tot_beds += (hb as HousingBuildingSpec).beds

	var ws_list: Array = []
	for ws_v in params["workshops"]:
		if ws_v is WorkshopState:
			ws_list.append(ws_v)
		elif ws_v is Dictionary:
			var w_res: Dictionary = make_workshop_state(ws_v as Dictionary, led)
			if not w_res.get("ok", false):
				return w_res
			ws_list.append(w_res["workshop"])
		else:
			return _fail_dict(ERR_TYPE)
	ws_list = _sort_workshops(ws_list)

	var pops: Dictionary = {}
	var raw_pops: Dictionary = params["initial_populations"]
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		var cls_str: String = Settlement.CLASS_VALUES[cls]
		var pv: int = 0
		if raw_pops.has(cls):
			pv = int(raw_pops[cls])
		elif raw_pops.has(cls_str):
			pv = int(raw_pops[cls_str])
		pops[cls] = pv

	var mig_thresh: Array = cfg["satisfaction_config"]["migration_threshold"]
	var raw_sats: Variant = params.get("initial_satisfactions", null)
	var sats: Dictionary = {}
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		if int(pops[cls]) == 0 or raw_sats == null:
			sats[cls] = mig_thresh
		else:
			var sd: Dictionary = raw_sats as Dictionary
			var cls_str2: String = Settlement.CLASS_VALUES[cls]
			var sv: Variant = null
			if sd.has(cls):
				sv = sd[cls]
			elif sd.has(cls_str2):
				sv = sd[cls_str2]
			if sv == null:
				sats[cls] = mig_thresh
			else:
				var sbf: Array = _to_big_frac(sv)
				if sbf.is_empty():
					return _fail_from_state()
				sats[cls] = sbf

	var sim: Variant = new()
	sim._city_id = cid
	sim._config = cfg
	sim._price_model = pmodel
	sim._tracked_goods = tracked_sorted
	sim._specialty_goods = spec_dict
	sim._ledger = led
	sim._warehouse_registry = wh_reg
	sim._city_account = city_acct
	sim._city_lord_account = resolved_lord
	sim._municipal_treasury_account = resolved_treasury
	sim._governor_account = resolved_governor
	sim._gov_account = gov_acct
	sim._city_warehouse = city_wh
	sim._housing_buildings = hb_list
	sim._total_beds = tot_beds
	sim._workshops = ws_list
	sim._workshops_version = CACHE_INIT_VERSION
	sim._populations = pops
	sim._satisfactions = sats
	sim._remainders = Population.zero_remainders()
	sim._current_round = START_ROUND_INDEX

	var bo_book: Variant = BuyOrders.create(cid, int(cfg["qty_scale"]))
	if bo_book == null:
		return _fail_from_state()
	sim._buy_order_book = bo_book

	var quota: Variant = params.get("housing_zone_quota", null)
	var crules: Variant = params.get("construction_rules", null)
	if crules is Dictionary and not (crules as Dictionary).has("city_safety_reserve_days"):
		crules = null
	if crules != null:
		var cr_dict: Dictionary = crules as Dictionary
		if cr_dict.has("city_safety_reserve_days") and not (cr_dict["city_safety_reserve_days"] is Array and BigFrac.is_valid(cr_dict["city_safety_reserve_days"])):
			var parsed_cr: Dictionary = Construction.make_rules_config(cr_dict)
			if not parsed_cr.get("ok", false):
				return parsed_cr
			crules = parsed_cr["config"]
		var cm: Variant = Construction.create(cid, int(cfg["qty_scale"]), int(cfg["money_scale"]), crules as Dictionary, quota)
		if cm == null:
			return _fail_from_state()
		sim._construction_manager = cm
	sim._housing_zone_quota = quota
	sim._construction_rules = crules

	var init_cr: Array = sim._compute_current_consumption_and_pricing_ref()
	if init_cr.is_empty():
		return _fail_from_state()
	sim._cached_daily_consumption = init_cr[0]
	sim._cached_pricing_reference_rate = init_cr[1]
	sim._cached_consumption_populations = sim._populations.duplicate()
	sim._cached_consumption_workshops_version = sim._workshops_version
	sim._consumption_and_ref_dirty = false

	var mkt: Variant = Market.create(
		cid,
		led,
		city_idx,
		treasury_idx,
		gov_idx,
		city_wh,
		pmodel,
		cfg["trade_tax_rate"],
		init_cr[0],
		spec_dict,
		init_cr[1],
		cfg["city_trade_tax_share"]
	)
	if mkt == null:
		return _fail_from_state()
	sim._market = mkt
	return {"ok": true, "simulation": sim}


# ================================================================ 唯讀存取器

func city_id() -> String:
	return _city_id

func city_account() -> Array:
	return _copy_acct(_city_account)

func city_lord_account() -> Array:
	return _copy_acct(_city_lord_account)

func governor_account() -> Variant:
	return _copy_acct(_governor_account as Array) if _governor_account != null else null

func set_governor_account(raw_gov_lord: Variant) -> Dictionary:
	if raw_gov_lord == null:
		_governor_account = null
		return {"ok": true, "governor_account": null}
	var ga: Array = _normalize_acct_ref(raw_gov_lord, _ledger)
	if ga.is_empty() or GOVERNOR_ALLOWED_TYPES.find(String(ga[ACCT_TYPE_POS])) < 0:
		return {"ok": false, "error": ERR_VALUE, "message": "市長個人私庫僅限 player 或 trader 帳戶"}
	if _find_acct_idx(_ledger, ga) < 0:
		return {"ok": false, "error": ERR_KEY, "message": "找不到市長帳戶"}
	_governor_account = ga
	return {"ok": true, "governor_account": _copy_acct(ga)}

func set_trade_tax_rate(new_rate: PackedInt64Array) -> Dictionary:
	if not IntFrac.is_valid(new_rate) or IntFrac.sign(new_rate) < 0 or IntFrac.cmp(new_rate, IntFrac.make(1, 5)) > 0:
		return {"ok": false, "error": ERR_VALUE, "message": "貿易稅率必須介於 0% 至 20% 之間"}
	_config["trade_tax_rate"] = new_rate.duplicate()
	if _market != null:
		var m_res: Dictionary = _market.set_trade_tax_rate(new_rate)
		if not bool(m_res.get("ok", false)):
			return m_res
	return {"ok": true, "trade_tax_rate": new_rate.duplicate()}

func governor_self_land_rent_mult() -> Array:
	return _governor_self_land_rent_mult.duplicate(true)

func non_governor_workshop_land_rent_mult() -> Array:
	return _non_governor_workshop_land_rent_mult.duplicate(true)

func set_governor_land_rent_policy(
		raw_governor_account: Variant,
		governor_self_mult: Variant = null,
		non_governor_workshop_mult: Variant = null) -> Dictionary:
	var self_bf: Array = BigFrac.one() if governor_self_mult == null else _to_big_frac(governor_self_mult)
	if self_bf.is_empty() or not BigFrac.is_valid(self_bf) or BigFrac.sign_of(self_bf) < 0:
		return {"ok": false, "error": ERR_VALUE, "message": "商首自繳地租乘數必須 >= 0"}
	var ws_bf: Array = BigFrac.one() if non_governor_workshop_mult == null else _to_big_frac(non_governor_workshop_mult)
	if ws_bf.is_empty() or not BigFrac.is_valid(ws_bf) or BigFrac.sign_of(ws_bf) < 0:
		return {"ok": false, "error": ERR_VALUE, "message": "外商工坊地租乘數必須 >= 0"}
	var gov_res: Dictionary = set_governor_account(raw_governor_account)
	if not bool(gov_res.get("ok", false)):
		return gov_res
	_governor_self_land_rent_mult = self_bf
	_non_governor_workshop_land_rent_mult = ws_bf
	return {
		"ok": true,
		"governor_account": governor_account(),
		"governor_self_land_rent_mult": _governor_self_land_rent_mult.duplicate(true),
		"non_governor_workshop_land_rent_mult": _non_governor_workshop_land_rent_mult.duplicate(true),
	}

func _effective_housing_land_rent_multiplier(owner_ref: Array) -> Array:
	var base_mult: Array = (
		(_polity_governance as Object).call("land_rent_multiplier", _city_id, owner_ref)
		if _polity_governance != null and bool((_polity_governance as Object).call("enabled"))
		else BigFrac.one()
	)
	if _governor_account != null and _acct_key_str(owner_ref) == _acct_key_str(_governor_account as Array):
		return BigFrac.mul(base_mult, _governor_self_land_rent_mult)
	return base_mult

func _effective_workshop_land_rent_multiplier(owner_ref: Array) -> Array:
	var base_mult: Array = (
		(_polity_governance as Object).call("land_rent_multiplier", _city_id, owner_ref)
		if _polity_governance != null and bool((_polity_governance as Object).call("enabled"))
		else BigFrac.one()
	)
	if _governor_account != null:
		if _acct_key_str(owner_ref) == _acct_key_str(_governor_account as Array):
			return BigFrac.mul(base_mult, _governor_self_land_rent_mult)
		var otype: String = String(owner_ref[ACCT_TYPE_POS])
		if otype == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER] or otype == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]:
			return BigFrac.mul(base_mult, _non_governor_workshop_land_rent_mult)
	return base_mult

func merchant_base_land_rent_breakdown() -> Dictionary:
	if not bool(_config.get("land_rent_enabled", false)):
		return {}
	var m_scale: int = int(_config["money_scale"])
	var std_beds: Variant = _config.get("housing_standard_beds", null)
	var z_scores: Dictionary = _config["housing_zone_scores"]
	var h_lr_map: Dictionary = _config["housing_land_rent_by_zone"]
	var w_lr_map: Dictionary = _config["workshop_land_rent_by_tier"]
	var big_zero: Array = BigFrac.zero()
	var player_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var trader_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var out: Dictionary = {}
	var h_counts: Dictionary = {}
	for hb_v in _housing_buildings:
		var hb: HousingBuildingSpec = hb_v
		var bt: String = String(hb.owner_account[ACCT_TYPE_POS])
		if bt != player_str and bt != trader_str:
			continue
		var ak: String = _acct_key_str(hb.owner_account)
		if not out.has(ak):
			out[ak] = {"account": _copy_acct(hb.owner_account), "ws_base_raw": 0, "housing_base_raw": 0, "ws_count": 0}
		var zr: String = resolve_housing_zone_ring(hb, z_scores)
		if not h_counts.has(ak):
			h_counts[ak] = {}
		var om: Dictionary = h_counts[ak]
		var prev_cb: Array = om.get(zr, [0, 0])
		om[zr] = [int(prev_cb[0]) + 1, int(prev_cb[1]) + hb.beds]
	for ws_v in _workshops:
		var ws: WorkshopState = ws_v
		var wt: String = String(ws.owner_account[ACCT_TYPE_POS])
		if wt != player_str and wt != trader_str:
			continue
		var wak: String = _acct_key_str(ws.owner_account)
		if not out.has(wak):
			out[wak] = {"account": _copy_acct(ws.owner_account), "ws_base_raw": 0, "housing_base_raw": 0, "ws_count": 0}
		var unit_raw: int = Pricing.big_frac_to_money_raw(
			w_lr_map.get(ws.tier, big_zero) as Array,
			m_scale,
			FixedPoint.MoneyRounding.CITY_RECEIVES
		)
		var entry_w: Dictionary = out[wak]
		entry_w["ws_base_raw"] = int(entry_w["ws_base_raw"]) + unit_raw
		entry_w["ws_count"] = int(entry_w["ws_count"]) + 1
	for ak_v in h_counts:
		var ak2: String = String(ak_v)
		var om2: Dictionary = h_counts[ak2]
		var zkeys: Array = om2.keys()
		zkeys.sort()
		var total_h: int = 0
		for zr2_v in zkeys:
			var zr2: String = String(zr2_v)
			var cb: Array = om2[zr2]
			var b_cnt: int = int(cb[0])
			var b_beds: int = int(cb[1])
			var equiv_units: Array = (
				BigFrac.make_ints(b_beds, int(std_beds))
				if std_beds != null and int(std_beds) > 0
				else BigFrac.from_int(b_cnt)
			)
			total_h += Pricing.big_frac_to_money_raw(
				BigFrac.mul(equiv_units, h_lr_map.get(zr2, big_zero) as Array),
				m_scale,
				FixedPoint.MoneyRounding.CITY_RECEIVES
			)
		var entry_h: Dictionary = out[ak2]
		entry_h["housing_base_raw"] = total_h
	return out

func municipal_treasury_account() -> Array:
	return _copy_acct(_municipal_treasury_account)

func separate_city_treasury_enabled() -> bool:
	return String(_municipal_treasury_account[ACCT_TYPE_POS]) == ACCT_CITY_TREASURY_STR

func gov_account() -> Array:
	return _copy_acct(_gov_account)

func config() -> Dictionary:
	return _config

func price_model() -> Pricing:
	return _price_model

func tracked_goods() -> PackedStringArray:
	return _tracked_goods

func specialty_goods() -> Dictionary:
	return _specialty_goods.duplicate()

func current_round() -> int:
	return _current_round

func warehouse_registry() -> WarehouseRegistry:
	return _warehouse_registry

func market() -> Market:
	return _market

func ledger() -> Ledger:
	return _ledger

func city_warehouse() -> Warehouse:
	return _city_warehouse

func housing_buildings() -> Array:
	return _housing_buildings.duplicate()

func total_beds() -> int:
	return _total_beds

func buy_order_book() -> BuyOrders:
	return _buy_order_book

func housing_zone_quota() -> Variant:
	return _housing_zone_quota

func construction_rules() -> Variant:
	return _construction_rules

func construction_manager() -> Variant:
	return _construction_manager

func populations() -> Dictionary:
	return _populations.duplicate()

func total_population() -> int:
	var tot: int = 0
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		tot += int(_populations.get(cls, 0))
	return tot

func satisfactions() -> Dictionary:
	return _satisfactions.duplicate()

func last_resident_consumption_satisfied() -> Dictionary:
	return _last_resident_consumption_satisfied.duplicate(true)

func has_last_resident_consumption_snapshot() -> bool:
	return not _last_resident_consumption_satisfied.is_empty()

func workshops() -> Array:
	return _workshops.duplicate()

func remainders() -> Dictionary:
	return _remainders

func consumption_and_ref_dirty() -> bool:
	return _consumption_and_ref_dirty


func set_accounting_engine(engine: Variant, auto_record_settlement: bool = true) -> void:
	_accounting_engine = engine
	_auto_record_settlement = auto_record_settlement


func set_shipbuilding_delivery_callback(cb: Callable) -> void:
	_shipbuilding_delivery_callback = cb


func set_port_project_delivery_callback(cb: Callable) -> void:
	_port_project_delivery_callback = cb


func set_phase_timings_usec(timings: Variant) -> void:
	_phase_timings_usec = timings


func _add_phase_usec(phase_name: String, delta_usec: int) -> void:
	if _phase_timings_usec is Dictionary and delta_usec >= 0:
		var tm: Dictionary = _phase_timings_usec as Dictionary
		tm[phase_name] = int(tm.get(phase_name, 0)) + delta_usec


## 產生可直接傳給 AccountingEngine（capture_initial_baselines／verify_*／export_exact_summary）的情境字典。
func to_accounting_ctx(extra_fleets: Array = [], extra_warehouses: Array = []) -> Dictionary:
	var whs: Array = _warehouse_registry.list_warehouses()
	for ew in extra_warehouses:
		if not whs.has(ew):
			whs.append(ew)
	return {
		"ledger": _ledger,
		"city_accounts": {_city_id: _copy_acct(_city_account)},
		"warehouses": whs,
		"fleets": extra_fleets,
	}


# ================================================================ 工坊產能與消耗快取

func _invalidate_workshop_caches() -> void:
	_cached_active_daily_production = null
	_cached_active_workshop_counts = null
	_workshops_version += 1
	_consumption_and_ref_dirty = true


## 本城當下在職且未封存工坊之各貨日產能彙總（BigFrac）。
func active_daily_production_by_good() -> Dictionary:
	if _cached_active_daily_production != null:
		return _cached_active_daily_production as Dictionary
	var q_scale: int = int(_config["qty_scale"])
	var active_num_sums: Dictionary = {}
	var key_meta: Dictionary = {}
	for ws_v in _workshops:
		var ws: WorkshopState = ws_v
		if ws.is_mothballed or ws.active_workers <= 0 or ws.max_workers <= 0:
			continue
		if ws.full_output_qty_raw > 0:
			var k: String = "%s%s%d%s%d" % [ws.output_good_id, KEY_SEP, ws.full_output_qty_raw, KEY_SEP, ws.max_workers]
			if not key_meta.has(k):
				key_meta[k] = [ws.output_good_id, ws.full_output_qty_raw, ws.max_workers]
			active_num_sums[k] = int(active_num_sums.get(k, 0)) + ws.active_workers
	var local_prod: Dictionary = {}
	for k in key_meta:
		var meta: Array = key_meta[k]
		var out_gid: String = String(meta[0])
		var full_q: int = int(meta[1])
		var max_w: int = int(meta[2])
		var act_sum: int = int(active_num_sums[k])
		var ws_out: Array = BigFrac.make(
			BigInt.mul_ints([full_q, act_sum]),
			BigInt.mul_ints([q_scale, max_w])
		)
		if BigFrac.sign_of(ws_out) > 0:
			if local_prod.has(out_gid):
				local_prod[out_gid] = BigFrac.add(local_prod[out_gid], ws_out)
			else:
				local_prod[out_gid] = ws_out
	_cached_active_daily_production = local_prod
	return local_prod


## 本城當下各貨在職且未封存工坊棟數。
func active_workshop_counts_by_good() -> Dictionary:
	if _cached_active_workshop_counts != null:
		return _cached_active_workshop_counts as Dictionary
	var counts: Dictionary = {}
	for ws_v in _workshops:
		var ws: WorkshopState = ws_v
		if ws.is_mothballed or ws.active_workers <= 0 or ws.max_workers <= 0:
			continue
		counts[ws.output_good_id] = int(counts.get(ws.output_good_id, 0)) + 1
	_cached_active_workshop_counts = counts
	return counts


func _get_resident_class_demands() -> Dictionary:
	if _cached_resident_class_demands != null and _cached_resident_demands_pops == _populations:
		return _cached_resident_class_demands as Dictionary
	var demands: Dictionary = Settlement.compute_resident_class_demands(
		_populations,
		_config["per_capita_consumption"],
		int(_config["qty_scale"])
	)
	if Int128Math.last_error != "" or demands.is_empty():
		return {}
	_cached_resident_class_demands = demands
	_cached_resident_demands_pops = _populations.duplicate()
	return demands


func _compute_current_consumption_and_pricing_ref() -> Array:
	var class_demands: Dictionary = _get_resident_class_demands()
	if class_demands.is_empty():
		return []
	var resident_totals: Dictionary = Settlement.aggregate_resident_entitled_demands(class_demands)
	var demand_specs: Array = []
	var cap_specs: Array = []
	for ws_v in _workshops:
		var ws: WorkshopState = ws_v
		var ds: Dictionary = ws.to_demand_spec()
		if ds.is_empty():
			return []
		demand_specs.append(ds)
		var cs: Dictionary = ws.to_production_capacity_spec()
		if cs.is_empty():
			return []
		cap_specs.append(cs)
	var q_scale: int = int(_config["qty_scale"])
	var daily_cons: Dictionary = Pricing.compute_city_daily_consumption(
		resident_totals,
		demand_specs,
		_config["inactive_city_workshop_weight"],
		q_scale
	)
	if Int128Math.last_error != "" or (daily_cons.is_empty() and not resident_totals.is_empty()):
		return []
	var pricing_ref: Dictionary = Pricing.compute_city_pricing_reference_rate(
		daily_cons,
		cap_specs,
		_config["local_production_reference_weight"],
		_config.get("min_reference_rates_by_good", {}),
		_config["inactive_city_workshop_production_weight"],
		_config["active_city_workshop_min_reference_ratio"],
		q_scale
	)
	if Int128Math.last_error != "":
		return []
	return [daily_cons, pricing_ref]


func _all_warehouses_map() -> Dictionary:
	var out: Dictionary = {}
	for wh_v in _warehouse_registry.list_warehouses():
		var wh: Warehouse = wh_v
		out[Settlement.wh_key(wh)] = wh
	return out


func record_pending_construction_consumed(good_id: String, qty_raw: int) -> void:
	if qty_raw > 0:
		_pending_construction_consumed_raw[good_id] = int(_pending_construction_consumed_raw.get(good_id, 0)) + qty_raw


func consume_pending_construction_consumed() -> Dictionary:
	var snap: Dictionary = _pending_construction_consumed_raw.duplicate()
	_pending_construction_consumed_raw.clear()
	return snap


func record_shipbuilding_consumed(good_id: String, qty_raw: int) -> void:
	if qty_raw > 0:
		_pending_shipbuilding_consumed_raw[good_id] = int(_pending_shipbuilding_consumed_raw.get(good_id, 0)) + qty_raw


func consume_pending_shipbuilding_consumed() -> Dictionary:
	var snap: Dictionary = _pending_shipbuilding_consumed_raw.duplicate()
	_pending_shipbuilding_consumed_raw.clear()
	return snap


func set_polity_governance(gov: Variant) -> void:
	_polity_governance = gov
	if _market != null:
		_market.set_polity_governance(gov)


func set_official_procurement_engine(eng: Variant) -> void:
	_official_procurement_engine = eng


func record_official_procurement_consumed(good_id: String, qty_raw: int) -> void:
	if qty_raw > 0:
		_pending_official_procurement_consumed_raw[good_id] = int(_pending_official_procurement_consumed_raw.get(good_id, 0)) + qty_raw


func consume_pending_official_procurement_consumed() -> Dictionary:
	var snap: Dictionary = _pending_official_procurement_consumed_raw.duplicate()
	_pending_official_procurement_consumed_raw.clear()
	return snap


static func _on_official_procurement_delivery_static(
		order_id: String,
		procurement_kind: String,
		good_id: String,
		qty_raw: int,
		gross_amount_raw: int,
		order_closed: bool,
		bag: Dictionary) -> void:
	var op_v: Variant = bag.get("op", null)
	if op_v != null:
		(op_v as Object).call("on_delivery", order_id, procurement_kind, good_id, qty_raw, gross_amount_raw)
		if order_closed:
			(op_v as Object).call("on_order_closed", order_id)
	var consumed: Dictionary = bag["op_consumed"] as Dictionary
	consumed[good_id] = int(consumed.get(good_id, 0)) + qty_raw


func has_gathering_city_construction_for_good(good_id: String) -> bool:
	if _construction_manager == null:
		return false
	var cm: Construction = _construction_manager as Construction
	for proj_v in cm.list_projects():
		var proj: Dictionary = proj_v
		var otype: String = String(proj["owner_account"][ACCT_TYPE_POS])
		if CITY_SIDE_OWNER_TYPES.find(otype) < 0:
			continue
		if String(proj["status"]) != Construction.STATUS_GATHERING_MATERIALS:
			continue
		if Construction.project_shortfall_of(proj, good_id) > 0:
			return true
	return false


# ================================================================ 建案立項、急單交貨與工坊／地段操作

func _consume_accounting_if_enabled(events: Array) -> Dictionary:
	if _accounting_engine == null or events.is_empty():
		return {"ok": true}
	var eng: Accounting = _accounting_engine as Accounting
	return eng.consume_events(events)


func start_housing_construction(p: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	if _construction_manager == null:
		return _fail_dict(ERR_RUNTIME)
	for req in ["owner_account", "owner_warehouse", "beds", "required_materials", "base_prices", "total_build_days", "cash_cost_raw"]:
		if not p.has(req):
			return _fail_dict(ERR_KEY)
	var bid_v: Variant = p.get("building_id", null)
	if bid_v != null:
		var bid_s: String = String(bid_v)
		for hb_v in _housing_buildings:
			if (hb_v as HousingBuildingSpec).building_id == bid_s:
				return _fail_dict(ERR_VALUE)

	var r_v: Variant = p.get("round_index", UNSET_ROUND_SENTINEL)
	var resolved_round: int = _current_round + DAY_STEP_INCREMENT if (r_v == null or int(r_v) < 0) else int(r_v)
	var cm: Construction = _construction_manager as Construction
	var owner_acct: Array = _normalize_acct_ref(p["owner_account"], _ledger)
	if owner_acct.is_empty():
		return _fail_dict(ERR_VALUE)

	var res: Dictionary = cm.start_housing_project(
		resolved_round,
		owner_acct,
		p["owner_warehouse"] as Warehouse,
		_ledger,
		_buy_order_book,
		_market.daily_consumption,
		p["beds"],
		p["required_materials"] as Dictionary,
		p["base_prices"] as Dictionary,
		p["total_build_days"],
		p["cash_cost_raw"],
		p.get("project_id", null),
		bid_v,
		_market,
		bool(p.get("prefer_outer_suburb", false))
	)
	if not res.get("ok", false):
		return res
	var pulled: Dictionary = res["pulled"]
	for gid_v in pulled:
		var q_raw: int = int(pulled[gid_v])
		if q_raw > 0:
			var gid_s: String = String(gid_v)
			_pending_construction_consumed_raw[gid_s] = int(_pending_construction_consumed_raw.get(gid_s, 0)) + q_raw
	var events: Array = res.get("accounting_events", [])
	var acc_res: Dictionary = _consume_accounting_if_enabled(events)
	if not acc_res.get("ok", false):
		return acc_res
	return res


func start_workshop_construction(p: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	if _construction_manager == null:
		return _fail_dict(ERR_RUNTIME)
	for req in ["owner_account", "owner_warehouse", "worker_class", "max_workers", "output_good_id", "full_output_qty_raw", "required_materials", "base_prices", "total_build_days", "cash_cost_raw"]:
		if not p.has(req):
			return _fail_dict(ERR_KEY)
	var wid_v: Variant = p.get("workshop_id", null)
	if wid_v != null:
		var wid_s: String = String(wid_v)
		for ws_v in _workshops:
			if (ws_v as WorkshopState).workshop_id == wid_s:
				return _fail_dict(ERR_VALUE)

	var r_v: Variant = p.get("round_index", UNSET_ROUND_SENTINEL)
	var resolved_round: int = _current_round + DAY_STEP_INCREMENT if (r_v == null or int(r_v) < 0) else int(r_v)
	var cm: Construction = _construction_manager as Construction
	var owner_acct: Array = _normalize_acct_ref(p["owner_account"], _ledger)
	if owner_acct.is_empty():
		return _fail_dict(ERR_VALUE)

	var res: Dictionary = cm.start_workshop_project(
		resolved_round,
		owner_acct,
		p["owner_warehouse"] as Warehouse,
		_ledger,
		_buy_order_book,
		_market.daily_consumption,
		p["worker_class"],
		p["max_workers"],
		String(p["output_good_id"]),
		p["full_output_qty_raw"],
		p.get("full_input_demands", []),
		p["required_materials"] as Dictionary,
		p["base_prices"] as Dictionary,
		p["total_build_days"],
		p["cash_cost_raw"],
		p.get("project_id", null),
		wid_v,
		p.get("recipe_id", null),
		p.get("tier", DEFAULT_TIER),
		_market,
		p.get("fixed_gx", -1),
		p.get("fixed_gy", -1),
		String(p.get("fixed_facing", ""))
	)
	if not res.get("ok", false):
		return res
	var pulled: Dictionary = res["pulled"]
	for gid_v in pulled:
		var q_raw: int = int(pulled[gid_v])
		if q_raw > 0:
			var gid_s: String = String(gid_v)
			_pending_construction_consumed_raw[gid_s] = int(_pending_construction_consumed_raw.get(gid_s, 0)) + q_raw
	var events: Array = res.get("accounting_events", [])
	var acc_res: Dictionary = _consume_accounting_if_enabled(events)
	if not acc_res.get("ok", false):
		return acc_res
	return res


func supply_construction_project_from_warehouse(
		project_id: String,
		warehouse: Warehouse,
		good_id: String,
		qty_raw: Variant) -> Dictionary:
	Int128Math.clear_error()
	if _construction_manager == null:
		return _fail_dict(ERR_RUNTIME)
	if warehouse == null or warehouse.city_id != _city_id:
		return _fail_dict(ERR_VALUE)
	if typeof(qty_raw) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	var q_i: int = int(qty_raw)
	if q_i <= 0:
		return _fail_dict(ERR_VALUE)

	var cm: Construction = _construction_manager as Construction
	var proj: Dictionary = cm.get_project(project_id)
	if proj.is_empty():
		return _fail_from_state()
	if String(proj["status"]) != Construction.STATUS_GATHERING_MATERIALS:
		return _fail_dict(ERR_VALUE)
	var p_owner: Array = proj["owner_account"] as Array
	var p_otype: String = String(p_owner[ACCT_TYPE_POS])
	if warehouse.owner_type == Warehouse.OwnerType.PLAYER:
		if p_otype != ACCT_PLAYER_STR or String(p_owner[1]) != warehouse.owner_id:
			return _fail_dict(ERR_VALUE)
	elif warehouse.owner_type == Warehouse.OwnerType.TRADER:
		if p_otype != ACCT_TRADER_STR or String(p_owner[1]) != warehouse.owner_id:
			return _fail_dict(ERR_VALUE)
	elif CITY_SIDE_OWNER_TYPES.find(p_otype) < 0:
		return _fail_dict(ERR_VALUE)

	var shortfall: int = Construction.project_shortfall_of(proj, good_id)
	if shortfall <= 0 or q_i > shortfall:
		return _fail_dict(ERR_VALUE)
	if warehouse.quantity_of(good_id) < q_i:
		return _fail_dict(Warehouse.ERR_INSUFFICIENT_STOCK)

	var apply_res: Dictionary = cm.apply_direct_material_supply(project_id, good_id, q_i, _buy_order_book)
	if not apply_res.get("ok", false):
		return apply_res
	var w_res: Array = warehouse.withdraw_with_accounting(good_id, q_i)
	if w_res.is_empty():
		return _fail_from_state()
	var total_cost_raw: int = int(w_res[0])
	var acct_cost_raw: int = int(w_res[1])
	record_pending_construction_consumed(good_id, q_i)

	var evs: Array = []
	if acct_cost_raw > 0:
		evs.append({
			"kind": Accounting.EVENT_CONSTRUCTION_MATERIAL_PULL,
			"owner_account": _copy_acct(p_owner),
			"material_cost_raw": acct_cost_raw,
			"is_housing_construction": String(proj["kind"]) == Construction.KIND_HOUSING,
		})
	var acc_res: Dictionary = _consume_accounting_if_enabled(evs)
	if not acc_res.get("ok", false):
		return acc_res
	return {
		"ok": true,
		"project": apply_res["project"],
		"supplied_qty_raw": q_i,
		"total_cost_raw": total_cost_raw,
		"accounting_cost_raw": acct_cost_raw,
		"reduced_buy_order_qty_raw": int(apply_res.get("reduced_buy_order_qty_raw", 0)),
		"buy_order_id": String(apply_res.get("buy_order_id", "")),
		"material_completed": bool(apply_res.get("material_completed", false)),
		"accounting_events": evs,
	}


func supply_construction_project_from_fleet(
		project_id: String,
		fleet: Object,
		good_id: String,
		qty_raw: Variant,
		current_tick: int = 0) -> Dictionary:
	Int128Math.clear_error()
	if _construction_manager == null:
		return _fail_dict(ERR_RUNTIME)
	if fleet == null:
		return _fail_dict(ERR_VALUE)
	if String(fleet.get("status")) != "docked" or fleet.get("current_port_id") == null:
		return _fail_dict("FleetNotDockedError")
	if String(fleet.get("current_port_id")) != _city_id:
		return _fail_dict("FleetNotDockedAtPortError")
	if bool(fleet.call("is_repairing", current_tick)):
		return _fail_dict("FleetRepairInProgressError")
	if typeof(qty_raw) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	var q_i: int = int(qty_raw)
	if q_i <= 0:
		return _fail_dict(ERR_VALUE)

	var cm: Construction = _construction_manager as Construction
	var proj: Dictionary = cm.get_project(project_id)
	if proj.is_empty():
		return _fail_from_state()
	if String(proj["status"]) != Construction.STATUS_GATHERING_MATERIALS:
		return _fail_dict(ERR_VALUE)
	var f_owner: Array = _normalize_acct_ref(fleet.get("owner_account_ref"), _ledger)
	var p_owner: Array = proj["owner_account"] as Array
	if f_owner.is_empty() or _acct_key_str(f_owner) != _acct_key_str(p_owner):
		return _fail_dict("FleetOwnershipError")

	var shortfall: int = Construction.project_shortfall_of(proj, good_id)
	if shortfall <= 0 or q_i > shortfall:
		return _fail_dict(ERR_VALUE)
	var ch: Object = fleet.get("cargo_hold") as Object
	if ch == null or int(ch.call("quantity_of", good_id)) < q_i:
		return _fail_dict(Warehouse.ERR_INSUFFICIENT_STOCK)

	var apply_res: Dictionary = cm.apply_direct_material_supply(project_id, good_id, q_i, _buy_order_book)
	if not apply_res.get("ok", false):
		return apply_res
	var w_res: Array = ch.call("withdraw_with_ex_tax", good_id, q_i) as Array
	if w_res.is_empty():
		return _fail_from_state()
	var total_cost_raw: int = int(w_res[0])
	var ex_tax_cost_raw: int = int(w_res[1])
	record_pending_construction_consumed(good_id, q_i)

	var evs: Array = []
	if ex_tax_cost_raw > 0:
		evs.append({
			"kind": Accounting.EVENT_CONSTRUCTION_MATERIAL_PULL,
			"owner_account": _copy_acct(p_owner),
			"material_cost_raw": ex_tax_cost_raw,
			"is_housing_construction": String(proj["kind"]) == Construction.KIND_HOUSING,
		})
	var acc_res: Dictionary = _consume_accounting_if_enabled(evs)
	if not acc_res.get("ok", false):
		return acc_res
	return {
		"ok": true,
		"project": apply_res["project"],
		"supplied_qty_raw": q_i,
		"total_cost_raw": total_cost_raw,
		"accounting_cost_raw": ex_tax_cost_raw,
		"reduced_buy_order_qty_raw": int(apply_res.get("reduced_buy_order_qty_raw", 0)),
		"buy_order_id": String(apply_res.get("buy_order_id", "")),
		"material_completed": bool(apply_res.get("material_completed", false)),
		"accounting_events": evs,
	}


static func _on_construction_delivery_static(project_id: String, good_id: String, qty_raw: int, bag: Dictionary) -> Dictionary:
	var pg_v: Variant = bag.get("pg", null)
	if pg_v != null and bool((pg_v as Object).call("on_construction_delivery", String(bag.get("city_id", "")), project_id, good_id, qty_raw)):
		var consumed_pg: Dictionary = bag["consumed"] as Dictionary
		consumed_pg[good_id] = int(consumed_pg.get(good_id, 0)) + qty_raw
		return {}
	var cm_v: Variant = bag.get("cm", null)
	if cm_v != null and (cm_v as Construction).has_project(project_id):
		var res: Dictionary = (cm_v as Construction).receive_buy_order_delivery(project_id, good_id, qty_raw)
		if not res.get("ok", false):
			return res
	else:
		var pp_cb: Callable = bag.get("pp_cb", Callable())
		if pp_cb.is_valid():
			var pp_res: Variant = pp_cb.call(project_id, good_id, qty_raw)
			if Int128Math.last_error != "":
				return {}
			if pp_res is Dictionary and not bool((pp_res as Dictionary).get("ok", true)):
				Int128Math._fail(String((pp_res as Dictionary).get("error", ERR_VALUE)))
				return pp_res as Dictionary
		elif cm_v != null:
			var fallback_res: Dictionary = (cm_v as Construction).receive_buy_order_delivery(project_id, good_id, qty_raw)
			if not fallback_res.get("ok", false):
				return fallback_res
		else:
			Int128Math._fail(ERR_KEY)
			return {"ok": false, "error": ERR_KEY}
	var consumed: Dictionary = bag["consumed"] as Dictionary
	consumed[good_id] = int(consumed.get(good_id, 0)) + qty_raw
	return {}


static func _on_shipbuilding_delivery_static(order_id: String, good_id: String, qty_raw: int, gross_amount_raw: int, bag: Dictionary) -> Dictionary:
	var cb: Callable = bag["cb"]
	var res: Variant = cb.call(order_id, good_id, qty_raw, gross_amount_raw)
	if Int128Math.last_error != "":
		return {}
	var consumed: Dictionary = bag["sb_consumed"] as Dictionary
	consumed[good_id] = int(consumed.get(good_id, 0)) + qty_raw
	if res is Dictionary:
		return res as Dictionary
	return {}


func deliver_fleet_to_buy_order(
		fleet: Variant,
		order_id: String,
		qty_raw: int,
		round_index: int = UNSET_ROUND_SENTINEL) -> Dictionary:
	Int128Math.clear_error()
	var resolved_round: int = _current_round + DAY_STEP_INCREMENT if round_index < 0 else round_index
	var c_cb: Callable = Callable()
	if _construction_manager != null or _port_project_delivery_callback.is_valid() or _polity_governance != null:
		c_cb = Callable(get_script(), "_on_construction_delivery_static").bind({
			"pg": _polity_governance,
			"city_id": _city_id,
			"cm": _construction_manager,
			"pp_cb": _port_project_delivery_callback,
			"consumed": _pending_construction_consumed_raw,
		})
	var s_cb: Callable = Callable()
	if _shipbuilding_delivery_callback.is_valid():
		s_cb = Callable(get_script(), "_on_shipbuilding_delivery_static").bind({
			"cb": _shipbuilding_delivery_callback,
			"sb_consumed": _pending_shipbuilding_consumed_raw,
		})
	var op_cb: Callable = Callable()
	if _official_procurement_engine != null:
		op_cb = Callable(get_script(), "_on_official_procurement_delivery_static").bind({
			"op": _official_procurement_engine,
			"op_consumed": _pending_official_procurement_consumed_raw,
		})
	var res: Dictionary = _buy_order_book.execute_fleet_delivery_to_order(
		order_id,
		fleet,
		_market,
		resolved_round,
		qty_raw,
		_all_warehouses_map(),
		c_cb,
		s_cb,
		op_cb
	)
	if res.is_empty():
		return _fail_from_state()
	var events: Array = res.get("accounting_events", [])
	var acc_res: Dictionary = _consume_accounting_if_enabled(events)
	if not acc_res.get("ok", false):
		return acc_res
	res["ok"] = true
	return res


func deliver_fleet_to_buy_orders(
		fleet: Variant,
		good_id: String,
		max_quantity_raw: int,
		round_index: int = UNSET_ROUND_SENTINEL) -> Dictionary:
	Int128Math.clear_error()
	var resolved_round: int = _current_round + DAY_STEP_INCREMENT if round_index < 0 else round_index
	var c_cb: Callable = Callable()
	if _construction_manager != null or _port_project_delivery_callback.is_valid() or _polity_governance != null:
		c_cb = Callable(get_script(), "_on_construction_delivery_static").bind({
			"pg": _polity_governance,
			"city_id": _city_id,
			"cm": _construction_manager,
			"pp_cb": _port_project_delivery_callback,
			"consumed": _pending_construction_consumed_raw,
		})
	var s_cb: Callable = Callable()
	if _shipbuilding_delivery_callback.is_valid():
		s_cb = Callable(get_script(), "_on_shipbuilding_delivery_static").bind({
			"cb": _shipbuilding_delivery_callback,
			"sb_consumed": _pending_shipbuilding_consumed_raw,
		})
	var op_cb: Callable = Callable()
	if _official_procurement_engine != null:
		op_cb = Callable(get_script(), "_on_official_procurement_delivery_static").bind({
			"op": _official_procurement_engine,
			"op_consumed": _pending_official_procurement_consumed_raw,
		})
	var res: Dictionary = _buy_order_book.execute_fleet_delivery(
		fleet,
		_market,
		resolved_round,
		good_id,
		max_quantity_raw,
		_all_warehouses_map(),
		c_cb,
		s_cb,
		op_cb
	)
	if not res.get("ok", false):
		return res
	var events: Array = res.get("accounting_events", [])
	var acc_res: Dictionary = _consume_accounting_if_enabled(events)
	if not acc_res.get("ok", false):
		return acc_res
	return res


func mothball_workshop(workshop_id: String, day: int = UNSET_ROUND_SENTINEL) -> Dictionary:
	Int128Math.clear_error()
	var resolved_day: int = _current_round if day < 0 else day
	var updated_list: Array = []
	var target_ws: Variant = null
	for ws_v in _workshops:
		var ws: WorkshopState = ws_v
		if ws.workshop_id == workshop_id:
			if ws.is_mothballed:
				return _fail_dict(ERR_VALUE)
			var r: Dictionary = ws.with_mothballed(true, resolved_day)
			if not r.get("ok", false):
				return r
			target_ws = r["workshop"]
			updated_list.append(target_ws)
		else:
			updated_list.append(ws)
	if target_ws == null:
		return _fail_dict(ERR_KEY)
	_workshops = _sort_workshops(updated_list)
	_invalidate_workshop_caches()
	return {"ok": true, "workshop": target_ws}


func reopen_workshop(workshop_id: String, day: int = UNSET_ROUND_SENTINEL) -> Dictionary:
	Int128Math.clear_error()
	var resolved_day: int = _current_round if day < 0 else day
	var updated_list: Array = []
	var target_ws: Variant = null
	for ws_v in _workshops:
		var ws: WorkshopState = ws_v
		if ws.workshop_id == workshop_id:
			if not ws.is_mothballed:
				return _fail_dict(ERR_VALUE)
			var r: Dictionary = ws.with_mothballed(false, resolved_day)
			if not r.get("ok", false):
				return r
			target_ws = r["workshop"]
			updated_list.append(target_ws)
		else:
			updated_list.append(ws)
	if target_ws == null:
		return _fail_dict(ERR_KEY)
	_workshops = _sort_workshops(updated_list)
	_invalidate_workshop_caches()
	return {"ok": true, "workshop": target_ws}


func remove_workshop(workshop_id: String) -> Dictionary:
	Int128Math.clear_error()
	var remaining: Array = []
	var removed: WorkshopState = null
	for ws_v in _workshops:
		var ws: WorkshopState = ws_v
		if ws.workshop_id == workshop_id and removed == null:
			removed = ws
		else:
			remaining.append(ws)
	if removed == null:
		return {}
	_workshops = _sort_workshops(remaining)
	_invalidate_workshop_caches()
	_workshop_daily_ebitda_history.erase(workshop_id)
	return {"ok": true, "workshop": removed}


func owner_good_capacity_ratio(owner_account: Variant, good_id: String) -> Array:
	var acct: Array = _normalize_acct_ref(owner_account, _ledger)
	if acct.is_empty():
		return BigFrac.one()
	var ak: String = _acct_key_str(acct)
	var found: bool = false
	var best: Array = BigFrac.zero()
	for ws_v in _workshops:
		var ws: WorkshopState = ws_v
		if _acct_key_str(ws.owner_account) == ak and ws.output_good_id == good_id:
			var r: Array = ws.effective_capacity_ratio()
			if not found or BigFrac.cmp(r, best) > 0:
				best = r
				found = true
	return best if found else BigFrac.one()


func set_owner_good_capacity_ratio(
		owner_account: Variant,
		good_id: String,
		capacity_ratio_v: Variant,
		day: int = UNSET_ROUND_SENTINEL) -> Dictionary:
	Int128Math.clear_error()
	var cap_ratio: Array = _to_big_frac(capacity_ratio_v)
	if cap_ratio.is_empty():
		return _fail_from_state()
	if BigFrac.cmp(cap_ratio, BigFrac.zero()) < 0 or BigFrac.cmp(cap_ratio, BigFrac.one()) > 0:
		return _fail_dict(ERR_VALUE)
	var acct: Array = _normalize_acct_ref(owner_account, _ledger)
	if acct.is_empty():
		return _fail_dict(ERR_VALUE)
	var ak: String = _acct_key_str(acct)
	var resolved_day: int = _current_round if day < 0 else day
	var updated_list: Array = []
	var changed: Array = []
	var found: bool = false
	for ws_v in _workshops:
		var ws: WorkshopState = ws_v
		if _acct_key_str(ws.owner_account) == ak and ws.output_good_id == good_id:
			found = true
			var r: Dictionary = ws.with_capacity_ratio(cap_ratio, resolved_day)
			if not r.get("ok", false):
				return r
			var nxt: WorkshopState = r["workshop"]
			updated_list.append(nxt)
			changed.append(nxt)
		else:
			updated_list.append(ws)
	if not found:
		return _fail_dict(ERR_KEY)
	_workshops = _sort_workshops(updated_list)
	_invalidate_workshop_caches()
	return {"ok": true, "workshops": changed}


## 單獨調整指定工坊之產能檔位（不影響同城其他工坊與已封存工坊）。
func set_workshop_capacity_ratio(
		workshop_id: String,
		capacity_ratio_v: Variant,
		day: int = UNSET_ROUND_SENTINEL) -> Dictionary:
	Int128Math.clear_error()
	var cap_ratio: Array = _to_big_frac(capacity_ratio_v)
	if cap_ratio.is_empty():
		return _fail_from_state()
	if BigFrac.cmp(cap_ratio, BigFrac.zero()) < 0 or BigFrac.cmp(cap_ratio, BigFrac.one()) > 0:
		return _fail_dict(ERR_VALUE)
	var resolved_day: int = _current_round if day < 0 else day
	var updated_list: Array = []
	var target_ws: WorkshopState = null
	for ws_v in _workshops:
		var ws: WorkshopState = ws_v
		if ws.workshop_id == workshop_id:
			var r: Dictionary = ws.with_capacity_ratio(cap_ratio, resolved_day)
			if not r.get("ok", false):
				return r
			target_ws = r["workshop"]
			updated_list.append(target_ws)
		else:
			updated_list.append(ws)
	if target_ws == null:
		return _fail_dict(ERR_KEY)
	_workshops = _sort_workshops(updated_list)
	_invalidate_workshop_caches()
	return {"ok": true, "workshop": target_ws}


func _equilibrium_stock_raw_for_price_ratio(good_id: String, max_base_ratio_bf: Array) -> int:
	if _market.price_model == null or not _market.price_model.has_method("clamped_days_knots_big"):
		return -1
	var ref_raw: Variant = _market.pricing_reference_rate.get(good_id, IntFrac.zero())
	var ref_rate: Array = _to_big_frac(ref_raw)
	if ref_rate.is_empty() or BigFrac.sign_of(ref_rate) <= 0:
		return 0
	var prof: Dictionary = _market.price_model.call("profile_of", good_id)
	if prof.is_empty():
		return -1
	var base_px: Array = prof["base_price"]
	if not BigFrac.is_valid(base_px):
		base_px = BigFrac.from_int_frac(base_px)
	var target_px: Array = BigFrac.mul(base_px, max_base_ratio_bf)
	var knots: Array = _market.price_model.call("clamped_days_knots_big", good_id, _market.is_specialty(good_id))
	if knots.is_empty():
		return -1
	var last_pt: Array = knots[knots.size() - 1]
	if BigFrac.cmp(last_pt[1], target_px) > 0:
		return -1
	var d_eq: Array = last_pt[0]
	var first_pt: Array = knots[0]
	if BigFrac.cmp(first_pt[1], target_px) <= 0:
		d_eq = first_pt[0]
	else:
		for idx in range(knots.size() - 1):
			var xa: Array = knots[idx][0]
			var ya: Array = knots[idx][1]
			var xb: Array = knots[idx + 1][0]
			var yb: Array = knots[idx + 1][1]
			if BigFrac.cmp(ya, target_px) >= 0 and BigFrac.cmp(target_px, yb) >= 0:
				if BigFrac.eq(ya, target_px) or BigFrac.eq(ya, yb):
					d_eq = xa
				else:
					d_eq = BigFrac.add(xa, BigFrac.div(
						BigFrac.mul(BigFrac.sub(xb, xa), BigFrac.sub(ya, target_px)),
						BigFrac.sub(ya, yb)))
				break
	var qs_bf: Array = BigFrac.from_int(_market.city_warehouse.qty_scale)
	var eq_bf: Array = BigFrac.mul(BigFrac.mul(d_eq, ref_rate), qs_bf)
	return maxi(0, BigFrac.ceil_int(eq_bf))


func _execute_shipyard_direct_buy_any_account(
		round_index: int,
		buyer_idx: int,
		good_id: String,
		qty_raw: int,
		memo: String,
		accounting_events_out: Array = []) -> int:
	var btype: int = _ledger.account_type_of(buyer_idx)
	if (
		btype == Ledger.AccountType.DOCKYARD
		or btype == Ledger.AccountType.CITY
		or btype == Ledger.AccountType.CITY_TREASURY
		or btype == Ledger.AccountType.PLAYER
	):
		var receipt: Dictionary = _market.execute_shipyard_direct_buy(round_index, buyer_idx, good_id, qty_raw, memo)
		if receipt.is_empty():
			return -1
		for ev_v in receipt.get("accounting_events", []):
			accounting_events_out.append(ev_v)
		var rq: Dictionary = receipt["quote"] as Dictionary
		return int(rq["trade_amount_raw"])
	var stock_before_raw: int = _market.city_warehouse.quantity_of(good_id)
	if qty_raw > stock_before_raw:
		return -1
	var ref_rate: PackedInt64Array = _market.pricing_reference_rate.get(good_id, IntFrac.zero())
	var tv: Array = _market.price_model.call(
		"trade_value_big", good_id,
		stock_before_raw,
		stock_before_raw - qty_raw,
		ref_rate, _market.is_specialty(good_id)
	)
	var trade_amount_raw: int = Pricing.big_frac_to_money_raw(tv, _ledger.money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
	var city_idx: int = _find_acct_idx(_ledger, _city_account)
	if trade_amount_raw > 0 and buyer_idx != city_idx:
		_ledger.transfer(
			round_index,
			Ledger.make_spec(
				Ledger.MoneyFlowCategory.MARKET_TRADE,
				buyer_idx,
				city_idx,
				trade_amount_raw,
				Ledger.ExpenseNature.PASSIVE,
				memo
			)
		)
		if Int128Math.last_error != "":
			Int128Math.take_error()
			return -1
	var wd: Array = _market.city_warehouse.withdraw_with_accounting(good_id, qty_raw)
	if wd.is_empty():
		return -1
	var buyer_ref: Array = [
		Ledger.ACCOUNT_TYPE_VALUES[_ledger.account_type_of(buyer_idx)],
		_ledger.entity_id_of(buyer_idx),
	]
	accounting_events_out.append({
		"kind": Market.EVENT_SHIPYARD_DIRECT_BUY,
		"round": round_index,
		"city_account": _city_account.duplicate(),
		"buyer_account": buyer_ref,
		"trade_amount_raw": trade_amount_raw,
		"city_cogs_raw": int(wd[1]),
	})
	return trade_amount_raw


## 每日掃描本地 CITY_LORD / CITY_TREASURY 之未滿城建／造船收購單。
## 僅當市價 <= base_price * max_base_ratio 時，消化高於均衡庫存之過剩量。
func settle_excess_market_direct_buys(
		day_index: int,
		max_base_ratio_v: Variant = null,
		safety_reserve_raw: int = 0,
		accounting_events_out: Array = []) -> Dictionary:
	if _buy_order_book.is_empty():
		return {}
	if _market.price_model == null or not _market.price_model.has_method("clamped_days_knots_big"):
		return {}
	var ratio_bf: Array = BigFrac.one() if max_base_ratio_v == null else _to_big_frac(max_base_ratio_v)
	if ratio_bf.is_empty() or BigFrac.sign_of(ratio_bf) <= 0:
		return {}
	var c_cb: Callable = Callable()
	if _construction_manager != null or _port_project_delivery_callback.is_valid() or _polity_governance != null:
		c_cb = Callable(get_script(), "_on_construction_delivery_static").bind({
			"pg": _polity_governance,
			"city_id": _city_id,
			"cm": _construction_manager,
			"pp_cb": _port_project_delivery_callback,
			"consumed": _pending_construction_consumed_raw,
		})
	var s_cb: Callable = Callable()
	if _shipbuilding_delivery_callback.is_valid():
		s_cb = Callable(get_script(), "_on_shipbuilding_delivery_static").bind({
			"cb": _shipbuilding_delivery_callback,
			"sb_consumed": _pending_shipbuilding_consumed_raw,
		})
	var qty_scale: int = _market.city_warehouse.qty_scale
	var money_scale: int = _ledger.money_scale
	var city_lord_type_s: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_LORD]
	var city_treas_type_s: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY]
	var bought_by_good: Dictionary = {}

	var orders: Array = _buy_order_book.list_active_orders()
	for ord_v in orders:
		var order: Dictionary = ord_v as Dictionary
		var owner_ref: Array = order["owner_account"]
		var ot_s: String = String(owner_ref[0])
		if ot_s != city_lord_type_s and ot_s != city_treas_type_s:
			continue
		var purpose: String = String(order["purpose"])
		if purpose != BuyOrders.PURPOSE_CONSTRUCTION and purpose != BuyOrders.PURPOSE_SHIPBUILDING:
			continue
		if purpose == BuyOrders.PURPOSE_CONSTRUCTION and not c_cb.is_valid():
			continue
		if purpose == BuyOrders.PURPOSE_SHIPBUILDING and not s_cb.is_valid():
			continue

		var gid: String = String(order["good_id"])
		var prof: Dictionary = _market.price_model.call("profile_of", gid)
		if prof.is_empty():
			continue
		var base_px: Array = prof["base_price"]
		if not BigFrac.is_valid(base_px):
			base_px = BigFrac.from_int_frac(base_px)
		var target_px: Array = BigFrac.mul(base_px, ratio_bf)
		var cur_px_raw: Variant = _market.current_price(gid)
		var cur_px: Array = cur_px_raw as Array if (cur_px_raw is Array and BigFrac.is_valid(cur_px_raw)) else BigFrac.from_int_frac(cur_px_raw)
		if BigFrac.cmp(cur_px, target_px) > 0:
			continue

		var eq_stock_raw: int = _equilibrium_stock_raw_for_price_ratio(gid, ratio_bf)
		if eq_stock_raw < 0:
			continue
		var stock_before_raw: int = _market.city_warehouse.quantity_of(gid)
		var excess_raw: int = stock_before_raw - eq_stock_raw
		if excess_raw <= 0:
			continue
		var max_buy_raw: int = mini(excess_raw, int(order["remaining_qty_raw"]))
		if max_buy_raw <= 0:
			continue

		var b_type: int = Ledger.AccountType.CITY_LORD if ot_s == city_lord_type_s else Ledger.AccountType.CITY_TREASURY
		var buyer_idx: int = _ledger.find_account(b_type, String(owner_ref[1]))
		if buyer_idx < 0:
			continue
		var city_acct_idx: int = _find_acct_idx(_ledger, _city_account)
		if buyer_idx != city_acct_idx:
			var avail_cash_raw: int = _ledger.balance_of(buyer_idx) - maxi(0, safety_reserve_raw)
			if avail_cash_raw <= 0:
				continue
			var ref_rate: PackedInt64Array = _market.pricing_reference_rate.get(gid, IntFrac.zero())
			var is_spec: bool = _market.is_specialty(gid)
			var tv_full: Array = _market.price_model.call(
				"trade_value_big", gid, stock_before_raw,
				stock_before_raw - max_buy_raw,
				ref_rate, is_spec
			)
			var full_cost_raw: int = Pricing.big_frac_to_money_raw(tv_full, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
			if full_cost_raw > avail_cash_raw:
				var lo: int = 1
				var hi: int = max_buy_raw
				var best_r: int = 0
				while lo <= hi:
					var mid: int = lo + ((hi - lo) >> 1)
					var tv: Array = _market.price_model.call(
						"trade_value_big", gid, stock_before_raw,
						stock_before_raw - mid,
						ref_rate, is_spec
					)
					var cost_r: int = Pricing.big_frac_to_money_raw(tv, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
					if cost_r <= avail_cash_raw:
						best_r = mid
						lo = mid + 1
					else:
						hi = mid - 1
				max_buy_raw = best_r
			if max_buy_raw <= 0:
				continue

		var oid: String = String(order["order_id"])
		var memo: String = "excess_direct:%s:%s" % [oid, gid]
		if purpose == BuyOrders.PURPOSE_CONSTRUCTION:
			var is_housing: bool = String(order.get("construction_kind", "")) == "housing"
			var receipt_c: Dictionary = _market.execute_construction_direct_buy(
				day_index, buyer_idx, gid, max_buy_raw, is_housing, memo
			)
			if receipt_c.is_empty():
				continue
			for ev_c in receipt_c.get("accounting_events", []):
				accounting_events_out.append(ev_c)
			_buy_order_book.reduce_order(oid, max_buy_raw)
			c_cb.call(String(order["target_id"]), gid, max_buy_raw)
		else:
			var paid_raw: int = _execute_shipyard_direct_buy_any_account(
				day_index, buyer_idx, gid, max_buy_raw, memo, accounting_events_out
			)
			if paid_raw < 0:
				continue
			_buy_order_book.reduce_order(oid, max_buy_raw)
			s_cb.call(String(order["target_id"]), gid, max_buy_raw, paid_raw)
		bought_by_good[gid] = int(bought_by_good.get(gid, 0)) + max_buy_raw
	return bought_by_good


func update_housing_location_scores(score_updates: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var existing: Dictionary = {}
	for b_v in _housing_buildings:
		existing[(b_v as HousingBuildingSpec).building_id] = true
	for bid_v in score_updates:
		if not existing.has(String(bid_v)):
			return _fail_dict(ERR_KEY)
	var updated: Array = []
	for b_v in _housing_buildings:
		var hb: HousingBuildingSpec = b_v
		if score_updates.has(hb.building_id):
			var r: Dictionary = hb.with_location_score(score_updates[hb.building_id])
			if not r.get("ok", false):
				return r
			updated.append(r["building"])
		else:
			updated.append(hb)
	_housing_buildings = _sort_housing_buildings(updated)
	return {"ok": true, "housing_buildings": _housing_buildings.duplicate()}


# ================================================================ 每日兩段結算迴圈

static func _step4_pull_callback_static(warehouses_by_key: Dictionary, bag: Dictionary) -> Dictionary:
	var cm: Construction = bag["cm"] as Construction
	var res: Dictionary = cm.pull_warehouse_surplus_for_waiting_projects(
		warehouses_by_key,
		bag["daily_consumption"] as Dictionary,
		bag["buy_order_book"] as BuyOrders,
		int(bag["round_index"]),
		bag["ledger"] as Ledger,
		bag["city_account"] as Array,
		bag["locked_prices"] as Dictionary
	)
	if not res.get("ok", false):
		return {}
	var evs: Array = res.get("accounting_events", [])
	var dst: Array = bag["step4_events"] as Array
	dst.append_array(evs)
	return res.get("pulled_by_wh", {})


func _build_land_rent_charges() -> Array:
	if not bool(_config["land_rent_enabled"]):
		return []
	var treas_key: String = _acct_key_str(_municipal_treasury_account)
	var treas_idx: int = _find_acct_idx(_ledger, _municipal_treasury_account)
	if treas_idx < 0:
		Int128Math._fail(ERR_KEY)
		return []

	var owner_refs: Dictionary = {}
	var h_counts_by_owner: Dictionary = {}
	var zone_scores: Dictionary = _config["housing_zone_scores"]
	for hb_v in _housing_buildings:
		var hb: HousingBuildingSpec = hb_v
		var ok: String = _acct_key_str(hb.owner_account)
		if ok == treas_key:
			continue
		owner_refs[ok] = _copy_acct(hb.owner_account)
		var zr: String = resolve_housing_zone_ring(hb, zone_scores)
		if not h_counts_by_owner.has(ok):
			h_counts_by_owner[ok] = {}
		var om: Dictionary = h_counts_by_owner[ok]
		var prev: Array = om.get(zr, [0, 0])
		om[zr] = [int(prev[0]) + 1, int(prev[1]) + hb.beds]

	var w_counts_by_owner: Dictionary = {}
	for ws_v in _workshops:
		var ws: WorkshopState = ws_v
		var ok2: String = _acct_key_str(ws.owner_account)
		if ok2 == treas_key:
			continue
		owner_refs[ok2] = _copy_acct(ws.owner_account)
		if not w_counts_by_owner.has(ok2):
			w_counts_by_owner[ok2] = {}
		var wm: Dictionary = w_counts_by_owner[ok2]
		wm[ws.tier] = int(wm.get(ws.tier, 0)) + 1

	var lr_specs: Array = []
	var m_scale: int = int(_config["money_scale"])
	var std_beds: Variant = _config["housing_standard_beds"]
	var h_lr_map: Dictionary = _config["housing_land_rent_by_zone"]
	var w_lr_map: Dictionary = _config["workshop_land_rent_by_tier"]
	var big_zero: Array = BigFrac.zero()

	for ref in _sorted_acct_refs_by_key(owner_refs):
		var ak: String = _acct_key_str(ref)
		var owner_idx: int = _find_acct_idx(_ledger, ref)
		if owner_idx < 0:
			Int128Math._fail(ERR_KEY)
			return []
		var h_map: Dictionary = h_counts_by_owner.get(ak, {})
		var h_zkeys: Array = h_map.keys()
		h_zkeys.sort()
		var h_lr_mult: Array = _effective_housing_land_rent_multiplier(ref)
		var h_charge_list: Array = []
		for zr in h_zkeys:
			var zr_str: String = String(zr)
			var cnt_beds: Array = h_map[zr_str]
			var b_cnt: int = int(cnt_beds[0])
			var b_beds: int = int(cnt_beds[1])
			var equiv_units: Array = (
				BigFrac.make_ints(b_beds, int(std_beds))
				if std_beds != null and int(std_beds) > 0
				else BigFrac.from_int(b_cnt)
			)
			var unit_rent: Array = BigFrac.mul(h_lr_map.get(zr_str, big_zero), h_lr_mult)
			var zone_charge: int = Pricing.big_frac_to_money_raw(
				BigFrac.mul(equiv_units, unit_rent),
				m_scale,
				FixedPoint.MoneyRounding.CITY_RECEIVES
			)
			if Int128Math.last_error != "":
				return []
			h_charge_list.append([zr_str, zone_charge, b_cnt, b_beds])

		var w_map: Dictionary = w_counts_by_owner.get(ak, {})
		var t_keys: Array = w_map.keys()
		t_keys.sort()
		var w_lr_mult: Array = _effective_workshop_land_rent_multiplier(ref)
		var w_charge_list: Array = []
		for t_lvl_v in t_keys:
			var t_lvl: int = int(t_lvl_v)
			var w_cnt: int = int(w_map[t_lvl])
			var t_rent: Array = BigFrac.mul(w_lr_map.get(t_lvl, big_zero), w_lr_mult)
			var unit_w_charge: int = Pricing.big_frac_to_money_raw(
				t_rent,
				m_scale,
				FixedPoint.MoneyRounding.CITY_RECEIVES
			)
			if Int128Math.last_error != "":
				return []
			w_charge_list.append([t_lvl, unit_w_charge, w_cnt])

		lr_specs.append({
			"owner_account": owner_idx,
			"recipient_account": treas_idx,
			"housing_charges_by_zone": h_charge_list,
			"workshop_charges_by_tier": w_charge_list,
		})
	return lr_specs


## 執行單日步驟 1～8（鎖價 → 貨物/工坊/工地步驟 4 補料/工資租金/地租 → 滿意度 → 人口流動 → 步驟 8 落成）。
func advance_day_steps_1_to_8() -> Dictionary:
	Int128Math.clear_error()
	var track_time: bool = _phase_timings_usec is Dictionary
	var t_stage: int = Time.get_ticks_usec() if track_time else 0

	_current_round += DAY_STEP_INCREMENT
	var round_idx: int = _current_round

	# 1. 結算開始鎖定市價；結算期內價格不動
	var locked_prices: Dictionary = {}
	for gid in _tracked_goods:
		var px: PackedInt64Array = _market.current_price(gid)
		if Int128Math.last_error != "" or px.is_empty():
			return _fail_from_state()
		locked_prices[gid] = px

	# 2. 地段優先住滿分派、步驟 4 工地補料回呼與方案 A 地租規格
	var housing_occ: Array
	var z_scores: Dictionary = _config["housing_zone_scores"]
	if bool(_config["land_rent_enabled"]) or not z_scores.is_empty():
		housing_occ = build_housing_occupancies_with_zones(_ledger, _populations, _housing_buildings, z_scores, true)
	else:
		housing_occ = build_housing_occupancies(_ledger, _populations, _housing_buildings, true)
	if Int128Math.last_error != "":
		return _fail_from_state()

	if track_time:
		var now1: int = Time.get_ticks_usec()
		_add_phase_usec("day_city_lock_and_housing", now1 - t_stage)
		t_stage = now1

	var warehouses_map: Dictionary = _all_warehouses_map()
	var ws_specs: Array = []
	for ws_v in _workshops:
		var spec: Dictionary = (ws_v as WorkshopState).to_settlement_spec(_ledger, warehouses_map)
		if spec.is_empty():
			return _fail_from_state()
		ws_specs.append(spec)

	var step4_events: Array = []
	var pull_cb: Callable = Callable()
	if _construction_manager != null:
		var bag: Dictionary = {
			"cm": _construction_manager,
			"daily_consumption": _market.daily_consumption,
			"buy_order_book": _buy_order_book,
			"round_index": round_idx,
			"ledger": _ledger,
			"city_account": _city_account,
			"locked_prices": locked_prices,
			"step4_events": step4_events,
		}
		pull_cb = Callable(get_script(), "_step4_pull_callback_static").bind(bag)

	var land_rent_charges: Array = _build_land_rent_charges()
	if Int128Math.last_error != "":
		return _fail_from_state()

	var step2_class_demands: Dictionary = _get_resident_class_demands()
	if step2_class_demands.is_empty():
		return _fail_from_state()

	var city_idx: int = _find_acct_idx(_ledger, _city_account)
	var settlement_report: Dictionary = Settlement.run_daily_settlement({
		"round_index": round_idx,
		"city_account": city_idx,
		"city_warehouse": _city_warehouse,
		"warehouses": warehouses_map,
		"ledger": _ledger,
		"locked_market_prices": locked_prices,
		"locked_populations": _populations.duplicate(),
		"per_capita_consumption": _config["per_capita_consumption"],
		"workshops": ws_specs,
		"housing_occupancies": housing_occ,
		"wages_by_class": _config["wages_by_class"],
		"rents_by_class": _config["rents_by_class"],
		"construction_pull_callback": pull_cb,
		"precomputed_class_demands": step2_class_demands,
		"land_rent_charges": land_rent_charges,
	})
	if settlement_report.is_empty() or Int128Math.last_error != "":
		return _fail_from_state()
	var snap_sat: Dictionary = {}
	for rec_v in settlement_report.get("resident_records", []):
		var rec: Dictionary = rec_v
		var rc_k: String = String(rec.get("resident_class", ""))
		var gid_k: String = String(rec.get("good_id", ""))
		if rc_k.is_empty() or gid_k.is_empty():
			continue
		if not snap_sat.has(rc_k):
			snap_sat[rc_k] = {}
		(snap_sat[rc_k] as Dictionary)[gid_k] = bool(rec.get("satisfied", false))
	_last_resident_consumption_satisfied = snap_sat
	_record_rolling_profit_history(locked_prices, settlement_report)
	if _polity_governance != null and bool((_polity_governance as Object).call("enabled")):
		var is_treas_lr: bool = String(_municipal_treasury_account[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY]
		for lr_rec_v in settlement_report.get("land_rent_records", []):
			var lr_rec: Dictionary = lr_rec_v
			var paid_raw: int = int(lr_rec.get("housing_land_rent_raw", 0)) + int(lr_rec.get("workshop_land_rent_raw", 0))
			if paid_raw > 0:
				if is_treas_lr and (_polity_governance as Object).has_method("record_daily_land_rent"):
					(_polity_governance as Object).call("record_daily_land_rent", _city_id, paid_raw)
				(_polity_governance as Object).call("record_contribution", _city_id, lr_rec["owner_account"], paid_raw, "land_rent")

	if _accounting_engine != null:
		var eng: Accounting = _accounting_engine as Accounting
		if not step4_events.is_empty():
			var ce_r: Dictionary = eng.consume_events(step4_events)
			if not ce_r.get("ok", false):
				return ce_r
		if _auto_record_settlement:
			eng.record_city_daily_settlement(_city_id, _city_account, settlement_report, locked_prices)

	if track_time:
		var now2: int = Time.get_ticks_usec()
		_add_phase_usec("day_city_settlement", now2 - t_stage)
		t_stage = now2

	# 3. 依本輪居民供應結果更新階層共用滿意度
	var sat_res: Dictionary = Population.update_class_satisfactions(
		_populations,
		_satisfactions,
		settlement_report["resident_records"],
		_config["necessity_shortage_penalties"],
		_config["consumer_good_bonuses"],
		_config["satisfaction_config"]
	)
	if not sat_res.get("ok", false):
		return sat_res
	var updated_sats: Dictionary = sat_res["satisfactions"]

	# 4. 依更新後滿意度執行 5 步同日人口流動
	var labor_states: Array = []
	for ws_v in _workshops:
		labor_states.append((ws_v as WorkshopState).to_labor_state())
	var pop_res: Dictionary = Population.run_daily_population_flow(
		_populations,
		updated_sats,
		_total_beds,
		labor_states,
		_config["population_flow_config"],
		_remainders
	)
	if not pop_res.get("ok", false):
		return pop_res
	var pop_report: Dictionary = pop_res["report"]

	_populations = (pop_report["populations"] as Dictionary).duplicate()
	_satisfactions = (pop_report["satisfactions"] as Dictionary).duplicate()
	_remainders = pop_report["remainders"]
	var new_workers_map: Dictionary = {}
	for lw_v in (pop_report["workshops"] as Array):
		var lw: Dictionary = lw_v
		new_workers_map[String(lw["workshop_id"])] = int(lw["active_workers"])
	var updated_workshops: Array = []
	var workers_changed: bool = false
	for ws_v in _workshops:
		var ws: WorkshopState = ws_v
		var new_act: int = int(new_workers_map[ws.workshop_id])
		if new_act != ws.active_workers:
			updated_workshops.append(ws.with_active_workers(new_act))
			workers_changed = true
		else:
			updated_workshops.append(ws)
	if workers_changed:
		_workshops = updated_workshops
		_invalidate_workshop_caches()

	if track_time:
		var now3: int = Time.get_ticks_usec()
		_add_phase_usec("day_city_pop_and_labor", now3 - t_stage)
		t_stage = now3

	# 5. 步驟 8：在建工地工期倒數與完工落成啟用
	var completed_ids: Array = []
	if _construction_manager != null:
		var cm: Construction = _construction_manager as Construction
		var adv_res: Dictionary = cm.advance_building_day(round_idx)
		if not adv_res.get("ok", false):
			return adv_res
		var completed_projects: Array = adv_res["completed"]
		if not completed_projects.is_empty():
			var houses_mut: Array = _housing_buildings.duplicate()
			var houses_dirty: bool = false
			var workshops_mut: Array = _workshops.duplicate()
			var workshops_dirty: bool = false
			for proj_v in completed_projects:
				var proj: Dictionary = proj_v
				completed_ids.append(String(proj["project_id"]))
				if String(proj["kind"]) == Construction.KIND_HOUSING and proj["housing_spec"] != null:
					var h_spec: Dictionary = proj["housing_spec"]
					var hb_res: Dictionary = make_housing_building_spec({
						"building_id": h_spec["building_id"],
						"owner_account": proj["owner_account"],
						"beds": h_spec["beds"],
						"location_score": h_spec["location_score"],
						"zone_ring": h_spec["zone_ring"],
						"completed_day": round_idx,
					}, _ledger)
					if not hb_res.get("ok", false):
						return hb_res
					houses_mut.append(hb_res["building"])
					houses_dirty = true
				elif String(proj["kind"]) == Construction.KIND_WORKSHOP and proj["workshop_spec"] != null:
					var w_spec: Dictionary = proj["workshop_spec"]
					var owner_ratio: Array = owner_good_capacity_ratio(proj["owner_account"], String(w_spec["output_good_id"]))
					var ws_new_res: Dictionary = make_workshop_state({
						"workshop_id": w_spec["workshop_id"],
						"owner_account": proj["owner_account"],
						"warehouse_id": w_spec["warehouse_id"],
						"worker_class": w_spec["worker_class"],
						"active_workers": 0,
						"max_workers": w_spec["max_workers"],
						"is_mothballed": BigFrac.is_zero(owner_ratio),
						"output_good_id": w_spec["output_good_id"],
						"full_output_qty_raw": w_spec["full_output_qty_raw"],
						"full_input_demands": w_spec["full_input_demands"],
						"completed_day": round_idx,
						"capacity_ratio": owner_ratio,
						"recipe_id": w_spec["recipe_id"],
						"tier": w_spec["tier"],
					}, _ledger)
					if not ws_new_res.get("ok", false):
						return ws_new_res
					workshops_mut.append(ws_new_res["workshop"])
					workshops_dirty = true
			if houses_dirty:
				_housing_buildings = _sort_housing_buildings(houses_mut)
				var new_tot_beds: int = 0
				for hb_v2 in _housing_buildings:
					new_tot_beds += (hb_v2 as HousingBuildingSpec).beds
				_total_beds = new_tot_beds
			if workshops_dirty:
				_workshops = _sort_workshops(workshops_mut)
				_invalidate_workshop_caches()

	# 暫行刷新步驟 8 後之消耗與參考規模
	var prov_cons: Dictionary
	var prov_ref: Dictionary
	if (not _consumption_and_ref_dirty
		and _cached_daily_consumption != null
		and _cached_pricing_reference_rate != null
		and _cached_consumption_workshops_version == _workshops_version
		and _cached_consumption_populations == _populations):
		prov_cons = _cached_daily_consumption as Dictionary
		prov_ref = _cached_pricing_reference_rate as Dictionary
	else:
		var cr: Array = _compute_current_consumption_and_pricing_ref()
		if cr.is_empty():
			return _fail_from_state()
		prov_cons = cr[0]
		prov_ref = cr[1]
		_cached_daily_consumption = prov_cons
		_cached_pricing_reference_rate = prov_ref
		_cached_consumption_populations = _populations.duplicate()
		_cached_consumption_workshops_version = _workshops_version
		_consumption_and_ref_dirty = false
	_market.update_daily_consumption(prov_cons, prov_ref)

	if track_time:
		_add_phase_usec("day_city_construction_finish", Time.get_ticks_usec() - t_stage)

	return {
		"ok": true,
		"round_index": round_idx,
		"locked_prices": locked_prices,
		"settlement": settlement_report,
		"population_flow": pop_report,
		"completed_project_ids": completed_ids,
		"accounting_events": step4_events,
	}


## 步驟 10：於步驟 9 完成後依 Step 8→10 異動標記決定是否重算消耗參考，每日刷新開盤價並檢核守恆。
func finalize_day_step_10(pre_step9: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var track_time: bool = _phase_timings_usec is Dictionary
	var t_stage: int = Time.get_ticks_usec() if track_time else 0

	var round_idx: int = int(pre_step9["round_index"])
	var new_cons: Dictionary
	var new_ref: Dictionary
	var recomputed: bool = false
	if (not _consumption_and_ref_dirty
		and _cached_daily_consumption != null
		and _cached_pricing_reference_rate != null
		and _cached_consumption_workshops_version == _workshops_version
		and _cached_consumption_populations == _populations):
		new_cons = _cached_daily_consumption as Dictionary
		new_ref = _cached_pricing_reference_rate as Dictionary
	else:
		var cr: Array = _compute_current_consumption_and_pricing_ref()
		if cr.is_empty():
			return _fail_from_state()
		new_cons = cr[0]
		new_ref = cr[1]
		_cached_daily_consumption = new_cons
		_cached_pricing_reference_rate = new_ref
		_cached_consumption_populations = _populations.duplicate()
		_cached_consumption_workshops_version = _workshops_version
		_consumption_and_ref_dirty = false
		recomputed = true
	_market.update_daily_consumption(new_cons, new_ref)

	var post_prices: Dictionary = {}
	var post_bands: Dictionary = {}
	for gid in _tracked_goods:
		var px: PackedInt64Array = _market.current_price(gid)
		var bnd: int = _market.current_band(gid)
		if Int128Math.last_error != "" or px.is_empty() or bnd < 0:
			return _fail_from_state()
		post_prices[gid] = px
		post_bands[gid] = bnd

	if track_time:
		var now_p: int = Time.get_ticks_usec()
		_add_phase_usec("day_city_step10_pricing", now_p - t_stage)
		t_stage = now_p

	if not _ledger.assert_conservation(round_idx) or not _ledger.assert_conservation():
		return _fail_from_state()

	if track_time:
		_add_phase_usec("day_city_step10_ledger_verify", Time.get_ticks_usec() - t_stage)

	return {
		"ok": true,
		"round_index": round_idx,
		"locked_prices": pre_step9["locked_prices"],
		"settlement": pre_step9["settlement"],
		"population_flow": pre_step9["population_flow"],
		"new_daily_consumption": new_cons,
		"new_pricing_reference_rate": new_ref,
		"post_settlement_prices": post_prices,
		"post_settlement_bands": post_bands,
		"completed_project_ids": pre_step9["completed_project_ids"],
		"recomputed_consumption": recomputed,
		"accounting_events": pre_step9.get("accounting_events", []),
	}


## 單日完整結算（步驟 1～8 → 步驟 10）。
func advance_day() -> Dictionary:
	var pre: Dictionary = advance_day_steps_1_to_8()
	if not pre.get("ok", false):
		return pre
	return finalize_day_step_10(pre)


func export_save_state() -> Dictionary:
	var hb_out: Array = []
	for hb_v in _housing_buildings:
		hb_out.append((hb_v as HousingBuildingSpec).export_save_state())
	var ws_out: Array = []
	for ws_v in _workshops:
		ws_out.append((ws_v as WorkshopState).export_save_state())
	return {
		"city_id": _city_id,
		"current_round": _current_round,
		"populations": _populations.duplicate(true),
		"satisfactions": _satisfactions.duplicate(true),
		"remainders": _remainders.duplicate(true),
		"total_beds": _total_beds,
		"housing_buildings": hb_out,
		"workshops": ws_out,
		"pending_construction_consumed_raw": _pending_construction_consumed_raw.duplicate(true),
		"pending_shipbuilding_consumed_raw": _pending_shipbuilding_consumed_raw.duplicate(true),
		"pending_official_procurement_consumed_raw": _pending_official_procurement_consumed_raw.duplicate(true),
		"auto_record_settlement": _auto_record_settlement,
		"warehouse_registry": _warehouse_registry.export_save_state(),
		"market": _market.export_save_state(),
		"buy_order_book": _buy_order_book.export_save_state(),
		"construction_manager": _construction_manager.export_save_state() if _construction_manager != null else null,
		"housing_zone_quota_fallback": _housing_zone_quota.export_save_state() if (_construction_manager == null and _housing_zone_quota != null) else null,
		"governor_account": governor_account(),
		"governor_self_land_rent_mult": _governor_self_land_rent_mult.duplicate(true),
		"non_governor_workshop_land_rent_mult": _non_governor_workshop_land_rent_mult.duplicate(true),
		"workshop_daily_ebitda_history": _workshop_daily_ebitda_history.duplicate(true),
		"housing_daily_noi_history": _housing_daily_noi_history.duplicate(true),
	}


func restore_save_state(st: Dictionary) -> Dictionary:
	if String(st.get("city_id", "")) != _city_id:
		return {"ok": false, "error": "SingleCitySimulation city_id 不符"}
	_current_round = int(st["current_round"])
	_populations = (st["populations"] as Dictionary).duplicate(true)
	_satisfactions = (st["satisfactions"] as Dictionary).duplicate(true)
	_remainders = (st["remainders"] as Dictionary).duplicate(true)
	_total_beds = int(st["total_beds"])

	var hb_new: Array = []
	for hbd_v in st["housing_buildings"]:
		hb_new.append(HousingBuildingSpec.restore_save_state(hbd_v as Dictionary))
	_housing_buildings = hb_new

	var ws_new: Array = []
	for wsd_v in st["workshops"]:
		ws_new.append(WorkshopState.restore_save_state(wsd_v as Dictionary))
	_workshops = ws_new

	_pending_construction_consumed_raw = (st["pending_construction_consumed_raw"] as Dictionary).duplicate(true)
	_pending_shipbuilding_consumed_raw = (st["pending_shipbuilding_consumed_raw"] as Dictionary).duplicate(true)
	_pending_official_procurement_consumed_raw = (st.get("pending_official_procurement_consumed_raw", {}) as Dictionary).duplicate(true)
	_auto_record_settlement = bool(st["auto_record_settlement"])

	var wh_reg_in: Variant = st.get("warehouse_registry", null)
	if wh_reg_in is Dictionary:
		var wh_r_res: Dictionary = _warehouse_registry.restore_save_state(wh_reg_in as Dictionary)
		if not bool(wh_r_res.get("ok", false)):
			return wh_r_res

	var c_wh: Warehouse = _warehouse_registry.get_warehouse(Warehouse.OwnerType.CITY, _city_id, _city_id)
	if c_wh == null:
		return {"ok": false, "error": "遺失城市倉庫: %s" % _city_id}
	_city_warehouse = c_wh
	_market.city_warehouse = c_wh

	var m_res: Dictionary = _market.restore_save_state(st["market"] as Dictionary)
	if not bool(m_res.get("ok", false)):
		return m_res
	_config["trade_tax_rate"] = _market.trade_tax_rate.duplicate()

	if st.has("governor_account"):
		var gov_res: Dictionary = set_governor_account(st["governor_account"])
		if not bool(gov_res.get("ok", false)):
			return gov_res
	else:
		_governor_account = null

	if st.has("governor_self_land_rent_mult"):
		var g_self_bf: Array = _to_big_frac(st["governor_self_land_rent_mult"])
		if g_self_bf.is_empty() or not BigFrac.is_valid(g_self_bf) or BigFrac.sign_of(g_self_bf) < 0:
			return {"ok": false, "error": "SingleCitySimulation governor_self_land_rent_mult 無效"}
		_governor_self_land_rent_mult = g_self_bf
	else:
		_governor_self_land_rent_mult = BigFrac.one()

	if st.has("non_governor_workshop_land_rent_mult"):
		var ng_ws_bf: Array = _to_big_frac(st["non_governor_workshop_land_rent_mult"])
		if ng_ws_bf.is_empty() or not BigFrac.is_valid(ng_ws_bf) or BigFrac.sign_of(ng_ws_bf) < 0:
			return {"ok": false, "error": "SingleCitySimulation non_governor_workshop_land_rent_mult 無效"}
		_non_governor_workshop_land_rent_mult = ng_ws_bf
	else:
		_non_governor_workshop_land_rent_mult = BigFrac.one()

	var bo_res: Dictionary = _buy_order_book.restore_save_state(st["buy_order_book"] as Dictionary)
	if not bool(bo_res.get("ok", false)):
		return bo_res
	var cm_v: Variant = st.get("construction_manager", null)
	if cm_v != null and _construction_manager != null:
		var cm_res: Dictionary = (_construction_manager as Construction).restore_save_state(cm_v as Dictionary)
		if not bool(cm_res.get("ok", false)):
			return cm_res
	else:
		var hz_fb: Variant = st.get("housing_zone_quota_fallback", null)
		if hz_fb != null and _housing_zone_quota != null:
			var hz_res: Dictionary = (_housing_zone_quota as Construction.HousingZoneQuota).restore_save_state(hz_fb as Dictionary)
			if not bool(hz_res.get("ok", false)):
				return hz_res

	var ws_hist_in: Dictionary = st.get("workshop_daily_ebitda_history", {})
	var ws_hist_restored: Dictionary = {}
	for wk in ws_hist_in:
		var arr_in: Array = ws_hist_in[wk]
		var arr_out: Array = []
		var start_i: int = maxi(0, arr_in.size() - ROLLING_PROFIT_WINDOW_DAYS)
		for i in range(start_i, arr_in.size()):
			arr_out.append(int(arr_in[i]))
		ws_hist_restored[String(wk)] = arr_out
	_workshop_daily_ebitda_history = ws_hist_restored

	var h_hist_in: Dictionary = st.get("housing_daily_noi_history", {})
	var h_hist_restored: Dictionary = {}
	for hk in h_hist_in:
		var harr_in: Array = h_hist_in[hk]
		var harr_out: Array = []
		var hstart_i: int = maxi(0, harr_in.size() - ROLLING_PROFIT_WINDOW_DAYS)
		for i in range(hstart_i, harr_in.size()):
			harr_out.append(int(harr_in[i]))
		h_hist_restored[String(hk)] = harr_out
	_housing_daily_noi_history = h_hist_restored

	_workshops_version += 1
	_cached_active_daily_production = null
	_cached_active_workshop_counts = null
	_cached_resident_class_demands = null
	_cached_resident_demands_pops = null
	_cached_daily_consumption = null
	_cached_pricing_reference_rate = null
	_cached_consumption_populations = null
	_cached_consumption_workshops_version = -1
	_consumption_and_ref_dirty = true
	return {"ok": true}


# ================================================================ G27BA: 30 日滾動營業利益與原址無損過戶

static func _ceil_div_big(num: PackedInt64Array, den: PackedInt64Array) -> int:
	var one_b: PackedInt64Array = BigInt.from_int(1)
	var adj: PackedInt64Array = BigInt.add(num, BigInt.sub(den, one_b))
	return BigInt.to_int(BigInt.floor_div(adj, den))


static func _mul_qty_price_raw(qty_raw: int, price_v: Variant, m_scale: int, q_scale: int, round_up: bool) -> int:
	if qty_raw <= 0:
		return 0
	var p_num: PackedInt64Array
	var p_den: PackedInt64Array
	if price_v is PackedInt64Array:
		var ip: PackedInt64Array = price_v
		p_num = BigInt.from_int(int(ip[0]))
		p_den = BigInt.from_int(int(ip[1]))
	else:
		var bp: Array = price_v
		p_num = bp[0]
		p_den = bp[1]
	var num: PackedInt64Array = BigInt.mul(
		BigInt.mul(BigInt.from_int(qty_raw), p_num),
		BigInt.from_int(m_scale)
	)
	var den: PackedInt64Array = BigInt.mul(p_den, BigInt.from_int(q_scale))
	if round_up:
		return _ceil_div_big(num, den)
	return BigInt.to_int(BigInt.floor_div(num, den))


static func _round_frac_money_ceil(bf: Array, m_scale: int) -> int:
	var num: PackedInt64Array = BigInt.mul(bf[0], BigInt.from_int(m_scale))
	var den: PackedInt64Array = bf[1]
	return _ceil_div_big(num, den)


static func _push_rolling_window(hist_map: Dictionary, key: String, val_raw: int) -> void:
	if not hist_map.has(key):
		hist_map[key] = [val_raw]
		return
	var arr: Array = hist_map[key]
	arr.append(val_raw)
	if arr.size() > ROLLING_PROFIT_WINDOW_DAYS:
		arr.pop_front()


func compute_housing_daily_noi_by_building() -> Dictionary:
	if _housing_buildings.is_empty():
		return {}
	var m_scale: int = int(_config["money_scale"])
	var m_scale_bf: Array = BigFrac.from_int(m_scale)
	var rents_by_class: Dictionary = _config["rents_by_class"]
	var zone_scores: Dictionary = _config["housing_zone_scores"]
	var std_beds: Variant = _config["housing_standard_beds"]
	var big_zero: Array = BigFrac.zero()

	var remaining_pop: Dictionary = {}
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		remaining_pop[cls] = int(_populations.get(cls, 0))
	var p_idx: int = 0
	var n_cls: int = Settlement.RESIDENT_SUPPLY_PRIORITY.size()

	var per_b_rent_frac: Dictionary = {}
	var by_owner: Dictionary = {}
	for hb_v in _housing_buildings:
		var hb: HousingBuildingSpec = hb_v
		var ok: String = _acct_key_str(hb.owner_account)
		if not by_owner.has(ok):
			by_owner[ok] = []
		(by_owner[ok] as Array).append(hb)
		var avail: int = hb.beds
		var b_frac: Array = big_zero
		while avail > 0 and p_idx < n_cls:
			var cls_cur: int = Settlement.RESIDENT_SUPPLY_PRIORITY[p_idx]
			var rem: int = int(remaining_pop[cls_cur])
			if rem <= 0:
				p_idx += 1
				continue
			var seated: int = mini(rem, avail)
			if seated > 0:
				var rent_rate: Array = rents_by_class[cls_cur]
				b_frac = BigFrac.add(b_frac, BigFrac.mul(BigFrac.from_int(seated), rent_rate))
				remaining_pop[cls_cur] = rem - seated
				avail -= seated
		per_b_rent_frac[hb.building_id] = b_frac

	var rent_by_b: Dictionary = {}
	for ok in by_owner:
		var b_list: Array = by_owner[ok]
		var total_frac: Array = big_zero
		var alloc_rows: Array = []
		var floor_sum: int = 0
		for hb_v in b_list:
			var hb: HousingBuildingSpec = hb_v
			var bf: Array = per_b_rent_frac[hb.building_id]
			total_frac = BigFrac.add(total_frac, bf)
			var scaled: Array = BigFrac.mul(bf, m_scale_bf)
			var f_val: int = BigInt.to_int(BigInt.floor_div(scaled[0], scaled[1]))
			var rem_bf: Array = BigFrac.sub(scaled, BigFrac.from_int(f_val))
			alloc_rows.append([hb.building_id, hb.location_score, f_val, rem_bf])
			floor_sum += f_val
		var owner_rent_raw: int = _round_frac_money_ceil(total_frac, m_scale)
		var extra: int = owner_rent_raw - floor_sum
		var bonus_ids: Dictionary = {}
		if extra > 0 and not alloc_rows.is_empty():
			alloc_rows.sort_custom(func(a: Array, b: Array) -> bool:
				var rc: int = BigFrac.cmp(a[3], b[3])
				if rc != 0:
					return rc > 0
				if int(a[1]) != int(b[1]):
					return int(a[1]) > int(b[1])
				return String(a[0]) < String(b[0])
			)
			for i in range(mini(extra, alloc_rows.size())):
				bonus_ids[String(alloc_rows[i][0])] = true
		for row in alloc_rows:
			var bid: String = String(row[0])
			rent_by_b[bid] = int(row[2]) + (1 if bonus_ids.has(bid) else 0)

	var lr_by_b: Dictionary = {}
	for hb_v in _housing_buildings:
		var hb: HousingBuildingSpec = hb_v
		lr_by_b[hb.building_id] = 0
	if bool(_config["land_rent_enabled"]):
		var treas_key: String = _acct_key_str(_municipal_treasury_account)
		var h_lr_map: Dictionary = _config["housing_land_rent_by_zone"]
		var by_owner_zone: Dictionary = {}
		var oz_meta: Dictionary = {}
		for hb_v in _housing_buildings:
			var hb: HousingBuildingSpec = hb_v
			var ok2: String = _acct_key_str(hb.owner_account)
			if ok2 == treas_key:
				continue
			var zr: String = resolve_housing_zone_ring(hb, zone_scores)
			var ozk: String = "%s|%s" % [ok2, zr]
			if not by_owner_zone.has(ozk):
				by_owner_zone[ozk] = []
				oz_meta[ozk] = [hb.owner_account, zr]
			(by_owner_zone[ozk] as Array).append(hb)
		for ozk in by_owner_zone:
			var b_list2: Array = by_owner_zone[ozk]
			var meta: Array = oz_meta[ozk]
			var lr_owner: Array = meta[0]
			var zr2: String = String(meta[1])
			var lr_mult: Array = _effective_housing_land_rent_multiplier(lr_owner)
			var unit_rent: Array = BigFrac.mul(h_lr_map.get(zr2, big_zero), lr_mult)
			var total_lr_frac: Array = big_zero
			var alloc_lr: Array = []
			var floor_lr_sum: int = 0
			for hb_v in b_list2:
				var hb: HousingBuildingSpec = hb_v
				var equiv_units: Array = BigFrac.make_ints(hb.beds, int(std_beds)) if (std_beds != null and int(std_beds) > 0) else BigFrac.one()
				var bf_lr: Array = BigFrac.mul(equiv_units, unit_rent)
				total_lr_frac = BigFrac.add(total_lr_frac, bf_lr)
				var scaled_lr: Array = BigFrac.mul(bf_lr, m_scale_bf)
				var f_lr: int = BigInt.to_int(BigInt.floor_div(scaled_lr[0], scaled_lr[1]))
				var rem_lr: Array = BigFrac.sub(scaled_lr, BigFrac.from_int(f_lr))
				alloc_lr.append([hb.building_id, hb.location_score, f_lr, rem_lr])
				floor_lr_sum += f_lr
			var zone_charge_raw: int = _round_frac_money_ceil(total_lr_frac, m_scale)
			var extra_lr: int = zone_charge_raw - floor_lr_sum
			var bonus_lr_ids: Dictionary = {}
			if extra_lr > 0 and not alloc_lr.is_empty():
				alloc_lr.sort_custom(func(a: Array, b: Array) -> bool:
					var rc: int = BigFrac.cmp(a[3], b[3])
					if rc != 0:
						return rc > 0
					if int(a[1]) != int(b[1]):
						return int(a[1]) > int(b[1])
					return String(a[0]) < String(b[0])
				)
				for i in range(mini(extra_lr, alloc_lr.size())):
					bonus_lr_ids[String(alloc_lr[i][0])] = true
			for row in alloc_lr:
				var bid2: String = String(row[0])
				lr_by_b[bid2] = int(row[2]) + (1 if bonus_lr_ids.has(bid2) else 0)

	var out: Dictionary = {}
	for hb_v in _housing_buildings:
		var hb: HousingBuildingSpec = hb_v
		out[hb.building_id] = int(rent_by_b.get(hb.building_id, 0)) - int(lr_by_b.get(hb.building_id, 0))
	return out


func _record_rolling_profit_history(locked_prices: Dictionary, settlement_report: Dictionary) -> void:
	var m_scale: int = int(_config["money_scale"])
	var q_scale: int = int(_config["qty_scale"])
	for rec_v in settlement_report.get("workshop_records", []):
		var rec: Dictionary = rec_v
		var ws_id: String = String(rec["workshop_id"])
		var act_raw: int = int(rec["output_quantity"])
		var out_val_raw: int = 0
		if act_raw > 0:
			var out_gid: String = String(rec["output_good_id"])
			out_val_raw = _mul_qty_price_raw(act_raw, locked_prices[out_gid], m_scale, q_scale, false)
		var in_val_raw: int = 0
		for inp_v in rec["inputs_consumed"]:
			var inp_pair: Array = inp_v
			var iq_raw: int = int(inp_pair[1])
			if iq_raw <= 0:
				continue
			var inp_gid: String = String(inp_pair[0])
			in_val_raw += _mul_qty_price_raw(iq_raw, locked_prices[inp_gid], m_scale, q_scale, true)
		var wages_raw: int = int(rec["wages_paid"])
		var ws_lr_raw: int = int(rec["workshop_land_rent_raw"])
		var daily_ebitda_raw: int = out_val_raw - in_val_raw - wages_raw - ws_lr_raw
		_push_rolling_window(_workshop_daily_ebitda_history, ws_id, daily_ebitda_raw)

	var noi_map: Dictionary = compute_housing_daily_noi_by_building()
	for bid_k in noi_map:
		_push_rolling_window(_housing_daily_noi_history, String(bid_k), int(noi_map[bid_k]))


func get_workshop_rolling_ebitda(workshop_id: String) -> Dictionary:
	if not _workshop_daily_ebitda_history.has(workshop_id):
		return {"recorded_days": 0, "sum_profit_raw": 0}
	var arr: Array = _workshop_daily_ebitda_history[workshop_id]
	var total: int = 0
	for v in arr:
		total += int(v)
	return {"recorded_days": arr.size(), "sum_profit_raw": total}


func get_housing_rolling_noi(building_id: String) -> Dictionary:
	if not _housing_daily_noi_history.has(building_id):
		return {"recorded_days": 0, "sum_profit_raw": 0}
	var arr: Array = _housing_daily_noi_history[building_id]
	var total: int = 0
	for v in arr:
		total += int(v)
	return {"recorded_days": arr.size(), "sum_profit_raw": total}


func _validate_owner_warehouse(owner_acct: Array, wh_ref: Array) -> Dictionary:
	var ot_str: String = String(wh_ref[0])
	var w_city: String = String(wh_ref[1])
	var w_owner: String = String(wh_ref[2])
	if w_city != _city_id:
		return {"ok": false, "error": "WarehouseCityMismatch"}
	var ot_int: int = Warehouse.OWNER_TYPE_VALUES.find(ot_str)
	if ot_int < 0:
		return {"ok": false, "error": "InvalidWarehouseOwnerType"}
	if _warehouse_registry.get_warehouse(ot_int, w_city, w_owner) == null:
		return {"ok": false, "error": "WarehouseNotFound"}
	var acct_t: String = String(owner_acct[0])
	var acct_id: String = String(owner_acct[1])
	if acct_t == "player" or acct_t == "trader":
		if ot_str != acct_t or w_owner != acct_id:
			return {"ok": false, "error": "WarehouseOwnerMismatch"}
	elif acct_t == "city" or acct_t == "city_lord":
		if ot_str != "city" or w_owner != _city_id:
			return {"ok": false, "error": "CityWarehouseOwnerMismatch"}
	else:
		return {"ok": false, "error": "UnsupportedWorkshopOwnerType"}
	return {"ok": true}


func transfer_workshop_ownership(
		workshop_id: String,
		new_owner_account: Variant,
		new_warehouse_id: Array,
		acquired_day: int) -> Dictionary:
	if typeof(acquired_day) != TYPE_INT or acquired_day < 0:
		return {"ok": false, "error": ERR_VALUE}
	var owner_acct: Array = _normalize_acct_ref(new_owner_account, _ledger)
	if owner_acct.is_empty():
		return {"ok": false, "error": ERR_VALUE}
	var wh_ref: Array = _normalize_wh_ref(new_warehouse_id)
	if wh_ref.is_empty():
		return {"ok": false, "error": ERR_VALUE}
	var wh_chk: Dictionary = _validate_owner_warehouse(owner_acct, wh_ref)
	if not bool(wh_chk.get("ok", false)):
		return wh_chk
	var found_idx: int = -1
	for i in range(_workshops.size()):
		if (_workshops[i] as WorkshopState).workshop_id == workshop_id:
			found_idx = i
			break
	if found_idx < 0:
		return {"ok": false, "error": ERR_KEY}
	var nxt: WorkshopState = (_workshops[found_idx] as WorkshopState)._clone_base()
	nxt.owner_account = _copy_acct(owner_acct)
	nxt.warehouse_id = [String(wh_ref[0]), String(wh_ref[1]), String(wh_ref[2])]
	nxt.last_acquired_day = acquired_day
	_workshops[found_idx] = nxt
	_invalidate_workshop_caches()
	return {"ok": true, "workshop": nxt}


func transfer_housing_ownership(
		building_id: String,
		new_owner_account: Variant,
		acquired_day: int) -> Dictionary:
	if typeof(acquired_day) != TYPE_INT or acquired_day < 0:
		return {"ok": false, "error": ERR_VALUE}
	var owner_acct: Array = _normalize_acct_ref(new_owner_account, _ledger)
	if owner_acct.is_empty():
		return {"ok": false, "error": ERR_VALUE}
	if HOUSING_OWNER_ALLOWED_TYPES.find(String(owner_acct[ACCT_TYPE_POS])) < 0:
		return {"ok": false, "error": ERR_VALUE}
	var found_idx: int = -1
	for i in range(_housing_buildings.size()):
		if (_housing_buildings[i] as HousingBuildingSpec).building_id == building_id:
			found_idx = i
			break
	if found_idx < 0:
		return {"ok": false, "error": ERR_KEY}
	var old_hb: HousingBuildingSpec = _housing_buildings[found_idx]
	var nxt := HousingBuildingSpec.new()
	nxt.building_id = old_hb.building_id
	nxt.owner_account = _copy_acct(owner_acct)
	nxt.beds = old_hb.beds
	nxt.location_score = old_hb.location_score
	nxt.zone_ring = old_hb.zone_ring
	nxt.completed_day = old_hb.completed_day
	nxt.last_acquired_day = acquired_day
	_housing_buildings[found_idx] = nxt
	return {"ok": true, "building": nxt}
