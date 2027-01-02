extends RefCounted
## M7-3 市政治理、捐輸貢獻、商號聲望、月度盈餘上貢政權與市長競選／施政管理器（Layer 7）。
##
## 職責（100% 零 float、零硬編碼、無循環 preload）：
##   1. 增量掃描 Ledger（TRADE_TAX / LAND_RENT / EXT_CATEGORY_MUNICIPAL_DONATION）統計各港貢獻度；
##   2. 維護玩家商號總聲望（嚴禁從 CITY_TREASURY -> GOV 上貢取得私人聲望）；
##   3. 管理外港設棧捐輸、30 日自動公庫盈餘上貢政權、市長競選排程與任期更迭；
##   4. 執行市長兩大施政（核定貿易稅率、公庫出資港務工程含底線保護）；
##   5. 純整數完整序列化與 v1 舊存檔無痛向後相容。

const Int128Math = preload("res://core/num/int128_math.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const MunicipalRules = preload("res://core/world/municipal_rules.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")

const ERR_VALUE: String = "ValueError"
const ERR_TYPE: String = "TypeError"
const ERR_KEY: String = "KeyError"
const ERR_PERMISSION: String = "PermissionError"
const ERR_INSUFFICIENT_FUNDS: String = "InsufficientFundsError"
const ERR_PREREQ: String = "PrerequisiteError"
const ERR_CONSERVATION: String = "ConservationViolationError"

const PCT_DEN: int = 100
const BASIS_POINTS_DEN: int = 10000
const DEFAULT_MONEY_SCALE: int = 10000
const UNSET_DAY: int = -1
const FIRST_LEDGER_SEQ: int = 0
const ACCT_PAIR_SIZE: int = 2
const ACCT_TYPE_POS: int = 0
const ACCT_ENTITY_POS: int = 1
const KEY_SEP: String = ":"

const ENTRY_ID_POS: int = 0
const ENTRY_ROUND_POS: int = 1
const ENTRY_CAT_POS: int = 2
const ENTRY_FROM_POS: int = 3
const ENTRY_TO_POS: int = 4
const ENTRY_AMT_POS: int = 5

const MEMO_DONATION_PREFIX: String = "muni_donate:"
const MEMO_TRIBUTE_PREFIX: String = "muni_tribute:"

var _enabled: bool = false
var _rules: Dictionary = {}
var _money_scale: int = DEFAULT_MONEY_SCALE
var _last_ledger_seq: int = FIRST_LEDGER_SEQ

var _donations_raw_by_city: Dictionary = {}
var _trade_tax_raw_by_city: Dictionary = {}
var _land_rent_raw_by_city: Dictionary = {}
var _project_bonus_points_by_city: Dictionary = {}

var _mayor_terms: Dictionary = {}
var _elections: Dictionary = {}
var _tax_last_changed_day: Dictionary = {}
var _last_tribute_day: int = UNSET_DAY
var _total_tribute_by_city_raw: Dictionary = {}
var _total_tribute_by_gov_raw: Dictionary = {}
var _recent_tribute_logs: Array = []
var _recent_election_logs: Array = []


static func _fail_res(err_code: String, msg: String) -> Dictionary:
	Int128Math._fail(err_code)
	return {"ok": false, "error": err_code, "message": msg}


static func _acct_key(acct: Array) -> String:
	return "%s%s%s" % [String(acct[ACCT_TYPE_POS]), KEY_SEP, String(acct[ACCT_ENTITY_POS])]


static func _parse_acct_key(key_s: String) -> Array:
	var pos: int = key_s.find(KEY_SEP)
	if pos <= 0 or pos >= key_s.length() - 1:
		return []
	return [key_s.substr(0, pos), key_s.substr(pos + 1)]


static func _copy_acct(acct: Variant) -> Variant:
	if not (acct is Array):
		return null
	var arr: Array = acct
	if arr.size() != ACCT_PAIR_SIZE:
		return null
	return [String(arr[ACCT_TYPE_POS]), String(arr[ACCT_ENTITY_POS])]


static func _same_acct(a: Variant, b: Variant) -> bool:
	if not (a is Array) or not (b is Array):
		return false
	var aa: Array = a
	var bb: Array = b
	if aa.size() != ACCT_PAIR_SIZE or bb.size() != ACCT_PAIR_SIZE:
		return false
	return String(aa[ACCT_TYPE_POS]) == String(bb[ACCT_TYPE_POS]) \
		and String(aa[ACCT_ENTITY_POS]) == String(bb[ACCT_ENTITY_POS])


static func _find_acct_idx(led: Ledger, acct_ref: Array) -> int:
	var t_idx: int = Ledger.ACCOUNT_TYPE_VALUES.find(String(acct_ref[ACCT_TYPE_POS]))
	if t_idx < 0:
		return -1
	return led.find_account(t_idx, String(acct_ref[ACCT_ENTITY_POS]))


static func create(enabled: bool, raw_rules: Dictionary, money_scale: int) -> Dictionary:
	Int128Math.clear_error()
	if money_scale < 1:
		return _fail_res(ERR_VALUE, "money_scale 必須為正整數")
	var parsed: Dictionary = MunicipalRules.parse_config(raw_rules)
	if not bool(parsed.get("ok", false)):
		return parsed
	var mgr = new()
	mgr._enabled = enabled
	mgr._rules = parsed["config"]
	mgr._money_scale = money_scale
	return {"ok": true, "manager": mgr}


func enabled() -> bool:
	return _enabled


func rules() -> Dictionary:
	return _rules.duplicate(true)


func set_enabled(flag: bool) -> void:
	_enabled = flag


## G32A：解析當前政商風氣三檔規則（供後續市政 AI 擴充查詢；不影響既有玩家市長權限）。
static func resolve_politics_profile(world_ctx: Dictionary, politics_profile_override: Variant = null) -> Dictionary:
	var src: Variant = politics_profile_override
	if src == null:
		src = world_ctx.get("politics_profile", null)
	if src == null:
		var dir_v: Variant = world_ctx.get("rival_tycoon_director", null)
		if dir_v != null and (dir_v as Object).has_method("resolved_politics_profile"):
			src = (dir_v as Object).call("resolved_politics_profile")
	if src == null:
		var w_v: Variant = world_ctx.get("world", null)
		if w_v != null and (w_v as Object).has_method("rival_tycoon_director"):
			var dir2: Variant = (w_v as Object).call("rival_tycoon_director")
			if dir2 != null and (dir2 as Object).has_method("resolved_politics_profile"):
				src = (dir2 as Object).call("resolved_politics_profile")
	if not (src is Dictionary):
		return {
			"ai_governor_allow_tariff_hike": true,
			"ai_governor_max_workshop_land_rent_mult": "",
			"ai_governor_anti_rival_defense_enabled": true,
		}
	var sd: Dictionary = src as Dictionary
	return {
		"ai_governor_allow_tariff_hike": bool(sd.get("ai_governor_allow_tariff_hike", true)),
		"ai_governor_max_workshop_land_rent_mult": String(sd.get("ai_governor_max_workshop_land_rent_mult", "")).strip_edges(),
		"ai_governor_anti_rival_defense_enabled": bool(sd.get("ai_governor_anti_rival_defense_enabled", true)),
	}


func _add_city_acct_raw(store: Dictionary, city_id: String, acct_key: String, delta_raw: int) -> void:
	if delta_raw <= 0:
		return
	if not store.has(city_id):
		store[city_id] = {}
	var inner: Dictionary = store[city_id]
	inner[acct_key] = int(inner.get(acct_key, 0)) + delta_raw


## 增量讀取 Ledger 分錄（於任何滾動封存前調用），準確累積納稅、地租與捐輸。
func sync_ledger_contributions(ledger: Ledger, cities_map: Dictionary) -> void:
	if not _enabled or ledger == null or cities_map.is_empty():
		return
	var acct_to_city: Dictionary = {}
	for cid_v in cities_map:
		var cid: String = String(cid_v)
		var sim: SingleCitySimulation = cities_map[cid_v]
		var c_idx: int = _find_acct_idx(ledger, sim.city_account())
		if c_idx >= 0:
			acct_to_city[c_idx] = cid
		var t_idx: int = _find_acct_idx(ledger, sim.municipal_treasury_account())
		if t_idx >= 0:
			acct_to_city[t_idx] = cid

	var start_seq: int = maxi(_last_ledger_seq, ledger.archived_entry_count())
	var total_seq: int = ledger.total_entry_count()
	if start_seq < total_seq:
		var local_start: int = ledger.entries_since(start_seq)
		if local_start >= 0:
			var local_end: int = ledger.local_entry_count()
			for i in range(local_start, local_end):
				var ev: Array = ledger.entry_at(i)
				var cat: int = int(ev[ENTRY_CAT_POS])
				if cat != Ledger.MoneyFlowCategory.TRADE_TAX \
						and cat != Ledger.MoneyFlowCategory.LAND_RENT \
						and cat != Ledger.EXT_CATEGORY_MUNICIPAL_DONATION:
					continue
				var from_idx: int = int(ev[ENTRY_FROM_POS])
				var to_idx: int = int(ev[ENTRY_TO_POS])
				var amt_raw: int = int(ev[ENTRY_AMT_POS])
				if amt_raw <= 0 or not acct_to_city.has(to_idx):
					continue
				var from_type: int = ledger.account_type_of(from_idx)
				if from_type != Ledger.AccountType.PLAYER and from_type != Ledger.AccountType.TRADER:
					continue
				var city_id: String = String(acct_to_city[to_idx])
				var payer_key: String = "%s%s%s" % [
					Ledger.ACCOUNT_TYPE_VALUES[from_type],
					KEY_SEP,
					ledger.account_entity_of(from_idx),
				]
				if cat == Ledger.MoneyFlowCategory.TRADE_TAX:
					_add_city_acct_raw(_trade_tax_raw_by_city, city_id, payer_key, amt_raw)
				elif cat == Ledger.MoneyFlowCategory.LAND_RENT:
					_add_city_acct_raw(_land_rent_raw_by_city, city_id, payer_key, amt_raw)
				elif cat == Ledger.EXT_CATEGORY_MUNICIPAL_DONATION:
					_add_city_acct_raw(_donations_raw_by_city, city_id, payer_key, amt_raw)
	_last_ledger_seq = total_seq


func compute_city_contribution(city_id: String, acct_ref: Array, city_sim: SingleCitySimulation) -> Dictionary:
	var key_s: String = _acct_key(acct_ref)
	var cw: Dictionary = _rules["contribution_weights"]
	var don_raw: int = int((_donations_raw_by_city.get(city_id, {}) as Dictionary).get(key_s, 0))
	var tax_raw: int = int((_trade_tax_raw_by_city.get(city_id, {}) as Dictionary).get(key_s, 0))
	var rent_raw: int = int((_land_rent_raw_by_city.get(city_id, {}) as Dictionary).get(key_s, 0))
	var proj_pts: int = int((_project_bonus_points_by_city.get(city_id, {}) as Dictionary).get(key_s, 0))

	var owned_houses: int = 0
	var owned_workshops: int = 0
	if city_sim != null:
		for hb_v in city_sim.housing_buildings():
			var hb: SingleCitySimulation.HousingBuildingSpec = hb_v
			if _same_acct(hb.owner_account, acct_ref):
				owned_houses += 1
		for ws_v in city_sim.workshops():
			var ws: SingleCitySimulation.WorkshopState = ws_v
			if _same_acct(ws.owner_account, acct_ref):
				owned_workshops += 1

	var don_pts: int = ((don_raw / _money_scale) / int(cw["per_donation_taels"])) * int(cw["donation_points"])
	var tax_pts: int = ((tax_raw / _money_scale) / int(cw["per_trade_tax_taels"])) * int(cw["trade_tax_points"])
	var rent_pts: int = ((rent_raw / _money_scale) / int(cw["per_land_rent_taels"])) * int(cw["land_rent_points"])
	var bldg_pts: int = owned_houses * int(cw["per_housing_building_points"]) + owned_workshops * int(cw["per_workshop_building_points"])
	var total_pts: int = don_pts + tax_pts + rent_pts + bldg_pts + proj_pts

	return {
		"city_id": city_id,
		"account": [String(acct_ref[ACCT_TYPE_POS]), String(acct_ref[ACCT_ENTITY_POS])],
		"account_key": key_s,
		"total_points": total_pts,
		"donation_points": don_pts,
		"tax_points": tax_pts,
		"land_rent_points": rent_pts,
		"building_points": bldg_pts,
		"project_points": proj_pts,
		"donations_raw": don_raw,
		"trade_tax_raw": tax_raw,
		"land_rent_raw": rent_raw,
		"owned_houses": owned_houses,
		"owned_workshops": owned_workshops,
	}


func compute_player_prestige(ledger: Ledger, player_acct_ref: Array, cities_map: Dictionary) -> Dictionary:
	sync_ledger_contributions(ledger, cities_map)
	var pr_cfg: Dictionary = _rules["prestige"]
	var per_cp: int = int(pr_cfg["per_contribution_point"])
	var mayor_bonus: int = int(pr_cfg["mayor_office_bonus_points"])
	var city_ids: Array = cities_map.keys()
	city_ids.sort()

	var by_city: Dictionary = {}
	var sum_city_pts: int = 0
	var mayor_cities: Array = []
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		var sim: SingleCitySimulation = cities_map[cid_v]
		var c_d: Dictionary = compute_city_contribution(cid, player_acct_ref, sim)
		by_city[cid] = c_d
		sum_city_pts += int(c_d["total_points"])
		var gov: Variant = sim.governor_account()
		if _same_acct(gov, player_acct_ref):
			mayor_cities.append(cid)

	var total_pts: int = sum_city_pts * per_cp + mayor_cities.size() * mayor_bonus
	var ranks: Array = pr_cfg["ranks"] as Array
	var cur_rank: Dictionary = ranks[0]
	var next_pts: int = -1
	for r_idx in range(ranks.size()):
		var rk: Dictionary = ranks[r_idx]
		if total_pts >= int(rk["min_points"]):
			cur_rank = rk
			if r_idx + 1 < ranks.size():
				next_pts = int((ranks[r_idx + 1] as Dictionary)["min_points"])
			else:
				next_pts = -1
	var lvl: int = int(cur_rank["level"])
	var title_zh: String = String(cur_rank["title_zh"])
	return {
		"total_points": total_pts,
		"level": lvl,
		"title_zh": title_zh,
		"display_label": "%s (Lv.%d)" % [title_zh, lvl],
		"next_level_points": next_pts,
		"mayor_cities": mayor_cities,
		"mayor_bonus_points": mayor_cities.size() * mayor_bonus,
		"by_city": by_city,
	}


func donate_to_city_treasury(
		ledger: Ledger,
		cities_map: Dictionary,
		city_id: String,
		player_acct_ref: Array,
		has_warehouse: bool,
		amount_taels: int,
		round_idx: int) -> Dictionary:
	Int128Math.clear_error()
	if not _enabled:
		return _fail_res(ERR_PERMISSION, "市政治理模組尚未啟用")
	if not cities_map.has(city_id):
		return _fail_res(ERR_KEY, "找不到港口：%s" % city_id)
	if not has_warehouse:
		return _fail_res(ERR_PREREQ, "須先於該港設立本號商棧，方可向市政公庫捐輸")

	var tiers: Array = _rules["donation_tiers_taels"] as Array
	if tiers.find(amount_taels) < 0:
		return _fail_res(ERR_VALUE, "不支援的市政捐輸檔位：%d 兩" % amount_taels)

	var p_idx: int = _find_acct_idx(ledger, player_acct_ref)
	if p_idx < 0:
		return _fail_res(ERR_KEY, "找不到玩家帳戶")
	var sim: SingleCitySimulation = cities_map[city_id]
	var treas_acct: Array = sim.municipal_treasury_account()
	if String(treas_acct[ACCT_TYPE_POS]) != Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.CITY_TREASURY]:
		return _fail_res(ERR_PREREQ, "此港尚未啟用獨立市政公庫")
	var t_idx: int = _find_acct_idx(ledger, treas_acct)
	if t_idx < 0:
		return _fail_res(ERR_KEY, "找不到本港市政公庫帳戶")

	var amt_raw: int = amount_taels * _money_scale
	if ledger.balance_of(p_idx) < amt_raw:
		return _fail_res(ERR_INSUFFICIENT_FUNDS, "本號庫銀不足，無法捐輸 %d 兩" % amount_taels)

	sync_ledger_contributions(ledger, cities_map)
	var p_key: String = _acct_key(player_acct_ref)
	var tid: int = ledger.transfer(
		round_idx,
		Ledger.make_spec(
			Ledger.EXT_CATEGORY_MUNICIPAL_DONATION,
			p_idx,
			t_idx,
			amt_raw,
			Ledger.ExpenseNature.ACTIVE,
			"%s%s:%s" % [MEMO_DONATION_PREFIX, city_id, p_key]
		)
	)
	if tid < 0:
		var err_c: String = Int128Math.take_error()
		return _fail_res(err_c if not err_c.is_empty() else ERR_CONSERVATION, "市政捐輸轉帳失敗")

	sync_ledger_contributions(ledger, cities_map)
	var ev: Dictionary = {
		"kind": Accounting.EVENT_MUNICIPAL_DONATION,
		"payer_account": player_acct_ref.duplicate(),
		"recipient_account": treas_acct.duplicate(),
		"amount_raw": amt_raw,
		"city_id": city_id,
	}
	return {
		"ok": true,
		"city_id": city_id,
		"amount_taels": amount_taels,
		"amount_raw": amt_raw,
		"treasury_balance_raw": ledger.balance_of(t_idx),
		"player_balance_raw": ledger.balance_of(p_idx),
		"accounting_events": [ev],
	}


