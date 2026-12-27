extends RefCounted
## 定價模組：城市每日消耗量、價格分母參考規模、五段折線價格模型（點價、燈號、梯形積分）。
## 與 Python src/silver_sim/pricing.py 一一對應（規格 economy_v15.md §5）。零浮點。
##
## 數值策略：
##   - 折點、斜率、單段面積等小型常數以 IntFrac（int64 有理數，128-bit 中間值）精確保存。
##   - 點價與梯形積分的中間分子／分母可能超過 128 位元（實測最大約數百位元），
##     因此以 BigInt 精確累加，最後才換算成 raw 整數（floor / ceil）。不在半路硬轉回 int64。
##   - 庫存、消耗量換算後的 n = 庫存 raw × 消耗量分母、den = 數量縮放 × 消耗量分子 必須落在 int64 內，
##     否則明確回報 OverflowError（絕不悄悄繞回）。
## 錯誤處理：失敗時以 Int128Math 設 last_error（ValueError / KeyError / OverflowError），
##   回傳值為 -1 / 空陣列 / 空字典；呼叫端以 Int128Math.take_error() 檢查。
## 「BigFrac」= Array [分子 BigInt, 分母 BigInt]（未約分；分母恆正）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")

const ERR_VALUE: String = "ValueError"
const ERR_KEY: String = "KeyError"

## 0–4 價格燈號。
const BAND_0_CRITICAL: int = 0
const BAND_1_SHORTAGE: int = 1
const BAND_2_EQUILIBRIUM: int = 2
const BAND_3_SURPLUS: int = 3
const BAND_4_GLUT: int = 4

## 梯形面積 = (上底 + 下底) ÷ 2 × 高，其中 2 為幾何常數（非遊戲數值）。
const TRAPEZOID_DIVISOR: int = 2
## 曲線與整數折點快取筆數上限（用途：防長年模擬日耗變化導致快取無界成長；單位：條；來源：效能優化規格已定）。
const MAX_CACHE_ENTRIES: int = 4096

## 價格曲線參數欄位名（值皆為 IntFrac）。
const P_BASE_PRICE: String = "base_price"
const P_FLOOR: String = "price_floor"
const P_CEILING: String = "price_ceiling"
const P_ELASTICITY: String = "elasticity"
const P_BAND0_WIDTH: String = "band0_width_days"
const P_BAND1_WIDTH: String = "band1_width_days"
const P_BAND2_BASE_WIDTH: String = "band2_base_width_days"
const P_SPECIALTY_MULT: String = "specialty_band2_multiplier"
const P_BAND2_HALF_SWING: String = "band2_half_swing_ratio"
const P_BAND1_SWING: String = "band1_swing_ratio"

## 折線段欄位索引（PackedInt64Array，共 12 個整數）。
const S_XA_N: int = 0
const S_XA_D: int = 1
const S_XB_N: int = 2
const S_XB_D: int = 3
const S_YA_N: int = 4
const S_YA_D: int = 5
const S_YB_N: int = 6
const S_YB_D: int = 7
const S_SL_N: int = 8
const S_SL_D: int = 9
const S_FA_N: int = 10
const S_FA_D: int = 11
const SEG_FIELD_COUNT: int = 12

const NUM: int = 0
const DEN: int = 1

var qty_scale: int = 0
var _profiles: Dictionary = {}
var _curve_cache: Dictionary = {}
var _big_curve_cache: Dictionary = {}
var _knots_int_cache: Dictionary = {}


func _init(p_profiles: Dictionary, p_qty_scale: int) -> void:
	if p_qty_scale < 1:
		Int128Math._fail(ERR_VALUE)
		return
	qty_scale = p_qty_scale
	_profiles = p_profiles.duplicate()


func profile_of(good_id: String) -> Dictionary:
	if _profiles.has(good_id):
		return _profiles[good_id] as Dictionary
	return {}


# ---------------------------------------------------------------- 價格曲線參數

## 驗證並建立價格曲線參數字典（對應 GoodPriceProfile.__post_init__）；不合法回傳空字典並設 ValueError。
static func make_profile(fields: Dictionary) -> Dictionary:
	var base: PackedInt64Array = fields[P_BASE_PRICE]
	var floor_p: PackedInt64Array = fields[P_FLOOR]
	var ceil_p: PackedInt64Array = fields[P_CEILING]
	var zero: PackedInt64Array = IntFrac.zero()
	var one: PackedInt64Array = IntFrac.one()
	var ok: bool = IntFrac.cmp(base, zero) > 0
	ok = ok and IntFrac.cmp(floor_p, zero) >= 0 and IntFrac.cmp(floor_p, base) < 0
	ok = ok and IntFrac.cmp(ceil_p, base) > 0
	ok = ok and IntFrac.cmp(fields[P_ELASTICITY], zero) > 0
	ok = ok and IntFrac.cmp(fields[P_BAND0_WIDTH], zero) > 0
	ok = ok and IntFrac.cmp(fields[P_BAND1_WIDTH], zero) > 0
	ok = ok and IntFrac.cmp(fields[P_BAND2_BASE_WIDTH], zero) > 0
	ok = ok and IntFrac.cmp(fields[P_SPECIALTY_MULT], one) >= 0
	ok = ok and IntFrac.cmp(fields[P_BAND2_HALF_SWING], zero) >= 0
	ok = ok and IntFrac.cmp(fields[P_BAND1_SWING], zero) > 0
	if not ok:
		Int128Math._fail(ERR_VALUE)
		return {}
	return fields.duplicate()


## 依基準價與預設比率建立參數（對應 GoodPriceProfile.from_base_ratios）。
## floor_override / ceiling_override 傳空陣列代表未覆寫。
static func profile_from_base_ratios(base_price: PackedInt64Array, floor_ratio: PackedInt64Array, ceiling_ratio: PackedInt64Array, elasticity: PackedInt64Array, band0_width: PackedInt64Array, band1_width: PackedInt64Array, band2_base_width: PackedInt64Array, specialty_mult: PackedInt64Array, band2_half_swing: PackedInt64Array, band1_swing: PackedInt64Array, floor_override: PackedInt64Array = PackedInt64Array(), ceiling_override: PackedInt64Array = PackedInt64Array()) -> Dictionary:
	var floor_p: PackedInt64Array = floor_override if IntFrac.is_valid(floor_override) else IntFrac.mul(base_price, floor_ratio)
	var ceil_p: PackedInt64Array = ceiling_override if IntFrac.is_valid(ceiling_override) else IntFrac.mul(base_price, ceiling_ratio)
	if Int128Math.last_error != "":
		return {}
	return make_profile({
		P_BASE_PRICE: base_price,
		P_FLOOR: floor_p,
		P_CEILING: ceil_p,
		P_ELASTICITY: elasticity,
		P_BAND0_WIDTH: band0_width,
		P_BAND1_WIDTH: band1_width,
		P_BAND2_BASE_WIDTH: band2_base_width,
		P_SPECIALTY_MULT: specialty_mult,
		P_BAND2_HALF_SWING: band2_half_swing,
		P_BAND1_SWING: band1_swing,
	})


