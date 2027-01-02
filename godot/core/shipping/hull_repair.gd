extends RefCounted
## L4B 船體自然損耗與進港船塢維修：純計算靜態函式（1:1 移植 Python hull_repair.py）。
##
## 修船流程（報價、扣款、自動維修決策、遙測）在同目錄 hull_repair_manager.gd；本檔不依賴船隊類別，
## 兩檔無循環 preload。M3B 的 fleet.gd 可直接 preload 本檔取用 compute_hull_speed_multiplier。
##
## 錯誤處理（同 ledger.gd／int_frac.gd 慣例）：失敗時設定 Int128Math.last_error（字串為 Python 例外類別名，
## 溢位為 OverflowError），回傳 0／空陣列／-1／null；呼叫端以 Int128Math.take_error() 檢查。
##
## ── 標準化契約（吃 JSON 形式或內部形式皆可）──
## 分數：[分子, 分母] 整數 Array（JSON 形式）或 PackedInt64Array（IntFrac 內部形式）；一律精確有理數。
## 金額：raw 整數（與 Python Money.raw 同義；倍率 money_scale 由呼叫端提供）。
## 帳戶：Ledger 帳戶索引（int，ledger.gd register_account 的回傳值）。
##
## config（make_config 產出）：enabled、hull_scale、hours_per_day 與 HullRepairConfig 同名的分數欄位（IntFrac）。
## shipyard（make_shipyard 產出）：port_id、owner_account、city_account、gov_account（索引）、
##   price_multiplier、speed_multiplier、city_share、gov_share、mars_share、dockyard_share（IntFrac）、consume_materials。
## ship_type：ship_type_id、speed_cells_per_tick、effective_reference_price、repair_cost_multiplier、
##   base_wear_rate_per_sailing_day、rough_sea_wear_factor（分數）。
## ship：ship_id、ship_type_id、max_hull_raw、current_hull_raw、ship_type（上述）。
## fleet：fleet_id、owner_account（索引）、status（"docked"／"sailing"）、current_port_id（String 或 null）、
##   arrived_tick、repair_complete_tick、min_depart_tick_floor、ships（Array，順序即 Python Fleet.ships 順序＝依 ship_id 排序）。
## route（對應 sea_chart.gd 航線字典）：total（IntFrac）、segments（Array，只用到是否為空）、wear_ratio（IntFrac，
##   即 Python weighted_wear_distance_ratio）。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"
const ERR_RUNTIME: String = "RuntimeError"
const ERR_NOT_DOCKED: String = "FleetNotDockedError"
const ERR_NOT_DOCKED_AT_PORT: String = "FleetNotDockedAtPortError"
const ERR_REPAIR_IN_PROGRESS: String = "FleetRepairInProgressError"

## 健康區間字串值（對應 Python HullHealthZone.value）。
const ZONE_GREEN: String = "green"
const ZONE_YELLOW: String = "yellow"
const ZONE_RED: String = "red"

## 修船觸發來源字串值（對應 Python RepairTriggerKind.value）。
const TRIGGER_MANUAL: String = "manual"
const TRIGGER_MANUAL_EMERGENCY: String = "manual_emergency"
const TRIGGER_AUTO_ROUTINE: String = "auto_routine"
const TRIGGER_AUTO_MANDATORY: String = "auto_mandatory"
const TRIGGER_AUTO_EMERGENCY_CREDIT: String = "auto_emergency_credit"

## 船隊狀態字串值（對應 Python FleetStatus.value）。
const FLEET_DOCKED: String = "docked"
const FLEET_SAILING: String = "sailing"

## 純數學百分比換算：1 完整耐久比例 = 100 個百分點（單位：百分點／比例；來源：規格已定，同 Python _PERCENT_POINTS_PER_RATIO）。
const PERCENT_POINTS_PER_RATIO: int = 100
## 二分搜尋基點分母，精度 0.01%（單位：基點／比例；來源：規格已定，同 Python _BPS_DENOMINATOR）。
const BPS_DENOMINATOR: int = 10000

