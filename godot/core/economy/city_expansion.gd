extends RefCounted
## D1 每週確定性錯開之城市動態擴建、住宅三圈選址、業主 20% 產能檔位減產與高級商人統一決策引擎
## （1:1 移植 Python src/silver_sim/city_expansion.py）。
##
## 規格依據：docs/design/economy_v15.md §5.2, §6, §8.2–§8.7, §10（含 L4D 護欄 G1+G2）。
## 嚴格護欄：
##  - 100% 零 float：分數／比率／金額一律採 BigFrac／int64；計時採整數微秒（usec）。
##  - 無循環 preload：單向依賴數值核心、Ledger、Pricing、Settlement、Construction、
##    MerchantAdvisor、SingleCitySimulation 與 TraderIntel。
##  - 預設相位初始化採方案 2R-1 純 64-bit 確定性洗牌，並提供 set_city_phases() 注入入口。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const Construction = preload("res://core/economy/construction.gd")
const MerchantAdvisor = preload("res://core/economy/merchant_advisor.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"

## 單次週檢住宅不限立項上限之哨兵常數（用途：0 表示不設每週棟數上限；單位：棟；來源：city_expansion.py L50 規格已定）。
const UNLIMITED_HOUSING_PER_REVIEW: int = 0
## 工坊層級白名單與預設層級（用途：層級驗證與查詢回退；單位：級；來源：city_expansion.py L198, L717 規格已定）。
const VALID_TIERS: Array[int] = [1, 2, 3]
const DEFAULT_TIER: int = 1
## 預設最少外港樣本門檻與計數基準（用途：配置預設與計算基準；單位：港／天；來源：city_expansion.py L117-118 規格已定）。
const DEFAULT_MIN_EXTERNAL_PORTS: int = 1
const DEFAULT_TICKS_PER_DAY: int = 24
const MIN_INTERVAL_OR_DAYS: int = 1
const MIN_COUNT_OR_DAYS: int = 0
const DAY_OFFSET_ONE: int = 1
const MIN_HIST_TREND_POINTS: int = 2

## D1 決策或施工落成事件種類常數（1:1 對齊 CityExpansionEvent.kind）。
const KIND_HOUSING_STARTED: String = "housing_started"
const KIND_HOUSING_COMPLETED: String = "housing_completed"
const KIND_WORKSHOP_STARTED: String = "workshop_started"
const KIND_WORKSHOP_COMPLETED: String = "workshop_completed"
const KIND_WORKSHOP_MOTHBALLED: String = "workshop_mothballed"
const KIND_WORKSHOP_REOPENED: String = "workshop_reopened"

const BF_NUM: int = 0
const BF_DEN: int = 1
const ACCT_TYPE_POS: int = 0
const INPUT_GOOD_POS: int = 0
const INPUT_QTY_POS: int = 1
const INPUT_PAIR_SIZE: int = 2


static func _fail_dict(kind: String) -> Dictionary:
	Int128Math._fail(kind)
	return {"ok": false, "error": kind}


static func _fail_from_state() -> Dictionary:
	var e: String = Int128Math.take_error()
	return {"ok": false, "error": e if not e.is_empty() else ERR_VALUE}


static func _to_bf(v: Variant) -> Array:
	if typeof(v) == TYPE_BOOL or typeof(v) == TYPE_FLOAT:
		Int128Math._fail(ERR_TYPE)
		return []
	if v is Array:
		var arr: Array = v
		if BigFrac.is_valid(arr):
			return BigFrac.make(arr[BF_NUM], arr[BF_DEN])
		if arr.size() == 2:
			return BigFrac.from_text_pair(arr)
	return BigFrac.from_variant(v)


static func _floor_fraction_to_int(bf: Array) -> int:
	if BigFrac.sign_of(bf) <= 0:
		return 0
	return BigFrac.floor_int(bf)


static func _bf_to_scaled_int(bf: Array, scale: int, ceil_mode: bool) -> int:
	var scaled_num: PackedInt64Array = BigInt.mul(bf[BF_NUM], BigInt.from_int(scale))
	var q: PackedInt64Array = BigInt.ceil_div(scaled_num, bf[BF_DEN]) if ceil_mode else BigInt.floor_div(scaled_num, bf[BF_DEN])
	return BigInt.to_int(q)


static func _check_non_empty_str_dict_keys(d: Variant) -> bool:
	if not (d is Dictionary):
		return false
	for k in (d as Dictionary):
		if String(k).is_empty():
			return false
	return true


## 驗證並建立 CityExpansionConfig（零 magic number；所有有理數轉為 BigFrac）。
static func make_config(raw: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var req_keys: Array[String] = [
		"enabled", "decision_interval_days", "city_wallet_gate_enabled",
		"housing_standard_beds", "housing_zone_scores", "housing_zone_vacant_ratios",
		"housing_occupancy_trigger_ratio", "housing_min_actual_occupancy_ratio",
		"housing_lookahead_days", "housing_max_new_per_review",
		"city_safety_reserve_days", "player_safety_reserve_days",
		"buy_order_price_multiplier", "housing_buy_order_priority_rank",
		"workshop_buy_order_priority_rank", "housing_build_days", "workshop_build_days",
		"construction_cash_cost_ratio_of_materials", "housing_build_materials",
		"workshop_build_materials_by_tier", "workshop_capacity_band_step",
		"workshop_expansion_cooldown_days", "workshop_hot_expansion_cooldown_days",
		"existing_workshop_min_occupancy_ratio", "signal_window_days",
		"high_price_ratio_of_base", "hot_shortage_price_ratio_of_base",
		"local_shortage_band_day_ratio", "local_tight_stock_days",
		"export_local_max_stock_days", "startup_zero_to_one_warmup_days",
		"intel_max_age_days", "external_shortage_port_ratio",
		"external_producer_glut_port_ratio", "external_priority_bonus_weight",
		"min_expansion_margin_ratio", "upgrade_base_lookahead_days",
		"upgrade_base_min_people", "workshop_post_start_grace_days",
		"workshop_severe_post_start_grace_days", "workshop_mothball_cooldown_days",
		"loss_window_days", "loss_days_trigger", "severe_loss_margin_threshold",
		"severe_loss_days_trigger", "mothball_extreme_glut_stock_days",
		"workshop_reopen_cooldown_days", "workshop_t1_emergency_reopen_cooldown_days",
		"reopen_min_input_buffer_days", "reopen_local_max_stock_days",
		"reopen_export_max_stock_days", "ping_pong_window_days",
	]
	for rk in req_keys:
		if not raw.has(rk):
			return _fail_dict(ERR_KEY)

	if typeof(raw["enabled"]) != TYPE_BOOL:
		return _fail_dict(ERR_TYPE)
	if typeof(raw["city_wallet_gate_enabled"]) != TYPE_BOOL:
		return _fail_dict(ERR_TYPE)
	var lr_en_v: Variant = raw.get("land_rent_enabled", false)
	if typeof(lr_en_v) != TYPE_BOOL:
		return _fail_dict(ERR_TYPE)

	var int_keys: Array[String] = [
		"decision_interval_days", "housing_standard_beds", "housing_lookahead_days",
		"housing_max_new_per_review", "housing_buy_order_priority_rank",
		"workshop_buy_order_priority_rank", "housing_build_days", "workshop_build_days",
		"workshop_expansion_cooldown_days", "workshop_hot_expansion_cooldown_days",
		"signal_window_days", "startup_zero_to_one_warmup_days", "intel_max_age_days",
		"upgrade_base_lookahead_days", "upgrade_base_min_people",
		"workshop_post_start_grace_days", "workshop_severe_post_start_grace_days",
		"workshop_mothball_cooldown_days", "loss_window_days", "loss_days_trigger",
		"severe_loss_days_trigger", "workshop_reopen_cooldown_days",
		"workshop_t1_emergency_reopen_cooldown_days", "ping_pong_window_days",
	]
	for ik in int_keys:
		if typeof(raw[ik]) != TYPE_INT:
			return _fail_dict(ERR_TYPE)

	var min_cons_ports: Variant = raw.get("min_external_consumer_ports", DEFAULT_MIN_EXTERNAL_PORTS)
	var min_prod_ports: Variant = raw.get("min_external_producer_ports", DEFAULT_MIN_EXTERNAL_PORTS)
	if typeof(min_cons_ports) != TYPE_INT or typeof(min_prod_ports) != TYPE_INT:
		return _fail_dict(ERR_TYPE)

	var zero_bf: Array = BigFrac.zero()
	var one_bf: Array = BigFrac.one()

	var cw_reserve: Array = _to_bf(raw.get("city_wallet_safety_reserve", 0))
	var h_occ_trig: Array = _to_bf(raw["housing_occupancy_trigger_ratio"])
	var h_min_occ: Array = _to_bf(raw["housing_min_actual_occupancy_ratio"])
	var city_res_days: Array = _to_bf(raw["city_safety_reserve_days"])
	var pl_res_days: Array = _to_bf(raw["player_safety_reserve_days"])
	var bo_mult: Array = _to_bf(raw["buy_order_price_multiplier"])
	var bo_prem: Array = _to_bf(raw.get("buy_order_market_premium_multiplier", 0))
	var cash_ratio: Array = _to_bf(raw["construction_cash_cost_ratio_of_materials"])
	var band_step: Array = _to_bf(raw["workshop_capacity_band_step"])
	var min_ws_occ: Array = _to_bf(raw["existing_workshop_min_occupancy_ratio"])
	var high_px_r: Array = _to_bf(raw["high_price_ratio_of_base"])
	var hot_px_r: Array = _to_bf(raw["hot_shortage_price_ratio_of_base"])
	var local_band_r: Array = _to_bf(raw["local_shortage_band_day_ratio"])
	var local_tight_d: Array = _to_bf(raw["local_tight_stock_days"])
	var exp_max_d: Array = _to_bf(raw["export_local_max_stock_days"])
	var ext_short_r: Array = _to_bf(raw["external_shortage_port_ratio"])
	var ext_glut_r: Array = _to_bf(raw["external_producer_glut_port_ratio"])
	var ext_bonus_w: Array = _to_bf(raw["external_priority_bonus_weight"])
	var min_margin_r: Array = _to_bf(raw["min_expansion_margin_ratio"])
	var sev_thresh: Array = _to_bf(raw["severe_loss_margin_threshold"])
	var extreme_glut_d: Array = _to_bf(raw["mothball_extreme_glut_stock_days"])
	var reopen_buf_d: Array = _to_bf(raw["reopen_min_input_buffer_days"])
	var reopen_loc_d: Array = _to_bf(raw["reopen_local_max_stock_days"])
	var reopen_exp_d: Array = _to_bf(raw["reopen_export_max_stock_days"])
	if Int128Math.last_error != "":
		return _fail_from_state()

	var h_cash_ratio_v: Variant = raw.get("housing_construction_cash_cost_ratio_of_materials", null)
	var h_cash_ratio: Variant = null
	if h_cash_ratio_v != null:
		var hcr: Array = _to_bf(h_cash_ratio_v)
		if hcr.is_empty():
			return _fail_from_state()
		if BigFrac.sign_of(hcr) < 0:
			return _fail_dict(ERR_VALUE)
		h_cash_ratio = hcr

	var ws_cash_ratio_by_tier: Variant = null
	var wscr_v: Variant = raw.get("workshop_construction_cash_cost_ratio_of_materials_by_tier", null)
	if wscr_v != null:
		if not (wscr_v is Dictionary):
			return _fail_dict(ERR_TYPE)
		var norm_wscr: Dictionary = {}
		for tk_v in (wscr_v as Dictionary):
			var tk_i: int = int(tk_v)
			if tk_i != 1 and tk_i != 2 and tk_i != 3:
				return _fail_dict(ERR_VALUE)
			var rbf: Array = _to_bf((wscr_v as Dictionary)[tk_v])
			if rbf.is_empty():
				return _fail_from_state()
			if BigFrac.sign_of(rbf) < 0:
				return _fail_dict(ERR_VALUE)
			norm_wscr[tk_i] = rbf
		ws_cash_ratio_by_tier = norm_wscr

	if int(raw["decision_interval_days"]) < MIN_INTERVAL_OR_DAYS:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(cw_reserve) < 0:
		return _fail_dict(ERR_VALUE)
	if int(raw["housing_standard_beds"]) < MIN_INTERVAL_OR_DAYS:
		return _fail_dict(ERR_VALUE)

	if not (raw["housing_zone_scores"] is Dictionary) or not (raw["housing_zone_vacant_ratios"] is Dictionary):
		return _fail_dict(ERR_TYPE)
	var zone_scores: Dictionary = {}
	for zk in (raw["housing_zone_scores"] as Dictionary):
		if typeof(raw["housing_zone_scores"][zk]) != TYPE_INT:
			return _fail_dict(ERR_TYPE)
		zone_scores[String(zk)] = int(raw["housing_zone_scores"][zk])
	for req_r in [Construction.RING_INNER_CORE, Construction.RING_CITY_OUTER, Construction.RING_SUBURB]:
		if not zone_scores.has(req_r):
			return _fail_dict(ERR_VALUE)
	var inner_sc: int = int(zone_scores[Construction.RING_INNER_CORE])
	var outer_sc: int = int(zone_scores[Construction.RING_CITY_OUTER])
	var suburb_sc: int = int(zone_scores[Construction.RING_SUBURB])
	if not (inner_sc > outer_sc and outer_sc > suburb_sc and suburb_sc >= 0):
		return _fail_dict(ERR_VALUE)

	var zone_vac_ratios: Dictionary = {}
	for rk2 in (raw["housing_zone_vacant_ratios"] as Dictionary):
		var zbf: Array = _to_bf(raw["housing_zone_vacant_ratios"][rk2])
		if zbf.is_empty():
			return _fail_from_state()
		zone_vac_ratios[String(rk2)] = zbf
	for req_r2 in [Construction.RING_INNER_CORE, Construction.RING_CITY_OUTER]:
		if not zone_vac_ratios.has(req_r2) or BigFrac.sign_of(zone_vac_ratios[req_r2]) < 0:
			return _fail_dict(ERR_VALUE)

	if BigFrac.cmp(h_occ_trig, zero_bf) <= 0 or BigFrac.cmp(h_occ_trig, one_bf) > 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(h_min_occ, zero_bf) < 0 or BigFrac.cmp(h_min_occ, one_bf) > 0:
		return _fail_dict(ERR_VALUE)
	if int(raw["housing_lookahead_days"]) < MIN_INTERVAL_OR_DAYS:
		return _fail_dict(ERR_VALUE)
	if int(raw["housing_max_new_per_review"]) < UNLIMITED_HOUSING_PER_REVIEW:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(city_res_days) < 0 or BigFrac.sign_of(pl_res_days) < 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(bo_mult) <= 0 or BigFrac.sign_of(bo_prem) < 0:
		return _fail_dict(ERR_VALUE)
	var h_prio: int = int(raw["housing_buy_order_priority_rank"])
	var w_prio: int = int(raw["workshop_buy_order_priority_rank"])
	if h_prio < 0 or w_prio <= h_prio:
		return _fail_dict(ERR_VALUE)
	if int(raw["housing_build_days"]) < MIN_INTERVAL_OR_DAYS or int(raw["workshop_build_days"]) < MIN_INTERVAL_OR_DAYS:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(cash_ratio) < 0:
		return _fail_dict(ERR_VALUE)

	var ws_lr_norm: Dictionary = {}
	var raw_lr_map: Variant = raw.get("workshop_land_rent_by_tier", {})
	if raw_lr_map != null:
		if not (raw_lr_map is Dictionary):
			return _fail_dict(ERR_TYPE)
		for t_k in (raw_lr_map as Dictionary):
			var t_i: int = int(t_k)
			var lbf: Array = _to_bf(raw_lr_map[t_k])
			if lbf.is_empty():
				return _fail_from_state()
			if t_i < 1 or BigFrac.sign_of(lbf) < 0:
				return _fail_dict(ERR_VALUE)
			ws_lr_norm[t_i] = lbf

	if not _check_non_empty_str_dict_keys(raw["housing_build_materials"]) or (raw["housing_build_materials"] as Dictionary).is_empty():
		return _fail_dict(ERR_VALUE)
	var h_mats: Dictionary = {}
	for gid_v in (raw["housing_build_materials"] as Dictionary):
		var gid: String = String(gid_v)
		var mbf: Array = _to_bf(raw["housing_build_materials"][gid_v])
		if mbf.is_empty():
			return _fail_from_state()
		if gid.is_empty() or BigFrac.sign_of(mbf) <= 0:
			return _fail_dict(ERR_VALUE)
		h_mats[gid] = mbf

	if not (raw["workshop_build_materials_by_tier"] is Dictionary):
		return _fail_dict(ERR_TYPE)
	var ws_mats_by_tier: Dictionary = {}
	var raw_ws_tiers: Dictionary = raw["workshop_build_materials_by_tier"]
	for t_v in raw_ws_tiers:
		var t_int: int = int(t_v)
		if not (raw_ws_tiers[t_v] is Dictionary):
			return _fail_dict(ERR_TYPE)
		var t_dict: Dictionary = raw_ws_tiers[t_v]
		var norm_t: Dictionary = {}
		for gid_v in t_dict:
			var gid: String = String(gid_v)
			var mbf2: Array = _to_bf(t_dict[gid_v])
			if mbf2.is_empty():
				return _fail_from_state()
			if gid.is_empty() or BigFrac.sign_of(mbf2) <= 0:
				return _fail_dict(ERR_VALUE)
			norm_t[gid] = mbf2
		ws_mats_by_tier[t_int] = norm_t
	for req_t in VALID_TIERS:
		if not ws_mats_by_tier.has(req_t) or (ws_mats_by_tier[req_t] as Dictionary).is_empty():
			return _fail_dict(ERR_VALUE)

	if BigFrac.sign_of(band_step) <= 0 or BigFrac.cmp(band_step, one_bf) > 0:
		return _fail_dict(ERR_VALUE)
	if int(raw["workshop_expansion_cooldown_days"]) < MIN_COUNT_OR_DAYS or int(raw["workshop_hot_expansion_cooldown_days"]) < MIN_COUNT_OR_DAYS:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(min_ws_occ) <= 0 or BigFrac.cmp(min_ws_occ, one_bf) > 0:
		return _fail_dict(ERR_VALUE)
	if int(raw["signal_window_days"]) < MIN_INTERVAL_OR_DAYS:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(high_px_r, one_bf) < 0 or BigFrac.cmp(hot_px_r, one_bf) < 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(local_band_r) <= 0 or BigFrac.cmp(local_band_r, one_bf) > 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(local_tight_d) < 0 or BigFrac.sign_of(exp_max_d) < 0:
		return _fail_dict(ERR_VALUE)
	if int(raw["startup_zero_to_one_warmup_days"]) < MIN_COUNT_OR_DAYS or int(raw["intel_max_age_days"]) < MIN_COUNT_OR_DAYS:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(ext_short_r) <= 0 or BigFrac.cmp(ext_short_r, one_bf) > 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(ext_glut_r) <= 0 or BigFrac.cmp(ext_glut_r, one_bf) > 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(ext_bonus_w) < 0 or BigFrac.sign_of(min_margin_r) < 0:
		return _fail_dict(ERR_VALUE)
	if int(raw["upgrade_base_lookahead_days"]) < MIN_INTERVAL_OR_DAYS or int(raw["upgrade_base_min_people"]) < MIN_COUNT_OR_DAYS:
		return _fail_dict(ERR_VALUE)
	if (
		int(raw["workshop_post_start_grace_days"]) < MIN_COUNT_OR_DAYS
		or int(raw["workshop_severe_post_start_grace_days"]) < MIN_COUNT_OR_DAYS
		or int(raw["workshop_mothball_cooldown_days"]) < MIN_COUNT_OR_DAYS
	):
		return _fail_dict(ERR_VALUE)
	var loss_win: int = int(raw["loss_window_days"])
	var loss_trig: int = int(raw["loss_days_trigger"])
	var sev_trig: int = int(raw["severe_loss_days_trigger"])
	if loss_win < MIN_INTERVAL_OR_DAYS or loss_trig < MIN_INTERVAL_OR_DAYS or loss_trig > loss_win:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(sev_thresh) > 0:
		return _fail_dict(ERR_VALUE)
	if sev_trig < MIN_INTERVAL_OR_DAYS or sev_trig > loss_win:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(extreme_glut_d) < 0:
		return _fail_dict(ERR_VALUE)
	if int(raw["workshop_reopen_cooldown_days"]) < MIN_COUNT_OR_DAYS or int(raw["workshop_t1_emergency_reopen_cooldown_days"]) < MIN_COUNT_OR_DAYS:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(reopen_buf_d) < 0 or BigFrac.sign_of(reopen_loc_d) < 0 or BigFrac.sign_of(reopen_exp_d) < 0:
		return _fail_dict(ERR_VALUE)
	if int(raw["ping_pong_window_days"]) < MIN_INTERVAL_OR_DAYS:
		return _fail_dict(ERR_VALUE)
	if int(min_cons_ports) < MIN_INTERVAL_OR_DAYS or int(min_prod_ports) < MIN_INTERVAL_OR_DAYS:
		return _fail_dict(ERR_VALUE)

	var exempt_goods_out: Array = []
	var raw_exempt_v: Variant = raw.get("band4_glut_exempt_goods", [])
	if raw_exempt_v != null:
		if not (raw_exempt_v is Array):
			return _fail_dict(ERR_TYPE)
		for eg_v in (raw_exempt_v as Array):
			if typeof(eg_v) != TYPE_STRING or String(eg_v).is_empty():
				return _fail_dict(ERR_VALUE)
			exempt_goods_out.append(String(eg_v))

	var wr_en_v: Variant = raw.get("workshop_rebuild_enabled", true)
	if typeof(wr_en_v) != TYPE_BOOL:
		return _fail_dict(ERR_TYPE)
	var wr_cash_mult: Array = _to_bf(raw["workshop_rebuild_cash_cost_multiplier"]) if raw.has("workshop_rebuild_cash_cost_multiplier") else BigFrac.one()
	if wr_cash_mult.is_empty():
		return _fail_from_state()
	if BigFrac.sign_of(wr_cash_mult) < 0:
		return _fail_dict(ERR_VALUE)
	var wr_cd_v: Variant = raw.get("workshop_rebuild_cooldown_days", 90)
	if typeof(wr_cd_v) != TYPE_INT or int(wr_cd_v) < MIN_COUNT_OR_DAYS:
		return _fail_dict(ERR_VALUE)
	var wr_lw_v: Variant = raw.get("workshop_rebuild_loss_window_days", 30)
	if typeof(wr_lw_v) != TYPE_INT or int(wr_lw_v) < MIN_INTERVAL_OR_DAYS:
		return _fail_dict(ERR_VALUE)
	var wr_buf_mult: Array = _to_bf(raw["workshop_rebuild_ai_material_buffer_multiplier"]) if raw.has("workshop_rebuild_ai_material_buffer_multiplier") else BigFrac.from_int(2)
	if wr_buf_mult.is_empty():
		return _fail_from_state()
	if BigFrac.sign_of(wr_buf_mult) < 0:
		return _fail_dict(ERR_VALUE)

	var pf_en_v: Variant = raw.get("price_floor_stop_bleed_enabled", false)
	if typeof(pf_en_v) != TYPE_BOOL:
		return _fail_dict(ERR_TYPE)
	var pf_ratio: Array = _to_bf(raw["price_floor_stop_bleed_ratio_of_base"]) if raw.has("price_floor_stop_bleed_ratio_of_base") else BigFrac.make_ints(35, 100)
	if pf_ratio.is_empty():
		return _fail_from_state()
	if BigFrac.sign_of(pf_ratio) <= 0:
		return _fail_dict(ERR_VALUE)
	var pf_days_v: Variant = raw.get("price_floor_stop_bleed_days_trigger", 10)
	if typeof(pf_days_v) != TYPE_INT or int(pf_days_v) < MIN_INTERVAL_OR_DAYS:
		return _fail_dict(ERR_VALUE)
	var pf_min_sd: Array = _to_bf(raw["price_floor_stop_bleed_min_stock_days"]) if raw.has("price_floor_stop_bleed_min_stock_days") else BigFrac.from_int(25)
	if pf_min_sd.is_empty():
		return _fail_from_state()
	if BigFrac.sign_of(pf_min_sd) < 0:
		return _fail_dict(ERR_VALUE)
	var pf_grace_v: Variant = raw.get("price_floor_stop_bleed_grace_days", 14)
	if typeof(pf_grace_v) != TYPE_INT or int(pf_grace_v) < MIN_COUNT_OR_DAYS:
		return _fail_dict(ERR_VALUE)
	var pf_cd_v: Variant = raw.get("price_floor_stop_bleed_cooldown_days", 14)
	if typeof(pf_cd_v) != TYPE_INT or int(pf_cd_v) < MIN_COUNT_OR_DAYS:
		return _fail_dict(ERR_VALUE)
	var pf_reopen_r: Array = _to_bf(raw["price_floor_reopen_min_price_ratio_of_base"]) if raw.has("price_floor_reopen_min_price_ratio_of_base") else BigFrac.make_ints(55, 100)
	if pf_reopen_r.is_empty():
		return _fail_from_state()
	if BigFrac.sign_of(pf_reopen_r) < 0:
		return _fail_dict(ERR_VALUE)

	return {
		"ok": true,
		"config": {
			"enabled": bool(raw["enabled"]),
			"decision_interval_days": int(raw["decision_interval_days"]),
			"city_wallet_gate_enabled": bool(raw["city_wallet_gate_enabled"]),
			"city_wallet_safety_reserve": cw_reserve,
			"housing_standard_beds": int(raw["housing_standard_beds"]),
			"housing_zone_scores": zone_scores,
			"housing_zone_vacant_ratios": zone_vac_ratios,
			"housing_occupancy_trigger_ratio": h_occ_trig,
			"housing_min_actual_occupancy_ratio": h_min_occ,
			"housing_lookahead_days": int(raw["housing_lookahead_days"]),
			"housing_max_new_per_review": int(raw["housing_max_new_per_review"]),
			"city_safety_reserve_days": city_res_days,
			"player_safety_reserve_days": pl_res_days,
			"buy_order_price_multiplier": bo_mult,
			"buy_order_market_premium_multiplier": bo_prem,
			"housing_buy_order_priority_rank": h_prio,
			"workshop_buy_order_priority_rank": w_prio,
			"housing_build_days": int(raw["housing_build_days"]),
			"workshop_build_days": int(raw["workshop_build_days"]),
			"construction_cash_cost_ratio_of_materials": cash_ratio,
			"housing_construction_cash_cost_ratio_of_materials": h_cash_ratio,
			"workshop_construction_cash_cost_ratio_of_materials_by_tier": ws_cash_ratio_by_tier,
			"housing_build_materials": h_mats,
			"workshop_build_materials_by_tier": ws_mats_by_tier,
			"workshop_capacity_band_step": band_step,
			"workshop_expansion_cooldown_days": int(raw["workshop_expansion_cooldown_days"]),
			"workshop_hot_expansion_cooldown_days": int(raw["workshop_hot_expansion_cooldown_days"]),
			"existing_workshop_min_occupancy_ratio": min_ws_occ,
			"signal_window_days": int(raw["signal_window_days"]),
			"high_price_ratio_of_base": high_px_r,
			"hot_shortage_price_ratio_of_base": hot_px_r,
			"local_shortage_band_day_ratio": local_band_r,
			"local_tight_stock_days": local_tight_d,
			"export_local_max_stock_days": exp_max_d,
			"startup_zero_to_one_warmup_days": int(raw["startup_zero_to_one_warmup_days"]),
			"intel_max_age_days": int(raw["intel_max_age_days"]),
			"external_shortage_port_ratio": ext_short_r,
			"external_producer_glut_port_ratio": ext_glut_r,
			"external_priority_bonus_weight": ext_bonus_w,
			"min_expansion_margin_ratio": min_margin_r,
			"upgrade_base_lookahead_days": int(raw["upgrade_base_lookahead_days"]),
			"upgrade_base_min_people": int(raw["upgrade_base_min_people"]),
			"workshop_post_start_grace_days": int(raw["workshop_post_start_grace_days"]),
			"workshop_severe_post_start_grace_days": int(raw["workshop_severe_post_start_grace_days"]),
			"workshop_mothball_cooldown_days": int(raw["workshop_mothball_cooldown_days"]),
			"loss_window_days": loss_win,
			"loss_days_trigger": loss_trig,
			"severe_loss_margin_threshold": sev_thresh,
			"severe_loss_days_trigger": sev_trig,
			"mothball_extreme_glut_stock_days": extreme_glut_d,
			"workshop_reopen_cooldown_days": int(raw["workshop_reopen_cooldown_days"]),
			"workshop_t1_emergency_reopen_cooldown_days": int(raw["workshop_t1_emergency_reopen_cooldown_days"]),
			"reopen_min_input_buffer_days": reopen_buf_d,
			"reopen_local_max_stock_days": reopen_loc_d,
			"reopen_export_max_stock_days": reopen_exp_d,
			"ping_pong_window_days": int(raw["ping_pong_window_days"]),
			"min_external_consumer_ports": int(min_cons_ports),
			"min_external_producer_ports": int(min_prod_ports),
			"land_rent_enabled": bool(lr_en_v),
			"workshop_land_rent_by_tier": ws_lr_norm,
			"workshop_cash_distress_stop_loss_enabled": bool(raw.get("workshop_cash_distress_stop_loss_enabled", true)),
			"workshop_chronic_loss_bypass_glut_days": int(raw.get("workshop_chronic_loss_bypass_glut_days", 14)),
			"lord_allow_higher_tier_workshops": bool(raw.get("lord_allow_higher_tier_workshops", true)),
			"lord_fallback_housing_occupancy_ratio": (
				_to_bf(raw["lord_fallback_housing_occupancy_ratio"])
				if raw.get("lord_fallback_housing_occupancy_ratio", null) != null
				else null
			),
			"excess_market_direct_buy_enabled": bool(raw.get("excess_market_direct_buy_enabled", false)),
			"excess_market_direct_buy_max_base_ratio": (
				_to_bf(raw["excess_market_direct_buy_max_base_ratio"])
				if raw.has("excess_market_direct_buy_max_base_ratio")
				else BigFrac.one()
			),
			"band4_glut_throttle_enabled": bool(raw.get("band4_glut_throttle_enabled", false)),
			"band4_glut_throttle_trigger_stock_days": int(raw.get("band4_glut_throttle_trigger_stock_days", 60)),
			"band4_glut_throttle_recover_stock_days": int(raw.get("band4_glut_throttle_recover_stock_days", 35)),
			"band4_glut_throttle_zero_consume_daily_output_mult": int(raw.get("band4_glut_throttle_zero_consume_daily_output_mult", 60)),
			"band4_glut_throttle_output_rate_bps": int(raw.get("band4_glut_throttle_output_rate_bps", 5000)),
			"band4_glut_exempt_goods": exempt_goods_out,
			"price_floor_stop_bleed_enabled": bool(pf_en_v),
			"price_floor_stop_bleed_ratio_of_base": pf_ratio,
			"price_floor_stop_bleed_days_trigger": int(pf_days_v),
			"price_floor_stop_bleed_min_stock_days": pf_min_sd,
			"price_floor_stop_bleed_grace_days": int(pf_grace_v),
			"price_floor_stop_bleed_cooldown_days": int(pf_cd_v),
			"price_floor_reopen_min_price_ratio_of_base": pf_reopen_r,
			"workshop_rebuild_enabled": bool(wr_en_v),
			"workshop_rebuild_cash_cost_multiplier": wr_cash_mult,
			"workshop_rebuild_cooldown_days": int(wr_cd_v),
			"workshop_rebuild_loss_window_days": int(wr_lw_v),
			"workshop_rebuild_ai_material_buffer_multiplier": wr_buf_mult,
		},
	}


static func to_merchant_advisor_config(cfg: Dictionary) -> Dictionary:
	return MerchantAdvisor.make_config({
		"high_price_ratio_of_base": cfg["high_price_ratio_of_base"],
		"hot_shortage_price_ratio_of_base": cfg["hot_shortage_price_ratio_of_base"],
		"local_shortage_band_day_ratio": cfg["local_shortage_band_day_ratio"],
		"local_tight_stock_days": cfg["local_tight_stock_days"],
		"export_local_max_stock_days": cfg["export_local_max_stock_days"],
		"external_shortage_port_ratio": cfg["external_shortage_port_ratio"],
		"external_producer_glut_port_ratio": cfg["external_producer_glut_port_ratio"],
		"external_priority_bonus_weight": cfg["external_priority_bonus_weight"],
		"mothball_extreme_glut_stock_days": cfg["mothball_extreme_glut_stock_days"],
		"intel_max_age_days": cfg["intel_max_age_days"],
		"min_external_consumer_ports": cfg["min_external_consumer_ports"],
		"min_external_producer_ports": cfg["min_external_producer_ports"],
	})


static func _resolve_worker_class(v: Variant) -> int:
	if typeof(v) == TYPE_INT:
		var iv: int = int(v)
		if Settlement.EMPLOYABLE_CLASSES.has(iv):
			return iv
		return -1
	if typeof(v) == TYPE_STRING:
		var iv2: int = Settlement.CLASS_VALUES.find(String(v))
		if Settlement.EMPLOYABLE_CLASSES.has(iv2):
			return iv2
	return -1


## 驗證並建立標準工坊擴建配方藍圖（WorkshopRecipeBlueprint）。
static func make_recipe_blueprint(raw: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	for rk in ["output_good_id", "tier", "worker_class", "max_workers", "full_output_qty_raw"]:
		if not raw.has(rk):
			return _fail_dict(ERR_KEY)
	var out_gid: String = String(raw["output_good_id"])
	if out_gid.is_empty():
		return _fail_dict(ERR_VALUE)
	if typeof(raw["tier"]) != TYPE_INT or typeof(raw["max_workers"]) != TYPE_INT or typeof(raw["full_output_qty_raw"]) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	var tier_v: int = int(raw["tier"])
	var max_w: int = int(raw["max_workers"])
	var out_raw: int = int(raw["full_output_qty_raw"])
	if not VALID_TIERS.has(tier_v) or max_w < 1 or out_raw <= 0:
		return _fail_dict(ERR_VALUE)
	var wc: int = _resolve_worker_class(raw["worker_class"])
	if wc < 0:
		return _fail_dict(ERR_VALUE)

	var raw_inputs: Variant = raw.get("full_input_demands", [])
	var norm_inputs: Array = []
	if raw_inputs is Dictionary:
		var keys: Array = (raw_inputs as Dictionary).keys()
		keys.sort()
		for k in keys:
			var gid_s: String = String(k)
			var q_raw: int = int(raw_inputs[k])
			if gid_s.is_empty() or q_raw <= 0:
				return _fail_dict(ERR_VALUE)
			norm_inputs.append([gid_s, q_raw])
	elif raw_inputs is Array:
		for item in (raw_inputs as Array):
			if not (item is Array) or (item as Array).size() != INPUT_PAIR_SIZE:
				return _fail_dict(ERR_TYPE)
			var pair: Array = item
			var gid_s2: String = String(pair[INPUT_GOOD_POS])
			var q_raw2: int = int(pair[INPUT_QTY_POS])
			if gid_s2.is_empty() or q_raw2 <= 0:
				return _fail_dict(ERR_VALUE)
			norm_inputs.append([gid_s2, q_raw2])
	else:
		return _fail_dict(ERR_TYPE)

	var rid_v: Variant = raw.get("recipe_id", null)
	var resolved_rid: String = out_gid if (rid_v == null or String(rid_v).is_empty()) else String(rid_v)
	return {
		"ok": true,
		"blueprint": {
			"output_good_id": out_gid,
			"tier": tier_v,
			"worker_class": wc,
			"max_workers": max_w,
			"full_output_qty_raw": out_raw,
			"full_input_demands": norm_inputs,
			"recipe_id": resolved_rid,
		},
	}


static func compute_cash_cost_raw(
		required_materials: Dictionary,
		base_prices: Dictionary,
		ratio_bf: Array,
		money_scale: int) -> int:
	var base_val: Array = BigFrac.zero()
	var gids: Array = required_materials.keys()
	gids.sort()
	for gid_v in gids:
		var gid: String = String(gid_v)
		if not base_prices.has(gid):
			Int128Math._fail(ERR_KEY)
			return -1
		var qty_bf: Array = _to_bf(required_materials[gid_v])
		var bp_bf: Array = _to_bf(base_prices[gid])
		if qty_bf.is_empty() or bp_bf.is_empty():
			return -1
		base_val = BigFrac.add(base_val, BigFrac.mul(qty_bf, bp_bf))
	var total_bf: Array = BigFrac.mul(base_val, ratio_bf)
	return _bf_to_scaled_int(total_bf, money_scale, false)


# ================================================================ CityExpansionEngine

var _config: Dictionary = {}
var _advisor_cfg: Dictionary = {}
var _base_prices: Dictionary = {}
var _recipes_by_output: Dictionary = {}
var _good_tiers: Dictionary = {}
var _stagger_seed: int = 0
var _intel_provider: Variant = null

var _phases_initialized: bool = false
var _city_phases: Dictionary = {}
var _group_loss_history: Dictionary = {}
var _good_signal_history: Dictionary = {}
var _last_step_down_by_city_good: Dictionary = {}
var _last_step_up_by_city_good: Dictionary = {}
var _last_ws_full_or_start_by_city_good: Dictionary = {}
var _stats_by_city: Dictionary = {}
var _workshop_expansion_skip_reasons: Dictionary = {}
const BPS_DENOMINATOR: int = 10000

var _events: Array = []
var _band4_glut_throttled: Dictionary = {}
var _max_recorded_events: int = 0
var _d1_elapsed_usec_total: int = 0


func set_max_recorded_events(limit: int) -> void:
	_max_recorded_events = maxi(0, limit)
	if _max_recorded_events > 0 and _events.size() > _max_recorded_events:
		_events = _events.slice(_events.size() - _max_recorded_events)


func _append_event(ev: Dictionary) -> void:
	_events.append(ev)
	if _max_recorded_events > 0 and _events.size() > _max_recorded_events:
		_events = _events.slice(_events.size() - _max_recorded_events)


func _workshop_cash_cost_ratio_for_tier(tier: int) -> Array:
	var by_tier_v: Variant = _config.get("workshop_construction_cash_cost_ratio_of_materials_by_tier", null)
	if by_tier_v is Dictionary:
		var by_tier: Dictionary = by_tier_v as Dictionary
		if by_tier.has(tier):
			return by_tier[tier] as Array
		if by_tier.has(str(tier)):
			return by_tier[str(tier)] as Array
	return _config["construction_cash_cost_ratio_of_materials"] as Array


static func _new_city_stats(cid: String, phase_day: int) -> Dictionary:
	return {
		"city_id": cid,
		"review_phase_day": phase_day,
		"housing_started_total": 0,
		"housing_completed_total": 0,
		"housing_started_by_ring": {
			Construction.RING_INNER_CORE: 0,
			Construction.RING_CITY_OUTER: 0,
			Construction.RING_SUBURB: 0,
		},
		"housing_completed_by_ring": {
			Construction.RING_INNER_CORE: 0,
			Construction.RING_CITY_OUTER: 0,
			Construction.RING_SUBURB: 0,
		},
		"workshop_started_total": 0,
		"workshop_completed_total": 0,
		"workshop_started_by_tier": {1: 0, 2: 0, 3: 0},
		"workshop_completed_by_tier": {1: 0, 2: 0, 3: 0},
		"workshop_started_by_good": {},
		"workshop_mothballed_total": 0,
		"workshop_reopened_total": 0,
		"workshop_stopped_zero_total": 0,
		"workshop_mothballed_by_good": {},
		"workshop_reopened_by_good": {},
		"ping_pong_events": 0,
		"construction_cash_cost_raw": 0,
		"housing_wallet_gate_skips": 0,
		"workshop_wallet_gate_skips": 0,
	}


static func create(params: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	for rk in ["config", "base_prices", "recipes_by_output", "good_tiers", "stagger_seed"]:
		if not params.has(rk):
			return _fail_dict(ERR_KEY)
	if typeof(params["stagger_seed"]) != TYPE_INT:
		return _fail_dict(ERR_TYPE)

	var cfg_v: Variant = params["config"]
	var cfg: Dictionary
	if cfg_v is Dictionary and (cfg_v as Dictionary).has("high_price_ratio_of_base") and BigFrac.is_valid((cfg_v as Dictionary)["high_price_ratio_of_base"]):
		cfg = (cfg_v as Dictionary).duplicate(true)
	else:
		var cfg_res: Dictionary = make_config(cfg_v as Dictionary)
		if not cfg_res.get("ok", false):
			return cfg_res
		cfg = cfg_res["config"]

	var adv_res: Dictionary = to_merchant_advisor_config(cfg)
	if not adv_res.get("ok", false):
		return adv_res

	var bp_norm: Dictionary = {}
	var raw_bp: Dictionary = params["base_prices"]
	for gid_v in raw_bp:
		var bf: Array = _to_bf(raw_bp[gid_v])
		if bf.is_empty():
			return _fail_from_state()
		bp_norm[String(gid_v)] = bf

	var rec_norm: Dictionary = {}
	var raw_rec: Dictionary = params["recipes_by_output"]
	for gid_v in raw_rec:
		var r_item: Variant = raw_rec[gid_v]
		if r_item is Dictionary and (r_item as Dictionary).has("worker_class") and typeof((r_item as Dictionary)["worker_class"]) == TYPE_INT and (r_item as Dictionary).has("full_output_qty_raw"):
			rec_norm[String(gid_v)] = (r_item as Dictionary).duplicate(true)
		else:
			var bp_res: Dictionary = make_recipe_blueprint(r_item as Dictionary)
			if not bp_res.get("ok", false):
				return bp_res
			rec_norm[String(gid_v)] = bp_res["blueprint"]

	var tiers_norm: Dictionary = {}
	var raw_tiers: Dictionary = params["good_tiers"]
	for gid_v in raw_tiers:
		tiers_norm[String(gid_v)] = int(raw_tiers[gid_v])

	var inst = new()
	inst._config = cfg
	inst._advisor_cfg = adv_res["config"]
	inst._base_prices = bp_norm
	inst._recipes_by_output = rec_norm
	inst._good_tiers = tiers_norm
	inst._stagger_seed = int(params["stagger_seed"])
	var prov: Variant = params.get("intel_provider", null)
	inst._intel_provider = prov if prov != null else TraderIntel.RealtimeMarketIntelProvider.new()
	return {"ok": true, "engine": inst}


func config() -> Dictionary:
	return _config


func stagger_seed() -> int:
	return _stagger_seed


func events() -> Array:
	return _events.duplicate(true)


func d1_elapsed_usec_total() -> int:
	return _d1_elapsed_usec_total


func city_phases() -> Dictionary:
	var keys: Array = _city_phases.keys()
	keys.sort()
	var out: Dictionary = {}
	for k in keys:
		out[String(k)] = int(_city_phases[k])
	return out


func _get_city_stats(cid: String) -> Dictionary:
	if not _stats_by_city.has(cid):
		_stats_by_city[cid] = _new_city_stats(cid, int(_city_phases.get(cid, 0)))
	return _stats_by_city[cid]


## 方案 2R-1 層一跨語言對帳注入入口：顯式設定 16 城週檢相位。
func set_city_phases(phases: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var interval: int = int(_config["decision_interval_days"])
	var next_phases: Dictionary = {}
	var keys: Array = phases.keys()
	keys.sort()
	for k in keys:
		var cid: String = String(k)
		if cid.is_empty():
			return _fail_dict(ERR_VALUE)
		if typeof(phases[k]) != TYPE_INT:
			return _fail_dict(ERR_TYPE)
		var ph: int = int(phases[k])
		if ph < 0 or ph >= interval:
			return _fail_dict(ERR_VALUE)
		next_phases[cid] = ph
	_city_phases = next_phases
	_phases_initialized = true
	for cid in next_phases:
		var st: Dictionary = _get_city_stats(cid)
		st["review_phase_day"] = int(next_phases[cid])
	return {"ok": true, "phases": city_phases()}


## 方案 2R-1 原生純 64-bit 整數確定性打亂並均勻派定週檢日。
func initialize_phases(city_ids: Array) -> Dictionary:
	if _phases_initialized:
		return city_phases()
	_phases_initialized = true
	var ordered: Array = []
	for c in city_ids:
		ordered.append(String(c))
	ordered.sort()
	var rng: Dictionary = TraderIntel.make_rng(_stagger_seed)
	TraderIntel.rng_shuffle_inplace(rng, ordered)
	var interval: int = int(_config["decision_interval_days"])
	for idx in range(ordered.size()):
		var cid: String = String(ordered[idx])
		var phase: int = idx % interval
		_city_phases[cid] = phase
		var st: Dictionary = _get_city_stats(cid)
		st["review_phase_day"] = phase
	return city_phases()


func _record_ws_skip(cid: String, gid: String, reason: String) -> void:
	if not _workshop_expansion_skip_reasons.has(cid):
		_workshop_expansion_skip_reasons[cid] = {}
	var city_map: Dictionary = _workshop_expansion_skip_reasons[cid]
	if not city_map.has(gid):
		city_map[gid] = {}
	var good_map: Dictionary = city_map[gid]
	good_map[reason] = int(good_map.get(reason, 0)) + 1


func workshop_expansion_skip_reasons_snapshot() -> Dictionary:
	var out: Dictionary = {}
	var cids: Array = _workshop_expansion_skip_reasons.keys()
	cids.sort()
	for cid_v in cids:
		var cid: String = String(cid_v)
		var g_out: Dictionary = {}
		var gids: Array = (_workshop_expansion_skip_reasons[cid] as Dictionary).keys()
		gids.sort()
		for gid_v in gids:
			var gid: String = String(gid_v)
			var r_out: Dictionary = {}
			var r_keys: Array = (_workshop_expansion_skip_reasons[cid][gid] as Dictionary).keys()
			r_keys.sort()
			for rk_v in r_keys:
				var rk: String = String(rk_v)
				r_out[rk] = int(_workshop_expansion_skip_reasons[cid][gid][rk])
			g_out[gid] = r_out
		out[cid] = g_out
	return out


static func _sorted_int_map(src: Dictionary) -> Dictionary:
	var keys: Array = src.keys()
	keys.sort()
	var out: Dictionary = {}
	for k in keys:
		out[String(k)] = int(src[k])
	return out


func telemetry_snapshot() -> Dictionary:
	var h_started_by_ring: Dictionary = {
		Construction.RING_INNER_CORE: 0,
		Construction.RING_CITY_OUTER: 0,
		Construction.RING_SUBURB: 0,
	}
	var h_completed_by_ring: Dictionary = {
		Construction.RING_INNER_CORE: 0,
		Construction.RING_CITY_OUTER: 0,
		Construction.RING_SUBURB: 0,
	}
	var w_started_by_tier: Dictionary = {1: 0, 2: 0, 3: 0}
	var w_completed_by_tier: Dictionary = {1: 0, 2: 0, 3: 0}
	var w_started_by_good: Dictionary = {}
	var h_start: int = 0
	var h_comp: int = 0
	var w_start: int = 0
	var w_comp: int = 0
	var mb_tot: int = 0
	var re_tot: int = 0
	var stop_zero_tot: int = 0
	var pp_tot: int = 0
	var cash_raw: int = 0
	var by_city: Dictionary = {}

	var cids: Array = _stats_by_city.keys()
	cids.sort()
	for cid_v in cids:
		var cid: String = String(cid_v)
		var st: Dictionary = _stats_by_city[cid]
		var c_sum: Dictionary = {
			"city_id": cid,
			"review_phase_day": int(st["review_phase_day"]),
			"housing_started_total": int(st["housing_started_total"]),
			"housing_completed_total": int(st["housing_completed_total"]),
			"housing_started_by_ring": (st["housing_started_by_ring"] as Dictionary).duplicate(),
			"housing_completed_by_ring": (st["housing_completed_by_ring"] as Dictionary).duplicate(),
			"workshop_started_total": int(st["workshop_started_total"]),
			"workshop_completed_total": int(st["workshop_completed_total"]),
			"workshop_started_by_tier": (st["workshop_started_by_tier"] as Dictionary).duplicate(),
			"workshop_completed_by_tier": (st["workshop_completed_by_tier"] as Dictionary).duplicate(),
			"workshop_started_by_good": _sorted_int_map(st["workshop_started_by_good"]),
			"workshop_mothballed_total": int(st["workshop_mothballed_total"]),
			"workshop_reopened_total": int(st["workshop_reopened_total"]),
			"workshop_stopped_zero_total": int(st["workshop_stopped_zero_total"]),
			"workshop_mothballed_by_good": _sorted_int_map(st["workshop_mothballed_by_good"]),
			"workshop_reopened_by_good": _sorted_int_map(st["workshop_reopened_by_good"]),
			"ping_pong_events": int(st["ping_pong_events"]),
			"construction_cash_cost_raw": int(st["construction_cash_cost_raw"]),
			"housing_wallet_gate_skips": int(st["housing_wallet_gate_skips"]),
			"workshop_wallet_gate_skips": int(st["workshop_wallet_gate_skips"]),
		}
		by_city[cid] = c_sum
		h_start += int(c_sum["housing_started_total"])
		h_comp += int(c_sum["housing_completed_total"])
		w_start += int(c_sum["workshop_started_total"])
		w_comp += int(c_sum["workshop_completed_total"])
		mb_tot += int(c_sum["workshop_mothballed_total"])
		re_tot += int(c_sum["workshop_reopened_total"])
		stop_zero_tot += int(c_sum["workshop_stopped_zero_total"])
		pp_tot += int(c_sum["ping_pong_events"])
		cash_raw += int(c_sum["construction_cash_cost_raw"])
		for rk in c_sum["housing_started_by_ring"]:
			h_started_by_ring[rk] = int(h_started_by_ring.get(rk, 0)) + int(c_sum["housing_started_by_ring"][rk])
		for rk in c_sum["housing_completed_by_ring"]:
			h_completed_by_ring[rk] = int(h_completed_by_ring.get(rk, 0)) + int(c_sum["housing_completed_by_ring"][rk])
		for tk in c_sum["workshop_started_by_tier"]:
			w_started_by_tier[tk] = int(w_started_by_tier.get(tk, 0)) + int(c_sum["workshop_started_by_tier"][tk])
		for tk in c_sum["workshop_completed_by_tier"]:
			w_completed_by_tier[tk] = int(w_completed_by_tier.get(tk, 0)) + int(c_sum["workshop_completed_by_tier"][tk])
		for gk in c_sum["workshop_started_by_good"]:
			w_started_by_good[gk] = int(w_started_by_good.get(gk, 0)) + int(c_sum["workshop_started_by_good"][gk])

	return {
		"enabled": bool(_config["enabled"]),
		"decision_interval_days": int(_config["decision_interval_days"]),
		"stagger_seed": _stagger_seed,
		"housing_started_total": h_start,
		"housing_completed_total": h_comp,
		"housing_started_by_ring": h_started_by_ring,
		"housing_completed_by_ring": h_completed_by_ring,
		"workshop_started_total": w_start,
		"workshop_completed_total": w_comp,
		"workshop_started_by_tier": w_started_by_tier,
		"workshop_completed_by_tier": w_completed_by_tier,
		"workshop_started_by_good": _sorted_int_map(w_started_by_good),
		"workshop_mothballed_total": mb_tot,
		"workshop_reopened_total": re_tot,
		"workshop_stopped_zero_total": stop_zero_tot,
		"ping_pong_events": pp_tot,
		"construction_cash_cost_raw": cash_raw,
		"by_city": by_city,
		"d1_elapsed_usec_total": _d1_elapsed_usec_total,
	}


func _group_last_up_day(cid: String, gid: String, group_ws: Array) -> int:
	var ref: int = int((_last_step_up_by_city_good.get(cid, {}) as Dictionary).get(gid, 0))
	for ws_v in group_ws:
		var ws: SingleCitySimulation.WorkshopState = ws_v
		var reop: int = 0 if ws.last_reopened_day == null else int(ws.last_reopened_day)
		var ws_ref: int = maxi(ws.completed_day, reop)
		if ws_ref > ref:
			ref = ws_ref
	return ref


func _group_last_down_day(cid: String, gid: String, group_ws: Array) -> Variant:
	var ref: Variant = (_last_step_down_by_city_good.get(cid, {}) as Dictionary).get(gid, null)
	for ws_v in group_ws:
		var ws: SingleCitySimulation.WorkshopState = ws_v
		var cand: Variant = ws.last_throttled_day if ws.last_throttled_day != null else ws.last_mothballed_day
		if cand != null and (ref == null or int(cand) > int(ref)):
			ref = int(cand)
	return ref


func _market_price_bf(city: SingleCitySimulation, gid: String) -> Array:
	var mkt = city.market()
	var stock_raw: int = city.city_warehouse().quantity_of(gid)
	var ref_if: PackedInt64Array = mkt.pricing_reference_rate.get(gid, IntFrac.zero())
	return city.price_model().price_at_big(gid, stock_raw, ref_if, mkt.is_specialty(gid))


func _ref_consumption_bf(city: SingleCitySimulation, gid: String) -> Array:
	var ref_map: Dictionary = city.market().pricing_reference_rate
	if ref_map.has(gid):
		return BigFrac.from_int_frac(ref_map[gid])
	return BigFrac.zero()


func _record_daily_city_observations(
		city: SingleCitySimulation,
		day_index: int,
		pre_step9: Dictionary) -> void:
	var cid: String = city.city_id()
	var stats: Dictionary = _get_city_stats(cid)

	var cm_v: Variant = city.construction_manager()
	var comp_ids: Array = pre_step9.get("completed_project_ids", [])
	if cm_v != null and not comp_ids.is_empty():
		var cm: Construction = cm_v as Construction
		for pid_v in comp_ids:
			var proj: Dictionary = cm.get_project(String(pid_v))
			if proj.is_empty():
				continue
			if proj["kind"] == Construction.KIND_HOUSING and proj["housing_spec"] != null:
				var h_spec: Dictionary = proj["housing_spec"]
				var ring_val: String = String(h_spec["zone_ring"])
				stats["housing_completed_total"] = int(stats["housing_completed_total"]) + 1
				var h_comp_ring: Dictionary = stats["housing_completed_by_ring"]
				h_comp_ring[ring_val] = int(h_comp_ring.get(ring_val, 0)) + 1
				_append_event({
					"day_index": day_index,
					"city_id": cid,
					"kind": KIND_HOUSING_COMPLETED,
					"target_id": String(h_spec["building_id"]),
					"good_id": null,
					"tier": null,
					"zone_ring": ring_val,
					"cash_cost_raw": 0,
					"is_ping_pong": false,
					"capacity_ratio": null,
				})
			elif proj["kind"] == Construction.KIND_WORKSHOP and proj["workshop_spec"] != null:
				var w_spec: Dictionary = proj["workshop_spec"]
				var out_gid: String = String(w_spec["output_good_id"])
				var tier_i: int = int(_good_tiers.get(out_gid, DEFAULT_TIER))
				stats["workshop_completed_total"] = int(stats["workshop_completed_total"]) + 1
				var w_comp_tier: Dictionary = stats["workshop_completed_by_tier"]
				w_comp_tier[tier_i] = int(w_comp_tier.get(tier_i, 0)) + 1
				var owner_type_str: String = String((proj["owner_account"] as Array)[ACCT_TYPE_POS])
				if owner_type_str == SingleCitySimulation.ACCT_CITY_STR or owner_type_str == SingleCitySimulation.ACCT_CITY_LORD_STR:
					if not _last_ws_full_or_start_by_city_good.has(cid):
						_last_ws_full_or_start_by_city_good[cid] = {}
					var cd_map: Dictionary = _last_ws_full_or_start_by_city_good[cid]
					if not cd_map.has(out_gid) or day_index > int(cd_map[out_gid]):
						cd_map[out_gid] = day_index
				_append_event({
					"day_index": day_index,
					"city_id": cid,
					"kind": KIND_WORKSHOP_COMPLETED,
					"target_id": String(w_spec["workshop_id"]),
					"good_id": out_gid,
					"tier": tier_i,
					"zone_ring": null,
					"cash_cost_raw": 0,
					"is_ping_pong": false,
					"capacity_ratio": null,
				})

	var city_ws_by_good: Dictionary = {}
	var workers_by_good: Dictionary = {}
	var output_raw_by_good: Dictionary = {}
	var mat_cost_raw_by_good: Dictionary = {}
	var wages_raw_by_good: Dictionary = {}
	var mkt_rev_raw_by_good: Dictionary = {}
	var is_mkt_settled_by_good: Dictionary = {}

	var settlement_rep: Dictionary = pre_step9["settlement"]
	var group_summaries: Array = settlement_rep.get("workshop_group_summaries", [])
	if not group_summaries.is_empty():
		for ws_v in city.workshops():
			var ws: SingleCitySimulation.WorkshopState = ws_v
			if ws.is_city_owned():
				if not city_ws_by_good.has(ws.output_good_id):
					city_ws_by_good[ws.output_good_id] = []
				(city_ws_by_good[ws.output_good_id] as Array).append(ws)
		for gs_v in group_summaries:
			var gs: Dictionary = gs_v
			var acct_type: String = String((gs["owner_account"] as Array)[ACCT_TYPE_POS])
			if acct_type != SingleCitySimulation.ACCT_CITY_STR and acct_type != SingleCitySimulation.ACCT_CITY_LORD_STR:
				continue
			var gid: String = String(gs["output_good_id"])
			workers_by_good[gid] = int(workers_by_good.get(gid, 0)) + int(gs["locked_worker_days"])
			output_raw_by_good[gid] = int(output_raw_by_good.get(gid, 0)) + int(gs["output_qty_raw"])
			mat_cost_raw_by_good[gid] = int(mat_cost_raw_by_good.get(gid, 0)) + int(gs["material_cost_raw"])
			wages_raw_by_good[gid] = int(wages_raw_by_good.get(gid, 0)) + int(gs["wages_paid_raw"])
			if bool(gs["market_settled"]):
				is_mkt_settled_by_good[gid] = true
				mkt_rev_raw_by_good[gid] = int(mkt_rev_raw_by_good.get(gid, 0)) + int(gs["market_output_revenue_raw"])
	else:
		var ws_by_id: Dictionary = {}
		for ws_v in city.workshops():
			var ws: SingleCitySimulation.WorkshopState = ws_v
			ws_by_id[ws.workshop_id] = ws
			if ws.is_city_owned():
				if not city_ws_by_good.has(ws.output_good_id):
					city_ws_by_good[ws.output_good_id] = []
				(city_ws_by_good[ws.output_good_id] as Array).append(ws)
		for rec_v in settlement_rep.get("workshop_records", []):
			var rec: Dictionary = rec_v
			var wid: String = String(rec["workshop_id"])
			if not ws_by_id.has(wid):
				continue
			var ws_obj: SingleCitySimulation.WorkshopState = ws_by_id[wid]
			if not ws_obj.is_city_owned():
				continue
			var gid: String = String(rec["output_good_id"])
			workers_by_good[gid] = int(workers_by_good.get(gid, 0)) + int(rec["locked_workers"])
			output_raw_by_good[gid] = int(output_raw_by_good.get(gid, 0)) + int(rec["output_quantity"])
			mat_cost_raw_by_good[gid] = int(mat_cost_raw_by_good.get(gid, 0)) + int(rec["material_cost"])
			wages_raw_by_good[gid] = int(wages_raw_by_good.get(gid, 0)) + int(rec["wages_paid"])

	var loss_win: int = int(_config["loss_window_days"])
	if not _group_loss_history.has(cid):
		_group_loss_history[cid] = {}
	var city_loss_map: Dictionary = _group_loss_history[cid]
	var city_cfg: Dictionary = city.config()
	var qty_scale: int = int(city_cfg["qty_scale"])
	var money_scale: int = int(city_cfg["money_scale"])
	var locked_prices: Dictionary = pre_step9["locked_prices"]
	var land_rent_enabled: bool = bool(_config["land_rent_enabled"])
	var ws_land_rents: Dictionary = _config["workshop_land_rent_by_tier"]

	for gid_v in city_ws_by_good:
		var gid: String = String(gid_v)
		var group_ws: Array = city_ws_by_good[gid]
		if not city_loss_map.has(gid):
			city_loss_map[gid] = []
		var dq: Array = city_loss_map[gid]
		while not dq.is_empty() and int((dq[0] as Dictionary)["day_index"]) <= day_index - loss_win:
			dq.pop_front()
		if int(workers_by_good.get(gid, 0)) <= 0:
			continue

		var base_px: Array = _base_prices.get(gid, BigFrac.zero())
		var locked_px: Array = _to_bf(locked_prices[gid]) if locked_prices.has(gid) else base_px
		var out_raw: int = int(output_raw_by_good.get(gid, 0))
		var mat_raw: int = int(mat_cost_raw_by_good.get(gid, 0))
		var wages_raw: int = int(wages_raw_by_good.get(gid, 0))
		var out_frac: Array = BigFrac.make_ints(out_raw, qty_scale)
		var mat_cost: Array = BigFrac.make_ints(mat_raw, money_scale)
		var wages_frac: Array = BigFrac.make_ints(wages_raw, money_scale)
		var total_cost: Array = BigFrac.add(mat_cost, wages_frac)

		var revenue_frac: Array
		if bool(is_mkt_settled_by_good.get(gid, false)):
			revenue_frac = BigFrac.make_ints(int(mkt_rev_raw_by_good.get(gid, 0)), money_scale)
		else:
			revenue_frac = BigFrac.mul(out_frac, locked_px)

		var active_land_rent_frac: Array = BigFrac.zero()
		if land_rent_enabled:
			for ws_v in group_ws:
				var ws_obj2: SingleCitySimulation.WorkshopState = ws_v
				if not ws_obj2.is_mothballed and ws_land_rents.has(ws_obj2.tier):
					active_land_rent_frac = BigFrac.add(active_land_rent_frac, ws_land_rents[ws_obj2.tier])

		# L4D 護欄 G2：真實損益須扣入方案 A 每日定額地租
		var actual_profit: Array = BigFrac.sub(revenue_frac, BigFrac.add(total_cost, active_land_rent_frac))
		var days_since_up: int = day_index - _group_last_up_day(cid, gid, group_ws)
		var is_mild_loss: bool = (
			days_since_up > int(_config["workshop_post_start_grace_days"])
			and BigFrac.sign_of(actual_profit) < 0
		)

		var has_processing: bool = false
		for ws_v in group_ws:
			if not (ws_v as SingleCitySimulation.WorkshopState).full_input_demands.is_empty():
				has_processing = true
				break
		var is_severe_loss: bool = false
		if has_processing:
			if out_raw == 0 and wages_raw > 0:
				is_severe_loss = true
			elif BigFrac.sign_of(total_cost) > 0:
				var base_profit: Array = BigFrac.sub(BigFrac.mul(out_frac, base_px), total_cost)
				var base_margin: Array = BigFrac.div(base_profit, total_cost)
				if BigFrac.cmp(base_margin, _config["severe_loss_margin_threshold"]) < 0:
					is_severe_loss = true

		dq.append({
			"day_index": day_index,
			"actual_profit": actual_profit,
			"is_mild_loss": is_mild_loss,
			"is_severe_loss": is_severe_loss,
		})

	var obs_win: int = maxi(int(_config["signal_window_days"]), loss_win)
	if not _good_signal_history.has(cid):
		_good_signal_history[cid] = {}
	var city_sig: Dictionary = _good_signal_history[cid]
	var wh = city.city_warehouse()
	var mkt = city.market()
	for gid_s in city.tracked_goods():
		var gid: String = String(gid_s)
		if not city_sig.has(gid):
			city_sig[gid] = []
		var gdq: Array = city_sig[gid]
		while not gdq.is_empty() and int((gdq[0] as Dictionary)["day_index"]) <= day_index - obs_win:
			gdq.pop_front()
		gdq.append({
			"day_index": day_index,
			"price": _market_price_bf(city, gid),
			"band": mkt.current_band(gid),
			"stock_raw": wh.quantity_of(gid),
		})


func _hypothetical_price_and_days_for_workshop(
		city: SingleCitySimulation,
		good_id: String,
		extra_full_output_raw: int) -> Array:
	var city_cfg: Dictionary = city.config()
	var qty_scale: int = int(city_cfg["qty_scale"])
	var inact_prod_w: Array = BigFrac.from_int_frac(city_cfg["inactive_city_workshop_production_weight"])
	var min_ref_r: Array = BigFrac.from_int_frac(city_cfg["active_city_workshop_min_reference_ratio"])
	var local_prod_w: Array = BigFrac.from_int_frac(city_cfg["local_production_reference_weight"])

	var active_out: Array = BigFrac.zero()
	for ws_v in city.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if ws.is_city_owned() and not ws.is_mothballed and ws.output_good_id == good_id:
			var eff_ratio: Array
			if ws.active_workers == 0:
				eff_ratio = inact_prod_w
			else:
				eff_ratio = BigFrac.max_val(BigFrac.make_ints(ws.active_workers, ws.max_workers), min_ref_r)
			var full_out_bf: Array = BigFrac.make_ints(ws.full_output_qty_raw, qty_scale)
			active_out = BigFrac.add(active_out, BigFrac.mul(full_out_bf, eff_ratio))

	var extra_bf: Array = BigFrac.make_ints(extra_full_output_raw, qty_scale)
	var hyp_prod_ref: Array = BigFrac.mul(BigFrac.add(active_out, extra_bf), local_prod_w)
	var cur_ref: Array = _ref_consumption_bf(city, good_id)
	var hyp_ref: Array = BigFrac.max_val(cur_ref, hyp_prod_ref)
	if BigFrac.sign_of(hyp_ref) <= 0:
		hyp_ref = extra_bf

	var stock_raw: int = city.city_warehouse().quantity_of(good_id)
	var stock_bf: Array = BigFrac.make_ints(stock_raw, qty_scale)
	var hyp_stock_days: Array = BigFrac.div(stock_bf, hyp_ref) if BigFrac.sign_of(hyp_ref) > 0 else BigFrac.zero()
	var is_spec: bool = city.market().is_specialty(good_id)
	var eval_r: Array = city.price_model().eval_price_and_band_at_days_big(good_id, hyp_stock_days, is_spec)
	var hyp_price: Array = eval_r[0]
	return [hyp_ref, hyp_price, hyp_stock_days]


## L4D 護欄 G2：依保守原料口徑 max(本城當前市價, 基準價)＋工資＋方案 A 每日定額地租驗算毛利率。
func _passes_conservative_margin(
		city: SingleCitySimulation,
		worker_class: int,
		max_workers: int,
		full_output_qty_raw: int,
		full_input_demands: Array,
		expected_sell_price: Array,
		tier: int = DEFAULT_TIER) -> bool:
	var city_cfg: Dictionary = city.config()
	var qty_scale: int = int(city_cfg["qty_scale"])
	var input_cost: Array = BigFrac.zero()
	for inp_v in full_input_demands:
		var pair: Array = inp_v
		var inp_gid: String = String(pair[INPUT_GOOD_POS])
		var inp_qty_bf: Array = BigFrac.make_ints(int(pair[INPUT_QTY_POS]), qty_scale)
		var local_px: Array = _market_price_bf(city, inp_gid)
		var base_px: Array = _base_prices[inp_gid]
		var cons_px: Array = local_px if BigFrac.cmp(local_px, base_px) >= 0 else base_px
		input_cost = BigFrac.add(input_cost, BigFrac.mul(inp_qty_bf, cons_px))

	var wages_map: Dictionary = city_cfg["wages_by_class"]
	var wages: Array = BigFrac.mul(BigFrac.from_int(max_workers), wages_map[worker_class])
	var land_rent: Array = BigFrac.zero()
	if bool(_config["land_rent_enabled"]):
		var lr_map: Dictionary = _config["workshop_land_rent_by_tier"]
		if lr_map.has(tier):
			land_rent = lr_map[tier]
	var total_cost: Array = BigFrac.add(BigFrac.add(input_cost, wages), land_rent)
	if BigFrac.sign_of(total_cost) <= 0:
		return false
	var out_bf: Array = BigFrac.make_ints(full_output_qty_raw, qty_scale)
	var revenue: Array = BigFrac.mul(out_bf, expected_sell_price)
	var margin_ratio: Array = BigFrac.div(BigFrac.sub(revenue, total_cost), total_cost)
	return BigFrac.cmp(margin_ratio, _config["min_expansion_margin_ratio"]) >= 0


func _run_step9_1_capacity_step_down(
		city: SingleCitySimulation,
		day_index: int,
		ext_views: Dictionary) -> void:
	var cid: String = city.city_id()
	var stats: Dictionary = _get_city_stats(cid)
	var mild_grace_days: int = int(_config["workshop_post_start_grace_days"])
	var severe_grace_days: int = int(_config["workshop_severe_post_start_grace_days"])
	var cooldown_days: int = int(_config["workshop_mothball_cooldown_days"])
	var mild_trigger: int = int(_config["loss_days_trigger"])
	var severe_trigger: int = int(_config["severe_loss_days_trigger"])
	var loss_win: int = int(_config["loss_window_days"])
	var band_step: Array = _config["workshop_capacity_band_step"]

	var group_by_good: Dictionary = {}
	for ws_v in city.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if ws.is_city_owned():
			if not group_by_good.has(ws.output_good_id):
				group_by_good[ws.output_good_id] = []
			(group_by_good[ws.output_good_id] as Array).append(ws)

	var city_sig: Dictionary = _good_signal_history.get(cid, {})
	if not _group_loss_history.has(cid):
		_group_loss_history[cid] = {}
	var city_loss_map: Dictionary = _group_loss_history[cid]
	if not _last_step_down_by_city_good.has(cid):
		_last_step_down_by_city_good[cid] = {}
	var step_down_map: Dictionary = _last_step_down_by_city_good[cid]
	var step_up_map: Dictionary = _last_step_up_by_city_good.get(cid, {})
	var qty_scale: int = int(city.config()["qty_scale"])
	var zero_bf: Array = BigFrac.zero()

	var gids: Array = group_by_good.keys()
	gids.sort()
	for gid_v in gids:
		var gid: String = String(gid_v)
		var group_ws: Array = group_by_good[gid]
		var cur_ratio: Array = zero_bf
		for ws_v in group_ws:
			var r_bf: Array = (ws_v as SingleCitySimulation.WorkshopState).effective_capacity_ratio()
			if BigFrac.cmp(r_bf, cur_ratio) > 0:
				cur_ratio = r_bf
		if BigFrac.sign_of(cur_ratio) <= 0:
			continue

		var pf_enabled: bool = bool(_config.get("price_floor_stop_bleed_enabled", false))
		var dq: Array = city_loss_map.get(gid, [])
		if dq.is_empty() and not pf_enabled:
			continue

		var days_since_up: int = day_index - _group_last_up_day(cid, gid, group_ws)
		var has_processing: bool = false
		for ws_v in group_ws:
			if not (ws_v as SingleCitySimulation.WorkshopState).full_input_demands.is_empty():
				has_processing = true
				break

		var severe_days: int = 0
		for pt_v in dq:
			if bool((pt_v as Dictionary)["is_severe_loss"]):
				severe_days += 1
		var severe_track_ok: bool = (
			not dq.is_empty()
			and has_processing
			and days_since_up >= severe_grace_days
			and severe_days >= severe_trigger
		)

		var local_band: int = city.market().current_band(gid)
		var local_price_pf: Array = _market_price_bf(city, gid)
		var base_px_pf: Array = _base_prices.get(gid, zero_bf)
		var cur_ref: Array = _ref_consumption_bf(city, gid)
		var cur_stock_frac: Array = BigFrac.make_ints(city.city_warehouse().quantity_of(gid), qty_scale)
		var extreme_glut: bool = (
			(BigFrac.sign_of(cur_ref) <= 0 and BigFrac.sign_of(cur_stock_frac) > 0)
			or (
				BigFrac.sign_of(cur_ref) > 0
				and BigFrac.cmp(BigFrac.div(cur_stock_frac, cur_ref), _config["mothball_extreme_glut_stock_days"]) > 0
			)
		)
		var ext_view: Dictionary = ext_views[gid]

		var new_ratio: Variant = null
		if severe_track_ok:
			var ws_tier: int = int(_good_tiers.get(gid, DEFAULT_TIER))
			if ws_tier >= 2:
				var gdq_s4: Array = city_sig.get(gid, [])
				var band_pts_s4: Array = []
				for pt_v4 in gdq_s4:
					var pt4: Dictionary = pt_v4
					if int(pt4["day_index"]) > day_index - loss_win:
						band_pts_s4.append(pt4)
				var all_band4_s4: bool = true
				for pt_v4b in band_pts_s4:
					if int((pt_v4b as Dictionary)["band"]) != Pricing.BAND_4_GLUT:
						all_band4_s4 = false
						break
				var chronic_band4_s4: bool = (
					local_band == Pricing.BAND_4_GLUT
					and band_pts_s4.size() >= loss_win
					and all_band4_s4
				)
				var quadrant_s4: String = MerchantAdvisor.classify_good_quadrant(
					local_band, extreme_glut, false, false, ext_view
				)
				if quadrant_s4 != MerchantAdvisor.QUADRANT_TRUE_GLUT and not chronic_band4_s4:
					# G33 軌道 ④ 火種底線：2/3 階加工廠非真過剩且非連續 4 級時保留 20%（一檔）火種與原料採購訊號
					new_ratio = band_step
				else:
					new_ratio = zero_bf
			else:
				new_ratio = zero_bf
		else:
			var last_down: Variant = _group_last_down_day(cid, gid, group_ws)
			var price_floor_bleed_ok: bool = false
			if pf_enabled and BigFrac.sign_of(base_px_pf) > 0:
				var pf_grace: int = int(_config.get("price_floor_stop_bleed_grace_days", 14))
				var pf_cd: int = int(_config.get("price_floor_stop_bleed_cooldown_days", 14))
				var pf_days_trig: int = int(_config.get("price_floor_stop_bleed_days_trigger", 10))
				var pf_ratio_bf: Array = _config["price_floor_stop_bleed_ratio_of_base"]
				var pf_min_sd_bf: Array = _config["price_floor_stop_bleed_min_stock_days"]
				var floor_line: Array = BigFrac.mul(base_px_pf, pf_ratio_bf)
				var stock_above_pf: bool = (
					(BigFrac.sign_of(cur_ref) <= 0 and BigFrac.sign_of(cur_stock_frac) > 0)
					or (
						BigFrac.sign_of(cur_ref) > 0
						and BigFrac.cmp(BigFrac.div(cur_stock_frac, cur_ref), pf_min_sd_bf) > 0
					)
				)
				if (
					days_since_up >= pf_grace
					and (last_down == null or (day_index - int(last_down)) >= pf_cd)
					and BigFrac.cmp(local_price_pf, floor_line) <= 0
					and stock_above_pf
				):
					var gdq_pf: Array = city_sig.get(gid, [])
					var floor_days: int = 0
					for pt_pf_v in gdq_pf:
						var pt_pf: Dictionary = pt_pf_v
						if int(pt_pf["day_index"]) > day_index - loss_win:
							var pt_px_bf: Array = _to_bf(pt_pf["price"])
							if not pt_px_bf.is_empty() and BigFrac.cmp(pt_px_bf, floor_line) <= 0:
								floor_days += 1
					if floor_days >= pf_days_trig:
						price_floor_bleed_ok = true
			if not price_floor_bleed_ok:
				if dq.is_empty():
					continue
				if last_down != null and (day_index - int(last_down)) < cooldown_days:
					continue
				if days_since_up < mild_grace_days:
					continue
				var mild_days: int = 0
				for pt_v in dq:
					if bool((pt_v as Dictionary)["is_mild_loss"]):
						mild_days += 1
				if mild_days < mild_trigger:
					continue

				var reserve_money_raw: int = Pricing.big_frac_to_money_raw(
					_config["city_wallet_safety_reserve"] as Array,
					int(city.config()["money_scale"]),
					FixedPoint.MoneyRounding.CITY_RECEIVES
				)
				var sl_enabled: bool = bool(_config.get("workshop_cash_distress_stop_loss_enabled", true))
				var bypass_days: int = int(_config.get("workshop_chronic_loss_bypass_glut_days", 14))
				var lord_acct_sl: Array = city.city_lord_account()
				var lord_idx_sl: int = city.ledger().find_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(lord_acct_sl[ACCT_TYPE_POS])), String(lord_acct_sl[1]))
				var city_lord_cash_distressed: bool = (
					sl_enabled
					and bool(_config["city_wallet_gate_enabled"])
					and lord_idx_sl >= 0
					and city.ledger().balance_of(lord_idx_sl) < reserve_money_raw
				)
				var chronic_actual_loss_bypass: bool = (
					sl_enabled
					and bypass_days > 0
					and mild_days >= bypass_days
					and local_band != Pricing.BAND_0_CRITICAL
					and local_band != Pricing.BAND_1_SHORTAGE
					and not bool(ext_view["consumer_is_shortage"])
				)
				if not (city_lord_cash_distressed or chronic_actual_loss_bypass):
					var gdq_full: Array = city_sig.get(gid, [])
					var band_pts: Array = []
					for pt_v in gdq_full:
						var pt: Dictionary = pt_v
						if int(pt["day_index"]) > day_index - loss_win:
							band_pts.append(pt)
					var all_band4: bool = true
					for pt_v in band_pts:
						if int((pt_v as Dictionary)["band"]) != Pricing.BAND_4_GLUT:
							all_band4 = false
							break
					var chronic_band4_glut: bool = (
						local_band == Pricing.BAND_4_GLUT
						and band_pts.size() >= loss_win
						and all_band4
					)
					if not chronic_band4_glut:
						continue

					var quadrant: String = MerchantAdvisor.classify_good_quadrant(
						local_band, extreme_glut, false, false, ext_view
					)
					if quadrant != MerchantAdvisor.QUADRANT_TRUE_GLUT:
						continue
			new_ratio = BigFrac.max_val(zero_bf, BigFrac.sub(cur_ratio, band_step))

		if new_ratio == null or BigFrac.cmp(new_ratio as Array, cur_ratio) >= 0:
			continue
		var new_ratio_bf: Array = new_ratio as Array
		city.set_owner_good_capacity_ratio(city.city_lord_account(), gid, new_ratio_bf, day_index)
		if not city_loss_map.has(gid):
			city_loss_map[gid] = []
		(city_loss_map[gid] as Array).clear()
		step_down_map[gid] = day_index

		var last_up_ev: Variant = step_up_map.get(gid, null)
		var was_stepped_up_recently: bool = (
			last_up_ev != null
			and (day_index - int(last_up_ev)) <= int(_config["ping_pong_window_days"])
		)
		stats["workshop_mothballed_total"] = int(stats["workshop_mothballed_total"]) + 1
		var mb_by_good: Dictionary = stats["workshop_mothballed_by_good"]
		mb_by_good[gid] = int(mb_by_good.get(gid, 0)) + 1
		if BigFrac.is_zero(new_ratio_bf):
			stats["workshop_stopped_zero_total"] = int(stats["workshop_stopped_zero_total"]) + 1
		if was_stepped_up_recently:
			stats["ping_pong_events"] = int(stats["ping_pong_events"]) + 1
		_append_event({
			"day_index": day_index,
			"city_id": cid,
			"kind": KIND_WORKSHOP_MOTHBALLED,
			"target_id": "%s:%s" % [cid, gid],
			"good_id": gid,
			"tier": int(_good_tiers.get(gid, DEFAULT_TIER)),
			"zone_ring": null,
			"cash_cost_raw": 0,
			"is_ping_pong": was_stepped_up_recently,
			"capacity_ratio": new_ratio_bf,
		})


func _run_step9_2_capacity_step_up(
		city: SingleCitySimulation,
		day_index: int,
		ext_views: Dictionary) -> void:
	var cid: String = city.city_id()
	var stats: Dictionary = _get_city_stats(cid)
	var reopen_cd: int = int(_config["workshop_reopen_cooldown_days"])
	var emergency_cd: int = int(_config["workshop_t1_emergency_reopen_cooldown_days"])
	var min_buf: Array = _config["reopen_min_input_buffer_days"]
	var band_step: Array = _config["workshop_capacity_band_step"]

	var group_by_good: Dictionary = {}
	for ws_v in city.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if ws.is_city_owned():
			if not group_by_good.has(ws.output_good_id):
				group_by_good[ws.output_good_id] = []
			(group_by_good[ws.output_good_id] as Array).append(ws)

	if not _group_loss_history.has(cid):
		_group_loss_history[cid] = {}
	var city_loss_map: Dictionary = _group_loss_history[cid]
	if not _last_step_up_by_city_good.has(cid):
		_last_step_up_by_city_good[cid] = {}
	var step_up_map: Dictionary = _last_step_up_by_city_good[cid]
	var step_down_map: Dictionary = _last_step_down_by_city_good.get(cid, {})
	if not _last_ws_full_or_start_by_city_good.has(cid):
		_last_ws_full_or_start_by_city_good[cid] = {}
	var full_cd_map: Dictionary = _last_ws_full_or_start_by_city_good[cid]

	var zero_bf: Array = BigFrac.zero()
	var one_bf: Array = BigFrac.one()
	var qty_scale: int = int(city.config()["qty_scale"])
	var wh = city.city_warehouse()

	var gids: Array = group_by_good.keys()
	gids.sort()
	for gid_v in gids:
		var gid: String = String(gid_v)
		var group_ws: Array = group_by_good[gid]
		var cur_ratio: Array = zero_bf
		for ws_v in group_ws:
			var r_bf: Array = (ws_v as SingleCitySimulation.WorkshopState).effective_capacity_ratio()
			if BigFrac.cmp(r_bf, cur_ratio) > 0:
				cur_ratio = r_bf
		if BigFrac.cmp(cur_ratio, one_bf) >= 0:
			continue

		var real_band: int = city.market().current_band(gid)
		var real_price: Array = _market_price_bf(city, gid)
		var cur_ref: Array = _ref_consumption_bf(city, gid)
		if real_band == Pricing.BAND_4_GLUT or BigFrac.sign_of(cur_ref) <= 0:
			continue
		if bool(_config.get("price_floor_stop_bleed_enabled", false)) and real_band != Pricing.BAND_0_CRITICAL:
			var pf_reopen_min_r: Array = _config.get("price_floor_reopen_min_price_ratio_of_base", zero_bf)
			var pf_base_re: Array = _base_prices.get(gid, zero_bf)
			if BigFrac.sign_of(pf_reopen_min_r) > 0 and BigFrac.sign_of(pf_base_re) > 0:
				if BigFrac.cmp(real_price, BigFrac.mul(pf_base_re, pf_reopen_min_r)) < 0:
					continue

		var has_processing: bool = false
		for ws_v in group_ws:
			if not (ws_v as SingleCitySimulation.WorkshopState).full_input_demands.is_empty():
				has_processing = true
				break
		var is_t1_no_input: bool = not has_processing

		var eff_cd: int
		if BigFrac.is_zero(cur_ratio):
			eff_cd = emergency_cd if (is_t1_no_input and real_band == Pricing.BAND_0_CRITICAL) else reopen_cd
		else:
			eff_cd = emergency_cd if (real_band == Pricing.BAND_0_CRITICAL or real_band == Pricing.BAND_1_SHORTAGE) else reopen_cd

		var last_down: Variant = _group_last_down_day(cid, gid, group_ws)
		var last_up_ev: Variant = step_up_map.get(gid, null)
		var last_change: Variant = last_down
		if last_up_ev != null and (last_change == null or int(last_up_ev) > int(last_change)):
			last_change = int(last_up_ev)
		if last_change == null:
			last_change = step_down_map.get(gid, null)
		if last_change != null and (day_index - int(last_change)) < eff_cd:
			continue

		var next_ratio: Array = BigFrac.min_val(one_bf, BigFrac.add(cur_ratio, band_step))

		var sum_inp_raw: Dictionary = {}
		for ws_v in group_ws:
			for pair_v in (ws_v as SingleCitySimulation.WorkshopState).full_input_demands:
				var pair: Array = pair_v
				var igid: String = String(pair[INPUT_GOOD_POS])
				sum_inp_raw[igid] = int(sum_inp_raw.get(igid, 0)) + int(pair[INPUT_QTY_POS])

		var inputs_ready: bool = true
		for igid_v in sum_inp_raw:
			var igid: String = String(igid_v)
			var full_inp_bf: Array = BigFrac.make_ints(int(sum_inp_raw[igid]), qty_scale)
			var needed_buf: Array = BigFrac.mul(BigFrac.mul(full_inp_bf, next_ratio), min_buf)
			var wh_bf: Array = BigFrac.make_ints(wh.quantity_of(igid), qty_scale)
			if BigFrac.cmp(wh_bf, needed_buf) < 0:
				inputs_ready = false
				break
		if not inputs_ready:
			continue

		var rep_ws: SingleCitySimulation.WorkshopState = group_ws[0]
		if not _passes_conservative_margin(
			city,
			rep_ws.worker_class,
			rep_ws.max_workers,
			rep_ws.full_output_qty_raw,
			rep_ws.full_input_demands,
			real_price,
			rep_ws.tier
		):
			continue

		var real_stock_days: Array = BigFrac.div(BigFrac.make_ints(wh.quantity_of(gid), qty_scale), cur_ref)
		var ext_view: Dictionary = ext_views[gid]
		var local_destock_ok: bool = BigFrac.cmp(real_stock_days, _config["reopen_local_max_stock_days"]) <= 0
		var export_early_ok: bool = (
			bool(ext_view["consumer_is_shortage"])
			and not bool(ext_view["producer_is_glutted"])
			and BigFrac.cmp(real_stock_days, _config["reopen_export_max_stock_days"]) <= 0
		)
		if not (local_destock_ok or export_early_ok):
			continue

		city.set_owner_good_capacity_ratio(city.city_lord_account(), gid, next_ratio, day_index)
		if not city_loss_map.has(gid):
			city_loss_map[gid] = []
		(city_loss_map[gid] as Array).clear()
		step_up_map[gid] = day_index
		if BigFrac.cmp(next_ratio, one_bf) >= 0:
			full_cd_map[gid] = day_index

		stats["workshop_reopened_total"] = int(stats["workshop_reopened_total"]) + 1
		var re_by_good: Dictionary = stats["workshop_reopened_by_good"]
		re_by_good[gid] = int(re_by_good.get(gid, 0)) + 1
		_append_event({
			"day_index": day_index,
			"city_id": cid,
			"kind": KIND_WORKSHOP_REOPENED,
			"target_id": "%s:%s" % [cid, gid],
			"good_id": gid,
			"tier": int(_good_tiers.get(gid, DEFAULT_TIER)),
			"zone_ring": null,
			"cash_cost_raw": 0,
			"is_ping_pong": false,
			"capacity_ratio": next_ratio,
		})


func _run_step9_3_housing_expansion(city: SingleCitySimulation, day_index: int) -> void:
	var cm_v: Variant = city.construction_manager()
	if cm_v == null:
		return
	var cm: Construction = cm_v as Construction
	var city_cfg: Dictionary = city.config()
	var pop_cfg: Dictionary = city_cfg["population_flow_config"]
	var sats: Dictionary = city.satisfactions()
	var poor_sat: Array = sats[Settlement.ResidentClass.POOR]
	var mig_thresh: Array = pop_cfg["migration_threshold"]
	if BigFrac.cmp(poor_sat, mig_thresh) <= 0:
		return
	if cm.has_gathering_city_housing():
		return
	var fallback_ratio_v: Variant = _config.get("lord_fallback_housing_occupancy_ratio", null)
	var use_fallback_net: bool = fallback_ratio_v != null
	if use_fallback_net and cm.has_in_progress_merchant_housing():
		return

	var total_pop: int = city.total_population()
	var potential_beds: int = city.total_beds() + cm.counted_in_progress_housing_beds()
	if potential_beds > 0:
		var actual_occ: Array = BigFrac.make_ints(total_pop, potential_beds)
		var min_occ_req: Array = _config["housing_min_actual_occupancy_ratio"]
		if use_fallback_net and BigFrac.cmp(fallback_ratio_v as Array, min_occ_req) > 0:
			min_occ_req = fallback_ratio_v as Array
		if BigFrac.cmp(actual_occ, min_occ_req) < 0:
			return

	var open_poor_vac: int = 0
	var employed_poor: int = 0
	for ws_v in city.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if ws.worker_class == Settlement.ResidentClass.POOR:
			var act: int = ws.active_workers
			employed_poor += act
			if not ws.is_mothballed:
				var vac: int = ws.effective_max_workers() - act
				if vac > 0:
					open_poor_vac += vac
	var in_prog_poor_vac: int = int(cm.counted_in_progress_workshop_vacancies_by_class().get(Settlement.ResidentClass.POOR, 0))
	var pops: Dictionary = city.populations()
	var unemployed_poor: int = maxi(0, int(pops.get(Settlement.ResidentClass.POOR, 0)) - employed_poor)
	var net_ext_poor_vac: int = maxi(0, open_poor_vac + in_prog_poor_vac - unemployed_poor)

	var max_mig_horizon: int = _floor_fraction_to_int(
		BigFrac.mul(
			BigFrac.mul(BigFrac.sub(poor_sat, mig_thresh), pop_cfg["migration_speed_per_point"]),
			BigFrac.from_int(int(_config["housing_lookahead_days"]))
		)
	)
	var projected_pop: int = total_pop + mini(net_ext_poor_vac, max_mig_horizon)

	var qty_scale: int = int(city_cfg["qty_scale"])
	var money_scale: int = int(city_cfg["money_scale"])
	var h_mats: Dictionary = _config["housing_build_materials"]
	var req_mats: Dictionary = {}
	for gid_v in h_mats:
		req_mats[String(gid_v)] = _bf_to_scaled_int(h_mats[gid_v], qty_scale, true)

	var cash_ratio: Array = (
		_config["housing_construction_cash_cost_ratio_of_materials"]
		if _config["housing_construction_cash_cost_ratio_of_materials"] != null
		else _config["construction_cash_cost_ratio_of_materials"]
	)
	var cash_cost_raw: int = compute_cash_cost_raw(h_mats, _base_prices, cash_ratio, money_scale)

	var cid: String = city.city_id()
	var stats: Dictionary = _get_city_stats(cid)
	var trigger_ratio: Array = _config["housing_occupancy_trigger_ratio"]
	if use_fallback_net and BigFrac.cmp(fallback_ratio_v as Array, trigger_ratio) > 0:
		trigger_ratio = fallback_ratio_v as Array
	var started_now: int = 0
	var max_new: int = int(_config["housing_max_new_per_review"])
	var lord_acct: Array = city.city_lord_account()
	var led: Ledger = city.ledger()
	var lord_idx: int = led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(lord_acct[ACCT_TYPE_POS])), String(lord_acct[1]))
	var reserve_raw: int = _bf_to_scaled_int(_config["city_wallet_safety_reserve"], money_scale, true)
	var wallet_gate: bool = bool(_config["city_wallet_gate_enabled"])

	while (
		(max_new == UNLIMITED_HOUSING_PER_REVIEW or started_now < max_new)
		and not cm.has_gathering_city_housing()
		and (potential_beds == 0 or BigFrac.cmp(BigFrac.make_ints(projected_pop, potential_beds), trigger_ratio) >= 0)
	):
		if wallet_gate:
			if led.balance_of(lord_idx) < (cash_cost_raw + reserve_raw):
				stats["housing_wallet_gate_skips"] = int(stats["housing_wallet_gate_skips"]) + 1
				break
		var start_res: Dictionary = city.start_housing_construction({
			"owner_account": lord_acct,
			"owner_warehouse": city.city_warehouse(),
			"beds": int(_config["housing_standard_beds"]),
			"required_materials": req_mats,
			"base_prices": _base_prices,
			"total_build_days": int(_config["housing_build_days"]),
			"cash_cost_raw": cash_cost_raw,
			"round_index": day_index,
			"prefer_outer_suburb": use_fallback_net,
		})
		if not start_res.get("ok", false):
			break
		var proj: Dictionary = start_res["project"]
		var h_spec: Dictionary = proj["housing_spec"]
		var ring_val: String = String(h_spec["zone_ring"])
		potential_beds += int(h_spec["beds"])
		started_now += 1
		stats["housing_started_total"] = int(stats["housing_started_total"]) + 1
		var h_start_ring: Dictionary = stats["housing_started_by_ring"]
		h_start_ring[ring_val] = int(h_start_ring.get(ring_val, 0)) + 1
		stats["construction_cash_cost_raw"] = int(stats["construction_cash_cost_raw"]) + cash_cost_raw
		_append_event({
			"day_index": day_index,
			"city_id": cid,
			"kind": KIND_HOUSING_STARTED,
			"target_id": String(proj["project_id"]),
			"good_id": null,
			"tier": null,
			"zone_ring": ring_val,
			"cash_cost_raw": cash_cost_raw,
			"is_ping_pong": false,
			"capacity_ratio": null,
		})


func _run_step9_4_workshop_expansion(
		city: SingleCitySimulation,
		day_index: int,
		ext_views: Dictionary) -> void:
	var cm_v: Variant = city.construction_manager()
	if cm_v == null:
		return
	var cm: Construction = cm_v as Construction
	var cid: String = city.city_id()
	var stats: Dictionary = _get_city_stats(cid)

	var employed_by_class: Dictionary = {}
	var open_vac_by_class: Dictionary = {}
	for cls in Settlement.EMPLOYABLE_CLASSES:
		employed_by_class[cls] = 0
		open_vac_by_class[cls] = 0

	var city_ws_by_good: Dictionary = {}
	for ws_v in city.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		var wcls: int = ws.worker_class
		var act: int = ws.active_workers
		employed_by_class[wcls] = int(employed_by_class[wcls]) + act
		if not ws.is_mothballed:
			var vac: int = ws.effective_max_workers() - act
			if vac > 0:
				open_vac_by_class[wcls] = int(open_vac_by_class[wcls]) + vac
		if ws.is_city_owned():
			if not city_ws_by_good.has(ws.output_good_id):
				city_ws_by_good[ws.output_good_id] = []
			(city_ws_by_good[ws.output_good_id] as Array).append(ws)

	var pops: Dictionary = city.populations()
	var unemployed_by_class: Dictionary = {}
	var in_prog_vac: Dictionary = cm.counted_in_progress_workshop_vacancies_by_class()
	var committed_vac_by_class: Dictionary = {}
	for cls in Settlement.EMPLOYABLE_CLASSES:
		unemployed_by_class[cls] = maxi(0, int(pops.get(cls, 0)) - int(employed_by_class[cls]))
		committed_vac_by_class[cls] = int(open_vac_by_class[cls]) + int(in_prog_vac.get(cls, 0))

	var city_sig: Dictionary = _good_signal_history.get(cid, {})
	var city_loss_map: Dictionary = _group_loss_history.get(cid, {})
	var full_cd_map: Dictionary = _last_ws_full_or_start_by_city_good.get(cid, {})
	var candidates: Array = []

	var city_cfg: Dictionary = city.config()
	var qty_scale: int = int(city_cfg["qty_scale"])
	var money_scale: int = int(city_cfg["money_scale"])
	var one_bf: Array = BigFrac.one()
	var zero_bf: Array = BigFrac.zero()
	var wh = city.city_warehouse()
	var mkt = city.market()

	var spec_goods: Array = city.specialty_goods().keys()
	spec_goods.sort()
	for gid_v in spec_goods:
		var gid: String = String(gid_v)
		if not _recipes_by_output.has(gid):
			continue
		var bp: Dictionary = _recipes_by_output[gid]
		if not bool(_config.get("lord_allow_higher_tier_workshops", true)) and int(bp.get("tier", DEFAULT_TIER)) > DEFAULT_TIER:
			_record_ws_skip(cid, gid, "lord_t1_only")
			continue
		var city_ws_for_good: Array = city_ws_by_good.get(gid, [])

		if not city_ws_for_good.is_empty():
			var cur_ratio: Array = zero_bf
			for ws_v in city_ws_for_good:
				var r_bf: Array = (ws_v as SingleCitySimulation.WorkshopState).effective_capacity_ratio()
				if BigFrac.cmp(r_bf, cur_ratio) > 0:
					cur_ratio = r_bf
			if BigFrac.cmp(cur_ratio, one_bf) < 0:
				_record_ws_skip(cid, gid, "not_full_capacity")
				continue

		if cm.has_in_progress_city_workshop_for_good(gid):
			_record_ws_skip(cid, gid, "already_building")
			continue

		var local_band: int = mkt.current_band(gid)
		var local_price: Array = _market_price_bf(city, gid)
		var base_px: Array = _base_prices[gid]

		if cm.has_rival_building_workshop_for_good(gid) and local_band != Pricing.BAND_0_CRITICAL and local_band != Pricing.BAND_1_SHORTAGE:
			_record_ws_skip(cid, gid, "rival_building")
			continue

		var hot_target: Array = BigFrac.mul(base_px, _config["hot_shortage_price_ratio_of_base"])
		var is_hot_shortage: bool = (
			(local_band == Pricing.BAND_0_CRITICAL or local_band == Pricing.BAND_1_SHORTAGE)
			and BigFrac.cmp(local_price, hot_target) >= 0
		)
		var eff_cd: int = (
			int(_config["workshop_hot_expansion_cooldown_days"])
			if is_hot_shortage
			else int(_config["workshop_expansion_cooldown_days"])
		)
		var last_event_day: Variant = full_cd_map.get(gid, null)
		for ws_v in city_ws_for_good:
			var ws: SingleCitySimulation.WorkshopState = ws_v
			var reop: int = 0 if ws.last_reopened_day == null else int(ws.last_reopened_day)
			var ws_ref: int = maxi(ws.completed_day, reop)
			if last_event_day == null or ws_ref > int(last_event_day):
				last_event_day = ws_ref
		if last_event_day != null and (day_index - int(last_event_day)) < eff_cd:
			_record_ws_skip(cid, gid, "cooldown")
			continue

		var sig_win: int = int(_config["signal_window_days"])
		if not city_ws_for_good.is_empty():
			var sum_active: int = 0
			var sum_cap: int = 0
			for ws_v in city_ws_for_good:
				var ws: SingleCitySimulation.WorkshopState = ws_v
				sum_active += ws.active_workers
				sum_cap += ws.effective_max_workers()
			if sum_cap <= 0 or BigFrac.cmp(BigFrac.make_ints(sum_active, sum_cap), _config["existing_workshop_min_occupancy_ratio"]) < 0:
				_record_ws_skip(cid, gid, "low_occupancy")
				continue
			var gdq_loss: Array = city_loss_map.get(gid, [])
			if not gdq_loss.is_empty():
				var recent_profit_sum: Array = zero_bf
				var has_recent: bool = false
				for pt_v in gdq_loss:
					var pt: Dictionary = pt_v
					if int(pt["day_index"]) > day_index - sig_win:
						has_recent = true
						recent_profit_sum = BigFrac.add(recent_profit_sum, pt["actual_profit"])
				if has_recent and BigFrac.sign_of(recent_profit_sum) < 0:
					_record_ws_skip(cid, gid, "recent_loss")
					continue

		var high_px_line: Array = BigFrac.mul(base_px, _config["high_price_ratio_of_base"])
		var gdq_full: Array = city_sig.get(gid, [])
		var hist: Array = []
		for pt_v in gdq_full:
			var pt: Dictionary = pt_v
			if int(pt["day_index"]) > day_index - sig_win:
				hist.append(pt)

		var avg_local_px: Array
		var band01_days: int = 0
		var net_decreasing: bool = false
		if not hist.is_empty():
			var px_sum: Array = zero_bf
			for pt_v in hist:
				var pt: Dictionary = pt_v
				px_sum = BigFrac.add(px_sum, pt["price"])
				var pb: int = int(pt["band"])
				if pb == Pricing.BAND_0_CRITICAL or pb == Pricing.BAND_1_SHORTAGE:
					band01_days += 1
			avg_local_px = BigFrac.div(px_sum, BigFrac.from_int(hist.size()))
			net_decreasing = (
				hist.size() >= MIN_HIST_TREND_POINTS
				and int((hist[hist.size() - 1] as Dictionary)["stock_raw"]) < int((hist[0] as Dictionary)["stock_raw"])
			)
		else:
			avg_local_px = local_price
			band01_days = 1 if (local_band == Pricing.BAND_0_CRITICAL or local_band == Pricing.BAND_1_SHORTAGE) else 0

		var cur_ref: Array = _ref_consumption_bf(city, gid)
		var cur_stock_frac: Array = BigFrac.make_ints(wh.quantity_of(gid), qty_scale)
		var has_cur_stock_days: bool = BigFrac.sign_of(cur_ref) > 0
		var cur_stock_days: Array = BigFrac.div(cur_stock_frac, cur_ref) if has_cur_stock_days else zero_bf

		var local_tight_ok: bool = BigFrac.cmp(avg_local_px, high_px_line) >= 0
		if not local_tight_ok and not hist.is_empty():
			if BigFrac.cmp(BigFrac.make_ints(band01_days, hist.size()), _config["local_shortage_band_day_ratio"]) > 0:
				local_tight_ok = true
		if (
			not local_tight_ok
			and has_cur_stock_days
			and BigFrac.cmp(cur_stock_days, _config["local_tight_stock_days"]) <= 0
			and net_decreasing
			and BigFrac.cmp(local_price, base_px) >= 0
		):
			local_tight_ok = true

		var ext_view: Dictionary = ext_views[gid]
		if not city_ws_for_good.is_empty():
			if not local_tight_ok:
				_record_ws_skip(cid, gid, "not_locally_tight")
				continue
			if bool(ext_view["producer_is_glutted"]) and local_band != Pricing.BAND_0_CRITICAL and local_band != Pricing.BAND_1_SHORTAGE:
				_record_ws_skip(cid, gid, "producer_glut")
				continue
		else:
			if day_index < int(_config["startup_zero_to_one_warmup_days"]) and local_band != Pricing.BAND_0_CRITICAL and local_band != Pricing.BAND_1_SHORTAGE:
				_record_ws_skip(cid, gid, "startup_warmup")
				continue
			var eff_local_days: Array
			if has_cur_stock_days:
				eff_local_days = cur_stock_days
			else:
				var hyp_r: Array = _hypothetical_price_and_days_for_workshop(city, gid, int(bp["full_output_qty_raw"]))
				eff_local_days = hyp_r[2]
			var startup_ext_ok: bool = (
				bool(ext_view["consumer_is_shortage"])
				and not bool(ext_view["producer_is_glutted"])
				and BigFrac.cmp(eff_local_days, _config["export_local_max_stock_days"]) <= 0
			)
			if not (local_tight_ok or startup_ext_ok):
				_record_ws_skip(cid, gid, "startup_no_demand")
				continue

		var upstream_blocked: bool = false
		for inp_v in bp["full_input_demands"]:
			var inp_gid: String = String((inp_v as Array)[INPUT_GOOD_POS])
			var inp_local_band: int = mkt.current_band(inp_gid)
			if inp_local_band == Pricing.BAND_0_CRITICAL:
				upstream_blocked = true
				break
			if ext_views.has(inp_gid):
				var inp_ext: Dictionary = ext_views[inp_gid]
				if bool(inp_ext["producer_all_band0_critical"]) and inp_local_band != Pricing.BAND_3_SURPLUS and inp_local_band != Pricing.BAND_4_GLUT:
					upstream_blocked = true
					break
		if upstream_blocked:
			_record_ws_skip(cid, gid, "upstream_shortage")
			continue

		var expected_sell_px: Array
		if not city_ws_for_good.is_empty():
			expected_sell_px = local_price
		else:
			var hyp_r2: Array = _hypothetical_price_and_days_for_workshop(city, gid, int(bp["full_output_qty_raw"]))
			expected_sell_px = hyp_r2[1]

		if not _passes_conservative_margin(
			city,
			int(bp["worker_class"]),
			int(bp["max_workers"]),
			int(bp["full_output_qty_raw"]),
			bp["full_input_demands"],
			expected_sell_px,
			int(bp["tier"])
		):
			_record_ws_skip(cid, gid, "margin_too_low")
			continue

		var priority: Array = MerchantAdvisor.compute_expansion_priority_score(
			avg_local_px, base_px, ext_view, _advisor_cfg
		)
		candidates.append([priority, gid, bp])

	if candidates.is_empty():
		return

	candidates.sort_custom(func(a: Array, b: Array) -> bool:
		var c: int = BigFrac.cmp(a[0], b[0])
		if c != 0:
			return c > 0
		return String(a[1]) < String(b[1]))

	var pop_cfg: Dictionary = city_cfg["population_flow_config"]
	var sat_cfg: Dictionary = city_cfg["satisfaction_config"]
	var sats: Dictionary = city.satisfactions()
	var total_pop: int = city.total_population()
	var potential_beds: int = city.total_beds() + cm.counted_in_progress_housing_beds()
	var lord_acct: Array = city.city_lord_account()
	var led: Ledger = city.ledger()
	var lord_idx: int = led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(lord_acct[ACCT_TYPE_POS])), String(lord_acct[1]))
	var reserve_raw: int = _bf_to_scaled_int(_config["city_wallet_safety_reserve"], money_scale, true)
	var wallet_gate: bool = bool(_config["city_wallet_gate_enabled"])
	var ws_mats_map: Dictionary = _config["workshop_build_materials_by_tier"]

	for item_v in candidates:
		var item: Array = item_v
		var gid: String = String(item[1])
		var bp: Dictionary = item[2]
		var cls: int = int(bp["worker_class"])
		var net_unemployed: int = int(unemployed_by_class[cls]) - int(committed_vac_by_class[cls])
		var labor_ok: bool = net_unemployed > 0

		if not labor_ok:
			if cls == Settlement.ResidentClass.POOR:
				var committed_poor_deficit: int = maxi(0, int(committed_vac_by_class[cls]) - int(unemployed_by_class[cls]))
				var free_beds_after: int = potential_beds - total_pop - committed_poor_deficit
				labor_ok = (
					free_beds_after > 0
					and BigFrac.cmp(sats[Settlement.ResidentClass.POOR], pop_cfg["migration_threshold"]) > 0
				)
			else:
				var lower_cls: int = (
					Settlement.ResidentClass.POOR
					if cls == Settlement.ResidentClass.MIDDLE
					else Settlement.ResidentClass.MIDDLE
				)
				if BigFrac.cmp(sats[lower_cls], sat_cfg["sat_max"]) >= 0:
					var lower_pop: int = int(pops.get(lower_cls, 0))
					var projected_upgrades: int = _floor_fraction_to_int(
						BigFrac.mul(
							BigFrac.mul(BigFrac.from_int(lower_pop), pop_cfg["daily_upgrade_rate_cap"]),
							BigFrac.from_int(int(_config["upgrade_base_lookahead_days"]))
						)
					)
					var committed_deficit: int = maxi(0, int(committed_vac_by_class[cls]) - int(unemployed_by_class[cls]))
					if (projected_upgrades - committed_deficit) >= int(_config["upgrade_base_min_people"]):
						labor_ok = true

		if not labor_ok:
			_record_ws_skip(cid, gid, "no_labor")
			continue

		var bp_tier: int = int(bp["tier"])
		var raw_mats: Dictionary = ws_mats_map[bp_tier]
		var req_mats: Dictionary = {}
		for m_gid_v in raw_mats:
			req_mats[String(m_gid_v)] = _bf_to_scaled_int(raw_mats[m_gid_v], qty_scale, true)
		var cash_cost_raw: int = compute_cash_cost_raw(
			raw_mats, _base_prices, _workshop_cash_cost_ratio_for_tier(bp_tier), money_scale
		)

		if wallet_gate:
			if led.balance_of(lord_idx) < (cash_cost_raw + reserve_raw):
				stats["workshop_wallet_gate_skips"] = int(stats["workshop_wallet_gate_skips"]) + 1
				_record_ws_skip(cid, gid, "city_wallet_gate")
				continue

		var start_res: Dictionary = city.start_workshop_construction({
			"owner_account": lord_acct,
			"owner_warehouse": city.city_warehouse(),
			"worker_class": cls,
			"max_workers": int(bp["max_workers"]),
			"output_good_id": String(bp["output_good_id"]),
			"full_output_qty_raw": int(bp["full_output_qty_raw"]),
			"full_input_demands": bp["full_input_demands"],
			"required_materials": req_mats,
			"base_prices": _base_prices,
			"total_build_days": int(_config["workshop_build_days"]),
			"cash_cost_raw": cash_cost_raw,
			"round_index": day_index,
			"recipe_id": String(bp["recipe_id"]),
			"tier": bp_tier,
		})
		if not start_res.get("ok", false):
			continue
		var proj: Dictionary = start_res["project"]
		_record_ws_skip(cid, gid, "approved")
		committed_vac_by_class[cls] = int(committed_vac_by_class[cls]) + int(bp["max_workers"])
		stats["workshop_started_total"] = int(stats["workshop_started_total"]) + 1
		var w_start_tier: Dictionary = stats["workshop_started_by_tier"]
		w_start_tier[bp_tier] = int(w_start_tier.get(bp_tier, 0)) + 1
		var w_start_good: Dictionary = stats["workshop_started_by_good"]
		w_start_good[gid] = int(w_start_good.get(gid, 0)) + 1
		stats["construction_cash_cost_raw"] = int(stats["construction_cash_cost_raw"]) + cash_cost_raw
		_append_event({
			"day_index": day_index,
			"city_id": cid,
			"kind": KIND_WORKSHOP_STARTED,
			"target_id": String(proj["project_id"]),
			"good_id": gid,
			"tier": bp_tier,
			"zone_ring": Construction.RING_SUBURB,
			"cash_cost_raw": cash_cost_raw,
			"is_ping_pong": false,
			"capacity_ratio": null,
		})


