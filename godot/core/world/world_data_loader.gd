extends RefCounted
## 跨引擎世界資料檔嚴格載入器與解析器（1:1 移植 Python src/silver_sim/world_data.py L1–L3044）。
##
## 職責：
##  - 透過 RepoPaths ＋ StrictJson（allow_float = false）讀取倉庫根目錄 6 份真實 JSON：
##    economy_rules.json / goods.json / recipes.json / consumption.json / ships.json / world_map.json。
##  - 嚴格拒絕 JSON 裸浮點數、布林冒充數字或型別不符，將所有小數轉為約分 BigFrac。
##  - 無循環 preload：僅單向依賴數值核心、IO、Ledger、Settlement、Fleet、HarborLighterage、
##    Shipbuilding、TraderAdvisor 與 SeaChart；供 world_data_validator 與 world_builder 共用。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const TraderAdvisor = preload("res://core/shipping/trader_advisor.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const MarketShareEngine = preload("res://core/economy/market_share.gd")

const ERR_VALIDATION: String = "WorldDataValidationError"

## 階層與等級常數（用途：商品與工坊分級驗證；單位：級；來源：world_data.py L82-85 規格已定）。
const TIER_PRIMARY: int = 1
const TIER_SECONDARY: int = 2
const TIER_TERTIARY: int = 3
const VALID_TIERS: Array[int] = [TIER_PRIMARY, TIER_SECONDARY, TIER_TERTIARY]

## 預設專戶與縮放／特殊貨物常數（用途：可選欄位回退與軍械檢查；單位：無／小時／raw；來源：world_data.py L88-110 規格已定）。
const DEFAULT_DOCKYARD_ENTITY_ID: String = "world_dockyard"
const DEFAULT_LIGHTERAGE_ENTITY_ID: String = "world_lighterage"
const DEFAULT_HOURS_PER_DAY: int = 24
const DEFAULT_HULL_SCALE: int = 100
const CANNON_GOOD_ID: String = "cannons"

## 世界資料 6 份固定 JSON 檔名（用途：載入根目錄唯一真實資料源；單位：檔名；來源：world_data.py L3023-3028 規格已定）。
const FILE_ECONOMY_RULES: String = "economy_rules.json"
const FILE_GOODS: String = "goods.json"
const FILE_RECIPES: String = "recipes.json"
const FILE_CONSUMPTION: String = "consumption.json"
const FILE_SHIPS: String = "ships.json"
const FILE_WORLD_MAP: String = "world_map.json"
const DATA_FILE_NAMES: PackedStringArray = [
	FILE_ECONOMY_RULES, FILE_GOODS, FILE_RECIPES, FILE_CONSUMPTION, FILE_SHIPS, FILE_WORLD_MAP,
]

## 可選欄位預設佔位／規格定案常數（用途：JSON 省略可選欄位時之明確回退；單位：天／倍；來源：world_data.py 解析器規格已定）。
const DEF_ZERO_STR: String = "0"
const DEF_ONE_STR: String = "1.0"
const DEF_FRESHNESS_HORIZON_DAYS: int = 30
const DEF_FRESHNESS_MIN_CONF_STR: String = "0.70"
const DEF_DISPERSION_TOP_K: int = 3
const DEF_DISPERSION_MIN_RATIO_STR: String = "0.88"
const DEF_PREVENTIVE_LOW_STOCK_DAYS_STR: String = "15"
const DEF_PREVENTIVE_PRIORITY_MULT_STR: String = "1.5"
const DEF_DEPARTURE_PROJ_WEIGHT_STR: String = "0.75"
const DEF_DEPARTURE_HORIZON_DAYS: int = 7
const DEF_MACRO_SHORT_WINDOW_DAYS: int = 30
const DEF_MACRO_LONG_WINDOW_DAYS: int = 360
const DEF_MACRO_STALE_AGE_DAYS: int = 15
const DEF_HOUSING_MAX_NEW_PER_REVIEW: int = 1
const DEF_MIN_EXTERNAL_PORTS: int = 1
const DEF_DEFAULT_BUILD_DAYS: int = 0
const DEF_DEFAULT_CANNONS: int = 0
const DEF_STOP_LOSS_MAX_RELOC_TICKS: int = 120
const DEF_STOP_LOSS_SMALL_CARGO_STR: String = "0.15"

const DECIMAL_BASE_INT: int = 10
const ASCII_ZERO: int = 48
const ASCII_NINE: int = 57


# ================================================================ 嚴格解析小工具

static func _ok(val: Variant) -> Dictionary:
	return {"ok": true, "value": val}


static func _err(msg: String) -> Dictionary:
	return {"ok": false, "error": msg}


static func _type_name_of(v: Variant) -> String:
	return type_string(typeof(v))


static func _is_ascii_digits(s: String) -> bool:
	if s.is_empty():
		return false
	for i in range(s.length()):
		var c: int = s.unicode_at(i)
		if c < ASCII_ZERO or c > ASCII_NINE:
			return false
	return true


static func _parse_bigint_str(s: String) -> PackedInt64Array:
	Int128Math.clear_error()
	var bi: PackedInt64Array = BigInt.from_text(s)
	if Int128Math.last_error != "":
		return PackedInt64Array()
	return bi


## 將 JSON 字串或整數轉為精確約分 BigFrac；嚴禁浮點數與布林值。
static func parse_exact_fraction(value: Variant, field_name: String) -> Dictionary:
	if typeof(value) == TYPE_BOOL:
		return _err("%s: 不可使用布林值代替數值" % field_name)
	if typeof(value) == TYPE_FLOAT:
		return _err("%s: 禁止使用浮點數 %s，請改用精確字串" % [field_name, str(value)])
	if typeof(value) == TYPE_INT:
		return _ok(BigFrac.from_int(int(value)))
	if typeof(value) == TYPE_STRING:
		var stripped: String = String(value).strip_edges()
		if stripped.is_empty():
			return _err("%s: 數值字串不可為空" % field_name)
		var slash_pos: int = stripped.find("/")
		if slash_pos >= 0:
			var left: String = stripped.substr(0, slash_pos).strip_edges()
			var right: String = stripped.substr(slash_pos + 1).strip_edges()
			var neg: bool = false
			if left.begins_with("-"):
				neg = true
				left = left.substr(1)
			elif left.begins_with("+"):
				left = left.substr(1)
			if not _is_ascii_digits(left) or not _is_ascii_digits(right):
				return _err("%s: 無法解析為精確有理數 (%s)" % [field_name, String(value)])
			var num_bi: PackedInt64Array = _parse_bigint_str(("-" if neg else "") + left)
			var den_bi: PackedInt64Array = _parse_bigint_str(right)
			if num_bi.is_empty() or den_bi.is_empty() or BigInt.is_zero(den_bi):
				return _err("%s: 無法解析為精確有理數 (%s)" % [field_name, String(value)])
			return _ok(BigFrac.make(num_bi, den_bi))

		var body: String = stripped
		var is_neg: bool = false
		if body.begins_with("-"):
			is_neg = true
			body = body.substr(1)
		elif body.begins_with("+"):
			body = body.substr(1)
		var dot_pos: int = body.find(".")
		if dot_pos < 0:
			if not _is_ascii_digits(body):
				return _err("%s: 無法解析為精確有理數 (%s)" % [field_name, String(value)])
			var int_bi: PackedInt64Array = _parse_bigint_str(("-" if is_neg else "") + body)
			if int_bi.is_empty():
				return _err("%s: 無法解析為精確有理數 (%s)" % [field_name, String(value)])
			return _ok([int_bi, BigInt.from_int(1)])

		var int_part: String = body.substr(0, dot_pos)
		var frac_part: String = body.substr(dot_pos + 1)
		if int_part.is_empty() and frac_part.is_empty():
			return _err("%s: 無法解析為精確有理數 (%s)" % [field_name, String(value)])
		if (not int_part.is_empty() and not _is_ascii_digits(int_part)) or (not frac_part.is_empty() and not _is_ascii_digits(frac_part)):
			return _err("%s: 無法解析為精確有理數 (%s)" % [field_name, String(value)])
		var combined: String = (int_part if not int_part.is_empty() else "0") + frac_part
		var num_d: PackedInt64Array = _parse_bigint_str(("-" if is_neg else "") + combined)
		var den_str: String = "1" + "0".repeat(frac_part.length())
		var den_d: PackedInt64Array = _parse_bigint_str(den_str)
		if num_d.is_empty() or den_d.is_empty():
			return _err("%s: 無法解析為精確有理數 (%s)" % [field_name, String(value)])
		return _ok(BigFrac.make(num_d, den_d))
	return _err("%s: 預期字串或整數，實際為 %s" % [field_name, _type_name_of(value)])


## 嚴格解析整數，拒絕布林值與浮點數。
static func parse_strict_int(value: Variant, field_name: String) -> Dictionary:
	if typeof(value) == TYPE_BOOL or typeof(value) != TYPE_INT:
		return _err("%s: 預期整數，實際為 %s (%s)" % [field_name, _type_name_of(value), str(value)])
	return _ok(int(value))


## 嚴格解析布林值。
static func parse_strict_bool(value: Variant, field_name: String) -> Dictionary:
	if typeof(value) != TYPE_BOOL:
		return _err("%s: 預期布林值，實際為 %s (%s)" % [field_name, _type_name_of(value), str(value)])
	return _ok(bool(value))


static func _parse_tier_key_str(tier_str: Variant, err_prefix: String) -> Dictionary:
	if typeof(tier_str) != TYPE_STRING or String(tier_str).strip_edges().is_empty():
		return _err("%s key 須為層級字串" % err_prefix)
	var ts: String = String(tier_str)
	if ts.strip_edges() != ts or not ts.is_valid_int():
		return _err("%s 未知層級 %s" % [err_prefix, ts])
	return _ok(ts.to_int())


static func _require_str(mapping: Dictionary, key: String, context: String) -> Dictionary:
	var val: Variant = mapping.get(key, null)
	if typeof(val) != TYPE_STRING or String(val).strip_edges().is_empty():
		return _err("%s.%s: 須為非空字串" % [context, key])
	return _ok(String(val))


static func _require_optional_str(mapping: Dictionary, key: String, context: String) -> Dictionary:
	var val: Variant = mapping.get(key, null)
	if val == null:
		return _ok(null)
	if typeof(val) != TYPE_STRING:
		return _err("%s.%s: 須為字串或 null" % [context, key])
	return _ok(String(val))


static func _require_mapping(mapping: Dictionary, key: String, context: String) -> Dictionary:
	var val: Variant = mapping.get(key, null)
	if not (val is Dictionary):
		return _err("%s.%s: 須為 JSON 物件" % [context, key])
	return _ok(val)


static func _require_list(mapping: Dictionary, key: String, context: String) -> Dictionary:
	var val: Variant = mapping.get(key, null)
	if not (val is Array):
		return _err("%s.%s: 須為 JSON 陣列" % [context, key])
	return _ok(val)


static func _parse_resident_class(raw: String, context: String) -> Dictionary:
	var idx: int = Settlement.CLASS_VALUES.find(raw)
	if idx < 0:
		return _err("%s: 未知居民階層 '%s'" % [context, raw])
	return _ok(idx)


static func _parse_node_type(raw: String, context: String) -> Dictionary:
	if raw != SeaChart.NODE_PORT and raw != SeaChart.NODE_WAYPOINT and raw != SeaChart.NODE_CHOKEPOINT:
		return _err("%s: 未知海圖節點類型 '%s'" % [context, raw])
	return _ok(raw)


static func _load_json_object(abs_path: String, display_name: String) -> Dictionary:
	if abs_path.is_empty() or not FileAccess.file_exists(abs_path):
		return _err("找不到資料檔：%s" % display_name)
	var text: String = FileAccess.get_file_as_string(abs_path)
	var parsed: Dictionary = StrictJson.parse(text, false)
	if not parsed.get("ok", false):
		return _err("%s: %s" % [display_name, String(parsed["error"])])
	if not (parsed["value"] is Dictionary):
		return _err("%s: 頂層必須為 JSON 物件" % display_name)
	return _ok(parsed["value"])


# ================================================================ 子區段解析

static func _parse_land_rent_rules(raw_lr: Variant) -> Dictionary:
	if raw_lr == null:
		return _ok(null)
	if not (raw_lr is Dictionary):
		return _err("land_rent 須為 JSON 物件")
	var d: Dictionary = raw_lr
	var en_r: Dictionary = parse_strict_bool(d.get("enabled", false), "land_rent.enabled")
	if not en_r["ok"]:
		return en_r
	var rh_r: Dictionary = _require_mapping(d, "housing_daily_by_zone", "land_rent")
	if not rh_r["ok"]:
		return rh_r
	var housing_daily: Dictionary = {}
	for z_k in (rh_r["value"] as Dictionary):
		var z_str: String = String(z_k)
		if z_str.strip_edges().is_empty():
			return _err("land_rent.housing_daily_by_zone key 須為非空字串")
		var v_r: Dictionary = parse_exact_fraction((rh_r["value"] as Dictionary)[z_k], "land_rent.housing_daily_by_zone.%s" % z_str)
		if not v_r["ok"]:
			return v_r
		housing_daily[z_str] = v_r["value"]

	var rw_r: Dictionary = _require_mapping(d, "workshop_daily_by_tier", "land_rent")
	if not rw_r["ok"]:
		return rw_r
	var workshop_daily: Dictionary = {}
	for t_k in (rw_r["value"] as Dictionary):
		var tk_r: Dictionary = _parse_tier_key_str(t_k, "land_rent.workshop_daily_by_tier")
		if not tk_r["ok"]:
			return tk_r
		var t_num: int = int(tk_r["value"])
		var tv_r: Dictionary = parse_exact_fraction((rw_r["value"] as Dictionary)[t_k], "land_rent.workshop_daily_by_tier.%s" % String(t_k))
		if not tv_r["ok"]:
			return tv_r
		workshop_daily[t_num] = tv_r["value"]

	return _ok({
		"enabled": bool(en_r["value"]),
		"housing_daily_by_zone": housing_daily,
		"workshop_daily_by_tier": workshop_daily,
	})


