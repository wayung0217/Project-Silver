extends RefCounted
## L4C 船塢吃實體建材動態造船系統、軍械外包過渡與三級船廠錨點（1:1 移植 Python src/silver_sim/shipbuilding.py）。
##
## 規格與護欄：
##   - 嚴禁寫死任何 ship_type_id、city_id、good_id（cannons/weapons）或遊戲 Magic Number；
##     材料分流完全依據外部注入之 active_goods（good.active_in_simulation）與 config 執行。
##   - 以輕量字典（world_ctx / port_ctx）解耦世界／單城介面，零循環 preload，100% 零 float。
##   - 所有操作回傳無狀態 accounting_events 與 shipbuilding_consumed_delta / shipbuilding_consumed_by_port。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Market = preload("res://core/economy/market.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")

## 錯誤識別常數（與 Python 例外類別名稱 1:1 對齊）。
const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"
const ERR_RUNTIME: String = "RuntimeError"
const ERR_PERMISSION: String = "PermissionError"
const ERR_CAPACITY_FULL: String = "ShipyardCapacityFullError"
const ERR_ELIGIBILITY: String = "ShipbuildingEligibilityError"
const ERR_CANCELLATION: String = "ShipbuildingCancellationError"
const ERR_OWNERSHIP: String = "FleetOwnershipError"
const ERR_NOT_DOCKED: String = "FleetNotDockedError"
const ERR_NOT_DOCKED_AT_PORT: String = "FleetNotDockedAtPortError"
const ERR_REPAIR_IN_PROGRESS: String = "FleetRepairInProgressError"
const ERR_INSUFFICIENT_FUNDS: String = "InsufficientFundsError"

## 船廠等級錨點常數（來源：shipbuilding.py L50-62 / economy_v15.md 規格已定）。
const TIER_SMALL: String = "small"
const TIER_MEDIUM: String = "medium"
const TIER_LARGE: String = "large"
const TIER_VALUES: PackedStringArray = [TIER_SMALL, TIER_MEDIUM, TIER_LARGE]
const TIER_RANKS: Dictionary = {TIER_SMALL: 0, TIER_MEDIUM: 1, TIER_LARGE: 2}

## 造船訂單生命週期狀態機（來源：shipbuilding.py L65-102 規格已定）。
const STATUS_PENDING: String = "pending"
const STATUS_GATHERING_MATERIALS: String = "gathering_materials"
const STATUS_WAITING_SLIPWAY: String = "waiting_slipway"
const STATUS_BUILDING: String = "building"
const STATUS_READY_FOR_PICKUP: String = "ready_for_pickup"
const STATUS_CLAIMED: String = "claimed"
const STATUS_CANCELLED: String = "cancelled"

const ACTIVE_SLOT_STATUSES: PackedStringArray = [
	STATUS_PENDING,
	STATUS_GATHERING_MATERIALS,
	STATUS_WAITING_SLIPWAY,
	STATUS_BUILDING,
]
const CANCELLABLE_STATUSES: PackedStringArray = [
	STATUS_PENDING,
	STATUS_GATHERING_MATERIALS,
	STATUS_WAITING_SLIPWAY,
]
const OPEN_ORDER_STATUSES: PackedStringArray = [
	STATUS_PENDING,
	STATUS_GATHERING_MATERIALS,
	STATUS_WAITING_SLIPWAY,
	STATUS_BUILDING,
	STATUS_READY_FOR_PICKUP,
]

## 不符合造船資格之原因碼（來源：shipbuilding.py L663-674 規格已定）。
const REASON_UNKNOWN_SHIP_TYPE: String = "unknown_ship_type"
const REASON_NOT_BUILDABLE: String = "not_buildable"
const REASON_SHALLOW_FORBIDS_DEEP: String = "shallow_port_forbids_deep_ship"
const REASON_WARSHIP_REGION: String = "warship_origin_region_mismatch"
const REASON_TRADE_REGION: String = "trade_ship_origin_region_mismatch"

## 允許之買方與船塢帳戶類型群組（來源：shipbuilding.py L293-315, L873 規格已定）。
const BUYER_ACCOUNT_TYPES: PackedStringArray = ["player", "trader"]
const FACILITY_OWNER_TYPES: PackedStringArray = [
	"dockyard", "city", "city_treasury", "gov", "player", "mars_pool",
]
const CITY_TREASURY_ACCOUNT_TYPES: PackedStringArray = ["city", "city_treasury"]
const GOV_ACCOUNT_TYPES: PackedStringArray = ["gov"]

## 無狀態會計事件名稱常數（來源：accounting.py / shipbuilding.py 規格已定）。
const EVENT_SHIPYARD_DIRECT_BUY: String = "record_shipyard_direct_material_buy"
const EVENT_SHIPBUILDING_PREPAYMENT: String = "record_shipbuilding_prepayment"
const EVENT_SHIPBUILDING_ORDNANCE: String = "record_shipbuilding_ordnance_cost"
const EVENT_SHIPBUILDING_MARGIN_SPLIT: String = "record_shipbuilding_margin_split"
const EVENT_SHIPBUILDING_CANCELLATION: String = "record_shipbuilding_cancellation"
const EVENT_REATTRIBUTE_CAPEX: String = "reattribute_shipbuilding_capex_to_fleet"

## 唯讀審計擴充欄位開關（預設關閉，確保 golden_runner 零多餘鍵；由 world/AIAuditLogger 啟閉）。
static var audit_fields_enabled: bool = false

## 編號、分隔與分類帳備忘錄常數（來源：shipbuilding.py L938, L952, L1060, L1192, L1299, L1656, L1742, L1784 規格已定）。
const ORDER_ID_PREFIX: String = "sb_"
const ORDER_ID_PAD_WIDTH: int = 6
const SHIP_ID_SUFFIX: String = "_ship"
const FLEET_ID_PREFIX: String = "fleet_"
const PORT_GOOD_SEP: String = ":"
const MEMO_ORDER: String = "shipbuilding_order:"
const MEMO_DIRECT: String = "shipbuilding_direct:"
const MEMO_ORDNANCE: String = "shipbuilding_ordnance:"
const MEMO_SPLIT: String = "shipbuilding_split:"
const MEMO_CANCEL_REFUND: String = "shipbuilding_cancel_refund:"
const MEMO_SEP: String = ":"

## 最小檢核邊界與預設流水起點（用途：防無效輸入與一致遞增序號；來源：shipbuilding.py 規格已定）。
const FIRST_SEQ: int = 1
const MIN_SCALE: int = 1
const MIN_SLOTS: int = 1
const MIN_DAYS: int = 1
const MIN_GRACE_DAYS: int = 0
const MIN_PRIORITY_RANK: int = 0
const ACCT_TYPE_POS: int = 0
const ACCT_ENTITY_POS: int = 1
const ACCT_PAIR_SIZE: int = 2
const NUM: int = 0
const DEN: int = 1


static func _to_big_frac(v: Variant) -> Array:
	if v is Array and BigFrac.is_valid(v):
		return BigFrac.make((v as Array)[NUM], (v as Array)[DEN])
	return BigFrac.from_variant(v)


static func _copy_acct_ref(acct: Array) -> Array:
	return [String(acct[ACCT_TYPE_POS]), String(acct[ACCT_ENTITY_POS])]


static func _acct_ref_valid(acct: Variant) -> bool:
	if not (acct is Array):
		return false
	var arr: Array = acct
	if arr.size() != ACCT_PAIR_SIZE:
		return false
	return typeof(arr[ACCT_TYPE_POS]) == TYPE_STRING and typeof(arr[ACCT_ENTITY_POS]) == TYPE_STRING


static func _acct_eq(a: Array, b: Array) -> bool:
	return a[ACCT_TYPE_POS] == b[ACCT_TYPE_POS] and a[ACCT_ENTITY_POS] == b[ACCT_ENTITY_POS]


static func _fail_dict(kind: String) -> Dictionary:
	Int128Math._fail(kind)
	return {"ok": false, "error": kind}


static func _fail_state() -> Dictionary:
	var e: String = Int128Math.take_error()
	return {"ok": false, "error": e if e != "" else ERR_VALUE}


static func port_good_key(port_id: String, good_id: String) -> String:
	return "%s%s%s" % [port_id, PORT_GOOD_SEP, good_id]


# ================================================================ 靜態規格檢核與建構

static func make_tier_spec(tier: String, max_active_orders: Variant, slipways: Variant) -> Dictionary:
	Int128Math.clear_error()
	if TIER_VALUES.find(tier) < 0:
		return _fail_dict(ERR_VALUE)
	if typeof(max_active_orders) != TYPE_INT or typeof(slipways) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	var mao: int = max_active_orders
	var slp: int = slipways
	if mao < MIN_SLOTS or slp < MIN_SLOTS or slp > mao:
		return _fail_dict(ERR_VALUE)
	return {
		"ok": true,
		"tier_spec": {
			"tier": tier,
			"max_active_orders": mao,
			"slipways": slp,
		},
	}