## HullRepairConfig 預設參數常數（來源：economy_v15.md／hull_repair.py 規格已定預設值）。
## 用途：是否啟用修船／是否扣耗材／是否允許手動負餘額透支（單位：布林）。
const DEFAULT_ENABLED: bool = true
const DEFAULT_ENABLE_CONSUMABLE_MATERIALS: bool = false
const DEFAULT_ALLOW_MANUAL_NEGATIVE_OVERDRAFT: bool = false
## 用途：耐久度定點倍率與每日時數（單位：raw/單位、小時/日；來源：規格已定）。
const DEFAULT_HULL_SCALE: int = 100
const DEFAULT_HOURS_PER_DAY: int = 24
## 用途：自然損耗最低保留下限 1/10（單位：比例；來源：規格已定）。
const DEFAULT_NATURAL_WEAR_FLOOR_NUM: int = 1
const DEFAULT_NATURAL_WEAR_FLOOR_DEN: int = 10
## 用途：黃燈上限 3/5 與最低航速倍率 1/2（單位：比例；來源：規格已定）。
const DEFAULT_YELLOW_UPPER_NUM: int = 3
const DEFAULT_YELLOW_UPPER_DEN: int = 5
const DEFAULT_YELLOW_MIN_SPEED_NUM: int = 1
const DEFAULT_YELLOW_MIN_SPEED_DEN: int = 2
## 用途：紅線強制修船門檻 1/5（單位：比例；來源：規格已定）。
const DEFAULT_RED_MANDATORY_NUM: int = 1
const DEFAULT_RED_MANDATORY_DEN: int = 5
## 用途：常規保養觸發門檻 7/10 與目標 1/1、紅線急救目標 2/5（單位：比例；來源：規格已定）。
const DEFAULT_ROUTINE_THRESHOLD_NUM: int = 7
const DEFAULT_ROUTINE_THRESHOLD_DEN: int = 10
const DEFAULT_ROUTINE_TARGET_NUM: int = 1
const DEFAULT_ROUTINE_TARGET_DEN: int = 1
const DEFAULT_EMERGENCY_TARGET_NUM: int = 2
const DEFAULT_EMERGENCY_TARGET_DEN: int = 5
## 用途：全毀基準維修費占船價比例 1/5（單位：比例；來源：規格已定）。
const DEFAULT_FULL_REPAIR_COST_NUM: int = 1
const DEFAULT_FULL_REPAIR_COST_DEN: int = 5
## 用途：紅／黃／綠區段每百分點修復工時 6、4、1/2（單位：小時/百分點；來源：規格已定）。
const DEFAULT_RED_HOURS_PER_PCT_NUM: int = 6
const DEFAULT_RED_HOURS_PER_PCT_DEN: int = 1
const DEFAULT_YELLOW_HOURS_PER_PCT_NUM: int = 4
const DEFAULT_YELLOW_HOURS_PER_PCT_DEN: int = 1
const DEFAULT_GREEN_HOURS_PER_PCT_NUM: int = 1
const DEFAULT_GREEN_HOURS_PER_PCT_DEN: int = 2
## 用途：預設船塢價格與工速倍率 1/1（單位：倍率；來源：規格已定）。
const DEFAULT_PRICE_MULT_NUM: int = 1
const DEFAULT_PRICE_MULT_DEN: int = 1
const DEFAULT_SPEED_MULT_NUM: int = 1
const DEFAULT_SPEED_MULT_DEN: int = 1
## 用途：預設修船費分帳比例 0/0/0/1（單位：比例；來源：規格已定）。
const DEFAULT_CITY_SHARE_NUM: int = 0
const DEFAULT_CITY_SHARE_DEN: int = 1
const DEFAULT_GOV_SHARE_NUM: int = 0
const DEFAULT_GOV_SHARE_DEN: int = 1
const DEFAULT_MARS_SHARE_NUM: int = 0
const DEFAULT_MARS_SHARE_DEN: int = 1
const DEFAULT_DOCKYARD_SHARE_NUM: int = 1
const DEFAULT_DOCKYARD_SHARE_DEN: int = 1
## 用途：常規保養每艘船預留周轉金 2500（單位：貨幣主單位/艘；來源：規格已定）。
const DEFAULT_WORKING_CAPITAL_NUM: int = 2500
const DEFAULT_WORKING_CAPITAL_DEN: int = 1

## HullRepairConfig 分數欄位（皆須為 Fraction；make_config 轉成 IntFrac）。
const CONFIG_FRAC_FIELDS: Array[String] = [
	"natural_wear_floor_ratio", "yellow_zone_upper_ratio", "yellow_min_speed_ratio",
	"red_zone_mandatory_ratio", "routine_repair_threshold_ratio", "routine_repair_target_ratio",
	"emergency_repair_target_ratio", "full_repair_cost_ratio_of_ship_price",
	"red_zone_repair_hours_per_pct", "yellow_zone_repair_hours_per_pct", "green_zone_repair_hours_per_pct",
	"default_dockyard_price_multiplier", "default_dockyard_speed_multiplier",
	"default_city_revenue_share", "default_gov_revenue_share", "default_mars_revenue_share",
	"default_dockyard_revenue_share", "routine_repair_working_capital_per_fleet_ship",
]
## 須落在 [0, 1] 的比例欄位。
const CONFIG_UNIT_RANGE_FIELDS: Array[String] = [
	"natural_wear_floor_ratio", "yellow_zone_upper_ratio", "yellow_min_speed_ratio",
	"red_zone_mandatory_ratio", "routine_repair_threshold_ratio", "routine_repair_target_ratio",
	"emergency_repair_target_ratio", "default_city_revenue_share", "default_gov_revenue_share",
	"default_mars_revenue_share", "default_dockyard_revenue_share",
]
## 須 >= 0 的欄位。
const CONFIG_NONNEG_FIELDS: Array[String] = [
	"full_repair_cost_ratio_of_ship_price", "red_zone_repair_hours_per_pct",
	"yellow_zone_repair_hours_per_pct", "green_zone_repair_hours_per_pct",
	"routine_repair_working_capital_per_fleet_ship",
]
## 須 > 0 的欄位。
const CONFIG_POSITIVE_FIELDS: Array[String] = [
	"default_dockyard_price_multiplier", "default_dockyard_speed_multiplier",
]
const CONFIG_BOOL_FIELDS: Array[String] = [
	"enabled", "enable_consumable_materials", "allow_manual_negative_repair_overdraft",
]
const SHIPYARD_SHARE_FIELDS: Array[String] = ["city_share", "gov_share", "mars_share", "dockyard_share"]


