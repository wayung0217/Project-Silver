class_name MarketShareEngine
extends RefCounted

## 《白銀世紀》G38 W1A 模組 C：市佔率統計與天下大戶／霸主／獨佔封號引擎（GDScript 純整數零浮點 1:1 移植）。
##
## 職責：
## - 嚴格解析 economy_rules.json["market_share_titles"]（禁止任何浮點數、布林冒充或缺失門檻）。
## - 日終（on_day_end / recompute）依各城啟用中之已落成工坊額定日產能（full_output_qty_raw）
##   統計單城、通商圈、天下三層級市佔基點 bps（採用 BigInt 避免整數溢位）。
## - 封存工坊（is_mothballed）與施工中工地計 0 產能與 0 座。
## - 公營帳戶與官督商號計入分母，但永不獲頒封號；並列第一（含民營對公營）一律從缺。
## - 提供三級戰爭迷霧揭露判定與 JSON-safe 存讀檔介面。

const BigInt = preload("res://core/num/big_int.gd")
const Ledger = preload("res://core/economy/ledger.gd")

const BPS_SCALE: int = 10000
const MAX_BPS: int = 10000
const SAVE_VERSION: int = 1

var _config: Dictionary = {}
var _good_tiers: Dictionary = {}
var _good_names_zh: Dictionary = {}
var _city_to_circle: Dictionary = {}
var _circle_ports: Dictionary = {}
var _circle_names_zh: Dictionary = {}
var _city_names_zh: Dictionary = {}
var _official_staple_trader_ids_map: Dictionary = {}

var _last_computed_day: int = -1
var _city_tables: Dictionary = {}
var _circle_tables: Dictionary = {}
var _world_tables: Dictionary = {}
var _merchant_summaries: Dictionary = {}


static func _err(msg: String) -> Dictionary:
	return {"ok": false, "error": msg}


static func _req_strict_int(raw: Dictionary, key: String) -> Dictionary:
	if not raw.has(key):
		return _err("rules.market_share_titles.%s 缺少必填參數" % key)
	var v: Variant = raw[key]
	if typeof(v) == TYPE_BOOL or typeof(v) != TYPE_INT:
		return _err("rules.market_share_titles.%s 須為整數，實際為 %s (%s)" % [key, type_string(typeof(v)), str(v)])
	return {"ok": true, "value": int(v)}


static func _req_non_empty_str(val: Variant, field_name: String) -> Dictionary:
	if typeof(val) != TYPE_STRING or String(val).strip_edges().is_empty():
		return _err("%s 須為非空字串" % field_name)
	return {"ok": true, "value": String(val)}


## 嚴格解析 market_share_titles 設定；回傳 {ok: true, config: Dictionary} 或 {ok: false, error: String}。
static func parse_config(raw: Variant) -> Dictionary:
	if not (raw is Dictionary):
		return _err("rules.market_share_titles 須為 JSON 物件")
	var d: Dictionary = raw as Dictionary
	var cfg: Dictionary = {}

	for bps_k in ["city_min_share_bps", "circle_min_share_bps", "world_min_share_bps"]:
		var ir: Dictionary = _req_strict_int(d, bps_k)
		if not ir["ok"]:
			return ir
		var bps_v: int = int(ir["value"])
		if bps_v < 0 or bps_v > MAX_BPS:
			return _err("rules.market_share_titles.%s 須介於 [0, %d]，實際為 %d" % [bps_k, MAX_BPS, bps_v])
		cfg[bps_k] = bps_v

	for cnt_k in [
		"city_min_workshops", "circle_min_workshops", "circle_reveal_min_explored_ports",
		"world_min_workshops", "world_reveal_min_explored_ports",
	]:
		var ir2: Dictionary = _req_strict_int(d, cnt_k)
		if not ir2["ok"]:
			return ir2
		var cnt_v: int = int(ir2["value"])
		if cnt_v < 1:
			return _err("rules.market_share_titles.%s 須 >= 1，實際為 %d" % [cnt_k, cnt_v])
		cfg[cnt_k] = cnt_v

	if not d.has("default_merchant_title"):
		return _err("rules.market_share_titles.default_merchant_title 缺少必填參數")
	var dt_r: Dictionary = _req_non_empty_str(d["default_merchant_title"], "rules.market_share_titles.default_merchant_title")
	if not dt_r["ok"]:
		return dt_r
	cfg["default_merchant_title"] = String(dt_r["value"])

	var raw_titles_v: Variant = d.get("world_good_titles", null)
	if not (raw_titles_v is Dictionary) or (raw_titles_v as Dictionary).is_empty():
		return _err("rules.market_share_titles.world_good_titles 須為非空 JSON 物件")
	var titles: Dictionary = {}
	for gid_k in (raw_titles_v as Dictionary):
		var gk_r: Dictionary = _req_non_empty_str(gid_k, "rules.market_share_titles.world_good_titles key")
		if not gk_r["ok"]:
			return gk_r
		var gid: String = String(gk_r["value"])
		var tv_r: Dictionary = _req_non_empty_str((raw_titles_v as Dictionary)[gid_k], "rules.market_share_titles.world_good_titles.%s" % gid)
		if not tv_r["ok"]:
			return tv_r
		titles[gid] = String(tv_r["value"])
	cfg["world_good_titles"] = titles
	return {"ok": true, "config": cfg}


