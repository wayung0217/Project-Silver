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
const SMALL_BIGINT_MAX_LEN: int = 3
const NATIVE_MAG_MAX_LIMBS: int = 2
const SAFE_MUL_I31_MAX: int = 2147483647
const SINGLE_LIMB_SIZE: int = 1
const MIN_KNUTH_DIV_LIMBS: int = 2
const LEHMER_MIN_LIMBS: int = 3
const ADD_ONE_VAL: int = 1


## 唯讀 COW 常數（Godot 4 PackedInt64Array 為 copy-on-write，不可於本檔就地修改）。
static var ZERO: PackedInt64Array = PackedInt64Array([0])
static var ONE: PackedInt64Array = PackedInt64Array([1, 1])


# ---------------------------------------------------------------- 建構與基本查詢

static func zero() -> PackedInt64Array:
	return ZERO


static func is_one(x: PackedInt64Array) -> bool:
	return x.size() == 2 and x[SIGN_INDEX] == 1 and x[FIRST_LIMB_INDEX] == 1


static func _make(sign_value: int, mag: PackedInt64Array) -> PackedInt64Array:
	var n: int = mag.size()
	while n > 0 and mag[n - 1] == 0:
		n -= 1
	if n == 0:
		return ZERO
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
		return ZERO
	if v == 1:
		return ONE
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


static func _top_bitlen_i64(v: int) -> int:
	var b: int = 0
	var cur: int = v
	while cur > 0:
		b += 1
		cur >>= 1
	return b


static func _mag_shl_bits_fixed(a: PackedInt64Array, bits: int, out_len: int) -> PackedInt64Array:
	var r: PackedInt64Array = PackedInt64Array()
	r.resize(out_len)
	if bits == 0:
		for i in range(a.size()):
			r[i] = a[i]
		return r
	var carry: int = 0
	var inv: int = LIMB_BITS - bits
	for i in range(a.size()):
		var cur: int = a[i]
		r[i] = ((cur << bits) | carry) & LIMB_MASK
		carry = cur >> inv
	if a.size() < out_len:
		r[a.size()] = carry
	return r


static func _mag_shr_bits_exact(a: PackedInt64Array, n: int, bits: int) -> PackedInt64Array:
	if bits == 0:
		return a.slice(0, n)
	var r: PackedInt64Array = PackedInt64Array()
	r.resize(n)
	var inv: int = LIMB_BITS - bits
	for i in range(n):
		var hi: int = ((a[i + 1] << inv) & LIMB_MASK) if i + 1 < n else 0
		r[i] = (a[i] >> bits) | hi
	return r


static func _mag_shr_top_i64(a: PackedInt64Array, shift_bits: int) -> int:
	if shift_bits <= 0:
		return _mag_to_native(a)
	var limb_s: int = shift_bits / LIMB_BITS
	var bit_s: int = shift_bits % LIMB_BITS
	if limb_s >= a.size():
		return 0
	var out: int = 0
	var i: int = a.size() - 1
	while i >= limb_s:
		out = (out << LIMB_BITS) | a[i]
		i -= 1
	if bit_s > 0:
		out >>= bit_s
	return out


## 計算 cx * x - cy * y（要求 cx, cy in [0, LIMB_BASE) 且 cx * x >= cy * y）。
static func _mag_lincomb_sub(x: PackedInt64Array, cx: int, y: PackedInt64Array, cy: int) -> PackedInt64Array:
	var n: int = maxi(x.size(), y.size())
	var r: PackedInt64Array = PackedInt64Array()
	r.resize(n)
	var carry: int = 0
	for i in range(n):
		var xi: int = x[i] if i < x.size() else 0
		var yi: int = y[i] if i < y.size() else 0
		var cur: int = cx * xi - cy * yi + carry
		var lo: int = cur % LIMB_BASE
		var c_next: int = cur / LIMB_BASE
		if lo < 0:
			lo += LIMB_BASE
			c_next -= 1
		r[i] = lo
		carry = c_next
	while carry > 0:
		r.append(carry & LIMB_MASK)
		carry >>= LIMB_BITS
	return _mag_trim(r)


