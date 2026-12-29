extends RefCounted
## 城市市場交易櫃檯 CityMarket（拉桿式曲線積分成交、雙向貿易稅、倉庫雙成本桶聯動、造船／施工直購）。
## 與 Python src/silver_sim/market.py 一一對應（規格 economy_v15.md §4.3 / §4.4 / §4.6 / §5）。零浮點。
##
## 帳戶以 Ledger 註冊時取得的整數索引傳遞（Python 以 AccountId 物件傳遞）；
## 無效索引（未註冊帳戶）一律先回報 KeyError（與 ledger.gd 已知差異一致）。
## 金額一律為 raw 整數（與 Python Money.raw 同義）、數量一律為 raw 整數（Quantity.raw）。
##
## 【會計事件介面】本模組不囤積事件、不回呼會計引擎：
##   每個成交／直購函式的回傳字典內直接附上 "accounting_events"（Array of Dictionary）。
##   事件欄位：kind、round、city_id、good_id、qty_raw，以及對應 Python AccountingEngine 呼叫的全部參數
##   （帳戶以 [類型字串, entity_id] 表示；金額為 raw 整數；fleet_id 無則為 null）。
##   Python 端「僅在掛上會計引擎時」才呼叫；GDScript 一律產出事件，是否採用由上層（主代理）決定。
##
## 錯誤處理：與其他核心模組一致，失敗時以 Int128Math 設 last_error（字串為 Python 例外類別名），
##   回傳空字典 / null；呼叫端以 Int128Math.take_error() 檢查。失敗不得改動任何狀態（原子）。
##
## 回傳的 quote 字典欄位：side、good_id、qty_raw、raw_integral（BigFrac，已約分）、trade_amount_raw、
##   tax_amount_raw、net_cash_delta_raw、stock_before_raw、stock_after_raw、price_before / price_after（IntFrac）、
##   band_before、band_after、city_tax_raw、gov_tax_raw。
## 回傳的 receipt 字典欄位：round、counterparty（Ledger 索引）、quote、city_accounting_cogs_raw、
##   seller_accounting_cogs_raw、accounting_events。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")

const ERR_VALUE: String = "ValueError"
const ERR_KEY: String = "KeyError"
const ERR_INSUFFICIENT_STOCK: String = "InsufficientStockError"

## 交易方向字串（與 Python TradeSide.value 一致）。
const SIDE_BUY_FROM_CITY: String = "buy_from_city"
const SIDE_SELL_TO_CITY: String = "sell_to_city"

## 會計事件 kind（與 Python AccountingEngine 方法名一致）。
const EVENT_MARKET_BUY: String = "record_market_buy"
const EVENT_MARKET_SELL: String = "record_market_sell"
const EVENT_SHIPYARD_DIRECT_BUY: String = "record_shipyard_direct_material_buy"
const EVENT_CONSTRUCTION_DIRECT_BUY: String = "record_construction_direct_material_buy"
const EVENT_OFFICIAL_PROCUREMENT_DIRECT_BUY: String = "record_official_procurement_direct_buy"

## 轉帳備註前綴（與 Python memo 字串一致；用途：分類帳分錄備註；來源：market.py）。
const MEMO_BUY: String = "buy:"
const MEMO_BUY_CITY_TAX: String = "buy_city_tax:"
const MEMO_BUY_GOV_TAX: String = "buy_tax:"
const MEMO_SELL: String = "sell:"
const MEMO_SELL_CITY_TAX: String = "sell_city_tax:"
const MEMO_SELL_GOV_TAX: String = "sell_tax:"
const MEMO_SHIPYARD_DIRECT: String = "shipyard_direct_buy:"
const MEMO_CONSTRUCTION_DIRECT: String = "construction_direct_buy:"

## 交易對手 / 直購買方允許的帳戶類型位元遮罩（規格來源：market.py 各函式的類型檢查）。
const COUNTERPARTY_TYPES: Array[int] = [Ledger.AccountType.PLAYER, Ledger.AccountType.TRADER]
const SHIPYARD_BUYER_TYPES: Array[int] = [
	Ledger.AccountType.DOCKYARD, Ledger.AccountType.CITY,
	Ledger.AccountType.CITY_TREASURY, Ledger.AccountType.PLAYER,
]
const CONSTRUCTION_BUYER_TYPES: Array[int] = [
	Ledger.AccountType.CITY_LORD, Ledger.AccountType.CITY_TREASURY,
	Ledger.AccountType.CITY, Ledger.AccountType.PLAYER,
]
## 城市稅收帳戶允許的帳戶類型。
const CITY_TAX_ACCOUNT_TYPES: Array[int] = [Ledger.AccountType.CITY, Ledger.AccountType.CITY_TREASURY]

