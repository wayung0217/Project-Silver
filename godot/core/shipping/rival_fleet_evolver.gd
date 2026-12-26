class_name RivalFleetEvolver
extends RefCounted

## 《白銀世紀》G26 宿敵開局編制與雙軌多樣化船隊演化器（GDScript，1:1 對齊 rival_fleet_evolver.py）。
## 職責邊界：
## 1. 確定性均衡抽選 4 / 6 / 8 / 12 家傳奇宿敵商號（覆蓋四大流派與五大商圈，避開玩家母港）。
## 2. 套用三檔起跑家底（humble / steady / wealthy）與三檔商戰風氣（gentle / standard / cutthroat）。
## 3. 每 30 天低頻雙軌造船（軌道 A：滿載擴容；軌道 B：保留盈餘另開新隊）。
## 4. 五商船多樣化評分與「不拖速＋貨值風險成本」彈性武裝護航。
## 5. 嚴守邊界：不跨城開商棧、不建工坊、不掛載自動航線（留待 G27）。

const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")

const BPS_DENOM: int = 10000
const DOCTRINE_ORDER: Array[String] = [
	"industrial_monopolist", "ocean_galleon", "speculative_clipper", "bulk_lifeline",
]


static func _deterministic_str_hash(s: String) -> int:
	## 跨進程、跨語言完全確定性之純整數字串雜湊（與 Python 1:1 同式）。
	var total: int = 0
	for i in range(s.length()):
		total += (i + 1) * s.unicode_at(i)
	return total

var _enabled: bool = true
var _director_enabled: bool = true
var _fleet_review_interval_days: int = 30
var _add_ship_min_load_ratio_bps: int = 6800
var _priority_expand_fleet_max_ships: int = 3
var _max_orders_per_review: int = 2
var _max_ships_per_fleet: int = 5
var _max_fleets_general: int = 5
var _max_fleets_wealthy: int = 8
var _wealthy_cash_threshold: Array = []
var _wealthy_preferred_min_cargo_capacity: Array = []
var _new_fleet_min_retained_surplus: Array = []
var _working_capital_reserve: Array = []
var _working_capital_per_ship: Array = []
var _diversity_unowned_bonus_bps: int = 2500
var _escort_min_polity_tier: int = 2
var _escort_high_value_cash_threshold: Array = []
var _merchant_ship_types: Array[String] = []
var _doctrine_ship_affinity: Dictionary = {}
var _starting_presets: Dictionary = {}
var _aggression_multipliers: Dictionary = {}

var _rival_doctrines: Dictionary = {}      # trader_id -> doctrine
var _rival_home_ports: Dictionary = {}     # trader_id -> port_id
var _rival_display_names: Dictionary = {}  # trader_id -> display_name_zh
var _starting_preset_id: String = "humble"
var _aggression_id: String = "standard"

var _fleet_created_ticks: Dictionary = {}  # fleet_id -> tick_idx
var _next_fleet_seq: Dictionary = {}       # trader_id -> next seq int
var _last_new_fleet_day: Dictionary = {}   # trader_id -> day_index
var _load_samples: Dictionary = {}         # fleet_id -> Array[int] (bps)
var _orders_placed_by_type: Dictionary = {}
var _new_fleets_formed: int = 0
var _track_a_orders: int = 0
var _track_b_orders: int = 0