static func _parse_auto_route_rules(raw_ar: Variant) -> Dictionary:
	if raw_ar == null:
		return _ok(null)
	if not (raw_ar is Dictionary):
		return _err("auto_route 須為 JSON 物件")
	var d: Dictionary = raw_ar
	var keys: PackedStringArray = [
		"smart_hold_buffer_pct",
		"smart_hold_min_stop_share_pct",
		"workshop_keep_safety_days",
		"workshop_unload_target_days",
		"transit_warehouse_default_target_qty",
		"market_demand_horizon_pad_days",
		"market_sell_max_consumption_days",
		"unexplored_port_fallback_demand_qty",
		"smart_hold_max_reserve_pct",
		"sell_hold_for_better_port_min_gain_bps",
		"sell_hold_lookahead_max_stops",
		"buy_min_profit_margin_bps",
	]
	var out: Dictionary = {}
	for k_s in keys:
		if not d.has(k_s):
			return _err("auto_route 缺少必填參數: %s" % k_s)
		var iv_r: Dictionary = parse_strict_int(d[k_s], "auto_route.%s" % k_s)
		if not iv_r["ok"]:
			return iv_r
		out[k_s] = int(iv_r["value"])
	if d.has("default_stalled_loops_stop_loss_threshold"):
		var sl_r: Dictionary = parse_strict_int(d["default_stalled_loops_stop_loss_threshold"], "auto_route.default_stalled_loops_stop_loss_threshold")
		if not sl_r["ok"]:
			return sl_r
		out["default_stalled_loops_stop_loss_threshold"] = int(sl_r["value"])
	return _ok(out)


static func _parse_trader_ai_perf_rules(raw_tp: Variant) -> Dictionary:
	if raw_tp == null:
		return _ok(null)
	if not (raw_tp is Dictionary):
		return _err("trader_ai_perf 須為 JSON 物件")
	var d: Dictionary = raw_tp
	var out: Dictionary = {}
	for bk in ["enabled", "enable_tick_intel_cache", "enable_fast_candidate_pruning"]:
		if not d.has(bk):
			return _err("trader_ai_perf 缺少必填參數: %s" % bk)
		var br: Dictionary = parse_strict_bool(d[bk], "trader_ai_perf.%s" % bk)
		if not br["ok"]:
			return br
		out[bk] = bool(br["value"])
	for ik in ["idle_replan_cooldown_hours", "advisor_replan_interval_days", "max_fleet_evals_per_tick"]:
		if not d.has(ik):
			return _err("trader_ai_perf 缺少必填參數: %s" % ik)
		var ir: Dictionary = parse_strict_int(d[ik], "trader_ai_perf.%s" % ik)
		if not ir["ok"]:
			return ir
		out[ik] = int(ir["value"])
	return _ok(out)


static func _parse_save_retention_rules(raw_sr: Variant) -> Dictionary:
	if raw_sr == null:
		return _ok(null)
	if not (raw_sr is Dictionary):
		return _err("save_retention 須為 JSON 物件")
	var d: Dictionary = raw_sr
	var out: Dictionary = {}
	for ik in ["ledger_retain_days", "city_expansion_max_events", "broker_macro_history_max_days"]:
		if not d.has(ik):
			return _err("save_retention 缺少必填參數: %s" % ik)
		var ir: Dictionary = parse_strict_int(d[ik], "save_retention.%s" % ik)
		if not ir["ok"]:
			return ir
		out[ik] = int(ir["value"])
	return _ok(out)


static func _parse_broker_intel_rules(raw_bi: Variant) -> Dictionary:
	if raw_bi == null:
		return _ok(null)
	if not (raw_bi is Dictionary):
		return _err("broker_intel 須為 JSON 物件")
	var d: Dictionary = raw_bi
	var out: Dictionary = {}
	for bk in [["enabled", null], ["seed_initial_world_snapshots", null], ["global_broadcast_buy_orders", null], ["enable_local_departure_chalkboard", false]]:
		var k: String = String(bk[0])
		var v: Variant = d.get(k, bk[1]) if bk[1] != null else d.get(k, null)
		var br: Dictionary = parse_strict_bool(v, "broker_intel.%s" % k)
		if not br["ok"]:
			return br
		out[k] = br["value"]
	for ik in [
		["reversion_horizon_days", null],
		["local_departure_horizon_days", DEF_DEPARTURE_HORIZON_DAYS],
		["macro_stats_short_window_days", DEF_MACRO_SHORT_WINDOW_DAYS],
		["macro_stats_long_window_days", DEF_MACRO_LONG_WINDOW_DAYS],
		["macro_stats_stale_age_days", DEF_MACRO_STALE_AGE_DAYS],
	]:
		var k: String = String(ik[0])
		var v: Variant = d.get(k, ik[1]) if ik[1] != null else d.get(k, null)
		var ir: Dictionary = parse_strict_int(v, "broker_intel.%s" % k)
		if not ir["ok"]:
			return ir
		out[k] = ir["value"]
	for fk in [["stale_specialty_target_days", null], ["stale_non_specialty_target_days", null], ["unknown_port_fallback_daily_demand", null], ["local_departure_projection_weight", DEF_DEPARTURE_PROJ_WEIGHT_STR]]:
		var k: String = String(fk[0])
		var v: Variant = d.get(k, fk[1]) if fk[1] != null else d.get(k, null)
		var fr: Dictionary = parse_exact_fraction(v, "broker_intel.%s" % k)
		if not fr["ok"]:
			return fr
		out[k] = fr["value"]
	return _ok(out)


static func _parse_archetype_fraction_map(raw_map: Variant, field_name: String) -> Dictionary:
	if not (raw_map is Dictionary):
		return _err("%s 須為 JSON 物件" % field_name)
	var d: Dictionary = raw_map
	for arch in TraderAdvisor.ALL_ARCHETYPES:
		if not d.has(arch):
			return _err("%s 須包含完整流派鍵" % field_name)
	for k in d:
		if TraderAdvisor.ALL_ARCHETYPES.find(String(k)) < 0:
			return _err("%s 須包含完整流派鍵" % field_name)
	var out: Dictionary = {}
	for arch in TraderAdvisor.ALL_ARCHETYPES:
		var fr: Dictionary = parse_exact_fraction(d.get(arch, null), "%s.%s" % [field_name, arch])
		if not fr["ok"]:
			return fr
		out[arch] = fr["value"]
	return _ok(out)


static func _parse_trader_advisor_rules(raw_ta: Variant) -> Dictionary:
	if raw_ta == null:
		return _ok(null)
	if not (raw_ta is Dictionary):
		return _err("trader_advisor 須為 JSON 物件")
	var d: Dictionary = raw_ta
	var out: Dictionary = {}
	for bk in [
		["enabled", null], ["enable_liner_loops", null], ["enable_archetypes", null],
		["enable_burn_memory", null], ["enable_staple_feeder_bonus", null],
		["enable_mandate_hysteresis", null], ["enable_liner_circuit_breaker", null],
		["prefer_shallow_draft_for_feeder", false],
	]:
		var k: String = String(bk[0])
		var v: Variant = d.get(k, bk[1]) if bk[1] != null else d.get(k, null)
		var br: Dictionary = parse_strict_bool(v, "trader_advisor.%s" % k)
		if not br["ok"]:
			return br
		out[k] = br["value"]
	for ik in [
		"review_interval_days", "emergency_replan_cooldown_days", "broken_loop_replan_delay_ticks",
		"broken_consecutive_unprofitable_legs", "roamer_exact_shortlist_size", "max_triangle_loops_per_anchor",
		"triangle_neighbor_pool_size", "triangle_min_complementary_legs", "max_focus_goods_per_mandate",
		"score_scale", "burn_memory_horizon_days",
	]:
		var ir: Dictionary = parse_strict_int(d.get(ik, null), "trader_advisor.%s" % ik)
		if not ir["ok"]:
			return ir
		out[ik] = ir["value"]
	for fk in [
		"mandate_switch_hysteresis_ratio", "staple_feeder_low_stock_days", "home_staple_deficit_stock_days",
		"home_staple_recovery_stock_days", "home_staple_self_rescue_bonus", "staple_feeder_bonus_multiplier",
		"liner_fleet_ratio", "burn_realization_threshold", "burn_initial_discount_ratio", "algebraic_dest_depth_days",
	]:
		var fr: Dictionary = parse_exact_fraction(d.get(fk, null), "trader_advisor.%s" % fk)
		if not fr["ok"]:
			return fr
		out[fk] = fr["value"]
	for mk in [
		"distance_exponent_by_archetype", "staple_score_multiplier_by_archetype",
		"trunk_specialty_multiplier_by_archetype", "urgent_shortage_multiplier_by_archetype",
	]:
		var mr: Dictionary = _parse_archetype_fraction_map(d.get(mk, null), "trader_advisor.%s" % mk)
		if not mr["ok"]:
			return mr
		out[mk] = mr["value"]
	return _ok(out)


static func _parse_fleet_expansion_rules(raw_fe: Variant) -> Dictionary:
	if raw_fe == null:
		return _ok(null)
	if not (raw_fe is Dictionary):
		return _err("trader_ai.fleet_expansion 須為 JSON 物件")
	var d: Dictionary = raw_fe
	var costs: Dictionary = {}
	var raw_costs: Variant = d.get("ship_purchase_cost_by_type", null)
	if raw_costs != null:
		if not (raw_costs is Dictionary):
			return _err("trader_ai.fleet_expansion.ship_purchase_cost_by_type 須為 JSON 物件")
		for st_v in (raw_costs as Dictionary):
			var st_id: String = String(st_v)
			if st_id.is_empty():
				return _err("trader_ai.fleet_expansion.ship_purchase_cost_by_type 鍵須為非空字串")
			var cr: Dictionary = parse_exact_fraction((raw_costs as Dictionary)[st_v], "trader_ai.fleet_expansion.ship_purchase_cost_by_type.%s" % st_id)
			if not cr["ok"]:
				return cr
			costs[st_id] = cr["value"]
	var out: Dictionary = {"ship_purchase_cost_by_type": costs}
	for bk in ["enabled", "require_retained_earnings_only", "require_positive_recent_operating_profit"]:
		var br: Dictionary = parse_strict_bool(d.get(bk, null), "trader_ai.fleet_expansion.%s" % bk)
		if not br["ok"]:
			return br
		out[bk] = br["value"]
	for ik in ["review_interval_days", "max_ships_per_fleet", "max_new_ships_per_trader_per_review", "min_trips_since_last_expansion"]:
		var ir: Dictionary = parse_strict_int(d.get(ik, null), "trader_ai.fleet_expansion.%s" % ik)
		if not ir["ok"]:
			return ir
		out[ik] = ir["value"]
	for fk in ["min_recent_trade_load_ratio", "cash_reserve_after_purchase", "working_capital_per_existing_ship"]:
		var fr: Dictionary = parse_exact_fraction(d.get(fk, null), "trader_ai.fleet_expansion.%s" % fk)
		if not fr["ok"]:
			return fr
		out[fk] = fr["value"]
	return _ok(out)


static func _parse_hull_wear_repair_rules(raw_hw: Variant) -> Dictionary:
	if raw_hw == null:
		return _ok(null)
	if not (raw_hw is Dictionary):
		return _err("hull_wear_repair 須為 JSON 物件")
	var d: Dictionary = raw_hw
	var out: Dictionary = {}
	for bk in ["enabled", "enable_consumable_materials", "allow_manual_negative_repair_overdraft"]:
		var br: Dictionary = parse_strict_bool(d.get(bk, null), "hull_wear_repair.%s" % bk)
		if not br["ok"]:
			return br
		out[bk] = br["value"]
	var hs_r: Dictionary = parse_strict_int(d.get("hull_scale", null), "hull_wear_repair.hull_scale")
	if not hs_r["ok"]:
		return hs_r
	out["hull_scale"] = hs_r["value"]
	for fk in [
		"natural_wear_floor_ratio", "yellow_zone_upper_ratio", "yellow_min_speed_ratio",
		"red_zone_mandatory_ratio", "routine_repair_threshold_ratio", "routine_repair_target_ratio",
		"emergency_repair_target_ratio", "full_repair_cost_ratio_of_ship_price",
		"red_zone_repair_hours_per_pct", "yellow_zone_repair_hours_per_pct", "green_zone_repair_hours_per_pct",
		"default_dockyard_price_multiplier", "default_dockyard_speed_multiplier",
		"default_city_revenue_share", "default_gov_revenue_share", "default_mars_revenue_share",
		"default_dockyard_revenue_share", "routine_repair_working_capital_per_fleet_ship",
	]:
		var fr: Dictionary = parse_exact_fraction(d.get(fk, null), "hull_wear_repair.%s" % fk)
		if not fr["ok"]:
			return fr
		out[fk] = fr["value"]
	return _ok(out)


static func _parse_shipbuilding_rules(raw_sb: Variant) -> Dictionary:
	if raw_sb == null:
		return _ok(null)
	if not (raw_sb is Dictionary):
		return _err("shipbuilding 須為 JSON 物件")
	var d: Dictionary = raw_sb
	var rt_r: Dictionary = _require_mapping(d, "shipyard_tiers", "shipbuilding")
	if not rt_r["ok"]:
		return rt_r
	var raw_tiers: Dictionary = rt_r["value"]
	var tiers: Dictionary = {}
	for t_str in Shipbuilding.TIER_VALUES:
		var t_raw: Variant = raw_tiers.get(t_str, null)
		if not (t_raw is Dictionary):
			return _err("shipbuilding.shipyard_tiers.%s 須為 JSON 物件" % t_str)
		var max_r: Dictionary = parse_strict_int((t_raw as Dictionary).get("max_active_orders", null), "shipbuilding.shipyard_tiers.%s.max_active_orders" % t_str)
		if not max_r["ok"]:
			return max_r
		var slp_r: Dictionary = parse_strict_int((t_raw as Dictionary).get("slipways", null), "shipbuilding.shipyard_tiers.%s.slipways" % t_str)
		if not slp_r["ok"]:
			return slp_r
		tiers[t_str] = {"max_active_orders": int(max_r["value"]), "slipways": int(slp_r["value"])}

	var sh_t_r: Dictionary = _require_str(d, "default_shallow_shipyard_tier", "shipbuilding")
	if not sh_t_r["ok"]:
		return sh_t_r
	if Shipbuilding.TIER_VALUES.find(String(sh_t_r["value"])) < 0:
		return _err("shipbuilding.default_shallow_shipyard_tier: 未知船廠等級 '%s'" % String(sh_t_r["value"]))
	var dp_t_r: Dictionary = _require_str(d, "default_deep_shipyard_tier", "shipbuilding")
	if not dp_t_r["ok"]:
		return dp_t_r
	if Shipbuilding.TIER_VALUES.find(String(dp_t_r["value"])) < 0:
		return _err("shipbuilding.default_deep_shipyard_tier: 未知船廠等級 '%s'" % String(dp_t_r["value"]))

	var out: Dictionary = {
		"shipyard_tiers": tiers,
		"default_shallow_shipyard_tier": String(sh_t_r["value"]),
		"default_deep_shipyard_tier": String(dp_t_r["value"]),
	}
	for bk in ["enabled", "enforce_warship_origin_region", "enforce_trade_ship_origin_region"]:
		var br: Dictionary = parse_strict_bool(d.get(bk, null), "shipbuilding.%s" % bk)
		if not br["ok"]:
			return br
		out[bk] = br["value"]
	for ik in [
		"buy_order_escalation_grace_days", "buy_order_escalation_step_days", "buy_order_priority_rank",
		"max_concurrent_orders_per_trader", "max_concurrent_orders_per_fleet",
		"order_seek_redirect_days", "pickup_overdue_redirect_days", "long_gather_warning_days",
	]:
		var ir: Dictionary = parse_strict_int(d.get(ik, null), "shipbuilding.%s" % ik)
		if not ir["ok"]:
			return ir
		out[ik] = ir["value"]
	for fk in [
		"unactivated_material_cost_multiplier", "city_safety_reserve_days", "buy_order_price_multiplier",
		"buy_order_market_premium_multiplier", "buy_order_escalation_step_increment", "buy_order_max_price_multiplier",
	]:
		var fr: Dictionary = parse_exact_fraction(d.get(fk, null), "shipbuilding.%s" % fk)
		if not fr["ok"]:
			return fr
		out[fk] = fr["value"]
	return _ok(out)


