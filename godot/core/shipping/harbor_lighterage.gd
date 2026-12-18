extends RefCounted
## 港口水深分級、深吃水船靠淺水港駁船轉運（與 Python src/silver_sim/harbor_lighterage.py 一一對應）。
##
## 【解耦契約】本模組不依賴任何 fleet.gd；以「標準化船隊字典」輸入、以結果字典輸出：
##   fleet = {
##     "fleet_id": String,
##     "owner_account": [類型字串, entity_id],          # 對應 Python Fleet.owner_account
##     "ships": [ { "ship_id": String,                   # 以下三欄為本模組唯一讀取的船隻欄位
##                  "ship_type_id": String,
##                  "draft_class": "deep" | "shallow",   # 對應 ShipTypeSpec.draft_class.value
##                  "cargo_capacity": [分子, 分母] } ],  # 對應 ShipTypeSpec.cargo_capacity
##     "arrived_tick": int, "repair_complete_tick": int, "min_depart_tick_floor": int,
##   }
## has_deep_draft_ship／deep_draft_cargo_capacity 由 ships 的吃水欄位即時計算（與 Python
## Fleet._refresh_ship_caches 同一公式）。輸入字典絕不被就地修改；停泊時間更新以結果的
## fleet_timing_update 交由呼叫端寫回（對應 Python Fleet.set_dock_timing_state）。
##
## 【apply_arrival_lighterage 結果字典】
##   { "applied": bool, "receipt": null | {LighterageReceipt 全欄位}, "fleet_timing_update": null | {...},
##     "accounting_events": [ {record_harbor_lighterage 全部參數} ] }
##   失敗時只回傳 { "error": Python 例外類別名 }，帳本／遙測／管理器狀態完全不變。
## 【會計事件】accounting_events 的每個元素：
##   { "kind": "record_harbor_lighterage", "payer_account": [型,實體], "fleet_id": String,
##     "net_paid_raw": int, "revenue_transfers": [[型, 實體, raw], ...] }
##   由呼叫端自行餵給會計模組；本模組不囤積佇列、不回呼 accounting。
## 【分數】一律 [分子, 分母] 整數對（IntFrac）；金額一律 raw 整數；零浮點。
## 【遙測】HarborLighterageTelemetry 以字典表示（new_telemetry／telemetry_export／
##   reconciliation_diff_raw 三個靜態函式管理），帳戶鍵為 "類型:實體"。
## 已知限制：遙測累加以 int64 計算（Python 為無限精度），實務上遠低於上限。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"

## 港口水深等級字串（對應 Python HarborDepth.value；規格已定）。
const DEPTH_SHALLOW: String = "shallow"
const DEPTH_DEEP: String = "deep"
const DEPTH_VALUES: PackedStringArray = [DEPTH_SHALLOW, DEPTH_DEEP]
## 船隻吃水等級字串中代表深吃水者（對應 Python DraftClass.DEEP.value；規格已定）。
const DRAFT_DEEP: String = "deep"

## 帳戶對 [類型字串, entity_id] 的欄位位置與長度。
const ACCT_TYPE_POS: int = 0
const ACCT_ENTITY_POS: int = 1
const ACCT_PAIR_SIZE: int = 2
## 分帳明細 [類型, 實體, raw] 的金額欄位置。
const SPLIT_AMOUNT_POS: int = 2
## 分數對 [分子, 分母] 的欄位位置與長度。
const FRAC_NUM_POS: int = 0
const FRAC_DEN_POS: int = 1
const FRAC_PAIR_SIZE: int = 2
## 駁船費分帳桶順序（業主、城市、政府、火星池）；順序決定餘數歸屬（規格已定）。
const BUCKET_OWNER: int = 0
const BUCKET_CITY: int = 1
const BUCKET_GOV: int = 2
const BUCKET_MARS: int = 3
const BUCKET_COUNT: int = 4
## 帳戶鍵分隔字元（遙測用）。
const ACCT_KEY_SEP: String = ":"
## 駁船費轉帳備註前綴與分隔（對應 Python memo f"lighterage:{fleet_id}@{port_id}"）。
const MEMO_PREFIX: String = "lighterage:"
const MEMO_PORT_SEP: String = "@"
const EVENT_KIND: String = "record_harbor_lighterage"

