extends RefCounted
## 任意精度整數 BigInt（純 64-bit int 實作，零浮點）。
##
## 為什麼需要：五段價格曲線的梯形積分在 Python 以無限精度整數累加；中間分母（多段分母連乘）
## 實測可超過 128 位元，無法放入 Int128Math 的固定 6 limb。本類別以變長 limb 精確計算。
##
## 表示法：PackedInt64Array，索引 0 為正負號（-1 / 0 / 1），其後為低位在前的 30 位元 limb，
## 且無高位多餘的 0 limb。零值恆為 [0]。
## 除法採「移位相減」，迭代次數 = 商的位元數 + 1，因此商很小（例如換算成 int64 金額）時很快。
## 所有除法與取整與 Python 的 // 一致（向負無窮取整）。

const Int128Math = preload("res://core/num/int128_math.gd")

const LIMB_BITS: int = 30
const LIMB_MASK: int = (1 << 30) - 1
const LIMB_BASE: int = 1 << 30
## 十進位輸出時每次除以的 10 的次方（10^9 < 2^30，單 limb 除法不溢位）。
const DECIMAL_CHUNK: int = 1000000000
const DECIMAL_CHUNK_DIGITS: int = 9
const DECIMAL_BASE: int = 10
const ASCII_ZERO: int = 48
## 兩個「至多 2 limb（60 位元）」的無號數可直接以原生整數除法。
const NATIVE_DIV_MAX_LIMBS: int = 2
const SIGN_INDEX: int = 0
const FIRST_LIMB_INDEX: int = 1
const INT64_TOP_LIMB_INDEX: int = 2
const INT64_TOP_LIMB_MAX: int = 7
const INT64_MIN_TOP_LIMB: int = 8
const INT64_LIMB_COUNT: int = 3


# ---------------------------------------------------------------- 建構與基本查詢

static func zero() -> PackedInt64Array:
	return PackedInt64Array([0])


static func _make(sign_value: int, mag: PackedInt64Array) -> PackedInt64Array:
	var n: int = mag.size()
	while n > 0 and mag[n - 1] == 0:
		n -= 1
	if n == 0:
		return PackedInt64Array([0])
	var r: PackedInt64Array = PackedInt64Array()
	r.resize(n + 1)
	r[SIGN_INDEX] = sign_value
	for i in range(n):
		r[i + FIRST_LIMB_INDEX] = mag[i]
	return r


static func _mag(x: PackedInt64Array) -> PackedInt64Array:
	return x.slice(FIRST_LIMB_INDEX)


static func _small_to_int(x: PackedInt64Array) -> int:
	var s: int = x[SIGN_INDEX]
	if s == 0:
		return 0
	var mag: int = x[FIRST_LIMB_INDEX]
	if x.size() == 3:
		mag |= (x[2] << LIMB_BITS)
	return mag if s > 0 else -mag


static func from_int(v: int) -> PackedInt64Array:
	if v == 0:
		return zero()
	if v == Int128Math.INT64_MIN:
		return PackedInt64Array([-1, 0, 0, INT64_MIN_TOP_LIMB])
	var s: int = 1 if v > 0 else -1
	var a: int = absi(v)
	if a < LIMB_BASE:
		return PackedInt64Array([s, a])
	var l0: int = a & LIMB_MASK
	var rest: int = a >> LIMB_BITS
	if rest < LIMB_BASE:
		return PackedInt64Array([s, l0, rest])
	return PackedInt64Array([s, l0, rest & LIMB_MASK, rest >> LIMB_BITS])


static func sign_of(x: PackedInt64Array) -> int:
	return x[SIGN_INDEX]


static func is_zero(x: PackedInt64Array) -> bool:
	return x[SIGN_INDEX] == 0


static func neg(x: PackedInt64Array) -> PackedInt64Array:
	if x[SIGN_INDEX] == 0:
		return x
	var r: PackedInt64Array = x.duplicate()
	r[SIGN_INDEX] = -x[SIGN_INDEX]
	return r


static func abs_of(x: PackedInt64Array) -> PackedInt64Array:
	if x[SIGN_INDEX] >= 0:
		return x
	return neg(x)


