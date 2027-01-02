extends RefCounted
## Layer 8 真實世界總組裝器：自通過驗證之 WorldDataBundle 建構完整 16 城世界與全部系統模組。
## 對應 src/silver_sim/world_data.py L4497–L5528（build_world_from_data）：
##   - 支援全部 10 項執行期 overrides（含獨立公庫／地租、造船、船損、駁船、牙行與種子覆寫）
##   - 嚴格保持帳戶註冊順序、冷啟動庫存單價、三圈配額與獨立會計初始基準與 Python 100% 一致
##   - 單向依賴 world_data_loader / world_data_validator / world.gd，全核心零循環 preload

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")

const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const WarehouseRegistry = preload("res://core/economy/warehouse_registry.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Population = preload("res://core/economy/population.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const Construction = preload("res://core/economy/construction.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const CityExpansion = preload("res://core/economy/city_expansion.gd")

const SeaChart = preload("res://core/world/sea_chart.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")
const WorldDataValidator = preload("res://core/world/world_data_validator.gd")
const World = preload("res://core/world/world.gd")
const PortProjects = preload("res://core/world/port_projects.gd")
const PlayerIndustryRules = preload("res://core/world/player_industry_rules.gd")
const MunicipalRules = preload("res://core/world/municipal_rules.gd")
const MunicipalGovernance = preload("res://core/world/municipal_governance.gd")
const MaritimeNetwork = preload("res://core/world/maritime_network.gd")
const PolityGovernance = preload("res://core/world/polity_governance.gd")
const OfficialProcurement = preload("res://core/world/official_procurement.gd")
const Tavern = preload("res://core/world/tavern.gd")
const NavalCombat = preload("res://core/world/naval_combat.gd")
const PirateDirector = preload("res://core/world/pirate_director.gd")

const Fleet = preload("res://core/shipping/fleet.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const BrokerIntel = preload("res://core/shipping/broker_intel.gd")
const BrokerMacroStats = preload("res://core/shipping/broker_macro_stats.gd")
const TraderAdvisor = preload("res://core/shipping/trader_advisor.gd")
const TraderAI = preload("res://core/shipping/trader_ai.gd")
const OfficialStapleService = preload("res://core/shipping/official_staple_service.gd")
const RivalFleetEvolver = preload("res://core/shipping/rival_fleet_evolver.gd")
const HullRepair = preload("res://core/shipping/hull_repair.gd")
const HullRepairManager = preload("res://core/shipping/hull_repair_manager.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"

## 預設船塢／駁船專戶實體識別碼與海況／分潤常數（來源：world_data.py 規格已定）。
const DEFAULT_DOCKYARD_ENTITY_ID: String = "world_dockyard"
const DEFAULT_LIGHTERAGE_ENTITY_ID: String = "world_lighterage"
const DEFAULT_MULT_NUM: int = 1
const DEFAULT_MULT_DEN: int = 1
const ZERO_NUM: int = 0
const DEFAULT_DAY_ZERO_TICK: int = 0
const HOUSING_RING_INNER: String = "inner_core"
const HOUSING_RING_OUTER: String = "city_outer"
const HOUSING_RING_SUBURB: String = "suburb"
const ACCT_SEP: String = ":"
const FRAC_NUM_POS: int = 0
const FRAC_DEN_POS: int = 1


# ---------------------------------------------------------------- 共用轉換輔助

static func _fail_res(err: String) -> Dictionary:
	return {"ok": false, "error": err if not err.is_empty() else ERR_VALUE}


static func _fail_from_state() -> Dictionary:
	var e: String = Int128Math.take_error()
	return _fail_res(e if not e.is_empty() else ERR_VALUE)


static func _to_big_frac(v: Variant) -> Array:
	if v is Array:
		var a: Array = v
		if BigFrac.is_valid(a):
			return a
		if a.size() == 2 and typeof(a[FRAC_NUM_POS]) == TYPE_INT and typeof(a[FRAC_DEN_POS]) == TYPE_INT:
			return BigFrac.make_ints(int(a[FRAC_NUM_POS]), int(a[FRAC_DEN_POS]))
	if v is PackedInt64Array:
		var p: PackedInt64Array = v
		if IntFrac.is_valid(p):
			return BigFrac.from_int_frac(p)
	if typeof(v) == TYPE_INT:
		return BigFrac.from_int(int(v))
	if typeof(v) == TYPE_STRING:
		var pf: PackedInt64Array = FixedPoint.parse_decimal(String(v))
		if pf.is_empty():
			return []
		return BigFrac.from_int_frac(pf)
	Int128Math._fail(ERR_TYPE)
	return []


static func _bf_to_intfrac(bf_v: Variant) -> PackedInt64Array:
	if bf_v is PackedInt64Array and IntFrac.is_valid(bf_v as PackedInt64Array):
		return bf_v as PackedInt64Array
	var bf: Array = _to_big_frac(bf_v)
	if bf.is_empty():
		return PackedInt64Array()
	return Pricing.big_frac_to_intfrac(bf)


static func _qty_floor_raw(qty_bf: Array, qty_scale: int) -> int:
	var scaled: PackedInt64Array = BigInt.mul(qty_bf[FRAC_NUM_POS], BigInt.from_int(qty_scale))
	return BigInt.to_int(BigInt.floor_div(scaled, qty_bf[FRAC_DEN_POS]))


static func _qty_ceil_raw(qty_bf: Array, qty_scale: int) -> int:
	var scaled: PackedInt64Array = BigInt.mul(qty_bf[FRAC_NUM_POS], BigInt.from_int(qty_scale))
	return BigInt.to_int(BigInt.ceil_div(scaled, qty_bf[FRAC_DEN_POS]))


static func _acct_ref(acct_type: int, entity_id: String) -> Array:
	return [Ledger.ACCOUNT_TYPE_VALUES[acct_type], entity_id]


static func _ensure_account(ledger: Ledger, acct_type: int, entity_id: String, init_raw: int = 0) -> int:
	var idx: int = ledger.find_account(acct_type, entity_id)
	if idx >= 0:
		return idx
	return ledger.register_account(acct_type, entity_id, init_raw)


static func _resolve_override_acct(
		ledger: Ledger,
		acct_type_str: String,
		entity_id: String,
		dockyard_accounts: Dictionary,
		lighterage_accounts: Dictionary,
		city_accounts: Dictionary,
		gov_accounts: Dictionary,
		is_lighterage: bool) -> Array:
	var t_int: int = Ledger.ACCOUNT_TYPE_VALUES.find(acct_type_str)
	if t_int < 0:
		Int128Math._fail(ERR_VALUE)
		return []
	if t_int == Ledger.AccountType.MARS_POOL:
		return _acct_ref(Ledger.AccountType.MARS_POOL, Ledger.MARS_POOL_ENTITY_ID)
	if not is_lighterage and t_int == Ledger.AccountType.DOCKYARD and dockyard_accounts.has(entity_id):
		return (dockyard_accounts[entity_id] as Array).duplicate()
	if is_lighterage and t_int == Ledger.AccountType.LIGHTERAGE and lighterage_accounts.has(entity_id):
		return (lighterage_accounts[entity_id] as Array).duplicate()
	if t_int == Ledger.AccountType.CITY:
		if city_accounts.has(entity_id):
			return (city_accounts[entity_id] as Array).duplicate()
		return _acct_ref(Ledger.AccountType.CITY, entity_id)
	if t_int == Ledger.AccountType.GOV:
		if gov_accounts.has(entity_id):
			return (gov_accounts[entity_id] as Array).duplicate()
		return _acct_ref(Ledger.AccountType.GOV, entity_id)
	if _ensure_account(ledger, t_int, entity_id, 0) < 0:
		return []
	return _acct_ref(t_int, entity_id)


static func _ship_entry_to_intfrac_spec(entry: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k_v in entry:
		var k: String = String(k_v)
		if k == "build_materials":
			continue
		var v: Variant = entry[k_v]
		if v is Array and BigFrac.is_valid(v):
			var p: PackedInt64Array = Pricing.big_frac_to_intfrac(v as Array)
			if p.is_empty():
				return {}
			out[k] = p
		else:
			out[k] = v
	return out


# ---------------------------------------------------------------- 公開世界建構入口

## 解析宿敵總難度與三維度設定檔（1:1 對齊 world_data.py resolve_rival_3d_profile）。
static func resolve_rival_3d_profile(
		rt_raw: Dictionary,
		rival_difficulty_preset: String = "",
		rival_trade_fleet_profile: String = "",
		rival_industry_profile: String = "",
		rival_politics_profile: String = "",
		legacy_aggression_override: String = "") -> Dictionary:
	var merged: Dictionary = rt_raw.duplicate(true)
	var diff_presets_v: Variant = merged.get("difficulty_presets", null)
	var tf_profiles_v: Variant = merged.get("trade_fleet_profiles", null)
	var ind_profiles_v: Variant = merged.get("industry_profiles", null)
	var pol_profiles_v: Variant = merged.get("politics_profiles", null)

	if not (diff_presets_v is Dictionary) or (diff_presets_v as Dictionary).is_empty():
		var fb_diff: String = rival_difficulty_preset if not rival_difficulty_preset.is_empty() else String(merged.get("default_difficulty_preset", "standard"))
		return {
			"difficulty_preset": fb_diff,
			"trade_fleet_profile": rival_trade_fleet_profile,
			"industry_profile": rival_industry_profile,
			"politics_profile": rival_politics_profile,
			"merged": merged,
		}

	var diff_presets: Dictionary = diff_presets_v as Dictionary
	var def_diff: String = String(merged.get("default_difficulty_preset", "standard"))
	if not diff_presets.has(def_diff):
		var dkeys: Array = diff_presets.keys()
		dkeys.sort()
		def_diff = String(dkeys[0])

	var has_3d_override: bool = (
		not rival_difficulty_preset.is_empty()
		or not rival_trade_fleet_profile.is_empty()
		or not rival_industry_profile.is_empty()
		or not rival_politics_profile.is_empty()
	)
	var base_diff: String = def_diff
	if not rival_difficulty_preset.is_empty() and diff_presets.has(rival_difficulty_preset):
		base_diff = rival_difficulty_preset
	var base_entry: Dictionary = diff_presets.get(base_diff, {}) as Dictionary

	var eff_tf: String = String(base_entry.get("trade_fleet", ""))
	if not rival_trade_fleet_profile.is_empty() and tf_profiles_v is Dictionary and (tf_profiles_v as Dictionary).has(rival_trade_fleet_profile):
		eff_tf = rival_trade_fleet_profile
	var eff_ind: String = String(base_entry.get("industry", ""))
	if not rival_industry_profile.is_empty() and ind_profiles_v is Dictionary and (ind_profiles_v as Dictionary).has(rival_industry_profile):
		eff_ind = rival_industry_profile
	var eff_pol: String = String(base_entry.get("politics", ""))
	if not rival_politics_profile.is_empty() and pol_profiles_v is Dictionary and (pol_profiles_v as Dictionary).has(rival_politics_profile):
		eff_pol = rival_politics_profile

	var eff_diff: String = "custom"
	for dpid_v in diff_presets:
		var dpd: Variant = diff_presets[dpid_v]
		if dpd is Dictionary:
			var dd: Dictionary = dpd as Dictionary
			if (
				String(dd.get("trade_fleet", "")) == eff_tf
				and String(dd.get("industry", "")) == eff_ind
				and String(dd.get("politics", "")) == eff_pol
			):
				eff_diff = String(dpid_v)
				break

	if has_3d_override or legacy_aggression_override.is_empty():
		if tf_profiles_v is Dictionary and (tf_profiles_v as Dictionary).has(eff_tf):
			var tf_d: Dictionary = (tf_profiles_v as Dictionary)[eff_tf] as Dictionary
			for k in [
				"port_dwell_min_ticks", "port_dwell_max_ticks",
				"max_goods_per_dispatch", "initial_fleet_review_min_day_min", "initial_fleet_review_min_day_max",
				"fleet_review_interval_days",
				"max_orders_per_review", "max_fleets_general", "max_fleets_wealthy", "max_ships_per_fleet",
				"max_tramp_fleets", "liner_review_interval_days", "liner_empty_loop_replan_threshold",
				"max_concurrent_shipbuilding_orders_per_rival", "shipyard_queue_penalty_per_order",
				"shipyard_material_full_bonus", "shipyard_light_fallback_material_threshold_pct",
			]:
				if tf_d.has(k):
					merged[k] = tf_d[k]
		if ind_profiles_v is Dictionary and (ind_profiles_v as Dictionary).has(eff_ind):
			var ind_d: Dictionary = (ind_profiles_v as Dictionary)[eff_ind] as Dictionary
			for k in [
				"industrial_expansion_enabled", "industrial_review_interval_days",
				"max_warehouses_general", "max_warehouses_wealthy", "greenfield_max_workshops_per_city",
				"max_industrial_liner_fleets_general", "max_industrial_liner_fleets_wealthy",
				"liner_review_interval_days",
			]:
				if ind_d.has(k):
					merged[k] = ind_d[k]
		if pol_profiles_v is Dictionary and (pol_profiles_v as Dictionary).has(eff_pol):
			var pol_d: Dictionary = (pol_profiles_v as Dictionary)[eff_pol] as Dictionary
			for k in [
				"ai_governor_allow_tariff_hike", "ai_governor_max_workshop_land_rent_mult",
				"ai_governor_anti_rival_defense_enabled",
			]:
				if pol_d.has(k):
					merged[k] = pol_d[k]

	merged["difficulty_preset"] = eff_diff
	merged["trade_fleet_profile"] = eff_tf
	merged["industry_profile"] = eff_ind
	merged["politics_profile"] = eff_pol
	return {
		"difficulty_preset": eff_diff,
		"trade_fleet_profile": eff_tf,
		"industry_profile": eff_ind,
		"politics_profile": eff_pol,
		"merged": merged,
	}


static func load_and_build_world(data_dir: String = "", overrides: Dictionary = {}) -> Dictionary:
	var load_res: Dictionary = WorldDataLoader.load_world_data(data_dir)
	if not load_res.get("ok", false):
		return load_res
	return build_world_from_data(load_res["bundle"] as Dictionary, overrides)


static func build_world_from_data(bundle: Dictionary, overrides: Dictionary = {}) -> Dictionary:
	Int128Math.clear_error()
	var val_res: Dictionary = WorldDataValidator.assert_valid_world_data(bundle)
	if not val_res.get("ok", false):
		return val_res

	var rules: Dictionary = bundle["rules"]
	var world_map: Dictionary = bundle["world_map"]
	var consumption: Dictionary = bundle["consumption"]
	var money_scale: int = int(rules["money_scale"])
	var qty_scale: int = int(rules["qty_scale"])
	var ticks_per_day: int = int(rules["ticks_per_day"])

	var allow_neg_ov: Variant = overrides.get("trader_allow_negative_buy_override", null)
	var allow_neg_buy: bool = bool(rules["trader_allow_negative_buy"]) if allow_neg_ov == null else bool(allow_neg_ov)
	var seed_ov: Variant = overrides.get("seed_override", null)
	var effective_seed: int = int(rules["trader_initial_stagger_seed"]) if seed_ov == null else int(seed_ov)

	var ce_rules: Dictionary = (rules["city_expansion"] as Dictionary).duplicate(true)
	var sep_ov: Variant = overrides.get("separate_city_treasury_override", null)
	var separate_treasury: bool = bool(ce_rules["separate_city_treasury_enabled"]) if sep_ov == null else bool(sep_ov)
	var land_rent_v: Variant = rules.get("land_rent", null)
	var has_land_rent: bool = land_rent_v is Dictionary
	var eff_land_rent_enabled: bool = separate_treasury and has_land_rent and bool((land_rent_v as Dictionary)["enabled"])

	var ce_ov: Variant = overrides.get("city_expansion_enabled_override", null)
	if ce_ov != null:
		ce_rules["enabled"] = bool(ce_ov)
	ce_rules["land_rent_enabled"] = eff_land_rent_enabled
	ce_rules["workshop_land_rent_by_tier"] = (
		(land_rent_v as Dictionary)["workshop_daily_by_tier"] if has_land_rent else {}
	)
	var ce_cfg_res: Dictionary = CityExpansion.make_config(ce_rules)
	if not ce_cfg_res.get("ok", false):
		return ce_cfg_res
	var ce_cfg: Dictionary = ce_cfg_res["config"]

	var hull_cfg: Variant = null
	if rules.get("hull_wear_repair", null) is Dictionary:
		var hw_raw: Dictionary = (rules["hull_wear_repair"] as Dictionary).duplicate(true)
		var hw_ov: Variant = overrides.get("hull_wear_repair_enabled_override", null)
		if hw_ov != null:
			hw_raw["enabled"] = bool(hw_ov)
		var hw_spec: Dictionary = {"hours_per_day": ticks_per_day}
		for hk_v in hw_raw:
			var hk: String = String(hk_v)
			var hv: Variant = hw_raw[hk_v]
			if hv is Array and BigFrac.is_valid(hv):
				hw_spec[hk] = Pricing.big_frac_to_intfrac(hv as Array)
			else:
				hw_spec[hk] = hv
		var hw_res: Dictionary = HullRepair.make_config(hw_spec)
		if not hw_res.get("ok", false):
			return hw_res
		hull_cfg = hw_res["config"]

	var lighterage_cfg: Variant = null
	if rules.get("harbor_lighterage", null) is Dictionary:
		var hl_raw: Dictionary = rules["harbor_lighterage"] as Dictionary
		var hl_ov: Variant = overrides.get("harbor_lighterage_enabled_override", null)
		var hl_clean: Dictionary = {}
		for lk_v in hl_raw:
			var lk: String = String(lk_v)
			var lv: Variant = hl_raw[lk_v]
			if lv is Array and BigFrac.is_valid(lv):
				hl_clean[lk] = Pricing.big_frac_to_intfrac(lv as Array)
			else:
				hl_clean[lk] = lv
		if hl_ov != null:
			hl_clean["enabled"] = bool(hl_ov)
		var hl_err: String = HarborLighterage.validate_config(hl_clean)
		if not hl_err.is_empty():
			return _fail_res(hl_err)
		lighterage_cfg = hl_clean

	var sb_cfg: Variant = null
	if rules.get("shipbuilding", null) is Dictionary:
		var sb_raw: Dictionary = (rules["shipbuilding"] as Dictionary).duplicate(true)
		var sb_ov: Variant = overrides.get("shipbuilding_enabled_override", null)
		if sb_ov != null:
			sb_raw["enabled"] = bool(sb_ov)
		var sb_res: Dictionary = Shipbuilding.make_config(sb_raw)
		if not sb_res.get("ok", false):
			return sb_res
		sb_cfg = sb_res["config"]

	var cr_res: Dictionary = Construction.make_rules_config({
		"city_safety_reserve_days": ce_cfg["city_safety_reserve_days"],
		"buy_order_price_multiplier": ce_cfg["buy_order_price_multiplier"],
		"player_safety_reserve_days": ce_cfg["player_safety_reserve_days"],
		"city_wallet_gate_enabled": ce_cfg["city_wallet_gate_enabled"],
		"city_wallet_safety_reserve": ce_cfg["city_wallet_safety_reserve"],
		"housing_buy_order_priority_rank": ce_cfg["housing_buy_order_priority_rank"],
		"workshop_buy_order_priority_rank": ce_cfg["workshop_buy_order_priority_rank"],
		"buy_order_market_premium_multiplier": ce_cfg["buy_order_market_premium_multiplier"],
	})
	if not cr_res.get("ok", false):
		return cr_res
	var construction_rules: Dictionary = cr_res["config"]

	var zone_scores: Dictionary = ce_cfg["housing_zone_scores"]
	var inner_zone_score: int = int(zone_scores[HOUSING_RING_INNER])
	var outer_zone_score: int = int(zone_scores[HOUSING_RING_OUTER])
	var suburb_zone_score: int = int(zone_scores[HOUSING_RING_SUBURB])
	var zone_vacant: Dictionary = ce_cfg["housing_zone_vacant_ratios"]
	var inner_vacant_ratio: Array = zone_vacant[HOUSING_RING_INNER]
	var outer_vacant_ratio: Array = zone_vacant[HOUSING_RING_OUTER]

	# 1. 建立啟用貨物之價格曲線、佔艙空間與標準工坊藍圖
	var active_goods: Array = WorldDataLoader.active_goods(bundle)
	var active_good_ids_arr: Array = []
	var active_goods_by_id: Dictionary = {}
	for g_v in active_goods:
		var g: Dictionary = g_v
		var gid: String = String(g["good_id"])
		active_good_ids_arr.append(gid)
		active_goods_by_id[gid] = g
	active_good_ids_arr.sort()
	var active_good_ids: PackedStringArray = PackedStringArray(active_good_ids_arr)

	var goods_map: Dictionary = WorldDataLoader.goods_by_id(bundle)
	var recipes_by_out_raw: Dictionary = WorldDataLoader.recipes_by_output_good(bundle)
	var recipes_map: Dictionary = WorldDataLoader.recipes_by_id(bundle)

	var def_floor_r: PackedInt64Array = _bf_to_intfrac(rules["default_floor_ratio_of_base"])
	var def_ceil_r: PackedInt64Array = _bf_to_intfrac(rules["default_ceiling_ratio_of_base"])
	var b0_w: PackedInt64Array = _bf_to_intfrac(rules["band0_width_days"])
	var b1_w: PackedInt64Array = _bf_to_intfrac(rules["band1_width_days"])
	var b2_w: PackedInt64Array = _bf_to_intfrac(rules["band2_base_width_days"])
	var sp_m: PackedInt64Array = _bf_to_intfrac(rules["specialty_band2_multiplier"])
	var b2_hs: PackedInt64Array = _bf_to_intfrac(rules["band2_half_swing_ratio"])
	var b1_sw: PackedInt64Array = _bf_to_intfrac(rules["band1_swing_ratio"])

	var price_profiles: Dictionary = {}
	var per_good_cargo_spaces_bf: Dictionary = {}
	var per_good_cargo_spaces_if: Dictionary = {}
	var base_prices: Dictionary = {}
	var good_tiers: Dictionary = {}
	var recipes_by_output: Dictionary = {}
	var std_max_workers_map: Dictionary = rules["standard_workshop_max_workers_by_tier"]

	for gid in active_good_ids:
		var g: Dictionary = active_goods_by_id[gid]
		var fl_ov_p: PackedInt64Array = PackedInt64Array()
		if g.get("price_floor_override", null) != null:
			fl_ov_p = _bf_to_intfrac(g["price_floor_override"])
		var cl_ov_p: PackedInt64Array = PackedInt64Array()
		if g.get("price_ceiling_override", null) != null:
			cl_ov_p = _bf_to_intfrac(g["price_ceiling_override"])
		var prof: Dictionary = Pricing.profile_from_base_ratios(
			_bf_to_intfrac(g["base_price"]),
			def_floor_r, def_ceil_r,
			_bf_to_intfrac(g["elasticity"]),
			b0_w, b1_w, b2_w, sp_m, b2_hs, b1_sw,
			fl_ov_p, cl_ov_p
		)
		if prof.is_empty():
			return _fail_from_state()
		price_profiles[gid] = prof
		per_good_cargo_spaces_bf[gid] = g["cargo_space"]
		per_good_cargo_spaces_if[gid] = _bf_to_intfrac(g["cargo_space"])
		base_prices[gid] = g["base_price"]
		var g_tier: int = int(g["tier"])
		good_tiers[gid] = g_tier

		var recipe: Dictionary = recipes_by_out_raw[gid]
		var std_max_w: int = int(std_max_workers_map[g_tier])
		var std_w_bf: Array = BigFrac.from_int(std_max_w)
		var bp_full_out_raw: int = _qty_floor_raw(
			BigFrac.mul(recipe["output_per_worker_per_day"], std_w_bf), qty_scale
		)
		var raw_in_map: Dictionary = recipe["inputs_per_worker_per_day"]
		var in_keys: Array = raw_in_map.keys()
		in_keys.sort()
		var bp_full_inputs: Array = []
		for inp_gid_v in in_keys:
			var inp_gid: String = String(inp_gid_v)
			var in_raw: int = _qty_floor_raw(BigFrac.mul(raw_in_map[inp_gid_v], std_w_bf), qty_scale)
			bp_full_inputs.append([inp_gid, in_raw])
		var bp_res: Dictionary = CityExpansion.make_recipe_blueprint({
			"output_good_id": gid,
			"tier": g_tier,
			"worker_class": recipe["worker_class"],
			"max_workers": std_max_w,
			"full_output_qty_raw": bp_full_out_raw,
			"full_input_demands": bp_full_inputs,
			"recipe_id": recipe["recipe_id"],
		})
		if not bp_res.get("ok", false):
			return bp_res
		recipes_by_output[gid] = bp_res["blueprint"]

	var price_model: Pricing = Pricing.new(price_profiles, qty_scale)
	if Int128Math.last_error != "":
		return _fail_from_state()

	# 2. 建立海圖
	var sea_nodes: Array = []
	var node_regions: Dictionary = {}
	var node_coords: Dictionary = {}
	for n_v in world_map["nodes"]:
		var n: Dictionary = n_v
		var nid: String = String(n["node_id"])
		sea_nodes.append([nid, String(n["node_type"]), String(n.get("name_zh_tw", ""))])
		node_regions[nid] = String(n["region"])
		node_coords[nid] = [int(n["map_x"]), int(n["map_y"])]
	var sea_lanes: Array = []
	for l_v in world_map["lanes"]:
		var l: Dictionary = l_v
		var dist_if: PackedInt64Array = _bf_to_intfrac(l["distance_cells"])
		var wear_if: PackedInt64Array = _bf_to_intfrac(l["sea_condition_wear_mult"])
		var lid: String = String(l.get("lane_id", ""))
		var lcat: String = String(l.get("lane_category", SeaChart.LANE_CATEGORY_COASTAL))
		var tps: Array = l.get("track_points", []) as Array
		var fwd: Dictionary = SeaChart.make_lane(String(l["from_node_id"]), String(l["to_node_id"]), dist_if, wear_if, lid, lcat, tps)
		if not fwd.get("ok", false):
			return fwd
		sea_lanes.append(fwd["lane"])
		if bool(l["bidirectional"]):
			var rev_tps: Array = SeaChart._reverse_track_points(tps) if not tps.is_empty() else []
			var back: Dictionary = SeaChart.make_lane(String(l["to_node_id"]), String(l["from_node_id"]), dist_if, wear_if, lid, lcat, rev_tps)
			if not back.get("ok", false):
				return back
			sea_lanes.append(back["lane"])
	var chart_res: Dictionary = SeaChart.create(sea_nodes, sea_lanes)
	if not chart_res.get("ok", false):
		return chart_res
	var sea_chart: SeaChart = chart_res["chart"]

	# 3. 建立分類帳、政權帳戶與船塢／駁船專戶
	var ledger: Ledger = Ledger.new(money_scale, allow_neg_buy)
	if Int128Math.last_error != "":
		return _fail_from_state()

	var gov_accounts: Dictionary = {}
	for g_v in world_map["governments"]:
		var g: Dictionary = g_v
		var gid: String = String(g["gov_id"])
		if ledger.register_account(Ledger.AccountType.GOV, gid, 0) < 0:
			return _fail_from_state()
		gov_accounts[gid] = _acct_ref(Ledger.AccountType.GOV, gid)

	var dockyard_accounts: Dictionary = {}
	if hull_cfg != null or sb_cfg != null:
		if ledger.register_account(Ledger.AccountType.DOCKYARD, DEFAULT_DOCKYARD_ENTITY_ID, 0) < 0:
			return _fail_from_state()
		dockyard_accounts[DEFAULT_DOCKYARD_ENTITY_ID] = _acct_ref(Ledger.AccountType.DOCKYARD, DEFAULT_DOCKYARD_ENTITY_ID)
		for city_v in world_map["cities"]:
			var city_d: Dictionary = city_v
			var sy_v: Variant = city_d.get("shipyard", null)
			if sy_v is Dictionary:
				var sy: Dictionary = sy_v
				var sy_ent: String = String(sy["owner_entity_id"])
				if String(sy["owner_account_type"]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.DOCKYARD] and not dockyard_accounts.has(sy_ent):
					if ledger.register_account(Ledger.AccountType.DOCKYARD, sy_ent, 0) < 0:
						return _fail_from_state()
					dockyard_accounts[sy_ent] = _acct_ref(Ledger.AccountType.DOCKYARD, sy_ent)

	var lighterage_accounts: Dictionary = {}
	if lighterage_cfg != null:
		if ledger.register_account(Ledger.AccountType.LIGHTERAGE, DEFAULT_LIGHTERAGE_ENTITY_ID, 0) < 0:
			return _fail_from_state()
		lighterage_accounts[DEFAULT_LIGHTERAGE_ENTITY_ID] = _acct_ref(Ledger.AccountType.LIGHTERAGE, DEFAULT_LIGHTERAGE_ENTITY_ID)
		for city_v in world_map["cities"]:
			var city_d: Dictionary = city_v
			var lt_v: Variant = city_d.get("lighterage", null)
			if lt_v is Dictionary:
				var lt: Dictionary = lt_v
				var lt_ent: String = String(lt["owner_entity_id"])
				if String(lt["owner_account_type"]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.LIGHTERAGE] and not lighterage_accounts.has(lt_ent):
					if ledger.register_account(Ledger.AccountType.LIGHTERAGE, lt_ent, 0) < 0:
						return _fail_from_state()
					lighterage_accounts[lt_ent] = _acct_ref(Ledger.AccountType.LIGHTERAGE, lt_ent)

	# 4. 共用滿意度、人口流動與消費設定
	var sat_cfg: Dictionary = {
		"sat_max": rules["sat_max"],
		"base_cap": rules["base_cap"],
		"migration_threshold": rules["migration_threshold"],
		"rise_step": rules["rise_step"],
		"fall_step": rules["fall_step"],
		"shortage_min_speed_ratio": rules["shortage_min_speed_ratio"],
		"rich_inherit_elite_consumer_quorum": bool(rules.get("rich_inherit_elite_consumer_quorum", false)),
		"elite_t2_quorum_promote": int(rules.get("elite_t2_quorum_promote", 3)),
		"elite_t2_quorum_hold": int(rules.get("elite_t2_quorum_hold", 2)),
		"elite_t2_hold_cap": rules.get("elite_t2_hold_cap", BigFrac.from_int(75)),
		"rich_t2_quorum_promote": int(rules.get("rich_t2_quorum_promote", 3)),
		"rich_t2_quorum_hold": int(rules.get("rich_t2_quorum_hold", 2)),
		"rich_t3_quorum_promote": int(rules.get("rich_t3_quorum_promote", 2)),
		"rich_t3_quorum_hold": int(rules.get("rich_t3_quorum_hold", 1)),
		"rich_hold_cap": rules.get("rich_hold_cap", BigFrac.from_int(65)),
		"quorum_item_penalty": rules.get("quorum_item_penalty", BigFrac.from_int(3)),
	}
	var pop_cfg: Dictionary = {
		"sat_max": rules["sat_max"],
		"migration_threshold": rules["migration_threshold"],
		"leave_threshold": rules["leave_threshold"],
		"rich_demote_threshold": rules["rich_demote_threshold"],
		"daily_upgrade_rate_cap": rules["daily_upgrade_rate_cap"],
		"daily_unemployed_demote_ratio": rules["daily_unemployed_demote_ratio"],
		"migration_speed_per_point": rules["migration_speed_per_point"],
		"unemployed_poor_migration_threshold": rules["unemployed_poor_migration_threshold"],
		"leave_speed_per_point": rules["leave_speed_per_point"],
		"rich_demote_speed_per_point": rules["rich_demote_speed_per_point"],
		"poor_floor_vacancy_ratio": rules["poor_floor_vacancy_ratio"],
		"mothballed_poor_floor_weight": rules["mothballed_poor_floor_weight"],
		"rich_can_leave_city_directly": bool(rules.get("rich_can_leave_city_directly", true)),
		"upgrade_rate_poor_to_middle": rules.get("upgrade_rate_poor_to_middle", BigFrac.from_variant("0.008")),
		"upgrade_rate_middle_to_elite": rules.get("upgrade_rate_middle_to_elite", BigFrac.from_variant("0.004")),
		"upgrade_rate_elite_to_rich": rules.get("upgrade_rate_elite_to_rich", BigFrac.from_variant("0.003")),
		"max_middle_ratio": rules.get("max_middle_ratio", BigFrac.from_variant("0.30")),
		"max_non_poor_ratio": rules.get("max_non_poor_ratio", BigFrac.from_variant("0.60")),
		"max_elite_ratio": rules.get("max_elite_ratio", BigFrac.from_variant("0.20")),
		"max_elite_plus_rich_ratio": rules.get("max_elite_plus_rich_ratio", BigFrac.from_variant("0.30")),
		"max_rich_ratio": rules.get("max_rich_ratio", BigFrac.from_variant("0.10")),
		"rich_promotion_requires_labor_surplus": bool(rules.get("rich_promotion_requires_labor_surplus", true)),
	}

	var housing_lr_map: Dictionary = {}
	var workshop_lr_map: Dictionary = {}
	var city_housing_scores: Dictionary = {}
	var city_std_beds: Variant = null
	if eff_land_rent_enabled and has_land_rent:
		housing_lr_map = (land_rent_v as Dictionary)["housing_daily_by_zone"]
		workshop_lr_map = (land_rent_v as Dictionary)["workshop_daily_by_tier"]
	if separate_treasury:
		city_housing_scores = zone_scores
		city_std_beds = int(ce_cfg["housing_standard_beds"])

	# 5. 建立 16 座城市模擬器
	var city_sims: Dictionary = {}
	var city_configs: Dictionary = {}
	var city_accounts: Dictionary = {}
	var city_lord_accounts: Dictionary = {}
	var city_treasury_accounts: Dictionary = {}
	var city_data_by_id: Dictionary = {}
	var init_ce_cash_bf: Array = ce_rules["initial_city_cash"]

	for city_v in world_map["cities"]:
		var city: Dictionary = city_v
		var cid: String = String(city["city_id"])
		city_data_by_id[cid] = city
		var c_acct: Array = _acct_ref(Ledger.AccountType.CITY, cid)
		city_accounts[cid] = c_acct

		var city_init_bf: Array = init_ce_cash_bf if city.get("initial_cash", null) == null else city["initial_cash"]
		var init_city_raw: int = Pricing.big_frac_to_money_raw(
			city_init_bf, money_scale, FixedPoint.MoneyRounding.CITY_PAYS
		)

		var lord_acct: Array
		var muni_acct: Array
		if separate_treasury:
			if ledger.register_account(Ledger.AccountType.CITY, cid, 0) < 0:
				return _fail_from_state()
			var cl_acct: Array = _acct_ref(Ledger.AccountType.CITY_LORD, cid)
			if ledger.register_account(Ledger.AccountType.CITY_LORD, cid, init_city_raw) < 0:
				return _fail_from_state()
			city_lord_accounts[cid] = cl_acct
			lord_acct = cl_acct
			var ct_acct: Array = _acct_ref(Ledger.AccountType.CITY_TREASURY, cid)
			if ledger.register_account(Ledger.AccountType.CITY_TREASURY, cid, 0) < 0:
				return _fail_from_state()
			city_treasury_accounts[cid] = ct_acct
			muni_acct = ct_acct
		else:
			if ledger.register_account(Ledger.AccountType.CITY, cid, init_city_raw) < 0:
				return _fail_from_state()
			lord_acct = c_acct
			muni_acct = c_acct

		var city_gov_acct: Variant = null
		if city.get("governor_account", null) != null:
			var raw_ga: String = String(city["governor_account"]).strip_edges()
			if raw_ga.find(ACCT_SEP) >= 0:
				var parts: PackedStringArray = raw_ga.split(ACCT_SEP, true, 1)
				city_gov_acct = [parts[0], parts[1]]
			else:
				city_gov_acct = _acct_ref(Ledger.AccountType.PLAYER, raw_ga)

		var wh_reg: WarehouseRegistry = WarehouseRegistry.new(qty_scale, money_scale)
		var c_wh: Warehouse = wh_reg.create_warehouse(Warehouse.OwnerType.CITY, cid, cid)
		if c_wh == null:
			return _fail_from_state()
		var init_stocks: Dictionary = city["initial_stocks"]
		for gid in active_good_ids:
			if init_stocks.has(gid):
				var amt_bf: Array = init_stocks[gid]
				if BigFrac.sign_of(amt_bf) > 0:
					var q_raw: int = _qty_floor_raw(amt_bf, qty_scale)
					if q_raw > 0:
						var bp_raw: int = Pricing.big_frac_to_money_raw(
							(goods_map[gid] as Dictionary)["base_price"],
							money_scale, FixedPoint.MoneyRounding.CITY_PAYS
						)
						if c_wh.initialize_cold_start(gid, q_raw, bp_raw).is_empty():
							return _fail_from_state()

		var active_min_ref_rates: Dictionary = {}
		var all_min_ref_rates: Dictionary = rules.get("min_reference_rates_by_good", {}) as Dictionary
		for gid in active_good_ids:
			if all_min_ref_rates.has(gid):
				active_min_ref_rates[gid] = all_min_ref_rates[gid]
		var tax_share_v: Variant = rules["city_trade_tax_share"] if city.get("city_trade_tax_share", null) == null else city["city_trade_tax_share"]
		var city_cfg_res: Dictionary = SingleCitySimulation.make_config({
			"money_scale": money_scale,
			"qty_scale": qty_scale,
			"trade_tax_rate": city["trade_tax_rate"],
			"city_trade_tax_share": tax_share_v,
			"inactive_city_workshop_weight": rules["inactive_city_workshop_demand_weight"],
			"local_production_reference_weight": rules["local_production_reference_weight"],
			"inactive_city_workshop_production_weight": rules["inactive_city_workshop_production_weight"],
			"active_city_workshop_min_reference_ratio": rules["active_city_workshop_min_reference_ratio"],
			"min_reference_rates_by_good": active_min_ref_rates,
			"land_rent_enabled": eff_land_rent_enabled,
			"housing_land_rent_by_zone": housing_lr_map,
			"workshop_land_rent_by_tier": workshop_lr_map,
			"housing_zone_scores": city_housing_scores,
			"housing_standard_beds": city_std_beds,
			"per_capita_consumption": consumption["per_capita_daily"],
			"necessity_shortage_penalties": consumption["necessity_shortage_penalties"],
			"consumer_good_bonuses": consumption["consumer_good_bonuses"],
			"wages_by_class": rules["wages_by_class"],
			"rents_by_class": rules["rents_by_class"],
			"satisfaction_config": sat_cfg,
			"population_flow_config": pop_cfg,
		})
		if not city_cfg_res.get("ok", false):
			return city_cfg_res
		var city_cfg: Dictionary = city_cfg_res["config"]
		city_configs[cid] = city_cfg

		var housing_specs: Array = []
		var inner_used: int = 0
		var outer_used: int = 0
		var suburb_used: int = 0
		for hb_v in city["housing_buildings"]:
			var hb: Dictionary = hb_v
			var beds_val: int = int(hb["beds"])
			var loc_sc: int = int(hb["location_score"])
			var zr: Variant = null
			if separate_treasury:
				if loc_sc >= inner_zone_score:
					zr = HOUSING_RING_INNER
				elif loc_sc >= outer_zone_score:
					zr = HOUSING_RING_OUTER
				else:
					zr = HOUSING_RING_SUBURB
			if loc_sc >= inner_zone_score:
				inner_used += beds_val
			elif loc_sc >= outer_zone_score:
				outer_used += beds_val
			else:
				suburb_used += beds_val
			housing_specs.append({
				"building_id": String(hb["building_id"]),
				"owner_account": lord_acct,
				"beds": beds_val,
				"location_score": loc_sc,
				"zone_ring": zr,
			})

		var inner_extra_bf: Array = BigFrac.mul(BigFrac.from_int(inner_used), inner_vacant_ratio)
		var outer_extra_bf: Array = BigFrac.mul(BigFrac.from_int(outer_used), outer_vacant_ratio)
		var inner_cap: int = inner_used + (BigFrac.ceil_int(inner_extra_bf) if BigFrac.sign_of(inner_extra_bf) > 0 else 0)
		var outer_cap: int = outer_used + (BigFrac.ceil_int(outer_extra_bf) if BigFrac.sign_of(outer_extra_bf) > 0 else 0)
		var zone_quota: Variant = Construction.create_housing_zone_quota(
			inner_zone_score, outer_zone_score, suburb_zone_score,
			inner_cap, outer_cap, inner_used, outer_used, suburb_used
		)
		if zone_quota == null:
			return _fail_from_state()

		var c_wh_ref: Array = [Warehouse.OWNER_TYPE_VALUES[Warehouse.OwnerType.CITY], cid, cid]
		var workshops: Array = []
		for ws_v in city["workshops"]:
			var ws: Dictionary = ws_v
			var rec: Dictionary = recipes_map[String(ws["recipe_id"])]
			var max_w: int = int(ws["max_workers"])
			var max_w_bf: Array = BigFrac.from_int(max_w)
			var full_out_raw: int = _qty_floor_raw(
				BigFrac.mul(rec["output_per_worker_per_day"], max_w_bf), qty_scale
			)
			var raw_in: Dictionary = rec["inputs_per_worker_per_day"]
			var in_gids: Array = raw_in.keys()
			in_gids.sort()
			var full_inputs: Array = []
			for igid_v in in_gids:
				var igid: String = String(igid_v)
				full_inputs.append([igid, _qty_floor_raw(BigFrac.mul(raw_in[igid_v], max_w_bf), qty_scale)])
			var out_gid: String = String(rec["output_good_id"])
			workshops.append({
				"workshop_id": String(ws["workshop_id"]),
				"owner_account": lord_acct,
				"warehouse_id": c_wh_ref,
				"worker_class": rec["worker_class"],
				"active_workers": int(ws["active_workers"]),
				"max_workers": max_w,
				"is_mothballed": false,
				"output_good_id": out_gid,
				"full_output_qty_raw": full_out_raw,
				"full_input_demands": full_inputs,
				"recipe_id": String(rec["recipe_id"]),
				"tier": int((goods_map[out_gid] as Dictionary)["tier"]),
			})

		var active_specs: Dictionary = {}
		for sg_v in city["specialty_goods"]:
			var sg: String = String(sg_v)
			if active_goods_by_id.has(sg):
				active_specs[sg] = true

		var raw_pops: Dictionary = city["initial_populations"]
		var init_pops: Dictionary = {}
		for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
			init_pops[cls] = int(raw_pops.get(cls, raw_pops.get(Settlement.CLASS_VALUES[cls], 0)))

		var sim_res: Dictionary = SingleCitySimulation.create({
			"city_id": cid,
			"config": city_cfg,
			"price_model": price_model,
			"tracked_goods": active_good_ids,
			"specialty_goods": active_specs,
			"initial_populations": init_pops,
			"initial_satisfactions": null,
			"housing_buildings": housing_specs,
			"workshops": workshops,
			"ledger": ledger,
			"warehouse_registry": wh_reg,
			"city_account": c_acct,
			"gov_account": gov_accounts[String(city["gov_id"])],
			"city_warehouse": c_wh,
			"housing_zone_quota": zone_quota,
			"construction_rules": construction_rules,
			"governor_account": city_gov_acct,
			"municipal_treasury_account": muni_acct,
			"city_lord_account": lord_acct,
		})
		if not sim_res.get("ok", false):
			return sim_res
		city_sims[cid] = sim_res["simulation"]

	# 6. 建立船型、散商帳戶與船隊
	var sailor_wage_if: PackedInt64Array = _bf_to_intfrac(rules["sailor_wage_per_day"])
	var ship_type_specs: Dictionary = {}
	for st_v in bundle["ship_types"]:
		var st_entry: Dictionary = _ship_entry_to_intfrac_spec(st_v as Dictionary)
		if st_entry.is_empty():
			return _fail_from_state()
		var st_res: Dictionary = Fleet.make_ship_type_from_data(st_entry, sailor_wage_if)
		if not st_res.get("ok", false):
			return st_res
		var st_spec: Dictionary = st_res["ship_type"]
		ship_type_specs[String(st_spec["ship_type_id"])] = st_spec

	var fleet_registry: Fleet.FleetRegistry = Fleet.FleetRegistry.new(qty_scale, money_scale)
	if not fleet_registry.is_valid:
		return _fail_from_state()

	var ship_hull_scale: int = int(hull_cfg["hull_scale"]) if hull_cfg != null else HullRepair.DEFAULT_HULL_SCALE
	var trader_accounts: Dictionary = {}
	var trader_archetypes: Dictionary = {}
	var cash_ov_v: Variant = overrides.get("initial_trader_cash_override", null)
	var cash_ov_bf: Array = _to_big_frac(cash_ov_v) if cash_ov_v != null else []
	if cash_ov_v != null and cash_ov_bf.is_empty():
		return _fail_from_state()

	var os_raw_d: Dictionary = rules.get("official_staple_service_raw", {}) as Dictionary if rules.get("official_staple_service_raw", null) is Dictionary else {}
	var rt_raw_orig: Dictionary = rules.get("rival_tycoon_raw", {}) as Dictionary if rules.get("rival_tycoon_raw", null) is Dictionary else {}
	var req_r_diff: String = String(overrides.get("rival_difficulty_preset", ""))
	var req_r_tf: String = String(overrides.get("rival_trade_fleet_profile", ""))
	var req_r_ind: String = String(overrides.get("rival_industry_profile", ""))
	var req_r_pol: String = String(overrides.get("rival_politics_profile", ""))
	var legacy_r_agg_req: String = String(overrides.get("rival_aggression", ""))
	var resolved_3d: Dictionary = resolve_rival_3d_profile(
		rt_raw_orig, req_r_diff, req_r_tf, req_r_ind, req_r_pol, legacy_r_agg_req
	)
	var eff_r_diff: String = String(resolved_3d["difficulty_preset"])
	var eff_r_tf: String = String(resolved_3d["trade_fleet_profile"])
	var eff_r_ind: String = String(resolved_3d["industry_profile"])
	var eff_r_pol: String = String(resolved_3d["politics_profile"])
	var rt_raw_d: Dictionary = resolved_3d["merged"] as Dictionary

	var eff_mirror_player_start: bool = bool(overrides.get("mirror_player_start", false))
	var ps_peek: Variant = overrides.get("player_start", null)
	var eff_mirror_silver_bf: Array = []
	var eff_mirror_ship_type: String = ""
	if eff_mirror_player_start:
		var ms_v: Variant = overrides.get("player_starting_silver", null)
		if ms_v == null and ps_peek is Dictionary and (ps_peek as Dictionary).has("starting_cash"):
			ms_v = (ps_peek as Dictionary)["starting_cash"]
		if ms_v != null:
			eff_mirror_silver_bf = _to_big_frac(ms_v)
		var mst_v: Variant = overrides.get("player_starting_ship_type_id", null)
		if mst_v == null and ps_peek is Dictionary and (ps_peek as Dictionary).has("ship_type_id"):
			mst_v = (ps_peek as Dictionary)["ship_type_id"]
		if mst_v != null:
			var mst_s: String = String(mst_v).strip_edges()
			if ship_type_specs.has(mst_s):
				eff_mirror_ship_type = mst_s

	var city_circles_sel: Dictionary = {}
	for c_sel_v in world_map["cities"]:
		var c_sel: Dictionary = c_sel_v
		var c_tc: String = String(c_sel.get("trade_circle_id", ""))
		city_circles_sel[String(c_sel["city_id"])] = c_tc if not c_tc.is_empty() else String(c_sel["gov_id"])

	var official_traders: Array = []
	var rival_pool: Array = []
	for tr_split_v in world_map["traders"]:
		var tr_split: Dictionary = tr_split_v
		if String(tr_split.get("actor_tier", "rival_tycoon")) == "official_staple":
			official_traders.append(tr_split)
		else:
			rival_pool.append(tr_split)

	var p_home_peek: String = String((ps_peek as Dictionary).get("home_port_id", "")) if ps_peek is Dictionary else ""
	var def_r_cnt: int = int(rt_raw_d.get("default_rival_count", rival_pool.size()))
	var req_r_cnt: int = int(overrides.get("rival_count", def_r_cnt))
	var selected_rivals: Array = RivalFleetEvolver.select_rivals_balanced(rival_pool, req_r_cnt, p_home_peek, city_circles_sel)
	var active_traders: Array = []
	active_traders.append_array(official_traders)
	active_traders.append_array(selected_rivals)

	var def_r_preset: String = String(rt_raw_d.get("default_rival_starting_preset_id", "humble"))
	var has_explicit_r_preset: bool = overrides.has("rival_starting_preset_id") and not String(overrides["rival_starting_preset_id"]).is_empty()
	var eff_r_preset: String = String(overrides["rival_starting_preset_id"]) if has_explicit_r_preset else def_r_preset
	var chosen_r_preset: Dictionary = RivalFleetEvolver.resolve_starting_preset(rt_raw_d, eff_r_preset)
	var def_r_agg: String = String(rt_raw_d.get("default_rival_aggression", "standard"))
	var eff_r_agg: String = legacy_r_agg_req if not legacy_r_agg_req.is_empty() else def_r_agg

	var official_routes: Dictionary = {}
	var official_names: Dictionary = {}
	var rival_doctrines: Dictionary = {}
	var rival_home_ports: Dictionary = {}
	var rival_names: Dictionary = {}
	var trader_display_names: Dictionary = {}
	var trader_actor_tiers: Dictionary = {}
	var rival_meta: Dictionary = {}
	var initial_fleet_created_ticks: Dictionary = {}

	for tr_v in active_traders:
		var tr: Dictionary = tr_v
		var tid: String = String(tr["trader_id"])
		var is_off: bool = String(tr.get("actor_tier", "rival_tycoon")) == "official_staple"
		trader_archetypes[tid] = String(tr["archetype"])
		trader_actor_tiers[tid] = "official_staple" if is_off else "rival_tycoon"
		var disp_nm: String = String(tr.get("display_name_zh", ""))
		if disp_nm.is_empty():
			disp_nm = tid
		trader_display_names[tid] = disp_nm
		if is_off:
			var frp: Array = tr.get("fixed_route_ports", []) as Array
			if frp.size() == 2:
				official_routes[tid] = [String(frp[0]), String(frp[1])]
			elif not (tr["fleets"] as Array).is_empty():
				var hp_o: String = String(((tr["fleets"] as Array)[0] as Dictionary)["home_port_id"])
				official_routes[tid] = [hp_o, hp_o]
			official_names[tid] = disp_nm
			var off_home: String = String((official_routes[tid] as Array)[0]) if official_routes.has(tid) else ""
			rival_meta[tid] = {
				"firm_name": disp_nm,
				"doctrine": "official_staple",
				"home_port": off_home,
				"actor_tier": "official_staple",
			}
		else:
			rival_doctrines[tid] = String(tr.get("doctrine", "bulk_lifeline"))
			var r_fls: Array = tr.get("fleets", []) as Array
			rival_home_ports[tid] = String((r_fls[0] as Dictionary)["home_port_id"]) if not r_fls.is_empty() else ""
			rival_names[tid] = disp_nm
			rival_meta[tid] = {
				"firm_name": disp_nm,
				"doctrine": String(rival_doctrines[tid]),
				"home_port": String(rival_home_ports[tid]),
				"actor_tier": "rival",
			}

		var cash_bf: Array = tr["initial_cash"] if cash_ov_v == null else cash_ov_bf
		if cash_ov_v == null and not is_off:
			if eff_mirror_player_start and not eff_mirror_silver_bf.is_empty():
				cash_bf = eff_mirror_silver_bf
			elif not rt_raw_d.is_empty():
				cash_bf = chosen_r_preset["starting_silver"] as Array
		var init_tr_raw: int = Pricing.big_frac_to_money_raw(
			cash_bf, money_scale, FixedPoint.MoneyRounding.CITY_PAYS
		)
		var t_idx: int = ledger.register_account(Ledger.AccountType.TRADER, tid, init_tr_raw)
		if t_idx < 0:
			return _fail_from_state()
		var t_acct: Array = _acct_ref(Ledger.AccountType.TRADER, tid)
		trader_accounts[tid] = t_acct
		for fl_v in tr["fleets"]:
			var fl_d: Dictionary = fl_v
			var ship_objs: Array = []
			for sh_v in fl_d["ships"]:
				var sh_d: Dictionary = sh_v
				var st_use: String = String(sh_d["ship_type_id"])
				if not is_off:
					if eff_mirror_player_start and not eff_mirror_ship_type.is_empty():
						st_use = eff_mirror_ship_type
					elif has_explicit_r_preset and ship_type_specs.has(String(chosen_r_preset["ship_type_id"])):
						st_use = String(chosen_r_preset["ship_type_id"])
				var mk_s: Dictionary = Fleet.make_ship(
					String(sh_d["ship_id"]), ship_type_specs[st_use], null, ship_hull_scale
				)
				if not mk_s.get("ok", false):
					return mk_s
				ship_objs.append(mk_s["ship"])
			var home_port: Variant = String(fl_d["home_port_id"]) if bool(fl_d["bound_to_home_port"]) else null
			var cf_res: Dictionary = fleet_registry.create_fleet(
				String(fl_d["fleet_id"]), t_idx, t_acct,
				String(fl_d["home_port_id"]), ship_objs, sea_chart, 0, home_port
			)
			if not cf_res.get("ok", false):
				return cf_res
			if not is_off:
				initial_fleet_created_ticks[String(fl_d["fleet_id"])] = 0

	var player_id_out: Variant = null
	var player_acct_out: Variant = null
	var player_home_port_out: Variant = null
	var player_fleet_id_out: Variant = null
	var ps_v: Variant = overrides.get("player_start", null)
	if ps_v != null:
		if not (ps_v is Dictionary):
			return _fail_res(ERR_TYPE)
		var ps: Dictionary = ps_v
		for req_ps in ["player_id", "home_port_id", "starting_cash", "fleet_id", "ship_id", "ship_type_id"]:
			if not ps.has(req_ps):
				return _fail_res(ERR_KEY)
		var p_id: String = String(ps["player_id"]).strip_edges()
		var p_home: String = String(ps["home_port_id"]).strip_edges()
		var p_fid: String = String(ps["fleet_id"]).strip_edges()
		var p_sid: String = String(ps["ship_id"]).strip_edges()
		var p_stype: String = String(ps["ship_type_id"]).strip_edges()
		if p_id.is_empty() or p_home.is_empty() or p_fid.is_empty() or p_sid.is_empty() or p_stype.is_empty():
			return _fail_res(ERR_VALUE)
		if not city_sims.has(p_home) or not ship_type_specs.has(p_stype):
			return _fail_res(ERR_KEY)
		var p_cash_bf: Array = _to_big_frac(ps["starting_cash"])
		if p_cash_bf.is_empty():
			return _fail_from_state()
		var p_cash_raw: int = Pricing.big_frac_to_money_raw(
			p_cash_bf, money_scale, FixedPoint.MoneyRounding.CITY_PAYS
		)
		if p_cash_raw < 0:
			return _fail_res(ERR_VALUE)
		var p_acct_idx: int = ledger.register_account(Ledger.AccountType.PLAYER, p_id, p_cash_raw)
		if p_acct_idx < 0:
			return _fail_from_state()
		var p_acct: Array = _acct_ref(Ledger.AccountType.PLAYER, p_id)
		var p_ship_res: Dictionary = Fleet.make_ship(
			p_sid, ship_type_specs[p_stype], null, ship_hull_scale
		)
		if not p_ship_res.get("ok", false):
			return p_ship_res
		var p_cf_res: Dictionary = fleet_registry.create_fleet(
			p_fid, p_acct_idx, p_acct, p_home, [p_ship_res["ship"]], sea_chart, DEFAULT_DAY_ZERO_TICK, p_home
		)
		if not p_cf_res.get("ok", false):
			return p_cf_res
		if bool(ps.get("create_home_warehouse", true)):
			var p_home_sim: SingleCitySimulation = city_sims[p_home]
			var p_wh: Warehouse = p_home_sim.warehouse_registry().create_warehouse(
				Warehouse.OwnerType.PLAYER, p_home, p_id
			)
			if p_wh == null:
				return _fail_from_state()
		player_id_out = p_id
		player_acct_out = p_acct
		player_home_port_out = p_home
		player_fleet_id_out = p_fid

	# 7. 建立散商 AI、牙行情報網路與 D1 城市動態擴建引擎
	var poor_nec_map: Dictionary = (consumption["necessity_shortage_penalties"] as Dictionary).get(Settlement.ResidentClass.POOR, {})
	var poor_necessities: Array = poor_nec_map.keys()
	poor_necessities.sort()

	var trader_ai_cfg_res: Dictionary = TraderIntel.make_trader_ai_config({
		"min_dispatch_profit": rules["trader_min_dispatch_profit"],
		"min_dispatch_roi": rules["trader_min_dispatch_roi"],
		"idle_recheck_ticks": rules["trader_idle_recheck_ticks"],
		"hop_discount_step": rules["trader_hop_discount_step"],
		"min_discount_floor_ratio": rules["trader_min_discount_floor_ratio"],
		"max_cargo_hops": rules["trader_max_cargo_hops"],
		"max_cargo_hold_ticks": rules["trader_max_cargo_hold_ticks"],
		"initial_stagger_max_ticks": rules["trader_initial_stagger_max_ticks"],
		"initial_stagger_seed": effective_seed,
		"include_port_stay_in_score": rules["trader_include_port_stay_in_score"],
		"compare_empty_reposition_against_local": rules["trader_compare_empty_reposition_against_local"],
		"in_transit_cargo_discount_ratio": rules["trader_in_transit_cargo_discount_ratio"],
		"planned_return_reservation_ratio": rules["trader_planned_return_reservation_ratio"],
		"home_port_return_priority_multiplier": rules["trader_home_port_return_priority_multiplier"],
		"home_port_max_away_hops": rules["trader_home_port_max_away_hops"],
		"allow_reposition_piggyback_cargo": rules["trader_allow_reposition_piggyback_cargo"],
		"empty_reposition_vs_local_min_ratio": rules["trader_empty_reposition_vs_local_min_ratio"],
		"reposition_origin_reservation_ratio": rules["trader_reposition_origin_reservation_ratio"],
		"voyage_consumption_projection_ratio": rules["trader_voyage_consumption_projection_ratio"],
		"fleet_expansion": rules.get("trader_fleet_expansion", null),
		"same_owner_reservation_only": rules["trader_same_owner_reservation_only"],
		"enable_freshness_risk_discount": rules["trader_enable_freshness_risk_discount"],
		"freshness_discount_horizon_days": rules["trader_freshness_discount_horizon_days"],
		"freshness_min_confidence_ratio": rules["trader_freshness_min_confidence_ratio"],
		"enable_top_k_route_dispersion": rules["trader_enable_top_k_route_dispersion"],
		"dispersion_top_k": rules["trader_dispersion_top_k"],
		"dispersion_score_min_ratio": rules["trader_dispersion_score_min_ratio"],
		"enable_home_port_preventive_restock": rules["trader_enable_home_port_preventive_restock"],
		"preventive_restock_low_stock_days": rules["trader_preventive_restock_low_stock_days"],
		"preventive_restock_priority_multiplier": rules["trader_preventive_restock_priority_multiplier"],
		"preventive_restock_good_ids": poor_necessities,
		"stop_loss_local_small_cargo_ratio": rules["trader_stop_loss_local_small_cargo_ratio"],
		"stop_loss_relocation_require_gain_above_wages": rules["trader_stop_loss_relocation_require_gain_above_wages"],
		"stop_loss_max_relocation_voyage_ticks": rules["trader_stop_loss_max_relocation_voyage_ticks"],
		"stop_loss_dust_clear_ratio": rules["trader_stop_loss_dust_clear_ratio"],
		"shipbuilding_ordnance_urgent_priority_mult": rules.get("trader_shipbuilding_ordnance_urgent_priority_mult", BigFrac.one()),
		"band4_glut_export_priority_mult": rules.get("trader_band4_glut_export_priority_mult", BigFrac.one()),
		"perf_enabled": bool((rules["trader_ai_perf"] as Dictionary)["enabled"]) if rules.get("trader_ai_perf", null) is Dictionary else false,
		"perf_idle_replan_cooldown_hours": int((rules["trader_ai_perf"] as Dictionary)["idle_replan_cooldown_hours"]) if rules.get("trader_ai_perf", null) is Dictionary else 0,
		"perf_advisor_replan_interval_days": int((rules["trader_ai_perf"] as Dictionary)["advisor_replan_interval_days"]) if rules.get("trader_ai_perf", null) is Dictionary else 0,
		"perf_max_fleet_evals_per_tick": int((rules["trader_ai_perf"] as Dictionary)["max_fleet_evals_per_tick"]) if rules.get("trader_ai_perf", null) is Dictionary else 0,
		"perf_enable_tick_intel_cache": bool((rules["trader_ai_perf"] as Dictionary)["enable_tick_intel_cache"]) if rules.get("trader_ai_perf", null) is Dictionary else false,
		"perf_enable_fast_candidate_pruning": bool((rules["trader_ai_perf"] as Dictionary)["enable_fast_candidate_pruning"]) if rules.get("trader_ai_perf", null) is Dictionary else false,
	})
	if not trader_ai_cfg_res.get("ok", false):
		return trader_ai_cfg_res
	var trader_ai_cfg: Dictionary = trader_ai_cfg_res["config"]

	var bi_rule_v: Variant = rules.get("broker_intel", null)
	var bi_ov: Variant = overrides.get("broker_intel_enabled_override", null)
	var use_broker_intel: bool = (bi_rule_v is Dictionary and bool((bi_rule_v as Dictionary)["enabled"])) if bi_ov == null else bool(bi_ov)
	var broker_intel_net: Variant = null
	var intel_provider: Variant = null
	if use_broker_intel:
		var bi_raw: Dictionary = (bi_rule_v as Dictionary).duplicate(true) if bi_rule_v is Dictionary else {"enabled": true}
		var bi_res: Dictionary = BrokerIntel.create(bi_raw)
		if not bi_res.get("ok", false):
			return bi_res
		broker_intel_net = bi_res["network"]
		intel_provider = broker_intel_net
	else:
		intel_provider = TraderIntel.RealtimeMarketIntelProvider.new()

	var trader_advisor_cfg: Variant = null
	if rules.get("trader_advisor", null) is Dictionary:
		var ta_raw: Dictionary = (rules["trader_advisor"] as Dictionary).duplicate(true)
		ta_raw["ticks_per_day"] = ticks_per_day
		ta_raw["port_min_stay_ticks"] = int(rules["port_min_stay_ticks"])
		ta_raw["min_voyage_ticks"] = int(rules["min_voyage_ticks"])
		ta_raw["default_good_cargo_space"] = rules["default_good_cargo_space"]
		ta_raw["per_good_cargo_spaces"] = per_good_cargo_spaces_bf
		ta_raw["staple_good_ids"] = poor_necessities
		var psd_ov: Variant = overrides.get("prefer_shallow_draft_override", null)
		if psd_ov != null:
			ta_raw["prefer_shallow_draft_for_feeder"] = bool(psd_ov)
		var ta_res: Dictionary = TraderAdvisor.make_config(ta_raw)
		if not ta_res.get("ok", false):
			return ta_res
		trader_advisor_cfg = ta_res["config"]

	var trader_ai: TraderAI = TraderAI.new(
		trader_ai_cfg, intel_provider, trader_advisor_cfg, trader_archetypes
	)

	var ce_eng_res: Dictionary = CityExpansion.create({
		"config": ce_cfg,
		"base_prices": base_prices,
		"recipes_by_output": recipes_by_output,
		"good_tiers": good_tiers,
		"intel_provider": intel_provider,
		"stagger_seed": effective_seed,
	})
	if not ce_eng_res.get("ok", false):
		return ce_eng_res
	var city_expansion_engine: CityExpansion = ce_eng_res["engine"]
	var sorted_city_ids: Array = city_sims.keys()
	sorted_city_ids.sort()
	city_expansion_engine.initialize_phases(sorted_city_ids)
	var ce_max_ev: Variant = overrides.get("city_expansion_max_events", null)
	if ce_max_ev != null and int(ce_max_ev) > 0:
		city_expansion_engine.set_max_recorded_events(int(ce_max_ev))
	elif rules.get("save_retention", null) is Dictionary:
		var sr_max_ev: int = int((rules["save_retention"] as Dictionary).get("city_expansion_max_events", 0))
		if sr_max_ev > 0:
			city_expansion_engine.set_max_recorded_events(sr_max_ev)

	var world_cfg_res: Dictionary = World.make_config({
		"money_scale": money_scale,
		"qty_scale": qty_scale,
		"ticks_per_day": ticks_per_day,
		"port_min_stay_ticks": int(rules["port_min_stay_ticks"]),
		"zero_port_stay_without_cargo": bool(rules.get("zero_port_stay_without_cargo", false)),
		"min_voyage_ticks": int(rules["min_voyage_ticks"]),
		"default_good_cargo_space": _bf_to_intfrac(rules["default_good_cargo_space"]),
		"per_good_cargo_spaces": per_good_cargo_spaces_if,
	})
	if not world_cfg_res.get("ok", false):
		return world_cfg_res
	var world_cfg: Dictionary = world_cfg_res["config"]

	# 8. 船塢維修、淺港駁船與 L4C 動態造船
	var hull_repair_mgr: Variant = null
	if hull_cfg != null:
		var shipyards_by_port: Dictionary = {}
		for cid_v in sorted_city_ids:
			var cid: String = String(cid_v)
			var city_d: Dictionary = city_data_by_id[cid]
			var sim_c: SingleCitySimulation = city_sims[cid]
			var sy_ov: Variant = city_d.get("shipyard", null)
			var owner_acct: Array
			var px_mult: PackedInt64Array
			var sp_mult: PackedInt64Array
			var c_sh: PackedInt64Array
			var g_sh: PackedInt64Array
			var m_sh: PackedInt64Array
			var d_sh: PackedInt64Array
			if sy_ov == null:
				owner_acct = dockyard_accounts[DEFAULT_DOCKYARD_ENTITY_ID]
				px_mult = hull_cfg["default_dockyard_price_multiplier"]
				sp_mult = hull_cfg["default_dockyard_speed_multiplier"]
				c_sh = hull_cfg["default_city_revenue_share"]
				g_sh = hull_cfg["default_gov_revenue_share"]
				m_sh = hull_cfg["default_mars_revenue_share"]
				d_sh = hull_cfg["default_dockyard_revenue_share"]
			else:
				var sy: Dictionary = sy_ov
				owner_acct = _resolve_override_acct(
					ledger, String(sy["owner_account_type"]), String(sy["owner_entity_id"]),
					dockyard_accounts, lighterage_accounts, city_accounts, gov_accounts, false
				)
				if owner_acct.is_empty():
					return _fail_from_state()
				px_mult = hull_cfg["default_dockyard_price_multiplier"] if sy["price_multiplier"] == null else _bf_to_intfrac(sy["price_multiplier"])
				sp_mult = hull_cfg["default_dockyard_speed_multiplier"] if sy["speed_multiplier"] == null else _bf_to_intfrac(sy["speed_multiplier"])
				c_sh = hull_cfg["default_city_revenue_share"] if sy["city_revenue_share"] == null else _bf_to_intfrac(sy["city_revenue_share"])
				g_sh = hull_cfg["default_gov_revenue_share"] if sy["gov_revenue_share"] == null else _bf_to_intfrac(sy["gov_revenue_share"])
				m_sh = hull_cfg["default_mars_revenue_share"] if sy["mars_revenue_share"] == null else _bf_to_intfrac(sy["mars_revenue_share"])
				d_sh = hull_cfg["default_dockyard_revenue_share"] if sy["dockyard_revenue_share"] == null else _bf_to_intfrac(sy["dockyard_revenue_share"])

			var owner_t_i: int = Ledger.ACCOUNT_TYPE_VALUES.find(String(owner_acct[0]))
			var muni_ref: Array = sim_c.municipal_treasury_account()
			var muni_t_i: int = Ledger.ACCOUNT_TYPE_VALUES.find(String(muni_ref[0]))
			var gov_ref: Array = gov_accounts[String(city_d["gov_id"])]
			var sy_mk: Dictionary = HullRepair.make_shipyard({
				"port_id": cid,
				"owner_account": ledger.find_account(owner_t_i, String(owner_acct[1])),
				"city_account": ledger.find_account(muni_t_i, String(muni_ref[1])),
				"gov_account": ledger.find_account(Ledger.AccountType.GOV, String(gov_ref[1])),
				"price_multiplier": px_mult,
				"speed_multiplier": sp_mult,
				"city_share": c_sh,
				"gov_share": g_sh,
				"mars_share": m_sh,
				"dockyard_share": d_sh,
				"consume_materials": hull_cfg["enable_consumable_materials"],
			}, ledger)
			if not sy_mk.get("ok", false):
				return sy_mk
			shipyards_by_port[cid] = sy_mk["shipyard"]

		var hrm_res: Dictionary = HullRepairManager.create(hull_cfg, shipyards_by_port, ticks_per_day, money_scale)
		if not hrm_res.get("ok", false):
			return hrm_res
		hull_repair_mgr = hrm_res["manager"]

	var harbor_lighterage_mgr: Variant = null
	if lighterage_cfg != null:
		var ports_by_id: Dictionary = {}
		for city_v in world_map["cities"]:
			var city_d: Dictionary = city_v
			var cid: String = String(city_d["city_id"])
			var sim_c: SingleCitySimulation = city_sims[cid]
			var lt_ov: Variant = city_d.get("lighterage", null)
			var lt_owner: Array
			var lt_sh: PackedInt64Array
			var lt_c: PackedInt64Array
			var lt_g: PackedInt64Array
			var lt_m: PackedInt64Array
			if lt_ov == null:
				lt_owner = lighterage_accounts[DEFAULT_LIGHTERAGE_ENTITY_ID]
				lt_sh = lighterage_cfg["default_lighterage_revenue_share"]
				lt_c = lighterage_cfg["default_city_revenue_share"]
				lt_g = lighterage_cfg["default_gov_revenue_share"]
				lt_m = lighterage_cfg["default_mars_revenue_share"]
			else:
				var lt: Dictionary = lt_ov
				lt_owner = _resolve_override_acct(
					ledger, String(lt["owner_account_type"]), String(lt["owner_entity_id"]),
					dockyard_accounts, lighterage_accounts, city_accounts, gov_accounts, true
				)
				if lt_owner.is_empty():
					return _fail_from_state()
				lt_sh = lighterage_cfg["default_lighterage_revenue_share"] if lt["lighterage_revenue_share"] == null else _bf_to_intfrac(lt["lighterage_revenue_share"])
				lt_c = lighterage_cfg["default_city_revenue_share"] if lt["city_revenue_share"] == null else _bf_to_intfrac(lt["city_revenue_share"])
				lt_g = lighterage_cfg["default_gov_revenue_share"] if lt["gov_revenue_share"] == null else _bf_to_intfrac(lt["gov_revenue_share"])
				lt_m = lighterage_cfg["default_mars_revenue_share"] if lt["mars_revenue_share"] == null else _bf_to_intfrac(lt["mars_revenue_share"])
			ports_by_id[cid] = {
				"port_id": cid,
				"harbor_depth": String(city_d["harbor_depth"]),
				"owner_account": lt_owner,
				"city_account": sim_c.municipal_treasury_account(),
				"gov_account": gov_accounts[String(city_d["gov_id"])],
				"lighterage_share": lt_sh,
				"city_share": lt_c,
				"gov_share": lt_g,
				"mars_share": lt_m,
			}
		harbor_lighterage_mgr = HarborLighterage.new(lighterage_cfg, ports_by_id, money_scale)
		if not (harbor_lighterage_mgr as HarborLighterage).is_valid:
			return _fail_from_state()

	var shipbuilding_mgr: Variant = null
	if sb_cfg != null:
		var all_good_base_prices: Dictionary = {}
		for g_v in bundle["goods"]:
			var gd: Dictionary = g_v
			all_good_base_prices[String(gd["good_id"])] = gd["base_price"]
		var build_mats_by_st: Dictionary = {}
		for st_v in bundle["ship_types"]:
			var st: Dictionary = st_v
			build_mats_by_st[String(st["ship_type_id"])] = st["build_materials"]

		var def_pm: Variant = hull_cfg["default_dockyard_price_multiplier"] if hull_cfg != null else [DEFAULT_MULT_NUM, DEFAULT_MULT_DEN]
		var def_sm: Variant = hull_cfg["default_dockyard_speed_multiplier"] if hull_cfg != null else [DEFAULT_MULT_NUM, DEFAULT_MULT_DEN]
		var def_cs: Variant = hull_cfg["default_city_revenue_share"] if hull_cfg != null else [ZERO_NUM, DEFAULT_MULT_DEN]
		var def_gs: Variant = hull_cfg["default_gov_revenue_share"] if hull_cfg != null else [ZERO_NUM, DEFAULT_MULT_DEN]
		var def_ms: Variant = hull_cfg["default_mars_revenue_share"] if hull_cfg != null else [ZERO_NUM, DEFAULT_MULT_DEN]
		var def_ds: Variant = hull_cfg["default_dockyard_revenue_share"] if hull_cfg != null else [DEFAULT_MULT_NUM, DEFAULT_MULT_DEN]

		var sb_facilities: Dictionary = {}
		for city_v in world_map["cities"]:
			var city_d: Dictionary = city_v
			var cid: String = String(city_d["city_id"])
			var sim_c: SingleCitySimulation = city_sims[cid]
			var sy_ov: Variant = city_d.get("shipyard", null)
			var sb_owner: Array
			var sb_pm: Variant
			var sb_sm: Variant
			var sb_cs: Variant
			var sb_gs: Variant
			var sb_ms: Variant
			var sb_ds: Variant
			if sy_ov == null:
				sb_owner = dockyard_accounts[DEFAULT_DOCKYARD_ENTITY_ID]
				sb_pm = def_pm
				sb_sm = def_sm
				sb_cs = def_cs
				sb_gs = def_gs
				sb_ms = def_ms
				sb_ds = def_ds
			else:
				var sy: Dictionary = sy_ov
				sb_owner = _resolve_override_acct(
					ledger, String(sy["owner_account_type"]), String(sy["owner_entity_id"]),
					dockyard_accounts, lighterage_accounts, city_accounts, gov_accounts, false
				)
				if sb_owner.is_empty():
					return _fail_from_state()
				sb_pm = def_pm if sy["price_multiplier"] == null else sy["price_multiplier"]
				sb_sm = def_sm if sy["speed_multiplier"] == null else sy["speed_multiplier"]
				sb_cs = def_cs if sy["city_revenue_share"] == null else sy["city_revenue_share"]
				sb_gs = def_gs if sy["gov_revenue_share"] == null else sy["gov_revenue_share"]
				sb_ms = def_ms if sy["mars_revenue_share"] == null else sy["mars_revenue_share"]
				sb_ds = def_ds if sy["dockyard_revenue_share"] == null else sy["dockyard_revenue_share"]

			var sy_tier_v: Variant = city_d.get("shipyard_tier", null)
			var resolved_tier: String
			if sy_tier_v != null:
				resolved_tier = String(sy_tier_v)
			elif String(city_d["harbor_depth"]) == HarborLighterage.DEPTH_DEEP:
				resolved_tier = String(sb_cfg["default_deep_shipyard_tier"])
			else:
				resolved_tier = String(sb_cfg["default_shallow_shipyard_tier"])

			var sy_regs_v: Variant = city_d.get("shipyard_regions", [])
			var resolved_regs: Array = Array(sy_regs_v) if (sy_regs_v is Array and not (sy_regs_v as Array).is_empty()) else [node_regions[cid]]
			var fac_res: Dictionary = Shipbuilding.make_facility({
				"port_id": cid,
				"tier": resolved_tier,
				"shipyard_regions": resolved_regs,
				"owner_account": sb_owner,
				"city_treasury_account": sim_c.municipal_treasury_account(),
				"gov_account": gov_accounts[String(city_d["gov_id"])],
				"price_multiplier": sb_pm,
				"speed_multiplier": sb_sm,
				"city_share": sb_cs,
				"gov_share": sb_gs,
				"mars_share": sb_ms,
				"dockyard_share": sb_ds,
			})
			if not fac_res.get("ok", false):
				return fac_res
			sb_facilities[cid] = fac_res["facility"]

		shipbuilding_mgr = Shipbuilding.create(
			sb_cfg, sb_facilities, ship_type_specs, build_mats_by_st,
			active_goods_by_id, all_good_base_prices, money_scale, qty_scale, ship_hull_scale
		)
		if shipbuilding_mgr == null:
			return _fail_from_state()

	# 9. 建立獨立會計損益引擎（標準建設 CapEx ＋ 初始基準）
	var h_cash_ratio: Array = (
		ce_cfg["housing_construction_cash_cost_ratio_of_materials"]
		if ce_cfg.get("housing_construction_cash_cost_ratio_of_materials", null) != null
		else ce_cfg["construction_cash_cost_ratio_of_materials"]
	)
	var h_mat_base: Array = BigFrac.zero()
	var h_mats_map: Dictionary = ce_cfg["housing_build_materials"]
	for gid_v in h_mats_map:
		var gid: String = String(gid_v)
		var q_ceil_raw: int = _qty_ceil_raw(h_mats_map[gid_v], qty_scale)
		var q_frac: Array = BigFrac.make_ints(q_ceil_raw, qty_scale)
		h_mat_base = BigFrac.add(h_mat_base, BigFrac.mul(q_frac, (goods_map[gid] as Dictionary)["base_price"]))
	var housing_std_capex_raw: int = (
		Pricing.big_frac_to_money_raw(h_mat_base, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
		+ Pricing.big_frac_to_money_raw(BigFrac.mul(h_mat_base, h_cash_ratio), money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
	)

	var workshop_std_capex_by_tier_raw: Dictionary = {}
	var ws_mats_by_tier: Dictionary = ce_cfg["workshop_build_materials_by_tier"]
	var ws_cash_ratio: Array = ce_cfg["construction_cash_cost_ratio_of_materials"]
	var ws_cash_ratio_by_tier_raw_v: Variant = ce_cfg.get("workshop_construction_cash_cost_ratio_of_materials_by_tier", null)
	var ws_cash_ratio_by_tier: Dictionary = {}
	for t_v in ws_mats_by_tier:
		var t_lvl: int = int(t_v)
		var eff_ws_ratio: Array = ws_cash_ratio
		if ws_cash_ratio_by_tier_raw_v is Dictionary:
			var wscr_d: Dictionary = ws_cash_ratio_by_tier_raw_v as Dictionary
			if wscr_d.has(t_lvl):
				eff_ws_ratio = wscr_d[t_lvl] as Array
			elif wscr_d.has(str(t_lvl)):
				eff_ws_ratio = wscr_d[str(t_lvl)] as Array
		ws_cash_ratio_by_tier[t_lvl] = eff_ws_ratio
		var w_mat_base: Array = BigFrac.zero()
		var t_mats: Dictionary = ws_mats_by_tier[t_v]
		for gid_v in t_mats:
			var gid: String = String(gid_v)
			var q_ceil_raw2: int = _qty_ceil_raw(t_mats[gid_v], qty_scale)
			var q_frac2: Array = BigFrac.make_ints(q_ceil_raw2, qty_scale)
			w_mat_base = BigFrac.add(w_mat_base, BigFrac.mul(q_frac2, (goods_map[gid] as Dictionary)["base_price"]))
		workshop_std_capex_by_tier_raw[t_lvl] = (
			Pricing.big_frac_to_money_raw(w_mat_base, money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
			+ Pricing.big_frac_to_money_raw(BigFrac.mul(w_mat_base, eff_ws_ratio), money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES)
		)

	var acc_res: Dictionary = Accounting.create(
		money_scale, qty_scale, housing_std_capex_raw,
		int(ce_cfg["housing_standard_beds"]), workshop_std_capex_by_tier_raw,
		Accounting.DEFAULT_DAYS_PER_YEAR
	)
	if not acc_res.get("ok", false):
		return acc_res
	var accounting_engine: Accounting = acc_res["engine"]

	var pp_cfg: Variant = overrides.get("port_projects_config", null)
	if pp_cfg == null:
		var pp_cfg_res: Dictionary = PortProjects.load_default_config()
		if not bool(pp_cfg_res.get("ok", false)):
			return pp_cfg_res
		pp_cfg = pp_cfg_res["config"]
	var pp_base_prices: Dictionary = {}
	for g_v in bundle["goods"]:
		var gd: Dictionary = g_v
		pp_base_prices[String(gd["good_id"])] = gd["base_price"]
	var pp_res: Dictionary = PortProjects.create(
		pp_cfg, pp_base_prices, active_good_ids_arr, qty_scale, money_scale
	)
	if not bool(pp_res.get("ok", false)):
		return pp_res
	var port_project_mgr: PortProjects = pp_res["manager"]

	var pir_cfg: Variant = overrides.get("player_industry_rules", null)
	if pir_cfg == null:
		var pir_res: Dictionary = PlayerIndustryRules.load_config()
		if not bool(pir_res.get("ok", false)):
			return pir_res
		pir_cfg = pir_res["config"]
	else:
		var pir_parse: Dictionary = PlayerIndustryRules.parse_config(pir_cfg)
		if not bool(pir_parse.get("ok", false)):
			return pir_parse
		pir_cfg = pir_parse["config"]

	var h_req_raw: Dictionary = {}
	for gid_v in h_mats_map:
		var gid_s: String = String(gid_v)
		h_req_raw[gid_s] = _qty_ceil_raw(h_mats_map[gid_v], qty_scale)
	var h_cash_cost_raw: int = CityExpansion.compute_cash_cost_raw(
		h_mats_map, pp_base_prices, h_cash_ratio, money_scale
	)
	var h_lr_by_zone_raw: Dictionary = {}
	for z_s in [HOUSING_RING_INNER, HOUSING_RING_OUTER, HOUSING_RING_SUBURB]:
		if eff_land_rent_enabled and housing_lr_map.has(z_s):
			var lr_bf: Array = _to_big_frac(housing_lr_map[z_s])
			if lr_bf.is_empty():
				return _fail_from_state()
			h_lr_by_zone_raw[z_s] = Pricing.big_frac_to_money_raw(
				lr_bf, money_scale, FixedPoint.MoneyRounding.CITY_PAYS
			)
		else:
			h_lr_by_zone_raw[z_s] = 0

	var ws_req_by_tier_raw: Dictionary = {}
	var ws_cash_by_tier_raw: Dictionary = {}
	var ws_lr_by_tier_raw: Dictionary = {}
	for t_v in ws_mats_by_tier:
		var t_lvl: int = int(t_v)
		var t_mats_bf: Dictionary = ws_mats_by_tier[t_v]
		var t_mats_raw: Dictionary = {}
		for gid_v in t_mats_bf:
			var gid_s2: String = String(gid_v)
			t_mats_raw[gid_s2] = _qty_ceil_raw(t_mats_bf[gid_v], qty_scale)
		ws_req_by_tier_raw[t_lvl] = t_mats_raw
		ws_cash_by_tier_raw[t_lvl] = CityExpansion.compute_cash_cost_raw(
			t_mats_bf, pp_base_prices, ws_cash_ratio_by_tier.get(t_lvl, ws_cash_ratio), money_scale
		)
		var wlr_raw_v: Variant = null
		if eff_land_rent_enabled:
			if workshop_lr_map.has(t_lvl):
				wlr_raw_v = workshop_lr_map[t_lvl]
			elif workshop_lr_map.has(str(t_lvl)):
				wlr_raw_v = workshop_lr_map[str(t_lvl)]
		if wlr_raw_v != null:
			var wlr_bf: Array = _to_big_frac(wlr_raw_v)
			if wlr_bf.is_empty():
				return _fail_from_state()
			ws_lr_by_tier_raw[t_lvl] = Pricing.big_frac_to_money_raw(
				wlr_bf, money_scale, FixedPoint.MoneyRounding.CITY_PAYS
			)
		else:
			ws_lr_by_tier_raw[t_lvl] = 0

	var player_build_catalog: Dictionary = {
		"housing_standard_beds": int(ce_cfg["housing_standard_beds"]),
		"housing_build_days": int(ce_cfg["housing_build_days"]),
		"housing_required_materials_raw": h_req_raw,
		"housing_cash_cost_raw": h_cash_cost_raw,
		"housing_cash_cost_ratio": h_cash_ratio,
		"housing_land_rent_by_zone_raw": h_lr_by_zone_raw,
		"workshop_build_days": int(ce_cfg["workshop_build_days"]),
		"workshop_required_materials_by_tier_raw": ws_req_by_tier_raw,
		"workshop_cash_cost_by_tier_raw": ws_cash_by_tier_raw,
		"workshop_cash_cost_ratio": ws_cash_ratio,
		"workshop_cash_cost_ratio_by_tier": ws_cash_ratio_by_tier,
		"workshop_land_rent_by_tier_raw": ws_lr_by_tier_raw,
		"recipes_by_output": recipes_by_output.duplicate(true),
		"base_prices": pp_base_prices,
		"active_good_ids": active_good_ids_arr.duplicate(),
		"good_tiers": good_tiers.duplicate(),
		"land_rent_enabled": eff_land_rent_enabled,
	}

	# 9.5 建立 Stage 1 雙層海網、五大通商圈治理與官府採辦引擎
	var mn_raw_v: Variant = rules.get("maritime_network_raw", null)
	var mn_raw: Dictionary = mn_raw_v as Dictionary if mn_raw_v is Dictionary else {}
	var mn_cfg_in: Dictionary = {
		"cells_per_track_dot": int(mn_raw.get("cells_per_track_dot", 4)),
		"allow_shallow_ship_on_open_sea": bool(mn_raw.get("allow_shallow_ship_on_open_sea", true)),
	}
	if mn_raw.has("coastal_wear_multiplier"):
		mn_cfg_in["coastal_wear_multiplier"] = _bf_to_intfrac(mn_raw["coastal_wear_multiplier"])
	if mn_raw.has("open_sea_wear_multiplier"):
		mn_cfg_in["open_sea_wear_multiplier"] = _bf_to_intfrac(mn_raw["open_sea_wear_multiplier"])
	if mn_raw.has("chokepoint_strait_wear_multiplier"):
		mn_cfg_in["chokepoint_strait_wear_multiplier"] = _bf_to_intfrac(mn_raw["chokepoint_strait_wear_multiplier"])
	var mn_cfg_res: Dictionary = MaritimeNetwork.make_config(mn_cfg_in)
	if not bool(mn_cfg_res.get("ok", false)):
		return mn_cfg_res
	var mn_res: Dictionary = MaritimeNetwork.create(sea_chart, mn_cfg_res["config"], node_coords)
	if not bool(mn_res.get("ok", false)):
		return mn_res
	var maritime_network: MaritimeNetwork = mn_res["network"]

	var city_to_circle: Dictionary = {}
	var city_local_label: Dictionary = {}
	var city_gov_title: Dictionary = {}
	var city_base_tax: Dictionary = {}
	for c_v in world_map["cities"]:
		var cd: Dictionary = c_v
		var cid_m: String = String(cd["city_id"])
		var tc_m: String = String(cd.get("trade_circle_id", ""))
		if tc_m.is_empty():
			tc_m = String(cd["gov_id"])
		city_to_circle[cid_m] = tc_m
		var lbl_m: String = String(cd.get("local_polity_label", ""))
		city_local_label[cid_m] = lbl_m if not lbl_m.is_empty() else String(cd["name_zh_tw"])
		var gt_m: String = String(cd.get("governor_title", ""))
		city_gov_title[cid_m] = gt_m if not gt_m.is_empty() else "甲必丹"
		city_base_tax[cid_m] = _to_big_frac(cd["trade_tax_rate"])

	var polity_gov: Variant = null
	var pg_raw_v: Variant = rules.get("polity_governance_raw", null)
	var pg_ov: Variant = overrides.get("polity_governance_enabled_override", null)
	if pg_raw_v is Dictionary or pg_ov == true:
		var pg_raw: Dictionary = (pg_raw_v as Dictionary).duplicate(true) if pg_raw_v is Dictionary else {}
		if pg_ov != null:
			pg_raw["enabled"] = bool(pg_ov)
		var pp_raw_v: Variant = rules.get("port_projects_raw", null)
		var pp_raw_d: Dictionary = pp_raw_v as Dictionary if pp_raw_v is Dictionary else {}
		var pg_cfg_res: Dictionary = PolityGovernance.make_config(pg_raw, pp_raw_d)
		if not bool(pg_cfg_res.get("ok", false)):
			return pg_cfg_res
		var pg_create_res: Dictionary = PolityGovernance.create(
			pg_cfg_res["config"], money_scale, qty_scale,
			city_to_circle, city_local_label, city_gov_title, city_base_tax
		)
		if not bool(pg_create_res.get("ok", false)):
			return pg_create_res
		polity_gov = pg_create_res["system"]
		(polity_gov as PolityGovernance).set_excluded_trader_ids(official_routes.keys())
		for tr_v in selected_rivals:
			var tr_d: Dictionary = tr_v
			var tr_fleets: Array = tr_d.get("fleets", []) as Array
			if not tr_fleets.is_empty():
				var tid_s: String = String(tr_d["trader_id"])
				var home_p: String = String((tr_fleets[0] as Dictionary)["home_port_id"])
				(polity_gov as PolityGovernance).initialize_starting_standing(trader_accounts[tid_s], home_p)
		if player_acct_out != null and player_home_port_out != null:
			(polity_gov as PolityGovernance).initialize_starting_standing(player_acct_out as Array, String(player_home_port_out))

	var official_proc_eng: Variant = null
	var op_raw_v: Variant = rules.get("official_procurement_raw", null)
	var op_ov: Variant = overrides.get("official_procurement_enabled_override", null)
	if op_raw_v is Dictionary or op_ov == true:
		var op_raw: Dictionary = (op_raw_v as Dictionary).duplicate(true) if op_raw_v is Dictionary else {}
		if op_ov != null:
			op_raw["enabled"] = bool(op_ov)
		var op_cfg_res: Dictionary = OfficialProcurement.make_config(op_raw)
		if not bool(op_cfg_res.get("ok", false)):
			return op_cfg_res
		var op_create_res: Dictionary = OfficialProcurement.create(
			op_cfg_res["config"], money_scale, qty_scale, city_to_circle, good_tiers
		)
		if not bool(op_create_res.get("ok", false)):
			return op_create_res
		official_proc_eng = op_create_res["engine"]

	var muni_cfg_v: Variant = overrides.get("municipal_rules", null)
	var muni_cfg: Dictionary = {}
	if muni_cfg_v == null:
		var m_load: Dictionary = MunicipalRules.load_config()
		if not bool(m_load.get("ok", false)):
			return m_load
		muni_cfg = m_load["config"]
	else:
		var m_parse: Dictionary = MunicipalRules.parse_config(muni_cfg_v)
		if not bool(m_parse.get("ok", false)):
			return m_parse
		muni_cfg = m_parse["config"]
	var pg_active: bool = polity_gov != null and (polity_gov as PolityGovernance).enabled()
	var muni_default: bool = false if pg_active else overrides.has("player_start")
	var muni_enabled: bool = bool(overrides.get("municipal_governance_enabled", muni_default))
	var muni_res: Dictionary = MunicipalGovernance.create(muni_enabled, muni_cfg, money_scale)
	if not bool(muni_res.get("ok", false)):
		return muni_res
	var municipal_gov: MunicipalGovernance = muni_res["manager"]

	# 9.9 建立 Stage 2 酒館水手池／軍械、並行海戰與定量海寇調度器
	var tavern_mgr: Variant = null
	var tv_raw_v: Variant = rules.get("tavern_raw", null)
	var tv_ov: Variant = overrides.get("tavern_enabled_override", null)
	if tv_raw_v is Dictionary or tv_ov == true:
		var tv_raw: Dictionary = tv_raw_v as Dictionary if tv_raw_v is Dictionary else {}
		var tv_cfg: Dictionary = Tavern.make_config(tv_raw, tv_ov)
		tavern_mgr = Tavern.new(tv_cfg, money_scale, qty_scale)

	var naval_combat_sys: Variant = null
	var nc_raw_v: Variant = rules.get("naval_combat_raw", null)
	var nc_ov: Variant = overrides.get("naval_combat_enabled_override", null)
	if nc_raw_v is Dictionary or nc_ov == true:
		var nc_raw: Dictionary = nc_raw_v as Dictionary if nc_raw_v is Dictionary else {}
		var nc_cfg: Dictionary = NavalCombat.make_config(nc_raw, nc_ov)
		naval_combat_sys = NavalCombat.new(nc_cfg, money_scale, qty_scale, ship_type_specs, effective_seed)

	var pirate_dir: Variant = null
	var pd_raw_v: Variant = rules.get("pirate_director_raw", null)
	var pd_ov: Variant = overrides.get("pirate_director_enabled_override", null)
	if pd_raw_v is Dictionary or pd_ov == true:
		var pd_raw: Dictionary = pd_raw_v as Dictionary if pd_raw_v is Dictionary else {}
		var pd_cfg: Dictionary = PirateDirector.make_config(pd_raw, pd_ov)
		pirate_dir = PirateDirector.new(pd_cfg, ship_type_specs, ship_hull_scale)

	var bms_short: int = BrokerMacroStats.DEFAULT_SHORT_WINDOW_DAYS
	var bms_long: int = BrokerMacroStats.DEFAULT_LONG_WINDOW_DAYS
	var bms_stale: int = BrokerMacroStats.DEFAULT_STALE_AGE_DAYS
	if bi_rule_v is Dictionary:
		var bi_d: Dictionary = bi_rule_v as Dictionary
		bms_short = int(bi_d.get("macro_stats_short_window_days", bms_short))
		bms_long = int(bi_d.get("macro_stats_long_window_days", bms_long))
		bms_stale = int(bi_d.get("macro_stats_stale_age_days", bms_stale))
	var bms_goods: Array = []
	for g_v in active_goods:
		bms_goods.append(String((g_v as Dictionary)["good_id"]))
	var bms_player_id: String = String(player_id_out) if (player_id_out != null and String(player_id_out) != "") else BrokerMacroStats.DEFAULT_PLAYER_ENTITY_ID
	var broker_macro_stats: BrokerMacroStats = BrokerMacroStats.new(
		city_sims.keys(),
		bms_goods,
		bms_short,
		bms_long,
		bms_stale,
		bms_player_id
	)

	# 10. 組裝 MultiCityWorld 並初始化牙行基準快照與商會顧問首輪使命
	var world_res: Dictionary = World.create({
		"config": world_cfg,
		"sea_chart": sea_chart,
		"ledger": ledger,
		"cities": city_sims,
		"fleet_registry": fleet_registry,
		"trader_ai_handler": trader_ai,
		"city_expansion_handler": city_expansion_engine,
		"intel_sync_hook": broker_intel_net,
		"broker_macro_stats": broker_macro_stats,
		"hull_repair_manager": hull_repair_mgr,
		"harbor_lighterage_manager": harbor_lighterage_mgr,
		"shipbuilding_manager": shipbuilding_mgr,
		"port_project_manager": port_project_mgr,
		"municipal_governance": municipal_gov,
		"maritime_network": maritime_network,
		"polity_governance": polity_gov,
		"official_procurement_engine": official_proc_eng,
		"tavern_manager": tavern_mgr,
		"naval_combat": naval_combat_sys,
		"pirate_director": pirate_dir,
		"accounting_engine": accounting_engine,
		"player_industry_rules": pir_cfg,
		"player_build_catalog": player_build_catalog,
		"property_acquisition_raw": rules.get("property_acquisition_raw", null),
		"emergency_relief_raw": rules.get("emergency_relief_raw", null),
		"auto_route_rules": rules.get("auto_route", null),
		"world_seed": effective_seed,
	})
	if not world_res.get("ok", false):
		return world_res
	var world: World = world_res["world"]
	var official_staple_svc: OfficialStapleService = null
	if not official_routes.is_empty():
		official_staple_svc = OfficialStapleService.new(os_raw_d, official_routes, official_names)
		world.set_official_staple_service(official_staple_svc)
	var rival_evolver: RivalFleetEvolver = null
	var rival_director: Variant = null
	if not rival_doctrines.is_empty() and not rt_raw_d.is_empty():
		rival_evolver = RivalFleetEvolver.new(
			rt_raw_d, rival_doctrines, rival_home_ports, rival_names,
			eff_r_preset, eff_r_agg, initial_fleet_created_ticks,
			eff_r_diff, eff_r_tf, eff_r_ind, eff_r_pol
		)
		world.set_rival_fleet_evolver(rival_evolver)
		if bool(rt_raw_d.get("director_enabled", true)):
			var RTD = load("res://core/shipping/rival_tycoon_director.gd")
			if RTD != null:
				rival_director = RTD.new(
					rt_raw_d, rival_doctrines, rival_home_ports, eff_r_preset, city_circles_sel,
					eff_r_diff, eff_r_tf, eff_r_ind, eff_r_pol
				)
				world.set_rival_tycoon_director(rival_director)
	var warehouse_keeper: Variant = null
	var WKScript = load("res://core/economy/warehouse_keeper.gd")
	if WKScript != null:
		var wk_raw_v: Variant = rules.get("warehouse_keeper_raw", {})
		var wk_raw_d: Dictionary = wk_raw_v as Dictionary if wk_raw_v is Dictionary else {}
		warehouse_keeper = WKScript.new(wk_raw_d, money_scale, qty_scale)
		world.set_warehouse_keeper(warehouse_keeper)
	var market_share_engine: Variant = null
	var ms_cfg_v: Variant = rules.get("market_share_titles", null)
	if ms_cfg_v is Dictionary:
		var MSScript = load("res://core/economy/market_share.gd")
		if MSScript != null:
			var ms_good_tiers: Dictionary = {}
			var ms_good_names: Dictionary = {}
			for g_v in active_goods:
				var gd: Dictionary = g_v as Dictionary
				var g_id: String = String(gd["good_id"])
				ms_good_tiers[g_id] = int(gd["tier"])
				ms_good_names[g_id] = String(gd["name_zh_tw"])
			var ms_circle_ports: Dictionary = {}
			var ms_city_names: Dictionary = {}
			for c_ms_v in world_map["cities"]:
				var cd_ms: Dictionary = c_ms_v as Dictionary
				var c_id: String = String(cd_ms["city_id"])
				ms_city_names[c_id] = String(cd_ms["name_zh_tw"])
				var cir_id: String = String(city_circles_sel.get(c_id, ""))
				if not cir_id.is_empty():
					if not ms_circle_ports.has(cir_id):
						ms_circle_ports[cir_id] = []
					(ms_circle_ports[cir_id] as Array).append(c_id)
			var ms_circle_names: Dictionary = {}
			for g_ms_v in world_map["governments"]:
				var gv_ms: Dictionary = g_ms_v as Dictionary
				ms_circle_names[String(gv_ms["gov_id"])] = String(gv_ms["name_zh_tw"])
			market_share_engine = MSScript.new(
				ms_cfg_v as Dictionary,
				ms_good_tiers,
				ms_good_names,
				city_circles_sel,
				ms_circle_ports,
				ms_circle_names,
				ms_city_names,
				official_routes.keys()
			)
			if world.has_method("set_market_share_engine"):
				world.set_market_share_engine(market_share_engine)
	world.set_trader_meta(trader_display_names, trader_actor_tiers)
	world.ensure_city_grids_initialized(rules.get("city_grid", {}) as Dictionary if rules.get("city_grid", null) is Dictionary else {})

	if broker_intel_net != null:
		var bi_init_res: Dictionary = (broker_intel_net as BrokerIntel).initialize_world(world.world_ctx(), DEFAULT_DAY_ZERO_TICK)
		if not bi_init_res.get("ok", false):
			return bi_init_res
	if trader_advisor_cfg != null and bool((trader_advisor_cfg as Dictionary)["enabled"]):
		trader_ai.initialize_advisor_mandates(world.world_ctx(), DEFAULT_DAY_ZERO_TICK)

	return {
		"ok": true,
		"built": {
			"bundle": bundle,
			"world": world,
			"ledger": ledger,
			"sea_chart": sea_chart,
			"maritime_network": maritime_network,
			"polity_governance": polity_gov,
			"official_procurement_engine": official_proc_eng,
			"tavern_manager": tavern_mgr,
			"naval_combat": naval_combat_sys,
			"pirate_director": pirate_dir,
			"price_model": price_model,
			"city_configs": city_configs,
			"world_config": world_cfg,
			"trader_ai_config": trader_ai_cfg,
			"trader_ai": trader_ai,
			"official_staple_service": official_staple_svc,
			"rival_fleet_evolver": rival_evolver,
			"rival_tycoon_director": rival_director,
			"warehouse_keeper": warehouse_keeper,
			"market_share": market_share_engine,
			"trader_display_names": trader_display_names,
			"trader_actor_tiers": trader_actor_tiers,
			"rival_meta": rival_meta,
			"rival_count": selected_rivals.size(),
			"rival_starting_preset_id": eff_r_preset,
			"rival_aggression": eff_r_agg,
			"mirror_player_start": eff_mirror_player_start,
			"rival_difficulty_preset": eff_r_diff,
			"rival_trade_fleet_profile": eff_r_tf,
			"rival_industry_profile": eff_r_ind,
			"rival_politics_profile": eff_r_pol,
			"steward_normal_message_auto_archive_days": int(rules.get("steward_normal_message_auto_archive_days", 15)),
			"warehouse_keeper_default_max_stock_cap": int(rules.get("warehouse_keeper_default_max_stock_cap", 0)),
			"ship_types": ship_type_specs,
			"gov_accounts": gov_accounts,
			"city_accounts": city_accounts,
			"trader_accounts": trader_accounts,
			"trader_archetypes": trader_archetypes,
			"city_expansion_config": ce_cfg,
			"city_expansion_engine": city_expansion_engine,
			"broker_intel": broker_intel_net,
			"broker_macro_stats": broker_macro_stats,
			"trader_advisor_config": trader_advisor_cfg,
			"dockyard_accounts": dockyard_accounts,
			"hull_repair_config": hull_cfg,
			"hull_repair_manager": hull_repair_mgr,
			"lighterage_accounts": lighterage_accounts,
			"harbor_lighterage_config": lighterage_cfg,
			"harbor_lighterage_manager": harbor_lighterage_mgr,
			"accounting_engine": accounting_engine,
			"shipbuilding_config": sb_cfg,
			"shipbuilding_manager": shipbuilding_mgr,
			"port_projects_config": pp_cfg,
			"port_project_manager": port_project_mgr,
			"municipal_rules": muni_cfg,
			"municipal_governance": municipal_gov,
			"player_industry_rules": pir_cfg,
			"player_build_catalog": player_build_catalog,
			"city_treasury_accounts": city_treasury_accounts,
			"city_lord_accounts": city_lord_accounts,
			"player_id": player_id_out,
			"player_account": player_acct_out,
			"player_home_port_id": player_home_port_out,
			"player_initial_fleet_id": player_fleet_id_out,
		},
	}
