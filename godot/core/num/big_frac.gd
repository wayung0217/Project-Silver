extends RefCounted
## 任意精度有理數 BigFrac：以 [分子 BigInt, 分母 BigInt] 表示（零浮點）。
##
## 不變式：分母恆正（> 0）、分子與分母互質（已約分）、零值恆為 [BigInt.zero(), BigInt.from_int(1)]。
## 錯誤處理與其他數值核心一致：失敗時透過 Int128Math 設定 last_error 並回傳空陣列 []。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")

const NUM: int = 0
const DEN: int = 1
const PAIR_SIZE: int = 2

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const SMALL_BIGINT_MAX_LEN: int = 3
const SAFE_MUL_I31: int = 2147483647
const SAFE_ADD_LIM: int = 1500000000
const HALF_FACTOR: int = 2


static func _empty() -> Array:
	return []


static func _one_big() -> PackedInt64Array:
	return BigInt.ONE


static func is_valid(f: Variant) -> bool:
	if not (f is Array):
		return false
	var a: Array = f
	if a.size() != PAIR_SIZE:
		return false
	if not (a[NUM] is PackedInt64Array and a[DEN] is PackedInt64Array):
		return false
	return not (a[NUM] as PackedInt64Array).is_empty() and not (a[DEN] as PackedInt64Array).is_empty()


static func zero() -> Array:
	return [BigInt.ZERO, BigInt.ONE]


static func one() -> Array:
	return [BigInt.ONE, BigInt.ONE]


static func from_int(n: int) -> Array:
	if n == 0:
		return [BigInt.ZERO, BigInt.ONE]
	if n == 1:
		return [BigInt.ONE, BigInt.ONE]
	return [BigInt.from_int(n), BigInt.ONE]


static func from_int_frac(f: PackedInt64Array) -> Array:
	if f.size() != PAIR_SIZE:
		Int128Math._fail(ERR_TYPE)
		return _empty()
	return make_ints(f[NUM], f[DEN])


static func _gcd_i64(a: int, b: int) -> int:
	var x: int = a if a >= 0 else -a
	var y: int = b if b >= 0 else -b
	while y != 0:
		var t: int = x % y
		x = y
		y = t
	return x


static func make_ints(n: int, d: int) -> Array:
	if d == 0:
		Int128Math._fail(Int128Math.ERR_ZERO_DIV)
		return _empty()
	if n == 0:
		return [BigInt.ZERO, BigInt.ONE]
	if n == d:
		return [BigInt.ONE, BigInt.ONE]
	if d == 1:
		return [BigInt.from_int(n), BigInt.ONE]
	if n != Int128Math.INT64_MIN and d != Int128Math.INT64_MIN:
		var nn: int = n
		var dd: int = d
		if dd < 0:
			nn = -nn
			dd = -dd
		if dd == 1:
			return [BigInt.from_int(nn), BigInt.ONE]
		var g: int = _gcd_i64(nn, dd)
		if g == 1:
			return [BigInt.from_int(nn), BigInt.from_int(dd)]
		return [BigInt.from_int(nn / g), BigInt.from_int(dd / g)]
	return make(BigInt.from_int(n), BigInt.from_int(d))


static func make(num: PackedInt64Array, den: PackedInt64Array) -> Array:
	if den.is_empty() or num.is_empty():
		Int128Math._fail(ERR_TYPE)
		return _empty()
	if den[0] == 0:
		Int128Math._fail(Int128Math.ERR_ZERO_DIV)
		return _empty()
	if num[0] == 0:
		return [BigInt.ZERO, BigInt.ONE]
	if num.size() <= SMALL_BIGINT_MAX_LEN and den.size() <= SMALL_BIGINT_MAX_LEN:
		var ni: int = BigInt._small_to_int(num)
		var di: int = BigInt._small_to_int(den)
		if di < 0:
			ni = -ni
			di = -di
		if ni == di:
			return [BigInt.ONE, BigInt.ONE]
		if di == 1:
			return [BigInt.from_int(ni), BigInt.ONE]
		var gi: int = _gcd_i64(ni, di)
		if gi == 1:
			return [BigInt.from_int(ni), BigInt.from_int(di)]
		return [BigInt.from_int(ni / gi), BigInt.from_int(di / gi)]
	var n: PackedInt64Array = num
	var d: PackedInt64Array = den
	if d[0] < 0:
		n = BigInt.neg(n)
		d = BigInt.neg(d)
	if BigInt.eq(n, d):
		return [BigInt.ONE, BigInt.ONE]
	if BigInt.is_one(d):
		return [n, d]
	var g: PackedInt64Array = BigInt.gcd(n, d)
	if BigInt.is_one(g):
		return [n, d]
	return [BigInt.floor_div(n, g), BigInt.floor_div(d, g)]


