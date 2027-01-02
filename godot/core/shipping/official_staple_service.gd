class_name OfficialStapleService
extends RefCounted

## 《白銀世紀》G26/G26B/G33 官督民生點對點擺渡服務（GDScript，1:1 對齊 official_staple_service.py）。
## 硬性邊界：
## 1. 僅服務標記為 official_staple 之雙港漕船，O(1) 僅讀兩港 allowed_goods（預設 18 種，永久排除 weapons/cannons）。
## 2. G33 三帶水位走廊（僅於 orig_days > dest_days + corridor_min_trigger_gap_days 且官銀 > min_safe_cash 時評估）：
##    - 純工業原料守門：pure_industrial_goods 嚴禁運往實耗 <= 0 之非中轉死港；中轉港上限 hub_industrial_relay_cap_days（14 天）。
##    - (A) 急診補缺防天花板：dest_days < 7.5，米／鹽 < 7 天維持免正毛利馳援，其餘貨物高於 55000 銀容許吸收至多 6% 稅磨損。
##    - (B) 起運港洩洪防地板：orig_days > 25（特產 33）且差 >= 5 天，高於 65000 銀容許吸收至多 6% 稅磨損。
##    - (C) 中段大落差平穩分流：差 >= 12 天且嚴格正毛利才平滑 35%，保留 7.5～25 天小落差套利走廊。
## 3. 兩輪公平混裝：候選 >= 2 項時第一輪單品上限 first_pass_max_cargo_ratio（35%），第二輪依序補滿。
## 4. 雙向即時折返與 O(1) 駐站情報接力（僅轉遞 observed_tick > 0 的既有配對港快照）。
## 5. 完全繞過 trader_ai 尋路與 trader_advisor 週檢，終身零擴編且排除於 PolityGovernance 商引與商首外。

