extends RefCounted
## 三圈住宅土地配額與兩階段建築施工系統（住宅＋郊區工坊，1:1 移植 Python src/silver_sim/construction.py）。
##
## 規格來源：
##   - docs/design/economy_v15.md §2（城內三圈住宅地段、城市與玩家共用配額）
##   - docs/design/economy_v15.md §3.2（步驟 4 自倉補料＋安全底倉、步驟 8 工期倒數與落成）
##   - docs/design/economy_v15.md §4.1-4.2（CONSTRUCTION_COST、城主／城市錢包安全線閘門、四帳步驟 4 鎖價免稅補料）
##   - 100% 零 float、無狀態回傳 accounting_events、無循環 preload。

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
const BuyOrders = preload("res://core/economy/buy_orders.gd")

## 錯誤識別常數（與 Python 例外類別名稱 1:1 對齊）。
const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"
const ERR_INSUFFICIENT_FUNDS: String = "InsufficientFundsError"

## 城內三圈住宅地段圈層（來源：construction.py L48-53 / economy_v15.md §2 規格已定）。
const RING_INNER_CORE: String = "inner_core"
const RING_CITY_OUTER: String = "city_outer"
const RING_SUBURB: String = "suburb"
const RING_VALUES: PackedStringArray = [RING_INNER_CORE, RING_CITY_OUTER, RING_SUBURB]

## 在建工程類型（來源：construction.py L176-180 規格已定）。
const KIND_HOUSING: String = "housing"
const KIND_WORKSHOP: String = "workshop"

## 兩階段建造狀態（來源：construction.py L183-188 規格已定）。
const STATUS_GATHERING_MATERIALS: String = "gathering_materials"
const STATUS_BUILDING: String = "building"
const STATUS_COMPLETED: String = "completed"

## 無狀態會計事件名稱常數（來源：accounting.py / construction.py L626, L687, L1024, L1033 規格已定）。
const EVENT_CONSTRUCTION_CASH: String = "record_construction_cash"
const EVENT_CONSTRUCTION_MATERIAL_PULL: String = "record_construction_material_pull"
const EVENT_CONSTRUCTION_DIRECT_BUY: String = "record_construction_direct_material_buy"

## 允許施工帳戶群組常數（來源：construction.py L40-45, L475, L590, L657 規格已定）。
const CITY_SIDE_ACCOUNT_TYPES: PackedStringArray = ["city", "city_lord", "city_treasury"]
const DIRECT_BUY_ACCOUNT_TYPES: PackedStringArray = ["city_lord", "city_treasury"]
const WALLET_GATE_ACCOUNT_TYPES: PackedStringArray = ["city", "city_lord"]
const ALLOWED_OWNER_TYPES: PackedStringArray = ["city", "city_lord", "city_treasury", "player", "trader"]

## 編號前綴、寬度、分類帳備忘錄與預設參數邊界常數（來源：construction.py L197-202, L571, L622, L680, L1020 規格已定）。
const PROJECT_ID_PREFIX: String = "proj_"
const PROJECT_ID_PAD_WIDTH: int = 6
const HOUSE_ID_PREFIX: String = "house_"
const WORKSHOP_ID_PREFIX: String = "ws_"
const MEMO_CONSTRUCTION: String = "construction:"
const MEMO_CONSTRUCTION_DIRECT: String = "construction_direct:"
const MEMO_CONSTRUCTION_STEP4: String = "construction_step4:"
const MEMO_SEP: String = ":"
const FIRST_SEQ: int = 1
const MIN_SCALE: int = 1
const MIN_BEDS: int = 1
const MIN_BUILD_DAYS: int = 1
const MIN_MAX_WORKERS: int = 1
const MIN_TIER: int = 1
const DEFAULT_HOUSING_PRIORITY_RANK: int = 0
const DEFAULT_WORKSHOP_PRIORITY_RANK: int = 1
const DEFAULT_WALLET_GATE_ENABLED: bool = false
const KIND_SORT_HOUSING: int = 0
const KIND_SORT_WORKSHOP: int = 1

## 帳戶與分數對欄位索引。
const ACCT_TYPE_POS: int = 0
const ACCT_ENTITY_POS: int = 1
const ACCT_PAIR_SIZE: int = 2
const NUM: int = 0
const DEN: int = 1


static func _to_big_frac(v: Variant) -> Array:
	if v is Array and BigFrac.is_valid(v):
		return BigFrac.make((v as Array)[NUM], (v as Array)[DEN])
	return BigFrac.from_variant(v)


static func _copy_acct_ref(acct: Array) -> Array:
	return [String(acct[ACCT_TYPE_POS]), String(acct[ACCT_ENTITY_POS])]


static func _acct_ref_valid(acct: Variant) -> bool:
	if not (acct is Array):
		return false
	var arr: Array = acct
	if arr.size() != ACCT_PAIR_SIZE:
		return false
	return typeof(arr[ACCT_TYPE_POS]) == TYPE_STRING and typeof(arr[ACCT_ENTITY_POS]) == TYPE_STRING


static func is_city_side_account(acct: Array) -> bool:
	return CITY_SIDE_ACCOUNT_TYPES.find(String(acct[ACCT_TYPE_POS])) >= 0


static func _fail_dict(kind: String) -> Dictionary:
	Int128Math._fail(kind)
	return {"ok": false, "error": kind}


static func _fail_state() -> Dictionary:
	var e: String = Int128Math.take_error()
	return {"ok": false, "error": e if e != "" else ERR_VALUE}


# ================================================================ HousingZoneQuota

