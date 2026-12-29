extends RefCounted
## 海戰戰術唯讀讀數工具（G38-W1C）。
##
## 純唯讀計算命中率、有效射程與禁射原因標籤，嚴格禁止：
##   - 修改任何 core 狀態（包含 manual_target_id）
##   - 呼叫 nc._resolve_target() 或任何 _rng_*()
##   - 寫入或改變 RNG 序列

const BigFrac = preload("res://core/num/big_frac.gd")

const BLOCK_OUT_OF_RANGE: String = "out_of_range"
const BLOCK_BOARDING_LOCKED: String = "boarding_locked"
const BLOCK_PINNED: String = "pinned"
const BLOCK_DISENGAGE_BLOCKED: String = "disengage_blocked"
const BLOCK_NO_CREW: String = "no_crew"
const BLOCK_IMMOBILIZED: String = "immobilized"

const ALL_BLOCK_REASONS: Array[String] = [
	BLOCK_OUT_OF_RANGE,
	BLOCK_BOARDING_LOCKED,
	BLOCK_PINNED,
	BLOCK_DISENGAGE_BLOCKED,
	BLOCK_NO_CREW,
	BLOCK_IMMOBILIZED,
]

const BLOCK_LABELS_ZH: Dictionary = {
	BLOCK_OUT_OF_RANGE: "射程不足",
	BLOCK_BOARDING_LOCKED: "接舷纏鬥",
	BLOCK_PINNED: "遭敵牽制",
	BLOCK_DISENGAGE_BLOCKED: "脫離受阻",
	BLOCK_NO_CREW: "水手不足",
	BLOCK_IMMOBILIZED: "失帆停滯",
}

const DEFAULT_SAIL_CUR: int = 100
const AMMO_GRAPE: String = "grape"


static func fire_block_label_zh(reason: String) -> String:
	return String(BLOCK_LABELS_ZH.get(reason, ""))


static func compute_fire_block_reason(
		ship_dict: Dictionary,
		eff_range: int,
		dist_to_target: int,
		has_target: bool) -> String:
	if int(ship_dict.get("crew", 0)) <= 0 or bool(ship_dict.get("is_derelict", false)):
		return BLOCK_NO_CREW
	if not String(ship_dict.get("melee_partner_id", "")).is_empty():
		if int(ship_dict.get("disengage_fail_streak", 0)) > 0:
			return BLOCK_DISENGAGE_BLOCKED
		return BLOCK_BOARDING_LOCKED
	if int(ship_dict.get("sail_cur", DEFAULT_SAIL_CUR)) <= 0:
		return BLOCK_IMMOBILIZED
	if int(ship_dict.get("pinned_by_count", 0)) > 0:
		return BLOCK_PINNED
	if int(ship_dict.get("max_cannons", 0)) > 0 and eff_range > 0 and has_target and dist_to_target > eff_range:
		return BLOCK_OUT_OF_RANGE
	return ""


static func enrich_view(view: Dictionary, world: Object = null, battle_id: String = "") -> Dictionary:
	if not bool(view.get("ok", false)):
		return view

	var nc: Object = null
	var hull_cfg: Variant = null
	var battle_obj: Object = null
	var cfg: Dictionary = {}
	var ship_obj_by_id: Dictionary = {}

	if world != null and not battle_id.is_empty():
		nc = world.call("naval_combat") as Object
		var hr_mgr: Object = world.call("hull_repair_manager") as Object
		hull_cfg = hr_mgr.get("config") if hr_mgr != null else null
		if nc != null:
			var cfg_v: Variant = nc.call("config")
			if cfg_v is Dictionary:
				cfg = cfg_v as Dictionary
			battle_obj = nc.call("get_battle", battle_id) as Object
			if battle_obj != null:
				_index_battle_ships(battle_obj.get("merchant_ships"), ship_obj_by_id)
				_index_battle_ships(battle_obj.get("pirate_ships"), ship_obj_by_id)

	var ship_x_by_id: Dictionary = {}
	_index_view_ship_x(view.get("player_ships"), ship_x_by_id)
	_index_view_ship_x(view.get("enemy_ships"), ship_x_by_id)
	_index_view_ship_x(view.get("escaped_ships"), ship_x_by_id)

	var out: Dictionary = view.duplicate(false)
	out["player_ships"] = _enrich_ship_list(view.get("player_ships"), out, nc, battle_obj, cfg, hull_cfg, ship_obj_by_id, ship_x_by_id)
	out["enemy_ships"] = _enrich_ship_list(view.get("enemy_ships"), out, nc, battle_obj, cfg, hull_cfg, ship_obj_by_id, ship_x_by_id)
	return out


static func _index_battle_ships(list_v: Variant, target_map: Dictionary) -> void:
	if not (list_v is Array):
		return
	for s_v in (list_v as Array):
		if s_v is Object:
			var sid: String = String((s_v as Object).get("ship_id"))
			if not sid.is_empty():
				target_map[sid] = s_v


