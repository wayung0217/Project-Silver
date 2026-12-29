extends HBoxContainer
## G9B 交戰戰況小浮牌：海戰面板收合後留在左上角之小牌（雙方艦數與最近距離），點擊展開；地圖照常推進。

signal expand_requested(battle_id: String)

const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const Kit = preload("res://ui/world_map/stage2_ui_kit.gd")

const TAG_ICON_PX: int = 22
const TAG_MIN_W_PX: int = 348
const TAG_MIN_H_PX: int = 44

var _session: GameSession = null
var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _btn: Button = null
var _battle_id: String = ""


func setup(p_session: GameSession, p_assets: AssetProvider, p_tb: ThemeBuilder) -> void:
	_session = p_session
	_assets = p_assets
	_tb = p_tb
	name = "CombatStatusTag"
	visible = false
	mouse_filter = Control.MOUSE_FILTER_PASS
	_btn = Button.new()
	_btn.name = "BtnCombatTagExpand"
	_btn.icon = _assets.get_scaled_icon_texture("UI_Icon_Fleet_Combat", TAG_ICON_PX)
	_btn.autowrap_mode = TextServer.AUTOWRAP_OFF
	_btn.clip_text = false
	_btn.custom_minimum_size = Vector2(float(TAG_MIN_W_PX), float(TAG_MIN_H_PX))
	_tb.style_compact_danger_button(_btn)
	Kit.attach_feedback(_btn)
	_btn.pressed.connect(func() -> void: expand_requested.emit(_battle_id))
	add_child(_btn)


## 僅於「有我方交戰且面板未展開」時顯示；若有我方艦接舷纏鬥則微標記「接舷中」。
func refresh(modal_open: bool) -> void:
	if _session == null or _btn == null:
		return
	var ids: Array = _session.player_active_battle_ids()
	if ids.is_empty() or modal_open:
		if visible:
			visible = false
		return
	_battle_id = _session.combat_focus_battle_id()
	var v: Dictionary = _session.naval_combat_view(_battle_id)
	if not bool(v.get("ok", false)):
		visible = false
		return
	var p_ships: Array = v.get("player_ships", []) as Array
	var e_ships: Array = v.get("enemy_ships", []) as Array
	var has_melee: bool = false
	for ps_v in p_ships:
		if ps_v is Dictionary and not String((ps_v as Dictionary).get("melee_partner_id", "")).is_empty():
			has_melee = true
			break
	var near: int = int(v["nearest_distance"])
	var dist_txt: String = ("%d 海丈" % near) if near >= 0 else "—"
	var state_txt: String = "交戰中　接舷中" if has_melee else "交戰中"
	var txt: String = "%s　我方 %d 艘　海寇 %d 艘　相距 %s" % [state_txt, p_ships.size(), e_ships.size(), dist_txt]
	if ids.size() > 1:
		txt += "　另 %d 場" % (ids.size() - 1)
	if _btn.text != txt:
		_btn.text = txt
		_btn.custom_minimum_size = Vector2(float(TAG_MIN_W_PX), float(TAG_MIN_H_PX))
		var min_w: float = maxf(float(TAG_MIN_W_PX), ceilf(_btn.get_minimum_size().x))
		_btn.custom_minimum_size = Vector2(min_w, float(TAG_MIN_H_PX))
		custom_minimum_size = Vector2(min_w, float(TAG_MIN_H_PX))
		reset_size()
	if not visible:
		visible = true
