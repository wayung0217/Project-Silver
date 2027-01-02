class_name UIMotion
extends RefCounted
## 集中化微動效與物理三態回饋服務（G8B）。
## 規則：
## 1. 嚴禁使用 TRANS_BOUNCE / TRANS_ELASTIC。
## 2. 每次啟動新 Tween 前強制 kill() 舊 Tween，防止快速連點殘留。
## 3. 縮放前鎖定中心 pivot_offset；退場瞬間鎖定滑鼠輸入；完成回呼強制歸零。
## 4. 支援 instant_mode / PROJECT_SILVER_UI_INSTANT=1 / headless，供無頭測試與快照器穩定取景。

const HOVER_SEC: float = 0.08
const PRESS_SEC: float = 0.05
const RELEASE_SEC: float = 0.10
const MODAL_OPEN_SEC: float = 0.15
const MODAL_CLOSE_SEC: float = 0.12
const DRAWER_OPEN_SEC: float = 0.18
const DRAWER_CLOSE_SEC: float = 0.13
const TAB_OUT_SEC: float = 0.08
const TAB_IN_SEC: float = 0.12

const MODULATE_NORMAL: Color = Color(1.0, 1.0, 1.0, 1.0)
const MODULATE_HOVER: Color = Color(1.12, 1.10, 1.05, 1.0)
const MODULATE_PRESSED: Color = Color(0.85, 0.83, 0.80, 1.0)
const MODULATE_DISABLED: Color = Color(0.76, 0.74, 0.70, 0.35)

const MODAL_START_SCALE: Vector2 = Vector2(0.97, 0.97)
const PRESS_SCALE: Vector2 = Vector2(0.99, 0.985)
const DRAWER_SLIDE_IN_PX: float = 28.0
const DRAWER_SLIDE_OUT_PX: float = 20.0
const TAB_SLIDE_PX: float = 6.0

const BACKDROP_COLOR: Color = Color(0.055, 0.039, 0.027, 0.55)
const CURTAIN_COLOR: Color = Color(0.078, 0.063, 0.047, 1.0)

const AudioSvc = preload("res://ui/services/audio_manager.gd")

const META_TWEEN: String = "_ui_motion_tween"
const META_BACKDROP_TWEEN: String = "_ui_motion_backdrop_tween"
const META_BTN_BOUND: String = "_ui_motion_btn_bound"
const META_BTN_NORMAL_TINT: String = "_ui_motion_btn_normal_tint"
const META_BTN_DISABLED_TINT: String = "_ui_motion_btn_disabled_tint"
const META_BTN_MOUSE_FILTER: String = "_ui_motion_saved_mouse_filter"
const META_BASE_POS: String = "_ui_motion_base_pos"
const META_SFX_ID: String = "_ui_motion_sfx_id"
const META_SFX_BOUND: String = "_ui_motion_sfx_bound"

static var instant_mode: bool = false


static func set_instant_mode(enabled: bool) -> void:
	instant_mode = enabled


static func is_instant() -> bool:
	return instant_mode or OS.get_environment("PROJECT_SILVER_UI_INSTANT") == "1" or DisplayServer.get_name() == "headless"


static func _kill_meta_tween(node: Node, meta_key: String = META_TWEEN) -> void:
	if node == null or not is_instance_valid(node):
		return
	if node.has_meta(meta_key):
		var old_v: Variant = node.get_meta(meta_key)
		if old_v is Tween:
			var old_tw: Tween = old_v as Tween
			if old_tw.is_valid():
				old_tw.kill()
		node.remove_meta(meta_key)


static func _remember_base_pos(ctrl: Control) -> Vector2:
	if ctrl.has_meta(META_BASE_POS):
		return ctrl.get_meta(META_BASE_POS) as Vector2
	ctrl.set_meta(META_BASE_POS, ctrl.position)
	return ctrl.position


static func _center_pivot(ctrl: Control) -> void:
	ctrl.pivot_offset = ctrl.size * 0.5


static func _save_and_lock_mouse(ctrl: Control) -> void:
	if not ctrl.has_meta(META_BTN_MOUSE_FILTER):
		ctrl.set_meta(META_BTN_MOUSE_FILTER, int(ctrl.mouse_filter))
	ctrl.mouse_filter = Control.MOUSE_FILTER_IGNORE


static func _restore_mouse(ctrl: Control) -> void:
	if ctrl.has_meta(META_BTN_MOUSE_FILTER):
		ctrl.mouse_filter = int(ctrl.get_meta(META_BTN_MOUSE_FILTER)) as Control.MouseFilter
		ctrl.remove_meta(META_BTN_MOUSE_FILTER)
	else:
		ctrl.mouse_filter = Control.MOUSE_FILTER_STOP


