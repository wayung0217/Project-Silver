extends RefCounted
## 128-bit 安全整數乘除工具（純 64-bit int 實作，零浮點）。
##
## 為什麼需要：GDScript 的 int 溢位時會悄悄繞回，且 / 與 % 對負數向零截斷，
## 與 Python 的 // 向負無窮取整不同。本檔所有函式的捨入行為與 Python 完全一致：
##   floor = n // d ；  ceil = -((-n) // d)
## 結果超出 signed int64、除數為 0 或除數為 int64 最小值時，一律設定 last_error 並回傳 0，
## 絕不悄悄繞回。呼叫端必須以 take_error() 檢查。

const INT64_MAX: int = 9223372036854775807
const INT64_MIN: int = -9223372036854775807 - 1
## 每個 limb 的位元數（30 位元：兩 limb 相乘 < 2^60，累加數次仍不溢位）。
const LIMB_BITS: int = 30
const LIMB_MASK: int = (1 << 30) - 1
## 128 位元乘積所需 limb 數（6 × 30 = 180 位元 > 126 位元）。
const LIMB_COUNT: int = 6
## 兩因子皆在此絕對值內時，乘積 < 2^62，可走原生整數快路徑。
const SMALL_FACTOR_LIMIT: int = 2147483647
## int64 最小值的絕對值 2^63 落在第 3 個 limb（索引 2）的值：2^63 = 8 << 60。
const MIN_MAG_TOP_LIMB: int = 8
## 快速 limb 除法上限（2^32 - 1）：保證 (r << 30) + num[i] < 2^62 < INT64_MAX，不溢位。
const DIVMOD_FAST_DIVISOR_MAX: int = 4294967295

const ERR_ZERO_DIV: String = "ZeroDivisionError"
const ERR_OVERFLOW: String = "OverflowError"
const ERR_UNSUPPORTED_DIVISOR: String = "OverflowError: 不支援除數為 int64 最小值"

## 最近一次錯誤（空字串代表無錯誤）。
static var last_error: String = ""


static func take_error() -> String:
	var e: String = last_error
	last_error = ""
	return e


static func clear_error() -> void:
	last_error = ""


static func _fail(kind: String) -> int:
	if last_error == "":
		last_error = kind
	return 0


# ---------------------------------------------------------------- 基本整數除法

static func div_floor(n: int, d: int) -> int:
	if d == 0:
		return _fail(ERR_ZERO_DIV)
	if n == INT64_MIN and d == -1:
		return _fail(ERR_OVERFLOW)
	var q: int = n / d
	if n % d != 0 and ((n < 0) != (d < 0)):
		q -= 1
	return q


static func div_ceil(n: int, d: int) -> int:
	if d == 0:
		return _fail(ERR_ZERO_DIV)
	if n == INT64_MIN and d == -1:
		return _fail(ERR_OVERFLOW)
	var q: int = n / d
	if n % d != 0 and ((n < 0) == (d < 0)):
		q += 1
	return q


# ---------------------------------------------------------------- limb 工具（無號大小）

static func _new_mag() -> PackedInt64Array:
	var m: PackedInt64Array = PackedInt64Array()
	m.resize(LIMB_COUNT)
	return m


static func _mag_of(x: int) -> PackedInt64Array:
	var m: PackedInt64Array = _new_mag()
	if x == INT64_MIN:
		m[2] = MIN_MAG_TOP_LIMB
		return m
	var v: int = absi(x)
	m[0] = v & LIMB_MASK
	m[1] = (v >> LIMB_BITS) & LIMB_MASK
	m[2] = (v >> (2 * LIMB_BITS)) & LIMB_MASK
	return m


static func _mag_is_zero(m: PackedInt64Array) -> bool:
	for i in range(LIMB_COUNT):
		if m[i] != 0:
			return false
	return true


static func _mag_cmp(a: PackedInt64Array, b: PackedInt64Array) -> int:
	for i in range(LIMB_COUNT - 1, -1, -1):
		if a[i] != b[i]:
			return -1 if a[i] < b[i] else 1
	return 0


static func _mag_add(a: PackedInt64Array, b: PackedInt64Array) -> PackedInt64Array:
	var r: PackedInt64Array = _new_mag()
	var carry: int = 0
	for i in range(LIMB_COUNT):
		var s: int = a[i] + b[i] + carry
		r[i] = s & LIMB_MASK
		carry = s >> LIMB_BITS
	return r


