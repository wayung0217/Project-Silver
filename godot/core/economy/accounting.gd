extends RefCounted
## 獨立 O(1) 會計損益與財務對帳模組（L4B.2／L4D，對應 Python silver_sim/accounting.py）。
## 核心紀律：
## 1. 100% 零 float、零浮點字面值；金額與比率精確化採用 int64 與 BigInt／BigFrac。
## 2. 僅採 O(1) 整數累計計數桶，不儲存逐筆交易明細列表。
## 3. 支援全部 16+1 無狀態 accounting_events、SettlementReport 群組直通、大數內部轉移計價，
##    以及三大 0 誤差對帳驗算（現金調節、船隊對商會、城主雙分部第 20 條紅線）。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")

## 百分比乘數（用途：將比率轉為百分點；單位：%；來源：accounting.py L36 規格已定）。
const PERCENT_MULTIPLIER: int = 100
## 預設每年日數（用途：年化報酬率與靜態回本年數計算；單位：日／年；來源：accounting.py L37 規格已定）。
const DEFAULT_DAYS_PER_YEAR: int = 360
## 預設小數位數（用途：純整數金額與百分比格式化；單位：位數；來源：方案 2A 規格已定）。
const DEFAULT_FORMAT_DECIMALS: int = 2
## 十進位基數（用途：純整數小數縮放排版；單位：無；來源：純數學進位）。
const TEN_INT: int = 10
## 半入捨入除數（用途：純整數 `rem * 2 >= den` 進位；單位：無；來源：純數學進位）。
const HALF_DIVISOR: int = 2
## 帳戶配對元素數（用途：檢核 [type_str, entity_id]；單位：項；來源：ledger.gd 規格已定）。
const ACCT_PAIR_SIZE: int = 2
## 轉帳明細平展元素數（用途：檢核 [type_str, entity_id, raw]；單位：項；來源：harbor_lighterage.gd 規格已定）。
const TRANSFER_TRIPLE_SIZE: int = 3
## 順位榜單保留上限（用途：前／後 5 名船隊與工坊群組排行；單位：筆；來源：accounting.py L40 規格已定）。
const TOP_BOTTOM_RANK_LIMIT: int = 5
## 有效工坊等級列表（用途：三大賽道 T1/T2/T3 對標；單位：級；來源：accounting.py L38 規格已定）。
const VALID_WORKSHOP_TIERS: Array = [1, 2, 3]
## 住宅三圈排序（用途：三大賽道內/外/郊對標；單位：區環；來源：accounting.py L39 規格已定）。
const HOUSING_ZONE_ORDER: PackedStringArray = ["inner_core", "city_outer", "suburb"]
## 班輪委任角色集合（用途：船隊排行分類；單位：角色；來源：accounting.py L41-44 規格已定）。
const LINER_MANDATE_ROLES: PackedStringArray = ["staple_feeder_loop", "trunk_trade_loop"]
const ROAMER_MANDATE_ROLE: String = "opportunist_roamer"
const CONSTRUCTION_KIND_HOUSING: String = "housing"
const CONSTRUCTION_KIND_WORKSHOP: String = "workshop"
const KEY_SEP: String = ":"
const GROUP_SEP: String = "|"

## 帳戶類型字串（對齊 Ledger.ACCOUNT_TYPE_VALUES）。
const ACCT_CITY: String = "city"
const ACCT_CITY_LORD: String = "city_lord"
const ACCT_CITY_TREASURY: String = "city_treasury"
const ACCT_GOV: String = "gov"
const ACCT_PLAYER: String = "player"
const ACCT_TRADER: String = "trader"
const ACCT_DOCKYARD: String = "dockyard"
const ACCT_LIGHTERAGE: String = "lighterage"
const ACCT_MARS_POOL: String = "mars_pool"

## 無狀態會計事件 kind 常數（1:1 對齊 M3A–M4B 與 accounting.py 方法名）。
const EVENT_MARKET_BUY: String = "record_market_buy"
const EVENT_MARKET_SELL: String = "record_market_sell"
const EVENT_BUY_ORDER_DELIVERY: String = "record_buy_order_delivery"
const EVENT_SHIP_REPAIR: String = "record_ship_repair"
const EVENT_HARBOR_LIGHTERAGE: String = "record_harbor_lighterage"
const EVENT_SHIP_PURCHASE: String = "record_ship_purchase"
const EVENT_SHIPBUILDING_PREPAYMENT: String = "record_shipbuilding_prepayment"
const EVENT_SHIPYARD_DIRECT_BUY: String = "record_shipyard_direct_material_buy"
const EVENT_SHIPBUILDING_ORDNANCE: String = "record_shipbuilding_ordnance_cost"
const EVENT_SHIPBUILDING_MARGIN_SPLIT: String = "record_shipbuilding_margin_split"
const EVENT_SHIPBUILDING_CANCELLATION: String = "record_shipbuilding_cancellation"
const EVENT_REATTRIBUTE_SHIPBUILDING_CAPEX: String = "reattribute_shipbuilding_capex_to_fleet"
const EVENT_CONSTRUCTION_CASH: String = "record_construction_cash"
const EVENT_CONSTRUCTION_MATERIAL_PULL: String = "record_construction_material_pull"
const EVENT_CONSTRUCTION_DIRECT_BUY: String = "record_construction_direct_material_buy"
const EVENT_RETIRE_FLEETS_FOR_REORG: String = "retire_fleets_for_reorg"
const EVENT_CREW_WAGES: String = "record_crew_wages"
const EVENT_MUNICIPAL_DONATION: String = "record_municipal_donation"
const EVENT_REGIME_TRIBUTE: String = "record_regime_tribute"
const EVENT_TREASURY_TRIBUTE: String = "record_treasury_tribute"
const EVENT_OFFICIAL_PROCUREMENT_DIRECT_BUY: String = "record_official_procurement_direct_buy"
const EVENT_SAILOR_RECRUITMENT: String = "record_sailor_recruitment"
const EVENT_ARMORY_WAREHOUSE_PULL: String = "record_armory_warehouse_pull"
const EVENT_ARMORY_MARKET_BUY: String = "record_armory_market_buy"
const EVENT_PIRATE_RANSOM: String = "record_pirate_ransom"
const EVENT_COMBAT_CARGO_LOSS: String = "record_combat_cargo_loss"
const EVENT_NAVAL_BOUNTY: String = "record_naval_bounty"
const EVENT_RETIRE_FLEET_BUCKET: String = "retire_fleet_bucket"
const EVENT_PROPERTY_ACQUISITION: String = "record_property_acquisition"
const EVENT_GOVERNOR_DIVIDEND: String = "record_governor_dividend"

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_UNKNOWN_EVENT: String = "UnknownAccountingEventError"


static func _fail_res(err_msg: String) -> Dictionary:
	Int128Math._fail(err_msg)
	return {"ok": false, "error": err_msg}


## 解析帳戶識別 [type_str, entity_id] 或 "type:entity_id" 為標準化字典；失敗回空字典。
static func _parse_acct_ref(raw_acct: Variant) -> Dictionary:
	if raw_acct is Array:
		var arr: Array = raw_acct
		if arr.size() == ACCT_PAIR_SIZE:
			var t_str: String = String(arr[0])
			var e_str: String = String(arr[1])
			if t_str != "" and e_str != "":
				return {
					"key": "%s%s%s" % [t_str, KEY_SEP, e_str],
					"ref": [t_str, e_str],
					"type": t_str,
					"entity_id": e_str,
				}
	elif typeof(raw_acct) == TYPE_STRING:
		var s: String = raw_acct
		var idx: int = s.find(KEY_SEP)
		if idx > 0 and idx < s.length() - 1:
			var t2: String = s.substr(0, idx)
			var e2: String = s.substr(idx + 1)
			return {
				"key": s,
				"ref": [t2, e2],
				"type": t2,
				"entity_id": e2,
			}
	return {}


## 解析數字／BigFrac／IntFrac 為 [num_big, den_big]；失敗回空陣列。
static func _parse_bf(v: Variant) -> Array:
	if v is PackedInt64Array:
		return BigFrac.from_int_frac(v)
	if typeof(v) == TYPE_INT:
		return BigFrac.from_int(v)
	if v is Array:
		var arr: Array = v
		if BigFrac.is_valid(arr):
			return arr
		if arr.size() == ACCT_PAIR_SIZE:
			return BigFrac.from_text_pair(arr)
	return BigFrac.from_variant(v)


static func _ref_from_ledger(led: Ledger, idx: int) -> Array:
	return [Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(idx)], led.account_entity_of(idx)]


static func _acct_key_from_ledger(led: Ledger, idx: int) -> String:
	return "%s%s%s" % [Ledger.ACCOUNT_TYPE_VALUES[led.account_type_of(idx)], KEY_SEP, led.account_entity_of(idx)]


static func _sorted_keys_by_acct_ref(keys: Array, ref_map: Dictionary) -> Array:
	var copy: Array = keys.duplicate()
	copy.sort_custom(func(ka: Variant, kb: Variant) -> bool:
		var sa: String = String(ka)
		var sb: String = String(kb)
		var ra: Array = ref_map[sa]
		var rb: Array = ref_map[sb]
		if ra[0] != rb[0]:
			return String(ra[0]) < String(rb[0])
		return String(ra[1]) < String(rb[1]))
	return copy


# ---------------------------------------------------------------- Inner Classes

## 純整數（零 float）金額與百分比排版器（供 PnLBucket、對帳摘要與未來 UI 共用）。
class PureFormat:
	static func _parse_bf_local(v: Variant) -> Array:
		if v is PackedInt64Array:
			return BigFrac.from_int_frac(v)
		if typeof(v) == TYPE_INT:
			return BigFrac.from_int(v)
		if v is Array:
			var arr: Array = v
			if BigFrac.is_valid(arr):
				return arr
			if arr.size() == ACCT_PAIR_SIZE:
				return BigFrac.from_text_pair(arr)
		return BigFrac.from_variant(v)

	static func format_big_frac_decimal(bf: Variant, decimals: int = DEFAULT_FORMAT_DECIMALS) -> String:
		if bf == null or (bf is Array and (bf as Array).is_empty()):
			return "-"
		var parsed: Array = _parse_bf_local(bf)
		if parsed.is_empty():
			return "-"
		var dec: int = maxi(0, decimals)
		var neg: bool = BigFrac.sign_of(parsed) < 0
		var num_abs: PackedInt64Array = BigInt.abs_of(parsed[BigFrac.NUM])
		var den_big: PackedInt64Array = parsed[BigFrac.DEN]
		var scale_big: PackedInt64Array = BigInt.pow_int(BigInt.from_int(TEN_INT), dec)
		var scaled_num: PackedInt64Array = BigInt.mul(num_abs, scale_big)
		var dm: Array = BigInt.divmod_floor(scaled_num, den_big)
		var q_big: PackedInt64Array = dm[0]
		var r_big: PackedInt64Array = dm[1]
		var twice_r: PackedInt64Array = BigInt.add(r_big, r_big)
		if BigInt.cmp(twice_r, den_big) >= 0:
			q_big = BigInt.add(q_big, BigInt.from_int(1))
		var digits: String = BigInt.to_text(q_big)
		if BigInt.is_zero(q_big):
			neg = false
		var prefix: String = "-" if neg else ""
		if dec == 0:
			return prefix + digits
		if digits.length() <= dec:
			digits = "0".repeat(dec - digits.length() + 1) + digits
		var split_pos: int = digits.length() - dec
		return "%s%s.%s" % [prefix, digits.substr(0, split_pos), digits.substr(split_pos)]

	static func format_money_raw(raw: int, money_scale: int, decimals: int = DEFAULT_FORMAT_DECIMALS) -> String:
		if money_scale <= 0:
			return "-"
		var bf: Array = BigFrac.make_ints(raw, money_scale)
		return format_big_frac_decimal(bf, decimals)

	static func format_big_frac_pct(bf: Variant, decimals: int = DEFAULT_FORMAT_DECIMALS) -> String:
		if bf == null or (bf is Array and (bf as Array).is_empty()):
			return "-"
		var parsed: Array = _parse_bf_local(bf)
		if parsed.is_empty():
			return "-"
		var pct_bf: Array = BigFrac.mul(parsed, BigFrac.from_int(PERCENT_MULTIPLIER))
		return format_big_frac_decimal(pct_bf, decimals) + "%"


## 純整數（零 float）將 BigFrac 轉為固定小數位十進位字串（採四捨五入半進位）。
static func format_big_frac_decimal(bf: Variant, decimals: int = DEFAULT_FORMAT_DECIMALS) -> String:
	return PureFormat.format_big_frac_decimal(bf, decimals)


## 純整數（零 float）將最小貨幣單位 raw 轉為固定小數位金額字串。
static func format_money_raw(raw: int, money_scale: int, decimals: int = DEFAULT_FORMAT_DECIMALS) -> String:
	return PureFormat.format_money_raw(raw, money_scale, decimals)


## 純整數（零 float）將比率 BigFrac 轉為百分比字串（例如 "12.34%"；空比率回 "-"）。
static func format_big_frac_pct(bf: Variant, decimals: int = DEFAULT_FORMAT_DECIMALS) -> String:
	return PureFormat.format_big_frac_pct(bf, decimals)

