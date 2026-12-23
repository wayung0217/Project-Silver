extends RefCounted
## M7-1 港務大工程管理器（港口航道疏浚 ＋ 官辦造船廠等級擴建）。
##
## 【兩階段工程設計與會計守恆】
##   1. 立項規費：扣付純整數現金規費（sponsor_account -> MARS_POOL，類別 CONSTRUCTION_COST），
##      發送 EVENT_CONSTRUCTION_CASH 記入業主及 non_fleet 營建資本支出。
##   2. 雙軌籌料（GATHERING_MATERIALS）：
##      - 軌道 A：於本港 PortBuyOrderBook 掛入 PURPOSE_CONSTRUCTION 實體建材急單，
##        隨等待天數階梯追價（對齊造船廠追價邏輯，封頂不超該港市價天花板），外部／AI 船交貨由帳房記入營建料購；
##      - 軌道 B：玩家手動從停泊本港我方船隊或本港我方商棧「免稅直供入工地」，
##        扣減船艙／商棧庫存與雙軌成本、核減急單餘量、累加城市待結營建耗料並發送 EVENT_CONSTRUCTION_MATERIAL_PULL。
##   3. 固定工期（BUILDING -> COMPLETED）：
##      - 建材 100% 籌齊後轉入施工倒數（料齊當日不扣天數，自明日起算第 1 天），
##        每日日結倒數 1 天，歸零時自動呼叫 upgrade_harbor_to_deep 或 upgrade_shipyard_tier 永久生效。
##
## 【硬護欄】
##   - 100% 零 float、無循環 preload、純整數確定性狀態可完整匯出／還原並向後相容 v1 舊存檔。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const FixedPoint = preload("res://core/num/fixed_point.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")
const Pricing = preload("res://core/economy/pricing.gd")
const Market = preload("res://core/economy/market.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"
const ERR_PERMISSION: String = "PermissionError"
const ERR_INSUFFICIENT_FUNDS: String = "InsufficientFundsError"
const ERR_PREREQ: String = "PrereqNotMetError"
const ERR_NOT_DOCKED: String = "FleetNotDockedError"
const ERR_REPAIR_IN_PROGRESS: String = "FleetRepairInProgressError"
const ERR_INSUFFICIENT_STOCK: String = "InsufficientStockError"

const TYPE_SHIPYARD_TO_MEDIUM: String = "shipyard_to_medium"
const TYPE_HARBOR_DREDGE: String = "harbor_dredge"
const TYPE_SHIPYARD_TO_LARGE: String = "shipyard_to_large"
const TYPE_WALL_TO_INNER: String = "wall_to_inner"
const TYPE_WALL_TO_OUTER: String = "wall_to_outer"
const CORE_PROJECT_TYPES: PackedStringArray = [
	TYPE_HARBOR_DREDGE,
	TYPE_SHIPYARD_TO_MEDIUM,
	TYPE_SHIPYARD_TO_LARGE,
]
const OPTIONAL_PROJECT_TYPES: PackedStringArray = [
	TYPE_WALL_TO_INNER,
	TYPE_WALL_TO_OUTER,
]
const PROJECT_TYPES: PackedStringArray = [
	TYPE_HARBOR_DREDGE,
	TYPE_SHIPYARD_TO_MEDIUM,
	TYPE_SHIPYARD_TO_LARGE,
	TYPE_WALL_TO_INNER,
	TYPE_WALL_TO_OUTER,
]

const STATUS_AVAILABLE: String = "AVAILABLE"
const STATUS_LOCKED_PREREQ: String = "LOCKED_PREREQ"
const STATUS_GATHERING_MATERIALS: String = "GATHERING_MATERIALS"
const STATUS_BUILDING: String = "BUILDING"
const STATUS_COMPLETED: String = "COMPLETED"

const PROJECT_ID_PREFIX: String = "pp_"
const PROJECT_ID_PAD_WIDTH: int = 4
const MEMO_FEE_PREFIX: String = "port_project_fee:"
const DEFAULT_CONFIG_RES_PATH: String = "res://config/m7_port_projects.json"
const DEFAULT_CONFIG_REL_PATH: String = "godot/config/m7_port_projects.json"

const ACCT_TYPE_POS: int = 0
const ACCT_ENTITY_POS: int = 1
const ACCT_PAIR_SIZE: int = 2
const FRAC_PAIR_SIZE: int = 2
const FRAC_NUM_POS: int = 0
const FRAC_DEN_POS: int = 1
const MIN_SCALE_VAL: int = 1
const MIN_BUILD_DAYS: int = 1
const MIN_STEP_DAYS: int = 1
const INITIAL_SEQ: int = 1
const WH_OWNER_CITY: int = 0
const WH_OWNER_PLAYER: int = 1

var is_valid: bool = true
var _config: Dictionary = {}
var _project_specs: Dictionary = {}
var _base_prices: Dictionary = {}
var _active_goods_set: Dictionary = {}
var _qty_scale: int = 1000
var _money_scale: int = 100
var _projects: Dictionary = {}
var _projects_by_city: Dictionary = {}
var _next_project_seq: int = INITIAL_SEQ
var _completed_events: Array = []


static func _fail_res(err: String, msg: String = "") -> Dictionary:
	return {
		"ok": false,
		"error": err if not err.is_empty() else ERR_VALUE,
		"message": msg if not msg.is_empty() else (err if not err.is_empty() else ERR_VALUE),
	}


static func _fail_from_state(msg: String = "") -> Dictionary:
	var e: String = Int128Math.take_error()
	return _fail_res(e if not e.is_empty() else ERR_VALUE, msg)


static func _to_big_frac(v: Variant) -> Array:
	if v is Array:
		var a: Array = v
		if BigFrac.is_valid(a):
			return a
		if a.size() == FRAC_PAIR_SIZE and typeof(a[FRAC_NUM_POS]) == TYPE_INT and typeof(a[FRAC_DEN_POS]) == TYPE_INT:
			return BigFrac.make_ints(int(a[FRAC_NUM_POS]), int(a[FRAC_DEN_POS]))
	if v is PackedInt64Array:
		return BigFrac.from_int_frac(v as PackedInt64Array)
	if typeof(v) == TYPE_INT:
		return BigFrac.from_int(int(v))
	if typeof(v) == TYPE_STRING:
		var pf: PackedInt64Array = FixedPoint.parse_decimal(String(v))
		if pf.is_empty():
			return []
		return BigFrac.from_int_frac(pf)
	Int128Math._fail(ERR_TYPE)
	return []


static func _copy_acct_ref(acct: Variant) -> Array:
	if not (acct is Array) or (acct as Array).size() != ACCT_PAIR_SIZE:
		return []
	var a: Array = acct
	if typeof(a[ACCT_TYPE_POS]) != TYPE_STRING or typeof(a[ACCT_ENTITY_POS]) != TYPE_STRING:
		return []
	var t_s: String = String(a[ACCT_TYPE_POS])
	var e_s: String = String(a[ACCT_ENTITY_POS])
	if t_s.is_empty() or e_s.is_empty():
		return []
	return [t_s, e_s]


static func _acct_eq(a: Variant, b: Variant) -> bool:
	if not (a is Array) or not (b is Array):
		return false
	var aa: Array = a
	var bb: Array = b
	return aa.size() == ACCT_PAIR_SIZE and bb.size() == ACCT_PAIR_SIZE \
		and String(aa[ACCT_TYPE_POS]) == String(bb[ACCT_TYPE_POS]) \
		and String(aa[ACCT_ENTITY_POS]) == String(bb[ACCT_ENTITY_POS])


static func _resolve_default_config_path() -> String:
	if FileAccess.file_exists(DEFAULT_CONFIG_RES_PATH):
		return DEFAULT_CONFIG_RES_PATH
	return RepoPaths.repo_root().path_join(DEFAULT_CONFIG_REL_PATH)


static func load_default_config(config_path: String = "") -> Dictionary:
	Int128Math.clear_error()
	var path: String = config_path if not config_path.is_empty() else _resolve_default_config_path()
	if not FileAccess.file_exists(path):
		return _fail_res(ERR_KEY, "找不到港務工程設定檔：%s" % path)
	var fh := FileAccess.open(path, FileAccess.READ)
	if fh == null:
		return _fail_res(ERR_KEY, "無法開啟港務工程設定檔：%s" % path)
	var txt: String = fh.get_as_text()
	fh.close()
	if txt.is_empty():
		return _fail_res(ERR_VALUE, "港務工程設定檔為空：%s" % path)
	var pr: Dictionary = StrictJson.parse(txt, false)
	if not bool(pr.get("ok", false)):
		return _fail_res(ERR_VALUE, "港務工程設定檔 JSON 解析失敗：%s" % String(pr.get("error", "")))
	return parse_config(pr["value"])


static func parse_config(raw_v: Variant) -> Dictionary:
	Int128Math.clear_error()
	if not (raw_v is Dictionary):
		return _fail_res(ERR_TYPE, "港務工程設定必須為物件")
	var raw: Dictionary = raw_v
	if bool(raw.get("_parsed", false)):
		return {"ok": true, "config": raw}

	for req in [
		"schema_version",
		"buy_order_priority_rank",
		"buy_order_price_multiplier",
		"buy_order_market_premium_multiplier",
		"buy_order_escalation_grace_days",
		"buy_order_escalation_step_days",
		"buy_order_escalation_step_increment",
		"buy_order_max_price_multiplier",
		"projects",
	]:
		if not raw.has(req):
			return _fail_res(ERR_KEY, "港務工程設定缺少欄位：%s" % req)

	if typeof(raw["schema_version"]) != TYPE_INT \
			or typeof(raw["buy_order_priority_rank"]) != TYPE_INT \
			or typeof(raw["buy_order_escalation_grace_days"]) != TYPE_INT \
			or typeof(raw["buy_order_escalation_step_days"]) != TYPE_INT:
		return _fail_res(ERR_TYPE, "港務工程整數設定欄位型別錯誤")

	var rank: int = int(raw["buy_order_priority_rank"])
	var grace: int = int(raw["buy_order_escalation_grace_days"])
	var step_days: int = int(raw["buy_order_escalation_step_days"])
	if rank < 0 or grace < 0 or step_days < MIN_STEP_DAYS:
		return _fail_res(ERR_VALUE, "港務工程追價與優先級整數參數超出範圍")

	var price_mult: Array = _to_big_frac(raw["buy_order_price_multiplier"])
	var prem_mult: Array = _to_big_frac(raw["buy_order_market_premium_multiplier"])
	var step_inc: Array = _to_big_frac(raw["buy_order_escalation_step_increment"])
	var max_mult: Array = _to_big_frac(raw["buy_order_max_price_multiplier"])
	if price_mult.is_empty() or prem_mult.is_empty() or step_inc.is_empty() or max_mult.is_empty():
		return _fail_from_state("港務工程追價倍率格式錯誤")
	if BigFrac.sign_of(price_mult) <= 0 or BigFrac.sign_of(prem_mult) <= 0 \
			or BigFrac.sign_of(step_inc) < 0 or BigFrac.cmp(max_mult, price_mult) < 0:
		return _fail_res(ERR_VALUE, "港務工程追價倍率數值不合法")

	if not (raw["projects"] is Dictionary):
		return _fail_res(ERR_TYPE, "projects 欄位必須為物件")
	var raw_projs: Dictionary = raw["projects"]
	var parsed_projs: Dictionary = {}
	for pt_s in PROJECT_TYPES:
		var pt: String = String(pt_s)
		if not raw_projs.has(pt):
			if pt in OPTIONAL_PROJECT_TYPES:
				continue
			return _fail_res(ERR_KEY, "港務工程設定缺少工程型別：%s" % pt)
		if not (raw_projs[pt] is Dictionary):
			return _fail_res(ERR_KEY, "港務工程設定缺少工程型別：%s" % pt)
		var rp: Dictionary = raw_projs[pt]
		for pk in ["display_name_zh", "cash_fee", "build_days", "required_materials"]:
			if not rp.has(pk):
				return _fail_res(ERR_KEY, "工程 %s 缺少欄位 %s" % [pt, pk])
		if typeof(rp["display_name_zh"]) != TYPE_STRING or String(rp["display_name_zh"]).is_empty():
			return _fail_res(ERR_VALUE, "工程 %s 名稱不合法" % pt)
		if typeof(rp["build_days"]) != TYPE_INT or int(rp["build_days"]) < MIN_BUILD_DAYS:
			return _fail_res(ERR_VALUE, "工程 %s 工期天數不合法" % pt)
		var fee_bf: Array = _to_big_frac(rp["cash_fee"])
		if fee_bf.is_empty() or BigFrac.sign_of(fee_bf) < 0:
			return _fail_res(ERR_VALUE, "工程 %s 規費數值不合法" % pt)
		if not (rp["required_materials"] is Dictionary) or (rp["required_materials"] as Dictionary).is_empty():
			return _fail_res(ERR_VALUE, "工程 %s 必須配置所需建材" % pt)
		var mats_in: Dictionary = rp["required_materials"]
		var mats_bf: Dictionary = {}
		var mat_keys: Array = mats_in.keys()
		mat_keys.sort()
		for gid_v in mat_keys:
			var gid: String = String(gid_v)
			var q_bf: Array = _to_big_frac(mats_in[gid_v])
			if q_bf.is_empty() or BigFrac.sign_of(q_bf) <= 0:
				return _fail_res(ERR_VALUE, "工程 %s 建材 %s 需求量不合法" % [pt, gid])
			mats_bf[gid] = q_bf
		parsed_projs[pt] = {
			"project_type": pt,
			"display_name_zh": String(rp["display_name_zh"]),
			"cash_fee": fee_bf,
			"build_days": int(rp["build_days"]),
			"required_current_harbor_depth": String(rp.get("required_current_harbor_depth", "")),
			"target_harbor_depth": String(rp.get("target_harbor_depth", "")),
			"required_current_shipyard_tier": String(rp.get("required_current_shipyard_tier", "")),
			"target_shipyard_tier": String(rp.get("target_shipyard_tier", "")),
			"require_deep_harbor": bool(rp.get("require_deep_harbor", false)),
			"required_current_wall_stage": int(rp.get("required_current_wall_stage", -1)),
			"target_wall_stage": int(rp.get("target_wall_stage", -1)),
			"min_population": int(rp.get("min_population", 0)),
			"required_materials": mats_bf,
		}

	return {
		"ok": true,
		"config": {
			"_parsed": true,
			"schema_version": int(raw["schema_version"]),
			"buy_order_priority_rank": rank,
			"buy_order_price_multiplier": price_mult,
			"buy_order_market_premium_multiplier": prem_mult,
			"buy_order_escalation_grace_days": grace,
			"buy_order_escalation_step_days": step_days,
			"buy_order_escalation_step_increment": step_inc,
			"buy_order_max_price_multiplier": max_mult,
			"projects": parsed_projs,
		},
	}


static func create(
		config: Variant,
		base_prices: Dictionary,
		active_goods: Array,
		qty_scale: int,
		money_scale: int) -> Dictionary:
	Int128Math.clear_error()
	if qty_scale < MIN_SCALE_VAL or money_scale < MIN_SCALE_VAL:
		return _fail_res(ERR_VALUE, "縮放倍率必須為正整數")
	var cfg_res: Dictionary = parse_config(config)
	if not bool(cfg_res.get("ok", false)):
		return cfg_res
	var cfg: Dictionary = cfg_res["config"]

	var active_set: Dictionary = {}
	for gid_v in active_goods:
		active_set[String(gid_v)] = true
	var bp_map: Dictionary = {}
	for gid_v in base_prices:
		var gid: String = String(gid_v)
		var bp: Array = _to_big_frac(base_prices[gid_v])
		if bp.is_empty() or BigFrac.sign_of(bp) <= 0:
			return _fail_from_state("商品基準價不合法：%s" % gid)
		bp_map[gid] = bp

	var qty_scale_bf: Array = BigFrac.from_int(qty_scale)
	var specs_out: Dictionary = {}
	var cfg_projs: Dictionary = cfg["projects"]
	for pt_s in PROJECT_TYPES:
		var pt: String = String(pt_s)
		if not cfg_projs.has(pt):
			continue
		var pspec: Dictionary = cfg_projs[pt]
		var fee_raw: int = Pricing.big_frac_to_money_raw(
			pspec["cash_fee"], money_scale, FixedPoint.MoneyRounding.CITY_RECEIVES
		)
		if Int128Math.last_error != "":
			return _fail_from_state("換算工程規費失敗：%s" % pt)
		var req_raw: Dictionary = {}
		var mats_bf: Dictionary = pspec["required_materials"]
		var mat_keys: Array = mats_bf.keys()
		mat_keys.sort()
		for gid_v in mat_keys:
			var gid: String = String(gid_v)
			if not active_set.has(gid):
				return _fail_res(ERR_VALUE, "港務工程 %s 禁止使用未啟用商品：%s" % [pt, gid])
			if not bp_map.has(gid):
				return _fail_res(ERR_KEY, "港務工程 %s 缺少商品基準價：%s" % [pt, gid])
			var q_raw: int = BigFrac.ceil_int(BigFrac.mul(mats_bf[gid] as Array, qty_scale_bf))
			if Int128Math.last_error != "" or q_raw <= 0:
				return _fail_from_state("換算建材需求量失敗：%s" % gid)
			req_raw[gid] = q_raw
		var sp_copy: Dictionary = pspec.duplicate(true)
		sp_copy["cash_fee_raw"] = fee_raw
		sp_copy["required_raw"] = req_raw
		specs_out[pt] = sp_copy

	var mgr: Variant = new()
	mgr._config = cfg
	mgr._project_specs = specs_out
	mgr._base_prices = bp_map
	mgr._active_goods_set = active_set
	mgr._qty_scale = qty_scale
	mgr._money_scale = money_scale
	return {"ok": true, "manager": mgr}


func qty_scale() -> int:
	return _qty_scale


func money_scale() -> int:
	return _money_scale


func project_types() -> PackedStringArray:
	return PROJECT_TYPES


func has_project(project_id: String) -> bool:
	return _projects.has(project_id)


func get_project(project_id: String) -> Dictionary:
	if not _projects.has(project_id):
		return {}
	return (_projects[project_id] as Dictionary).duplicate(true)


func completed_events() -> Array:
	return _completed_events.duplicate(true)


static func _proj_less(a: Dictionary, b: Dictionary) -> bool:
	var sa: int = int(a.get("created_seq", 0))
	var sb: int = int(b.get("created_seq", 0))
	if sa != sb:
		return sa < sb
	return String(a.get("project_id", "")) < String(b.get("project_id", ""))


func list_projects(city_id: Variant = null, status: Variant = null) -> Array:
	var out: Array = []
	var ids: Array
	if city_id != null:
		ids = (_projects_by_city.get(String(city_id), []) as Array).duplicate()
	else:
		ids = _projects.keys()
	for pid_v in ids:
		var pid: String = String(pid_v)
		if not _projects.has(pid):
			continue
		var p: Dictionary = _projects[pid]
		if status != null and String(p["status"]) != String(status):
			continue
		out.append(p.duplicate(true))
	out.sort_custom(_proj_less)
	return out


func _current_harbor_depth(world_ctx: Dictionary, city_id: String) -> String:
	var hl: Variant = world_ctx.get("harbor_lighterage_manager", null)
	if hl != null:
		var d: String = (hl as HarborLighterage).harbor_depth_of(city_id)
		if not d.is_empty():
			return d
	var hd_map: Dictionary = world_ctx.get("harbor_depths", {})
	return String(hd_map.get(city_id, HarborLighterage.DEPTH_DEEP))


func _current_shipyard_tier(world_ctx: Dictionary, city_id: String) -> String:
	var sb: Variant = world_ctx.get("shipbuilding_manager", null)
	if sb == null:
		return ""
	var fac: Dictionary = (sb as Shipbuilding).facility_of(city_id)
	if fac.is_empty():
		Int128Math.clear_error()
		return ""
	return String(fac.get("tier", ""))


func _current_wall_stage(world_ctx: Dictionary, city_id: String) -> int:
	var cb: Variant = world_ctx.get("city_wall_stage_of", null)
	if cb is Callable and (cb as Callable).is_valid():
		return int((cb as Callable).call(city_id))
	return 0


func _current_city_population(world_ctx: Dictionary, city_id: String) -> int:
	var city_sims: Dictionary = world_ctx.get("city_sims", {})
	if city_sims.has(city_id):
		var sim: Object = city_sims[city_id] as Object
		if sim != null and sim.has_method("total_population"):
			return int(sim.call("total_population"))
	return 0


func _is_target_already_satisfied(project_type: String, current_depth: String, current_tier: String, current_wall_stage: int = 0) -> bool:
	if project_type == TYPE_HARBOR_DREDGE:
		return current_depth == HarborLighterage.DEPTH_DEEP
	if project_type == TYPE_WALL_TO_INNER:
		return current_wall_stage >= 1
	if project_type == TYPE_WALL_TO_OUTER:
		return current_wall_stage >= 2
	if current_tier.is_empty() or not Shipbuilding.TIER_RANKS.has(current_tier):
		return false
	var cur_rank: int = int(Shipbuilding.TIER_RANKS[current_tier])
	if project_type == TYPE_SHIPYARD_TO_MEDIUM:
		return cur_rank >= int(Shipbuilding.TIER_RANKS[Shipbuilding.TIER_MEDIUM])
	if project_type == TYPE_SHIPYARD_TO_LARGE:
		return cur_rank >= int(Shipbuilding.TIER_RANKS[Shipbuilding.TIER_LARGE])
	return false


func _check_prereq_message(project_type: String, current_depth: String, current_tier: String, current_wall_stage: int = 0, current_pop: int = 0) -> String:
	if project_type == TYPE_HARBOR_DREDGE:
		if current_depth == HarborLighterage.DEPTH_DEEP:
			return "此港已屬深水良港，無須再次疏浚"
		return ""
	if project_type == TYPE_WALL_TO_INNER:
		if current_wall_stage >= 1:
			return "此港已修築內城牆或更高階城垣"
		return ""
	if project_type == TYPE_WALL_TO_OUTER:
		if current_wall_stage < 1:
			return "需先完成內城牆修築，方可擴築外郭大城牆"
		if current_wall_stage >= 2:
			return "此港已具備外郭雙重城垣"
		var min_p: int = int((_project_specs.get(project_type, {}) as Dictionary).get("min_population", 0))
		if min_p > 0 and current_pop < min_p:
			return "擴築外郭大城牆需港口人口達 %d 人（現為 %d 人）" % [min_p, current_pop]
		return ""
	if current_tier.is_empty():
		return "此港尚未設置官辦造船廠"
	if project_type == TYPE_SHIPYARD_TO_MEDIUM:
		if current_tier == Shipbuilding.TIER_SMALL:
			return ""
		return "船廠已是中型或以上規模"
	if project_type == TYPE_SHIPYARD_TO_LARGE:
		var is_deep: bool = current_depth == HarborLighterage.DEPTH_DEEP
		var is_med: bool = current_tier == Shipbuilding.TIER_MEDIUM
		if not is_deep and not is_med:
			if int(Shipbuilding.TIER_RANKS.get(current_tier, 0)) < int(Shipbuilding.TIER_RANKS[Shipbuilding.TIER_MEDIUM]):
				return "需先為深水港，且船廠須先擴建至中型"
			return "此港船廠已為大型"
		if not is_deep:
			return "需先完成港口航道疏浚，升為深水港後方可擴建大型船廠"
		if not is_med:
			if current_tier == Shipbuilding.TIER_SMALL:
				return "需先完成官辦船廠擴建（小→中）"
			return "此港船廠已達大型規模"
		return ""
	return "未知工程型別"


func _find_city_project_by_type(city_id: String, project_type: String) -> Dictionary:
	var pids: Array = _projects_by_city.get(city_id, [])
	var completed_match: Dictionary = {}
	for pid_v in pids:
		var pid: String = String(pid_v)
		if not _projects.has(pid):
			continue
		var p: Dictionary = _projects[pid]
		if String(p["project_type"]) != project_type:
			continue
		var st: String = String(p["status"])
		if st == STATUS_GATHERING_MATERIALS or st == STATUS_BUILDING:
			return p
		if st == STATUS_COMPLETED:
			completed_match = p
	return completed_match


static func _remaining_raw_of(proj: Dictionary, good_id: String) -> int:
	var req: int = int((proj["required_raw"] as Dictionary).get(good_id, 0))
	var rec: int = int((proj["received_raw"] as Dictionary).get(good_id, 0))
	return maxi(0, req - rec)


static func _is_materials_complete(proj: Dictionary) -> bool:
	var req_map: Dictionary = proj["required_raw"]
	var rec_map: Dictionary = proj["received_raw"]
	for gid_v in req_map:
		var gid: String = String(gid_v)
		if int(rec_map.get(gid, 0)) < int(req_map[gid]):
			return false
	return true


func _initial_buy_order_price_bf(good_id: String, mkt: Market) -> Array:
	var init_px: Array = BigFrac.mul(_base_prices[good_id], _config["buy_order_price_multiplier"])
	var ceil_px: Array = mkt.price_model.price_ceiling_big(good_id)
	if not ceil_px.is_empty() and BigFrac.cmp(init_px, ceil_px) > 0:
		init_px = ceil_px
	return init_px


func _build_materials_quote_rows(
		spec: Dictionary,
		existing_proj: Dictionary,
		mkt: Market,
		bo_book: BuyOrders) -> Array:
	var req_map: Dictionary = spec["required_raw"]
	var mat_keys: Array = req_map.keys()
	mat_keys.sort()
	var has_proj: bool = not existing_proj.is_empty()
	var rec_map: Dictionary = existing_proj.get("received_raw", {}) if has_proj else {}
	var bo_rec_map: Dictionary = existing_proj.get("buy_order_received_raw", {}) if has_proj else {}
	var dir_rec_map: Dictionary = existing_proj.get("direct_supply_received_raw", {}) if has_proj else {}
	var bo_ids: Dictionary = existing_proj.get("buy_order_ids_by_good", {}) if has_proj else {}

	var rows: Array = []
	for gid_v in mat_keys:
		var gid: String = String(gid_v)
		var req_q: int = int(req_map[gid])
		var rec_q: int = int(rec_map.get(gid, 0)) if has_proj else 0
		var rem_q: int = maxi(0, req_q - rec_q)
		var bo_id_v: Variant = bo_ids.get(gid, null) if has_proj else null
		var eff_px_raw: int = 0
		if bo_id_v != null and bo_book.has_order(String(bo_id_v)):
			var bo: Dictionary = bo_book.get_order(String(bo_id_v))
			var eff_bf: Array = bo_book.effective_buy_order_unit_price(bo, mkt)
			if not eff_bf.is_empty():
				eff_px_raw = Pricing.big_frac_to_money_raw(eff_bf, _money_scale, FixedPoint.MoneyRounding.CITY_PAYS)
		else:
			var exp_bf: Array = _initial_buy_order_price_bf(gid, mkt)
			if not exp_bf.is_empty():
				eff_px_raw = Pricing.big_frac_to_money_raw(exp_bf, _money_scale, FixedPoint.MoneyRounding.CITY_PAYS)
		rows.append({
			"good_id": gid,
			"required_raw": req_q,
			"received_raw": rec_q,
			"remaining_raw": rem_q,
			"buy_order_received_raw": int(bo_rec_map.get(gid, 0)) if has_proj else 0,
			"direct_supply_received_raw": int(dir_rec_map.get(gid, 0)) if has_proj else 0,
			"buy_order_id": bo_id_v,
			"buy_order_effective_price_raw": eff_px_raw,
			"market_stock_raw": mkt.max_buyable_quantity(gid),
		})
	return rows


func quote_project(world_ctx: Dictionary, city_id: String, project_type: String) -> Dictionary:
	Int128Math.clear_error()
	var cities: Dictionary = world_ctx.get("cities", {})
	if not cities.has(city_id):
		return _fail_res(ERR_KEY, "找不到港口：%s" % city_id)
	if not _project_specs.has(project_type):
		return _fail_res(ERR_KEY, "找不到港務工程型別：%s" % project_type)

	var spec: Dictionary = _project_specs[project_type]
	var port_ctx: Dictionary = cities[city_id]
	var mkt: Market = port_ctx["market"]
	var bo_book: BuyOrders = port_ctx["buy_order_book"]
	var cur_depth: String = _current_harbor_depth(world_ctx, city_id)
	var cur_tier: String = _current_shipyard_tier(world_ctx, city_id)
	var cur_wall: int = _current_wall_stage(world_ctx, city_id)
	var cur_pop: int = _current_city_population(world_ctx, city_id)
	var existing: Dictionary = _find_city_project_by_type(city_id, project_type)

	var resolved_status: String = STATUS_AVAILABLE
	var locked_reason: String = ""
	var proj_for_rows: Dictionary = {}
	var proj_id: String = ""
	var sponsor_acct: Array = []
	var rem_build_days: int = int(spec["build_days"])
	var direct_cost_raw: int = 0
	var created_day: int = -1
	var building_started_day: int = -1
	var completed_day: int = -1

	if not existing.is_empty():
		var st_s: String = String(existing["status"])
		if st_s == STATUS_GATHERING_MATERIALS or st_s == STATUS_BUILDING:
			resolved_status = st_s
			proj_for_rows = existing
			proj_id = String(existing["project_id"])
			sponsor_acct = (existing["sponsor_account"] as Array).duplicate()
			rem_build_days = int(existing["remaining_build_days"])
			direct_cost_raw = int(existing.get("direct_supply_cost_raw", 0))
			created_day = int(existing.get("created_day", -1))
			building_started_day = int(existing.get("building_started_day", -1))
		elif st_s == STATUS_COMPLETED or _is_target_already_satisfied(project_type, cur_depth, cur_tier, cur_wall):
			resolved_status = STATUS_COMPLETED
			proj_for_rows = existing
			proj_id = String(existing["project_id"])
			sponsor_acct = (existing["sponsor_account"] as Array).duplicate()
			rem_build_days = 0
			direct_cost_raw = int(existing.get("direct_supply_cost_raw", 0))
			created_day = int(existing.get("created_day", -1))
			building_started_day = int(existing.get("building_started_day", -1))
			completed_day = int(existing.get("completed_day", -1))
	elif _is_target_already_satisfied(project_type, cur_depth, cur_tier, cur_wall):
		resolved_status = STATUS_COMPLETED
		rem_build_days = 0
	else:
		locked_reason = _check_prereq_message(project_type, cur_depth, cur_tier, cur_wall, cur_pop)
		if not locked_reason.is_empty():
			resolved_status = STATUS_LOCKED_PREREQ

	var mat_rows: Array = _build_materials_quote_rows(spec, proj_for_rows, mkt, bo_book)
	var tot_req_raw: int = 0
	var tot_rec_raw: int = 0
	for r_v in mat_rows:
		var r: Dictionary = r_v
		tot_req_raw += int(r["required_raw"])
		tot_rec_raw += int(r["received_raw"])
	if resolved_status == STATUS_COMPLETED and proj_for_rows.is_empty():
		tot_rec_raw = tot_req_raw
		for r_v in mat_rows:
			var r2: Dictionary = r_v
			r2["received_raw"] = int(r2["required_raw"])
			r2["remaining_raw"] = 0

	return {
		"ok": true,
		"quote": {
			"project_id": proj_id,
			"city_id": city_id,
			"project_type": project_type,
			"display_name_zh": String(spec["display_name_zh"]),
			"status": resolved_status,
			"locked_reason": locked_reason,
			"harbor_depth": cur_depth,
			"shipyard_tier": cur_tier,
			"wall_stage": cur_wall,
			"sponsor_account": sponsor_acct,
			"cash_fee_raw": int(spec["cash_fee_raw"]),
			"build_days": int(spec["build_days"]),
			"remaining_build_days": rem_build_days,
			"materials": mat_rows,
			"total_required_raw": tot_req_raw,
			"total_received_raw": tot_rec_raw,
			"direct_supply_cost_raw": direct_cost_raw,
			"created_day": created_day,
			"building_started_day": building_started_day,
			"completed_day": completed_day,
		},
	}


func inspect_port_projects(world_ctx: Dictionary, city_id: String, include_wall_projects: bool = false) -> Dictionary:
	Int128Math.clear_error()
	var cities: Dictionary = world_ctx.get("cities", {})
	if not cities.has(city_id):
		return _fail_res(ERR_KEY, "找不到港口：%s" % city_id)
	var target_types: PackedStringArray = PROJECT_TYPES if include_wall_projects else CORE_PROJECT_TYPES
	var target_set: Dictionary = {}
	var quotes: Array = []
	for pt_s in target_types:
		var pt: String = String(pt_s)
		if not _project_specs.has(pt):
			continue
		target_set[pt] = true
		var q_res: Dictionary = quote_project(world_ctx, city_id, pt)
		if not bool(q_res.get("ok", false)):
			return q_res
		quotes.append(q_res["quote"])
	var active: Array = []
	for p in list_projects(city_id, null):
		var pd: Dictionary = p
		if not target_set.has(String(pd.get("project_type", ""))):
			continue
		var st_s: String = String(pd["status"])
		if st_s == STATUS_GATHERING_MATERIALS or st_s == STATUS_BUILDING:
			active.append(p)
	return {
		"ok": true,
		"city_id": city_id,
		"harbor_depth": _current_harbor_depth(world_ctx, city_id),
		"shipyard_tier": _current_shipyard_tier(world_ctx, city_id),
		"projects": quotes,
		"active_projects": active,
	}


func _find_ledger_account(ledger: Ledger, acct: Array) -> int:
	var t_int: int = Ledger.ACCOUNT_TYPE_VALUES.find(String(acct[ACCT_TYPE_POS]))
	if t_int < 0:
		return -1
	return ledger.find_account(t_int, String(acct[ACCT_ENTITY_POS]))


func start_project(
		world_ctx: Dictionary,
		city_id: String,
		project_type: String,
		sponsor_account: Variant,
		post_fee_reserve_floor_raw: int = 0) -> Dictionary:
	Int128Math.clear_error()
	var sponsor: Array = _copy_acct_ref(sponsor_account)
	if sponsor.is_empty():
		return _fail_res(ERR_TYPE, "出資帳戶格式不合法")
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var treasury_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY]
	var sponsor_type: String = String(sponsor[ACCT_TYPE_POS])
	if sponsor_type != player_type and sponsor_type != treasury_type:
		return _fail_res(ERR_PERMISSION, "港務工程僅允許玩家本號或市政公庫出資立項")
	if sponsor_type == treasury_type and String(sponsor[ACCT_ENTITY_POS]) != city_id:
		return _fail_res(ERR_PERMISSION, "市政公庫僅能用於資助所屬本港之港務工程")

	var ledger: Ledger = world_ctx["ledger"]
	var sponsor_idx: int = _find_ledger_account(ledger, sponsor)
	if sponsor_idx < 0:
		return _fail_res(ERR_KEY, "找不到出資帳戶：%s" % String(sponsor[ACCT_ENTITY_POS]))

	var q_res: Dictionary = quote_project(world_ctx, city_id, project_type)
	if not bool(q_res.get("ok", false)):
		return q_res
	var quote: Dictionary = q_res["quote"]
	var cur_status: String = String(quote["status"])
	if cur_status != STATUS_AVAILABLE:
		var msg: String = String(quote.get("locked_reason", ""))
		if msg.is_empty():
			if cur_status == STATUS_COMPLETED:
				msg = "此項港務工程已完成，無須重複施工"
			else:
				msg = "此項港務工程目前正在進行中"
		return _fail_res(ERR_PREREQ, msg)

	var spec: Dictionary = _project_specs[project_type]
	var fee_raw: int = int(spec["cash_fee_raw"])
	var bal_raw: int = ledger.balance_of(sponsor_idx)
	if sponsor_type == player_type and bal_raw < fee_raw:
		return _fail_res(ERR_INSUFFICIENT_FUNDS, "庫銀不足，無法繳納工程立項規費")
	if sponsor_type == treasury_type and bal_raw < fee_raw + maxi(0, post_fee_reserve_floor_raw):
		return _fail_res(ERR_INSUFFICIENT_FUNDS, "市政公庫保留底線後餘額不足，無法動支此項工程規費")

	var cities: Dictionary = world_ctx["cities"]
	var port_ctx: Dictionary = cities[city_id]
	var mkt: Market = port_ctx["market"]
	var bo_book: BuyOrders = port_ctx["buy_order_book"]
	var req_raw_map: Dictionary = spec["required_raw"]
	var mat_keys: Array = req_raw_map.keys()
	mat_keys.sort()

	var init_prices: Dictionary = {}
	for gid_v in mat_keys:
		var gid: String = String(gid_v)
		var px: Array = _initial_buy_order_price_bf(gid, mkt)
		if px.is_empty() or BigFrac.sign_of(px) <= 0:
			return _fail_res(ERR_VALUE, "無法計算建材急單上限價：%s" % gid)
		init_prices[gid] = px

	var round_idx: int = int(world_ctx.get("active_round_index", 1))
	var seq: int = _next_project_seq
	var project_id: String = "%s%s_%s" % [PROJECT_ID_PREFIX, city_id, str(seq).pad_zeros(PROJECT_ID_PAD_WIDTH)]
	while _projects.has(project_id):
		seq += 1
		project_id = "%s%s_%s" % [PROJECT_ID_PREFIX, city_id, str(seq).pad_zeros(PROJECT_ID_PAD_WIDTH)]

	if fee_raw > 0:
		var nature: int = Ledger.ExpenseNature.ACTIVE if sponsor_type == player_type else Ledger.ExpenseNature.PASSIVE
		var tid: int = ledger.transfer(
			round_idx,
			Ledger.make_spec(
				Ledger.MoneyFlowCategory.CONSTRUCTION_COST,
				sponsor_idx,
				Ledger.MARS_POOL_INDEX,
				fee_raw,
				nature,
				MEMO_FEE_PREFIX + project_id
			)
		)
		if tid < 0:
			return _fail_from_state("扣繳立項工程規費失敗")

	var bo_ids: Dictionary = {}
	var rec_init: Dictionary = {}
	var bo_rec_init: Dictionary = {}
	var dir_rec_init: Dictionary = {}
	for gid_v in mat_keys:
		var gid: String = String(gid_v)
		var req_q: int = int(req_raw_map[gid])
		rec_init[gid] = 0
		bo_rec_init[gid] = 0
		dir_rec_init[gid] = 0
		var bo: Dictionary = bo_book.create_order(
			sponsor.duplicate(),
			BuyOrders.PURPOSE_CONSTRUCTION,
			project_id,
			gid,
			req_q,
			init_prices[gid],
			int(_config["buy_order_priority_rank"]),
			round_idx,
			null,
			null,
			_config["buy_order_market_premium_multiplier"],
			null
		)
		if bo.is_empty():
			return _fail_from_state("掛出港務工程建材急單失敗：%s" % gid)
		bo_ids[gid] = String(bo["order_id"])

	_next_project_seq = seq + 1
	var proj: Dictionary = {
		"project_id": project_id,
		"city_id": city_id,
		"project_type": project_type,
		"display_name_zh": String(spec["display_name_zh"]),
		"sponsor_account": sponsor.duplicate(),
		"status": STATUS_GATHERING_MATERIALS,
		"created_seq": seq,
		"created_day": round_idx,
		"gathering_started_day": round_idx,
		"building_started_day": -1,
		"completed_day": -1,
		"cash_fee_raw": fee_raw,
		"build_days": int(spec["build_days"]),
		"remaining_build_days": int(spec["build_days"]),
		"required_raw": req_raw_map.duplicate(true),
		"received_raw": rec_init,
		"buy_order_received_raw": bo_rec_init,
		"direct_supply_received_raw": dir_rec_init,
		"direct_supply_cost_raw": 0,
		"buy_order_ids_by_good": bo_ids,
		"has_escalated": false,
	}
	_projects[project_id] = proj
	if not _projects_by_city.has(city_id):
		_projects_by_city[city_id] = []
	(_projects_by_city[city_id] as Array).append(project_id)

	var events: Array = []
	if fee_raw > 0:
		events.append({
			"kind": Accounting.EVENT_CONSTRUCTION_CASH,
			"owner_account": sponsor.duplicate(),
			"cash_cost_raw": fee_raw,
			"is_housing_construction": false,
		})

	return {
		"ok": true,
		"project": proj.duplicate(true),
		"accounting_events": events,
	}


