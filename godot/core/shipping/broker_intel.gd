extends RefCounted
## F2 牙行延遲情報系統（對應 Python silver_sim/broker_intel.py）。
## 核心紀律：
## 1. 100% 零 float、零浮點字面值；連續均值回歸與健康度統計全採 BigInt／BigFrac。
## 2. 嚴守跨商零偷窺、禁止 0-tick 跨海接力、靠港／出航雙向郵袋同步與可獨立開關之粉筆註記。
## 3. 完整實作 trader_ai.gd 所需的 5 組 intel_provider 接口，並零修改 trader_intel.gd。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const Market = preload("res://core/economy/market.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")

## 預設每日小時數（用途：情境未提供 config.ticks_per_day 時回退；單位：tick／日；來源：economy_rules.json 規格已定）。
const DEFAULT_TICKS_PER_DAY: int = 24
## 預設均值回歸期（用途：BrokerIntelConfig 預設天數；單位：日；來源：broker_intel.py L56 規格已定）。
const DEFAULT_REVERSION_HORIZON_DAYS: int = 30
## 預設過期特產／非特產回歸目標庫存天數（用途：均值回歸終點；單位：日；來源：broker_intel.py L57-58 規格已定）。
const DEFAULT_STALE_SPECIALTY_DAYS: int = 28
const DEFAULT_STALE_NON_SPECIALTY_DAYS: int = 10
## 預設未知港保底日耗（用途：從未探明港口安全估計；單位：份／日；來源：broker_intel.py L59 規格已定）。
const DEFAULT_UNKNOWN_PORT_DAILY_DEMAND: int = 1
## 預設本港出港粉筆註記權重與視窗（用途：預設 3/4 投射權重與 7 日失效期；來源：broker_intel.py L62-63 規格已定）。
const DEFAULT_CHALKBOARD_WEIGHT_NUM: int = 3
const DEFAULT_CHALKBOARD_WEIGHT_DEN: int = 4
const DEFAULT_CHALKBOARD_HORIZON_DAYS: int = 7
## 預設宏觀統計引擎視窗與陳舊天數門檻（用途：舊版黃金未含新鍵時之回退；單位：日；來源：economy_rules.json 規格已定）。
const DEFAULT_MACRO_SHORT_WINDOW_DAYS: int = 30
const DEFAULT_MACRO_LONG_WINDOW_DAYS: int = 360
const DEFAULT_MACRO_STALE_AGE_DAYS: int = 15
const MIN_HORIZON_DAYS: int = 1
## 觸發失效快照衍生快取修剪門檻（用途：控制 _prep_cache/_sat_cache 條目上限；單位：條；來源：效能優化規格已定）。
const CACHE_PRUNE_THRESHOLD: int = 512

const OWNER_SEP: String = ":"
const TRADER_OWNER_PREFIX: String = "trader:"
const CACHE_KEY_SEP: String = "|"
const CACHE_SUB_SEP: String = ";"
const UNKNOWN_PORT_PREFIX: String = "__unknown__:"

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"


static func _fail_res(err_msg: String) -> Dictionary:
	Int128Math._fail(err_msg)
	return {"ok": false, "error": err_msg}


static func _parse_bf(v: Variant) -> Array:
	if v is PackedInt64Array:
		return BigFrac.from_int_frac(v)
	if typeof(v) == TYPE_INT:
		return BigFrac.from_int(v)
	if v is Array:
		var arr: Array = v
		if BigFrac.is_valid(arr):
			return arr
		if arr.size() == 2:
			return BigFrac.from_text_pair(arr)
	return BigFrac.from_variant(v)


static func _is_bool(v: Variant) -> bool:
	return typeof(v) == TYPE_BOOL


## 將業主識別（[type_str, entity_id] 或字串）轉為確定性字串鍵（嚴格區分帳號類型與 entity_id）。
static func owner_book_key(owner_account: Variant) -> String:
	if owner_account is Array:
		var arr: Array = owner_account
		if arr.size() == 2:
			return "%s%s%s" % [String(arr[0]), OWNER_SEP, String(arr[1])]
	return String(owner_account)