static func set_button_sfx(btn: BaseButton, sfx_id: String) -> void:
	if btn == null or not is_instance_valid(btn):
		return
	btn.set_meta(META_SFX_ID, sfx_id)


static func _on_btn_sfx_pressed(btn: BaseButton) -> void:
	if btn == null or not is_instance_valid(btn) or btn.disabled:
		return
	var sfx_id: String = String(btn.get_meta(META_SFX_ID, "SFX_UI_BronzeClick"))
	if not sfx_id.is_empty():
		AudioSvc.play_sfx_static(sfx_id)


static func attach_button_feedback(
		btn: BaseButton,
		normal_tint: Color = MODULATE_NORMAL,
		disabled_tint: Color = MODULATE_DISABLED) -> void:
	if btn == null or not is_instance_valid(btn):
		return
	btn.set_meta(META_BTN_NORMAL_TINT, normal_tint)
	btn.set_meta(META_BTN_DISABLED_TINT, disabled_tint)
	if not btn.has_meta(META_BTN_BOUND):
		btn.set_meta(META_BTN_BOUND, true)
		btn.mouse_entered.connect(_on_btn_hover.bind(btn, true))
		btn.mouse_exited.connect(_on_btn_hover.bind(btn, false))
		btn.button_down.connect(_on_btn_press.bind(btn, true))
		btn.button_up.connect(_on_btn_press.bind(btn, false))
	if not btn.has_meta(META_SFX_BOUND):
		btn.set_meta(META_SFX_BOUND, true)
		btn.pressed.connect(_on_btn_sfx_pressed.bind(btn))
	sync_button_state(btn)


static func sync_button_state(btn: BaseButton) -> void:
	if btn == null or not is_instance_valid(btn):
		return
	_kill_meta_tween(btn)
	var base_tint: Color = btn.get_meta(META_BTN_NORMAL_TINT, MODULATE_NORMAL) as Color
	var dis_tint: Color = btn.get_meta(META_BTN_DISABLED_TINT, MODULATE_DISABLED) as Color
	btn.scale = Vector2.ONE
	btn.modulate = dis_tint if btn.disabled else base_tint


static func _on_btn_hover(btn: BaseButton, entered: bool) -> void:
	if btn == null or not is_instance_valid(btn) or btn.disabled:
		return
	var base_tint: Color = btn.get_meta(META_BTN_NORMAL_TINT, MODULATE_NORMAL) as Color
	var target: Color = Color(
		base_tint.r * MODULATE_HOVER.r,
		base_tint.g * MODULATE_HOVER.g,
		base_tint.b * MODULATE_HOVER.b,
		base_tint.a
	) if entered else base_tint
	_animate_button(btn, target, Vector2.ONE, HOVER_SEC if entered else RELEASE_SEC)


static func _on_btn_press(btn: BaseButton, down: bool) -> void:
	if btn == null or not is_instance_valid(btn) or btn.disabled:
		return
	var base_tint: Color = btn.get_meta(META_BTN_NORMAL_TINT, MODULATE_NORMAL) as Color
	if down:
		var pressed_tint := Color(
			base_tint.r * MODULATE_PRESSED.r,
			base_tint.g * MODULATE_PRESSED.g,
			base_tint.b * MODULATE_PRESSED.b,
			base_tint.a
		)
		_animate_button(btn, pressed_tint, PRESS_SCALE, PRESS_SEC)
	else:
		var hovered: bool = btn.is_hovered()
		var target: Color = Color(
			base_tint.r * MODULATE_HOVER.r,
			base_tint.g * MODULATE_HOVER.g,
			base_tint.b * MODULATE_HOVER.b,
			base_tint.a
		) if hovered else base_tint
		_animate_button(btn, target, Vector2.ONE, RELEASE_SEC)


static func _animate_button(btn: BaseButton, target_mod: Color, target_scale: Vector2, dur: float) -> void:
	_kill_meta_tween(btn)
	_center_pivot(btn)
	if is_instant() or not btn.is_inside_tree():
		btn.modulate = target_mod
		btn.scale = target_scale
		return
	var tw: Tween = btn.create_tween()
	if tw == null:
		btn.modulate = target_mod
		btn.scale = target_scale
		return
	tw.set_parallel(true)
	tw.set_trans(Tween.TRANS_QUAD)
	tw.set_ease(Tween.EASE_OUT)
	tw.tween_property(btn, "modulate", target_mod, dur)
	tw.tween_property(btn, "scale", target_scale, dur)
	btn.set_meta(META_TWEEN, tw)