func register_mayor_candidacy(
		ledger: Ledger,
		cities_map: Dictionary,
		city_id: String,
		player_acct_ref: Array,
		has_warehouse: bool,
		current_day: int) -> Dictionary:
	Int128Math.clear_error()
	if not _enabled:
		return _fail_res(ERR_PERMISSION, "市政治理模組尚未啟用")
	if not cities_map.has(city_id):
		return _fail_res(ERR_KEY, "找不到港口：%s" % city_id)
	if not has_warehouse:
		return _fail_res(ERR_PREREQ, "須先於該港設立本號商棧，方可登記參選市長")

	var sim: SingleCitySimulation = cities_map[city_id]
	var cur_gov: Variant = sim.governor_account()
	if _same_acct(cur_gov, player_acct_ref):
		return _fail_res(ERR_VALUE, "本號已為該港現任市長，無須重複登記參選")

	sync_ledger_contributions(ledger, cities_map)
	var me_cfg: Dictionary = _rules["mayor_election"]
	var min_pts: int = int(me_cfg["min_city_contribution_points"])
	var contrib: Dictionary = compute_city_contribution(city_id, player_acct_ref, sim)
	var cur_pts: int = int(contrib["total_points"])
	if cur_pts < min_pts:
		return _fail_res(ERR_PREREQ, "本港市政貢獻尚為 %d 點（需滿 %d 點方可登記參選）" % [cur_pts, min_pts])

	if _elections.has(city_id):
		var ex: Dictionary = _elections[city_id]
		var cands: Array = ex.get("candidates", []) as Array
		for c_v in cands:
			if _same_acct(c_v, player_acct_ref):
				return _fail_res(ERR_VALUE, "本號已於本屆市長評選名單內，靜候揭曉即可")
		cands.append([String(player_acct_ref[ACCT_TYPE_POS]), String(player_acct_ref[ACCT_ENTITY_POS])])
		return {
			"ok": true,
			"city_id": city_id,
			"election": ex.duplicate(true),
		}

	var is_vacant: bool = (cur_gov == null)
	var wait_days: int = int(me_cfg["vacant_election_days"]) if is_vacant else int(me_cfg["challenge_election_days"])
	var elec: Dictionary = {
		"city_id": city_id,
		"started_day": current_day,
		"resolve_day": current_day + wait_days,
		"is_vacant_election": is_vacant,
		"candidates": [[String(player_acct_ref[ACCT_TYPE_POS]), String(player_acct_ref[ACCT_ENTITY_POS])]],
	}
	_elections[city_id] = elec
	return {
		"ok": true,
		"city_id": city_id,
		"election": elec.duplicate(true),
	}