func _init(
		raw_cfg: Dictionary,
		rival_doctrines: Dictionary,
		rival_home_ports: Dictionary,
		rival_display_names: Dictionary = {},
		starting_preset_id: String = "humble",
		aggression_id: String = "standard",
		initial_fleet_created_ticks: Dictionary = {}) -> void:
	_enabled = bool(raw_cfg.get("enabled", true))
	_director_enabled = bool(raw_cfg.get("director_enabled", true))
	_fleet_review_interval_days = maxi(1, int(raw_cfg.get("fleet_review_interval_days", 30)))
	var load_bf: Array = _parse_bf_safe(raw_cfg.get("add_ship_min_load_ratio", "0.68"), 68, 100)
	_add_ship_min_load_ratio_bps = BigFrac.floor_int(BigFrac.mul(load_bf, BigFrac.from_int(BPS_DENOM)))
	_priority_expand_fleet_max_ships = maxi(1, int(raw_cfg.get("priority_expand_fleet_max_ships", 3)))
	_max_orders_per_review = maxi(1, int(raw_cfg.get("max_orders_per_review", 2)))
	_max_ships_per_fleet = maxi(1, int(raw_cfg.get("max_ships_per_fleet", 5)))
	_max_fleets_general = maxi(1, int(raw_cfg.get("max_fleets_general", 5)))
	_max_fleets_wealthy = maxi(1, int(raw_cfg.get("max_fleets_wealthy", 8)))
	_wealthy_cash_threshold = _parse_bf_safe(raw_cfg.get("wealthy_cash_threshold", "120000"), 120000, 1)
	_wealthy_preferred_min_cargo_capacity = _parse_bf_safe(raw_cfg.get("wealthy_preferred_min_cargo_capacity", "300"), 300, 1)
	_new_fleet_min_retained_surplus = _parse_bf_safe(raw_cfg.get("new_fleet_min_retained_surplus", "18000"), 18000, 1)
	_working_capital_reserve = _parse_bf_safe(raw_cfg.get("working_capital_reserve", "15000"), 15000, 1)
	_working_capital_per_ship = _parse_bf_safe(raw_cfg.get("working_capital_per_ship", "2500"), 2500, 1)
	_diversity_unowned_bonus_bps = int(raw_cfg.get("diversity_unowned_bonus_bps", 2500))
	_escort_min_polity_tier = int(raw_cfg.get("escort_min_polity_tier", 2))
	_escort_high_value_cash_threshold = _parse_bf_safe(raw_cfg.get("escort_high_value_cash_threshold", "45000"), 45000, 1)

	_merchant_ship_types = []
	var mt_v: Variant = raw_cfg.get("merchant_ship_types", [])
	if mt_v is Array:
		for x in (mt_v as Array):
			var sx: String = String(x)
			if not sx.is_empty():
				_merchant_ship_types.append(sx)

	_doctrine_ship_affinity = {}
	var da_v: Variant = raw_cfg.get("doctrine_ship_affinity", {})
	if da_v is Dictionary:
		for dk in (da_v as Dictionary):
			var dv: Variant = (da_v as Dictionary)[dk]
			if dv is Dictionary:
				var m: Dictionary = {}
				for sk in (dv as Dictionary):
					m[String(sk)] = int((dv as Dictionary)[sk])
				_doctrine_ship_affinity[String(dk)] = m

	_starting_presets = {}
	var rp_v: Variant = raw_cfg.get("starting_presets", {})
	if rp_v is Dictionary:
		for pid in (rp_v as Dictionary):
			var pv: Dictionary = (rp_v as Dictionary)[pid]
			_starting_presets[String(pid)] = {
				"starting_silver": _parse_bf_safe(pv.get("starting_silver", "20000"), 20000, 1),
				"ship_type_id": String(pv.get("ship_type_id", "")),
			}

	_aggression_multipliers = {}
	var ra_v: Variant = raw_cfg.get("aggression_multipliers", {})
	if ra_v is Dictionary:
		for aid in (ra_v as Dictionary):
			var av: Dictionary = (ra_v as Dictionary)[aid]
			_aggression_multipliers[String(aid)] = {
				"surplus_req_bps": int(av.get("surplus_req_bps", 10000)),
				"load_ratio_delta_bps": int(av.get("load_ratio_delta_bps", 0)),
				"new_fleet_cooldown_days": int(av.get("new_fleet_cooldown_days", 30)),
			}
	if _aggression_multipliers.is_empty():
		_aggression_multipliers["standard"] = {"surplus_req_bps": 10000, "load_ratio_delta_bps": 0, "new_fleet_cooldown_days": 30}

	_rival_doctrines = rival_doctrines.duplicate()
	_rival_home_ports = rival_home_ports.duplicate()
	_rival_display_names = rival_display_names.duplicate()
	_starting_preset_id = starting_preset_id
	_aggression_id = aggression_id if _aggression_multipliers.has(aggression_id) else "standard"
	_fleet_created_ticks = initial_fleet_created_ticks.duplicate()


static func _parse_bf_safe(v: Variant, num_def: int, den_def: int) -> Array:
	if v is Array and (v as Array).size() == 2:
		return v as Array
	if typeof(v) == TYPE_INT:
		return BigFrac.from_int(int(v))
	if typeof(v) == TYPE_STRING:
		var r: Dictionary = WorldDataLoader.parse_exact_fraction(String(v), "rival_tycoon")
		if bool(r.get("ok", false)):
			return r["value"] as Array
	return BigFrac.make_ints(num_def, den_def)