## 單一實體錢包、船隊或已結清歷史歸檔桶之 O(1) 整數損益累計器（對齊 accounting.py PnLBucket）。
class PnLBucket:
	var sales_revenue_raw: int = 0
	var repair_income_raw: int = 0
	var shipbuilding_income_raw: int = 0
	var lighterage_income_raw: int = 0
	var rent_income_raw: int = 0
	var city_tax_income_raw: int = 0
	var gov_tax_income_raw: int = 0
	var land_rent_income_raw: int = 0

	var cogs_raw: int = 0

	var trade_tax_raw: int = 0
	var crew_wages_raw: int = 0
	var ship_repair_raw: int = 0
	var lighterage_fee_raw: int = 0
	var workshop_wages_raw: int = 0
	var land_rent_raw: int = 0
	var sailor_recruitment_raw: int = 0
	var armory_supply_raw: int = 0

	var capex_ship_purchase_raw: int = 0
	var capex_construction_cash_raw: int = 0
	var capex_construction_materials_raw: int = 0
	var capex_housing_raw: int = 0
	var capex_workshop_raw: int = 0
	var capex_property_acquisition_raw: int = 0

	var non_operating_net_raw: int = 0
	var non_operating_expense_raw: int = 0
	var pirate_ransom_raw: int = 0
	var combat_cargo_loss_raw: int = 0
	var naval_bounty_income_raw: int = 0
	var property_disposal_income_raw: int = 0
	var governor_dividend_income_raw: int = 0

	func total_revenue_raw() -> int:
		return (
			sales_revenue_raw
			+ repair_income_raw
			+ shipbuilding_income_raw
			+ lighterage_income_raw
			+ rent_income_raw
			+ city_tax_income_raw
			+ gov_tax_income_raw
			+ land_rent_income_raw
		)

	func gross_profit_raw() -> int:
		return total_revenue_raw() - cogs_raw

	func total_opex_raw() -> int:
		return (
			trade_tax_raw
			+ crew_wages_raw
			+ ship_repair_raw
			+ lighterage_fee_raw
			+ workshop_wages_raw
			+ land_rent_raw
			+ sailor_recruitment_raw
			+ armory_supply_raw
		)

	func operating_net_profit_raw() -> int:
		return gross_profit_raw() - total_opex_raw()

	func total_capex_raw() -> int:
		return (
			capex_ship_purchase_raw
			+ capex_construction_cash_raw
			+ capex_construction_materials_raw
			+ capex_property_acquisition_raw
		)

	func gross_margin_ratio_big() -> Array:
		var rev: int = total_revenue_raw()
		if rev <= 0:
			return []
		return BigFrac.make_ints(gross_profit_raw(), rev)

	func operating_net_margin_ratio_big() -> Array:
		var rev: int = total_revenue_raw()
		if rev <= 0:
			return []
		return BigFrac.make_ints(operating_net_profit_raw(), rev)

	func has_any_activity() -> bool:
		return (
			sales_revenue_raw != 0
			or repair_income_raw != 0
			or shipbuilding_income_raw != 0
			or lighterage_income_raw != 0
			or rent_income_raw != 0
			or city_tax_income_raw != 0
			or gov_tax_income_raw != 0
			or land_rent_income_raw != 0
			or cogs_raw != 0
			or trade_tax_raw != 0
			or crew_wages_raw != 0
			or ship_repair_raw != 0
			or lighterage_fee_raw != 0
			or workshop_wages_raw != 0
			or land_rent_raw != 0
			or sailor_recruitment_raw != 0
			or armory_supply_raw != 0
			or capex_ship_purchase_raw != 0
			or capex_construction_cash_raw != 0
			or capex_construction_materials_raw != 0
			or capex_housing_raw != 0
			or capex_workshop_raw != 0
			or capex_property_acquisition_raw != 0
			or non_operating_net_raw != 0
			or non_operating_expense_raw != 0
			or pirate_ransom_raw != 0
			or combat_cargo_loss_raw != 0
			or naval_bounty_income_raw != 0
			or property_disposal_income_raw != 0
			or governor_dividend_income_raw != 0
		)

	func add_from(other: PnLBucket) -> void:
		sales_revenue_raw += other.sales_revenue_raw
		repair_income_raw += other.repair_income_raw
		shipbuilding_income_raw += other.shipbuilding_income_raw
		lighterage_income_raw += other.lighterage_income_raw
		rent_income_raw += other.rent_income_raw
		city_tax_income_raw += other.city_tax_income_raw
		gov_tax_income_raw += other.gov_tax_income_raw
		land_rent_income_raw += other.land_rent_income_raw
		cogs_raw += other.cogs_raw
		trade_tax_raw += other.trade_tax_raw
		crew_wages_raw += other.crew_wages_raw
		ship_repair_raw += other.ship_repair_raw
		lighterage_fee_raw += other.lighterage_fee_raw
		workshop_wages_raw += other.workshop_wages_raw
		land_rent_raw += other.land_rent_raw
		sailor_recruitment_raw += other.sailor_recruitment_raw
		armory_supply_raw += other.armory_supply_raw
		capex_ship_purchase_raw += other.capex_ship_purchase_raw
		capex_construction_cash_raw += other.capex_construction_cash_raw
		capex_construction_materials_raw += other.capex_construction_materials_raw
		capex_housing_raw += other.capex_housing_raw
		capex_workshop_raw += other.capex_workshop_raw
		capex_property_acquisition_raw += other.capex_property_acquisition_raw
		non_operating_net_raw += other.non_operating_net_raw
		non_operating_expense_raw += other.non_operating_expense_raw
		pirate_ransom_raw += other.pirate_ransom_raw
		combat_cargo_loss_raw += other.combat_cargo_loss_raw
		naval_bounty_income_raw += other.naval_bounty_income_raw
		property_disposal_income_raw += other.property_disposal_income_raw
		governor_dividend_income_raw += other.governor_dividend_income_raw

	func copy_bucket() -> PnLBucket:
		var out: PnLBucket = PnLBucket.new()
		out.add_from(self)
		return out

	func reset() -> void:
		sales_revenue_raw = 0
		repair_income_raw = 0
		shipbuilding_income_raw = 0
		lighterage_income_raw = 0
		rent_income_raw = 0
		city_tax_income_raw = 0
		gov_tax_income_raw = 0
		land_rent_income_raw = 0
		cogs_raw = 0
		trade_tax_raw = 0
		crew_wages_raw = 0
		ship_repair_raw = 0
		lighterage_fee_raw = 0
		workshop_wages_raw = 0
		land_rent_raw = 0
		sailor_recruitment_raw = 0
		armory_supply_raw = 0
		capex_ship_purchase_raw = 0
		capex_construction_cash_raw = 0
		capex_construction_materials_raw = 0
		capex_housing_raw = 0
		capex_workshop_raw = 0
		capex_property_acquisition_raw = 0
		non_operating_net_raw = 0
		non_operating_expense_raw = 0
		pirate_ransom_raw = 0
		combat_cargo_loss_raw = 0
		naval_bounty_income_raw = 0
		property_disposal_income_raw = 0
		governor_dividend_income_raw = 0

	func to_exact_dict(money_scale: int, include_extended: bool = false) -> Dictionary:
		var gm: Array = gross_margin_ratio_big()
		var nm: Array = operating_net_margin_ratio_big()
		var tot_rev: int = total_revenue_raw()
		var gp: int = gross_profit_raw()
		var opex: int = total_opex_raw()
		var op_net: int = operating_net_profit_raw()
		var capex: int = total_capex_raw()
		var pct_mult: Array = BigFrac.from_int(PERCENT_MULTIPLIER)
		var gm_pct_pair: Variant = BigFrac.to_text_pair(BigFrac.mul(gm, pct_mult)) if not gm.is_empty() else null
		var nm_pct_pair: Variant = BigFrac.to_text_pair(BigFrac.mul(nm, pct_mult)) if not nm.is_empty() else null
		var payload: Dictionary = {
			"total_revenue_raw": tot_rev,
			"sales_revenue_raw": sales_revenue_raw,
			"repair_income_raw": repair_income_raw,
			"shipbuilding_income_raw": shipbuilding_income_raw,
			"lighterage_income_raw": lighterage_income_raw,
			"rent_income_raw": rent_income_raw,
			"city_tax_income_raw": city_tax_income_raw,
			"gov_tax_income_raw": gov_tax_income_raw,
			"cogs_raw": cogs_raw,
			"gross_profit_raw": gp,
			"gross_margin_pct_pair": gm_pct_pair,
			"total_opex_raw": opex,
			"trade_tax_raw": trade_tax_raw,
			"crew_wages_raw": crew_wages_raw,
			"ship_repair_raw": ship_repair_raw,
			"lighterage_fee_raw": lighterage_fee_raw,
			"workshop_wages_raw": workshop_wages_raw,
			"land_rent_raw": land_rent_raw,
			"operating_net_profit_raw": op_net,
			"operating_net_margin_pct_pair": nm_pct_pair,
			"total_capex_raw": capex,
			"capex_ship_purchase_raw": capex_ship_purchase_raw,
			"capex_construction_cash_raw": capex_construction_cash_raw,
			"capex_construction_materials_raw": capex_construction_materials_raw,
			"non_operating_net_raw": non_operating_net_raw,
			"non_operating_expense_raw": non_operating_expense_raw,
			"total_revenue_text": PureFormat.format_money_raw(tot_rev, money_scale),
			"cogs_text": PureFormat.format_money_raw(cogs_raw, money_scale),
			"gross_profit_text": PureFormat.format_money_raw(gp, money_scale),
			"total_opex_text": PureFormat.format_money_raw(opex, money_scale),
			"operating_net_profit_text": PureFormat.format_money_raw(op_net, money_scale),
			"total_capex_text": PureFormat.format_money_raw(capex, money_scale),
			"gross_margin_pct_text": PureFormat.format_big_frac_pct(gm),
			"operating_net_margin_pct_text": PureFormat.format_big_frac_pct(nm),
		}
		if include_extended or land_rent_income_raw != 0 or capex_housing_raw != 0 or capex_workshop_raw != 0:
			payload["land_rent_income_raw"] = land_rent_income_raw
			payload["capex_housing_raw"] = capex_housing_raw
			payload["capex_workshop_raw"] = capex_workshop_raw
			payload["land_rent_income_text"] = PureFormat.format_money_raw(land_rent_income_raw, money_scale)
			payload["land_rent_text"] = PureFormat.format_money_raw(land_rent_raw, money_scale)
			payload["rent_income_text"] = PureFormat.format_money_raw(rent_income_raw, money_scale)
			payload["city_tax_income_text"] = PureFormat.format_money_raw(city_tax_income_raw, money_scale)
			payload["capex_housing_text"] = PureFormat.format_money_raw(capex_housing_raw, money_scale)
			payload["capex_workshop_text"] = PureFormat.format_money_raw(capex_workshop_raw, money_scale)
		if sailor_recruitment_raw != 0 or armory_supply_raw != 0 or pirate_ransom_raw != 0 or combat_cargo_loss_raw != 0 or naval_bounty_income_raw != 0:
			payload["sailor_recruitment_raw"] = sailor_recruitment_raw
			payload["armory_supply_raw"] = armory_supply_raw
			payload["pirate_ransom_raw"] = pirate_ransom_raw
			payload["combat_cargo_loss_raw"] = combat_cargo_loss_raw
			payload["naval_bounty_income_raw"] = naval_bounty_income_raw
		if include_extended or capex_property_acquisition_raw != 0 or property_disposal_income_raw != 0:
			payload["capex_property_acquisition_raw"] = capex_property_acquisition_raw
			payload["property_disposal_income_raw"] = property_disposal_income_raw
		if include_extended or governor_dividend_income_raw != 0:
			payload["governor_dividend_income_raw"] = governor_dividend_income_raw
		return payload

	func export_save_state() -> Dictionary:
		return {
			"sales_revenue_raw": sales_revenue_raw,
			"repair_income_raw": repair_income_raw,
			"shipbuilding_income_raw": shipbuilding_income_raw,
			"lighterage_income_raw": lighterage_income_raw,
			"rent_income_raw": rent_income_raw,
			"city_tax_income_raw": city_tax_income_raw,
			"gov_tax_income_raw": gov_tax_income_raw,
			"land_rent_income_raw": land_rent_income_raw,
			"cogs_raw": cogs_raw,
			"trade_tax_raw": trade_tax_raw,
			"crew_wages_raw": crew_wages_raw,
			"ship_repair_raw": ship_repair_raw,
			"lighterage_fee_raw": lighterage_fee_raw,
			"workshop_wages_raw": workshop_wages_raw,
			"land_rent_raw": land_rent_raw,
			"sailor_recruitment_raw": sailor_recruitment_raw,
			"armory_supply_raw": armory_supply_raw,
			"capex_ship_purchase_raw": capex_ship_purchase_raw,
			"capex_construction_cash_raw": capex_construction_cash_raw,
			"capex_construction_materials_raw": capex_construction_materials_raw,
			"capex_housing_raw": capex_housing_raw,
			"capex_workshop_raw": capex_workshop_raw,
			"capex_property_acquisition_raw": capex_property_acquisition_raw,
			"non_operating_net_raw": non_operating_net_raw,
			"non_operating_expense_raw": non_operating_expense_raw,
			"pirate_ransom_raw": pirate_ransom_raw,
			"combat_cargo_loss_raw": combat_cargo_loss_raw,
			"naval_bounty_income_raw": naval_bounty_income_raw,
			"property_disposal_income_raw": property_disposal_income_raw,
			"governor_dividend_income_raw": governor_dividend_income_raw,
		}

	static func restore_save_state(st: Dictionary) -> PnLBucket:
		var b := PnLBucket.new()
		b.sales_revenue_raw = int(st["sales_revenue_raw"])
		b.repair_income_raw = int(st["repair_income_raw"])
		b.shipbuilding_income_raw = int(st["shipbuilding_income_raw"])
		b.lighterage_income_raw = int(st["lighterage_income_raw"])
		b.rent_income_raw = int(st["rent_income_raw"])
		b.city_tax_income_raw = int(st["city_tax_income_raw"])
		b.gov_tax_income_raw = int(st["gov_tax_income_raw"])
		b.land_rent_income_raw = int(st["land_rent_income_raw"])
		b.cogs_raw = int(st["cogs_raw"])
		b.trade_tax_raw = int(st["trade_tax_raw"])
		b.crew_wages_raw = int(st["crew_wages_raw"])
		b.ship_repair_raw = int(st["ship_repair_raw"])
		b.lighterage_fee_raw = int(st["lighterage_fee_raw"])
		b.workshop_wages_raw = int(st["workshop_wages_raw"])
		b.land_rent_raw = int(st["land_rent_raw"])
		b.sailor_recruitment_raw = int(st.get("sailor_recruitment_raw", 0))
		b.armory_supply_raw = int(st.get("armory_supply_raw", 0))
		b.capex_ship_purchase_raw = int(st["capex_ship_purchase_raw"])
		b.capex_construction_cash_raw = int(st["capex_construction_cash_raw"])
		b.capex_construction_materials_raw = int(st["capex_construction_materials_raw"])
		b.capex_housing_raw = int(st["capex_housing_raw"])
		b.capex_workshop_raw = int(st["capex_workshop_raw"])
		b.capex_property_acquisition_raw = int(st.get("capex_property_acquisition_raw", 0))
		b.non_operating_net_raw = int(st["non_operating_net_raw"])
		b.non_operating_expense_raw = int(st["non_operating_expense_raw"])
		b.pirate_ransom_raw = int(st.get("pirate_ransom_raw", 0))
		b.combat_cargo_loss_raw = int(st.get("combat_cargo_loss_raw", 0))
		b.naval_bounty_income_raw = int(st.get("naval_bounty_income_raw", 0))
		b.property_disposal_income_raw = int(st.get("property_disposal_income_raw", 0))
		b.governor_dividend_income_raw = int(st.get("governor_dividend_income_raw", 0))
		return b


## 工坊群組（owner × city × recipe）O(1) 內部轉移價管理損益桶（對齊 WorkshopGroupPnLBucket）。
class WorkshopGroupPnLBucket:
	var owner_account_ref: Array = []
	var owner_key: String = ""
	var city_id: String = ""
	var recipe_id: String = ""
	var output_good_id: String = ""
	var internal_output_value_raw: int = 0
	var internal_input_cost_raw: int = 0
	var wages_paid_raw: int = 0
	var land_rent_raw: int = 0
	var mothball_maintenance_raw: int = 0
	var output_qty_raw: int = 0
	var workshop_days: int = 0
	var producing_days: int = 0
	var locked_worker_days: int = 0
	var max_worker_days: int = 0
	var _day_out_raw: int = 0
	var _day_in_raw: Dictionary = {}

	func _init(
			p_owner_ref: Array = [],
			p_owner_key: String = "",
			p_city_id: String = "",
			p_recipe_id: String = "",
			p_output_good_id: String = "") -> void:
		owner_account_ref = p_owner_ref
		owner_key = p_owner_key
		city_id = p_city_id
		recipe_id = p_recipe_id
		output_good_id = p_output_good_id

	func gross_profit_raw() -> int:
		return internal_output_value_raw - internal_input_cost_raw

	func net_profit_raw() -> int:
		return gross_profit_raw() - wages_paid_raw - land_rent_raw - mothball_maintenance_raw

	func gross_margin_ratio_big() -> Array:
		if internal_output_value_raw <= 0:
			return []
		return BigFrac.make_ints(gross_profit_raw(), internal_output_value_raw)

	func net_margin_ratio_big() -> Array:
		if internal_output_value_raw <= 0:
			return []
		return BigFrac.make_ints(net_profit_raw(), internal_output_value_raw)

	func to_exact_dict(money_scale: int, qty_scale: int) -> Dictionary:
		var gm: Array = gross_margin_ratio_big()
		var nm: Array = net_margin_ratio_big()
		var gp: int = gross_profit_raw()
		var np_v: int = net_profit_raw()
		var pct_mult: Array = BigFrac.from_int(PERCENT_MULTIPLIER)
		var payload: Dictionary = {
			"owner": owner_key,
			"owner_account": owner_account_ref.duplicate(),
			"city_id": city_id,
			"recipe_id": recipe_id,
			"output_good_id": output_good_id,
			"internal_output_value_raw": internal_output_value_raw,
			"internal_input_cost_raw": internal_input_cost_raw,
			"gross_profit_raw": gp,
			"wages_paid_raw": wages_paid_raw,
			"net_profit_raw": np_v,
			"output_qty_raw": output_qty_raw,
			"workshop_days": workshop_days,
			"producing_days": producing_days,
			"locked_worker_days": locked_worker_days,
			"max_worker_days": max_worker_days,
			"gross_margin_pct_pair": BigFrac.to_text_pair(BigFrac.mul(gm, pct_mult)) if not gm.is_empty() else null,
			"net_margin_pct_pair": BigFrac.to_text_pair(BigFrac.mul(nm, pct_mult)) if not nm.is_empty() else null,
			"internal_output_value_text": PureFormat.format_money_raw(internal_output_value_raw, money_scale),
			"internal_input_cost_text": PureFormat.format_money_raw(internal_input_cost_raw, money_scale),
			"gross_profit_text": PureFormat.format_money_raw(gp, money_scale),
			"wages_paid_text": PureFormat.format_money_raw(wages_paid_raw, money_scale),
			"net_profit_text": PureFormat.format_money_raw(np_v, money_scale),
			"output_qty_text": PureFormat.format_money_raw(output_qty_raw, qty_scale),
		}
		if land_rent_raw > 0:
			payload["land_rent_raw"] = land_rent_raw
			payload["land_rent_text"] = PureFormat.format_money_raw(land_rent_raw, money_scale)
		return payload

	func export_save_state() -> Dictionary:
		return {
			"owner_account_ref": [String(owner_account_ref[0]), String(owner_account_ref[1])],
			"owner_key": owner_key,
			"city_id": city_id,
			"recipe_id": recipe_id,
			"output_good_id": output_good_id,
			"internal_output_value_raw": internal_output_value_raw,
			"internal_input_cost_raw": internal_input_cost_raw,
			"wages_paid_raw": wages_paid_raw,
			"land_rent_raw": land_rent_raw,
			"mothball_maintenance_raw": mothball_maintenance_raw,
			"output_qty_raw": output_qty_raw,
			"workshop_days": workshop_days,
			"producing_days": producing_days,
			"locked_worker_days": locked_worker_days,
			"max_worker_days": max_worker_days,
			"day_out_raw": _day_out_raw,
			"day_in_raw": _day_in_raw.duplicate(true),
		}

	static func restore_save_state(st: Dictionary) -> WorkshopGroupPnLBucket:
		var oa: Array = st["owner_account_ref"]
		var g := WorkshopGroupPnLBucket.new(
			[String(oa[0]), String(oa[1])],
			String(st["owner_key"]),
			String(st["city_id"]),
			String(st["recipe_id"]),
			String(st["output_good_id"])
		)
		g.internal_output_value_raw = int(st["internal_output_value_raw"])
		g.internal_input_cost_raw = int(st["internal_input_cost_raw"])
		g.wages_paid_raw = int(st["wages_paid_raw"])
		g.land_rent_raw = int(st["land_rent_raw"])
		g.mothball_maintenance_raw = int(st["mothball_maintenance_raw"])
		g.output_qty_raw = int(st["output_qty_raw"])
		g.workshop_days = int(st["workshop_days"])
		g.producing_days = int(st["producing_days"])
		g.locked_worker_days = int(st["locked_worker_days"])
		g.max_worker_days = int(st["max_worker_days"])
		g._day_out_raw = int(st["day_out_raw"])
		g._day_in_raw = (st["day_in_raw"] as Dictionary).duplicate(true)
		return g


class WorkshopTierStats:
	var bucket: PnLBucket = PnLBucket.new()
	var workshop_days: int = 0

	func export_save_state() -> Dictionary:
		return {"bucket": bucket.export_save_state(), "workshop_days": workshop_days}

	static func restore_save_state(st: Dictionary) -> WorkshopTierStats:
		var ws := WorkshopTierStats.new()
		ws.bucket = PnLBucket.restore_save_state(st["bucket"] as Dictionary)
		ws.workshop_days = int(st["workshop_days"])
		return ws


class HousingZoneStats:
	var rent_raw: int = 0
	var land_rent_raw: int = 0
	var building_days: int = 0
	var bed_days: int = 0

	func export_save_state() -> Dictionary:
		return {
			"rent_raw": rent_raw,
			"land_rent_raw": land_rent_raw,
			"building_days": building_days,
			"bed_days": bed_days,
		}

	static func restore_save_state(st: Dictionary) -> HousingZoneStats:
		var hz := HousingZoneStats.new()
		hz.rent_raw = int(st["rent_raw"])
		hz.land_rent_raw = int(st["land_rent_raw"])
		hz.building_days = int(st["building_days"])
		hz.bed_days = int(st["bed_days"])
		return hz


# ---------------------------------------------------------------- 實例狀態與建構

var _money_scale: int = 1
var _qty_scale: int = 1
var _housing_standard_capex_raw: int = 0
var _housing_standard_beds: int = 0
var _workshop_standard_capex_by_tier_raw: Dictionary = {}
var _days_per_year: int = DEFAULT_DAYS_PER_YEAR
var is_valid: bool = true

var _acct_refs: Dictionary = {}
var _account_buckets: Dictionary = {}
var _city_buckets: Dictionary = {}
var _city_lord_buckets: Dictionary = {}
var _city_treasury_buckets: Dictionary = {}
var _gov_buckets: Dictionary = {}
var _trader_buckets: Dictionary = {}
var _fleet_buckets: Dictionary = {}
var _fleet_owners: Dictionary = {}
var _retired_fleet_buckets: Dictionary = {}
var _owner_non_fleet_buckets: Dictionary = {}
var _city_lord_workshop_buckets: Dictionary = {}
var _city_lord_housing_buckets: Dictionary = {}
var _workshop_tier_stats: Dictionary = {}
var _housing_zone_stats: Dictionary = {}
var _city_housing_stats: Dictionary = {}
var _trader_fleet_cap_days_raw: int = 0
var _sim_days_recorded: int = 0
var _workshop_group_buckets: Dictionary = {}
var _city_default_ws_groups: Dictionary = {}
var _initial_inventory_raw: Dictionary = {}


func _init(
		p_money_scale: int,
		p_qty_scale: int,
		p_housing_standard_capex_raw: int = 0,
		p_housing_standard_beds: int = 0,
		p_workshop_standard_capex_by_tier_raw: Variant = null,
		p_days_per_year: int = DEFAULT_DAYS_PER_YEAR) -> void:
	if p_money_scale < 1 or p_qty_scale < 1 or p_days_per_year < 1:
		is_valid = false
		Int128Math._fail(ERR_VALUE)
		return
	_money_scale = p_money_scale
	_qty_scale = p_qty_scale
	_housing_standard_capex_raw = p_housing_standard_capex_raw
	_housing_standard_beds = p_housing_standard_beds
	_days_per_year = p_days_per_year
	if p_workshop_standard_capex_by_tier_raw is Dictionary:
		for k in (p_workshop_standard_capex_by_tier_raw as Dictionary):
			_workshop_standard_capex_by_tier_raw[int(k)] = int((p_workshop_standard_capex_by_tier_raw as Dictionary)[k])


static func create(
		p_money_scale: int,
		p_qty_scale: int,
		p_housing_standard_capex_raw: int = 0,
		p_housing_standard_beds: int = 0,
		p_workshop_standard_capex_by_tier_raw: Variant = null,
		p_days_per_year: int = DEFAULT_DAYS_PER_YEAR) -> Dictionary:
	Int128Math.clear_error()
	var inst: Variant = new(
		p_money_scale, p_qty_scale, p_housing_standard_capex_raw,
		p_housing_standard_beds, p_workshop_standard_capex_by_tier_raw, p_days_per_year)
	if not inst.is_valid:
		return _fail_res(Int128Math.take_error())
	return {"ok": true, "engine": inst}


func money_scale() -> int:
	return _money_scale


func qty_scale() -> int:
	return _qty_scale


# ---------------------------------------------------------------- 內部桶定位

func _acct_bucket_parsed(p: Dictionary) -> PnLBucket:
	var key: String = p["key"]
	var t_str: String = p["type"]
	var e_str: String = p["entity_id"]
	if not _acct_refs.has(key):
		_acct_refs[key] = [t_str, e_str]
	var b: Variant = _account_buckets.get(key, null)
	if b == null:
		b = PnLBucket.new()
		_account_buckets[key] = b
	if t_str == ACCT_TRADER:
		if not _trader_buckets.has(e_str):
			_trader_buckets[e_str] = b
	elif t_str == ACCT_CITY:
		if not _city_buckets.has(e_str):
			_city_buckets[e_str] = b
	elif t_str == ACCT_CITY_LORD:
		if not _city_lord_buckets.has(e_str):
			_city_lord_buckets[e_str] = b
	elif t_str == ACCT_CITY_TREASURY:
		if not _city_treasury_buckets.has(e_str):
			_city_treasury_buckets[e_str] = b
	elif t_str == ACCT_GOV:
		if not _gov_buckets.has(e_str):
			_gov_buckets[e_str] = b
	return b as PnLBucket


func _acct_bucket_by_key_or_parsed(raw_acct: Variant) -> Variant:
	var p: Dictionary = _parse_acct_ref(raw_acct)
	if p.is_empty():
		return null
	return _acct_bucket_parsed(p)


func _lord_ws_bucket_parsed(p: Dictionary) -> PnLBucket:
	var key: String = p["key"]
	if not _acct_refs.has(key):
		_acct_refs[key] = [p["type"], p["entity_id"]]
	if not _city_lord_workshop_buckets.has(key):
		_city_lord_workshop_buckets[key] = PnLBucket.new()
	return _city_lord_workshop_buckets[key]


func _lord_housing_bucket_parsed(p: Dictionary) -> PnLBucket:
	var key: String = p["key"]
	if not _acct_refs.has(key):
		_acct_refs[key] = [p["type"], p["entity_id"]]
	if not _city_lord_housing_buckets.has(key):
		_city_lord_housing_buckets[key] = PnLBucket.new()
	return _city_lord_housing_buckets[key]


func _non_fleet_bucket_parsed(p: Dictionary) -> Variant:
	var t_str: String = p["type"]
	if t_str != ACCT_TRADER and t_str != ACCT_PLAYER:
		return null
	var key: String = p["key"]
	if not _acct_refs.has(key):
		_acct_refs[key] = [t_str, p["entity_id"]]
	if not _owner_non_fleet_buckets.has(key):
		_owner_non_fleet_buckets[key] = PnLBucket.new()
	return _owner_non_fleet_buckets[key]


