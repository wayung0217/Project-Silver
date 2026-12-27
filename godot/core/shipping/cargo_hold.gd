extends RefCounted
## 船隊共用混裝貨艙 CargoHold 與單位佔艙／貨齡輔助（與 Python src/silver_sim/fleet.py L345–616 一一對應）。
##
## 雙成本桶（規格 economy_v15.md §4.4 / §7.7）：
##   - total_cost_raw：業務含稅總成本（市場買入含貿易稅；倉船互搬照原均價移轉）。
##   - ex_tax_cost_raw：平行會計不含稅成本（僅計貨款成交額；供船隊賣出 COGS 與財務報表使用）。
## 槽位儲存：_slots[good_id] = PackedInt64Array([qty_raw, total_cost_raw, ex_tax_cost_raw])。
## 貨齡儲存：_lot_ages[good_id] = PackedInt64Array([hops_held, first_loaded_tick])。
## 注意（Godot 4 值語意）：修改槽位或貨齡後一律顯式寫回字典。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_INSUFFICIENT_STOCK: String = "InsufficientStockError"

## 槽位欄位索引（數量、含稅總成本、不含稅會計成本）。
const SLOT_QTY: int = 0
const SLOT_COST: int = 1
const SLOT_EX_TAX: int = 2
const SLOT_SIZE: int = 3

## 貨齡欄位索引（跳港站數、首次裝船 tick）。
const AGE_HOPS: int = 0
const AGE_FIRST_TICK: int = 1
const AGE_SIZE: int = 2

## 未單獨指定不含稅成本時，沿用 total_cost_raw（對應 Python None）。
const EX_TAX_SAME_AS_TOTAL: int = -1

const NUM: int = 0
const DEN: int = 1

var is_valid: bool = true
var qty_scale: int = 0
var money_scale: int = 0
var _slots: Dictionary = {}
var _lot_ages: Dictionary = {}


func _init(p_qty_scale: int, p_money_scale: int) -> void:
	if p_qty_scale < 1 or p_money_scale < 1:
		is_valid = false
		Int128Math._fail(ERR_VALUE)
		return
	qty_scale = p_qty_scale
	money_scale = p_money_scale


static func _to_int_frac(v: Variant) -> PackedInt64Array:
	if v is PackedInt64Array:
		var pf: PackedInt64Array = v
		if pf.size() == 2:
			return pf
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	if v is Array:
		var a: Array = v
		if a.size() == 2 and typeof(a[0]) == TYPE_INT and typeof(a[1]) == TYPE_INT:
			return IntFrac.make(a[0], a[1])
		Int128Math._fail(ERR_TYPE)
		return PackedInt64Array()
	Int128Math._fail(ERR_TYPE)
	return PackedInt64Array()


## 查詢單一貨物之單位佔艙空間係數，並驗證結果嚴格大於 0；失敗回傳空陣列並設錯誤。
static func resolve_good_cargo_space(good_id: String, per_good_spaces: Variant, default_space: Variant) -> PackedInt64Array:
	var raw_val: Variant = default_space
	if per_good_spaces != null:
		var mp: Dictionary = per_good_spaces
		if mp.has(good_id):
			raw_val = mp[good_id]
	var sp: PackedInt64Array = _to_int_frac(raw_val)
	if not IntFrac.is_valid(sp):
		return PackedInt64Array()
	if IntFrac.sign(sp) <= 0:
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	return sp


## 建立 CargoLotAge（[hops_held, first_loaded_tick]）；負值設 ValueError 並回傳空陣列。
static func make_lot_age(hops_held: int, first_loaded_tick: int) -> PackedInt64Array:
	if hops_held < 0 or first_loaded_tick < 0:
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	return PackedInt64Array([hops_held, first_loaded_tick])


# ---------------------------------------------------------------- 查詢

func _slot_or_empty(good_id: String) -> PackedInt64Array:
	if _slots.has(good_id):
		return _slots[good_id]
	return PackedInt64Array([0, 0, 0])


func quantity_of(good_id: String) -> int:
	return _slot_or_empty(good_id)[SLOT_QTY]


