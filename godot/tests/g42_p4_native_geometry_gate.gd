extends SceneTree
## G42-P4 原生幾何與東南深灣鏡頭避讓 CI 斷言閘門。
## 三項核心斷言：
##   Assertion A：零 TextureRect 非等比拉伸（禁未核准 STRETCH_SCALE 或 scale.x / scale.y 明顯失真）。
##   Assertion B：零 StyleBoxTexture 九宮格擠壓（visible Control 尺寸不得小於 texture_margin left+right / top+bottom）。
##   Assertion C：HUD 安全區與 DeepBay_SE（manila／batavia）鏡頭避讓：
##     在 1920×1080 與 1280×720 雙解析度下選取停港船隊（右側船隊欄可見）並將鏡頭推至右下極限，
##     斷言造船塢（bldg_shipyard）地標按鈕與建築點擊錨點不被右側船隊欄遮擋。

const MainMenuScene = preload("res://ui/main_menu/main_menu.tscn")
const WorldMapScreenScene = preload("res://ui/world_map/world_map_screen.tscn")
const GameSession = preload("res://ui/services/game_session.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")

const TEST_SEED: int = 42
const TEST_SAVE_DIR: String = "user://g42_p4_geom_gate_tmp"
const SE_TEST_PORTS: Array[String] = ["manila", "batavia"]
const TEST_RESOLUTIONS: Array[Vector2i] = [Vector2i(1920, 1080), Vector2i(1280, 720)]
const SCALE_DISTORT_TOLERANCE: float = 0.02
const SLICE_SQUASH_TOLERANCE_PX: float = 0.5
const SIDEBAR_OVERLAP_TOLERANCE_PX: float = 1.0
const EXTREME_PAN_COORD: float = 1000000.0
const LANDMARK_OFFSET_SY_FALLBACK: float = 104.0

## 經核准使用 STRETCH_SCALE 之背景／全海面／雲霧／特效節點名稱前綴
const STRETCH_SCALE_ALLOW_PREFIXES: Array[String] = [
	"SeaMapBackdrop",
	"SeaMapBaseLayer",
	"SeaMapWaterOverlay",
	"CloudWisp_",
	"FxSpritePool_",
]

var _started: bool = false
var _failures: PackedStringArray = PackedStringArray()
var _warnings: PackedStringArray = PackedStringArray()


func _fail(msg: String) -> void:
	_failures.append(msg)
	push_error("[G42-P4-GEOM-FAIL] " + msg)


