extends RefCounted
## G27BA 雙軌 M&A 估值與產權收購引擎（純整數／BigFrac 零浮點）。
## 與 src/silver_sim/property_acquisition.py 1:1 對齊。

const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Int128Math = preload("res://core/num/int128_math.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Simulation = preload("res://core/economy/simulation.gd")
const Accounting = preload("res://core/economy/accounting.gd")

# ---------------------------------------------------------------- 預設常數（來源：G27BA 核定規格，零浮點）
const DEFAULT_DAYS_PER_YEAR: int = 360
const DEFAULT_ROLLING_WINDOW_DAYS: int = 30
const DEFAULT_PROTECTION_COOLDOWN_DAYS: int = 90
const DEFAULT_WORKSHOP_ZONE_RING: String = "city_outer"

const REJECT_TARGET_NOT_FOUND: String = "target_not_found"
const REJECT_INVALID_BUYER: String = "invalid_buyer"
const REJECT_TARGET_OWNED_BY_PLAYER: String = "target_owned_by_player"
const REJECT_SELF_ACQUISITION: String = "self_acquisition"
const REJECT_GOVERNOR_ASSET_PROTECTED: String = "governor_asset_protected"
const REJECT_PROTECTION_COOLDOWN: String = "protection_cooldown"
const REJECT_BUYER_WAREHOUSE_MISSING: String = "buyer_warehouse_missing"
const REJECT_STANDING_TIER_TOO_LOW: String = "standing_tier_too_low"
const REJECT_INSUFFICIENT_FUNDS: String = "insufficient_funds"

const VALUATION_BASIS_NAV_FLOOR: String = "nav_floor"
const VALUATION_BASIS_EARNINGS_MULTIPLE: String = "earnings_multiple"

const ACCT_CITY: String = "city"
const ACCT_CITY_LORD: String = "city_lord"
const ACCT_CITY_TREASURY: String = "city_treasury"
const ACCT_PLAYER: String = "player"
const ACCT_TRADER: String = "trader"
## 開發者審計開關（預設關閉；開啟時回傳 dict 附上含 port_id/property_kind/property_id/good_id/price_raw 之唯讀 accounting_events）。
static var audit_fields_enabled: bool = false


static func make_default_config() -> Dictionary:
	return {
		"days_per_year": DEFAULT_DAYS_PER_YEAR,
		"rolling_window_days": DEFAULT_ROLLING_WINDOW_DAYS,
		"protection_cooldown_days": DEFAULT_PROTECTION_COOLDOWN_DAYS,
		"zone_multipliers": {
			"inner_core": BigFrac.from_variant("1.50"),
			"city_outer": BigFrac.from_variant("1.25"),
			"suburb": BigFrac.from_variant("1.10"),
		},
		"workshop_shell_multipliers_by_tier": {
			1: BigFrac.from_variant("2.50"),
			2: BigFrac.from_variant("3.00"),
			3: BigFrac.from_variant("3.50"),
		},
		"workshop_ebitda_years_multiple": BigFrac.from_variant("1.00"),
		"housing_noi_years_multiple": BigFrac.from_variant("3.00"),
		"public_control_premium": BigFrac.from_variant("1.00"),
		"hostile_rival_control_premium": BigFrac.from_variant("1.30"),
		"protect_incumbent_governor_assets": true,
		"default_workshop_zone_ring": DEFAULT_WORKSHOP_ZONE_RING,
	}


static func parse_config(raw: Variant) -> Dictionary:
	var cfg: Dictionary = make_default_config()
	if not (raw is Dictionary):
		return cfg
	var d: Dictionary = raw as Dictionary
	if d.has("days_per_year"):
		cfg["days_per_year"] = int(d["days_per_year"])
	if d.has("rolling_window_days"):
		cfg["rolling_window_days"] = int(d["rolling_window_days"])
	if d.has("protection_cooldown_days"):
		cfg["protection_cooldown_days"] = int(d["protection_cooldown_days"])
	if d.get("zone_multipliers", null) is Dictionary:
		var zm: Dictionary = cfg["zone_multipliers"] as Dictionary
		var z_in: Dictionary = d["zone_multipliers"] as Dictionary
		for zk in z_in:
			zm[String(zk)] = _to_bf(z_in[zk])
	if d.get("workshop_shell_multipliers_by_tier", null) is Dictionary:
		var sm: Dictionary = cfg["workshop_shell_multipliers_by_tier"] as Dictionary
		var s_in: Dictionary = d["workshop_shell_multipliers_by_tier"] as Dictionary
		for sk in s_in:
			sm[int(String(sk))] = _to_bf(s_in[sk])
	if d.has("workshop_ebitda_years_multiple"):
		cfg["workshop_ebitda_years_multiple"] = _to_bf(d["workshop_ebitda_years_multiple"])
	if d.has("housing_noi_years_multiple"):
		cfg["housing_noi_years_multiple"] = _to_bf(d["housing_noi_years_multiple"])
	if d.has("public_control_premium"):
		cfg["public_control_premium"] = _to_bf(d["public_control_premium"])
	if d.has("hostile_rival_control_premium"):
		cfg["hostile_rival_control_premium"] = _to_bf(d["hostile_rival_control_premium"])
	if d.has("protect_incumbent_governor_assets"):
		cfg["protect_incumbent_governor_assets"] = bool(d["protect_incumbent_governor_assets"])
	if d.has("default_workshop_zone_ring"):
		cfg["default_workshop_zone_ring"] = String(d["default_workshop_zone_ring"])
	return cfg


static func _to_bf(v: Variant) -> Array:
	if v is Array and (v as Array).size() == 2 and (v as Array)[0] is PackedInt64Array:
		return v
	if v is PackedInt64Array and (v as PackedInt64Array).size() == 2:
		var p: PackedInt64Array = v
		return BigFrac.make_ints(p[0], p[1])
	return BigFrac.from_variant(v)


static func _ceil_div_bf(bf: Array) -> int:
	var num: PackedInt64Array = bf[0]
	var den: PackedInt64Array = bf[1]
	var sign_n: int = BigInt.sign_of(num)
	if sign_n >= 0:
		var adj: PackedInt64Array = BigInt.add(num, BigInt.sub(den, BigInt.from_int(1)))
		return BigInt.to_int(BigInt.floor_div(adj, den))
	return BigInt.to_int(BigInt.neg(BigInt.floor_div(BigInt.neg(num), den)))


static func _floor_div_bf(bf: Array) -> int:
	return BigInt.to_int(BigInt.floor_div(bf[0], bf[1]))


static func _ceil_div_big_int(num: PackedInt64Array, den: PackedInt64Array) -> int:
	if BigInt.sign_of(num) >= 0:
		var adj: PackedInt64Array = BigInt.add(num, BigInt.sub(den, BigInt.from_int(1)))
		return BigInt.to_int(BigInt.floor_div(adj, den))
	return BigInt.to_int(BigInt.neg(BigInt.floor_div(BigInt.neg(num), den)))


static func _is_public_seller(acct_ref: Array) -> bool:
	var t: String = String(acct_ref[0])
	return t == ACCT_CITY or t == ACCT_CITY_LORD or t == ACCT_CITY_TREASURY


static func _resolve_payee_account(city: Simulation, seller_ref: Array) -> Array:
	if _is_public_seller(seller_ref):
		return city.municipal_treasury_account()
	return [String(seller_ref[0]), String(seller_ref[1])]


static func _acct_eq(a: Variant, b: Variant) -> bool:
	if not (a is Array) or not (b is Array):
		return false
	var aa: Array = a
	var bb: Array = b
	if aa.size() < 2 or bb.size() < 2:
		return false
	return String(aa[0]) == String(bb[0]) and String(aa[1]) == String(bb[1])


static func _find_buyer_warehouse(city: Simulation, buyer_ref: Array, buyer_wh_ref: Variant = null) -> Array:
	var bt: String = String(buyer_ref[0])
	if bt != ACCT_PLAYER and bt != ACCT_TRADER:
		return []
	var wh_ref: Array = []
	if buyer_wh_ref is Array and (buyer_wh_ref as Array).size() == 3:
		wh_ref = [String(buyer_wh_ref[0]), String(buyer_wh_ref[1]), String(buyer_wh_ref[2])]
	else:
		wh_ref = [bt, city.city_id(), String(buyer_ref[1])]
	if String(wh_ref[1]) != city.city_id():
		return []
	if String(wh_ref[0]) != bt or String(wh_ref[2]) != String(buyer_ref[1]):
		return []
	var ot_int: int = Warehouse.OWNER_TYPE_VALUES.find(String(wh_ref[0]))
	if ot_int < 0:
		return []
	var prev_err: String = Int128Math.last_error
	if city.warehouse_registry().get_warehouse(ot_int, String(wh_ref[1]), String(wh_ref[2])) == null:
		if prev_err.is_empty():
			Int128Math.clear_error()
		return []
	return wh_ref


static func _compute_cooldown_remaining(current_day: int, completed_day: int, last_acquired_day: Variant, cooldown_days: int) -> int:
	var new_build_rem: int = cooldown_days - (current_day - completed_day) if completed_day > 0 else 0
	var acq_rem: int = cooldown_days - (current_day - int(last_acquired_day)) if last_acquired_day != null else 0
	var rem: int = maxi(new_build_rem, acq_rem)
	return rem if rem > 0 else 0


static func _compute_effective_materials_raw_frac(
		city: Simulation,
		materials: Dictionary,
		base_prices: Dictionary,
		money_scale: int,
		qty_scale: int) -> Array:
	var base_total: Array = BigFrac.zero()
	var live_total: Array = BigFrac.zero()
	var mkt = city.market()
	for gid_k in materials:
		var gid: String = String(gid_k)
		var q_raw: int = int(materials[gid_k])
		if q_raw <= 0:
			continue
		var q_bf: Array = BigFrac.make_ints(q_raw, qty_scale)
		var base_px: Array = _to_bf(base_prices[gid])
		var live_px: Array = mkt.price_model.price_at_big(gid, mkt.city_warehouse.quantity_of(gid), mkt._ref_of(gid), mkt.is_specialty(gid))
		if live_px.is_empty():
			live_px = base_px
		base_total = BigFrac.add(base_total, BigFrac.mul(q_bf, base_px))
		live_total = BigFrac.add(live_total, BigFrac.mul(q_bf, live_px))
	var eff: Array = base_total if BigFrac.cmp(base_total, live_total) >= 0 else live_total
	return BigFrac.mul(eff, BigFrac.from_int(money_scale))


static func _estimate_workshop_pro_forma_daily_ebitda_raw(city: Simulation, ws: Simulation.WorkshopState) -> int:
	var cfg: Dictionary = city.config()
	var m_scale: int = int(cfg["money_scale"])
	var q_scale: int = int(cfg["qty_scale"])
	var ws_lr_raw: int = 0
	if bool(cfg["land_rent_enabled"]) and not _acct_eq(ws.owner_account, city.municipal_treasury_account()):
		var w_lr_map: Dictionary = cfg["workshop_land_rent_by_tier"]
		var tier_rent: Array = w_lr_map.get(ws.tier, BigFrac.zero())
		ws_lr_raw = _ceil_div_bf(BigFrac.mul(tier_rent, BigFrac.from_int(m_scale)))

	if ws.is_mothballed or ws.active_workers <= 0 or ws.max_workers <= 0:
		return -ws_lr_raw

	var ratio: Array = BigFrac.make_ints(ws.active_workers, ws.max_workers)
	var out_scaled: Array = BigFrac.mul(BigFrac.from_int(ws.full_output_qty_raw), ratio)
	var act_out_raw: int = _floor_div_bf(out_scaled)
	var mkt = city.market()
	var out_val_raw: int = 0
	if act_out_raw > 0:
		var px_out: Array = mkt.price_model.price_at_big(ws.output_good_id, mkt.city_warehouse.quantity_of(ws.output_good_id), mkt._ref_of(ws.output_good_id), mkt.is_specialty(ws.output_good_id))
		if not px_out.is_empty():
			var out_num: PackedInt64Array = BigInt.mul(BigInt.mul(BigInt.from_int(act_out_raw), px_out[0]), BigInt.from_int(m_scale))
			var out_den: PackedInt64Array = BigInt.mul(px_out[1], BigInt.from_int(q_scale))
			out_val_raw = BigInt.to_int(BigInt.floor_div(out_num, out_den))

	var in_val_raw: int = 0
	for inp_v in ws.full_input_demands:
		var row: Array = inp_v
		var iq_full: int = int(row[1])
		if iq_full <= 0:
			continue
		var iq_raw: int = _floor_div_bf(BigFrac.mul(BigFrac.from_int(iq_full), ratio))
		if iq_raw <= 0:
			continue
		var in_gid: String = String(row[0])
		var px_in: Array = mkt.price_model.price_at_big(in_gid, mkt.city_warehouse.quantity_of(in_gid), mkt._ref_of(in_gid), mkt.is_specialty(in_gid))
		if not px_in.is_empty():
			var in_num: PackedInt64Array = BigInt.mul(BigInt.mul(BigInt.from_int(iq_raw), px_in[0]), BigInt.from_int(m_scale))
			var in_den: PackedInt64Array = BigInt.mul(px_in[1], BigInt.from_int(q_scale))
			in_val_raw += _ceil_div_big_int(in_num, in_den)

	var wages_map: Dictionary = cfg["wages_by_class"]
	var wage_bf: Array = BigFrac.mul(BigFrac.from_int(ws.active_workers), wages_map[ws.worker_class])
	var wage_raw: int = _floor_div_bf(BigFrac.mul(wage_bf, BigFrac.from_int(m_scale)))
	return out_val_raw - in_val_raw - wage_raw - ws_lr_raw


static func _check_common_eligibility(
		city: Simulation,
		cfg: Dictionary,
		buyer_ref: Array,
		seller_ref: Array,
		completed_day: int,
		last_acquired_day: Variant,
		current_day: int,
		governor_override: Variant,
		buyer_wh_ref: Variant,
		final_price_raw: int) -> Dictionary:
	var cd_rem: int = _compute_cooldown_remaining(current_day, completed_day, last_acquired_day, int(cfg["protection_cooldown_days"]))
	var bt: String = String(buyer_ref[0])
	if bt != ACCT_PLAYER and bt != ACCT_TRADER:
		return {"can_acquire": false, "reject_reason": REJECT_INVALID_BUYER, "cooldown_remaining_days": cd_rem}
	if String(seller_ref[0]) == ACCT_PLAYER:
		return {"can_acquire": false, "reject_reason": REJECT_TARGET_OWNED_BY_PLAYER, "cooldown_remaining_days": cd_rem}
	if _acct_eq(buyer_ref, seller_ref):
		return {"can_acquire": false, "reject_reason": REJECT_SELF_ACQUISITION, "cooldown_remaining_days": cd_rem}
	var eff_gov: Variant = city.governor_account() if governor_override == null else governor_override
	if bool(cfg["protect_incumbent_governor_assets"]) and eff_gov != null and _acct_eq(seller_ref, eff_gov):
		return {"can_acquire": false, "reject_reason": REJECT_GOVERNOR_ASSET_PROTECTED, "cooldown_remaining_days": cd_rem}
	if cd_rem > 0:
		return {"can_acquire": false, "reject_reason": REJECT_PROTECTION_COOLDOWN, "cooldown_remaining_days": cd_rem}
	if _find_buyer_warehouse(city, buyer_ref, buyer_wh_ref).is_empty():
		return {"can_acquire": false, "reject_reason": REJECT_BUYER_WAREHOUSE_MISSING, "cooldown_remaining_days": cd_rem}
	var led: Ledger = city.ledger()
	var b_idx: int = led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(bt), String(buyer_ref[1]))
	if b_idx < 0 or led.balance_of(b_idx) < final_price_raw:
		return {"can_acquire": false, "reject_reason": REJECT_INSUFFICIENT_FUNDS, "cooldown_remaining_days": cd_rem}
	return {"can_acquire": true, "reject_reason": "", "cooldown_remaining_days": 0}


