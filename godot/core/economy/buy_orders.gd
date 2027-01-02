extends RefCounted
## 泛用港口臨時收購單（PortBuyOrder）與港口收購簿（PortBuyOrderBook）之 Godot 4.8 純整數 1:1 移植。
##
## 規格來源：
##   - docs/design/economy_v15.md / Python src/silver_sim/buy_orders.py
##   - 單調版本號、動態隨行溢價與天花板夾制、防同城套利硬護欄（0% 稅亦不可套利）、
##     集中填滿優先序（有效高價 -> priority_rank -> created_day -> order_id）、
##     大數 BigInt／BigFrac 玩家餘額上限截斷與無狀態 record_buy_order_delivery 事件。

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
const Fleet = preload("res://core/shipping/fleet.gd")

## 錯誤識別常數（與 Python 例外類別名稱 1:1 對齊）。
const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"
const ERR_INSUFFICIENT_STOCK: String = "InsufficientStockError"
const ERR_NOT_DOCKED: String = "FleetNotDockedError"
const ERR_NOT_DOCKED_AT_PORT: String = "FleetNotDockedAtPortError"

## 用途分類常數（用途：急單分類；單位：列舉字串；來源：buy_orders.py L35-42 規格已定）。
const PURPOSE_CONSTRUCTION: String = "construction"
const PURPOSE_SHIPBUILDING: String = "shipbuilding"
const PURPOSE_DEFENSE: String = "defense"
const PURPOSE_RELIEF: String = "relief"
const PURPOSE_PLAYER_ORDER: String = "player_order"
const PURPOSE_OFFICIAL_PROCUREMENT: String = "official_procurement"
const VALID_PURPOSES: PackedStringArray = [
	PURPOSE_CONSTRUCTION,
	PURPOSE_SHIPBUILDING,
	PURPOSE_DEFENSE,
	PURPOSE_RELIEF,
	PURPOSE_PLAYER_ORDER,
	PURPOSE_OFFICIAL_PROCUREMENT,
]

## 允許掛立港口收購急單的帳戶類型（來源：buy_orders.py L68-74 規格已定）。
const ALLOWED_OWNER_TYPES: PackedStringArray = [
	"city",
	"city_lord",
	"city_treasury",
	"gov",
	"player",
	"trader",
	"dockyard",
]

## 施工急單子類白名單（來源：buy_orders.py L79-82 規格已定）。
const VALID_CONSTRUCTION_KINDS: PackedStringArray = ["housing", "workshop"]

## 急單編號規則常數（用途：自動生成單號；單位：序號與字元寬度；來源：buy_orders.py L254, L295 規格已定）。
const ORDER_ID_PREFIX: String = "pbo_"
const ORDER_ID_PAD_WIDTH: int = 6
const FIRST_SEQ: int = 1
const INITIAL_VERSION: int = 0
const MIN_QTY_SCALE: int = 1

## 分類帳備忘錄字首常數（用途：金流追蹤；單位：字串；來源：buy_orders.py L593-615 規格已定）。
const MEMO_BUY_ORDER: String = "buy_order:"
const MEMO_CITY_TAX: String = "buy_order_city_tax:"
const MEMO_GOV_TAX: String = "buy_order_tax:"
const MEMO_SEP: String = ":"

## 無狀態會計事件名稱常數（來源：accounting.py L845 / buy_orders.py L649 規格已定）。
const EVENT_BUY_ORDER_DELIVERY: String = "record_buy_order_delivery"

## 帳戶對索引常數（類型字串、實體編號）。
const ACCT_TYPE_POS: int = 0
const ACCT_ENTITY_POS: int = 1
const ACCT_PAIR_SIZE: int = 2
const NUM: int = 0
const DEN: int = 1

var _city_id: String = ""
var _qty_scale: int = 0
var _orders: Dictionary = {}
var _next_seq: int = FIRST_SEQ
var _version: int = INITIAL_VERSION
var _active_good_ids_sorted_cache: Variant = null
var _active_good_ids_set_cache: Variant = null
## 開發者審計開關（預設關閉；開啟時於買單交貨會計事件附上唯讀補充欄位，零影響黃金檔）。
static var audit_fields_enabled: bool = false


## 建立指定港口之急單簿；驗證失敗回傳 null 並透過 Int128Math 設定錯誤。
static func create(p_city_id: String, p_qty_scale: int) -> Variant:
	if p_city_id.is_empty():
		Int128Math._fail(ERR_VALUE)
		return null
	if p_qty_scale < MIN_QTY_SCALE:
		Int128Math._fail(ERR_VALUE)
		return null
	var book = new()
	book._city_id = p_city_id
	book._qty_scale = p_qty_scale
	return book


func city_id() -> String:
	return _city_id


func qty_scale() -> int:
	return _qty_scale


func version() -> int:
	return _version


func _bump_version() -> void:
	_version += 1
	_active_good_ids_sorted_cache = null
	_active_good_ids_set_cache = null


# ---------------------------------------------------------------- 共用解析與驗證輔助

static func _acct_ref_valid(acct_ref: Variant) -> bool:
	if not (acct_ref is Array):
		return false
	var a: Array = acct_ref
	if a.size() != ACCT_PAIR_SIZE:
		return false
	if typeof(a[ACCT_TYPE_POS]) != TYPE_STRING or typeof(a[ACCT_ENTITY_POS]) != TYPE_STRING:
		return false
	var t_str: String = a[ACCT_TYPE_POS]
	var ent: String = a[ACCT_ENTITY_POS]
	if ent.is_empty():
		return false
	return Ledger.ACCOUNT_TYPE_VALUES.find(t_str) >= 0