const NUM: int = 0
const DEN: int = 1

var city_id: String = ""
var ledger: Ledger = null
var city_idx: int = -1
var city_tax_idx: int = -1
var gov_idx: int = -1
var city_warehouse: Warehouse = null
var price_model: Pricing = null
## 貿易稅率與城政拆帳比例（IntFrac）。
var trade_tax_rate: PackedInt64Array = IntFrac.zero()
var city_trade_tax_share: PackedInt64Array = IntFrac.zero()
## 每日消耗量與價格分母參考規模：good_id → IntFrac（缺項視為 0）。
var daily_consumption: Dictionary = {}
var pricing_reference_rate: Dictionary = {}
## 特產貨物集合：good_id → true。
var specialty_goods: Dictionary = {}
## 當日已成交買單的最低起始市價：good_id → IntFrac。
var _min_buy_price_today: Dictionary = {}
## Stage 1 五大通商圈治理控制器（用於計算商引／商首實質商稅率）。
var _polity_governance: Variant = null
## 開發者審計開關（預設關閉；開啟時於會計事件附上唯讀補充欄位，零影響模擬與黃金檔）。
static var audit_fields_enabled: bool = false


func set_polity_governance(gov: Variant) -> void:
	_polity_governance = gov


func polity_governance() -> Variant:
	return _polity_governance


## 動態調整本城基礎貿易稅率（合法範圍 0%～20%）。
func set_trade_tax_rate(new_rate: PackedInt64Array) -> Dictionary:
	if not IntFrac.is_valid(new_rate) or IntFrac.sign(new_rate) < 0:
		Int128Math._fail(ERR_VALUE)
		return {"ok": false, "error": ERR_VALUE}
	if IntFrac.cmp(new_rate, IntFrac.make(1, 5)) > 0:
		Int128Math._fail(ERR_VALUE)
		return {"ok": false, "error": ERR_VALUE}
	trade_tax_rate = new_rate.duplicate()
	return {"ok": true, "trade_tax_rate": trade_tax_rate.duplicate()}


## 建立市場（對應 Python CityMarket.__init__）；驗證失敗回傳 null 並設 ValueError。
## p_city_tax_idx 為 -1 代表未指定（沿用城市帳戶）；p_pricing_reference_rate 為 null 代表沿用每日消耗量。
static func create(p_city_id: String, p_ledger: Ledger, p_city_idx: int, p_city_tax_idx: int, p_gov_idx: int, p_city_warehouse: Warehouse, p_price_model: Pricing, p_trade_tax_rate: PackedInt64Array, p_daily_consumption: Dictionary, p_specialty_goods: Dictionary, p_pricing_reference_rate: Variant, p_city_trade_tax_share: PackedInt64Array):
	var resolved_tax: int = p_city_idx if p_city_tax_idx < 0 else p_city_tax_idx
	var ok: bool = not p_city_id.is_empty()
	ok = ok and _is_type(p_ledger, p_city_idx, [Ledger.AccountType.CITY])
	ok = ok and _is_type(p_ledger, resolved_tax, CITY_TAX_ACCOUNT_TYPES)
	ok = ok and _is_type(p_ledger, p_gov_idx, [Ledger.AccountType.GOV])
	ok = ok and p_city_warehouse.owner_type == Warehouse.OwnerType.CITY
	ok = ok and p_city_warehouse.money_scale == p_ledger.money_scale
	ok = ok and IntFrac.sign(p_trade_tax_rate) >= 0
	ok = ok and IntFrac.sign(p_city_trade_tax_share) >= 0 and IntFrac.cmp(p_city_trade_tax_share, IntFrac.one()) <= 0
	if not ok:
		Int128Math._fail(ERR_VALUE)
		return null
	var m = new()
	m.city_id = p_city_id
	m.ledger = p_ledger
	m.city_idx = p_city_idx
	m.city_tax_idx = resolved_tax
	m.gov_idx = p_gov_idx
	m.city_warehouse = p_city_warehouse
	m.price_model = p_price_model
	m.trade_tax_rate = p_trade_tax_rate
	m.city_trade_tax_share = p_city_trade_tax_share
	m.daily_consumption = p_daily_consumption
	m.pricing_reference_rate = p_daily_consumption if p_pricing_reference_rate == null else p_pricing_reference_rate
	m.specialty_goods = p_specialty_goods
	return m