func _fleet_or_non_fleet_bucket(owner_p: Dictionary, fleet_id: Variant) -> Variant:
	if fleet_id != null:
		var fid: String = String(fleet_id)
		var fb: Variant = _fleet_buckets.get(fid, null)
		if fb == null:
			fb = PnLBucket.new()
			_fleet_buckets[fid] = fb
			_fleet_owners[fid] = owner_p["key"]
			if not _acct_refs.has(owner_p["key"]):
				_acct_refs[owner_p["key"]] = [owner_p["type"], owner_p["entity_id"]]
		return fb
	return _non_fleet_bucket_parsed(owner_p)


func _ensure_group_bucket(
		city_grp_cache: Dictionary,
		other_groups: Dictionary,
		ws_owner_p: Dictionary,
		is_city_default: bool,
		city_id: String,
		recipe_id: String,
		output_good_id: String) -> WorkshopGroupPnLBucket:
	var owner_key: String = ws_owner_p["key"]
	var gb_key: String = "%s%s%s%s%s" % [owner_key, GROUP_SEP, city_id, GROUP_SEP, recipe_id]
	if is_city_default:
		if city_grp_cache.has(recipe_id):
			return city_grp_cache[recipe_id]
		var gb: Variant = _workshop_group_buckets.get(gb_key, null)
		if gb == null:
			gb = WorkshopGroupPnLBucket.new(ws_owner_p["ref"], owner_key, city_id, recipe_id, output_good_id)
			_workshop_group_buckets[gb_key] = gb
		city_grp_cache[recipe_id] = gb
		return gb as WorkshopGroupPnLBucket
	var og_key: String = "%s%s%s" % [owner_key, GROUP_SEP, recipe_id]
	if other_groups.has(og_key):
		return other_groups[og_key]
	var gb2: Variant = _workshop_group_buckets.get(gb_key, null)
	if gb2 == null:
		gb2 = WorkshopGroupPnLBucket.new(ws_owner_p["ref"], owner_key, city_id, recipe_id, output_good_id)
		_workshop_group_buckets[gb_key] = gb2
	other_groups[og_key] = gb2
	return gb2 as WorkshopGroupPnLBucket


# ---------------------------------------------------------------- 唯讀桶查詢

func account_bucket_of(raw_acct: Variant) -> PnLBucket:
	var p: Dictionary = _parse_acct_ref(raw_acct)
	if p.is_empty():
		return PnLBucket.new()
	var b: Variant = _account_buckets.get(p["key"], null)
	return (b as PnLBucket).copy_bucket() if b != null else PnLBucket.new()


func fleet_bucket_of(fleet_id: String) -> PnLBucket:
	var b: Variant = _fleet_buckets.get(fleet_id, null)
	return (b as PnLBucket).copy_bucket() if b != null else PnLBucket.new()


func retired_fleet_bucket_of(raw_acct: Variant) -> PnLBucket:
	var p: Dictionary = _parse_acct_ref(raw_acct)
	if p.is_empty():
		return PnLBucket.new()
	var b: Variant = _retired_fleet_buckets.get(p["key"], null)
	return (b as PnLBucket).copy_bucket() if b != null else PnLBucket.new()


func owner_non_fleet_bucket_of(raw_acct: Variant) -> PnLBucket:
	var p: Dictionary = _parse_acct_ref(raw_acct)
	if p.is_empty():
		return PnLBucket.new()
	var b: Variant = _owner_non_fleet_buckets.get(p["key"], null)
	return (b as PnLBucket).copy_bucket() if b != null else PnLBucket.new()


func city_lord_workshop_bucket_of(raw_acct: Variant) -> PnLBucket:
	var p: Dictionary = _parse_acct_ref(raw_acct)
	if p.is_empty():
		return PnLBucket.new()
	var b: Variant = _city_lord_workshop_buckets.get(p["key"], null)
	return (b as PnLBucket).copy_bucket() if b != null else PnLBucket.new()


func city_lord_housing_bucket_of(raw_acct: Variant) -> PnLBucket:
	var p: Dictionary = _parse_acct_ref(raw_acct)
	if p.is_empty():
		return PnLBucket.new()
	var b: Variant = _city_lord_housing_buckets.get(p["key"], null)
	return (b as PnLBucket).copy_bucket() if b != null else PnLBucket.new()


func workshop_group_buckets() -> Dictionary:
	return _workshop_group_buckets.duplicate()


func workshop_group_buckets_for_output_good(output_good_id: String) -> Array:
	var matched: Array = []
	for gb in _workshop_group_buckets.values():
		var g_obj: WorkshopGroupPnLBucket = gb
		if g_obj.output_good_id == output_good_id:
			matched.append(g_obj)
	matched.sort_custom(func(a: WorkshopGroupPnLBucket, b: WorkshopGroupPnLBucket) -> bool:
		if a.city_id != b.city_id:
			return a.city_id < b.city_id
		if a.owner_account_ref[0] != b.owner_account_ref[0]:
			return String(a.owner_account_ref[0]) < String(b.owner_account_ref[0])
		if a.owner_account_ref[1] != b.owner_account_ref[1]:
			return String(a.owner_account_ref[1]) < String(b.owner_account_ref[1])
		return a.recipe_id < b.recipe_id)
	return matched


# ---------------------------------------------------------------- 基準擷取與無狀態事件分派

func _extract_fleets(ctx: Dictionary) -> Array:
	if ctx.has("fleets") and ctx["fleets"] is Array:
		return ctx["fleets"]
	if ctx.has("fleet_registry") and ctx["fleet_registry"] != null:
		return (ctx["fleet_registry"] as Object).call("list_fleets")
	return []


func _inventory_value_by_account(ctx: Dictionary) -> Dictionary:
	var totals: Dictionary = {}
	var city_accounts: Dictionary = ctx.get("city_accounts", {})
	var warehouses: Array = []
	if ctx.has("warehouses") and ctx["warehouses"] is Array:
		warehouses = ctx["warehouses"]
	elif ctx.has("warehouse_registry") and ctx["warehouse_registry"] != null:
		warehouses = (ctx["warehouse_registry"] as Object).call("list_warehouses")
	for wh_v in warehouses:
		var wh: Object = wh_v as Object
		var o_type: int = int(wh.get("owner_type"))
		var acct_key: String = ""
		if o_type == Warehouse.OwnerType.CITY:
			var cid: String = String(wh.get("city_id"))
			if city_accounts.has(cid):
				var cp: Dictionary = _parse_acct_ref(city_accounts[cid])
				acct_key = cp.get("key", "%s%s%s" % [ACCT_CITY, KEY_SEP, cid])
			else:
				acct_key = "%s%s%s" % [ACCT_CITY, KEY_SEP, cid]
		elif o_type == Warehouse.OwnerType.TRADER:
			var tid: String = String(wh.get("owner_id"))
			acct_key = "%s%s%s" % [ACCT_TRADER, KEY_SEP, tid]
		else:
			var oid: String = String(wh.get("owner_id"))
			acct_key = "%s%s%s" % [ACCT_PLAYER, KEY_SEP, oid]
		var val_raw: int = int(wh.call("total_accounting_inventory_value_raw"))
		totals[acct_key] = totals.get(acct_key, 0) + val_raw
	for fl_v in _extract_fleets(ctx):
		var fl: Object = fl_v as Object
		var op: Dictionary = _parse_acct_ref(fl.get("owner_account_ref"))
		var akey: String = op["key"]
		var ch: Object = fl.get("cargo_hold") as Object
		var c_val: int = int(ch.call("total_ex_tax_inventory_value_raw"))
		totals[akey] = totals.get(akey, 0) + c_val
	return totals


func capture_initial_baselines(ctx: Dictionary) -> void:
	_initial_inventory_raw = _inventory_value_by_account(ctx)
	var led: Variant = ctx.get("ledger", null)
	if led is Ledger:
		var ledger_obj: Ledger = led as Ledger
		for idx_v in ledger_obj.sorted_indices():
			var idx: int = int(idx_v)
			if ledger_obj.account_type_of(idx) != Ledger.AccountType.MARS_POOL:
				var p: Dictionary = _parse_acct_ref(_ref_from_ledger(ledger_obj, idx))
				_acct_bucket_parsed(p)
	for fl_v in _extract_fleets(ctx):
		var fl: Object = fl_v as Object
		var fid: String = String(fl.get("fleet_id"))
		var op: Dictionary = _parse_acct_ref(fl.get("owner_account_ref"))
		if not op.is_empty():
			_fleet_owners[fid] = op["key"]
			if not _acct_refs.has(op["key"]):
				_acct_refs[op["key"]] = op["ref"]
			if not _fleet_buckets.has(fid):
				_fleet_buckets[fid] = PnLBucket.new()


func add_initial_inventory_baseline(raw_owner: Variant, raw_value: int) -> void:
	if raw_value == 0:
		return
	var p: Dictionary = _parse_acct_ref(raw_owner)
	if p.is_empty() or p["type"] == ACCT_MARS_POOL:
		return
	var key: String = p["key"]
	_initial_inventory_raw[key] = _initial_inventory_raw.get(key, 0) + raw_value


## 統一分派無狀態 accounting_events 陣列（O(1) 歸集）；遇未知事件立即停下回報錯誤。
func consume_events(events: Array) -> Dictionary:
	for ev_v in events:
		if not (ev_v is Dictionary):
			return _fail_res(ERR_TYPE)
		var r: Dictionary = consume_event(ev_v as Dictionary)
		if not r.get("ok", false):
			return r
	return {"ok": true, "consumed_count": events.size()}


func consume_event(ev: Dictionary) -> Dictionary:
	var kind: String = String(ev.get("kind", ""))
	if kind == EVENT_MARKET_BUY:
		record_market_buy(
			ev["city_account"], ev["gov_account"], ev["buyer_account"], ev.get("fleet_id", null),
			int(ev["trade_amount_raw"]), int(ev["city_tax_raw"]), int(ev["gov_tax_raw"]),
			int(ev["city_cogs_raw"]), ev.get("city_tax_account", null))
		return {"ok": true}
	if kind == EVENT_MARKET_SELL:
		record_market_sell(
			ev["city_account"], ev["gov_account"], ev["seller_account"], ev.get("fleet_id", null),
			int(ev["trade_amount_raw"]), int(ev["city_tax_raw"]), int(ev["gov_tax_raw"]),
			int(ev["seller_cogs_raw"]), ev.get("city_tax_account", null))
		return {"ok": true}
	if kind == EVENT_BUY_ORDER_DELIVERY:
		record_buy_order_delivery(
			bool(ev["order_purpose_is_construction"]), ev["buyer_account"], ev["seller_account"],
			ev.get("fleet_id", null), ev["city_account"], ev["gov_account"],
			int(ev["gross_amount_raw"]), int(ev["city_tax_raw"]), int(ev["gov_tax_raw"]),
			int(ev["seller_cogs_raw"]), bool(ev.get("order_purpose_is_shipbuilding", false)),
			ev.get("construction_kind", null), bool(ev.get("order_purpose_is_official_procurement", false)))
		return {"ok": true}
	if kind == EVENT_SHIP_REPAIR:
		record_ship_repair(ev["payer_account"], String(ev["fleet_id"]), int(ev["net_paid_raw"]), ev["revenue_transfers"])
		return {"ok": true}
	if kind == EVENT_HARBOR_LIGHTERAGE:
		record_harbor_lighterage(ev["payer_account"], String(ev["fleet_id"]), int(ev["net_paid_raw"]), ev["revenue_transfers"])
		return {"ok": true}
	if kind == EVENT_SHIP_PURCHASE:
		record_ship_purchase(ev["owner_account"], String(ev["fleet_id"]), int(ev["cost_raw"]))
		return {"ok": true}
	if kind == EVENT_SHIPBUILDING_PREPAYMENT:
		record_shipbuilding_prepayment(
			ev["buyer_account"], ev.get("target_fleet_id", null), ev["dockyard_account"], int(ev["amount_raw"]))
		return {"ok": true}
	if kind == EVENT_SHIPYARD_DIRECT_BUY:
		record_shipyard_direct_material_buy(
			ev["city_account"], ev["buyer_account"], int(ev["trade_amount_raw"]), int(ev["city_cogs_raw"]))
		return {"ok": true}
	if kind == EVENT_OFFICIAL_PROCUREMENT_DIRECT_BUY:
		record_official_procurement_direct_buy(
			ev["city_account"], ev["gov_account"], int(ev["trade_amount_raw"]), int(ev["city_cogs_raw"]))
		return {"ok": true}
	if kind == EVENT_SHIPBUILDING_ORDNANCE:
		record_shipbuilding_ordnance_cost(ev["dockyard_account"], int(ev["cost_raw"]))
		return {"ok": true}
	if kind == EVENT_SHIPBUILDING_MARGIN_SPLIT:
		record_shipbuilding_margin_split(ev["dockyard_account"], ev["recipient_account"], int(ev["amount_raw"]))
		return {"ok": true}
	if kind == EVENT_SHIPBUILDING_CANCELLATION:
		return record_shipbuilding_cancellation(
			ev["buyer_account"], ev.get("capex_fleet_id", null), ev["dockyard_account"],
			int(ev["prepaid_raw"]), int(ev["refund_raw"]), int(ev["sunk_loss_raw"]))
	if kind == EVENT_REATTRIBUTE_SHIPBUILDING_CAPEX:
		reattribute_shipbuilding_capex_to_fleet(
			ev["owner_account"], ev.get("from_fleet_id", null), String(ev["to_fleet_id"]), int(ev["amount_raw"]))
		return {"ok": true}
	if kind == EVENT_CONSTRUCTION_CASH:
		record_construction_cash(
			ev["owner_account"], int(ev["cash_cost_raw"]), bool(ev.get("is_housing_construction", false)))
		return {"ok": true}
	if kind == EVENT_CONSTRUCTION_MATERIAL_PULL:
		record_construction_material_pull(
			ev["owner_account"], int(ev["material_cost_raw"]), bool(ev.get("is_housing_construction", false)))
		return {"ok": true}
	if kind == EVENT_CONSTRUCTION_DIRECT_BUY:
		record_construction_direct_material_buy(
			ev["city_account"], ev["buyer_account"], int(ev["trade_amount_raw"]),
			int(ev["city_cogs_raw"]), bool(ev["is_housing_construction"]))
		return {"ok": true}
	if kind == EVENT_RETIRE_FLEETS_FOR_REORG:
		retire_fleets_for_reorg(ev["owner_account"], ev["fleet_ids"])
		return {"ok": true}
	if kind == EVENT_CREW_WAGES:
		record_crew_wages(ev["crew_payments"])
		return {"ok": true}
	if kind == EVENT_MUNICIPAL_DONATION or kind == EVENT_REGIME_TRIBUTE:
		record_non_operating_transfer(ev["payer_account"], ev["recipient_account"], int(ev["amount_raw"]))
		return {"ok": true}
	if kind == EVENT_TREASURY_TRIBUTE:
		record_treasury_tribute(ev["treasury_account"], ev["gov_account"], int(ev["amount_raw"]))
		return {"ok": true}
	if kind == "record_land_rent_transfer":
		record_land_rent_transfer(ev["payer_account"], ev["recipient_account"], int(ev["amount_raw"]))
		return {"ok": true}
	if kind == EVENT_SAILOR_RECRUITMENT:
		record_sailor_recruitment(ev["owner_account"], String(ev["fleet_id"]), int(ev["amount_raw"]))
		return {"ok": true}
	if kind == EVENT_ARMORY_WAREHOUSE_PULL:
		record_armory_warehouse_pull(ev["owner_account"], String(ev["fleet_id"]), int(ev["ex_tax_cost_raw"]))
		return {"ok": true}
	if kind == EVENT_ARMORY_MARKET_BUY:
		record_armory_market_buy(ev["buyer_account"], String(ev["fleet_id"]), int(ev["trade_amount_raw"]))
		return {"ok": true}
	if kind == EVENT_PIRATE_RANSOM:
		record_pirate_ransom(ev["owner_account"], String(ev["fleet_id"]), int(ev["ransom_cash_raw"]))
		return {"ok": true}
	if kind == EVENT_COMBAT_CARGO_LOSS:
		record_combat_cargo_loss(ev["owner_account"], String(ev["fleet_id"]), int(ev["lost_ex_tax_cost_raw"]))
		return {"ok": true}
	if kind == EVENT_NAVAL_BOUNTY:
		record_naval_bounty(ev["gov_account"], ev["recipient_account"], String(ev["fleet_id"]), int(ev["amount_raw"]))
		return {"ok": true}
	if kind == EVENT_RETIRE_FLEET_BUCKET:
		retire_fleet_bucket(ev["owner_account"], String(ev["fleet_id"]))
		return {"ok": true}
	if kind == EVENT_PROPERTY_ACQUISITION:
		record_property_acquisition(ev["buyer_account"], ev["seller_account"], int(ev["amount_raw"]))
		return {"ok": true}
	if kind == EVENT_GOVERNOR_DIVIDEND:
		record_governor_dividend(ev["treasury_account"], ev["governor_account"], int(ev["amount_raw"]))
		return {"ok": true}
	return _fail_res("%s:%s" % [ERR_UNKNOWN_EVENT, kind])


# ---------------------------------------------------------------- 16+2 個獨立入帳入口

func record_market_buy(
		city_account: Variant,
		gov_account: Variant,
		buyer_account: Variant,
		fleet_id: Variant,
		trade_amount_raw: int,
		city_tax_raw: int,
		gov_tax_raw: int,
		city_cogs_raw: int,
		city_tax_account: Variant = null) -> void:
	var city_p: Dictionary = _parse_acct_ref(city_account)
	var c_b: PnLBucket = _acct_bucket_parsed(city_p)
	c_b.sales_revenue_raw += trade_amount_raw
	c_b.cogs_raw += city_cogs_raw
	if city_tax_raw > 0:
		if city_tax_account == null:
			c_b.city_tax_income_raw += city_tax_raw
		else:
			var ct_p: Dictionary = _parse_acct_ref(city_tax_account)
			if ct_p["key"] == city_p["key"]:
				c_b.city_tax_income_raw += city_tax_raw
			else:
				_acct_bucket_parsed(ct_p).city_tax_income_raw += city_tax_raw

	var gov_p: Dictionary = _parse_acct_ref(gov_account)
	if gov_tax_raw > 0 and gov_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(gov_p).gov_tax_income_raw += gov_tax_raw

	var total_tax: int = city_tax_raw + gov_tax_raw
	var buyer_p: Dictionary = _parse_acct_ref(buyer_account)
	if buyer_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(buyer_p).trade_tax_raw += total_tax
		var fb: Variant = _fleet_or_non_fleet_bucket(buyer_p, fleet_id)
		if fb != null:
			(fb as PnLBucket).trade_tax_raw += total_tax


func record_market_sell(
		city_account: Variant,
		gov_account: Variant,
		seller_account: Variant,
		fleet_id: Variant,
		trade_amount_raw: int,
		city_tax_raw: int,
		gov_tax_raw: int,
		seller_cogs_raw: int,
		city_tax_account: Variant = null) -> void:
	var total_tax: int = city_tax_raw + gov_tax_raw
	var seller_p: Dictionary = _parse_acct_ref(seller_account)
	if seller_p["type"] != ACCT_MARS_POOL:
		var s_b: PnLBucket = _acct_bucket_parsed(seller_p)
		s_b.sales_revenue_raw += trade_amount_raw
		s_b.cogs_raw += seller_cogs_raw
		s_b.trade_tax_raw += total_tax
		var fb: Variant = _fleet_or_non_fleet_bucket(seller_p, fleet_id)
		if fb != null:
			var f_b: PnLBucket = fb as PnLBucket
			f_b.sales_revenue_raw += trade_amount_raw
			f_b.cogs_raw += seller_cogs_raw
			f_b.trade_tax_raw += total_tax

	if city_tax_raw > 0:
		var tax_p: Dictionary = _parse_acct_ref(city_account if city_tax_account == null else city_tax_account)
		_acct_bucket_parsed(tax_p).city_tax_income_raw += city_tax_raw

	var gov_p: Dictionary = _parse_acct_ref(gov_account)
	if gov_tax_raw > 0 and gov_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(gov_p).gov_tax_income_raw += gov_tax_raw


