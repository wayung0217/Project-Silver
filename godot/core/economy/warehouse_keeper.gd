class_name WarehouseKeeper
extends RefCounted

## 《白銀世紀》G31A 商棧掌櫃自動購銷與船塢自動交料引擎（GDScript 純整數 1:1 移植）。
##
## 職責邊界（全程 int / Int128Math / IntFrac / BigFrac，嚴禁任何 float）：
## 1. 依 data/economy_rules.json 之 warehouse_keeper 區段讀取 10 項參數（缺省時採用規格預設值）。
## 2. 管理全局庫銀保護底線與各港各貨自動購銷規則（buy/sell、auto/custom 數量與價格、user_touched）。
## 3. 提供計算函式：在職工坊日耗／日產、本港在建工地與造船缺料、自動目標底倉、
##    自動買價上限（向下取整至分）與自動賣價下限（向上取整至分）。
## 4. 日終依序執行：
##    - 步驟 A：本港商棧扣除工坊原料安全保留量後，自動原子交料至本港 GATHERING_MATERIALS 造船急單；
##    - 步驟 B：守住全局庫銀底線下，二分搜尋最大整數件自動買入補料／囤貨；
##    - 步驟 C：扣除安全保留量後，二分搜尋最大整數件自動售出成品／寄售貨。
## 5. 完整支援 to_save_dict() / restore_save_dict() 存讀檔。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Market = preload("res://core/economy/market.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const Construction = preload("res://core/economy/construction.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")

const MODE_AUTO: String = "auto"
const MODE_CUSTOM: String = "custom"
const DEFAULT_MONEY_SCALE: int = 100
const DEFAULT_QTY_SCALE: int = 100
const DEFAULT_CASH_RESERVE_FLOOR_WHOLE: int = 5000
const DEFAULT_AUTO_INPUT_BUFFER_DAYS: int = 2
const DEFAULT_BUY_WORKSHOP_RATIO_NUM: int = 135
const DEFAULT_BUY_CONSTRUCTION_RATIO_NUM: int = 160
const DEFAULT_BUY_STOCKPILE_RATIO_NUM: int = 85
const DEFAULT_SELL_CONSIGNMENT_MARGIN_NUM: int = 5
const DEFAULT_RATIO_DEN: int = 100
const DEFAULT_MAX_STOCK_CAP: int = 200
const DEFAULT_GLUT_CAP_MULT: int = 2
const DEFAULT_GLUT_MIN_BASE_NUM: int = 60

var _enabled: bool = true
var _default_cash_reserve_floor_bf: Array = []
var _auto_input_buffer_days: int = DEFAULT_AUTO_INPUT_BUFFER_DAYS
var _include_local_build_shortfall_in_auto_qty: bool = true
var _auto_buy_workshop_max_base_ratio: Array = []
var _auto_buy_construction_max_base_ratio: Array = []
var _auto_buy_stockpile_max_base_ratio: Array = []
var _auto_sell_consignment_min_margin_ratio: Array = []
var _auto_enable_on_player_workshop_start: bool = true
var _auto_supply_local_shipbuilding_from_warehouse: bool = true
var _default_max_stock_cap: int = DEFAULT_MAX_STOCK_CAP
var _auto_sell_glut_liquidation_enabled: bool = true
var _auto_sell_glut_cap_multiplier: int = DEFAULT_GLUT_CAP_MULT
var _auto_sell_glut_min_base_ratio: Array = []

var _money_scale: int = DEFAULT_MONEY_SCALE
var _qty_scale: int = DEFAULT_QTY_SCALE
var _cash_reserve_floor_raw: int = 0
var _rules_by_city: Dictionary = {}
var _last_summary: Dictionary = {}
var _pending_stock_cap_notifications: Array = []


func _init(
		raw_cfg: Variant = {},
		money_scale: int = DEFAULT_MONEY_SCALE,
		qty_scale: int = DEFAULT_QTY_SCALE) -> void:
	_money_scale = maxi(1, money_scale)
	_qty_scale = maxi(1, qty_scale)
	var cfg: Dictionary = raw_cfg as Dictionary if raw_cfg is Dictionary else {}
	_enabled = bool(cfg.get("enabled", true))
	_default_cash_reserve_floor_bf = _parse_bf_safe(
		cfg.get("default_cash_reserve_floor", DEFAULT_CASH_RESERVE_FLOOR_WHOLE),
		DEFAULT_CASH_RESERVE_FLOOR_WHOLE,
		1
	)
	_auto_input_buffer_days = maxi(0, int(cfg.get("auto_input_buffer_days", DEFAULT_AUTO_INPUT_BUFFER_DAYS)))
	_include_local_build_shortfall_in_auto_qty = bool(cfg.get("include_local_build_shortfall_in_auto_qty", true))
	_auto_buy_workshop_max_base_ratio = _parse_bf_safe(
		cfg.get("auto_buy_workshop_max_base_ratio", "1.35"),
		DEFAULT_BUY_WORKSHOP_RATIO_NUM,
		DEFAULT_RATIO_DEN
	)
	_auto_buy_construction_max_base_ratio = _parse_bf_safe(
		cfg.get("auto_buy_construction_max_base_ratio", "1.60"),
		DEFAULT_BUY_CONSTRUCTION_RATIO_NUM,
		DEFAULT_RATIO_DEN
	)
	_auto_buy_stockpile_max_base_ratio = _parse_bf_safe(
		cfg.get("auto_buy_stockpile_max_base_ratio", "0.85"),
		DEFAULT_BUY_STOCKPILE_RATIO_NUM,
		DEFAULT_RATIO_DEN
	)
	_auto_sell_consignment_min_margin_ratio = _parse_bf_safe(
		cfg.get("auto_sell_consignment_min_margin_ratio", "0.05"),
		DEFAULT_SELL_CONSIGNMENT_MARGIN_NUM,
		DEFAULT_RATIO_DEN
	)
	_auto_enable_on_player_workshop_start = bool(cfg.get("auto_enable_on_player_workshop_start", true))
	_auto_supply_local_shipbuilding_from_warehouse = bool(cfg.get("auto_supply_local_shipbuilding_from_warehouse", true))
	_default_max_stock_cap = maxi(0, int(cfg.get("default_max_stock_cap", DEFAULT_MAX_STOCK_CAP)))
	_auto_sell_glut_liquidation_enabled = bool(cfg.get("auto_sell_glut_liquidation_enabled", true))
	_auto_sell_glut_cap_multiplier = maxi(1, int(cfg.get("auto_sell_glut_cap_multiplier", DEFAULT_GLUT_CAP_MULT)))
	_auto_sell_glut_min_base_ratio = _parse_bf_safe(
		cfg.get("auto_sell_glut_min_base_ratio", "0.60"),
		DEFAULT_GLUT_MIN_BASE_NUM,
		DEFAULT_RATIO_DEN
	)

	_cash_reserve_floor_raw = maxi(
		0,
		Pricing.big_frac_to_money_raw(_default_cash_reserve_floor_bf, _money_scale, FixedPoint.MoneyRounding.CITY_PAYS)
	)
	_rules_by_city = {}
	_last_summary = {}
	_pending_stock_cap_notifications = []


# ================================================================ 公開設定與規則 API

func enabled() -> bool:
	return _enabled


func config() -> Dictionary:
	return {
		"enabled": _enabled,
		"default_cash_reserve_floor": BigFrac.to_text_pair(_default_cash_reserve_floor_bf),
		"auto_input_buffer_days": _auto_input_buffer_days,
		"include_local_build_shortfall_in_auto_qty": _include_local_build_shortfall_in_auto_qty,
		"auto_buy_workshop_max_base_ratio": BigFrac.to_text_pair(_auto_buy_workshop_max_base_ratio),
		"auto_buy_construction_max_base_ratio": BigFrac.to_text_pair(_auto_buy_construction_max_base_ratio),
		"auto_buy_stockpile_max_base_ratio": BigFrac.to_text_pair(_auto_buy_stockpile_max_base_ratio),
		"auto_sell_consignment_min_margin_ratio": BigFrac.to_text_pair(_auto_sell_consignment_min_margin_ratio),
		"auto_enable_on_player_workshop_start": _auto_enable_on_player_workshop_start,
		"auto_supply_local_shipbuilding_from_warehouse": _auto_supply_local_shipbuilding_from_warehouse,
		"default_max_stock_cap": _default_max_stock_cap,
	}


func cash_reserve_floor_raw() -> int:
	return _cash_reserve_floor_raw


func set_cash_reserve_floor_raw(floor_raw: int) -> void:
	_cash_reserve_floor_raw = maxi(0, floor_raw)


func _default_rule() -> Dictionary:
	return {
		"buy_enabled": false,
		"buy_qty_mode": MODE_AUTO,
		"buy_custom_target_raw": 0,
		"buy_price_mode": MODE_AUTO,
		"buy_custom_max_price_raw": 0,
		"sell_enabled": false,
		"sell_keep_mode": MODE_AUTO,
		"sell_custom_keep_raw": 0,
		"sell_price_mode": MODE_AUTO,
		"sell_custom_min_price_raw": 0,
		"user_touched": false,
		"max_stock_cap": _default_max_stock_cap,
		"stock_cap_notified": false,
	}


