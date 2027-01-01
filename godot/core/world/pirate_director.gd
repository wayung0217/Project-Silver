extends RefCounted
## 海寇生態調度器（Stage 2 / G9B — 1:1 移植 Python src/silver_sim/pirate_director.py）。
##
## 職責：
## - 控制全圖同時活躍海寇股數於 target_active_bands，剿滅後依 respawn_cooldown_ticks 重生。
## - 僅在海上要衝與其相鄰內部針路點（絕不在港口端點）巡邏與攔截。
## - 威懾退避：當商船隊總 deterrence_rating >= pirate_deterrence * deterrence_avoid_multiplier 時放行避戰。
## - 所有狀態（含 "enabled"、冷卻、spawn_seq 與巡邏桶槽）完整納入存讀檔，全模組零浮點、零寫死船型 ID。

const IntFrac = preload("res://core/num/int_frac.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")

const DEFAULT_HULL_SCALE: int = 100
const DEFAULT_TARGET_ACTIVE_BANDS: int = 5
const DEFAULT_MAX_ACTIVE_BANDS: int = 6
const DEFAULT_RESPAWN_COOLDOWN_TICKS: int = 480
const DEFAULT_POST_ENGAGEMENT_COOLDOWN_TICKS: int = 336
const DEFAULT_FLEET_INTERCEPT_COOLDOWN_TICKS: int = 48
const DEFAULT_DETERRENCE_AVOID_NUM: int = 27
const DEFAULT_DETERRENCE_AVOID_DEN: int = 20
const DEFAULT_PATROL_SPEED_NUM: int = 6
const DEFAULT_PATROL_SPEED_DEN: int = 5
const DEFAULT_ARMORY_RATIO_NUM: int = 1
const DEFAULT_ARMORY_RATIO_DEN: int = 2
const ARMORY_PTS_PER_CREW_BASE: int = 100
const MIN_LANE_DOTS_FOR_INTERIOR_PATROL: int = 3
const INTERIOR_PATROL_DOT_START: int = 1
const INTERIOR_PATROL_DOT_END_INCL: int = 2
const PATROL_STEP_TICK_MOD: int = 2
const SHIP_SEQ_INDEX_OFFSET: int = 1
const NO_BUCKET: int = 0
const TRADER_TYPE_STR: String = "trader"
const SEA_LABEL_SUFFIX: String = "海域"


class PirateBand extends RefCounted:
	var band_id: String = ""
	var name_zh_tw: String = ""
	var circle_gov_id: String = ""
	var chokepoint_id: String = ""
	var ship_type_ids: Array = []
	var ships: Array = []
	var armory_pts: int = 0
	var active: bool = true
	var in_combat: bool = false
	var cooldown_until_tick: int = 0
	var respawn_at_tick: int = 0
	var current_bucket_id: int = 0
	var patrol_cursor: int = 0
	var patrol_buckets: Array = []

	func total_deterrence_rating_bf() -> Array:
		var total: Array = BigFrac.zero()
		for sh_v in ships:
			var sh: Dictionary = sh_v as Dictionary
			var st: Dictionary = sh["ship_type"] as Dictionary
			total = BigFrac.add(total, BigFrac.from_int_frac(st["deterrence_rating"] as PackedInt64Array))
		return total


var _config: Dictionary = {}
var _ship_types: Dictionary = {}
var _hull_scale: int = DEFAULT_HULL_SCALE
var _bands: Dictionary = {}
var _spawn_seq: int = 0
var _deterred_count: int = 0
var _encounters_triggered: int = 0
var _initialized: bool = false


func _init(p_config: Dictionary, p_ship_types: Dictionary, p_hull_scale: int = DEFAULT_HULL_SCALE) -> void:
	_config = p_config.duplicate(true)
	_ship_types = p_ship_types.duplicate()
	_hull_scale = p_hull_scale


