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

const DEFAULT_SETTINGS_PATH: String = "user://settings.json"
const SETTING_KEY_ENABLED: String = "dev_ai_audit_logger_enabled"
const LOG_DIR: String = "user://ai_audit_logs"
const SCHEMA_VERSION: int = 2
const FLUSH_BATCH_SIZE: int = 500
const AUDIT_PERIOD_DAYS: int = 30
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
var _city_entity_by_idx: Dictionary = {} # city_acct_idx(int) -> city_id(String)
var _known_city_ids: Dictionary = {} # city_id(String) -> true
var _world_ref: WeakRef = null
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
	_city_entity_by_idx.clear()
	_known_city_ids.clear()
	_session_init_written = false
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

	var player_id: String = String(meta.get("player_id", "player"))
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

	var intel_source: String = String(ev.get("intel_source", ""))
	var intel_age_days: int = int(ev.get("intel_age_days", 0))
	if intel_source != "live" and intel_source != "owner_ledger" and intel_source != "port_ledger":
		var intel_info: Dictionary = _resolve_intel_provenance(world, broker_intel, acct_id, port_id, ev_tick, tpd)
		intel_source = String(intel_info.get("source", "live"))
		intel_age_days = int(intel_info.get("age_days", 0))
	else:
		intel_age_days = maxi(0, intel_age_days)

	var cash_after_raw: int = int(ev["cash_after_raw"]) if ev.has("cash_after_raw") else _wallet_balance_for_entity(ledger, acct_id)

	_append_json_line({
		"ev": "ai_trade" if ev_type.is_empty() else ev_type,
		"day": int(ev_day),
		"tick": int(ev_tick),
		"account_id": acct_id,
		"fleet_id": fleet_id,
		"port_id": port_id,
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
		tpd: int) -> Dictionary:
	if world != null and world is Object and (world as Object).has_method("fleet_registry"):
		var freg: Variant = (world as Object).call("fleet_registry")
		if freg != null:
			var trader_type_str: String = Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER]
			for fl_v in freg.list_fleets():
				var fl: Fleet.FleetInstance = fl_v as Fleet.FleetInstance
				if fl != null and fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null and String(fl.current_port_id) == port_id:
					if fl.owner_account_ref.size() >= 2 and String(fl.owner_account_ref[0]) == trader_type_str and String(fl.owner_account_ref[1]) == trader_id:
						return {"source": "live", "age_days": 0}
	if broker_intel != null and (broker_intel is BrokerIntel):
		var bi: BrokerIntel = broker_intel as BrokerIntel
		var acct_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.TRADER], trader_id]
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