static func _is_type(led: Ledger, idx: int, allowed: Array) -> bool:
	if idx < 0 or idx >= led.account_count():
		return false
	return allowed.has(led.account_type_of(idx))


# ---------------------------------------------------------------- 查詢

func is_specialty(good_id: String) -> bool:
	return specialty_goods.has(good_id)


## 當日交易期內已成交買單之最低起始市價；無紀錄回傳空陣列。
func min_buy_price_today(good_id: String) -> PackedInt64Array:
	if _min_buy_price_today.has(good_id):
		return _min_buy_price_today[good_id]
	return PackedInt64Array()


## 僅於每日結算結束後更新每日消耗量與價格分母參考規模；pricing_reference 為 null 代表沿用新消耗量。
func update_daily_consumption(new_consumption: Dictionary, pricing_reference: Variant = null) -> void:
	daily_consumption = new_consumption
	pricing_reference_rate = new_consumption if pricing_reference == null else pricing_reference
	_min_buy_price_today.clear()


func _ref_of(good_id: String) -> PackedInt64Array:
	if pricing_reference_rate.has(good_id):
		return pricing_reference_rate[good_id]
	return IntFrac.zero()


func max_buyable_quantity(good_id: String) -> int:
	return city_warehouse.quantity_of(good_id)


func current_price(good_id: String) -> PackedInt64Array:
	return price_model.price_at(good_id, city_warehouse.quantity_of(good_id), _ref_of(good_id), is_specialty(good_id))


func current_band(good_id: String) -> int:
	return price_model.band_at(good_id, city_warehouse.quantity_of(good_id), _ref_of(good_id), is_specialty(good_id))


# ---------------------------------------------------------------- 貿易稅

## 依 city_trade_tax_share 精確拆算 [city_tax, gov_tax]（兩者合計等於總稅額）。
func _split_trade_tax(tax_raw: int) -> Array:
	if IntFrac.sign(city_trade_tax_share) == 0 or tax_raw == 0:
		return [0, tax_raw]
	var city_tax: int = FixedPoint.money_apply_rate(tax_raw, city_trade_tax_share[NUM], city_trade_tax_share[DEN], FixedPoint.MoneyRounding.CITY_PAYS)
	if Int128Math.last_error != "":
		return []
	return [city_tax, tax_raw - city_tax]


func _resolve_counterparty_ref(counterparty: Variant) -> Array:
	if counterparty is Array and (counterparty as Array).size() == 2:
		return [String((counterparty as Array)[0]), String((counterparty as Array)[1])]
	if typeof(counterparty) == TYPE_INT:
		var idx: int = int(counterparty)
		if idx >= 0 and idx < ledger.account_count():
			return _acct_ref(idx)
	return []


## 回傳指定交易對手於本城之實質商稅率（基礎稅率 × 商引／商首折扣乘數）。
func effective_trade_tax_rate(counterparty: Variant = null) -> PackedInt64Array:
	if counterparty != null and _polity_governance != null and bool((_polity_governance as Object).call("enabled")):
		var ref: Array = _resolve_counterparty_ref(counterparty)
		if not ref.is_empty():
			var mult_bf: Array = (_polity_governance as Object).call("tax_multiplier", city_id, ref)
			var eff_bf: Array = BigFrac.mul(BigFrac.from_int_frac(trade_tax_rate), mult_bf)
			var eff_if: PackedInt64Array = Pricing.big_frac_to_intfrac(eff_bf)
			if not eff_if.is_empty():
				return eff_if
	return trade_tax_rate


## 回傳 [total_tax, city_tax, gov_tax]；失敗回傳空陣列。
func compute_trade_tax(trade_amount_raw: int, counterparty: Variant = null) -> Array:
	var eff_rate: PackedInt64Array = effective_trade_tax_rate(counterparty)
	var tax_raw: int = FixedPoint.money_apply_rate(trade_amount_raw, eff_rate[NUM], eff_rate[DEN], FixedPoint.MoneyRounding.CITY_RECEIVES)
	if Int128Math.last_error != "":
		return []
	var parts: Array = _split_trade_tax(tax_raw)
	if parts.is_empty():
		return []
	return [tax_raw, parts[0], parts[1]]


# ---------------------------------------------------------------- 驗證與報價