func on_port_project_completed(
		city_id: String,
		_proj_ev: Dictionary,
		_day_index: int,
		current_governor_acct: Variant) -> void:
	if not _enabled or current_governor_acct == null:
		return
	var ga: Variant = _copy_acct(current_governor_acct)
	if ga == null:
		return
	var gov_arr: Array = ga as Array
	if String(gov_arr[ACCT_TYPE_POS]) != Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]:
		return
	var gov_key: String = _acct_key(gov_arr)
	var bonus_pts: int = int((_rules["contribution_weights"] as Dictionary)["mayor_project_completion_points"])
	if bonus_pts > 0:
		_add_city_acct_raw(_project_bonus_points_by_city, city_id, gov_key, bonus_pts)
	if _mayor_terms.has(city_id):
		var tm: Dictionary = _mayor_terms[city_id]
		if String(tm.get("governor_key", "")) == gov_key:
			tm["projects_completed"] = int(tm.get("projects_completed", 0)) + 1


func _gather_city_candidate_accounts(city_id: String, sim: SingleCitySimulation, reg_cands: Array) -> Array:
	var keys_set: Dictionary = {}
	for c_v in reg_cands:
		var ca: Variant = _copy_acct(c_v)
		if ca != null:
			keys_set[_acct_key(ca as Array)] = ca
	var cur_gov: Variant = sim.governor_account()
	if cur_gov != null:
		var ga: Variant = _copy_acct(cur_gov)
		if ga != null:
			keys_set[_acct_key(ga as Array)] = ga

	var trader_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	for store in [_donations_raw_by_city, _trade_tax_raw_by_city, _land_rent_raw_by_city, _project_bonus_points_by_city]:
		var city_map: Dictionary = (store as Dictionary).get(city_id, {}) as Dictionary
		for ak_v in city_map:
			var ak: String = String(ak_v)
			var parsed: Array = _parse_acct_key(ak)
			if parsed.size() == ACCT_PAIR_SIZE and String(parsed[ACCT_TYPE_POS]) == trader_type:
				keys_set[ak] = parsed
	for hb_v in sim.housing_buildings():
		var hb: SingleCitySimulation.HousingBuildingSpec = hb_v
		if String(hb.owner_account[ACCT_TYPE_POS]) == trader_type:
			var hk: String = _acct_key(hb.owner_account)
			keys_set[hk] = [trader_type, String(hb.owner_account[ACCT_ENTITY_POS])]
	for ws_v in sim.workshops():
		var ws: SingleCitySimulation.WorkshopState = ws_v
		if String(ws.owner_account[ACCT_TYPE_POS]) == trader_type:
			var wk: String = _acct_key(ws.owner_account)
			keys_set[wk] = [trader_type, String(ws.owner_account[ACCT_ENTITY_POS])]

	var sorted_keys: Array = keys_set.keys()
	sorted_keys.sort()
	var out: Array = []
	for k in sorted_keys:
		out.append(keys_set[k])
	return out


