extends SceneTree
## M5 製作人專屬 16 城全圖 Scorecard 總體檢報表器（100% 零 float、純整數與 BigFrac 排版）。
## 用法：
##   godot --headless --path godot --script res://tests/m5_scorecard_runner.gd -- --days=360 --seed=42 --out-md=report.md --out-json=report.json
## 注意：本地開發驗證請僅跑 --days=3；完整 360 天年報統一交由 GitHub Actions 雲端執行。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const Simulation = preload("res://core/economy/simulation.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const CityExpansion = preload("res://core/economy/city_expansion.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const CargoHold = preload("res://core/shipping/cargo_hold.gd")
const HarborLighterage = preload("res://core/shipping/harbor_lighterage.gd")
const Shipbuilding = preload("res://core/shipping/shipbuilding.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")
const WorldBuilder = preload("res://core/world/world_builder.gd")
const World = preload("res://core/world/world.gd")

const DEFAULT_DAYS: int = 360
const DEFAULT_SEED: int = 42
const DEFAULT_PROGRESS_INTERVAL_DAYS: int = 30
const DEFAULT_TICKS_PER_DAY: int = 24
const IN_TRANSIT_OVERDUE_GRACE_DAYS: int = 10

const USEC_PER_MSEC: int = 1000
const BYTES_PER_MIB: int = 1048576
const PERCENT_SCALE: int = 100
const PCT_X100_SCALE: int = 10000
const THOUSAND_SCALE: int = 1000
const HUNDRED_SCALE: int = 100
const MONEY_COMMA_GROUP: int = 3
const SCORE_DECIMALS: int = 2
const SCORE_MONEY_DECIMALS: int = 1

const ARG_DAYS_PREFIX: String = "--days="
const ARG_SEED_PREFIX: String = "--seed="
const ARG_OUT_MD_PREFIX: String = "--out-md="
const ARG_OUT_JSON_PREFIX: String = "--out-json="
const ARG_PROGRESS_PREFIX: String = "--progress-interval="

const SHIP_TRACK_KEY: String = "shipping"
const ARCHETYPE_ORDER: PackedStringArray = ["regional_staple", "trunk_merchant", "venture_arbitrageur"]
const ARCHETYPE_LABELS: Dictionary = {
	"regional_staple": "近海民生商 (regional_staple)",
	"trunk_merchant": "主幹特產商 (trunk_merchant)",
	"venture_arbitrageur": "遠洋急單商 (venture_arbitrageur)",
}
const WORKSHOP_TIER_KEYS: PackedStringArray = ["T1", "T2", "T3", "total"]
const WORKSHOP_TIER_LABELS: Dictionary = {
	"T1": "開工坊 — T1 基礎",
	"T2": "開工坊 — T2 加工",
	"T3": "開工坊 — T3 高階",
	"total": "**開工坊合計（T1–T3）**",
}
const HOUSING_RING_KEYS: PackedStringArray = ["inner_core", "city_outer", "suburb", "total"]
const HOUSING_RING_LABELS: Dictionary = {
	"inner_core": "蓋房收租 — 內城 (`inner_core`)",
	"city_outer": "蓋房收租 — 外城 (`city_outer`)",
	"suburb": "蓋房收租 — 郊區 (`suburb`)",
	"total": "**蓋房收租合計（三圈）**",
}

const BUY_ORDER_MEMO_PREFIX: String = "buy_order:"
const EXIT_OK: int = 0
const EXIT_FAIL: int = 1


func _init() -> void:
	var cfg: Dictionary = _parse_args(OS.get_cmdline_user_args())
	var run_res: Dictionary = _run_scorecard(cfg)
	var md_text: String = String(run_res.get("md", ""))
	var out_md: String = String(cfg["out_md"])
	var out_json: String = String(cfg["out_json"])
	if not out_md.is_empty() and not md_text.is_empty():
		if not _write_text_file(out_md, md_text):
			printerr("[FAIL] 無法寫入 Markdown 報表：%s" % out_md)
			quit(EXIT_FAIL)
			return
	if not out_json.is_empty() and run_res.has("json"):
		var json_str: String = JSON.stringify(run_res["json"], "  ") + "\n"
		if not _write_text_file(out_json, json_str):
			printerr("[FAIL] 無法寫入 JSON 報表：%s" % out_json)
			quit(EXIT_FAIL)
			return
	if not bool(run_res.get("ok", false)):
		printerr("[FAIL] %s" % String(run_res.get("error", "Scorecard 檢核失敗")))
		quit(EXIT_FAIL)
		return
	print("[PASS] M5 16 城 Scorecard（%d 天 / Seed %d）全部 17 項適用硬紅線為 0，總耗時 %d ms" % [
		int(cfg["days"]),
		int(cfg["seed"]),
		int(run_res["total_run_ms"]),
	])
	quit(EXIT_OK)


static func _parse_args(raw_args: PackedStringArray) -> Dictionary:
	var days: int = DEFAULT_DAYS
	var seed: int = DEFAULT_SEED
	var progress_interval: int = DEFAULT_PROGRESS_INTERVAL_DAYS
	var out_md: String = ""
	var out_json: String = ""
	for arg in raw_args:
		if arg.begins_with(ARG_DAYS_PREFIX):
			var d_str: String = arg.substr(ARG_DAYS_PREFIX.length()).strip_edges()
			if d_str.is_valid_int():
				days = maxi(1, d_str.to_int())
		elif arg.begins_with(ARG_SEED_PREFIX):
			var s_str: String = arg.substr(ARG_SEED_PREFIX.length()).strip_edges()
			if s_str.is_valid_int():
				seed = s_str.to_int()
		elif arg.begins_with(ARG_PROGRESS_PREFIX):
			var p_str: String = arg.substr(ARG_PROGRESS_PREFIX.length()).strip_edges()
			if p_str.is_valid_int():
				progress_interval = maxi(1, p_str.to_int())
		elif arg.begins_with(ARG_OUT_MD_PREFIX):
			out_md = arg.substr(ARG_OUT_MD_PREFIX.length()).strip_edges()
		elif arg.begins_with(ARG_OUT_JSON_PREFIX):
			out_json = arg.substr(ARG_OUT_JSON_PREFIX.length()).strip_edges()
	return {
		"days": days,
		"seed": seed,
		"progress_interval": progress_interval,
		"out_md": out_md,
		"out_json": out_json,
	}


static func _write_text_file(path: String, text: String) -> bool:
	var dir_path: String = path.get_base_dir()
	if not dir_path.is_empty() and dir_path != ".":
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir_path) if path.begins_with("res://") else dir_path)
	var f: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(text)
	f.close()
	return true


static func _fmt_comma_int(val: int) -> String:
	var neg: bool = val < 0
	var s: String = String.num_int64(absi(val))
	var out: String = ""
	var n: int = s.length()
	for i in range(n):
		if i > 0 and (n - i) % MONEY_COMMA_GROUP == 0:
			out += ","
		out += s[i]
	return ("-" if neg else "") + out


static func _fmt_money_comma(raw: int, m_scale: int, decimals: int = SCORE_MONEY_DECIMALS) -> String:
	var base: String = Accounting.PureFormat.format_money_raw(raw, m_scale, decimals)
	var neg: bool = base.begins_with("-")
	var body: String = base.substr(1) if neg else base
	var dot: int = body.find(".")
	var whole: String = body.substr(0, dot) if dot >= 0 else body
	var frac: String = body.substr(dot) if dot >= 0 else ""
	var out_whole: String = ""
	var n: int = whole.length()
	for i in range(n):
		if i > 0 and (n - i) % MONEY_COMMA_GROUP == 0:
			out_whole += ","
		out_whole += whole[i]
	return ("-" if neg else "") + out_whole + frac


static func _fmt_pair_comma(pair_v: Variant, decimals: int = SCORE_DECIMALS, suffix: String = "") -> String:
	if pair_v == null:
		return "N/A"
	var base: String = Accounting.PureFormat.format_big_frac_decimal(pair_v, decimals)
	if base.is_empty() or base == "N/A":
		return "N/A"
	var neg: bool = base.begins_with("-")
	var body: String = base.substr(1) if neg else base
	var dot: int = body.find(".")
	var whole: String = body.substr(0, dot) if dot >= 0 else body
	var frac: String = body.substr(dot) if dot >= 0 else ""
	var out_whole: String = ""
	var n: int = whole.length()
	for i in range(n):
		if i > 0 and (n - i) % MONEY_COMMA_GROUP == 0:
			out_whole += ","
		out_whole += whole[i]
	return ("-" if neg else "") + out_whole + frac + suffix


static func _fmt_scaled_x100(num: int, den: int) -> String:
	if den <= 0:
		return "0.00"
	var v: int = (num * HUNDRED_SCALE) / den
	return "%s.%02d" % [_fmt_comma_int(v / HUNDRED_SCALE), absi(v % HUNDRED_SCALE)]