static func make_config(raw: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var req_keys: PackedStringArray = [
		"enabled",
		"enforce_warship_origin_region",
		"enforce_trade_ship_origin_region",
		"unactivated_material_cost_multiplier",
		"city_safety_reserve_days",
		"buy_order_price_multiplier",
		"buy_order_market_premium_multiplier",
		"buy_order_escalation_grace_days",
		"buy_order_escalation_step_days",
		"buy_order_escalation_step_increment",
		"buy_order_max_price_multiplier",
		"buy_order_priority_rank",
		"max_concurrent_orders_per_trader",
		"max_concurrent_orders_per_fleet",
		"order_seek_redirect_days",
		"pickup_overdue_redirect_days",
		"long_gather_warning_days",
		"default_shallow_shipyard_tier",
		"default_deep_shipyard_tier",
		"shipyard_tiers",
	]
	for k in req_keys:
		if not raw.has(k):
			return _fail_dict(ERR_KEY)

	for bk in ["enabled", "enforce_warship_origin_region", "enforce_trade_ship_origin_region"]:
		if typeof(raw[bk]) != TYPE_BOOL:
			return _fail_dict(ERR_TYPE)

	var unact_mult: Array = _to_big_frac(raw["unactivated_material_cost_multiplier"])
	var safety_days: Array = _to_big_frac(raw["city_safety_reserve_days"])
	var bo_mult: Array = _to_big_frac(raw["buy_order_price_multiplier"])
	var dyn_mult: Array = _to_big_frac(raw["buy_order_market_premium_multiplier"])
	var step_inc: Array = _to_big_frac(raw["buy_order_escalation_step_increment"])
	var max_mult: Array = _to_big_frac(raw["buy_order_max_price_multiplier"])
	if Int128Math.last_error != "":
		return _fail_state()

	if BigFrac.sign_of(unact_mult) < 0 or BigFrac.sign_of(safety_days) < 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(bo_mult) <= 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(dyn_mult, BigFrac.one()) < 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.sign_of(step_inc) < 0:
		return _fail_dict(ERR_VALUE)
	if BigFrac.cmp(max_mult, bo_mult) < 0:
		return _fail_dict(ERR_VALUE)

	for ik_zero in ["buy_order_priority_rank", "buy_order_escalation_grace_days"]:
		if typeof(raw[ik_zero]) != TYPE_INT:
			return _fail_dict(ERR_TYPE)
		if int(raw[ik_zero]) < MIN_PRIORITY_RANK:
			return _fail_dict(ERR_VALUE)

	for ik_pos in [
		"buy_order_escalation_step_days",
		"max_concurrent_orders_per_trader",
		"max_concurrent_orders_per_fleet",
		"order_seek_redirect_days",
		"pickup_overdue_redirect_days",
		"long_gather_warning_days",
	]:
		if typeof(raw[ik_pos]) != TYPE_INT:
			return _fail_dict(ERR_TYPE)
		if int(raw[ik_pos]) < MIN_DAYS:
			return _fail_dict(ERR_VALUE)

	var def_shallow: String = String(raw["default_shallow_shipyard_tier"])
	var def_deep: String = String(raw["default_deep_shipyard_tier"])
	if TIER_VALUES.find(def_shallow) < 0 or TIER_VALUES.find(def_deep) < 0:
		return _fail_dict(ERR_VALUE)

	if not (raw["shipyard_tiers"] is Dictionary):
		return _fail_dict(ERR_TYPE)
	var raw_tiers: Dictionary = raw["shipyard_tiers"]
	var norm_tiers: Dictionary = {}
	for req_t in TIER_VALUES:
		if not raw_tiers.has(req_t):
			return _fail_dict(ERR_VALUE)
		var entry: Variant = raw_tiers[req_t]
		if not (entry is Dictionary):
			return _fail_dict(ERR_TYPE)
		var ed: Dictionary = entry
		var entry_tier: String = String(ed.get("tier", req_t))
		if entry_tier != req_t:
			return _fail_dict(ERR_VALUE)
		var ts: Dictionary = make_tier_spec(req_t, ed.get("max_active_orders", -1), ed.get("slipways", -1))
		if not ts.get("ok", false):
			return ts
		norm_tiers[req_t] = ts["tier_spec"]

	return {
		"ok": true,
		"config": {
			"enabled": raw["enabled"],
			"enforce_warship_origin_region": raw["enforce_warship_origin_region"],
			"enforce_trade_ship_origin_region": raw["enforce_trade_ship_origin_region"],
			"unactivated_material_cost_multiplier": unact_mult,
			"city_safety_reserve_days": safety_days,
			"buy_order_price_multiplier": bo_mult,
			"buy_order_market_premium_multiplier": dyn_mult,
			"buy_order_escalation_grace_days": int(raw["buy_order_escalation_grace_days"]),
			"buy_order_escalation_step_days": int(raw["buy_order_escalation_step_days"]),
			"buy_order_escalation_step_increment": step_inc,
			"buy_order_max_price_multiplier": max_mult,
			"buy_order_priority_rank": int(raw["buy_order_priority_rank"]),
			"max_concurrent_orders_per_trader": int(raw["max_concurrent_orders_per_trader"]),
			"max_concurrent_orders_per_fleet": int(raw["max_concurrent_orders_per_fleet"]),
			"order_seek_redirect_days": int(raw["order_seek_redirect_days"]),
			"pickup_overdue_redirect_days": int(raw["pickup_overdue_redirect_days"]),
			"long_gather_warning_days": int(raw["long_gather_warning_days"]),
			"default_shallow_shipyard_tier": def_shallow,
			"default_deep_shipyard_tier": def_deep,
			"shipyard_tiers": norm_tiers,
		},
	}


static func make_facility(raw: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	for req in [
		"port_id", "tier", "shipyard_regions",
		"owner_account", "city_treasury_account", "gov_account",
		"price_multiplier", "speed_multiplier",
		"city_share", "gov_share", "mars_share", "dockyard_share",
	]:
		if not raw.has(req):
			return _fail_dict(ERR_KEY)

	var pid: String = String(raw["port_id"])
	if pid.is_empty():
		return _fail_dict(ERR_VALUE)
	var tier: String = String(raw["tier"])
	if TIER_VALUES.find(tier) < 0:
		return _fail_dict(ERR_VALUE)

	var reg_src: Variant = raw["shipyard_regions"]
	if not (reg_src is Array or reg_src is PackedStringArray or reg_src is Dictionary):
		return _fail_dict(ERR_TYPE)
	var reg_set: Dictionary = {}
	if reg_src is Dictionary:
		for rk in reg_src:
			if not String(rk).is_empty():
				reg_set[String(rk)] = true
	else:
		for rs in reg_src:
			if not String(rs).is_empty():
				reg_set[String(rs)] = true
	if reg_set.is_empty():
		return _fail_dict(ERR_VALUE)
	var reg_keys: Array = reg_set.keys()
	reg_keys.sort()

	if (
		not _acct_ref_valid(raw["owner_account"])
		or not _acct_ref_valid(raw["city_treasury_account"])
		or not _acct_ref_valid(raw["gov_account"])
	):
		return _fail_dict(ERR_TYPE)
	var owner_acct: Array = _copy_acct_ref(raw["owner_account"] as Array)
	var city_acct: Array = _copy_acct_ref(raw["city_treasury_account"] as Array)
	var gov_acct: Array = _copy_acct_ref(raw["gov_account"] as Array)
	if FACILITY_OWNER_TYPES.find(owner_acct[ACCT_TYPE_POS]) < 0:
		return _fail_dict(ERR_VALUE)
	if CITY_TREASURY_ACCOUNT_TYPES.find(city_acct[ACCT_TYPE_POS]) < 0:
		return _fail_dict(ERR_VALUE)
	if GOV_ACCOUNT_TYPES.find(gov_acct[ACCT_TYPE_POS]) < 0:
		return _fail_dict(ERR_VALUE)

	var px_mult: Array = _to_big_frac(raw["price_multiplier"])
	var sp_mult: Array = _to_big_frac(raw["speed_multiplier"])
	if Int128Math.last_error != "":
		return _fail_state()
	if BigFrac.sign_of(px_mult) <= 0 or BigFrac.sign_of(sp_mult) <= 0:
		return _fail_dict(ERR_VALUE)

	var c_sh: Array = _to_big_frac(raw["city_share"])
	var g_sh: Array = _to_big_frac(raw["gov_share"])
	var m_sh: Array = _to_big_frac(raw["mars_share"])
	var d_sh: Array = _to_big_frac(raw["dockyard_share"])
	if Int128Math.last_error != "":
		return _fail_state()
	for sh in [c_sh, g_sh, m_sh, d_sh]:
		if BigFrac.sign_of(sh) < 0 or BigFrac.cmp(sh, BigFrac.one()) > 0:
			return _fail_dict(ERR_VALUE)
	var sh_sum: Array = BigFrac.add(BigFrac.add(c_sh, g_sh), BigFrac.add(m_sh, d_sh))
	if not BigFrac.eq(sh_sum, BigFrac.one()):
		return _fail_dict(ERR_VALUE)

	var mao_ov: Variant = raw.get("max_active_orders_override", null)
	if mao_ov != null:
		if typeof(mao_ov) != TYPE_INT:
			return _fail_dict(ERR_TYPE)
		if int(mao_ov) < MIN_SLOTS:
			return _fail_dict(ERR_VALUE)
	var slp_ov: Variant = raw.get("slipways_override", null)
	if slp_ov != null:
		if typeof(slp_ov) != TYPE_INT:
			return _fail_dict(ERR_TYPE)
		if int(slp_ov) < MIN_SLOTS:
			return _fail_dict(ERR_VALUE)

	return {
		"ok": true,
		"facility": {
			"port_id": pid,
			"tier": tier,
			"shipyard_regions": PackedStringArray(reg_keys),
			"shipyard_regions_set": reg_set,
			"owner_account": owner_acct,
			"city_treasury_account": city_acct,
			"gov_account": gov_acct,
			"price_multiplier": px_mult,
			"speed_multiplier": sp_mult,
			"city_share": c_sh,
			"gov_share": g_sh,
			"mars_share": m_sh,
			"dockyard_share": d_sh,
			"max_active_orders_override": mao_ov,
			"slipways_override": slp_ov,
		},
	}


static func facility_max_active_orders(fac: Dictionary, cfg: Dictionary) -> int:
	if fac["max_active_orders_override"] != null:
		return int(fac["max_active_orders_override"])
	return int((cfg["shipyard_tiers"][fac["tier"]] as Dictionary)["max_active_orders"])


static func facility_slipways(fac: Dictionary, cfg: Dictionary) -> int:
	if fac["slipways_override"] != null:
		return int(fac["slipways_override"])
	return int((cfg["shipyard_tiers"][fac["tier"]] as Dictionary)["slipways"])


## 自 M3A SettlementReport 彙總當日步驟 6 城市倉庫新產出（供步驟 9.5 排除當日新產，不與施工／民用搶料）。
static func extract_today_new_output_from_settlement(
		settlement_report: Dictionary,
		city_wh_owner_id: String,
		city_id: String) -> Dictionary:
	var out: Dictionary = {}
	var target_type: String = Warehouse.OWNER_TYPE_VALUES[Warehouse.OwnerType.CITY]
	for inv_rec in settlement_report.get("inventory_conservation", []):
		var wid: Array = inv_rec["warehouse_id"]
		if wid[0] == target_type and wid[1] == city_id and wid[2] == city_wh_owner_id:
			var new_raw: int = int(inv_rec.get("new_output", inv_rec.get("new_output_raw", 0)))
			if new_raw > 0:
				var gid: String = inv_rec["good_id"]
				out[gid] = int(out.get(gid, 0)) + new_raw
	return out


static func order_remaining_material_raw(order: Dictionary, good_id: String) -> int:
	var req: int = int((order["physical_required_raw"] as Dictionary).get(good_id, 0))
	var recv: int = int((order["physical_received_raw"] as Dictionary).get(good_id, 0))
	return maxi(0, req - recv)


static func order_is_physical_complete(order: Dictionary) -> bool:
	var req_map: Dictionary = order["physical_required_raw"]
	var recv_map: Dictionary = order["physical_received_raw"]
	for gid in req_map:
		if int(recv_map.get(gid, 0)) < int(req_map[gid]):
			return false
	return true


# ================================================================ ShipbuildingManager 狀態

var _config: Dictionary = {}
var _facilities: Dictionary = {}
var _ship_types: Dictionary = {}
var _build_materials: Dictionary = {}
var _active_goods: Dictionary = {}
var _base_prices: Dictionary = {}
var _money_scale: int = 0
var _qty_scale: int = 0
var _hull_scale: int = 0

var _orders: Dictionary = {}
var _orders_by_port: Dictionary = {}
var _pending_order_ids: Array = []
var _next_order_seq: int = FIRST_SEQ
var _next_slipway_seq: int = FIRST_SEQ
var _telemetry: Dictionary = {}


static func _new_telemetry() -> Dictionary:
	return {
		"stage0_seek_days": [],
		"stage1_gather_days": [],
		"stage2_slipway_wait_days": [],
		"stage3_build_days": [],
		"stage4_pickup_days": [],
		"orders_placed_by_port": {},
		"orders_completed_by_port": {},
		"orders_claimed_by_port": {},
		"orders_cancelled_by_port": {},
		"slot_full_rejections_by_port": {},
		"slipway_occupied_days_by_port": {},
		"slipway_capacity_days_by_port": {},
		"revenue_by_port_raw": {},
		"cogs_by_port_raw": {},
		"ordnance_cost_by_port_raw": {},
		"refunds_by_port_raw": {},
		"direct_buy_by_port_good_raw": {},
		"buy_order_by_port_good_raw": {},
		"orders_placed_by_tier": {},
		"orders_completed_by_tier": {},
		"orders_claimed_by_tier": {},
		"orders_cancelled_by_tier": {},
		"slot_full_rejections_by_tier": {},
		"slipway_occupied_days_by_tier": {},
		"slipway_capacity_days_by_tier": {},
		"revenue_by_tier_raw": {},
		"cogs_by_tier_raw": {},
		"ordnance_cost_by_tier_raw": {},
		"refunds_by_tier_raw": {},
		"direct_buy_by_tier_raw": {},
		"buy_order_by_tier_raw": {},
		"demanded_by_good_raw": {},
		"direct_buy_by_good_raw": {},
		"buy_order_by_good_raw": {},
		"last_arrival_bottleneck_by_good": {},
		"gather_days_by_good": {},
		"overdue_pickup_redirects": 0,
		"seek_order_redirects": 0,
		"illegal_shipbuilding_violation_count": 0,
		"escalated_orders_count": 0,
		"max_escalation_multiplier_reached": null,
		"total_prepaid_raw": 0,
		"total_refunded_raw": 0,
		"total_ordnance_outflow_raw": 0,
		"total_direct_buy_outflow_raw": 0,
		"total_buy_order_outflow_raw": 0,
		"total_margin_split_outflow_raw": 0,
		"dockyard_wallet_expected_net_raw": 0,
	}


static func _inc_int(mp: Dictionary, key: String, delta: int = 1) -> void:
	mp[key] = int(mp.get(key, 0)) + delta


static func create(
		p_config: Dictionary,
		p_facilities: Dictionary,
		p_ship_types: Dictionary,
		p_build_materials_by_ship_type: Dictionary,
		p_active_goods: Variant,
		p_base_prices: Dictionary,
		p_money_scale: Variant,
		p_qty_scale: Variant,
		p_hull_scale: Variant) -> Variant:
	Int128Math.clear_error()
	if p_facilities.is_empty() or p_ship_types.is_empty():
		Int128Math._fail(ERR_VALUE)
		return null
	if typeof(p_money_scale) != TYPE_INT or typeof(p_qty_scale) != TYPE_INT or typeof(p_hull_scale) != TYPE_INT:
		Int128Math._fail(ERR_TYPE)
		return null
	if int(p_money_scale) < MIN_SCALE or int(p_qty_scale) < MIN_SCALE or int(p_hull_scale) < MIN_SCALE:
		Int128Math._fail(ERR_VALUE)
		return null

	var mgr = new()
	mgr._config = p_config.duplicate(true)
	mgr._money_scale = int(p_money_scale)
	mgr._qty_scale = int(p_qty_scale)
	mgr._hull_scale = int(p_hull_scale)

	var f_keys: Array = p_facilities.keys()
	f_keys.sort()
	for pid in f_keys:
		mgr._facilities[String(pid)] = (p_facilities[pid] as Dictionary).duplicate(true)
		mgr._orders_by_port[String(pid)] = []

	var st_keys: Array = p_ship_types.keys()
	st_keys.sort()
	for stid in st_keys:
		var st_s: String = String(stid)
		mgr._ship_types[st_s] = (p_ship_types[stid] as Dictionary).duplicate(true)
		var raw_mats: Dictionary = p_build_materials_by_ship_type.get(st_s, {})
		var clean_mats: Dictionary = {}
		var g_keys: Array = raw_mats.keys()
		g_keys.sort()
		for gid in g_keys:
			var qf: Array = _to_big_frac(raw_mats[gid])
			if qf.is_empty():
				return null
			if BigFrac.sign_of(qf) > 0:
				clean_mats[String(gid)] = qf
		mgr._build_materials[st_s] = clean_mats

	if p_active_goods is Dictionary:
		for ag in p_active_goods:
			if p_active_goods[ag]:
				mgr._active_goods[String(ag)] = true
	elif p_active_goods is Array or p_active_goods is PackedStringArray:
		for ag2 in p_active_goods:
			mgr._active_goods[String(ag2)] = true
	else:
		Int128Math._fail(ERR_TYPE)
		return null

	for bp_k in p_base_prices:
		var bp_bf: Array = _to_big_frac(p_base_prices[bp_k])
		if bp_bf.is_empty():
			return null
		mgr._base_prices[String(bp_k)] = bp_bf

	mgr._telemetry = _new_telemetry()
	return mgr


func config() -> Dictionary:
	return _config


func enabled() -> bool:
	return _config["enabled"]


func telemetry() -> Dictionary:
	return _telemetry


func ship_types() -> Dictionary:
	return _ship_types


func active_goods() -> Dictionary:
	return _active_goods


func physical_material_good_ids() -> PackedStringArray:
	var goods: Dictionary = {}
	for stid in _ship_types:
		var st: Dictionary = _ship_types[stid]
		if not st["buildable"]:
			continue
		var mats: Dictionary = _build_materials.get(stid, {})
		for gid in mats:
			if _active_goods.has(gid):
				goods[gid] = true
	var arr: Array = goods.keys()
	arr.sort()
	return PackedStringArray(arr)


func list_port_ids() -> PackedStringArray:
	var arr: Array = _facilities.keys()
	arr.sort()
	return PackedStringArray(arr)


func facility_of(port_id: String) -> Dictionary:
	if not _facilities.has(port_id):
		Int128Math._fail(ERR_KEY)
		return {}
	return _facilities[port_id]


func has_pending_orders() -> bool:
	return not _pending_order_ids.is_empty()


## 運行期升級港口造船廠等級（僅允許往更高等級升級；L4C 嚴禁由城市 AI 自動呼叫）。
func upgrade_tier(port_id: String, new_tier: String) -> String:
	Int128Math.clear_error()
	var fac: Dictionary = facility_of(port_id)
	if fac.is_empty():
		return ""
	if TIER_VALUES.find(new_tier) < 0:
		Int128Math._fail(ERR_VALUE)
		return ""
	if int(TIER_RANKS[new_tier]) < int(TIER_RANKS[fac["tier"]]):
		Int128Math._fail(ERR_VALUE)
		return ""
	fac["tier"] = new_tier
	return new_tier


## 動態檢核港口與船型之可建性、吃水深度限制與地域產地約束。
func check_eligibility(port_id: String, ship_type_id: String, harbor_depth: String) -> Dictionary:
	Int128Math.clear_error()
	var fac: Dictionary = facility_of(port_id)
	if fac.is_empty():
		return _fail_state()
	if not _ship_types.has(ship_type_id):
		return {"ok": true, "eligible": false, "reason": REASON_UNKNOWN_SHIP_TYPE}
	var st: Dictionary = _ship_types[ship_type_id]
	if not st["buildable"] or int(st["build_days"]) < MIN_DAYS:
		return {"ok": true, "eligible": false, "reason": REASON_NOT_BUILDABLE}
	if st["draft_class"] == Fleet.DRAFT_DEEP and harbor_depth == HarborLighterage.DEPTH_SHALLOW:
		return {"ok": true, "eligible": false, "reason": REASON_SHALLOW_FORBIDS_DEEP}
	var is_trade: bool = Fleet.AI_MERCHANT_SHIP_ROLES.find(st["ship_role"]) >= 0
	var reg_set: Dictionary = fac["shipyard_regions_set"]
	var orig_reg: String = st["origin_region"]
	if not is_trade and _config["enforce_warship_origin_region"]:
		if orig_reg.is_empty() or not reg_set.has(orig_reg):
			return {"ok": true, "eligible": false, "reason": REASON_WARSHIP_REGION}
	if is_trade and _config["enforce_trade_ship_origin_region"]:
		if orig_reg.is_empty() or not reg_set.has(orig_reg):
			return {"ok": true, "eligible": false, "reason": REASON_TRADE_REGION}
	return {"ok": true, "eligible": true, "reason": null}


func get_order(order_id: String) -> Dictionary:
	if not _orders.has(order_id):
		Int128Math._fail(ERR_KEY)
		return {}
	return _orders[order_id]


static func _order_seq_less(a: Dictionary, b: Dictionary) -> bool:
	if a["created_seq"] != b["created_seq"]:
		return int(a["created_seq"]) < int(b["created_seq"])
	return String(a["order_id"]) < String(b["order_id"])


func list_orders(
		port_id: Variant = null,
		buyer_account: Variant = null,
		target_fleet_id: Variant = null,
		status: Variant = null) -> Array:
	var ids: Array
	if port_id != null:
		ids = _orders_by_port.get(String(port_id), [])
	else:
		ids = _orders.keys()
		ids.sort()
	var matched: Array = []
	for oid in ids:
		var o: Dictionary = _orders[oid]
		if buyer_account != null and not _acct_eq(o["buyer_account"], buyer_account as Array):
			continue
		if target_fleet_id != null and o["target_fleet_id"] != target_fleet_id:
			continue
		if status != null and o["status"] != status:
			continue
		matched.append(o)
	matched.sort_custom(_order_seq_less)
	return matched


func active_slot_count(port_id: String) -> int:
	var fac: Dictionary = facility_of(port_id)
	if fac.is_empty():
		return -1
	var cnt: int = 0
	for oid in _orders_by_port[port_id]:
		if ACTIVE_SLOT_STATUSES.find((_orders[oid] as Dictionary)["status"]) >= 0:
			cnt += 1
	return cnt


func active_order_count_for_port(port_id: String) -> int:
	return active_slot_count(port_id)


func building_count(port_id: String) -> int:
	var fac: Dictionary = facility_of(port_id)
	if fac.is_empty():
		return -1
	var cnt: int = 0
	for oid in _orders_by_port[port_id]:
		if (_orders[oid] as Dictionary)["status"] == STATUS_BUILDING:
			cnt += 1
	return cnt


func has_free_order_slot(port_id: String) -> bool:
	var fac: Dictionary = facility_of(port_id)
	if fac.is_empty():
		return false
	return active_slot_count(port_id) < facility_max_active_orders(fac, _config)


func open_orders_for_owner_count(owner_account: Array) -> int:
	var cnt: int = 0
	for oid in _orders:
		var o: Dictionary = _orders[oid]
		if _acct_eq(o["buyer_account"], owner_account) and OPEN_ORDER_STATUSES.find(o["status"]) >= 0:
			cnt += 1
	return cnt


func open_orders_for_fleet_count(fleet_id: String) -> int:
	var cnt: int = 0
	for oid in _orders:
		var o: Dictionary = _orders[oid]
		if o["target_fleet_id"] == fleet_id and OPEN_ORDER_STATUSES.find(o["status"]) >= 0:
			cnt += 1
	return cnt


func ready_orders_for_fleet(fleet_id: String) -> Array:
	var ready: Array = []
	for oid in _orders:
		var o: Dictionary = _orders[oid]
		if o["target_fleet_id"] == fleet_id and o["status"] == STATUS_READY_FOR_PICKUP:
			ready.append(o)
	ready.sort_custom(_order_seq_less)
	return ready


## 彙整指定玩家於本港 PENDING（排隊中）與 GATHERING_MATERIALS（籌料中）造船單之淨缺料量。
## 若傳入 local_warehouse_stock_raw（Dictionary），則扣除本地商棧現有庫存後回傳尚缺量（>= 0）。
func compute_player_material_shortfalls(
		port_id: String,
		buyer_account: Variant,
		local_warehouse_stock_raw: Variant = null) -> Dictionary:
	var totals: Dictionary = {}
	for sb_status in [STATUS_PENDING, STATUS_GATHERING_MATERIALS]:
		var orders: Array = list_orders(port_id, buyer_account, null, sb_status)
		for ord_v in orders:
			var ord: Dictionary = ord_v as Dictionary
			var phys_req: Dictionary = ord.get("physical_required_raw", {}) as Dictionary
			var phys_recv: Dictionary = ord.get("physical_received_raw", {}) as Dictionary
			for gid_v in phys_req:
				var gid: String = String(gid_v)
				var rem_raw: int = maxi(0, int(phys_req[gid_v]) - int(phys_recv.get(gid_v, 0)))
				if rem_raw > 0:
					totals[gid] = int(totals.get(gid, 0)) + rem_raw
	var keys: Array = totals.keys()
	keys.sort()
	var out: Dictionary = {}
	var has_wh: bool = local_warehouse_stock_raw is Dictionary
	var wh_map: Dictionary = (local_warehouse_stock_raw as Dictionary) if has_wh else {}
	for gid_v in keys:
		var gid: String = String(gid_v)
		if has_wh:
			var have_raw: int = maxi(0, int(wh_map.get(gid, 0)))
			var short_raw: int = maxi(0, int(totals[gid]) - have_raw)
			if short_raw > 0:
				out[gid] = short_raw
		else:
			out[gid] = int(totals[gid])
	return out


func inspect_shipyard(port_id: String, harbor_depth: String) -> Dictionary:
	Int128Math.clear_error()
	var fac: Dictionary = facility_of(port_id)
	if fac.is_empty():
		return {}
	var max_slots: int = facility_max_active_orders(fac, _config)
	var active_cnt: int = active_slot_count(port_id)
	var bld_cnt: int = building_count(port_id)
	var wait_cnt: int = 0
	var ready_cnt: int = 0
	for oid in _orders_by_port[port_id]:
		var st: String = (_orders[oid] as Dictionary)["status"]
		if st == STATUS_WAITING_SLIPWAY:
			wait_cnt += 1
		elif st == STATUS_READY_FOR_PICKUP:
			ready_cnt += 1
	var buildable_ids: Array = []
	var st_keys: Array = _ship_types.keys()
	st_keys.sort()
	for stid in st_keys:
		var elig: Dictionary = check_eligibility(port_id, stid, harbor_depth)
		if elig.get("eligible", false):
			buildable_ids.append(stid)
	return {
		"port_id": port_id,
		"tier": fac["tier"],
		"harbor_depth": harbor_depth,
		"shipyard_regions": fac["shipyard_regions"],
		"max_active_orders": max_slots,
		"active_order_count": active_cnt,
		"free_order_slots": maxi(0, max_slots - active_cnt),
		"slipways": facility_slipways(fac, _config),
		"building_count": bld_cnt,
		"waiting_slipway_count": wait_cnt,
		"ready_for_pickup_count": ready_cnt,
		"price_multiplier": fac["price_multiplier"],
		"speed_multiplier": fac["speed_multiplier"],
		"buildable_ship_type_ids": PackedStringArray(buildable_ids),
	}


## 依船型、船廠費率、商首現金費折扣與 active_goods 動態試算報價、工期與兩類材料清單；失敗回傳空字典並設錯誤。
func quote_order(
		port_id: String,
		ship_type_id: String,
		harbor_depth: String,
		is_governor_priority: bool = false,
		cash_fee_multiplier: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	var fac: Dictionary = facility_of(port_id)
	if fac.is_empty():
		return {}
	if not _ship_types.has(ship_type_id):
		Int128Math._fail(ERR_KEY)
		return {}
	var mult_bf: Array = BigFrac.one()
	if cash_fee_multiplier != null:
		mult_bf = BigFrac.from_variant(cash_fee_multiplier)
		if mult_bf.is_empty() or not BigFrac.is_valid(mult_bf) or BigFrac.sign_of(mult_bf) < 0:
			Int128Math._fail(ERR_VALUE)
			return {}
	var st: Dictionary = _ship_types[ship_type_id]
	var elig: Dictionary = check_eligibility(port_id, ship_type_id, harbor_depth)
	if not elig.get("ok", false):
		return {}

	var eff_ref_bf: Array = BigFrac.from_int_frac(st["effective_reference_price"])
	var price_bf: Array = BigFrac.mul(eff_ref_bf, fac["price_multiplier"])
	if cash_fee_multiplier != null:
		price_bf = BigFrac.mul(price_bf, mult_bf)
	var prepaid_raw: int = Pricing.big_frac_to_money_raw(
		price_bf,
		_money_scale,
		FixedPoint.MoneyRounding.CITY_RECEIVES)
	if Int128Math.last_error != "":
		return {}

	var _unused_gov_prio: bool = is_governor_priority
	var eff_days: int = 0
	if int(st["build_days"]) >= MIN_DAYS:
		eff_days = maxi(MIN_DAYS, BigFrac.ceil_int(BigFrac.div(BigFrac.from_int(st["build_days"]), fac["speed_multiplier"])))
	if Int128Math.last_error != "":
		return {}

	var raw_mats: Dictionary = _build_materials.get(ship_type_id, {})
	var g_keys: Array = raw_mats.keys()
	g_keys.sort()
	var phys_list: Array = []
	var unact_list: Array = []
	var ordnance_raw: int = 0
	var qty_scale_bf: Array = BigFrac.from_int(_qty_scale)

	for gid in g_keys:
		var qty_frac: Array = raw_mats[gid]
		if _active_goods.has(gid):
			var q_raw: int = BigFrac.ceil_int(BigFrac.mul(qty_frac, qty_scale_bf))
			if Int128Math.last_error != "":
				return {}
			if q_raw > 0:
				phys_list.append([gid, q_raw])
		else:
			unact_list.append([gid, qty_frac])
			if not _base_prices.has(gid):
				Int128Math._fail(ERR_KEY)
				return {}
			var bp: Array = _base_prices[gid]
			var item_raw: int = Pricing.big_frac_to_money_raw(
				BigFrac.mul(BigFrac.mul(qty_frac, bp), _config["unactivated_material_cost_multiplier"]),
				_money_scale,
				FixedPoint.MoneyRounding.CITY_RECEIVES)
			if Int128Math.last_error != "":
				return {}
			ordnance_raw += item_raw

	return {
		"port_id": port_id,
		"ship_type_id": ship_type_id,
		"eligible": elig["eligible"],
		"rejection_reason": elig["reason"],
		"prepaid_price_raw": prepaid_raw,
		"total_build_days": eff_days,
		"physical_materials": phys_list,
		"unactivated_materials": unact_list,
		"estimated_ordnance_outsource_cost_raw": ordnance_raw,
	}


func _resolve_harbor_depth(world_ctx: Dictionary, port_id: String) -> String:
	var hlm: Variant = world_ctx.get("harbor_lighterage_manager", null)
	if hlm != null:
		return (hlm as HarborLighterage).harbor_depth_of(port_id)
	var depths: Variant = world_ctx.get("harbor_depths", null)
	if depths is Dictionary and (depths as Dictionary).has(port_id):
		return String((depths as Dictionary)[port_id])
	return HarborLighterage.DEPTH_DEEP


func _find_ledger_idx(ledger: Ledger, acct_ref: Array) -> int:
	if _acct_eq(acct_ref, [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.MARS_POOL], Ledger.MARS_POOL_ENTITY_ID]):
		return Ledger.MARS_POOL_INDEX
	var t_int: int = Ledger.ACCOUNT_TYPE_VALUES.find(acct_ref[ACCT_TYPE_POS])
	if t_int < 0:
		return -1
	return ledger.find_account(t_int, acct_ref[ACCT_ENTITY_POS])


# ================================================================ 下單（PENDING）

## 向指定港口造船廠預付全額訂金並立項為 PENDING（保護同 tick 暫停手滑無損退單）。
func place_order(
		world_ctx: Dictionary,
		port_id: String,
		buyer_account: Variant,
		ship_type_id: String,
		target_fleet_id: Variant = null,
		approved_day: Variant = null,
		enforce_concurrent_limits: bool = false,
		max_ships_per_fleet: Variant = null,
		is_governor_priority: bool = false,
		cash_fee_multiplier: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	if not _config["enabled"]:
		return _fail_dict(ERR_RUNTIME)
	if not _acct_ref_valid(buyer_account):
		return _fail_dict(ERR_TYPE)
	var buyer: Array = _copy_acct_ref(buyer_account as Array)
	if BUYER_ACCOUNT_TYPES.find(buyer[ACCT_TYPE_POS]) < 0:
		return _fail_dict(ERR_VALUE)

	var fac: Dictionary = facility_of(port_id)
	if fac.is_empty():
		return _fail_state()
	var harbor_depth: String = _resolve_harbor_depth(world_ctx, port_id)
	var quote: Dictionary = quote_order(port_id, ship_type_id, harbor_depth, is_governor_priority, cash_fee_multiplier)
	if quote.is_empty():
		return _fail_state()
	if not quote["eligible"]:
		return _fail_dict(ERR_ELIGIBILITY)
	var pg_v: Variant = world_ctx.get("polity_governance", null)
	if pg_v != null and bool((pg_v as Object).call("enabled")):
		var st_spec: Dictionary = _ship_types[ship_type_id]
		var st_role: String = String(st_spec.get("ship_role", ""))
		if st_role != Fleet.ROLE_TRADE and st_role != Fleet.ROLE_ARMED_TRADE:
			var pg_res: Dictionary = (pg_v as Object).call("can_commission_warship", port_id, buyer)
			if not bool(pg_res.get("ok", false)):
				return _fail_dict(ERR_ELIGIBILITY)

	var tier_key: String = fac["tier"]
	var max_slots: int = facility_max_active_orders(fac, _config)
	if active_slot_count(port_id) >= max_slots:
		_inc_int(_telemetry["slot_full_rejections_by_port"], port_id, 1)
		_inc_int(_telemetry["slot_full_rejections_by_tier"], tier_key, 1)
		return _fail_dict(ERR_CAPACITY_FULL)

	var fleet_reg: Fleet.FleetRegistry = world_ctx["fleet_registry"]
	if target_fleet_id != null:
		var tfid: String = String(target_fleet_id)
		var fl: Fleet.FleetInstance = fleet_reg.get_fleet(tfid)
		if fl == null:
			return _fail_state()
		if not _acct_eq(fl.owner_account_ref, buyer):
			return _fail_dict(ERR_OWNERSHIP)
		if max_ships_per_fleet != null and fl.ships.size() + open_orders_for_fleet_count(tfid) >= int(max_ships_per_fleet):
			return _fail_dict(ERR_VALUE)

	if enforce_concurrent_limits:
		if open_orders_for_owner_count(buyer) >= int(_config["max_concurrent_orders_per_trader"]):
			return _fail_dict(ERR_VALUE)
		if target_fleet_id != null and open_orders_for_fleet_count(String(target_fleet_id)) >= int(_config["max_concurrent_orders_per_fleet"]):
			return _fail_dict(ERR_VALUE)

	var round_idx: int = int(world_ctx["active_round_index"])
	var current_tick: int = int(world_ctx["current_tick"])
	var ledger: Ledger = world_ctx["ledger"]

	var seq: int = _next_order_seq
	var order_id: String = "%s%s_%s" % [ORDER_ID_PREFIX, port_id, str(seq).pad_zeros(ORDER_ID_PAD_WIDTH)]
	while _orders.has(order_id):
		seq += 1
		order_id = "%s%s_%s" % [ORDER_ID_PREFIX, port_id, str(seq).pad_zeros(ORDER_ID_PAD_WIDTH)]

	var prepaid_raw: int = int(quote["prepaid_price_raw"])
	if prepaid_raw > 0:
		var buyer_idx: int = _find_ledger_idx(ledger, buyer)
		var fac_owner_idx: int = _find_ledger_idx(ledger, fac["owner_account"])
		if buyer_idx < 0 or fac_owner_idx < 0:
			return _fail_dict(ERR_KEY)
		var tid: int = ledger.transfer(
			round_idx,
			Ledger.make_spec(
				Ledger.MoneyFlowCategory.SHIP_PURCHASE,
				buyer_idx,
				fac_owner_idx,
				prepaid_raw,
				Ledger.ExpenseNature.ACTIVE,
				"%s%s%s%s" % [MEMO_ORDER, order_id, MEMO_SEP, ship_type_id]
			)
		)
		if tid < 0:
			return _fail_state()
		if not ledger.assert_conservation():
			return _fail_state()

	_next_order_seq = seq + 1
	var phys_req: Dictionary = {}
	var phys_recv: Dictionary = {}
	var phys_direct: Dictionary = {}
	var phys_bo: Dictionary = {}
	for pair in quote["physical_materials"]:
		var gid: String = pair[0]
		phys_req[gid] = int(pair[1])
		phys_recv[gid] = 0
		phys_direct[gid] = 0
		phys_bo[gid] = 0

	var order: Dictionary = {
		"order_id": order_id,
		"port_id": port_id,
		"buyer_account": buyer,
		"target_fleet_id": target_fleet_id,
		"capex_bucket_fleet_id": target_fleet_id,
		"ship_type_id": ship_type_id,
		"status": STATUS_PENDING,
		"prepaid_price_raw": prepaid_raw,
		"spent_material_cost_raw": 0,
		"ordnance_outsourcing_cost_raw": 0,
		"total_build_days": int(quote["total_build_days"]),
		"remaining_build_days": int(quote["total_build_days"]),
		"created_day": round_idx,
		"created_tick": current_tick,
		"created_seq": seq,
		"approved_day": approved_day,
		"activated_day": null,
		"materials_ready_day": null,
		"started_building_day": null,
		"ready_day": null,
		"ready_tick": null,
		"claimed_day": null,
		"cancelled_day": null,
		"physical_required_raw": phys_req,
		"physical_received_raw": phys_recv,
		"physical_direct_buy_raw": phys_direct,
		"physical_buy_order_raw": phys_bo,
		"material_completed_day": {},
		"last_arrival_good_id": null,
		"unactivated_materials": quote["unactivated_materials"],
		"buy_order_ids_by_good": {},
		"is_governor_priority": is_governor_priority,
		"has_escalated_buy_order": false,
		"ready_for_slipway_seq": null,
		"claimed_ship_id": null,
		"claimed_fleet_id": null,
	}
	_orders[order_id] = order
	(_orders_by_port[port_id] as Array).append(order_id)
	_pending_order_ids.append(order_id)

	_inc_int(_telemetry["orders_placed_by_port"], port_id, 1)
	_inc_int(_telemetry["orders_placed_by_tier"], tier_key, 1)
	_telemetry["total_prepaid_raw"] = int(_telemetry["total_prepaid_raw"]) + prepaid_raw
	_inc_int(_telemetry["revenue_by_port_raw"], port_id, prepaid_raw)
	_inc_int(_telemetry["revenue_by_tier_raw"], tier_key, prepaid_raw)
	if fac["owner_account"][ACCT_TYPE_POS] == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.DOCKYARD]:
		_telemetry["dockyard_wallet_expected_net_raw"] = int(_telemetry["dockyard_wallet_expected_net_raw"]) + prepaid_raw
	for gid in phys_req:
		_inc_int(_telemetry["demanded_by_good_raw"], gid, int(phys_req[gid]))
	if approved_day != null:
		(_telemetry["stage0_seek_days"] as Array).append(maxi(0, round_idx - int(approved_day)))

	var ev_pre: Dictionary = {
		"kind": EVENT_SHIPBUILDING_PREPAYMENT,
		"buyer_account": _copy_acct_ref(buyer),
		"target_fleet_id": target_fleet_id,
		"dockyard_account": _copy_acct_ref(fac["owner_account"]),
		"amount_raw": prepaid_raw,
	}
	if audit_fields_enabled:
		ev_pre["order_id"] = order_id
		ev_pre["port_id"] = port_id
		ev_pre["ship_type_id"] = ship_type_id
	var events: Array = [ev_pre]
	return {"ok": true, "order": order, "accounting_events": events}


# ================================================================ 籌料、上船台與步驟 9.5

func _has_gathering_city_construction(port_ctx: Dictionary, good_id: String) -> bool:
	var cb: Variant = port_ctx.get("has_gathering_city_construction_for_good", Callable())
	if cb is Callable and (cb as Callable).is_valid():
		return bool((cb as Callable).call(good_id))
	var cm: Variant = port_ctx.get("construction_manager", null)
	if cm != null:
		return cm.has_gathering_city_construction_for_good(good_id)
	return false


func _source_city_surplus_for_order(
		order: Dictionary,
		port_ctx: Dictionary,
		round_index: int,
		today_new_output_raw: Dictionary,
		post_missing_buy_orders: bool,
		consumed_by_port: Dictionary,
		consumed_delta: Dictionary,
		events: Array) -> bool:
	var port_id: String = order["port_id"]
	var fac: Dictionary = facility_of(port_id)
	var tier_key: String = fac["tier"]
	var safety_days: Array = _config["city_safety_reserve_days"]
	var mkt: Market = port_ctx["market"]
	var city_wh: Warehouse = port_ctx.get("city_warehouse", mkt.city_warehouse)
	var bo_book: BuyOrders = port_ctx["buy_order_book"]
	var daily_cons: Dictionary = mkt.daily_consumption
	var fac_owner_idx: int = _find_ledger_idx(mkt.ledger, fac["owner_account"])
	var qty_scale_bf: Array = BigFrac.from_int(_qty_scale)

	var req_goods: Array = (order["physical_required_raw"] as Dictionary).keys()
	req_goods.sort()
	for gid in req_goods:
		var rem_raw: int = order_remaining_material_raw(order, gid)
		if rem_raw <= 0:
			continue

		if not _has_gathering_city_construction(port_ctx, gid):
			var new_out_raw: int = int(today_new_output_raw.get(gid, 0))
			var stock_raw: int = city_wh.quantity_of(gid)
			var eligible_stock_raw: int = maxi(0, stock_raw - new_out_raw)
			var reserve_raw: int = 0
			if BigFrac.sign_of(safety_days) > 0 and daily_cons.has(gid):
				var dr_bf: Array = _to_big_frac(daily_cons[gid])
				if not dr_bf.is_empty() and BigFrac.sign_of(dr_bf) > 0:
					reserve_raw = BigFrac.ceil_int(BigFrac.mul(BigFrac.mul(dr_bf, safety_days), qty_scale_bf))
			var surplus_raw: int = maxi(0, eligible_stock_raw - reserve_raw)
			var pull_raw: int = mini(rem_raw, surplus_raw)
			if pull_raw > 0:
				var rcpt: Dictionary = mkt.execute_shipyard_direct_buy(
					round_index,
					fac_owner_idx,
					gid,
					pull_raw,
					"%s%s%s%s" % [MEMO_DIRECT, order["order_id"], MEMO_SEP, gid]
				)
				if rcpt.is_empty():
					return false
				events.append_array(rcpt["accounting_events"])

				if not consumed_by_port.has(port_id):
					consumed_by_port[port_id] = {}
				_inc_int(consumed_by_port[port_id], gid, pull_raw)
				_inc_int(consumed_delta, gid, pull_raw)

				var paid_raw: int = int((rcpt["quote"] as Dictionary)["trade_amount_raw"])
				_inc_int(order["physical_received_raw"], gid, pull_raw)
				_inc_int(order["physical_direct_buy_raw"], gid, pull_raw)
				order["spent_material_cost_raw"] = int(order["spent_material_cost_raw"]) + paid_raw

				_inc_int(_telemetry["direct_buy_by_good_raw"], gid, pull_raw)
				_inc_int(_telemetry["direct_buy_by_port_good_raw"], port_good_key(port_id, gid), pull_raw)
				_inc_int(_telemetry["direct_buy_by_tier_raw"], tier_key, pull_raw)
				_telemetry["total_direct_buy_outflow_raw"] = int(_telemetry["total_direct_buy_outflow_raw"]) + paid_raw
				_inc_int(_telemetry["cogs_by_port_raw"], port_id, paid_raw)
				_inc_int(_telemetry["cogs_by_tier_raw"], tier_key, paid_raw)
				if fac["owner_account"][ACCT_TYPE_POS] == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.DOCKYARD]:
					_telemetry["dockyard_wallet_expected_net_raw"] = int(_telemetry["dockyard_wallet_expected_net_raw"]) - paid_raw

				var bo_map: Dictionary = order["buy_order_ids_by_good"]
				if bo_map.has(gid):
					var existing_bo: String = String(bo_map[gid])
					if bo_book.has_order(existing_bo):
						var red_res: Dictionary = bo_book.reduce_order(existing_bo, pull_raw)
						if not red_res.get("ok", false):
							return false
						if red_res["order"] == null:
							bo_map.erase(gid)

				if order_remaining_material_raw(order, gid) == 0:
					(order["material_completed_day"] as Dictionary)[gid] = round_index
					order["last_arrival_good_id"] = gid
					var start_d: int = int(order["activated_day"]) if order["activated_day"] != null else int(order["created_day"])
					var gd_map: Dictionary = _telemetry["gather_days_by_good"]
					if not gd_map.has(gid):
						gd_map[gid] = []
					(gd_map[gid] as Array).append(maxi(0, round_index - start_d))

		var still_rem: int = order_remaining_material_raw(order, gid)
		var bo_map2: Dictionary = order["buy_order_ids_by_good"]
		if post_missing_buy_orders and still_rem > 0 and not bo_map2.has(gid):
			var base_px: Array = _base_prices[gid]
			var max_px: Array = BigFrac.mul(base_px, _config["buy_order_price_multiplier"])
			var max_dyn_raw: int = Pricing.big_frac_to_money_raw(
				BigFrac.mul(base_px, _config["buy_order_max_price_multiplier"]),
				_money_scale,
				FixedPoint.MoneyRounding.CITY_RECEIVES
			)
			var max_dyn_px: Array = BigFrac.make_ints(max_dyn_raw, _money_scale)
			var pmodel_v: Variant = mkt.price_model
			if pmodel_v != null and (pmodel_v as Object).has_method("price_ceiling_big"):
				var ceil_px: Array = (pmodel_v as Object).call("price_ceiling_big", gid)
				if not ceil_px.is_empty() and BigFrac.cmp(max_dyn_px, ceil_px) > 0:
					max_dyn_px = ceil_px
			var bo: Dictionary = bo_book.create_order(
				fac["owner_account"],
				BuyOrders.PURPOSE_SHIPBUILDING,
				order["order_id"],
				gid,
				still_rem,
				max_px,
				_config["buy_order_priority_rank"],
				round_index,
				null,
				null,
				_config["buy_order_market_premium_multiplier"],
				null,
				null,
				null,
				max_dyn_px
			)
			if bo.is_empty():
				return false
			bo_map2[gid] = bo["order_id"]

	return order_is_physical_complete(order)


func _complete_material_gathering(order: Dictionary, current_day: int) -> void:
	order["status"] = STATUS_WAITING_SLIPWAY
	order["materials_ready_day"] = current_day
	var seq: int = _next_slipway_seq
	_next_slipway_seq = seq + 1
	order["ready_for_slipway_seq"] = seq
	var start_d: int = int(order["activated_day"]) if order["activated_day"] != null else int(order["created_day"])
	(_telemetry["stage1_gather_days"] as Array).append(maxi(0, current_day - start_d))
	if order["last_arrival_good_id"] != null:
		_inc_int(_telemetry["last_arrival_bottleneck_by_good"], String(order["last_arrival_good_id"]), 1)


func _enter_building(order: Dictionary, world_ctx: Dictionary, current_day: int, events: Array) -> bool:
	var port_id: String = order["port_id"]
	var fac: Dictionary = facility_of(port_id)
	var tier_key: String = fac["tier"]
	var ledger: Ledger = world_ctx["ledger"]

	order["status"] = STATUS_BUILDING
	order["started_building_day"] = current_day
	var wait_start: int = int(order["materials_ready_day"]) if order["materials_ready_day"] != null else current_day
	(_telemetry["stage2_slipway_wait_days"] as Array).append(maxi(0, current_day - wait_start))

	var ordnance_raw: int = 0
	for pair in order["unactivated_materials"]:
		var gid: String = pair[0]
		if _active_goods.has(gid):
			continue
		var qty_frac: Array = pair[1]
		var bp: Array = _base_prices[gid]
		var item_raw: int = Pricing.big_frac_to_money_raw(
			BigFrac.mul(BigFrac.mul(qty_frac, bp), _config["unactivated_material_cost_multiplier"]),
			_money_scale,
			FixedPoint.MoneyRounding.CITY_RECEIVES)
		if Int128Math.last_error != "":
			return false
		ordnance_raw += item_raw

	if ordnance_raw > 0:
		var from_idx: int = _find_ledger_idx(ledger, fac["owner_account"])
		if from_idx < 0:
			Int128Math._fail(ERR_KEY)
			return false
		var tid: int = ledger.transfer(
			current_day,
			Ledger.make_spec(
				Ledger.MoneyFlowCategory.SHIP_PURCHASE,
				from_idx,
				Ledger.MARS_POOL_INDEX,
				ordnance_raw,
				Ledger.ExpenseNature.PASSIVE,
				"%s%s" % [MEMO_ORDNANCE, order["order_id"]]
			)
		)
		if tid < 0 or not ledger.assert_conservation():
			return false
		events.append({
			"kind": EVENT_SHIPBUILDING_ORDNANCE,
			"dockyard_account": _copy_acct_ref(fac["owner_account"]),
			"cost_raw": ordnance_raw,
		})
		order["ordnance_outsourcing_cost_raw"] = int(order["ordnance_outsourcing_cost_raw"]) + ordnance_raw
		_telemetry["total_ordnance_outflow_raw"] = int(_telemetry["total_ordnance_outflow_raw"]) + ordnance_raw
		_inc_int(_telemetry["ordnance_cost_by_port_raw"], port_id, ordnance_raw)
		_inc_int(_telemetry["ordnance_cost_by_tier_raw"], tier_key, ordnance_raw)
		_inc_int(_telemetry["cogs_by_port_raw"], port_id, ordnance_raw)
		_inc_int(_telemetry["cogs_by_tier_raw"], tier_key, ordnance_raw)
		if fac["owner_account"][ACCT_TYPE_POS] == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.DOCKYARD]:
			_telemetry["dockyard_wallet_expected_net_raw"] = int(_telemetry["dockyard_wallet_expected_net_raw"]) - ordnance_raw
	return true