static func _resolve_city_sim(world_ctx: Dictionary, cid: String) -> SingleCitySimulation:
	if world_ctx.has("city_sims") and (world_ctx["city_sims"] as Dictionary).has(cid):
		return (world_ctx["city_sims"] as Dictionary)[cid] as SingleCitySimulation
	var c_entry: Variant = (world_ctx["cities"] as Dictionary)[cid]
	if c_entry is SingleCitySimulation:
		return c_entry as SingleCitySimulation
	return (c_entry as Dictionary)["sim"] as SingleCitySimulation


static func _sorted_city_ids_from_ctx(world_ctx: Dictionary) -> Array:
	var c_map: Dictionary = world_ctx["city_sims"] if world_ctx.has("city_sims") else world_ctx["cities"]
	var ids: Array = c_map.keys()
	ids.sort()
	var out: Array = []
	for id_v in ids:
		out.append(String(id_v))
	return out


static func _build_intel_world_ctx(world_ctx: Dictionary, city_ids: Array) -> Dictionary:
	if world_ctx.has("intel_world_ctx"):
		return world_ctx["intel_world_ctx"]
	var cities_map: Dictionary = world_ctx["cities"]
	if not city_ids.is_empty():
		var sample: Variant = cities_map[city_ids[0]]
		if sample is Dictionary and (sample as Dictionary).has("market"):
			return world_ctx
	var synth_cities: Dictionary = {}
	var qty_scale: int = 1
	var money_scale: int = 1
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		var c: SingleCitySimulation = _resolve_city_sim(world_ctx, cid)
		qty_scale = int(c.config()["qty_scale"])
		money_scale = int(c.config()["money_scale"])
		synth_cities[cid] = {
			"market": c.market(),
			"city_warehouse": c.city_warehouse(),
			"buy_order_book": c.buy_order_book(),
			"tracked_goods": c.tracked_goods(),
			"active_daily_production_by_good": c.active_daily_production_by_good(),
			"total_population": c.total_population(),
			"active_workshop_counts_by_good": c.active_workshop_counts_by_good(),
		}
	return {
		"cities": synth_cities,
		"config": {"qty_scale": qty_scale, "money_scale": money_scale},
	}