# ---------------------------------------------------------------- 折線與快取

static func _clamp(v: PackedInt64Array, low: PackedInt64Array, high: PackedInt64Array) -> PackedInt64Array:
	if IntFrac.cmp(v, low) < 0:
		return low
	if IntFrac.cmp(v, high) > 0:
		return high
	return v


## 建構夾制後的精確折點序列：Array of [x(IntFrac), y(IntFrac)]。失敗回傳空陣列。
static func build_clamped_knots(p: Dictionary, is_specialty: bool) -> Array:
	var base: PackedInt64Array = p[P_BASE_PRICE]
	var floor_p: PackedInt64Array = p[P_FLOOR]
	var ceil_p: PackedInt64Array = p[P_CEILING]
	var d0: PackedInt64Array = IntFrac.zero()
	var d1: PackedInt64Array = p[P_BAND0_WIDTH]
	var d2_low: PackedInt64Array = IntFrac.add(d1, p[P_BAND1_WIDTH])
	var band2_w: PackedInt64Array = p[P_BAND2_BASE_WIDTH]
	if is_specialty:
		band2_w = IntFrac.mul(band2_w, p[P_SPECIALTY_MULT])
	var d2_high: PackedInt64Array = IntFrac.add(d2_low, band2_w)
	var d3: PackedInt64Array = IntFrac.add(d2_high, p[P_BAND1_WIDTH])
	var base_elastic: PackedInt64Array = IntFrac.mul(base, p[P_ELASTICITY])
	var delta2: PackedInt64Array = IntFrac.mul(base_elastic, p[P_BAND2_HALF_SWING])
	var delta1: PackedInt64Array = IntFrac.mul(base_elastic, p[P_BAND1_SWING])
	var u2_low: PackedInt64Array = IntFrac.add(base, delta2)
	var u2_high: PackedInt64Array = IntFrac.sub(base, delta2)
	var u1: PackedInt64Array = IntFrac.add(u2_low, delta1)
	var u3: PackedInt64Array = IntFrac.sub(u2_high, delta1)
	if Int128Math.last_error != "":
		return []
	var u1c: PackedInt64Array = _clamp(u1, floor_p, ceil_p)
	var u3c: PackedInt64Array = _clamp(u3, floor_p, ceil_p)
	var u0: PackedInt64Array = ceil_p
	var steep: PackedInt64Array = IntFrac.zero()
	if IntFrac.cmp(u1c, ceil_p) < 0:
		steep = IntFrac.div(IntFrac.sub(ceil_p, u1c), d1)
	elif IntFrac.cmp(u3c, floor_p) > 0:
		steep = IntFrac.div(IntFrac.sub(u3c, floor_p), d1)
	var d_floor: PackedInt64Array = IntFrac.add(d3, d1)
	if IntFrac.cmp(u3c, floor_p) > 0 and IntFrac.sign(steep) > 0:
		d_floor = IntFrac.add(d3, IntFrac.div(IntFrac.sub(u3c, floor_p), steep))
	if Int128Math.last_error != "":
		return []
	var raw_knots: Array = [[d0, u0], [d1, u1], [d2_low, u2_low], [d2_high, u2_high], [d3, u3], [d_floor, floor_p]]
	var clamped: Array = []
	for idx in range(raw_knots.size() - 1):
		var xa: PackedInt64Array = raw_knots[idx][0]
		var ya: PackedInt64Array = raw_knots[idx][1]
		var xb: PackedInt64Array = raw_knots[idx + 1][0]
		var yb: PackedInt64Array = raw_knots[idx + 1][1]
		clamped.append([xa, _clamp(ya, floor_p, ceil_p)])
		if not IntFrac.eq(ya, yb):
			var span: PackedInt64Array = IntFrac.sub(xb, xa)
			var drop: PackedInt64Array = IntFrac.sub(ya, yb)
			if IntFrac.cmp(ya, ceil_p) > 0 and IntFrac.cmp(ceil_p, yb) > 0:
				var x_ceil: PackedInt64Array = IntFrac.add(xa, IntFrac.div(IntFrac.mul(span, IntFrac.sub(ya, ceil_p)), drop))
				clamped.append([x_ceil, ceil_p])
			if IntFrac.cmp(ya, floor_p) > 0 and IntFrac.cmp(floor_p, yb) > 0:
				var x_floor: PackedInt64Array = IntFrac.add(xa, IntFrac.div(IntFrac.mul(span, IntFrac.sub(ya, floor_p)), drop))
				clamped.append([x_floor, floor_p])
		if Int128Math.last_error != "":
			return []
	var last_x: PackedInt64Array = raw_knots[raw_knots.size() - 1][0]
	var last_y: PackedInt64Array = raw_knots[raw_knots.size() - 1][1]
	clamped.append([last_x, _clamp(last_y, floor_p, ceil_p)])
	var deduped: Array = []
	for pt in clamped:
		if deduped.is_empty() or IntFrac.cmp(pt[0], deduped[deduped.size() - 1][0]) > 0:
			deduped.append(pt)
	return deduped


# 以折點建立預展開整數曲線資料。
static func _build_curve(p: Dictionary, is_specialty: bool) -> Dictionary:
	var knots: Array = build_clamped_knots(p, is_specialty)
	if knots.is_empty():
		return {}
	var segs: Array = []
	var trapezoid_div: PackedInt64Array = IntFrac.from_int(TRAPEZOID_DIVISOR)
	for idx in range(knots.size() - 1):
		var xa: PackedInt64Array = knots[idx][0]
		var ya: PackedInt64Array = knots[idx][1]
		var xb: PackedInt64Array = knots[idx + 1][0]
		var yb: PackedInt64Array = knots[idx + 1][1]
		var width: PackedInt64Array = IntFrac.sub(xb, xa)
		var slope: PackedInt64Array = IntFrac.div(IntFrac.sub(yb, ya), width)
		var area: PackedInt64Array = IntFrac.div(IntFrac.mul(IntFrac.add(ya, yb), width), trapezoid_div)
		if Int128Math.last_error != "":
			return {}
		var seg: PackedInt64Array = PackedInt64Array()
		seg.resize(SEG_FIELD_COUNT)
		seg[S_XA_N] = xa[NUM]
		seg[S_XA_D] = xa[DEN]
		seg[S_XB_N] = xb[NUM]
		seg[S_XB_D] = xb[DEN]
		seg[S_YA_N] = ya[NUM]
		seg[S_YA_D] = ya[DEN]
		seg[S_YB_N] = yb[NUM]
		seg[S_YB_D] = yb[DEN]
		seg[S_SL_N] = slope[NUM]
		seg[S_SL_D] = slope[DEN]
		seg[S_FA_N] = area[NUM]
		seg[S_FA_D] = area[DEN]
		segs.append(seg)
	var d1: PackedInt64Array = p[P_BAND0_WIDTH]
	var d2_low: PackedInt64Array = IntFrac.add(d1, p[P_BAND1_WIDTH])
	var band2_w: PackedInt64Array = p[P_BAND2_BASE_WIDTH]
	if is_specialty:
		band2_w = IntFrac.mul(band2_w, p[P_SPECIALTY_MULT])
	var d2_high: PackedInt64Array = IntFrac.add(d2_low, band2_w)
	var d3: PackedInt64Array = IntFrac.add(d2_high, p[P_BAND1_WIDTH])
	if Int128Math.last_error != "":
		return {}
	return {
		"knots": knots,
		"segs": segs,
		"first_x": knots[0][0],
		"first_y": knots[0][1],
		"last_x": knots[knots.size() - 1][0],
		"floor": p[P_FLOOR],
		"bounds": [d1, d2_low, d2_high, d3],
	}


