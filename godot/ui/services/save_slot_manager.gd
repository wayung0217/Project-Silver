extends RefCounted
## user://saves/ 存檔槽位管理服務（G6B Batch 2）：
##   1. 支援 3 格輪替自動存檔（auto_1～auto_3，唯讀不可手動覆寫）與 10 格手動存檔（slot_01～slot_10）；
##   2. 所有檔寫入均採暫存檔（.tmp）＋ 備份（.bak）原子替換，避免斷電或寫入失敗毀損舊檔；
##   3. 清單掃描與主選單「繼續遊戲」僅讀取輕量 .meta.json 表頭（不讀 2.2 MB 完整快照）；
##   4. 讀取時強制經由 WorldSave／GameSession 檢驗資料雜湊與五大 0 raw 紅線，失敗絕不污染現役世界；
##   5. 測試環境可注入獨立測試目錄並提供安全清理介面（嚴禁誤刪預設 user://saves）。

const StrictJson = preload("res://core/io/strict_json.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const GameSession = preload("res://ui/services/game_session.gd")

const DEFAULTS_CONFIG_PATH: String = "res://ui/config/new_game_defaults.json"
const BACKUP_SUFFIX: String = ".bak"
const DISPLAY_SILVER_DECIMALS: int = 2
const AUTOSAVE_DEFAULT_INTERVAL_DAYS: int = 30
const SLOT_ZERO_PAD_WIDTH: int = 2
const DEFAULT_MIN_PORT_INDEX: int = 0

var _defaults: Dictionary = {}
var _default_save_dir: String = "user://saves"
var _save_dir: String = "user://saves"
var _autosave_slot_count: int = 3
var _manual_slot_count: int = 10
var _autosave_interval_days: int = AUTOSAVE_DEFAULT_INTERVAL_DAYS
var _autosave_prefix: String = "auto_"
var _manual_prefix: String = "slot_"
var _autosave_index_filename: String = "autosave_index.json"
var _save_suffix: String = ".sav.json"
var _meta_suffix: String = ".meta.json"
var _temp_suffix: String = ".tmp"
var _save_label_max_chars: int = 28

# G13 背景自動存檔寫盤執行緒（主執行緒建立不可變字串快照，背景僅做原子寫檔 I/O）
var _bg_save_thread: Thread = null
var _bg_save_last_res: Dictionary = {}


func _init(p_save_dir: String = "") -> void:
	_load_defaults()
	if not p_save_dir.is_empty():
		set_save_dir(p_save_dir)


func _load_defaults() -> void:
	var fallback: Dictionary = GameSession.DEFAULT_DEFAULTS
	_defaults = fallback.duplicate(true)
	var f: FileAccess = FileAccess.open(DEFAULTS_CONFIG_PATH, FileAccess.READ)
	if f != null:
		var txt: String = f.get_as_text()
		f.close()
		var pr: Dictionary = StrictJson.parse(txt, false)
		if bool(pr.get("ok", false)) and pr.get("value", null) is Dictionary:
			_defaults = pr["value"] as Dictionary
	_default_save_dir = String(_defaults.get("save_dir_default", "user://saves"))
	_save_dir = _default_save_dir
	_autosave_slot_count = maxi(1, int(_defaults.get("autosave_slot_count", 3)))
	_manual_slot_count = maxi(1, int(_defaults.get("manual_slot_count", 10)))
	_autosave_interval_days = maxi(1, int(_defaults.get("autosave_interval_days", AUTOSAVE_DEFAULT_INTERVAL_DAYS)))
	_autosave_prefix = String(_defaults.get("autosave_slot_prefix", "auto_"))
	_manual_prefix = String(_defaults.get("manual_slot_prefix", "slot_"))
	_autosave_index_filename = String(_defaults.get("autosave_index_filename", "autosave_index.json"))
	_save_suffix = String(_defaults.get("save_file_suffix", ".sav.json"))
	_meta_suffix = String(_defaults.get("meta_file_suffix", ".meta.json"))
	_temp_suffix = String(_defaults.get("temp_file_suffix", ".tmp"))
	_save_label_max_chars = maxi(4, int(_defaults.get("save_label_max_chars", 28)))


func set_save_dir(dir_path: String) -> void:
	var cleaned: String = dir_path.strip_edges()
	while cleaned.ends_with("/") and cleaned != "user://":
		cleaned = cleaned.left(cleaned.length() - 1)
	if cleaned.is_empty():
		cleaned = _default_save_dir
	_save_dir = cleaned


func save_dir() -> String:
	return _save_dir


func default_save_dir() -> String:
	return _default_save_dir


func autosave_slot_count() -> int:
	return _autosave_slot_count


func manual_slot_count() -> int:
	return _manual_slot_count


func autosave_interval_days() -> int:
	return _autosave_interval_days


func list_auto_slot_ids() -> PackedStringArray:
	var out := PackedStringArray()
	for i in range(_autosave_slot_count):
		out.append("%s%d" % [_autosave_prefix, i + 1])
	return out


func list_manual_slot_ids() -> PackedStringArray:
	var out := PackedStringArray()
	for i in range(_manual_slot_count):
		var num_s: String = ("%0" + str(SLOT_ZERO_PAD_WIDTH) + "d") % (i + 1)
		out.append("%s%s" % [_manual_prefix, num_s])
	return out


func is_auto_slot(slot_id: String) -> bool:
	return list_auto_slot_ids().has(slot_id)


func is_manual_slot(slot_id: String) -> bool:
	return list_manual_slot_ids().has(slot_id)


func is_valid_slot_id(slot_id: String) -> bool:
	return is_auto_slot(slot_id) or is_manual_slot(slot_id)


func slot_sav_path(slot_id: String) -> String:
	return _save_dir.path_join("%s%s" % [slot_id, _save_suffix])


func slot_meta_path(slot_id: String) -> String:
	return _save_dir.path_join("%s%s" % [slot_id, _meta_suffix])


func autosave_index_path() -> String:
	return _save_dir.path_join(_autosave_index_filename)


func _ensure_save_dir_exists() -> Dictionary:
	var gdir: String = ProjectSettings.globalize_path(_save_dir)
	if DirAccess.dir_exists_absolute(gdir):
		return {"ok": true, "global_dir": gdir}
	var err: Error = DirAccess.make_dir_recursive_absolute(gdir)
	if err != OK:
		return {"ok": false, "error": "無法建立存檔目錄：%s（錯誤碼 %d）" % [gdir, err]}
	return {"ok": true, "global_dir": gdir}


func _write_text_atomic(virtual_path: String, content: String) -> Dictionary:
	var dir_res: Dictionary = _ensure_save_dir_exists()
	if not bool(dir_res.get("ok", false)):
		return dir_res

	var tmp_virtual: String = "%s%s" % [virtual_path, _temp_suffix]
	var f: FileAccess = FileAccess.open(tmp_virtual, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "無法寫入暫存檔：%s" % tmp_virtual}
	f.store_string(content)
	var write_err: Error = f.get_error()
	f.flush()
	f.close()
	if write_err != OK or not FileAccess.file_exists(tmp_virtual):
		return {"ok": false, "error": "暫存檔寫入不完整：%s" % tmp_virtual}

	var g_target: String = ProjectSettings.globalize_path(virtual_path)
	var g_tmp: String = ProjectSettings.globalize_path(tmp_virtual)
	var g_bak: String = "%s%s" % [g_target, BACKUP_SUFFIX]

	if FileAccess.file_exists(g_bak):
		DirAccess.remove_absolute(g_bak)

	var had_existing: bool = FileAccess.file_exists(g_target)
	if had_existing:
		var bak_err: Error = DirAccess.rename_absolute(g_target, g_bak)
		if bak_err != OK:
			DirAccess.remove_absolute(g_tmp)
			return {"ok": false, "error": "備份舊存檔失敗（錯誤碼 %d）" % bak_err}

	var ren_err: Error = DirAccess.rename_absolute(g_tmp, g_target)
	if ren_err != OK:
		if had_existing and FileAccess.file_exists(g_bak):
			DirAccess.rename_absolute(g_bak, g_target)
		DirAccess.remove_absolute(g_tmp)
		return {"ok": false, "error": "取代正式存檔失敗（錯誤碼 %d）" % ren_err}

	if had_existing and FileAccess.file_exists(g_bak):
		DirAccess.remove_absolute(g_bak)
	return {"ok": true, "path": virtual_path}


func _resolve_unix_sec(saved_unix_sec: int) -> int:
	if saved_unix_sec > 0:
		return saved_unix_sec
	var dt: Dictionary = Time.get_datetime_dict_from_system(false)
	return int(Time.get_unix_time_from_datetime_dict(dt))


func _default_save_label(session: GameSession, is_auto: bool) -> String:
	var era_short: String = session.format_era_date_short()
	var home_zh: String = session.node_name_zh(session.player_home_port_id())
	var prefix_s: String = "自動存檔 · " if is_auto else ""
	var raw_lbl: String = "%s%s · %s（%s）" % [prefix_s, session.player_display_name(), era_short, home_zh]
	if raw_lbl.length() > _save_label_max_chars:
		raw_lbl = raw_lbl.substr(0, _save_label_max_chars)
	return raw_lbl


func is_autosave_in_flight() -> bool:
	return _bg_save_thread != null and _bg_save_thread.is_started()


func wait_for_pending_autosave() -> Dictionary:
	if _bg_save_thread == null:
		return _bg_save_last_res
	if _bg_save_thread.is_started():
		var res_v: Variant = _bg_save_thread.wait_to_finish()
		if res_v is Dictionary:
			_bg_save_last_res = res_v as Dictionary
	_bg_save_thread = null
	return _bg_save_last_res


func _write_global_text_atomic(g_dir: String, g_target: String, content: String, tmp_suffix: String) -> Dictionary:
	if not DirAccess.dir_exists_absolute(g_dir):
		var derr: Error = DirAccess.make_dir_recursive_absolute(g_dir)
		if derr != OK:
			return {"ok": false, "error": "無法建立存檔目錄：%s（錯誤碼 %d）" % [g_dir, derr]}

	var g_tmp: String = "%s%s" % [g_target, tmp_suffix]
	var g_bak: String = "%s%s" % [g_target, BACKUP_SUFFIX]
	var f: FileAccess = FileAccess.open(g_tmp, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "無法寫入暫存檔：%s" % g_tmp}
	f.store_string(content)
	var write_err: Error = f.get_error()
	f.flush()
	f.close()
	if write_err != OK or not FileAccess.file_exists(g_tmp):
		return {"ok": false, "error": "暫存檔寫入不完整：%s" % g_tmp}

	if FileAccess.file_exists(g_bak):
		DirAccess.remove_absolute(g_bak)

	var had_existing: bool = FileAccess.file_exists(g_target)
	if had_existing:
		var bak_err: Error = DirAccess.rename_absolute(g_target, g_bak)
		if bak_err != OK:
			DirAccess.remove_absolute(g_tmp)
			return {"ok": false, "error": "備份舊存檔失敗（錯誤碼 %d）" % bak_err}

	var ren_err: Error = DirAccess.rename_absolute(g_tmp, g_target)
	if ren_err != OK:
		if had_existing and FileAccess.file_exists(g_bak):
			DirAccess.rename_absolute(g_bak, g_target)
		DirAccess.remove_absolute(g_tmp)
		return {"ok": false, "error": "取代正式存檔失敗（錯誤碼 %d）" % ren_err}

	if had_existing and FileAccess.file_exists(g_bak):
		DirAccess.remove_absolute(g_bak)
	return {"ok": true, "path": g_target}


func _build_meta_dict(session: GameSession, slot_id: String, is_auto: bool, clean_lbl: String, save_kind: String, use_unix: int, hdr: Dictionary) -> Dictionary:
	var time_str: String = Time.get_datetime_string_from_unix_time(use_unix, false).replace("T", " ")
	var home_id: String = String(hdr.get("home_port_id", session.player_home_port_id()))
	var raw_day_index: int = maxi(0, int(hdr.get("day_index", session.world().current_day())))
	return {
		"slot_id": slot_id,
		"is_auto": is_auto,
		"save_schema_version": int(hdr.get("save_schema_version", WorldSave.SAVE_SCHEMA_VERSION)),
		"data_sha256_bundle": hdr.get("data_sha256_bundle", {}),
		"save_label": clean_lbl,
		"save_kind": save_kind,
		"saved_unix_sec": use_unix,
		"saved_time_text": time_str,
		"player_id": String(hdr.get("player_id", session.player_id())),
		"firm_name": String(hdr.get("firm_name", session.player_display_name())),
		"home_port_id": home_id,
		"home_port_name_zh": session.node_name_zh(home_id),
		"era_date_text": session.format_era_date_short(),
		"day_index": raw_day_index,
		"day_display": raw_day_index + 1,
		"tick_index": int(hdr.get("tick_index", session.world().current_tick())),
		"ticks_per_day": int(hdr.get("ticks_per_day", 24)),
		"money_scale": int(hdr.get("money_scale", session.money_scale())),
		"player_silver_raw": int(hdr.get("player_silver_raw", session.player_silver_raw())),
		"player_silver_text": session.format_player_silver_2dp(),
		"player_fleet_count": int(hdr.get("player_fleet_count", 0)),
		"player_ship_count": int(hdr.get("player_ship_count", 0)),
		"seed": int(hdr.get("seed", session.effective_seed())),
	}


func _prepare_slot_snapshot(
		session: GameSession,
		slot_id: String,
		is_auto: bool,
		save_label: String,
		ui_view_state: Dictionary,
		saved_unix_sec: int,
		data_dir: String = "") -> Dictionary:
	if session == null or not session.is_ready():
		return {"ok": false, "error": "尚無進行中的遊戲可存檔"}
	if not is_valid_slot_id(slot_id):
		return {"ok": false, "error": "無效的存檔槽位：%s" % slot_id}

	var use_unix: int = _resolve_unix_sec(saved_unix_sec)
	var clean_lbl: String = save_label.strip_edges()
	if clean_lbl.is_empty():
		clean_lbl = _default_save_label(session, is_auto)
	elif clean_lbl.length() > _save_label_max_chars:
		clean_lbl = clean_lbl.substr(0, _save_label_max_chars)

	var save_kind: String = "autosave" if is_auto else "manual"
	var snap_res: Dictionary = session.prepare_session_save_snapshot(
		clean_lbl, ui_view_state, use_unix, save_kind, data_dir
	)
	if not bool(snap_res.get("ok", false)):
		return snap_res

	var hdr: Dictionary = snap_res["header"] as Dictionary
	var meta_dict: Dictionary = _build_meta_dict(session, slot_id, is_auto, clean_lbl, save_kind, use_unix, hdr)
	return {
		"ok": true,
		"slot_id": slot_id,
		"is_auto": is_auto,
		"use_unix": use_unix,
		"meta": meta_dict,
		"snapshot": snap_res,
		"sav_path": slot_sav_path(slot_id),
		"meta_path": slot_meta_path(slot_id),
		"g_dir": ProjectSettings.globalize_path(_save_dir),
		"g_sav_path": ProjectSettings.globalize_path(slot_sav_path(slot_id)),
		"g_meta_path": ProjectSettings.globalize_path(slot_meta_path(slot_id)),
		"tmp_suffix": _temp_suffix,
	}


func _prepare_slot_bundle(
		session: GameSession,
		slot_id: String,
		is_auto: bool,
		save_label: String,
		ui_view_state: Dictionary,
		saved_unix_sec: int,
		data_dir: String = "") -> Dictionary:
	var snap_job: Dictionary = _prepare_slot_snapshot(session, slot_id, is_auto, save_label, ui_view_state, saved_unix_sec, data_dir)
	if not bool(snap_job.get("ok", false)):
		return snap_job
	var fin_res: Dictionary = WorldSave.finalize_world_save_bundle(snap_job["snapshot"] as Dictionary)
	if not bool(fin_res.get("ok", false)):
		return fin_res
	var meta_json_res: Dictionary = StrictJson.stringify(snap_job["meta"] as Dictionary)
	if not bool(meta_json_res.get("ok", false)):
		return meta_json_res
	snap_job.erase("snapshot")
	snap_job["sav_text"] = String(fin_res["json_text"])
	snap_job["meta_text"] = String(meta_json_res["text"])
	snap_job["integrity_ok"] = bool(fin_res.get("integrity_ok", true))
	snap_job["integrity_warning_zh"] = String(fin_res.get("integrity_warning_zh", ""))
	snap_job["redlines"] = fin_res.get("redlines", {})
	return snap_job


func _write_slot_bundle(
		session: GameSession,
		slot_id: String,
		is_auto: bool,
		save_label: String,
		ui_view_state: Dictionary,
		saved_unix_sec: int,
		data_dir: String = "") -> Dictionary:
	var prep: Dictionary = _prepare_slot_bundle(session, slot_id, is_auto, save_label, ui_view_state, saved_unix_sec, data_dir)
	if not bool(prep.get("ok", false)):
		return prep
	var wr_sav: Dictionary = _write_text_atomic(String(prep["sav_path"]), String(prep["sav_text"]))
	if not bool(wr_sav.get("ok", false)):
		return wr_sav
	var wr_meta: Dictionary = _write_text_atomic(String(prep["meta_path"]), String(prep["meta_text"]))
	if not bool(wr_meta.get("ok", false)):
		return wr_meta
	return {
		"ok": true,
		"slot_id": slot_id,
		"is_auto": is_auto,
		"meta": prep["meta"],
		"sav_path": prep["sav_path"],
		"meta_path": prep["meta_path"],
		"integrity_ok": bool(prep.get("integrity_ok", true)),
		"integrity_warning_zh": String(prep.get("integrity_warning_zh", "")),
		"redlines": prep.get("redlines", {}),
	}


func _bg_write_autosave_job(job: Dictionary) -> Dictionary:
	var sav_text: String = ""
	var meta_text: String = ""
	var integ_ok: bool = bool(job.get("integrity_ok", true))
	var integ_warn: String = String(job.get("integrity_warning_zh", ""))
	var redlines: Dictionary = job.get("redlines", {}) as Dictionary if job.get("redlines", null) is Dictionary else {}
	if job.has("snapshot"):
		var fin_res: Dictionary = WorldSave.finalize_world_save_bundle(job["snapshot"] as Dictionary)
		if not bool(fin_res.get("ok", false)):
			return fin_res
		sav_text = String(fin_res["json_text"])
		integ_ok = bool(fin_res.get("integrity_ok", integ_ok))
		integ_warn = String(fin_res.get("integrity_warning_zh", integ_warn))
		redlines = fin_res.get("redlines", redlines) as Dictionary if fin_res.get("redlines", null) is Dictionary else redlines
		var meta_js: Dictionary = StrictJson.stringify(job["meta"] as Dictionary)
		if not bool(meta_js.get("ok", false)):
			return meta_js
		meta_text = String(meta_js["text"])
	else:
		sav_text = String(job["sav_text"])
		meta_text = String(job["meta_text"])
	var idx_text: String = String(job.get("idx_text", ""))
	if idx_text.is_empty() and job.has("idx_dict"):
		var idx_js: Dictionary = StrictJson.stringify(job["idx_dict"] as Dictionary)
		idx_text = String(idx_js["text"]) if bool(idx_js.get("ok", false)) else "{}"
	var g_dir: String = String(job["g_dir"])
	var tmp_suf: String = String(job["tmp_suffix"])
	var wr_sav: Dictionary = _write_global_text_atomic(g_dir, String(job["g_sav_path"]), sav_text, tmp_suf)
	if not bool(wr_sav.get("ok", false)):
		return wr_sav
	var wr_meta: Dictionary = _write_global_text_atomic(g_dir, String(job["g_meta_path"]), meta_text, tmp_suf)
	if not bool(wr_meta.get("ok", false)):
		return wr_meta
	_write_global_text_atomic(g_dir, String(job["g_idx_path"]), idx_text, tmp_suf)
	return {
		"ok": true,
		"slot_id": String(job["slot_id"]),
		"is_auto": true,
		"meta": job["meta"],
		"sav_path": String(job["sav_path"]),
		"meta_path": String(job["meta_path"]),
		"integrity_ok": integ_ok,
		"integrity_warning_zh": integ_warn,
		"redlines": redlines,
	}


func save_to_slot(
		session: GameSession,
		slot_id: String,
		save_label: String = "",
		ui_view_state: Dictionary = {},
		saved_unix_sec: int = 0,
		data_dir: String = "") -> Dictionary:
	wait_for_pending_autosave()
	if is_auto_slot(slot_id):
		return {"ok": false, "error": "自動存檔槽不可由玩家手動覆寫"}
	if not is_manual_slot(slot_id):
		return {"ok": false, "error": "無效的手動存檔槽位：%s" % slot_id}
	return _write_slot_bundle(session, slot_id, false, save_label, ui_view_state, saved_unix_sec, data_dir)


func _read_autosave_next_index() -> int:
	var idx_path: String = autosave_index_path()
	if not FileAccess.file_exists(idx_path):
		return DEFAULT_MIN_PORT_INDEX
	var f: FileAccess = FileAccess.open(idx_path, FileAccess.READ)
	if f == null:
		return DEFAULT_MIN_PORT_INDEX
	var txt: String = f.get_as_text()
	f.close()
	var pr: Dictionary = StrictJson.parse(txt, false)
	if not bool(pr.get("ok", false)) or not (pr.get("value", null) is Dictionary):
		return DEFAULT_MIN_PORT_INDEX
	var d: Dictionary = pr["value"] as Dictionary
	var nxt: int = int(d.get("next_index", DEFAULT_MIN_PORT_INDEX))
	if nxt < 0 or nxt >= _autosave_slot_count:
		return DEFAULT_MIN_PORT_INDEX
	return nxt


func save_autosave(
		session: GameSession,
		ui_view_state: Dictionary = {},
		saved_unix_sec: int = 0,
		data_dir: String = "") -> Dictionary:
	wait_for_pending_autosave()
	var auto_ids: PackedStringArray = list_auto_slot_ids()
	var cur_idx: int = _read_autosave_next_index()
	var target_slot: String = auto_ids[cur_idx]
	var use_unix: int = _resolve_unix_sec(saved_unix_sec)
	var wr: Dictionary = _write_slot_bundle(
		session, target_slot, true, "", ui_view_state, use_unix, data_dir
	)
	if not bool(wr.get("ok", false)):
		return wr

	var nxt_idx: int = (cur_idx + 1) % _autosave_slot_count
	var idx_dict: Dictionary = {
		"next_index": nxt_idx,
		"last_slot_id": target_slot,
		"saved_unix_sec": use_unix,
	}
	var idx_js: Dictionary = StrictJson.stringify(idx_dict)
	if bool(idx_js.get("ok", false)):
		_write_text_atomic(autosave_index_path(), String(idx_js["text"]))
	return wr


func save_autosave_async(
		session: GameSession,
		ui_view_state: Dictionary = {},
		saved_unix_sec: int = 0,
		data_dir: String = "") -> Dictionary:
	wait_for_pending_autosave()
	var auto_ids: PackedStringArray = list_auto_slot_ids()
	var cur_idx: int = _read_autosave_next_index()
	var target_slot: String = auto_ids[cur_idx]
	var use_unix: int = _resolve_unix_sec(saved_unix_sec)
	var prep: Dictionary = _prepare_slot_snapshot(
		session, target_slot, true, "", ui_view_state, use_unix, data_dir
	)
	if not bool(prep.get("ok", false)):
		return prep
	var nxt_idx: int = (cur_idx + 1) % _autosave_slot_count
	var idx_dict: Dictionary = {
		"next_index": nxt_idx,
		"last_slot_id": target_slot,
		"saved_unix_sec": use_unix,
	}
	prep["idx_dict"] = idx_dict
	prep["g_idx_path"] = ProjectSettings.globalize_path(autosave_index_path())

	_bg_save_thread = Thread.new()
	var start_err: Error = _bg_save_thread.start(_bg_write_autosave_job.bind(prep))
	if start_err != OK:
		_bg_save_thread = null
		return _bg_write_autosave_job(prep)
	return {
		"ok": true,
		"async": true,
		"slot_id": target_slot,
		"is_auto": true,
		"meta": prep["meta"],
		"sav_path": prep["sav_path"],
		"meta_path": prep["meta_path"],
	}


func _scan_slot_meta(
		slot_id: String,
		is_auto: bool,
		live_hashes: Dictionary,
		has_live_hashes: bool) -> Dictionary:
	var m_path: String = slot_meta_path(slot_id)
	var s_path: String = slot_sav_path(slot_id)
	var m_exists: bool = FileAccess.file_exists(m_path)
	var s_exists: bool = FileAccess.file_exists(s_path)

	if not m_exists and not s_exists:
		return {
			"slot_id": slot_id,
			"is_auto": is_auto,
			"exists": false,
			"compatible": false,
			"corrupt": false,
			"incompat_reason": "",
			"save_label": "",
			"firm_name": "",
			"home_port_id": "",
			"home_port_name_zh": "",
			"era_date_text": "",
			"day_index": 0,
			"tick_index": 0,
			"ticks_per_day": 24,
			"player_silver_raw": 0,
			"player_silver_text": "0.00 兩",
			"player_fleet_count": 0,
			"player_ship_count": 0,
			"saved_unix_sec": 0,
			"saved_time_text": "",
			"seed": 0,
		}

	if not m_exists or not s_exists:
		return {
			"slot_id": slot_id,
			"is_auto": is_auto,
			"exists": true,
			"compatible": false,
			"corrupt": true,
			"incompat_reason": "存檔檔案不完整",
			"save_label": "檔案不完整（%s）" % slot_id,
			"firm_name": "未知商號",
			"home_port_id": "",
			"home_port_name_zh": "-",
			"era_date_text": "-",
			"day_index": 0,
			"tick_index": 0,
			"ticks_per_day": 24,
			"player_silver_raw": 0,
			"player_silver_text": "-",
			"player_fleet_count": 0,
			"player_ship_count": 0,
			"saved_unix_sec": 0,
			"saved_time_text": "-",
			"seed": 0,
		}

	var f: FileAccess = FileAccess.open(m_path, FileAccess.READ)
	if f == null:
		return {
			"slot_id": slot_id,
			"is_auto": is_auto,
			"exists": true,
			"compatible": false,
			"corrupt": true,
			"incompat_reason": "無法讀取存檔表頭",
			"save_label": "表頭無法讀取",
			"firm_name": "未知商號",
			"home_port_id": "",
			"home_port_name_zh": "-",
			"era_date_text": "-",
			"day_index": 0,
			"tick_index": 0,
			"ticks_per_day": 24,
			"player_silver_raw": 0,
			"player_silver_text": "-",
			"player_fleet_count": 0,
			"player_ship_count": 0,
			"saved_unix_sec": 0,
			"saved_time_text": "-",
			"seed": 0,
		}
	var txt: String = f.get_as_text()
	f.close()

	var pr: Dictionary = StrictJson.parse(txt, false)
	if not bool(pr.get("ok", false)) or not (pr.get("value", null) is Dictionary):
		return {
			"slot_id": slot_id,
			"is_auto": is_auto,
			"exists": true,
			"compatible": false,
			"corrupt": true,
			"incompat_reason": "存檔表頭格式損毀",
			"save_label": "表頭損毀（%s）" % slot_id,
			"firm_name": "未知商號",
			"home_port_id": "",
			"home_port_name_zh": "-",
			"era_date_text": "-",
			"day_index": 0,
			"tick_index": 0,
			"ticks_per_day": 24,
			"player_silver_raw": 0,
			"player_silver_text": "-",
			"player_fleet_count": 0,
			"player_ship_count": 0,
			"saved_unix_sec": 0,
			"saved_time_text": "-",
			"seed": 0,
		}

	var m: Dictionary = pr["value"] as Dictionary
	var compatible: bool = true
	var reason: String = ""
	if not WorldSave._is_supported_schema_version(m.get("save_schema_version", null)):
		compatible = false
		reason = "版本不符"
	elif not has_live_hashes:
		compatible = false
		reason = "世界基準資料異常"
	else:
		var mh: Variant = m.get("data_sha256_bundle", null)
		if not (mh is Dictionary) or mh != live_hashes:
			compatible = false
			reason = "版本不符（世界資料已更新）"

	var out: Dictionary = m.duplicate(true)
	out["slot_id"] = slot_id
	out["is_auto"] = is_auto
	out["exists"] = true
	out["compatible"] = compatible
	out["corrupt"] = false
	out["incompat_reason"] = reason
	return out


func list_auto_slots(data_dir: String = "") -> Array:
	wait_for_pending_autosave()
	var hres: Dictionary = WorldSave.compute_data_sha256_bundle(data_dir)
	var has_h: bool = bool(hres.get("ok", false))
	var live_h: Dictionary = hres.get("hashes", {}) as Dictionary if has_h else {}
	var out: Array = []
	for sid in list_auto_slot_ids():
		out.append(_scan_slot_meta(sid, true, live_h, has_h))
	return out


func list_manual_slots(data_dir: String = "") -> Array:
	wait_for_pending_autosave()
	var hres: Dictionary = WorldSave.compute_data_sha256_bundle(data_dir)
	var has_h: bool = bool(hres.get("ok", false))
	var live_h: Dictionary = hres.get("hashes", {}) as Dictionary if has_h else {}
	var out: Array = []
	for sid in list_manual_slot_ids():
		out.append(_scan_slot_meta(sid, false, live_h, has_h))
	return out


func list_all_slots(data_dir: String = "") -> Array:
	wait_for_pending_autosave()
	var hres: Dictionary = WorldSave.compute_data_sha256_bundle(data_dir)
	var has_h: bool = bool(hres.get("ok", false))
	var live_h: Dictionary = hres.get("hashes", {}) as Dictionary if has_h else {}
	var out: Array = []
	for sid in list_auto_slot_ids():
		out.append(_scan_slot_meta(sid, true, live_h, has_h))
	for sid in list_manual_slot_ids():
		out.append(_scan_slot_meta(sid, false, live_h, has_h))
	return out


func get_latest_valid_save(data_dir: String = "") -> Dictionary:
	var all_slots: Array = list_all_slots(data_dir)
	var best: Dictionary = {}
	for sv in all_slots:
		var rec: Dictionary = sv as Dictionary
		if not bool(rec.get("exists", false)) or not bool(rec.get("compatible", false)) or bool(rec.get("corrupt", false)):
			continue
		if best.is_empty():
			best = rec
			continue
		var t_rec: int = int(rec.get("saved_unix_sec", 0))
		var t_best: int = int(best.get("saved_unix_sec", 0))
		if t_rec > t_best:
			best = rec
		elif t_rec == t_best:
			var tk_rec: int = int(rec.get("tick_index", 0))
			var tk_best: int = int(best.get("tick_index", 0))
			if tk_rec > tk_best or (tk_rec == tk_best and String(rec.get("slot_id", "")) < String(best.get("slot_id", ""))):
				best = rec
	return best


func count_incompatible_or_corrupt_saves(data_dir: String = "") -> int:
	var all_slots: Array = list_all_slots(data_dir)
	var cnt: int = 0
	for sv in all_slots:
		var rec: Dictionary = sv as Dictionary
		if not bool(rec.get("exists", false)):
			continue
		if not bool(rec.get("compatible", false)) or bool(rec.get("corrupt", false)):
			cnt += 1
	return cnt


func load_from_slot(session: GameSession, slot_id: String, data_dir: String = "") -> Dictionary:
	wait_for_pending_autosave()
	if session == null:
		return {"ok": false, "error": "會話實例不可為空"}
	if not is_valid_slot_id(slot_id):
		return {"ok": false, "error": "無效的存檔槽位：%s" % slot_id}
	var s_path: String = slot_sav_path(slot_id)
	if not FileAccess.file_exists(s_path):
		return {"ok": false, "error": "找不到存檔檔案：%s" % slot_id}
	var f: FileAccess = FileAccess.open(s_path, FileAccess.READ)
	if f == null:
		return {"ok": false, "error": "無法開啟存檔檔案：%s" % slot_id}
	var json_text: String = f.get_as_text()
	f.close()
	var load_res: Dictionary = session.load_session_from_json(json_text, data_dir)
	if not bool(load_res.get("ok", false)):
		return load_res
	load_res["slot_id"] = slot_id
	return load_res


func delete_slot(slot_id: String) -> Dictionary:
	wait_for_pending_autosave()
	if is_auto_slot(slot_id):
		return {"ok": false, "error": "自動存檔槽不可手動刪除"}
	if not is_manual_slot(slot_id):
		return {"ok": false, "error": "無效的手動存檔槽位：%s" % slot_id}
	var g_sav: String = ProjectSettings.globalize_path(slot_sav_path(slot_id))
	var g_meta: String = ProjectSettings.globalize_path(slot_meta_path(slot_id))
	if FileAccess.file_exists(g_sav):
		var e1: Error = DirAccess.remove_absolute(g_sav)
		if e1 != OK:
			return {"ok": false, "error": "刪除存檔失敗（錯誤碼 %d）" % e1}
	if FileAccess.file_exists(g_meta):
		var e2: Error = DirAccess.remove_absolute(g_meta)
		if e2 != OK:
			return {"ok": false, "error": "刪除存檔表頭失敗（錯誤碼 %d）" % e2}
	return {"ok": true, "slot_id": slot_id}


func cleanup_invalid_manual_slots(data_dir: String = "") -> Dictionary:
	wait_for_pending_autosave()
	var slots: Array = list_manual_slots(data_dir)
	var removed: PackedStringArray = PackedStringArray()
	var failed: PackedStringArray = PackedStringArray()
	for sv in slots:
		var rec: Dictionary = sv as Dictionary
		var exists: bool = bool(rec.get("exists", false))
		var compat: bool = bool(rec.get("compatible", false))
		var corrupt: bool = bool(rec.get("corrupt", false))
		if exists and (corrupt or not compat):
			var sid: String = String(rec.get("slot_id", ""))
			var dr: Dictionary = delete_slot(sid)
			if bool(dr.get("ok", false)):
				removed.append(sid)
			else:
				failed.append(sid)
	return {
		"ok": failed.is_empty(),
		"removed_count": removed.size(),
		"removed_slots": removed,
		"failed_slots": failed,
	}


func clear_all_saves_for_test() -> Dictionary:
	wait_for_pending_autosave()
	if _save_dir == _default_save_dir:
		return {"ok": false, "error": "安全防護：禁止清除預設正式存檔目錄"}
	var gdir: String = ProjectSettings.globalize_path(_save_dir)
	if not DirAccess.dir_exists_absolute(gdir):
		return {"ok": true}
	var files: PackedStringArray = DirAccess.get_files_at(gdir)
	for fn in files:
		DirAccess.remove_absolute(gdir.path_join(fn))
	DirAccess.remove_absolute(gdir)
	return {"ok": true}
