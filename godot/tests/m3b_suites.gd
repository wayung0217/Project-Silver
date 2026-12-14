extends RefCounted
## M3B 套件統一匯總入口（fleet／population／trader_advisor ＋ BigFrac／開方／捨入恆等式檢查）。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FleetSuite = preload("res://tests/m3b_fleet_suite.gd")
const PopulationSuite = preload("res://tests/m3b_population_suite.gd")
const TraderAdvisorSuite = preload("res://tests/m3b_trader_advisor_suite.gd")


static func run_fleet(g: Dictionary, fails: Array) -> Dictionary:
	return FleetSuite.run(g, fails)


static func run_population(g: Dictionary, fails: Array) -> Dictionary:
	return PopulationSuite.run(g, fails)


static func run_trader_advisor(g: Dictionary, fails: Array) -> Dictionary:
	return TraderAdvisorSuite.run(g, fails)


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


## BigInt.pow_int、nth_root_floor 與銀行家／半數向上捨入單位檢查。回傳檢查次數。
static func run_bigint_root_and_round_checks(fails: Array) -> int:
	var checks: int = 0
	Int128Math.clear_error()

	# 1. BigInt.pow_int 精確次方
	checks += 1
	if BigInt.to_text(BigInt.pow_int(BigInt.from_int(3), 10)) != "59049":
		fails.append("BigInt.pow_int(3, 10) 結果錯誤")
	checks += 1
	if BigInt.to_text(BigInt.pow_int(BigInt.from_int(7), 0)) != "1":
		fails.append("BigInt.pow_int(7, 0) 應為 1")

	# 2. BigInt.nth_root_floor 精確平方根／立方根／五次方根與夾逼 r^q <= n < (r+1)^q
	var r1: PackedInt64Array = BigInt.nth_root_floor(BigInt.from_int(1024), 5)
	checks += 1
	if BigInt.to_int(r1) != 4:
		fails.append("BigInt.nth_root_floor(1024, 5) 應為 4")

	var big_val: PackedInt64Array = BigInt.mul(
		BigInt.pow_int(BigInt.from_int(10), 90),
		BigInt.from_int(123456789)
	)
	for q_val in [2, 3, 5, 10]:
		var root_q: PackedInt64Array = BigInt.nth_root_floor(big_val, q_val)
		var low_pow: PackedInt64Array = BigInt.pow_int(root_q, q_val)
		var high_pow: PackedInt64Array = BigInt.pow_int(BigInt.add(root_q, BigInt.from_int(1)), q_val)
		checks += 1
		if BigInt.cmp(low_pow, big_val) > 0 or BigInt.cmp(big_val, high_pow) >= 0:
			fails.append("BigInt.nth_root_floor 超大數 q=%d 夾逼失敗" % q_val)

	# 3. nth_root_floor 非法參數（負數或 q < 1）
	Int128Math.clear_error()
	var _bad_neg: PackedInt64Array = BigInt.nth_root_floor(BigInt.from_int(-1), 2)
	var err_neg: String = Int128Math.take_error()
	checks += 1
	if err_neg != "ValueError":
		fails.append("BigInt.nth_root_floor 負數應設 ValueError")
	Int128Math.clear_error()
	var _bad_q: PackedInt64Array = BigInt.nth_root_floor(BigInt.from_int(16), 0)
	var err_q: String = Int128Math.take_error()
	checks += 1
	if err_q != "ValueError":
		fails.append("BigInt.nth_root_floor q<1 應設 ValueError")

	# 4. 銀行家四捨五入（半數靠偶數）與半數向上取整
	var even_cases: Array = [
		[1, 2, 0],
		[3, 2, 2],
		[5, 2, 2],
		[-1, 2, 0],
		[-3, 2, -2],
		[-5, 2, -2],
		[5, 4, 1],
		[7, 4, 2],
	]
	for ec in even_cases:
		checks += 1
		var got: int = BigFrac.round_half_to_even_int(BigFrac.make_ints(ec[0], ec[1]))
		if got != int(ec[2]):
			fails.append("BigFrac.round_half_to_even_int(%d/%d) expected=%d got=%d" % [ec[0], ec[1], ec[2], got])

	var up_cases: Array = [
		[7, 2, 4],
		[5, 2, 3],
		[7, 3, 2],
	]
	for uc in up_cases:
		checks += 1
		var got_u: int = BigFrac.round_half_up_int(BigFrac.make_ints(uc[0], uc[1]))
		if got_u != int(uc[2]):
			fails.append("BigFrac.round_half_up_int(%d/%d) expected=%d got=%d" % [uc[0], uc[1], uc[2], got_u])

	Int128Math.clear_error()
	return checks