static func _slipway_wait_less(a: Dictionary, b: Dictionary) -> bool:
	var pa: bool = bool(a.get("is_governor_priority", false))
	var pb: bool = bool(b.get("is_governor_priority", false))
	if pa != pb:
		return pa
	var sa: int = int(a["ready_for_slipway_seq"]) if a["ready_for_slipway_seq"] != null else int(a["created_seq"])
	var sb: int = int(b["ready_for_slipway_seq"]) if b["ready_for_slipway_seq"] != null else int(b["created_seq"])
	if sa != sb:
		return sa < sb
	return String(a["order_id"]) < String(b["order_id"])


func _promote_waiting_slipways(port_id: String, world_ctx: Dictionary, current_day: int, events: Array) -> Dictionary:
	var fac: Dictionary = facility_of(port_id)
	var max_slipways: int = facility_slipways(fac, _config)
	var occupied: int = building_count(port_id)
	if occupied >= max_slipways:
		return {"ok": true, "promoted": 0}
	var waiting: Array = []
	for oid in _orders_by_port[port_id]:
		var o: Dictionary = _orders[oid]
		if o["status"] == STATUS_WAITING_SLIPWAY:
			waiting.append(o)
	waiting.sort_custom(_slipway_wait_less)
	var promoted: int = 0
	for o in waiting:
		if occupied >= max_slipways:
			break
		if not _enter_building(o, world_ctx, current_day, events):
			return {"ok": false}
		occupied += 1
		promoted += 1
	return {"ok": true, "promoted": promoted}


