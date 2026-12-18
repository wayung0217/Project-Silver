extends RefCounted
## M7-3 市政公庫捐輸、月度盈餘上貢、市長競選與兩大施政純整數規則載入器。
##
## 職責：
##   1. 以 StrictJson（allow_json_float = false）載入 godot/config/m7_m73_rules.json；
##   2. 嚴格校驗捐輸檔位、市政貢獻／聲望權重、月度上貢、選舉任期與市長調稅／公庫底線；
##   3. 全程 100% 零 float、零硬編碼遊戲數值。

const RepoPaths = preload("res://core/io/repo_paths.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const Int128Math = preload("res://core/num/int128_math.gd")

const DEFAULT_CONFIG_RES_PATH: String = "res://config/m7_m73_rules.json"
const DEFAULT_CONFIG_REL_PATH: String = "godot/config/m7_m73_rules.json"

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"

const EXPECTED_SCHEMA_VERSION: int = 1
const PCT_MIN: int = 0
const PCT_MAX: int = 100
const MIN_POSITIVE_DEN: int = 1
const MIN_LOG_CAP: int = 1
const BASE_RANK_LEVEL: int = 1
const BASE_RANK_MIN_POINTS: int = 0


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
		return _fail_res(ERR_KEY, "找不到 M7-3 市政規則設定檔：%s" % DEFAULT_CONFIG_REL_PATH)
	var fh: FileAccess = FileAccess.open(path, FileAccess.READ)
	if fh == null:
		return _fail_res(ERR_KEY, "無法開啟 M7-3 市政規則設定檔：%s" % path)
	var txt: String = fh.get_as_text()
	fh.close()
	if txt.is_empty():
		return _fail_res(ERR_VALUE, "M7-3 市政規則設定檔為空：%s" % path)
	var pr: Dictionary = StrictJson.parse(txt, false)
	if not bool(pr.get("ok", false)):
		return _fail_res(ERR_VALUE, "M7-3 市政規則設定檔 JSON 解析失敗：%s" % String(pr.get("error", "")))
	return parse_config(pr["value"])


static func _require_int_field(d: Dictionary, key: String, min_val: int, ctx: String) -> Dictionary:
	if not d.has(key):
		return _fail_res(ERR_KEY, "%s 缺少欄位：%s" % [ctx, key])
	var v: Variant = d[key]
	if typeof(v) != TYPE_INT:
		return _fail_res(ERR_TYPE, "%s.%s 必須為純整數" % [ctx, key])
	var iv: int = int(v)
	if iv < min_val:
		return _fail_res(ERR_VALUE, "%s.%s 不可小於 %d" % [ctx, key, min_val])
	return {"ok": true, "value": iv}


static func parse_config(raw_v: Variant) -> Dictionary:
	Int128Math.clear_error()
	if not (raw_v is Dictionary):
		return _fail_res(ERR_TYPE, "M7-3 市政規則設定必須為物件")
	var raw: Dictionary = raw_v
	if bool(raw.get("_parsed", false)):
		return {"ok": true, "config": raw.duplicate(true)}

	var sv_r: Dictionary = _require_int_field(raw, "schema_version", EXPECTED_SCHEMA_VERSION, "m7_m73_rules")
	if not bool(sv_r.get("ok", false)):
		return sv_r
	if int(sv_r["value"]) != EXPECTED_SCHEMA_VERSION:
		return _fail_res(ERR_VALUE, "M7-3 市政規則 schema_version 不符")

	if not raw.has("donation_tiers_taels") or not (raw["donation_tiers_taels"] is Array):
		return _fail_res(ERR_TYPE, "donation_tiers_taels 必須為整數陣列")
	var tiers_out: Array = []
	var seen_tiers: Dictionary = {}
	for tv in (raw["donation_tiers_taels"] as Array):
		if typeof(tv) != TYPE_INT or int(tv) <= 0:
			return _fail_res(ERR_VALUE, "donation_tiers_taels 元素必須為正整數")
		var ti: int = int(tv)
		if seen_tiers.has(ti):
			return _fail_res(ERR_VALUE, "donation_tiers_taels 不可重複：%d" % ti)
		seen_tiers[ti] = true
		tiers_out.append(ti)
	if tiers_out.is_empty():
		return _fail_res(ERR_VALUE, "donation_tiers_taels 不可為空")
	tiers_out.sort()

	if not raw.has("contribution_weights") or not (raw["contribution_weights"] is Dictionary):
		return _fail_res(ERR_TYPE, "contribution_weights 必須為物件")
	var cw_in: Dictionary = raw["contribution_weights"]
	var cw_out: Dictionary = {}
	for pair_def in [
		["per_donation_taels", MIN_POSITIVE_DEN],
		["donation_points", 0],
		["per_trade_tax_taels", MIN_POSITIVE_DEN],
		["trade_tax_points", 0],
		["per_land_rent_taels", MIN_POSITIVE_DEN],
		["land_rent_points", 0],
		["per_housing_building_points", 0],
		["per_workshop_building_points", 0],
		["mayor_project_completion_points", 0],
	]:
		var pd: Array = pair_def
		var fr: Dictionary = _require_int_field(cw_in, String(pd[0]), int(pd[1]), "contribution_weights")
		if not bool(fr.get("ok", false)):
			return fr
		cw_out[String(pd[0])] = int(fr["value"])

	if not raw.has("prestige") or not (raw["prestige"] is Dictionary):
		return _fail_res(ERR_TYPE, "prestige 必須為物件")
	var pr_in: Dictionary = raw["prestige"]
	var pcp_r: Dictionary = _require_int_field(pr_in, "per_contribution_point", 0, "prestige")
	if not bool(pcp_r.get("ok", false)):
		return pcp_r
	var mob_r: Dictionary = _require_int_field(pr_in, "mayor_office_bonus_points", 0, "prestige")
	if not bool(mob_r.get("ok", false)):
		return mob_r
	if not pr_in.has("ranks") or not (pr_in["ranks"] is Array):
		return _fail_res(ERR_TYPE, "prestige.ranks 必須為陣列")
	var ranks_out: Array = []
	var prev_min_pts: int = -1
	for rv in (pr_in["ranks"] as Array):
		if not (rv is Dictionary):
			return _fail_res(ERR_TYPE, "prestige.ranks 元素必須為物件")
		var rd: Dictionary = rv
		var lvl_r: Dictionary = _require_int_field(rd, "level", BASE_RANK_LEVEL, "prestige.ranks")
		if not bool(lvl_r.get("ok", false)):
			return lvl_r
		var min_r: Dictionary = _require_int_field(rd, "min_points", BASE_RANK_MIN_POINTS, "prestige.ranks")
		if not bool(min_r.get("ok", false)):
			return min_r
		if not rd.has("title_zh") or typeof(rd["title_zh"]) != TYPE_STRING:
			return _fail_res(ERR_TYPE, "prestige.ranks.title_zh 必須為字串")
		var t_s: String = String(rd["title_zh"]).strip_edges()
		if t_s.is_empty():
			return _fail_res(ERR_VALUE, "prestige.ranks.title_zh 不可為空")
		var mp: int = int(min_r["value"])
		if mp <= prev_min_pts:
			return _fail_res(ERR_VALUE, "prestige.ranks min_points 必須嚴格遞增")
		prev_min_pts = mp
		ranks_out.append({
			"level": int(lvl_r["value"]),
			"min_points": mp,
			"title_zh": t_s,
		})
	if ranks_out.is_empty() or int((ranks_out[0] as Dictionary)["min_points"]) != BASE_RANK_MIN_POINTS:
		return _fail_res(ERR_VALUE, "prestige.ranks 首階 min_points 必須為 0")

	if not raw.has("monthly_tribute") or not (raw["monthly_tribute"] is Dictionary):
		return _fail_res(ERR_TYPE, "monthly_tribute 必須為物件")
	var mt_in: Dictionary = raw["monthly_tribute"]
	var mt_iv: Dictionary = _require_int_field(mt_in, "interval_days", MIN_POSITIVE_DEN, "monthly_tribute")
	if not bool(mt_iv.get("ok", false)):
		return mt_iv
	var mt_fl: Dictionary = _require_int_field(mt_in, "treasury_reserve_floor_taels", 0, "monthly_tribute")
	if not bool(mt_fl.get("ok", false)):
		return mt_fl
	var mt_pct: Dictionary = _require_int_field(mt_in, "surplus_tribute_pct", PCT_MIN, "monthly_tribute")
	if not bool(mt_pct.get("ok", false)):
		return mt_pct
	if int(mt_pct["value"]) > PCT_MAX:
		return _fail_res(ERR_VALUE, "monthly_tribute.surplus_tribute_pct 不可超過 100")
	var mt_cap: Dictionary = _require_int_field(mt_in, "max_recent_records", MIN_LOG_CAP, "monthly_tribute")
	if not bool(mt_cap.get("ok", false)):
		return mt_cap

	if not raw.has("mayor_election") or not (raw["mayor_election"] is Dictionary):
		return _fail_res(ERR_TYPE, "mayor_election 必須為物件")
	var me_in: Dictionary = raw["mayor_election"]
	var me_min: Dictionary = _require_int_field(me_in, "min_city_contribution_points", 0, "mayor_election")
	if not bool(me_min.get("ok", false)):
		return me_min
	var me_vac: Dictionary = _require_int_field(me_in, "vacant_election_days", MIN_POSITIVE_DEN, "mayor_election")
	if not bool(me_vac.get("ok", false)):
		return me_vac
	var me_chg: Dictionary = _require_int_field(me_in, "challenge_election_days", MIN_POSITIVE_DEN, "mayor_election")
	if not bool(me_chg.get("ok", false)):
		return me_chg
	var me_term: Dictionary = _require_int_field(me_in, "term_days", MIN_POSITIVE_DEN, "mayor_election")
	if not bool(me_term.get("ok", false)):
		return me_term
	var me_cap: Dictionary = _require_int_field(me_in, "max_recent_records", MIN_LOG_CAP, "mayor_election")
	if not bool(me_cap.get("ok", false)):
		return me_cap

	if not raw.has("mayor_powers") or not (raw["mayor_powers"] is Dictionary):
		return _fail_res(ERR_TYPE, "mayor_powers 必須為物件")
	var mp_in: Dictionary = raw["mayor_powers"]
	var mp_fl: Dictionary = _require_int_field(mp_in, "port_project_post_fee_reserve_floor_taels", 0, "mayor_powers")
	if not bool(mp_fl.get("ok", false)):
		return mp_fl
	var mp_cd: Dictionary = _require_int_field(mp_in, "tax_rate_cooldown_days", 0, "mayor_powers")
	if not bool(mp_cd.get("ok", false)):
		return mp_cd
	if not mp_in.has("allowed_trade_tax_rates_pct") or not (mp_in["allowed_trade_tax_rates_pct"] is Array):
		return _fail_res(ERR_TYPE, "mayor_powers.allowed_trade_tax_rates_pct 必須為整數陣列")
	var tax_pcts: Array = []
	var seen_tax: Dictionary = {}
	for tp_v in (mp_in["allowed_trade_tax_rates_pct"] as Array):
		if typeof(tp_v) != TYPE_INT:
			return _fail_res(ERR_TYPE, "allowed_trade_tax_rates_pct 元素必須為純整數")
		var tpi: int = int(tp_v)
		if tpi < PCT_MIN or tpi > PCT_MAX or seen_tax.has(tpi):
			return _fail_res(ERR_VALUE, "allowed_trade_tax_rates_pct 稅率不合法或重複：%d" % tpi)
		seen_tax[tpi] = true
		tax_pcts.append(tpi)
	if tax_pcts.is_empty():
		return _fail_res(ERR_VALUE, "allowed_trade_tax_rates_pct 不可為空")
	tax_pcts.sort()

	return {
		"ok": true,
		"config": {
			"_parsed": true,
			"schema_version": EXPECTED_SCHEMA_VERSION,
			"donation_tiers_taels": tiers_out,
			"contribution_weights": cw_out,
			"prestige": {
				"per_contribution_point": int(pcp_r["value"]),
				"mayor_office_bonus_points": int(mob_r["value"]),
				"ranks": ranks_out,
			},
			"monthly_tribute": {
				"interval_days": int(mt_iv["value"]),
				"treasury_reserve_floor_taels": int(mt_fl["value"]),
				"surplus_tribute_pct": int(mt_pct["value"]),
				"max_recent_records": int(mt_cap["value"]),
			},
			"mayor_election": {
				"min_city_contribution_points": int(me_min["value"]),
				"vacant_election_days": int(me_vac["value"]),
				"challenge_election_days": int(me_chg["value"]),
				"term_days": int(me_term["value"]),
				"max_recent_records": int(me_cap["value"]),
			},
			"mayor_powers": {
				"port_project_post_fee_reserve_floor_taels": int(mp_fl["value"]),
				"allowed_trade_tax_rates_pct": tax_pcts,
				"tax_rate_cooldown_days": int(mp_cd["value"]),
			},
		},
	}
