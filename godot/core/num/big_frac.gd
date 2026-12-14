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


static func _empty() -> Array:
	return []


static func _one_big() -> PackedInt64Array:
	return BigInt.from_int(1)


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
	return [BigInt.zero(), _one_big()]


static func one() -> Array:
	return [_one_big(), _one_big()]


static func from_int(n: int) -> Array:
	if n == 0:
		return zero()
	if n == 1:
		return one()
	return [BigInt.from_int(n), _one_big()]


static func from_int_frac(f: PackedInt64Array) -> Array:
	if f.size() != PAIR_SIZE:
		Int128Math._fail(ERR_TYPE)
		return _empty()
	return make_ints(f[NUM], f[DEN])


static func make_ints(n: int, d: int) -> Array:
	return make(BigInt.from_int(n), BigInt.from_int(d))


static func make(num: PackedInt64Array, den: PackedInt64Array) -> Array:
	if den.is_empty() or num.is_empty():
		Int128Math._fail(ERR_TYPE)
		return _empty()
	if BigInt.is_zero(den):
		Int128Math._fail(Int128Math.ERR_ZERO_DIV)
		return _empty()
	if BigInt.is_zero(num):
		return zero()
	var n: PackedInt64Array = num
	var d: PackedInt64Array = den
	if BigInt.sign_of(d) < 0:
		n = BigInt.neg(n)
		d = BigInt.neg(d)
	if BigInt.eq(n, d):
		return one()
	var one_b: PackedInt64Array = _one_big()
	if BigInt.eq(d, one_b):
		return [n, d]
	var g: PackedInt64Array = BigInt.gcd(n, d)
	if BigInt.eq(g, one_b):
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
	if BigInt.is_zero(a[NUM]):
		return b
	if BigInt.is_zero(b[NUM]):
		return a
	var ad: PackedInt64Array = a[DEN]
	var bd: PackedInt64Array = b[DEN]
	var one_b: PackedInt64Array = _one_big()
	if BigInt.eq(ad, bd):
		var sum_n: PackedInt64Array = BigInt.add(a[NUM], b[NUM])
		if BigInt.is_zero(sum_n):
			return zero()
		if BigInt.eq(ad, one_b):
			return [sum_n, one_b]
		var g_same: PackedInt64Array = BigInt.gcd(BigInt.divmod_floor(sum_n, ad)[1], ad)
		if BigInt.eq(g_same, one_b):
			return [sum_n, ad]
		return [BigInt.floor_div(sum_n, g_same), BigInt.floor_div(ad, g_same)]
	var g: PackedInt64Array = BigInt.gcd(ad, bd)
	if BigInt.eq(g, one_b):
		var n_raw: PackedInt64Array = BigInt.add(BigInt.mul(a[NUM], bd), BigInt.mul(b[NUM], ad))
		if BigInt.is_zero(n_raw):
			return zero()
		return [n_raw, BigInt.mul(ad, bd)]
	var ap: PackedInt64Array = BigInt.floor_div(ad, g)
	var bp: PackedInt64Array = BigInt.floor_div(bd, g)
	var num: PackedInt64Array = BigInt.add(BigInt.mul(a[NUM], bp), BigInt.mul(b[NUM], ap))
	if BigInt.is_zero(num):
		return zero()
	var den: PackedInt64Array = BigInt.mul(ad, bp)
	var g2: PackedInt64Array = BigInt.gcd(BigInt.divmod_floor(num, g)[1], g)
	if BigInt.eq(g2, one_b):
		return [num, den]
	return [BigInt.floor_div(num, g2), BigInt.floor_div(den, g2)]


static func sub(a: Array, b: Array) -> Array:
	return add(a, neg(b))