static func canonical_owner_key(owner_account: Variant) -> String:
	if owner_account is Array:
		var arr: Array = owner_account as Array
		if arr.size() >= 2:
			var t_str: String = ""
			if typeof(arr[0]) == TYPE_INT:
				var ti: int = int(arr[0])
				if ti >= 0 and ti < Ledger.ACCOUNT_TYPE_VALUES.size():
					t_str = Ledger.ACCOUNT_TYPE_VALUES[ti]
			else:
				t_str = String(arr[0])
			var e_str: String = String(arr[1])
			if not t_str.is_empty() and not e_str.is_empty():
				return "%s:%s" % [t_str, e_str]
	elif owner_account is Dictionary:
		var d: Dictionary = owner_account as Dictionary
		var t_v: Variant = d.get("account_type", "")
		var t_str2: String = ""
		if typeof(t_v) == TYPE_INT:
			var ti2: int = int(t_v)
			if ti2 >= 0 and ti2 < Ledger.ACCOUNT_TYPE_VALUES.size():
				t_str2 = Ledger.ACCOUNT_TYPE_VALUES[ti2]
		else:
			t_str2 = String(t_v)
		var e_str2: String = String(d.get("entity_id", ""))
		if not t_str2.is_empty() and not e_str2.is_empty():
			return "%s:%s" % [t_str2, e_str2]
	elif typeof(owner_account) == TYPE_STRING:
		var s: String = String(owner_account)
		if s.find(":") >= 0:
			return s
	return ""


static func _is_eligible_private_owner(owner_key: String, official_map: Dictionary) -> bool:
	var sep: int = owner_key.find(":")
	if sep <= 0 or sep >= owner_key.length() - 1:
		return false
	var acct_type_str: String = owner_key.substr(0, sep)
	var entity_id_str: String = owner_key.substr(sep + 1)
	if acct_type_str == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]:
		return not entity_id_str.is_empty()
	if acct_type_str == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]:
		return (not entity_id_str.is_empty()) and (not official_map.has(entity_id_str))
	return false


static func _strip_trailing_circle_suffix(name_zh: String) -> String:
	if name_zh.ends_with("圈") and name_zh.length() > 1:
		return name_zh.substr(0, name_zh.length() - 1)
	return name_zh


static func _share_bps(cap_raw: int, total_cap_raw: int) -> int:
	if total_cap_raw <= 0 or cap_raw <= 0:
		return 0
	var num_bi: PackedInt64Array = BigInt.mul(BigInt.from_int(cap_raw), BigInt.from_int(BPS_SCALE))
	return BigInt.to_int(BigInt.floor_div(num_bi, BigInt.from_int(total_cap_raw)))


static func _copy_bucket_record(rec: Dictionary) -> Dictionary:
	var out: Dictionary = rec.duplicate(false)
	var caps_copy: Dictionary = {}
	var raw_caps: Variant = rec.get("owner_caps", {})
	if raw_caps is Dictionary:
		for k in (raw_caps as Dictionary):
			caps_copy[String(k)] = int((raw_caps as Dictionary)[k])
	out["owner_caps"] = caps_copy
	var ranks_copy: Array = []
	var raw_ranks: Variant = rec.get("rankings", [])
	if raw_ranks is Array:
		for r_v in (raw_ranks as Array):
			if r_v is Dictionary:
				ranks_copy.append((r_v as Dictionary).duplicate(true))
	out["rankings"] = ranks_copy
	return out