func record_buy_order_delivery(
		order_purpose_is_construction: bool,
		buyer_account: Variant,
		seller_account: Variant,
		fleet_id: Variant,
		city_account: Variant,
		gov_account: Variant,
		gross_amount_raw: int,
		city_tax_raw: int,
		gov_tax_raw: int,
		seller_cogs_raw: int,
		order_purpose_is_shipbuilding: bool = false,
		construction_kind: Variant = null,
		order_purpose_is_official_procurement: bool = false) -> void:
	var total_tax: int = city_tax_raw + gov_tax_raw
	var seller_p: Dictionary = _parse_acct_ref(seller_account)
	if seller_p["type"] != ACCT_MARS_POOL:
		var s_b: PnLBucket = _acct_bucket_parsed(seller_p)
		s_b.sales_revenue_raw += gross_amount_raw
		s_b.cogs_raw += seller_cogs_raw
		s_b.trade_tax_raw += total_tax
		var fb: Variant = _fleet_or_non_fleet_bucket(seller_p, fleet_id)
		if fb != null:
			var f_b: PnLBucket = fb as PnLBucket
			f_b.sales_revenue_raw += gross_amount_raw
			f_b.cogs_raw += seller_cogs_raw
			f_b.trade_tax_raw += total_tax

	var buyer_p: Dictionary = _parse_acct_ref(buyer_account)
	var b_type: String = buyer_p["type"]
	if order_purpose_is_construction and gross_amount_raw > 0 and b_type != ACCT_MARS_POOL:
		var by_b: PnLBucket = _acct_bucket_parsed(buyer_p)
		by_b.capex_construction_materials_raw += gross_amount_raw
		if b_type == ACCT_CITY_LORD:
			if String(construction_kind) == CONSTRUCTION_KIND_HOUSING:
				by_b.capex_housing_raw += gross_amount_raw
				var hb: PnLBucket = _lord_housing_bucket_parsed(buyer_p)
				hb.capex_construction_materials_raw += gross_amount_raw
				hb.capex_housing_raw += gross_amount_raw
			else:
				by_b.capex_workshop_raw += gross_amount_raw
				var wb: PnLBucket = _lord_ws_bucket_parsed(buyer_p)
				wb.capex_construction_materials_raw += gross_amount_raw
				wb.capex_workshop_raw += gross_amount_raw
		var nf: Variant = _non_fleet_bucket_parsed(buyer_p)
		if nf != null:
			(nf as PnLBucket).capex_construction_materials_raw += gross_amount_raw
	elif order_purpose_is_shipbuilding and gross_amount_raw > 0 and b_type != ACCT_MARS_POOL:
		_acct_bucket_parsed(buyer_p).cogs_raw += gross_amount_raw
		var nf2: Variant = _non_fleet_bucket_parsed(buyer_p)
		if nf2 != null:
			(nf2 as PnLBucket).cogs_raw += gross_amount_raw
	elif order_purpose_is_official_procurement and gross_amount_raw > 0 and b_type != ACCT_MARS_POOL:
		_acct_bucket_parsed(buyer_p).non_operating_expense_raw += gross_amount_raw

	if city_tax_raw > 0:
		_acct_bucket_parsed(_parse_acct_ref(city_account)).city_tax_income_raw += city_tax_raw
	var gov_p: Dictionary = _parse_acct_ref(gov_account)
	if gov_tax_raw > 0 and gov_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(gov_p).gov_tax_income_raw += gov_tax_raw


func record_official_procurement_direct_buy(
		city_account: Variant,
		gov_account: Variant,
		trade_amount_raw: int,
		city_cogs_raw: int) -> void:
	var c_b: PnLBucket = _acct_bucket_parsed(_parse_acct_ref(city_account))
	c_b.sales_revenue_raw += trade_amount_raw
	c_b.cogs_raw += city_cogs_raw
	var gov_p: Dictionary = _parse_acct_ref(gov_account)
	if gov_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(gov_p).non_operating_expense_raw += trade_amount_raw


func record_treasury_tribute(
		treasury_account: Variant,
		gov_account: Variant,
		amount_raw: int) -> void:
	if amount_raw <= 0:
		return
	_acct_bucket_parsed(_parse_acct_ref(treasury_account)).non_operating_expense_raw += amount_raw
	_acct_bucket_parsed(_parse_acct_ref(gov_account)).non_operating_net_raw += amount_raw


func record_land_rent_transfer(
		payer_account: Variant,
		recipient_account: Variant,
		amount_raw: int) -> void:
	if amount_raw <= 0:
		return
	var payer_p: Dictionary = _parse_acct_ref(payer_account)
	var recp_p: Dictionary = _parse_acct_ref(recipient_account)
	if payer_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(payer_p).land_rent_raw += amount_raw
		var nf_lr: Variant = _non_fleet_bucket_parsed(payer_p)
		if nf_lr != null:
			(nf_lr as PnLBucket).land_rent_raw += amount_raw
	if recp_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(recp_p).land_rent_income_raw += amount_raw


func _apply_transfer_income(revenue_transfers: Array, is_repair: bool) -> void:
	for tr_v in revenue_transfers:
		var arr: Array = tr_v
		var rec_p: Dictionary
		var amt_raw: int
		if arr.size() == TRANSFER_TRIPLE_SIZE:
			rec_p = _parse_acct_ref([arr[0], arr[1]])
			amt_raw = int(arr[2])
		else:
			rec_p = _parse_acct_ref(arr[0])
			amt_raw = int(arr[1])
		if amt_raw <= 0 or rec_p["type"] == ACCT_MARS_POOL:
			continue
		var rb: PnLBucket = _acct_bucket_parsed(rec_p)
		var nf: Variant = _non_fleet_bucket_parsed(rec_p)
		if is_repair:
			rb.repair_income_raw += amt_raw
			if nf != null:
				(nf as PnLBucket).repair_income_raw += amt_raw
		else:
			rb.lighterage_income_raw += amt_raw
			if nf != null:
				(nf as PnLBucket).lighterage_income_raw += amt_raw


func record_ship_repair(
		payer_account: Variant,
		fleet_id: String,
		net_paid_raw: int,
		revenue_transfers: Array) -> void:
	var payer_p: Dictionary = _parse_acct_ref(payer_account)
	if net_paid_raw > 0 and payer_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(payer_p).ship_repair_raw += net_paid_raw
		var fb: Variant = _fleet_or_non_fleet_bucket(payer_p, fleet_id)
		if fb != null:
			(fb as PnLBucket).ship_repair_raw += net_paid_raw
	_apply_transfer_income(revenue_transfers, true)


func record_harbor_lighterage(
		payer_account: Variant,
		fleet_id: String,
		net_paid_raw: int,
		revenue_transfers: Array) -> void:
	var payer_p: Dictionary = _parse_acct_ref(payer_account)
	if net_paid_raw > 0 and payer_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(payer_p).lighterage_fee_raw += net_paid_raw
		var fb: Variant = _fleet_or_non_fleet_bucket(payer_p, fleet_id)
		if fb != null:
			(fb as PnLBucket).lighterage_fee_raw += net_paid_raw
	_apply_transfer_income(revenue_transfers, false)


func record_ship_purchase(owner_account: Variant, fleet_id: String, cost_raw: int) -> void:
	var owner_p: Dictionary = _parse_acct_ref(owner_account)
	if cost_raw > 0 and owner_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(owner_p).capex_ship_purchase_raw += cost_raw
		var fb: Variant = _fleet_or_non_fleet_bucket(owner_p, fleet_id)
		if fb != null:
			(fb as PnLBucket).capex_ship_purchase_raw += cost_raw


func record_shipbuilding_prepayment(
		buyer_account: Variant,
		target_fleet_id: Variant,
		dockyard_account: Variant,
		amount_raw: int) -> void:
	if amount_raw <= 0:
		return
	var buyer_p: Dictionary = _parse_acct_ref(buyer_account)
	if buyer_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(buyer_p).capex_ship_purchase_raw += amount_raw
		var fb: Variant = _fleet_or_non_fleet_bucket(buyer_p, target_fleet_id)
		if fb != null:
			(fb as PnLBucket).capex_ship_purchase_raw += amount_raw
	var dock_p: Dictionary = _parse_acct_ref(dockyard_account)
	if dock_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(dock_p).shipbuilding_income_raw += amount_raw
		var nf: Variant = _non_fleet_bucket_parsed(dock_p)
		if nf != null:
			(nf as PnLBucket).shipbuilding_income_raw += amount_raw


func record_shipyard_direct_material_buy(
		city_account: Variant,
		buyer_account: Variant,
		trade_amount_raw: int,
		city_cogs_raw: int) -> void:
	var c_b: PnLBucket = _acct_bucket_parsed(_parse_acct_ref(city_account))
	c_b.sales_revenue_raw += trade_amount_raw
	c_b.cogs_raw += city_cogs_raw
	var buyer_p: Dictionary = _parse_acct_ref(buyer_account)
	if buyer_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(buyer_p).cogs_raw += trade_amount_raw
		var nf: Variant = _non_fleet_bucket_parsed(buyer_p)
		if nf != null:
			(nf as PnLBucket).cogs_raw += trade_amount_raw


func record_shipbuilding_ordnance_cost(dockyard_account: Variant, cost_raw: int) -> void:
	if cost_raw <= 0:
		return
	var dock_p: Dictionary = _parse_acct_ref(dockyard_account)
	if dock_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(dock_p).cogs_raw += cost_raw
		var nf: Variant = _non_fleet_bucket_parsed(dock_p)
		if nf != null:
			(nf as PnLBucket).cogs_raw += cost_raw


func record_shipbuilding_margin_split(
		dockyard_account: Variant,
		recipient_account: Variant,
		amount_raw: int) -> void:
	if amount_raw <= 0:
		return
	var dock_p: Dictionary = _parse_acct_ref(dockyard_account)
	if dock_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(dock_p).shipbuilding_income_raw -= amount_raw
		var nf: Variant = _non_fleet_bucket_parsed(dock_p)
		if nf != null:
			(nf as PnLBucket).shipbuilding_income_raw -= amount_raw
	var rec_p: Dictionary = _parse_acct_ref(recipient_account)
	if rec_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(rec_p).shipbuilding_income_raw += amount_raw
		var nf2: Variant = _non_fleet_bucket_parsed(rec_p)
		if nf2 != null:
			(nf2 as PnLBucket).shipbuilding_income_raw += amount_raw


func record_shipbuilding_cancellation(
		buyer_account: Variant,
		capex_fleet_id: Variant,
		dockyard_account: Variant,
		prepaid_raw: int,
		refund_raw: int,
		sunk_loss_raw: int) -> Dictionary:
	if prepaid_raw != refund_raw + sunk_loss_raw:
		return _fail_res(ERR_VALUE)
	var dock_p: Dictionary = _parse_acct_ref(dockyard_account)
	if refund_raw > 0 and dock_p["type"] != ACCT_MARS_POOL:
		_acct_bucket_parsed(dock_p).shipbuilding_income_raw -= refund_raw
		var nf: Variant = _non_fleet_bucket_parsed(dock_p)
		if nf != null:
			(nf as PnLBucket).shipbuilding_income_raw -= refund_raw

	var buyer_p: Dictionary = _parse_acct_ref(buyer_account)
	if buyer_p["type"] != ACCT_MARS_POOL:
		var bb: PnLBucket = _acct_bucket_parsed(buyer_p)
		bb.capex_ship_purchase_raw -= prepaid_raw
		bb.non_operating_expense_raw += sunk_loss_raw

		var sub_b: Variant = null
		if capex_fleet_id != null:
			var fid: String = String(capex_fleet_id)
			sub_b = _fleet_buckets.get(fid, null)
			if sub_b == null:
				var bkey: String = buyer_p["key"]
				sub_b = _retired_fleet_buckets.get(bkey, null)
				if sub_b == null:
					sub_b = PnLBucket.new()
					_retired_fleet_buckets[bkey] = sub_b
		else:
			sub_b = _non_fleet_bucket_parsed(buyer_p)
		if sub_b != null:
			var sb: PnLBucket = sub_b as PnLBucket
			sb.capex_ship_purchase_raw -= prepaid_raw
			sb.non_operating_expense_raw += sunk_loss_raw
	return {"ok": true}


func reattribute_shipbuilding_capex_to_fleet(
		owner_account: Variant,
		from_fleet_id: Variant,
		to_fleet_id: String,
		amount_raw: int) -> void:
	if amount_raw == 0:
		return
	if from_fleet_id != null and String(from_fleet_id) == to_fleet_id:
		return
	var owner_p: Dictionary = _parse_acct_ref(owner_account)
	if owner_p["type"] == ACCT_MARS_POOL:
		return
	var src_b: Variant = null
	if from_fleet_id != null:
		src_b = _fleet_buckets.get(String(from_fleet_id), null)
		if src_b == null:
			src_b = _retired_fleet_buckets.get(owner_p["key"], null)
	else:
		src_b = _non_fleet_bucket_parsed(owner_p)
	var dst_b: Variant = _fleet_or_non_fleet_bucket(owner_p, to_fleet_id)
	if src_b != null and dst_b != null:
		(src_b as PnLBucket).capex_ship_purchase_raw -= amount_raw
		(dst_b as PnLBucket).capex_ship_purchase_raw += amount_raw


func record_construction_cash(
		owner_account: Variant,
		cash_cost_raw: int,
		is_housing_construction: bool = false) -> void:
	if cash_cost_raw <= 0:
		return
	var owner_p: Dictionary = _parse_acct_ref(owner_account)
	var o_type: String = owner_p["type"]
	if o_type == ACCT_MARS_POOL:
		return
	var ob: PnLBucket = _acct_bucket_parsed(owner_p)
	ob.capex_construction_cash_raw += cash_cost_raw
	if o_type == ACCT_CITY_LORD:
		if is_housing_construction:
			ob.capex_housing_raw += cash_cost_raw
			var hb: PnLBucket = _lord_housing_bucket_parsed(owner_p)
			hb.capex_construction_cash_raw += cash_cost_raw
			hb.capex_housing_raw += cash_cost_raw
		else:
			ob.capex_workshop_raw += cash_cost_raw
			var wb: PnLBucket = _lord_ws_bucket_parsed(owner_p)
			wb.capex_construction_cash_raw += cash_cost_raw
			wb.capex_workshop_raw += cash_cost_raw
	var nf: Variant = _non_fleet_bucket_parsed(owner_p)
	if nf != null:
		(nf as PnLBucket).capex_construction_cash_raw += cash_cost_raw


func record_construction_material_pull(
		owner_account: Variant,
		material_cost_raw: int,
		is_housing_construction: bool = false) -> void:
	if material_cost_raw <= 0:
		return
	var owner_p: Dictionary = _parse_acct_ref(owner_account)
	var o_type: String = owner_p["type"]
	if o_type == ACCT_MARS_POOL:
		return
	var ob: PnLBucket = _acct_bucket_parsed(owner_p)
	ob.capex_construction_materials_raw += material_cost_raw
	if o_type == ACCT_CITY_LORD:
		if is_housing_construction:
			ob.capex_housing_raw += material_cost_raw
			var hb: PnLBucket = _lord_housing_bucket_parsed(owner_p)
			hb.capex_construction_materials_raw += material_cost_raw
			hb.capex_housing_raw += material_cost_raw
		else:
			ob.capex_workshop_raw += material_cost_raw
			var wb: PnLBucket = _lord_ws_bucket_parsed(owner_p)
			wb.capex_construction_materials_raw += material_cost_raw
			wb.capex_workshop_raw += material_cost_raw
	var nf: Variant = _non_fleet_bucket_parsed(owner_p)
	if nf != null:
		(nf as PnLBucket).capex_construction_materials_raw += material_cost_raw


func record_construction_direct_material_buy(
		city_account: Variant,
		buyer_account: Variant,
		trade_amount_raw: int,
		city_cogs_raw: int,
		is_housing_construction: bool) -> void:
	var c_b: PnLBucket = _acct_bucket_parsed(_parse_acct_ref(city_account))
	c_b.sales_revenue_raw += trade_amount_raw
	c_b.cogs_raw += city_cogs_raw

	var buyer_p: Dictionary = _parse_acct_ref(buyer_account)
	var b_type: String = buyer_p["type"]
	if trade_amount_raw > 0 and b_type != ACCT_MARS_POOL:
		var bb: PnLBucket = _acct_bucket_parsed(buyer_p)
		bb.capex_construction_materials_raw += trade_amount_raw
		if b_type == ACCT_CITY_LORD:
			if is_housing_construction:
				bb.capex_housing_raw += trade_amount_raw
				var hb: PnLBucket = _lord_housing_bucket_parsed(buyer_p)
				hb.capex_construction_materials_raw += trade_amount_raw
				hb.capex_housing_raw += trade_amount_raw
			else:
				bb.capex_workshop_raw += trade_amount_raw
				var wb: PnLBucket = _lord_ws_bucket_parsed(buyer_p)
				wb.capex_construction_materials_raw += trade_amount_raw
				wb.capex_workshop_raw += trade_amount_raw
		var nf: Variant = _non_fleet_bucket_parsed(buyer_p)
		if nf != null:
			(nf as PnLBucket).capex_construction_materials_raw += trade_amount_raw


func record_non_operating_transfer(
		payer_account: Variant,
		recipient_account: Variant,
		amount_raw: int) -> void:
	if amount_raw <= 0:
		return
	var payer_p: Dictionary = _parse_acct_ref(payer_account)
	if not payer_p.is_empty() and String(payer_p["type"]) != ACCT_MARS_POOL:
		var pb: PnLBucket = _acct_bucket_parsed(payer_p)
		pb.non_operating_expense_raw += amount_raw
		var p_nf: Variant = _non_fleet_bucket_parsed(payer_p)
		if p_nf != null:
			(p_nf as PnLBucket).non_operating_expense_raw += amount_raw
	var recip_p: Dictionary = _parse_acct_ref(recipient_account)
	if not recip_p.is_empty() and String(recip_p["type"]) != ACCT_MARS_POOL:
		var rb: PnLBucket = _acct_bucket_parsed(recip_p)
		rb.non_operating_net_raw += amount_raw
		var r_nf: Variant = _non_fleet_bucket_parsed(recip_p)
		if r_nf != null:
			(r_nf as PnLBucket).non_operating_net_raw += amount_raw


func record_property_acquisition(
		buyer_account: Variant,
		seller_account: Variant,
		amount_raw: int) -> void:
	if amount_raw <= 0:
		return
	var buyer_p: Dictionary = _parse_acct_ref(buyer_account)
	if not buyer_p.is_empty() and String(buyer_p["type"]) != ACCT_MARS_POOL:
		var bb: PnLBucket = _acct_bucket_parsed(buyer_p)
		bb.capex_property_acquisition_raw += amount_raw
		var b_nf: Variant = _non_fleet_bucket_parsed(buyer_p)
		if b_nf != null:
			(b_nf as PnLBucket).capex_property_acquisition_raw += amount_raw
	var seller_p: Dictionary = _parse_acct_ref(seller_account)
	if not seller_p.is_empty() and String(seller_p["type"]) != ACCT_MARS_POOL:
		var sb: PnLBucket = _acct_bucket_parsed(seller_p)
		sb.non_operating_net_raw += amount_raw
		sb.property_disposal_income_raw += amount_raw
		var s_nf: Variant = _non_fleet_bucket_parsed(seller_p)
		if s_nf != null:
			(s_nf as PnLBucket).non_operating_net_raw += amount_raw
			(s_nf as PnLBucket).property_disposal_income_raw += amount_raw


func record_governor_dividend(
		treasury_account: Variant,
		governor_account: Variant,
		amount_raw: int) -> void:
	if amount_raw <= 0:
		return
	var treas_p: Dictionary = _parse_acct_ref(treasury_account)
	if not treas_p.is_empty() and String(treas_p["type"]) != ACCT_MARS_POOL:
		_acct_bucket_parsed(treas_p).non_operating_expense_raw += amount_raw
	var gov_p: Dictionary = _parse_acct_ref(governor_account)
	if not gov_p.is_empty() and String(gov_p["type"]) != ACCT_MARS_POOL:
		var gb: PnLBucket = _acct_bucket_parsed(gov_p)
		gb.non_operating_net_raw += amount_raw
		gb.governor_dividend_income_raw += amount_raw
		var g_nf: Variant = _non_fleet_bucket_parsed(gov_p)
		if g_nf != null:
			(g_nf as PnLBucket).non_operating_net_raw += amount_raw
			(g_nf as PnLBucket).governor_dividend_income_raw += amount_raw


func retire_fleets_for_reorg(owner_account: Variant, fleet_ids: Array) -> void:
	var owner_p: Dictionary = _parse_acct_ref(owner_account)
	var okey: String = owner_p["key"]
	if not _acct_refs.has(okey):
		_acct_refs[okey] = owner_p["ref"]
	var retired: Variant = _retired_fleet_buckets.get(okey, null)
	if retired == null:
		retired = PnLBucket.new()
		_retired_fleet_buckets[okey] = retired
	for fid_v in fleet_ids:
		var fid: String = String(fid_v)
		var fb: Variant = _fleet_buckets.get(fid, null)
		_fleet_buckets.erase(fid)
		_fleet_owners.erase(fid)
		if fb != null:
			(retired as PnLBucket).add_from(fb as PnLBucket)


func _ensure_fleet_bucket(owner_p: Dictionary, fleet_id: String) -> PnLBucket:
	var fb: Variant = _fleet_buckets.get(fleet_id, null)
	if fb == null:
		fb = PnLBucket.new()
		_fleet_buckets[fleet_id] = fb
		_fleet_owners[fleet_id] = owner_p["key"]
		if not _acct_refs.has(owner_p["key"]):
			_acct_refs[owner_p["key"]] = owner_p["ref"]
	return fb as PnLBucket


