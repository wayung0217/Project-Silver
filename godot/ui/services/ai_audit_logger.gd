class_name AIAuditLogger
extends RefCounted
## G37 REQ-37.4／G38 Module E.2：開發者專用低耗能「AI 記錄器（開發者用）」
## 1. 預設關閉；關閉時所有入口第一行 return（零配置、零字典組裝、零 I/O）。
## 2. 絕不呼叫共用 RandomNumberGenerator、絕不寫入 WorldSave JSON、零浮點序列化。
## 3. Ledger 分錄游標僅負責 3 項流入＋5 項流出桶零誤差現金調節（discrepancy_raw 恆等於 0），
##    另捕獲 LAND_RENT 之 warehouse_establish: 開棧紀錄。
## 4. 透過核心唯讀結構化事件（world.drain_audit_events()）精確記錄 ai_trade、ai_shipyard、
##    ai_industry，徹底移除市價反推估算與 _find_trader_fleet_at_port 臆測。
## 5. monthly_silver_audit.net_worth_raw 採 Accounting.compute_account_net_worth_snapshot 權威 8 分量淨值。

const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const Market = preload("res://core/economy/market.gd")
const BuyOrders = preload("res://core/economy/buy_orders.gd")
const HullRepairManager = preload("res://core/shipping/hull_repair_manager.gd")
const PropertyAcquisition = preload("res://core/economy/property_acquisition.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const BrokerIntel = preload("res://core/shipping/broker_intel.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const SingleCitySimulation = preload("res://core/economy/simulation.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const NpcNamePool = preload("res://core/world/npc_name_pool.gd")

const Settlement = preload("res://core/economy/settlement.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const BigInt = preload("res://core/num/big_int.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const World = preload("res://core/world/world.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")

const DEFAULT_SETTINGS_PATH: String = "user://settings.json"
const SETTING_KEY_ENABLED: String = "dev_ai_audit_logger_enabled"
const LOG_DIR: String = "user://ai_audit_logs"
const SCHEMA_VERSION: int = 3
const FLUSH_BATCH_SIZE: int = 500
const AUDIT_PERIOD_DAYS: int = 30
const ECONOMY_SNAPSHOT_PERIOD_DAYS: int = 5
const CAPACITY_AUDIT_PERIOD_DAYS: int = 10
const PERIOD_BENCHMARK_DAYS: int = 10
const BPS_DENOM: int = 10000
const INFINITE_DOS_DAYS: int = 9999
const GROUP_RIVAL_TOTAL: String = "rival_total"
const GROUP_PLAYER_MANUAL: String = "player_manual"
const GROUP_PLAYER_AUTO: String = "player_auto"
const SCHEMA_COLUMNS: Array = [
	"stock_raw",
	"daily_prod_raw",
	"daily_res_cons_raw",
	"daily_ws_cons_raw",
	"dos_days",
	"price_bps_of_base",
	"ws_idle_input_count",
]
const MEMO_WAREHOUSE_ESTABLISH_PREFIX: String = "warehouse_establish:"
const MEMO_BUY_ORDER_TAX_PREFIX: String = "buy_order_"
const MEMO_BUY_PREFIX: String = "buy"
const FALLBACK_NAME_PREFIX: String = "海商字號"

var _enabled: bool = false
var _initialized: bool = false
var _log_path: String = ""
var _custom_log_path: String = ""
var _buffer: PackedStringArray = PackedStringArray()
var _ledger_cursor_seq: int = 0
var _tracked_accounts: Dictionary = {} # acct_idx(int) -> Dictionary
var _acct_idx_by_entity: Dictionary = {} # entity_id(String) -> acct_idx(int)
var _trader_entities: Dictionary = {} # trader_id(String) -> true
var _official_staple_ids: Dictionary = {} # trader_id(String) -> true
var _city_entity_by_idx: Dictionary = {} # city_acct_idx(int) -> city_id(String)
var _known_city_ids: Dictionary = {} # city_id(String) -> true
var _goods_order: PackedStringArray = PackedStringArray()
var _good_idx_by_id: Dictionary = {} # good_id(String) -> int
var _cities_order: PackedStringArray = PackedStringArray()
var _player_id: String = "player"
var _qty_scale: int = 1000
var _world_ref: WeakRef = null
var _period_start_day: int = 1
var _last_audit_day: int = 0
var _last_snapshot_day: int = 0
var _last_capacity_audit_day: int = 0
var _last_benchmark_day: int = 0
var _last_famine_day: int = 0
var _flushed_line_count: int = 0
var _session_init_written: bool = false
var _world_baseline_written: bool = false
var _city_famine_days: Dictionary = {} # city_id(String) -> int cumulative
var _cap_groups: Dictionary = {} # group_id(String) -> Dictionary of period counters
var _goods_moved_raw: PackedInt64Array = PackedInt64Array()
var _fleet_was_sailing: Dictionary = {} # fleet_id(String) -> bool
var _acct_cum_stats: Dictionary = {} # account_id(String) -> Dictionary
var _last_ar_log_tick: Dictionary = {} # fleet_id(String) -> int
var _last_ar_log_sigs: Dictionary = {} # fleet_id(String) -> Dictionary (sigs at last tick)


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


static func get_log_dir_display_path() -> String:
	return ensure_log_dir()


func get_display_log_path() -> String:
	var active_p: String = _custom_log_path if not _custom_log_path.is_empty() else _log_path
	if not active_p.is_empty():
		return ProjectSettings.globalize_path(active_p)
	return ensure_log_dir()


static func open_log_directory() -> bool:
	var abs_dir: String = ensure_log_dir()
	if DisplayServer.get_name() == "headless":
		return false
	var err: Error = OS.shell_open(abs_dir)
	return err == OK


## 修正 buy_order_city_tax: / buy_order_tax: 方向判斷（買單交貨課稅屬賣方售貨稅）。
static func classify_trade_tax_action(memo: String) -> String:
	if memo.begins_with(MEMO_BUY_ORDER_TAX_PREFIX):
		return "sell"
	if memo.begins_with(MEMO_BUY_PREFIX):
		return "buy"
	return "sell"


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


static func _set_audit_capture_state(world: Variant, active: bool) -> void:
	Market.audit_fields_enabled = active
	BuyOrders.audit_fields_enabled = active
	HullRepairManager.audit_fields_enabled = active
	PropertyAcquisition.audit_fields_enabled = active
	Shipbuilding.audit_fields_enabled = active
	if world != null and world is Object and (world as Object).has_method("set_audit_capture_enabled"):
		(world as Object).call("set_audit_capture_enabled", active)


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
	_trader_entities.clear()
	_official_staple_ids.clear()
	_city_entity_by_idx.clear()
	_known_city_ids.clear()
	_goods_order = PackedStringArray()
	_good_idx_by_id.clear()
	_cities_order = PackedStringArray()
	_city_famine_days.clear()
	_cap_groups.clear()
	_goods_moved_raw = PackedInt64Array()
	_fleet_was_sailing.clear()
	_acct_cum_stats.clear()
	_last_ar_log_tick.clear()
	_last_ar_log_sigs.clear()
	_session_init_written = false
	_world_baseline_written = false
	_last_snapshot_day = 0
	_last_capacity_audit_day = 0
	_last_benchmark_day = 0
	_last_famine_day = 0
	_flushed_line_count = 0
	_initialized = false
	_enabled = enabled
	if not _enabled:
		_world_ref = null
		_set_audit_capture_state(world, false)
		return
	if world == null or ledger == null:
		return
	_world_ref = weakref(world) if (world is Object) else null
	_set_audit_capture_state(world, true)
	_setup_tracking(world, ledger, meta, resumed_from_day)


func enable_mid_session(world: Variant, ledger: Ledger, meta: Dictionary) -> void:
	_enabled = true
	if world == null or ledger == null:
		return
	_world_ref = weakref(world) if (world is Object) else null
	_set_audit_capture_state(world, true)
	if not _initialized:
		var cur_day_1based: int = int(world.current_day()) + 1
		_setup_tracking(world, ledger, meta, cur_day_1based)


func disable_mid_session() -> void:
	if _enabled and not _buffer.is_empty():
		flush()
	var w_obj: Variant = _world_ref.get_ref() if _world_ref != null else null
	_set_audit_capture_state(w_obj, false)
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
	_known_city_ids.clear()
	_tracked_accounts.clear()
	_acct_idx_by_entity.clear()
	_trader_entities.clear()

	if world is Object and (world as Object).has_method("list_city_ids"):
		for cid_v in (world as Object).call("list_city_ids"):
			_known_city_ids[String(cid_v)] = true

	var player_id: String = String(meta.get("player_id", "")).strip_edges()
	if player_id.is_empty():
		var accts_scan: Array = ledger.list_accounts()
		for idx_p in range(accts_scan.size()):
			if ledger.account_type_of(idx_p) == Ledger.AccountType.PLAYER:
				player_id = ledger.account_entity_of(idx_p)
				break
	if player_id.is_empty():
		player_id = "player"
	_player_id = player_id
	_qty_scale = maxi(1, int(meta.get("qty_scale", 1000)))
	var rival_meta_map: Dictionary = meta.get("rival_meta_by_id", {}) as Dictionary
	var accts: Array = ledger.list_accounts()

	# 先掃描全部商號，建立官督識別表、船數與母港索引（零臆測、零全域 RNG）
	var trader_ids: Array = []
	var official_staple_ids: Dictionary = {}
	var init_ships_by_trader: Dictionary = {}
	var first_home_port_by_trader: Dictionary = {}
	var trader_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var freg: Variant = (world as Object).call("fleet_registry") if (world is Object and (world as Object).has_method("fleet_registry")) else null
	if freg != null and freg is Object and (freg as Object).has_method("list_fleets"):
		for fl_v in (freg as Object).call("list_fleets"):
			var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
			if fl == null or fl.owner_account_ref.size() < 2:
				continue
			if String(fl.owner_account_ref[0]) != trader_type_str:
				continue
			var owner_tid: String = String(fl.owner_account_ref[1])
			init_ships_by_trader[owner_tid] = int(init_ships_by_trader.get(owner_tid, 0)) + fl.ships.size()
			if not first_home_port_by_trader.has(owner_tid) and fl.home_port_id != null:
				var hp_f: String = String(fl.home_port_id).strip_edges()
				if not hp_f.is_empty():
					first_home_port_by_trader[owner_tid] = hp_f

	for idx_scan in range(accts.size()):
		var at_scan: int = ledger.account_type_of(idx_scan)
		var ent_scan: String = ledger.account_entity_of(idx_scan)
		if at_scan == Ledger.AccountType.TRADER:
			trader_ids.append(ent_scan)
			if world is Object and (world as Object).has_method("is_official_staple_trader") and bool((world as Object).call("is_official_staple_trader", ent_scan)):
				official_staple_ids[ent_scan] = true

	var split_pool_fallback: Dictionary = {}
	var rival_evolver: Variant = (world as Object).call("rival_fleet_evolver") if (world is Object and (world as Object).has_method("rival_fleet_evolver")) else null
	var official_svc: Variant = (world as Object).call("official_staple_service") if (world is Object and (world as Object).has_method("official_staple_service")) else null

	var rivals_payload: Array = []
	var player_init_silver_raw: int = 0

	for idx in range(accts.size()):
		var atype: int = ledger.account_type_of(idx)
		var ent_id: String = ledger.account_entity_of(idx)
		if atype == Ledger.AccountType.CITY:
			_city_entity_by_idx[idx] = ent_id
			_known_city_ids[ent_id] = true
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
				_trader_entities[ent_id] = true
				var is_off: bool = official_staple_ids.has(ent_id)
				var actor_tier: String = "official_staple" if is_off else "rival"
				var rm: Dictionary = rival_meta_map.get(ent_id, {}) as Dictionary

				var firm_name: String = ""
				if world is Object and (world as Object).has_method("trader_display_name"):
					var w_nm: String = String((world as Object).call("trader_display_name", ent_id)).strip_edges()
					if _is_valid_firm_name(w_nm, ent_id):
						firm_name = w_nm
				if firm_name.is_empty():
					var rm_nm: String = String(rm.get("firm_name", "")).strip_edges()
					if _is_valid_firm_name(rm_nm, ent_id):
						firm_name = rm_nm
				if firm_name.is_empty():
					if split_pool_fallback.is_empty():
						var pool_d: Dictionary = NpcNamePool.load_default_pool()
						split_pool_fallback = NpcNamePool.assign_split_pool_names(
							pool_d, trader_ids, official_staple_ids, seed_val
						)
					firm_name = String(split_pool_fallback.get(ent_id, ent_id))

				var doctrine: String = ""
				if is_off:
					doctrine = "official_staple"
				elif rival_evolver != null and rival_evolver is Object and (rival_evolver as Object).has_method("doctrine_of"):
					doctrine = String((rival_evolver as Object).call("doctrine_of", ent_id)).strip_edges()
				if doctrine.is_empty():
					doctrine = String(rm.get("doctrine", "")).strip_edges()

				var home_port: String = ""
				if is_off:
					if official_svc != null and official_svc is Object and (official_svc as Object).has_method("route_ports_of"):
						var rp_v: Variant = (official_svc as Object).call("route_ports_of", ent_id)
						if rp_v is Array and not (rp_v as Array).is_empty():
							home_port = String((rp_v as Array)[0]).strip_edges()
				else:
					if rival_evolver != null and rival_evolver is Object and (rival_evolver as Object).has_method("home_port_of"):
						home_port = String((rival_evolver as Object).call("home_port_of", ent_id)).strip_edges()
				if home_port.is_empty():
					home_port = String(rm.get("home_port", "")).strip_edges()
				if home_port.is_empty():
					home_port = String(first_home_port_by_trader.get(ent_id, ""))

				rivals_payload.append({
					"account_id": ent_id,
					"actor_tier": actor_tier,
					"firm_name": firm_name,
					"doctrine": doctrine,
					"home_port": home_port,
					"init_silver_raw": bal_raw,
					"init_ships": int(init_ships_by_trader.get(ent_id, 0)),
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

	_official_staple_ids = official_staple_ids.duplicate()
	_init_v3_orders_and_counters(world)
	if not _world_baseline_written:
		_emit_world_baseline(world, cur_day_0, cur_tick)
		_world_baseline_written = true


static func _is_valid_firm_name(candidate: String, trader_id: String) -> bool:
	return (
		not candidate.is_empty()
		and candidate != trader_id
		and not candidate.begins_with(FALLBACK_NAME_PREFIX)
	)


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

	var ledger_open_wh_events: Array = []
	var start_local: int = ledger.entries_since(_ledger_cursor_seq)
	if start_local < 0:
		# 游標若因外部重設失效，安全歸位但不靜默拋錯
		_ledger_cursor_seq = ledger.total_entry_count()
	else:
		var end_local: int = ledger.local_entry_count()
		for li in range(start_local, end_local):
			var ent: Array = ledger.entry_at(li)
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

				# ── 2. 捕獲 LAND_RENT（及相容舊版 CONSTRUCTION_COST）之開棧分錄，避免遺漏 open_warehouse ──
				if not bool(src_b["is_player"]) and (cat == Ledger.MoneyFlowCategory.LAND_RENT or cat == Ledger.MoneyFlowCategory.CONSTRUCTION_COST):
					if memo.begins_with(MEMO_WAREHOUSE_ESTABLISH_PREFIX):
						var wh_port: String = _sanitize_port_id(memo.trim_prefix(MEMO_WAREHOUSE_ESTABLISH_PREFIX))
						ledger_open_wh_events.append({
							"ev": "ai_industry",
							"day": int(cur_day_0 + 1),
							"tick": int(cur_tick),
							"account_id": String(src_b["account_id"]),
							"port_id": wh_port,
							"project_id": "",
							"action": "open_warehouse",
							"good_id": "",
							"cost_raw": int(amt_raw),
							"cash_after_raw": int(ledger.balance_of(from_idx)),
							"reason_code": memo,
						})
		_ledger_cursor_seq = ledger.total_entry_count()

	# ── 3. 讀取核心唯讀結構化事件（無市價反推、無駐港船臆測、即使無現金變動亦照常排出）──
	var structured_open_wh_keys: Dictionary = {}
	var tpd: int = maxi(1, ticks_per_day)
	var qs: int = maxi(1, qty_scale)
	if world != null and world is Object and (world as Object).has_method("drain_audit_events"):
		var raw_events: Variant = (world as Object).call("drain_audit_events")
		if raw_events is Array:
			for ev_v in (raw_events as Array):
				if not (ev_v is Dictionary):
					continue
				_emit_structured_event(
					ev_v as Dictionary, world, ledger, broker_intel,
					cur_day_0, cur_tick, tpd, qs, structured_open_wh_keys
				)

	for wh_ev_v in ledger_open_wh_events:
		var wh_ev: Dictionary = wh_ev_v as Dictionary
		var dedup_k: String = "%s|%s" % [String(wh_ev["account_id"]), String(wh_ev["port_id"])]
		if not structured_open_wh_keys.has(dedup_k):
			_append_json_line(wh_ev)


func _emit_structured_event(
		ev: Dictionary,
		world: Variant,
		ledger: Ledger,
		broker_intel: Variant,
		cur_day_0: int,
		cur_tick: int,
		tpd: int,
		qs: int,
		structured_open_wh_keys: Dictionary) -> void:
	var ev_type: String = String(ev.get("ev", ""))
	var kind: String = String(ev.get("kind", ""))

	if ev_type == "ai_trade" or kind == Market.EVENT_MARKET_BUY or kind == Market.EVENT_MARKET_SELL or kind == BuyOrders.EVENT_BUY_ORDER_DELIVERY:
		_emit_structured_trade(ev, ev_type, kind, world, ledger, broker_intel, cur_day_0, cur_tick, tpd, qs)
		return

	if ev_type == "ai_shipyard" or kind == HullRepairManager.EVENT_KIND or kind == "record_ship_purchase" or kind == "record_shipbuilding_prepayment" or kind == "record_shipbuilding_cancellation" or kind == "ship_order" or kind == "ship_delivered" or kind == "ship_repair" or kind == "ship_purchase":
		_emit_structured_shipyard(ev, kind, world, ledger, cur_day_0, cur_tick)
		return

	if ev_type == "ai_industry" or kind == Accounting.EVENT_PROPERTY_ACQUISITION or kind == "build_workshop" or kind == "rebuild_workshop" or kind == "acquire_workshop" or kind == "reopen_workshop" or kind == "build_housing" or kind == "acquire_housing" or kind == "open_warehouse" or kind == "liner_assign" or kind == "liner_detach":
		_emit_structured_industry(ev, kind, ledger, cur_day_0, cur_tick, structured_open_wh_keys)


func _emit_structured_trade(
		ev: Dictionary,
		ev_type: String,
		kind: String,
		world: Variant,
		ledger: Ledger,
		broker_intel: Variant,
		cur_day_0: int,
		cur_tick: int,
		tpd: int,
		qs: int) -> void:
	var action: String = String(ev.get("action", ""))
	if action.is_empty():
		if kind == Market.EVENT_MARKET_BUY:
			action = "buy"
		elif kind == Market.EVENT_MARKET_SELL or kind == BuyOrders.EVENT_BUY_ORDER_DELIVERY:
			action = "sell"
		else:
			action = "buy"

	var acct_id: String = _resolve_trader_entity_from_event(
		ev, "buyer_account" if action == "buy" else "seller_account"
	)
	if acct_id.is_empty() or not _trader_entities.has(acct_id):
		return

	var ev_day: int = int(ev.get("day", cur_day_0 + 1))
	var ev_tick: int = int(ev.get("tick", cur_tick))
	var port_id: String = _resolve_port_id_from_event(ev)
	var order_id: String = String(ev.get("order_id", ""))
	var good_id: String = String(ev.get("good_id", ""))
	var qty_raw: int = int(ev.get("qty_raw", 0))
	var qty_units: int = int(qty_raw / qs) if qty_raw > 0 else int(ev.get("qty_units", 0))

	var total_silver_raw: int = int(ev.get(
		"total_silver_raw",
		ev.get("gross_amount_raw", ev.get("trade_amount_raw", 0))
	))
	var unit_price_raw: int = int((total_silver_raw * qs + qty_raw / 2) / qty_raw) if qty_raw > 0 else int(ev.get("unit_price_raw", 0))

	var city_tax_raw: int = int(ev.get("city_tax_raw", 0))
	var gov_tax_raw: int = int(ev.get("gov_tax_raw", 0))
	var tax_raw: int = int(ev["tax_raw"]) if ev.has("tax_raw") else (city_tax_raw + gov_tax_raw)

	var cogs_ex_tax_raw: int = int(ev.get("seller_ex_tax_cogs_raw", ev.get("seller_cogs_raw", 0)))
	var cogs_total_raw: int = int(ev.get("seller_total_cogs_raw", cogs_ex_tax_raw))
	var realized_pnl_raw: int = 0 if action == "buy" else (total_silver_raw - tax_raw - cogs_ex_tax_raw)

	var fleet_id_v: Variant = ev.get("fleet_id", "")
	var fleet_id: String = String(fleet_id_v) if fleet_id_v != null else ""
	var is_liner: bool = bool(ev.get("is_liner", false))
	if not ev.has("is_liner") and not fleet_id.is_empty():
		is_liner = _check_fleet_is_liner(world, fleet_id)

	var target_port_id: String = String(ev.get("target_port_id", ""))
	var intel_source: String = String(ev.get("intel_source", ""))
	var intel_age_days: int = int(ev.get("intel_age_days", 0))
	var valid_src: bool = (
		intel_source == "live"
		or intel_source == "owner_ledger"
		or intel_source == "port_ledger"
		or intel_source == "unknown_fallback"
		or intel_source == "fog_blind"
	)
	if not valid_src:
		var intel_info: Dictionary = _resolve_intel_provenance(world, broker_intel, acct_id, port_id, ev_tick, tpd, target_port_id)
		intel_source = String(intel_info.get("source", "unknown_fallback"))
		intel_age_days = int(intel_info.get("age_days", 0))
	else:
		intel_age_days = maxi(0, intel_age_days)

	var cash_after_raw: int = int(ev["cash_after_raw"]) if ev.has("cash_after_raw") else _wallet_balance_for_entity(ledger, acct_id)

	var grp_id: String = acct_id if _official_staple_ids.has(acct_id) else GROUP_RIVAL_TOTAL
	_record_trade_counters(grp_id, acct_id, action, good_id, qty_raw, total_silver_raw, realized_pnl_raw)

	_append_json_line({
		"ev": "ai_trade" if ev_type.is_empty() else ev_type,
		"day": int(ev_day),
		"tick": int(ev_tick),
		"account_id": acct_id,
		"fleet_id": fleet_id,
		"port_id": port_id,
		"target_port_id": target_port_id,
		"order_id": order_id,
		"action": action,
		"good_id": good_id,
		"qty_units": int(qty_units),
		"qty_raw": int(qty_raw),
		"total_silver_raw": int(total_silver_raw),
		"unit_price_raw": int(unit_price_raw),
		"tax_raw": int(tax_raw),
		"city_tax_raw": int(city_tax_raw),
		"gov_tax_raw": int(gov_tax_raw),
		"seller_ex_tax_cogs_raw": int(cogs_ex_tax_raw),
		"seller_total_cogs_raw": int(cogs_total_raw),
		"realized_pnl_raw": int(realized_pnl_raw),
		"cash_after_raw": int(cash_after_raw),
		"intel_source": intel_source,
		"intel_age_days": int(intel_age_days),
		"is_liner": is_liner,
	})


func _emit_structured_shipyard(
		ev: Dictionary,
		kind: String,
		world: Variant,
		ledger: Ledger,
		cur_day_0: int,
		cur_tick: int) -> void:
	var acct_id: String = _resolve_trader_entity_from_event(ev, "payer_account")
	if acct_id.is_empty():
		acct_id = _resolve_trader_entity_from_event(ev, "owner_account")
	if acct_id.is_empty():
		acct_id = _resolve_trader_entity_from_event(ev, "buyer_account")
	if acct_id.is_empty() or not _trader_entities.has(acct_id):
		return

	var action: String = String(ev.get("action", ""))
	if action.is_empty():
		if kind == HullRepairManager.EVENT_KIND or kind == "ship_repair":
			action = "repair"
		elif kind == "record_ship_purchase" or kind == "ship_purchase":
			action = "build_ship"
		elif kind == "record_shipbuilding_prepayment" or kind == "ship_order":
			action = "order_ship"
		elif kind == "record_shipbuilding_cancellation":
			action = "cancel_ship"
		else:
			action = kind

	var port_id: String = _resolve_port_id_from_event(ev)
	var order_id: String = String(ev.get("order_id", ""))
	var fleet_id_v: Variant = ev.get("fleet_id", ev.get("target_fleet_id", ""))
	var fleet_id: String = String(fleet_id_v) if fleet_id_v != null else ""
	var ship_class: String = String(ev.get("ship_class", ev.get("ship_type_id", "")))
	var trigger_kind: String = String(ev.get("trigger_kind", ""))
	var cost_raw: int = int(ev.get("cost_raw", ev.get("net_paid_raw", ev.get("amount_raw", 0))))
	var cash_after_raw: int = int(ev["cash_after_raw"]) if ev.has("cash_after_raw") else _wallet_balance_for_entity(ledger, acct_id)
	var total_ships_after: int = int(ev["total_ships_after"]) if ev.has("total_ships_after") else _count_trader_ships(world, acct_id)

	_append_json_line({
		"ev": "ai_shipyard",
		"day": int(ev.get("day", cur_day_0 + 1)),
		"tick": int(ev.get("tick", cur_tick)),
		"account_id": acct_id,
		"fleet_id": fleet_id,
		"port_id": port_id,
		"order_id": order_id,
		"action": action,
		"ship_class": ship_class,
		"trigger_kind": trigger_kind,
		"cost_raw": int(cost_raw),
		"cash_after_raw": int(cash_after_raw),
		"total_ships_after": int(total_ships_after),
	})


func _emit_structured_industry(
		ev: Dictionary,
		kind: String,
		ledger: Ledger,
		cur_day_0: int,
		cur_tick: int,
		structured_open_wh_keys: Dictionary) -> void:
	var acct_id: String = _resolve_trader_entity_from_event(ev, "buyer_account")
	if acct_id.is_empty():
		acct_id = _resolve_trader_entity_from_event(ev, "owner_account")
	if acct_id.is_empty() or not _trader_entities.has(acct_id):
		return

	var action: String = String(ev.get("action", ""))
	if action.is_empty():
		if kind == Accounting.EVENT_PROPERTY_ACQUISITION:
			var pkind: String = String(ev.get("property_kind", "workshop"))
			action = "acquire_housing" if pkind == "housing" else "acquire_workshop"
		else:
			action = kind

	var port_id: String = _resolve_port_id_from_event(ev)
	var project_id: String = String(ev.get("project_id", ev.get("property_id", "")))
	var good_id: String = String(ev.get("good_id", ""))
	if action == "build_housing" or action == "acquire_housing" or action == "open_warehouse":
		good_id = ""
	var cost_raw: int = int(ev.get("cost_raw", ev.get("price_raw", ev.get("amount_raw", 0))))
	var cash_after_raw: int = int(ev["cash_after_raw"]) if ev.has("cash_after_raw") else _wallet_balance_for_entity(ledger, acct_id)
	var reason_code: String = String(ev.get("reason_code", ""))

	if action == "open_warehouse" and not port_id.is_empty():
		structured_open_wh_keys["%s|%s" % [acct_id, port_id]] = true

	_append_json_line({
		"ev": "ai_industry",
		"day": int(ev.get("day", cur_day_0 + 1)),
		"tick": int(ev.get("tick", cur_tick)),
		"account_id": acct_id,
		"port_id": port_id,
		"project_id": project_id,
		"action": action,
		"good_id": good_id,
		"cost_raw": int(cost_raw),
		"cash_after_raw": int(cash_after_raw),
		"reason_code": reason_code,
	})


func on_day_finished(
		world: Variant,
		ledger: Ledger,
		broker_intel: Variant,
		completed_day_index: int,
		cur_tick: int,
		ticks_per_day: int,
		qty_scale: int,
		daily_settlement: Variant = null) -> void:
	if not _enabled:
		return
	if not _initialized or ledger == null:
		return
	drain_ledger(world, ledger, broker_intel, completed_day_index, cur_tick, ticks_per_day, qty_scale)
	_drain_player_auto_route_logs(world, broker_intel, cur_tick, ticks_per_day)
	if completed_day_index > 0 and completed_day_index != _last_famine_day:
		_last_famine_day = completed_day_index
		_update_city_famine_days(world, daily_settlement)
		_sample_fleets_daily(world, ticks_per_day)
	if completed_day_index > 0 and completed_day_index % ECONOMY_SNAPSHOT_PERIOD_DAYS == 0 and completed_day_index != _last_snapshot_day:
		_last_snapshot_day = completed_day_index
		_emit_city_economy_snapshot(world, ledger, completed_day_index, cur_tick, daily_settlement)
	if completed_day_index > 0 and completed_day_index % CAPACITY_AUDIT_PERIOD_DAYS == 0 and completed_day_index != _last_capacity_audit_day:
		_last_capacity_audit_day = completed_day_index
		_emit_shipping_capacity_audit(completed_day_index, cur_tick)
	if completed_day_index > 0 and completed_day_index % PERIOD_BENCHMARK_DAYS == 0 and completed_day_index != _last_benchmark_day:
		_last_benchmark_day = completed_day_index
		_emit_period_benchmark(world, ledger, completed_day_index, cur_tick)
	if completed_day_index > 0 and completed_day_index % AUDIT_PERIOD_DAYS == 0 and completed_day_index != _last_audit_day:
		_last_audit_day = completed_day_index
		_emit_monthly_audits(world, ledger, completed_day_index, cur_tick)
		_period_start_day = completed_day_index + 1
		flush()


func _emit_monthly_audits(world: Variant, ledger: Ledger, period_end_day: int, cur_tick: int) -> void:
	var idx_keys: Array = _tracked_accounts.keys()
	idx_keys.sort()
	var acct_eng: Variant = null
	if world != null and world is Object and (world as Object).has_method("accounting_engine"):
		acct_eng = (world as Object).call("accounting_engine")

	for k_v in idx_keys:
		var acct_idx: int = int(k_v)
		var b: Dictionary = _tracked_accounts[acct_idx]
		var acct_id: String = String(b["account_id"])
		var is_pl: bool = bool(b["is_player"])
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

		var net_worth_raw: int = actual_raw
		if acct_eng != null and acct_eng is Object and (acct_eng as Object).has_method("compute_account_net_worth_snapshot"):
			var acct_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[
				Ledger.AccountType.PLAYER if is_pl else Ledger.AccountType.TRADER
			]
			var nw_snap_v: Variant = (acct_eng as Object).call(
				"compute_account_net_worth_snapshot", world, [acct_type_str, acct_id]
			)
			if nw_snap_v is Dictionary and (nw_snap_v as Dictionary).has("total_net_worth_raw"):
				net_worth_raw = int((nw_snap_v as Dictionary)["total_net_worth_raw"])

		var assets_info: Dictionary = _count_account_assets(world, acct_id, is_pl)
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
			"net_worth_raw": int(net_worth_raw),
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
	if not _log_path.begins_with("user://") and not _log_path.begins_with("/") and not _log_path.is_absolute_path():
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


func _resolve_trader_entity_from_event(ev: Dictionary, ref_key: String) -> String:
	var direct: String = String(ev.get("account_id", "")).strip_edges()
	if not direct.is_empty():
		return direct
	var ref_v: Variant = ev.get(ref_key, null)
	if ref_v is Array and (ref_v as Array).size() >= 2:
		var arr: Array = ref_v as Array
		if String(arr[0]) == Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]:
			return String(arr[1]).strip_edges()
		return ""
	if typeof(ref_v) == TYPE_STRING:
		var s: String = String(ref_v)
		var trader_prefix: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER] + ":"
		if s.begins_with(trader_prefix):
			return s.trim_prefix(trader_prefix).strip_edges()
	return ""


func _resolve_port_id_from_event(ev: Dictionary) -> String:
	var p: String = _sanitize_port_id(String(ev.get("port_id", "")))
	if not p.is_empty():
		return p
	return _sanitize_port_id(String(ev.get("city_id", "")))


func _sanitize_port_id(raw_port: String) -> String:
	var p: String = raw_port.strip_edges()
	if p.is_empty():
		return ""
	if p.begins_with("sb_") or p.begins_with("proj_") or p == "workshop" or p == "housing":
		return ""
	var col_idx: int = p.find(":")
	if col_idx >= 0:
		p = p.substr(0, col_idx).strip_edges()
	var at_idx: int = p.find("@")
	if at_idx >= 0:
		p = p.substr(at_idx + 1).strip_edges()
	if not _known_city_ids.is_empty() and not _known_city_ids.has(p):
		return ""
	return p


func _wallet_balance_for_entity(ledger: Ledger, entity_id: String) -> int:
	if ledger == null or not _acct_idx_by_entity.has(entity_id):
		return 0
	return int(ledger.balance_of(int(_acct_idx_by_entity[entity_id])))


func _check_fleet_is_liner(world: Variant, fleet_id: String) -> bool:
	if world == null or not (world is Object):
		return false
	if not (world as Object).has_method("fleet_registry") or not (world as Object).has_method("has_active_auto_route"):
		return false
	var freg: Variant = (world as Object).call("fleet_registry")
	if freg == null or not (freg is Object) or not (freg as Object).has_method("list_fleets"):
		return false
	for fl_v in (freg as Object).call("list_fleets"):
		var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
		if fl != null and fl.fleet_id == fleet_id:
			return bool((world as Object).call("has_active_auto_route", fl))
	return false


func _count_trader_ships(world: Variant, trader_id: String) -> int:
	if world == null or not (world is Object) or not (world as Object).has_method("fleet_registry"):
		return 0
	var freg: Variant = (world as Object).call("fleet_registry")
	if freg == null:
		return 0
	var total: int = 0
	var trader_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	for fl_v in freg.list_fleets():
		var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
		if fl == null or fl.owner_account_ref.size() < 2:
			continue
		if String(fl.owner_account_ref[0]) == trader_type_str and String(fl.owner_account_ref[1]) == trader_id:
			total += fl.ships.size()
	return total


func _resolve_intel_provenance(
		world: Variant,
		broker_intel: Variant,
		trader_id: String,
		port_id: String,
		cur_tick: int,
		tpd: int,
		target_port_id: String = "") -> Dictionary:
	var eval_port: String = target_port_id if (not target_port_id.is_empty() and target_port_id != port_id) else port_id
	var is_cross_port: bool = eval_port != port_id
	var trader_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	if world != null and world is Object:
		if (world as Object).has_method("get_trader_warehouse") and (world as Object).call("get_trader_warehouse", eval_port, trader_id) != null:
			return {"source": "live", "age_days": 0}
		if (world as Object).has_method("fleet_registry"):
			var freg: Variant = (world as Object).call("fleet_registry")
			if freg != null:
				for fl_v in freg.list_fleets():
					var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
					if fl != null and fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null and String(fl.current_port_id) == eval_port:
						if fl.owner_account_ref.size() >= 2 and String(fl.owner_account_ref[0]) == trader_type_str and String(fl.owner_account_ref[1]) == trader_id:
							return {"source": "live", "age_days": 0}
	if broker_intel != null and (broker_intel is BrokerIntel):
		var bi: BrokerIntel = broker_intel as BrokerIntel
		var acct_ref: Array = [trader_type_str, trader_id]
		var own_snaps: Dictionary = bi.owner_ledger_snapshot(acct_ref)
		var osnap: TraderIntel.CityMarketIntel = own_snaps.get(eval_port, null) as TraderIntel.CityMarketIntel
		var has_o: bool = osnap != null and not bool(osnap.is_unknown_fallback)
		var o_tick: int = int(osnap.observed_tick) if has_o else 0
		var p_snaps: Dictionary = bi.port_ledger_snapshot(port_id)
		var psnap: TraderIntel.CityMarketIntel = p_snaps.get(eval_port, null) as TraderIntel.CityMarketIntel
		var has_p: bool = psnap != null and not bool(psnap.is_unknown_fallback)
		var p_tick: int = int(psnap.observed_tick) if has_p else 0
		var eff_tpd: int = maxi(1, tpd)
		if has_o and (not has_p or o_tick >= p_tick):
			return {"source": "owner_ledger", "age_days": maxi(0, cur_tick - o_tick) / eff_tpd}
		if has_p:
			return {"source": "port_ledger", "age_days": maxi(0, cur_tick - p_tick) / eff_tpd}
	if not is_cross_port:
		return {"source": "live", "age_days": 0}
	return {"source": "unknown_fallback", "age_days": 0}


func _count_account_assets(world: Variant, acct_id: String, is_player: bool) -> Dictionary:
	var fl_cnt: int = 0
	var sh_cnt: int = 0
	var wh_cnt: int = 0
	var ws_cnt: int = 0
	var hs_cnt: int = 0
	if world != null and world is Object:
		var want_type: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER if is_player else Ledger.AccountType.TRADER]
		var freg: Variant = (world as Object).call("fleet_registry") if (world as Object).has_method("fleet_registry") else null
		if freg != null:
			for fl_v in freg.list_fleets():
				var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
				if fl != null and fl.owner_account_ref.size() >= 2 and String(fl.owner_account_ref[0]) == want_type and String(fl.owner_account_ref[1]) == acct_id:
					fl_cnt += 1
					sh_cnt += fl.ships.size()
		if (world as Object).has_method("list_city_ids"):
			for cid_v in (world as Object).call("list_city_ids"):
				var cid: String = String(cid_v)
				if is_player:
					if (world as Object).has_method("get_player_warehouse") and (world as Object).call("get_player_warehouse", cid, acct_id) != null:
						wh_cnt += 1
				else:
					if (world as Object).has_method("get_trader_warehouse") and (world as Object).call("get_trader_warehouse", cid, acct_id) != null:
						wh_cnt += 1
				var sim: SingleCitySimulation = (world as Object).call("get_city", cid) if (world as Object).has_method("get_city") else null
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


# ================================================================ Schema v3 平衡記錄儀擴充

func _new_cap_group_bucket() -> Dictionary:
	return {
		"qty_moved_raw": 0,
		"trade_count": 0,
		"buy_silver_raw": 0,
		"sell_silver_raw": 0,
		"realized_pnl_raw": 0,
		"load_factor_sum_bps": 0,
		"load_factor_samples": 0,
		"empty_leg_count": 0,
		"sailing_ticks": 0,
		"docked_ticks": 0,
	}


func _ensure_cap_group(group_id: String) -> Dictionary:
	if not _cap_groups.has(group_id):
		_cap_groups[group_id] = _new_cap_group_bucket()
	return _cap_groups[group_id] as Dictionary


func _init_v3_orders_and_counters(world: Variant) -> void:
	var cids: Array = []
	for cid_v in _known_city_ids:
		cids.append(String(cid_v))
	cids.sort()
	_cities_order = PackedStringArray()
	_city_famine_days.clear()
	for cid in cids:
		_cities_order.append(cid)
		_city_famine_days[cid] = 0

	var gset: Dictionary = {}
	if world != null and world is Object and (world as Object).has_method("get_city"):
		for cid in _cities_order:
			var sim: SingleCitySimulation = (world as Object).call("get_city", cid)
			if sim == null:
				continue
			for gv in sim.tracked_goods():
				gset[String(gv)] = true
			if not gset.is_empty():
				break
	var gids: Array = gset.keys()
	gids.sort()
	_goods_order = PackedStringArray()
	_good_idx_by_id.clear()
	for i in range(gids.size()):
		var gid: String = String(gids[i])
		_goods_order.append(gid)
		_good_idx_by_id[gid] = i

	_goods_moved_raw = PackedInt64Array()
	_goods_moved_raw.resize(_goods_order.size())
	_goods_moved_raw.fill(0)

	_cap_groups.clear()
	for oid_v in _official_staple_ids:
		_ensure_cap_group(String(oid_v))
	_ensure_cap_group(GROUP_RIVAL_TOTAL)
	_ensure_cap_group(GROUP_PLAYER_MANUAL)
	_ensure_cap_group(GROUP_PLAYER_AUTO)

	_acct_cum_stats.clear()
	_acct_cum_stats[_player_id] = {"cum_realized_pnl_raw": 0, "sells_count": 0, "loss_sells_count": 0}
	for tid_v in _trader_entities:
		var tid: String = String(tid_v)
		if not _official_staple_ids.has(tid):
			_acct_cum_stats[tid] = {"cum_realized_pnl_raw": 0, "sells_count": 0, "loss_sells_count": 0}

	_fleet_was_sailing.clear()
	if world != null and world is Object and (world as Object).has_method("fleet_registry"):
		var freg: Variant = (world as Object).call("fleet_registry")
		if freg != null and freg is Object and (freg as Object).has_method("list_fleets"):
			for fl_v in (freg as Object).call("list_fleets"):
				var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
				if fl != null:
					_fleet_was_sailing[fl.fleet_id] = (fl.status == Fleet.STATUS_SAILING)


func _record_trade_counters(
		group_id: String,
		acct_id: String,
		action: String,
		good_id: String,
		qty_raw: int,
		total_silver_raw: int,
		realized_pnl_raw: int) -> void:
	var b: Dictionary = _ensure_cap_group(group_id)
	b["trade_count"] = int(b["trade_count"]) + 1
	if action == "buy":
		b["buy_silver_raw"] = int(b["buy_silver_raw"]) + total_silver_raw
	else:
		b["sell_silver_raw"] = int(b["sell_silver_raw"]) + total_silver_raw
		b["realized_pnl_raw"] = int(b["realized_pnl_raw"]) + realized_pnl_raw
		b["qty_moved_raw"] = int(b["qty_moved_raw"]) + qty_raw
		if _good_idx_by_id.has(good_id):
			var gi: int = int(_good_idx_by_id[good_id])
			_goods_moved_raw[gi] = _goods_moved_raw[gi] + qty_raw
		if _acct_cum_stats.has(acct_id):
			var st: Dictionary = _acct_cum_stats[acct_id]
			st["cum_realized_pnl_raw"] = int(st["cum_realized_pnl_raw"]) + realized_pnl_raw
			st["sells_count"] = int(st["sells_count"]) + 1
			if realized_pnl_raw < 0:
				st["loss_sells_count"] = int(st["loss_sells_count"]) + 1


func _fleet_cargo_cap_raw(fl: Fleet.FleetInstance) -> int:
	if fl == null:
		return 0
	var cap_if: PackedInt64Array = fl.total_cargo_capacity
	if not IntFrac.is_valid(cap_if) or IntFrac.sign(cap_if) <= 0:
		return 0
	var cap_bf: Array = BigFrac.mul(BigFrac.from_int_frac(cap_if), BigFrac.from_int(_qty_scale))
	return maxi(0, BigFrac.round_half_to_even_int(cap_bf))


func _fleet_load_factor_bps(fl: Fleet.FleetInstance, world: Variant) -> int:
	if fl == null:
		return 0
	if fl.cargo_hold == null or fl.cargo_hold.list_goods().is_empty():
		return 0
	var cap_if: PackedInt64Array = fl.total_cargo_capacity
	if not IntFrac.is_valid(cap_if) or IntFrac.sign(cap_if) <= 0:
		return 0
	var per_good: Variant = null
	var def_space: Variant = [1, 1]
	if world != null and world is Object and (world as Object).has_method("config"):
		var wcfg: Dictionary = (world as Object).call("config") as Dictionary
		per_good = wcfg.get("per_good_cargo_spaces", null)
		if wcfg.has("default_good_cargo_space"):
			def_space = wcfg["default_good_cargo_space"]
	var used_bf: Array = fl.cargo_hold.used_cargo_space_big(per_good, def_space)
	if used_bf.is_empty() or BigFrac.sign_of(used_bf) <= 0:
		return 0
	var ratio_bf: Array = BigFrac.div(used_bf, BigFrac.from_int_frac(cap_if))
	var bps_bf: Array = BigFrac.mul(ratio_bf, BigFrac.from_int(BPS_DENOM))
	return clampi(BigFrac.round_half_to_even_int(bps_bf), 0, BPS_DENOM)


func _price_bps_of_base_int(cur_if: PackedInt64Array, base_if: PackedInt64Array) -> int:
	if not IntFrac.is_valid(cur_if) or not IntFrac.is_valid(base_if):
		return 0
	if IntFrac.sign(base_if) <= 0:
		return 0
	var cur_bf: Array = BigFrac.from_int_frac(cur_if)
	var base_bf: Array = BigFrac.from_int_frac(base_if)
	var bps_bf: Array = BigFrac.mul(BigFrac.div(cur_bf, base_bf), BigFrac.from_int(BPS_DENOM))
	return maxi(0, BigFrac.round_half_to_even_int(bps_bf))


func _emit_world_baseline(world: Variant, cur_day_0: int, cur_tick: int) -> void:
	if world == null or not (world is Object):
		return
	var cities_dict: Dictionary = {}
	for cid in _cities_order:
		var sim: SingleCitySimulation = (world as Object).call("get_city", cid) if (world as Object).has_method("get_city") else null
		if sim == null:
			continue
		var pops: Dictionary = sim.populations()
		var pop_poor: int = int(pops.get(Settlement.ResidentClass.POOR, pops.get("poor", 0)))
		var pop_middle: int = int(pops.get(Settlement.ResidentClass.MIDDLE, pops.get("middle", 0)))
		var pop_elite: int = int(pops.get(Settlement.ResidentClass.ELITE, pops.get("elite", 0)))
		var pop_rich: int = int(pops.get(Settlement.ResidentClass.RICH, pops.get("rich", 0)))
		var specs_arr: Array = []
		for sg_v in sim.specialty_goods().keys():
			specs_arr.append(String(sg_v))
		specs_arr.sort()
		var ws_agg: Dictionary = {}
		for ws_v in sim.workshops():
			if ws_v == null:
				continue
			var out_g: String = String(ws_v.output_good_id)
			var tier_i: int = int(ws_v.tier)
			var wk: String = "%s|%d" % [out_g, tier_i]
			if not ws_agg.has(wk):
				ws_agg[wk] = {"good_id": out_g, "count": 0, "tier": tier_i}
			ws_agg[wk]["count"] = int(ws_agg[wk]["count"]) + 1
		var ws_keys: Array = ws_agg.keys()
		ws_keys.sort()
		var ws_list: Array = []
		for wk in ws_keys:
			ws_list.append(ws_agg[wk])
		cities_dict[cid] = {
			"pop_poor": pop_poor,
			"pop_middle": pop_middle,
			"pop_elite": pop_elite,
			"pop_rich": pop_rich,
			"total_beds": int(sim.total_beds()),
			"specialties": specs_arr,
			"workshops": ws_list,
		}

	var official_svc: Variant = (world as Object).call("official_staple_service") if (world as Object).has_method("official_staple_service") else null
	var allowed_goods_arr: Array = []
	if official_svc != null and official_svc is Object:
		var ag_v: Variant = (official_svc as Object).get("_allowed_goods")
		if ag_v is Array:
			for g_v in (ag_v as Array):
				allowed_goods_arr.append(String(g_v))

	var cap_by_trader: Dictionary = {}
	var fl_cnt_by_trader: Dictionary = {}
	var sh_cnt_by_trader: Dictionary = {}
	var player_cap_raw: int = 0
	var player_fl_cnt: int = 0
	var player_sh_cnt: int = 0
	var trader_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var player_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var freg: Variant = (world as Object).call("fleet_registry") if (world as Object).has_method("fleet_registry") else null
	if freg != null and freg is Object and (freg as Object).has_method("list_fleets"):
		for fl_v in (freg as Object).call("list_fleets"):
			var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
			if fl == null or fl.owner_account_ref.size() < 2:
				continue
			var otype: String = String(fl.owner_account_ref[0])
			var oid: String = String(fl.owner_account_ref[1])
			var cap_r: int = _fleet_cargo_cap_raw(fl)
			if otype == trader_type_str:
				cap_by_trader[oid] = int(cap_by_trader.get(oid, 0)) + cap_r
				fl_cnt_by_trader[oid] = int(fl_cnt_by_trader.get(oid, 0)) + 1
				sh_cnt_by_trader[oid] = int(sh_cnt_by_trader.get(oid, 0)) + fl.ships.size()
			elif otype == player_type_str and oid == _player_id:
				player_cap_raw += cap_r
				player_fl_cnt += 1
				player_sh_cnt += fl.ships.size()

	var off_ids: Array = _official_staple_ids.keys()
	off_ids.sort()
	var official_fleets: Array = []
	for oid_v in off_ids:
		var oid: String = String(oid_v)
		var origin_p: String = ""
		var dest_p: String = ""
		if official_svc != null and official_svc is Object and (official_svc as Object).has_method("route_ports_of"):
			var rp_v: Variant = (official_svc as Object).call("route_ports_of", oid)
			if rp_v is Array and (rp_v as Array).size() >= 2:
				origin_p = String((rp_v as Array)[0])
				dest_p = String((rp_v as Array)[1])
		official_fleets.append({
			"account_id": oid,
			"origin_port": origin_p,
			"dest_port": dest_p,
			"total_cargo_cap_raw": int(cap_by_trader.get(oid, 0)),
			"allowed_goods": allowed_goods_arr.duplicate(),
		})

	var rival_ids: Array = []
	for tid_v in _trader_entities:
		var tid: String = String(tid_v)
		if not _official_staple_ids.has(tid):
			rival_ids.append(tid)
	rival_ids.sort()
	var rival_fleets: Array = []
	for tid in rival_ids:
		rival_fleets.append({
			"account_id": tid,
			"total_cargo_cap_raw": int(cap_by_trader.get(tid, 0)),
			"fleet_count": int(fl_cnt_by_trader.get(tid, 0)),
			"ship_count": int(sh_cnt_by_trader.get(tid, 0)),
		})

	var goods_arr: Array = []
	for g in _goods_order:
		goods_arr.append(g)
	var cities_arr: Array = []
	for c in _cities_order:
		cities_arr.append(c)

	_append_json_line({
		"ev": "world_baseline",
		"day": int(cur_day_0 + 1),
		"tick": int(cur_tick),
		"schema_columns": SCHEMA_COLUMNS.duplicate(),
		"goods_order": goods_arr,
		"cities_order": cities_arr,
		"cities": cities_dict,
		"fleets": {
			"official_staple": official_fleets,
			"rivals": rival_fleets,
			"player": {
				"account_id": _player_id,
				"total_cargo_cap_raw": player_cap_raw,
				"fleet_count": player_fl_cnt,
				"ship_count": player_sh_cnt,
			},
		},
	})


func _extract_city_reports_map(daily_settlement: Variant) -> Dictionary:
	var out: Dictionary = {}
	if not (daily_settlement is Dictionary):
		return out
	var raw_cr: Variant = (daily_settlement as Dictionary).get("city_reports", null)
	if raw_cr is Dictionary:
		for k_v in (raw_cr as Dictionary):
			var v: Variant = (raw_cr as Dictionary)[k_v]
			if v is Dictionary:
				out[String(k_v)] = v
	elif raw_cr is Array:
		for item_v in (raw_cr as Array):
			if not (item_v is Dictionary):
				continue
			var item: Dictionary = item_v as Dictionary
			var cid: String = String(item.get("city_id", ""))
			var rep_v: Variant = item.get("report", item)
			if not cid.is_empty() and rep_v is Dictionary:
				var rep_d: Dictionary = rep_v as Dictionary
				if rep_d.has("settlement") and rep_d["settlement"] is Dictionary:
					rep_d = rep_d["settlement"] as Dictionary
				out[cid] = rep_d
	return out


func _update_city_famine_days(world: Variant, daily_settlement: Variant) -> void:
	if world == null or not (world is Object):
		return
	var city_reports: Dictionary = _extract_city_reports_map(daily_settlement)
	for cid in _cities_order:
		var has_famine: bool = false
		if city_reports.has(cid) and city_reports[cid] is Dictionary:
			var r_recs: Array = (city_reports[cid] as Dictionary).get("resident_records", []) as Array
			for rr_v in r_recs:
				if not (rr_v is Dictionary):
					continue
				var rr: Dictionary = rr_v as Dictionary
				var g: String = String(rr.get("good_id", ""))
				if (g == "rice" or g == "salt") and not bool(rr.get("satisfied", true)):
					has_famine = true
					break
		elif (world as Object).has_method("get_city"):
			var sim: SingleCitySimulation = (world as Object).call("get_city", cid)
			if sim != null:
				var sat_map: Dictionary = sim.last_resident_consumption_satisfied()
				for cls_k in sat_map:
					var gm: Variant = sat_map[cls_k]
					if gm is Dictionary:
						if not bool((gm as Dictionary).get("rice", true)) or not bool((gm as Dictionary).get("salt", true)):
							has_famine = true
							break
		if has_famine:
			_city_famine_days[cid] = int(_city_famine_days.get(cid, 0)) + 1


func _sample_fleets_daily(world: Variant, ticks_per_day: int) -> void:
	if world == null or not (world is Object) or not (world as Object).has_method("fleet_registry"):
		return
	var freg: Variant = (world as Object).call("fleet_registry")
	if freg == null or not (freg is Object) or not (freg as Object).has_method("list_fleets"):
		return
	var tpd: int = maxi(1, ticks_per_day)
	var trader_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var player_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var has_ar_fn: bool = (world as Object).has_method("has_active_auto_route")
	for fl_v in (freg as Object).call("list_fleets"):
		var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
		if fl == null or fl.owner_account_ref.size() < 2:
			continue
		var otype: String = String(fl.owner_account_ref[0])
		var oid: String = String(fl.owner_account_ref[1])
		var grp: String = ""
		if otype == trader_type_str:
			grp = oid if _official_staple_ids.has(oid) else GROUP_RIVAL_TOTAL
		elif otype == player_type_str and oid == _player_id:
			var is_auto: bool = has_ar_fn and bool((world as Object).call("has_active_auto_route", fl))
			grp = GROUP_PLAYER_AUTO if is_auto else GROUP_PLAYER_MANUAL
		else:
			continue
		var b: Dictionary = _ensure_cap_group(grp)
		var is_sailing: bool = (fl.status == Fleet.STATUS_SAILING)
		var was_sailing: bool = bool(_fleet_was_sailing.get(fl.fleet_id, false))
		if is_sailing:
			b["sailing_ticks"] = int(b["sailing_ticks"]) + tpd
			if not was_sailing:
				var lf_bps: int = _fleet_load_factor_bps(fl, world)
				b["load_factor_sum_bps"] = int(b["load_factor_sum_bps"]) + lf_bps
				b["load_factor_samples"] = int(b["load_factor_samples"]) + 1
				if lf_bps == 0:
					b["empty_leg_count"] = int(b["empty_leg_count"]) + 1
		else:
			b["docked_ticks"] = int(b["docked_ticks"]) + tpd
		_fleet_was_sailing[fl.fleet_id] = is_sailing


func _emit_city_economy_snapshot(
		world: Variant,
		ledger: Ledger,
		completed_day_index: int,
		cur_tick: int,
		daily_settlement: Variant) -> void:
	if world == null or not (world is Object) or not (world as Object).has_method("get_city"):
		return
	var city_reports: Dictionary = _extract_city_reports_map(daily_settlement)
	var goods_matrix: Array = []
	var city_macro: Array = []

	for cid in _cities_order:
		var sim: SingleCitySimulation = (world as Object).call("get_city", cid)
		if sim == null:
			var empty_row: Array = []
			for _gi in range(_goods_order.size()):
				empty_row.append([0, 0, 0, 0, INFINITE_DOS_DAYS, 0, 0])
			goods_matrix.append(empty_row)
			city_macro.append([0, 0, 0, 0, 0, int(_city_famine_days.get(cid, 0))])
			continue

		var cwh: Variant = sim.city_warehouse()
		var mkt: Market = sim.market()
		var pmodel: Variant = mkt.price_model if mkt != null else null
		var prod_by_good: Dictionary = {}
		var res_by_good: Dictionary = {}
		var ws_cons_by_good: Dictionary = {}
		var ws_idle_by_good: Dictionary = {}

		if city_reports.has(cid) and city_reports[cid] is Dictionary:
			var crep: Dictionary = city_reports[cid] as Dictionary
			for wr_v in crep.get("workshop_records", []):
				if not (wr_v is Dictionary):
					continue
				var wr: Dictionary = wr_v as Dictionary
				var og: String = String(wr.get("output_good_id", ""))
				var oq: int = int(wr.get("output_quantity", 0))
				if oq > 0:
					prod_by_good[og] = int(prod_by_good.get(og, 0)) + oq
				elif not bool(wr.get("is_mothballed", false)) and int(wr.get("locked_workers", 0)) > 0:
					ws_idle_by_good[og] = int(ws_idle_by_good.get(og, 0)) + 1
			for rr_v in crep.get("resident_records", []):
				if not (rr_v is Dictionary):
					continue
				var rr: Dictionary = rr_v as Dictionary
				var rg: String = String(rr.get("good_id", ""))
				res_by_good[rg] = int(res_by_good.get(rg, 0)) + int(rr.get("demanded", 0))
		else:
			var active_p: Dictionary = sim.active_daily_production_by_good()
			for pg_v in active_p:
				var pg: String = String(pg_v)
				var pv: Variant = active_p[pg_v]
				if pv is Array:
					prod_by_good[pg] = maxi(0, BigFrac.round_half_to_even_int(BigFrac.mul(pv as Array, BigFrac.from_int(_qty_scale))))
				else:
					prod_by_good[pg] = maxi(0, int(pv))
			var class_dem: Dictionary = sim._get_resident_class_demands()
			for ck in class_dem:
				var cd_d: Variant = class_dem[ck]
				if cd_d is Dictionary:
					for dg_v in (cd_d as Dictionary):
						var dg: String = String(dg_v)
						var dv: Variant = (cd_d as Dictionary)[dg_v]
						if dv is Array:
							res_by_good[dg] = int(res_by_good.get(dg, 0)) + maxi(0, BigFrac.round_half_to_even_int(BigFrac.mul(dv as Array, BigFrac.from_int(_qty_scale))))
						else:
							res_by_good[dg] = int(res_by_good.get(dg, 0)) + maxi(0, int(dv))

		for ws_v in sim.workshops():
			if ws_v == null or ws_v.is_mothballed or ws_v.active_workers <= 0 or ws_v.max_workers <= 0:
				continue
			for inp_v in ws_v.full_input_demands:
				var inp: Array = inp_v as Array
				if inp.size() < 2:
					continue
				var ig: String = String(inp[0])
				var req_raw: int = int((int(inp[1]) * ws_v.active_workers + int(ws_v.max_workers / 2)) / ws_v.max_workers)
				ws_cons_by_good[ig] = int(ws_cons_by_good.get(ig, 0)) + req_raw

		var city_row: Array = []
		for gid in _goods_order:
			var stock_raw: int = int(cwh.quantity_of(gid)) if cwh != null else 0
			var d_prod: int = int(prod_by_good.get(gid, 0))
			var d_res: int = int(res_by_good.get(gid, 0))
			var d_ws: int = int(ws_cons_by_good.get(gid, 0))
			var tot_dem: int = d_res + d_ws
			var dos_days: int = INFINITE_DOS_DAYS if tot_dem <= 0 else mini(INFINITE_DOS_DAYS, int(stock_raw / tot_dem))
			var px_bps: int = 0
			if mkt != null and pmodel != null:
				px_bps = _price_bps_of_base_int(mkt.current_price(gid), pmodel.base_price_of(gid))
			var ws_idle: int = int(ws_idle_by_good.get(gid, 0))
			city_row.append([stock_raw, d_prod, d_res, d_ws, dos_days, px_bps, ws_idle])
		goods_matrix.append(city_row)

		var pops: Dictionary = sim.populations()
		var t_acct: Array = sim.municipal_treasury_account()
		var treas_raw: int = 0
		if t_acct.size() >= 2:
			var t_type: int = Ledger.ACCOUNT_TYPE_VALUES.find(String(t_acct[0]))
			if t_type >= 0:
				var t_idx: int = ledger.find_account(t_type, String(t_acct[1]))
				if t_idx >= 0:
					treas_raw = int(ledger.balance_of(t_idx))
		city_macro.append([
			int(pops.get(Settlement.ResidentClass.POOR, pops.get("poor", 0))),
			int(pops.get(Settlement.ResidentClass.MIDDLE, pops.get("middle", 0))),
			int(pops.get(Settlement.ResidentClass.ELITE, pops.get("elite", 0))),
			int(pops.get(Settlement.ResidentClass.RICH, pops.get("rich", 0))),
			treas_raw,
			int(_city_famine_days.get(cid, 0)),
		])

	_append_json_line({
		"ev": "city_economy_snapshot",
		"day": int(completed_day_index),
		"tick": int(cur_tick),
		"goods_matrix": goods_matrix,
		"city_macro": city_macro,
	})


func _emit_shipping_capacity_audit(completed_day_index: int, cur_tick: int) -> void:
	var g_keys: Array = _cap_groups.keys()
	g_keys.sort()
	var groups_out: Dictionary = {}
	for gk_v in g_keys:
		var gk: String = String(gk_v)
		var b: Dictionary = _cap_groups[gk] as Dictionary
		var samples: int = int(b["load_factor_samples"])
		var avg_lf: int = 0 if samples <= 0 else int((int(b["load_factor_sum_bps"]) + int(samples / 2)) / samples)
		groups_out[gk] = {
			"qty_moved_raw": int(b["qty_moved_raw"]),
			"trade_count": int(b["trade_count"]),
			"buy_silver_raw": int(b["buy_silver_raw"]),
			"sell_silver_raw": int(b["sell_silver_raw"]),
			"realized_pnl_raw": int(b["realized_pnl_raw"]),
			"avg_load_factor_bps": avg_lf,
			"empty_leg_count": int(b["empty_leg_count"]),
			"sailing_ticks": int(b["sailing_ticks"]),
			"docked_ticks": int(b["docked_ticks"]),
		}
		_cap_groups[gk] = _new_cap_group_bucket()

	var gm_out: Array = []
	for i in range(_goods_moved_raw.size()):
		gm_out.append(int(_goods_moved_raw[i]))
		_goods_moved_raw[i] = 0

	_append_json_line({
		"ev": "shipping_capacity_audit",
		"day": int(completed_day_index),
		"tick": int(cur_tick),
		"groups": groups_out,
		"goods_moved_raw": gm_out,
	})


func _emit_period_benchmark(world: Variant, ledger: Ledger, completed_day_index: int, cur_tick: int) -> void:
	if world == null or not (world is Object) or ledger == null:
		return
	var acct_eng: Variant = (world as Object).call("accounting_engine") if (world as Object).has_method("accounting_engine") else null
	var pg: Variant = (world as Object).call("polity_governance") if (world as Object).has_method("polity_governance") else null
	var circle_list: Array = []
	if pg != null and pg is Object and (pg as Object).has_method("circle_ids"):
		circle_list = (pg as Object).call("circle_ids") as Array

	var cap_by_acct: Dictionary = {}
	var trader_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
	var player_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var freg: Variant = (world as Object).call("fleet_registry") if (world as Object).has_method("fleet_registry") else null
	if freg != null and freg is Object and (freg as Object).has_method("list_fleets"):
		for fl_v in (freg as Object).call("list_fleets"):
			var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
			if fl == null or fl.owner_account_ref.size() < 2:
				continue
			var ck: String = "%s:%s" % [String(fl.owner_account_ref[0]), String(fl.owner_account_ref[1])]
			cap_by_acct[ck] = int(cap_by_acct.get(ck, 0)) + _fleet_cargo_cap_raw(fl)

	var entries: Array = []
	var accts_scan2: Array = ledger.list_accounts()
	var resolved_pid: String = _player_id
	if not _acct_idx_by_entity.has(resolved_pid):
		for idx_p2 in range(accts_scan2.size()):
			if ledger.account_type_of(idx_p2) == Ledger.AccountType.PLAYER:
				resolved_pid = ledger.account_entity_of(idx_p2)
				break
	# Player first, then sorted non-official rivals
	var targets: Array = [[true, resolved_pid]]
	var rival_ids: Array = []
	for tid_v in _trader_entities:
		var tid: String = String(tid_v)
		if not _official_staple_ids.has(tid):
			rival_ids.append(tid)
	rival_ids.sort()
	for tid in rival_ids:
		targets.append([false, tid])

	for pair_v in targets:
		var pair: Array = pair_v as Array
		var is_pl: bool = bool(pair[0])
		var aid: String = String(pair[1])
		var atype_str: String = player_type_str if is_pl else trader_type_str
		var cash_raw: int = _wallet_balance_for_entity(ledger, aid)
		var nw_raw: int = cash_raw
		if acct_eng != null and acct_eng is Object and (acct_eng as Object).has_method("compute_account_net_worth_snapshot"):
			var nw_snap: Variant = (acct_eng as Object).call("compute_account_net_worth_snapshot", world, [atype_str, aid])
			if nw_snap is Dictionary and (nw_snap as Dictionary).has("total_net_worth_raw"):
				nw_raw = int((nw_snap as Dictionary)["total_net_worth_raw"])
		var stand_pts: int = 0
		if pg != null and pg is Object and (pg as Object).has_method("standing_points"):
			for cid_v in circle_list:
				stand_pts += int((pg as Object).call("standing_points", [atype_str, aid], String(cid_v)))
		var st: Dictionary = _acct_cum_stats.get(aid, {"cum_realized_pnl_raw": 0, "sells_count": 0, "loss_sells_count": 0}) as Dictionary
		entries.append({
			"account_id": aid,
			"actor_tier": "player" if is_pl else "rival",
			"cash_raw": cash_raw,
			"net_worth_raw": nw_raw,
			"total_cargo_cap_raw": int(cap_by_acct.get("%s:%s" % [atype_str, aid], 0)),
			"cum_realized_pnl_raw": int(st["cum_realized_pnl_raw"]),
			"total_standing_pts": stand_pts,
			"sells_count": int(st["sells_count"]),
			"loss_sells_count": int(st["loss_sells_count"]),
		})

	_append_json_line({
		"ev": "period_benchmark",
		"day": int(completed_day_index),
		"tick": int(cur_tick),
		"accounts": entries,
	})


func _drain_player_auto_route_logs(
		world: Variant,
		broker_intel: Variant,
		cur_tick: int,
		ticks_per_day: int) -> void:
	if world == null or not (world is Object):
		return
	if not (world as Object).has_method("fleet_registry") or not (world as Object).has_method("inspect_player_auto_route"):
		return
	var freg: Variant = (world as Object).call("fleet_registry")
	if freg == null or not (freg is Object) or not (freg as Object).has_method("list_fleets"):
		return
	var player_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.PLAYER]
	var tpd: int = maxi(1, ticks_per_day)
	for fl_v in (freg as Object).call("list_fleets"):
		var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
		if fl == null or fl.owner_account_ref.size() < 2:
			continue
		if String(fl.owner_account_ref[0]) != player_type_str or String(fl.owner_account_ref[1]) != _player_id:
			continue
		var insp: Dictionary = (world as Object).call("inspect_player_auto_route", fl.fleet_id) as Dictionary
		if not bool(insp.get("ok", false)) or not bool(insp.get("has_route", false)):
			continue
		var ar_d: Dictionary = insp.get("auto_route", {}) as Dictionary
		var logs: Array = ar_d.get("recent_logs", []) as Array
		if logs.is_empty():
			continue
		var last_tick: int = int(_last_ar_log_tick.get(fl.fleet_id, -1))
		var seen_sigs: Dictionary = _last_ar_log_sigs.get(fl.fleet_id, {}) as Dictionary
		var max_tick_seen: int = last_tick
		for entry_v in logs:
			if not (entry_v is Dictionary):
				continue
			var entry: Dictionary = entry_v as Dictionary
			if String(entry.get("event", "")) != World.AUTO_ROUTE_LOG_ACTION:
				continue
			var tk: int = int(entry.get("tick_index", 0))
			if tk < last_tick:
				continue
			var atype: String = String(entry.get("action_type", ""))
			if atype != AutoRoute.ACTION_BUY_FROM_MARKET and atype != AutoRoute.ACTION_SELL_TO_MARKET:
				continue
			var port_id: String = String(entry.get("port_id", ""))
			var good_id: String = String(entry.get("good_id", ""))
			var qty_r: int = int(entry.get("qty_raw", entry.get("executed_qty_raw", 0)))
			var net_d: int = int(entry.get("net_cash_delta_raw", 0))
			var sig: String = "%d|%s|%s|%s|%d|%d" % [tk, port_id, good_id, atype, qty_r, net_d]
			if tk == last_tick and seen_sigs.has(sig):
				continue
			if tk > max_tick_seen:
				max_tick_seen = tk
				seen_sigs = {}
			seen_sigs[sig] = true
			var act_s: String = "buy" if atype == AutoRoute.ACTION_BUY_FROM_MARKET else "sell"
			var total_s: int = absi(net_d)
			var up_raw: int = int((total_s * _qty_scale + int(qty_r / 2)) / qty_r) if qty_r > 0 else 0
			var intel_age: int = 0
			if broker_intel != null and broker_intel is BrokerIntel:
				var snaps: Dictionary = (broker_intel as BrokerIntel).owner_ledger_snapshot([player_type_str, _player_id])
				var sn: TraderIntel.CityMarketIntel = snaps.get(port_id, null) as TraderIntel.CityMarketIntel
				if sn != null and sn.observed_tick > 0:
					intel_age = int(maxi(0, cur_tick - sn.observed_tick) / tpd)
			var day_i: int = maxi(1, int(entry.get("day_index", int(tk / tpd) + 1)))
			var tax_r: int = int(entry.get("tax_raw", 0))
			var pnl_r: int = int(entry.get("realized_pnl_raw", 0))
			record_player_trade(day_i, tk, port_id, good_id, act_s, "auto_route", qty_r, up_raw, total_s, tax_r, pnl_r, intel_age, 0)
		_last_ar_log_tick[fl.fleet_id] = max_tick_seen
		_last_ar_log_sigs[fl.fleet_id] = seen_sigs


