extends RefCounted
## G9C 雙邊核心日終宏觀統計引擎（對應 Python src/silver_sim/broker_macro_stats.py）。
##
## 設計鐵律：
## 1. 100% 零 float、零浮點字面值；加權均價乘積與 HALF_UP 除法全採 BigInt。
## 2. 嚴格剔除 observed_tick == 0 之開局冷啟動假種子；無真實觀測港以哨兵 -1 記槽且不遞增分母。
## 3. 僅於每日日終結算 Step 11 單次取樣，advance_tick() 每小時熱路徑零開銷。
## 4. 動態讀取全海圖海港清單與 active_in_simulation 活躍商品清單，嚴禁硬編碼港數或貨數。
## 5. 定長環形緩衝區搭配 O(1) 滑動累加器，支援 current / days_30 / days_360 / all_time 四週期查詢。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const BrokerIntel = preload("res://core/shipping/broker_intel.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const PolityGovernance = preload("res://core/world/polity_governance.gd")

const NO_SAMPLE_SENTINEL: int = -1
const PORT_BOOK_PREFIX: String = "port:"
const PLAYER_BOOK_ID: String = "owner:player"

const PERIOD_CURRENT: String = "current"
const PERIOD_DAYS_30: String = "days_30"
const PERIOD_DAYS_360: String = "days_360"
const PERIOD_ALL_TIME: String = "all_time"

const BPS_SCALE: int = 10000
const PCT_SCALE: int = 100
const DEFAULT_SHORT_WINDOW_DAYS: int = 30
const DEFAULT_LONG_WINDOW_DAYS: int = 360
const DEFAULT_STALE_AGE_DAYS: int = 15
const MAX_HISTORY_POINTS: int = 360
const DEFAULT_PLAYER_ENTITY_ID: String = "player"
const MIN_POSITIVE: int = 1
const TWO_INT: int = 2
const FRAC_NUM_POS: int = 0
const FRAC_DEN_POS: int = 1
const MIN_ARB_PORTS: int = 2


static func port_book_id(city_id: String) -> String:
	return PORT_BOOK_PREFIX + city_id


static func _div_half_up_big(num_bi: PackedInt64Array, den_bi: PackedInt64Array) -> PackedInt64Array:
	var two_bi: PackedInt64Array = BigInt.from_int(TWO_INT)
	var half_bi: PackedInt64Array = BigInt.floor_div(den_bi, two_bi)
	if BigInt.sign_of(num_bi) >= 0:
		return BigInt.floor_div(BigInt.add(num_bi, half_bi), den_bi)
	var abs_num: PackedInt64Array = BigInt.abs_of(num_bi)
	return BigInt.neg(BigInt.floor_div(BigInt.add(abs_num, half_bi), den_bi))


static func _div_half_up_i64(num: int, den: int) -> int:
	if den <= 0:
		return 0
	var res_bi: PackedInt64Array = _div_half_up_big(BigInt.from_int(num), BigInt.from_int(den))
	return BigInt.to_int(res_bi)


static func _big_frac_to_raw_half_up(bf: Array, scale: int) -> int:
	if bf.size() < 2:
		return 0
	var num_bi: PackedInt64Array = BigInt.mul(bf[FRAC_NUM_POS] as PackedInt64Array, BigInt.from_int(scale))
	var den_bi: PackedInt64Array = bf[FRAC_DEN_POS] as PackedInt64Array
	if BigInt.sign_of(den_bi) <= 0:
		return 0
	return BigInt.to_int(_div_half_up_big(num_bi, den_bi))


static func _int_frac_to_raw_half_up(ifr: PackedInt64Array, scale: int) -> int:
	if ifr.size() < 2:
		return 0
	var num_bi: PackedInt64Array = BigInt.mul_i64(int(ifr[FRAC_NUM_POS]), scale)
	var den_bi: PackedInt64Array = BigInt.from_int(int(ifr[FRAC_DEN_POS]))
	if BigInt.sign_of(den_bi) <= 0:
		return 0
	return BigInt.to_int(_div_half_up_big(num_bi, den_bi))


static func _resolve_cargo_space_if(world_obj: Object, good_id: String) -> PackedInt64Array:
	var cfg: Dictionary = world_obj.call("config") as Dictionary
	var per_sp: Dictionary = cfg.get("per_good_cargo_spaces", {}) as Dictionary
	if per_sp.has(good_id):
		var v: Variant = per_sp[good_id]
		if v is PackedInt64Array:
			var pi: PackedInt64Array = v as PackedInt64Array
			if pi.size() >= 2 and int(pi[FRAC_NUM_POS]) > 0 and int(pi[FRAC_DEN_POS]) > 0:
				return pi
		elif v is Array:
			var arr: Array = v as Array
			if arr.size() >= 2:
				return IntFrac.make(int(arr[FRAC_NUM_POS]), int(arr[FRAC_DEN_POS]))
	var def_v: Variant = cfg.get("default_good_cargo_space", null)
	if def_v is PackedInt64Array:
		return def_v as PackedInt64Array
	return IntFrac.one()