static func make_config(raw: Dictionary, enabled_override: Variant = null) -> Dictionary:
	var is_enabled: bool = bool(raw.get("enabled", true)) if enabled_override == null else bool(enabled_override)
	var det_mult: Array = _parse_bf_or_default(
		raw.get("deterrence_avoid_multiplier", null),
		BigFrac.make_ints(DEFAULT_DETERRENCE_AVOID_NUM, DEFAULT_DETERRENCE_AVOID_DEN)
	)
	var pat_spd: Array = _parse_bf_or_default(
		raw.get("patrol_speed_cells_per_tick", null),
		BigFrac.make_ints(DEFAULT_PATROL_SPEED_NUM, DEFAULT_PATROL_SPEED_DEN)
	)
	var templates: Array = []
	var raw_tpls: Variant = raw.get("band_templates", [])
	if raw_tpls is Array:
		for t_v in (raw_tpls as Array):
			if not (t_v is Dictionary):
				continue
			var t_item: Dictionary = t_v as Dictionary
			var arm_r: Array = _parse_bf_or_default(
				t_item.get("armory_ratio", null),
				BigFrac.make_ints(DEFAULT_ARMORY_RATIO_NUM, DEFAULT_ARMORY_RATIO_DEN)
			)
			var st_ids: Array = []
			for sid_v in (t_item.get("ship_types", []) as Array):
				st_ids.append(String(sid_v))
			templates.append({
				"band_id": String(t_item["band_id"]),
				"name_zh_tw": String(t_item["name_zh_tw"]),
				"circle_gov_id": String(t_item["circle_gov_id"]),
				"chokepoint_id": String(t_item["chokepoint_id"]),
				"ship_types": st_ids,
				"armory_ratio": arm_r,
			})
	return {
		"enabled": is_enabled,
		"target_active_bands": int(raw.get("target_active_bands", DEFAULT_TARGET_ACTIVE_BANDS)),
		"max_active_bands": int(raw.get("max_active_bands", DEFAULT_MAX_ACTIVE_BANDS)),
		"respawn_cooldown_ticks": int(raw.get("respawn_cooldown_ticks", DEFAULT_RESPAWN_COOLDOWN_TICKS)),
		"post_engagement_cooldown_ticks": int(raw.get("post_engagement_cooldown_ticks", DEFAULT_POST_ENGAGEMENT_COOLDOWN_TICKS)),
		"fleet_intercept_cooldown_ticks": int(raw.get("fleet_intercept_cooldown_ticks", DEFAULT_FLEET_INTERCEPT_COOLDOWN_TICKS)),
		"deterrence_avoid_multiplier": det_mult,
		"patrol_speed_cells_per_tick": pat_spd,
		"ai_merchant_auto_ransom_enabled": bool(raw.get("ai_merchant_auto_ransom_enabled", true)),
		"band_templates": templates,
	}


static func _parse_bf_or_default(v: Variant, fallback: Array) -> Array:
	if v == null:
		return fallback
	if v is Array and BigFrac.is_valid(v):
		return v as Array
	if v is PackedInt64Array and IntFrac.is_valid(v as PackedInt64Array):
		return BigFrac.from_int_frac(v as PackedInt64Array)
	return BigFrac.from_variant(v)


func config() -> Dictionary:
	return _config


func enabled() -> bool:
	return bool(_config.get("enabled", false))


func set_enabled(val: bool) -> void:
	_config["enabled"] = val


func _build_ships_for_template(tpl: Dictionary) -> Dictionary:
	var ships: Array = []
	var max_crew_sum: int = 0
	var st_list: Array = tpl["ship_types"] as Array
	var bid: String = String(tpl["band_id"])
	for idx in range(st_list.size()):
		var tid: String = String(st_list[idx])
		if not _ship_types.has(tid):
			continue
		var spec: Dictionary = _ship_types[tid] as Dictionary
		_spawn_seq += 1
		var sid: String = "%s_s%d_%d" % [bid, idx + SHIP_SEQ_INDEX_OFFSET, _spawn_seq]
		var mk_r: Dictionary = Fleet.make_ship(sid, spec, null, _hull_scale)
		if not bool(mk_r.get("ok", false)):
			continue
		ships.append(mk_r["ship"])
		var spec_max_c: int = int(spec["max_crew"])
		var spec_std_c: int = int(spec["standard_crew"])
		max_crew_sum += spec_max_c if spec_max_c > 0 else spec_std_c
	var arm_bf: Array = BigFrac.mul(
		BigFrac.from_int(max_crew_sum * ARMORY_PTS_PER_CREW_BASE),
		tpl["armory_ratio"] as Array
	)
	var arm_pts: int = BigFrac.floor_int(arm_bf) if BigFrac.sign_of(arm_bf) > 0 else 0
	return {"ships": ships, "armory_pts": arm_pts}