func _acct_ok(idx: int) -> bool:
	if idx < 0 or idx >= ledger.account_count():
		Int128Math._fail(ERR_KEY)
		return false
	return true


func _acct_ref(idx: int) -> Array:
	return [Ledger.ACCOUNT_TYPE_VALUES[ledger.account_type_of(idx)], ledger.account_entity_of(idx)]


func _validate_quantity(qty_raw: int) -> bool:
	if qty_raw <= 0:
		Int128Math._fail(ERR_VALUE)
		return false
	return true


static func _reduce_big(bf: Array) -> Array:
	var g: PackedInt64Array = BigInt.gcd(bf[NUM], bf[DEN])
	if BigInt.is_zero(g):
		return bf
	return [BigInt.floor_div(bf[NUM], g), BigInt.floor_div(bf[DEN], g)]


## 共用報價核心：以曲線積分算成交額；buy_side 為 true 代表庫存減少（買入）。
## 回傳不含稅欄位的 quote；buy_side 且數量超過庫存 → InsufficientStockError。
func _core_quote(good_id: String, qty_raw: int, buy_side: bool, rounding: int) -> Dictionary:
	if not _validate_quantity(qty_raw):
		return {}
	var stock_before: int = city_warehouse.quantity_of(good_id)
	if buy_side and qty_raw > stock_before:
		Int128Math._fail(ERR_INSUFFICIENT_STOCK)
		return {}
	var stock_after: int = stock_before - qty_raw if buy_side else stock_before + qty_raw
	var ref_rate: PackedInt64Array = _ref_of(good_id)
	var specialty: bool = is_specialty(good_id)
	var price_before: PackedInt64Array = price_model.price_at(good_id, stock_before, ref_rate, specialty)
	var price_after: PackedInt64Array = price_model.price_at(good_id, stock_after, ref_rate, specialty)
	var band_before: int = price_model.band_at(good_id, stock_before, ref_rate, specialty)
	var band_after: int = price_model.band_at(good_id, stock_after, ref_rate, specialty)
	if Int128Math.last_error != "":
		return {}
	var area: Array = price_model.trade_value_big(good_id, stock_before, stock_after, ref_rate, specialty)
	if Int128Math.last_error != "" or area.is_empty():
		return {}
	var trade_amount: int = Pricing.big_frac_to_money_raw(area, ledger.money_scale, rounding)
	if Int128Math.last_error != "":
		return {}
	return {
		"good_id": good_id,
		"qty_raw": qty_raw,
		"raw_integral": _reduce_big(area),
		"trade_amount_raw": trade_amount,
		"stock_before_raw": stock_before,
		"stock_after_raw": stock_after,
		"price_before": price_before,
		"price_after": price_after,
		"band_before": band_before,
		"band_after": band_after,
	}


## 試算交易對手向城市買貨（成交額向上、貿易稅向上；大單整筆計稅一次）。
func quote_buy(good_id: String, qty_raw: int, counterparty: Variant = null) -> Dictionary:
	var q: Dictionary = _core_quote(good_id, qty_raw, true, FixedPoint.MoneyRounding.CITY_RECEIVES)
	if q.is_empty():
		return {}
	var tax: Array = compute_trade_tax(q["trade_amount_raw"], counterparty)
	if tax.is_empty():
		return {}
	var total: int = FixedPoint.add_raw(q["trade_amount_raw"], tax[0])
	if Int128Math.last_error != "":
		return {}
	q["side"] = SIDE_BUY_FROM_CITY
	q["tax_amount_raw"] = tax[0]
	q["net_cash_delta_raw"] = -total
	q["city_tax_raw"] = tax[1]
	q["gov_tax_raw"] = tax[2]
	return q


## 試算交易對手賣貨給城市（成交額向下、貿易稅向上；城市永遠收購）。
func quote_sell(good_id: String, qty_raw: int, counterparty: Variant = null) -> Dictionary:
	var q: Dictionary = _core_quote(good_id, qty_raw, false, FixedPoint.MoneyRounding.CITY_PAYS)
	if q.is_empty():
		return {}
	var tax: Array = compute_trade_tax(q["trade_amount_raw"], counterparty)
	if tax.is_empty():
		return {}
	q["side"] = SIDE_SELL_TO_CITY
	q["tax_amount_raw"] = tax[0]
	q["net_cash_delta_raw"] = q["trade_amount_raw"] - tax[0]
	q["city_tax_raw"] = tax[1]
	q["gov_tax_raw"] = tax[2]
	return q