static func _candidate_score_better(a: Dictionary, b: Dictionary) -> bool:
	var pts_a: int = int(a["total_points"])
	var pts_b: int = int(b["total_points"])
	if pts_a != pts_b:
		return pts_a > pts_b
	var raw_a: int = int(a["donations_raw"]) + int(a["trade_tax_raw"]) + int(a["land_rent_raw"])
	var raw_b: int = int(b["donations_raw"]) + int(b["trade_tax_raw"]) + int(b["land_rent_raw"])
	if raw_a != raw_b:
		return raw_a > raw_b
	return String(a["account_key"]) < String(b["account_key"])


func _resolve_city_election(city_id: String, sim: SingleCitySimulation, day_index: int, reg_cands: Array, is_term_renewal: bool) -> Dictionary:
	var candidates: Array = _gather_city_candidate_accounts(city_id, sim, reg_cands)
	var min_pts: int = int((_rules["mayor_election"] as Dictionary)["min_city_contribution_points"])
	var board: Array = []
	for c_acct in candidates:
		var cd: Dictionary = compute_city_contribution(city_id, c_acct as Array, sim)
		board.append(cd)
	board.sort_custom(_candidate_score_better)

	var winner: Variant = null
	if not board.is_empty():
		var top: Dictionary = board[0]
		if (not is_term_renewal) or int(top["total_points"]) >= min_pts:
			if int(top["total_points"]) > 0:
				winner = top

	var term_days: int = int((_rules["mayor_election"] as Dictionary)["term_days"])
	var max_logs: int = int((_rules["mayor_election"] as Dictionary)["max_recent_records"])
	if winner != null:
		var wd: Dictionary = winner
		var w_acct: Array = (wd["account"] as Array).duplicate()
		var set_res: Dictionary = sim.set_governor_account(w_acct)
		if not bool(set_res.get("ok", false)):
			return set_res
		_mayor_terms[city_id] = {
			"governor_account": w_acct.duplicate(),
			"governor_key": String(wd["account_key"]),
			"elected_day": day_index,
			"term_end_day": day_index + term_days,
			"projects_completed": 0,
		}
		var rec: Dictionary = {
			"city_id": city_id,
			"day_index": day_index,
			"winner_account": w_acct.duplicate(),
			"winner_key": String(wd["account_key"]),
			"winner_points": int(wd["total_points"]),
			"candidate_count": board.size(),
			"is_term_renewal": is_term_renewal,
		}
		_recent_election_logs.append(rec.duplicate(true))
		while _recent_election_logs.size() > max_logs:
			_recent_election_logs.remove_at(0)
		return {"ok": true, "resolved": true, "outcome": rec}

	sim.set_governor_account(null)
	_mayor_terms.erase(city_id)
	return {"ok": true, "resolved": false}