# ---------------------------------------------------------------- 分數小工具（失敗時傳遞空陣列）

static func empty() -> PackedInt64Array:
	return PackedInt64Array()


## 轉成 IntFrac：接受 PackedInt64Array 或 [分子, 分母] 整數 Array；非分數型別設 TypeError，分母 0 設 ZeroDivisionError。
static func to_frac(v: Variant) -> PackedInt64Array:
	if v is PackedInt64Array:
		return v
	if v is Array and (v as Array).size() == 2 and typeof(v[0]) == TYPE_INT and typeof(v[1]) == TYPE_INT:
		return IntFrac.make(v[0], v[1])
	Int128Math._fail(ERR_TYPE)
	return empty()


## IntFrac 轉 JSON 形式 [分子, 分母]。
static func frac_to_pair(f: PackedInt64Array) -> Array:
	return [f[0], f[1]]


static func fint(n: int) -> PackedInt64Array:
	return IntFrac.from_int(n)


static func fmake(n: int, d: int) -> PackedInt64Array:
	return IntFrac.make(n, d)


static func fadd(a: PackedInt64Array, b: PackedInt64Array) -> PackedInt64Array:
	if not IntFrac.is_valid(a) or not IntFrac.is_valid(b):
		return empty()
	return IntFrac.add(a, b)


static func fsub(a: PackedInt64Array, b: PackedInt64Array) -> PackedInt64Array:
	if not IntFrac.is_valid(a) or not IntFrac.is_valid(b):
		return empty()
	return IntFrac.sub(a, b)


static func fmul(a: PackedInt64Array, b: PackedInt64Array) -> PackedInt64Array:
	if not IntFrac.is_valid(a) or not IntFrac.is_valid(b):
		return empty()
	return IntFrac.mul(a, b)


static func fdiv(a: PackedInt64Array, b: PackedInt64Array) -> PackedInt64Array:
	if not IntFrac.is_valid(a) or not IntFrac.is_valid(b):
		return empty()
	return IntFrac.div(a, b)


## 比較（任一側失效時回傳 0，錯誤已由來源設定）。
static func fcmp(a: PackedInt64Array, b: PackedInt64Array) -> int:
	if not IntFrac.is_valid(a) or not IntFrac.is_valid(b):
		return 0
	return IntFrac.cmp(a, b)


static func fmax(a: PackedInt64Array, b: PackedInt64Array) -> PackedInt64Array:
	return b if fcmp(b, a) > 0 else a


static func fmin(a: PackedInt64Array, b: PackedInt64Array) -> PackedInt64Array:
	return b if fcmp(b, a) < 0 else a


## 同 Python _ceil_fraction_to_int：<= 0 回傳 0，否則向上取整。
static func ceil_nonneg(f: PackedInt64Array) -> int:
	if not IntFrac.is_valid(f) or f[0] <= 0:
		return 0
	return IntFrac.ceil_int(f)


## 同 Python _floor_fraction_to_int：<= 0 回傳 0，否則向下取整。
static func floor_nonneg(f: PackedInt64Array) -> int:
	if not IntFrac.is_valid(f) or f[0] <= 0:
		return 0
	return IntFrac.floor_int(f)


# ---------------------------------------------------------------- 設定與船塢