static func _parse_harbor_lighterage_rules(raw_hl: Variant) -> Dictionary:
	if raw_hl == null:
		return _ok(null)
	if not (raw_hl is Dictionary):
		return _err("harbor_lighterage 須為 JSON 物件")
	var d: Dictionary = raw_hl
	var en_r: Dictionary = parse_strict_bool(d.get("enabled", null), "harbor_lighterage.enabled")
	if not en_r["ok"]:
		return en_r
	var st_r: Dictionary = parse_strict_int(d.get("extra_stay_ticks", null), "harbor_lighterage.extra_stay_ticks")
	if not st_r["ok"]:
		return st_r
	var out: Dictionary = {"enabled": en_r["value"], "extra_stay_ticks": st_r["value"]}
	for fk in [
		"fee_per_deep_cargo_capacity", "default_lighterage_revenue_share",
		"default_city_revenue_share", "default_gov_revenue_share", "default_mars_revenue_share",
	]:
		var fr: Dictionary = parse_exact_fraction(d.get(fk, null), "harbor_lighterage.%s" % fk)
		if not fr["ok"]:
			return fr
		out[fk] = fr["value"]
	return _ok(out)


static func _parse_city_expansion_rules(raw_ce: Dictionary) -> Dictionary:
	var rz_r: Dictionary = _require_mapping(raw_ce, "housing_zone_scores", "economy_rules.city_expansion")
	if not rz_r["ok"]:
		return rz_r
	var zone_scores: Dictionary = {}
	for zk in (rz_r["value"] as Dictionary):
		if String(zk).strip_edges().is_empty():
			return _err("economy_rules.city_expansion.housing_zone_scores key 須為非空字串")
		var ir: Dictionary = parse_strict_int((rz_r["value"] as Dictionary)[zk], "city_expansion.housing_zone_scores.%s" % String(zk))
		if not ir["ok"]:
			return ir
		zone_scores[String(zk)] = int(ir["value"])

	var rvr_r: Dictionary = _require_mapping(raw_ce, "housing_zone_vacant_ratios", "economy_rules.city_expansion")
	if not rvr_r["ok"]:
		return rvr_r
	var zone_ratios: Dictionary = {}
	for rk in (rvr_r["value"] as Dictionary):
		if String(rk).strip_edges().is_empty():
			return _err("economy_rules.city_expansion.housing_zone_vacant_ratios key 須為非空字串")
		var fr: Dictionary = parse_exact_fraction((rvr_r["value"] as Dictionary)[rk], "city_expansion.housing_zone_vacant_ratios.%s" % String(rk))
		if not fr["ok"]:
			return fr
		zone_ratios[String(rk)] = fr["value"]

	var rhm_r: Dictionary = _require_mapping(raw_ce, "housing_build_materials", "economy_rules.city_expansion")
	if not rhm_r["ok"]:
		return rhm_r
	var h_mats: Dictionary = {}
	for gid in (rhm_r["value"] as Dictionary):
		if String(gid).strip_edges().is_empty():
			return _err("economy_rules.city_expansion.housing_build_materials key 須為非空字串")
		var fr: Dictionary = parse_exact_fraction((rhm_r["value"] as Dictionary)[gid], "city_expansion.housing_build_materials.%s" % String(gid))
		if not fr["ok"]:
			return fr
		h_mats[String(gid)] = fr["value"]

	var rwt_r: Dictionary = _require_mapping(raw_ce, "workshop_build_materials_by_tier", "economy_rules.city_expansion")
	if not rwt_r["ok"]:
		return rwt_r
	var ws_mats_by_tier: Dictionary = {}
	for t_str in (rwt_r["value"] as Dictionary):
		var tk_r: Dictionary = _parse_tier_key_str(t_str, "economy_rules.city_expansion.workshop_build_materials_by_tier")
		if not tk_r["ok"]:
			return tk_r
		var t_num: int = int(tk_r["value"])
		var mats_obj: Variant = (rwt_r["value"] as Dictionary)[t_str]
		if not (mats_obj is Dictionary):
			return _err("economy_rules.city_expansion.workshop_build_materials_by_tier.%s: 須為 JSON 物件" % String(t_str))
		var t_mats: Dictionary = {}
		for gid in (mats_obj as Dictionary):
			if String(gid).strip_edges().is_empty():
				return _err("city_expansion.workshop_build_materials_by_tier.%s key 須為非空字串" % String(t_str))
			var fr: Dictionary = parse_exact_fraction((mats_obj as Dictionary)[gid], "city_expansion.workshop_build_materials_by_tier.%s.%s" % [String(t_str), String(gid)])
			if not fr["ok"]:
				return fr
			t_mats[String(gid)] = fr["value"]
		ws_mats_by_tier[t_num] = t_mats

	var ce_out: Dictionary = {
		"housing_zone_scores": zone_scores,
		"housing_zone_vacant_ratios": zone_ratios,
		"housing_build_materials": h_mats,
		"workshop_build_materials_by_tier": ws_mats_by_tier,
	}
	for bk in [
		["enabled", null],
		["city_wallet_gate_enabled", null],
		["separate_city_treasury_enabled", false],
		["workshop_cash_distress_stop_loss_enabled", true],
		["lord_allow_higher_tier_workshops", true],
		["excess_market_direct_buy_enabled", false],
		["band4_glut_throttle_enabled", false],
	]:
		var k: String = String(bk[0])
		var v: Variant = raw_ce.get(k, bk[1]) if bk[1] != null else raw_ce.get(k, null)
		var br: Dictionary = parse_strict_bool(v, "city_expansion.%s" % k)
		if not br["ok"]:
			return br
		ce_out[k] = br["value"]

	var wcb_r: Dictionary = parse_strict_int(raw_ce.get("workshop_chronic_loss_bypass_glut_days", 14), "city_expansion.workshop_chronic_loss_bypass_glut_days")
	if not wcb_r["ok"]:
		return wcb_r
	ce_out["workshop_chronic_loss_bypass_glut_days"] = wcb_r["value"]

	if raw_ce.has("lord_fallback_housing_occupancy_ratio") and raw_ce["lord_fallback_housing_occupancy_ratio"] != null:
		var lf_r: Dictionary = parse_exact_fraction(raw_ce["lord_fallback_housing_occupancy_ratio"], "city_expansion.lord_fallback_housing_occupancy_ratio")
		if not lf_r["ok"]:
			return lf_r
		ce_out["lord_fallback_housing_occupancy_ratio"] = lf_r["value"]
	else:
		ce_out["lord_fallback_housing_occupancy_ratio"] = null

	var sev_grace_def: Variant = raw_ce.get("workshop_post_start_grace_days", null)
	for ik in [
		["decision_interval_days", null], ["housing_standard_beds", null], ["housing_lookahead_days", null],
		["housing_max_new_per_review", DEF_HOUSING_MAX_NEW_PER_REVIEW], ["housing_buy_order_priority_rank", null],
		["workshop_buy_order_priority_rank", null], ["housing_build_days", null], ["workshop_build_days", null],
		["workshop_expansion_cooldown_days", null], ["workshop_hot_expansion_cooldown_days", null],
		["signal_window_days", null], ["startup_zero_to_one_warmup_days", null], ["intel_max_age_days", null],
		["upgrade_base_lookahead_days", null], ["upgrade_base_min_people", null], ["workshop_post_start_grace_days", null],
		["workshop_severe_post_start_grace_days", sev_grace_def], ["workshop_mothball_cooldown_days", null],
		["loss_window_days", null], ["loss_days_trigger", null], ["severe_loss_days_trigger", null],
		["workshop_reopen_cooldown_days", null], ["workshop_t1_emergency_reopen_cooldown_days", null],
		["ping_pong_window_days", null], ["min_external_consumer_ports", DEF_MIN_EXTERNAL_PORTS],
		["min_external_producer_ports", DEF_MIN_EXTERNAL_PORTS],
		["band4_glut_throttle_trigger_stock_days", 60],
		["band4_glut_throttle_recover_stock_days", 35],
		["band4_glut_throttle_zero_consume_daily_output_mult", 60],
		["band4_glut_throttle_output_rate_bps", 5000],
	]:
		var k: String = String(ik[0])
		var v: Variant = raw_ce.get(k, ik[1]) if ik[1] != null else raw_ce.get(k, null)
		var ir: Dictionary = parse_strict_int(v, "city_expansion.%s" % k)
		if not ir["ok"]:
			return ir
		ce_out[k] = ir["value"]

	for fk in [
		["initial_city_cash", DEF_ZERO_STR], ["city_wallet_safety_reserve", DEF_ZERO_STR],
		["housing_occupancy_trigger_ratio", null], ["housing_min_actual_occupancy_ratio", DEF_ZERO_STR],
		["city_safety_reserve_days", null], ["player_safety_reserve_days", null],
		["buy_order_price_multiplier", null], ["buy_order_market_premium_multiplier", DEF_ZERO_STR],
		["construction_cash_cost_ratio_of_materials", null], ["workshop_capacity_band_step", null],
		["existing_workshop_min_occupancy_ratio", null], ["high_price_ratio_of_base", null],
		["hot_shortage_price_ratio_of_base", null], ["local_shortage_band_day_ratio", null],
		["local_tight_stock_days", null], ["export_local_max_stock_days", null],
		["external_shortage_port_ratio", null], ["external_producer_glut_port_ratio", null],
		["external_priority_bonus_weight", null], ["min_expansion_margin_ratio", null],
		["severe_loss_margin_threshold", null], ["mothball_extreme_glut_stock_days", null],
		["reopen_min_input_buffer_days", null], ["reopen_local_max_stock_days", null],
		["reopen_export_max_stock_days", null],
		["excess_market_direct_buy_max_base_ratio", DEF_ONE_STR],
	]:
		var k: String = String(fk[0])
		var v: Variant = raw_ce.get(k, fk[1]) if fk[1] != null else raw_ce.get(k, null)
		var fr: Dictionary = parse_exact_fraction(v, "city_expansion.%s" % k)
		if not fr["ok"]:
			return fr
		ce_out[k] = fr["value"]

	var hcr_raw: Variant = raw_ce.get("housing_construction_cash_cost_ratio_of_materials", null)
	if hcr_raw == null:
		ce_out["housing_construction_cash_cost_ratio_of_materials"] = null
	else:
		var hcr_r: Dictionary = parse_exact_fraction(hcr_raw, "city_expansion.housing_construction_cash_cost_ratio_of_materials")
		if not hcr_r["ok"]:
			return hcr_r
		ce_out["housing_construction_cash_cost_ratio_of_materials"] = hcr_r["value"]

	var wscr_raw: Variant = raw_ce.get("workshop_construction_cash_cost_ratio_of_materials_by_tier", null)
	if wscr_raw == null:
		ce_out["workshop_construction_cash_cost_ratio_of_materials_by_tier"] = null
	else:
		if not (wscr_raw is Dictionary):
			return _err("economy_rules.city_expansion.workshop_construction_cash_cost_ratio_of_materials_by_tier: 須為 JSON 物件")
		var wscr_out: Dictionary = {}
		for t_str in (wscr_raw as Dictionary):
			var tk_r2: Dictionary = _parse_tier_key_str(t_str, "economy_rules.city_expansion.workshop_construction_cash_cost_ratio_of_materials_by_tier")
			if not tk_r2["ok"]:
				return tk_r2
			var t_num2: int = int(tk_r2["value"])
			var rv: Dictionary = parse_exact_fraction(
				(wscr_raw as Dictionary)[t_str],
				"city_expansion.workshop_construction_cash_cost_ratio_of_materials_by_tier.%s" % String(t_str)
			)
			if not rv["ok"]:
				return rv
			wscr_out[t_num2] = rv["value"]
		ce_out["workshop_construction_cash_cost_ratio_of_materials_by_tier"] = wscr_out

	var exempt_goods: Array = []
	var exempt_raw: Variant = raw_ce.get("band4_glut_exempt_goods", null)
	if exempt_raw != null:
		if not (exempt_raw is Array):
			return _err("city_expansion.band4_glut_exempt_goods: 須為字串陣列")
		for e_idx in range((exempt_raw as Array).size()):
			var eg_v: Variant = (exempt_raw as Array)[e_idx]
			if typeof(eg_v) != TYPE_STRING or String(eg_v).is_empty():
				return _err("city_expansion.band4_glut_exempt_goods[%d]: 須為非空字串" % e_idx)
			exempt_goods.append(String(eg_v))
	ce_out["band4_glut_exempt_goods"] = exempt_goods

	var pf_en_r: Dictionary = parse_strict_bool(raw_ce.get("price_floor_stop_bleed_enabled", false), "city_expansion.price_floor_stop_bleed_enabled")
	if not pf_en_r["ok"]:
		return pf_en_r
	ce_out["price_floor_stop_bleed_enabled"] = bool(pf_en_r["value"])

	var pf_ratio_r: Dictionary = parse_exact_fraction(raw_ce.get("price_floor_stop_bleed_ratio_of_base", "0.35"), "city_expansion.price_floor_stop_bleed_ratio_of_base")
	if not pf_ratio_r["ok"]:
		return pf_ratio_r
	ce_out["price_floor_stop_bleed_ratio_of_base"] = pf_ratio_r["value"]

	var pf_days_r: Dictionary = parse_strict_int(raw_ce.get("price_floor_stop_bleed_days_trigger", 10), "city_expansion.price_floor_stop_bleed_days_trigger")
	if not pf_days_r["ok"]:
		return pf_days_r
	ce_out["price_floor_stop_bleed_days_trigger"] = int(pf_days_r["value"])

	var pf_min_sd_r: Dictionary = parse_exact_fraction(raw_ce.get("price_floor_stop_bleed_min_stock_days", "25"), "city_expansion.price_floor_stop_bleed_min_stock_days")
	if not pf_min_sd_r["ok"]:
		return pf_min_sd_r
	ce_out["price_floor_stop_bleed_min_stock_days"] = pf_min_sd_r["value"]

	var pf_grace_r: Dictionary = parse_strict_int(raw_ce.get("price_floor_stop_bleed_grace_days", 14), "city_expansion.price_floor_stop_bleed_grace_days")
	if not pf_grace_r["ok"]:
		return pf_grace_r
	ce_out["price_floor_stop_bleed_grace_days"] = int(pf_grace_r["value"])

	var pf_cd_r: Dictionary = parse_strict_int(raw_ce.get("price_floor_stop_bleed_cooldown_days", 14), "city_expansion.price_floor_stop_bleed_cooldown_days")
	if not pf_cd_r["ok"]:
		return pf_cd_r
	ce_out["price_floor_stop_bleed_cooldown_days"] = int(pf_cd_r["value"])

	var pf_reopen_r: Dictionary = parse_exact_fraction(raw_ce.get("price_floor_reopen_min_price_ratio_of_base", "0.55"), "city_expansion.price_floor_reopen_min_price_ratio_of_base")
	if not pf_reopen_r["ok"]:
		return pf_reopen_r
	ce_out["price_floor_reopen_min_price_ratio_of_base"] = pf_reopen_r["value"]

	var wr_en_r: Dictionary = parse_strict_bool(raw_ce.get("workshop_rebuild_enabled", true), "city_expansion.workshop_rebuild_enabled")
	if not wr_en_r["ok"]:
		return wr_en_r
	ce_out["workshop_rebuild_enabled"] = bool(wr_en_r["value"])

	var wr_cash_r: Dictionary = parse_exact_fraction(raw_ce.get("workshop_rebuild_cash_cost_multiplier", "1.00"), "city_expansion.workshop_rebuild_cash_cost_multiplier")
	if not wr_cash_r["ok"]:
		return wr_cash_r
	ce_out["workshop_rebuild_cash_cost_multiplier"] = wr_cash_r["value"]

	var wr_cd_r: Dictionary = parse_strict_int(raw_ce.get("workshop_rebuild_cooldown_days", 90), "city_expansion.workshop_rebuild_cooldown_days")
	if not wr_cd_r["ok"]:
		return wr_cd_r
	ce_out["workshop_rebuild_cooldown_days"] = int(wr_cd_r["value"])

	var wr_lw_r: Dictionary = parse_strict_int(raw_ce.get("workshop_rebuild_loss_window_days", 30), "city_expansion.workshop_rebuild_loss_window_days")
	if not wr_lw_r["ok"]:
		return wr_lw_r
	ce_out["workshop_rebuild_loss_window_days"] = int(wr_lw_r["value"])

	var wr_buf_r: Dictionary = parse_exact_fraction(raw_ce.get("workshop_rebuild_ai_material_buffer_multiplier", "2.00"), "city_expansion.workshop_rebuild_ai_material_buffer_multiplier")
	if not wr_buf_r["ok"]:
		return wr_buf_r
	ce_out["workshop_rebuild_ai_material_buffer_multiplier"] = wr_buf_r["value"]

	var mw_r: Dictionary = parse_strict_int(raw_ce.get("max_workshops_per_city", 38), "city_expansion.max_workshops_per_city")
	if not mw_r["ok"]:
		return mw_r
	ce_out["max_workshops_per_city"] = int(mw_r["value"])

	return _ok(ce_out)