class GoodRingSeries extends RefCounted:
	var long_window_days: int = DEFAULT_LONG_WINDOW_DAYS
	var ring_price_raw: Array = []
	var head_idx: int = 0
	var recorded_days: int = 0
	var rolling_sum_short_raw: int = 0
	var rolling_valid_days_short: int = 0
	var rolling_sum_long_raw: int = 0
	var rolling_valid_days_long: int = 0
	var all_time_sum_raw: int = 0
	var all_time_valid_days: int = 0
	var last_price_raw: int = NO_SAMPLE_SENTINEL
	var history_days: Array = []
	var history_prices_raw: Array = []

	func _init(p_long_window_days: int = DEFAULT_LONG_WINDOW_DAYS) -> void:
		long_window_days = maxi(MIN_POSITIVE, p_long_window_days)
		ring_price_raw.resize(long_window_days)
		for i in range(long_window_days):
			ring_price_raw[i] = NO_SAMPLE_SENTINEL

	func push(price_raw: int, short_window_days: int, day_index: int = NO_SAMPLE_SENTINEL) -> void:
		var long_w: int = long_window_days
		if recorded_days >= long_w:
			var old_long: int = int(ring_price_raw[head_idx])
			if old_long >= 0:
				rolling_sum_long_raw -= old_long
				rolling_valid_days_long -= 1

		if recorded_days >= short_window_days:
			var idx_short: int = (head_idx - short_window_days) % long_w
			if idx_short < 0:
				idx_short += long_w
			var old_short: int = int(ring_price_raw[idx_short])
			if old_short >= 0:
				rolling_sum_short_raw -= old_short
				rolling_valid_days_short -= 1

		var val: int = price_raw if price_raw >= 0 else NO_SAMPLE_SENTINEL
		ring_price_raw[head_idx] = val
		last_price_raw = val

		if val >= 0:
			rolling_sum_short_raw += val
			rolling_valid_days_short += 1
			rolling_sum_long_raw += val
			rolling_valid_days_long += 1
			all_time_sum_raw += val
			all_time_valid_days += 1

		var eff_day: int = day_index if day_index >= 0 else (recorded_days + 1)
		history_days.append(eff_day)
		history_prices_raw.append(val)
		if history_prices_raw.size() > MAX_HISTORY_POINTS:
			var new_days: Array = [int(history_days[0])]
			var new_px: Array = [int(history_prices_raw[0])]
			var last_i: int = history_prices_raw.size() - 1
			var i: int = 2
			while i < last_i:
				new_days.append(int(history_days[i]))
				new_px.append(int(history_prices_raw[i]))
				i += 2
			new_days.append(int(history_days[last_i]))
			new_px.append(int(history_prices_raw[last_i]))
			history_days = new_days
			history_prices_raw = new_px

		head_idx = (head_idx + 1) % long_w
		recorded_days += 1

	func query_average(period: String) -> Dictionary:
		if period == PERIOD_CURRENT:
			if last_price_raw >= 0:
				return {"has_data": true, "avg_price_raw": last_price_raw, "valid_days": 1}
			return {"has_data": false, "avg_price_raw": NO_SAMPLE_SENTINEL, "valid_days": 0}
		if period == PERIOD_DAYS_30:
			if rolling_valid_days_short > 0:
				var avg_s: int = (rolling_sum_short_raw + (rolling_valid_days_short / TWO_INT)) / rolling_valid_days_short
				return {"has_data": true, "avg_price_raw": avg_s, "valid_days": rolling_valid_days_short}
			return {"has_data": false, "avg_price_raw": NO_SAMPLE_SENTINEL, "valid_days": 0}
		if period == PERIOD_DAYS_360:
			if rolling_valid_days_long > 0:
				var avg_l: int = (rolling_sum_long_raw + (rolling_valid_days_long / TWO_INT)) / rolling_valid_days_long
				return {"has_data": true, "avg_price_raw": avg_l, "valid_days": rolling_valid_days_long}
			return {"has_data": false, "avg_price_raw": NO_SAMPLE_SENTINEL, "valid_days": 0}
		if period == PERIOD_ALL_TIME:
			if all_time_valid_days > 0:
				var avg_a: int = (all_time_sum_raw + (all_time_valid_days / TWO_INT)) / all_time_valid_days
				return {"has_data": true, "avg_price_raw": avg_a, "valid_days": all_time_valid_days}
			return {"has_data": false, "avg_price_raw": NO_SAMPLE_SENTINEL, "valid_days": 0}
		return {"has_data": false, "avg_price_raw": NO_SAMPLE_SENTINEL, "valid_days": 0}

	func query_series_points(period: String, short_window_days: int = DEFAULT_SHORT_WINDOW_DAYS) -> Array:
		var out: Array = []
		if period == PERIOD_ALL_TIME:
			for i in range(history_days.size()):
				out.append({"day": int(history_days[i]), "price_raw": int(history_prices_raw[i])})
			return out
		if recorded_days <= 0:
			return out
		var win: int = short_window_days if period == PERIOD_DAYS_30 else long_window_days
		if period == PERIOD_CURRENT:
			win = 1
		var cnt: int = mini(recorded_days, win)
		var long_w: int = long_window_days
		var start_day: int = maxi(1, recorded_days - cnt + 1)
		for i in range(cnt):
			var slot: int = (head_idx - cnt + i) % long_w
			if slot < 0:
				slot += long_w
			out.append({"day": start_day + i, "price_raw": int(ring_price_raw[slot])})
		return out

	func export_state() -> Variant:
		var cnt: int = mini(recorded_days, long_window_days)
		if recorded_days == 0 and history_days.is_empty():
			return []
		var filled: Array = []
		filled.resize(cnt)
		for i in range(cnt):
			var slot: int = (head_idx - cnt + i) % long_window_days
			if slot < 0:
				slot += long_window_days
			filled[i] = int(ring_price_raw[slot])
		var arr: Array = [
			head_idx,
			recorded_days,
			rolling_sum_short_raw,
			rolling_valid_days_short,
			rolling_sum_long_raw,
			rolling_valid_days_long,
			all_time_sum_raw,
			all_time_valid_days,
			last_price_raw,
			filled,
		]
		if not history_days.is_empty():
			var matches_ring: bool = (history_days.size() == cnt and recorded_days <= long_window_days)
			if matches_ring:
				for j in range(cnt):
					if int(history_days[j]) != (j + 1) or int(history_prices_raw[j]) != int(filled[j]):
						matches_ring = false
						break
			if not matches_ring:
				arr.append(history_days.duplicate())
				arr.append(history_prices_raw.duplicate())
		return arr

	static func from_state_variant(raw_v: Variant, p_long_window_days: int) -> GoodRingSeries:
		if raw_v is Array:
			var arr: Array = raw_v as Array
			var inst: GoodRingSeries = GoodRingSeries.new(p_long_window_days)
			if arr.is_empty():
				return inst
			inst.head_idx = int(arr[0])
			inst.recorded_days = int(arr[1])
			inst.rolling_sum_short_raw = int(arr[2])
			inst.rolling_valid_days_short = int(arr[3])
			inst.rolling_sum_long_raw = int(arr[4])
			inst.rolling_valid_days_long = int(arr[5])
			inst.all_time_sum_raw = int(arr[6])
			inst.all_time_valid_days = int(arr[7])
			inst.last_price_raw = int(arr[8])
			var f_in: Array = arr[9] as Array
			var cnt: int = mini(f_in.size(), p_long_window_days)
			for i in range(cnt):
				var slot: int = (inst.head_idx - cnt + i) % p_long_window_days
				if slot < 0:
					slot += p_long_window_days
				inst.ring_price_raw[slot] = int(f_in[i])
			if arr.size() >= 12:
				var hd_in: Array = arr[10] as Array
				var hp_in: Array = arr[11] as Array
				if hd_in.size() == hp_in.size():
					for j in range(hd_in.size()):
						inst.history_days.append(int(hd_in[j]))
						inst.history_prices_raw.append(int(hp_in[j]))
			elif inst.recorded_days > 0 and inst.recorded_days <= p_long_window_days:
				var cnt2: int = mini(f_in.size(), inst.recorded_days)
				for k in range(cnt2):
					inst.history_days.append(k + 1)
					inst.history_prices_raw.append(int(f_in[k]))
			return inst
		return from_state(raw_v as Dictionary, p_long_window_days)

	static func from_state(raw: Dictionary, p_long_window_days: int) -> GoodRingSeries:
		var inst: GoodRingSeries = GoodRingSeries.new(p_long_window_days)
		inst.head_idx = int(raw.get("head_idx", 0))
		inst.recorded_days = int(raw.get("recorded_days", 0))
		if raw.has("ring_filled"):
			var f_in: Array = raw["ring_filled"] as Array
			var cnt: int = mini(f_in.size(), p_long_window_days)
			for i in range(cnt):
				var slot: int = (inst.head_idx - cnt + i) % p_long_window_days
				if slot < 0:
					slot += p_long_window_days
				inst.ring_price_raw[slot] = int(f_in[i])
		else:
			var arr_in: Array = raw.get("ring_price_raw", []) as Array
			if arr_in.size() != p_long_window_days:
				return inst
			for i in range(p_long_window_days):
				inst.ring_price_raw[i] = int(arr_in[i])
		inst.rolling_sum_short_raw = int(raw.get("rolling_sum_short_raw", 0))
		inst.rolling_valid_days_short = int(raw.get("rolling_valid_days_short", 0))
		inst.rolling_sum_long_raw = int(raw.get("rolling_sum_long_raw", 0))
		inst.rolling_valid_days_long = int(raw.get("rolling_valid_days_long", 0))
		inst.all_time_sum_raw = int(raw.get("all_time_sum_raw", 0))
		inst.all_time_valid_days = int(raw.get("all_time_valid_days", 0))
		inst.last_price_raw = int(raw.get("last_price_raw", NO_SAMPLE_SENTINEL))
		if raw.has("history_days") and raw.has("history_prices_raw"):
			var hd_in: Array = raw.get("history_days", []) as Array
			var hp_in: Array = raw.get("history_prices_raw", []) as Array
			if hd_in.size() == hp_in.size():
				for j in range(hd_in.size()):
					inst.history_days.append(int(hd_in[j]))
					inst.history_prices_raw.append(int(hp_in[j]))
		elif raw.has("ring_filled") and inst.recorded_days > 0 and inst.recorded_days <= p_long_window_days:
			var f_in2: Array = raw["ring_filled"] as Array
			var cnt2: int = mini(f_in2.size(), inst.recorded_days)
			for k in range(cnt2):
				inst.history_days.append(k + 1)
				inst.history_prices_raw.append(int(f_in2[k]))
		return inst


var _city_ids: PackedStringArray = PackedStringArray()
var _city_id_set: Dictionary = {}
var _active_goods: PackedStringArray = PackedStringArray()
var _short_window_days: int = DEFAULT_SHORT_WINDOW_DAYS
var _long_window_days: int = DEFAULT_LONG_WINDOW_DAYS
var _stale_age_days: int = DEFAULT_STALE_AGE_DAYS
var _player_id: String = DEFAULT_PLAYER_ENTITY_ID
var _player_account_ref: Array = []
var _book_ids: PackedStringArray = PackedStringArray()
var _series: Dictionary = {}
var _player_port_series: Dictionary = {}
var _player_port_recorded_days: int = 0
var _player_visited_snapshots: Dictionary = {}
var _needs_legacy_visited_seed: bool = false
var _last_recorded_day: int = NO_SAMPLE_SENTINEL
var _last_recorded_tick: int = NO_SAMPLE_SENTINEL