## 無號除法（Knuth Algorithm D，基數 2^30），回傳 [商 limbs, 餘數 limbs]；b 必須非零。
static func _mag_divmod(a: PackedInt64Array, b: PackedInt64Array) -> Array:
	var at: PackedInt64Array = _mag_trim(a)
	var bt: PackedInt64Array = _mag_trim(b)
	if _mag_cmp(at, bt) < 0:
		return [PackedInt64Array(), at]
	if at.size() <= NATIVE_DIV_MAX_LIMBS and bt.size() <= NATIVE_DIV_MAX_LIMBS:
		var av: int = _mag_to_native(at)
		var bv: int = _mag_to_native(bt)
		return [_mag_of_native(av / bv), _mag_of_native(av % bv)]
	var n: int = bt.size()
	if n == SINGLE_LIMB_SIZE:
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
	var m: int = at.size() - n
	var s: int = LIMB_BITS - _top_bitlen_i64(bt[n - 1])
	var v: PackedInt64Array = _mag_shl_bits_fixed(bt, s, n)
	var u: PackedInt64Array = _mag_shl_bits_fixed(at, s, m + n + 1)
	var q: PackedInt64Array = PackedInt64Array()
	q.resize(m + 1)
	var v1: int = v[n - 1]
	var v2: int = v[n - 2]
	var max_digit: int = LIMB_MASK
	var j_idx: int = m
	while j_idx >= 0:
		var u_top: int = (u[j_idx + n] << LIMB_BITS) | u[j_idx + n - 1]
		var q_hat: int = u_top / v1
		var r_hat: int = u_top % v1
		var u_j_n2: int = u[j_idx + n - 2]
		if q_hat >= LIMB_BASE:
			var over_q: int = q_hat - max_digit
			q_hat = max_digit
			r_hat += over_q * v1
		while r_hat < LIMB_BASE and q_hat * v2 > ((r_hat << LIMB_BITS) | u_j_n2):
			q_hat -= 1
			r_hat += v1
		var borrow: int = 0
		for k in range(n):
			var prod: int = q_hat * v[k] + borrow
			var sub_lo: int = prod & LIMB_MASK
			borrow = prod >> LIMB_BITS
			var diff: int = u[j_idx + k] - sub_lo
			if diff < 0:
				diff += LIMB_BASE
				borrow += 1
			u[j_idx + k] = diff
		u[j_idx + n] -= borrow
		if u[j_idx + n] < 0:
			q_hat -= 1
			var carry_add: int = 0
			for k in range(n):
				var sum_k: int = u[j_idx + k] + v[k] + carry_add
				u[j_idx + k] = sum_k & LIMB_MASK
				carry_add = sum_k >> LIMB_BITS
			u[j_idx + n] += carry_add
		q[j_idx] = q_hat
		j_idx -= 1
	return [_mag_trim(q), _mag_trim(_mag_shr_bits_exact(u, n, s))]


static func _mag_of_native(v: int) -> PackedInt64Array:
	var r: PackedInt64Array = PackedInt64Array()
	var a: int = v
	while a > 0:
		r.append(a & LIMB_MASK)
		a >>= LIMB_BITS
	return r


# ---------------------------------------------------------------- 有號運算

static func add(x: PackedInt64Array, y: PackedInt64Array) -> PackedInt64Array:
	var sx: int = x[SIGN_INDEX]
	if sx == 0:
		return y
	var sy: int = y[SIGN_INDEX]
	if sy == 0:
		return x
	var nx: int = x.size()
	var ny: int = y.size()
	if nx == 2 and ny == 2:
		var a: int = x[FIRST_LIMB_INDEX] if sx > 0 else -x[FIRST_LIMB_INDEX]
		var b: int = y[FIRST_LIMB_INDEX] if sy > 0 else -y[FIRST_LIMB_INDEX]
		var s: int = a + b
		if s == 0:
			return ZERO
		if s == 1:
			return ONE
		var sa: int = 1 if s > 0 else -1
		var mag_s: int = s if s > 0 else -s
		if mag_s < LIMB_BASE:
			return PackedInt64Array([sa, mag_s])
		return PackedInt64Array([sa, mag_s & LIMB_MASK, mag_s >> LIMB_BITS])
	if nx <= 3 and ny <= 3:
		return from_int(_small_to_int(x) + _small_to_int(y))
	var mx: PackedInt64Array = _mag(x)
	var my: PackedInt64Array = _mag(y)
	if sx == sy:
		return _make(sx, _mag_add(mx, my))
	var c: int = _mag_cmp(mx, my)
	if c == 0:
		return ZERO
	if c > 0:
		return _make(sx, _mag_sub(mx, my))
	return _make(sy, _mag_sub(my, mx))


