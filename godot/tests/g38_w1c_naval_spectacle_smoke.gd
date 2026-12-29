extends SceneTree
## G38-W1C 海戰視覺奇觀與戰術回饋無頭驗收煙霧測試（§3.3）：
##   1. 三彈種彈道（solid / chain / grape）與物件池複用、跨 Tick 船卡池化（M7-3）；
##   2. 低耐久 <= 40% 持續火煙分級縮放與精確錨點 (0.50, 0.89)；
##   3. 1v1 接舷靠攏配對與脫離清除（含 CombatStatusTag「接舷中」微標記）；
##   4. 6 種 fire_block_reason 中文微標籤、零斜線零豎線、零 RNG 消耗且不改寫 manual_target_id；
##   5. 戰後定格印信橫幅與 battle_report_requested(battle_id) 訊號；
##   6. UIMotion.instant_mode 即時收斂（active_projectiles 歸零）；
##   7. 世界五大紅線全為 0 raw。

const Fleet = preload("res://core/shipping/fleet.gd")
const World = preload("res://core/world/world.gd")
const WorldSave = preload("res://core/world/world_save.gd")
const NavalCombat = preload("res://core/world/naval_combat.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const LayeredShipSprite = preload("res://ui/components/layered_ship_sprite.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const READOUT_CANDIDATE_PATHS: Array[String] = [
	"res://ui/world_map/naval_tactical_readout.gd",
	"res://ui/services/naval_tactical_readout.gd",
]
const TEST_SAVE_DIR: String = "user://saves_test_g38_w1c"
const TEST_SEED: int = 42
const TEST_HOME_PORT: String = "hongkong"
const TEST_STARTING_CASH: String = "50000"
const TEST_FIRM_NAME: String = "香港萬昌行"
const ADD_SHIP_TYPES: Array[String] = ["galleon", "geobukseon", "sekibune"]
const PRESET_HEAVY: String = "heavy"
const AMMO_MODES: Array[String] = ["solid", "chain", "grape"]
const AMMO_STEP_TICKS: int = 2
const MAX_BOARDING_TICKS: int = 60
const MAX_BATTLE_TICKS: int = 400
const READOUT_REPEAT_CALLS: int = 3
const SPRITE_TEST_SIZE_PX: float = 160.0
const EXPECTED_FIRE_ANCHOR: Vector2 = Vector2(0.50, 0.89)
const FLOAT_EPS: float = 0.005
const HULL_NORMAL_PCT: int = 80
const HULL_THRESHOLD_PCT: int = 40
const HULL_CRITICAL_PCT: int = 20
const HULL_SUNK_PCT: int = 15
const FIRE_SCALE_BASE: float = 1.0
const FIRE_SCALE_CRITICAL: float = 1.15
const FORBIDDEN_DELIMITERS: Array[String] = ["/", "／", "|", "｜", "×"]
const VALID_OUTCOME_TITLES: Array[String] = ["海戰大捷", "海戰失利", "脫離戰場"]
const EXPECTED_BLOCK_LABELS: Dictionary = {
	"out_of_range": "射程不足",
	"boarding_locked": "接舷纏鬥",
	"pinned": "遭敵牽制",
	"disengage_blocked": "脫離受阻",
	"no_crew": "水手不足",
	"immobilized": "失帆停滯",
}
const REDLINES_KEYS: Array[String] = [
	"money_err_raw",
	"goods_max_diff_raw",
	"cash_max_diff_raw",
	"fleet_max_diff_raw",
	"lord_div_max_diff_raw",
]
const CLOSE_ENGAGE_DIST_X: int = 5
const PIRATE_BAND_GRAPPLE: String = "test_g38_grapple_band"
const PIRATE_NAME_GRAPPLE: String = "試航接舷海寇"
const PIRATE_BAND_INSTANT: String = "test_g38_instant_band"
const PIRATE_NAME_INSTANT: String = "試航收斂海寇"
const PIRATE_BUCKET_ID: int = 1