func _init(
		p_city_ids: Array,
		p_active_goods: Array,
		p_short_window_days: int = DEFAULT_SHORT_WINDOW_DAYS,
		p_long_window_days: int = DEFAULT_LONG_WINDOW_DAYS,
		p_stale_age_days: int = DEFAULT_STALE_AGE_DAYS,
		p_player_id: String = DEFAULT_PLAYER_ENTITY_ID) -> void:
	var sorted_cids: Array = []
	var seen_cid: Dictionary = {}
	for cid_v in p_city_ids:
		var cid: String = String(cid_v)
		if not seen_cid.has(cid):
			seen_cid[cid] = true
			sorted_cids.append(cid)
	sorted_cids.sort()
	_city_ids = PackedStringArray(sorted_cids)
	_city_id_set = seen_cid

	var g_list: Array = []
	for gid_v in p_active_goods:
		g_list.append(String(gid_v))
	_active_goods = PackedStringArray(g_list)

	_short_window_days = maxi(MIN_POSITIVE, p_short_window_days)
	_long_window_days = maxi(_short_window_days, p_long_window_days)
	_stale_age_days = maxi(MIN_POSITIVE, p_stale_age_days)
	_player_id = p_player_id
	_player_account_ref = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER], _player_id]

	var b_ids: Array = []
	for cid in _city_ids:
		b_ids.append(port_book_id(cid))
	b_ids.append(PLAYER_BOOK_ID)
	_book_ids = PackedStringArray(b_ids)
	_init_empty_series()


func _init_empty_series() -> void:
	_series.clear()
	for bid in _book_ids:
		var bm: Dictionary = {}
		for gid in _active_goods:
			bm[gid] = GoodRingSeries.new(_long_window_days)
		_series[bid] = bm
	_init_empty_player_port_series()


func _init_empty_player_port_series() -> void:
	_player_port_series.clear()
	for cid in _city_ids:
		var pm: Dictionary = {}
		for gid in _active_goods:
			pm[gid] = GoodRingSeries.new(_long_window_days)
		_player_port_series[cid] = pm
	_player_port_recorded_days = 0


func short_window_days() -> int:
	return _short_window_days


func long_window_days() -> int:
	return _long_window_days


func stale_age_days() -> int:
	return _stale_age_days


func city_ids() -> PackedStringArray:
	return _city_ids


func active_goods() -> PackedStringArray:
	return _active_goods


func book_ids() -> PackedStringArray:
	return _book_ids


func last_recorded_day() -> int:
	return _last_recorded_day


func last_recorded_tick() -> int:
	return _last_recorded_tick


func player_port_recorded_days() -> int:
	return _player_port_recorded_days


func _player_live_ports(world_obj: Object) -> Dictionary:
	var live: Dictionary = {}
	var fl_reg: Object = world_obj.call("fleet_registry") as Object
	if fl_reg != null:
		var fleets: Array = fl_reg.call("list_fleets") as Array
		for fl_v in fleets:
			var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
			if fl == null:
				continue
			if fl.owner_account_ref.size() >= 2 \
					and String(fl.owner_account_ref[0]) == String(_player_account_ref[0]) \
					and String(fl.owner_account_ref[1]) == String(_player_account_ref[1]) \
					and fl.status == Fleet.STATUS_DOCKED \
					and fl.current_port_id != "":
				live[fl.current_port_id] = true
	for cid in _city_ids:
		var wh: Variant = world_obj.call("get_player_warehouse", cid, _player_id)
		if wh != null:
			live[cid] = true
	return live


func _capture_player_live_visits(world_obj: Object, cur_tick: int) -> void:
	if cur_tick <= 0:
		return
	var live_p: Dictionary = _player_live_ports(world_obj)
	var live_keys: Array = live_p.keys()
	live_keys.sort()
	for cid_v in live_keys:
		record_player_visit(world_obj, String(cid_v), cur_tick)


func record_player_visit(world_obj: Object, city_id: String, cur_tick: int) -> void:
	if not _city_id_set.has(city_id) or cur_tick <= 0:
		return
	var goods_map: Dictionary = {}
	for gid in _active_goods:
		var obs: Dictionary = _collect_live_port_good(world_obj, city_id, gid, cur_tick)
		if obs.is_empty():
			continue
		goods_map[gid] = {
			"price_raw": int(obs["price_raw"]),
			"stock_raw": int(obs["stock_raw"]),
			"daily_cons_raw": int(obs["daily_cons_raw"]),
			"daily_prod_raw": int(obs["daily_prod_raw"]),
			"urgent_shortfall_raw": int(obs["urgent_shortfall_raw"]),
		}
	_player_visited_snapshots[city_id] = {
		"observed_tick": cur_tick,
		"goods": goods_map,
	}


func _collect_visited_port_good(cid: String, gid: String) -> Dictionary:
	if not _player_visited_snapshots.has(cid):
		return {}
	var rec: Dictionary = _player_visited_snapshots[cid] as Dictionary
	var obs_tick: int = int(rec.get("observed_tick", 0))
	if obs_tick <= 0:
		return {}
	var goods_map: Dictionary = rec.get("goods", {}) as Dictionary
	if not goods_map.has(gid):
		return {}
	var gd: Dictionary = goods_map[gid] as Dictionary
	return {
		"port_id": cid,
		"is_live": false,
		"observed_tick": obs_tick,
		"price_raw": int(gd.get("price_raw", NO_SAMPLE_SENTINEL)),
		"stock_raw": int(gd.get("stock_raw", 0)),
		"daily_cons_raw": int(gd.get("daily_cons_raw", 0)),
		"daily_prod_raw": int(gd.get("daily_prod_raw", 0)),
		"urgent_shortfall_raw": int(gd.get("urgent_shortfall_raw", 0)),
	}


func _known_snapshot_map(world_obj: Object, book_id: String) -> Array:
	if book_id == PLAYER_BOOK_ID:
		if _needs_legacy_visited_seed:
			_needs_legacy_visited_seed = false
			_capture_player_live_visits(world_obj, int(world_obj.call("current_tick")))
		var live_p: Dictionary = _player_live_ports(world_obj)
		var snaps_p: Dictionary = {}
		for cid_v in _player_visited_snapshots:
			var cid: String = String(cid_v)
			if live_p.has(cid) or not _city_id_set.has(cid):
				continue
			var rec: Dictionary = _player_visited_snapshots[cid_v] as Dictionary
			if int(rec.get("observed_tick", 0)) > 0:
				snaps_p[cid] = rec
		return [live_p, snaps_p]
	var bi_v: Variant = world_obj.call("intel_sync_hook")
	var bi: BrokerIntel = bi_v as BrokerIntel if (bi_v is BrokerIntel) else null
	if book_id.begins_with(PORT_BOOK_PREFIX):
		var own_cid: String = book_id.substr(PORT_BOOK_PREFIX.length())
		var live_c: Dictionary = {}
		if _city_id_set.has(own_cid):
			live_c[own_cid] = true
		var snaps_c: Dictionary = {}
		if bi != null and _city_id_set.has(own_cid):
			var raw_c: Dictionary = bi.port_ledger_snapshot(own_cid)
			for cid_v in raw_c:
				var cid: String = String(cid_v)
				if live_c.has(cid):
					continue
				var snap: TraderIntel.CityMarketIntel = raw_c[cid_v] as TraderIntel.CityMarketIntel
				if snap != null and snap.observed_tick > 0:
					snaps_c[cid] = snap
		return [live_c, snaps_c]
	return [{}, {}]


func _collect_live_port_good(world_obj: Object, cid: String, gid: String, cur_tick: int) -> Dictionary:
	var sim: SingleCitySimulation = world_obj.call("get_city", cid) as SingleCitySimulation
	if sim == null:
		return {}
	var pm: Pricing = sim.price_model()
	if not pm._profiles.has(gid):
		return {}
	var cfg: Dictionary = world_obj.call("config") as Dictionary
	var money_scale: int = int(cfg["money_scale"])
	var qty_scale: int = int(cfg["qty_scale"])
	var mkt = sim.market()
	var px_if: PackedInt64Array = mkt.current_price(gid)
	var price_raw: int = _int_frac_to_raw_half_up(px_if, money_scale)
	var stock_raw: int = sim.city_warehouse().quantity_of(gid)
	var cons_if: PackedInt64Array = mkt.daily_consumption.get(gid, IntFrac.zero()) as PackedInt64Array
	var cons_raw: int = _int_frac_to_raw_half_up(cons_if, qty_scale)
	var prod_map: Dictionary = sim.active_daily_production_by_good()
	var prod_raw: int = 0
	if prod_map.has(gid):
		var pv: Variant = prod_map[gid]
		if pv is Array:
			prod_raw = _big_frac_to_raw_half_up(pv as Array, qty_scale)
		elif pv is PackedInt64Array:
			prod_raw = _int_frac_to_raw_half_up(pv as PackedInt64Array, qty_scale)
	var urgent_raw: int = 0
	var bo_book = sim.buy_order_book()
	var active_orders: Array = bo_book.active_orders_for_good(gid, mkt)
	for ord_v in active_orders:
		var ord: Dictionary = ord_v as Dictionary
		urgent_raw += int(ord.get("remaining_qty_raw", 0))
	return {
		"port_id": cid,
		"is_live": true,
		"observed_tick": cur_tick,
		"price_raw": price_raw,
		"stock_raw": stock_raw,
		"daily_cons_raw": cons_raw,
		"daily_prod_raw": prod_raw,
		"urgent_shortfall_raw": urgent_raw,
	}