# ================================================================ 六大檔案頂層解析

static func parse_rules(raw: Dictionary) -> Dictionary:
	var sv_r: Dictionary = _require_str(raw, "schema_version", "economy_rules")
	if not sv_r["ok"]:
		return sv_r
	var sections: Dictionary = {}
	for sk in ["precision", "time", "tax", "pricing", "labor_and_housing", "satisfaction", "population_flow", "trader_ai", "shipping", "workshop_standards", "city_expansion"]:
		var sr: Dictionary = _require_mapping(raw, sk, "economy_rules")
		if not sr["ok"]:
			return sr
		sections[sk] = sr["value"]

	var precision: Dictionary = sections["precision"]
	var time_sec: Dictionary = sections["time"]
	var tax: Dictionary = sections["tax"]
	var pricing: Dictionary = sections["pricing"]
	var labor: Dictionary = sections["labor_and_housing"]
	var sat: Dictionary = sections["satisfaction"]
	var pop_flow: Dictionary = sections["population_flow"]
	var trader: Dictionary = sections["trader_ai"]
	var shipping: Dictionary = sections["shipping"]
	var ws_std: Dictionary = sections["workshop_standards"]

	var raw_ws_max_r: Dictionary = _require_mapping(ws_std, "max_workers_by_tier", "economy_rules.workshop_standards")
	if not raw_ws_max_r["ok"]:
		return raw_ws_max_r
	var ws_max_by_tier: Dictionary = {}
	for t_str in (raw_ws_max_r["value"] as Dictionary):
		var tk_r: Dictionary = _parse_tier_key_str(t_str, "economy_rules.workshop_standards.max_workers_by_tier")
		if not tk_r["ok"]:
			return tk_r
		var ir: Dictionary = parse_strict_int((raw_ws_max_r["value"] as Dictionary)[t_str], "workshop_standards.max_workers_by_tier.%s" % String(t_str))
		if not ir["ok"]:
			return ir
		ws_max_by_tier[int(tk_r["value"])] = int(ir["value"])

	var wages_r: Dictionary = _require_mapping(labor, "wages_by_class", "economy_rules.labor_and_housing")
	if not wages_r["ok"]:
		return wages_r
	var wages: Dictionary = {}
	for cls_str in (wages_r["value"] as Dictionary):
		var cr: Dictionary = _parse_resident_class(String(cls_str), "economy_rules.labor_and_housing.wages_by_class")
		if not cr["ok"]:
			return cr
		var fr: Dictionary = parse_exact_fraction((wages_r["value"] as Dictionary)[cls_str], "wages_by_class.%s" % String(cls_str))
		if not fr["ok"]:
			return fr
		wages[int(cr["value"])] = fr["value"]

	var rents_r: Dictionary = _require_mapping(labor, "rents_by_class", "economy_rules.labor_and_housing")
	if not rents_r["ok"]:
		return rents_r
	var rents: Dictionary = {}
	for cls_str in (rents_r["value"] as Dictionary):
		var cr: Dictionary = _parse_resident_class(String(cls_str), "economy_rules.labor_and_housing.rents_by_class")
		if not cr["ok"]:
			return cr
		var fr: Dictionary = parse_exact_fraction((rents_r["value"] as Dictionary)[cls_str], "rents_by_class.%s" % String(cls_str))
		if not fr["ok"]:
			return fr
		rents[int(cr["value"])] = fr["value"]

	var ce_r: Dictionary = _parse_city_expansion_rules(sections["city_expansion"])
	if not ce_r["ok"]:
		return ce_r
	var fe_r: Dictionary = _parse_fleet_expansion_rules(trader.get("fleet_expansion", null))
	if not fe_r["ok"]:
		return fe_r
	var bi_r: Dictionary = _parse_broker_intel_rules(raw.get("broker_intel", null))
	if not bi_r["ok"]:
		return bi_r
	var ta_r: Dictionary = _parse_trader_advisor_rules(raw.get("trader_advisor", null))
	if not ta_r["ok"]:
		return ta_r
	var hw_r: Dictionary = _parse_hull_wear_repair_rules(raw.get("hull_wear_repair", null))
	if not hw_r["ok"]:
		return hw_r
	var hl_r: Dictionary = _parse_harbor_lighterage_rules(raw.get("harbor_lighterage", null))
	if not hl_r["ok"]:
		return hl_r
	var sb_r: Dictionary = _parse_shipbuilding_rules(raw.get("shipbuilding", null))
	if not sb_r["ok"]:
		return sb_r
	var lr_r: Dictionary = _parse_land_rent_rules(raw.get("land_rent", null))
	if not lr_r["ok"]:
		return lr_r
	var ar_r: Dictionary = _parse_auto_route_rules(raw.get("auto_route", null))
	if not ar_r["ok"]:
		return ar_r
	var tp_r: Dictionary = _parse_trader_ai_perf_rules(raw.get("trader_ai_perf", null))
	if not tp_r["ok"]:
		return tp_r
	var sr_r: Dictionary = _parse_save_retention_rules(raw.get("save_retention", null))
	if not sr_r["ok"]:
		return sr_r

	var mst_parsed: Variant = null
	if raw.get("market_share_titles", null) != null:
		var mst_r: Dictionary = MarketShareEngine.parse_config(raw.get("market_share_titles", null))
		if not mst_r["ok"]:
			return mst_r
		mst_parsed = mst_r["config"]

	var os_raw_v: Variant = raw.get("official_staple_service", null)
	if os_raw_v != null:
		if not (os_raw_v is Dictionary):
			return _err("rules.official_staple_service 須為 JSON 物件")
		var os_d: Dictionary = os_raw_v as Dictionary
		for os_fk in [
			"commercial_emergency_stock_days",
			"commercial_emergency_target_stock_days",
			"commercial_origin_min_reserve_days",
		]:
			if os_d.has(os_fk):
				var os_fr: Dictionary = parse_exact_fraction(os_d[os_fk], "rules.official_staple_service.%s" % os_fk)
				if not os_fr["ok"]:
					return os_fr
		if os_d.has("commercial_route_cooldown_ticks"):
			var os_ir: Dictionary = parse_strict_int(os_d["commercial_route_cooldown_ticks"], "rules.official_staple_service.commercial_route_cooldown_ticks")
			if not os_ir["ok"]:
				return os_ir

	var er_raw_v: Variant = raw.get("emergency_relief", null)
	if er_raw_v != null:
		if not (er_raw_v is Dictionary):
			return _err("rules.emergency_relief 須為 JSON 物件")
		var er_d: Dictionary = er_raw_v as Dictionary
		if er_d.has("enabled") and typeof(er_d["enabled"]) != TYPE_BOOL:
			return _err("rules.emergency_relief.enabled 須為布林值")
		for er_fk in ["low_cash_threshold_taels", "relief_stipend_taels"]:
			if er_d.has(er_fk):
				var er_fr: Dictionary = parse_exact_fraction(er_d[er_fk], "rules.emergency_relief.%s" % er_fk)
				if not er_fr["ok"]:
					return er_fr
		for er_ik in [
			"cooldown_days",
			"max_grants_per_player",
			"standing_floor_points",
			"permit_relief_standing_grant_points",
			"permit_relief_cooldown_days",
			"max_permit_grants_per_circle",
		]:
			if er_d.has(er_ik):
				var er_ir: Dictionary = parse_strict_int(er_d[er_ik], "rules.emergency_relief.%s" % er_ik)
				if not er_ir["ok"]:
					return er_ir

	var out: Dictionary = {
		"schema_version": sv_r["value"],
		"wages_by_class": wages,
		"rents_by_class": rents,
		"city_expansion": ce_r["value"],
		"standard_workshop_max_workers_by_tier": ws_max_by_tier,
		"trader_fleet_expansion": fe_r["value"],
		"broker_intel": bi_r["value"],
		"trader_advisor": ta_r["value"],
		"hull_wear_repair": hw_r["value"],
		"harbor_lighterage": hl_r["value"],
		"shipbuilding": sb_r["value"],
		"land_rent": lr_r["value"],
		"auto_route": ar_r["value"],
		"trader_ai_perf": tp_r["value"],
		"save_retention": sr_r["value"],
		"market_share_titles": mst_parsed,
		"maritime_network_raw": raw.get("maritime_network", null),
		"polity_governance_raw": raw.get("polity_governance", null),
		"official_procurement_raw": raw.get("official_procurement", null),
		"port_projects_raw": raw.get("port_projects", null),
		"tavern_raw": raw.get("tavern", null),
		"naval_combat_raw": raw.get("naval_combat", null),
		"pirate_director_raw": raw.get("pirate_director", null),
		"official_staple_service_raw": raw.get("official_staple_service", null),
		"rival_tycoon_raw": raw.get("rival_tycoon", null),
		"property_acquisition_raw": raw.get("property_acquisition", null),
		"emergency_relief_raw": er_raw_v,
		"warehouse_keeper_raw": raw.get("warehouse_keeper", null),
		"steward_comms_raw": raw.get("steward_comms", null),
	}

	var wk_cap_raw: Variant = raw.get("warehouse_keeper", null)
	if wk_cap_raw is Dictionary:
		var wk_cap_r: Dictionary = parse_strict_int((wk_cap_raw as Dictionary).get("default_max_stock_cap", 0), "warehouse_keeper.default_max_stock_cap")
		if not wk_cap_r["ok"]:
			return wk_cap_r
		out["warehouse_keeper_default_max_stock_cap"] = int(wk_cap_r["value"])
	else:
		out["warehouse_keeper_default_max_stock_cap"] = 0

	var sc_raw: Variant = raw.get("steward_comms", null)
	if sc_raw is Dictionary:
		var sc_arch_r: Dictionary = parse_strict_int((sc_raw as Dictionary).get("normal_message_auto_archive_days", 15), "steward_comms.normal_message_auto_archive_days")
		if not sc_arch_r["ok"]:
			return sc_arch_r
		out["steward_normal_message_auto_archive_days"] = int(sc_arch_r["value"])
	else:
		out["steward_normal_message_auto_archive_days"] = 15

	var up_rates_raw: Variant = pop_flow.get("upgrade_rates_by_class", {})
	var up_rates_d: Dictionary = up_rates_raw as Dictionary if up_rates_raw is Dictionary else {}
	for ur_pair in [
		["upgrade_rate_poor_to_middle", "poor", "0.008"],
		["upgrade_rate_middle_to_elite", "middle", "0.004"],
		["upgrade_rate_elite_to_rich", "elite", "0.003"],
	]:
		var ur_r: Dictionary = parse_exact_fraction(up_rates_d.get(ur_pair[1], ur_pair[2]), "population_flow.upgrade_rates_by_class.%s" % ur_pair[1])
		if not ur_r["ok"]:
			return ur_r
		out[ur_pair[0]] = ur_r["value"]

	var zps_raw: Variant = time_sec.get("zero_port_stay_without_cargo", false)
	if typeof(zps_raw) != TYPE_BOOL:
		return {"ok": false, "error": "time.zero_port_stay_without_cargo 須為布林值"}
	out["zero_port_stay_without_cargo"] = bool(zps_raw)

	var int_specs: Array = [
		["money_scale", precision, "money_scale", "precision.money_scale", null],
		["qty_scale", precision, "qty_scale", "precision.qty_scale", null],
		["ticks_per_day", time_sec, "ticks_per_day", "time.ticks_per_day", null],
		["port_min_stay_ticks", time_sec, "port_min_stay_ticks", "time.port_min_stay_ticks", null],
		["min_voyage_ticks", time_sec, "min_voyage_ticks", "time.min_voyage_ticks", null],
		["labor_per_employable_resident", labor, "labor_per_employable_resident", "labor_and_housing.labor_per_employable_resident", null],
		["unemployed_poor_migration_threshold", pop_flow, "unemployed_poor_migration_threshold", "population_flow.unemployed_poor_migration_threshold", null],
		["trader_idle_recheck_ticks", trader, "idle_recheck_ticks", "trader_ai.idle_recheck_ticks", null],
		["trader_max_cargo_hops", trader, "max_cargo_hops", "trader_ai.max_cargo_hops", null],
		["trader_max_cargo_hold_ticks", trader, "max_cargo_hold_ticks", "trader_ai.max_cargo_hold_ticks", null],
		["trader_initial_stagger_max_ticks", trader, "initial_stagger_max_ticks", "trader_ai.initial_stagger_max_ticks", null],
		["trader_initial_stagger_seed", trader, "initial_stagger_seed", "trader_ai.initial_stagger_seed", null],
		["trader_startup_capital_min_whole", trader, "startup_capital_min_whole", "trader_ai.startup_capital_min_whole", null],
		["trader_startup_capital_round_step_whole", trader, "startup_capital_round_step_whole", "trader_ai.startup_capital_round_step_whole", null],
		["trader_home_port_max_away_hops", trader, "home_port_max_away_hops", "trader_ai.home_port_max_away_hops", null],
		["trader_freshness_discount_horizon_days", trader, "freshness_discount_horizon_days", "trader_ai.freshness_discount_horizon_days", DEF_FRESHNESS_HORIZON_DAYS],
		["trader_dispersion_top_k", trader, "dispersion_top_k", "trader_ai.dispersion_top_k", DEF_DISPERSION_TOP_K],
		["trader_stop_loss_max_relocation_voyage_ticks", trader, "stop_loss_max_relocation_voyage_ticks", "trader_ai.stop_loss_max_relocation_voyage_ticks", DEF_STOP_LOSS_MAX_RELOC_TICKS],
		["elite_t2_quorum_promote", sat, "elite_t2_quorum_promote", "satisfaction.elite_t2_quorum_promote", 3],
		["elite_t2_quorum_hold", sat, "elite_t2_quorum_hold", "satisfaction.elite_t2_quorum_hold", 2],
		["rich_t2_quorum_promote", sat, "rich_t2_quorum_promote", "satisfaction.rich_t2_quorum_promote", 3],
		["rich_t2_quorum_hold", sat, "rich_t2_quorum_hold", "satisfaction.rich_t2_quorum_hold", 2],
		["rich_t3_quorum_promote", sat, "rich_t3_quorum_promote", "satisfaction.rich_t3_quorum_promote", 2],
		["rich_t3_quorum_hold", sat, "rich_t3_quorum_hold", "satisfaction.rich_t3_quorum_hold", 1],
	]
	for sp in int_specs:
		var v: Variant = (sp[1] as Dictionary).get(sp[2], sp[4]) if sp[4] != null else (sp[1] as Dictionary).get(sp[2], null)
		var ir: Dictionary = parse_strict_int(v, String(sp[3]))
		if not ir["ok"]:
			return ir
		out[sp[0]] = ir["value"]

	var bool_specs: Array = [
		["trader_allow_negative_buy", trader, "allow_negative_buy", "trader_ai.allow_negative_buy", null],
		["trader_include_port_stay_in_score", trader, "include_port_stay_in_score", "trader_ai.include_port_stay_in_score", null],
		["trader_compare_empty_reposition_against_local", trader, "compare_empty_reposition_against_local", "trader_ai.compare_empty_reposition_against_local", null],
		["trader_allow_reposition_piggyback_cargo", trader, "allow_reposition_piggyback_cargo", "trader_ai.allow_reposition_piggyback_cargo", null],
		["trader_same_owner_reservation_only", trader, "same_owner_reservation_only", "trader_ai.same_owner_reservation_only", false],
		["trader_enable_freshness_risk_discount", trader, "enable_freshness_risk_discount", "trader_ai.enable_freshness_risk_discount", false],
		["trader_enable_top_k_route_dispersion", trader, "enable_top_k_route_dispersion", "trader_ai.enable_top_k_route_dispersion", false],
		["trader_enable_home_port_preventive_restock", trader, "enable_home_port_preventive_restock", "trader_ai.enable_home_port_preventive_restock", false],
		["trader_stop_loss_relocation_require_gain_above_wages", trader, "stop_loss_relocation_require_gain_above_wages", "trader_ai.stop_loss_relocation_require_gain_above_wages", true],
		["rich_inherit_elite_consumer_quorum", sat, "rich_inherit_elite_consumer_quorum", "satisfaction.rich_inherit_elite_consumer_quorum", false],
		["rich_can_leave_city_directly", pop_flow, "rich_can_leave_city_directly", "population_flow.rich_can_leave_city_directly", true],
		["rich_promotion_requires_labor_surplus", pop_flow, "rich_promotion_requires_labor_surplus", "population_flow.rich_promotion_requires_labor_surplus", true],
	]
	for sp in bool_specs:
		var v: Variant = (sp[1] as Dictionary).get(sp[2], sp[4]) if sp[4] != null else (sp[1] as Dictionary).get(sp[2], null)
		var br: Dictionary = parse_strict_bool(v, String(sp[3]))
		if not br["ok"]:
			return br
		out[sp[0]] = br["value"]

	var frac_specs: Array = [
		["default_trade_tax_rate", tax, "default_trade_tax_rate", "tax.default_trade_tax_rate", null],
		["city_trade_tax_share", tax, "city_trade_tax_share", "tax.city_trade_tax_share", DEF_ZERO_STR],
		["band0_width_days", pricing, "band0_width_days", "pricing.band0_width_days", null],
		["band1_width_days", pricing, "band1_width_days", "pricing.band1_width_days", null],
		["band2_base_width_days", pricing, "band2_base_width_days", "pricing.band2_base_width_days", null],
		["specialty_band2_multiplier", pricing, "specialty_band2_multiplier", "pricing.specialty_band2_multiplier", null],
		["band2_half_swing_ratio", pricing, "band2_half_swing_ratio", "pricing.band2_half_swing_ratio", null],
		["band1_swing_ratio", pricing, "band1_swing_ratio", "pricing.band1_swing_ratio", null],
		["default_floor_ratio_of_base", pricing, "default_floor_ratio_of_base", "pricing.default_floor_ratio_of_base", null],
		["default_ceiling_ratio_of_base", pricing, "default_ceiling_ratio_of_base", "pricing.default_ceiling_ratio_of_base", null],
		["inactive_city_workshop_demand_weight", pricing, "inactive_city_workshop_demand_weight", "pricing.inactive_city_workshop_demand_weight", null],
		["local_production_reference_weight", pricing, "local_production_reference_weight", "pricing.local_production_reference_weight", DEF_ZERO_STR],
		["inactive_city_workshop_production_weight", pricing, "inactive_city_workshop_production_weight", "pricing.inactive_city_workshop_production_weight", DEF_ZERO_STR],
		["active_city_workshop_min_reference_ratio", pricing, "active_city_workshop_min_reference_ratio", "pricing.active_city_workshop_min_reference_ratio", DEF_ZERO_STR],
		["min_processing_base_margin_ratio", pricing, "min_processing_base_margin_ratio", "pricing.min_processing_base_margin_ratio", DEF_ZERO_STR],
		["sat_max", sat, "sat_max", "satisfaction.sat_max", null],
		["base_cap", sat, "base_cap", "satisfaction.base_cap", null],
		["migration_threshold", sat, "migration_threshold", "satisfaction.migration_threshold", null],
		["leave_threshold", sat, "leave_threshold", "satisfaction.leave_threshold", null],
		["rich_demote_threshold", sat, "rich_demote_threshold", "satisfaction.rich_demote_threshold", null],
		["rise_step", sat, "rise_step", "satisfaction.rise_step", null],
		["fall_step", sat, "fall_step", "satisfaction.fall_step", null],
		["shortage_min_speed_ratio", sat, "shortage_min_speed_ratio", "satisfaction.shortage_min_speed_ratio", null],
		["daily_upgrade_rate_cap", pop_flow, "daily_upgrade_rate_cap", "population_flow.daily_upgrade_rate_cap", null],
		["daily_unemployed_demote_ratio", pop_flow, "daily_unemployed_demote_ratio", "population_flow.daily_unemployed_demote_ratio", null],
		["migration_speed_per_point", pop_flow, "migration_speed_per_point", "population_flow.migration_speed_per_point", null],
		["leave_speed_per_point", pop_flow, "leave_speed_per_point", "population_flow.leave_speed_per_point", null],
		["rich_demote_speed_per_point", pop_flow, "rich_demote_speed_per_point", "population_flow.rich_demote_speed_per_point", null],
		["poor_floor_vacancy_ratio", pop_flow, "poor_floor_vacancy_ratio", "population_flow.poor_floor_vacancy_ratio", null],
		["mothballed_poor_floor_weight", pop_flow, "mothballed_poor_floor_weight", "population_flow.mothballed_poor_floor_weight", DEF_ZERO_STR],
		["elite_t2_hold_cap", sat, "elite_t2_hold_cap", "satisfaction.elite_t2_hold_cap", "75"],
		["rich_hold_cap", sat, "rich_hold_cap", "satisfaction.rich_hold_cap", "65"],
		["quorum_item_penalty", sat, "quorum_item_penalty", "satisfaction.quorum_item_penalty", "3"],
		["max_middle_ratio", pop_flow, "max_middle_ratio", "population_flow.max_middle_ratio", "0.30"],
		["max_non_poor_ratio", pop_flow, "max_non_poor_ratio", "population_flow.max_non_poor_ratio", "0.60"],
		["max_elite_ratio", pop_flow, "max_elite_ratio", "population_flow.max_elite_ratio", "0.20"],
		["max_elite_plus_rich_ratio", pop_flow, "max_elite_plus_rich_ratio", "population_flow.max_elite_plus_rich_ratio", "0.30"],
		["max_rich_ratio", pop_flow, "max_rich_ratio", "population_flow.max_rich_ratio", "0.10"],
		["trader_min_dispatch_profit", trader, "min_dispatch_profit", "trader_ai.min_dispatch_profit", null],
		["trader_min_dispatch_roi", trader, "min_dispatch_roi", "trader_ai.min_dispatch_roi", null],
		["trader_hop_discount_step", trader, "hop_discount_step", "trader_ai.hop_discount_step", null],
		["trader_min_discount_floor_ratio", trader, "min_discount_floor_ratio", "trader_ai.min_discount_floor_ratio", null],
		["trader_startup_capital_safety_multiplier", trader, "startup_capital_safety_multiplier", "trader_ai.startup_capital_safety_multiplier", null],
		["trader_in_transit_cargo_discount_ratio", trader, "in_transit_cargo_discount_ratio", "trader_ai.in_transit_cargo_discount_ratio", null],
		["trader_planned_return_reservation_ratio", trader, "planned_return_reservation_ratio", "trader_ai.planned_return_reservation_ratio", null],
		["trader_home_port_return_priority_multiplier", trader, "home_port_return_priority_multiplier", "trader_ai.home_port_return_priority_multiplier", null],
		["trader_empty_reposition_vs_local_min_ratio", trader, "empty_reposition_vs_local_min_ratio", "trader_ai.empty_reposition_vs_local_min_ratio", null],
		["trader_reposition_origin_reservation_ratio", trader, "reposition_origin_reservation_ratio", "trader_ai.reposition_origin_reservation_ratio", null],
		["trader_voyage_consumption_projection_ratio", trader, "voyage_consumption_projection_ratio", "trader_ai.voyage_consumption_projection_ratio", null],
		["trader_freshness_min_confidence_ratio", trader, "freshness_min_confidence_ratio", "trader_ai.freshness_min_confidence_ratio", DEF_FRESHNESS_MIN_CONF_STR],
		["trader_dispersion_score_min_ratio", trader, "dispersion_score_min_ratio", "trader_ai.dispersion_score_min_ratio", DEF_DISPERSION_MIN_RATIO_STR],
		["trader_preventive_restock_low_stock_days", trader, "preventive_restock_low_stock_days", "trader_ai.preventive_restock_low_stock_days", DEF_PREVENTIVE_LOW_STOCK_DAYS_STR],
		["trader_preventive_restock_priority_multiplier", trader, "preventive_restock_priority_multiplier", "trader_ai.preventive_restock_priority_multiplier", DEF_PREVENTIVE_PRIORITY_MULT_STR],
		["trader_stop_loss_local_small_cargo_ratio", trader, "stop_loss_local_small_cargo_ratio", "trader_ai.stop_loss_local_small_cargo_ratio", DEF_STOP_LOSS_SMALL_CARGO_STR],
		["trader_stop_loss_dust_clear_ratio", trader, "stop_loss_dust_clear_ratio", "trader_ai.stop_loss_dust_clear_ratio", DEF_ZERO_STR],
		["trader_shipbuilding_ordnance_urgent_priority_mult", trader, "shipbuilding_ordnance_urgent_priority_mult", "trader_ai.shipbuilding_ordnance_urgent_priority_mult", DEF_ONE_STR],
		["trader_band4_glut_export_priority_mult", trader, "band4_glut_export_priority_mult", "trader_ai.band4_glut_export_priority_mult", DEF_ONE_STR],
		["default_good_cargo_space", shipping, "default_good_cargo_space", "shipping.default_good_cargo_space", null],
		["sailor_wage_per_day", shipping, "sailor_wage_per_day", "shipping.sailor_wage_per_day", null],
	]
	for sp in frac_specs:
		var v: Variant = (sp[1] as Dictionary).get(sp[2], sp[4]) if sp[4] != null else (sp[1] as Dictionary).get(sp[2], null)
		var fr: Dictionary = parse_exact_fraction(v, String(sp[3]))
		if not fr["ok"]:
			return fr
		out[sp[0]] = fr["value"]

	var min_ref_rates: Dictionary = {}
	var raw_mrr_v: Variant = pricing.get("min_reference_rates_by_good", null)
	if raw_mrr_v != null:
		if not (raw_mrr_v is Dictionary):
			return _err("pricing.min_reference_rates_by_good: 須為 JSON 物件")
		var raw_mrr: Dictionary = raw_mrr_v
		for gid_k in raw_mrr:
			var gid_s: String = String(gid_k)
			if gid_s.strip_edges().is_empty():
				return _err("pricing.min_reference_rates_by_good: 貨物編號不可為空")
			var mr_r: Dictionary = parse_exact_fraction(raw_mrr[gid_k], "pricing.min_reference_rates_by_good.%s" % gid_s)
			if not mr_r["ok"]:
				return mr_r
			min_ref_rates[gid_s] = mr_r["value"]
	out["min_reference_rates_by_good"] = min_ref_rates

	return _ok(out)