func record_player_trade(
		day: int,
		tick: int,
		port_id: String,
		good_id: String,
		action: String,
		channel: String,
		qty_raw: int,
		unit_price_raw: int,
		total_silver_raw: int,
		tax_raw: int,
		realized_pnl_raw: int,
		intel_age_days: int,
		standing_delta_pts: int) -> void:
	if not _enabled:
		return
	var grp: String = GROUP_PLAYER_AUTO if channel == "auto_route" else GROUP_PLAYER_MANUAL
	_record_trade_counters(grp, _player_id, action, good_id, qty_raw, total_silver_raw, realized_pnl_raw)
	_append_json_line({
		"ev": "player_trade",
		"day": int(day),
		"tick": int(tick),
		"port_id": port_id,
		"good_id": good_id,
		"action": action,
		"channel": channel,
		"qty_raw": int(qty_raw),
		"unit_price_raw": int(unit_price_raw),
		"total_silver_raw": int(total_silver_raw),
		"tax_raw": int(tax_raw),
		"realized_pnl_raw": int(realized_pnl_raw),
		"intel_age_days": int(maxi(0, intel_age_days)),
		"standing_delta_pts": int(standing_delta_pts),
	})


func record_player_action(
		day: int,
		tick: int,
		action_type: String,
		port_id: String,
		target_id: String,
		silver_cost_raw: int) -> void:
	if not _enabled:
		return
	_append_json_line({
		"ev": "player_action",
		"day": int(day),
		"tick": int(tick),
		"action_type": action_type,
		"port_id": port_id,
		"target_id": target_id,
		"silver_cost_raw": int(silver_cost_raw),
	})