func _collect_snapshot_port_good(world_obj: Object, cid: String, snap: TraderIntel.CityMarketIntel, gid: String) -> Dictionary:
	if snap == null:
		return {}
	if not snap.price_model._profiles.has(gid):
		return {}
	var cfg: Dictionary = world_obj.call("config") as Dictionary
	var money_scale: int = int(cfg["money_scale"])
	var qty_scale: int = int(cfg["qty_scale"])
	var px_bf: Array = snap.current_price_big(gid)
	var price_raw: int = _big_frac_to_raw_half_up(px_bf, money_scale)
	var stock_raw: int = snap.stock_of(gid)
	var cons_raw: int = _big_frac_to_raw_half_up(snap.true_consumption_of(gid), qty_scale)
	var prod_raw: int = _big_frac_to_raw_half_up(snap.local_production_of(gid), qty_scale)
	var urgent_raw: int = 0
	var bo_list: Array = snap.buy_orders_of(gid)
	for bo_v in bo_list:
		var bo: Dictionary = bo_v as Dictionary
		urgent_raw += int(bo.get("remaining_qty_raw", 0))
	return {
		"port_id": cid,
		"is_live": false,
		"observed_tick": snap.observed_tick,
		"price_raw": price_raw,
		"stock_raw": stock_raw,
		"daily_cons_raw": cons_raw,
		"daily_prod_raw": prod_raw,
		"urgent_shortfall_raw": urgent_raw,
	}


func _compute_weighted_price_raw(observations: Array, _qty_scale: int = 1) -> int:
	if observations.is_empty():
		return NO_SAMPLE_SENTINEL
	var total_price: PackedInt64Array = BigInt.zero()
	for obs_v in observations:
		var obs: Dictionary = obs_v as Dictionary
		total_price = BigInt.add(total_price, BigInt.from_int(int(obs["price_raw"])))
	return BigInt.to_int(_div_half_up_big(total_price, BigInt.from_int(observations.size())))


func _collect_non_live_obs(world_obj: Object, book_id: String, cid: String, snap_v: Variant, gid: String) -> Dictionary:
	if book_id == PLAYER_BOOK_ID:
		return _collect_visited_port_good(cid, gid)
	var snap: TraderIntel.CityMarketIntel = snap_v as TraderIntel.CityMarketIntel
	return _collect_snapshot_port_good(world_obj, cid, snap, gid)


func _extra_official_procurement_shortfall_raw(
		world_obj: Object,
		gid: String,
		live_ports: Dictionary,
		snap_ports: Dictionary) -> int:
	var pg_v: Variant = world_obj.call("polity_governance")
	if pg_v == null or not (pg_v is PolityGovernance):
		return 0
	var pg: PolityGovernance = pg_v as PolityGovernance
	var extra: int = 0
	for cid in _city_ids:
		if live_ports.has(cid) or snap_ports.has(cid):
			continue
		if pg.standing_tier_for_city(_player_account_ref, cid) < MIN_POSITIVE:
			continue
		var sim: SingleCitySimulation = world_obj.call("get_city", cid) as SingleCitySimulation
		if sim == null:
			continue
		var mkt = sim.market()
		var active_orders: Array = sim.buy_order_book().active_orders_for_good(gid, mkt)
		for ord_v in active_orders:
			var ord: Dictionary = ord_v as Dictionary
			if String(ord.get("purpose", "")) == BuyOrders.PURPOSE_OFFICIAL_PROCUREMENT:
				extra += int(ord.get("remaining_qty_raw", 0))
	return extra


func record_day_end(world_obj: Object, day_index: int, current_tick: int) -> void:
	var cfg: Dictionary = world_obj.call("config") as Dictionary
	var money_scale: int = int(cfg["money_scale"])
	_needs_legacy_visited_seed = false
	_capture_player_live_visits(world_obj, current_tick)
	# 單次日終內各城即時市價與同一份快照物件之市價皆恆定；快取免除跨簿重複查詢與多餘的急單／產能計算。
	var live_px_cache: Dictionary = {}
	var snap_px_cache: Dictionary = {}
	for cid in _city_ids:
		var sim: SingleCitySimulation = world_obj.call("get_city", cid) as SingleCitySimulation
		if sim == null:
			continue
		var pm: Pricing = sim.price_model()
		var mkt = sim.market()
		var city_px: Dictionary = {}
		for gid in _active_goods:
			if not pm._profiles.has(gid):
				continue
			city_px[gid] = _int_frac_to_raw_half_up(mkt.current_price(gid), money_scale)
		live_px_cache[cid] = city_px
	for bid in _book_ids:
		var pair: Array = _known_snapshot_map(world_obj, bid)
		var live_ports: Dictionary = pair[0] as Dictionary
		var snaps: Dictionary = pair[1] as Dictionary
		var live_keys: Array = live_ports.keys()
		live_keys.sort()
		var snap_keys: Array = snaps.keys()
		snap_keys.sort()
		var book_series: Dictionary = _series[bid] as Dictionary
		var is_player_book: bool = (bid == PLAYER_BOOK_ID)
		for gid in _active_goods:
			var sum_px: int = 0
			var use_big: bool = false
			var sum_big: PackedInt64Array = BigInt.ZERO
			var cnt: int = 0
			var port_px_by_cid: Dictionary = {}
			for cid_v in live_keys:
				var cid_s: String = String(cid_v)
				if not live_px_cache.has(cid_s):
					continue
				var cpx: Dictionary = live_px_cache[cid_s]
				if not cpx.has(gid):
					continue
				var pr_l: int = int(cpx[gid])
				if is_player_book and pr_l >= 0:
					port_px_by_cid[cid_s] = pr_l
				if not use_big:
					if sum_px <= Int128Math.INT64_MAX - pr_l:
						sum_px += pr_l
					else:
						use_big = true
						sum_big = BigInt.add(BigInt.from_int(sum_px), BigInt.from_int(pr_l))
				else:
					sum_big = BigInt.add(sum_big, BigInt.from_int(pr_l))
				cnt += 1
			for cid_v in snap_keys:
				var cid_s2: String = String(cid_v)
				var has_pr: bool = false
				var pr_s: int = 0
				if is_player_book:
					var obs_p: Dictionary = _collect_visited_port_good(cid_s2, gid)
					if not obs_p.is_empty():
						pr_s = int(obs_p["price_raw"])
						has_pr = true
						if pr_s >= 0:
							port_px_by_cid[cid_s2] = pr_s
				else:
					var snap: TraderIntel.CityMarketIntel = snaps[cid_v] as TraderIntel.CityMarketIntel
					if snap != null and snap.price_model._profiles.has(gid):
						var sc_map: Dictionary = snap._bms_px_raw_cache
						if sc_map.has(gid):
							pr_s = int(sc_map[gid])
						else:
							pr_s = _big_frac_to_raw_half_up(snap.current_price_big(gid), money_scale)
							sc_map[gid] = pr_s
						has_pr = true
				if has_pr:
					if not use_big:
						if pr_s >= 0 and sum_px <= Int128Math.INT64_MAX - pr_s:
							sum_px += pr_s
						else:
							use_big = true
							sum_big = BigInt.add(BigInt.from_int(sum_px), BigInt.from_int(pr_s))
					else:
						sum_big = BigInt.add(sum_big, BigInt.from_int(pr_s))
					cnt += 1
			var avg_px_raw: int = NO_SAMPLE_SENTINEL
			if cnt > 0:
				if not use_big and sum_px >= 0 and sum_px <= Int128Math.INT64_MAX - (cnt >> 1):
					avg_px_raw = (sum_px + (cnt >> 1)) / cnt
				else:
					var tot_bi: PackedInt64Array = sum_big if use_big else BigInt.from_int(sum_px)
					avg_px_raw = BigInt.to_int(_div_half_up_big(tot_bi, BigInt.from_int(cnt)))
			(book_series[gid] as GoodRingSeries).push(avg_px_raw, _short_window_days, day_index)
			if is_player_book:
				for cid_p in _city_ids:
					var port_px: int = int(port_px_by_cid.get(cid_p, NO_SAMPLE_SENTINEL))
					var pm_p: Dictionary = _player_port_series[cid_p] as Dictionary
					(pm_p[gid] as GoodRingSeries).push(port_px, _short_window_days, day_index)
		if is_player_book:
			_player_port_recorded_days += 1
	_last_recorded_day = day_index
	_last_recorded_tick = current_tick