static func parse_goods(raw: Dictionary) -> Dictionary:
	var lst_r: Dictionary = _require_list(raw, "goods", "goods")
	if not lst_r["ok"]:
		return lst_r
	var goods: Array = []
	var items: Array = lst_r["value"]
	for idx in range(items.size()):
		var ctx: String = "goods[%d]" % idx
		if not (items[idx] is Dictionary):
			return _err("%s: 須為 JSON 物件" % ctx)
		var entry: Dictionary = items[idx]
		var rt_r: Dictionary = _require_list(entry, "tags", ctx)
		if not rt_r["ok"]:
			return rt_r
		var tags: Array = []
		var raw_tags: Array = rt_r["value"]
		for t_idx in range(raw_tags.size()):
			if typeof(raw_tags[t_idx]) != TYPE_STRING or String(raw_tags[t_idx]).strip_edges().is_empty():
				return _err("%s.tags[%d]: 須為非空字串" % [ctx, t_idx])
			tags.append(String(raw_tags[t_idx]))

		var gid_r: Dictionary = _require_str(entry, "good_id", ctx)
		var name_r: Dictionary = _require_str(entry, "name_zh_tw", ctx)
		var tier_r: Dictionary = parse_strict_int(entry.get("tier", null), "%s.tier" % ctx)
		var cat_r: Dictionary = _require_str(entry, "category", ctx)
		var act_r: Dictionary = parse_strict_bool(entry.get("active_in_simulation", null), "%s.active_in_simulation" % ctx)
		var res_r: Dictionary = _require_optional_str(entry, "reserved_reason", ctx)
		var bp_r: Dictionary = parse_exact_fraction(entry.get("base_price", null), "%s.base_price" % ctx)
		var el_r: Dictionary = parse_exact_fraction(entry.get("elasticity", null), "%s.elasticity" % ctx)
		var cs_r: Dictionary = parse_exact_fraction(entry.get("cargo_space", null), "%s.cargo_space" % ctx)
		var st_r: Dictionary = _require_str(entry, "status", ctx)
		for check_r in [gid_r, name_r, tier_r, cat_r, act_r, res_r, bp_r, el_r, cs_r, st_r]:
			if not (check_r as Dictionary)["ok"]:
				return check_r

		var floor_v: Variant = entry.get("price_floor_override", null)
		var floor_parsed: Variant = null
		if floor_v != null:
			var fl_r: Dictionary = parse_exact_fraction(floor_v, "%s.price_floor_override" % ctx)
			if not fl_r["ok"]:
				return fl_r
			floor_parsed = fl_r["value"]

		var ceil_v: Variant = entry.get("price_ceiling_override", null)
		var ceil_parsed: Variant = null
		if ceil_v != null:
			var cl_r: Dictionary = parse_exact_fraction(ceil_v, "%s.price_ceiling_override" % ctx)
			if not cl_r["ok"]:
				return cl_r
			ceil_parsed = cl_r["value"]

		goods.append({
			"good_id": gid_r["value"],
			"name_zh_tw": name_r["value"],
			"tier": tier_r["value"],
			"category": cat_r["value"],
			"tags": tags,
			"active_in_simulation": act_r["value"],
			"reserved_reason": res_r["value"],
			"base_price": bp_r["value"],
			"elasticity": el_r["value"],
			"cargo_space": cs_r["value"],
			"price_floor_override": floor_parsed,
			"price_ceiling_override": ceil_parsed,
			"status": st_r["value"],
		})
	return _ok(goods)