static func _unwrap_intel_map(raw_res: Variant) -> Dictionary:
	if not (raw_res is Dictionary):
		return {}
	var d: Dictionary = raw_res
	if d.has("ok") and d.has("intel_by_city"):
		return d["intel_by_city"] as Dictionary
	if d.has("ok") and d.has("intels"):
		return d["intels"] as Dictionary
	return d


## 針對處於 Band 4 地板價且庫存超過觸發門檻（預設 60 天；零消耗特產採 60 × 日滿產能）之貨物，
## 僅將 CITY_LORD / CITY 自營且未封存之工坊自動調降至目標開工率（預設 50%／5000 bps）。
## 庫存回落至嚴格低於恢復門檻（預設 35 天或 35 × 日滿產能）時恢復至 100%。
## 豁免名單（band4_glut_exempt_goods）內貨物絕不降載，若先前曾降載亦自動恢復。
## PLAYER 與 TRADER 工坊 100% 豁免；已封存工坊不覆寫。
func apply_band4_glut_auto_throttle(city: SingleCitySimulation, day_index: int) -> Array:
	if not bool(_config.get("band4_glut_throttle_enabled", false)):
		return []
	var cid: String = city.city_id()
	if not _band4_glut_throttled.has(cid):
		_band4_glut_throttled[cid] = {}
	var throttled_map: Dictionary = _band4_glut_throttled[cid] as Dictionary
	var exempt_map: Dictionary = {}
	for eg_v in (_config.get("band4_glut_exempt_goods", []) as Array):
		exempt_map[String(eg_v)] = true
	var rate_bps: int = int(_config.get("band4_glut_throttle_output_rate_bps", 5000))
	var target_ratio_bf: Array = BigFrac.make_ints(rate_bps, BPS_DENOMINATOR)
	var trig_days_bf: Array = BigFrac.from_int(int(_config.get("band4_glut_throttle_trigger_stock_days", 60)))
	var recov_days_bf: Array = BigFrac.from_int(int(_config.get("band4_glut_throttle_recover_stock_days", 35)))
	var zero_mult_bf: Array = BigFrac.from_int(int(_config.get("band4_glut_throttle_zero_consume_daily_output_mult", 60)))
	var changed_goods: Array = []

	var city_ws_by_good: Dictionary = {}
	for ws_v in city.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if not ws.is_city_owned():
			continue
		if not city_ws_by_good.has(ws.output_good_id):
			city_ws_by_good[ws.output_good_id] = []
		(city_ws_by_good[ws.output_good_id] as Array).append(ws)

	var good_keys: Array = city_ws_by_good.keys()
	good_keys.sort()
	var mkt: Variant = city.market()
	var qty_scale: int = city.city_warehouse().qty_scale
	for gid_v in good_keys:
		var gid: String = String(gid_v)
		var group_ws: Array = city_ws_by_good[gid] as Array
		var active_ws: Array = []
		for ws_v in group_ws:
			var ws: SingleCitySimulation.WorkshopState = ws_v
			if not ws.is_mothballed:
				active_ws.append(ws)
		if active_ws.is_empty():
			throttled_map.erase(gid)
			continue
		if exempt_map.has(gid):
			if throttled_map.has(gid):
				var did_restore_ex: bool = false
				for ws_v in active_ws:
					var ws: SingleCitySimulation.WorkshopState = ws_v
					if BigFrac.eq(ws.effective_capacity_ratio(), target_ratio_bf):
						city.set_workshop_capacity_ratio(ws.workshop_id, BigFrac.one(), day_index)
						did_restore_ex = true
				throttled_map.erase(gid)
				if did_restore_ex:
					changed_goods.append(gid)
			continue
		var stock_bf: Array = BigFrac.make_ints(city.city_warehouse().quantity_of(gid), qty_scale)
		var daily_cons_bf: Array = _to_bf(mkt.daily_consumption.get(gid, IntFrac.zero()))
		var trigger_stock_bf: Array
		var recover_stock_bf: Array
		if BigFrac.sign_of(daily_cons_bf) > 0:
			trigger_stock_bf = BigFrac.mul(daily_cons_bf, trig_days_bf)
			recover_stock_bf = BigFrac.mul(daily_cons_bf, recov_days_bf)
		else:
			var out_cap_bf: Array = BigFrac.zero()
			for ws_v in group_ws:
				var ws: SingleCitySimulation.WorkshopState = ws_v
				out_cap_bf = BigFrac.add(out_cap_bf, BigFrac.make_ints(ws.full_output_qty_raw, qty_scale))
			trigger_stock_bf = BigFrac.mul(out_cap_bf, zero_mult_bf)
			recover_stock_bf = BigFrac.mul(out_cap_bf, recov_days_bf)

		if not throttled_map.has(gid):
			var local_band: int = int(mkt.current_band(gid))
			if local_band == Pricing.BAND_4_GLUT and BigFrac.sign_of(trigger_stock_bf) > 0 and BigFrac.cmp(stock_bf, trigger_stock_bf) > 0:
				var did_throttle: bool = false
				for ws_v in active_ws:
					var ws: SingleCitySimulation.WorkshopState = ws_v
					if BigFrac.cmp(ws.effective_capacity_ratio(), target_ratio_bf) > 0:
						city.set_workshop_capacity_ratio(ws.workshop_id, target_ratio_bf, day_index)
						did_throttle = true
				if did_throttle:
					throttled_map[gid] = true
					changed_goods.append(gid)
		else:
			if BigFrac.cmp(stock_bf, recover_stock_bf) < 0:
				var did_restore: bool = false
				for ws_v in active_ws:
					var ws: SingleCitySimulation.WorkshopState = ws_v
					if BigFrac.eq(ws.effective_capacity_ratio(), target_ratio_bf):
						city.set_workshop_capacity_ratio(ws.workshop_id, BigFrac.one(), day_index)
						did_restore = true
				throttled_map.erase(gid)
				if did_restore:
					changed_goods.append(gid)
	return changed_goods


