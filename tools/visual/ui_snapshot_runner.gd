extends SceneTree
## 《白銀世紀》（Project-Silver）真渲染截圖與節點座標樹匯出工具（工具 B）。
##
## 用途：在 xvfb-run + OpenGL3 環境下掛載真實主選單與世界地圖場景，透過公開
## UI / GameSession 介面切換各視窗、分頁、解析度與資料狀態，等待多幀排版與
## RenderingServer.frame_post_draw 後輸出 <scene>_<res>_<state>.png 與同名節點樹 .json，
## 並執行防黑屏與解析度一致性校驗。
##
## 執行範例：
##   tools/visual/run_snapshots.sh --res=1920x1080 --states=normal --scenes=all --out-dir=artifacts/ui_snapshots
##   或直接呼叫 Godot：
##   xvfb-run -a -s "-screen 0 2560x1440x24" ~/godot-bin/Godot_v4.8-stable_linux.x86_64 \
##     --rendering-driver opengl3 --windowed --resolution 1920x1080 --path godot \
##     --script ../tools/visual/ui_snapshot_runner.gd -- --res=1920x1080 --states=normal --scenes=all

const UiRegistry = preload("res://ui/services/ui_registry.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const NavalCombat = preload("res://core/world/naval_combat.gd")
const Warehouse = preload("res://core/economy/warehouse.gd")

const MAIN_MENU_SCN_PATH: String = "res://ui/main_menu/main_menu.tscn"
const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const UI_MOTION_PATH: String = "res://ui/services/ui_motion.gd"
const WIDGET_GALLERY_SCRIPT_PATH: String = "../tools/visual/widget_gallery_scene.gd"
const SNAPSHOT_SAVE_DIR: String = "user://snapshot_saves_g8c_tmp"

const DEFAULT_OUT_DIR: String = "artifacts/ui_snapshots"
const DEFAULT_RES_LIST: String = "1920x1080"
const DEFAULT_STATES_LIST: String = "normal"
const DEFAULT_SCENES_LIST: String = "all"

const ALL_SCENES: Array[String] = [
	"main_menu",
	"new_game_setup",
	"new_game_setup_firm",
	"world_map_hud",
	"steward_drawer",
	"city_interior",
	"fleet_sidebar",
	"market_trade",
	"shipyard",
	"shipyard_repair",
	"shipyard_projects",
	"warehouse",
	"warehouse_keeper",
	"warehouse_overview",
	"player_housing",
	"player_workshop",
	"auto_route",
	"auto_route_schedule",
	"auto_route_logistics",
	"accounting",
	"accounting_details",
	"accounting_private_intel",
	"accounting_merchants",
	"accounting_gazette",
	"city_info",
	"yamen_treasury",
	"broker_guild",
	"broker_guild_prices",
	"broker_guild_circles",
	"trade_circle_permit",
	"system_menu",
	"save_load",
	"naval_combat",
	"tavern",
	"battle_report",
	"widget_gallery",
]

const NON_HOME_FALLBACK_PORT: String = "yazhou"
const SETTLE_FRAMES: int = 5
## Stage 2 截圖播種（視覺用資料，非遊戲數值）：普通態海寇艘數、壓力態海寇艘數與我方艦艇數、壓力態撤離待命艘數、播種用海寇名與海域、戰報結算最大 Tick。
const S2_PIRATE_SHIPS_NORMAL: int = 1
const S2_PIRATE_SHIPS_STRESS: int = 4
const S2_PLAYER_SHIPS_STRESS: int = 4
const S2_ESCAPED_STRESS: int = 1
const S2_PIRATE_BAND_ID: String = "snapshot_band"
const S2_PIRATE_NAME: String = "南澳海寇"
const S2_LOCATION_LABEL: String = "南澳外海"
const S2_BUCKET_ID: int = 1
const S2_CIRCLE_GOV_ID: String = "circle_ming"
const S2_REPORT_MAX_TICKS: int = 400
const S2_NOTICE_COUNT_NORMAL: int = 1
const S2_NOTICE_COUNT_STRESS: int = 3
const MIN_STDDEV_THRESHOLD: float = 1.0
const MIN_MEAN_LUMA_THRESHOLD: float = 1.0
const SAMPLE_STRIDE: int = 8

var _started: bool = false
var _res_list: Array[Vector2i] = []
var _states_list: Array[String] = []
var _scenes_list: Array[String] = []
var _out_dir_abs: String = ""
var _failures: PackedStringArray = PackedStringArray()
var _captured_count: int = 0

var _main_menu_node: Control = null
var _world_screen_node: Control = null
var _gallery_node: Control = null
var _current_session: GameSession = null
var _current_state_tag: String = ""


func _initialize() -> void:
	_parse_args()
	_enable_ui_motion_instant_if_present()


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	call_deferred("_run_all")
	return false


func _parse_args() -> void:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	var res_arg: String = DEFAULT_RES_LIST
	var states_arg: String = DEFAULT_STATES_LIST
	var scenes_arg: String = DEFAULT_SCENES_LIST
	var out_arg: String = DEFAULT_OUT_DIR

	for raw in args:
		if raw.begins_with("--res="):
			res_arg = raw.substr(6)
		elif raw.begins_with("--states="):
			states_arg = raw.substr(9)
		elif raw.begins_with("--scenes="):
			scenes_arg = raw.substr(9)
		elif raw.begins_with("--out-dir="):
			out_arg = raw.substr(10)

	for item in res_arg.split(",", false):
		var parts: PackedStringArray = item.strip_edges().to_lower().split("x", false)
		if parts.size() == 2:
			var w: int = int(parts[0])
			var h: int = int(parts[1])
			if w >= 640 and h >= 480:
				_res_list.append(Vector2i(w, h))
	if _res_list.is_empty():
		_res_list.append(Vector2i(1920, 1080))

	for st in states_arg.split(",", false):
		var s: String = st.strip_edges().to_lower()
		if s == "empty" or s == "normal" or s == "stress":
			_states_list.append(s)
	if _states_list.is_empty():
		_states_list.append("normal")

	if scenes_arg.strip_edges().to_lower() == "all":
		for sc in ALL_SCENES:
			_scenes_list.append(sc)
	else:
		for sc_raw in scenes_arg.split(",", false):
			var sc_name: String = sc_raw.strip_edges()
			if not sc_name.is_empty():
				_scenes_list.append(sc_name)

	var repo_root: String = ProjectSettings.globalize_path("res://").path_join("..").simplify_path()
	if out_arg.is_absolute_path():
		_out_dir_abs = out_arg
	else:
		_out_dir_abs = repo_root.path_join(out_arg).simplify_path()
	DirAccess.make_dir_recursive_absolute(_out_dir_abs)


func _enable_ui_motion_instant_if_present() -> void:
	# 相容尚未建立 ui_motion.gd 的基準版本（0e18514），未來建立後自動開啟 instant_mode。
	if ResourceLoader.exists(UI_MOTION_PATH):
		var motion_script: GDScript = load(UI_MOTION_PATH)
		if motion_script != null:
			motion_script.set("instant_mode", true)
			print("[SNAPSHOT] UIMotion.instant_mode = true")


func _run_all() -> void:
	print("[SNAPSHOT] OutDir=%s Res=%d States=%s Scenes=%d" % [
		_out_dir_abs,
		_res_list.size(),
		",".join(_states_list),
		_scenes_list.size(),
	])

	UiRegistry.set_save_dir_override(SNAPSHOT_SAVE_DIR)
	UiRegistry.get_save_manager().clear_all_saves_for_test()

	for res in _res_list:
		await _apply_resolution(res)
		for st in _states_list:
			_teardown_hosts()
			UiRegistry.get_save_manager().clear_all_saves_for_test()
			_current_state_tag = st
			for sc in _scenes_list:
				var ok: bool = await _prepare_and_capture(sc, res, st)
				if not ok:
					_failures.append("scene_failed:%s_%dx%d_%s" % [sc, res.x, res.y, st])

	_teardown_hosts()
	UiRegistry.get_save_manager().clear_all_saves_for_test()
	UiRegistry.set_save_dir_override("")
	UiRegistry.set_session(null)
	await _wait_frames(2)

	print("[SNAPSHOT] DONE captured=%d failures=%d" % [_captured_count, _failures.size()])
	if not _failures.is_empty():
		for f in _failures:
			push_error("[SNAPSHOT FAIL] " + f)
		quit(1)
		return
	quit(0)


func _apply_resolution(res: Vector2i) -> void:
	DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
	DisplayServer.window_set_size(res)
	root.size = res
	root.content_scale_size = Vector2i(1920, 1080)
	await _wait_frames(SETTLE_FRAMES)


func _wait_frames(count: int) -> void:
	for _i in range(count):
		await process_frame


func _teardown_hosts() -> void:
	if _main_menu_node != null and is_instance_valid(_main_menu_node):
		if _main_menu_node.get_parent() != null:
			_main_menu_node.get_parent().remove_child(_main_menu_node)
		_main_menu_node.free()
	_main_menu_node = null

	if _world_screen_node != null and is_instance_valid(_world_screen_node):
		if _world_screen_node.get_parent() != null:
			_world_screen_node.get_parent().remove_child(_world_screen_node)
		_world_screen_node.free()
	_world_screen_node = null

	if _gallery_node != null and is_instance_valid(_gallery_node):
		if _gallery_node.get_parent() != null:
			_gallery_node.get_parent().remove_child(_gallery_node)
		_gallery_node.free()
	_gallery_node = null
	_current_session = null


func _set_host_visible(node: Node, vis: bool) -> void:
	if node == null or not is_instance_valid(node):
		return
	if node is CanvasItem:
		(node as CanvasItem).visible = vis
	elif node is CanvasLayer:
		(node as CanvasLayer).visible = vis
	for ch in node.get_children():
		if ch is CanvasLayer:
			(ch as CanvasLayer).visible = vis
		elif ch is Camera2D:
			var cam: Camera2D = ch as Camera2D
			cam.enabled = vis
			if vis:
				cam.make_current()
		_set_host_visible_layers_only(ch, vis)


func _set_host_visible_layers_only(node: Node, vis: bool) -> void:
	for ch in node.get_children():
		if ch is CanvasLayer:
			(ch as CanvasLayer).visible = vis
		elif ch is Camera2D:
			var cam: Camera2D = ch as Camera2D
			cam.enabled = vis
			if vis:
				cam.make_current()
		_set_host_visible_layers_only(ch, vis)


func _ensure_main_menu() -> Control:
	_set_host_visible(_world_screen_node, false)
	_set_host_visible(_gallery_node, false)
	root.canvas_transform = Transform2D.IDENTITY
	if _main_menu_node == null or not is_instance_valid(_main_menu_node):
		var packed: PackedScene = load(MAIN_MENU_SCN_PATH)
		_main_menu_node = packed.instantiate()
		root.add_child(_main_menu_node)
	_set_host_visible(_main_menu_node, true)
	return _main_menu_node


func _ensure_world_screen(state_tag: String) -> Control:
	_set_host_visible(_main_menu_node, false)
	_set_host_visible(_gallery_node, false)
	if _world_screen_node != null and is_instance_valid(_world_screen_node):
		_set_host_visible(_world_screen_node, true)
		return _world_screen_node

	var sess := GameSession.new()
	var s_res: Dictionary
	if state_tag == "stress":
		s_res = sess.start_new_game(42, {
			"firm_name": "廣東十三行萬利通海運大商號",
			"starting_silver": "2000000",
		})
	else:
		s_res = sess.start_new_game()
	if not bool(s_res.get("ok", false)):
		_failures.append("session_start_failed:" + str(s_res))
		return null

	_seed_session_for_state(sess, state_tag)
	# 截圖期間鎖定模擬時鐘為暫停，避免 llvmpipe 逐張編碼耗時導致背景 tick 突發未讀通知壓蓋畫面
	sess.set_sim_speed(0)
	UiRegistry.set_session(sess)
	_current_session = sess

	var packed: PackedScene = load(WORLD_MAP_SCN_PATH)
	_world_screen_node = packed.instantiate()
	root.add_child(_world_screen_node)
	await _wait_frames(SETTLE_FRAMES)
	return _world_screen_node


func _seed_session_for_state(sess: GameSession, state_tag: String) -> void:
	if state_tag == "empty":
		return
	var home_port: String = sess.player_home_port_id()
	var fleets: Array = sess.all_player_fleets()
	var fl: Variant = fleets[0] if not fleets.is_empty() else null
	var fleet_id: String = String(fl.fleet_id) if fl != null else ""

	# normal 態推進 2 天；stress 態在多港造船領出新隊並裝載貨物，驗證上限高度捲軸
	var days_to_step: int = 2 if state_tag == "normal" else 4
	for _d in range(days_to_step):
		sess.step_day()

	if fl != null:
		var goods: Array = sess.get_port_trade_rows(home_port, fl)
		var buy_limit: int = 2 if state_tag == "normal" else 10
		var bought: int = 0
		var bought_gids: Array[String] = []
		for row_v in goods:
			if bought >= buy_limit:
				break
			var row: Dictionary = row_v
			var gid: String = String(row.get("good_id", ""))
			if gid.is_empty():
				continue
			var wh_max: int = sess.compute_max_warehouse_buy_units(home_port, gid)
			if wh_max > 0:
				var qty: int = mini(wh_max, 4 if state_tag == "normal" else 18)
				var b_res: Dictionary = sess.execute_warehouse_buy(home_port, gid, qty)
				if bool(b_res.get("ok", false)):
					bought += 1
					bought_gids.append(gid)
					if state_tag == "stress" and bought <= 4 and not fleet_id.is_empty():
						sess.execute_warehouse_fleet_transfer(home_port, fleet_id, gid, mini(qty, 6), true)
		if not bought_gids.is_empty():
			var sell_cnt: int = 1 if state_tag == "normal" else mini(3, bought_gids.size())
			for si in range(sell_cnt):
				sess.execute_warehouse_sell(home_port, bought_gids[si], 1 if state_tag == "normal" else 2)

	if state_tag == "normal":
		var norm_branch: String = "yazhou" if sess.is_port_node("yazhou") and "yazhou" != home_port else _pick_other_port(sess, home_port)
		if norm_branch != home_port and sess.is_port_node(norm_branch):
			sess.world().player_establish_warehouse(sess.player_account_ref(), norm_branch)
			sess.refresh_port_tiers()
		sess.execute_shipyard_order_ship(home_port, "niaochuan")
		if not fleet_id.is_empty():
			var ar_port_b: String = "yuegang" if sess.is_port_node("yuegang") and "yuegang" != home_port else _pick_other_port(sess, home_port)
			var tpl_n: Dictionary = sess.build_auto_route_shuttle_template(home_port, ar_port_b, "rice", "timber")
			if bool(tpl_n.get("ok", false)):
				sess.execute_save_player_auto_route(fleet_id, {
					"route_name": String(tpl_n.get("route_name_suggestion", "海貿往復線")),
					"enabled": false,
					"auto_repair_enabled": true,
					"auto_repair_threshold_pct": 70,
					"auto_repair_target_pct": 95,
					"stops": tpl_n.get("stops", []),
				})

	if state_tag == "stress":
		var pg_s: RefCounted = sess.world().polity_governance()
		if pg_s != null and bool(pg_s.call("enabled")):
			var div_s: int = maxi(1, int(pg_s.call("divisor_raw")))
			pg_s.call("record_contribution", home_port, sess.player_account_ref(), 1500 * div_s, "trade_tax")
		for outer_id in ["yazhou", "yuegang", "ningbo"]:
			if outer_id != home_port and sess.is_port_node(outer_id):
				sess.world().player_establish_warehouse(sess.player_account_ref(), outer_id)
		sess.refresh_port_tiers()
		var h1_res: Dictionary = sess.execute_build_player_housing(home_port)
		var ws_gid_chosen: String = ""
		for row_v in sess.get_port_trade_rows(home_port, fl):
			var gid: String = String((row_v as Dictionary).get("good_id", ""))
			if gid.is_empty():
				continue
			var ws_res: Dictionary = sess.execute_build_player_workshop(home_port, gid)
			if bool(ws_res.get("ok", false)):
				ws_gid_chosen = gid
				break
		# 採買工地所需建材並嘗試自商棧直投，以便推進天數後同時呈現「已落成營運」與「在建工地」
		var h_data_pre: Dictionary = sess.build_player_housing_data(home_port)
		var ws_data_pre: Dictionary = sess.build_player_workshop_data(home_port)
		var pid_s: String = String(sess.player_account_ref()[1])
		var q_scale: int = maxi(1, sess.qty_scale())
		var home_wh: Warehouse = sess.world().get_player_warehouse(home_port, pid_s)
		var mats_to_buy: Dictionary = {}
		for pre_d in [h_data_pre, ws_data_pre]:
			for sd_v in (pre_d.get("construction_sites", []) as Array):
				for md_v in ((sd_v as Dictionary).get("materials", []) as Array):
					var md: Dictionary = md_v
					var mgid: String = String(md.get("good_id", ""))
					var short_r: int = int(md.get("shortfall_raw", 0))
					var rem_u: int = int((short_r + q_scale - 1) / q_scale) if short_r > 0 else 0
					if not mgid.is_empty() and rem_u > 0:
						mats_to_buy[mgid] = int(mats_to_buy.get(mgid, 0)) + rem_u
		for mgid_k in mats_to_buy.keys():
			var mgid: String = String(mgid_k)
			var need_q: int = int(mats_to_buy[mgid_k])
			var have_u: int = int(home_wh.quantity_of(mgid) / q_scale) if home_wh != null else 0
			var short_u: int = maxi(0, need_q - have_u)
			if short_u > 0:
				var max_q: int = sess.compute_max_warehouse_buy_units(home_port, mgid)
				if max_q > 0:
					var buy_home: int = mini(max_q, short_u)
					var bh_res: Dictionary = sess.execute_warehouse_buy(home_port, mgid, buy_home)
					if bool(bh_res.get("ok", false)):
						var new_have_u: int = int(home_wh.quantity_of(mgid) / q_scale) if home_wh != null else have_u
						short_u = maxi(0, need_q - new_have_u)
			if short_u > 0 and home_wh != null:
				for src_port_v in ["yuegang", "yazhou", "ningbo"]:
					if short_u <= 0:
						break
					var src_port: String = String(src_port_v)
					if src_port == home_port or not sess.is_port_node(src_port):
						continue
					var src_max_q: int = sess.compute_max_warehouse_buy_units(src_port, mgid)
					if src_max_q <= 0:
						continue
					var src_wh: Warehouse = sess.world().get_player_warehouse(src_port, pid_s)
					if src_wh == null:
						continue
					var take_u: int = mini(src_max_q, short_u)
					var before_raw: int = src_wh.quantity_of(mgid)
					var bs_res: Dictionary = sess.execute_warehouse_buy(src_port, mgid, take_u)
					if not bool(bs_res.get("ok", false)):
						continue
					var bought_raw: int = maxi(0, src_wh.quantity_of(mgid) - before_raw)
					var move_raw: int = mini(short_u * q_scale, bought_raw)
					if move_raw <= 0:
						continue
					var costs: Array = src_wh.withdraw_with_accounting(mgid, move_raw)
					if costs.size() >= 2:
						home_wh.deposit_with_total_cost(mgid, move_raw, int(costs[0]), int(costs[1]))
						short_u = maxi(0, short_u - int(move_raw / q_scale))
		if bool(h1_res.get("ok", false)):
			var h1_sid: String = String(h1_res.get("project_id", ""))
			if not h1_sid.is_empty():
				sess.execute_supply_construction_site(home_port, h1_sid, false, "")
		for sd_ws_v in (ws_data_pre.get("construction_sites", []) as Array):
			var ws_sid: String = String((sd_ws_v as Dictionary).get("project_id", ""))
			if not ws_sid.is_empty():
				sess.execute_supply_construction_site(home_port, ws_sid, false, "")
		var order_ports: Array = [home_port, "yazhou", "yuegang", "ningbo", "anping", "busan"]
		for op in order_ports:
			var op_s: String = String(op)
			if sess.is_port_node(op_s):
				sess.execute_shipyard_order_ship(op_s, "niaochuan")
		var claimed_oids: Dictionary = {}
		for _d in range(28):
			sess.step_day()
			for op2 in order_ports:
				var op2_s: String = String(op2)
				if not sess.is_port_node(op2_s):
					continue
				var ov: Dictionary = sess.build_shipyard_overview_data(op2_s)
				for o_v in (ov.get("player_orders", []) as Array):
					var od: Dictionary = o_v
					var oid: String = String(od.get("order_id", ""))
					if bool(od.get("can_claim", false)) and not claimed_oids.has(oid):
						var cl: Dictionary = sess.execute_shipyard_claim_order(oid, null)
						if bool(cl.get("ok", false)):
							claimed_oids[oid] = true
			if _d >= 16 and sess.all_player_fleets().size() >= 6:
				break
		for extra_st in ["niaochuan", "shachuan", "fuchuan"]:
			sess.execute_shipyard_order_ship(home_port, extra_st)
		# 再立項第二處住宅與工坊工地，讓 stress 態同時展示落成建築與施工工地
		sess.execute_build_player_housing(home_port)
		if not ws_gid_chosen.is_empty():
			sess.execute_build_player_workshop(home_port, ws_gid_chosen)
		# 建立三站多動作自動航線（保持停航以免干擾港內停泊船隊截圖）
		if not fleet_id.is_empty():
			var stop_b: String = "yuegang" if sess.is_port_node("yuegang") and "yuegang" != home_port else _pick_other_port(sess, home_port)
			var stop_c: String = "yazhou" if sess.is_port_node("yazhou") and "yazhou" != home_port and "yazhou" != stop_b else _pick_other_port(sess, home_port)
			var tpl_s: Dictionary = sess.build_auto_route_shuttle_template(home_port, stop_b)
			var st_list: Array = tpl_s.get("stops", []) as Array if bool(tpl_s.get("ok", false)) else []
			if st_list.size() >= 2 and stop_c != home_port and stop_c != stop_b:
				var g_extra: String = String((sess.get_port_trade_rows(stop_b, fl)[0] as Dictionary).get("good_id", "rice")) if not sess.get_port_trade_rows(stop_b, fl).is_empty() else "rice"
				st_list.append({
					"port_id": stop_c,
					"actions": [
						{
							"action_type": "sell_to_market",
							"good_id": g_extra,
							"unlimited_qty": true,
							"qty_units": 0,
							"price_limit_text": "",
						},
						{
							"action_type": "buy_from_market",
							"good_id": g_extra,
							"unlimited_qty": false,
							"qty_units": 20,
							"price_limit_text": "25.50",
						},
					],
				})
			if st_list.size() >= 2:
				sess.execute_save_player_auto_route(fleet_id, {
					"route_name": "閩粵瓊長線大宗循環運貿線",
					"enabled": false,
					"auto_repair_enabled": true,
					"auto_repair_threshold_pct": 65,
					"auto_repair_target_pct": 95,
					"stops": st_list,
				})
	_seed_snapshot_saves(sess, state_tag)


func _seed_snapshot_saves(sess: GameSession, state_tag: String) -> void:
	if state_tag == "empty":
		return
	var mgr: SaveSlotManager = UiRegistry.get_save_manager()
	var need_manual: int = 3 if state_tag == "normal" else 8
	var need_auto: int = 1 if state_tag == "normal" else 2
	var base_unix: int = 1766100000
	var labels_n: Array[String] = [
		"香江初啟 · 商棧開張",
		"寧波航線 · 籌備造船",
		"月港茶市 · 滿倉待機",
	]
	var labels_s: Array[String] = [
		"嶺南萬利通海運總冊甲",
		"閩粵瓊長線循環運貿備份乙",
		"南海造船塢三艦同造紀錄丙",
		"市舶司港稅籌備授權備份丁",
		"牙行密報與遠洋套利專冊戊",
		"長崎生絲南洋香料調撥己",
		"大明十八港商棧盤點備份庚",
		"月港安平遠航起錨存卷辛",
	]
	var chosen: Array[String] = labels_n if state_tag == "normal" else labels_s
	for i in range(need_manual):
		var sid: String = "slot_%02d" % (i + 1)
		mgr.save_to_slot(sess, sid, chosen[i], {}, base_unix + i * 3600)
	for ai in range(need_auto):
		mgr.save_autosave(sess, {}, base_unix + 50000 + ai * 3600)



## Stage 2 截圖播種：world_map_hud 推送訊息橫幅；其他場景先標已讀；naval_combat 起一場海戰；battle_report 把海戰跑到結束。
func _stage2_prepare_scene(ws: Control, scene_key: String, state_tag: String) -> void:
	var sess: GameSession = _current_session
	if sess == null or sess.world() == null:
		return
	if scene_key == "world_map_hud" or scene_key == "steward_drawer":
		if state_tag != "empty":
			if scene_key == "steward_drawer":
				sess._push_notice("monthly_report", "第 1 月結財報", "近 30 日淨利 +1,240.00 兩（船隊 +820.00　實業 +420.00），期末庫銀 51,240.00 兩，總身家 68,500.00 兩。", "accounting", "overview")
				sess._push_notice("procurement", "官府急單", "香港張貼 3 項官府急單（絲綢、瓷器等，最高收購價 180.00 兩　商引 2 倍）。", "port", sess.player_home_port_id())
				sess._push_notice("auto_route_empty_warn", "航線連空", "福船一隊已連續 2 圈未成交，建議調整限價或更換航線。", "auto_route", "")
				if state_tag == "stress":
					sess._push_notice("workshop_starve", "工坊斷料", "香港「茶坊」已連續缺料停產 3 日，請檢查商棧補料或派船運補。", "warehouse", sess.player_home_port_id())
					sess._push_notice("breakeven_hold", "低於保本暫存", "香港商棧「鹽」現價低於保本線，已暫存 24 件，建議外銷。", "warehouse", sess.player_home_port_id())
					sess._push_notice("battle_start", "海上遇襲", "黑旗海寇於台灣海峽遭遇交戰，可開戰況面板指揮。", "battle_live", "")
			else:
				var n_cnt: int = S2_NOTICE_COUNT_NORMAL if state_tag == "normal" else S2_NOTICE_COUNT_STRESS
				for i in range(n_cnt):
					sess._push_notice("snapshot", "商行訊息（%d）" % (i + 1), "官府於港口發布急單，可前往市舶司查看。", "yamen", sess.player_home_port_id())
		(ws.call("get_notice_feed") as Control).call("refresh")
		return
	var nfeed_other: Control = ws.call("get_notice_feed") as Control
	if nfeed_other != null and nfeed_other.has_method("close_drawer"):
		nfeed_other.call("close_drawer")
	for n_v in sess.notices_all():
		sess.notice_mark_read(int((n_v as Dictionary)["nid"]))
	(ws.call("get_notice_feed") as Control).call("refresh")
	if scene_key == "naval_combat" and state_tag != "empty":
		if sess.player_active_battle_ids().is_empty():
			_stage2_start_battle(sess, state_tag)
		ws.call("refresh_ui")
	elif scene_key == "battle_report" and state_tag != "empty":
		for _t in range(S2_REPORT_MAX_TICKS):
			if sess.player_active_battle_ids().is_empty():
				break
			sess.step_tick()
		ws.call("refresh_ui")


func _stage2_start_battle(sess: GameSession, state_tag: String) -> void:
	var world = sess.world()
	var best: Fleet.FleetInstance = null
	for fl_v in sess.all_player_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl.status == Fleet.STATUS_DOCKED and (best == null or fl.ships.size() > best.ships.size()):
			best = fl
	if best == null:
		return
	var stress: bool = state_tag == "stress"
	var src: Dictionary = best.ships[0] as Dictionary
	if stress and best.ships.size() < S2_PLAYER_SHIPS_STRESS:
		var grown: Array = best.ships.duplicate()
		while grown.size() < S2_PLAYER_SHIPS_STRESS:
			var mk_p: Dictionary = Fleet.make_ship("snap_pl_%d" % grown.size(), src["ship_type"], src["crew_count"], src["hull_scale"])
			grown.append(mk_p["ship"])
		best.replace_ships(grown)
	var pir: Array = []
	var pn: int = S2_PIRATE_SHIPS_STRESS if stress else S2_PIRATE_SHIPS_NORMAL
	for i in range(pn):
		pir.append(Fleet.make_ship("snap_pir_%d" % i, src["ship_type"], src["crew_count"], src["hull_scale"])["ship"])
	var b: Object = world.naval_combat().start_battle(best, S2_PIRATE_BAND_ID, S2_PIRATE_NAME, pir, 0, S2_CIRCLE_GOV_ID, S2_LOCATION_LABEL, S2_BUCKET_ID, world.current_tick(), false)
	if stress:
		var ms: Array = b.merchant_ships as Array
		if ms.size() > 1:
			for k in range(S2_ESCAPED_STRESS):
				(ms[ms.size() - 1 - k] as Object).status = NavalCombat.SHIP_ESCAPED
	sess.step_tick()


func _pick_other_port(sess: GameSession, home_port: String) -> String:
	if sess.is_port_node(NON_HOME_FALLBACK_PORT) and NON_HOME_FALLBACK_PORT != home_port:
		return NON_HOME_FALLBACK_PORT
	for cid in sess.city_ids():
		if String(cid) != home_port:
			return String(cid)
	return home_port


func _ensure_widget_gallery(state_tag: String) -> Control:
	_set_host_visible(_main_menu_node, false)
	_set_host_visible(_world_screen_node, false)
	root.canvas_transform = Transform2D.IDENTITY
	if _gallery_node != null and is_instance_valid(_gallery_node):
		_gallery_node.get_parent().remove_child(_gallery_node)
		_gallery_node.free()
		_gallery_node = null
	var abs_script_path: String = ProjectSettings.globalize_path("res://").path_join(WIDGET_GALLERY_SCRIPT_PATH).simplify_path()
	var gal_script: GDScript = load(abs_script_path) as GDScript
	if gal_script == null:
		push_error("[SNAPSHOT] Failed to load widget_gallery_scene.gd at " + abs_script_path)
		return null
	var gal: Control = gal_script.new() as Control
	root.add_child(gal)
	gal.call("build_gallery", UiRegistry.get_assets(), UiRegistry.get_theme_builder(), state_tag)
	_gallery_node = gal
	return _gallery_node


func _prepare_and_capture(scene_key: String, res: Vector2i, state_tag: String) -> bool:
	if scene_key == "widget_gallery":
		var gal: Control = _ensure_widget_gallery(state_tag)
		if gal == null:
			return false
		await _wait_frames(SETTLE_FRAMES)
		return await _capture_view(scene_key, res, state_tag, gal)

	if scene_key == "main_menu":
		var mm: Control = _ensure_main_menu()
		if state_tag == "stress":
			mm.call("set_preview_continue_summary", "最近存檔：廣東十三行萬利通海運大商號 · 第128日（香港）")
		else:
			mm.call("set_preview_continue_summary", "")
		await _wait_frames(SETTLE_FRAMES)
		return await _capture_view(scene_key, res, state_tag, mm)

	if scene_key == "new_game_setup" or scene_key == "new_game_setup_firm":
		var mm2: Control = _ensure_main_menu()
		mm2.call("open_setup_modal")
		var sm: Control = mm2.call("get_setup_modal") as Control
		if sm != null:
			if scene_key == "new_game_setup_firm":
				sm.call("select_tab", 1)
			else:
				sm.call("select_tab", 0)
			if state_tag == "normal":
				sm.call("select_port", "ningbo")
				sm.call("select_ship", "fuchuan")
				sm.call("set_firm_name", "四海通商號")
				if scene_key == "new_game_setup_firm":
					sm.call("set_custom_dimensions_expanded", false)
			elif state_tag == "stress":
				sm.call("select_port", "ningbo")
				sm.call("select_ship", "fuchuan")
				sm.call("set_firm_name", "廣東十三行萬利通遠洋大海運總商號")
				sm.call("set_starting_silver", "200000")
				sm.call("set_seed_value", 2147483647)
				if scene_key == "new_game_setup_firm":
					sm.call("select_rival_difficulty", "custom")
					sm.call("set_custom_dimensions_expanded", true)
			elif scene_key == "new_game_setup_firm":
				sm.call("set_custom_dimensions_expanded", false)
		await _wait_frames(SETTLE_FRAMES)
		return await _capture_view(scene_key, res, state_tag, mm2)

	if _gallery_node != null:
		_gallery_node.visible = false
	var ws: Control = await _ensure_world_screen(state_tag)
	if ws == null:
		return false

	# 每個視窗截圖前先關閉舊彈窗並回到大海圖，確保乾淨狀態
	ws.call("close_active_modal")
	if String(ws.call("view_mode")) != "seamap":
		ws.call("return_to_seamap")
	var sys_m: Control = ws.call("get_system_menu_modal")
	if sys_m != null and sys_m.visible:
		sys_m.visible = false
	var sl_m: Control = ws.call("get_save_load_modal")
	if sl_m != null and sl_m.visible:
		sl_m.visible = false

	var sess: GameSession = _current_session
	sess.set_sim_speed(0)
	var home_port: String = sess.player_home_port_id()
	var other_port: String = _pick_other_port(sess, home_port)
	var fleets: Array = sess.all_player_fleets()
	var fleet_id: String = ""
	if not fleets.is_empty():
		fleet_id = String(fleets[0].fleet_id)

	var sb: Control = ws.call("get_fleet_sidebar")
	var pop: Control = ws.call("get_port_info_popup")
	if pop != null:
		pop.visible = false
	_stage2_prepare_scene(ws, scene_key, state_tag)

	match scene_key:
		"world_map_hud":
			var map_canvas: Node = ws.find_child("SeaMapCanvas", true, false)
			if map_canvas != null:
				map_canvas.call("set_hovered_node", other_port)
			if sb != null:
				if state_tag == "empty":
					sb.call("set_list_filter", "sailing")
					sb.call("set_active_tab", 0)
				else:
					sb.call("set_list_filter", "all")
					sb.call("set_active_tab", 0)
			ws.call("open_port_info_popup", home_port)
		"steward_drawer":
			if sb != null:
				sb.call("set_list_filter", "all")
				sb.call("set_active_tab", 0)
			var nfeed: Control = ws.call("get_notice_feed") as Control
			if nfeed != null and nfeed.has_method("open_drawer"):
				nfeed.call("open_drawer")
				nfeed.call("set_filter_category", "all")
		"world_map_fleet_status":
			var map_canvas2: Node = ws.find_child("SeaMapCanvas", true, false)
			if map_canvas2 != null:
				map_canvas2.call("set_hovered_node", other_port)
			if sb != null:
				if not fleet_id.is_empty():
					sb.call("select_fleet", fleet_id, true)
					sb.call("set_mgmt_subtab", 0)
					sb.call("set_finance_subtab", 0)
				else:
					sb.call("set_active_tab", 1)
			ws.call("open_port_info_popup", home_port)
		"city_interior":
			if sb != null:
				if state_tag == "empty":
					sb.call("set_list_filter", "sailing")
					sb.call("set_active_tab", 0)
				else:
					sb.call("set_list_filter", "all")
					sb.call("set_active_tab", 0)
			if _current_session != null and _current_session.world() != null:
				var w_ci = _current_session.world()
				if state_tag == "normal":
					w_ci.upgrade_city_wall_stage(home_port, 1)
					var g_n = w_ci.city_grid_of(home_port)
					if g_n != null:
						for hi in range(8):
							g_n.place_building("snap_h_n_%d" % hi, "housing", "city_inner", "city", "", 1, (hi % 2) + 1)
						for wi in range(4):
							g_n.place_building("snap_w_n_%d" % wi, "workshop", "tea", "city", ["tea", "cloth", "porcelain", "silk"][wi], 2, 1)
				elif state_tag == "stress":
					w_ci.upgrade_city_wall_stage(home_port, 2)
					# G19 5x 香港第 20 天開局已有 25 間工坊 + 2 棟住宅與真實 AI 施工工地；
					# 不再額外疊加 mock 建築或工地，保留雙城牆與完整營建模式（底欄／殘影／料單）確保 1920x1080 留白穩過 25%。
			ws.call("enter_city_view", home_port)
			if state_tag == "stress" and ws.has_method("get_city_interior"):
				var civ_s = ws.call("get_city_interior")
				if civ_s != null and civ_s.has_method("enter_build_mode_with_selection"):
					civ_s.call("enter_build_mode_with_selection", "housing", "")
					if _current_session != null and _current_session.world() != null:
						var g_pv = _current_session.world().city_grid_of(home_port)
						if g_pv != null:
							var cols_p: int = int(g_pv.template["cols"])
							var rows_p: int = int(g_pv.template["rows"])
							var best_gx: int = -1
							var best_gy: int = -1
							var fb_gx: int = -1
							var fb_gy: int = -1
							for gy_p in range(14, mini(34, rows_p - 4)):
								for gx_p in range(14, mini(34, cols_p - 4)):
									var pl_p: Dictionary = _current_session.plan_city_building_placement(home_port, "housing", "", gx_p, gy_p, 2, 2, "")
									if bool(pl_p.get("ok", false)):
										if int(pl_p.get("auto_road_count", 0)) > 0:
											best_gx = gx_p
											best_gy = gy_p
											break
										elif fb_gx < 0:
											fb_gx = gx_p
											fb_gy = gy_p
								if best_gx >= 0:
									break
							if best_gx < 0:
								best_gx = fb_gx
								best_gy = fb_gy
							if best_gx >= 0:
								civ_s.call("preview_grid_cell", best_gx, best_gy)
		"city_interior_ownership":
			if sb != null:
				sb.call("set_list_filter", "all")
				sb.call("set_active_tab", 0)
			ws.call("enter_city_view", home_port)
			if ws.has_method("get_city_interior"):
				var civ_own = ws.call("get_city_interior")
				if civ_own != null and civ_own.has_method("set_ownership_view_enabled"):
					civ_own.call("set_ownership_view_enabled", true)
		"fleet_sidebar":
			if sb != null:
				if state_tag == "empty":
					sb.call("set_active_tab", 0)
				else:
					if not fleet_id.is_empty():
						sb.call("select_fleet", fleet_id, true)
					else:
						sb.call("set_active_tab", 1)
		"market_trade":
			var m_ch: String = GameSession.CHANNEL_MARKET_WH if state_tag != "empty" else GameSession.CHANNEL_MARKET_SHIP
			ws.call("open_market_trade_modal", home_port, fleet_id, m_ch)
		"shipyard", "shipyard_build":
			ws.call("open_shipyard_modal", home_port, fleet_id, 0)
		"shipyard_repair":
			ws.call("open_shipyard_modal", home_port, fleet_id, 1)
		"shipyard_projects":
			ws.call("open_shipyard_modal", home_port, fleet_id, 2)
		"warehouse":
			ws.call("open_warehouse_modal", home_port, fleet_id, 0)
		"warehouse_keeper":
			ws.call("open_warehouse_modal", home_port, fleet_id, 1)
		"warehouse_overview":
			ws.call("open_warehouse_modal", home_port, fleet_id, 2)
		"player_housing", "residence":
			ws.call("open_exclusive_modal", "city_housing", {"city_id": home_port})
			var hm_snap: Control = ws.get("_player_housing_modal") as Control
			if hm_snap != null and state_tag == "normal" and hm_snap.has_method("switch_tab"):
				hm_snap.call("switch_tab", 1)
		"player_workshop", "workshop":
			ws.call("open_exclusive_modal", "city_workshop", {"city_id": home_port})
			var wm_snap: Control = ws.get("_player_workshop_modal") as Control
			if wm_snap != null and state_tag == "normal" and wm_snap.has_method("switch_tab"):
				wm_snap.call("switch_tab", 1)
		"auto_route", "autoroute":
			ws.call("open_auto_route_modal", fleet_id)
			var ar_m0: Control = ws.call("get_auto_route_modal") as Control
			if ar_m0 != null and ar_m0.has_method("set_active_tab"):
				ar_m0.call("set_active_tab", 0)
		"auto_route_schedule":
			ws.call("open_auto_route_modal", fleet_id)
			var ar_ms: Control = ws.call("get_auto_route_modal") as Control
			if ar_ms != null and ar_ms.has_method("set_active_tab"):
				ar_ms.call("set_active_tab", 1)
		"auto_route_logistics":
			ws.call("open_auto_route_modal", fleet_id)
			var ar_m1: Control = ws.call("get_auto_route_modal") as Control
			if ar_m1 != null and ar_m1.has_method("set_active_tab"):
				ar_m1.call("set_active_tab", 2)
		"accounting":
			ws.call("open_accounting_modal", 0)
			var am0: Control = ws.call("get_accounting_modal") as Control
			if am0 != null and am0.has_method("set_finance_subtab"):
				am0.call("set_finance_subtab", 0)
		"accounting_details":
			ws.call("open_accounting_modal", 0)
			var am1: Control = ws.call("get_accounting_modal") as Control
			if am1 != null and am1.has_method("set_finance_subtab"):
				am1.call("set_finance_subtab", 1)
		"accounting_breakdown":
			ws.call("open_accounting_modal", 0)
			var am2: Control = ws.call("get_accounting_modal") as Control
			if am2 != null and am2.has_method("set_finance_subtab"):
				am2.call("set_finance_subtab", 2)
		"accounting_regions":
			ws.call("open_accounting_modal", 0)
			var am3: Control = ws.call("get_accounting_modal") as Control
			if am3 != null and am3.has_method("set_finance_subtab"):
				am3.call("set_finance_subtab", 3)
		"accounting_private_intel":
			ws.call("open_accounting_modal", 1)
		"accounting_merchants":
			ws.call("open_accounting_modal", 2)
		"accounting_gazette":
			ws.call("open_accounting_modal", 3)
		"city_info":
			ws.call("open_exclusive_modal", "city_info", {"city_id": home_port})
		"yamen_treasury", "maritime_office":
			ws.call("open_yamen_modal", home_port, 0)
		"yamen_election":
			ws.call("open_yamen_modal", home_port, 1)
		"yamen_governance":
			ws.call("open_yamen_modal", home_port, 2)
		"broker_guild":
			ws.call("open_broker_guild_modal", "", 0)
		"broker_guild_prices", "broker_guild_orders":
			ws.call("open_broker_guild_modal", "", 1)
		"broker_guild_circles", "broker_guild_overview":
			ws.call("open_broker_guild_modal", "", 2)
		"trade_circle_permit":
			ws.call("open_trade_circle_permit_modal", "")
		"system_menu":
			ws.call("open_system_menu")
		"save_load":
			ws.call("open_save_load_modal", "save")
		"naval_combat":
			var nc_m: Control = ws.call("get_naval_combat_modal") as Control
			var live_ids: Array = sess.player_active_battle_ids()
			if live_ids.is_empty():
				nc_m.call("open_modal", "")
			else:
				ws.call("open_naval_combat_modal", String(live_ids[0]))
		"tavern":
			ws.call("open_exclusive_modal", "city_tavern", {"port_id": home_port})
		"battle_report":
			var rid: String = sess.latest_player_battle_report_id()
			ws.call("open_battle_report_modal", rid)
		_:
			push_warning("[SNAPSHOT] Unknown scene key: " + scene_key)
			return false

	await _wait_frames(SETTLE_FRAMES)
	return await _capture_view(scene_key, res, state_tag, ws)


func _capture_view(scene_key: String, res: Vector2i, state_tag: String, host: Node) -> bool:
	await RenderingServer.frame_post_draw
	var tex: ViewportTexture = root.get_texture()
	if tex == null:
		push_error("[SNAPSHOT] ViewportTexture is null for " + scene_key)
		return false
	var img: Image = tex.get_image()
	if img == null or img.is_empty():
		push_error("[SNAPSHOT] Image is empty for " + scene_key)
		return false

	var img_w: int = img.get_width()
	var img_h: int = img.get_height()
	var stats: Dictionary = _measure_image_luma(img)
	var mean_l: float = float(stats["mean"])
	var std_l: float = float(stats["std"])

	var base_name: String = "%s_%dx%d_%s" % [scene_key, res.x, res.y, state_tag]
	var png_path: String = _out_dir_abs.path_join(base_name + ".png")
	var json_path: String = _out_dir_abs.path_join(base_name + ".json")

	var save_err: int = img.save_png(png_path)
	if save_err != OK:
		push_error("[SNAPSHOT] Failed to save PNG %s (err=%d)" % [png_path, save_err])
		return false

	var nodes_list: Array = []
	_collect_visible_controls(host, nodes_list)
	var payload: Dictionary = {
		"scene": scene_key,
		"state": state_tag,
		"logical_viewport_size": {"w": 1920, "h": 1080},
		"requested_resolution": {"w": res.x, "h": res.y},
		"captured_image_size": {"w": img_w, "h": img_h},
		"image_stats": stats,
		"control_count": nodes_list.size(),
		"controls": nodes_list,
	}
	var jf: FileAccess = FileAccess.open(json_path, FileAccess.WRITE)
	if jf == null:
		push_error("[SNAPSHOT] Failed to save JSON %s" % json_path)
		return false
	jf.store_string(JSON.stringify(payload, "\t"))
	jf.close()

	_captured_count += 1
	print("[SNAPSHOT] OK %s img=%dx%d mean=%.1f std=%.1f controls=%d" % [
		base_name,
		img_w,
		img_h,
		mean_l,
		std_l,
		nodes_list.size(),
	])

	if img_w != res.x or img_h != res.y:
		push_error("[SNAPSHOT] Resolution mismatch on %s: got %dx%d expected %dx%d" % [
			base_name, img_w, img_h, res.x, res.y
		])
		return false
	if mean_l < MIN_MEAN_LUMA_THRESHOLD or std_l < MIN_STDDEV_THRESHOLD:
		push_error("[SNAPSHOT] Blank/black image detected on %s (mean=%.2f std=%.2f)" % [
			base_name, mean_l, std_l
		])
		return false
	return true


func _measure_image_luma(img: Image) -> Dictionary:
	var w: int = img.get_width()
	var h: int = img.get_height()
	var sum_l: float = 0.0
	var sum_sq: float = 0.0
	var cnt: int = 0
	var y: int = 0
	while y < h:
		var x: int = 0
		while x < w:
			var c: Color = img.get_pixel(x, y)
			var l: float = (0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b) * 255.0
			sum_l += l
			sum_sq += l * l
			cnt += 1
			x += SAMPLE_STRIDE
		y += SAMPLE_STRIDE
	if cnt == 0:
		return {"mean": 0.0, "std": 0.0, "samples": 0}
	var mean: float = sum_l / float(cnt)
	var variance: float = maxf(0.0, (sum_sq / float(cnt)) - mean * mean)
	return {
		"mean": snappedf(mean, 0.01),
		"std": snappedf(sqrt(variance), 0.01),
		"samples": cnt,
	}


func _infer_panel_role(ctrl: Control) -> String:
	var nm: String = String(ctrl.name)
	var path_s: String = String(ctrl.get_path())
	if nm == "TopHudBar":
		return "top_hud_bar"
	if nm == "FleetSidebar" or nm == "WidgetGallerySidebarFrame":
		return "fleet_sidebar"
	if nm == "PortInfoPopup":
		return "port_popup"
	if nm == "WidgetGalleryModalFrame":
		return "modal_frame"
	if nm == "UIPaperGridFrame" or nm.ends_with("PaperFrame") or nm.ends_with("PaperGrid"):
		return ""
	if nm.ends_with("Frame") and ("Modal" in path_s or "Menu" in path_s or "Setup" in path_s or "SaveLoad" in path_s):
		return "modal_frame"
	if nm == "CardFrame" and "MainMenu" in path_s:
		return "main_menu_card"
	if nm == "SystemMenuCard" or nm == "MenuCard" or nm == "ModalFramePanel":
		return "modal_frame"
	return ""


func _collect_visible_controls(node: Node, out: Array) -> void:
	if node == null:
		return
	if node is Control:
		var ctrl: Control = node as Control
		if not ctrl.is_visible_in_tree():
			return
		var gr: Rect2 = ctrl.get_global_rect()
		var ms: Vector2 = ctrl.get_combined_minimum_size()
		var groups_arr: Array[String] = []
		for g in ctrl.get_groups():
			groups_arr.append(String(g))

		var txt: String = ""
		var placeholder_txt: String = ""
		if ctrl is OptionButton:
			var ob: OptionButton = ctrl as OptionButton
			if ob.selected >= 0 and ob.selected < ob.item_count:
				txt = ob.get_item_text(ob.selected)
			else:
				txt = ob.text
		elif ctrl is Button:
			txt = (ctrl as Button).text
		elif ctrl is Label:
			txt = (ctrl as Label).text
		elif ctrl is LineEdit:
			var le: LineEdit = ctrl as LineEdit
			txt = le.text
			placeholder_txt = le.placeholder_text
		elif ctrl is RichTextLabel:
			txt = (ctrl as RichTextLabel).get_parsed_text()
		elif ctrl is TabBar:
			var tb: TabBar = ctrl as TabBar
			var titles: PackedStringArray = PackedStringArray()
			for i in range(tb.tab_count):
				titles.append(tb.get_tab_title(i))
			txt = " / ".join(titles)

		var fsize: int = ctrl.get_theme_font_size("font_size")
		var fcol: Color = ctrl.get_theme_color("font_color")
		var sb_info: Dictionary = _extract_stylebox_info(ctrl)
		var parent_node: Node = ctrl.get_parent()
		var parent_path_str: String = String(parent_node.get_path()) if parent_node != null else ""

		var entry: Dictionary = {
			"name": String(ctrl.name),
			"class": ctrl.get_class(),
			"path": String(ctrl.get_path()),
			"parent_path": parent_path_str,
			"groups": groups_arr,
			"clip_contents": ctrl.clip_contents,
			"global_rect": {
				"x": snappedf(gr.position.x, 0.1),
				"y": snappedf(gr.position.y, 0.1),
				"w": snappedf(gr.size.x, 0.1),
				"h": snappedf(gr.size.y, 0.1),
			},
			"min_size": {
				"w": snappedf(ms.x, 0.1),
				"h": snappedf(ms.y, 0.1),
			},
			"modulate": "#" + ctrl.modulate.to_html(true),
		}
		if ctrl is BaseButton:
			entry["disabled"] = (ctrl as BaseButton).disabled
		var role: String = _infer_panel_role(ctrl)
		if not role.is_empty():
			entry["panel_role"] = role
		if ctrl is ColorRect:
			entry["color_rect_color"] = "#" + (ctrl as ColorRect).color.to_html(true)
		if not txt.is_empty():
			entry["text"] = txt.left(240)
			entry["font_size"] = fsize
			entry["font_color"] = "#" + fcol.to_html(true)
		if not placeholder_txt.is_empty():
			entry["placeholder_text"] = placeholder_txt.left(120)
		if not sb_info.is_empty():
			entry["stylebox_info"] = sb_info
		out.append(entry)

	for ch in node.get_children():
		_collect_visible_controls(ch, out)


func _extract_stylebox_info(ctrl: Control) -> Dictionary:
	var slots: PackedStringArray = PackedStringArray(["panel", "normal", "disabled", "background", "fill"])
	var found: Dictionary = {}
	for slot in slots:
		var is_override: bool = ctrl.has_theme_stylebox_override(slot)
		if not is_override:
			# 對互動／面板類別亦讀取繼承的 Theme StyleBox，以完整抓出黑底 OptionButton / LineEdit / StyleBoxFlat
			if not (ctrl is PanelContainer or ctrl is Panel or ctrl is OptionButton or ctrl is Button or ctrl is LineEdit):
				continue
			if not ctrl.has_theme_stylebox(slot):
				continue
			if slot != "panel" and slot != "normal":
				continue
		var sb: StyleBox = ctrl.get_theme_stylebox(slot)
		if sb == null:
			continue
		if sb is StyleBoxFlat:
			var sf: StyleBoxFlat = sb as StyleBoxFlat
			found[slot] = {
				"type": "StyleBoxFlat",
				"is_override": is_override,
				"bg_color": "#" + sf.bg_color.to_html(true),
				"border_color": "#" + sf.border_color.to_html(true),
				"border_width": [
					sf.border_width_left,
					sf.border_width_right,
					sf.border_width_top,
					sf.border_width_bottom,
				],
				"corner_radius": [
					sf.corner_radius_top_left,
					sf.corner_radius_top_right,
					sf.corner_radius_bottom_right,
					sf.corner_radius_bottom_left,
				],
			}
		elif sb is StyleBoxTexture:
			var st: StyleBoxTexture = sb as StyleBoxTexture
			var tex_path: String = ""
			if st.texture != null:
				tex_path = st.texture.resource_path if not st.texture.resource_path.is_empty() else st.texture.resource_name
			found[slot] = {
				"type": "StyleBoxTexture",
				"is_override": is_override,
				"texture_path": tex_path,
				"texture_margins": [
					st.texture_margin_left,
					st.texture_margin_right,
					st.texture_margin_top,
					st.texture_margin_bottom,
				],
				"content_margins": [
					st.content_margin_left,
					st.content_margin_right,
					st.content_margin_top,
					st.content_margin_bottom,
				],
			}
	return found