var _started: bool = false
var _failures: PackedStringArray = []
var _emitted_report_bid: String = ""


func _fail(msg: String) -> void:
	_failures.append(msg)
	printerr("[FAIL] %s" % msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_no_forbidden_chars(text: String, ctx: String) -> void:
	for bad in FORBIDDEN_DELIMITERS:
		_assert_true(not text.contains(bad), "%s 不可包含禁用符號 '%s': %s" % [ctx, bad, text])


func _assert_five_redlines(world: World, label: String) -> void:
	var res: Dictionary = WorldSave.verify_world_integrity(world)
	_assert_true(bool(res.get("ok", false)), "%s 五大紅線驗算應成功: %s" % [label, String(res.get("error", ""))])
	var r: Dictionary = res.get("redlines", {}) as Dictionary
	for rk in REDLINES_KEYS:
		_assert_true(int(r.get(rk, -1)) == 0, "%s 紅線 %s 須為 0 raw (got=%d)" % [label, rk, int(r.get(rk, -1))])


func _load_readout_script() -> GDScript:
	for p in READOUT_CANDIDATE_PATHS:
		if ResourceLoader.exists(p):
			var sc: Resource = ResourceLoader.load(p)
			if sc is GDScript:
				return sc as GDScript
	return null


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run_all()
	return false


func _extract_fire_smoke_state(spr: Control) -> Dictionary:
	if spr.has_method("get_fire_smoke_rect"):
		var fs_rect: TextureRect = spr.call("get_fire_smoke_rect") as TextureRect
		if fs_rect != null:
			return {"visible": fs_rect.visible, "scale": fs_rect.scale.x, "node": fs_rect}
	var fire_node: CanvasItem = spr.find_child("*Fire*", true, false) as CanvasItem
	if fire_node == null:
		fire_node = spr.find_child("*Smoke*", true, false) as CanvasItem
	var vis: bool = fire_node != null and fire_node.visible
	var sc_val: float = 1.0
	if fire_node is Control:
		sc_val = (fire_node as Control).scale.x
	elif fire_node is Node2D:
		sc_val = (fire_node as Node2D).scale.x
	return {"visible": vis, "scale": sc_val, "node": fire_node}


func _test_low_hull_fire_smoke_anchor(assets: AssetProvider) -> void:
	var spr := LayeredShipSprite.new()
	spr.configure(assets, "fuchuan", "SE", "player", SPRITE_TEST_SIZE_PX, false, 0.0)
	root.add_child(spr)
	await process_frame

	_assert_true(spr.has_method("get_fire_smoke_anchor_norm"), "LayeredShipSprite 應實作 get_fire_smoke_anchor_norm()")
	_assert_true(spr.has_method("set_hull_pct"), "LayeredShipSprite 應實作 set_hull_pct()")
	if spr.has_method("get_fire_smoke_anchor_norm"):
		var anchor_v: Variant = spr.call("get_fire_smoke_anchor_norm")
		_assert_true(anchor_v is Vector2, "get_fire_smoke_anchor_norm() 應回傳 Vector2")
		if anchor_v is Vector2:
			var anchor: Vector2 = anchor_v as Vector2
			_assert_true(anchor.distance_to(EXPECTED_FIRE_ANCHOR) <= FLOAT_EPS,
				"火煙錨點應為 (0.50, 0.89)，實際為 %s" % str(anchor))

	if spr.has_method("set_hull_pct"):
		spr.call("set_hull_pct", HULL_NORMAL_PCT, false)
		var st80: Dictionary = _extract_fire_smoke_state(spr)
		_assert_true(not bool(st80.get("visible", true)), "耐久 80% 不應顯示火煙")

		spr.call("set_hull_pct", HULL_THRESHOLD_PCT, false)
		var st40: Dictionary = _extract_fire_smoke_state(spr)
		_assert_true(bool(st40.get("visible", false)), "耐久 40% 應顯示持續火煙")
		var s40: float = float(st40.get("scale", 0.0))
		_assert_true(absf(s40 - FIRE_SCALE_BASE) <= FLOAT_EPS, "耐久 40%% 火煙基準縮放應為 1.0 (got=%.3f)" % s40)

		spr.call("set_hull_pct", HULL_CRITICAL_PCT, false)
		var st20: Dictionary = _extract_fire_smoke_state(spr)
		_assert_true(bool(st20.get("visible", false)), "耐久 20% 應顯示強化火煙")
		var s20: float = float(st20.get("scale", 0.0))
		_assert_true(absf(s20 - FIRE_SCALE_CRITICAL) <= FLOAT_EPS, "耐久 20%% 火煙縮放應為 1.15 (got=%.3f)" % s20)

		spr.call("set_hull_pct", HULL_SUNK_PCT, true)
		var st_sunk: Dictionary = _extract_fire_smoke_state(spr)
		_assert_true(not bool(st_sunk.get("visible", true)), "沉沒狀態（sunk=true）應隱藏火煙")

	if spr.get_parent() == root:
		root.remove_child(spr)
	spr.free()


func _test_fire_block_reasons_and_zero_rng(session: GameSession, bid: String) -> void:
	var readout_sc: GDScript = _load_readout_script()
	_assert_true(readout_sc != null, "應可載入 naval_tactical_readout.gd")
	if readout_sc == null:
		return

	var world: World = session.world()
	var nc: NavalCombat = world.naval_combat()
	var live: Object = nc.get_battle(bid)
	_assert_true(live != null, "測試零 RNG 前應有進行中戰鬥")
	if live == null:
		return

	var manual_before: Dictionary = {}
	for ms in live.merchant_ships:
		manual_before[String(ms.ship_id)] = String(ms.manual_target_id)
	var rng_before: int = int(nc.get("_rng_state"))
	var base_view: Dictionary = session.naval_combat_view(bid)
	for _i in range(READOUT_REPEAT_CALLS):
		var view_copy: Dictionary = base_view.duplicate(true)
		readout_sc.call("enrich_view", view_copy, world, bid)
	var rng_after: int = int(nc.get("_rng_state"))
	_assert_true(rng_after == rng_before, "NavalTacticalReadout.enrich_view 不可消耗核心 RNG (before=%d after=%d)" % [rng_before, rng_after])
	for ms in live.merchant_ships:
		var sid: String = String(ms.ship_id)
		_assert_true(String(ms.manual_target_id) == String(manual_before.get(sid, "")),
			"enrich_view 不可改寫船艦 %s 之 manual_target_id" % sid)

	_assert_true(readout_sc.has_method("compute_fire_block_reason"), "NavalTacticalReadout 應實作 compute_fire_block_reason()")
	if not readout_sc.has_method("compute_fire_block_reason"):
		return

	var cases: Array[Dictionary] = [
		{"key": "no_crew", "ship": {"crew": 0, "sail_cur": 100, "max_cannons": 8, "melee_partner_id": "", "pinned_by_count": 0, "disengage_fail_streak": 0}, "eff_range": 60, "dist": 40, "has_target": true},
		{"key": "boarding_locked", "ship": {"crew": 10, "sail_cur": 100, "max_cannons": 8, "melee_partner_id": "enemy_1", "pinned_by_count": 0, "disengage_fail_streak": 0}, "eff_range": 60, "dist": 10, "has_target": true},
		{"key": "pinned", "ship": {"crew": 10, "sail_cur": 100, "max_cannons": 8, "melee_partner_id": "", "pinned_by_count": 1, "disengage_fail_streak": 0}, "eff_range": 60, "dist": 20, "has_target": true},
		{"key": "disengage_blocked", "ship": {"crew": 10, "sail_cur": 100, "max_cannons": 8, "melee_partner_id": "enemy_1", "pinned_by_count": 0, "disengage_fail_streak": 1}, "eff_range": 60, "dist": 10, "has_target": true},
		{"key": "immobilized", "ship": {"crew": 10, "sail_cur": 0, "max_cannons": 8, "melee_partner_id": "", "pinned_by_count": 0, "disengage_fail_streak": 0}, "eff_range": 60, "dist": 40, "has_target": true},
		{"key": "out_of_range", "ship": {"crew": 10, "sail_cur": 100, "max_cannons": 8, "melee_partner_id": "", "pinned_by_count": 0, "disengage_fail_streak": 0}, "eff_range": 40, "dist": 65, "has_target": true},
		{"key": "", "ship": {"crew": 10, "sail_cur": 100, "max_cannons": 8, "melee_partner_id": "", "pinned_by_count": 0, "disengage_fail_streak": 0}, "eff_range": 60, "dist": 40, "has_target": true},
	]
	for c in cases:
		var exp_key: String = String(c["key"])
		var got_key: String = String(readout_sc.call(
			"compute_fire_block_reason",
			c["ship"] as Dictionary,
			int(c["eff_range"]),
			int(c["dist"]),
			bool(c["has_target"])))
		var got_label: String = String(readout_sc.call("fire_block_label_zh", got_key))
		_assert_true(got_key == exp_key, "fire_block_reason 預期 '%s'，實際為 '%s'" % [exp_key, got_key])
		if exp_key.is_empty():
			_assert_true(got_label.is_empty(), "正常可射擊狀態微標籤應為空字串 (got='%s')" % got_label)
		else:
			var exp_lbl: String = String(EXPECTED_BLOCK_LABELS[exp_key])
			_assert_true(got_label == exp_lbl, "fire_block_reason '%s' 微標籤應為 '%s'，實際為 '%s'" % [exp_key, exp_lbl, got_label])
			_assert_no_forbidden_chars(got_label, "fire_block_reason[%s]" % exp_key)


func _test_ammo_pool_and_m73(session: GameSession, screen: Node, combat: Control, bid: String) -> void:
	var cards_before: Dictionary = (combat.call("get_controls") as Dictionary)["cards"] as Dictionary
	_assert_true(not cards_before.is_empty(), "海戰面板應列出我方船卡")
	var ids_before: Dictionary = {}
	for sid_v in cards_before.keys():
		ids_before[sid_v] = ((cards_before[sid_v] as Dictionary)["root"] as Node).get_instance_id()

	var baseline_cap: int = -1
	for ammo in AMMO_MODES:
		_assert_true(session.naval_combat_set_fleet_ammo(bid, ammo) > 0, "設定彈種 %s 應生效" % ammo)
		for _t in range(AMMO_STEP_TICKS):
			if not session.player_active_battle_ids().has(bid):
				break
			session.step_tick()
			screen.call("refresh_ui")
			await process_frame
		var ctl: Dictionary = combat.call("get_controls") as Dictionary
		_assert_true(ctl.has("fx_pool_stats"), "get_controls() 應提供 fx_pool_stats")
		if ctl.has("fx_pool_stats") and ctl["fx_pool_stats"] is Dictionary:
			var stats: Dictionary = ctl["fx_pool_stats"] as Dictionary
			var pool_cap: int = int(stats.get("projectile_capacity", -1))
			var active_cnt: int = int(stats.get("projectile_active", 0))
			_assert_true(pool_cap > 0, "彈種 %s 物件池應預先配置（cap > 0），stats=%s" % [ammo, str(stats)])
			if baseline_cap < 0:
				baseline_cap = pool_cap
			else:
				_assert_true(pool_cap == baseline_cap, "彈種 %s 後物件池容量不應暴增 (base=%d now=%d)" % [ammo, baseline_cap, pool_cap])
			_assert_true(active_cnt <= pool_cap, "活躍彈道數不可超過池上限 (active=%d cap=%d)" % [active_cnt, pool_cap])
		var bt_nodes_v: Variant = ctl.get("block_tag_nodes", null)
		_assert_true(bt_nodes_v is Dictionary, "get_controls() 應提供 block_tag_nodes 字典")
		if bt_nodes_v is Dictionary:
			for bt_panel_v in (bt_nodes_v as Dictionary).values():
				var bt_p: Control = bt_panel_v as Control
				if bt_p != null and bt_p.visible:
					var bt_l: Label = bt_p.find_child("BlockTagLabel", true, false) as Label
					if bt_l != null:
						_assert_no_forbidden_chars(bt_l.text, "block_tag")

	var cards_after: Dictionary = (combat.call("get_controls") as Dictionary)["cards"] as Dictionary
	for sid_v in ids_before.keys():
		if cards_after.has(sid_v):
			_assert_true(((cards_after[sid_v] as Dictionary)["root"] as Node).get_instance_id() == int(ids_before[sid_v]),
				"跨 Tick 船卡 %s instance_id 不可變動（M7-3 池化契約）" % String(sid_v))


func _test_melee_grapple_and_tag(session: GameSession, screen: Node, combat: Control) -> void:
	var world: World = session.world()
	var fid: String = session.player_initial_fleet_id()
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fid)
	_assert_true(fl != null and not fl.ships.is_empty(), "接舷測試前玩家艦隊應仍有在編艦船")
	if fl == null or fl.ships.is_empty():
		return
	var pirate_ships: Array = []
	for i in range(fl.ships.size()):
		var src: Dictionary = fl.ships[i] as Dictionary
		var mk: Dictionary = Fleet.make_ship("pir_g38_grap_%d" % i, src["ship_type"], src["crew_count"], src["hull_scale"])
		pirate_ships.append(mk["ship"])
	var nc: NavalCombat = world.naval_combat()
	var b: Object = nc.start_battle(fl, PIRATE_BAND_GRAPPLE, PIRATE_NAME_GRAPPLE, pirate_ships, 0, "circle_ming", "試戰接舷海域", PIRATE_BUCKET_ID, world.current_tick(), false)
	var g_bid: String = String(b.battle_id)
	for ms_c in b.merchant_ships:
		ms_c.x = BigFrac.from_int(-CLOSE_ENGAGE_DIST_X)
	for es_c in b.pirate_ships:
		es_c.x = BigFrac.from_int(CLOSE_ENGAGE_DIST_X)
	session.naval_combat_set_fleet_order(g_bid, "board")
	screen.call("open_naval_combat_modal", g_bid)
	await process_frame

	var saw_melee: bool = false
	for _i in range(MAX_BOARDING_TICKS):
		if not session.player_active_battle_ids().has(g_bid):
			break
		for ms_c in b.merchant_ships:
			if not String(ms_c.melee_partner_id).is_empty():
				saw_melee = true
				break
		if saw_melee:
			break
		session.step_tick()
		screen.call("refresh_ui")
	_assert_true(saw_melee, "接舷指令靠近後應出現 melee_partner_id != ''")
	if saw_melee:
		combat.call("refresh")
		var ctl_m: Dictionary = combat.call("get_controls") as Dictionary
		var pairs_v: Variant = ctl_m.get("grapple_pairs", null)
		_assert_true(pairs_v != null and ((pairs_v is Array and not (pairs_v as Array).is_empty()) or (pairs_v is Dictionary and not (pairs_v as Dictionary).is_empty())),
			"出現接舷配對後 grapple_pairs 應非空: %s" % str(pairs_v))
		const CombatStatusTagScript = preload("res://ui/world_map/combat_status_tag.gd")
		var status_tag: Control = CombatStatusTagScript.new()
		root.add_child(status_tag)
		status_tag.call("setup", session, UiRegistry.get_assets(), UiRegistry.get_theme_builder())
		screen.call("close_active_modal")
		status_tag.call("refresh", false)
		var btn_tag: Button = status_tag.find_child("BtnCombatTagExpand", true, false) as Button
		_assert_true(btn_tag != null, "CombatStatusTag 應含 BtnCombatTagExpand")
		if btn_tag != null:
			_assert_true(status_tag.visible, "收合且交戰中 CombatStatusTag 應顯示")
			_assert_true(btn_tag.text.contains("接舷中"), "接舷時 CombatStatusTag 應顯示『接舷中』: %s" % btn_tag.text)
			_assert_no_forbidden_chars(btn_tag.text, "CombatStatusTag[melee]")
		screen.call("open_naval_combat_modal", g_bid)
		await process_frame

		# 脫離清除驗證
		var all_by_id: Dictionary = {}
		for s in b.merchant_ships:
			all_by_id[String(s.ship_id)] = s
		for s in b.pirate_ships:
			all_by_id[String(s.ship_id)] = s
		for s in b.merchant_ships:
			if not String(s.melee_partner_id).is_empty():
				nc.call("_clear_melee_link", s, all_by_id)
		combat.call("refresh")
		var ctl_clr: Dictionary = combat.call("get_controls") as Dictionary
		var pairs_clr: Variant = ctl_clr.get("grapple_pairs", [])
		var empty_clr: bool = (pairs_clr is Array and (pairs_clr as Array).is_empty()) or (pairs_clr is Dictionary and (pairs_clr as Dictionary).is_empty())
		_assert_true(empty_clr, "清除接舷配對後 grapple_pairs 應移除: %s" % str(pairs_clr))
		screen.call("close_active_modal")
		status_tag.call("refresh", false)
		var btn_tag2: Button = status_tag.find_child("BtnCombatTagExpand", true, false) as Button
		if btn_tag2 != null and status_tag.visible:
			_assert_true(not btn_tag2.text.contains("接舷中"), "遠戰時 CombatStatusTag 不應顯示『接舷中』: %s" % btn_tag2.text)
			_assert_no_forbidden_chars(btn_tag2.text, "CombatStatusTag[ranged]")
		status_tag.call("refresh", true)
		_assert_true(not status_tag.visible, "modal_open=true 時 CombatStatusTag 應隱藏")
		if status_tag.get_parent() == root:
			root.remove_child(status_tag)
		status_tag.free()
		screen.call("open_naval_combat_modal", g_bid)
		await process_frame

	# 推進至結束並清理視窗狀態
	session.naval_combat_set_fleet_order(g_bid, "board")
	for _t in range(MAX_BATTLE_TICKS):
		if not session.player_active_battle_ids().has(g_bid):
			break
		session.step_tick()
	screen.call("close_active_modal")
	await process_frame


