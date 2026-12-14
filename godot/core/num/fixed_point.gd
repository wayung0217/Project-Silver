extends RefCounted
## 定點數工具（純 int raw 值 + 靜態函式；對齊 Python fixed_point.py）。
##
## 命名規定：金額 raw 一律 *_money_raw，數量 raw 一律 *_qty_raw，避免混用。
## 倍率由 data/economy_rules.json 的 precision 載入（money_scale、qty_scale），不在業務公式硬編碼。
## 失敗時設定 Int128Math.last_error 並回傳 0（或空陣列）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const StrictJson = preload("res://core/io/strict_json.gd")

## 向城市有利的捨入：收款向上、付款向下（economy_v7.md §4.3）。
enum MoneyRounding { CITY_RECEIVES, CITY_PAYS }

const ERR_VALUE: String = "ValueError"
const ERR_OVERFLOW: String = "OverflowError"
const DECIMAL_BASE: int = 10
const ASCII_ZERO: int = 48
## 十進位字串小數位上限（10^18 為 int64 內最大的 10 的次方）。
const MAX_DECIMAL_PLACES: int = 18
const PRECISION_FILE: String = "economy_rules.json"
const KEY_PRECISION: String = "precision"
const KEY_MONEY_SCALE: String = "money_scale"
const KEY_QTY_SCALE: String = "qty_scale"


static func _fail(kind: String) -> int:
	return Int128Math._fail(kind)


static func rounding_from_text(text: String) -> int:
	return MoneyRounding.CITY_RECEIVES if text == "ceil" else MoneyRounding.CITY_PAYS


# ---------------------------------------------------------------- 精度載入

## 讀取並校驗 precision；回傳 {ok, money_scale, qty_scale, error}。
static func load_precision() -> Dictionary:
	var path: String = RepoPaths.data_path(PRECISION_FILE)
	if path == "":
		return {"ok": false, "error": "找不到 %s" % PRECISION_FILE}
	var r: Dictionary = StrictJson.parse(FileAccess.get_file_as_string(path))
	if not r["ok"]:
		return {"ok": false, "error": r["error"]}
	var rules: Dictionary = r["value"]
	if not rules.has(KEY_PRECISION):
		return {"ok": false, "error": "缺少 precision"}
	return validate_precision(rules[KEY_PRECISION])


static func validate_precision(p: Variant) -> Dictionary:
	if not (p is Dictionary):
		return {"ok": false, "error": "precision 必須是物件"}
	for k in [KEY_MONEY_SCALE, KEY_QTY_SCALE]:
		if not p.has(k):
			return {"ok": false, "error": "precision 缺少 %s" % k}
		if typeof(p[k]) != TYPE_INT:
			return {"ok": false, "error": "precision.%s 必須是整數" % k}
		if p[k] < 1:
			return {"ok": false, "error": "precision.%s 必須 >= 1" % k}
	return {"ok": true, "money_scale": p[KEY_MONEY_SCALE], "qty_scale": p[KEY_QTY_SCALE], "error": ""}


# ---------------------------------------------------------------- 捨入換算

## raw = round(num / den × scale)；對應 Money.from_fraction / Quantity.from_fraction_*。
static func scaled_from_fraction(num: int, den: int, scale: int, ceil_mode: bool) -> int:
	if scale < 1:
		return _fail(ERR_VALUE)
	return Int128Math.mul_div(num, scale, den, ceil_mode)


static func money_from_fraction(num: int, den: int, money_scale: int, rounding: int) -> int:
	return scaled_from_fraction(num, den, money_scale, rounding == MoneyRounding.CITY_RECEIVES)


static func money_apply_rate(base_money_raw: int, rate_num: int, rate_den: int, rounding: int) -> int:
	return Int128Math.mul_div(base_money_raw, rate_num, rate_den, rounding == MoneyRounding.CITY_RECEIVES)


static func qty_from_fraction_floor(num: int, den: int, qty_scale: int) -> int:
	return scaled_from_fraction(num, den, qty_scale, false)