static func mul(a: Array, b: Array) -> Array:
	if BigInt.is_zero(a[NUM]) or BigInt.is_zero(b[NUM]):
		return zero()
	var one_b: PackedInt64Array = _one_big()
	var g1: PackedInt64Array = BigInt.gcd(a[NUM], b[DEN])
	var g2: PackedInt64Array = BigInt.gcd(b[NUM], a[DEN])
	var an: PackedInt64Array = a[NUM] if BigInt.eq(g1, one_b) else BigInt.floor_div(a[NUM], g1)
	var bd: PackedInt64Array = b[DEN] if BigInt.eq(g1, one_b) else BigInt.floor_div(b[DEN], g1)
	var bn: PackedInt64Array = b[NUM] if BigInt.eq(g2, one_b) else BigInt.floor_div(b[NUM], g2)
	var ad: PackedInt64Array = a[DEN] if BigInt.eq(g2, one_b) else BigInt.floor_div(a[DEN], g2)
	return [BigInt.mul(an, bn), BigInt.mul(ad, bd)]


static func div(a: Array, b: Array) -> Array:
	if BigInt.is_zero(b[NUM]):
		Int128Math._fail(Int128Math.ERR_ZERO_DIV)
		return _empty()
	if BigInt.is_zero(a[NUM]):
		return zero()
	var one_b: PackedInt64Array = _one_big()
	var g1: PackedInt64Array = BigInt.gcd(a[NUM], b[NUM])
	var g2: PackedInt64Array = BigInt.gcd(a[DEN], b[DEN])
	var an: PackedInt64Array = a[NUM] if BigInt.eq(g1, one_b) else BigInt.floor_div(a[NUM], g1)
	var bn: PackedInt64Array = b[NUM] if BigInt.eq(g1, one_b) else BigInt.floor_div(b[NUM], g1)
	var ad: PackedInt64Array = a[DEN] if BigInt.eq(g2, one_b) else BigInt.floor_div(a[DEN], g2)
	var bd: PackedInt64Array = b[DEN] if BigInt.eq(g2, one_b) else BigInt.floor_div(b[DEN], g2)
	var num: PackedInt64Array = BigInt.mul(an, bd)
	var den: PackedInt64Array = BigInt.mul(ad, bn)
	if BigInt.sign_of(den) < 0:
		num = BigInt.neg(num)
		den = BigInt.neg(den)
	return [num, den]


static func cmp(a: Array, b: Array) -> int:
	var sa: int = BigInt.sign_of(a[NUM])
	var sb: int = BigInt.sign_of(b[NUM])
	if sa != sb:
		return 1 if sa > sb else -1
	if sa == 0:
		return 0
	if BigInt.eq(a[DEN], b[DEN]):
		return BigInt.cmp(a[NUM], b[NUM])
	return BigInt.cmp(BigInt.mul(a[NUM], b[DEN]), BigInt.mul(b[NUM], a[DEN]))


static func eq(a: Array, b: Array) -> bool:
	return BigInt.eq(a[NUM], b[NUM]) and BigInt.eq(a[DEN], b[DEN])


static func min_val(a: Array, b: Array) -> Array:
	return b if cmp(b, a) < 0 else a


static func max_val(a: Array, b: Array) -> Array:
	return b if cmp(b, a) > 0 else a


static func floor_big(f: Array) -> PackedInt64Array:
	return BigInt.floor_div(f[NUM], f[DEN])


static func floor_int(f: Array) -> int:
	return BigInt.to_int(floor_big(f))


static func ceil_int(f: Array) -> int:
	return BigInt.to_int(BigInt.ceil_div(f[NUM], f[DEN]))


## 回傳 [whole_bigint, rem_bigfrac]，使 f == whole + rem 且 0 <= rem < 1。
static func divmod_big(f: Array) -> Array:
	var dm: Array = BigInt.divmod_floor(f[NUM], f[DEN])
	var whole: PackedInt64Array = dm[0]
	var rem_n: PackedInt64Array = dm[1]
	if BigInt.is_zero(rem_n):
		return [whole, zero()]
	return [whole, [rem_n, f[DEN]]]