func receive_buy_order_delivery(
		project_id: String,
		good_id: String,
		qty_raw: int,
		current_day: int) -> Dictionary:
	Int128Math.clear_error()
	if not _projects.has(project_id):
		return _fail_res(ERR_KEY, "找不到港務工程：%s" % project_id)
	var proj: Dictionary = _projects[project_id]
	if String(proj["status"]) != STATUS_GATHERING_MATERIALS:
		return _fail_res(ERR_VALUE, "港務工程非籌料狀態")
	if qty_raw <= 0:
		return _fail_res(ERR_VALUE, "交貨數量必須大於零")
	var rem_q: int = _remaining_raw_of(proj, good_id)
	if qty_raw > rem_q:
		return _fail_res(ERR_VALUE, "交貨數量超過工程所需餘量")

	var rec_map: Dictionary = proj["received_raw"]
	var bo_rec_map: Dictionary = proj["buy_order_received_raw"]
	rec_map[good_id] = int(rec_map.get(good_id, 0)) + qty_raw
	bo_rec_map[good_id] = int(bo_rec_map.get(good_id, 0)) + qty_raw

	# 勿在此 cancel_order：buy_orders.gd 會在 callback 返回後立即呼叫 reduce_order 扣減至 0 並自動撤單。
	if _remaining_raw_of(proj, good_id) == 0:
		(proj["buy_order_ids_by_good"] as Dictionary).erase(good_id)

	if _is_materials_complete(proj):
		proj["status"] = STATUS_BUILDING
		proj["building_started_day"] = current_day
		(proj["buy_order_ids_by_good"] as Dictionary).clear()

	return {
		"ok": true,
		"project": proj.duplicate(true),
	}