static func qty_from_fraction_ceil(num: int, den: int, qty_scale: int) -> int:
	return scaled_from_fraction(num, den, qty_scale, true)


# ---------------------------------------------------------------- 檢查式加減

static func add_raw(a: int, b: int) -> int:
	var s: int = a + b
	if (a >= 0) == (b >= 0) and (s >= 0) != (a >= 0):
		return _fail(ERR_OVERFLOW)
	return s


static func sub_raw(a: int, b: int) -> int:
	if b == Int128Math.INT64_MIN:
		return add_raw(add_raw(a, Int128Math.INT64_MAX), 1)
	return add_raw(a, -b)


static func neg_raw(a: int) -> int:
	if a == Int128Math.INT64_MIN:
		return _fail(ERR_OVERFLOW)
	return -a


static func abs_raw(a: int) -> int:
	if a == Int128Math.INT64_MIN:
		return _fail(ERR_OVERFLOW)
	return absi(a)


# ---------------------------------------------------------------- 十進位字串

## 嚴格解析 [-]整數[.小數]（拒絕 +、空白、科學記號、底線、斜線、無整數位或無小數位的點）。
## 成功回傳已約分 IntFrac；失敗回傳空陣列並設定 last_error（ValueError / OverflowError）。
static func parse_decimal(text: String) -> PackedInt64Array:
	var n: int = text.length()
	var i: int = 0
	var negative: bool = false
	if n > 0 and text[0] == "-":
		negative = true
		i = 1
	var int_start: int = i
	while i < n and text.unicode_at(i) >= ASCII_ZERO and text.unicode_at(i) < ASCII_ZERO + DECIMAL_BASE:
		i += 1
	if i == int_start:
		_fail(ERR_VALUE)
		return PackedInt64Array()
	var int_digits: String = text.substr(int_start, i - int_start)
	var frac_digits: String = ""
	if i < n and text[i] == ".":
		i += 1
		var frac_start: int = i
		while i < n and text.unicode_at(i) >= ASCII_ZERO and text.unicode_at(i) < ASCII_ZERO + DECIMAL_BASE:
			i += 1
		if i == frac_start:
			_fail(ERR_VALUE)
			return PackedInt64Array()
		frac_digits = text.substr(frac_start, i - frac_start)
	if i != n:
		_fail(ERR_VALUE)
		return PackedInt64Array()
	# 去除小數尾端的 0，使結果與 Python Fraction（自動約分）一致。
	while frac_digits.length() > 0 and frac_digits[frac_digits.length() - 1] == "0":
		frac_digits = frac_digits.substr(0, frac_digits.length() - 1)
	if frac_digits.length() > MAX_DECIMAL_PLACES:
		_fail(ERR_OVERFLOW)
		return PackedInt64Array()
	# 以負向累加，使 int64 最小值可被表示。
	var all_digits: String = int_digits + frac_digits
	var acc: int = 0
	for k in range(all_digits.length()):
		var dig: int = all_digits.unicode_at(k) - ASCII_ZERO
		if acc < (Int128Math.INT64_MIN + dig) / DECIMAL_BASE:
			_fail(ERR_OVERFLOW)
			return PackedInt64Array()
		acc = acc * DECIMAL_BASE - dig
	if not negative:
		if acc == Int128Math.INT64_MIN:
			_fail(ERR_OVERFLOW)
			return PackedInt64Array()
		acc = -acc
	var den: int = 1
	for k in range(frac_digits.length()):
		den *= DECIMAL_BASE
	return IntFrac.make(acc, den)


## 十進位字串轉 raw；必須恰好可表示（超精度字串拒絕並設 ValueError）。
static func decimal_to_raw(text: String, scale: int) -> int:
	var f: PackedInt64Array = parse_decimal(text)
	if not IntFrac.is_valid(f):
		return 0
	var lo: int = Int128Math.mul_div(f[0], scale, f[1], false)
	if Int128Math.last_error != "":
		return 0
	var hi: int = Int128Math.mul_div(f[0], scale, f[1], true)
	if Int128Math.last_error != "":
		return 0
	if lo != hi:
		_fail(ERR_VALUE)
		return 0
	return lo