static func _normalize_mode(v: Variant, fallback: String = MODE_AUTO) -> String:
	var s: String = String(v).strip_edges().to_lower()
	if s == MODE_CUSTOM:
		return MODE_CUSTOM
	if s == MODE_AUTO:
		return MODE_AUTO
	return fallback


func _normalize_rule(raw: Dictionary) -> Dictionary:
	var def: Dictionary = _default_rule()
	return {
		"buy_enabled": bool(raw.get("buy_enabled", def["buy_enabled"])),
		"buy_qty_mode": _normalize_mode(raw.get("buy_qty_mode", def["buy_qty_mode"])),
		"buy_custom_target_raw": maxi(0, int(raw.get("buy_custom_target_raw", def["buy_custom_target_raw"]))),
		"buy_price_mode": _normalize_mode(raw.get("buy_price_mode", def["buy_price_mode"])),
		"buy_custom_max_price_raw": maxi(0, int(raw.get("buy_custom_max_price_raw", def["buy_custom_max_price_raw"]))),
		"sell_enabled": bool(raw.get("sell_enabled", def["sell_enabled"])),
		"sell_keep_mode": _normalize_mode(raw.get("sell_keep_mode", def["sell_keep_mode"])),
		"sell_custom_keep_raw": maxi(0, int(raw.get("sell_custom_keep_raw", def["sell_custom_keep_raw"]))),
		"sell_price_mode": _normalize_mode(raw.get("sell_price_mode", def["sell_price_mode"])),
		"sell_custom_min_price_raw": maxi(0, int(raw.get("sell_custom_min_price_raw", def["sell_custom_min_price_raw"]))),
		"user_touched": bool(raw.get("user_touched", def["user_touched"])),
		"max_stock_cap": maxi(0, int(raw.get("max_stock_cap", def["max_stock_cap"]))),
		"stock_cap_notified": bool(raw.get("stock_cap_notified", def["stock_cap_notified"])),
	}


func get_rule(city_id: String, good_id: String) -> Dictionary:
	if _rules_by_city.has(city_id):
		var city_map: Dictionary = _rules_by_city[city_id] as Dictionary
		if city_map.has(good_id):
			return (city_map[good_id] as Dictionary).duplicate()
	return _default_rule()


func get_good_max_stock_cap(city_id: String, good_id: String) -> int:
	return int(get_rule(city_id, good_id).get("max_stock_cap", _default_max_stock_cap))


func set_good_max_stock_cap(city_id: String, good_id: String, cap_units: int) -> Dictionary:
	if city_id.is_empty() or good_id.is_empty():
		return _default_rule()
	var valid_cap: int = maxi(0, cap_units)
	var cur: Dictionary = get_rule(city_id, good_id)
	if int(cur.get("max_stock_cap", _default_max_stock_cap)) != valid_cap:
		cur["max_stock_cap"] = valid_cap
		cur["stock_cap_notified"] = false
	cur["user_touched"] = true
	if not _rules_by_city.has(city_id):
		_rules_by_city[city_id] = {}
	(_rules_by_city[city_id] as Dictionary)[good_id] = cur
	return cur.duplicate()


func consume_stock_cap_notifications() -> Array:
	if _pending_stock_cap_notifications.is_empty():
		return []
	var out: Array = _pending_stock_cap_notifications.duplicate(true)
	_pending_stock_cap_notifications.clear()
	return out


func set_rule(
		city_id: String,
		good_id: String,
		patch: Dictionary,
		mark_user_touched: bool = true) -> Dictionary:
	if city_id.is_empty() or good_id.is_empty():
		return _default_rule()
	var cur: Dictionary = get_rule(city_id, good_id)
	var prev_cap: int = int(cur.get("max_stock_cap", _default_max_stock_cap))
	if patch.has("buy_enabled"):
		cur["buy_enabled"] = bool(patch["buy_enabled"])
	if patch.has("buy_qty_mode"):
		cur["buy_qty_mode"] = _normalize_mode(patch["buy_qty_mode"], String(cur["buy_qty_mode"]))
	if patch.has("buy_custom_target_raw"):
		cur["buy_custom_target_raw"] = maxi(0, int(patch["buy_custom_target_raw"]))
	if patch.has("buy_price_mode"):
		cur["buy_price_mode"] = _normalize_mode(patch["buy_price_mode"], String(cur["buy_price_mode"]))
	if patch.has("buy_custom_max_price_raw"):
		cur["buy_custom_max_price_raw"] = maxi(0, int(patch["buy_custom_max_price_raw"]))
	if patch.has("sell_enabled"):
		cur["sell_enabled"] = bool(patch["sell_enabled"])
	if patch.has("sell_keep_mode"):
		cur["sell_keep_mode"] = _normalize_mode(patch["sell_keep_mode"], String(cur["sell_keep_mode"]))
	if patch.has("sell_custom_keep_raw"):
		cur["sell_custom_keep_raw"] = maxi(0, int(patch["sell_custom_keep_raw"]))
	if patch.has("sell_price_mode"):
		cur["sell_price_mode"] = _normalize_mode(patch["sell_price_mode"], String(cur["sell_price_mode"]))
	if patch.has("sell_custom_min_price_raw"):
		cur["sell_custom_min_price_raw"] = maxi(0, int(patch["sell_custom_min_price_raw"]))
	if patch.has("max_stock_cap"):
		cur["max_stock_cap"] = maxi(0, int(patch["max_stock_cap"]))
	if patch.has("stock_cap_notified"):
		cur["stock_cap_notified"] = bool(patch["stock_cap_notified"])
	elif patch.has("max_stock_cap") and int(cur["max_stock_cap"]) != prev_cap:
		cur["stock_cap_notified"] = false
	if patch.has("user_touched"):
		cur["user_touched"] = bool(patch["user_touched"])
	elif mark_user_touched:
		cur["user_touched"] = true
	if not _rules_by_city.has(city_id):
		_rules_by_city[city_id] = {}
	(_rules_by_city[city_id] as Dictionary)[good_id] = cur
	return cur.duplicate()


func active_rule_count(city_id: String) -> int:
	if not _rules_by_city.has(city_id):
		return 0
	var city_map: Dictionary = _rules_by_city[city_id] as Dictionary
	var cnt: int = 0
	for gid_v in city_map:
		var r: Dictionary = city_map[gid_v] as Dictionary
		if bool(r.get("buy_enabled", false)) or bool(r.get("sell_enabled", false)):
			cnt += 1
	return cnt


func on_player_workshop_acquired_or_started(
		_world: Object,
		city_id: String,
		input_good_ids: Array,
		output_good_id: String) -> int:
	if not (_auto_enable_on_player_workshop_start and _enabled):
		return 0
	if city_id.is_empty():
		return 0
	var changed: int = 0
	var seen_inputs: Dictionary = {}
	for ig_v in input_good_ids:
		var ig: String = String(ig_v)
		if ig.is_empty() or seen_inputs.has(ig):
			continue
		seen_inputs[ig] = true
		var cur_in: Dictionary = get_rule(city_id, ig)
		if not bool(cur_in.get("user_touched", false)):
			set_rule(
				city_id,
				ig,
				{
					"buy_enabled": true,
					"buy_qty_mode": MODE_AUTO,
					"buy_price_mode": MODE_AUTO,
				},
				false
			)
			changed += 1
	if not output_good_id.is_empty():
		var cur_out: Dictionary = get_rule(city_id, output_good_id)
		if not bool(cur_out.get("user_touched", false)):
			set_rule(
				city_id,
				output_good_id,
				{
					"sell_enabled": true,
					"sell_keep_mode": MODE_AUTO,
					"sell_price_mode": MODE_AUTO,
				},
				false
			)
			changed += 1
	return changed


func on_player_construction_started(
		world: Object,
		city_id: String,
		material_good_ids: Array) -> int:
	if not _enabled or city_id.is_empty():
		return 0
	if world != null:
		var led_chk: Ledger = world.call("ledger") as Ledger
		var players_chk: Array = _find_player_accounts(led_chk)
		var p_id_chk: String = String((players_chk[0] as Dictionary)["entity_id"]) if not players_chk.is_empty() else "player"
		var wh_chk: Variant = world.call("get_player_warehouse", city_id, p_id_chk)
		if Int128Math.last_error != "":
			Int128Math.take_error()
		if wh_chk == null:
			return 0
	var seen: Dictionary = {}
	var sorted_gids: Array = []
	for gv in material_good_ids:
		var gs: String = String(gv)
		if gs.is_empty() or seen.has(gs):
			continue
		seen[gs] = true
		sorted_gids.append(gs)
	sorted_gids.sort()
	var changed: int = 0
	for gid_v in sorted_gids:
		var gid: String = String(gid_v)
		var cur: Dictionary = get_rule(city_id, gid)
		if bool(cur.get("user_touched", false)):
			continue
		set_rule(
			city_id,
			gid,
			{
				"buy_enabled": true,
				"buy_qty_mode": MODE_AUTO,
				"buy_price_mode": MODE_AUTO,
			},
			false
		)
		changed += 1
	return changed