const CONFIG_SHARE_KEYS: PackedStringArray = [
	"default_lighterage_revenue_share", "default_city_revenue_share",
	"default_gov_revenue_share", "default_mars_revenue_share",
]
const PORT_SHARE_KEYS: PackedStringArray = ["lighterage_share", "city_share", "gov_share", "mars_share"]

# 管理器狀態。
var is_valid: bool = true
var telemetry: Dictionary = {}
var _enabled: bool = true
var _extra_stay_ticks: int = 0
var _config: Dictionary = {}
var _ports: Dictionary = {}
var _money_scale: int = 0


# ================================================================ 共用小工具

static func _take() -> String:
	return Int128Math.take_error()


static func _is_frac_pair(v: Variant) -> bool:
	if not (v is Array or v is PackedInt64Array):
		return false
	if v.size() != FRAC_PAIR_SIZE:
		return false
	return typeof(v[FRAC_NUM_POS]) == TYPE_INT and typeof(v[FRAC_DEN_POS]) == TYPE_INT


## 取出分數；格式不符回傳空陣列並設 TypeError；分母為 0 設 ZeroDivisionError。
static func _frac(v: Variant) -> PackedInt64Array:
	if not _is_frac_pair(v):
		Int128Math._fail(ERR_TYPE)
		return PackedInt64Array()
	return IntFrac.make(v[FRAC_NUM_POS], v[FRAC_DEN_POS])


## 檢查帳戶對 [類型, 實體]；合法回傳 ""，否則回傳錯誤類別名（對應 AccountType()／AccountId 建構）。
static func _account_error(a: Variant) -> String:
	if not (a is Array) or a.size() != ACCT_PAIR_SIZE:
		return ERR_TYPE
	if typeof(a[ACCT_TYPE_POS]) != TYPE_STRING or typeof(a[ACCT_ENTITY_POS]) != TYPE_STRING:
		return ERR_TYPE
	if Ledger.ACCOUNT_TYPE_VALUES.find(a[ACCT_TYPE_POS]) < 0:
		return ERR_VALUE
	if a[ACCT_ENTITY_POS] == "":
		return ERR_VALUE
	return ""


static func _acct_type_name(a: Array) -> String:
	return a[ACCT_TYPE_POS]


static func _acct_key(a: Array) -> String:
	return "%s%s%s" % [a[ACCT_TYPE_POS], ACCT_KEY_SEP, a[ACCT_ENTITY_POS]]


static func _acct_of_key(key: String) -> Array:
	var cut: int = key.find(ACCT_KEY_SEP)
	return [key.substr(0, cut), key.substr(cut + 1)]


static func _bump(d: Dictionary, key: Variant, delta: int) -> void:
	d[key] = d.get(key, 0) + delta


static func _mars_account() -> Array:
	return [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.MARS_POOL], Ledger.MARS_POOL_ENTITY_ID]


# ================================================================ 設定與港口規格驗證

## 驗證 HarborLighterageConfig 字典；回傳 "" 或 Python 例外類別名。
static func validate_config(cfg: Dictionary) -> String:
	for k in ["enabled", "extra_stay_ticks", "fee_per_deep_cargo_capacity"] + Array(CONFIG_SHARE_KEYS):
		if not cfg.has(k):
			return ERR_KEY
	if typeof(cfg["enabled"]) != TYPE_BOOL:
		return ERR_TYPE
	if typeof(cfg["extra_stay_ticks"]) != TYPE_INT:
		return ERR_TYPE
	if cfg["extra_stay_ticks"] < 0:
		return ERR_VALUE
	if not _is_frac_pair(cfg["fee_per_deep_cargo_capacity"]):
		return ERR_TYPE
	var fee: PackedInt64Array = _frac(cfg["fee_per_deep_cargo_capacity"])
	if Int128Math.last_error != "":
		return _take()
	if IntFrac.sign(fee) < 0:
		return ERR_VALUE
	return _validate_shares(cfg, CONFIG_SHARE_KEYS)