static func _index_view_ship_x(list_v: Variant, target_map: Dictionary) -> void:
	if not (list_v is Array):
		return
	for s_v in (list_v as Array):
		if s_v is Dictionary:
			var sd: Dictionary = s_v as Dictionary
			var sid: String = String(sd.get("ship_id", ""))
			if not sid.is_empty():
				target_map[sid] = int(sd.get("x", 0))


static func _enrich_ship_list(
		list_v: Variant,
		view: Dictionary,
		nc: Object,
		battle_obj: Object,
		cfg: Dictionary,
		hull_cfg: Variant,
		ship_obj_by_id: Dictionary,
		ship_x_by_id: Dictionary) -> Array:
	if not (list_v is Array):
		return []
	var band_mid: int = int(view.get("band_mid", 0))
	var band_long: int = int(view.get("band_long", 0))
	var grape_range: int = int(view.get("grape_range", 0))
	var nearest_dist: int = maxi(0, int(view.get("nearest_distance", 0)))
	var ammo_specs: Dictionary = cfg.get("ammo_specs", {}) as Dictionary if cfg.get("ammo_specs", null) is Dictionary else {}
	var out_list: Array = []

	for item_v in (list_v as Array):
		if not (item_v is Dictionary):
			out_list.append(item_v)
			continue
		var sd: Dictionary = item_v as Dictionary
		var has_hit: bool = sd.has("hit_chance_pct")
		var has_rng: bool = sd.has("eff_range")
		var has_blk: bool = sd.has("fire_block_reason")
		if has_hit and has_rng and has_blk:
			out_list.append(sd)
			continue

		var enriched: Dictionary = sd.duplicate(false)
		var actor_id: String = String(sd.get("ship_id", ""))
		var target_id: String = String(sd.get("resolved_target_id", ""))
		var has_target_id: bool = not target_id.is_empty()
		var actor_obj: Object = ship_obj_by_id.get(actor_id, null) as Object if battle_obj != null else null
		var target_obj: Object = ship_obj_by_id.get(target_id, null) as Object if (battle_obj != null and has_target_id) else null

		var eff_range_val: int = 0
		if has_rng:
			eff_range_val = int(sd.get("eff_range", 0))
		elif nc != null and actor_obj != null:
			var base_rng: int = int(nc.call("_ship_weapon_range", actor_obj))
			var ammo_key: String = String(actor_obj.get("ammo"))
			var a_spec_v: Variant = ammo_specs.get(ammo_key, null)
			var ammo_max: int = int((a_spec_v as Dictionary).get("max_range", base_rng)) if a_spec_v is Dictionary else base_rng
			eff_range_val = mini(base_rng, ammo_max) if base_rng > 0 else 0
		else:
			var max_c: int = int(sd.get("max_cannons", sd.get("cannons", 0)))
			if max_c > 0:
				var fallback_rng: int = band_long if (bool(sd.get("is_heavy_cannon", false)) and band_long > 0) else band_mid
				if String(sd.get("ammo", "")) == AMMO_GRAPE and grape_range > 0:
					fallback_rng = mini(fallback_rng, grape_range) if fallback_rng > 0 else grape_range
				eff_range_val = fallback_rng

		var dist_bf: Array = []
		var dist_int: int = 0
		if actor_obj != null and target_obj != null and nc != null:
			var diff_bf: Array = BigFrac.sub(target_obj.get("x") as Array, actor_obj.get("x") as Array)
			dist_bf = nc.call("_bf_abs", diff_bf) as Array
			# ceil_int 使整數比較 dist_int > eff_range 與 BigFrac.cmp(dist_bf, eff_range) > 0 完全等價。
			dist_int = BigFrac.ceil_int(dist_bf)
		elif has_target_id and ship_x_by_id.has(target_id):
			dist_int = absi(int(sd.get("x", 0)) - int(ship_x_by_id[target_id]))
		else:
			dist_int = nearest_dist

		if not has_rng:
			enriched["eff_range"] = eff_range_val
		if not has_hit:
			var hit_pct: int = 0
			if nc != null and actor_obj != null and target_obj != null and not dist_bf.is_empty():
				var ammo_h: String = String(actor_obj.get("ammo"))
				hit_pct = int(nc.call("_compute_hit_chance_pct", actor_obj, target_obj, dist_bf, ammo_h, hull_cfg))
			enriched["hit_chance_pct"] = hit_pct
		if not has_blk:
			var resolved_has_target: bool = (target_obj != null) if battle_obj != null else has_target_id
			enriched["fire_block_reason"] = compute_fire_block_reason(sd, eff_range_val, dist_int, resolved_has_target)

		out_list.append(enriched)

	return out_list