func _finish_building_order(order: Dictionary, world_ctx: Dictionary, day_index: int, events: Array) -> bool:
	var port_id: String = order["port_id"]
	var fac: Dictionary = facility_of(port_id)
	var tier_key: String = fac["tier"]
	var ledger: Ledger = world_ctx["ledger"]
	var current_tick: int = int(world_ctx["current_tick"])

	order["status"] = STATUS_READY_FOR_PICKUP
	order["ready_day"] = day_index
	order["ready_tick"] = current_tick
	(_telemetry["stage3_build_days"] as Array).append(int(order["total_build_days"]))
	_inc_int(_telemetry["orders_completed_by_port"], port_id, 1)
	_inc_int(_telemetry["orders_completed_by_tier"], tier_key, 1)

	if BigFrac.cmp(fac["dockyard_share"], BigFrac.one()) < 0:
		var net_margin_raw: int = maxi(
			0,
			int(order["prepaid_price_raw"]) - int(order["spent_material_cost_raw"]) - int(order["ordnance_outsourcing_cost_raw"])
		)
		if net_margin_raw > 0:
			var mars_acct: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.MARS_POOL], Ledger.MARS_POOL_ENTITY_ID]
			var splits: Array = [
				[fac["city_treasury_account"], fac["city_share"]],
				[fac["gov_account"], fac["gov_share"]],
				[mars_acct, fac["mars_share"]],
			]
			var margin_bf: Array = BigFrac.from_int(net_margin_raw)
			var owner_acct: Array = fac["owner_account"]
			var owner_idx: int = _find_ledger_idx(ledger, owner_acct)
			if owner_idx < 0:
				Int128Math._fail(ERR_KEY)
				return false
			var dock_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.DOCKYARD]

			for sp in splits:
				var recipient: Array = sp[0]
				var share: Array = sp[1]
				if BigFrac.sign_of(share) <= 0 or _acct_eq(recipient, owner_acct):
					continue
				var part_bf: Array = BigFrac.mul(margin_bf, share)
				var part_raw: int = BigFrac.floor_int(part_bf) if BigFrac.sign_of(part_bf) > 0 else 0
				if Int128Math.last_error != "":
					return false
				if part_raw <= 0:
					continue
				var rec_idx: int = _find_ledger_idx(ledger, recipient)
				if rec_idx < 0:
					Int128Math._fail(ERR_KEY)
					return false
				var tid: int = ledger.transfer(
					day_index,
					Ledger.make_spec(
						Ledger.MoneyFlowCategory.SHIP_PURCHASE,
						owner_idx,
						rec_idx,
						part_raw,
						Ledger.ExpenseNature.PASSIVE,
						"%s%s" % [MEMO_SPLIT, order["order_id"]]
					)
				)
				if tid < 0:
					return false
				events.append({
					"kind": EVENT_SHIPBUILDING_MARGIN_SPLIT,
					"dockyard_account": _copy_acct_ref(owner_acct),
					"recipient_account": _copy_acct_ref(recipient),
					"amount_raw": part_raw,
				})
				_telemetry["total_margin_split_outflow_raw"] = int(_telemetry["total_margin_split_outflow_raw"]) + part_raw
				if owner_acct[ACCT_TYPE_POS] == dock_type:
					_telemetry["dockyard_wallet_expected_net_raw"] = int(_telemetry["dockyard_wallet_expected_net_raw"]) - part_raw
				if recipient[ACCT_TYPE_POS] == dock_type:
					_telemetry["dockyard_wallet_expected_net_raw"] = int(_telemetry["dockyard_wallet_expected_net_raw"]) + part_raw

			if not ledger.assert_conservation():
				return false
	return true