func run_daily_settlement_step(
		ledger: Ledger,
		cities_map: Dictionary,
		city_ids: PackedStringArray,
		day_index: int) -> Dictionary:
	if not _enabled:
		return {"ok": true, "accounting_events": [], "tributes_today": [], "elections_today": []}

	sync_ledger_contributions(ledger, cities_map)
	var acc_events: Array = []
	var tributes_today: Array = []
	var elections_today: Array = []

	# 1. 制度化月度盈餘上貢（CITY_TREASURY -> GOV），嚴守絕不增加任何玩家私人聲望
	var mt_cfg: Dictionary = _rules["monthly_tribute"]
	var interval_days: int = int(mt_cfg["interval_days"])
	var floor_raw: int = int(mt_cfg["treasury_reserve_floor_taels"]) * _money_scale
	var tribute_pct: int = int(mt_cfg["surplus_tribute_pct"])
	var max_t_logs: int = int(mt_cfg["max_recent_records"])
	if day_index > 0 and (day_index % interval_days) == 0 and day_index > _last_tribute_day:
		_last_tribute_day = day_index
		for cid_v in city_ids:
			var cid: String = String(cid_v)
			var sim: SingleCitySimulation = cities_map[cid]
			if not sim.separate_city_treasury_enabled():
				continue
			var treas_acct: Array = sim.municipal_treasury_account()
			var gov_acct: Array = sim.gov_account()
			var t_idx: int = _find_acct_idx(ledger, treas_acct)
			var g_idx: int = _find_acct_idx(ledger, gov_acct)
			if t_idx < 0 or g_idx < 0:
				continue
			var bal_raw: int = ledger.balance_of(t_idx)
			if bal_raw <= floor_raw:
				continue
			var surplus_raw: int = bal_raw - floor_raw
			var trib_raw: int = Int128Math.mul_div_floor(surplus_raw, tribute_pct, PCT_DEN)
			if trib_raw <= 0:
				continue
			var gov_ent: String = String(gov_acct[ACCT_ENTITY_POS])
			var tid: int = ledger.transfer(
				day_index,
				Ledger.make_spec(
					Ledger.EXT_CATEGORY_REGIME_TRIBUTE,
					t_idx,
					g_idx,
					trib_raw,
					Ledger.ExpenseNature.PASSIVE,
					"%s%s:%s" % [MEMO_TRIBUTE_PREFIX, cid, gov_ent]
				)
			)
			if tid < 0:
				var err_c: String = Int128Math.take_error()
				return _fail_res(err_c if not err_c.is_empty() else ERR_CONSERVATION, "市政公庫月度上貢失敗：%s" % cid)
			_total_tribute_by_city_raw[cid] = int(_total_tribute_by_city_raw.get(cid, 0)) + trib_raw
			_total_tribute_by_gov_raw[gov_ent] = int(_total_tribute_by_gov_raw.get(gov_ent, 0)) + trib_raw
			var t_rec: Dictionary = {
				"day_index": day_index,
				"city_id": cid,
				"gov_id": gov_ent,
				"treasury_before_raw": bal_raw,
				"tribute_raw": trib_raw,
				"treasury_after_raw": ledger.balance_of(t_idx),
			}
			tributes_today.append(t_rec.duplicate(true))
			_recent_tribute_logs.append(t_rec.duplicate(true))
			while _recent_tribute_logs.size() > max_t_logs:
				_recent_tribute_logs.remove_at(0)
			acc_events.append({
				"kind": Accounting.EVENT_REGIME_TRIBUTE,
				"payer_account": treas_acct.duplicate(),
				"recipient_account": gov_acct.duplicate(),
				"amount_raw": trib_raw,
				"city_id": cid,
			})

	# 2. 市長競選揭曉與屆滿改選
	for cid_v in city_ids:
		var cid: String = String(cid_v)
		var sim: SingleCitySimulation = cities_map[cid]
		if _elections.has(cid):
			var elec: Dictionary = _elections[cid]
			if day_index >= int(elec["resolve_day"]):
				var res_e: Dictionary = _resolve_city_election(
					cid, sim, day_index, elec.get("candidates", []) as Array, false
				)
				if not bool(res_e.get("ok", false)):
					return res_e
				_elections.erase(cid)
				if bool(res_e.get("resolved", false)):
					elections_today.append(res_e["outcome"])
		elif _mayor_terms.has(cid):
			var tm: Dictionary = _mayor_terms[city_id_key(cid)]
			if day_index >= int(tm["term_end_day"]):
				var res_t: Dictionary = _resolve_city_election(cid, sim, day_index, [], true)
				if not bool(res_t.get("ok", false)):
					return res_t
				if bool(res_t.get("resolved", false)):
					elections_today.append(res_t["outcome"])

	return {
		"ok": true,
		"accounting_events": acc_events,
		"tributes_today": tributes_today,
		"elections_today": elections_today,
	}