## 解析黃金檔／輸入格式：接受 ["num", "den"] 字串對或 [int, int] 整數對；禁止 float／bool。
static func from_text_pair(pair: Variant) -> Array:
	if not (pair is Array):
		Int128Math._fail(ERR_TYPE)
		return _empty()
	var a: Array = pair
	if a.size() != PAIR_SIZE:
		Int128Math._fail(ERR_VALUE)
		return _empty()
	var n_big: PackedInt64Array
	var d_big: PackedInt64Array
	if typeof(a[NUM]) == TYPE_STRING and typeof(a[DEN]) == TYPE_STRING:
		n_big = BigInt.from_text(a[NUM])
		if Int128Math.last_error != "":
			return _empty()
		d_big = BigInt.from_text(a[DEN])
		if Int128Math.last_error != "":
			return _empty()
	elif typeof(a[NUM]) == TYPE_INT and typeof(a[DEN]) == TYPE_INT:
		n_big = BigInt.from_int(a[NUM])
		d_big = BigInt.from_int(a[DEN])
	else:
		Int128Math._fail(ERR_TYPE)
		return _empty()
	return make(n_big, d_big)


## 轉為黃金檔標準十進位字串對 ["num", "den"]。
static func to_text_pair(f: Array) -> Array:
	return [BigInt.to_text(f[NUM]), BigInt.to_text(f[DEN])]


## 支援 PackedInt64Array（IntFrac）、BigFrac、int、十進位字串或 [num, den] 對。
static func from_variant(v: Variant) -> Array:
	if v is PackedInt64Array:
		return from_int_frac(v)
	if typeof(v) == TYPE_INT:
		return from_int(v)
	if typeof(v) == TYPE_STRING:
		var parsed: PackedInt64Array = FixedPoint.parse_decimal(v)
		if parsed.is_empty():
			return _empty()
		return from_int_frac(parsed)
	if v is Array:
		var arr: Array = v
		if is_valid(arr):
			return arr
		return from_text_pair(arr)
	Int128Math._fail(ERR_TYPE)
	return _empty()


static func sign_of(f: Array) -> int:
	return BigInt.sign_of(f[NUM])


static func is_zero(f: Array) -> bool:
	return BigInt.is_zero(f[NUM])


static func neg(f: Array) -> Array:
	if BigInt.is_zero(f[NUM]):
		return f
	return [BigInt.neg(f[NUM]), f[DEN]]


static func add(a: Array, b: Array) -> Array:
	return _add_signed(a, b, false)


static func sub(a: Array, b: Array) -> Array:
	return _add_signed(a, b, true)