static func _not_found_quote(kind: String, city: Simulation, target_id: String, buyer_ref: Array) -> Dictionary:
	return {
		"property_kind": kind,
		"city_id": city.city_id(),
		"target_id": target_id,
		"buyer_account": [String(buyer_ref[0]), String(buyer_ref[1])],
		"seller_account": null,
		"payee_account": null,
		"money_scale": int(city.config()["money_scale"]),
		"nav_value_raw": 0,
		"earnings_value_raw": 0,
		"annualized_profit_raw": 0,
		"recorded_days": 0,
		"valuation_basis": VALUATION_BASIS_NAV_FLOOR,
		"control_premium_applied": BigFrac.one(),
		"final_price_raw": 0,
		"can_acquire": false,
		"reject_reason": REJECT_TARGET_NOT_FOUND,
		"cooldown_remaining_days": 0,
		"zone_ring": "",
	}


static func _find_workshop(city: Simulation, ws_id: String) -> Simulation.WorkshopState:
	for ws_v in city.workshops():
		var ws: Simulation.WorkshopState = ws_v
		if ws.workshop_id == ws_id:
			return ws
	return null


static func _find_housing(city: Simulation, b_id: String) -> Simulation.HousingBuildingSpec:
	for hb_v in city.housing_buildings():
		var hb: Simulation.HousingBuildingSpec = hb_v
		if hb.building_id == b_id:
			return hb
	return null