func record_sailor_recruitment(owner_account: Variant, fleet_id: String, amount_raw: int) -> void:
	if amount_raw <= 0:
		return
	var owner_p: Dictionary = _parse_acct_ref(owner_account)
	if owner_p.is_empty() or String(owner_p["type"]) == ACCT_MARS_POOL:
		return
	_acct_bucket_parsed(owner_p).sailor_recruitment_raw += amount_raw
	_ensure_fleet_bucket(owner_p, fleet_id).sailor_recruitment_raw += amount_raw


func record_armory_warehouse_pull(owner_account: Variant, fleet_id: String, ex_tax_cost_raw: int) -> void:
	if ex_tax_cost_raw <= 0:
		return
	var owner_p: Dictionary = _parse_acct_ref(owner_account)
	if owner_p.is_empty() or String(owner_p["type"]) == ACCT_MARS_POOL:
		return
	_acct_bucket_parsed(owner_p).armory_supply_raw += ex_tax_cost_raw
	_ensure_fleet_bucket(owner_p, fleet_id).armory_supply_raw += ex_tax_cost_raw


func record_armory_market_buy(buyer_account: Variant, fleet_id: String, trade_amount_raw: int) -> void:
	if trade_amount_raw <= 0:
		return
	var buyer_p: Dictionary = _parse_acct_ref(buyer_account)
	if buyer_p.is_empty() or String(buyer_p["type"]) == ACCT_MARS_POOL:
		return
	_acct_bucket_parsed(buyer_p).armory_supply_raw += trade_amount_raw
	_ensure_fleet_bucket(buyer_p, fleet_id).armory_supply_raw += trade_amount_raw


func record_pirate_ransom(owner_account: Variant, fleet_id: String, ransom_cash_raw: int) -> void:
	if ransom_cash_raw <= 0:
		return
	var owner_p: Dictionary = _parse_acct_ref(owner_account)
	if owner_p.is_empty() or String(owner_p["type"]) == ACCT_MARS_POOL:
		return
	var ob: PnLBucket = _acct_bucket_parsed(owner_p)
	var fb: PnLBucket = _ensure_fleet_bucket(owner_p, fleet_id)
	ob.pirate_ransom_raw += ransom_cash_raw
	ob.non_operating_expense_raw += ransom_cash_raw
	fb.pirate_ransom_raw += ransom_cash_raw
	fb.non_operating_expense_raw += ransom_cash_raw


func record_combat_cargo_loss(owner_account: Variant, fleet_id: String, lost_ex_tax_cost_raw: int) -> void:
	if lost_ex_tax_cost_raw <= 0:
		return
	var owner_p: Dictionary = _parse_acct_ref(owner_account)
	if owner_p.is_empty() or String(owner_p["type"]) == ACCT_MARS_POOL:
		return
	var ob: PnLBucket = _acct_bucket_parsed(owner_p)
	var fb: PnLBucket = _ensure_fleet_bucket(owner_p, fleet_id)
	ob.combat_cargo_loss_raw += lost_ex_tax_cost_raw
	ob.non_operating_expense_raw += lost_ex_tax_cost_raw
	fb.combat_cargo_loss_raw += lost_ex_tax_cost_raw
	fb.non_operating_expense_raw += lost_ex_tax_cost_raw


func record_naval_bounty(
		gov_account: Variant,
		recipient_account: Variant,
		fleet_id: String,
		amount_raw: int) -> void:
	if amount_raw <= 0:
		return
	var gov_p: Dictionary = _parse_acct_ref(gov_account)
	if not gov_p.is_empty() and String(gov_p["type"]) != ACCT_MARS_POOL:
		_acct_bucket_parsed(gov_p).non_operating_expense_raw += amount_raw
	var rec_p: Dictionary = _parse_acct_ref(recipient_account)
	if not rec_p.is_empty() and String(rec_p["type"]) != ACCT_MARS_POOL:
		var ob: PnLBucket = _acct_bucket_parsed(rec_p)
		var fb: PnLBucket = _ensure_fleet_bucket(rec_p, fleet_id)
		ob.naval_bounty_income_raw += amount_raw
		ob.non_operating_net_raw += amount_raw
		fb.naval_bounty_income_raw += amount_raw
		fb.non_operating_net_raw += amount_raw


func retire_fleet_bucket(owner_account: Variant, fleet_id: String) -> void:
	retire_fleets_for_reorg(owner_account, [fleet_id])


# ---------------------------------------------------------------- 每日單城結算（100% 相容 settlement.gd）

## 純 BigInt 計算內部轉移價：(qty_raw * px.num * money_scale) // (px.den * qty_scale)，徹底杜絕 64-bit 溢位。
func _internal_transfer_value_raw(qty_raw: int, price_bf: Array) -> int:
	if qty_raw <= 0 or price_bf.is_empty():
		return 0
	var num_prod: PackedInt64Array = BigInt.mul(
		BigInt.mul(BigInt.from_int(qty_raw), price_bf[BigFrac.NUM]),
		BigInt.from_int(_money_scale))
	var den_prod: PackedInt64Array = BigInt.mul(
		price_bf[BigFrac.DEN],
		BigInt.from_int(_qty_scale))
	return BigInt.to_int(BigInt.floor_div(num_prod, den_prod))


func record_city_daily_settlement(
		city_id: String,
		city_account: Variant,
		settlement: Dictionary,
		locked_market_prices: Dictionary) -> void:
	var city_p: Dictionary = _parse_acct_ref(city_account)
	var city_key: String = city_p["key"]
	var city_type: String = city_p["type"]
	var c_b: PnLBucket = _acct_bucket_parsed(city_p)

	# 1. 居民消費營收與不含稅／工資會計 COGS
	var res_rev_raw: int = int(settlement.get("total_resident_payment_raw", 0))
	var res_cogs_raw: int = int(settlement.get("total_resident_accounting_cogs_raw", 0))
	var res_records: Array = settlement.get("resident_records", [])
	if res_rev_raw == 0 and res_cogs_raw == 0 and not res_records.is_empty():
		for rec_v in res_records:
			var rec: Dictionary = rec_v
			res_rev_raw += int(rec.get("payment", rec.get("payment_raw", 0)))
			res_cogs_raw += int(rec.get("accounting_cogs_raw", 0))
	c_b.sales_revenue_raw += res_rev_raw
	c_b.cogs_raw += res_cogs_raw

	# 2. 住宅租金收入
	var city_is_non_trader: bool = (city_type != ACCT_TRADER and city_type != ACCT_PLAYER)
	for rp_v in settlement.get("rent_payments", []):
		var rp: Array = rp_v
		var r_p: Dictionary = _parse_acct_ref(rp[0])
		var r_raw: int = int(rp[1])
		if r_raw <= 0:
			continue
		if r_p["key"] == city_key and city_is_non_trader:
			c_b.rent_income_raw += r_raw
		elif r_p["type"] != ACCT_MARS_POOL:
			_acct_bucket_parsed(r_p).rent_income_raw += r_raw
			if r_p["type"] == ACCT_CITY_LORD:
				_lord_housing_bucket_parsed(r_p).rent_income_raw += r_raw
			else:
				var nf: Variant = _non_fleet_bucket_parsed(r_p)
				if nf != null:
					(nf as PnLBucket).rent_income_raw += r_raw

	# 2b. 三圈住宅租金與床日統計
	var counted_owner_zones: Dictionary = {}
	for hz_row_v in settlement.get("housing_rent_by_owner_zone_raw", []):
		var hz_row: Array = hz_row_v
		var ho_p: Dictionary = _parse_acct_ref(hz_row[0])
		if ho_p["type"] != ACCT_CITY_LORD:
			continue
		var z_ring: String = String(hz_row[1])
		var z_rent_raw: int = int(hz_row[2])
		var bldg_cnt: int = int(hz_row[3])
		var bldg_beds: int = int(hz_row[4])
		counted_owner_zones["%s%s%s" % [ho_p["key"], GROUP_SEP, z_ring]] = true
		if not _housing_zone_stats.has(z_ring):
			_housing_zone_stats[z_ring] = HousingZoneStats.new()
		var hzs: HousingZoneStats = _housing_zone_stats[z_ring]
		hzs.rent_raw += z_rent_raw
		hzs.building_days += bldg_cnt
		hzs.bed_days += bldg_beds
		if not _city_housing_stats.has(city_id):
			_city_housing_stats[city_id] = HousingZoneStats.new()
		var chs: HousingZoneStats = _city_housing_stats[city_id]
		chs.rent_raw += z_rent_raw
		chs.building_days += bldg_cnt
		chs.bed_days += bldg_beds

	# 2c. 方案 A 每日定額地租（LAND_RENT）
	for lr_v in settlement.get("land_rent_records", []):
		var lr_rec: Dictionary = lr_v
		var lr_owner_p: Dictionary = _parse_acct_ref(lr_rec["owner_account"])
		var recp_p: Dictionary = _parse_acct_ref(lr_rec["recipient_account"])
		var h_tot: int = int(lr_rec["housing_land_rent_raw"])
		var w_tot: int = int(lr_rec["workshop_land_rent_raw"])
		var tot_lr: int = h_tot + w_tot
		if tot_lr > 0:
			if recp_p["type"] != ACCT_MARS_POOL:
				_acct_bucket_parsed(recp_p).land_rent_income_raw += tot_lr
			if lr_owner_p["type"] != ACCT_MARS_POOL:
				_acct_bucket_parsed(lr_owner_p).land_rent_raw += tot_lr
				var nf_lr: Variant = _non_fleet_bucket_parsed(lr_owner_p)
				if nf_lr != null:
					(nf_lr as PnLBucket).land_rent_raw += tot_lr
		if lr_owner_p["type"] == ACCT_CITY_LORD:
			if h_tot > 0:
				_lord_housing_bucket_parsed(lr_owner_p).land_rent_raw += h_tot
			if w_tot > 0:
				_lord_ws_bucket_parsed(lr_owner_p).land_rent_raw += w_tot
			for z_row_v in lr_rec.get("housing_land_rent_by_zone_raw", []):
				var z_row: Array = z_row_v
				var zr: String = String(z_row[0])
				var z_lr_raw: int = int(z_row[1])
				var b_cnt: int = int(z_row[2])
				var b_beds: int = int(z_row[3])
				if not _housing_zone_stats.has(zr):
					_housing_zone_stats[zr] = HousingZoneStats.new()
				var hz2: HousingZoneStats = _housing_zone_stats[zr]
				hz2.land_rent_raw += z_lr_raw
				if not _city_housing_stats.has(city_id):
					_city_housing_stats[city_id] = HousingZoneStats.new()
				var ch2: HousingZoneStats = _city_housing_stats[city_id]
				ch2.land_rent_raw += z_lr_raw
				var oz_key: String = "%s%s%s" % [lr_owner_p["key"], GROUP_SEP, zr]
				if not counted_owner_zones.has(oz_key):
					hz2.building_days += b_cnt
					hz2.bed_days += b_beds
					ch2.building_days += b_cnt
					ch2.bed_days += b_beds
			for t_row_v in lr_rec.get("workshop_land_rent_by_tier_raw", []):
				var t_row: Array = t_row_v
				var t_lvl: int = int(t_row[0])
				var t_lr_raw: int = int(t_row[1])
				if not _workshop_tier_stats.has(t_lvl):
					_workshop_tier_stats[t_lvl] = WorkshopTierStats.new()
				(_workshop_tier_stats[t_lvl] as WorkshopTierStats).bucket.land_rent_raw += t_lr_raw

	# 3. 工坊實付工資 ＋ 市場買賣現金損益 ＋ 群組管理損益
	var gs_summaries: Array = settlement.get("workshop_group_summaries", [])
	var ws_records: Array = settlement.get("workshop_records", [])
	if gs_summaries.is_empty() and ws_records.is_empty():
		return

	if not _city_default_ws_groups.has(city_id):
		_city_default_ws_groups[city_id] = {}
	var city_grp_cache: Dictionary = _city_default_ws_groups[city_id]
	var city_wages_raw: int = 0
	var other_wages: Dictionary = {}
	var other_wages_refs: Dictionary = {}
	var other_cap_lr: Dictionary = {}
	var other_cap_lr_refs: Dictionary = {}
	var other_groups: Dictionary = {}

	if not gs_summaries.is_empty():
		for gs_v in gs_summaries:
			var gs: Dictionary = gs_v
			var ws_owner_p: Dictionary = _parse_acct_ref(gs["owner_account"])
			var w_paid: int = int(gs["wages_paid_raw"])
			var cap_w: int = int(gs.get("capitalized_wages_raw", 0))
			var cap_lr: int = int(gs.get("capitalized_land_rent_raw", 0))
			var period_w_paid: int = w_paid - cap_w
			var out_gid: String = String(gs["output_good_id"])
			var recipe_id: String = String(gs.get("recipe_id", ""))
			if recipe_id.is_empty():
				recipe_id = out_gid
			var is_city_default: bool = (ws_owner_p["key"] == city_key)
			if is_city_default:
				if period_w_paid != 0:
					city_wages_raw += period_w_paid
			else:
				if period_w_paid != 0:
					var ok_str: String = ws_owner_p["key"]
					other_wages[ok_str] = other_wages.get(ok_str, 0) + period_w_paid
					other_wages_refs[ok_str] = ws_owner_p
				if cap_lr > 0:
					var ok_lr: String = ws_owner_p["key"]
					other_cap_lr[ok_lr] = other_cap_lr.get(ok_lr, 0) + cap_lr
					other_cap_lr_refs[ok_lr] = ws_owner_p
			var gb: WorkshopGroupPnLBucket = _ensure_group_bucket(
				city_grp_cache, other_groups, ws_owner_p, is_city_default, city_id, recipe_id, out_gid)

			var out_raw: int = int(gs["output_qty_raw"])
			var ws_days: int = int(gs["workshop_days"])
			var prod_days: int = int(gs["producing_days"])
			var ws_lr: int = int(gs.get("workshop_land_rent_raw", 0))
			gb.wages_paid_raw += w_paid
			if ws_lr > 0:
				gb.land_rent_raw += ws_lr
			gb.workshop_days += ws_days
			if prod_days > 0:
				gb.producing_days += prod_days
			if out_raw > 0:
				gb.output_qty_raw += out_raw
			gb.locked_worker_days += int(gs["locked_worker_days"])
			gb.max_worker_days += int(gs["max_worker_days"])

			var mkt_settled: bool = bool(gs.get("market_settled", false))
			if mkt_settled:
				var mkt_in: int = int(gs["market_input_cost_raw"])
				var mkt_out: int = int(gs["market_output_revenue_raw"])
				var city_cogs: int = int(gs["city_warehouse_input_cogs_raw"])
				if mkt_in > 0:
					c_b.sales_revenue_raw += mkt_in
				if city_cogs > 0:
					c_b.cogs_raw += city_cogs
				if (mkt_out > 0 or mkt_in > 0) and ws_owner_p["type"] != ACCT_MARS_POOL:
					var ws_b: PnLBucket = _acct_bucket_parsed(ws_owner_p)
					ws_b.sales_revenue_raw += mkt_out
					ws_b.cogs_raw += mkt_in
					var nf_ws: Variant = _non_fleet_bucket_parsed(ws_owner_p)
					if nf_ws != null:
						(nf_ws as PnLBucket).sales_revenue_raw += mkt_out
						(nf_ws as PnLBucket).cogs_raw += mkt_in
				gb.internal_output_value_raw += mkt_out
				gb.internal_input_cost_raw += mkt_in
			else:
				if out_raw > 0:
					gb._day_out_raw += out_raw
				for inp_v in gs.get("inputs_consumed_raw", []):
					var inp: Array = inp_v
					var iq_raw: int = int(inp[1])
					if iq_raw > 0:
						var igid: String = String(inp[0])
						gb._day_in_raw[igid] = gb._day_in_raw.get(igid, 0) + iq_raw

			if ws_owner_p["type"] == ACCT_CITY_LORD:
				var lwb: PnLBucket = _lord_ws_bucket_parsed(ws_owner_p)
				var tier_val: int = int(gs["tier"])
				if not _workshop_tier_stats.has(tier_val):
					_workshop_tier_stats[tier_val] = WorkshopTierStats.new()
				var ts: WorkshopTierStats = _workshop_tier_stats[tier_val]
				if mkt_settled:
					var m_out: int = int(gs["market_output_revenue_raw"])
					var m_in: int = int(gs["market_input_cost_raw"])
					lwb.sales_revenue_raw += m_out
					lwb.cogs_raw += m_in
					ts.bucket.sales_revenue_raw += m_out
					ts.bucket.cogs_raw += m_in
				if w_paid > 0:
					lwb.workshop_wages_raw += w_paid
					ts.bucket.workshop_wages_raw += w_paid
				ts.workshop_days += ws_days
	else:
		for ws_rec_v in ws_records:
			var ws_rec: Dictionary = ws_rec_v
			var raw_owner: Variant = ws_rec.get("owner_account", null)
			var eff_p: Dictionary = city_p
			var is_city_def: bool = true
			if raw_owner != null:
				var rp2: Dictionary = _parse_acct_ref(raw_owner)
				if not rp2.is_empty() and rp2["key"] != city_key:
					eff_p = rp2
					is_city_def = false
			var w_paid2: int = int(ws_rec["wages_paid"])
			var cap_w2: int = int(ws_rec.get("capitalized_wages_raw", 0))
			var cap_lr2: int = int(ws_rec.get("capitalized_land_rent_raw", 0))
			var period_w_paid2: int = w_paid2 - cap_w2
			var out_gid2: String = String(ws_rec["output_good_id"])
			var recipe2: String = String(ws_rec.get("recipe_id", ""))
			if recipe2.is_empty():
				recipe2 = out_gid2
			if is_city_def:
				if period_w_paid2 != 0:
					city_wages_raw += period_w_paid2
			else:
				if period_w_paid2 != 0:
					var ek: String = eff_p["key"]
					other_wages[ek] = other_wages.get(ek, 0) + period_w_paid2
					other_wages_refs[ek] = eff_p
				if cap_lr2 > 0:
					var ek_lr: String = eff_p["key"]
					other_cap_lr[ek_lr] = other_cap_lr.get(ek_lr, 0) + cap_lr2
					other_cap_lr_refs[ek_lr] = eff_p
			var gb2: WorkshopGroupPnLBucket = _ensure_group_bucket(
				city_grp_cache, other_groups, eff_p, is_city_def, city_id, recipe2, out_gid2)

			var out_raw2: int = int(ws_rec["output_quantity"])
			var lr2: int = int(ws_rec.get("workshop_land_rent_raw", 0))
			gb2.wages_paid_raw += w_paid2
			if lr2 > 0:
				gb2.land_rent_raw += lr2
			gb2.workshop_days += 1
			if out_raw2 > 0:
				gb2.producing_days += 1
				gb2.output_qty_raw += out_raw2
			gb2.locked_worker_days += int(ws_rec["locked_workers"])
			gb2.max_worker_days += int(ws_rec["max_workers"])

			var mkt_settled2: bool = bool(ws_rec.get("market_settled", false))
			if mkt_settled2:
				var mkt_in2: int = int(ws_rec["market_input_cost_raw"])
				var mkt_out2: int = int(ws_rec["market_output_revenue_raw"])
				var city_cogs2: int = int(ws_rec["city_warehouse_input_cogs_raw"])
				if mkt_in2 > 0:
					c_b.sales_revenue_raw += mkt_in2
				if city_cogs2 > 0:
					c_b.cogs_raw += city_cogs2
				if (mkt_out2 > 0 or mkt_in2 > 0) and eff_p["type"] != ACCT_MARS_POOL:
					var ws_b2: PnLBucket = _acct_bucket_parsed(eff_p)
					ws_b2.sales_revenue_raw += mkt_out2
					ws_b2.cogs_raw += mkt_in2
					var nf_ws2: Variant = _non_fleet_bucket_parsed(eff_p)
					if nf_ws2 != null:
						(nf_ws2 as PnLBucket).sales_revenue_raw += mkt_out2
						(nf_ws2 as PnLBucket).cogs_raw += mkt_in2
				gb2.internal_output_value_raw += mkt_out2
				gb2.internal_input_cost_raw += mkt_in2
			else:
				if out_raw2 > 0:
					gb2._day_out_raw += out_raw2
				for inp2_v in ws_rec.get("inputs_consumed", []):
					var inp2: Array = inp2_v
					var iq2: int = int(inp2[1])
					if iq2 > 0:
						var igid2: String = String(inp2[0])
						gb2._day_in_raw[igid2] = gb2._day_in_raw.get(igid2, 0) + iq2

			if eff_p["type"] == ACCT_CITY_LORD:
				var lwb2: PnLBucket = _lord_ws_bucket_parsed(eff_p)
				var tier2: int = int(ws_rec["tier"])
				if not _workshop_tier_stats.has(tier2):
					_workshop_tier_stats[tier2] = WorkshopTierStats.new()
				var ts2: WorkshopTierStats = _workshop_tier_stats[tier2]
				if mkt_settled2:
					var m_out2: int = int(ws_rec["market_output_revenue_raw"])
					var m_in2: int = int(ws_rec["market_input_cost_raw"])
					lwb2.sales_revenue_raw += m_out2
					lwb2.cogs_raw += m_in2
					ts2.bucket.sales_revenue_raw += m_out2
					ts2.bucket.cogs_raw += m_in2
				if w_paid2 > 0:
					lwb2.workshop_wages_raw += w_paid2
					ts2.bucket.workshop_wages_raw += w_paid2
				ts2.workshop_days += 1

	if city_wages_raw != 0:
		c_b.workshop_wages_raw += city_wages_raw
	for ok2 in other_wages:
		var w_raw: int = int(other_wages[ok2])
		var op2: Dictionary = other_wages_refs[ok2]
		if op2["type"] != ACCT_MARS_POOL:
			_acct_bucket_parsed(op2).workshop_wages_raw += w_raw
			var nf_o: Variant = _non_fleet_bucket_parsed(op2)
			if nf_o != null:
				(nf_o as PnLBucket).workshop_wages_raw += w_raw
	for ok_lr2 in other_cap_lr:
		var cap_lr_raw: int = int(other_cap_lr[ok_lr2])
		var op_lr: Dictionary = other_cap_lr_refs[ok_lr2]
		if op_lr["type"] != ACCT_MARS_POOL:
			_acct_bucket_parsed(op_lr).land_rent_raw -= cap_lr_raw
			var nf_lr2: Variant = _non_fleet_bucket_parsed(op_lr)
			if nf_lr2 != null:
				(nf_lr2 as PnLBucket).land_rent_raw -= cap_lr_raw

	var parsed_prices: Dictionary = {}
	for gid_v in locked_market_prices:
		parsed_prices[String(gid_v)] = _parse_bf(locked_market_prices[gid_v])

	for gb_v in city_grp_cache.values():
		_flush_group_internal_day(gb_v as WorkshopGroupPnLBucket, parsed_prices)
	for gb_v2 in other_groups.values():
		_flush_group_internal_day(gb_v2 as WorkshopGroupPnLBucket, parsed_prices)


