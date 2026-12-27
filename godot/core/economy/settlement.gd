extends RefCounted
## 每日結算 Settlement：居民用貨與付款、工坊分料生產、施工補料、工資／租金／方案 A 地租、
## 結算末入庫與四帳市場結算、金錢＋貨物雙重守恆。與 Python src/silver_sim/settlement.py 逐步對應。
##
## 規格依據：economy_v15.md §3.2（結算順序）、§4（金錢流）、§5.4（居民付款鎖定市價）。
##
## 介面約定（與 Python 的差異，皆為刻意）：
##  - 帳戶以 Ledger 註冊索引傳遞；倉庫以 Warehouse 物件傳遞，倉庫鍵為 WarehouseRegistry.key_of 字串。
##  - 金額／數量一律 raw 整數；分數（市價、每人消耗、工資、租金）為 BigFrac［BigInt 分子, BigInt 分母］
##    或 IntFrac（PackedInt64Array），分母恆為正。乘以數量後的捨入一律以 BigInt 精確計算，與 Python Fraction 相同。
##  - 失敗以 Int128Math.last_error 設定 Python 例外類別名並回傳空字典（保留已寫入的狀態，與 Python 在同一步驟拋錯一致）。
##  - 回傳的報告字典即為會計歸集來源（欄位與 Python SettlementReport 一一對應；帳戶為 [類型字串, 實體ID]，
##    倉庫為 [類型字串, 城市ID, 擁有者ID]）；本模組不囤積任何內部事件佇列。
##  - 已知差異：round_index 必須 >= 0（Ledger 以 -1 代表「全期」）；Python 在沒有任何轉帳時允許負數回合。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const WarehouseRegistry = preload("res://core/economy/warehouse_registry.gd")
const Pricing = preload("res://core/economy/pricing.gd")

## 居民階層（規格已定：富 → 精 → 中 → 貧）。
enum ResidentClass { RICH, ELITE, MIDDLE, POOR }

## 與 Python ResidentClass.value 逐項對應。
const CLASS_VALUES: PackedStringArray = ["rich", "elite", "middle", "poor"]

## 規格已定（§3）：同一商品不足時，依富人 → 精英 → 中產 → 貧民順序供應。
const RESIDENT_SUPPLY_PRIORITY: Array[int] = [
	ResidentClass.RICH, ResidentClass.ELITE, ResidentClass.MIDDLE, ResidentClass.POOR,
]

## 規格已定（§2）：富人不參與就業。
const EMPLOYABLE_CLASSES: Array[int] = [ResidentClass.ELITE, ResidentClass.MIDDLE, ResidentClass.POOR]

## 工坊業主可為城市／城主／玩家（規格已定）。
const WORKSHOP_OWNER_TYPES: Array[int] = [
	Ledger.AccountType.CITY, Ledger.AccountType.CITY_LORD, Ledger.AccountType.PLAYER,
	Ledger.AccountType.TRADER,
]

const ERR_VALUE: String = "ValueError"
const ERR_KEY: String = "KeyError"
const ERR_INVENTORY: String = "InventoryConservationError"

## 工坊階層下限（tier >= 1，規格已定）。
const MIN_TIER: int = 1
## 工坊最少人數上限（max_workers >= 1，規格已定）。
const MIN_MAX_WORKERS: int = 1

# 金錢流備註前綴（與 Python memo 字串一致，會計歸集以此辨識）。
const MEMO_RESIDENT: String = "resident:"
const MEMO_WAGE: String = "wage:"
const MEMO_RENT: String = "rent:"
const MEMO_LAND_RENT_HOUSING: String = "land_rent:housing:"
const MEMO_LAND_RENT_WORKSHOP: String = "land_rent:workshop:"
const MEMO_WS_MARKET_IN: String = "ws_market_in:"
const MEMO_WS_MARKET_OUT: String = "ws_market_out:"
const MEMO_SEP: String = ":"

## Dictionary 複合鍵分隔符（內部用，非遊戲數值；避免 Godot 4 用 Array 當鍵產生參考比對失效）。
const KEY_SEP: String = "\u001f"
const KEY_SEP2: String = "\u001e"

# BigFrac 欄位。
const NUM: int = 0
const DEN: int = 1

# 工坊簽章欄位（locked, max, full_out_raw, in_key）。
const SIG_LOCKED: int = 0
const SIG_MAX: int = 1
const SIG_OUT: int = 2
const SIG_IN: int = 3

# 結算期間批次槽位暫存欄位（qty, cost, acct, touched）。
const LIVE_QTY: int = 0
const LIVE_COST: int = 1
const LIVE_ACCT: int = 2
const LIVE_TOUCHED: int = 3

# 同組工坊群組累加欄位。
const GA_WS_DAYS: int = 0
const GA_PROD_DAYS: int = 1
const GA_OUT: int = 2
const GA_MAT: int = 3
const GA_WAGE: int = 4
const GA_LOCKED: int = 5
const GA_MAX: int = 6
const GA_INPUTS: int = 7
const GA_TIER: int = 8
const GA_MKT_SETTLED: int = 9
const GA_MKT_OUT: int = 10
const GA_MKT_IN: int = 11
const GA_CITY_COGS: int = 12
const GA_LAND_RENT: int = 13
const GA_CAP_WAGE: int = 14
const GA_CAP_LAND_RENT: int = 15
const GA_SIZE: int = 16


# ================================================================ 共用小工具

static func _err() -> bool:
	return Int128Math.last_error != ""


static func _fail(kind: String) -> Dictionary:
	Int128Math._fail(kind)
	return {}


static func _acct_type_safe(led: Ledger, idx: int) -> int:
	if idx < 0 or idx >= led.account_count():
		return -1
	return led.account_type_of(idx)


static func wh_key(wh: Warehouse) -> String:
	return WarehouseRegistry.key_of(wh.owner_type, wh.city_id, wh.owner_id)


static func _wh_rec(wh: Warehouse) -> Array:
	return [Warehouse.OWNER_TYPE_VALUES[wh.owner_type], wh.city_id, wh.owner_id]


static func _acct_rec(led: Ledger, idx: int) -> Array:
	return [Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(idx)], led.account_entity_of(idx)]


## 帳戶排序（與 Python AccountId order=True 相同：類型字串 → 實體 ID）。
static func _acct_less(led: Ledger, a: int, b: int) -> bool:
	var ta: String = Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(a)]
	var tb: String = Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(b)]
	if ta != tb:
		return ta < tb
	return led.account_entity_of(a) < led.account_entity_of(b)