static func select_rivals_balanced(
		rival_pool: Array,
		rival_count: int,
		player_home_port_id: String = "",
		city_circles: Dictionary = {}) -> Array:
	if rival_count >= rival_pool.size():
		return rival_pool.duplicate()
	if rival_count <= 0:
		return []

	var by_doc: Dictionary = {}
	for d in DOCTRINE_ORDER:
		by_doc[d] = []
	var other: Array = []
	for tr_v in rival_pool:
		var tr: Dictionary = tr_v
		var doc: String = String(tr.get("doctrine", ""))
		if by_doc.has(doc):
			(by_doc[doc] as Array).append(tr)
		else:
			other.append(tr)

	var picked: Array = []
	var seen_circles: Dictionary = {}
	var used_ids: Dictionary = {}
	while picked.size() < rival_count:
		var progressed: bool = false
		for d in DOCTRINE_ORDER:
			if picked.size() >= rival_count:
				break
			var cands: Array = []
			for tr_v in (by_doc[d] as Array):
				var tr: Dictionary = tr_v
				if not used_ids.has(String(tr["trader_id"])):
					cands.append(tr)
			if cands.is_empty():
				continue
			cands.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var a_fls: Array = a.get("fleets", [])
				var b_fls: Array = b.get("fleets", [])
				var a_hp: String = String((a_fls[0] as Dictionary)["home_port_id"]) if not a_fls.is_empty() else ""
				var b_hp: String = String((b_fls[0] as Dictionary)["home_port_id"]) if not b_fls.is_empty() else ""
				var a_col: int = 1 if (not player_home_port_id.is_empty() and a_hp == player_home_port_id) else 0
				var b_col: int = 1 if (not player_home_port_id.is_empty() and b_hp == player_home_port_id) else 0
				if a_col != b_col:
					return a_col < b_col
				var a_seen: int = 1 if seen_circles.has(String(city_circles.get(a_hp, ""))) else 0
				var b_seen: int = 1 if seen_circles.has(String(city_circles.get(b_hp, ""))) else 0
				if a_seen != b_seen:
					return a_seen < b_seen
				return String(a["trader_id"]) < String(b["trader_id"])
			)
			var chosen: Dictionary = cands[0]
			picked.append(chosen)
			used_ids[String(chosen["trader_id"])] = true
			var c_fls: Array = chosen.get("fleets", [])
			var c_hp: String = String((c_fls[0] as Dictionary)["home_port_id"]) if not c_fls.is_empty() else ""
			var c_cid: String = String(city_circles.get(c_hp, ""))
			if not c_cid.is_empty():
				seen_circles[c_cid] = true
			progressed = true
		if not progressed:
			break

	if picked.size() < rival_count:
		for tr_v in other:
			if picked.size() >= rival_count:
				break
			var tr: Dictionary = tr_v
			if not used_ids.has(String(tr["trader_id"])):
				picked.append(tr)
				used_ids[String(tr["trader_id"])] = true
	return picked


static func resolve_starting_preset(raw_cfg: Dictionary, preset_id: String) -> Dictionary:
	var rp_v: Variant = raw_cfg.get("starting_presets", {})
	if rp_v is Dictionary and (rp_v as Dictionary).has(preset_id):
		var pv: Dictionary = (rp_v as Dictionary)[preset_id]
		return {
			"starting_silver": _parse_bf_safe(pv.get("starting_silver", "20000"), 20000, 1),
			"ship_type_id": String(pv.get("ship_type_id", "")),
		}
	return {"starting_silver": BigFrac.from_int(20000), "ship_type_id": ""}


static func score_escort_candidate(
		main_cargo_speed: Array,
		escort_speed: Array,
		escort_deterrence: Array,
		escort_role: String,
		polity_tier: int,
		min_polity_tier: int,
		is_high_value_route: bool) -> bool:
	if BigFrac.cmp(escort_speed, main_cargo_speed) < 0:
		return false
	if BigFrac.sign_of(escort_deterrence) <= 0:
		return false
	if escort_role == Fleet.ROLE_WARSHIP:
		if polity_tier < min_polity_tier:
			return false
		if not is_high_value_route:
			return false
	return true


func enabled() -> bool:
	return _enabled


func active_rival_ids() -> Array[String]:
	var out: Array[String] = []
	for k in _rival_doctrines:
		out.append(String(k))
	out.sort()
	return out


func starting_preset_id() -> String:
	return _starting_preset_id


func aggression_id() -> String:
	return _aggression_id


func display_name_of(trader_id: String) -> String:
	return String(_rival_display_names.get(trader_id, trader_id))


func doctrine_of(trader_id: String) -> String:
	return String(_rival_doctrines.get(trader_id, ""))


func created_tick_of_fleet(fleet_id: String) -> int:
	return int(_fleet_created_ticks.get(fleet_id, 0))


func telemetry() -> Dictionary:
	return {
		"active_rivals": _rival_doctrines.size(),
		"starting_preset_id": _starting_preset_id,
		"aggression_id": _aggression_id,
		"orders_placed_by_type": _orders_placed_by_type.duplicate(),
		"new_fleets_formed": _new_fleets_formed,
		"track_a_orders": _track_a_orders,
		"track_b_orders": _track_b_orders,
	}


func to_save_dict() -> Dictionary:
	return {
		"rival_doctrines": _rival_doctrines.duplicate(),
		"rival_home_ports": _rival_home_ports.duplicate(),
		"rival_display_names": _rival_display_names.duplicate(),
		"starting_preset_id": _starting_preset_id,
		"aggression_id": _aggression_id,
		"fleet_created_ticks": _fleet_created_ticks.duplicate(),
		"next_fleet_seq": _next_fleet_seq.duplicate(),
		"last_new_fleet_day": _last_new_fleet_day.duplicate(),
		"load_samples": _load_samples.duplicate(true),
		"orders_placed_by_type": _orders_placed_by_type.duplicate(),
		"new_fleets_formed": _new_fleets_formed,
		"track_a_orders": _track_a_orders,
		"track_b_orders": _track_b_orders,
	}