func effective_lock_floor_raw(world: Object, city_id: String, good_id: String) -> int:
	if city_id.is_empty() or good_id.is_empty():
		return 0
	var rule: Dictionary = get_rule(city_id, good_id)
	if String(rule.get("sell_keep_mode", MODE_AUTO)) == MODE_CUSTOM:
		return maxi(0, int(rule.get("sell_custom_keep_raw", 0)))
	if world == null:
		return 0
	var metrics: Dictionary = compute_city_good_metrics(world, city_id, good_id)
	return maxi(0, int(metrics.get("auto_keep_sell_raw", 0)))


func apply_workshop_defaults_for_city(world: Object, city_id: String, force: bool = false) -> int:
	if world == null or city_id.is_empty():
		return 0
	var sim: Variant = world.call("get_city", city_id)
	if sim == null:
		Int128Math.take_error()
		return 0
	var players: Array = _find_player_accounts(world.call("ledger") as Ledger)
	if players.is_empty():
		return 0
	var player_ref: Array = (players[0] as Dictionary)["ref"] as Array
	var input_set: Dictionary = {}
	var output_set: Dictionary = {}
	for ws_v in (sim as Object).call("workshops"):
		if ws_v == null:
			continue
		if not _acct_eq(ws_v.owner_account as Array, player_ref):
			continue
		if bool(ws_v.is_mothballed):
			continue
		var out_gid: String = String(ws_v.output_good_id)
		if not out_gid.is_empty():
			output_set[out_gid] = true
		for pair_v in (ws_v.full_input_demands as Array):
			var pair: Array = pair_v as Array
			if pair.size() >= 2:
				var in_gid: String = String(pair[0])
				if not in_gid.is_empty():
					input_set[in_gid] = true
	var in_keys: Array = input_set.keys()
	in_keys.sort()
	var out_keys: Array = output_set.keys()
	out_keys.sort()
	var changed: int = 0
	for ig_v in in_keys:
		var ig: String = String(ig_v)
		var cur_in: Dictionary = get_rule(city_id, ig)
		if force or not bool(cur_in.get("user_touched", false)):
			var patch_in: Dictionary = {
				"buy_enabled": true,
				"buy_qty_mode": MODE_AUTO,
				"buy_price_mode": MODE_AUTO,
			}
			if force:
				patch_in["user_touched"] = false
			set_rule(city_id, ig, patch_in, false)
			changed += 1
	for og_v in out_keys:
		var og: String = String(og_v)
		var cur_out: Dictionary = get_rule(city_id, og)
		if force or not bool(cur_out.get("user_touched", false)):
			var patch_out: Dictionary = {
				"sell_enabled": true,
				"sell_keep_mode": MODE_AUTO,
				"sell_price_mode": MODE_AUTO,
			}
			if force:
				patch_out["user_touched"] = false
			set_rule(city_id, og, patch_out, false)
			changed += 1
	return changed


# ================================================================ 指標與保本價計算（純 BigFrac）

func compute_city_good_metrics(world: Object, city_id: String, good_id: String) -> Dictionary:
	if world == null or city_id.is_empty() or good_id.is_empty():
		return _empty_metrics()
	var led: Ledger = world.call("ledger") as Ledger
	if led == null:
		return _empty_metrics()
	var players: Array = _find_player_accounts(led)
	if players.is_empty():
		return _empty_metrics()
	var p_info: Dictionary = players[0] as Dictionary
	return _compute_city_good_metrics_for_player(
		world,
		city_id,
		good_id,
		String(p_info["entity_id"]),
		p_info["ref"] as Array
	)


func _empty_metrics() -> Dictionary:
	return {
		"daily_input_raw": 0,
		"daily_output_raw": 0,
		"build_shortfall_raw": 0,
		"workshop_buffer_raw": 0,
		"auto_target_buy_raw": 0,
		"auto_keep_sell_raw": 0,
		"auto_max_buy_price_raw": 0,
		"auto_max_buy_price_num": "0",
		"auto_max_buy_price_den": "1",
		"auto_min_sell_price_raw": 0,
		"auto_min_sell_price_num": "0",
		"auto_min_sell_price_den": "1",
		"market_price_raw": 0,
		"stock_raw": 0,
		"active_workshop_count": 0,
	}