static func bit_length(x: PackedInt64Array) -> int:
	return _mag_bitlen(_mag(x))


# ---------------------------------------------------------------- 無號大小運算（limb 陣列，低位在前）

static func _mag_cmp(a: PackedInt64Array, b: PackedInt64Array) -> int:
	if a.size() != b.size():
		return 1 if a.size() > b.size() else -1
	var i: int = a.size() - 1
	while i >= 0:
		if a[i] != b[i]:
			return 1 if a[i] > b[i] else -1
		i -= 1
	return 0


static func _mag_add(a: PackedInt64Array, b: PackedInt64Array) -> PackedInt64Array:
	var n: int = maxi(a.size(), b.size())
	var r: PackedInt64Array = PackedInt64Array()
	r.resize(n + 1)
	var carry: int = 0
	for i in range(n):
		var s: int = carry
		if i < a.size():
			s += a[i]
		if i < b.size():
			s += b[i]
		r[i] = s & LIMB_MASK
		carry = s >> LIMB_BITS
	r[n] = carry
	return r


## 要求 a >= b。
static func _mag_sub(a: PackedInt64Array, b: PackedInt64Array) -> PackedInt64Array:
	var r: PackedInt64Array = PackedInt64Array()
	r.resize(a.size())
	var borrow: int = 0
	for i in range(a.size()):
		var s: int = a[i] - borrow
		if i < b.size():
			s -= b[i]
		if s < 0:
			s += LIMB_BASE
			borrow = 1
		else:
			borrow = 0
		r[i] = s
	return r


static func _mag_mul(a: PackedInt64Array, b: PackedInt64Array) -> PackedInt64Array:
	var r: PackedInt64Array = PackedInt64Array()
	r.resize(a.size() + b.size() + 1)
	for i in range(a.size()):
		var ai: int = a[i]
		if ai == 0:
			continue
		var carry: int = 0
		for j in range(b.size()):
			var cur: int = r[i + j] + ai * b[j] + carry
			r[i + j] = cur & LIMB_MASK
			carry = cur >> LIMB_BITS
		var k: int = i + b.size()
		while carry > 0:
			var cur2: int = r[k] + carry
			r[k] = cur2 & LIMB_MASK
			carry = cur2 >> LIMB_BITS
			k += 1
	return r


static func _mag_trim(a: PackedInt64Array) -> PackedInt64Array:
	var n: int = a.size()
	while n > 0 and a[n - 1] == 0:
		n -= 1
	if n == a.size():
		return a
	return a.slice(0, n)


static func _mag_bitlen(a: PackedInt64Array) -> int:
	var t: PackedInt64Array = _mag_trim(a)
	if t.is_empty():
		return 0
	var top: int = t[t.size() - 1]
	var bits: int = 0
	while top > 0:
		bits += 1
		top >>= 1
	return (t.size() - 1) * LIMB_BITS + bits


static func _mag_shl(a: PackedInt64Array, k: int) -> PackedInt64Array:
	var limb_shift: int = k / LIMB_BITS
	var bit_shift: int = k % LIMB_BITS
	var r: PackedInt64Array = PackedInt64Array()
	r.resize(a.size() + limb_shift + 1)
	var carry: int = 0
	for i in range(a.size()):
		var cur: int = (a[i] << bit_shift) | carry
		r[i + limb_shift] = cur & LIMB_MASK
		carry = cur >> LIMB_BITS
	r[a.size() + limb_shift] = carry
	return r


static func _mag_shr1(a: PackedInt64Array) -> PackedInt64Array:
	var r: PackedInt64Array = PackedInt64Array()
	r.resize(a.size())
	var carry: int = 0
	var i: int = a.size() - 1
	while i >= 0:
		var cur: int = a[i]
		r[i] = (cur >> 1) | (carry << (LIMB_BITS - 1))
		carry = cur & 1
		i -= 1
	return r


static func _mag_to_native(a: PackedInt64Array) -> int:
	var v: int = 0
	var i: int = a.size() - 1
	while i >= 0:
		v = (v << LIMB_BITS) | a[i]
		i -= 1
	return v