func restore_save_dict(d: Dictionary) -> void:
	if d.has("starting_preset_id"):
		_starting_preset_id = String(d["starting_preset_id"])
	if d.has("aggression_id"):
		_aggression_id = String(d["aggression_id"])
	if d.get("rival_doctrines", null) is Dictionary:
		_rival_doctrines = (d["rival_doctrines"] as Dictionary).duplicate()
	if d.get("rival_home_ports", null) is Dictionary:
		_rival_home_ports = (d["rival_home_ports"] as Dictionary).duplicate()
	if d.get("rival_display_names", null) is Dictionary:
		_rival_display_names = (d["rival_display_names"] as Dictionary).duplicate()
	if d.get("fleet_created_ticks", null) is Dictionary:
		_fleet_created_ticks = (d["fleet_created_ticks"] as Dictionary).duplicate()
	if d.get("next_fleet_seq", null) is Dictionary:
		_next_fleet_seq = (d["next_fleet_seq"] as Dictionary).duplicate()
	if d.get("last_new_fleet_day", null) is Dictionary:
		_last_new_fleet_day = (d["last_new_fleet_day"] as Dictionary).duplicate()
	if d.get("load_samples", null) is Dictionary:
		_load_samples = (d["load_samples"] as Dictionary).duplicate(true)
	if d.get("orders_placed_by_type", null) is Dictionary:
		_orders_placed_by_type = (d["orders_placed_by_type"] as Dictionary).duplicate()
	_new_fleets_formed = int(d.get("new_fleets_formed", 0))
	_track_a_orders = int(d.get("track_a_orders", 0))
	_track_b_orders = int(d.get("track_b_orders", 0))


func _agg_profile() -> Dictionary:
	return _aggression_multipliers.get(_aggression_id, {"surplus_req_bps": 10000, "load_ratio_delta_bps": 0, "new_fleet_cooldown_days": 30}) as Dictionary


func _record_daily_loads(world: Variant) -> void:
	var cfg: Dictionary = world.config()
	var pg_sp: Dictionary = cfg["per_good_cargo_spaces"]
	var def_sp: Variant = cfg["default_good_cargo_space"]
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[0]) != trader_type:
			continue
		var tid: String = String(fl.owner_account_ref[1])
		if not _rival_doctrines.has(tid):
			continue
		var cap_bf: Array = BigFrac.from_int_frac(fl.total_cargo_capacity)
		if BigFrac.sign_of(cap_bf) <= 0:
			continue
		var rem_bf: Array = fl.remaining_cargo_space_big(pg_sp, def_sp)
		var used_bf: Array = BigFrac.sub(cap_bf, rem_bf)
		if BigFrac.sign_of(used_bf) < 0:
			used_bf = BigFrac.zero()
		var bps: int = BigFrac.floor_int(BigFrac.div(BigFrac.mul(used_bf, BigFrac.from_int(BPS_DENOM)), cap_bf))
		bps = clampi(bps, 0, BPS_DENOM)
		if not _load_samples.has(fl.fleet_id):
			_load_samples[fl.fleet_id] = []
		var arr: Array = _load_samples[fl.fleet_id]
		arr.append(bps)
		while arr.size() > 30:
			arr.remove_at(0)


func _claim_ready_orders(world: Variant, day_index: int, tick_idx: int) -> void:
	var sb_v: Variant = world.shipbuilding_manager()
	if sb_v == null:
		return
	var sb: Shipbuilding = sb_v as Shipbuilding
	if not sb.enabled():
		return
	var world_ctx: Dictionary = world.build_ctx_snapshot()
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var ready_orders: Array = sb.list_orders(null, null, Shipbuilding.STATUS_READY_FOR_PICKUP)
	for o_v in ready_orders:
		var order: Dictionary = o_v
		var buyer: Array = order["buyer_account"]
		if String(buyer[0]) != trader_type:
			continue
		var tid: String = String(buyer[1])
		if not _rival_doctrines.has(tid):
			continue
		var target_fid_v: Variant = order.get("target_fleet_id", null)
		if target_fid_v != null:
			var tfid: String = String(target_fid_v)
			var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(tfid)
			if fl != null and fl.status == Fleet.STATUS_DOCKED and fl.current_port_id == order["port_id"] and not fl.is_repairing(tick_idx) and fl.ships.size() < _max_ships_per_fleet:
				var cr_a: Dictionary = sb.claim_order(world_ctx, String(order["order_id"]), buyer, day_index, tick_idx, tfid)
				if bool(cr_a.get("ok", false)):
					if world.has_method("_consume_accounting_events"):
						world._consume_accounting_events(cr_a.get("accounting_events", []))
					continue
			var wait_base_day: int = int(order["ready_day"]) if order.get("ready_day", null) != null else day_index
			if day_index - wait_base_day < 30:
				continue

		var seq: int = int(_next_fleet_seq.get(tid, 2))
		var new_fid: String = "%s_fleet_%d" % [tid, seq]
		while world.fleet_registry().get_fleet(new_fid) != null:
			seq += 1
			new_fid = "%s_fleet_%d" % [tid, seq]
		_next_fleet_seq[tid] = seq + 1
		var cr_b: Dictionary = sb.claim_order(world_ctx, String(order["order_id"]), buyer, day_index, tick_idx, null, new_fid, String(order["port_id"]))
		if bool(cr_b.get("ok", false)):
			if world.has_method("_consume_accounting_events"):
				world._consume_accounting_events(cr_b.get("accounting_events", []))
			_fleet_created_ticks[new_fid] = tick_idx
			_last_new_fleet_day[tid] = day_index
			_new_fleets_formed += 1
			var ae = world.accounting_engine()
			if ae != null:
				ae.register_fleet_owner(new_fid, buyer)