## 逐一檢查比例型別與 [0, 1] 範圍後驗證總和恰為 1（設定與港口規格共用）。
static func _validate_shares(d: Dictionary, keys: PackedStringArray) -> String:
	var total: PackedInt64Array = IntFrac.zero()
	for k in keys:
		if not _is_frac_pair(d[k]):
			return ERR_TYPE
		var s: PackedInt64Array = _frac(d[k])
		if Int128Math.last_error != "":
			return _take()
		if IntFrac.sign(s) < 0 or IntFrac.cmp(s, IntFrac.one()) > 0:
			return ERR_VALUE
		total = IntFrac.add(total, s)
		if Int128Math.last_error != "":
			return _take()
	if not IntFrac.eq(total, IntFrac.one()):
		return ERR_VALUE
	return ""


## 驗證 PortHarborSpec 字典；回傳 "" 或 Python 例外類別名。
static func validate_port_spec(spec: Dictionary) -> String:
	for k in ["port_id", "harbor_depth", "owner_account", "city_account", "gov_account"] + Array(PORT_SHARE_KEYS):
		if not spec.has(k):
			return ERR_KEY
	for ak in ["owner_account", "city_account", "gov_account"]:
		var ae: String = _account_error(spec[ak])
		if ae != "":
			return ae
	if typeof(spec["port_id"]) != TYPE_STRING or spec["port_id"] == "":
		return ERR_VALUE
	if typeof(spec["harbor_depth"]) != TYPE_STRING or DEPTH_VALUES.find(spec["harbor_depth"]) < 0:
		return ERR_VALUE
	var allowed_owner: PackedStringArray = [
		Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.LIGHTERAGE],
		Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY],
		Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY],
		Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.GOV],
		Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER],
		Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.MARS_POOL],
	]
	if allowed_owner.find(spec["owner_account"][ACCT_TYPE_POS]) < 0:
		return ERR_VALUE
	var allowed_city: PackedStringArray = [
		Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY],
		Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY],
	]
	if allowed_city.find(spec["city_account"][ACCT_TYPE_POS]) < 0:
		return ERR_VALUE
	if spec["gov_account"][ACCT_TYPE_POS] != Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.GOV]:
		return ERR_VALUE
	return _validate_shares(spec, PORT_SHARE_KEYS)


# ================================================================ 費用與分流

## 依深吃水船合計倉容計算單次駁船費 raw（向上捨入）；失敗回傳 0 並設錯誤。
static func compute_lighterage_fee(deep_cargo_capacity: Variant, config: Dictionary, money_scale: int) -> int:
	var cap: PackedInt64Array = _frac(deep_cargo_capacity)
	if Int128Math.last_error != "":
		return 0
	var rate: PackedInt64Array = _frac(config["fee_per_deep_cargo_capacity"])
	if Int128Math.last_error != "":
		return 0
	if IntFrac.sign(cap) <= 0 or IntFrac.sign(rate) <= 0:
		if money_scale < 1:
			return Int128Math._fail(ERR_VALUE)
		return 0
	var exact: PackedInt64Array = IntFrac.mul(cap, rate)
	if Int128Math.last_error != "":
		return 0
	return FixedPoint.money_from_fraction(
		exact[FRAC_NUM_POS], exact[FRAC_DEN_POS], money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)


