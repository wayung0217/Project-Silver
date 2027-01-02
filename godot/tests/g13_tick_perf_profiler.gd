extends SceneTree
## G13 每小時 Tick／過日日結／介面重繪／第 30 日自動存檔 效能耗時基準體檢器（Headless）。
## 固定種子連續推進 35 個遊戲日（840 ticks），輸出 avg / p95 / max 毫秒明細。

const GameSession = preload("res://ui/services/game_session.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const WorldMapScreen = preload("res://ui/world_map/world_map_screen.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SAVE_DIR: String = "user://saves_g13_perf_profiler"
const PERF_SEED: int = 1313
const SIM_DAYS: int = 35
const TICKS_PER_DAY: int = 24
const AUTOSAVE_DAY: int = 30
const WEEKLY_EXPANSION_MOD: int = 7


func _init() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


func _stats_ms(samples_us: Array) -> Dictionary:
	if samples_us.is_empty():
		return {"count": 0, "avg": 0.0, "p95": 0.0, "max": 0.0}
	var sorted: Array = samples_us.duplicate()
	sorted.sort()
	var sum_us: int = 0
	for v in sorted:
		sum_us += int(v)
	var n: int = sorted.size()
	var p95_idx: int = clampi(int(ceil(float(n) * 0.95)) - 1, 0, n - 1)
	return {
		"count": n,
		"avg": float(sum_us) / float(n) / 1000.0,
		"p95": float(int(sorted[p95_idx])) / 1000.0,
		"max": float(int(sorted[n - 1])) / 1000.0,
	}


func _print_row(label: String, samples_us: Array) -> void:
	var st: Dictionary = _stats_ms(samples_us)
	print("  %-42s | n=%3d | avg=%7.3f ms | p95=%7.3f ms | max=%7.3f ms" % [
		label, int(st["count"]), float(st["avg"]), float(st["p95"]), float(st["max"])
	])


func _run() -> void:
	UiRegistry.set_save_dir_override(TEST_SAVE_DIR)
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()

	var session := GameSession.new()
	var start_res: Dictionary = session.start_new_game(PERF_SEED, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "50000",
		"player_display_name": "效能測商",
	})
	if not bool(start_res.get("ok", false)):
		push_error("[G13-PERF] start_new_game failed: %s" % String(start_res.get("error", "")))
		quit(1)
		return
	session.set_sim_speed(0)
	UiRegistry.set_session(session)

	var screen: WorldMapScreen = (ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene).instantiate() as WorldMapScreen
	root.add_child(screen)
	await process_frame

	# 開啟港口浮窗以便一併量測 port_info_popup.refresh()
	screen.open_port_info_popup("hongkong")
	await process_frame

	var top_bar: Control = screen.get_top_bar()
	var sidebar: Control = screen.get_fleet_sidebar()
	var map_canvas: Node2D = screen.get_map_canvas()
	var port_popup: Control = screen.get_port_info_popup()
	var notice_feed: Control = screen.get_node_or_null("NoticeFeed") as Control
	if notice_feed == null:
		for ch in screen.get_children():
			if ch.has_method("refresh") and ch.get_script() != null and String(ch.get_script().resource_path).ends_with("notification_feed.gd"):
				notice_feed = ch as Control
				break

	var us_core_hour: Array = []
	var us_core_day_end: Array = []
	var us_core_weekly_day_end: Array = []

	var us_on_day_total: Array = []
	var us_day_tiers: Array = []
	var us_day_ring: Array = []
	var us_day_price_snap: Array = []
	var us_day_archive: Array = []

	var us_ui_total: Array = []
	var us_ui_topbar: Array = []
	var us_ui_sidebar: Array = []
	var us_ui_map_refresh: Array = []
	var us_ui_map_preview: Array = []
	var us_ui_popup: Array = []
	var us_ui_notice: Array = []

	var us_save_serialize: int = 0
	var us_save_disk_io: int = 0
	var us_save_trigger_main: int = 0
	var us_save_wait_bg: int = 0
	var save_bytes: int = 0

	var total_ticks: int = SIM_DAYS * TICKS_PER_DAY
	var world: Object = session.world()
	var ledger: Object = session.get("_ledger") as Object
	var retain_days: int = int((session.get("_defaults") as Dictionary).get("ledger_retain_days", 30))
	var wc_g13: Variant = world.get("_world_ctx")
	if wc_g13 is Dictionary:
		var sr_g13: Variant = (wc_g13 as Dictionary).get("save_retention", null)
		if sr_g13 is Dictionary and (sr_g13 as Dictionary).has("ledger_retain_days"):
			retain_days = int((sr_g13 as Dictionary)["ledger_retain_days"])
	if retain_days == 30 and session.get("_bundle") is Dictionary:
		var sr_b: Variant = ((session.get("_bundle") as Dictionary).get("rules", {}) as Dictionary).get("save_retention", null)
		if sr_b is Dictionary and (sr_b as Dictionary).has("ledger_retain_days"):
			retain_days = int((sr_b as Dictionary)["ledger_retain_days"])

	for step_i in range(total_ticks):
		var t0: int = Time.get_ticks_usec()
		var res: Dictionary = world.call("advance_tick") as Dictionary
		var t1: int = Time.get_ticks_usec()
		if not bool(res.get("ok", false)):
			push_error("[G13-PERF] advance_tick failed at step %d: %s" % [step_i, String(res.get("error", ""))])
			quit(1)
			return
		var day_done: bool = res.get("daily_settlement", null) != null
		var completed_day: int = int(world.call("current_day"))
		var dt_core: int = t1 - t0
		if day_done:
			us_core_day_end.append(dt_core)
			if completed_day > 0 and (completed_day % WEEKLY_EXPANSION_MOD) == 0:
				us_core_weekly_day_end.append(dt_core)
		else:
			us_core_hour.append(dt_core)

		session.call("_refresh_visited_ports")
		if day_done:
			var d0: int = Time.get_ticks_usec()
			session.call("_refresh_port_tiers")
			var d1: int = Time.get_ticks_usec()
			session.call("_record_merchant_ring_and_port_pops")
			var d2: int = Time.get_ticks_usec()
			session.call("record_daily_price_snapshot")
			var d3: int = Time.get_ticks_usec()
			if completed_day > retain_days and ledger != null:
				var prune_up_to: int = completed_day - retain_days
				var cur_seq: int = int(ledger.call("total_entry_count"))
				ledger.call("archive_entries", cur_seq, prune_up_to)
			var d4: int = Time.get_ticks_usec()
			us_day_tiers.append(d1 - d0)
			us_day_ring.append(d2 - d1)
			us_day_price_snap.append(d3 - d2)
			us_day_archive.append(d4 - d3)
			us_on_day_total.append(d4 - d0)

		session.call("_poll_notices")

		# UI 單項拆解量測（普通小時與過日全量記錄）
		var u_tb0: int = Time.get_ticks_usec()
		if top_bar != null:
			top_bar.call("refresh", session)
		var u_tb1: int = Time.get_ticks_usec()
		if sidebar != null:
			sidebar.call("refresh")
		var u_sb1: int = Time.get_ticks_usec()
		if map_canvas != null:
			map_canvas.call("refresh_fleets")
		var u_mc1: int = Time.get_ticks_usec()
		screen.call("_sync_map_auto_route_preview", "")
		var u_mp1: int = Time.get_ticks_usec()
		if port_popup != null and port_popup.visible:
			port_popup.call("refresh")
		var u_pp1: int = Time.get_ticks_usec()
		if notice_feed != null:
			notice_feed.call("refresh")
		var u_nf1: int = Time.get_ticks_usec()

		us_ui_topbar.append(u_tb1 - u_tb0)
		us_ui_sidebar.append(u_sb1 - u_tb1)
		us_ui_map_refresh.append(u_mc1 - u_sb1)
		us_ui_map_preview.append(u_mp1 - u_mc1)
		us_ui_popup.append(u_pp1 - u_mp1)
		us_ui_notice.append(u_nf1 - u_pp1)

		var u_all0: int = Time.get_ticks_usec()
		screen.refresh_ui()
		var u_all1: int = Time.get_ticks_usec()
		us_ui_total.append(u_all1 - u_all0)

		# 第 30 日自動存檔量測：拆解「序列化」vs「磁碟寫入」vs「主執行緒呼叫 trigger_autosave_now()」
		if day_done and completed_day == AUTOSAVE_DAY:
			var view_st: Dictionary = screen.capture_ui_view_state()
			var s0: int = Time.get_ticks_usec()
			var exp_res: Dictionary = session.export_session_save_dict("效能測存檔", view_st, 1766400000, "autosave", "")
			var sav_text: String = String(exp_res.get("json_text", ""))
			var sd: Dictionary = exp_res.get("save_dict", {}) as Dictionary
			var hdr: Dictionary = sd.get("header", {}) as Dictionary
			var meta_js: Dictionary = StrictJson.stringify({
				"slot_id": "auto_1",
				"save_schema_version": int(hdr.get("save_schema_version", WorldSave.SAVE_SCHEMA_VERSION)),
				"day_index": int(hdr.get("day_index", completed_day)),
				"tick_index": int(hdr.get("tick_index", 0)),
			})
			var s1: int = Time.get_ticks_usec()
			us_save_serialize = s1 - s0
			save_bytes = sav_text.to_utf8_buffer().size()

			var io0: int = Time.get_ticks_usec()
			var bench_sav: String = TEST_SAVE_DIR.path_join("_bench.sav.json")
			var bench_meta: String = TEST_SAVE_DIR.path_join("_bench.meta.json")
			save_mgr.call("_write_text_atomic", bench_sav, sav_text)
			save_mgr.call("_write_text_atomic", bench_meta, String(meta_js.get("text", "{}")))
			var io1: int = Time.get_ticks_usec()
			us_save_disk_io = io1 - io0

			var tr0: int = Time.get_ticks_usec()
			var ar: Dictionary = screen.trigger_autosave_now(1766400001)
			var tr1: int = Time.get_ticks_usec()
			us_save_trigger_main = tr1 - tr0
			var w0: int = Time.get_ticks_usec()
			if save_mgr.has_method("wait_for_pending_autosave"):
				save_mgr.call("wait_for_pending_autosave")
			var w1: int = Time.get_ticks_usec()
			us_save_wait_bg = w1 - w0
			if not bool(ar.get("ok", false)):
				push_error("[G13-PERF] trigger_autosave_now failed: %s" % String(ar.get("error", "")))

	print("========================================================================================")
	print("[G13 PERF PROFILER] seed=%d, days=%d (%d ticks), save_size=%d bytes" % [PERF_SEED, SIM_DAYS, total_ticks, save_bytes])
	print("----------------------------------------------------------------------------------------")
	print("[1] 核心模擬 world.advance_tick()")
	_print_row("Ordinary Hour Tick (1..23)", us_core_hour)
	_print_row("Day-End Tick 24 (all 35 days)", us_core_day_end)
	_print_row("Weekly Expansion Tick 24 (day % 7 == 0)", us_core_weekly_day_end)
	print("----------------------------------------------------------------------------------------")
	print("[2] 會話過日 GameSession._on_day_finished()")
	_print_row("_on_day_finished() TOTAL", us_on_day_total)
	_print_row("  _refresh_port_tiers()", us_day_tiers)
	_print_row("  _record_merchant_ring_and_port_pops()", us_day_ring)
	_print_row("  record_daily_price_snapshot()", us_day_price_snap)
	_print_row("  ledger.archive_entries()", us_day_archive)
	print("----------------------------------------------------------------------------------------")
	print("[3] 介面重繪 world_map_screen.refresh_ui()")
	_print_row("refresh_ui() TOTAL", us_ui_total)
	_print_row("  top_bar.refresh()", us_ui_topbar)
	_print_row("  fleet_sidebar.refresh()", us_ui_sidebar)
	_print_row("  sea_map_canvas.refresh_fleets()", us_ui_map_refresh)
	_print_row("  _sync_map_auto_route_preview()", us_ui_map_preview)
	_print_row("  port_info_popup.refresh()", us_ui_popup)
	_print_row("  notice_feed.refresh()", us_ui_notice)
	print("----------------------------------------------------------------------------------------")
	print("[4] 第 30 日自動存檔 trigger_autosave_now()")
	print("  %-42s | %7.3f ms" % ["JSON serialization (export+meta)", float(us_save_serialize) / 1000.0])
	print("  %-42s | %7.3f ms" % ["Atomic disk write I/O (bench)", float(us_save_disk_io) / 1000.0])
	print("  %-42s | %7.3f ms" % ["trigger_autosave_now() main thread block", float(us_save_trigger_main) / 1000.0])
	print("  %-42s | %7.3f ms" % ["wait_for_pending_autosave() bg wait", float(us_save_wait_bg) / 1000.0])
	print("========================================================================================")

	save_mgr.clear_all_saves_for_test()
	screen.queue_free()
	await process_frame
	quit(0)