const BigFrac = preload("res://core/num/big_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const HullRepair = preload("res://core/shipping/hull_repair.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")

const BPS_DENOM: int = 10000
const GAP_TIEBREAK_DIVISOR: int = 10
const INFINITE_STOCK_DAYS: int = 9999
const FORBIDDEN_GOODS: Array[String] = ["weapons", "cannons"]

const DEFAULT_ALLOWED_GOODS: Array[String] = [
	"rice",
	"salt",
	"tea",
	"sugar",
	"meat",
	"liquor",
	"tools",
	"cloth",
	"porcelain",
	"silk",
	"lacquerware",
	"spices",
	"timber",
	"bricks",
	"ore",
	"hemp",
	"raw_silk",
	"tung_oil",
]
const DEFAULT_EMERGENCY_GOODS: Array[String] = ["rice", "salt"]
const DEFAULT_CONSTRUCTION_GOODS: Array[String] = ["timber", "bricks"]
const DEFAULT_PURE_INDUSTRIAL_GOODS: Array[String] = ["ore", "hemp", "raw_silk", "tung_oil"]
const DEFAULT_STAPLE_RELAY_GOODS: Array[String] = ["rice", "salt"]
const DEFAULT_STAPLE_RELAY_HUB_PORTS: Array[String] = [
	"ningbo",
	"hongkong",
	"anping",
	"melaka",
	"nagasaki",
	"hoian",
	"manila",
	"makassar",
	"dengzhou",
	"yuegang",
	"busan",
	"ayutthaya",
	"batavia",
	"naha",
]
const DEFAULT_HUB_RELAY_PORTS: Array[String] = [
	"ningbo",
	"hongkong",
	"anping",
	"melaka",
	"nagasaki",
	"hoian",
	"dengzhou",
	"busan",
	"naha",
	"yuegang",
	"manila",
	"makassar",
	"batavia",
	"ayutthaya",
	"brunei",
]

const MARGIN_EXEMPT: int = 0
const MARGIN_LOW_ABSORB: int = 1
const MARGIN_GLUT_ABSORB: int = 2
const MARGIN_POSITIVE: int = 3

var _enabled: bool = true
var _allowed_goods: Array[String] = []
var _emergency_goods: Array[String] = []
var _construction_goods: Array[String] = []
var _pure_industrial_goods: Array[String] = []
var _hub_relay_ports: Array[String] = []
var _staple_relay_goods: Array[String] = []
var _staple_relay_hub_ports: Array[String] = []
var _emergency_stock_days: Array = []
var _emergency_target_stock_days: Array = []
var _dest_safety_stock_days: Array = []
var _origin_min_reserve_days: Array = []
var _construction_dest_max_days: Array = []
var _construction_origin_min_days: Array = []
var _idle_recheck_ticks: int = 6
var _idle_wait_ticks: int = 6
var _min_margin_ratio_bps: int = 0
var _min_cargo_ratio_bps: int = 500
var _hub_industrial_relay_cap_days: Array = []
var _min_safe_cash: Array = []
var _corridor_min_trigger_gap_days: Array = []
var _low_relief_trigger_days: Array = []
var _low_relief_target_days: Array = []
var _low_relief_origin_min_days: Array = []
var _low_relief_origin_gap_days: Array = []
var _hub_non_industrial_relief_days: Array = []
var _low_relief_loss_absorption_cash: Array = []
var _low_relief_max_loss_ratio_bps: int = 9400
var _high_glut_trigger_days: Array = []
var _high_glut_specialty_trigger_days: Array = []
var _min_relay_gap_days: Array = []
var _glut_relay_gap_ratio: Array = []
var _glut_loss_absorption_cash: Array = []
var _glut_max_loss_ratio_bps: int = 9400
var _mid_corridor_gap_days: Array = []
var _mid_corridor_smooth_ratio: Array = []
var _first_pass_max_cargo_ratio: Array = []
var _intel_relay_enabled: bool = true
var _extra_port_stay_ticks: int = 0
var _min_dispatch_units: int = 20
var _critical_staple_exempt_days: Array = []
var _staple_relay_hub_trigger_days: Array = []
var _staple_relay_hub_target_days: Array = []
var _staple_relay_hub_release_floor_days: Array = []
var _staple_relay_hub_origin_min_days: Array = []
var _staple_relay_hub_origin_reserve_days: Array = []
var _staple_relay_hub_release_min_gap_days: Array = []
var _commercial_emergency_stock_days: Array = []
var _commercial_emergency_target_stock_days: Array = []
var _commercial_origin_min_reserve_days: Array = []
var _commercial_route_cooldown_ticks: int = 72

var _trader_routes: Dictionary = {}        # trader_id -> [port_a, port_b]
var _trader_display_names: Dictionary = {} # trader_id -> display_name_zh
var _next_action_tick: Dictionary = {}     # fleet_id -> int
var _idle_pending_return: Dictionary = {}  # fleet_id -> bool
var _commercial_cooldown_until: Dictionary = {} # "trader_id|dest_id" -> tick_idx
var total_trips: int = 0
var total_units_moved_raw: int = 0
var emergency_trips: int = 0
var emergency_units_moved_raw: int = 0


func _init(
		raw_cfg: Dictionary,
		trader_routes: Dictionary,
		trader_display_names: Dictionary = {}) -> void:
	_enabled = bool(raw_cfg.get("enabled", true))
	_allowed_goods = _parse_str_list(raw_cfg.get("allowed_goods", DEFAULT_ALLOWED_GOODS), DEFAULT_ALLOWED_GOODS, true)
	_emergency_goods = _parse_str_list(raw_cfg.get("emergency_goods", DEFAULT_EMERGENCY_GOODS), DEFAULT_EMERGENCY_GOODS, true)
	_construction_goods = _parse_str_list(raw_cfg.get("construction_goods", DEFAULT_CONSTRUCTION_GOODS), DEFAULT_CONSTRUCTION_GOODS, true)
	_pure_industrial_goods = _parse_str_list(raw_cfg.get("pure_industrial_goods", DEFAULT_PURE_INDUSTRIAL_GOODS), DEFAULT_PURE_INDUSTRIAL_GOODS, true)
	_hub_relay_ports = _parse_str_list(raw_cfg.get("hub_relay_ports", DEFAULT_HUB_RELAY_PORTS), DEFAULT_HUB_RELAY_PORTS, false)
	_staple_relay_goods = _parse_str_list(raw_cfg.get("staple_relay_goods", DEFAULT_STAPLE_RELAY_GOODS), DEFAULT_STAPLE_RELAY_GOODS, true)
	_staple_relay_hub_ports = _parse_str_list(raw_cfg.get("staple_relay_hub_ports", DEFAULT_STAPLE_RELAY_HUB_PORTS), DEFAULT_STAPLE_RELAY_HUB_PORTS, false)

	_emergency_stock_days = _parse_bf_safe(raw_cfg.get("emergency_stock_days", "8"), 8)
	_emergency_target_stock_days = _parse_bf_safe(raw_cfg.get("emergency_target_stock_days", "14"), 14)
	_dest_safety_stock_days = _parse_bf_safe(raw_cfg.get("dest_safety_stock_days", "6"), 6)
	_origin_min_reserve_days = _parse_bf_safe(raw_cfg.get("origin_min_reserve_days", "8"), 8)
	_construction_dest_max_days = _parse_bf_safe(raw_cfg.get("construction_dest_max_days", raw_cfg.get("dest_safety_stock_days", "16")), 16)
	_construction_origin_min_days = _parse_bf_safe(raw_cfg.get("construction_origin_min_days", "5"), 5)
	_idle_recheck_ticks = maxi(1, int(raw_cfg.get("idle_recheck_ticks", raw_cfg.get("idle_wait_ticks", 6))))
	_idle_wait_ticks = maxi(1, int(raw_cfg.get("idle_wait_ticks", _idle_recheck_ticks)))
	_min_margin_ratio_bps = int(raw_cfg.get("min_margin_ratio_bps", 0))
	_min_cargo_ratio_bps = int(raw_cfg.get("min_cargo_ratio_bps", 500))

	_hub_industrial_relay_cap_days = _parse_bf_safe(raw_cfg.get("hub_industrial_relay_cap_days", "12"), 12)
	_min_safe_cash = _parse_bf_safe(raw_cfg.get("min_safe_cash", "3000"), 3000)
	_corridor_min_trigger_gap_days = _parse_bf_safe_ratio(raw_cfg.get("corridor_min_trigger_gap_days", "1.5"), 3, 2)
	_low_relief_trigger_days = _parse_bf_safe_ratio(raw_cfg.get("low_relief_trigger_days", "7.5"), 15, 2)
	_low_relief_target_days = _parse_bf_safe(raw_cfg.get("low_relief_target_days", "11"), 11)
	_low_relief_origin_min_days = _parse_bf_safe(raw_cfg.get("low_relief_origin_min_days", "5"), 5)
	_low_relief_origin_gap_days = _parse_bf_safe(raw_cfg.get("low_relief_origin_gap_days", "2"), 2)
	_hub_non_industrial_relief_days = _parse_bf_safe_ratio(raw_cfg.get("hub_non_industrial_relief_days", "6.5"), 13, 2)
	_low_relief_loss_absorption_cash = _parse_bf_safe(raw_cfg.get("low_relief_loss_absorption_cash", "55000"), 55000)
	_low_relief_max_loss_ratio_bps = int(raw_cfg.get("low_relief_max_loss_ratio_bps", 9400))
	_high_glut_trigger_days = _parse_bf_safe(raw_cfg.get("high_glut_trigger_days", "25"), 25)
	_high_glut_specialty_trigger_days = _parse_bf_safe(raw_cfg.get("high_glut_specialty_trigger_days", "33"), 33)
	_min_relay_gap_days = _parse_bf_safe(raw_cfg.get("min_relay_gap_days", "8"), 8)
	_glut_relay_gap_ratio = _parse_bf_safe_ratio(raw_cfg.get("glut_relay_gap_ratio", "0.50"), 1, 2)
	_glut_loss_absorption_cash = _parse_bf_safe(raw_cfg.get("glut_loss_absorption_cash", "65000"), 65000)
	_glut_max_loss_ratio_bps = int(raw_cfg.get("glut_max_loss_ratio_bps", 9400))
	_mid_corridor_gap_days = _parse_bf_safe(raw_cfg.get("mid_corridor_gap_days", "12"), 12)
	_mid_corridor_smooth_ratio = _parse_bf_safe_ratio(raw_cfg.get("mid_corridor_smooth_ratio", "0.35"), 7, 20)
	_first_pass_max_cargo_ratio = _parse_bf_safe_ratio(raw_cfg.get("first_pass_max_cargo_ratio", "0.35"), 7, 20)
	_intel_relay_enabled = bool(raw_cfg.get("intel_relay_enabled", true))
	_extra_port_stay_ticks = maxi(0, int(raw_cfg.get("extra_port_stay_ticks", 0)))
	_min_dispatch_units = maxi(0, int(raw_cfg.get("min_dispatch_units", 20)))
	_critical_staple_exempt_days = _parse_bf_safe(raw_cfg.get("critical_staple_exempt_days", "4"), 4)
	_staple_relay_hub_trigger_days = _parse_bf_safe(raw_cfg.get("staple_relay_hub_trigger_days", "10"), 10)
	_staple_relay_hub_target_days = _parse_bf_safe(raw_cfg.get("staple_relay_hub_target_days", "16"), 16)
	_staple_relay_hub_release_floor_days = _parse_bf_safe(raw_cfg.get("staple_relay_hub_release_floor_days", "5"), 5)
	_staple_relay_hub_origin_min_days = _parse_bf_safe(raw_cfg.get("staple_relay_hub_origin_min_days", "11"), 11)
	_staple_relay_hub_origin_reserve_days = _parse_bf_safe(raw_cfg.get("staple_relay_hub_origin_reserve_days", "9"), 9)
	_staple_relay_hub_release_min_gap_days = _parse_bf_safe(raw_cfg.get("staple_relay_hub_release_min_gap_days", "1"), 1)
	_commercial_emergency_stock_days = _parse_bf_safe(raw_cfg.get("commercial_emergency_stock_days", "2"), 2)
	_commercial_emergency_target_stock_days = _parse_bf_safe(raw_cfg.get("commercial_emergency_target_stock_days", "4"), 4)
	_commercial_origin_min_reserve_days = _parse_bf_safe(raw_cfg.get("commercial_origin_min_reserve_days", "12"), 12)
	_commercial_route_cooldown_ticks = maxi(0, int(raw_cfg.get("commercial_route_cooldown_ticks", 72)))

	_trader_routes = {}
	for tid_v in trader_routes:
		var pair_v: Variant = trader_routes[tid_v]
		if pair_v is Array and (pair_v as Array).size() == 2:
			_trader_routes[String(tid_v)] = [String((pair_v as Array)[0]), String((pair_v as Array)[1])]
	_trader_display_names = trader_display_names.duplicate()


static func _parse_str_list(v: Variant, fallback: Array[String], strip_forbidden: bool) -> Array[String]:
	var out: Array[String] = []
	if v is Array:
		for g_v in (v as Array):
			var gs: String = String(g_v)
			if not gs.is_empty():
				if strip_forbidden and FORBIDDEN_GOODS.has(gs):
					continue
				out.append(gs)
	if out.is_empty():
		out = fallback.duplicate()
	return out


static func _parse_bf_safe(v: Variant, fallback_int: int) -> Array:
	return _parse_bf_safe_ratio(v, fallback_int, 1)


static func _parse_bf_safe_ratio(v: Variant, fallback_num: int, fallback_den: int) -> Array:
	if v is Array and (v as Array).size() == 2:
		return v as Array
	if typeof(v) == TYPE_INT:
		return BigFrac.from_int(int(v))
	if typeof(v) == TYPE_STRING:
		var r: Dictionary = WorldDataLoader.parse_exact_fraction(String(v), "official_staple")
		if bool(r.get("ok", false)):
			return r["value"] as Array
	return BigFrac.make_ints(fallback_num, fallback_den)


static func _ceil_bf_to_int(val: Array) -> int:
	if BigFrac.sign_of(val) <= 0:
		return 0
	var fl: int = BigFrac.floor_int(val)
	if BigFrac.cmp(val, BigFrac.from_int(fl)) > 0:
		return fl + 1
	return fl


func enabled() -> bool:
	return _enabled


func extra_port_stay_ticks() -> int:
	return _extra_port_stay_ticks


func official_trader_ids() -> Array[String]:
	var out: Array[String] = []
	for k in _trader_routes:
		out.append(String(k))
	out.sort()
	return out


func display_name_of(trader_id: String) -> String:
	return String(_trader_display_names.get(trader_id, trader_id))


func route_ports_of(trader_id: String) -> Array:
	return _trader_routes.get(trader_id, []) as Array


func handles_trader_id(trader_id: String) -> bool:
	return _enabled and _trader_routes.has(trader_id)


func handles_fleet(fleet: Fleet.FleetInstance) -> bool:
	if fleet == null or fleet.owner_account_ref.size() < 2:
		return false
	if String(fleet.owner_account_ref[0]) != Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]:
		return false
	return handles_trader_id(String(fleet.owner_account_ref[1]))