func _apply_direct_supply(
		world_ctx: Dictionary,
		proj: Dictionary,
		good_id: String,
		supply_raw: int,
		acct_cost_raw: int) -> Dictionary:
	var city_id: String = String(proj["city_id"])
	var cities: Dictionary = world_ctx["cities"]
	var port_ctx: Dictionary = cities[city_id]
	var bo_book: BuyOrders = port_ctx["buy_order_book"]

	var rec_map: Dictionary = proj["received_raw"]
	var dir_map: Dictionary = proj["direct_supply_received_raw"]
	rec_map[good_id] = int(rec_map.get(good_id, 0)) + supply_raw
	dir_map[good_id] = int(dir_map.get(good_id, 0)) + supply_raw
	proj["direct_supply_cost_raw"] = int(proj["direct_supply_cost_raw"]) + acct_cost_raw

	var bo_ids: Dictionary = proj["buy_order_ids_by_good"]
	if bo_ids.has(good_id):
		var bo_id: String = String(bo_ids[good_id])
		if bo_book.has_order(bo_id):
			var bo: Dictionary = bo_book.get_order(bo_id)
			var bo_rem: int = int(bo.get("remaining_qty_raw", 0))
			var red_q: int = mini(supply_raw, bo_rem)
			if red_q > 0:
				var red_res: Dictionary = bo_book.reduce_order(bo_id, red_q)
				if not bool(red_res.get("ok", false)):
					return _fail_res(ERR_VALUE, "扣減港務工程急單失敗")
				if red_res.get("order", null) == null:
					bo_ids.erase(good_id)
			else:
				bo_book.cancel_order(bo_id)
				bo_ids.erase(good_id)
		else:
			bo_ids.erase(good_id)

	var city_sims: Dictionary = world_ctx.get("city_sims", {})
	if city_sims.has(city_id):
		(city_sims[city_id] as Object).call("record_pending_construction_consumed", good_id, supply_raw)

	if _is_materials_complete(proj):
		proj["status"] = STATUS_BUILDING
		proj["building_started_day"] = int(world_ctx.get("active_round_index", 1))
		for rem_gid_v in bo_ids.keys():
			var rem_bo_id: String = String(bo_ids[rem_gid_v])
			if bo_book.has_order(rem_bo_id):
				bo_book.cancel_order(rem_bo_id)
		bo_ids.clear()

	var events: Array = [{
		"kind": Accounting.EVENT_CONSTRUCTION_MATERIAL_PULL,
		"owner_account": (proj["sponsor_account"] as Array).duplicate(),
		"material_cost_raw": acct_cost_raw,
		"is_housing_construction": false,
	}]
	return {"ok": true, "accounting_events": events}