static func floor_whole_unit_raw(qty_raw: int, p_qty_scale: int) -> int:
	if qty_raw <= 0 or p_qty_scale < 1:
		return 0
	return (qty_raw / p_qty_scale) * p_qty_scale


func whole_units_of(good_id: String) -> int:
	if qty_scale < 1:
		return 0
	return quantity_of(good_id) / qty_scale


func total_cost_of(good_id: String) -> int:
	var s: PackedInt64Array = _slot_or_empty(good_id)
	return 0 if s[SLOT_QTY] == 0 else s[SLOT_COST]


func ex_tax_cost_raw_of(good_id: String) -> int:
	var s: PackedInt64Array = _slot_or_empty(good_id)
	return 0 if s[SLOT_QTY] == 0 else s[SLOT_EX_TAX]


func total_ex_tax_inventory_value_raw() -> int:
	var total: int = 0
	for gid in _slots:
		var s: PackedInt64Array = _slots[gid]
		if s[SLOT_QTY] > 0:
			total += s[SLOT_EX_TAX]
	return total


func avg_unit_cost_of(good_id: String) -> PackedInt64Array:
	var q: int = quantity_of(good_id)
	if q == 0:
		return IntFrac.zero()
	return IntFrac.div(IntFrac.make(total_cost_of(good_id), money_scale), IntFrac.make(q, qty_scale))


func slot_of(good_id: String) -> PackedInt64Array:
	return PackedInt64Array([quantity_of(good_id), total_cost_of(good_id), ex_tax_cost_raw_of(good_id)])


func list_goods() -> PackedStringArray:
	var keys: Array = _slots.keys()
	keys.sort()
	return PackedStringArray(keys)


func list_active_goods() -> PackedStringArray:
	var keys: Array = []
	for gid in _slots:
		var s: PackedInt64Array = _slots[gid]
		if s[SLOT_QTY] > 0:
			keys.append(gid)
	keys.sort()
	return PackedStringArray(keys)


func has_active_cargo() -> bool:
	for gid in _slots:
		var s: PackedInt64Array = _slots[gid]
		if s[SLOT_QTY] > 0:
			return true
	return false


## 回傳 PackedInt64Array([hops_held, first_loaded_tick])，無紀錄時回傳 null。
func lot_age_of(good_id: String) -> Variant:
	if not _lot_ages.has(good_id):
		return null
	var age: PackedInt64Array = _lot_ages[good_id]
	return PackedInt64Array([age[AGE_HOPS], age[AGE_FIRST_TICK]])


## 以 BigFrac 精確累加目前總已佔用艙位（避免多種貨物佔艙係數分母連乘溢位）。
func used_cargo_space_big(per_good_spaces: Variant, default_space: Variant) -> Array:
	var total: Array = BigFrac.zero()
	for gid in list_active_goods():
		var sp: PackedInt64Array = resolve_good_cargo_space(gid, per_good_spaces, default_space)
		if sp.is_empty():
			return []
		var qty_bf: Array = BigFrac.make_ints(quantity_of(gid), qty_scale)
		var sp_bf: Array = BigFrac.from_int_frac(sp)
		total = BigFrac.add(total, BigFrac.mul(qty_bf, sp_bf))
	return total


## 依各貨單位佔艙係數計算目前總已佔用艙位（IntFrac）；超出 int64 設 OverflowError。
func used_cargo_space(per_good_spaces: Variant, default_space: Variant) -> PackedInt64Array:
	var total: Array = used_cargo_space_big(per_good_spaces, default_space)
	if total.is_empty():
		return PackedInt64Array()
	var n: int = BigInt.to_int(total[NUM])
	var d: int = BigInt.to_int(total[DEN])
	if Int128Math.last_error != "":
		return PackedInt64Array()
	return IntFrac.make(n, d)


# ---------------------------------------------------------------- 入艙與出艙