## 於 advance_tick() 開頭啟動前一刻下單之 PENDING 造船單（保護同 tick 暫停手滑無損退單）。
func activate_pending_orders(world_ctx: Dictionary, current_day: int, _current_tick: int = 0) -> Dictionary:
	Int128Math.clear_error()
	if not _config["enabled"] or _pending_order_ids.is_empty():
		return {
			"ok": true,
			"activated_order_ids": [],
			"shipbuilding_consumed_by_port": {},
			"shipbuilding_consumed_delta": {},
			"accounting_events": [],
		}

	var pending_ids: Array = _pending_order_ids.duplicate()
	pending_ids.sort_custom(func(a: String, b: String) -> bool:
		return _order_seq_less(_orders[a], _orders[b]))
	_pending_order_ids.clear()

	var cities: Dictionary = world_ctx["cities"]
	var activated: Array = []
	var ports_ready: Dictionary = {}
	var consumed_by_port: Dictionary = {}
	var consumed_delta: Dictionary = {}
	var events: Array = []

	for oid in pending_ids:
		if not _orders.has(oid):
			continue
		var order: Dictionary = _orders[oid]
		if order["status"] != STATUS_PENDING:
			continue
		order["status"] = STATUS_GATHERING_MATERIALS
		order["activated_day"] = current_day
		var port_ctx: Dictionary = cities[order["port_id"]]
		var all_ready: bool = _source_city_surplus_for_order(
			order, port_ctx, current_day, {}, true, consumed_by_port, consumed_delta, events)
		if Int128Math.last_error != "":
			return _fail_state()
		activated.append(oid)
		if all_ready:
			_complete_material_gathering(order, current_day)
			ports_ready[order["port_id"]] = true

	var ready_ports: Array = ports_ready.keys()
	ready_ports.sort()
	for pid in ready_ports:
		var prom: Dictionary = _promote_waiting_slipways(pid, world_ctx, current_day, events)
		if not prom.get("ok", false):
			return _fail_state()

	return {
		"ok": true,
		"activated_order_ids": activated,
		"shipbuilding_consumed_by_port": consumed_by_port,
		"shipbuilding_consumed_delta": consumed_delta,
		"accounting_events": events,
	}