func _flush_group_internal_day(gb: WorkshopGroupPnLBucket, parsed_prices: Dictionary) -> void:
	if gb._day_out_raw > 0:
		if parsed_prices.has(gb.output_good_id):
			gb.internal_output_value_raw += _internal_transfer_value_raw(gb._day_out_raw, parsed_prices[gb.output_good_id])
		gb._day_out_raw = 0
	if not gb._day_in_raw.is_empty():
		for inp_gid_v in gb._day_in_raw:
			var inp_gid: String = String(inp_gid_v)
			if parsed_prices.has(inp_gid):
				gb.internal_input_cost_raw += _internal_transfer_value_raw(
					int(gb._day_in_raw[inp_gid_v]), parsed_prices[inp_gid])
		gb._day_in_raw.clear()


func record_crew_wages(crew_payments: Array) -> void:
	for rec_v in crew_payments:
		var rec: Dictionary = rec_v
		var amt_raw: int = int(rec["amount_raw"])
		if amt_raw <= 0:
			continue
		var owner_p: Dictionary = _parse_acct_ref(rec["owner_account"])
		if owner_p["type"] == ACCT_MARS_POOL:
			continue
		_acct_bucket_parsed(owner_p).crew_wages_raw += amt_raw
		var fid: String = String(rec["fleet_id"])
		var fb: Variant = _fleet_or_non_fleet_bucket(owner_p, fid)
		if fb != null:
			(fb as PnLBucket).crew_wages_raw += amt_raw


func record_daily_fleet_capital(ctx: Dictionary) -> void:
	var day_cap_raw: int = 0
	var ms_big: PackedInt64Array = BigInt.from_int(_money_scale)
	for fl_v in _extract_fleets(ctx):
		var fl: Object = fl_v as Object
		var op: Dictionary = _parse_acct_ref(fl.get("owner_account_ref"))
		if op.get("type", "") != ACCT_TRADER:
			continue
		for sh_v in (fl.get("ships") as Array):
			var sh: Dictionary = sh_v
			var st: Dictionary = sh["ship_type"]
			var eff_ref: Array = _parse_bf(st["effective_reference_price"])
			var num_big: PackedInt64Array = BigInt.mul(eff_ref[BigFrac.NUM], ms_big)
			day_cap_raw += BigInt.to_int(BigInt.floor_div(num_big, eff_ref[BigFrac.DEN]))
	_trader_fleet_cap_days_raw += day_cap_raw
	_sim_days_recorded += 1


# ---------------------------------------------------------------- 三大零誤差對帳驗算

func verify_cash_reconciliation(ctx: Dictionary) -> Dictionary:
	var cur_inv: Dictionary = _inventory_value_by_account(ctx)
	var led: Ledger = ctx["ledger"] as Ledger
	var records: Array = []
	var max_abs_diff: int = 0

	for idx_v in led.sorted_indices():
		var idx: int = int(idx_v)
		if led.account_type_of(idx) == Ledger.AccountType.MARS_POOL:
			continue
		var acct_ref: Array = _ref_from_ledger(led, idx)
		var acct_key: String = _acct_key_from_ledger(led, idx)
		var b: PnLBucket = _account_buckets.get(acct_key, PnLBucket.new())
		var cash_delta: int = led.balance_of(idx) - led.initial_balance_of(idx)
		var inv_delta: int = cur_inv.get(acct_key, 0) - _initial_inventory_raw.get(acct_key, 0)
		var op_net: int = b.operating_net_profit_raw()
		var capex: int = b.total_capex_raw()
		var non_op: int = b.non_operating_net_raw
		var non_op_exp: int = b.non_operating_expense_raw
		var expected_cash_delta: int = op_net - inv_delta - capex + non_op - non_op_exp
		var diff_raw: int = cash_delta - expected_cash_delta
		var abs_diff: int = absi(diff_raw)
		if abs_diff > max_abs_diff:
			max_abs_diff = abs_diff
		records.append({
			"account": acct_ref,
			"account_key": acct_key,
			"cash_delta_raw": cash_delta,
			"inventory_delta_raw": inv_delta,
			"operating_net_profit_raw": op_net,
			"capex_raw": capex,
			"non_operating_net_raw": non_op,
			"non_operating_expense_raw": non_op_exp,
			"expected_cash_delta_raw": expected_cash_delta,
			"diff_raw": diff_raw,
		})

	return {
		"records": records,
		"max_abs_diff_raw": max_abs_diff,
	}


func verify_fleet_to_owner_reconciliation(ctx: Dictionary) -> Dictionary:
	var active_by_owner: Dictionary = {}
	for fl_v in _extract_fleets(ctx):
		var fl: Object = fl_v as Object
		var fid: String = String(fl.get("fleet_id"))
		if not _fleet_buckets.has(fid):
			continue
		var op: Dictionary = _parse_acct_ref(fl.get("owner_account_ref"))
		var ok_key: String = op["key"]
		if not _acct_refs.has(ok_key):
			_acct_refs[ok_key] = op["ref"]
		if not active_by_owner.has(ok_key):
			active_by_owner[ok_key] = PnLBucket.new()
		(active_by_owner[ok_key] as PnLBucket).add_from(_fleet_buckets[fid] as PnLBucket)

	var owners_set: Dictionary = {}
	var owner_refs: Dictionary = _acct_refs.duplicate()
	var led: Ledger = ctx["ledger"] as Ledger
	for idx_v in led.sorted_indices():
		var idx: int = int(idx_v)
		var at: int = led.account_type_of(idx)
		if at == Ledger.AccountType.TRADER or at == Ledger.AccountType.PLAYER:
			var aref: Array = _ref_from_ledger(led, idx)
			var akey: String = "%s%s%s" % [aref[0], KEY_SEP, aref[1]]
			owners_set[akey] = true
			owner_refs[akey] = aref
	for k in active_by_owner:
		owners_set[k] = true
	for k in _retired_fleet_buckets:
		owners_set[k] = true
	for k in _owner_non_fleet_buckets:
		owners_set[k] = true

	var records: Array = []
	var max_abs_diff: int = 0
	for ok_str in _sorted_keys_by_acct_ref(owners_set.keys(), owner_refs):
		var owner_total: PnLBucket = _account_buckets.get(ok_str, PnLBucket.new())
		var recon: PnLBucket = PnLBucket.new()
		if active_by_owner.has(ok_str):
			recon.add_from(active_by_owner[ok_str] as PnLBucket)
		if _retired_fleet_buckets.has(ok_str):
			recon.add_from(_retired_fleet_buckets[ok_str] as PnLBucket)
		if _owner_non_fleet_buckets.has(ok_str):
			recon.add_from(_owner_non_fleet_buckets[ok_str] as PnLBucket)

		var rev_diff: int = owner_total.total_revenue_raw() - recon.total_revenue_raw()
		var cogs_diff: int = owner_total.cogs_raw - recon.cogs_raw
		var opex_diff: int = owner_total.total_opex_raw() - recon.total_opex_raw()
		var net_diff: int = owner_total.operating_net_profit_raw() - recon.operating_net_profit_raw()
		var capex_diff: int = owner_total.total_capex_raw() - recon.total_capex_raw()
		var non_op_exp_diff: int = owner_total.non_operating_expense_raw - recon.non_operating_expense_raw
		var rec_max: int = maxi(
			maxi(maxi(absi(rev_diff), absi(cogs_diff)), maxi(absi(opex_diff), absi(net_diff))),
			maxi(absi(capex_diff), absi(non_op_exp_diff)))
		if rec_max > max_abs_diff:
			max_abs_diff = rec_max
		records.append({
			"owner_account": owner_refs[ok_str],
			"owner_key": ok_str,
			"revenue_diff_raw": rev_diff,
			"cogs_diff_raw": cogs_diff,
			"opex_diff_raw": opex_diff,
			"net_profit_diff_raw": net_diff,
			"capex_diff_raw": capex_diff,
			"non_operating_expense_diff_raw": non_op_exp_diff,
			"max_abs_diff_raw": rec_max,
		})

	return {
		"records": records,
		"max_abs_diff_raw": max_abs_diff,
	}


## 第 20 條硬紅線：所有獨立城主 CITY_LORD 工坊實業＋住宅收租分部對城主合併總帳 0 誤差驗算。
func verify_city_lord_division_reconciliation(ctx: Dictionary) -> Dictionary:
	var owners_set: Dictionary = {}
	var owner_refs: Dictionary = _acct_refs.duplicate()
	var led: Ledger = ctx["ledger"] as Ledger
	for idx_v in led.sorted_indices():
		var idx: int = int(idx_v)
		if led.account_type_of(idx) == Ledger.AccountType.CITY_LORD:
			var aref: Array = _ref_from_ledger(led, idx)
			var akey: String = "%s%s%s" % [aref[0], KEY_SEP, aref[1]]
			owners_set[akey] = true
			owner_refs[akey] = aref
	for k in _city_lord_workshop_buckets:
		owners_set[k] = true
	for k in _city_lord_housing_buckets:
		owners_set[k] = true

	var records: Array = []
	var max_abs_diff: int = 0
	for ok_str in _sorted_keys_by_acct_ref(owners_set.keys(), owner_refs):
		var owner_total: PnLBucket = _account_buckets.get(ok_str, PnLBucket.new())
		var recon: PnLBucket = PnLBucket.new()
		if _city_lord_workshop_buckets.has(ok_str):
			recon.add_from(_city_lord_workshop_buckets[ok_str] as PnLBucket)
		if _city_lord_housing_buckets.has(ok_str):
			recon.add_from(_city_lord_housing_buckets[ok_str] as PnLBucket)

		var rev_diff: int = owner_total.total_revenue_raw() - recon.total_revenue_raw()
		var cogs_diff: int = owner_total.cogs_raw - recon.cogs_raw
		var opex_diff: int = owner_total.total_opex_raw() - recon.total_opex_raw()
		var net_diff: int = owner_total.operating_net_profit_raw() - recon.operating_net_profit_raw()
		var capex_diff: int = owner_total.total_capex_raw() - recon.total_capex_raw()
		var capex_h_diff: int = owner_total.capex_housing_raw - recon.capex_housing_raw
		var capex_ws_diff: int = owner_total.capex_workshop_raw - recon.capex_workshop_raw
		var rec_max: int = maxi(
			maxi(maxi(absi(rev_diff), absi(cogs_diff)), maxi(absi(opex_diff), absi(net_diff))),
			maxi(absi(capex_diff), maxi(absi(capex_h_diff), absi(capex_ws_diff))))
		if rec_max > max_abs_diff:
			max_abs_diff = rec_max
		records.append({
			"owner_account": owner_refs[ok_str],
			"owner_key": ok_str,
			"revenue_diff_raw": rev_diff,
			"cogs_diff_raw": cogs_diff,
			"opex_diff_raw": opex_diff,
			"net_profit_diff_raw": net_diff,
			"capex_diff_raw": capex_diff,
			"capex_housing_diff_raw": capex_h_diff,
			"capex_workshop_diff_raw": capex_ws_diff,
			"max_abs_diff_raw": rec_max,
		})

	return {
		"records": records,
		"max_abs_diff_raw": max_abs_diff,
	}


# ---------------------------------------------------------------- 結構化零 float 財務與對帳摘要

static func _ratio_pct_pair_and_text(num_big: PackedInt64Array, den_big: PackedInt64Array) -> Array:
	if BigInt.sign_of(den_big) <= 0:
		return [null, "-"]
	var r: Array = BigFrac.make(num_big, den_big)
	var pct: Array = BigFrac.mul(r, BigFrac.from_int(PERCENT_MULTIPLIER))
	return [BigFrac.to_text_pair(pct), format_big_frac_pct(r)]


static func _div_pair_and_text(num_big: PackedInt64Array, den_big: PackedInt64Array) -> Array:
	if BigInt.sign_of(den_big) <= 0 or BigInt.sign_of(num_big) <= 0:
		return [null, "-"]
	var r: Array = BigFrac.make(num_big, den_big)
	return [BigFrac.to_text_pair(r), format_big_frac_decimal(r)]


static func _median_big_frac(sorted_vals: Array) -> Array:
	var n: int = sorted_vals.size()
	if n == 0:
		return []
	var mid: int = n / HALF_DIVISOR
	if n % HALF_DIVISOR == 1:
		return sorted_vals[mid]
	return BigFrac.div(BigFrac.add(sorted_vals[mid - 1], sorted_vals[mid]), BigFrac.from_int(HALF_DIVISOR))


static func _quantile_big_summary(vals: Array) -> Dictionary:
	if vals.is_empty():
		return {"median_pair": null, "min_pair": null, "max_pair": null}
	var sorted_v: Array = vals.duplicate()
	sorted_v.sort_custom(func(a: Array, b: Array) -> bool:
		return BigFrac.cmp(a, b) < 0)
	var med: Array = _median_big_frac(sorted_v)
	return {
		"median_pair": BigFrac.to_text_pair(med),
		"min_pair": BigFrac.to_text_pair(sorted_v[0]),
		"max_pair": BigFrac.to_text_pair(sorted_v[sorted_v.size() - 1]),
	}


static func _unwrap_str_or_default(map_v: Variant, key: String, fallback: String) -> String:
	if map_v is Dictionary and (map_v as Dictionary).has(key):
		return String((map_v as Dictionary)[key])
	return fallback