func total_units_moved(qty_scale: int = 1000) -> Array:
	return BigFrac.make_ints(total_units_moved_raw, maxi(1, qty_scale))


func to_save_dict() -> Dictionary:
	return {
		"next_action_tick": _next_action_tick.duplicate(),
		"idle_pending_return": _idle_pending_return.duplicate(),
		"commercial_cooldown_until": _commercial_cooldown_until.duplicate(),
		"total_trips": total_trips,
		"total_units_moved_raw": total_units_moved_raw,
		"emergency_trips": emergency_trips,
		"emergency_units_moved_raw": emergency_units_moved_raw,
	}


func restore_save_dict(d: Dictionary) -> void:
	_next_action_tick.clear()
	var nt_v: Variant = d.get("next_action_tick", {})
	if nt_v is Dictionary:
		for k in (nt_v as Dictionary):
			_next_action_tick[String(k)] = int((nt_v as Dictionary)[k])
	_idle_pending_return.clear()
	var ipr_v: Variant = d.get("idle_pending_return", {})
	if ipr_v is Dictionary:
		for k2 in (ipr_v as Dictionary):
			_idle_pending_return[String(k2)] = bool((ipr_v as Dictionary)[k2])
	_commercial_cooldown_until.clear()
	var ccu_v: Variant = d.get("commercial_cooldown_until", {})
	if ccu_v is Dictionary:
		for k3 in (ccu_v as Dictionary):
			_commercial_cooldown_until[String(k3)] = int((ccu_v as Dictionary)[k3])
	total_trips = int(d.get("total_trips", 0))
	total_units_moved_raw = int(d.get("total_units_moved_raw", 0))
	emergency_trips = int(d.get("emergency_trips", 0))
	emergency_units_moved_raw = int(d.get("emergency_units_moved_raw", 0))


static func _rate_bf(rate_dict: Dictionary, good_id: String) -> Array:
	if not rate_dict.has(good_id):
		return BigFrac.zero()
	var v: Variant = rate_dict[good_id]
	if v is PackedInt64Array and (v as PackedInt64Array).size() == 2:
		return BigFrac.make_ints(int(v[0]), int(v[1]))
	if v is Array and (v as Array).size() == 2:
		return v as Array
	return BigFrac.zero()


func _stock_bundle(world: Variant, port_id: String, good_id: String, qty_scale: int) -> Array:
	var city = world.get_city(port_id)
	if city == null:
		return [BigFrac.from_int(INFINITE_STOCK_DAYS), 0, BigFrac.zero(), BigFrac.zero()]
	var q_raw: int = int(city.city_warehouse().quantity_of(good_id))
	var mkt = city.market()
	var ref_bf: Array = _rate_bf(mkt.pricing_reference_rate, good_id)
	var real_cons_bf: Array = _rate_bf(mkt.daily_consumption, good_id)
	if BigFrac.sign_of(ref_bf) <= 0:
		return [BigFrac.from_int(INFINITE_STOCK_DAYS), q_raw, BigFrac.zero(), real_cons_bf]
	var q_bf: Array = BigFrac.make_ints(q_raw, qty_scale)
	return [BigFrac.div(q_bf, ref_bf), q_raw, ref_bf, real_cons_bf]