## 靠港商船向 SHIPBUILDING 急單交貨時即時更新造船料進度與嘗試上船台。
func receive_buy_order_delivery(
		order_id: String,
		good_id: String,
		qty_raw: Variant,
		gross_amount_raw: Variant,
		world_ctx: Dictionary,
		current_day: int) -> Dictionary:
	Int128Math.clear_error()
	var order: Dictionary = get_order(order_id)
	if order.is_empty():
		return _fail_state()
	if order["status"] != STATUS_GATHERING_MATERIALS:
		return _fail_dict(ERR_VALUE)
	if typeof(qty_raw) != TYPE_INT or typeof(gross_amount_raw) != TYPE_INT:
		return _fail_dict(ERR_TYPE)
	var q_i: int = qty_raw
	var g_amt: int = gross_amount_raw
	if q_i <= 0:
		return _fail_dict(ERR_VALUE)
	var rem: int = order_remaining_material_raw(order, good_id)
	if q_i > rem:
		return _fail_dict(ERR_VALUE)

	var port_id: String = order["port_id"]
	var fac: Dictionary = facility_of(port_id)
	var tier_key: String = fac["tier"]

	_inc_int(order["physical_received_raw"], good_id, q_i)
	_inc_int(order["physical_buy_order_raw"], good_id, q_i)
	order["spent_material_cost_raw"] = int(order["spent_material_cost_raw"]) + g_amt

	_inc_int(_telemetry["buy_order_by_good_raw"], good_id, q_i)
	_inc_int(_telemetry["buy_order_by_port_good_raw"], port_good_key(port_id, good_id), q_i)
	_inc_int(_telemetry["buy_order_by_tier_raw"], tier_key, q_i)
	_telemetry["total_buy_order_outflow_raw"] = int(_telemetry["total_buy_order_outflow_raw"]) + g_amt
	_inc_int(_telemetry["cogs_by_port_raw"], port_id, g_amt)
	_inc_int(_telemetry["cogs_by_tier_raw"], tier_key, g_amt)
	if fac["owner_account"][ACCT_TYPE_POS] == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.DOCKYARD]:
		_telemetry["dockyard_wallet_expected_net_raw"] = int(_telemetry["dockyard_wallet_expected_net_raw"]) - g_amt

	if order_remaining_material_raw(order, good_id) == 0:
		(order["material_completed_day"] as Dictionary)[good_id] = current_day
		order["last_arrival_good_id"] = good_id
		(order["buy_order_ids_by_good"] as Dictionary).erase(good_id)
		var start_d: int = int(order["activated_day"]) if order["activated_day"] != null else int(order["created_day"])
		var gd_map: Dictionary = _telemetry["gather_days_by_good"]
		if not gd_map.has(good_id):
			gd_map[good_id] = []
		(gd_map[good_id] as Array).append(maxi(0, current_day - start_d))

	var events: Array = []
	if order_is_physical_complete(order):
		_complete_material_gathering(order, current_day)
		var prom: Dictionary = _promote_waiting_slipways(port_id, world_ctx, current_day, events)
		if not prom.get("ok", false):
			return _fail_state()

	return {
		"ok": true,
		"order": order,
		"shipbuilding_consumed_delta": {good_id: q_i},
		"accounting_events": events,
	}