static func _add_signed(a: Array, b: Array, negate_b: bool) -> Array:
	var an_p: PackedInt64Array = a[NUM]
	var bn_p: PackedInt64Array = b[NUM]
	if bn_p[0] == 0:
		return a
	if an_p[0] == 0:
		return [BigInt.neg(bn_p), b[DEN]] if negate_b else b
	var ad_p: PackedInt64Array = a[DEN]
	var bd_p: PackedInt64Array = b[DEN]
	if an_p.size() <= SMALL_BIGINT_MAX_LEN and ad_p.size() <= SMALL_BIGINT_MAX_LEN and bn_p.size() <= SMALL_BIGINT_MAX_LEN and bd_p.size() <= SMALL_BIGINT_MAX_LEN:
		var an: int = BigInt._small_to_int(an_p)
		var ad: int = BigInt._small_to_int(ad_p)
		var bn: int = BigInt._small_to_int(bn_p)
		if negate_b:
			bn = -bn
		var bd: int = BigInt._small_to_int(bd_p)
		if ad == bd:
			var sn_i: int = an + bn
			if sn_i == 0:
				return [BigInt.ZERO, BigInt.ONE]
			if ad == 1:
				return [BigInt.from_int(sn_i), BigInt.ONE]
			var gs_i: int = _gcd_i64(sn_i, ad)
			if gs_i == 1:
				return [BigInt.from_int(sn_i), ad_p]
			return [BigInt.from_int(sn_i / gs_i), BigInt.from_int(ad / gs_i)]
		var gf: int = _gcd_i64(ad, bd)
		var ap: int = ad / gf
		var bp: int = bd / gf
		if absi(an) <= SAFE_ADD_LIM and absi(bn) <= SAFE_ADD_LIM and ad <= SAFE_ADD_LIM and bd <= SAFE_ADD_LIM:
			var num_i: int = an * bp + bn * ap
			if num_i == 0:
				return [BigInt.ZERO, BigInt.ONE]
			var den_i: int = ad * bp
			if gf == 1:
				return [BigInt.from_int(num_i), BigInt.from_int(den_i)]
			var g2_i: int = _gcd_i64(num_i, gf)
			if g2_i == 1:
				return [BigInt.from_int(num_i), BigInt.from_int(den_i)]
			return [BigInt.from_int(num_i / g2_i), BigInt.from_int(den_i / g2_i)]
		var num_s: PackedInt64Array = BigInt.add(BigInt.mul_i64(an, bp), BigInt.mul_i64(bn, ap))
		if num_s[0] == 0:
			return [BigInt.ZERO, BigInt.ONE]
		var den_s: PackedInt64Array = BigInt.mul_i64(ad, bp)
		if gf == 1:
			return [num_s, den_s]
		var gf_b: PackedInt64Array = BigInt.from_int(gf)
		var r_gf: PackedInt64Array = BigInt.divmod_floor(num_s, gf_b)[1]
		var g2_s: int = _gcd_i64(BigInt._small_to_int(r_gf), gf)
		if g2_s == 1:
			return [num_s, den_s]
		var g2_sb: PackedInt64Array = BigInt.from_int(g2_s)
		return [BigInt.floor_div(num_s, g2_sb), BigInt.floor_div(den_s, g2_sb)]
	if negate_b:
		bn_p = BigInt.neg(bn_p)
	if BigInt.eq(ad_p, bd_p):
		var sum_n: PackedInt64Array = BigInt.add(an_p, bn_p)
		if sum_n[0] == 0:
			return [BigInt.ZERO, BigInt.ONE]
		if BigInt.is_one(ad_p):
			return [sum_n, BigInt.ONE]
		var g_same: PackedInt64Array = BigInt.gcd(BigInt.divmod_floor(sum_n, ad_p)[1], ad_p)
		if BigInt.is_one(g_same):
			return [sum_n, ad_p]
		return [BigInt.floor_div(sum_n, g_same), BigInt.floor_div(ad_p, g_same)]
	var g: PackedInt64Array = BigInt.gcd(ad_p, bd_p)
	if BigInt.is_one(g):
		var n_raw: PackedInt64Array = BigInt.add(BigInt.mul(an_p, bd_p), BigInt.mul(bn_p, ad_p))
		if n_raw[0] == 0:
			return [BigInt.ZERO, BigInt.ONE]
		return [n_raw, BigInt.mul(ad_p, bd_p)]
	var ap_b: PackedInt64Array = BigInt.floor_div(ad_p, g)
	var bp_b: PackedInt64Array = BigInt.floor_div(bd_p, g)
	var num: PackedInt64Array = BigInt.add(BigInt.mul(an_p, bp_b), BigInt.mul(bn_p, ap_b))
	if num[0] == 0:
		return [BigInt.ZERO, BigInt.ONE]
	var den: PackedInt64Array = BigInt.mul(ad_p, bp_b)
	var g2: PackedInt64Array = BigInt.gcd(BigInt.divmod_floor(num, g)[1], g)
	if BigInt.is_one(g2):
		return [num, den]
	return [BigInt.floor_div(num, g2), BigInt.floor_div(den, g2)]