func supply_materials_from_fleet(
		world_ctx: Dictionary,
		project_id: String,
		fleet_id: String,
		good_id: String,
		max_qty_raw: int) -> Dictionary:
	Int128Math.clear_error()
	if max_qty_raw <= 0:
		return _fail_res(ERR_VALUE, "投料數量必須大於零")
	if not _projects.has(project_id):
		return _fail_res(ERR_KEY, "找不到港務工程：%s" % project_id)
	var proj: Dictionary = _projects[project_id]
	if String(proj["status"]) != STATUS_GATHERING_MATERIALS:
		return _fail_res(ERR_VALUE, "工程已完成籌料或非籌料階段")
	var rem_q: int = _remaining_raw_of(proj, good_id)
	if rem_q <= 0:
		return _fail_res(ERR_VALUE, "本工程無須再補入 %s" % good_id)

	var fl_reg: Fleet.FleetRegistry = world_ctx["fleet_registry"]
	var fl: Fleet.FleetInstance = fl_reg.get_fleet(fleet_id)
	if fl == null:
		return _fail_res(ERR_KEY, "找不到船隊：%s" % fleet_id)
	if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null or String(fl.current_port_id) != String(proj["city_id"]):
		return _fail_res(ERR_NOT_DOCKED, "船隊須停泊於工程所在港口方可直接投料")
	var cur_tick: int = int(world_ctx.get("current_tick", 0))
	if fl.is_repairing(cur_tick):
		return _fail_res(ERR_REPAIR_IN_PROGRESS, "進塢大修中之船隊不可進行貨物調撥投料")
	var treasury_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY]
	if String((proj["sponsor_account"] as Array)[ACCT_TYPE_POS]) == treasury_type:
		return _fail_res(ERR_PERMISSION, "公私分離規定：市政公庫出資之港務工程禁止以私人船艙或商棧免稅直投，請走本港市場急單公開交易供料")
	if not _acct_eq(fl.owner_account_ref, proj["sponsor_account"]):
		return _fail_res(ERR_PERMISSION, "船隊所屬商號與工程立項出資方不符")

	var avail_q: int = fl.cargo_hold.quantity_of(good_id)
	if avail_q <= 0:
		return _fail_res(ERR_INSUFFICIENT_STOCK, "船艙內無此建材可投料")
	var supply_q: int = mini(max_qty_raw, mini(rem_q, avail_q))
	if supply_q <= 0:
		return _fail_res(ERR_VALUE, "可投料數量為零")

	var wd: Array = fl.cargo_hold.withdraw_with_ex_tax(good_id, supply_q)
	if wd.is_empty():
		return _fail_from_state("自船艙扣料失敗")
	var biz_cost: int = int(wd[0])
	var ex_tax_cost: int = int(wd[1])

	var ap: Dictionary = _apply_direct_supply(world_ctx, proj, good_id, supply_q, ex_tax_cost)
	if not bool(ap.get("ok", false)):
		return ap
	return {
		"ok": true,
		"source_kind": "fleet",
		"fleet_id": fleet_id,
		"good_id": good_id,
		"supplied_qty_raw": supply_q,
		"biz_cost_raw": biz_cost,
		"accounting_cost_raw": ex_tax_cost,
		"project": proj.duplicate(true),
		"accounting_events": ap["accounting_events"],
	}