static func _copy_summary(summary: Dictionary) -> Dictionary:
	var w_copy: Array = []
	for x in (summary.get("world_titles", []) as Array):
		if x is Dictionary:
			w_copy.append((x as Dictionary).duplicate(true))
	var cir_copy: Array = []
	for x in (summary.get("circle_titles", []) as Array):
		if x is Dictionary:
			cir_copy.append((x as Dictionary).duplicate(true))
	var c_copy: Array = []
	for x in (summary.get("city_titles", []) as Array):
		if x is Dictionary:
			c_copy.append((x as Dictionary).duplicate(true))
	return {
		"primary_title": String(summary.get("primary_title", "")),
		"display_title": String(summary.get("display_title", "")),
		"highest_tier": String(summary.get("highest_tier", "none")),
		"world_title_count": int(summary.get("world_title_count", 0)),
		"circle_title_count": int(summary.get("circle_title_count", 0)),
		"city_title_count": int(summary.get("city_title_count", 0)),
		"world_titles": w_copy,
		"circle_titles": cir_copy,
		"city_titles": c_copy,
	}


func _init(
		config: Dictionary,
		good_tiers: Dictionary = {},
		good_names_zh: Dictionary = {},
		city_to_circle: Dictionary = {},
		circle_ports: Dictionary = {},
		circle_names_zh: Dictionary = {},
		city_names_zh: Dictionary = {},
		official_staple_trader_ids: Array = []) -> void:
	_config = config.duplicate(true)
	for k in good_tiers:
		_good_tiers[String(k)] = int(good_tiers[k])
	for k in good_names_zh:
		_good_names_zh[String(k)] = String(good_names_zh[k])
	for k in city_to_circle:
		_city_to_circle[String(k)] = String(city_to_circle[k])
	for cir_k in circle_ports:
		var seen: Dictionary = {}
		var ports_v: Variant = circle_ports[cir_k]
		if ports_v is Array:
			for p_v in (ports_v as Array):
				seen[String(p_v)] = true
		var p_sorted: Array = seen.keys()
		p_sorted.sort()
		_circle_ports[String(cir_k)] = p_sorted
	for k in circle_names_zh:
		_circle_names_zh[String(k)] = String(circle_names_zh[k])
	for k in city_names_zh:
		_city_names_zh[String(k)] = String(city_names_zh[k])
	for tid_v in official_staple_trader_ids:
		_official_staple_trader_ids_map[String(tid_v)] = true


func config() -> Dictionary:
	return _config.duplicate(true)


func last_computed_day() -> int:
	return _last_computed_day


func _collect_official_map(world: Variant) -> Dictionary:
	var out: Dictionary = _official_staple_trader_ids_map.duplicate(false)
	if world != null and world.has_method("official_staple_trader_ids_map"):
		var dyn_v: Variant = world.official_staple_trader_ids_map()
		if dyn_v is Dictionary:
			for tid_k in (dyn_v as Dictionary):
				out[String(tid_k)] = true
	return out


func _add_to_bucket(target: Dictionary, good_id: String, owner_key: String, cap_raw: int) -> void:
	if not target.has(good_id):
		target[good_id] = [0, 0, {}]
	var bucket: Array = target[good_id] as Array
	bucket[0] = int(bucket[0]) + cap_raw
	bucket[1] = int(bucket[1]) + 1
	var owner_caps: Dictionary = bucket[2] as Dictionary
	owner_caps[owner_key] = int(owner_caps.get(owner_key, 0)) + cap_raw