func _curve_of(good_id: String, is_specialty: bool) -> Dictionary:
	if not _profiles.has(good_id):
		Int128Math._fail(ERR_KEY)
		return {}
	var key: String = "%s|%d" % [good_id, 1 if is_specialty else 0]
	if _curve_cache.has(key):
		return _curve_cache[key]
	var curve: Dictionary = _build_curve(_profiles[good_id], is_specialty)
	if curve.is_empty():
		return {}
	if _curve_cache.size() >= MAX_CACHE_ENTRIES:
		_curve_cache.clear()
	_curve_cache[key] = curve
	return curve


## 夾制後折點序列（供驗證）：Array of [x(IntFrac), y(IntFrac)]。
func clamped_days_knots(good_id: String, is_specialty: bool) -> Array:
	var curve: Dictionary = _curve_of(good_id, is_specialty)
	if curve.is_empty():
		return []
	return curve["knots"]


func _big_curve_of(good_id: String, is_specialty: bool) -> Dictionary:
	if not _profiles.has(good_id):
		Int128Math._fail(ERR_KEY)
		return {}
	var key: String = "%s|%d" % [good_id, 1 if is_specialty else 0]
	if _big_curve_cache.has(key):
		return _big_curve_cache[key]
	var curve: Dictionary = _curve_of(good_id, is_specialty)
	if curve.is_empty():
		return {}
	var big_bounds: Array = []
	for bd in curve["bounds"]:
		big_bounds.append(BigFrac.from_int_frac(bd))
	var big_knots: Array = []
	for pt in curve["knots"]:
		big_knots.append([BigFrac.from_int_frac(pt[0]), BigFrac.from_int_frac(pt[1])])
	var big_slopes: Array = []
	var n_knots: int = big_knots.size()
	for idx in range(n_knots - 1):
		var x0: Array = big_knots[idx][0]
		var y0: Array = big_knots[idx][1]
		var x1: Array = big_knots[idx + 1][0]
		var y1: Array = big_knots[idx + 1][1]
		if BigFrac.cmp(x1, x0) > 0:
			big_slopes.append(BigFrac.div(BigFrac.sub(y1, y0), BigFrac.sub(x1, x0)))
		else:
			big_slopes.append(BigFrac.zero())
	var big_floor: Array = BigFrac.from_int_frac(curve["floor"])
	var bc: Dictionary = {
		"bounds": big_bounds,
		"knots": big_knots,
		"slopes": big_slopes,
		"floor": big_floor,
	}
	if _big_curve_cache.size() >= MAX_CACHE_ENTRIES:
		_big_curve_cache.clear()
	_big_curve_cache[key] = bc
	return bc


## 夾制後折點序列（BigFrac 版，復用快取）：Array of [x(BigFrac), y(BigFrac)]；失敗回傳空陣列。
func clamped_days_knots_big(good_id: String, is_specialty: bool) -> Array:
	var bc: Dictionary = _big_curve_of(good_id, is_specialty)
	if bc.is_empty():
		return []
	return bc["knots"]


## 預先縮放並快取整數折點序列（供 CityMarketIntel.knots_int_of 共用）：Array of [ds, ps]。
func clamped_days_knots_int(good_id: String, is_specialty: bool, days_scale: int, px_scale: int) -> Array:
	var cache_key: String = "%s|%d|%d|%d" % [good_id, 1 if is_specialty else 0, days_scale, px_scale]
	if _knots_int_cache.has(cache_key):
		return _knots_int_cache[cache_key]
	var raw_knots: Array = clamped_days_knots(good_id, is_specialty)
	if raw_knots.is_empty():
		return []
	var out: Array = []
	for pt in raw_knots:
		var x_if: PackedInt64Array = pt[0]
		var y_if: PackedInt64Array = pt[1]
		var ds: int = Int128Math.mul_div_floor(x_if[NUM], days_scale, x_if[DEN])
		var ps: int = Int128Math.mul_div_floor(y_if[NUM], px_scale, y_if[DEN])
		out.append([ds, ps])
	if _knots_int_cache.size() >= MAX_CACHE_ENTRIES:
		_knots_int_cache.clear()
	_knots_int_cache[cache_key] = out
	return out


## 回傳商品天花板價（BigFrac）；查無貨種設 KeyError 並回傳空陣列。
func base_price_of(good_id: String) -> PackedInt64Array:
	if not _profiles.has(good_id):
		return PackedInt64Array()
	return (_profiles[good_id] as Dictionary)[P_BASE_PRICE]


func price_ceiling_big(good_id: String) -> Array:
	if not _profiles.has(good_id):
		Int128Math._fail(ERR_KEY)
		return []
	return BigFrac.from_int_frac(_profiles[good_id][P_CEILING])


## 回傳預計算價位燈號邊界與地板價：[d1, d2_low, d2_high, d3, floor]（皆為 IntFrac）。
func band_bounds(good_id: String, is_specialty: bool) -> Array:
	var curve: Dictionary = _curve_of(good_id, is_specialty)
	if curve.is_empty():
		return []
	var b: Array = curve["bounds"]
	return [b[0], b[1], b[2], b[3], curve["floor"]]


## 依 BigFrac 庫存天數回傳價位燈號（0–4）；失敗回傳 -1。
func band_at_days_big(good_id: String, days_bf: Array, is_specialty: bool) -> int:
	var bc: Dictionary = _big_curve_of(good_id, is_specialty)
	if bc.is_empty():
		return -1
	var b: Array = bc["bounds"]
	if BigFrac.cmp(days_bf, b[0]) < 0:
		return BAND_0_CRITICAL
	if BigFrac.cmp(days_bf, b[1]) < 0:
		return BAND_1_SHORTAGE
	if BigFrac.cmp(days_bf, b[2]) <= 0:
		return BAND_2_EQUILIBRIUM
	if BigFrac.cmp(days_bf, b[3]) <= 0:
		return BAND_3_SURPLUS
	return BAND_4_GLUT