func _resolve_owner_warehouse(world_ctx: Dictionary, city_id: String, owner_acct: Array) -> Variant:
	var o_type: String = String(owner_acct[ACCT_TYPE_POS])
	var o_ent: String = String(owner_acct[ACCT_ENTITY_POS])
	var player_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	if o_type == player_type and world_ctx.has("get_player_warehouse"):
		var cb: Callable = world_ctx["get_player_warehouse"]
		if cb.is_valid():
			return cb.call(city_id, o_ent)
	var cities: Dictionary = world_ctx.get("cities", {})
	if cities.has(city_id):
		var c_ctx: Dictionary = cities[city_id]
		var c_wh: Variant = c_ctx.get("city_warehouse", null)
		if c_wh is Warehouse:
			var wh_obj: Warehouse = c_wh
			if wh_obj.owner_type == WH_OWNER_CITY and o_type == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY]:
				return wh_obj
	var wh_map: Dictionary = world_ctx.get("warehouses", {})
	for wh_v in wh_map.values():
		var w: Warehouse = wh_v
		if w.city_id != city_id:
			continue
		if o_type == player_type and w.owner_type == WH_OWNER_PLAYER and w.owner_id == o_ent:
			return w
	return null


func supply_materials_from_warehouse(
		world_ctx: Dictionary,
		project_id: String,
		owner_account: Variant,
		good_id: String,
		max_qty_raw: int) -> Dictionary:
	Int128Math.clear_error()
	if max_qty_raw <= 0:
		return _fail_res(ERR_VALUE, "投料數量必須大於零")
	var owner_ref: Array = _copy_acct_ref(owner_account)
	if owner_ref.is_empty():
		return _fail_res(ERR_TYPE, "業主帳戶格式不合法")
	if not _projects.has(project_id):
		return _fail_res(ERR_KEY, "找不到港務工程：%s" % project_id)
	var proj: Dictionary = _projects[project_id]
	if String(proj["status"]) != STATUS_GATHERING_MATERIALS:
		return _fail_res(ERR_VALUE, "工程已完成籌料或非籌料階段")
	var treasury_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY]
	if String((proj["sponsor_account"] as Array)[ACCT_TYPE_POS]) == treasury_type:
		return _fail_res(ERR_PERMISSION, "公私分離規定：市政公庫出資之港務工程禁止以私人船艙或商棧免稅直投，請走本港市場急單公開交易供料")
	if not _acct_eq(owner_ref, proj["sponsor_account"]):
		return _fail_res(ERR_PERMISSION, "商棧所屬業主與工程立項出資方不符")
	var rem_q: int = _remaining_raw_of(proj, good_id)
	if rem_q <= 0:
		return _fail_res(ERR_VALUE, "本工程無須再補入 %s" % good_id)

	var wh_v: Variant = _resolve_owner_warehouse(world_ctx, String(proj["city_id"]), owner_ref)
	if not (wh_v is Warehouse):
		return _fail_res(ERR_KEY, "於此港尚未建立商棧，無法自商棧投料")
	var wh: Warehouse = wh_v
	var avail_q: int = wh.quantity_of(good_id)
	if avail_q <= 0:
		return _fail_res(ERR_INSUFFICIENT_STOCK, "本港商棧內無此建材可投料")
	var supply_q: int = mini(max_qty_raw, mini(rem_q, avail_q))
	if supply_q <= 0:
		return _fail_res(ERR_VALUE, "可投料數量為零")

	var wd: Array = wh.withdraw_with_accounting(good_id, supply_q)
	if wd.is_empty():
		return _fail_from_state("自商棧扣料失敗")
	var biz_cost: int = int(wd[0])
	var acct_cost: int = int(wd[1])

	var ap: Dictionary = _apply_direct_supply(world_ctx, proj, good_id, supply_q, acct_cost)
	if not bool(ap.get("ok", false)):
		return ap
	return {
		"ok": true,
		"source_kind": "warehouse",
		"city_id": String(proj["city_id"]),
		"good_id": good_id,
		"supplied_qty_raw": supply_q,
		"biz_cost_raw": biz_cost,
		"accounting_cost_raw": acct_cost,
		"project": proj.duplicate(true),
		"accounting_events": ap["accounting_events"],
	}