static func _copy_acct_ref(acct_ref: Array) -> Array:
	return [String(acct_ref[ACCT_TYPE_POS]), String(acct_ref[ACCT_ENTITY_POS])]


static func _acct_eq(a: Array, b: Array) -> bool:
	return a[ACCT_TYPE_POS] == b[ACCT_TYPE_POS] and a[ACCT_ENTITY_POS] == b[ACCT_ENTITY_POS]


static func _acct_ref_of(ledger: Ledger, idx: int) -> Array:
	return [Ledger.ACCOUNT_TYPE_VALUES[ledger.account_type_of(idx)], ledger.account_entity_of(idx)]


static func _to_big_frac(v: Variant) -> Array:
	if v is Array and BigFrac.is_valid(v):
		return BigFrac.make((v as Array)[NUM], (v as Array)[DEN])
	return BigFrac.from_variant(v)


static func _normalize_dest_warehouse_id(dest_wh: Variant) -> Variant:
	if dest_wh == null:
		return null
	if dest_wh is Warehouse:
		var wh_obj: Warehouse = dest_wh
		return {
			"owner_type": wh_obj.owner_type,
			"city_id": wh_obj.city_id,
			"owner_id": wh_obj.owner_id,
		}
	if dest_wh is Dictionary:
		var d: Dictionary = dest_wh
		if not (d.has("owner_type") and d.has("city_id") and d.has("owner_id")):
			Int128Math._fail(ERR_TYPE)
			return null
		var ot_raw: Variant = d["owner_type"]
		var ot_int: int = -1
		if typeof(ot_raw) == TYPE_INT:
			ot_int = ot_raw
		elif typeof(ot_raw) == TYPE_STRING:
			ot_int = Warehouse.OWNER_TYPE_VALUES.find(ot_raw)
		else:
			Int128Math._fail(ERR_TYPE)
			return null
		if ot_int < 0 or ot_int >= Warehouse.OWNER_TYPE_VALUES.size():
			Int128Math._fail(ERR_VALUE)
			return null
		var cid: Variant = d["city_id"]
		var oid: Variant = d["owner_id"]
		if typeof(cid) != TYPE_STRING or typeof(oid) != TYPE_STRING:
			Int128Math._fail(ERR_TYPE)
			return null
		if String(cid).is_empty() or String(oid).is_empty():
			Int128Math._fail(ERR_VALUE)
			return null
		return {
			"owner_type": ot_int,
			"city_id": String(cid),
			"owner_id": String(oid),
		}
	Int128Math._fail(ERR_TYPE)
	return null


static func make_warehouse_id(owner_type: int, p_city_id: String, owner_id: String) -> Dictionary:
	return {
		"owner_type": owner_type,
		"city_id": p_city_id,
		"owner_id": owner_id,
	}


static func _lookup_warehouse(warehouses: Variant, dest_id: Dictionary) -> Variant:
	if warehouses == null:
		return null
	if warehouses is WarehouseRegistry:
		var reg: WarehouseRegistry = warehouses
		var k: String = WarehouseRegistry.key_of(dest_id["owner_type"], dest_id["city_id"], dest_id["owner_id"])
		if not reg._warehouses.has(k):
			return null
		return reg._warehouses[k]
	if warehouses is Dictionary:
		var mp: Dictionary = warehouses
		var k2: String = WarehouseRegistry.key_of(dest_id["owner_type"], dest_id["city_id"], dest_id["owner_id"])
		if mp.has(k2):
			return mp[k2]
		var alt_k: String = "%s:%s:%s" % [Warehouse.OWNER_TYPE_VALUES[dest_id["owner_type"]], dest_id["city_id"], dest_id["owner_id"]]
		if mp.has(alt_k):
			return mp[alt_k]
	return null


# ---------------------------------------------------------------- PortBuyOrder 建構與不可變更新

