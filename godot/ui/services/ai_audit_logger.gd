class_name AIAuditLogger
extends RefCounted
## G37 REQ-37.4：開發者專用低耗能「AI 記錄器（開發者用）」
## 1. 預設關閉；關閉時所有入口第一行 return（零配置、零字典組裝、零 I/O）。
## 2. 絕不呼叫共用 RandomNumberGenerator、絕不寫入 WorldSave JSON、零浮點序列化。
## 3. 直接從核心權威 Ledger 分錄游標歸戶映射 3 項流入＋5 項流出桶，確保每 30 日
##    monthly_silver_audit 總帳級 discrepancy_raw 恆等於 0。
## 4. 僅於 4 個安全節點批次 Append Flush（每 30 日、緩衝 >= 500 筆、存檔、退回主選單/關窗）。

const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const BrokerIntel = preload("res://core/shipping/broker_intel.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const StrictJson = preload("res://core/io/strict_json.gd")

const DEFAULT_SETTINGS_PATH: String = "user://settings.json"
const SETTING_KEY_ENABLED: String = "dev_ai_audit_logger_enabled"
const LOG_DIR: String = "user://ai_audit_logs"
const SCHEMA_VERSION: int = 1
const FLUSH_BATCH_SIZE: int = 500
const AUDIT_PERIOD_DAYS: int = 30

var _enabled: bool = false
var _initialized: bool = false
var _log_path: String = ""
var _custom_log_path: String = ""
var _buffer: PackedStringArray = PackedStringArray()
var _ledger_cursor_seq: int = 0
var _tracked_accounts: Dictionary = {} # acct_idx(int) -> Dictionary
var _acct_idx_by_entity: Dictionary = {} # entity_id(String) -> acct_idx(int)
var _city_entity_by_idx: Dictionary = {} # city_acct_idx(int) -> city_id(String)
var _period_start_day: int = 1
var _last_audit_day: int = 0
var _flushed_line_count: int = 0
var _session_init_written: bool = false


static func load_enabled_setting(path: String = DEFAULT_SETTINGS_PATH) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var f: FileAccess = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var raw: String = f.get_as_text()
	f.close()
	var parsed: Dictionary = StrictJson.parse(raw, false)
	if not bool(parsed.get("ok", false)):
		return false
	var val: Variant = parsed.get("value", null)
	if val is Dictionary:
		return bool((val as Dictionary).get(SETTING_KEY_ENABLED, false))
	return false


static func save_enabled_setting(enabled: bool, path: String = DEFAULT_SETTINGS_PATH) -> bool:
	var data: Dictionary = {}
	if FileAccess.file_exists(path):
		var fr: FileAccess = FileAccess.open(path, FileAccess.READ)
		if fr != null:
			var parsed: Dictionary = StrictJson.parse(fr.get_as_text(), false)
			fr.close()
			if bool(parsed.get("ok", false)) and parsed.get("value", null) is Dictionary:
				data = (parsed["value"] as Dictionary).duplicate(true)
	data[SETTING_KEY_ENABLED] = bool(enabled)
	var out_txt: String = JSON.stringify(data, "\t")
	var fw: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if fw == null:
		return false
	fw.store_string(out_txt + "\n")
	fw.flush()
	fw.close()
	return true


static func ensure_log_dir() -> String:
	var abs_dir: String = ProjectSettings.globalize_path(LOG_DIR)
	DirAccess.make_dir_recursive_absolute(abs_dir)
	return abs_dir


static func open_log_directory() -> bool:
	var abs_dir: String = ensure_log_dir()
	if DisplayServer.get_name() == "headless":
		return false
	var err: Error = OS.shell_open(abs_dir)
	return err == OK


static func _make_timestamp_tag() -> String:
	var dt: Dictionary = Time.get_datetime_dict_from_system(true)
	return "%04d%02d%02d_%02d%02d%02d" % [
		int(dt.get("year", 2026)),
		int(dt.get("month", 1)),
		int(dt.get("day", 1)),
		int(dt.get("hour", 0)),
		int(dt.get("minute", 0)),
		int(dt.get("second", 0)),
	]


func set_custom_output_path(path: String) -> void:
	_custom_log_path = path
	if not path.is_empty():
		_log_path = path


func current_log_path() -> String:
	return _log_path


func is_enabled() -> bool:
	return _enabled


func buffered_count() -> int:
	return _buffer.size()


func flushed_line_count() -> int:
	return _flushed_line_count


func has_session_init_written() -> bool:
	return _session_init_written


func set_enabled(enabled: bool) -> void:
	_enabled = enabled


func attach_session(
		enabled: bool,
		world: Variant,
		ledger: Ledger,
		meta: Dictionary,
		resumed_from_day: int = 0) -> void:
	_buffer.clear()
	_tracked_accounts.clear()
	_acct_idx_by_entity.clear()
	_city_entity_by_idx.clear()
	_session_init_written = false
	_flushed_line_count = 0
	_initialized = false
	_enabled = enabled
	if not _enabled:
		return
	if world == null or ledger == null:
		return
	_setup_tracking(world, ledger, meta, resumed_from_day)


func enable_mid_session(world: Variant, ledger: Ledger, meta: Dictionary) -> void:
	_enabled = true
	if world == null or ledger == null:
		return
	if not _initialized:
		var cur_day_1based: int = int(world.current_day()) + 1
		_setup_tracking(world, ledger, meta, cur_day_1based)


func disable_mid_session() -> void:
	if _enabled and not _buffer.is_empty():
		flush()
	_enabled = false


func _setup_tracking(
		world: Variant,
		ledger: Ledger,
		meta: Dictionary,
		resumed_from_day: int) -> void:
	_initialized = true
	var seed_val: int = int(meta.get("world_seed", 0))
	if not _custom_log_path.is_empty():
		_log_path = _custom_log_path
	else:
		ensure_log_dir()
		var ts_tag: String = _make_timestamp_tag()
		if resumed_from_day > 0:
			_log_path = "%s/ai_audit_seed%d_%s_resume_day%d.jsonl" % [LOG_DIR, seed_val, ts_tag, resumed_from_day]
		else:
			_log_path = "%s/ai_audit_seed%d_%s.jsonl" % [LOG_DIR, seed_val, ts_tag]

	_ledger_cursor_seq = ledger.total_entry_count()
	var cur_day_0: int = int(world.current_day())
	var cur_tick: int = int(world.current_tick())
	_period_start_day = cur_day_0 + 1
	_last_audit_day = cur_day_0

	_city_entity_by_idx.clear()
	_tracked_accounts.clear()
	_acct_idx_by_entity.clear()

	var player_id: String = String(meta.get("player_id", "player"))
	var rival_meta_map: Dictionary = meta.get("rival_meta_by_id", {}) as Dictionary
	var accts: Array = ledger.list_accounts()
	var rivals_payload: Array = []
	var player_init_silver_raw: int = 0

	for idx in range(accts.size()):
		var atype: int = ledger.account_type_of(idx)
		var ent_id: String = ledger.account_entity_of(idx)
		if atype == Ledger.AccountType.CITY:
			_city_entity_by_idx[idx] = ent_id
		elif atype == Ledger.AccountType.PLAYER or atype == Ledger.AccountType.TRADER:
			var bal_raw: int = int(ledger.balance_of(idx))
			var is_pl: bool = (atype == Ledger.AccountType.PLAYER)
			_tracked_accounts[idx] = {
				"account_id": ent_id,
				"is_player": is_pl,
				"opening_silver_raw": bal_raw,
				"trade_sell_in_raw": 0,
				"rent_in_raw": 0,
				"other_in_raw": 0,
				"trade_buy_out_raw": 0,
				"wage_out_raw": 0,
				"ship_out_raw": 0,
				"industry_out_raw": 0,
				"tax_and_fee_out_raw": 0,
			}
			_acct_idx_by_entity[ent_id] = idx
			if is_pl and ent_id == player_id:
				player_init_silver_raw = bal_raw
			elif atype == Ledger.AccountType.TRADER:
				var rm: Dictionary = rival_meta_map.get(ent_id, {}) as Dictionary
				var init_ships: int = 0
				var freg: Variant = world.fleet_registry()
				if freg != null:
					for fl_v in freg.list_fleets():
						var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
						if fl != null and fl.owner_account_ref.size() >= 2 and String(fl.owner_account_ref[0]) == "trader" and String(fl.owner_account_ref[1]) == ent_id:
							init_ships += fl.ships.size()
				rivals_payload.append({
					"account_id": ent_id,
					"firm_name": String(rm.get("firm_name", world.trader_display_name(ent_id))),
					"doctrine": String(rm.get("doctrine", "")),
					"home_port": String(rm.get("home_port", "")),
					"init_silver_raw": bal_raw,
					"init_ships": int(init_ships),
				})

	if not _session_init_written:
		var init_ev: Dictionary = {
			"ev": "session_init",
			"day": int(cur_day_0 + 1),
			"tick": int(cur_tick),
			"schema_version": SCHEMA_VERSION,
			"world_seed": int(seed_val),
			"money_scale": int(meta.get("money_scale", 100)),
			"qty_scale": int(meta.get("qty_scale", 100)),
			"difficulty_preset": String(meta.get("difficulty_preset", "standard")),
			"trade_fleet_profile": String(meta.get("trade_fleet_profile", "standard")),
			"industry_profile": String(meta.get("industry_profile", "steady")),
			"politics_profile": String(meta.get("politics_profile", "pragmatic")),
			"player_home_port": String(meta.get("player_home_port", "")),
			"player_init_silver_raw": int(player_init_silver_raw),
			"resumed_from_day": int(resumed_from_day),
			"rivals": rivals_payload,
		}
		_append_json_line(init_ev)
		_session_init_written = true


func _append_json_line(payload: Dictionary) -> void:
	_buffer.append(JSON.stringify(payload))
	if _buffer.size() >= FLUSH_BATCH_SIZE:
		flush()


func drain_ledger(
		world: Variant,
		ledger: Ledger,
		broker_intel: Variant,
		cur_day_0: int,
		cur_tick: int,
		ticks_per_day: int,
		qty_scale: int) -> void:
	if not _enabled:
		return
	if not _initialized or ledger == null:
		return
	var start_local: int = ledger.entries_since(_ledger_cursor_seq)
	if start_local < 0:
		# 游標若因外部重設失效，安全歸位但不靜默拋錯
		_ledger_cursor_seq = ledger.total_entry_count()
		return
	var end_local: int = ledger.local_entry_count()
	if start_local >= end_local:
		return

	var pending_trades: Array = []
	var trade_idx_by_key: Dictionary = {}
	var tpd: int = maxi(1, ticks_per_day)
	var qs: int = maxi(1, qty_scale)
	var m_scale: int = maxi(1, int(world.config().get("money_scale", 100))) if (world != null and world.has_method("config")) else 100

	for li in range(start_local, end_local):
		var ent: Array = ledger.entry_at(li)
		var round_i: int = int(ent[1])
		var cat: int = int(ent[2])
		var from_idx: int = int(ent[3])
		var to_idx: int = int(ent[4])
		var amt_raw: int = int(ent[5])
		var memo: String = String(ent[7])

		# ── 1. 總帳級零誤差現金桶歸戶（涵蓋 100% 實際改變錢包餘額之分錄）──
		if _tracked_accounts.has(to_idx):
			var dst_b: Dictionary = _tracked_accounts[to_idx]
			if cat == Ledger.MoneyFlowCategory.RENT:
				dst_b["rent_in_raw"] = int(dst_b["rent_in_raw"]) + amt_raw
			elif cat == Ledger.MoneyFlowCategory.MARKET_TRADE:
				dst_b["trade_sell_in_raw"] = int(dst_b["trade_sell_in_raw"]) + amt_raw
			else:
				dst_b["other_in_raw"] = int(dst_b["other_in_raw"]) + amt_raw

		if _tracked_accounts.has(from_idx):
			var src_b: Dictionary = _tracked_accounts[from_idx]
			if cat == Ledger.MoneyFlowCategory.MARKET_TRADE:
				src_b["trade_buy_out_raw"] = int(src_b["trade_buy_out_raw"]) + amt_raw
			elif cat == Ledger.MoneyFlowCategory.WAGE or cat == Ledger.MoneyFlowCategory.CREW_WAGE or cat == Ledger.MoneyFlowCategory.SAILOR_RECRUITMENT:
				src_b["wage_out_raw"] = int(src_b["wage_out_raw"]) + amt_raw
			elif cat == Ledger.MoneyFlowCategory.SHIP_PURCHASE or cat == Ledger.MoneyFlowCategory.SHIP_REPAIR:
				src_b["ship_out_raw"] = int(src_b["ship_out_raw"]) + amt_raw
			elif cat == Ledger.MoneyFlowCategory.CONSTRUCTION_COST or cat == Ledger.MoneyFlowCategory.PROPERTY_ACQUISITION or cat == Ledger.MoneyFlowCategory.LAND_RENT:
				src_b["industry_out_raw"] = int(src_b["industry_out_raw"]) + amt_raw
			else:
				# TRADE_TAX / HARBOR_LIGHTERAGE / PIRATE_RANSOM / TREASURY_TRIBUTE / EXT_CATEGORY_* 及其他規費
				src_b["tax_and_fee_out_raw"] = int(src_b["tax_and_fee_out_raw"]) + amt_raw

		# ── 2. AI 商號行為事件萃取（僅針對 TRADER 帳戶）──
		if cat == Ledger.MoneyFlowCategory.MARKET_TRADE:
			var is_buy: bool = _tracked_accounts.has(from_idx) and not bool(_tracked_accounts[from_idx]["is_player"]) and _city_entity_by_idx.has(to_idx)
			var is_sell: bool = _tracked_accounts.has(to_idx) and not bool(_tracked_accounts[to_idx]["is_player"]) and _city_entity_by_idx.has(from_idx)
			if is_buy or is_sell:
				var tr_idx: int = from_idx if is_buy else to_idx
				var ct_idx: int = to_idx if is_buy else from_idx
				var acct_id: String = String(_tracked_accounts[tr_idx]["account_id"])
				var port_id: String = String(_city_entity_by_idx[ct_idx])
				var good_id: String = _parse_good_id_from_memo(memo)
				var act_str: String = "buy" if is_buy else "sell"
				var intel_info: Dictionary = _resolve_intel_provenance(world, broker_intel, acct_id, port_id, cur_tick, tpd)
				var fl_info: Dictionary = _find_trader_fleet_at_port(world, acct_id, port_id)
				var ev_d: Dictionary = {
					"ev": "ai_trade",
					"day": int(cur_day_0 + 1),
					"tick": int(cur_tick),
					"account_id": acct_id,
					"fleet_id": String(fl_info.get("fleet_id", "")),
					"port_id": port_id,
					"action": act_str,
					"good_id": good_id,
					"qty_units": 0,
					"total_silver_raw": int(amt_raw),
					"unit_price_raw": 0,
					"tax_raw": 0,
					"realized_pnl_raw": 0,
					"cash_after_raw": int(ledger.balance_of(tr_idx)),
					"intel_source": String(intel_info.get("source", "live")),
					"intel_age_days": int(intel_info.get("age_days", 0)),
					"is_liner": bool(fl_info.get("is_liner", false)),
				}
				var key_t: String = "%d|%s|%s|%s" % [round_i, acct_id, act_str, good_id]
				trade_idx_by_key[key_t] = pending_trades.size()
				pending_trades.append(ev_d)
		elif cat == Ledger.MoneyFlowCategory.TRADE_TAX:
			if _tracked_accounts.has(from_idx) and not bool(_tracked_accounts[from_idx]["is_player"]):
				var acct_tx: String = String(_tracked_accounts[from_idx]["account_id"])
				var g_tx: String = _parse_good_id_from_memo(memo)
				var act_tx: String = "buy" if memo.begins_with("buy") else "sell"
				var k_tx: String = "%d|%s|%s|%s" % [round_i, acct_tx, act_tx, g_tx]
				if trade_idx_by_key.has(k_tx):
					var p_idx: int = int(trade_idx_by_key[k_tx])
					var td: Dictionary = pending_trades[p_idx]
					td["tax_raw"] = int(td["tax_raw"]) + amt_raw
					td["cash_after_raw"] = int(ledger.balance_of(from_idx))
		elif cat == Ledger.MoneyFlowCategory.SHIP_REPAIR:
			if _tracked_accounts.has(from_idx) and not bool(_tracked_accounts[from_idx]["is_player"]):
				var acct_r: String = String(_tracked_accounts[from_idx]["account_id"])
				var rp_parts: Dictionary = _parse_repair_memo(memo)
				var total_ships_r: int = _count_trader_ships(world, acct_r)
				_append_json_line({
					"ev": "ai_fleet_action",
					"day": int(cur_day_0 + 1),
					"tick": int(cur_tick),
					"account_id": acct_r,
					"fleet_id": String(rp_parts.get("fleet_id", "")),
					"port_id": String(rp_parts.get("port_id", "")),
					"action": "repair",
					"ship_class": "",
					"cost_raw": int(amt_raw),
					"cash_after_raw": int(ledger.balance_of(from_idx)),
					"total_ships_after": int(total_ships_r),
				})
		elif cat == Ledger.MoneyFlowCategory.SHIP_PURCHASE:
			if _tracked_accounts.has(from_idx) and not bool(_tracked_accounts[from_idx]["is_player"]):
				var acct_sp: String = String(_tracked_accounts[from_idx]["account_id"])
				var sp_meta: Array = memo.split(":")
				var sp_port: String = sp_meta[1] if sp_meta.size() >= 2 else ""
				var sp_class: String = sp_meta[2] if sp_meta.size() >= 3 else ""
				_append_json_line({
					"ev": "ai_fleet_action",
					"day": int(cur_day_0 + 1),
					"tick": int(cur_tick),
					"account_id": acct_sp,
					"fleet_id": "",
					"port_id": sp_port,
					"action": "build_ship",
					"ship_class": sp_class,
					"cost_raw": int(amt_raw),
					"cash_after_raw": int(ledger.balance_of(from_idx)),
					"total_ships_after": int(_count_trader_ships(world, acct_sp)),
				})
		elif cat == Ledger.MoneyFlowCategory.CONSTRUCTION_COST or cat == Ledger.MoneyFlowCategory.PROPERTY_ACQUISITION:
			if _tracked_accounts.has(from_idx) and not bool(_tracked_accounts[from_idx]["is_player"]):
				var acct_in: String = String(_tracked_accounts[from_idx]["account_id"])
				var ind_act: String = "build_workshop"
				var ind_port: String = ""
				var ind_good: String = ""
				if memo.begins_with("warehouse_establish:"):
					ind_act = "open_warehouse"
					ind_port = memo.trim_prefix("warehouse_establish:")
				elif cat == Ledger.MoneyFlowCategory.PROPERTY_ACQUISITION:
					ind_act = "acquire_housing" if memo.contains("housing") else "acquire_workshop"
					var mp: PackedStringArray = memo.split(":")
					if mp.size() >= 2:
						ind_port = mp[1]
					if mp.size() >= 3:
						ind_good = mp[2]
				elif memo.contains("housing"):
					ind_act = "build_housing"
					var hp: PackedStringArray = memo.split(":")
					if hp.size() >= 2:
						ind_port = hp[1]
				else:
					var wp: PackedStringArray = memo.split(":")
					if wp.size() >= 2:
						ind_port = wp[1]
					if wp.size() >= 3:
						ind_good = wp[2]
				_append_json_line({
					"ev": "ai_industry_action",
					"day": int(cur_day_0 + 1),
					"tick": int(cur_tick),
					"account_id": acct_in,
					"port_id": ind_port,
					"action": ind_act,
					"good_id": ind_good,
					"cost_raw": int(amt_raw),
					"cash_after_raw": int(ledger.balance_of(from_idx)),
					"reason_code": memo,
				})

	for td_v in pending_trades:
		var td: Dictionary = td_v as Dictionary
		# 以當下市價反推整數件數與單價估算（若無單價資料則保守留 0，金額仍 100% 權威總帳 raw）
		var pid_t: String = String(td["port_id"])
		var gid_t: String = String(td["good_id"])
		var tot_raw: int = int(td["total_silver_raw"])
		if world != null and not pid_t.is_empty() and not gid_t.is_empty():
			var sim_t: SingleCitySimulation = world.get_city(pid_t)
			if sim_t != null:
				var spot_if: PackedInt64Array = sim_t.market().current_price(gid_t)
				if spot_if.size() >= 2 and int(spot_if[1]) > 0:
					var approx_unit_raw: int = maxi(1, (int(spot_if[0]) * m_scale) / int(spot_if[1]))
					var qty_est: int = maxi(1, (tot_raw + approx_unit_raw / 2) / approx_unit_raw)
					td["qty_units"] = int(qty_est)
					td["unit_price_raw"] = int(tot_raw / maxi(1, qty_est))
		_append_json_line(td)

	_ledger_cursor_seq = ledger.total_entry_count()


func on_day_finished(
		world: Variant,
		ledger: Ledger,
		broker_intel: Variant,
		completed_day_index: int,
		cur_tick: int,
		ticks_per_day: int,
		qty_scale: int) -> void:
	if not _enabled:
		return
	if not _initialized or ledger == null:
		return
	drain_ledger(world, ledger, broker_intel, completed_day_index, cur_tick, ticks_per_day, qty_scale)
	if completed_day_index > 0 and completed_day_index % AUDIT_PERIOD_DAYS == 0 and completed_day_index != _last_audit_day:
		_last_audit_day = completed_day_index
		_emit_monthly_audits(world, ledger, completed_day_index, cur_tick)
		_period_start_day = completed_day_index + 1
		flush()


func _emit_monthly_audits(world: Variant, ledger: Ledger, period_end_day: int, cur_tick: int) -> void:
	var idx_keys: Array = _tracked_accounts.keys()
	idx_keys.sort()
	for k_v in idx_keys:
		var acct_idx: int = int(k_v)
		var b: Dictionary = _tracked_accounts[acct_idx]
		var acct_id: String = String(b["account_id"])
		var opening_raw: int = int(b["opening_silver_raw"])
		var t_sell: int = int(b["trade_sell_in_raw"])
		var r_in: int = int(b["rent_in_raw"])
		var o_in: int = int(b["other_in_raw"])
		var t_buy: int = int(b["trade_buy_out_raw"])
		var w_out: int = int(b["wage_out_raw"])
		var s_out: int = int(b["ship_out_raw"])
		var i_out: int = int(b["industry_out_raw"])
		var tx_out: int = int(b["tax_and_fee_out_raw"])

		var expected_raw: int = opening_raw + (t_sell + r_in + o_in) - (t_buy + w_out + s_out + i_out + tx_out)
		var actual_raw: int = int(ledger.balance_of(acct_idx))
		var disc_raw: int = actual_raw - expected_raw

		var assets_info: Dictionary = _count_account_assets(world, acct_id, bool(b["is_player"]))
		_append_json_line({
			"ev": "monthly_silver_audit",
			"day": int(period_end_day),
			"tick": int(cur_tick),
			"account_id": acct_id,
			"period_start_day": int(_period_start_day),
			"period_end_day": int(period_end_day),
			"opening_silver_raw": opening_raw,
			"trade_sell_in_raw": t_sell,
			"rent_in_raw": r_in,
			"other_in_raw": o_in,
			"trade_buy_out_raw": t_buy,
			"wage_out_raw": w_out,
			"ship_out_raw": s_out,
			"industry_out_raw": i_out,
			"tax_and_fee_out_raw": tx_out,
			"expected_closing_silver_raw": expected_raw,
			"actual_closing_silver_raw": actual_raw,
			"discrepancy_raw": disc_raw,
			"net_worth_raw": int(actual_raw),
			"fleet_count": int(assets_info["fleet_count"]),
			"ship_count": int(assets_info["ship_count"]),
			"warehouse_count": int(assets_info["warehouse_count"]),
			"workshop_count": int(assets_info["workshop_count"]),
			"housing_count": int(assets_info["housing_count"]),
		})

		b["opening_silver_raw"] = actual_raw
		b["trade_sell_in_raw"] = 0
		b["rent_in_raw"] = 0
		b["other_in_raw"] = 0
		b["trade_buy_out_raw"] = 0
		b["wage_out_raw"] = 0
		b["ship_out_raw"] = 0
		b["industry_out_raw"] = 0
		b["tax_and_fee_out_raw"] = 0


func flush() -> void:
	if not _enabled or _buffer.is_empty() or _log_path.is_empty():
		return
	if not _log_path.begins_with("user://") and not _log_path.begins_with("/"):
		return
	var parent_dir: String = _log_path.get_base_dir()
	if not parent_dir.is_empty():
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(parent_dir))
	var f: FileAccess = null
	if FileAccess.file_exists(_log_path):
		f = FileAccess.open(_log_path, FileAccess.READ_WRITE)
		if f != null:
			f.seek_end()
	else:
		f = FileAccess.open(_log_path, FileAccess.WRITE)
	if f == null:
		return
	var chunk: String = "\n".join(_buffer) + "\n"
	f.store_string(chunk)
	f.flush()
	f.close()
	_flushed_line_count += _buffer.size()
	_buffer.clear()