func _compute_patrol_buckets(world: Object, chokepoint_id: String) -> Array:
	var mn: Object = world.call("maritime_network")
	if mn == null:
		return []
	var buckets: Array = []
	var cp_b: int = int(mn.call("chokepoint_bucket_id", chokepoint_id))
	if cp_b > NO_BUCKET:
		buckets.append(cp_b)
	var sc: SeaChart = world.call("sea_chart")
	var lanes: Array = sc.neighbors(chokepoint_id)
	for lane_v in lanes:
		var lane: Dictionary = lane_v as Dictionary
		var pts: Array = lane.get("track_points", []) as Array
		var n_dots: int = pts.size()
		if n_dots >= MIN_LANE_DOTS_FOR_INTERIOR_PATROL:
			for d_idx in range(INTERIOR_PATROL_DOT_START, INTERIOR_PATROL_DOT_END_INCL + 1):
				if d_idx > 0 and d_idx < n_dots - 1:
					var b_id: int = int(mn.call("bucket_id_for_lane_dot", lane, d_idx))
					if b_id > NO_BUCKET and not buckets.has(b_id):
						buckets.append(b_id)
	return buckets


func ensure_initialized(world: Object) -> void:
	if _initialized or not enabled():
		return
	_initialized = true
	var tpls: Array = _config.get("band_templates", []) as Array
	var target_cnt: int = int(_config.get("target_active_bands", DEFAULT_TARGET_ACTIVE_BANDS))
	for i in range(tpls.size()):
		var tpl: Dictionary = tpls[i] as Dictionary
		var built: Dictionary = _build_ships_for_template(tpl)
		var ships: Array = built["ships"] as Array
		if ships.is_empty():
			continue
		var cp_id: String = String(tpl["chokepoint_id"])
		var pbuckets: Array = _compute_patrol_buckets(world, cp_id)
		var is_active: bool = i < target_cnt
		var band: PirateBand = PirateBand.new()
		band.band_id = String(tpl["band_id"])
		band.name_zh_tw = String(tpl["name_zh_tw"])
		band.circle_gov_id = String(tpl["circle_gov_id"])
		band.chokepoint_id = cp_id
		band.ship_type_ids = (tpl["ship_types"] as Array).duplicate()
		band.ships = ships
		band.armory_pts = int(built["armory_pts"])
		band.active = is_active
		band.current_bucket_id = int(pbuckets[0]) if (is_active and not pbuckets.is_empty()) else NO_BUCKET
		band.patrol_cursor = 0
		band.patrol_buckets = pbuckets
		_bands[band.band_id] = band


func _sorted_band_ids() -> Array:
	var keys: Array = _bands.keys()
	keys.sort()
	return keys


func list_active_bands() -> Array:
	var out: Array = []
	for bid_v in _sorted_band_ids():
		var b: PirateBand = _bands[String(bid_v)] as PirateBand
		if b.active:
			out.append(b)
	return out


func list_all_bands() -> Array:
	var out: Array = []
	for bid_v in _sorted_band_ids():
		out.append(_bands[String(bid_v)])
	return out


func on_battle_finished(band_id: String, defeated: bool, current_tick: int) -> void:
	if not _bands.has(band_id):
		return
	var band: PirateBand = _bands[band_id] as PirateBand
	band.in_combat = false
	if defeated:
		band.active = false
		band.current_bucket_id = NO_BUCKET
		band.respawn_at_tick = current_tick + int(_config.get("respawn_cooldown_ticks", DEFAULT_RESPAWN_COOLDOWN_TICKS))
	else:
		band.cooldown_until_tick = current_tick + int(_config.get("post_engagement_cooldown_ticks", DEFAULT_POST_ENGAGEMENT_COOLDOWN_TICKS))