## 無號除法，回傳 [商 limbs, 餘數 limbs]；b 必須非零。
static func _mag_divmod(a: PackedInt64Array, b: PackedInt64Array) -> Array:
	var at: PackedInt64Array = _mag_trim(a)
	var bt: PackedInt64Array = _mag_trim(b)
	if _mag_cmp(at, bt) < 0:
		return [PackedInt64Array(), at]
	if at.size() <= NATIVE_DIV_MAX_LIMBS and bt.size() <= NATIVE_DIV_MAX_LIMBS:
		var av: int = _mag_to_native(at)
		var bv: int = _mag_to_native(bt)
		return [_mag_of_native(av / bv), _mag_of_native(av % bv)]
	if bt.size() == 1:
		var bv_sl: int = bt[0]
		var q_sl: PackedInt64Array = PackedInt64Array()
		q_sl.resize(at.size())
		var rem_sl: int = 0
		var j: int = at.size() - 1
		while j >= 0:
			var cur: int = (rem_sl << LIMB_BITS) | at[j]
			q_sl[j] = cur / bv_sl
			rem_sl = cur % bv_sl
			j -= 1
		return [_mag_trim(q_sl), PackedInt64Array([rem_sl]) if rem_sl > 0 else PackedInt64Array()]
	var shift: int = _mag_bitlen(at) - _mag_bitlen(bt)
	var d: PackedInt64Array = _mag_shl(bt, shift)
	var q: PackedInt64Array = PackedInt64Array()
	q.resize(shift / LIMB_BITS + 1)
	var rem: PackedInt64Array = at
	var i: int = shift
	while i >= 0:
		if _mag_cmp(_mag_trim(rem), _mag_trim(d)) >= 0:
			rem = _mag_trim(_mag_sub(rem, d))
			q[i / LIMB_BITS] = q[i / LIMB_BITS] | (1 << (i % LIMB_BITS))
		if i > 0:
			d = _mag_shr1(d)
		i -= 1
	return [_mag_trim(q), _mag_trim(rem)]


static func _mag_of_native(v: int) -> PackedInt64Array:
	var r: PackedInt64Array = PackedInt64Array()
	var a: int = v
	while a > 0:
		r.append(a & LIMB_MASK)
		a >>= LIMB_BITS
	return r


# ---------------------------------------------------------------- 有號運算

static func add(x: PackedInt64Array, y: PackedInt64Array) -> PackedInt64Array:
	if x[SIGN_INDEX] == 0:
		return y
	if y[SIGN_INDEX] == 0:
		return x
	if x.size() <= 3 and y.size() <= 3:
		return from_int(_small_to_int(x) + _small_to_int(y))
	var mx: PackedInt64Array = _mag(x)
	var my: PackedInt64Array = _mag(y)
	if x[SIGN_INDEX] == y[SIGN_INDEX]:
		return _make(x[SIGN_INDEX], _mag_add(mx, my))
	var c: int = _mag_cmp(mx, my)
	if c == 0:
		return zero()
	if c > 0:
		return _make(x[SIGN_INDEX], _mag_sub(mx, my))
	return _make(y[SIGN_INDEX], _mag_sub(my, mx))


static func sub(x: PackedInt64Array, y: PackedInt64Array) -> PackedInt64Array:
	return add(x, neg(y))


static func mul(x: PackedInt64Array, y: PackedInt64Array) -> PackedInt64Array:
	if x[SIGN_INDEX] == 0 or y[SIGN_INDEX] == 0:
		return zero()
	if x.size() == 2 and y.size() == 2:
		var s: int = x[SIGN_INDEX] * y[SIGN_INDEX]
		var p: int = x[FIRST_LIMB_INDEX] * y[FIRST_LIMB_INDEX]
		if p < LIMB_BASE:
			return PackedInt64Array([s, p])
		return PackedInt64Array([s, p & LIMB_MASK, p >> LIMB_BITS])
	return _make(x[SIGN_INDEX] * y[SIGN_INDEX], _mag_mul(_mag(x), _mag(y)))


## 連乘多個 int64（以 Array 傳入）。
static func mul_ints(values: Array) -> PackedInt64Array:
	var acc: PackedInt64Array = from_int(1)
	for v in values:
		acc = mul(acc, from_int(v))
	return acc