func _one_way_voyage_days(world: Variant, fleet: Fleet.FleetInstance, origin_id: String, dest_id: String) -> Array:
	var cfg: Dictionary = world.config()
	var sc = world.sea_chart()
	if sc == null:
		return BigFrac.one()
	var rt: Dictionary = sc.shortest_route(origin_id, dest_id)
	if not bool(rt.get("ok", false)):
		return BigFrac.one()
	var route_d: Dictionary = rt.get("route", {}) as Dictionary
	var total_dist: PackedInt64Array = route_d.get("total", IntFrac.zero()) as PackedInt64Array
	var hull_cfg: Variant = null
	var hm = world.hull_repair_manager()
	if hm != null:
		hull_cfg = hm.config
	var spd: PackedInt64Array = fleet.effective_speed_cells_per_tick(hull_cfg)
	if spd.size() < 2 or int(spd[0]) <= 0:
		spd = fleet.speed_cells_per_tick
	var vt_r: Dictionary = SeaChart.compute_voyage_ticks(total_dist, spd, int(cfg["min_voyage_ticks"]))
	if not bool(vt_r.get("ok", false)):
		return BigFrac.one()
	var ticks: int = int(vt_r.get("value", 24))
	return BigFrac.make_ints(ticks, maxi(1, int(cfg["ticks_per_day"])))


func _max_affordable_units(mkt: Variant, good_id: String, max_units: int, cash_raw: int, qty_scale: int, counterparty: Array) -> int:
	if max_units <= 0 or cash_raw <= 0:
		return 0
	var lo: int = 0
	var hi: int = max_units
	var best: int = 0
	while lo <= hi:
		var mid: int = int((lo + hi) / 2)
		if mid <= 0:
			lo = mid + 1
			continue
		var q: Dictionary = mkt.quote_buy(good_id, mid * qty_scale, counterparty)
		if q.is_empty():
			hi = mid - 1
			continue
		var cost_raw: int = -int(q.get("net_cash_delta_raw", 0))
		if cost_raw <= cash_raw:
			best = mid
			lo = mid + 1
		else:
			hi = mid - 1
	return best


func _check_margin(cost_raw: int, rev_raw: int, margin_mode: int) -> bool:
	if cost_raw <= 0:
		return false
	if margin_mode == MARGIN_EXEMPT:
		return true
	if margin_mode == MARGIN_LOW_ABSORB:
		return BigInt.cmp(
			BigInt.mul_i64(rev_raw, BPS_DENOM),
			BigInt.mul_i64(cost_raw, _low_relief_max_loss_ratio_bps)
		) >= 0
	if margin_mode == MARGIN_GLUT_ABSORB:
		return BigInt.cmp(
			BigInt.mul_i64(rev_raw, BPS_DENOM),
			BigInt.mul_i64(cost_raw, _glut_max_loss_ratio_bps)
		) >= 0
	if rev_raw <= cost_raw:
		return false
	var min_bps: int = maxi(0, _min_margin_ratio_bps)
	return BigInt.cmp(
		BigInt.mul_i64(rev_raw - cost_raw, BPS_DENOM),
		BigInt.mul_i64(cost_raw, min_bps)
	) >= 0


func _quote_round_trip(orig_mkt: Variant, dest_mkt: Variant, good_id: String, units: int, qty_scale: int, counterparty: Array) -> Array:
	if units <= 0:
		return []
	var q_buy: Dictionary = orig_mkt.quote_buy(good_id, units * qty_scale, counterparty)
	var q_sell: Dictionary = dest_mkt.quote_sell(good_id, units * qty_scale, counterparty)
	if q_buy.is_empty() or q_sell.is_empty():
		return []
	var cost_raw: int = -int(q_buy.get("net_cash_delta_raw", 0))
	var rev_raw: int = int(q_sell.get("net_cash_delta_raw", 0))
	return [cost_raw, rev_raw]


func _sell_all_at_port(world: Variant, fleet: Fleet.FleetInstance) -> void:
	var audit_on: bool = (
		world != null
		and world.has_method("is_audit_capture_enabled")
		and bool(world.is_audit_capture_enabled())
		and world.has_method("set_audit_trade_context")
		and world.has_method("clear_audit_trade_context")
	)
	var gids: Array = Array(fleet.cargo_hold.list_goods())
	gids.sort()
	for gid_v in gids:
		var gid: String = String(gid_v)
		var q_raw: int = int(fleet.cargo_hold.quantity_of(gid))
		if q_raw <= 0:
			continue
		if audit_on:
			world.set_audit_trade_context({
				"fleet_id": fleet.fleet_id,
				"is_liner": false,
				"intel_source": "live",
				"intel_age_days": 0,
			})
		world.sell_fleet_cargo_at_port(fleet.fleet_id, gid, q_raw, null)
		if audit_on:
			world.clear_audit_trade_context()


func _relay_pair_intel(world: Variant, current_port_id: String, other_port_id: String) -> void:
	if not _intel_relay_enabled or current_port_id == other_port_id:
		return
	var broker: Variant = world.intel_sync_hook()
	if broker == null or not (broker is Object):
		return
	var broker_obj: Object = broker as Object
	var pl_v: Variant = broker_obj.get("_port_ledgers")
	if not (pl_v is Dictionary):
		return
	var port_ledgers: Dictionary = pl_v as Dictionary
	if not port_ledgers.has(other_port_id):
		return
	var other_ledger: Dictionary = port_ledgers[other_port_id] as Dictionary
	if not other_ledger.has(other_port_id):
		return
	var other_snap: Variant = other_ledger[other_port_id]
	if other_snap == null or int((other_snap as Object).get("observed_tick")) <= 0:
		return
	var other_tick: int = int((other_snap as Object).get("observed_tick"))
	if not port_ledgers.has(current_port_id):
		port_ledgers[current_port_id] = {}
	var cur_ledger: Dictionary = port_ledgers[current_port_id] as Dictionary
	var existing: Variant = cur_ledger.get(other_port_id, null)
	if existing == null or other_tick > int((existing as Object).get("observed_tick")):
		cur_ledger[other_port_id] = other_snap
		if broker_obj.has_method("_prune_chalkboard_on_snapshot"):
			broker_obj.call("_prune_chalkboard_on_snapshot", current_port_id, other_port_id, other_tick)


