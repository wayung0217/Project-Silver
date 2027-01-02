extends RefCounted
## 精確有理數 IntFrac：以 PackedInt64Array [分子, 分母] 表示（非 Vector2i，因其僅 32-bit）。
##
## 不變式：分母恆為正、分子分母互質（已約分）。加減乘除與比較皆以 128-bit 中間值計算；
## 約分後仍超出 int64 時設定 Int128Math.last_error（OverflowError），絕不悄悄繞回。
## 失敗時回傳空陣列。

const Int128Math = preload("res://core/num/int128_math.gd")

const ERR_ZERO_DIV: String = "ZeroDivisionError"
const ERR_OVERFLOW: String = "OverflowError"
## 加減法安全因子上限 (2^30 - 1)：任兩項相乘 < 2^60，相加 < 2^61 < INT64_MAX。
const SMALL_ADD_LIMIT: int = 1073741823


static var ZERO: PackedInt64Array = PackedInt64Array([0, 1])
static var ONE: PackedInt64Array = PackedInt64Array([1, 1])
static var EMPTY: PackedInt64Array = PackedInt64Array()


static func _empty() -> PackedInt64Array:
	return EMPTY


static func is_valid(f: PackedInt64Array) -> bool:
	return f.size() == 2


static func from_int(n: int) -> PackedInt64Array:
	if n == 0:
		return ZERO
	if n == 1:
		return ONE
	return PackedInt64Array([n, 1])


static func zero() -> PackedInt64Array:
	return ZERO


static func one() -> PackedInt64Array:
	return ONE


## 由分子分母建立並約分；分母為 0 或約分後超出 int64 時失敗。
static func make(n: int, d: int) -> PackedInt64Array:
	if d == 0:
		Int128Math._fail(ERR_ZERO_DIV)
		return _empty()
	if n == d:
		return one()
	if n == 0:
		return zero()
	var g: int = Int128Math.gcd(n, d)
	if Int128Math.last_error != "":
		return _empty()
	var nn: int = n / g
	var dd: int = d / g
	if dd < 0:
		if nn == Int128Math.INT64_MIN or dd == Int128Math.INT64_MIN:
			Int128Math._fail(ERR_OVERFLOW)
			return _empty()
		nn = -nn
		dd = -dd
	return PackedInt64Array([nn, dd])


static func _from_big(num: Array, den_mag: PackedInt64Array) -> PackedInt64Array:
	var n: int = Int128Math.signed_to_int(num)
	var d: int = Int128Math.signed_to_int([false, den_mag])
	if Int128Math.last_error != "":
		return _empty()
	return PackedInt64Array([n, d])


static func _fits_i64_prod(x: int, y: int) -> bool:
	if x == 0 or y == 0:
		return true
	if x == Int128Math.INT64_MIN or y == Int128Math.INT64_MIN:
		return false
	var ax: int = absi(x)
	var ay: int = absi(y)
	if ax <= Int128Math.SMALL_FACTOR_LIMIT and ay <= Int128Math.SMALL_FACTOR_LIMIT:
		return true
	return ax <= Int128Math.INT64_MAX / ay


static func _add_impl(x: PackedInt64Array, y: PackedInt64Array, negate_y: bool) -> PackedInt64Array:
	var a: int = x[0]
	var b: int = x[1]
	var c: int = y[0]
	var d: int = y[1]
	if b == d and a != Int128Math.INT64_MIN and c != Int128Math.INT64_MIN and absi(a) <= SMALL_ADD_LIMIT and absi(c) <= SMALL_ADD_LIMIT:
		var sn_same: int = (a - c) if negate_y else (a + c)
		if sn_same == 0:
			return zero()
		return make(sn_same, b)
	var g: int = Int128Math.gcd(b, d)
	var bp: int = b / g
	var dp: int = d / g
	if a != Int128Math.INT64_MIN and c != Int128Math.INT64_MIN and absi(a) <= SMALL_ADD_LIMIT and absi(c) <= SMALL_ADD_LIMIT and dp <= SMALL_ADD_LIMIT and bp <= SMALL_ADD_LIMIT and b <= SMALL_ADD_LIMIT:
		var sn_fast: int = (a * dp - c * bp) if negate_y else (a * dp + c * bp)
		if sn_fast == 0:
			return zero()
		var lcm_i: int = b * dp
		if g == 1:
			return PackedInt64Array([sn_fast, lcm_i])
		var g2_i: int = Int128Math.gcd(g, sn_fast % g)
		return PackedInt64Array([sn_fast / g2_i, lcm_i / g2_i])
	var t1: Array = Int128Math.mul_i64(a, dp)
	var t2: Array = Int128Math.mul_i64(c, bp)
	if negate_y:
		t2 = Int128Math.signed_negate(t2)
	var num: Array = Int128Math.signed_add(t1, t2)
	if Int128Math.signed_is_zero(num):
		return zero()
	var lcm: Array = Int128Math.mul_i64(b, dp)
	var rem: int = Int128Math.mag_divmod_small(num[1], g)[1]
	var g2: int = Int128Math.gcd(g, rem)
	var nq: PackedInt64Array = Int128Math.mag_divmod_small(num[1], g2)[0]
	var dq: PackedInt64Array = Int128Math.mag_divmod_small(lcm[1], g2)[0]
	return _from_big([num[0], nq], dq)


