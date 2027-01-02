extends RefCounted
## Layer 8 多城市世界總時鐘與 M6 玩家操作介面。
## 對應 src/silver_sim/world.py（WorldSimulationConfig ＋ MultiCityWorld）：
##   - 24 tick 世界主循環（Step 0 待激活造船單 → Step 1 航行靠港／牙行郵袋／船損／駁船
##     → Step 2 停港玩家自動航線與散商 AI 確定性排程 → Step 3 末 tick 全圖 Steps 1–11 同步日結）
##   - 可重用 world_ctx 快取橋接（原地同步各城摘要與倉庫清單，避免每 tick 大量配置字典）
##   - 完整 M6 玩家手動／自動航線／統銷急單／修船／拆併船隊／造船廠下單退單領船介面
##   - 全圖金錢守恆 ＋ 全世界（倉庫＋船艙＋施工＋造船消耗）貨物雙重守恆 ＋ 獨立會計事件消費

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")

const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const WarehouseRegistry = preload("res://core/economy/warehouse_registry.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Market = preload("res://core/economy/market.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const Accounting = preload("res://core/economy/accounting.gd")

const SeaChart = preload("res://core/world/sea_chart.gd")
const CargoHold = preload("res://core/shipping/cargo_hold.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")
const HullRepair = preload("res://core/shipping/hull_repair.gd")
const HullRepairManager = preload("res://core/shipping/hull_repair_manager.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const Construction = preload("res://core/economy/construction.gd")
const PortProjects = preload("res://core/world/port_projects.gd")
const PlayerIndustryRules = preload("res://core/world/player_industry_rules.gd")
const MunicipalRules = preload("res://core/world/municipal_rules.gd")
const MunicipalGovernance = preload("res://core/world/municipal_governance.gd")
const MaritimeNetwork = preload("res://core/world/maritime_network.gd")
const PolityGovernance = preload("res://core/world/polity_governance.gd")
const OfficialProcurement = preload("res://core/world/official_procurement.gd")
const BrokerMacroStats = preload("res://core/shipping/broker_macro_stats.gd")
const Tavern = preload("res://core/world/tavern.gd")
const NavalCombat = preload("res://core/world/naval_combat.gd")
const PirateDirector = preload("res://core/world/pirate_director.gd")
const CityGrid = preload("res://core/world/city_grid.gd")
const PropertyAcquisition = preload("res://core/economy/property_acquisition.gd")
const MarketShareEngine = preload("res://core/economy/market_share.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"
const ERR_RUNTIME: String = "RuntimeError"
const ERR_OWNERSHIP: String = "FleetOwnershipError"
const ERR_PERMISSION: String = "PermissionError"
const ERR_PREREQ: String = "PrerequisiteError"
const ERR_NOT_DOCKED: String = "FleetNotDockedError"
const ERR_INSUFFICIENT_FUNDS: String = "InsufficientFundsError"
const ERR_CONSERVATION: String = "ConservationError"

## 每日預設 tick 數、最低停港與航行時間（規格已定）。
const DEFAULT_TICKS_PER_DAY: int = 24
const DEFAULT_PORT_MIN_STAY_TICKS: int = 1
const DEFAULT_MIN_VOYAGE_TICKS: int = 1
const DEFAULT_GOOD_CARGO_SPACE_NUM: int = 1
const DEFAULT_GOOD_CARGO_SPACE_DEN: int = 1
const DEFAULT_UNDERCREW_FLOOR_NUM: int = 1
const DEFAULT_UNDERCREW_FLOOR_DEN: int = 2

const MIN_SCALE_VALUE: int = 1
const MIN_TICKS_PER_DAY: int = 1
const MIN_PORT_STAY_TICKS: int = 0
const MIN_VOYAGE_TICKS: int = 1
const FIRST_DAY_INDEX: int = 1
const TICK_IN_DAY_OFFSET: int = 1
const NO_TICK: int = -1
const MIN_QTY_RAW: int = 0

const ACCT_TYPE_POS: int = 0
const ACCT_ENTITY_POS: int = 1
const ACCT_PAIR_SIZE: int = 2
const FRAC_NUM_POS: int = 0
const FRAC_DEN_POS: int = 1
const FRAC_PAIR_SIZE: int = 2
const PERCENT_MULTIPLIER_INT: int = 100
const MEMO_CREW_WAGE_PREFIX: String = "crew_wage:"
const MEMO_WAREHOUSE_ESTABLISH_PREFIX: String = "warehouse_establish:"
const SUPPLY_SOURCE_WAREHOUSE: String = "warehouse"
const SUPPLY_SOURCE_FLEET: String = "fleet"
const AUTO_ROUTE_LOG_ACTION: String = "trade_or_transfer"
const AUTO_ROUTE_LOG_REPAIR: String = "auto_repair"
const AUTO_ROUTE_LOG_DEPART: String = "depart"


# ---------------------------------------------------------------- 共用檢查與轉換輔助

static func _fail_res(err: String) -> Dictionary:
	return {"ok": false, "error": err if not err.is_empty() else ERR_VALUE}


static func _fail_from_state() -> Dictionary:
	var e: String = Int128Math.take_error()
	return _fail_res(e if not e.is_empty() else ERR_VALUE)


static func _to_int_frac(v: Variant) -> PackedInt64Array:
	if v is PackedInt64Array:
		var p: PackedInt64Array = v
		if IntFrac.is_valid(p):
			return p
		Int128Math._fail(ERR_VALUE)
		return PackedInt64Array()
	if v is Array:
		var a: Array = v
		if a.size() == FRAC_PAIR_SIZE and typeof(a[FRAC_NUM_POS]) == TYPE_INT and typeof(a[FRAC_DEN_POS]) == TYPE_INT:
			return IntFrac.make(int(a[FRAC_NUM_POS]), int(a[FRAC_DEN_POS]))
		Int128Math._fail(ERR_TYPE)
		return PackedInt64Array()
	if typeof(v) == TYPE_INT:
		return IntFrac.from_int(int(v))
	if typeof(v) == TYPE_STRING:
		return FixedPoint.parse_decimal(String(v))
	Int128Math._fail(ERR_TYPE)
	return PackedInt64Array()


static func _to_big_frac(v: Variant) -> Array:
	if v is Array:
		var a: Array = v
		if BigFrac.is_valid(a):
			return a
		if a.size() == FRAC_PAIR_SIZE and typeof(a[FRAC_NUM_POS]) == TYPE_INT and typeof(a[FRAC_DEN_POS]) == TYPE_INT:
			var n: int = int(a[FRAC_NUM_POS])
			var d: int = int(a[FRAC_DEN_POS])
			if d <= 0:
				Int128Math._fail(ERR_VALUE)
				return []
			return BigFrac.make_ints(n, d)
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


static func _normalize_acct_ref(raw_acct: Variant) -> Array:
	if not (raw_acct is Array):
		return []
	var arr: Array = raw_acct
	if arr.size() != ACCT_PAIR_SIZE:
		return []
	if typeof(arr[ACCT_TYPE_POS]) != TYPE_STRING or typeof(arr[ACCT_ENTITY_POS]) != TYPE_STRING:
		return []
	return [String(arr[ACCT_TYPE_POS]), String(arr[ACCT_ENTITY_POS])]


static func _merge_raw_map(dst: Dictionary, src: Dictionary) -> void:
	for k_v in src:
		var val: int = int(src[k_v])
		if val > 0:
			var ks: String = String(k_v)
			dst[ks] = int(dst.get(ks, 0)) + val


# ---------------------------------------------------------------- WorldSimulationConfig

static func make_config(raw: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	for req in ["money_scale", "qty_scale"]:
		if not raw.has(req):
			return _fail_res(ERR_KEY)
	if typeof(raw["money_scale"]) != TYPE_INT or typeof(raw["qty_scale"]) != TYPE_INT:
		return _fail_res(ERR_TYPE)
	var money_scale: int = int(raw["money_scale"])
	var qty_scale: int = int(raw["qty_scale"])
	if money_scale < MIN_SCALE_VALUE or qty_scale < MIN_SCALE_VALUE:
		return _fail_res(ERR_VALUE)

	var tpd_v: Variant = raw.get("ticks_per_day", DEFAULT_TICKS_PER_DAY)
	var stay_v: Variant = raw.get("port_min_stay_ticks", DEFAULT_PORT_MIN_STAY_TICKS)
	var voy_v: Variant = raw.get("min_voyage_ticks", DEFAULT_MIN_VOYAGE_TICKS)
	if typeof(tpd_v) != TYPE_INT or typeof(stay_v) != TYPE_INT or typeof(voy_v) != TYPE_INT:
		return _fail_res(ERR_TYPE)
	var ticks_per_day: int = int(tpd_v)
	var port_min_stay_ticks: int = int(stay_v)
	var min_voyage_ticks: int = int(voy_v)
	if ticks_per_day < MIN_TICKS_PER_DAY or port_min_stay_ticks < MIN_PORT_STAY_TICKS or min_voyage_ticks < MIN_VOYAGE_TICKS:
		return _fail_res(ERR_VALUE)

	var def_space_v: Variant = raw.get("default_good_cargo_space", [DEFAULT_GOOD_CARGO_SPACE_NUM, DEFAULT_GOOD_CARGO_SPACE_DEN])
	var def_space: PackedInt64Array = _to_int_frac(def_space_v)
	if def_space.is_empty():
		return _fail_from_state()
	if IntFrac.sign(def_space) <= 0:
		return _fail_res(ERR_VALUE)

	var spaces_out: Dictionary = {}
	if raw.has("per_good_cargo_spaces") and raw["per_good_cargo_spaces"] != null:
		if not (raw["per_good_cargo_spaces"] is Dictionary):
			return _fail_res(ERR_TYPE)
		var raw_sp: Dictionary = raw["per_good_cargo_spaces"]
		for gid_v in raw_sp:
			var gid: String = String(gid_v)
			if gid.is_empty():
				return _fail_res(ERR_VALUE)
			var sp: PackedInt64Array = _to_int_frac(raw_sp[gid_v])
			if sp.is_empty():
				return _fail_from_state()
			if IntFrac.sign(sp) <= 0:
				return _fail_res(ERR_VALUE)
			spaces_out[gid] = sp

	var zero_stay_v: Variant = raw.get("zero_port_stay_without_cargo", false)
	if typeof(zero_stay_v) != TYPE_BOOL:
		return _fail_res(ERR_TYPE)
	var zero_port_stay_without_cargo: bool = bool(zero_stay_v)

	return {
		"ok": true,
		"config": {
			"money_scale": money_scale,
			"qty_scale": qty_scale,
			"ticks_per_day": ticks_per_day,
			"port_min_stay_ticks": port_min_stay_ticks,
			"zero_port_stay_without_cargo": zero_port_stay_without_cargo,
			"min_voyage_ticks": min_voyage_ticks,
			"default_good_cargo_space": def_space,
			"per_good_cargo_spaces": spaces_out,
		},
	}


# ---------------------------------------------------------------- MultiCityWorld 狀態與建立

var is_valid: bool = true
var _config: Dictionary = {}
var _sea_chart: SeaChart = null
var _ledger: Ledger = null
var _cities: Dictionary = {}
var _city_ids: PackedStringArray = PackedStringArray()
var _fleet_registry: Fleet.FleetRegistry = null

var _trader_ai_handler: Variant = null
var _city_expansion_handler: Variant = null
var _intel_sync_hook: Variant = null
var _hull_repair_manager: HullRepairManager = null
var _harbor_lighterage_manager: HarborLighterage = null
var _accounting_engine: Accounting = null
var _shipbuilding_manager: Shipbuilding = null
var _port_project_manager: PortProjects = null
var _municipal_governance: MunicipalGovernance = null
var _maritime_network: MaritimeNetwork = null
var _polity_governance: PolityGovernance = null
var _official_procurement_engine: OfficialProcurement = null
var _tavern_manager: Tavern = null
var _naval_combat: NavalCombat = null
var _pirate_director: PirateDirector = null
var _broker_macro_stats: BrokerMacroStats = null
var _official_staple_service: Variant = null
var _rival_fleet_evolver: Variant = null
var _rival_tycoon_director: Variant = null
var _warehouse_keeper: Variant = null
var _market_share_engine: Variant = null
var _trader_display_names: Dictionary = {}
var _trader_actor_tiers: Dictionary = {}
var _official_staple_trader_ids_map: Dictionary = {}
var _player_industry_rules: Dictionary = {}
var _player_build_catalog: Dictionary = {}
var _property_acquisition_config: Dictionary = {}
var _emergency_relief_rules: Dictionary = {}
var _emergency_relief_state: Dictionary = {
	"grants_used": 0,
	"last_grant_day": -1,
	"total_relief_paid_raw": 0,
	"permit_grants_by_circle": {},
	"last_permit_grant_day_by_circle": {},
}
var _auto_route_rules: Dictionary = {}
var _city_grid_catalog: CityGrid.CityGridCatalog = null
var _city_grid_rules: Dictionary = {}
var _city_grids: Dictionary = {}

var _auto_routes: Dictionary = {}
var _current_tick: int = 0
var _current_day: int = 0
var _world_seed: int = 0
var _fleet_dwell_until_tick: Dictionary = {}
var _last_tick_warnings: Array = []
var _day_start_goods: Dictionary = {}
var _phase_timings_usec: Variant = null

# 暫態唯讀審計緩衝（預設關閉、嚴禁進入 export_save_state / WorldSave）
var _audit_capture_enabled: bool = false
var _audit_events: Array = []
var _audit_trade_ctx: Dictionary = {}

# 可重用 world_ctx 快取結構
var _world_ctx: Dictionary = {}
var _city_summaries: Dictionary = {}
var _warehouses_by_key: Dictionary = {}
var _harbor_depths: Dictionary = {}
var _city_accounts_map: Dictionary = {}


static func create(params: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	for req in ["config", "sea_chart", "ledger", "cities", "fleet_registry"]:
		if not params.has(req):
			return _fail_res(ERR_KEY)

	var cfg_v: Variant = params["config"]
	var cfg: Dictionary
	if cfg_v is Dictionary and (cfg_v as Dictionary).has("money_scale") and (cfg_v as Dictionary).has("default_good_cargo_space") and (cfg_v as Dictionary)["default_good_cargo_space"] is PackedInt64Array:
		cfg = (cfg_v as Dictionary).duplicate(true)
	else:
		var cfg_res: Dictionary = make_config(cfg_v as Dictionary)
		if not cfg_res.get("ok", false):
			return cfg_res
		cfg = cfg_res["config"]

	if not (params["sea_chart"] is SeaChart) or not (params["ledger"] is Ledger) or not (params["fleet_registry"] is Fleet.FleetRegistry):
		return _fail_res(ERR_TYPE)
	var chart: SeaChart = params["sea_chart"]
	var led: Ledger = params["ledger"]
	var fleet_reg: Fleet.FleetRegistry = params["fleet_registry"]

	var money_scale: int = int(cfg["money_scale"])
	var qty_scale: int = int(cfg["qty_scale"])
	if led.money_scale != money_scale:
		return _fail_res(ERR_VALUE)
	if fleet_reg.qty_scale != qty_scale or fleet_reg.money_scale != money_scale:
		return _fail_res(ERR_VALUE)

	if not (params["cities"] is Dictionary):
		return _fail_res(ERR_TYPE)
	var raw_cities: Dictionary = params["cities"]
	if raw_cities.is_empty():
		return _fail_res(ERR_VALUE)

	var sorted_cids: Array = raw_cities.keys()
	sorted_cids.sort()
	var city_map: Dictionary = {}
	for cid_v in sorted_cids:
		var cid: String = String(cid_v)
		var sim_v: Variant = raw_cities[cid_v]
		if not (sim_v is SingleCitySimulation):
			return _fail_res(ERR_TYPE)
		var sim: SingleCitySimulation = sim_v
		if sim.city_id() != cid:
			return _fail_res(ERR_VALUE)
		if not chart.is_port(cid):
			return _fail_res(ERR_VALUE)
		if sim.ledger() != led:
			return _fail_res(ERR_VALUE)
		if sim.city_warehouse().qty_scale != qty_scale or sim.city_warehouse().money_scale != money_scale:
			return _fail_res(ERR_VALUE)
		city_map[cid] = sim

	var world = new()
	world._config = cfg
	world._sea_chart = chart
	world._ledger = led
	world._cities = city_map
	world._city_ids = PackedStringArray(sorted_cids)
	world._fleet_registry = fleet_reg
	world._trader_ai_handler = params.get("trader_ai_handler", null)
	world._city_expansion_handler = params.get("city_expansion_handler", null)
	world._intel_sync_hook = params.get("intel_sync_hook", null)

	var hrm_v: Variant = params.get("hull_repair_manager", null)
	if hrm_v != null:
		if not (hrm_v is HullRepairManager):
			return _fail_res(ERR_TYPE)
		world._hull_repair_manager = hrm_v

	var hlm_v: Variant = params.get("harbor_lighterage_manager", null)
	if hlm_v != null:
		if not (hlm_v is HarborLighterage):
			return _fail_res(ERR_TYPE)
		world._harbor_lighterage_manager = hlm_v

	var sbm_v: Variant = params.get("shipbuilding_manager", null)
	if sbm_v != null:
		if not (sbm_v is Shipbuilding):
			return _fail_res(ERR_TYPE)
		world._shipbuilding_manager = sbm_v

	var ppm_v: Variant = params.get("port_project_manager", null)
	if ppm_v != null:
		if not (ppm_v is PortProjects):
			return _fail_res(ERR_TYPE)
		world._port_project_manager = ppm_v

	var mg_v: Variant = params.get("municipal_governance", null)
	if mg_v != null:
		if not (mg_v is MunicipalGovernance):
			return _fail_res(ERR_TYPE)
		world._municipal_governance = mg_v
	else:
		var m_load: Dictionary = MunicipalRules.load_config()
		if bool(m_load.get("ok", false)):
			var m_cr: Dictionary = MunicipalGovernance.create(false, m_load["config"], money_scale)
			if bool(m_cr.get("ok", false)):
				world._municipal_governance = m_cr["manager"]

	var mn_v: Variant = params.get("maritime_network", null)
	if mn_v != null:
		if not (mn_v is MaritimeNetwork):
			return _fail_res(ERR_TYPE)
		world._maritime_network = mn_v
	else:
		var mn_cr: Dictionary = MaritimeNetwork.create(chart)
		if bool(mn_cr.get("ok", false)):
			world._maritime_network = mn_cr["network"]

	var pg_v: Variant = params.get("polity_governance", null)
	if pg_v != null:
		if not (pg_v is PolityGovernance):
			return _fail_res(ERR_TYPE)
		world._polity_governance = pg_v

	if params.get("property_acquisition_config", null) is Dictionary:
		world._property_acquisition_config = (params["property_acquisition_config"] as Dictionary).duplicate(true)
	else:
		world._property_acquisition_config = PropertyAcquisition.parse_config(params.get("property_acquisition_raw", null))
	world._emergency_relief_rules = _parse_emergency_relief_rules(params.get("emergency_relief_raw", null))

	var op_v: Variant = params.get("official_procurement_engine", null)
	if op_v != null:
		if not (op_v is OfficialProcurement):
			return _fail_res(ERR_TYPE)
		world._official_procurement_engine = op_v

	var tv_v: Variant = params.get("tavern_manager", null)
	if tv_v != null:
		if not (tv_v is Tavern):
			return _fail_res(ERR_TYPE)
		world._tavern_manager = tv_v

	var nc_v: Variant = params.get("naval_combat", null)
	if nc_v != null:
		if not (nc_v is NavalCombat):
			return _fail_res(ERR_TYPE)
		world._naval_combat = nc_v

	var pd_v: Variant = params.get("pirate_director", null)
	if pd_v != null:
		if not (pd_v is PirateDirector):
			return _fail_res(ERR_TYPE)
		world._pirate_director = pd_v

	var bms_v: Variant = params.get("broker_macro_stats", null)
	if bms_v != null:
		if not (bms_v is BrokerMacroStats):
			return _fail_res(ERR_TYPE)
		world._broker_macro_stats = bms_v

	var acc_v: Variant = params.get("accounting_engine", null)
	if acc_v != null:
		if not (acc_v is Accounting):
			return _fail_res(ERR_TYPE)
		world._accounting_engine = acc_v

	var arr_v: Variant = params.get("auto_route_rules", null)
	if arr_v is Dictionary:
		world._auto_route_rules = (arr_v as Dictionary).duplicate(true)

	var pir_v: Variant = params.get("player_industry_rules", null)
	if pir_v is Dictionary and not (pir_v as Dictionary).is_empty():
		var pir_chk: Dictionary = PlayerIndustryRules.parse_config(pir_v)
		if not bool(pir_chk.get("ok", false)):
			return pir_chk
		world._player_industry_rules = pir_chk["config"]
	else:
		var pir_load: Dictionary = PlayerIndustryRules.load_config()
		if bool(pir_load.get("ok", false)):
			world._player_industry_rules = pir_load["config"]

	var pbc_v: Variant = params.get("player_build_catalog", null)
	if pbc_v is Dictionary:
		world._player_build_catalog = (pbc_v as Dictionary).duplicate(true)

	if params.has("world_seed"):
		world._world_seed = int(params["world_seed"])

	world._init_reusable_world_ctx()
	if world._shipbuilding_manager != null:
		var sb_cb: Callable = Callable(world, "_on_shipbuilding_buy_order_delivery")
		for cid_s in world._city_ids:
			(world._cities[cid_s] as SingleCitySimulation).set_shipbuilding_delivery_callback(sb_cb)
	if world._port_project_manager != null:
		var pp_cb: Callable = Callable(world, "_on_port_project_buy_order_delivery")
		for cid_s in world._city_ids:
			(world._cities[cid_s] as SingleCitySimulation).set_port_project_delivery_callback(pp_cb)
	if world._polity_governance != null:
		for cid_s in world._city_ids:
			(world._cities[cid_s] as SingleCitySimulation).set_polity_governance(world._polity_governance)
	if world._official_procurement_engine != null:
		for cid_s in world._city_ids:
			(world._cities[cid_s] as SingleCitySimulation).set_official_procurement_engine(world._official_procurement_engine)
	if world._tavern_manager != null and world._tavern_manager.enabled():
		world._tavern_manager.ensure_pools(world)
	if world._pirate_director != null and world._pirate_director.enabled():
		world._pirate_director.ensure_initialized(world)

	world._day_start_goods = world.snapshot_all_goods()
	if world._accounting_engine != null:
		world.set_accounting_engine(world._accounting_engine)
	else:
		for cid_s in world._city_ids:
			(world._cities[cid_s] as SingleCitySimulation).set_accounting_engine(null, false)

	return {"ok": true, "world": world}


func _init_reusable_world_ctx() -> void:
	_city_summaries.clear()
	_warehouses_by_key.clear()
	_harbor_depths.clear()
	_city_accounts_map.clear()

	for cid_s in _city_ids:
		var sim: SingleCitySimulation = _cities[cid_s]
		var acct: Array = sim.city_account()
		_city_accounts_map[cid_s] = [String(acct[ACCT_TYPE_POS]), String(acct[ACCT_ENTITY_POS])]
		_city_summaries[cid_s] = {
			"market": sim.market(),
			"city_warehouse": sim.city_warehouse(),
			"buy_order_book": sim.buy_order_book(),
			"construction_manager": sim.construction_manager(),
			"construction": sim.construction_manager(),
			"tracked_goods": sim.tracked_goods(),
			"has_gathering_city_construction_for_good": Callable(sim, "has_gathering_city_construction_for_good"),
			"total_population": sim.total_population(),
			"total_beds": sim.total_beds(),
			"class_satisfactions_int": _class_satisfactions_int_map(sim),
			"active_daily_production_by_good": sim.active_daily_production_by_good(),
			"active_workshop_counts_by_good": sim.active_workshop_counts_by_good(),
		}
		if _harbor_lighterage_manager != null:
			_harbor_depths[cid_s] = _harbor_lighterage_manager.harbor_depth_of(cid_s)
		else:
			_harbor_depths[cid_s] = HarborLighterage.DEPTH_DEEP

	_sync_warehouses_cache()

	var hull_scale: int = HullRepair.DEFAULT_HULL_SCALE
	if _hull_repair_manager != null:
		hull_scale = int(_hull_repair_manager.config["hull_scale"])

	_world_ctx = {
		"config": _config,
		"sea_chart": _sea_chart,
		"ledger": _ledger,
		"fleet_registry": _fleet_registry,
		"hull_repair_manager": _hull_repair_manager,
		"harbor_lighterage_manager": _harbor_lighterage_manager,
		"shipbuilding_manager": _shipbuilding_manager,
		"port_project_manager": _port_project_manager,
		"accounting_engine": _accounting_engine,
		"maritime_network": _maritime_network,
		"polity_governance": _polity_governance,
		"official_procurement_engine": _official_procurement_engine,
		"tavern_manager": _tavern_manager,
		"naval_combat": _naval_combat,
		"pirate_director": _pirate_director,
		"undercrew_speed_floor_ratio": _undercrew_speed_floor_if(),
		"harbor_depths": _harbor_depths,
		"cities": _city_summaries,
		"city_sims": _cities,
		"city_accounts": _city_accounts_map,
		"warehouses": _warehouses_by_key,
		"current_tick": _current_tick,
		"active_round_index": active_round_index(),
		"ticks_per_day": int(_config["ticks_per_day"]),
		"hull_scale": hull_scale,
		"depart_fleet_with_hooks": Callable(self, "_hook_depart_fleet"),
		"deliver_fleet_to_port_buy_order": Callable(self, "_hook_deliver_fleet_to_buy_order"),
		"auto_resupply_docked_fleet": Callable(self, "_hook_auto_resupply_docked_fleet"),
		"upgrade_harbor_to_deep": Callable(self, "upgrade_harbor_to_deep"),
		"upgrade_shipyard_tier": Callable(self, "upgrade_shipyard_tier"),
		"city_wall_stage_of": Callable(self, "city_wall_stage_of"),
		"upgrade_city_wall_stage": Callable(self, "upgrade_city_wall_stage"),
		"get_player_warehouse": Callable(self, "get_player_warehouse"),
		"has_player_warehouse": Callable(self, "has_player_warehouse"),
		"official_staple_trader_ids_map": _official_staple_trader_ids_map,
		"world_ref": self,
	}


func _undercrew_speed_floor_if() -> PackedInt64Array:
	if _tavern_manager != null:
		var floor_bf: Array = _tavern_manager.config()["undercrew_speed_floor_ratio"] as Array
		var floor_if: PackedInt64Array = Pricing.big_frac_to_intfrac(floor_bf)
		if IntFrac.is_valid(floor_if):
			return floor_if
	return IntFrac.make(DEFAULT_UNDERCREW_FLOOR_NUM, DEFAULT_UNDERCREW_FLOOR_DEN)


func _hook_auto_resupply_docked_fleet(fl: Fleet.FleetInstance, port_id: String, round_index: int) -> void:
	if _tavern_manager != null and _tavern_manager.enabled() and not _has_active_player_auto_route(fl):
		_tavern_manager.auto_resupply_docked_fleet(self, fl, port_id, round_index)


func _class_satisfactions_int_map(sim: SingleCitySimulation) -> Dictionary:
	var sats: Dictionary = sim.satisfactions()
	var out: Dictionary = {}
	for cls_i in Settlement.RESIDENT_SUPPLY_PRIORITY:
		var ck: String = String(Settlement.CLASS_VALUES[cls_i])
		var sv: Variant = sats.get(cls_i, null)
		if sv is Array and not (sv as Array).is_empty():
			out[ck] = BigFrac.floor_int(sv as Array)
	return out


func _sync_city_summary(cid: String) -> void:
	if not _cities.has(cid) or not _city_summaries.has(cid):
		return
	var sim: SingleCitySimulation = _cities[cid]
	var cs: Dictionary = _city_summaries[cid]
	cs["construction_manager"] = sim.construction_manager()
	cs["construction"] = sim.construction_manager()
	cs["total_population"] = sim.total_population()
	cs["total_beds"] = sim.total_beds()
	cs["class_satisfactions_int"] = _class_satisfactions_int_map(sim)
	cs["active_daily_production_by_good"] = sim.active_daily_production_by_good()
	cs["active_workshop_counts_by_good"] = sim.active_workshop_counts_by_good()


func _sync_warehouses_cache() -> void:
	_warehouses_by_key.clear()
	for cid_s in _city_ids:
		var reg: WarehouseRegistry = (_cities[cid_s] as SingleCitySimulation).warehouse_registry()
		for wh_v in reg.list_warehouses():
			var wh: Warehouse = wh_v
			_warehouses_by_key[WarehouseRegistry.key_of(wh.owner_type, wh.city_id, wh.owner_id)] = wh


func _sync_world_ctx_clock() -> void:
	_world_ctx["current_tick"] = _current_tick
	_world_ctx["active_round_index"] = active_round_index()


func _rollback_tick_clock(prev_tick: int) -> void:
	_current_tick = prev_tick
	_sync_world_ctx_clock()


func world_seed() -> int:
	return _world_seed


func last_tick_warnings() -> Array:
	return _last_tick_warnings.duplicate()


func _halt_fleet_to_standby(fl: Fleet.FleetInstance, reason: String, port_id: String = "", tick_idx: int = -1, day_idx: int = -1) -> void:
	_last_tick_warnings.append("fleet=%s: %s" % [fl.fleet_id, reason])
	set_fleet_dwell_until_tick(fl.fleet_id, 0)
	if _auto_routes.has(fl.fleet_id):
		var rc: AutoRoute.RouteController = _auto_routes[fl.fleet_id] as AutoRoute.RouteController
		if rc != null and rc.enabled():
			var eff_tick: int = _current_tick if tick_idx < 0 else tick_idx
			var eff_day: int = active_round_index() if day_idx < 0 else day_idx
			var eff_port: String = String(fl.current_port_id) if (port_id.is_empty() and fl.current_port_id != null) else port_id
			rc.pause_with_alert(reason, eff_port, eff_tick, eff_day)


func get_fleet_dwell_until_tick(fleet_id: String) -> int:
	var v: int = int(_fleet_dwell_until_tick.get(fleet_id, 0))
	return v if v > 0 else 0


func set_fleet_dwell_until_tick(fleet_id: String, until_tick: int) -> void:
	if until_tick > 0:
		_fleet_dwell_until_tick[fleet_id] = until_tick
	else:
		_fleet_dwell_until_tick.erase(fleet_id)


func is_fleet_dwelling(fleet_id: String, tick_override: Variant = null) -> bool:
	var tick_val: int = _current_tick if tick_override == null else int(tick_override)
	var until_tick: int = int(_fleet_dwell_until_tick.get(fleet_id, 0))
	return until_tick > 0 and tick_val < until_tick


func _export_non_zero_dwell_map() -> Dictionary:
	var out: Dictionary = {}
	var keys: Array = _fleet_dwell_until_tick.keys()
	keys.sort()
	for k_v in keys:
		var k: String = String(k_v)
		var v: int = int(_fleet_dwell_until_tick[k_v])
		if v > 0:
			out[k] = v
	return out


func _assign_trader_arrival_dwell(fl: Fleet.FleetInstance, arrival_tick: int) -> void:
	if arrival_tick <= 0:
		return
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	if fl.owner_account_ref.size() <= ACCT_TYPE_POS or String(fl.owner_account_ref[ACCT_TYPE_POS]) != trader_type:
		return
	if _official_staple_service != null and bool((_official_staple_service as Object).call("handles_fleet", fl)):
		return
	if _rival_tycoon_director == null or not (_rival_tycoon_director as Object).has_method("get_port_dwell_range"):
		return
	var rtd_script: Variant = (_rival_tycoon_director as Object).get_script()
	if rtd_script == null:
		return
	var has_dwell_fn: bool = false
	if (rtd_script as Object).has_method("compute_deterministic_dwell_ticks"):
		has_dwell_fn = true
	else:
		for m_info in (rtd_script as GDScript).get_script_method_list():
			if String((m_info as Dictionary).get("name", "")) == "compute_deterministic_dwell_ticks":
				has_dwell_fn = true
				break
	if not has_dwell_fn:
		return
	var dwell_range_v: Variant = (_rival_tycoon_director as Object).call("get_port_dwell_range")
	if not (dwell_range_v is Array):
		return
	var dwell_range: Array = dwell_range_v as Array
	if dwell_range.size() < 2:
		return
	var min_t: int = int(dwell_range[0])
	var max_t: int = int(dwell_range[1])
	var dwell_t: int = int((rtd_script as Object).call(
		"compute_deterministic_dwell_ticks", _world_seed, arrival_tick, fl.fleet_id, min_t, max_t
	))
	if dwell_t > 0:
		set_fleet_dwell_until_tick(fl.fleet_id, arrival_tick + dwell_t)
	else:
		set_fleet_dwell_until_tick(fl.fleet_id, 0)


# ---------------------------------------------------------------- 剖析與屬性存取器

func enable_phase_profiling() -> Dictionary:
	var timings: Dictionary = {}
	_phase_timings_usec = timings
	for cid_s in _city_ids:
		(_cities[cid_s] as SingleCitySimulation).set_phase_timings_usec(timings)
	if _trader_ai_handler != null and (_trader_ai_handler as Object).has_method("set_phase_timings_usec"):
		(_trader_ai_handler as Object).call("set_phase_timings_usec", timings)
	if _intel_sync_hook != null and (_intel_sync_hook as Object).has_method("set_phase_timings_usec"):
		(_intel_sync_hook as Object).call("set_phase_timings_usec", timings)
	if _accounting_engine != null and (_accounting_engine as Object).has_method("set_phase_timings_usec"):
		(_accounting_engine as Object).call("set_phase_timings_usec", timings)
	return timings


func phase_timings_snapshot_usec() -> Dictionary:
	if _phase_timings_usec == null:
		return {}
	return (_phase_timings_usec as Dictionary).duplicate()


func config() -> Dictionary:
	return _config


func sea_chart() -> SeaChart:
	return _sea_chart


func ledger() -> Ledger:
	return _ledger


func fleet_registry() -> Fleet.FleetRegistry:
	return _fleet_registry


func hull_repair_manager() -> HullRepairManager:
	return _hull_repair_manager


func harbor_lighterage_manager() -> HarborLighterage:
	return _harbor_lighterage_manager


func accounting_engine() -> Accounting:
	return _accounting_engine


func shipbuilding_manager() -> Shipbuilding:
	return _shipbuilding_manager


func maritime_network() -> MaritimeNetwork:
	return _maritime_network


func polity_governance() -> PolityGovernance:
	return _polity_governance


func official_procurement_engine() -> OfficialProcurement:
	return _official_procurement_engine


func tavern_manager() -> Tavern:
	return _tavern_manager


func naval_combat() -> NavalCombat:
	return _naval_combat


func pirate_director() -> PirateDirector:
	return _pirate_director


func player_industry_rules() -> Dictionary:
	return _player_industry_rules


func player_build_catalog() -> Dictionary:
	return _player_build_catalog


func _resolve_player_acct_and_idx(player_account: Variant) -> Dictionary:
	var acct: Array = _normalize_acct_ref(player_account)
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	if acct.size() != ACCT_PAIR_SIZE or String(acct[ACCT_TYPE_POS]) != player_type:
		return {"ok": false, "error": ERR_PERMISSION, "message": "僅限玩家帳戶執行此操作"}
	var entity_id: String = String(acct[ACCT_ENTITY_POS])
	if entity_id.is_empty():
		return {"ok": false, "error": ERR_VALUE, "message": "玩家帳戶識別碼不可為空"}
	var p_idx: int = _ledger.find_account(Ledger.AccountType.PLAYER, entity_id)
	if p_idx < 0:
		return {"ok": false, "error": ERR_KEY, "message": "找不到玩家資金帳戶"}
	return {
		"ok": true,
		"acct": acct,
		"entity_id": entity_id,
		"ledger_idx": p_idx,
		"balance_raw": _ledger.balance_of(p_idx),
	}


func world_ctx() -> Dictionary:
	_sync_world_ctx_clock()
	return _world_ctx


func current_tick() -> int:
	return _current_tick


func current_day() -> int:
	return _current_day


func active_round_index() -> int:
	return _current_day + FIRST_DAY_INDEX


func intel_sync_hook() -> Variant:
	return _intel_sync_hook


func auto_route_rules() -> Dictionary:
	return _auto_route_rules.duplicate()


func broker_macro_stats() -> BrokerMacroStats:
	return _broker_macro_stats


func official_staple_service() -> Variant:
	return _official_staple_service


func rival_fleet_evolver() -> Variant:
	return _rival_fleet_evolver


func rival_tycoon_director() -> Variant:
	return _rival_tycoon_director


func set_rival_tycoon_director(d: Variant) -> void:
	_rival_tycoon_director = d
	if _world_ctx != null:
		_world_ctx["rival_tycoon_director"] = d


func warehouse_keeper() -> Variant:
	return _warehouse_keeper


func set_warehouse_keeper(k: Variant) -> void:
	_warehouse_keeper = k


func market_share_engine() -> Variant:
	return _market_share_engine


func set_market_share_engine(eng: Variant) -> void:
	_market_share_engine = eng


func get_market_share_snapshot() -> Dictionary:
	if _market_share_engine == null or not (_market_share_engine is Object):
		return {}
	return (_market_share_engine as Object).call("snapshot") as Dictionary


func get_merchant_title_summary(owner_key: String) -> Dictionary:
	if _market_share_engine == null or not (_market_share_engine is Object):
		return {}
	return (_market_share_engine as Object).call("get_merchant_title_summary", owner_key) as Dictionary


func set_audit_capture_enabled(enabled: bool) -> void:
	_audit_capture_enabled = enabled
	_audit_trade_ctx.clear()
	Market.audit_fields_enabled = enabled
	BuyOrders.audit_fields_enabled = enabled
	HullRepairManager.audit_fields_enabled = enabled
	PropertyAcquisition.audit_fields_enabled = enabled
	Shipbuilding.audit_fields_enabled = enabled


func is_audit_capture_enabled() -> bool:
	return _audit_capture_enabled


func set_audit_trade_context(ctx: Dictionary) -> void:
	if not _audit_capture_enabled:
		return
	_audit_trade_ctx = ctx.duplicate(true)


func clear_audit_trade_context() -> void:
	if _audit_trade_ctx.is_empty():
		return
	_audit_trade_ctx.clear()


func record_audit_event(kind_or_ev: Variant, payload: Dictionary = {}) -> void:
	if not _audit_capture_enabled:
		return
	var out: Dictionary = {}
	if kind_or_ev is Dictionary:
		out = (kind_or_ev as Dictionary).duplicate(true)
	else:
		out = payload.duplicate(true)
		var k_str: String = String(kind_or_ev)
		if not out.has("kind") and not out.has("ev"):
			out["kind"] = k_str
		if not out.has("action") and not k_str.is_empty():
			out["action"] = k_str
		if not out.has("ev"):
			if k_str in ["liner_assign", "liner_detach", "build_workshop", "rebuild_workshop", "acquire_workshop", "reopen_workshop", "build_housing", "acquire_housing", "open_warehouse"]:
				out["ev"] = "ai_industry"
			elif k_str in ["ship_order", "ship_delivered", "ship_repair", "ship_purchase"]:
				out["ev"] = "ai_shipyard"
	if out.has("trader_id") and not out.has("account_id"):
		out["account_id"] = String(out["trader_id"])
	if not out.has("day"):
		out["day"] = int(out.get("day_index", active_round_index()))
	if not out.has("tick"):
		out["tick"] = _current_tick
	_audit_events.append(out)


func record_audit_accounting_events(events: Array, ctx: Dictionary = {}) -> void:
	if not _audit_capture_enabled or events.is_empty():
		return
	var trader_type: String = String(Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER])
	var use_ctx: Dictionary = ctx if not ctx.is_empty() else _audit_trade_ctx
	for ev_v in events:
		if not (ev_v is Dictionary):
			continue
		var src: Dictionary = ev_v as Dictionary
		var kind_s: String = String(src.get("kind", ""))
		if kind_s.is_empty():
			continue
		var actor_id: String = ""
		for ak in ["account_id", "buyer_account", "seller_account", "owner_account", "payer_account"]:
			if not src.has(ak):
				continue
			var av: Variant = src[ak]
			if av is Array and (av as Array).size() >= 2 and String(av[0]) == trader_type:
				actor_id = String(av[1])
				break
			if ak == "account_id" and av is String and not String(av).is_empty():
				actor_id = String(av)
				break
		if actor_id.is_empty():
			continue
		var out: Dictionary = src.duplicate(true)
		out["account_id"] = actor_id
		if not use_ctx.is_empty() and kind_s in [
			Market.EVENT_MARKET_BUY,
			Market.EVENT_MARKET_SELL,
			BuyOrders.EVENT_BUY_ORDER_DELIVERY,
		]:
			for ck in use_ctx:
				if not out.has(ck) or String(ck) in ["fleet_id", "is_liner", "intel_source", "intel_age_days"]:
					out[ck] = use_ctx[ck]
		if not out.has("day"):
			out["day"] = active_round_index()
		if not out.has("tick"):
			out["tick"] = _current_tick
		_audit_events.append(out)


func drain_audit_events() -> Array:
	if _audit_events.is_empty():
		return []
	var out: Array = _audit_events.duplicate(false)
	_audit_events.clear()
	return out


func official_staple_trader_ids_map() -> Dictionary:
	return _official_staple_trader_ids_map


func is_official_staple_trader(trader_id: String) -> bool:
	return _official_staple_trader_ids_map.has(trader_id)


func trader_display_name(trader_id: String) -> String:
	return String(_trader_display_names.get(trader_id, trader_id))


func trader_actor_tier(trader_id: String) -> String:
	return String(_trader_actor_tiers.get(trader_id, "rival_tycoon"))


func set_official_staple_service(svc: Variant) -> void:
	_official_staple_service = svc
	_official_staple_trader_ids_map.clear()
	if svc != null:
		for tid_v in (svc as Object).call("official_trader_ids"):
			_official_staple_trader_ids_map[String(tid_v)] = true
	if _world_ctx is Dictionary and not _world_ctx.is_empty():
		_world_ctx["official_staple_trader_ids_map"] = _official_staple_trader_ids_map


func set_rival_fleet_evolver(ev: Variant) -> void:
	_rival_fleet_evolver = ev


func set_trader_meta(display_names: Dictionary, actor_tiers: Dictionary) -> void:
	_trader_display_names = display_names.duplicate()
	_trader_actor_tiers = actor_tiers.duplicate()


func build_ctx_snapshot() -> Dictionary:
	return _world_ctx


func trader_ai_handler() -> Variant:
	return _trader_ai_handler


func city_expansion_handler() -> Variant:
	return _city_expansion_handler


func set_trader_ai_handler(handler: Variant) -> void:
	_trader_ai_handler = handler
	if _phase_timings_usec != null and handler != null and (handler as Object).has_method("set_phase_timings_usec"):
		(handler as Object).call("set_phase_timings_usec", _phase_timings_usec)


func set_city_expansion_handler(handler: Variant) -> void:
	_city_expansion_handler = handler


func set_intel_sync_hook(hook: Variant) -> void:
	_intel_sync_hook = hook
	if _phase_timings_usec != null and hook != null and (hook as Object).has_method("set_phase_timings_usec"):
		(hook as Object).call("set_phase_timings_usec", _phase_timings_usec)


func set_accounting_engine(engine: Variant) -> void:
	if engine != null and not (engine is Accounting):
		Int128Math._fail(ERR_TYPE)
		return
	_accounting_engine = engine
	if not _world_ctx.is_empty():
		_world_ctx["accounting_engine"] = _accounting_engine
	for cid_s in _city_ids:
		(_cities[cid_s] as SingleCitySimulation).set_accounting_engine(_accounting_engine, false)
	if _accounting_engine != null:
		if _phase_timings_usec != null and (_accounting_engine as Object).has_method("set_phase_timings_usec"):
			(_accounting_engine as Object).call("set_phase_timings_usec", _phase_timings_usec)
		_accounting_engine.capture_initial_baselines(to_accounting_ctx())


func to_accounting_ctx() -> Dictionary:
	return {
		"ledger": _ledger,
		"warehouses": all_warehouses(),
		"fleets": _fleet_registry.list_fleets(),
		"fleet_registry": _fleet_registry,
		"city_accounts": _city_accounts_map,
	}


func get_city(city_id: String) -> SingleCitySimulation:
	if not _cities.has(city_id):
		Int128Math._fail(ERR_KEY)
		return null
	return _cities[city_id]


func list_city_ids() -> PackedStringArray:
	return _city_ids


func get_merchant_warehouse(owner_type: int, city_id: String, owner_id: String) -> Warehouse:
	if not _cities.has(city_id):
		return null
	var reg: WarehouseRegistry = (_cities[city_id] as SingleCitySimulation).warehouse_registry()
	var target_key: String = WarehouseRegistry.key_of(owner_type, city_id, owner_id)
	if _warehouses_by_key.has(target_key):
		return _warehouses_by_key[target_key]
	for wh_v in reg.list_warehouses():
		var wh: Warehouse = wh_v
		if wh.owner_type == owner_type and wh.owner_id == owner_id:
			_warehouses_by_key[target_key] = wh
			return wh
	return null


func get_trader_warehouse(city_id: String, trader_id: String) -> Warehouse:
	return get_merchant_warehouse(Warehouse.OwnerType.TRADER, city_id, trader_id)


func establish_trader_warehouse(trader_id: String, city_id: String, fee_raw: int) -> Dictionary:
	if not _cities.has(city_id):
		return {"ok": false, "error": ERR_KEY}
	if get_trader_warehouse(city_id, trader_id) != null:
		return {"ok": false, "error": ERR_VALUE}
	var t_idx: int = _ledger.find_account(Ledger.AccountType.TRADER, trader_id)
	if t_idx < 0:
		return {"ok": false, "error": ERR_KEY}
	if _ledger.balance_of(t_idx) < fee_raw:
		return {"ok": false, "error": ERR_INSUFFICIENT_FUNDS}
	var sim: SingleCitySimulation = _cities[city_id]
	if fee_raw > 0:
		var recp: Array = sim.municipal_treasury_account()
		if recp.size() < 2:
			recp = sim.city_account()
		var recp_type_idx: int = Ledger.ACCOUNT_TYPE_VALUES.find(String(recp[0]))
		var r_idx: int = _ledger.find_account(recp_type_idx, String(recp[1])) if recp_type_idx >= 0 else -1
		if r_idx < 0:
			recp = sim.city_account()
			r_idx = _ledger.find_account(Ledger.AccountType.CITY, String(recp[1]))
		if r_idx < 0:
			return {"ok": false, "error": ERR_KEY}
		var spec: Array = Ledger.make_spec(
			Ledger.MoneyFlowCategory.LAND_RENT,
			t_idx,
			r_idx,
			fee_raw,
			Ledger.ExpenseNature.ACTIVE,
			"%s%s:%s" % [MEMO_WAREHOUSE_ESTABLISH_PREFIX, city_id, trader_id]
		)
		if _ledger.transfer(active_round_index(), spec) < 0:
			return _fail_from_state()
		var acc_r: Dictionary = _consume_accounting_events([{
			"kind": "record_land_rent_transfer",
			"payer_account": [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER], trader_id],
			"recipient_account": recp,
			"amount_raw": fee_raw,
		}])
		if not bool(acc_r.get("ok", false)):
			return acc_r
	var reg: WarehouseRegistry = sim.warehouse_registry()
	var wh: Warehouse = reg.create_warehouse(Warehouse.OwnerType.TRADER, city_id, trader_id)
	if wh == null:
		return _fail_from_state()
	_warehouses_by_key[WarehouseRegistry.key_of(Warehouse.OwnerType.TRADER, city_id, trader_id)] = wh
	_sync_warehouses_cache()
	var g_post: CityGrid.PortCityGridState = city_grid_of(city_id)
	if g_post != null:
		g_post.place_building(
			"twh_%s_%s" % [city_id, trader_id], "warehouse", "trader_warehouse", trader_id, "", 1, 1, -1, -1, 2, 2
		)
	if _audit_capture_enabled:
		record_audit_event("open_warehouse", {
			"account_id": trader_id,
			"port_id": city_id,
			"cost_raw": fee_raw,
			"good_id": "",
		})
	return {"ok": true, "warehouse": wh}


func get_player_warehouse(city_id: String, player_id: String) -> Warehouse:
	if not _cities.has(city_id):
		Int128Math._fail(ERR_KEY)
		return null
	return get_merchant_warehouse(Warehouse.OwnerType.PLAYER, city_id, player_id)


func has_player_warehouse(city_id: String, player_id: String) -> bool:
	if not _cities.has(city_id):
		return false
	return get_player_warehouse(city_id, player_id) != null


func create_player_warehouse(city_id: String, player_id: String) -> Warehouse:
	if not _cities.has(city_id):
		Int128Math._fail(ERR_KEY)
		return null
	var reg: WarehouseRegistry = (_cities[city_id] as SingleCitySimulation).warehouse_registry()
	var wh: Warehouse = reg.create_warehouse(Warehouse.OwnerType.PLAYER, city_id, player_id)
	if wh != null:
		_warehouses_by_key[WarehouseRegistry.key_of(Warehouse.OwnerType.PLAYER, city_id, player_id)] = wh
	return wh


func all_warehouses() -> Array:
	var out: Array = []
	for cid_s in _city_ids:
		var reg: WarehouseRegistry = (_cities[cid_s] as SingleCitySimulation).warehouse_registry()
		for wh_v in reg.list_warehouses():
			out.append(wh_v)
	return out


func snapshot_all_goods() -> Dictionary:
	var res: Dictionary = Fleet.snapshot_global_goods(
		all_warehouses(), _fleet_registry.list_fleets(), int(_config["qty_scale"])
	)
	if not res.get("ok", false):
		return {}
	return res["totals"]


# ---------------------------------------------------------------- 內部記帳與 Callback 橋接

func _consume_accounting_events(events: Array, skip_trade_audit: bool = false) -> Dictionary:
	if _accounting_engine == null or events.is_empty():
		return {"ok": true}
	var res: Dictionary = _accounting_engine.consume_events(events)
	if _audit_capture_enabled and bool(res.get("ok", false)):
		if skip_trade_audit:
			var non_trade: Array = []
			for ev_v in events:
				if not (ev_v is Dictionary):
					continue
				var ks: String = String((ev_v as Dictionary).get("kind", ""))
				if ks != Market.EVENT_MARKET_BUY and ks != Market.EVENT_MARKET_SELL and ks != BuyOrders.EVENT_BUY_ORDER_DELIVERY:
					non_trade.append(ev_v)
			if not non_trade.is_empty():
				record_audit_accounting_events(non_trade)
		else:
			record_audit_accounting_events(events)
	return res


func _record_shipbuilding_consumed_by_port(by_port: Dictionary) -> void:
	for pid_v in by_port:
		var pid: String = String(pid_v)
		if not _cities.has(pid):
			continue
		var sim: SingleCitySimulation = _cities[pid]
		var gmap: Dictionary = by_port[pid_v]
		for gid_v in gmap:
			var q_raw: int = int(gmap[gid_v])
			if q_raw > 0:
				sim.record_shipbuilding_consumed(String(gid_v), q_raw)


func _on_shipbuilding_buy_order_delivery(order_id: String, good_id: String, qty_raw: int, gross_amount_raw: int) -> Dictionary:
	if _shipbuilding_manager == null:
		return {}
	_sync_world_ctx_clock()
	return _shipbuilding_manager.receive_buy_order_delivery(
		order_id, good_id, qty_raw, gross_amount_raw, _world_ctx, active_round_index()
	)


func _on_port_project_buy_order_delivery(project_id: String, good_id: String, qty_raw: int) -> Dictionary:
	if _port_project_manager == null:
		return {}
	return _port_project_manager.receive_buy_order_delivery(
		project_id, good_id, qty_raw, active_round_index()
	)


func _hook_depart_fleet(
		fleet_id: String,
		destination_port_id: String,
		tick_override: Variant = null,
		waypoints: Array = []) -> Dictionary:
	return depart_fleet_with_hooks(fleet_id, destination_port_id, tick_override, waypoints)


func _hook_deliver_fleet_to_buy_order(fleet_id: String, order_id: String, qty_raw: int) -> Dictionary:
	var res: Dictionary = deliver_fleet_to_port_buy_order(fleet_id, order_id, qty_raw)
	if not res.get("ok", false):
		return res
	# city.deliver_fleet_to_buy_order 已在內部消費會計事件並累計 _pending_shipbuilding_consumed_raw，
	# 因此此處固定回傳空事件與空消耗增量，杜絕由 trader_ai 再次重複記入。
	return {
		"ok": true,
		"receipt": res,
		"accounting_events": [],
		"shipbuilding_consumed_delta": {},
	}


# ---------------------------------------------------------------- 港埠／船廠升級與造船玩家 API

func upgrade_harbor_to_deep(port_id: String) -> Dictionary:
	if _harbor_lighterage_manager == null:
		return _fail_res(ERR_RUNTIME)
	Int128Math.clear_error()
	var upgraded: Variant = _harbor_lighterage_manager.upgrade_harbor_to_deep(port_id)
	if upgraded == null:
		return _fail_from_state()
	if bool(upgraded):
		_harbor_depths[port_id] = HarborLighterage.DEPTH_DEEP
		_sync_city_grid_civic_assets(port_id)
	return {"ok": true, "upgraded": bool(upgraded)}


func upgrade_shipyard_tier(city_id: String, new_tier: String) -> Dictionary:
	if _shipbuilding_manager == null:
		return _fail_res(ERR_RUNTIME)
	Int128Math.clear_error()
	var tier_out: String = _shipbuilding_manager.upgrade_tier(city_id, new_tier)
	if tier_out.is_empty():
		return _fail_from_state()
	_sync_city_grid_civic_assets(city_id)
	return {"ok": true, "tier": tier_out}


func _ensure_city_grid_catalog_loaded() -> void:
	if _city_grid_catalog != null:
		return
	var loaded: Dictionary = CityGrid.CityGridCatalog.load_default()
	if bool(loaded.get("ok", false)):
		_city_grid_catalog = loaded["catalog"] as CityGrid.CityGridCatalog
	if _city_grid_rules.is_empty():
		_city_grid_rules = CityGrid.default_rules()


func _sync_city_grid_civic_assets(city_id: String) -> void:
	if not _city_grids.has(city_id):
		return
	var g: CityGrid.PortCityGridState = _city_grids[city_id]
	if g.buildings.has("bldg_dock"):
		var depth: String = _harbor_lighterage_manager.harbor_depth_of(city_id) if _harbor_lighterage_manager != null else String(_harbor_depths.get(city_id, HarborLighterage.DEPTH_DEEP))
		(g.buildings["bldg_dock"] as Dictionary)["asset_key"] = (
			"City_Ming_Core_Dock_Deep_3x3"
			if depth == HarborLighterage.DEPTH_DEEP
			else "City_Ming_Core_Lighterage_Shallow_3x3"
		)
	if g.buildings.has("bldg_shipyard") and _shipbuilding_manager != null:
		var fac: Dictionary = _shipbuilding_manager.facility_of(city_id)
		var stier: String = String(fac.get("tier", "small"))
		var ykey: String = "City_Ming_Core_Shipyard_Small_3x3"
		if stier == "large":
			ykey = "City_Ming_Core_Shipyard_Large_3x3"
		elif stier == "medium":
			ykey = "City_Ming_Core_Shipyard_Medium_3x3"
		(g.buildings["bldg_shipyard"] as Dictionary)["asset_key"] = ykey


func _collect_city_grid_entities(city_id: String) -> Dictionary:
	var sim: SingleCitySimulation = _cities[city_id]
	var h_list: Array = []
	for hb_v in sim.housing_buildings():
		var hb: Object = hb_v as Object
		if hb == null:
			continue
		var oa: Variant = hb.get("owner_account")
		var owner_id: String = str(oa[1]) if (oa is Array and (oa as Array).size() >= 2 and oa[1] != null) else "city"
		var bid_v: Variant = hb.get("building_id")
		var rid_v: Variant = hb.get("zone_ring")
		var ls_v: Variant = hb.get("location_score")
		h_list.append({
			"building_id": str(bid_v) if bid_v != null else "",
			"ring_id": str(rid_v) if rid_v != null else "",
			"location_score": int(ls_v) if ls_v != null else 0,
			"owner_id": owner_id,
		})
	var w_list: Array = []
	for ws_v in sim.workshops():
		var ws: Object = ws_v as Object
		if ws == null:
			continue
		var oa: Variant = ws.get("owner_account")
		var owner_id: String = str(oa[1]) if (oa is Array and (oa as Array).size() >= 2 and oa[1] != null) else "city"
		var wid_v: Variant = ws.get("workshop_id")
		var rec_v: Variant = ws.get("recipe_id")
		var og_v: Variant = ws.get("output_good_id")
		var tr_v: Variant = ws.get("tier")
		w_list.append({
			"workshop_id": str(wid_v) if wid_v != null else "",
			"recipe_id": str(rec_v) if rec_v != null else "",
			"good_id": str(og_v) if og_v != null else "",
			"tier": maxi(1, int(tr_v)) if tr_v != null else 1,
			"owner_id": owner_id,
		})
	var pwh_ids: Array = []
	var wh_reg: WarehouseRegistry = sim.warehouse_registry()
	if wh_reg != null:
		for wh_v in wh_reg.list_warehouses():
			var wh: Warehouse = wh_v
			if wh != null and wh.owner_type == Warehouse.OwnerType.PLAYER:
				pwh_ids.append("pwh_%s_%s" % [city_id, wh.owner_id])
	var site_list: Array = []
	var cm: Construction = sim.construction_manager()
	if cm != null:
		for proj_v in cm.active_projects():
			if proj_v == null:
				continue
			if proj_v is Dictionary:
				var pd: Dictionary = proj_v
				var pkind: String = str(pd.get("kind", ""))
				var ptype: String = str(pd.get("project_type", ""))
				var tkind: String = "workshop" if (pkind == Construction.KIND_WORKSHOP or ("workshop" in ptype)) else "housing"
				var oa: Variant = pd.get("owner_account", null)
				var owner_id: String = str(oa[1]) if (oa is Array and (oa as Array).size() >= 2 and oa[1] != null) else "city"
				var t_sub_id: String = str(pd.get("target_id", ""))
				var g_id: String = str(pd.get("target_good_id", "")) if pd.get("target_good_id", null) != null else ""
				var p_tier: int = 1
				var h_spec_v: Variant = pd.get("housing_spec", null)
				var w_spec_v: Variant = pd.get("workshop_spec", null)
				if tkind == "housing" and h_spec_v is Dictionary:
					var h_spec: Dictionary = h_spec_v
					if t_sub_id.is_empty():
						t_sub_id = str(h_spec.get("building_id", ""))
				elif tkind == "workshop" and w_spec_v is Dictionary:
					var w_spec: Dictionary = w_spec_v
					if t_sub_id.is_empty():
						t_sub_id = str(w_spec.get("workshop_id", ""))
					if g_id.is_empty():
						g_id = str(w_spec.get("output_good_id", ""))
					p_tier = maxi(1, int(w_spec.get("tier", 1)))
				site_list.append({
					"job_id": str(pd.get("project_id", "")),
					"target_kind": tkind,
					"target_sub_id": t_sub_id,
					"owner_id": owner_id,
					"good_id": g_id,
					"tier": p_tier,
					"w": 2,
					"h": 2,
					"fixed_gx": int(pd.get("fixed_gx", -1)),
					"fixed_gy": int(pd.get("fixed_gy", -1)),
					"fixed_facing": str(pd.get("fixed_facing", "")),
				})
			elif proj_v is Object:
				var proj: Object = proj_v as Object
				var pt_v: Variant = proj.get("project_type")
				var ptype: String = str(pt_v) if pt_v != null else ""
				var tkind: String = "workshop" if ("workshop" in ptype) else "housing"
				var oa: Variant = proj.get("owner_account")
				var owner_id: String = str(oa[1]) if (oa is Array and (oa as Array).size() >= 2 and oa[1] != null) else "city"
				var pj_v: Variant = proj.get("project_id")
				var tid_v: Variant = proj.get("target_id")
				var tg_v: Variant = proj.get("target_good_id")
				var fgx_v: Variant = proj.get("fixed_gx")
				var fgy_v: Variant = proj.get("fixed_gy")
				var ffc_v: Variant = proj.get("fixed_facing")
				site_list.append({
					"job_id": str(pj_v) if pj_v != null else "",
					"target_kind": tkind,
					"target_sub_id": str(tid_v) if tid_v != null else "",
					"owner_id": owner_id,
					"good_id": str(tg_v) if tg_v != null else "",
					"tier": 1,
					"w": 2,
					"h": 2,
					"fixed_gx": int(fgx_v) if fgx_v != null else -1,
					"fixed_gy": int(fgy_v) if fgy_v != null else -1,
					"fixed_facing": str(ffc_v) if ffc_v != null else "",
				})
	return {
		"housing": h_list,
		"workshops": w_list,
		"player_warehouses": pwh_ids,
		"active_sites": site_list,
	}


func ensure_city_grids_initialized(city_grid_rules_in: Dictionary = {}) -> void:
	if not city_grid_rules_in.is_empty():
		_city_grid_rules = CityGrid.parse_rules(city_grid_rules_in)
	_ensure_city_grid_catalog_loaded()
	if _city_grid_catalog == null:
		return
	for cid_s in _city_ids:
		if _city_grids.has(cid_s):
			_sync_city_grid_civic_assets(cid_s)
			continue
		var ents: Dictionary = _collect_city_grid_entities(cid_s)
		var g: CityGrid.PortCityGridState = CityGrid.PortCityGridState.rebuild_from_city_entities(
			cid_s,
			_city_grid_catalog,
			ents["housing"] as Array,
			ents["workshops"] as Array,
			ents["player_warehouses"] as Array,
			ents["active_sites"] as Array,
			-1,
			_city_grid_rules
		)
		_city_grids[cid_s] = g
		_sync_city_grid_civic_assets(cid_s)


func sync_city_grid_from_sim(city_id: String) -> void:
	_ensure_city_grid_catalog_loaded()
	if _city_grid_catalog == null or not _cities.has(city_id):
		return
	if not _city_grids.has(city_id):
		ensure_city_grids_initialized()
		return
	var g: CityGrid.PortCityGridState = _city_grids[city_id]
	var ents: Dictionary = _collect_city_grid_entities(city_id)
	var live_site_ids: Dictionary = {}
	for s_v in (ents["active_sites"] as Array):
		var s: Dictionary = s_v
		var jid: String = String(s["job_id"])
		live_site_ids[jid] = true
		var site_bid: String = "site_%s" % jid
		if not g.buildings.has(site_bid):
			var fx: int = int(s.get("fixed_gx", -1))
			var fy: int = int(s.get("fixed_gy", -1))
			var ff: String = String(s.get("fixed_facing", ""))
			g.place_construction_site(
				jid, String(s["target_kind"]), String(s["target_sub_id"]),
				String(s["owner_id"]), String(s["good_id"]), int(s["tier"]), 1,
				fx if (fx >= 0 and fy >= 0) else -1,
				fy if (fx >= 0 and fy >= 0) else -1,
				2, 2, ff
			)
	# Complete finished scaffolding sites in-place
	var old_keys: Array = g.buildings.keys()
	for bk_v in old_keys:
		var b: Dictionary = g.buildings.get(bk_v, {})
		if b.is_empty() or String(b.get("kind", "")) != "construction":
			continue
		var jid: String = String(b.get("job_id", ""))
		if not jid.is_empty() and not live_site_ids.has(jid):
			g.complete_construction_site(jid, String(b.get("target_sub_id", "")))
	# Ensure every housing/workshop/warehouse exists on grid
	var hs: Array = ents["housing"] as Array
	for i in range(hs.size()):
		var h: Dictionary = hs[i]
		var bid: String = String(h["building_id"])
		if not g.buildings.has(bid):
			var rid: String = String(h["ring_id"])
			var target_score: int = int(h.get("location_score", 0))
			if target_score <= 0:
				if rid == "inner_core":
					target_score = 100
				elif rid == "city_outer":
					target_score = 60
				elif rid == "suburb":
					target_score = 40
			g.place_building(bid, "housing", rid, String(h["owner_id"]), "", 1, (i % 3) + 1, -1, -1, 2, 2, "", "", target_score)
	var ws_arr: Array = ents["workshops"] as Array
	for i in range(ws_arr.size()):
		var w: Dictionary = ws_arr[i]
		var wid: String = String(w["workshop_id"])
		if not g.buildings.has(wid):
			g.place_building(wid, "workshop", String(w["recipe_id"]), String(w["owner_id"]), String(w["good_id"]), int(w["tier"]), (i % 2) + 1, -1, -1, 2, 2)
	for pw_id_v in (ents["player_warehouses"] as Array):
		var pw_id: String = String(pw_id_v)
		if not g.buildings.has(pw_id):
			g.place_building(pw_id, "warehouse", "player_warehouse", pw_id, "", 1, 1, -1, -1, 2, 2)
	_sync_city_grid_civic_assets(city_id)


func city_grid_catalog() -> CityGrid.CityGridCatalog:
	_ensure_city_grid_catalog_loaded()
	return _city_grid_catalog


func city_grid_of(city_id: String) -> CityGrid.PortCityGridState:
	ensure_city_grids_initialized()
	return _city_grids.get(city_id, null) as CityGrid.PortCityGridState


func city_wall_stage_of(city_id: String) -> int:
	var g: CityGrid.PortCityGridState = city_grid_of(city_id)
	return g.wall_stage if g != null else 0


func upgrade_city_wall_stage(city_id: String, new_stage: int) -> Dictionary:
	var g: CityGrid.PortCityGridState = city_grid_of(city_id)
	if g == null:
		return _fail_res(ERR_KEY)
	var res: Dictionary = g.upgrade_wall_stage(new_stage)
	if not bool(res.get("ok", false)):
		return res
	var score_updates: Dictionary = res.get("housing_score_updates", {})
	if _cities.has(city_id) and not score_updates.is_empty():
		var sim: SingleCitySimulation = _cities[city_id]
		var filtered: Dictionary = {}
		for hb_v in sim.housing_buildings():
			var bid: String = String((hb_v as Object).get("building_id"))
			if score_updates.has(bid):
				filtered[bid] = int(score_updates[bid])
		if not filtered.is_empty():
			sim.update_housing_location_scores(filtered)
	return res


func plan_city_building_placement(
		city_id: String,
		kind: String,
		sub_id: String,
		gx: int,
		gy: int,
		w: int = 2,
		h: int = 2,
		good_id: String = "",
		policy_override: String = "",
		facing: String = "") -> Dictionary:
	var g: CityGrid.PortCityGridState = city_grid_of(city_id)
	if g == null:
		return {"ok": false, "error": "missing_city_grid"}
	return g.plan_building_placement(kind, sub_id, gx, gy, w, h, good_id, policy_override, facing)


func inspect_shipyard(city_id: String) -> Dictionary:
	if _shipbuilding_manager == null:
		return _fail_res(ERR_RUNTIME)
	Int128Math.clear_error()
	var depth: String = _harbor_lighterage_manager.harbor_depth_of(city_id) if _harbor_lighterage_manager != null else HarborLighterage.DEPTH_DEEP
	var snap: Dictionary = _shipbuilding_manager.inspect_shipyard(city_id, depth)
	if snap.is_empty():
		return _fail_from_state()
	return {"ok": true, "snapshot": snap}


func quote_shipbuilding_order(city_id: String, ship_type_id: String, buyer_account: Variant = null) -> Dictionary:
	if _shipbuilding_manager == null:
		return _fail_res(ERR_RUNTIME)
	Int128Math.clear_error()
	var depth: String = _harbor_lighterage_manager.harbor_depth_of(city_id) if _harbor_lighterage_manager != null else HarborLighterage.DEPTH_DEEP
	var gov_prio: bool = false
	var fee_mult: Variant = null
	if buyer_account != null and _polity_governance != null and _polity_governance.enabled():
		var acct_q: Array = _normalize_acct_ref(buyer_account)
		if not acct_q.is_empty():
			var terms_q: Dictionary = _polity_governance.call("governor_shipyard_terms", city_id, acct_q) as Dictionary
			gov_prio = bool(terms_q.get("is_governor_priority", false))
			fee_mult = terms_q.get("cash_fee_multiplier", null)
	var quote: Dictionary = _shipbuilding_manager.quote_order(city_id, ship_type_id, depth, gov_prio, fee_mult)
	if quote.is_empty():
		return _fail_from_state()
	return {"ok": true, "quote": quote}


func player_order_ship(
		player_account: Variant,
		port_id: String,
		ship_type_id: String,
		target_fleet_id: Variant = null) -> Dictionary:
	var acct: Array = _normalize_acct_ref(player_account)
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	if acct.is_empty() or String(acct[ACCT_TYPE_POS]) != player_type:
		return _fail_res(ERR_PERMISSION)
	if _shipbuilding_manager == null:
		return _fail_res(ERR_RUNTIME)
	_sync_world_ctx_clock()
	var gov_prio: bool = false
	var fee_mult: Variant = null
	if _polity_governance != null and _polity_governance.enabled():
		var terms: Dictionary = _polity_governance.call("governor_shipyard_terms", port_id, acct) as Dictionary
		gov_prio = bool(terms.get("is_governor_priority", false))
		fee_mult = terms.get("cash_fee_multiplier", null)
	var res: Dictionary = _shipbuilding_manager.place_order(
		_world_ctx, port_id, acct, ship_type_id, target_fleet_id, null, false, null, gov_prio, fee_mult
	)
	if not res.get("ok", false):
		return res
	var acc_r: Dictionary = _consume_accounting_events(res.get("accounting_events", []))
	if not acc_r.get("ok", false):
		return acc_r
	if _warehouse_keeper != null and bool((_warehouse_keeper as Object).call("enabled")):
		var ord_d: Dictionary = res.get("order", {}) as Dictionary
		var missing_sb: Array = []
		var phys_req_sb: Dictionary = ord_d.get("physical_required_raw", {}) as Dictionary
		var phys_recv_sb: Dictionary = ord_d.get("physical_received_raw", {}) as Dictionary
		for gid_sb in phys_req_sb:
			if int(phys_req_sb[gid_sb]) - int(phys_recv_sb.get(gid_sb, 0)) > 0:
				missing_sb.append(String(gid_sb))
		if not missing_sb.is_empty():
			(_warehouse_keeper as Object).call("on_player_construction_started", self, port_id, missing_sb)
	return res


func set_governor_port_policy(
		actor_account: Variant,
		city_id: String,
		tariff_rate: Variant,
		non_gov_workshop_land_rent_mult: Variant,
		day_index: Variant = null) -> Dictionary:
	if _polity_governance == null or not _polity_governance.enabled():
		return _fail_res(ERR_VALUE)
	var acct: Array = _normalize_acct_ref(actor_account)
	if acct.is_empty():
		return _fail_res(ERR_TYPE)
	var cur_day: int = current_day() if day_index == null else int(day_index)
	_sync_world_ctx_clock()
	return _polity_governance.call(
		"set_governor_port_policy",
		_world_ctx,
		acct,
		city_id,
		tariff_rate,
		non_gov_workshop_land_rent_mult,
		cur_day
	) as Dictionary


func player_cancel_shipbuilding_order(player_account: Variant, order_id: String) -> Dictionary:
	var acct: Array = _normalize_acct_ref(player_account)
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	if acct.is_empty() or String(acct[ACCT_TYPE_POS]) != player_type:
		return _fail_res(ERR_PERMISSION)
	if _shipbuilding_manager == null:
		return _fail_res(ERR_RUNTIME)
	_sync_world_ctx_clock()
	var res: Dictionary = _shipbuilding_manager.cancel_player_order(
		_world_ctx, order_id, acct, active_round_index()
	)
	if not res.get("ok", false):
		return res
	var acc_r: Dictionary = _consume_accounting_events(res.get("accounting_events", []))
	if not acc_r.get("ok", false):
		return acc_r
	return res


func player_claim_shipbuilding_order(
		player_account: Variant,
		order_id: String,
		target_fleet_id: Variant = null,
		new_fleet_id: Variant = null) -> Dictionary:
	var acct: Array = _normalize_acct_ref(player_account)
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	if acct.is_empty() or String(acct[ACCT_TYPE_POS]) != player_type:
		return _fail_res(ERR_PERMISSION)
	if _shipbuilding_manager == null:
		return _fail_res(ERR_RUNTIME)
	_sync_world_ctx_clock()
	var res: Dictionary = _shipbuilding_manager.claim_order(
		_world_ctx, order_id, acct, active_round_index(), _current_tick, target_fleet_id, new_fleet_id
	)
	if not res.get("ok", false):
		return res
	var acc_r: Dictionary = _consume_accounting_events(res.get("accounting_events", []))
	if not acc_r.get("ok", false):
		return acc_r
	return res


func list_shipbuilding_orders(
		port_id: Variant = null,
		buyer_account: Variant = null,
		status: Variant = null) -> Array:
	if _shipbuilding_manager == null:
		return []
	return _shipbuilding_manager.list_orders(port_id, buyer_account, null, status)


func port_project_manager() -> PortProjects:
	return _port_project_manager


func inspect_port_projects(city_id: String, include_wall_projects: bool = false) -> Dictionary:
	if _port_project_manager == null:
		return _fail_res(ERR_RUNTIME)
	_sync_world_ctx_clock()
	return _port_project_manager.inspect_port_projects(_world_ctx, city_id, include_wall_projects)


func quote_port_project(city_id: String, project_type: String) -> Dictionary:
	if _port_project_manager == null:
		return _fail_res(ERR_RUNTIME)
	_sync_world_ctx_clock()
	return _port_project_manager.quote_project(_world_ctx, city_id, project_type)


func start_port_project(
		sponsor_account: Variant,
		city_id: String,
		project_type: String) -> Dictionary:
	if _port_project_manager == null:
		return _fail_res(ERR_RUNTIME)
	var acct: Array = _normalize_acct_ref(sponsor_account)
	if acct.is_empty():
		return _fail_res(ERR_PERMISSION)
	_sync_world_ctx_clock()
	var res: Dictionary = _port_project_manager.start_project(_world_ctx, city_id, project_type, acct)
	if not res.get("ok", false):
		return res
	var acc_r: Dictionary = _consume_accounting_events(res.get("accounting_events", []))
	if not acc_r.get("ok", false):
		return acc_r
	return res


func supply_port_project_from_fleet(
		fleet_id: String,
		project_id: String,
		good_id: String,
		max_qty_raw: int) -> Dictionary:
	if _port_project_manager == null:
		return _fail_res(ERR_RUNTIME)
	_sync_world_ctx_clock()
	var res: Dictionary = _port_project_manager.supply_materials_from_fleet(
		_world_ctx, project_id, fleet_id, good_id, max_qty_raw
	)
	if not res.get("ok", false):
		return res
	var acc_r: Dictionary = _consume_accounting_events(res.get("accounting_events", []))
	if not acc_r.get("ok", false):
		return acc_r
	return res


func supply_port_project_from_warehouse(
		owner_account: Variant,
		project_id: String,
		good_id: String,
		max_qty_raw: int) -> Dictionary:
	if _port_project_manager == null:
		return _fail_res(ERR_RUNTIME)
	var acct: Array = _normalize_acct_ref(owner_account)
	if acct.is_empty():
		return _fail_res(ERR_PERMISSION)
	_sync_world_ctx_clock()
	var res: Dictionary = _port_project_manager.supply_materials_from_warehouse(
		_world_ctx, project_id, acct, good_id, max_qty_raw
	)
	if not res.get("ok", false):
		return res
	var acc_r: Dictionary = _consume_accounting_events(res.get("accounting_events", []))
	if not acc_r.get("ok", false):
		return acc_r
	return res


# ---------------------------------------------------------------- M7-3 市政公庫、上貢與市長施政

func municipal_governance() -> MunicipalGovernance:
	return _municipal_governance


func municipal_rules() -> Dictionary:
	return _municipal_governance.rules() if _municipal_governance != null else {}


func player_donate_to_city_treasury(
		player_account: Variant,
		city_id: String,
		amount_taels: int) -> Dictionary:
	if _municipal_governance == null:
		return _fail_res(ERR_RUNTIME)
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	var acct: Array = pa["acct"] as Array
	var has_wh: bool = get_player_warehouse(city_id, String(pa["entity_id"])) != null
	var res: Dictionary = _municipal_governance.donate_to_city_treasury(
		_ledger, _cities, city_id, acct, has_wh, amount_taels, active_round_index()
	)
	if not bool(res.get("ok", false)):
		return res
	var acc_r: Dictionary = _consume_accounting_events(res.get("accounting_events", []))
	if not bool(acc_r.get("ok", false)):
		return acc_r
	return res


func player_register_mayor_candidacy(player_account: Variant, city_id: String) -> Dictionary:
	if _municipal_governance == null:
		return _fail_res(ERR_RUNTIME)
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	var acct: Array = pa["acct"] as Array
	var has_wh: bool = get_player_warehouse(city_id, String(pa["entity_id"])) != null
	return _municipal_governance.register_mayor_candidacy(
		_ledger, _cities, city_id, acct, has_wh, _current_day
	)


func mayor_start_port_project(
		player_account: Variant,
		city_id: String,
		project_type: String) -> Dictionary:
	if _municipal_governance == null or _port_project_manager == null:
		return _fail_res(ERR_RUNTIME)
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	if not _cities.has(city_id):
		return {"ok": false, "error": ERR_KEY, "message": "找不到港口：%s" % city_id}
	if not _municipal_governance.enabled():
		return {"ok": false, "error": ERR_PERMISSION, "message": "市政治理模組尚未啟用"}
	var sim: SingleCitySimulation = _cities[city_id]
	var cur_gov: Variant = sim.governor_account()
	var acct: Array = pa["acct"] as Array
	if cur_gov == null or String((cur_gov as Array)[ACCT_TYPE_POS]) != String(acct[ACCT_TYPE_POS]) \
			or String((cur_gov as Array)[ACCT_ENTITY_POS]) != String(acct[ACCT_ENTITY_POS]):
		return {"ok": false, "error": ERR_PERMISSION, "message": "唯有本港現任玩家市長方可代公庫發起港務工程"}
	if not sim.separate_city_treasury_enabled():
		return {"ok": false, "error": ERR_PREREQ, "message": "此港尚未啟用獨立市政公庫"}
	var treas_acct: Array = sim.municipal_treasury_account()
	var reserve_floor_raw: int = _municipal_governance.post_fee_reserve_floor_raw()
	_sync_world_ctx_clock()
	var res: Dictionary = _port_project_manager.start_project(
		_world_ctx, city_id, project_type, treas_acct, reserve_floor_raw
	)
	if not bool(res.get("ok", false)):
		return res
	var acc_r: Dictionary = _consume_accounting_events(res.get("accounting_events", []))
	if not bool(acc_r.get("ok", false)):
		return acc_r
	return res


func mayor_set_city_trade_tax_rate(
		player_account: Variant,
		city_id: String,
		rate_pct: int) -> Dictionary:
	if _municipal_governance == null:
		return _fail_res(ERR_RUNTIME)
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	if not _cities.has(city_id):
		return {"ok": false, "error": ERR_KEY, "message": "找不到港口：%s" % city_id}
	var sim: SingleCitySimulation = _cities[city_id]
	return _municipal_governance.validate_and_apply_tax_rate(
		sim, pa["acct"] as Array, rate_pct, _current_day
	)


func inspect_city_municipal_governance(player_account: Variant, city_id: String) -> Dictionary:
	if _municipal_governance == null:
		return _fail_res(ERR_RUNTIME)
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	var has_wh: bool = get_player_warehouse(city_id, String(pa["entity_id"])) != null
	return _municipal_governance.inspect_city_governance(
		_ledger, _cities, pa["acct"] as Array, has_wh, city_id, _current_day
	)


func inspect_player_prestige(player_account: Variant) -> Dictionary:
	if _municipal_governance == null:
		return _fail_res(ERR_RUNTIME)
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	return _municipal_governance.compute_player_prestige(
		_ledger, pa["acct"] as Array, _cities
	)


# ---------------------------------------------------------------- 玩家自動航線管理

func _fleet_pnl_snapshot(fleet_id: String) -> Variant:
	if _accounting_engine == null:
		return null
	var b: Accounting.PnLBucket = _accounting_engine.fleet_bucket_of(fleet_id)
	return {
		"sales_revenue_raw": b.sales_revenue_raw,
		"cogs_raw": b.cogs_raw,
		"trade_tax_raw": b.trade_tax_raw,
		"crew_wages_raw": b.crew_wages_raw,
		"ship_repair_raw": b.ship_repair_raw,
		"sailor_recruitment_raw": b.sailor_recruitment_raw,
		"armory_supply_raw": b.armory_supply_raw,
		"lighterage_fee_raw": b.lighterage_fee_raw,
	}


func _sync_route_pnl(fleet_id: String, apply_delta: bool) -> void:
	if not _auto_routes.has(fleet_id):
		return
	var snap_v: Variant = _fleet_pnl_snapshot(fleet_id)
	if snap_v is Dictionary:
		(_auto_routes[fleet_id] as AutoRoute.RouteController).sync_route_pnl_from_fleet_bucket(snap_v as Dictionary, apply_delta)


func has_active_auto_route(fl: Fleet.FleetInstance) -> bool:
	var ot: String = String(fl.owner_account_ref[ACCT_TYPE_POS])
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	if ot != player_type and ot != trader_type:
		return false
	if not _auto_routes.has(fl.fleet_id):
		return false
	return (_auto_routes[fl.fleet_id] as AutoRoute.RouteController).enabled()


func _has_active_player_auto_route(fl: Fleet.FleetInstance) -> bool:
	return has_active_auto_route(fl)


func set_merchant_auto_route(fleet_id: String, auto_route: AutoRoute.RouteController, preserve_pnl: bool = false) -> Dictionary:
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	var ot: String = String(fl.owner_account_ref[ACCT_TYPE_POS])
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	if ot != player_type and ot != trader_type:
		return _fail_res(ERR_OWNERSHIP)
	if auto_route == null:
		return _fail_res(ERR_TYPE)
	var snap_v: Variant = _fleet_pnl_snapshot(fleet_id)
	if preserve_pnl and _auto_routes.has(fleet_id):
		var prev: AutoRoute.RouteController = _auto_routes[fleet_id] as AutoRoute.RouteController
		if snap_v is Dictionary:
			prev.sync_route_pnl_from_fleet_bucket(snap_v as Dictionary, prev.enabled())
		auto_route.set_route_pnl_bucket_and_snapshot(prev.route_pnl_bucket(), snap_v)
	else:
		auto_route.reset_route_pnl_stats(snap_v)
	_auto_routes[fleet_id] = auto_route
	return {"ok": true}


func set_player_auto_route(fleet_id: String, auto_route: AutoRoute.RouteController, preserve_pnl: bool = false) -> Dictionary:
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	if fl.owner_account_ref[ACCT_TYPE_POS] != player_type:
		return _fail_res(ERR_OWNERSHIP)
	var res: Dictionary = set_merchant_auto_route(fleet_id, auto_route, preserve_pnl)
	if bool(res.get("ok", false)) and auto_route.enabled():
		fl.clear_queued_departure()
	return res


func get_player_auto_route(fleet_id: String) -> Variant:
	return _auto_routes.get(fleet_id, null)


func reset_player_auto_route_pnl(fleet_id: String) -> Dictionary:
	if not _auto_routes.has(fleet_id):
		return _fail_res(ERR_KEY)
	(_auto_routes[fleet_id] as AutoRoute.RouteController).reset_route_pnl_stats(_fleet_pnl_snapshot(fleet_id))
	return {"ok": true}


func pause_player_auto_route(fleet_id: String) -> Dictionary:
	if not _auto_routes.has(fleet_id):
		return _fail_res(ERR_KEY)
	var ctrl: AutoRoute.RouteController = _auto_routes[fleet_id] as AutoRoute.RouteController
	_sync_route_pnl(fleet_id, ctrl.enabled())
	ctrl.pause()
	return {"ok": true}


func resume_player_auto_route(fleet_id: String) -> Dictionary:
	if not _auto_routes.has(fleet_id):
		return _fail_res(ERR_KEY)
	var ctrl: AutoRoute.RouteController = _auto_routes[fleet_id] as AutoRoute.RouteController
	_sync_route_pnl(fleet_id, false)
	ctrl.resume()
	if ctrl.activated_day() == AutoRoute.UNSET_ACTIVATED_DAY:
		ctrl.set_activated_day(active_round_index())
	var fl_r: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl_r != null:
		fl_r.clear_queued_departure()
	return {"ok": true}


func clear_merchant_auto_route(fleet_id: String) -> void:
	_auto_routes.erase(fleet_id)


func clear_player_auto_route(fleet_id: String) -> void:
	_auto_routes.erase(fleet_id)


func configure_player_auto_route(fleet_id: String, spec: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	if String(fl.owner_account_ref[ACCT_TYPE_POS]) != player_type:
		return _fail_res(ERR_OWNERSHIP)
	if not spec.has("stops") or not (spec["stops"] is Array):
		return _fail_res(ERR_VALUE)

	var ar_cfg: Dictionary = _player_industry_rules.get("auto_route", {})
	var def_min_margin_bps: int = int(ar_cfg.get("default_min_margin_bps", AutoRoute.DEFAULT_MIN_MARGIN_BPS))

	var stops_norm: Array = []
	for s_v in (spec["stops"] as Array):
		if not (s_v is Dictionary):
			return _fail_res(ERR_TYPE)
		var s_d: Dictionary = s_v as Dictionary
		var pid: String = String(s_d.get("port_id", ""))
		var raw_acts: Variant = s_d.get("actions", [])
		if not (raw_acts is Array):
			return _fail_res(ERR_TYPE)
		var acts_norm: Array = []
		for a_v in (raw_acts as Array):
			if not (a_v is Dictionary):
				return _fail_res(ERR_TYPE)
			var a_d: Dictionary = a_v as Dictionary
			var act: Dictionary = AutoRoute.make_action(
				String(a_d.get("action_type", "")),
				String(a_d.get("good_id", "")),
				a_d.get("quantity_raw", null),
				a_d.get("price_limit", null),
				a_d.get("fill_up_to_qty_raw", null),
				a_d.get("keep_floor_qty_raw", null),
				bool(a_d.get("protect_cost_basis", false)),
				int(a_d.get("min_margin_bps", def_min_margin_bps)),
				String(a_d.get("mode", AutoRoute.ACTION_MODE_LEGACY)),
				a_d.get("fixed_qty_raw", null),
				int(a_d.get("safety_days", 0)),
				int(a_d.get("target_stock_raw", 0))
			)
			if act.is_empty():
				return _fail_from_state()
			acts_norm.append(act)
		var stop_dict: Dictionary = AutoRoute.make_stop(pid, acts_norm)
		if stop_dict.is_empty():
			return _fail_from_state()
		stops_norm.append(stop_dict)

	var def_thr_pct: int = int(ar_cfg["default_repair_threshold_pct"])
	var def_tgt_pct: int = int(ar_cfg["default_repair_target_pct"])
	var max_logs: int = int(ar_cfg["max_recent_logs"])
	var name_tpl: String = String(ar_cfg["default_name_template"])
	var def_crew_mode: String = String(ar_cfg.get("default_crew_refill_mode", AutoRoute.CREW_REFILL_MIN))
	var def_armory_en: bool = bool(ar_cfg.get("default_auto_refill_armory", false))
	var def_armory_px: int = int(ar_cfg.get("default_armory_max_price_raw", AutoRoute.DEFAULT_ARMORY_MAX_PRICE_RAW))
	var def_empty_thr: int = int(ar_cfg.get("default_empty_loop_pause_threshold", AutoRoute.DEFAULT_EMPTY_LOOP_PAUSE_THRESHOLD))
	var def_auto_pause_empty: bool = bool(ar_cfg.get("default_auto_pause_on_empty_loops", false))
	var def_stalled_thr: int = int(ar_cfg.get("default_stalled_loops_stop_loss_threshold", AutoRoute.DEFAULT_STALLED_LOOPS_STOP_LOSS_THRESHOLD))
	var def_doctrine: String = String(ar_cfg.get("default_combat_doctrine", AutoRoute.DEFAULT_COMBAT_DOCTRINE))
	var def_cash_floor: int = int(ar_cfg.get("default_account_cash_reserve_floor_raw", 0))

	var p_enabled: bool = bool(spec.get("enabled", true))
	var start_idx: int = int(spec.get("start_stop_index", AutoRoute.FIRST_INDEX))
	var auto_rep_en: bool = bool(spec.get("auto_repair_enabled", true))
	var thr_v: Variant = [def_thr_pct, PERCENT_MULTIPLIER_INT]
	if spec.has("auto_repair_threshold_ratio"):
		thr_v = spec["auto_repair_threshold_ratio"]
	elif spec.has("auto_repair_threshold_pct") and spec["auto_repair_threshold_pct"] != null:
		thr_v = [int(spec["auto_repair_threshold_pct"]), PERCENT_MULTIPLIER_INT]
	var tgt_v: Variant = [def_tgt_pct, PERCENT_MULTIPLIER_INT]
	if spec.has("auto_repair_target_ratio"):
		tgt_v = spec["auto_repair_target_ratio"]
	elif spec.has("auto_repair_target_pct") and spec["auto_repair_target_pct"] != null:
		tgt_v = [int(spec["auto_repair_target_pct"]), PERCENT_MULTIPLIER_INT]

	var route_name: String = String(spec.get("route_name", "")).strip_edges()
	if route_name.is_empty():
		var route_seq: int = _auto_routes.size() if _auto_routes.has(fleet_id) else (_auto_routes.size() + 1)
		route_name = name_tpl.replace("{index}", str(route_seq))
	var act_day: int = AutoRoute.UNSET_ACTIVATED_DAY
	if spec.has("activated_day") and spec["activated_day"] != null:
		act_day = int(spec["activated_day"])
	elif p_enabled:
		act_day = active_round_index()

	var crew_mode: String = String(spec.get("crew_refill_mode", def_crew_mode))
	var auto_armory_en: bool = bool(spec.get("auto_refill_armory", def_armory_en))
	var armory_max_px: int = int(spec.get("armory_max_price_raw", def_armory_px))
	var cash_floor_raw: int = int(spec.get("account_cash_reserve_floor_raw", def_cash_floor))
	var auto_pause_empty: bool = bool(spec.get("auto_pause_on_empty_loops", def_auto_pause_empty))
	var empty_thr: int = int(spec.get("empty_loop_pause_threshold", def_empty_thr))
	var stalled_thr: int = maxi(0, int(spec.get("stalled_loops_stop_loss_threshold", def_stalled_thr)))
	var stalled_act: String = String(spec.get("stalled_loops_action", AutoRoute.DEFAULT_STALLED_ACTION))
	if AutoRoute.VALID_STALLED_ACTIONS.find(stalled_act) < 0:
		stalled_act = AutoRoute.DEFAULT_STALLED_ACTION
	var doctrine: String = String(spec.get("combat_doctrine", def_doctrine))
	var smart_hold: bool = bool(spec.get("smart_hold_reserve", true))
	var preserve_pnl: bool = bool(spec.get("preserve_pnl", true))

	var ctrl_v: Variant = AutoRoute.create_route(
		stops_norm,
		_sea_chart,
		start_idx,
		p_enabled,
		auto_rep_en,
		thr_v,
		tgt_v,
		route_name,
		act_day,
		max_logs,
		crew_mode,
		auto_armory_en,
		armory_max_px,
		cash_floor_raw,
		auto_pause_empty,
		empty_thr,
		doctrine,
		smart_hold,
		stalled_thr,
		stalled_act
	)
	if ctrl_v == null:
		return _fail_from_state()
	var prev_logs: Array = []
	var prev_alerts: Array = []
	var prev_alert_seq: int = 0
	if preserve_pnl and _auto_routes.has(fleet_id):
		var old_c: AutoRoute.RouteController = _auto_routes[fleet_id] as AutoRoute.RouteController
		prev_logs = old_c.recent_logs()
		prev_alerts = old_c.pause_alerts()
		prev_alert_seq = old_c.pause_alert_seq()
	var set_res: Dictionary = set_player_auto_route(fleet_id, ctrl_v as AutoRoute.RouteController, preserve_pnl)
	if not bool(set_res.get("ok", false)):
		return set_res
	var new_c: AutoRoute.RouteController = ctrl_v as AutoRoute.RouteController
	for lg in prev_logs:
		new_c.append_log_entry(lg as Dictionary)
	if preserve_pnl and not prev_alerts.is_empty():
		new_c.restore_pause_alerts_state(prev_alert_seq, prev_alerts)
	return inspect_player_auto_route(fleet_id)


func inspect_player_auto_route(fleet_id: String) -> Dictionary:
	Int128Math.clear_error()
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	if String(fl.owner_account_ref[ACCT_TYPE_POS]) != player_type:
		return _fail_res(ERR_OWNERSHIP)
	if not _auto_routes.has(fleet_id):
		return {
			"ok": true,
			"fleet_id": fleet_id,
			"has_route": false,
			"auto_route": null,
		}
	var ctrl: AutoRoute.RouteController = _auto_routes[fleet_id] as AutoRoute.RouteController
	return {
		"ok": true,
		"fleet_id": fleet_id,
		"has_route": true,
		"auto_route": {
			"route_name": ctrl.route_name(),
			"activated_day": ctrl.activated_day(),
			"enabled": ctrl.enabled(),
			"current_stop_index": ctrl.current_stop_index(),
			"current_target_port_id": ctrl.current_target_port_id(),
			"auto_repair_enabled": ctrl.auto_repair_enabled(),
			"auto_repair_threshold_ratio": ctrl.auto_repair_threshold_ratio(),
			"auto_repair_target_ratio": ctrl.auto_repair_target_ratio(),
			"crew_refill_mode": ctrl.crew_refill_mode(),
			"auto_refill_armory": ctrl.auto_refill_armory(),
			"armory_max_price_raw": ctrl.armory_max_price_raw(),
			"account_cash_reserve_floor_raw": ctrl.account_cash_reserve_floor_raw(),
			"auto_pause_on_empty_loops": ctrl.auto_pause_on_empty_loops(),
			"empty_loop_pause_threshold": ctrl.empty_loop_pause_threshold(),
			"stalled_loops_stop_loss_threshold": ctrl.stalled_loops_stop_loss_threshold(),
			"stalled_loops_action": ctrl.stalled_loops_action(),
			"consecutive_stalled_sell_loops": ctrl.consecutive_stalled_sell_loops(),
			"stop_loss_active": ctrl.stop_loss_active(),
			"stop_loss_triggered_count": ctrl.stop_loss_triggered_count(),
			"combat_doctrine": ctrl.combat_doctrine(),
			"smart_hold_reserve": ctrl.smart_hold_reserve(),
			"consecutive_empty_loops": ctrl.consecutive_empty_loops(),
			"last_pause_reason": ctrl.last_pause_reason(),
			"last_pause_tick": ctrl.last_pause_tick(),
			"pause_alerts": ctrl.pause_alerts(),
			"route_pnl_bucket": ctrl.route_pnl_bucket(),
			"max_recent_logs": ctrl.max_recent_logs(),
			"recent_logs": ctrl.recent_logs(),
			"stops": ctrl.stops(),
		},
	}


# ---------------------------------------------------------------- 玩家停港手動買賣、倉船互搬與統一市場賣貨

func player_buy_for_fleet(fleet_id: String, good_id: String, quantity_raw: int) -> Dictionary:
	Int128Math.clear_error()
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	if fl.current_port_id == null:
		return _fail_res(ERR_VALUE)
	var city: SingleCitySimulation = get_city(String(fl.current_port_id))
	if city == null:
		return _fail_from_state()
	var rcpt: Dictionary = Fleet.fleet_buy_from_market(
		fl, city.market(), active_round_index(), _current_tick,
		good_id, quantity_raw, _config["per_good_cargo_spaces"], _config["default_good_cargo_space"]
	)
	if rcpt.is_empty():
		return _fail_from_state()
	var acc_r: Dictionary = _consume_accounting_events(rcpt.get("accounting_events", []))
	if not acc_r.get("ok", false):
		return acc_r
	return {"ok": true, "receipt": rcpt}


func player_sell_from_fleet(fleet_id: String, good_id: String, quantity_raw: int) -> Dictionary:
	Int128Math.clear_error()
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	if fl.current_port_id == null:
		return _fail_res(ERR_VALUE)
	var city: SingleCitySimulation = get_city(String(fl.current_port_id))
	if city == null:
		return _fail_from_state()
	var rcpt: Dictionary = Fleet.fleet_sell_to_market(
		fl, city.market(), active_round_index(), good_id, quantity_raw
	)
	if rcpt.is_empty():
		return _fail_from_state()
	var acc_r: Dictionary = _consume_accounting_events(rcpt.get("accounting_events", []))
	if not acc_r.get("ok", false):
		return acc_r
	return {"ok": true, "receipt": rcpt}


func player_load_from_warehouse(fleet_id: String, good_id: String, quantity_raw: int) -> Dictionary:
	Int128Math.clear_error()
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	if fl.current_port_id == null:
		return _fail_res(ERR_VALUE)
	if fl.is_repairing(_current_tick):
		return _fail_res(Fleet.ERR_REPAIR_IN_PROGRESS)
	var wh: Warehouse = get_player_warehouse(String(fl.current_port_id), String(fl.owner_account_ref[ACCT_ENTITY_POS]))
	if wh == null:
		return _fail_res(ERR_KEY)
	var cost_raw: int = Fleet.transfer_warehouse_to_fleet(
		fl, wh, _current_tick, good_id, quantity_raw,
		_config["per_good_cargo_spaces"], _config["default_good_cargo_space"]
	)
	if cost_raw < 0:
		return _fail_from_state()
	return {"ok": true, "cost_raw": cost_raw}


func player_unload_to_warehouse(fleet_id: String, good_id: String, quantity_raw: int) -> Dictionary:
	Int128Math.clear_error()
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	if fl.current_port_id == null:
		return _fail_res(ERR_VALUE)
	if fl.is_repairing(_current_tick):
		return _fail_res(Fleet.ERR_REPAIR_IN_PROGRESS)
	var wh: Warehouse = get_player_warehouse(String(fl.current_port_id), String(fl.owner_account_ref[ACCT_ENTITY_POS]))
	if wh == null:
		return _fail_res(ERR_KEY)
	var cost_raw: int = Fleet.transfer_fleet_to_warehouse(fl, wh, good_id, quantity_raw)
	if cost_raw < 0:
		return _fail_from_state()
	return {"ok": true, "cost_raw": cost_raw}


func quote_establish_player_warehouse(player_account: Variant, city_id: String) -> Dictionary:
	Int128Math.clear_error()
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	if not _cities.has(city_id):
		return {"ok": false, "error": ERR_KEY, "message": "找不到港口：%s" % city_id}
	var entity_id: String = String(pa["entity_id"])
	var existing: Warehouse = get_player_warehouse(city_id, entity_id)
	var already_exists: bool = existing != null
	var fee_raw: int = PlayerIndustryRules.fee_raw(_player_industry_rules, int(_config["money_scale"]))
	var bal_raw: int = int(pa["balance_raw"])
	var can_est: bool = (not already_exists) and (bal_raw >= fee_raw)
	var reason: String = ""
	if already_exists:
		reason = "已在本港設有商棧"
	elif bal_raw < fee_raw:
		reason = "庫銀不足，無法開立商棧"
	return {
		"ok": true,
		"city_id": city_id,
		"already_exists": already_exists,
		"establish_fee_raw": fee_raw,
		"player_balance_raw": bal_raw,
		"can_establish": can_est,
		"reason": reason,
	}


func player_establish_warehouse(player_account: Variant, city_id: String, gx: int = -1, gy: int = -1, facing: String = "") -> Dictionary:
	var q: Dictionary = quote_establish_player_warehouse(player_account, city_id)
	if not bool(q.get("ok", false)):
		return q
	if bool(q.get("already_exists", false)):
		return {"ok": false, "error": ERR_VALUE, "message": "已在本港設有商棧"}
	if not bool(q.get("can_establish", false)):
		return {"ok": false, "error": ERR_INSUFFICIENT_FUNDS, "message": String(q.get("reason", "無法開立商棧"))}
	var explicit_grid: bool = (gx >= 0 and gy >= 0)
	var pre_plan: Dictionary = {}
	if explicit_grid:
		var g_pre: CityGrid.PortCityGridState = city_grid_of(city_id)
		if g_pre == null:
			return {"ok": false, "error": ERR_RUNTIME, "message": "此港棋盤尚未就緒"}
		pre_plan = g_pre.plan_building_placement("warehouse", "player_warehouse", gx, gy, 2, 2, "", "", facing)
		if not bool(pre_plan.get("ok", false)):
			return {"ok": false, "error": String(pre_plan.get("error", ERR_VALUE)), "plan": pre_plan}
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	var entity_id: String = String(pa["entity_id"])
	var p_idx: int = int(pa["ledger_idx"])
	var acct: Array = pa["acct"] as Array
	var fee_raw: int = int(q["establish_fee_raw"])
	if fee_raw > 0:
		var spec: Array = Ledger.make_spec(
			Ledger.MoneyFlowCategory.CONSTRUCTION_COST,
			p_idx,
			Ledger.MARS_POOL_INDEX,
			fee_raw,
			Ledger.ExpenseNature.ACTIVE,
			"%s%s:%s" % [MEMO_WAREHOUSE_ESTABLISH_PREFIX, city_id, entity_id]
		)
		if _ledger.transfer(active_round_index(), spec) < 0:
			return _fail_from_state()
		var acc_r: Dictionary = _consume_accounting_events([{
			"kind": Accounting.EVENT_CONSTRUCTION_CASH,
			"owner_account": acct,
			"cash_cost_raw": fee_raw,
			"is_housing_construction": false,
		}])
		if not bool(acc_r.get("ok", false)):
			return acc_r
	var wh: Warehouse = create_player_warehouse(city_id, entity_id)
	if wh == null:
		return _fail_from_state()
	_sync_warehouses_cache()
	var grid_bldg: Dictionary = {}
	if explicit_grid:
		var g_post: CityGrid.PortCityGridState = city_grid_of(city_id)
		if g_post != null:
			grid_bldg = g_post.place_building(
				"pwh_%s_%s" % [city_id, entity_id], "warehouse", "player_warehouse", entity_id, "", 1, 1, gx, gy, 2, 2, "", facing
			)
	return {
		"ok": true,
		"city_id": city_id,
		"warehouse": wh,
		"establish_fee_raw": fee_raw,
		"new_balance_raw": _ledger.balance_of(p_idx),
		"grid_building": grid_bldg,
		"auto_road_cells": pre_plan.get("auto_road_cells", []),
	}


func list_player_warehouses_summary(player_account: Variant) -> Dictionary:
	Int128Math.clear_error()
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	var entity_id: String = String(pa["entity_id"])
	var acct_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var fee_raw: int = PlayerIndustryRules.fee_raw(_player_industry_rules, int(_config["money_scale"]))
	var ports_out: Array = []
	var established_count: int = 0
	var total_val_raw: int = 0
	for cid_s in _city_ids:
		var sim: SingleCitySimulation = _cities[cid_s]
		var wh: Warehouse = get_player_warehouse(cid_s, entity_id)
		var has_wh: bool = wh != null
		var stock_rows: Array = []
		var port_val_raw: int = 0
		if wh != null:
			established_count += 1
			port_val_raw = wh.total_accounting_inventory_value_raw()
			total_val_raw += port_val_raw
			for gid_s in wh.list_goods():
				var slot: PackedInt64Array = wh.slot_of(gid_s)
				if slot[Warehouse.SLOT_QTY] > 0:
					stock_rows.append({
						"good_id": gid_s,
						"qty_raw": int(slot[Warehouse.SLOT_QTY]),
						"total_cost_raw": int(slot[Warehouse.SLOT_COST]),
						"accounting_cost_raw": int(slot[Warehouse.SLOT_ACCT]),
					})
		var h_count: int = 0
		for hb_v in sim.housing_buildings():
			var hb: SingleCitySimulation.HousingBuildingSpec = hb_v
			if String(hb.owner_account[ACCT_TYPE_POS]) == acct_type and String(hb.owner_account[ACCT_ENTITY_POS]) == entity_id:
				h_count += 1
		var ws_count: int = 0
		for ws_v in sim.workshops():
			var ws: SingleCitySimulation.WorkshopState = ws_v
			if String(ws.owner_account[ACCT_TYPE_POS]) == acct_type and String(ws.owner_account[ACCT_ENTITY_POS]) == entity_id:
				ws_count += 1
		var site_count: int = 0
		var cm_v: Variant = sim.construction_manager()
		if cm_v != null:
			for p_v in (cm_v as Construction).list_projects():
				var proj: Dictionary = p_v
				var p_owner: Array = proj["owner_account"] as Array
				if String(p_owner[ACCT_TYPE_POS]) == acct_type and String(p_owner[ACCT_ENTITY_POS]) == entity_id:
					var st: String = String(proj["status"])
					if st == Construction.STATUS_GATHERING_MATERIALS or st == Construction.STATUS_BUILDING:
						site_count += 1
		ports_out.append({
			"city_id": cid_s,
			"has_warehouse": has_wh,
			"establish_fee_raw": fee_raw,
			"stock_rows": stock_rows,
			"total_accounting_value_raw": port_val_raw,
			"player_housing_count": h_count,
			"player_workshop_count": ws_count,
			"active_construction_count": site_count,
		})
	return {
		"ok": true,
		"established_count": established_count,
		"total_ports": _city_ids.size(),
		"total_accounting_value_raw": total_val_raw,
		"ports": ports_out,
	}


func deliver_fleet_to_port_buy_orders(fleet_id: String, good_id: String, max_quantity_raw: int) -> Dictionary:
	Int128Math.clear_error()
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return _fail_res(ERR_NOT_DOCKED)
	var city: SingleCitySimulation = get_city(String(fl.current_port_id))
	if city == null:
		return _fail_from_state()
	var res_bos: Dictionary = city.deliver_fleet_to_buy_orders(fl, good_id, max_quantity_raw, active_round_index())
	if bool(res_bos.get("ok", false)):
		for r_v in (res_bos.get("receipts", []) as Array):
			var q_d: Dictionary = (r_v as Dictionary).get("quote", {}) as Dictionary
			if int(q_d.get("qty_raw", 0)) > 0:
				fl.mark_cargo_activity_at_port()
				break
	return res_bos


func deliver_fleet_to_port_buy_order(fleet_id: String, order_id: String, quantity_raw: int) -> Dictionary:
	Int128Math.clear_error()
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return _fail_res(ERR_NOT_DOCKED)
	var city: SingleCitySimulation = get_city(String(fl.current_port_id))
	if city == null:
		return _fail_from_state()
	var res_bo: Dictionary = city.deliver_fleet_to_buy_order(fl, order_id, quantity_raw, active_round_index())
	if bool(res_bo.get("ok", false)):
		var q_bo: Dictionary = res_bo.get("quote", {}) as Dictionary
		if int(q_bo.get("qty_raw", 0)) > 0:
			fl.mark_cargo_activity_at_port()
	return res_bo


func get_port_market_sell_display(city_id: String, good_id: String, exclude_owner: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	var city: SingleCitySimulation = get_city(city_id)
	if city == null:
		return _fail_from_state()
	var snap: Dictionary = city.buy_order_book().inspect_market_sell_display(good_id, city.market(), exclude_owner)
	if snap.is_empty():
		return _fail_from_state()
	return {"ok": true, "snapshot": snap}


static func _max_player_order_affordable_qty(
		book: BuyOrders,
		order_id: String,
		local_market: Market,
		avail_money_raw: int,
		deliver_qty_raw: int,
		qty_scale: int,
		money_scale: int,
		eff_px_bf: Array,
		seller_account: Variant = null) -> int:
	if avail_money_raw <= 0 or BigFrac.sign_of(eff_px_bf) <= 0:
		return 0
	var num_bi: PackedInt64Array = BigInt.sub(
		BigInt.mul(BigInt.mul(BigInt.from_int(avail_money_raw + 1), BigInt.from_int(qty_scale)), eff_px_bf[FRAC_DEN_POS]),
		BigInt.from_int(1)
	)
	var den_bi: PackedInt64Array = BigInt.mul(eff_px_bf[FRAC_NUM_POS], BigInt.from_int(money_scale))
	var q_bi: PackedInt64Array = BigInt.floor_div(num_bi, den_bi)
	if BigInt.sign_of(q_bi) <= 0:
		return 0
	var max_aff_raw: int = deliver_qty_raw
	if BigInt.cmp(q_bi, BigInt.from_int(deliver_qty_raw)) < 0:
		max_aff_raw = BigInt.to_int(q_bi)
	while max_aff_raw > 0:
		var cand_raw: int = mini(deliver_qty_raw, max_aff_raw)
		var q_quote: Dictionary = book.quote_delivery(order_id, cand_raw, local_market, seller_account)
		if q_quote.is_empty():
			return 0
		if int(q_quote["gross_amount_raw"]) <= avail_money_raw:
			return cand_raw
		max_aff_raw = cand_raw - 1
	return 0


func sell_fleet_cargo_at_port(
		fleet_id: String,
		good_id: String,
		quantity_raw: int,
		min_marginal_price: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return _fail_res(ERR_NOT_DOCKED)
	var port_id: String = String(fl.current_port_id)
	var city: SingleCitySimulation = get_city(port_id)
	if city == null:
		return _fail_from_state()
	if quantity_raw < MIN_QTY_RAW:
		return _fail_res(ERR_VALUE)

	var market: Market = city.market()
	var bo_book: BuyOrders = city.buy_order_book()
	var qty_scale: int = int(_config["qty_scale"])
	var money_scale: int = int(_config["money_scale"])
	var held_raw: int = fl.cargo_hold.quantity_of(good_id)
	var remaining_raw: int = mini(quantity_raw, held_raw)

	var min_px_bf: Array = BigFrac.zero()
	if min_marginal_price != null:
		min_px_bf = _to_big_frac(min_marginal_price)
		if min_px_bf.is_empty():
			return _fail_from_state()

	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var gov_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.GOV]
	var bo_receipts: Array = []
	var mkt_receipts: Array = []
	var total_sold_raw: int = 0
	var total_net_raw: int = 0
	var skipped_order_ids: Dictionary = {}

	while remaining_raw > 0:
		var top_order: Variant = null
		var top_order_px: Array = BigFrac.from_int(-1)
		if not bo_book.is_empty():
			for cand_v in bo_book.active_orders_for_good(good_id, market, fl.owner_account_ref):
				var cand: Dictionary = cand_v
				var coid: String = String(cand["order_id"])
				if skipped_order_ids.has(coid):
					continue
				var eff_px: Array = BuyOrders.effective_buy_order_unit_price(cand, market)
				if eff_px.is_empty():
					return _fail_from_state()
				if BigFrac.cmp(eff_px, min_px_bf) < 0:
					continue
				top_order = cand
				top_order_px = eff_px
				break

		var cur_mkt_px: Array = BigFrac.from_int_frac(market.current_price(good_id))
		var use_market: bool = (top_order == null or BigFrac.cmp(cur_mkt_px, top_order_px) > 0) and BigFrac.cmp(cur_mkt_px, min_px_bf) >= 0
		if use_market:
			var mkt_chunk_raw: int = remaining_raw
			if top_order != null or min_marginal_price != null:
				var mkt_limit_bf: Array = min_px_bf if top_order == null else BigFrac.max_val(min_px_bf, top_order_px)
				mkt_chunk_raw = AutoRoute.max_sell_qty_within_price_limit(market, good_id, mkt_limit_bf, remaining_raw)
				if mkt_chunk_raw < 0:
					return _fail_from_state()
			if mkt_chunk_raw > 0:
				var held_now: int = fl.cargo_hold.quantity_of(good_id)
				if mkt_chunk_raw < held_now:
					mkt_chunk_raw = Fleet.floor_to_whole_units_raw(mkt_chunk_raw, fl.cargo_hold.qty_scale)
			if mkt_chunk_raw > 0:
				var rcpt_s: Dictionary = Fleet.fleet_sell_to_market(
					fl, market, active_round_index(), good_id, mkt_chunk_raw
				)
				if rcpt_s.is_empty():
					return _fail_from_state()
				var acc_r: Dictionary = _consume_accounting_events(rcpt_s.get("accounting_events", []))
				if not acc_r.get("ok", false):
					return acc_r
				mkt_receipts.append(rcpt_s)
				total_sold_raw += mkt_chunk_raw
				total_net_raw += int((rcpt_s["quote"] as Dictionary)["net_cash_delta_raw"])
				remaining_raw -= mkt_chunk_raw
				continue
			if top_order == null:
				break

		if top_order == null:
			break

		var ord_dict: Dictionary = top_order
		var ord_id: String = String(ord_dict["order_id"])
		var ord_owner: Array = ord_dict["owner_account"]
		var ord_owner_type_str: String = String(ord_owner[ACCT_TYPE_POS])
		var deliver_qty_raw: int = mini(remaining_raw, int(ord_dict["remaining_qty_raw"]))
		if ord_owner_type_str == player_type or ord_owner_type_str == gov_type:
			var owner_type_enum: int = Ledger.AccountType.PLAYER if ord_owner_type_str == player_type else Ledger.AccountType.GOV
			var p_idx: int = _ledger.find_account(owner_type_enum, String(ord_owner[ACCT_ENTITY_POS]))
			var avail_money_raw: int = maxi(0, _ledger.balance_of(p_idx)) if p_idx >= 0 else 0
			var capped_raw: int = _max_player_order_affordable_qty(
				bo_book, ord_id, market, avail_money_raw, deliver_qty_raw, qty_scale, money_scale, top_order_px, fl.owner_account_ref
			)
			if capped_raw <= 0:
				skipped_order_ids[ord_id] = true
				continue
			deliver_qty_raw = capped_raw

		if deliver_qty_raw <= 0:
			skipped_order_ids[ord_id] = true
			continue

		var bo_res: Dictionary = city.deliver_fleet_to_buy_order(fl, ord_id, deliver_qty_raw, active_round_index())
		if not bo_res.get("ok", false):
			if String(bo_res.get("error", "")) == ERR_INSUFFICIENT_FUNDS:
				skipped_order_ids[ord_id] = true
				continue
			return bo_res
		bo_receipts.append(bo_res)
		var q_info: Dictionary = bo_res["quote"]
		var deliv_raw: int = int(q_info["qty_raw"])
		total_sold_raw += deliv_raw
		total_net_raw += int(q_info["seller_net_cash_delta_raw"])
		remaining_raw -= deliv_raw

	if total_sold_raw > 0:
		fl.mark_cargo_activity_at_port()
	return {
		"ok": true,
		"city_id": port_id,
		"fleet_id": fleet_id,
		"good_id": good_id,
		"buy_order_receipts": bo_receipts,
		"market_receipts": mkt_receipts,
		"total_sold_qty_raw": total_sold_raw,
		"total_net_cash_delta_raw": total_net_raw,
	}


# ---------------------------------------------------------------- 起航、修船與船隊拆併 API

func depart_fleet_with_hooks(
		fleet_id: String,
		destination_port_id: String,
		tick_override: Variant = null,
		waypoints: Array = []) -> Dictionary:
	Int128Math.clear_error()
	var tick: int = _current_tick if tick_override == null else int(tick_override)
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	var origin_port_id: Variant = fl.current_port_id
	var hull_cfg: Variant = _hull_repair_manager.config if _hull_repair_manager != null else null
	var route_ovr: Variant = null
	if origin_port_id != null and _maritime_network != null:
		var r_res: Dictionary
		if not waypoints.is_empty():
			r_res = _maritime_network.route_via_waypoints(String(origin_port_id), destination_port_id, waypoints)
		else:
			r_res = _maritime_network.shortest_route_fast(String(origin_port_id), destination_port_id)
		if not bool(r_res.get("ok", false)):
			return r_res
		route_ovr = r_res["route"]
	var is_cp_origin: bool = origin_port_id != null and not _sea_chart.is_port(String(origin_port_id))
	var eff_min_stay: int = 0 if is_cp_origin else int(_config["port_min_stay_ticks"])
	var is_player_fl: bool = fl.owner_account_ref.size() >= 1 and String(fl.owner_account_ref[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var eff_zero_stay: bool = is_cp_origin or (bool(_config.get("zero_port_stay_without_cargo", false)) and is_player_fl)
	var dep_res: Dictionary = _fleet_registry.depart_fleet(
		fleet_id, destination_port_id, _sea_chart, tick,
		eff_min_stay, int(_config["min_voyage_ticks"]), hull_cfg, route_ovr,
		_undercrew_speed_floor_if(), eff_zero_stay
	)
	if not dep_res.get("ok", false):
		return dep_res
	fl.clear_queued_departure()
	set_fleet_dwell_until_tick(fleet_id, 0)
	if _maritime_network != null and dep_res.has("voyage"):
		var voy_d: Dictionary = dep_res["voyage"]
		var segs: Array = (voy_d.get("route", {}) as Dictionary).get("segments", [])
		if not segs.is_empty():
			var b_id: int = _maritime_network.bucket_id_for_lane_dot(segs[0] as Dictionary, 0)
			fl.set_voyage_bucket_id(b_id)
			_maritime_network.register_fleet_bucket(fleet_id, b_id)
	if _hull_repair_manager != null:
		_hull_repair_manager.record_departure(fl.to_repair_dict(), tick)
	if _intel_sync_hook != null and origin_port_id != null and _cities.has(String(origin_port_id)):
		_sync_world_ctx_clock()
		var dep_hook_res: Variant = (_intel_sync_hook as Object).call(
			"on_fleet_departure", _world_ctx, fl, String(origin_port_id), tick
		)
		if dep_hook_res is Dictionary and not bool((dep_hook_res as Dictionary).get("ok", true)):
			return dep_hook_res as Dictionary
	if _broker_macro_stats != null and origin_port_id != null and _cities.has(String(origin_port_id)):
		if is_player_fl:
			_broker_macro_stats.record_player_visit(self, String(origin_port_id), tick)
	return dep_res


func _sync_chokepoint_docked_buckets() -> void:
	if _maritime_network == null:
		return
	for fl_v in _fleet_registry.list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null and not _sea_chart.is_port(String(fl.current_port_id)):
			var cp_b: int = _maritime_network.chokepoint_bucket_id(String(fl.current_port_id))
			if cp_b > 0:
				_maritime_network.register_fleet_bucket(fl.fleet_id, cp_b)


func _fleet_effective_zero_stay_and_min_stay(fl: Fleet.FleetInstance) -> Array:
	if fl.current_port_id != null and not _sea_chart.is_port(String(fl.current_port_id)):
		return [0, true]
	var is_player_fl: bool = fl.owner_account_ref.size() >= 1 and String(fl.owner_account_ref[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var zero_stay: bool = bool(_config.get("zero_port_stay_without_cargo", false)) and is_player_fl
	return [int(_config["port_min_stay_ticks"]), zero_stay]


func queue_fleet_departure(
		fleet_id: String,
		destination_id: String,
		waypoints: Array = [],
		tick_override: Variant = null) -> Dictionary:
	Int128Math.clear_error()
	var tick: int = _current_tick if tick_override == null else int(tick_override)
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return _fail_res(ERR_NOT_DOCKED)
	var origin_id: String = String(fl.current_port_id)
	if destination_id == origin_id:
		return _fail_res(ERR_VALUE)
	var wp_arr: Array[String] = []
	for w_v in waypoints:
		var ws: String = String(w_v)
		if not ws.is_empty():
			wp_arr.append(ws)
	var r_res: Dictionary
	if _maritime_network != null:
		if not wp_arr.is_empty():
			r_res = _maritime_network.route_via_waypoints(origin_id, destination_id, wp_arr)
		else:
			r_res = _maritime_network.shortest_route_fast(origin_id, destination_id)
	else:
		if not wp_arr.is_empty():
			r_res = _sea_chart.route_via_waypoints(origin_id, destination_id, wp_arr)
		else:
			r_res = _sea_chart.shortest_route_any_node(origin_id, destination_id)
	if not bool(r_res.get("ok", false)):
		return r_res
	if _hull_repair_manager != null and not fl.is_repairing(tick):
		var red_ratio: PackedInt64Array = _hull_repair_manager.config["red_zone_mandatory_ratio"]
		if IntFrac.cmp(fl.min_hull_ratio, red_ratio) <= 0:
			return _fail_res(Fleet.ERR_HULL_TOO_DAMAGED)
	fl.set_queued_departure(destination_id, wp_arr)
	return {"ok": true, "destination_id": destination_id, "waypoints": wp_arr}


func clear_queued_fleet_departure(fleet_id: String) -> Dictionary:
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	fl.clear_queued_departure()
	return {"ok": true}


func _execute_queued_departures(tick_idx: int, departed_ids: Array) -> void:
	for fl_v in _fleet_registry.list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl.status != Fleet.STATUS_DOCKED or fl.queued_destination_id.is_empty():
			continue
		if fl.in_combat or fl.is_repairing(tick_idx):
			continue
		var st_pair: Array = _fleet_effective_zero_stay_and_min_stay(fl)
		if tick_idx < fl.earliest_departure_tick(int(st_pair[0]), bool(st_pair[1])):
			continue
		var dest_id: String = fl.queued_destination_id
		var wps: Array = []
		for w_s in fl.queued_waypoints:
			wps.append(String(w_s))
		fl.clear_queued_departure()
		if _hull_repair_manager != null and IntFrac.cmp(fl.min_hull_ratio, _hull_repair_manager.config["red_zone_mandatory_ratio"]) <= 0:
			_last_tick_warnings.append("fleet=%s: queued departure to %s cancelled (hull red zone)" % [fl.fleet_id, dest_id])
			continue
		if not fl.has_min_crew_to_depart:
			_last_tick_warnings.append("fleet=%s: queued departure to %s cancelled (insufficient crew)" % [fl.fleet_id, dest_id])
			continue
		var dep_r: Dictionary = depart_fleet_with_hooks(fl.fleet_id, dest_id, tick_idx, wps)
		if bool(dep_r.get("ok", false)):
			departed_ids.append(fl.fleet_id)
		else:
			_last_tick_warnings.append("fleet=%s: queued departure to %s cancelled (%s)" % [fl.fleet_id, dest_id, String(dep_r.get("error", ""))])


func _reroute_finder_cb(start_id: String, target_id: String, waypoints: Array) -> Dictionary:
	if _maritime_network != null:
		if not waypoints.is_empty():
			return _maritime_network.route_via_waypoints(start_id, target_id, waypoints)
		return _maritime_network.shortest_route_fast(start_id, target_id)
	if not waypoints.is_empty():
		return _sea_chart.route_via_waypoints(start_id, target_id, waypoints)
	return _sea_chart.shortest_route_any_node(start_id, target_id)


func preview_mid_voyage_reroute(
		fleet_id: String,
		target_node_id: String,
		waypoints: Array = []) -> Dictionary:
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return {"ok": false, "error": "fleet_not_found"}
	if fl.status != Fleet.STATUS_SAILING or not (fl.voyage is Dictionary):
		return {"ok": false, "error": "fleet_not_sailing"}
	if fl.in_combat:
		return {"ok": false, "error": "fleet_in_combat"}
	var wp_arr: Array[String] = []
	for w_v in waypoints:
		var ws: String = String(w_v)
		if not ws.is_empty():
			wp_arr.append(ws)
	var blocked: Array = _maritime_network.blocked_chokepoints() if _maritime_network != null else []
	var plan: Dictionary = SeaChart.compute_mid_voyage_reroute_plan(
		fl.voyage as Dictionary,
		target_node_id,
		int(_config["min_voyage_ticks"]),
		wp_arr,
		Callable(self, "_reroute_finder_cb"),
		_sea_chart,
		blocked
	)
	if not bool(plan.get("ok", false)):
		return plan
	var new_voy: Dictionary = plan["new_voyage"] as Dictionary
	var rem_f: PackedInt64Array = new_voy["remaining_total"] as PackedInt64Array
	var rem_raw: int = (int(rem_f[0]) * SeaChart.CELL_PROGRESS_SCALE) / int(rem_f[1])
	var old_voy: Dictionary = fl.voyage as Dictionary
	var old_segs: Array = (old_voy["route"] as Dictionary)["segments"] as Array
	var cur_seg: Dictionary = old_segs[int(old_voy["seg_idx"])] as Dictionary
	var branch: String = String(plan["branch"])
	var pivot_node: String = String(cur_seg["from"]) if branch == SeaChart.REROUTE_BRANCH_TURNAROUND else String(cur_seg["to"])
	var is_player_fl: bool = fl.owner_account_ref.size() >= 1 and String(fl.owner_account_ref[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var ar_v: Variant = _auto_routes.get(fleet_id, null)
	var pauses_auto: bool = is_player_fl and ar_v != null and bool((ar_v as AutoRoute.RouteController).enabled())
	return {
		"ok": true,
		"chosen_branch": branch,
		"pivot_node_id": pivot_node,
		"target_node_id": target_node_id,
		"remaining_cells_raw": rem_raw,
		"eta_ticks": int(new_voy.get("eta", 1)),
		"pauses_auto_route": pauses_auto,
	}


func reroute_sailing_fleet(
		fleet_id: String,
		target_node_id: String,
		waypoints: Array = []) -> Dictionary:
	Int128Math.clear_error()
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	if fl.status != Fleet.STATUS_SAILING or not (fl.voyage is Dictionary):
		return _fail_res(ERR_NOT_DOCKED)
	if fl.in_combat:
		return _fail_res("fleet_in_combat")
	var wp_arr: Array[String] = []
	for w_v in waypoints:
		var ws: String = String(w_v)
		if not ws.is_empty():
			wp_arr.append(ws)
	var blocked: Array = _maritime_network.blocked_chokepoints() if _maritime_network != null else []
	var plan: Dictionary = SeaChart.compute_mid_voyage_reroute_plan(
		fl.voyage as Dictionary,
		target_node_id,
		int(_config["min_voyage_ticks"]),
		wp_arr,
		Callable(self, "_reroute_finder_cb"),
		_sea_chart,
		blocked
	)
	if not bool(plan.get("ok", false)):
		return plan
	var new_voy: Dictionary = plan["new_voyage"] as Dictionary
	if not fl.replace_voyage(new_voy):
		return _fail_res(ERR_RUNTIME)
	if _maritime_network != null:
		var segs_n: Array = (new_voy["route"] as Dictionary)["segments"] as Array
		var si_n: int = int(new_voy.get("seg_idx", 0))
		if si_n >= 0 and si_n < segs_n.size():
			var b_id: int = _maritime_network.bucket_id_for_lane_dot(segs_n[si_n] as Dictionary, int(new_voy.get("dot_idx", 0)))
			fl.set_voyage_bucket_id(b_id)
			_maritime_network.register_fleet_bucket(fleet_id, b_id)
	var is_player_fl: bool = fl.owner_account_ref.size() >= 1 and String(fl.owner_account_ref[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	if is_player_fl and _auto_routes.has(fleet_id):
		var ctrl_p: AutoRoute.RouteController = _auto_routes[fleet_id] as AutoRoute.RouteController
		if ctrl_p.enabled():
			pause_player_auto_route(fleet_id)
	return {"ok": true, "branch": String(plan["branch"]), "voyage": new_voy}


func fleet_effective_speed(fleet: Fleet.FleetInstance) -> PackedInt64Array:
	var hull_cfg: Variant = _hull_repair_manager.config if _hull_repair_manager != null else null
	return fleet.effective_speed_cells_per_tick(hull_cfg, _undercrew_speed_floor_if())


func fleet_requires_mandatory_repair(fleet: Fleet.FleetInstance) -> bool:
	if _hull_repair_manager == null:
		return false
	return _hull_repair_manager.fleet_requires_mandatory_repair(fleet.to_repair_dict())


func quote_fleet_repair(fleet_id: String, target_ratio: Variant = null) -> Dictionary:
	if _hull_repair_manager == null:
		return _fail_res(ERR_RUNTIME)
	Int128Math.clear_error()
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return _fail_res(ERR_NOT_DOCKED)
	return _hull_repair_manager.quote_fleet_repair(fl.to_repair_dict(), String(fl.current_port_id), target_ratio)


func player_repair_fleet(fleet_id: String, target_ratio: Variant = null) -> Dictionary:
	if _hull_repair_manager == null or not _hull_repair_manager.enabled():
		return _fail_res(ERR_RUNTIME)
	Int128Math.clear_error()
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	if fl.owner_account_ref[ACCT_TYPE_POS] != player_type:
		return _fail_res(ERR_OWNERSHIP)
	if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return _fail_res(ERR_NOT_DOCKED)
	var hull_cfg: Dictionary = _hull_repair_manager.config
	var resolved_target: Variant = hull_cfg["routine_repair_target_ratio"] if target_ratio == null else target_ratio
	var nature: int = Ledger.ExpenseNature.PASSIVE if bool(hull_cfg["allow_manual_negative_repair_overdraft"]) else Ledger.ExpenseNature.ACTIVE
	var res: Dictionary = _hull_repair_manager.execute_repair(
		fl.to_repair_dict(), String(fl.current_port_id), _ledger,
		active_round_index(), _current_tick, int(_config["port_min_stay_ticks"]),
		resolved_target, HullRepair.TRIGGER_MANUAL, nature
	)
	if not res.get("ok", false):
		return res
	if res.get("fleet_update", null) != null:
		if not fl.apply_repair_update(res["fleet_update"]):
			return _fail_from_state()
	var acc_r: Dictionary = _consume_accounting_events(res.get("accounting_events", []))
	if not acc_r.get("ok", false):
		return acc_r
	return res


func player_emergency_repair_fleet(fleet_id: String) -> Dictionary:
	if _hull_repair_manager == null or not _hull_repair_manager.enabled():
		return _fail_res(ERR_RUNTIME)
	Int128Math.clear_error()
	var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(fleet_id)
	if fl == null:
		return _fail_from_state()
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	if fl.owner_account_ref[ACCT_TYPE_POS] != player_type:
		return _fail_res(ERR_OWNERSHIP)
	if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return _fail_res(ERR_NOT_DOCKED)
	var hull_cfg: Dictionary = _hull_repair_manager.config
	if IntFrac.cmp(fl.min_hull_ratio, hull_cfg["red_zone_mandatory_ratio"]) > 0:
		return _fail_res(ERR_VALUE)
	var q_res: Dictionary = _hull_repair_manager.quote_fleet_repair(
		fl.to_repair_dict(), String(fl.current_port_id), hull_cfg["emergency_repair_target_ratio"]
	)
	if not q_res.get("ok", false):
		return q_res
	var bal_raw: int = _ledger.balance_of(fl.owner_account_idx)
	if bal_raw >= int((q_res["quote"] as Dictionary)["total_cost"]):
		return _fail_res(ERR_VALUE)
	var res: Dictionary = _hull_repair_manager.execute_repair(
		fl.to_repair_dict(), String(fl.current_port_id), _ledger,
		active_round_index(), _current_tick, int(_config["port_min_stay_ticks"]),
		hull_cfg["emergency_repair_target_ratio"], HullRepair.TRIGGER_MANUAL_EMERGENCY, Ledger.ExpenseNature.PASSIVE
	)
	if not res.get("ok", false):
		return res
	if res.get("fleet_update", null) != null:
		if not fl.apply_repair_update(res["fleet_update"]):
			return _fail_from_state()
	var acc_r: Dictionary = _consume_accounting_events(res.get("accounting_events", []))
	if not acc_r.get("ok", false):
		return acc_r
	return res


func player_depart_fleet(fleet_id: String, destination_port_id: String, waypoints: Array = []) -> Dictionary:
	return depart_fleet_with_hooks(fleet_id, destination_port_id, _current_tick, waypoints)


func player_merge_fleets(target_fleet_id: String, source_fleet_id: String) -> Dictionary:
	var res: Dictionary = _fleet_registry.merge_fleets(
		target_fleet_id, source_fleet_id, _current_tick, int(_config["port_min_stay_ticks"])
	)
	if not res.get("ok", false):
		return res
	_auto_routes.erase(source_fleet_id)
	var acc_r: Dictionary = _consume_accounting_events(res.get("accounting_events", []))
	if not acc_r.get("ok", false):
		return acc_r
	return res


func player_split_fleet(
		source_fleet_id: String,
		new_fleet_id: String,
		moved_ship_ids: Array,
		cargo_transfers: Dictionary = {}) -> Dictionary:
	var res: Dictionary = _fleet_registry.split_fleet(
		source_fleet_id, new_fleet_id, moved_ship_ids, cargo_transfers,
		_config["per_good_cargo_spaces"], _config["default_good_cargo_space"], _current_tick
	)
	if not res.get("ok", false):
		return res
	var acc_r: Dictionary = _consume_accounting_events(res.get("accounting_events", []))
	if not acc_r.get("ok", false):
		return acc_r
	return res


func player_transfer_ship_between_fleets(
		source_fleet_id: String,
		target_fleet_id: String,
		ship_id: String,
		cargo_transfers: Dictionary = {}) -> Dictionary:
	var src_fl: Fleet.FleetInstance = _fleet_registry.get_fleet(source_fleet_id)
	if src_fl == null:
		return {"ok": false, "error": ERR_KEY, "message": "找不到來源船隊"}
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	if String(src_fl.owner_account_ref[ACCT_TYPE_POS]) != player_type:
		return {"ok": false, "error": ERR_PERMISSION, "message": "僅允許調撥玩家所屬船隊之船隻"}
	var res: Dictionary = _fleet_registry.transfer_ship_between_fleets(
		source_fleet_id, target_fleet_id, ship_id, cargo_transfers,
		_config["per_good_cargo_spaces"], _config["default_good_cargo_space"],
		_current_tick, int(_config["port_min_stay_ticks"])
	)
	if not res.get("ok", false):
		return res
	if bool(res.get("source_retired", false)):
		_auto_routes.erase(source_fleet_id)
	var acc_r: Dictionary = _consume_accounting_events(res.get("accounting_events", []))
	if not acc_r.get("ok", false):
		return acc_r
	return res


func player_start_housing_construction(city_id: String, params: Dictionary) -> Dictionary:
	var city: SingleCitySimulation = get_city(city_id)
	if city == null:
		return _fail_from_state()
	var res: Dictionary = city.start_housing_construction(params)
	if res.get("ok", false):
		_sync_city_summary(city_id)
	return res


func player_start_workshop_construction(city_id: String, params: Dictionary) -> Dictionary:
	var city: SingleCitySimulation = get_city(city_id)
	if city == null:
		return _fail_from_state()
	var res: Dictionary = city.start_workshop_construction(params)
	if res.get("ok", false):
		_sync_city_summary(city_id)
	return res


func quote_player_housing_construction(player_account: Variant, city_id: String) -> Dictionary:
	Int128Math.clear_error()
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	var sim: SingleCitySimulation = get_city(city_id)
	if sim == null:
		return {"ok": false, "error": ERR_KEY, "message": "找不到港口：%s" % city_id}
	if not _player_build_catalog.has("housing_standard_beds"):
		return {"ok": false, "error": ERR_RUNTIME, "message": "缺少玩家營建目錄資料"}

	var entity_id: String = String(pa["entity_id"])
	var wh: Warehouse = get_player_warehouse(city_id, entity_id)
	var has_wh: bool = wh != null
	var mkt: Market = sim.market()
	var beds: int = int(_player_build_catalog["housing_standard_beds"])
	var build_days: int = int(_player_build_catalog["housing_build_days"])
	var req_mats: Dictionary = (_player_build_catalog["housing_required_materials_raw"] as Dictionary).duplicate(true)
	var cash_cost_raw: int = int(_player_build_catalog["housing_cash_cost_raw"])

	var quota_v: Variant = sim.housing_zone_quota()
	var zone_ring: String = ""
	var location_score: int = 0
	var land_rent_raw: int = 0
	var has_quota: bool = quota_v != null
	if has_quota:
		var ring_res: Dictionary = (quota_v as Construction.HousingZoneQuota).next_ring_for_beds(beds)
		if not bool(ring_res.get("ok", false)):
			return ring_res
		zone_ring = String(ring_res["ring"])
		location_score = int(ring_res["score"])
		land_rent_raw = int((_player_build_catalog.get("housing_land_rent_by_zone_raw", {}) as Dictionary).get(zone_ring, 0))

	var mat_keys: Array = req_mats.keys()
	mat_keys.sort()
	var mat_rows: Array = []
	for gid_v in mat_keys:
		var gid: String = String(gid_v)
		mat_rows.append({
			"good_id": gid,
			"required_raw": int(req_mats[gid_v]),
			"warehouse_stock_raw": wh.quantity_of(gid) if wh != null else 0,
			"market_stock_raw": mkt.max_buyable_quantity(gid),
		})

	var bal_raw: int = int(pa["balance_raw"])
	var can_build: bool = has_wh and has_quota and (bal_raw >= cash_cost_raw)
	var reason: String = ""
	if not has_wh:
		reason = "須先在本港開立商棧，方可興建住宅"
	elif not has_quota:
		reason = "該港未設定住宅分區額度"
	elif bal_raw < cash_cost_raw:
		reason = "庫銀不足，無法支付營建規費"

	return {
		"ok": true,
		"city_id": city_id,
		"has_warehouse": has_wh,
		"beds": beds,
		"build_days": build_days,
		"zone_ring": zone_ring,
		"location_score": location_score,
		"daily_land_rent_raw": land_rent_raw,
		"cash_cost_raw": cash_cost_raw,
		"player_balance_raw": bal_raw,
		"required_materials_raw": req_mats,
		"material_rows": mat_rows,
		"can_build": can_build,
		"reason": reason,
	}


func player_build_housing(player_account: Variant, city_id: String, gx: int = -1, gy: int = -1, facing: String = "") -> Dictionary:
	var q: Dictionary = quote_player_housing_construction(player_account, city_id)
	if not bool(q.get("ok", false)):
		return q
	if not bool(q.get("has_warehouse", false)):
		return {"ok": false, "error": ERR_PERMISSION, "message": String(q.get("reason", "尚未在本港開立商棧"))}
	if not bool(q.get("can_build", false)):
		var err_code: String = ERR_INSUFFICIENT_FUNDS if int(q["player_balance_raw"]) < int(q["cash_cost_raw"]) else ERR_VALUE
		return {"ok": false, "error": err_code, "message": String(q.get("reason", "無法立項住宅建案"))}

	var explicit_grid: bool = (gx >= 0 and gy >= 0)
	var pre_plan: Dictionary = {}
	if explicit_grid:
		var g_pre: CityGrid.PortCityGridState = city_grid_of(city_id)
		if g_pre == null:
			return {"ok": false, "error": ERR_RUNTIME, "message": "此港棋盤尚未就緒"}
		pre_plan = g_pre.plan_building_placement("housing", "", gx, gy, 2, 2, "", "", facing)
		if not bool(pre_plan.get("ok", false)):
			return {"ok": false, "error": String(pre_plan.get("error", ERR_VALUE)), "plan": pre_plan}

	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	var entity_id: String = String(pa["entity_id"])
	var wh: Warehouse = get_player_warehouse(city_id, entity_id)
	var res: Dictionary = player_start_housing_construction(city_id, {
		"owner_account": pa["acct"],
		"owner_warehouse": wh,
		"beds": int(q["beds"]),
		"required_materials": q["required_materials_raw"],
		"base_prices": _player_build_catalog["base_prices"],
		"total_build_days": int(q["build_days"]),
		"cash_cost_raw": int(q["cash_cost_raw"]),
		"round_index": active_round_index(),
	})
	if not bool(res.get("ok", false)):
		return res
	if explicit_grid:
		var g_post: CityGrid.PortCityGridState = city_grid_of(city_id)
		if g_post != null:
			var proj: Dictionary = res.get("project", {}) as Dictionary
			var pid: String = String(proj.get("project_id", ""))
			var h_spec: Dictionary = proj.get("housing_spec", {}) as Dictionary if proj.get("housing_spec", null) is Dictionary else {}
			var bid: String = String(h_spec.get("building_id", ""))
			var site_b: Dictionary = g_post.place_construction_site(
				pid, "housing", bid, entity_id, "", 1, 1, gx, gy, 2, 2, facing
			)
			res["grid_site"] = site_b
			res["auto_road_cells"] = pre_plan.get("auto_road_cells", [])
	if _warehouse_keeper != null and bool((_warehouse_keeper as Object).call("enabled")):
		var proj_h: Dictionary = res.get("project", {}) as Dictionary
		var missing_h: Array = []
		for rp_h in (proj_h.get("required_materials", []) as Array):
			var rp_arr_h: Array = rp_h as Array
			if rp_arr_h.size() >= 2:
				var gid_h: String = String(rp_arr_h[0])
				if int(rp_arr_h[1]) - Construction.project_delivered_of(proj_h, gid_h) > 0:
					missing_h.append(gid_h)
		if not missing_h.is_empty():
			(_warehouse_keeper as Object).call("on_player_construction_started", self, city_id, missing_h)
	res["quote"] = q
	return res


func quote_player_workshop_construction(
		player_account: Variant,
		city_id: String,
		output_good_id: String) -> Dictionary:
	Int128Math.clear_error()
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	var sim: SingleCitySimulation = get_city(city_id)
	if sim == null:
		return {"ok": false, "error": ERR_KEY, "message": "找不到港口：%s" % city_id}
	if not _player_build_catalog.has("recipes_by_output"):
		return {"ok": false, "error": ERR_RUNTIME, "message": "缺少玩家營建目錄資料"}

	var recipes: Dictionary = _player_build_catalog["recipes_by_output"] as Dictionary
	if not recipes.has(output_good_id):
		return {"ok": false, "error": ERR_VALUE, "message": "該商品未啟用或不可興建工坊：%s" % output_good_id}
	var specs: Dictionary = sim.specialty_goods()
	if not specs.has(output_good_id):
		return {"ok": false, "error": ERR_VALUE, "message": "僅限於特產港口興建對應工坊：%s" % output_good_id}

	var bp: Dictionary = recipes[output_good_id] as Dictionary
	var tier_i: int = int(bp["tier"])
	var req_by_tier: Dictionary = _player_build_catalog["workshop_required_materials_by_tier_raw"] as Dictionary
	var cash_by_tier: Dictionary = _player_build_catalog["workshop_cash_cost_by_tier_raw"] as Dictionary
	var lr_by_tier: Dictionary = _player_build_catalog.get("workshop_land_rent_by_tier_raw", {}) as Dictionary
	var req_mats: Dictionary = (req_by_tier.get(tier_i, {}) as Dictionary).duplicate(true)
	var cash_cost_raw: int = int(cash_by_tier.get(tier_i, 0))
	var build_days: int = int(_player_build_catalog["workshop_build_days"])
	var land_rent_raw: int = int(lr_by_tier.get(tier_i, 0))

	var entity_id: String = String(pa["entity_id"])
	var wh: Warehouse = get_player_warehouse(city_id, entity_id)
	var has_wh: bool = wh != null
	var mkt: Market = sim.market()
	var mat_keys: Array = req_mats.keys()
	mat_keys.sort()
	var mat_rows: Array = []
	for gid_v in mat_keys:
		var gid: String = String(gid_v)
		mat_rows.append({
			"good_id": gid,
			"required_raw": int(req_mats[gid_v]),
			"warehouse_stock_raw": wh.quantity_of(gid) if wh != null else 0,
			"market_stock_raw": mkt.max_buyable_quantity(gid),
		})

	var bal_raw: int = int(pa["balance_raw"])
	var can_build: bool = has_wh and (bal_raw >= cash_cost_raw)
	var reason: String = ""
	if not has_wh:
		reason = "須先在本港開立商棧，方可興建工坊"
	elif bal_raw < cash_cost_raw:
		reason = "庫銀不足，無法支付建廠規費"

	return {
		"ok": true,
		"city_id": city_id,
		"output_good_id": output_good_id,
		"recipe_id": String(bp["recipe_id"]),
		"tier": tier_i,
		"worker_class": int(bp["worker_class"]),
		"max_workers": int(bp["max_workers"]),
		"full_output_qty_raw": int(bp["full_output_qty_raw"]),
		"full_input_demands": (bp["full_input_demands"] as Array).duplicate(true),
		"has_warehouse": has_wh,
		"build_days": build_days,
		"daily_land_rent_raw": land_rent_raw,
		"cash_cost_raw": cash_cost_raw,
		"player_balance_raw": bal_raw,
		"required_materials_raw": req_mats,
		"material_rows": mat_rows,
		"can_build": can_build,
		"reason": reason,
	}


func list_player_buildable_workshops(player_account: Variant, city_id: String) -> Dictionary:
	Int128Math.clear_error()
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	var sim: SingleCitySimulation = get_city(city_id)
	if sim == null:
		return {"ok": false, "error": ERR_KEY, "message": "找不到港口：%s" % city_id}
	var recipes: Dictionary = _player_build_catalog.get("recipes_by_output", {}) as Dictionary
	var spec_keys: Array = sim.specialty_goods().keys()
	spec_keys.sort()
	var options: Array = []
	for gid_v in spec_keys:
		var gid: String = String(gid_v)
		if not recipes.has(gid):
			continue
		var q: Dictionary = quote_player_workshop_construction(player_account, city_id, gid)
		if bool(q.get("ok", false)):
			options.append(q)
	return {
		"ok": true,
		"city_id": city_id,
		"has_warehouse": get_player_warehouse(city_id, String(pa["entity_id"])) != null,
		"options": options,
	}


func player_build_workshop(
		player_account: Variant,
		city_id: String,
		output_good_id: String,
		gx: int = -1,
		gy: int = -1,
		facing: String = "") -> Dictionary:
	var q: Dictionary = quote_player_workshop_construction(player_account, city_id, output_good_id)
	if not bool(q.get("ok", false)):
		return q
	if not bool(q.get("has_warehouse", false)):
		return {"ok": false, "error": ERR_PERMISSION, "message": String(q.get("reason", "尚未在本港開立商棧"))}
	if not bool(q.get("can_build", false)):
		var err_code: String = ERR_INSUFFICIENT_FUNDS if int(q["player_balance_raw"]) < int(q["cash_cost_raw"]) else ERR_VALUE
		return {"ok": false, "error": err_code, "message": String(q.get("reason", "無法立項工坊建案"))}

	var explicit_grid: bool = (gx >= 0 and gy >= 0)
	var pre_plan: Dictionary = {}
	if explicit_grid:
		var g_pre: CityGrid.PortCityGridState = city_grid_of(city_id)
		if g_pre == null:
			return {"ok": false, "error": ERR_RUNTIME, "message": "此港棋盤尚未就緒"}
		pre_plan = g_pre.plan_building_placement("workshop", output_good_id, gx, gy, 2, 2, output_good_id, "", facing)
		if not bool(pre_plan.get("ok", false)):
			return {"ok": false, "error": String(pre_plan.get("error", ERR_VALUE)), "plan": pre_plan}

	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	var entity_id: String = String(pa["entity_id"])
	var wh: Warehouse = get_player_warehouse(city_id, entity_id)
	var res: Dictionary = player_start_workshop_construction(city_id, {
		"owner_account": pa["acct"],
		"owner_warehouse": wh,
		"worker_class": int(q["worker_class"]),
		"max_workers": int(q["max_workers"]),
		"output_good_id": output_good_id,
		"full_output_qty_raw": int(q["full_output_qty_raw"]),
		"full_input_demands": q["full_input_demands"],
		"required_materials": q["required_materials_raw"],
		"base_prices": _player_build_catalog["base_prices"],
		"total_build_days": int(q["build_days"]),
		"cash_cost_raw": int(q["cash_cost_raw"]),
		"round_index": active_round_index(),
		"recipe_id": String(q["recipe_id"]),
		"tier": int(q["tier"]),
	})
	if not bool(res.get("ok", false)):
		return res
	if explicit_grid:
		var g_post: CityGrid.PortCityGridState = city_grid_of(city_id)
		if g_post != null:
			var proj: Dictionary = res.get("project", {}) as Dictionary
			var pid: String = String(proj.get("project_id", ""))
			var w_spec: Dictionary = proj.get("workshop_spec", {}) as Dictionary if proj.get("workshop_spec", null) is Dictionary else {}
			var wid: String = String(w_spec.get("workshop_id", ""))
			var site_b: Dictionary = g_post.place_construction_site(
				pid, "workshop", wid, entity_id, output_good_id, int(q["tier"]), 1, gx, gy, 2, 2, facing
			)
			res["grid_site"] = site_b
			res["auto_road_cells"] = pre_plan.get("auto_road_cells", [])
	if _warehouse_keeper != null and bool((_warehouse_keeper as Object).call("enabled")):
		var proj_w: Dictionary = res.get("project", {}) as Dictionary
		var missing_w: Array = []
		for rp_w in (proj_w.get("required_materials", []) as Array):
			var rp_arr_w: Array = rp_w as Array
			if rp_arr_w.size() >= 2:
				var gid_w: String = String(rp_arr_w[0])
				if int(rp_arr_w[1]) - Construction.project_delivered_of(proj_w, gid_w) > 0:
					missing_w.append(gid_w)
		if not missing_w.is_empty():
			(_warehouse_keeper as Object).call("on_player_construction_started", self, city_id, missing_w)
	res["quote"] = q
	return res


func place_city_building_at(
		player_account: Variant,
		city_id: String,
		kind: String,
		sub_id: String,
		gx: int,
		gy: int,
		facing: String = "") -> Dictionary:
	if kind == "warehouse":
		return player_establish_warehouse(player_account, city_id, gx, gy, facing)
	if kind == "housing":
		return player_build_housing(player_account, city_id, gx, gy, facing)
	if kind == "workshop":
		return player_build_workshop(player_account, city_id, sub_id, gx, gy, facing)
	return {"ok": false, "error": ERR_VALUE, "message": "不支援的營建類別：%s" % kind}


func list_player_construction_sites(player_account: Variant, city_id: String = "") -> Dictionary:
	Int128Math.clear_error()
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	var entity_id: String = String(pa["entity_id"])
	var acct_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var target_cids: Array = []
	if city_id.is_empty():
		for c_v in _city_ids:
			target_cids.append(String(c_v))
	else:
		if not _cities.has(city_id):
			return {"ok": false, "error": ERR_KEY, "message": "找不到港口：%s" % city_id}
		target_cids.append(city_id)

	var money_scale: int = int(_config["money_scale"])
	var sites: Array = []
	for cid_s in target_cids:
		var sim: SingleCitySimulation = _cities[cid_s]
		var cm_v: Variant = sim.construction_manager()
		if cm_v == null:
			continue
		var cm: Construction = cm_v as Construction
		var bo_book: BuyOrders = sim.buy_order_book()
		var mkt: Market = sim.market()
		for p_v in cm.list_projects():
			var proj: Dictionary = p_v
			var p_owner: Array = proj["owner_account"] as Array
			if String(p_owner[ACCT_TYPE_POS]) != acct_type or String(p_owner[ACCT_ENTITY_POS]) != entity_id:
				continue
			var st: String = String(proj["status"])
			if st != Construction.STATUS_GATHERING_MATERIALS and st != Construction.STATUS_BUILDING:
				continue
			var mat_rows: Array = []
			for rp in proj["required_materials"]:
				var gid: String = String(rp[0])
				var req_q: int = int(rp[1])
				var deliv_q: int = Construction.project_delivered_of(proj, gid)
				var short_q: int = maxi(0, req_q - deliv_q)
				var oid_v: Variant = Construction.project_buy_order_id_for(proj, gid)
				var bo_rem: int = 0
				var bo_eff_px_raw: int = 0
				if oid_v != null and bo_book.has_order(String(oid_v)):
					var bo: Dictionary = bo_book.get_order(String(oid_v))
					bo_rem = int(bo.get("remaining_qty_raw", 0))
					var eff_bf: Array = BuyOrders.effective_buy_order_unit_price(bo, mkt)
					if not eff_bf.is_empty():
						bo_eff_px_raw = Pricing.big_frac_to_money_raw(eff_bf, money_scale, FixedPoint.MoneyRounding.CITY_PAYS)
				mat_rows.append({
					"good_id": gid,
					"required_raw": req_q,
					"delivered_raw": deliv_q,
					"shortfall_raw": short_q,
					"buy_order_id": oid_v,
					"buy_order_remaining_raw": bo_rem,
					"buy_order_effective_price_raw": bo_eff_px_raw,
				})
			sites.append({
				"project_id": String(proj["project_id"]),
				"city_id": cid_s,
				"kind": String(proj["kind"]),
				"status": st,
				"total_build_days": int(proj["total_build_days"]),
				"remaining_build_days": int(proj["remaining_build_days"]),
				"cash_cost_raw": int(proj["cash_cost_raw"]),
				"created_day": int(proj["created_day"]),
				"housing_spec": proj.get("housing_spec", null),
				"workshop_spec": proj.get("workshop_spec", null),
				"materials": mat_rows,
			})
	return {"ok": true, "sites": sites}


func player_supply_construction_site_material(
		player_account: Variant,
		city_id: String,
		project_id: String,
		source_kind: String,
		source_id: String,
		good_id: String,
		max_qty_raw: int) -> Dictionary:
	Int128Math.clear_error()
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	var sim: SingleCitySimulation = get_city(city_id)
	if sim == null:
		return {"ok": false, "error": ERR_KEY, "message": "找不到港口：%s" % city_id}
	if max_qty_raw <= 0:
		return _fail_res(ERR_VALUE)
	var cm_v: Variant = sim.construction_manager()
	if cm_v == null:
		return _fail_res(ERR_RUNTIME)
	var cm: Construction = cm_v as Construction
	var proj: Dictionary = cm.get_project(project_id)
	if proj.is_empty():
		return _fail_from_state()
	var entity_id: String = String(pa["entity_id"])
	var acct_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var p_owner: Array = proj["owner_account"] as Array
	if String(p_owner[ACCT_TYPE_POS]) != acct_type or String(p_owner[ACCT_ENTITY_POS]) != entity_id:
		return _fail_res(ERR_PERMISSION)
	if String(proj["status"]) != Construction.STATUS_GATHERING_MATERIALS:
		return _fail_res(ERR_VALUE)
	var shortfall: int = Construction.project_shortfall_of(proj, good_id)
	if shortfall <= 0:
		return _fail_res(ERR_VALUE)

	var res: Dictionary
	if source_kind == SUPPLY_SOURCE_WAREHOUSE:
		var wh: Warehouse = get_player_warehouse(city_id, entity_id)
		if wh == null:
			return _fail_res(ERR_KEY)
		var avail_wh: int = wh.quantity_of(good_id)
		if avail_wh <= 0:
			return _fail_res(Warehouse.ERR_INSUFFICIENT_STOCK)
		var eff_wh_q: int = mini(max_qty_raw, mini(shortfall, avail_wh))
		res = sim.supply_construction_project_from_warehouse(project_id, wh, good_id, eff_wh_q)
	elif source_kind == SUPPLY_SOURCE_FLEET:
		var fl: Fleet.FleetInstance = _fleet_registry.get_fleet(source_id)
		if fl == null:
			return _fail_from_state()
		if String(fl.owner_account_ref[ACCT_TYPE_POS]) != acct_type or String(fl.owner_account_ref[ACCT_ENTITY_POS]) != entity_id:
			return _fail_res(ERR_OWNERSHIP)
		if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null or String(fl.current_port_id) != city_id:
			return _fail_res(ERR_NOT_DOCKED)
		if fl.is_repairing(_current_tick):
			return _fail_res(Fleet.ERR_REPAIR_IN_PROGRESS)
		var avail_fl: int = fl.cargo_hold.quantity_of(good_id)
		if avail_fl <= 0:
			return _fail_res(Warehouse.ERR_INSUFFICIENT_STOCK)
		var eff_fl_q: int = mini(max_qty_raw, mini(shortfall, avail_fl))
		res = sim.supply_construction_project_from_fleet(project_id, fl, good_id, eff_fl_q, _current_tick)
		if bool(res.get("ok", false)) and eff_fl_q > 0:
			fl.mark_cargo_activity_at_port()
	else:
		return _fail_res(ERR_VALUE)

	if bool(res.get("ok", false)):
		_sync_city_summary(city_id)
	return res


func player_set_workshop_capacity(
		player_account: Variant,
		city_id: String,
		output_good_id: String,
		capacity_pct: Variant) -> Dictionary:
	Int128Math.clear_error()
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	var sim: SingleCitySimulation = get_city(city_id)
	if sim == null:
		return {"ok": false, "error": ERR_KEY, "message": "找不到港口：%s" % city_id}
	if typeof(capacity_pct) != TYPE_INT:
		return _fail_res(ERR_TYPE)
	var pct_i: int = int(capacity_pct)
	var allowed: Array = _player_industry_rules.get("player_workshop_capacity_tiers_pct", []) as Array
	if allowed.find(pct_i) < 0:
		return {"ok": false, "error": ERR_VALUE, "message": "產能檔位不在允許六檔內：%d%%" % pct_i}
	var ratio_bf: Array = BigFrac.make_ints(pct_i, PERCENT_MULTIPLIER_INT)
	var res: Dictionary = sim.set_owner_good_capacity_ratio(pa["acct"], output_good_id, ratio_bf, active_round_index())
	if not bool(res.get("ok", false)):
		return res
	_sync_city_summary(city_id)
	return {
		"ok": true,
		"city_id": city_id,
		"output_good_id": output_good_id,
		"capacity_pct": pct_i,
		"workshops": res.get("workshops", []),
	}


func _find_city_workshop_for_owner(sim: SingleCitySimulation, workshop_id: String, entity_id: String) -> Dictionary:
	var acct_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	for ws_v in sim.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if ws.workshop_id == workshop_id:
			var same_owner: bool = (
				String(ws.owner_account[ACCT_TYPE_POS]) == acct_type
				and String(ws.owner_account[ACCT_ENTITY_POS]) == entity_id
			)
			return {"found": true, "owned": same_owner, "workshop": ws}
	return {"found": false, "owned": false, "workshop": null}


func player_mothball_workshop(player_account: Variant, city_id: String, workshop_id: String) -> Dictionary:
	Int128Math.clear_error()
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	var sim: SingleCitySimulation = get_city(city_id)
	if sim == null:
		return {"ok": false, "error": ERR_KEY, "message": "找不到港口：%s" % city_id}
	var chk: Dictionary = _find_city_workshop_for_owner(sim, workshop_id, String(pa["entity_id"]))
	if not bool(chk["found"]):
		return _fail_res(ERR_KEY)
	if not bool(chk["owned"]):
		return _fail_res(ERR_PERMISSION)
	var res: Dictionary = sim.mothball_workshop(workshop_id, active_round_index())
	if bool(res.get("ok", false)):
		_sync_city_summary(city_id)
	return res


func player_reopen_workshop(player_account: Variant, city_id: String, workshop_id: String) -> Dictionary:
	Int128Math.clear_error()
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	var sim: SingleCitySimulation = get_city(city_id)
	if sim == null:
		return {"ok": false, "error": ERR_KEY, "message": "找不到港口：%s" % city_id}
	var chk: Dictionary = _find_city_workshop_for_owner(sim, workshop_id, String(pa["entity_id"]))
	if not bool(chk["found"]):
		return _fail_res(ERR_KEY)
	if not bool(chk["owned"]):
		return _fail_res(ERR_PERMISSION)
	var res: Dictionary = sim.reopen_workshop(workshop_id, active_round_index())
	if bool(res.get("ok", false)):
		_sync_city_summary(city_id)
	return res


func inspect_player_workshop_groups(player_account: Variant, city_id: String = "") -> Dictionary:
	Int128Math.clear_error()
	var pa: Dictionary = _resolve_player_acct_and_idx(player_account)
	if not bool(pa.get("ok", false)):
		return pa
	var entity_id: String = String(pa["entity_id"])
	var acct_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var target_cids: Array = []
	if city_id.is_empty():
		for c_v in _city_ids:
			target_cids.append(String(c_v))
	else:
		if not _cities.has(city_id):
			return {"ok": false, "error": ERR_KEY, "message": "找不到港口：%s" % city_id}
		target_cids.append(city_id)

	var lr_by_tier: Dictionary = _player_build_catalog.get("workshop_land_rent_by_tier_raw", {}) as Dictionary
	var groups: Array = []
	for cid_s in target_cids:
		var sim: SingleCitySimulation = _cities[cid_s]
		var wh: Warehouse = get_player_warehouse(cid_s, entity_id)
		var by_good: Dictionary = {}
		for ws_v in sim.workshops():
			var ws: SingleCitySimulation.WorkshopState = ws_v
			if String(ws.owner_account[ACCT_TYPE_POS]) != acct_type or String(ws.owner_account[ACCT_ENTITY_POS]) != entity_id:
				continue
			if not by_good.has(ws.output_good_id):
				by_good[ws.output_good_id] = []
			(by_good[ws.output_good_id] as Array).append(ws)
		var g_keys: Array = by_good.keys()
		g_keys.sort()
		for gid_v in g_keys:
			var gid: String = String(gid_v)
			var list_ws: Array = by_good[gid] as Array
			var rep_ws: SingleCitySimulation.WorkshopState = list_ws[0] as SingleCitySimulation.WorkshopState
			var ratio_bf: Array = sim.owner_good_capacity_ratio(pa["acct"], gid)
			var cap_pct: int = BigInt.to_int(
				BigInt.floor_div(
					BigInt.mul(ratio_bf[FRAC_NUM_POS], BigInt.from_int(PERCENT_MULTIPLIER_INT)),
					ratio_bf[FRAC_DEN_POS]
				)
			)
			var max_w_sum: int = 0
			var act_w_sum: int = 0
			var eff_w_sum: int = 0
			var moth_count: int = 0
			var daily_lr_sum: int = 0
			var ws_rows: Array = []
			for ws_v2 in list_ws:
				var w2: SingleCitySimulation.WorkshopState = ws_v2 as SingleCitySimulation.WorkshopState
				max_w_sum += w2.max_workers
				act_w_sum += w2.active_workers
				eff_w_sum += w2.effective_max_workers()
				if w2.is_mothballed:
					moth_count += 1
				daily_lr_sum += int(lr_by_tier.get(w2.tier, 0))
				ws_rows.append({
					"workshop_id": w2.workshop_id,
					"tier": w2.tier,
					"worker_class": w2.worker_class,
					"active_workers": w2.active_workers,
					"max_workers": w2.max_workers,
					"effective_max_workers": w2.effective_max_workers(),
					"is_mothballed": w2.is_mothballed,
				})
			groups.append({
				"city_id": cid_s,
				"output_good_id": gid,
				"recipe_id": rep_ws.recipe_id,
				"tier": rep_ws.tier,
				"worker_class": rep_ws.worker_class,
				"workshop_count": list_ws.size(),
				"mothballed_count": moth_count,
				"capacity_pct": cap_pct,
				"active_workers_sum": act_w_sum,
				"effective_max_workers_sum": eff_w_sum,
				"max_workers_sum": max_w_sum,
				"daily_land_rent_raw": daily_lr_sum,
				"warehouse_output_stock_raw": wh.quantity_of(gid) if wh != null else 0,
				"workshops": ws_rows,
			})
	return {
		"ok": true,
		"groups": groups,
		"land_rent_enabled": bool(_player_build_catalog.get("land_rent_enabled", false)),
	}


# ---------------------------------------------------------------- 24-tick 主推進與全圖同步日結算（Steps 0–3 / Steps 1–11）

func _auto_sell_unified(target_fleet: Variant, good_id: String, qty_raw: int, price_limit: Variant) -> Dictionary:
	var fl: Fleet.FleetInstance = target_fleet
	var avail_raw: int = fl.cargo_hold.quantity_of(good_id)
	var eff_qty_raw: int = qty_raw
	if qty_raw > 0 and qty_raw < avail_raw:
		eff_qty_raw = Fleet.floor_to_whole_units_raw(qty_raw, fl.cargo_hold.qty_scale)
		if eff_qty_raw <= 0:
			return {"ok": true, "executed_qty_raw": 0, "net_cash_delta_raw": 0, "accounting_events": []}
	var rep: Dictionary = sell_fleet_cargo_at_port(fl.fleet_id, good_id, eff_qty_raw, price_limit)
	if not rep.get("ok", false):
		return rep
	# sell_fleet_cargo_at_port 已完整消費普通市場與急單交貨之會計事件，此處固定回傳 [] 避免 auto_route 重複消費。
	var total_tax_raw: int = 0
	var total_gross_raw: int = 0
	var total_cogs_raw: int = 0
	for m_rcpt_v in (rep.get("market_receipts", []) as Array):
		var m_rcpt: Dictionary = m_rcpt_v as Dictionary
		var mq: Dictionary = m_rcpt.get("quote", {}) as Dictionary
		total_gross_raw += int(mq.get("trade_amount_raw", 0))
		total_tax_raw += int(mq.get("tax_amount_raw", int(mq.get("city_tax_raw", 0)) + int(mq.get("gov_tax_raw", 0))))
		total_cogs_raw += int(m_rcpt.get("seller_accounting_cogs_raw", 0))
	for bo_rcpt_v in (rep.get("buy_order_receipts", []) as Array):
		var bo_rcpt: Dictionary = bo_rcpt_v as Dictionary
		var boq: Dictionary = bo_rcpt.get("quote", {}) as Dictionary
		total_gross_raw += int(boq.get("gross_amount_raw", 0))
		total_tax_raw += int(boq.get("city_tax_raw", 0)) + int(boq.get("gov_tax_raw", 0))
		var bo_cogs: int = int(bo_rcpt.get("seller_ex_tax_cogs_raw", bo_rcpt.get("seller_accounting_cogs_raw", 0)))
		if bo_cogs == 0:
			for ev_bo_v in (bo_rcpt.get("accounting_events", []) as Array):
				if ev_bo_v is Dictionary and (ev_bo_v as Dictionary).has("seller_cogs_raw"):
					bo_cogs += int((ev_bo_v as Dictionary)["seller_cogs_raw"])
		total_cogs_raw += bo_cogs
	var realized_pnl_raw: int = total_gross_raw - total_tax_raw - total_cogs_raw
	return {
		"ok": true,
		"executed_qty_raw": int(rep["total_sold_qty_raw"]),
		"net_cash_delta_raw": int(rep["total_net_cash_delta_raw"]),
		"tax_raw": total_tax_raw,
		"realized_pnl_raw": realized_pnl_raw,
		"accounting_events": [],
	}


func _add_phase_usec(key: String, delta_usec: int) -> void:
	if _phase_timings_usec == null or delta_usec <= 0:
		return
	var map: Dictionary = _phase_timings_usec
	map[key] = int(map.get(key, 0)) + delta_usec


func _acct_usec_now() -> int:
	if _phase_timings_usec == null:
		return 0
	return int((_phase_timings_usec as Dictionary).get("accounting_pnl_aggregation", 0))


func _run_world_daily_settlement(day_index: int) -> Dictionary:
	_sync_world_ctx_clock()
	var track_time: bool = _phase_timings_usec != null
	var produced_raw: Dictionary = {}
	var resident_raw: Dictionary = {}
	var workshop_raw: Dictionary = {}
	var construction_raw: Dictionary = {}
	var shipbuilding_raw: Dictionary = {}
	var official_procurement_raw: Dictionary = {}

	# Steps 1–8：全城經濟／生產／消耗／市場日結
	var pre_by_city: Dictionary = {}
	for cid_s in _city_ids:
		var pre_res: Dictionary = (_cities[cid_s] as SingleCitySimulation).advance_day_steps_1_to_8()
		if not pre_res.get("ok", false):
			return pre_res
		pre_by_city[cid_s] = pre_res
		_sync_city_summary(cid_s)

	# Step 9：D1 城市動態擴建／封存／重啟
	if _city_expansion_handler != null:
		var t_d1: int = Time.get_ticks_usec() if track_time else 0
		var acct_before_d1: int = _acct_usec_now() if track_time else 0
		var ce_res: Variant = (_city_expansion_handler as Object).call(
			"on_daily_settlement_step9", _world_ctx, day_index, pre_by_city
		)
		if ce_res is Dictionary and not bool((ce_res as Dictionary).get("ok", true)):
			return ce_res as Dictionary
		if ce_res is Dictionary:
			var acc_d1_res: Dictionary = _consume_accounting_events((ce_res as Dictionary).get("accounting_events", []))
			if not acc_d1_res.get("ok", false):
				return acc_d1_res
		for cid_s in _city_ids:
			_sync_city_summary(cid_s)
		if track_time:
			var acct_d1: int = maxi(0, _acct_usec_now() - acct_before_d1)
			_add_phase_usec("day_d1_city_expansion", maxi(0, (Time.get_ticks_usec() - t_d1) - acct_d1))

	# Step 9.5：L4C 造船廠工期推進與餘貨直購（嚴格排除 Step 6 當日新產與禮讓城建）
	if _shipbuilding_manager != null and _shipbuilding_manager.enabled():
		var t_sb: int = Time.get_ticks_usec() if track_time else 0
		var acct_before_sb: int = _acct_usec_now() if track_time else 0
		var today_new_out_by_port: Dictionary = {}
		for cid_s in _city_ids:
			var sim: SingleCitySimulation = _cities[cid_s]
			var pre_s: Dictionary = pre_by_city[cid_s]
			today_new_out_by_port[cid_s] = Shipbuilding.extract_today_new_output_from_settlement(
				pre_s["settlement"], sim.city_warehouse().owner_id, cid_s
			)
		var sb_res: Dictionary = _shipbuilding_manager.run_daily_settlement_step(
			_world_ctx, day_index, today_new_out_by_port
		)
		if not sb_res.get("ok", false):
			return sb_res
		var acc_sb: Dictionary = _consume_accounting_events(sb_res.get("accounting_events", []))
		if not acc_sb.get("ok", false):
			return acc_sb
		_record_shipbuilding_consumed_by_port(sb_res.get("shipbuilding_consumed_by_port", {}))
		if track_time:
			var acct_sb: int = maxi(0, _acct_usec_now() - acct_before_sb)
			_add_phase_usec("day_shipbuilding_progression", maxi(0, (Time.get_ticks_usec() - t_sb) - acct_sb))

	# Step 9.6：M7-1 港務工程（航道疏浚與船廠擴建）籌料追價與施工倒數竣工
	if _port_project_manager != null:
		var t_pp: int = Time.get_ticks_usec() if track_time else 0
		var pp_res: Dictionary = _port_project_manager.run_daily_settlement_step(_world_ctx, day_index)
		if not pp_res.get("ok", false):
			return pp_res
		if _municipal_governance != null and _municipal_governance.enabled():
			for comp_v in (pp_res.get("completed_today", []) as Array):
				var comp_d: Dictionary = comp_v
				var p_cid: String = String(comp_d.get("city_id", ""))
				if _cities.has(p_cid):
					_municipal_governance.on_port_project_completed(
						p_cid, comp_d, day_index, (_cities[p_cid] as SingleCitySimulation).governor_account()
					)
		if track_time:
			_add_phase_usec("day_port_projects", Time.get_ticks_usec() - t_pp)

	# Step 10：開盤定價重算、全城單城守恆與會計日結群組損益直通
	var city_reports: Array = []
	for cid_s in _city_ids:
		var sim: SingleCitySimulation = _cities[cid_s]
		var rep: Dictionary = sim.finalize_day_step_10(pre_by_city[cid_s])
		if not rep.get("ok", false):
			return rep
		_sync_city_summary(cid_s)
		if not _city_grids.is_empty():
			sync_city_grid_from_sim(cid_s)
		city_reports.append({"city_id": cid_s, "report": rep})
		if _accounting_engine != null:
			var t_acc10: int = Time.get_ticks_usec() if track_time else 0
			_accounting_engine.record_city_daily_settlement(
				cid_s, sim.city_account(), rep["settlement"], rep["locked_prices"]
			)
			if track_time:
				_add_phase_usec("day_accounting_daily", Time.get_ticks_usec() - t_acc10)
		var inv_list: Array = (rep["settlement"] as Dictionary).get("inventory_conservation", [])
		for rec_v in inv_list:
			var rec: Dictionary = rec_v
			var gid: String = String(rec["good_id"])
			var new_out_raw: int = int(rec.get("new_output_raw", rec.get("new_output", 0)))
			var res_used_raw: int = int(rec.get("resident_used_raw", rec.get("resident_used", 0)))
			var ws_in_raw: int = int(rec.get("workshop_inputs_raw", rec.get("workshop_inputs", 0)))
			var con_used_raw: int = int(rec.get("construction_used_raw", rec.get("construction_used", 0)))
			if new_out_raw > 0:
				produced_raw[gid] = int(produced_raw.get(gid, 0)) + new_out_raw
			if res_used_raw > 0:
				resident_raw[gid] = int(resident_raw.get(gid, 0)) + res_used_raw
			if ws_in_raw > 0:
				workshop_raw[gid] = int(workshop_raw.get(gid, 0)) + ws_in_raw
			if con_used_raw > 0:
				construction_raw[gid] = int(construction_raw.get(gid, 0)) + con_used_raw
		_merge_raw_map(construction_raw, sim.consume_pending_construction_consumed())
		_merge_raw_map(shipbuilding_raw, sim.consume_pending_shipbuilding_consumed())
		_merge_raw_map(official_procurement_raw, sim.consume_pending_official_procurement_consumed())

	# Step 11a：船員日薪結算（全部停港／在途船隊 → MARS_POOL，被動支出）
	var t_crew: int = Time.get_ticks_usec() if track_time else 0
	var money_scale: int = int(_config["money_scale"])
	var crew_payments: Array = []
	for fl_v in _fleet_registry.list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		var cw: PackedInt64Array = fl.crew_wage_per_day
		var wage_raw: int = FixedPoint.money_from_fraction(
			cw[FRAC_NUM_POS], cw[FRAC_DEN_POS], money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES
		)
		if Int128Math.last_error != "":
			return _fail_from_state()
		if wage_raw > 0:
			var tid: int = _ledger.transfer(
				day_index,
				Ledger.make_spec(
					Ledger.MoneyFlowCategory.CREW_WAGE,
					fl.owner_account_idx,
					Ledger.MARS_POOL_INDEX,
					wage_raw,
					Ledger.ExpenseNature.PASSIVE,
					MEMO_CREW_WAGE_PREFIX + fl.fleet_id
				)
			)
			if tid < 0:
				return _fail_from_state()
		crew_payments.append({
			"fleet_id": fl.fleet_id,
			"owner_account": [fl.owner_account_ref[ACCT_TYPE_POS], fl.owner_account_ref[ACCT_ENTITY_POS]],
			"amount_raw": wage_raw,
		})
	if track_time:
		_add_phase_usec("day_world_crew_wages", Time.get_ticks_usec() - t_crew)

	if _accounting_engine != null:
		var t_acc11: int = Time.get_ticks_usec() if track_time else 0
		_accounting_engine.record_crew_wages(crew_payments)
		_accounting_engine.record_daily_fleet_capital(to_accounting_ctx())
		for ar_fid_v in _auto_routes:
			var ar_fid: String = String(ar_fid_v)
			var ar_ctrl: AutoRoute.RouteController = _auto_routes[ar_fid] as AutoRoute.RouteController
			_sync_route_pnl(ar_fid, ar_ctrl.enabled())
		if track_time:
			_add_phase_usec("day_accounting_daily", Time.get_ticks_usec() - t_acc11)

	# Stage 1：五大通商圈港務工程竣工／180 日特許商首委任／AI 商首 2x 升級／90 日官府採辦與上貢
	# 必須於 review_fleet_expansions 前執行，確保當日 TREASURY_TRIBUTE / CONSTRUCTION_COST 分錄
	# 不會遺留於 _exp_ledger_cursor 之後而在滾動封存帳本時觸發 StaleLedgerCursorError。
	var t_pol: int = Time.get_ticks_usec() if track_time else 0
	if _polity_governance != null and _polity_governance.enabled():
		_polity_governance.advance_port_projects_day(_world_ctx, day_index)
		_polity_governance.run_famine_accountability_check(_world_ctx, day_index)
		_polity_governance.settle_daily_governor_dividends(_world_ctx, day_index)
		_polity_governance.run_governor_review(_world_ctx, day_index)
		_polity_governance.run_ai_governor_policy_review(_world_ctx, day_index)
		_polity_governance.run_ai_governor_upgrades(_world_ctx, day_index)
	if _official_procurement_engine != null and _official_procurement_engine.enabled():
		var op_res: Dictionary = _official_procurement_engine.run_quarterly_cycle(_world_ctx, day_index)
		if not bool(op_res.get("ok", true)):
			return op_res
		for cid_op in _city_ids:
			_merge_raw_map(official_procurement_raw, (_cities[cid_op] as SingleCitySimulation).consume_pending_official_procurement_consumed())
	if track_time:
		_add_phase_usec("day_polity_and_official", Time.get_ticks_usec() - t_pol)

	if _broker_macro_stats != null:
		var t_bms: int = Time.get_ticks_usec() if track_time else 0
		_broker_macro_stats.record_day_end(self, day_index, _current_tick)
		if track_time:
			_add_phase_usec("day_broker_macro_stats", Time.get_ticks_usec() - t_bms)

	if _rival_tycoon_director != null and bool((_rival_tycoon_director as Object).call("enabled")):
		(_rival_tycoon_director as Object).call("on_day_end", self, day_index, _current_tick)
		for cid_d in _city_ids:
			var sim_d: SingleCitySimulation = _cities[cid_d] as SingleCitySimulation
			_merge_raw_map(construction_raw, sim_d.consume_pending_construction_consumed())

	if _warehouse_keeper != null and bool((_warehouse_keeper as Object).call("enabled")):
		(_warehouse_keeper as Object).call("on_day_end", self, day_index, _current_tick)
		for cid_wk in _city_ids:
			var sim_wk: SingleCitySimulation = _cities[cid_wk] as SingleCitySimulation
			_merge_raw_map(shipbuilding_raw, sim_wk.consume_pending_shipbuilding_consumed())
			_merge_raw_map(construction_raw, sim_wk.consume_pending_construction_consumed())

	# Step 11b：散商動態擴編週期巡檢（G26 啟用 rival_fleet_evolver 時接管）＋ L2 商會顧問日終週檢
	if _rival_fleet_evolver != null and bool((_rival_fleet_evolver as Object).call("enabled")):
		var t_rfe: int = Time.get_ticks_usec() if track_time else 0
		(_rival_fleet_evolver as Object).call("on_day_end", self, day_index, _current_tick)
		if track_time:
			_add_phase_usec("day_world_fleet_expansion", Time.get_ticks_usec() - t_rfe)
	elif _trader_ai_handler != null:
		var ai_obj_e: Object = _trader_ai_handler as Object
		if ai_obj_e.has_method("review_fleet_expansions"):
			var t_fe: int = Time.get_ticks_usec() if track_time else 0
			var acct_before_fe: int = _acct_usec_now() if track_time else 0
			var fe_res: Variant = ai_obj_e.call("review_fleet_expansions", _world_ctx, day_index)
			if fe_res is Dictionary:
				var fed: Dictionary = fe_res
				if not bool(fed.get("ok", true)):
					return fed
				var acc_fe: Dictionary = _consume_accounting_events(fed.get("accounting_events", []))
				if not acc_fe.get("ok", false):
					return acc_fe
			if track_time:
				var acct_fe: int = maxi(0, _acct_usec_now() - acct_before_fe)
				_add_phase_usec("day_world_fleet_expansion", maxi(0, (Time.get_ticks_usec() - t_fe) - acct_fe))

	if _trader_ai_handler != null:
		var ai_obj: Object = _trader_ai_handler as Object
		if ai_obj.has_method("review_trader_advisor_mandates"):
			var t_adv: int = Time.get_ticks_usec() if track_time else 0
			ai_obj.call("review_trader_advisor_mandates", _world_ctx, day_index)
			if track_time:
				_add_phase_usec("day_trader_advisor_plan", Time.get_ticks_usec() - t_adv)

	var municipal_tributes: Array = []
	var municipal_elections: Array = []
	# Step 11b.5：M7-3 市政治理日結（月度公庫盈餘上貢政權 ＋ 市長競選揭曉／任期改選）
	if _municipal_governance != null and _municipal_governance.enabled():
		var t_mg: int = Time.get_ticks_usec() if track_time else 0
		var mg_res: Dictionary = _municipal_governance.run_daily_settlement_step(
			_ledger, _cities, _city_ids, day_index
		)
		if not bool(mg_res.get("ok", false)):
			return mg_res
		var acc_mg: Dictionary = _consume_accounting_events(mg_res.get("accounting_events", []))
		if not bool(acc_mg.get("ok", false)):
			return acc_mg
		municipal_tributes = mg_res.get("tributes_today", []) as Array
		municipal_elections = mg_res.get("elections_today", []) as Array
		if track_time:
			_add_phase_usec("day_municipal_governance", Time.get_ticks_usec() - t_mg)

	if _market_share_engine != null and (_market_share_engine is Object) and (_market_share_engine as Object).has_method("on_day_end"):
		(_market_share_engine as Object).call("on_day_end", self, day_index)

	if _accounting_engine != null and _accounting_engine.has_method("record_player_daily_snapshot"):
		_accounting_engine.record_player_daily_snapshot(self, day_index)

	# Step 11c：全圖金錢與全世界貨物雙重守恆強制核對
	var t_cons: int = Time.get_ticks_usec() if track_time else 0
	if not _ledger.assert_conservation(day_index):
		return _fail_from_state()
	var money_conservation: Dictionary = _ledger.verify_conservation()
	if money_conservation.is_empty():
		return _fail_from_state()

	var armory_consumed_raw: Dictionary = {}
	if _tavern_manager != null and _tavern_manager.enabled():
		_tavern_manager.regen_daily_pools(self)
		armory_consumed_raw = _tavern_manager.consume_pending_armory_consumed()
	var combat_lost_raw: Dictionary = {}
	if _naval_combat != null:
		combat_lost_raw = _naval_combat.consume_pending_combat_lost_goods()
	var qty_scale: int = int(_config["qty_scale"])
	var day_end_goods: Dictionary = snapshot_all_goods()
	var goods_conservation: Dictionary = Fleet.verify_global_goods_conservation(
		_day_start_goods, day_end_goods, qty_scale,
		produced_raw, resident_raw, workshop_raw, construction_raw, shipbuilding_raw,
		official_procurement_raw, armory_consumed_raw, combat_lost_raw
	)
	if not goods_conservation.get("ok", false):
		return goods_conservation

	_day_start_goods = day_end_goods
	_current_day += 1
	_sync_world_ctx_clock()
	if track_time:
		_add_phase_usec("day_world_conservation", Time.get_ticks_usec() - t_cons)

	return {
		"ok": true,
		"day_index": day_index,
		"city_reports": city_reports,
		"crew_wage_payments": crew_payments,
		"municipal_tributes": municipal_tributes,
		"municipal_elections": municipal_elections,
		"money_conservation": money_conservation,
		"global_goods_conservation": goods_conservation,
	}


func advance_tick() -> Dictionary:
	Int128Math.clear_error()
	var track_time: bool = _phase_timings_usec != null
	var prev_tick: int = _current_tick
	_last_tick_warnings.clear()
	_current_tick += 1
	var tick_idx: int = _current_tick
	var day_index: int = _current_day + FIRST_DAY_INDEX
	var ticks_per_day: int = int(_config["ticks_per_day"])
	var tick_in_day: int = ((tick_idx - TICK_IN_DAY_OFFSET) % ticks_per_day) + TICK_IN_DAY_OFFSET
	_sync_world_ctx_clock()

	if _accounting_engine != null and _accounting_engine.has_method("set_accounting_day"):
		_accounting_engine.set_accounting_day(day_index)

	# Step 0：啟動於上一時刻下單的 PENDING 造船單（保護同 tick 暫停手滑無損退單窗口）
	if _shipbuilding_manager != null and _shipbuilding_manager.enabled() and _shipbuilding_manager.has_pending_orders():
		var t_sb_act: int = Time.get_ticks_usec() if track_time else 0
		var acct_before_act: int = _acct_usec_now() if track_time else 0
		var act_res: Dictionary = _shipbuilding_manager.activate_pending_orders(_world_ctx, day_index, tick_idx)
		if not act_res.get("ok", false):
			_rollback_tick_clock(prev_tick)
			return act_res
		var acc_act: Dictionary = _consume_accounting_events(act_res.get("accounting_events", []))
		if not acc_act.get("ok", false):
			_rollback_tick_clock(prev_tick)
			return acc_act
		_record_shipbuilding_consumed_by_port(act_res.get("shipbuilding_consumed_by_port", {}))
		if track_time:
			var acct_act: int = maxi(0, _acct_usec_now() - acct_before_act)
			_add_phase_usec("day_shipbuilding_progression", maxi(0, (Time.get_ticks_usec() - t_sb_act) - acct_act))

	# Step 0b：海寇生態巡邏與同桶槽遭遇攔截（與大海圖並行）
	if _pirate_director != null and _pirate_director.enabled():
		_pirate_director.advance_and_intercept(self, tick_idx)

	# Step 0c：並行海戰每 1 Tick 雙邊同步回合結算（交戰期間外部大海圖照常運作）
	if _naval_combat != null and _naval_combat.enabled():
		for active_battle_v in _naval_combat.active_battles():
			var ab: NavalCombat.BattleState = active_battle_v
			_naval_combat.step_battle_round(ab.battle_id, self, tick_idx)

	# Step 1：海上航行推進、抵港牙行郵袋同步、L4B 航行耗損、L4B.2 淺港駁船
	var t_voyage: int = Time.get_ticks_usec() if track_time else 0
	var arrived_ids: Array = []
	var arrived_voyages: Array = []
	var min_voyage_ticks: int = int(_config["min_voyage_ticks"])
	for fl_v in _fleet_registry.list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl.status != Fleet.STATUS_SAILING or fl.in_combat:
			continue
		var completed_voyage: Variant = fl.voyage
		var arrived: bool = fl.advance_voyage_tick(tick_idx, min_voyage_ticks)
		if arrived:
			var is_city_port: bool = fl.current_port_id != null and _cities.has(String(fl.current_port_id))
			if _maritime_network != null:
				if is_city_port:
					_maritime_network.register_fleet_bucket(fl.fleet_id, 0)
				elif fl.current_port_id != null:
					var cp_b: int = _maritime_network.chokepoint_bucket_id(String(fl.current_port_id))
					_maritime_network.register_fleet_bucket(fl.fleet_id, cp_b)
			arrived_ids.append(fl.fleet_id)
			if completed_voyage != null:
				arrived_voyages.append([fl, completed_voyage])
			if is_city_port and fl.current_port_id != null:
				fl.cargo_hold.increment_all_hops()
				_assign_trader_arrival_dwell(fl, tick_idx)
				if _intel_sync_hook != null:
					var arr_hook_res: Variant = (_intel_sync_hook as Object).call(
						"on_fleet_arrival", _world_ctx, fl, String(fl.current_port_id), tick_idx
					)
					if arr_hook_res is Dictionary and not bool((arr_hook_res as Dictionary).get("ok", true)):
						_rollback_tick_clock(prev_tick)
						return arr_hook_res as Dictionary
				if _broker_macro_stats != null:
					if fl.owner_account_ref.size() >= 1 and String(fl.owner_account_ref[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]:
						_broker_macro_stats.record_player_visit(self, String(fl.current_port_id), tick_idx)
				if _tavern_manager != null and _tavern_manager.enabled() and not _has_active_player_auto_route(fl):
					_tavern_manager.auto_resupply_docked_fleet(self, fl, String(fl.current_port_id), day_index)
		elif _maritime_network != null and fl.voyage != null:
			var voy_s: Dictionary = fl.voyage
			var segs_s: Array = (voy_s.get("route", {}) as Dictionary).get("segments", [])
			var seg_idx_s: int = int(voy_s.get("seg_idx", 0))
			if seg_idx_s >= 0 and seg_idx_s < segs_s.size():
				var b_id: int = _maritime_network.bucket_id_for_lane_dot(segs_s[seg_idx_s] as Dictionary, int(voy_s.get("dot_idx", 0)))
				fl.set_voyage_bucket_id(b_id)
				_maritime_network.register_fleet_bucket(fl.fleet_id, b_id)
	if track_time:
		_add_phase_usec("tick_voyage", Time.get_ticks_usec() - t_voyage)

	if not arrived_voyages.is_empty() and _hull_repair_manager != null and _hull_repair_manager.enabled():
		var t_hull: int = Time.get_ticks_usec() if track_time else 0
		for pair_v in arrived_voyages:
			var pair: Array = pair_v
			var arrived_fl: Fleet.FleetInstance = pair[0]
			var comp_voyage: Dictionary = pair[1]
			var wear_res: Dictionary = _hull_repair_manager.apply_arrival_wear(
				arrived_fl.to_repair_dict(), comp_voyage, tick_idx
			)
			if not wear_res.get("ok", false):
				_rollback_tick_clock(prev_tick)
				return wear_res
			if wear_res.get("fleet_update", null) != null:
				if not arrived_fl.apply_repair_update(wear_res["fleet_update"]):
					_rollback_tick_clock(prev_tick)
					return _fail_from_state()
			var acc_wear: Dictionary = _consume_accounting_events(wear_res.get("accounting_events", []))
			if not acc_wear.get("ok", false):
				_rollback_tick_clock(prev_tick)
				return acc_wear
		if track_time:
			_add_phase_usec("tick_hull_wear_and_repair", Time.get_ticks_usec() - t_hull)

	var port_min_stay_ticks: int = int(_config["port_min_stay_ticks"])
	if not arrived_voyages.is_empty() and _harbor_lighterage_manager != null and _harbor_lighterage_manager.is_enabled():
		var t_lt: int = Time.get_ticks_usec() if track_time else 0
		var acct_before_lt: int = _acct_usec_now() if track_time else 0
		for pair_v2 in arrived_voyages:
			var pair2: Array = pair_v2
			var arrived_fl2: Fleet.FleetInstance = pair2[0]
			if arrived_fl2.current_port_id != null and _cities.has(String(arrived_fl2.current_port_id)):
				var port_id: String = String(arrived_fl2.current_port_id)
				var lt_res: Dictionary = _harbor_lighterage_manager.apply_arrival_lighterage(
					arrived_fl2.to_lighterage_dict(), port_id, _ledger, day_index, tick_idx, port_min_stay_ticks
				)
				if lt_res.has("error"):
					_rollback_tick_clock(prev_tick)
					return {"ok": false, "error": String(lt_res["error"])}
				if bool(lt_res.get("applied", false)):
					arrived_fl2.apply_lighterage_timing_update(lt_res.get("fleet_timing_update", null))
					var acc_lt: Dictionary = _consume_accounting_events(lt_res.get("accounting_events", []))
					if not acc_lt.get("ok", false):
						_rollback_tick_clock(prev_tick)
						return acc_lt
					if _has_active_player_auto_route(arrived_fl2):
						_sync_route_pnl(arrived_fl2.fleet_id, true)
		if track_time:
			var acct_lt: int = maxi(0, _acct_usec_now() - acct_before_lt)
			_add_phase_usec("tick_harbor_lighterage", maxi(0, (Time.get_ticks_usec() - t_lt) - acct_lt))

	# Step 2：停港玩家自動循環航線與散商 AI（按進港順序與 fleet_id 確定性執行）
	var t_port_start: int = Time.get_ticks_usec() if track_time else 0
	var acct_before_port: int = _acct_usec_now() if track_time else 0
	var auto_records: Array = []
	var departed_ids: Array = []
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var sell_unified_cb: Callable = Callable(self, "_auto_sell_unified")
	var player_elapsed: int = 0
	var hull_player_elapsed: int = 0
	var trader_elapsed: int = 0

	for port_id_v in _sea_chart.list_port_ids():
		var port_id: String = String(port_id_v)
		if not _cities.has(port_id):
			continue
		var city_sim: SingleCitySimulation = _cities[port_id]
		var docked: Array = _fleet_registry.docked_fleets_at_port(port_id)
		for fl_v in docked:
			var fl: Fleet.FleetInstance = fl_v
			if fl.in_combat:
				continue
			if _tavern_manager != null and _tavern_manager.enabled() and not _has_active_player_auto_route(fl):
				_tavern_manager.auto_resupply_docked_fleet(self, fl, port_id, day_index)
			var owner_type_str: String = String(fl.owner_account_ref[ACCT_TYPE_POS])
			if has_active_auto_route(fl):
				var route_v: Variant = _auto_routes.get(fl.fleet_id, null)
				if route_v != null and (route_v as AutoRoute.RouteController).enabled():
					var t_pl: int = Time.get_ticks_usec() if track_time else 0
					var acct_before_pl: int = _acct_usec_now() if track_time else 0
					var wh_owner_type: int = Warehouse.OwnerType.PLAYER if owner_type_str == player_type else Warehouse.OwnerType.TRADER
					var owner_wh: Warehouse = get_merchant_warehouse(wh_owner_type, port_id, String(fl.owner_account_ref[ACCT_ENTITY_POS]))
					var auto_res: Dictionary = AutoRoute.execute_merchant_auto_route_at_port(
						fl,
						route_v as AutoRoute.RouteController,
						city_sim.market(),
						owner_wh,
						_ledger,
						day_index,
						tick_idx,
						port_min_stay_ticks,
						_config["per_good_cargo_spaces"],
						_config["default_good_cargo_space"],
						sell_unified_cb,
						_hull_repair_manager,
						self,
						_tavern_manager,
						bool(_config.get("zero_port_stay_without_cargo", false)) and owner_type_str == player_type
					)
					if not auto_res.get("ok", false):
						var err_events: Array = auto_res.get("accounting_events", [])
						if not err_events.is_empty():
							var acc_err_r: Dictionary = _consume_accounting_events(err_events, true)
							if not acc_err_r.get("ok", false):
								_rollback_tick_clock(prev_tick)
								return acc_err_r
							_sync_route_pnl(fl.fleet_id, true)
						var err_detail: String = String(auto_res.get("error", "")).strip_edges()
						if err_detail.is_empty():
							err_detail = "站點 %s 排程執行未完成" % port_id
						_halt_fleet_to_standby(fl, "自動航線異常：%s" % err_detail, port_id, tick_idx, day_index)
						continue
					var route_ctrl: AutoRoute.RouteController = route_v as AutoRoute.RouteController
					var auto_events: Array = auto_res.get("accounting_events", [])
					var acc_auto: Dictionary = _consume_accounting_events(auto_events, true)
					if not acc_auto.get("ok", false):
						_rollback_tick_clock(prev_tick)
						return acc_auto
					_sync_route_pnl(fl.fleet_id, true)
					var recs: Array = auto_res.get("records", [])
					var rec_meta: Dictionary = auto_res.get("record_meta", {}) as Dictionary
					if not recs.is_empty():
						auto_records.append({"fleet_id": fl.fleet_id, "records": recs})
						for r_i in range(recs.size()):
							var rec: Dictionary = recs[r_i] as Dictionary
							var rec_qty_raw: int = int(rec.get("executed_qty_raw", rec.get("qty_raw", 0)))
							if rec_qty_raw > 0:
								if _rival_tycoon_director != null and owner_type_str == trader_type:
									(_rival_tycoon_director as Object).call("record_liner_action_qty_raw", fl.fleet_id, rec_qty_raw)
								var rm_pair: Array = rec_meta.get(r_i, [0, 0]) as Array
								route_ctrl.append_log_entry({
									"day_index": day_index,
									"tick_index": tick_idx,
									"event": AUTO_ROUTE_LOG_ACTION,
									"port_id": String(rec["stop_port_id"]),
									"action_type": String(rec["action_type"]),
									"good_id": String(rec["good_id"]),
									"qty_raw": rec_qty_raw,
									"net_cash_delta_raw": int(rec["net_cash_delta_raw"]),
									"tax_raw": int(rm_pair[0]),
									"realized_pnl_raw": int(rm_pair[1]),
								})
					for ev_v in auto_events:
						var ev: Dictionary = ev_v as Dictionary
						if String(ev.get("kind", "")) == Accounting.EVENT_SHIP_REPAIR:
							route_ctrl.append_log_entry({
								"day_index": day_index,
								"tick_index": tick_idx,
								"event": AUTO_ROUTE_LOG_REPAIR,
								"port_id": port_id,
								"net_paid_raw": int(ev.get("net_paid_raw", 0)),
							})
					var next_port: Variant = auto_res.get("next_port_id", null)
					if next_port != null and fl.has_min_crew_to_depart:
						var dep_r: Dictionary = depart_fleet_with_hooks(fl.fleet_id, String(next_port), tick_idx)
						if not dep_r.get("ok", false):
							var dep_err: String = String(dep_r.get("error", "")).strip_edges()
							if dep_err.is_empty():
								dep_err = "離港前往 %s 受阻" % String(next_port)
							_halt_fleet_to_standby(fl, "自動航線離港受阻：%s" % dep_err, port_id, tick_idx, day_index)
							continue
						departed_ids.append(fl.fleet_id)
						route_ctrl.append_log_entry({
							"day_index": day_index,
							"tick_index": tick_idx,
							"event": AUTO_ROUTE_LOG_DEPART,
							"from_port_id": port_id,
							"to_port_id": String(next_port),
						})
					if track_time:
						var acct_pl: int = maxi(0, _acct_usec_now() - acct_before_pl)
						player_elapsed += maxi(0, (Time.get_ticks_usec() - t_pl) - acct_pl)
			elif owner_type_str == trader_type and _official_staple_service != null and bool((_official_staple_service as Object).call("handles_fleet", fl)):
				var t_os: int = Time.get_ticks_usec() if track_time else 0
				var os_res: Variant = (_official_staple_service as Object).call("handle_docked_fleet", self, fl, port_id, tick_idx)
				if os_res is Dictionary:
					var os_d: Dictionary = os_res as Dictionary
					if not bool(os_d.get("ok", true)):
						_halt_fleet_to_standby(fl, "official_staple error: %s" % String(os_d.get("error", "")), port_id, tick_idx, day_index)
						continue
					var acc_os: Dictionary = _consume_accounting_events(os_d.get("accounting_events", []), true)
					if not bool(acc_os.get("ok", true)):
						_rollback_tick_clock(prev_tick)
						return acc_os
				if fl.voyage != null:
					departed_ids.append(fl.fleet_id)
				if track_time:
					trader_elapsed += Time.get_ticks_usec() - t_os
			elif owner_type_str == trader_type and _trader_ai_handler != null:
				var dwell_until: int = get_fleet_dwell_until_tick(fl.fleet_id)
				if dwell_until > 0:
					if tick_idx < dwell_until:
						var has_overdue_cargo: bool = false
						if (_trader_ai_handler as Object).has_method("config"):
							var t_cfg: Dictionary = (_trader_ai_handler as Object).call("config") as Dictionary
							var max_hops_d: int = int(t_cfg.get("max_cargo_hops", 0))
							var max_hold_d: int = int(t_cfg.get("max_cargo_hold_ticks", 0))
							if max_hops_d > 0 or max_hold_d > 0:
								for gid_ov in fl.cargo_hold.list_active_goods():
									var age_ov: Variant = fl.cargo_hold.lot_age_of(gid_ov)
									if age_ov == null:
										continue
									var age_p: PackedInt64Array = age_ov
									if (max_hops_d > 0 and int(age_p[CargoHold.AGE_HOPS]) >= max_hops_d) or (max_hold_d > 0 and (tick_idx - int(age_p[CargoHold.AGE_FIRST_TICK])) >= max_hold_d):
										has_overdue_cargo = true
										break
						if not has_overdue_cargo:
							continue
					set_fleet_dwell_until_tick(fl.fleet_id, 0)
				var t_tr: int = Time.get_ticks_usec() if track_time else 0
				var tr_res: Variant = (_trader_ai_handler as Object).call(
					"handle_docked_trader_fleet", _world_ctx, fl, port_id, tick_idx
				)
				if tr_res is Dictionary:
					var trd: Dictionary = tr_res
					if not bool(trd.get("ok", true)):
						_halt_fleet_to_standby(fl, "trader_ai error: %s" % String(trd.get("error", "")), port_id, tick_idx, day_index)
						continue
					var acc_tr: Dictionary = _consume_accounting_events(trd.get("accounting_events", []), true)
					if not acc_tr.get("ok", false):
						_rollback_tick_clock(prev_tick)
						return acc_tr
					var sb_delta: Variant = trd.get("shipbuilding_consumed_delta", null)
					if sb_delta is Dictionary and not (sb_delta as Dictionary).is_empty():
						for gid_v in (sb_delta as Dictionary):
							var q_sb: int = int((sb_delta as Dictionary)[gid_v])
							if q_sb > 0:
								city_sim.record_shipbuilding_consumed(String(gid_v), q_sb)
				if fl.voyage != null:
					departed_ids.append(fl.fleet_id)
				if track_time:
					trader_elapsed += Time.get_ticks_usec() - t_tr

	if track_time:
		var port_total: int = Time.get_ticks_usec() - t_port_start
		var port_acct: int = maxi(0, _acct_usec_now() - acct_before_port)
		if player_elapsed > 0:
			_add_phase_usec("tick_port_player_auto", player_elapsed)
		if trader_elapsed > 0:
			_add_phase_usec("tick_port_trader_ai", trader_elapsed)
		_add_phase_usec(
			"tick_port_scan_overhead",
			maxi(0, port_total - player_elapsed - hull_player_elapsed - trader_elapsed - port_acct)
		)

	# Step 2b：預約自動啟航執行（同時涵蓋城市港與海上要衝駐泊船隊）
	_execute_queued_departures(tick_idx, departed_ids)

	# Step 3：當日最後一個 tick 觸發全城同步日結算
	var daily_settlement: Variant = null
	if tick_in_day == ticks_per_day:
		var day_res: Dictionary = _run_world_daily_settlement(day_index)
		if not day_res.get("ok", false):
			_rollback_tick_clock(prev_tick)
			return day_res
		daily_settlement = day_res

	return {
		"ok": true,
		"tick_index": tick_idx,
		"day_index": day_index,
		"tick_in_day": tick_in_day,
		"arrived_fleet_ids": PackedStringArray(arrived_ids),
		"auto_route_records": auto_records,
		"departed_fleet_ids": PackedStringArray(departed_ids),
		"daily_settlement": daily_settlement,
	}


func advance_day() -> Dictionary:
	var tick_reports: Array = []
	var settlement: Variant = null
	while settlement == null:
		var tick_rep: Dictionary = advance_tick()
		if not tick_rep.get("ok", false):
			return tick_rep
		tick_reports.append(tick_rep)
		settlement = tick_rep.get("daily_settlement", null)
	var st_dict: Dictionary = settlement
	return {
		"ok": true,
		"day_index": int(st_dict["day_index"]),
		"tick_reports": tick_reports,
		"settlement": st_dict,
	}


func export_save_state() -> Dictionary:
	var cities_out: Dictionary = {}
	for cid_s in _city_ids:
		var sim: SingleCitySimulation = _cities[cid_s]
		cities_out[cid_s] = sim.export_save_state()
	var routes_out: Dictionary = {}
	for fid_v in _auto_routes:
		routes_out[String(fid_v)] = (_auto_routes[fid_v] as AutoRoute.RouteController).export_save_state()
	var grids_out: Dictionary = {}
	for cid_s in _city_ids:
		if _city_grids.has(cid_s):
			grids_out[cid_s] = (_city_grids[cid_s] as CityGrid.PortCityGridState).export_state()
	return {
		"current_tick": _current_tick,
		"current_day": _current_day,
		"day_start_goods": _day_start_goods.duplicate(true),
		"ledger": _ledger.export_save_state(),
		"cities": cities_out,
		"fleet_registry": _fleet_registry.export_save_state(),
		"auto_routes": routes_out,
		"hull_repair": _hull_repair_manager.export_save_state() if _hull_repair_manager != null else null,
		"harbor_lighterage": _harbor_lighterage_manager.export_save_state() if _harbor_lighterage_manager != null else null,
		"shipbuilding": _shipbuilding_manager.export_save_state() if _shipbuilding_manager != null else null,
		"port_projects": _port_project_manager.export_save_state() if _port_project_manager != null else null,
		"municipal_governance": _municipal_governance.export_save_state() if _municipal_governance != null else null,
		"maritime_network": _maritime_network.export_save_state() if _maritime_network != null else null,
		"polity_governance": _polity_governance.export_save_state() if _polity_governance != null else null,
		"official_procurement": _official_procurement_engine.export_save_state() if _official_procurement_engine != null else null,
		"tavern": _tavern_manager.export_save_state() if _tavern_manager != null else null,
		"naval_combat": _naval_combat.export_save_state() if _naval_combat != null else null,
		"pirate_director": _pirate_director.export_save_state() if _pirate_director != null else null,
		"city_expansion": (_city_expansion_handler as Object).call("export_save_state") if _city_expansion_handler != null else null,
		"broker_intel": (_intel_sync_hook as Object).call("export_save_state") if _intel_sync_hook != null else null,
		"broker_macro_stats": _broker_macro_stats.export_save_state() if _broker_macro_stats != null else null,
		"trader_ai": (_trader_ai_handler as Object).call("export_save_state", _current_tick) if _trader_ai_handler != null else null,
		"accounting": _accounting_engine.export_save_state() if _accounting_engine != null else null,
		"city_grids": grids_out,
		"official_staple_service": (_official_staple_service as Object).call("to_save_dict") if _official_staple_service != null else null,
		"rival_fleet_evolver": (_rival_fleet_evolver as Object).call("to_save_dict") if _rival_fleet_evolver != null else null,
		"rival_tycoon_director": (_rival_tycoon_director as Object).call("to_save_dict") if _rival_tycoon_director != null else null,
		"warehouse_keeper": (_warehouse_keeper as Object).call("to_save_dict") if _warehouse_keeper != null else null,
		"market_share": (_market_share_engine as Object).call("export_save_state") if _market_share_engine != null else null,
		"trader_display_names": _trader_display_names.duplicate(),
		"trader_actor_tiers": _trader_actor_tiers.duplicate(),
		"world_seed": _world_seed,
		"fleet_dwell_until_tick": _export_non_zero_dwell_map(),
		"emergency_relief_state": _emergency_relief_state.duplicate(true),
	}


func restore_save_state(st: Dictionary, ship_type_specs: Dictionary, price_model: Object) -> Dictionary:
	var led_res: Dictionary = _ledger.restore_save_state(st["ledger"] as Dictionary)
	if not bool(led_res.get("ok", false)):
		return led_res

	var cities_in: Dictionary = st["cities"]
	if cities_in.size() != _city_ids.size():
		return {"ok": false, "error": "城市數量與世界資料不符"}
	for cid_s in _city_ids:
		if not cities_in.has(cid_s):
			return {"ok": false, "error": "存檔缺少城市 %s" % cid_s}
		var sim: SingleCitySimulation = _cities[cid_s]
		var c_res: Dictionary = sim.restore_save_state(cities_in[cid_s] as Dictionary)
		if not bool(c_res.get("ok", false)):
			return c_res

	var fl_res: Dictionary = _fleet_registry.restore_save_state(st["fleet_registry"] as Dictionary, ship_type_specs, Callable(Fleet, "make_ship"))
	if not bool(fl_res.get("ok", false)):
		return fl_res

	_auto_routes.clear()
	var routes_in: Dictionary = st.get("auto_routes", {})
	for fid_v in routes_in:
		_auto_routes[String(fid_v)] = AutoRoute.RouteController.restore_save_state(routes_in[fid_v] as Dictionary)

	if _hull_repair_manager != null and st.get("hull_repair", null) != null:
		var hr_res: Dictionary = _hull_repair_manager.restore_save_state(st["hull_repair"] as Dictionary)
		if not bool(hr_res.get("ok", false)):
			return hr_res
	if _harbor_lighterage_manager != null and st.get("harbor_lighterage", null) != null:
		var hl_res: Dictionary = _harbor_lighterage_manager.restore_save_state(st["harbor_lighterage"] as Dictionary)
		if not bool(hl_res.get("ok", false)):
			return hl_res
		for cid_s in _city_ids:
			_harbor_depths[cid_s] = _harbor_lighterage_manager.harbor_depth_of(cid_s)
	if _shipbuilding_manager != null and st.get("shipbuilding", null) != null:
		var sb_res: Dictionary = _shipbuilding_manager.restore_save_state(st["shipbuilding"] as Dictionary)
		if not bool(sb_res.get("ok", false)):
			return sb_res
	if _port_project_manager != null:
		var pp_res: Dictionary = _port_project_manager.restore_save_state(st.get("port_projects", null))
		if not bool(pp_res.get("ok", false)):
			return pp_res
	if _municipal_governance != null:
		var mg_res: Dictionary = _municipal_governance.restore_save_state(st.get("municipal_governance", null))
		if not bool(mg_res.get("ok", false)):
			return mg_res
	if _maritime_network != null and st.get("maritime_network", null) != null:
		var mn_res: Dictionary = _maritime_network.restore_save_state(st["maritime_network"])
		if not bool(mn_res.get("ok", false)):
			return mn_res
	if _polity_governance != null and st.get("polity_governance", null) != null:
		var pg_res: Dictionary = _polity_governance.restore_save_state(st["polity_governance"])
		if not bool(pg_res.get("ok", false)):
			return pg_res
	if _official_procurement_engine != null and st.get("official_procurement", null) != null:
		var op_res: Dictionary = _official_procurement_engine.restore_save_state(st["official_procurement"])
		if not bool(op_res.get("ok", false)):
			return op_res
	if _tavern_manager != null and st.get("tavern", null) != null:
		var tv_res: Dictionary = _tavern_manager.restore_save_state(st["tavern"])
		if not bool(tv_res.get("ok", false)):
			return tv_res
	if _naval_combat != null and st.get("naval_combat", null) != null:
		var nc_res: Dictionary = _naval_combat.restore_save_state(st["naval_combat"])
		if not bool(nc_res.get("ok", false)):
			return nc_res
	if _pirate_director != null and st.get("pirate_director", null) != null:
		var pd_res: Dictionary = _pirate_director.restore_save_state(st["pirate_director"])
		if not bool(pd_res.get("ok", false)):
			return pd_res
	if _city_expansion_handler != null and st.get("city_expansion", null) != null:
		var ce_res: Dictionary = (_city_expansion_handler as Object).call("restore_save_state", st["city_expansion"] as Dictionary)
		if not bool(ce_res.get("ok", false)):
			return ce_res
	if _intel_sync_hook != null and st.get("broker_intel", null) != null:
		var bi_res: Dictionary = (_intel_sync_hook as Object).call("restore_save_state", st["broker_intel"] as Dictionary, price_model)
		if not bool(bi_res.get("ok", false)):
			return bi_res
	if _broker_macro_stats != null:
		var bms_res: Dictionary = _broker_macro_stats.restore_save_state(st.get("broker_macro_stats", null))
		if not bool(bms_res.get("ok", false)):
			return bms_res
	if _trader_ai_handler != null and st.get("trader_ai", null) != null:
		var ta_res: Dictionary = (_trader_ai_handler as Object).call("restore_save_state", st["trader_ai"] as Dictionary)
		if not bool(ta_res.get("ok", false)):
			return ta_res
	if _accounting_engine != null and st.get("accounting", null) != null:
		var acc_res: Dictionary = _accounting_engine.restore_save_state(st["accounting"] as Dictionary)
		if not bool(acc_res.get("ok", false)):
			return acc_res
	if _official_staple_service != null:
		if st.get("official_staple_service", null) is Dictionary:
			(_official_staple_service as Object).call("restore_save_dict", st["official_staple_service"] as Dictionary)
		_official_staple_trader_ids_map.clear()
		for tid_v in (_official_staple_service as Object).call("official_trader_ids"):
			_official_staple_trader_ids_map[String(tid_v)] = true
		if _world_ctx is Dictionary and not _world_ctx.is_empty():
			_world_ctx["official_staple_trader_ids_map"] = _official_staple_trader_ids_map
	if _rival_fleet_evolver != null and st.get("rival_fleet_evolver", null) is Dictionary:
		(_rival_fleet_evolver as Object).call("restore_save_dict", st["rival_fleet_evolver"] as Dictionary)
	if _rival_tycoon_director != null and st.get("rival_tycoon_director", null) is Dictionary:
		(_rival_tycoon_director as Object).call("restore_save_dict", st["rival_tycoon_director"] as Dictionary)
	if _warehouse_keeper != null and st.get("warehouse_keeper", null) is Dictionary:
		(_warehouse_keeper as Object).call("restore_save_dict", st["warehouse_keeper"] as Dictionary)
	if _market_share_engine != null and (_market_share_engine is Object) and (_market_share_engine as Object).has_method("restore_save_state"):
		var ms_in: Variant = st.get("market_share", null)
		(_market_share_engine as Object).call("restore_save_state", ms_in if (ms_in is Dictionary) else {})
	_sync_warehouses_cache()
	if st.get("trader_display_names", null) is Dictionary:
		_trader_display_names = (st["trader_display_names"] as Dictionary).duplicate()
	if st.get("trader_actor_tiers", null) is Dictionary:
		_trader_actor_tiers = (st["trader_actor_tiers"] as Dictionary).duplicate()
	if st.has("world_seed"):
		_world_seed = int(st["world_seed"])
	_fleet_dwell_until_tick.clear()
	var dwell_in_v: Variant = st.get("fleet_dwell_until_tick", null)
	if dwell_in_v is Dictionary:
		for fid_v in (dwell_in_v as Dictionary):
			var until_v: int = int((dwell_in_v as Dictionary)[fid_v])
			if until_v > 0:
				_fleet_dwell_until_tick[String(fid_v)] = until_v

	_city_grids.clear()
	_ensure_city_grid_catalog_loaded()
	if _city_grid_catalog != null:
		var grids_in_v: Variant = st.get("city_grids", null)
		if grids_in_v is Dictionary and not (grids_in_v as Dictionary).is_empty():
			var grids_in: Dictionary = grids_in_v
			for cid_s in _city_ids:
				if grids_in.has(cid_s):
					_city_grids[cid_s] = CityGrid.PortCityGridState.restore_state(
						grids_in[cid_s] as Dictionary, _city_grid_catalog, _city_grid_rules
					)
				else:
					var ents: Dictionary = _collect_city_grid_entities(cid_s)
					_city_grids[cid_s] = CityGrid.PortCityGridState.rebuild_from_city_entities(
						cid_s, _city_grid_catalog, ents["housing"] as Array, ents["workshops"] as Array,
						ents["player_warehouses"] as Array, ents["active_sites"] as Array, -1, _city_grid_rules
					)
				_sync_city_grid_civic_assets(cid_s)
		else:
			# G13~G16 舊存檔無痛遷移：依現有住宅／工坊／商棧／工地確定性補建實體棋盤座標
			ensure_city_grids_initialized()

	_current_tick = int(st["current_tick"])
	_current_day = int(st["current_day"])
	_day_start_goods = (st["day_start_goods"] as Dictionary).duplicate(true)

	if _shipbuilding_manager != null:
		var sb_cb: Callable = Callable(self, "_on_shipbuilding_buy_order_delivery")
		for cid_s in _city_ids:
			(_cities[cid_s] as SingleCitySimulation).set_shipbuilding_delivery_callback(sb_cb)
	if _port_project_manager != null:
		var pp_cb: Callable = Callable(self, "_on_port_project_buy_order_delivery")
		for cid_s in _city_ids:
			(_cities[cid_s] as SingleCitySimulation).set_port_project_delivery_callback(pp_cb)
	if _polity_governance != null:
		for cid_s in _city_ids:
			(_cities[cid_s] as SingleCitySimulation).set_polity_governance(_polity_governance)
	if _official_procurement_engine != null:
		for cid_s in _city_ids:
			(_cities[cid_s] as SingleCitySimulation).set_official_procurement_engine(_official_procurement_engine)

	_init_reusable_world_ctx()
	_sync_world_ctx_clock()
	_sync_chokepoint_docked_buckets()
	var er_in_v: Variant = st.get("emergency_relief_state", null)
	if er_in_v is Dictionary:
		var er_in: Dictionary = er_in_v as Dictionary
		var pg_out: Dictionary = {}
		var pg_raw_v: Variant = er_in.get("permit_grants_by_circle", {})
		if pg_raw_v is Dictionary:
			for k_v in (pg_raw_v as Dictionary):
				pg_out[String(k_v)] = maxi(0, int((pg_raw_v as Dictionary)[k_v]))
		var lp_out: Dictionary = {}
		var lp_raw_v: Variant = er_in.get("last_permit_grant_day_by_circle", {})
		if lp_raw_v is Dictionary:
			for k_v in (lp_raw_v as Dictionary):
				lp_out[String(k_v)] = int((lp_raw_v as Dictionary)[k_v])
		_emergency_relief_state = {
			"grants_used": maxi(0, int(er_in.get("grants_used", 0))),
			"last_grant_day": int(er_in.get("last_grant_day", -1)),
			"total_relief_paid_raw": maxi(0, int(er_in.get("total_relief_paid_raw", 0))),
			"permit_grants_by_circle": pg_out,
			"last_permit_grant_day_by_circle": lp_out,
		}
	else:
		_emergency_relief_state = {
			"grants_used": 0,
			"last_grant_day": -1,
			"total_relief_paid_raw": 0,
			"permit_grants_by_circle": {},
			"last_permit_grant_day_by_circle": {},
		}
	_phase_timings_usec = null
	return {"ok": true}


## 開發者測試用合規股東注資通道（MARS_POOL -> PLAYER 對稱期初與餘額調整，不改會計收支損益，維持五大紅線 0 誤差）。
func execute_dev_grant_player_silver(player_account_ref: Variant, taels: int = 1000000) -> Dictionary:
	const MAX_I64: int = 9223372036854775807
	Int128Math.clear_error()
	if _ledger == null:
		return _fail_res(ERR_RUNTIME)
	if taels <= 0:
		return {"ok": false, "error": ERR_VALUE, "message": "注資銀兩必須大於 0"}
	var acct: Array = _normalize_acct_ref(player_account_ref)
	if acct.size() != ACCT_PAIR_SIZE or String(acct[ACCT_TYPE_POS]) != Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]:
		return {"ok": false, "error": ERR_PERMISSION, "message": "僅限對玩家帳戶執行測試注資"}
	var p_idx: int = _ledger.find_account(Ledger.AccountType.PLAYER, String(acct[ACCT_ENTITY_POS]))
	if p_idx < 0:
		return {"ok": false, "error": ERR_KEY, "message": "找不到玩家資金帳戶"}

	var m_scale: int = maxi(1, int(_config.get("money_scale", 10000)))
	if taels > MAX_I64 / m_scale:
		return {"ok": false, "error": ERR_VALUE, "message": "注資金額超出整數上限"}
	var amount_raw: int = taels * m_scale

	var inj: Dictionary = _ledger.inject_shareholder_capital(p_idx, amount_raw)
	if not bool(inj.get("ok", false)):
		return inj

	var money_cons: Dictionary = _ledger.verify_conservation(Ledger.NO_VALUE, true)
	if money_cons.is_empty():
		return _fail_from_state()
	var money_err_raw: int = int(money_cons.get("imbalance_raw", -1))

	var cash_diff_raw: int = 0
	var fleet_diff_raw: int = 0
	var lord_diff_raw: int = 0
	if _accounting_engine != null:
		var acc_ctx: Dictionary = to_accounting_ctx()
		var cash_recon: Dictionary = _accounting_engine.verify_cash_reconciliation(acc_ctx)
		var fleet_recon: Dictionary = _accounting_engine.verify_fleet_to_owner_reconciliation(acc_ctx)
		var lord_recon: Dictionary = _accounting_engine.verify_city_lord_division_reconciliation(acc_ctx)
		if cash_recon.is_empty() or fleet_recon.is_empty() or lord_recon.is_empty():
			return _fail_from_state()
		cash_diff_raw = int(cash_recon.get("max_abs_diff_raw", -1))
		fleet_diff_raw = int(fleet_recon.get("max_abs_diff_raw", -1))
		lord_diff_raw = int(lord_recon.get("max_abs_diff_raw", -1))

	var redlines: Dictionary = {
		"money_err_raw": money_err_raw,
		"cash_max_diff_raw": cash_diff_raw,
		"fleet_max_diff_raw": fleet_diff_raw,
		"lord_div_max_diff_raw": lord_diff_raw,
	}
	if money_err_raw != 0 or cash_diff_raw != 0 or fleet_diff_raw != 0 or lord_diff_raw != 0:
		return {"ok": false, "error": ERR_CONSERVATION, "message": "注資後守恆與會計對帳未全為 0", "redlines": redlines}

	return {
		"ok": true,
		"taels": taels,
		"amount_raw": amount_raw,
		"new_balance_raw": int(inj.get("new_balance_raw", 0)),
		"new_initial_raw": int(inj.get("new_initial_raw", 0)),
		"redlines": redlines,
	}


func property_acquisition_config() -> Dictionary:
	return _property_acquisition_config


func set_property_acquisition_config(cfg: Dictionary) -> void:
	_property_acquisition_config = cfg.duplicate(true)


func _resolve_property_acq_materials(kind: String, sim: SingleCitySimulation, target_id: String) -> Dictionary:
	var cat: Dictionary = _player_build_catalog
	var base_prices: Dictionary = {}
	if cat.get("base_prices", null) is Dictionary and not (cat["base_prices"] as Dictionary).is_empty():
		base_prices = cat["base_prices"] as Dictionary
	else:
		var pm = sim.market().price_model
		var profs: Variant = pm.get("_profiles")
		if profs is Dictionary:
			for gid_v in (profs as Dictionary):
				var gid_s: String = String(gid_v)
				base_prices[gid_s] = pm.base_price_of(gid_s)
	if kind == "housing":
		var h_mats: Dictionary = (cat.get("housing_required_materials_raw", {}) as Dictionary) if cat.get("housing_required_materials_raw", null) is Dictionary else {}
		var h_ratio: Array = _to_big_frac(cat.get("housing_cash_cost_ratio", BigFrac.zero()))
		if h_ratio.is_empty():
			h_ratio = BigFrac.zero()
		return {"materials": h_mats, "base_prices": base_prices, "cash_cost_ratio": h_ratio}
	var tier: int = 1
	for ws_v in sim.workshops():
		var ws = ws_v
		if String(ws.workshop_id) == target_id:
			tier = int(ws.tier)
			break
	var ws_mats: Dictionary = {}
	var t_map_v: Variant = cat.get("workshop_required_materials_by_tier_raw", null)
	if t_map_v is Dictionary:
		var t_map: Dictionary = t_map_v as Dictionary
		if t_map.has(tier):
			ws_mats = t_map[tier] as Dictionary
		elif t_map.has(str(tier)):
			ws_mats = t_map[str(tier)] as Dictionary
		elif t_map.has(1):
			ws_mats = t_map[1] as Dictionary
	var ws_ratio_v: Variant = null
	var ws_ratio_map_v: Variant = cat.get("workshop_cash_cost_ratio_by_tier", null)
	if ws_ratio_map_v is Dictionary:
		var ws_ratio_map: Dictionary = ws_ratio_map_v as Dictionary
		if ws_ratio_map.has(tier):
			ws_ratio_v = ws_ratio_map[tier]
		elif ws_ratio_map.has(str(tier)):
			ws_ratio_v = ws_ratio_map[str(tier)]
	if ws_ratio_v == null:
		ws_ratio_v = cat.get("workshop_cash_cost_ratio", BigFrac.zero())
	var ws_ratio: Array = _to_big_frac(ws_ratio_v)
	if ws_ratio.is_empty():
		ws_ratio = BigFrac.zero()
	return {"materials": ws_mats, "base_prices": base_prices, "cash_cost_ratio": ws_ratio}


func _apply_world_acq_standing_gate(q: Dictionary, buyer_ref: Array, city_id: String) -> Dictionary:
	if not bool(q.get("can_acquire", false)):
		return q
	if _polity_governance != null and _polity_governance.enabled():
		var bt: String = String(buyer_ref[0])
		if bt == "player" or bt == "trader":
			var pg_cfg: Dictionary = _polity_governance.config()
			var req_tier: int = int(pg_cfg.get("min_tier_for_property", 2))
			var cur_tier: int = _polity_governance.standing_tier_for_city(buyer_ref, city_id)
			if cur_tier < req_tier:
				q["can_acquire"] = false
				q["reject_reason"] = PropertyAcquisition.REJECT_STANDING_TIER_TOO_LOW
	return q


func quote_workshop_acquisition(buyer_account: Variant, city_id: String, workshop_id: String) -> Dictionary:
	var buyer_ref: Array = _normalize_acct_ref(buyer_account)
	if not _cities.has(city_id):
		return {"ok": false, "can_acquire": false, "reject_reason": PropertyAcquisition.REJECT_TARGET_NOT_FOUND}
	var sim: SingleCitySimulation = _cities[city_id]
	var mp: Dictionary = _resolve_property_acq_materials("workshop", sim, workshop_id)
	var cfg: Dictionary = _property_acquisition_config if not _property_acquisition_config.is_empty() else PropertyAcquisition.make_default_config()
	var def_zone: String = String(cfg.get("default_workshop_zone_ring", PropertyAcquisition.DEFAULT_WORKSHOP_ZONE_RING))
	var g: Variant = city_grid_of(city_id)
	var zone_ring: String = g.zone_ring_of_building(workshop_id, def_zone) if g != null else def_zone
	var gov_acct: Variant = _polity_governance.governor_of_city(city_id) if (_polity_governance != null and _polity_governance.enabled()) else null
	var q: Dictionary = PropertyAcquisition.quote_workshop_acquisition({
		"city": sim,
		"workshop_id": workshop_id,
		"buyer_account": buyer_ref,
		"materials": mp["materials"],
		"base_prices": mp["base_prices"],
		"cash_cost_ratio": mp["cash_cost_ratio"],
		"config": cfg,
		"zone_ring": zone_ring,
		"current_day": _current_day,
		"governor_account": gov_acct,
	})
	return _apply_world_acq_standing_gate(q, buyer_ref, city_id)


func execute_workshop_acquisition(buyer_account: Variant, city_id: String, workshop_id: String) -> Dictionary:
	var buyer_ref: Array = _normalize_acct_ref(buyer_account)
	var gate_q: Dictionary = quote_workshop_acquisition(buyer_ref, city_id, workshop_id)
	if not bool(gate_q.get("can_acquire", false)):
		return {"ok": false, "error": String(gate_q.get("reject_reason", "")), "quote": gate_q}
	var sim: SingleCitySimulation = _cities[city_id]
	var prev_owner_type: String = ""
	var prev_owner_id: String = ""
	var lost_inputs: Dictionary = {}
	var lost_output: String = ""
	for ws_v in sim.workshops():
		var ws = ws_v
		if String(ws.workshop_id) == workshop_id:
			if ws.owner_account.size() >= 2:
				prev_owner_type = String(ws.owner_account[0])
				prev_owner_id = String(ws.owner_account[1])
			lost_output = String(ws.output_good_id)
			for id_v in ws.full_input_demands:
				var ip: Array = id_v
				lost_inputs[String(ip[0])] = true
			break
	var mp: Dictionary = _resolve_property_acq_materials("workshop", sim, workshop_id)
	var cfg: Dictionary = _property_acquisition_config if not _property_acquisition_config.is_empty() else PropertyAcquisition.make_default_config()
	var def_zone: String = String(cfg.get("default_workshop_zone_ring", PropertyAcquisition.DEFAULT_WORKSHOP_ZONE_RING))
	var g: Variant = city_grid_of(city_id)
	var zone_ring: String = g.zone_ring_of_building(workshop_id, def_zone) if g != null else def_zone
	var gov_acct: Variant = _polity_governance.governor_of_city(city_id) if (_polity_governance != null and _polity_governance.enabled()) else null
	var res: Dictionary = PropertyAcquisition.execute_workshop_acquisition({
		"city": sim,
		"workshop_id": workshop_id,
		"buyer_account": buyer_ref,
		"materials": mp["materials"],
		"base_prices": mp["base_prices"],
		"cash_cost_ratio": mp["cash_cost_ratio"],
		"config": cfg,
		"accounting_engine": _accounting_engine,
		"zone_ring": zone_ring,
		"current_day": _current_day,
		"governor_account": gov_acct,
	})
	if bool(res.get("ok", false)):
		if g != null:
			g.set_building_owner(workshop_id, String(buyer_ref[1]))
		if _audit_capture_enabled and res.has("accounting_events"):
			record_audit_accounting_events(res["accounting_events"] as Array)
		var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
		if prev_owner_type == trader_type and not prev_owner_id.is_empty():
			_cleanup_orphaned_trader_routes_after_workshop_loss(prev_owner_id, city_id, lost_inputs, lost_output)
	return res


func _cleanup_orphaned_trader_routes_after_workshop_loss(
		prev_owner_id: String,
		city_id: String,
		lost_inputs: Dictionary,
		lost_output: String) -> int:
	if _rival_tycoon_director != null:
		return int((_rival_tycoon_director as Object).call(
			"on_workshop_ownership_lost", self, prev_owner_id, city_id, lost_inputs, lost_output
		))
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var sim: SingleCitySimulation = _cities[city_id]
	var remaining_inputs: Dictionary = {}
	var remaining_outputs: Dictionary = {}
	for ws_v in sim.workshops():
		var ws = ws_v
		var wo: Array = ws.owner_account
		if wo.size() >= 2 and String(wo[0]) == trader_type and String(wo[1]) == prev_owner_id:
			remaining_outputs[String(ws.output_good_id)] = true
			for id_v in ws.full_input_demands:
				var ip: Array = id_v
				remaining_inputs[String(ip[0])] = true
	var detached: int = 0
	var fleets: Array = _fleet_registry.list_fleets()
	for fl_v in fleets:
		var fl: Fleet.FleetInstance = fl_v
		if String(fl.owner_account_ref[ACCT_TYPE_POS]) != trader_type or String(fl.owner_account_ref[ACCT_ENTITY_POS]) != prev_owner_id:
			continue
		if not has_active_auto_route(fl):
			continue
		var ctrl: AutoRoute.RouteController = _auto_routes.get(fl.fleet_id, null) as AutoRoute.RouteController
		if ctrl == null:
			continue
		var is_orphan: bool = false
		for stop_v in ctrl.stops():
			var stop: Dictionary = stop_v as Dictionary
			if String(stop.get("port_id", "")) != city_id:
				continue
			for act_v in (stop.get("actions", []) as Array):
				var act: Dictionary = act_v as Dictionary
				var at: String = String(act.get("action_type", ""))
				var gid: String = String(act.get("good_id", ""))
				if at == AutoRoute.ACTION_UNLOAD_TO_WAREHOUSE and lost_inputs.has(gid) and (not remaining_inputs.has(gid)):
					is_orphan = true
					break
				if at == AutoRoute.ACTION_LOAD_FROM_WAREHOUSE and gid == lost_output and (not remaining_outputs.has(gid)):
					is_orphan = true
					break
			if is_orphan:
				break
		if is_orphan:
			clear_merchant_auto_route(fl.fleet_id)
			detached += 1
	return detached


func quote_housing_acquisition(buyer_account: Variant, city_id: String, building_id: String) -> Dictionary:
	var buyer_ref: Array = _normalize_acct_ref(buyer_account)
	if not _cities.has(city_id):
		return {"ok": false, "can_acquire": false, "reject_reason": PropertyAcquisition.REJECT_TARGET_NOT_FOUND}
	var sim: SingleCitySimulation = _cities[city_id]
	var mp: Dictionary = _resolve_property_acq_materials("housing", sim, building_id)
	var cfg: Dictionary = _property_acquisition_config if not _property_acquisition_config.is_empty() else PropertyAcquisition.make_default_config()
	var gov_acct: Variant = _polity_governance.governor_of_city(city_id) if (_polity_governance != null and _polity_governance.enabled()) else null
	var q: Dictionary = PropertyAcquisition.quote_housing_acquisition({
		"city": sim,
		"building_id": building_id,
		"buyer_account": buyer_ref,
		"materials": mp["materials"],
		"base_prices": mp["base_prices"],
		"cash_cost_ratio": mp["cash_cost_ratio"],
		"config": cfg,
		"current_day": _current_day,
		"governor_account": gov_acct,
	})
	return _apply_world_acq_standing_gate(q, buyer_ref, city_id)


func execute_housing_acquisition(buyer_account: Variant, city_id: String, building_id: String) -> Dictionary:
	var buyer_ref: Array = _normalize_acct_ref(buyer_account)
	var gate_q: Dictionary = quote_housing_acquisition(buyer_ref, city_id, building_id)
	if not bool(gate_q.get("can_acquire", false)):
		return {"ok": false, "error": String(gate_q.get("reject_reason", "")), "quote": gate_q}
	var sim: SingleCitySimulation = _cities[city_id]
	var mp: Dictionary = _resolve_property_acq_materials("housing", sim, building_id)
	var cfg: Dictionary = _property_acquisition_config if not _property_acquisition_config.is_empty() else PropertyAcquisition.make_default_config()
	var gov_acct: Variant = _polity_governance.governor_of_city(city_id) if (_polity_governance != null and _polity_governance.enabled()) else null
	var res: Dictionary = PropertyAcquisition.execute_housing_acquisition({
		"city": sim,
		"building_id": building_id,
		"buyer_account": buyer_ref,
		"materials": mp["materials"],
		"base_prices": mp["base_prices"],
		"cash_cost_ratio": mp["cash_cost_ratio"],
		"config": cfg,
		"accounting_engine": _accounting_engine,
		"current_day": _current_day,
		"governor_account": gov_acct,
	})
	if bool(res.get("ok", false)):
		var g: Variant = city_grid_of(city_id)
		if g != null:
			g.set_building_owner(building_id, String(buyer_ref[1]))
		if _audit_capture_enabled and res.has("accounting_events"):
			record_audit_accounting_events(res["accounting_events"] as Array)
	return res


func _workshop_rebuild_rules() -> Dictionary:
	var enabled: bool = true
	var mult_bf: Array = BigFrac.from_int(1)
	if _city_expansion_handler != null and (_city_expansion_handler is Object):
		var ce_obj: Object = _city_expansion_handler as Object
		var cfg_v: Variant = ce_obj.get("_config")
		if cfg_v is Dictionary:
			var cfg: Dictionary = cfg_v as Dictionary
			if cfg.has("workshop_rebuild_enabled"):
				enabled = bool(cfg["workshop_rebuild_enabled"])
			if cfg.has("workshop_rebuild_cash_cost_multiplier"):
				var mb: Array = _to_big_frac(cfg["workshop_rebuild_cash_cost_multiplier"])
				if not mb.is_empty():
					mult_bf = mb
	return {"enabled": enabled, "cash_cost_multiplier": mult_bf}


func quote_workshop_rebuild(
		owner_account: Variant,
		city_id: String,
		old_workshop_id: String,
		target_good_id: String) -> Dictionary:
	var rules: Dictionary = _workshop_rebuild_rules()
	if not bool(rules["enabled"]):
		return {"ok": false, "can_rebuild": false, "error": "rebuild_disabled"}
	if not _cities.has(city_id):
		return {"ok": false, "can_rebuild": false, "error": "unknown_city"}
	var owner_ref: Array = _normalize_acct_ref(owner_account)
	if owner_ref.size() < 2:
		return {"ok": false, "can_rebuild": false, "error": "invalid_owner_type"}
	var owner_type_s: String = String(owner_ref[0])
	var owner_id_s: String = String(owner_ref[1])
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	if owner_type_s != player_type and owner_type_s != trader_type:
		return {"ok": false, "can_rebuild": false, "error": "invalid_owner_type"}
	var sim: SingleCitySimulation = _cities[city_id]
	var old_ws: Variant = null
	for ws_v in sim.workshops():
		if String(ws_v.workshop_id) == old_workshop_id:
			old_ws = ws_v
			break
	if old_ws == null:
		return {"ok": false, "can_rebuild": false, "error": "workshop_not_found"}
	var ws_owner: Array = old_ws.owner_account
	if ws_owner.size() < 2 or String(ws_owner[0]) != owner_type_s or String(ws_owner[1]) != owner_id_s:
		return {"ok": false, "can_rebuild": false, "error": "not_owner"}
	var wh_owner_type: int = Warehouse.OwnerType.PLAYER if owner_type_s == player_type else Warehouse.OwnerType.TRADER
	var wh: Warehouse = get_merchant_warehouse(wh_owner_type, city_id, owner_id_s)
	if wh == null:
		return {"ok": false, "can_rebuild": false, "error": "no_warehouse"}
	if _polity_governance != null and _polity_governance.enabled():
		var pg_cfg: Dictionary = _polity_governance.config()
		var req_tier: int = int(pg_cfg.get("min_tier_for_property", 2))
		if int(_polity_governance.standing_tier_for_city(owner_ref, city_id)) < req_tier:
			return {"ok": false, "can_rebuild": false, "error": "standing_tier_too_low"}
	if target_good_id == String(old_ws.output_good_id):
		return {"ok": false, "can_rebuild": false, "error": "same_output_good"}
	if not sim.specialty_goods().has(target_good_id):
		return {"ok": false, "can_rebuild": false, "error": "not_specialty_good"}
	var recipes: Dictionary = _player_build_catalog.get("recipes_by_output", {}) as Dictionary
	if not recipes.has(target_good_id):
		return {"ok": false, "can_rebuild": false, "error": "recipe_not_found"}
	var bp: Dictionary = recipes[target_good_id] as Dictionary
	var tier_i: int = int(bp["tier"])
	var g: CityGrid.PortCityGridState = city_grid_of(city_id)
	var old_gx: int = -1
	var old_gy: int = -1
	var old_facing: String = ""
	if g != null:
		var gb: Dictionary = g.get_building_by_id(old_workshop_id)
		if not gb.is_empty():
			old_gx = int(gb.get("gx", -1))
			old_gy = int(gb.get("gy", -1))
			old_facing = String(gb.get("facing", ""))
			if old_gx >= 0 and old_gy >= 0:
				var z: String = CityGrid.zone_of_cell(g.template, old_gx, old_gy)
				var policy_s: String = String(g.rules.get("workshop_zone_policy", "outer_only"))
				if not CityGrid.is_workshop_allowed_in_zone("workshop", target_good_id, z, g.wall_stage, policy_s, g.template.light_industry_goods):
					return {"ok": false, "can_rebuild": false, "error": "zone_disallowed"}
	var cash_by_tier: Dictionary = _player_build_catalog.get("workshop_cash_cost_by_tier_raw", {}) as Dictionary
	var base_cash_raw: int = int(cash_by_tier.get(tier_i, cash_by_tier.get(1, 0)))
	var mult_bf: Array = rules["cash_cost_multiplier"] as Array
	var scaled_bf: Array = BigFrac.mul(BigFrac.from_int(base_cash_raw), mult_bf)
	var cash_cost_raw: int = BigFrac.ceil_int(scaled_bf)
	var acct_type_i: int = Ledger.AccountType.PLAYER if owner_type_s == player_type else Ledger.AccountType.TRADER
	var acct_idx: int = _ledger.find_account(acct_type_i, owner_id_s)
	var bal_raw: int = _ledger.balance_of(acct_idx) if acct_idx >= 0 else 0
	var can_rebuild: bool = (acct_idx >= 0) and (bal_raw >= cash_cost_raw)
	var req_by_tier: Dictionary = _player_build_catalog.get("workshop_required_materials_by_tier_raw", {}) as Dictionary
	var req_mats: Dictionary = (req_by_tier.get(tier_i, req_by_tier.get(1, {})) as Dictionary).duplicate(true)
	return {
		"ok": true,
		"can_rebuild": can_rebuild,
		"error": "" if can_rebuild else "insufficient_funds",
		"city_id": city_id,
		"old_workshop_id": old_workshop_id,
		"old_output_good_id": String(old_ws.output_good_id),
		"target_good_id": target_good_id,
		"recipe_id": String(bp["recipe_id"]),
		"tier": tier_i,
		"worker_class": int(bp["worker_class"]),
		"max_workers": int(bp["max_workers"]),
		"full_output_qty_raw": int(bp["full_output_qty_raw"]),
		"full_input_demands": (bp["full_input_demands"] as Array).duplicate(true),
		"required_materials": req_mats,
		"build_days": int(_player_build_catalog.get("workshop_build_days", 1)),
		"cash_cost_raw": cash_cost_raw,
		"balance_raw": bal_raw,
		"fixed_gx": old_gx,
		"fixed_gy": old_gy,
		"fixed_facing": old_facing,
	}


func rebuild_workshop(
		owner_account: Variant,
		city_id: String,
		old_workshop_id: String,
		target_good_id: String) -> Dictionary:
	var q: Dictionary = quote_workshop_rebuild(owner_account, city_id, old_workshop_id, target_good_id)
	if not bool(q.get("ok", false)) or not bool(q.get("can_rebuild", false)):
		return {"ok": false, "error": String(q.get("error", "rebuild_rejected")), "quote": q}
	var owner_ref: Array = _normalize_acct_ref(owner_account)
	var owner_type_s: String = String(owner_ref[0])
	var owner_id_s: String = String(owner_ref[1])
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var wh_owner_type: int = Warehouse.OwnerType.PLAYER if owner_type_s == player_type else Warehouse.OwnerType.TRADER
	var wh: Warehouse = get_merchant_warehouse(wh_owner_type, city_id, owner_id_s)
	if wh == null:
		return {"ok": false, "error": "no_warehouse"}
	var sim: SingleCitySimulation = _cities[city_id]
	var old_gx: int = int(q["fixed_gx"])
	var old_gy: int = int(q["fixed_gy"])
	var old_facing: String = String(q["fixed_facing"])
	var rem_r: Dictionary = sim.remove_workshop(old_workshop_id)
	if not bool(rem_r.get("ok", false)):
		return {"ok": false, "error": "workshop_not_found"}
	var rem_ws: Variant = rem_r.get("workshop", null)
	var lost_inputs: Dictionary = {}
	var lost_output: String = ""
	var released_workers: int = 0
	if rem_ws != null:
		lost_output = String(rem_ws.output_good_id)
		released_workers = int(rem_ws.active_workers)
		for id_v in rem_ws.full_input_demands:
			var ip: Array = id_v
			lost_inputs[String(ip[0])] = true
	var g: CityGrid.PortCityGridState = city_grid_of(city_id)
	if g != null:
		g.remove_building(old_workshop_id)
	var start_res: Dictionary = sim.start_workshop_construction({
		"owner_account": owner_ref,
		"owner_warehouse": wh,
		"worker_class": int(q["worker_class"]),
		"max_workers": int(q["max_workers"]),
		"output_good_id": target_good_id,
		"full_output_qty_raw": int(q["full_output_qty_raw"]),
		"full_input_demands": q["full_input_demands"],
		"required_materials": q["required_materials"],
		"base_prices": _player_build_catalog["base_prices"],
		"total_build_days": int(q["build_days"]),
		"cash_cost_raw": int(q["cash_cost_raw"]),
		"round_index": active_round_index(),
		"recipe_id": String(q["recipe_id"]),
		"tier": int(q["tier"]),
		"fixed_gx": old_gx,
		"fixed_gy": old_gy,
		"fixed_facing": old_facing,
	})
	if not bool(start_res.get("ok", false)):
		return start_res
	_sync_city_summary(city_id)
	var proj: Dictionary = start_res.get("project", {}) as Dictionary
	var pid: String = String(proj.get("project_id", ""))
	var w_spec: Dictionary = proj.get("workshop_spec", {}) as Dictionary if proj.get("workshop_spec", null) is Dictionary else {}
	var new_wid: String = String(w_spec.get("workshop_id", ""))
	if g != null:
		g.place_construction_site(
			pid, "workshop", new_wid, owner_id_s, target_good_id, int(q["tier"]), 1,
			old_gx if (old_gx >= 0 and old_gy >= 0) else -1,
			old_gy if (old_gx >= 0 and old_gy >= 0) else -1,
			2, 2, old_facing
		)
	if owner_type_s == trader_type:
		_cleanup_orphaned_trader_routes_after_workshop_loss(owner_id_s, city_id, lost_inputs, lost_output)
		if _audit_capture_enabled:
			record_audit_event("rebuild_workshop", {
				"account_id": owner_id_s,
				"port_id": city_id,
				"project_id": pid,
				"good_id": target_good_id,
				"cost_raw": int(q["cash_cost_raw"]),
			})
	return {
		"ok": true,
		"project": proj,
		"project_id": pid,
		"old_workshop_id": old_workshop_id,
		"new_workshop_id": new_wid,
		"released_workers": released_workers,
		"fixed_gx": old_gx,
		"fixed_gy": old_gy,
		"fixed_facing": old_facing,
		"cash_cost_raw": int(q["cash_cost_raw"]),
		"quote": q,
	}


static func _parse_emergency_relief_rules(raw_v: Variant) -> Dictionary:
	var src: Dictionary = (raw_v as Dictionary) if raw_v is Dictionary else {}
	var low_if: PackedInt64Array = FixedPoint.parse_decimal(String(src.get("low_cash_threshold_taels", "3000")))
	if low_if.is_empty():
		low_if = IntFrac.from_int(3000)
	var stip_if: PackedInt64Array = FixedPoint.parse_decimal(String(src.get("relief_stipend_taels", "2000")))
	if stip_if.is_empty():
		stip_if = IntFrac.from_int(2000)
	return {
		"enabled": bool(src.get("enabled", true)),
		"low_cash_threshold_taels": low_if,
		"relief_stipend_taels": stip_if,
		"cooldown_days": maxi(0, int(src.get("cooldown_days", 30))),
		"max_grants_per_player": maxi(0, int(src.get("max_grants_per_player", 3))),
		"standing_floor_points": maxi(0, int(src.get("standing_floor_points", 50))),
		"permit_relief_standing_grant_points": maxi(0, int(src.get("permit_relief_standing_grant_points", 15))),
		"permit_relief_cooldown_days": maxi(0, int(src.get("permit_relief_cooldown_days", 30))),
		"max_permit_grants_per_circle": maxi(0, int(src.get("max_permit_grants_per_circle", 3))),
	}


static func _taels_frac_to_raw(frac_if: PackedInt64Array, money_scale: int) -> int:
	if frac_if.is_empty() or money_scale <= 0:
		return 0
	var num_bi: PackedInt64Array = BigInt.mul_i64(frac_if[FRAC_NUM_POS], money_scale)
	var q_bi: PackedInt64Array = BigInt.floor_div(num_bi, BigInt.from_int(frac_if[FRAC_DEN_POS]))
	return BigInt.to_int(q_bi)


func emergency_relief_rules() -> Dictionary:
	return _emergency_relief_rules.duplicate(true)


func _count_player_ships_for_relief(player_acct_ref: Array) -> int:
	if _fleet_registry == null:
		return 0
	var total: int = 0
	for fl_v in _fleet_registry.list_fleets():
		var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
		if fl != null and fl.owner_account_ref.size() == ACCT_PAIR_SIZE and String(fl.owner_account_ref[0]) == String(player_acct_ref[0]) and String(fl.owner_account_ref[1]) == String(player_acct_ref[1]):
			total += fl.ships.size()
	return total


func get_emergency_relief_status(player_account_ref: Variant, city_id: String = "") -> Dictionary:
	var rules: Dictionary = _emergency_relief_rules if not _emergency_relief_rules.is_empty() else _parse_emergency_relief_rules(null)
	var enabled_b: bool = bool(rules.get("enabled", true))
	var m_scale: int = maxi(1, int(_config.get("money_scale", 10000)))
	var low_thr_raw: int = _taels_frac_to_raw(rules["low_cash_threshold_taels"] as PackedInt64Array, m_scale)
	var stipend_raw: int = _taels_frac_to_raw(rules["relief_stipend_taels"] as PackedInt64Array, m_scale)
	var cooldown_days: int = maxi(0, int(rules.get("cooldown_days", 30)))
	var max_grants: int = maxi(0, int(rules.get("max_grants_per_player", 3)))
	var standing_floor: int = maxi(0, int(rules.get("standing_floor_points", 50)))
	var permit_grant_pts: int = maxi(0, int(rules.get("permit_relief_standing_grant_points", 15)))
	var permit_cd: int = maxi(0, int(rules.get("permit_relief_cooldown_days", 30)))
	var max_permit_grants: int = maxi(0, int(rules.get("max_permit_grants_per_circle", 3)))

	var acct: Array = _normalize_acct_ref(player_account_ref)
	var p_idx: int = -1
	if acct.size() == ACCT_PAIR_SIZE and _ledger != null:
		p_idx = _ledger.find_account(Ledger.AccountType.PLAYER, String(acct[ACCT_ENTITY_POS]))
	var cash_raw: int = _ledger.balance_of(p_idx) if (p_idx >= 0 and _ledger != null) else 0
	var ship_count: int = _count_player_ships_for_relief(acct) if acct.size() == ACCT_PAIR_SIZE else 0
	var is_neg_cash: bool = cash_raw < 0
	var in_crisis: bool = is_neg_cash or (ship_count == 0 and cash_raw < low_thr_raw)

	var cur_day: int = _current_day
	var grants_used: int = int(_emergency_relief_state.get("grants_used", 0))
	var last_grant_day: int = int(_emergency_relief_state.get("last_grant_day", -1))
	var cd_rem: int = maxi(0, cooldown_days - (cur_day - last_grant_day)) if last_grant_day >= 0 else 0

	var target_cid: String = city_id if (not city_id.is_empty() and _cities.has(city_id)) else (String(_city_ids[0]) if _city_ids.size() > 0 else "")
	var circle_id: String = _polity_governance.circle_of_city(target_cid) if (_polity_governance != null and not target_cid.is_empty()) else ""

	var available_pool_raw: int = 0
	var seen_idx: Dictionary = {}
	if _ledger != null:
		if not circle_id.is_empty():
			var gi: int = _ledger.find_account(Ledger.AccountType.GOV, circle_id)
			if gi >= 0 and not seen_idx.has(gi):
				seen_idx[gi] = true
				available_pool_raw += maxi(0, _ledger.balance_of(gi))
		if not target_cid.is_empty():
			var ti: int = _ledger.find_account(Ledger.AccountType.CITY_TREASURY, target_cid)
			if ti >= 0 and not seen_idx.has(ti):
				seen_idx[ti] = true
				available_pool_raw += maxi(0, _ledger.balance_of(ti))
			var ci: int = _ledger.find_account(Ledger.AccountType.CITY, target_cid)
			if ci >= 0 and not seen_idx.has(ci):
				seen_idx[ci] = true
				available_pool_raw += maxi(0, _ledger.balance_of(ci))
		if _polity_governance != null:
			for cir_v in _polity_governance.circle_ids():
				var go: int = _ledger.find_account(Ledger.AccountType.GOV, String(cir_v))
				if go >= 0 and not seen_idx.has(go):
					seen_idx[go] = true
					available_pool_raw += maxi(0, _ledger.balance_of(go))

	var est_payout_raw: int = mini(stipend_raw, available_pool_raw)
	var can_claim_cash: bool = enabled_b and p_idx >= 0 and in_crisis and grants_used < max_grants and cd_rem == 0 and est_payout_raw > 0

	var standing_pts: int = 0
	var standing_tier_v: int = 0
	var pg_enabled: bool = _polity_governance != null and _polity_governance.enabled()
	if pg_enabled and not circle_id.is_empty() and acct.size() == ACCT_PAIR_SIZE:
		standing_pts = _polity_governance.standing_points(acct, circle_id)
		standing_tier_v = _polity_governance.standing_tier(acct, circle_id)
	var pg_map: Dictionary = _emergency_relief_state.get("permit_grants_by_circle", {}) as Dictionary
	var lp_map: Dictionary = _emergency_relief_state.get("last_permit_grant_day_by_circle", {}) as Dictionary
	var p_used: int = int(pg_map.get(circle_id, 0)) if not circle_id.is_empty() else 0
	var p_last: int = int(lp_map.get(circle_id, -1)) if not circle_id.is_empty() else -1
	var p_cd_rem: int = maxi(0, permit_cd - (cur_day - p_last)) if p_last >= 0 else 0
	var permit_deadlocked: bool = pg_enabled and (not circle_id.is_empty()) and standing_pts < standing_floor and (ship_count == 0 or cash_raw < low_thr_raw)
	var can_claim_permit: bool = enabled_b and p_idx >= 0 and permit_deadlocked and p_used < max_permit_grants and p_cd_rem == 0 and permit_grant_pts > 0

	return {
		"enabled": enabled_b,
		"city_id": target_cid,
		"circle_id": circle_id,
		"in_crisis": in_crisis,
		"is_negative_cash": is_neg_cash,
		"cash_raw": cash_raw,
		"ship_count": ship_count,
		"low_cash_threshold_raw": low_thr_raw,
		"relief_stipend_raw": stipend_raw,
		"available_pool_raw": available_pool_raw,
		"estimated_payout_raw": est_payout_raw,
		"grants_used": grants_used,
		"max_grants": max_grants,
		"cooldown_days_remaining": cd_rem,
		"total_relief_paid_raw": int(_emergency_relief_state.get("total_relief_paid_raw", 0)),
		"can_claim_cash": can_claim_cash,
		"standing_points": standing_pts,
		"standing_tier": standing_tier_v,
		"standing_floor_points": standing_floor,
		"permit_grant_points": permit_grant_pts,
		"permit_grants_used": p_used,
		"max_permit_grants": max_permit_grants,
		"permit_cooldown_days_remaining": p_cd_rem,
		"can_claim_permit": can_claim_permit,
	}


func execute_emergency_cash_relief(player_account_ref: Variant, city_id: String = "") -> Dictionary:
	Int128Math.clear_error()
	var acct: Array = _normalize_acct_ref(player_account_ref)
	if acct.size() != ACCT_PAIR_SIZE or String(acct[ACCT_TYPE_POS]) != Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]:
		return {"ok": false, "error": "player_only", "message": "僅限玩家商號申領急難週轉"}
	var p_idx: int = _ledger.find_account(Ledger.AccountType.PLAYER, String(acct[ACCT_ENTITY_POS]))
	if p_idx < 0:
		return {"ok": false, "error": ERR_KEY, "message": "找不到玩家資金帳戶"}
	var st: Dictionary = get_emergency_relief_status(acct, city_id)
	if not bool(st["enabled"]):
		return {"ok": false, "error": "disabled", "message": "急難週轉救濟未啟用"}
	if not bool(st["in_crisis"]):
		return {"ok": false, "error": "not_in_crisis", "message": "目前未達財政危機門檻"}
	if int(st["grants_used"]) >= int(st["max_grants"]):
		return {"ok": false, "error": "max_grants_reached", "message": "已達本局急難週轉次數上限"}
	if int(st["cooldown_days_remaining"]) > 0:
		return {"ok": false, "error": "cooldown_active", "message": "尚須冷卻 %d 日方可再領" % int(st["cooldown_days_remaining"])}

	var target_cid: String = String(st["city_id"])
	var circle_id: String = String(st["circle_id"])
	var remaining_raw: int = int(st["relief_stipend_raw"])
	if remaining_raw <= 0:
		return {"ok": false, "error": "zero_stipend", "message": "週轉額度為零"}

	var candidates: Array = []
	var seen_idx: Dictionary = {}
	if not circle_id.is_empty():
		var gi: int = _ledger.find_account(Ledger.AccountType.GOV, circle_id)
		if gi >= 0 and not seen_idx.has(gi):
			seen_idx[gi] = true
			candidates.append([gi, [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.GOV], circle_id], Ledger.MoneyFlowCategory.NAVAL_BOUNTY, "gov"])
	if not target_cid.is_empty():
		var ti: int = _ledger.find_account(Ledger.AccountType.CITY_TREASURY, target_cid)
		if ti >= 0 and not seen_idx.has(ti):
			seen_idx[ti] = true
			candidates.append([ti, [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY], target_cid], Ledger.MoneyFlowCategory.GOVERNOR_DIVIDEND, "treasury"])
		var ci: int = _ledger.find_account(Ledger.AccountType.CITY, target_cid)
		if ci >= 0 and not seen_idx.has(ci):
			seen_idx[ci] = true
			candidates.append([ci, [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY], target_cid], Ledger.MoneyFlowCategory.GOVERNOR_DIVIDEND, "treasury"])
	if _polity_governance != null:
		for cir_v in _polity_governance.circle_ids():
			var cir_s: String = String(cir_v)
			var go: int = _ledger.find_account(Ledger.AccountType.GOV, cir_s)
			if go >= 0 and not seen_idx.has(go):
				seen_idx[go] = true
				candidates.append([go, [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.GOV], cir_s], Ledger.MoneyFlowCategory.NAVAL_BOUNTY, "gov"])

	var paid_total_raw: int = 0
	var transfers: Array = []
	var day_no: int = _current_day
	var round_idx: int = active_round_index()
	for cand_v in candidates:
		if remaining_raw <= 0:
			break
		var cand: Array = cand_v as Array
		var src_idx: int = int(cand[0])
		var src_ref: Array = cand[1] as Array
		var cat: int = int(cand[2])
		var kind_tag: String = String(cand[3])
		var avail: int = maxi(0, _ledger.balance_of(src_idx))
		if avail <= 0:
			continue
		var chunk_raw: int = mini(remaining_raw, avail)
		var memo: String = "emergency_relief:%s:%s:%d" % [kind_tag, target_cid, day_no]
		var spec: Array = Ledger.make_spec(cat, src_idx, p_idx, chunk_raw, Ledger.ExpenseNature.PASSIVE, memo)
		var tr_id: int = _ledger.transfer(round_idx, spec)
		if tr_id < 0:
			return _fail_from_state()
		if _accounting_engine != null:
			if cat == Ledger.MoneyFlowCategory.NAVAL_BOUNTY:
				_accounting_engine.record_naval_bounty(src_ref, acct, "emergency_relief", chunk_raw, target_cid)
			else:
				_accounting_engine.record_governor_dividend(src_ref, acct, chunk_raw, target_cid)
		paid_total_raw += chunk_raw
		remaining_raw -= chunk_raw
		transfers.append({
			"from_account": "%s:%s" % [String(src_ref[0]), String(src_ref[1])],
			"category": Ledger.category_name(cat),
			"amount_raw": chunk_raw,
		})

	if paid_total_raw <= 0:
		return {"ok": false, "error": "official_funds_empty", "message": "官府海事公庫目前無可用週轉銀兩"}

	_emergency_relief_state["grants_used"] = int(_emergency_relief_state.get("grants_used", 0)) + 1
	_emergency_relief_state["last_grant_day"] = day_no
	_emergency_relief_state["total_relief_paid_raw"] = int(_emergency_relief_state.get("total_relief_paid_raw", 0)) + paid_total_raw
	return {
		"ok": true,
		"paid_raw": paid_total_raw,
		"transfers": transfers,
		"status": get_emergency_relief_status(acct, target_cid),
	}


func execute_emergency_permit_relief(player_account_ref: Variant, city_id: String = "") -> Dictionary:
	Int128Math.clear_error()
	var acct: Array = _normalize_acct_ref(player_account_ref)
	if acct.size() != ACCT_PAIR_SIZE or String(acct[ACCT_TYPE_POS]) != Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]:
		return {"ok": false, "error": "player_only", "message": "僅限玩家商號申領商引救濟"}
	var st: Dictionary = get_emergency_relief_status(acct, city_id)
	if not bool(st["enabled"]):
		return {"ok": false, "error": "disabled", "message": "緊急商引救濟未啟用"}
	if not bool(st["can_claim_permit"]):
		return {"ok": false, "error": "not_eligible", "message": "目前不符合緊急商引救濟條件"}
	var circle_id: String = String(st["circle_id"])
	var target_cid: String = String(st["city_id"])
	if _polity_governance == null:
		return {"ok": false, "error": "pg_missing", "message": "通商圈商引系統未啟用"}
	var cur_pts: int = _polity_governance.standing_points(acct, circle_id)
	var floor_pts: int = int(st["standing_floor_points"])
	var grant_pts: int = mini(int(st["permit_grant_points"]), maxi(0, floor_pts - cur_pts))
	if grant_pts <= 0:
		return {"ok": false, "error": "already_above_floor", "message": "商引聲望已達基礎門檻"}
	var base_equiv_raw: int = grant_pts * _polity_governance.divisor_raw()
	_polity_governance.record_contribution(target_cid, acct, base_equiv_raw, "market_trade")
	var pg_map: Dictionary = _emergency_relief_state["permit_grants_by_circle"] as Dictionary
	var lp_map: Dictionary = _emergency_relief_state["last_permit_grant_day_by_circle"] as Dictionary
	pg_map[circle_id] = int(pg_map.get(circle_id, 0)) + 1
	lp_map[circle_id] = _current_day
	return {
		"ok": true,
		"circle_id": circle_id,
		"granted_points": grant_pts,
		"new_standing_points": _polity_governance.standing_points(acct, circle_id),
		"new_standing_tier": _polity_governance.standing_tier(acct, circle_id),
		"status": get_emergency_relief_status(acct, target_cid),
	}