static func sub(x: PackedInt64Array, y: PackedInt64Array) -> PackedInt64Array:
	var sy: int = y[SIGN_INDEX]
	if sy == 0:
		return x
	var sx: int = x[SIGN_INDEX]
	if sx == 0:
		var r0: PackedInt64Array = y.duplicate()
		r0[SIGN_INDEX] = -sy
		return r0
	var nx: int = x.size()
	var ny: int = y.size()
	if nx == 2 and ny == 2:
		var a: int = x[FIRST_LIMB_INDEX] if sx > 0 else -x[FIRST_LIMB_INDEX]
		var b: int = y[FIRST_LIMB_INDEX] if sy > 0 else -y[FIRST_LIMB_INDEX]
		var s: int = a - b
		if s == 0:
			return ZERO
		if s == 1:
			return ONE
		var sa: int = 1 if s > 0 else -1
		var mag_s: int = s if s > 0 else -s
		if mag_s < LIMB_BASE:
			return PackedInt64Array([sa, mag_s])
		return PackedInt64Array([sa, mag_s & LIMB_MASK, mag_s >> LIMB_BITS])
	if nx <= 3 and ny <= 3:
		return from_int(_small_to_int(x) - _small_to_int(y))
	var mx: PackedInt64Array = _mag(x)
	var my: PackedInt64Array = _mag(y)
	var nsy: int = -sy
	if sx == nsy:
		return _make(sx, _mag_add(mx, my))
	var c: int = _mag_cmp(mx, my)
	if c == 0:
		return ZERO
	if c > 0:
		return _make(sx, _mag_sub(mx, my))
	return _make(nsy, _mag_sub(my, mx))


## 精確計算兩個 int64 的乘積（免配中間陣列）。
static func mul_i64(a: int, b: int) -> PackedInt64Array:
	if a == 0 or b == 0:
		return ZERO
	if a == 1:
		return from_int(b)
	if b == 1:
		return from_int(a)
	if absi(a) <= SAFE_MUL_I31_MAX and absi(b) <= SAFE_MUL_I31_MAX:
		return from_int(a * b)
	if a == Int128Math.INT64_MIN or b == Int128Math.INT64_MIN:
		return mul(from_int(a), from_int(b))
	var s: int = 1 if (a > 0) == (b > 0) else -1
	var ua: int = absi(a)
	var ub: int = absi(b)
	var ua1_all: int = ua >> LIMB_BITS
	var ub1_all: int = ub >> LIMB_BITS
	if ua1_all < LIMB_BASE and ub1_all < LIMB_BASE:
		var ua0: int = ua & LIMB_MASK
		var ub0: int = ub & LIMB_MASK
		var p0: int = ua0 * ub0
		var l0: int = p0 & LIMB_MASK
		var p1: int = ua0 * ub1_all + ua1_all * ub0 + (p0 >> LIMB_BITS)
		var l1: int = p1 & LIMB_MASK
		var p2: int = ua1_all * ub1_all + (p1 >> LIMB_BITS)
		var l2: int = p2 & LIMB_MASK
		var l3: int = p2 >> LIMB_BITS
		if l3 > 0:
			return PackedInt64Array([s, l0, l1, l2, l3])
		if l2 > 0:
			return PackedInt64Array([s, l0, l1, l2])
		if l1 > 0:
			return PackedInt64Array([s, l0, l1])
		return PackedInt64Array([s, l0])
	return _make(s, _mag_mul(_mag_of_native(ua), _mag_of_native(ub)))