func _on_report_requested(bid: String) -> void:
	_emitted_report_bid = bid


func _test_outcome_freeze_and_report_signal(session: GameSession, screen: Node, combat: Control, bid: String) -> void:
	_emitted_report_bid = ""
	var has_sig: bool = combat.has_signal("battle_report_requested")
	_assert_true(has_sig, "naval_combat_modal 應定義 battle_report_requested(battle_id) 訊號")
	if has_sig and not combat.is_connected("battle_report_requested", _on_report_requested):
		combat.connect("battle_report_requested", _on_report_requested)

	session.naval_combat_set_fleet_order(bid, "board")
	for _t in range(MAX_BATTLE_TICKS):
		if not session.player_active_battle_ids().has(bid):
			break
		session.step_tick()
		screen.call("refresh_ui")
	_assert_true(not session.player_active_battle_ids().has(bid), "戰鬥應於上限內結束")
	combat.call("refresh")
	await process_frame

	var ctl_end: Dictionary = combat.call("get_controls") as Dictionary
	_assert_true(bool(ctl_end.get("is_outcome_frozen", false)), "戰後應進入定格狀態 is_outcome_frozen == true")
	_assert_true(combat.visible, "戰後定格期間海戰面板不應瞬間自動關閉")
	var banner: Control = ctl_end.get("outcome_banner", null) as Control
	_assert_true(banner != null and banner.visible, "戰後應顯示 outcome_banner 印信橫幅")
	var title_lbl: Label = ctl_end.get("outcome_title_lbl", null) as Label
	_assert_true(title_lbl != null, "戰後橫幅應具 outcome_title_lbl")
	if title_lbl != null:
		_assert_true(VALID_OUTCOME_TITLES.has(title_lbl.text),
			"戰後橫幅標題應為海戰大捷／海戰失利／脫離戰場之一，實際為 '%s'" % title_lbl.text)
		_assert_no_forbidden_chars(title_lbl.text, "outcome_title_lbl")
	var btn_ret: Button = ctl_end.get("btn_return_map", null) as Button
	_assert_true(btn_ret != null, "戰後橫幅應具 btn_return_map 按鈕")

	var btn_rpt: Button = ctl_end.get("btn_view_report", null) as Button
	_assert_true(btn_rpt != null, "戰後橫幅應具 btn_view_report 按鈕")
	if btn_rpt != null:
		btn_rpt.pressed.emit()
		await process_frame
		_assert_true(_emitted_report_bid == bid,
			"點擊戰報鈕應發出 battle_report_requested('%s')，實際收到 '%s'" % [bid, _emitted_report_bid])
		_assert_true(not combat.visible, "發出戰報訊號後海戰面板應隨之關閉")