static func _player_owned_rejected_quote(
		kind: String,
		city: Simulation,
		target_id: String,
		buyer_ref: Array,
		seller_ref: Array,
		completed_day: int,
		last_acquired_day: Variant,
		current_day: int,
		cooldown_days: int) -> Dictionary:
	var cd_rem: int = _compute_cooldown_remaining(current_day, completed_day, last_acquired_day, cooldown_days)
	return {
		"property_kind": kind,
		"city_id": city.city_id(),
		"target_id": target_id,
		"buyer_account": [String(buyer_ref[0]), String(buyer_ref[1])],
		"seller_account": [String(seller_ref[0]), String(seller_ref[1])],
		"payee_account": [String(seller_ref[0]), String(seller_ref[1])],
		"money_scale": int(city.config()["money_scale"]),
		"nav_value_raw": 0,
		"earnings_value_raw": 0,
		"annualized_profit_raw": 0,
		"recorded_days": 0,
		"valuation_basis": VALUATION_BASIS_NAV_FLOOR,
		"control_premium_applied": BigFrac.one(),
		"final_price_raw": 0,
		"can_acquire": false,
		"reject_reason": REJECT_TARGET_OWNED_BY_PLAYER,
		"cooldown_remaining_days": cd_rem,
		"zone_ring": "",
	}