static func mul(x: PackedInt64Array, y: PackedInt64Array) -> PackedInt64Array:
	var sx: int = x[SIGN_INDEX]
	var sy: int = y[SIGN_INDEX]
	if sx == 0 or sy == 0:
		return ZERO
	var nx: int = x.size()
	var ny: int = y.size()
	if nx == 2 and x[FIRST_LIMB_INDEX] == 1:
		return y if sx > 0 else neg(y)
	if ny == 2 and y[FIRST_LIMB_INDEX] == 1:
		return x if sy > 0 else neg(x)
	if nx == 2 and ny == 2:
		var s: int = sx * sy
		var p: int = x[FIRST_LIMB_INDEX] * y[FIRST_LIMB_INDEX]
		if p < LIMB_BASE:
			return PackedInt64Array([s, p])
		return PackedInt64Array([s, p & LIMB_MASK, p >> LIMB_BITS])
	if nx <= SMALL_BIGINT_MAX_LEN and ny <= SMALL_BIGINT_MAX_LEN:
		return mul_i64(_small_to_int(x), _small_to_int(y))
	return _make(sx * sy, _mag_mul(_mag(x), _mag(y)))


## 連乘多個 int64（以 Array 傳入）。
static func mul_ints(values: Array) -> PackedInt64Array:
	var acc_i: int = ADD_ONE_VAL
	var acc_big: PackedInt64Array = PackedInt64Array()
	var using_big: bool = false
	for v in values:
		var iv: int = int(v)
		if iv == 0:
			return ZERO
		if not using_big:
			if iv >= -SAFE_MUL_I31_MAX and iv <= SAFE_MUL_I31_MAX and acc_i >= -SAFE_MUL_I31_MAX and acc_i <= SAFE_MUL_I31_MAX:
				acc_i *= iv
				continue
			acc_big = from_int(acc_i)
			using_big = true
		acc_big = mul(acc_big, from_int(iv))
	return acc_big if using_big else from_int(acc_i)


static func cmp(x: PackedInt64Array, y: PackedInt64Array) -> int:
	var sx: int = x[SIGN_INDEX]
	var sy: int = y[SIGN_INDEX]
	if sx != sy:
		return 1 if sx > sy else -1
	if sx == 0:
		return 0
	var nx: int = x.size()
	var ny: int = y.size()
	if nx != ny:
		return sx if nx > ny else -sx
	var i: int = nx - 1
	while i >= FIRST_LIMB_INDEX:
		if x[i] != y[i]:
			return sx if x[i] > y[i] else -sx
		i -= 1
	return 0


static func eq(x: PackedInt64Array, y: PackedInt64Array) -> bool:
	var nx: int = x.size()
	if nx != y.size():
		return false
	if x[SIGN_INDEX] != y[SIGN_INDEX]:
		return false
	for i in range(FIRST_LIMB_INDEX, nx):
		if x[i] != y[i]:
			return false
	return true


## 與 Python divmod 相同：回傳 [商（向負無窮取整）, 餘數（與除數同號）]；除數為 0 設 ZeroDivisionError。
static func divmod_floor(x: PackedInt64Array, y: PackedInt64Array) -> Array:
	if y[SIGN_INDEX] == 0:
		Int128Math._fail(Int128Math.ERR_ZERO_DIV)
		return [zero(), zero()]
	if x[SIGN_INDEX] == 0:
		return [zero(), zero()]
	if x.size() <= SMALL_BIGINT_MAX_LEN and y.size() <= SMALL_BIGINT_MAX_LEN:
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


static func _gcd_native_i64(a_i: int, b_i: int) -> int:
	var x: int = a_i
	var y: int = b_i
	while y != 0:
		var t: int = x % y
		x = y
		y = t
	return x