func _choose_best_ship_and_port(
		world: Variant,
		trader_id: String,
		cash_bf: Array,
		owned_types: Dictionary,
		prefer_shallow: bool,
		escort_main_speed: Variant,
		budget_bf: Array,
		day_index: int) -> Dictionary:
	var sb: Shipbuilding = world.shipbuilding_manager() as Shipbuilding
	var doc: String = String(_rival_doctrines.get(trader_id, "bulk_lifeline"))
	var aff: Dictionary = _doctrine_ship_affinity.get(doc, _doctrine_ship_affinity.get("bulk_lifeline", {}))
	var home_port: String = String(_rival_home_ports.get(trader_id, ""))
	var acct_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER], trader_id]

	var ship_types: Dictionary = sb.ship_types()
	var cand_types: Array[String] = []
	if not _merchant_ship_types.is_empty():
		cand_types = _merchant_ship_types.duplicate()
	else:
		var st_keys: Array = ship_types.keys()
		st_keys.sort()
		for k_v in st_keys:
			var sp0: Dictionary = ship_types[k_v]
			if bool(sp0.get("is_ai_trade_ship", false)) and bool(sp0.get("buildable", false)):
				cand_types.append(String(k_v))
	if escort_main_speed != null and BigFrac.cmp(cash_bf, _escort_high_value_cash_threshold) >= 0:
		var st_keys2: Array = ship_types.keys()
		st_keys2.sort()
		for k_v2 in st_keys2:
			var k_s: String = String(k_v2)
			var sp2: Dictionary = ship_types[k_v2]
			if String(sp2.get("ship_role", "")) == Fleet.ROLE_WARSHIP and bool(sp2.get("buildable", false)) and BigFrac.cmp(BigFrac.from_variant(sp2["speed_cells_per_tick"]), escort_main_speed as Array) >= 0 and not cand_types.has(k_s):
				cand_types.append(k_s)

	var best_score: int = -1
	var best_port: String = ""
	var best_type: String = ""
	var port_ids: Array = world.sea_chart().list_port_ids()
	port_ids.sort()
	var pg_v: Variant = world.polity_governance()

	for st_id in cand_types:
		if not ship_types.has(st_id):
			continue
		var st_spec: Dictionary = ship_types[st_id]
		if not bool(st_spec.get("buildable", false)):
			continue
		var ref_px: Array = BigFrac.from_variant(st_spec["reference_price"])
		if BigFrac.cmp(ref_px, budget_bf) > 0:
			continue
		var st_role: String = String(st_spec.get("ship_role", ""))
		var st_draft: String = String(st_spec.get("draft_class", "deep"))
		for pid_v in port_ids:
			var pid: String = String(pid_v)
			var fac: Dictionary = sb.facility_of(pid)
			if fac.is_empty():
				continue
			if sb.active_slot_count(pid) >= Shipbuilding.facility_max_active_orders(fac, sb.config()):
				continue
			var hl = world.harbor_lighterage_manager()
			var h_depth: String = String(hl.harbor_depth_of(pid)) if hl != null else "deep"
			var pg_q: Variant = world.polity_governance() if world.has_method("polity_governance") else null
			var gov_prio_q: bool = false
			var fee_mult_q: Variant = null
			if pg_q != null and bool(pg_q.call("enabled")):
				var terms_q: Dictionary = pg_q.call("governor_shipyard_terms", pid, [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER], trader_id]) as Dictionary
				gov_prio_q = bool(terms_q.get("is_governor_priority", false))
				fee_mult_q = terms_q.get("cash_fee_multiplier", null)
			var q: Dictionary = sb.quote_order(pid, st_id, h_depth, gov_prio_q, fee_mult_q)
			if q.is_empty() or not bool(q.get("eligible", false)):
				continue
			var score: int = 0
			if st_role == Fleet.ROLE_WARSHIP:
				if escort_main_speed == null:
					continue
				var tier: int = 0
				if pg_v != null and bool((pg_v as Object).call("enabled")):
					tier = int((pg_v as Object).call("standing_tier_for_city", acct_ref, pid))
				if not score_escort_candidate(
					escort_main_speed as Array,
					BigFrac.from_variant(st_spec["speed_cells_per_tick"]),
					BigFrac.from_variant(st_spec["deterrence_rating"]),
					st_role,
					tier,
					_escort_min_polity_tier,
					true
				):
					continue
				score = 165
			else:
				score = int(aff.get(st_id, 100))
				if prefer_shallow and st_draft == "shallow":
					score += 35
				elif not prefer_shallow and st_draft == "deep":
					score += 35
				if not owned_types.has(st_id):
					score += int((score * _diversity_unowned_bonus_bps) / BPS_DENOM)
					var already_ord: int = int(_orders_placed_by_type.get(st_id, 0))
					score += maxi(0, 90 - already_ord * 20)
				if BigFrac.cmp(cash_bf, _wealthy_cash_threshold) >= 0 and st_draft == "deep" and BigFrac.cmp(BigFrac.from_variant(st_spec["cargo_capacity"]), _wealthy_preferred_min_cargo_capacity) >= 0:
					score += 30
			if pid == home_port:
				score += 12
			if score > best_score or (score == best_score and ((day_index + _deterministic_str_hash(pid)) % 3 == 0)):
				best_score = score
				best_port = pid
				best_type = st_id
	if best_port.is_empty() or best_type.is_empty():
		return {}
	return {"port_id": best_port, "ship_type_id": best_type}