## 直購用報價（免稅、成交額向上、扣款為負）。
func _quote_direct(good_id: String, qty_raw: int) -> Dictionary:
	var q: Dictionary = _core_quote(good_id, qty_raw, true, FixedPoint.MoneyRounding.CITY_RECEIVES)
	if q.is_empty():
		return {}
	q["side"] = SIDE_BUY_FROM_CITY
	q["tax_amount_raw"] = 0
	q["net_cash_delta_raw"] = -q["trade_amount_raw"]
	q["city_tax_raw"] = 0
	q["gov_tax_raw"] = 0
	return q


# ---------------------------------------------------------------- 成交

func _tax_specs(quote: Dictionary, payer: int, nature: int, memo_city: String, memo_gov: String) -> Array:
	var specs: Array = []
	var good_id: String = quote["good_id"]
	if quote["city_tax_raw"] > 0:
		specs.append(Ledger.make_spec(Ledger.MoneyFlowCategory.TRADE_TAX, payer, city_tax_idx, quote["city_tax_raw"], nature, memo_city + good_id))
	if quote["gov_tax_raw"] > 0:
		specs.append(Ledger.make_spec(Ledger.MoneyFlowCategory.TRADE_TAX, payer, gov_idx, quote["gov_tax_raw"], nature, memo_gov + good_id))
	return specs


func _event_base(kind: String, round_index: int, quote: Dictionary) -> Dictionary:
	return {
		"kind": kind,
		"round": round_index,
		"city_id": city_id,
		"good_id": quote["good_id"],
		"qty_raw": quote["qty_raw"],
	}


func _record_market_tax_contribution(counterparty_idx: int, trade_amount_raw: int) -> void:
	if _polity_governance == null or not bool((_polity_governance as Object).call("enabled")):
		return
	if trade_amount_raw <= 0:
		return
	var eff_rate: PackedInt64Array = effective_trade_tax_rate(counterparty_idx)
	if eff_rate.is_empty() or IntFrac.sign(eff_rate) <= 0:
		return
	var base_tax_raw: int = FixedPoint.money_apply_rate(
		trade_amount_raw, trade_tax_rate[NUM], trade_tax_rate[DEN], FixedPoint.MoneyRounding.CITY_RECEIVES
	)
	if Int128Math.last_error != "":
		Int128Math.take_error()
		return
	if base_tax_raw > 0:
		(_polity_governance as Object).call("record_contribution", city_id, _acct_ref(counterparty_idx), base_tax_raw, "market_trade")


## 交易對手向城市買貨；buyer_warehouse 為 null 代表不入庫。fleet_id 為 null 代表無船隊。
func buy_from_city(round_index: int, buyer_idx: int, good_id: String, qty_raw: int, buyer_warehouse: Warehouse = null, fleet_id: Variant = null) -> Dictionary:
	if not _acct_ok(buyer_idx):
		return {}
	if not COUNTERPARTY_TYPES.has(ledger.account_type_of(buyer_idx)):
		Int128Math._fail(ERR_VALUE)
		return {}
	var quote: Dictionary = quote_buy(good_id, qty_raw, buyer_idx)
	if quote.is_empty():
		return {}
	var specs: Array = []
	if quote["trade_amount_raw"] > 0:
		specs.append(Ledger.make_spec(Ledger.MoneyFlowCategory.MARKET_TRADE, buyer_idx, city_idx, quote["trade_amount_raw"], Ledger.ExpenseNature.ACTIVE, MEMO_BUY + good_id))
	specs.append_array(_tax_specs(quote, buyer_idx, Ledger.ExpenseNature.ACTIVE, MEMO_BUY_CITY_TAX, MEMO_BUY_GOV_TAX))
	# 原子扣款（買方餘額不足付貨款＋稅時整筆拒絕，倉庫不動）。
	ledger.transfer_atomic(round_index, specs)
	if Int128Math.last_error != "":
		return {}
	var cogs: Array = city_warehouse.withdraw_with_accounting(good_id, qty_raw)
	if cogs.is_empty():
		return {}
	var prev_min: PackedInt64Array = min_buy_price_today(good_id)
	if prev_min.is_empty() or IntFrac.cmp(quote["price_before"], prev_min) < 0:
		_min_buy_price_today[good_id] = quote["price_before"]
	# §4.4：買入存入自家倉庫時，入庫成本含貿易稅；平行會計成本僅計成交額。
	if buyer_warehouse != null:
		buyer_warehouse.deposit_with_total_cost(good_id, qty_raw, quote["trade_amount_raw"] + quote["tax_amount_raw"], quote["trade_amount_raw"])
		if Int128Math.last_error != "":
			return {}
	if not ledger.assert_conservation():
		return {}
	if _polity_governance != null and bool((_polity_governance as Object).call("enabled")):
		var c_tax_raw_b: int = int(quote.get("city_tax_raw", 0))
		if c_tax_raw_b > 0 and ledger.account_type_of(city_tax_idx) == Ledger.AccountType.CITY_TREASURY and (_polity_governance as Object).has_method("record_daily_city_tax"):
			(_polity_governance as Object).call("record_daily_city_tax", city_id, c_tax_raw_b)
	_record_market_tax_contribution(buyer_idx, quote["trade_amount_raw"])
	var ev: Dictionary = _event_base(EVENT_MARKET_BUY, round_index, quote)
	ev["city_account"] = _acct_ref(city_idx)
	ev["gov_account"] = _acct_ref(gov_idx)
	ev["buyer_account"] = _acct_ref(buyer_idx)
	ev["fleet_id"] = fleet_id
	ev["trade_amount_raw"] = quote["trade_amount_raw"]
	ev["city_tax_raw"] = quote["city_tax_raw"]
	ev["gov_tax_raw"] = quote["gov_tax_raw"]
	ev["city_cogs_raw"] = cogs[1]
	ev["city_tax_account"] = _acct_ref(city_tax_idx)
	return {
		"round": round_index,
		"counterparty": buyer_idx,
		"quote": quote,
		"city_accounting_cogs_raw": cogs[1],
		"seller_accounting_cogs_raw": 0,
		"accounting_events": [ev],
	}


