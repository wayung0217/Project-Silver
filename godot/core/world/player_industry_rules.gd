extends RefCounted
## M7-2 玩家商棧、營建調產與自動航線純整數規則設定載入器。
##
## 職責：
##   1. 以 StrictJson（allow_json_float = false）載入 godot/config/m7_m72_rules.json；
##   2. 嚴格校驗外港商棧一次性開辦費、六檔工坊產能白名單與自動航線預設常數；
##   3. 全程 100% 零 float、零硬編碼遊戲數值。

const RepoPaths = preload("res://core/io/repo_paths.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const Int128Math = preload("res://core/num/int128_math.gd")

const DEFAULT_CONFIG_RES_PATH: String = "res://config/m7_m72_rules.json"
const DEFAULT_CONFIG_REL_PATH: String = "godot/config/m7_m72_rules.json"

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"

const EXPECTED_SCHEMA_VERSION: int = 1
const EXPECTED_CAPACITY_TIER_COUNT: int = 6
const PCT_MIN: int = 0
const PCT_MAX: int = 100
const MIN_FEE_TAELS: int = 0
const MIN_LOG_CAP: int = 1


static func _fail_res(err_code: String, msg: String) -> Dictionary:
	Int128Math._fail(err_code)
	return {"ok": false, "error": msg}


static func resolve_config_path(config_path: String = "") -> String:
	if not config_path.is_empty():
		return config_path
	if FileAccess.file_exists(DEFAULT_CONFIG_RES_PATH):
		return DEFAULT_CONFIG_RES_PATH
	return RepoPaths.resolve(DEFAULT_CONFIG_REL_PATH)


static func load_config(config_path: String = "") -> Dictionary:
	Int128Math.clear_error()
	var path: String = resolve_config_path(config_path)
	if path.is_empty() or not FileAccess.file_exists(path):
		return _fail_res(ERR_KEY, "找不到 M7-2 規則設定檔：%s" % DEFAULT_CONFIG_REL_PATH)
	var fh: FileAccess = FileAccess.open(path, FileAccess.READ)
	if fh == null:
		return _fail_res(ERR_KEY, "無法開啟 M7-2 規則設定檔：%s" % path)
	var txt: String = fh.get_as_text()
	fh.close()
	if txt.is_empty():
		return _fail_res(ERR_VALUE, "M7-2 規則設定檔為空：%s" % path)
	var pr: Dictionary = StrictJson.parse(txt, false)
	if not bool(pr.get("ok", false)):
		return _fail_res(ERR_VALUE, "M7-2 規則設定檔 JSON 解析失敗：%s" % String(pr.get("error", "")))
	return parse_config(pr["value"])


static func parse_config(raw_v: Variant) -> Dictionary:
	Int128Math.clear_error()
	if not (raw_v is Dictionary):
		return _fail_res(ERR_TYPE, "M7-2 規則設定必須為物件")
	var raw: Dictionary = raw_v
	if bool(raw.get("_parsed", false)):
		return {"ok": true, "config": raw.duplicate(true)}

	for req in [
		"schema_version",
		"outport_warehouse_establish_fee_taels",
		"player_workshop_capacity_tiers_pct",
		"player_workshop_ignore_ai_cooldown",
		"auto_route",
	]:
		if not raw.has(req):
			return _fail_res(ERR_KEY, "M7-2 規則設定缺少欄位：%s" % req)

	if typeof(raw["schema_version"]) != TYPE_INT \
			or typeof(raw["outport_warehouse_establish_fee_taels"]) != TYPE_INT:
		return _fail_res(ERR_TYPE, "M7-2 規則整數欄位型別錯誤")
	if typeof(raw["player_workshop_ignore_ai_cooldown"]) != TYPE_BOOL:
		return _fail_res(ERR_TYPE, "player_workshop_ignore_ai_cooldown 必須為布林值")
	if int(raw["schema_version"]) != EXPECTED_SCHEMA_VERSION:
		return _fail_res(ERR_VALUE, "M7-2 規則 schema_version 不符")

	var fee_taels: int = int(raw["outport_warehouse_establish_fee_taels"])
	if fee_taels < MIN_FEE_TAELS:
		return _fail_res(ERR_VALUE, "outport_warehouse_establish_fee_taels 不可為負")

	if not (raw["player_workshop_capacity_tiers_pct"] is Array):
		return _fail_res(ERR_TYPE, "player_workshop_capacity_tiers_pct 必須為陣列")
	var raw_tiers: Array = raw["player_workshop_capacity_tiers_pct"]
	if raw_tiers.size() != EXPECTED_CAPACITY_TIER_COUNT:
		return _fail_res(ERR_VALUE, "工坊產能檔位數量必須為 6 檔")
	var parsed_tiers: PackedInt64Array = PackedInt64Array()
	var seen_tiers: Dictionary = {}
	for t_v in raw_tiers:
		if typeof(t_v) != TYPE_INT:
			return _fail_res(ERR_TYPE, "工坊產能檔位必須為純整數")
		var pct: int = int(t_v)
		if pct < PCT_MIN or pct > PCT_MAX or seen_tiers.has(pct):
			return _fail_res(ERR_VALUE, "工坊產能檔位數值不合法或重複：%d" % pct)
		seen_tiers[pct] = true
		parsed_tiers.append(pct)

	if not (raw["auto_route"] is Dictionary):
		return _fail_res(ERR_TYPE, "auto_route 設定必須為物件")
	var raw_ar: Dictionary = raw["auto_route"]
	for ar_req in [
		"default_name_template",
		"default_repair_threshold_pct",
		"default_repair_target_pct",
		"max_recent_logs",
	]:
		if not raw_ar.has(ar_req):
			return _fail_res(ERR_KEY, "auto_route 設定缺少欄位：%s" % ar_req)
	if typeof(raw_ar["default_name_template"]) != TYPE_STRING:
		return _fail_res(ERR_TYPE, "default_name_template 必須為字串")
	var tpl: String = String(raw_ar["default_name_template"]).strip_edges()
	if tpl.is_empty():
		return _fail_res(ERR_VALUE, "default_name_template 不可為空")
	if typeof(raw_ar["default_repair_threshold_pct"]) != TYPE_INT \
			or typeof(raw_ar["default_repair_target_pct"]) != TYPE_INT \
			or typeof(raw_ar["max_recent_logs"]) != TYPE_INT:
		return _fail_res(ERR_TYPE, "auto_route 整數設定型別錯誤")
	var thr_pct: int = int(raw_ar["default_repair_threshold_pct"])
	var tgt_pct: int = int(raw_ar["default_repair_target_pct"])
	var max_logs: int = int(raw_ar["max_recent_logs"])
	if thr_pct < PCT_MIN or thr_pct > PCT_MAX or tgt_pct < thr_pct or tgt_pct > PCT_MAX or max_logs < MIN_LOG_CAP:
		return _fail_res(ERR_VALUE, "auto_route 百分比或日誌上限超出範圍")

	var min_margin_bps: int = int(raw_ar.get("default_min_margin_bps", 500))
	if min_margin_bps < 0 or min_margin_bps > 100000:
		return _fail_res(ERR_VALUE, "default_min_margin_bps 超出範圍")
	var crew_mode: String = String(raw_ar.get("default_crew_refill_mode", "min_crew"))
	if crew_mode != "none" and crew_mode != "min_crew" and crew_mode != "max_crew":
		return _fail_res(ERR_VALUE, "default_crew_refill_mode 不合法：%s" % crew_mode)
	var auto_armory: bool = bool(raw_ar.get("default_auto_refill_armory", false))
	var armory_max_px: int = int(raw_ar.get("default_armory_max_price_raw", 9000))
	if armory_max_px < 0:
		return _fail_res(ERR_VALUE, "default_armory_max_price_raw 不可為負")
	var empty_thr: int = int(raw_ar.get("default_empty_loop_pause_threshold", 2))
	if empty_thr < 1:
		return _fail_res(ERR_VALUE, "default_empty_loop_pause_threshold 須 >= 1")
	var auto_pause_empty: bool = false
	if raw_ar.has("default_auto_pause_on_empty_loops"):
		if typeof(raw_ar["default_auto_pause_on_empty_loops"]) != TYPE_BOOL:
			return _fail_res(ERR_TYPE, "default_auto_pause_on_empty_loops 必須為布林值")
		auto_pause_empty = bool(raw_ar["default_auto_pause_on_empty_loops"])
	var doctrine: String = String(raw_ar.get("default_combat_doctrine", "escort_screen_retreat"))
	if doctrine != "escort_screen_retreat" and doctrine != "armed_engage" and doctrine != "ransom_parley":
		return _fail_res(ERR_VALUE, "default_combat_doctrine 不合法：%s" % doctrine)
	var cash_floor_raw: int = int(raw_ar.get("default_account_cash_reserve_floor_raw", 0))
	if cash_floor_raw < 0:
		return _fail_res(ERR_VALUE, "default_account_cash_reserve_floor_raw 不可為負")

	var fallback_speed: int = 12
	if raw.has("broker_guild"):
		if not (raw["broker_guild"] is Dictionary):
			return _fail_res(ERR_TYPE, "broker_guild 設定必須為物件")
		var raw_bg: Dictionary = raw["broker_guild"]
		if raw_bg.has("fallback_daily_speed_grids"):
			if typeof(raw_bg["fallback_daily_speed_grids"]) != TYPE_INT:
				return _fail_res(ERR_TYPE, "fallback_daily_speed_grids 必須為純整數")
			fallback_speed = int(raw_bg["fallback_daily_speed_grids"])
			if fallback_speed < 1:
				return _fail_res(ERR_VALUE, "fallback_daily_speed_grids 須 >= 1")

	var tier_arr: Array = []
	for pct in parsed_tiers:
		tier_arr.append(int(pct))

	return {
		"ok": true,
		"config": {
			"_parsed": true,
			"schema_version": int(raw["schema_version"]),
			"outport_warehouse_establish_fee_taels": fee_taels,
			"player_workshop_capacity_tiers_pct": tier_arr,
			"player_workshop_ignore_ai_cooldown": bool(raw["player_workshop_ignore_ai_cooldown"]),
			"auto_route": {
				"default_name_template": tpl,
				"default_repair_threshold_pct": thr_pct,
				"default_repair_target_pct": tgt_pct,
				"max_recent_logs": max_logs,
				"default_min_margin_bps": min_margin_bps,
				"default_crew_refill_mode": crew_mode,
				"default_auto_refill_armory": auto_armory,
				"default_armory_max_price_raw": armory_max_px,
				"default_empty_loop_pause_threshold": empty_thr,
				"default_auto_pause_on_empty_loops": auto_pause_empty,
				"default_combat_doctrine": doctrine,
				"default_account_cash_reserve_floor_raw": cash_floor_raw,
			},
			"broker_guild": {
				"fallback_daily_speed_grids": fallback_speed,
			},
		},
	}


static func fee_raw(cfg: Dictionary, money_scale: int) -> int:
	return int(cfg.get("outport_warehouse_establish_fee_taels", 0)) * money_scale