func advance_and_intercept(world: Object, current_tick: int) -> Array:
	if not enabled():
		return []
	ensure_initialized(world)
	var nc: Object = world.call("naval_combat")
	var mn: Object = world.call("maritime_network")
	if nc == null or not bool(nc.call("enabled")) or mn == null:
		return []

	var active_cnt: int = 0
	for b_v in _bands.values():
		if (b_v as PirateBand).active:
			active_cnt += 1
	var tpl_by_id: Dictionary = {}
	for t_v in (_config.get("band_templates", []) as Array):
		var td: Dictionary = t_v as Dictionary
		tpl_by_id[String(td["band_id"])] = td

	var sorted_ids: Array = _sorted_band_ids()
	var target_active: int = int(_config.get("target_active_bands", DEFAULT_TARGET_ACTIVE_BANDS))

	# 1. 重生到期海寇（保持 <= target_active_bands）
	for bid_v in sorted_ids:
		if active_cnt >= target_active:
			break
		var bid: String = String(bid_v)
		var band: PirateBand = _bands[bid] as PirateBand
		if not band.active and current_tick >= band.respawn_at_tick:
			if not tpl_by_id.has(bid):
				continue
			var tpl: Dictionary = tpl_by_id[bid] as Dictionary
			var built: Dictionary = _build_ships_for_template(tpl)
			var ships: Array = built["ships"] as Array
			if not ships.is_empty():
				band.ships = ships
				band.armory_pts = int(built["armory_pts"])
				band.active = true
				band.in_combat = false
				band.patrol_cursor = 0
				band.patrol_buckets = _compute_patrol_buckets(world, String(tpl["chokepoint_id"]))
				band.current_bucket_id = int(band.patrol_buckets[0]) if not band.patrol_buckets.is_empty() else NO_BUCKET
				active_cnt += 1

	var started_battle_ids: Array = []
	var fl_reg: Fleet.FleetRegistry = world.call("fleet_registry")
	var sc: SeaChart = world.call("sea_chart")
	var det_avoid_mult: Array = _config["deterrence_avoid_multiplier"] as Array

	# 2. 空間桶槽巡邏與遭遇檢查
	for bid_v in sorted_ids:
		var bid: String = String(bid_v)
		var band: PirateBand = _bands[bid] as PirateBand
		if not band.active or band.in_combat:
			continue
		if not band.patrol_buckets.is_empty():
			if current_tick % PATROL_STEP_TICK_MOD == 0:
				band.patrol_cursor = (band.patrol_cursor + 1) % band.patrol_buckets.size()
			band.current_bucket_id = int(band.patrol_buckets[band.patrol_cursor])
		if current_tick < band.cooldown_until_tick or band.current_bucket_id <= NO_BUCKET:
			continue
		var fids: Array = mn.call("fleets_in_bucket", band.current_bucket_id)
		if fids.is_empty():
			continue
		for fid_v in fids:
			var fid: String = String(fid_v)
			if not fl_reg.has_fleet(fid):
				continue
			var fl: Fleet.FleetInstance = fl_reg.get_fleet(fid)
			if fl.in_combat:
				continue
			var is_docked_cp: bool = (
				fl.status == Fleet.STATUS_DOCKED
				and fl.current_port_id != null
				and not sc.is_port(String(fl.current_port_id))
			)
			if fl.status != Fleet.STATUS_SAILING and not is_docked_cp:
				continue
			if current_tick < fl.pirate_immunity_until_tick or current_tick < fl.pirate_intercept_cooldown_until_tick:
				continue
			# 威懾退避判定
			var fl_cd: int = int(_config.get("fleet_intercept_cooldown_ticks", DEFAULT_FLEET_INTERCEPT_COOLDOWN_TICKS))
			var p_det: Array = band.total_deterrence_rating_bf()
			var m_det: Array = BigFrac.from_int_frac(fl.total_deterrence_rating)
			if BigFrac.sign_of(p_det) > 0 and BigFrac.cmp(m_det, BigFrac.mul(p_det, det_avoid_mult)) >= 0:
				_deterred_count += 1
				fl.set_pirate_intercept_cooldown_until_tick(maxi(fl.pirate_intercept_cooldown_until_tick, current_tick + fl_cd))
				continue
			# 遭遇即刻上鎖防同小時連環攔截冷卻
			fl.set_pirate_intercept_cooldown_until_tick(maxi(fl.pirate_intercept_cooldown_until_tick, current_tick + fl_cd))
			# 觸發海戰（AI 商隊或執行自動航線之玩家船隊啟用 auto_delegate）
			var auto_route_v: Variant = world.call("get_player_auto_route", fl.fleet_id) if String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS]) == "player" else null
			var has_active_route: bool = auto_route_v != null and bool(auto_route_v.call("enabled"))
			var auto_del: bool = (String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS]) == TRADER_TYPE_STR) or has_active_route
			var cp_zh: String = sc.get_node_name_zh(band.chokepoint_id)
			var loc_lbl: String = (cp_zh + SEA_LABEL_SUFFIX) if not cp_zh.is_empty() else band.chokepoint_id
			var battle: Object = nc.call(
				"start_battle",
				fl,
				band.band_id,
				band.name_zh_tw,
				band.ships.duplicate(),
				band.armory_pts,
				band.circle_gov_id,
				loc_lbl,
				band.current_bucket_id,
				current_tick,
				auto_del,
				"raider",
				"convoy"
			)
			if has_active_route:
				var doctrine: String = String(auto_route_v.call("combat_doctrine"))
				var bid_str: String = String(battle.get("battle_id"))
				if doctrine == "ransom_parley":
					nc.call("request_ransom", bid_str)
				else:
					var m_cannons: int = 0
					for ms0_v in (battle.get("merchant_ships") as Array):
						m_cannons += int((ms0_v.get("ship_type") as Dictionary)["cannons"])
					var p_cannons: int = 0
					for ps0_v in (battle.get("pirate_ships") as Array):
						p_cannons += int((ps0_v.get("ship_type") as Dictionary)["cannons"])
					var outgunned: bool = (m_cannons < p_cannons)
					var board_thr_bf: Array = BigFrac.make_ints(6, 5)
					for ms_v in (battle.get("merchant_ships") as Array):
						var ms_spec: Dictionary = ms_v.get("ship_type") as Dictionary
						var cannons_n: int = int(ms_spec["cannons"])
						var ms_sid: String = String(ms_v.get("ship_id"))
						var ms_role: String = String(ms_spec.get("ship_role", ""))
						if cannons_n <= 0:
							nc.call("set_ship_order", bid_str, ms_sid, "retreat")
						elif doctrine == "armed_engage":
							var bm_bf2: Array = BigFrac.from_int_frac(ms_spec["boarding_mult"] as PackedInt64Array)
							var ord_s2: String = "board" if BigFrac.cmp(bm_bf2, board_thr_bf) >= 0 else "skirmish"
							nc.call("set_ship_order", bid_str, ms_sid, ord_s2)
						elif outgunned and ms_role != "warship":
							nc.call("set_ship_order", bid_str, ms_sid, "retreat")
						else:
							var bm_bf: Array = BigFrac.from_int_frac(ms_spec["boarding_mult"] as PackedInt64Array)
							var ord_s: String = "board" if BigFrac.cmp(bm_bf, board_thr_bf) >= 0 else "skirmish"
							nc.call("set_ship_order", bid_str, ms_sid, ord_s)
			band.in_combat = true
			_encounters_triggered += 1
			started_battle_ids.append(String(battle.get("battle_id")))
			break
	return started_battle_ids