## 交易對手賣貨給城市（城市接受所有賣單）。defer_accounting 為 true 時不附事件（留待 record_fleet_sell_accounting）。
func sell_to_city(round_index: int, seller_idx: int, good_id: String, qty_raw: int, seller_warehouse: Warehouse = null, defer_accounting: bool = false) -> Dictionary:
	if not _acct_ok(seller_idx):
		return {}
	if not COUNTERPARTY_TYPES.has(ledger.account_type_of(seller_idx)):
		Int128Math._fail(ERR_VALUE)
		return {}
	if seller_warehouse != null and qty_raw > seller_warehouse.quantity_of(good_id):
		Int128Math._fail(ERR_INSUFFICIENT_STOCK)
		return {}
	var quote: Dictionary = quote_sell(good_id, qty_raw, seller_idx)
	if quote.is_empty():
		return {}
	# §4.3：貨款（城市 → 對手）與貿易稅（對手 → 城市／政府拆帳）。
	var specs: Array = []
	if quote["trade_amount_raw"] > 0:
		specs.append(Ledger.make_spec(Ledger.MoneyFlowCategory.MARKET_TRADE, city_idx, seller_idx, quote["trade_amount_raw"], Ledger.ExpenseNature.PASSIVE, MEMO_SELL + good_id))
	specs.append_array(_tax_specs(quote, seller_idx, Ledger.ExpenseNature.PASSIVE, MEMO_SELL_CITY_TAX, MEMO_SELL_GOV_TAX))
	ledger.transfer_atomic(round_index, specs)
	if Int128Math.last_error != "":
		return {}
	var seller_cogs: int = 0
	var seller_total_cogs: int = 0
	if seller_warehouse != null:
		var sc: Array = seller_warehouse.withdraw_with_accounting(good_id, qty_raw)
		if sc.is_empty():
			return {}
		seller_total_cogs = sc[0]
		seller_cogs = sc[1]
	# §4.4：城市本身不付稅，城市倉庫入庫成本僅計成交額（不含稅）。
	city_warehouse.deposit_with_total_cost(good_id, qty_raw, quote["trade_amount_raw"], quote["trade_amount_raw"])
	if Int128Math.last_error != "":
		return {}
	if not ledger.assert_conservation():
		return {}
	if _polity_governance != null and bool((_polity_governance as Object).call("enabled")):
		var c_tax_raw_s: int = int(quote.get("city_tax_raw", 0))
		if c_tax_raw_s > 0 and ledger.account_type_of(city_tax_idx) == Ledger.AccountType.CITY_TREASURY and (_polity_governance as Object).has_method("record_daily_city_tax"):
			(_polity_governance as Object).call("record_daily_city_tax", city_id, c_tax_raw_s)
	_record_market_tax_contribution(seller_idx, quote["trade_amount_raw"])
	var events: Array = []
	if not defer_accounting:
		events.append(_sell_event(round_index, quote, seller_idx, null, seller_cogs, seller_total_cogs))
	return {
		"round": round_index,
		"counterparty": seller_idx,
		"quote": quote,
		"city_accounting_cogs_raw": 0,
		"seller_accounting_cogs_raw": seller_cogs,
		"accounting_events": events,
	}