## 建立並驗證單張港口臨時收購單（與 Python PortBuyOrder.__post_init__ 1:1 對齊）。
## 失敗設錯誤並回傳空字典 {}。
static func make_order(
		order_id: String,
		p_city_id: String,
		owner_account: Variant,
		purpose: String,
		target_id: String,
		good_id: String,
		remaining_qty_raw: int,
		max_unit_price: Variant,
		priority_rank: int,
		created_day: int,
		destination_warehouse_id: Variant = null,
		market_premium_multiplier: Variant = null,
		construction_kind: Variant = null,
		procurement_kind: Variant = null,
		expires_day: Variant = null,
		max_dynamic_unit_price: Variant = null) -> Dictionary:
	if order_id.is_empty() or p_city_id.is_empty() or target_id.is_empty() or good_id.is_empty():
		Int128Math._fail(ERR_VALUE)
		return {}
	if not _acct_ref_valid(owner_account):
		Int128Math._fail(ERR_TYPE)
		return {}
	var owner_ref: Array = _copy_acct_ref(owner_account as Array)
	if ALLOWED_OWNER_TYPES.find(owner_ref[ACCT_TYPE_POS]) < 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	if VALID_PURPOSES.find(purpose) < 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	var ckind: Variant = null
	if construction_kind != null:
		if typeof(construction_kind) != TYPE_STRING:
			Int128Math._fail(ERR_TYPE)
			return {}
		var ck_s: String = String(construction_kind)
		if VALID_CONSTRUCTION_KINDS.find(ck_s) < 0:
			Int128Math._fail(ERR_VALUE)
			return {}
		ckind = ck_s
	if remaining_qty_raw <= 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	if priority_rank < 0 or created_day < 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	Int128Math.clear_error()
	var max_px_bf: Array = _to_big_frac(max_unit_price)
	if max_px_bf.is_empty():
		return {}
	if BigFrac.sign_of(max_px_bf) <= 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	var dyn_bf: Variant = null
	if market_premium_multiplier != null:
		var m_bf: Array = _to_big_frac(market_premium_multiplier)
		if m_bf.is_empty():
			return {}
		if BigFrac.sign_of(m_bf) <= 0:
			Int128Math._fail(ERR_VALUE)
			return {}
		dyn_bf = m_bf
	var max_dyn_bf: Variant = null
	if max_dynamic_unit_price != null:
		var md_bf: Array = _to_big_frac(max_dynamic_unit_price)
		if md_bf.is_empty():
			return {}
		if BigFrac.sign_of(md_bf) <= 0:
			Int128Math._fail(ERR_VALUE)
			return {}
		max_dyn_bf = md_bf
	var pkind: Variant = null
	if procurement_kind != null and String(procurement_kind) != "":
		pkind = String(procurement_kind)
	var exp_day: Variant = null
	if expires_day != null and int(expires_day) >= 0:
		exp_day = int(expires_day)

	var norm_dest: Variant = null
	if purpose == PURPOSE_CONSTRUCTION or purpose == PURPOSE_SHIPBUILDING or purpose == PURPOSE_OFFICIAL_PROCUREMENT:
		if destination_warehouse_id != null:
			Int128Math._fail(ERR_VALUE)
			return {}
	else:
		if destination_warehouse_id == null:
			Int128Math._fail(ERR_VALUE)
			return {}
		norm_dest = _normalize_dest_warehouse_id(destination_warehouse_id)
		if norm_dest == null:
			return {}
		if (norm_dest as Dictionary)["city_id"] != p_city_id:
			Int128Math._fail(ERR_VALUE)
			return {}

	return {
		"order_id": order_id,
		"city_id": p_city_id,
		"owner_account": owner_ref,
		"purpose": purpose,
		"target_id": target_id,
		"good_id": good_id,
		"remaining_qty_raw": remaining_qty_raw,
		"max_unit_price": max_px_bf,
		"priority_rank": priority_rank,
		"created_day": created_day,
		"destination_warehouse_id": norm_dest,
		"market_premium_multiplier": dyn_bf,
		"construction_kind": ckind,
		"procurement_kind": pkind,
		"expires_day": exp_day,
		"max_dynamic_unit_price": max_dyn_bf,
	}


static func order_with_remaining_qty(order: Dictionary, new_qty_raw: int) -> Dictionary:
	return make_order(
		order["order_id"],
		order["city_id"],
		order["owner_account"],
		order["purpose"],
		order["target_id"],
		order["good_id"],
		new_qty_raw,
		order["max_unit_price"],
		order["priority_rank"],
		order["created_day"],
		order["destination_warehouse_id"],
		order["market_premium_multiplier"],
		order["construction_kind"],
		order.get("procurement_kind", null),
		order.get("expires_day", null),
		order.get("max_dynamic_unit_price", null)
	)


static func order_with_max_unit_price(order: Dictionary, new_max_unit_price: Variant) -> Dictionary:
	return make_order(
		order["order_id"],
		order["city_id"],
		order["owner_account"],
		order["purpose"],
		order["target_id"],
		order["good_id"],
		order["remaining_qty_raw"],
		new_max_unit_price,
		order["priority_rank"],
		order["created_day"],
		order["destination_warehouse_id"],
		order["market_premium_multiplier"],
		order["construction_kind"],
		order.get("procurement_kind", null),
		order.get("expires_day", null),
		order.get("max_dynamic_unit_price", null)
	)


# ---------------------------------------------------------------- 防同城套利與動態有效單價

## 計算防同城套利夾制後之當前有效收購單價（回傳約分 BigFrac；失敗回傳空陣列）。
static func effective_buy_order_unit_price(order: Dictionary, market: Market) -> Array:
	if order["city_id"] != market.city_id:
		Int128Math._fail(ERR_VALUE)
		return []
	var gid: String = order["good_id"]
	var price: Array = order["max_unit_price"]
	var stock_raw: int = market.max_buyable_quantity(gid)
	var ref_rate: PackedInt64Array = market.pricing_reference_rate.get(gid, IntFrac.zero())
	var is_spec: bool = market.is_specialty(gid)
	var raw_cur: Array = market.price_model.price_at_big(gid, stock_raw, ref_rate, is_spec)
	if raw_cur.is_empty():
		return []
	var cur_price: Array = BigFrac.make(raw_cur[NUM], raw_cur[DEN])
	if cur_price.is_empty():
		return []

	if order["market_premium_multiplier"] != null:
		var dyn: Array = BigFrac.mul(cur_price, order["market_premium_multiplier"])
		var ceil_px: Array = market.price_model.price_ceiling_big(gid)
		if not ceil_px.is_empty() and BigFrac.cmp(dyn, ceil_px) > 0:
			dyn = ceil_px
		var max_dyn_v: Variant = order.get("max_dynamic_unit_price", null)
		if max_dyn_v != null and BigFrac.cmp(dyn, max_dyn_v as Array) > 0:
			dyn = max_dyn_v as Array
		if BigFrac.cmp(dyn, price) > 0:
			price = dyn

	# 護欄一：若市場仍有現貨（stock > 0），有效單價受當前市價夾制（即使 0% 稅亦絕不獲利）。
	if stock_raw > 0 and BigFrac.cmp(cur_price, price) < 0:
		price = cur_price

	# 護欄二：若當日已有人於市場低價買貨，同步受當日最低買入價夾制防拉抬市價套利。
	var min_buy_today: PackedInt64Array = market.min_buy_price_today(gid)
	if not min_buy_today.is_empty():
		var min_buy_bf: Array = BigFrac.from_int_frac(min_buy_today)
		if BigFrac.cmp(min_buy_bf, price) < 0:
			price = min_buy_bf
	return price