func _evaluate_bucket(
		good_id: String,
		total_cap_raw: int,
		total_workshops: int,
		owner_caps_raw: Dictionary,
		min_share_bps: int,
		min_workshops: int,
		official_map: Dictionary,
		extra_fields: Dictionary = {}) -> Dictionary:
	var owner_keys_sorted: Array = owner_caps_raw.keys()
	owner_keys_sorted.sort()
	var owner_caps_sorted: Dictionary = {}
	var owner_entries: Array = []
	for ok_v in owner_keys_sorted:
		var ok: String = String(ok_v)
		var cap_i: int = int(owner_caps_raw[ok_v])
		owner_caps_sorted[ok] = cap_i
		owner_entries.append([ok, cap_i])

	owner_entries.sort_custom(func(a: Array, b: Array) -> bool:
		var ca: int = int(a[1])
		var cb: int = int(b[1])
		if ca != cb:
			return ca > cb
		return String(a[0]) < String(b[0])
	)

	var rankings: Array = []
	var top_owner_key: String = ""
	var top_cap_raw: int = 0
	var top_share_bps: int = 0
	var is_tied_top: bool = false
	var winner_owner_key: String = ""
	var winner_share_bps: int = 0

	if not owner_entries.is_empty() and total_cap_raw > 0:
		for ent_v in owner_entries:
			var ent: Array = ent_v as Array
			var o_k: String = String(ent[0])
			var c_r: int = int(ent[1])
			rankings.append({
				"owner_key": o_k,
				"cap_raw": c_r,
				"share_bps": _share_bps(c_r, total_cap_raw),
				"is_eligible_private": _is_eligible_private_owner(o_k, official_map),
			})
		top_cap_raw = int((owner_entries[0] as Array)[1])
		top_share_bps = _share_bps(top_cap_raw, total_cap_raw)
		var top_ties: int = 0
		for ent_v in owner_entries:
			if int((ent_v as Array)[1]) == top_cap_raw:
				top_ties += 1
		is_tied_top = top_ties > 1
		if not is_tied_top:
			top_owner_key = String((owner_entries[0] as Array)[0])
			if (
				total_workshops >= min_workshops
				and top_share_bps >= min_share_bps
				and _is_eligible_private_owner(top_owner_key, official_map)
			):
				winner_owner_key = top_owner_key
				winner_share_bps = top_share_bps

	var rec: Dictionary = {
		"good_id": good_id,
		"total_cap_raw": total_cap_raw,
		"total_workshops": total_workshops,
		"winner_owner_key": winner_owner_key,
		"winner_share_bps": winner_share_bps,
		"top_owner_key": top_owner_key,
		"top_cap_raw": top_cap_raw,
		"top_share_bps": top_share_bps,
		"is_tied_top": is_tied_top,
		"owner_caps": owner_caps_sorted,
		"rankings": rankings,
	}
	for k in extra_fields:
		rec[String(k)] = extra_fields[k]
	return rec


func _build_default_summary() -> Dictionary:
	var def_t: String = String(_config.get("default_merchant_title", ""))
	return {
		"primary_title": def_t,
		"display_title": def_t,
		"highest_tier": "none",
		"world_title_count": 0,
		"circle_title_count": 0,
		"city_title_count": 0,
		"world_titles": [],
		"circle_titles": [],
		"city_titles": [],
	}


func on_day_end(world: Variant, completed_day: int) -> void:
	recompute(world, completed_day)