func _compute_buy_order_escalation_multiplier(gather_days: int) -> Array:
	var grace: int = int(_config["buy_order_escalation_grace_days"])
	var base_mult: Array = _config["buy_order_price_multiplier"]
	if gather_days <= grace:
		return base_mult
	var step_days: int = int(_config["buy_order_escalation_step_days"])
	var steps: int = 1 + (gather_days - grace - 1) / step_days
	var target: Array = BigFrac.add(
		base_mult,
		BigFrac.mul(BigFrac.from_int(steps), _config["buy_order_escalation_step_increment"])
	)
	var max_mult: Array = _config["buy_order_max_price_multiplier"]
	if BigFrac.cmp(target, max_mult) > 0:
		return max_mult
	return target


func _escalate_gathering_buy_orders(order: Dictionary, port_ctx: Dictionary, day_index: int) -> bool:
	if order["status"] != STATUS_GATHERING_MATERIALS:
		return true
	var bo_map: Dictionary = order["buy_order_ids_by_good"]
	if bo_map.is_empty():
		return true
	var start_d: int = int(order["activated_day"]) if order["activated_day"] != null else int(order["created_day"])
	var gather_days: int = maxi(0, day_index - start_d)
	var mult: Array = _compute_buy_order_escalation_multiplier(gather_days)
	if BigFrac.cmp(mult, _config["buy_order_price_multiplier"]) <= 0:
		return true

	var mkt: Market = port_ctx["market"]
	var bo_book: BuyOrders = port_ctx["buy_order_book"]
	var triggered_now: bool = false
	var g_keys: Array = bo_map.keys()
	g_keys.sort()

	for gid in g_keys:
		var bo_id: String = String(bo_map[gid])
		if not bo_book.has_order(bo_id):
			continue
		var bo: Dictionary = bo_book.get_order(bo_id)
		if bo["purpose"] != BuyOrders.PURPOSE_SHIPBUILDING:
			continue
		# 務必先把 base_price * mult 按 CITY_RECEIVES 向上進位成最小貨幣單位轉回分數，再與 price_ceiling 取 min。
		var target_money_raw: int = Pricing.big_frac_to_money_raw(
			BigFrac.mul(_base_prices[gid], mult),
			_money_scale,
			FixedPoint.MoneyRounding.CITY_RECEIVES)
		if Int128Math.last_error != "":
			return false
		var target_px: Array = BigFrac.make_ints(target_money_raw, _money_scale)
		var ceil_px: Array = mkt.price_model.price_ceiling_big(gid)
		if not ceil_px.is_empty() and BigFrac.cmp(target_px, ceil_px) > 0:
			target_px = ceil_px
		if BigFrac.cmp(target_px, bo["max_unit_price"]) > 0:
			var upd: Dictionary = bo_book.update_order_max_unit_price(bo_id, target_px)
			if upd.is_empty():
				return false
			triggered_now = true

	if triggered_now:
		if not order["has_escalated_buy_order"]:
			order["has_escalated_buy_order"] = true
			_telemetry["escalated_orders_count"] = int(_telemetry["escalated_orders_count"]) + 1
		var max_reached: Variant = _telemetry["max_escalation_multiplier_reached"]
		if max_reached == null or BigFrac.cmp(mult, max_reached as Array) > 0:
			_telemetry["max_escalation_multiplier_reached"] = mult
	return true


## 日終結算步驟 9.5：統計船台稼動 -> 推進 BUILDING 完工 -> 籌料單直購（三重禮讓）與追價 -> 遞補上船台。
func run_daily_settlement_step(
		world_ctx: Dictionary,
		day_index: int,
		today_new_output_by_port: Dictionary = {}) -> Dictionary:
	Int128Math.clear_error()
	if not _config["enabled"]:
		return {
			"ok": true,
			"shipbuilding_consumed_by_port": {},
			"shipbuilding_consumed_delta": {},
			"accounting_events": [],
		}

	var cities: Dictionary = world_ctx["cities"]
	var consumed_by_port: Dictionary = {}
	var consumed_delta: Dictionary = {}
	var events: Array = []

	for port_id in list_port_ids():
		var fac: Dictionary = _facilities[port_id]
		var tier_key: String = fac["tier"]
		var slipway_cap: int = facility_slipways(fac, _config)
		var bld_orders: Array = []
		for oid in _orders_by_port[port_id]:
			var o: Dictionary = _orders[oid]
			if o["status"] == STATUS_BUILDING:
				bld_orders.append(o)
		var occupied_now: int = bld_orders.size()

		_inc_int(_telemetry["slipway_capacity_days_by_port"], port_id, slipway_cap)
		_inc_int(_telemetry["slipway_occupied_days_by_port"], port_id, occupied_now)
		_inc_int(_telemetry["slipway_capacity_days_by_tier"], tier_key, slipway_cap)
		_inc_int(_telemetry["slipway_occupied_days_by_tier"], tier_key, occupied_now)

		# (a) 先推進既有施工中船台，避免新遞補者當日白扣 1 天工期
		bld_orders.sort_custom(_order_seq_less)
		for b_order in bld_orders:
			b_order["remaining_build_days"] = maxi(0, int(b_order["remaining_build_days"]) - 1)
			if int(b_order["remaining_build_days"]) == 0:
				if not _finish_building_order(b_order, world_ctx, day_index, events):
					return _fail_state()

		# (b) 再依立項順序為等料中訂單向本城倉庫直購（排除步驟 6 新產出與禮讓城建）或階梯追價
		var gathering_orders: Array = []
		for oid2 in _orders_by_port[port_id]:
			var o2: Dictionary = _orders[oid2]
			if o2["status"] == STATUS_GATHERING_MATERIALS:
				gathering_orders.append(o2)
		if not gathering_orders.is_empty():
			var port_ctx: Dictionary = cities[port_id]
			var today_new_out: Dictionary = today_new_output_by_port.get(port_id, {})
			gathering_orders.sort_custom(_order_seq_less)
			for g_order in gathering_orders:
				var ready_now: bool = _source_city_surplus_for_order(
					g_order, port_ctx, day_index, today_new_out, false,
					consumed_by_port, consumed_delta, events)
				if Int128Math.last_error != "":
					return _fail_state()
				if ready_now:
					_complete_material_gathering(g_order, day_index)
				else:
					if not _escalate_gathering_buy_orders(g_order, port_ctx, day_index):
						return _fail_state()

		# (c) 最後將已齊料等待中之訂單遞補進空餘船台（當日不倒數工期，自明日起算第 1 天）
		var prom: Dictionary = _promote_waiting_slipways(port_id, world_ctx, day_index, events)
		if not prom.get("ok", false):
			return _fail_state()

	return {
		"ok": true,
		"shipbuilding_consumed_by_port": consumed_by_port,
		"shipbuilding_consumed_delta": consumed_delta,
		"accounting_events": events,
	}


# ================================================================ 退單與領船