static func city_id_key(cid: String) -> String:
	return cid


func tax_cooldown_remaining_days(city_id: String, current_day: int) -> int:
	if not _tax_last_changed_day.has(city_id):
		return 0
	var last_d: int = int(_tax_last_changed_day[city_id])
	if last_d == UNSET_DAY:
		return 0
	var cd_days: int = int((_rules["mayor_powers"] as Dictionary)["tax_rate_cooldown_days"])
	var elapsed: int = maxi(0, current_day - last_d)
	return maxi(0, cd_days - elapsed)


func validate_and_apply_tax_rate(
		city_sim: SingleCitySimulation,
		player_acct_ref: Array,
		rate_pct: int,
		current_day: int) -> Dictionary:
	Int128Math.clear_error()
	if not _enabled:
		return _fail_res(ERR_PERMISSION, "市政治理模組尚未啟用")
	if city_sim == null:
		return _fail_res(ERR_KEY, "找不到指定港口")
	var cid: String = city_sim.city_id()
	var gov: Variant = city_sim.governor_account()
	if not _same_acct(gov, player_acct_ref):
		return _fail_res(ERR_PERMISSION, "唯有本港現任玩家市長方可核定貿易稅率")
	var mp: Dictionary = _rules["mayor_powers"]
	var allowed: Array = mp["allowed_trade_tax_rates_pct"] as Array
	if allowed.find(rate_pct) < 0:
		return _fail_res(ERR_VALUE, "不允許的貿易稅率檔位：%d%%" % rate_pct)
	var rem_cd: int = tax_cooldown_remaining_days(cid, current_day)
	if rem_cd > 0:
		return _fail_res(ERR_PREREQ, "本港調稅尚餘 %d 日冷卻期" % rem_cd)
	var target_rate: PackedInt64Array = IntFrac.make(rate_pct, PCT_DEN)
	if IntFrac.cmp(city_sim.market().trade_tax_rate, target_rate) == 0:
		return _fail_res(ERR_VALUE, "本港貿易稅率已為 %d%%，無須重複調整" % rate_pct)

	var set_r: Dictionary = city_sim.set_trade_tax_rate(target_rate)
	if not bool(set_r.get("ok", false)):
		return set_r
	_tax_last_changed_day[cid] = current_day
	return {
		"ok": true,
		"city_id": cid,
		"rate_pct": rate_pct,
		"trade_tax_rate": target_rate,
		"next_allowed_day": current_day + int(mp["tax_rate_cooldown_days"]),
	}