static func parse_recipes(raw: Dictionary) -> Dictionary:
	var lst_r: Dictionary = _require_list(raw, "recipes", "recipes")
	if not lst_r["ok"]:
		return lst_r
	var recipes: Array = []
	var items: Array = lst_r["value"]
	for idx in range(items.size()):
		var ctx: String = "recipes[%d]" % idx
		if not (items[idx] is Dictionary):
			return _err("%s: 須為 JSON 物件" % ctx)
		var entry: Dictionary = items[idx]
		var ri_r: Dictionary = _require_mapping(entry, "inputs_per_worker_per_day", ctx)
		if not ri_r["ok"]:
			return ri_r
		var inputs: Dictionary = {}
		for gid_v in (ri_r["value"] as Dictionary):
			var gid: String = String(gid_v)
			if gid.strip_edges().is_empty():
				return _err("%s.inputs_per_worker_per_day: 貨物編號須為非空字串" % ctx)
			var fr: Dictionary = parse_exact_fraction((ri_r["value"] as Dictionary)[gid_v], "%s.inputs_per_worker_per_day.%s" % [ctx, gid])
			if not fr["ok"]:
				return fr
			inputs[gid] = fr["value"]

		var rid_r: Dictionary = _require_str(entry, "recipe_id", ctx)
		var ogid_r: Dictionary = _require_str(entry, "output_good_id", ctx)
		var wcs_r: Dictionary = _require_str(entry, "worker_class", ctx)
		var opw_r: Dictionary = parse_exact_fraction(entry.get("output_per_worker_per_day", null), "%s.output_per_worker_per_day" % ctx)
		var st_r: Dictionary = _require_str(entry, "status", ctx)
		for check_r in [rid_r, ogid_r, wcs_r, opw_r, st_r]:
			if not (check_r as Dictionary)["ok"]:
				return check_r
		var wc_r: Dictionary = _parse_resident_class(String(wcs_r["value"]), "%s.worker_class" % ctx)
		if not wc_r["ok"]:
			return wc_r

		recipes.append({
			"recipe_id": rid_r["value"],
			"output_good_id": ogid_r["value"],
			"worker_class": wc_r["value"],
			"output_per_worker_per_day": opw_r["value"],
			"inputs_per_worker_per_day": inputs,
			"status": st_r["value"],
		})
	return _ok(recipes)


static func _parse_class_good_table(raw_sec: Dictionary, context: String) -> Dictionary:
	var table: Dictionary = {}
	for cls_str in raw_sec:
		var cr: Dictionary = _parse_resident_class(String(cls_str), context)
		if not cr["ok"]:
			return cr
		var gmap_v: Variant = raw_sec[cls_str]
		if not (gmap_v is Dictionary):
			return _err("%s.%s: 須為 JSON 物件" % [context, String(cls_str)])
		var parsed_goods: Dictionary = {}
		for gid_v in (gmap_v as Dictionary):
			var gid: String = String(gid_v)
			if gid.strip_edges().is_empty():
				return _err("%s.%s: 貨物編號須為非空字串" % [context, String(cls_str)])
			var fr: Dictionary = parse_exact_fraction((gmap_v as Dictionary)[gid_v], "%s.%s.%s" % [context, String(cls_str), gid])
			if not fr["ok"]:
				return fr
			parsed_goods[gid] = fr["value"]
		table[int(cr["value"])] = parsed_goods
	return _ok(table)


static func parse_consumption(raw: Dictionary) -> Dictionary:
	var pc_r: Dictionary = _require_mapping(raw, "per_capita_daily", "consumption")
	if not pc_r["ok"]:
		return pc_r
	var nec_r: Dictionary = _require_mapping(raw, "necessity_shortage_penalties", "consumption")
	if not nec_r["ok"]:
		return nec_r
	var bon_r: Dictionary = _require_mapping(raw, "consumer_good_bonuses", "consumption")
	if not bon_r["ok"]:
		return bon_r
	var t_pc: Dictionary = _parse_class_good_table(pc_r["value"], "consumption.per_capita_daily")
	if not t_pc["ok"]:
		return t_pc
	var t_nec: Dictionary = _parse_class_good_table(nec_r["value"], "consumption.necessity_shortage_penalties")
	if not t_nec["ok"]:
		return t_nec
	var t_bon: Dictionary = _parse_class_good_table(bon_r["value"], "consumption.consumer_good_bonuses")
	if not t_bon["ok"]:
		return t_bon
	return _ok({
		"per_capita_daily": t_pc["value"],
		"necessity_shortage_penalties": t_nec["value"],
		"consumer_good_bonuses": t_bon["value"],
	})


static func parse_ship_types(raw: Dictionary) -> Dictionary:
	var lst_r: Dictionary = _require_list(raw, "ship_types", "ships")
	if not lst_r["ok"]:
		return lst_r
	var ship_types: Array = []
	var items: Array = lst_r["value"]
	for idx in range(items.size()):
		var ctx: String = "ships.ship_types[%d]" % idx
		if not (items[idx] is Dictionary):
			return _err("%s: 須為 JSON 物件" % ctx)
		var entry: Dictionary = items[idx]
		var mats_r: Dictionary = _require_mapping(entry, "build_materials", ctx)
		if not mats_r["ok"]:
			return mats_r
		var mats: Dictionary = {}
		for gid_v in (mats_r["value"] as Dictionary):
			var gid: String = String(gid_v)
			if gid.strip_edges().is_empty():
				return _err("%s.build_materials: 貨物編號須為非空字串" % ctx)
			var fr: Dictionary = parse_exact_fraction((mats_r["value"] as Dictionary)[gid_v], "%s.build_materials.%s" % [ctx, gid])
			if not fr["ok"]:
				return fr
			mats[gid] = fr["value"]

		var min_cr_r: Dictionary = parse_strict_int(entry.get("min_crew", null), "%s.min_crew" % ctx)
		if not min_cr_r["ok"]:
			return min_cr_r
		var min_crew: int = int(min_cr_r["value"])
		var std_crew: int = min_crew
		if entry.get("standard_crew", null) != null:
			var sc_r: Dictionary = parse_strict_int(entry.get("standard_crew", null), "%s.standard_crew" % ctx)
			if not sc_r["ok"]:
				return sc_r
			std_crew = int(sc_r["value"])
		var max_cr_r: Dictionary = parse_strict_int(entry.get("max_crew", null), "%s.max_crew" % ctx)
		if not max_cr_r["ok"]:
			return max_cr_r

		var raw_role: Variant = entry.get("ship_role", Fleet.ROLE_TRADE)
		if typeof(raw_role) != TYPE_STRING:
			return _err("%s.ship_role: 須為字串" % ctx)
		var ship_role: String = String(raw_role)
		if Fleet.SHIP_ROLE_VALUES.find(ship_role) < 0:
			return _err("%s.ship_role: 未知船型角色 '%s'" % [ctx, ship_role])

		var raw_draft: Variant = entry.get("draft_class", Fleet.DRAFT_SHALLOW)
		if typeof(raw_draft) != TYPE_STRING:
			return _err("%s.draft_class: 須為字串" % ctx)
		var draft_class: String = String(raw_draft)
		if Fleet.DRAFT_CLASS_VALUES.find(draft_class) < 0:
			return _err("%s.draft_class: 未知吃水等級 '%s'" % [ctx, draft_class])

		var cannons: int = DEF_DEFAULT_CANNONS
		if entry.get("cannons", null) != null:
			var cn_r: Dictionary = parse_strict_int(entry.get("cannons", null), "%s.cannons" % ctx)
			if not cn_r["ok"]:
				return cn_r
			cannons = int(cn_r["value"])

		var has_cannons: bool = cannons > 0
		if entry.get("has_cannons", null) != null:
			var hc_r: Dictionary = parse_strict_bool(entry.get("has_cannons", null), "%s.has_cannons" % ctx)
			if not hc_r["ok"]:
				return hc_r
			has_cannons = bool(hc_r["value"])

		var combat_cap: bool = (cannons > 0 or ship_role != Fleet.ROLE_TRADE)
		if entry.get("combat_capable", null) != null:
			var cc_r: Dictionary = parse_strict_bool(entry.get("combat_capable", null), "%s.combat_capable" % ctx)
			if not cc_r["ok"]:
				return cc_r
			combat_cap = bool(cc_r["value"])

		var raw_ref_px: Variant = entry.get("reference_price", null)
		var raw_base_px: Variant = entry.get("base_price", null)
		var ref_px: Array
		var base_px: Array
		if raw_ref_px != null:
			var rp_r: Dictionary = parse_exact_fraction(raw_ref_px, "%s.reference_price" % ctx)
			if not rp_r["ok"]:
				return rp_r
			ref_px = rp_r["value"]
			if raw_base_px == null:
				base_px = ref_px
			else:
				var bp_r: Dictionary = parse_exact_fraction(raw_base_px, "%s.base_price" % ctx)
				if not bp_r["ok"]:
					return bp_r
				base_px = bp_r["value"]
		elif raw_base_px != null:
			var bp_r2: Dictionary = parse_exact_fraction(raw_base_px, "%s.base_price" % ctx)
			if not bp_r2["ok"]:
				return bp_r2
			base_px = bp_r2["value"]
			ref_px = base_px
		else:
			ref_px = BigFrac.zero()
			base_px = BigFrac.zero()

		var tier_val: Variant = null
		if entry.get("tier", null) != null:
			var tv_r: Dictionary = parse_strict_int(entry.get("tier", null), "%s.tier" % ctx)
			if not tv_r["ok"]:
				return tv_r
			tier_val = int(tv_r["value"])

		var raw_reg: Variant = entry.get("origin_region", "")
		if typeof(raw_reg) != TYPE_STRING:
			return _err("%s.origin_region: 須為字串" % ctx)

		var id_r: Dictionary = _require_str(entry, "ship_type_id", ctx)
		var nm_r: Dictionary = _require_str(entry, "name_zh_tw", ctx)
		var st_r: Dictionary = _require_str(entry, "status", ctx)
		var spd_r: Dictionary = parse_exact_fraction(entry.get("speed_cells_per_tick", null), "%s.speed_cells_per_tick" % ctx)
		var cap_r: Dictionary = parse_exact_fraction(entry.get("cargo_capacity", null), "%s.cargo_capacity" % ctx)
		var mh_r: Dictionary = parse_exact_fraction(entry.get("max_hull", null), "%s.max_hull" % ctx)
		var bw_r: Dictionary = parse_exact_fraction(entry.get("base_wear_rate_per_sailing_day", null), "%s.base_wear_rate_per_sailing_day" % ctx)
		var rsw_r: Dictionary = parse_exact_fraction(entry.get("rough_sea_wear_factor", DEF_ONE_STR), "%s.rough_sea_wear_factor" % ctx)
		var bld_r: Dictionary = parse_strict_bool(true if entry.get("buildable", null) == null else entry.get("buildable"), "%s.buildable" % ctx)
		var capb_r: Dictionary = parse_strict_bool(false if entry.get("capturable", null) == null else entry.get("capturable"), "%s.capturable" % ctx)
		var det_r: Dictionary = parse_exact_fraction(entry.get("deterrence_rating", DEF_ZERO_STR), "%s.deterrence_rating" % ctx)
		var bm_r: Dictionary = parse_exact_fraction(entry.get("boarding_mult", DEF_ONE_STR), "%s.boarding_mult" % ctx)
		var ab_r: Dictionary = parse_strict_bool(false if entry.get("anti_boarding", null) == null else entry.get("anti_boarding"), "%s.anti_boarding" % ctx)
		var rcm_r: Dictionary = parse_exact_fraction(entry.get("repair_cost_multiplier", DEF_ONE_STR), "%s.repair_cost_multiplier" % ctx)
		var bd_r: Dictionary = parse_strict_int(entry.get("build_days", DEF_DEFAULT_BUILD_DAYS), "%s.build_days" % ctx)
		for check_r in [id_r, nm_r, st_r, spd_r, cap_r, mh_r, bw_r, rsw_r, bld_r, capb_r, det_r, bm_r, ab_r, rcm_r, bd_r]:
			if not (check_r as Dictionary)["ok"]:
				return check_r

		ship_types.append({
			"ship_type_id": id_r["value"],
			"name_zh_tw": nm_r["value"],
			"tier": tier_val,
			"speed_cells_per_tick": spd_r["value"],
			"cargo_capacity": cap_r["value"],
			"min_crew": min_crew,
			"standard_crew": std_crew,
			"max_crew": int(max_cr_r["value"]),
			"has_cannons": has_cannons,
			"combat_capable": combat_cap,
			"build_materials": mats,
			"status": st_r["value"],
			"max_hull": mh_r["value"],
			"base_wear_rate_per_sailing_day": bw_r["value"],
			"rough_sea_wear_factor": rsw_r["value"],
			"base_price": base_px,
			"ship_role": ship_role,
			"buildable": bld_r["value"],
			"capturable": capb_r["value"],
			"draft_class": draft_class,
			"cannons": cannons,
			"deterrence_rating": det_r["value"],
			"boarding_mult": bm_r["value"],
			"anti_boarding": ab_r["value"],
			"origin_region": String(raw_reg),
			"repair_cost_multiplier": rcm_r["value"],
			"reference_price": ref_px,
			"build_days": int(bd_r["value"]),
		})
	return _ok(ship_types)