## 累加總成本入艙；平行記錄不含稅會計成本；保留較舊貨齡以防無限重置。
## 失敗時回傳空陣列並設定 Int128Math.last_error。
func deposit_with_total_cost(
		good_id: String,
		qty_raw: int,
		total_cost_raw: int,
		loaded_tick: int = 0,
		source_lot_age: Variant = null,
		ex_tax_cost_raw: int = EX_TAX_SAME_AS_TOTAL) -> PackedInt64Array:
	if qty_raw <= 0 or loaded_tick < 0 or total_cost_raw < 0:
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	var added_ex_tax: int = total_cost_raw
	if ex_tax_cost_raw != EX_TAX_SAME_AS_TOTAL:
		if ex_tax_cost_raw < 0:
			Int128Math._fail(ERR_VALUE)
			return PackedInt64Array()
		added_ex_tax = ex_tax_cost_raw

	var incoming_age: PackedInt64Array
	if source_lot_age == null:
		incoming_age = PackedInt64Array([0, loaded_tick])
	elif source_lot_age is PackedInt64Array and (source_lot_age as PackedInt64Array).size() == AGE_SIZE:
		var sa: PackedInt64Array = source_lot_age
		if sa[AGE_HOPS] < 0 or sa[AGE_FIRST_TICK] < 0:
			Int128Math._fail(ERR_VALUE)
			return PackedInt64Array()
		incoming_age = PackedInt64Array([sa[AGE_HOPS], sa[AGE_FIRST_TICK]])
	elif source_lot_age is Array and (source_lot_age as Array).size() == AGE_SIZE:
		var arr: Array = source_lot_age
		if typeof(arr[AGE_HOPS]) != TYPE_INT or typeof(arr[AGE_FIRST_TICK]) != TYPE_INT:
			Int128Math._fail(ERR_TYPE)
			return PackedInt64Array()
		if arr[AGE_HOPS] < 0 or arr[AGE_FIRST_TICK] < 0:
			Int128Math._fail(ERR_VALUE)
			return PackedInt64Array()
		incoming_age = PackedInt64Array([arr[AGE_HOPS], arr[AGE_FIRST_TICK]])
	else:
		Int128Math._fail(ERR_TYPE)
		return PackedInt64Array()

	var old_qty: int = quantity_of(good_id)
	var old_cost: int = total_cost_of(good_id)
	var old_ex_tax: int = ex_tax_cost_raw_of(good_id)
	var new_qty: int = FixedPoint.add_raw(old_qty, qty_raw)
	var new_cost: int = FixedPoint.add_raw(old_cost, total_cost_raw)
	var new_ex_tax: int = FixedPoint.add_raw(old_ex_tax, added_ex_tax)
	if Int128Math.last_error != "":
		return PackedInt64Array()

	if old_qty == 0:
		_lot_ages[good_id] = incoming_age
	else:
		var prev_age: PackedInt64Array = _lot_ages[good_id]
		_lot_ages[good_id] = PackedInt64Array([
			maxi(prev_age[AGE_HOPS], incoming_age[AGE_HOPS]),
			mini(prev_age[AGE_FIRST_TICK], incoming_age[AGE_FIRST_TICK]),
		])

	var slot: PackedInt64Array = PackedInt64Array([new_qty, new_cost, new_ex_tax])
	_slots[good_id] = slot
	return slot


## 以有理數成本入艙（CITY_PAYS 捨入，對應 Python _to_non_negative_money(Fraction, ...))。
func deposit_with_cost_frac(
		good_id: String,
		qty_raw: int,
		cost_frac: Variant,
		loaded_tick: int = 0,
		source_lot_age: Variant = null,
		ex_tax_cost_raw: int = EX_TAX_SAME_AS_TOTAL) -> PackedInt64Array:
	var f: PackedInt64Array = _to_int_frac(cost_frac)
	if not IntFrac.is_valid(f):
		return PackedInt64Array()
	if IntFrac.sign(f) < 0:
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	var cost_raw: int = FixedPoint.money_from_fraction(
		f[NUM], f[DEN], money_scale, FixedPoint.MoneyRounding.CITY_PAYS)
	if Int128Math.last_error != "":
		return PackedInt64Array()
	return deposit_with_total_cost(good_id, qty_raw, cost_raw, loaded_tick, source_lot_age, ex_tax_cost_raw)


