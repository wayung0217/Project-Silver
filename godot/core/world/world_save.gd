extends RefCounted
## Layer 8 純整數無損存檔／讀檔協調器（WordSave）。
##
## 職責：
##   1. 編解碼核心所有純整數／有理數／PackedArray／非字串鍵 Dictionary（嚴禁 float 與 Object）；
##   2. 計算並核驗根目錄 6 份 data/*.json 之 SHA-256 指紋與 save_schema_version；
##   3. 對接 MultiCityWorld export_save_state() / restore_save_state() 達成盤中／日結 0 raw 零漂移重現；
##   4. 載入後即時執行全圖金錢／全球貨物／三大會計對帳五大紅線自檢，未全數為 0 立即拒絕載入。

const StrictJson = preload("res://core/io/strict_json.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const Int128Math = preload("res://core/num/int128_math.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const World = preload("res://core/world/world.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const Fleet = preload("res://core/shipping/fleet.gd")

const SAVE_SCHEMA_VERSION: int = 2
const MIN_COMPAT_SAVE_SCHEMA_VERSION: int = 1
const TAG_KEY: String = "__sv__"
const TAG_PI64: String = "pi64"
const TAG_PSA: String = "psa"
const TAG_DICT_MAP: String = "dm"
const PAIR_LEN: int = 2
const PAIR_KEY_POS: int = 0
const PAIR_VAL_POS: int = 1

const ERR_FLOAT_FORBIDDEN: String = "存檔資料嚴禁包含浮點數"
const ERR_SCHEMA_MISMATCH: String = "存檔結構版本不相容"
const ERR_DATA_HASH_MISMATCH: String = "世界基準資料指紋不相符，無法載入舊資料存檔"


static func _fail(msg: String) -> Dictionary:
	return {"ok": false, "error": msg}


## 將任意純整數／字串／PackedArray／巢狀容器轉為 StrictJson 可序列化且可無損還原之結構。
static func encode_value(val: Variant) -> Dictionary:
	var err_box := PackedStringArray([""])
	var encoded: Variant = _encode_raw(val, err_box)
	if err_box[0] != "":
		return _fail(err_box[0])
	return {"ok": true, "value": encoded}


static func _encode_raw(val: Variant, err_box: PackedStringArray) -> Variant:
	var t: int = typeof(val)
	if t == TYPE_INT or t == TYPE_STRING or t == TYPE_BOOL or t == TYPE_NIL:
		return val
	if t == TYPE_FLOAT:
		err_box[0] = ERR_FLOAT_FORBIDDEN
		return null
	if t == TYPE_PACKED_INT64_ARRAY:
		var pi: PackedInt64Array = val
		var out_i: Array = Array(pi)
		return {TAG_KEY: TAG_PI64, "v": out_i}
	if t == TYPE_PACKED_STRING_ARRAY:
		var ps: PackedStringArray = val
		var out_s: Array = Array(ps)
		return {TAG_KEY: TAG_PSA, "v": out_s}
	if t == TYPE_ARRAY:
		var arr: Array = val
		var n: int = arr.size()
		var out_a: Array = []
		out_a.resize(n)
		for i in range(n):
			var rv: Variant = _encode_raw(arr[i], err_box)
			if err_box[0] != "":
				return null
			out_a[i] = rv
		return out_a
	if t == TYPE_DICTIONARY:
		var d: Dictionary = val
		var all_str_keys: bool = true
		for k in d:
			if typeof(k) != TYPE_STRING or String(k) == TAG_KEY:
				all_str_keys = false
				break
		if all_str_keys:
			var out_d: Dictionary = {}
			for k in d:
				var rv: Variant = _encode_raw(d[k], err_box)
				if err_box[0] != "":
					return null
				out_d[k] = rv
			return out_d
		var rows: Array = []
		for k in d:
			var rk: Variant = _encode_raw(k, err_box)
			if err_box[0] != "":
				return null
			var rv: Variant = _encode_raw(d[k], err_box)
			if err_box[0] != "":
				return null
			var sk: Dictionary = StrictJson.stringify(rk)
			if not bool(sk.get("ok", false)):
				err_box[0] = String(sk.get("error", ""))
				return null
			rows.append([String(sk["text"]), rk, rv])
		rows.sort_custom(func(a: Array, b: Array) -> bool:
			return String(a[0]) < String(b[0]))
		var entries: Array = []
		entries.resize(rows.size())
		for i in range(rows.size()):
			var row: Array = rows[i]
			entries[i] = [row[1], row[2]]
		return {TAG_KEY: TAG_DICT_MAP, "e": entries}
	err_box[0] = "存檔編碼遇到不支援之型別 %d" % t
	return null


## 僅供 export_world_save 對剛由 export_save_state() 產出之獨佔容器使用：
## 驗證純整數／字串結構並就地替換 PackedArray／非字串鍵字典，免除整棵樹無謂重配。
static func _encode_owned_in_place(val: Variant, err_box: PackedStringArray) -> Variant:
	var t: int = typeof(val)
	if t == TYPE_INT or t == TYPE_STRING or t == TYPE_BOOL or t == TYPE_NIL:
		return val
	if t == TYPE_FLOAT:
		err_box[0] = ERR_FLOAT_FORBIDDEN
		return null
	if t == TYPE_PACKED_INT64_ARRAY:
		var pi: PackedInt64Array = val
		return {TAG_KEY: TAG_PI64, "v": Array(pi)}
	if t == TYPE_PACKED_STRING_ARRAY:
		var ps: PackedStringArray = val
		return {TAG_KEY: TAG_PSA, "v": Array(ps)}
	if t == TYPE_ARRAY:
		var arr: Array = val
		var n: int = arr.size()
		for i in range(n):
			var elem: Variant = arr[i]
			var et: int = typeof(elem)
			if et == TYPE_INT or et == TYPE_STRING or et == TYPE_BOOL or et == TYPE_NIL:
				continue
			var rv: Variant = _encode_owned_in_place(elem, err_box)
			if err_box[0] != "":
				return null
			arr[i] = rv
		return arr
	if t == TYPE_DICTIONARY:
		var d: Dictionary = val
		var all_str_keys: bool = true
		for k in d:
			if typeof(k) != TYPE_STRING or String(k) == TAG_KEY:
				all_str_keys = false
				break
		if all_str_keys:
			for k in d:
				var dv: Variant = d[k]
				var dt: int = typeof(dv)
				if dt == TYPE_INT or dt == TYPE_STRING or dt == TYPE_BOOL or dt == TYPE_NIL:
					continue
				var rv: Variant = _encode_owned_in_place(dv, err_box)
				if err_box[0] != "":
					return null
				d[k] = rv
			return d
		var rows: Array = []
		for k in d:
			var rk: Variant = _encode_owned_in_place(k, err_box)
			if err_box[0] != "":
				return null
			var rv: Variant = _encode_owned_in_place(d[k], err_box)
			if err_box[0] != "":
				return null
			var sk: Dictionary = StrictJson.stringify(rk)
			if not bool(sk.get("ok", false)):
				err_box[0] = String(sk.get("error", ""))
				return null
			rows.append([String(sk["text"]), rk, rv])
		rows.sort_custom(func(a: Array, b: Array) -> bool:
			return String(a[0]) < String(b[0]))
		var entries: Array = []
		entries.resize(rows.size())
		for i in range(rows.size()):
			var row: Array = rows[i]
			entries[i] = [row[1], row[2]]
		return {TAG_KEY: TAG_DICT_MAP, "e": entries}
	err_box[0] = "存檔編碼遇到不支援之型別 %d" % t
	return null


## 將 encode_value 輸出（經 StrictJson.parse 還原）精確解碼回核心原生型別。
static func decode_value(val: Variant) -> Dictionary:
	var t: int = typeof(val)
	if t == TYPE_NIL or t == TYPE_BOOL or t == TYPE_INT or t == TYPE_STRING:
		return {"ok": true, "value": val}
	if t == TYPE_FLOAT:
		return _fail(ERR_FLOAT_FORBIDDEN)
	if t == TYPE_ARRAY:
		var arr: Array = val
		var out_a: Array = []
		out_a.resize(arr.size())
		for i in range(arr.size()):
			var r: Dictionary = decode_value(arr[i])
			if not bool(r.get("ok", false)):
				return r
			out_a[i] = r["value"]
		return {"ok": true, "value": out_a}
	if t == TYPE_DICTIONARY:
		var d: Dictionary = val
		if d.has(TAG_KEY):
			var tag: Variant = d[TAG_KEY]
			if typeof(tag) != TYPE_STRING:
				return _fail("存檔型別標記無效")
			var tag_s: String = String(tag)
			if tag_s == TAG_PI64:
				var raw_v: Variant = d.get("v", null)
				if not (raw_v is Array):
					return _fail("存檔 pi64 欄位無效")
				var arr_i: Array = raw_v
				var pi := PackedInt64Array()
				pi.resize(arr_i.size())
				for i in range(arr_i.size()):
					if typeof(arr_i[i]) != TYPE_INT:
						return _fail("存檔 pi64 元素必須為整數")
					pi[i] = int(arr_i[i])
				return {"ok": true, "value": pi}
			if tag_s == TAG_PSA:
				var raw_s: Variant = d.get("v", null)
				if not (raw_s is Array):
					return _fail("存檔 psa 欄位無效")
				var arr_s: Array = raw_s
				var ps := PackedStringArray()
				ps.resize(arr_s.size())
				for i in range(arr_s.size()):
					if typeof(arr_s[i]) != TYPE_STRING:
						return _fail("存檔 psa 元素必須為字串")
					ps[i] = String(arr_s[i])
				return {"ok": true, "value": ps}
			if tag_s == TAG_DICT_MAP:
				var raw_e: Variant = d.get("e", null)
				if not (raw_e is Array):
					return _fail("存檔 dm 欄位無效")
				var out_m: Dictionary = {}
				for pair_v in (raw_e as Array):
					if not (pair_v is Array) or (pair_v as Array).size() != PAIR_LEN:
						return _fail("存檔 dm 項目長度錯誤")
					var pair: Array = pair_v
					var dk_res: Dictionary = decode_value(pair[PAIR_KEY_POS])
					if not bool(dk_res.get("ok", false)):
						return dk_res
					var dv_res: Dictionary = decode_value(pair[PAIR_VAL_POS])
					if not bool(dv_res.get("ok", false)):
						return dv_res
					out_m[dk_res["value"]] = dv_res["value"]
				return {"ok": true, "value": out_m}
			return _fail("未知存檔型別標記 %s" % tag_s)
		var out_d: Dictionary = {}
		for k_v in d.keys():
			if typeof(k_v) != TYPE_STRING:
				return _fail("JSON 物件鍵必須為字串")
			var dv_res: Dictionary = decode_value(d[k_v])
			if not bool(dv_res.get("ok", false)):
				return dv_res
			out_d[String(k_v)] = dv_res["value"]
		return {"ok": true, "value": out_d}
	return _fail("存檔解碼遇到不支援之型別 %d" % t)


## 計算根目錄 6 份標準世界資料 JSON 檔之確定性 SHA-256 指紋字典。
static func compute_data_sha256_bundle(data_dir: String = "") -> Dictionary:
	var dir_path: String = data_dir if not data_dir.is_empty() else RepoPaths.data_dir_actual()
	var hashes: Dictionary = {}
	for fname in WorldDataLoader.DATA_FILE_NAMES:
		var path: String = dir_path.path_join(String(fname))
		if not FileAccess.file_exists(path):
			return _fail("找不到資料檔 %s" % path)
		var raw_bytes: PackedByteArray = FileAccess.get_file_as_bytes(path)
		if raw_bytes.is_empty():
			return _fail("讀取資料檔失敗或檔案為空: %s" % path)
		var ctx := HashingContext.new()
		ctx.start(HashingContext.HASH_SHA256)
		ctx.update(raw_bytes)
		var digest: PackedByteArray = ctx.finish()
		hashes[String(fname)] = digest.hex_encode()
	return {"ok": true, "hashes": hashes}


static func describe_redlines_zh(redlines: Dictionary) -> String:
	var parts: PackedStringArray = PackedStringArray()
	var money_err: int = int(redlines.get("money_err_raw", 0))
	var goods_err: int = int(redlines.get("goods_max_diff_raw", 0))
	var cash_err: int = int(redlines.get("cash_max_diff_raw", 0))
	var fleet_err: int = int(redlines.get("fleet_max_diff_raw", 0))
	var lord_err: int = int(redlines.get("lord_div_max_diff_raw", 0))
	if money_err != 0:
		parts.append("全圖金錢守恆（差額 %d）" % money_err)
	if goods_err != 0:
		parts.append("全球貨物守恆（差額 %d）" % goods_err)
	if cash_err != 0:
		parts.append("現金調節對帳（差額 %d）" % cash_err)
	if fleet_err != 0:
		parts.append("船隊歸屬對帳（差額 %d）" % fleet_err)
	if lord_err != 0:
		parts.append("城主分部對帳（差額 %d）" % lord_err)
	return "、".join(parts)


## 於任意時刻（含盤中非第 24 tick 與日結後）核驗五大硬紅線皆為 0 raw。
static func verify_world_integrity(world: World) -> Dictionary:
	if world == null:
		return _fail("MultiCityWorld 為空")
	var ledger: Ledger = world.ledger()
	if ledger == null:
		return _fail("Ledger 為空")
	Int128Math.clear_error()
	var m_rep: Dictionary = ledger.verify_conservation(Ledger.NO_VALUE, true)
	if m_rep.is_empty():
		var merr: String = Int128Math.take_error()
		return _fail("全圖金錢守恆檢核失敗：%s" % merr)
	var money_err_raw: int = int(m_rep.get("imbalance_raw", -1))

	var cur_goods: Dictionary = world.snapshot_all_goods()
	var pending_c: Dictionary = {}
	var pending_s: Dictionary = {}
	var pending_op: Dictionary = {}
	var pending_arm: Dictionary = {}
	var pending_cbt: Dictionary = {}
	for cid_s in world.list_city_ids():
		var sim: SingleCitySimulation = world.get_city(cid_s)
		for gid_v in sim._pending_construction_consumed_raw:
			var gs: String = String(gid_v)
			pending_c[gs] = int(pending_c.get(gs, 0)) + int(sim._pending_construction_consumed_raw[gid_v])
		for gid_v in sim._pending_shipbuilding_consumed_raw:
			var gs2: String = String(gid_v)
			pending_s[gs2] = int(pending_s.get(gs2, 0)) + int(sim._pending_shipbuilding_consumed_raw[gid_v])
		for gid_v in sim._pending_official_procurement_consumed_raw:
			var gs3: String = String(gid_v)
			pending_op[gs3] = int(pending_op.get(gs3, 0)) + int(sim._pending_official_procurement_consumed_raw[gid_v])
	var tv_mgr: Variant = world.tavern_manager()
	if tv_mgr != null:
		var arm_map: Dictionary = (tv_mgr as Object).call("pending_armory_consumed_raw")
		for gid_v in arm_map:
			var gs4: String = String(gid_v)
			pending_arm[gs4] = int(pending_arm.get(gs4, 0)) + int(arm_map[gid_v])
	var nc_mgr: Variant = world.naval_combat()
	if nc_mgr != null:
		var cbt_map: Dictionary = (nc_mgr as Object).call("pending_combat_lost_goods_raw")
		for gid_v in cbt_map:
			var gs5: String = String(gid_v)
			pending_cbt[gs5] = int(pending_cbt.get(gs5, 0)) + int(cbt_map[gid_v])

	var gset: Dictionary = {}
	for d in [world._day_start_goods, cur_goods, pending_c, pending_s, pending_op, pending_arm, pending_cbt]:
		for gid_v in (d as Dictionary):
			gset[String(gid_v)] = true
	var goods_max_diff_raw: int = 0
	for gid_v in gset:
		var gs: String = String(gid_v)
		var start_q: int = int(world._day_start_goods.get(gs, 0))
		var now_q: int = (
			int(cur_goods.get(gs, 0))
			+ int(pending_c.get(gs, 0))
			+ int(pending_s.get(gs, 0))
			+ int(pending_op.get(gs, 0))
			+ int(pending_arm.get(gs, 0))
			+ int(pending_cbt.get(gs, 0))
		)
		var diff_q: int = absi(now_q - start_q)
		if diff_q > goods_max_diff_raw:
			goods_max_diff_raw = diff_q

	var acc: Accounting = world.accounting_engine()
	if acc == null:
		return _fail("AccountingEngine 為空")
	var acc_ctx: Dictionary = world.to_accounting_ctx()
	var cash_recon: Dictionary = acc.verify_cash_reconciliation(acc_ctx)
	var fleet_recon: Dictionary = acc.verify_fleet_to_owner_reconciliation(acc_ctx)
	var lord_recon: Dictionary = acc.verify_city_lord_division_reconciliation(acc_ctx)
	if cash_recon.is_empty() or fleet_recon.is_empty() or lord_recon.is_empty():
		return _fail("三大會計對帳回傳空值：%s" % Int128Math.take_error())

	var cash_diff: int = int(cash_recon.get("max_abs_diff_raw", -1))
	var fleet_diff: int = int(fleet_recon.get("max_abs_diff_raw", -1))
	var lord_diff: int = int(lord_recon.get("max_abs_diff_raw", -1))
	var redlines: Dictionary = {
		"money_err_raw": money_err_raw,
		"goods_max_diff_raw": goods_max_diff_raw,
		"cash_max_diff_raw": cash_diff,
		"fleet_max_diff_raw": fleet_diff,
		"lord_div_max_diff_raw": lord_diff,
	}
	if money_err_raw != 0 or goods_max_diff_raw != 0 or cash_diff != 0 or fleet_diff != 0 or lord_diff != 0:
		var warn_zh: String = describe_redlines_zh(redlines)
		return {
			"ok": false,
			"error": "五大守恆與會計紅線告警：%s" % warn_zh,
			"warning_zh": warn_zh,
			"redlines": redlines,
		}
	return {"ok": true, "redlines": redlines, "warning_zh": ""}


static func _player_fleet_summary(world: World, player_id: String) -> Dictionary:
	var fleet_count: int = 0
	var ship_count: int = 0
	if world == null or player_id.is_empty():
		return {"fleet_count": 0, "ship_count": 0}
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		var ref: Array = fl.owner_account_ref
		if ref.size() == 2 and String(ref[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER] and String(ref[1]) == player_id:
			fleet_count += 1
			ship_count += fl.ships.size()
	return {"fleet_count": fleet_count, "ship_count": ship_count}


static func _is_supported_schema_version(v: Variant) -> bool:
	if typeof(v) != TYPE_INT:
		return false
	var iv: int = int(v)
	return iv >= MIN_COMPAT_SAVE_SCHEMA_VERSION and iv <= SAVE_SCHEMA_VERSION


## 主執行緒快速快照（僅計算資料指紋、五紅線自檢、匯出純整數世界狀態與 UI 狀態，不做 encode_value 與 JSON 字串化）。
## G36A 防鎖死策略：即使五大守恆檢核異常仍照常建立快照寫入存檔，並回傳完整中文診斷資訊與日誌告警。
static func prepare_world_save_snapshot(
		built: Dictionary,
		meta: Dictionary = {},
		ui_session_state: Dictionary = {},
		data_dir: String = "") -> Dictionary:
	if not built.has("world") or not (built["world"] is World):
		return _fail("built 缺少有效的 MultiCityWorld")
	var world: World = built["world"]
	var hash_res: Dictionary = compute_data_sha256_bundle(data_dir)
	if not bool(hash_res.get("ok", false)):
		return hash_res

	var integ_res: Dictionary = verify_world_integrity(world)
	var integ_ok: bool = bool(integ_res.get("ok", false))
	var redlines: Dictionary = integ_res.get("redlines", {}) as Dictionary if integ_res.get("redlines", null) is Dictionary else {}
	var warn_zh: String = String(integ_res.get("warning_zh", ""))
	if not integ_ok:
		if warn_zh.is_empty():
			warn_zh = String(integ_res.get("error", "五大守恆與會計紅線檢核異常"))
		push_warning("[WorldSave] 存檔守恆告警（仍繼續寫入以免遺失進度）：%s" % warn_zh)

	var raw_world_state: Dictionary = world.export_save_state()
	var p_id: String = String(meta.get("player_id", built.get("player_id", "") if built.get("player_id", null) != null else ""))
	var home_pid: String = String(meta.get("home_port_id", built.get("player_home_port_id", "") if built.get("player_home_port_id", null) != null else ""))
	var p_silver_raw: int = 0
	if not p_id.is_empty():
		var p_idx: int = world.ledger().find_account(Ledger.AccountType.PLAYER, p_id)
		if p_idx >= 0:
			p_silver_raw = world.ledger().balance_of(p_idx)
	var fl_sum: Dictionary = _player_fleet_summary(world, p_id)

	var header: Dictionary = {
		"save_schema_version": SAVE_SCHEMA_VERSION,
		"data_sha256_bundle": hash_res["hashes"],
		"save_label": String(meta.get("save_label", "")),
		"save_kind": String(meta.get("save_kind", "manual")),
		"saved_unix_sec": int(meta.get("saved_unix_sec", 0)),
		"player_id": p_id,
		"firm_name": String(meta.get("firm_name", "")),
		"home_port_id": home_pid,
		"day_index": world.current_day(),
		"tick_index": world.current_tick(),
		"ticks_per_day": int(world.config().get("ticks_per_day", 24)),
		"money_scale": int(world.ledger().money_scale),
		"player_silver_raw": p_silver_raw,
		"player_fleet_count": int(fl_sum["fleet_count"]),
		"player_ship_count": int(fl_sum["ship_count"]),
		"seed": int(meta.get("seed", 0)),
		"city_expansion_max_events": int(meta.get("city_expansion_max_events", 0)),
		"initial_fleet_id": String(meta.get("initial_fleet_id", built.get("player_initial_fleet_id", "player_fleet_1") if built.get("player_initial_fleet_id", null) != null else "")),
		"initial_ship_type_id": String(meta.get("initial_ship_type_id", "fuchuan")),
		"rival_count": int(meta.get("rival_count", 0)),
		"rival_starting_preset_id": String(meta.get("rival_starting_preset_id", "")),
		"rival_aggression": String(meta.get("rival_aggression", "")),
		"mirror_player_start": bool(meta.get("mirror_player_start", built.get("mirror_player_start", false))),
		"rival_difficulty_preset": String(meta.get("rival_difficulty_preset", built.get("rival_difficulty_preset", ""))),
		"rival_trade_fleet_profile": String(meta.get("rival_trade_fleet_profile", built.get("rival_trade_fleet_profile", ""))),
		"rival_industry_profile": String(meta.get("rival_industry_profile", built.get("rival_industry_profile", ""))),
		"rival_politics_profile": String(meta.get("rival_politics_profile", built.get("rival_politics_profile", ""))),
		"integrity_ok": integ_ok,
		"integrity_warning_zh": warn_zh,
	}
	return {
		"ok": true,
		"header": header,
		"raw_world_state": raw_world_state,
		"raw_ui_session_state": ui_session_state,
		"redlines": redlines,
		"integrity_ok": integ_ok,
		"integrity_warning_zh": warn_zh,
	}


## 可於背景執行緒執行：對獨佔快照進行零浮點驗證、PackedArray 編碼與嚴格 JSON 字串化。
static func finalize_world_save_bundle(snapshot: Dictionary) -> Dictionary:
	if not bool(snapshot.get("ok", false)):
		return snapshot
	var err_box := PackedStringArray([""])
	var enc_world_val: Variant = _encode_owned_in_place(snapshot["raw_world_state"], err_box)
	if err_box[0] != "":
		return _fail(err_box[0])
	var enc_ui: Dictionary = encode_value(snapshot["raw_ui_session_state"])
	if not bool(enc_ui.get("ok", false)):
		return enc_ui
	var save_dict: Dictionary = {
		"header": snapshot["header"],
		"world_state": enc_world_val,
		"ui_session_state": enc_ui["value"],
	}
	var json_res: Dictionary = StrictJson.stringify_prevalidated(save_dict)
	if not bool(json_res.get("ok", false)):
		return json_res
	return {
		"ok": true,
		"save_dict": save_dict,
		"json_text": json_res["text"],
		"redlines": snapshot.get("redlines", {}),
		"integrity_ok": bool(snapshot.get("integrity_ok", true)),
		"integrity_warning_zh": String(snapshot.get("integrity_warning_zh", "")),
	}


## 匯出完整世界與 UI 會話為可嚴格序列化之純整數存檔字典與規範 JSON 字串。
static func export_world_save(
		built: Dictionary,
		meta: Dictionary = {},
		ui_session_state: Dictionary = {},
		data_dir: String = "") -> Dictionary:
	var snap: Dictionary = prepare_world_save_snapshot(built, meta, ui_session_state, data_dir)
	if not bool(snap.get("ok", false)):
		return snap
	return finalize_world_save_bundle(snap)


static func parse_save_json(json_text: String) -> Dictionary:
	var pr: Dictionary = StrictJson.parse(json_text, false)
	if not bool(pr.get("ok", false)):
		return _fail("存檔 JSON 解析失敗: %s" % String(pr.get("error", "")))
	if not (pr["value"] is Dictionary):
		return _fail("存檔根結構必須為物件")
	return {"ok": true, "save_dict": pr["value"]}


static func inspect_save_header(json_text: String, data_dir: String = "") -> Dictionary:
	var parsed: Dictionary = parse_save_json(json_text)
	if not bool(parsed.get("ok", false)):
		return parsed
	var sd: Dictionary = parsed["save_dict"]
	if not (sd.get("header", null) is Dictionary):
		return _fail("存檔缺少 header 區段")
	var hdr: Dictionary = sd["header"]
	if not _is_supported_schema_version(hdr.get("save_schema_version", null)):
		return _fail(ERR_SCHEMA_MISMATCH)
	var live_hash: Dictionary = compute_data_sha256_bundle(data_dir)
	if not bool(live_hash.get("ok", false)):
		return live_hash
	var saved_hash: Variant = hdr.get("data_sha256_bundle", null)
	if not (saved_hash is Dictionary) or saved_hash != live_hash["hashes"]:
		return _fail(ERR_DATA_HASH_MISMATCH)
	return {"ok": true, "header": hdr.duplicate(true)}


## 由純整數 save_dict 建立全新 MultiCityWorld、還原全部狀態並自動驗算五大紅線。
static func load_world_from_save_dict(save_dict: Dictionary, data_dir: String = "") -> Dictionary:
	if not (save_dict.get("header", null) is Dictionary):
		return _fail("存檔缺少 header 區段")
	var hdr: Dictionary = save_dict["header"]
	if not _is_supported_schema_version(hdr.get("save_schema_version", null)):
		return _fail(ERR_SCHEMA_MISMATCH)

	var live_hash: Dictionary = compute_data_sha256_bundle(data_dir)
	if not bool(live_hash.get("ok", false)):
		return live_hash
	var saved_hash: Variant = hdr.get("data_sha256_bundle", null)
	if not (saved_hash is Dictionary) or saved_hash != live_hash["hashes"]:
		return _fail(ERR_DATA_HASH_MISMATCH)

	if not (save_dict.get("world_state", null) is Dictionary):
		return _fail("存檔缺少 world_state")
	var dec_world: Dictionary = decode_value(save_dict["world_state"])
	if not bool(dec_world.get("ok", false)):
		return dec_world
	if not (dec_world["value"] is Dictionary):
		return _fail("world_state 解碼後型別無效")

	var ui_raw: Variant = save_dict.get("ui_session_state", {})
	var dec_ui: Dictionary = decode_value(ui_raw)
	if not bool(dec_ui.get("ok", false)):
		return dec_ui

	var build_overrides: Dictionary = {
		"seed_override": int(hdr.get("seed", 0)),
	}
	var max_ev: int = int(hdr.get("city_expansion_max_events", 0))
	if max_ev > 0:
		build_overrides["city_expansion_max_events"] = max_ev
	var rc_saved: int = int(hdr.get("rival_count", 0))
	if rc_saved > 0:
		build_overrides["rival_count"] = rc_saved
	var rsp_saved: String = String(hdr.get("rival_starting_preset_id", ""))
	if not rsp_saved.is_empty():
		build_overrides["rival_starting_preset_id"] = rsp_saved
	var rag_saved: String = String(hdr.get("rival_aggression", ""))
	if not rag_saved.is_empty():
		build_overrides["rival_aggression"] = rag_saved
	build_overrides["mirror_player_start"] = false
	var rdiff_saved: String = String(hdr.get("rival_difficulty_preset", ""))
	if not rdiff_saved.is_empty():
		build_overrides["rival_difficulty_preset"] = rdiff_saved
	var rtf_saved: String = String(hdr.get("rival_trade_fleet_profile", ""))
	if not rtf_saved.is_empty():
		build_overrides["rival_trade_fleet_profile"] = rtf_saved
	var rind_saved: String = String(hdr.get("rival_industry_profile", ""))
	if not rind_saved.is_empty():
		build_overrides["rival_industry_profile"] = rind_saved
	var rpol_saved: String = String(hdr.get("rival_politics_profile", ""))
	if not rpol_saved.is_empty():
		build_overrides["rival_politics_profile"] = rpol_saved

	var p_id: String = String(hdr.get("player_id", ""))
	var home_pid: String = String(hdr.get("home_port_id", ""))
	if not p_id.is_empty() and not home_pid.is_empty():
		build_overrides["player_start"] = {
			"player_id": p_id,
			"home_port_id": home_pid,
			"starting_cash": "0",
			"fleet_id": String(hdr.get("initial_fleet_id", "player_fleet_1")),
			"ship_id": "__restore_placeholder_ship__",
			"ship_type_id": String(hdr.get("initial_ship_type_id", "fuchuan")),
			"create_home_warehouse": false,
		}

	var build_res: Dictionary = WorldBuilder.load_and_build_world(data_dir, build_overrides)
	if not bool(build_res.get("ok", false)):
		return build_res

	var built: Dictionary = build_res["built"]
	var world: World = built["world"]
	var rest_res: Dictionary = world.restore_save_state(
		dec_world["value"] as Dictionary,
		built["ship_types"] as Dictionary,
		built["price_model"] as Object
	)
	if not bool(rest_res.get("ok", false)):
		return rest_res

	var integ_res: Dictionary = verify_world_integrity(world)
	var integ_ok: bool = bool(integ_res.get("ok", false))
	var redlines: Dictionary = integ_res.get("redlines", {}) as Dictionary if integ_res.get("redlines", null) is Dictionary else {}
	var warn_zh: String = String(integ_res.get("warning_zh", ""))
	if not integ_ok:
		if warn_zh.is_empty():
			warn_zh = String(integ_res.get("error", "五大守恆與會計紅線檢核異常"))
		push_warning("[WorldSave] 讀檔守恆告警（仍還原進度以免鎖死存檔）：%s" % warn_zh)

	return {
		"ok": true,
		"built": built,
		"header": hdr.duplicate(true),
		"ui_session_state": dec_ui["value"],
		"redlines": redlines,
		"integrity_ok": integ_ok,
		"integrity_warning_zh": warn_zh,
	}


static func load_world_from_json(json_text: String, data_dir: String = "") -> Dictionary:
	var parsed: Dictionary = parse_save_json(json_text)
	if not bool(parsed.get("ok", false)):
		return parsed
	return load_world_from_save_dict(parsed["save_dict"] as Dictionary, data_dir)
