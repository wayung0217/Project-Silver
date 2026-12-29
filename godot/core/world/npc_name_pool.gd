class_name NpcNamePool
extends RefCounted
## G38 Module E.1：分池 NPC 商號字號指派器（官督民生漕運池 vs 私商宿敵字號池）。
## 1. 純整數確定性 LCG 洗牌（Park-Miller mod 2147483647），嚴禁觸碰 Godot 全域 RNG。
## 2. 零浮點、零「海商字號XX」佔位符、兩池間保證零重複。
## 3. 讀取 res://ui/config/npc_merchant_name_pool.json 時強制經由 StrictJson.parse(txt, false)。

const StrictJson = preload("res://core/io/strict_json.gd")

const DEFAULT_POOL_PATH: String = "res://ui/config/npc_merchant_name_pool.json"
const DEFAULT_MAX_DISPLAY_CHARS: int = 5

## Park-Miller 純整數 LCG 常數（用途：跨進程確定性分池洗牌；單位：無；來源：純數學質數模數，防 int64 溢位）。
const LCG_MOD: int = 2147483647
const LCG_MULT: int = 48271
const SEED_MASK_31: int = 2147483647
const OFFICIAL_POOL_SALT: int = 1013
const PRIVATE_POOL_SALT: int = 2029


static func load_default_pool() -> Dictionary:
	if not FileAccess.file_exists(DEFAULT_POOL_PATH):
		return {}
	var txt: String = FileAccess.get_file_as_string(DEFAULT_POOL_PATH)
	if txt.is_empty():
		return {}
	var parsed: Dictionary = StrictJson.parse(txt, false)
	if not bool(parsed.get("ok", false)):
		return {}
	var val: Variant = parsed.get("value", null)
	if val is Dictionary:
		return val as Dictionary
	return {}


static func _lcg_init(seed_int: int, salt: int) -> int:
	var mixed: int = (seed_int ^ salt) & SEED_MASK_31
	return (mixed % (LCG_MOD - 1)) + 1


static func _lcg_next(state: int) -> int:
	var nxt: int = (state * LCG_MULT) % LCG_MOD
	return nxt if nxt > 0 else 1


static func _extract_unique_names(entries_v: Variant, max_chars: int, excluded: Dictionary) -> Array[String]:
	var out: Array[String] = []
	if not (entries_v is Array):
		return out
	var seen: Dictionary = {}
	for row_v in (entries_v as Array):
		var nm: String = ""
		if row_v is Dictionary:
			nm = String((row_v as Dictionary).get("name", "")).strip_edges()
		elif typeof(row_v) == TYPE_STRING:
			nm = String(row_v).strip_edges()
		if nm.is_empty():
			continue
		if nm.begins_with("海商字號"):
			continue
		if max_chars > 0 and nm.length() > max_chars:
			continue
		if seen.has(nm) or excluded.has(nm):
			continue
		seen[nm] = true
		out.append(nm)
	return out


static func _shuffle_strings_deterministic(items: Array[String], seed_int: int, salt: int) -> Array[String]:
	var arr: Array[String] = items.duplicate()
	var n: int = arr.size()
	if n <= 1:
		return arr
	var st: int = _lcg_init(seed_int, salt)
	for i in range(n - 1, 0, -1):
		st = _lcg_next(st)
		var j: int = st % (i + 1)
		var tmp: String = arr[i]
		arr[i] = arr[j]
		arr[j] = tmp
	return arr


## 確定性雙池字號指派：
## - official_staple_ids 含有的 trader_id 一律取自 official_staple_entries。
## - 其餘私商 trader_id 一律取自 entries。
## - 保證兩池零交集；在 28 官督 + 48 私商容量內保證零重複、零「海商字號XX」回退。
static func assign_split_pool_names(
		pool_dict: Dictionary,
		trader_ids: Array,
		official_staple_ids: Dictionary,
		seed_int: int) -> Dictionary:
	var max_chars: int = int(pool_dict.get("max_display_chars", DEFAULT_MAX_DISPLAY_CHARS))
	var private_raw: Array[String] = _extract_unique_names(pool_dict.get("entries", []), max_chars, {})
	var private_used_set: Dictionary = {}
	for pnm in private_raw:
		private_used_set[pnm] = true
	var official_raw: Array[String] = _extract_unique_names(
		pool_dict.get("official_staple_entries", []), max_chars, private_used_set
	)

	var official_shuffled: Array[String] = _shuffle_strings_deterministic(official_raw, seed_int, OFFICIAL_POOL_SALT)
	var private_shuffled: Array[String] = _shuffle_strings_deterministic(private_raw, seed_int, PRIVATE_POOL_SALT)

	var unique_ids: Array[String] = []
	var id_seen: Dictionary = {}
	for tid_v in trader_ids:
		var tid: String = String(tid_v).strip_edges()
		if tid.is_empty() or id_seen.has(tid):
			continue
		id_seen[tid] = true
		unique_ids.append(tid)
	unique_ids.sort()

	var official_ids: Array[String] = []
	var private_ids: Array[String] = []
	for tid in unique_ids:
		if official_staple_ids.has(tid):
			official_ids.append(tid)
		else:
			private_ids.append(tid)

	var result: Dictionary = {}
	var off_cap: int = official_shuffled.size()
	for i in range(official_ids.size()):
		var tid_o: String = official_ids[i]
		result[tid_o] = official_shuffled[i] if i < off_cap else tid_o

	var priv_cap: int = private_shuffled.size()
	for j in range(private_ids.size()):
		var tid_p: String = private_ids[j]
		result[tid_p] = private_shuffled[j] if j < priv_cap else tid_p

	return result