## 依 BigFrac 庫存天數精確查五段折線單價與燈號：回傳 [px_bigfrac, band_int]；失敗回傳空陣列。
func eval_price_and_band_at_days_big(good_id: String, days_bf: Array, is_specialty: bool) -> Array:
	var bc: Dictionary = _big_curve_of(good_id, is_specialty)
	if bc.is_empty():
		return []
	var big_knots: Array = bc["knots"]
	var big_slopes: Array = bc["slopes"]
	var last_idx: int = big_knots.size() - 1
	var px_bf: Array = big_knots[last_idx][1]
	if BigFrac.cmp(days_bf, big_knots[0][0]) <= 0:
		px_bf = big_knots[0][1]
	elif BigFrac.cmp(days_bf, big_knots[last_idx][0]) >= 0:
		px_bf = big_knots[last_idx][1]
	else:
		for idx in range(last_idx):
			var x0: Array = big_knots[idx][0]
			var y0: Array = big_knots[idx][1]
			var x1: Array = big_knots[idx + 1][0]
			if BigFrac.cmp(days_bf, x1) <= 0:
				if BigFrac.cmp(x1, x0) <= 0:
					px_bf = y0
				else:
					px_bf = BigFrac.add(y0, BigFrac.mul(big_slopes[idx], BigFrac.sub(days_bf, x0)))
				break
	var b: Array = bc["bounds"]
	var band: int
	if BigFrac.cmp(days_bf, b[0]) < 0:
		band = BAND_0_CRITICAL
	elif BigFrac.cmp(days_bf, b[1]) < 0:
		band = BAND_1_SHORTAGE
	elif BigFrac.cmp(days_bf, b[2]) <= 0:
		band = BAND_2_EQUILIBRIUM
	elif BigFrac.cmp(days_bf, b[3]) <= 0:
		band = BAND_3_SURPLUS
	else:
		band = BAND_4_GLUT
	return [px_bf, band]


## 同 eval_price_and_band_at_days_big，但線性插值直接以精確未約分有理數回傳（略過中間 5 次 GCD）。
## 僅供只做 cmp / mul / sub（不做 BigFrac.eq）之內部評分熱路徑使用。
func eval_price_and_band_at_days_raw_big(good_id: String, days_bf: Array, is_specialty: bool) -> Array:
	var dn_p: PackedInt64Array = days_bf[NUM]
	var dd_p: PackedInt64Array = days_bf[DEN]
	if dn_p.size() <= BigInt.SMALL_BIGINT_MAX_LEN and dd_p.size() <= BigInt.SMALL_BIGINT_MAX_LEN:
		var curve: Dictionary = _curve_of(good_id, is_specialty)
		if curve.is_empty():
			return []
		var dn_i: int = BigInt._small_to_int(dn_p)
		var dd_i: int = BigInt._small_to_int(dd_p)
		var px_fast: Array = _price_core(curve, dn_i, dd_i)
		var b_i: Array = curve["bounds"]
		var band_i: int
		if _cmp_prod(dn_i, b_i[0][DEN], b_i[0][NUM], dd_i) < 0:
			band_i = BAND_0_CRITICAL
		elif _cmp_prod(dn_i, b_i[1][DEN], b_i[1][NUM], dd_i) < 0:
			band_i = BAND_1_SHORTAGE
		elif _cmp_prod(dn_i, b_i[2][DEN], b_i[2][NUM], dd_i) <= 0:
			band_i = BAND_2_EQUILIBRIUM
		elif _cmp_prod(dn_i, b_i[3][DEN], b_i[3][NUM], dd_i) <= 0:
			band_i = BAND_3_SURPLUS
		else:
			band_i = BAND_4_GLUT
		return [px_fast, band_i]
	var bc: Dictionary = _big_curve_of(good_id, is_specialty)
	if bc.is_empty():
		return []
	var big_knots: Array = bc["knots"]
	var big_slopes: Array = bc["slopes"]
	var last_idx: int = big_knots.size() - 1
	var px_bf: Array = big_knots[last_idx][1]
	if BigFrac.cmp(days_bf, big_knots[0][0]) <= 0:
		px_bf = big_knots[0][1]
	elif BigFrac.cmp(days_bf, big_knots[last_idx][0]) >= 0:
		px_bf = big_knots[last_idx][1]
	else:
		for idx in range(last_idx):
			var x0: Array = big_knots[idx][0]
			var y0: Array = big_knots[idx][1]
			var x1: Array = big_knots[idx + 1][0]
			if BigFrac.cmp(days_bf, x1) <= 0:
				if BigFrac.cmp(x1, x0) <= 0:
					px_bf = y0
				else:
					var sl: Array = big_slopes[idx]
					var sl_n: PackedInt64Array = sl[NUM]
					if sl_n[0] == 0:
						px_bf = y0
					else:
						var y0_n: PackedInt64Array = y0[NUM]
						var y0_d: PackedInt64Array = y0[DEN]
						var x0_n: PackedInt64Array = x0[NUM]
						var x0_d: PackedInt64Array = x0[DEN]
						var sl_d: PackedInt64Array = sl[DEN]
						var dn: PackedInt64Array = days_bf[NUM]
						var dd: PackedInt64Array = days_bf[DEN]
						# dx = dn/dd - x0_n/x0_d
						var dx_n: PackedInt64Array = BigInt.sub(BigInt.mul(dn, x0_d), BigInt.mul(x0_n, dd))
						var dx_d: PackedInt64Array = BigInt.mul(dd, x0_d)
						# y0 + sl * dx = (y0_n * sl_d * dx_d + sl_n * y0_d * dx_n) / (y0_d * sl_d * dx_d)
						var sl_d_dx_d: PackedInt64Array = BigInt.mul(sl_d, dx_d)
						var num_r: PackedInt64Array = BigInt.add(
							BigInt.mul(y0_n, sl_d_dx_d),
							BigInt.mul(BigInt.mul(sl_n, y0_d), dx_n)
						)
						var den_r: PackedInt64Array = BigInt.mul(y0_d, sl_d_dx_d)
						px_bf = [num_r, den_r]
				break
	var b: Array = bc["bounds"]
	var band: int
	if BigFrac.cmp(days_bf, b[0]) < 0:
		band = BAND_0_CRITICAL
	elif BigFrac.cmp(days_bf, b[1]) < 0:
		band = BAND_1_SHORTAGE
	elif BigFrac.cmp(days_bf, b[2]) <= 0:
		band = BAND_2_EQUILIBRIUM
	elif BigFrac.cmp(days_bf, b[3]) <= 0:
		band = BAND_3_SURPLUS
	else:
		band = BAND_4_GLUT
	return [px_bf, band]


## 回傳 BigFrac 地板價；失敗回傳空陣列。
func floor_price_big(good_id: String, is_specialty: bool) -> Array:
	var bc: Dictionary = _big_curve_of(good_id, is_specialty)
	if bc.is_empty():
		return []
	return bc["floor"]


# ---------------------------------------------------------------- BigFrac 工具

static func big_frac_of(f: PackedInt64Array) -> Array:
	return [BigInt.from_int(f[NUM]), BigInt.from_int(f[DEN])]