static func quote_workshop_acquisition(params: Dictionary) -> Dictionary:
	var city: Simulation = params["city"]
	var ws_id: String = String(params["workshop_id"])
	var buyer_ref: Array = params["buyer_account"]
	var materials: Dictionary = params["materials"]
	var base_prices: Dictionary = params["base_prices"]
	var cash_ratio: Array = _to_bf(params["cash_cost_ratio"])
	var cfg: Dictionary = params.get("config", make_default_config())
	var eff_day: int = int(params.get("current_day", city.current_round()))
	var gov_override: Variant = params.get("governor_account", null)
	var buyer_wh_ref: Variant = params.get("buyer_warehouse_id", null)

	var ws: Simulation.WorkshopState = _find_workshop(city, ws_id)
	if ws == null:
		return _not_found_quote("workshop", city, ws_id, buyer_ref)

	# 永久硬紅線：任何買方（含 AI/TRADER）皆嚴禁對玩家工坊進行估值、出價或併購
	if ws.owner_account.size() >= 2 and String(ws.owner_account[0]) == ACCT_PLAYER:
		return _player_owned_rejected_quote(
			"workshop", city, ws_id, buyer_ref, ws.owner_account,
			ws.completed_day, ws.last_acquired_day, eff_day, int(cfg["protection_cooldown_days"])
		)

	var m_scale: int = int(city.config()["money_scale"])
	var q_scale: int = int(city.config()["qty_scale"])
	var def_zone: String = String(cfg["default_workshop_zone_ring"])
	var eff_zone: String = String(params.get("zone_ring", def_zone))
	var z_mults: Dictionary = cfg["zone_multipliers"]
	var zone_mult: Array = _to_bf(z_mults.get(eff_zone, z_mults.get(def_zone, BigFrac.one())))
	var sh_mults: Dictionary = cfg["workshop_shell_multipliers_by_tier"]
	var shell_mult: Array = _to_bf(sh_mults.get(ws.tier, BigFrac.from_variant("2.50")))

	var eff_mat_bf: Array = _compute_effective_materials_raw_frac(city, materials, base_prices, m_scale, q_scale)
	var repl_bf: Array = BigFrac.mul(eff_mat_bf, BigFrac.add(BigFrac.one(), cash_ratio))
	var nav_bf: Array = BigFrac.mul(BigFrac.mul(repl_bf, shell_mult), zone_mult)

	var roll: Dictionary = city.get_workshop_rolling_ebitda(ws_id)
	var rec_days: int = int(roll["recorded_days"])
	var days_yr: int = int(cfg["days_per_year"])
	var ann_bf: Array
	if rec_days > 0:
		ann_bf = BigFrac.make_ints(int(roll["sum_profit_raw"]) * days_yr, rec_days)
	else:
		ann_bf = BigFrac.from_int(_estimate_workshop_pro_forma_daily_ebitda_raw(city, ws) * days_yr)

	var earn_bf: Array = BigFrac.zero()
	if BigFrac.sign_of(ann_bf) > 0:
		earn_bf = BigFrac.mul(ann_bf, _to_bf(cfg["workshop_ebitda_years_multiple"]))

	var basis: String = VALUATION_BASIS_NAV_FLOOR
	var base_val_bf: Array = nav_bf
	if BigFrac.cmp(earn_bf, nav_bf) > 0:
		basis = VALUATION_BASIS_EARNINGS_MULTIPLE
		base_val_bf = earn_bf

	var seller_ref: Array = [String(ws.owner_account[0]), String(ws.owner_account[1])]
	var payee_ref: Array = _resolve_payee_account(city, seller_ref)
	var premium: Array = _to_bf(cfg["hostile_rival_control_premium"] if String(seller_ref[0]) == ACCT_TRADER else cfg["public_control_premium"])
	var final_price_raw: int = _ceil_div_bf(BigFrac.mul(base_val_bf, premium))

	var elig: Dictionary = _check_common_eligibility(
		city, cfg, buyer_ref, seller_ref, ws.completed_day, ws.last_acquired_day,
		eff_day, gov_override, buyer_wh_ref, final_price_raw
	)

	return {
		"property_kind": "workshop",
		"city_id": city.city_id(),
		"target_id": ws_id,
		"buyer_account": [String(buyer_ref[0]), String(buyer_ref[1])],
		"seller_account": seller_ref,
		"payee_account": payee_ref,
		"money_scale": m_scale,
		"nav_value_raw": _ceil_div_bf(nav_bf),
		"earnings_value_raw": _ceil_div_bf(earn_bf),
		"annualized_profit_raw": _floor_div_bf(ann_bf),
		"recorded_days": rec_days,
		"valuation_basis": basis,
		"control_premium_applied": premium,
		"final_price_raw": final_price_raw,
		"can_acquire": bool(elig["can_acquire"]),
		"reject_reason": String(elig["reject_reason"]),
		"cooldown_remaining_days": int(elig["cooldown_remaining_days"]),
		"zone_ring": eff_zone,
	}