## 最大公因數（Lehmer-Euclid 混合法，恆非負）。
static func gcd(x: PackedInt64Array, y: PackedInt64Array) -> PackedInt64Array:
	if x.size() <= SMALL_BIGINT_MAX_LEN and y.size() <= SMALL_BIGINT_MAX_LEN:
		return from_int(_gcd_native_i64(absi(_small_to_int(x)), absi(_small_to_int(y))))
	var a: PackedInt64Array = _mag_trim(_mag(x))
	var b: PackedInt64Array = _mag_trim(_mag(y))
	if _mag_cmp(a, b) < 0:
		var sw: PackedInt64Array = a
		a = b
		b = sw
	while b.size() >= LEHMER_MIN_LIMBS:
		var shift: int = _mag_bitlen(a) - LIMB_BITS
		var ah: int = _mag_shr_top_i64(a, shift)
		var bh: int = _mag_shr_top_i64(b, shift)
		var u0: int = 1
		var u1: int = 0
		var v0: int = 0
		var v1: int = 1
		var even: bool = true
		while true:
			var q_min: int
			var q_max: int
			if even:
				if bh <= v0 or ah < u1:
					break
				q_min = (ah - u1) / (bh + v1)
				q_max = (ah + u0) / (bh - v0)
			else:
				if bh <= v1 or ah < u0:
					break
				q_min = (ah - u0) / (bh + v0)
				q_max = (ah + u1) / (bh - v1)
			if q_min != q_max or q_min <= 0:
				break
			var nv0: int = u0 + q_min * v0
			var nv1: int = u1 + q_min * v1
			if nv0 >= LIMB_BASE or nv1 >= LIMB_BASE:
				break
			var next_bh: int = ah - q_min * bh
			ah = bh
			bh = next_bh
			u0 = v0
			u1 = v1
			v0 = nv0
			v1 = nv1
			even = not even
		if v0 == 0:
			var rem: PackedInt64Array = _mag_divmod(a, b)[1]
			a = b
			b = rem
		else:
			var na: PackedInt64Array
			var nb: PackedInt64Array
			if even:
				na = _mag_lincomb_sub(a, u0, b, u1)
				nb = _mag_lincomb_sub(b, v1, a, v0)
			else:
				na = _mag_lincomb_sub(b, u1, a, u0)
				nb = _mag_lincomb_sub(a, v0, b, v1)
			a = na
			b = nb
		if _mag_cmp(a, b) < 0:
			var sw2: PackedInt64Array = a
			a = b
			b = sw2
	if b.is_empty():
		return _make(1, a)
	if a.size() > NATIVE_MAG_MAX_LIMBS:
		var rem_fin: PackedInt64Array = _mag_divmod(a, b)[1]
		a = b
		b = rem_fin
	if b.is_empty():
		return _make(1, a)
	return from_int(_gcd_native_i64(_mag_to_native(a), _mag_to_native(b)))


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
	var sx: int = x[SIGN_INDEX]
	if sx == 0:
		return 0
	var nx: int = x.size()
	if nx == 2:
		var l0_fast: int = x[FIRST_LIMB_INDEX]
		return l0_fast if sx > 0 else -l0_fast
	if nx > INT64_LIMB_COUNT + 1:
		return Int128Math._fail(Int128Math.ERR_OVERFLOW)
	var l0: int = x[FIRST_LIMB_INDEX]
	var l1: int = x[FIRST_LIMB_INDEX + 1] if nx > 2 else 0
	var l2: int = x[FIRST_LIMB_INDEX + INT64_TOP_LIMB_INDEX] if nx > INT64_TOP_LIMB_INDEX + 1 else 0
	if l2 > INT64_MIN_TOP_LIMB or (l2 == INT64_MIN_TOP_LIMB and (l1 != 0 or l0 != 0 or sx > 0)):
		return Int128Math._fail(Int128Math.ERR_OVERFLOW)
	if l2 == INT64_MIN_TOP_LIMB:
		return Int128Math.INT64_MIN
	var v: int = l0 | (l1 << LIMB_BITS) | (l2 << (2 * LIMB_BITS))
	return v if sx > 0 else -v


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