# 要求 a >= b。
static func _mag_sub(a: PackedInt64Array, b: PackedInt64Array) -> PackedInt64Array:
	var r: PackedInt64Array = _new_mag()
	var borrow: int = 0
	for i in range(LIMB_COUNT):
		var s: int = a[i] - b[i] - borrow
		if s < 0:
			s += LIMB_MASK + 1
			borrow = 1
		else:
			borrow = 0
		r[i] = s
	return r


static func _mag_mul(a: PackedInt64Array, b: PackedInt64Array) -> PackedInt64Array:
	var t: PackedInt64Array = _new_mag()
	for i in range(3):
		for j in range(3):
			t[i + j] += a[i] * b[j]
	var carry: int = 0
	for k in range(LIMB_COUNT):
		var s: int = t[k] + carry
		t[k] = s & LIMB_MASK
		carry = s >> LIMB_BITS
	return t


static func _mag_inc(a: PackedInt64Array) -> PackedInt64Array:
	var one: PackedInt64Array = _new_mag()
	one[0] = 1
	return _mag_add(a, one)


static func _mag_top_bit(m: PackedInt64Array) -> int:
	for i in range(LIMB_COUNT - 1, -1, -1):
		if m[i] != 0:
			var b: int = 0
			var v: int = m[i]
			while v > 0:
				b += 1
				v >>= 1
			return i * LIMB_BITS + b - 1
	return -1


# 無號大小 ÷ int64 正除數（1..INT64_MAX）；回傳 [商 limbs, 餘數 int]。
static func _mag_divmod(num: PackedInt64Array, d: int) -> Array:
	var q: PackedInt64Array = _new_mag()
	var r: int = 0
	if d <= DIVMOD_FAST_DIVISOR_MAX:
		for i in range(LIMB_COUNT - 1, -1, -1):
			var cur: int = (r << LIMB_BITS) + num[i]
			q[i] = cur / d
			r = cur % d
		return [q, r]
	var top: int = _mag_top_bit(num)
	for bit in range(top, -1, -1):
		var limb: int = bit / LIMB_BITS
		var off: int = bit % LIMB_BITS
		var b: int = (num[limb] >> off) & 1
		if r >= d - r - b:
			r = r - (d - r - b)
			q[limb] = q[limb] | (1 << off)
		else:
			r = 2 * r + b
	return [q, r]


# 大小 + 正負號轉 int64；超出範圍設定錯誤。
static func _mag_to_int(m: PackedInt64Array, negative: bool) -> int:
	if m[3] != 0 or m[4] != 0 or m[5] != 0:
		return _fail(ERR_OVERFLOW)
	if m[2] >= MIN_MAG_TOP_LIMB:
		if m[2] == MIN_MAG_TOP_LIMB and m[0] == 0 and m[1] == 0 and negative:
			return INT64_MIN
		return _fail(ERR_OVERFLOW)
	var v: int = m[0] | (m[1] << LIMB_BITS) | (m[2] << LIMB_BITS * 2)
	return -v if negative else v


# ---------------------------------------------------------------- 128-bit 有號值：[負號 bool, 大小 limbs]

static func mul_i64(a: int, b: int) -> Array:
	if a == 0 or b == 0:
		return [false, _new_mag()]
	return [(a < 0) != (b < 0), _mag_mul(_mag_of(a), _mag_of(b))]


static func _fits_i64_prod(x: int, y: int) -> bool:
	if x == 0 or y == 0:
		return true
	if x == INT64_MIN or y == INT64_MIN:
		return false
	var ax: int = absi(x)
	var ay: int = absi(y)
	if ax <= SMALL_FACTOR_LIMIT and ay <= SMALL_FACTOR_LIMIT:
		return true
	return ax <= INT64_MAX / ay


## 128-bit 精確比較 a*b 與 c*d：回傳 -1 / 0 / 1；若兩乘積皆落入 int64 則零配置直比。
static func cmp_mul_i64(a: int, b: int, c: int, d: int) -> int:
	if _fits_i64_prod(a, b) and _fits_i64_prod(c, d):
		var lhs: int = a * b
		var rhs: int = c * d
		if lhs == rhs:
			return 0
		return -1 if lhs < rhs else 1
	return signed_cmp(mul_i64(a, b), mul_i64(c, d))