static func add(x: PackedInt64Array, y: PackedInt64Array) -> PackedInt64Array:
	return _add_impl(x, y, false)


static func sub(x: PackedInt64Array, y: PackedInt64Array) -> PackedInt64Array:
	return _add_impl(x, y, true)


static func mul(x: PackedInt64Array, y: PackedInt64Array) -> PackedInt64Array:
	if x[0] == 0 or y[0] == 0:
		return zero()
	var g1: int = Int128Math.gcd(x[0], y[1])
	var g2: int = Int128Math.gcd(y[0], x[1])
	var xn: int = x[0] / g1
	var yd: int = y[1] / g1
	var yn: int = y[0] / g2
	var xd: int = x[1] / g2
	if _fits_i64_prod(xn, yn) and _fits_i64_prod(xd, yd):
		return PackedInt64Array([xn * yn, xd * yd])
	var num: Array = Int128Math.mul_i64(xn, yn)
	var den: Array = Int128Math.mul_i64(xd, yd)
	return _from_big(num, den[1])


static func div(x: PackedInt64Array, y: PackedInt64Array) -> PackedInt64Array:
	if y[0] == 0:
		Int128Math._fail(ERR_ZERO_DIV)
		return _empty()
	if x[0] == 0:
		return zero()
	if x[0] == y[0]:
		return make(y[1], x[1])
	# x/y = (x0*y1)/(x1*y0)，先交叉約分；分母可能帶負號（y0 < 0）或為 2^63（y0 為 int64 最小值）。
	var g1: int = Int128Math.gcd(x[0], y[0])
	var g2: int = Int128Math.gcd(x[1], y[1])
	var xn: int = x[0] / g1
	var yn: int = y[0] / g1
	var xd: int = x[1] / g2
	var yd: int = y[1] / g2
	if _fits_i64_prod(xn, yd) and _fits_i64_prod(xd, yn):
		var nr: int = xn * yd
		var dr: int = xd * yn
		if dr < 0:
			nr = -nr
			dr = -dr
		return PackedInt64Array([nr, dr])
	var num: Array = Int128Math.mul_i64(xn, yd)
	var den: Array = Int128Math.mul_i64(xd, yn)
	var negative: bool = num[0] != den[0]
	return _from_big([negative, num[1]], den[1])


static func neg(x: PackedInt64Array) -> PackedInt64Array:
	if x[0] == Int128Math.INT64_MIN:
		Int128Math._fail(ERR_OVERFLOW)
		return _empty()
	return PackedInt64Array([-x[0], x[1]])


## 回傳 -1 / 0 / 1。
static func cmp(x: PackedInt64Array, y: PackedInt64Array) -> int:
	return Int128Math.cmp_mul_i64(x[0], y[1], y[0], x[1])


static func eq(x: PackedInt64Array, y: PackedInt64Array) -> bool:
	return x[0] == y[0] and x[1] == y[1]


static func sign(x: PackedInt64Array) -> int:
	return signi(x[0])


static func floor_int(x: PackedInt64Array) -> int:
	return Int128Math.div_floor(x[0], x[1])


static func ceil_int(x: PackedInt64Array) -> int:
	return Int128Math.div_ceil(x[0], x[1])