static func open_modal(panel: Control, backdrop: ColorRect = null, instant: bool = false, play_sfx: bool = true) -> void:
	if panel == null or not is_instance_valid(panel):
		return
	_kill_meta_tween(panel)
	_restore_mouse(panel)
	panel.visible = true
	_center_pivot(panel)

	if backdrop != null and is_instance_valid(backdrop):
		_kill_meta_tween(backdrop, META_BACKDROP_TWEEN)
		backdrop.color = Color(BACKDROP_COLOR.r, BACKDROP_COLOR.g, BACKDROP_COLOR.b, BACKDROP_COLOR.a)
		backdrop.visible = true

	if instant or is_instant() or not panel.is_inside_tree():
		panel.scale = Vector2.ONE
		panel.modulate = Color(panel.modulate.r, panel.modulate.g, panel.modulate.b, 1.0)
		if backdrop != null and is_instance_valid(backdrop):
			backdrop.modulate = Color(1.0, 1.0, 1.0, 1.0)
		return

	if play_sfx:
		AudioSvc.play_sfx_static("SFX_UI_WoodDrawer")
	panel.scale = MODAL_START_SCALE
	panel.modulate = Color(panel.modulate.r, panel.modulate.g, panel.modulate.b, 0.0)
	var tw: Tween = panel.create_tween()
	if tw == null:
		panel.scale = Vector2.ONE
		panel.modulate.a = 1.0
		return
	tw.set_parallel(true)
	tw.set_trans(Tween.TRANS_QUAD)
	tw.set_ease(Tween.EASE_OUT)
	tw.tween_property(panel, "scale", Vector2.ONE, MODAL_OPEN_SEC)
	tw.tween_property(panel, "modulate:a", 1.0, MODAL_OPEN_SEC)
	tw.chain().tween_callback(func() -> void:
		if is_instance_valid(panel):
			panel.scale = Vector2.ONE
			panel.modulate.a = 1.0
	)
	panel.set_meta(META_TWEEN, tw)

	if backdrop != null and is_instance_valid(backdrop) and backdrop.is_inside_tree():
		backdrop.modulate.a = 0.0
		var btw: Tween = backdrop.create_tween()
		if btw != null:
			btw.set_trans(Tween.TRANS_QUAD)
			btw.set_ease(Tween.EASE_OUT)
			btw.tween_property(backdrop, "modulate:a", 1.0, MODAL_OPEN_SEC)
			backdrop.set_meta(META_BACKDROP_TWEEN, btw)


static func close_modal(
		panel: Control,
		backdrop: ColorRect = null,
		on_closed: Callable = Callable(),
		instant: bool = false) -> void:
	if panel == null or not is_instance_valid(panel):
		if on_closed.is_valid():
			on_closed.call()
		return
	_kill_meta_tween(panel)
	_save_and_lock_mouse(panel)
	_center_pivot(panel)

	if backdrop != null and is_instance_valid(backdrop):
		_kill_meta_tween(backdrop, META_BACKDROP_TWEEN)

	if instant or is_instant() or not panel.is_inside_tree():
		panel.visible = false
		panel.scale = Vector2.ONE
		panel.modulate.a = 1.0
		_restore_mouse(panel)
		if backdrop != null and is_instance_valid(backdrop):
			backdrop.visible = false
			backdrop.modulate.a = 1.0
		if on_closed.is_valid():
			on_closed.call()
		return

	AudioSvc.play_sfx_static("SFX_UI_WoodDrawer")
	var tw: Tween = panel.create_tween()
	if tw == null:
		panel.visible = false
		panel.scale = Vector2.ONE
		panel.modulate.a = 1.0
		_restore_mouse(panel)
		if on_closed.is_valid():
			on_closed.call()
		return
	tw.set_parallel(true)
	tw.set_trans(Tween.TRANS_CUBIC)
	tw.set_ease(Tween.EASE_IN)
	tw.tween_property(panel, "scale", MODAL_START_SCALE, MODAL_CLOSE_SEC)
	tw.tween_property(panel, "modulate:a", 0.0, MODAL_CLOSE_SEC)
	tw.chain().tween_callback(func() -> void:
		if is_instance_valid(panel):
			panel.visible = false
			panel.scale = Vector2.ONE
			panel.modulate.a = 1.0
			_restore_mouse(panel)
		if backdrop != null and is_instance_valid(backdrop):
			backdrop.visible = false
			backdrop.modulate.a = 1.0
		if on_closed.is_valid():
			on_closed.call()
	)
	panel.set_meta(META_TWEEN, tw)

	if backdrop != null and is_instance_valid(backdrop) and backdrop.is_inside_tree():
		var btw: Tween = backdrop.create_tween()
		if btw != null:
			btw.set_trans(Tween.TRANS_CUBIC)
			btw.set_ease(Tween.EASE_IN)
			btw.tween_property(backdrop, "modulate:a", 0.0, MODAL_CLOSE_SEC)
			backdrop.set_meta(META_BACKDROP_TWEEN, btw)