func _test_ui_motion_instant_mode(session: GameSession, screen: Node, combat: Control) -> void:
	var prev_instant: bool = UIMotion.instant_mode
	UIMotion.instant_mode = true
	var world: World = session.world()
	var fid: String = session.player_initial_fleet_id()
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fid)
	_assert_true(fl != null and not fl.ships.is_empty(), "instant_mode 測試前玩家艦隊應仍有在編艦船")
	if fl == null or fl.ships.is_empty():
		UIMotion.instant_mode = prev_instant
		return
	var src: Dictionary = fl.ships[0] as Dictionary
	var mk: Dictionary = Fleet.make_ship("pir_g38_inst", src["ship_type"], src["crew_count"], src["hull_scale"])
	var b: Object = world.naval_combat().start_battle(fl, PIRATE_BAND_INSTANT, PIRATE_NAME_INSTANT, [mk["ship"]], 0, "circle_ming", "試航收斂海域", PIRATE_BUCKET_ID, world.current_tick(), false)
	var i_bid: String = String(b.battle_id)
	screen.call("open_naval_combat_modal", i_bid)
	await process_frame
	for ammo in AMMO_MODES:
		session.naval_combat_set_fleet_ammo(i_bid, ammo)
		if session.player_active_battle_ids().has(i_bid):
			session.step_tick()
			combat.call("refresh")
			await process_frame
	var ctl_mid: Dictionary = combat.call("get_controls") as Dictionary
	var stats_mid: Dictionary = ctl_mid.get("fx_pool_stats", {}) as Dictionary
	var active_mid: int = int(stats_mid.get("projectile_active", 0))
	_assert_true(active_mid == 0, "UIMotion.instant_mode 下彈道應即時收斂為 0 (got=%d)" % active_mid)

	# 推進至結束並關閉
	for _t in range(MAX_BATTLE_TICKS):
		if not session.player_active_battle_ids().has(i_bid):
			break
		session.step_tick()
	screen.call("close_active_modal")
	await process_frame
	var ctl_cls: Dictionary = combat.call("get_controls") as Dictionary
	var stats_cls: Dictionary = ctl_cls.get("fx_pool_stats", {}) as Dictionary
	var active_cls: int = int(stats_cls.get("projectile_active", 0))
	_assert_true(active_cls == 0, "instant_mode 關窗後活躍彈道數應為 0 (got=%d)" % active_cls)
	UIMotion.instant_mode = prev_instant