func _parse_good_id_from_memo(memo: String) -> String:
	var col_pos: int = memo.find(":")
	if col_pos < 0:
		return ""
	var rest: String = memo.substr(col_pos + 1)
	var stop_pos: int = rest.find(":")
	if stop_pos >= 0:
		return rest.substr(0, stop_pos)
	return rest


func _parse_repair_memo(memo: String) -> Dictionary:
	var body: String = memo.trim_prefix("ship_repair:")
	var at_pos: int = body.find("@")
	if at_pos >= 0:
		return {"fleet_id": body.substr(0, at_pos), "port_id": body.substr(at_pos + 1)}
	return {"fleet_id": body, "port_id": ""}


func _find_trader_fleet_at_port(world: Variant, trader_id: String, port_id: String) -> Dictionary:
	if world == null or world.fleet_registry() == null:
		return {"fleet_id": "", "is_liner": false}
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
		if fl == null or fl.owner_account_ref.size() < 2:
			continue
		if String(fl.owner_account_ref[0]) != "trader" or String(fl.owner_account_ref[1]) != trader_id:
			continue
		if fl.current_port_id != null and String(fl.current_port_id) == port_id:
			return {"fleet_id": fl.fleet_id, "is_liner": bool(world.has_active_auto_route(fl))}
	return {"fleet_id": "", "is_liner": false}