static func _parse_optional_city_shipyard(raw_sy: Variant, ctx: String) -> Dictionary:
	if raw_sy == null:
		return _ok(null)
	var sy_ctx: String = "%s.shipyard" % ctx
	if not (raw_sy is Dictionary):
		return _err("%s: 須為 JSON 物件" % sy_ctx)
	var d: Dictionary = raw_sy
	var raw_otype: Variant = d.get("owner_account_type", Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.DOCKYARD])
	if typeof(raw_otype) != TYPE_STRING:
		return _err("%s.owner_account_type: 須為字串" % sy_ctx)
	var otype: String = String(raw_otype)
	if Ledger.ACCOUNT_TYPE_VALUES.find(otype) < 0:
		return _err("%s.owner_account_type: 未知帳戶類型 '%s'" % [sy_ctx, otype])
	var oentity: String = str(d.get("owner_entity_id", DEFAULT_DOCKYARD_ENTITY_ID))
	var out: Dictionary = {"owner_account_type": otype, "owner_entity_id": oentity}
	for fk in ["price_multiplier", "speed_multiplier", "city_revenue_share", "gov_revenue_share", "mars_revenue_share", "dockyard_revenue_share"]:
		var fv: Variant = d.get(fk, null)
		if fv == null:
			out[fk] = null
		else:
			var fr: Dictionary = parse_exact_fraction(fv, "%s.%s" % [sy_ctx, fk])
			if not fr["ok"]:
				return fr
			out[fk] = fr["value"]
	return _ok(out)


static func _parse_optional_city_lighterage(raw_lt: Variant, ctx: String) -> Dictionary:
	if raw_lt == null:
		return _ok(null)
	var lt_ctx: String = "%s.lighterage" % ctx
	if not (raw_lt is Dictionary):
		return _err("%s: 須為 JSON 物件" % lt_ctx)
	var d: Dictionary = raw_lt
	var raw_otype: Variant = d.get("owner_account_type", Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.LIGHTERAGE])
	if typeof(raw_otype) != TYPE_STRING:
		return _err("%s.owner_account_type: 須為字串" % lt_ctx)
	var otype: String = String(raw_otype)
	if Ledger.ACCOUNT_TYPE_VALUES.find(otype) < 0:
		return _err("%s.owner_account_type: 未知帳戶類型 '%s'" % [lt_ctx, otype])
	var oentity: String = str(d.get("owner_entity_id", DEFAULT_LIGHTERAGE_ENTITY_ID))
	var out: Dictionary = {"owner_account_type": otype, "owner_entity_id": oentity}
	for fk in ["lighterage_revenue_share", "city_revenue_share", "gov_revenue_share", "mars_revenue_share"]:
		var fv: Variant = d.get(fk, null)
		if fv == null:
			out[fk] = null
		else:
			var fr: Dictionary = parse_exact_fraction(fv, "%s.%s" % [lt_ctx, fk])
			if not fr["ok"]:
				return fr
			out[fk] = fr["value"]
	return _ok(out)


