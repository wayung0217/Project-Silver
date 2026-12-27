extends RefCounted
## 邏輯倉庫 Warehouse：每種貨物一個槽位 [數量 raw, 業務總成本 raw, 會計帳面成本 raw]。
## 與 Python src/silver_sim/warehouse.py 一一對應。
##
## 雙成本桶（規格 economy_v15.md §4.4 / §7.7）：
##   - 業務總成本（cost）：市場買入含貿易稅；工坊生產入庫含「本輪全額工資」。
##   - 會計帳面成本（acct）：不含稅、不含工坊工資（工資另列營業費用）。
## 部分出庫兩桶皆以 floor(成本 × 出庫量 ÷ 原庫存量) 扣減；出庫後庫存歸零時兩桶皆整筆結轉並強制清零。
##
## 注意（GDScript 寫回陷阱）：修改字典內 PackedInt64Array 元素後，必須顯式 slots[good] = slot 寫回。
## 錯誤處理與其他核心模組一致：失敗時以 Int128Math 設錯誤（ValueError / InsufficientStockError）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")

const ERR_VALUE: String = "ValueError"
const ERR_INSUFFICIENT_STOCK: String = "InsufficientStockError"

const SLOT_QTY: int = 0
const SLOT_COST: int = 1
const SLOT_ACCT: int = 2
const SLOT_SIZE: int = 3

## 未指定會計成本時沿用業務總成本（對應 Python 的 None）。
const ACCT_COST_SAME_AS_TOTAL: int = -1

## 倉庫持有者類型（排序依字串值：city < player < trader）。
enum OwnerType { CITY, PLAYER, TRADER }
const OWNER_TYPE_VALUES: PackedStringArray = ["city", "player", "trader"]


static func is_private_merchant_owner_type(p_owner_type: int) -> bool:
	return p_owner_type == OwnerType.PLAYER or p_owner_type == OwnerType.TRADER

var owner_type: int = OwnerType.CITY
var city_id: String = ""
var owner_id: String = ""
var qty_scale: int = 0
var money_scale: int = 0
var building_count: int = 1
var _slots: Dictionary = {}


func _init(p_owner_type: int, p_city_id: String, p_owner_id: String, p_qty_scale: int, p_money_scale: int, p_building_count: int = 1) -> void:
	if p_qty_scale < 1 or p_money_scale < 1 or p_building_count < 1 or p_city_id.is_empty() or p_owner_id.is_empty():
		Int128Math._fail(ERR_VALUE)
		return
	if p_owner_type < 0 or p_owner_type >= OWNER_TYPE_VALUES.size():
		Int128Math._fail(ERR_VALUE)
		return
	owner_type = p_owner_type
	city_id = p_city_id
	owner_id = p_owner_id
	qty_scale = p_qty_scale
	money_scale = p_money_scale
	building_count = p_building_count


func add_building(count: int = 1) -> bool:
	if count < 1:
		Int128Math._fail(ERR_VALUE)
		return false
	building_count += count
	return true


# ---------------------------------------------------------------- 查詢

func _slot_or_empty(good_id: String) -> PackedInt64Array:
	if _slots.has(good_id):
		return _slots[good_id]
	return PackedInt64Array([0, 0, 0])


func quantity_of(good_id: String) -> int:
	return _slot_or_empty(good_id)[SLOT_QTY]


func total_cost_of(good_id: String) -> int:
	var s: PackedInt64Array = _slot_or_empty(good_id)
	return 0 if s[SLOT_QTY] == 0 else s[SLOT_COST]


func accounting_cost_raw_of(good_id: String) -> int:
	var s: PackedInt64Array = _slot_or_empty(good_id)
	return 0 if s[SLOT_QTY] == 0 else s[SLOT_ACCT]


func total_accounting_inventory_value_raw() -> int:
	var total: int = 0
	for good_id in _slots:
		var s: PackedInt64Array = _slots[good_id]
		if s[SLOT_QTY] > 0:
			total += s[SLOT_ACCT]
	return total


## 平均單位成本（貨幣主單位 / 貨物主單位）：庫存為 0 時為 0。
func avg_unit_cost_of(good_id: String) -> PackedInt64Array:
	var q: int = quantity_of(good_id)
	if q == 0:
		return IntFrac.zero()
	return IntFrac.div(IntFrac.make(total_cost_of(good_id), money_scale), IntFrac.make(q, qty_scale))


## 槽位快照 [qty_raw, total_cost_raw, accounting_cost_raw]（庫存為 0 時三者皆 0）。
func slot_of(good_id: String) -> PackedInt64Array:
	return PackedInt64Array([quantity_of(good_id), total_cost_of(good_id), accounting_cost_raw_of(good_id)])