func _compute_escalation_multiplier(gather_days: int) -> Array:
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


func _escalate_project_buy_orders(proj: Dictionary, port_ctx: Dictionary, day_index: int) -> bool:
	var bo_map: Dictionary = proj["buy_order_ids_by_good"]
	if bo_map.is_empty():
		return true
	var start_d: int = int(proj["gathering_started_day"])
	var gather_days: int = maxi(0, day_index - start_d)
	var mult: Array = _compute_escalation_multiplier(gather_days)
	if BigFrac.cmp(mult, _config["buy_order_price_multiplier"]) <= 0:
		return true

	var mkt: Market = port_ctx["market"]
	var bo_book: BuyOrders = port_ctx["buy_order_book"]
	var g_keys: Array = bo_map.keys()
	g_keys.sort()
	var triggered: bool = false
	for gid_v in g_keys:
		var gid: String = String(gid_v)
		var bo_id: String = String(bo_map[gid])
		if not bo_book.has_order(bo_id):
			continue
		var bo: Dictionary = bo_book.get_order(bo_id)
		var target_money_raw: int = Pricing.big_frac_to_money_raw(
			BigFrac.mul(_base_prices[gid], mult),
			_money_scale,
			FixedPoint.MoneyRounding.CITY_RECEIVES
		)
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
			triggered = true
	if triggered:
		proj["has_escalated"] = true
	return true