static func parse_world_map(raw: Dictionary) -> Dictionary:
	var govs_r: Dictionary = _require_list(raw, "governments", "world_map")
	if not govs_r["ok"]:
		return govs_r
	var govs: Array = []
	for idx in range((govs_r["value"] as Array).size()):
		var ctx: String = "world_map.governments[%d]" % idx
		var entry_v: Variant = (govs_r["value"] as Array)[idx]
		if not (entry_v is Dictionary):
			return _err("%s: 須為 JSON 物件" % ctx)
		var entry: Dictionary = entry_v
		var gid_r: Dictionary = _require_str(entry, "gov_id", ctx)
		var nm_r: Dictionary = _require_str(entry, "name_zh_tw", ctx)
		var tx_r: Dictionary = parse_exact_fraction(entry.get("default_trade_tax_rate", null), "%s.default_trade_tax_rate" % ctx)
		var st_r: Dictionary = _require_str(entry, "status", ctx)
		for r in [gid_r, nm_r, tx_r, st_r]:
			if not (r as Dictionary)["ok"]:
				return r
		govs.append({"gov_id": gid_r["value"], "name_zh_tw": nm_r["value"], "default_trade_tax_rate": tx_r["value"], "status": st_r["value"]})

	var nodes_r: Dictionary = _require_list(raw, "nodes", "world_map")
	if not nodes_r["ok"]:
		return nodes_r
	var nodes: Array = []
	for idx in range((nodes_r["value"] as Array).size()):
		var ctx: String = "world_map.nodes[%d]" % idx
		var entry_v: Variant = (nodes_r["value"] as Array)[idx]
		if not (entry_v is Dictionary):
			return _err("%s: 須為 JSON 物件" % ctx)
		var entry: Dictionary = entry_v
		var nid_r: Dictionary = _require_str(entry, "node_id", ctx)
		var nm_r: Dictionary = _require_str(entry, "name_zh_tw", ctx)
		var nt_s_r: Dictionary = _require_str(entry, "node_type", ctx)
		var reg_r: Dictionary = _require_str(entry, "region", ctx)
		var mx_r: Dictionary = parse_strict_int(entry.get("map_x", null), "%s.map_x" % ctx)
		var my_r: Dictionary = parse_strict_int(entry.get("map_y", null), "%s.map_y" % ctx)
		for r in [nid_r, nm_r, nt_s_r, reg_r, mx_r, my_r]:
			if not (r as Dictionary)["ok"]:
				return r
		var nt_r: Dictionary = _parse_node_type(String(nt_s_r["value"]), "%s.node_type" % ctx)
		if not nt_r["ok"]:
			return nt_r
		nodes.append({"node_id": nid_r["value"], "name_zh_tw": nm_r["value"], "node_type": nt_r["value"], "region": reg_r["value"], "map_x": mx_r["value"], "map_y": my_r["value"]})

	var lanes_r: Dictionary = _require_list(raw, "lanes", "world_map")
	if not lanes_r["ok"]:
		return lanes_r
	var lanes: Array = []
	for idx in range((lanes_r["value"] as Array).size()):
		var ctx: String = "world_map.lanes[%d]" % idx
		var entry_v: Variant = (lanes_r["value"] as Array)[idx]
		if not (entry_v is Dictionary):
			return _err("%s: 須為 JSON 物件" % ctx)
		var entry: Dictionary = entry_v
		var fn_r: Dictionary = _require_str(entry, "from_node_id", ctx)
		var tn_r: Dictionary = _require_str(entry, "to_node_id", ctx)
		var dc_r: Dictionary = parse_exact_fraction(entry.get("distance_cells", null), "%s.distance_cells" % ctx)
		var bi_r: Dictionary = parse_strict_bool(entry.get("bidirectional", null), "%s.bidirectional" % ctx)
		var st_r: Dictionary = _require_str(entry, "status", ctx)
		var wm_r: Dictionary = parse_exact_fraction(entry.get("sea_condition_wear_mult", DEF_ONE_STR), "%s.sea_condition_wear_mult" % ctx)
		for r in [fn_r, tn_r, dc_r, bi_r, st_r, wm_r]:
			if not (r as Dictionary)["ok"]:
				return r
		var parsed_tps: Array = []
		var raw_tps: Variant = entry.get("track_points", null)
		if raw_tps is Array:
			for t_i in range((raw_tps as Array).size()):
				var pt_v: Variant = (raw_tps as Array)[t_i]
				if pt_v is Array and (pt_v as Array).size() == 2:
					var px_r: Dictionary = parse_strict_int((pt_v as Array)[0], "%s.track_points[%d][0]" % [ctx, t_i])
					var py_r: Dictionary = parse_strict_int((pt_v as Array)[1], "%s.track_points[%d][1]" % [ctx, t_i])
					if not px_r["ok"]:
						return px_r
					if not py_r["ok"]:
						return py_r
					parsed_tps.append([int(px_r["value"]), int(py_r["value"])])
		lanes.append({
			"from_node_id": fn_r["value"],
			"to_node_id": tn_r["value"],
			"distance_cells": dc_r["value"],
			"bidirectional": bi_r["value"],
			"status": st_r["value"],
			"sea_condition_wear_mult": wm_r["value"],
			"lane_id": String(entry.get("lane_id", "")),
			"lane_category": String(entry.get("lane_category", SeaChart.LANE_CATEGORY_COASTAL)),
			"track_points": parsed_tps,
		})

	var cities_r: Dictionary = _require_list(raw, "cities", "world_map")
	if not cities_r["ok"]:
		return cities_r
	var cities: Array = []
	for idx in range((cities_r["value"] as Array).size()):
		var ctx: String = "world_map.cities[%d]" % idx
		var entry_v: Variant = (cities_r["value"] as Array)[idx]
		if not (entry_v is Dictionary):
			return _err("%s: 須為 JSON 物件" % ctx)
		var entry: Dictionary = entry_v

		var sp_r: Dictionary = _require_list(entry, "specialty_goods", ctx)
		if not sp_r["ok"]:
			return sp_r
		var specs: Array = []
		var raw_specs: Array = sp_r["value"]
		for s_idx in range(raw_specs.size()):
			if typeof(raw_specs[s_idx]) != TYPE_STRING or String(raw_specs[s_idx]).strip_edges().is_empty():
				return _err("%s.specialty_goods[%d]: 須為非空字串" % [ctx, s_idx])
			specs.append(String(raw_specs[s_idx]))

		var rp_r: Dictionary = _require_mapping(entry, "initial_populations", ctx)
		if not rp_r["ok"]:
			return rp_r
		var pops: Dictionary = {}
		for cls_str in (rp_r["value"] as Dictionary):
			var cr: Dictionary = _parse_resident_class(String(cls_str), "%s.initial_populations" % ctx)
			if not cr["ok"]:
				return cr
			var ir: Dictionary = parse_strict_int((rp_r["value"] as Dictionary)[cls_str], "%s.initial_populations.%s" % [ctx, String(cls_str)])
			if not ir["ok"]:
				return ir
			pops[int(cr["value"])] = int(ir["value"])

		var rh_r: Dictionary = _require_list(entry, "housing_buildings", ctx)
		if not rh_r["ok"]:
			return rh_r
		var housing: Array = []
		var raw_housing: Array = rh_r["value"]
		for h_idx in range(raw_housing.size()):
			var h_ctx: String = "%s.housing_buildings[%d]" % [ctx, h_idx]
			if not (raw_housing[h_idx] is Dictionary):
				return _err("%s: 須為 JSON 物件" % h_ctx)
			var hb: Dictionary = raw_housing[h_idx]
			var bid_r: Dictionary = _require_str(hb, "building_id", h_ctx)
			var bd_r: Dictionary = parse_strict_int(hb.get("beds", null), "%s.beds" % h_ctx)
			var ls_r: Dictionary = parse_strict_int(hb.get("location_score", null), "%s.location_score" % h_ctx)
			for r in [bid_r, bd_r, ls_r]:
				if not (r as Dictionary)["ok"]:
					return r
			housing.append({"building_id": bid_r["value"], "beds": bd_r["value"], "location_score": ls_r["value"]})

		var rw_r: Dictionary = _require_list(entry, "workshops", ctx)
		if not rw_r["ok"]:
			return rw_r
		var workshops: Array = []
		var raw_ws: Array = rw_r["value"]
		for w_idx in range(raw_ws.size()):
			var w_ctx: String = "%s.workshops[%d]" % [ctx, w_idx]
			if not (raw_ws[w_idx] is Dictionary):
				return _err("%s: 須為 JSON 物件" % w_ctx)
			var ws: Dictionary = raw_ws[w_idx]
			var wid_r: Dictionary = _require_str(ws, "workshop_id", w_ctx)
			var w_rid_r: Dictionary = _require_str(ws, "recipe_id", w_ctx)
			var aw_r: Dictionary = parse_strict_int(ws.get("active_workers", null), "%s.active_workers" % w_ctx)
			var mw_r: Dictionary = parse_strict_int(ws.get("max_workers", null), "%s.max_workers" % w_ctx)
			for r in [wid_r, w_rid_r, aw_r, mw_r]:
				if not (r as Dictionary)["ok"]:
					return r
			workshops.append({"workshop_id": wid_r["value"], "recipe_id": w_rid_r["value"], "active_workers": aw_r["value"], "max_workers": mw_r["value"]})

		var rs_r: Dictionary = _require_mapping(entry, "initial_stocks", ctx)
		if not rs_r["ok"]:
			return rs_r
		var stocks: Dictionary = {}
		for gid_v in (rs_r["value"] as Dictionary):
			var gid: String = String(gid_v)
			if gid.strip_edges().is_empty():
				return _err("%s.initial_stocks: 貨物編號須為非空字串" % ctx)
			var fr: Dictionary = parse_exact_fraction((rs_r["value"] as Dictionary)[gid_v], "%s.initial_stocks.%s" % [ctx, gid])
			if not fr["ok"]:
				return fr
			stocks[gid] = fr["value"]

		var city_tax_share: Variant = null
		if entry.get("city_trade_tax_share", null) != null:
			var cts_r: Dictionary = parse_exact_fraction(entry.get("city_trade_tax_share", null), "%s.city_trade_tax_share" % ctx)
			if not cts_r["ok"]:
				return cts_r
			city_tax_share = cts_r["value"]

		var city_init_cash: Variant = null
		if entry.get("initial_cash", null) != null:
			var cic_r: Dictionary = parse_exact_fraction(entry.get("initial_cash", null), "%s.initial_cash" % ctx)
			if not cic_r["ok"]:
				return cic_r
			city_init_cash = cic_r["value"]

		var sy_r: Dictionary = _parse_optional_city_shipyard(entry.get("shipyard", null), ctx)
		if not sy_r["ok"]:
			return sy_r
		var lt_r: Dictionary = _parse_optional_city_lighterage(entry.get("lighterage", null), ctx)
		if not lt_r["ok"]:
			return lt_r

		var raw_depth: Variant = entry.get("harbor_depth", HarborLighterage.DEPTH_DEEP)
		if typeof(raw_depth) != TYPE_STRING:
			return _err("%s.harbor_depth: 須為字串" % ctx)
		var harbor_depth: String = String(raw_depth)
		if HarborLighterage.DEPTH_VALUES.find(harbor_depth) < 0:
			return _err("%s.harbor_depth: 未知港口水深 '%s'" % [ctx, harbor_depth])

		var raw_ga: Variant = entry.get("governor_account", null)
		var gov_acct_val: Variant = null
		if raw_ga != null:
			if typeof(raw_ga) != TYPE_STRING:
				return _err("%s.governor_account: 須為字串或 null" % ctx)
			gov_acct_val = String(raw_ga).strip_edges()

		var sy_tier: Variant = null
		if entry.get("shipyard_tier", null) != null:
			var raw_syt: Variant = entry.get("shipyard_tier", null)
			if typeof(raw_syt) != TYPE_STRING:
				return _err("%s.shipyard_tier: 須為字串" % ctx)
			if Shipbuilding.TIER_VALUES.find(String(raw_syt)) < 0:
				return _err("%s.shipyard_tier: 未知造船廠等級 '%s'" % [ctx, String(raw_syt)])
			sy_tier = String(raw_syt)

		var sy_regions: Array = []
		var raw_sy_regs: Variant = entry.get("shipyard_regions", null)
		if raw_sy_regs != null:
			if not (raw_sy_regs is Array):
				return _err("%s.shipyard_regions: 須為字串陣列" % ctx)
			for r_idx in range((raw_sy_regs as Array).size()):
				var rv: Variant = (raw_sy_regs as Array)[r_idx]
				if typeof(rv) != TYPE_STRING or String(rv).strip_edges().is_empty():
					return _err("%s.shipyard_regions[%d]: 須為非空字串" % [ctx, r_idx])
				sy_regions.append(String(rv))

		var cid_r: Dictionary = _require_str(entry, "city_id", ctx)
		var cnm_r: Dictionary = _require_str(entry, "name_zh_tw", ctx)
		var cgid_r: Dictionary = _require_str(entry, "gov_id", ctx)
		var ctxr_r: Dictionary = parse_exact_fraction(entry.get("trade_tax_rate", null), "%s.trade_tax_rate" % ctx)
		var cst_r: Dictionary = _require_str(entry, "status", ctx)
		for r in [cid_r, cnm_r, cgid_r, ctxr_r, cst_r]:
			if not (r as Dictionary)["ok"]:
				return r

		var tc_id: String = String(entry.get("trade_circle_id", ""))
		if tc_id.is_empty():
			tc_id = String(cgid_r["value"])
		var lp_label: String = String(entry.get("local_polity_label", ""))
		if lp_label.is_empty():
			lp_label = String(cnm_r["value"])
		var gov_title: String = String(entry.get("governor_title", ""))
		if gov_title.is_empty():
			gov_title = "甲必丹"

		cities.append({
			"city_id": cid_r["value"],
			"name_zh_tw": cnm_r["value"],
			"gov_id": cgid_r["value"],
			"trade_tax_rate": ctxr_r["value"],
			"specialty_goods": specs,
			"initial_populations": pops,
			"housing_buildings": housing,
			"workshops": workshops,
			"initial_stocks": stocks,
			"status": cst_r["value"],
			"city_trade_tax_share": city_tax_share,
			"initial_cash": city_init_cash,
			"shipyard": sy_r["value"],
			"harbor_depth": harbor_depth,
			"lighterage": lt_r["value"],
			"governor_account": gov_acct_val,
			"shipyard_tier": sy_tier,
			"shipyard_regions": sy_regions,
			"trade_circle_id": tc_id,
			"local_polity_label": lp_label,
			"governor_title": gov_title,
		})

	var tr_r: Dictionary = _require_list(raw, "traders", "world_map")
	if not tr_r["ok"]:
		return tr_r
	var traders: Array = []
	for idx in range((tr_r["value"] as Array).size()):
		var ctx: String = "world_map.traders[%d]" % idx
		var entry_v: Variant = (tr_r["value"] as Array)[idx]
		if not (entry_v is Dictionary):
			return _err("%s: 須為 JSON 物件" % ctx)
		var entry: Dictionary = entry_v
		var fls_r: Dictionary = _require_list(entry, "fleets", ctx)
		if not fls_r["ok"]:
			return fls_r
		var fleets: Array = []
		var raw_fleets: Array = fls_r["value"]
		for f_idx in range(raw_fleets.size()):
			var f_ctx: String = "%s.fleets[%d]" % [ctx, f_idx]
			if not (raw_fleets[f_idx] is Dictionary):
				return _err("%s: 須為 JSON 物件" % f_ctx)
			var fl: Dictionary = raw_fleets[f_idx]
			var shs_r: Dictionary = _require_list(fl, "ships", f_ctx)
			if not shs_r["ok"]:
				return shs_r
			var ships: Array = []
			var raw_ships: Array = shs_r["value"]
			for s_idx in range(raw_ships.size()):
				var s_ctx: String = "%s.ships[%d]" % [f_ctx, s_idx]
				if not (raw_ships[s_idx] is Dictionary):
					return _err("%s: 須為 JSON 物件" % s_ctx)
				var sh: Dictionary = raw_ships[s_idx]
				var sid_r: Dictionary = _require_str(sh, "ship_id", s_ctx)
				var stid_r: Dictionary = _require_str(sh, "ship_type_id", s_ctx)
				if not sid_r["ok"]:
					return sid_r
				if not stid_r["ok"]:
					return stid_r
				ships.append({"ship_id": sid_r["value"], "ship_type_id": stid_r["value"]})

			var fid_r: Dictionary = _require_str(fl, "fleet_id", f_ctx)
			var hp_r: Dictionary = _require_str(fl, "home_port_id", f_ctx)
			var bnd_r: Dictionary = parse_strict_bool(fl.get("bound_to_home_port", null), "%s.bound_to_home_port" % f_ctx)
			for r in [fid_r, hp_r, bnd_r]:
				if not (r as Dictionary)["ok"]:
					return r
			fleets.append({"fleet_id": fid_r["value"], "home_port_id": hp_r["value"], "ships": ships, "bound_to_home_port": bnd_r["value"]})

		var archetype: String = TraderAdvisor.ARCHETYPE_TRUNK_MERCHANT
		if entry.has("archetype"):
			var ar_r: Dictionary = _require_str(entry, "archetype", ctx)
			if not ar_r["ok"]:
				return ar_r
			archetype = String(ar_r["value"])
			if TraderAdvisor.ALL_ARCHETYPES.find(archetype) < 0:
				return _err("%s.archetype: 未知流派 '%s'" % [ctx, archetype])

		var actor_tier: String = "rival_tycoon"
		if entry.has("actor_tier"):
			var at_r: Dictionary = _require_str(entry, "actor_tier", ctx)
			if not at_r["ok"]:
				return at_r
			actor_tier = String(at_r["value"])
			if actor_tier != "official_staple" and actor_tier != "rival_tycoon":
				return _err("%s.actor_tier: 未知層級 '%s'" % [ctx, actor_tier])
		var display_name_zh: String = String(entry.get("display_name_zh", ""))
		var doctrine: String = String(entry.get("doctrine", ""))
		var fixed_route_ports: Array = []
		if entry.has("fixed_route_ports") and entry["fixed_route_ports"] is Array:
			for fp_v in (entry["fixed_route_ports"] as Array):
				var fp_s: String = String(fp_v)
				if not fp_s.is_empty():
					fixed_route_ports.append(fp_s)

		var tid_r: Dictionary = _require_str(entry, "trader_id", ctx)
		var ic_r: Dictionary = parse_exact_fraction(entry.get("initial_cash", null), "%s.initial_cash" % ctx)
		var tst_r: Dictionary = _require_str(entry, "status", ctx)
		for r in [tid_r, ic_r, tst_r]:
			if not (r as Dictionary)["ok"]:
				return r
		traders.append({
			"trader_id": tid_r["value"],
			"initial_cash": ic_r["value"],
			"fleets": fleets,
			"status": tst_r["value"],
			"archetype": archetype,
			"actor_tier": actor_tier,
			"display_name_zh": display_name_zh,
			"doctrine": doctrine,
			"fixed_route_ports": fixed_route_ports,
		})

	return _ok({
		"governments": govs,
		"nodes": nodes,
		"lanes": lanes,
		"cities": cities,
		"traders": traders,
	})


# ================================================================ 資料束與公開載入入口

static func parse_world_data_from_raw(raw_files: Dictionary) -> Dictionary:
	for fname in DATA_FILE_NAMES:
		if not raw_files.has(fname) or not (raw_files[fname] is Dictionary):
			return {"ok": false, "error": ERR_VALIDATION, "issues": ["找不到或非物件資料檔：%s" % fname]}
	var r_rules: Dictionary = parse_rules(raw_files[FILE_ECONOMY_RULES])
	if not r_rules["ok"]:
		return {"ok": false, "error": ERR_VALIDATION, "issues": [r_rules["error"]]}
	var r_goods: Dictionary = parse_goods(raw_files[FILE_GOODS])
	if not r_goods["ok"]:
		return {"ok": false, "error": ERR_VALIDATION, "issues": [r_goods["error"]]}
	var r_recipes: Dictionary = parse_recipes(raw_files[FILE_RECIPES])
	if not r_recipes["ok"]:
		return {"ok": false, "error": ERR_VALIDATION, "issues": [r_recipes["error"]]}
	var r_cons: Dictionary = parse_consumption(raw_files[FILE_CONSUMPTION])
	if not r_cons["ok"]:
		return {"ok": false, "error": ERR_VALIDATION, "issues": [r_cons["error"]]}
	var r_ships: Dictionary = parse_ship_types(raw_files[FILE_SHIPS])
	if not r_ships["ok"]:
		return {"ok": false, "error": ERR_VALIDATION, "issues": [r_ships["error"]]}
	var r_map: Dictionary = parse_world_map(raw_files[FILE_WORLD_MAP])
	if not r_map["ok"]:
		return {"ok": false, "error": ERR_VALIDATION, "issues": [r_map["error"]]}
	return {
		"ok": true,
		"bundle": {
			"rules": r_rules["value"],
			"goods": r_goods["value"],
			"recipes": r_recipes["value"],
			"consumption": r_cons["value"],
			"ship_types": r_ships["value"],
			"world_map": r_map["value"],
		},
	}


## 從指定目錄（預設為倉庫根目錄 data/）載入並解析全部 6 份 JSON 世界資料檔。
static func load_world_data(data_dir: String = "") -> Dictionary:
	var dir_path: String = data_dir if not data_dir.is_empty() else RepoPaths.data_dir_actual()
	var raw_files: Dictionary = {}
	for fname in DATA_FILE_NAMES:
		var full_path: String = dir_path.path_join(fname)
		var loaded: Dictionary = _load_json_object(full_path, fname)
		if not loaded["ok"]:
			return {"ok": false, "error": ERR_VALIDATION, "issues": [loaded["error"]]}
		raw_files[fname] = loaded["value"]
	return parse_world_data_from_raw(raw_files)


# ================================================================ Bundle 索引查詢輔助

static func goods_by_id(bundle: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for g_v in bundle["goods"]:
		var g: Dictionary = g_v
		out[String(g["good_id"])] = g
	return out


static func active_goods(bundle: Dictionary) -> Array:
	var out: Array = []
	for g_v in bundle["goods"]:
		var g: Dictionary = g_v
		if bool(g["active_in_simulation"]):
			out.append(g)
	return out


static func recipes_by_id(bundle: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for r_v in bundle["recipes"]:
		var r: Dictionary = r_v
		out[String(r["recipe_id"])] = r
	return out


static func recipes_by_output_good(bundle: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for r_v in bundle["recipes"]:
		var r: Dictionary = r_v
		out[String(r["output_good_id"])] = r
	return out


static func ship_types_by_id(bundle: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for st_v in bundle["ship_types"]:
		var st: Dictionary = st_v
		out[String(st["ship_type_id"])] = st
	return out


static func governments_by_id(bundle: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for gov_v in (bundle["world_map"] as Dictionary)["governments"]:
		var gov: Dictionary = gov_v
		out[String(gov["gov_id"])] = gov
	return out


static func cities_by_id(bundle: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for c_v in (bundle["world_map"] as Dictionary)["cities"]:
		var c: Dictionary = c_v
		out[String(c["city_id"])] = c
	return out


static func good_resolved_floor(good: Dictionary, default_floor_ratio: Array) -> Array:
	if good.get("price_floor_override", null) != null:
		return good["price_floor_override"]
	return BigFrac.mul(good["base_price"], default_floor_ratio)


static func good_resolved_ceiling(good: Dictionary, default_ceiling_ratio: Array) -> Array:
	if good.get("price_ceiling_override", null) != null:
		return good["price_ceiling_override"]
	return BigFrac.mul(good["base_price"], default_ceiling_ratio)


static func ship_effective_reference_price(ship_type: Dictionary) -> Array:
	var ref_px: Array = ship_type["reference_price"]
	if BigFrac.sign_of(ref_px) > 0:
		return ref_px
	return ship_type["base_price"]