## 依港口分帳比例拆算；回傳 [[類型, 實體, raw], ...]（相同帳戶合併、只留正額、總和等於 total）。
static func compute_lighterage_revenue_splits(total_fee_raw: int, port_spec: Dictionary) -> Array:
	var out: Array = []
	if total_fee_raw <= 0:
		return out
	var shares: Array = []
	for k in PORT_SHARE_KEYS:
		var s: PackedInt64Array = _frac(port_spec[k])
		if Int128Math.last_error != "":
			return out
		shares.append(s)
	var accts: Array = [
		port_spec["owner_account"], port_spec["city_account"], port_spec["gov_account"], _mars_account(),
	]
	var allocs: Array = []
	var first_nonzero: int = -1
	var allocated: int = 0
	for i in range(BUCKET_COUNT):
		var sh: PackedInt64Array = shares[i]
		var positive: bool = IntFrac.sign(sh) > 0
		if positive and first_nonzero < 0:
			first_nonzero = i
		var part: int = 0
		if positive:
			part = Int128Math.mul_div_floor(total_fee_raw, sh[FRAC_NUM_POS], sh[FRAC_DEN_POS])
			if Int128Math.last_error != "":
				return out
		allocs.append(part)
		allocated += part
	var remainder: int = total_fee_raw - allocated
	if remainder > 0:
		if first_nonzero < 0:
			Int128Math._fail("AssertionError")
			return []
		allocs[first_nonzero] += remainder
	var pos_of: Dictionary = {}
	for i in range(BUCKET_COUNT):
		if allocs[i] <= 0:
			continue
		var key: String = _acct_key(accts[i])
		if pos_of.has(key):
			out[pos_of[key]][SPLIT_AMOUNT_POS] += allocs[i]
		else:
			pos_of[key] = out.size()
			out.append([accts[i][ACCT_TYPE_POS], accts[i][ACCT_ENTITY_POS], allocs[i]])
	return out


# ================================================================ 遙測

static func new_telemetry() -> Dictionary:
	return {
		"lighterage_events": 0,
		"total_fee_paid_raw": 0,
		"lighterage_wallet_received_raw": 0,
		"split_received_total_raw": 0,
		"fee_by_account_raw": {},
		"received_by_account_raw": {},
		"fee_by_port_raw": {},
		"events_by_port": {},
		"events_by_ship_type": {},
		"scheduled_extra_lighterage_ticks": 0,
		"scheduled_extra_lighterage_ship_ticks": 0,
	}


## 駁船付款總額 vs 多方分流實收 vs LIGHTERAGE 錢包餘額之誤差（應為 0）。
static func reconciliation_diff_raw(tel: Dictionary, ledger: Ledger) -> int:
	var wallet_sum: int = 0
	for idx in ledger.sorted_indices():
		if ledger.account_type_of(idx) == Ledger.AccountType.LIGHTERAGE:
			wallet_sum += ledger.balance_of(idx)
	return maxi(
		absi(tel["total_fee_paid_raw"] - tel["split_received_total_raw"]),
		absi(tel["lighterage_wallet_received_raw"] - wallet_sum))


static func _sorted_acct_rows(d: Dictionary) -> Array:
	var rows: Array = []
	for key in d:
		var a: Array = _acct_of_key(key)
		rows.append([a[ACCT_TYPE_POS], a[ACCT_ENTITY_POS], d[key]])
	rows.sort_custom(func(x: Array, y: Array) -> bool:
		if x[ACCT_TYPE_POS] != y[ACCT_TYPE_POS]:
			return x[ACCT_TYPE_POS] < y[ACCT_TYPE_POS]
		return x[ACCT_ENTITY_POS] < y[ACCT_ENTITY_POS])
	return rows


static func _sorted_pair_rows(d: Dictionary) -> Array:
	var rows: Array = []
	for key in d:
		rows.append([key, d[key]])
	rows.sort_custom(func(x: Array, y: Array) -> bool: return x[0] < y[0])
	return rows


## 匯出決定性排序的遙測快照（供黃金檔逐欄位比對）。
static func telemetry_export(tel: Dictionary) -> Dictionary:
	return {
		"lighterage_events": tel["lighterage_events"],
		"total_fee_paid_raw": tel["total_fee_paid_raw"],
		"lighterage_wallet_received_raw": tel["lighterage_wallet_received_raw"],
		"split_received_total_raw": tel["split_received_total_raw"],
		"fee_by_account_raw": _sorted_acct_rows(tel["fee_by_account_raw"]),
		"received_by_account_raw": _sorted_acct_rows(tel["received_by_account_raw"]),
		"fee_by_port_raw": _sorted_pair_rows(tel["fee_by_port_raw"]),
		"events_by_port": _sorted_pair_rows(tel["events_by_port"]),
		"events_by_ship_type": _sorted_pair_rows(tel["events_by_ship_type"]),
		"scheduled_extra_lighterage_ticks": tel["scheduled_extra_lighterage_ticks"],
		"scheduled_extra_lighterage_ship_ticks": tel["scheduled_extra_lighterage_ship_ticks"],
	}