static func mul(a: Array, b: Array) -> Array:
	var an_p: PackedInt64Array = a[NUM]
	var bn_p: PackedInt64Array = b[NUM]
	if an_p[0] == 0 or bn_p[0] == 0:
		return [BigInt.ZERO, BigInt.ONE]
	var ad_p: PackedInt64Array = a[DEN]
	var bd_p: PackedInt64Array = b[DEN]
	if an_p.size() <= SMALL_BIGINT_MAX_LEN and ad_p.size() <= SMALL_BIGINT_MAX_LEN and bn_p.size() <= SMALL_BIGINT_MAX_LEN and bd_p.size() <= SMALL_BIGINT_MAX_LEN:
		var an: int = BigInt._small_to_int(an_p)
		var ad: int = BigInt._small_to_int(ad_p)
		if an == 1 and ad == 1:
			return b
		var bn: int = BigInt._small_to_int(bn_p)
		var bd: int = BigInt._small_to_int(bd_p)
		if bn == 1 and bd == 1:
			return a
		var g1_i: int = _gcd_i64(an, bd)
		var g2_i: int = _gcd_i64(bn, ad)
		var an_s: int = an / g1_i
		var bd_s: int = bd / g1_i
		var bn_s: int = bn / g2_i
		var ad_s: int = ad / g2_i
		var an_a: int = absi(an_s)
		var bn_a: int = absi(bn_s)
		if ((an_a <= SAFE_MUL_I31 and bn_a <= SAFE_MUL_I31) or an_a <= Int128Math.INT64_MAX / bn_a) and ((ad_s <= SAFE_MUL_I31 and bd_s <= SAFE_MUL_I31) or ad_s <= Int128Math.INT64_MAX / bd_s):
			return [BigInt.from_int(an_s * bn_s), BigInt.from_int(ad_s * bd_s)]
		return [BigInt.mul_i64(an_s, bn_s), BigInt.mul_i64(ad_s, bd_s)]
	var g1: PackedInt64Array = BigInt.gcd(an_p, bd_p)
	var g2: PackedInt64Array = BigInt.gcd(bn_p, ad_p)
	var an_b: PackedInt64Array = an_p if BigInt.is_one(g1) else BigInt.floor_div(an_p, g1)
	var bd_b: PackedInt64Array = bd_p if BigInt.is_one(g1) else BigInt.floor_div(bd_p, g1)
	var bn_b: PackedInt64Array = bn_p if BigInt.is_one(g2) else BigInt.floor_div(bn_p, g2)
	var ad_b: PackedInt64Array = ad_p if BigInt.is_one(g2) else BigInt.floor_div(ad_p, g2)
	return [BigInt.mul(an_b, bn_b), BigInt.mul(ad_b, bd_b)]


static func div(a: Array, b: Array) -> Array:
	var bn_p: PackedInt64Array = b[NUM]
	if bn_p[0] == 0:
		Int128Math._fail(Int128Math.ERR_ZERO_DIV)
		return _empty()
	var an_p: PackedInt64Array = a[NUM]
	if an_p[0] == 0:
		return [BigInt.ZERO, BigInt.ONE]
	var ad_p: PackedInt64Array = a[DEN]
	var bd_p: PackedInt64Array = b[DEN]
	if an_p.size() <= SMALL_BIGINT_MAX_LEN and ad_p.size() <= SMALL_BIGINT_MAX_LEN and bn_p.size() <= SMALL_BIGINT_MAX_LEN and bd_p.size() <= SMALL_BIGINT_MAX_LEN:
		var an: int = BigInt._small_to_int(an_p)
		var ad: int = BigInt._small_to_int(ad_p)
		var bn: int = BigInt._small_to_int(bn_p)
		var bd: int = BigInt._small_to_int(bd_p)
		if bn == 1 and bd == 1:
			return a
		var g1_i: int = _gcd_i64(an, bn)
		var g2_i: int = _gcd_i64(ad, bd)
		var an_s: int = an / g1_i
		var bn_s: int = bn / g1_i
		var ad_s: int = ad / g2_i
		var bd_s: int = bd / g2_i
		if bn_s < 0:
			an_s = -an_s
			bn_s = -bn_s
		var an_a2: int = absi(an_s)
		if ((an_a2 <= SAFE_MUL_I31 and bd_s <= SAFE_MUL_I31) or an_a2 <= Int128Math.INT64_MAX / bd_s) and ((ad_s <= SAFE_MUL_I31 and bn_s <= SAFE_MUL_I31) or ad_s <= Int128Math.INT64_MAX / bn_s):
			return [BigInt.from_int(an_s * bd_s), BigInt.from_int(ad_s * bn_s)]
		return [BigInt.mul_i64(an_s, bd_s), BigInt.mul_i64(ad_s, bn_s)]
	var g1: PackedInt64Array = BigInt.gcd(an_p, bn_p)
	var g2: PackedInt64Array = BigInt.gcd(ad_p, bd_p)
	var an_b: PackedInt64Array = an_p if BigInt.is_one(g1) else BigInt.floor_div(an_p, g1)
	var bn_b: PackedInt64Array = bn_p if BigInt.is_one(g1) else BigInt.floor_div(bn_p, g1)
	var ad_b: PackedInt64Array = ad_p if BigInt.is_one(g2) else BigInt.floor_div(ad_p, g2)
	var bd_b: PackedInt64Array = bd_p if BigInt.is_one(g2) else BigInt.floor_div(bd_p, g2)
	var num: PackedInt64Array = BigInt.mul(an_b, bd_b)
	var den: PackedInt64Array = BigInt.mul(ad_b, bn_b)
	if den[0] < 0:
		num = BigInt.neg(num)
		den = BigInt.neg(den)
	return [num, den]