func _sell_event(round_index: int, quote: Dictionary, seller_idx: int, fleet_id: Variant, seller_cogs: int, seller_total_cogs: int = -1) -> Dictionary:
	var ev: Dictionary = _event_base(EVENT_MARKET_SELL, round_index, quote)
	ev["city_account"] = _acct_ref(city_idx)
	ev["gov_account"] = _acct_ref(gov_idx)
	ev["seller_account"] = _acct_ref(seller_idx)
	ev["fleet_id"] = fleet_id
	ev["trade_amount_raw"] = quote["trade_amount_raw"]
	ev["city_tax_raw"] = quote["city_tax_raw"]
	ev["gov_tax_raw"] = quote["gov_tax_raw"]
	ev["seller_cogs_raw"] = seller_cogs
	ev["city_tax_account"] = _acct_ref(city_tax_idx)
	if audit_fields_enabled:
		ev["seller_total_cogs_raw"] = seller_total_cogs if seller_total_cogs >= 0 else seller_cogs
	return ev


## 船隊賣貨並結清不含稅貨艙 COGS 後，將完整交易彙算為會計事件（回傳 {"accounting_events": [...]}）。
func record_fleet_sell_accounting(receipt: Dictionary, fleet_id: String, seller_cogs_raw: int, seller_total_cogs_raw: int = -1) -> Dictionary:
	var ev: Dictionary = _sell_event(receipt["round"], receipt["quote"], receipt["counterparty"], fleet_id, seller_cogs_raw, seller_total_cogs_raw)
	return {"accounting_events": [ev]}


## 船塢依五段價格曲線積分向本城倉庫直購實體建材（免貿易稅、PASSIVE 扣款）。
func execute_shipyard_direct_buy(round_index: int, buyer_idx: int, good_id: String, qty_raw: int, memo: String = "") -> Dictionary:
	if not _acct_ok(buyer_idx):
		return {}
	if not SHIPYARD_BUYER_TYPES.has(ledger.account_type_of(buyer_idx)):
		Int128Math._fail(ERR_VALUE)
		return {}
	var quote: Dictionary = _quote_direct(good_id, qty_raw)
	if quote.is_empty():
		return {}
	var cogs: Array = _settle_direct(round_index, buyer_idx, quote, memo if memo != "" else MEMO_SHIPYARD_DIRECT + good_id, Ledger.ExpenseNature.PASSIVE)
	if cogs.is_empty():
		return {}
	var ev: Dictionary = _event_base(EVENT_SHIPYARD_DIRECT_BUY, round_index, quote)
	ev["city_account"] = _acct_ref(city_idx)
	ev["buyer_account"] = _acct_ref(buyer_idx)
	ev["trade_amount_raw"] = quote["trade_amount_raw"]
	ev["city_cogs_raw"] = cogs[1]
	return _direct_receipt(round_index, buyer_idx, quote, cogs[1], ev)


## 城主／市政依五段價格曲線積分向本城倉庫直購城建建材（免貿易稅；玩家 ACTIVE、其餘 PASSIVE）。
func execute_construction_direct_buy(round_index: int, buyer_idx: int, good_id: String, qty_raw: int, is_housing_construction: bool, memo: String = "") -> Dictionary:
	if not _acct_ok(buyer_idx):
		return {}
	var buyer_type: int = ledger.account_type_of(buyer_idx)
	if not CONSTRUCTION_BUYER_TYPES.has(buyer_type):
		Int128Math._fail(ERR_VALUE)
		return {}
	var quote: Dictionary = _quote_direct(good_id, qty_raw)
	if quote.is_empty():
		return {}
	var nature: int = Ledger.ExpenseNature.ACTIVE if buyer_type == Ledger.AccountType.PLAYER else Ledger.ExpenseNature.PASSIVE
	var cogs: Array = _settle_direct(round_index, buyer_idx, quote, memo if memo != "" else MEMO_CONSTRUCTION_DIRECT + good_id, nature)
	if cogs.is_empty():
		return {}
	var ev: Dictionary = _event_base(EVENT_CONSTRUCTION_DIRECT_BUY, round_index, quote)
	ev["city_account"] = _acct_ref(city_idx)
	ev["buyer_account"] = _acct_ref(buyer_idx)
	ev["trade_amount_raw"] = quote["trade_amount_raw"]
	ev["city_cogs_raw"] = cogs[1]
	ev["is_housing_construction"] = is_housing_construction
	return _direct_receipt(round_index, buyer_idx, quote, cogs[1], ev)