func telemetry() -> Dictionary:
	var active_cnt: int = 0
	var combat_cnt: int = 0
	for b_v in _bands.values():
		var b: PirateBand = b_v as PirateBand
		if b.active:
			active_cnt += 1
			if b.in_combat:
				combat_cnt += 1
	return {
		"active_bands": active_cnt,
		"in_combat_bands": combat_cnt,
		"total_bands": _bands.size(),
		"deterred_count": _deterred_count,
		"encounters_triggered": _encounters_triggered,
	}


func export_save_state() -> Dictionary:
	var bands_out: Dictionary = {}
	for bid_v in _sorted_band_ids():
		var bid: String = String(bid_v)
		var b: PirateBand = _bands[bid] as PirateBand
		var ser_ships: Array = []
		for sh_v in b.ships:
			var sh: Dictionary = sh_v as Dictionary
			ser_ships.append({
				"ship_id": String(sh["ship_id"]),
				"ship_type_id": String(sh["ship_type_id"]),
				"crew_count": int(sh["crew_count"]),
				"hull_raw": int(sh["current_hull_raw"]),
				"hull_scale": int(sh["hull_scale"]),
			})
		bands_out[bid] = {
			"band_id": b.band_id,
			"name_zh_tw": b.name_zh_tw,
			"circle_gov_id": b.circle_gov_id,
			"chokepoint_id": b.chokepoint_id,
			"ship_type_ids": b.ship_type_ids.duplicate(),
			"ships": ser_ships,
			"armory_pts": b.armory_pts,
			"active": b.active,
			"in_combat": b.in_combat,
			"cooldown_until_tick": b.cooldown_until_tick,
			"respawn_at_tick": b.respawn_at_tick,
			"current_bucket_id": b.current_bucket_id,
			"patrol_cursor": b.patrol_cursor,
			"patrol_buckets": b.patrol_buckets.duplicate(),
		}
	return {
		"enabled": enabled(),
		"initialized": _initialized,
		"spawn_seq": _spawn_seq,
		"deterred_count": _deterred_count,
		"encounters_triggered": _encounters_triggered,
		"bands": bands_out,
	}


