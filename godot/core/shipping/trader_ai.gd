extends RefCounted
## M4B 跨城散商 AI 主決策模組（Layer 5b，100% 零 float、純 int64 + BigInt/BigFrac）。
## 對應 src/silver_sim/trader_ai.py L3586–L8416（完整 TrampTraderAI）：
##   - L2 商會戰略顧問交錯週檢與不全知情報邊界（Zero-Leakage）
##   - 14 天自家踩坑私帳記憶（71 位元 BigFrac 實績防溢位）
##   - L1 班輪 O(1) 執行器、合法空跑補貨、3 港跳站與連虧熔斷緊急重簽
##   - 帳本游標 O(1) 增量掃描、4 道動態擴編護欄、L4C 造船尋港／領船與舊制買船
##   - 穩糧三工具（情報新鮮度折減、Top-K BigFrac 分流抽籤、母港必需品預防補貨）
##   - 機動船兩段純 int64 漏斗、高齡剩貨 ETA 守門、母港雙程／強制兩跳返家、7A 斬倉（含紅線就地清倉）、7B 兩段空船調度
##   - 港口統銷卸貨（急單優先＋普通市場）、L4B 停塢維修整合與完整停港總入口 handle_docked_trader_fleet
##
## 依賴方向（嚴格 DAG，無循環 preload）：
##   trader_ai.gd -> num/*, economy/*, world/sea_chart.gd, shipping/{cargo_hold, fleet,
##                   harbor_lighterage, hull_repair_manager, shipbuilding, auto_route,
##                   trader_advisor, trader_intel, trader_route_planner}

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Market = preload("res://core/economy/market.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const CargoHold = preload("res://core/shipping/cargo_hold.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")
const HullRepairManager = preload("res://core/shipping/hull_repair_manager.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const TraderAdvisor = preload("res://core/shipping/trader_advisor.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const TraderRoutePlanner = preload("res://core/shipping/trader_route_planner.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"
const ERR_OWNERSHIP: String = "FleetOwnershipError"
const ERR_INSUFFICIENT_FUNDS: String = "InsufficientFundsError"

## 群聚擁塞門檻與防呆常數（用途：遙測計數與班輪最小停站數；來源：trader_ai.py L71, L4148 規格已定）。
const HERD_CONGESTION_FLEET_THRESHOLD: int = 3
const MIN_LINER_LOOP_PORTS: int = 2
const MIN_SKIP_STOP_LOOP_PORTS: int = 3
const DEFAULT_TICKS_PER_DAY: int = 24
const NO_TICK: int = -1
const ZERO_SEQ: int = 0

## 造船尋港等待母港之半程比例分母（用途：wait_days < max(1, order_seek_redirect_days / 2)；來源：trader_ai.py L4947 規格已定）。
const SEEK_HOME_WAIT_DIVISOR: int = 2
const MIN_SEEK_WAIT_DAYS: int = 1
const FIRST_DAY_INDEX: int = 1
const MIN_TRIP_COST_THRESHOLD: int = 1

## 舊制買船流水號格式化與會計事件名稱（來源：trader_ai.py L5182, L5202 與 accounting.py L1037 規格已定）。
const DYN_SHIP_ID_PAD: int = 3
const MEMO_SHIP_PURCHASE_PREFIX: String = "ship_purchase:"
const EVENT_RECORD_SHIP_PURCHASE: String = "record_ship_purchase"

## 出航派發類型標籤（用途：區分營利貿易、空船調度與斷尾移港；來源：trader_ai.py L5679-L5701 規格已定）。
const DISPATCH_TRADE: String = "trade"
const DISPATCH_REPOSITION: String = "reposition"
const DISPATCH_STOP_LOSS_RELOCATION: String = "stop_loss_relocation"

const KEY_SEP: String = ":"
const ACCOUNT_ENTITY_SEP: String = ":"
## 機動船與 7B 空船精確短名單數（用途：兩段漏斗上限；來源：trader_ai.py L67 EXACT_SHORTLIST_SIZE 規格已定）。
const EXACT_SHORTLIST_SIZE: int = 2
## 母港雙程／強制兩跳精確短名單數（用途：雙程評估候選上限；來源：trader_ai.py L69 ROUND_TRIP_SHORTLIST_SIZE 規格已定）。
const ROUND_TRIP_SHORTLIST_SIZE: int = 3
## 工具 2 分流雜湊鹽與鍵分隔符號（用途：確定性分散選線鍵建構；來源：trader_ai.py L5588, L6000, L6886 規格已定）。
const DISPERSION_SALT_OUTBOUND: String = "outbound"
const DISPERSION_SALT_HOME_RT: String = "home_rt"
const DISPERSION_KEY_SEP: String = "|"
## G18 TD-01 確定性 7B 空船候選對剪枝上限（先以上界快篩排除無利候選，僅對前 4 名執行完整曲線快篩）。
const REPO_PRUNE_TOP_PAIRS: int = 4
const ADVISOR_MEMO_MAX_ENTRIES: int = 4000


# ---------------------------------------------------------------- 實例狀態（對齊 TrampTraderAI.__init__）

var _config: Dictionary = {}
var _intel_provider: Variant = null
var _has_owner_aware_intel: bool = false
var _has_guild_advisor_intel: bool = false
var _advisor_config: Variant = null
var _trader_archetypes: Dictionary = {}

var _last_arrival_processed_tick: Dictionary = {}
var _idle_next_check_tick: Dictionary = {}
var _forced_liquidation_goods: Dictionary = {}
var _initial_stagger_initialized: bool = false
var _initial_start_tick: Dictionary = {}
var _away_hops: Dictionary = {}
var _planned_returns: Dictionary = {}
var _planned_reposition_buys: Dictionary = {}
var _fleet_stats: Dictionary = {}
var _exp_window_trade_dispatches: Dictionary = {}
var _exp_window_trade_load_sum: Dictionary = {}
var _pending_ship_expansion: Dictionary = {}
var _pending_expansion_approved_day: Dictionary = {}
var _added_ship_seq: Dictionary = {}
var _added_ship_crews: Dictionary = {}
var _last_review_operating_net_raw: Dictionary = {}
var _pending_review_operating_net_raw: Dictionary = {}
var _exp_ledger_cursor: int = ZERO_SEQ

# L2 商會顧問 ＋ 14 天自家踩坑私帳記憶 ＋ L1 班輪熔斷狀態
var _mandates: Dictionary = {}
var _advisor_owner_phase: Dictionary = {}
var _advisor_phases_initialized: bool = false
var _advisor_phases_injected: bool = false
var _injected_dispersion_picks: Dictionary = {}
var _sea_distance_cache_cities: PackedStringArray = PackedStringArray()
var _sea_distance_cache: Dictionary = {}
var _sea_route_total_cache: Dictionary = {}
var _per_good_spaces_micro_cache: Dictionary = {}
var _per_good_spaces_source_ref: Variant = null
var _advisor_memo: Dictionary = {}
var _burn_memory: Dictionary = {}
var _pending_leg_expectations: Dictionary = {}
var _liner_unprofitable_streak: Dictionary = {}
var _liner_last_fail_mark: Dictionary = {}
var _broken_liner_fleets: Dictionary = {}
var _last_emergency_replan_tick: Dictionary = {}
var _last_owner_fleet_counts: Dictionary = {}
var _tick_eval_cursor_tick: int = NO_TICK
var _tick_eval_count: int = 0

# 全域遙測計數器（與 TraderAITelemetry 欄位 1:1 對應）
var _decision_evaluations: int = 0
var _idle_cooldown_skips: int = 0
var _quick_reject_skips: int = 0
var _trade_dispatches: int = 0
var _reposition_dispatches: int = 0
var _stop_loss_local_liquidations: int = 0
var _stop_loss_relocation_dispatches: int = 0
var _buy_order_deliveries: int = 0
var _ships_added: int = 0
var _crew_added: int = 0
var _ship_purchase_spend_raw: int = 0
var _stop_loss_local_sold_qty_raw: int = 0
var _stop_loss_relocation_qty_raw: int = 0
var _expected_trade_profit_raw_total: int = 0
var _top_k_dispersed_dispatches: int = 0
var _preventive_restock_dispatches: int = 0
var _liner_trade_dispatches: int = 0
var _liner_empty_reposition_dispatches: int = 0
var _liner_skip_stop_dispatches: int = 0
var _liner_circuit_breaker_triggers: int = 0
var _advisor_reviews_run: int = 0
var _burn_memory_records_logged: int = 0
var _roamer_trade_dispatches: int = 0
var _liner_stop_loss_local_liquidations: int = 0
var _roamer_stop_loss_local_liquidations: int = 0
var _liner_stop_loss_local_sold_qty_raw: int = 0
var _roamer_stop_loss_local_sold_qty_raw: int = 0
var _non_trade_ship_ai_purchase_count: int = 0


func _init(
		p_config: Dictionary,
		p_intel_provider: Variant = null,
		p_advisor_config: Variant = null,
		p_trader_archetypes: Variant = null) -> void:
	_config = p_config.duplicate(true)
	_intel_provider = p_intel_provider if p_intel_provider != null else TraderIntel.RealtimeMarketIntelProvider.new()
	if _intel_provider is Object:
		var obj: Object = _intel_provider as Object
		_has_owner_aware_intel = obj.has_method("get_all_trader_city_intel") and obj.has_method("get_trader_city_intel")
		_has_guild_advisor_intel = obj.has_method("get_guild_advisor_intels")
	_advisor_config = (p_advisor_config as Dictionary).duplicate(true) if p_advisor_config is Dictionary else null
	if p_trader_archetypes is Dictionary:
		for k in (p_trader_archetypes as Dictionary):
			_trader_archetypes[String(k)] = String((p_trader_archetypes as Dictionary)[k])


# ---------------------------------------------------------------- 測試排程注入與唯讀快照

func set_advisor_owner_phases(phases: Dictionary) -> void:
	_advisor_owner_phase.clear()
	for k in phases:
		_advisor_owner_phase[String(k)] = int(phases[k])
	_advisor_phases_initialized = not _advisor_owner_phase.is_empty()
	_advisor_phases_injected = _advisor_phases_initialized


func set_initial_start_ticks(ticks: Dictionary) -> void:
	_initial_start_tick.clear()
	for k in ticks:
		_initial_start_tick[String(k)] = int(ticks[k])
	_initial_stagger_initialized = true


func set_dispersion_picks(picks: Dictionary) -> void:
	_injected_dispersion_picks.clear()
	for k in picks:
		_injected_dispersion_picks[String(k)] = int(picks[k])


func initial_start_ticks_snapshot() -> Dictionary:
	var out: Dictionary = {}
	var keys: Array = _initial_start_tick.keys()
	keys.sort()
	for k in keys:
		out[String(k)] = int(_initial_start_tick[k])
	return out


func planned_returns_snapshot() -> Dictionary:
	var out: Dictionary = {}
	var keys: Array = _planned_returns.keys()
	keys.sort()
	for k in keys:
		var row: Array = _planned_returns[k]
		out[String(k)] = [String(row[0]), String(row[1]), (row[2] as Dictionary).duplicate()]
	return out


func planned_reposition_buys_snapshot() -> Dictionary:
	var out: Dictionary = {}
	var keys: Array = _planned_reposition_buys.keys()
	keys.sort()
	for k in keys:
		var row: Array = _planned_reposition_buys[k]
		out[String(k)] = [String(row[0]), String(row[1]), (row[2] as Dictionary).duplicate()]
	return out


func config() -> Dictionary:
	return _config


func advisor_config() -> Variant:
	return _advisor_config


func intel_provider() -> Variant:
	return _intel_provider


func forced_liquidation_goods_of(fleet_id: String) -> PackedStringArray:
	if not _forced_liquidation_goods.has(fleet_id):
		return PackedStringArray()
	var keys: Array = (_forced_liquidation_goods[fleet_id] as Dictionary).keys()
	keys.sort()
	return PackedStringArray(keys)


func added_ship_crews() -> Dictionary:
	var out: Dictionary = {}
	var keys: Array = _added_ship_crews.keys()
	keys.sort()
	for k in keys:
		out[String(k)] = int(_added_ship_crews[k])
	return out


func archetype_of(owner_id: String) -> String:
	var pos: int = owner_id.find(ACCOUNT_ENTITY_SEP)
	var key: String = owner_id.substr(pos + 1) if pos >= 0 else owner_id
	if _trader_archetypes.has(key):
		return String(_trader_archetypes[key])
	return TraderAdvisor.ARCHETYPE_TRUNK_MERCHANT


func mandate_of(fleet_id: String) -> Variant:
	return _mandates.get(fleet_id, null)


func mandates_snapshot() -> Dictionary:
	var out: Dictionary = {}
	var keys: Array = _mandates.keys()
	keys.sort()
	for fid in keys:
		out[String(fid)] = _mandates[fid]
	return out


func advisor_owner_phases_snapshot() -> Dictionary:
	var out: Dictionary = {}
	var keys: Array = _advisor_owner_phase.keys()
	keys.sort()
	for k in keys:
		out[String(k)] = int(_advisor_owner_phase[k])
	return out


func last_review_operating_net_snapshot() -> Dictionary:
	var out: Dictionary = {}
	var keys: Array = _last_review_operating_net_raw.keys()
	keys.sort()
	for k in keys:
		out[String(k)] = int(_last_review_operating_net_raw[k])
	return out


func pending_ship_expansion_snapshot() -> Dictionary:
	var out: Dictionary = {}
	var keys: Array = _pending_ship_expansion.keys()
	keys.sort()
	for k in keys:
		if bool(_pending_ship_expansion[k]):
			out[String(k)] = int(_pending_expansion_approved_day.get(k, 0))
	return out


func exp_ledger_cursor() -> int:
	return _exp_ledger_cursor


func burn_memory_snapshot(owner_key: String) -> Dictionary:
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var resolved: String = owner_key if owner_key.find(KEY_SEP) >= 0 else ("%s%s%s" % [trader_type, KEY_SEP, owner_key])
	if not _burn_memory.has(resolved):
		return {}
	var src: Dictionary = _burn_memory[resolved]
	var out: Dictionary = {}
	var keys: Array = src.keys()
	keys.sort()
	for k in keys:
		out[String(k)] = src[k]
	return out


func telemetry() -> Dictionary:
	return TraderIntel.make_trader_ai_telemetry({
		"decision_evaluations": _decision_evaluations,
		"idle_cooldown_skips": _idle_cooldown_skips,
		"quick_reject_skips": _quick_reject_skips,
		"trade_dispatches": _trade_dispatches,
		"reposition_dispatches": _reposition_dispatches,
		"stop_loss_local_liquidations": _stop_loss_local_liquidations,
		"stop_loss_relocation_dispatches": _stop_loss_relocation_dispatches,
		"buy_order_deliveries": _buy_order_deliveries,
		"ships_added": _ships_added,
		"crew_added": _crew_added,
		"ship_purchase_spend_raw": _ship_purchase_spend_raw,
		"stop_loss_local_sold_qty_raw": _stop_loss_local_sold_qty_raw,
		"stop_loss_relocation_qty_raw": _stop_loss_relocation_qty_raw,
		"expected_trade_profit_raw_total": _expected_trade_profit_raw_total,
		"top_k_dispersed_dispatches": _top_k_dispersed_dispatches,
		"preventive_restock_dispatches": _preventive_restock_dispatches,
		"liner_trade_dispatches": _liner_trade_dispatches,
		"liner_empty_reposition_dispatches": _liner_empty_reposition_dispatches,
		"liner_skip_stop_dispatches": _liner_skip_stop_dispatches,
		"liner_circuit_breaker_triggers": _liner_circuit_breaker_triggers,
		"advisor_reviews_run": _advisor_reviews_run,
		"burn_memory_records_logged": _burn_memory_records_logged,
		"roamer_trade_dispatches": _roamer_trade_dispatches,
		"liner_stop_loss_local_liquidations": _liner_stop_loss_local_liquidations,
		"roamer_stop_loss_local_liquidations": _roamer_stop_loss_local_liquidations,
		"liner_stop_loss_local_sold_qty_raw": _liner_stop_loss_local_sold_qty_raw,
		"roamer_stop_loss_local_sold_qty_raw": _roamer_stop_loss_local_sold_qty_raw,
		"non_trade_ship_ai_purchase_count": _non_trade_ship_ai_purchase_count,
	})


func fleet_telemetry_snapshot() -> Dictionary:
	var out: Dictionary = {}
	var keys: Array = _fleet_stats.keys()
	keys.sort()
	for fid in keys:
		out[String(fid)] = TraderIntel.freeze_fleet_telemetry(_fleet_stats[fid])
	return out


func record_external_ship_claim(
		fleet: Fleet.FleetInstance,
		ship_id: String,
		crew_assigned: int) -> void:
	if ship_id.is_empty() or _added_ship_crews.has(ship_id):
		return
	var crew_c: int = maxi(0, crew_assigned)
	_added_ship_crews[ship_id] = crew_c
	_ships_added += 1
	_crew_added += crew_c
	if fleet != null:
		var stats: Dictionary = _get_fleet_stats(fleet)
		stats["ships_added"] = int(stats["ships_added"]) + 1
		stats["crew_added"] = int(stats["crew_added"]) + crew_c


func _get_fleet_stats(fleet: Fleet.FleetInstance) -> Dictionary:
	if not _fleet_stats.has(fleet.fleet_id):
		_fleet_stats[fleet.fleet_id] = TraderIntel.make_mutable_fleet_telemetry(fleet.fleet_id, fleet.home_port_id)
	return _fleet_stats[fleet.fleet_id]


# ---------------------------------------------------------------- 世界字典與純整數轉換輔助

static func _owner_key_from_ref(acct_ref: Array) -> String:
	return "%s%s%s" % [String(acct_ref[0]), ACCOUNT_ENTITY_SEP, String(acct_ref[1])]


static func _list_city_ids(world_ctx: Dictionary) -> PackedStringArray:
	var cities: Dictionary = world_ctx["cities"]
	var keys: Array = cities.keys()
	keys.sort()
	return PackedStringArray(keys)


static func _round_space_micro(sp_bf: Array) -> int:
	var scaled_bf: Array = BigFrac.mul(sp_bf, BigFrac.from_int(TraderRoutePlanner.SCREEN_SPACE_SCALE))
	var q: int = BigFrac.round_half_to_even_int(scaled_bf)
	return maxi(1, q)


static func _parse_space_bf(v: Variant) -> Array:
	if v is PackedInt64Array and (v as PackedInt64Array).size() == 2:
		return BigFrac.from_int_frac(v)
	return TraderIntel.parse_big_frac(v)


func _get_per_good_spaces_micro(wcfg: Dictionary) -> Dictionary:
	var raw_spaces: Variant = wcfg.get("per_good_cargo_spaces", null)
	if raw_spaces == null or not (raw_spaces is Dictionary):
		return {}
	if raw_spaces != _per_good_spaces_source_ref:
		_per_good_spaces_source_ref = raw_spaces
		var out: Dictionary = {}
		var d_spaces: Dictionary = raw_spaces
		for gid_v in d_spaces:
			var gid: String = String(gid_v)
			out[gid] = _round_space_micro(_parse_space_bf(d_spaces[gid_v]))
		_per_good_spaces_micro_cache = out
	return _per_good_spaces_micro_cache


static func _fleet_effective_speed(world_ctx: Dictionary, fleet: Fleet.FleetInstance) -> PackedInt64Array:
	var hull_mgr: Variant = world_ctx.get("hull_repair_manager", null)
	var hull_cfg: Variant = (hull_mgr as HullRepairManager).config if hull_mgr != null else null
	return fleet.effective_speed_cells_per_tick(hull_cfg, world_ctx.get("undercrew_speed_floor_ratio", null))


static func _fleet_requires_mandatory_repair(world_ctx: Dictionary, fleet: Fleet.FleetInstance) -> bool:
	var hull_mgr: Variant = world_ctx.get("hull_repair_manager", null)
	if hull_mgr == null:
		return false
	var hm: HullRepairManager = hull_mgr
	return hm.fleet_requires_mandatory_repair(fleet.to_repair_dict())


static func _lighterage_penalty_for(world_ctx: Dictionary, fleet: Fleet.FleetInstance, dest_port_id: String) -> Array:
	var lt_v: Variant = world_ctx.get("harbor_lighterage_manager", null)
	if lt_v == null:
		return [0, 0]
	var lt_mgr: HarborLighterage = lt_v
	if not lt_mgr.is_enabled() or not fleet.has_deep_draft_ship:
		return [0, 0]
	var res: Dictionary = lt_mgr.estimate_arrival_penalty(
		fleet.has_deep_draft_ship,
		fleet.deep_draft_cargo_capacity,
		dest_port_id)
	return [int(res.get("extra_ticks", 0)), int(res.get("fee_raw", 0))]


static func _resolve_harbor_depth(world_ctx: Dictionary, port_id: String) -> String:
	var lt_v: Variant = world_ctx.get("harbor_lighterage_manager", null)
	if lt_v != null:
		return (lt_v as HarborLighterage).harbor_depth_of(port_id)
	var depths: Variant = world_ctx.get("harbor_depths", null)
	if depths is Dictionary and (depths as Dictionary).has(port_id):
		return String((depths as Dictionary)[port_id])
	return HarborLighterage.DEPTH_DEEP


func _advisor_enabled() -> bool:
	return _advisor_config != null and bool((_advisor_config as Dictionary).get("enabled", false))


func _score_stay_ticks(world_ctx: Dictionary) -> int:
	if not bool(_config["include_port_stay_in_score"]):
		return 0
	return int((world_ctx["config"] as Dictionary)["port_min_stay_ticks"])


func _get_sea_distances_by_pair(world_ctx: Dictionary) -> Dictionary:
	var city_ids: PackedStringArray = _list_city_ids(world_ctx)
	if _sea_distance_cache_cities != city_ids or _sea_distance_cache.is_empty():
		var sea_chart: SeaChart = world_ctx["sea_chart"]
		var dist_map: Dictionary = {}
		for orig_id in city_ids:
			for dest_id in city_ids:
				if orig_id == dest_id:
					continue
				Int128Math.clear_error()
				var route_res: Dictionary = sea_chart.shortest_route(orig_id, dest_id)
				Int128Math.clear_error()
				if route_res.get("ok", false):
					var pk: String = TraderAdvisor.pair_key(orig_id, dest_id)
					dist_map[pk] = BigFrac.from_int_frac(route_res["route"]["total"])
		_sea_distance_cache_cities = city_ids
		_sea_distance_cache = dist_map
	return _sea_distance_cache


func _get_route_total_if(world_ctx: Dictionary, orig_id: String, dest_id: String) -> PackedInt64Array:
	var key: String = orig_id + DISPERSION_KEY_SEP + dest_id
	if _sea_route_total_cache.has(key):
		return _sea_route_total_cache[key]
	var sea_chart: SeaChart = world_ctx["sea_chart"]
	Int128Math.clear_error()
	var sr_res: Dictionary = sea_chart.shortest_route(orig_id, dest_id)
	Int128Math.clear_error()
	if not sr_res.get("ok", false):
		var empty_if := PackedInt64Array()
		_sea_route_total_cache[key] = empty_if
		return empty_if
	var tot: PackedInt64Array = sr_res["route"]["total"]
	_sea_route_total_cache[key] = tot
	return tot


# ---------------------------------------------------------------- L2 商會顧問週檢與零洩漏邊界（L3825-L4040）

func _effective_idle_recheck_ticks() -> int:
	if bool(_config.get("perf_enabled", false)) and int(_config.get("perf_idle_replan_cooldown_hours", 0)) > 0:
		return int(_config["perf_idle_replan_cooldown_hours"])
	return int(_config["idle_recheck_ticks"])


func _effective_advisor_interval_days() -> int:
	if _advisor_config == null:
		return 1
	if bool(_config.get("perf_enabled", false)) and int(_config.get("perf_advisor_replan_interval_days", 0)) > 0:
		return int(_config["perf_advisor_replan_interval_days"])
	return int((_advisor_config as Dictionary)["review_interval_days"])


func _effective_max_fleet_evals_per_tick() -> int:
	if bool(_config.get("perf_enabled", false)) and int(_config.get("perf_max_fleet_evals_per_tick", 0)) > 0:
		return int(_config["perf_max_fleet_evals_per_tick"])
	return 0


func next_think_tick_of(fleet_id: String) -> int:
	return int(_idle_next_check_tick.get(fleet_id, 0))


func _ensure_advisor_phases(owner_ids: Array, injected_phases: Variant = null) -> void:
	if _advisor_config == null:
		return
	var interval: int = _effective_advisor_interval_days()
	var dedup: Dictionary = {}
	for oid_v in owner_ids:
		dedup[String(oid_v)] = true
	var sorted_owners: Array = dedup.keys()
	sorted_owners.sort()

	if injected_phases is Dictionary and not (injected_phases as Dictionary).is_empty():
		var inj: Dictionary = injected_phases
		for oid in sorted_owners:
			if inj.has(oid):
				_advisor_owner_phase[oid] = int(inj[oid]) % interval
			elif not _advisor_owner_phase.has(oid):
				_advisor_owner_phase[oid] = _advisor_owner_phase.size() % interval
		_advisor_phases_initialized = true
		return

	if not _advisor_phases_initialized:
		_advisor_phases_initialized = true
		var rng: Dictionary = TraderIntel.make_rng(int(_config["initial_stagger_seed"]))
		var pool: Array = []
		for p in range(interval):
			pool.append(p)
		TraderIntel.rng_shuffle_inplace(rng, pool)
		for idx in range(sorted_owners.size()):
			if idx > 0 and (idx % interval) == 0:
				TraderIntel.rng_shuffle_inplace(rng, pool)
			_advisor_owner_phase[sorted_owners[idx]] = int(pool[idx % interval])
		return

	for oid in sorted_owners:
		if not _advisor_owner_phase.has(oid):
			_advisor_owner_phase[oid] = _advisor_owner_phase.size() % interval


func initialize_advisor_mandates(world_ctx: Dictionary, current_tick: int = 0, injected_phases: Variant = null) -> int:
	if not _advisor_enabled():
		return 0
	var reg: Fleet.FleetRegistry = world_ctx["fleet_registry"]
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var fleets_by_owner: Dictionary = {}
	for fl_v in reg.list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl.owner_account_ref[Fleet.ACCT_TYPE_POS] != trader_type:
			continue
		var oid: String = String(fl.owner_account_ref[Fleet.ACCT_ENTITY_POS])
		if not fleets_by_owner.has(oid):
			fleets_by_owner[oid] = []
		(fleets_by_owner[oid] as Array).append(fl)
	if fleets_by_owner.is_empty():
		return 0
	if injected_phases is Dictionary and not (injected_phases as Dictionary).is_empty():
		_advisor_phases_injected = true
	elif not _advisor_phases_injected:
		_advisor_phases_initialized = false
		_advisor_owner_phase.clear()
	_ensure_advisor_phases(fleets_by_owner.keys(), injected_phases)
	var owner_keys: Array = fleets_by_owner.keys()
	owner_keys.sort()
	var shared_init_ctx: Dictionary = {
		"snap_cache": {},
		"profile_cache": {},
		"shared_leg_cands": {},
		"shared_orig_cost": {},
		"shared_dest_meta": {},
		"shared_dest_proj": {},
		"sea_dists": _get_sea_distances_by_pair(world_ctx),
		"shallow_set": {},
		"lt_extra_stay": 0,
		"lt_fee_per_cap": BigFrac.zero(),
	}
	var lt_v_init: Variant = world_ctx.get("harbor_lighterage_manager", null)
	if lt_v_init != null:
		var lt_mgr_init: HarborLighterage = lt_v_init
		if lt_mgr_init.is_enabled():
			var ss_init: Dictionary = shared_init_ctx["shallow_set"]
			for sp_id in lt_mgr_init.shallow_port_ids():
				ss_init[String(sp_id)] = true
			shared_init_ctx["lt_extra_stay"] = int(lt_mgr_init._config["extra_stay_ticks"])
			shared_init_ctx["lt_fee_per_cap"] = BigFrac.from_int_frac(lt_mgr_init._config["fee_per_deep_cargo_capacity"])
	var reviewed: int = 0
	for oid in owner_keys:
		_review_single_owner_mandates(world_ctx, String(oid), current_tick, fleets_by_owner[oid], shared_init_ctx)
		reviewed += 1
	return reviewed


func review_trader_advisor_mandates(world_ctx: Dictionary, day_index: int) -> int:
	if not _advisor_enabled():
		return 0
	var reg: Fleet.FleetRegistry = world_ctx["fleet_registry"]
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var excl: Dictionary = world_ctx.get("official_staple_trader_ids_map", {}) as Dictionary
	var w_ref: Variant = world_ctx.get("world_ref", null)
	var has_auto_cb: Variant = world_ctx.get("has_active_auto_route", null)
	var rival_map: Dictionary = {}
	var max_tramp: int = 2
	if w_ref != null and (w_ref is Object):
		var w_obj: Object = w_ref as Object
		var rfe: Variant = w_obj.call("rival_fleet_evolver") if w_obj.has_method("rival_fleet_evolver") else null
		if rfe != null and (rfe is Object):
			for rid in (rfe as Object).call("active_rival_ids"):
				rival_map[String(rid)] = true
			var r_tf: Dictionary = (rfe as Object).call("resolved_trade_fleet_profile") as Dictionary
			max_tramp = maxi(0, int(r_tf.get("max_tramp_fleets", 2)))
		var rdir: Variant = w_obj.call("rival_tycoon_director") if w_obj.has_method("rival_tycoon_director") else null
		if rdir != null and (rdir is Object):
			for rid2 in (rdir as Object).call("active_rival_ids"):
				rival_map[String(rid2)] = true
			if rfe == null:
				var d_tf: Dictionary = (rdir as Object).call("resolved_trade_fleet_profile") as Dictionary
				max_tramp = maxi(0, int(d_tf.get("max_tramp_fleets", 2)))
	var fleets_by_owner: Dictionary = {}
	for fl_v in reg.list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl.owner_account_ref[Fleet.ACCT_TYPE_POS] != trader_type:
			continue
		var oid: String = String(fl.owner_account_ref[Fleet.ACCT_ENTITY_POS])
		if excl.has(oid):
			continue
		var on_auto_route: bool = false
		if w_ref != null and (w_ref is Object) and (w_ref as Object).has_method("has_active_auto_route"):
			on_auto_route = bool((w_ref as Object).call("has_active_auto_route", fl))
		elif has_auto_cb is Callable and (has_auto_cb as Callable).is_valid():
			on_auto_route = bool((has_auto_cb as Callable).call(fl))
		if on_auto_route:
			_mandates.erase(fl.fleet_id)
			continue
		if not fleets_by_owner.has(oid):
			fleets_by_owner[oid] = []
		(fleets_by_owner[oid] as Array).append(fl)
	if fleets_by_owner.is_empty():
		return 0
	var owner_keys: Array = fleets_by_owner.keys()
	owner_keys.sort()
	_ensure_advisor_phases(owner_keys)
	var interval: int = _effective_advisor_interval_days()
	var phase_due: int = day_index % interval
	var ticks_per_day: int = int((world_ctx["config"] as Dictionary)["ticks_per_day"])
	var current_tick: int = day_index * ticks_per_day
	var perf_on: bool = bool(_config.get("perf_enabled", false))
	var reviewed: int = 0
	if _advisor_memo.is_empty() or ((_advisor_memo["shared_leg_cands"] as Dictionary).size() > ADVISOR_MEMO_MAX_ENTRIES):
		_advisor_memo = {
			"profile_cache": {},
			"shared_leg_cands": {},
			"shared_orig_cost": {},
			"shared_dest_meta": {},
			"shared_dest_proj": {},
		}
	elif (_advisor_memo["shared_dest_proj"] as Dictionary).size() > ADVISOR_MEMO_MAX_ENTRIES * 3:
		(_advisor_memo["shared_dest_proj"] as Dictionary).clear()
	var shared_ctx: Dictionary = {
		"snap_cache": {},
		"profile_cache": _advisor_memo["profile_cache"],
		"shared_leg_cands": _advisor_memo["shared_leg_cands"],
		"shared_orig_cost": _advisor_memo["shared_orig_cost"],
		"shared_dest_meta": _advisor_memo["shared_dest_meta"],
		"shared_dest_proj": _advisor_memo["shared_dest_proj"],
		"sea_dists": _get_sea_distances_by_pair(world_ctx),
	}
	var lt_v_top: Variant = world_ctx.get("harbor_lighterage_manager", null)
	var shallow_set_top: Dictionary = {}
	var lt_extra_stay_top: int = 0
	var lt_fee_per_cap_top: Array = BigFrac.zero()
	if lt_v_top != null:
		var lt_mgr_top: HarborLighterage = lt_v_top
		if lt_mgr_top.is_enabled():
			for sp_id in lt_mgr_top.shallow_port_ids():
				shallow_set_top[String(sp_id)] = true
			lt_extra_stay_top = int(lt_mgr_top._config["extra_stay_ticks"])
			lt_fee_per_cap_top = BigFrac.from_int_frac(lt_mgr_top._config["fee_per_deep_cargo_capacity"])
	shared_ctx["shallow_set"] = shallow_set_top
	shared_ctx["lt_extra_stay"] = lt_extra_stay_top
	shared_ctx["lt_fee_per_cap"] = lt_fee_per_cap_top
	for oid in owner_keys:
		var oid_s: String = String(oid)
		var o_fleets: Array = fleets_by_owner[oid]
		if rival_map.has(oid_s) and o_fleets.size() <= max_tramp:
			for fl_t_v in o_fleets:
				_mandates.erase((fl_t_v as Fleet.FleetInstance).fleet_id)
			continue
		var due_by_phase: bool = (int(_advisor_owner_phase.get(oid, -1)) == phase_due)
		var needs_catchup: bool = false
		if perf_on and not due_by_phase:
			var prev_cnt: int = int(_last_owner_fleet_counts.get(oid_s, -1))
			if prev_cnt != -1 and prev_cnt != o_fleets.size():
				needs_catchup = true
			else:
				for fl_c in o_fleets:
					if not _mandates.has((fl_c as Fleet.FleetInstance).fleet_id):
						needs_catchup = true
						break
		if not due_by_phase and not needs_catchup:
			continue
		_review_single_owner_mandates(world_ctx, oid_s, current_tick, o_fleets, shared_ctx)
		reviewed += 1
	return reviewed


static func _fleet_id_less(a: Fleet.FleetInstance, b: Fleet.FleetInstance) -> bool:
	return a.fleet_id < b.fleet_id


func _review_single_owner_mandates(
		world_ctx: Dictionary,
		owner_id: String,
		current_tick: int,
		owner_fleets: Variant = null,
		shared_ctx: Variant = null) -> Dictionary:
	if not _advisor_enabled():
		return {}
	var adv: Dictionary = _advisor_config
	var reg: Fleet.FleetRegistry = world_ctx["fleet_registry"]
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var fleets: Array = []
	if owner_fleets == null:
		for fl_v in reg.list_fleets():
			var fl: Fleet.FleetInstance = fl_v
			if fl.owner_account_ref[Fleet.ACCT_TYPE_POS] == trader_type and fl.owner_account_ref[Fleet.ACCT_ENTITY_POS] == owner_id:
				fleets.append(fl)
	else:
		fleets = (owner_fleets as Array).duplicate()
	if fleets.is_empty():
		return {}
	fleets.sort_custom(_fleet_id_less)

	var home_port_id: Variant = null
	var legal_ports_set: Dictionary = {}
	var profiles: Array = []
	for fl_v in fleets:
		var fl: Fleet.FleetInstance = fl_v
		if fl.home_port_id != null and home_port_id == null:
			home_port_id = String(fl.home_port_id)
		var cur_or_dest: String
		if fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null:
			var cp: String = String(fl.current_port_id)
			legal_ports_set[cp] = true
			cur_or_dest = cp
		elif fl.voyage != null:
			cur_or_dest = String((fl.voyage as Dictionary)["route"]["destination"])
		else:
			cur_or_dest = String(fl.home_port_id) if fl.home_port_id != null else ""
		var fp_res: Dictionary = TraderAdvisor.make_fleet_profile({
			"fleet_id": fl.fleet_id,
			"home_port_id": fl.home_port_id,
			"bound_to_home_port": fl.home_port_id != null,
			"current_or_dest_port_id": cur_or_dest,
			"cargo_capacity": fl.total_cargo_capacity,
			"speed_cells_per_tick": fl.speed_cells_per_tick,
			"has_deep_draft_ship": fl.has_deep_draft_ship,
			"deep_draft_cargo_capacity": fl.deep_draft_cargo_capacity,
		})
		profiles.append(fp_res["fleet"])
	if home_port_id != null:
		legal_ports_set[String(home_port_id)] = true

	var legal_ports: Array = legal_ports_set.keys()
	legal_ports.sort()
	var owner_key: String = "%s%s%s" % [trader_type, KEY_SEP, owner_id]
	var raw_intels: Dictionary = {}
	if _has_guild_advisor_intel:
		var prov_res: Variant = (_intel_provider as Object).call(
			"get_guild_advisor_intels", world_ctx, owner_key, legal_ports, current_tick)
		if prov_res is Dictionary and (prov_res as Dictionary).has("intel_by_city"):
			raw_intels = (prov_res as Dictionary)["intel_by_city"]
		elif prov_res is Dictionary:
			raw_intels = prov_res
	else:
		var obs_port: Variant = home_port_id if home_port_id != null else (legal_ports[0] if not legal_ports.is_empty() else null)
		if obs_port != null:
			var all_res: Variant = (_intel_provider as Object).call(
				"get_all_city_intel", world_ctx, String(obs_port), current_tick)
			if all_res is Dictionary and (all_res as Dictionary).has("intel_by_city"):
				raw_intels = (all_res as Dictionary)["intel_by_city"]
			elif all_res is Dictionary:
				raw_intels = all_res
		else:
			for cid in _list_city_ids(world_ctx):
				var cap_r: Dictionary = TraderIntel.capture_live_city_intel(world_ctx, cid, current_tick, true)
				if cap_r.get("ok", false):
					raw_intels[cid] = cap_r["intel"]

	var snap_cache: Variant = (shared_ctx as Dictionary)["snap_cache"] if shared_ctx != null else null
	var known_snaps: Dictionary = {}
	var owner_snap_ids: Dictionary = {}
	for cid_v in raw_intels:
		var cid: String = String(cid_v)
		var it_v: Variant = raw_intels[cid_v]
		if it_v is TraderIntel.CityMarketIntel:
			var it_obj: TraderIntel.CityMarketIntel = it_v
			var sid: int = it_obj.snap_uid()
			owner_snap_ids[cid] = sid
			if snap_cache != null:
				var sc_d: Dictionary = snap_cache
				if sc_d.has(sid):
					known_snaps[cid] = sc_d[sid]
				else:
					var snap_rc: Dictionary = it_obj.to_advisor_port_snapshot()
					if snap_rc.get("ok", false):
						sc_d[sid] = snap_rc["intel"]
						known_snaps[cid] = snap_rc["intel"]
			else:
				var snap_r: Dictionary = it_obj.to_advisor_port_snapshot()
				if snap_r.get("ok", false):
					known_snaps[cid] = snap_r["intel"]
		elif it_v is Dictionary:
			known_snaps[cid] = it_v

	var existing: Dictionary = {}
	for fl_v in fleets:
		var fl: Fleet.FleetInstance = fl_v
		if _mandates.has(fl.fleet_id):
			existing[fl.fleet_id] = _mandates[fl.fleet_id]

	var mem_view: Variant = null
	if bool(adv["enable_burn_memory"]):
		mem_view = {"records_by_key": _burn_memory.get(owner_key, {})}
	var broken_ids: Dictionary = _broken_liner_fleets.get(owner_id, {})

	var shallow_set: Dictionary
	var lt_extra_stay: int
	var lt_fee_per_cap: Array
	var sea_dists: Dictionary
	var owner_shared_day_ctx: Variant = null
	if shared_ctx != null:
		var sh: Dictionary = shared_ctx
		shallow_set = sh["shallow_set"]
		lt_extra_stay = int(sh["lt_extra_stay"])
		lt_fee_per_cap = sh["lt_fee_per_cap"]
		sea_dists = sh["sea_dists"]
		if sh.has("profile_cache"):
			owner_shared_day_ctx = {
				"profile_cache": sh["profile_cache"],
				"shared_leg_cands": sh["shared_leg_cands"],
				"shared_orig_cost": sh["shared_orig_cost"],
				"shared_dest_meta": sh["shared_dest_meta"],
				"shared_dest_proj": sh["shared_dest_proj"],
				"snap_ids": owner_snap_ids,
			}
	else:
		var lt_v: Variant = world_ctx.get("harbor_lighterage_manager", null)
		shallow_set = {}
		lt_extra_stay = 0
		lt_fee_per_cap = BigFrac.zero()
		if lt_v != null:
			var lt_mgr: HarborLighterage = lt_v
			if lt_mgr.is_enabled():
				for sp_id in lt_mgr.shallow_port_ids():
					shallow_set[String(sp_id)] = true
				lt_extra_stay = int(lt_mgr._config["extra_stay_ticks"])
				lt_fee_per_cap = BigFrac.from_int_frac(lt_mgr._config["fee_per_deep_cargo_capacity"])
		sea_dists = _get_sea_distances_by_pair(world_ctx)

	var new_mandates: Dictionary = TraderAdvisor.assign_guild_mandates(
		owner_key,
		archetype_of(owner_id),
		home_port_id,
		profiles,
		known_snaps,
		sea_dists,
		current_tick,
		adv,
		null if existing.is_empty() else existing,
		mem_view,
		broken_ids,
		shallow_set,
		lt_extra_stay,
		lt_fee_per_cap,
		owner_shared_day_ctx)

	for fid_v in new_mandates:
		var fid: String = String(fid_v)
		var new_m: Dictionary = new_mandates[fid_v]
		var had_old: bool = _mandates.has(fid)
		var old_m: Dictionary = _mandates.get(fid, {})
		_mandates[fid] = new_m
		if (
			not had_old
			or old_m.get("loop_ports", []) != new_m["loop_ports"]
			or String(old_m.get("role", "")) != String(new_m["role"])
			or broken_ids.has(fid)
		):
			_liner_unprofitable_streak.erase(fid)
			_liner_last_fail_mark.erase(fid)
			_idle_next_check_tick.erase(fid)

	_last_owner_fleet_counts[owner_id] = fleets.size()
	if _broken_liner_fleets.has(owner_id):
		var brk_dict: Dictionary = _broken_liner_fleets[owner_id]
		for fid_v in new_mandates:
			brk_dict.erase(String(fid_v))
	_advisor_reviews_run += 1
	return new_mandates


# ---------------------------------------------------------------- 14 天自家踩坑私帳記憶（L4042-L4095）

func _has_burn_memory_for_owner(owner_account_ref: Array) -> bool:
	if not _advisor_enabled():
		return false
	if not bool((_advisor_config as Dictionary)["enable_burn_memory"]):
		return false
	var key: String = _owner_key_from_ref(owner_account_ref)
	return _burn_memory.has(key) and not (_burn_memory[key] as Dictionary).is_empty()


func _record_burn_event(
		owner_account_ref: Array,
		port_id: String,
		good_id: String,
		current_tick: int,
		severity_v: Variant = null) -> void:
	if not _advisor_enabled():
		return
	if not bool((_advisor_config as Dictionary)["enable_burn_memory"]):
		return
	var owner_key: String = _owner_key_from_ref(owner_account_ref)
	if not _burn_memory.has(owner_key):
		_burn_memory[owner_key] = {}
	var book: Dictionary = _burn_memory[owner_key]
	var sev_bf: Array = BigFrac.one() if severity_v == null else TraderIntel.parse_big_frac(severity_v)
	var bkey: String = TraderAdvisor.burn_key(port_id, good_id)
	book[bkey] = {
		"port_id": port_id,
		"good_id": good_id,
		"last_burn_tick": current_tick,
		"severity": sev_bf,
	}
	_burn_memory_records_logged += 1


func _route_burn_multiplier(
		fleet: Fleet.FleetInstance,
		dest_id: String,
		good_ids: Array,
		current_tick: int) -> Array:
	var one_bf: Array = BigFrac.one()
	if not _advisor_enabled():
		return one_bf
	var adv: Dictionary = _advisor_config
	if not bool(adv["enable_burn_memory"]):
		return one_bf
	var owner_key: String = _owner_key_from_ref(fleet.owner_account_ref)
	if not _burn_memory.has(owner_key):
		return one_bf
	var records: Dictionary = _burn_memory[owner_key]
	if records.is_empty() or good_ids.is_empty():
		return one_bf
	var any_hit: bool = false
	for gid_v in good_ids:
		if records.has(TraderAdvisor.burn_key(dest_id, String(gid_v))):
			any_hit = true
			break
	if not any_hit:
		return one_bf
	var mem_view: Dictionary = {"records_by_key": records}
	var total: Array = BigFrac.zero()
	for gid_v in good_ids:
		total = BigFrac.add(total, TraderAdvisor.burn_multiplier(mem_view, dest_id, String(gid_v), current_tick, adv))
	return BigFrac.div(total, BigFrac.from_int(good_ids.size()))


# ---------------------------------------------------------------- 情報擷取與在途貨物輔助

func _fetch_all_intel(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		current_tick: int) -> Dictionary:
	if _has_owner_aware_intel:
		var owner_key: String = _owner_key_from_ref(fleet.owner_account_ref)
		var res: Variant = (_intel_provider as Object).call(
			"get_all_trader_city_intel", world_ctx, port_id, owner_key, current_tick)
		if res is Dictionary and (res as Dictionary).has("intel_by_city"):
			return (res as Dictionary)["intel_by_city"]
		if res is Dictionary:
			return res
	var res2: Variant = (_intel_provider as Object).call("get_all_city_intel", world_ctx, port_id, current_tick)
	if res2 is Dictionary and (res2 as Dictionary).has("intel_by_city"):
		return (res2 as Dictionary)["intel_by_city"]
	return res2 as Dictionary


func _fetch_city_intel(
		world_ctx: Dictionary,
		city_id: String,
		fleet: Fleet.FleetInstance,
		port_id: String,
		current_tick: int) -> TraderIntel.CityMarketIntel:
	if _has_owner_aware_intel:
		var owner_key: String = _owner_key_from_ref(fleet.owner_account_ref)
		var res_v: Variant = (_intel_provider as Object).call(
			"get_trader_city_intel", world_ctx, city_id, port_id, owner_key, current_tick)
		if res_v is TraderIntel.CityMarketIntel:
			return res_v
		if res_v is Dictionary and bool((res_v as Dictionary).get("ok", false)):
			return (res_v as Dictionary)["intel"]
	var r2: Variant = (_intel_provider as Object).call("get_city_intel", world_ctx, city_id, port_id, current_tick)
	if r2 is TraderIntel.CityMarketIntel:
		return r2
	return (r2 as Dictionary)["intel"]


func _fetch_liner_intel_subset(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		target_port_ids: Array,
		current_tick: int) -> Dictionary:
	var seen: Dictionary = {}
	var needed: Array = []
	var candidates: Array = [port_id]
	candidates.append_array(target_port_ids)
	for cid_v in candidates:
		var cid: String = String(cid_v)
		if not cid.is_empty() and not seen.has(cid):
			seen[cid] = true
			needed.append(cid)
	var out: Dictionary = {}
	for cid in needed:
		out[cid] = _fetch_city_intel(world_ctx, cid, fleet, port_id, current_tick)
	return out


func _leftover_snapshot(fleet: Fleet.FleetInstance) -> Dictionary:
	var out: Dictionary = {}
	for gid in fleet.cargo_hold.list_active_goods():
		var qty_raw: int = fleet.cargo_hold.quantity_of(gid)
		var age_v: Variant = fleet.cargo_hold.lot_age_of(gid)
		if qty_raw > 0 and age_v != null:
			var age: PackedInt64Array = age_v
			var avg_cost_bf: Array = BigFrac.from_int_frac(fleet.cargo_hold.avg_unit_cost_of(gid))
			out[gid] = {
				"qty_raw": qty_raw,
				"avg_cost": avg_cost_bf,
				"hops_held": int(age[CargoHold.AGE_HOPS]),
				"first_loaded_tick": int(age[CargoHold.AGE_FIRST_TICK]),
			}
	return out


static func _to_screen_leftovers(leftovers: Dictionary) -> Variant:
	if leftovers.is_empty():
		return null
	var px_scale_bf: Array = BigFrac.from_int(TraderRoutePlanner.SCREEN_PRICE_SCALE)
	var out: Dictionary = {}
	for gid_v in leftovers:
		var gid: String = String(gid_v)
		var item: Dictionary = leftovers[gid_v]
		out[gid] = {
			"qty_raw": int(item["qty_raw"]),
			"avg_cost_scaled": BigFrac.floor_int(BigFrac.mul(item["avg_cost"], px_scale_bf)),
			"hops_held": int(item["hops_held"]),
		}
	return out


func _is_cargo_overdue(age: PackedInt64Array, current_tick: int) -> bool:
	return (
		int(age[CargoHold.AGE_HOPS]) >= int(_config["max_cargo_hops"])
		or (current_tick - int(age[CargoHold.AGE_FIRST_TICK])) >= int(_config["max_cargo_hold_ticks"])
	)


static func _max_leftover_age_ticks(leftovers: Dictionary, current_tick: int) -> int:
	if leftovers.is_empty():
		return NO_TICK
	var max_age: int = 0
	for gid_v in leftovers:
		var item: Dictionary = leftovers[gid_v]
		var age_t: int = current_tick - int(item["first_loaded_tick"])
		if age_t > max_age:
			max_age = age_t
	return max_age


func _leftover_would_expire_en_route(max_leftover_age_ticks: int, travel_ticks: int) -> bool:
	return (
		max_leftover_age_ticks >= 0
		and (max_leftover_age_ticks + travel_ticks) > int(_config["max_cargo_hold_ticks"])
	)


func _is_upgraded_mode(fleet: Fleet.FleetInstance) -> bool:
	var one_bf: Array = BigFrac.one()
	return (
		fleet.home_port_id != null
		or bool(_config["include_port_stay_in_score"])
		or bool(_config["compare_empty_reposition_against_local"])
		or BigFrac.sign_of(_config["in_transit_cargo_discount_ratio"]) > 0
		or BigFrac.sign_of(_config["planned_return_reservation_ratio"]) > 0
		or bool(_config["allow_reposition_piggyback_cargo"])
		or BigFrac.cmp(_config["empty_reposition_vs_local_min_ratio"], one_bf) > 0
		or BigFrac.sign_of(_config["reposition_origin_reservation_ratio"]) > 0
		or bool(_config["same_owner_reservation_only"])
		or bool(_config["enable_freshness_risk_discount"])
		or bool(_config["enable_top_k_route_dispersion"])
		or bool(_config["enable_home_port_preventive_restock"])
	)


func _has_profitable_export_from_port(
		world_ctx: Dictionary,
		port_id: String,
		good_id: String,
		all_intel: Dictionary) -> bool:
	if not all_intel.has(port_id):
		return false
	var local_intel: TraderIntel.CityMarketIntel = all_intel[port_id]
	var local_buy_gross: Array = BigFrac.mul(local_intel.current_price_big(good_id), local_intel.k_buy)
	if BigFrac.sign_of(local_buy_gross) <= 0:
		return false
	var sea_chart: SeaChart = world_ctx["sea_chart"]
	for dest_v in all_intel:
		var dest_id: String = String(dest_v)
		if dest_id == port_id:
			continue
		var dest_intel: TraderIntel.CityMarketIntel = all_intel[dest_v]
		var dest_orders: Array = dest_intel.buy_orders_of(good_id)
		if BigFrac.sign_of(dest_intel.consumption_of(good_id)) <= 0 and dest_orders.is_empty():
			continue
		Int128Math.clear_error()
		var rt_res: Dictionary = sea_chart.shortest_route(port_id, dest_id)
		Int128Math.clear_error()
		if not rt_res.get("ok", false):
			continue
		var dest_sell_top: Array = dest_intel.current_price_big(good_id)
		if not dest_orders.is_empty():
			var ord_px: Array = dest_orders[0]["effective_unit_price"]
			if BigFrac.cmp(ord_px, dest_sell_top) > 0:
				dest_sell_top = ord_px
		if BigFrac.cmp(BigFrac.mul(dest_sell_top, dest_intel.k_sell), local_buy_gross) > 0:
			return true
	return false


func _has_preventive_restock_need_at_dest(
		dest_intel: TraderIntel.CityMarketIntel,
		good_ids: Array,
		arrival_voyage_days_bf: Array) -> bool:
	if not bool(_config["enable_home_port_preventive_restock"]):
		return false
	var restock_goods: Dictionary = _config["preventive_restock_good_ids"]
	if restock_goods.is_empty():
		return false
	var threshold: Array = _config["preventive_restock_low_stock_days"]
	var has_v_days: bool = BigFrac.sign_of(arrival_voyage_days_bf) > 0
	var qty_scale: int = dest_intel.qty_scale
	for gid_v in good_ids:
		var gid: String = String(gid_v)
		if not restock_goods.has(gid):
			continue
		if BigFrac.sign_of(dest_intel.local_production_of(gid)) > 0:
			continue
		var cons: Array = dest_intel.consumption_of(gid)
		if BigFrac.sign_of(cons) <= 0:
			continue
		var stock_frac: Array = BigFrac.make_ints(dest_intel.stock_of(gid), qty_scale)
		if has_v_days:
			var draw: Array = BigFrac.mul(dest_intel.net_daily_drawdown_of(gid), arrival_voyage_days_bf)
			if BigFrac.sign_of(draw) > 0:
				stock_frac = BigFrac.max_val(BigFrac.zero(), BigFrac.sub(stock_frac, draw))
		if BigFrac.cmp(BigFrac.div(stock_frac, cons), threshold) <= 0:
			return true
	return false


func _home_port_priority_multiplier(
		dest_intel: TraderIntel.CityMarketIntel,
		good_ids: Array,
		urgent_voyage_days_bf: Array,
		arrival_voyage_days_bf: Array) -> Dictionary:
	var one_bf: Array = BigFrac.one()
	var home_prio: Array = _config["home_port_return_priority_multiplier"]
	var base_mult: Array = one_bf
	if BigFrac.cmp(home_prio, one_bf) > 0 and TraderRoutePlanner.has_urgent_band_at_dest(dest_intel, good_ids, urgent_voyage_days_bf):
		base_mult = home_prio
	var needs_prev: bool = _has_preventive_restock_need_at_dest(dest_intel, good_ids, arrival_voyage_days_bf)
	var restock_mult: Array = _config["preventive_restock_priority_multiplier"] if needs_prev else one_bf
	var best_mult: Array = base_mult if BigFrac.cmp(base_mult, restock_mult) >= 0 else restock_mult
	return {"multiplier": best_mult, "was_preventive": needs_prev}


# ---------------------------------------------------------------- L1 班輪 O(1) 執行與熔斷（L4136-L4672）

func _active_liner_mandate(fleet_id: String) -> Variant:
	if not _advisor_enabled():
		return null
	if not bool((_advisor_config as Dictionary)["enable_liner_loops"]):
		return null
	if not _mandates.has(fleet_id):
		return null
	var m: Dictionary = _mandates[fleet_id]
	var role: String = String(m["role"])
	if role != TraderAdvisor.ROLE_STAPLE_FEEDER_LOOP and role != TraderAdvisor.ROLE_TRUNK_TRADE_LOOP:
		return null
	if (m["loop_ports"] as Array).size() < MIN_LINER_LOOP_PORTS:
		return null
	return m


func _liner_target_ports(world_ctx: Dictionary, port_id: String, mandate: Dictionary) -> Variant:
	var loop: Array = mandate["loop_ports"]
	var n_stops: int = loop.size()
	if n_stops < MIN_LINER_LOOP_PORTS:
		return null
	var idx: int = loop.find(port_id)
	if idx >= 0:
		return {
			"next_stop": String(loop[(idx + 1) % n_stops]),
			"after_next": String(loop[(idx + 2) % n_stops]),
			"is_smooth_entry": false,
		}
	var sea_chart: SeaChart = world_ctx["sea_chart"]
	var best_entry_idx: int = -1
	var best_dist: PackedInt64Array = PackedInt64Array()
	for i in range(n_stops):
		var cand_port: String = String(loop[i])
		Int128Math.clear_error()
		var rt_res: Dictionary = sea_chart.shortest_route(port_id, cand_port)
		Int128Math.clear_error()
		if not rt_res.get("ok", false):
			continue
		var d: PackedInt64Array = rt_res["route"]["total"]
		if best_entry_idx < 0 or IntFrac.cmp(d, best_dist) < 0:
			best_dist = d
			best_entry_idx = i
	if best_entry_idx < 0:
		return null
	return {
		"next_stop": String(loop[best_entry_idx]),
		"after_next": String(loop[(best_entry_idx + 1) % n_stops]),
		"is_smooth_entry": true,
	}


func _reset_liner_failure(fleet_id: String) -> void:
	_liner_unprofitable_streak.erase(fleet_id)
	_liner_last_fail_mark.erase(fleet_id)


func _try_dispatch_liner(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		current_tick: int,
		mandate: Dictionary,
		all_events: Array,
		existing_intel: Variant = null) -> bool:
	var targets_v: Variant = _liner_target_ports(world_ctx, port_id, mandate)
	if targets_v == null:
		return false
	var targets: Dictionary = targets_v
	var next_stop: String = targets["next_stop"]
	var after_next: String = targets["after_next"]
	var is_smooth_entry: bool = bool(targets["is_smooth_entry"])

	var fid: String = fleet.fleet_id
	var stats: Dictionary = _get_fleet_stats(fleet)
	_planned_returns.erase(fid)
	_planned_reposition_buys.erase(fid)

	var raw_sub: Dictionary
	if (
		existing_intel is Dictionary
		and (existing_intel as Dictionary).has(port_id)
		and (existing_intel as Dictionary).has(next_stop)
		and (existing_intel as Dictionary).has(after_next)
	):
		raw_sub = existing_intel as Dictionary
	else:
		raw_sub = _fetch_liner_intel_subset(world_ctx, fleet, port_id, [next_stop, after_next], current_tick)

	if not raw_sub.has(port_id) or not raw_sub.has(next_stop):
		return false

	var sell_intel: Dictionary
	var future_buy_intel: Dictionary
	if _is_upgraded_mode(fleet):
		var reg: Fleet.FleetRegistry = world_ctx["fleet_registry"]
		var proj_res: Dictionary = TraderRoutePlanner.build_projected_intel_maps(
			reg.list_fleets(),
			raw_sub,
			fid,
			_config,
			_planned_returns,
			_planned_reposition_buys,
			fleet.owner_account_ref)
		sell_intel = proj_res["sell_intel"]
		future_buy_intel = proj_res["future_buy_intel"]
	else:
		sell_intel = raw_sub
		future_buy_intel = raw_sub

	var wcfg: Dictionary = world_ctx["config"]
	var per_good_sp: Variant = wcfg.get("per_good_cargo_spaces", null)
	var def_good_sp: Variant = wcfg.get("default_good_cargo_space", [1, 1])
	var per_good_micro: Dictionary = _get_per_good_spaces_micro(wcfg)
	var def_sp_micro: int = _round_space_micro(_parse_space_bf(def_good_sp))

	var leftovers: Dictionary = _leftover_snapshot(fleet)
	var screen_leftovers: Variant = _to_screen_leftovers(leftovers)
	var max_leftover_age: int = _max_leftover_age_ticks(leftovers, current_tick)

	var rem_space_bf: Array = fleet.remaining_cargo_space_big(per_good_sp, def_good_sp)
	var cap_bf: Array = BigFrac.from_int_frac(fleet.total_cargo_capacity)
	var rem_space_micro: int = BigFrac.floor_int(BigFrac.mul(rem_space_bf, BigFrac.from_int(TraderRoutePlanner.SCREEN_SPACE_SCALE)))
	var cap_space_micro: int = BigFrac.floor_int(BigFrac.mul(cap_bf, BigFrac.from_int(TraderRoutePlanner.SCREEN_SPACE_SCALE)))

	var ledger: Ledger = world_ctx["ledger"]
	var available_cash_raw: int = ledger.balance_of(fleet.owner_account_idx)
	var unlimited_cash: bool = ledger.trader_allow_negative_buy
	var stay: int = _score_stay_ticks(world_ctx)
	var tpd: int = int(wcfg["ticks_per_day"])
	var min_vt: int = int(wcfg["min_voyage_ticks"])
	var proj_ratio: Array = _config["voyage_consumption_projection_ratio"]
	var has_proj: bool = BigFrac.sign_of(proj_ratio) > 0
	var home_id: Variant = fleet.home_port_id
	var eff_speed: PackedInt64Array = _fleet_effective_speed(world_ctx, fleet)
	var sea_chart: SeaChart = world_ctx["sea_chart"]

	# 1. 優先檢驗現行環線下站 port_id -> next_stop
	var t_next: int = NO_TICK
	Int128Math.clear_error()
	var r_next_res: Dictionary = sea_chart.shortest_route(port_id, next_stop)
	Int128Math.clear_error()
	if r_next_res.get("ok", false):
		var vt_res: Dictionary = SeaChart.compute_voyage_ticks(r_next_res["route"]["total"], eff_speed, min_vt)
		if vt_res.get("ok", false):
			t_next = int(vt_res["value"])

	var lt_ext_next: int = 0
	var lt_fee_next_raw: int = 0
	if t_next > 0:
		var lt_pair: Array = _lighterage_penalty_for(world_ctx, fleet, next_stop)
		lt_ext_next = int(lt_pair[0])
		lt_fee_next_raw = int(lt_pair[1])

	if t_next > 0 and not _leftover_would_expire_en_route(max_leftover_age, t_next):
		var v_next_s: int = 0
		if has_proj:
			v_next_s = BigFrac.floor_int(BigFrac.mul(
				BigFrac.make_ints(t_next * TraderRoutePlanner.SCREEN_DAYS_SCALE, tpd), proj_ratio))
		var max_goods: int = _max_goods_per_dispatch_for_fleet(world_ctx, fleet)
		var scr_p: Dictionary = TraderRoutePlanner.fast_screen_route_int_direct(
			raw_sub[port_id],
			sell_intel[next_stop],
			rem_space_micro,
			available_cash_raw,
			unlimited_cash,
			per_good_micro,
			def_sp_micro,
			screen_leftovers,
			_config,
			v_next_s,
			true,
			max_goods)
		_quick_reject_skips += int(scr_p["quick_rejects"])
		if int(scr_p["est_net_profit_raw"]) - lt_fee_next_raw > 0:
			var prim_res: Dictionary = TraderRoutePlanner.plan_trade_route({
				"origin_intel": raw_sub[port_id],
				"dest_intel": sell_intel[next_stop],
				"travel_ticks": t_next,
				"remaining_cargo_space": rem_space_bf,
				"available_cash_raw": available_cash_raw,
				"unlimited_cash": unlimited_cash,
				"per_good_spaces": per_good_sp,
				"default_good_cargo_space": def_good_sp,
				"leftover_goods": null if leftovers.is_empty() else leftovers,
				"config": _config,
				"port_min_stay_ticks": stay,
				"ticks_per_day": tpd,
				"dest_lighterage_extra_ticks": lt_ext_next,
				"dest_lighterage_fee_raw": lt_fee_next_raw,
				"max_goods_per_dispatch": max_goods,
			})
			if prim_res.get("ok", false):
				var pplan: Dictionary = prim_res["plan"]
				if bool(pplan["qualifies"]):
					var is_prev: bool = false
					if home_id != null and next_stop == String(home_id):
						var v_days: Array = BigFrac.mul(BigFrac.make_ints(t_next, tpd), proj_ratio) if has_proj else BigFrac.zero()
						var gset: Dictionary = {}
						for pair in (pplan["buy_quantities"] as Array):
							gset[String(pair[0])] = true
						for pair in (pplan["dest_leftover_sold"] as Array):
							gset[String(pair[0])] = true
						var prio_res: Dictionary = _home_port_priority_multiplier(
							sell_intel[next_stop], gset.keys(), v_days, BigFrac.make_ints(t_next, tpd))
						is_prev = bool(prio_res["was_preventive"])
					if _execute_outbound_plan(world_ctx, fleet, port_id, current_tick, pplan, all_events, false, false, is_prev):
						_reset_liner_failure(fid)
						_liner_trade_dispatches += 1
						stats["liner_trade_dispatches"] = int(stats["liner_trade_dispatches"]) + 1
						return true

	# 2. 合法空跑補貨／拉糧：船艙潔淨無餘貨時，評估 port_id ->(空) next_stop ->(滿) after_next
	if (
		leftovers.is_empty()
		and t_next > 0
		and after_next != next_stop
		and future_buy_intel.has(next_stop)
		and sell_intel.has(after_next)
	):
		var t_na: int = NO_TICK
		Int128Math.clear_error()
		var r_na_res: Dictionary = sea_chart.shortest_route(next_stop, after_next)
		Int128Math.clear_error()
		if r_na_res.get("ok", false):
			var vt_na: Dictionary = SeaChart.compute_voyage_ticks(r_na_res["route"]["total"], eff_speed, min_vt)
			if vt_na.get("ok", false):
				t_na = int(vt_na["value"])
		if t_na > 0:
			var lt_after: Array = _lighterage_penalty_for(world_ctx, fleet, after_next)
			var lt_ext_after: int = int(lt_after[0])
			var lt_fee_after_raw: int = int(lt_after[1])
			var proj_ticks_na: int = t_next + stay + lt_ext_next + t_na
			var v_na_s: int = 0
			if has_proj:
				v_na_s = BigFrac.floor_int(BigFrac.mul(
					BigFrac.make_ints(proj_ticks_na * TraderRoutePlanner.SCREEN_DAYS_SCALE, tpd), proj_ratio))
			var cash_after_lt: int = maxi(0, available_cash_raw - lt_fee_next_raw)
			var scr_na: Dictionary = TraderRoutePlanner.fast_screen_route_int({
				"origin_intel": future_buy_intel[next_stop],
				"dest_intel": sell_intel[after_next],
				"remaining_space_micro": cap_space_micro,
				"available_cash_raw": cash_after_lt,
				"unlimited_cash": unlimited_cash,
				"per_good_spaces_micro": per_good_micro,
				"default_space_micro": def_sp_micro,
				"leftover_goods": null,
				"config": _config,
				"voyage_days_scaled": v_na_s,
				"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
			})
			_quick_reject_skips += int(scr_na["quick_rejects"])
			if int(scr_na["est_net_profit_raw"]) - lt_fee_next_raw - lt_fee_after_raw > 0:
				var na_res: Dictionary = TraderRoutePlanner.plan_trade_route({
					"origin_intel": future_buy_intel[next_stop],
					"dest_intel": sell_intel[after_next],
					"travel_ticks": t_na,
					"remaining_cargo_space": cap_bf,
					"available_cash_raw": cash_after_lt,
					"unlimited_cash": unlimited_cash,
					"per_good_spaces": per_good_sp,
					"default_good_cargo_space": def_good_sp,
					"leftover_goods": null,
					"config": _config,
					"port_min_stay_ticks": stay,
					"ticks_per_day": tpd,
					"projection_ticks": proj_ticks_na,
					"dest_lighterage_extra_ticks": lt_ext_after,
					"dest_lighterage_fee_raw": lt_fee_after_raw,
					"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
				})
				if na_res.get("ok", false):
					var nplan: Dictionary = na_res["plan"]
					var buys_arr: Array = nplan["buy_quantities"]
					if (
						bool(nplan["qualifies"])
						and not buys_arr.is_empty()
						and (int(nplan["expected_net_profit_raw"]) - lt_fee_next_raw - lt_fee_after_raw) > 0
					):
						var buys_dict: Dictionary = {}
						var buys_gids: Array = []
						for pair in buys_arr:
							buys_dict[String(pair[0])] = int(pair[1])
							buys_gids.append(String(pair[0]))
						if home_id != null and after_next == String(home_id):
							_planned_returns[fid] = [String(home_id), next_stop, buys_dict]
						elif BigFrac.sign_of(_config["reposition_origin_reservation_ratio"]) > 0:
							_planned_reposition_buys[fid] = [after_next, next_stop, buys_dict]
						var is_prev_repo: bool = false
						if home_id != null and after_next == String(home_id):
							var v_days_na: Array = BigFrac.mul(BigFrac.make_ints(proj_ticks_na, tpd), proj_ratio) if has_proj else BigFrac.zero()
							var prio_na: Dictionary = _home_port_priority_multiplier(
								sell_intel[after_next], buys_gids, v_days_na, BigFrac.make_ints(proj_ticks_na, tpd))
							is_prev_repo = bool(prio_na["was_preventive"])
						_reset_liner_failure(fid)
						_liner_empty_reposition_dispatches += 1
						stats["liner_empty_reposition_dispatches"] = int(stats["liner_empty_reposition_dispatches"]) + 1
						_depart_fleet_tracked(world_ctx, fleet, next_stop, current_tick, DISPATCH_REPOSITION, false, 0, false, is_prev_repo)
						return true

	# 3. 3 港環線允許跳站減損：若 P_i -> P_{i+1} 連空跑亦無利，改測 P_i -> P_{i+2}
	if (
		(mandate["loop_ports"] as Array).size() >= MIN_SKIP_STOP_LOOP_PORTS
		and not is_smooth_entry
		and after_next != port_id
		and after_next != next_stop
		and sell_intel.has(after_next)
	):
		var t_skip: int = NO_TICK
		Int128Math.clear_error()
		var r_skip_res: Dictionary = sea_chart.shortest_route(port_id, after_next)
		Int128Math.clear_error()
		if r_skip_res.get("ok", false):
			var vt_skip: Dictionary = SeaChart.compute_voyage_ticks(r_skip_res["route"]["total"], eff_speed, min_vt)
			if vt_skip.get("ok", false):
				t_skip = int(vt_skip["value"])
		if t_skip > 0 and not _leftover_would_expire_en_route(max_leftover_age, t_skip):
			var lt_skip: Array = _lighterage_penalty_for(world_ctx, fleet, after_next)
			var lt_ext_skip: int = int(lt_skip[0])
			var lt_fee_skip_raw: int = int(lt_skip[1])
			var v_skip_s: int = 0
			if has_proj:
				v_skip_s = BigFrac.floor_int(BigFrac.mul(
					BigFrac.make_ints(t_skip * TraderRoutePlanner.SCREEN_DAYS_SCALE, tpd), proj_ratio))
			var scr_s: Dictionary = TraderRoutePlanner.fast_screen_route_int({
				"origin_intel": raw_sub[port_id],
				"dest_intel": sell_intel[after_next],
				"remaining_space_micro": rem_space_micro,
				"available_cash_raw": available_cash_raw,
				"unlimited_cash": unlimited_cash,
				"per_good_spaces_micro": per_good_micro,
				"default_space_micro": def_sp_micro,
				"leftover_goods": screen_leftovers,
				"config": _config,
				"voyage_days_scaled": v_skip_s,
				"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
			})
			_quick_reject_skips += int(scr_s["quick_rejects"])
			if int(scr_s["est_net_profit_raw"]) - lt_fee_skip_raw > 0:
				var skip_res: Dictionary = TraderRoutePlanner.plan_trade_route({
					"origin_intel": raw_sub[port_id],
					"dest_intel": sell_intel[after_next],
					"travel_ticks": t_skip,
					"remaining_cargo_space": rem_space_bf,
					"available_cash_raw": available_cash_raw,
					"unlimited_cash": unlimited_cash,
					"per_good_spaces": per_good_sp,
					"default_good_cargo_space": def_good_sp,
					"leftover_goods": null if leftovers.is_empty() else leftovers,
					"config": _config,
					"port_min_stay_ticks": stay,
					"ticks_per_day": tpd,
					"dest_lighterage_extra_ticks": lt_ext_skip,
					"dest_lighterage_fee_raw": lt_fee_skip_raw,
					"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
				})
				if skip_res.get("ok", false):
					var splan: Dictionary = skip_res["plan"]
					if bool(splan["qualifies"]):
						var is_prev_skip: bool = false
						if home_id != null and after_next == String(home_id):
							var v_days_s: Array = BigFrac.mul(BigFrac.make_ints(t_skip, tpd), proj_ratio) if has_proj else BigFrac.zero()
							var gs_set: Dictionary = {}
							for pair in (splan["buy_quantities"] as Array):
								gs_set[String(pair[0])] = true
							for pair in (splan["dest_leftover_sold"] as Array):
								gs_set[String(pair[0])] = true
							var prio_s: Dictionary = _home_port_priority_multiplier(
								sell_intel[after_next], gs_set.keys(), v_days_s, BigFrac.make_ints(t_skip, tpd))
							is_prev_skip = bool(prio_s["was_preventive"])
						if _execute_outbound_plan(world_ctx, fleet, port_id, current_tick, splan, all_events, false, false, is_prev_skip):
							_reset_liner_failure(fid)
							_liner_trade_dispatches += 1
							stats["liner_trade_dispatches"] = int(stats["liner_trade_dispatches"]) + 1
							_liner_skip_stop_dispatches += 1
							stats["liner_skip_stop_dispatches"] = int(stats["liner_skip_stop_dispatches"]) + 1
							return true

	return false


func _record_liner_failure_and_maybe_replan(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		current_tick: int) -> Dictionary:
	if not _advisor_enabled():
		return {"replanned": false, "wake_tick": null}
	var adv: Dictionary = _advisor_config
	if not bool(adv["enable_liner_circuit_breaker"]):
		return {"replanned": false, "wake_tick": null}
	var fid: String = fleet.fleet_id
	var delay_ticks: int = int(adv["broken_loop_replan_delay_ticks"])
	var dock_anchor_tick: int = maxi(fleet.arrived_tick, fleet.repair_complete_tick)
	var elapsed_stay: int = current_tick - dock_anchor_tick
	if elapsed_stay < delay_ticks:
		var wake_tick: int = mini(current_tick + _effective_idle_recheck_ticks(), dock_anchor_tick + delay_ticks)
		return {"replanned": false, "wake_tick": wake_tick}

	var min_step: int = maxi(_effective_idle_recheck_ticks(), delay_ticks)
	var should_increment: bool = false
	if not _liner_last_fail_mark.has(fid):
		should_increment = true
	else:
		var prev_mark: Array = _liner_last_fail_mark[fid]
		if (
			String(prev_mark[0]) != port_id
			or int(prev_mark[1]) != dock_anchor_tick
			or (current_tick - int(prev_mark[2])) >= min_step
		):
			should_increment = true
	if should_increment:
		_liner_unprofitable_streak[fid] = int(_liner_unprofitable_streak.get(fid, 0)) + 1
		_liner_last_fail_mark[fid] = [port_id, dock_anchor_tick, current_tick]

	var streak: int = int(_liner_unprofitable_streak.get(fid, 0))
	if streak < int(adv["broken_consecutive_unprofitable_legs"]):
		return {"replanned": false, "wake_tick": null}

	var owner_id: String = String(fleet.owner_account_ref[Fleet.ACCT_ENTITY_POS])
	var tpd: int = int((world_ctx["config"] as Dictionary)["ticks_per_day"])
	var cooldown_ticks: int = int(adv["emergency_replan_cooldown_days"]) * tpd
	if _last_emergency_replan_tick.has(owner_id):
		if (current_tick - int(_last_emergency_replan_tick[owner_id])) < cooldown_ticks:
			return {"replanned": false, "wake_tick": null}

	if not _broken_liner_fleets.has(owner_id):
		_broken_liner_fleets[owner_id] = {}
	(_broken_liner_fleets[owner_id] as Dictionary)[fid] = true
	_last_emergency_replan_tick[owner_id] = current_tick
	var em_shared_ctx: Variant = null
	if not _advisor_memo.is_empty():
		em_shared_ctx = {
			"snap_cache": {},
			"profile_cache": _advisor_memo["profile_cache"],
			"shared_leg_cands": _advisor_memo["shared_leg_cands"],
			"shared_orig_cost": _advisor_memo["shared_orig_cost"],
			"shared_dest_meta": _advisor_memo["shared_dest_meta"],
			"shared_dest_proj": _advisor_memo["shared_dest_proj"],
			"sea_dists": _get_sea_distances_by_pair(world_ctx),
			"shallow_set": {},
			"lt_extra_stay": 0,
			"lt_fee_per_cap": BigFrac.zero(),
		}
		var lt_v_em: Variant = world_ctx.get("harbor_lighterage_manager", null)
		if lt_v_em != null:
			var lt_em: HarborLighterage = lt_v_em
			if lt_em.is_enabled():
				var sh_em: Dictionary = {}
				for sp_em in lt_em.shallow_port_ids():
					sh_em[String(sp_em)] = true
				(em_shared_ctx as Dictionary)["shallow_set"] = sh_em
				(em_shared_ctx as Dictionary)["lt_extra_stay"] = int(lt_em._config["extra_stay_ticks"])
				(em_shared_ctx as Dictionary)["lt_fee_per_cap"] = BigFrac.from_int_frac(lt_em._config["fee_per_deep_cargo_capacity"])
	_review_single_owner_mandates(world_ctx, owner_id, current_tick, null, em_shared_ctx)
	_liner_circuit_breaker_triggers += 1
	var stats: Dictionary = _get_fleet_stats(fleet)
	stats["liner_circuit_breaker_triggers"] = int(stats["liner_circuit_breaker_triggers"]) + 1
	return {"replanned": true, "wake_tick": null}


func _record_stop_loss_local_liquidation(
		fleet: Fleet.FleetInstance,
		stats: Dictionary,
		sold_qty_raw: int) -> void:
	_stop_loss_local_liquidations += 1
	stats["stop_loss_local_liquidations"] = int(stats["stop_loss_local_liquidations"]) + 1
	_stop_loss_local_sold_qty_raw += sold_qty_raw
	stats["stop_loss_local_sold_qty_raw"] = int(stats["stop_loss_local_sold_qty_raw"]) + sold_qty_raw
	if _active_liner_mandate(fleet.fleet_id) != null:
		_liner_stop_loss_local_liquidations += 1
		stats["liner_stop_loss_local_liquidations"] = int(stats["liner_stop_loss_local_liquidations"]) + 1
		_liner_stop_loss_local_sold_qty_raw += sold_qty_raw
		stats["liner_stop_loss_local_sold_qty_raw"] = int(stats["liner_stop_loss_local_sold_qty_raw"]) + sold_qty_raw
	elif _advisor_enabled():
		_roamer_stop_loss_local_liquidations += 1
		stats["roamer_stop_loss_local_liquidations"] = int(stats["roamer_stop_loss_local_liquidations"]) + 1
		_roamer_stop_loss_local_sold_qty_raw += sold_qty_raw
		stats["roamer_stop_loss_local_sold_qty_raw"] = int(stats["roamer_stop_loss_local_sold_qty_raw"]) + sold_qty_raw


# ---------------------------------------------------------------- 帳本游標增量掃描、擴編護欄與造船（L4674-L5227）

func _accumulate_operating_net_from_ledger(world_ctx: Dictionary) -> bool:
	var ledger: Ledger = world_ctx["ledger"]
	var total_seq: int = ledger.total_entry_count()
	if _exp_ledger_cursor >= total_seq:
		return true
	Int128Math.clear_error()
	var start_local: int = ledger.entries_since(_exp_ledger_cursor)
	if start_local < 0 or Int128Math.last_error != "":
		return false
	var n_local: int = ledger.local_entry_count()
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var pending: Dictionary = _pending_review_operating_net_raw
	for idx in range(start_local, n_local):
		var e: Array = ledger.entry_at(idx)
		var cat: int = int(e[2])
		var from_idx: int = int(e[3])
		var to_idx: int = int(e[4])
		var amt: int = int(e[5])
		if cat == Ledger.MoneyFlowCategory.MARKET_TRADE:
			if ledger.account_type_of(to_idx) == Ledger.AccountType.TRADER:
				var tk: String = "%s%s%s" % [trader_type, ACCOUNT_ENTITY_SEP, ledger.account_entity_of(to_idx)]
				pending[tk] = int(pending.get(tk, 0)) + amt
			if ledger.account_type_of(from_idx) == Ledger.AccountType.TRADER:
				var fk: String = "%s%s%s" % [trader_type, ACCOUNT_ENTITY_SEP, ledger.account_entity_of(from_idx)]
				pending[fk] = int(pending.get(fk, 0)) - amt
		elif (
			cat == Ledger.MoneyFlowCategory.TRADE_TAX
			or cat == Ledger.MoneyFlowCategory.CREW_WAGE
			or cat == Ledger.MoneyFlowCategory.SHIP_REPAIR
			or cat == Ledger.MoneyFlowCategory.HARBOR_LIGHTERAGE
		):
			if ledger.account_type_of(from_idx) == Ledger.AccountType.TRADER:
				var fk2: String = "%s%s%s" % [trader_type, ACCOUNT_ENTITY_SEP, ledger.account_entity_of(from_idx)]
				pending[fk2] = int(pending.get(fk2, 0)) - amt
	_exp_ledger_cursor = total_seq
	return true


func _advance_recent_operating_net_by_trader(world_ctx: Dictionary) -> Dictionary:
	if not _accumulate_operating_net_from_ledger(world_ctx):
		return {}
	var net_by_trader: Dictionary = _pending_review_operating_net_raw.duplicate()
	_pending_review_operating_net_raw.clear()
	return net_by_trader


static func _expansion_rank_less(a: Array, b: Array) -> bool:
	var cmp_l: int = BigFrac.cmp(a[0], b[0])
	if cmp_l != 0:
		return cmp_l > 0
	if int(a[1]) != int(b[1]):
		return int(a[1]) > int(b[1])
	return (a[2] as Fleet.FleetInstance).fleet_id < (b[2] as Fleet.FleetInstance).fleet_id


func review_fleet_expansions(world_ctx: Dictionary, day_index: int) -> Dictionary:
	var exp_v: Variant = _config.get("fleet_expansion", null)
	if exp_v == null or not bool((exp_v as Dictionary)["enabled"]):
		return {"ok": true, "added_now": 0, "accounting_events": [], "shipbuilding_consumed_delta": {}}
	var exp_cfg: Dictionary = exp_v
	if not _accumulate_operating_net_from_ledger(world_ctx):
		return {"ok": false, "error": Int128Math.take_error(), "added_now": 0, "accounting_events": [], "shipbuilding_consumed_delta": {}}
	if day_index < FIRST_DAY_INDEX or (day_index % int(exp_cfg["review_interval_days"])) != 0:
		return {"ok": true, "added_now": 0, "accounting_events": [], "shipbuilding_consumed_delta": {}}

	_last_review_operating_net_raw = _advance_recent_operating_net_by_trader(world_ctx)
	_pending_ship_expansion.clear()
	_pending_expansion_approved_day.clear()

	var sbm_v: Variant = world_ctx.get("shipbuilding_manager", null)
	var use_sb: bool = sbm_v != null and (sbm_v as Shipbuilding).enabled()
	var sbm: Shipbuilding = sbm_v if use_sb else null

	var reg: Fleet.FleetRegistry = world_ctx["fleet_registry"]
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var max_ships_per_fleet: int = int(exp_cfg["max_ships_per_fleet"])
	var min_trips: int = int(exp_cfg["min_trips_since_last_expansion"])
	var min_load: Array = exp_cfg["min_recent_trade_load_ratio"]

	var excl: Dictionary = world_ctx.get("official_staple_trader_ids_map", {}) as Dictionary
	var candidates_by_owner: Dictionary = {}
	var owner_ref_by_key: Dictionary = {}
	for fl_v in reg.list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl.owner_account_ref[Fleet.ACCT_TYPE_POS] != trader_type:
			continue
		if excl.has(String(fl.owner_account_ref[Fleet.ACCT_ENTITY_POS])):
			continue
		var first_st: Dictionary = fl.ships[0]["ship_type"]
		if not bool(first_st["is_ai_trade_ship"]):
			continue
		var fid: String = fl.fleet_id
		if fl.ships.size() >= max_ships_per_fleet:
			_exp_window_trade_dispatches.erase(fid)
			_exp_window_trade_load_sum.erase(fid)
			continue
		if use_sb:
			var sb_cfg: Dictionary = sbm.config()
			var open_fl: int = sbm.open_orders_for_fleet_count(fid)
			if open_fl >= int(sb_cfg["max_concurrent_orders_per_fleet"]) or (fl.ships.size() + open_fl) >= max_ships_per_fleet:
				continue
		var w_dep: int = int(_exp_window_trade_dispatches.get(fid, 0))
		if w_dep < min_trips:
			continue
		_exp_window_trade_dispatches.erase(fid)
		var w_load: Array = _exp_window_trade_load_sum.get(fid, BigFrac.zero())
		_exp_window_trade_load_sum.erase(fid)
		if w_dep <= 0:
			continue
		var avg_load: Array = BigFrac.div(w_load, BigFrac.from_int(w_dep))
		if BigFrac.cmp(avg_load, min_load) < 0:
			continue
		var okey: String = _owner_key_from_ref(fl.owner_account_ref)
		owner_ref_by_key[okey] = fl.owner_account_ref
		if not candidates_by_owner.has(okey):
			candidates_by_owner[okey] = []
		(candidates_by_owner[okey] as Array).append([avg_load, w_dep, fl])

	var added_now: int = 0
	var all_events: Array = []
	var owner_keys: Array = candidates_by_owner.keys()
	owner_keys.sort()
	var current_tick: int = int(world_ctx["current_tick"])
	var req_pos_profit: bool = bool(exp_cfg["require_positive_recent_operating_profit"])
	var max_per_review: int = int(exp_cfg["max_new_ships_per_trader_per_review"])

	for okey in owner_keys:
		if req_pos_profit and int(_last_review_operating_net_raw.get(okey, 0)) <= 0:
			continue
		var slot_budget: int = max_per_review
		if use_sb:
			var sb_cfg2: Dictionary = sbm.config()
			var max_tr: int = int(sb_cfg2["max_concurrent_orders_per_trader"])
			var open_owner: int = sbm.open_orders_for_owner_count(owner_ref_by_key[okey])
			if open_owner >= max_tr:
				continue
			slot_budget = mini(slot_budget, max_tr - open_owner)
		var ranked: Array = candidates_by_owner[okey]
		ranked.sort_custom(_expansion_rank_less)
		var take_cnt: int = mini(slot_budget, ranked.size())
		for i in range(take_cnt):
			var fl: Fleet.FleetInstance = ranked[i][2]
			_pending_ship_expansion[fl.fleet_id] = true
			_pending_expansion_approved_day[fl.fleet_id] = day_index
			if fl.status == Fleet.STATUS_DOCKED:
				if use_sb and fl.is_repairing(current_tick):
					continue
				var exec_r: Dictionary = _try_execute_pending_ship_expansion(world_ctx, fl, day_index)
				all_events.append_array(exec_r.get("accounting_events", []))
				if bool(exec_r.get("executed", false)):
					added_now += 1

	_accumulate_operating_net_from_ledger(world_ctx)
	return {
		"ok": true,
		"added_now": added_now,
		"accounting_events": all_events,
		"shipbuilding_consumed_delta": {},
	}


func _can_afford_shipbuilding_order(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		cost_raw: int) -> bool:
	var exp_v: Variant = _config.get("fleet_expansion", null)
	if exp_v == null or not bool((exp_v as Dictionary)["enabled"]) or cost_raw <= 0:
		return false
	var exp_cfg: Dictionary = exp_v
	var ledger: Ledger = world_ctx["ledger"]
	var money_scale: int = int((world_ctx["config"] as Dictionary)["money_scale"])
	var cur_bal: int = ledger.balance_of(fleet.owner_account_idx)
	var remaining_raw: int = cur_bal - cost_raw
	if remaining_raw < 0:
		return false

	var init_bal: int = ledger.initial_balance_of(fleet.owner_account_idx)
	var req_ret: bool = bool(exp_cfg["require_retained_earnings_only"])
	if req_ret and remaining_raw < init_bal:
		return false

	var okey: String = _owner_key_from_ref(fleet.owner_account_ref)
	if bool(exp_cfg["require_positive_recent_operating_profit"]) and int(_last_review_operating_net_raw.get(okey, 0)) <= 0:
		return false

	var sbm_v: Variant = world_ctx.get("shipbuilding_manager", null)
	var open_owner_orders: int = 0
	if sbm_v != null and (sbm_v as Shipbuilding).enabled():
		open_owner_orders = (sbm_v as Shipbuilding).open_orders_for_owner_count(fleet.owner_account_ref)

	var reg: Fleet.FleetRegistry = world_ctx["fleet_registry"]
	var existing_ships: int = 0
	for fl_v in reg.list_fleets():
		var ofl: Fleet.FleetInstance = fl_v
		if _owner_key_from_ref(ofl.owner_account_ref) == okey:
			existing_ships += ofl.ships.size()
	var owner_total_ships: int = existing_ships + open_owner_orders

	var init_bal_bf: Array = BigFrac.make_ints(init_bal, money_scale)
	var cash_res_bf: Array = exp_cfg["cash_reserve_after_purchase"]
	var reserve_base_bf: Array = BigFrac.max_val(cash_res_bf, init_bal_bf) if req_ret else cash_res_bf
	var wc_bf: Array = BigFrac.mul(exp_cfg["working_capital_per_existing_ship"], BigFrac.from_int(owner_total_ships))
	var required_reserve_bf: Array = BigFrac.add(reserve_base_bf, wc_bf)
	var reserve_raw: int = Pricing.big_frac_to_money_raw(required_reserve_bf, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
	return remaining_raw >= reserve_raw


func _try_execute_pending_shipbuilding_order(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		round_index: int,
		sbm: Shipbuilding) -> Dictionary:
	var fid: String = fleet.fleet_id
	if not _pending_ship_expansion.has(fid):
		return {"executed": false, "accounting_events": []}
	var exp_v: Variant = _config.get("fleet_expansion", null)
	if exp_v == null or not bool((exp_v as Dictionary)["enabled"]):
		_pending_ship_expansion.erase(fid)
		_pending_expansion_approved_day.erase(fid)
		return {"executed": false, "accounting_events": []}
	var exp_cfg: Dictionary = exp_v

	var primary_st: Dictionary = fleet.ships[0]["ship_type"]
	var sb_cfg: Dictionary = sbm.config()
	var open_fl: int = sbm.open_orders_for_fleet_count(fid)
	var open_owner: int = sbm.open_orders_for_owner_count(fleet.owner_account_ref)
	if (
		not bool(primary_st["is_ai_trade_ship"])
		or (fleet.ships.size() + open_fl) >= int(exp_cfg["max_ships_per_fleet"])
		or open_fl >= int(sb_cfg["max_concurrent_orders_per_fleet"])
		or open_owner >= int(sb_cfg["max_concurrent_orders_per_trader"])
	):
		_pending_ship_expansion.erase(fid)
		_pending_expansion_approved_day.erase(fid)
		return {"executed": false, "accounting_events": []}

	var current_tick: int = int(world_ctx["current_tick"])
	if fleet.status != Fleet.STATUS_DOCKED or fleet.current_port_id == null or fleet.is_repairing(current_tick):
		return {"executed": false, "accounting_events": []}

	var port_id: String = String(fleet.current_port_id)
	if Array(sbm.list_port_ids()).find(port_id) < 0:
		return {"executed": false, "accounting_events": []}
	var depth: String = _resolve_harbor_depth(world_ctx, port_id)
	var st_id: String = String(primary_st["ship_type_id"])
	var elig_r: Dictionary = sbm.check_eligibility(port_id, st_id, depth)
	if not bool(elig_r.get("eligible", false)) or not sbm.has_free_order_slot(port_id):
		return {"executed": false, "accounting_events": []}

	var approved_day: int = int(_pending_expansion_approved_day.get(fid, round_index))
	var wait_days: int = maxi(0, round_index - approved_day)
	var seek_days: int = int(sb_cfg["order_seek_redirect_days"])
	var liner_m: Variant = _active_liner_mandate(fid)
	if liner_m != null:
		var lm: Dictionary = liner_m
		var eligible_loop_ports: Array = []
		var sbm_ports: Array = Array(sbm.list_port_ids())
		for lp_v in (lm["loop_ports"] as Array):
			var lp: String = String(lp_v)
			if sbm_ports.find(lp) < 0:
				continue
			var lp_depth: String = _resolve_harbor_depth(world_ctx, lp)
			var lp_elig: Dictionary = sbm.check_eligibility(lp, st_id, lp_depth)
			if bool(lp_elig.get("eligible", false)):
				eligible_loop_ports.append(lp)
		if not eligible_loop_ports.is_empty():
			if eligible_loop_ports.find(port_id) < 0 and wait_days < seek_days:
				return {"executed": false, "accounting_events": []}
			var home_v: Variant = fleet.home_port_id
			if home_v != null:
				var home_s: String = String(home_v)
				if (
					eligible_loop_ports.find(home_s) >= 0
					and port_id != home_s
					and sbm.has_free_order_slot(home_s)
					and wait_days < maxi(MIN_SEEK_WAIT_DAYS, seek_days / SEEK_HOME_WAIT_DIVISOR)
				):
					return {"executed": false, "accounting_events": []}

	var quote: Dictionary = sbm.quote_order(port_id, st_id, depth)
	if quote.is_empty():
		return {"executed": false, "accounting_events": []}
	var prepaid_raw: int = int(quote["prepaid_price_raw"])
	if not _can_afford_shipbuilding_order(world_ctx, fleet, prepaid_raw):
		return {"executed": false, "accounting_events": []}

	var place_res: Dictionary = sbm.place_order(
		world_ctx,
		port_id,
		fleet.owner_account_ref,
		st_id,
		fid,
		approved_day,
		true,
		int(exp_cfg["max_ships_per_fleet"]))
	if not bool(place_res.get("ok", false)):
		return {"executed": false, "accounting_events": []}

	var ord_dict: Dictionary = place_res["order"]
	var order_paid_raw: int = int(ord_dict["prepaid_price_raw"])
	_pending_ship_expansion.erase(fid)
	_pending_expansion_approved_day.erase(fid)
	_exp_window_trade_dispatches[fid] = 0
	_exp_window_trade_load_sum[fid] = BigFrac.zero()

	var stats: Dictionary = _get_fleet_stats(fleet)
	stats["ship_purchase_spend_raw"] = int(stats["ship_purchase_spend_raw"]) + order_paid_raw
	_ship_purchase_spend_raw += order_paid_raw
	return {
		"executed": true,
		"accounting_events": place_res.get("accounting_events", []),
	}


func _max_goods_per_dispatch_for_fleet(world_ctx: Dictionary, fleet: Fleet.FleetInstance) -> int:
	## 回傳民商自由跑商船隊之單艙最多混載貨種數；官督漕船、固定班輪與非宿敵一律回傳 0（不限）。
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	if String(fleet.owner_account_ref[Fleet.ACCT_TYPE_POS]) != trader_type:
		return 0
	var oid: String = String(fleet.owner_account_ref[Fleet.ACCT_ENTITY_POS])
	var excl: Dictionary = world_ctx.get("official_staple_trader_ids_map", {}) as Dictionary
	if excl.has(oid):
		return 0
	var w_ref: Variant = world_ctx.get("world_ref", null)
	var has_auto_cb: Variant = world_ctx.get("has_active_auto_route", null)
	if w_ref != null and (w_ref is Object) and (w_ref as Object).has_method("has_active_auto_route"):
		if bool((w_ref as Object).call("has_active_auto_route", fleet)):
			return 0
	elif has_auto_cb is Callable and (has_auto_cb as Callable).is_valid():
		if bool((has_auto_cb as Callable).call(fleet)):
			return 0
	if w_ref != null and (w_ref is Object):
		var w_obj: Object = w_ref as Object
		var rfe: Variant = w_obj.call("rival_fleet_evolver") if w_obj.has_method("rival_fleet_evolver") else null
		var rdir: Variant = w_obj.call("rival_tycoon_director") if w_obj.has_method("rival_tycoon_director") else null
		var is_rival: bool = false
		if rfe != null and (rfe is Object) and (rfe as Object).has_method("active_rival_ids"):
			for rid in (rfe as Object).call("active_rival_ids"):
				if String(rid) == oid:
					is_rival = true
					break
		if not is_rival and rdir != null and (rdir is Object) and (rdir as Object).has_method("active_rival_ids"):
			for rid2 in (rdir as Object).call("active_rival_ids"):
				if String(rid2) == oid:
					is_rival = true
					break
		if not is_rival:
			return 0
		if rfe != null and (rfe is Object) and (rfe as Object).has_method("get_max_goods_per_dispatch"):
			return maxi(0, int((rfe as Object).call("get_max_goods_per_dispatch")))
		if rdir != null and (rdir is Object) and (rdir as Object).has_method("get_max_goods_per_dispatch"):
			return maxi(0, int((rdir as Object).call("get_max_goods_per_dispatch")))
	return 0


func _try_redirect_fleet_to_port(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		dest_port_id: String,
		current_tick: int,
		all_events: Array,
		existing_intel: Variant = null) -> bool:
	if dest_port_id == port_id:
		return false
	var sea_chart: SeaChart = world_ctx["sea_chart"]
	Int128Math.clear_error()
	var rt_res: Dictionary = sea_chart.shortest_route(port_id, dest_port_id)
	Int128Math.clear_error()
	if not rt_res.get("ok", false):
		return false

	var wcfg: Dictionary = world_ctx["config"]
	var eff_speed: PackedInt64Array = _fleet_effective_speed(world_ctx, fleet)
	var vt_res: Dictionary = SeaChart.compute_voyage_ticks(rt_res["route"]["total"], eff_speed, int(wcfg["min_voyage_ticks"]))
	if not vt_res.get("ok", false):
		return false
	var travel_ticks: int = int(vt_res["value"])

	var leftovers: Dictionary = _leftover_snapshot(fleet)
	var max_age: int = _max_leftover_age_ticks(leftovers, current_tick)
	if _leftover_would_expire_en_route(max_age, travel_ticks):
		return false

	if bool(_config["allow_reposition_piggyback_cargo"]):
		var raw_sub: Dictionary
		if existing_intel is Dictionary and (existing_intel as Dictionary).has(port_id) and (existing_intel as Dictionary).has(dest_port_id):
			raw_sub = existing_intel as Dictionary
		else:
			raw_sub = _fetch_liner_intel_subset(world_ctx, fleet, port_id, [dest_port_id], current_tick)

		if raw_sub.has(port_id) and raw_sub.has(dest_port_id):
			var sell_intel: Dictionary = raw_sub
			if _is_upgraded_mode(fleet):
				var reg: Fleet.FleetRegistry = world_ctx["fleet_registry"]
				sell_intel = TraderRoutePlanner.build_projected_intel_maps(
					reg.list_fleets(), raw_sub, fleet.fleet_id, _config,
					_planned_returns, _planned_reposition_buys, fleet.owner_account_ref)["sell_intel"]
			var lt_pair: Array = _lighterage_penalty_for(world_ctx, fleet, dest_port_id)
			var per_good_sp: Variant = wcfg.get("per_good_cargo_spaces", null)
			var def_good_sp: Variant = wcfg.get("default_good_cargo_space", [1, 1])
			var ledger: Ledger = world_ctx["ledger"]
			var plan_res: Dictionary = TraderRoutePlanner.plan_trade_route({
				"origin_intel": raw_sub[port_id],
				"dest_intel": sell_intel[dest_port_id],
				"travel_ticks": travel_ticks,
				"remaining_cargo_space": fleet.remaining_cargo_space_big(per_good_sp, def_good_sp),
				"available_cash_raw": ledger.balance_of(fleet.owner_account_idx),
				"unlimited_cash": ledger.trader_allow_negative_buy,
				"per_good_spaces": per_good_sp,
				"default_good_cargo_space": def_good_sp,
				"leftover_goods": null if leftovers.is_empty() else leftovers,
				"config": _config,
				"port_min_stay_ticks": _score_stay_ticks(world_ctx),
				"ticks_per_day": int(wcfg["ticks_per_day"]),
				"dest_lighterage_extra_ticks": int(lt_pair[0]),
				"dest_lighterage_fee_raw": int(lt_pair[1]),
				"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
			})
			if plan_res.get("ok", false):
				var pplan: Dictionary = plan_res["plan"]
				if (
					bool(pplan["qualifies"])
					and (not (pplan["buy_quantities"] as Array).is_empty() or not (pplan["dest_leftover_sold"] as Array).is_empty())
					and int(pplan["expected_net_profit_raw"]) > 0
					and _execute_outbound_plan(world_ctx, fleet, port_id, current_tick, pplan, all_events, true, false, false)
				):
					return true

	_depart_fleet_tracked(world_ctx, fleet, dest_port_id, current_tick, DISPATCH_REPOSITION)
	return true


func _try_execute_pending_ship_expansion(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		round_index: int) -> Dictionary:
	var sbm_v: Variant = world_ctx.get("shipbuilding_manager", null)
	if sbm_v != null and (sbm_v as Shipbuilding).enabled():
		return _try_execute_pending_shipbuilding_order(world_ctx, fleet, round_index, sbm_v as Shipbuilding)

	var fid: String = fleet.fleet_id
	if not _pending_ship_expansion.has(fid):
		return {"executed": false, "accounting_events": []}
	_pending_ship_expansion.erase(fid)

	var exp_v: Variant = _config.get("fleet_expansion", null)
	if exp_v == null or not bool((exp_v as Dictionary)["enabled"]):
		return {"executed": false, "accounting_events": []}
	var exp_cfg: Dictionary = exp_v
	if fleet.status != Fleet.STATUS_DOCKED or fleet.current_port_id == null:
		return {"executed": false, "accounting_events": []}
	if fleet.ships.size() >= int(exp_cfg["max_ships_per_fleet"]):
		return {"executed": false, "accounting_events": []}

	var primary_st: Dictionary = fleet.ships[0]["ship_type"]
	if not bool(primary_st["is_ai_trade_ship"]):
		return {"executed": false, "accounting_events": []}
	var st_id: String = String(primary_st["ship_type_id"])
	var cost_map: Dictionary = exp_cfg["ship_purchase_cost_by_type"]
	var cost_bf: Array = cost_map[st_id] if cost_map.has(st_id) else BigFrac.from_int_frac(primary_st["effective_reference_price"])
	if BigFrac.sign_of(cost_bf) <= 0:
		return {"executed": false, "accounting_events": []}

	var wcfg: Dictionary = world_ctx["config"]
	var money_scale: int = int(wcfg["money_scale"])
	var cost_raw: int = Pricing.big_frac_to_money_raw(cost_bf, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
	if cost_raw < MIN_TRIP_COST_THRESHOLD:
		return {"executed": false, "accounting_events": []}

	var ledger: Ledger = world_ctx["ledger"]
	var cur_bal: int = ledger.balance_of(fleet.owner_account_idx)
	var remaining_raw: int = cur_bal - cost_raw
	if remaining_raw < 0:
		return {"executed": false, "accounting_events": []}
	var init_bal: int = ledger.initial_balance_of(fleet.owner_account_idx)
	var req_ret: bool = bool(exp_cfg["require_retained_earnings_only"])
	if req_ret and remaining_raw < init_bal:
		return {"executed": false, "accounting_events": []}
	var okey: String = _owner_key_from_ref(fleet.owner_account_ref)
	if bool(exp_cfg["require_positive_recent_operating_profit"]) and int(_last_review_operating_net_raw.get(okey, 0)) <= 0:
		return {"executed": false, "accounting_events": []}

	var reg: Fleet.FleetRegistry = world_ctx["fleet_registry"]
	var owner_total_ships: int = 0
	for fl_v in reg.list_fleets():
		var ofl: Fleet.FleetInstance = fl_v
		if _owner_key_from_ref(ofl.owner_account_ref) == okey:
			owner_total_ships += ofl.ships.size()

	var init_bal_bf: Array = BigFrac.make_ints(init_bal, money_scale)
	var cash_res_bf: Array = exp_cfg["cash_reserve_after_purchase"]
	var reserve_base_bf: Array = BigFrac.max_val(cash_res_bf, init_bal_bf) if req_ret else cash_res_bf
	var required_reserve_bf: Array = BigFrac.add(
		reserve_base_bf, BigFrac.mul(exp_cfg["working_capital_per_existing_ship"], BigFrac.from_int(owner_total_ships)))
	var reserve_raw: int = Pricing.big_frac_to_money_raw(required_reserve_bf, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
	if remaining_raw < reserve_raw:
		return {"executed": false, "accounting_events": []}

	var seq: int = int(_added_ship_seq.get(fid, 0)) + 1
	var new_ship_id: String = "%s_dyn_%s" % [fid, str(seq).pad_zeros(DYN_SHIP_ID_PAD)]
	var hull_v: Variant = world_ctx.get("hull_repair_manager", null)
	var ship_hull_scale: int = int((hull_v as HullRepairManager).config["hull_scale"]) if hull_v != null else int(fleet.ships[0]["hull_scale"])
	var ship_res: Dictionary = Fleet.make_ship(new_ship_id, primary_st, null, ship_hull_scale)
	if not bool(ship_res.get("ok", false)):
		return {"executed": false, "accounting_events": []}
	var new_ship: Dictionary = ship_res["ship"]

	var tid: int = ledger.transfer(
		round_index,
		Ledger.make_spec(
			Ledger.MoneyFlowCategory.SHIP_PURCHASE,
			fleet.owner_account_idx,
			Ledger.MARS_POOL_INDEX,
			cost_raw,
			Ledger.ExpenseNature.ACTIVE,
			"%s%s:%s" % [MEMO_SHIP_PURCHASE_PREFIX, fid, new_ship_id]))
	if tid < 0:
		return {"executed": false, "accounting_events": []}
	var add_res: Dictionary = reg.add_ship_to_fleet(fid, new_ship)
	if not bool(add_res.get("ok", false)):
		return {"executed": false, "accounting_events": []}

	_added_ship_seq[fid] = seq
	var crew_cnt: int = int(new_ship["crew_count"])
	_added_ship_crews[new_ship_id] = crew_cnt
	_exp_window_trade_dispatches[fid] = 0
	_exp_window_trade_load_sum[fid] = BigFrac.zero()

	var stats: Dictionary = _get_fleet_stats(fleet)
	stats["ships_added"] = int(stats["ships_added"]) + 1
	stats["crew_added"] = int(stats["crew_added"]) + crew_cnt
	stats["ship_purchase_spend_raw"] = int(stats["ship_purchase_spend_raw"]) + cost_raw
	_ships_added += 1
	_crew_added += crew_cnt
	_ship_purchase_spend_raw += cost_raw

	var events: Array = [{
		"kind": EVENT_RECORD_SHIP_PURCHASE,
		"owner_account": [String(fleet.owner_account_ref[0]), String(fleet.owner_account_ref[1])],
		"fleet_id": fid,
		"cost_raw": cost_raw,
	}]
	return {"executed": true, "accounting_events": events}


# ---------------------------------------------------------------- 港口統銷卸貨、出航與停港船長（L5229-L8267）

static func _static_sb_delivery_bridge(
		target_id: String,
		good_id: String,
		qty_raw: int,
		gross_amount_raw: int,
		sbm: Shipbuilding,
		world_ctx: Dictionary,
		round_index: int) -> Dictionary:
	return sbm.receive_buy_order_delivery(target_id, good_id, qty_raw, gross_amount_raw, world_ctx, round_index)


static func _merge_consumed_delta(acc: Dictionary, delta: Dictionary) -> void:
	for k in delta:
		acc[String(k)] = int(acc.get(k, 0)) + int(delta[k])


static func _max_player_order_affordable_qty(
		book: BuyOrders,
		order: Dictionary,
		local_market: Market,
		avail_money_raw: int,
		deliver_qty_raw: int,
		qty_scale: int,
		money_scale: int,
		eff_px_bf: Array,
		fleet: Variant = null) -> int:
	if avail_money_raw <= 0 or BigFrac.sign_of(eff_px_bf) <= 0:
		return 0
	# max_aff_raw = ((avail_money_raw + 1) * qty_scale * eff_den - 1) // (eff_num * money_scale)，全 BigInt 防三項溢位
	var num_bi: PackedInt64Array = BigInt.sub(
		BigInt.mul(BigInt.mul(BigInt.from_int(avail_money_raw + 1), BigInt.from_int(qty_scale)), eff_px_bf[1]),
		BigInt.from_int(1))
	var den_bi: PackedInt64Array = BigInt.mul(eff_px_bf[0], BigInt.from_int(money_scale))
	var q_bi: PackedInt64Array = BigInt.floor_div(num_bi, den_bi)
	if BigInt.sign_of(q_bi) <= 0:
		return 0
	var max_aff_raw: int = deliver_qty_raw
	var cap_bi: PackedInt64Array = BigInt.from_int(deliver_qty_raw)
	if BigInt.cmp(q_bi, cap_bi) < 0:
		max_aff_raw = BigInt.to_int(q_bi)
	var ord_id: String = String(order["order_id"])
	while max_aff_raw > 0:
		var cand_raw: int = mini(deliver_qty_raw, max_aff_raw)
		var q_quote: Dictionary = book.quote_delivery(ord_id, cand_raw, local_market, fleet.owner_account_ref if fleet != null else null)
		if q_quote.is_empty():
			return 0
		if int(q_quote["gross_amount_raw"]) <= avail_money_raw:
			return cand_raw
		max_aff_raw = cand_raw - 1
	return 0


func _sell_fleet_cargo_at_port(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		good_id: String,
		max_qty_raw: int,
		min_mkt_price_bf: Array,
		min_net_unit_price_bf: Array) -> Dictionary:
	var all_events: Array = []
	var sb_delta: Dictionary = {}
	if max_qty_raw <= 0:
		return {"sold_qty_raw": 0, "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}

	var wcfg: Dictionary = world_ctx["config"]
	var qty_scale: int = int(wcfg["qty_scale"])
	var money_scale: int = int(wcfg["money_scale"])
	var city_ctx: Dictionary = (world_ctx["cities"] as Dictionary)[port_id]
	var local_market: Market = city_ctx["market"]
	var tau_bf: Array = BigFrac.from_int_frac(local_market.effective_trade_tax_rate(fleet.owner_account_ref))
	var one_bf: Array = BigFrac.one()
	if BigFrac.cmp(tau_bf, one_bf) >= 0:
		return {"sold_qty_raw": 0, "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}
	var k_sell_bf: Array = BigFrac.sub(one_bf, tau_bf)

	var held_raw: int = fleet.cargo_hold.quantity_of(good_id)
	if held_raw <= 0:
		return {"sold_qty_raw": 0, "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}

	var book_v: Variant = city_ctx.get("buy_order_book", null)
	var has_book: bool = book_v != null
	var book: BuyOrders = book_v if has_book else null
	var ledger: Ledger = world_ctx["ledger"]
	var round_index: int = int(world_ctx["active_round_index"])
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var gov_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.GOV]
	var stats: Dictionary = _get_fleet_stats(fleet)
	var qty_scale_bf: Array = BigFrac.from_int(qty_scale)
	var min_net_pos: bool = BigFrac.sign_of(min_net_unit_price_bf) > 0

	var remaining_raw: int = mini(max_qty_raw, held_raw)
	var sold_raw: int = 0
	var skipped_order_ids: Dictionary = {}
	var deliver_hook: Variant = world_ctx.get("deliver_fleet_to_port_buy_order", null)
	var has_deliver_hook: bool = deliver_hook is Callable and (deliver_hook as Callable).is_valid()

	var w_ref_s: Variant = world_ctx.get("world_ref", null)
	var audit_on_s: bool = (
		w_ref_s != null
		and (w_ref_s is Object)
		and (w_ref_s as Object).has_method("is_audit_capture_enabled")
		and bool((w_ref_s as Object).call("is_audit_capture_enabled"))
		and (w_ref_s as Object).has_method("set_audit_trade_context")
		and (w_ref_s as Object).has_method("clear_audit_trade_context")
	)

	while remaining_raw > 0:
		var top_order: Variant = null
		var top_order_px: Array = BigFrac.from_int(-1)
		if has_book and book.has_orders_for_good(good_id):
			for cand in book.active_orders_for_good(good_id, local_market, fleet.owner_account_ref):
				var coid: String = String((cand as Dictionary)["order_id"])
				if skipped_order_ids.has(coid):
					continue
				var eff_px: Array = BuyOrders.effective_buy_order_unit_price(cand, local_market)
				if eff_px.is_empty():
					continue
				if BigFrac.cmp(BigFrac.mul(eff_px, k_sell_bf), min_net_unit_price_bf) < 0:
					continue
				top_order = cand
				top_order_px = eff_px
				break

		var cur_mkt_px_if: PackedInt64Array = local_market.current_price(good_id)
		var cur_mkt_px: Array = BigFrac.from_int_frac(cur_mkt_px_if) if not cur_mkt_px_if.is_empty() else []
		var prefer_market: bool = (
			not cur_mkt_px.is_empty()
			and (top_order == null or (not top_order_px.is_empty() and BigFrac.cmp(cur_mkt_px, top_order_px) > 0))
			and (min_mkt_price_bf.is_empty() or BigFrac.cmp(cur_mkt_px, min_mkt_price_bf) >= 0)
		)
		if prefer_market:
			var mkt_limit: Array = min_mkt_price_bf if top_order == null else BigFrac.max_val(min_mkt_price_bf, top_order_px)
			var mkt_chunk: int = _max_sell_qty_market(local_market, good_id, mkt_limit, remaining_raw)
			if mkt_chunk > 0 and mkt_chunk < held_raw:
				mkt_chunk = Fleet.floor_to_whole_units_raw(mkt_chunk, qty_scale)
			if mkt_chunk > 0:
				var q_sell: Dictionary = local_market.quote_sell(good_id, mkt_chunk, fleet.owner_account_ref)
				if not q_sell.is_empty():
					var net_cash_bf: Array = BigFrac.make_ints(int(q_sell["net_cash_delta_raw"]), money_scale)
					var req_net_bf: Array = BigFrac.mul(BigFrac.div(BigFrac.from_int(mkt_chunk), qty_scale_bf), min_net_unit_price_bf)
					if BigFrac.cmp(net_cash_bf, req_net_bf) >= 0:
						if audit_on_s:
							(w_ref_s as Object).call("set_audit_trade_context", {
								"fleet_id": fleet.fleet_id,
								"is_liner": false,
								"intel_source": "live",
								"intel_age_days": 0,
							})
						var rcpt_s: Dictionary = Fleet.fleet_sell_to_market(fleet, local_market, round_index, good_id, mkt_chunk)
						if audit_on_s:
							if not rcpt_s.is_empty() and rcpt_s.has("accounting_events") and (w_ref_s as Object).has_method("record_audit_accounting_events"):
								(w_ref_s as Object).call("record_audit_accounting_events", rcpt_s["accounting_events"], {
									"fleet_id": fleet.fleet_id,
									"is_liner": false,
									"intel_source": "live",
									"intel_age_days": 0,
								})
							(w_ref_s as Object).call("clear_audit_trade_context")
						if not rcpt_s.is_empty():
							all_events.append_array(rcpt_s.get("accounting_events", []))
							stats["goods_sold_qty_raw"] = int(stats["goods_sold_qty_raw"]) + mkt_chunk
							sold_raw += mkt_chunk
							remaining_raw -= mkt_chunk
							continue
			if top_order == null:
				break

		if top_order == null:
			break

		var ord_dict: Dictionary = top_order
		var ord_id: String = String(ord_dict["order_id"])
		var deliver_qty_raw: int = mini(remaining_raw, int(ord_dict["remaining_qty_raw"]))
		var ord_owner: Array = ord_dict["owner_account"]
		var ord_otype: String = String(ord_owner[0])
		if ord_otype == player_type or ord_otype == gov_type:
			var b_type: int = Ledger.AccountType.PLAYER if ord_otype == player_type else Ledger.AccountType.GOV
			var buyer_idx: int = ledger.find_account(b_type, String(ord_owner[1]))
			var avail_money_raw: int = maxi(0, ledger.balance_of(buyer_idx)) if buyer_idx >= 0 else 0
			var capped_raw: int = _max_player_order_affordable_qty(
				book, ord_dict, local_market, avail_money_raw, deliver_qty_raw, qty_scale, money_scale, top_order_px, fleet)
			if capped_raw <= 0:
				skipped_order_ids[ord_id] = true
				continue
			deliver_qty_raw = capped_raw

		if deliver_qty_raw <= 0:
			skipped_order_ids[ord_id] = true
			continue

		if min_net_pos:
			var d_quote: Dictionary = book.quote_delivery(ord_id, deliver_qty_raw, local_market, fleet.owner_account_ref)
			if d_quote.is_empty():
				skipped_order_ids[ord_id] = true
				continue
			var d_net_bf: Array = BigFrac.make_ints(int(d_quote["seller_net_cash_delta_raw"]), money_scale)
			var req_d_bf: Array = BigFrac.mul(BigFrac.div(BigFrac.from_int(deliver_qty_raw), qty_scale_bf), min_net_unit_price_bf)
			if BigFrac.cmp(d_net_bf, req_d_bf) < 0:
				skipped_order_ids[ord_id] = true
				continue

		var deliv_res: Dictionary = {}
		if has_deliver_hook:
			if audit_on_s:
				(w_ref_s as Object).call("set_audit_trade_context", {
					"fleet_id": fleet.fleet_id,
					"is_liner": false,
					"intel_source": "live",
					"intel_age_days": 0,
				})
			var hook_v: Variant = (deliver_hook as Callable).call(fleet.fleet_id, ord_id, deliver_qty_raw)
			if audit_on_s:
				(w_ref_s as Object).call("clear_audit_trade_context")
			if hook_v is Dictionary:
				deliv_res = hook_v
			if not bool(deliv_res.get("ok", false)):
				if String(deliv_res.get("error", "")) == ERR_INSUFFICIENT_FUNDS:
					skipped_order_ids[ord_id] = true
					continue
				break
			all_events.append_array(deliv_res.get("accounting_events", []))
			if deliv_res.has("shipbuilding_consumed_delta") and deliv_res["shipbuilding_consumed_delta"] is Dictionary:
				_merge_consumed_delta(sb_delta, deliv_res["shipbuilding_consumed_delta"])
		else:
			Int128Math.clear_error()
			var on_con: Variant = city_ctx.get("on_construction_delivery", null)
			var con_cb: Callable = on_con if (on_con is Callable) else (
				Callable(city_ctx["construction"], "receive_buy_order_delivery") if city_ctx.get("construction", null) != null else Callable())
			var on_sb: Variant = city_ctx.get("on_shipbuilding_delivery", null)
			var sb_cb: Callable = Callable()
			var used_default_sb: bool = false
			if on_sb is Callable and (on_sb as Callable).is_valid():
				sb_cb = on_sb
			elif world_ctx.get("shipbuilding_manager", null) != null:
				sb_cb = Callable(_static_sb_delivery_bridge).bind(world_ctx["shipbuilding_manager"], world_ctx, round_index)
				used_default_sb = true
			if audit_on_s:
				(w_ref_s as Object).call("set_audit_trade_context", {
					"fleet_id": fleet.fleet_id,
					"is_liner": false,
					"intel_source": "live",
					"intel_age_days": 0,
				})
			var rec: Dictionary = book.execute_fleet_delivery_to_order(
				ord_id, fleet, local_market, round_index, deliver_qty_raw,
				world_ctx.get("warehouses", null), con_cb, sb_cb)
			if audit_on_s:
				if not rec.is_empty() and rec.has("accounting_events") and (w_ref_s as Object).has_method("record_audit_accounting_events"):
					(w_ref_s as Object).call("record_audit_accounting_events", rec["accounting_events"], {
						"fleet_id": fleet.fleet_id,
						"is_liner": false,
						"intel_source": "live",
						"intel_age_days": 0,
					})
				(w_ref_s as Object).call("clear_audit_trade_context")
			if rec.is_empty():
				var err_s: String = Int128Math.take_error()
				if err_s == ERR_INSUFFICIENT_FUNDS:
					skipped_order_ids[ord_id] = true
					continue
				break
			deliv_res = {"receipt": rec}
			all_events.append_array(rec.get("accounting_events", []))
			if used_default_sb and String(ord_dict["purpose"]) == BuyOrders.PURPOSE_SHIPBUILDING:
				var q_delivered: int = int((rec["quote"] as Dictionary)["qty_raw"])
				sb_delta[good_id] = int(sb_delta.get(good_id, 0)) + q_delivered

		var delivered_raw: int = int((deliv_res["receipt"]["quote"] as Dictionary)["qty_raw"])
		stats["goods_sold_qty_raw"] = int(stats["goods_sold_qty_raw"]) + delivered_raw
		stats["buy_order_deliveries"] = int(stats["buy_order_deliveries"]) + 1
		stats["buy_order_delivered_qty_raw"] = int(stats["buy_order_delivered_qty_raw"]) + delivered_raw
		_buy_order_deliveries += 1
		sold_raw += delivered_raw
		remaining_raw -= delivered_raw

	return {"sold_qty_raw": sold_raw, "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}


static func _max_sell_qty_market(local_market: Market, good_id: String, min_mkt_price_bf: Array, max_qty_raw: int) -> int:
	if max_qty_raw <= 0:
		return 0
	var pm: Object = local_market.price_model
	if pm.has_method("clamped_days_knots_big"):
		var daily_bf: Array = BigFrac.from_int_frac(local_market._ref_of(good_id))
		var knots: Array = pm.call("clamped_days_knots_big", good_id, local_market.is_specialty(good_id))
		var y_ceil: Array = knots[0][1]
		var y_floor: Array = knots[knots.size() - 1][1]
		if BigFrac.sign_of(daily_bf) <= 0:
			return max_qty_raw if BigFrac.cmp(y_floor, min_mkt_price_bf) >= 0 else 0
		if BigFrac.cmp(min_mkt_price_bf, y_ceil) > 0:
			return 0
		if BigFrac.cmp(min_mkt_price_bf, y_floor) <= 0:
			return max_qty_raw
		var d_max: Array = BigFrac.zero()
		for idx in range(knots.size() - 2, -1, -1):
			var xa: Array = knots[idx][0]
			var ya: Array = knots[idx][1]
			var xb: Array = knots[idx + 1][0]
			var yb: Array = knots[idx + 1][1]
			if BigFrac.cmp(yb, min_mkt_price_bf) >= 0:
				d_max = xb
				break
			if BigFrac.cmp(ya, min_mkt_price_bf) >= 0:
				var span: Array = BigFrac.sub(xb, xa)
				var num_f: Array = BigFrac.sub(ya, min_mkt_price_bf)
				var den_f: Array = BigFrac.sub(ya, yb)
				d_max = BigFrac.add(xa, BigFrac.div(BigFrac.mul(span, num_f), den_f))
				break
		var qty_scale: int = local_market.city_warehouse.qty_scale
		var max_stock_raw: int = BigFrac.floor_int(BigFrac.mul(BigFrac.mul(d_max, daily_bf), BigFrac.from_int(qty_scale)))
		var base_raw: int = local_market.city_warehouse.quantity_of(good_id)
		return mini(max_qty_raw, maxi(0, max_stock_raw - base_raw))
	var cur_px: Array = BigFrac.from_int_frac(local_market.current_price(good_id))
	return max_qty_raw if BigFrac.cmp(cur_px, min_mkt_price_bf) >= 0 else 0


func _depart_fleet_tracked(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		destination_port_id: String,
		current_tick: int,
		dispatch_kind: String,
		is_reposition_piggyback: bool = false,
		expected_trade_profit_raw: int = 0,
		was_top_k_dispersed: bool = false,
		was_preventive_restock: bool = false) -> bool:
	if fleet.in_combat or not fleet.has_min_crew_to_depart:
		return false
	var fid: String = fleet.fleet_id
	var stats: Dictionary = _get_fleet_stats(fleet)
	var wcfg: Dictionary = world_ctx["config"]
	var per_good_sp: Variant = wcfg.get("per_good_cargo_spaces", null)
	var def_good_sp: Variant = wcfg.get("default_good_cargo_space", [1, 1])

	var used_space: Array = fleet.cargo_hold.used_cargo_space_big(per_good_sp, def_good_sp)
	var cap: Array = BigFrac.from_int_frac(fleet.total_cargo_capacity)
	var load_ratio: Array = BigFrac.div(used_space, cap) if BigFrac.sign_of(cap) > 0 else BigFrac.zero()

	var my_goods: PackedStringArray = fleet.cargo_hold.list_active_goods()
	var others: int = 0
	var same_good_counts: Dictionary = {}
	var reg: Fleet.FleetRegistry = world_ctx["fleet_registry"]
	for other_v in reg.list_fleets():
		var other: Fleet.FleetInstance = other_v
		if (
			other.fleet_id != fid
			and other.voyage != null
			and String((other.voyage as Dictionary)["route"]["destination"]) == destination_port_id
		):
			others += 1
			for gid in my_goods:
				if other.cargo_hold.quantity_of(gid) > 0:
					same_good_counts[gid] = int(same_good_counts.get(gid, 0)) + 1
	var others_same_good: int = 0
	for gid_v in same_good_counts:
		var cnt_g: int = int(same_good_counts[gid_v])
		if cnt_g > others_same_good:
			others_same_good = cnt_g

	if String(stats["last_dispatch_kind"]) == DISPATCH_REPOSITION and dispatch_kind == DISPATCH_REPOSITION:
		stats["chained_empty_repositions"] = int(stats["chained_empty_repositions"]) + 1
	stats["last_dispatch_kind"] = dispatch_kind
	stats["total_departures"] = int(stats["total_departures"]) + 1
	stats["sum_departure_load_ratio"] = BigFrac.add(stats["sum_departure_load_ratio"], load_ratio)
	if others > int(stats["max_other_fleets_same_dest"]):
		stats["max_other_fleets_same_dest"] = others
	if others >= HERD_CONGESTION_FLEET_THRESHOLD:
		stats["departures_with_3plus_en_route"] = int(stats["departures_with_3plus_en_route"]) + 1
	if others_same_good > int(stats["max_other_fleets_same_dest_good"]):
		stats["max_other_fleets_same_dest_good"] = others_same_good
	if others_same_good >= HERD_CONGESTION_FLEET_THRESHOLD:
		stats["departures_with_3plus_same_good_en_route"] = int(stats["departures_with_3plus_same_good_en_route"]) + 1

	if was_top_k_dispersed:
		_top_k_dispersed_dispatches += 1
		stats["top_k_dispersed_dispatches"] = int(stats["top_k_dispersed_dispatches"]) + 1
	if was_preventive_restock:
		_preventive_restock_dispatches += 1
		stats["preventive_restock_dispatches"] = int(stats["preventive_restock_dispatches"]) + 1

	_idle_next_check_tick.erase(fid)
	if dispatch_kind == DISPATCH_TRADE:
		_trade_dispatches += 1
		stats["trade_dispatches"] = int(stats["trade_dispatches"]) + 1
		stats["sum_trade_load_ratio"] = BigFrac.add(stats["sum_trade_load_ratio"], load_ratio)
		stats["sum_trade_cargo_space"] = BigFrac.add(stats["sum_trade_cargo_space"], used_space)
		stats["expected_trade_profit_raw_total"] = int(stats["expected_trade_profit_raw_total"]) + expected_trade_profit_raw
		_expected_trade_profit_raw_total += expected_trade_profit_raw
		_exp_window_trade_dispatches[fid] = int(_exp_window_trade_dispatches.get(fid, 0)) + 1
		_exp_window_trade_load_sum[fid] = BigFrac.add(_exp_window_trade_load_sum.get(fid, BigFrac.zero()), load_ratio)
		if is_reposition_piggyback:
			stats["reposition_piggyback_dispatches"] = int(stats["reposition_piggyback_dispatches"]) + 1
	elif dispatch_kind == DISPATCH_REPOSITION:
		_reposition_dispatches += 1
		stats["empty_reposition_dispatches"] = int(stats["empty_reposition_dispatches"]) + 1
	elif dispatch_kind == DISPATCH_STOP_LOSS_RELOCATION:
		_stop_loss_relocation_dispatches += 1
		stats["stop_loss_relocation_dispatches"] = int(stats["stop_loss_relocation_dispatches"]) + 1
	else:
		Int128Math._fail(ERR_VALUE)
		return false

	var depart_hook: Variant = world_ctx.get("depart_fleet_with_hooks", null)
	if depart_hook is Callable and (depart_hook as Callable).is_valid():
		var h_res: Variant = (depart_hook as Callable).call(fid, destination_port_id, current_tick)
		if h_res is Dictionary and (h_res as Dictionary).has("ok"):
			return bool((h_res as Dictionary)["ok"])
		return true

	var hull_v: Variant = world_ctx.get("hull_repair_manager", null)
	var hull_cfg: Variant = (hull_v as HullRepairManager).config if hull_v != null else null
	var dep_res: Dictionary = reg.depart_fleet(
		fid,
		destination_port_id,
		world_ctx["sea_chart"],
		current_tick,
		int(wcfg["port_min_stay_ticks"]),
		int(wcfg["min_voyage_ticks"]),
		hull_cfg,
		null,
		world_ctx.get("undercrew_speed_floor_ratio", null))
	if not bool(dep_res.get("ok", false)):
		return false
	if hull_v != null and (hull_v as HullRepairManager).enabled():
		(hull_v as HullRepairManager).record_departure(fleet.to_repair_dict(), current_tick)
	return true


func _resolve_audit_intel_meta(
		w_ref: Variant,
		fleet: Fleet.FleetInstance,
		origin_port_id: String,
		dest_port_id: String,
		current_tick: int,
		ticks_per_day: int) -> Dictionary:
	if dest_port_id.is_empty() or dest_port_id == origin_port_id or not (w_ref is Object):
		return {"intel_source": "live", "intel_age_days": 0, "target_port_id": dest_port_id}
	var w_obj: Object = w_ref as Object
	# 僅在目的港有本號自有商棧或另有一支停泊艦隊時，才算真實即時情報 live
	var owner_ref: Array = fleet.owner_account_ref
	if owner_ref.size() >= 2:
		var o_type_s: String = String(owner_ref[0])
		var o_id_s: String = String(owner_ref[1])
		if o_type_s == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER] and w_obj.has_method("get_trader_warehouse"):
			if w_obj.call("get_trader_warehouse", dest_port_id, o_id_s) != null:
				return {"intel_source": "live", "intel_age_days": 0, "target_port_id": dest_port_id}
		elif o_type_s == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER] and w_obj.has_method("get_player_warehouse"):
			if w_obj.call("get_player_warehouse", dest_port_id, o_id_s) != null:
				return {"intel_source": "live", "intel_age_days": 0, "target_port_id": dest_port_id}
		if w_obj.has_method("fleet_registry"):
			var freg_v: Variant = w_obj.call("fleet_registry")
			if freg_v != null and (freg_v as Object).has_method("list_fleets"):
				for fl_v in (freg_v as Object).call("list_fleets"):
					var other_fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
					if other_fl == null or other_fl.status != Fleet.STATUS_DOCKED:
						continue
					if other_fl.current_port_id == null or String(other_fl.current_port_id) != dest_port_id:
						continue
					if other_fl.owner_account_ref.size() >= 2 and String(other_fl.owner_account_ref[0]) == o_type_s and String(other_fl.owner_account_ref[1]) == o_id_s:
						return {"intel_source": "live", "intel_age_days": 0, "target_port_id": dest_port_id}
	if not w_obj.has_method("intel_sync_hook"):
		return {"intel_source": "unknown_fallback", "intel_age_days": 0, "target_port_id": dest_port_id}
	var ih: Variant = w_obj.call("intel_sync_hook")
	if ih == null or not (ih is Object):
		return {"intel_source": "unknown_fallback", "intel_age_days": 0, "target_port_id": dest_port_id}
	var ih_obj: Object = ih as Object
	var has_owner: bool = false
	var owner_tick: int = 0
	var has_port: bool = false
	var port_tick: int = 0
	if ih_obj.has_method("owner_ledger_snapshot"):
		var o_map: Dictionary = ih_obj.call("owner_ledger_snapshot", fleet.owner_account_ref) as Dictionary
		var o_snap: Variant = o_map.get(dest_port_id, null)
		if o_snap != null and not bool(o_snap.is_unknown_fallback):
			has_owner = true
			owner_tick = int(o_snap.observed_tick)
	if ih_obj.has_method("port_ledger_snapshot"):
		var p_map: Dictionary = ih_obj.call("port_ledger_snapshot", origin_port_id) as Dictionary
		var p_snap: Variant = p_map.get(dest_port_id, null)
		if p_snap != null and not bool(p_snap.is_unknown_fallback):
			has_port = true
			port_tick = int(p_snap.observed_tick)
	var eff_tpd: int = maxi(1, ticks_per_day)
	if has_owner and (not has_port or owner_tick >= port_tick):
		var o_age: int = maxi(0, int(maxi(0, current_tick - owner_tick) / eff_tpd))
		return {"intel_source": "owner_ledger", "intel_age_days": o_age, "target_port_id": dest_port_id}
	if has_port:
		var p_age: int = maxi(0, int(maxi(0, current_tick - port_tick) / eff_tpd))
		return {"intel_source": "port_ledger", "intel_age_days": p_age, "target_port_id": dest_port_id}
	return {"intel_source": "unknown_fallback", "intel_age_days": 0, "target_port_id": dest_port_id}


func _execute_outbound_plan(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		current_tick: int,
		plan: Dictionary,
		all_events: Array,
		is_reposition_piggyback: bool = false,
		was_top_k_dispersed: bool = false,
		was_preventive_restock: bool = false) -> bool:
	var city_ctx: Dictionary = (world_ctx["cities"] as Dictionary)[port_id]
	var local_market: Market = city_ctx["market"]
	var ledger: Ledger = world_ctx["ledger"]
	var unlimited_cash: bool = ledger.trader_allow_negative_buy
	var wcfg: Dictionary = world_ctx["config"]
	var qty_scale: int = int(wcfg["qty_scale"])
	var money_scale: int = int(wcfg["money_scale"])
	var round_index: int = int(world_ctx["active_round_index"])
	var per_good_sp: Variant = wcfg.get("per_good_cargo_spaces", null)
	var def_good_sp: Variant = wcfg.get("default_good_cargo_space", [1, 1])
	var stats: Dictionary = _get_fleet_stats(fleet)
	var w_ref_b: Variant = world_ctx.get("world_ref", null)
	var audit_on_b: bool = (
		w_ref_b != null
		and (w_ref_b is Object)
		and (w_ref_b as Object).has_method("is_audit_capture_enabled")
		and bool((w_ref_b as Object).call("is_audit_capture_enabled"))
		and (w_ref_b as Object).has_method("set_audit_trade_context")
		and (w_ref_b as Object).has_method("clear_audit_trade_context")
	)
	var audit_meta_b: Dictionary = {}
	if audit_on_b:
		audit_meta_b = _resolve_audit_intel_meta(
			w_ref_b,
			fleet,
			port_id,
			String(plan.get("destination_port_id", "")),
			current_tick,
			int(wcfg.get("ticks_per_day", 24))
		)

	var buy_qtys: Array = plan["buy_quantities"]
	var track_burn: bool = (
		_advisor_enabled()
		and bool((_advisor_config as Dictionary)["enable_burn_memory"])
		and not buy_qtys.is_empty()
	)
	var pre_buy_raw_by_good: Dictionary = {}
	if track_burn:
		for pair in buy_qtys:
			if int(pair[1]) > 0:
				var gid_p: String = String(pair[0])
				pre_buy_raw_by_good[gid_p] = fleet.cargo_hold.quantity_of(gid_p)

	var bought_any: bool = false
	var qty_scale_bf: Array = BigFrac.from_int(qty_scale)
	for pair in buy_qtys:
		var gid: String = String(pair[0])
		var planned_raw: int = int(pair[1])
		if planned_raw <= 0:
			continue
		var stock_avail_raw: int = local_market.max_buyable_quantity(gid)
		var rem_sp: Array = fleet.remaining_cargo_space_big(per_good_sp, def_good_sp)
		var unit_sp: PackedInt64Array = CargoHold.resolve_good_cargo_space(gid, per_good_sp, def_good_sp)
		var unit_sp_bf: Array = BigFrac.from_int_frac(unit_sp)
		var space_avail_raw: int = BigFrac.floor_int(BigFrac.mul(BigFrac.div(rem_sp, unit_sp_bf), qty_scale_bf))
		var buy_raw: int = mini(planned_raw, mini(stock_avail_raw, space_avail_raw))
		if buy_raw <= 0:
			continue
		if not unlimited_cash:
			var spec_dict: Dictionary = {}
			if local_market.is_specialty(gid):
				spec_dict[gid] = true
			var dc_map: Dictionary = {}
			if local_market.pricing_reference_rate.has(gid):
				dc_map[gid] = local_market.pricing_reference_rate[gid]
			else:
				dc_map[gid] = IntFrac.zero()
			var intel_r: Dictionary = TraderIntel.make_city_market_intel({
				"city_id": port_id,
				"qty_scale": qty_scale,
				"money_scale": money_scale,
				"trade_tax_rate": local_market.trade_tax_rate,
				"price_model": local_market.price_model,
				"daily_consumption": dc_map,
				"specialty_goods": spec_dict,
				"stocks_by_good": {gid: stock_avail_raw},
				"observed_tick": current_tick,
			})
			if bool(intel_r.get("ok", false)):
				var cap_r: Dictionary = TraderRoutePlanner.max_affordable_buy_qty_for_intel(
					intel_r["intel"], gid, buy_raw, ledger.balance_of(fleet.owner_account_idx))
				if bool(cap_r.get("ok", false)):
					buy_raw = int(cap_r["qty_raw"])
		if buy_raw <= 0:
			continue
		buy_raw = Fleet.floor_to_whole_units_raw(buy_raw, qty_scale)
		if buy_raw <= 0:
			continue
		if audit_on_b:
			(w_ref_b as Object).call("set_audit_trade_context", {
				"fleet_id": fleet.fleet_id,
				"is_liner": false,
				"intel_source": String(audit_meta_b.get("intel_source", "unknown_fallback")),
				"intel_age_days": int(audit_meta_b.get("intel_age_days", 0)),
				"target_port_id": String(audit_meta_b.get("target_port_id", "")),
			})
		var buy_rcpt: Dictionary = Fleet.fleet_buy_from_market(
			fleet, local_market, round_index, current_tick, gid, buy_raw, per_good_sp, def_good_sp)
		if audit_on_b:
			if not buy_rcpt.is_empty() and buy_rcpt.has("accounting_events") and (w_ref_b as Object).has_method("record_audit_accounting_events"):
				(w_ref_b as Object).call("record_audit_accounting_events", buy_rcpt["accounting_events"], {
					"fleet_id": fleet.fleet_id,
					"is_liner": false,
					"intel_source": String(audit_meta_b.get("intel_source", "unknown_fallback")),
					"intel_age_days": int(audit_meta_b.get("intel_age_days", 0)),
					"target_port_id": String(audit_meta_b.get("target_port_id", "")),
				})
			(w_ref_b as Object).call("clear_audit_trade_context")
		if buy_rcpt.is_empty():
			continue
		all_events.append_array(buy_rcpt.get("accounting_events", []))
		stats["goods_bought_qty_raw"] = int(stats["goods_bought_qty_raw"]) + buy_raw
		var by_good: Dictionary = stats["goods_bought_qty_raw_by_good"]
		by_good[gid] = int(by_good.get(gid, 0)) + buy_raw
		var added_space: Array = BigFrac.mul(BigFrac.make_ints(buy_raw, qty_scale), unit_sp_bf)
		stats["goods_bought_space"] = BigFrac.add(stats["goods_bought_space"], added_space)
		bought_any = true

	if not buy_qtys.is_empty() and not bought_any and not fleet.cargo_hold.has_active_cargo():
		return false

	if track_burn and bought_any:
		var bought_entries: Array = []
		for gid_v in pre_buy_raw_by_good:
			var gid_b: String = String(gid_v)
			var pre_raw: int = int(pre_buy_raw_by_good[gid_b])
			var after_raw: int = fleet.cargo_hold.quantity_of(gid_b)
			if after_raw > pre_raw:
				bought_entries.append([
					gid_b,
					after_raw - pre_raw,
					BigFrac.from_int_frac(fleet.cargo_hold.avg_unit_cost_of(gid_b)),
				])
		if not bought_entries.is_empty():
			_pending_leg_expectations[fleet.fleet_id] = [
				String(plan["destination_port_id"]),
				int(plan["expected_new_profit_raw"]),
				bought_entries,
			]

	return _depart_fleet_tracked(
		world_ctx,
		fleet,
		String(plan["destination_port_id"]),
		current_tick,
		DISPATCH_TRADE,
		is_reposition_piggyback,
		int(plan["expected_net_profit_raw"]),
		was_top_k_dispersed,
		was_preventive_restock)


func _ensure_initial_stagger_schedule(world_ctx: Dictionary, current_tick: int) -> void:
	if _initial_stagger_initialized:
		return
	_initial_stagger_initialized = true
	var max_ticks: int = int(_config["initial_stagger_max_ticks"])
	if max_ticks <= 1:
		return
	var rng: Dictionary = TraderIntel.make_rng(int(_config["initial_stagger_seed"]))
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var reg: Fleet.FleetRegistry = world_ctx["fleet_registry"]
	var by_port: Dictionary = {}
	for fl_v in reg.list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl.owner_account_ref[Fleet.ACCT_TYPE_POS] != trader_type or fl.current_port_id == null:
			continue
		var cp: String = String(fl.current_port_id)
		if not by_port.has(cp):
			by_port[cp] = []
		(by_port[cp] as Array).append(fl)
	var ports: Array = by_port.keys()
	ports.sort()
	var pool: Array = []
	for t in range(max_ticks):
		pool.append(t)
	for pid in ports:
		var p_fleets: Array = by_port[pid]
		var p_copy: Array = pool.duplicate()
		TraderIntel.rng_shuffle_inplace(rng, p_copy)
		for idx in range(p_fleets.size()):
			if idx > 0 and (idx % max_ticks) == 0:
				TraderIntel.rng_shuffle_inplace(rng, p_copy)
			var fl: Fleet.FleetInstance = p_fleets[idx]
			_initial_start_tick[fl.fleet_id] = current_tick + int(p_copy[idx % max_ticks])


# ---------------------------------------------------------------- 批次三：穩糧三工具、機動船尋路、母港雙程、7A 斬倉與 7B 空船調度（L5472-L7577 / L8268-L8415）

func _freshness_confidence_multiplier(
		dest_intel: TraderIntel.CityMarketIntel,
		current_tick: int,
		ticks_per_day: int) -> Array:
	if not bool(_config["enable_freshness_risk_discount"]):
		return BigFrac.one()
	if dest_intel.is_unknown_fallback:
		return _config["freshness_min_confidence_ratio"]
	var age_ticks: int = maxi(0, current_tick - dest_intel.observed_tick)
	if age_ticks <= 0:
		return BigFrac.one()
	var horizon_ticks: int = int(_config["freshness_discount_horizon_days"]) * maxi(1, ticks_per_day)
	if age_ticks >= horizon_ticks:
		return _config["freshness_min_confidence_ratio"]
	var one_bf: Array = BigFrac.one()
	var min_conf: Array = _config["freshness_min_confidence_ratio"]
	return BigFrac.sub(
		one_bf,
		BigFrac.mul(BigFrac.sub(one_bf, min_conf), BigFrac.make_ints(age_ticks, horizon_ticks)))


func _select_dispersed_candidate_index(
		fleet_id: String,
		port_id: String,
		current_tick: int,
		salt: String,
		scores: Array) -> Dictionary:
	if (
		not bool(_config["enable_top_k_route_dispersion"])
		or int(_config["dispersion_top_k"]) <= 1
		or scores.size() <= 1
	):
		return {"chosen_idx": 0, "was_dispersed": false}
	var best_score: Array = scores[0]
	if BigFrac.sign_of(best_score) <= 0:
		return {"chosen_idx": 0, "was_dispersed": false}
	var min_score: Array = BigFrac.mul(best_score, _config["dispersion_score_min_ratio"])
	var top_k: int = mini(scores.size(), int(_config["dispersion_top_k"]))
	var eligible: Array = []
	for idx in range(top_k):
		if BigFrac.cmp(scores[idx], min_score) >= 0:
			eligible.append(idx)
	if eligible.size() <= 1:
		return {"chosen_idx": 0, "was_dispersed": false}

	var pick_key: String = "%s%s%s%s%s%s%d" % [
		salt, DISPERSION_KEY_SEP, fleet_id, DISPERSION_KEY_SEP, port_id, DISPERSION_KEY_SEP, current_tick
	]
	if _injected_dispersion_picks.has(pick_key):
		var inj_idx: int = int(_injected_dispersion_picks[pick_key])
		if inj_idx >= 0 and inj_idx < scores.size() and eligible.has(inj_idx):
			return {"chosen_idx": inj_idx, "was_dispersed": inj_idx != 0}

	var seed_text: String = "%d%s%s" % [int(_config["initial_stagger_seed"]), DISPERSION_KEY_SEP, pick_key]
	var seed_int: int = TraderIntel.hash_seed_u62(seed_text)
	var rng: Dictionary = TraderIntel.make_rng(seed_int)
	var chosen: int = TraderIntel.pick_weighted_index_bigfrac(rng, scores, eligible)
	if chosen < 0:
		return {"chosen_idx": 0, "was_dispersed": false}
	return {"chosen_idx": chosen, "was_dispersed": chosen != 0}


static func _union_dict_keys(a: Dictionary, b: Dictionary) -> Array:
	var seen: Dictionary = {}
	for k in a:
		seen[String(k)] = true
	for k in b:
		seen[String(k)] = true
	var out: Array = seen.keys()
	out.sort()
	return out


static func _union_pair_keys(pairs_a: Array, pairs_b: Array) -> Array:
	var seen: Dictionary = {}
	for p in pairs_a:
		seen[String(p[0])] = true
	for p in pairs_b:
		seen[String(p[0])] = true
	var out: Array = seen.keys()
	out.sort()
	return out


static func _pairs_first_keys(pairs: Array) -> Array:
	var out: Array = []
	for p in pairs:
		out.append(String(p[0]))
	return out


static func _pairs_to_dict(pairs: Array) -> Dictionary:
	var out: Dictionary = {}
	for p in pairs:
		out[String(p[0])] = int(p[1])
	return out


static func _leftover_unsold_space_bf(
		leftovers: Dictionary,
		sold_left_pairs: Array,
		qty_scale: int,
		per_good_sp: Variant,
		def_good_sp: Variant) -> Array:
	if leftovers.is_empty():
		return BigFrac.zero()
	var sold_map: Dictionary = _pairs_to_dict(sold_left_pairs)
	var unsold: Array = BigFrac.zero()
	for gid_v in leftovers:
		var gid: String = String(gid_v)
		var q_l_raw: int = int((leftovers[gid_v] as Dictionary)["qty_raw"])
		var sold_raw: int = int(sold_map.get(gid, 0))
		var rem_raw: int = maxi(0, q_l_raw - sold_raw)
		if rem_raw > 0:
			var u_sp: PackedInt64Array = CargoHold.resolve_good_cargo_space(gid, per_good_sp, def_good_sp)
			var u_sp_bf: Array = BigFrac.from_int_frac(u_sp)
			var term: Array = BigFrac.mul(BigFrac.make_ints(rem_raw, qty_scale), u_sp_bf)
			unsold = BigFrac.add(unsold, term)
	return unsold


static func _screen_outbound_less(a: Array, b: Array) -> bool:
	var c: int = BigFrac.cmp(a[0], b[0])
	if c != 0:
		return c > 0
	if int(a[1]) != int(b[1]):
		return int(a[1]) < int(b[1])
	return String(a[2]) < String(b[2])


static func _exact_outbound_less(a: Array, b: Array) -> bool:
	var c0: int = BigFrac.cmp(a[0], b[0])
	if c0 != 0:
		return c0 > 0
	var c1: int = BigFrac.cmp(a[1], b[1])
	if c1 != 0:
		return c1 > 0
	if int(a[2]) != int(b[2]):
		return int(a[2]) > int(b[2])
	if int(a[3]) != int(b[3]):
		return int(a[3]) < int(b[3])
	return int(a[4]) < int(b[4])


static func _screen_repo_less(a: Array, b: Array) -> bool:
	var c: int = BigFrac.cmp(a[0], b[0])
	if c != 0:
		return c > 0
	if int(a[1]) != int(b[1]):
		return int(a[1]) < int(b[1])
	if String(a[2]) != String(b[2]):
		return String(a[2]) < String(b[2])
	if int(a[3]) != int(b[3]):
		return int(a[3]) < int(b[3])
	if String(a[4]) != String(b[4]):
		return String(a[4]) < String(b[4])
	return int(a[5]) < int(b[5])


static func _cand_key4_gt(a: Array, b: Array) -> bool:
	var c0: int = BigFrac.cmp(a[0], b[0])
	if c0 != 0:
		return c0 > 0
	var c1: int = BigFrac.cmp(a[1], b[1])
	if c1 != 0:
		return c1 > 0
	if int(a[2]) != int(b[2]):
		return int(a[2]) > int(b[2])
	return int(a[3]) > int(b[3])


static func _screen_round_trip_less(a: Array, b: Array) -> bool:
	var c: int = BigFrac.cmp(a[0], b[0])
	if c != 0:
		return c > 0
	if int(a[1]) != int(b[1]):
		return int(a[1]) < int(b[1])
	return String(a[2]) < String(b[2])


static func _exact_home_rt_less(a: Array, b: Array) -> bool:
	var c0: int = BigFrac.cmp(a[0], b[0])
	if c0 != 0:
		return c0 > 0
	if int(a[1]) != int(b[1]):
		return int(a[1]) > int(b[1])
	if int(a[2]) != int(b[2]):
		return int(a[2]) > int(b[2])
	return int(a[3]) < int(b[3])


static func _cand_key3_gt(a: Array, b: Array) -> bool:
	var c0: int = BigFrac.cmp(a[0], b[0])
	if c0 != 0:
		return c0 > 0
	if int(a[1]) != int(b[1]):
		return int(a[1]) > int(b[1])
	return int(a[2]) > int(b[2])


static func _stop_loss_key_gt(a: Array, b: Array) -> bool:
	if int(a[0]) != int(b[0]):
		return int(a[0]) > int(b[0])
	return int(a[1]) > int(b[1])


func _find_best_outbound_plan_with_rank(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		current_tick: int,
		origin_intel_map: Dictionary,
		dest_intel_map: Dictionary,
		apply_home_priority: bool) -> Variant:
	if not origin_intel_map.has(port_id):
		return null
	var origin_intel: TraderIntel.CityMarketIntel = origin_intel_map[port_id]
	var wcfg: Dictionary = world_ctx["config"]
	var per_good_sp: Variant = wcfg.get("per_good_cargo_spaces", null)
	var def_good_sp: Variant = wcfg.get("default_good_cargo_space", [1, 1])
	var rem_space_bf: Array = fleet.remaining_cargo_space_big(per_good_sp, def_good_sp)
	var leftovers: Dictionary = _leftover_snapshot(fleet)
	var max_leftover_age: int = _max_leftover_age_ticks(leftovers, current_tick)
	var ledger: Ledger = world_ctx["ledger"]
	var unlimited_cash: bool = ledger.trader_allow_negative_buy
	var available_cash_raw: int = ledger.balance_of(fleet.owner_account_idx)
	var stay: int = _score_stay_ticks(world_ctx)
	var tpd: int = int(wcfg["ticks_per_day"])
	var min_vt: int = int(wcfg["min_voyage_ticks"])
	var money_scale: int = int(wcfg["money_scale"])
	var proj_ratio: Array = _config["voyage_consumption_projection_ratio"]
	var has_proj: bool = BigFrac.sign_of(proj_ratio) > 0
	var home_id: Variant = fleet.home_port_id
	var eff_speed: PackedInt64Array = _fleet_effective_speed(world_ctx, fleet)
	var sea_chart: SeaChart = world_ctx["sea_chart"]

	var reachable: Array = []
	for dest_id in _list_city_ids(world_ctx):
		if dest_id == port_id or not dest_intel_map.has(dest_id):
			continue
		Int128Math.clear_error()
		var sr_res: Dictionary = sea_chart.shortest_route(port_id, dest_id)
		Int128Math.clear_error()
		if not sr_res.get("ok", false):
			continue
		var vt_res: Dictionary = SeaChart.compute_voyage_ticks(sr_res["route"]["total"], eff_speed, min_vt)
		if not vt_res.get("ok", false):
			continue
		var t_ticks: int = int(vt_res["value"])
		if _leftover_would_expire_en_route(max_leftover_age, t_ticks):
			continue
		reachable.append([dest_id, t_ticks])

	if reachable.is_empty():
		return null

	var shortlist_size: int = (
		int((_advisor_config as Dictionary)["roamer_exact_shortlist_size"])
		if _advisor_enabled()
		else EXACT_SHORTLIST_SIZE
	)
	var has_burn: bool = _has_burn_memory_for_owner(fleet.owner_account_ref)
	var shortlisted: Array = []
	var count_qr_in_exact: bool = false

	if reachable.size() <= shortlist_size:
		shortlisted = reachable
		count_qr_in_exact = true
	else:
		var per_good_micro: Dictionary = _get_per_good_spaces_micro(wcfg)
		var def_sp_micro: int = _round_space_micro(_parse_space_bf(def_good_sp))
		var rem_space_micro: int = BigFrac.floor_int(
			BigFrac.mul(rem_space_bf, BigFrac.from_int(TraderRoutePlanner.SCREEN_SPACE_SCALE)))
		var screen_leftovers: Variant = _to_screen_leftovers(leftovers)
		var scored: Array = []
		for item in reachable:
			var dest_id: String = String(item[0])
			var t_ticks: int = int(item[1])
			var d_intel: TraderIntel.CityMarketIntel = dest_intel_map[dest_id]
			var lt_pair: Array = _lighterage_penalty_for(world_ctx, fleet, dest_id)
			var lt_ext: int = int(lt_pair[0])
			var lt_fee_raw: int = int(lt_pair[1])
			var v_days_s: int = 0
			if has_proj:
				v_days_s = BigFrac.floor_int(BigFrac.mul(
					BigFrac.make_ints(t_ticks * TraderRoutePlanner.SCREEN_DAYS_SCALE, tpd), proj_ratio))
			var scr: Dictionary = TraderRoutePlanner.fast_screen_route_int({
				"origin_intel": origin_intel,
				"dest_intel": d_intel,
				"remaining_space_micro": rem_space_micro,
				"available_cash_raw": available_cash_raw,
				"unlimited_cash": unlimited_cash,
				"per_good_spaces_micro": per_good_micro,
				"default_space_micro": def_sp_micro,
				"leftover_goods": screen_leftovers,
				"config": _config,
				"voyage_days_scaled": v_days_s,
				"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
			})
			_quick_reject_skips += int(scr["quick_rejects"])
			var est_eff_raw: int = int(scr["est_net_profit_raw"]) - lt_fee_raw
			if est_eff_raw > 0:
				var denom: int = t_ticks + stay + lt_ext
				var conf_bf: Array = _freshness_confidence_multiplier(d_intel, current_tick, tpd)
				var rank_bf: Array = BigFrac.div(
					BigFrac.mul(BigFrac.make_ints(est_eff_raw, money_scale), conf_bf),
					BigFrac.from_int(denom))
				var delivered_scr: Array = []
				if has_burn or (apply_home_priority and home_id != null and dest_id == String(home_id)):
					delivered_scr = _union_dict_keys(scr["est_buy_qty_raw"], scr["est_leftover_sold_raw"])
				if has_burn:
					rank_bf = BigFrac.mul(rank_bf, _route_burn_multiplier(fleet, dest_id, delivered_scr, current_tick))
				if apply_home_priority and home_id != null and dest_id == String(home_id):
					var v_days: Array = BigFrac.mul(BigFrac.make_ints(t_ticks, tpd), proj_ratio) if has_proj else BigFrac.zero()
					var prio_s: Dictionary = _home_port_priority_multiplier(
						d_intel, delivered_scr, v_days, BigFrac.make_ints(t_ticks, tpd))
					rank_bf = BigFrac.mul(rank_bf, prio_s["multiplier"])
				scored.append([rank_bf, t_ticks, dest_id])
		if scored.is_empty():
			return null
		scored.sort_custom(_screen_outbound_less)
		var take_cnt: int = mini(shortlist_size, scored.size())
		for sidx in range(take_cnt):
			shortlisted.append([String(scored[sidx][2]), int(scored[sidx][1])])
		count_qr_in_exact = false

	var exact_cands: Array = []
	var orig_idx: int = 0
	for item in shortlisted:
		var dest_id: String = String(item[0])
		var t_ticks: int = int(item[1])
		var d_intel: TraderIntel.CityMarketIntel = dest_intel_map[dest_id]
		var lt_pair: Array = _lighterage_penalty_for(world_ctx, fleet, dest_id)
		var lt_ext: int = int(lt_pair[0])
		var lt_fee_raw: int = int(lt_pair[1])
		var dest_ord_urgent_goods: Dictionary = {}
		var pr_res: Dictionary = TraderRoutePlanner.plan_trade_route({
			"origin_intel": origin_intel,
			"dest_intel": d_intel,
			"travel_ticks": t_ticks,
			"remaining_cargo_space": rem_space_bf,
			"available_cash_raw": available_cash_raw,
			"unlimited_cash": unlimited_cash,
			"per_good_spaces": per_good_sp,
			"default_good_cargo_space": def_good_sp,
			"leftover_goods": null if leftovers.is_empty() else leftovers,
			"config": _config,
			"port_min_stay_ticks": stay,
			"ticks_per_day": tpd,
			"dest_lighterage_extra_ticks": lt_ext,
			"dest_lighterage_fee_raw": lt_fee_raw,
			"dest_ordnance_urgent_goods": dest_ord_urgent_goods,
			"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
		})
		if not pr_res.get("ok", false):
			continue
		var plan: Dictionary = pr_res["plan"]
		if count_qr_in_exact:
			_quick_reject_skips += int(plan["quick_rejects"])
		if not bool(plan["qualifies"]):
			continue
		var conf_exact: Array = _freshness_confidence_multiplier(d_intel, current_tick, tpd)
		var rank_score: Array = BigFrac.mul(plan["score_per_tick"], conf_exact)
		var delivered_ex: Array = []
		if has_burn or (apply_home_priority and home_id != null and dest_id == String(home_id)):
			delivered_ex = _union_pair_keys(plan["buy_quantities"], plan["dest_leftover_sold"])
		if has_burn:
			rank_score = BigFrac.mul(rank_score, _route_burn_multiplier(fleet, dest_id, delivered_ex, current_tick))
		var is_prev_restock: bool = false
		if apply_home_priority and home_id != null and dest_id == String(home_id):
			var v_days_ex: Array = BigFrac.mul(BigFrac.make_ints(t_ticks, tpd), proj_ratio) if has_proj else BigFrac.zero()
			var prio_ex: Dictionary = _home_port_priority_multiplier(
				d_intel, delivered_ex, v_days_ex, BigFrac.make_ints(t_ticks, tpd))
			rank_score = BigFrac.mul(rank_score, prio_ex["multiplier"])
			is_prev_restock = bool(prio_ex["was_preventive"])
		var eff_net_raw: int = int(plan["expected_net_profit_raw"]) - lt_fee_raw
		exact_cands.append([rank_score, plan["score_per_tick"], eff_net_raw, int(plan["travel_ticks"]), orig_idx, plan, is_prev_restock])
		orig_idx += 1

	if exact_cands.is_empty():
		return null
	exact_cands.sort_custom(_exact_outbound_less)
	var scores: Array = []
	for ec in exact_cands:
		scores.append(ec[0])
	var disp_res: Dictionary = _select_dispersed_candidate_index(
		fleet.fleet_id, port_id, current_tick, DISPERSION_SALT_OUTBOUND, scores)
	var chosen_idx: int = int(disp_res["chosen_idx"])
	var was_dispersed: bool = bool(disp_res["was_dispersed"])
	var chosen_row: Array = exact_cands[chosen_idx]
	return {
		"plan": chosen_row[5],
		"rank_score": chosen_row[0],
		"was_dispersed": was_dispersed,
		"was_preventive": bool(chosen_row[6]),
	}


func _find_best_outbound_plan(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		current_tick: int,
		all_intel: Dictionary) -> Variant:
	var found: Variant = _find_best_outbound_plan_with_rank(
		world_ctx, fleet, port_id, current_tick, all_intel, all_intel, false)
	if found == null:
		return null
	return (found as Dictionary)["plan"]


func _find_best_reposition_candidate(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		current_tick: int,
		buy_intel_map: Dictionary,
		sell_intel_map: Dictionary,
		fixed_final_dest_id: Variant = null,
		apply_home_priority: bool = false) -> Variant:
	var wcfg: Dictionary = world_ctx["config"]
	var per_good_sp: Variant = wcfg.get("per_good_cargo_spaces", null)
	var def_good_sp: Variant = wcfg.get("default_good_cargo_space", [1, 1])
	var cap_bf: Array = BigFrac.from_int_frac(fleet.total_cargo_capacity)
	var ledger: Ledger = world_ctx["ledger"]
	var unlimited_cash: bool = ledger.trader_allow_negative_buy
	var available_cash_raw: int = ledger.balance_of(fleet.owner_account_idx)
	var city_ids: PackedStringArray = _list_city_ids(world_ctx)
	var stay: int = _score_stay_ticks(world_ctx)
	var tpd: int = int(wcfg["ticks_per_day"])
	var min_vt: int = int(wcfg["min_voyage_ticks"])
	var money_scale: int = int(wcfg["money_scale"])
	var proj_ratio: Array = _config["voyage_consumption_projection_ratio"]
	var has_proj: bool = BigFrac.sign_of(proj_ratio) > 0
	var home_id: Variant = fleet.home_port_id
	var eff_speed: PackedInt64Array = _fleet_effective_speed(world_ctx, fleet)
	var sea_chart: SeaChart = world_ctx["sea_chart"]

	var repo_pairs: Array = []
	for x_id in city_ids:
		if x_id == port_id or not buy_intel_map.has(x_id):
			continue
		var r_hx_tot: PackedInt64Array = _get_route_total_if(world_ctx, port_id, x_id)
		if r_hx_tot.is_empty():
			continue
		var vt_hx: Dictionary = SeaChart.compute_voyage_ticks(r_hx_tot, eff_speed, min_vt)
		if not vt_hx.get("ok", false):
			continue
		var t_hx: int = int(vt_hx["value"])
		var y_list: Array = [String(fixed_final_dest_id)] if fixed_final_dest_id != null else Array(city_ids)
		for y_v in y_list:
			var y_id: String = String(y_v)
			if y_id == x_id or not sell_intel_map.has(y_id):
				continue
			var r_xy_tot: PackedInt64Array = _get_route_total_if(world_ctx, x_id, y_id)
			if r_xy_tot.is_empty():
				continue
			var vt_xy: Dictionary = SeaChart.compute_voyage_ticks(r_xy_tot, eff_speed, min_vt)
			if not vt_xy.get("ok", false):
				continue
			repo_pairs.append([x_id, t_hx, y_id, int(vt_xy["value"])])

	if repo_pairs.is_empty():
		return null

	var has_burn: bool = _has_burn_memory_for_owner(fleet.owner_account_ref)
	var shortlisted_repo: Array = []
	var count_qr_in_exact: bool = false

	if repo_pairs.size() <= EXACT_SHORTLIST_SIZE:
		shortlisted_repo = repo_pairs
		count_qr_in_exact = true
	else:
		var per_good_micro: Dictionary = _get_per_good_spaces_micro(wcfg)
		var def_sp_micro: int = _round_space_micro(_parse_space_bf(def_good_sp))
		var cap_space_micro: int = BigFrac.floor_int(
			BigFrac.mul(cap_bf, BigFrac.from_int(TraderRoutePlanner.SCREEN_SPACE_SCALE)))
		var use_fast_prune: bool = (
			bool(_config.get("perf_enabled", false))
			and bool(_config.get("perf_enable_fast_candidate_pruning", false))
			and repo_pairs.size() > REPO_PRUNE_TOP_PAIRS
		)
		var active_repo_pairs: Array = repo_pairs
		if use_fast_prune:
			var x_items_map: Dictionary = {}
			var x_ka_map: Dictionary = {}
			var y_top_map: Dictionary = {}
			var y_kb_map: Dictionary = {}
			var max_t_xy_by_y: Dictionary = {}
			for pr_v in repo_pairs:
				var y_k: String = String(pr_v[2])
				var t_k: int = int(pr_v[3])
				if not max_t_xy_by_y.has(y_k) or t_k > int(max_t_xy_by_y[y_k]):
					max_t_xy_by_y[y_k] = t_k
			var qty_sc_p: int = int(wcfg["qty_scale"])
			var days_mul_p: int = TraderRoutePlanner.SCREEN_RATE_EXTRA * TraderRoutePlanner.SCREEN_DAYS_SCALE
			var sq_lim_p: int = Int128Math.SAFE_SQ_FACTOR_LIMIT
			var ub_cands: Array = []
			for pr_v in repo_pairs:
				var xp: String = String(pr_v[0])
				var t_hx_p: int = int(pr_v[1])
				var yp: String = String(pr_v[2])
				var t_xy_p: int = int(pr_v[3])
				if not x_items_map.has(xp):
					var xi: TraderIntel.CityMarketIntel = buy_intel_map[xp]
					var x_raw_list: Array
					if xi._repo_x_items_ready:
						x_raw_list = xi._repo_x_items_cache
					else:
						x_raw_list = []
						for gx in xi.list_tradable_goods():
							var sax: int = xi.stock_of(gx)
							if sax > 0:
								var pax: int = xi.spot_price_scaled(gx)
								var uspx: int = int(per_good_micro.get(gx, def_sp_micro))
								x_raw_list.append([gx, pax, uspx, sax])
						xi._repo_x_items_cache = x_raw_list
						xi._repo_x_items_ready = true
					var x_list: Array = []
					for xri in x_raw_list:
						var sax2: int = int(xri[3])
						var uspx2: int = int(xri[2])
						var sp_x: int = (sax2 * uspx2) / qty_sc_p if (sax2 <= sq_lim_p and uspx2 <= sq_lim_p) else Int128Math.mul_div_floor(sax2, uspx2, qty_sc_p)
						var sp_cap_x: int = mini(cap_space_micro, sp_x)
						if sp_cap_x > 0:
							x_list.append([xri[0], int(xri[1]), uspx2, sp_cap_x])
					x_items_map[xp] = x_list
					x_ka_map[xp] = xi.k_buy_scaled()
				var x_list_p: Array = x_items_map[xp]
				if x_list_p.is_empty():
					continue
				if not y_top_map.has(yp):
					var yi: TraderIntel.CityMarketIntel = sell_intel_map[yp]
					var kb_y: int = yi.k_sell_scaled()
					y_kb_map[yp] = kb_y
					var y_dict: Dictionary
					if kb_y <= 0:
						y_dict = {}
					elif not has_proj and yi._repo_y_top_no_proj_ready:
						y_dict = yi._repo_y_top_no_proj_cache
					else:
						y_dict = {}
						var max_v_s: int = 0
						if has_proj:
							max_v_s = BigFrac.floor_int(BigFrac.mul(
								BigFrac.make_ints(int(max_t_xy_by_y[yp]) * TraderRoutePlanner.SCREEN_DAYS_SCALE, tpd), proj_ratio))
						for gy in yi.list_tradable_goods():
							var sby: int = yi.stock_of(gy)
							var sby_min: int = sby
							if has_proj and max_v_s > 0:
								var ddy: int = yi.drawdown_sub_of(gy)
								if ddy > 0:
									var dd_sub_tot: int = (ddy * max_v_s) / days_mul_p if (ddy <= sq_lim_p and max_v_s <= sq_lim_p) else Int128Math.mul_div_floor(ddy, max_v_s, days_mul_p)
									sby_min = maxi(0, sby - dd_sub_tot)
							var pby: int = yi.spot_price_scaled(gy)
							if sby_min != sby and yi.is_five_band:
								pby = TraderIntel._Core.eval_int_knots(yi.knots_int_of(gy), yi.daily_sub_of(gy), sby_min)
							var ord_y: Array = yi.buy_orders_scaled_of(gy)
							if not ord_y.is_empty():
								var otop_y: int = int(ord_y[0][1])
								if otop_y > pby:
									pby = otop_y
							y_dict[gy] = pby
						if not has_proj:
							yi._repo_y_top_no_proj_cache = y_dict
							yi._repo_y_top_no_proj_ready = true
					y_top_map[yp] = y_dict
				var kb_yp: int = int(y_kb_map[yp])
				if kb_yp <= 0:
					continue
				var ka_xp: int = int(x_ka_map[xp])
				var y_d_p: Dictionary = y_top_map[yp]
				var best_ub_total: int = 0
				for xit in x_list_p:
					var gid_p: String = String(xit[0])
					if not y_d_p.has(gid_p):
						continue
					var pa_p: int = int(xit[1])
					var pb_p: int = int(y_d_p[gid_p])
					var diff_p: int = 0
					if pb_p >= 0 and pa_p >= 0 and pb_p <= sq_lim_p and pa_p <= sq_lim_p and kb_yp <= sq_lim_p and ka_xp <= sq_lim_p:
						diff_p = (pb_p * kb_yp - pa_p * ka_xp)
					else:
						diff_p = Int128Math.mul_div_floor(pb_p, kb_yp, 1) - Int128Math.mul_div_floor(pa_p, ka_xp, 1)
					if diff_p > 0:
						var sp_cap_p: int = int(xit[3])
						var usp_p: int = maxi(1, int(xit[2]))
						var g_ub: int = (diff_p * sp_cap_p) / usp_p if (diff_p <= sq_lim_p and sp_cap_p <= sq_lim_p) else Int128Math.mul_div_floor(diff_p, sp_cap_p, usp_p)
						if g_ub > best_ub_total:
							best_ub_total = g_ub
				if best_ub_total > 0:
					var tot_tp: int = maxi(1, t_hx_p + stay + t_xy_p + stay)
					var ub_rate: int = best_ub_total / tot_tp
					ub_cands.append([ub_rate, tot_tp, xp, t_hx_p, yp, t_xy_p])
			if ub_cands.is_empty():
				return null
			ub_cands.sort_custom(func(a: Array, b: Array) -> bool:
				if int(a[0]) != int(b[0]):
					return int(a[0]) > int(b[0])
				if int(a[1]) != int(b[1]):
					return int(a[1]) < int(b[1])
				if String(a[2]) != String(b[2]):
					return String(a[2]) < String(b[2])
				return String(a[4]) < String(b[4]))
			var keep_n: int = mini(REPO_PRUNE_TOP_PAIRS, ub_cands.size())
			var pruned_list: Array = []
			for ui in range(keep_n):
				var urow: Array = ub_cands[ui]
				pruned_list.append([String(urow[2]), int(urow[3]), String(urow[4]), int(urow[5])])
			active_repo_pairs = pruned_list
		var lt_cache: Dictionary = {}
		var conf_buy_cache: Dictionary = {}
		var conf_sell_cache: Dictionary = {}
		var v_days_cache: Dictionary = {}
		var scored_repo: Array = []
		for pair in active_repo_pairs:
			var x_id: String = String(pair[0])
			var t_hx: int = int(pair[1])
			var y_id: String = String(pair[2])
			var t_xy: int = int(pair[3])
			var lt_hx: Array
			if lt_cache.has(x_id):
				lt_hx = lt_cache[x_id]
			else:
				lt_hx = _lighterage_penalty_for(world_ctx, fleet, x_id)
				lt_cache[x_id] = lt_hx
			var lt_ext_hx: int = int(lt_hx[0])
			var lt_fee_hx_raw: int = int(lt_hx[1])
			var lt_xy: Array
			if lt_cache.has(y_id):
				lt_xy = lt_cache[y_id]
			else:
				lt_xy = _lighterage_penalty_for(world_ctx, fleet, y_id)
				lt_cache[y_id] = lt_xy
			var lt_ext_xy: int = int(lt_xy[0])
			var lt_fee_xy_raw: int = int(lt_xy[1])
			var v_xy_s: int = 0
			if has_proj:
				if v_days_cache.has(t_xy):
					v_xy_s = int(v_days_cache[t_xy])
				else:
					v_xy_s = BigFrac.floor_int(BigFrac.mul(
						BigFrac.make_ints(t_xy * TraderRoutePlanner.SCREEN_DAYS_SCALE, tpd), proj_ratio))
					v_days_cache[t_xy] = v_xy_s
			var cash_after_hx: int = maxi(0, available_cash_raw - lt_fee_hx_raw)
			var scr: Dictionary = TraderRoutePlanner.fast_screen_route_int_direct(
				buy_intel_map[x_id],
				sell_intel_map[y_id],
				cap_space_micro,
				cash_after_hx,
				unlimited_cash,
				per_good_micro,
				def_sp_micro,
				null,
				_config,
				v_xy_s,
				false,
				_max_goods_per_dispatch_for_fleet(world_ctx, fleet))
			_quick_reject_skips += int(scr["quick_rejects"])
			var est_eff_raw: int = int(scr["est_net_profit_raw"]) - lt_fee_hx_raw - lt_fee_xy_raw
			if est_eff_raw > 0:
				var tot_t: int = t_hx + stay + lt_ext_hx + t_xy + stay + lt_ext_xy
				var cx: Array
				if conf_buy_cache.has(x_id):
					cx = conf_buy_cache[x_id]
				else:
					cx = _freshness_confidence_multiplier(buy_intel_map[x_id], current_tick, tpd)
					conf_buy_cache[x_id] = cx
				var cy: Array
				if conf_sell_cache.has(y_id):
					cy = conf_sell_cache[y_id]
				else:
					cy = _freshness_confidence_multiplier(sell_intel_map[y_id], current_tick, tpd)
					conf_sell_cache[y_id] = cy
				var conf_repo: Array = cx if BigFrac.cmp(cx, cy) <= 0 else cy
				var rank_bf: Array = BigFrac.div(
					BigFrac.mul(BigFrac.make_ints(est_eff_raw, money_scale), conf_repo),
					BigFrac.from_int(tot_t))
				var buy_gids: Array = []
				if has_burn or (apply_home_priority and home_id != null and y_id == String(home_id)):
					buy_gids = (scr["est_buy_qty_raw"] as Dictionary).keys()
					buy_gids.sort()
				if has_burn:
					rank_bf = BigFrac.mul(rank_bf, _route_burn_multiplier(fleet, y_id, buy_gids, current_tick))
				if apply_home_priority and home_id != null and y_id == String(home_id):
					var v_xy_days: Array = BigFrac.mul(BigFrac.make_ints(t_xy, tpd), proj_ratio) if has_proj else BigFrac.zero()
					var prio_s: Dictionary = _home_port_priority_multiplier(
						sell_intel_map[y_id],
						buy_gids,
						v_xy_days,
						BigFrac.make_ints(t_hx + stay + lt_ext_hx + t_xy, tpd))
					rank_bf = BigFrac.mul(rank_bf, prio_s["multiplier"])
				scored_repo.append([rank_bf, tot_t, x_id, t_hx, y_id, t_xy])
		if scored_repo.is_empty():
			return null
		scored_repo.sort_custom(_screen_repo_less)
		var take_cnt: int = mini(EXACT_SHORTLIST_SIZE, scored_repo.size())
		for sidx in range(take_cnt):
			var row: Array = scored_repo[sidx]
			shortlisted_repo.append([String(row[2]), int(row[3]), String(row[4]), int(row[5])])
		count_qr_in_exact = false

	var best_x: String = ""
	var best_y: String = ""
	var best_plan_xy: Dictionary = {}
	var best_rank_score: Array = BigFrac.zero()
	var best_prev_restock: bool = false
	var best_key: Variant = null

	for pair in shortlisted_repo:
		var x_id: String = String(pair[0])
		var t_hx: int = int(pair[1])
		var y_id: String = String(pair[2])
		var t_xy: int = int(pair[3])
		var lt_hx: Array = _lighterage_penalty_for(world_ctx, fleet, x_id)
		var lt_ext_hx: int = int(lt_hx[0])
		var lt_fee_hx_raw: int = int(lt_hx[1])
		var lt_xy: Array = _lighterage_penalty_for(world_ctx, fleet, y_id)
		var lt_ext_xy: int = int(lt_xy[0])
		var lt_fee_xy_raw: int = int(lt_xy[1])
		var avail_cash_x_raw: int = maxi(0, available_cash_raw - lt_fee_hx_raw)
		var pr_xy: Dictionary = TraderRoutePlanner.plan_trade_route({
			"origin_intel": buy_intel_map[x_id],
			"dest_intel": sell_intel_map[y_id],
			"travel_ticks": t_xy,
			"remaining_cargo_space": cap_bf,
			"available_cash_raw": avail_cash_x_raw,
			"unlimited_cash": unlimited_cash,
			"per_good_spaces": per_good_sp,
			"default_good_cargo_space": def_good_sp,
			"leftover_goods": null,
			"config": _config,
			"port_min_stay_ticks": stay,
			"ticks_per_day": tpd,
			"dest_lighterage_extra_ticks": lt_ext_xy,
			"dest_lighterage_fee_raw": lt_fee_xy_raw,
			"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
		})
		if not pr_xy.get("ok", false):
			continue
		var plan_xy: Dictionary = pr_xy["plan"]
		if count_qr_in_exact:
			_quick_reject_skips += int(plan_xy["quick_rejects"])
		if not bool(plan_xy["qualifies"]):
			continue
		var eff_repo_net_raw: int = int(plan_xy["expected_net_profit_raw"]) - lt_fee_xy_raw - lt_fee_hx_raw
		if eff_repo_net_raw <= 0:
			continue
		var total_ticks: int = t_hx + stay + lt_ext_hx + t_xy + stay + lt_ext_xy
		var raw_repo_score: Array = BigFrac.div(
			BigFrac.make_ints(eff_repo_net_raw, money_scale),
			BigFrac.from_int(total_ticks))
		var cx_ex: Array = _freshness_confidence_multiplier(buy_intel_map[x_id], current_tick, tpd)
		var cy_ex: Array = _freshness_confidence_multiplier(sell_intel_map[y_id], current_tick, tpd)
		var conf_repo_ex: Array = cx_ex if BigFrac.cmp(cx_ex, cy_ex) <= 0 else cy_ex
		var rank_score: Array = BigFrac.mul(raw_repo_score, conf_repo_ex)
		var xy_gids: Array = []
		if has_burn or (apply_home_priority and home_id != null and y_id == String(home_id)):
			xy_gids = _pairs_first_keys(plan_xy["buy_quantities"])
		if has_burn:
			rank_score = BigFrac.mul(rank_score, _route_burn_multiplier(fleet, y_id, xy_gids, current_tick))
		var is_prev_restock: bool = false
		if apply_home_priority and home_id != null and y_id == String(home_id):
			var v_xy_days_ex: Array = BigFrac.mul(BigFrac.make_ints(t_xy, tpd), proj_ratio) if has_proj else BigFrac.zero()
			var prio_ex: Dictionary = _home_port_priority_multiplier(
				sell_intel_map[y_id],
				xy_gids,
				v_xy_days_ex,
				BigFrac.make_ints(t_hx + stay + lt_ext_hx + t_xy, tpd))
			rank_score = BigFrac.mul(rank_score, prio_ex["multiplier"])
			is_prev_restock = bool(prio_ex["was_preventive"])
		var cand_key: Array = [rank_score, raw_repo_score, eff_repo_net_raw, -total_ticks]
		if best_key == null or _cand_key4_gt(cand_key, best_key as Array):
			best_x = x_id
			best_y = y_id
			best_plan_xy = plan_xy
			best_rank_score = rank_score
			best_prev_restock = is_prev_restock
			best_key = cand_key

	if best_x.is_empty() or best_y.is_empty():
		return null
	return {
		"x_id": best_x,
		"y_id": best_y,
		"plan": best_plan_xy,
		"rank_score": best_rank_score,
		"was_preventive": best_prev_restock,
	}


func _execute_reposition_plan(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		current_tick: int,
		raw_intel: Dictionary,
		sell_intel: Dictionary,
		repo_res: Dictionary,
		all_events: Array) -> bool:
	var fid: String = fleet.fleet_id
	var home_id: Variant = fleet.home_port_id
	var x_id: String = String(repo_res["x_id"])
	var y_id: String = String(repo_res["y_id"])
	var plan_xy: Dictionary = repo_res["plan"]
	var repo_prev_restock: bool = bool(repo_res["was_preventive"])
	var xy_buys: Array = plan_xy["buy_quantities"]
	if not xy_buys.is_empty():
		if home_id != null and y_id == String(home_id):
			_planned_returns[fid] = [String(home_id), x_id, _pairs_to_dict(xy_buys)]
		elif BigFrac.sign_of(_config["reposition_origin_reservation_ratio"]) > 0:
			_planned_reposition_buys[fid] = [y_id, x_id, _pairs_to_dict(xy_buys)]

	if bool(_config["allow_reposition_piggyback_cargo"]) and raw_intel.has(port_id) and sell_intel.has(x_id):
		var sea_chart: SeaChart = world_ctx["sea_chart"]
		Int128Math.clear_error()
		var r_ax_res: Dictionary = sea_chart.shortest_route(port_id, x_id)
		Int128Math.clear_error()
		if r_ax_res.get("ok", false):
			var wcfg: Dictionary = world_ctx["config"]
			var vt_ax: Dictionary = SeaChart.compute_voyage_ticks(
				r_ax_res["route"]["total"], _fleet_effective_speed(world_ctx, fleet), int(wcfg["min_voyage_ticks"]))
			if vt_ax.get("ok", false):
				var t_ax: int = int(vt_ax["value"])
				var lt_ax: Array = _lighterage_penalty_for(world_ctx, fleet, x_id)
				var per_good_sp: Variant = wcfg.get("per_good_cargo_spaces", null)
				var def_good_sp: Variant = wcfg.get("default_good_cargo_space", [1, 1])
				var ledger: Ledger = world_ctx["ledger"]
				var pb_res: Dictionary = TraderRoutePlanner.plan_trade_route({
					"origin_intel": raw_intel[port_id],
					"dest_intel": sell_intel[x_id],
					"travel_ticks": t_ax,
					"remaining_cargo_space": fleet.remaining_cargo_space_big(per_good_sp, def_good_sp),
					"available_cash_raw": ledger.balance_of(fleet.owner_account_idx),
					"unlimited_cash": ledger.trader_allow_negative_buy,
					"per_good_spaces": per_good_sp,
					"default_good_cargo_space": def_good_sp,
					"leftover_goods": null,
					"config": _config,
					"port_min_stay_ticks": _score_stay_ticks(world_ctx),
					"ticks_per_day": int(wcfg["ticks_per_day"]),
					"dest_lighterage_extra_ticks": int(lt_ax[0]),
					"dest_lighterage_fee_raw": int(lt_ax[1]),
					"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
				})
				if pb_res.get("ok", false):
					var pb_plan: Dictionary = pb_res["plan"]
					if bool(pb_plan["qualifies"]) and _execute_outbound_plan(
						world_ctx, fleet, port_id, current_tick, pb_plan, all_events, true):
						return true

	_depart_fleet_tracked(
		world_ctx, fleet, x_id, current_tick, DISPATCH_REPOSITION, false, 0, false, repo_prev_restock)
	return true


func _try_dispatch_home_port(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		home_id: String,
		current_tick: int,
		raw_intel: Dictionary,
		sell_intel: Dictionary,
		future_buy_intel: Dictionary,
		all_events: Array) -> bool:
	var fid: String = fleet.fleet_id
	if not raw_intel.has(home_id) or not sell_intel.has(home_id):
		return false
	var wcfg: Dictionary = world_ctx["config"]
	var per_good_sp: Variant = wcfg.get("per_good_cargo_spaces", null)
	var def_good_sp: Variant = wcfg.get("default_good_cargo_space", [1, 1])
	var leftovers: Dictionary = _leftover_snapshot(fleet)
	var max_leftover_age: int = _max_leftover_age_ticks(leftovers, current_tick)
	var is_hold_empty: bool = leftovers.is_empty()
	var rem_space_bf: Array = fleet.remaining_cargo_space_big(per_good_sp, def_good_sp)
	var cap_bf: Array = BigFrac.from_int_frac(fleet.total_cargo_capacity)
	var ledger: Ledger = world_ctx["ledger"]
	var unlimited_cash: bool = ledger.trader_allow_negative_buy
	var available_cash_raw: int = ledger.balance_of(fleet.owner_account_idx)
	var stay: int = _score_stay_ticks(world_ctx)
	var tpd: int = int(wcfg["ticks_per_day"])
	var min_vt: int = int(wcfg["min_voyage_ticks"])
	var proj_ratio: Array = _config["voyage_consumption_projection_ratio"]
	var has_proj: bool = BigFrac.sign_of(proj_ratio) > 0
	var qty_scale: int = int(wcfg["qty_scale"])
	var money_scale: int = int(wcfg["money_scale"])

	var per_good_micro: Dictionary = _get_per_good_spaces_micro(wcfg)
	var def_sp_micro: int = _round_space_micro(_parse_space_bf(def_good_sp))
	var rem_space_micro: int = BigFrac.floor_int(
		BigFrac.mul(rem_space_bf, BigFrac.from_int(TraderRoutePlanner.SCREEN_SPACE_SCALE)))
	var cap_space_micro: int = BigFrac.floor_int(
		BigFrac.mul(cap_bf, BigFrac.from_int(TraderRoutePlanner.SCREEN_SPACE_SCALE)))
	var screen_leftovers: Variant = _to_screen_leftovers(leftovers)

	var has_burn: bool = _has_burn_memory_for_owner(fleet.owner_account_ref)
	var eff_speed: PackedInt64Array = _fleet_effective_speed(world_ctx, fleet)
	var sea_chart: SeaChart = world_ctx["sea_chart"]

	var scored_b: Array = []
	for dest_id in _list_city_ids(world_ctx):
		if dest_id == home_id or not sell_intel.has(dest_id) or not future_buy_intel.has(dest_id):
			continue
		Int128Math.clear_error()
		var r_hb_res: Dictionary = sea_chart.shortest_route(home_id, dest_id)
		Int128Math.clear_error()
		if not r_hb_res.get("ok", false):
			continue
		var vt_hb: Dictionary = SeaChart.compute_voyage_ticks(r_hb_res["route"]["total"], eff_speed, min_vt)
		if not vt_hb.get("ok", false):
			continue
		var t_hb: int = int(vt_hb["value"])
		if _leftover_would_expire_en_route(max_leftover_age, t_hb):
			continue

		var t_bh: int = NO_TICK
		Int128Math.clear_error()
		var r_bh_res: Dictionary = sea_chart.shortest_route(dest_id, home_id)
		Int128Math.clear_error()
		if r_bh_res.get("ok", false):
			var vt_bh: Dictionary = SeaChart.compute_voyage_ticks(r_bh_res["route"]["total"], eff_speed, min_vt)
			if vt_bh.get("ok", false):
				t_bh = int(vt_bh["value"])

		var lt_hb: Array = _lighterage_penalty_for(world_ctx, fleet, dest_id)
		var lt_ext_hb: int = int(lt_hb[0])
		var lt_fee_hb_raw: int = int(lt_hb[1])
		var lt_ext_bh: int = 0
		var lt_fee_bh_raw: int = 0
		if t_bh > 0:
			var lt_bh: Array = _lighterage_penalty_for(world_ctx, fleet, home_id)
			lt_ext_bh = int(lt_bh[0])
			lt_fee_bh_raw = int(lt_bh[1])

		var v_hb_s: int = 0
		if has_proj:
			v_hb_s = BigFrac.floor_int(BigFrac.mul(
				BigFrac.make_ints(t_hb * TraderRoutePlanner.SCREEN_DAYS_SCALE, tpd), proj_ratio))
		var scr_out: Dictionary = TraderRoutePlanner.fast_screen_route_int({
			"origin_intel": raw_intel[home_id],
			"dest_intel": sell_intel[dest_id],
			"remaining_space_micro": rem_space_micro,
			"available_cash_raw": available_cash_raw,
			"unlimited_cash": unlimited_cash,
			"per_good_spaces_micro": per_good_micro,
			"default_space_micro": def_sp_micro,
			"leftover_goods": screen_leftovers,
			"config": _config,
			"voyage_days_scaled": v_hb_s,
			"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
		})
		_quick_reject_skips += int(scr_out["quick_rejects"])
		var est_out_eff_raw: int = int(scr_out["est_net_profit_raw"]) - lt_fee_hb_raw
		var out_ok: bool = est_out_eff_raw > 0

		var est_ret_leg_eff_raw: int = 0
		var ret_proj_t: int = 0
		var scr_ret_buys: Dictionary = {}
		if t_bh > 0:
			ret_proj_t = t_hb + stay + lt_ext_hb + t_bh
			var v_ret_s: int = 0
			if has_proj:
				v_ret_s = BigFrac.floor_int(BigFrac.mul(
					BigFrac.make_ints(ret_proj_t * TraderRoutePlanner.SCREEN_DAYS_SCALE, tpd), proj_ratio))
			var cash_at_dest_s: int = maxi(0, available_cash_raw + (est_out_eff_raw if out_ok else -lt_fee_hb_raw))
			var scr_ret: Dictionary = TraderRoutePlanner.fast_screen_route_int({
				"origin_intel": future_buy_intel[dest_id],
				"dest_intel": sell_intel[home_id],
				"remaining_space_micro": cap_space_micro,
				"available_cash_raw": cash_at_dest_s,
				"unlimited_cash": unlimited_cash,
				"per_good_spaces_micro": per_good_micro,
				"default_space_micro": def_sp_micro,
				"leftover_goods": null,
				"config": _config,
				"voyage_days_scaled": v_ret_s,
				"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
			})
			_quick_reject_skips += int(scr_ret["quick_rejects"])
			est_ret_leg_eff_raw = int(scr_ret["est_net_profit_raw"]) - lt_fee_bh_raw
			scr_ret_buys = scr_ret["est_buy_qty_raw"]

		var ret_ok: bool = (
			t_bh > 0
			and est_ret_leg_eff_raw > 0
			and (out_ok or (is_hold_empty and (est_ret_leg_eff_raw - lt_fee_hb_raw) > 0))
		)

		var conf_b: Array = _freshness_confidence_multiplier(sell_intel[dest_id], current_tick, tpd)
		var conf_ret_b: Array = _freshness_confidence_multiplier(future_buy_intel[dest_id], current_tick, tpd)
		var burn_out: Array = BigFrac.one()
		if has_burn and out_ok:
			var out_scr_goods: Array = _union_dict_keys(scr_out["est_buy_qty_raw"], scr_out["est_leftover_sold_raw"])
			burn_out = _route_burn_multiplier(fleet, dest_id, out_scr_goods, current_tick)
		var ret_scr_goods: Array = []
		if ret_ok:
			ret_scr_goods = scr_ret_buys.keys()
			ret_scr_goods.sort()
		var burn_ret: Array = _route_burn_multiplier(fleet, home_id, ret_scr_goods, current_tick) if (has_burn and ret_ok) else BigFrac.one()

		if ret_ok and t_bh > 0:
			var ret_v_days: Array = BigFrac.mul(BigFrac.make_ints(ret_proj_t, tpd), proj_ratio) if has_proj else BigFrac.zero()
			var prio_s: Dictionary = _home_port_priority_multiplier(
				sell_intel[home_id], ret_scr_goods, ret_v_days, BigFrac.make_ints(ret_proj_t, tpd))
			var ret_mult: Array = prio_s["multiplier"]
			var denom: int = t_hb + stay + lt_ext_hb + t_bh + stay + lt_ext_bh
			var ret_term: Array = BigFrac.mul(
				BigFrac.mul(BigFrac.mul(BigFrac.make_ints(est_ret_leg_eff_raw, money_scale), conf_ret_b), ret_mult),
				burn_ret)
			var num_bf: Array
			if out_ok:
				var out_term: Array = BigFrac.mul(
					BigFrac.mul(BigFrac.make_ints(est_out_eff_raw, money_scale), conf_b), burn_out)
				num_bf = BigFrac.add(out_term, ret_term)
			else:
				num_bf = BigFrac.sub(ret_term, BigFrac.make_ints(lt_fee_hb_raw, money_scale))
			var rank_bf: Array = BigFrac.div(num_bf, BigFrac.from_int(denom))
			if BigFrac.sign_of(rank_bf) > 0:
				scored_b.append([rank_bf, t_hb, dest_id, t_hb, t_bh])
		elif out_ok:
			var rank_bf2: Array = BigFrac.div(
				BigFrac.mul(BigFrac.mul(BigFrac.make_ints(est_out_eff_raw, money_scale), conf_b), burn_out),
				BigFrac.from_int(t_hb + stay + lt_ext_hb))
			scored_b.append([rank_bf2, t_hb, dest_id, t_hb, t_bh])

	if scored_b.is_empty():
		return false

	scored_b.sort_custom(_screen_round_trip_less)
	var take_b: int = mini(ROUND_TRIP_SHORTLIST_SIZE, scored_b.size())

	var candidates: Array = []
	var orig_idx: int = 0
	for sidx in range(take_b):
		var srow: Array = scored_b[sidx]
		var dest_id: String = String(srow[2])
		var t_hb: int = int(srow[3])
		var t_bh: int = int(srow[4])
		var lt_hb: Array = _lighterage_penalty_for(world_ctx, fleet, dest_id)
		var lt_ext_hb: int = int(lt_hb[0])
		var lt_fee_hb_raw: int = int(lt_hb[1])
		var lt_ext_bh: int = 0
		var lt_fee_bh_raw: int = 0
		if t_bh > 0:
			var lt_bh: Array = _lighterage_penalty_for(world_ctx, fleet, home_id)
			lt_ext_bh = int(lt_bh[0])
			lt_fee_bh_raw = int(lt_bh[1])

		var out_res: Dictionary = TraderRoutePlanner.plan_trade_route({
			"origin_intel": raw_intel[home_id],
			"dest_intel": sell_intel[dest_id],
			"travel_ticks": t_hb,
			"remaining_cargo_space": rem_space_bf,
			"available_cash_raw": available_cash_raw,
			"unlimited_cash": unlimited_cash,
			"per_good_spaces": per_good_sp,
			"default_good_cargo_space": def_good_sp,
			"leftover_goods": null if leftovers.is_empty() else leftovers,
			"config": _config,
			"port_min_stay_ticks": stay,
			"ticks_per_day": tpd,
			"dest_lighterage_extra_ticks": lt_ext_hb,
			"dest_lighterage_fee_raw": lt_fee_hb_raw,
			"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
		})
		if not out_res.get("ok", false):
			continue
		var out_plan: Dictionary = out_res["plan"]
		var out_qual: bool = bool(out_plan["qualifies"])

		var ret_plan: Variant = null
		var sell_h_after: TraderIntel.CityMarketIntel = sell_intel[home_id]
		var ret_proj_t_exact: int = 0
		if t_bh > 0 and (out_qual or is_hold_empty):
			ret_proj_t_exact = t_hb + stay + lt_ext_hb + t_bh
			var b_after: TraderIntel.CityMarketIntel
			var cash_at_b_raw: int
			var ret_rem_space: Array
			if out_qual:
				var h_deltas: Dictionary = {}
				for pair in (out_plan["buy_quantities"] as Array):
					h_deltas[String(pair[0])] = -int(pair[1])
				sell_h_after = TraderRoutePlanner.clone_intel_with_stock_deltas(sell_intel[home_id], h_deltas)
				var b_deltas: Dictionary = {}
				for pair in (out_plan["buy_quantities"] as Array):
					var gid_b: String = String(pair[0])
					b_deltas[gid_b] = int(b_deltas.get(gid_b, 0)) + int(pair[1])
				for pair in (out_plan["dest_leftover_sold"] as Array):
					var gid_l: String = String(pair[0])
					b_deltas[gid_l] = int(b_deltas.get(gid_l, 0)) + int(pair[1])
				b_after = TraderRoutePlanner.clone_intel_with_stock_deltas(future_buy_intel[dest_id], b_deltas)
				cash_at_b_raw = maxi(
					0,
					available_cash_raw
					+ int(out_plan["expected_new_profit_raw"])
					+ int(out_plan["expected_leftover_sell_net_raw"])
					- lt_fee_hb_raw)
				var unsold_sp: Array = _leftover_unsold_space_bf(
					leftovers, out_plan["dest_leftover_sold"], qty_scale, per_good_sp, def_good_sp)
				ret_rem_space = BigFrac.max_val(BigFrac.zero(), BigFrac.sub(cap_bf, unsold_sp))
			else:
				b_after = future_buy_intel[dest_id]
				cash_at_b_raw = maxi(0, available_cash_raw - lt_fee_hb_raw)
				ret_rem_space = cap_bf

			var ret_res: Dictionary = TraderRoutePlanner.plan_trade_route({
				"origin_intel": b_after,
				"dest_intel": sell_h_after,
				"travel_ticks": t_bh,
				"remaining_cargo_space": ret_rem_space,
				"available_cash_raw": cash_at_b_raw,
				"unlimited_cash": unlimited_cash,
				"per_good_spaces": per_good_sp,
				"default_good_cargo_space": def_good_sp,
				"leftover_goods": null,
				"config": _config,
				"port_min_stay_ticks": stay,
				"ticks_per_day": tpd,
				"projection_ticks": ret_proj_t_exact,
				"dest_lighterage_extra_ticks": lt_ext_bh,
				"dest_lighterage_fee_raw": lt_fee_bh_raw,
				"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
			})
			if ret_res.get("ok", false):
				ret_plan = ret_res["plan"]

		var conf_b_ex: Array = _freshness_confidence_multiplier(sell_intel[dest_id], current_tick, tpd)
		var conf_ret_b_ex: Array = _freshness_confidence_multiplier(future_buy_intel[dest_id], current_tick, tpd)
		var burn_out_ex: Array = BigFrac.one()
		if has_burn and out_qual:
			burn_out_ex = _route_burn_multiplier(
				fleet,
				dest_id,
				_union_pair_keys(out_plan["buy_quantities"], out_plan["dest_leftover_sold"]),
				current_tick)
		var ret_qual: bool = ret_plan != null and bool((ret_plan as Dictionary)["qualifies"])
		var burn_ret_ex: Array = BigFrac.one()
		if has_burn and ret_qual:
			burn_ret_ex = _route_burn_multiplier(
				fleet, home_id, _pairs_first_keys((ret_plan as Dictionary)["buy_quantities"]), current_tick)

		var rank_score: Array
		var total_net_raw: int
		var rt_ticks: int
		var is_empty_fetch: bool = false
		var is_prev_restock: bool = false

		if out_qual and ret_qual and t_bh > 0:
			var rplan_d: Dictionary = ret_plan
			var ret_goods: Array = _pairs_first_keys(rplan_d["buy_quantities"])
			var ret_v_days_ex: Array = BigFrac.mul(BigFrac.make_ints(ret_proj_t_exact, tpd), proj_ratio) if has_proj else BigFrac.zero()
			var prio_ex: Dictionary = _home_port_priority_multiplier(
				sell_h_after, ret_goods, ret_v_days_ex, BigFrac.make_ints(ret_proj_t_exact, tpd))
			var mult_ex: Array = prio_ex["multiplier"]
			is_prev_restock = bool(prio_ex["was_preventive"])
			var out_eff_raw: int = int(out_plan["expected_net_profit_raw"]) - lt_fee_hb_raw
			var ret_eff_raw: int = int(rplan_d["expected_net_profit_raw"]) - lt_fee_bh_raw
			rt_ticks = t_hb + stay + lt_ext_hb + t_bh + stay + lt_ext_bh
			var num_ex: Array = BigFrac.add(
				BigFrac.mul(BigFrac.mul(BigFrac.make_ints(out_eff_raw, money_scale), conf_b_ex), burn_out_ex),
				BigFrac.mul(BigFrac.mul(BigFrac.mul(BigFrac.make_ints(ret_eff_raw, money_scale), conf_ret_b_ex), mult_ex), burn_ret_ex))
			rank_score = BigFrac.div(num_ex, BigFrac.from_int(rt_ticks))
			total_net_raw = out_eff_raw + ret_eff_raw
		elif out_qual:
			rank_score = BigFrac.mul(BigFrac.mul(out_plan["score_per_tick"], conf_b_ex), burn_out_ex)
			total_net_raw = int(out_plan["expected_net_profit_raw"]) - lt_fee_hb_raw
			rt_ticks = t_hb + stay + lt_ext_hb
			ret_plan = null
		elif not out_qual and is_hold_empty and ret_qual and t_bh > 0:
			var rplan_e: Dictionary = ret_plan
			var ret_eff_raw_e: int = int(rplan_e["expected_net_profit_raw"]) - lt_fee_bh_raw
			total_net_raw = ret_eff_raw_e - lt_fee_hb_raw
			if total_net_raw <= 0:
				continue
			var ret_goods_e: Array = _pairs_first_keys(rplan_e["buy_quantities"])
			var ret_v_days_e: Array = BigFrac.mul(BigFrac.make_ints(ret_proj_t_exact, tpd), proj_ratio) if has_proj else BigFrac.zero()
			var prio_e: Dictionary = _home_port_priority_multiplier(
				sell_h_after, ret_goods_e, ret_v_days_e, BigFrac.make_ints(ret_proj_t_exact, tpd))
			var mult_e: Array = prio_e["multiplier"]
			is_prev_restock = bool(prio_e["was_preventive"])
			rt_ticks = t_hb + stay + lt_ext_hb + t_bh + stay + lt_ext_bh
			var num_e: Array = BigFrac.sub(
				BigFrac.mul(BigFrac.mul(BigFrac.mul(BigFrac.make_ints(ret_eff_raw_e, money_scale), conf_ret_b_ex), mult_e), burn_ret_ex),
				BigFrac.make_ints(lt_fee_hb_raw, money_scale))
			rank_score = BigFrac.div(num_e, BigFrac.from_int(rt_ticks))
			if BigFrac.sign_of(rank_score) <= 0:
				continue
			is_empty_fetch = true
		else:
			continue

		candidates.append([rank_score, total_net_raw, -rt_ticks, orig_idx, dest_id, out_plan, ret_plan, is_empty_fetch, is_prev_restock])
		orig_idx += 1

	if candidates.is_empty():
		return false

	candidates.sort_custom(_exact_home_rt_less)
	var cand_scores: Array = []
	for cand in candidates:
		cand_scores.append(cand[0])
	var disp_rt: Dictionary = _select_dispersed_candidate_index(
		fid, home_id, current_tick, DISPERSION_SALT_HOME_RT, cand_scores)
	var c_idx: int = int(disp_rt["chosen_idx"])
	var was_disp: bool = bool(disp_rt["was_dispersed"])
	var chosen: Array = candidates[c_idx]
	var chosen_dest: String = String(chosen[4])
	var chosen_out: Dictionary = chosen[5]
	var chosen_ret: Variant = chosen[6]
	var chosen_empty_fetch: bool = bool(chosen[7])
	var chosen_prev_restock: bool = bool(chosen[8])

	if chosen_ret != null and not ((chosen_ret as Dictionary)["buy_quantities"] as Array).is_empty():
		_planned_returns[fid] = [home_id, chosen_dest, _pairs_to_dict((chosen_ret as Dictionary)["buy_quantities"])]
	if chosen_empty_fetch:
		_depart_fleet_tracked(
			world_ctx, fleet, chosen_dest, current_tick, DISPATCH_REPOSITION, false, 0, was_disp, chosen_prev_restock)
		return true

	var dispatched: bool = _execute_outbound_plan(
		world_ctx, fleet, home_id, current_tick, chosen_out, all_events, false, was_disp, chosen_prev_restock)
	if not dispatched:
		_planned_returns.erase(fid)
	return dispatched


func _try_dispatch_forced_2hop_return(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		home_id: String,
		current_tick: int,
		raw_intel: Dictionary,
		sell_intel: Dictionary,
		future_buy_intel: Dictionary,
		all_events: Array) -> bool:
	var fid: String = fleet.fleet_id
	if not raw_intel.has(port_id) or not sell_intel.has(home_id):
		return false
	var wcfg: Dictionary = world_ctx["config"]
	var per_good_sp: Variant = wcfg.get("per_good_cargo_spaces", null)
	var def_good_sp: Variant = wcfg.get("default_good_cargo_space", [1, 1])
	var leftovers: Dictionary = _leftover_snapshot(fleet)
	var max_leftover_age: int = _max_leftover_age_ticks(leftovers, current_tick)
	var is_hold_empty: bool = leftovers.is_empty()
	var rem_space_bf: Array = fleet.remaining_cargo_space_big(per_good_sp, def_good_sp)
	var cap_bf: Array = BigFrac.from_int_frac(fleet.total_cargo_capacity)
	var ledger: Ledger = world_ctx["ledger"]
	var unlimited_cash: bool = ledger.trader_allow_negative_buy
	var available_cash_raw: int = ledger.balance_of(fleet.owner_account_idx)
	var stay: int = _score_stay_ticks(world_ctx)
	var tpd: int = int(wcfg["ticks_per_day"])
	var min_vt: int = int(wcfg["min_voyage_ticks"])
	var proj_ratio: Array = _config["voyage_consumption_projection_ratio"]
	var has_proj: bool = BigFrac.sign_of(proj_ratio) > 0
	var qty_scale: int = int(wcfg["qty_scale"])
	var money_scale: int = int(wcfg["money_scale"])

	var per_good_micro: Dictionary = _get_per_good_spaces_micro(wcfg)
	var def_sp_micro: int = _round_space_micro(_parse_space_bf(def_good_sp))
	var rem_space_micro: int = BigFrac.floor_int(
		BigFrac.mul(rem_space_bf, BigFrac.from_int(TraderRoutePlanner.SCREEN_SPACE_SCALE)))
	var cap_space_micro: int = BigFrac.floor_int(
		BigFrac.mul(cap_bf, BigFrac.from_int(TraderRoutePlanner.SCREEN_SPACE_SCALE)))
	var screen_leftovers: Variant = _to_screen_leftovers(leftovers)

	var conf_h: Array = _freshness_confidence_multiplier(sell_intel[home_id], current_tick, tpd)
	var eff_speed: PackedInt64Array = _fleet_effective_speed(world_ctx, fleet)
	var sea_chart: SeaChart = world_ctx["sea_chart"]

	var scored_x: Array = []
	for x_id in _list_city_ids(world_ctx):
		if x_id == port_id or x_id == home_id or not sell_intel.has(x_id) or not future_buy_intel.has(x_id):
			continue
		Int128Math.clear_error()
		var r_ax_res: Dictionary = sea_chart.shortest_route(port_id, x_id)
		var r_xh_res: Dictionary = sea_chart.shortest_route(x_id, home_id)
		Int128Math.clear_error()
		if not r_ax_res.get("ok", false) or not r_xh_res.get("ok", false):
			continue
		var vt_ax: Dictionary = SeaChart.compute_voyage_ticks(r_ax_res["route"]["total"], eff_speed, min_vt)
		var vt_xh: Dictionary = SeaChart.compute_voyage_ticks(r_xh_res["route"]["total"], eff_speed, min_vt)
		if not vt_ax.get("ok", false) or not vt_xh.get("ok", false):
			continue
		var t_ax: int = int(vt_ax["value"])
		if _leftover_would_expire_en_route(max_leftover_age, t_ax):
			continue
		var t_xh: int = int(vt_xh["value"])
		var lt_ax: Array = _lighterage_penalty_for(world_ctx, fleet, x_id)
		var lt_ext_ax: int = int(lt_ax[0])
		var lt_fee_ax_raw: int = int(lt_ax[1])
		var lt_xh: Array = _lighterage_penalty_for(world_ctx, fleet, home_id)
		var lt_ext_xh: int = int(lt_xh[0])
		var lt_fee_xh_raw: int = int(lt_xh[1])

		var v_ax_s: int = 0
		if has_proj:
			v_ax_s = BigFrac.floor_int(BigFrac.mul(
				BigFrac.make_ints(t_ax * TraderRoutePlanner.SCREEN_DAYS_SCALE, tpd), proj_ratio))
		var scr_ax: Dictionary = TraderRoutePlanner.fast_screen_route_int({
			"origin_intel": raw_intel[port_id],
			"dest_intel": sell_intel[x_id],
			"remaining_space_micro": rem_space_micro,
			"available_cash_raw": available_cash_raw,
			"unlimited_cash": unlimited_cash,
			"per_good_spaces_micro": per_good_micro,
			"default_space_micro": def_sp_micro,
			"leftover_goods": screen_leftovers,
			"config": _config,
			"voyage_days_scaled": v_ax_s,
			"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
		})
		_quick_reject_skips += int(scr_ax["quick_rejects"])
		var est_ax_eff_raw: int = int(scr_ax["est_net_profit_raw"]) - lt_fee_ax_raw
		var ax_ok: bool = est_ax_eff_raw > 0
		if not ax_ok and not is_hold_empty:
			continue

		var proj_t_xh: int = t_ax + stay + lt_ext_ax + t_xh
		var v_xh_s: int = 0
		if has_proj:
			v_xh_s = BigFrac.floor_int(BigFrac.mul(
				BigFrac.make_ints(proj_t_xh * TraderRoutePlanner.SCREEN_DAYS_SCALE, tpd), proj_ratio))
		var cash_at_x_s: int = maxi(0, available_cash_raw + (est_ax_eff_raw if ax_ok else -lt_fee_ax_raw))
		var scr_xh: Dictionary = TraderRoutePlanner.fast_screen_route_int({
			"origin_intel": future_buy_intel[x_id],
			"dest_intel": sell_intel[home_id],
			"remaining_space_micro": cap_space_micro,
			"available_cash_raw": cash_at_x_s,
			"unlimited_cash": unlimited_cash,
			"per_good_spaces_micro": per_good_micro,
			"default_space_micro": def_sp_micro,
			"leftover_goods": null,
			"config": _config,
			"voyage_days_scaled": v_xh_s,
			"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
		})
		_quick_reject_skips += int(scr_xh["quick_rejects"])
		var est_xh_eff_raw: int = int(scr_xh["est_net_profit_raw"]) - lt_fee_xh_raw
		if est_xh_eff_raw > 0:
			var tot_t: int = t_ax + stay + lt_ext_ax + t_xh + stay + lt_ext_xh
			var conf_ax: Array = _freshness_confidence_multiplier(sell_intel[x_id], current_tick, tpd)
			var conf_fx: Array = _freshness_confidence_multiplier(future_buy_intel[x_id], current_tick, tpd)
			var conf_xh: Array = conf_h if BigFrac.cmp(conf_h, conf_fx) <= 0 else conf_fx
			var ax_part: Array = (
				BigFrac.mul(BigFrac.make_ints(est_ax_eff_raw, money_scale), conf_ax)
				if ax_ok
				else BigFrac.make_ints(-lt_fee_ax_raw, money_scale)
			)
			var xh_part: Array = BigFrac.mul(BigFrac.make_ints(est_xh_eff_raw, money_scale), conf_xh)
			var net_bf: Array = BigFrac.add(ax_part, xh_part)
			if BigFrac.sign_of(net_bf) > 0:
				scored_x.append([BigFrac.div(net_bf, BigFrac.from_int(tot_t)), tot_t, x_id, t_ax, t_xh])

	if scored_x.is_empty():
		return false

	scored_x.sort_custom(_screen_round_trip_less)
	var take_x: int = mini(ROUND_TRIP_SHORTLIST_SIZE, scored_x.size())

	var best_key: Variant = null
	var chosen_x: String = ""
	var chosen_ax: Variant = null
	var chosen_xh: Dictionary = {}

	for sidx in range(take_x):
		var srow: Array = scored_x[sidx]
		var x_id: String = String(srow[2])
		var t_ax: int = int(srow[3])
		var t_xh: int = int(srow[4])
		var lt_ax: Array = _lighterage_penalty_for(world_ctx, fleet, x_id)
		var lt_ext_ax: int = int(lt_ax[0])
		var lt_fee_ax_raw: int = int(lt_ax[1])
		var lt_xh: Array = _lighterage_penalty_for(world_ctx, fleet, home_id)
		var lt_ext_xh: int = int(lt_xh[0])
		var lt_fee_xh_raw: int = int(lt_xh[1])

		var pr_ax: Dictionary = TraderRoutePlanner.plan_trade_route({
			"origin_intel": raw_intel[port_id],
			"dest_intel": sell_intel[x_id],
			"travel_ticks": t_ax,
			"remaining_cargo_space": rem_space_bf,
			"available_cash_raw": available_cash_raw,
			"unlimited_cash": unlimited_cash,
			"per_good_spaces": per_good_sp,
			"default_good_cargo_space": def_good_sp,
			"leftover_goods": null if leftovers.is_empty() else leftovers,
			"config": _config,
			"port_min_stay_ticks": stay,
			"ticks_per_day": tpd,
			"dest_lighterage_extra_ticks": lt_ext_ax,
			"dest_lighterage_fee_raw": lt_fee_ax_raw,
			"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
		})
		if not pr_ax.get("ok", false):
			continue
		var plan_ax: Dictionary = pr_ax["plan"]
		var ax_qual: bool = bool(plan_ax["qualifies"])
		if not ax_qual and not is_hold_empty:
			continue

		var x_after: TraderIntel.CityMarketIntel
		var cash_at_x_raw: int
		var xh_space: Array
		if ax_qual:
			var x_deltas: Dictionary = {}
			for pair in (plan_ax["buy_quantities"] as Array):
				var gid_x: String = String(pair[0])
				x_deltas[gid_x] = int(x_deltas.get(gid_x, 0)) + int(pair[1])
			for pair in (plan_ax["dest_leftover_sold"] as Array):
				var gid_xl: String = String(pair[0])
				x_deltas[gid_xl] = int(x_deltas.get(gid_xl, 0)) + int(pair[1])
			x_after = TraderRoutePlanner.clone_intel_with_stock_deltas(future_buy_intel[x_id], x_deltas)
			cash_at_x_raw = maxi(
				0,
				available_cash_raw
				+ int(plan_ax["expected_new_profit_raw"])
				+ int(plan_ax["expected_leftover_sell_net_raw"])
				- lt_fee_ax_raw)
			var unsold_sp: Array = _leftover_unsold_space_bf(
				leftovers, plan_ax["dest_leftover_sold"], qty_scale, per_good_sp, def_good_sp)
			xh_space = BigFrac.max_val(BigFrac.zero(), BigFrac.sub(cap_bf, unsold_sp))
		else:
			x_after = future_buy_intel[x_id]
			cash_at_x_raw = maxi(0, available_cash_raw - lt_fee_ax_raw)
			xh_space = cap_bf

		var pr_xh: Dictionary = TraderRoutePlanner.plan_trade_route({
			"origin_intel": x_after,
			"dest_intel": sell_intel[home_id],
			"travel_ticks": t_xh,
			"remaining_cargo_space": xh_space,
			"available_cash_raw": cash_at_x_raw,
			"unlimited_cash": unlimited_cash,
			"per_good_spaces": per_good_sp,
			"default_good_cargo_space": def_good_sp,
			"leftover_goods": null,
			"config": _config,
			"port_min_stay_ticks": stay,
			"ticks_per_day": tpd,
			"projection_ticks": t_ax + stay + lt_ext_ax + t_xh,
			"dest_lighterage_extra_ticks": lt_ext_xh,
			"dest_lighterage_fee_raw": lt_fee_xh_raw,
			"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
		})
		if not pr_xh.get("ok", false):
			continue
		var plan_xh: Dictionary = pr_xh["plan"]
		if not bool(plan_xh["qualifies"]):
			continue

		var tot_ticks: int = t_ax + stay + lt_ext_ax + t_xh + stay + lt_ext_xh
		var conf_ax_ex: Array = _freshness_confidence_multiplier(sell_intel[x_id], current_tick, tpd)
		var conf_fx_ex: Array = _freshness_confidence_multiplier(future_buy_intel[x_id], current_tick, tpd)
		var conf_xh_ex: Array = conf_h if BigFrac.cmp(conf_h, conf_fx_ex) <= 0 else conf_fx_ex
		var ax_eff_raw: int = (int(plan_ax["expected_net_profit_raw"]) - lt_fee_ax_raw) if ax_qual else -lt_fee_ax_raw
		var xh_eff_raw: int = int(plan_xh["expected_net_profit_raw"]) - lt_fee_xh_raw
		var net_raw: int = ax_eff_raw + xh_eff_raw
		if net_raw <= 0:
			continue
		var net_frac: Array = BigFrac.add(
			BigFrac.mul(BigFrac.make_ints(ax_eff_raw, money_scale), conf_ax_ex if ax_qual else BigFrac.one()),
			BigFrac.mul(BigFrac.make_ints(xh_eff_raw, money_scale), conf_xh_ex))
		if BigFrac.sign_of(net_frac) <= 0:
			continue
		var cand_key: Array = [BigFrac.div(net_frac, BigFrac.from_int(tot_ticks)), net_raw, -tot_ticks]
		if best_key == null or _cand_key3_gt(cand_key, best_key as Array):
			best_key = cand_key
			chosen_x = x_id
			chosen_ax = plan_ax if ax_qual else null
			chosen_xh = plan_xh

	if best_key == null:
		return false

	if not (chosen_xh["buy_quantities"] as Array).is_empty():
		_planned_returns[fid] = [home_id, chosen_x, _pairs_to_dict(chosen_xh["buy_quantities"])]
	if chosen_ax != null:
		var dispatched: bool = _execute_outbound_plan(
			world_ctx, fleet, port_id, current_tick, chosen_ax as Dictionary, all_events)
		if not dispatched:
			_planned_returns.erase(fid)
		return dispatched

	_depart_fleet_tracked(world_ctx, fleet, chosen_x, current_tick, DISPATCH_REPOSITION)
	return true


func _try_dispatch_upgraded(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		current_tick: int,
		raw_intel: Dictionary,
		allow_reposition: bool,
		all_events: Array) -> bool:
	var fid: String = fleet.fleet_id
	_planned_returns.erase(fid)
	_planned_reposition_buys.erase(fid)
	var reg: Fleet.FleetRegistry = world_ctx["fleet_registry"]
	var proj_res: Dictionary = TraderRoutePlanner.build_projected_intel_maps(
		reg.list_fleets(),
		raw_intel,
		fid,
		_config,
		_planned_returns,
		_planned_reposition_buys,
		fleet.owner_account_ref)
	var sell_intel: Dictionary = proj_res["sell_intel"]
	var future_buy_intel: Dictionary = proj_res["future_buy_intel"]

	var home_id_v: Variant = fleet.home_port_id
	var is_hold_empty: bool = not fleet.cargo_hold.has_active_cargo()

	# 1. 母港歸屬商隊停在母港：先往返綜合評估，否則空船 7B 調度
	if home_id_v != null and port_id == String(home_id_v):
		var home_id: String = String(home_id_v)
		if _try_dispatch_home_port(
			world_ctx, fleet, home_id, current_tick, raw_intel, sell_intel, future_buy_intel, all_events):
			return true
		if allow_reposition and is_hold_empty:
			var repo_h: Variant = _find_best_reposition_candidate(
				world_ctx, fleet, port_id, current_tick, future_buy_intel, sell_intel, null, true)
			if repo_h != null:
				return _execute_reposition_plan(
					world_ctx, fleet, port_id, current_tick, raw_intel, sell_intel, repo_h as Dictionary, all_events)
		return false

	# 2. 母港歸屬商隊停在外港且達最大離家站數：優先直接返家或兩段賺錢返家
	var wcfg: Dictionary = world_ctx["config"]
	if home_id_v != null and port_id != String(home_id_v):
		var home_id2: String = String(home_id_v)
		var away_hops: int = int(_away_hops.get(fid, 0))
		var max_away: int = int(_config["home_port_max_away_hops"])
		if max_away > 0 and away_hops >= max_away:
			var stay: int = _score_stay_ticks(world_ctx)
			var tpd: int = int(wcfg["ticks_per_day"])
			var min_vt: int = int(wcfg["min_voyage_ticks"])
			var sea_chart: SeaChart = world_ctx["sea_chart"]
			Int128Math.clear_error()
			var r_home_res: Dictionary = sea_chart.shortest_route(port_id, home_id2)
			Int128Math.clear_error()
			if r_home_res.get("ok", false) and raw_intel.has(port_id) and sell_intel.has(home_id2):
				var vt_ah: Dictionary = SeaChart.compute_voyage_ticks(
					r_home_res["route"]["total"], _fleet_effective_speed(world_ctx, fleet), min_vt)
				if vt_ah.get("ok", false):
					var t_ah: int = int(vt_ah["value"])
					var home_leftovers: Dictionary = _leftover_snapshot(fleet)
					var home_max_age: int = _max_leftover_age_ticks(home_leftovers, current_tick)
					if not _leftover_would_expire_en_route(home_max_age, t_ah):
						var lt_ah: Array = _lighterage_penalty_for(world_ctx, fleet, home_id2)
						var per_good_sp: Variant = wcfg.get("per_good_cargo_spaces", null)
						var def_good_sp: Variant = wcfg.get("default_good_cargo_space", [1, 1])
						var ledger: Ledger = world_ctx["ledger"]
						var h_res: Dictionary = TraderRoutePlanner.plan_trade_route({
							"origin_intel": raw_intel[port_id],
							"dest_intel": sell_intel[home_id2],
							"travel_ticks": t_ah,
							"remaining_cargo_space": fleet.remaining_cargo_space_big(per_good_sp, def_good_sp),
							"available_cash_raw": ledger.balance_of(fleet.owner_account_idx),
							"unlimited_cash": ledger.trader_allow_negative_buy,
							"per_good_spaces": per_good_sp,
							"default_good_cargo_space": def_good_sp,
							"leftover_goods": null if home_leftovers.is_empty() else home_leftovers,
							"config": _config,
							"port_min_stay_ticks": stay,
							"ticks_per_day": tpd,
							"dest_lighterage_extra_ticks": int(lt_ah[0]),
							"dest_lighterage_fee_raw": int(lt_ah[1]),
							"max_goods_per_dispatch": _max_goods_per_dispatch_for_fleet(world_ctx, fleet),
						})
						if h_res.get("ok", false):
							var home_plan: Dictionary = h_res["plan"]
							if bool(home_plan["qualifies"]):
								var home_goods: Array = _union_pair_keys(
									home_plan["buy_quantities"], home_plan["dest_leftover_sold"])
								var proj_r: Array = _config["voyage_consumption_projection_ratio"]
								var u_days: Array = BigFrac.mul(BigFrac.make_ints(t_ah, tpd), proj_r) if BigFrac.sign_of(proj_r) > 0 else BigFrac.zero()
								var prio_f: Dictionary = _home_port_priority_multiplier(
									sell_intel[home_id2], home_goods, u_days, BigFrac.make_ints(t_ah, tpd))
								if _execute_outbound_plan(
									world_ctx, fleet, port_id, current_tick, home_plan, all_events, false, false, bool(prio_f["was_preventive"])):
									return true
			if _try_dispatch_forced_2hop_return(
				world_ctx, fleet, port_id, home_id2, current_tick, raw_intel, sell_intel, future_buy_intel, all_events):
				return true

	# 3. 外港或自由海商一般比較（含空船安全倍率比價＋順路帶貨＋產地避撞）
	var local_res: Variant = _find_best_outbound_plan_with_rank(
		world_ctx, fleet, port_id, current_tick, raw_intel, sell_intel, home_id_v != null)
	var has_local: bool = local_res != null
	var best_local_rank: Array = (local_res as Dictionary)["rank_score"] if has_local else BigFrac.zero()

	var should_check_repo: bool = (
		allow_reposition
		and is_hold_empty
		and (bool(_config["compare_empty_reposition_against_local"]) or not has_local)
	)
	var repo_res: Variant = null
	if should_check_repo:
		repo_res = _find_best_reposition_candidate(
			world_ctx, fleet, port_id, current_tick, future_buy_intel, sell_intel, null, home_id_v != null)

	var min_ratio: Array = _config["empty_reposition_vs_local_min_ratio"] if has_local else BigFrac.one()
	if repo_res != null and (not has_local or BigFrac.cmp((repo_res as Dictionary)["rank_score"], BigFrac.mul(best_local_rank, min_ratio)) > 0):
		return _execute_reposition_plan(
			world_ctx, fleet, port_id, current_tick, raw_intel, sell_intel, repo_res as Dictionary, all_events)

	if has_local:
		var lr: Dictionary = local_res
		if _execute_outbound_plan(
			world_ctx, fleet, port_id, current_tick, lr["plan"], all_events, false, bool(lr["was_dispersed"]), bool(lr["was_preventive"])):
			return true

	return false


func _execute_stop_loss(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		current_tick: int,
		target_goods: PackedStringArray,
		all_intel: Dictionary,
		all_events: Array,
		sb_delta: Dictionary) -> bool:
	var local_intel: TraderIntel.CityMarketIntel = all_intel[port_id]
	var stats: Dictionary = _get_fleet_stats(fleet)
	var force_local_only: bool = _fleet_requires_mandatory_repair(world_ctx, fleet)

	var liquidate_locally: Array = []
	var off_port_local_nets: Dictionary = {}
	var city_ids: PackedStringArray = _list_city_ids(world_ctx)
	var sea_chart: SeaChart = world_ctx["sea_chart"]

	var qty_scale_sl: int = int(world_ctx["config"]["qty_scale"])
	var per_good_sp_sl: Variant = world_ctx["config"].get("per_good_cargo_spaces", null)
	var def_good_sp_sl: Variant = world_ctx["config"].get("default_good_cargo_space", [1, 1])
	var small_cargo_cap: Array = BigFrac.mul(
		BigFrac.from_int_frac(fleet.total_cargo_capacity),
		_config["stop_loss_local_small_cargo_ratio"] as Array
	)

	for gid in target_goods:
		var qty_raw: int = fleet.cargo_hold.quantity_of(gid)
		if qty_raw <= 0:
			continue
		var sp_sl: PackedInt64Array = CargoHold.resolve_good_cargo_space(gid, per_good_sp_sl, def_good_sp_sl)
		var good_space_sl: Array = BigFrac.mul(BigFrac.make_ints(qty_raw, qty_scale_sl), BigFrac.from_int_frac(sp_sl))
		if (
			force_local_only
			or BigFrac.cmp(good_space_sl, small_cargo_cap) <= 0
			or BigFrac.sign_of(local_intel.consumption_of(gid)) > 0
			or not local_intel.buy_orders_of(gid).is_empty()
		):
			liquidate_locally.append(gid)
			continue

		var local_net_res: Dictionary = local_intel.quote_sell_net(gid, qty_raw)
		var local_net_raw: int = int(local_net_res["net_proceeds_raw"])
		var found_better: bool = false
		for dest_id in city_ids:
			if dest_id == port_id or not all_intel.has(dest_id):
				continue
			var dest_intel: TraderIntel.CityMarketIntel = all_intel[dest_id]
			if BigFrac.sign_of(dest_intel.consumption_of(gid)) <= 0 and dest_intel.buy_orders_of(gid).is_empty():
				continue
			Int128Math.clear_error()
			var r_sl: Dictionary = sea_chart.shortest_route(port_id, dest_id)
			Int128Math.clear_error()
			if not r_sl.get("ok", false):
				continue
			var d_net_res: Dictionary = dest_intel.quote_sell_net(gid, qty_raw)
			if int(d_net_res["net_proceeds_raw"]) > local_net_raw:
				found_better = true
				break

		if found_better:
			off_port_local_nets[gid] = local_net_raw
		else:
			liquidate_locally.append(gid)

	for gid_v in liquidate_locally:
		var gid: String = String(gid_v)
		var rem_qty: int = fleet.cargo_hold.quantity_of(gid)
		if rem_qty > 0:
			var s_res: Dictionary = _sell_fleet_cargo_at_port(
				world_ctx, fleet, port_id, gid, rem_qty, BigFrac.zero(), BigFrac.zero())
			all_events.append_array(s_res["accounting_events"])
			_merge_consumed_delta(sb_delta, s_res["shipbuilding_consumed_delta"])
			var sold_qty: int = int(s_res["sold_qty_raw"])
			if sold_qty > 0:
				_record_stop_loss_local_liquidation(fleet, stats, sold_qty)

	if off_port_local_nets.is_empty():
		return false

	var wcfg: Dictionary = world_ctx["config"]
	if current_tick < fleet.earliest_departure_tick(int(wcfg["port_min_stay_ticks"])):
		return true

	var eff_speed: PackedInt64Array = _fleet_effective_speed(world_ctx, fleet)
	var min_vt: int = int(wcfg["min_voyage_ticks"])
	var max_reloc_vt: int = int(_config["stop_loss_max_relocation_voyage_ticks"])
	var req_gain_wages: bool = bool(_config["stop_loss_relocation_require_gain_above_wages"])
	var ticks_per_day_sl: int = int(wcfg["ticks_per_day"])
	var money_scale_sl: int = int(wcfg["money_scale"])
	var off_keys: Array = off_port_local_nets.keys()
	off_keys.sort()

	var best_dest: String = ""
	var best_key: Variant = null
	for dest_id in city_ids:
		if dest_id == port_id or not all_intel.has(dest_id):
			continue
		var dest_intel: TraderIntel.CityMarketIntel = all_intel[dest_id]
		Int128Math.clear_error()
		var r_reloc: Dictionary = sea_chart.shortest_route(port_id, dest_id)
		Int128Math.clear_error()
		if not r_reloc.get("ok", false):
			continue
		var vt_reloc: Dictionary = SeaChart.compute_voyage_ticks(r_reloc["route"]["total"], eff_speed, min_vt)
		if not vt_reloc.get("ok", false):
			continue
		var t_reloc: int = int(vt_reloc["value"])
		if max_reloc_vt > 0 and t_reloc > max_reloc_vt:
			continue
		var has_better_good: bool = false
		var total_gain_raw: int = 0
		for gid_v in off_keys:
			var gid: String = String(gid_v)
			var local_net_raw: int = int(off_port_local_nets[gid])
			var q_raw: int = fleet.cargo_hold.quantity_of(gid)
			var d_net_raw: int = int(dest_intel.quote_sell_net(gid, q_raw)["net_proceeds_raw"])
			total_gain_raw += d_net_raw - local_net_raw
			if (
				(BigFrac.sign_of(dest_intel.consumption_of(gid)) > 0 or not dest_intel.buy_orders_of(gid).is_empty())
				and d_net_raw > local_net_raw
			):
				has_better_good = true
		if not has_better_good or total_gain_raw <= 0:
			continue
		var cand_key: Array
		if req_gain_wages:
			var est_wages_raw: int = Pricing.big_frac_to_money_raw(
				BigFrac.mul(BigFrac.from_int_frac(fleet.crew_wage_per_day), BigFrac.make_ints(t_reloc, ticks_per_day_sl)),
				money_scale_sl,
				FixedPoint.MoneyRounding.CITY_RECEIVES
			)
			var net_gain_raw: int = total_gain_raw - est_wages_raw
			if net_gain_raw <= 0:
				continue
			cand_key = [net_gain_raw, -t_reloc]
		else:
			cand_key = [total_gain_raw, -t_reloc]
		if best_dest.is_empty() or best_key == null or _stop_loss_key_gt(cand_key, best_key as Array):
			best_dest = dest_id
			best_key = cand_key

	if best_dest.is_empty():
		for gid_v in off_keys:
			var gid: String = String(gid_v)
			var rem_qty2: int = fleet.cargo_hold.quantity_of(gid)
			if rem_qty2 > 0:
				var s_res2: Dictionary = _sell_fleet_cargo_at_port(
					world_ctx, fleet, port_id, gid, rem_qty2, BigFrac.zero(), BigFrac.zero())
				all_events.append_array(s_res2["accounting_events"])
				_merge_consumed_delta(sb_delta, s_res2["shipbuilding_consumed_delta"])
				var sold_qty2: int = int(s_res2["sold_qty_raw"])
				if sold_qty2 > 0:
					_record_stop_loss_local_liquidation(fleet, stats, sold_qty2)
		return false

	var reloc_qty_raw: int = 0
	var forced_set: Dictionary = {}
	for gid_v in off_keys:
		var gid: String = String(gid_v)
		reloc_qty_raw += fleet.cargo_hold.quantity_of(gid)
		forced_set[gid] = true
	_stop_loss_relocation_qty_raw += reloc_qty_raw
	stats["stop_loss_relocation_qty_raw"] = int(stats["stop_loss_relocation_qty_raw"]) + reloc_qty_raw

	var fid: String = fleet.fleet_id
	_planned_returns.erase(fid)
	_planned_reposition_buys.erase(fid)
	_forced_liquidation_goods[fid] = forced_set
	_depart_fleet_tracked(
		world_ctx, fleet, best_dest, current_tick, DISPATCH_STOP_LOSS_RELOCATION)
	return true


func _dispatch_roamer_or_classic(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		current_tick: int,
		all_intel: Dictionary,
		all_events: Array,
		sb_delta: Dictionary) -> Dictionary:
	var adv_en: bool = _advisor_enabled()
	var stats: Dictionary = _get_fleet_stats(fleet)
	var roamer_base: int = int(stats["trade_dispatches"]) if adv_en else -1
	var action: String = _dispatch_roamer_or_classic_inner(
		world_ctx, fleet, port_id, current_tick, all_intel, all_events, sb_delta)
	if adv_en and roamer_base >= 0:
		var roamer_delta: int = int(stats["trade_dispatches"]) - roamer_base
		if roamer_delta > 0:
			_roamer_trade_dispatches += roamer_delta
			stats["roamer_trade_dispatches"] = int(stats["roamer_trade_dispatches"]) + roamer_delta
	return {"action": action}


func _dispatch_roamer_or_classic_inner(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		current_tick: int,
		all_intel: Dictionary,
		all_events: Array,
		sb_delta: Dictionary) -> String:
	var fid: String = fleet.fleet_id
	var upgraded: bool = _is_upgraded_mode(fleet)

	if upgraded:
		if _try_dispatch_upgraded(world_ctx, fleet, port_id, current_tick, all_intel, true, all_events):
			return "upgraded_dispatched"
	else:
		var out_res: Variant = _find_best_outbound_plan_with_rank(
			world_ctx, fleet, port_id, current_tick, all_intel, all_intel, false)
		if out_res != null:
			var or_d: Dictionary = out_res
			if _execute_outbound_plan(
				world_ctx, fleet, port_id, current_tick, or_d["plan"], all_events, false, bool(or_d["was_dispersed"]), bool(or_d["was_preventive"])):
				return "classic_dispatched"

	# === Step 5：7A 強制斬倉條件（2）剩貨佔艙導致找不到任何可行航線（防僵屍船卡死） ===
	var remaining_goods: PackedStringArray = fleet.cargo_hold.list_active_goods()
	if not remaining_goods.is_empty():
		if _execute_stop_loss(world_ctx, fleet, port_id, current_tick, remaining_goods, all_intel, all_events, sb_delta):
			return "stop_loss_relocated_or_wait"
		all_intel[port_id] = _fetch_city_intel(world_ctx, port_id, fleet, port_id, current_tick)
		if upgraded:
			if _try_dispatch_upgraded(world_ctx, fleet, port_id, current_tick, all_intel, true, all_events):
				return "upgraded_dispatched_after_sl"
		else:
			var after_res: Variant = _find_best_outbound_plan_with_rank(
				world_ctx, fleet, port_id, current_tick, all_intel, all_intel, false)
			if after_res != null:
				var ar_d: Dictionary = after_res
				if _execute_outbound_plan(
					world_ctx, fleet, port_id, current_tick, ar_d["plan"], all_events, false, bool(ar_d["was_dispersed"]), bool(ar_d["was_preventive"])):
					return "classic_dispatched_after_sl"

	# === Step 6：7B 空船調度 (H -> X -> Y) 或進入待機冷卻 ===
	if not fleet.cargo_hold.has_active_cargo() and not upgraded:
		var repo_res: Variant = _find_best_reposition_candidate(
			world_ctx, fleet, port_id, current_tick, all_intel, all_intel, null, false)
		if repo_res != null:
			var rr_d: Dictionary = repo_res
			_depart_fleet_tracked(
				world_ctx, fleet, String(rr_d["x_id"]), current_tick, DISPATCH_REPOSITION, false, 0, false, bool(rr_d["was_preventive"]))
			return "classic_reposition"

	_idle_next_check_tick[fid] = current_tick + _effective_idle_recheck_ticks()
	return "idle_wait"


# ---------------------------------------------------------------- 停港散商船隊主控（handle_docked_trader_fleet L7578-L8267）

func handle_docked_trader_fleet(
		world_ctx: Dictionary,
		fleet: Fleet.FleetInstance,
		port_id: String,
		current_tick: int) -> Dictionary:
	var all_events: Array = []
	var sb_delta: Dictionary = {}
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	if fleet.owner_account_ref[Fleet.ACCT_TYPE_POS] != trader_type:
		Int128Math._fail(ERR_OWNERSHIP)
		return {"ok": false, "error": ERR_OWNERSHIP, "action": "error", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}
	if fleet.status != Fleet.STATUS_DOCKED or fleet.current_port_id != port_id:
		return {"ok": true, "action": "not_docked_here", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}
	if fleet.in_combat:
		return {"ok": true, "action": "in_combat_skip", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}

	var fid: String = fleet.fleet_id
	var stats: Dictionary = _get_fleet_stats(fleet)
	if not _initial_stagger_initialized:
		_ensure_initial_stagger_schedule(world_ctx, current_tick)
	if _initial_start_tick.has(fid) and current_tick < int(_initial_start_tick[fid]):
		return {"ok": true, "action": "initial_stagger_wait", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}

	var hull_v: Variant = world_ctx.get("hull_repair_manager", null)
	if hull_v != null and (hull_v as HullRepairManager).enabled() and fleet.is_repairing(current_tick):
		return {"ok": true, "action": "repairing_skip", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}

	var city_ctx: Dictionary = (world_ctx["cities"] as Dictionary)[port_id]
	var local_market: Market = city_ctx["market"]
	var book_v: Variant = city_ctx.get("buy_order_book", null)
	var ledger: Ledger = world_ctx["ledger"]
	var wcfg: Dictionary = world_ctx["config"]
	var qty_scale: int = int(wcfg["qty_scale"])
	var money_scale: int = int(wcfg["money_scale"])
	var port_min_stay: int = int(wcfg["port_min_stay_ticks"])
	var round_index: int = int(world_ctx["active_round_index"])

	var all_intel: Variant = null
	var liner_check_intel: Variant = null
	var local_intel_dirty: bool = false
	var adv_enabled: bool = _advisor_enabled()
	var track_burn: bool = adv_enabled and bool((_advisor_config as Dictionary)["enable_burn_memory"])

	# === Step 1：到港單次處置（歸巢計數、強制清倉、7A 保本／漸進讓價統銷、開盤＋實績 71 位元踩坑記憶） ===
	if not _last_arrival_processed_tick.has(fid) or int(_last_arrival_processed_tick[fid]) != fleet.arrived_tick:
		_last_arrival_processed_tick[fid] = fleet.arrived_tick
		_idle_next_check_tick.erase(fid)

		if fleet.arrived_tick > 0 and fleet.home_port_id != null:
			if port_id == String(fleet.home_port_id):
				_away_hops[fid] = 0
				stats["home_arrivals"] = int(stats["home_arrivals"]) + 1
			else:
				_away_hops[fid] = int(_away_hops.get(fid, 0)) + 1

		if _planned_returns.has(fid) and port_id != String((_planned_returns[fid] as Array)[1]):
			_planned_returns.erase(fid)
		if _planned_reposition_buys.has(fid) and port_id != String((_planned_reposition_buys[fid] as Array)[1]):
			_planned_reposition_buys.erase(fid)

		var pending_exp: Variant = null
		if track_burn and _pending_leg_expectations.has(fid):
			pending_exp = _pending_leg_expectations[fid]
			_pending_leg_expectations.erase(fid)
			if String((pending_exp as Array)[0]) != port_id:
				pending_exp = null

		var tau_bf: Array = BigFrac.from_int_frac(local_market.effective_trade_tax_rate(fleet.owner_account_ref))
		var one_bf: Array = BigFrac.one()
		var can_sell_tax: bool = BigFrac.cmp(tau_bf, one_bf) < 0
		var k_sell_bf: Array = BigFrac.sub(one_bf, tau_bf)

		if track_burn and can_sell_tax:
			for gid in fleet.cargo_hold.list_active_goods():
				var age_v: Variant = fleet.cargo_hold.lot_age_of(gid)
				if age_v == null:
					continue
				var age: PackedInt64Array = age_v
				if int(age[CargoHold.AGE_HOPS]) == 0:
					continue
				var avg_cost_bf: Array = BigFrac.from_int_frac(fleet.cargo_hold.avg_unit_cost_of(gid))
				if BigFrac.sign_of(avg_cost_bf) <= 0:
					continue
				var top_px_bf: Array = BigFrac.from_int_frac(local_market.current_price(gid))
				if book_v != null and (book_v as BuyOrders).has_orders_for_good(gid):
					var orders: Array = (book_v as BuyOrders).active_orders_for_good(gid, local_market, fleet.owner_account_ref)
					if not orders.is_empty():
						var top_ord_px: Array = BuyOrders.effective_buy_order_unit_price(orders[0], local_market)
						if not top_ord_px.is_empty() and BigFrac.cmp(top_ord_px, top_px_bf) > 0:
							top_px_bf = top_ord_px
				if BigFrac.cmp(BigFrac.mul(top_px_bf, k_sell_bf), avg_cost_bf) < 0:
					_record_burn_event(fleet.owner_account_ref, port_id, gid, current_tick)

		if _forced_liquidation_goods.has(fid):
			var f_set: Dictionary = _forced_liquidation_goods[fid]
			_forced_liquidation_goods.erase(fid)
			var f_keys: Array = f_set.keys()
			f_keys.sort()
			for gid_v in f_keys:
				var fgid: String = String(gid_v)
				var fqty: int = fleet.cargo_hold.quantity_of(fgid)
				if fqty > 0:
					var s_r: Dictionary = _sell_fleet_cargo_at_port(
						world_ctx, fleet, port_id, fgid, fqty, BigFrac.zero(), BigFrac.zero())
					all_events.append_array(s_r["accounting_events"])
					_merge_consumed_delta(sb_delta, s_r["shipbuilding_consumed_delta"])
					var s_qty: int = int(s_r["sold_qty_raw"])
					if s_qty > 0:
						_record_stop_loss_local_liquidation(fleet, stats, s_qty)
						local_intel_dirty = true

		var sold_qty_step1: Dictionary = {}
		var proceeds_step1_raw: Dictionary = {}
		for gid in fleet.cargo_hold.list_active_goods():
			var age_v2: Variant = fleet.cargo_hold.lot_age_of(gid)
			var qty_held_raw: int = fleet.cargo_hold.quantity_of(gid)
			if age_v2 == null or qty_held_raw <= 0:
				continue
			var age2: PackedInt64Array = age_v2
			var hops_h: int = int(age2[CargoHold.AGE_HOPS])
			if hops_h == 0 or _is_cargo_overdue(age2, current_tick):
				continue

			var discount: Array = BigFrac.mul(BigFrac.from_int(maxi(0, hops_h - 1)), _config["hop_discount_step"])
			var floor_ratio: Array = BigFrac.max_val(_config["min_discount_floor_ratio"], BigFrac.sub(one_bf, discount))
			if BigFrac.cmp(floor_ratio, one_bf) < 0:
				var step1_liner: Variant = _active_liner_mandate(fid)
				var export_check_map: Dictionary
				if step1_liner != null and all_intel == null:
					if liner_check_intel == null:
						var s1_t: Variant = _liner_target_ports(world_ctx, port_id, step1_liner as Dictionary)
						var t_arr: Array = [(s1_t as Dictionary)["next_stop"], (s1_t as Dictionary)["after_next"]] if s1_t != null else []
						liner_check_intel = _fetch_liner_intel_subset(world_ctx, fleet, port_id, t_arr, current_tick)
						local_intel_dirty = false
					elif local_intel_dirty:
						(liner_check_intel as Dictionary)[port_id] = _fetch_city_intel(world_ctx, port_id, fleet, port_id, current_tick)
						local_intel_dirty = false
					export_check_map = liner_check_intel as Dictionary
				else:
					if all_intel == null:
						all_intel = _fetch_all_intel(world_ctx, fleet, port_id, current_tick)
						local_intel_dirty = false
					elif local_intel_dirty:
						(all_intel as Dictionary)[port_id] = _fetch_city_intel(world_ctx, port_id, fleet, port_id, current_tick)
						local_intel_dirty = false
					export_check_map = all_intel as Dictionary
				if _has_profitable_export_from_port(world_ctx, port_id, gid, export_check_map):
					floor_ratio = one_bf

			var eff_tau_sell_bf: Array = BigFrac.from_int_frac(local_market.effective_trade_tax_rate(fleet.owner_account_ref))
			if BigFrac.cmp(eff_tau_sell_bf, one_bf) >= 0:
				continue
			var avg_c_bf: Array = BigFrac.from_int_frac(fleet.cargo_hold.avg_unit_cost_of(gid))
			var min_net_px: Array = BigFrac.mul(avg_c_bf, floor_ratio)
			var min_mkt_px: Array = BigFrac.div(min_net_px, BigFrac.sub(one_bf, eff_tau_sell_bf))
			var c_before: int = ledger.balance_of(fleet.owner_account_idx) if pending_exp != null else 0
			var sell_r: Dictionary = _sell_fleet_cargo_at_port(
				world_ctx, fleet, port_id, gid, qty_held_raw, min_mkt_px, min_net_px)
			all_events.append_array(sell_r["accounting_events"])
			_merge_consumed_delta(sb_delta, sell_r["shipbuilding_consumed_delta"])
			var sold_g: int = int(sell_r["sold_qty_raw"])
			if pending_exp != null and sold_g > 0:
				var c_after: int = ledger.balance_of(fleet.owner_account_idx)
				sold_qty_step1[gid] = int(sold_qty_step1.get(gid, 0)) + sold_g
				proceeds_step1_raw[gid] = int(proceeds_step1_raw.get(gid, 0)) + (c_after - c_before)
			if sold_g > 0:
				local_intel_dirty = true

		# 14 天踩坑條件 B（71 位元 BigFrac 實績核算）
		if pending_exp != null and adv_enabled:
			var exp_arr: Array = pending_exp
			var expected_new_raw: int = int(exp_arr[1])
			var bought_entries: Array = exp_arr[2]
			if expected_new_raw > 0 and not bought_entries.is_empty():
				var realized_total: Array = BigFrac.zero()
				var underperformed: Array = []
				var ms_bf: Array = BigFrac.from_int(money_scale)
				for entry in bought_entries:
					var egid: String = String(entry[0])
					var bought_raw: int = int(entry[1])
					var unit_cost_bf: Array = entry[2]
					var tot_sold_g: int = int(sold_qty_step1.get(egid, 0))
					var bought_sold: int = mini(bought_raw, tot_sold_g)
					var g_realized: Array = BigFrac.zero()
					if bought_sold > 0:
						var proc_g: int = int(proceeds_step1_raw.get(egid, 0))
						var rev_num: PackedInt64Array = BigInt.mul(BigInt.from_int(proc_g), BigInt.from_int(bought_sold))
						var rev_frac: Array = BigFrac.make(rev_num, BigInt.from_int(tot_sold_g))
						var cost_frac: Array = BigFrac.mul(BigFrac.mul(BigFrac.make_ints(bought_sold, qty_scale), unit_cost_bf), ms_bf)
						g_realized = BigFrac.sub(rev_frac, cost_frac)
					realized_total = BigFrac.add(realized_total, g_realized)
					if bought_sold < bought_raw or BigFrac.sign_of(g_realized) <= 0:
						underperformed.append(egid)
				var thresh_bf: Array = BigFrac.mul(BigFrac.from_int(expected_new_raw), (_advisor_config as Dictionary)["burn_realization_threshold"])
				if BigFrac.cmp(realized_total, thresh_bf) < 0:
					if not underperformed.is_empty():
						for ugid in underperformed:
							_record_burn_event(fleet.owner_account_ref, port_id, String(ugid), current_tick)
					else:
						for entry in bought_entries:
							_record_burn_event(fleet.owner_account_ref, port_id, String(entry[0]), current_tick)

		# === Step 1.5：碎尾殘貨就地隨行出清（避免極少量零頭長期滯留觸發僵屍／遷航） ===
		var dust_ratio: Array = _config["stop_loss_dust_clear_ratio"] as Array
		if BigFrac.sign_of(dust_ratio) > 0:
			var dust_cap: Array = BigFrac.mul(BigFrac.from_int_frac(fleet.total_cargo_capacity), dust_ratio)
			var per_good_sp_d: Variant = wcfg.get("per_good_cargo_spaces", null)
			var def_good_sp_d: Variant = wcfg.get("default_good_cargo_space", [1, 1])
			for gid in fleet.cargo_hold.list_active_goods():
				var age_dv: Variant = fleet.cargo_hold.lot_age_of(gid)
				var qty_d_raw: int = fleet.cargo_hold.quantity_of(gid)
				if age_dv == null or qty_d_raw <= 0:
					continue
				var age_d: PackedInt64Array = age_dv
				var hops_d: int = int(age_d[CargoHold.AGE_HOPS])
				if hops_d == 0 or _is_cargo_overdue(age_d, current_tick):
					continue
				var sp_d: PackedInt64Array = CargoHold.resolve_good_cargo_space(gid, per_good_sp_d, def_good_sp_d)
				var good_space_d: Array = BigFrac.mul(BigFrac.make_ints(qty_d_raw, qty_scale), BigFrac.from_int_frac(sp_d))
				var local_cons_d: PackedInt64Array = local_market.daily_consumption.get(gid, IntFrac.zero())
				var has_local_orders: bool = book_v != null and (book_v as BuyOrders).has_orders_for_good(gid)
				if BigFrac.cmp(good_space_d, dust_cap) <= 0 and (IntFrac.sign(local_cons_d) > 0 or has_local_orders or hops_d >= 2):
					var sr_d: Dictionary = _sell_fleet_cargo_at_port(
						world_ctx, fleet, port_id, gid, qty_d_raw, BigFrac.zero(), BigFrac.zero())
					all_events.append_array(sr_d["accounting_events"])
					_merge_consumed_delta(sb_delta, sr_d["shipbuilding_consumed_delta"])
					var sold_d: int = int(sr_d["sold_qty_raw"])
					if sold_d > 0:
						_record_stop_loss_local_liquidation(fleet, stats, sold_d)
						local_intel_dirty = true

	# === Step 2：7A 強制斬倉（批次三 _execute_stop_loss 接線） ===
	var overdue_goods: Array = []
	for gid in fleet.cargo_hold.list_active_goods():
		var age_v3: Variant = fleet.cargo_hold.lot_age_of(gid)
		if age_v3 != null and _is_cargo_overdue(age_v3 as PackedInt64Array, current_tick):
			overdue_goods.append(gid)
	if not overdue_goods.is_empty():
		if all_intel == null:
			all_intel = _fetch_all_intel(world_ctx, fleet, port_id, current_tick)
			local_intel_dirty = false
		elif local_intel_dirty:
			(all_intel as Dictionary)[port_id] = _fetch_city_intel(world_ctx, port_id, fleet, port_id, current_tick)
			local_intel_dirty = false
		if _execute_stop_loss(world_ctx, fleet, port_id, current_tick, PackedStringArray(overdue_goods), all_intel as Dictionary, all_events, sb_delta):
			return {"ok": true, "action": "stop_loss_handled", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}
		local_intel_dirty = true

	# === Step 2.2：L4B 船體紅線清倉強制進塢 ＋ 常規保養 ===
	var has_cargo: bool = fleet.cargo_hold.has_active_cargo()
	if hull_v != null and (hull_v as HullRepairManager).enabled():
		var hull_mgr: HullRepairManager = hull_v
		var owner_bal: int = ledger.balance_of(fleet.owner_account_idx)
		var need_eval_r: Dictionary = hull_mgr.needs_auto_repair_evaluation(
			fleet.to_repair_dict(), port_id, owner_bal, ledger.trader_allow_negative_buy, has_cargo)
		if bool(need_eval_r.get("value", false)):
			if _fleet_requires_mandatory_repair(world_ctx, fleet):
				for gid in fleet.cargo_hold.list_active_goods():
					var rem_qty_raw: int = fleet.cargo_hold.quantity_of(gid)
					if rem_qty_raw <= 0:
						continue
					var age_m: Variant = fleet.cargo_hold.lot_age_of(gid)
					var was_over: bool = age_m != null and _is_cargo_overdue(age_m as PackedInt64Array, current_tick)
					var sr_m: Dictionary = _sell_fleet_cargo_at_port(
						world_ctx, fleet, port_id, gid, rem_qty_raw, BigFrac.zero(), BigFrac.zero())
					all_events.append_array(sr_m["accounting_events"])
					_merge_consumed_delta(sb_delta, sr_m["shipbuilding_consumed_delta"])
					var sold_m: int = int(sr_m["sold_qty_raw"])
					if sold_m > 0:
						local_intel_dirty = true
						if was_over:
							_record_stop_loss_local_liquidation(fleet, stats, sold_m)
				var rep_m: Dictionary = hull_mgr.try_auto_repair_fleet(
					fleet.to_repair_dict(), port_id, ledger, round_index, current_tick,
					port_min_stay, ledger.trader_allow_negative_buy, {"mandatory_only": false})
				if rep_m.get("ok", false):
					if rep_m.get("fleet_update", null) != null:
						fleet.apply_repair_update(rep_m["fleet_update"])
					all_events.append_array(rep_m.get("accounting_events", []))
				if fleet.is_repairing(current_tick) or _fleet_requires_mandatory_repair(world_ctx, fleet):
					return {"ok": true, "action": "mandatory_repair_docked", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}
				has_cargo = fleet.cargo_hold.has_active_cargo()
			elif not has_cargo:
				var rep_r: Dictionary = hull_mgr.try_auto_repair_fleet(
					fleet.to_repair_dict(), port_id, ledger, round_index, current_tick,
					port_min_stay, ledger.trader_allow_negative_buy, {"mandatory_only": false})
				if rep_r.get("ok", false):
					if rep_r.get("fleet_update", null) != null:
						fleet.apply_repair_update(rep_r["fleet_update"])
					all_events.append_array(rep_r.get("accounting_events", []))
				if fleet.is_repairing(current_tick):
					return {"ok": true, "action": "routine_repair_docked", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}

	# === Step 2.4：L4C 靠泊造船港領取 READY_FOR_PICKUP 完工新船 ===
	var sbm_v: Variant = world_ctx.get("shipbuilding_manager", null)
	if sbm_v != null and (sbm_v as Shipbuilding).enabled():
		var sbm: Shipbuilding = sbm_v
		for ready_ord in sbm.ready_orders_for_fleet(fid):
			var ro_d: Dictionary = ready_ord
			if String(ro_d["port_id"]) != port_id:
				continue
			if fleet.is_repairing(current_tick):
				break
			var claim_res: Dictionary = sbm.claim_order(
				world_ctx,
				String(ro_d["order_id"]),
				fleet.owner_account_ref,
				round_index,
				current_tick,
				fid)
			if bool(claim_res.get("ok", false)):
				all_events.append_array(claim_res.get("accounting_events", []))
				var rec_c: Dictionary = claim_res["receipt"]
				var ship_id_c: String = String(rec_c["ship_id"])
				var crew_c: int = int(rec_c["crew_assigned"])
				_added_ship_crews[ship_id_c] = crew_c
				_exp_window_trade_dispatches[fid] = 0
				_exp_window_trade_load_sum[fid] = BigFrac.zero()
				stats["ships_added"] = int(stats["ships_added"]) + 1
				stats["crew_added"] = int(stats["crew_added"]) + crew_c
				_ships_added += 1
				_crew_added += crew_c

	# === Step 2.2：抵港變現後檢查最低開船水手編制，避免窮商無法賣貨籌資募兵之死鎖 ===
	if not fleet.has_min_crew_to_depart:
		var resupply_hook: Variant = world_ctx.get("auto_resupply_docked_fleet", null)
		if resupply_hook is Callable and (resupply_hook as Callable).is_valid():
			(resupply_hook as Callable).call(fleet, port_id, round_index)
		if not fleet.has_min_crew_to_depart:
			return {"ok": true, "action": "undercrew_docked", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}

	# === Step 2.5：若本隊在擴編名單中，嘗試於現港加船或下單造船 ===
	if _pending_ship_expansion.has(fid):
		var exp_exec: Dictionary = _try_execute_pending_ship_expansion(world_ctx, fleet, round_index)
		all_events.append_array(exp_exec.get("accounting_events", []))
		has_cargo = fleet.cargo_hold.has_active_cargo()

	# === Step 3：最低停泊與出塢時刻檢查 ===
	if current_tick < fleet.earliest_departure_tick(port_min_stay):
		return {"ok": true, "action": "min_stay_wait", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}

	# === Step 3.5：L4C 14 天逾期導航領船 ＋ 30 天空船尋港下單 ===
	if sbm_v != null and (sbm_v as Shipbuilding).enabled():
		var sbm2: Shipbuilding = sbm_v
		var sb_cfg: Dictionary = sbm2.config()
		var clean_existing: Variant = (
			all_intel if (all_intel != null and not local_intel_dirty)
			else (liner_check_intel if (liner_check_intel != null and not local_intel_dirty) else null)
		)
		var pickup_days: int = int(sb_cfg["pickup_overdue_redirect_days"])
		var overdue_ready: Variant = null
		for ro_v in sbm2.ready_orders_for_fleet(fid):
			var ro_d2: Dictionary = ro_v
			if String(ro_d2["port_id"]) != port_id and ro_d2["ready_day"] != null:
				if (round_index - int(ro_d2["ready_day"])) >= pickup_days:
					overdue_ready = ro_d2
					break
		if overdue_ready != null:
			if _try_redirect_fleet_to_port(
				world_ctx, fleet, port_id, String((overdue_ready as Dictionary)["port_id"]),
				current_tick, all_events, clean_existing):
				var sb_tel: Dictionary = sbm2.telemetry()
				sb_tel["overdue_pickup_redirects"] = int(sb_tel["overdue_pickup_redirects"]) + 1
				return {"ok": true, "action": "overdue_pickup_redirect", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}

		if _pending_ship_expansion.has(fid) and not has_cargo and _pending_expansion_approved_day.has(fid):
			var approved_day: int = int(_pending_expansion_approved_day[fid])
			var seek_days2: int = int(sb_cfg["order_seek_redirect_days"])
			if (round_index - approved_day) >= seek_days2:
				var primary_st2: Dictionary = fleet.ships[0]["ship_type"]
				if bool(primary_st2["is_ai_trade_ship"]):
					var st_id2: String = String(primary_st2["ship_type_id"])
					var seek_cands: Array = []
					var sea_chart: SeaChart = world_ctx["sea_chart"]
					var sbm_ports2: Array = Array(sbm2.list_port_ids())
					for cand_port in _list_city_ids(world_ctx):
						if cand_port == port_id or sbm_ports2.find(cand_port) < 0:
							continue
						var cand_depth: String = _resolve_harbor_depth(world_ctx, cand_port)
						var cand_elig: Dictionary = sbm2.check_eligibility(cand_port, st_id2, cand_depth)
						if not bool(cand_elig.get("eligible", false)) or not sbm2.has_free_order_slot(cand_port):
							continue
						var cand_quote: Dictionary = sbm2.quote_order(cand_port, st_id2, cand_depth)
						if cand_quote.is_empty():
							continue
						if not _can_afford_shipbuilding_order(world_ctx, fleet, int(cand_quote["prepaid_price_raw"])):
							continue
						Int128Math.clear_error()
						var sr_seek: Dictionary = sea_chart.shortest_route(port_id, cand_port)
						Int128Math.clear_error()
						if sr_seek.get("ok", false):
							seek_cands.append([BigFrac.from_int_frac(sr_seek["route"]["total"]), cand_port])
					seek_cands.sort_custom(_seek_cand_less)
					for item in seek_cands:
						if _try_redirect_fleet_to_port(
							world_ctx, fleet, port_id, String(item[1]), current_tick, all_events, clean_existing):
							var sb_tel2: Dictionary = sbm2.telemetry()
							sb_tel2["seek_order_redirects"] = int(sb_tel2["seek_order_redirects"]) + 1
							return {"ok": true, "action": "seek_order_redirect", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}

	if not has_cargo and int(_idle_next_check_tick.get(fid, NO_TICK)) > current_tick:
		_idle_cooldown_skips += 1
		return {"ok": true, "action": "idle_cooldown_skip", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}

	# === Step 4：優先走 L1 班輪 O(1) 執行，連虧熔斷緊急重簽，其餘交棒機動船 ===
	_decision_evaluations += 1
	var liner_mandate: Variant = _active_liner_mandate(fid)
	if liner_mandate != null:
		if local_intel_dirty:
			liner_check_intel = null
		var existing_sub: Variant = null
		if all_intel != null and not local_intel_dirty:
			existing_sub = all_intel
		elif liner_check_intel != null:
			existing_sub = liner_check_intel

		if _try_dispatch_liner(world_ctx, fleet, port_id, current_tick, liner_mandate as Dictionary, all_events, existing_sub):
			return {"ok": true, "action": "liner_dispatched", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}

		var rem_goods: PackedStringArray = fleet.cargo_hold.list_active_goods()
		if not rem_goods.is_empty():
			var local_intel_sl: TraderIntel.CityMarketIntel
			if all_intel != null and not local_intel_dirty:
				local_intel_sl = (all_intel as Dictionary)[port_id]
			else:
				local_intel_sl = _fetch_city_intel(world_ctx, port_id, fleet, port_id, current_tick)
				if all_intel != null:
					(all_intel as Dictionary)[port_id] = local_intel_sl
			var needs_all_for_sl: bool = false
			for gid in rem_goods:
				if BigFrac.sign_of(local_intel_sl.consumption_of(gid)) <= 0 and local_intel_sl.buy_orders_of(gid).is_empty():
					needs_all_for_sl = true
					break
			if needs_all_for_sl and all_intel == null:
				all_intel = _fetch_all_intel(world_ctx, fleet, port_id, current_tick)
				local_intel_dirty = false
			var intel_for_sl: Dictionary = all_intel as Dictionary if all_intel != null else {port_id: local_intel_sl}
			if _execute_stop_loss(world_ctx, fleet, port_id, current_tick, rem_goods, intel_for_sl, all_events, sb_delta):
				return {"ok": true, "action": "liner_stop_loss", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}
			var fresh_local: TraderIntel.CityMarketIntel = _fetch_city_intel(world_ctx, port_id, fleet, port_id, current_tick)
			if all_intel != null:
				(all_intel as Dictionary)[port_id] = fresh_local
				local_intel_dirty = false
			elif liner_check_intel != null:
				(liner_check_intel as Dictionary)[port_id] = fresh_local
			var retry_sub: Variant = all_intel if all_intel != null else liner_check_intel
			if _try_dispatch_liner(world_ctx, fleet, port_id, current_tick, liner_mandate as Dictionary, all_events, retry_sub):
				return {"ok": true, "action": "liner_dispatched_after_sl", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}

		if not fleet.cargo_hold.has_active_cargo():
			var brk_res: Dictionary = _record_liner_failure_and_maybe_replan(world_ctx, fleet, port_id, current_tick)
			if bool(brk_res["replanned"]):
				var new_mandate: Variant = _active_liner_mandate(fid)
				if new_mandate != null:
					if _try_dispatch_liner(world_ctx, fleet, port_id, current_tick, new_mandate as Dictionary, all_events):
						return {"ok": true, "action": "liner_replanned_dispatched", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}
					_idle_next_check_tick[fid] = current_tick + _effective_idle_recheck_ticks()
					return {"ok": true, "action": "liner_replanned_idle", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}
			else:
				var wt: Variant = brk_res["wake_tick"]
				_idle_next_check_tick[fid] = int(wt) if wt != null else (current_tick + _effective_idle_recheck_ticks())
				return {"ok": true, "action": "liner_idle_wait", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}
		else:
			_idle_next_check_tick[fid] = current_tick + _effective_idle_recheck_ticks()
			return {"ok": true, "action": "liner_cargo_idle_wait", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}

	var max_evals: int = _effective_max_fleet_evals_per_tick()
	if max_evals > 0:
		if _tick_eval_cursor_tick != current_tick:
			_tick_eval_cursor_tick = current_tick
			_tick_eval_count = 0
		if _tick_eval_count >= max_evals:
			_idle_cooldown_skips += 1
			return {"ok": true, "action": "tick_eval_cap_wait", "accounting_events": all_events, "shipbuilding_consumed_delta": sb_delta}
		_tick_eval_count += 1

	if all_intel == null:
		all_intel = _fetch_all_intel(world_ctx, fleet, port_id, current_tick)
	elif local_intel_dirty:
		(all_intel as Dictionary)[port_id] = _fetch_city_intel(world_ctx, port_id, fleet, port_id, current_tick)

	var roamer_res: Dictionary = _dispatch_roamer_or_classic(
		world_ctx, fleet, port_id, current_tick, all_intel as Dictionary, all_events, sb_delta)
	return {
		"ok": true,
		"action": String(roamer_res.get("action", "idle_wait")),
		"accounting_events": all_events,
		"shipbuilding_consumed_delta": sb_delta,
	}


static func _seek_cand_less(a: Array, b: Array) -> bool:
	var c: int = BigFrac.cmp(a[0], b[0])
	if c != 0:
		return c < 0
	return String(a[1]) < String(b[1])


func export_save_state(prune_tick: int = -1) -> Dictionary:
	var burn_out: Dictionary = {}
	var use_prune: bool = prune_tick >= 0 and _advisor_enabled()
	var horizon_ticks: int = 0
	if use_prune:
		var adv: Dictionary = _advisor_config
		horizon_ticks = int(adv["burn_memory_horizon_days"]) * int(adv["ticks_per_day"])
	for ok in _burn_memory:
		var recs: Dictionary = _burn_memory[ok]
		var kept: Dictionary = {}
		for bk in recs:
			var rec: Dictionary = recs[bk]
			if use_prune and (prune_tick - int(rec["last_burn_tick"])) >= horizon_ticks:
				continue
			kept[bk] = [
				int(rec["last_burn_tick"]),
				TraderIntel.CityMarketIntel._pack_bf(rec["severity"] as Array),
			]
		if not kept.is_empty():
			burn_out[ok] = kept
	var fs_out: Dictionary = {}
	for fid_fs in _fleet_stats:
		var src_fs: Dictionary = _fleet_stats[fid_fs]
		var dst_fs: Dictionary = {}
		for fk in src_fs:
			var fv: Variant = src_fs[fk]
			var ft: int = typeof(fv)
			if fk == "fleet_id" or fk == "home_port_id":
				dst_fs[fk] = fv
			elif ft == TYPE_INT and int(fv) == 0:
				continue
			elif ft == TYPE_STRING and String(fv).is_empty():
				continue
			elif ft == TYPE_DICTIONARY and (fv as Dictionary).is_empty():
				continue
			elif ft == TYPE_ARRAY and (fv as Array).size() == 2 and fv[0] is PackedInt64Array and BigFrac.sign_of(fv) == 0:
				continue
			else:
				dst_fs[fk] = (fv as Dictionary).duplicate(true) if ft == TYPE_DICTIONARY else ((fv as Array).duplicate(true) if ft == TYPE_ARRAY else fv)
		fs_out[fid_fs] = dst_fs
	return {
		"last_arrival_processed_tick": _last_arrival_processed_tick.duplicate(true),
		"idle_next_check_tick": _idle_next_check_tick.duplicate(true),
		"forced_liquidation_goods": _forced_liquidation_goods.duplicate(true),
		"initial_stagger_initialized": _initial_stagger_initialized,
		"initial_start_tick": _initial_start_tick.duplicate(true),
		"away_hops": _away_hops.duplicate(true),
		"planned_returns": _planned_returns.duplicate(true),
		"planned_reposition_buys": _planned_reposition_buys.duplicate(true),
		"fleet_stats": fs_out,
		"exp_window_trade_dispatches": _exp_window_trade_dispatches.duplicate(true),
		"exp_window_trade_load_sum": _exp_window_trade_load_sum.duplicate(true),
		"pending_ship_expansion": _pending_ship_expansion.duplicate(true),
		"pending_expansion_approved_day": _pending_expansion_approved_day.duplicate(true),
		"added_ship_seq": _added_ship_seq.duplicate(true),
		"added_ship_crews": _added_ship_crews.duplicate(true),
		"last_review_operating_net_raw": _last_review_operating_net_raw.duplicate(true),
		"pending_review_operating_net_raw": _pending_review_operating_net_raw.duplicate(true),
		"exp_ledger_cursor": _exp_ledger_cursor,
		"mandates": _mandates.duplicate(true),
		"advisor_owner_phase": _advisor_owner_phase.duplicate(true),
		"advisor_phases_initialized": _advisor_phases_initialized,
		"advisor_phases_injected": _advisor_phases_injected,
		"injected_dispersion_picks": _injected_dispersion_picks.duplicate(true),
		"burn_memory": burn_out,
		"pending_leg_expectations": _pending_leg_expectations.duplicate(true),
		"liner_unprofitable_streak": _liner_unprofitable_streak.duplicate(true),
		"liner_last_fail_mark": _liner_last_fail_mark.duplicate(true),
		"broken_liner_fleets": _broken_liner_fleets.duplicate(true),
		"last_emergency_replan_tick": _last_emergency_replan_tick.duplicate(true),
		"decision_evaluations": _decision_evaluations,
		"idle_cooldown_skips": _idle_cooldown_skips,
		"quick_reject_skips": _quick_reject_skips,
		"trade_dispatches": _trade_dispatches,
		"reposition_dispatches": _reposition_dispatches,
		"stop_loss_local_liquidations": _stop_loss_local_liquidations,
		"stop_loss_relocation_dispatches": _stop_loss_relocation_dispatches,
		"buy_order_deliveries": _buy_order_deliveries,
		"ships_added": _ships_added,
		"crew_added": _crew_added,
		"ship_purchase_spend_raw": _ship_purchase_spend_raw,
		"stop_loss_local_sold_qty_raw": _stop_loss_local_sold_qty_raw,
		"stop_loss_relocation_qty_raw": _stop_loss_relocation_qty_raw,
		"expected_trade_profit_raw_total": _expected_trade_profit_raw_total,
		"top_k_dispersed_dispatches": _top_k_dispersed_dispatches,
		"preventive_restock_dispatches": _preventive_restock_dispatches,
		"liner_trade_dispatches": _liner_trade_dispatches,
		"liner_empty_reposition_dispatches": _liner_empty_reposition_dispatches,
		"liner_skip_stop_dispatches": _liner_skip_stop_dispatches,
		"liner_circuit_breaker_triggers": _liner_circuit_breaker_triggers,
		"advisor_reviews_run": _advisor_reviews_run,
		"burn_memory_records_logged": _burn_memory_records_logged,
		"roamer_trade_dispatches": _roamer_trade_dispatches,
		"liner_stop_loss_local_liquidations": _liner_stop_loss_local_liquidations,
		"roamer_stop_loss_local_liquidations": _roamer_stop_loss_local_liquidations,
		"liner_stop_loss_local_sold_qty_raw": _liner_stop_loss_local_sold_qty_raw,
		"roamer_stop_loss_local_sold_qty_raw": _roamer_stop_loss_local_sold_qty_raw,
		"non_trade_ship_ai_purchase_count": _non_trade_ship_ai_purchase_count,
		"last_owner_fleet_counts": _last_owner_fleet_counts.duplicate(true),
		"tick_eval_cursor_tick": _tick_eval_cursor_tick,
		"tick_eval_count": _tick_eval_count,
	}


func restore_save_state(st: Dictionary) -> Dictionary:
	_last_arrival_processed_tick = (st["last_arrival_processed_tick"] as Dictionary).duplicate(true)
	_idle_next_check_tick = (st["idle_next_check_tick"] as Dictionary).duplicate(true)
	_forced_liquidation_goods = (st["forced_liquidation_goods"] as Dictionary).duplicate(true)
	_initial_stagger_initialized = bool(st["initial_stagger_initialized"])
	_initial_start_tick = (st["initial_start_tick"] as Dictionary).duplicate(true)
	_away_hops = (st["away_hops"] as Dictionary).duplicate(true)
	_planned_returns = (st["planned_returns"] as Dictionary).duplicate(true)
	_planned_reposition_buys = (st["planned_reposition_buys"] as Dictionary).duplicate(true)
	_fleet_stats = {}
	var fs_in: Dictionary = st["fleet_stats"] as Dictionary
	for fid_fs in fs_in:
		var saved_fs: Dictionary = fs_in[fid_fs]
		var full_fs: Dictionary = TraderIntel.make_mutable_fleet_telemetry(
			String(saved_fs.get("fleet_id", fid_fs)), saved_fs.get("home_port_id", null))
		for fk in saved_fs:
			var fv: Variant = saved_fs[fk]
			full_fs[fk] = (fv as Dictionary).duplicate(true) if typeof(fv) == TYPE_DICTIONARY else ((fv as Array).duplicate(true) if typeof(fv) == TYPE_ARRAY else fv)
		_fleet_stats[fid_fs] = full_fs
	_exp_window_trade_dispatches = (st["exp_window_trade_dispatches"] as Dictionary).duplicate(true)
	_exp_window_trade_load_sum = (st["exp_window_trade_load_sum"] as Dictionary).duplicate(true)
	_pending_ship_expansion = (st["pending_ship_expansion"] as Dictionary).duplicate(true)
	_pending_expansion_approved_day = (st["pending_expansion_approved_day"] as Dictionary).duplicate(true)
	_added_ship_seq = (st["added_ship_seq"] as Dictionary).duplicate(true)
	_added_ship_crews = (st["added_ship_crews"] as Dictionary).duplicate(true)
	_last_review_operating_net_raw = (st["last_review_operating_net_raw"] as Dictionary).duplicate(true)
	_pending_review_operating_net_raw = (st["pending_review_operating_net_raw"] as Dictionary).duplicate(true)
	_exp_ledger_cursor = int(st["exp_ledger_cursor"])
	_mandates = (st["mandates"] as Dictionary).duplicate(true)
	_advisor_owner_phase = (st["advisor_owner_phase"] as Dictionary).duplicate(true)
	_advisor_phases_initialized = bool(st["advisor_phases_initialized"])
	_advisor_phases_injected = bool(st["advisor_phases_injected"])
	_injected_dispersion_picks = (st["injected_dispersion_picks"] as Dictionary).duplicate(true)
	_burn_memory = {}
	var bm_in: Dictionary = st["burn_memory"] as Dictionary
	for ok_bm in bm_in:
		var recs_in: Dictionary = bm_in[ok_bm]
		var recs_out: Dictionary = {}
		for bk_v in recs_in:
			var bk_s: String = String(bk_v)
			var rv: Variant = recs_in[bk_v]
			if rv is Array:
				var ra: Array = rv
				var parts: PackedStringArray = bk_s.split(TraderAdvisor.KEY_SEP)
				var pid_b: String = parts[0] if parts.size() >= 1 else ""
				var gid_b: String = parts[1] if parts.size() >= 2 else ""
				recs_out[bk_s] = {
					"port_id": pid_b,
					"good_id": gid_b,
					"last_burn_tick": int(ra[0]),
					"severity": TraderIntel.CityMarketIntel._unpack_bf(ra[1]),
				}
			else:
				var rd: Dictionary = (rv as Dictionary).duplicate(true)
				if rd.has("severity") and rd["severity"] is Array:
					var sa: Array = rd["severity"] as Array
					if sa.size() == 2 and (typeof(sa[0]) == TYPE_INT or typeof(sa[1]) == TYPE_INT):
						rd["severity"] = TraderIntel.CityMarketIntel._unpack_bf(sa)
				recs_out[bk_s] = rd
		if not recs_out.is_empty():
			_burn_memory[String(ok_bm)] = recs_out
	_pending_leg_expectations = (st["pending_leg_expectations"] as Dictionary).duplicate(true)
	_liner_unprofitable_streak = (st["liner_unprofitable_streak"] as Dictionary).duplicate(true)
	_liner_last_fail_mark = (st["liner_last_fail_mark"] as Dictionary).duplicate(true)
	_broken_liner_fleets = (st["broken_liner_fleets"] as Dictionary).duplicate(true)
	_last_emergency_replan_tick = (st["last_emergency_replan_tick"] as Dictionary).duplicate(true)
	_decision_evaluations = int(st["decision_evaluations"])
	_idle_cooldown_skips = int(st["idle_cooldown_skips"])
	_quick_reject_skips = int(st["quick_reject_skips"])
	_trade_dispatches = int(st["trade_dispatches"])
	_reposition_dispatches = int(st["reposition_dispatches"])
	_stop_loss_local_liquidations = int(st["stop_loss_local_liquidations"])
	_stop_loss_relocation_dispatches = int(st["stop_loss_relocation_dispatches"])
	_buy_order_deliveries = int(st["buy_order_deliveries"])
	_ships_added = int(st["ships_added"])
	_crew_added = int(st["crew_added"])
	_ship_purchase_spend_raw = int(st["ship_purchase_spend_raw"])
	_stop_loss_local_sold_qty_raw = int(st["stop_loss_local_sold_qty_raw"])
	_stop_loss_relocation_qty_raw = int(st["stop_loss_relocation_qty_raw"])
	_expected_trade_profit_raw_total = int(st["expected_trade_profit_raw_total"])
	_top_k_dispersed_dispatches = int(st["top_k_dispersed_dispatches"])
	_preventive_restock_dispatches = int(st["preventive_restock_dispatches"])
	_liner_trade_dispatches = int(st["liner_trade_dispatches"])
	_liner_empty_reposition_dispatches = int(st["liner_empty_reposition_dispatches"])
	_liner_skip_stop_dispatches = int(st["liner_skip_stop_dispatches"])
	_liner_circuit_breaker_triggers = int(st["liner_circuit_breaker_triggers"])
	_advisor_reviews_run = int(st["advisor_reviews_run"])
	_burn_memory_records_logged = int(st["burn_memory_records_logged"])
	_roamer_trade_dispatches = int(st["roamer_trade_dispatches"])
	_liner_stop_loss_local_liquidations = int(st["liner_stop_loss_local_liquidations"])
	_roamer_stop_loss_local_liquidations = int(st["roamer_stop_loss_local_liquidations"])
	_liner_stop_loss_local_sold_qty_raw = int(st["liner_stop_loss_local_sold_qty_raw"])
	_roamer_stop_loss_local_sold_qty_raw = int(st["roamer_stop_loss_local_sold_qty_raw"])
	_non_trade_ship_ai_purchase_count = int(st["non_trade_ship_ai_purchase_count"])
	_last_owner_fleet_counts = (st.get("last_owner_fleet_counts", {}) as Dictionary).duplicate(true)
	_tick_eval_cursor_tick = int(st.get("tick_eval_cursor_tick", NO_TICK))
	_tick_eval_count = int(st.get("tick_eval_count", 0))
	_advisor_memo.clear()
	_sea_distance_cache_cities = PackedStringArray()
	_sea_distance_cache.clear()
	_sea_route_total_cache.clear()
	_per_good_spaces_micro_cache.clear()
	_per_good_spaces_source_ref = null
	return {"ok": true}