func _warn(msg: String) -> void:
	_warnings.append(msg)
	print("[G42-P4-GEOM-WARN] " + msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	call_deferred("_run_all")
	return false


func _wait_frames(count: int) -> void:
	for _i in range(count):
		await process_frame


func _apply_resolution(res: Vector2i) -> void:
	if DisplayServer.get_name() != "headless":
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
		DisplayServer.window_set_size(res)
	root.size = res
	root.content_scale_size = Vector2i(1920, 1080)
	await _wait_frames(4)


func _is_stretch_scale_allowed(tr: TextureRect) -> bool:
	var nm: String = String(tr.name)
	for prefix in STRETCH_SCALE_ALLOW_PREFIXES:
		if nm.begins_with(prefix):
			return true
	var cur: Node = tr.get_parent()
	while cur != null:
		var scr: Script = cur.get_script() as Script
		if scr != null and scr.resource_path.ends_with("layered_ship_sprite.gd"):
			return true
		cur = cur.get_parent()
	return false


func _active_stylebox_slots(ctrl: Control) -> Array[StringName]:
	var slots: Array[StringName] = []
	if ctrl is BaseButton:
		var btn := ctrl as BaseButton
		if btn.disabled:
			slots.append(&"disabled")
		elif btn.button_pressed:
			slots.append(&"pressed")
		else:
			slots.append(&"normal")
	elif ctrl is LineEdit:
		slots.append(&"focus" if ctrl.has_focus() else &"normal")
	elif ctrl is Panel or ctrl is PanelContainer:
		slots.append(&"panel")
	return slots


func _audit_tree_geometry(scope_root: Node, tag: String) -> Dictionary:
	var tr_checked: int = 0
	var sb_checked: int = 0
	var stack: Array[Node] = [scope_root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node is Control:
			var ctrl := node as Control
			if not ctrl.is_visible_in_tree():
				continue
			# Assertion A: TextureRect 非等比拉伸 / 未核准 STRETCH_SCALE
			if ctrl is TextureRect:
				var tr := ctrl as TextureRect
				if tr.texture != null and tr.size.x > 1.0 and tr.size.y > 1.0:
					tr_checked += 1
					if tr.stretch_mode == TextureRect.STRETCH_SCALE and not _is_stretch_scale_allowed(tr):
						_fail("[%s] Assertion A: TextureRect `%s` uses unapproved STRETCH_SCALE (size=%s tex=%s)" % [
							tag, str(tr.get_path()), str(tr.size), str(tr.texture.get_size())
						])
					var abs_sx: float = absf(tr.scale.x)
					var abs_sy: float = absf(tr.scale.y)
					if abs_sx > 0.001 and abs_sy > 0.001 and absf(abs_sx - abs_sy) > SCALE_DISTORT_TOLERANCE:
						_fail("[%s] Assertion A: TextureRect `%s` has non-uniform scale %s" % [
							tag, str(tr.get_path()), str(tr.scale)
						])
			# Assertion B: StyleBoxTexture 九宮格擠壓
			if ctrl.size.x > 1.0 or ctrl.size.y > 1.0:
				for slot in _active_stylebox_slots(ctrl):
					var sb: StyleBox = ctrl.get_theme_stylebox(slot)
					if sb is StyleBoxTexture:
						var sbt := sb as StyleBoxTexture
						if sbt.texture == null:
							continue
						var lm: float = sbt.texture_margin_left
						var rm: float = sbt.texture_margin_right
						var tm: float = sbt.texture_margin_top
						var bm: float = sbt.texture_margin_bottom
						if lm <= 0.0 and rm <= 0.0 and tm <= 0.0 and bm <= 0.0:
							continue
						sb_checked += 1
						var min_w: float = lm + rm
						var min_h: float = tm + bm
						if ctrl.size.x + SLICE_SQUASH_TOLERANCE_PX < min_w or ctrl.size.y + SLICE_SQUASH_TOLERANCE_PX < min_h:
							_fail("[%s] Assertion B: `%s` slot=%s squashed size=%s < margins(%s,%s)" % [
								tag, str(ctrl.get_path()), String(slot), str(ctrl.size), str(min_w), str(min_h)
							])
		for ch in node.get_children():
			stack.append(ch)
	return {"texture_rects": tr_checked, "styleboxes": sb_checked}


func _check_se_port_clearance(ws: Control, gs: GameSession, port_id: String, res: Vector2i) -> void:
	var tag: String = "SE_%s_%dx%d" % [port_id, res.x, res.y]
	var fleets: Array = gs.all_player_fleets()
	_assert_true(not fleets.is_empty(), "[%s] player must have at least one active fleet" % tag)
	if not fleets.is_empty():
		var fid: String = String(fleets[0].fleet_id)
		var sb_sel = ws.call("get_fleet_sidebar")
		if sb_sel != null and sb_sel.has_method("select_fleet"):
			sb_sel.call("select_fleet", fid, true)

	ws.call("enter_city_view", port_id)
	await _wait_frames(5)

	var city_view: Control = ws.call("get_city_interior") as Control
	var sidebar: Control = ws.call("get_fleet_sidebar") as Control
	_assert_true(city_view != null and city_view.is_visible_in_tree(), "[%s] CityInteriorView must be visible" % tag)
	_assert_true(sidebar != null and sidebar.is_visible_in_tree(), "[%s] FleetSidebar must be visible" % tag)
	if city_view == null or sidebar == null:
		return

	var vp_size: Vector2 = root.get_visible_rect().size
	var sb_rect: Rect2 = sidebar.get_global_rect()
	_assert_true(sb_rect.size.x > 100.0, "[%s] FleetSidebar width must be > 100px (got %s)" % [tag, str(sb_rect.size.x)])
	_assert_true(sb_rect.end.x <= vp_size.x + 2.0, "[%s] FleetSidebar exceeds viewport right edge (end.x=%.1f vp.x=%.1f)" % [tag, sb_rect.end.x, vp_size.x])

	var right_inset: float = float(city_view.get("_right_hud_inset_px"))
	_assert_true(
		right_inset + 2.0 >= sb_rect.size.x,
		"[%s] CityInteriorView _right_hud_inset_px (%.1f) must cover FleetSidebar width (%.1f)" % [tag, right_inset, sb_rect.size.x]
	)

	# 推動鏡頭至右下極限
	city_view.set("_pan_center", Vector2(EXTREME_PAN_COORD, EXTREME_PAN_COORD))
	city_view.call("_apply_camera_transform")
	await _wait_frames(3)

	var world_canvas: Node = city_view.get("_world_canvas") as Node
	var snap: Dictionary = city_view.get("_last_snapshot") as Dictionary
	var sy_bldg: Dictionary = {}
	for b_v in snap.get("buildings", []):
		var b: Dictionary = b_v as Dictionary
		if String(b.get("building_id", "")) == "bldg_shipyard":
			sy_bldg = b
			break
	_assert_true(not sy_bldg.is_empty(), "[%s] bldg_shipyard must exist in snapshot" % tag)
	if sy_bldg.is_empty() or world_canvas == null:
		return

	# 檢查造船塢建築世界座標投影至螢幕後是否仍位於右側船隊欄左界之內
	var gx: float = float(int(sy_bldg["gx"])) + float(int(sy_bldg["w"])) * 0.5
	var gy: float = float(int(sy_bldg["gy"])) + float(int(sy_bldg["h"])) * 0.5
	var wpt: Vector2 = world_canvas.call("grid_to_world", gx, gy) as Vector2
	var tpl_lm: Dictionary = snap.get("template", {})
	var g_scale_lm: float = float(tpl_lm.get("sprite_scale_permille", 625)) / 1000.0
	var y_off: float = LANDMARK_OFFSET_SY_FALLBACK * g_scale_lm
	var pan: Vector2 = city_view.get("_pan_center") as Vector2
	var zm: float = float(city_view.get("_zoom"))
	var vw: float = city_view.size.x if city_view.size.x > 100.0 else 1920.0
	var vh: float = city_view.size.y if city_view.size.y > 100.0 else 1016.0
	var spt_local: Vector2 = Vector2(vw * 0.5, vh * 0.5) + (wpt - Vector2(0.0, y_off) - pan) * zm
	var spt_global_x: float = city_view.get_global_rect().position.x + spt_local.x

	_assert_true(
		spt_global_x <= sb_rect.position.x - SIDEBAR_OVERLAP_TOLERANCE_PX,
		"[%s] Assertion C: shipyard clickable anchor x=%.1f occluded by FleetSidebar left=%.1f" % [tag, spt_global_x, sb_rect.position.x]
	)

	var lm_btns: Dictionary = city_view.get("_landmark_buttons") as Dictionary
	var sy_btn: Button = lm_btns.get("bldg_shipyard", null) as Button
	if sy_btn != null and sy_btn.visible:
		var btn_rect: Rect2 = sy_btn.get_global_rect()
		_assert_true(
			not btn_rect.intersects(sb_rect),
			"[%s] Assertion C: shipyard landmark button rect %s intersects FleetSidebar %s" % [tag, str(btn_rect), str(sb_rect)]
		)
	else:
		_warn("[%s] bldg_shipyard landmark button hidden at extreme pan (anchor_x=%.1f, sidebar_x=%.1f)" % [tag, spt_global_x, sb_rect.position.x])

	var world_right_global_x: float = city_view.get_global_rect().position.x + (vw * 0.5) + (3200.0 - pan.x) * zm
	print("[G42-P4-SE-OK] %s sy_x=%.1f sidebar_x=%.1f inset=%.1f world_right=%.1f" % [
		tag, spt_global_x, sb_rect.position.x, right_inset, world_right_global_x
	])


func _run_all() -> void:
	UIMotion.set_instant_mode(true)
	UiRegistry.set_save_dir_override(TEST_SAVE_DIR)
	UiRegistry.get_save_manager().clear_all_saves_for_test()

	# 1. MainMenu A/B audit at 1920x1080
	await _apply_resolution(Vector2i(1920, 1080))
	var mm: Control = MainMenuScene.instantiate() as Control
	root.add_child(mm)
	await _wait_frames(4)
	var mm_stats: Dictionary = _audit_tree_geometry(mm, "MainMenu_1920x1080")
	print("[G42-P4-AUDIT] MainMenu tr=%d sb=%d" % [int(mm_stats["texture_rects"]), int(mm_stats["styleboxes"])])
	mm.free()
	await _wait_frames(2)

	# 2. WorldMapScreen + Modals A/B audit & Assertion C for SE ports at 1920x1080 and 1280x720
	for port_id in SE_TEST_PORTS:
		var ws: Control = WorldMapScreenScene.instantiate() as Control
		root.add_child(ws)
		await _wait_frames(3)
		var gs: GameSession = ws.call("get_session") as GameSession
		var st_res: Dictionary = gs.start_new_game(TEST_SEED, {
			"home_port_id": port_id,
			"starting_cash": "50000",
		})
		_assert_true(bool(st_res.get("ok", false)), "start_new_game(%s) must succeed" % port_id)
		gs.set_sim_speed(0)
		if ws.has_method("bind_session"):
			ws.call("bind_session", gs)
		ws.call("refresh_ui")
		await _wait_frames(4)

		if port_id == SE_TEST_PORTS[0]:
			var wm_stats: Dictionary = _audit_tree_geometry(ws, "WorldMap_1920x1080")
			print("[G42-P4-AUDIT] WorldMap tr=%d sb=%d" % [int(wm_stats["texture_rects"]), int(wm_stats["styleboxes"])])

			var fleets0: Array = gs.all_player_fleets()
			var fid0: String = String(fleets0[0].fleet_id) if not fleets0.is_empty() else ""

			ws.call("open_market_trade_modal", port_id, fid0, GameSession.CHANNEL_MARKET_SHIP)
			await _wait_frames(4)
			_audit_tree_geometry(ws, "Market_1920x1080")
			ws.call("close_active_modal")
			await _wait_frames(2)

			ws.call("open_shipyard_modal", port_id, fid0, 0)
			await _wait_frames(4)
			_audit_tree_geometry(ws, "Shipyard_1920x1080")
			ws.call("close_active_modal")
			await _wait_frames(2)

			ws.call("open_accounting_modal", 0)
			await _wait_frames(4)
			_audit_tree_geometry(ws, "Accounting_1920x1080")
			ws.call("close_active_modal")
			await _wait_frames(2)

		for res in TEST_RESOLUTIONS:
			await _apply_resolution(res)
			await _check_se_port_clearance(ws, gs, port_id, res)
			if port_id == SE_TEST_PORTS[0]:
				_audit_tree_geometry(ws, "City_%s_%dx%d" % [port_id, res.x, res.y])

		ws.free()
		await _wait_frames(2)

	UiRegistry.get_save_manager().clear_all_saves_for_test()
	UiRegistry.set_save_dir_override("")
	UiRegistry.set_session(null)

	print("[G42-P4-GEOM-GATE] warnings=%d failures=%d" % [_warnings.size(), _failures.size()])
	if not _failures.is_empty():
		for f in _failures:
			print("  FAIL: " + f)
		quit(1)
		return
	quit(0)
