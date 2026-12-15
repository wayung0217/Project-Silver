extends RefCounted
## 高級商人跨城情報過濾、產地×銷地交叉判讀與四象限統一決策顧問（對應 Python silver_sim/merchant_advisor.py）。
## 核心紀律：100% 零 float；加權均價、比例門檻與優先分全程採 BigFrac。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")

## 統一四象限判定（含平穩觀望區，1:1 對齊 MarketQuadrant Enum）。
const QUADRANT_TRUE_TIGHT: String = "true_tight"
const QUADRANT_SHIPPING_BOTTLENECK: String = "shipping_bottleneck"
const QUADRANT_TRUE_GLUT: String = "true_glut"
const QUADRANT_INPUT_DISTRESS: String = "input_distress"
const QUADRANT_EQUILIBRIUM: String = "equilibrium"

## 預設最小外港樣本門檻（用途：未指定時回退；實際一律以集中參數傳入；來源：merchant_advisor.py L44-45 規格已定）。
const DEFAULT_MIN_EXTERNAL_PORTS: int = 1
const MIN_RATIO_ONE: int = 1
const MIN_ALLOWED_PORT_SAMPLES: int = 1

const ERR_VALUE: String = "ValueError"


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


## 檢核並建構 MerchantAdvisorConfig（嚴格驗證範圍，零 magic number）。
static func make_config(raw: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var one_bf: Array = BigFrac.one()
	var zero_bf: Array = BigFrac.zero()

	var high_px_ratio: Array = _parse_bf(raw["high_price_ratio_of_base"])
	if high_px_ratio.is_empty() or BigFrac.cmp(high_px_ratio, one_bf) < 0:
		return _fail_res(ERR_VALUE)
	var hot_px_ratio: Array = _parse_bf(raw["hot_shortage_price_ratio_of_base"])
	if hot_px_ratio.is_empty() or BigFrac.cmp(hot_px_ratio, one_bf) < 0:
		return _fail_res(ERR_VALUE)
	var local_band_day_ratio: Array = _parse_bf(raw["local_shortage_band_day_ratio"])
	if local_band_day_ratio.is_empty() or BigFrac.cmp(local_band_day_ratio, zero_bf) <= 0 or BigFrac.cmp(local_band_day_ratio, one_bf) > 0:
		return _fail_res(ERR_VALUE)
	var local_tight_days: Array = _parse_bf(raw["local_tight_stock_days"])
	if local_tight_days.is_empty() or BigFrac.sign_of(local_tight_days) < 0:
		return _fail_res(ERR_VALUE)
	var export_max_days: Array = _parse_bf(raw["export_local_max_stock_days"])
	if export_max_days.is_empty() or BigFrac.sign_of(export_max_days) < 0:
		return _fail_res(ERR_VALUE)
	var ext_short_ratio: Array = _parse_bf(raw["external_shortage_port_ratio"])
	if ext_short_ratio.is_empty() or BigFrac.sign_of(ext_short_ratio) <= 0 or BigFrac.cmp(ext_short_ratio, one_bf) > 0:
		return _fail_res(ERR_VALUE)
	var ext_glut_ratio: Array = _parse_bf(raw["external_producer_glut_port_ratio"])
	if ext_glut_ratio.is_empty() or BigFrac.sign_of(ext_glut_ratio) <= 0 or BigFrac.cmp(ext_glut_ratio, one_bf) > 0:
		return _fail_res(ERR_VALUE)
	var ext_bonus_w: Array = _parse_bf(raw["external_priority_bonus_weight"])
	if ext_bonus_w.is_empty() or BigFrac.sign_of(ext_bonus_w) < 0:
		return _fail_res(ERR_VALUE)
	var mothball_days: Array = _parse_bf(raw["mothball_extreme_glut_stock_days"])
	if mothball_days.is_empty() or BigFrac.sign_of(mothball_days) < 0:
		return _fail_res(ERR_VALUE)

	var max_age_days: int = int(raw["intel_max_age_days"])
	if max_age_days < 0:
		return _fail_res(ERR_VALUE)
	var min_cons_ports: int = int(raw.get("min_external_consumer_ports", DEFAULT_MIN_EXTERNAL_PORTS))
	if min_cons_ports < MIN_ALLOWED_PORT_SAMPLES:
		return _fail_res(ERR_VALUE)
	var min_prod_ports: int = int(raw.get("min_external_producer_ports", DEFAULT_MIN_EXTERNAL_PORTS))
	if min_prod_ports < MIN_ALLOWED_PORT_SAMPLES:
		return _fail_res(ERR_VALUE)

	return {
		"ok": true,
		"config": {
			"high_price_ratio_of_base": high_px_ratio,
			"hot_shortage_price_ratio_of_base": hot_px_ratio,
			"local_shortage_band_day_ratio": local_band_day_ratio,
			"local_tight_stock_days": local_tight_days,
			"export_local_max_stock_days": export_max_days,
			"external_shortage_port_ratio": ext_short_ratio,
			"external_producer_glut_port_ratio": ext_glut_ratio,
			"external_priority_bonus_weight": ext_bonus_w,
			"mothball_extreme_glut_stock_days": mothball_days,
			"intel_max_age_days": max_age_days,
			"min_external_consumer_ports": min_cons_ports,
			"min_external_producer_ports": min_prod_ports,
		},
	}


## 過濾跨城快照：排除本城、同港只取最新（observed_tick 最大），逾 max_age_ticks 或未來 tick 作廢。
## 支援 raw_intels 為 Dictionary 或 Array。
static func filter_fresh_external_intels(
		raw_intels: Variant,
		observer_port_id: String,
		current_tick: int,
		max_age_ticks: int) -> Dictionary:
	if current_tick < 0 or max_age_ticks < 0:
		return _fail_res(ERR_VALUE)
	var items: Array = []
	if raw_intels is Dictionary:
		items = (raw_intels as Dictionary).values()
	elif raw_intels is Array:
		items = raw_intels
	else:
		return _fail_res("TypeError")

	var latest_by_city: Dictionary = {}
	for intel_v in items:
		var intel: TraderIntel.CityMarketIntel = intel_v as TraderIntel.CityMarketIntel
		if intel.city_id == observer_port_id:
			continue
		var age_ticks: int = current_tick - intel.observed_tick
		if age_ticks < 0 or age_ticks > max_age_ticks:
			continue
		if not latest_by_city.has(intel.city_id) or intel.observed_tick > (latest_by_city[intel.city_id] as TraderIntel.CityMarketIntel).observed_tick:
			latest_by_city[intel.city_id] = intel

	var cids: Array = latest_by_city.keys()
	cids.sort()
	var sorted_out: Dictionary = {}
	for cid in cids:
		sorted_out[String(cid)] = latest_by_city[cid]
	return {"ok": true, "intels": sorted_out}


## 拆解已知外港之銷地缺貨訊號與產地過剩／斷料訊號（全程 BigFrac）。
static func analyze_external_good_view(
		good_id: String,
		base_price: Variant,
		fresh_external_intels: Dictionary,
		config: Dictionary) -> Dictionary:
	var base_px: Array = _parse_bf(base_price)
	var weighted_num: Array = BigFrac.zero()
	var total_weight: Array = BigFrac.zero()
	var consumer_ports: int = 0
	var consumer_shortage_ports: int = 0

	var producer_ports: int = 0
	var producer_glut_ports: int = 0
	var producer_band0_ports: int = 0

	var cids: Array = fresh_external_intels.keys()
	cids.sort()
	for cid_v in cids:
		var ext: TraderIntel.CityMarketIntel = fresh_external_intels[cid_v] as TraderIntel.CityMarketIntel
		var stock_raw: int = ext.stock_of(good_id)
		var cons_ref: Array = ext.consumption_of(good_id)
		var is_spec: bool = ext.is_specialty(good_id)
		var band: int
		if BigFrac.sign_of(cons_ref) <= 0:
			band = Pricing.BAND_4_GLUT
		else:
			var days_bf: Array = BigFrac.div(BigFrac.make_ints(stock_raw, ext.qty_scale), cons_ref)
			band = int(ext.price_model.call("band_at_days_big", good_id, days_bf, is_spec))

		var true_dem: Array = ext.true_consumption_of(good_id)
		if BigFrac.sign_of(true_dem) > 0:
			consumer_ports += 1
			if band == Pricing.BAND_0_CRITICAL or band == Pricing.BAND_1_SHORTAGE:
				consumer_shortage_ports += 1
			var cur_px: Array = ext.current_price_big(good_id)
			weighted_num = BigFrac.add(weighted_num, BigFrac.mul(true_dem, cur_px))
			total_weight = BigFrac.add(total_weight, true_dem)

		if is_spec:
			producer_ports += 1
			if band == Pricing.BAND_4_GLUT:
				producer_glut_ports += 1
			elif band == Pricing.BAND_0_CRITICAL:
				producer_band0_ports += 1

	var has_consumer: bool = consumer_ports >= int(config["min_external_consumer_ports"]) and BigFrac.sign_of(total_weight) > 0
	var avg_px: Array
	var short_ratio: Array
	var consumer_shortage: bool
	if has_consumer:
		avg_px = BigFrac.div(weighted_num, total_weight)
		short_ratio = BigFrac.make_ints(consumer_shortage_ports, consumer_ports)
		var high_target: Array = BigFrac.mul(base_px, config["high_price_ratio_of_base"])
		consumer_shortage = BigFrac.cmp(avg_px, high_target) >= 0 or BigFrac.cmp(short_ratio, config["external_shortage_port_ratio"]) >= 0
	else:
		avg_px = base_px
		short_ratio = BigFrac.zero()
		consumer_shortage = false

	var has_producer: bool = producer_ports >= int(config["min_external_producer_ports"])
	var prod_glut_ratio: Array = BigFrac.make_ints(producer_glut_ports, producer_ports) if has_producer else BigFrac.zero()
	var prod_glutted: bool = has_producer and BigFrac.cmp(prod_glut_ratio, config["external_producer_glut_port_ratio"]) >= 0
	var prod_all_b0: bool = has_producer and producer_band0_ports == producer_ports

	return {
		"has_consumer_intel": has_consumer,
		"consumer_ports": consumer_ports,
		"consumer_shortage_ports": consumer_shortage_ports,
		"consumer_shortage_ratio": short_ratio,
		"consumer_weighted_avg_price": avg_px,
		"consumer_is_shortage": consumer_shortage,
		"has_producer_intel": has_producer,
		"producer_ports": producer_ports,
		"producer_glut_ports": producer_glut_ports,
		"producer_glut_ratio": prod_glut_ratio,
		"producer_is_glutted": prod_glutted,
		"producer_all_band0_critical": prod_all_b0,
	}


## 依本地訊號＋產銷交叉視角，將貨物判定為四象限狀態之一（或平穩觀望）。
static func classify_good_quadrant(
		local_band: int,
		extreme_glut: bool,
		severe_distress: bool,
		local_tight_ok: bool,
		ext_view: Dictionary) -> String:
	if severe_distress:
		return QUADRANT_INPUT_DISTRESS
	var c_short: bool = bool(ext_view["consumer_is_shortage"])
	var p_glut: bool = bool(ext_view["producer_is_glutted"])
	if local_band == Pricing.BAND_4_GLUT:
		if c_short and not extreme_glut:
			return QUADRANT_SHIPPING_BOTTLENECK
		return QUADRANT_TRUE_GLUT
	if local_band == Pricing.BAND_3_SURPLUS and c_short and not extreme_glut:
		return QUADRANT_SHIPPING_BOTTLENECK
	if local_tight_ok or (c_short and not p_glut):
		return QUADRANT_TRUE_TIGHT
	return QUADRANT_EQUILIBRIUM


## 多特產同時缺貨時，依本地價格熱度＋新鮮銷地外港缺貨比例計算優先排序權重（回傳 BigFrac）。
static func compute_expansion_priority_score(
		avg_local_price: Variant,
		base_price: Variant,
		ext_view: Dictionary,
		config: Dictionary) -> Array:
	var avg_px: Array = _parse_bf(avg_local_price)
	var base_px: Array = _parse_bf(base_price)
	var local_ratio: Array = BigFrac.div(avg_px, base_px) if BigFrac.sign_of(base_px) > 0 else BigFrac.one()
	var bonus: Array = BigFrac.zero()
	if bool(ext_view["consumer_is_shortage"]) and not bool(ext_view["producer_is_glutted"]):
		var mult: Array = BigFrac.add(BigFrac.one(), ext_view["consumer_shortage_ratio"])
		bonus = BigFrac.mul(config["external_priority_bonus_weight"], mult)
	return BigFrac.add(local_ratio, bonus)
