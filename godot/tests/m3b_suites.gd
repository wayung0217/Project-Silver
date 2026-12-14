extends RefCounted
## M3B 批次一套件統一匯總入口（fleet／population ＋ BigFrac 基礎恆等式檢查）。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FleetSuite = preload("res://tests/m3b_fleet_suite.gd")
const PopulationSuite = preload("res://tests/m3b_population_suite.gd")


static func run_fleet(g: Dictionary, fails: Array) -> Dictionary:
	return FleetSuite.run(g, fails)


static func run_population(g: Dictionary, fails: Array) -> Dictionary:
	return PopulationSuite.run(g, fails)


## BigFrac 基礎恆等式、約分、超 64-bit 運算、除零與拒絕 float 檢查。回傳檢查次數。
static func run_big_frac_checks(fails: Array) -> int:
	var checks: int = 0
	Int128Math.clear_error()

	# 1. 基本約分與負分母正規化
	var a: Array = BigFrac.make_ints(6, -8)
	var b: Array = BigFrac.make_ints(-3, 4)
	checks += 1
	if not BigFrac.eq(a, b):
		fails.append("BigFrac 約分／負分母正規化失敗")

	# 2. 加減乘除恆等式：(2/3 + 5/6) * (-3/5) / (9/10) = (3/2) * (-3/5) / (9/10) = -1
	var s: Array = BigFrac.add(BigFrac.make_ints(2, 3), BigFrac.make_ints(5, 6))
	var p: Array = BigFrac.mul(s, BigFrac.make_ints(-3, 5))
	var q: Array = BigFrac.div(p, BigFrac.make_ints(9, 10))
	checks += 1
	if not BigFrac.eq(q, BigFrac.from_int(-1)):
		fails.append("BigFrac 四則混合恆等式失敗")

	# 3. 超過 64-bit 分子分母精確運算與十進位往返
	var big_n: PackedInt64Array = BigInt.from_text("12345678901234567890123456789012345")
	var big_d: PackedInt64Array = BigInt.from_text("98765432109876543210987654321098765")
	var bf_big: Array = BigFrac.make(big_n, big_d)
	var rt: Array = BigFrac.from_text_pair(BigFrac.to_text_pair(bf_big))
	checks += 1
	if not BigFrac.eq(bf_big, rt):
		fails.append("BigFrac 超 64-bit 文字往返不一致")

	# 4. divmod_big 與 floor_int / ceil_int 對齊負數向下取整
	var neg_frac: Array = BigFrac.make_ints(-7, 3)
	var dm: Array = BigFrac.divmod_big(neg_frac)
	checks += 1
	if BigInt.to_int(dm[0]) != -3 or not BigFrac.eq(dm[1], BigFrac.make_ints(2, 3)):
		fails.append("BigFrac divmod_big 負數向下取整失敗")
	checks += 1
	if BigFrac.floor_int(neg_frac) != -3 or BigFrac.ceil_int(neg_frac) != -2:
		fails.append("BigFrac floor_int / ceil_int 負數測試失敗")

	# 5. 除零必須設 ZeroDivisionError 並回傳空陣列
	Int128Math.clear_error()
	var z_res: Array = BigFrac.div(BigFrac.one(), BigFrac.zero())
	var z_err: String = Int128Math.take_error()
	checks += 1
	if not z_res.is_empty() or z_err != Int128Math.ERR_ZERO_DIV:
		fails.append("BigFrac 除零未回傳 ZeroDivisionError")

	# 6. 拒絕 float（JSON 零浮點防護）
	Int128Math.clear_error()
	var flt_val: Variant = 0.5
	var f_res: Array = BigFrac.from_variant(flt_val)
	var f_err: String = Int128Math.take_error()
	checks += 1
	if not f_res.is_empty() or f_err != BigFrac.ERR_TYPE:
		fails.append("BigFrac.from_variant 應拒絕 float")

	Int128Math.clear_error()
	return checks