## 建構並嚴格檢核 BrokerIntelConfig 設定字典（零浮點，分數參數轉為 BigFrac）。
static func make_config(raw: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var enabled_v: Variant = raw.get("enabled", true)
	if not _is_bool(enabled_v):
		return _fail_res(ERR_VALUE)
	var seed_v: Variant = raw.get("seed_initial_world_snapshots", true)
	if not _is_bool(seed_v):
		return _fail_res(ERR_VALUE)
	var rev_days: int = int(raw.get("reversion_horizon_days", DEFAULT_REVERSION_HORIZON_DAYS))
	if rev_days < MIN_HORIZON_DAYS:
		return _fail_res(ERR_VALUE)

	var spec_days: Array = _parse_bf(raw.get("stale_specialty_target_days", DEFAULT_STALE_SPECIALTY_DAYS))
	if spec_days.is_empty() or BigFrac.sign_of(spec_days) < 0:
		return _fail_res(ERR_VALUE)
	var non_spec_days: Array = _parse_bf(raw.get("stale_non_specialty_target_days", DEFAULT_STALE_NON_SPECIALTY_DAYS))
	if non_spec_days.is_empty() or BigFrac.sign_of(non_spec_days) < 0:
		return _fail_res(ERR_VALUE)
	var unk_demand: Array = _parse_bf(raw.get("unknown_port_fallback_daily_demand", DEFAULT_UNKNOWN_PORT_DAILY_DEMAND))
	if unk_demand.is_empty() or BigFrac.sign_of(unk_demand) <= 0:
		return _fail_res(ERR_VALUE)

	var glob_bo_v: Variant = raw.get("global_broadcast_buy_orders", true)
	if not _is_bool(glob_bo_v):
		return _fail_res(ERR_VALUE)
	var chalk_on_v: Variant = raw.get("enable_local_departure_chalkboard", false)
	if not _is_bool(chalk_on_v):
		return _fail_res(ERR_VALUE)

	var default_w: Array = BigFrac.make_ints(DEFAULT_CHALKBOARD_WEIGHT_NUM, DEFAULT_CHALKBOARD_WEIGHT_DEN)
	var chalk_w: Array = _parse_bf(raw["local_departure_projection_weight"]) if raw.has("local_departure_projection_weight") else default_w
	if chalk_w.is_empty() or BigFrac.sign_of(chalk_w) < 0 or BigFrac.cmp(chalk_w, BigFrac.one()) > 0:
		return _fail_res(ERR_VALUE)
	var chalk_days: int = int(raw.get("local_departure_horizon_days", DEFAULT_CHALKBOARD_HORIZON_DAYS))
	if chalk_days < MIN_HORIZON_DAYS:
		return _fail_res(ERR_VALUE)
	var macro_short: int = int(raw.get("macro_stats_short_window_days", DEFAULT_MACRO_SHORT_WINDOW_DAYS))
	if macro_short < MIN_HORIZON_DAYS:
		return _fail_res(ERR_VALUE)
	var macro_long: int = int(raw.get("macro_stats_long_window_days", DEFAULT_MACRO_LONG_WINDOW_DAYS))
	if macro_long < macro_short:
		return _fail_res(ERR_VALUE)
	var macro_stale: int = int(raw.get("macro_stats_stale_age_days", DEFAULT_MACRO_STALE_AGE_DAYS))
	if macro_stale < MIN_HORIZON_DAYS:
		return _fail_res(ERR_VALUE)

	return {
		"ok": true,
		"config": {
			"enabled": bool(enabled_v),
			"seed_initial_world_snapshots": bool(seed_v),
			"reversion_horizon_days": rev_days,
			"stale_specialty_target_days": spec_days,
			"stale_non_specialty_target_days": non_spec_days,
			"unknown_port_fallback_daily_demand": unk_demand,
			"global_broadcast_buy_orders": bool(glob_bo_v),
			"enable_local_departure_chalkboard": bool(chalk_on_v),
			"local_departure_projection_weight": chalk_w,
			"local_departure_horizon_days": chalk_days,
			"macro_stats_short_window_days": macro_short,
			"macro_stats_long_window_days": macro_long,
			"macro_stats_stale_age_days": macro_stale,
		},
	}


# ---------------------------------------------------------------- 實例狀態與建構

var _config: Dictionary = {}
var is_valid: bool = true

var _port_ledgers: Dictionary = {}
var _owner_ledgers: Dictionary = {}
var _carried_mailbags: Dictionary = {}
var _local_departures: Dictionary = {}

## 均存於網路實例內部，零修改 trader_intel.gd。
var _reverted_cache_tick: int = -1
var _reverted_cache: Dictionary = {}
var _prep_cache: Dictionary = {}
var _sat_cache: Dictionary = {}
var _live_orders_cache: Dictionary = {}

var _arrival_sync_count: int = 0
var _departure_sync_count: int = 0
var _mailbag_deliveries: int = 0
var _port_snapshots_updated_by_mailbag: int = 0
var _owner_snapshots_pulled_from_port: int = 0


func _init(p_raw_config: Dictionary = {}) -> void:
	var cfg_r: Dictionary = make_config(p_raw_config)
	if not cfg_r.get("ok", false):
		is_valid = false
		return
	_config = cfg_r["config"]


static func create(p_raw_config: Dictionary = {}) -> Dictionary:
	Int128Math.clear_error()
	var inst: Variant = new(p_raw_config)
	if not inst.is_valid:
		return _fail_res(Int128Math.take_error())
	return {"ok": true, "network": inst}


func config() -> Dictionary:
	return _config.duplicate(true)


static func _ticks_per_day(world_ctx: Dictionary) -> int:
	var cfg: Variant = world_ctx.get("config", null)
	if cfg is Dictionary and (cfg as Dictionary).has("ticks_per_day"):
		return int((cfg as Dictionary)["ticks_per_day"])
	if world_ctx.has("ticks_per_day"):
		return int(world_ctx["ticks_per_day"])
	return DEFAULT_TICKS_PER_DAY


static func _extract_fleets(world_ctx: Dictionary) -> Array:
	if world_ctx.has("fleets") and world_ctx["fleets"] is Array:
		return world_ctx["fleets"]
	if world_ctx.has("fleet_registry") and world_ctx["fleet_registry"] != null:
		return (world_ctx["fleet_registry"] as Object).call("list_fleets")
	return []


static func _sorted_city_ids(world_ctx: Dictionary) -> PackedStringArray:
	var cities: Dictionary = world_ctx["cities"]
	var keys: Array = cities.keys()
	keys.sort()
	return PackedStringArray(keys)


func _get_owner_ledger_by_key(owner_key: String) -> Dictionary:
	if not _owner_ledgers.has(owner_key):
		_owner_ledgers[owner_key] = {}
	return _owner_ledgers[owner_key]


func _resolve_owner_key_and_ledger(owner_account: Variant) -> Array:
	var key: String = owner_book_key(owner_account)
	if _owner_ledgers.has(key):
		return [key, _owner_ledgers[key]]
	if key.find(OWNER_SEP) < 0:
		var trader_key: String = TRADER_OWNER_PREFIX + key
		if _owner_ledgers.has(trader_key):
			return [trader_key, _owner_ledgers[trader_key]]
		return [trader_key, null]
	return [key, null]


func _prune_chalkboard_on_snapshot(
		observer_port_id: String,
		target_port_id: String,
		new_observed_tick: int) -> void:
	if not _local_departures.has(observer_port_id):
		return
	var by_dest: Dictionary = _local_departures[observer_port_id]
	if not by_dest.has(target_port_id):
		return
	var entries: Array = by_dest[target_port_id]
	var kept: Array = []
	for e_v in entries:
		var e: Dictionary = e_v
		if int(e["departure_tick"]) > new_observed_tick:
			kept.append(e)
	if kept.is_empty():
		by_dest.erase(target_port_id)
	else:
		by_dest[target_port_id] = kept


# ---------------------------------------------------------------- 初始化與靠港／出航雙向同步

func initialize_world(world_ctx: Dictionary, current_tick: int = 0) -> Dictionary:
	_port_ledgers.clear()
	_owner_ledgers.clear()
	_carried_mailbags.clear()
	_local_departures.clear()
	_reverted_cache_tick = -1
	_reverted_cache.clear()
	_prep_cache.clear()
	_sat_cache.clear()
	_live_orders_cache.clear()
	_arrival_sync_count = 0
	_departure_sync_count = 0
	_mailbag_deliveries = 0
	_port_snapshots_updated_by_mailbag = 0
	_owner_snapshots_pulled_from_port = 0

	var city_ids: PackedStringArray = _sorted_city_ids(world_ctx)
	for cid in city_ids:
		_port_ledgers[cid] = {}

	var owner_set: Dictionary = {}
	for fl_v in _extract_fleets(world_ctx):
		var fl: Object = fl_v as Object
		owner_set[owner_book_key(fl.get("owner_account_ref"))] = true
	var owner_keys: Array = owner_set.keys()
	owner_keys.sort()
	for ok in owner_keys:
		_owner_ledgers[String(ok)] = {}

	if bool(_config["seed_initial_world_snapshots"]):
		var baseline: Dictionary = {}
		for cid in city_ids:
			var cap_r: Dictionary = TraderIntel.capture_live_city_intel(world_ctx, cid, current_tick, true)
			if not cap_r.get("ok", false):
				return cap_r
			baseline[cid] = cap_r["intel"]
		for cid in city_ids:
			_port_ledgers[cid] = baseline.duplicate()
		for ok in owner_keys:
			_owner_ledgers[String(ok)] = baseline.duplicate()

	return {"ok": true}


func on_fleet_arrival(
		world_ctx: Dictionary,
		fleet: Object,
		port_id: String,
		current_tick: int) -> Dictionary:
	if not _port_ledgers.has(port_id):
		_port_ledgers[port_id] = {}
	var port_ledger: Dictionary = _port_ledgers[port_id]
	var owner_key: String = owner_book_key(fleet.get("owner_account_ref"))
	var owner_ledger: Dictionary = _get_owner_ledger_by_key(owner_key)
	var fleet_id: String = String(fleet.get("fleet_id"))

	if _carried_mailbags.has(fleet_id):
		var mailbag: Dictionary = _carried_mailbags[fleet_id]
		_carried_mailbags.erase(fleet_id)
		_mailbag_deliveries += 1
		var bag_cids: Array = mailbag.keys()
		bag_cids.sort()
		for cid_v in bag_cids:
			var cid: String = String(cid_v)
			if cid == port_id:
				continue
			var snap: TraderIntel.CityMarketIntel = mailbag[cid]
			var existing: Variant = port_ledger.get(cid, null)
			if existing == null or snap.observed_tick > (existing as TraderIntel.CityMarketIntel).observed_tick:
				port_ledger[cid] = snap
				_port_snapshots_updated_by_mailbag += 1
				_prune_chalkboard_on_snapshot(port_id, cid, snap.observed_tick)

	var live_r: Dictionary = TraderIntel.capture_live_city_intel(world_ctx, port_id, current_tick, true)
	if not live_r.get("ok", false):
		return live_r
	var live_port_snap: TraderIntel.CityMarketIntel = live_r["intel"]

	var ex_port: Variant = port_ledger.get(port_id, null)
	if ex_port == null or live_port_snap.observed_tick >= (ex_port as TraderIntel.CityMarketIntel).observed_tick:
		port_ledger[port_id] = live_port_snap
	var ex_owner: Variant = owner_ledger.get(port_id, null)
	if ex_owner == null or live_port_snap.observed_tick >= (ex_owner as TraderIntel.CityMarketIntel).observed_tick:
		owner_ledger[port_id] = live_port_snap

	var p_cids: Array = port_ledger.keys()
	p_cids.sort()
	for cid_v2 in p_cids:
		var cid2: String = String(cid_v2)
		if cid2 == port_id:
			continue
		var p_snap: TraderIntel.CityMarketIntel = port_ledger[cid2]
		var o_snap: Variant = owner_ledger.get(cid2, null)
		if o_snap == null or p_snap.observed_tick > (o_snap as TraderIntel.CityMarketIntel).observed_tick:
			owner_ledger[cid2] = p_snap
			_owner_snapshots_pulled_from_port += 1

	_arrival_sync_count += 1
	return {"ok": true}


func on_fleet_departure(
		world_ctx: Dictionary,
		fleet: Object,
		origin_port_id: String,
		current_tick: int) -> Dictionary:
	if not _port_ledgers.has(origin_port_id):
		_port_ledgers[origin_port_id] = {}
	var port_ledger: Dictionary = _port_ledgers[origin_port_id]
	var owner_key: String = owner_book_key(fleet.get("owner_account_ref"))
	var owner_ledger: Dictionary = _get_owner_ledger_by_key(owner_key)
	var fleet_id: String = String(fleet.get("fleet_id"))

	var live_r: Dictionary = TraderIntel.capture_live_city_intel(world_ctx, origin_port_id, current_tick, true)
	if not live_r.get("ok", false):
		return live_r
	var live_origin_snap: TraderIntel.CityMarketIntel = live_r["intel"]

	var ex_port: Variant = port_ledger.get(origin_port_id, null)
	if ex_port == null or live_origin_snap.observed_tick >= (ex_port as TraderIntel.CityMarketIntel).observed_tick:
		port_ledger[origin_port_id] = live_origin_snap
	var ex_owner: Variant = owner_ledger.get(origin_port_id, null)
	if ex_owner == null or live_origin_snap.observed_tick >= (ex_owner as TraderIntel.CityMarketIntel).observed_tick:
		owner_ledger[origin_port_id] = live_origin_snap

	# 嚴禁把業主既有遠方外港快照倒寫回出發港牙行，杜絕 0-tick 跨海接力。
	var p_cids: Array = port_ledger.keys()
	p_cids.sort()
	for cid_v in p_cids:
		var cid: String = String(cid_v)
		if cid == origin_port_id:
			continue
		var p_snap: TraderIntel.CityMarketIntel = port_ledger[cid]
		var o_snap: Variant = owner_ledger.get(cid, null)
		if o_snap == null or p_snap.observed_tick > (o_snap as TraderIntel.CityMarketIntel).observed_tick:
			owner_ledger[cid] = p_snap
			_owner_snapshots_pulled_from_port += 1

	_carried_mailbags[fleet_id] = owner_ledger.duplicate()

	var voyage: Variant = fleet.get("voyage")
	if bool(_config["enable_local_departure_chalkboard"]) and voyage != null:
		var dest_port_id: String = ""
		if voyage is Dictionary and (voyage as Dictionary).has("route"):
			var route: Dictionary = (voyage as Dictionary)["route"]
			dest_port_id = String(route.get("destination", route.get("destination_port_id", "")))
		if dest_port_id != "":
			var ch: Object = fleet.get("cargo_hold") as Object
			var cargo_items: Array = []
			for gid_v in (ch.call("list_active_goods") as PackedStringArray):
				var gid: String = String(gid_v)
				var q_raw: int = int(ch.call("quantity_of", gid))
				if q_raw > 0:
					cargo_items.append([gid, q_raw])
			if not cargo_items.is_empty():
				var horizon_ticks: int = int(_config["local_departure_horizon_days"]) * _ticks_per_day(world_ctx)
				var min_keep_tick: int = current_tick - horizon_ticks
				if not _local_departures.has(origin_port_id):
					_local_departures[origin_port_id] = {}
				var by_dest: Dictionary = _local_departures[origin_port_id]
				var prev_entries: Array = by_dest.get(dest_port_id, [])
				var next_entries: Array = []
				for pe_v in prev_entries:
					var pe: Dictionary = pe_v
					if int(pe["departure_tick"]) >= min_keep_tick:
						next_entries.append(pe)
				next_entries.append({
					"departure_tick": current_tick,
					"owner_key": owner_key,
					"dest_port_id": dest_port_id,
					"cargo_raw_by_good": cargo_items,
				})
				by_dest[dest_port_id] = next_entries

	_departure_sync_count += 1
	return {"ok": true}


# ---------------------------------------------------------------- 即時急單快取、保底與均值回歸

static func _ref_rate_fingerprint(ref_rate: Dictionary) -> String:
	var ks: Array = ref_rate.keys()
	ks.sort()
	var parts: PackedStringArray = PackedStringArray()
	for k in ks:
		var f: PackedInt64Array = ref_rate[k]
		parts.append("%s:%d/%d" % [String(k), f[0], f[1]])
	return CACHE_SUB_SEP.join(parts)


static func _buy_orders_equal(a: Dictionary, b: Dictionary) -> bool:
	if a.size() != b.size():
		return false
	for gid_v in a:
		var gid: String = String(gid_v)
		if not b.has(gid):
			return false
		var la: Array = a[gid]
		var lb: Array = b[gid]
		if la.size() != lb.size():
			return false
		for i in range(la.size()):
			var ea: Dictionary = la[i]
			var eb: Dictionary = lb[i]
			if int(ea["remaining_qty_raw"]) != int(eb["remaining_qty_raw"]):
				return false
			if not BigFrac.eq(ea["effective_unit_price"], eb["effective_unit_price"]):
				return false
	return true


func _live_buy_orders_for_city(world_ctx: Dictionary, city_id: String) -> Array:
	var city_ctx: Dictionary = (world_ctx["cities"] as Dictionary)[city_id]
	var book_v: Variant = city_ctx.get("buy_order_book", null)
	if book_v == null:
		return [{}, ""]
	var book: BuyOrders = book_v as BuyOrders
	if book.is_empty():
		return [{}, ""]
	var market: Market = city_ctx["market"]
	var city_wh: Variant = city_ctx.get("city_warehouse", market.city_warehouse)
	var book_ver: int = book.version()
	var active_goods: PackedStringArray = book.sorted_active_good_ids()

	var gs_parts: PackedStringArray = PackedStringArray()
	for gid in active_goods:
		var wh_q: int = int((city_wh as Object).call("quantity_of", gid))
		var mp: PackedInt64Array = market.min_buy_price_today(gid)
		var mp_s: String = "%d/%d" % [mp[0], mp[1]] if not mp.is_empty() else "-"
		gs_parts.append("%s:%d:%s" % [gid, wh_q, mp_s])
	var goods_state_fp: String = CACHE_SUB_SEP.join(gs_parts)
	var ref_fp: String = _ref_rate_fingerprint(market.pricing_reference_rate)

	if _live_orders_cache.has(city_id):
		var c: Array = _live_orders_cache[city_id]
		if c[0] == book and int(c[1]) == book_ver and String(c[2]) == ref_fp and String(c[3]) == goods_state_fp:
			return [c[4], c[5]]

	var buy_orders: Dictionary = {}
	var fp_parts: PackedStringArray = PackedStringArray()
	for gid in active_goods:
		var active: Array = book.active_orders_for_good(gid, market)
		if active.is_empty():
			continue
		var entries: Array = []
		var item_fps: PackedStringArray = PackedStringArray()
		for o_v in active:
			var o: Dictionary = o_v
			var eff_px: Array = BuyOrders.effective_buy_order_unit_price(o, market)
			var rq: int = int(o["remaining_qty_raw"])
			entries.append({
				"remaining_qty_raw": rq,
				"effective_unit_price": eff_px,
			})
			item_fps.append("%d,%s/%s" % [rq, BigInt.to_text(eff_px[0]), BigInt.to_text(eff_px[1])])
		buy_orders[gid] = entries
		fp_parts.append("%s=%s" % [gid, CACHE_KEY_SEP.join(item_fps)])
	var fp_str: String = CACHE_SUB_SEP.join(fp_parts)
	_live_orders_cache[city_id] = [book, book_ver, ref_fp, goods_state_fp, buy_orders, fp_str]
	return [buy_orders, fp_str]


func _advance_cache_tick(current_tick: int) -> void:
	if _reverted_cache_tick != current_tick:
		_reverted_cache.clear()
		_reverted_cache_tick = current_tick
		if _prep_cache.size() > CACHE_PRUNE_THRESHOLD or _sat_cache.size() > CACHE_PRUNE_THRESHOLD:
			prune_stale_caches()


## 清除已不在現役港簿、商號簿與郵袋中的過期快照衍生快取（100% 數學無損）。
func prune_stale_caches() -> Dictionary:
	var live_ids: Dictionary = {}
	for port_book_v in _port_ledgers.values():
		for snap_v in (port_book_v as Dictionary).values():
			if snap_v is Object:
				live_ids[(snap_v as Object).get_instance_id()] = true
	for owner_book_v in _owner_ledgers.values():
		for snap_v in (owner_book_v as Dictionary).values():
			if snap_v is Object:
				live_ids[(snap_v as Object).get_instance_id()] = true
	for mail_dict_v in _carried_mailbags.values():
		for snap_v in (mail_dict_v as Dictionary).values():
			if snap_v is Object:
				live_ids[(snap_v as Object).get_instance_id()] = true

	var prep_removed: int = 0
	var dead_prep_keys: Array = []
	for k in _prep_cache:
		if not live_ids.has(int(k)):
			dead_prep_keys.append(k)
	for dk in dead_prep_keys:
		_prep_cache.erase(dk)
		prep_removed += 1

	var sat_removed: int = 0
	var dead_sat_keys: Array = []
	for sk in _sat_cache:
		var pair: Array = _sat_cache[sk]
		var raw_snap: Variant = pair[0]
		if not (raw_snap is Object) or not live_ids.has((raw_snap as Object).get_instance_id()):
			dead_sat_keys.append(sk)
	for dsk in dead_sat_keys:
		_sat_cache.erase(dsk)
		sat_removed += 1

	return {
		"live_snapshot_count": live_ids.size(),
		"prep_removed": prep_removed,
		"sat_removed": sat_removed,
		"prep_remaining": _prep_cache.size(),
		"sat_remaining": _sat_cache.size(),
	}


func _build_unknown_port_fallback(
		world_ctx: Dictionary,
		city_id: String,
		current_tick: int) -> TraderIntel.CityMarketIntel:
	_advance_cache_tick(current_tick)

	var live_orders: Dictionary = {}
	var orders_fp: String = ""
	if bool(_config["global_broadcast_buy_orders"]):
		var lr: Array = _live_buy_orders_for_city(world_ctx, city_id)
		live_orders = lr[0]
		orders_fp = lr[1]

	var cache_key: String = "%s%s%s%s" % [UNKNOWN_PORT_PREFIX, city_id, CACHE_KEY_SEP, orders_fp]
	if _reverted_cache.has(cache_key):
		return (_reverted_cache[cache_key] as Array)[1] as TraderIntel.CityMarketIntel

	var city_ctx: Dictionary = (world_ctx["cities"] as Dictionary)[city_id]
	var market: Market = city_ctx["market"]
	var tset: Dictionary = {}
	if city_ctx.has("tracked_goods"):
		for g in city_ctx["tracked_goods"]:
			tset[String(g)] = true
	else:
		for g in market.daily_consumption:
			tset[String(g)] = true
		for g in market.pricing_reference_rate:
			tset[String(g)] = true
	var tracked: Array = tset.keys()
	tracked.sort()

	var specialties: Dictionary = {}
	for g in tracked:
		var gs: String = String(g)
		if market.is_specialty(gs):
			specialties[gs] = true

	var cfg: Dictionary = world_ctx.get("config", {})
	var qty_scale: int = int(cfg.get("qty_scale", market.city_warehouse.qty_scale))
	var money_scale: int = int(cfg.get("money_scale", market.ledger.money_scale))
	var qs_big: PackedInt64Array = BigInt.from_int(qty_scale)

	var fallback_rate: Array = _config["unknown_port_fallback_daily_demand"]
	var spec_days: Array = _config["stale_specialty_target_days"]
	var non_spec_days: Array = _config["stale_non_specialty_target_days"]

	var rates: Dictionary = {}
	var stocks: Dictionary = {}
	for g in tracked:
		var gs: String = String(g)
		rates[gs] = fallback_rate
		var target_days: Array = spec_days if specialties.has(gs) else non_spec_days
		var num_big: PackedInt64Array = BigInt.mul(BigInt.mul(target_days[0], fallback_rate[0]), qs_big)
		var den_big: PackedInt64Array = BigInt.mul(target_days[1], fallback_rate[1])
		var raw_qty: int = maxi(0, BigInt.to_int(BigInt.floor_div(num_big, den_big)))
		stocks[gs] = raw_qty

	var built: Dictionary = TraderIntel.make_city_market_intel({
		"city_id": city_id,
		"qty_scale": qty_scale,
		"money_scale": money_scale,
		"trade_tax_rate": market.trade_tax_rate,
		"price_model": market.price_model,
		"daily_consumption": rates,
		"specialty_goods": specialties,
		"stocks_by_good": stocks,
		"observed_tick": 0,
		"buy_orders_by_good": live_orders,
		"true_daily_consumption": rates,
		"local_daily_production": null,
		"total_population": null,
		"active_workshop_counts_by_good": null,
		"is_unknown_fallback": true,
	})
	var intel: TraderIntel.CityMarketIntel = built["intel"]
	_reverted_cache[cache_key] = [null, intel]
	return intel


## 四項連乘全採 BigInt 精確計算，避免大庫存或大分母長跑產生 64-bit 溢位。
func _revert_snapshot_for_trader(
		world_ctx: Dictionary,
		raw_snap: TraderIntel.CityMarketIntel,
		current_tick: int) -> TraderIntel.CityMarketIntel:
	_advance_cache_tick(current_tick)

	var global_orders: bool = bool(_config["global_broadcast_buy_orders"])
	var orders: Dictionary = raw_snap.buy_orders_by_good
	var orders_fp: String = ""
	if global_orders:
		var lr: Array = _live_buy_orders_for_city(world_ctx, raw_snap.city_id)
		orders = lr[0]
		orders_fp = lr[1]

	var snap_uid: int = raw_snap.get_instance_id()
	var cache_key: String = "%s%s%d%s%s" % [raw_snap.city_id, CACHE_KEY_SEP, snap_uid, CACHE_KEY_SEP, orders_fp]
	if _reverted_cache.has(cache_key):
		var c_pair: Array = _reverted_cache[cache_key]
		if c_pair[0] == raw_snap:
			return c_pair[1] as TraderIntel.CityMarketIntel

	var age_ticks: int = current_tick - raw_snap.observed_tick
	if age_ticks <= 0:
		if not global_orders or _buy_orders_equal(orders, raw_snap.buy_orders_by_good):
			_reverted_cache[cache_key] = [raw_snap, raw_snap]
			return raw_snap
		var rev_fresh: TraderIntel.CityMarketIntel = TraderIntel.CityMarketIntel.from_derived(
			raw_snap, raw_snap.stocks_by_good, orders, raw_snap.is_unknown_fallback, true)
		_reverted_cache[cache_key] = [raw_snap, rev_fresh]
		return rev_fresh

	var horizon_ticks: int = int(_config["reversion_horizon_days"]) * _ticks_per_day(world_ctx)
	var is_saturated: bool = age_ticks >= horizon_ticks
	var spec_target: Array = _config["stale_specialty_target_days"]
	var non_spec_target: Array = _config["stale_non_specialty_target_days"]
	var prep_key: String = "%s/%s|%s/%s" % [
		BigInt.to_text(spec_target[0]), BigInt.to_text(spec_target[1]),
		BigInt.to_text(non_spec_target[0]), BigInt.to_text(non_spec_target[1]),
	]

	var sat_key: String = ""
	if is_saturated:
		sat_key = "%d%s%s%s%d%s%s" % [snap_uid, CACHE_KEY_SEP, prep_key, CACHE_KEY_SEP, 1 if global_orders else 0, CACHE_KEY_SEP, orders_fp]
		if _sat_cache.has(sat_key):
			var sc: Array = _sat_cache[sat_key]
			if sc[0] == raw_snap:
				var sat_intel: TraderIntel.CityMarketIntel = sc[1]
				_reverted_cache[cache_key] = [raw_snap, sat_intel]
				return sat_intel

	var qty_scale: int = raw_snap.qty_scale
	var prep_items: Array
	var saturated_stocks: Dictionary
	var hit_prep: bool = false
	if _prep_cache.has(snap_uid):
		var pc: Array = _prep_cache[snap_uid]
		if pc[0] == raw_snap and String(pc[1]) == prep_key:
			prep_items = pc[2]
			saturated_stocks = pc[3]
			hit_prep = true

	if not hit_prep:
		prep_items = []
		saturated_stocks = {}
		var local_prod: Variant = raw_snap.local_daily_production
		var qs_big: PackedInt64Array = BigInt.from_int(qty_scale)
		var g_keys: Array = raw_snap.stocks_by_good.keys()
		g_keys.sort()
		for gid_v in g_keys:
			var gid: String = String(gid_v)
			var orig_raw: int = int(raw_snap.stocks_by_good[gid_v])
			var cons_bf: Array = raw_snap.consumption_of(gid)
			var cn_big: PackedInt64Array = cons_bf[BigFrac.NUM]
			if BigInt.sign_of(cn_big) <= 0:
				prep_items.append([gid, orig_raw, BigInt.zero(), BigInt.zero(), orig_raw])
				saturated_stocks[gid] = orig_raw
				continue
			var is_prod: bool = local_prod != null and (local_prod as Dictionary).has(gid)
			var target_days: Array = spec_target if is_prod else non_spec_target
			var t_num: PackedInt64Array = BigInt.mul(BigInt.mul(target_days[BigFrac.NUM], cn_big), qs_big)
			var t_den: PackedInt64Array = BigInt.mul(target_days[BigFrac.DEN], cons_bf[BigFrac.DEN])
			var sat_raw: int = maxi(0, BigInt.to_int(BigInt.floor_div(t_num, t_den)))
			prep_items.append([gid, orig_raw, t_num, t_den, sat_raw])
			saturated_stocks[gid] = sat_raw
		_prep_cache[snap_uid] = [raw_snap, prep_key, prep_items, saturated_stocks]

	var new_stocks: Dictionary
	if is_saturated:
		new_stocks = saturated_stocks
	else:
		new_stocks = {}
		var rem_ticks_big: PackedInt64Array = BigInt.from_int(horizon_ticks - age_ticks)
		var age_ticks_big: PackedInt64Array = BigInt.from_int(age_ticks)
		var horizon_big: PackedInt64Array = BigInt.from_int(horizon_ticks)
		for item_v in prep_items:
			var item: Array = item_v
			var gid2: String = String(item[0])
			var t_den2: PackedInt64Array = item[3]
			if BigInt.is_zero(t_den2):
				new_stocks[gid2] = int(item[4])
				continue
			var orig_big: PackedInt64Array = BigInt.from_int(int(item[1]))
			var t_num2: PackedInt64Array = item[2]
			var term1: PackedInt64Array = BigInt.mul(BigInt.mul(orig_big, rem_ticks_big), t_den2)
			var term2: PackedInt64Array = BigInt.mul(t_num2, age_ticks_big)
			var num_sum: PackedInt64Array = BigInt.add(term1, term2)
			var den_prod: PackedInt64Array = BigInt.mul(horizon_big, t_den2)
			var raw_val: int = maxi(0, BigInt.to_int(BigInt.floor_div(num_sum, den_prod)))
			new_stocks[gid2] = raw_val

	var reverted_snap: TraderIntel.CityMarketIntel = TraderIntel.CityMarketIntel.from_derived(
		raw_snap, new_stocks, orders, false, true)
	if is_saturated:
		_sat_cache[sat_key] = [raw_snap, reverted_snap]
	_reverted_cache[cache_key] = [raw_snap, reverted_snap]
	return reverted_snap


static func _clone_intel_with_stock_deltas(
		intel: TraderIntel.CityMarketIntel,
		deltas_raw: Dictionary) -> TraderIntel.CityMarketIntel:
	if deltas_raw.is_empty():
		return intel
	var new_stocks: Dictionary = intel.stocks_by_good.duplicate()
	var changed: bool = false
	var same_keys: bool = true
	for gid_v in deltas_raw:
		var gid: String = String(gid_v)
		var delta: int = int(deltas_raw[gid_v])
		if delta == 0:
			continue
		var had_key: bool = new_stocks.has(gid)
		var cur_raw: int = int(new_stocks[gid]) if had_key else 0
		var nxt_raw: int = maxi(0, cur_raw + delta)
		if nxt_raw != cur_raw:
			if not had_key:
				same_keys = false
			new_stocks[gid] = nxt_raw
			changed = true
	if not changed:
		return intel
	return TraderIntel.CityMarketIntel.from_derived(
		intel, new_stocks, intel.buy_orders_by_good, intel.is_unknown_fallback, same_keys)


func _apply_local_departure_chalkboard(
		world_ctx: Dictionary,
		observer_port_id: String,
		target_port_id: String,
		resolved_owner_key: String,
		base_snap: TraderIntel.CityMarketIntel,
		current_tick: int) -> TraderIntel.CityMarketIntel:
	var weight: Array = _config["local_departure_projection_weight"]
	if not bool(_config["enable_local_departure_chalkboard"]) or BigFrac.sign_of(weight) <= 0:
		return base_snap
	if not _local_departures.has(observer_port_id):
		return base_snap
	var by_dest: Dictionary = _local_departures[observer_port_id]
	if not by_dest.has(target_port_id):
		return base_snap
	var entries: Array = by_dest[target_port_id]
	if entries.is_empty():
		return base_snap

	var horizon_ticks: int = int(_config["local_departure_horizon_days"]) * _ticks_per_day(world_ctx)
	var min_keep_tick: int = current_tick - horizon_ticks
	var snap_tick: int = base_snap.observed_tick
	var sum_raw_by_good: Dictionary = {}

	for entry_v in entries:
		var entry: Dictionary = entry_v
		if String(entry["owner_key"]) == resolved_owner_key:
			continue
		var dep_tick: int = int(entry["departure_tick"])
		if dep_tick <= snap_tick:
			continue
		if dep_tick < min_keep_tick or dep_tick > current_tick:
			continue
		for item_v in (entry["cargo_raw_by_good"] as Array):
			var item: Array = item_v
			var gid: String = String(item[0])
			var q_raw: int = int(item[1])
			sum_raw_by_good[gid] = sum_raw_by_good.get(gid, 0) + q_raw

	if sum_raw_by_good.is_empty():
		return base_snap

	var deltas_raw: Dictionary = {}
	for gid_v in sum_raw_by_good:
		var gid2: String = String(gid_v)
		var tot_big: PackedInt64Array = BigInt.from_int(int(sum_raw_by_good[gid_v]))
		var add_raw: int = BigInt.to_int(BigInt.floor_div(BigInt.mul(tot_big, weight[BigFrac.NUM]), weight[BigFrac.DEN]))
		if add_raw > 0:
			deltas_raw[gid2] = add_raw
	if deltas_raw.is_empty():
		return base_snap
	return _clone_intel_with_stock_deltas(base_snap, deltas_raw)


# ---------------------------------------------------------------- 5 組 intel_provider 接口（完全對齊 trader_ai.gd）

func get_city_intel(
		world_ctx: Dictionary,
		city_id: String,
		observer_port_id: String,
		current_tick: int) -> TraderIntel.CityMarketIntel:
	if city_id == observer_port_id:
		var lr: Dictionary = TraderIntel.capture_live_city_intel(world_ctx, city_id, current_tick, true)
		return lr.get("intel", null) as TraderIntel.CityMarketIntel
	if _port_ledgers.has(observer_port_id):
		var p_ledger: Dictionary = _port_ledgers[observer_port_id]
		if p_ledger.has(city_id):
			return p_ledger[city_id] as TraderIntel.CityMarketIntel
	return _build_unknown_port_fallback(world_ctx, city_id, current_tick)


func get_all_city_intel(
		world_ctx: Dictionary,
		observer_port_id: String,
		current_tick: int) -> Dictionary:
	var live_r: Dictionary = TraderIntel.capture_live_city_intel(world_ctx, observer_port_id, current_tick, true)
	var result: Dictionary = {}
	if live_r.get("ok", false):
		result[observer_port_id] = live_r["intel"]
	if _port_ledgers.has(observer_port_id):
		var p_ledger: Dictionary = _port_ledgers[observer_port_id]
		var keys: Array = p_ledger.keys()
		keys.sort()
		for cid_v in keys:
			var cid: String = String(cid_v)
			if cid != observer_port_id:
				result[cid] = p_ledger[cid]
	return result


func get_trader_city_intel(
		world_ctx: Dictionary,
		city_id: String,
		observer_port_id: String,
		owner_account: Variant,
		current_tick: int) -> TraderIntel.CityMarketIntel:
	if city_id == observer_port_id:
		var live_r: Dictionary = TraderIntel.capture_live_city_intel(world_ctx, city_id, current_tick, true)
		return live_r.get("intel", null) as TraderIntel.CityMarketIntel

	var resolved: Array = _resolve_owner_key_and_ledger(owner_account)
	var resolved_owner_key: String = resolved[0]
	var owner_ledger: Variant = resolved[1]
	var port_ledger: Variant = _port_ledgers.get(observer_port_id, null)

	var o_snap: Variant = (owner_ledger as Dictionary).get(city_id, null) if owner_ledger != null else null
	var p_snap: Variant = (port_ledger as Dictionary).get(city_id, null) if port_ledger != null else null
	var chosen: Variant = null
	if o_snap != null and p_snap != null:
		var o_tick: int = (o_snap as TraderIntel.CityMarketIntel).observed_tick
		var p_tick: int = (p_snap as TraderIntel.CityMarketIntel).observed_tick
		chosen = o_snap if o_tick >= p_tick else p_snap
	else:
		chosen = o_snap if o_snap != null else p_snap

	var base_snap: TraderIntel.CityMarketIntel
	if chosen == null:
		base_snap = _build_unknown_port_fallback(world_ctx, city_id, current_tick)
	else:
		base_snap = _revert_snapshot_for_trader(world_ctx, chosen as TraderIntel.CityMarketIntel, current_tick)

	return _apply_local_departure_chalkboard(
		world_ctx, observer_port_id, city_id, resolved_owner_key, base_snap, current_tick)


func get_all_trader_city_intel(
		world_ctx: Dictionary,
		observer_port_id: String,
		owner_account: Variant,
		current_tick: int) -> Dictionary:
	var result: Dictionary = {}
	for cid in _sorted_city_ids(world_ctx):
		result[cid] = get_trader_city_intel(world_ctx, cid, observer_port_id, owner_account, current_tick)
	return result


func get_guild_advisor_intels(
		world_ctx: Dictionary,
		owner_account: Variant,
		legal_observer_port_ids: Array,
		current_tick: int) -> Dictionary:
	var legal_set: Dictionary = {}
	for pid_v in legal_observer_port_ids:
		legal_set[String(pid_v)] = true
	var sorted_legal: Array = legal_set.keys()
	sorted_legal.sort()

	var resolved: Array = _resolve_owner_key_and_ledger(owner_account)
	var owner_ledger: Variant = resolved[1]
	var result: Dictionary = {}

	for cid in _sorted_city_ids(world_ctx):
		if legal_set.has(cid):
			var live_r: Dictionary = TraderIntel.capture_live_city_intel(world_ctx, cid, current_tick, true)
			result[cid] = live_r["intel"]
			continue
		var best_snap: Variant = (owner_ledger as Dictionary).get(cid, null) if owner_ledger != null else null
		for pid_v2 in sorted_legal:
			var pid: String = String(pid_v2)
			if _port_ledgers.has(pid):
				var p_ledger: Dictionary = _port_ledgers[pid]
				if p_ledger.has(cid):
					var p_snap: TraderIntel.CityMarketIntel = p_ledger[cid]
					if best_snap == null or p_snap.observed_tick > (best_snap as TraderIntel.CityMarketIntel).observed_tick:
						best_snap = p_snap
		if best_snap == null:
			result[cid] = _build_unknown_port_fallback(world_ctx, cid, current_tick)
		else:
			result[cid] = _revert_snapshot_for_trader(world_ctx, best_snap as TraderIntel.CityMarketIntel, current_tick)
	return result


# ---------------------------------------------------------------- 唯讀檢視與遙測

func port_ledger_snapshot(port_id: String) -> Dictionary:
	return (_port_ledgers.get(port_id, {}) as Dictionary).duplicate()


func owner_ledger_snapshot(owner_account: Variant) -> Dictionary:
	var key: String = owner_book_key(owner_account)
	if _owner_ledgers.has(key):
		return (_owner_ledgers[key] as Dictionary).duplicate()
	if key.find(OWNER_SEP) < 0:
		var trader_key: String = TRADER_OWNER_PREFIX + key
		if _owner_ledgers.has(trader_key):
			return (_owner_ledgers[trader_key] as Dictionary).duplicate()
	return {}


func local_departure_chalkboard_snapshot(observer_port_id: String, dest_port_id: Variant = null) -> Array:
	if not _local_departures.has(observer_port_id):
		return []
	var by_dest: Dictionary = _local_departures[observer_port_id]
	var out: Array = []
	if dest_port_id != null:
		var did: String = String(dest_port_id)
		for e_v in by_dest.get(did, []):
			var e: Dictionary = e_v
			out.append([e["departure_tick"], e["owner_key"], e["dest_port_id"], (e["cargo_raw_by_good"] as Array).duplicate(true)])
		return out
	var d_keys: Array = by_dest.keys()
	d_keys.sort()
	for did2_v in d_keys:
		for e_v2 in by_dest[did2_v]:
			var e2: Dictionary = e_v2
			out.append([e2["departure_tick"], e2["owner_key"], e2["dest_port_id"], (e2["cargo_raw_by_good"] as Array).duplicate(true)])
	return out


func fleet_mailbag_snapshot(fleet_id: String) -> Dictionary:
	return (_carried_mailbags.get(fleet_id, {}) as Dictionary).duplicate()


func world_intel_health_snapshot(world_ctx: Dictionary, current_tick: int) -> Dictionary:
	var city_ids: PackedStringArray = _sorted_city_ids(world_ctx)
	var tpd: int = _ticks_per_day(world_ctx)
	var per_port: Dictionary = {}
	var known_pairs: int = 0
	var unknown_pairs: int = 0
	var total_pairs: int = 0
	var age_sum_days: Array = BigFrac.zero()
	var global_max_age_days: Array = BigFrac.zero()

	for port_id in city_ids:
		var p_ledger: Dictionary = _port_ledgers.get(port_id, {})
		var port_known: int = 0
		var port_total_ext: int = 0
		var port_age_sum: Array = BigFrac.zero()
		var port_max_age: Array = BigFrac.zero()
		var oldest_cid: Variant = null
		for ext_cid in city_ids:
			if ext_cid == port_id:
				continue
			port_total_ext += 1
			total_pairs += 1
			if not p_ledger.has(ext_cid):
				unknown_pairs += 1
				continue
			var snap: TraderIntel.CityMarketIntel = p_ledger[ext_cid]
			port_known += 1
			known_pairs += 1
			var age_days: Array = BigFrac.make_ints(maxi(0, current_tick - snap.observed_tick), tpd)
			port_age_sum = BigFrac.add(port_age_sum, age_days)
			age_sum_days = BigFrac.add(age_sum_days, age_days)
			if oldest_cid == null or BigFrac.cmp(age_days, port_max_age) > 0:
				port_max_age = age_days
				oldest_cid = ext_cid
			if BigFrac.cmp(age_days, global_max_age_days) > 0:
				global_max_age_days = age_days
		var avg_port_age: Array = BigFrac.div(port_age_sum, BigFrac.from_int(port_known)) if port_known > 0 else BigFrac.zero()
		per_port[port_id] = {
			"port_id": port_id,
			"known_external_ports": port_known,
			"total_external_ports": port_total_ext,
			"avg_external_age_days": BigFrac.to_text_pair(avg_port_age),
			"max_external_age_days": BigFrac.to_text_pair(port_max_age),
			"oldest_external_port_id": oldest_cid,
		}

	var avg_global_age: Array = BigFrac.div(age_sum_days, BigFrac.from_int(known_pairs)) if known_pairs > 0 else BigFrac.zero()
	var owner_count: int = _owner_ledgers.size()
	var owner_port_sum: int = 0
	for book_v in _owner_ledgers.values():
		owner_port_sum += (book_v as Dictionary).size()
	var avg_owner_known: Array = BigFrac.make_ints(owner_port_sum, owner_count) if owner_count > 0 else BigFrac.zero()

	return {
		"arrival_sync_count": _arrival_sync_count,
		"departure_sync_count": _departure_sync_count,
		"mailbag_deliveries": _mailbag_deliveries,
		"port_snapshots_updated_by_mailbag": _port_snapshots_updated_by_mailbag,
		"owner_snapshots_pulled_from_port": _owner_snapshots_pulled_from_port,
		"known_external_pairs": known_pairs,
		"total_external_pairs": total_pairs,
		"unknown_external_pairs": unknown_pairs,
		"avg_external_age_days": BigFrac.to_text_pair(avg_global_age),
		"max_external_age_days": BigFrac.to_text_pair(global_max_age_days),
		"owner_count": owner_count,
		"avg_owner_known_ports": BigFrac.to_text_pair(avg_owner_known),
		"per_port_stats": per_port,
	}


static func _export_pooled_book_map(book_map: Dictionary, pool: Array, id_to_idx: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	var outer_keys: Array = []
	for ok_v in book_map:
		outer_keys.append(String(ok_v))
	outer_keys.sort()
	for ok_s in outer_keys:
		var inner: Dictionary = book_map[ok_s]
		var inner_keys: Array = []
		for ik_v in inner:
			inner_keys.append(String(ik_v))
		inner_keys.sort()
		var inner_out: Dictionary = {}
		for ik_s in inner_keys:
			var snap: TraderIntel.CityMarketIntel = inner[ik_s]
			var iid: int = snap.get_instance_id()
			var idx: int = -1
			if id_to_idx.has(iid):
				idx = int(id_to_idx[iid])
			else:
				idx = pool.size()
				id_to_idx[iid] = idx
				pool.append(snap.export_save_state())
			inner_out[ik_s] = idx
		out[ok_s] = inner_out
	return out


static func _restore_pooled_book_map(book_in: Dictionary, rebuilt_pool: Array) -> Dictionary:
	var out: Dictionary = {}
	for ok_v in book_in:
		var ok_s: String = String(ok_v)
		var inner_in: Dictionary = book_in[ok_v]
		var inner_out: Dictionary = {}
		for ik_v in inner_in:
			var idx: int = int(inner_in[ik_v])
			if idx < 0 or idx >= rebuilt_pool.size():
				return {"ok": false, "error": "BrokerIntel 情報池索引越界: %d" % idx}
			inner_out[String(ik_v)] = rebuilt_pool[idx]
		out[ok_s] = inner_out
	return {"ok": true, "map": out}


static func _intern_pool_entry(val: Variant, pool: Array, idx_map: Dictionary) -> int:
	var key: String = JSON.stringify(val, "", true)
	if idx_map.has(key):
		return int(idx_map[key])
	var idx: int = pool.size()
	pool.append(val)
	idx_map[key] = idx
	return idx


func export_save_state() -> Dictionary:
	var pool: Array = []
	var id_to_idx: Dictionary = {}
	var ports_out: Dictionary = _export_pooled_book_map(_port_ledgers, pool, id_to_idx)
	var owners_out: Dictionary = _export_pooled_book_map(_owner_ledgers, pool, id_to_idx)
	var bags_out: Dictionary = _export_pooled_book_map(_carried_mailbags, pool, id_to_idx)
	var dc_pool: Array = []
	var dc_map: Dictionary = {}
	var spec_pool: Array = []
	var spec_map: Dictionary = {}
	var ldp_pool: Array = []
	var ldp_map: Dictionary = {}
	var wsc_pool: Array = []
	var wsc_map: Dictionary = {}
	var gkeys_pool: Array = []
	var gkeys_map: Dictionary = {}
	for i in range(pool.size()):
		var snap: Dictionary = pool[i]
		if snap.has("daily_consumption"):
			var dc_d: Dictionary = snap["daily_consumption"]
			var dks: Array = dc_d.keys()
			dks.sort()
			var dvals: Array = []
			dvals.resize(dks.size() * 2)
			for ki in range(dks.size()):
				var pair: Array = dc_d[dks[ki]]
				dvals[ki * 2] = pair[0]
				dvals[ki * 2 + 1] = pair[1]
			var dgki: int = _intern_pool_entry(dks, gkeys_pool, gkeys_map)
			snap["dc_i"] = _intern_pool_entry([dgki, dvals], dc_pool, dc_map)
			snap.erase("daily_consumption")
		if snap.has("true_daily_consumption"):
			var tdc_d: Dictionary = snap["true_daily_consumption"]
			var tks: Array = tdc_d.keys()
			tks.sort()
			var tvals: Array = []
			tvals.resize(tks.size() * 2)
			for ki in range(tks.size()):
				var tpair: Array = tdc_d[tks[ki]]
				tvals[ki * 2] = tpair[0]
				tvals[ki * 2 + 1] = tpair[1]
			var tgki: int = _intern_pool_entry(tks, gkeys_pool, gkeys_map)
			snap["tdc_i"] = _intern_pool_entry([tgki, tvals], dc_pool, dc_map)
			snap.erase("true_daily_consumption")
		if snap.has("specialty_goods"):
			snap["sp_i"] = _intern_pool_entry(snap["specialty_goods"], spec_pool, spec_map)
			snap.erase("specialty_goods")
		if snap.has("local_daily_production"):
			snap["ldp_i"] = _intern_pool_entry(snap["local_daily_production"], ldp_pool, ldp_map)
			snap.erase("local_daily_production")
		if snap.has("active_workshop_counts_by_good"):
			snap["wsc_i"] = _intern_pool_entry(snap["active_workshop_counts_by_good"], wsc_pool, wsc_map)
			snap.erase("active_workshop_counts_by_good")
		if snap.has("stocks_by_good"):
			var stk: Dictionary = snap["stocks_by_good"]
			var ks: Array = stk.keys()
			ks.sort()
			var vals: Array = []
			vals.resize(ks.size())
			for ki in range(ks.size()):
				vals[ki] = stk[ks[ki]]
			var gki: int = _intern_pool_entry(ks, gkeys_pool, gkeys_map)
			snap["stk_p"] = [gki, vals]
			snap.erase("stocks_by_good")
		if snap.has("qty_scale") and int(snap["qty_scale"]) == 1000:
			snap.erase("qty_scale")
		if snap.has("money_scale") and int(snap["money_scale"]) == 100:
			snap.erase("money_scale")
		if snap.has("is_five_band") and bool(snap["is_five_band"]):
			snap.erase("is_five_band")
	var out: Dictionary = {
		"snap_pool": pool,
		"port_ledgers": ports_out,
		"owner_ledgers": owners_out,
		"carried_mailbags": bags_out,
		"local_departures": _local_departures.duplicate(true),
		"arrival_sync_count": _arrival_sync_count,
		"departure_sync_count": _departure_sync_count,
		"mailbag_deliveries": _mailbag_deliveries,
		"port_snapshots_updated_by_mailbag": _port_snapshots_updated_by_mailbag,
		"owner_snapshots_pulled_from_port": _owner_snapshots_pulled_from_port,
	}
	if not dc_pool.is_empty():
		out["dc_pool"] = dc_pool
	if not spec_pool.is_empty():
		out["spec_pool"] = spec_pool
	if not ldp_pool.is_empty():
		out["ldp_pool"] = ldp_pool
	if not wsc_pool.is_empty():
		out["wsc_pool"] = wsc_pool
	if not gkeys_pool.is_empty():
		out["gkeys_pool"] = gkeys_pool
	return out


static func _decode_dc_pool_entry(entry: Variant, gkeys_pool: Array) -> Dictionary:
	if entry is Dictionary:
		return entry as Dictionary
	var arr: Array = entry as Array
	var gki: int = int(arr[0])
	if gki < 0 or gki >= gkeys_pool.size():
		return {"__err__": gki}
	var ks: Array = gkeys_pool[gki]
	var vals: Array = arr[1]
	var out: Dictionary = {}
	for ki in range(ks.size()):
		out[String(ks[ki])] = [vals[ki * 2], vals[ki * 2 + 1]]
	return out


func restore_save_state(st: Dictionary, price_model: Object) -> Dictionary:
	_port_ledgers.clear()
	_owner_ledgers.clear()
	_carried_mailbags.clear()
	var pool_in: Array = st.get("snap_pool", [])
	var dc_pool: Array = st.get("dc_pool", [])
	var spec_pool: Array = st.get("spec_pool", [])
	var ldp_pool: Array = st.get("ldp_pool", [])
	var wsc_pool: Array = st.get("wsc_pool", [])
	var gkeys_pool: Array = st.get("gkeys_pool", [])
	var rebuilt_dc: Array = []
	rebuilt_dc.resize(dc_pool.size())
	for di in range(dc_pool.size()):
		var dec_dc: Dictionary = _decode_dc_pool_entry(dc_pool[di], gkeys_pool)
		if dec_dc.has("__err__"):
			return {"ok": false, "error": "BrokerIntel dc_pool gkeys 索引越界: %d" % int(dec_dc["__err__"])}
		rebuilt_dc[di] = dec_dc
	var rebuilt_pool: Array = []
	rebuilt_pool.resize(pool_in.size())
	for i in range(pool_in.size()):
		var raw_snap: Dictionary = (pool_in[i] as Dictionary).duplicate()
		if raw_snap.has("dc_i"):
			var dci: int = int(raw_snap["dc_i"])
			if dci < 0 or dci >= rebuilt_dc.size():
				return {"ok": false, "error": "BrokerIntel dc_pool 索引越界: %d" % dci}
			raw_snap["daily_consumption"] = rebuilt_dc[dci]
		if raw_snap.has("tdc_i"):
			var tdci: int = int(raw_snap["tdc_i"])
			if tdci < 0 or tdci >= rebuilt_dc.size():
				return {"ok": false, "error": "BrokerIntel dc_pool(tdc) 索引越界: %d" % tdci}
			raw_snap["true_daily_consumption"] = rebuilt_dc[tdci]
		if raw_snap.has("sp_i"):
			var spi: int = int(raw_snap["sp_i"])
			if spi < 0 or spi >= spec_pool.size():
				return {"ok": false, "error": "BrokerIntel spec_pool 索引越界: %d" % spi}
			raw_snap["specialty_goods"] = spec_pool[spi]
		if raw_snap.has("ldp_i"):
			var ldpi: int = int(raw_snap["ldp_i"])
			if ldpi < 0 or ldpi >= ldp_pool.size():
				return {"ok": false, "error": "BrokerIntel ldp_pool 索引越界: %d" % ldpi}
			raw_snap["local_daily_production"] = ldp_pool[ldpi]
		if raw_snap.has("wsc_i"):
			var wsci: int = int(raw_snap["wsc_i"])
			if wsci < 0 or wsci >= wsc_pool.size():
				return {"ok": false, "error": "BrokerIntel wsc_pool 索引越界: %d" % wsci}
			raw_snap["active_workshop_counts_by_good"] = wsc_pool[wsci]
		if raw_snap.has("stk_p"):
			var sp_arr: Array = raw_snap["stk_p"] as Array
			var gki: int = int(sp_arr[0])
			if gki < 0 or gki >= gkeys_pool.size():
				return {"ok": false, "error": "BrokerIntel gkeys_pool 索引越界: %d" % gki}
			var ks: Array = gkeys_pool[gki]
			var vals: Array = sp_arr[1]
			var stk_d: Dictionary = {}
			for ki in range(ks.size()):
				stk_d[String(ks[ki])] = int(vals[ki])
			raw_snap["stocks_by_good"] = stk_d
		if not raw_snap.has("qty_scale"):
			raw_snap["qty_scale"] = 1000
		if not raw_snap.has("money_scale"):
			raw_snap["money_scale"] = 100
		if not raw_snap.has("is_five_band"):
			raw_snap["is_five_band"] = true
		var res: Dictionary = TraderIntel.CityMarketIntel.restore_save_state(raw_snap, price_model)
		if not bool(res.get("ok", false)):
			return res
		rebuilt_pool[i] = res["intel"]
	var r1: Dictionary = _restore_pooled_book_map(st.get("port_ledgers", {}) as Dictionary, rebuilt_pool)
	if not bool(r1.get("ok", false)):
		return r1
	_port_ledgers = r1["map"]
	var r2: Dictionary = _restore_pooled_book_map(st.get("owner_ledgers", {}) as Dictionary, rebuilt_pool)
	if not bool(r2.get("ok", false)):
		return r2
	_owner_ledgers = r2["map"]
	var r3: Dictionary = _restore_pooled_book_map(st.get("carried_mailbags", {}) as Dictionary, rebuilt_pool)
	if not bool(r3.get("ok", false)):
		return r3
	_carried_mailbags = r3["map"]
	_local_departures = (st.get("local_departures", {}) as Dictionary).duplicate(true)
	_arrival_sync_count = int(st["arrival_sync_count"])
	_departure_sync_count = int(st["departure_sync_count"])
	_mailbag_deliveries = int(st["mailbag_deliveries"])
	_port_snapshots_updated_by_mailbag = int(st["port_snapshots_updated_by_mailbag"])
	_owner_snapshots_pulled_from_port = int(st["owner_snapshots_pulled_from_port"])
	_reverted_cache_tick = -1
	_reverted_cache.clear()
	_prep_cache.clear()
	_sat_cache.clear()
	_live_orders_cache.clear()
	return {"ok": true}