## 出艙並同時回傳 [含稅總成本 raw, 不含稅會計進貨成本 raw]；失敗回傳空陣列。
func withdraw_with_ex_tax(good_id: String, qty_raw: int) -> Array:
	if qty_raw < 0:
		Int128Math._fail(ERR_VALUE)
		return []
	if qty_raw == 0:
		return [0, 0]
	var cur_qty: int = quantity_of(good_id)
	if qty_raw > cur_qty:
		Int128Math._fail(ERR_INSUFFICIENT_STOCK)
		return []
	var cur_cost: int = total_cost_of(good_id)
	var cur_ex_tax: int = ex_tax_cost_raw_of(good_id)
	var rem_qty: int = cur_qty - qty_raw
	var out_cost: int = cur_cost
	var out_ex_tax: int = cur_ex_tax
	var rem_cost: int = 0
	var rem_ex_tax: int = 0
	if rem_qty == 0:
		_lot_ages.erase(good_id)
	else:
		out_cost = Int128Math.mul_div_floor(cur_cost, qty_raw, cur_qty)
		out_ex_tax = Int128Math.mul_div_floor(cur_ex_tax, qty_raw, cur_qty)
		if Int128Math.last_error != "":
			return []
		rem_cost = cur_cost - out_cost
		rem_ex_tax = cur_ex_tax - out_ex_tax
	_slots[good_id] = PackedInt64Array([rem_qty, rem_cost, rem_ex_tax])
	return [out_cost, out_ex_tax]


## 出艙並回傳含稅總成本 raw；失敗回傳 -1。
func withdraw(good_id: String, qty_raw: int) -> int:
	var res: Array = withdraw_with_ex_tax(good_id, qty_raw)
	if res.is_empty():
		return -1
	return res[0]


## 船隊靠港時，為所有仍在船上之貨物跳港站數加 1。
func increment_all_hops() -> void:
	for gid in list_active_goods():
		var age: PackedInt64Array = _lot_ages[gid]
		_lot_ages[gid] = PackedInt64Array([age[AGE_HOPS] + 1, age[AGE_FIRST_TICK]])


func export_save_state() -> Dictionary:
	var active_slots: Dictionary = {}
	for gid_v in _slots:
		var slot: PackedInt64Array = _slots[gid_v]
		if slot[SLOT_QTY] > 0:
			active_slots[String(gid_v)] = slot.duplicate()
	return {
		"qty_scale": qty_scale,
		"money_scale": money_scale,
		"slots": active_slots,
		"lot_ages": _lot_ages.duplicate(true),
	}


func restore_save_state(st: Dictionary) -> Dictionary:
	if int(st.get("qty_scale", -1)) != qty_scale or int(st.get("money_scale", -1)) != money_scale:
		return {"ok": false, "error": "CargoHold scale 不符"}
	_slots.clear()
	_lot_ages.clear()
	var slots_in: Dictionary = st.get("slots", {})
	for gid_v in slots_in:
		var gid: String = String(gid_v)
		var slot: PackedInt64Array = slots_in[gid_v]
		if slot.size() != SLOT_SIZE or slot[SLOT_QTY] < 0 or slot[SLOT_COST] < 0 or slot[SLOT_EX_TAX] < 0:
			return {"ok": false, "error": "CargoHold slot 無效"}
		if slot[SLOT_QTY] == 0 and (slot[SLOT_COST] != 0 or slot[SLOT_EX_TAX] != 0):
			return {"ok": false, "error": "CargoHold 空槽非零成本"}
		if slot[SLOT_QTY] > 0:
			_slots[gid] = slot.duplicate()
	var ages_in: Dictionary = st.get("lot_ages", {})
	for gid_v in ages_in:
		var gid: String = String(gid_v)
		var age: PackedInt64Array = ages_in[gid_v]
		if age.size() != AGE_SIZE or age[AGE_HOPS] < 0 or age[AGE_FIRST_TICK] < 0:
			return {"ok": false, "error": "CargoHold lot_age 無效"}
		_lot_ages[gid] = age.duplicate()
	return {"ok": true}