func recompute(world: Variant, day: int) -> void:
	var official_map: Dictionary = _collect_official_map(world)
	var city_acc: Dictionary = {}
	var circle_acc: Dictionary = {}
	var world_acc: Dictionary = {}

	var city_ids_arr: Array = []
	for cid_v in world.list_city_ids():
		city_ids_arr.append(String(cid_v))
	city_ids_arr.sort()

	for cid_v in city_ids_arr:
		var city_id: String = String(cid_v)
		var sim: Variant = world.get_city(city_id)
		var circle_id: String = String(_city_to_circle.get(city_id, ""))
		for ws in sim.workshops():
			if bool(ws.is_mothballed):
				continue
			var cap_raw: int = int(ws.full_output_qty_raw)
			if cap_raw <= 0:
				continue
			var good_id: String = String(ws.output_good_id)
			var owner_key: String = canonical_owner_key(ws.owner_account)
			if owner_key.is_empty():
				continue
			if not city_acc.has(city_id):
				city_acc[city_id] = {}
			_add_to_bucket(city_acc[city_id] as Dictionary, good_id, owner_key, cap_raw)
			if not circle_id.is_empty():
				if not circle_acc.has(circle_id):
					circle_acc[circle_id] = {}
				_add_to_bucket(circle_acc[circle_id] as Dictionary, good_id, owner_key, cap_raw)
			_add_to_bucket(world_acc, good_id, owner_key, cap_raw)

	var new_city_tables: Dictionary = {}
	var new_circle_tables: Dictionary = {}
	var new_world_tables: Dictionary = {}

	var world_titles_by_owner: Dictionary = {}
	var circle_titles_by_owner: Dictionary = {}
	var city_titles_by_owner: Dictionary = {}
	var all_winners_map: Dictionary = {}

	var city_min_bps: int = int(_config["city_min_share_bps"])
	var city_min_ws: int = int(_config["city_min_workshops"])
	var circle_min_bps: int = int(_config["circle_min_share_bps"])
	var circle_min_ws: int = int(_config["circle_min_workshops"])
	var world_min_bps: int = int(_config["world_min_share_bps"])
	var world_min_ws: int = int(_config["world_min_workshops"])
	var world_good_titles: Dictionary = _config["world_good_titles"] as Dictionary

	var c_acc_keys: Array = city_acc.keys()
	c_acc_keys.sort()
	for cid_v in c_acc_keys:
		var city_id: String = String(cid_v)
		var c_out: Dictionary = {}
		var city_zh: String = String(_city_names_zh.get(city_id, city_id))
		var g_map: Dictionary = city_acc[city_id] as Dictionary
		var g_keys: Array = g_map.keys()
		g_keys.sort()
		for gid_v in g_keys:
			var good_id: String = String(gid_v)
			var bucket: Array = g_map[good_id] as Array
			var rec: Dictionary = _evaluate_bucket(
				good_id, int(bucket[0]), int(bucket[1]), bucket[2] as Dictionary,
				city_min_bps, city_min_ws, official_map, {"city_id": city_id}
			)
			c_out[good_id] = rec
			var winner: String = String(rec["winner_owner_key"])
			if not winner.is_empty():
				all_winners_map[winner] = true
				var good_zh: String = String(_good_names_zh.get(good_id, good_id))
				if not city_titles_by_owner.has(winner):
					city_titles_by_owner[winner] = []
				(city_titles_by_owner[winner] as Array).append({
					"good_id": good_id,
					"good_tier": int(_good_tiers.get(good_id, 0)),
					"share_bps": int(rec["winner_share_bps"]),
					"city_id": city_id,
					"title": "%s%s獨佔" % [city_zh, good_zh],
					"level": "city",
					"scope_id": city_id,
				})
		new_city_tables[city_id] = c_out

	var cir_acc_keys: Array = circle_acc.keys()
	cir_acc_keys.sort()
	for cir_v in cir_acc_keys:
		var circle_id: String = String(cir_v)
		var cir_out: Dictionary = {}
		var circle_zh: String = String(_circle_names_zh.get(circle_id, circle_id))
		var circle_short: String = _strip_trailing_circle_suffix(circle_zh)
		var cg_map: Dictionary = circle_acc[circle_id] as Dictionary
		var cg_keys: Array = cg_map.keys()
		cg_keys.sort()
		for gid_v in cg_keys:
			var good_id: String = String(gid_v)
			var bucket: Array = cg_map[good_id] as Array
			var rec: Dictionary = _evaluate_bucket(
				good_id, int(bucket[0]), int(bucket[1]), bucket[2] as Dictionary,
				circle_min_bps, circle_min_ws, official_map, {"circle_id": circle_id}
			)
			cir_out[good_id] = rec
			var winner: String = String(rec["winner_owner_key"])
			if not winner.is_empty():
				all_winners_map[winner] = true
				var good_zh: String = String(_good_names_zh.get(good_id, good_id))
				if not circle_titles_by_owner.has(winner):
					circle_titles_by_owner[winner] = []
				(circle_titles_by_owner[winner] as Array).append({
					"good_id": good_id,
					"good_tier": int(_good_tiers.get(good_id, 0)),
					"share_bps": int(rec["winner_share_bps"]),
					"circle_id": circle_id,
					"title": "%s%s霸主" % [circle_short, good_zh],
					"level": "circle",
					"scope_id": circle_id,
				})
		new_circle_tables[circle_id] = cir_out

	var w_acc_keys: Array = world_acc.keys()
	w_acc_keys.sort()
	for gid_v in w_acc_keys:
		var good_id: String = String(gid_v)
		var bucket: Array = world_acc[good_id] as Array
		var rec: Dictionary = _evaluate_bucket(
			good_id, int(bucket[0]), int(bucket[1]), bucket[2] as Dictionary,
			world_min_bps, world_min_ws, official_map
		)
		new_world_tables[good_id] = rec
		var winner: String = String(rec["winner_owner_key"])
		if not winner.is_empty():
			all_winners_map[winner] = true
			var good_zh: String = String(_good_names_zh.get(good_id, good_id))
			var world_title: String = String(world_good_titles.get(good_id, "天下%s大戶" % good_zh))
			if not world_titles_by_owner.has(winner):
				world_titles_by_owner[winner] = []
			(world_titles_by_owner[winner] as Array).append({
				"good_id": good_id,
				"good_tier": int(_good_tiers.get(good_id, 0)),
				"share_bps": int(rec["winner_share_bps"]),
				"title": world_title,
				"level": "world",
				"scope_id": "world",
			})

	var new_summaries: Dictionary = {}
	var winner_keys_sorted: Array = all_winners_map.keys()
	winner_keys_sorted.sort()
	var def_title: String = String(_config["default_merchant_title"])

	for ok_v in winner_keys_sorted:
		var owner_key: String = String(ok_v)
		var w_list: Array = (world_titles_by_owner.get(owner_key, []) as Array).duplicate(true)
		w_list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if int(a["good_tier"]) != int(b["good_tier"]):
				return int(a["good_tier"]) > int(b["good_tier"])
			if int(a["share_bps"]) != int(b["share_bps"]):
				return int(a["share_bps"]) > int(b["share_bps"])
			return String(a["good_id"]) < String(b["good_id"])
		)
		var cir_list: Array = (circle_titles_by_owner.get(owner_key, []) as Array).duplicate(true)
		cir_list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if int(a["good_tier"]) != int(b["good_tier"]):
				return int(a["good_tier"]) > int(b["good_tier"])
			if int(a["share_bps"]) != int(b["share_bps"]):
				return int(a["share_bps"]) > int(b["share_bps"])
			if String(a["good_id"]) != String(b["good_id"]):
				return String(a["good_id"]) < String(b["good_id"])
			return String(a["circle_id"]) < String(b["circle_id"])
		)
		var c_list: Array = (city_titles_by_owner.get(owner_key, []) as Array).duplicate(true)
		c_list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if int(a["good_tier"]) != int(b["good_tier"]):
				return int(a["good_tier"]) > int(b["good_tier"])
			if int(a["share_bps"]) != int(b["share_bps"]):
				return int(a["share_bps"]) > int(b["share_bps"])
			if String(a["good_id"]) != String(b["good_id"]):
				return String(a["good_id"]) < String(b["good_id"])
			return String(a["city_id"]) < String(b["city_id"])
		)

		var primary_title: String = def_title
		var highest_tier: String = "none"
		var seat_count: int = 0
		if not w_list.is_empty():
			primary_title = String((w_list[0] as Dictionary)["title"])
			highest_tier = "world"
			seat_count = w_list.size()
		elif not cir_list.is_empty():
			primary_title = String((cir_list[0] as Dictionary)["title"])
			highest_tier = "circle"
			seat_count = cir_list.size()
		elif not c_list.is_empty():
			primary_title = String((c_list[0] as Dictionary)["title"])
			highest_tier = "city"
			seat_count = c_list.size()

		var display_title: String = (
			"%s（兼領 %d 席）" % [primary_title, seat_count - 1]
			if seat_count > 1
			else primary_title
		)
		new_summaries[owner_key] = {
			"primary_title": primary_title,
			"display_title": display_title,
			"highest_tier": highest_tier,
			"world_title_count": w_list.size(),
			"circle_title_count": cir_list.size(),
			"city_title_count": c_list.size(),
			"world_titles": w_list,
			"circle_titles": cir_list,
			"city_titles": c_list,
		}

	_last_computed_day = day
	_city_tables = new_city_tables
	_circle_tables = new_circle_tables
	_world_tables = new_world_tables
	_merchant_summaries = new_summaries