static func _wh_less(a: Warehouse, b: Warehouse) -> bool:
	var ta: String = Warehouse.OWNER_TYPE_VALUES[a.owner_type]
	var tb: String = Warehouse.OWNER_TYPE_VALUES[b.owner_type]
	if ta != tb:
		return ta < tb
	if a.city_id != b.city_id:
		return a.city_id < b.city_id
	return a.owner_id < b.owner_id


## 穩定排序（與 Python sorted 相同：相等鍵保持原順序）。
static func _stable_sorted(items: Array, less: Callable) -> Array:
	var idx: Array = []
	for i in range(items.size()):
		idx.append(i)
	idx.sort_custom(func(a: int, b: int) -> bool:
		if less.call(items[a], items[b]):
			return true
		if less.call(items[b], items[a]):
			return false
		return a < b)
	var out: Array = []
	for i in idx:
		out.append(items[i])
	return out


# ---------------------------------------------------------------- BigFrac（分母恆正、已約分）

static func _bf_make(n: PackedInt64Array, d: PackedInt64Array) -> Array:
	var g: PackedInt64Array = BigInt.gcd(n, d)
	if BigInt.is_zero(g):
		return [BigInt.zero(), BigInt.from_int(1)]
	return [BigInt.floor_div(n, g), BigInt.floor_div(d, g)]


static func bf_of_int(n: int, d: int) -> Array:
	return _bf_make(BigInt.from_int(n), BigInt.from_int(d))


## 接受 BigFrac 或 IntFrac。
static func as_bf(v: Variant) -> Array:
	if v is PackedInt64Array:
		return [BigInt.from_int(v[NUM]), BigInt.from_int(v[DEN])]
	return v


static func _bf_add(a: Array, b: Array) -> Array:
	return _bf_make(
		BigInt.add(BigInt.mul(a[NUM], b[DEN]), BigInt.mul(b[NUM], a[DEN])),
		BigInt.mul(a[DEN], b[DEN]))


static func _bf_mul(a: Array, b: Array) -> Array:
	return _bf_make(BigInt.mul(a[NUM], b[NUM]), BigInt.mul(a[DEN], b[DEN]))


static func _bf_div(a: Array, b: Array) -> Array:
	return _bf_make(BigInt.mul(a[NUM], b[DEN]), BigInt.mul(a[DEN], b[NUM]))


static func _bf_cmp(a: Array, b: Array) -> int:
	return BigInt.cmp(BigInt.mul(a[NUM], b[DEN]), BigInt.mul(b[NUM], a[DEN]))


static func _bf_scaled_floor(f: Array, scale: int) -> int:
	return BigInt.to_int(BigInt.floor_div(BigInt.mul(f[NUM], BigInt.from_int(scale)), f[DEN]))


## floor／ceil(a_raw × f × scale_mul ÷ scale_div)：f 為 BigFrac，全程 BigInt 精確計算。
static func _mul_frac_scaled(a_raw: int, f: Array, scale_mul: int, scale_div: int, ceil_mode: bool) -> int:
	var n: PackedInt64Array = BigInt.mul(BigInt.mul_ints([a_raw, scale_mul]), f[NUM])
	var d: PackedInt64Array = BigInt.mul(f[DEN], BigInt.from_int(scale_div))
	var q: PackedInt64Array = BigInt.ceil_div(n, d) if ceil_mode else BigInt.floor_div(n, d)
	return BigInt.to_int(q)


# ================================================================ 居民需求

## 各階層對每種商品的應得需求（向上捨入至最小貨物單位）。
## populations: {階層: 人口}；per_capita: {階層: {貨物: 分數}}。回傳 {階層: {貨物: raw}}；失敗回傳空字典。
static func compute_resident_class_demands(populations: Dictionary, per_capita: Dictionary, qty_scale: int) -> Dictionary:
	var result: Dictionary = {}
	for cls in RESIDENT_SUPPLY_PRIORITY:
		var pop: int = populations.get(cls, 0)
		if pop < 0:
			return _fail(ERR_VALUE)
		var goods_cfg: Dictionary = per_capita.get(cls, {})
		var keys: Array = goods_cfg.keys()
		keys.sort()
		var cls_demands: Dictionary = {}
		for good_id in keys:
			var pc: Array = as_bf(goods_cfg[good_id])
			if BigInt.sign_of(pc[NUM]) < 0:
				return _fail(ERR_VALUE)
			if pop == 0 or BigInt.is_zero(pc[NUM]):
				cls_demands[good_id] = 0
			else:
				var n: PackedInt64Array = BigInt.mul(BigInt.mul_ints([pop, qty_scale]), pc[NUM])
				var raw: int = BigInt.to_int(BigInt.ceil_div(n, pc[DEN]))
				if _err():
					return {}
				cls_demands[good_id] = raw
		result[cls] = cls_demands
	return result


## 彙總各階層應得需求為 {貨物: raw}（依貨物字典序）。
static func aggregate_resident_entitled_demands(class_demands: Dictionary) -> Dictionary:
	var totals: Dictionary = {}
	for cls in RESIDENT_SUPPLY_PRIORITY:
		var goods_map: Dictionary = class_demands.get(cls, {})
		for good_id in goods_map:
			totals[good_id] = totals.get(good_id, 0) + goods_map[good_id]
	var keys: Array = totals.keys()
	keys.sort()
	var out: Dictionary = {}
	for k in keys:
		out[k] = totals[k]
	return out


# ================================================================ 規格建構與驗證（對應 Python dataclass __post_init__）

## 驗證並建立工坊規格；失敗回傳空字典並設 ValueError。raw 欄位：
## workshop_id, owner_account(索引), warehouse(Warehouse), worker_class, locked_workers, max_workers,
## is_mothballed, output_good_id, full_output_qty(raw), full_input_demands([[貨物, raw]]), recipe_id(""=未指定), tier。
static func make_workshop_spec(led: Ledger, d: Dictionary) -> Dictionary:
	if String(d["workshop_id"]).is_empty():
		return _fail(ERR_VALUE)
	if not (_acct_type_safe(led, d["owner_account"]) in WORKSHOP_OWNER_TYPES):
		return _fail(ERR_VALUE)
	if not (d["worker_class"] in EMPLOYABLE_CLASSES):
		return _fail(ERR_VALUE)
	if d["max_workers"] < MIN_MAX_WORKERS:
		return _fail(ERR_VALUE)
	if d["locked_workers"] < 0 or d["locked_workers"] > d["max_workers"]:
		return _fail(ERR_VALUE)
	if d["full_output_qty"] <= 0:
		return _fail(ERR_VALUE)
	if d["tier"] < MIN_TIER:
		return _fail(ERR_VALUE)
	var out: Dictionary = d.duplicate()
	if String(out["recipe_id"]).is_empty():
		out["recipe_id"] = out["output_good_id"]
	return out