static func cmp(a: Array, b: Array) -> int:
	var an_p: PackedInt64Array = a[NUM]
	var bn_p: PackedInt64Array = b[NUM]
	var sa: int = an_p[0]
	var sb: int = bn_p[0]
	if sa != sb:
		return 1 if sa > sb else -1
	if sa == 0:
		return 0
	var ad_p: PackedInt64Array = a[DEN]
	var bd_p: PackedInt64Array = b[DEN]
	if an_p.size() <= 2 and bd_p.size() <= 2 and bn_p.size() <= 2 and ad_p.size() <= 2:
		var lhs: int = (an_p[1] * sa) * bd_p[1]
		var rhs: int = (bn_p[1] * sb) * ad_p[1]
		if lhs == rhs:
			return 0
		return 1 if lhs > rhs else -1
	if BigInt.eq(ad_p, bd_p):
		return BigInt.cmp(an_p, bn_p)
	if an_p.size() <= SMALL_BIGINT_MAX_LEN and bd_p.size() <= SMALL_BIGINT_MAX_LEN and bn_p.size() <= SMALL_BIGINT_MAX_LEN and ad_p.size() <= SMALL_BIGINT_MAX_LEN:
		return Int128Math.cmp_mul_i64(
			BigInt._small_to_int(an_p), BigInt._small_to_int(bd_p),
			BigInt._small_to_int(bn_p), BigInt._small_to_int(ad_p)
		)
	# 零乘法 limb 數上界剪枝：k 個 limb（基底 2^30，首位 >= 1）的乘積長度恆落在 [n+m-2, n+m-1]。
	# 若兩側長度估計差 >= 2，可直接斷定大小而不需執行多 limb BigInt.mul。
	var lhs_len: int = an_p.size() + bd_p.size()
	var rhs_len: int = bn_p.size() + ad_p.size()
	if lhs_len - rhs_len >= 2:
		return sa
	if rhs_len - lhs_len >= 2:
		return -sa
	return BigInt.cmp(BigInt.mul(an_p, bd_p), BigInt.mul(bn_p, ad_p))


static func eq(a: Array, b: Array) -> bool:
	return BigInt.eq(a[NUM], b[NUM]) and BigInt.eq(a[DEN], b[DEN])


static func min_val(a: Array, b: Array) -> Array:
	return b if cmp(b, a) < 0 else a


static func max_val(a: Array, b: Array) -> Array:
	return b if cmp(b, a) > 0 else a


static func floor_big(f: Array) -> PackedInt64Array:
	return BigInt.floor_div(f[NUM], f[DEN])


static func floor_int(f: Array) -> int:
	var n_p: PackedInt64Array = f[NUM]
	var d_p: PackedInt64Array = f[DEN]
	if n_p.size() <= SMALL_BIGINT_MAX_LEN and d_p.size() <= SMALL_BIGINT_MAX_LEN:
		var nv: int = BigInt._small_to_int(n_p)
		var dv: int = BigInt._small_to_int(d_p)
		if nv == 0:
			return 0
		var qv: int = nv / dv
		var rv: int = nv % dv
		if rv != 0 and ((rv < 0) != (dv < 0)):
			qv -= 1
		return qv
	return BigInt.to_int(floor_big(f))


static func ceil_int(f: Array) -> int:
	var n_p: PackedInt64Array = f[NUM]
	var d_p: PackedInt64Array = f[DEN]
	if n_p.size() <= SMALL_BIGINT_MAX_LEN and d_p.size() <= SMALL_BIGINT_MAX_LEN:
		var nv: int = BigInt._small_to_int(n_p)
		var dv: int = BigInt._small_to_int(d_p)
		if nv == 0:
			return 0
		var qv: int = nv / dv
		var rv: int = nv % dv
		if rv != 0 and ((rv < 0) == (dv < 0)):
			qv += 1
		return qv
	return BigInt.to_int(BigInt.ceil_div(n_p, d_p))