func export_exact_summary(ctx: Dictionary, options: Dictionary = {}) -> Dictionary:
	var cash_recon: Dictionary = verify_cash_reconciliation(ctx)
	var fleet_recon: Dictionary = verify_fleet_to_owner_reconciliation(ctx)
	var led: Ledger = ctx["ledger"] as Ledger
	var trader_archetypes: Variant = options.get("trader_archetypes", null)
	var ship_type_names: Variant = options.get("ship_type_names", null)
	var fleet_mandate_roles: Variant = options.get("fleet_mandate_roles", null)
	var pct_mult: Array = BigFrac.from_int(PERCENT_MULTIPLIER)

	var traders_total: PnLBucket = PnLBucket.new()
	var by_archetype: Dictionary = {}
	var city_total: PnLBucket = PnLBucket.new()
	var city_lord_total: PnLBucket = PnLBucket.new()
	var city_treasury_total: PnLBucket = PnLBucket.new()
	var gov_total: PnLBucket = PnLBucket.new()
	var dockyard_total: PnLBucket = PnLBucket.new()
	var lighterage_total: PnLBucket = PnLBucket.new()
	var player_total: PnLBucket = PnLBucket.new()

	var city_count: int = 0
	var city_lord_count: int = 0
	var city_treasury_count: int = 0
	var player_count: int = 0
	var city_lord_entries: Array = []
	var city_treasury_map: Dictionary = {}

	for idx_v in led.sorted_indices():
		var idx: int = int(idx_v)
		var at: int = led.account_type_of(idx)
		if at == Ledger.AccountType.MARS_POOL:
			continue
		var aref: Array = _ref_from_ledger(led, idx)
		var akey: String = "%s%s%s" % [aref[0], KEY_SEP, aref[1]]
		var b: PnLBucket = _account_buckets.get(akey, PnLBucket.new())
		if at == Ledger.AccountType.TRADER:
			traders_total.add_from(b)
			var arch: String = _unwrap_str_or_default(trader_archetypes, String(aref[1]), "unknown")
			if not by_archetype.has(arch):
				by_archetype[arch] = PnLBucket.new()
			(by_archetype[arch] as PnLBucket).add_from(b)
		elif at == Ledger.AccountType.CITY:
			city_total.add_from(b)
			city_count += 1
		elif at == Ledger.AccountType.CITY_LORD:
			city_lord_total.add_from(b)
			city_lord_count += 1
			city_lord_entries.append([idx, aref, akey])
		elif at == Ledger.AccountType.CITY_TREASURY:
			city_treasury_total.add_from(b)
			city_treasury_count += 1
			city_treasury_map[String(aref[1])] = [idx, akey]
		elif at == Ledger.AccountType.GOV:
			gov_total.add_from(b)
		elif at == Ledger.AccountType.DOCKYARD:
			dockyard_total.add_from(b)
		elif at == Ledger.AccountType.LIGHTERAGE:
			lighterage_total.add_from(b)
		elif at == Ledger.AccountType.PLAYER:
			player_total.add_from(b)
			player_count += 1

	var arch_out: Dictionary = {}
	var arch_keys: Array = by_archetype.keys()
	arch_keys.sort()
	for ak in arch_keys:
		arch_out[String(ak)] = (by_archetype[ak] as PnLBucket).to_exact_dict(_money_scale)

	# 現役散商船隊統計
	var fleet_gm_pcts: Array = []
	var fleet_nm_pcts: Array = []
	var active_fleet_count: int = 0
	var positive_net_fleets: int = 0
	var by_type_acc: Dictionary = {}
	var by_type_order: Array = []
	var top_candidates: Array = []
	var bottom_candidates: Array = []

	for fl_v in _extract_fleets(ctx):
		var fl: Object = fl_v as Object
		var fop: Dictionary = _parse_acct_ref(fl.get("owner_account_ref"))
		if fop.get("type", "") != ACCT_TRADER:
			continue
		active_fleet_count += 1
		var fid: String = String(fl.get("fleet_id"))
		var fb: PnLBucket = _fleet_buckets.get(fid, PnLBucket.new())
		if fb.operating_net_profit_raw() > 0:
			positive_net_fleets += 1
		var gm_r: Array = fb.gross_margin_ratio_big()
		var nm_r: Array = fb.operating_net_margin_ratio_big()
		if not gm_r.is_empty():
			fleet_gm_pcts.append(BigFrac.mul(gm_r, pct_mult))
		if not nm_r.is_empty():
			fleet_nm_pcts.append(BigFrac.mul(nm_r, pct_mult))

		var ship_counts: Dictionary = {}
		var ship_order: Array = []
		var fl_ships: Array = fl.get("ships") as Array
		for sh_v in fl_ships:
			var sh: Dictionary = sh_v
			var st_id: String = String(sh["ship_type_id"])
			if not ship_counts.has(st_id):
				ship_order.append(st_id)
			ship_counts[st_id] = ship_counts.get(st_id, 0) + 1
		var primary_st_id: String = "unknown"
		var best_cnt: int = -1
		for st_id in ship_order:
			var c: int = int(ship_counts[st_id])
			if c > best_cnt:
				best_cnt = c
				primary_st_id = st_id
		var primary_st_name: String = _unwrap_str_or_default(ship_type_names, primary_st_id, primary_st_id)
		if not by_type_acc.has(primary_st_id):
			by_type_order.append(primary_st_id)
			by_type_acc[primary_st_id] = {
				"ship_type_id": primary_st_id,
				"name_zh_tw": primary_st_name,
				"active_fleet_count": 0,
				"positive_net_profit_fleets": 0,
				"final_ship_count": 0,
				"bucket": PnLBucket.new(),
			}
		var t_acc: Dictionary = by_type_acc[primary_st_id]
		t_acc["active_fleet_count"] += 1
		if fb.operating_net_profit_raw() > 0:
			t_acc["positive_net_profit_fleets"] += 1
		t_acc["final_ship_count"] += fl_ships.size()
		(t_acc["bucket"] as PnLBucket).add_from(fb)

		if not nm_r.is_empty() or fb.operating_net_profit_raw() < 0:
			var oid: String = fop["entity_id"]
			var m_role: String = _unwrap_str_or_default(fleet_mandate_roles, fid, "unassigned")
			var m_track: String = "liner" if LINER_MANDATE_ROLES.find(m_role) >= 0 else ("roamer" if m_role == ROAMER_MANDATE_ROLE else "unassigned")
			var sbt_keys: Array = ship_order.duplicate()
			var first_idx_map: Dictionary = {}
			for idx_o in range(ship_order.size()):
				first_idx_map[ship_order[idx_o]] = idx_o
			sbt_keys.sort_custom(func(a: String, b_id: String) -> bool:
				var ca: int = int(ship_counts[a])
				var cb: int = int(ship_counts[b_id])
				if ca != cb:
					return ca > cb
				return int(first_idx_map[a]) < int(first_idx_map[b_id]))
			var ships_by_type: Array = []
			for st_k in sbt_keys:
				ships_by_type.append({
					"ship_type_id": st_k,
					"name_zh_tw": _unwrap_str_or_default(ship_type_names, String(st_k), String(st_k)),
					"count": int(ship_counts[st_k]),
				})
			var meta: Dictionary = {
				"fleet_id": fid,
				"owner_id": oid,
				"owner_account": fop["key"],
				"archetype": _unwrap_str_or_default(trader_archetypes, oid, "unknown"),
				"primary_ship_type_id": primary_st_id,
				"primary_ship_type_name_zh_tw": primary_st_name,
				"ship_count": fl_ships.size(),
				"ships_by_type": ships_by_type,
				"mandate_role": m_role,
				"mandate_track": m_track,
				"bucket": fb,
			}
			if not nm_r.is_empty():
				top_candidates.append([nm_r, fb.operating_net_profit_raw(), fid, meta])
				bottom_candidates.append([1, nm_r, fb.operating_net_profit_raw(), fid, meta])
			else:
				bottom_candidates.append([0, BigFrac.zero(), fb.operating_net_profit_raw(), fid, meta])

	var ordered_st_ids: Array = []
	var seen_st: Dictionary = {}
	if ship_type_names is Dictionary:
		for st_k2 in (ship_type_names as Dictionary):
			var s_k2: String = String(st_k2)
			if by_type_acc.has(s_k2) and not seen_st.has(s_k2):
				ordered_st_ids.append(s_k2)
				seen_st[s_k2] = true
	var rem_st: Array = by_type_acc.keys()
	rem_st.sort()
	for s_k3 in rem_st:
		if not seen_st.has(String(s_k3)):
			ordered_st_ids.append(String(s_k3))
	var fleet_by_ship_type: Array = []
	for st_id3 in ordered_st_ids:
		var t_acc3: Dictionary = by_type_acc[st_id3]
		var entry3: Dictionary = (t_acc3["bucket"] as PnLBucket).to_exact_dict(_money_scale)
		entry3["ship_type_id"] = t_acc3["ship_type_id"]
		entry3["name_zh_tw"] = t_acc3["name_zh_tw"]
		entry3["active_fleet_count"] = t_acc3["active_fleet_count"]
		entry3["positive_net_profit_fleets"] = t_acc3["positive_net_profit_fleets"]
		entry3["final_ship_count"] = t_acc3["final_ship_count"]
		fleet_by_ship_type.append(entry3)

	var retired_traders: PnLBucket = PnLBucket.new()
	for rkey in _retired_fleet_buckets:
		var rp3: Dictionary = _parse_acct_ref(rkey)
		if rp3.get("type", "") == ACCT_TRADER:
			retired_traders.add_from(_retired_fleet_buckets[rkey] as PnLBucket)
	var non_fleet_traders: PnLBucket = PnLBucket.new()
	for nkey in _owner_non_fleet_buckets:
		var np3: Dictionary = _parse_acct_ref(nkey)
		if np3.get("type", "") == ACCT_TRADER:
			non_fleet_traders.add_from(_owner_non_fleet_buckets[nkey] as PnLBucket)

	top_candidates.sort_custom(func(a: Array, b_arr: Array) -> bool:
		var c: int = BigFrac.cmp(a[0], b_arr[0])
		if c != 0:
			return c > 0
		if int(a[1]) != int(b_arr[1]):
			return int(a[1]) > int(b_arr[1])
		return String(a[2]) < String(b_arr[2]))
	bottom_candidates.sort_custom(func(a: Array, b_arr: Array) -> bool:
		if int(a[0]) != int(b_arr[0]):
			return int(a[0]) < int(b_arr[0])
		var c: int = BigFrac.cmp(a[1], b_arr[1])
		if c != 0:
			return c < 0
		if int(a[2]) != int(b_arr[2]):
			return int(a[2]) < int(b_arr[2])
		return String(a[3]) < String(b_arr[3]))

	var top_5: Array = []
	for i in range(mini(TOP_BOTTOM_RANK_LIMIT, top_candidates.size())):
		var m_t: Dictionary = top_candidates[i][3]
		var s_t: Dictionary = (m_t["bucket"] as PnLBucket).to_exact_dict(_money_scale)
		for mk in ["fleet_id", "owner_id", "owner_account", "archetype", "primary_ship_type_id", "primary_ship_type_name_zh_tw", "ship_count", "ships_by_type", "mandate_role", "mandate_track"]:
			s_t[mk] = m_t[mk]
		top_5.append(s_t)
	var bottom_5: Array = []
	for i2 in range(mini(TOP_BOTTOM_RANK_LIMIT, bottom_candidates.size())):
		var m_b: Dictionary = bottom_candidates[i2][4]
		var s_b2: Dictionary = (m_b["bucket"] as PnLBucket).to_exact_dict(_money_scale)
		for mk2 in ["fleet_id", "owner_id", "owner_account", "archetype", "primary_ship_type_id", "primary_ship_type_name_zh_tw", "ship_count", "ships_by_type", "mandate_role", "mandate_track"]:
			s_b2[mk2] = m_b[mk2]
		bottom_5.append(s_b2)

	var pos_fleet_pct_pair: Variant = BigFrac.to_text_pair(BigFrac.mul(BigFrac.make_ints(positive_net_fleets, active_fleet_count), pct_mult)) if active_fleet_count > 0 else null

	# 工坊群組
	var ws_out_raw: int = 0
	var ws_in_raw: int = 0
	var ws_wages_raw: int = 0
	var ws_lr_raw: int = 0
	var positive_ws_groups: int = 0
	var operating_groups: Array = []
	var margin_groups: Array = []
	var by_recipe: Dictionary = {}

	var sorted_gbs: Array = _workshop_group_buckets.values()
	sorted_gbs.sort_custom(func(a: WorkshopGroupPnLBucket, b_gb: WorkshopGroupPnLBucket) -> bool:
		if a.owner_account_ref[0] != b_gb.owner_account_ref[0]:
			return String(a.owner_account_ref[0]) < String(b_gb.owner_account_ref[0])
		if a.owner_account_ref[1] != b_gb.owner_account_ref[1]:
			return String(a.owner_account_ref[1]) < String(b_gb.owner_account_ref[1])
		if a.city_id != b_gb.city_id:
			return a.city_id < b_gb.city_id
		return a.recipe_id < b_gb.recipe_id)
	for gb_obj_v in sorted_gbs:
		var gb: WorkshopGroupPnLBucket = gb_obj_v as WorkshopGroupPnLBucket
		ws_out_raw += gb.internal_output_value_raw
		ws_in_raw += gb.internal_input_cost_raw
		ws_wages_raw += gb.wages_paid_raw
		ws_lr_raw += gb.land_rent_raw
		if gb.workshop_days > 0:
			operating_groups.append(gb)
		if gb.net_profit_raw() > 0:
			positive_ws_groups += 1
		var nm_g: Array = gb.net_margin_ratio_big()
		if not nm_g.is_empty():
			margin_groups.append([nm_g, gb])
		if not by_recipe.has(gb.recipe_id):
			by_recipe[gb.recipe_id] = {
				"recipe_id": gb.recipe_id,
				"output_good_id": gb.output_good_id,
				"group_count": 0,
				"positive_net_groups": 0,
				"internal_output_value_raw": 0,
				"internal_input_cost_raw": 0,
				"wages_paid_raw": 0,
				"land_rent_raw": 0,
				"output_qty_raw": 0,
			}
		var ra: Dictionary = by_recipe[gb.recipe_id]
		ra["group_count"] += 1
		if gb.net_profit_raw() > 0:
			ra["positive_net_groups"] += 1
		ra["internal_output_value_raw"] += gb.internal_output_value_raw
		ra["internal_input_cost_raw"] += gb.internal_input_cost_raw
		ra["wages_paid_raw"] += gb.wages_paid_raw
		ra["land_rent_raw"] += gb.land_rent_raw
		ra["output_qty_raw"] += gb.output_qty_raw

	var sorted_desc: Array = margin_groups.duplicate()
	sorted_desc.sort_custom(func(a: Array, b_arr: Array) -> bool:
		var c: int = BigFrac.cmp(a[0], b_arr[0])
		if c != 0:
			return c > 0
		var ga: WorkshopGroupPnLBucket = a[1]
		var gb_b: WorkshopGroupPnLBucket = b_arr[1]
		if ga.net_profit_raw() != gb_b.net_profit_raw():
			return ga.net_profit_raw() > gb_b.net_profit_raw()
		if ga.city_id != gb_b.city_id:
			return ga.city_id < gb_b.city_id
		return ga.recipe_id < gb_b.recipe_id)
	var sorted_asc: Array = margin_groups.duplicate()
	sorted_asc.sort_custom(func(a: Array, b_arr: Array) -> bool:
		var c: int = BigFrac.cmp(a[0], b_arr[0])
		if c != 0:
			return c < 0
		var ga: WorkshopGroupPnLBucket = a[1]
		var gb_b: WorkshopGroupPnLBucket = b_arr[1]
		if ga.net_profit_raw() != gb_b.net_profit_raw():
			return ga.net_profit_raw() < gb_b.net_profit_raw()
		if ga.city_id != gb_b.city_id:
			return ga.city_id < gb_b.city_id
		return ga.recipe_id < gb_b.recipe_id)

	var top_5_g: Array = []
	for i in range(mini(TOP_BOTTOM_RANK_LIMIT, sorted_desc.size())):
		top_5_g.append((sorted_desc[i][1] as WorkshopGroupPnLBucket).to_exact_dict(_money_scale, _qty_scale))
	var bottom_5_g: Array = []
	for i2 in range(mini(TOP_BOTTOM_RANK_LIMIT, sorted_asc.size())):
		bottom_5_g.append((sorted_asc[i2][1] as WorkshopGroupPnLBucket).to_exact_dict(_money_scale, _qty_scale))

	var recipe_keys: Array = by_recipe.keys()
	recipe_keys.sort()
	var recipe_list: Array = []
	for r_id in recipe_keys:
		var ri: Dictionary = by_recipe[r_id]
		var r_out: int = int(ri["internal_output_value_raw"])
		var r_in: int = int(ri["internal_input_cost_raw"])
		var r_wages: int = int(ri["wages_paid_raw"])
		var r_lr: int = int(ri["land_rent_raw"])
		var r_gross: int = r_out - r_in
		var r_net: int = r_gross - r_wages - r_lr
		var rgm: Array = _ratio_pct_pair_and_text(BigInt.from_int(r_gross), BigInt.from_int(r_out))
		var rnm: Array = _ratio_pct_pair_and_text(BigInt.from_int(r_net), BigInt.from_int(r_out))
		var r_entry: Dictionary = {
			"recipe_id": String(r_id),
			"output_good_id": ri["output_good_id"],
			"group_count": ri["group_count"],
			"positive_net_groups": ri["positive_net_groups"],
			"internal_output_value_raw": r_out,
			"internal_input_cost_raw": r_in,
			"gross_profit_raw": r_gross,
			"wages_paid_raw": r_wages,
			"net_profit_raw": r_net,
			"output_qty_raw": ri["output_qty_raw"],
			"gross_margin_pct_pair": rgm[0],
			"net_margin_pct_pair": rnm[0],
		}
		if r_lr > 0:
			r_entry["land_rent_raw"] = r_lr
		recipe_list.append(r_entry)

	var ws_gross: int = ws_out_raw - ws_in_raw
	var ws_net: int = ws_gross - ws_wages_raw - ws_lr_raw
	var ws_count: int = _workshop_group_buckets.size()
	var wsg_gm: Array = _ratio_pct_pair_and_text(BigInt.from_int(ws_gross), BigInt.from_int(ws_out_raw))
	var wsg_nm: Array = _ratio_pct_pair_and_text(BigInt.from_int(ws_net), BigInt.from_int(ws_out_raw))
	var ws_payload: Dictionary = {
		"group_count": ws_count,
		"active_group_count": operating_groups.size(),
		"positive_net_profit_count": positive_ws_groups,
		"positive_net_profit_pct_pair": BigFrac.to_text_pair(BigFrac.mul(BigFrac.make_ints(positive_ws_groups, ws_count), pct_mult)) if ws_count > 0 else null,
		"internal_output_value_raw": ws_out_raw,
		"internal_input_cost_raw": ws_in_raw,
		"gross_profit_raw": ws_gross,
		"wages_paid_raw": ws_wages_raw,
		"net_profit_raw": ws_net,
		"gross_margin_pct_pair": wsg_gm[0],
		"net_margin_pct_pair": wsg_nm[0],
		"top_5_by_net_margin": top_5_g,
		"bottom_5_by_net_margin": bottom_5_g,
		"by_recipe": recipe_list,
	}
	if ws_lr_raw > 0:
		ws_payload["land_rent_raw"] = ws_lr_raw

	var c_tot_d: Dictionary = city_total.to_exact_dict(_money_scale)
	c_tot_d["city_count"] = city_count
	var ct_tot_d: Variant = null
	if city_treasury_count > 0:
		var tmp_ct: Dictionary = city_treasury_total.to_exact_dict(_money_scale, true)
		tmp_ct["city_treasury_count"] = city_treasury_count
		ct_tot_d = tmp_ct
	var pl_tot_d: Variant = null
	if player_count > 0:
		var tmp_pl: Dictionary = player_total.to_exact_dict(_money_scale)
		tmp_pl["player_count"] = player_count
		pl_tot_d = tmp_pl

	var payload: Dictionary = {
		"accounting_cash_reconcile_max_diff_raw": cash_recon["max_abs_diff_raw"],
		"fleet_to_trader_pnl_max_diff_raw": fleet_recon["max_abs_diff_raw"],
		"traders_total": traders_total.to_exact_dict(_money_scale),
		"traders_by_archetype": arch_out,
		"cities_total": c_tot_d,
		"city_treasury_total": ct_tot_d,
		"gov_total": gov_total.to_exact_dict(_money_scale),
		"dockyard_total": dockyard_total.to_exact_dict(_money_scale),
		"lighterage_total": lighterage_total.to_exact_dict(_money_scale),
		"player_total": pl_tot_d,
		"fleet_profit_centers": {
			"active_fleet_count": active_fleet_count,
			"positive_net_profit_count": positive_net_fleets,
			"positive_net_profit_pct_pair": pos_fleet_pct_pair,
			"gross_margin_pct": _quantile_big_summary(fleet_gm_pcts),
			"net_margin_pct": _quantile_big_summary(fleet_nm_pcts),
			"by_ship_type": fleet_by_ship_type,
			"retired_fleets_total": retired_traders.to_exact_dict(_money_scale) if retired_traders.has_any_activity() else null,
			"non_fleet_traders_total": non_fleet_traders.to_exact_dict(_money_scale) if non_fleet_traders.has_any_activity() else null,
			"top_5_by_net_margin": top_5,
			"bottom_5_by_net_margin": bottom_5,
		},
		"workshop_groups": ws_payload,
	}

	var has_four_acct: bool = city_lord_count > 0 or city_treasury_count > 0
	if not has_four_acct:
		return payload

	var lord_div_recon: Dictionary = verify_city_lord_division_reconciliation(ctx)
	var ws_div_tot: PnLBucket = PnLBucket.new()
	var h_div_tot: PnLBucket = PnLBucket.new()
	var sim_days: int = maxi(1, _sim_days_recorded)

	city_lord_entries.sort_custom(func(a: Array, b_arr: Array) -> bool:
		return String(a[1][1]) < String(b_arr[1][1]))
	var city_lord_by_city: Dictionary = {}
	for ent in city_lord_entries:
		var acct_idx: int = int(ent[0])
		var cid: String = String(ent[1][1])
		var lkey: String = String(ent[2])
		var b_tot: PnLBucket = _account_buckets.get(lkey, PnLBucket.new())
		var b_ws: PnLBucket = _city_lord_workshop_buckets.get(lkey, PnLBucket.new())
		var b_h: PnLBucket = _city_lord_housing_buckets.get(lkey, PnLBucket.new())
		ws_div_tot.add_from(b_ws)
		h_div_tot.add_from(b_h)
		var cash_end_raw: int = led.balance_of(acct_idx)
		var min_cash_raw: int = led.min_balance_of(acct_idx)
		var ch: HousingZoneStats = _city_housing_stats.get(cid, HousingZoneStats.new())
		var equiv_b_days: Array = BigFrac.make_ints(ch.bed_days, _housing_standard_beds) if _housing_standard_beds > 0 else BigFrac.from_int(ch.building_days)
		var h_noi_raw: int = b_h.rent_income_raw - b_h.land_rent_raw
		var cap_days_bf: Array = BigFrac.mul(equiv_b_days, BigFrac.from_int(_housing_standard_capex_raw))
		var h_roi_pair: Variant = null
		var h_pb_pair: Variant = null
		var ann_num_bf: Array = BigFrac.make(
			BigInt.mul_ints([h_noi_raw, _days_per_year]), BigInt.from_int(1))
		if BigFrac.sign_of(cap_days_bf) > 0:
			var roi_r: Array = BigFrac.mul(BigFrac.div(ann_num_bf, cap_days_bf), pct_mult)
			h_roi_pair = BigFrac.to_text_pair(roi_r)
			if h_noi_raw > 0:
				h_pb_pair = BigFrac.to_text_pair(BigFrac.div(cap_days_bf, ann_num_bf))
		var h_nm: Array = b_h.operating_net_margin_ratio_big()
		var ws_nm: Array = b_ws.operating_net_margin_ratio_big()
		var eq_avg_bf: Array = BigFrac.div(equiv_b_days, BigFrac.from_int(sim_days)) if _sim_days_recorded > 0 else equiv_b_days
		city_lord_by_city[cid] = {
			"cash_end_raw": cash_end_raw,
			"min_cash_raw": min_cash_raw,
			"cash_end_text": format_money_raw(cash_end_raw, _money_scale),
			"min_cash_text": format_money_raw(min_cash_raw, _money_scale),
			"workshop_div": b_ws.to_exact_dict(_money_scale, true),
			"housing_div": b_h.to_exact_dict(_money_scale, true),
			"total_bucket": b_tot.to_exact_dict(_money_scale, true),
			"workshop_net_margin_pct_pair": BigFrac.to_text_pair(BigFrac.mul(ws_nm, pct_mult)) if not ws_nm.is_empty() else null,
			"housing_net_rent_margin_pct_pair": BigFrac.to_text_pair(BigFrac.mul(h_nm, pct_mult)) if not h_nm.is_empty() else null,
			"housing_annualized_roi_pct_pair": h_roi_pair,
			"housing_static_payback_years_pair": h_pb_pair,
			"housing_equiv_buildings_avg_pair": BigFrac.to_text_pair(eq_avg_bf),
		}

	var ct_cids_set: Dictionary = {}
	for ck in city_treasury_map:
		ct_cids_set[ck] = true
	for lk in city_lord_by_city:
		ct_cids_set[lk] = true
	var ct_cids: Array = ct_cids_set.keys()
	ct_cids.sort()
	var city_treasury_by_city: Dictionary = {}
	for cid in ct_cids:
		var ct_cash_raw: int = 0
		var ct_b: PnLBucket = PnLBucket.new()
		if city_treasury_map.has(cid):
			var info: Array = city_treasury_map[cid]
			ct_cash_raw = led.balance_of(int(info[0]))
			ct_b = _account_buckets.get(String(info[1]), PnLBucket.new())
		var ct_tot_rev: int = ct_b.total_revenue_raw()
		city_treasury_by_city[String(cid)] = {
			"cash_end_raw": ct_cash_raw,
			"land_rent_income_raw": ct_b.land_rent_income_raw,
			"trade_tax_income_raw": ct_b.city_tax_income_raw,
			"total_revenue_raw": ct_tot_rev,
			"cash_end_text": format_money_raw(ct_cash_raw, _money_scale),
			"land_rent_income_text": format_money_raw(ct_b.land_rent_income_raw, _money_scale),
			"trade_tax_income_text": format_money_raw(ct_b.city_tax_income_raw, _money_scale),
			"total_revenue_text": format_money_raw(ct_tot_rev, _money_scale),
		}

	# 三大賽道橫向對標（Shipping vs Workshops vs Housing，全程 BigFrac 無 float）
	var avg_ship_cap_bf: Array = BigFrac.zero()
	var ship_roi_pair: Variant = null
	var ship_pb_pair: Variant = null
	if _sim_days_recorded > 0 and _trader_fleet_cap_days_raw > 0:
		avg_ship_cap_bf = BigFrac.make_ints(_trader_fleet_cap_days_raw, _sim_days_recorded)
		var ann_ship_profit_bf: Array = BigFrac.make(
			BigInt.mul_ints([traders_total.operating_net_profit_raw(), _days_per_year]),
			BigInt.from_int(_sim_days_recorded))
		ship_roi_pair = BigFrac.to_text_pair(BigFrac.mul(BigFrac.div(ann_ship_profit_bf, avg_ship_cap_bf), pct_mult))
		if BigFrac.sign_of(ann_ship_profit_bf) > 0:
			ship_pb_pair = BigFrac.to_text_pair(BigFrac.div(avg_ship_cap_bf, ann_ship_profit_bf))
	var ship_gm: Array = traders_total.gross_margin_ratio_big()
	var ship_nm: Array = traders_total.operating_net_margin_ratio_big()
	var shipping_track: Dictionary = {
		"days": _sim_days_recorded,
		"total_revenue_raw": traders_total.total_revenue_raw(),
		"cogs_raw": traders_total.cogs_raw,
		"gross_profit_raw": traders_total.gross_profit_raw(),
		"gross_margin_pct_pair": BigFrac.to_text_pair(BigFrac.mul(ship_gm, pct_mult)) if not ship_gm.is_empty() else null,
		"trade_tax_raw": traders_total.trade_tax_raw,
		"crew_wages_raw": traders_total.crew_wages_raw,
		"ship_repair_raw": traders_total.ship_repair_raw,
		"lighterage_fee_raw": traders_total.lighterage_fee_raw,
		"total_opex_raw": traders_total.total_opex_raw(),
		"operating_net_profit_raw": traders_total.operating_net_profit_raw(),
		"operating_net_margin_pct_pair": BigFrac.to_text_pair(BigFrac.mul(ship_nm, pct_mult)) if not ship_nm.is_empty() else null,
		"avg_capital_deployed_pair": BigFrac.to_text_pair(BigFrac.div(avg_ship_cap_bf, BigFrac.from_int(_money_scale))),
		"annualized_capex_roi_pct_pair": ship_roi_pair,
		"static_payback_years_pair": ship_pb_pair,
	}

	var ws_tracks: Dictionary = {}
	var tot_ws_b: PnLBucket = PnLBucket.new()
	var tot_ws_days: int = 0
	var tot_ws_cap_days_big: PackedInt64Array = BigInt.zero()
	for t_lvl in VALID_WORKSHOP_TIERS:
		var ts3: WorkshopTierStats = _workshop_tier_stats.get(int(t_lvl), WorkshopTierStats.new())
		var tb: PnLBucket = ts3.bucket
		tot_ws_b.add_from(tb)
		tot_ws_days += ts3.workshop_days
		var std_cap: int = int(_workshop_standard_capex_by_tier_raw.get(int(t_lvl), 0))
		var t_cap_days_big: PackedInt64Array = BigInt.mul_ints([ts3.workshop_days, std_cap])
		tot_ws_cap_days_big = BigInt.add(tot_ws_cap_days_big, t_cap_days_big)
		var t_gm: Array = tb.gross_margin_ratio_big()
		var t_nm: Array = tb.operating_net_margin_ratio_big()
		var t_ann_big: PackedInt64Array = BigInt.mul_ints([tb.operating_net_profit_raw(), _days_per_year])
		var t_roi: Array = _ratio_pct_pair_and_text(t_ann_big, t_cap_days_big)
		var t_pb: Array = _div_pair_and_text(t_cap_days_big, t_ann_big)
		ws_tracks["T%d" % int(t_lvl)] = {
			"workshop_days": ts3.workshop_days,
			"total_revenue_raw": tb.total_revenue_raw(),
			"cogs_raw": tb.cogs_raw,
			"gross_profit_raw": tb.gross_profit_raw(),
			"gross_margin_pct_pair": BigFrac.to_text_pair(BigFrac.mul(t_gm, pct_mult)) if not t_gm.is_empty() else null,
			"wages_raw": tb.workshop_wages_raw,
			"land_rent_raw": tb.land_rent_raw,
			"total_opex_raw": tb.total_opex_raw(),
			"operating_net_profit_raw": tb.operating_net_profit_raw(),
			"operating_net_margin_pct_pair": BigFrac.to_text_pair(BigFrac.mul(t_nm, pct_mult)) if not t_nm.is_empty() else null,
			"std_capex_per_unit_raw": std_cap,
			"annualized_capex_roi_pct_pair": t_roi[0],
			"static_payback_years_pair": t_pb[0],
		}
	var tot_ws_gm: Array = tot_ws_b.gross_margin_ratio_big()
	var tot_ws_nm: Array = tot_ws_b.operating_net_margin_ratio_big()
	var tot_ws_ann_big: PackedInt64Array = BigInt.mul_ints([tot_ws_b.operating_net_profit_raw(), _days_per_year])
	var tot_ws_roi: Array = _ratio_pct_pair_and_text(tot_ws_ann_big, tot_ws_cap_days_big)
	var tot_ws_pb: Array = _div_pair_and_text(tot_ws_cap_days_big, tot_ws_ann_big)
	var avg_ws_cap_bf: Array = BigFrac.make(tot_ws_cap_days_big, BigInt.mul_ints([sim_days, _money_scale]))
	ws_tracks["total"] = {
		"workshop_days": tot_ws_days,
		"total_revenue_raw": tot_ws_b.total_revenue_raw(),
		"cogs_raw": tot_ws_b.cogs_raw,
		"gross_profit_raw": tot_ws_b.gross_profit_raw(),
		"gross_margin_pct_pair": BigFrac.to_text_pair(BigFrac.mul(tot_ws_gm, pct_mult)) if not tot_ws_gm.is_empty() else null,
		"wages_raw": tot_ws_b.workshop_wages_raw,
		"land_rent_raw": tot_ws_b.land_rent_raw,
		"total_opex_raw": tot_ws_b.total_opex_raw(),
		"operating_net_profit_raw": tot_ws_b.operating_net_profit_raw(),
		"operating_net_margin_pct_pair": BigFrac.to_text_pair(BigFrac.mul(tot_ws_nm, pct_mult)) if not tot_ws_nm.is_empty() else null,
		"avg_capital_deployed_pair": BigFrac.to_text_pair(avg_ws_cap_bf),
		"actual_capex_spent_raw": ws_div_tot.total_capex_raw(),
		"annualized_capex_roi_pct_pair": tot_ws_roi[0],
		"static_payback_years_pair": tot_ws_pb[0],
	}

	var h_tracks: Dictionary = {}
	var tot_h_rent_raw: int = 0
	var tot_h_lr_raw: int = 0
	var tot_h_bldg_days: int = 0
	var tot_h_bed_days: int = 0
	var tot_h_equiv_days: Array = BigFrac.zero()
	for z_ring in HOUSING_ZONE_ORDER:
		var hz: HousingZoneStats = _housing_zone_stats.get(z_ring, HousingZoneStats.new())
		var z_noi_raw: int = hz.rent_raw - hz.land_rent_raw
		var z_equiv_days: Array = BigFrac.make_ints(hz.bed_days, _housing_standard_beds) if _housing_standard_beds > 0 else BigFrac.from_int(hz.building_days)
		var z_cap_days_bf: Array = BigFrac.mul(z_equiv_days, BigFrac.from_int(_housing_standard_capex_raw))
		var z_nm_pair: Variant = BigFrac.to_text_pair(BigFrac.mul(BigFrac.make_ints(z_noi_raw, hz.rent_raw), pct_mult)) if hz.rent_raw > 0 else null
		var z_ann_bf: Array = BigFrac.make(BigInt.mul_ints([z_noi_raw, _days_per_year]), BigInt.from_int(1))
		var z_roi_pair: Variant = null
		var z_pb_pair: Variant = null
		if BigFrac.sign_of(z_cap_days_bf) > 0:
			z_roi_pair = BigFrac.to_text_pair(BigFrac.mul(BigFrac.div(z_ann_bf, z_cap_days_bf), pct_mult))
			if z_noi_raw > 0:
				z_pb_pair = BigFrac.to_text_pair(BigFrac.div(z_cap_days_bf, z_ann_bf))
		h_tracks[z_ring] = {
			"building_days": hz.building_days,
			"bed_days": hz.bed_days,
			"equiv_building_days_pair": BigFrac.to_text_pair(z_equiv_days),
			"rent_income_raw": hz.rent_raw,
			"land_rent_raw": hz.land_rent_raw,
			"net_rent_profit_raw": z_noi_raw,
			"net_rent_margin_pct_pair": z_nm_pair,
			"std_capex_per_unit_raw": _housing_standard_capex_raw,
			"annualized_capex_roi_pct_pair": z_roi_pair,
			"static_payback_years_pair": z_pb_pair,
		}
		tot_h_rent_raw += hz.rent_raw
		tot_h_lr_raw += hz.land_rent_raw
		tot_h_bldg_days += hz.building_days
		tot_h_bed_days += hz.bed_days
		tot_h_equiv_days = BigFrac.add(tot_h_equiv_days, z_equiv_days)

	var tot_h_noi_raw: int = tot_h_rent_raw - tot_h_lr_raw
	var tot_h_cap_days_bf: Array = BigFrac.mul(tot_h_equiv_days, BigFrac.from_int(_housing_standard_capex_raw))
	var tot_h_ann_bf: Array = BigFrac.make(BigInt.mul_ints([tot_h_noi_raw, _days_per_year]), BigInt.from_int(1))
	var tot_h_roi_pair: Variant = null
	var tot_h_pb_pair: Variant = null
	if BigFrac.sign_of(tot_h_cap_days_bf) > 0:
		tot_h_roi_pair = BigFrac.to_text_pair(BigFrac.mul(BigFrac.div(tot_h_ann_bf, tot_h_cap_days_bf), pct_mult))
		if tot_h_noi_raw > 0:
			tot_h_pb_pair = BigFrac.to_text_pair(BigFrac.div(tot_h_cap_days_bf, tot_h_ann_bf))
	var avg_h_cap_bf: Array = BigFrac.div(tot_h_cap_days_bf, BigFrac.make(BigInt.mul_ints([sim_days, _money_scale]), BigInt.from_int(1)))
	h_tracks["total"] = {
		"building_days": tot_h_bldg_days,
		"bed_days": tot_h_bed_days,
		"equiv_building_days_pair": BigFrac.to_text_pair(tot_h_equiv_days),
		"rent_income_raw": tot_h_rent_raw,
		"land_rent_raw": tot_h_lr_raw,
		"net_rent_profit_raw": tot_h_noi_raw,
		"net_rent_margin_pct_pair": BigFrac.to_text_pair(BigFrac.mul(BigFrac.make_ints(tot_h_noi_raw, tot_h_rent_raw), pct_mult)) if tot_h_rent_raw > 0 else null,
		"std_capex_per_unit_raw": _housing_standard_capex_raw,
		"avg_capital_deployed_pair": BigFrac.to_text_pair(avg_h_cap_bf),
		"actual_capex_spent_raw": h_div_tot.total_capex_raw(),
		"annualized_capex_roi_pct_pair": tot_h_roi_pair,
		"static_payback_years_pair": tot_h_pb_pair,
	}

	var cl_tot_d: Variant = null
	if city_lord_count > 0:
		var tmp_cl: Dictionary = city_lord_total.to_exact_dict(_money_scale, true)
		tmp_cl["city_lord_count"] = city_lord_count
		cl_tot_d = tmp_cl
	var ws_cap_by_tier_raw: Dictionary = {}
	for tl in VALID_WORKSHOP_TIERS:
		ws_cap_by_tier_raw["T%d" % int(tl)] = int(_workshop_standard_capex_by_tier_raw.get(int(tl), 0))

	payload["city_lord_division_reconcile_max_diff_raw"] = lord_div_recon["max_abs_diff_raw"]
	payload["city_lords_total"] = cl_tot_d
	payload["city_lord_workshop_division_total"] = ws_div_tot.to_exact_dict(_money_scale, true)
	payload["city_lord_housing_division_total"] = h_div_tot.to_exact_dict(_money_scale, true)
	payload["city_lord_by_city"] = city_lord_by_city
	payload["city_treasury_by_city"] = city_treasury_by_city
	payload["three_track_benchmarks"] = {
		"days_per_year": _days_per_year,
		"housing_standard_capex_raw": _housing_standard_capex_raw,
		"housing_standard_beds": _housing_standard_beds,
		"workshop_standard_capex_by_tier_raw": ws_cap_by_tier_raw,
		"shipping": shipping_track,
		"workshops": ws_tracks,
		"housing": h_tracks,
	}
	return payload