## 約分並轉回 IntFrac；超出 int64 設 OverflowError 並回傳空陣列。
static func big_frac_to_intfrac(bf: Array) -> PackedInt64Array:
	var g: PackedInt64Array = BigInt.gcd(bf[NUM], bf[DEN])
	if BigInt.is_zero(g):
		return IntFrac.zero()
	var n: int = BigInt.to_int(BigInt.floor_div(bf[NUM], g))
	var d: int = BigInt.to_int(BigInt.floor_div(bf[DEN], g))
	if Int128Math.last_error != "":
		return PackedInt64Array()
	return IntFrac.make(n, d)


## 數值 × money_scale 後換算成 Money raw（CITY_RECEIVES 向上、CITY_PAYS 向下）。
static func big_frac_to_money_raw(bf: Array, money_scale: int, rounding: int) -> int:
	var n_p: PackedInt64Array = bf[NUM]
	var d_p: PackedInt64Array = bf[DEN]
	if n_p[0] == 0:
		return 0
	if money_scale == 1:
		return BigFrac.ceil_int(bf) if rounding == FixedPoint.MoneyRounding.CITY_RECEIVES else BigFrac.floor_int(bf)
	if n_p.size() <= BigInt.SMALL_BIGINT_MAX_LEN and d_p.size() <= BigInt.SMALL_BIGINT_MAX_LEN:
		var nv: int = BigInt._small_to_int(n_p)
		var dv: int = BigInt._small_to_int(d_p)
		return Int128Math.mul_div_ceil(nv, money_scale, dv) if rounding == FixedPoint.MoneyRounding.CITY_RECEIVES else Int128Math.mul_div_floor(nv, money_scale, dv)
	var scaled: PackedInt64Array = BigInt.mul(n_p, BigInt.from_int(money_scale))
	var q: PackedInt64Array
	if rounding == FixedPoint.MoneyRounding.CITY_RECEIVES:
		q = BigInt.ceil_div(scaled, d_p)
	else:
		q = BigInt.floor_div(scaled, d_p)
	return BigInt.to_int(q)


## 兩個 BigFrac 是否相等（交叉相乘）。
static func big_frac_equals(a: Array, b: Array) -> bool:
	return BigInt.eq(BigInt.mul(a[NUM], b[DEN]), BigInt.mul(b[NUM], a[DEN]))


# 128-bit 精確比較 a×b 與 c×d：回傳 -1 / 0 / 1。
static func _cmp_prod(a: int, b: int, c: int, d: int) -> int:
	return Int128Math.cmp_mul_i64(a, b, c, d)


# 以溢位檢查的乘法：回傳 a×b；超出 int64 設 OverflowError。
static func _checked_mul(a: int, b: int) -> int:
	if a == 0 or b == 0:
		return 0
	if a != Int128Math.INT64_MIN and b != Int128Math.INT64_MIN:
		var aa: int = absi(a)
		var bb: int = absi(b)
		if (aa <= Int128Math.SMALL_FACTOR_LIMIT and bb <= Int128Math.SMALL_FACTOR_LIMIT) or aa <= Int128Math.INT64_MAX / bb:
			return a * b
	return Int128Math.mul_div_floor(a, b, 1)


# ---------------------------------------------------------------- 燈號

## 0–4 燈號；失敗回傳 -1。daily_consumption 為 IntFrac。
func band_at(good_id: String, stock_raw: int, daily_consumption: PackedInt64Array, is_specialty: bool) -> int:
	if stock_raw < 0 or daily_consumption[NUM] < 0:
		Int128Math._fail(ERR_VALUE)
		return -1
	var curve: Dictionary = _curve_of(good_id, is_specialty)
	if curve.is_empty():
		return -1
	var cn: int = daily_consumption[NUM]
	if cn == 0:
		return BAND_4_GLUT
	var n: int = _checked_mul(stock_raw, daily_consumption[DEN])
	var den: int = _checked_mul(qty_scale, cn)
	if Int128Math.last_error != "":
		return -1
	var b: Array = curve["bounds"]
	if _cmp_prod(n, b[0][DEN], b[0][NUM], den) < 0:
		return BAND_0_CRITICAL
	if _cmp_prod(n, b[1][DEN], b[1][NUM], den) < 0:
		return BAND_1_SHORTAGE
	if _cmp_prod(n, b[2][DEN], b[2][NUM], den) <= 0:
		return BAND_2_EQUILIBRIUM
	if _cmp_prod(n, b[3][DEN], b[3][NUM], den) <= 0:
		return BAND_3_SURPLUS
	return BAND_4_GLUT


# ---------------------------------------------------------------- 點價

# n / den = 庫存可支撐天數（n、den 皆 int64、den > 0）。回傳 BigFrac；失敗回傳空陣列。
static func _price_core(curve: Dictionary, n: int, den: int) -> Array:
	var first_x: PackedInt64Array = curve["first_x"]
	var last_x: PackedInt64Array = curve["last_x"]
	if _cmp_prod(n, first_x[DEN], first_x[NUM], den) <= 0:
		return big_frac_of(curve["first_y"])
	if _cmp_prod(n, last_x[DEN], last_x[NUM], den) > 0:
		return big_frac_of(curve["floor"])
	for seg in curve["segs"]:
		var xa_n: int = seg[S_XA_N]
		var xa_d: int = seg[S_XA_D]
		var xb_n: int = seg[S_XB_N]
		var xb_d: int = seg[S_XB_D]
		if _cmp_prod(xa_n, den, n, xa_d) <= 0 and _cmp_prod(n, xb_d, xb_n, den) <= 0:
			var ya_n: int = seg[S_YA_N]
			var ya_d: int = seg[S_YA_D]
			var sl_n: int = seg[S_SL_N]
			if sl_n == 0 or _cmp_prod(n, xa_d, xa_n, den) == 0:
				return [BigInt.from_int(ya_n), BigInt.from_int(ya_d)]
			if _cmp_prod(n, xb_d, xb_n, den) == 0:
				return [BigInt.from_int(seg[S_YB_N]), BigInt.from_int(seg[S_YB_D])]
			var sl_d: int = seg[S_SL_D]
			var dx_n: PackedInt64Array = BigInt.sub(BigInt.mul_i64(n, xa_d), BigInt.mul_i64(xa_n, den))
			var dx_d: PackedInt64Array = BigInt.mul_i64(den, xa_d)
			var num: PackedInt64Array = BigInt.add(
				BigInt.mul(BigInt.mul_i64(ya_n, sl_d), dx_d),
				BigInt.mul(BigInt.mul_i64(sl_n, ya_d), dx_n))
			var denom: PackedInt64Array = BigInt.mul(BigInt.mul_i64(ya_d, sl_d), dx_d)
			return [num, denom]
	return big_frac_of(curve["floor"])