func _compute_city_good_metrics_for_player(
		world: Object,
		city_id: String,
		good_id: String,
		player_id: String,
		player_ref: Array) -> Dictionary:
	var sim_v: Variant = world.call("get_city", city_id)
	if sim_v == null:
		Int128Math.take_error()
		return _empty_metrics()
	var sim: Object = sim_v as Object
	var mkt: Market = sim.call("market") as Market
	if mkt == null:
		return _empty_metrics()
	var wh: Warehouse = world.call("get_player_warehouse", city_id, player_id) as Warehouse
	if Int128Math.last_error != "":
		Int128Math.take_error()

	var stock_raw: int = wh.quantity_of(good_id) if wh != null else 0
	var wh_total_cost_raw: int = wh.total_cost_of(good_id) if wh != null else 0
	var wh_acct_cost_raw: int = wh.accounting_cost_raw_of(good_id) if wh != null else 0
	var cur_px_if: PackedInt64Array = mkt.current_price(good_id)
	var cur_px_bf: Array = BigFrac.from_int_frac(cur_px_if) if not cur_px_if.is_empty() else BigFrac.zero()
	var market_price_raw: int = Pricing.big_frac_to_money_raw(
		cur_px_bf, _money_scale, FixedPoint.MoneyRounding.CITY_PAYS
	)
	var base_px_if: PackedInt64Array = mkt.price_model.base_price_of(good_id)
	var base_px_bf: Array = BigFrac.from_int_frac(base_px_if) if not base_px_if.is_empty() else BigFrac.zero()

	var t_eff_if: PackedInt64Array = mkt.effective_trade_tax_rate(player_ref)
	var t_eff_bf: Array = BigFrac.from_int_frac(t_eff_if) if not t_eff_if.is_empty() else BigFrac.zero()
	var one_bf: Array = BigFrac.one()
	var one_plus_t: Array = BigFrac.add(one_bf, t_eff_bf)
	var one_minus_t: Array = BigFrac.sub(one_bf, t_eff_bf)

	var sim_cfg: Dictionary = sim.call("config") as Dictionary
	var wages_by_class: Dictionary = sim_cfg.get("wages_by_class", {}) as Dictionary
	var land_rent_enabled: bool = bool(sim_cfg.get("land_rent_enabled", false))
	var ws_land_rent_by_tier: Dictionary = sim_cfg.get("workshop_land_rent_by_tier", {}) as Dictionary
	var ws_lr_mult: Array = one_bf
	if land_rent_enabled and sim.has_method("_effective_workshop_land_rent_multiplier"):
		ws_lr_mult = sim.call("_effective_workshop_land_rent_multiplier", player_ref) as Array

	var daily_input_raw: int = 0
	var daily_output_raw: int = 0
	var input_ws_count: int = 0
	var output_ws_count: int = 0
	var has_input_be: bool = false
	var max_input_be: Array = BigFrac.zero()
	var sum_out_wr: Array = BigFrac.zero()
	var sum_out_recipe_mat_with_tax: Array = BigFrac.zero()

	for ws_v in sim.call("workshops"):
		if ws_v == null:
			continue
		if not _acct_eq(ws_v.owner_account as Array, player_ref):
			continue
		var max_w: int = int(ws_v.max_workers)
		var eff_max_w: int = int(ws_v.call("effective_max_workers"))
		if bool(ws_v.is_mothballed) or int(ws_v.active_workers) <= 0 or max_w <= 0 or eff_max_w <= 0:
			continue
		var cap_out_raw: int = _scaled_qty_raw(int(ws_v.full_output_qty_raw), eff_max_w, max_w)
		var wage_bf: Array = _workshop_daily_wage_bf(ws_v, eff_max_w, wages_by_class)
		var rent_bf: Array = _workshop_daily_rent_bf(ws_v, land_rent_enabled, ws_land_rent_by_tier, ws_lr_mult)

		var ws_in_raw: int = 0
		var c_other_with_tax: Array = BigFrac.zero()
		var ws_total_in_with_tax: Array = BigFrac.zero()
		for pair_v in (ws_v.full_input_demands as Array):
			var pair: Array = pair_v as Array
			if pair.size() < 2:
				continue
			var ig: String = String(pair[0])
			var scaled_in_raw: int = _scaled_qty_raw(int(pair[1]), eff_max_w, max_w)
			if scaled_in_raw <= 0:
				continue
			var ig_px_if: PackedInt64Array = mkt.current_price(ig)
			var ig_px_bf: Array = BigFrac.from_int_frac(ig_px_if) if not ig_px_if.is_empty() else BigFrac.zero()
			var ig_cost_bf: Array = BigFrac.mul(
				BigFrac.mul(BigFrac.make_ints(scaled_in_raw, _qty_scale), ig_px_bf),
				one_plus_t
			)
			ws_total_in_with_tax = BigFrac.add(ws_total_in_with_tax, ig_cost_bf)
			if ig == good_id:
				ws_in_raw += scaled_in_raw
			else:
				c_other_with_tax = BigFrac.add(c_other_with_tax, ig_cost_bf)

		if ws_in_raw > 0:
			input_ws_count += 1
			daily_input_raw += ws_in_raw
			var out_px_if: PackedInt64Array = mkt.current_price(String(ws_v.output_good_id))
			var out_px_bf: Array = BigFrac.from_int_frac(out_px_if) if not out_px_if.is_empty() else BigFrac.zero()
			var rev_bf: Array = BigFrac.mul(BigFrac.make_ints(cap_out_raw, _qty_scale), out_px_bf)
			var numer_bf: Array = BigFrac.sub(BigFrac.sub(BigFrac.sub(rev_bf, c_other_with_tax), wage_bf), rent_bf)
			var denom_bf: Array = BigFrac.mul(BigFrac.make_ints(ws_in_raw, _qty_scale), one_plus_t)
			if BigFrac.sign_of(denom_bf) > 0:
				var p_in_be: Array = BigFrac.div(numer_bf, denom_bf)
				if (not has_input_be) or BigFrac.cmp(p_in_be, max_input_be) > 0:
					has_input_be = true
					max_input_be = p_in_be

		if String(ws_v.output_good_id) == good_id and cap_out_raw > 0:
			output_ws_count += 1
			daily_output_raw += cap_out_raw
			sum_out_wr = BigFrac.add(sum_out_wr, BigFrac.add(wage_bf, rent_bf))
			sum_out_recipe_mat_with_tax = BigFrac.add(sum_out_recipe_mat_with_tax, ws_total_in_with_tax)

	var build_shortfall_raw: int = _compute_local_build_shortfall_raw(world, sim, city_id, player_ref, good_id)
	var workshop_buffer_raw: int = daily_input_raw * _auto_input_buffer_days
	var include_shortfall: int = build_shortfall_raw if _include_local_build_shortfall_in_auto_qty else 0
	var auto_target_buy_raw: int = workshop_buffer_raw + include_shortfall
	var auto_keep_sell_raw: int = auto_target_buy_raw

	# 自動買價上限（BigFrac，向下取整至分）
	var max_buy_bf: Array = BigFrac.zero()
	if daily_input_raw > 0:
		if has_input_be and BigFrac.sign_of(max_input_be) > 0:
			var ws_cap: Array = BigFrac.mul(base_px_bf, _auto_buy_workshop_max_base_ratio)
			max_buy_bf = BigFrac.min_val(max_input_be, ws_cap)
	elif build_shortfall_raw > 0:
		max_buy_bf = BigFrac.mul(base_px_bf, _auto_buy_construction_max_base_ratio)
	else:
		max_buy_bf = BigFrac.mul(base_px_bf, _auto_buy_stockpile_max_base_ratio)

	var auto_max_buy_price_raw: int = 0
	if BigFrac.sign_of(max_buy_bf) > 0:
		auto_max_buy_price_raw = maxi(
			0,
			Pricing.big_frac_to_money_raw(max_buy_bf, _money_scale, FixedPoint.MoneyRounding.CITY_PAYS)
		)

	# 自動賣價下限（BigFrac，向上取整至分）
	var min_sell_bf: Array = BigFrac.zero()
	if BigFrac.sign_of(one_minus_t) > 0:
		if daily_output_raw > 0:
			var out_qty_frac: Array = BigFrac.make_ints(daily_output_raw, _qty_scale)
			var unit_wr: Array = BigFrac.div(sum_out_wr, out_qty_frac)
			# 避免對無投入或已資本化之自家工坊成品雙重計入倉庫均價成本
			var unit_mat: Array = BigFrac.div(sum_out_recipe_mat_with_tax, out_qty_frac)
			var raw_min_out: Array = BigFrac.div(BigFrac.add(unit_mat, unit_wr), one_minus_t)
			if BigFrac.sign_of(raw_min_out) > 0:
				min_sell_bf = raw_min_out
		elif stock_raw > 0 and wh_total_cost_raw > 0:
			var wh_unit_cost: Array = BigFrac.make(
				BigInt.mul_ints([wh_total_cost_raw, _qty_scale]),
				BigInt.mul_ints([stock_raw, _money_scale])
			)
			var margin_mult: Array = BigFrac.add(one_bf, _auto_sell_consignment_min_margin_ratio)
			var raw_min_cons: Array = BigFrac.div(BigFrac.mul(wh_unit_cost, margin_mult), one_minus_t)
			if BigFrac.sign_of(raw_min_cons) > 0:
				min_sell_bf = raw_min_cons

		# 超量積壓消化：當庫存嚴重超過上限時，放寬保本／毛利下限至基準價指定比率
		if _auto_sell_glut_liquidation_enabled and stock_raw > 0 and BigFrac.sign_of(base_px_bf) > 0:
			var rule_d: Dictionary = get_rule(city_id, good_id)
			var eff_cap_units: int = int(rule_d.get("max_stock_cap", _default_max_stock_cap))
			if eff_cap_units <= 0:
				eff_cap_units = _default_max_stock_cap
			var glut_thr_raw: int = eff_cap_units * _auto_sell_glut_cap_multiplier * _qty_scale
			if eff_cap_units > 0 and stock_raw > glut_thr_raw:
				var glut_raw_min_bf: Array = BigFrac.div(BigFrac.mul(base_px_bf, _auto_sell_glut_min_base_ratio), one_minus_t)
				if BigFrac.sign_of(glut_raw_min_bf) > 0:
					if BigFrac.sign_of(min_sell_bf) <= 0 or BigFrac.cmp(glut_raw_min_bf, min_sell_bf) < 0:
						min_sell_bf = glut_raw_min_bf

	var auto_min_sell_price_raw: int = 0
	if BigFrac.sign_of(min_sell_bf) > 0:
		auto_min_sell_price_raw = maxi(
			0,
			Pricing.big_frac_to_money_raw(min_sell_bf, _money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
		)

	var max_pair: Array = BigFrac.to_text_pair(max_buy_bf)
	var min_pair: Array = BigFrac.to_text_pair(min_sell_bf)

	return {
		"daily_input_raw": daily_input_raw,
		"daily_output_raw": daily_output_raw,
		"build_shortfall_raw": build_shortfall_raw,
		"workshop_buffer_raw": workshop_buffer_raw,
		"auto_target_buy_raw": auto_target_buy_raw,
		"auto_keep_sell_raw": auto_keep_sell_raw,
		"auto_max_buy_price_raw": auto_max_buy_price_raw,
		"auto_max_buy_price_num": String(max_pair[0]),
		"auto_max_buy_price_den": String(max_pair[1]),
		"auto_min_sell_price_raw": auto_min_sell_price_raw,
		"auto_min_sell_price_num": String(min_pair[0]),
		"auto_min_sell_price_den": String(min_pair[1]),
		"market_price_raw": market_price_raw,
		"stock_raw": stock_raw,
		"active_workshop_count": input_ws_count + output_ws_count,
	}


static func _scaled_qty_raw(full_qty_raw: int, effective_max_workers: int, max_workers: int) -> int:
	if max_workers <= 0 or effective_max_workers <= 0 or full_qty_raw <= 0:
		return 0
	if effective_max_workers == max_workers:
		return full_qty_raw
	var q: int = Int128Math.mul_div_floor(full_qty_raw, effective_max_workers, max_workers)
	if Int128Math.last_error != "":
		Int128Math.take_error()
		return 0
	return q


func _workshop_daily_wage_bf(ws_obj: Object, eff_max_w: int, wages_by_class: Dictionary) -> Array:
	var wc: int = int(ws_obj.get("worker_class"))
	if eff_max_w <= 0 or not wages_by_class.has(wc):
		return BigFrac.zero()
	var w_bf: Array = _parse_bf_safe(wages_by_class[wc], 0, 1)
	return BigFrac.mul(w_bf, BigFrac.from_int(eff_max_w))


func _workshop_daily_rent_bf(
		ws_obj: Object,
		land_rent_enabled: bool,
		ws_land_rent_by_tier: Dictionary,
		ws_lr_mult: Array) -> Array:
	if not land_rent_enabled:
		return BigFrac.zero()
	var tier_val: int = int(ws_obj.get("tier"))
	var raw_rent: Variant = null
	if ws_land_rent_by_tier.has(tier_val):
		raw_rent = ws_land_rent_by_tier[tier_val]
	elif ws_land_rent_by_tier.has(str(tier_val)):
		raw_rent = ws_land_rent_by_tier[str(tier_val)]
	if raw_rent == null:
		return BigFrac.zero()
	return BigFrac.mul(_parse_bf_safe(raw_rent, 0, 1), ws_lr_mult)


func _compute_local_workshop_buffer_by_good(
		sim: Object,
		player_ref: Array) -> Dictionary:
	var out: Dictionary = {}
	if _auto_input_buffer_days <= 0:
		return out
	var daily_raw: Dictionary = {}
	for ws_v in sim.call("workshops"):
		if ws_v == null:
			continue
		if not _acct_eq(ws_v.owner_account as Array, player_ref):
			continue
		var max_w: int = int(ws_v.max_workers)
		var eff_max_w: int = int(ws_v.call("effective_max_workers"))
		if bool(ws_v.is_mothballed) or int(ws_v.active_workers) <= 0 or max_w <= 0 or eff_max_w <= 0:
			continue
		for pair_v in (ws_v.full_input_demands as Array):
			var pair: Array = pair_v as Array
			if pair.size() < 2:
				continue
			var ig: String = String(pair[0])
			var scaled_in_raw: int = _scaled_qty_raw(int(pair[1]), eff_max_w, max_w)
			if scaled_in_raw > 0:
				daily_raw[ig] = int(daily_raw.get(ig, 0)) + scaled_in_raw
	for ig_v in daily_raw:
		var ig_s: String = String(ig_v)
		out[ig_s] = int(daily_raw[ig_v]) * _auto_input_buffer_days
	return out


func _compute_local_build_shortfall_raw(
		world: Object,
		sim: Object,
		city_id: String,
		player_ref: Array,
		good_id: String) -> int:
	var total_short: int = 0
	var cm: Variant = sim.call("construction_manager")
	if cm != null:
		for proj_v in (cm as Object).call("list_projects"):
			var proj: Dictionary = proj_v as Dictionary
			if not _acct_eq(proj.get("owner_account", []) as Array, player_ref):
				continue
			if String(proj.get("status", "")) != Construction.STATUS_GATHERING_MATERIALS:
				continue
			for rp_v in (proj.get("required_materials", []) as Array):
				var rp: Array = rp_v as Array
				if rp.size() >= 2 and String(rp[0]) == good_id:
					var req_q: int = int(rp[1])
					var deliv_q: int = Construction.project_delivered_of(proj, good_id)
					total_short += maxi(0, req_q - deliv_q)

	var sb: Variant = world.call("shipbuilding_manager")
	if sb != null and bool((sb as Object).call("enabled")):
		for sb_status in [Shipbuilding.STATUS_PENDING, Shipbuilding.STATUS_GATHERING_MATERIALS]:
			var orders: Array = (sb as Object).call(
				"list_orders", city_id, player_ref, null, sb_status
			) as Array
			for ord_v in orders:
				var ord: Dictionary = ord_v as Dictionary
				var phys_req: Dictionary = ord.get("physical_required_raw", {}) as Dictionary
				if not phys_req.has(good_id):
					continue
				var req_s: int = int(phys_req[good_id])
				var recv_s: int = int((ord.get("physical_received_raw", {}) as Dictionary).get(good_id, 0))
				total_short += maxi(0, req_s - recv_s)
	return total_short


# ================================================================ 每日日終主結算（步驟 A / B / C）

func on_day_end(world: Object, day_index: int, _current_tick: int) -> Dictionary:
	if not _enabled or world == null:
		return {"ok": true, "ran": false}
	var led: Ledger = world.call("ledger") as Ledger
	if led == null:
		return {"ok": true, "ran": false}
	var players: Array = _find_player_accounts(led)
	if players.is_empty():
		return {"ok": true, "ran": false}

	var acc_eng: Variant = world.call("accounting_engine")
	var city_ids_raw: PackedStringArray = world.call("list_city_ids") as PackedStringArray
	var city_ids: Array[String] = []
	for cid_s in city_ids_raw:
		city_ids.append(String(cid_s))
	city_ids.sort()

	var summary: Dictionary = {
		"ok": true,
		"ran": true,
		"day_index": day_index,
		"shipbuilding_delivered_raw": 0,
		"buy_trades": 0,
		"buy_qty_raw": 0,
		"buy_spent_raw": 0,
		"sell_trades": 0,
		"sell_qty_raw": 0,
		"sell_net_raw": 0,
	}

	for p_v in players:
		var p_info: Dictionary = p_v as Dictionary
		var p_idx: int = int(p_info["idx"])
		var p_id: String = String(p_info["entity_id"])
		var p_ref: Array = p_info["ref"] as Array

		for city_id in city_ids:
			var sim_v: Variant = world.call("get_city", city_id)
			if sim_v == null:
				Int128Math.take_error()
				continue
			var sim: Object = sim_v as Object
			var mkt: Market = sim.call("market") as Market
			var bo_book: BuyOrders = sim.call("buy_order_book") as BuyOrders
			if mkt == null:
				continue

			var wh: Warehouse = world.call("get_player_warehouse", city_id, p_id) as Warehouse
			if Int128Math.last_error != "":
				Int128Math.take_error()
			if wh == null:
				# 無本號商棧備援：玩家工地可依追價上限直接向本地市場買料
				_run_no_warehouse_construction_direct_buy(world, sim, mkt, bo_book, led, acc_eng, city_id, p_idx, p_id, p_ref, day_index)
				continue

			# 步驟 A：本港商棧扣除工坊安全保留量後，自動原子交料至本港造船急單
			if _auto_supply_local_shipbuilding_from_warehouse and bo_book != null:
				var sb_deliv: int = _run_step_a_shipbuilding_supply(
					world, sim, mkt, bo_book, wh, acc_eng, city_id, p_idx, p_ref, day_index
				)
				summary["shipbuilding_delivered_raw"] = int(summary["shipbuilding_delivered_raw"]) + sb_deliv

			var city_rules: Dictionary = _rules_by_city.get(city_id, {}) as Dictionary if _rules_by_city.has(city_id) else {}
			var good_ids: Array = city_rules.keys()
			good_ids.sort()

			# 步驟 B：自動買入（守全局庫銀底線）
			if not city_rules.is_empty():
				for gid_v in good_ids:
					var gid: String = String(gid_v)
					var rule: Dictionary = city_rules[gid_v] as Dictionary
					if not bool(rule.get("buy_enabled", false)):
						continue
					var buy_res: Dictionary = _run_step_b_buy(
						world, mkt, wh, led, acc_eng, city_id, gid, rule, p_idx, p_id, p_ref, day_index
					)
					if int(buy_res.get("qty_raw", 0)) > 0:
						summary["buy_trades"] = int(summary["buy_trades"]) + 1
						summary["buy_qty_raw"] = int(summary["buy_qty_raw"]) + int(buy_res["qty_raw"])
						summary["buy_spent_raw"] = int(summary["buy_spent_raw"]) + int(buy_res["spent_raw"])

			# 步驟 B2：買入建材當日即時撥交本地等待中玩家工地
			if bo_book != null:
				_deliver_warehouse_surplus_to_player_projects(sim, bo_book, wh, acc_eng, p_ref)

			# 步驟 C：自動賣出（保留工坊與在建底倉，寄售無成本自動停售）
			if not city_rules.is_empty():
				for gid_v in good_ids:
					var gid: String = String(gid_v)
					var rule: Dictionary = city_rules[gid_v] as Dictionary
					if not bool(rule.get("sell_enabled", false)):
						continue
					var sell_res: Dictionary = _run_step_c_sell(
						world, mkt, wh, acc_eng, city_id, gid, rule, p_idx, p_id, p_ref, day_index
					)
					if int(sell_res.get("qty_raw", 0)) > 0:
						summary["sell_trades"] = int(summary["sell_trades"]) + 1
						summary["sell_qty_raw"] = int(summary["sell_qty_raw"]) + int(sell_res["qty_raw"])
						summary["sell_net_raw"] = int(summary["sell_net_raw"]) + int(sell_res["net_raw"])

	_last_summary = summary.duplicate()
	return summary


func _deliver_warehouse_surplus_to_player_projects(
		sim: Object,
		bo_book: BuyOrders,
		wh: Warehouse,
		acc_eng: Variant,
		pa_ref: Array) -> int:
	var cm: Variant = sim.call("construction_manager")
	if cm == null:
		return 0
	var cm_obj: Object = cm as Object
	var ws_reserve_by_good: Dictionary = _compute_local_workshop_buffer_by_good(sim, pa_ref)
	var delivered_total: int = 0
	var projects: Array = cm_obj.call("active_projects") as Array
	for proj_v in projects:
		var proj: Dictionary = proj_v as Dictionary
		if not _acct_eq(proj.get("owner_account", []) as Array, pa_ref):
			continue
		if String(proj.get("status", "")) != Construction.STATUS_GATHERING_MATERIALS:
			continue
		var pid: String = String(proj.get("project_id", ""))
		var is_housing: bool = String(proj.get("kind", "")) == Construction.KIND_HOUSING
		for rp_v in (proj.get("required_materials", []) as Array):
			var rp: Array = rp_v as Array
			if rp.size() < 2:
				continue
			var gid: String = String(rp[0])
			var req_q: int = int(rp[1])
			var deliv_q: int = Construction.project_delivered_of(proj, gid)
			var shortfall: int = maxi(0, req_q - deliv_q)
			if shortfall <= 0:
				continue
			var avail_wh: int = maxi(0, wh.quantity_of(gid) - int(ws_reserve_by_good.get(gid, 0)))
			var pull_raw: int = mini(avail_wh, shortfall)
			if pull_raw <= 0:
				continue
			var wd: Array = wh.withdraw_with_accounting(gid, pull_raw)
			if wd.is_empty() or Int128Math.last_error != "":
				Int128Math.take_error()
				continue
			var pulled_acct_raw: int = int(wd[1])
			var oid_v: Variant = Construction.project_buy_order_id_for(proj, gid)
			if oid_v != null and bo_book != null and bo_book.has_order(String(oid_v)):
				bo_book.reduce_order(String(oid_v), pull_raw)
			var r_deliv: Dictionary = cm_obj.call("receive_buy_order_delivery", pid, gid, pull_raw) as Dictionary
			sim.call("record_pending_construction_consumed", gid, pull_raw)
			if acc_eng != null and pulled_acct_raw > 0:
				(acc_eng as Object).call("record_construction_material_pull", pa_ref, pulled_acct_raw, is_housing)
			delivered_total += pull_raw
			if bool(r_deliv.get("ok", false)) and r_deliv.get("project", null) is Dictionary:
				proj = r_deliv["project"] as Dictionary
				if String(proj.get("status", "")) != Construction.STATUS_GATHERING_MATERIALS:
					break
	return delivered_total


func _run_no_warehouse_construction_direct_buy(
		_world: Object,
		sim: Object,
		mkt: Market,
		bo_book: BuyOrders,
		led: Ledger,
		acc_eng: Variant,
		city_id: String,
		player_idx: int,
		player_id: String,
		pa_ref: Array,
		day_index: int) -> int:
	var cm: Variant = sim.call("construction_manager")
	if cm == null:
		return 0
	var cm_obj: Object = cm as Object
	var waiting: Array = []
	for proj_v in (cm_obj.call("active_projects") as Array):
		var p: Dictionary = proj_v as Dictionary
		if _acct_eq(p.get("owner_account", []) as Array, pa_ref) and String(p.get("status", "")) == Construction.STATUS_GATHERING_MATERIALS:
			waiting.append(p)
	if waiting.is_empty():
		return 0
	var budget_raw: int = led.balance_of(player_idx) - _cash_reserve_floor_raw
	if budget_raw <= 0:
		return 0
	var bought_total: int = 0
	for proj_orig in waiting:
		var proj: Dictionary = proj_orig as Dictionary
		var pid: String = String(proj.get("project_id", ""))
		var is_housing: bool = String(proj.get("kind", "")) == Construction.KIND_HOUSING
		for rp_v in (proj.get("required_materials", []) as Array):
			if budget_raw <= 0:
				return bought_total
			var rp: Array = rp_v as Array
			if rp.size() < 2:
				continue
			var gid: String = String(rp[0])
			var req_q: int = int(rp[1])
			var deliv_q: int = Construction.project_delivered_of(proj, gid)
			var shortfall: int = maxi(0, req_q - deliv_q)
			if shortfall < _qty_scale:
				continue
			var base_px_if: PackedInt64Array = mkt.price_model.base_price_of(gid)
			var base_px_bf: Array = BigFrac.from_int_frac(base_px_if) if not base_px_if.is_empty() else BigFrac.zero()
			var max_buy_bf: Array = BigFrac.mul(base_px_bf, _auto_buy_construction_max_base_ratio)
			if max_buy_bf.is_empty() or BigFrac.sign_of(max_buy_bf) <= 0:
				continue
			var max_raw: int = mini(shortfall, mkt.max_buyable_quantity(gid))
			if max_raw < _qty_scale:
				continue
			var max_units: int = Int128Math.mul_div_floor(max_raw, 1, _qty_scale)
			if Int128Math.last_error != "" or max_units <= 0:
				Int128Math.take_error()
				continue
			var lo: int = 1
			var hi: int = max_units
			var best_u: int = 0
			while lo <= hi:
				var mid: int = lo + ((hi - lo) >> 1)
				var q_raw: int = mid * _qty_scale
				Int128Math.clear_error()
				var q: Dictionary = mkt.quote_buy(gid, q_raw, player_idx)
				if q.is_empty() or Int128Math.last_error != "":
					Int128Math.take_error()
					hi = mid - 1
					continue
				var gross_raw: int = int(q["trade_amount_raw"])
				var tax_raw: int = int(q["tax_amount_raw"])
				if gross_raw + tax_raw > budget_raw:
					hi = mid - 1
					continue
				var avg_px_bf: Array = BigFrac.make(BigInt.from_int(gross_raw), BigInt.mul_ints([mid, _money_scale]))
				if BigFrac.cmp(avg_px_bf, max_buy_bf) <= 0:
					best_u = mid
					lo = mid + 1
				else:
					hi = mid - 1
			if best_u <= 0:
				continue
			var buy_qty_raw: int = best_u * _qty_scale
			var temp_wh := Warehouse.new(Warehouse.OwnerType.PLAYER, city_id, "__direct_build__" + player_id, _qty_scale, _money_scale)
			Int128Math.clear_error()
			var receipt: Dictionary = mkt.buy_from_city(day_index, player_idx, gid, buy_qty_raw, temp_wh, null)
			if receipt.is_empty() or Int128Math.last_error != "":
				Int128Math.take_error()
				continue
			if acc_eng != null and receipt.has("accounting_events"):
				(acc_eng as Object).call("consume_events", receipt["accounting_events"] as Array)
			var rq: Dictionary = receipt["quote"] as Dictionary
			budget_raw += int(rq.get("net_cash_delta_raw", 0))
			var wd: Array = temp_wh.withdraw_with_accounting(gid, buy_qty_raw)
			if wd.is_empty() or Int128Math.last_error != "":
				Int128Math.take_error()
				continue
			var pulled_acct_raw: int = int(wd[1])
			var oid_v: Variant = Construction.project_buy_order_id_for(proj, gid)
			if oid_v != null and bo_book != null and bo_book.has_order(String(oid_v)):
				bo_book.reduce_order(String(oid_v), buy_qty_raw)
			var r_deliv: Dictionary = cm_obj.call("receive_buy_order_delivery", pid, gid, buy_qty_raw) as Dictionary
			sim.call("record_pending_construction_consumed", gid, buy_qty_raw)
			if acc_eng != null and pulled_acct_raw > 0:
				(acc_eng as Object).call("record_construction_material_pull", pa_ref, pulled_acct_raw, is_housing)
			bought_total += buy_qty_raw
			if bool(r_deliv.get("ok", false)) and r_deliv.get("project", null) is Dictionary:
				proj = r_deliv["project"] as Dictionary
				if String(proj.get("status", "")) != Construction.STATUS_GATHERING_MATERIALS:
					break
	return bought_total


func _run_step_a_shipbuilding_supply(
		world: Object,
		sim: Object,
		mkt: Market,
		bo_book: BuyOrders,
		wh: Warehouse,
		acc_eng: Variant,
		city_id: String,
		seller_idx: int,
		pa_ref: Array,
		round_idx: int) -> int:
	var sb: Variant = world.call("shipbuilding_manager")
	if sb == null or not bool((sb as Object).call("enabled")):
		return 0
	var orders: Array = (sb as Object).call(
		"list_orders", city_id, pa_ref, null, Shipbuilding.STATUS_GATHERING_MATERIALS
	) as Array
	if orders.is_empty():
		return 0

	var ws_reserve_by_good: Dictionary = _compute_local_workshop_buffer_by_good(sim, pa_ref)
	var total_delivered: int = 0

	for ord_v in orders:
		var order: Dictionary = ord_v as Dictionary
		var order_id: String = String(order.get("order_id", ""))
		if order_id.is_empty():
			continue
		var bo_ids_by_good: Dictionary = order.get("buy_order_ids_by_good", {}) as Dictionary
		if bo_ids_by_good.is_empty():
			continue
		var gids: Array = bo_ids_by_good.keys()
		gids.sort()
		for gid_v in gids:
			var gid: String = String(gid_v)
			var bo_id: String = String(bo_ids_by_good[gid_v])
			if bo_id.is_empty() or not bo_book.has_order(bo_id):
				continue
			var avail_wh: int = wh.quantity_of(gid)
			var reserve_raw: int = int(ws_reserve_by_good.get(gid, 0))
			var deliverable_wh: int = maxi(0, avail_wh - reserve_raw)
			if deliverable_wh <= 0:
				continue
			var cur_bo: Dictionary = bo_book.get_order(bo_id)
			if (
				String(cur_bo.get("purpose", "")) != BuyOrders.PURPOSE_SHIPBUILDING
				or String(cur_bo.get("target_id", "")) != order_id
				or String(cur_bo.get("good_id", "")) != gid
			):
				continue
			var bo_rem_raw: int = int(cur_bo.get("remaining_qty_raw", 0))
			var sb_rem_raw: int = Shipbuilding.order_remaining_material_raw(order, gid)
			var wh_q: int = mini(deliverable_wh, mini(bo_rem_raw, sb_rem_raw))
			if sb_rem_raw >= _qty_scale:
				wh_q = Int128Math.mul_div_floor(wh_q, 1, _qty_scale) * _qty_scale
			if wh_q <= 0:
				continue
			var buyer_ref: Array = cur_bo.get("owner_account", []) as Array
			if buyer_ref.size() != 2 or _acct_eq(buyer_ref, pa_ref):
				continue
			var buyer_type: int = Ledger.ACCOUNT_TYPE_VALUES.find(String(buyer_ref[0]))
			var buyer_idx: int = mkt.ledger.find_account(buyer_type, String(buyer_ref[1])) if buyer_type >= 0 else -1
			if buyer_idx < 0:
				continue

			Int128Math.clear_error()
			var quote_w: Dictionary = bo_book.quote_delivery(bo_id, wh_q, mkt, pa_ref)
			if quote_w.is_empty() or Int128Math.last_error != "":
				Int128Math.take_error()
				continue
			var buyer_bal_raw: int = mkt.ledger.balance_of(buyer_idx)
			if int(quote_w.get("gross_amount_raw", 0)) > buyer_bal_raw:
				if sb_rem_raw >= _qty_scale:
					var max_u_a: int = Int128Math.mul_div_floor(wh_q, 1, _qty_scale)
					var lo_a: int = 1
					var hi_a: int = max_u_a
					var best_u_a: int = 0
					var best_quote_a: Dictionary = {}
					while lo_a <= hi_a:
						var mid_a: int = lo_a + ((hi_a - lo_a) >> 1)
						var cq_raw: int = mid_a * _qty_scale
						Int128Math.clear_error()
						var cq: Dictionary = bo_book.quote_delivery(bo_id, cq_raw, mkt, pa_ref)
						if not cq.is_empty() and Int128Math.last_error == "" and int(cq.get("gross_amount_raw", 0)) <= buyer_bal_raw:
							best_u_a = mid_a
							best_quote_a = cq
							lo_a = mid_a + 1
						else:
							if Int128Math.last_error != "":
								Int128Math.take_error()
							hi_a = mid_a - 1
					if best_u_a <= 0:
						continue
					wh_q = best_u_a * _qty_scale
					quote_w = best_quote_a
				else:
					continue
			var gross_w: int = int(quote_w.get("gross_amount_raw", 0))
			var city_tax_w: int = int(quote_w.get("city_tax_raw", 0))
			var gov_tax_w: int = int(quote_w.get("gov_tax_raw", 0))
			var specs: Array = []
			if gross_w > 0:
				specs.append(Ledger.make_spec(
					Ledger.MoneyFlowCategory.MARKET_TRADE,
					buyer_idx,
					seller_idx,
					gross_w,
					Ledger.ExpenseNature.PASSIVE,
					BuyOrders.MEMO_BUY_ORDER + bo_id + BuyOrders.MEMO_SEP + gid
				))
			if city_tax_w > 0:
				specs.append(Ledger.make_spec(
					Ledger.MoneyFlowCategory.TRADE_TAX,
					seller_idx,
					mkt.city_tax_idx,
					city_tax_w,
					Ledger.ExpenseNature.PASSIVE,
					BuyOrders.MEMO_CITY_TAX + bo_id + BuyOrders.MEMO_SEP + gid
				))
			if gov_tax_w > 0:
				specs.append(Ledger.make_spec(
					Ledger.MoneyFlowCategory.TRADE_TAX,
					seller_idx,
					mkt.gov_idx,
					gov_tax_w,
					Ledger.ExpenseNature.PASSIVE,
					BuyOrders.MEMO_GOV_TAX + bo_id + BuyOrders.MEMO_SEP + gid
				))

			mkt.ledger.transfer_atomic(round_idx, specs)
			if Int128Math.last_error != "":
				Int128Math.take_error()
				continue
			var wd: Array = wh.withdraw_with_accounting(gid, wh_q)
			if wd.is_empty() or Int128Math.last_error != "":
				Int128Math.take_error()
				continue
			var seller_cogs_w: int = int(wd[1])
			var s_res: Dictionary = world.call("_on_shipbuilding_buy_order_delivery", order_id, gid, wh_q, gross_w) as Dictionary
			if Int128Math.last_error != "":
				Int128Math.take_error()
				continue
			sim.call("record_shipbuilding_consumed", gid, wh_q)
			bo_book.reduce_order(bo_id, wh_q)

			var pg_v: Variant = mkt.polity_governance()
			if pg_v != null and bool((pg_v as Object).call("enabled")):
				var base_tax_eq: int = FixedPoint.money_apply_rate(
					gross_w,
					mkt.trade_tax_rate[0],
					mkt.trade_tax_rate[1],
					FixedPoint.MoneyRounding.CITY_RECEIVES
				)
				if Int128Math.last_error != "":
					Int128Math.take_error()
				elif base_tax_eq > 0:
					(pg_v as Object).call("record_contribution", city_id, pa_ref, base_tax_eq, "buy_order_city_or_ship")

			var all_ev: Array = []
			if s_res.has("accounting_events"):
				all_ev.append_array(s_res["accounting_events"] as Array)
			all_ev.append({
				"kind": BuyOrders.EVENT_BUY_ORDER_DELIVERY,
				"order_purpose_is_construction": false,
				"order_purpose_is_shipbuilding": true,
				"buyer_account": [String(buyer_ref[0]), String(buyer_ref[1])],
				"seller_account": [String(pa_ref[0]), String(pa_ref[1])],
				"fleet_id": null,
				"city_account": [Ledger.ACCOUNT_TYPE_VALUES[mkt.ledger.account_type_of(mkt.city_tax_idx)], mkt.ledger.account_entity_of(mkt.city_tax_idx)],
				"gov_account": [Ledger.ACCOUNT_TYPE_VALUES[mkt.ledger.account_type_of(mkt.gov_idx)], mkt.ledger.account_entity_of(mkt.gov_idx)],
				"gross_amount_raw": gross_w,
				"city_tax_raw": city_tax_w,
				"gov_tax_raw": gov_tax_w,
				"seller_cogs_raw": seller_cogs_w,
				"construction_kind": null,
			})
			if acc_eng != null:
				(acc_eng as Object).call("consume_events", all_ev)
			mkt.ledger.assert_conservation()
			total_delivered += wh_q

	return total_delivered


func _run_step_b_buy(
		world: Object,
		mkt: Market,
		wh: Warehouse,
		led: Ledger,
		acc_eng: Variant,
		city_id: String,
		good_id: String,
		rule: Dictionary,
		player_idx: int,
		player_id: String,
		player_ref: Array,
		day_index: int) -> Dictionary:
	var player_cash_raw: int = led.balance_of(player_idx)
	var budget_raw: int = player_cash_raw - _cash_reserve_floor_raw
	if budget_raw <= 0:
		return {"qty_raw": 0, "spent_raw": 0}

	var metrics: Dictionary = _compute_city_good_metrics_for_player(world, city_id, good_id, player_id, player_ref)
	var target_raw: int = (
		int(metrics["auto_target_buy_raw"])
		if String(rule.get("buy_qty_mode", MODE_AUTO)) == MODE_AUTO
		else maxi(0, int(rule.get("buy_custom_target_raw", 0)))
	)
	var have_raw: int = int(metrics["stock_raw"])
	var cap_units: int = maxi(0, int(rule.get("max_stock_cap", _default_max_stock_cap)))
	var cap_raw: int = cap_units * _qty_scale if cap_units > 0 else 0
	var already_notified: bool = bool(rule.get("stock_cap_notified", false))
	if cap_raw > 0:
		if have_raw >= cap_raw:
			if not already_notified:
				_set_stock_cap_notified(city_id, good_id, true)
				_pending_stock_cap_notifications.append({
					"city_id": city_id,
					"good_id": good_id,
					"have_units": have_raw / _qty_scale,
					"cap_units": cap_units,
				})
			return {"qty_raw": 0, "spent_raw": 0}
		elif already_notified:
			_set_stock_cap_notified(city_id, good_id, false)
	var deficit_raw: int = target_raw - have_raw
	if cap_raw > 0:
		deficit_raw = mini(deficit_raw, cap_raw - have_raw)
	if deficit_raw <= 0:
		return {"qty_raw": 0, "spent_raw": 0}

	var max_buy_bf: Array
	if String(rule.get("buy_price_mode", MODE_AUTO)) == MODE_AUTO:
		max_buy_bf = BigFrac.from_text_pair([String(metrics["auto_max_buy_price_num"]), String(metrics["auto_max_buy_price_den"])])
	else:
		var custom_max_raw: int = maxi(0, int(rule.get("buy_custom_max_price_raw", 0)))
		max_buy_bf = BigFrac.make_ints(custom_max_raw, _money_scale)
	if max_buy_bf.is_empty() or BigFrac.sign_of(max_buy_bf) <= 0:
		return {"qty_raw": 0, "spent_raw": 0}

	var city_stock_raw: int = mkt.max_buyable_quantity(good_id)
	var max_raw: int = mini(deficit_raw, city_stock_raw)
	if max_raw < _qty_scale:
		return {"qty_raw": 0, "spent_raw": 0}

	var max_units: int = Int128Math.mul_div_floor(max_raw, 1, _qty_scale)
	if Int128Math.last_error != "" or max_units <= 0:
		Int128Math.take_error()
		return {"qty_raw": 0, "spent_raw": 0}

	var lo: int = 1
	var hi: int = max_units
	var best_u: int = 0
	while lo <= hi:
		var mid: int = lo + ((hi - lo) >> 1)
		var q_raw: int = mid * _qty_scale
		Int128Math.clear_error()
		var q: Dictionary = mkt.quote_buy(good_id, q_raw, player_idx)
		if q.is_empty() or Int128Math.last_error != "":
			Int128Math.take_error()
			hi = mid - 1
			continue
		var gross_raw: int = int(q["trade_amount_raw"])
		var tax_raw: int = int(q["tax_amount_raw"])
		var total_cost_raw: int = gross_raw + tax_raw
		if total_cost_raw > budget_raw:
			hi = mid - 1
			continue
		var avg_px_bf: Array = BigFrac.make(
			BigInt.from_int(gross_raw),
			BigInt.mul_ints([mid, _money_scale])
		)
		if BigFrac.cmp(avg_px_bf, max_buy_bf) <= 0:
			best_u = mid
			lo = mid + 1
		else:
			hi = mid - 1

	if best_u <= 0:
		return {"qty_raw": 0, "spent_raw": 0}

	var buy_qty_raw: int = best_u * _qty_scale
	Int128Math.clear_error()
	var receipt: Dictionary = mkt.buy_from_city(day_index, player_idx, good_id, buy_qty_raw, wh, null)
	if receipt.is_empty() or Int128Math.last_error != "":
		Int128Math.take_error()
		return {"qty_raw": 0, "spent_raw": 0}
	if acc_eng != null and receipt.has("accounting_events"):
		(acc_eng as Object).call("consume_events", receipt["accounting_events"] as Array)
	var after_raw: int = wh.quantity_of(good_id)
	if cap_raw > 0 and after_raw >= cap_raw and not already_notified:
		_set_stock_cap_notified(city_id, good_id, true)
		_pending_stock_cap_notifications.append({
			"city_id": city_id,
			"good_id": good_id,
			"have_units": after_raw / _qty_scale,
			"cap_units": cap_units,
		})
	var r_quote: Dictionary = receipt["quote"] as Dictionary
	return {
		"qty_raw": buy_qty_raw,
		"spent_raw": int(r_quote["trade_amount_raw"]) + int(r_quote["tax_amount_raw"]),
	}


func _set_stock_cap_notified(city_id: String, good_id: String, flag: bool) -> void:
	if not _rules_by_city.has(city_id):
		return
	var cmap: Dictionary = _rules_by_city[city_id] as Dictionary
	if not cmap.has(good_id):
		return
	var cur: Dictionary = cmap[good_id] as Dictionary
	cur["stock_cap_notified"] = flag
	cmap[good_id] = cur


func _run_step_c_sell(
		world: Object,
		mkt: Market,
		wh: Warehouse,
		acc_eng: Variant,
		city_id: String,
		good_id: String,
		rule: Dictionary,
		player_idx: int,
		player_id: String,
		player_ref: Array,
		day_index: int) -> Dictionary:
	var metrics: Dictionary = _compute_city_good_metrics_for_player(world, city_id, good_id, player_id, player_ref)
	var keep_raw: int = (
		int(metrics["auto_keep_sell_raw"])
		if String(rule.get("sell_keep_mode", MODE_AUTO)) == MODE_AUTO
		else maxi(0, int(rule.get("sell_custom_keep_raw", 0)))
	)
	var sellable_raw: int = int(metrics["stock_raw"]) - keep_raw
	if sellable_raw < _qty_scale:
		return {"qty_raw": 0, "net_raw": 0}

	var is_custom_px: bool = String(rule.get("sell_price_mode", MODE_AUTO)) == MODE_CUSTOM
	var min_sell_raw: int = (
		maxi(0, int(rule.get("sell_custom_min_price_raw", 0)))
		if is_custom_px
		else int(metrics["auto_min_sell_price_raw"])
	)
	if (not is_custom_px) and min_sell_raw <= 0:
		return {"qty_raw": 0, "net_raw": 0}

	var max_units: int = Int128Math.mul_div_floor(sellable_raw, 1, _qty_scale)
	if Int128Math.last_error != "" or max_units <= 0:
		Int128Math.take_error()
		return {"qty_raw": 0, "net_raw": 0}

	var lo: int = 1
	var hi: int = max_units
	var best_u: int = 0
	while lo <= hi:
		var mid: int = lo + ((hi - lo) >> 1)
		var q_raw: int = mid * _qty_scale
		Int128Math.clear_error()
		var q: Dictionary = mkt.quote_sell(good_id, q_raw, player_idx)
		if q.is_empty() or Int128Math.last_error != "":
			Int128Math.take_error()
			hi = mid - 1
			continue
		var gross_raw: int = int(q["trade_amount_raw"])
		var net_raw: int = int(q["net_cash_delta_raw"])
		var min_gross_big: PackedInt64Array = BigInt.mul_ints([mid, min_sell_raw])
		if net_raw > 0 and BigInt.cmp(BigInt.from_int(gross_raw), min_gross_big) >= 0:
			best_u = mid
			lo = mid + 1
		else:
			hi = mid - 1

	if best_u <= 0:
		return {"qty_raw": 0, "net_raw": 0}

	var sell_qty_raw: int = best_u * _qty_scale
	Int128Math.clear_error()
	var receipt: Dictionary = mkt.sell_to_city(day_index, player_idx, good_id, sell_qty_raw, wh, false)
	if receipt.is_empty() or Int128Math.last_error != "":
		Int128Math.take_error()
		return {"qty_raw": 0, "net_raw": 0}
	if acc_eng != null and receipt.has("accounting_events"):
		(acc_eng as Object).call("consume_events", receipt["accounting_events"] as Array)
	var r_quote: Dictionary = receipt["quote"] as Dictionary
	return {
		"qty_raw": sell_qty_raw,
		"net_raw": int(r_quote["net_cash_delta_raw"]),
	}


# ================================================================ 存讀檔

func to_save_dict() -> Dictionary:
	var rules_out: Dictionary = {}
	for cid_v in _rules_by_city:
		var cid: String = String(cid_v)
		var gmap_in: Dictionary = _rules_by_city[cid_v] as Dictionary
		var gmap_out: Dictionary = {}
		for gid_v in gmap_in:
			gmap_out[String(gid_v)] = (gmap_in[gid_v] as Dictionary).duplicate()
		rules_out[cid] = gmap_out
	return {
		"cash_reserve_floor_raw": _cash_reserve_floor_raw,
		"rules_by_city": rules_out,
		"last_summary": _last_summary.duplicate(true),
	}


func restore_save_dict(d: Dictionary) -> void:
	if d.has("cash_reserve_floor_raw"):
		_cash_reserve_floor_raw = maxi(0, int(d["cash_reserve_floor_raw"]))
	_rules_by_city.clear()
	var raw_rules: Variant = d.get("rules_by_city", null)
	if raw_rules is Dictionary:
		var rd: Dictionary = raw_rules as Dictionary
		for cid_v in rd:
			var cid: String = String(cid_v)
			if not (rd[cid_v] is Dictionary):
				continue
			var gmap_in: Dictionary = rd[cid_v] as Dictionary
			var gmap_out: Dictionary = {}
			for gid_v in gmap_in:
				if gmap_in[gid_v] is Dictionary:
					gmap_out[String(gid_v)] = _normalize_rule(gmap_in[gid_v] as Dictionary)
			if not gmap_out.is_empty():
				_rules_by_city[cid] = gmap_out
	if d.get("last_summary", null) is Dictionary:
		_last_summary = (d["last_summary"] as Dictionary).duplicate(true)


# ================================================================ 內部小工具

static func _acct_eq(a: Array, b: Array) -> bool:
	return a.size() == 2 and b.size() == 2 and String(a[0]) == String(b[0]) and String(a[1]) == String(b[1])


static func _find_player_accounts(led: Ledger) -> Array:
	var out: Array = []
	if led == null:
		return out
	var p_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	for i in range(led.account_count()):
		if led.account_type_of(i) == Ledger.AccountType.PLAYER:
			var eid: String = led.account_entity_of(i)
			out.append({
				"idx": i,
				"entity_id": eid,
				"ref": [p_str, eid],
			})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return String(a["entity_id"]) < String(b["entity_id"]))
	return out