func on_day_end(world: Variant, day_index: int, tick_idx: int) -> void:
	if not _enabled:
		return
	_record_daily_loads(world)
	_claim_ready_orders(world, day_index, tick_idx)

	if day_index % _fleet_review_interval_days != 0:
		return
	var sb_v: Variant = world.shipbuilding_manager()
	if sb_v == null:
		return
	var sb: Shipbuilding = sb_v as Shipbuilding
	if not sb.enabled():
		return

	var agg: Dictionary = _agg_profile()
	var min_load_bps: int = clampi(_add_ship_min_load_ratio_bps + int(agg["load_ratio_delta_bps"]), 1000, 9800)
	var surplus_req: Array = BigFrac.mul(_new_fleet_min_retained_surplus, BigFrac.make_ints(int(agg["surplus_req_bps"]), BPS_DENOM))
	var money_scale: int = int(world.config()["money_scale"])
	var led: Ledger = world.ledger()
	var world_ctx: Dictionary = world.build_ctx_snapshot()
	var max_per_trader: int = int(sb.config()["max_concurrent_orders_per_trader"])
	var max_per_fleet: int = int(sb.config()["max_concurrent_orders_per_fleet"])
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var all_fleets: Array = world.fleet_registry().list_fleets()
	var max_orders_review: int = maxi(1, _max_orders_per_review)
	var prio_max_ships: int = maxi(1, _priority_expand_fleet_max_ships)

	var dir_v: Variant = world.rival_tycoon_director() if world.has_method("rival_tycoon_director") else null
	for tid in active_rival_ids():
		if dir_v != null and bool((dir_v as Object).call("is_investment_paused", tid)):
			continue
		var acct_idx: int = led.find_account(Ledger.AccountType.TRADER, tid)
		if acct_idx < 0:
			continue
		var acct_ref: Array = [trader_type, tid]
		if sb.open_orders_for_owner_count(acct_ref) >= max_per_trader:
			continue
		var guard: Dictionary = compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
		var cash_bf: Array = guard["cash_bf"] as Array
		var budget_bf: Array = guard["available_bf"] as Array
		if BigFrac.sign_of(budget_bf) <= 0:
			continue

		var trader_fleets: Array = []
		var owned_types: Dictionary = {}
		for fl_v in all_fleets:
			var fl: Fleet.FleetInstance = fl_v
			if String(fl.owner_account_ref[0]) == trader_type and String(fl.owner_account_ref[1]) == tid:
				trader_fleets.append(fl)
				for sh_v in fl.ships:
					owned_types[String((sh_v as Dictionary)["ship_type_id"])] = true
		if trader_fleets.is_empty():
			continue
		trader_fleets.sort_custom(func(a: Fleet.FleetInstance, b: Fleet.FleetInstance) -> bool:
			return a.fleet_id < b.fleet_id
		)

		var orders_this_review: int = 0

		# 1) 優先執行軌道 A：先把船數 < priority_expand_fleet_max_ships (3) 之活躍獲利商隊擴編至 2~3 艘
		for fl_v in trader_fleets:
			if orders_this_review >= max_orders_review or sb.open_orders_for_owner_count(acct_ref) >= max_per_trader or BigFrac.sign_of(budget_bf) <= 0:
				break
			var fl_p: Fleet.FleetInstance = fl_v
			if fl_p.ships.size() >= prio_max_ships:
				continue
			var r_a1: Dictionary = _try_place_track_a(world, sb, world_ctx, led, acct_idx, acct_ref, tid, fl_p, owned_types, cash_bf, budget_bf, min_load_bps, max_per_fleet, money_scale, day_index)
			if bool(r_a1["ok"]):
				orders_this_review += 1
				cash_bf = r_a1["cash_bf"] as Array
				budget_bf = r_a1["budget_bf"] as Array

		# 2) 軌道 B（保留盈餘另開新隊）：將剩餘超額保留盈餘投入開新隊
		var max_fleets: int = _max_fleets_wealthy if BigFrac.cmp(cash_bf, _wealthy_cash_threshold) >= 0 else _max_fleets_general
		var last_new_d: int = int(_last_new_fleet_day.get(tid, -999))
		if orders_this_review < max_orders_review and sb.open_orders_for_owner_count(acct_ref) < max_per_trader and trader_fleets.size() < max_fleets and BigFrac.cmp(budget_bf, surplus_req) >= 0 and (day_index - last_new_d) >= int(agg["new_fleet_cooldown_days"]):
			var hp: String = String(_rival_home_ports.get(tid, ""))
			var hl_b = world.harbor_lighterage_manager()
			var hp_shallow: bool = hl_b != null and not hp.is_empty() and String(hl_b.harbor_depth_of(hp)) == "shallow"
			var pick_b: Dictionary = _choose_best_ship_and_port(world, tid, cash_bf, owned_types, hp_shallow, null, budget_bf, day_index)
			if not pick_b.is_empty():
				var port_b: String = String(pick_b["port_id"])
				var pg_b: Variant = world.polity_governance() if world.has_method("polity_governance") else null
				var gov_prio_b: bool = false
				var fee_mult_b: Variant = null
				if pg_b != null and bool(pg_b.call("enabled")):
					var terms_b: Dictionary = pg_b.call("governor_shipyard_terms", port_b, acct_ref) as Dictionary
					gov_prio_b = bool(terms_b.get("is_governor_priority", false))
					fee_mult_b = terms_b.get("cash_fee_multiplier", null)
				var po_b: Dictionary = sb.place_order(world_ctx, port_b, acct_ref, String(pick_b["ship_type_id"]), null, day_index, true, _max_ships_per_fleet, gov_prio_b, fee_mult_b)
				if bool(po_b.get("ok", false)):
					if world.has_method("_consume_accounting_events"):
						world._consume_accounting_events(po_b.get("accounting_events", []))
					var st_b: String = String(pick_b["ship_type_id"])
					_orders_placed_by_type[st_b] = int(_orders_placed_by_type.get(st_b, 0)) + 1
					_track_b_orders += 1
					_last_new_fleet_day[tid] = day_index
					owned_types[st_b] = true
					orders_this_review += 1
					var g_b: Dictionary = compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
					cash_bf = g_b["cash_bf"] as Array
					budget_bf = g_b["available_bf"] as Array

		# 3) 若仍有額度與資金，繼續對船數 >= 3 且 < max_ships_per_fleet 之滿載船隊執行軌道 A 擴容
		for fl_v2 in trader_fleets:
			if orders_this_review >= max_orders_review or sb.open_orders_for_owner_count(acct_ref) >= max_per_trader or BigFrac.sign_of(budget_bf) <= 0:
				break
			var fl_o: Fleet.FleetInstance = fl_v2
			if fl_o.ships.size() < prio_max_ships:
				continue
			var r_a2: Dictionary = _try_place_track_a(world, sb, world_ctx, led, acct_idx, acct_ref, tid, fl_o, owned_types, cash_bf, budget_bf, min_load_bps, max_per_fleet, money_scale, day_index)
			if bool(r_a2["ok"]):
				orders_this_review += 1
				cash_bf = r_a2["cash_bf"] as Array
				budget_bf = r_a2["budget_bf"] as Array