static func cmp(x: PackedInt64Array, y: PackedInt64Array) -> int:
	var sx: int = x[SIGN_INDEX]
	var sy: int = y[SIGN_INDEX]
	if sx != sy:
		return 1 if sx > sy else -1
	if sx == 0:
		return 0
	if x.size() != y.size():
		return sx if x.size() > y.size() else -sx
	var i: int = x.size() - 1
	while i >= FIRST_LIMB_INDEX:
		if x[i] != y[i]:
			return sx if x[i] > y[i] else -sx
		i -= 1
	return 0


static func eq(x: PackedInt64Array, y: PackedInt64Array) -> bool:
	return cmp(x, y) == 0


## 與 Python divmod 相同：回傳 [商（向負無窮取整）, 餘數（與除數同號）]；除數為 0 設 ZeroDivisionError。
static func divmod_floor(x: PackedInt64Array, y: PackedInt64Array) -> Array:
	if y[SIGN_INDEX] == 0:
		Int128Math._fail(Int128Math.ERR_ZERO_DIV)
		return [zero(), zero()]
	if x[SIGN_INDEX] == 0:
		return [zero(), zero()]
	if x.size() <= 3 and y.size() <= 3:
		var xv: int = _small_to_int(x)
		var yv: int = _small_to_int(y)
		var q_s: int = xv / yv
		var r_s: int = xv % yv
		if r_s != 0 and ((r_s < 0) != (yv < 0)):
			q_s -= 1
			r_s += yv
		return [from_int(q_s), from_int(r_s)]
	var res: Array = _mag_divmod(_mag(x), _mag(y))
	var qm: PackedInt64Array = res[0]
	var rm: PackedInt64Array = res[1]
	var rem_zero: bool = _mag_trim(rm).is_empty()
	if x[SIGN_INDEX] == y[SIGN_INDEX]:
		return [_make(1, qm), _make(y[SIGN_INDEX], rm)]
	if rem_zero:
		return [_make(-1, qm), zero()]
	var q_plus: PackedInt64Array = _mag_add(qm, PackedInt64Array([1]))
	var r_mag: PackedInt64Array = _mag_sub(_mag(y), rm)
	return [_make(-1, q_plus), _make(y[SIGN_INDEX], r_mag)]


static func floor_div(x: PackedInt64Array, y: PackedInt64Array) -> PackedInt64Array:
	return divmod_floor(x, y)[0]


static func ceil_div(x: PackedInt64Array, y: PackedInt64Array) -> PackedInt64Array:
	return neg(divmod_floor(neg(x), y)[0])


## 最大公因數（恆非負）。
static func gcd(x: PackedInt64Array, y: PackedInt64Array) -> PackedInt64Array:
	if x.size() <= 3 and y.size() <= 3:
		var a_i: int = absi(_small_to_int(x))
		var b_i: int = absi(_small_to_int(y))
		while b_i != 0:
			var t: int = a_i % b_i
			a_i = b_i
			b_i = t
		return from_int(a_i)
	var a: PackedInt64Array = abs_of(x)
	var b: PackedInt64Array = abs_of(y)
	while not is_zero(b):
		var r: PackedInt64Array = divmod_floor(a, b)[1]
		a = b
		b = r
	return a


## 是否為偶數（0 視為偶數）。
static func is_even(x: PackedInt64Array) -> bool:
	if x[SIGN_INDEX] == 0:
		return true
	return (x[FIRST_LIMB_INDEX] & 1) == 0


## 回傳 2^bits（bits >= 0）。
static func shl_one(bits: int) -> PackedInt64Array:
	if bits < 0:
		Int128Math._fail("ValueError")
		return zero()
	if bits == 0:
		return from_int(1)
	return _make(1, _mag_shl(PackedInt64Array([1]), bits))


## 非負整數次方 base^exp（exp >= 0）。
static func pow_int(base: PackedInt64Array, exp: int) -> PackedInt64Array:
	if exp < 0:
		Int128Math._fail("ValueError")
		return zero()
	if exp == 0:
		return from_int(1)
	if exp == 1:
		return base
	if is_zero(base):
		return zero()
	var result: PackedInt64Array = from_int(1)
	var cur: PackedInt64Array = base
	var e: int = exp
	while e > 0:
		if (e & 1) != 0:
			result = mul(result, cur)
		e >>= 1
		if e > 0:
			cur = mul(cur, cur)
	return result