# ================================================================ 管理器

## config／ports 先經 validate_config／validate_port_spec；失敗時 is_valid=false 並設錯誤。
## ports：port_id -> PortHarborSpec 字典（會被複製，不就地修改輸入）。
func _init(p_config: Dictionary, p_ports: Dictionary, p_money_scale: int) -> void:
	telemetry = new_telemetry()
	var ce: String = validate_config(p_config)
	if ce != "":
		is_valid = false
		Int128Math._fail(ce)
		return
	for pid in p_ports:
		var pe: String = validate_port_spec(p_ports[pid])
		if pe != "":
			is_valid = false
			Int128Math._fail(pe)
			return
	_config = p_config.duplicate(true)
	_enabled = p_config["enabled"]
	_extra_stay_ticks = p_config["extra_stay_ticks"]
	_money_scale = p_money_scale
	for pid in p_ports:
		_ports[pid] = p_ports[pid].duplicate(true)


func is_enabled() -> bool:
	return _enabled


## 目前所有淺水港 id（排序後）。
func shallow_port_ids() -> Array:
	var ids: Array = []
	for pid in _ports:
		if _ports[pid]["harbor_depth"] == DEPTH_SHALLOW:
			ids.append(pid)
	ids.sort()
	return ids


## 未知港口：KeyError。
func harbor_depth_of(port_id: String) -> String:
	if not _ports.has(port_id):
		Int128Math._fail(ERR_KEY)
		return ""
	return _ports[port_id]["harbor_depth"]


## 未知港口：回傳 null 並設 KeyError。
func is_shallow_port(port_id: String) -> Variant:
	if not _ports.has(port_id):
		Int128Math._fail(ERR_KEY)
		return null
	return _ports[port_id]["harbor_depth"] == DEPTH_SHALLOW


## 永久升級為深水港：回傳 true（已升級）、false（原即深水港）、null（未知港口，KeyError）。
func upgrade_harbor_to_deep(port_id: String) -> Variant:
	if not _ports.has(port_id):
		Int128Math._fail(ERR_KEY)
		return null
	if _ports[port_id]["harbor_depth"] == DEPTH_DEEP:
		return false
	_ports[port_id]["harbor_depth"] = DEPTH_DEEP
	return true


## 純查詢：回傳 {"extra_ticks": int, "fee_raw": int}；失敗回傳 {"error": 類別名}。
func estimate_arrival_penalty(fleet_has_deep: bool, deep_cargo_capacity: Variant, port_id: String) -> Dictionary:
	if not _enabled or not fleet_has_deep:
		return {"extra_ticks": 0, "fee_raw": 0}
	if not _ports.has(port_id) or _ports[port_id]["harbor_depth"] != DEPTH_SHALLOW:
		return {"extra_ticks": 0, "fee_raw": 0}
	var fee: int = compute_lighterage_fee(deep_cargo_capacity, _config, _money_scale)
	if Int128Math.last_error != "":
		return {"error": _take()}
	return {"extra_ticks": _extra_stay_ticks, "fee_raw": fee}


static func _not_applied() -> Dictionary:
	return {"applied": false, "receipt": null, "fleet_timing_update": null, "accounting_events": []}