static func quote_housing_acquisition(params: Dictionary) -> Dictionary:
	var city: Simulation = params["city"]
	var b_id: String = String(params["building_id"])
	var buyer_ref: Array = params["buyer_account"]
	var materials: Dictionary = params["materials"]
	var base_prices: Dictionary = params["base_prices"]
	var cash_ratio: Array = _to_bf(params["cash_cost_ratio"])
	var cfg: Dictionary = params.get("config", make_default_config())
	var eff_day: int = int(params.get("current_day", city.current_round()))
	var gov_override: Variant = params.get("governor_account", null)
	var buyer_wh_ref: Variant = params.get("buyer_warehouse_id", null)

	var hb: Simulation.HousingBuildingSpec = _find_housing(city, b_id)
	if hb == null:
		return _not_found_quote("housing", city, b_id, buyer_ref)

	# 永久硬紅線：任何買方（含 AI/TRADER）皆嚴禁對玩家民宅進行估值、出價或併購
	if hb.owner_account.size() >= 2 and String(hb.owner_account[0]) == ACCT_PLAYER:
		return _player_owned_rejected_quote(
			"housing", city, b_id, buyer_ref, hb.owner_account,
			hb.completed_day, hb.last_acquired_day, eff_day, int(cfg["protection_cooldown_days"])
		)

	var m_scale: int = int(city.config()["money_scale"])
	var q_scale: int = int(city.config()["qty_scale"])
	var def_zone: String = String(cfg["default_workshop_zone_ring"])
	var eff_zone: String = Simulation.resolve_housing_zone_ring(hb, city.config()["housing_zone_scores"])
	var z_mults: Dictionary = cfg["zone_multipliers"]
	var zone_mult: Array = _to_bf(z_mults.get(eff_zone, z_mults.get(def_zone, BigFrac.one())))

	var eff_mat_bf: Array = _compute_effective_materials_raw_frac(city, materials, base_prices, m_scale, q_scale)
	var repl_bf: Array = BigFrac.mul(eff_mat_bf, BigFrac.add(BigFrac.one(), cash_ratio))
	var nav_bf: Array = BigFrac.mul(repl_bf, zone_mult)

	var roll: Dictionary = city.get_housing_rolling_noi(b_id)
	var rec_days: int = int(roll["recorded_days"])
	var days_yr: int = int(cfg["days_per_year"])
	var ann_bf: Array
	if rec_days > 0:
		ann_bf = BigFrac.make_ints(int(roll["sum_profit_raw"]) * days_yr, rec_days)
	else:
		var noi_map: Dictionary = city.compute_housing_daily_noi_by_building()
		ann_bf = BigFrac.from_int(int(noi_map.get(b_id, 0)) * days_yr)

	var earn_bf: Array = BigFrac.zero()
	if BigFrac.sign_of(ann_bf) > 0:
		earn_bf = BigFrac.mul(ann_bf, _to_bf(cfg["housing_noi_years_multiple"]))

	var basis: String = VALUATION_BASIS_NAV_FLOOR
	var base_val_bf: Array = nav_bf
	if BigFrac.cmp(earn_bf, nav_bf) > 0:
		basis = VALUATION_BASIS_EARNINGS_MULTIPLE
		base_val_bf = earn_bf

	var seller_ref: Array = [String(hb.owner_account[0]), String(hb.owner_account[1])]
	var payee_ref: Array = _resolve_payee_account(city, seller_ref)
	var premium: Array = _to_bf(cfg["hostile_rival_control_premium"] if String(seller_ref[0]) == ACCT_TRADER else cfg["public_control_premium"])
	var final_price_raw: int = _ceil_div_bf(BigFrac.mul(base_val_bf, premium))

	var elig: Dictionary = _check_common_eligibility(
		city, cfg, buyer_ref, seller_ref, hb.completed_day, hb.last_acquired_day,
		eff_day, gov_override, buyer_wh_ref, final_price_raw
	)

	return {
		"property_kind": "housing",
		"city_id": city.city_id(),
		"target_id": b_id,
		"buyer_account": [String(buyer_ref[0]), String(buyer_ref[1])],
		"seller_account": seller_ref,
		"payee_account": payee_ref,
		"money_scale": m_scale,
		"nav_value_raw": _ceil_div_bf(nav_bf),
		"earnings_value_raw": _ceil_div_bf(earn_bf),
		"annualized_profit_raw": _floor_div_bf(ann_bf),
		"recorded_days": rec_days,
		"valuation_basis": basis,
		"control_premium_applied": premium,
		"final_price_raw": final_price_raw,
		"can_acquire": bool(elig["can_acquire"]),
		"reject_reason": String(elig["reject_reason"]),
		"cooldown_remaining_days": int(elig["cooldown_remaining_days"]),
		"zone_ring": eff_zone,
	}