func _count_trader_ships(world: Variant, trader_id: String) -> int:
	if world == null or world.fleet_registry() == null:
		return 0
	var total: int = 0
	for fl_v in world.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
		if fl == null or fl.owner_account_ref.size() < 2:
			continue
		if String(fl.owner_account_ref[0]) == "trader" and String(fl.owner_account_ref[1]) == trader_id:
			total += fl.ships.size()
	return total


func _resolve_intel_provenance(
		world: Variant,
		broker_intel: Variant,
		trader_id: String,
		port_id: String,
		cur_tick: int,
		tpd: int) -> Dictionary:
	if world != null and world.fleet_registry() != null:
		for fl_v in world.fleet_registry().list_fleets():
			var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
			if fl != null and fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null and String(fl.current_port_id) == port_id:
				if fl.owner_account_ref.size() >= 2 and String(fl.owner_account_ref[0]) == "trader" and String(fl.owner_account_ref[1]) == trader_id:
					return {"source": "live", "age_days": 0}
	if broker_intel != null and (broker_intel is BrokerIntel):
		var bi: BrokerIntel = broker_intel as BrokerIntel
		var acct_ref: Array = ["trader", trader_id]
		var own_snaps: Dictionary = bi.owner_ledger_snapshot(acct_ref)
		var osnap: TraderIntel.CityMarketIntel = own_snaps.get(port_id, null) as TraderIntel.CityMarketIntel
		if osnap != null and osnap.observed_tick > 0:
			return {"source": "owner_ledger", "age_days": maxi(0, cur_tick - osnap.observed_tick) / tpd}
		var p_snaps: Dictionary = bi.port_ledger_snapshot(port_id)
		var psnap: TraderIntel.CityMarketIntel = p_snaps.get(port_id, null) as TraderIntel.CityMarketIntel
		if psnap != null and psnap.observed_tick > 0:
			return {"source": "port_ledger", "age_days": maxi(0, cur_tick - psnap.observed_tick) / tpd}
	return {"source": "live", "age_days": 0}


