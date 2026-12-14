extends RefCounted
## 倉庫註冊表：每名玩家每城僅一個邏輯倉庫；倉庫 ID 依 (類型字串, city_id, owner_id) 確定性排序。
## 對應 Python WarehouseRegistry。

const Int128Math = preload("res://core/num/int128_math.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")

const ERR_VALUE: String = "ValueError"
const ERR_KEY: String = "KeyError"
## 倉庫鍵分隔字元（ASCII 單元分隔符 31，不會出現於一般 ID）。
const KEY_SEP_CODE: int = 31

var qty_scale: int = 0
var money_scale: int = 0
var _warehouses: Dictionary = {}


func _init(p_qty_scale: int, p_money_scale: int) -> void:
	qty_scale = p_qty_scale
	money_scale = p_money_scale


static func key_of(owner_type: int, city_id: String, owner_id: String) -> String:
	var sep: String = char(KEY_SEP_CODE)
	return "%d%s%s%s%s" % [owner_type, sep, city_id, sep, owner_id]


## 建立倉庫；已存在 → ValueError，回傳 null。
func create_warehouse(owner_type: int, city_id: String, owner_id: String, building_count: int = 1) -> Warehouse:
	var key: String = key_of(owner_type, city_id, owner_id)
	if _warehouses.has(key):
		Int128Math._fail(ERR_VALUE)
		return null
	var wh: Warehouse = Warehouse.new(owner_type, city_id, owner_id, qty_scale, money_scale, building_count)
	if Int128Math.last_error != "":
		return null
	_warehouses[key] = wh
	return wh


## 取得倉庫；不存在 → KeyError，回傳 null。
func get_warehouse(owner_type: int, city_id: String, owner_id: String) -> Warehouse:
	var key: String = key_of(owner_type, city_id, owner_id)
	if not _warehouses.has(key):
		Int128Math._fail(ERR_KEY)
		return null
	return _warehouses[key]


func warehouse_count() -> int:
	return _warehouses.size()


func _id_less(a: Warehouse, b: Warehouse) -> bool:
	var ta: String = Warehouse.OWNER_TYPE_VALUES[a.owner_type]
	var tb: String = Warehouse.OWNER_TYPE_VALUES[b.owner_type]
	if ta != tb:
		return ta < tb
	if a.city_id != b.city_id:
		return a.city_id < b.city_id
	return a.owner_id < b.owner_id


## 依 WarehouseId 確定性順序回傳所有倉庫。
func list_warehouses() -> Array:
	var out: Array = _warehouses.values()
	out.sort_custom(_id_less)
	return out