func get_merchant_title_summary(owner_key: String) -> Dictionary:
	if not _merchant_summaries.has(owner_key):
		return _build_default_summary()
	return _copy_summary(_merchant_summaries[owner_key] as Dictionary)


func is_circle_revealed(explored_port_ids: Array, circle_id: String) -> bool:
	if not _circle_ports.has(circle_id):
		return false
	var ports: Array = _circle_ports[circle_id] as Array
	if ports.is_empty():
		return false
	var threshold: int = mini(int(_config["circle_reveal_min_explored_ports"]), ports.size())
	var explored_map: Dictionary = {}
	for pid_v in explored_port_ids:
		explored_map[String(pid_v)] = true
	var found: int = 0
	for p_v in ports:
		if explored_map.has(String(p_v)):
			found += 1
	return found >= threshold


func is_world_revealed(explored_port_ids: Array) -> bool:
	var explored_map: Dictionary = {}
	for pid_v in explored_port_ids:
		explored_map[String(pid_v)] = true
	return explored_map.size() >= int(_config["world_reveal_min_explored_ports"])


func snapshot() -> Dictionary:
	var c_out: Dictionary = {}
	for cid in _city_tables:
		var gm: Dictionary = _city_tables[cid] as Dictionary
		var gm_out: Dictionary = {}
		for gid in gm:
			gm_out[String(gid)] = _copy_bucket_record(gm[gid] as Dictionary)
		c_out[String(cid)] = gm_out

	var cir_out: Dictionary = {}
	for cir in _circle_tables:
		var gm: Dictionary = _circle_tables[cir] as Dictionary
		var gm_out: Dictionary = {}
		for gid in gm:
			gm_out[String(gid)] = _copy_bucket_record(gm[gid] as Dictionary)
		cir_out[String(cir)] = gm_out

	var w_out: Dictionary = {}
	for gid in _world_tables:
		w_out[String(gid)] = _copy_bucket_record(_world_tables[gid] as Dictionary)

	var s_out: Dictionary = {}
	for ok in _merchant_summaries:
		s_out[String(ok)] = _copy_summary(_merchant_summaries[ok] as Dictionary)

	return {
		"last_computed_day": _last_computed_day,
		"city_tables": c_out,
		"circle_tables": cir_out,
		"world_tables": w_out,
		"merchant_summaries": s_out,
	}