func post_fee_reserve_floor_raw() -> int:
	return int((_rules["mayor_powers"] as Dictionary)["port_project_post_fee_reserve_floor_taels"]) * _money_scale


func inspect_city_governance(
		ledger: Ledger,
		cities_map: Dictionary,
		player_acct_ref: Array,
		has_warehouse: bool,
		city_id: String,
		current_day: int) -> Dictionary:
	if not cities_map.has(city_id):
		return _fail_res(ERR_KEY, "找不到港口：%s" % city_id)
	sync_ledger_contributions(ledger, cities_map)
	var sim: SingleCitySimulation = cities_map[city_id]
	var treas_acct: Array = sim.municipal_treasury_account()
	var t_idx: int = _find_acct_idx(ledger, treas_acct)
	var treas_bal_raw: int = ledger.balance_of(t_idx) if t_idx >= 0 else 0
	var gov_acct: Array = sim.gov_account()
	var g_idx: int = _find_acct_idx(ledger, gov_acct)
	var gov_bal_raw: int = ledger.balance_of(g_idx) if g_idx >= 0 else 0

	var tax_frac: PackedInt64Array = sim.market().trade_tax_rate
	var tax_bp: int = 0
	if IntFrac.is_valid(tax_frac) and tax_frac[1] > 0:
		tax_bp = (int(tax_frac[0]) * BASIS_POINTS_DEN) / int(tax_frac[1])

	var gov_holder: Variant = sim.governor_account()
	var is_player_mayor: bool = _same_acct(gov_holder, player_acct_ref)
	var p_contrib: Dictionary = compute_city_contribution(city_id, player_acct_ref, sim)
	var term_d: Dictionary = (_mayor_terms.get(city_id, {}) as Dictionary).duplicate(true)

	var elec_raw: Dictionary = _elections.get(city_id, {}) as Dictionary
	var elec_out: Dictionary = {"is_open": false}
	var reg_cands: Array = elec_raw.get("candidates", []) as Array if not elec_raw.is_empty() else []
	var cands_all: Array = _gather_city_candidate_accounts(city_id, sim, reg_cands)
	var found_p: bool = false
	for ca in cands_all:
		if _same_acct(ca, player_acct_ref):
			found_p = true
			break
	if not found_p:
		cands_all.append(player_acct_ref.duplicate())
	var leaderboard: Array = []
	for ca in cands_all:
		leaderboard.append(compute_city_contribution(city_id, ca as Array, sim))
	leaderboard.sort_custom(_candidate_score_better)

	if not elec_raw.is_empty():
		var p_reg: bool = false
		for rc in reg_cands:
			if _same_acct(rc, player_acct_ref):
				p_reg = true
				break
		elec_out = {
			"is_open": true,
			"started_day": int(elec_raw["started_day"]),
			"resolve_day": int(elec_raw["resolve_day"]),
			"remaining_days": maxi(0, int(elec_raw["resolve_day"]) - current_day),
			"is_vacant_election": bool(elec_raw["is_vacant_election"]),
			"player_registered": p_reg,
			"candidates_count": reg_cands.size(),
		}

	var mt_cfg: Dictionary = _rules["monthly_tribute"]
	var trib_floor_raw: int = int(mt_cfg["treasury_reserve_floor_taels"]) * _money_scale
	var next_est_trib_raw: int = 0
	if sim.separate_city_treasury_enabled() and treas_bal_raw > trib_floor_raw:
		next_est_trib_raw = Int128Math.mul_div_floor(treas_bal_raw - trib_floor_raw, int(mt_cfg["surplus_tribute_pct"]), PCT_DEN)

	var city_t_logs: Array = []
	for lr_v in _recent_tribute_logs:
		var lr: Dictionary = lr_v
		if String(lr.get("city_id", "")) == city_id:
			city_t_logs.append(lr.duplicate(true))

	var city_e_logs: Array = []
	for er_v in _recent_election_logs:
		var er: Dictionary = er_v
		if String(er.get("city_id", "")) == city_id:
			city_e_logs.append(er.duplicate(true))

	return {
		"ok": true,
		"enabled": _enabled,
		"city_id": city_id,
		"has_warehouse": has_warehouse,
		"treasury_account": treas_acct,
		"treasury_balance_raw": treas_bal_raw,
		"gov_account": gov_acct,
		"gov_entity_id": String(gov_acct[ACCT_ENTITY_POS]),
		"gov_balance_raw": gov_bal_raw,
		"trade_tax_rate_bp": tax_bp,
		"tax_cooldown_remaining_days": tax_cooldown_remaining_days(city_id, current_day),
		"governor_account": gov_holder,
		"governor_key": _acct_key(gov_holder as Array) if gov_holder is Array else "",
		"is_player_mayor": is_player_mayor,
		"mayor_term": term_d,
		"election": elec_out,
		"leaderboard": leaderboard,
		"player_contribution": p_contrib,
		"total_city_tribute_raw": int(_total_tribute_by_city_raw.get(city_id, 0)),
		"total_gov_tribute_raw": int(_total_tribute_by_gov_raw.get(String(gov_acct[ACCT_ENTITY_POS]), 0)),
		"next_estimated_tribute_raw": next_est_trib_raw,
		"recent_tribute_logs": city_t_logs,
		"recent_election_logs": city_e_logs,
		"rules": _rules.duplicate(true),
	}