func _plan_loads(world: Variant, origin_id: String, dest_id: String, fleet: Fleet.FleetInstance, tick_idx: int = 0) -> Dictionary:
	var orig_city = world.get_city(origin_id)
	var dest_city = world.get_city(dest_id)
	if orig_city == null or dest_city == null:
		return {"picks": [], "is_emergency": false, "tier1_commercial_goods": {}}
	var cfg: Dictionary = world.config()
	var qty_scale: int = int(cfg["qty_scale"])
	var money_scale: int = int(cfg["money_scale"])
	var led: Ledger = world.ledger()
	var acct_idx: int = led.find_account(Ledger.AccountType.TRADER, String(fleet.owner_account_ref[1]))
	if acct_idx < 0:
		return {"picks": [], "is_emergency": false}
	var cash_raw: int = led.balance_of(acct_idx)
	var min_safe_cash_raw: int = Pricing.big_frac_to_money_raw(
		_min_safe_cash, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES
	)
	var glut_loss_cash_raw: int = Pricing.big_frac_to_money_raw(
		_glut_loss_absorption_cash, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES
	)
	if cash_raw <= min_safe_cash_raw:
		return {"picks": [], "is_emergency": false, "tier1_commercial_goods": {}}

	var per_good_spaces: Dictionary = cfg["per_good_cargo_spaces"]
	var def_space: Variant = cfg["default_good_cargo_space"]
	var free_space_bf: Array = fleet.remaining_cargo_space_big(per_good_spaces, def_space)
	if BigFrac.sign_of(free_space_bf) <= 0:
		return {"picks": [], "is_emergency": false, "tier1_commercial_goods": {}}

	var orig_mkt = orig_city.market()
	var dest_mkt = dest_city.market()
	var orig_tracked: PackedStringArray = orig_city.tracked_goods()
	var dest_tracked: PackedStringArray = dest_city.tracked_goods()
	var acct_ref: Array = fleet.owner_account_ref
	var orig_is_hub: bool = _staple_relay_hub_ports.has(origin_id)
	var dest_is_hub: bool = _staple_relay_hub_ports.has(dest_id)
	var cd_key: String = "%s|%s" % [String(fleet.owner_account_ref[1]), dest_id]
	var commercial_on_cooldown: bool = tick_idx > 0 and tick_idx < int(_commercial_cooldown_until.get(cd_key, 0))
	var gap_tiebreak_bf: Array = BigFrac.from_int(GAP_TIEBREAK_DIVISOR)

	var seen: Dictionary = {}
	var candidates: Array = []

	for gid in _allowed_goods:
		if seen.has(gid) or FORBIDDEN_GOODS.has(gid):
			continue
		seen[gid] = true
		if not orig_tracked.has(gid) or not dest_tracked.has(gid):
			continue

		var is_staple_relay: bool = _staple_relay_goods.has(gid)

		var od: Array = _stock_bundle(world, origin_id, gid, qty_scale)
		var orig_days_bf: Array = od[0]
		var orig_qty_raw: int = int(od[1])
		var orig_ref_bf: Array = od[2]
		var dd: Array = _stock_bundle(world, dest_id, gid, qty_scale)
		var dest_days_bf: Array = dd[0]
		var dest_qty_raw: int = int(dd[1])
		var dest_ref_bf: Array = dd[2]
		var dest_real_cons_bf: Array = dd[3]

		if BigFrac.sign_of(orig_ref_bf) <= 0 or BigFrac.sign_of(dest_ref_bf) <= 0:
			continue

		var orig_qty_bf: Array = BigFrac.make_ints(orig_qty_raw, qty_scale)
		var dest_qty_bf: Array = BigFrac.make_ints(dest_qty_raw, qty_scale)
		var gap_days_bf: Array = BigFrac.sub(orig_days_bf, dest_days_bf)

		var priority_tier: int = -1
		var urgency_bf: Array = BigFrac.zero()
		var needed_units: int = 0
		var avail_units: int = 0
		var margin_mode: int = MARGIN_POSITIVE
		var is_emergency: bool = false
		var is_critical_staple: bool = false

		if is_staple_relay:
			# 條件 1（米鹽）：極限斷貨救急（目的港有實耗且庫存 < emergency_stock_days）
			if BigFrac.sign_of(dest_real_cons_bf) > 0 and BigFrac.cmp(dest_days_bf, _emergency_stock_days) < 0:
				if dest_is_hub and BigFrac.cmp(orig_days_bf, _staple_relay_hub_origin_min_days) > 0:
					needed_units = _ceil_bf_to_int(BigFrac.sub(BigFrac.mul(dest_ref_bf, _staple_relay_hub_target_days), dest_qty_bf))
					avail_units = BigFrac.floor_int(BigFrac.sub(orig_qty_bf, BigFrac.mul(orig_ref_bf, _staple_relay_hub_origin_reserve_days)))
					if needed_units > 0 and avail_units > 0:
						priority_tier = 0
						margin_mode = MARGIN_EXEMPT
						is_emergency = true
						is_critical_staple = BigFrac.cmp(dest_days_bf, _critical_staple_exempt_days) < 0
						urgency_bf = BigFrac.add(
							BigFrac.sub(_emergency_stock_days, dest_days_bf),
							BigFrac.div(gap_days_bf, gap_tiebreak_bf)
						)
				elif orig_is_hub and BigFrac.cmp(orig_days_bf, _staple_relay_hub_release_floor_days) > 0 and BigFrac.cmp(orig_days_bf, BigFrac.add(dest_days_bf, _staple_relay_hub_release_min_gap_days)) > 0:
					needed_units = _ceil_bf_to_int(BigFrac.sub(BigFrac.mul(dest_real_cons_bf, _emergency_target_stock_days), dest_qty_bf))
					avail_units = BigFrac.floor_int(BigFrac.sub(orig_qty_bf, BigFrac.mul(orig_ref_bf, _staple_relay_hub_release_floor_days)))
					if needed_units > 0 and avail_units > 0:
						priority_tier = 0
						margin_mode = MARGIN_EXEMPT
						is_emergency = true
						is_critical_staple = BigFrac.cmp(dest_days_bf, _critical_staple_exempt_days) < 0
						urgency_bf = BigFrac.add(
							BigFrac.sub(_emergency_stock_days, dest_days_bf),
							BigFrac.div(gap_days_bf, gap_tiebreak_bf)
						)
				elif BigFrac.cmp(orig_days_bf, BigFrac.max_val(_origin_min_reserve_days, BigFrac.add(dest_days_bf, _low_relief_origin_gap_days))) > 0:
					needed_units = _ceil_bf_to_int(BigFrac.sub(BigFrac.mul(dest_real_cons_bf, _emergency_target_stock_days), dest_qty_bf))
					avail_units = BigFrac.floor_int(BigFrac.sub(orig_qty_bf, BigFrac.mul(orig_ref_bf, _origin_min_reserve_days)))
					if needed_units > 0 and avail_units > 0:
						priority_tier = 0
						margin_mode = MARGIN_EXEMPT if _emergency_goods.has(gid) else MARGIN_POSITIVE
						is_emergency = true
						is_critical_staple = BigFrac.cmp(dest_days_bf, _critical_staple_exempt_days) < 0
						urgency_bf = BigFrac.add(
							BigFrac.sub(_emergency_stock_days, dest_days_bf),
							BigFrac.div(gap_days_bf, gap_tiebreak_bf)
						)
		else:
			# 條件 1（商業/工程非民生品）：收斂至 <2 天急救、補至 4 天、起運保留 12 天且嚴格正毛利（僅此項受商業冷卻約束）
			if (not commercial_on_cooldown) and BigFrac.sign_of(dest_real_cons_bf) > 0 and BigFrac.cmp(dest_days_bf, _commercial_emergency_stock_days) < 0 and BigFrac.cmp(orig_days_bf, BigFrac.max_val(_commercial_origin_min_reserve_days, BigFrac.add(dest_days_bf, _low_relief_origin_gap_days))) > 0:
				needed_units = _ceil_bf_to_int(BigFrac.sub(BigFrac.mul(dest_real_cons_bf, _commercial_emergency_target_stock_days), dest_qty_bf))
				avail_units = BigFrac.floor_int(BigFrac.sub(orig_qty_bf, BigFrac.mul(orig_ref_bf, _commercial_origin_min_reserve_days)))
				if needed_units > 0 and avail_units > 0:
					priority_tier = 1
					margin_mode = MARGIN_POSITIVE
					is_emergency = true
					is_critical_staple = false
					urgency_bf = BigFrac.add(
						BigFrac.sub(_commercial_emergency_stock_days, dest_days_bf),
						BigFrac.div(gap_days_bf, gap_tiebreak_bf)
					)

		# 條件 2：米鹽雙品樞紐備糧（僅限 rice/salt，dest 為樞紐且 < 10 天，出發港 > 11 天）
		if priority_tier < 0 and is_staple_relay and dest_is_hub and BigFrac.cmp(dest_days_bf, _staple_relay_hub_trigger_days) < 0 and BigFrac.cmp(orig_days_bf, _staple_relay_hub_origin_min_days) > 0:
			needed_units = _ceil_bf_to_int(BigFrac.sub(BigFrac.mul(dest_ref_bf, _staple_relay_hub_target_days), dest_qty_bf))
			avail_units = BigFrac.floor_int(BigFrac.sub(orig_qty_bf, BigFrac.mul(orig_ref_bf, _staple_relay_hub_origin_reserve_days)))
			if needed_units > 0 and avail_units > 0:
				priority_tier = 2
				margin_mode = MARGIN_EXEMPT
				is_emergency = false
				is_critical_staple = false
				urgency_bf = BigFrac.add(
					BigFrac.sub(_staple_relay_hub_trigger_days, dest_days_bf),
					BigFrac.div(gap_days_bf, gap_tiebreak_bf)
				)

		# 條件 3（G43-P8 回程消庫存洩洪）：一般貨 > 25 天／特產 > 24 天且兩港庫存天數差 >= 8 天，不受商業冷卻阻擋
		if priority_tier < 0:
			var is_pure_ind: bool = _pure_industrial_goods.has(gid)
			var dest_is_general_hub: bool = _hub_relay_ports.has(dest_id)
			var ind_blocked: bool = is_pure_ind and BigFrac.sign_of(dest_real_cons_bf) <= 0 and (
				(not dest_is_general_hub) or BigFrac.cmp(dest_days_bf, _hub_industrial_relay_cap_days) >= 0
			)
			if not ind_blocked:
				var is_orig_spec: bool = orig_mkt.is_specialty(gid)
				var glut_trigger_bf: Array = _high_glut_specialty_trigger_days if is_orig_spec else _high_glut_trigger_days
				if BigFrac.cmp(orig_days_bf, glut_trigger_bf) > 0 and BigFrac.cmp(gap_days_bf, _min_relay_gap_days) >= 0:
					var harm_ref_bf: Array = BigFrac.div(
						BigFrac.mul(orig_ref_bf, dest_ref_bf),
						BigFrac.add(orig_ref_bf, dest_ref_bf)
					)
					var transfer_bf: Array = BigFrac.mul(BigFrac.mul(harm_ref_bf, gap_days_bf), _glut_relay_gap_ratio)
					needed_units = _ceil_bf_to_int(transfer_bf)
					if is_pure_ind and BigFrac.sign_of(dest_real_cons_bf) <= 0 and dest_is_general_hub:
						var cap_ind_u: int = _ceil_bf_to_int(BigFrac.sub(BigFrac.mul(dest_ref_bf, _hub_industrial_relay_cap_days), dest_qty_bf))
						needed_units = mini(needed_units, maxi(0, cap_ind_u))
					avail_units = BigFrac.floor_int(BigFrac.sub(orig_qty_bf, BigFrac.mul(orig_ref_bf, _origin_min_reserve_days)))
					if needed_units > 0 and avail_units > 0:
						priority_tier = 3
						margin_mode = MARGIN_GLUT_ABSORB if cash_raw > glut_loss_cash_raw else MARGIN_POSITIVE
						is_emergency = false
						is_critical_staple = false
						urgency_bf = gap_days_bf

		if priority_tier < 0 or needed_units <= 0 or avail_units <= 0:
			continue

		var max_units: int = mini(needed_units, avail_units)
		if max_units <= 0:
			continue

		var unit_sp: Array = BigFrac.from_variant(per_good_spaces.get(gid, def_space))
		if unit_sp.is_empty() or BigFrac.sign_of(unit_sp) <= 0:
			unit_sp = BigFrac.one()
		var cap_u: int = BigFrac.floor_int(BigFrac.div(free_space_bf, unit_sp))
		if cap_u <= 0:
			continue

		var probe_u: int = _max_affordable_units(orig_mkt, gid, mini(max_units, cap_u), cash_raw, qty_scale, acct_ref)
		if probe_u <= 0:
			continue

		if margin_mode != MARGIN_EXEMPT:
			var rt: Array = _quote_round_trip(orig_mkt, dest_mkt, gid, probe_u, qty_scale, acct_ref)
			if rt.is_empty() or not _check_margin(int(rt[0]), int(rt[1]), margin_mode):
				var pass1_cap_u: int = maxi(1, BigFrac.floor_int(BigFrac.div(BigFrac.mul(free_space_bf, _first_pass_max_cargo_ratio), unit_sp)))
				var small_u: int = mini(probe_u, pass1_cap_u)
				if small_u >= probe_u:
					continue
				var rt_s: Array = _quote_round_trip(orig_mkt, dest_mkt, gid, small_u, qty_scale, acct_ref)
				if rt_s.is_empty() or not _check_margin(int(rt_s[0]), int(rt_s[1]), margin_mode):
					continue

		candidates.append({
			"priority_tier": priority_tier,
			"urgency": urgency_bf,
			"good_id": gid,
			"max_units": max_units,
			"unit_space": unit_sp,
			"margin_mode": margin_mode,
			"is_emergency": is_emergency,
			"is_critical_staple": is_critical_staple,
		})

	if candidates.is_empty():
		return {"picks": [], "is_emergency": false}

	candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var pa: int = int(a["priority_tier"])
		var pb: int = int(b["priority_tier"])
		if pa != pb:
			return pa < pb
		var ga: String = String(a["good_id"])
		var gb: String = String(b["good_id"])
		var sa: int = 0 if (ga == "rice" or ga == "salt") else 1
		var sb: int = 0 if (gb == "rice" or gb == "salt") else 1
		if sa != sb:
			return sa < sb
		var uc: int = BigFrac.cmp(a["urgency"] as Array, b["urgency"] as Array)
		if uc != 0:
			return uc > 0
		return ga < gb
	)

	var rem_space_bf: Array = free_space_bf
	var rem_cash_raw: int = cash_raw
	var planned: Dictionary = {} # good_id -> [units, cost_raw]

	# 第一輪：候選 >= 2 項時單品上限 35% 艙容（Tier 0 米鹽救急豁免）
	if candidates.size() >= 2:
		var pass1_space_cap_bf: Array = BigFrac.mul(free_space_bf, _first_pass_max_cargo_ratio)
		for cand_v in candidates:
			if BigFrac.sign_of(rem_space_bf) <= 0 or rem_cash_raw <= 0:
				break
			var cand: Dictionary = cand_v
			var c_gid: String = String(cand["good_id"])
			var c_sp: Array = cand["unit_space"] as Array
			var eff_sp_bf: Array = rem_space_bf if (int(cand["priority_tier"]) == 0 and (c_gid == "rice" or c_gid == "salt")) else BigFrac.min_val(rem_space_bf, pass1_space_cap_bf)
			var cap_p1: int = mini(int(cand["max_units"]), BigFrac.floor_int(BigFrac.div(eff_sp_bf, c_sp)))
			var buy_p1: int = _max_affordable_units(orig_mkt, c_gid, cap_p1, rem_cash_raw, qty_scale, acct_ref)
			if buy_p1 <= 0:
				continue
			var rt1: Array = _quote_round_trip(orig_mkt, dest_mkt, c_gid, buy_p1, qty_scale, acct_ref)
			if rt1.is_empty() or not _check_margin(int(rt1[0]), int(rt1[1]), int(cand["margin_mode"])):
				continue
			var cost1_raw: int = int(rt1[0])
			if cost1_raw > rem_cash_raw:
				continue
			planned[c_gid] = [buy_p1, cost1_raw]
			rem_cash_raw -= cost1_raw
			rem_space_bf = BigFrac.sub(rem_space_bf, BigFrac.mul(BigFrac.from_int(buy_p1), c_sp))

	# 第二輪：依相同優先序補滿剩餘艙容與需求上限
	for cand_v2 in candidates:
		if BigFrac.sign_of(rem_space_bf) <= 0 or rem_cash_raw <= 0:
			break
		var cand2: Dictionary = cand_v2
		var c_gid2: String = String(cand2["good_id"])
		var prev_pair: Array = planned.get(c_gid2, [0, 0]) as Array
		var already_u: int = int(prev_pair[0])
		var already_cost_raw: int = int(prev_pair[1])
		var extra_need: int = int(cand2["max_units"]) - already_u
		if extra_need <= 0:
			continue
		var c_sp2: Array = cand2["unit_space"] as Array
		var extra_cap: int = BigFrac.floor_int(BigFrac.div(rem_space_bf, c_sp2))
		var target_total: int = already_u + mini(extra_need, extra_cap)
		if target_total <= already_u:
			continue
		var budget_raw: int = rem_cash_raw + already_cost_raw
		var new_total: int = _max_affordable_units(orig_mkt, c_gid2, target_total, budget_raw, qty_scale, acct_ref)
		if new_total <= already_u:
			continue
		var rt2: Array = _quote_round_trip(orig_mkt, dest_mkt, c_gid2, new_total, qty_scale, acct_ref)
		if rt2.is_empty() or not _check_margin(int(rt2[0]), int(rt2[1]), int(cand2["margin_mode"])):
			continue
		var new_cost_raw: int = int(rt2[0])
		if new_cost_raw > budget_raw:
			continue
		planned[c_gid2] = [new_total, new_cost_raw]
		rem_cash_raw = budget_raw - new_cost_raw
		rem_space_bf = BigFrac.sub(rem_space_bf, BigFrac.mul(BigFrac.from_int(new_total - already_u), c_sp2))

	var picks: Array = []
	var tier1_commercial_goods: Dictionary = {}
	var total_units: int = 0
	var is_emergency_trip: bool = false
	var has_critical_staple: bool = false
	for cand_v3 in candidates:
		var cand3: Dictionary = cand_v3
		var gid3: String = String(cand3["good_id"])
		if not planned.has(gid3):
			continue
		var u3: int = int((planned[gid3] as Array)[0])
		if u3 <= 0:
			continue
		picks.append({"good_id": gid3, "units": u3})
		if int(cand3["priority_tier"]) == 1:
			tier1_commercial_goods[gid3] = true
		total_units += u3
		if bool(cand3["is_emergency"]):
			is_emergency_trip = true
		if bool(cand3["is_critical_staple"]):
			has_critical_staple = true

	if picks.is_empty():
		return {"picks": [], "is_emergency": false, "tier1_commercial_goods": {}}

	# 防蚊子船門檻：總件數 < min_dispatch_units（20）且不含 < 4 天米鹽危急斷糧時留港待命
	if total_units < _min_dispatch_units and not has_critical_staple:
		return {"picks": [], "is_emergency": false, "tier1_commercial_goods": {}}

	return {"picks": picks, "is_emergency": is_emergency_trip, "tier1_commercial_goods": tier1_commercial_goods}