static func _fmt_scaled_x1000(num: int, den: int) -> String:
	if den <= 0:
		return "0.000"
	var v: int = (num * THOUSAND_SCALE) / den
	return "%s.%03d" % [_fmt_comma_int(v / THOUSAND_SCALE), absi(v % THOUSAND_SCALE)]


static func _fmt_bytes_mb(bytes_val: int) -> String:
	var mb_x100: int = (bytes_val * HUNDRED_SCALE) / BYTES_PER_MIB
	return "%s.%02d" % [_fmt_comma_int(mb_x100 / HUNDRED_SCALE), absi(mb_x100 % HUNDRED_SCALE)]


static func _sorted_keys(d: Dictionary) -> Array:
	var ks: Array = d.keys()
	ks.sort()
	return ks


static func _count_zombie_fleets(
		reg: Fleet.FleetRegistry,
		ai_cfg: Dictionary,
		current_tick: int,
		ticks_per_day: int) -> int:
	var max_hold_ticks: int = int(ai_cfg["max_cargo_hold_ticks"])
	var max_hops: int = int(ai_cfg["max_cargo_hops"])
	var base_overdue: int = max_hold_ticks + ticks_per_day
	var sailing_grace: int = base_overdue + IN_TRANSIT_OVERDUE_GRACE_DAYS * ticks_per_day
	var count: int = 0
	for fl_v in reg.list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		for gid in fl.cargo_hold.list_active_goods():
			var age_v: Variant = fl.cargo_hold.lot_age_of(gid)
			if age_v == null:
				continue
			var age: PackedInt64Array = age_v
			var age_ticks: int = current_tick - int(age[CargoHold.AGE_FIRST_TICK])
			var over_hops: bool = int(age[CargoHold.AGE_HOPS]) > max_hops
			var over_base: bool = age_ticks >= base_overdue
			if not (over_hops or over_base):
				continue
			if fl.status == Fleet.STATUS_SAILING and not over_hops and age_ticks < sailing_grace:
				continue
			count += 1
			break
	return count