func run_daily_settlement_step(world_ctx: Dictionary, day_index: int) -> Dictionary:
	Int128Math.clear_error()
	var cities: Dictionary = world_ctx.get("cities", {})
	var ordered: Array = []
	for pid_v in _projects:
		ordered.append(_projects[pid_v])
	ordered.sort_custom(_proj_less)

	var completed_today: Array = []
	for proj_v in ordered:
		var proj: Dictionary = proj_v
		var st_s: String = String(proj["status"])
		var city_id: String = String(proj["city_id"])
		if st_s == STATUS_GATHERING_MATERIALS:
			if cities.has(city_id):
				if not _escalate_project_buy_orders(proj, cities[city_id], day_index):
					return _fail_from_state("港務工程急單追價失敗")
		elif st_s == STATUS_BUILDING:
			# 料齊轉施工當日不倒數，自次日起算第 1 天工期（對齊 shipbuilding.gd）。
			if day_index <= int(proj["building_started_day"]):
				continue
			var next_days: int = maxi(0, int(proj["remaining_build_days"]) - 1)
			proj["remaining_build_days"] = next_days
			if next_days == 0:
				var pt: String = String(proj["project_type"])
				var spec: Dictionary = _project_specs[pt]
				if pt == TYPE_HARBOR_DREDGE:
					var dredge_cb: Variant = world_ctx.get("upgrade_harbor_to_deep", null)
					if dredge_cb is Callable and (dredge_cb as Callable).is_valid():
						var d_res: Dictionary = (dredge_cb as Callable).call(city_id)
						if not bool(d_res.get("ok", false)):
							return _fail_res(ERR_VALUE, "港道疏浚竣工升級失敗：%s" % city_id)
					else:
						var hl: Variant = world_ctx.get("harbor_lighterage_manager", null)
						if hl == null or (hl as HarborLighterage).upgrade_harbor_to_deep(city_id) == null:
							return _fail_from_state("港道疏浚竣工升級失敗：%s" % city_id)
				elif pt == TYPE_WALL_TO_INNER or pt == TYPE_WALL_TO_OUTER:
					var target_ws: int = int(spec.get("target_wall_stage", 1 if pt == TYPE_WALL_TO_INNER else 2))
					var wall_cb: Variant = world_ctx.get("upgrade_city_wall_stage", null)
					if wall_cb is Callable and (wall_cb as Callable).is_valid():
						var w_res: Dictionary = (wall_cb as Callable).call(city_id, target_ws)
						if not bool(w_res.get("ok", false)):
							return _fail_res(ERR_VALUE, "城牆築城竣工升級失敗：%s" % city_id)
				else:
					var target_tier: String = String(spec["target_shipyard_tier"])
					var sy_cb: Variant = world_ctx.get("upgrade_shipyard_tier", null)
					if sy_cb is Callable and (sy_cb as Callable).is_valid():
						var s_res: Dictionary = (sy_cb as Callable).call(city_id, target_tier)
						if not bool(s_res.get("ok", false)):
							return _fail_res(ERR_VALUE, "船廠擴建竣工升級失敗：%s" % city_id)
					else:
						var sb: Variant = world_ctx.get("shipbuilding_manager", null)
						if sb == null or (sb as Shipbuilding).upgrade_tier(city_id, target_tier).is_empty():
							return _fail_from_state("船廠擴建竣工升級失敗：%s" % city_id)
				proj["status"] = STATUS_COMPLETED
				proj["completed_day"] = day_index
				var ev: Dictionary = {
					"project_id": String(proj["project_id"]),
					"city_id": city_id,
					"project_type": pt,
					"display_name_zh": String(proj["display_name_zh"]),
					"sponsor_account": (proj["sponsor_account"] as Array).duplicate(),
					"completed_day": day_index,
				}
				_completed_events.append(ev)
				completed_today.append(ev.duplicate(true))

	return {
		"ok": true,
		"completed_projects": completed_today,
		"completed_today": completed_today,
	}


func export_save_state() -> Dictionary:
	return {
		"projects": _projects.duplicate(true),
		"projects_by_city": _projects_by_city.duplicate(true),
		"next_project_seq": _next_project_seq,
		"completed_events": _completed_events.duplicate(true),
	}


func restore_save_state(st_v: Variant) -> Dictionary:
	if st_v == null or not (st_v is Dictionary) or (st_v as Dictionary).is_empty():
		_projects = {}
		_projects_by_city = {}
		_next_project_seq = INITIAL_SEQ
		_completed_events = []
		return {"ok": true}
	var st: Dictionary = st_v
	_projects = (st.get("projects", {}) as Dictionary).duplicate(true)
	_projects_by_city = (st.get("projects_by_city", {}) as Dictionary).duplicate(true)
	_next_project_seq = int(st.get("next_project_seq", INITIAL_SEQ))
	_completed_events = (st.get("completed_events", []) as Array).duplicate(true)
	return {"ok": true}