## 依 good_id 字典序回傳所有曾有庫存紀錄的貨物 ID。
func list_goods() -> PackedStringArray:
	var keys: Array = _slots.keys()
	keys.sort()
	return PackedStringArray(keys)


# ---------------------------------------------------------------- 入庫

func initialize_cold_start(good_id: String, qty_raw: int, base_price_raw: int) -> PackedInt64Array:
	if qty_raw <= 0 or quantity_of(good_id) != 0:
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	return deposit_unit_money(good_id, qty_raw, base_price_raw)


## 單價以 Money raw（貨幣最小單位／貨物主單位）傳入：總成本 = floor(qty_raw × unit_raw ÷ qty_scale)。
func deposit_unit_money(good_id: String, qty_raw: int, unit_cost_raw: int) -> PackedInt64Array:
	if qty_raw <= 0 or unit_cost_raw < 0:
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	var total: int = Int128Math.mul_div_floor(qty_raw, unit_cost_raw, qty_scale)
	if Int128Math.last_error != "":
		return PackedInt64Array()
	return deposit_with_total_cost(good_id, qty_raw, total)


## 單價以有理數（貨幣主單位／貨物主單位）傳入：總成本 = floor(qty_raw/qty_scale × num/den × money_scale)。
func deposit_unit_frac(good_id: String, qty_raw: int, unit_num: int, unit_den: int) -> PackedInt64Array:
	if qty_raw <= 0 or unit_den <= 0 or unit_num < 0:
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	var numerator: PackedInt64Array = BigInt.mul_ints([qty_raw, unit_num, money_scale])
	var denominator: PackedInt64Array = BigInt.mul_ints([qty_scale, unit_den])
	var total: int = BigInt.to_int(BigInt.floor_div(numerator, denominator))
	if Int128Math.last_error != "":
		return PackedInt64Array()
	return deposit_with_total_cost(good_id, qty_raw, total)


## 直接累加庫存總成本入庫；accounting_cost_raw 為 ACCT_COST_SAME_AS_TOTAL 時會計桶累加同額。
func deposit_with_total_cost(good_id: String, qty_raw: int, total_cost_raw: int, accounting_cost_raw: int = ACCT_COST_SAME_AS_TOTAL) -> PackedInt64Array:
	if qty_raw <= 0 or total_cost_raw < 0:
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	var added_acct: int = total_cost_raw
	if accounting_cost_raw != ACCT_COST_SAME_AS_TOTAL:
		if accounting_cost_raw < 0:
			Int128Math._fail(ERR_VALUE)
			return PackedInt64Array()
		added_acct = accounting_cost_raw
	var slot: PackedInt64Array = PackedInt64Array([
		quantity_of(good_id) + qty_raw,
		total_cost_of(good_id) + total_cost_raw,
		accounting_cost_raw_of(good_id) + added_acct,
	])
	_slots[good_id] = slot
	return slot


## 工坊生產入庫。material_cost 為有理數（貨幣主單位）；wages_raw / land_rent_raw 為 Money raw。
## 產出 > 0：業務總成本累加（原料＋全額工資＋營運地租）；capitalize_conversion_costs=true 時會計桶一併資本化工資與地租。
## 產出 == 0（完全停產）：無貨入庫、不改動庫存，回傳空陣列（且不設錯誤）。
func deposit_production(good_id: String, output_qty_raw: int, material_num: int, material_den: int, wages_raw: int, accounting_material_cost_raw: int = ACCT_COST_SAME_AS_TOTAL, land_rent_raw: int = 0, capitalize_conversion_costs: bool = false) -> PackedInt64Array:
	if output_qty_raw < 0 or material_num < 0 or material_den <= 0 or wages_raw < 0 or land_rent_raw < 0:
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	var mat_raw: int = Int128Math.mul_div_floor(material_num, money_scale, material_den)
	if Int128Math.last_error != "":
		return PackedInt64Array()
	return deposit_production_money(good_id, output_qty_raw, mat_raw, wages_raw, accounting_material_cost_raw, land_rent_raw, capitalize_conversion_costs)


## 原料成本已為 Money raw 的版本（同 deposit_production，供上層純整數路徑使用）。
func deposit_production_money(good_id: String, output_qty_raw: int, material_cost_raw: int, wages_raw: int, accounting_material_cost_raw: int = ACCT_COST_SAME_AS_TOTAL, land_rent_raw: int = 0, capitalize_conversion_costs: bool = false) -> PackedInt64Array:
	if output_qty_raw < 0 or material_cost_raw < 0 or wages_raw < 0 or land_rent_raw < 0:
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	var acct_mat: int = material_cost_raw
	if accounting_material_cost_raw != ACCT_COST_SAME_AS_TOTAL:
		if accounting_material_cost_raw < 0:
			Int128Math._fail(ERR_VALUE)
			return PackedInt64Array()
		acct_mat = accounting_material_cost_raw
	if output_qty_raw == 0:
		return PackedInt64Array()
	var conversion_raw: int = wages_raw + land_rent_raw
	var acct_dep: int = acct_mat + conversion_raw if capitalize_conversion_costs else acct_mat
	return deposit_with_total_cost(good_id, output_qty_raw, material_cost_raw + conversion_raw, acct_dep)