func export_save_state() -> Dictionary:
	return {
		"enabled": _enabled,
		"last_ledger_seq": _last_ledger_seq,
		"donations_raw_by_city": _donations_raw_by_city.duplicate(true),
		"trade_tax_raw_by_city": _trade_tax_raw_by_city.duplicate(true),
		"land_rent_raw_by_city": _land_rent_raw_by_city.duplicate(true),
		"project_bonus_points_by_city": _project_bonus_points_by_city.duplicate(true),
		"mayor_terms": _mayor_terms.duplicate(true),
		"elections": _elections.duplicate(true),
		"tax_last_changed_day": _tax_last_changed_day.duplicate(true),
		"last_tribute_day": _last_tribute_day,
		"total_tribute_by_city_raw": _total_tribute_by_city_raw.duplicate(true),
		"total_tribute_by_gov_raw": _total_tribute_by_gov_raw.duplicate(true),
		"recent_tribute_logs": _recent_tribute_logs.duplicate(true),
		"recent_election_logs": _recent_election_logs.duplicate(true),
	}


func restore_save_state(st_v: Variant) -> Dictionary:
	if st_v == null or not (st_v is Dictionary) or (st_v as Dictionary).is_empty():
		_last_ledger_seq = FIRST_LEDGER_SEQ
		_donations_raw_by_city = {}
		_trade_tax_raw_by_city = {}
		_land_rent_raw_by_city = {}
		_project_bonus_points_by_city = {}
		_mayor_terms = {}
		_elections = {}
		_tax_last_changed_day = {}
		_last_tribute_day = UNSET_DAY
		_total_tribute_by_city_raw = {}
		_total_tribute_by_gov_raw = {}
		_recent_tribute_logs = []
		_recent_election_logs = []
		return {"ok": true}
	var st: Dictionary = st_v
	if st.has("enabled"):
		_enabled = bool(st["enabled"])
	_last_ledger_seq = int(st.get("last_ledger_seq", FIRST_LEDGER_SEQ))
	_donations_raw_by_city = (st.get("donations_raw_by_city", {}) as Dictionary).duplicate(true)
	_trade_tax_raw_by_city = (st.get("trade_tax_raw_by_city", {}) as Dictionary).duplicate(true)
	_land_rent_raw_by_city = (st.get("land_rent_raw_by_city", {}) as Dictionary).duplicate(true)
	_project_bonus_points_by_city = (st.get("project_bonus_points_by_city", {}) as Dictionary).duplicate(true)
	_mayor_terms = (st.get("mayor_terms", {}) as Dictionary).duplicate(true)
	_elections = (st.get("elections", {}) as Dictionary).duplicate(true)
	_tax_last_changed_day = (st.get("tax_last_changed_day", {}) as Dictionary).duplicate(true)
	_last_tribute_day = int(st.get("last_tribute_day", UNSET_DAY))
	_total_tribute_by_city_raw = (st.get("total_tribute_by_city_raw", {}) as Dictionary).duplicate(true)
	_total_tribute_by_gov_raw = (st.get("total_tribute_by_gov_raw", {}) as Dictionary).duplicate(true)
	_recent_tribute_logs = (st.get("recent_tribute_logs", []) as Array).duplicate(true)
	_recent_election_logs = (st.get("recent_election_logs", []) as Array).duplicate(true)
	return {"ok": true}
