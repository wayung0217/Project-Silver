extends SceneTree
## G43-P8 第四批（等角城景美術重製 #3/#14/#15）＋ 第三批 Review 補丁（4 P1＋2 P2）無頭煙霧測試

const GameSession = preload("res://ui/services/game_session.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")
const PlayerWorkshopModal = preload("res://ui/world_map/player_workshop_modal.gd")
const CityInfoModal = preload("res://ui/world_map/city_info_modal.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")
const AutoRoute = preload("res://core/shipping/auto_route.gd")

var _checks: int = 0
var _fails: Array[String] = []


func _init() -> void:
	UIMotion.instant_mode = true
	call_deferred("_run")


func _assert_true(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails.append(msg)
		print("[FAIL] %s" % msg)


func _assert_eq_int(got: int, want: int, msg: String) -> void:
	_assert_true(got == want, "%s (got=%d want=%d)" % [msg, got, want])


func _assert_eq_str(got: String, want: String, msg: String) -> void:
	_assert_true(got == want, "%s (got='%s' want='%s')" % [msg, got, want])


func _assert_near(got: float, want: float, eps: float, msg: String) -> void:
	_assert_true(absf(got - want) <= eps, "%s (got=%.2f want=%.2f)" % [msg, got, want])


func _run() -> void:
	var assets: AssetProvider = UiRegistry.get_assets()
	var tb := ThemeBuilder.new(assets)
	var session := GameSession.new()
	session.start_new_game(42, {
		"home_port_id": "hongkong",
		"ship_type_id": "fuchuan",
		"starting_cash": "800000",
		"player_display_name": "海商號",
	})

	# 1. 新美術貼圖載入與尺寸驗證（#3 海堤 / #14 3×3 城門 / #15 土路＋廣場邊緣）
	for k in ["City_Ming_Wall_Gate_3x3_SE", "City_Ming_Wall_Gate_3x3_SW"]:
		var t: Texture2D = assets.get_texture(k)
		_assert_true(t != null and t.get_width() == 1024 and t.get_height() == 1024, "城門貼圖 %s 應為 1024×1024" % k)
	for k in ["quay_01", "quay_02", "quay_03", "quay_04"]:
		var t: Texture2D = assets.get_texture(k)
		_assert_true(t != null and t.get_width() == 1024 and t.get_height() == 1024, "海堤貼圖 %s 應為 1024×1024" % k)
	for k in ["road_dirt_01", "road_dirt_02", "road_dirt_03", "road_dirt_04", "road_dirt_05", "road_dirt_06"]:
		var t: Texture2D = assets.get_texture(k)
		_assert_true(t != null and t.get_width() == 512 and t.get_height() == 512, "土路貼圖 %s 應為 512×512" % k)
	for k in ["plaza_edge_01", "plaza_edge_02"]:
		var t: Texture2D = assets.get_texture(k)
		_assert_true(t != null and t.get_width() == 512 and t.get_height() == 512, "廣場過渡貼圖 %s 應為 512×512" % k)
	_assert_eq_str(CityInteriorView.TOOLBAR_ICON_WALL_GATE_SW, "City_Ming_Wall_Gate_3x3_SW", "城門工具列圖示應切至 3×3")

	# 2. 全 18 城 3×3 城門居中對齊道路與零碰撞驗證
	var world = session.world()
	var cids: PackedStringArray = world.list_city_ids()
	_assert_eq_int(cids.size(), 18, "應驗證全 18 城")
	var total_gates: int = 0
	for cid_v in cids:
		var cid: String = String(cid_v)
		var cg = world.city_grid_of(cid)
		var tpl: Dictionary = cg.template
		var g_foot: Dictionary = tpl.get("gate_footprint_cells", {}) as Dictionary
		var g_wings: Dictionary = tpl.get("gate_wing_cells", {}) as Dictionary
		_assert_true(not g_foot.is_empty() and not g_wings.is_empty(), "%s 應含 gate_footprint_cells 與 gate_wing_cells" % cid)

		for gs_list_v in [tpl.get("gate_slots_inner", []), tpl.get("gate_slots_outer", [])]:
			for gs_v in (gs_list_v as Array):
				total_gates += 1
				var gs: Dictionary = gs_v
				var gx: int = int(gs["gx"])
				var gy: int = int(gs["gy"])
				var gw: int = int(gs["w"])
				var gh: int = int(gs["h"])
				_assert_eq_int(gw, 3, "%s 城門寬應為 3" % cid)
				_assert_eq_int(gh, 3, "%s 城門高應為 3" % cid)
				var pcs: Array = gs.get("pass_cells", []) as Array
				_assert_eq_int(pcs.size(), 1, "%s 城門正中門洞應為單格 1×1" % cid)
				var pc: Array = pcs[0] as Array
				_assert_eq_int(int(pc[0]), gx + 1, "%s 門洞 X 應置中於城門" % cid)
				_assert_eq_int(int(pc[1]), gy + 1, "%s 門洞 Y 應置中於城門" % cid)
				var pck: int = (int(pc[1]) << 16) | (int(pc[0]) & 0xFFFF)
				_assert_true(cg.roads.has(pck), "%s 門洞格 (%d,%d) 應有主幹道通過" % [cid, int(pc[0]), int(pc[1])])
				_assert_eq_str(cg.is_cell_blocked_for_building(int(pc[0]), int(pc[1])), "wall_corridor", "%s 門洞格對建築應鎖為 wall_corridor" % cid)

		# 零翼牆過路、零門洞建築碰撞
		for wk_v in g_wings.keys():
			var wk: int = int(wk_v)
			_assert_true(not cg.is_cell_walkable_for_road(wk & 0xFFFF, wk >> 16), "%s 城門翼牆禁道路穿過" % cid)
		for b_v in cg.buildings.values():
			var bx: int = int(b_v["gx"] if b_v is Dictionary else b_v.gx)
			var by: int = int(b_v["gy"] if b_v is Dictionary else b_v.gy)
			var bw: int = int(b_v["w"] if b_v is Dictionary else b_v.w)
			var bh: int = int(b_v["h"] if b_v is Dictionary else b_v.h)
			var bid_str: String = String(b_v["building_id"] if b_v is Dictionary else b_v.building_id)
			for dy in range(bh):
				for dx in range(bw):
					var ck: int = ((by + dy) << 16) | ((bx + dx) & 0xFFFF)
					_assert_true(not g_foot.has(ck), "%s 建築 %s 不得與 3×3 城門重疊" % [cid, bid_str])
		var plaza: Dictionary = tpl.get("plaza_reserved", {}) as Dictionary
		for pk_v in plaza.keys():
			_assert_true(not g_foot.has(int(pk_v)), "%s 廣場不得與 3×3 城門重疊" % cid)
	_assert_eq_int(total_gates, 108, "18 城 × 6 座內外城門 = 108 座")

	# 3. 第三批 [P1] 城內產籍圖例開啟時右側詳情卡 y=100、關閉時 y=68
	var city_view := CityInteriorView.new()
	root.add_child(city_view)
	city_view.size = Vector2(1560.0, 1016.0)
	city_view.setup(session, assets, tb)
	city_view.open_city("yuegang")
	await process_frame
	city_view.set_ownership_view_enabled(false)
	var site_card: Control = city_view.find_child("CitySiteCard", true, false) as Control
	var acq_card: Control = city_view.find_child("CityAcqCard", true, false) as Control
	if site_card == null:
		site_card = city_view.get("_site_card_panel") as Control
	if acq_card == null:
		acq_card = city_view.get("_acq_card_panel") as Control
	_assert_true(site_card != null and acq_card != null, "應存在右側詳情卡與收購卡")
	if site_card != null and acq_card != null:
		_assert_near(site_card.position.y, 68.0, 0.5, "關閉產籍時 site_card y 應為 68.0")
		_assert_near(acq_card.position.y, 68.0, 0.5, "關閉產籍時 acq_card y 應為 68.0")
		city_view.set_ownership_view_enabled(true)
		_assert_near(site_card.position.y, 100.0, 0.5, "開啟產籍時 site_card y 應下移至 100.0")
		_assert_near(acq_card.position.y, 100.0, 0.5, "開啟產籍時 acq_card y 應下移至 100.0")

	# 4. 第三批 [P2] 城內 O 鍵防上層彈窗穿透
	city_view.set_ownership_view_enabled(false)
	city_view.visible = true
	var block_state := {"blocked": true}
	city_view.set_modal_open_checker(func() -> bool: return bool(block_state["blocked"]))
	var ev_o := InputEventKey.new()
	ev_o.keycode = KEY_O
	ev_o.pressed = true
	city_view._unhandled_input(ev_o)
	_assert_true(not city_view.is_ownership_view_enabled(), "上層彈窗開啟時按 O 不應切換產籍視角")
	block_state["blocked"] = false
	city_view._unhandled_input(ev_o)
	_assert_true(city_view.is_ownership_view_enabled(), "無上層彈窗時按 O 應正常切換產籍視角")
	city_view.queue_free()

	# 5. 第三批 [P1] 朱紅方印置中公式靜態核驗（排除回歸 (p0+p1)*0.5）
	var src_f := FileAccess.open("res://ui/world_map/city_interior_view.gd", FileAccess.READ)
	var src_txt: String = src_f.get_as_text() if src_f != null else ""
	_assert_true(src_txt.contains("Vector2((p0.x + p2.x) * 0.5, p0.y)"), "CityOwnershipOverlay 方印應對齊屋脊正中 (p0.x+p2.x)*0.5")
	_assert_true(not src_txt.contains("var top_pt: Vector2 = (p0 + p1) * 0.5"), "不得殘留偏移舊公式 (p0+p1)*0.5")

	# 6. 第三批 [P1] 工坊彈窗頁籤 1 拆除紙框套紙框 ＋ 尺寸收緊
	var ws_modal := PlayerWorkshopModal.new()
	root.add_child(ws_modal)
	ws_modal.setup(session, assets, tb)
	var acq_node: Node = ws_modal.find_child("WorkshopAcquisitionPanel", true, false)
	_assert_true(acq_node != null, "應保留 WorkshopAcquisitionPanel 節點名稱")
	_assert_true(acq_node is VBoxContainer and not (acq_node is UIPaperGridFrame), "WorkshopAcquisitionPanel 應為 VBoxContainer 而非 UIPaperGridFrame")
	var ws_rcfg: Dictionary = assets.player_workshop_modal_rect_cfg()
	_assert_eq_int(int(ws_rcfg["w"]), 1280, "player_workshop 寬度應收緊為 1280")
	_assert_eq_int(int(ws_rcfg["h"]), 700, "player_workshop 高度應收緊為 700")
	ws_modal.queue_free()

	var ci_rcfg: Dictionary = assets.city_info_modal_rect_cfg()
	_assert_eq_int(int(ci_rcfg["h"]), 660, "city_info 高度應收緊為 660")

	# 7. 第三批 [P2] 自動航線 EditLimitPx 買賣 Tooltip
	var ar_src_f := FileAccess.open("res://ui/world_map/auto_route_modal.gd", FileAccess.READ)
	var ar_src: String = ar_src_f.get_as_text() if ar_src_f != null else ""
	_assert_true(ar_src.contains("留空依市價成交；填入銀兩即為最高買價"), "EditLimitPx 應含買入最高買價 Tooltip")
	_assert_true(ar_src.contains("留空依市價成交；填入銀兩即為最低賣價"), "EditLimitPx 應含賣出最低賣價 Tooltip")

	# 8. 雙朝向 3×3 城門錨點與 SE/SW 海堤 UV 檢查
	var gate_sw_cfg: Dictionary = CityInteriorView.SPRITE_DRAW_CFG["wall_gate_sw"] as Dictionary
	var gate_se_cfg: Dictionary = CityInteriorView.SPRITE_DRAW_CFG["wall_gate_se"] as Dictionary
	_assert_near(float(gate_sw_cfg["anchor_x"]), 445.0, 0.5, "SW 城門 anchor_x 應對齊門洞 445")
	_assert_near(float(gate_se_cfg["anchor_x"]), 579.0, 0.5, "SE 城門 anchor_x 應對齊門洞 579")

	await process_frame
	if _fails.is_empty():
		print("[PASS] g43_p8_batch4_smoke: %d/%d checks passed" % [_checks, _checks])
		quit(0)
	else:
		print("[FAIL] g43_p8_batch4_smoke: %d failed out of %d" % [_fails.size(), _checks])
		quit(1)