## 玩家於開工前手動取消造船訂單（已購建材不退貨不退錢，R = max(0, P - C)、L = P - R）。
func cancel_player_order(
		world_ctx: Dictionary,
		order_id: String,
		player_account: Variant,
		round_index: int) -> Dictionary:
	Int128Math.clear_error()
	if not _acct_ref_valid(player_account):
		return _fail_dict(ERR_TYPE)
	var player: Array = _copy_acct_ref(player_account as Array)
	if player[ACCT_TYPE_POS] != Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]:
		return _fail_dict(ERR_PERMISSION)

	var order: Dictionary = get_order(order_id)
	if order.is_empty():
		return _fail_state()
	if not _acct_eq(order["buyer_account"], player):
		return _fail_dict(ERR_OWNERSHIP)
	if CANCELLABLE_STATUSES.find(order["status"]) < 0:
		return _fail_dict(ERR_CANCELLATION)

	var port_id: String = order["port_id"]
	var port_ctx: Dictionary = (world_ctx["cities"] as Dictionary)[port_id]
	var bo_book: BuyOrders = port_ctx["buy_order_book"]
	var fac: Dictionary = facility_of(port_id)
	var tier_key: String = fac["tier"]
	var ledger: Ledger = world_ctx["ledger"]

	var cancelled_bo_ids: Array = []
	var bo_map: Dictionary = order["buy_order_ids_by_good"]
	var g_keys: Array = bo_map.keys()
	g_keys.sort()
	for gid in g_keys:
		var bo_id: String = String(bo_map[gid])
		if bo_book.cancel_order(bo_id) != null:
			cancelled_bo_ids.append(bo_id)
	bo_map.clear()

	if order["status"] == STATUS_PENDING:
		var p_idx: int = _pending_order_ids.find(order_id)
		if p_idx >= 0:
			_pending_order_ids.remove_at(p_idx)

	var p_raw: int = int(order["prepaid_price_raw"])
	var c_raw: int = int(order["spent_material_cost_raw"])
	var r_raw: int = maxi(0, p_raw - c_raw)
	var l_raw: int = p_raw - r_raw

	if r_raw > 0:
		var fac_idx: int = _find_ledger_idx(ledger, fac["owner_account"])
		var player_idx: int = _find_ledger_idx(ledger, player)
		if fac_idx < 0 or player_idx < 0:
			return _fail_dict(ERR_KEY)
		var tid: int = ledger.transfer(
			round_index,
			Ledger.make_spec(
				Ledger.MoneyFlowCategory.SHIP_PURCHASE,
				fac_idx,
				player_idx,
				r_raw,
				Ledger.ExpenseNature.PASSIVE,
				"%s%s" % [MEMO_CANCEL_REFUND, order_id]
			)
		)
		if tid < 0 or not ledger.assert_conservation():
			return _fail_state()

	var events: Array = [{
		"kind": EVENT_SHIPBUILDING_CANCELLATION,
		"buyer_account": _copy_acct_ref(player),
		"capex_fleet_id": order["capex_bucket_fleet_id"],
		"dockyard_account": _copy_acct_ref(fac["owner_account"]),
		"prepaid_raw": p_raw,
		"refund_raw": r_raw,
		"sunk_loss_raw": l_raw,
	}]

	var req_map: Dictionary = order["physical_required_raw"]
	var recv_map: Dictionary = order["physical_received_raw"]
	for gid in req_map:
		var unfilled_raw: int = maxi(0, int(req_map[gid]) - int(recv_map.get(gid, 0)))
		if unfilled_raw > 0:
			var cur_d: int = int((_telemetry["demanded_by_good_raw"] as Dictionary).get(gid, 0))
			_telemetry["demanded_by_good_raw"][gid] = maxi(0, cur_d - unfilled_raw)

	order["status"] = STATUS_CANCELLED
	order["cancelled_day"] = round_index

	_inc_int(_telemetry["orders_cancelled_by_port"], port_id, 1)
	_inc_int(_telemetry["orders_cancelled_by_tier"], tier_key, 1)
	_telemetry["total_refunded_raw"] = int(_telemetry["total_refunded_raw"]) + r_raw
	_inc_int(_telemetry["refunds_by_port_raw"], port_id, r_raw)
	_inc_int(_telemetry["refunds_by_tier_raw"], tier_key, r_raw)
	_inc_int(_telemetry["revenue_by_port_raw"], port_id, -r_raw)
	_inc_int(_telemetry["revenue_by_tier_raw"], tier_key, -r_raw)
	if fac["owner_account"][ACCT_TYPE_POS] == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.DOCKYARD]:
		_telemetry["dockyard_wallet_expected_net_raw"] = int(_telemetry["dockyard_wallet_expected_net_raw"]) - r_raw

	return {
		"ok": true,
		"receipt": {
			"order_id": order_id,
			"port_id": port_id,
			"buyer_account": player,
			"prepaid_price_raw": p_raw,
			"spent_material_cost_raw": c_raw,
			"refund_amount_raw": r_raw,
			"sunk_loss_amount_raw": l_raw,
			"cancelled_buy_order_ids": PackedStringArray(cancelled_bo_ids),
			"cancelled_day": round_index,
		},
		"accounting_events": events,
	}


## 領取停於本港 READY_FOR_PICKUP 泊位之新船，補齊 min_crew 並併入同港船隊或新組船隊。
func claim_order(
		world_ctx: Dictionary,
		order_id: String,
		claimant_account: Variant,
		current_day: int,
		current_tick: int,
		target_fleet_id: Variant = null,
		new_fleet_id: Variant = null,
		home_port_id: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	if not _acct_ref_valid(claimant_account):
		return _fail_dict(ERR_TYPE)
	var claimant: Array = _copy_acct_ref(claimant_account as Array)
	var order: Dictionary = get_order(order_id)
	if order.is_empty():
		return _fail_state()
	if not _acct_eq(order["buyer_account"], claimant):
		return _fail_dict(ERR_OWNERSHIP)
	if order["status"] != STATUS_READY_FOR_PICKUP:
		return _fail_dict(ERR_VALUE)

	var ship_type: Dictionary = _ship_types[order["ship_type_id"]]
	var ship_id: String = "%s%s" % [order_id, SHIP_ID_SUFFIX]
	var hull_scale: int = int(world_ctx.get("hull_scale", _hull_scale))
	var ship_res: Dictionary = Fleet.make_ship(ship_id, ship_type, null, hull_scale)
	if not ship_res.get("ok", false):
		return ship_res
	var new_ship: Dictionary = ship_res["ship"]

	var fleet_reg: Fleet.FleetRegistry = world_ctx["fleet_registry"]
	var port_id: String = order["port_id"]
	var created_new: bool = false
	var assigned_fleet_id: String = ""

	if target_fleet_id != null:
		var tfid: String = String(target_fleet_id)
		var fl: Fleet.FleetInstance = fleet_reg.get_fleet(tfid)
		if fl == null:
			return _fail_state()
		if not _acct_eq(fl.owner_account_ref, claimant):
			_telemetry["illegal_shipbuilding_violation_count"] = int(_telemetry["illegal_shipbuilding_violation_count"]) + 1
			return _fail_dict(ERR_OWNERSHIP)
		if fl.status != Fleet.STATUS_DOCKED:
			_telemetry["illegal_shipbuilding_violation_count"] = int(_telemetry["illegal_shipbuilding_violation_count"]) + 1
			return _fail_dict(ERR_NOT_DOCKED)
		if fl.current_port_id != port_id:
			_telemetry["illegal_shipbuilding_violation_count"] = int(_telemetry["illegal_shipbuilding_violation_count"]) + 1
			return _fail_dict(ERR_NOT_DOCKED_AT_PORT)
		if fl.is_repairing(current_tick):
			return _fail_dict(ERR_REPAIR_IN_PROGRESS)
		var add_res: Dictionary = fleet_reg.add_ship_to_fleet(tfid, new_ship)
		if not add_res.get("ok", false):
			return add_res
		assigned_fleet_id = tfid
	else:
		if new_fleet_id != null:
			assigned_fleet_id = String(new_fleet_id)
		else:
			assigned_fleet_id = "%s%s_%s" % [FLEET_ID_PREFIX, claimant[ACCT_ENTITY_POS], order_id]
		var ledger: Ledger = world_ctx["ledger"]
		var claimant_idx: int = _find_ledger_idx(ledger, claimant)
		if claimant_idx < 0:
			return _fail_dict(ERR_KEY)
		var sea_chart: SeaChart = world_ctx["sea_chart"]
		var cf_res: Dictionary = fleet_reg.create_fleet(
			assigned_fleet_id, claimant_idx, claimant, port_id, [new_ship], sea_chart, current_tick, home_port_id)
		if not cf_res.get("ok", false):
			return cf_res
		created_new = true

	var events: Array = []
	if order["capex_bucket_fleet_id"] != assigned_fleet_id:
		events.append({
			"kind": EVENT_REATTRIBUTE_CAPEX,
			"owner_account": _copy_acct_ref(claimant),
			"from_fleet_id": order["capex_bucket_fleet_id"],
			"to_fleet_id": assigned_fleet_id,
			"amount_raw": int(order["prepaid_price_raw"]),
		})

	var fac: Dictionary = facility_of(port_id)
	var tier_key: String = fac["tier"]
	order["status"] = STATUS_CLAIMED
	order["claimed_day"] = current_day
	order["claimed_ship_id"] = ship_id
	order["claimed_fleet_id"] = assigned_fleet_id

	var ready_d: int = int(order["ready_day"]) if order["ready_day"] != null else current_day
	(_telemetry["stage4_pickup_days"] as Array).append(maxi(0, current_day - ready_d))
	_inc_int(_telemetry["orders_claimed_by_port"], port_id, 1)
	_inc_int(_telemetry["orders_claimed_by_tier"], tier_key, 1)

	return {
		"ok": true,
		"receipt": {
			"order_id": order_id,
			"port_id": port_id,
			"buyer_account": claimant,
			"ship_id": ship_id,
			"ship_type_id": order["ship_type_id"],
			"fleet_id": assigned_fleet_id,
			"created_new_fleet": created_new,
			"crew_assigned": int(new_ship["crew_count"]),
			"claimed_day": current_day,
		},
		"accounting_events": events,
	}


func export_save_state() -> Dictionary:
	var tiers_out: Dictionary = {}
	for pid in list_port_ids():
		tiers_out[pid] = String(_facilities[pid]["tier"])
	return {
		"orders": _orders.duplicate(true),
		"orders_by_port": _orders_by_port.duplicate(true),
		"pending_order_ids": _pending_order_ids.duplicate(true),
		"next_order_seq": _next_order_seq,
		"next_slipway_seq": _next_slipway_seq,
		"telemetry": _telemetry.duplicate(true),
		"facility_tiers_by_port": tiers_out,
	}


func restore_save_state(st: Dictionary) -> Dictionary:
	_orders = (st["orders"] as Dictionary).duplicate(true)
	for oid in _orders:
		var o_d: Dictionary = _orders[oid]
		if not o_d.has("is_governor_priority"):
			o_d["is_governor_priority"] = false
	_orders_by_port = (st["orders_by_port"] as Dictionary).duplicate(true)
	_pending_order_ids = (st["pending_order_ids"] as Array).duplicate(true)
	_next_order_seq = int(st["next_order_seq"])
	_next_slipway_seq = int(st["next_slipway_seq"])
	_telemetry = (st["telemetry"] as Dictionary).duplicate(true)
	if st.has("facility_tiers_by_port") and st["facility_tiers_by_port"] is Dictionary:
		var tiers_in: Dictionary = st["facility_tiers_by_port"]
		for pid_v in tiers_in:
			var pid: String = String(pid_v)
			if not _facilities.has(pid):
				return {"ok": false, "error": "Shipbuilding 未知港口：%s" % pid}
			var t_val: String = String(tiers_in[pid_v])
			if TIER_VALUES.find(t_val) < 0:
				return {"ok": false, "error": "Shipbuilding 非法船廠等級：%s" % t_val}
			_facilities[pid]["tier"] = t_val
	return {"ok": true}