func restore_save_state(st: Variant) -> Dictionary:
	if st == null or not (st is Dictionary):
		return {"ok": true}
	var state: Dictionary = st as Dictionary
	if state.has("enabled"):
		_config["enabled"] = bool(state["enabled"])
	_initialized = bool(state.get("initialized", false))
	_spawn_seq = int(state.get("spawn_seq", 0))
	_deterred_count = int(state.get("deterred_count", 0))
	_encounters_triggered = int(state.get("encounters_triggered", 0))
	_bands.clear()
	var bands_in: Variant = state.get("bands", {})
	if bands_in is Dictionary:
		for bid_v in (bands_in as Dictionary):
			var bd: Dictionary = (bands_in as Dictionary)[bid_v] as Dictionary
			var ships_rebuilt: Array = []
			for sd_v in (bd.get("ships", []) as Array):
				var sd: Dictionary = sd_v as Dictionary
				var st_id: String = String(sd["ship_type_id"])
				if not _ship_types.has(st_id):
					continue
				var mk_r: Dictionary = Fleet.make_ship(
					String(sd["ship_id"]),
					_ship_types[st_id] as Dictionary,
					int(sd["crew_count"]),
					int(sd["hull_scale"]),
					int(sd["hull_raw"])
				)
				if bool(mk_r.get("ok", false)):
					ships_rebuilt.append(mk_r["ship"])
			var b: PirateBand = PirateBand.new()
			b.band_id = String(bd["band_id"])
			b.name_zh_tw = String(bd["name_zh_tw"])
			b.circle_gov_id = String(bd["circle_gov_id"])
			b.chokepoint_id = String(bd["chokepoint_id"])
			b.ship_type_ids = []
			for xt_v in (bd.get("ship_type_ids", []) as Array):
				b.ship_type_ids.append(String(xt_v))
			b.ships = ships_rebuilt
			b.armory_pts = int(bd.get("armory_pts", 0))
			b.active = bool(bd.get("active", true))
			b.in_combat = bool(bd.get("in_combat", false))
			b.cooldown_until_tick = int(bd.get("cooldown_until_tick", 0))
			b.respawn_at_tick = int(bd.get("respawn_at_tick", 0))
			b.current_bucket_id = int(bd.get("current_bucket_id", 0))
			b.patrol_cursor = int(bd.get("patrol_cursor", 0))
			b.patrol_buckets = []
			for pb_v in (bd.get("patrol_buckets", []) as Array):
				b.patrol_buckets.append(int(pb_v))
			_bands[String(bid_v)] = b
	return {"ok": true}