static func compute_rival_capital_guard(
		world: Variant,
		trader_id: String,
		per_ship_bf: Array,
		fallback_reserve_bf: Array) -> Dictionary:
	var money_scale: int = int(world.config()["money_scale"])
	var qty_scale: int = int(world.config()["qty_scale"])
	var led: Ledger = world.ledger()
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var acct_ref: Array = [trader_type, trader_id]
	var acct_idx: int = led.find_account(Ledger.AccountType.TRADER, trader_id)
	var cash_bf: Array = BigFrac.make_ints(led.balance_of(acct_idx), money_scale) if acct_idx >= 0 else BigFrac.zero()
	var active_ships: int = 0
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[0]) == trader_type and String(fl.owner_account_ref[1]) == trader_id:
			active_ships += fl.ships.size()
	var sb_v: Variant = world.shipbuilding_manager()
	var pending_ships: int = 0
	if sb_v != null and (sb_v as Shipbuilding).enabled():
		pending_ships = (sb_v as Shipbuilding).open_orders_for_owner_count(acct_ref)
	var con_reserve_bf: Array = BigFrac.zero()
	var cids: PackedStringArray = world.list_city_ids()
	for cid_s in cids:
		var sim = world.get_city(cid_s)
		var cm = sim.construction_manager()
		if cm == null:
			continue
		for p_v in cm.list_projects():
			var proj: Dictionary = p_v
			if String(proj.get("status", "")) != "gathering_materials":
				continue
			var po: Array = proj.get("owner_account", [])
			if po.size() < 2 or String(po[0]) != trader_type or String(po[1]) != trader_id:
				continue
			var req_v: Variant = proj.get("required_materials", [])
			var del_v: Variant = proj.get("delivered_materials", [])
			var del_m: Dictionary = {}
			if del_v is Dictionary:
				del_m = del_v as Dictionary
			elif del_v is Array:
				for dp_v in (del_v as Array):
					var dp: Array = dp_v
					if dp.size() >= 2:
						del_m[String(dp[0])] = int(dp[1])
			var req_pairs: Array = []
			if req_v is Array:
				req_pairs = req_v as Array
			elif req_v is Dictionary:
				for gk in (req_v as Dictionary):
					req_pairs.append([gk, (req_v as Dictionary)[gk]])
			for pair_v in req_pairs:
				var pair: Array = pair_v
				var gid: String = String(pair[0])
				var rq: int = int(pair[1])
				var dq: int = int(del_m.get(gid, 0))
				var rem_q: int = maxi(0, rq - dq)
				if rem_q <= 0:
					continue
				var u_px: Array = BigFrac.from_int_frac(sim.market().price_model.base_price_of(gid))
				con_reserve_bf = BigFrac.add(con_reserve_bf, BigFrac.mul(BigFrac.make_ints(rem_q, qty_scale), u_px))
	# 預留 1.5x 動態跟價緩衝，防止木磚急單追價擊穿周轉金底線
	con_reserve_bf = BigFrac.mul(con_reserve_bf, BigFrac.make_ints(3, 2))
	var ship_floor_bf: Array = BigFrac.mul(per_ship_bf, BigFrac.from_int(active_ships + pending_ships)) if BigFrac.sign_of(per_ship_bf) > 0 else fallback_reserve_bf
	var floor_bf: Array = BigFrac.add(ship_floor_bf, con_reserve_bf)
	var avail_bf: Array = BigFrac.sub(cash_bf, floor_bf)
	if BigFrac.sign_of(avail_bf) < 0:
		avail_bf = BigFrac.zero()
	return {"cash_bf": cash_bf, "floor_bf": floor_bf, "available_bf": avail_bf}