## 官府採辦依五段價格曲線積分向本城倉庫直購過剩現貨（免貿易稅、PASSIVE 扣款、僅限 GOV）。
func execute_official_procurement_direct_buy(round_index: int, buyer_idx: int, good_id: String, qty_raw: int, memo: String = "") -> Dictionary:
	if not _acct_ok(buyer_idx):
		return {}
	if ledger.account_type_of(buyer_idx) != Ledger.AccountType.GOV:
		Int128Math._fail(ERR_VALUE)
		return {}
	var quote: Dictionary = _quote_direct(good_id, qty_raw)
	if quote.is_empty():
		return {}
	var cogs: Array = _settle_direct(round_index, buyer_idx, quote, memo if memo != "" else "official_procurement_direct_buy:" + good_id, Ledger.ExpenseNature.PASSIVE)
	if cogs.is_empty():
		return {}
	var ev: Dictionary = _event_base(EVENT_OFFICIAL_PROCUREMENT_DIRECT_BUY, round_index, quote)
	ev["city_account"] = _acct_ref(city_idx)
	ev["gov_account"] = _acct_ref(buyer_idx)
	ev["trade_amount_raw"] = quote["trade_amount_raw"]
	ev["city_cogs_raw"] = cogs[1]
	return _direct_receipt(round_index, buyer_idx, quote, cogs[1], ev)


## 直購共用結算：扣款（買方不是城市本身且成交額 > 0 時才寫分錄）→ 城市倉庫出貨 → 守恆檢核。
## 回傳 [業務總成本, 會計帳面成本]；失敗回傳空陣列。
func _settle_direct(round_index: int, buyer_idx: int, quote: Dictionary, memo: String, nature: int) -> Array:
	if quote["trade_amount_raw"] > 0 and buyer_idx != city_idx:
		ledger.transfer(round_index, Ledger.make_spec(Ledger.MoneyFlowCategory.MARKET_TRADE, buyer_idx, city_idx, quote["trade_amount_raw"], nature, memo))
		if Int128Math.last_error != "":
			return []
	var cogs: Array = city_warehouse.withdraw_with_accounting(quote["good_id"], quote["qty_raw"])
	if cogs.is_empty():
		return []
	if not ledger.assert_conservation():
		return []
	return cogs


func _direct_receipt(round_index: int, buyer_idx: int, quote: Dictionary, city_cogs: int, ev: Dictionary) -> Dictionary:
	return {
		"round": round_index,
		"counterparty": buyer_idx,
		"quote": quote,
		"city_accounting_cogs_raw": city_cogs,
		"seller_accounting_cogs_raw": 0,
		"accounting_events": [ev],
	}


func export_save_state() -> Dictionary:
	return {
		"city_id": city_id,
		"daily_consumption": daily_consumption.duplicate(true),
		"pricing_reference_rate": pricing_reference_rate.duplicate(true),
		"min_buy_price_today": _min_buy_price_today.duplicate(true),
		"trade_tax_rate": trade_tax_rate.duplicate(),
	}


func restore_save_state(st: Dictionary) -> Dictionary:
	if String(st.get("city_id", "")) != city_id:
		return {"ok": false, "error": "Market city_id 不符"}
	daily_consumption = (st["daily_consumption"] as Dictionary).duplicate(true)
	pricing_reference_rate = (st["pricing_reference_rate"] as Dictionary).duplicate(true)
	_min_buy_price_today = (st["min_buy_price_today"] as Dictionary).duplicate(true)
	if st.has("trade_tax_rate") and st["trade_tax_rate"] is PackedInt64Array:
		var restored_tax: PackedInt64Array = (st["trade_tax_rate"] as PackedInt64Array).duplicate()
		if not IntFrac.is_valid(restored_tax) or IntFrac.sign(restored_tax) < 0:
			return {"ok": false, "error": "Market trade_tax_rate 無效"}
		trade_tax_rate = restored_tax
	return {"ok": true}