static func open_drawer(panel: Control, from_right: bool = true, instant: bool = false) -> void:
	if panel == null or not is_instance_valid(panel):
		return
	_kill_meta_tween(panel)
	_restore_mouse(panel)
	var base_pos: Vector2 = _remember_base_pos(panel)
	panel.visible = true
	if instant or is_instant() or not panel.is_inside_tree():
		panel.position = base_pos
		panel.modulate.a = 1.0
		return
	AudioSvc.play_sfx_static("SFX_UI_WoodDrawer")
	var offset_x: float = DRAWER_SLIDE_IN_PX if from_right else -DRAWER_SLIDE_IN_PX
	panel.position = base_pos + Vector2(offset_x, 0.0)
	panel.modulate.a = 0.0
	var tw: Tween = panel.create_tween()
	if tw == null:
		panel.position = base_pos
		panel.modulate.a = 1.0
		return
	tw.set_parallel(true)
	tw.set_trans(Tween.TRANS_CUBIC)
	tw.set_ease(Tween.EASE_OUT)
	tw.tween_property(panel, "position", base_pos, DRAWER_OPEN_SEC)
	tw.tween_property(panel, "modulate:a", 1.0, DRAWER_OPEN_SEC)
	tw.chain().tween_callback(func() -> void:
		if is_instance_valid(panel):
			panel.position = base_pos
			panel.modulate.a = 1.0
	)
	panel.set_meta(META_TWEEN, tw)


static func close_drawer(panel: Control, to_right: bool = true, instant: bool = false) -> void:
	if panel == null or not is_instance_valid(panel):
		return
	_kill_meta_tween(panel)
	_save_and_lock_mouse(panel)
	var base_pos: Vector2 = _remember_base_pos(panel)
	if instant or is_instant() or not panel.is_inside_tree():
		panel.visible = false
		panel.position = base_pos
		panel.modulate.a = 1.0
		_restore_mouse(panel)
		return
	AudioSvc.play_sfx_static("SFX_UI_WoodDrawer")
	var offset_x: float = DRAWER_SLIDE_OUT_PX if to_right else -DRAWER_SLIDE_OUT_PX
	var tw: Tween = panel.create_tween()
	if tw == null:
		panel.visible = false
		panel.position = base_pos
		panel.modulate.a = 1.0
		_restore_mouse(panel)
		return
	tw.set_parallel(true)
	tw.set_trans(Tween.TRANS_CUBIC)
	tw.set_ease(Tween.EASE_IN)
	tw.tween_property(panel, "position", base_pos + Vector2(offset_x, 0.0), DRAWER_CLOSE_SEC)
	tw.tween_property(panel, "modulate:a", 0.0, DRAWER_CLOSE_SEC)
	tw.chain().tween_callback(func() -> void:
		if is_instance_valid(panel):
			panel.visible = false
			panel.position = base_pos
			panel.modulate.a = 1.0
			_restore_mouse(panel)
	)
	panel.set_meta(META_TWEEN, tw)


static func switch_tab_content(old_page: Control, new_page: Control, instant: bool = false) -> void:
	if old_page == new_page:
		if new_page != null and is_instance_valid(new_page):
			new_page.visible = true
			new_page.modulate.a = 1.0
		return
	if old_page != null and is_instance_valid(old_page):
		_kill_meta_tween(old_page)
		old_page.visible = false
		old_page.modulate.a = 1.0
	if new_page == null or not is_instance_valid(new_page):
		return
	_kill_meta_tween(new_page)
	new_page.visible = true
	if instant or is_instant() or not new_page.is_inside_tree():
		new_page.modulate.a = 1.0
		return
	var base_pos: Vector2 = _remember_base_pos(new_page)
	new_page.position = base_pos + Vector2(0.0, TAB_SLIDE_PX)
	new_page.modulate.a = 0.0
	var tw: Tween = new_page.create_tween()
	if tw == null:
		new_page.position = base_pos
		new_page.modulate.a = 1.0
		return
	tw.set_parallel(true)
	tw.set_trans(Tween.TRANS_QUAD)
	tw.set_ease(Tween.EASE_OUT)
	tw.tween_property(new_page, "position", base_pos, TAB_IN_SEC)
	tw.tween_property(new_page, "modulate:a", 1.0, TAB_IN_SEC)
	tw.chain().tween_callback(func() -> void:
		if is_instance_valid(new_page):
			new_page.position = base_pos
			new_page.modulate.a = 1.0
	)
	new_page.set_meta(META_TWEEN, tw)