func _try_place_track_a(
		world: Variant,
		sb: Shipbuilding,
		world_ctx: Dictionary,
		led: Ledger,
		acct_idx: int,
		acct_ref: Array,
		tid: String,
		fl: Fleet.FleetInstance,
		owned_types: Dictionary,
		cash_bf: Array,
		budget_bf: Array,
		min_load_bps: int,
		max_per_fleet: int,
		money_scale: int,
		day_index: int) -> Dictionary:
	if fl.ships.size() >= _max_ships_per_fleet:
		return {"ok": false, "cash_bf": cash_bf, "budget_bf": budget_bf}
	if sb.open_orders_for_fleet_count(fl.fleet_id) >= max_per_fleet:
		return {"ok": false, "cash_bf": cash_bf, "budget_bf": budget_bf}
	var samples: Array = _load_samples.get(fl.fleet_id, [])
	if samples.is_empty():
		return {"ok": false, "cash_bf": cash_bf, "budget_bf": budget_bf}
	var sum_bps: int = 0
	for s_v in samples:
		sum_bps += int(s_v)
	if int(sum_bps / samples.size()) < min_load_bps:
		return {"ok": false, "cash_bf": cash_bf, "budget_bf": budget_bf}
	var min_spd: Array = []
	var has_shallow: bool = false
	for sh_v in fl.ships:
		var sh_d: Dictionary = sh_v
		var st_s: Dictionary = sb.ship_types().get(String(sh_d["ship_type_id"]), {})
		if String(st_s.get("draft_class", "deep")) == "shallow":
			has_shallow = true
		var spd: Array = BigFrac.from_variant(st_s.get("speed_cells_per_tick", BigFrac.one()))
		if min_spd.is_empty() or BigFrac.cmp(spd, min_spd) < 0:
			min_spd = spd
	var pick_a: Dictionary = _choose_best_ship_and_port(world, tid, cash_bf, owned_types, has_shallow, min_spd, budget_bf, day_index)
	if pick_a.is_empty():
		return {"ok": false, "cash_bf": cash_bf, "budget_bf": budget_bf}
	var port_a: String = String(pick_a["port_id"])
	var pg_a: Variant = world.polity_governance() if world.has_method("polity_governance") else null
	var gov_prio_a: bool = false
	var fee_mult_a: Variant = null
	if pg_a != null and bool(pg_a.call("enabled")):
		var terms_a: Dictionary = pg_a.call("governor_shipyard_terms", port_a, acct_ref) as Dictionary
		gov_prio_a = bool(terms_a.get("is_governor_priority", false))
		fee_mult_a = terms_a.get("cash_fee_multiplier", null)
	var po_a: Dictionary = sb.place_order(world_ctx, port_a, acct_ref, String(pick_a["ship_type_id"]), fl.fleet_id, day_index, true, _max_ships_per_fleet, gov_prio_a, fee_mult_a)
	if not bool(po_a.get("ok", false)):
		return {"ok": false, "cash_bf": cash_bf, "budget_bf": budget_bf}
	if world.has_method("_consume_accounting_events"):
		world._consume_accounting_events(po_a.get("accounting_events", []))
	var st_a: String = String(pick_a["ship_type_id"])
	_orders_placed_by_type[st_a] = int(_orders_placed_by_type.get(st_a, 0)) + 1
	_track_a_orders += 1
	owned_types[st_a] = true
	var g_a: Dictionary = compute_rival_capital_guard(world, tid, _working_capital_per_ship, _working_capital_reserve)
	return {"ok": true, "cash_bf": g_a["cash_bf"] as Array, "budget_bf": g_a["available_bf"] as Array}