func _base_price_raw_of(world_obj: Object, gid: String) -> int:
	if _city_ids.is_empty():
		return 0
	var first_sim: SingleCitySimulation = world_obj.call("get_city", _city_ids[0]) as SingleCitySimulation
	if first_sim == null:
		return 0
	var cfg: Dictionary = world_obj.call("config") as Dictionary
	var money_scale: int = int(cfg["money_scale"])
	var bp_if: PackedInt64Array = first_sim.price_model().base_price_of(gid)
	return _int_frac_to_raw_half_up(bp_if, money_scale)


func _book_coverage(world_obj: Object, live_ports: Dictionary, snaps: Dictionary, cur_tick: int) -> Dictionary:
	var cfg: Dictionary = world_obj.call("config") as Dictionary
	var tpd: int = maxi(MIN_POSITIVE, int(cfg.get("ticks_per_day", 24)))
	var known_count: int = live_ports.size() + snaps.size()
	var total_age_days: int = 0
	for cid_v in snaps:
		var snap_v: Variant = snaps[cid_v]
		var obs_t: int = 0
		if snap_v is Dictionary:
			obs_t = int((snap_v as Dictionary).get("observed_tick", 0))
		elif snap_v is TraderIntel.CityMarketIntel:
			obs_t = (snap_v as TraderIntel.CityMarketIntel).observed_tick
		var age_ticks: int = maxi(0, cur_tick - obs_t)
		total_age_days += age_ticks / tpd
	var avg_age: int = (total_age_days / known_count) if known_count > 0 else 0
	return {
		"known_ports": known_count,
		"total_ports": _city_ids.size(),
		"live_ports": live_ports.size(),
		"mailbag_ports": snaps.size(),
		"avg_age_days": avg_age,
	}


func build_book_summary(
		world_obj: Object,
		book_id: String,
		period: String = PERIOD_CURRENT,
		cur_tick_override: int = -1) -> Dictionary:
	var tick_now: int = int(world_obj.call("current_tick")) if cur_tick_override < 0 else cur_tick_override
	var cfg: Dictionary = world_obj.call("config") as Dictionary
	var qty_scale: int = int(cfg["qty_scale"])
	var pair: Array = _known_snapshot_map(world_obj, book_id)
	var live_ports: Dictionary = pair[0] as Dictionary
	var snaps: Dictionary = pair[1] as Dictionary
	var live_keys: Array = live_ports.keys()
	live_keys.sort()
	var snap_keys: Array = snaps.keys()
	snap_keys.sort()
	var coverage: Dictionary = _book_coverage(world_obj, live_ports, snaps, tick_now)
	var book_series: Dictionary = _series.get(book_id, {}) as Dictionary

	var goods_out: Array = []
	var goods_by_id: Dictionary = {}

	for gid in _active_goods:
		var obs_list: Array = []
		for cid_v in live_keys:
			var obs: Dictionary = _collect_live_port_good(world_obj, String(cid_v), gid, tick_now)
			if not obs.is_empty():
				obs_list.append(obs)
		for cid_v in snap_keys:
			var obs_s: Dictionary = _collect_non_live_obs(world_obj, book_id, String(cid_v), snaps[cid_v], gid)
			if not obs_s.is_empty():
				obs_list.append(obs_s)

		var known_prod: int = 0
		var known_cons: int = 0
		var known_stock: int = 0
		var known_urgent: int = 0
		var min_buy_port: String = ""
		var min_buy_px: int = NO_SAMPLE_SENTINEL
		var max_sell_port: String = ""
		var max_sell_px: int = NO_SAMPLE_SENTINEL

		for obs_v in obs_list:
			var obs_d: Dictionary = obs_v as Dictionary
			known_prod += int(obs_d["daily_prod_raw"])
			known_cons += int(obs_d["daily_cons_raw"])
			known_stock += int(obs_d["stock_raw"])
			known_urgent += int(obs_d["urgent_shortfall_raw"])
			var px_r: int = int(obs_d["price_raw"])
			var pid: String = String(obs_d["port_id"])
			if min_buy_port == "" or px_r < min_buy_px:
				min_buy_port = pid
				min_buy_px = px_r
			if max_sell_port == "" or px_r > max_sell_px:
				max_sell_port = pid
				max_sell_px = px_r

		if book_id == PLAYER_BOOK_ID:
			known_urgent += _extra_official_procurement_shortfall_raw(world_obj, gid, live_ports, snaps)

		var net_daily: int = known_prod - known_cons
		var no_cons: bool = (known_cons == 0)
		var days_of_supply: int = 0 if no_cons else (known_stock / known_cons)
		var base_px_raw: int = _base_price_raw_of(world_obj, gid)

		var has_data: bool = false
		var avg_px_raw: int = NO_SAMPLE_SENTINEL
		var valid_days: int = 0
		if period == PERIOD_CURRENT:
			if not obs_list.is_empty():
				has_data = true
				avg_px_raw = _compute_weighted_price_raw(obs_list, qty_scale)
				valid_days = 1
		elif book_series.has(gid):
			var q_res: Dictionary = (book_series[gid] as GoodRingSeries).query_average(period)
			has_data = bool(q_res["has_data"])
			avg_px_raw = int(q_res["avg_price_raw"])
			valid_days = int(q_res["valid_days"])

		var dev_bps: int = 0
		var dev_pct: int = 0
		if has_data and base_px_raw > 0:
			var delta_base: int = avg_px_raw - base_px_raw
			dev_bps = BigInt.to_int(_div_half_up_big(BigInt.mul_i64(delta_base, BPS_SCALE), BigInt.from_int(base_px_raw)))
			dev_pct = BigInt.to_int(_div_half_up_big(BigInt.mul_i64(delta_base, PCT_SCALE), BigInt.from_int(base_px_raw)))

		var has_arb: bool = (
			obs_list.size() >= MIN_ARB_PORTS
			and min_buy_port != ""
			and max_sell_port != ""
			and max_sell_port != min_buy_port
			and max_sell_px > min_buy_px
		)
		var spread_raw: int = 0
		var profit_per_space_raw: int = 0
		if has_arb:
			spread_raw = max_sell_px - min_buy_px
			var sp_if: PackedInt64Array = _resolve_cargo_space_if(world_obj, gid)
			profit_per_space_raw = BigInt.to_int(
				_div_half_up_big(
					BigInt.mul_i64(spread_raw, int(sp_if[FRAC_DEN_POS])),
					BigInt.from_int(int(sp_if[FRAC_NUM_POS]))
				)
			)
		else:
			min_buy_port = ""
			min_buy_px = NO_SAMPLE_SENTINEL
			max_sell_port = ""
			max_sell_px = NO_SAMPLE_SENTINEL

		var row: Dictionary = {
			"good_id": gid,
			"has_data": has_data,
			"known_port_count": obs_list.size(),
			"valid_days": valid_days,
			"base_price_raw": base_px_raw,
			"avg_price_raw": avg_px_raw,
			"deviation_bps": dev_bps,
			"deviation_pct": dev_pct,
			"known_daily_prod_raw": known_prod,
			"known_daily_cons_raw": known_cons,
			"net_daily_raw": net_daily,
			"known_total_stock_raw": known_stock,
			"no_consumption": no_cons,
			"days_of_supply": days_of_supply,
			"known_urgent_shortfall_raw": known_urgent,
			"has_arbitrage": has_arb,
			"min_buy_port_id": min_buy_port,
			"min_buy_price_raw": min_buy_px,
			"max_sell_port_id": max_sell_port,
			"max_sell_price_raw": max_sell_px,
			"spread_raw": spread_raw,
			"profit_per_space_raw": profit_per_space_raw,
		}
		goods_out.append(row)
		goods_by_id[gid] = row

	return {
		"book_id": book_id,
		"period": period,
		"current_tick": tick_now,
		"last_recorded_day": _last_recorded_day,
		"coverage": coverage,
		"goods": goods_out,
		"goods_by_id": goods_by_id,
	}