## 驗證並建立住宅入住規格：owner_account, residents_by_class([[階層, 人數]]),
## zone_residents_by_class([[區環, [[階層, 人數]], 棟數, 床位]])。
static func make_housing_spec(led: Ledger, d: Dictionary) -> Dictionary:
	if not (_acct_type_safe(led, d["owner_account"]) in WORKSHOP_OWNER_TYPES):
		return _fail(ERR_VALUE)
	for pair in d["residents_by_class"]:
		if pair[1] < 0:
			return _fail(ERR_VALUE)
	return d


# ================================================================ 主流程

## 單輪每日結算。p 鍵：round_index, city_account, city_warehouse, warehouses{鍵→Warehouse}, ledger,
## locked_market_prices{貨物→分數}, locked_populations{階層→人}, per_capita_consumption, workshops[], housing_occupancies[],
## wages_by_class{階層→分數}, rents_by_class{階層→分數}, construction_pull_callback(Callable|無效),
## precomputed_class_demands(null|{階層→{貨物→raw}}), land_rent_charges[]。
## 成功回傳報告字典；失敗回傳空字典並設錯誤（已寫入狀態保留，與 Python 相同）。
static func run_daily_settlement(p: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var led: Ledger = p["ledger"]
	var round_index: int = p["round_index"]
	var city_account: int = p["city_account"]
	var city_wh: Warehouse = p["city_warehouse"]
	var warehouses: Dictionary = p["warehouses"]
	if _acct_type_safe(led, city_account) != Ledger.AccountType.CITY:
		return _fail(ERR_VALUE)
	if city_wh.owner_type != Warehouse.OwnerType.CITY:
		return _fail(ERR_VALUE)
	var city_wkey: String = wh_key(city_wh)
	if not warehouses.has(city_wkey):
		return _fail(ERR_VALUE)
	if round_index < 0:
		return _fail(ERR_VALUE)

	var qty_scale: int = city_wh.qty_scale
	var money_scale: int = led.money_scale
	var prices: Dictionary = {}
	for gid in p["locked_market_prices"]:
		prices[gid] = as_bf(p["locked_market_prices"][gid])

	# === 0. 結算開始快照 ===
	var sorted_whs: Array = _stable_sorted(warehouses.values(), _wh_less)
	var start_stocks: Dictionary = {}
	var resident_used: Dictionary = {}
	var workshop_inputs: Dictionary = {}
	var construction_used: Dictionary = {}
	var new_outputs: Dictionary = {}
	for wh in sorted_whs:
		var k: String = wh_key(wh)
		var snap: Dictionary = {}
		for gid in wh.list_goods():
			snap[gid] = wh.quantity_of(gid)
		start_stocks[k] = snap
		resident_used[k] = {}
		workshop_inputs[k] = {}
		construction_used[k] = {}
		new_outputs[k] = {}

	# === 1. 居民用貨與付款（富 → 精 → 中 → 貧） ===
	var class_demands: Dictionary
	var pre: Variant = p.get("precomputed_class_demands", null)
	if pre != null:
		class_demands = pre
	else:
		class_demands = compute_resident_class_demands(p["locked_populations"], p["per_capita_consumption"], qty_scale)
		if _err():
			return {}
	var resident_records: Array = []
	var city_res_used: Dictionary = resident_used[city_wkey]
	var total_resident_payment: int = 0
	var total_resident_cogs: int = 0
	for cls in RESIDENT_SUPPLY_PRIORITY:
		var demands_for_cls: Dictionary = class_demands.get(cls, {})
		var good_ids: Array = demands_for_cls.keys()
		good_ids.sort()
		for good_id in good_ids:
			var demanded: int = demands_for_cls[good_id]
			if demanded == 0:
				continue
			var available: int = city_wh.quantity_of(good_id)
			var supplied: int = demanded if available >= demanded else available
			var satisfied: bool = supplied == demanded
			var payment: int = 0
			var res_cogs: int = 0
			if supplied > 0:
				if not prices.has(good_id):
					return _fail(ERR_KEY)
				var wd: Array = city_wh.withdraw_with_accounting(good_id, supplied)
				if _err():
					return {}
				res_cogs = wd[1]
				city_res_used[good_id] = city_res_used.get(good_id, 0) + supplied
				# §4.3 & §5.4：城市收款向上捨入，採用結算開始鎖定市價。
				payment = _mul_frac_scaled(supplied, prices[good_id], money_scale, qty_scale, true)
				if _err():
					return {}
				if payment > 0:
					led.transfer(round_index, Ledger.make_spec(
						Ledger.MoneyFlowCategory.RESIDENT_PAYMENT, Ledger.MARS_POOL_INDEX, city_account, payment,
						Ledger.ExpenseNature.PASSIVE, MEMO_RESIDENT + CLASS_VALUES[cls] + MEMO_SEP + good_id))
					if _err():
						return {}
				total_resident_payment += payment
				total_resident_cogs += res_cogs
			resident_records.append({
				"resident_class": CLASS_VALUES[cls],
				"good_id": good_id,
				"demanded": demanded,
				"supplied": supplied,
				"satisfied": satisfied,
				"payment": payment,
				"accounting_cogs_raw": res_cogs,
			})

	# === 2. 工坊用料與生產（新產出暫存於 buffer，結算末才入庫） ===
	var workshops: Array = p["workshops"]
	var is_sorted: bool = true
	var prev_id: String = ""
	for ws in workshops:
		if ws["workshop_id"] < prev_id:
			is_sorted = false
			break
		prev_id = ws["workshop_id"]
	var sorted_workshops: Array = workshops
	if not is_sorted:
		sorted_workshops = _stable_sorted(workshops, func(a: Dictionary, b: Dictionary) -> bool:
			return a["workshop_id"] < b["workshop_id"])

	var active_by_wh: Dictionary = {}
	for ws in sorted_workshops:
		var wk: String = wh_key(ws["warehouse"])
		if not warehouses.has(wk):
			return _fail(ERR_KEY)
		if not ws["is_mothballed"] and ws["locked_workers"] > 0:
			if not active_by_wh.has(wk):
				active_by_wh[wk] = []
			active_by_wh[wk].append(ws)

	var ctx: Dictionary = {
		"qty_scale": qty_scale,
		"production_buffer": {},
	}
	var active_whs: Array = []
	for wk in active_by_wh:
		active_whs.append(warehouses[wk])
	active_whs = _stable_sorted(active_whs, _wh_less)
	for wh in active_whs:
		var wk2: String = wh_key(wh)
		if not _produce_in_warehouse(ctx, wh, active_by_wh[wk2], workshop_inputs[wk2]):
			return {}
	var production_buffer: Dictionary = ctx["production_buffer"]

	# === 3. 既有在建工地當日自倉補料 ===
	var cb: Callable = p.get("construction_pull_callback", Callable())
	if cb.is_valid():
		var pulled: Dictionary = cb.call(warehouses)
		if _err():
			return {}
		for wk3 in pulled:
			if not warehouses.has(wk3):
				return _fail(ERR_KEY)
			var c_map: Dictionary = construction_used[wk3]
			var goods_pulled: Dictionary = pulled[wk3]
			for gid in goods_pulled:
				var q: int = goods_pulled[gid]
				if q < 0:
					return _fail(ERR_VALUE)
				if q > 0:
					c_map[gid] = c_map.get(gid, 0) + q

	# === 4. 工資、租金、方案 A 地租 ===
	var wages_by_class: Dictionary = p["wages_by_class"]
	var wage_cache: Dictionary = {}
	var wages_paid_by_ws: Dictionary = {}
	for ws in sorted_workshops:
		if ws["is_mothballed"] or ws["locked_workers"] == 0:
			wages_paid_by_ws[ws["workshop_id"]] = 0
			continue
		var w_key: String = "%d%s%d" % [ws["worker_class"], KEY_SEP, ws["locked_workers"]]
		var wage: Variant = wage_cache.get(w_key, null)
		if wage == null:
			if not wages_by_class.has(ws["worker_class"]):
				return _fail(ERR_KEY)
			# 城市／玩家採同套規則：付款向下捨入至最小貨幣單位。
			wage = _mul_frac_scaled(ws["locked_workers"], as_bf(wages_by_class[ws["worker_class"]]), money_scale, 1, false)
			if _err():
				return {}
			wage_cache[w_key] = wage
		wages_paid_by_ws[ws["workshop_id"]] = wage
		if wage > 0:
			led.transfer(round_index, Ledger.make_spec(
				Ledger.MoneyFlowCategory.WAGE, ws["owner_account"], Ledger.MARS_POOL_INDEX, wage,
				Ledger.ExpenseNature.PASSIVE, MEMO_WAGE + ws["workshop_id"]))
			if _err():
				return {}

	var rent_payments: Array = []
	var housing_zone_rows: Array = []
	if not _settle_rents(led, round_index, money_scale, p, rent_payments, housing_zone_rows):
		return {}

	var land_rent_records: Array = []
	var unit_land_rent: Dictionary = {}
	if not _settle_land_rent(led, round_index, p.get("land_rent_charges", []), land_rent_records, unit_land_rent):
		return {}

	# === 5. 結算末入庫、四帳市場結算、群組小計 ===
	var workshop_records: Array = []
	var batched_deposits: Dictionary = {}
	var group_accum: Dictionary = {}
	var mkt_out_cache: Dictionary = {}
	var mkt_in_cache: Dictionary = {}
	for ws in sorted_workshops:
		var wages_paid: int = wages_paid_by_ws[ws["workshop_id"]]
		var resolved_recipe: String = ws["recipe_id"] if ws["recipe_id"] != "" else ws["output_good_id"]
		var ws_wh: Warehouse = ws["warehouse"]
		var is_market_settled: bool = ws["owner_account"] != city_account and wh_key(ws_wh) == city_wkey
		var ws_owner_type: int = led.account_type_of(ws["owner_account"])
		var is_absorption_costed: bool = (not is_market_settled) and (ws_owner_type == Ledger.AccountType.PLAYER or ws_owner_type == Ledger.AccountType.TRADER)
		var ws_lr: int = unit_land_rent.get("%d%s%d" % [ws["owner_account"], KEY_SEP, ws["tier"]], 0)
		var ws_mkt_out: int = 0
		var ws_mkt_in: int = 0
		var ws_city_cogs: int = 0
		var ws_cap_wages: int = 0
		var ws_cap_lr: int = 0
		var act_raw: int = 0
		var m_cost: int = 0
		var consumed: Array = []
		var locked_w: int = 0 if ws["is_mothballed"] else ws["locked_workers"]
		if production_buffer.has(ws["workshop_id"]):
			var buf: Dictionary = production_buffer[ws["workshop_id"]]
			act_raw = buf["output"]
			consumed = buf["consumed"]
			m_cost = buf["mat_cost"]
			var acct_mat: int = buf["acct_mat_cost"]
			if is_market_settled:
				ws_city_cogs = acct_mat
				for inp in consumed:
					var iq: int = inp[1]
					if iq <= 0:
						continue
					var ck: String = "%s%s%d" % [inp[0], KEY_SEP, iq]
					if not mkt_in_cache.has(ck):
						if not prices.has(inp[0]):
							return _fail(ERR_KEY)
						mkt_in_cache[ck] = _mul_frac_scaled(iq, prices[inp[0]], money_scale, qty_scale, true)
						if _err():
							return {}
					ws_mkt_in += mkt_in_cache[ck]
				if act_raw > 0:
					var ok: String = "%s%s%d" % [ws["output_good_id"], KEY_SEP, act_raw]
					if not mkt_out_cache.has(ok):
						if not prices.has(ws["output_good_id"]):
							return _fail(ERR_KEY)
						mkt_out_cache[ok] = _mul_frac_scaled(act_raw, prices[ws["output_good_id"]], money_scale, qty_scale, false)
						if _err():
							return {}
					ws_mkt_out = mkt_out_cache[ok]
			if act_raw > 0:
				var trad: int
				var acct_dep: int
				if is_market_settled:
					trad = ws_mkt_out
					acct_dep = ws_mkt_out
				elif is_absorption_costed:
					ws_cap_wages = wages_paid
					ws_cap_lr = ws_lr
					trad = m_cost + wages_paid + ws_lr
					acct_dep = acct_mat + wages_paid + ws_lr
				else:
					trad = m_cost + wages_paid
					acct_dep = acct_mat
				var dep_key: String = "%s%s%s" % [wh_key(ws_wh), KEY_SEP, ws["output_good_id"]]
				if not batched_deposits.has(dep_key):
					batched_deposits[dep_key] = {"wh": ws_wh, "good": ws["output_good_id"], "acc": [act_raw, trad, acct_dep]}
				else:
					var acc: Array = batched_deposits[dep_key]["acc"]
					acc[0] += act_raw
					acc[1] += trad
					acc[2] += acct_dep
				var out_map: Dictionary = new_outputs[wh_key(ws_wh)]
				out_map[ws["output_good_id"]] = out_map.get(ws["output_good_id"], 0) + act_raw

		workshop_records.append({
			"workshop_id": ws["workshop_id"],
			"output_good_id": ws["output_good_id"],
			"output_quantity": act_raw,
			"inputs_consumed": consumed,
			"material_cost": ws_mkt_in if is_market_settled else m_cost,
			"wages_paid": wages_paid,
			"locked_workers": locked_w,
			"recipe_id": resolved_recipe,
			"owner_account": _acct_rec(led, ws["owner_account"]),
			"max_workers": ws["max_workers"],
			"is_mothballed": ws["is_mothballed"],
			"tier": ws["tier"],
			"market_settled": is_market_settled,
			"market_output_revenue_raw": ws_mkt_out,
			"market_input_cost_raw": ws_mkt_in,
			"city_warehouse_input_cogs_raw": ws_city_cogs,
			"workshop_land_rent_raw": ws_lr,
			"capitalized_wages_raw": ws_cap_wages,
			"capitalized_land_rent_raw": ws_cap_lr,
		})

		var g_key: Array = [ws["owner_account"], resolved_recipe, ws["output_good_id"]]
		var g_key_str: String = "%d%s%s%s%s" % [ws["owner_account"], KEY_SEP, resolved_recipe, KEY_SEP, ws["output_good_id"]]
		var eff_mat: int = ws_mkt_in if is_market_settled else m_cost
		var prod_inc: int = 1 if act_raw > 0 else 0
		var grp: Array
		if not group_accum.has(g_key_str):
			grp = []
			grp.resize(GA_SIZE)
			grp[GA_WS_DAYS] = 0
			grp[GA_PROD_DAYS] = 0
			grp[GA_OUT] = 0
			grp[GA_MAT] = 0
			grp[GA_WAGE] = 0
			grp[GA_LOCKED] = 0
			grp[GA_MAX] = 0
			grp[GA_INPUTS] = {}
			grp[GA_TIER] = ws["tier"]
			grp[GA_MKT_SETTLED] = is_market_settled
			grp[GA_MKT_OUT] = 0
			grp[GA_MKT_IN] = 0
			grp[GA_CITY_COGS] = 0
			grp[GA_LAND_RENT] = 0
			grp[GA_CAP_WAGE] = 0
			grp[GA_CAP_LAND_RENT] = 0
			group_accum[g_key_str] = {"key": g_key, "vals": grp}
		else:
			grp = group_accum[g_key_str]["vals"]
		grp[GA_WS_DAYS] += 1
		grp[GA_PROD_DAYS] += prod_inc
		grp[GA_OUT] += act_raw
		grp[GA_MAT] += eff_mat
		grp[GA_WAGE] += wages_paid
		grp[GA_LOCKED] += locked_w
		grp[GA_MAX] += ws["max_workers"]
		var inp_map: Dictionary = grp[GA_INPUTS]
		for inp2 in consumed:
			if inp2[1] > 0:
				inp_map[inp2[0]] = inp_map.get(inp2[0], 0) + inp2[1]
		grp[GA_MKT_OUT] += ws_mkt_out
		grp[GA_MKT_IN] += ws_mkt_in
		grp[GA_CITY_COGS] += ws_city_cogs
		grp[GA_LAND_RENT] += ws_lr
		grp[GA_CAP_WAGE] += ws_cap_wages
		grp[GA_CAP_LAND_RENT] += ws_cap_lr

	var dep_entries: Array = batched_deposits.values()
	dep_entries = _stable_sorted(dep_entries, func(a: Dictionary, b: Dictionary) -> bool:
		if _wh_less(a["wh"], b["wh"]):
			return true
		if _wh_less(b["wh"], a["wh"]):
			return false
		return a["good"] < b["good"])
	for de in dep_entries:
		var acc2: Array = de["acc"]
		de["wh"].deposit_with_total_cost(de["good"], acc2[0], acc2[1], acc2[2])
		if _err():
			return {}

	var group_entries: Array = group_accum.values()
	group_entries = _stable_sorted(group_entries, func(a: Dictionary, b: Dictionary) -> bool:
		var ka: Array = a["key"]
		var kb: Array = b["key"]
		if ka[0] != kb[0]:
			return _acct_less(led, ka[0], kb[0])
		if ka[1] != kb[1]:
			return ka[1] < kb[1]
		return ka[2] < kb[2])
	var group_summaries: Array = []
	for ge in group_entries:
		var gkey: Array = ge["key"]
		var gv: Array = ge["vals"]
		if gv[GA_MKT_SETTLED]:
			if gv[GA_MKT_IN] > 0:
				led.transfer(round_index, Ledger.make_spec(
					Ledger.MoneyFlowCategory.MARKET_TRADE, gkey[0], city_account, gv[GA_MKT_IN],
					Ledger.ExpenseNature.PASSIVE, MEMO_WS_MARKET_IN + gkey[1]))
				if _err():
					return {}
			if gv[GA_MKT_OUT] > 0:
				led.transfer(round_index, Ledger.make_spec(
					Ledger.MoneyFlowCategory.MARKET_TRADE, city_account, gkey[0], gv[GA_MKT_OUT],
					Ledger.ExpenseNature.PASSIVE, MEMO_WS_MARKET_OUT + gkey[1]))
				if _err():
					return {}
		var inp_keys: Array = gv[GA_INPUTS].keys()
		inp_keys.sort()
		var inp_rows: Array = []
		for ik in inp_keys:
			inp_rows.append([ik, gv[GA_INPUTS][ik]])
		group_summaries.append({
			"owner_account": _acct_rec(led, gkey[0]),
			"recipe_id": gkey[1],
			"output_good_id": gkey[2],
			"workshop_days": gv[GA_WS_DAYS],
			"producing_days": gv[GA_PROD_DAYS],
			"output_qty_raw": gv[GA_OUT],
			"material_cost_raw": gv[GA_MAT],
			"wages_paid_raw": gv[GA_WAGE],
			"locked_worker_days": gv[GA_LOCKED],
			"max_worker_days": gv[GA_MAX],
			"inputs_consumed_raw": inp_rows,
			"tier": gv[GA_TIER],
			"market_settled": gv[GA_MKT_SETTLED],
			"market_output_revenue_raw": gv[GA_MKT_OUT],
			"market_input_cost_raw": gv[GA_MKT_IN],
			"city_warehouse_input_cogs_raw": gv[GA_CITY_COGS],
			"workshop_land_rent_raw": gv[GA_LAND_RENT],
			"capitalized_wages_raw": gv[GA_CAP_WAGE],
			"capitalized_land_rent_raw": gv[GA_CAP_LAND_RENT],
		})

	# === 6. 雙重守恆自動驗算 ===
	var money_report: Dictionary = led.verify_conservation(round_index)
	if _err():
		return {}
	led.assert_conservation()
	if _err():
		return {}

	var inv_records: Array = []
	for wh in sorted_whs:
		var wk6: String = wh_key(wh)
		var r_map: Dictionary = resident_used[wk6]
		var w_map: Dictionary = workshop_inputs[wk6]
		var c_map2: Dictionary = construction_used[wk6]
		var n_map: Dictionary = new_outputs[wk6]
		var all_goods: Dictionary = {}
		for gid in wh.list_goods():
			all_goods[gid] = true
		for m in [start_stocks[wk6], r_map, w_map, c_map2, n_map]:
			for gid in m:
				all_goods[gid] = true
		var goods_sorted: Array = all_goods.keys()
		goods_sorted.sort()
		for gid in goods_sorted:
			var s_start: int = start_stocks[wk6].get(gid, 0)
			var r_val: int = r_map.get(gid, 0)
			var w_val: int = w_map.get(gid, 0)
			var c_val: int = c_map2.get(gid, 0)
			var n_val: int = n_map.get(gid, 0)
			var s_end: int = wh.quantity_of(gid)
			if s_start - r_val - w_val - c_val + n_val != s_end:
				return _fail(ERR_INVENTORY)
			inv_records.append({
				"warehouse_id": _wh_rec(wh),
				"good_id": gid,
				"start_stock": s_start,
				"resident_used": r_val,
				"workshop_inputs": w_val,
				"construction_used": c_val,
				"new_output": n_val,
				"end_stock": s_end,
			})

	return {
		"round_index": round_index,
		"resident_records": resident_records,
		"workshop_records": workshop_records,
		"rent_payments": rent_payments,
		"money_conservation": money_report,
		"inventory_conservation": inv_records,
		"total_resident_payment_raw": total_resident_payment,
		"total_resident_accounting_cogs_raw": total_resident_cogs,
		"workshop_group_summaries": group_summaries,
		"land_rent_records": land_rent_records,
		"housing_rent_by_owner_zone_raw": housing_zone_rows,
	}


# ================================================================ 步驟 2：單一倉庫工坊分料生產

static func _positive_inputs_sorted(demands: Array) -> Array:
	var sorted_d: Array = _stable_sorted(demands, func(a: Array, b: Array) -> bool:
		return a[0] < b[0])
	var out: Array = []
	for d in sorted_d:
		if d[1] > 0:
			out.append([d[0], d[1]])
	return out


static func _sig_key(locked_w: int, max_w: int, full_out: int, in_key: Array) -> String:
	var parts: PackedStringArray = PackedStringArray()
	for gi in in_key:
		parts.append("%s%s%d" % [gi[0], KEY_SEP2, gi[1]])
	return "%d%s%d%s%d%s%s" % [locked_w, KEY_SEP, max_w, KEY_SEP, full_out, KEY_SEP, KEY_SEP2.join(parts)]


## 同一倉庫內：簽章群組共算產能與原料需求 → 短缺按比例向下取整分料 → 瓶頸產出 → 依 workshop_id 順序逐座純整數扣帳。
static func _produce_in_warehouse(ctx: Dictionary, wh: Warehouse, ws_list: Array, wh_in_raw: Dictionary) -> bool:
	var qty_scale: int = ctx["qty_scale"]
	var buffer: Dictionary = ctx["production_buffer"]
	var ws_sig_keys: Array[String] = []
	var unique_sig_keys: Array[String] = []
	var sig_data: Dictionary = {}
	var group_counts: Dictionary = {}
	for ws in ws_list:
		var demands: Array = ws["full_input_demands"]
		var in_key: Array = []
		if demands.size() == 1:
			if demands[0][1] > 0:
				in_key = [[demands[0][0], demands[0][1]]]
		elif demands.size() > 1:
			in_key = _positive_inputs_sorted(demands)
		var sig: Array = [ws["locked_workers"], ws["max_workers"], ws["full_output_qty"], in_key]
		var sk: String = _sig_key(ws["locked_workers"], ws["max_workers"], ws["full_output_qty"], in_key)
		ws_sig_keys.append(sk)
		var prev_cnt: int = group_counts.get(sk, 0)
		if prev_cnt == 0:
			unique_sig_keys.append(sk)
			sig_data[sk] = sig
		group_counts[sk] = prev_cnt + 1

	var sig_max_out: Dictionary = {}
	var sig_demands: Dictionary = {}
	var total_demand: Dictionary = {}
	for sk in unique_sig_keys:
		var sig: Array = sig_data[sk]
		var cnt: int = group_counts[sk]
		var den_big: PackedInt64Array = BigInt.mul_ints([qty_scale, sig[SIG_MAX]])
		sig_max_out[sk] = _bf_make(BigInt.mul_ints([sig[SIG_OUT], sig[SIG_LOCKED]]), den_big)
		var dmap: Dictionary = {}
		for gi in sig[SIG_IN]:
			var d_frac: Array = _bf_make(BigInt.mul_ints([gi[1], sig[SIG_LOCKED]]), den_big)
			dmap[gi[0]] = d_frac
			var prev: Array = total_demand.get(gi[0], bf_of_int(0, 1))
			total_demand[gi[0]] = _bf_add(prev, _bf_mul(d_frac, bf_of_int(cnt, 1)))
		sig_demands[sk] = dmap

	# 2b. 短缺原料按需求比例分配（向下取整；餘料留庫不重分）。
	var sig_alloc_frac: Dictionary = {}
	var sig_alloc_cap: Dictionary = {}
	for sk in unique_sig_keys:
		sig_alloc_frac[sk] = {}
		sig_alloc_cap[sk] = {}
	var tgoods: Array = total_demand.keys()
	tgoods.sort()
	for gid in tgoods:
		var total_d: Array = total_demand[gid]
		var avail_raw: int = wh.quantity_of(gid)
		var avail_frac: Array = bf_of_int(avail_raw, qty_scale)
		var enough: bool = _bf_cmp(avail_frac, total_d) >= 0
		for sk in unique_sig_keys:
			if not sig_demands[sk].has(gid):
				continue
			var d_i: Array = sig_demands[sk][gid]
			if enough:
				sig_alloc_frac[sk][gid] = d_i
				sig_alloc_cap[sk][gid] = avail_raw
			else:
				var share_frac: Array = _bf_mul(avail_frac, _bf_div(d_i, total_d))
				var share_raw: int = _bf_scaled_floor(share_frac, qty_scale)
				if _err():
					return false
				sig_alloc_frac[sk][gid] = bf_of_int(share_raw, qty_scale)
				sig_alloc_cap[sk][gid] = share_raw

	# 2c-1. 每組簽章共算瓶頸比例、取整產出與目標扣料量。
	var sig_plan: Dictionary = {}
	for sk in unique_sig_keys:
		var sig: Array = sig_data[sk]
		var ratio: Array = bf_of_int(1, 1)
		var dmap2: Dictionary = sig_demands[sk]
		for gid in dmap2:
			var d_i2: Array = dmap2[gid]
			if BigInt.sign_of(d_i2[NUM]) > 0:
				var cand: Array = _bf_div(sig_alloc_frac[sk][gid], d_i2)
				if _bf_cmp(cand, ratio) < 0:
					ratio = cand
		var actual_output: int = _bf_scaled_floor(_bf_mul(sig_max_out[sk], ratio), qty_scale)
		if _err():
			return false
		var wants: Array = []
		if actual_output > 0 and not sig[SIG_IN].is_empty():
			for gi in sig[SIG_IN]:
				var needed: int = Int128Math.mul_div_ceil(gi[1], actual_output, sig[SIG_OUT])
				if _err():
					return false
				var cap_raw: int = sig_alloc_cap[sk][gi[0]]
				var want_raw: int = needed if needed <= cap_raw else cap_raw
				if want_raw > 0:
					wants.append([gi[0], want_raw])
		sig_plan[sk] = {"output": actual_output, "wants": wants}

	# 2c-2. 嚴防 1 分錢漂移：緊湊純整數迴圈依 workshop_id 順序逐座扣帳後一次寫回倉庫。
	var live_slots: Dictionary = {}
	for i in range(ws_list.size()):
		var ws: Dictionary = ws_list[i]
		var plan: Dictionary = sig_plan[ws_sig_keys[i]]
		var actual_out: int = plan["output"]
		var wants2: Array = plan["wants"]
		if actual_out == 0 or wants2.is_empty():
			buffer[ws["workshop_id"]] = {"output": actual_out, "consumed": [], "mat_cost": 0, "acct_mat_cost": 0}
			continue
		var mat_cost: int = 0
		var acct_mat_cost: int = 0
		var consumed: Array = []
		for w in wants2:
			var gid2: String = w[0]
			var want_raw2: int = w[1]
			if not live_slots.has(gid2):
				var st0: PackedInt64Array = wh.export_slot_raw_state(gid2)
				live_slots[gid2] = [st0[0], st0[1], st0[2], 0]
			var st: Array = live_slots[gid2]
			var cur_qty: int = st[LIVE_QTY]
			if cur_qty <= 0:
				continue
			var actual_in: int = want_raw2 if want_raw2 <= cur_qty else cur_qty
			st[LIVE_TOUCHED] = 1
			var w_cost: int
			var w_acct: int
			if cur_qty == actual_in:
				w_cost = st[LIVE_COST]
				w_acct = st[LIVE_ACCT]
				st[LIVE_QTY] = 0
				st[LIVE_COST] = 0
				st[LIVE_ACCT] = 0
			else:
				w_cost = Int128Math.mul_div_floor(st[LIVE_COST], actual_in, cur_qty)
				w_acct = Int128Math.mul_div_floor(st[LIVE_ACCT], actual_in, cur_qty)
				if _err():
					return false
				st[LIVE_QTY] = cur_qty - actual_in
				st[LIVE_COST] -= w_cost
				st[LIVE_ACCT] -= w_acct
			mat_cost += w_cost
			acct_mat_cost += w_acct
			wh_in_raw[gid2] = wh_in_raw.get(gid2, 0) + actual_in
			consumed.append([gid2, actual_in])
		buffer[ws["workshop_id"]] = {
			"output": actual_out, "consumed": consumed, "mat_cost": mat_cost, "acct_mat_cost": acct_mat_cost,
		}

	for gid3 in live_slots:
		var st3: Array = live_slots[gid3]
		if st3[LIVE_TOUCHED] != 0:
			wh.commit_slot_raw_state(gid3, st3[LIVE_QTY], st3[LIVE_COST], st3[LIVE_ACCT])
			if _err():
				return false
	return true


# ================================================================ 步驟 4：租金與方案 A 地租

static func _settle_rents(led: Ledger, round_index: int, money_scale: int, p: Dictionary, rent_payments: Array, zone_rows: Array) -> bool:
	var rents_by_class: Dictionary = p["rents_by_class"]
	var occs: Array = _stable_sorted(p["housing_occupancies"], func(a: Dictionary, b: Dictionary) -> bool:
		return _acct_less(led, a["owner_account"], b["owner_account"]))
	for occ in occs:
		var total_rent: Array = bf_of_int(0, 1)
		for pair in occ["residents_by_class"]:
			if pair[1] == 0:
				continue
			if not rents_by_class.has(pair[0]):
				Int128Math._fail(ERR_KEY)
				return false
			total_rent = _bf_add(total_rent, _bf_mul(bf_of_int(pair[1], 1), as_bf(rents_by_class[pair[0]])))
		var rent_raw: int = _bf_scaled_ceil(total_rent, money_scale)
		if _err():
			return false
		if rent_raw > 0:
			led.transfer(round_index, Ledger.make_spec(
				Ledger.MoneyFlowCategory.RENT, Ledger.MARS_POOL_INDEX, occ["owner_account"], rent_raw,
				Ledger.ExpenseNature.PASSIVE, MEMO_RENT + led.account_entity_of(occ["owner_account"])))
			if _err():
				return false
		rent_payments.append([_acct_rec(led, occ["owner_account"]), rent_raw])

		var zones: Array = occ.get("zone_residents_by_class", [])
		if zones.is_empty():
			continue
		# zone_alloc 項目：[區環, 下取整 raw, 棟數, 床位, 餘數 BigFrac]
		var zone_alloc: Array = []
		var floor_sum: int = 0
		for z in zones:
			var z_frac: Array = bf_of_int(0, 1)
			for pair in z[1]:
				if pair[1] > 0:
					if not rents_by_class.has(pair[0]):
						Int128Math._fail(ERR_KEY)
						return false
					z_frac = _bf_add(z_frac, _bf_mul(bf_of_int(pair[1], 1), as_bf(rents_by_class[pair[0]])))
			var scaled: Array = _bf_mul(z_frac, bf_of_int(money_scale, 1))
			var z_floor_big: PackedInt64Array = BigInt.floor_div(scaled[NUM], scaled[DEN])
			var z_floor: int = BigInt.to_int(z_floor_big)
			if _err():
				return false
			var z_rem: Array = _bf_make(
				BigInt.sub(scaled[NUM], BigInt.mul(z_floor_big, scaled[DEN])), scaled[DEN])
			zone_alloc.append([z[0], z_floor, z[2], z[3], z_rem])
			floor_sum += z_floor
		var extra: int = rent_raw - floor_sum
		if extra > 0 and not zone_alloc.is_empty():
			var order: Array = []
			for i in range(zone_alloc.size()):
				order.append(i)
			order.sort_custom(func(a: int, b: int) -> bool:
				var c: int = _bf_cmp(zone_alloc[a][4], zone_alloc[b][4])
				if c != 0:
					return c > 0
				return a < b)
			var q_extra: int = extra / zone_alloc.size()
			var r_extra: int = extra % zone_alloc.size()
			for pos in range(order.size()):
				var inc: int = q_extra + (1 if pos < r_extra else 0)
				if inc > 0:
					zone_alloc[order[pos]][1] += inc
		elif extra < 0:
			var deficit: int = -extra
			var order2: Array = []
			for i in range(zone_alloc.size()):
				order2.append(i)
			order2.sort_custom(func(a: int, b: int) -> bool:
				var c: int = _bf_cmp(zone_alloc[a][4], zone_alloc[b][4])
				if c != 0:
					return c < 0
				return a < b)
			for idx in order2:
				if deficit <= 0:
					break
				var zw: int = zone_alloc[idx][1]
				var deduct: int = deficit if zw >= deficit else zw
				if deduct > 0:
					zone_alloc[idx][1] = zw - deduct
					deficit -= deduct
		for za in zone_alloc:
			zone_rows.append([_acct_rec(led, occ["owner_account"]), za[0], za[1], za[2], za[3]])
	return true


static func _bf_scaled_ceil(f: Array, scale: int) -> int:
	return BigInt.to_int(BigInt.ceil_div(BigInt.mul(f[NUM], BigInt.from_int(scale)), f[DEN]))


static func _settle_land_rent(led: Ledger, round_index: int, charges: Array, records: Array, unit_land_rent: Dictionary) -> bool:
	if charges.is_empty():
		return true
	var sorted_charges: Array = _stable_sorted(charges, func(a: Dictionary, b: Dictionary) -> bool:
		if a["owner_account"] != b["owner_account"]:
			return _acct_less(led, a["owner_account"], b["owner_account"])
		if a["recipient_account"] != b["recipient_account"]:
			return _acct_less(led, a["recipient_account"], b["recipient_account"])
		return false)
	for spec in sorted_charges:
		var owner: int = spec["owner_account"]
		var recipient: int = spec["recipient_account"]
		if owner == recipient:
			continue
		var h_rows: Array = []
		var h_total: int = 0
		for z in spec["housing_charges_by_zone"]:
			if z[2] < 0 or z[3] < 0 or z[1] < 0:
				Int128Math._fail(ERR_VALUE)
				return false
			h_total += z[1]
			h_rows.append([z[0], z[1], z[2], z[3]])
		var w_rows: Array = []
		var w_total: int = 0
		for t in spec["workshop_charges_by_tier"]:
			if t[2] < 0:
				Int128Math._fail(ERR_VALUE)
				return false
			if t[2] > 0 and t[1] > 0:
				unit_land_rent["%d%s%d" % [owner, KEY_SEP, t[0]]] = t[1]
			var amt: int = t[1] * t[2]
			w_total += amt
			w_rows.append([t[0], amt, t[2]])
		if h_total > 0:
			led.transfer(round_index, Ledger.make_spec(
				Ledger.MoneyFlowCategory.LAND_RENT, owner, recipient, h_total,
				Ledger.ExpenseNature.PASSIVE, MEMO_LAND_RENT_HOUSING + led.account_entity_of(owner)))
			if _err():
				return false
		if w_total > 0:
			led.transfer(round_index, Ledger.make_spec(
				Ledger.MoneyFlowCategory.LAND_RENT, owner, recipient, w_total,
				Ledger.ExpenseNature.PASSIVE, MEMO_LAND_RENT_WORKSHOP + led.account_entity_of(owner)))
			if _err():
				return false
		records.append({
			"owner_account": _acct_rec(led, owner),
			"recipient_account": _acct_rec(led, recipient),
			"housing_land_rent_raw": h_total,
			"workshop_land_rent_raw": w_total,
			"housing_land_rent_by_zone_raw": h_rows,
			"workshop_land_rent_by_tier_raw": w_rows,
		})
	return true