static func execute_workshop_acquisition(params: Dictionary) -> Dictionary:
	var city: Simulation = params["city"]
	var ws_id: String = String(params["workshop_id"])
	var buyer_ref: Array = params["buyer_account"]
	var eff_day: int = int(params.get("current_day", city.current_round()))
	var quote: Dictionary = quote_workshop_acquisition(params)
	if not bool(quote["can_acquire"]):
		return {"ok": false, "error": String(quote["reject_reason"]), "quote": quote}

	var buyer_wh_ref: Array = _find_buyer_warehouse(city, buyer_ref, params.get("buyer_warehouse_id", null))
	if buyer_wh_ref.is_empty():
		return {"ok": false, "error": REJECT_BUYER_WAREHOUSE_MISSING, "quote": quote}

	var led: Ledger = city.ledger()
	var b_idx: int = led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(buyer_ref[0])), String(buyer_ref[1]))
	var payee_ref: Array = quote["payee_account"]
	var p_idx: int = led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(payee_ref[0])), String(payee_ref[1]))
	var final_raw: int = int(quote["final_price_raw"])
	var memo: String = "property_acquisition:workshop:%s:%s" % [city.city_id(), ws_id]
	Int128Math.clear_error()
	var tx_res: int = led.transfer(eff_day, Ledger.make_spec(
		Ledger.MoneyFlowCategory.PROPERTY_ACQUISITION, b_idx, p_idx, final_raw, Ledger.ExpenseNature.ACTIVE, memo
	))
	if tx_res < 0:
		return {"ok": false, "error": Int128Math.take_error(), "quote": quote}

	var acct_eng: Variant = params.get("accounting_engine", null)
	if acct_eng != null:
		(acct_eng as Accounting).record_property_acquisition(buyer_ref, payee_ref, final_raw)

	var ws_obj: Simulation.WorkshopState = _find_workshop(city, ws_id)
	var ws_good_id: String = String(ws_obj.output_good_id) if ws_obj != null else ""
	var tr_res: Dictionary = city.transfer_workshop_ownership(ws_id, buyer_ref, buyer_wh_ref, eff_day)
	if not bool(tr_res.get("ok", false)):
		return {"ok": false, "error": String(tr_res.get("error", "")), "quote": quote}

	var out_ws: Dictionary = {
		"ok": true,
		"error": "",
		"quote": quote,
		"payee_account": payee_ref,
		"final_price_raw": final_raw,
		"memo": memo,
	}
	if audit_fields_enabled:
		out_ws["accounting_events"] = [{
			"kind": Accounting.EVENT_PROPERTY_ACQUISITION,
			"city_id": city.city_id(),
			"port_id": city.city_id(),
			"property_kind": "workshop",
			"property_id": ws_id,
			"good_id": ws_good_id,
			"buyer_account": [String(buyer_ref[0]), String(buyer_ref[1])],
			"seller_account": [String(payee_ref[0]), String(payee_ref[1])],
			"amount_raw": final_raw,
			"price_raw": final_raw,
		}]
	return out_ws