func build_dual_ledger_diff(
		world_obj: Object,
		city_id: String,
		period: String = PERIOD_CURRENT,
		cur_tick_override: int = -1) -> Dictionary:
	var tick_now: int = int(world_obj.call("current_tick")) if cur_tick_override < 0 else cur_tick_override
	var port_sum: Dictionary = build_book_summary(world_obj, port_book_id(city_id), period, tick_now)
	var player_sum: Dictionary = build_book_summary(world_obj, PLAYER_BOOK_ID, period, tick_now)
	var port_by_id: Dictionary = port_sum["goods_by_id"] as Dictionary
	var player_by_id: Dictionary = player_sum["goods_by_id"] as Dictionary
	var rows: Array = []
	for gid in _active_goods:
		var pr: Dictionary = port_by_id[gid] as Dictionary
		var pl: Dictionary = player_by_id[gid] as Dictionary
		var both_data: bool = bool(pr["has_data"]) and bool(pl["has_data"])
		var delta_px: int = 0
		var delta_bps: int = 0
		var delta_pct: int = 0
		if both_data:
			delta_px = int(pl["avg_price_raw"]) - int(pr["avg_price_raw"])
			var denom: int = int(pr["avg_price_raw"])
			if denom > 0:
				delta_bps = BigInt.to_int(_div_half_up_big(BigInt.mul_i64(delta_px, BPS_SCALE), BigInt.from_int(denom)))
				delta_pct = BigInt.to_int(_div_half_up_big(BigInt.mul_i64(delta_px, PCT_SCALE), BigInt.from_int(denom)))
		rows.append({
			"good_id": gid,
			"base_price_raw": int(pl["base_price_raw"]),
			"port_has_data": bool(pr["has_data"]),
			"player_has_data": bool(pl["has_data"]),
			"both_have_data": both_data,
			"port_avg_price_raw": int(pr["avg_price_raw"]),
			"port_deviation_bps": int(pr["deviation_bps"]),
			"port_deviation_pct": int(pr["deviation_pct"]),
			"port_net_daily_raw": int(pr["net_daily_raw"]),
			"player_avg_price_raw": int(pl["avg_price_raw"]),
			"player_deviation_bps": int(pl["deviation_bps"]),
			"player_deviation_pct": int(pl["deviation_pct"]),
			"player_net_daily_raw": int(pl["net_daily_raw"]),
			"delta_price_raw": delta_px,
			"delta_pct_bps": delta_bps,
			"delta_pct": delta_pct,
			"delta_net_daily_raw": int(pl["net_daily_raw"]) - int(pr["net_daily_raw"]),
			"player_has_arbitrage": bool(pl["has_arbitrage"]),
			"player_min_buy_port_id": String(pl["min_buy_port_id"]),
			"player_min_buy_price_raw": int(pl["min_buy_price_raw"]),
			"player_max_sell_port_id": String(pl["max_sell_port_id"]),
			"player_max_sell_price_raw": int(pl["max_sell_price_raw"]),
			"player_profit_per_space_raw": int(pl["profit_per_space_raw"]),
		})
	return {
		"city_id": city_id,
		"port_book_id": port_book_id(city_id),
		"player_book_id": PLAYER_BOOK_ID,
		"period": period,
		"current_tick": tick_now,
		"port_coverage": port_sum["coverage"],
		"player_coverage": player_sum["coverage"],
		"rows": rows,
	}


func build_good_port_details(
		world_obj: Object,
		book_id: String,
		good_id: String,
		cur_tick_override: int = -1) -> Dictionary:
	var tick_now: int = int(world_obj.call("current_tick")) if cur_tick_override < 0 else cur_tick_override
	var cfg: Dictionary = world_obj.call("config") as Dictionary
	var tpd: int = maxi(MIN_POSITIVE, int(cfg.get("ticks_per_day", 24)))
	var pair: Array = _known_snapshot_map(world_obj, book_id)
	var live_ports: Dictionary = pair[0] as Dictionary
	var snaps: Dictionary = pair[1] as Dictionary
	var ports_out: Array = []
	var known_count: int = 0
	var sum_prod: int = 0
	var sum_cons: int = 0
	var sum_stock: int = 0
	var sum_urgent: int = 0
	var sum_price: PackedInt64Array = BigInt.zero()
	for cid in _city_ids:
		var obs: Dictionary = {}
		var source_kind: String = "unknown"
		if live_ports.has(cid):
			obs = _collect_live_port_good(world_obj, cid, good_id, tick_now)
			if not obs.is_empty():
				source_kind = "live"
		elif snaps.has(cid):
			obs = _collect_non_live_obs(world_obj, book_id, cid, snaps[cid], good_id)
			if not obs.is_empty():
				source_kind = "visited" if book_id == PLAYER_BOOK_ID else "mailbag"
		if obs.is_empty():
			ports_out.append({
				"port_id": cid,
				"is_known": false,
				"source_kind": "unknown",
				"observed_tick": 0,
				"age_days": 0,
				"price_raw": NO_SAMPLE_SENTINEL,
				"daily_prod_raw": 0,
				"daily_cons_raw": 0,
				"net_daily_raw": 0,
				"stock_raw": 0,
				"urgent_shortfall_raw": 0,
			})
		else:
			known_count += 1
			var p_prod: int = int(obs["daily_prod_raw"])
			var p_cons: int = int(obs["daily_cons_raw"])
			var p_stock: int = int(obs["stock_raw"])
			var p_urg: int = int(obs["urgent_shortfall_raw"])
			var p_px: int = int(obs["price_raw"])
			var p_tick: int = int(obs["observed_tick"])
			sum_prod += p_prod
			sum_cons += p_cons
			sum_stock += p_stock
			sum_urgent += p_urg
			sum_price = BigInt.add(sum_price, BigInt.from_int(p_px))
			var age_d: int = 0 if bool(obs["is_live"]) else (maxi(0, tick_now - p_tick) / tpd)
			ports_out.append({
				"port_id": cid,
				"is_known": true,
				"source_kind": source_kind,
				"observed_tick": p_tick,
				"age_days": age_d,
				"price_raw": p_px,
				"daily_prod_raw": p_prod,
				"daily_cons_raw": p_cons,
				"net_daily_raw": p_prod - p_cons,
				"stock_raw": p_stock,
				"urgent_shortfall_raw": p_urg,
			})
	var avg_px_raw: int = NO_SAMPLE_SENTINEL
	if known_count > 0:
		avg_px_raw = BigInt.to_int(_div_half_up_big(sum_price, BigInt.from_int(known_count)))
	return {
		"book_id": book_id,
		"good_id": good_id,
		"current_tick": tick_now,
		"base_price_raw": _base_price_raw_of(world_obj, good_id),
		"known_port_count": known_count,
		"total_ports": _city_ids.size(),
		"sum_daily_prod_raw": sum_prod,
		"sum_daily_cons_raw": sum_cons,
		"sum_net_daily_raw": sum_prod - sum_cons,
		"sum_stock_raw": sum_stock,
		"sum_urgent_shortfall_raw": sum_urgent,
		"avg_price_raw": avg_px_raw,
		"ports": ports_out,
	}


func query_series_points(book_id: String, good_id: String, period: String = PERIOD_DAYS_30) -> Array:
	var ser: GoodRingSeries = query_ring_series(book_id, good_id)
	if ser == null:
		return []
	return ser.query_series_points(period, _short_window_days)


func query_ring_series(book_id: String, good_id: String) -> GoodRingSeries:
	var bm: Dictionary = _series.get(book_id, {}) as Dictionary
	return bm.get(good_id, null) as GoodRingSeries


func query_player_port_ring_series(city_id: String, good_id: String) -> GoodRingSeries:
	var pm: Dictionary = _player_port_series.get(city_id, {}) as Dictionary
	return pm.get(good_id, null) as GoodRingSeries


static func _is_valid_period(period: String) -> bool:
	return period == PERIOD_CURRENT \
		or period == PERIOD_DAYS_30 \
		or period == PERIOD_DAYS_360 \
		or period == PERIOD_ALL_TIME