## 每日結算步驟 9：記錄營運損益與市況，執行超額直購與 Band 4 自動降載，再依排定相位對到期城市執行 20% 檔位調控與擴建。
func on_daily_settlement_step9(
		world_ctx: Dictionary,
		day_index: int,
		pre_step9_by_city: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var t_start: int = Time.get_ticks_usec()
	var city_ids: Array = _sorted_city_ids_from_ctx(world_ctx)
	if not _phases_initialized:
		initialize_phases(city_ids)

	var money_scale: int = int(world_ctx.get("money_scale", (world_ctx.get("config", {}) as Dictionary).get("money_scale", 100)))
	var safety_reserve_raw: int = 0
	if bool(_config.get("city_wallet_gate_enabled", false)):
		safety_reserve_raw = _bf_to_scaled_int(_config["city_wallet_safety_reserve"], money_scale, true)

	var step9_events: Array = []
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		var city: SingleCitySimulation = _resolve_city_sim(world_ctx, cid)
		_record_daily_city_observations(city, day_index, pre_step9_by_city[cid])
		if bool(_config.get("excess_market_direct_buy_enabled", false)):
			city.settle_excess_market_direct_buys(
				day_index,
				_config.get("excess_market_direct_buy_max_base_ratio", BigFrac.one()),
				safety_reserve_raw,
				step9_events
			)
		if bool(_config.get("band4_glut_throttle_enabled", false)):
			apply_band4_glut_auto_throttle(city, day_index)

	if not bool(_config["enabled"]):
		_d1_elapsed_usec_total += maxi(0, Time.get_ticks_usec() - t_start)
		return {"ok": true, "accounting_events": step9_events}

	var interval: int = int(_config["decision_interval_days"])
	var due_cities: Array = []
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		if ((day_index - DAY_OFFSET_ONE) % interval) == int(_city_phases[cid]):
			due_cities.append(cid)
	if due_cities.is_empty():
		_d1_elapsed_usec_total += maxi(0, Time.get_ticks_usec() - t_start)
		return {"ok": true, "accounting_events": step9_events}

	var ticks_per_day: int = int(world_ctx.get("ticks_per_day", (world_ctx.get("config", {}) as Dictionary).get("ticks_per_day", DEFAULT_TICKS_PER_DAY)))
	var current_tick: int = int(world_ctx.get("current_tick", 0))
	var max_age_ticks: int = int(_config["intel_max_age_days"]) * ticks_per_day
	var intel_world_ctx: Dictionary = _build_intel_world_ctx(world_ctx, city_ids)
	var is_realtime: bool = _intel_provider is TraderIntel.RealtimeMarketIntelProvider
	var shared_raw_intel: Variant = null
	if is_realtime:
		shared_raw_intel = _unwrap_intel_map(
			(_intel_provider as Object).call("get_all_city_intel", intel_world_ctx, String(due_cities[0]), current_tick)
		)

	for cid_v in due_cities:
		var cid: String = String(cid_v)
		var city: SingleCitySimulation = _resolve_city_sim(world_ctx, cid)
		if city.construction_manager() == null:
			continue
		var raw_intels: Dictionary
		if shared_raw_intel != null:
			raw_intels = shared_raw_intel as Dictionary
		else:
			raw_intels = _unwrap_intel_map(
				(_intel_provider as Object).call("get_all_city_intel", intel_world_ctx, cid, current_tick)
			)
		var fresh_res: Dictionary = MerchantAdvisor.filter_fresh_external_intels(
			raw_intels, cid, current_tick, max_age_ticks
		)
		if not fresh_res.get("ok", false):
			_d1_elapsed_usec_total += maxi(0, Time.get_ticks_usec() - t_start)
			return fresh_res
		var fresh_ext: Dictionary = fresh_res["intels"]

		var goods_set: Dictionary = {}
		for gid_s in city.tracked_goods():
			goods_set[String(gid_s)] = true
		for ws_v in city.workshops():
			var ws: SingleCitySimulation.WorkshopState = ws_v
			if ws.is_city_owned():
				goods_set[ws.output_good_id] = true
				for inp_v in ws.full_input_demands:
					goods_set[String((inp_v as Array)[INPUT_GOOD_POS])] = true
		for sg_v in city.specialty_goods():
			var sg: String = String(sg_v)
			goods_set[sg] = true
			if _recipes_by_output.has(sg):
				var bp: Dictionary = _recipes_by_output[sg]
				for inp_v in bp["full_input_demands"]:
					goods_set[String((inp_v as Array)[INPUT_GOOD_POS])] = true

		var goods_list: Array = goods_set.keys()
		goods_list.sort()
		var ext_views: Dictionary = {}
		for gid_v in goods_list:
			var gid: String = String(gid_v)
			if _base_prices.has(gid):
				ext_views[gid] = MerchantAdvisor.analyze_external_good_view(
					gid, _base_prices[gid], fresh_ext, _advisor_cfg
				)

		_run_step9_1_capacity_step_down(city, day_index, ext_views)
		_run_step9_2_capacity_step_up(city, day_index, ext_views)
		_run_step9_3_housing_expansion(city, day_index)
		_run_step9_4_workshop_expansion(city, day_index, ext_views)

	_d1_elapsed_usec_total += maxi(0, Time.get_ticks_usec() - t_start)
	return {"ok": true, "accounting_events": step9_events}


static func _ce_pack_bf(bf: Array) -> Array:
	var rbf: Array = BigFrac.make(bf[0] as PackedInt64Array, bf[1] as PackedInt64Array)
	var n: PackedInt64Array = rbf[0]
	var d: PackedInt64Array = rbf[1]
	var nv: Variant = int(n[0]) * int(n[1]) if (n.size() == 2 and int(n[1]) <= Int128Math.INT64_MAX) else n.duplicate()
	var dv: Variant = int(d[0]) * int(d[1]) if (d.size() == 2 and int(d[1]) <= Int128Math.INT64_MAX) else d.duplicate()
	return [nv, dv]


static func _ce_unpack_bf(nv: Variant, dv: Variant) -> Array:
	var nb: PackedInt64Array = BigInt.from_int(int(nv)) if typeof(nv) == TYPE_INT else (nv as PackedInt64Array)
	var db: PackedInt64Array = BigInt.from_int(int(dv)) if typeof(dv) == TYPE_INT else (dv as PackedInt64Array)
	return BigFrac.make(nb, db)


func export_save_state() -> Dictionary:
	var gl_out: Dictionary = {}
	for cid in _group_loss_history:
		var cmap: Dictionary = _group_loss_history[cid]
		var cmap_out: Dictionary = {}
		for gk in cmap:
			var dq: Array = cmap[gk]
			if dq.is_empty():
				continue
			var rows: Array = []
			rows.resize(dq.size())
			for i in range(dq.size()):
				var rec: Dictionary = dq[i]
				var pp: Array = _ce_pack_bf(rec["actual_profit"] as Array)
				rows[i] = [int(rec["day_index"]), pp[0], pp[1], 1 if bool(rec["is_mild_loss"]) else 0, 1 if bool(rec["is_severe_loss"]) else 0]
			cmap_out[gk] = rows
		if not cmap_out.is_empty():
			gl_out[cid] = cmap_out
	var gs_out: Dictionary = {}
	for cid in _good_signal_history:
		var smap: Dictionary = _good_signal_history[cid]
		var smap_out: Dictionary = {}
		for gid in smap:
			var gdq: Array = smap[gid]
			if gdq.is_empty():
				continue
			var srows: Array = []
			srows.resize(gdq.size() * 5)
			for i in range(gdq.size()):
				var srec: Dictionary = gdq[i]
				var sp: Array = _ce_pack_bf(srec["price"] as Array)
				var b_off: int = i * 5
				srows[b_off] = int(srec["day_index"])
				srows[b_off + 1] = sp[0]
				srows[b_off + 2] = sp[1]
				srows[b_off + 3] = int(srec["band"])
				srows[b_off + 4] = int(srec["stock_raw"])
			smap_out[gid] = srows
		if not smap_out.is_empty():
			gs_out[cid] = smap_out
	return {
		"stagger_seed": _stagger_seed,
		"phases_initialized": _phases_initialized,
		"city_phases": _city_phases.duplicate(true),
		"group_loss_history": gl_out,
		"good_signal_history": gs_out,
		"last_step_down_by_city_good": _last_step_down_by_city_good.duplicate(true),
		"last_step_up_by_city_good": _last_step_up_by_city_good.duplicate(true),
		"last_ws_full_or_start_by_city_good": _last_ws_full_or_start_by_city_good.duplicate(true),
		"stats_by_city": _stats_by_city.duplicate(true),
		"workshop_expansion_skip_reasons": _workshop_expansion_skip_reasons.duplicate(true),
		"band4_glut_throttled": _band4_glut_throttled.duplicate(true),
		"events": _events.duplicate(true),
		"max_recorded_events": _max_recorded_events,
	}


func restore_save_state(st: Dictionary) -> Dictionary:
	_stagger_seed = int(st["stagger_seed"])
	_phases_initialized = bool(st["phases_initialized"])
	_city_phases = (st["city_phases"] as Dictionary).duplicate(true)
	_group_loss_history = {}
	var gl_in: Dictionary = st.get("group_loss_history", {}) as Dictionary
	for cid in gl_in:
		var cmap_in: Dictionary = gl_in[cid]
		var cmap_out: Dictionary = {}
		for gk in cmap_in:
			var dq_in: Array = cmap_in[gk]
			var dq_out: Array = []
			dq_out.resize(dq_in.size())
			for i in range(dq_in.size()):
				var entry: Variant = dq_in[i]
				if entry is Array:
					var ea: Array = entry
					dq_out[i] = {
						"day_index": int(ea[0]),
						"actual_profit": _ce_unpack_bf(ea[1], ea[2]),
						"is_mild_loss": int(ea[3]) != 0,
						"is_severe_loss": int(ea[4]) != 0,
					}
				else:
					dq_out[i] = (entry as Dictionary).duplicate(true)
			cmap_out[gk] = dq_out
		_group_loss_history[cid] = cmap_out
	_good_signal_history = {}
	var gs_in: Dictionary = st.get("good_signal_history", {}) as Dictionary
	for cid in gs_in:
		var smap_in: Dictionary = gs_in[cid]
		var smap_out: Dictionary = {}
		for gid in smap_in:
			var gdq_in: Array = smap_in[gid]
			var gdq_out: Array = []
			if not gdq_in.is_empty() and not (gdq_in[0] is Array) and not (gdq_in[0] is Dictionary):
				var cnt: int = gdq_in.size() / 5
				gdq_out.resize(cnt)
				for i in range(cnt):
					var bo: int = i * 5
					gdq_out[i] = {
						"day_index": int(gdq_in[bo]),
						"price": _ce_unpack_bf(gdq_in[bo + 1], gdq_in[bo + 2]),
						"band": int(gdq_in[bo + 3]),
						"stock_raw": int(gdq_in[bo + 4]),
					}
			else:
				gdq_out.resize(gdq_in.size())
				for i in range(gdq_in.size()):
					var sentry: Variant = gdq_in[i]
					if sentry is Array:
						var sa: Array = sentry
						gdq_out[i] = {
							"day_index": int(sa[0]),
							"price": _ce_unpack_bf(sa[1], sa[2]),
							"band": int(sa[3]),
							"stock_raw": int(sa[4]),
						}
					else:
						gdq_out[i] = (sentry as Dictionary).duplicate(true)
			smap_out[gid] = gdq_out
		_good_signal_history[cid] = smap_out
	_last_step_down_by_city_good = (st["last_step_down_by_city_good"] as Dictionary).duplicate(true)
	_last_step_up_by_city_good = (st["last_step_up_by_city_good"] as Dictionary).duplicate(true)
	_last_ws_full_or_start_by_city_good = (st["last_ws_full_or_start_by_city_good"] as Dictionary).duplicate(true)
	_stats_by_city = (st["stats_by_city"] as Dictionary).duplicate(true)
	_workshop_expansion_skip_reasons = (st["workshop_expansion_skip_reasons"] as Dictionary).duplicate(true)
	var b4_in: Variant = st.get("band4_glut_throttled", {})
	_band4_glut_throttled = (b4_in as Dictionary).duplicate(true) if b4_in is Dictionary else {}
	_events = (st["events"] as Array).duplicate(true)
	_max_recorded_events = int(st["max_recorded_events"])
	_d1_elapsed_usec_total = 0
	return {"ok": true}