func _dest_has_urgent_dispatch(world: Variant, dest_id: String, qty_scale: int) -> bool:
	var dest_city = world.get_city(dest_id)
	if dest_city == null:
		return false
	var dest_tracked: PackedStringArray = dest_city.tracked_goods()
	var dest_is_hub: bool = _staple_relay_hub_ports.has(dest_id)
	var seen: Dictionary = {}
	for gid in _allowed_goods:
		if seen.has(gid) or FORBIDDEN_GOODS.has(gid) or not dest_tracked.has(gid):
			continue
		seen[gid] = true
		var dd: Array = _stock_bundle(world, dest_id, gid, qty_scale)
		var d_days_bf: Array = dd[0]
		var d_ref_bf: Array = dd[2]
		var d_real_cons_bf: Array = dd[3]
		if BigFrac.sign_of(d_ref_bf) <= 0:
			continue
		if _staple_relay_goods.has(gid):
			if BigFrac.sign_of(d_real_cons_bf) > 0 and BigFrac.cmp(d_days_bf, _emergency_stock_days) < 0:
				return true
			if dest_is_hub and BigFrac.cmp(d_days_bf, _staple_relay_hub_trigger_days) < 0:
				return true
		elif BigFrac.sign_of(d_real_cons_bf) > 0 and BigFrac.cmp(d_days_bf, _commercial_emergency_stock_days) < 0:
			return true
	return false