## 單一城市住宅三圈可建床位配額管理器（城市與玩家共用同一套配額）。
class HousingZoneQuota extends RefCounted:
	var is_valid: bool = true
	var _scores: Dictionary = {}
	var _inner_capacity: int = 0
	var _outer_capacity: int = 0
	var _used: Dictionary = {}

	func _init(
			p_inner_core_score: Variant,
			p_city_outer_score: Variant,
			p_suburb_score: Variant,
			p_inner_core_bed_capacity: Variant,
			p_city_outer_bed_capacity: Variant,
			p_initial_inner_used_beds: Variant = 0,
			p_initial_outer_used_beds: Variant = 0,
			p_initial_suburb_used_beds: Variant = 0) -> void:
		for val in [
			p_inner_core_score, p_city_outer_score, p_suburb_score,
			p_inner_core_bed_capacity, p_city_outer_bed_capacity,
			p_initial_inner_used_beds, p_initial_outer_used_beds, p_initial_suburb_used_beds,
		]:
			if typeof(val) != TYPE_INT:
				is_valid = false
				Int128Math._fail(ERR_TYPE)
				return
		var inner_sc: int = p_inner_core_score
		var outer_sc: int = p_city_outer_score
		var sub_sc: int = p_suburb_score
		var inner_cap: int = p_inner_core_bed_capacity
		var outer_cap: int = p_city_outer_bed_capacity
		var inner_u: int = p_initial_inner_used_beds
		var outer_u: int = p_initial_outer_used_beds
		var sub_u: int = p_initial_suburb_used_beds

		if not (inner_sc > outer_sc and outer_sc > sub_sc and sub_sc >= 0):
			is_valid = false
			Int128Math._fail(ERR_VALUE)
			return
		if inner_cap < 0 or outer_cap < 0:
			is_valid = false
			Int128Math._fail(ERR_VALUE)
			return
		if inner_u < 0 or outer_u < 0 or sub_u < 0:
			is_valid = false
			Int128Math._fail(ERR_VALUE)
			return
		if inner_u > inner_cap or outer_u > outer_cap:
			is_valid = false
			Int128Math._fail(ERR_VALUE)
			return

		_scores = {
			RING_INNER_CORE: inner_sc,
			RING_CITY_OUTER: outer_sc,
			RING_SUBURB: sub_sc,
		}
		_inner_capacity = inner_cap
		_outer_capacity = outer_cap
		_used = {
			RING_INNER_CORE: inner_u,
			RING_CITY_OUTER: outer_u,
			RING_SUBURB: sub_u,
		}

	var inner_core_score: int:
		get: return _scores[RING_INNER_CORE]
	var city_outer_score: int:
		get: return _scores[RING_CITY_OUTER]
	var suburb_score: int:
		get: return _scores[RING_SUBURB]
	var inner_core_bed_capacity: int:
		get: return _inner_capacity
	var city_outer_bed_capacity: int:
		get: return _outer_capacity

	func score_of(ring: String) -> int:
		if not _scores.has(ring):
			Int128Math._fail(ERR_KEY)
			return -1
		return _scores[ring]

	func used_beds(ring: String) -> int:
		if not _used.has(ring):
			Int128Math._fail(ERR_KEY)
			return -1
		return _used[ring]

	func remaining_beds(ring: String) -> Variant:
		if RING_VALUES.find(ring) < 0:
			Int128Math._fail(ERR_KEY)
			return null
		if ring == RING_INNER_CORE:
			return _inner_capacity - int(_used[RING_INNER_CORE])
		if ring == RING_CITY_OUTER:
			return _outer_capacity - int(_used[RING_CITY_OUTER])
		return null

	func next_ring_for_beds(beds: Variant, prefer_outer_suburb: bool = false) -> Dictionary:
		if typeof(beds) != TYPE_INT:
			Int128Math._fail(ERR_TYPE)
			return {"ok": false, "error": ERR_TYPE}
		var b: int = beds
		if b < MIN_BEDS:
			Int128Math._fail(ERR_VALUE)
			return {"ok": false, "error": ERR_VALUE}
		var ring: String
		if not prefer_outer_suburb and int(_used[RING_INNER_CORE]) + b <= _inner_capacity:
			ring = RING_INNER_CORE
		elif int(_used[RING_CITY_OUTER]) + b <= _outer_capacity:
			ring = RING_CITY_OUTER
		else:
			ring = RING_SUBURB
		return {"ok": true, "ring": ring, "score": _scores[ring]}

	func allocate_for_beds(beds: Variant, prefer_outer_suburb: bool = false) -> Dictionary:
		var res: Dictionary = next_ring_for_beds(beds, prefer_outer_suburb)
		if not res.get("ok", false):
			return res
		var ring: String = res["ring"]
		_used[ring] = int(_used[ring]) + int(beds)
		return res

	func export_save_state() -> Dictionary:
		return {
			"scores": _scores.duplicate(true),
			"inner_capacity": _inner_capacity,
			"outer_capacity": _outer_capacity,
			"used": _used.duplicate(true),
		}

	func restore_save_state(st: Dictionary) -> Dictionary:
		_scores = (st["scores"] as Dictionary).duplicate(true)
		_inner_capacity = int(st["inner_capacity"])
		_outer_capacity = int(st["outer_capacity"])
		_used = (st["used"] as Dictionary).duplicate(true)
		return {"ok": true}


static func create_housing_zone_quota(
		inner_core_score: Variant,
		city_outer_score: Variant,
		suburb_score: Variant,
		inner_core_bed_capacity: Variant,
		city_outer_bed_capacity: Variant,
		initial_inner_used_beds: Variant = 0,
		initial_outer_used_beds: Variant = 0,
		initial_suburb_used_beds: Variant = 0) -> Variant:
	Int128Math.clear_error()
	var q: HousingZoneQuota = HousingZoneQuota.new(
		inner_core_score, city_outer_score, suburb_score,
		inner_core_bed_capacity, city_outer_bed_capacity,
		initial_inner_used_beds, initial_outer_used_beds, initial_suburb_used_beds)
	if not q.is_valid:
		return null
	return q


# ================================================================ 靜態規格檢核與建構