static func execute_housing_acquisition(params: Dictionary) -> Dictionary:
	var city: Simulation = params["city"]
	var b_id: String = String(params["building_id"])
	var buyer_ref: Array = params["buyer_account"]
	var eff_day: int = int(params.get("current_day", city.current_round()))
	var quote: Dictionary = quote_housing_acquisition(params)
	if not bool(quote["can_acquire"]):
		return {"ok": false, "error": String(quote["reject_reason"]), "quote": quote}

	var led: Ledger = city.ledger()
	var b_idx: int = led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(buyer_ref[0])), String(buyer_ref[1]))
	var payee_ref: Array = quote["payee_account"]
	var p_idx: int = led.find_account(Ledger.ACCOUNT_TYPE_VALUES.find(String(payee_ref[0])), String(payee_ref[1]))
	var final_raw: int = int(quote["final_price_raw"])
	var memo: String = "property_acquisition:housing:%s:%s" % [city.city_id(), b_id]
	Int128Math.clear_error()
	var tx_res: int = led.transfer(eff_day, Ledger.make_spec(
		Ledger.MoneyFlowCategory.PROPERTY_ACQUISITION, b_idx, p_idx, final_raw, Ledger.ExpenseNature.ACTIVE, memo
	))
	if tx_res < 0:
		return {"ok": false, "error": Int128Math.take_error(), "quote": quote}

	var acct_eng: Variant = params.get("accounting_engine", null)
	if acct_eng != null:
		(acct_eng as Accounting).record_property_acquisition(buyer_ref, payee_ref, final_raw)

	var tr_res: Dictionary = city.transfer_housing_ownership(b_id, buyer_ref, eff_day)
	if not bool(tr_res.get("ok", false)):
		return {"ok": false, "error": String(tr_res.get("error", "")), "quote": quote}

	var out_hs: Dictionary = {
		"ok": true,
		"error": "",
		"quote": quote,
		"payee_account": payee_ref,
		"final_price_raw": final_raw,
		"memo": memo,
	}
	if audit_fields_enabled:
		out_hs["accounting_events"] = [{
			"kind": Accounting.EVENT_PROPERTY_ACQUISITION,
			"city_id": city.city_id(),
			"port_id": city.city_id(),
			"property_kind": "housing",
			"property_id": b_id,
			"good_id": "",
			"buyer_account": [String(buyer_ref[0]), String(buyer_ref[1])],
			"seller_account": [String(payee_ref[0]), String(payee_ref[1])],
			"amount_raw": final_raw,
			"price_raw": final_raw,
		}]
	return out_hs