func handle_docked_fleet(world: Variant, fleet: Fleet.FleetInstance, port_id: String, tick_idx: int) -> Dictionary:
	if not handles_fleet(fleet):
		return {"ok": true, "handled": false}
	var tid: String = String(fleet.owner_account_ref[1])
	var pair: Array = _trader_routes[tid]
	var dest_id: String = String(pair[1]) if port_id == String(pair[0]) else String(pair[0])

	# O(1) 駐站情報接力（僅轉遞對岸既有 observed_tick > 0 快照）
	_relay_pair_intel(world, port_id, dest_id)

	var cfg: Dictionary = world.config()
	if fleet.is_repairing(tick_idx):
		return {"ok": true, "handled": true}
	if tick_idx < fleet.earliest_departure_tick(int(cfg["port_min_stay_ticks"]) + _extra_port_stay_ticks):
		return {"ok": true, "handled": true}
	if tick_idx < int(_next_action_tick.get(fleet.fleet_id, 0)):
		return {"ok": true, "handled": true}

	var qty_scale: int = int(cfg["qty_scale"])
	var day_index: int = int(world.active_round_index())
	var events: Array = []

	if not fleet.cargo_hold.list_goods().is_empty():
		_sell_all_at_port(world, fleet)

	var hull_mgr = world.hull_repair_manager()
	if hull_mgr != null:
		var hm_cfg: Dictionary = hull_mgr.config
		if bool(hm_cfg.get("enabled", false)):
			var led_r: Ledger = world.ledger()
			var rep_r: Dictionary = hull_mgr.try_auto_repair_fleet(
				fleet.to_repair_dict(),
				port_id,
				led_r,
				day_index,
				tick_idx,
				int(cfg["port_min_stay_ticks"]),
				led_r.trader_allow_negative_buy,
				{"mandatory_only": false}
			)
			if bool(rep_r.get("ok", false)):
				if rep_r.get("fleet_update", null) != null:
					fleet.apply_repair_update(rep_r["fleet_update"])
				if rep_r.has("accounting_events"):
					events.append_array(rep_r["accounting_events"] as Array)
			var red_th: PackedInt64Array = hm_cfg["red_zone_mandatory_ratio"] as PackedInt64Array
			if fleet.is_repairing(tick_idx) or HullRepair.fcmp(fleet.min_hull_ratio, red_th) <= 0:
				_next_action_tick[fleet.fleet_id] = tick_idx + _idle_recheck_ticks
				return {"ok": true, "handled": true, "accounting_events": events}

	if not fleet.has_min_crew_to_depart:
		_next_action_tick[fleet.fleet_id] = tick_idx + _idle_recheck_ticks
		return {"ok": true, "handled": true, "accounting_events": events}

	var plan: Dictionary = _plan_loads(world, port_id, dest_id, fleet, tick_idx)
	var picks: Array = plan.get("picks", []) as Array
	var tier1_goods: Dictionary = plan.get("tier1_commercial_goods", {}) as Dictionary
	var is_emergency_trip: bool = bool(plan.get("is_emergency", false))
	var loaded_any: bool = false
	var dispatched_commercial: bool = false
	var orig_city = world.get_city(port_id)
	var audit_on: bool = (
		world != null
		and world.has_method("is_audit_capture_enabled")
		and bool(world.is_audit_capture_enabled())
		and world.has_method("set_audit_trade_context")
		and world.has_method("clear_audit_trade_context")
	)
	for p_v in picks:
		var pd: Dictionary = p_v
		var p_gid: String = String(pd["good_id"])
		var units: int = int(pd.get("units", 0))
		if units <= 0:
			continue
		if audit_on:
			var os_ctx: Dictionary = {
				"fleet_id": fleet.fleet_id,
				"is_liner": false,
				"intel_source": "live",
				"intel_age_days": 0,
			}
			world.set_audit_trade_context(os_ctx)
		var rcpt: Dictionary = Fleet.fleet_buy_from_market(
			fleet,
			orig_city.market(),
			day_index,
			tick_idx,
			p_gid,
			units * qty_scale,
			cfg["per_good_cargo_spaces"],
			cfg["default_good_cargo_space"]
		)
		if audit_on:
			if not rcpt.is_empty() and rcpt.has("accounting_events") and world.has_method("record_audit_accounting_events"):
				world.record_audit_accounting_events(rcpt["accounting_events"] as Array, {
					"fleet_id": fleet.fleet_id,
					"is_liner": false,
					"intel_source": "live",
					"intel_age_days": 0,
				})
			world.clear_audit_trade_context()
		if not rcpt.is_empty():
			if rcpt.has("accounting_events"):
				events.append_array(rcpt["accounting_events"] as Array)
			var q_d: Dictionary = rcpt.get("quote", {}) as Dictionary
			var bought_raw: int = int(q_d.get("qty_raw", q_d.get("quantity_raw", rcpt.get("qty_raw", rcpt.get("quantity_raw", 0)))))
			if bought_raw > 0:
				loaded_any = true
				if tier1_goods.has(p_gid):
					dispatched_commercial = true
				total_units_moved_raw += bought_raw
				if is_emergency_trip:
					emergency_units_moved_raw += bought_raw

	if loaded_any:
		_idle_pending_return.erase(fleet.fleet_id)
	else:
		var rev_plan: Dictionary = _plan_loads(world, dest_id, port_id, fleet, tick_idx)
		var rev_picks: Array = rev_plan.get("picks", []) as Array
		if rev_picks.is_empty():
			_idle_pending_return.erase(fleet.fleet_id)
			_next_action_tick[fleet.fleet_id] = tick_idx + _idle_recheck_ticks
			return {"ok": true, "handled": true, "accounting_events": events}
		_idle_pending_return.erase(fleet.fleet_id)

	if not fleet.has_min_crew_to_depart:
		_next_action_tick[fleet.fleet_id] = tick_idx + _idle_recheck_ticks
		return {"ok": true, "handled": true, "accounting_events": events}

	var dep_r: Dictionary = world.depart_fleet_with_hooks(fleet.fleet_id, dest_id, tick_idx)
	if bool(dep_r.get("ok", false)):
		total_trips += 1
		if is_emergency_trip and loaded_any:
			emergency_trips += 1
		if dispatched_commercial and _commercial_route_cooldown_ticks > 0:
			var cd_key: String = "%s|%s" % [tid, dest_id]
			_commercial_cooldown_until[cd_key] = tick_idx + _commercial_route_cooldown_ticks
		_next_action_tick[fleet.fleet_id] = tick_idx + 1
	else:
		_next_action_tick[fleet.fleet_id] = tick_idx + _idle_recheck_ticks
	return {"ok": true, "handled": true, "accounting_events": events}