## 純整數牛頓法向下取整開 q 次方根：回傳最大整數 r 使 r^q <= n（要求 n >= 0、q >= 1）。
static func nth_root_floor(n: PackedInt64Array, q: int) -> PackedInt64Array:
	if sign_of(n) < 0 or q < 1:
		Int128Math._fail("ValueError")
		return zero()
	if is_zero(n) or q == 1:
		return n
	var one_b: PackedInt64Array = from_int(1)
	if eq(n, one_b):
		return n
	var bits: int = bit_length(n)
	var x: PackedInt64Array = shl_one((bits + q - 1) / q)
	var q_big: PackedInt64Array = from_int(q)
	var qm1: int = q - 1
	var qm1_big: PackedInt64Array = from_int(qm1)
	while true:
		var xp: PackedInt64Array = pow_int(x, qm1)
		var x_next: PackedInt64Array = floor_div(add(mul(qm1_big, x), floor_div(n, xp)), q_big)
		if cmp(x_next, x) >= 0:
			return x
		x = x_next
	return x


## 轉回 int64；超出範圍設定 OverflowError 並回傳 0。
static func to_int(x: PackedInt64Array) -> int:
	if x[SIGN_INDEX] == 0:
		return 0
	var m: PackedInt64Array = _mag(x)
	if m.size() > INT64_LIMB_COUNT:
		return Int128Math._fail(Int128Math.ERR_OVERFLOW)
	var l0: int = m[0]
	var l1: int = m[1] if m.size() > 1 else 0
	var l2: int = m[INT64_TOP_LIMB_INDEX] if m.size() > INT64_TOP_LIMB_INDEX else 0
	if l2 > INT64_MIN_TOP_LIMB or (l2 == INT64_MIN_TOP_LIMB and (l1 != 0 or l0 != 0 or x[SIGN_INDEX] > 0)):
		return Int128Math._fail(Int128Math.ERR_OVERFLOW)
	if l2 == INT64_MIN_TOP_LIMB:
		return Int128Math.INT64_MIN
	var v: int = l0 | (l1 << LIMB_BITS) | (l2 << (2 * LIMB_BITS))
	return v if x[SIGN_INDEX] > 0 else -v


## 十進位字串（含負號），供黃金檔比對與除錯。
static func to_text(x: PackedInt64Array) -> String:
	if x[SIGN_INDEX] == 0:
		return "0"
	var m: PackedInt64Array = _mag_trim(_mag(x))
	var chunks: PackedStringArray = PackedStringArray()
	while not m.is_empty():
		var rem: int = 0
		var i: int = m.size() - 1
		while i >= 0:
			var cur: int = (rem << LIMB_BITS) | m[i]
			m[i] = cur / DECIMAL_CHUNK
			rem = cur % DECIMAL_CHUNK
			i -= 1
		m = _mag_trim(m)
		chunks.append(str(rem).pad_zeros(DECIMAL_CHUNK_DIGITS) if not m.is_empty() else str(rem))
	var out: String = "-" if x[SIGN_INDEX] < 0 else ""
	var k: int = chunks.size() - 1
	while k >= 0:
		out += chunks[k]
		k -= 1
	return out


## 十進位字串轉 BigInt（只接受 [-]數字）；非法字串設 ValueError 並回傳 0。
static func from_text(text: String) -> PackedInt64Array:
	var n: int = text.length()
	var i: int = 0
	var negative: bool = false
	if n > 0 and text[0] == "-":
		negative = true
		i = 1
	if i >= n:
		Int128Math._fail("ValueError")
		return zero()
	var acc: PackedInt64Array = zero()
	var ten: PackedInt64Array = from_int(DECIMAL_BASE)
	while i < n:
		var c: int = text.unicode_at(i) - ASCII_ZERO
		if c < 0 or c >= DECIMAL_BASE:
			Int128Math._fail("ValueError")
			return zero()
		acc = add(mul(acc, ten), from_int(c))
		i += 1
	return neg(acc) if negative else acc