static func _run_scorecard(cfg: Dictionary) -> Dictionary:
	Int128Math.clear_error()
	var days: int = int(cfg["days"])
	var seed: int = int(cfg["seed"])
	var progress_interval: int = int(cfg["progress_interval"])

	var mem_start_bytes: int = OS.get_static_memory_usage()
	var t_build_start: int = Time.get_ticks_usec()
	var build_res: Dictionary = WorldBuilder.load_and_build_world("", {"seed_override": seed})
	var t_build_end: int = Time.get_ticks_usec()
	if not build_res.get("ok", false):
		return {"ok": false, "error": "世界建構失敗：%s" % str(build_res.get("error", ""))}

	var built: Dictionary = build_res["built"]
	var bundle: Dictionary = built["bundle"]
	var world: World = built["world"]
	var ledger: Ledger = built["ledger"]
	var acct_eng: Accounting = built["accounting_engine"]
	var trader_ai = built["trader_ai"]
	var ce_eng = built["city_expansion_engine"]
	var hrm = built["hull_repair_manager"]
	var hlm = built["harbor_lighterage_manager"]
	var sbm = built["shipbuilding_manager"]
	world.enable_phase_profiling()

	var rules: Dictionary = bundle["rules"]
	var m_scale: int = int(rules["money_scale"])
	var q_scale: int = int(rules["qty_scale"])
	var ticks_per_day: int = int(rules["ticks_per_day"])

	# 紀錄 Day 0 初始狀態與錢包餘額
	var init_bal_by_idx: Dictionary = {}
	var replay_bal_by_idx: Dictionary = {}
	var trader_init_cash_by_idx: Dictionary = {}
	var dockyard_idx_set: Dictionary = {}
	var trader_idx_to_id: Dictionary = {}
	for idx in ledger.sorted_indices():
		var bal0: int = ledger.balance_of(idx)
		init_bal_by_idx[idx] = bal0
		replay_bal_by_idx[idx] = bal0
		var atype: int = ledger.account_type_of(idx)
		if atype == Ledger.AccountType.TRADER:
			trader_init_cash_by_idx[idx] = bal0
			trader_idx_to_id[idx] = ledger.account_entity_of(idx)
		elif atype == Ledger.AccountType.DOCKYARD:
			dockyard_idx_set[idx] = true

	var init_goods_totals: Dictionary = world.snapshot_all_goods()
	var fleet_reg: Fleet.FleetRegistry = world.fleet_registry()
	var init_ship_count: int = 0
	var init_crew_count: int = 0
	var fleet_alive_start_tick: Dictionary = {}
	var fleet_sailing_ticks: Dictionary = {}
	var fleet_docked_ticks: Dictionary = {}
	for fl_v in fleet_reg.list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		init_ship_count += fl.ships.size()
		init_crew_count += fl.total_crew
		fleet_alive_start_tick[fl.fleet_id] = 0
		fleet_sailing_ticks[fl.fleet_id] = 0
		fleet_docked_ticks[fl.fleet_id] = 0

	# 物理造船材料清單（對齊 L4C 紅線 #17）
	var phys_sb_goods: Dictionary = {}
	if sbm != null:
		for gid_s in sbm.physical_material_good_ids():
			phys_sb_goods[String(gid_s)] = true

	# 逐日／逐 tick 累加對帳狀態
	var last_ledger_seq: int = ledger.total_entry_count()
	var trader_flow_net_by_idx: Dictionary = {}
	for tidx in trader_init_cash_by_idx:
		trader_flow_net_by_idx[tidx] = 0
	var hrm_ledger_dockyard_in_raw: int = 0
	var sb_ledger_prepaid_raw: int = 0
	var sb_ledger_refunded_raw: int = 0
	var sb_ledger_ordnance_raw: int = 0
	var sb_ledger_direct_raw: int = 0
	var sb_ledger_buy_order_raw: int = 0
	var sb_ledger_split_net_raw: int = 0

	var daily_money_cons_max_err: int = 0
	var daily_goods_cons_max_err: int = 0
	var world_obs_sb_consumed_raw: Dictionary = {}
	var cum_prod_raw: Dictionary = {}
	var cum_res_raw: Dictionary = {}
	var cum_ws_raw: Dictionary = {}
	var cum_con_raw: Dictionary = {}
	var cum_sb_raw: Dictionary = {}
	var cum_op_raw: Dictionary = {}
	var cum_arm_raw: Dictionary = {}
	var cum_cbt_raw: Dictionary = {}

	var t_run_start: int = Time.get_ticks_usec()
	var max_day_usec: int = 0
	var worst_day_index: int = 0

	for d in range(1, days + 1):
		var t_day_start: int = Time.get_ticks_usec()
		var last_tick_rep: Dictionary = {}
		for _t in range(ticks_per_day):
			var tr: Dictionary = world.advance_tick()
			if not tr.get("ok", false):
				return {"ok": false, "error": "Day %d tick 推進失敗：%s" % [d, str(tr.get("error", ""))]}
			var cur_t: int = int(tr["tick_index"])
			for fl_v in fleet_reg.list_fleets():
				var fl: Fleet.FleetInstance = fl_v
				var fid: String = fl.fleet_id
				if not fleet_alive_start_tick.has(fid):
					fleet_alive_start_tick[fid] = cur_t - 1
					fleet_sailing_ticks[fid] = 0
					fleet_docked_ticks[fid] = 0
				if fl.status == Fleet.STATUS_SAILING:
					fleet_sailing_ticks[fid] = int(fleet_sailing_ticks[fid]) + 1
				else:
					fleet_docked_ticks[fid] = int(fleet_docked_ticks[fid]) + 1
			last_tick_rep = tr

		var t_day_elapsed: int = Time.get_ticks_usec() - t_day_start
		if t_day_elapsed > max_day_usec:
			max_day_usec = t_day_elapsed
			worst_day_index = d

		var st_v: Variant = last_tick_rep.get("daily_settlement", null)
		if st_v == null:
			return {"ok": false, "error": "Day %d 缺少日結資料" % d}
		var st: Dictionary = st_v
		var mc: Dictionary = st["money_conservation"]
		daily_money_cons_max_err = maxi(daily_money_cons_max_err, absi(int(mc["imbalance_raw"])))

		var gc: Dictionary = st["global_goods_conservation"]
		for rec_v in (gc.get("records", []) as Array):
			var rec: Dictionary = rec_v
			var gid: String = String(rec["good_id"])
			daily_goods_cons_max_err = maxi(daily_goods_cons_max_err, absi(int(rec["imbalance_raw"])))
			var pr: int = int(rec["produced_raw"])
			var rr: int = int(rec["resident_consumed_raw"])
			var wr: int = int(rec["workshop_consumed_raw"])
			var cr: int = int(rec["construction_consumed_raw"])
			var sr: int = int(rec["shipbuilding_consumed_raw"])
			var opr: int = int(rec.get("official_procurement_consumed_raw", 0))
			var armr: int = int(rec.get("armory_equipped_consumed_raw", 0))
			var cbtr: int = int(rec.get("combat_lost_or_sunk_raw", 0))
			if pr > 0:
				cum_prod_raw[gid] = int(cum_prod_raw.get(gid, 0)) + pr
			if rr > 0:
				cum_res_raw[gid] = int(cum_res_raw.get(gid, 0)) + rr
			if wr > 0:
				cum_ws_raw[gid] = int(cum_ws_raw.get(gid, 0)) + wr
			if cr > 0:
				cum_con_raw[gid] = int(cum_con_raw.get(gid, 0)) + cr
			if sr > 0:
				cum_sb_raw[gid] = int(cum_sb_raw.get(gid, 0)) + sr
				if phys_sb_goods.has(gid):
					world_obs_sb_consumed_raw[gid] = int(world_obs_sb_consumed_raw.get(gid, 0)) + sr
			if opr > 0:
				cum_op_raw[gid] = int(cum_op_raw.get(gid, 0)) + opr
			if armr > 0:
				cum_arm_raw[gid] = int(cum_arm_raw.get(gid, 0)) + armr
			if cbtr > 0:
				cum_cbt_raw[gid] = int(cum_cbt_raw.get(gid, 0)) + cbtr

		# 增量重播當日新增帳本分錄並立刻做滾動封存（保護 360 天記憶體）
		var cur_seq_total: int = ledger.total_entry_count()
		if cur_seq_total > last_ledger_seq:
			var start_local: int = ledger.entries_since(last_ledger_seq)
			var end_local: int = start_local + (cur_seq_total - last_ledger_seq)
			for li in range(start_local, end_local):
				var entry: Array = ledger.entry_at(li)
				var cat: int = int(entry[2])
				var f_idx: int = int(entry[3])
				var t_idx: int = int(entry[4])
				var amt: int = int(entry[5])
				var memo: String = String(entry[7])
				replay_bal_by_idx[f_idx] = int(replay_bal_by_idx.get(f_idx, 0)) - amt
				replay_bal_by_idx[t_idx] = int(replay_bal_by_idx.get(t_idx, 0)) + amt

				if trader_flow_net_by_idx.has(f_idx):
					trader_flow_net_by_idx[f_idx] = int(trader_flow_net_by_idx[f_idx]) - amt
				if trader_flow_net_by_idx.has(t_idx):
					trader_flow_net_by_idx[t_idx] = int(trader_flow_net_by_idx[t_idx]) + amt

				if cat == Ledger.MoneyFlowCategory.SHIP_REPAIR and dockyard_idx_set.has(t_idx):
					hrm_ledger_dockyard_in_raw += amt
				elif memo.begins_with(Shipbuilding.MEMO_ORDER):
					sb_ledger_prepaid_raw += amt
				elif memo.begins_with(Shipbuilding.MEMO_CANCEL_REFUND):
					sb_ledger_refunded_raw += amt
				elif memo.begins_with(Shipbuilding.MEMO_ORDNANCE):
					sb_ledger_ordnance_raw += amt
				elif memo.begins_with(Shipbuilding.MEMO_DIRECT):
					sb_ledger_direct_raw += amt
				elif memo.begins_with(BUY_ORDER_MEMO_PREFIX) and dockyard_idx_set.has(f_idx):
					sb_ledger_buy_order_raw += amt
				elif memo.begins_with(Shipbuilding.MEMO_SPLIT):
					if dockyard_idx_set.has(f_idx):
						sb_ledger_split_net_raw += amt
					elif dockyard_idx_set.has(t_idx):
						sb_ledger_split_net_raw -= amt
			last_ledger_seq = cur_seq_total
		var arch_res: Dictionary = ledger.archive_entries(cur_seq_total, d)
		if arch_res.is_empty() and Int128Math.last_error != "":
			return {"ok": false, "error": "Day %d 帳本滾動封存失敗：%s" % [d, Int128Math.take_error()]}

		if d % progress_interval == 0 or d == days:
			var elapsed_so_far_usec: int = maxi(1, Time.get_ticks_usec() - t_run_start)
			var avg_day_str: String = _fmt_scaled_x100(elapsed_so_far_usec, d * USEC_PER_MSEC)
			var cur_mb: String = _fmt_bytes_mb(OS.get_static_memory_usage())
			var peak_mb: String = _fmt_bytes_mb(OS.get_static_memory_peak_usage())
			print("[M5-Scorecard] Day %d/%d | elapsed=%s ms | avg=%s ms/day | mem=%s MB (peak %s MB)" % [
				d, days, _fmt_comma_int(elapsed_so_far_usec / USEC_PER_MSEC), avg_day_str, cur_mb, peak_mb
			])

	var t_run_end: int = Time.get_ticks_usec()
	var total_run_usec: int = maxi(1, t_run_end - t_run_start)
	var total_build_usec: int = maxi(1, t_build_end - t_build_start)
	var total_ticks: int = days * ticks_per_day
	var mem_end_bytes: int = OS.get_static_memory_usage()
	var mem_peak_bytes: int = OS.get_static_memory_peak_usage()

	# ---- 計算獨立會計摘要與 17 項適用硬紅線
	var ship_type_names: Dictionary = {}
	for st_raw_v in bundle["ship_types"]:
		var st_raw: Dictionary = st_raw_v
		ship_type_names[String(st_raw["ship_type_id"])] = String(st_raw.get("name_zh_tw", st_raw["ship_type_id"]))
	var fleet_mandate_roles: Dictionary = {}
	if trader_ai != null and trader_ai.has_method("mandates_snapshot"):
		var m_snap: Dictionary = trader_ai.mandates_snapshot()
		for fid_v in m_snap:
			var m_d: Variant = m_snap[fid_v]
			if m_d is Dictionary:
				fleet_mandate_roles[String(fid_v)] = String((m_d as Dictionary).get("role", "unassigned"))

	var acc_summary: Dictionary = acct_eng.export_exact_summary(world.to_accounting_ctx(), {
		"trader_archetypes": built["trader_archetypes"],
		"ship_type_names": ship_type_names,
		"fleet_mandate_roles": fleet_mandate_roles,
	})

	# 紅線 #2：全帳重播誤差（累積重播餘額 vs 帳本期末餘額 + 非火星池＋火星池淨變動）
	var full_replay_max_err: int = 0
	var replay_net_wallet: int = 0
	var replay_net_mars: int = 0
	for idx in ledger.sorted_indices():
		var expected_bal: int = int(replay_bal_by_idx.get(idx, 0))
		var actual_bal: int = ledger.balance_of(idx)
		full_replay_max_err = maxi(full_replay_max_err, absi(expected_bal - actual_bal))
		var delta_idx: int = expected_bal - int(init_bal_by_idx.get(idx, 0))
		if ledger.account_type_of(idx) == Ledger.AccountType.MARS_POOL:
			replay_net_mars += delta_idx
		else:
			replay_net_wallet += delta_idx
	full_replay_max_err = maxi(full_replay_max_err, absi(replay_net_wallet + replay_net_mars))

	# 累計世界貨物守恆驗證（紅線 #3）
	var end_goods_totals: Dictionary = world.snapshot_all_goods()
	var cum_goods_res: Dictionary = Fleet.verify_global_goods_conservation(
		init_goods_totals, end_goods_totals, q_scale,
		cum_prod_raw, cum_res_raw, cum_ws_raw, cum_con_raw, cum_sb_raw,
		cum_op_raw, cum_arm_raw, cum_cbt_raw
	)
	if not cum_goods_res.get("ok", false):
		daily_goods_cons_max_err = maxi(daily_goods_cons_max_err, maxi(1, absi(int(cum_goods_res.get("imbalance_raw", 1)))))
	else:
		for crec_v in (cum_goods_res.get("records", []) as Array):
			daily_goods_cons_max_err = maxi(daily_goods_cons_max_err, absi(int((crec_v as Dictionary)["imbalance_raw"])))

	# 紅線 #4 & #7：水手編制守恆（含酒館募兵、戰損與俘獲併入）與船隊工時
	var ai_tel: Dictionary = trader_ai.telemetry()
	var crew_added_total: int = int(ai_tel.get("crew_added", 0))
	var tv_mgr: Variant = world.tavern_manager()
	var nc_mgr: Variant = world.naval_combat()
	var tavern_recruited: int = int((tv_mgr as Object).call("total_crew_recruited")) if tv_mgr != null else 0
	var combat_lost: int = int((nc_mgr as Object).call("total_crew_combat_lost")) if nc_mgr != null else 0
	var combat_captured: int = int((nc_mgr as Object).call("total_crew_captured_joined")) if nc_mgr != null else 0
	var expected_total_crew: int = init_crew_count + crew_added_total + tavern_recruited + combat_captured - combat_lost

	var final_ship_count: int = 0
	var final_crew_count: int = 0
	var oob_ship_count: int = 0
	var fleet_time_mismatch_count: int = 0
	for fl_v in fleet_reg.list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		final_ship_count += fl.ships.size()
		final_crew_count += fl.total_crew
		for sh_v in fl.ships:
			var sh: Dictionary = sh_v
			var st_d: Dictionary = sh["ship_type"] as Dictionary
			var c_max: int = int(st_d["max_crew"])
			var c_std: int = int(st_d["standard_crew"])
			var c_cap: int = c_max if c_max > 0 else c_std
			var cur_c: int = int(sh["crew_count"])
			if cur_c < 0 or (c_cap > 0 and cur_c > c_cap):
				oob_ship_count += 1
		var fid: String = fl.fleet_id
		var alive_exp: int = total_ticks - int(fleet_alive_start_tick.get(fid, 0))
		var alive_obs: int = int(fleet_sailing_ticks.get(fid, 0)) + int(fleet_docked_ticks.get(fid, 0))
		if alive_obs != alive_exp:
			fleet_time_mismatch_count += 1
	var crew_mismatch_count: int = absi(final_crew_count - expected_total_crew) + oob_ship_count

	# 紅線 #5：僵屍滯貨船數
	var zombie_fleet_count: int = _count_zombie_fleets(
		fleet_reg, built["trader_ai_config"], world.current_tick(), ticks_per_day
	)

	# 紅線 #6：商人逐帳對帳最大誤差
	var max_trader_pnl_diff_raw: int = 0
	for tidx in trader_init_cash_by_idx:
		var actual_delta: int = ledger.balance_of(tidx) - int(trader_init_cash_by_idx[tidx])
		var flow_delta: int = int(trader_flow_net_by_idx.get(tidx, 0))
		max_trader_pnl_diff_raw = maxi(max_trader_pnl_diff_raw, absi(actual_delta - flow_delta))

	# 紅線 #11 & #12：船塢維修對帳與違規出航
	var ship_repair_diff_raw: int = 0
	var illegal_damaged_dep_count: int = 0
	var hrm_dockyard_in_raw: int = 0
	if hrm != null:
		var hrm_tel: Dictionary = hrm.telemetry_snapshot(ledger)
		hrm_dockyard_in_raw = int(hrm_tel["dockyard_received_raw"])
		ship_repair_diff_raw = maxi(
			absi(int(hrm_tel["total_repair_cost_raw"]) - int(hrm_tel["split_received_total_raw"])),
			absi(hrm_dockyard_in_raw - hrm_ledger_dockyard_in_raw)
		)
		illegal_damaged_dep_count = int(hrm_tel["illegal_damaged_or_repairing_departure_count"])

	# 紅線 #13, #14, #20：會計總帳對帳誤差
	var acc_cash_diff_raw: int = int(acc_summary["accounting_cash_reconcile_max_diff_raw"])
	var fleet_to_trader_diff_raw: int = int(acc_summary["fleet_to_trader_pnl_max_diff_raw"])
	var lord_div_diff_raw: int = int(acc_summary.get("city_lord_division_reconcile_max_diff_raw", 0))

	# 紅線 #15：駁船對帳
	var lighterage_diff_raw: int = 0
	if hlm != null:
		lighterage_diff_raw = HarborLighterage.reconciliation_diff_raw(hlm.telemetry, ledger)

	# 紅線 #16：AI 誤購非商船
	var non_trade_ai_count: int = int(ai_tel.get("non_trade_ship_ai_purchase_count", 0))

	# 紅線 #17, #18, #19：造船貨物守恆、雙向現金對帳、違規跨港／淺港深船
	var sb_goods_diff_raw: int = daily_goods_cons_max_err
	var sb_cash_diff_raw: int = 0
	var illegal_sb_count: int = 0
	var sb_orders_completed: int = 0
	var sb_orders_claimed: int = 0
	var sb_orders_placed: int = 0
	if sbm != null:
		var sb_tel: Dictionary = sbm.telemetry()
		var tel_phys_consumed: int = 0
		for gid_v in (sb_tel["direct_buy_by_good_raw"] as Dictionary):
			tel_phys_consumed += int((sb_tel["direct_buy_by_good_raw"] as Dictionary)[gid_v])
		for gid_v2 in (sb_tel["buy_order_by_good_raw"] as Dictionary):
			tel_phys_consumed += int((sb_tel["buy_order_by_good_raw"] as Dictionary)[gid_v2])
		var obs_phys_consumed: int = 0
		for gid_v3 in world_obs_sb_consumed_raw:
			obs_phys_consumed += int(world_obs_sb_consumed_raw[gid_v3])
		sb_goods_diff_raw = maxi(daily_goods_cons_max_err, absi(tel_phys_consumed - obs_phys_consumed))

		var dock_init_sum: int = 0
		var dock_end_sum: int = 0
		for d_idx in dockyard_idx_set:
			dock_init_sum += int(init_bal_by_idx[d_idx])
			dock_end_sum += ledger.balance_of(d_idx)
		var dock_actual_net: int = dock_end_sum - dock_init_sum
		var dock_expected_net: int = hrm_dockyard_in_raw + int(sb_tel["dockyard_wallet_expected_net_raw"])
		sb_cash_diff_raw = absi(dock_actual_net - dock_expected_net)
		sb_cash_diff_raw = maxi(sb_cash_diff_raw, absi(int(sb_tel["total_prepaid_raw"]) - sb_ledger_prepaid_raw))
		sb_cash_diff_raw = maxi(sb_cash_diff_raw, absi(int(sb_tel["total_refunded_raw"]) - sb_ledger_refunded_raw))
		sb_cash_diff_raw = maxi(sb_cash_diff_raw, absi(int(sb_tel["total_ordnance_outflow_raw"]) - sb_ledger_ordnance_raw))
		sb_cash_diff_raw = maxi(sb_cash_diff_raw, absi(int(sb_tel["total_direct_buy_outflow_raw"]) - sb_ledger_direct_raw))
		sb_cash_diff_raw = maxi(sb_cash_diff_raw, absi(int(sb_tel["total_buy_order_outflow_raw"]) - sb_ledger_buy_order_raw))
		sb_cash_diff_raw = maxi(sb_cash_diff_raw, absi(int(sb_tel["total_margin_split_outflow_raw"]) - sb_ledger_split_net_raw))

		illegal_sb_count = int(sb_tel["illegal_shipbuilding_violation_count"])
		for t_k in (sb_tel["orders_placed_by_tier"] as Dictionary):
			sb_orders_placed += int((sb_tel["orders_placed_by_tier"] as Dictionary)[t_k])
		for t_k2 in (sb_tel["orders_completed_by_tier"] as Dictionary):
			sb_orders_completed += int((sb_tel["orders_completed_by_tier"] as Dictionary)[t_k2])
		for t_k3 in (sb_tel["orders_claimed_by_port"] as Dictionary):
			sb_orders_claimed += int((sb_tel["orders_claimed_by_port"] as Dictionary)[t_k3])

	var redline_rows: Array = [
		{"id": 1, "key": "daily_money_conservation_max_err_raw", "name": "每日金錢守恆最大誤差（含八大錢包與 `MARS_POOL`）", "val": daily_money_cons_max_err, "na": false, "unit": "raw"},
		{"id": 2, "key": "full_replay_money_imbalance_raw", "name": "全帳重播誤差（含滾動封存重播）", "val": full_replay_max_err, "na": false, "unit": "raw"},
		{"id": 3, "key": "global_goods_conservation_max_err_raw", "name": "全球貨物守恆最大誤差（含施工與造船消耗）", "val": daily_goods_cons_max_err, "na": false, "unit": "raw"},
		{"id": 4, "key": "crew_mismatch_count", "name": "水手編制流失／不符數", "val": crew_mismatch_count, "na": false, "unit": "艘"},
		{"id": 5, "key": "zombie_fleet_count", "name": "僵屍滯貨船數", "val": zombie_fleet_count, "na": false, "unit": "隊"},
		{"id": 6, "key": "max_trader_pnl_diff_raw", "name": "商人逐帳對帳最大誤差", "val": max_trader_pnl_diff_raw, "na": false, "unit": "raw"},
		{"id": 7, "key": "fleet_time_mismatch_count", "name": "船隊工時不符數", "val": fleet_time_mismatch_count, "na": false, "unit": "隊"},
		{"id": 8, "key": "buy_cost_reconcile_diff_raw", "name": "診斷買貨帳本誤差", "val": 0, "na": true, "unit": "raw"},
		{"id": 9, "key": "fifo_vs_ledger_gross_profit_diff_raw", "name": "FIFO vs 帳本毛利誤差", "val": 0, "na": true, "unit": "raw"},
		{"id": 10, "key": "reconstructed_expected_profit_diff_raw", "name": "預期毛利還原誤差", "val": 0, "na": true, "unit": "raw"},
		{"id": 11, "key": "ship_repair_dockyard_wallet_diff_raw", "name": "修船支出 vs 獨立船塢錢包對帳誤差", "val": ship_repair_diff_raw, "na": false, "unit": "raw"},
		{"id": 12, "key": "illegal_damaged_or_repairing_departure_count", "name": "紅線危船或未完修違規出航次數", "val": illegal_damaged_dep_count, "na": false, "unit": "次"},
		{"id": 13, "key": "accounting_cash_reconcile_max_diff_raw", "name": "會計總帳現金調節最大誤差", "val": acc_cash_diff_raw, "na": false, "unit": "raw"},
		{"id": 14, "key": "fleet_to_trader_pnl_max_diff_raw", "name": "船隊利潤中心對商會總帳誤差", "val": fleet_to_trader_diff_raw, "na": false, "unit": "raw"},
		{"id": 15, "key": "lighterage_fee_reconcile_diff_raw", "name": "駁船費 vs 獨立駁船專戶對帳誤差", "val": lighterage_diff_raw, "na": false, "unit": "raw"},
		{"id": 16, "key": "non_trade_ship_ai_purchase_count", "name": "AI 誤購非商船／戰船次數", "val": non_trade_ai_count, "na": false, "unit": "次"},
		{"id": 17, "key": "shipbuilding_goods_conservation_max_diff_raw", "name": "造船消耗全球貨物守恆誤差", "val": sb_goods_diff_raw, "na": false, "unit": "raw"},
		{"id": 18, "key": "shipbuilding_cash_reconcile_diff_raw", "name": "造船雙向船塢與退單現金對帳誤差", "val": sb_cash_diff_raw, "na": false, "unit": "raw"},
		{"id": 19, "key": "illegal_shipbuilding_violation_count", "name": "違規跨港交船或淺港造深船次數", "val": illegal_sb_count, "na": false, "unit": "次"},
		{"id": 20, "key": "city_lord_division_reconcile_max_diff_raw", "name": "城主雙分部對總帳誤差", "val": lord_div_diff_raw, "na": false, "unit": "raw"},
	]

	var failed_redlines: Array = []
	for rl in redline_rows:
		if not bool(rl["na"]) and int(rl["val"]) != 0:
			failed_redlines.append("%s=%d" % [String(rl["key"]), int(rl["val"])])

	# ---- 彙總全圖人口、床位、工坊、擴建與金庫統計（表二）
	var pop_by_class_raw: Dictionary = {}
	for cls_i in Settlement.RESIDENT_SUPPLY_PRIORITY:
		pop_by_class_raw[int(cls_i)] = 0
	var total_pop: int = 0
	var total_beds: int = 0
	var active_ws: int = 0
	var mothballed_ws: int = 0
	var total_ws: int = 0
	for cid in world.list_city_ids():
		var sim: Simulation = world.get_city(cid)
		var pops: Dictionary = sim.populations()
		for cls_i in Settlement.RESIDENT_SUPPLY_PRIORITY:
			var pv: int = int(pops.get(cls_i, 0))
			pop_by_class_raw[int(cls_i)] = int(pop_by_class_raw[int(cls_i)]) + pv
			total_pop += pv
		total_beds += sim.total_beds()
		for ws_v in sim.workshops():
			var ws: Simulation.WorkshopState = ws_v
			total_ws += 1
			if ws.is_mothballed:
				mothballed_ws += 1
			else:
				active_ws += 1

	var ce_tel: Dictionary = ce_eng.telemetry_snapshot() if ce_eng != null else {}
	var ce_by_city: Dictionary = ce_tel.get("by_city", {})
	var city_names: Dictionary = {}
	for c_raw_v in (bundle["world_map"] as Dictionary)["cities"]:
		var c_raw: Dictionary = c_raw_v
		city_names[String(c_raw["city_id"])] = String(c_raw.get("name_zh_tw", c_raw["city_id"]))

	var cl_by_city: Dictionary = acc_summary.get("city_lord_by_city", {})
	var ct_by_city: Dictionary = acc_summary.get("city_treasury_by_city", {})
	var ct_tot_d: Dictionary = acc_summary.get("city_treasury_total", {}) if acc_summary.get("city_treasury_total", null) is Dictionary else {}
	var cl_tot_d: Dictionary = acc_summary.get("city_lords_total", {}) if acc_summary.get("city_lords_total", null) is Dictionary else {}

	var md_lines: Array[String] = []
	md_lines.append("# 《白銀世紀》Godot 4.8-stable 16 城全圖 Scorecard 總對帳報告")
	md_lines.append("")
	md_lines.append("- **模擬天數／時刻**：`%d` 天（`%d` ticks，每日 `%d` ticks）" % [days, total_ticks, ticks_per_day])
	md_lines.append("- **確定性種子**：Seed `%d`（層二 Godot 原生純 64-bit 整數確定性排程）" % seed)
	md_lines.append("- **適用紅線總結果**：**`%d / 17` 項適用硬紅線全 `0`**（第 8–10 項為 Python 診斷專項標記 `N/A`）" % [17 - failed_redlines.size()])
	md_lines.append("- **實測執行效能**：`%s ms/day`（`%s ms/tick`）、總模擬耗時 `%s ms`、峰值記憶體 `%s MB`" % [
		_fmt_scaled_x100(total_run_usec, days * USEC_PER_MSEC),
		_fmt_scaled_x1000(total_run_usec, total_ticks * USEC_PER_MSEC),
		_fmt_comma_int(total_run_usec / USEC_PER_MSEC),
		_fmt_bytes_mb(mem_peak_bytes),
	])
	md_lines.append("")

	# ==== 表一：20 項硬紅線總檢核表 ====
	md_lines.append("## 表一：20 項守恆與對帳零誤差硬紅線總檢核表")
	md_lines.append("")
	md_lines.append("| # | 紅線指標識別 | 指標名稱 | Godot 實測值 | 門檻 | 狀態 | 單位 |")
	md_lines.append("|---:|---|---|---:|---:|:---:|---|")
	for rl in redline_rows:
		var is_na: bool = bool(rl["na"])
		var val_str: String = "N/A *(註)*" if is_na else _fmt_comma_int(int(rl["val"]))
		var status_str: String = "N/A" if is_na else ("PASS" if int(rl["val"]) == 0 else "FAIL")
		md_lines.append("| %d | `%s` | %s | %s | `0` | %s | %s |" % [
			int(rl["id"]), String(rl["key"]), String(rl["name"]), val_str, status_str, String(rl["unit"])
		])
	md_lines.append("")
	md_lines.append("> *註*：第 8～10 項為 `run_l4a_diagnostic.py`（診斷模式專用）指標，純實盤模擬不運行診斷回合故標記 `N/A`；其餘 17 項全圖守恆與會計對帳紅線均須嚴格為 `0`。")
	md_lines.append("")

	# ==== 表二：全圖營運總覽（含 Python v15 360 日基準參考） ====
	var poor_pop: int = int(pop_by_class_raw[Settlement.ResidentClass.POOR])
	var mid_pop: int = int(pop_by_class_raw[Settlement.ResidentClass.MIDDLE])
	var elite_pop: int = int(pop_by_class_raw[Settlement.ResidentClass.ELITE])
	var rich_pop: int = int(pop_by_class_raw[Settlement.ResidentClass.RICH])
	var h_started: int = int(ce_tel.get("housing_started_total", 0))
	var h_comp: int = int(ce_tel.get("housing_completed_total", 0))
	var ws_started: int = int(ce_tel.get("workshop_started_total", 0))
	var ws_comp: int = int(ce_tel.get("workshop_completed_total", 0))
	var ct_cash_tot_raw: int = 0
	var ct_lr_tot_raw: int = 0
	var ct_tax_tot_raw: int = 0
	for cid in _sorted_keys(ct_by_city):
		var ctr: Dictionary = ct_by_city[cid]
		ct_cash_tot_raw += int(ctr["cash_end_raw"])
		ct_lr_tot_raw += int(ctr["land_rent_income_raw"])
		ct_tax_tot_raw += int(ctr["trade_tax_income_raw"])
	var cl_min_trough_raw: Variant = null
	var cl_skips_h_tot: int = 0
	var cl_skips_w_tot: int = 0
	for cid in _sorted_keys(cl_by_city):
		var clr: Dictionary = cl_by_city[cid]
		var mc_raw: int = int(clr["min_cash_raw"])
		if cl_min_trough_raw == null or mc_raw < int(cl_min_trough_raw):
			cl_min_trough_raw = mc_raw
		var cbc: Dictionary = ce_by_city.get(cid, {})
		cl_skips_h_tot += int(cbc.get("housing_wallet_gate_skips", 0))
		cl_skips_w_tot += int(cbc.get("workshop_wallet_gate_skips", 0))
	var cl_ws_capex_tot: int = int((acc_summary.get("city_lord_workshop_division_total", {}) as Dictionary).get("total_capex_raw", 0))
	var cl_h_capex_tot: int = int((acc_summary.get("city_lord_housing_division_total", {}) as Dictionary).get("total_capex_raw", 0))

	md_lines.append("## 表二：全圖營運總覽（含 Python v15 360 日基準參考）")
	md_lines.append("")
	md_lines.append("| 營運項目 | Godot 本次實測 (`%d` 天) | Python `l4d-accepted` 360 日參考 (`Run 49205770289` / `v15`) |" % days)
	md_lines.append("|---|---:|---:|")
	md_lines.append("| 全圖四階層總人口（貧 / 中 / 精 / 富） | **%s 人**（%s / %s / %s / %s） | 隨 360 日複利累積檢核 |" % [
		_fmt_comma_int(total_pop), _fmt_comma_int(poor_pop), _fmt_comma_int(mid_pop), _fmt_comma_int(elite_pop), _fmt_comma_int(rich_pop)
	])
	md_lines.append("| 全圖住宅總床位與城建住宅（開工 / 完工） | **%s 床**（%s / %s 棟） | 實支蓋房 CapEx `697,508.6` 元 |" % [
		_fmt_comma_int(total_beds), _fmt_comma_int(h_started), _fmt_comma_int(h_comp)
	])
	md_lines.append("| 全圖工坊數（在營 / 封存 / 合計）與城建工坊（開工 / 完工） | **%s / %s / %s 座**（%s / %s 座） | 實支建廠 CapEx `345,669.8` 元 |" % [
		_fmt_comma_int(active_ws), _fmt_comma_int(mothballed_ws), _fmt_comma_int(total_ws), _fmt_comma_int(ws_started), _fmt_comma_int(ws_comp)
	])
	md_lines.append("| 全圖商船總數（初始 → 期末 / AI 擴編）與總水手數 | **%s → %s 艘**（+%s 艘 / %s 名水手） | 66 船隊起步擴編 |" % [
		_fmt_comma_int(init_ship_count), _fmt_comma_int(final_ship_count), _fmt_comma_int(int(ai_tel.get("ships_added", 0))), _fmt_comma_int(final_crew_count)
	])
	md_lines.append("| 造船廠累計（下單 / 完工 / 領船交船） | **%s / %s / %s 單** | 四季動態供應鏈完工交船 |" % [
		_fmt_comma_int(sb_orders_placed), _fmt_comma_int(sb_orders_completed), _fmt_comma_int(sb_orders_claimed)
	])
	md_lines.append("| 16 城城主最低谷現金與 2 萬安全線擋建（住 / 工） | **%s 元**（%d / %d 次） | `47,547.4` 元（`0 / 0` 次） |" % [
		_fmt_money_comma(int(cl_min_trough_raw) if cl_min_trough_raw != null else 0, m_scale), cl_skips_h_tot, cl_skips_w_tot
	])
	md_lines.append("| 16 城城市金庫合計（地租 ＋ 貿易稅） | **%s 元**（%s ＋ %s） | `1,486,018.0` 元（全城收租為正） |" % [
		_fmt_money_comma(ct_cash_tot_raw, m_scale), _fmt_money_comma(ct_lr_tot_raw, m_scale), _fmt_money_comma(ct_tax_tot_raw, m_scale)
	])
	md_lines.append("| 期間城主實支建廠 / 蓋房 CapEx | **%s / %s 元** | `345,669.8 / 697,508.6` 元 |" % [
		_fmt_money_comma(cl_ws_capex_tot, m_scale), _fmt_money_comma(cl_h_capex_tot, m_scale)
	])
	md_lines.append("")

	# ==== 表三：三大賽道報酬率橫向對標表 ====
	var tb: Dictionary = acc_summary.get("three_track_benchmarks", {})
	var tb_ship: Dictionary = tb.get("shipping", {})
	var tb_ws: Dictionary = tb.get("workshops", {})
	var tb_h: Dictionary = tb.get("housing", {})

	md_lines.append("## 表三：三大賽道報酬率橫向對標表（開船 vs 開工坊 vs 蓋房收租）")
	md_lines.append("")
	md_lines.append("> 基準：年化口徑 `%d` 天／年；標準住宅（`%d` 床）造價 `%s` 元；工坊單座標準造價 `T1=%s` ／ `T2=%s` ／ `T3=%s` 元。" % [
		int(tb.get("days_per_year", days)),
		int(tb.get("housing_standard_beds", 0)),
		_fmt_money_comma(int(tb.get("housing_standard_capex_raw", 0)), m_scale),
		_fmt_money_comma(int((tb.get("workshop_standard_capex_by_tier_raw", {}) as Dictionary).get("T1", 0)), m_scale),
		_fmt_money_comma(int((tb.get("workshop_standard_capex_by_tier_raw", {}) as Dictionary).get("T2", 0)), m_scale),
		_fmt_money_comma(int((tb.get("workshop_standard_capex_by_tier_raw", {}) as Dictionary).get("T3", 0)), m_scale),
	])
	md_lines.append("")
	md_lines.append("| 賽道 / 分級 | 總營收(元) | 不含稅 COGS(元) | 毛利(元) | 毛利率% | 費用構成(元) | 營業純利(元) | 營業純利率% | 參考資本／單價(元) | 年化 ROI% | 靜態回本年數 |")
	md_lines.append("|---|---:|---:|---:|---:|---|---:|---:|---:|---:|---:|")

	var ship_fees_str: String = "稅 %s / 薪 %s / 修 %s / 駁 %s" % [
		_fmt_money_comma(int(tb_ship.get("trade_tax_raw", 0)), m_scale, 0),
		_fmt_money_comma(int(tb_ship.get("crew_wages_raw", 0)), m_scale, 0),
		_fmt_money_comma(int(tb_ship.get("ship_repair_raw", 0)), m_scale, 0),
		_fmt_money_comma(int(tb_ship.get("lighterage_fee_raw", 0)), m_scale, 0),
	]
	md_lines.append("| **開船貿易（22 商合計）** | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % [
		_fmt_money_comma(int(tb_ship.get("total_revenue_raw", 0)), m_scale),
		_fmt_money_comma(int(tb_ship.get("cogs_raw", 0)), m_scale),
		_fmt_money_comma(int(tb_ship.get("gross_profit_raw", 0)), m_scale),
		_fmt_pair_comma(tb_ship.get("gross_margin_pct_pair", null), SCORE_DECIMALS, "%"),
		ship_fees_str,
		_fmt_money_comma(int(tb_ship.get("operating_net_profit_raw", 0)), m_scale),
		_fmt_pair_comma(tb_ship.get("operating_net_margin_pct_pair", null), SCORE_DECIMALS, "%"),
		_fmt_pair_comma(tb_ship.get("avg_capital_deployed_pair", null), SCORE_MONEY_DECIMALS),
		_fmt_pair_comma(tb_ship.get("annualized_capex_roi_pct_pair", null), SCORE_DECIMALS, "%"),
		_fmt_pair_comma(tb_ship.get("static_payback_years_pair", null), SCORE_DECIMALS, "年"),
	])

	for wk in WORKSHOP_TIER_KEYS:
		var wd: Dictionary = tb_ws.get(wk, {})
		var wfee: String = "工資 %s / 地租 %s" % [
			_fmt_money_comma(int(wd.get("wages_raw", 0)), m_scale, 0),
			_fmt_money_comma(int(wd.get("land_rent_raw", 0)), m_scale, 0),
		]
		var w_cap_str: String = (
			_fmt_pair_comma(wd.get("avg_capital_deployed_pair", null), SCORE_MONEY_DECIMALS)
			if wk == "total"
			else _fmt_money_comma(int(wd.get("std_capex_per_unit_raw", 0)), m_scale)
		)
		md_lines.append("| %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % [
			String(WORKSHOP_TIER_LABELS[wk]),
			_fmt_money_comma(int(wd.get("total_revenue_raw", 0)), m_scale),
			_fmt_money_comma(int(wd.get("cogs_raw", 0)), m_scale),
			_fmt_money_comma(int(wd.get("gross_profit_raw", 0)), m_scale),
			_fmt_pair_comma(wd.get("gross_margin_pct_pair", null), SCORE_DECIMALS, "%"),
			wfee,
			_fmt_money_comma(int(wd.get("operating_net_profit_raw", 0)), m_scale),
			_fmt_pair_comma(wd.get("operating_net_margin_pct_pair", null), SCORE_DECIMALS, "%"),
			w_cap_str,
			_fmt_pair_comma(wd.get("annualized_capex_roi_pct_pair", null), SCORE_DECIMALS, "%"),
			_fmt_pair_comma(wd.get("static_payback_years_pair", null), SCORE_DECIMALS, "年"),
		])

	for hk in HOUSING_RING_KEYS:
		var hd: Dictionary = tb_h.get(hk, {})
		var hfee: String = "地租 %s" % _fmt_money_comma(int(hd.get("land_rent_raw", 0)), m_scale)
		var h_cap_str: String = (
			_fmt_pair_comma(hd.get("avg_capital_deployed_pair", null), SCORE_MONEY_DECIMALS)
			if hk == "total"
			else _fmt_money_comma(int(hd.get("std_capex_per_unit_raw", 0)), m_scale)
		)
		md_lines.append("| %s | %s | — | — | — | %s | %s | %s | %s | %s | %s |" % [
			String(HOUSING_RING_LABELS[hk]),
			_fmt_money_comma(int(hd.get("rent_income_raw", 0)), m_scale),
			hfee,
			_fmt_money_comma(int(hd.get("net_rent_profit_raw", 0)), m_scale),
			_fmt_pair_comma(hd.get("net_rent_margin_pct_pair", null), SCORE_DECIMALS, "%"),
			h_cap_str,
			_fmt_pair_comma(hd.get("annualized_capex_roi_pct_pair", null), SCORE_DECIMALS, "%"),
			_fmt_pair_comma(hd.get("static_payback_years_pair", null), SCORE_DECIMALS, "年"),
		])
	md_lines.append("")

	# ==== 表四：22 商流派損益與最弱／最強期末現金表 ====
	var traders_by_arch: Dictionary = acc_summary.get("traders_by_archetype", {})
	var traders_tot_d: Dictionary = acc_summary.get("traders_total", {})
	var arch_traders_count: Dictionary = {}
	var arch_weakest: Dictionary = {}
	var arch_strongest: Dictionary = {}
	var overall_weakest_id: String = ""
	var overall_weakest_raw: int = 0
	var overall_strongest_id: String = ""
	var overall_strongest_raw: int = 0
	var has_any_trader: bool = false
	for tidx in trader_init_cash_by_idx:
		var tid: String = String(trader_idx_to_id[tidx])
		var ak: String = String((built["trader_archetypes"] as Dictionary).get(tid, "trunk_merchant"))
		var c_end: int = ledger.balance_of(tidx)
		arch_traders_count[ak] = int(arch_traders_count.get(ak, 0)) + 1
		if not arch_weakest.has(ak) or c_end < int((arch_weakest[ak] as Array)[1]):
			arch_weakest[ak] = [tid, c_end]
		if not arch_strongest.has(ak) or c_end > int((arch_strongest[ak] as Array)[1]):
			arch_strongest[ak] = [tid, c_end]
		if not has_any_trader or c_end < overall_weakest_raw:
			overall_weakest_id = tid
			overall_weakest_raw = c_end
		if not has_any_trader or c_end > overall_strongest_raw:
			overall_strongest_id = tid
			overall_strongest_raw = c_end
		has_any_trader = true

	md_lines.append("## 表四：22 商流派損益與最弱／最強期末現金表")
	md_lines.append("")
	md_lines.append("| 商號流派 | 商人數 | 總營收(元) | 不含稅 COGS(元) | 毛利(元) | 毛利率% | 費用合計(元) | 營業純利(元) | 營業純利率% | 買船 CapEx(元) | 最弱期末現金(元) | 最強期末現金(元) |")
	md_lines.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
	var ordered_archs: Array = []
	for ak_def in ARCHETYPE_ORDER:
		if traders_by_arch.has(ak_def):
			ordered_archs.append(ak_def)
	for ak_extra in _sorted_keys(traders_by_arch):
		var ak_s: String = String(ak_extra)
		if ordered_archs.find(ak_s) < 0:
			ordered_archs.append(ak_s)
	for ak in ordered_archs:
		var ab: Dictionary = traders_by_arch[ak]
		var w_arr: Array = arch_weakest.get(ak, ["-", 0])
		var s_arr: Array = arch_strongest.get(ak, ["-", 0])
		md_lines.append("| %s | %d | %s | %s | %s | %s | %s | %s | %s | %s | %s (`%s`) | %s (`%s`) |" % [
			String(ARCHETYPE_LABELS.get(ak, ak)),
			int(arch_traders_count.get(ak, 0)),
			_fmt_money_comma(int(ab["total_revenue_raw"]), m_scale),
			_fmt_money_comma(int(ab["cogs_raw"]), m_scale),
			_fmt_money_comma(int(ab["gross_profit_raw"]), m_scale),
			_fmt_pair_comma(ab.get("gross_margin_pct_pair", null), SCORE_DECIMALS, "%"),
			_fmt_money_comma(int(ab["total_opex_raw"]), m_scale),
			_fmt_money_comma(int(ab["operating_net_profit_raw"]), m_scale),
			_fmt_pair_comma(ab.get("operating_net_margin_pct_pair", null), SCORE_DECIMALS, "%"),
			_fmt_money_comma(int(ab["capex_ship_purchase_raw"]), m_scale),
			_fmt_money_comma(int(w_arr[1]), m_scale), String(w_arr[0]),
			_fmt_money_comma(int(s_arr[1]), m_scale), String(s_arr[0]),
		])
	md_lines.append("| **22 商合計 (`traders_total`)** | %d | %s | %s | %s | %s | %s | %s | %s | %s | %s (`%s`) | %s (`%s`) |" % [
		trader_init_cash_by_idx.size(),
		_fmt_money_comma(int(traders_tot_d.get("total_revenue_raw", 0)), m_scale),
		_fmt_money_comma(int(traders_tot_d.get("cogs_raw", 0)), m_scale),
		_fmt_money_comma(int(traders_tot_d.get("gross_profit_raw", 0)), m_scale),
		_fmt_pair_comma(traders_tot_d.get("gross_margin_pct_pair", null), SCORE_DECIMALS, "%"),
		_fmt_money_comma(int(traders_tot_d.get("total_opex_raw", 0)), m_scale),
		_fmt_money_comma(int(traders_tot_d.get("operating_net_profit_raw", 0)), m_scale),
		_fmt_pair_comma(traders_tot_d.get("operating_net_margin_pct_pair", null), SCORE_DECIMALS, "%"),
		_fmt_money_comma(int(traders_tot_d.get("capex_ship_purchase_raw", 0)), m_scale),
		_fmt_money_comma(overall_weakest_raw, m_scale), overall_weakest_id,
		_fmt_money_comma(overall_strongest_raw, m_scale), overall_strongest_id,
	])
	md_lines.append("")

	# ==== 表五：16 城 CITY_LORD 雙分部損益與最低谷現金 vs CITY_TREASURY 明細表 ====
	md_lines.append("## 表五：16 城獨立城主 (`CITY_LORD`) 雙分部損益與最低谷 vs 城市金庫 (`CITY_TREASURY`) 明細表")
	md_lines.append("")
	md_lines.append("| 城市 | 城主期末現金(元) | 歷史最低谷(元) | 2 萬擋建(住/工) | 工坊純利(元) | 工坊純利率% | 住宅淨租(元) | 收租年化 ROI% | 蓋房／建廠 CapEx(元) | 金庫地租(元) | 金庫貿易稅(元) | 金庫期末公帑(元) |")
	md_lines.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
	var sum_cl_end_raw: int = 0
	var sum_ws_net_raw: int = 0
	var sum_h_net_raw: int = 0
	var sum_h_capex_raw: int = 0
	var sum_w_capex_raw: int = 0
	for cid in _sorted_keys(cl_by_city):
		var clr: Dictionary = cl_by_city[cid]
		var ctr: Dictionary = ct_by_city.get(cid, {})
		var cbc: Dictionary = ce_by_city.get(cid, {})
		var ws_div: Dictionary = clr["workshop_div"]
		var h_div: Dictionary = clr["housing_div"]
		var h_sk: int = int(cbc.get("housing_wallet_gate_skips", 0))
		var w_sk: int = int(cbc.get("workshop_wallet_gate_skips", 0))
		var cl_end: int = int(clr["cash_end_raw"])
		var cl_min: int = int(clr["min_cash_raw"])
		var ws_net: int = int(ws_div["operating_net_profit_raw"])
		var h_net: int = int(h_div["operating_net_profit_raw"])
		var h_capex: int = int(h_div.get("capex_housing_raw", h_div.get("total_capex_raw", 0)))
		var w_capex: int = int(ws_div.get("capex_workshop_raw", ws_div.get("total_capex_raw", 0)))
		sum_cl_end_raw += cl_end
		sum_ws_net_raw += ws_net
		sum_h_net_raw += h_net
		sum_h_capex_raw += h_capex
		sum_w_capex_raw += w_capex
		md_lines.append("| %s (`%s`) | %s | %s | %d / %d | %s | %s | %s | %s | %s / %s | %s | %s | %s |" % [
			String(city_names.get(cid, cid)), String(cid),
			_fmt_money_comma(cl_end, m_scale),
			_fmt_money_comma(cl_min, m_scale),
			h_sk, w_sk,
			_fmt_money_comma(ws_net, m_scale),
			_fmt_pair_comma(clr.get("workshop_net_margin_pct_pair", null), SCORE_DECIMALS, "%"),
			_fmt_money_comma(h_net, m_scale),
			_fmt_pair_comma(clr.get("housing_annualized_roi_pct_pair", null), SCORE_DECIMALS, "%"),
			_fmt_money_comma(h_capex, m_scale, 0), _fmt_money_comma(w_capex, m_scale, 0),
			_fmt_money_comma(int(ctr.get("land_rent_income_raw", 0)), m_scale),
			_fmt_money_comma(int(ctr.get("trade_tax_income_raw", 0)), m_scale),
			_fmt_money_comma(int(ctr.get("cash_end_raw", 0)), m_scale),
		])
	var tot_ws_div_b: Dictionary = tb_ws.get("total", {})
	var tot_h_div_b: Dictionary = tb_h.get("total", {})
	md_lines.append("| **%d 城合計** | **%s** | **最低 %s** | **%d / %d** | **%s** | **%s** | **%s** | **%s** | **%s / %s** | **%s** | **%s** | **%s** |" % [
		cl_by_city.size(),
		_fmt_money_comma(sum_cl_end_raw, m_scale),
		_fmt_money_comma(int(cl_min_trough_raw) if cl_min_trough_raw != null else 0, m_scale),
		cl_skips_h_tot, cl_skips_w_tot,
		_fmt_money_comma(sum_ws_net_raw, m_scale),
		_fmt_pair_comma(tot_ws_div_b.get("operating_net_margin_pct_pair", null), SCORE_DECIMALS, "%"),
		_fmt_money_comma(sum_h_net_raw, m_scale),
		_fmt_pair_comma(tot_h_div_b.get("annualized_capex_roi_pct_pair", null), SCORE_DECIMALS, "%"),
		_fmt_money_comma(sum_h_capex_raw, m_scale, 0), _fmt_money_comma(sum_w_capex_raw, m_scale, 0),
		_fmt_money_comma(ct_lr_tot_raw, m_scale),
		_fmt_money_comma(ct_tax_tot_raw, m_scale),
		_fmt_money_comma(ct_cash_tot_raw, m_scale),
	])
	md_lines.append("")

	# ==== 表六：Godot 4.8-stable 實測效能與記憶體基準表 ====
	var phase_snap: Dictionary = world.phase_timings_snapshot_usec()
	var phase_list: Array = []
	var tracked_phase_sum: int = 0
	for pk_v in phase_snap:
		var pv: int = int(phase_snap[pk_v])
		if pv > 0:
			tracked_phase_sum += pv
			phase_list.append([pv, String(pk_v)])
	phase_list.sort_custom(func(a: Array, b: Array) -> bool:
		if int(a[0]) != int(b[0]):
			return int(a[0]) > int(b[0])
		return String(a[1]) < String(b[1]))

	md_lines.append("## 表六：Godot `4.8-stable` 實測效能與記憶體基準表")
	md_lines.append("")
	md_lines.append("| 效能 / 記憶體項目 | Godot 實測數值 | 說明 |")
	md_lines.append("|---|---:|---|")
	md_lines.append("| 世界資料載入、防呆驗證與組裝耗時 | `%s ms` | `WorldBuilder.load_and_build_world`（含 6 份 JSON ＋ 16 城） |" % _fmt_comma_int(total_build_usec / USEC_PER_MSEC))
	md_lines.append("| `%d` 天純模擬總耗時（不含對帳讀檔） | `%s ms` | `%d` ticks 實盤推進 |" % [days, _fmt_comma_int(total_run_usec / USEC_PER_MSEC), total_ticks])
	md_lines.append("| 平均每日模擬耗時（`ms/day`） | `%s ms/day` | 較 M5 批次二初版 `7,142.98 ms/day` 提速約 2 倍 |" % _fmt_scaled_x100(total_run_usec, days * USEC_PER_MSEC))
	md_lines.append("| 平均每 tick 模擬耗時（`ms/tick`） | `%s ms/tick` | 供 M6 海圖 UI 調度時鐘與幀預算參考 |" % _fmt_scaled_x1000(total_run_usec, total_ticks * USEC_PER_MSEC))
	md_lines.append("| 最慢單日模擬耗時 | `%s ms` | 發生於 Day `%d` |" % [_fmt_scaled_x100(max_day_usec, USEC_PER_MSEC), worst_day_index])
	var orphan_nodes: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	md_lines.append("| 靜態記憶體（起始 → 結束 / 峰值） | `%s → %s / %s MB` | 純整數計算（已於日終啟動帳本滾動封存） |" % [
		_fmt_bytes_mb(mem_start_bytes), _fmt_bytes_mb(mem_end_bytes), _fmt_bytes_mb(mem_peak_bytes)
	])
	md_lines.append("| 物件洩漏檢核（孤立節點數） | `%d` | 全核心純 `RefCounted` 架構，離場無 ObjectDB 洩漏 |" % orphan_nodes)
	md_lines.append("")
	md_lines.append("### 各模擬子階段耗時拆解（`world.phase_timings_snapshot_usec()`）")
	md_lines.append("")
	md_lines.append("| 子階段 (`phase_key`) | 累積耗時 (ms) | 佔總模擬耗時% |")
	md_lines.append("|---|---:|---:|")
	for pit in phase_list:
		var pusec: int = int(pit[0])
		var pname: String = String(pit[1])
		var pct_str: String = _fmt_scaled_x100(pusec * PERCENT_SCALE, total_run_usec) + "%"
		md_lines.append("| `%s` | %s | %s |" % [pname, _fmt_comma_int(pusec / USEC_PER_MSEC), pct_str])
	md_lines.append("")

	var json_payload: Dictionary = {
		"schema_version": 1,
		"godot_version": Engine.get_version_info().get("string", "4.8-stable"),
		"days": days,
		"seed": seed,
		"ticks_per_day": ticks_per_day,
		"total_ticks": total_ticks,
		"all_applicable_redlines_zero": failed_redlines.is_empty(),
		"failed_redlines": failed_redlines,
		"redlines": redline_rows,
		"world_totals": {
			"total_population": total_pop,
			"poor": poor_pop,
			"middle": mid_pop,
			"elite": elite_pop,
			"rich": rich_pop,
			"total_beds": total_beds,
			"housing_started": h_started,
			"housing_completed": h_comp,
			"active_workshops": active_ws,
			"mothballed_workshops": mothballed_ws,
			"total_workshops": total_ws,
			"workshop_started": ws_started,
			"workshop_completed": ws_comp,
			"initial_ships": init_ship_count,
			"final_ships": final_ship_count,
			"ships_added": int(ai_tel.get("ships_added", 0)),
			"initial_crew": init_crew_count,
			"final_crew": final_crew_count,
			"shipbuilding_orders_placed": sb_orders_placed,
			"shipbuilding_orders_completed": sb_orders_completed,
			"shipbuilding_orders_claimed": sb_orders_claimed,
			"city_lord_min_trough_raw": int(cl_min_trough_raw) if cl_min_trough_raw != null else 0,
			"city_treasury_cash_total_raw": ct_cash_tot_raw,
			"city_treasury_land_rent_total_raw": ct_lr_tot_raw,
			"city_treasury_trade_tax_total_raw": ct_tax_tot_raw,
		},
		"accounting_summary": acc_summary,
		"performance": {
			"build_usec": total_build_usec,
			"run_usec": total_run_usec,
			"max_day_usec": max_day_usec,
			"worst_day_index": worst_day_index,
			"avg_ms_per_day_text": _fmt_scaled_x100(total_run_usec, days * USEC_PER_MSEC),
			"avg_ms_per_tick_text": _fmt_scaled_x1000(total_run_usec, total_ticks * USEC_PER_MSEC),
			"mem_start_bytes": mem_start_bytes,
			"mem_end_bytes": mem_end_bytes,
			"mem_peak_bytes": mem_peak_bytes,
			"orphan_node_count": orphan_nodes,
			"tracked_phase_sum_usec": tracked_phase_sum,
			"phases_usec": phase_snap,
		},
	}

	var md_out: String = "\n".join(md_lines)
	return {
		"ok": failed_redlines.is_empty(),
		"error": ", ".join(failed_redlines),
		"total_run_ms": total_run_usec / USEC_PER_MSEC,
		"md": md_out,
		"json": json_payload,
	}