static func signed_add(x: Array, y: Array) -> Array:
	var xm: PackedInt64Array = x[1]
	var ym: PackedInt64Array = y[1]
	if x[0] == y[0]:
		return [x[0], _mag_add(xm, ym)]
	var c: int = _mag_cmp(xm, ym)
	if c == 0:
		return [false, _new_mag()]
	if c > 0:
		return [x[0], _mag_sub(xm, ym)]
	return [y[0], _mag_sub(ym, xm)]


static func signed_negate(x: Array) -> Array:
	if _mag_is_zero(x[1]):
		return x
	return [not x[0], x[1]]


static func signed_cmp(x: Array, y: Array) -> int:
	var xz: bool = _mag_is_zero(x[1])
	var yz: bool = _mag_is_zero(y[1])
	var xn: bool = x[0] and not xz
	var yn: bool = y[0] and not yz
	if xn != yn:
		return -1 if xn else 1
	var c: int = _mag_cmp(x[1], y[1])
	return -c if xn else c


static func signed_is_zero(x: Array) -> bool:
	return _mag_is_zero(x[1])


## 128-bit 大小 ÷ int64 正除數，回傳 [商 limbs, 餘數]。
static func mag_divmod_small(m: PackedInt64Array, d: int) -> Array:
	return _mag_divmod(m, d)


static func signed_to_int(x: Array) -> int:
	return _mag_to_int(x[1], x[0])


# ---------------------------------------------------------------- 乘除

## ceil_mode=false 為 floor（同 Python (a*b)//c），true 為 ceil（同 -((-a*b)//c））。
## 正數免溢位平方上限 floor(sqrt(INT64_MAX))：3037000499^2 < INT64_MAX。
const SAFE_SQ_FACTOR_LIMIT: int = 3037000499


static func mul_div(a: int, b: int, c: int, ceil_mode: bool) -> int:
	if c == 0:
		return _fail(ERR_ZERO_DIV)
	if a == 0 or b == 0:
		return 0
	if a >= 0 and b >= 0 and c > 0:
		if (a <= SAFE_SQ_FACTOR_LIMIT and b <= SAFE_SQ_FACTOR_LIMIT) or a <= INT64_MAX / b:
			var pf: int = a * b
			var qf: int = pf / c
			if ceil_mode and pf % c != 0:
				qf += 1
			return qf
	elif c == INT64_MIN:
		return _fail(ERR_UNSUPPORTED_DIVISOR)
	elif a != INT64_MIN and b != INT64_MIN:
		var aa: int = absi(a)
		var bb: int = absi(b)
		if (aa <= SAFE_SQ_FACTOR_LIMIT and bb <= SAFE_SQ_FACTOR_LIMIT) or aa <= INT64_MAX / bb:
			var p: int = a * b
			if p >= 0 and c > 0:
				var q_fast: int = p / c
				if ceil_mode and p % c != 0:
					q_fast += 1
				return q_fast
			return div_ceil(p, c) if ceil_mode else div_floor(p, c)
	if c == INT64_MIN:
		return _fail(ERR_UNSUPPORTED_DIVISOR)
	var negative: bool = ((a < 0) != (b < 0)) != (c < 0)
	var prod: PackedInt64Array = _mag_mul(_mag_of(a), _mag_of(b))
	var res: Array = _mag_divmod(prod, absi(c))
	var q: PackedInt64Array = res[0]
	var nonzero_rem: bool = res[1] != 0
	if nonzero_rem:
		if negative and not ceil_mode:
			q = _mag_inc(q)
		elif (not negative) and ceil_mode:
			q = _mag_inc(q)
	return _mag_to_int(q, negative)


static func mul_div_floor(a: int, b: int, c: int) -> int:
	return mul_div(a, b, c, false)


static func mul_div_ceil(a: int, b: int, c: int) -> int:
	return mul_div(a, b, c, true)


## 最大公因數（結果恆正；兩者皆為 int64 最小值時設定溢位錯誤）。
static func gcd(a: int, b: int) -> int:
	if a == INT64_MIN and b == INT64_MIN:
		return _fail(ERR_OVERFLOW)
	var x: int = a
	var y: int = b
	while y != 0:
		var t: int = x % y
		x = y
		y = t
	if x == INT64_MIN:
		return _fail(ERR_OVERFLOW)
	return absi(x)