## 依庫存 raw 查邊際單價（精確 BigFrac，貨幣主單位／貨物主單位）。
func price_at_big(good_id: String, stock_raw: int, daily_consumption: PackedInt64Array, is_specialty: bool) -> Array:
	if stock_raw < 0 or daily_consumption[NUM] < 0:
		Int128Math._fail(ERR_VALUE)
		return []
	var curve: Dictionary = _curve_of(good_id, is_specialty)
	if curve.is_empty():
		return []
	if daily_consumption[NUM] == 0:
		return big_frac_of(curve["floor"])
	var n: int = _checked_mul(stock_raw, daily_consumption[DEN])
	var den: int = _checked_mul(qty_scale, daily_consumption[NUM])
	if Int128Math.last_error != "":
		return []
	return _price_core(curve, n, den)


## 同 price_at_big，但約分後以 IntFrac 回傳（超出 int64 設 OverflowError）。
func price_at(good_id: String, stock_raw: int, daily_consumption: PackedInt64Array, is_specialty: bool) -> PackedInt64Array:
	var bf: Array = price_at_big(good_id, stock_raw, daily_consumption, is_specialty)
	if bf.is_empty():
		return PackedInt64Array()
	return big_frac_to_intfrac(bf)


## 單價換算成 Money raw（每貨物主單位的貨幣最小單位數），依 rounding 向上／向下取整。
func price_money_raw(good_id: String, stock_raw: int, daily_consumption: PackedInt64Array, is_specialty: bool, money_scale: int, rounding: int) -> int:
	var bf: Array = price_at_big(good_id, stock_raw, daily_consumption, is_specialty)
	if bf.is_empty():
		return -1
	return big_frac_to_money_raw(bf, money_scale, rounding)


## 依精確有理數庫存量（IntFrac，貨物主單位）查連續折線邊際單價。
func eval_continuous_price_at_stock(good_id: String, stock_qty: PackedInt64Array, daily_consumption: PackedInt64Array, is_specialty: bool) -> Array:
	var curve: Dictionary = _curve_of(good_id, is_specialty)
	if curve.is_empty():
		return []
	var cn: int = daily_consumption[NUM]
	if cn <= 0:
		return big_frac_of(curve["floor"])
	var n: int = _checked_mul(stock_qty[NUM], daily_consumption[DEN])
	var den: int = _checked_mul(stock_qty[DEN], cn)
	if Int128Math.last_error != "":
		return []
	return _price_core(curve, n, den)


# ---------------------------------------------------------------- 梯形積分

## 庫存由 stock_before_raw 變為 stock_after_raw 之價格曲線下精確無號面積（BigFrac，貨幣主單位）。
func trade_value_big(good_id: String, stock_before_raw: int, stock_after_raw: int, daily_consumption: PackedInt64Array, is_specialty: bool) -> Array:
	if stock_before_raw < 0 or stock_after_raw < 0 or daily_consumption[NUM] < 0:
		Int128Math._fail(ERR_VALUE)
		return []
	var curve: Dictionary = _curve_of(good_id, is_specialty)
	if curve.is_empty():
		return []
	if stock_before_raw == stock_after_raw:
		return [BigInt.ZERO, BigInt.ONE]
	var q_low: int = mini(stock_before_raw, stock_after_raw)
	var q_high: int = maxi(stock_before_raw, stock_after_raw)
	var floor_p: PackedInt64Array = curve["floor"]
	var cn: int = daily_consumption[NUM]
	if cn == 0:
		return [BigInt.mul_i64(floor_p[NUM], q_high - q_low), BigInt.mul_i64(floor_p[DEN], qty_scale)]
	var cd: int = daily_consumption[DEN]
	var nl: int = _checked_mul(q_low, cd)
	var nh: int = _checked_mul(q_high, cd)
	var den: int = _checked_mul(qty_scale, cn)
	if Int128Math.last_error != "":
		return []
	var acc_n: PackedInt64Array = BigInt.ZERO
	var acc_d: PackedInt64Array = BigInt.ONE
	for seg in curve["segs"]:
		var xa_n: int = seg[S_XA_N]
		var xa_d: int = seg[S_XA_D]
		var xb_n: int = seg[S_XB_N]
		var xb_d: int = seg[S_XB_D]
		# 線段完全在區間下方（含端點）→ 略過；完全在區間上方 → 結束。
		if _cmp_prod(xb_n, den, nl, xb_d) <= 0:
			continue
		if _cmp_prod(xa_n, den, nh, xa_d) >= 0:
			break
		var seg_n: PackedInt64Array
		var seg_d: PackedInt64Array
		var fully_inside: bool = _cmp_prod(nl, xa_d, xa_n, den) <= 0 and _cmp_prod(xb_n, den, nh, xb_d) <= 0
		if fully_inside:
			seg_n = BigInt.from_int(seg[S_FA_N])
			seg_d = BigInt.from_int(seg[S_FA_D])
		else:
			var l_n: int = nl
			var l_d: int = den
			if _cmp_prod(xa_n, den, nl, xa_d) >= 0:
				l_n = xa_n
				l_d = xa_d
			var r_n: int = nh
			var r_d: int = den
			if _cmp_prod(xb_n, den, nh, xb_d) <= 0:
				r_n = xb_n
				r_d = xb_d
			var width_n: PackedInt64Array = BigInt.sub(BigInt.mul_i64(r_n, l_d), BigInt.mul_i64(l_n, r_d))
			if width_n[0] <= 0:
				continue
			var width_d: PackedInt64Array = BigInt.mul_i64(r_d, l_d)
			var ya_n: int = seg[S_YA_N]
			var ya_d: int = seg[S_YA_D]
			var sl_n: int = seg[S_SL_N]
			if sl_n == 0:
				seg_n = BigInt.mul(BigInt.from_int(ya_n), width_n)
				seg_d = BigInt.mul(BigInt.from_int(ya_d), width_d)
			else:
				var sl_d: int = seg[S_SL_D]
				var sum_lr_n: PackedInt64Array = BigInt.add(BigInt.mul_i64(l_n, r_d), BigInt.mul_i64(r_n, l_d))
				var xa_d_b: PackedInt64Array = BigInt.from_int(xa_d)
				var diff_n: PackedInt64Array = BigInt.sub(
					BigInt.mul(sum_lr_n, xa_d_b),
					BigInt.mul(BigInt.mul_i64(TRAPEZOID_DIVISOR, xa_n), width_d))
				var wd_xad: PackedInt64Array = BigInt.mul(width_d, xa_d_b)
				var base_term: PackedInt64Array = BigInt.mul(BigInt.mul(BigInt.mul_i64(TRAPEZOID_DIVISOR, ya_n), BigInt.from_int(sl_d)), wd_xad)
				var mid_p_n: PackedInt64Array = BigInt.add(base_term, BigInt.mul(BigInt.mul_i64(ya_d, sl_n), diff_n))
				var mid_p_d: PackedInt64Array = BigInt.mul(BigInt.mul(BigInt.mul_i64(TRAPEZOID_DIVISOR, ya_d), BigInt.from_int(sl_d)), wd_xad)
				seg_n = BigInt.mul(width_n, mid_p_n)
				seg_d = BigInt.mul(width_d, mid_p_d)
		if seg_n[0] != 0:
			if acc_n[0] == 0:
				acc_n = seg_n
				acc_d = seg_d
			else:
				acc_n = BigInt.add(BigInt.mul(acc_n, seg_d), BigInt.mul(seg_n, acc_d))
				acc_d = BigInt.mul(acc_d, seg_d)
	# 最後折點之後以地板價持平。
	var last_x: PackedInt64Array = curve["last_x"]
	if _cmp_prod(nh, last_x[DEN], last_x[NUM], den) > 0:
		var tl_n: int = last_x[NUM]
		var tl_d: int = last_x[DEN]
		if _cmp_prod(nl, last_x[DEN], last_x[NUM], den) >= 0:
			tl_n = nl
			tl_d = den
		var tail_w_n: PackedInt64Array = BigInt.sub(BigInt.mul_i64(nh, tl_d), BigInt.mul_i64(tl_n, den))
		if tail_w_n[0] > 0:
			var tail_n: PackedInt64Array = BigInt.mul(BigInt.from_int(floor_p[NUM]), tail_w_n)
			var tail_d: PackedInt64Array = BigInt.mul(BigInt.mul_i64(floor_p[DEN], den), BigInt.from_int(tl_d))
			if acc_n[0] == 0:
				acc_n = tail_n
				acc_d = tail_d
			else:
				acc_n = BigInt.add(BigInt.mul(acc_n, tail_d), BigInt.mul(tail_n, acc_d))
				acc_d = BigInt.mul(acc_d, tail_d)
	if acc_n[0] == 0:
		return [BigInt.ZERO, BigInt.ONE]
	return [BigInt.mul(acc_n, BigInt.from_int(cn)), BigInt.mul(acc_d, BigInt.from_int(cd))]