func _count_account_assets(world: Variant, acct_id: String, is_player: bool) -> Dictionary:
	var fl_cnt: int = 0
	var sh_cnt: int = 0
	var wh_cnt: int = 0
	var ws_cnt: int = 0
	var hs_cnt: int = 0
	if world != null:
		var want_type: String = "player" if is_player else "trader"
		var freg: Variant = world.fleet_registry()
		if freg != null:
			for fl_v in freg.list_fleets():
				var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
				if fl != null and fl.owner_account_ref.size() >= 2 and String(fl.owner_account_ref[0]) == want_type and String(fl.owner_account_ref[1]) == acct_id:
					fl_cnt += 1
					sh_cnt += fl.ships.size()
		for cid_v in world.list_city_ids():
			var cid: String = String(cid_v)
			if is_player:
				if world.get_player_warehouse(cid, acct_id) != null:
					wh_cnt += 1
			else:
				if world.get_trader_warehouse(cid, acct_id) != null:
					wh_cnt += 1
			var sim: SingleCitySimulation = world.get_city(cid)
			if sim == null:
				continue
			for ws_v in sim.workshops():
				var owner_v: Variant = ws_v.owner_account if ws_v != null else null
				if owner_v is Array and (owner_v as Array).size() >= 2 and String((owner_v as Array)[0]) == want_type and String((owner_v as Array)[1]) == acct_id:
					ws_cnt += 1
			for hs_v in sim.housing_buildings():
				var h_owner_v: Variant = hs_v.owner_account if hs_v != null else null
				if h_owner_v is Array and (h_owner_v as Array).size() >= 2 and String((h_owner_v as Array)[0]) == want_type and String((h_owner_v as Array)[1]) == acct_id:
					hs_cnt += 1
	return {
		"fleet_count": fl_cnt,
		"ship_count": sh_cnt,
		"warehouse_count": wh_cnt,
		"workshop_count": ws_cnt,
		"housing_count": hs_cnt,
	}