func query_filtered_player_series(
		good_id: String,
		selected_port_ids: Array,
		period: String = PERIOD_DAYS_30) -> Array:
	if not _is_valid_period(period):
		return []

	var raw_selected_empty: bool = selected_port_ids.is_empty()
	var selected_set: Dictionary = {}
	for cid_v in selected_port_ids:
		var cid_s: String = String(cid_v)
		if _city_id_set.has(cid_s):
			selected_set[cid_s] = true
	var selected_valid: Array = selected_set.keys()
	selected_valid.sort()

	# 舊版存檔無分港私簿歷史時，若篩選為空或涵蓋已知港，安全回退讀取既有 PLAYER_BOOK_ID 序列
	if _player_port_recorded_days == 0:
		var legacy_ser: GoodRingSeries = query_ring_series(PLAYER_BOOK_ID, good_id)
		if legacy_ser != null and legacy_ser.all_time_valid_days > 0:
			var known_visited: Array = []
			for vc_v in _player_visited_snapshots:
				var vc: String = String(vc_v)
				if not _city_id_set.has(vc):
					continue
				var vrec_v: Variant = _player_visited_snapshots[vc_v]
				if vrec_v is Dictionary and int((vrec_v as Dictionary).get("observed_tick", 0)) > 0:
					known_visited.append(vc)
			var covers_known: bool = raw_selected_empty
			if not covers_known:
				if not known_visited.is_empty():
					covers_known = true
					for kc_v in known_visited:
						if not selected_set.has(String(kc_v)):
							covers_known = false
							break
				else:
					covers_known = true
					for ac in _city_ids:
						if not selected_set.has(ac):
							covers_known = false
							break
			if covers_known:
				var legacy_pts: Array = legacy_ser.query_series_points(period, _short_window_days)
				var leg_out: Array = []
				for lpt_v in legacy_pts:
					var lpt: Dictionary = lpt_v as Dictionary
					var lpx: int = int(lpt.get("price_raw", NO_SAMPLE_SENTINEL))
					if lpx >= 0:
						leg_out.append({
							"day": int(lpt.get("day", 0)),
							"price_raw": lpx,
						})
				return leg_out
		return []

	if selected_valid.is_empty():
		return []

	var sum_by_day: Dictionary = {}
	var cnt_by_day: Dictionary = {}
	for cid_v in selected_valid:
		var cid: String = String(cid_v)
		var ser: GoodRingSeries = query_player_port_ring_series(cid, good_id)
		if ser == null or ser.recorded_days <= 0:
			continue
		var pts: Array = ser.query_series_points(period, _short_window_days)
		for pt_v in pts:
			var pt: Dictionary = pt_v as Dictionary
			var px: int = int(pt.get("price_raw", NO_SAMPLE_SENTINEL))
			if px < 0:
				continue
			var d_val: int = int(pt.get("day", 0))
			if sum_by_day.has(d_val):
				sum_by_day[d_val] = BigInt.add(sum_by_day[d_val] as PackedInt64Array, BigInt.from_int(px))
				cnt_by_day[d_val] = int(cnt_by_day[d_val]) + 1
			else:
				sum_by_day[d_val] = BigInt.from_int(px)
				cnt_by_day[d_val] = 1

	var days_sorted: Array = sum_by_day.keys()
	days_sorted.sort()
	var out: Array = []
	for d_v in days_sorted:
		var d_key: int = int(d_v)
		var sum_bi: PackedInt64Array = sum_by_day[d_key] as PackedInt64Array
		var cnt_i: int = int(cnt_by_day[d_key])
		out.append({
			"day": d_key,
			"price_raw": BigInt.to_int(_div_half_up_big(sum_bi, BigInt.from_int(cnt_i))),
		})
	return out


func query_filtered_player_summary(
		world_obj: Object,
		good_id: String,
		selected_port_ids: Array,
		period: String = PERIOD_CURRENT,
		cur_tick_override: int = -1) -> Dictionary:
	var tick_now: int = int(world_obj.call("current_tick")) if cur_tick_override < 0 else cur_tick_override
	var cfg: Dictionary = world_obj.call("config") as Dictionary
	var tpd: int = maxi(MIN_POSITIVE, int(cfg.get("ticks_per_day", 24)))
	var qty_scale: int = maxi(MIN_POSITIVE, int(cfg.get("qty_scale", 1000)))
	var ref_price_raw: int = _base_price_raw_of(world_obj, good_id)

	var selected_set: Dictionary = {}
	for cid_v in selected_port_ids:
		var cid_s: String = String(cid_v)
		if _city_id_set.has(cid_s):
			selected_set[cid_s] = true
	var selected_valid: Array = selected_set.keys()
	selected_valid.sort()

	if not _is_valid_period(period):
		return {
			"good_id": good_id,
			"period": period,
			"selected_port_count": selected_valid.size(),
			"valid_port_count": 0,
			"avg_price_raw": 0,
			"ref_price_raw": ref_price_raw,
			"avg_vs_ref_pct": 0,
			"daily_prod_sum_raw": 0,
			"daily_cons_sum_raw": 0,
			"daily_net_balance_raw": 0,
			"has_spread": false,
			"min_port_id": "",
			"min_price_raw": NO_SAMPLE_SENTINEL,
			"max_port_id": "",
			"max_price_raw": NO_SAMPLE_SENTINEL,
			"spread_raw": 0,
			"spread_per_cell_raw": 0,
			"buy_order_gap_qty": 0,
			"oldest_intel_age_days": NO_SAMPLE_SENTINEL,
		}

	var pair: Array = _known_snapshot_map(world_obj, PLAYER_BOOK_ID)
	var live_ports: Dictionary = pair[0] as Dictionary
	var snaps: Dictionary = pair[1] as Dictionary

	var valid_port_count: int = 0
	var sum_price_bi: PackedInt64Array = BigInt.zero()
	var daily_prod_sum_raw: int = 0
	var daily_cons_sum_raw: int = 0
	var sum_urgent_raw: int = 0
	var min_port_id: String = ""
	var min_price_raw: int = NO_SAMPLE_SENTINEL
	var max_port_id: String = ""
	var max_price_raw: int = NO_SAMPLE_SENTINEL
	var oldest_intel_age_days: int = NO_SAMPLE_SENTINEL

	for cid_v in selected_valid:
		var cid: String = String(cid_v)
		var obs: Dictionary = {}
		if live_ports.has(cid):
			obs = _collect_live_port_good(world_obj, cid, good_id, tick_now)
		elif snaps.has(cid):
			obs = _collect_visited_port_good(cid, good_id)
		if obs.is_empty():
			continue
		var px_raw: int = int(obs["price_raw"])
		if px_raw < 0:
			continue

		valid_port_count += 1
		sum_price_bi = BigInt.add(sum_price_bi, BigInt.from_int(px_raw))
		daily_prod_sum_raw += int(obs["daily_prod_raw"])
		daily_cons_sum_raw += int(obs["daily_cons_raw"])
		sum_urgent_raw += int(obs["urgent_shortfall_raw"])

		if min_port_id == "" or px_raw < min_price_raw:
			min_port_id = cid
			min_price_raw = px_raw
		if max_port_id == "" or px_raw > max_price_raw:
			max_port_id = cid
			max_price_raw = px_raw

		var obs_tick: int = int(obs["observed_tick"])
		var age_days: int = 0 if bool(obs["is_live"]) else (maxi(0, tick_now - obs_tick) / tpd)
		if oldest_intel_age_days < 0 or age_days > oldest_intel_age_days:
			oldest_intel_age_days = age_days

	var avg_price_raw: int = 0
	var avg_vs_ref_pct: int = 0
	if valid_port_count > 0:
		avg_price_raw = BigInt.to_int(_div_half_up_big(sum_price_bi, BigInt.from_int(valid_port_count)))
		if ref_price_raw > 0:
			avg_vs_ref_pct = BigInt.to_int(
				_div_half_up_big(
					BigInt.mul_i64(avg_price_raw - ref_price_raw, PCT_SCALE),
					BigInt.from_int(ref_price_raw)
				)
			)

	var has_spread: bool = (
		valid_port_count >= MIN_ARB_PORTS
		and min_port_id != ""
		and max_port_id != ""
		and max_port_id != min_port_id
		and max_price_raw > min_price_raw
	)
	var spread_raw: int = 0
	var spread_per_cell_raw: int = 0
	if has_spread:
		spread_raw = max_price_raw - min_price_raw
		var sp_if: PackedInt64Array = _resolve_cargo_space_if(world_obj, good_id)
		spread_per_cell_raw = BigInt.to_int(
			_div_half_up_big(
				BigInt.mul_i64(spread_raw, int(sp_if[FRAC_DEN_POS])),
				BigInt.from_int(int(sp_if[FRAC_NUM_POS]))
			)
		)
	else:
		min_port_id = ""
		min_price_raw = NO_SAMPLE_SENTINEL
		max_port_id = ""
		max_price_raw = NO_SAMPLE_SENTINEL

	return {
		"good_id": good_id,
		"period": period,
		"selected_port_count": selected_valid.size(),
		"valid_port_count": valid_port_count,
		"avg_price_raw": avg_price_raw,
		"ref_price_raw": ref_price_raw,
		"avg_vs_ref_pct": avg_vs_ref_pct,
		"daily_prod_sum_raw": daily_prod_sum_raw,
		"daily_cons_sum_raw": daily_cons_sum_raw,
		"daily_net_balance_raw": daily_prod_sum_raw - daily_cons_sum_raw,
		"has_spread": has_spread,
		"min_port_id": min_port_id,
		"min_price_raw": min_price_raw,
		"max_port_id": max_port_id,
		"max_price_raw": max_price_raw,
		"spread_raw": spread_raw,
		"spread_per_cell_raw": spread_per_cell_raw,
		"buy_order_gap_qty": sum_urgent_raw / qty_scale,
		"oldest_intel_age_days": oldest_intel_age_days,
	}