# ---------------------------------------------------------------- 批次槽位讀寫

## 匯出 [qty_raw, total_cost_raw, accounting_cost_raw]（供批次純整數逐筆扣帳）。
func export_slot_raw_state(good_id: String) -> PackedInt64Array:
	if not _slots.has(good_id):
		return PackedInt64Array([0, 0, 0])
	var s: PackedInt64Array = _slots[good_id]
	if s[SLOT_QTY] == 0:
		return PackedInt64Array([0, 0, 0])
	return s.duplicate()


## 一次寫回批次扣帳後的最終槽位；庫存歸零時成本必須同為 0，否則 ValueError。
func commit_slot_raw_state(good_id: String, qty_raw: int, total_cost_raw: int, accounting_cost_raw: int) -> PackedInt64Array:
	if qty_raw < 0 or total_cost_raw < 0 or accounting_cost_raw < 0:
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	if qty_raw == 0 and (total_cost_raw != 0 or accounting_cost_raw != 0):
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	var slot: PackedInt64Array = PackedInt64Array([qty_raw, total_cost_raw, accounting_cost_raw])
	_slots[good_id] = slot
	return slot


# ---------------------------------------------------------------- 出庫

## 回傳 [業務總成本 raw, 會計帳面成本 raw]；失敗回傳空陣列。
func withdraw_with_accounting(good_id: String, qty_raw: int) -> Array:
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
	var cur_acct: int = accounting_cost_raw_of(good_id)
	var rem: int = cur_qty - qty_raw
	var out_cost: int = cur_cost
	var out_acct: int = cur_acct
	var rem_cost: int = 0
	var rem_acct: int = 0
	if rem != 0:
		out_cost = Int128Math.mul_div_floor(cur_cost, qty_raw, cur_qty)
		out_acct = Int128Math.mul_div_floor(cur_acct, qty_raw, cur_qty)
		rem_cost = cur_cost - out_cost
		rem_acct = cur_acct - out_acct
	var slot: PackedInt64Array = PackedInt64Array([rem, rem_cost, rem_acct])
	_slots[good_id] = slot
	return [out_cost, out_acct]


## 只回傳業務總成本；失敗回傳 -1。
func withdraw(good_id: String, qty_raw: int) -> int:
	var r: Array = withdraw_with_accounting(good_id, qty_raw)
	if r.is_empty():
		return -1
	return r[0]


func export_save_state() -> Dictionary:
	var active_slots: Dictionary = {}
	for gid_v in _slots:
		var slot: PackedInt64Array = _slots[gid_v]
		if slot[SLOT_QTY] > 0:
			active_slots[String(gid_v)] = slot.duplicate()
	return {
		"owner_type": owner_type,
		"city_id": city_id,
		"owner_id": owner_id,
		"qty_scale": qty_scale,
		"money_scale": money_scale,
		"building_count": building_count,
		"slots": active_slots,
	}


func restore_save_state(st: Dictionary) -> Dictionary:
	if int(st.get("owner_type", -1)) != owner_type or String(st.get("city_id", "")) != city_id or String(st.get("owner_id", "")) != owner_id:
		return {"ok": false, "error": "Warehouse 識別不符"}
	if int(st.get("qty_scale", -1)) != qty_scale or int(st.get("money_scale", -1)) != money_scale:
		return {"ok": false, "error": "Warehouse scale 不符"}
	var bc: int = int(st.get("building_count", 0))
	if bc < 1:
		return {"ok": false, "error": "Warehouse building_count 無效"}
	building_count = bc
	_slots.clear()
	var slots_in: Dictionary = st.get("slots", {})
	for gid_v in slots_in:
		var gid: String = String(gid_v)
		var slot: PackedInt64Array = slots_in[gid_v]
		if slot.size() != SLOT_SIZE:
			return {"ok": false, "error": "Warehouse slot 長度錯誤"}
		if slot[SLOT_QTY] < 0 or slot[SLOT_COST] < 0 or slot[SLOT_ACCT] < 0:
			return {"ok": false, "error": "Warehouse slot 負值"}
		if slot[SLOT_QTY] == 0 and (slot[SLOT_COST] != 0 or slot[SLOT_ACCT] != 0):
			return {"ok": false, "error": "Warehouse 空槽非零成本"}
		if slot[SLOT_QTY] > 0:
			_slots[gid] = slot.duplicate()
	return {"ok": true}