func _run_all() -> void:
	UiRegistry.set_save_dir_override(TEST_SAVE_DIR)
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()

	var session := GameSession.new()
	var sr: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": TEST_HOME_PORT,
		"ship_type_id": "shachuan",
		"starting_cash": TEST_STARTING_CASH,
		"player_display_name": TEST_FIRM_NAME,
	})
	_assert_true(bool(sr.get("ok", false)), "開局應成功")
	if not bool(sr.get("ok", false)):
		await _finish_and_quit(null)
		return
	UiRegistry.set_session(session)
	session.set_sim_speed(0)

	var screen: Node = (ResourceLoader.load(WORLD_MAP_SCN_PATH) as PackedScene).instantiate()
	root.add_child(screen)
	await process_frame

	var world: World = session.world()
	var fid: String = session.player_initial_fleet_id()
	var panel: Control = screen.call("get_dev_console_panel") as Control
	var combat: Control = screen.call("get_naval_combat_modal") as Control
	var assets: AssetProvider = UiRegistry.get_assets()
	_assert_true(panel != null and combat != null, "WorldMapScreen 應掛載開發面板與海戰面板")

	# 2. 低耐久火煙與精確錨點測試
	await _test_low_hull_fire_smoke_anchor(assets)

	# 建構多艦艦隊並觸發重型四寇海戰
	for tid in ADD_SHIP_TYPES:
		var ar: Dictionary = panel.call("trigger_sandbox_add_ship", fid, tid)
		_assert_true(bool(ar.get("ok", false)), "加入 %s 應成功" % tid)
	var fr: Dictionary = panel.call("trigger_sandbox_fill", fid)
	_assert_true(bool(fr.get("ok", false)), "一鍵補滿水手與軍械應成功")
	var br: Dictionary = panel.call("trigger_sandbox_battle", fid, PRESET_HEAVY)
	_assert_true(bool(br.get("ok", false)), "觸發四寇大戰應成功")
	await process_frame
	await process_frame
	var bid: String = String(br.get("battle_id", ""))
	_assert_true(String(screen.call("active_modal_id")) == "naval_combat", "觸發後應開啟海戰面板")

	# 4. 6 種 fire_block_reason 與零 RNG 污染
	_test_fire_block_reasons_and_zero_rng(session, bid)

	# 1. 三彈種彈道與物件池複用、M7-3 船卡池化
	await _test_ammo_pool_and_m73(session, screen, combat, bid)

	# 5. 戰後定格印信橫幅與戰報訊號
	await _test_outcome_freeze_and_report_signal(session, screen, combat, bid)
	_assert_five_redlines(world, "主戰役戰後")

	# 3. 1v1 接舷靠攏與脫離 + CombatStatusTag 微標記
	await _test_melee_grapple_and_tag(session, screen, combat)
	_assert_five_redlines(world, "接舷測試後")

	# 6. UIMotion.instant_mode 即時收斂
	await _test_ui_motion_instant_mode(session, screen, combat)
	_assert_five_redlines(world, "instant_mode 測試後")

	await _finish_and_quit(screen)


func _finish_and_quit(screen: Node) -> void:
	if screen != null:
		screen.call("close_active_modal")
		if screen.get_parent() == root:
			root.remove_child(screen)
		screen.free()
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	save_mgr.clear_all_saves_for_test()
	UiRegistry.set_save_dir_override("")
	UiRegistry.clear()
	await process_frame
	await process_frame
	if _failures.size() > 0:
		printerr("[G38-W1C-Smoke] 失敗項目數: %d" % _failures.size())
		for msg in _failures:
			printerr("  - %s" % msg)
		quit(1)
		return
	print("[PASS] G38-W1C 海戰視覺奇觀與戰術回饋煙霧測試全數通過")
	quit(0)