# ---------------------------------------------------------------- PortBuyOrderBook 管理與查詢

## 建立並掛入一張新急單（失敗回傳空字典）。
func create_order(
		owner_account: Variant,
		purpose: String,
		target_id: String,
		good_id: String,
		quantity_raw: int,
		max_unit_price: Variant,
		priority_rank: int,
		created_day: int,
		destination_warehouse_id: Variant = null,
		p_order_id: Variant = null,
		market_premium_multiplier: Variant = null,
		construction_kind: Variant = null,
		procurement_kind: Variant = null,
		expires_day: Variant = null,
		max_dynamic_unit_price: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	var resolved_id: String = ""
	var auto_id: bool = p_order_id == null
	if auto_id:
		var seq: int = _next_seq
		resolved_id = "%s%s_%s" % [ORDER_ID_PREFIX, _city_id, str(seq).pad_zeros(ORDER_ID_PAD_WIDTH)]
		while _orders.has(resolved_id):
			seq += 1
			resolved_id = "%s%s_%s" % [ORDER_ID_PREFIX, _city_id, str(seq).pad_zeros(ORDER_ID_PAD_WIDTH)]
		_next_seq = seq
	else:
		if typeof(p_order_id) != TYPE_STRING:
			Int128Math._fail(ERR_TYPE)
			return {}
		resolved_id = String(p_order_id)

	var ord_dict: Dictionary = make_order(
		resolved_id,
		_city_id,
		owner_account,
		purpose,
		target_id,
		good_id,
		quantity_raw,
		max_unit_price,
		priority_rank,
		created_day,
		destination_warehouse_id,
		market_premium_multiplier,
		construction_kind,
		procurement_kind,
		expires_day,
		max_dynamic_unit_price
	)
	if ord_dict.is_empty():
		return {}
	var added: Dictionary = add_order(ord_dict)
	if added.is_empty():
		return {}
	if auto_id:
		_next_seq += 1
	return added


## 將既已驗證之急單掛入收購簿；重複單號、城市或比例不符時回傳空字典並設 ValueError。
func add_order(order: Dictionary) -> Dictionary:
	if order.is_empty():
		return {}
	var norm_ord: Dictionary = order
	if not order.has("city_id"):
		norm_ord = make_order(
			String(order.get("order_id", "")),
			_city_id,
			order.get("owner_account", null),
			String(order.get("purpose", "")),
			String(order.get("target_id", "")),
			String(order.get("good_id", "")),
			int(order.get("remaining_qty_raw", 0)),
			order.get("max_unit_price", null),
			int(order.get("priority_rank", 0)),
			int(order.get("created_day", 0)),
			order.get("destination_warehouse_id", null),
			order.get("market_premium_multiplier", null),
			order.get("construction_kind", null),
			order.get("procurement_kind", null),
			order.get("expires_day", null),
			order.get("max_dynamic_unit_price", null)
		)
		if norm_ord.is_empty():
			return {"ok": false, "error": Int128Math.take_error()}
	if norm_ord["city_id"] != _city_id:
		Int128Math._fail(ERR_VALUE)
		return {}
	var oid: String = norm_ord["order_id"]
	if _orders.has(oid):
		Int128Math._fail(ERR_VALUE)
		return {}
	_orders[oid] = norm_ord
	_bump_version()
	return norm_ord


func has_order(order_id: String) -> bool:
	return _orders.has(order_id)


func get_order(order_id: String) -> Dictionary:
	if not _orders.has(order_id):
		Int128Math._fail(ERR_KEY)
		return {}
	return _orders[order_id]


func is_empty() -> bool:
	return _orders.is_empty()


func sorted_active_good_ids() -> PackedStringArray:
	if _active_good_ids_sorted_cache != null:
		return _active_good_ids_sorted_cache
	if _orders.is_empty():
		_active_good_ids_sorted_cache = PackedStringArray()
		return _active_good_ids_sorted_cache
	var seen: Dictionary = {}
	for oid in _orders:
		seen[(_orders[oid] as Dictionary)["good_id"]] = true
	var arr: Array = seen.keys()
	arr.sort()
	var out: PackedStringArray = PackedStringArray()
	for gid in arr:
		out.append(gid)
	_active_good_ids_sorted_cache = out
	return out


func active_good_ids() -> Dictionary:
	if _active_good_ids_set_cache != null:
		return (_active_good_ids_set_cache as Dictionary).duplicate()
	var out: Dictionary = {}
	for gid in sorted_active_good_ids():
		out[gid] = true
	_active_good_ids_set_cache = out
	return out.duplicate()


func has_orders_for_good(good_id: String) -> bool:
	if _orders.is_empty():
		return false
	if _active_good_ids_set_cache == null:
		active_good_ids()
	return (_active_good_ids_set_cache as Dictionary).has(good_id)


static func _order_base_less(a: Dictionary, b: Dictionary) -> bool:
	if a["priority_rank"] != b["priority_rank"]:
		return a["priority_rank"] < b["priority_rank"]
	if a["created_day"] != b["created_day"]:
		return a["created_day"] < b["created_day"]
	return String(a["order_id"]) < String(b["order_id"])


func list_active_orders() -> Array:
	var out: Array = _orders.values()
	out.sort_custom(_order_base_less)
	return out


## 回傳本港指定貨物之有效急單，依集中填滿順序（有效單價降冪 -> priority_rank -> created_day -> order_id）排序。
func active_orders_for_good(good_id: String, market: Market, exclude_owner: Variant = null) -> Array:
	if market.city_id != _city_id:
		Int128Math._fail(ERR_VALUE)
		return []
	var has_excl: bool = exclude_owner != null
	var excl_ref: Array = []
	if has_excl:
		if not _acct_ref_valid(exclude_owner):
			Int128Math._fail(ERR_TYPE)
			return []
		excl_ref = exclude_owner as Array
	var wrapped: Array = []
	for oid in _orders:
		var o: Dictionary = _orders[oid]
		if o["good_id"] != good_id:
			continue
		if has_excl and _acct_eq(o["owner_account"], excl_ref):
			continue
		var eff: Array = effective_buy_order_unit_price(o, market)
		if eff.is_empty():
			return []
		wrapped.append({"order": o, "eff": eff})
	wrapped.sort_custom(func(wa: Dictionary, wb: Dictionary) -> bool:
		var c: int = BigFrac.cmp(wa["eff"], wb["eff"])
		if c != 0:
			return c > 0
		return _order_base_less(wa["order"], wb["order"]))
	var out: Array = []
	for w in wrapped:
		out.append(w["order"])
	return out


## 扣減收購單剩餘數量：
## 回傳 {"ok": true, "order": 更新後字典或 null（歸零撤單）}；qty_raw == 0 時保留原單且不遞增版本號。
func reduce_order(order_id: String, qty_raw: int) -> Dictionary:
	var order: Dictionary = get_order(order_id)
	if order.is_empty():
		return {"ok": false, "order": null}
	if qty_raw < 0:
		Int128Math._fail(ERR_VALUE)
		return {"ok": false, "order": null}
	if qty_raw == 0:
		return {"ok": true, "order": order}
	if qty_raw > order["remaining_qty_raw"]:
		Int128Math._fail(ERR_VALUE)
		return {"ok": false, "order": null}
	var new_rem: int = order["remaining_qty_raw"] - qty_raw
	if new_rem == 0:
		_orders.erase(order_id)
		_bump_version()
		return {"ok": true, "order": null}
	var updated: Dictionary = order_with_remaining_qty(order, new_rem)
	if updated.is_empty():
		return {"ok": false, "order": null}
	_orders[order_id] = updated
	_bump_version()
	return {"ok": true, "order": updated}


## 強制撤銷尚未收滿之急單；若存在則移除並遞增版本號且回傳原單，不存在則回傳 null（版本號不變）。
func cancel_order(order_id: String) -> Variant:
	if not _orders.has(order_id):
		return null
	var removed: Dictionary = _orders[order_id]
	_orders.erase(order_id)
	_bump_version()
	return removed


## 撤銷所有 expires_day <= day_index 之過期收購單並回傳清單。
func expire_orders_if_due(day_index: int) -> Array:
	var due_ids: Array = []
	for oid_v in _orders:
		var ord: Dictionary = _orders[oid_v]
		var ed_v: Variant = ord.get("expires_day", null)
		if ed_v != null and day_index >= int(ed_v):
			due_ids.append(String(oid_v))
	if due_ids.is_empty():
		return []
	due_ids.sort()
	var removed: Array = []
	for oid in due_ids:
		removed.append(_orders[oid])
		_orders.erase(oid)
	_bump_version()
	return removed


## 更新指定急單之最高收購單價並遞增版本號（保留其餘欄位）。失敗回傳空字典。
func update_order_max_unit_price(order_id: String, new_max_unit_price: Variant) -> Dictionary:
	var order: Dictionary = get_order(order_id)
	if order.is_empty():
		return {}
	var updated: Dictionary = order_with_max_unit_price(order, new_max_unit_price)
	if updated.is_empty():
		return {}
	_orders[order_id] = updated
	_bump_version()
	return updated


# ---------------------------------------------------------------- 報價、交貨與雙價檢視

## 試算向指定港口臨時急單交貨之有效單價、總金額、貿易稅拆帳與賣方淨收現。失敗回傳空字典。
func quote_delivery(order_id: String, qty_raw: int, market: Market, seller_account: Variant = null) -> Dictionary:
	var order: Dictionary = get_order(order_id)
	if order.is_empty():
		return {}
	if market.city_id != _city_id:
		Int128Math._fail(ERR_VALUE)
		return {}
	if qty_raw <= 0 or qty_raw > order["remaining_qty_raw"]:
		Int128Math._fail(ERR_VALUE)
		return {}
	var eff_price: Array = effective_buy_order_unit_price(order, market)
	if eff_price.is_empty():
		return {}
	var qty_bf: Array = BigFrac.make_ints(qty_raw, _qty_scale)
	var gross_bf: Array = BigFrac.mul(qty_bf, eff_price)
	var gross_raw: int = Pricing.big_frac_to_money_raw(
		gross_bf, market.ledger.money_scale, FixedPoint.MoneyRounding.CITY_PAYS)
	if Int128Math.last_error != "":
		return {}
	var tax_parts: Array = market.compute_trade_tax(gross_raw, seller_account)
	if tax_parts.is_empty():
		return {}
	var tax_raw: int = tax_parts[0]
	var city_tax_raw: int = tax_parts[1]
	var gov_tax_raw: int = tax_parts[2]
	return {
		"order_id": order["order_id"],
		"city_id": order["city_id"],
		"owner_account": _copy_acct_ref(order["owner_account"]),
		"purpose": order["purpose"],
		"target_id": order["target_id"],
		"good_id": order["good_id"],
		"qty_raw": qty_raw,
		"effective_unit_price": eff_price,
		"gross_amount_raw": gross_raw,
		"tax_amount_raw": tax_raw,
		"city_tax_raw": city_tax_raw,
		"gov_tax_raw": gov_tax_raw,
		"seller_net_cash_delta_raw": gross_raw - tax_raw,
	}


## 停港船隊向單張指定 PortBuyOrder 交貨（嚴格先檢核再原子轉帳、扣艙與更新去向）。
## 失敗設錯誤並回傳空字典；成功回傳交貨憑證（含無狀態 accounting_events）。
func execute_fleet_delivery_to_order(
		order_id: String,
		fleet: Variant,
		market: Market,
		round_index: int,
		qty_raw: int,
		warehouses: Variant = null,
		on_construction_delivery: Callable = Callable(),
		on_shipbuilding_delivery: Callable = Callable(),
		on_official_procurement_delivery: Callable = Callable()) -> Dictionary:
	Int128Math.clear_error()
	if fleet == null or not fleet.is_valid:
		Int128Math._fail(ERR_TYPE)
		return {}
	if fleet.status != Fleet.STATUS_DOCKED:
		Int128Math._fail(ERR_NOT_DOCKED)
		return {}
	if fleet.current_port_id != _city_id:
		Int128Math._fail(ERR_NOT_DOCKED_AT_PORT)
		return {}
	if market.city_id != _city_id:
		Int128Math._fail(ERR_VALUE)
		return {}
	var order: Dictionary = get_order(order_id)
	if order.is_empty():
		return {}
	if _acct_eq(order["owner_account"], fleet.owner_account_ref):
		Int128Math._fail(ERR_VALUE)
		return {}
	if fleet.cargo_hold.qty_scale != _qty_scale or qty_raw <= 0 or qty_raw > order["remaining_qty_raw"]:
		Int128Math._fail(ERR_VALUE)
		return {}
	var gid: String = order["good_id"]
	if qty_raw > fleet.cargo_hold.quantity_of(gid):
		Int128Math._fail(ERR_INSUFFICIENT_STOCK)
		return {}

	var purpose: String = order["purpose"]
	var dest_wh: Variant = null
	if purpose == PURPOSE_CONSTRUCTION:
		if not on_construction_delivery.is_valid():
			Int128Math._fail(ERR_VALUE)
			return {}
	elif purpose == PURPOSE_SHIPBUILDING:
		if not on_shipbuilding_delivery.is_valid():
			Int128Math._fail(ERR_VALUE)
			return {}
	elif purpose == PURPOSE_OFFICIAL_PROCUREMENT:
		if not on_official_procurement_delivery.is_valid():
			Int128Math._fail(ERR_VALUE)
			return {}
	else:
		if order["destination_warehouse_id"] == null:
			Int128Math._fail(ERR_KEY)
			return {}
		dest_wh = _lookup_warehouse(warehouses, order["destination_warehouse_id"])
		if dest_wh == null:
			Int128Math._fail(ERR_KEY)
			return {}

	var buyer_ref: Array = order["owner_account"]
	var buyer_type: int = Ledger.ACCOUNT_TYPE_VALUES.find(buyer_ref[ACCT_TYPE_POS])
	var buyer_idx: int = market.ledger.find_account(buyer_type, buyer_ref[ACCT_ENTITY_POS])
	if buyer_idx < 0:
		Int128Math._fail(ERR_KEY)
		return {}

	var quote: Dictionary = quote_delivery(order_id, qty_raw, market, fleet.owner_account_ref)
	if quote.is_empty():
		return {}

	var buyer_nature: int = (
		Ledger.ExpenseNature.ACTIVE
		if (buyer_type == Ledger.AccountType.PLAYER or buyer_type == Ledger.AccountType.TRADER)
		else Ledger.ExpenseNature.PASSIVE
	)
	var seller_idx: int = fleet.owner_account_idx
	var specs: Array = []
	if quote["gross_amount_raw"] > 0:
		specs.append(Ledger.make_spec(
			Ledger.MoneyFlowCategory.MARKET_TRADE,
			buyer_idx,
			seller_idx,
			quote["gross_amount_raw"],
			buyer_nature,
			MEMO_BUY_ORDER + order["order_id"] + MEMO_SEP + gid
		))
	if quote["city_tax_raw"] > 0:
		specs.append(Ledger.make_spec(
			Ledger.MoneyFlowCategory.TRADE_TAX,
			seller_idx,
			market.city_tax_idx,
			quote["city_tax_raw"],
			Ledger.ExpenseNature.PASSIVE,
			MEMO_CITY_TAX + order["order_id"] + MEMO_SEP + gid
		))
	if quote["gov_tax_raw"] > 0:
		specs.append(Ledger.make_spec(
			Ledger.MoneyFlowCategory.TRADE_TAX,
			seller_idx,
			market.gov_idx,
			quote["gov_tax_raw"],
			Ledger.ExpenseNature.PASSIVE,
			MEMO_GOV_TAX + order["order_id"] + MEMO_SEP + gid
		))

	market.ledger.transfer_atomic(round_index, specs)
	if Int128Math.last_error != "":
		return {}

	var wd: Array = fleet.cargo_hold.withdraw_with_ex_tax(gid, qty_raw)
	if wd.is_empty():
		return {}
	var seller_total_cogs_raw: int = wd[0]
	var seller_ex_tax_cogs_raw: int = wd[1]

	var all_events: Array = []
	if purpose == PURPOSE_CONSTRUCTION:
		var c_res: Variant = on_construction_delivery.call(order["target_id"], gid, qty_raw)
		if c_res is Dictionary and (c_res as Dictionary).has("accounting_events"):
			all_events.append_array((c_res as Dictionary)["accounting_events"])
		if Int128Math.last_error != "":
			return {}
	elif purpose == PURPOSE_SHIPBUILDING:
		var s_res: Variant = on_shipbuilding_delivery.call(
			order["target_id"], gid, qty_raw, quote["gross_amount_raw"])
		if s_res is Dictionary and (s_res as Dictionary).has("accounting_events"):
			all_events.append_array((s_res as Dictionary)["accounting_events"])
		if Int128Math.last_error != "":
			return {}
	elif purpose == PURPOSE_OFFICIAL_PROCUREMENT:
		pass
	else:
		var wh: Warehouse = dest_wh
		wh.deposit_with_total_cost(
			gid, qty_raw, quote["gross_amount_raw"], quote["gross_amount_raw"])
		if Int128Math.last_error != "":
			return {}

	var red_res: Dictionary = reduce_order(order_id, qty_raw)
	if not red_res.get("ok", false):
		return {}
	var order_closed: bool = red_res["order"] == null
	if purpose == PURPOSE_OFFICIAL_PROCUREMENT:
		on_official_procurement_delivery.call(
			order["order_id"],
			String(order.get("procurement_kind", "") if order.get("procurement_kind", null) != null else ""),
			gid,
			qty_raw,
			quote["gross_amount_raw"],
			order_closed
		)
	if not market.ledger.assert_conservation():
		return {}

	var pg_v: Variant = market.polity_governance()
	if pg_v != null and bool((pg_v as Object).call("enabled")):
		var base_tax_equiv_raw: int = FixedPoint.money_apply_rate(
			quote["gross_amount_raw"],
			market.trade_tax_rate[NUM],
			market.trade_tax_rate[DEN],
			FixedPoint.MoneyRounding.CITY_RECEIVES
		)
		if Int128Math.last_error != "":
			Int128Math.take_error()
		elif base_tax_equiv_raw > 0:
			var w_key: String = "market_trade"
			if purpose == PURPOSE_CONSTRUCTION or purpose == PURPOSE_SHIPBUILDING:
				w_key = "buy_order_city_or_ship"
			elif purpose == PURPOSE_OFFICIAL_PROCUREMENT:
				var pk_str: String = String(order.get("procurement_kind", "")) if order.get("procurement_kind", null) != null else ""
				if pk_str == "disaster_relief" or pk_str == "defense_mobilization":
					w_key = "buy_order_official_emergency"
				else:
					w_key = "buy_order_official_routine"
			elif purpose == PURPOSE_DEFENSE or purpose == PURPOSE_RELIEF:
				w_key = "buy_order_official_emergency"
			(pg_v as Object).call("record_contribution", _city_id, fleet.owner_account_ref, base_tax_equiv_raw, w_key)

	var ev_dict: Dictionary = {
		"kind": EVENT_BUY_ORDER_DELIVERY,
		"order_purpose_is_construction": purpose == PURPOSE_CONSTRUCTION,
		"order_purpose_is_shipbuilding": purpose == PURPOSE_SHIPBUILDING,
		"buyer_account": _copy_acct_ref(buyer_ref),
		"seller_account": _copy_acct_ref(fleet.owner_account_ref),
		"fleet_id": fleet.fleet_id,
		"city_account": _acct_ref_of(market.ledger, market.city_tax_idx),
		"gov_account": _acct_ref_of(market.ledger, market.gov_idx),
		"gross_amount_raw": quote["gross_amount_raw"],
		"city_tax_raw": quote["city_tax_raw"],
		"gov_tax_raw": quote["gov_tax_raw"],
		"seller_cogs_raw": seller_ex_tax_cogs_raw,
		"construction_kind": order["construction_kind"],
	}
	if purpose == PURPOSE_OFFICIAL_PROCUREMENT:
		ev_dict["order_purpose_is_official_procurement"] = true
	if audit_fields_enabled:
		ev_dict["city_id"] = _city_id
		ev_dict["order_id"] = String(order["order_id"])
		ev_dict["good_id"] = gid
		ev_dict["qty_raw"] = qty_raw
		ev_dict["seller_ex_tax_cogs_raw"] = seller_ex_tax_cogs_raw
		ev_dict["seller_total_cogs_raw"] = seller_total_cogs_raw
	all_events.append(ev_dict)

	return {
		"round_index": round_index,
		"fleet_id": fleet.fleet_id,
		"seller_account": _copy_acct_ref(fleet.owner_account_ref),
		"quote": quote,
		"order_closed": order_closed,
		"accounting_events": all_events,
	}


## 依集中優先序依次對本港有效 PortBuyOrder 交貨（玩家與 GOV 買單餘額截斷使用 BigInt 防止連乘溢位）。
## 成功回傳 {"ok": true, "receipts": [...], "accounting_events": [...]}；失敗回傳 {"ok": false, ...}。
func execute_fleet_delivery(
		fleet: Variant,
		market: Market,
		round_index: int,
		good_id: String,
		max_quantity_raw: int,
		warehouses: Variant = null,
		on_construction_delivery: Callable = Callable(),
		on_shipbuilding_delivery: Callable = Callable(),
		on_official_procurement_delivery: Callable = Callable()) -> Dictionary:
	Int128Math.clear_error()
	if fleet == null or not fleet.is_valid:
		Int128Math._fail(ERR_TYPE)
		return {"ok": false, "receipts": [], "accounting_events": []}
	if fleet.status != Fleet.STATUS_DOCKED:
		Int128Math._fail(ERR_NOT_DOCKED)
		return {"ok": false, "receipts": [], "accounting_events": []}
	if fleet.current_port_id != _city_id:
		Int128Math._fail(ERR_NOT_DOCKED_AT_PORT)
		return {"ok": false, "receipts": [], "accounting_events": []}
	if fleet.cargo_hold.qty_scale != _qty_scale or max_quantity_raw < 0:
		Int128Math._fail(ERR_VALUE)
		return {"ok": false, "receipts": [], "accounting_events": []}
	if max_quantity_raw > fleet.cargo_hold.quantity_of(good_id):
		Int128Math._fail(ERR_INSUFFICIENT_STOCK)
		return {"ok": false, "receipts": [], "accounting_events": []}
	if max_quantity_raw == 0:
		return {"ok": true, "receipts": [], "accounting_events": []}

	var ordered: Array = active_orders_for_good(good_id, market, fleet.owner_account_ref)
	if Int128Math.last_error != "":
		return {"ok": false, "receipts": [], "accounting_events": []}

	var remaining_raw: int = max_quantity_raw
	var receipts: Array = []
	var all_events: Array = []
	var player_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var trader_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var gov_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.GOV]

	for order in ordered:
		if remaining_raw == 0:
			break
		var deliver_raw: int = mini(remaining_raw, order["remaining_qty_raw"])
		var owner_ref: Array = order["owner_account"]
		var ot_str: String = String(owner_ref[ACCT_TYPE_POS])
		if ot_str == player_type_str or ot_str == trader_type_str or ot_str == gov_type_str:
			var b_type: int = (
				Ledger.AccountType.PLAYER
				if ot_str == player_type_str
				else (Ledger.AccountType.TRADER if ot_str == trader_type_str else Ledger.AccountType.GOV)
			)
			var buyer_idx: int = market.ledger.find_account(b_type, owner_ref[ACCT_ENTITY_POS])
			if buyer_idx < 0:
				Int128Math._fail(ERR_KEY)
				return {"ok": false, "receipts": [], "accounting_events": []}
			var avail_money_raw: int = market.ledger.balance_of(buyer_idx)
			if avail_money_raw <= 0:
				continue
			var eff_price: Array = effective_buy_order_unit_price(order, market)
			if eff_price.is_empty():
				return {"ok": false, "receipts": [], "accounting_events": []}
			if BigInt.sign_of(eff_price[NUM]) > 0:
				var avail_plus_1: PackedInt64Array = BigInt.add(BigInt.from_int(avail_money_raw), BigInt.from_int(1))
				var num_b: PackedInt64Array = BigInt.sub(
					BigInt.mul(BigInt.mul(avail_plus_1, BigInt.from_int(_qty_scale)), eff_price[DEN]),
					BigInt.from_int(1)
				)
				var den_b: PackedInt64Array = BigInt.mul(eff_price[NUM], BigInt.from_int(market.ledger.money_scale))
				var r_max_b: PackedInt64Array = BigInt.floor_div(num_b, den_b)
				if BigInt.sign_of(r_max_b) <= 0:
					continue
				if BigInt.cmp(r_max_b, BigInt.from_int(deliver_raw)) < 0:
					deliver_raw = BigInt.to_int(r_max_b)
		if deliver_raw <= 0:
			continue
		var held_raw: int = fleet.cargo_hold.quantity_of(good_id)
		if deliver_raw < held_raw and (deliver_raw % _qty_scale) != 0:
			var whole_raw: int = (deliver_raw / _qty_scale) * _qty_scale
			if whole_raw <= 0:
				continue
			deliver_raw = whole_raw

		var receipt: Dictionary = execute_fleet_delivery_to_order(
			order["order_id"],
			fleet,
			market,
			round_index,
			deliver_raw,
			warehouses,
			on_construction_delivery,
			on_shipbuilding_delivery,
			on_official_procurement_delivery
		)
		if receipt.is_empty():
			return {"ok": false, "receipts": [], "accounting_events": []}
		receipts.append(receipt)
		all_events.append_array(receipt["accounting_events"])
		remaining_raw -= deliver_raw

	return {"ok": true, "receipts": receipts, "accounting_events": all_events}