func export_save_state() -> Dictionary:
	var books_out: Dictionary = {}
	for bid in _book_ids:
		var b_map: Dictionary = {}
		var src_bm: Dictionary = _series[bid] as Dictionary
		for gid in _active_goods:
			b_map[gid] = (src_bm[gid] as GoodRingSeries).export_state()
		books_out[bid] = b_map
	var player_port_series_out: Dictionary = {}
	if _player_port_recorded_days > 0:
		for cid in _city_ids:
			var src_pm: Dictionary = _player_port_series.get(cid, {}) as Dictionary
			var out_pm: Dictionary = {}
			for gid in _active_goods:
				var ser_p: GoodRingSeries = src_pm.get(gid, null) as GoodRingSeries
				if ser_p != null and ser_p.recorded_days > 0:
					out_pm[gid] = ser_p.export_state()
			if not out_pm.is_empty():
				player_port_series_out[cid] = out_pm
	var visited_out: Dictionary = {}
	var v_cids: Array = _player_visited_snapshots.keys()
	v_cids.sort()
	for cid_v in v_cids:
		var cid: String = String(cid_v)
		var rec: Dictionary = _player_visited_snapshots[cid] as Dictionary
		var g_in: Dictionary = rec.get("goods", {}) as Dictionary
		var g_keys: Array = g_in.keys()
		g_keys.sort()
		var g_out: Dictionary = {}
		for gid_v in g_keys:
			var gid: String = String(gid_v)
			var gd: Dictionary = g_in[gid] as Dictionary
			g_out[gid] = {
				"price_raw": int(gd["price_raw"]),
				"stock_raw": int(gd["stock_raw"]),
				"daily_cons_raw": int(gd["daily_cons_raw"]),
				"daily_prod_raw": int(gd["daily_prod_raw"]),
				"urgent_shortfall_raw": int(gd["urgent_shortfall_raw"]),
			}
		visited_out[cid] = {
			"observed_tick": int(rec["observed_tick"]),
			"goods": g_out,
		}
	var goods_arr: Array = []
	for gid in _active_goods:
		goods_arr.append(gid)
	var cities_arr: Array = []
	for cid in _city_ids:
		cities_arr.append(cid)
	return {
		"short_window_days": _short_window_days,
		"long_window_days": _long_window_days,
		"stale_age_days": _stale_age_days,
		"player_id": _player_id,
		"last_recorded_day": _last_recorded_day,
		"last_recorded_tick": _last_recorded_tick,
		"active_goods": goods_arr,
		"city_ids": cities_arr,
		"books": books_out,
		"player_visited_snapshots": visited_out,
		"player_port_recorded_days": _player_port_recorded_days,
		"player_port_series": player_port_series_out,
	}


func restore_save_state(raw_v: Variant) -> Dictionary:
	if raw_v == null or not (raw_v is Dictionary):
		_init_empty_series()
		_player_visited_snapshots.clear()
		_needs_legacy_visited_seed = true
		_last_recorded_day = NO_SAMPLE_SENTINEL
		_last_recorded_tick = NO_SAMPLE_SENTINEL
		return {"ok": true}
	var raw: Dictionary = raw_v as Dictionary
	var saved_long: int = int(raw.get("long_window_days", _long_window_days))
	if saved_long != _long_window_days:
		_init_empty_series()
		_player_visited_snapshots.clear()
		_needs_legacy_visited_seed = true
		_last_recorded_day = NO_SAMPLE_SENTINEL
		_last_recorded_tick = NO_SAMPLE_SENTINEL
		return {"ok": true}
	_last_recorded_day = int(raw.get("last_recorded_day", NO_SAMPLE_SENTINEL))
	_last_recorded_tick = int(raw.get("last_recorded_tick", NO_SAMPLE_SENTINEL))
	var books_raw: Dictionary = raw.get("books", {}) as Dictionary
	_init_empty_series()
	for bid in _book_ids:
		if not books_raw.has(bid):
			continue
		var b_in: Variant = books_raw[bid]
		if not (b_in is Dictionary):
			continue
		var bd: Dictionary = b_in as Dictionary
		var dst_bm: Dictionary = _series[bid] as Dictionary
		for gid in _active_goods:
			if bd.has(gid) and (bd[gid] is Array or bd[gid] is Dictionary):
				dst_bm[gid] = GoodRingSeries.from_state_variant(bd[gid], _long_window_days)
	var saved_pprd: int = int(raw.get("player_port_recorded_days", 0))
	var max_rd: int = 0
	if raw.has("player_port_series") and raw["player_port_series"] is Dictionary:
		var pps_raw: Dictionary = raw["player_port_series"] as Dictionary
		for cid in _city_ids:
			if not pps_raw.has(cid) or not (pps_raw[cid] is Dictionary):
				continue
			var pm_in: Dictionary = pps_raw[cid] as Dictionary
			var dst_pm: Dictionary = _player_port_series[cid] as Dictionary
			for gid in _active_goods:
				if pm_in.has(gid) and (pm_in[gid] is Array or pm_in[gid] is Dictionary):
					var restored_ser: GoodRingSeries = GoodRingSeries.from_state_variant(pm_in[gid], _long_window_days)
					dst_pm[gid] = restored_ser
					if restored_ser.recorded_days > max_rd:
						max_rd = restored_ser.recorded_days
	_player_port_recorded_days = saved_pprd if saved_pprd > 0 else max_rd
	_player_visited_snapshots.clear()
	if raw.has("player_visited_snapshots") and raw["player_visited_snapshots"] is Dictionary:
		_needs_legacy_visited_seed = false
		var vis_raw: Dictionary = raw["player_visited_snapshots"] as Dictionary
		for cid_v in vis_raw:
			var cid: String = String(cid_v)
			if not _city_id_set.has(cid) or not (vis_raw[cid_v] is Dictionary):
				continue
			var rec: Dictionary = vis_raw[cid_v] as Dictionary
			var g_in_map: Variant = rec.get("goods", {})
			if not (g_in_map is Dictionary):
				continue
			var g_out_map: Dictionary = {}
			for gid_v in (g_in_map as Dictionary):
				var gd_v: Variant = (g_in_map as Dictionary)[gid_v]
				if gd_v is Dictionary:
					var gd: Dictionary = gd_v as Dictionary
					g_out_map[String(gid_v)] = {
						"price_raw": int(gd.get("price_raw", NO_SAMPLE_SENTINEL)),
						"stock_raw": int(gd.get("stock_raw", 0)),
						"daily_cons_raw": int(gd.get("daily_cons_raw", 0)),
						"daily_prod_raw": int(gd.get("daily_prod_raw", 0)),
						"urgent_shortfall_raw": int(gd.get("urgent_shortfall_raw", 0)),
					}
			_player_visited_snapshots[cid] = {
				"observed_tick": int(rec.get("observed_tick", 0)),
				"goods": g_out_map,
			}
	else:
		_needs_legacy_visited_seed = true
	return {"ok": true}