## 同 trade_value_big，但直接換算成 Money raw（依 rounding 向上／向下取整）；失敗回傳 -1。
func trade_value_money_raw(good_id: String, stock_before_raw: int, stock_after_raw: int, daily_consumption: PackedInt64Array, is_specialty: bool, money_scale: int, rounding: int) -> int:
	var bf: Array = trade_value_big(good_id, stock_before_raw, stock_after_raw, daily_consumption, is_specialty)
	if bf.is_empty():
		return -1
	return big_frac_to_money_raw(bf, money_scale, rounding)


# ---------------------------------------------------------------- 工坊輸入結構（供 Layer 6 接線）

## 工坊需求規格。full_input_demands: Array of [good_id, qty_raw]。不合法回傳空字典並設 ValueError。
static func make_demand_spec(workshop_id: String, is_city_owned: bool, is_mothballed: bool, active_workers: int, max_workers: int, full_input_demands: Array) -> Dictionary:
	if workshop_id.is_empty() or max_workers < 1 or active_workers < 0 or active_workers > max_workers:
		Int128Math._fail(ERR_VALUE)
		return {}
	return {
		"workshop_id": workshop_id,
		"is_city_owned": is_city_owned,
		"is_mothballed": is_mothballed,
		"active_workers": active_workers,
		"max_workers": max_workers,
		"full_input_demands": full_input_demands,
	}


## 工坊產能規格。full_output_qty_raw ≥ 0。
static func make_capacity_spec(workshop_id: String, is_city_owned: bool, is_mothballed: bool, active_workers: int, max_workers: int, output_good_id: String, full_output_qty_raw: int) -> Dictionary:
	if workshop_id.is_empty() or output_good_id.is_empty() or max_workers < 1 or active_workers < 0 or active_workers > max_workers or full_output_qty_raw < 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	return {
		"workshop_id": workshop_id,
		"is_city_owned": is_city_owned,
		"is_mothballed": is_mothballed,
		"active_workers": active_workers,
		"max_workers": max_workers,
		"output_good_id": output_good_id,
		"full_output_qty_raw": full_output_qty_raw,
	}


# 累加有理數到字典（good → IntFrac）。
static func _accumulate(totals: Dictionary, good_id: String, amount: PackedInt64Array) -> void:
	if Int128Math.last_error != "":
		return
	var cur: PackedInt64Array = totals.get(good_id, IntFrac.zero())
	var s: PackedInt64Array = IntFrac.add(cur, amount)
	if Int128Math.last_error == "":
		totals[good_id] = s


## 城市每日消耗量（§5.2 方案 A）：居民足額需求＋有員工城市工坊足額需求（按在職比例）
## ＋封存／無員工城市工坊滿編需求 × inactive_weight；玩家工坊一律排除。
## resident_demands: good_id → qty_raw。回傳 good_id → IntFrac；失敗回傳空字典（且 last_error 非空）。
static func compute_city_daily_consumption(resident_demands: Dictionary, workshops: Array, inactive_weight: PackedInt64Array, qty_scale_value: int) -> Dictionary:
	if IntFrac.sign(inactive_weight) < 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	var totals: Dictionary = {}
	var goods: Array = resident_demands.keys()
	goods.sort()
	for good_id in goods:
		var qty: int = resident_demands[good_id]
		if qty < 0:
			Int128Math._fail(ERR_VALUE)
			return {}
		_accumulate(totals, good_id, IntFrac.make(qty, qty_scale_value))
	var inactive_nonzero: bool = IntFrac.sign(inactive_weight) > 0
	for ws in workshops:
		if not ws["is_city_owned"]:
			continue
		var weight: PackedInt64Array
		if ws["is_mothballed"] or ws["active_workers"] == 0:
			if not inactive_nonzero:
				continue
			weight = inactive_weight
		else:
			weight = IntFrac.make(ws["active_workers"], ws["max_workers"])
		for entry in ws["full_input_demands"]:
			if entry[1] < 0:
				Int128Math._fail(ERR_VALUE)
				return {}
			_accumulate(totals, entry[0], IntFrac.mul(IntFrac.make(entry[1], qty_scale_value), weight))
	if Int128Math.last_error != "":
		return {}
	var out: Dictionary = {}
	var keys: Array = totals.keys()
	keys.sort()
	for k in keys:
		out[k] = totals[k]
	return out


static func _parse_nonneg_intfrac_str(raw_str: String) -> PackedInt64Array:
	var s: String = raw_str.strip_edges()
	if s.is_empty():
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	if s.begins_with("-"):
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	if s.begins_with("+"):
		s = s.substr(1)
	if s.contains("/"):
		var parts: PackedStringArray = s.split("/", false)
		if parts.size() != 2 or not parts[0].is_valid_int() or not parts[1].is_valid_int():
			Int128Math._fail(ERR_VALUE)
			return PackedInt64Array()
		var den_i: int = int(parts[1])
		if den_i <= 0:
			Int128Math._fail(ERR_VALUE)
			return PackedInt64Array()
		return IntFrac.make(int(parts[0]), den_i)
	if s.contains("."):
		var dparts: PackedStringArray = s.split(".")
		if dparts.size() != 2:
			Int128Math._fail(ERR_VALUE)
			return PackedInt64Array()
		var int_part: String = dparts[0] if not dparts[0].is_empty() else "0"
		var frac_part: String = dparts[1]
		if not int_part.is_valid_int() or frac_part.is_empty() or not frac_part.is_valid_int():
			Int128Math._fail(ERR_VALUE)
			return PackedInt64Array()
		var num_s: String = int_part + frac_part
		var den_d: int = 1
		for _i in range(frac_part.length()):
			den_d *= 10
		return IntFrac.make(int(num_s), den_d)
	if not s.is_valid_int():
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	return IntFrac.from_int(int(s))