func export_save_state() -> Dictionary:
	var snap: Dictionary = snapshot()
	snap["version"] = SAVE_VERSION
	return snap


func restore_save_state(state: Variant) -> void:
	if not (state is Dictionary) or not (state as Dictionary).has("last_computed_day"):
		_last_computed_day = -1
		_city_tables = {}
		_circle_tables = {}
		_world_tables = {}
		_merchant_summaries = {}
		return
	var d: Dictionary = state as Dictionary
	var day_v: Variant = d["last_computed_day"]
	if typeof(day_v) == TYPE_BOOL or typeof(day_v) != TYPE_INT:
		_last_computed_day = -1
		_city_tables = {}
		_circle_tables = {}
		_world_tables = {}
		_merchant_summaries = {}
		return
	_last_computed_day = int(day_v)

	var c_new: Dictionary = {}
	var rc_v: Variant = d.get("city_tables", null)
	if rc_v is Dictionary:
		for cid in (rc_v as Dictionary):
			var gm_v: Variant = (rc_v as Dictionary)[cid]
			if gm_v is Dictionary:
				var gm_out: Dictionary = {}
				for gid in (gm_v as Dictionary):
					var rec_v: Variant = (gm_v as Dictionary)[gid]
					if rec_v is Dictionary:
						gm_out[String(gid)] = _copy_bucket_record(rec_v as Dictionary)
				c_new[String(cid)] = gm_out
	_city_tables = c_new

	var cir_new: Dictionary = {}
	var rcir_v: Variant = d.get("circle_tables", null)
	if rcir_v is Dictionary:
		for cir in (rcir_v as Dictionary):
			var gm_v2: Variant = (rcir_v as Dictionary)[cir]
			if gm_v2 is Dictionary:
				var gm_out2: Dictionary = {}
				for gid2 in (gm_v2 as Dictionary):
					var rec_v2: Variant = (gm_v2 as Dictionary)[gid2]
					if rec_v2 is Dictionary:
						gm_out2[String(gid2)] = _copy_bucket_record(rec_v2 as Dictionary)
				cir_new[String(cir)] = gm_out2
	_circle_tables = cir_new

	var w_new: Dictionary = {}
	var rw_v: Variant = d.get("world_tables", null)
	if rw_v is Dictionary:
		for gid3 in (rw_v as Dictionary):
			var rec_v3: Variant = (rw_v as Dictionary)[gid3]
			if rec_v3 is Dictionary:
				w_new[String(gid3)] = _copy_bucket_record(rec_v3 as Dictionary)
	_world_tables = w_new

	var s_new: Dictionary = {}
	var rs_v: Variant = d.get("merchant_summaries", null)
	if rs_v is Dictionary:
		for ok in (rs_v as Dictionary):
			var summ_v: Variant = (rs_v as Dictionary)[ok]
			if summ_v is Dictionary:
				s_new[String(ok)] = _copy_summary(summ_v as Dictionary)
	_merchant_summaries = s_new