static func _parse_bf_safe(v: Variant, num_def: int, den_def: int) -> Array:
	if v is Array and BigFrac.is_valid(v):
		return v as Array
	if v is Array and (v as Array).size() == 2:
		Int128Math.clear_error()
		var pr: Array = BigFrac.from_text_pair(v)
		if not pr.is_empty() and Int128Math.last_error == "":
			return pr
		Int128Math.take_error()
	if typeof(v) == TYPE_INT:
		return BigFrac.from_int(int(v))
	if typeof(v) == TYPE_STRING:
		var s: String = String(v).strip_edges()
		if not s.is_empty():
			var sep: String = char(47)
			var slash_pos: int = s.find(sep)
			if slash_pos >= 0:
				Int128Math.clear_error()
				var n_bi: PackedInt64Array = BigInt.from_text(s.substr(0, slash_pos).strip_edges())
				var d_bi: PackedInt64Array = BigInt.from_text(s.substr(slash_pos + 1).strip_edges())
				if Int128Math.last_error == "" and not n_bi.is_empty() and not d_bi.is_empty() and not BigInt.is_zero(d_bi):
					return BigFrac.make(n_bi, d_bi)
				Int128Math.take_error()
			else:
				Int128Math.clear_error()
				var pf: PackedInt64Array = FixedPoint.parse_decimal(s)
				if not pf.is_empty() and Int128Math.last_error == "":
					return BigFrac.from_int_frac(pf)
				Int128Math.take_error()
	return BigFrac.make_ints(num_def, den_def)