## 回傳 [whole_bigint, rem_bigfrac]，使 f == whole + rem 且 0 <= rem < 1。
static func divmod_big(f: Array) -> Array:
	var dm: Array = BigInt.divmod_floor(f[NUM], f[DEN])
	var whole: PackedInt64Array = dm[0]
	var rem_n: PackedInt64Array = dm[1]
	if BigInt.is_zero(rem_n):
		return [whole, zero()]
	return [whole, [rem_n, f[DEN]]]


## 未約分大整數比值直接銀行家四捨五入回 int64（略過中間 GCD 化簡）。
static func round_half_to_even_ratio_int(num: PackedInt64Array, den: PackedInt64Array) -> int:
	if den[0] == 0:
		return Int128Math._fail(Int128Math.ERR_ZERO_DIV)
	var n_p: PackedInt64Array = num
	var d_p: PackedInt64Array = den
	if d_p[0] < 0:
		n_p = BigInt.neg(n_p)
		d_p = BigInt.neg(d_p)
	if n_p.size() <= SMALL_BIGINT_MAX_LEN and d_p.size() <= SMALL_BIGINT_MAX_LEN:
		var nv: int = BigInt._small_to_int(n_p)
		var dv: int = BigInt._small_to_int(d_p)
		if nv == 0:
			return 0
		var qv: int = nv / dv
		var rv: int = nv % dv
		if rv != 0 and rv < 0:
			qv -= 1
			rv += dv
		var two_r: int = rv + rv
		if two_r < dv:
			return qv
		if two_r > dv:
			return qv + 1
		return qv if (qv & 1) == 0 else qv + 1
	var dm: Array = BigInt.divmod_floor(n_p, d_p)
	var q: int = BigInt.to_int(dm[0])
	if Int128Math.last_error != "":
		return 0
	var r: PackedInt64Array = dm[1]
	var two_rb: PackedInt64Array = BigInt.add(r, r)
	var c: int = BigInt.cmp(two_rb, d_p)
	if c < 0:
		return q
	if c > 0:
		return q + 1
	return q if (q & 1) == 0 else q + 1


## 銀行家四捨五入（半數靠偶數，與 Python round(Fraction) 完全一致），回傳 BigInt。
static func round_half_to_even_big(f: Array) -> PackedInt64Array:
	var n_p: PackedInt64Array = f[NUM]
	var d_p: PackedInt64Array = f[DEN]
	if n_p.size() <= SMALL_BIGINT_MAX_LEN and d_p.size() <= SMALL_BIGINT_MAX_LEN:
		var nv: int = BigInt._small_to_int(n_p)
		var dv: int = BigInt._small_to_int(d_p)
		if nv == 0:
			return BigInt.zero()
		var qv: int = nv / dv
		var rv: int = nv % dv
		if rv != 0 and rv < 0:
			qv -= 1
			rv += dv
		var two_rv: int = rv + rv
		if two_rv > dv or (two_rv == dv and (qv & 1) != 0):
			qv += 1
		return BigInt.from_int(qv)
	var dm: Array = BigInt.divmod_floor(n_p, d_p)
	var q: PackedInt64Array = dm[0]
	var r: PackedInt64Array = dm[1]
	var two_r: PackedInt64Array = BigInt.add(r, r)
	var c: int = BigInt.cmp(two_r, d_p)
	if c < 0:
		return q
	if c > 0:
		return BigInt.add(q, _one_big())
	return q if BigInt.is_even(q) else BigInt.add(q, _one_big())


## 銀行家四捨五入並轉回 int64。
static func round_half_to_even_int(f: Array) -> int:
	return round_half_to_even_ratio_int(f[NUM], f[DEN])


## 半數向上取整（與 Python (n * 2 + d) // (2 * d) 一致）。
static func round_half_up_int(f: Array) -> int:
	var n_p: PackedInt64Array = f[NUM]
	var d_p: PackedInt64Array = f[DEN]
	if n_p.size() <= SMALL_BIGINT_MAX_LEN and d_p.size() <= SMALL_BIGINT_MAX_LEN:
		var nv: int = BigInt._small_to_int(n_p)
		var dv: int = BigInt._small_to_int(d_p)
		var top: int = nv * HALF_FACTOR + dv
		var bot: int = dv * HALF_FACTOR
		var qv: int = top / bot
		var rv: int = top % bot
		if rv != 0 and rv < 0:
			qv -= 1
		return qv
	var two_n: PackedInt64Array = BigInt.add(n_p, n_p)
	var two_d: PackedInt64Array = BigInt.add(d_p, d_p)
	return BigInt.to_int(BigInt.floor_div(BigInt.add(two_n, d_p), two_d))