static func _sorted_str_keys(mp: Dictionary) -> Array:
	var out: Array = []
	for k_v in mp:
		out.append(String(k_v))
	out.sort()
	return out


func _relink_alias_buckets(ids: Array, acct_type_str: String) -> Dictionary:
	var out: Dictionary = {}
	for id_v in ids:
		var e_str: String = String(id_v)
		var full_key: String = "%s%s%s" % [acct_type_str, KEY_SEP, e_str]
		if _account_buckets.has(full_key):
			out[e_str] = _account_buckets[full_key]
	return out


static func _export_pnl_map(mp: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k_v in mp:
		out[String(k_v)] = (mp[k_v] as PnLBucket).export_save_state()
	return out


static func _restore_pnl_map(mp: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k_v in mp:
		out[String(k_v)] = PnLBucket.restore_save_state(mp[k_v] as Dictionary)
	return out


func export_save_state() -> Dictionary:
	var ws_tier_out: Dictionary = {}
	for t_v in _workshop_tier_stats:
		ws_tier_out[int(t_v)] = (_workshop_tier_stats[t_v] as WorkshopTierStats).export_save_state()
	var hz_out: Dictionary = {}
	for z_v in _housing_zone_stats:
		hz_out[String(z_v)] = (_housing_zone_stats[z_v] as HousingZoneStats).export_save_state()
	var chz_out: Dictionary = {}
	for cid_v in _city_housing_stats:
		chz_out[String(cid_v)] = (_city_housing_stats[cid_v] as HousingZoneStats).export_save_state()
	var grp_out: Dictionary = {}
	for gk_v in _workshop_group_buckets:
		grp_out[String(gk_v)] = (_workshop_group_buckets[gk_v] as WorkshopGroupPnLBucket).export_save_state()
	var def_grp_out: Dictionary = {}
	for cid_v in _city_default_ws_groups:
		var cid_s: String = String(cid_v)
		var sub_out: Dictionary = {}
		var sub_in: Dictionary = _city_default_ws_groups[cid_v]
		for rec_v in sub_in:
			var gb: WorkshopGroupPnLBucket = sub_in[rec_v]
			sub_out[String(rec_v)] = "%s%s%s%s%s" % [gb.owner_key, GROUP_SEP, gb.city_id, GROUP_SEP, gb.recipe_id]
		def_grp_out[cid_s] = sub_out
	return {
		"money_scale": _money_scale,
		"qty_scale": _qty_scale,
		"acct_refs": _acct_refs.duplicate(true),
		"account_buckets": _export_pnl_map(_account_buckets),
		"city_bucket_ids": _sorted_str_keys(_city_buckets),
		"city_lord_bucket_ids": _sorted_str_keys(_city_lord_buckets),
		"city_treasury_bucket_ids": _sorted_str_keys(_city_treasury_buckets),
		"gov_bucket_ids": _sorted_str_keys(_gov_buckets),
		"trader_bucket_ids": _sorted_str_keys(_trader_buckets),
		"fleet_buckets": _export_pnl_map(_fleet_buckets),
		"fleet_owners": _fleet_owners.duplicate(true),
		"retired_fleet_buckets": _export_pnl_map(_retired_fleet_buckets),
		"owner_non_fleet_buckets": _export_pnl_map(_owner_non_fleet_buckets),
		"city_lord_workshop_buckets": _export_pnl_map(_city_lord_workshop_buckets),
		"city_lord_housing_buckets": _export_pnl_map(_city_lord_housing_buckets),
		"workshop_tier_stats": ws_tier_out,
		"housing_zone_stats": hz_out,
		"city_housing_stats": chz_out,
		"trader_fleet_cap_days_raw": _trader_fleet_cap_days_raw,
		"sim_days_recorded": _sim_days_recorded,
		"workshop_group_buckets": grp_out,
		"city_default_ws_groups": def_grp_out,
		"initial_inventory_raw": _initial_inventory_raw.duplicate(true),
	}


func restore_save_state(st: Dictionary) -> Dictionary:
	if int(st.get("money_scale", -1)) != _money_scale or int(st.get("qty_scale", -1)) != _qty_scale:
		return {"ok": false, "error": "Accounting scale 不符"}
	_acct_refs = (st["acct_refs"] as Dictionary).duplicate(true)
	_account_buckets = _restore_pnl_map(st["account_buckets"] as Dictionary)
	_city_buckets = _relink_alias_buckets(st["city_bucket_ids"] as Array, ACCT_CITY)
	_city_lord_buckets = _relink_alias_buckets(st["city_lord_bucket_ids"] as Array, ACCT_CITY_LORD)
	_city_treasury_buckets = _relink_alias_buckets(st["city_treasury_bucket_ids"] as Array, ACCT_CITY_TREASURY)
	_gov_buckets = _relink_alias_buckets(st["gov_bucket_ids"] as Array, ACCT_GOV)
	_trader_buckets = _relink_alias_buckets(st["trader_bucket_ids"] as Array, ACCT_TRADER)
	_fleet_buckets = _restore_pnl_map(st["fleet_buckets"] as Dictionary)
	_fleet_owners = (st["fleet_owners"] as Dictionary).duplicate(true)
	_retired_fleet_buckets = _restore_pnl_map(st["retired_fleet_buckets"] as Dictionary)
	_owner_non_fleet_buckets = _restore_pnl_map(st["owner_non_fleet_buckets"] as Dictionary)
	_city_lord_workshop_buckets = _restore_pnl_map(st["city_lord_workshop_buckets"] as Dictionary)
	_city_lord_housing_buckets = _restore_pnl_map(st["city_lord_housing_buckets"] as Dictionary)

	_workshop_tier_stats.clear()
	var ws_tier_in: Dictionary = st["workshop_tier_stats"]
	for t_v in ws_tier_in:
		_workshop_tier_stats[int(t_v)] = WorkshopTierStats.restore_save_state(ws_tier_in[t_v] as Dictionary)

	_housing_zone_stats.clear()
	var hz_in: Dictionary = st["housing_zone_stats"]
	for z_v in hz_in:
		_housing_zone_stats[String(z_v)] = HousingZoneStats.restore_save_state(hz_in[z_v] as Dictionary)

	_city_housing_stats.clear()
	var chz_in: Dictionary = st["city_housing_stats"]
	for cid_v in chz_in:
		_city_housing_stats[String(cid_v)] = HousingZoneStats.restore_save_state(chz_in[cid_v] as Dictionary)

	_trader_fleet_cap_days_raw = int(st["trader_fleet_cap_days_raw"])
	_sim_days_recorded = int(st["sim_days_recorded"])

	_workshop_group_buckets.clear()
	var grp_in: Dictionary = st["workshop_group_buckets"]
	for gk_v in grp_in:
		_workshop_group_buckets[String(gk_v)] = WorkshopGroupPnLBucket.restore_save_state(grp_in[gk_v] as Dictionary)

	_city_default_ws_groups.clear()
	var def_grp_in: Dictionary = st["city_default_ws_groups"]
	for cid_v in def_grp_in:
		var cid_s: String = String(cid_v)
		var sub_out: Dictionary = {}
		var sub_in: Dictionary = def_grp_in[cid_v]
		for rec_v in sub_in:
			var gb_key: String = String(sub_in[rec_v])
			if _workshop_group_buckets.has(gb_key):
				sub_out[String(rec_v)] = _workshop_group_buckets[gb_key]
		_city_default_ws_groups[cid_s] = sub_out

	_initial_inventory_raw = (st["initial_inventory_raw"] as Dictionary).duplicate(true)
	return {"ok": true}