## 讀取船隊字典的深吃水摘要；回傳 {"has_deep","cap","ship_count","deep_type_ids"} 或 {"error"}。
static func _fleet_deep_info(fleet: Dictionary) -> Dictionary:
	for k in ["fleet_id", "owner_account", "ships", "arrived_tick", "repair_complete_tick", "min_depart_tick_floor"]:
		if not fleet.has(k):
			return {"error": ERR_KEY}
	var ships: Variant = fleet["ships"]
	if not (ships is Array) or ships.is_empty():
		return {"error": ERR_VALUE}
	var ae: String = _account_error(fleet["owner_account"])
	if ae != "":
		return {"error": ae}
	var has_deep: bool = false
	var cap: PackedInt64Array = IntFrac.zero()
	var type_ids: Array = []
	for sh in ships:
		for k in ["ship_type_id", "draft_class", "cargo_capacity"]:
			if not sh.has(k):
				return {"error": ERR_KEY}
		if sh["draft_class"] == DRAFT_DEEP:
			var c: PackedInt64Array = _frac(sh["cargo_capacity"])
			if Int128Math.last_error != "":
				return {"error": _take()}
			cap = IntFrac.add(cap, c)
			if Int128Math.last_error != "":
				return {"error": _take()}
			has_deep = true
			type_ids.append(sh["ship_type_id"])
	return {"has_deep": has_deep, "cap": cap, "ship_count": ships.size(), "deep_type_ids": type_ids}


static func _earliest_departure(arrived: int, repair: int, floor_tick: int, min_stay: int) -> int:
	return maxi(maxi(arrived + min_stay, repair), floor_tick)


## 船隊靠港瞬間：若含深吃水船且為淺水港，一次結算 PASSIVE 駁船費與額外停泊冷卻。
## 成功回傳結果字典（見檔頭契約）；失敗回傳 {"error": 類別名} 且帳本／遙測／狀態完全不變。
func apply_arrival_lighterage(
		fleet: Dictionary, port_id: String, ledger: Ledger, round_index: int, current_tick: int,
		port_min_stay_ticks: int) -> Dictionary:
	if not _enabled:
		return _not_applied()
	var info: Dictionary = _fleet_deep_info(fleet)
	if info.has("error"):
		return info
	if not info["has_deep"]:
		return _not_applied()
	if not _ports.has(port_id) or _ports[port_id]["harbor_depth"] != DEPTH_SHALLOW:
		return _not_applied()
	var port_spec: Dictionary = _ports[port_id]

	var deep_cap: PackedInt64Array = info["cap"]
	var fee: int = compute_lighterage_fee(deep_cap, _config, _money_scale)
	if Int128Math.last_error != "":
		return {"error": _take()}
	var payer: Array = fleet["owner_account"]
	var splits: Array = compute_lighterage_revenue_splits(fee, port_spec)
	if Int128Math.last_error != "":
		return {"error": _take()}

	var payer_idx: int = ledger.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(payer[ACCT_TYPE_POS]), payer[ACCT_ENTITY_POS])
	var fleet_id: String = fleet["fleet_id"]
	var memo: String = "%s%s%s%s" % [MEMO_PREFIX, fleet_id, MEMO_PORT_SEP, port_id]
	var specs: Array = []
	var posted: Array = []
	var net_paid: int = 0
	for row in splits:
		var amount: int = row[SPLIT_AMOUNT_POS]
		if row[ACCT_TYPE_POS] == payer[ACCT_TYPE_POS] and row[ACCT_ENTITY_POS] == payer[ACCT_ENTITY_POS]:
			continue
		if amount <= 0:
			continue
		var to_idx: int = ledger.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(row[ACCT_TYPE_POS]), row[ACCT_ENTITY_POS])
		specs.append(Ledger.make_spec(
			Ledger.MoneyFlowCategory.HARBOR_LIGHTERAGE, payer_idx, to_idx, amount,
			Ledger.ExpenseNature.PASSIVE, memo))
		posted.append([row[ACCT_TYPE_POS], row[ACCT_ENTITY_POS], amount])
		net_paid += amount
	if not specs.is_empty():
		if ledger.transfer_atomic(round_index, specs) < 0:
			return {"error": _take()}

	var arrived: int = fleet["arrived_tick"]
	var repair: int = fleet["repair_complete_tick"]
	var floor_tick: int = fleet["min_depart_tick_floor"]
	var prev_depart: int = _earliest_departure(arrived, repair, floor_tick, port_min_stay_ticks)
	var target_floor: int = arrived + port_min_stay_ticks + _extra_stay_ticks
	var new_floor: int = maxi(floor_tick, target_floor)
	var actual_extra: int = maxi(0, _earliest_departure(arrived, repair, new_floor, port_min_stay_ticks) - prev_depart)

	var tel: Dictionary = telemetry
	tel["lighterage_events"] += 1
	tel["total_fee_paid_raw"] += net_paid
	_bump(tel["fee_by_account_raw"], _acct_key(payer), net_paid)
	_bump(tel["fee_by_port_raw"], port_id, net_paid)
	_bump(tel["events_by_port"], port_id, 1)
	for st_id in info["deep_type_ids"]:
		_bump(tel["events_by_ship_type"], st_id, 1)
	var lighterage_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.LIGHTERAGE]
	for row in posted:
		tel["split_received_total_raw"] += row[SPLIT_AMOUNT_POS]
		_bump(tel["received_by_account_raw"], _acct_key(row), row[SPLIT_AMOUNT_POS])
		if row[ACCT_TYPE_POS] == lighterage_type:
			tel["lighterage_wallet_received_raw"] += row[SPLIT_AMOUNT_POS]
	tel["scheduled_extra_lighterage_ticks"] += actual_extra
	tel["scheduled_extra_lighterage_ship_ticks"] += actual_extra * info["ship_count"]

	var receipt: Dictionary = {
		"fleet_id": fleet_id,
		"port_id": port_id,
		"round_index": round_index,
		"current_tick": current_tick,
		"deep_cargo_capacity": [deep_cap[FRAC_NUM_POS], deep_cap[FRAC_DEN_POS]],
		"extra_stay_ticks": _extra_stay_ticks,
		"new_min_depart_tick_floor": new_floor,
		"fee_paid_raw": net_paid,
		"fee_paid_scale": _money_scale,
		"revenue_transfers": posted.duplicate(true),
	}
	return {
		"applied": true,
		"receipt": receipt,
		"fleet_timing_update": {
			"arrived_tick": arrived,
			"repair_complete_tick": repair,
			"min_depart_tick_floor": new_floor,
			"changed": new_floor != floor_tick,
		},
		"accounting_events": [{
			"kind": EVENT_KIND,
			"payer_account": [payer[ACCT_TYPE_POS], payer[ACCT_ENTITY_POS]],
			"fleet_id": fleet_id,
			"net_paid_raw": net_paid,
			"revenue_transfers": posted.duplicate(true),
		}],
	}