## 回傳港口市場介面單一貨物雙價檢視快照（急單最高有效價＋總剩餘需求量 vs 普通市場價）。
func inspect_market_sell_display(good_id: String, market: Market, exclude_owner: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	var stock_raw: int = market.max_buyable_quantity(good_id)
	var ref_rate: PackedInt64Array = market.pricing_reference_rate.get(good_id, IntFrac.zero())
	var is_spec: bool = market.is_specialty(good_id)
	var raw_normal: Array = market.price_model.price_at_big(good_id, stock_raw, ref_rate, is_spec)
	if raw_normal.is_empty():
		return {}
	var normal_bf: Array = BigFrac.make(raw_normal[NUM], raw_normal[DEN])
	var orders: Array = active_orders_for_good(good_id, market, exclude_owner)
	if Int128Math.last_error != "":
		return {}
	if orders.is_empty():
		return {
			"city_id": _city_id,
			"good_id": good_id,
			"normal_market_price": normal_bf,
			"urgent_remaining_qty_raw": 0,
			"urgent_top_unit_price": null,
		}
	var total_raw: int = 0
	for o in orders:
		total_raw += (o as Dictionary)["remaining_qty_raw"]
	var top_price: Array = effective_buy_order_unit_price(orders[0], market)
	if top_price.is_empty():
		return {}
	return {
		"city_id": _city_id,
		"good_id": good_id,
		"normal_market_price": normal_bf,
		"urgent_remaining_qty_raw": total_raw,
		"urgent_top_unit_price": top_price,
	}


func export_save_state() -> Dictionary:
	return {
		"city_id": _city_id,
		"qty_scale": _qty_scale,
		"orders": _orders.duplicate(true),
		"next_seq": _next_seq,
		"version": _version,
	}


func restore_save_state(st: Dictionary) -> Dictionary:
	if String(st.get("city_id", "")) != _city_id or int(st.get("qty_scale", -1)) != _qty_scale:
		return {"ok": false, "error": "BuyOrders 識別不符"}
	_orders = (st["orders"] as Dictionary).duplicate(true)
	_next_seq = int(st["next_seq"])
	_version = int(st["version"])
	_active_good_ids_sorted_cache = null
	_active_good_ids_set_cache = null
	return {"ok": true}