## 由規格字典建立 HullRepairConfig（欄位預設值同 Python 預設）。回傳 {ok, config} 或 {ok:false, error}。
static func make_config(spec: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var defaults: Dictionary = {
		"enabled": DEFAULT_ENABLED,
		"enable_consumable_materials": DEFAULT_ENABLE_CONSUMABLE_MATERIALS,
		"allow_manual_negative_repair_overdraft": DEFAULT_ALLOW_MANUAL_NEGATIVE_OVERDRAFT,
		"hull_scale": DEFAULT_HULL_SCALE,
		"hours_per_day": DEFAULT_HOURS_PER_DAY,
		"natural_wear_floor_ratio": [DEFAULT_NATURAL_WEAR_FLOOR_NUM, DEFAULT_NATURAL_WEAR_FLOOR_DEN],
		"yellow_zone_upper_ratio": [DEFAULT_YELLOW_UPPER_NUM, DEFAULT_YELLOW_UPPER_DEN],
		"yellow_min_speed_ratio": [DEFAULT_YELLOW_MIN_SPEED_NUM, DEFAULT_YELLOW_MIN_SPEED_DEN],
		"red_zone_mandatory_ratio": [DEFAULT_RED_MANDATORY_NUM, DEFAULT_RED_MANDATORY_DEN],
		"routine_repair_threshold_ratio": [DEFAULT_ROUTINE_THRESHOLD_NUM, DEFAULT_ROUTINE_THRESHOLD_DEN],
		"routine_repair_target_ratio": [DEFAULT_ROUTINE_TARGET_NUM, DEFAULT_ROUTINE_TARGET_DEN],
		"emergency_repair_target_ratio": [DEFAULT_EMERGENCY_TARGET_NUM, DEFAULT_EMERGENCY_TARGET_DEN],
		"full_repair_cost_ratio_of_ship_price": [DEFAULT_FULL_REPAIR_COST_NUM, DEFAULT_FULL_REPAIR_COST_DEN],
		"red_zone_repair_hours_per_pct": [DEFAULT_RED_HOURS_PER_PCT_NUM, DEFAULT_RED_HOURS_PER_PCT_DEN],
		"yellow_zone_repair_hours_per_pct": [DEFAULT_YELLOW_HOURS_PER_PCT_NUM, DEFAULT_YELLOW_HOURS_PER_PCT_DEN],
		"green_zone_repair_hours_per_pct": [DEFAULT_GREEN_HOURS_PER_PCT_NUM, DEFAULT_GREEN_HOURS_PER_PCT_DEN],
		"default_dockyard_price_multiplier": [DEFAULT_PRICE_MULT_NUM, DEFAULT_PRICE_MULT_DEN],
		"default_dockyard_speed_multiplier": [DEFAULT_SPEED_MULT_NUM, DEFAULT_SPEED_MULT_DEN],
		"default_city_revenue_share": [DEFAULT_CITY_SHARE_NUM, DEFAULT_CITY_SHARE_DEN],
		"default_gov_revenue_share": [DEFAULT_GOV_SHARE_NUM, DEFAULT_GOV_SHARE_DEN],
		"default_mars_revenue_share": [DEFAULT_MARS_SHARE_NUM, DEFAULT_MARS_SHARE_DEN],
		"default_dockyard_revenue_share": [DEFAULT_DOCKYARD_SHARE_NUM, DEFAULT_DOCKYARD_SHARE_DEN],
		"routine_repair_working_capital_per_fleet_ship": [DEFAULT_WORKING_CAPITAL_NUM, DEFAULT_WORKING_CAPITAL_DEN],
	}
	var cfg: Dictionary = {}
	for k in defaults:
		var v: Variant = spec[k] if spec.has(k) else defaults[k]
		if k in CONFIG_FRAC_FIELDS:
			var f: PackedInt64Array = to_frac(v)
			if not IntFrac.is_valid(f):
				return _err_from_state()
			cfg[k] = f
		else:
			cfg[k] = v
	for k in CONFIG_BOOL_FIELDS:
		if typeof(cfg[k]) != TYPE_BOOL:
			return {"ok": false, "error": ERR_TYPE}
	if typeof(cfg["hull_scale"]) != TYPE_INT or typeof(cfg["hours_per_day"]) != TYPE_INT:
		return {"ok": false, "error": ERR_TYPE}
	if cfg["hull_scale"] < 1 or cfg["hours_per_day"] < 1:
		return {"ok": false, "error": ERR_VALUE}
	var zero: PackedInt64Array = IntFrac.zero()
	var one: PackedInt64Array = IntFrac.one()
	for k in CONFIG_UNIT_RANGE_FIELDS:
		if IntFrac.cmp(cfg[k], zero) < 0 or IntFrac.cmp(cfg[k], one) > 0:
			return {"ok": false, "error": ERR_VALUE}
	if IntFrac.cmp(cfg["natural_wear_floor_ratio"], cfg["red_zone_mandatory_ratio"]) > 0:
		return {"ok": false, "error": ERR_VALUE}
	if not (IntFrac.cmp(cfg["red_zone_mandatory_ratio"], cfg["yellow_zone_upper_ratio"]) < 0 \
			and IntFrac.cmp(cfg["yellow_zone_upper_ratio"], one) <= 0):
		return {"ok": false, "error": ERR_VALUE}
	if IntFrac.cmp(cfg["yellow_min_speed_ratio"], zero) <= 0:
		return {"ok": false, "error": ERR_VALUE}
	if not (IntFrac.cmp(cfg["red_zone_mandatory_ratio"], cfg["emergency_repair_target_ratio"]) < 0 \
			and IntFrac.cmp(cfg["emergency_repair_target_ratio"], one) <= 0):
		return {"ok": false, "error": ERR_VALUE}
	if IntFrac.cmp(cfg["routine_repair_threshold_ratio"], zero) <= 0 or IntFrac.cmp(cfg["routine_repair_target_ratio"], zero) <= 0:
		return {"ok": false, "error": ERR_VALUE}
	if IntFrac.cmp(cfg["routine_repair_threshold_ratio"], cfg["routine_repair_target_ratio"]) > 0:
		return {"ok": false, "error": ERR_VALUE}
	for k in CONFIG_NONNEG_FIELDS:
		if IntFrac.cmp(cfg[k], zero) < 0:
			return {"ok": false, "error": ERR_VALUE}
	for k in CONFIG_POSITIVE_FIELDS:
		if IntFrac.cmp(cfg[k], zero) <= 0:
			return {"ok": false, "error": ERR_VALUE}
	var share_sum: PackedInt64Array = fadd(fadd(cfg["default_city_revenue_share"], cfg["default_gov_revenue_share"]),
			fadd(cfg["default_mars_revenue_share"], cfg["default_dockyard_revenue_share"]))
	if not IntFrac.is_valid(share_sum):
		return _err_from_state()
	if not IntFrac.eq(share_sum, one):
		return {"ok": false, "error": ERR_VALUE}
	return {"ok": true, "config": cfg}


static func _err_from_state() -> Dictionary:
	var e: String = Int128Math.take_error()
	return {"ok": false, "error": e if e != "" else ERR_VALUE}


## 建立 PortShipyard（含 Python __post_init__ 全部檢查）；帳戶為 ledger 索引，類型由 ledger 查詢。
static func make_shipyard(spec: Dictionary, ledger: Ledger) -> Dictionary:
	Int128Math.clear_error()
	if String(spec["port_id"]) == "":
		return {"ok": false, "error": ERR_VALUE}
	for k in ["owner_account", "city_account", "gov_account"]:
		if spec[k] < 0 or spec[k] >= ledger.account_count():
			return {"ok": false, "error": ERR_KEY}
	var owner_type: int = ledger.account_type_of(spec["owner_account"])
	var allowed_owner: Array = [
		Ledger.AccountType.DOCKYARD, Ledger.AccountType.CITY, Ledger.AccountType.CITY_TREASURY,
		Ledger.AccountType.GOV, Ledger.AccountType.PLAYER, Ledger.AccountType.MARS_POOL,
	]
	if not (owner_type in allowed_owner):
		return {"ok": false, "error": ERR_VALUE}
	var city_type: int = ledger.account_type_of(spec["city_account"])
	if city_type != Ledger.AccountType.CITY and city_type != Ledger.AccountType.CITY_TREASURY:
		return {"ok": false, "error": ERR_VALUE}
	if ledger.account_type_of(spec["gov_account"]) != Ledger.AccountType.GOV:
		return {"ok": false, "error": ERR_VALUE}
	var sy: Dictionary = {
		"port_id": spec["port_id"], "owner_account": spec["owner_account"],
		"city_account": spec["city_account"], "gov_account": spec["gov_account"],
		"consume_materials": spec.get("consume_materials", false),
	}
	var zero: PackedInt64Array = IntFrac.zero()
	var one: PackedInt64Array = IntFrac.one()
	for k in ["price_multiplier", "speed_multiplier"]:
		var f: PackedInt64Array = to_frac(spec[k])
		if not IntFrac.is_valid(f):
			return _err_from_state()
		if IntFrac.cmp(f, zero) <= 0:
			return {"ok": false, "error": ERR_VALUE}
		sy[k] = f
	var total: PackedInt64Array = zero
	for k in SHIPYARD_SHARE_FIELDS:
		var s: PackedInt64Array = to_frac(spec[k])
		if not IntFrac.is_valid(s):
			return _err_from_state()
		if IntFrac.cmp(s, zero) < 0 or IntFrac.cmp(s, one) > 0:
			return {"ok": false, "error": ERR_VALUE}
		sy[k] = s
		total = fadd(total, s)
	if not IntFrac.is_valid(total):
		return _err_from_state()
	if not IntFrac.eq(total, one):
		return {"ok": false, "error": ERR_VALUE}
	return {"ok": true, "shipyard": sy}


# ---------------------------------------------------------------- 區間與航速

## 三段燈號（紅 <= red／黃 <= yellow_upper／綠）。hull_ratio 為 IntFrac。
static func classify_hull_zone(hull_ratio: PackedInt64Array, config: Dictionary) -> String:
	if fcmp(hull_ratio, config["red_zone_mandatory_ratio"]) <= 0:
		return ZONE_RED
	if fcmp(hull_ratio, config["yellow_zone_upper_ratio"]) <= 0:
		return ZONE_YELLOW
	return ZONE_GREEN


## 有效航速倍率（綠燈 1；黃燈線性降至 yellow_min_speed_ratio；紅燈 yellow_min_speed_ratio）。
static func compute_hull_speed_multiplier(hull_ratio: PackedInt64Array, config: Dictionary) -> PackedInt64Array:
	if not config["enabled"] or fcmp(hull_ratio, config["yellow_zone_upper_ratio"]) >= 0:
		return IntFrac.one()
	if fcmp(hull_ratio, config["red_zone_mandatory_ratio"]) <= 0:
		return config["yellow_min_speed_ratio"]
	var span: PackedInt64Array = fsub(config["yellow_zone_upper_ratio"], config["red_zone_mandatory_ratio"])
	var progress: PackedInt64Array = fdiv(fsub(hull_ratio, config["red_zone_mandatory_ratio"]), span)
	var gap: PackedInt64Array = fsub(IntFrac.one(), config["yellow_min_speed_ratio"])
	return fadd(config["yellow_min_speed_ratio"], fmul(gap, progress))


## 整趟航程船體自然損耗比例（不含空滿載差異）。失敗回傳空陣列並設錯誤。
static func compute_voyage_hull_wear_ratio(route: Dictionary, actual_voyage_ticks: int, ticks_per_day: int, ship_type: Dictionary) -> PackedInt64Array:
	if actual_voyage_ticks <= 0 or ticks_per_day <= 0:
		Int128Math._fail(ERR_VALUE)
		return empty()
	var base: PackedInt64Array = to_frac(ship_type["base_wear_rate_per_sailing_day"])
	if not IntFrac.is_valid(base):
		return empty()
	if base[0] == 0:
		return IntFrac.zero()
	var total: PackedInt64Array = to_frac(route["total"])
	if not IntFrac.is_valid(total):
		return empty()
	if total[0] <= 0 or (route["segments"] as Array).is_empty():
		return IntFrac.zero()
	var rough: PackedInt64Array = to_frac(ship_type["rough_sea_wear_factor"])
	var ratio: PackedInt64Array = to_frac(route["wear_ratio"])
	var days: PackedInt64Array = fmake(actual_voyage_ticks, ticks_per_day)
	return fmul(fmul(fmul(days, ratio), base), rough)


## 中途改道防洗損耗：合併前段累計加權損耗距離與末段航路各段，以 BigFrac 回傳精確損耗比例（零 64 位元溢位風險）。
static func compute_accumulated_voyage_hull_wear_ratio_big(
	route: Dictionary,
	actual_voyage_ticks: int,
	ticks_per_day: int,
	ship_type: Dictionary,
	accumulated_sailed_cells_raw: int,
	accumulated_weighted_wear_raw: int,
	reroute_seg0_skip_cells: PackedInt64Array = PackedInt64Array()
) -> Array:
	if actual_voyage_ticks <= 0 or ticks_per_day <= 0:
		Int128Math._fail(ERR_VALUE)
		return []
	var base: PackedInt64Array = to_frac(ship_type["base_wear_rate_per_sailing_day"])
	if not IntFrac.is_valid(base):
		return []
	if base[0] == 0:
		return BigFrac.zero()
	var skip0: PackedInt64Array = to_frac(reroute_seg0_skip_cells) if not reroute_seg0_skip_cells.is_empty() else IntFrac.zero()
	var total_sailed_raw: int = accumulated_sailed_cells_raw
	var total_weighted_raw: int = accumulated_weighted_wear_raw
	var segs_arr: Array = route["segments"] as Array
	for idx in range(segs_arr.size()):
		var seg: Dictionary = segs_arr[idx]
		var eff_dist: PackedInt64Array = to_frac(seg["dist"])
		if idx == 0 and skip0[0] > 0:
			eff_dist = fmax(IntFrac.zero(), IntFrac.sub(eff_dist, skip0))
		var pw: Array = SeaChart.compute_segment_wear_raw(eff_dist, to_frac(seg["wear"]))
		total_sailed_raw += int(pw[0])
		total_weighted_raw += int(pw[1])
	if total_sailed_raw <= 0:
		return BigFrac.zero()
	var den_big: PackedInt64Array = BigInt.mul_i64(total_sailed_raw, SeaChart.WEAR_MULT_BPS_SCALE)
	var weighted_mult: Array = BigFrac.make(BigInt.from_int(total_weighted_raw), den_big)
	var days_bf: Array = BigFrac.make_ints(actual_voyage_ticks, ticks_per_day)
	var base_bf: Array = BigFrac.from_int_frac(base)
	var rough_bf: Array = BigFrac.from_int_frac(to_frac(ship_type["rough_sea_wear_factor"]))
	return BigFrac.mul(BigFrac.mul(BigFrac.mul(days_bf, weighted_mult), base_bf), rough_bf)


# ---------------------------------------------------------------- 工期

## 連續三段積分修船小時數（區間可加性，防拆單）。失敗回傳空陣列並設錯誤。
static func compute_repair_hours(start_ratio: PackedInt64Array, target_ratio: PackedInt64Array, config: Dictionary, dockyard_speed_multiplier: PackedInt64Array) -> PackedInt64Array:
	if fcmp(dockyard_speed_multiplier, IntFrac.zero()) <= 0:
		Int128Math._fail(ERR_VALUE)
		return empty()
	var zero: PackedInt64Array = IntFrac.zero()
	var one: PackedInt64Array = IntFrac.one()
	var lo: PackedInt64Array = fmax(zero, fmin(one, start_ratio))
	var hi: PackedInt64Array = fmax(zero, fmin(one, target_ratio))
	if fcmp(hi, lo) <= 0:
		return zero
	var segs: Array = [
		[zero, config["red_zone_mandatory_ratio"], config["red_zone_repair_hours_per_pct"]],
		[config["red_zone_mandatory_ratio"], config["yellow_zone_upper_ratio"], config["yellow_zone_repair_hours_per_pct"]],
		[config["yellow_zone_upper_ratio"], one, config["green_zone_repair_hours_per_pct"]],
	]
	var pct: PackedInt64Array = fint(PERCENT_POINTS_PER_RATIO)
	var base_hours: PackedInt64Array = zero
	for seg in segs:
		var ov_lo: PackedInt64Array = fmax(lo, seg[0])
		var ov_hi: PackedInt64Array = fmin(hi, seg[1])
		if fcmp(ov_hi, ov_lo) > 0:
			base_hours = fadd(base_hours, fmul(fmul(fsub(ov_hi, ov_lo), pct), seg[2]))
	return fdiv(base_hours, dockyard_speed_multiplier)


## 小時換算停塢 tick（> 0 時向上取整）。失敗回傳 -1 並設錯誤。
static func compute_repair_ticks(repair_hours: PackedInt64Array, ticks_per_day: int, hours_per_day: int) -> int:
	if ticks_per_day <= 0 or hours_per_day <= 0:
		Int128Math._fail(ERR_VALUE)
		return -1
	if not IntFrac.is_valid(repair_hours):
		return -1
	if repair_hours[0] <= 0:
		return 0
	var f: PackedInt64Array = fmul(repair_hours, fmake(ticks_per_day, hours_per_day))
	if not IntFrac.is_valid(f):
		return -1
	return ceil_nonneg(f)


# ---------------------------------------------------------------- 費用與分帳

## 單船修復區間純現金費（向上捨入有利收款方）。回傳 raw；失敗回傳 -1 並設錯誤。
static func compute_ship_repair_cost(start_ratio: PackedInt64Array, target_ratio: PackedInt64Array, ship_type: Dictionary, config: Dictionary, dockyard_price_multiplier: PackedInt64Array, money_scale: int) -> int:
	if fcmp(dockyard_price_multiplier, IntFrac.zero()) <= 0:
		Int128Math._fail(ERR_VALUE)
		return -1
	var zero: PackedInt64Array = IntFrac.zero()
	var one: PackedInt64Array = IntFrac.one()
	var lo: PackedInt64Array = fmax(zero, fmin(one, start_ratio))
	var hi: PackedInt64Array = fmax(zero, fmin(one, target_ratio))
	if fcmp(hi, lo) <= 0:
		return 0
	var exact: PackedInt64Array = fsub(hi, lo)
	exact = fmul(exact, to_frac(ship_type["effective_reference_price"]))
	exact = fmul(exact, to_frac(ship_type["repair_cost_multiplier"]))
	exact = fmul(exact, config["full_repair_cost_ratio_of_ship_price"])
	exact = fmul(exact, dockyard_price_multiplier)
	if not IntFrac.is_valid(exact):
		return -1
	var raw: int = FixedPoint.money_from_fraction(exact[0], exact[1], money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
	if Int128Math.last_error != "":
		return -1
	return raw


## 依船塢分流比例精確拆帳（總和 == total_raw；餘數歸首位非零分成方；同帳戶合併）。
## 回傳 [[帳戶索引, raw], ...]（依首次出現順序）；total_raw <= 0 回傳 []；溢位時回傳 null 並設錯誤。
static func compute_revenue_split_transfers(total_raw: int, shipyard: Dictionary) -> Variant:
	if total_raw <= 0:
		return []
	var buckets: Array = [
		[shipyard["owner_account"], shipyard["dockyard_share"]],
		[shipyard["city_account"], shipyard["city_share"]],
		[shipyard["gov_account"], shipyard["gov_share"]],
		[Ledger.MARS_POOL_INDEX, shipyard["mars_share"]],
	]
	var allocs: Array = []
	var first_nonzero: int = -1
	var allocated: int = 0
	for i in range(buckets.size()):
		var share: PackedInt64Array = buckets[i][1]
		if share[0] > 0 and first_nonzero < 0:
			first_nonzero = i
		var part: int = Int128Math.mul_div_floor(total_raw, share[0], share[1])
		if Int128Math.last_error != "":
			return null
		allocs.append(part)
		allocated += part
	var remainder: int = total_raw - allocated
	if remainder > 0:
		if first_nonzero < 0:
			Int128Math._fail("AssertionError")
			return null
		allocs[first_nonzero] += remainder
	var order: Array = []
	var merged: Dictionary = {}
	for i in range(buckets.size()):
		var amt: int = allocs[i]
		if amt <= 0:
			continue
		var acct: int = buckets[i][0]
		if not merged.has(acct):
			order.append(acct)
			merged[acct] = 0
		merged[acct] += amt
	var out: Array = []
	for acct in order:
		out.append([acct, merged[acct]])
	return out


# ---------------------------------------------------------------- 船隊／船隻輔助

static func ship_hull_ratio(ship: Dictionary) -> PackedInt64Array:
	return fmake(ship["current_hull_raw"], ship["max_hull_raw"])


## 隊內最低耐久比例；空船隊回傳空陣列（Python Fleet 不允許空船隊）。
static func fleet_min_hull_ratio(fleet: Dictionary) -> PackedInt64Array:
	var best: PackedInt64Array = empty()
	for ship in fleet["ships"]:
		var r: PackedInt64Array = ship_hull_ratio(ship)
		if not IntFrac.is_valid(best) or fcmp(r, best) < 0:
			best = r
	return best


static func fleet_hull_sum_raw(fleet: Dictionary) -> int:
	var s: int = 0
	for ship in fleet["ships"]:
		s += ship["current_hull_raw"]
	return s


## 同 Python Fleet.is_repairing：停港且尚未到 repair_complete_tick。
static func fleet_is_repairing(fleet: Dictionary, current_tick: int) -> bool:
	return fleet["status"] == FLEET_DOCKED and current_tick < fleet["repair_complete_tick"]


## 隊內最慢有效航速（同 Python Fleet.effective_speed_cells_per_tick）；config 為 null 或停用時用基準航速。
static func fleet_effective_speed(fleet: Dictionary, config: Variant) -> PackedInt64Array:
	var use_cfg: bool = config != null and config["enabled"]
	var best: PackedInt64Array = empty()
	for ship in fleet["ships"]:
		var spd: PackedInt64Array = to_frac(ship["ship_type"]["speed_cells_per_tick"])
		if use_cfg:
			spd = fmul(spd, compute_hull_speed_multiplier(ship_hull_ratio(ship), config))
		if not IntFrac.is_valid(best) or fcmp(spd, best) < 0:
			best = spd
	return best


## 目標耐久比例換算為該船目標 raw（向上取整並夾在 [0, max]）。失敗回傳 -1。
static func target_hull_raw_for_ship(ship: Dictionary, target_ratio: PackedInt64Array) -> int:
	var max_raw: int = ship["max_hull_raw"]
	var one: PackedInt64Array = IntFrac.one()
	if fcmp(target_ratio, one) >= 0:
		return max_raw
	if target_ratio[0] <= 0:
		return 0
	var raw_val: int = Int128Math.mul_div_ceil(target_ratio[0], max_raw, target_ratio[1])
	if Int128Math.last_error != "":
		return -1
	return maxi(0, mini(max_raw, raw_val))


## 區間 [min, max] 內二分搜尋現款可負擔之最高目標比例。
## 回傳 PackedInt64Array（比例）或 null（連最低目標都負擔不起）；有錯誤時回傳 null 且 last_error 非空。
static func compute_max_affordable_target_ratio(fleet: Dictionary, available_cash_raw: int, shipyard: Dictionary, config: Dictionary, min_target_ratio: PackedInt64Array, max_target_ratio: PackedInt64Array, money_scale: int) -> Variant:
	var bps: PackedInt64Array = fint(BPS_DENOMINATOR)
	var min_bps: int = ceil_nonneg(fmul(min_target_ratio, bps))
	var max_bps: int = mini(BPS_DENOMINATOR, floor_nonneg(fmul(max_target_ratio, bps)))
	if Int128Math.last_error != "":
		return null
	var cost_max: int = cost_raw_at_ratio(fleet, max_target_ratio, shipyard, config, money_scale)
	if Int128Math.last_error != "":
		return null
	if cost_max <= available_cash_raw:
		return max_target_ratio
	var cost_min: int = cost_raw_at_ratio(fleet, min_target_ratio, shipyard, config, money_scale)
	if Int128Math.last_error != "":
		return null
	if cost_min > available_cash_raw:
		return null
	if min_bps > max_bps:
		return min_target_ratio
	var lo: int = min_bps
	var hi: int = max_bps
	var best: PackedInt64Array = min_target_ratio
	while lo <= hi:
		var mid: int = (lo + hi) / 2
		var cand: PackedInt64Array = fmake(mid, BPS_DENOMINATOR)
		if fcmp(cand, min_target_ratio) < 0:
			cand = min_target_ratio
		elif fcmp(cand, max_target_ratio) > 0:
			cand = max_target_ratio
		var c: int = cost_raw_at_ratio(fleet, cand, shipyard, config, money_scale)
		if Int128Math.last_error != "":
			return null
		if c <= available_cash_raw:
			best = cand
			lo = mid + 1
		else:
			hi = mid - 1
	return best


## 全隊修到指定目標比例的總費用 raw；失敗回傳 -1 並設錯誤。
static func cost_raw_at_ratio(fleet: Dictionary, ratio: PackedInt64Array, shipyard: Dictionary, config: Dictionary, money_scale: int) -> int:
	var tot: int = 0
	for ship in fleet["ships"]:
		var start_raw: int = ship["current_hull_raw"]
		var target_raw: int = target_hull_raw_for_ship(ship, ratio)
		if target_raw < 0:
			return -1
		if target_raw <= start_raw:
			continue
		var c: int = compute_ship_repair_cost(
				fmake(start_raw, ship["max_hull_raw"]), fmake(target_raw, ship["max_hull_raw"]),
				ship["ship_type"], config, shipyard["price_multiplier"], money_scale)
		if c < 0:
			return -1
		tot += c
	return tot