func export_save_state() -> Dictionary:
	var depths_out: Dictionary = {}
	var p_keys: Array = _ports.keys()
	p_keys.sort()
	for pid_v in p_keys:
		var pid: String = String(pid_v)
		depths_out[pid] = String(_ports[pid]["harbor_depth"])
	return {
		"enabled": _enabled,
		"telemetry": telemetry.duplicate(true),
		"harbor_depths_by_port": depths_out,
	}


func restore_save_state(st: Dictionary) -> Dictionary:
	if bool(st.get("enabled", false)) != _enabled:
		return {"ok": false, "error": "HarborLighterage enabled 不符"}
	telemetry = (st["telemetry"] as Dictionary).duplicate(true)
	if st.has("harbor_depths_by_port") and st["harbor_depths_by_port"] is Dictionary:
		var depths_in: Dictionary = st["harbor_depths_by_port"]
		for pid_v in depths_in:
			var pid: String = String(pid_v)
			if not _ports.has(pid):
				return {"ok": false, "error": "HarborLighterage 未知港口：%s" % pid}
			var d_val: String = String(depths_in[pid_v])
			if d_val != DEPTH_DEEP and d_val != DEPTH_SHALLOW:
				return {"ok": false, "error": "HarborLighterage 非法水深值：%s" % d_val}
			_ports[pid]["harbor_depth"] = d_val
	return {"ok": true}