## 自 JSON Dictionary 解析各貨輕量顯示用最低參考規模（回傳 good_id -> IntFrac；嚴禁浮點數）。
static func parse_min_reference_rates_by_good(raw: Variant) -> Dictionary:
	var out: Dictionary = {}
	if raw == null or not (raw is Dictionary):
		return out
	var d: Dictionary = raw as Dictionary
	var keys: Array = d.keys()
	keys.sort()
	for gid_v in keys:
		var gid: String = String(gid_v)
		if gid.is_empty():
			Int128Math._fail(ERR_VALUE)
			return {}
		var val_v: Variant = d[gid_v]
		var val_if: PackedInt64Array
		if val_v is PackedInt64Array and (val_v as PackedInt64Array).size() == 2:
			val_if = val_v as PackedInt64Array
		elif typeof(val_v) == TYPE_INT:
			val_if = IntFrac.from_int(int(val_v))
		elif typeof(val_v) == TYPE_STRING:
			val_if = _parse_nonneg_intfrac_str(String(val_v))
		elif val_v is Array and (val_v as Array).size() == 2:
			var pair_a: Array = val_v as Array
			if pair_a[0] is PackedInt64Array and pair_a[1] is PackedInt64Array:
				val_if = big_frac_to_intfrac(pair_a)
			elif (typeof(pair_a[0]) == TYPE_STRING or typeof(pair_a[0]) == TYPE_INT) and (typeof(pair_a[1]) == TYPE_STRING or typeof(pair_a[1]) == TYPE_INT):
				var bn: PackedInt64Array = BigInt.from_text(String(pair_a[0]))
				var bd: PackedInt64Array = BigInt.from_text(String(pair_a[1]))
				val_if = big_frac_to_intfrac(BigFrac.make(bn, bd))
			else:
				Int128Math._fail(ERR_VALUE)
				return {}
		else:
			Int128Math._fail(ERR_VALUE)
			return {}
		if Int128Math.last_error != "" or not IntFrac.is_valid(val_if) or IntFrac.sign(val_if) < 0:
			if Int128Math.last_error == "":
				Int128Math._fail(ERR_VALUE)
			return {}
		out[gid] = val_if
	return out


## 合併轉口額外參考規模與各貨最低顯示參考規模（逐貨取較大值，皆為 IntFrac）。
static func merge_min_reference_rates(extra_reference_rates: Dictionary, min_reference_rates_by_good: Dictionary) -> Dictionary:
	var merged: Dictionary = {}
	for gid in extra_reference_rates:
		var gs: String = String(gid)
		var v: PackedInt64Array = extra_reference_rates[gid]
		if gs.is_empty() or IntFrac.sign(v) < 0:
			Int128Math._fail(ERR_VALUE)
			return {}
		merged[gs] = v
	for gid2 in min_reference_rates_by_good:
		var gs2: String = String(gid2)
		var v2: PackedInt64Array = min_reference_rates_by_good[gid2]
		if gs2.is_empty() or IntFrac.sign(v2) < 0:
			Int128Math._fail(ERR_VALUE)
			return {}
		if not merged.has(gs2) or IntFrac.cmp(v2, merged[gs2]) > 0:
			merged[gs2] = v2
	return merged


## 價格曲線分母參考規模（對稱納入封存／爬坡產能參考與轉口港額外參考）。
## 參考規模_g = max(本地消耗_g, 本地城市工坊加權日產能_g × local_weight, 額外參考_g, 最低顯示參考_g)。
static func compute_city_pricing_reference_rate(daily_consumption: Dictionary, workshops: Array, local_weight: PackedInt64Array, extra_reference_rates: Dictionary, inactive_production_weight: PackedInt64Array, min_reference_ratio: PackedInt64Array, qty_scale_value: int, min_reference_rates_by_good: Dictionary = {}) -> Dictionary:
	var one: PackedInt64Array = IntFrac.one()
	if IntFrac.sign(local_weight) < 0 or IntFrac.sign(inactive_production_weight) < 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	if IntFrac.sign(min_reference_ratio) < 0 or IntFrac.cmp(min_reference_ratio, one) > 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	var merged_extra: Dictionary = merge_min_reference_rates(extra_reference_rates, min_reference_rates_by_good)
	if Int128Math.last_error != "":
		return {}
	var inactive_nonzero: bool = IntFrac.sign(inactive_production_weight) > 0
	var min_ref_nonzero: bool = min_reference_ratio[NUM] > 0
	var local_prod: Dictionary = {}
	for ws in workshops:
		if not ws["is_city_owned"]:
			continue
		var out_qty: int = ws["full_output_qty_raw"]
		if out_qty <= 0:
			continue
		var weight: PackedInt64Array
		if ws["is_mothballed"] or ws["active_workers"] == 0:
			if not inactive_nonzero:
				continue
			weight = inactive_production_weight
		elif min_ref_nonzero and _cmp_prod(ws["active_workers"], min_reference_ratio[DEN], min_reference_ratio[NUM], ws["max_workers"]) < 0:
			weight = min_reference_ratio
		else:
			weight = IntFrac.make(ws["active_workers"], ws["max_workers"])
		var prod: PackedInt64Array = IntFrac.mul(IntFrac.make(out_qty, qty_scale_value), weight)
		if Int128Math.last_error != "":
			return {}
		if IntFrac.sign(prod) > 0:
			_accumulate(local_prod, ws["output_good_id"], prod)
	if Int128Math.last_error != "":
		return {}
	var all_goods: Dictionary = {}
	for g in daily_consumption:
		all_goods[g] = true
	for g in local_prod:
		all_goods[g] = true
	for g in merged_extra:
		all_goods[g] = true
	var keys: Array = all_goods.keys()
	keys.sort()
	var refs: Dictionary = {}
	for gid in keys:
		var cons_val: PackedInt64Array = daily_consumption.get(gid, IntFrac.zero())
		var prod_ref: PackedInt64Array = IntFrac.mul(local_prod.get(gid, IntFrac.zero()), local_weight)
		var extra_val: PackedInt64Array = merged_extra.get(gid, IntFrac.zero())
		if Int128Math.last_error != "":
			return {}
		var best: PackedInt64Array = cons_val
		if IntFrac.cmp(prod_ref, best) > 0:
			best = prod_ref
		if IntFrac.cmp(extra_val, best) > 0:
			best = extra_val
		refs[gid] = best
	return refs