static func make_rules_config(raw: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	for req in ["city_safety_reserve_days", "buy_order_price_multiplier"]:
		if not raw.has(req):
			return _fail_dict(ERR_KEY)

	var city_days: Array = _to_big_frac(raw["city_safety_reserve_days"])
	var mult: Array = _to_big_frac(raw["buy_order_price_multiplier"])
	var player_days: Array = _to_big_frac(raw.get("player_safety_reserve_days", 0))
	var dyn_mult: Array = _to_big_frac(raw.get("buy_order_market_premium_multiplier", 0))
	var wallet_res: Array = _to_big_frac(raw.get("city_wallet_safety_reserve", 0))
	if Int128Math.last_error != "":
		return _fail_state()

	if BigFrac.sign_of(city_days) < 0 or BigFrac.sign_of(player_days) < 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(mult) <= 0 or BigFrac.sign_of(dyn_mult) < 0 or BigFrac.sign_of(wallet_res) < 0:
		return _fail_dict(ERR_VALUE)

	var gate_v: Variant = raw.get("city_wallet_gate_enabled", DEFAULT_WALLET_GATE_ENABLED)
	if typeof(gate_v) != TYPE_BOOL:
		return _fail_dict(ERR_TYPE)
	var h_rank_v: Variant = raw.get("housing_buy_order_priority_rank", DEFAULT_HOUSING_PRIORITY_RANK)
	var w_rank_v: Variant = raw.get("workshop_buy_order_priority_rank", DEFAULT_WORKSHOP_PRIORITY_RANK)
	if typeof(h_rank_v) != TYPE_INT or typeof(w_rank_v) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	var h_rank: int = h_rank_v
	var w_rank: int = w_rank_v
	if h_rank < 0 or w_rank < 0 or h_rank >= w_rank:
		return _fail_dict(ERR_VALUE)

	return {
		"ok": true,
		"config": {
			"city_safety_reserve_days": city_days,
			"buy_order_price_multiplier": mult,
			"player_safety_reserve_days": player_days,
			"city_wallet_gate_enabled": gate_v,
			"housing_buy_order_priority_rank": h_rank,
			"workshop_buy_order_priority_rank": w_rank,
			"buy_order_market_premium_multiplier": dyn_mult,
			"city_wallet_safety_reserve": wallet_res,
		},
	}


static func make_housing_spec(building_id: String, beds: Variant, zone_ring: String, location_score: Variant) -> Dictionary:
	Int128Math.clear_error()
	if building_id.is_empty():
		return _fail_dict(ERR_VALUE)
	if typeof(beds) != TYPE_INT or typeof(location_score) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	if int(beds) < MIN_BEDS:
		return _fail_dict(ERR_VALUE)
	if RING_VALUES.find(zone_ring) < 0:
		return _fail_dict(ERR_VALUE)
	return {
		"ok": true,
		"spec": {
			"building_id": building_id,
			"beds": int(beds),
			"zone_ring": zone_ring,
			"location_score": int(location_score),
		},
	}


static func _parse_worker_class(v: Variant) -> int:
	if typeof(v) == TYPE_INT:
		return v
	if typeof(v) == TYPE_STRING:
		return Settlement.CLASS_VALUES.find(String(v))
	return -1


static func make_workshop_spec(
		workshop_id: String,
		warehouse_id: Array,
		worker_class: Variant,
		max_workers: Variant,
		output_good_id: String,
		full_output_qty_raw: Variant,
		full_input_demands: Variant = [],
		recipe_id: Variant = null,
		tier: Variant = MIN_TIER) -> Dictionary:
	Int128Math.clear_error()
	if workshop_id.is_empty() or output_good_id.is_empty():
		return _fail_dict(ERR_VALUE)
	var wc: int = _parse_worker_class(worker_class)
	if Settlement.EMPLOYABLE_CLASSES.find(wc) < 0:
		return _fail_dict(ERR_VALUE)
	if typeof(max_workers) != TYPE_INT or typeof(full_output_qty_raw) != TYPE_INT or typeof(tier) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	if int(max_workers) < MIN_MAX_WORKERS or int(full_output_qty_raw) <= 0 or int(tier) < MIN_TIER:
		return _fail_dict(ERR_VALUE)

	var resolved_recipe: String = output_good_id if recipe_id == null else String(recipe_id)
	var norm_inputs: Array = []
	if full_input_demands is Dictionary:
		var keys: Array = (full_input_demands as Dictionary).keys()
		keys.sort()
		for gid in keys:
			if String(gid).is_empty() or int(full_input_demands[gid]) <= 0:
				return _fail_dict(ERR_VALUE)
			norm_inputs.append([String(gid), int(full_input_demands[gid])])
	elif full_input_demands is Array:
		var copy_in: Array = []
		for row in (full_input_demands as Array):
			var r: Array = row
			if r.size() != 2 or String(r[0]).is_empty() or int(r[1]) <= 0:
				return _fail_dict(ERR_VALUE)
			copy_in.append([String(r[0]), int(r[1])])
		copy_in.sort_custom(func(a: Array, b: Array) -> bool: return String(a[0]) < String(b[0]))
		norm_inputs = copy_in
	else:
		return _fail_dict(ERR_TYPE)

	return {
		"ok": true,
		"spec": {
			"workshop_id": workshop_id,
			"warehouse_id": [String(warehouse_id[0]), String(warehouse_id[1]), String(warehouse_id[2])],
			"worker_class": wc,
			"max_workers": int(max_workers),
			"output_good_id": output_good_id,
			"full_output_qty_raw": int(full_output_qty_raw),
			"full_input_demands": norm_inputs,
			"recipe_id": resolved_recipe,
			"tier": int(tier),
		},
	}


# ================================================================ 建案資料查詢靜態輔助

static func project_required_of(project: Dictionary, good_id: String) -> int:
	for pair in project["required_materials"]:
		if pair[0] == good_id:
			return int(pair[1])
	return 0


static func project_delivered_of(project: Dictionary, good_id: String) -> int:
	for pair in project["delivered_materials"]:
		if pair[0] == good_id:
			return int(pair[1])
	return 0


static func project_shortfall_of(project: Dictionary, good_id: String) -> int:
	var req: int = project_required_of(project, good_id)
	var deliv: int = project_delivered_of(project, good_id)
	return maxi(0, req - deliv)


static func project_shortfalls(project: Dictionary) -> Dictionary:
	var deliv_map: Dictionary = {}
	for pair in project["delivered_materials"]:
		deliv_map[pair[0]] = int(pair[1])
	var req_sorted: Array = (project["required_materials"] as Array).duplicate()
	req_sorted.sort_custom(func(a: Array, b: Array) -> bool: return String(a[0]) < String(b[0]))
	var out: Dictionary = {}
	for pair in req_sorted:
		var gid: String = pair[0]
		var req: int = int(pair[1])
		var deliv: int = int(deliv_map.get(gid, 0))
		if req > deliv:
			out[gid] = req - deliv
	return out


static func project_is_material_complete(project: Dictionary) -> bool:
	var deliv_map: Dictionary = {}
	for pair in project["delivered_materials"]:
		deliv_map[pair[0]] = int(pair[1])
	for pair in project["required_materials"]:
		var gid: String = pair[0]
		var req: int = int(pair[1])
		if not deliv_map.has(gid) or int(deliv_map[gid]) < req:
			return false
	return true


static func project_buy_order_id_for(project: Dictionary, good_id: String) -> Variant:
	for pair in project["buy_order_ids"]:
		if pair[0] == good_id:
			return pair[1]
	return null


static func is_counted_by_city_ai(project: Dictionary) -> bool:
	var st: String = project["status"]
	if st == STATUS_BUILDING:
		return true
	if st == STATUS_GATHERING_MATERIALS:
		return is_city_side_account(project["owner_account"])
	return false


# ================================================================ ConstructionManager

var _city_id: String = ""
var _qty_scale: int = 0
var _money_scale: int = 0
var _rules: Dictionary = {}
var _housing_zone_quota: Variant = null
var _projects: Dictionary = {}
var _active_project_ids: Dictionary = {}
var _used_building_ids: Dictionary = {}
var _used_workshop_ids: Dictionary = {}
var _next_seq: int = FIRST_SEQ


static func create(
		p_city_id: String,
		p_qty_scale: Variant,
		p_money_scale: Variant,
		p_rules: Dictionary,
		p_housing_zone_quota: Variant = null) -> Variant:
	Int128Math.clear_error()
	if p_city_id.is_empty():
		Int128Math._fail(ERR_VALUE)
		return null
	if typeof(p_qty_scale) != TYPE_INT or typeof(p_money_scale) != TYPE_INT:
		Int128Math._fail(ERR_TYPE)
		return null
	if int(p_qty_scale) < MIN_SCALE or int(p_money_scale) < MIN_SCALE:
		Int128Math._fail(ERR_VALUE)
		return null
	var mgr = new()
	mgr._city_id = p_city_id
	mgr._qty_scale = int(p_qty_scale)
	mgr._money_scale = int(p_money_scale)
	mgr._rules = p_rules.duplicate(true)
	mgr._housing_zone_quota = p_housing_zone_quota
	return mgr


func city_id() -> String:
	return _city_id


func qty_scale() -> int:
	return _qty_scale


func money_scale() -> int:
	return _money_scale


func rules() -> Dictionary:
	return _rules


func housing_zone_quota() -> Variant:
	return _housing_zone_quota


func has_project(project_id: String) -> bool:
	return _projects.has(project_id)


func get_project(project_id: String) -> Dictionary:
	if not _projects.has(project_id):
		Int128Math._fail(ERR_KEY)
		return {}
	return _projects[project_id]


static func _project_less(a: Dictionary, b: Dictionary) -> bool:
	var ka: int = KIND_SORT_HOUSING if a["kind"] == KIND_HOUSING else KIND_SORT_WORKSHOP
	var kb: int = KIND_SORT_HOUSING if b["kind"] == KIND_HOUSING else KIND_SORT_WORKSHOP
	if ka != kb:
		return ka < kb
	if a["created_day"] != b["created_day"]:
		return int(a["created_day"]) < int(b["created_day"])
	return String(a["project_id"]) < String(b["project_id"])


func list_projects() -> Array:
	var out: Array = _projects.values()
	out.sort_custom(_project_less)
	return out


func active_projects() -> Array:
	if _active_project_ids.is_empty():
		return []
	var out: Array = []
	for pid in _active_project_ids:
		out.append(_projects[pid])
	out.sort_custom(_project_less)
	return out


func completed_projects() -> Array:
	var out: Array = []
	for p in list_projects():
		if p["status"] == STATUS_COMPLETED:
			out.append(p)
	return out


func _safety_reserve_for(owner_account: Array, good_id: String, daily_consumption: Dictionary) -> int:
	var reserve_days: Array = (
		_rules["city_safety_reserve_days"]
		if is_city_side_account(owner_account)
		else _rules["player_safety_reserve_days"]
	)
	if BigFrac.is_zero(reserve_days):
		return 0
	if not daily_consumption.has(good_id):
		return 0
	var daily_rate: Array = _to_big_frac(daily_consumption[good_id])
	if daily_rate.is_empty() or BigFrac.is_zero(daily_rate):
		return 0
	var prod: Array = BigFrac.mul(daily_rate, reserve_days)
	return BigInt.to_int(BigInt.ceil_div(BigInt.mul(prod[NUM], BigInt.from_int(_qty_scale)), prod[DEN]))


func _find_ledger_account(ledger: Ledger, acct_ref: Array) -> int:
	var t_int: int = Ledger.ACCOUNT_TYPE_VALUES.find(acct_ref[ACCT_TYPE_POS])
	if t_int < 0:
		return -1
	return ledger.find_account(t_int, acct_ref[ACCT_ENTITY_POS])


func _validate_owner_and_warehouse(owner_account: Variant, owner_warehouse: Warehouse, ledger: Ledger) -> bool:
	if not _acct_ref_valid(owner_account):
		Int128Math._fail(ERR_TYPE)
		return false
	var acct: Array = owner_account as Array
	if ALLOWED_OWNER_TYPES.find(acct[ACCT_TYPE_POS]) < 0:
		Int128Math._fail(ERR_VALUE)
		return false
	if owner_warehouse.city_id != _city_id:
		Int128Math._fail(ERR_VALUE)
		return false
	if is_city_side_account(acct):
		if owner_warehouse.owner_type != Warehouse.OwnerType.CITY:
			Int128Math._fail(ERR_VALUE)
			return false
	else:
		var expected_wh_type: int = (
			Warehouse.OwnerType.PLAYER
			if String(acct[ACCT_TYPE_POS]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
			else Warehouse.OwnerType.TRADER
		)
		if owner_warehouse.owner_type != expected_wh_type:
			Int128Math._fail(ERR_VALUE)
			return false
		if owner_warehouse.owner_id != acct[ACCT_ENTITY_POS]:
			Int128Math._fail(ERR_VALUE)
			return false
	if owner_warehouse.qty_scale != _qty_scale:
		Int128Math._fail(ERR_VALUE)
		return false
	if owner_warehouse.money_scale != _money_scale:
		Int128Math._fail(ERR_VALUE)
		return false
	if ledger.money_scale != _money_scale:
		Int128Math._fail(ERR_VALUE)
		return false
	return true


func _validate_materials_and_build_params(
		required_materials: Dictionary,
		base_prices: Dictionary,
		total_build_days: Variant,
		cash_cost_raw: Variant,
		round_index: Variant) -> Array:
	if typeof(round_index) != TYPE_INT or int(round_index) < 0:
		Int128Math._fail(ERR_VALUE)
		return []
	if typeof(total_build_days) != TYPE_INT or int(total_build_days) < MIN_BUILD_DAYS:
		Int128Math._fail(ERR_VALUE)
		return []
	if typeof(cash_cost_raw) != TYPE_INT or int(cash_cost_raw) < 0:
		Int128Math._fail(ERR_VALUE)
		return []
	if required_materials.is_empty():
		Int128Math._fail(ERR_VALUE)
		return []

	var keys: Array = required_materials.keys()
	keys.sort()
	var normalized: Array = []
	for k in keys:
		var gid: String = String(k)
		if gid.is_empty():
			Int128Math._fail(ERR_VALUE)
			return []
		var qty_v: Variant = required_materials[k]
		if typeof(qty_v) != TYPE_INT or int(qty_v) <= 0:
			Int128Math._fail(ERR_VALUE)
			return []
		if not base_prices.has(gid):
			Int128Math._fail(ERR_KEY)
			return []
		var bp: Array = _to_big_frac(base_prices[gid])
		if bp.is_empty():
			return []
		if BigFrac.sign_of(bp) <= 0:
			Int128Math._fail(ERR_VALUE)
			return []
		normalized.append([gid, int(qty_v), bp])
	return normalized


func _resolve_project_id(project_id: Variant) -> Array:
	if project_id != null:
		if typeof(project_id) != TYPE_STRING or String(project_id).is_empty():
			Int128Math._fail(ERR_VALUE)
			return []
		var pid_s: String = String(project_id)
		if _projects.has(pid_s):
			Int128Math._fail(ERR_VALUE)
			return []
		return [pid_s, false]
	var seq: int = _next_seq
	var cand: String = "%s%s_%s" % [PROJECT_ID_PREFIX, _city_id, str(seq).pad_zeros(PROJECT_ID_PAD_WIDTH)]
	while _projects.has(cand):
		seq += 1
		cand = "%s%s_%s" % [PROJECT_ID_PREFIX, _city_id, str(seq).pad_zeros(PROJECT_ID_PAD_WIDTH)]
	return [cand, true]


func _charge_construction_cost(
		ledger: Ledger,
		round_index: int,
		owner_account: Array,
		cash_cost_raw: int,
		project_id: String,
		is_housing_construction: bool) -> Dictionary:
	var owner_idx: int = _find_ledger_account(ledger, owner_account)
	if owner_idx < 0:
		return _fail_dict(ERR_KEY)
	if WALLET_GATE_ACCOUNT_TYPES.find(owner_account[ACCT_TYPE_POS]) >= 0 and _rules["city_wallet_gate_enabled"]:
		var available_raw: int = ledger.balance_of(owner_idx)
		var reserve_raw: int = Pricing.big_frac_to_money_raw(
			_rules["city_wallet_safety_reserve"],
			_money_scale,
			FixedPoint.MoneyRounding.CITY_RECEIVES)
		if Int128Math.last_error != "":
			return _fail_state()
		var required_raw: int = cash_cost_raw + reserve_raw
		if available_raw < required_raw:
			return _fail_dict(ERR_INSUFFICIENT_FUNDS)
	if cash_cost_raw == 0:
		return {"ok": true, "accounting_events": []}

	var nature: int = (
		Ledger.ExpenseNature.ACTIVE
		if (
			owner_account[ACCT_TYPE_POS] == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
			or owner_account[ACCT_TYPE_POS] == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
		)
		else Ledger.ExpenseNature.PASSIVE
	)
	var ok_id: int = ledger.transfer(
		round_index,
		Ledger.make_spec(
			Ledger.MoneyFlowCategory.CONSTRUCTION_COST,
			owner_idx,
			Ledger.MARS_POOL_INDEX,
			cash_cost_raw,
			nature,
			MEMO_CONSTRUCTION + project_id
		)
	)
	if ok_id < 0:
		return _fail_state()
	return {
		"ok": true,
		"accounting_events": [{
			"kind": EVENT_CONSTRUCTION_CASH,
			"owner_account": _copy_acct_ref(owner_account),
			"cash_cost_raw": cash_cost_raw,
			"is_housing_construction": is_housing_construction,
		}],
	}


func _initial_pull_and_post_orders(
		project_id: String,
		round_index: int,
		owner_account: Array,
		owner_warehouse: Warehouse,
		buy_order_book: BuyOrders,
		daily_consumption: Dictionary,
		req_triples: Array,
		priority_rank: int,
		kind: String,
		city_market: Variant = null) -> Dictionary:
	var pulled: Dictionary = {}
	var delivered_pairs: Array = []
	var order_pairs: Array = []
	var events: Array = []
	var is_housing: bool = kind == KIND_HOUSING
	var needs_direct_buy: bool = DIRECT_BUY_ACCOUNT_TYPES.find(owner_account[ACCT_TYPE_POS]) >= 0
	var dyn_raw: Array = _rules["buy_order_market_premium_multiplier"]
	var dyn_mult: Variant = (
		dyn_raw if (is_city_side_account(owner_account) and BigFrac.sign_of(dyn_raw) > 0) else null
	)

	for item in req_triples:
		var gid: String = item[0]
		var req_qty: int = int(item[1])
		var base_px: Array = item[2]
		var reserve: int = _safety_reserve_for(owner_account, gid, daily_consumption)
		var avail: int = owner_warehouse.quantity_of(gid)
		var surplus: int = avail - reserve if avail > reserve else 0
		var pull_qty: int = mini(req_qty, surplus)
		if pull_qty > 0:
			if needs_direct_buy:
				if city_market == null:
					return _fail_dict(ERR_VALUE)
				var mkt: Market = city_market
				var buyer_idx: int = _find_ledger_account(mkt.ledger, owner_account)
				if buyer_idx < 0:
					return _fail_dict(ERR_KEY)
				var rcpt: Dictionary = mkt.execute_construction_direct_buy(
					round_index,
					buyer_idx,
					gid,
					pull_qty,
					is_housing,
					"%s%s%s%s" % [MEMO_CONSTRUCTION_DIRECT, project_id, MEMO_SEP, gid]
				)
				if rcpt.is_empty():
					return _fail_state()
				events.append_array(rcpt["accounting_events"])
			else:
				var wd: Array = owner_warehouse.withdraw_with_accounting(gid, pull_qty)
				if wd.is_empty():
					return _fail_state()
				var pulled_acct_raw: int = int(wd[1])
				if pulled_acct_raw > 0:
					events.append({
						"kind": EVENT_CONSTRUCTION_MATERIAL_PULL,
						"owner_account": _copy_acct_ref(owner_account),
						"material_cost_raw": pulled_acct_raw,
						"is_housing_construction": is_housing,
					})
			pulled[gid] = pull_qty
		delivered_pairs.append([gid, pull_qty])

		var shortfall: int = req_qty - pull_qty
		if shortfall > 0:
			var max_price: Array = BigFrac.mul(base_px, _rules["buy_order_price_multiplier"])
			var order: Dictionary = buy_order_book.create_order(
				owner_account,
				BuyOrders.PURPOSE_CONSTRUCTION,
				project_id,
				gid,
				shortfall,
				max_price,
				priority_rank,
				round_index,
				null,
				null,
				dyn_mult,
				kind
			)
			if order.is_empty():
				return _fail_state()
			order_pairs.append([gid, order["order_id"]])

	var status: String = STATUS_GATHERING_MATERIALS if not order_pairs.is_empty() else STATUS_BUILDING
	return {
		"ok": true,
		"pulled": pulled,
		"delivered_pairs": delivered_pairs,
		"order_pairs": order_pairs,
		"status": status,
		"accounting_events": events,
	}


static func _wh_id_arr(wh: Warehouse) -> Array:
	return [Warehouse.OWNER_TYPE_VALUES[wh.owner_type], wh.city_id, wh.owner_id]


## 立項一筆住宅建案：先扣現金費 -> 分配三圈地段 -> 自倉領料／向市場直購餘料 -> 差額發 PortBuyOrder。
func start_housing_project(
		round_index: int,
		owner_account: Variant,
		owner_warehouse: Warehouse,
		ledger: Ledger,
		buy_order_book: BuyOrders,
		daily_consumption: Dictionary,
		beds: Variant,
		required_materials: Dictionary,
		base_prices: Dictionary,
		total_build_days: Variant,
		cash_cost_raw: Variant,
		project_id: Variant = null,
		building_id: Variant = null,
		city_market: Variant = null,
		prefer_outer_suburb: bool = false) -> Dictionary:
	Int128Math.clear_error()
	if _housing_zone_quota == null:
		return _fail_dict(ERR_VALUE)
	if not _validate_owner_and_warehouse(owner_account, owner_warehouse, ledger):
		return _fail_state()
	if buy_order_book.city_id() != _city_id or buy_order_book.qty_scale() != _qty_scale:
		return _fail_dict(ERR_VALUE)
	if typeof(beds) != TYPE_INT or int(beds) < MIN_BEDS:
		return _fail_dict(ERR_VALUE)

	var req_triples: Array = _validate_materials_and_build_params(
		required_materials, base_prices, total_build_days, cash_cost_raw, round_index)
	if req_triples.is_empty():
		return _fail_state()

	var pid_res: Array = _resolve_project_id(project_id)
	if pid_res.is_empty():
		return _fail_state()
	var resolved_pid: String = pid_res[0]
	var used_auto_seq: bool = pid_res[1]

	var resolved_bid: String
	if building_id == null:
		resolved_bid = "%s%s_%s" % [HOUSE_ID_PREFIX, _city_id, resolved_pid]
	else:
		if typeof(building_id) != TYPE_STRING or String(building_id).is_empty():
			return _fail_dict(ERR_VALUE)
		resolved_bid = String(building_id)
	if _used_building_ids.has(resolved_bid):
		return _fail_dict(ERR_VALUE)

	var quota: HousingZoneQuota = _housing_zone_quota
	var ring_check: Dictionary = quota.next_ring_for_beds(beds, prefer_outer_suburb)
	if not ring_check.get("ok", false):
		return ring_check

	var acct: Array = _copy_acct_ref(owner_account as Array)
	var charge_res: Dictionary = _charge_construction_cost(
		ledger, round_index, acct, int(cash_cost_raw), resolved_pid, true)
	if not charge_res.get("ok", false):
		return charge_res
	var events: Array = (charge_res["accounting_events"] as Array).duplicate()

	var alloc: Dictionary = quota.allocate_for_beds(beds, prefer_outer_suburb)
	if not alloc.get("ok", false):
		return alloc
	var pull_res: Dictionary = _initial_pull_and_post_orders(
		resolved_pid,
		round_index,
		acct,
		owner_warehouse,
		buy_order_book,
		daily_consumption,
		req_triples,
		_rules["housing_buy_order_priority_rank"],
		KIND_HOUSING,
		city_market
	)
	if not pull_res.get("ok", false):
		return pull_res
	events.append_array(pull_res["accounting_events"])

	var req_pairs: Array = []
	for item in req_triples:
		req_pairs.append([item[0], item[1]])
	var h_spec: Dictionary = make_housing_spec(resolved_bid, int(beds), alloc["ring"], alloc["score"])["spec"]

	var project: Dictionary = {
		"project_id": resolved_pid,
		"city_id": _city_id,
		"owner_account": acct,
		"owner_warehouse_id": _wh_id_arr(owner_warehouse),
		"kind": KIND_HOUSING,
		"status": pull_res["status"],
		"required_materials": req_pairs,
		"delivered_materials": pull_res["delivered_pairs"],
		"total_build_days": int(total_build_days),
		"remaining_build_days": int(total_build_days),
		"cash_cost_raw": int(cash_cost_raw),
		"created_day": round_index,
		"completed_day": null,
		"buy_order_ids": pull_res["order_pairs"],
		"housing_spec": h_spec,
		"workshop_spec": null,
		"fixed_gx": -1,
		"fixed_gy": -1,
		"fixed_facing": "",
	}
	_projects[resolved_pid] = project
	_active_project_ids[resolved_pid] = true
	_used_building_ids[resolved_bid] = true
	if used_auto_seq:
		_next_seq += 1
	if not ledger.assert_conservation():
		return _fail_state()
	return {
		"ok": true,
		"project": project,
		"pulled": pull_res["pulled"],
		"accounting_events": events,
	}


## 立項一筆郊區工坊建案（不佔住宅三圈額度）：扣費 -> 自倉領料／向市場直購餘料 -> 差額發單。
func start_workshop_project(
		round_index: int,
		owner_account: Variant,
		owner_warehouse: Warehouse,
		ledger: Ledger,
		buy_order_book: BuyOrders,
		daily_consumption: Dictionary,
		worker_class: Variant,
		max_workers: Variant,
		output_good_id: String,
		full_output_qty_raw: Variant,
		full_input_demands: Variant,
		required_materials: Dictionary,
		base_prices: Dictionary,
		total_build_days: Variant,
		cash_cost_raw: Variant,
		project_id: Variant = null,
		workshop_id: Variant = null,
		recipe_id: Variant = null,
		tier: Variant = MIN_TIER,
		city_market: Variant = null,
		fixed_gx: Variant = -1,
		fixed_gy: Variant = -1,
		fixed_facing: String = "") -> Dictionary:
	Int128Math.clear_error()
	if not _validate_owner_and_warehouse(owner_account, owner_warehouse, ledger):
		return _fail_state()
	if buy_order_book.city_id() != _city_id or buy_order_book.qty_scale() != _qty_scale:
		return _fail_dict(ERR_VALUE)

	var eff_gx: int = -1
	var eff_gy: int = -1
	if fixed_gx != null:
		if typeof(fixed_gx) != TYPE_INT:
			return _fail_dict(ERR_TYPE)
		eff_gx = int(fixed_gx)
	if fixed_gy != null:
		if typeof(fixed_gy) != TYPE_INT:
			return _fail_dict(ERR_TYPE)
		eff_gy = int(fixed_gy)
	if (eff_gx >= 0) != (eff_gy >= 0):
		return _fail_dict(ERR_VALUE)
	var norm_facing: String = fixed_facing.strip_edges().to_upper()
	if norm_facing != "" and norm_facing != "SW" and norm_facing != "SE":
		return _fail_dict(ERR_VALUE)

	var req_triples: Array = _validate_materials_and_build_params(
		required_materials, base_prices, total_build_days, cash_cost_raw, round_index)
	if req_triples.is_empty():
		return _fail_state()

	var pid_res: Array = _resolve_project_id(project_id)
	if pid_res.is_empty():
		return _fail_state()
	var resolved_pid: String = pid_res[0]
	var used_auto_seq: bool = pid_res[1]

	var resolved_wid: String
	if workshop_id == null:
		resolved_wid = "%s%s_%s" % [WORKSHOP_ID_PREFIX, _city_id, resolved_pid]
	else:
		if typeof(workshop_id) != TYPE_STRING or String(workshop_id).is_empty():
			return _fail_dict(ERR_VALUE)
		resolved_wid = String(workshop_id)
	if _used_workshop_ids.has(resolved_wid):
		return _fail_dict(ERR_VALUE)

	var ws_res: Dictionary = make_workshop_spec(
		resolved_wid,
		_wh_id_arr(owner_warehouse),
		worker_class,
		max_workers,
		output_good_id,
		full_output_qty_raw,
		full_input_demands,
		recipe_id,
		tier
	)
	if not ws_res.get("ok", false):
		return ws_res
	var w_spec: Dictionary = ws_res["spec"]

	var acct: Array = _copy_acct_ref(owner_account as Array)
	var charge_res: Dictionary = _charge_construction_cost(
		ledger, round_index, acct, int(cash_cost_raw), resolved_pid, false)
	if not charge_res.get("ok", false):
		return charge_res
	var events: Array = (charge_res["accounting_events"] as Array).duplicate()

	var pull_res: Dictionary = _initial_pull_and_post_orders(
		resolved_pid,
		round_index,
		acct,
		owner_warehouse,
		buy_order_book,
		daily_consumption,
		req_triples,
		_rules["workshop_buy_order_priority_rank"],
		KIND_WORKSHOP,
		city_market
	)
	if not pull_res.get("ok", false):
		return pull_res
	events.append_array(pull_res["accounting_events"])

	var req_pairs: Array = []
	for item in req_triples:
		req_pairs.append([item[0], item[1]])

	var project: Dictionary = {
		"project_id": resolved_pid,
		"city_id": _city_id,
		"owner_account": acct,
		"owner_warehouse_id": _wh_id_arr(owner_warehouse),
		"kind": KIND_WORKSHOP,
		"status": pull_res["status"],
		"required_materials": req_pairs,
		"delivered_materials": pull_res["delivered_pairs"],
		"total_build_days": int(total_build_days),
		"remaining_build_days": int(total_build_days),
		"cash_cost_raw": int(cash_cost_raw),
		"created_day": round_index,
		"completed_day": null,
		"buy_order_ids": pull_res["order_pairs"],
		"housing_spec": null,
		"workshop_spec": w_spec,
		"fixed_gx": eff_gx,
		"fixed_gy": eff_gy,
		"fixed_facing": norm_facing,
	}
	_projects[resolved_pid] = project
	_active_project_ids[resolved_pid] = true
	_used_workshop_ids[resolved_wid] = true
	if used_auto_seq:
		_next_seq += 1
	if not ledger.assert_conservation():
		return _fail_state()
	return {
		"ok": true,
		"project": project,
		"pulled": pull_res["pulled"],
		"accounting_events": events,
	}


## 每日結算步驟 4：既有未料齊工地自業主倉庫領取超過安全底倉的多餘現貨並縮減收購單。
## 回傳 {ok, pulled_by_wh (WarehouseRegistry 鍵 -> {gid: qty_raw}), accounting_events}。
func pull_warehouse_surplus_for_waiting_projects(
		warehouses_by_key: Dictionary,
		daily_consumption: Dictionary,
		buy_order_book: BuyOrders,
		round_index: int = -1,
		ledger: Variant = null,
		city_account: Variant = null,
		locked_market_prices: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	var pulled_by_wh: Dictionary = {}
	var events: Array = []

	var waiting: Array = []
	for p in active_projects():
		if p["status"] == STATUS_GATHERING_MATERIALS:
			waiting.append(p)

	for project in waiting:
		var wh_ref: Array = project["owner_warehouse_id"]
		var wh_t: int = Warehouse.OWNER_TYPE_VALUES.find(wh_ref[0])
		var wh_k: String = WarehouseRegistry.key_of(wh_t, wh_ref[1], wh_ref[2])
		if not warehouses_by_key.has(wh_k):
			return _fail_dict(ERR_KEY)
		var wh: Warehouse = warehouses_by_key[wh_k]
		var delivered_map: Dictionary = {}
		for dp in project["delivered_materials"]:
			delivered_map[dp[0]] = int(dp[1])
		var changed: bool = false
		var owner_acct: Array = project["owner_account"]
		var is_housing: bool = project["kind"] == KIND_HOUSING
		var is_cross_account_city_wh: bool = (
			DIRECT_BUY_ACCOUNT_TYPES.find(owner_acct[ACCT_TYPE_POS]) >= 0
			and wh.owner_type == Warehouse.OwnerType.CITY
		)

		for rp in project["required_materials"]:
			var gid: String = rp[0]
			var req_qty: int = int(rp[1])
			var cur_deliv: int = int(delivered_map.get(gid, 0))
			var shortfall: int = maxi(0, req_qty - cur_deliv)
			if shortfall == 0:
				continue

			var reserve: int = _safety_reserve_for(owner_acct, gid, daily_consumption)
			var avail: int = wh.quantity_of(gid)
			var surplus: int = avail - reserve if avail > reserve else 0
			var pull_qty: int = mini(shortfall, surplus)
			if pull_qty <= 0:
				continue

			var wd: Array = wh.withdraw_with_accounting(gid, pull_qty)
			if wd.is_empty():
				return _fail_state()
			var pulled_acct_raw: int = int(wd[1])

			if is_cross_account_city_wh:
				if ledger == null or city_account == null or locked_market_prices == null or round_index < 0:
					return _fail_dict(ERR_VALUE)
				var led: Ledger = ledger
				if not _acct_ref_valid(city_account):
					return _fail_dict(ERR_TYPE)
				var c_acct: Array = _copy_acct_ref(city_account as Array)
				var owner_idx: int = _find_ledger_account(led, owner_acct)
				var city_idx: int = _find_ledger_account(led, c_acct)
				if owner_idx < 0 or city_idx < 0:
					return _fail_dict(ERR_KEY)
				var lmp: Dictionary = locked_market_prices as Dictionary
				if not lmp.has(gid):
					return _fail_dict(ERR_KEY)
				var px_bf: Array = _to_big_frac(lmp[gid])
				if px_bf.is_empty():
					return _fail_state()
				var amt_bf: Array = BigFrac.mul(BigFrac.make_ints(pull_qty, _qty_scale), px_bf)
				var trade_money_raw: int = Pricing.big_frac_to_money_raw(
					amt_bf, _money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
				if Int128Math.last_error != "":
					return _fail_state()
				if trade_money_raw > 0:
					var tid: int = led.transfer(
						round_index,
						Ledger.make_spec(
							Ledger.MoneyFlowCategory.MARKET_TRADE,
							owner_idx,
							city_idx,
							trade_money_raw,
							Ledger.ExpenseNature.PASSIVE,
							"%s%s%s%s" % [MEMO_CONSTRUCTION_STEP4, project["project_id"], MEMO_SEP, gid]
						)
					)
					if tid < 0:
						return _fail_state()
				events.append({
					"kind": EVENT_CONSTRUCTION_DIRECT_BUY,
					"city_account": c_acct,
					"buyer_account": _copy_acct_ref(owner_acct),
					"trade_amount_raw": trade_money_raw,
					"city_cogs_raw": pulled_acct_raw,
					"is_housing_construction": is_housing,
				})
			else:
				if pulled_acct_raw > 0:
					events.append({
						"kind": EVENT_CONSTRUCTION_MATERIAL_PULL,
						"owner_account": _copy_acct_ref(owner_acct),
						"material_cost_raw": pulled_acct_raw,
						"is_housing_construction": is_housing,
					})

			delivered_map[gid] = cur_deliv + pull_qty
			changed = true

			if not pulled_by_wh.has(wh_k):
				pulled_by_wh[wh_k] = {}
			var wh_pulls: Dictionary = pulled_by_wh[wh_k]
			wh_pulls[gid] = int(wh_pulls.get(gid, 0)) + pull_qty

			var oid: Variant = project_buy_order_id_for(project, gid)
			if oid != null and buy_order_book.has_order(String(oid)):
				var red: Dictionary = buy_order_book.reduce_order(String(oid), pull_qty)
				if not red.get("ok", false):
					return _fail_state()

		if changed:
			var new_delivered: Array = []
			for rp2 in project["required_materials"]:
				new_delivered.append([rp2[0], int(delivered_map.get(rp2[0], 0))])
			var updated: Dictionary = project.duplicate(true)
			updated["delivered_materials"] = new_delivered
			if project_is_material_complete(updated):
				updated["status"] = STATUS_BUILDING
			_projects[project["project_id"]] = updated

	return {
		"ok": true,
		"pulled_by_wh": pulled_by_wh,
		"accounting_events": events,
	}


## 船隊向 CONSTRUCTION 類型 PortBuyOrder 交貨時，即時推進工地籌料與狀態。
func receive_buy_order_delivery(project_id: String, good_id: String, qty_raw: Variant) -> Dictionary:
	Int128Math.clear_error()
	var project: Dictionary = get_project(project_id)
	if project.is_empty():
		return _fail_state()
	if project["status"] != STATUS_GATHERING_MATERIALS:
		return _fail_dict(ERR_VALUE)
	if typeof(qty_raw) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	var q_i: int = qty_raw
	if q_i <= 0:
		return _fail_dict(ERR_VALUE)
	var shortfall: int = project_shortfall_of(project, good_id)
	if q_i > shortfall:
		return _fail_dict(ERR_VALUE)

	var delivered_map: Dictionary = {}
	for dp in project["delivered_materials"]:
		delivered_map[dp[0]] = int(dp[1])
	delivered_map[good_id] = int(delivered_map.get(good_id, 0)) + q_i
	var new_delivered: Array = []
	for rp in project["required_materials"]:
		new_delivered.append([rp[0], int(delivered_map.get(rp[0], 0))])
	var updated: Dictionary = project.duplicate(true)
	updated["delivered_materials"] = new_delivered
	if project_is_material_complete(updated):
		updated["status"] = STATUS_BUILDING
	_projects[project_id] = updated
	return {"ok": true, "project": updated}


## 盤中直接投料至建案工地，並原子同步扣減／撤銷綁定於港口收購簿之對應急單餘量。
func apply_direct_material_supply(
		project_id: String,
		good_id: String,
		qty_raw: Variant,
		buy_order_book: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	var project: Dictionary = get_project(project_id)
	if project.is_empty():
		return _fail_state()
	if project["status"] != STATUS_GATHERING_MATERIALS:
		return _fail_dict(ERR_VALUE)
	if typeof(qty_raw) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	var q_i: int = qty_raw
	if q_i <= 0:
		return _fail_dict(ERR_VALUE)
	var shortfall: int = project_shortfall_of(project, good_id)
	if q_i > shortfall:
		return _fail_dict(ERR_VALUE)

	var oid: Variant = project_buy_order_id_for(project, good_id)
	var reduced_qty_raw: int = 0
	var bo_id_str: String = ""
	if oid != null and buy_order_book != null:
		bo_id_str = String(oid)
		var book: Variant = buy_order_book
		if book.has_order(bo_id_str):
			var cur_order: Dictionary = book.get_order(bo_id_str)
			var bo_rem: int = int(cur_order.get("remaining_qty_raw", 0))
			var red_q: int = mini(q_i, bo_rem)
			if red_q > 0:
				var red_res: Dictionary = book.reduce_order(bo_id_str, red_q)
				if not red_res.get("ok", false):
					return _fail_state()
				reduced_qty_raw = red_q

	var delivered_map: Dictionary = {}
	for dp in project["delivered_materials"]:
		delivered_map[dp[0]] = int(dp[1])
	delivered_map[good_id] = int(delivered_map.get(good_id, 0)) + q_i
	var new_delivered: Array = []
	for rp in project["required_materials"]:
		new_delivered.append([rp[0], int(delivered_map.get(rp[0], 0))])
	var updated: Dictionary = project.duplicate(true)
	updated["delivered_materials"] = new_delivered
	var mat_completed: bool = project_is_material_complete(updated)
	if mat_completed:
		updated["status"] = STATUS_BUILDING
		if buy_order_book != null:
			var book2: Variant = buy_order_book
			for pair in updated["buy_order_ids"]:
				if pair[1] != null:
					book2.cancel_order(String(pair[1]))
	_projects[project_id] = updated
	return {
		"ok": true,
		"project": updated,
		"supplied_qty_raw": q_i,
		"reduced_buy_order_qty_raw": reduced_qty_raw,
		"buy_order_id": bo_id_str,
		"material_completed": mat_completed,
	}


## 每日結算步驟 8：僅對已料齊進入 BUILDING 之工地推進 1 天工期，歸零者當日落成。
func advance_building_day(round_index: Variant) -> Dictionary:
	Int128Math.clear_error()
	if typeof(round_index) != TYPE_INT or int(round_index) < 0:
		return _fail_dict(ERR_VALUE)
	var r_i: int = round_index
	var completed: Array = []
	var building: Array = []
	for p in active_projects():
		if p["status"] == STATUS_BUILDING:
			building.append(p)
	for project in building:
		var next_days: int = int(project["remaining_build_days"]) - 1
		var pid: String = project["project_id"]
		var updated: Dictionary = project.duplicate(true)
		if next_days <= 0:
			updated["remaining_build_days"] = 0
			updated["status"] = STATUS_COMPLETED
			updated["completed_day"] = r_i
			_projects[pid] = updated
			_active_project_ids.erase(pid)
			completed.append(updated)
		else:
			updated["remaining_build_days"] = next_days
			_projects[pid] = updated
	return {"ok": true, "completed": completed}


# ================================================================ 城市 AI 納入邊界查詢

func counted_in_progress_projects() -> Array:
	var out: Array = []
	for p in active_projects():
		if is_counted_by_city_ai(p):
			out.append(p)
	return out


func counted_in_progress_housing_beds() -> int:
	var total: int = 0
	for p in counted_in_progress_projects():
		if p["kind"] == KIND_HOUSING and p["housing_spec"] != null:
			total += int((p["housing_spec"] as Dictionary)["beds"])
	return total


func counted_in_progress_workshop_vacancies_by_class() -> Dictionary:
	var classes: Array = Settlement.EMPLOYABLE_CLASSES.duplicate()
	classes.sort_custom(func(a: int, b: int) -> bool:
		return Settlement.CLASS_VALUES[a] < Settlement.CLASS_VALUES[b])
	var counts: Dictionary = {}
	for cls_i in classes:
		counts[cls_i] = 0
	for p in counted_in_progress_projects():
		if p["kind"] == KIND_WORKSHOP and p["workshop_spec"] != null:
			var ws: Dictionary = p["workshop_spec"]
			var cls_w: int = ws["worker_class"]
			counts[cls_w] = int(counts.get(cls_w, 0)) + int(ws["max_workers"])
	return counts


func has_gathering_city_housing() -> bool:
	for p in active_projects():
		if (
			is_city_side_account(p["owner_account"])
			and p["kind"] == KIND_HOUSING
			and p["status"] == STATUS_GATHERING_MATERIALS
		):
			return true
	return false


func has_in_progress_merchant_housing() -> bool:
	for p in active_projects():
		if (
			not is_city_side_account(p["owner_account"])
			and p["kind"] == KIND_HOUSING
		):
			return true
	return false


func has_in_progress_city_workshop_for_good(good_id: String) -> bool:
	for p in active_projects():
		if (
			is_city_side_account(p["owner_account"])
			and p["kind"] == KIND_WORKSHOP
			and p["workshop_spec"] != null
			and (p["workshop_spec"] as Dictionary)["output_good_id"] == good_id
		):
			return true
	return false


func has_counted_in_progress_workshop_for_good(good_id: String) -> bool:
	for p in counted_in_progress_projects():
		if (
			p["kind"] == KIND_WORKSHOP
			and p["workshop_spec"] != null
			and (p["workshop_spec"] as Dictionary)["output_good_id"] == good_id
		):
			return true
	return false


func has_rival_building_workshop_for_good(good_id: String) -> bool:
	for p in active_projects():
		if (
			not is_city_side_account(p["owner_account"])
			and p["kind"] == KIND_WORKSHOP
			and p["status"] == STATUS_BUILDING
			and p["workshop_spec"] != null
			and (p["workshop_spec"] as Dictionary)["output_good_id"] == good_id
		):
			return true
	return false


## 供 L4C ShipbuildingManager 步驟 9.5 禮讓本城尚在等料之城市建築工地（對齊 simulation.py L855-871）。
func has_gathering_city_construction_for_good(good_id: String) -> bool:
	for p in list_projects():
		if not is_city_side_account(p["owner_account"]):
			continue
		if p["status"] != STATUS_GATHERING_MATERIALS:
			continue
		if project_shortfall_of(p, good_id) > 0:
			return true
	return false


func export_save_state() -> Dictionary:
	return {
		"city_id": _city_id,
		"qty_scale": _qty_scale,
		"money_scale": _money_scale,
		"projects": _projects.duplicate(true),
		"active_project_ids": _active_project_ids.duplicate(true),
		"used_building_ids": _used_building_ids.duplicate(true),
		"used_workshop_ids": _used_workshop_ids.duplicate(true),
		"next_seq": _next_seq,
		"housing_zone_quota": _housing_zone_quota.export_save_state() if _housing_zone_quota != null else null,
	}


func restore_save_state(st: Dictionary) -> Dictionary:
	if String(st.get("city_id", "")) != _city_id or int(st.get("qty_scale", -1)) != _qty_scale or int(st.get("money_scale", -1)) != _money_scale:
		return {"ok": false, "error": "ConstructionManager 識別不符"}
	_projects = (st["projects"] as Dictionary).duplicate(true)
	for pid_v in _projects:
		var proj: Dictionary = _projects[pid_v]
		if not proj.has("fixed_gx"):
			proj["fixed_gx"] = -1
		if not proj.has("fixed_gy"):
			proj["fixed_gy"] = -1
		if not proj.has("fixed_facing"):
			proj["fixed_facing"] = ""
	_active_project_ids = (st["active_project_ids"] as Dictionary).duplicate(true)
	_used_building_ids = (st["used_building_ids"] as Dictionary).duplicate(true)
	_used_workshop_ids = (st["used_workshop_ids"] as Dictionary).duplicate(true)
	_next_seq = int(st["next_seq"])
	var hz_v: Variant = st.get("housing_zone_quota", null)
	if hz_v != null and _housing_zone_quota != null:
		var r: Dictionary = (_housing_zone_quota as HousingZoneQuota).restore_save_state(hz_v as Dictionary)
		if not bool(r.get("ok", false)):
			return r
	return {"ok": true}
